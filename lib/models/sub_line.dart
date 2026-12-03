import '../core/time_code.dart';

/// 번역된 자막 한 줄 (시작 시각 + 원문 + 번역문). 유튜브 탭, 영상 파일 번역에서 씁니다.
class SubLine {
  const SubLine({
    required this.start,
    required this.original,
    required this.translation,
    this.end,
  });

  final Duration start;

  /// 이 줄이 끝나는 시각 (모르면 null → 다음 줄이 시작할 때까지로 봅니다)
  final Duration? end;
  final String original;
  final String translation;

  /// 화면에 보여줄 "시:분:초" (예: 0:01:05)
  String get timeLabel => formatTimeCode(start);
}

/// [position] 시각에 보여줄 줄의 번호를 찾습니다. (시작 시각이 position 이하인 마지막 줄) 없으면 -1.
int lineIndexAt(List<SubLine> lines, Duration position) {
  var lo = 0;
  var hi = lines.length - 1;
  var found = -1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    if (lines[mid].start <= position) {
      found = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return found;
}
