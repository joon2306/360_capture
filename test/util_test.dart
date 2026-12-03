import 'package:booth_camera/util.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('minutes and seconds parse and format (CAP-19, CAP-22)', () {
    expect(parseMinutesSeconds('2:50'), 170);
    expect(parseMinutesSeconds('0:50'), 50);
    expect(parseMinutesSeconds('12'), 12);
    expect(parseMinutesSeconds('2:75'), isNull);
    expect(parseMinutesSeconds(''), isNull);
    expect(formatMinutesSeconds(170), '2:50');
    expect(formatMinutesSeconds(5), '0:05');
  });

  test('UUIDs are version 4 and unique', () {
    final pattern = RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
    final ids = List.generate(50, (_) => newUuid());
    for (final id in ids) {
      expect(pattern.hasMatch(id), isTrue, reason: id);
    }
    expect(ids.toSet().length, 50);
  });
}
