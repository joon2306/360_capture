import Flutter
import Foundation

/// The method and event channels between Flutter and the native core
/// (spec 10.1). Every reply goes back on the main thread, as Flutter requires.
final class BoothBridge: NSObject {
  static let shared = BoothBridge()

  private let motion = BoothMotion()
  private let discovery = BoothDiscovery()
  private var channel: FlutterMethodChannel?

  /// Raw clips live in Documents/booth/raw. The Dart side deletes them once
  /// the final video is saved.
  private var rawDirectory: URL {
    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    return documents.appendingPathComponent("booth/raw", isDirectory: true)
  }

  func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "booth/native", binaryMessenger: registrar.messenger())
    self.channel = channel
    BoothPhotos.clearPlaybackCache {}
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    FlutterEventChannel(name: "booth/motion", binaryMessenger: registrar.messenger())
      .setStreamHandler(motion)
    registrar.register(BoothPreviewFactory(), withId: BoothPreviewViewType.name)
  }

  private func handle(_ call: FlutterMethodCall, result rawReply: @escaping FlutterResult) {
    // Every reply goes back to Flutter on the main thread.
    let reply: FlutterResult = { value in
      DispatchQueue.main.async { rawReply(value) }
    }
    let args = call.arguments as? [String: Any] ?? [:]

    switch call.method {
    case "appVersion":
      reply(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
    case "configureCamera":
      guard let lens = args["lens"] as? String,
            let zoom = (args["zoom"] as? NSNumber)?.doubleValue,
            let fps = (args["fps"] as? NSNumber)?.intValue, [30, 60, 120].contains(fps) else {
        reply(badArguments())
        return
      }
      BoothCamera.shared.configure(lens: lens, zoom: CGFloat(zoom), fps: fps) { outcome in
        switch outcome {
        case .success(let info): reply(info)
        case .failure(let error): reply(self.cameraError(error))
        }
      }

    case "setZoom":
      guard let zoom = (args["zoom"] as? NSNumber)?.doubleValue else {
        reply(badArguments())
        return
      }
      BoothCamera.shared.setZoom(CGFloat(zoom)) { error in
        if let error {
          reply(self.cameraError(error))
        } else {
          reply(nil)
        }
      }

    case "stopCamera":
      BoothCamera.shared.stop { reply(nil) }

    case "record":
      guard let seconds = (args["seconds"] as? NSNumber)?.doubleValue, seconds > 0 else {
        reply(badArguments())
        return
      }
      let flashLevel = (args["flashLevel"] as? NSNumber)?.floatValue
      let recordingId = args["recordingId"] as? NSNumber
      BoothCamera.shared.record(
        seconds: seconds, directory: rawDirectory, flashLevel: flashLevel,
        flashChanged: { [weak self] lit in
          guard let recordingId else { return }
          var event: [String: Any] = ["recordingId": recordingId]
          if let lit { event["lit"] = lit }
          DispatchQueue.main.async { [weak self, event] in
            self?.channel?.invokeMethod("recordingFlash", arguments: event)
          }
        },
        result: reply
      )

    case "testFlash":
      guard let level = (args["level"] as? NSNumber)?.floatValue,
            let seconds = (args["seconds"] as? NSNumber)?.doubleValue else {
        reply(badArguments())
        return
      }
      BoothCamera.shared.testFlash(level: level, seconds: seconds) { lit in
        reply(lit)
      }

    case "render":
      guard let clipPath = args["clipPath"] as? String,
            let outputPath = args["outputPath"] as? String,
            let frames = (args["frameIndices"] as? [NSNumber])?.map({ $0.intValue }),
            let fps = (args["outputFps"] as? NSNumber)?.int32Value,
            let width = (args["width"] as? NSNumber)?.intValue,
            let height = (args["height"] as? NSNumber)?.intValue else {
        reply(badArguments())
        return
      }
      let job = BoothRenderer.Job(
        clipPath: clipPath,
        outputPath: outputPath,
        frames: frames,
        fps: fps,
        width: width,
        height: height,
        overlayPath: args["overlayPath"] as? String,
        music: musicMix(args["music"] as? [String: Any])
      )
      BoothRenderer.render(job) { outcome in
        switch outcome {
        case .success(let path): reply(path)
        case .failure(let error):
          reply(FlutterError(code: "render_failed", message: error.localizedDescription, details: nil))
        }
      }

    case "thumbnail":
      guard let path = args["path"] as? String else {
        reply(badArguments())
        return
      }
      DispatchQueue.global(qos: .utility).async {
        do {
          reply(try BoothRenderer.thumbnail(path: path))
        } catch {
          reply(FlutterError(code: "thumbnail_failed", message: error.localizedDescription, details: nil))
        }
      }

    case "saveToPhotos":
      guard let path = args["path"] as? String,
            let album = args["album"] as? String,
            let millis = (args["recordedAtMillis"] as? NSNumber)?.doubleValue else {
        reply(badArguments())
        return
      }
      let recordedAt = Date(timeIntervalSince1970: millis / 1000)
      // Replies with the Photos local identifier, or nil when the save failed.
      BoothPhotos.save(path: path, album: album, recordedAt: recordedAt) { identifier in
        reply(identifier)
      }

    case "deleteFromPhotos":
      guard let identifier = args["localIdentifier"] as? String else {
        reply(badArguments())
        return
      }
      BoothPhotos.delete(localIdentifier: identifier) { outcome in
        switch outcome {
        case .success(let removed): reply(removed)
        case .failure(let error): reply(self.photosError(error))
        }
      }

    case "photosPlaybackPath":
      guard let identifier = args["localIdentifier"] as? String else {
        reply(badArguments())
        return
      }
      BoothPhotos.playbackPath(localIdentifier: identifier) { outcome in
        switch outcome {
        case .success(let path): reply(path)
        case .failure(let error): reply(self.photosError(error))
        }
      }

    case "clearPlaybackCache":
      BoothPhotos.clearPlaybackCache { reply(nil) }

    case "discoverServer":
      guard let serverId = args["serverId"] as? String, !serverId.isEmpty else {
        reply(nil)
        return
      }
      discovery.discover(serverId: serverId) { address in
        reply(address)
      }

    default:
      reply(FlutterMethodNotImplemented)
    }
  }

  private func photosError(_ error: BoothPhotos.PhotosError) -> FlutterError {
    FlutterError(code: error.code, message: error.localizedDescription, details: nil)
  }

  private func musicMix(_ map: [String: Any]?) -> BoothRenderer.MusicMix? {
    guard let map,
          let path = map["path"] as? String,
          let start = (map["startSeconds"] as? NSNumber)?.doubleValue,
          let duration = (map["durationSeconds"] as? NSNumber)?.doubleValue,
          let volume = (map["volume"] as? NSNumber)?.floatValue,
          let fadeOut = map["fadeOut"] as? Bool else {
      return nil
    }
    return BoothRenderer.MusicMix(
      path: path,
      startSeconds: start,
      durationSeconds: duration,
      volume: volume,
      fadeOut: fadeOut
    )
  }

  private func badArguments() -> FlutterError {
    FlutterError(code: "bad_arguments", message: "The request was missing a value.", details: nil)
  }

  private func cameraError(_ error: Error) -> FlutterError {
    FlutterError(code: "camera_failed", message: error.localizedDescription, details: nil)
  }
}

/// The viewType name the Dart side uses for the preview (BoothNative).
enum BoothPreviewViewType {
  static let name = "booth/camera-preview"
}
