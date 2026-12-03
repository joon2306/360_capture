import 'dart:async';
import 'dart:io';

import 'package:booth_camera/models/active_event.dart';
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

Future<void> _waitUntil(FutureOr<bool> Function() ready) async {
  final limit = DateTime.now().add(const Duration(seconds: 5));
  while (!await ready()) {
    if (DateTime.now().isAfter(limit)) fail('Timed out waiting for app state');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const native = MethodChannel('booth/native');
  const motion = MethodChannel('booth/motion');
  late Directory directory;
  late AppStore store;
  late UploadEngine uploads;
  late LaunchController session;
  late List<MethodCall> calls;
  late bool flashOn;
  late Map<String, Completer<void>> blocked;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('booth-session-test-');
    addTearDown(() => directory.delete(recursive: true));
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathChannel,
      (_) async => directory.path,
    );
    addTearDown(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pathChannel,
        null,
      ),
    );
    SharedPreferences.setMockInitialValues({});
    store = await AppStore.open();
    await store.ensureDirs();
    await store.saveCaptureSettings(
      CaptureSettings.templateDefaults(eventName: 'Noel')
          .copyWith(flashBrightness: 0.4),
    );

    calls = [];
    blocked = {};
    flashOn = true;
    final raw = File(p.join(directory.path, 'raw.mov'))
      ..writeAsStringSync('raw');
    final rendered = File(p.join(store.videosDir.path, 'rendered.mp4'))
      ..writeAsStringSync('mp4');
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(motion, (_) async => null);
    messenger.setMockMethodCallHandler(native, (call) async {
      calls.add(call);
      await blocked.remove(call.method)?.future;
      switch (call.method) {
        case 'configureCamera':
          return {'minZoom': 1.0, 'maxZoom': 5.0, 'wideAvailable': true};
        case 'record':
          return {'path': raw.path, 'recordedAtMillis': 0, 'flashOn': flashOn};
        case 'render':
          return rendered.path;
        case 'saveToPhotos':
          return 'photos-1';
        default:
          return null;
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(native, null);
      messenger.setMockMethodCallHandler(motion, null);
    });

    uploads = UploadEngine(
      store: store,
      api: FotoshareApi(MockClient((_) async => http.Response('', 500))),
      wifiAvailable: () async => true,
    );
    addTearDown(uploads.dispose);
    session = LaunchController(
      store: store,
      uploads: uploads,
      native: BoothNative.instance,
      settleSeconds: 1,
    );
    addTearDown(() async {
      await session.endEvent();
      session.dispose();
    });
  });

  Future<void> spin(double time) async {
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      motion.name,
      const StandardMethodCodec().encodeSuccessEnvelope({'t': time, 'v': 1.0}),
      null,
    );
  }

  Iterable<MethodCall> callsTo(String method) =>
      calls.where((call) => call.method == method);

  test('a spin records with the saved flash level and opens review', () async {
    await session.start('Noel');
    expect(session.phase, LaunchPhase.settling);
    await _waitUntil(() => session.phase == LaunchPhase.armed);

    await spin(0.5);
    await spin(0.9);
    await _waitUntil(() => session.phase == LaunchPhase.review);

    expect(callsTo('record').single.arguments['flashLevel'], 0.4);
    expect(session.flashUnavailable, isFalse);
    expect(session.reviewItem, isNotNull);
    expect(session.reviewItem!.eventId, session.event!.id);
    expect(session.reviewItem!.savedToGallery, isTrue);
    expect(session.reviewItem!.photosAssetId, 'photos-1');
    expect(session.captured, 1);
    expect(store.loadActiveEvent()!.lastNumber, 1);
  });

  test(
    'record now claims the armed phase before a second request can enter',
    () async {
      await session.start('Noel');
      await _waitUntil(() => session.phase == LaunchPhase.armed);
      session.recordNow();
      expect(session.phase, LaunchPhase.recording);
      session.recordNow();
      await _waitUntil(() => session.phase == LaunchPhase.review);

      expect(callsTo('record'), hasLength(1));
      expect(store.loadActiveEvent()!.lastNumber, 1);
      expect(session.captured, 1);
    },
  );

  test('pause waits for a starting camera before stopping it', () async {
    final configuring = blocked['configureCamera'] = Completer<void>();
    final starting = session.start('Noel');
    await _waitUntil(() => callsTo('configureCamera').isNotEmpty);
    final paused = session.pause();
    expect(session.phase, LaunchPhase.paused);
    expect(callsTo('stopCamera'), isEmpty);

    configuring.complete();
    await Future.wait([starting, paused]);
    expect(callsTo('stopCamera'), hasLength(1));
    expect(session.countdown, 1);
    expect(session.phase, LaunchPhase.paused);
  });

  test(
    'a quick resume waits for camera shutdown before reconfiguring',
    () async {
      await session.start('Noel');
      final stopping = blocked['stopCamera'] = Completer<void>();
      final paused = session.pause();
      final resumed = session.resume();
      await _waitUntil(() => callsTo('stopCamera').isNotEmpty);
      expect(session.phase, LaunchPhase.paused);
      expect(callsTo('configureCamera'), hasLength(1));
      stopping.complete();
      await Future.wait([paused, resumed]);
      expect(session.phase, LaunchPhase.settling);
      expect(callsTo('configureCamera'), hasLength(2));
    },
  );

  for (final step in ['record', 'render']) {
    test(
      'pausing during $step saves the take and shuts down capture',
      () async {
        final finishing = blocked[step] = Completer<void>();
        await session.start('Noel');
        await _waitUntil(() => session.phase == LaunchPhase.armed);
        session.recordNow();
        await _waitUntil(() => callsTo(step).isNotEmpty);

        await session.pause();
        expect(callsTo('stopCamera'), isEmpty);
        finishing.complete();
        await _waitUntil(() => callsTo('stopCamera').isNotEmpty);
        expect(session.phase, LaunchPhase.paused);
        expect(session.reviewItem, isNull);
        expect(session.captured, 1);
        expect(uploads.items.single.photosAssetId, 'photos-1');
      },
    );
  }

  for (final lit in [false, true]) {
    test(
      'the flash indicator uses native confirmation while recording ($lit)',
      () async {
        final finishing = blocked['record'] = Completer<void>();
        flashOn = lit;
        await session.start('Noel');
        await _waitUntil(() => session.phase == LaunchPhase.armed);
        session.recordNow();
        await _waitUntil(() => callsTo('record').isNotEmpty);
        expect(session.flashOn, isFalse);
        expect(session.flashUnavailable, isFalse);

        final id = callsTo('record').single.arguments['recordingId'];
        Future<void> report(bool? state) async {
          await binding.defaultBinaryMessenger.handlePlatformMessage(
            native.name,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('recordingFlash', {'recordingId': id, 'lit': state}),
            ),
            null,
          );
        }

        await report(lit);
        expect(session.phase, LaunchPhase.recording);
        expect(session.flashOn, lit);
        expect(session.flashUnavailable, !lit);
        await report(null);
        expect(session.flashOn, isFalse);

        finishing.complete();
        await _waitUntil(() => session.phase == LaunchPhase.review);
        expect(session.flashOn, isFalse);
        expect(session.flashUnavailable, !lit);
      },
    );
  }

  test('finishing the review settles the booth again (PV-4)', () async {
    await session.start('Noel');
    await _waitUntil(() => session.phase == LaunchPhase.armed);
    await spin(0.5);
    await spin(0.9);
    await _waitUntil(() => session.phase == LaunchPhase.review);

    await session.finishReview();
    expect(session.phase, LaunchPhase.settling);
    await _waitUntil(() => session.phase == LaunchPhase.armed);
  });

  test('no recording happens while the review is open (PV-3)', () async {
    await session.start('Noel');
    await _waitUntil(() => session.phase == LaunchPhase.armed);
    await spin(0.5);
    await spin(0.9);
    await _waitUntil(() => session.phase == LaunchPhase.review);

    await spin(2.0);
    await spin(2.5);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(callsTo('record'), hasLength(1));
    expect(session.phase, LaunchPhase.review);
  });

  test(
    'a pause keeps the event, stops the camera and ignores spins (NAV-2)',
    () async {
      await session.start('Noel');
      await _waitUntil(() => session.phase == LaunchPhase.armed);

      await session.pause();
      expect(session.phase, LaunchPhase.paused);
      expect(session.running, isTrue);
      expect(callsTo('stopCamera'), isNotEmpty);

      await spin(0.5);
      await spin(0.9);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(callsTo('record'), isEmpty);
    },
  );

  test('resume settles again with the same event and count (NAV-4)', () async {
    await session.start('Noel');
    await _waitUntil(() => session.phase == LaunchPhase.armed);
    await spin(0.5);
    await spin(0.9);
    await _waitUntil(() => session.phase == LaunchPhase.review);
    await session.finishReview();
    await _waitUntil(() => session.phase == LaunchPhase.armed);
    final id = session.event!.id;

    await session.pause();
    await session.resume();
    expect(session.phase, LaunchPhase.settling);
    await _waitUntil(() => session.phase == LaunchPhase.armed);
    expect(session.event!.id, id);
    expect(session.captured, 1);
  });

  test(
    'a running event survives a restart and reopens paused (NAV-7)',
    () async {
      final saved = ActiveEvent(
        id: 'event-saved',
        name: 'Noel',
        startedAt: DateTime.utc(2026, 12, 3, 9),
        lastNumber: 3,
      );
      await store.saveActiveEvent(saved);
      await uploads.put(
        VideoItem(
          mediaId: 'take-1',
          eventId: 'event-saved',
          eventName: 'Noel',
          fileName: 'take-1.mp4',
          recordedAt: DateTime.utc(2026, 12, 3, 9, 5),
          settings: CaptureSettings.templateDefaults(eventName: 'Noel'),
          number: 1,
        ),
      );

      final reopened = LaunchController(
        store: store,
        uploads: uploads,
        native: BoothNative.instance,
        settleSeconds: 1,
      )..restore();
      addTearDown(reopened.dispose);

      expect(reopened.running, isTrue);
      expect(reopened.phase, LaunchPhase.paused);
      expect(reopened.event!.name, 'Noel');
      expect(reopened.captured, 1);
      await reopened.endEvent();
      expect(reopened.running, isFalse);
    },
  );

  test(
    'a torch that cannot light the recording still records (FL-6)',
    () async {
      flashOn = false;
      await session.start('Noel');
      await _waitUntil(() => session.phase == LaunchPhase.armed);
      await spin(0.5);
      await spin(0.9);
      await _waitUntil(() => session.phase == LaunchPhase.review);

      expect(session.flashUnavailable, isTrue);
      expect(session.reviewItem, isNotNull);
    },
  );

  test('ending the event clears it for good (LE-10)', () async {
    await session.start('Noel');
    await _waitUntil(() => session.phase == LaunchPhase.armed);

    await session.endEvent();
    expect(session.phase, LaunchPhase.ended);
    expect(session.running, isFalse);
    expect(store.loadActiveEvent(), isNull);
    expect(callsTo('stopCamera'), isNotEmpty);
    expect(callsTo('clearPlaybackCache'), hasLength(1));
  });

  test('a deleted take no longer counts (PV-7)', () async {
    await session.start('Noel');
    await _waitUntil(() => session.phase == LaunchPhase.armed);
    await spin(0.5);
    await spin(0.9);
    await _waitUntil(() => session.phase == LaunchPhase.review);
    final take = session.reviewItem!;
    expect(session.captured, 1);

    await uploads.remove(take.mediaId);
    expect(session.captured, 0);
  });
}
