// 유튜브 탭 "번역 구간" 규칙 테스트 — 인터넷이 필요 없어요.
// 실행: flutter test

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_translator/core/app_exception.dart';
import 'package:stream_translator/core/clip_range.dart';

void main() {
  const max = Duration(minutes: 20);

  test('아무것도 안 적으면 처음부터 20분', () {
    final r = resolveClipRange(maxLength: max);
    expect(r.start, Duration.zero);
    expect(r.end, max);
    expect(r.trimmed, isFalse);
  });

  test('시작만 적으면 거기서부터 20분', () {
    final r = resolveClipRange(start: const Duration(minutes: 12, seconds: 30), maxLength: max);
    expect(r.toString(), '0:12:30 ~ 0:32:30');
  });

  test('끝을 적으면 그 구간, 20분을 넘으면 20분으로 줄인다', () {
    final a = resolveClipRange(
      start: const Duration(minutes: 5),
      end: const Duration(minutes: 9),
      maxLength: max,
    );
    expect(a.length, const Duration(minutes: 4));
    final b = resolveClipRange(
      start: const Duration(minutes: 5),
      end: const Duration(minutes: 40),
      maxLength: max,
    );
    expect(b.end, const Duration(minutes: 25));
    expect(b.trimmed, isTrue);
  });

  test('영상 길이를 넘지 않게 맞춘다', () {
    final r = resolveClipRange(
      start: const Duration(minutes: 50),
      videoLength: const Duration(minutes: 58),
      maxLength: max,
    );
    expect(r.end, const Duration(minutes: 58));
  });

  test('잘못된 구간은 안내와 함께 실패한다', () {
    expect(
      () => resolveClipRange(
        start: const Duration(minutes: 70),
        videoLength: const Duration(minutes: 60),
        maxLength: max,
      ),
      throwsA(isA<AppException>()),
    );
    expect(
      () => resolveClipRange(
        start: const Duration(minutes: 10),
        end: const Duration(minutes: 3),
        maxLength: max,
      ),
      throwsA(isA<AppException>()),
    );
  });

  test('시간 칸 읽기: 비면 null, 이상하면 안내', () {
    expect(readTimeField('', '시작'), isNull);
    expect(readTimeField('1:05:00', '시작'), const Duration(hours: 1, minutes: 5));
    expect(() => readTimeField('abc', '시작'), throwsA(isA<AppException>()));
  });
}
