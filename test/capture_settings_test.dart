import 'package:booth_camera/models/capture_settings.dart';
import 'package:booth_camera/models/render_plan.dart';
import 'package:booth_camera/models/video_item.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CaptureSettings lengths (spec 5.2 to 5.4, section 6)', () {
    test('template defaults give 8.5 s recording and 17.5 s final video', () {
      final s = CaptureSettings.templateDefaults(eventName: 'Noel');
      expect(s.recordingSeconds, closeTo(8.5, 1e-9));
      expect(s.finalSeconds, closeTo(17.5, 1e-9));
      expect(s.reverse, isTrue);
      expect(s.isValid, isTrue);
    });

    test('turning reverse off gives 8.75 s', () {
      final s = CaptureSettings.templateDefaults(eventName: 'Noel')
          .copyWith(reverse: false);
      expect(s.finalSeconds, closeTo(8.75, 1e-9));
    });

    test('a 3.5 s segment at 4× shows 0.9 s in the final video', () {
      const seg = Segment(seconds: 3.5, speed: 4.0, rewindSpeed: 2.0);
      expect(seg.forwardSeconds.toStringAsFixed(1), '0.9');
    });

    test('capture frame rate follows the slowest speed used (CAP-9, v3 STAB-4)', () {
      final defaults = CaptureSettings.templateDefaults(eventName: 'x');
      expect(defaults.slowestSpeed, 0.5);
      expect(captureFpsFor(0.25), 60);
      expect(captureFpsFor(0.5), 60);
      expect(captureFpsFor(1.0), 30);
      final normalOnly = CaptureSettings(
        eventName: 'x',
        segments: const [Segment(seconds: 2, speed: 1, rewindSpeed: 1)],
        reverse: false,
      );
      expect(captureFpsFor(normalOnly.slowestSpeed), 30);
    });

    test('rewind speeds only count for the frame rate when reverse is on', () {
      final s = CaptureSettings(
        eventName: 'x',
        segments: const [Segment(seconds: 2, speed: 1, rewindSpeed: 0.5)],
        reverse: false,
      );
      expect(s.slowestSpeed, 1);
      expect(s.copyWith(reverse: true).slowestSpeed, 0.5);
    });
  });

  group('validation (CAP-1, CAP-6)', () {
    test('an empty event name is not valid', () {
      final s = CaptureSettings.templateDefaults(eventName: '   ');
      expect(s.isValid, isFalse);
    });

    test('an event name over 100 characters is not valid', () {
      final s = CaptureSettings.templateDefaults(eventName: 'a' * 101);
      expect(s.isValid, isFalse);
    });

    test('a segment outside 0.5–10 s is not valid', () {
      final s = CaptureSettings.templateDefaults(eventName: 'x').copyWith(
        segments: const [Segment(seconds: 11, speed: 1, rewindSpeed: 1)],
      );
      expect(s.isValid, isFalse);
    });

    test('more than six segments is not valid', () {
      final s = CaptureSettings.templateDefaults(eventName: 'x').copyWith(
        segments: List.filled(7, const Segment(seconds: 1, speed: 1, rewindSpeed: 1)),
      );
      expect(s.isValid, isFalse);
    });
  });

  test('settings survive a JSON round trip (settings survive a restart)', () {
    final original = CaptureSettings.templateDefaults(eventName: "Noel's 70th")
        .copyWith(
      overlayPath: '/a/overlay.png',
      overlayName: 'frame.png',
      musicPath: '/a/song.mp3',
      musicStartSeconds: 50,
      musicVolume: 0.5,
      musicFadeOut: false,
      motionThreshold: 1.2,
      motionConfirmSeconds: 0.5,
    );
    final restored = CaptureSettings.fromJson(original.toJson());
    expect(restored.eventName, "Noel's 70th");
    expect(restored.segments.length, 3);
    expect(restored.segments[1].speed, 0.5);
    expect(restored.overlayPath, '/a/overlay.png');
    expect(restored.musicStartSeconds, 50);
    expect(restored.musicVolume, 0.5);
    expect(restored.musicFadeOut, isFalse);
    expect(restored.motionThreshold, 1.2);
    expect(restored.motionConfirmSeconds, 0.5);
  });

  test('reset to template default keeps the name, attachments and music', () {
    final changed = CaptureSettings.templateDefaults(eventName: 'Party').copyWith(
      reverse: false,
      overlayPath: '/o.png',
      musicPath: '/m.mp3',
      musicStartSeconds: 30,
      musicVolume: 0.4,
    );
    final reset = changed.resetEffects();
    expect(reset.eventName, 'Party');
    expect(reset.reverse, isTrue);
    expect(reset.overlayPath, '/o.png');
    expect(reset.musicPath, '/m.mp3');
    expect(reset.musicStartSeconds, 30);
    expect(reset.musicVolume, 0.4);
    expect(reset.finalSeconds, closeTo(17.5, 1e-9));
  });

  test('speed labels match the spec wording', () {
    expect(speedLabel(0.25), 'Slow-mo 0.25×');
    expect(speedLabel(1), 'Normal 1×');
    expect(speedLabel(1.5), 'Rapid 1.5×');
    expect(speedLabel(4), 'Rapid 4×');
  });

  group('file names (OUT-2)', () {
    test('slug keeps letters and digits only', () {
      expect(slugify("Noel's 70th"), 'noel-s-70th');
      expect(slugify('  !!  '), 'event');
    });

    test('video file name uses the recording start time', () {
      final at = DateTime(2026, 12, 24, 20, 15, 33);
      expect(videoFileName('Noel 70th', at), 'noel-70th_20261224_201533.mp4');
    });
  });

  test('render plan default total matches the template (525 frames = 17.5 s)', () {
    final plan = buildRenderPlan(CaptureSettings.templateDefaults(eventName: 'x'));
    expect(plan.captureFps, 60);
    expect(plan.frameCount, 525);
    expect(plan.seconds, closeTo(17.5, 1e-9));
  });

  test('Save is enabled by the typed name on a fresh install (CAP-1)', () {
    final fresh = CaptureSettings.templateDefaults();
    expect(fresh.eventName, isEmpty);
    expect(fresh.canSaveWithName("Noel's 70th"), isTrue);
    expect(fresh.canSaveWithName('   '), isFalse);
    expect(fresh.canSaveWithName('x' * 101), isFalse);

    final saved = CaptureSettings.templateDefaults(eventName: 'Old name');
    expect(saved.canSaveWithName(''), isFalse);
  });
}
