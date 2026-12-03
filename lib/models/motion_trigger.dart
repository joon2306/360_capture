/// Decides when the arm has started spinning (spec LE-5 and LE-8).
///
/// Feed it gyroscope magnitudes with their timestamps. It returns true once
/// the rotation rate has stayed at or above [threshold] for [confirm]. After a
/// trigger it stays quiet until the rotation rate has been below the threshold
/// for [rearmQuiet], so one long spin cannot start two recordings.
class MotionTrigger {
  MotionTrigger({
    required this.threshold,
    required this.confirm,
    this.rearmQuiet = const Duration(seconds: 1),
  });

  final double threshold;
  final Duration confirm;
  final Duration rearmQuiet;

  Duration? _aboveSince;
  Duration? _belowSince;
  bool _ready = true;

  /// True when the next confirmed spin will be reported.
  bool get ready => _ready;

  /// Returns true exactly once per confirmed spin.
  bool feed(Duration time, double magnitude) {
    if (magnitude >= threshold) {
      _belowSince = null;
      _aboveSince ??= time;
      if (_ready && time - _aboveSince! >= confirm) {
        _ready = false;
        _aboveSince = null;
        return true;
      }
      return false;
    }

    _aboveSince = null;
    if (!_ready) {
      _belowSince ??= time;
      if (time - _belowSince! >= rearmQuiet) {
        _ready = true;
        _belowSince = null;
      }
    }
    return false;
  }

  /// Forgets the current state, for example when the event is launched.
  void reset() {
    _aboveSince = null;
    _belowSince = null;
    _ready = true;
  }
}
