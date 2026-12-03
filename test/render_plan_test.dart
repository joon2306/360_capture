import 'package:booth_camera/models/capture_settings.dart';
import 'package:booth_camera/models/render_plan.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final defaults = CaptureSettings.templateDefaults(eventName: 'x');

  test('forward normal segment uses every 4th captured frame at 120 fps', () {
    final plan = buildRenderPlan(defaults);
    // The first 90 output frames are segment A at 1×: 3 s of video.
    final a = plan.sourceFrames.take(90).toList();
    expect(a.first, 0);
    expect(a[1], 4);
    expect(a[2], 8);
    expect(a.last, closeTo(356, 1));
  });

  test('slow-mo segment uses every captured frame', () {
    final plan = buildRenderPlan(defaults);
    // Segment B: 240 output frames, one captured frame each, from frame 360.
    final b = plan.sourceFrames.sublist(90, 90 + 240);
    expect(b.first, 360);
    for (var i = 1; i < b.length; i++) {
      expect(b[i] - b[i - 1], 1, reason: 'frame $i');
    }
  });

  test(
    'rapid segment skips about 8 captured frames per output frame at 2×',
    () {
      final plan = buildRenderPlan(defaults);
      // 3.5 s at 2× does not divide into whole 30 fps frames, so a frame step
      // of 7 or 9 is the rounding, not an error.
      final c = plan.sourceFrames.sublist(330, 330 + 50);
      for (var i = 1; i < c.length; i++) {
        expect(c[i] - c[i - 1], inInclusiveRange(7, 9), reason: 'frame $i');
      }
    },
  );

  test('reverse pass ends on the first frame of the recording (CAP-11)', () {
    final plan = buildRenderPlan(defaults);
    expect(plan.sourceFrames.last, 0);
  });

  test('reverse pass starts from the end of the recording', () {
    final plan = buildRenderPlan(defaults);
    // The recording has 8.5 s × 120 frames, indexed from zero.
    expect(plan.sourceFrames[383], 1019);
  });

  test('reverse off stops after the forward pass', () {
    final plan = buildRenderPlan(defaults.copyWith(reverse: false));
    expect(plan.frameCount, 383);
    expect(plan.sourceFrames.last, lessThan(1020));
  });

  test('every frame index stays inside the recording', () {
    final plan = buildRenderPlan(defaults);
    for (final index in plan.sourceFrames) {
      expect(index, inInclusiveRange(0, 1019));
    }
  });

  test('rewind speed changes each play the boundary frame once', () {
    final rewind = buildRenderPlan(defaults).sourceFrames.skip(383);
    for (final boundary in [600, 360]) {
      expect(rewind.where((frame) => frame == boundary), hasLength(1));
    }
    expect(rewind, hasLength(262));
  });

  test('normal-only settings at 30 fps use every captured frame', () {
    final settings = CaptureSettings(
      eventName: 'x',
      segments: const [Segment(seconds: 2, speed: 1, rewindSpeed: 1)],
      reverse: false,
    );
    final plan = buildRenderPlan(settings);
    expect(plan.captureFps, 30);
    expect(plan.frameCount, 60);
    expect(plan.sourceFrames.take(3).toList(), [0, 1, 2]);
  });
}
