import '../core/time_code.dart';

/// 유튜브 자막 한 줄 (시작 시각 + 글)
class CaptionLine {
  const CaptionLine({required this.start, required this.text, this.end});

  final Duration start;
  final Duration? end;
  final String text;

  /// 화면에 보여줄 "시:분:초" (예: 0:01:05)
  String get timeLabel => formatTimeCode(start);
}
