// lang_detect.dart — 글이 한국어인지 일본어인지 "글자 모양"으로 가려내는 작은 도구.
//
// 8차에서 추가: 번역 방향을 「한→일」로 둔 채 일본어 방송을 들으면
// "원문이 한국어가 아니어도 일본어로 번역하라"는 규칙 때문에 일본어가 그대로 나오던 문제가 있었어요.
// 이제 말소리·자막의 언어를 보고 "반대 언어"로 번역하고, 번역문이 원문과 같은 언어면 다시 번역합니다.

import '../models/direction.dart';

enum Lang { ko, ja, other }

/// 글자 수를 세어 언어를 짐작합니다.
///  - 한글이 가나보다 많으면 한국어
///  - 가나가 있거나, 한자만 있으면 일본어 (한국어 자막은 한자를 거의 쓰지 않아요)
///  - 그 밖(영어·숫자·기호뿐)은 other
Lang detectLang(String text) {
  var hangul = 0;
  var kana = 0;
  var kanji = 0;
  for (final r in text.runes) {
    if ((r >= 0xAC00 && r <= 0xD7A3) || (r >= 0x1100 && r <= 0x11FF) || (r >= 0x3130 && r <= 0x318F)) {
      hangul++;
    } else if ((r >= 0x3040 && r <= 0x30FF) || (r >= 0x31F0 && r <= 0x31FF) || (r >= 0xFF66 && r <= 0xFF9F)) {
      kana++;
    } else if (r >= 0x4E00 && r <= 0x9FFF) {
      kanji++;
    }
  }
  if (hangul == 0 && kana == 0 && kanji == 0) {
    return Lang.other;
  }
  if (hangul > kana) {
    return Lang.ko;
  }
  return Lang.ja;
}

/// 여러 줄을 합쳐 보고 언어를 짐작합니다. (앞쪽 [sample] 줄만 봐요)
Lang detectLangOfLines(Iterable<String> lines, {int sample = 60}) {
  return detectLang(lines.take(sample).join(' '));
}

/// 원문 언어에 맞는 번역 방향. 한국어/일본어가 아니면 null (사용자가 고른 방향을 그대로 씀)
Direction? directionForSource(Lang lang) {
  switch (lang) {
    case Lang.ko:
      return Direction.koToJa;
    case Lang.ja:
      return Direction.jaToKo;
    case Lang.other:
      return null;
  }
}

/// 번역이 "제대로 안 된" 줄인지 확인합니다.
///  - 번역이 비었거나
///  - 원문과 글자가 똑같거나 (공백·문장부호 무시)
///  - 번역문이 원문과 같은 언어(한↔일)로 쓰였으면 true
bool looksUntranslated(String source, String translation) {
  final tr = translation.trim();
  if (tr.isEmpty) {
    return true;
  }
  final src = source.trim();
  if (src.isEmpty) {
    return false; // 원문을 모르면 판단하지 않음
  }
  if (_squash(src) == _squash(tr) && _squash(src).isNotEmpty) {
    final lang = detectLang(src);
    // "OK", "123" 처럼 바꿀 필요가 없는 글은 같아도 괜찮아요.
    return lang != Lang.other;
  }
  final srcLang = detectLang(src);
  final trLang = detectLang(tr);
  return srcLang != Lang.other && srcLang == trLang;
}

/// 번역문 언어에 맞는 TTS 로케일 (판단이 안 되면 [fallback])
String localeForText(String text, String fallback) {
  switch (detectLang(text)) {
    case Lang.ko:
      return 'ko-KR';
    case Lang.ja:
      return 'ja-JP';
    case Lang.other:
      return fallback;
  }
}

String _squash(String s) => s.replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '');
