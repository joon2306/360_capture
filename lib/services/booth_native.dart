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
    this.stabilizationMode = 'off',
    this.captureWidth = 0,
    this.captureHeight = 0,
    this.actualFps = 0,
    this.distortionCorrectionEnabled = false,
  });

  final double minZoom;
  final double maxZoom;

  /// True when the phone has an ultra-wide back lens (CS-2).
  final bool wideAvailable;

  /// Confirmed native `activeVideoStabilizationMode` (v3 STAB-5).
  final String stabilizationMode;

  /// Confirmed native capture resolution and FPS (v3 STAB-5).
  final int captureWidth;
  final int captureHeight;
  final int actualFps;

  /// Whether hardware geometric distortion correction is active (v3 OPT-3).
  final bool distortionCorrectionEnabled;
}

/// A finished recording, before rendering (spec 7, LE-6).
class RecordedClip {
  const RecordedClip({
    required this.path,
    required this.recordedAt,
    this.flashOn = false,
  });

  final String path;

  /// False when the torch could not be turned on, so the clip has no extra
  /// light (FL-6).
  final bool flashOn;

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
/// missing.
class BoothNative {
  BoothNative._();

  static final BoothNative instance = BoothNative._();

  static const _channel = MethodChannel('booth/native');
  static const _motion = EventChannel('booth/motion');
  final _flashCallbacks = <int, void Function(bool?)>{};
  int _nextRecordingId = 0;

  /// The native camera and renderer exist only on iOS (spec section 10).
  static bool get supported => Platform.isIOS;

  /// Viewtype name for the native camera preview platform view.
  static const previewViewType = 'booth/camera-preview';

  Future<String> appVersion() async {
    try {
      return await _channel.invokeMethod<String>('appVersion') ?? 'unknown';
    } on MissingPluginException {
      return 'unknown';
    } on PlatformException {
      return 'unknown';
    }
  }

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
      stabilizationMode: (map['stabilizationMode'] as String?) ?? 'off',
      captureWidth: (map['captureWidth'] as num?)?.toInt() ?? 0,
      captureHeight: (map['captureHeight'] as num?)?.toInt() ?? 0,
      actualFps: (map['actualFps'] as num?)?.toInt() ?? 0,
      distortionCorrectionEnabled:
          (map['distortionCorrectionEnabled'] as bool?) ?? false,
    );
  }

  Future<void> setZoom(double zoom) =>
      _channel.invokeMethod<void>('setZoom', {'zoom': zoom});

  Future<void> stopCamera() => _channel.invokeMethod<void>('stopCamera');

  /// Records for [seconds] of real time and returns the clip once written.
  ///
  /// When [flashLevel] is given the torch lights the whole recording (FL-1). The
  /// native side turns it on before recording starts and off at the stop, then
  /// blinks twice after the clip is written (FL-2). Failing to light the torch
  /// never stops the recording (FL-6).
  /// [onFlashChanged] receives the confirmed torch state when capture starts,
  /// then null when capture stops.
  Future<RecordedClip> record({
    required double seconds,
    double? flashLevel,
    void Function(bool?)? onFlashChanged,
  }) async {
    final id = ++_nextRecordingId;
    if (onFlashChanged != null) {
      _flashCallbacks[id] = onFlashChanged;
      _channel.setMethodCallHandler(_handleCameraEvent);
    }
    try {
      final map = (await _channel.invokeMapMethod<String, Object?>('record', {
        'seconds': seconds,
        'flashLevel': flashLevel,
        'recordingId': id,
      }))!;
      return RecordedClip(
        path: map['path']! as String,
        recordedAt: DateTime.fromMillisecondsSinceEpoch(
          (map['recordedAtMillis']! as num).toInt(),
          isUtc: true,
        ),
        flashOn: (map['flashOn'] as bool?) ?? false,
      );
    } finally {
      if (onFlashChanged != null) {
        _flashCallbacks.remove(id);
        if (_flashCallbacks.isEmpty) _channel.setMethodCallHandler(null);
      }
    }
  }

  Future<void> _handleCameraEvent(MethodCall call) async {
    if (call.method != 'recordingFlash') return;
    final args = call.arguments as Map;
    _flashCallbacks[args['recordingId']]?.call(args['lit'] as bool?);
  }

  /// Lights the torch at [level] for [seconds] (FL-5). Returns false when the
  /// torch could not be turned on.
  Future<bool> testFlash({required double level, required double seconds}) async =>
      await _channel.invokeMethod<bool>('testFlash', {
        'level': level,
        'seconds': seconds,
      }) ??
      false;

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
  /// Returns the Photos local identifier, or null when the save failed.
  Future<String?> saveToPhotos({
    required String path,
    required String album,
    required DateTime recordedAt,
  }) =>
      _channel.invokeMethod<String>('saveToPhotos', {
        'path': path,
        'album': album,
        'recordedAtMillis': recordedAt.toUtc().millisecondsSinceEpoch,
      });

  /// Removes the Photos asset (PV-6). iOS asks the operator to confirm, and the
  /// result is false when they decline. An asset that is already gone counts as
  /// removed.
  Future<bool> deleteFromPhotos(String localIdentifier) async =>
      await _channel.invokeMethod<bool>('deleteFromPhotos', {
        'localIdentifier': localIdentifier,
      }) ??
      false;

  /// A playable file for a Photos video (GAL-11), or null when the asset no
  /// longer exists.
  Future<String?> photosPlaybackPath(String localIdentifier) =>
      _channel.invokeMethod<String>('photosPlaybackPath', {
        'localIdentifier': localIdentifier,
      });

  /// Discards Photos playback exports at the end of the event.
  Future<void> clearPlaybackCache() => _channel.invokeMethod<void>('clearPlaybackCache');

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
