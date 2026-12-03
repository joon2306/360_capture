import AVFoundation
import CoreImage
import ImageIO
import UIKit

/// Builds the final video from a raw clip (spec section 8).
///
/// The Dart side sends the frame plan: for each output frame, the index of
/// the captured frame to show. Forward and reverse passes reuse the same
/// captured frames, so the renderer first reads the clip once and keeps the
/// frames the plan needs as JPEGs. Then it writes the output frames in order at
/// a constant 30 fps, with the overlay on top, and mixes the music in.
enum BoothRenderer {
  struct MusicMix {
    let path: String
    let startSeconds: Double
    let durationSeconds: Double
    let volume: Float
    let fadeOut: Bool
  }

  struct Job {
    let clipPath: String
    let outputPath: String
    let frames: [Int]
    let fps: Int32
    let width: Int
    let height: Int
    let overlayPath: String?
    let music: MusicMix?
  }

  enum RenderError: LocalizedError {
    case noVideo
    case noFrames
    case writeFailed(String)
    case exportFailed(String)

    var errorDescription: String? {
      switch self {
      case .noVideo: return "The recording has no video track."
      case .noFrames: return "The render plan has no frames."
      case .writeFailed(let message): return "The video could not be written: \(message)"
      case .exportFailed(let message): return "The soundtrack could not be added: \(message)"
      }
    }
  }

  fileprivate static let context = CIContext(options: [.cacheIntermediates: false])

  /// Renders on a background queue. [completion] is called on that queue.
  static func render(_ job: Job, completion: @escaping (Result<String, Error>) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        completion(.success(try renderSync(job)))
      } catch {
        completion(.failure(error))
      }
    }
  }

  private static func renderSync(_ job: Job) throws -> String {
    guard !job.frames.isEmpty else { throw RenderError.noFrames }
    let outputURL = URL(fileURLWithPath: job.outputPath)
    let folder = outputURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let frames = try FrameCache(clipPath: job.clipPath, needed: Set(job.frames))
    let overlay = try overlayImage(job)

    let videoURL = folder.appendingPathComponent("\(outputURL.deletingPathExtension().lastPathComponent)-video.mp4")
    try? FileManager.default.removeItem(at: videoURL)
    try writeVideo(job: job, frames: frames, overlay: overlay, to: videoURL)

    try? FileManager.default.removeItem(at: outputURL)
    if let music = job.music {
      try mixMusic(videoURL: videoURL, music: music, to: outputURL)
      try? FileManager.default.removeItem(at: videoURL)
    } else {
      try FileManager.default.moveItem(at: videoURL, to: outputURL)
    }
    return outputURL.path
  }

  // MARK: - Overlay

  /// The overlay PNG, scaled to the output size (CAP-14, section 8 step 3).
  private static func overlayImage(_ job: Job) throws -> CIImage? {
    guard let path = job.overlayPath else { return nil }
    guard let image = CIImage(contentsOf: URL(fileURLWithPath: path)) else { return nil }
    let sx = CGFloat(job.width) / image.extent.width
    let sy = CGFloat(job.height) / image.extent.height
    return image.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
  }

  /// Scales and crops a frame to exactly the output size, then adds the overlay.
  private static func compose(_ frame: CIImage, overlay: CIImage?, width: Int, height: Int) -> CIImage {
    let target = CGRect(x: 0, y: 0, width: width, height: height)
    let scale = max(CGFloat(width) / frame.extent.width, CGFloat(height) / frame.extent.height)
    let scaled = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let originX = scaled.extent.minX + (scaled.extent.width - CGFloat(width)) / 2
    let originY = scaled.extent.minY + (scaled.extent.height - CGFloat(height)) / 2
    let cropped = scaled
      .cropped(to: CGRect(x: originX, y: originY, width: CGFloat(width), height: CGFloat(height)))
      .transformed(by: CGAffineTransform(translationX: -originX, y: -originY))
    var result = cropped
    if let overlay {
      result = overlay.composited(over: result)
    }
    return result.cropped(to: target)
  }

  // MARK: - Writing frames

  private static func writeVideo(job: Job, frames: FrameCache, overlay: CIImage?, to url: URL) throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let settings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: job.width,
      AVVideoHeightKey: job.height,
      AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: 10_000_000,
        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        AVVideoMaxKeyFrameIntervalKey: Int(job.fps),
        AVVideoExpectedSourceFrameRateKey: Int(job.fps),
      ],
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: job.width,
        kCVPixelBufferHeightKey as String: job.height,
      ]
    )
    guard writer.canAdd(input) else { throw RenderError.writeFailed("writer input rejected") }
    writer.add(input)
    guard writer.startWriting() else {
      throw RenderError.writeFailed(writer.error?.localizedDescription ?? "start failed")
    }
    writer.startSession(atSourceTime: .zero)

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    var last: CIImage?
    for (position, index) in job.frames.enumerated() {
      guard let frame = frames.image(at: index) ?? last else { continue }
      last = frame
      let composed = compose(frame, overlay: overlay, width: job.width, height: job.height)

      while !input.isReadyForMoreMediaData {
        Thread.sleep(forTimeInterval: 0.002)
      }
      guard let pool = adaptor.pixelBufferPool else {
        throw RenderError.writeFailed("no pixel buffer pool")
      }
      var buffer: CVPixelBuffer?
      guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
            let pixels = buffer else {
        throw RenderError.writeFailed("no pixel buffer")
      }
      context.render(composed, to: pixels, bounds: CGRect(x: 0, y: 0, width: job.width, height: job.height),
                     colorSpace: colorSpace)
      let time = CMTime(value: CMTimeValue(position), timescale: job.fps)
      guard adaptor.append(pixels, withPresentationTime: time) else {
        throw RenderError.writeFailed(writer.error?.localizedDescription ?? "append failed")
      }
    }

    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed else {
      throw RenderError.writeFailed(writer.error?.localizedDescription ?? "finish failed")
    }
  }

  // MARK: - Music (CAP-18 to CAP-22)

  private static func mixMusic(videoURL: URL, music: MusicMix, to outputURL: URL) throws {
    let composition = AVMutableComposition()
    let videoAsset = AVURLAsset(url: videoURL)
    guard let videoTrack = videoAsset.tracks(withMediaType: .video).first,
          let compVideo = composition.addMutableTrack(withMediaType: .video,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid) else {
      throw RenderError.noVideo
    }
    try compVideo.insertTimeRange(CMTimeRange(start: .zero, duration: videoAsset.duration),
                                  of: videoTrack, at: .zero)

    let songAsset = AVURLAsset(url: URL(fileURLWithPath: music.path))
    if let songTrack = songAsset.tracks(withMediaType: .audio).first,
       let compAudio = composition.addMutableTrack(withMediaType: .audio,
                                                   preferredTrackID: kCMPersistentTrackID_Invalid) {
      let songSeconds = CMTimeGetSeconds(songAsset.duration)
      let start = min(max(0, music.startSeconds), max(0, songSeconds - 0.1))
      let available = max(0, songSeconds - start)
      let duration = min(music.durationSeconds, available)
      try compAudio.insertTimeRange(
        CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                    duration: CMTime(seconds: duration, preferredTimescale: 600)),
        of: songTrack, at: .zero)

      let params = AVMutableAudioMixInputParameters(track: compAudio)
      params.setVolume(music.volume, at: .zero)
      if music.fadeOut && duration > 1.5 {
        params.setVolumeRamp(
          fromStartVolume: music.volume,
          toEndVolume: 0,
          timeRange: CMTimeRange(start: CMTime(seconds: duration - 1, preferredTimescale: 600),
                                 duration: CMTime(seconds: 1, preferredTimescale: 600)))
      }
      let mix = AVMutableAudioMix()
      mix.inputParameters = [params]

      guard let export = AVAssetExportSession(asset: composition,
                                              presetName: AVAssetExportPresetHighestQuality) else {
        throw RenderError.exportFailed("no export session")
      }
      export.outputURL = outputURL
      export.outputFileType = .mp4
      export.audioMix = mix
      let done = DispatchSemaphore(value: 0)
      export.exportAsynchronously { done.signal() }
      done.wait()
      guard export.status == .completed else {
        throw RenderError.exportFailed(export.error?.localizedDescription ?? "export failed")
      }
    } else {
      // No audio in the song: keep the silent video.
      try FileManager.default.moveItem(at: videoURL, to: outputURL)
    }
  }

  // MARK: - Thumbnail

  /// A JPEG of the first frame, written next to the video (LE-8).
  static func thumbnail(path: String) throws -> String {
    let url = URL(fileURLWithPath: path)
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 480, height: 854)
    let image = try generator.copyCGImage(at: .zero, actualTime: nil)
    guard let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.8) else {
      throw RenderError.writeFailed("thumbnail encoding failed")
    }
    let out = url.deletingPathExtension().appendingPathExtension("thumb.jpg")
    try data.write(to: out, options: .atomic)
    return out.path
  }
}

/// Reads the clip once and keeps the needed frames as JPEG data. Frames past
/// the end of the clip, which the plan can reach because it is rounded, show
/// the last frame that was read.
private final class FrameCache {
  private var jpegs: [Int: Data] = [:]
  private var lastIndex = -1
  private var lastImage: CIImage?
  private var tailData: Data?

  init(clipPath: String, needed: Set<Int>) throws {
    let asset = AVURLAsset(url: URL(fileURLWithPath: clipPath))
    guard let track = asset.tracks(withMediaType: .video).first else {
      throw BoothRenderer.RenderError.noVideo
    }
    // Applies the rotation, so the frames come out upright at the recorded size.
    let composition = AVVideoComposition(propertiesOf: asset)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderVideoCompositionOutput(
      videoTracks: [track],
      videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    )
    output.videoComposition = composition
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { throw BoothRenderer.RenderError.noVideo }
    reader.add(output)
    guard reader.startReading() else {
      throw BoothRenderer.RenderError.writeFailed(reader.error?.localizedDescription ?? "read failed")
    }

    let highest = needed.max() ?? 0
    var index = 0
    while let sample = output.copyNextSampleBuffer() {
      guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
      try autoreleasepool {
        let image = CIImage(cvPixelBuffer: pixels)
        lastImage = image
        if needed.contains(index) {
          jpegs[index] = try FrameCache.jpeg(image)
        }
      }
      lastIndex = index
      index += 1
      if index > highest { break }
    }
    reader.cancelReading()

    if let lastImage {
      tailData = try FrameCache.jpeg(lastImage)
    }
    self.lastImage = nil
  }

  func image(at index: Int) -> CIImage? {
    let data: Data?
    if let cached = jpegs[index] {
      data = cached
    } else if index > lastIndex {
      data = tailData
    } else {
      data = nil
    }
    guard let data else { return nil }
    return CIImage(data: data)
  }

  private static let jpegColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

  private static func jpeg(_ image: CIImage) throws -> Data {
    let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
    guard let data = BoothRenderer.context.jpegRepresentation(
      of: image,
      colorSpace: jpegColorSpace,
      options: [quality: 0.85]
    ) else {
      throw BoothRenderer.RenderError.writeFailed("frame encoding failed")
    }
    return data
  }
}
