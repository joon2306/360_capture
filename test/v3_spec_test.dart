import 'dart:async';
import 'dart:io';

import 'package:booth_camera/models/capture_settings.dart';
import 'package:booth_camera/models/render_plan.dart';
import 'package:booth_camera/screens/camera_settings_screen.dart';
import 'package:booth_camera/services/app_store.dart';
import 'package:booth_camera/services/booth_native.dart';
import 'package:booth_camera/services/fotoshare_api.dart';
import 'package:booth_camera/services/launch_controller.dart';
import 'package:booth_camera/services/upload_engine.dart';
import 'package:flutter/material.dart';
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

  group('Ultra-wide only capture (UW-4)', () {
    test('defaults to wide lens at 1.0x zoom', () {
      const settings = CameraSettings();
      expect(settings.lens, CameraLens.wide);
      expect(settings.zoom, 1.0);
    });

    test('saved standard lens settings migrate to wide at minimum zoom', () {
      final restored = CameraSettings.fromJson({
        'lens': 'standard',
        'zoom': 2.5,
      });
      expect(restored.lens, CameraLens.wide);
      expect(restored.zoom, 1.0);
    });

    test('saved wide lens settings keep their zoom', () {
      final restored = CameraSettings.fromJson({
        'lens': 'wide',
        'zoom': 1.35,
      });
      expect(restored.lens, CameraLens.wide);
      expect(restored.zoom, 1.35);
    });
  });

  group('60 fps stabilized capture & 0.5x minimum slow-mo (STAB-4)', () {
    test('0.25x is removed from speedChoices and 0.5x is the slowest', () {
      expect(speedChoices, isNot(contains(0.25)));
      expect(speedChoices.first, 0.5);
      expect(speedChoices, [0.5, 1.0, 1.5, 2.0, 3.0, 4.0]);
    });

    test('captureFpsFor caps at 60 fps for any slow-mo speed', () {
      expect(captureFpsFor(0.25), 60);
      expect(captureFpsFor(0.5), 60);
      expect(captureFpsFor(1.0), 30);
      expect(captureFpsFor(2.0), 30);
    });

    test('template defaults use 0.5x slow-mo for 8.5 s recording / 17.5 s final', () {
      final defaults = CaptureSettings.templateDefaults(eventName: 'Noel');
      expect(defaults.recordingSeconds, closeTo(8.5, 1e-9));
      expect(defaults.slowestSpeed, 0.5);
      expect(defaults.segments[1].speed, 0.5);
      expect(defaults.finalSeconds, closeTo(17.5, 1e-9));
      expect(defaults.copyWith(reverse: false).finalSeconds, closeTo(8.75, 1e-9));
      expect(defaults.isValid, isTrue);
    });

    test('saved 0.25x segments migrate cleanly to 0.5x on load', () {
      final json = CaptureSettings.templateDefaults(eventName: 'Old').toJson();
      json['segments'] = [
        {'seconds': 3.0, 'speed': 1.0, 'rewindSpeed': 0.25},
        {'seconds': 2.0, 'speed': 0.25, 'rewindSpeed': 2.0},
      ];
      final restored = CaptureSettings.fromJson(json);
      expect(restored.segments[0].rewindSpeed, 0.5);
      expect(restored.segments[1].speed, 0.5);
      expect(restored.slowestSpeed, 0.5);
      expect(restored.isValid, isTrue);
    });
  });

  group('CameraInfo stabilization & diagnostics (STAB-5)', () {
    const native = MethodChannel('booth/native');

    tearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(native, null);
    });

    test('configureCamera parses stabilizationMode, resolution, fps, and distortion', () async {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (call) async {
        expect(call.method, 'configureCamera');
        return {
          'minZoom': 1.0,
          'maxZoom': 1.95,
          'wideAvailable': true,
          'stabilizationMode': 'cinematicExtendedEnhanced',
          'captureWidth': 1920,
          'captureHeight': 1080,
          'actualFps': 60,
          'distortionCorrectionEnabled': true,
        };
      });

      final info = await BoothNative.instance.configureCamera(
        lens: CameraLens.wide,
        zoom: 1.0,
        captureFps: 60,
      );

      expect(info.minZoom, 1.0);
      expect(info.maxZoom, 1.95);
      expect(info.wideAvailable, isTrue);
      expect(info.stabilizationMode, 'cinematicExtendedEnhanced');
      expect(info.captureWidth, 1920);
      expect(info.captureHeight, 1080);
      expect(info.actualFps, 60);
      expect(info.distortionCorrectionEnabled, isTrue);
    });

    test('configureCamera defaults stabilization & diagnostics when omitted', () async {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (call) async {
        expect(call.method, 'configureCamera');
        return {
          'minZoom': 1.0,
          'maxZoom': 1.95,
          'wideAvailable': true,
        };
      });

      final info = await BoothNative.instance.configureCamera(
        lens: CameraLens.wide,
        zoom: 1.0,
        captureFps: 60,
      );

      expect(info.minZoom, 1.0);
      expect(info.maxZoom, 1.95);
      expect(info.wideAvailable, isTrue);
      expect(info.stabilizationMode, 'off');
      expect(info.captureWidth, 0);
      expect(info.captureHeight, 0);
      expect(info.actualFps, 0);
      expect(info.distortionCorrectionEnabled, isFalse);
    });
  });

  group('Startup arm-flex suppression & pre-roll trim (FRAM-3, FRAM-4)', () {
    test('defaultMotionConfirmSeconds is 0.5 s', () {
      expect(defaultMotionConfirmSeconds, 0.5);
      expect(CaptureSettings.templateDefaults().motionConfirmSeconds, 0.5);
    });

    test('preRollTrimSeconds is 0.3 s', () {
      expect(preRollTrimSeconds, 0.3);
    });

    test('60 fps render plan trims first 18 pre-roll frames and keeps 17.5 s length', () {
      final defaults = CaptureSettings.templateDefaults(eventName: 'x');
      final plan = buildRenderPlan(defaults);

      expect(plan.captureFps, 60);
      expect(plan.frameCount, 525);
      expect(plan.seconds, closeTo(17.5, 1e-9));

      // 0.3 s * 60 fps = 18 pre-roll frames; total raw frames = 8.8 s * 60 = 528 (0..527).
      const preRollFrames = 18;
      const lastRawFrame = 527;
      expect(plan.sourceFrames.first, preRollFrames);
      expect(plan.sourceFrames.last, preRollFrames);
      for (final index in plan.sourceFrames) {
        expect(index, inInclusiveRange(preRollFrames, lastRawFrame));
      }
    });

    test('30 fps render plan trims first 9 pre-roll frames', () {
      final normalOnly = CaptureSettings(
        eventName: 'x',
        segments: const [Segment(seconds: 2, speed: 1, rewindSpeed: 1)],
        reverse: false,
      );
      final plan = buildRenderPlan(normalOnly);

      expect(plan.captureFps, 30);
      expect(plan.frameCount, 60);
      expect(plan.seconds, closeTo(2.0, 1e-9));
      // 0.3 s * 30 fps = 9 pre-roll frames; total raw frames = 2.3 s * 30 = 69 (0..68).
      expect(plan.sourceFrames.take(3).toList(), [9, 10, 11]);
      for (final index in plan.sourceFrames) {
        expect(index, inInclusiveRange(9, 68));
      }
    });

    test('LaunchController records recordingSeconds + preRollTrimSeconds', () async {
      final directory = await Directory.systemTemp.createTemp('booth-v3-test-');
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
      final store = await AppStore.open();
      await store.ensureDirs();
      await store.saveCaptureSettings(
        CaptureSettings.templateDefaults(eventName: 'Noel'),
      );

      final raw = File(p.join(directory.path, 'raw.mov'))
        ..writeAsStringSync('raw');
      final rendered = File(p.join(store.videosDir.path, 'rendered.mp4'))
        ..writeAsStringSync('mp4');

      const native = MethodChannel('booth/native');
      const motion = MethodChannel('booth/motion');
      final calls = <MethodCall>[];

      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        motion,
        (_) async => null,
      );
      binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'configureCamera':
            return {
              'minZoom': 1.0,
              'maxZoom': 1.95,
              'wideAvailable': true,
              'stabilizationMode': 'cinematicExtendedEnhanced',
              'captureWidth': 1920,
              'captureHeight': 1080,
              'actualFps': 60,
              'distortionCorrectionEnabled': true,
            };
          case 'record':
            return {'path': raw.path, 'recordedAtMillis': 0, 'flashOn': true};
          case 'render':
            return rendered.path;
          case 'saveToPhotos':
            return 'photos-1';
          default:
            return null;
        }
      });
      addTearDown(() {
        binding.defaultBinaryMessenger.setMockMethodCallHandler(native, null);
        binding.defaultBinaryMessenger.setMockMethodCallHandler(motion, null);
      });

      final uploads = UploadEngine(
        store: store,
        api: FotoshareApi(MockClient((_) async => http.Response('', 500))),
        wifiAvailable: () async => true,
      );
      addTearDown(uploads.dispose);

      final session = LaunchController(
        store: store,
        uploads: uploads,
        native: BoothNative.instance,
        settleSeconds: 1,
      );
      addTearDown(() async {
        await session.endEvent();
        session.dispose();
      });

      await session.start('Noel');
      await _waitUntil(() => session.phase == LaunchPhase.armed);
      session.recordNow();
      await _waitUntil(() => session.phase == LaunchPhase.review);

      final configureCall = calls.firstWhere((c) => c.method == 'configureCamera');
      expect(configureCall.arguments['lens'], 'wide');
      expect(configureCall.arguments['fps'], 60);

      final recordCall = calls.firstWhere((c) => c.method == 'record');
      expect(recordCall.arguments['seconds'], closeTo(8.8, 1e-9));

      final renderCall = calls.firstWhere((c) => c.method == 'render');
      final frameIndices = (renderCall.arguments['frameIndices'] as List).cast<int>();
      expect(frameIndices.first, 18);
      expect(frameIndices.last, 18);
    });
  });

  group('CameraSettingsScreen UI & preview config (UW-1, FRAM-1, FRAM-2)', () {
    const native = MethodChannel('booth/native');
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');

    Future<AppStore> openTestStore(WidgetTester tester, CaptureSettings captureSettings) async {
      return (await tester.runAsync(() async {
        final directory = Directory.systemTemp.createTempSync('booth-v3-ui-');
        addTearDown(() => directory.deleteSync(recursive: true));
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
        final store = await AppStore.open();
        await store.ensureDirs();
        await store.saveCaptureSettings(captureSettings);
        return store;
      }))!;
    }

    tearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(native, null);
    });

    testWidgets('hides lens toggle, shows safe-frame guide, and configures 60 fps for 0.5x', (tester) async {
      final store = await openTestStore(
        tester,
        CaptureSettings.templateDefaults(eventName: 'Noel'),
      );
      final calls = <MethodCall>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call);
        if (call.method == 'configureCamera') {
          return {
            'minZoom': 1.0,
            'maxZoom': 1.95,
            'wideAvailable': true,
            'stabilizationMode': 'cinematicExtendedEnhanced',
            'captureWidth': 1920,
            'captureHeight': 1080,
            'actualFps': 60,
            'distortionCorrectionEnabled': true,
          };
        }
        return null;
      });

      await tester.pumpWidget(
        MaterialApp(
          home: CameraSettingsScreen(
            store: store,
            native: BoothNative.instance,
            nativeSupported: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // UW-1: No Standard / Wide lens toggle.
      expect(find.text('Standard'), findsNothing);
      expect(find.text('Wide angle'), findsNothing);
      expect(find.text('FIELD OF VIEW'), findsNothing);

      // FRAM-2: Configured with wide lens at the event's 60 fps capture rate.
      final configureCall = calls.firstWhere((c) => c.method == 'configureCamera');
      expect(configureCall.arguments['lens'], 'wide');
      expect(configureCall.arguments['fps'], 60);

      // FRAM-1: Stabilized safe-frame guide is rendered over the preview.
      expect(find.byKey(const Key('stabilized-safe-frame-guide')), findsOneWidget);

      // FRAM-2: Enhanced stabilization status badge.
      expect(
        find.text('Ultra Wide · 60 fps · Enhanced Stabilization'),
        findsOneWidget,
      );
    });

    testWidgets('configures preview at 30 fps when event has no slow-mo segment', (tester) async {
      final store = await openTestStore(
        tester,
        CaptureSettings(
          eventName: 'Fast',
          segments: const [Segment(seconds: 3.0, speed: 1.0, rewindSpeed: 2.0)],
          reverse: true,
        ),
      );
      final calls = <MethodCall>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call);
        if (call.method == 'configureCamera') {
          return {
            'minZoom': 1.0,
            'maxZoom': 1.95,
            'wideAvailable': true,
            'stabilizationMode': 'cinematicExtended',
            'captureWidth': 1920,
            'captureHeight': 1080,
            'actualFps': 30,
            'distortionCorrectionEnabled': true,
          };
        }
        return null;
      });

      await tester.pumpWidget(
        MaterialApp(
          home: CameraSettingsScreen(
            store: store,
            native: BoothNative.instance,
            nativeSupported: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final configureCall = calls.firstWhere((c) => c.method == 'configureCamera');
      expect(configureCall.arguments['lens'], 'wide');
      expect(configureCall.arguments['fps'], 30);
      expect(
        find.text('Ultra Wide · 30 fps · Enhanced Stabilization'),
        findsOneWidget,
      );
    });

    for (final entry in <String, String>{
      'cinematicExtendedEnhanced': 'Ultra Wide · 60 fps · Enhanced Stabilization',
      'cinematicExtended': 'Ultra Wide · 60 fps · Enhanced Stabilization',
      'cinematic': 'Ultra Wide · 60 fps · Standard Stabilization',
      'standard': 'Ultra Wide · 60 fps · Standard Stabilization',
      'off': 'Ultra Wide · 60 fps · Stabilization Off',
    }.entries) {
      testWidgets('status badge renders ${entry.key} tier correctly', (tester) async {
        final store = await openTestStore(
          tester,
          CaptureSettings.templateDefaults(eventName: 'Noel'),
        );
        binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (call) async {
          if (call.method == 'configureCamera') {
            return {
              'minZoom': 1.0,
              'maxZoom': 1.95,
              'wideAvailable': true,
              'stabilizationMode': entry.key,
              'captureWidth': 1920,
              'captureHeight': 1080,
              'actualFps': 60,
              'distortionCorrectionEnabled': true,
            };
          }
          return null;
        });

        await tester.pumpWidget(
          MaterialApp(
            home: CameraSettingsScreen(
              store: store,
              native: BoothNative.instance,
              nativeSupported: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('camera-status-badge')), findsOneWidget);
        expect(find.text(entry.value), findsOneWidget);
      });
    }
  });
}
