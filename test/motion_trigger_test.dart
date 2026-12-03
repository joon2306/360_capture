import 'package:booth_camera/models/motion_trigger.dart';
import 'package:flutter_test/flutter_test.dart';

/// Feeds [magnitude] every 10 ms for [duration] and returns the triggers.
int feedFor(MotionTrigger t, Duration start, Duration duration, double magnitude) {
  var fired = 0;
  for (var ms = 0; ms <= duration.inMilliseconds; ms += 10) {
    if (t.feed(start + Duration(milliseconds: ms), magnitude)) fired++;
  }
  return fired;
}

void main() {
  MotionTrigger newTrigger() => MotionTrigger(
        threshold: 0.6,
        confirm: const Duration(milliseconds: 300),
      );

  test('a knock shorter than the confirm time does not start a recording', () {
    final t = newTrigger();
    expect(feedFor(t, Duration.zero, const Duration(milliseconds: 100), 3.0), 0);
  });

  test('a sustained spin above the threshold starts a recording once', () {
    final t = newTrigger();
    final fired = feedFor(t, Duration.zero, const Duration(seconds: 2), 2.0);
    expect(fired, 1);
  });

  test('a spin just below the threshold does not start a recording', () {
    final t = newTrigger();
    expect(feedFor(t, Duration.zero, const Duration(seconds: 2), 0.59), 0);
  });

  test('after a trigger the arm must rest for 1 s before it re-arms', () {
    final t = newTrigger();
    feedFor(t, Duration.zero, const Duration(milliseconds: 400), 2.0);
    expect(t.ready, isFalse);

    // A short rest of 0.5 s is not enough.
    feedFor(t, const Duration(milliseconds: 400), const Duration(milliseconds: 500), 0);
    expect(t.ready, isFalse);

    // A full second of rest re-arms, and the next spin is reported.
    feedFor(t, const Duration(milliseconds: 900), const Duration(milliseconds: 1000), 0);
    expect(t.ready, isTrue);
    final next = feedFor(t, const Duration(seconds: 3), const Duration(milliseconds: 400), 2.0);
    expect(next, 1);
  });

  test('a long spin that continues does not record twice', () {
    final t = newTrigger();
    final fired = feedFor(t, Duration.zero, const Duration(seconds: 8), 2.0);
    expect(fired, 1);
  });

  test('reset makes the next spin trigger straight away', () {
    final t = newTrigger();
    feedFor(t, Duration.zero, const Duration(milliseconds: 400), 2.0);
    t.reset();
    expect(t.ready, isTrue);
  });
}
