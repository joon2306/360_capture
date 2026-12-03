import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import '../models/video_item.dart';
import '../util.dart';
import 'app_store.dart';
import 'fotoshare_api.dart';

/// What the booth is doing, for the heartbeat (UP-9).
class BoothStatus {
  BoothStatus({
    required this.launched,
    this.eventId,
    this.eventName,
    this.launchedAt,
  });

  final bool launched;
  final String? eventId;
  final String? eventName;
  final DateTime? launchedAt;
}

/// The persistent upload queue and the heartbeat (spec 9.4 and UP-9).
///
/// Uploads run in the background while the app is open. They never block a
/// recording: the launch controller only adds items here and moves on.
class UploadEngine extends ChangeNotifier {
  UploadEngine({
    required AppStore store,
    required FotoshareApi api,
    Future<bool> Function()? wifiAvailable,
    String appVersion = '1.0.0',
  }) : _store = store,
       _api = api,
       _wifiAvailable = wifiAvailable ?? _defaultWifi,
       _appVersion = appVersion;

  final AppStore _store;
  final FotoshareApi _api;
  final Future<bool> Function() _wifiAvailable;
  final String _appVersion;

  List<VideoItem> _items = [];
  Pairing? _pairing;
  int _pairingRevision = 0;
  BoothStatus _status = BoothStatus(launched: false);
  Timer? _retryTimer;
  Timer? _heartbeatTimer;
  StreamSubscription<List<ConnectivityResult>>? _connectivity;
  bool _draining = false;
  bool _disposed = false;

  static const _heartbeatEvery = Duration(seconds: 60);
  static const _windowLength = Duration(minutes: 15);

  List<VideoItem> get items => List.unmodifiable(_items);

  Pairing? get pairing => _pairing;

  int get pendingCount =>
      _items.where((i) => i.uploadStatus.pending && i.rendered).length;

  int count(UploadStatus status) =>
      _items.where((i) => i.uploadStatus == status).length;

  static Future<bool> _defaultWifi() async {
    final status = await Connectivity().checkConnectivity();
    return status.contains(ConnectivityResult.wifi);
  }

  Future<void> load() async {
    _items = await _store.loadQueue();
    _connectivity ??= Connectivity().onConnectivityChanged.listen((_) {
      unawaited(drain());
    });
    _heartbeatTimer ??= Timer.periodic(_heartbeatEvery, (_) {
      unawaited(heartbeat());
    });
    notifyListeners();
    unawaited(drain());
  }

  Future<void> setPairing(
    Pairing? pairing, {
    bool requeueUnauthorized = true,
  }) async {
    _pairing = pairing;
    if (pairing == null) return;
    if (requeueUnauthorized) {
      _pairingRevision++;
      var changed = false;
      for (var index = 0; index < _items.length; index++) {
        final item = _items[index];
        if (item.uploadStatus != UploadStatus.notPaired) continue;
        _items[index] = _queuedForRetry(item);
        changed = true;
      }
      if (changed) await _persistAndNotify();
    }
    unawaited(drain());
    unawaited(heartbeat());
  }

  void setStatus(BoothStatus status) {
    _status = status;
    unawaited(heartbeat());
  }

  /// Adds or replaces a video and saves the queue.
  Future<void> put(VideoItem item) async {
    final index = _items.indexWhere((i) => i.mediaId == item.mediaId);
    if (index >= 0) {
      _items[index] = item;
    } else {
      _items.add(item);
    }
    await _persistAndNotify();
    unawaited(drain());
  }

  /// Merges render or Photos results into the latest queue entry.
  Future<void> patch(
    String mediaId,
    VideoItem Function(VideoItem) change,
  ) async {
    _replace(mediaId, change);
    await _persistAndNotify();
    await _deleteLocalCopyIfDone(mediaId);
    unawaited(drain());
  }

  /// Removes a video from the queue. Its files are the caller's business.
  Future<void> remove(String mediaId) async {
    _items.removeWhere((i) => i.mediaId == mediaId);
    await _persistAndNotify();
  }

  /// Puts a failed or unpaired video back in the queue (UP-8 "Retry").
  Future<void> retry(String mediaId) async {
    _replace(
      mediaId,
      (item) =>
          item.uploadStatus == UploadStatus.uploading ||
              item.uploadStatus == UploadStatus.uploaded
          ? item
          : _queuedForRetry(item),
    );
    await _persistAndNotify();
    unawaited(drain());
  }

  VideoItem _queuedForRetry(VideoItem item) => item.copyWith(
    uploadStatus: UploadStatus.queued,
    attempts: 0,
    clearReason: true,
  );

  /// Uploads every pending video, oldest first. Keeps the order when a video
  /// fails transiently, and retries later with backoff (UP-5).
  Future<void> drain() async {
    if (_draining || _disposed || _pairing == null) return;
    _draining = true;
    try {
      while (!_disposed) {
        final pairing = _pairing;
        if (pairing == null) break;
        final revision = _pairingRevision;
        final next = _items
            .where((i) => i.rendered && i.uploadStatus.pending)
            .firstOrNull;
        if (next == null) break;

        if (!await _wifiAvailable()) {
          await _setStatus(
            next.mediaId,
            UploadStatus.waitingNetwork,
            reason: 'Waiting for Wi-Fi',
          );
          _scheduleRetry(const Duration(seconds: 30));
          break;
        }

        await _setStatus(
          next.mediaId,
          UploadStatus.uploading,
          clearReason: true,
        );
        try {
          await _api.upload(
            pairing: pairing,
            item: next,
            file: File(next.finalPath!),
          );
        } on UploadProblem catch (problem) {
          if (problem.status == UploadStatus.notPaired &&
              revision != _pairingRevision) {
            // The rejected credentials have already been replaced.
            await _setStatus(
              next.mediaId,
              UploadStatus.queued,
              clearReason: true,
            );
            continue;
          }
          if (!problem.transient) {
            // Terminal: the same bytes would fail again. Move on and let the
            // operator inspect or retry this one.
            await _setStatus(
              next.mediaId,
              problem.status,
              reason: problem.message,
            );
            continue;
          }
          await _retryLater(next.mediaId, problem.status, problem.message);
          break;
        } on Object catch (error) {
          await _retryLater(
            next.mediaId,
            UploadStatus.waitingNetwork,
            'Waiting for network ($error)',
          );
          break;
        }
        await _finishUploaded(next.mediaId);
      }
    } on Object catch (error) {
      // Queue I/O or connectivity checks can also fail. Keep the worker alive.
      debugPrint('Could not process the upload queue: $error');
      _scheduleRetry(const Duration(seconds: 30));
    } finally {
      _draining = false;
    }
  }

  Future<void> _retryLater(
    String mediaId,
    UploadStatus status,
    String reason,
  ) async {
    var attempts = 0;
    _replace(mediaId, (item) {
      attempts = item.attempts + 1;
      return item.copyWith(
        attempts: attempts,
        uploadStatus: status,
        uploadReason: reason,
      );
    });
    _scheduleRetry(uploadRetryDelay(attempts));
    await _persistAndNotify();
  }

  void _scheduleRetry(Duration delay) {
    if (_disposed) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      unawaited(drain());
    });
  }

  Future<void> _finishUploaded(String mediaId) async {
    _replace(
      mediaId,
      (i) => i.copyWith(
        uploadStatus: UploadStatus.uploaded,
        attempts: 0,
        clearReason: true,
      ),
    );
    await _persistAndNotify();
    await _deleteLocalCopyIfDone(mediaId);
  }

  /// The app's copy of the video goes only when both the gallery save and the
  /// upload have succeeded (OUT-4, 9.1).
  Future<void> _deleteLocalCopyIfDone(String mediaId) async {
    final item = _items.where((i) => i.mediaId == mediaId).firstOrNull;
    if (item == null || !item.canDeleteLocalCopy) return;
    final path = item.finalPath;
    if (path != null) {
      final file = File(path);
      try {
        await file.delete();
      } on FileSystemException {
        if (await file.exists()) return;
      }
      _replace(
        mediaId,
        (current) => current.finalPath == path && current.canDeleteLocalCopy
            ? current.copyWith(clearFinal: true)
            : current,
      );
      await _persistAndNotify();
    }
  }

  Future<void> _setStatus(
    String mediaId,
    UploadStatus status, {
    String? reason,
    bool clearReason = false,
  }) async {
    _replace(
      mediaId,
      (i) => i.copyWith(
        uploadStatus: status,
        uploadReason: reason,
        clearReason: clearReason,
      ),
    );
    await _persistAndNotify();
  }

  void _replace(String mediaId, VideoItem Function(VideoItem) change) {
    final index = _items.indexWhere((i) => i.mediaId == mediaId);
    if (index >= 0) _items[index] = change(_items[index]);
  }

  Future<void> _persistAndNotify() async {
    final write = _store.saveQueue(_items);
    if (!_disposed) notifyListeners();
    await write;
  }

  // -- Heartbeat ------------------------------------------------------------

  /// Reports the booth to the server (UP-9). Failures are ignored: the next
  /// heartbeat tries again.
  Future<void> heartbeat() async {
    final pairing = _pairing;
    if (pairing == null || _disposed) return;
    final now = DateTime.now().toUtc();
    final pending = pendingCount;
    final String state;
    if (_status.launched) {
      state = 'monitoring';
    } else if (pending > 0) {
      state = 'finishing_uploads';
    } else {
      state = 'idle';
    }
    try {
      await _api.heartbeat(pairing, {
        'platform': 'ios',
        'state': state,
        'pendingUploads': pending,
        'appVersion': _appVersion,
        'windows': [
          if (_status.launched && _status.launchedAt != null)
            {
              'eventId': _status.eventId,
              'eventName': _status.eventName,
              'start': _status.launchedAt!.toUtc().toIso8601String(),
              'end': now.add(_windowLength).toIso8601String(),
              'graceEnd': now.add(_windowLength).toIso8601String(),
            },
        ],
      });
    } on Object {
      // Ignored by design.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    _heartbeatTimer?.cancel();
    _connectivity?.cancel();
    super.dispose();
  }
}
