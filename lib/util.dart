import 'dart:math';

extension FirstOrNullExtension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

final _random = Random.secure();

/// A random version 4 UUID, used as the media ID and the event ID (UP-1).
String newUuid() {
  final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  String hex(int from, int to) => bytes
      .sublist(from, to)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}

/// "1:05" for 65 seconds, "0:50" for 50 seconds.
String formatMinutesSeconds(double seconds) {
  final total = seconds.round();
  final minutes = total ~/ 60;
  final rest = (total % 60).toString().padLeft(2, '0');
  return '$minutes:$rest';
}

/// Parses "m:ss" or plain seconds. Returns null when it is not a time.
double? parseMinutesSeconds(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;
  final parts = trimmed.split(':');
  if (parts.length == 1) return double.tryParse(parts.first);
  if (parts.length != 2) return null;
  final minutes = int.tryParse(parts[0]);
  final seconds = int.tryParse(parts[1]);
  if (minutes == null || seconds == null || seconds < 0 || seconds > 59) {
    return null;
  }
  return minutes * 60.0 + seconds;
}
