import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:booth_camera/models/capture_settings.dart';
import 'package:booth_camera/models/video_item.dart';
import 'package:booth_camera/services/app_store.dart';
import 'package:booth_camera/services/booth_native.dart';
import 'package:booth_camera/services/fotoshare_api.dart';
import 'package:booth_camera/services/launch_controller.dart';
import 'package:booth_camera/services/upload_engine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

const _oldPairing = Pairing(
  address: 'http://192.168.1.20:8080',
  serverId: 'server',
  deviceToken: 'old',
);
const _newPairing = Pairing(
  address: 'http://192.168.1.20:8080',
  serverId: 'server',
  deviceToken: 'new',
);

VideoItem _video(String id, {String? path}) => VideoItem(
  mediaId: id,
  eventName: 'Event',
  fileName: '$id.mp4',
  recordedAt: DateTime.utc(2026, 12, 3),
  settings: CaptureSettings.templateDefaults(eventName: 'Event'),
  finalPath: path,
);

Future<void> _waitUntil(FutureOr<bool> Function() ready) async {
  final limit = DateTime.now().add(const Duration(seconds: 5));
  while (!await ready()) {
    if (DateTime.now().isAfter(limit)) {
      fail('Timed out waiting for app state');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late AppStore store;
  late File queueFile;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('booth-queue-test-');
    addTearDown(() => directory.delete(recursive: true));
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathChannel,
      (_) async => directory.path,
    );
    addTearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pathChannel,
        null,
      );
    });
    SharedPreferences.setMockInitialValues({});
    store = await AppStore.open();
    await store.ensureDirs();
    queueFile = File(p.join(store.root.path, 'queue.json'));
  });

  UploadEngine engine(MockClient client) {
    final engine = UploadEngine(
      store: store,
      api: FotoshareApi(client),
      wifiAvailable: () async => true,
    );
    addTearDown(client.close);
    addTearDown(engine.dispose);
    return engine;
  }

  File videoFile(String id) =>
      File(p.join(store.videosDir.path, '$id.mp4'))..writeAsStringSync(id);

  test(
    'overlapping saves persist the latest snapshot and recover from failure',
    () async {
      final items = [_video('first')];
      final first = store.saveQueue(items);
      items.add(_video('second'));
      final second = store.saveQueue(items);
      items.clear();
      await Future.wait([first, second]);
      expect((await store.loadQueue()).map((i) => i.mediaId), [
        'first',
        'second',
      ]);

      final blocked = Directory('${queueFile.path}.tmp')..createSync();
      await expectLater(
        store.saveQueue([]),
        throwsA(isA<FileSystemException>()),
      );
      expect((await store.loadQueue()).map((i) => i.mediaId), [
        'first',
        'second',
      ]);
      await blocked.delete();

      await store.saveQueue([_video('recovered')]);
      expect((await store.loadQueue()).single.mediaId, 'recovered');
    },
  );

  test(
    'legacy paths rebase and future writes use relative media paths',
    () async {
      final old = p.join(directory.path, 'old-container', 'Documents', 'booth');
      final video = _video('legacy').toJson()
        ..['rawPath'] = p.join(old, 'raw', 'clip.mov')
        ..['finalPath'] = p.join(old, 'videos', 'clip.mp4');
      final settings = video['settings']! as Map<String, Object?>
        ..['overlayPath'] = p.join(old, 'assets', 'overlay.png')
        ..['musicPath'] = p.join(old, 'assets', 'music.m4a');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('capture_settings', jsonEncode(settings));
      await queueFile.writeAsString(jsonEncode([video]));

      final item = (await store.loadQueue()).single;
      final capture = store.loadCaptureSettings()!;
      expect(item.rawPath, p.join(store.root.path, 'raw', 'clip.mov'));
      expect(item.finalPath, p.join(store.videosDir.path, 'clip.mp4'));
      expect(
        item.settings.overlayPath,
        p.join(store.assetsDir.path, 'overlay.png'),
      );
      expect(
        item.settings.musicPath,
        p.join(store.assetsDir.path, 'music.m4a'),
      );
      expect(capture.overlayPath, item.settings.overlayPath);
      expect(capture.musicPath, item.settings.musicPath);

      await store.saveCaptureSettings(capture);
      await store.saveQueue([item]);
      final storedSettings = jsonDecode(prefs.getString('capture_settings')!);
      final storedVideo =
          (jsonDecode(await queueFile.readAsString()) as List).single;
      expect(storedSettings['overlayPath'], p.join('assets', 'overlay.png'));
      expect(storedSettings['musicPath'], p.join('assets', 'music.m4a'));
      expect(storedVideo['rawPath'], p.join('raw', 'clip.mov'));
      expect(storedVideo['finalPath'], p.join('videos', 'clip.mp4'));
      // Thumbnails are kept after the app's video copy is removed, so they must
      // survive an app update too (v2 section 7).
      expect(storedVideo['thumbPath'], isNull);
      expect(storedVideo['settings'], storedSettings);
      expect((await store.loadQueue()).single.finalPath, item.finalPath);
    },
  );

  test(
    'a malformed upload reply puts the video back in the retry queue',
    () async {
      final uploads = engine(
        MockClient((request) async {
          if (request.url.path != '/api/uploads') return http.Response('', 200);
          return http.Response(
            '{"uploadId":"u","receivedBytes":"invalid"}',
            201,
          );
        }),
      );
      await uploads.put(_video('malformed', path: videoFile('malformed').path));
      await uploads.setPairing(_oldPairing);
      await _waitUntil(
        () async => (await store.loadQueue()).single.attempts == 1,
      );
      expect(uploads.items.single.uploadStatus, UploadStatus.waitingNetwork);
      expect(uploads.pendingCount, 1);
    },
  );

  test(
    're-pairing retries stored and in-flight authorization failures',
    () async {
      final oldResponse = Completer<http.Response>();
      final started = Completer<void>();
      final credentials = <String?>[];
      final uploads = engine(
        MockClient((request) async {
          if (request.url.path != '/api/uploads') return http.Response('', 200);
          final auth = request.headers['Authorization'];
          credentials.add(auth);
          if (auth == 'Bearer old') {
            started.complete();
            return oldResponse.future;
          }
          return http.Response('{"alreadyUploaded":true}', 200);
        }),
      );
      await uploads.put(_video('in-flight', path: videoFile('in-flight').path));
      await uploads.put(
        _video(
          'stopped',
          path: videoFile('stopped').path,
        ).copyWith(uploadStatus: UploadStatus.notPaired),
      );
      await uploads.setPairing(_oldPairing, requeueUnauthorized: false);
      await started.future.timeout(const Duration(seconds: 5));
      await uploads.setPairing(_newPairing);
      oldResponse.complete(http.Response('{}', 401));
      await _waitUntil(
        () async => (await store.loadQueue()).every(
          (item) => item.uploadStatus == UploadStatus.uploaded,
        ),
      );
      expect(credentials, ['Bearer old', 'Bearer new', 'Bearer new']);
    },
  );

  test(
    'the first spin records and a queue write failure rearms the booth',
    () async {
      final uploads = engine(MockClient((_) async => http.Response('', 500)));
      final raw = videoFile('raw');
      Directory('${queueFile.path}.tmp').createSync();

      const native = MethodChannel('booth/native');
      const motion = MethodChannel('booth/motion');
      final messenger = binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(motion, (_) async => null);
      messenger.setMockMethodCallHandler(native, (call) async {
        switch (call.method) {
          case 'record':
            return {'path': raw.path, 'recordedAtMillis': 0};
          case 'render':
            throw PlatformException(code: 'render-failed');
          default:
            return null;
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(native, null);
        messenger.setMockMethodCallHandler(motion, null);
      });

      final launch = LaunchController(
        store: store,
        uploads: uploads,
        native: BoothNative.instance,
        settleSeconds: 1,
      );
      addTearDown(() async {
        await launch.endEvent();
        launch.dispose();
      });
      Future<void> spin(double time) async {
        await messenger.handlePlatformMessage(
          motion.name,
          const StandardMethodCodec().encodeSuccessEnvelope({
            't': time,
            'v': 1.0,
          }),
          null,
        );
      }

      await launch.start('Event');
      await spin(0);
      await spin(0.4);
      expect(launch.phase, LaunchPhase.settling);
      await _waitUntil(() => launch.phase == LaunchPhase.armed);

      await spin(0.5);
      await spin(0.9);
      // The video is kept and review opens on it; the booth is not armed while
      // the review is open (v2 PV-3).
      await _waitUntil(() => launch.phase == LaunchPhase.review);
      expect(launch.message, contains('queue could not be saved'));
      expect(launch.reviewItem, isNotNull);
      expect(await raw.exists(), isTrue);
    },
  );

  test(
    'a Photos retry preserves upload progress and removes the local copy',
    () async {
      final uploads = engine(MockClient((_) async => http.Response('', 500)));
      final file = videoFile('saved');
      final item = _video(
        'saved',
        path: file.path,
      ).copyWith(uploadStatus: UploadStatus.uploaded);
      await uploads.put(item);

      await uploads.patch(
        item.mediaId,
        (current) => current.copyWith(savedToGallery: true, clearRaw: true),
      );

      final saved = (await store.loadQueue()).single;
      expect(saved.uploadStatus, UploadStatus.uploaded);
      expect(saved.savedToGallery, isTrue);
      expect(saved.finalPath, isNull);
      expect(await file.exists(), isFalse);
    },
  );
}
