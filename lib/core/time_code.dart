// time_code.dart — "1:05" 같은 시간 글자와 Duration 을 서로 바꾸는 작은 도구.

/// "0:12", "01:05", "1:02:03", "75", "1:05.5", "[0:12]" → Duration. 못 읽으면 null.
Duration? parseTimeCode(String input) {
  final text = input.trim().replaceAll(RegExp(r'[\[\]\s]'), '');
  if (text.isEmpty) {
    return null;
  }
  final parts = text.split(':');
  if (parts.length > 3) {
    return null;
  }
  var seconds = 0.0;
  for (final p in parts) {
    final v = double.tryParse(p);
    if (v == null || v < 0) {
      return null;
    }
    seconds = seconds * 60 + v;
  }
  return Duration(milliseconds: (seconds * 1000).round());
}

/// Duration → "시:분:초" (예: 0:01:05, 1:02:03). 8차부터 항상 시간 자리까지 적어요.
String formatTimeCode(Duration d) {
  final total = d.inSeconds < 0 ? 0 : d.inSeconds;
  final h = total ~/ 3600;
  final m = ((total % 3600) ~/ 60).toString().padLeft(2, '0');
  final s = (total % 60).toString().padLeft(2, '0');
  return '$h:$m:$s';
}

/// Gemini 에 구간을 알려줄 때 쓰는 형식 (예: "300s")
String toOffsetString(Duration d) => '${d.inSeconds}s';
