import AVFoundation
import Flutter
import UIKit

/// The one camera session. The Camera settings preview and the recording use
/// the same session, so the framing seen on screen is what gets recorded
/// (spec CS-8, section 10.1).
final class BoothCamera: NSObject, AVCaptureFileOutputRecordingDelegate {
  static let shared = BoothCamera()

  let session = AVCaptureSession()

  private let queue = DispatchQueue(label: "booth.camera.session")
  private let movieOutput = AVCaptureMovieFileOutput()
  private var currentDevice: AVCaptureDevice?
  private var currentInput: AVCaptureDeviceInput?
  private var pendingResult: FlutterResult?
  private var pendingStart: Date?

  enum CameraError: LocalizedError {
    case noCamera
    case noFormat(Int)
    case cannotAdd
    case notRunning

    var errorDescription: String? {
      switch self {
      case .noCamera: return "No back camera is available on this device."
      case .noFormat(let fps): return "This lens has no 1080p format at \(fps) fps."
      case .cannotAdd: return "The camera session could not be set up."
      case .notRunning: return "The camera is not running."
      }
    }
  }

  // MARK: - Configuration

  /// Chooses the lens, sets the 1080p format for [fps], applies [zoom] and
  /// starts the session. Replies with the zoom range and whether a wide lens
  /// exists.
  func configure(lens: String, zoom: CGFloat, fps: Int,
                 completion: @escaping (Result<[String: Any], Error>) -> Void) {
    queue.async {
      do {
        let ultraWide = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
        let standard = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        guard let device = lens == "wide" ? (ultraWide ?? standard) : standard else {
          throw CameraError.noCamera
        }
        try self.attach(device)
        try self.applyFormat(device, fps: fps)
        try self.applyZoom(zoom)
        if !self.session.isRunning {
          self.session.startRunning()
        }
        self.orientMovieConnection()
        let maxZoom = min(device.maxAvailableVideoZoomFactor, 10)
        completion(.success([
          "minZoom": Double(device.minAvailableVideoZoomFactor),
          "maxZoom": Double(maxZoom),
          "wideAvailable": ultraWide != nil,
        ]))
      } catch {
        completion(.failure(error))
      }
    }
  }

  private func attach(_ device: AVCaptureDevice) throws {
    session.beginConfiguration()
    defer { session.commitConfiguration() }
    // Required before a custom activeFormat can be set.
    session.sessionPreset = .inputPriority

    if currentDevice?.uniqueID != device.uniqueID {
      if let old = currentInput {
        session.removeInput(old)
      }
      let input = try AVCaptureDeviceInput(device: device)
      guard session.canAddInput(input) else { throw CameraError.cannotAdd }
      session.addInput(input)
      currentInput = input
      currentDevice = device
    }
    if !session.outputs.contains(movieOutput) {
      guard session.canAddOutput(movieOutput) else { throw CameraError.cannotAdd }
      session.addOutput(movieOutput)
    }
  }

  /// Picks the 1080p format that supports [fps] (section 10.2). LumaBooth
  /// already records slow-mo on this phone, so the lens supports 120 fps.
  private func applyFormat(_ device: AVCaptureDevice, fps: Int) throws {
    let target = Double(fps)
    guard let format = device.formats.first(where: { format in
      let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
      guard dims.width == 1920, dims.height == 1080 else { return false }
      return format.videoSupportedFrameRateRanges.contains { range in
        Double(range.minFrameRate) <= target + 0.5 && target <= Double(range.maxFrameRate) + 0.5
      }
    }) else {
      throw CameraError.noFormat(fps)
    }
    try device.lockForConfiguration()
    defer { device.unlockForConfiguration() }
    device.activeFormat = format
    let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
    device.activeVideoMinFrameDuration = duration
    device.activeVideoMaxFrameDuration = duration
  }

  private func applyZoom(_ zoom: CGFloat) throws {
    guard let device = currentDevice else { throw CameraError.notRunning }
    try device.lockForConfiguration()
    defer { device.unlockForConfiguration() }
    let upper = min(device.maxAvailableVideoZoomFactor, device.activeFormat.videoMaxZoomFactor)
    device.videoZoomFactor = min(max(zoom, device.minAvailableVideoZoomFactor), upper)
  }

  /// Sets the zoom on the running device, for the Camera settings slider.
  func setZoom(_ zoom: CGFloat, completion: @escaping (Error?) -> Void) {
    queue.async {
      do {
        try self.applyZoom(zoom)
        completion(nil)
      } catch {
        completion(error)
      }
    }
  }

  /// Portrait output: the sensor is landscape, so the file carries a rotation.
  private func orientMovieConnection() {
    guard let connection = movieOutput.connection(with: .video) else { return }
    if #available(iOS 17.0, *) {
      if connection.isVideoRotationAngleSupported(90) {
        connection.videoRotationAngle = 90
      }
    } else if connection.isVideoOrientationSupported {
      connection.videoOrientation = .portrait
    }
  }

  /// Orientation for the preview layer, which needs the same treatment.
  static func orientPreview(_ connection: AVCaptureConnection?) {
    guard let connection else { return }
    if #available(iOS 17.0, *) {
      if connection.isVideoRotationAngleSupported(90) {
        connection.videoRotationAngle = 90
      }
    } else if connection.isVideoOrientationSupported {
      connection.videoOrientation = .portrait
    }
  }

  // MARK: - Recording

  /// Records for [seconds] of real time into [directory] and replies with the
  /// path and the start time in milliseconds since the epoch (spec LE-6).
  func record(seconds: Double, directory: URL, result: @escaping FlutterResult) {
    queue.async {
      guard self.session.isRunning, !self.movieOutput.isRecording, self.pendingResult == nil else {
        result(FlutterError(code: "busy", message: "The camera is not ready to record.", details: nil))
        return
      }
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      } catch {
        result(FlutterError(code: "storage", message: error.localizedDescription, details: nil))
        return
      }
      let url = directory.appendingPathComponent("raw-\(UUID().uuidString).mov")
      self.pendingResult = result
      self.pendingStart = Date()
      self.movieOutput.startRecording(to: url, recordingDelegate: self)
      self.queue.asyncAfter(deadline: .now() + seconds) {
        if self.movieOutput.isRecording {
          self.movieOutput.stopRecording()
        }
      }
    }
  }

  func fileOutput(_ output: AVCaptureFileOutput,
                  didFinishRecordingTo outputFileURL: URL,
                  from connections: [AVCaptureConnection],
                  error: Error?) {
    queue.async {
      let result = self.pendingResult
      let start = self.pendingStart ?? Date()
      self.pendingResult = nil
      self.pendingStart = nil
      // A stop at the requested time reports an error key that means the file
      // is complete. Anything else is a real failure.
      let finished = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool
      if error != nil && finished != true {
        result?(FlutterError(code: "record_failed",
                             message: error?.localizedDescription ?? "Recording failed.",
                             details: nil))
        return
      }
      result?([
        "path": outputFileURL.path,
        "recordedAtMillis": Int64(start.timeIntervalSince1970 * 1000),
      ])
    }
  }

  func stop(completion: @escaping () -> Void) {
    queue.async {
      if self.session.isRunning {
        self.session.stopRunning()
      }
      completion()
    }
  }
}

/// The native preview, shown in Flutter through a platform view (CS-1).
final class BoothPreviewView: NSObject, FlutterPlatformView {
  private let container = PreviewContainerView()

  func view() -> UIView {
    container
  }
}

final class PreviewContainerView: UIView {
  override class var layerClass: AnyClass {
    AVCaptureVideoPreviewLayer.self
  }

  private var previewLayer: AVCaptureVideoPreviewLayer {
    layer as! AVCaptureVideoPreviewLayer
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .black
    previewLayer.session = BoothCamera.shared.session
    previewLayer.videoGravity = .resizeAspectFill
  }

  required init?(coder: NSCoder) {
    fatalError("PreviewContainerView is created in code only")
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    BoothCamera.orientPreview(previewLayer.connection)
  }
}

final class BoothPreviewFactory: NSObject, FlutterPlatformViewFactory {
  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    BoothPreviewView()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }
}
