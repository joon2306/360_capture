import 'dart:io';

import 'package:flutter/services.dart';

import '../models/capture_settings.dart';
import '../models/render_plan.dart';

/// Result of starting the camera with a lens and zoom.
class CameraInfo {
  const CameraInfo({
    required this.minZoom,
    required this.maxZoom,
    required this.wideAvailable,
  });

  final double minZoom;
  final double maxZoom;

  /// True when the phone has an ultra-wide back lens (CS-2).
  final bool wideAvailable;
}

/// A finished recording, before rendering (spec 7, LE-6).
class RecordedClip {
  const RecordedClip({required this.path, required this.recordedAt});

  final String path;

  /// When the recording started, UTC.
  final DateTime recordedAt;
}

/// The soundtrack parameters passed to the renderer (CAP-18 to CAP-21).
class MusicMix {
  const MusicMix({
    required this.path,
    required this.startSeconds,
    required this.durationSeconds,
    required this.volume,
    required this.fadeOut,
  });

  final String path;
  final double startSeconds;
  final double durationSeconds;
  final double volume;
  final bool fadeOut;

  Map<String, Object?> toMap() => {
        'path': path,
        'startSeconds': startSeconds,
        'durationSeconds': durationSeconds,
        'volume': volume,
        'fadeOut': fadeOut,
      };
}

/// Thin wrapper over the iOS native core (spec 10.1). Every call throws
/// [PlatformException] or [MissingPluginException] when the platform side is
/// missing, which on Android is always.
class BoothNative {
  BoothNative._();

  static final BoothNative instance = BoothNative._();

  static const _channel = MethodChannel('booth/native');
  static const _motion = EventChannel('booth/motion');

  /// The native camera and renderer exist only on iOS (spec section 10).
  static bool get supported => Platform.isIOS;

  /// Viewtype name for the native camera preview platform view.
  static const previewViewType = 'booth/camera-preview';

  Future<CameraInfo> configureCamera({
    required CameraLens lens,
    required double zoom,
    required int captureFps,
  }) async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      'configureCamera',
      {
        'lens': lens.name,
        'zoom': zoom,
        'fps': captureFps,
      },
    );
    final map = result ?? const <String, Object?>{};
    return CameraInfo(
      minZoom: (map['minZoom'] as num?)?.toDouble() ?? 1,
      maxZoom: (map['maxZoom'] as num?)?.toDouble() ?? 1,
      wideAvailable: (map['wideAvailable'] as bool?) ?? false,
    );
  }

  Future<void> setZoom(double zoom) =>
      _channel.invokeMethod<void>('setZoom', {'zoom': zoom});

  Future<void> stopCamera() => _channel.invokeMethod<void>('stopCamera');

  /// Records for [seconds] of real time and returns the clip once written.
  Future<RecordedClip> record({required double seconds}) async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      'record',
      {'seconds': seconds},
    );
    final map = result!;
    return RecordedClip(
      path: map['path']! as String,
      recordedAt: DateTime.fromMillisecondsSinceEpoch(
        (map['recordedAtMillis']! as num).toInt(),
        isUtc: true,
      ),
    );
  }

  /// Builds the final video from [clip] using [plan] and returns its path.
  Future<String> render({
    required String clipPath,
    required String outputPath,
    required RenderPlan plan,
    String? overlayPath,
    MusicMix? music,
  }) async {
    final out = await _channel.invokeMethod<String>('render', {
      'clipPath': clipPath,
      'outputPath': outputPath,
      'frameIndices': plan.sourceFrames,
      'outputFps': outputFps,
      'width': 1080,
      'height': 1920,
      'overlayPath': overlayPath,
      'music': music?.toMap(),
    });
    return out!;
  }

  /// Saves the file to Photos in the album named [album] (OUT-1 to OUT-3).
  Future<bool> saveToPhotos({
    required String path,
    required String album,
    required DateTime recordedAt,
  }) async =>
      await _channel.invokeMethod<bool>('saveToPhotos', {
        'path': path,
        'album': album,
        'recordedAtMillis': recordedAt.toUtc().millisecondsSinceEpoch,
      }) ??
      false;

  /// A JPEG of the first frame of [videoPath], written next to it. Returns
  /// the JPEG path, or null when there is no frame to show.
  Future<String?> thumbnail(String videoPath) =>
      _channel.invokeMethod<String>('thumbnail', {'path': videoPath});

  /// Finds the server by Bonjour (`_fotoshare._tcp`) with the paired
  /// [serverId] and returns its address, or null (CAP-27).
  Future<String?> discoverServer(String serverId) =>
      _channel.invokeMethod<String>('discoverServer', {'serverId': serverId});

  /// Rotation-rate magnitudes in rad/s, with a timestamp in seconds since the
  /// device booted. Listening starts the gyroscope; cancelling stops it.
  Stream<MotionSample> motionSamples() => _motion
      .receiveBroadcastStream()
      .map((event) {
        final map = (event as Map).cast<Object?, Object?>();
        return MotionSample(
          seconds: (map['t']! as num).toDouble(),
          magnitude: (map['v']! as num).toDouble(),
        );
      });
}

class MotionSample {
  const MotionSample({required this.seconds, required this.magnitude});

  final double seconds;
  final double magnitude;
}
