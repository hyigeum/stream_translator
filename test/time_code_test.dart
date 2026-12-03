// 시간 글자("1:05") ↔ Duration 변환과 "지금 시각의 자막 줄 찾기" 테스트.
// 실행: flutter test

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_translator/core/time_code.dart';
import 'package:stream_translator/models/sub_line.dart';

void main() {
  test('시간 글자를 여러 형태로 읽는다', () {
    expect(parseTimeCode('0:12'), const Duration(seconds: 12));
    expect(parseTimeCode('01:05'), const Duration(minutes: 1, seconds: 5));
    expect(parseTimeCode('[12:34]'), const Duration(minutes: 12, seconds: 34));
    expect(parseTimeCode('1:02:03'), const Duration(hours: 1, minutes: 2, seconds: 3));
    expect(parseTimeCode('75'), const Duration(seconds: 75));
    expect(parseTimeCode('0:05.5'), const Duration(milliseconds: 5500));
    expect(parseTimeCode(''), isNull);
    expect(parseTimeCode('abc'), isNull);
  });

  test('Duration 을 항상 시:분:초로 적는다 (0:00:00)', () {
    expect(formatTimeCode(Duration.zero), '0:00:00');
    expect(formatTimeCode(const Duration(seconds: 65)), '0:01:05');
    expect(formatTimeCode(const Duration(minutes: 20)), '0:20:00');
    expect(formatTimeCode(const Duration(hours: 1, minutes: 2, seconds: 3)), '1:02:03');
    expect(toOffsetString(const Duration(minutes: 5)), '300s');
  });

  test('재생 위치에 맞는 자막 줄을 찾는다', () {
    const lines = [
      SubLine(start: Duration(seconds: 2), original: 'a', translation: 'A'),
      SubLine(start: Duration(seconds: 10), original: 'b', translation: 'B'),
      SubLine(start: Duration(seconds: 20), original: 'c', translation: 'C'),
    ];
    expect(lineIndexAt(lines, Duration.zero), -1);
    expect(lineIndexAt(lines, const Duration(seconds: 2)), 0);
    expect(lineIndexAt(lines, const Duration(seconds: 15)), 1);
    expect(lineIndexAt(lines, const Duration(minutes: 5)), 2);
    expect(lineIndexAt(const [], const Duration(seconds: 1)), -1);
  });
}
