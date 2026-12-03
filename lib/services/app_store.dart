import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/active_event.dart';
import '../models/capture_settings.dart';
import '../models/video_item.dart';
import 'fotoshare_api.dart';

/// Everything the app keeps between launches: settings, the overlay and
/// music copies, the video queue and the pairing (spec 5, CAP-15, CAP-25).
class AppStore {
  AppStore._(this._prefs, this.root, this._secure);

  final SharedPreferences _prefs;
  final Directory root;
  final FlutterSecureStorage _secure;
  Future<void> _lastQueueWrite = Future<void>.value();

  static const _captureKey = 'capture_settings';
  static const _cameraKey = 'camera_settings';
  static const _activeEventKey = 'active_event';
  static const _secureServer = 'pairing.address';
  static const _secureServerId = 'pairing.serverId';
  static const _secureToken = 'pairing.deviceToken';

  static Future<AppStore> open() async {
    final prefs = await SharedPreferences.getInstance();
    final docs = await getApplicationDocumentsDirectory();
    final root = Directory(p.join(docs.path, 'booth'));
    await root.create(recursive: true);
    return AppStore._(
      prefs,
      root,
      const FlutterSecureStorage(
        iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
      ),
    );
  }

  Directory get videosDir => Directory(p.join(root.path, 'videos'));
  Directory get assetsDir => Directory(p.join(root.path, 'assets'));

  Future<void> ensureDirs() async {
    await videosDir.create(recursive: true);
    await assetsDir.create(recursive: true);
  }

  // -- Settings -------------------------------------------------------------

  CaptureSettings? loadCaptureSettings() {
    final raw = _prefs.getString(_captureKey);
    if (raw == null) return null;
    try {
      return CaptureSettings.fromJson(
        _mapSettingsPaths(
          (jsonDecode(raw) as Map).cast<String, Object?>(),
          _resolvePath,
        ),
      );
    } on Object {
      return null;
    }
  }

  Future<void> saveCaptureSettings(CaptureSettings settings) =>
      _prefs.setString(
        _captureKey,
        jsonEncode(_mapSettingsPaths(settings.toJson(), _storePath)),
      );

  CameraSettings loadCameraSettings() {
    final raw = _prefs.getString(_cameraKey);
    if (raw == null) return const CameraSettings();
    try {
      return CameraSettings.fromJson(
        (jsonDecode(raw) as Map).cast<String, Object?>(),
      );
    } on Object {
      return const CameraSettings();
    }
  }

  Future<void> saveCameraSettings(CameraSettings settings) =>
      _prefs.setString(_cameraKey, jsonEncode(settings.toJson()));

  // -- Running event --------------------------------------------------------

  /// The event that is running, or null. Kept so the event can be resumed
  /// after the app is closed or killed (NAV-7).
  ActiveEvent? loadActiveEvent() {
    final raw = _prefs.getString(_activeEventKey);
    if (raw == null) return null;
    try {
      return ActiveEvent.fromJson((jsonDecode(raw) as Map).cast<String, Object?>());
    } on Object {
      return null;
    }
  }

  Future<void> saveActiveEvent(ActiveEvent? event) => event == null
      ? _prefs.remove(_activeEventKey)
      : _prefs.setString(_activeEventKey, jsonEncode(event.toJson()));

  // -- Attachments ----------------------------------------------------------

  /// Copies the overlay into app storage (CAP-15). The copy gets a new name
  /// each time, so videos already queued keep the overlay they were made with.
  Future<String> importOverlay(File source) async {
    await ensureDirs();
    final target = p.join(
      assetsDir.path,
      'overlay-${DateTime.now().millisecondsSinceEpoch}.png',
    );
    await source.copy(target);
    return target;
  }

  Future<String> importMusic(File source) async {
    await ensureDirs();
    final ext = p.extension(source.path).toLowerCase();
    final target = p.join(
      assetsDir.path,
      'music-${DateTime.now().millisecondsSinceEpoch}$ext',
    );
    await source.copy(target);
    return target;
  }

  /// Removes attachment copies that no saved setting or queued video uses.
  Future<void> removeUnusedAssets({required Iterable<String?> inUse}) async {
    final keep = inUse.whereType<String>().map(p.normalize).toSet();
    if (!await assetsDir.exists()) return;
    await for (final entity in assetsDir.list()) {
      if (entity is File && !keep.contains(p.normalize(entity.path))) {
        await entity.delete();
      }
    }
  }

  // -- Persisted paths ------------------------------------------------------

  String? _storePath(String? path) {
    if (path == null || !p.isWithin(root.path, path)) return path;
    return p.relative(path, from: root.path);
  }

  String? _resolvePath(String? stored) {
    if (stored == null) return null;
    if (!p.isAbsolute(stored)) return p.normalize(p.join(root.path, stored));
    if (p.isWithin(root.path, stored)) return stored;

    // Legacy records contain absolute paths under the previous app container.
    final parts = p.split(p.normalize(stored));
    final booth = parts.lastIndexOf(p.basename(root.path));
    if (booth < 0 || booth + 2 >= parts.length) return stored;
    final folder = parts[booth + 1];
    if (folder != 'raw' && folder != 'videos' && folder != 'assets') {
      return stored;
    }
    return p.joinAll([root.path, ...parts.skip(booth + 1)]);
  }

  Map<String, Object?> _mapSettingsPaths(
    Map<String, Object?> json,
    String? Function(String?) mapPath,
  ) => {
    ...json,
    'overlayPath': mapPath(json['overlayPath'] as String?),
    'musicPath': mapPath(json['musicPath'] as String?),
  };

  Map<String, Object?> _mapVideoPaths(
    Map<String, Object?> json,
    String? Function(String?) mapPath,
  ) => {
    ...json,
    'rawPath': mapPath(json['rawPath'] as String?),
    'finalPath': mapPath(json['finalPath'] as String?),
    'thumbPath': mapPath(json['thumbPath'] as String?),
    'settings': _mapSettingsPaths(
      (json['settings'] as Map).cast<String, Object?>(),
      mapPath,
    ),
  };

  // -- Queue ----------------------------------------------------------------

  Future<List<VideoItem>> loadQueue() async {
    final file = File(p.join(root.path, 'queue.json'));
    if (!await file.exists()) return [];
    // A read can fail while a save is replacing the file (Windows refuses the
    // rename while a reader has it open). That is a transient error and must
    // not be treated as a damaged queue, so retry it first.
    final text = await _readWithRetry(file);
    try {
      final list = jsonDecode(text) as List<Object?>;
      return [
        for (final item in list)
          VideoItem.fromJson(
            _mapVideoPaths((item as Map).cast<String, Object?>(), _resolvePath),
          ),
      ];
    } on Object {
      // Only a file that cannot be parsed is set aside, so the booth keeps
      // running and the file stays for inspection.
      await file.rename(p.join(root.path, 'queue.damaged.json'));
      return [];
    }
  }

  Future<String> _readWithRetry(File file) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await file.readAsString();
      } on FileSystemException {
        if (attempt >= 4) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 40 * (attempt + 1)));
      }
    }
  }

  /// Writes the queue atomically, so a crash mid-write keeps the old copy.
  Future<void> saveQueue(List<VideoItem> items) async {
    final snapshot = jsonEncode([
      for (final item in items) _mapVideoPaths(item.toJson(), _storePath),
    ]);
    final write = _lastQueueWrite.then((_) => _writeQueue(snapshot));
    // Each caller still receives its own write error.
    _lastQueueWrite = write.catchError((Object _) {});
    await write;
  }

  Future<void> _writeQueue(String snapshot) async {
    await root.create(recursive: true);
    final file = File(p.join(root.path, 'queue.json'));
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(snapshot, flush: true);
    // Windows refuses to replace a file that a reader still has open, so give
    // the rename a few short retries before reporting the failure.
    for (var attempt = 0; ; attempt++) {
      try {
        await temp.rename(file.path);
        return;
      } on FileSystemException {
        if (attempt >= 4) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 40 * (attempt + 1)));
      }
    }
  }

  // -- Pairing --------------------------------------------------------------

  Future<Pairing?> loadPairing() async {
    try {
      final address = await _secure.read(key: _secureServer);
      final serverId = await _secure.read(key: _secureServerId);
      final token = await _secure.read(key: _secureToken);
      if (address == null || serverId == null || token == null) return null;
      return Pairing(address: address, serverId: serverId, deviceToken: token);
    } on Object {
      return null;
    }
  }

  Future<void> savePairing(Pairing pairing) async {
    await _secure.write(key: _secureServer, value: pairing.address);
    await _secure.write(key: _secureServerId, value: pairing.serverId);
    await _secure.write(key: _secureToken, value: pairing.deviceToken);
  }

  Future<void> clearPairing() async {
    await _secure.delete(key: _secureServer);
    await _secure.delete(key: _secureServerId);
    await _secure.delete(key: _secureToken);
  }
}
