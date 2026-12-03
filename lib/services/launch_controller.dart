import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/capture_settings.dart';
import '../models/motion_trigger.dart';
import '../models/render_plan.dart';
import '../models/video_item.dart';
import '../util.dart';
import 'app_store.dart';
import 'booth_native.dart';
import 'upload_engine.dart';
import 'video_pipeline.dart';

/// The phases of a launched event (spec 7.1).
enum LaunchPhase { settling, armed, recording, processing, saved, ended }

/// Runs one launched event: waits for spins, records, renders, saves to the
/// gallery and queues the upload (spec sections 7 to 9).
class LaunchController extends ChangeNotifier {
  LaunchController({
    required this.settings,
    required this.camera,
    required this.store,
    required this.uploads,
    required this.native,
    this.settleSeconds = 3,
    this.savedSeconds = 3,
  }) : eventId = newUuid(),
       _launchedAt = DateTime.now().toUtc();

  final CaptureSettings settings;
  final CameraSettings camera;
  final AppStore store;
  final UploadEngine uploads;
  final BoothNative native;
  final int settleSeconds;
  final int savedSeconds;

  final String eventId;
  final DateTime _launchedAt;

  LaunchPhase _phase = LaunchPhase.settling;
  int _countdown = 0;
  int _recordings = 0;
  int? _lastSaved;
  VideoItem? _lastItem;
  String? _message;
  String? _cameraError;
  Timer? _timer;
  StreamSubscription<MotionSample>? _motion;
  late final MotionTrigger _trigger = MotionTrigger(
    threshold: settings.motionThreshold,
    confirm: Duration(
      microseconds: (settings.motionConfirmSeconds * 1e6).round(),
    ),
  );
  bool _ending = false;
  bool _disposed = false;

  LaunchPhase get phase => _phase;

  /// Whole seconds left in the settling countdown.
  int get countdown => _countdown;

  /// Recordings started this session, shown as "captured" (LE-1).
  int get recordings => _recordings;

  /// Number of the video last saved, for "Saved #N" (LE-8).
  int? get lastSaved => _lastSaved;

  /// The last video processed, for its thumbnail (LE-8).
  VideoItem? get lastItem => _lastItem;

  /// A warning for the screen, such as a failed render (LE-12).
  String? get message => _message;

  /// Set when the camera did not start. Recording is then unlikely to work.
  String? get cameraError => _cameraError;

  bool get ending => _ending;

  /// Starts the camera with the saved framing, then the settling countdown.
  Future<void> start() async {
    uploads.setStatus(
      BoothStatus(
        launched: true,
        eventId: eventId,
        eventName: settings.eventName.trim(),
        launchedAt: _launchedAt,
      ),
    );
    try {
      await native.configureCamera(
        lens: camera.lens,
        zoom: camera.zoom,
        captureFps: captureFpsFor(settings.slowestSpeed),
      );
    } on Object catch (error) {
      _cameraError = 'The camera could not be started: $error';
    }
    _motion = native.motionSamples().listen(_onSample, onError: (_) {});
    _enter(LaunchPhase.settling);
    _countdown = settleSeconds;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      _countdown--;
      if (_countdown <= 0) {
        _timer?.cancel();
        _trigger.reset();
        _enter(LaunchPhase.armed);
      } else {
        notifyListeners();
      }
    });
  }

  void _onSample(MotionSample sample) {
    if (_phase == LaunchPhase.settling || _ending) return;
    final time = Duration(microseconds: (sample.seconds * 1e6).round());
    // The trigger keeps its re-arm timer running during
    // recording and processing. Only the armed phase acts on a spin.
    final spun = _trigger.feed(time, sample.magnitude);
    if (spun && _phase == LaunchPhase.armed) {
      unawaited(_record());
    }
  }

  /// Starts a recording without motion, the fallback in LE-9.
  void recordNow() {
    if (_phase == LaunchPhase.armed) unawaited(_record());
  }

  Future<void> _record() async {
    if (_disposed) return;
    final number = ++_recordings;
    _enter(LaunchPhase.recording);

    try {
      await _capture(number);
    } finally {
      if (_phase != LaunchPhase.ended) {
        _enter(_ending ? LaunchPhase.ended : LaunchPhase.armed);
      }
    }
  }

  Future<void> _capture(int number) async {
    final RecordedClip clip;
    try {
      clip = await native.record(seconds: settings.recordingSeconds);
    } on Object catch (error) {
      _message = 'Video #$number could not be recorded: $error';
      return;
    }

    _enter(LaunchPhase.processing);
    var item = VideoItem(
      mediaId: newUuid(),
      eventName: settings.eventName.trim(),
      fileName: videoFileName(settings.eventName, clip.recordedAt.toLocal()),
      recordedAt: clip.recordedAt,
      settings: settings,
      number: number,
      rawPath: clip.path,
    );
    item = await renderItem(item: item, store: store, native: native);
    if (item.rendered) {
      item = await saveItemToGallery(item: item, native: native);
    }
    _lastItem = item;
    try {
      await uploads.put(item);
    } on Object catch (error) {
      _message =
          'Video #$number was kept, but the queue could not be saved: $error';
      return;
    }

    if (item.rendered) {
      _lastSaved = number;
      _message = item.savedToGallery
          ? null
          : 'Video #$number is not in Photos yet – check Photos access';
      _enter(LaunchPhase.saved);
      await Future<void>.delayed(Duration(seconds: savedSeconds));
    } else {
      _message = 'Video #$number could not be finished – raw clip kept';
    }
  }

  /// Stops the event. A recording or processing step that is running finishes
  /// first (LE-10).
  Future<void> endEvent() async {
    _ending = true;
    uploads.setStatus(BoothStatus(launched: false));
    if (_phase == LaunchPhase.recording || _phase == LaunchPhase.processing) {
      notifyListeners();
      return;
    }
    _enter(LaunchPhase.ended);
  }

  Future<void> _shutDown() async {
    _timer?.cancel();
    _timer = null;
    await _motion?.cancel();
    _motion = null;
    try {
      await native.stopCamera();
    } on Object {
      // The camera may never have started.
    }
  }

  void _enter(LaunchPhase next) {
    if (_disposed) return;
    _phase = next;
    notifyListeners();
    if (next == LaunchPhase.ended) {
      uploads.setStatus(BoothStatus(launched: false));
      unawaited(_shutDown());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _motion?.cancel();
    super.dispose();
  }
}
