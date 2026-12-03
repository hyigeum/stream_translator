// youtube_url.dart — 유튜브 주소에서 영상 ID(11자리)를 뽑는 작은 도구.
// 외부 패키지를 쓰지 않아서 테스트하기도 쉬워요.

/// 유튜브 주소(여러 형태) 또는 11자리 ID에서 영상 ID를 뽑습니다. 실패하면 null.
///  - https://www.youtube.com/watch?v=XXXXXXXXXXX
///  - https://youtu.be/XXXXXXXXXXX
///  - https://www.youtube.com/shorts/XXXXXXXXXXX
String? extractVideoId(String input) {
  final text = input.trim();
  if (RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(text)) {
    return text;
  }
  final match = RegExp(
    r'(?:youtu\.be/|[?&]v=|/shorts/|/embed/|/live/)([A-Za-z0-9_-]{11})',
  ).firstMatch(text);
  return match?.group(1);
}

/// Gemini에 넘길 때는 군더더기(추적 파라미터 등)를 뺀 표준 주소로 만듭니다.
String canonicalYoutubeUrl(String videoId) => 'https://www.youtube.com/watch?v=$videoId';

/// 유튜브 주소에 붙은 시작 시각(t=, start=)을 읽습니다. 없거나 못 읽으면 null.
///  - ...?t=754  /  ...&t=754s  /  ...?t=12m34s  /  ...?t=1h2m3s  /  ...#t=1:05  /  ...?start=90
Duration? extractStartTime(String input) {
  final m = RegExp(r'[?&#](?:t|start)=([0-9hms:.]+)').firstMatch(input.trim());
  if (m == null) {
    return null;
  }
  final v = m.group(1)!;
  if (RegExp(r'^\d+(?:\.\d+)?s?$').hasMatch(v)) {
    final seconds = double.parse(v.replaceAll('s', ''));
    return Duration(milliseconds: (seconds * 1000).round());
  }
  final hms = RegExp(r'^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?$').firstMatch(v);
  if (hms != null && v.isNotEmpty) {
    int part(int i) => int.tryParse(hms.group(i) ?? '') ?? 0;
    return Duration(hours: part(1), minutes: part(2), seconds: part(3));
  }
  if (RegExp(r'^\d+(?::\d{1,2}){1,2}$').hasMatch(v)) {
    var seconds = 0;
    for (final p in v.split(':')) {
      seconds = seconds * 60 + int.parse(p);
    }
    return Duration(seconds: seconds);
  }
  return null;
}
