import 'capture_settings.dart';

/// Frame rate of the final video (spec 8, step 2).
const int outputFps = 30;

/// Extra pre-roll captured at the start of every recording and trimmed by
/// [buildRenderPlan] to eliminate startup arm bounce (v3 FRAM-4).
const double preRollTrimSeconds = 0.3;

/// Capture frame rate for the slowest speed used (v3 STAB-4: capped at 60 fps).
int captureFpsFor(double slowestSpeed) {
  if (slowestSpeed < 1.0) return 60;
  return 30;
}

/// The frames of the final video, in playback order.
///
/// [sourceFrames] holds, for each output frame, the index of the captured
/// frame it shows. The native renderer reads the captured clip and writes
/// exactly these frames at [outputFps], so all the timing lives here, where it
/// can be tested without a phone.
class RenderPlan {
  const RenderPlan({required this.captureFps, required this.sourceFrames});

  final int captureFps;
  final List<int> sourceFrames;

  int get frameCount => sourceFrames.length;

  double get seconds => frameCount / outputFps;
}

/// Builds the frame plan for [settings] (spec section 6 shows the default).
///
/// Forward pass: each segment plays from its start at its speed. Reverse pass
/// (when on): the segments are walked from the last to the first, each from
/// its end back to its start at its rewind speed, so the video ends on the
/// first frame of the recording (CAP-11).
RenderPlan buildRenderPlan(CaptureSettings settings) {
  final captureFps = captureFpsFor(settings.slowestSpeed);
  final frames = <int>[];

  final preRollFrames = (preRollTrimSeconds * captureFps).round();
  final lastSourceFrame =
      ((settings.recordingSeconds + preRollTrimSeconds) * captureFps).round() -
          1;
  int indexAt(double recordingSeconds) =>
      (preRollFrames + (recordingSeconds * captureFps).round())
          .clamp(preRollFrames, lastSourceFrame);

  // Output time, in seconds, at which the next segment starts. Frame counts
  // come from rounding the cumulative output time, so the total stays exact
  // even when a segment does not divide evenly into 30 fps frames.
  double outputCursor = 0;
  int frameAt(double seconds) => (seconds * outputFps).round();

  var sourceStart = 0.0;
  for (final segment in settings.segments) {
    final first = frameAt(outputCursor);
    final last = frameAt(outputCursor + segment.forwardSeconds);
    final count = last - first;
    for (var k = 0; k < count; k++) {
      frames.add(indexAt(sourceStart + segment.seconds * k / count));
    }
    outputCursor += segment.forwardSeconds;
    sourceStart += segment.seconds;
  }

  if (settings.reverse) {
    var sourceEnd = settings.recordingSeconds;
    for (var i = settings.segments.length - 1; i >= 0; i--) {
      final segment = settings.segments[i];
      final first = frameAt(outputCursor);
      final last = frameAt(outputCursor + segment.rewindSeconds);
      final count = last - first;
      final sourceStart = sourceEnd - segment.seconds;
      final finalSegment = i == 0;
      final steps = finalSegment && count > 1 ? count - 1 : count;
      // The next segment owns the boundary frame. Keep rounding a sample
      // onto that frame from displaying it twice at the speed change.
      final firstAllowed = finalSegment ? preRollFrames : indexAt(sourceStart) + 1;
      final lastAllowed = indexAt(sourceEnd);
      for (var k = 0; k < count; k++) {
        if (finalSegment && k == count - 1) {
          frames.add(preRollFrames);
        } else {
          final sample = sourceEnd - segment.seconds * k / steps;
          frames.add(indexAt(sample).clamp(firstAllowed, lastAllowed));
        }
      }
      outputCursor += segment.rewindSeconds;
      sourceEnd = sourceStart;
    }
  }

  return RenderPlan(captureFps: captureFps, sourceFrames: frames);
}
