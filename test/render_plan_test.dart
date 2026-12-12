import 'package:booth_camera/models/capture_settings.dart';
import 'package:booth_camera/models/render_plan.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final defaults = CaptureSettings.templateDefaults(eventName: 'x');

  test('forward normal segment uses every 2nd captured frame at 60 fps after pre-roll', () {
    final plan = buildRenderPlan(defaults);
    // The first 90 output frames are segment A at 1×: 3 s of video, starting at preRollFrames (18).
    final a = plan.sourceFrames.take(90).toList();
    expect(a.first, 18);
    expect(a[1], 20);
    expect(a[2], 22);
    expect(a.last, closeTo(196, 1));
  });

  test('slow-mo segment uses every captured frame at 0.5x / 60 fps', () {
    final plan = buildRenderPlan(defaults);
    // Segment B: 120 output frames (4.0 s at 30 fps), one captured frame each, from frame 198.
    final b = plan.sourceFrames.sublist(90, 90 + 120);
    expect(b.first, 198);
    for (var i = 1; i < b.length; i++) {
      expect(b[i] - b[i - 1], 1, reason: 'frame $i');
    }
  });

  test(
    'rapid segment skips about 4 captured frames per output frame at 2×',
    () {
      final plan = buildRenderPlan(defaults);
      // 3.5 s at 2× does not divide into whole 30 fps frames, so a frame step
      // of 3 or 5 is the rounding, not an error.
      final c = plan.sourceFrames.sublist(210, 210 + 50);
      for (var i = 1; i < c.length; i++) {
        expect(c[i] - c[i - 1], inInclusiveRange(3, 5), reason: 'frame $i');
      }
    },
  );

  test('reverse pass ends on the first trimmed frame of the recording (FRAM-4)', () {
    final plan = buildRenderPlan(defaults);
    expect(plan.sourceFrames.last, 18);
  });

  test('reverse pass starts from the end of the recording', () {
    final plan = buildRenderPlan(defaults);
    // The recording has 8.8 s × 60 frames (528 frames, 0..527).
    expect(plan.sourceFrames[263], 527);
  });

  test('reverse off stops after the forward pass', () {
    final plan = buildRenderPlan(defaults.copyWith(reverse: false));
    expect(plan.frameCount, 263);
    expect(plan.sourceFrames.last, lessThan(528));
  });

  test('every frame index stays inside the trimmed recording', () {
    final plan = buildRenderPlan(defaults);
    for (final index in plan.sourceFrames) {
      expect(index, inInclusiveRange(18, 527));
    }
  });

  test('rewind speed changes each play the boundary frame once', () {
    final rewind = buildRenderPlan(defaults).sourceFrames.skip(263);
    for (final boundary in [318, 198]) {
      expect(rewind.where((frame) => frame == boundary), hasLength(1));
    }
    expect(rewind, hasLength(262));
  });

  test('normal-only settings at 30 fps use every captured frame after 9 pre-roll frames', () {
    final settings = CaptureSettings(
      eventName: 'x',
      segments: const [Segment(seconds: 2, speed: 1, rewindSpeed: 1)],
      reverse: false,
    );
    final plan = buildRenderPlan(settings);
    expect(plan.captureFps, 30);
    expect(plan.frameCount, 60);
    expect(plan.sourceFrames.take(3).toList(), [9, 10, 11]);
  });
}
