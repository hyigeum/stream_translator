// [9차] 유튜브 자막 조각을 문장 단위로 합치는지 시험합니다.
// 실행: flutter test

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_translator/core/caption_merge.dart';
import 'package:stream_translator/models/caption_line.dart';

CaptionLine cap(double s, double e, String t) => CaptionLine(
      start: Duration(milliseconds: (s * 1000).round()),
      end: Duration(milliseconds: (e * 1000).round()),
      text: t,
    );

void main() {
  test('잘게 쪼개진 일본어 자동 자막을 쉼·문장 끝에서 끊어 합친다', () {
    final merged = mergeCaptionFragments([
      cap(0, 1.2, '今日はですね'),
      cap(1.2, 2.3, 'みなさんと一緒に'),
      cap(2.3, 3.1, 'ゲームを'),
      cap(3.1, 4.0, 'やっていきます'),
      cap(5.5, 6.0, 'はい'), //               1.5초 쉼 → 새 줄
      cap(6.0, 7.0, 'じゃあ始めましょう！'), // 문장 끝 → 끊김
      cap(7.0, 8.0, 'まず最初に'),
    ]);
    expect(merged.map((c) => c.text).toList(), [
      '今日はですね みなさんと一緒に ゲームを やっていきます',
      'はい じゃあ始めましょう！',
      'まず最初に',
    ]);
    expect(merged.first.start, Duration.zero);
    expect(merged.first.end, const Duration(seconds: 4));
  });

  test('앞 조각의 끝말을 다시 시작하는 겹침을 덜어 낸다', () {
    final merged = mergeCaptionFragments([
      cap(0, 1, '오늘은 여러분과'),
      cap(1, 2, '여러분과 함께 게임을'),
      cap(2, 3, '해 보겠습니다.'),
      cap(3, 4, '네'),
    ]);
    expect(merged.map((c) => c.text).toList(), ['오늘은 여러분과 함께 게임을 해 보겠습니다.', '네']);
  });

  test('너무 길어지면 정해진 글자 수에서 끊는다', () {
    final merged = mergeCaptionFragments(
      [for (var i = 0; i < 10; i++) cap(i * 0.5, i * 0.5 + 0.5, '第$i番目のテスト')],
      maxChars: 25,
    );
    expect(merged.length, greaterThan(3));
    expect(merged.every((c) => c.text.length <= 25), isTrue);
  });
}
