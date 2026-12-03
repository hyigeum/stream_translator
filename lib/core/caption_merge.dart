// caption_merge.dart — [9차] 유튜브 자막 "조각"을 문장 단위로 합칩니다. (순수 Dart)
//
// 자동 생성 자막은 말이 빠르면 1~2초짜리 짧은 조각으로 잘게 나와요.
//   - 조각마다 번역하면 문장의 시작과 끝맺음이 다른 줄로 갈라져 문맥이 끊기고 오번역이 나요.
//   - 화면에서는 조각이 너무 빨리 바뀌어 읽기도 전에 지나가요.
// 그래서 번역 전에 조각을 이어 붙여 "한 문장(또는 숨 쉬는 단위)"으로 만듭니다.
//
// 끊는 곳 (먼저 걸리는 것)
//   1) 문장 끝 표시(。．.！!？?…) 로 끝남
//   2) 앞 조각이 끝나고 다음 조각까지 [gap] 이상 쉼
//   3) 합친 글이 [maxChars] 를 넘거나, 합친 길이가 [maxLength] 를 넘음
// 자동 자막에 자주 있는 "앞 조각 끝말을 다음 조각이 다시 시작하는" 겹침도 덜어 냅니다.

import '../models/caption_line.dart';

final RegExp _sentenceEnd = RegExp(r'[。．.！!？?…♪」』)\]]$');

/// 두 조각을 이을 때 사이에 띄어쓰기를 넣습니다. (일본어도 조각 사이를 한 칸 띄워야 읽기 쉬워요)
/// 앞 조각이 「、」 등으로 끝나거나 뒤 조각이 문장부호로 시작하면 붙여요.
String _join(String a, String b) {
  if (a.isEmpty) {
    return b;
  }
  if (b.isEmpty) {
    return a;
  }
  final glue = RegExp(r'[、，,\s]$').hasMatch(a) || RegExp(r'^[、。，,.！!？?…）)」』]').hasMatch(b);
  return glue ? '$a$b' : '$a $b';
}

/// [b] 앞부분이 [a] 끝부분을 되풀이하면 그 부분을 떼어 냅니다. (3글자 이상 겹칠 때만)
String stripRepeatedHead(String a, String b) {
  final maxK = a.length < b.length ? a.length : b.length;
  for (var k = maxK; k >= 3; k--) {
    if (a.endsWith(b.substring(0, k))) {
      return b.substring(k).trimLeft();
    }
  }
  return b;
}

/// 자막 조각들을 문장 단위로 합칩니다. 이미 문장 단위인 자막(사람이 만든 자막)은 거의 그대로 남아요.
List<CaptionLine> mergeCaptionFragments(
  List<CaptionLine> lines, {
  int maxChars = 44,
  Duration maxLength = const Duration(seconds: 7),
  Duration gap = const Duration(milliseconds: 1100),
}) {
  final out = <CaptionLine>[];
  CaptionLine? cur;

  void flush() {
    final c = cur;
    if (c != null && c.text.trim().isNotEmpty) {
      out.add(CaptionLine(start: c.start, end: c.end, text: c.text.trim()));
    }
    cur = null;
  }

  for (final line in lines) {
    final text = line.text.trim();
    if (text.isEmpty) {
      continue;
    }
    final c = cur;
    if (c == null) {
      cur = CaptionLine(start: line.start, end: line.end, text: text);
      if (_sentenceEnd.hasMatch(text)) {
        flush();
      }
      continue;
    }
    final piece = stripRepeatedHead(c.text, text);
    if (piece.isEmpty) {
      // 완전히 같은 말의 반복 → 끝 시각만 늘립니다.
      cur = CaptionLine(start: c.start, end: line.end ?? c.end, text: c.text);
      continue;
    }
    final prevEnd = c.end ?? line.start;
    final paused = line.start - prevEnd >= gap;
    final joined = _join(c.text, piece);
    final tooLong = joined.runes.length > maxChars || (line.end ?? line.start) - c.start > maxLength;
    if (paused || tooLong) {
      flush();
      cur = CaptionLine(start: line.start, end: line.end, text: piece);
    } else {
      cur = CaptionLine(start: c.start, end: line.end ?? c.end, text: joined);
    }
    if (_sentenceEnd.hasMatch(cur!.text)) {
      flush();
    }
  }
  flush();
  return out;
}
