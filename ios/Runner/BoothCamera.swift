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
  private var pendingURL: URL?
  private var pendingFlashChanged: ((Bool?) -> Void)?
  /// Brightness of the torch for the recording in progress, or nil when the
  /// recording has no light. The done blinks use it afterwards (FL-2).
  private var pendingBlinkLevel: Float?
  private var pendingFlashOn = false

  enum CameraError: LocalizedError {
    case noCamera
    case noFormat(Int)
    case cannotAdd
    case notRunning
    case noTorch

    var errorDescription: String? {
      switch self {
      case .noCamera: return "No back camera is available on this device."
      case .noFormat(let fps): return "This lens has no supported 16:9 video format at \(fps) fps."
      case .cannotAdd: return "The camera session could not be set up."
      case .notRunning: return "The camera is not running."
      case .noTorch: return "The torch is not available on this lens."
      }
    }
  }

  // MARK: - Pure v3 selection helpers (tested in RunnerTests)

  struct FormatCandidate {
    let id: String
    let width: Int
    let height: Int
    let supportedModes: Set<AVCaptureVideoStabilizationMode>
    let isSDR: Bool
  }

  static var preferredStabilizationModes: [AVCaptureVideoStabilizationMode] {
    if #available(iOS 18.0, *) {
      return [.cinematicExtendedEnhanced, .cinematicExtended, .cinematic, .standard]
    }
    return [.cinematicExtended, .cinematic, .standard]
  }

  static func bestStabilizationMode(
    supportedModes: Set<AVCaptureVideoStabilizationMode>
  ) -> AVCaptureVideoStabilizationMode {
    for mode in preferredStabilizationModes where supportedModes.contains(mode) {
      return mode
    }
    return .off
  }

  static func stabilizationRank(for mode: AVCaptureVideoStabilizationMode) -> Int {
    if let index = preferredStabilizationModes.firstIndex(of: mode) {
      return preferredStabilizationModes.count - index
    }
    return 0
  }

  static func selectBestFormat(from candidates: [FormatCandidate]) -> FormatCandidate? {
    candidates.max { lhs, rhs in
      let lhsRank = stabilizationRank(for: bestStabilizationMode(supportedModes: lhs.supportedModes))
      let rhsRank = stabilizationRank(for: bestStabilizationMode(supportedModes: rhs.supportedModes))
      if lhsRank != rhsRank { return lhsRank < rhsRank }

      let lhsIs1080p = lhs.width == 1920 && lhs.height == 1080
      let rhsIs1080p = rhs.width == 1920 && rhs.height == 1080
      if lhsIs1080p != rhsIs1080p { return !lhsIs1080p && rhsIs1080p }

      let lhsPixels = lhs.width * lhs.height
      let rhsPixels = rhs.width * rhs.height
      if lhsPixels != rhsPixels { return lhsPixels > rhsPixels }

      if lhs.isSDR != rhs.isSDR { return !lhs.isSDR && rhs.isSDR }
      return false
    }
  }

  static func clampedMaxZoom(
    deviceMinZoom: Double = 1.0,
    deviceMaxZoom: Double,
    switchOverZoomFactor: Double?,
    hardCap: Double = 10.0
  ) -> Double {
    var ceiling = min(deviceMaxZoom, hardCap)
    if let switchOver = switchOverZoomFactor {
      ceiling = min(ceiling, switchOver - 0.05)
    }
    return max(deviceMinZoom, ceiling)
  }

  static func shouldKeepDistortionCorrection(
    beforeMode: AVCaptureVideoStabilizationMode,
    afterMode: AVCaptureVideoStabilizationMode
  ) -> Bool {
    stabilizationRank(for: afterMode) >= stabilizationRank(for: beforeMode)
  }

  static func stabilizationModeName(_ mode: AVCaptureVideoStabilizationMode) -> String {
    if #available(iOS 18.0, *), mode == .cinematicExtendedEnhanced {
      return "cinematicExtendedEnhanced"
    }
    switch mode {
    case .cinematicExtended: return "cinematicExtended"
    case .cinematic: return "cinematic"
    case .standard: return "standard"
    default: return "off"
    }
  }

  // MARK: - Configuration

  /// Chooses the Ultra Wide lens (preferring `.builtInDualWideCamera` for torch
  /// support, falling back to `.builtInUltraWideCamera`), selects the best
  /// stabilized format for [fps], applies stabilization before `startRunning()`,
  /// and clamps zoom below any dual-wide switchover point (v3 UW-2, UW-3,
  /// STAB-1 to STAB-5, OPT-3, OPT-4).
  func configure(lens: String, zoom: CGFloat, fps: Int,
                 completion: @escaping (Result<[String: Any], Error>) -> Void) {
    queue.async {
      do {
        let dualWide = AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back)
        let ultraWide = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
        let standard = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)

        // UW-2: Prefer dual-wide (has torch) when it supports a stabilized format,
        // falling back to dedicated ultra-wide if dual-wide lacks stabilization.
        let wideDevices = [dualWide, ultraWide].compactMap { $0 }
        let device: AVCaptureDevice
        if let stabilized = wideDevices.first(where: { Self.hasStabilizedFormat(for: $0, fps: fps) }) {
          device = stabilized
        } else if let unstabilized = wideDevices.first(where: { Self.format(for: $0, fps: fps) != nil }) {
          device = unstabilized
        } else if !wideDevices.isEmpty {
          throw CameraError.noFormat(fps)
        } else if let standard {
          device = standard
        } else {
          throw CameraError.noCamera
        }

        let switchOver = device.deviceType == .builtInDualWideCamera
          ? device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue
          : nil
        let minZoom = Double(device.minAvailableVideoZoomFactor)
        let maxZoom = Self.clampedMaxZoom(
          deviceMinZoom: minZoom,
          deviceMaxZoom: Double(device.maxAvailableVideoZoomFactor),
          switchOverZoomFactor: switchOver
        )

        // STAB-3: Apply input, output, format, zoom, orientation, and preferred
        // stabilization atomically before startRunning() completes.
        let chosenFormat: AVCaptureDevice.Format = try {
          self.session.beginConfiguration()
          defer { self.session.commitConfiguration() }
          try self.attach(device)
          let format = try self.applyFormat(device, fps: fps)
          try self.applyZoom(zoom, maxZoom: CGFloat(maxZoom))
          self.orientMovieConnection()
          if let connection = self.movieOutput.connection(with: .video),
             connection.isVideoStabilizationSupported {
            let supported = Set(Self.preferredStabilizationModes.filter {
              format.isVideoStabilizationModeSupported($0)
            })
            connection.preferredVideoStabilizationMode = Self.bestStabilizationMode(supportedModes: supported)
          }
          return format
        }()

        if !self.session.isRunning {
          self.session.startRunning()
        }

        // OPT-3, OPT-4: Enable geometric distortion correction only if it does
        // not downgrade activeVideoStabilizationMode.
        let distortionEnabled = self.applyDistortionCorrectionIfCompatible(device)
        let activeMode = self.movieOutput.connection(with: .video)?.activeVideoStabilizationMode ?? .off
        let dims = CMVideoFormatDescriptionGetDimensions(chosenFormat.formatDescription)
        let frameDuration = CMTimeGetSeconds(device.activeVideoMinFrameDuration)
        let actualFps = frameDuration.isFinite && frameDuration > 0
          ? Int(round(1.0 / frameDuration))
          : fps

        completion(.success([
          "minZoom": minZoom,
          "maxZoom": maxZoom,
          "wideAvailable": ultraWide != nil || dualWide != nil,
          "stabilizationMode": Self.stabilizationModeName(activeMode),
          "captureWidth": Int(dims.width),
          "captureHeight": Int(dims.height),
          "actualFps": actualFps,
          "distortionCorrectionEnabled": distortionEnabled,
        ]))
      } catch {
        completion(.failure(error))
      }
    }
  }

  private func attach(_ device: AVCaptureDevice) throws {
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

  private static func hasStabilizedFormat(for device: AVCaptureDevice, fps: Int) -> Bool {
    guard let format = Self.format(for: device, fps: fps) else { return false }
    let supported = Set(preferredStabilizationModes.filter {
      format.isVideoStabilizationModeSupported($0)
    })
    return bestStabilizationMode(supportedModes: supported) != .off
  }

  /// Uses stabilization-first format ranking (v3 STAB-2).
  private static func format(for device: AVCaptureDevice, fps: Int) -> AVCaptureDevice.Format? {
    let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
    let matching = device.formats.enumerated().compactMap { index, format -> (Int, AVCaptureDevice.Format, FormatCandidate)? in
      let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
      let width = Int(dims.width)
      let height = Int(dims.height)
      // Require 16:9 landscape sensor format (1080p or higher).
      guard width >= 1920, height >= 1080, width * 9 == height * 16 else { return nil }
      let supportsFps = format.videoSupportedFrameRateRanges.contains { range in
        CMTimeCompare(range.minFrameDuration, duration) <= 0 &&
          CMTimeCompare(duration, range.maxFrameDuration) <= 0
      }
      guard supportsFps else { return nil }
      let supportedModes = Set(preferredStabilizationModes.filter {
        format.isVideoStabilizationModeSupported($0)
      })
      let subType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
      let isSDR = subType == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
        subType == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
      let candidate = FormatCandidate(
        id: String(index),
        width: width,
        height: height,
        supportedModes: supportedModes,
        isSDR: isSDR
      )
      return (index, format, candidate)
    }
    guard let winner = selectBestFormat(from: matching.map { $0.2 }) else { return nil }
    return matching.first(where: { $0.2.id == winner.id })?.1
  }

  @discardableResult
  private func applyFormat(_ device: AVCaptureDevice, fps: Int) throws -> AVCaptureDevice.Format {
    guard let format = Self.format(for: device, fps: fps) else {
      throw CameraError.noFormat(fps)
    }
    try device.lockForConfiguration()
    defer { device.unlockForConfiguration() }
    device.activeFormat = format
    let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
    device.activeVideoMinFrameDuration = duration
    device.activeVideoMaxFrameDuration = duration
    return format
  }

  private func applyDistortionCorrectionIfCompatible(_ device: AVCaptureDevice) -> Bool {
    guard device.isGeometricDistortionCorrectionSupported else { return false }
    let before = movieOutput.connection(with: .video)?.activeVideoStabilizationMode ?? .off
    do {
      try device.lockForConfiguration()
      device.isGeometricDistortionCorrectionEnabled = true
      device.unlockForConfiguration()
    } catch {
      return false
    }
    let after = movieOutput.connection(with: .video)?.activeVideoStabilizationMode ?? .off
    if Self.shouldKeepDistortionCorrection(beforeMode: before, afterMode: after) {
      return true
    }
    do {
      try device.lockForConfiguration()
      device.isGeometricDistortionCorrectionEnabled = false
      device.unlockForConfiguration()
    } catch {
      // Best effort to restore.
    }
    return false
  }

  private func applyZoom(_ zoom: CGFloat, maxZoom: CGFloat? = nil) throws {
    guard let device = currentDevice else { throw CameraError.notRunning }
    try device.lockForConfiguration()
    defer { device.unlockForConfiguration() }
    let switchOver = device.deviceType == .builtInDualWideCamera
      ? device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue
      : nil
    let clampedCeiling = maxZoom ?? CGFloat(Self.clampedMaxZoom(
      deviceMinZoom: Double(device.minAvailableVideoZoomFactor),
      deviceMaxZoom: Double(device.maxAvailableVideoZoomFactor),
      switchOverZoomFactor: switchOver
    ))
    let upper = min(clampedCeiling, device.activeFormat.videoMaxZoomFactor)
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

  // MARK: - Torch (v2 section 2)

  /// Turns the torch on at [level], clamped to 10–100%.
  private func setTorch(level: Float) throws {
    guard let device = currentDevice, device.hasTorch, device.isTorchAvailable else {
      throw CameraError.noTorch
    }
    try device.lockForConfiguration()
    defer { device.unlockForConfiguration() }
    try device.setTorchModeOn(level: min(max(level, 0.1), 1.0))
  }

  private func torchOff() {
    guard let device = currentDevice, device.hasTorch else { return }
    do {
      try device.lockForConfiguration()
      device.torchMode = .off
      device.unlockForConfiguration()
    } catch {
      // The torch stays as it is if the device is busy; nothing else to do.
    }
  }

  /// Locks focus, exposure, and white balance once the settle window passes,
  /// even when the torch is off or unavailable (FL-7, v3 OPT-1).
  private func lockFocusAndExposure() {
    guard let device = currentDevice else { return }
    do {
      try device.lockForConfiguration()
      if device.isFocusModeSupported(.locked) {
        device.focusMode = .locked
      }
      if device.isExposureModeSupported(.locked) {
        device.exposureMode = .locked
      }
      if device.isWhiteBalanceModeSupported(.locked) {
        device.whiteBalanceMode = .locked
      }
      device.unlockForConfiguration()
    } catch {
      // Without a lock the recording still works, just with auto modes.
    }
  }

  /// Restores continuous autofocus, auto exposure, and auto white balance when
  /// recording stops (v3 OPT-2).
  private func unlockFocusAndExposure() {
    guard let device = currentDevice else { return }
    do {
      try device.lockForConfiguration()
      if device.isFocusModeSupported(.continuousAutoFocus) {
        device.focusMode = .continuousAutoFocus
      }
      if device.isExposureModeSupported(.continuousAutoExposure) {
        device.exposureMode = .continuousAutoExposure
      }
      if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
        device.whiteBalanceMode = .continuousAutoWhiteBalance
      }
      device.unlockForConfiguration()
    } catch {
      // Auto modes stay in place if the device is busy.
    }
  }

  /// Two short blinks: 0.15 s on, 0.15 s off, twice (FL-2). They run after the
  /// clip is written, so they never appear in the video.
  private func blink(level: Float, times: Int) {
    for _ in 0..<times {
      do {
        try setTorch(level: level)
      } catch {
        return
      }
      Thread.sleep(forTimeInterval: 0.15)
      torchOff()
      Thread.sleep(forTimeInterval: 0.15)
    }
  }

  /// Lights the torch for [seconds] so the operator can check the light while
  /// framing (FL-5). Replies false when the torch cannot be turned on.
  func testFlash(level: Float, seconds: Double, completion: @escaping (Bool) -> Void) {
    queue.async {
      do {
        try self.setTorch(level: level)
      } catch {
        completion(false)
        return
      }
      self.queue.asyncAfter(deadline: .now() + seconds) {
        self.torchOff()
      }
      completion(true)
    }
  }

  // MARK: - Recording

  /// Records for [seconds] of real time into [directory] and replies with the
  /// path, the start time in milliseconds since the epoch, and whether the torch
  /// lit the recording (spec LE-6, v2 FL-1 and FL-6).
  ///
  /// The torch goes on before recording starts and off at the moment it stops.
  /// Exposure is locked about 0.2 s after the torch comes on (FL-7). A torch that
  /// cannot be lit never stops the recording (FL-6).
  func record(seconds: Double, directory: URL, flashLevel: Float?,
              flashChanged: @escaping (Bool?) -> Void, result: @escaping FlutterResult) {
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

      var flashOn = false
      if let flashLevel {
        do {
          try self.setTorch(level: flashLevel)
          flashOn = true
        } catch {
          flashOn = false
        }
      }
      if flashOn {
        Thread.sleep(forTimeInterval: 0.2)
      }
      self.lockFocusAndExposure()
      self.pendingBlinkLevel = flashOn ? flashLevel : nil

      let url = directory.appendingPathComponent("raw-\(UUID().uuidString).mov")
      self.pendingResult = result
      self.pendingStart = Date()
      self.pendingURL = url
      self.pendingFlashChanged = flashChanged
      self.pendingFlashOn = flashOn
      self.movieOutput.startRecording(to: url, recordingDelegate: self)
      self.queue.asyncAfter(deadline: .now() + seconds) {
        guard self.pendingURL == url else { return }
        // FL-2: the torch goes off the moment recording stops.
        self.stopRecordingLight()
        if self.movieOutput.isRecording {
          self.movieOutput.stopRecording()
        }
      }
    }
  }

  func fileOutput(_ output: AVCaptureFileOutput,
                  didStartRecordingTo fileURL: URL,
                  from connections: [AVCaptureConnection]) {
    queue.async {
      guard self.pendingURL == fileURL, let flashChanged = self.pendingFlashChanged else { return }
      self.pendingFlashOn = self.pendingFlashOn && self.currentDevice?.isTorchActive == true
      flashChanged(self.pendingFlashOn)
    }
  }

  private func stopRecordingLight() {
    torchOff()
    unlockFocusAndExposure()
    pendingFlashChanged?(nil)
    pendingFlashChanged = nil
  }

  func fileOutput(_ output: AVCaptureFileOutput,
                  didFinishRecordingTo outputFileURL: URL,
                  from connections: [AVCaptureConnection],
                  error: Error?) {
    queue.async {
      guard self.pendingURL == outputFileURL else { return }
      self.stopRecordingLight()
      let result = self.pendingResult
      let start = self.pendingStart ?? Date()
      let blinkLevel = self.pendingFlashOn ? self.pendingBlinkLevel : nil
      self.pendingResult = nil
      self.pendingStart = nil
      self.pendingURL = nil
      self.pendingBlinkLevel = nil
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
        "flashOn": self.pendingFlashOn,
      ])
      // The done blinks follow the reply, so they never hold up processing.
      if let level = blinkLevel {
        self.queue.async {
          self.blink(level: level, times: 2)
        }
      }
    }
  }

  func stop(completion: @escaping () -> Void) {
    queue.async {
      self.torchOff()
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
