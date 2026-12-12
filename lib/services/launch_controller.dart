import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/active_event.dart';
import '../models/capture_settings.dart';
import '../models/motion_trigger.dart';
import '../models/render_plan.dart';
import '../models/video_item.dart';
import '../util.dart';
import 'app_store.dart';
import 'booth_native.dart';
import 'upload_engine.dart';
import 'video_pipeline.dart';

/// The phases of a running event (spec draft 2, section 7, and v2 section 6):
///
/// `Settling → Armed → Recording → Processing → Review → Settling …`
///
/// [paused] is the event kept running while the operator is away from the
/// Launch event screen (v2 NAV-2). [ended] means no event is running.
enum LaunchPhase {
  settling,
  armed,
  recording,
  processing,
  review,
  paused,
  ended,
}

/// The running event, owned by the app rather than by a screen, so it outlives
/// the Launch event screen (v2 section 7). It waits for spins, records, builds
/// the video, saves it to Photos, queues the upload, and hands the video to the
/// review screen.
class LaunchController extends ChangeNotifier {
  LaunchController({
    required this.store,
    required this.uploads,
    required this.native,
    this.settleSeconds = 3,
  });

  final AppStore store;
  final UploadEngine uploads;
  final BoothNative native;

  /// Length of the countdown after the screen opens or review closes (LE-3).
  final int settleSeconds;

  ActiveEvent? _event;
  LaunchPhase _phase = LaunchPhase.ended;
  int _countdown = 0;
  String? _message;
  String? _cameraError;
  bool _flashUnavailable = false;
  bool _flashOn = false;
  VideoItem? _reviewItem;
  Timer? _timer;
  StreamSubscription<MotionSample>? _motion;
  Future<void>? _configuring;
  Future<void>? _stopping;
  MotionTrigger? _trigger;
  bool _pauseRequested = false;
  bool _ending = false;
  bool _disposed = false;

  /// The running event, or null when none is running.
  ActiveEvent? get event => _event;

  bool get running => _event != null;

  LaunchPhase get phase => _phase;

  /// Whole seconds left in the settling countdown.
  int get countdown => _countdown;

  /// Videos in the running event: every take still in the queue (PV-7).
  int get captured {
    final id = _event?.id;
    if (id == null) return 0;
    return uploads.items.where((item) => item.eventId == id).length;
  }

  /// A warning for the screen, such as a failed render (LE-12).
  String? get message => _message;

  /// Set when the camera did not start. Recording is then unlikely to work.
  String? get cameraError => _cameraError;

  /// True while the native camera confirms the recording is lit.
  bool get flashOn => _flashOn;

  /// True when a recording could not use the torch (FL-6).
  bool get flashUnavailable => _flashUnavailable;

  /// The video the review screen should open on (PV-1, PV-5).
  VideoItem? get reviewItem => _reviewItem;

  bool get ending => _ending;

  /// Loads a running event saved before the app was closed (NAV-7). It stays
  /// paused until the operator resumes it.
  void restore() {
    final saved = store.loadActiveEvent();
    if (saved == null) return;
    _event = saved;
    _phase = LaunchPhase.paused;
    _publishStatus();
    notifyListeners();
  }

  /// Launches a new event with [name] and starts the settling countdown.
  Future<void> start(String name) async {
    if (_disposed || _event != null) return;
    _event = ActiveEvent(
      id: newUuid(),
      name: name.trim(),
      startedAt: DateTime.now().toUtc(),
    );
    _ending = false;
    _message = null;
    _flashUnavailable = false;
    _reviewItem = null;
    final saved = store.saveActiveEvent(_event);
    _publishStatus();
    await Future.wait([saved, _beginSettle()]);
  }

  /// Continues the running event after the Launch event screen opened again
  /// (NAV-4). No pre-flight check, and the countdown starts again.
  Future<void> resume() async {
    if (_event == null || _ending) return;
    _pauseRequested = false;
    await _stopping;
    if (!_disposed &&
        !_ending &&
        !_pauseRequested &&
        _phase == LaunchPhase.paused) {
      await _beginSettle();
    }
  }

  /// Stops motion and the camera while the operator is away (NAV-2). A video
  /// that is already recording or building finishes first and is saved.
  Future<void> pause() async {
    if (_event == null || _ending) return;
    _pauseRequested = true;
    switch (_phase) {
      case LaunchPhase.settling:
      case LaunchPhase.armed:
        await _pauseNow();
      case LaunchPhase.recording:
      case LaunchPhase.processing:
      case LaunchPhase.review:
        notifyListeners();
      case LaunchPhase.paused:
        await _stopping;
      case LaunchPhase.ended:
        break;
    }
  }

  /// Closes the review of a video. The booth settles again so the operator can
  /// put the phone back on the arm (PV-4).
  Future<void> finishReview() async {
    if (_phase != LaunchPhase.review) return;
    _reviewItem = null;
    if (_ending) {
      await _end();
    } else if (_pauseRequested) {
      await _pauseNow();
    } else {
      await _beginSettle();
    }
  }

  /// Starts a recording without motion, the fallback in LE-9.
  void recordNow() {
    if (_phase == LaunchPhase.armed) unawaited(_record());
  }

  /// Stops the event (LE-10). A recording or processing step that is running
  /// finishes first and is saved.
  Future<void> endEvent() async {
    if (_event == null || _ending) return;
    _ending = true;
    if (_phase == LaunchPhase.recording || _phase == LaunchPhase.processing) {
      notifyListeners();
      return;
    }
    await _end();
  }

  Future<void> _beginSettle() async {
    _pauseRequested = false;
    _phase = LaunchPhase.settling;
    _countdown = settleSeconds;
    final settings = _settingsNow();
    final camera = store.loadCameraSettings();
    _trigger = MotionTrigger(
      threshold: settings.motionThreshold,
      confirm: Duration(
        microseconds: (settings.motionConfirmSeconds * 1e6).round(),
      ),
    );
    final configured = _configureCamera(camera, settings);
    _configuring = configured;
    notifyListeners();
    await configured;
    _configuring = null;
    // Pause and end stop the camera after this configuration completes.
    if (_phase != LaunchPhase.settling || _disposed) return;
    _motion ??= native.motionSamples().listen(_onSample, onError: (_) {});
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      _countdown--;
      if (_countdown <= 0) {
        _timer?.cancel();
        _timer = null;
        _becomeArmed();
      } else {
        notifyListeners();
      }
    });
  }

  Future<void> _configureCamera(
    CameraSettings camera,
    CaptureSettings settings,
  ) async {
    try {
      await native.configureCamera(
        lens: CameraLens.wide,
        zoom: camera.zoom,
        captureFps: captureFpsFor(settings.slowestSpeed),
      );
      _cameraError = null;
    } on Object catch (error) {
      _cameraError = 'The camera could not be started: $error';
    }
  }

  void _becomeArmed() {
    // A spin that happened during settling must not count (LE-3).
    _trigger?.reset();
    _phase = LaunchPhase.armed;
    notifyListeners();
  }

  void _onSample(MotionSample sample) {
    // Motion only counts once armed or while the booth is busy with a video.
    // The trigger still follows the arm while recording, so its rest timer
    // keeps running (LE-8).
    if (_ending ||
        _disposed ||
        _phase == LaunchPhase.settling ||
        _phase == LaunchPhase.paused) {
      return;
    }
    final trigger = _trigger;
    if (trigger == null) return;
    final time = Duration(microseconds: (sample.seconds * 1e6).round());
    final spun = trigger.feed(time, sample.magnitude);
    if (spun && _phase == LaunchPhase.armed) {
      unawaited(_record());
    }
  }

  /// The settings in force now. They are read at each recording, so changes
  /// made while the event is paused apply from the next recording (NAV-5).
  CaptureSettings _settingsNow() {
    final name = _event?.name ?? '';
    return store.loadCaptureSettings() ??
        CaptureSettings.templateDefaults(eventName: name);
  }

  Future<void> _record() async {
    final event = _event;
    if (_disposed || _ending || event == null || _phase != LaunchPhase.armed) {
      return;
    }
    final settings = _settingsNow();
    final number = event.lastNumber + 1;
    _event = event.copyWith(lastNumber: number);
    _message = null;
    _flashUnavailable = false;
    _flashOn = false;
    _phase = LaunchPhase.recording;
    notifyListeners();

    try {
      await store.saveActiveEvent(_event);
    } on Object {
      // The number is also kept by the queue entry, so this is not fatal.
    }
    final RecordedClip clip;
    try {
      clip = await native.record(
        seconds: settings.recordingSeconds + preRollTrimSeconds,
        flashLevel: settings.flashBrightness,
        onFlashChanged: (lit) {
          if (_disposed || _phase != LaunchPhase.recording) return;
          _flashOn = lit == true;
          if (lit != null) _flashUnavailable = !lit;
          notifyListeners();
        },
      );
    } on Object catch (error) {
      _message = 'Video #$number could not be recorded: $error';
      _flashOn = false;
      await _afterWithoutVideo();
      return;
    }
    _flashOn = false;
    _flashUnavailable = !clip.flashOn;

    _phase = LaunchPhase.processing;
    notifyListeners();
    var item = VideoItem(
      mediaId: newUuid(),
      eventId: event.id,
      eventName: event.name,
      fileName: videoFileName(event.name, clip.recordedAt.toLocal()),
      recordedAt: clip.recordedAt,
      settings: settings,
      number: number,
      rawPath: clip.path,
    );
    item = await renderItem(item: item, store: store, native: native);
    if (item.rendered) {
      item = await saveItemToGallery(item: item, native: native);
    }
    Object? queueError;
    try {
      await uploads.put(item);
    } on Object catch (error) {
      queueError = error;
    }

    // A queue failure is the most serious, so it is reported over the others.
    if (queueError != null) {
      _message =
          'Video #$number was kept, but the queue could not be saved: $queueError';
    } else if (!item.rendered) {
      _message = 'Video #$number could not be finished – raw clip kept';
    } else if (!item.savedToGallery) {
      _message = 'Video #$number is not in Photos yet – check Photos access';
    }
    if (_ending) {
      await _end();
      return;
    }
    if (_pauseRequested) {
      _reviewItem = null;
      await _pauseNow();
      return;
    }
    // Review opens on this video. The booth stays unarmed until it closes.
    _reviewItem = item;
    _phase = LaunchPhase.review;
    notifyListeners();
  }

  Future<void> _afterWithoutVideo() async {
    if (_ending) {
      await _end();
    } else if (_pauseRequested) {
      await _pauseNow();
    } else {
      _phase = LaunchPhase.armed;
      notifyListeners();
    }
  }

  /// Stops motion and the camera, keeping the event (NAV-2).
  Future<void> _pauseNow() async {
    _phase = LaunchPhase.paused;
    final stopped = _stopCapture();
    notifyListeners();
    await stopped;
  }

  /// Ends the event for good (LE-10): the saved event is cleared.
  Future<void> _end() async {
    _phase = LaunchPhase.ended;
    _reviewItem = null;
    await _stopCapture();
    try {
      await store.saveActiveEvent(null);
    } on Object {
      // A stale saved event only shows as a paused event on the next start.
    }
    try {
      await native.clearPlaybackCache();
    } on Object {
      // Cached exports are also reclaimable by the OS.
    }
    _event = null;
    _ending = false;
    _publishStatus();
    if (!_disposed) notifyListeners();
  }

  Future<void> _stopCapture() =>
      _stopping ??= _shutdownCapture().whenComplete(() => _stopping = null);

  Future<void> _shutdownCapture() async {
    _timer?.cancel();
    _timer = null;
    final motion = _motion;
    _motion = null;
    try {
      await motion?.cancel();
    } on Object {
      // Continue stopping the camera even if the motion channel failed.
    }
    await _configuring;
    try {
      await native.stopCamera();
    } on Object {
      // The camera may never have started.
    }
  }

  /// Keeps the heartbeat reporting the event as running, including while it
  /// is paused (NAV-2).
  void _publishStatus() {
    final event = _event;
    uploads.setStatus(
      BoothStatus(
        launched: event != null,
        eventId: event?.id,
        eventName: event?.name,
        launchedAt: event?.startedAt,
      ),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _motion?.cancel();
    super.dispose();
  }
}
