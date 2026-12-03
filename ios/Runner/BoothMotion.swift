import CoreMotion
import Flutter
import Foundation

/// Streams the rotation rate of the phone to Flutter (LE-5, section 10.3).
/// The magnitude of the rotation-rate vector works whatever angle the phone is
/// mounted at. Listening starts the gyroscope, cancelling stops it.
final class BoothMotion: NSObject, FlutterStreamHandler {
  private let manager = CMMotionManager()
  private let queue: OperationQueue = {
    let q = OperationQueue()
    q.name = "booth.motion"
    q.maxConcurrentOperationCount = 1
    return q
  }()
  private var sink: FlutterEventSink?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    guard manager.isGyroAvailable else {
      return FlutterError(code: "no_gyro", message: "This phone has no gyroscope.", details: nil)
    }
    sink = events
    manager.gyroUpdateInterval = 1.0 / 50.0
    manager.startGyroUpdates(to: queue) { [weak self] data, _ in
      guard let rate = data?.rotationRate else { return }
      let magnitude = (rate.x * rate.x + rate.y * rate.y + rate.z * rate.z).squareRoot()
      // Seconds since boot, for timing only.
      let seconds = ProcessInfo.processInfo.systemUptime
      DispatchQueue.main.async {
        self?.sink?(["t": seconds, "v": magnitude])
      }
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    manager.stopGyroUpdates()
    sink = nil
    return nil
  }
}
