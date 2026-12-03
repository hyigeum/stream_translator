// 언어 판별 테스트 — "원문 그대로 나오는 문제"를 잡아내는 규칙을 확인해요.
// 실행: flutter test

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_translator/core/lang_detect.dart';
import 'package:stream_translator/models/direction.dart';

void main() {
  test('글자 모양으로 한국어/일본어를 가린다', () {
    expect(detectLang('안녕하세요'), Lang.ko);
    expect(detectLang('だって、だって'), Lang.ja);
    expect(detectLang('速効遊和'), Lang.ja); // 한자만 있으면 일본어로 봄
    expect(detectLang('OK 123'), Lang.other);
    expect(detectLang('なんか確かに速効遊和に似てたような気がする'), Lang.ja);
  });

  test('자막 언어에 맞는 번역 방향', () {
    expect(directionForSource(Lang.ja), Direction.jaToKo);
    expect(directionForSource(Lang.ko), Direction.koToJa);
    expect(directionForSource(Lang.other), isNull);
    expect(detectLangOfLines(['えっ', 'そうなんだ', '[音楽]']), Lang.ja);
  });

  test('번역이 원문 그대로(같은 언어)면 "번역 안 됨"으로 본다', () {
    expect(looksUntranslated('だって、だって', 'だって、だって'), isTrue); // 스크린샷의 그 문제
    expect(looksUntranslated('だって、だって', 'だって だって'), isTrue);
    expect(looksUntranslated('そういう意識が先に出たの。', 'そういう意識が先に出たの'), isTrue);
    expect(looksUntranslated('今日はいい天気', '今日は天気がいいね'), isTrue); // 일본어 → 일본어
    expect(looksUntranslated('だって、だって', '그치만, 그치만'), isFalse);
    expect(looksUntranslated('안녕하세요', 'こんにちは'), isFalse);
    expect(looksUntranslated('OK', 'OK'), isFalse); // 바꿀 필요 없는 글
    expect(looksUntranslated('えっ', ''), isTrue); // 번역이 비었음
  });

  test('번역문 글자로 읽을 목소리를 고른다', () {
    expect(localeForText('그치만', 'ja-JP'), 'ko-KR');
    expect(localeForText('だって', 'ko-KR'), 'ja-JP');
    expect(localeForText('OK', 'ko-KR'), 'ko-KR');
  });
}
