// clip_range.dart — 유튜브 탭의 "번역할 구간(시작 ~ 끝)"을 정하는 규칙. 순수 Dart 라 테스트하기 쉬워요.
//
// 규칙
//  - 시작을 비우면 0:00 (영상 처음)
//  - 끝을 비우면 "시작 + 최대 길이(20분)"
//  - 끝을 적었는데 최대 길이보다 길면 "시작 + 최대 길이"로 줄입니다 (trimmed = true)
//  - 영상 길이를 알면 끝은 영상 길이를 넘지 않게 맞춥니다

import 'app_exception.dart';
import 'time_code.dart';

class ClipRange {
  const ClipRange(this.start, this.end, {this.trimmed = false});

  final Duration start;
  final Duration end;

  /// 끝을 적었는데 최대 길이를 넘어서 줄였는지
  final bool trimmed;

  Duration get length => end - start;

  @override
  String toString() => '${formatTimeCode(start)} ~ ${formatTimeCode(end)}';
}

/// 시작·끝 칸에 적힌 글자 → Duration. 비어 있으면 null, 못 읽으면 AppException.
Duration? readTimeField(String text, String label) {
  if (text.trim().isEmpty) {
    return null;
  }
  final d = parseTimeCode(text);
  if (d == null) {
    throw AppException('$label 위치를 0:00 / 12:30 / 1:05:00 처럼 적어 주세요. (지금: "${text.trim()}")');
  }
  return d;
}

ClipRange resolveClipRange({
  Duration? start,
  Duration? end,
  Duration? videoLength,
  required Duration maxLength,
}) {
  final s = start ?? Duration.zero;
  if (videoLength != null && videoLength > Duration.zero && s >= videoLength) {
    throw AppException(
      '시작 위치(${formatTimeCode(s)})가 영상 길이(${formatTimeCode(videoLength)})보다 뒤예요.',
    );
  }
  if (end != null && end <= s) {
    throw const AppException('끝 위치는 시작 위치보다 뒤여야 해요.');
  }
  var e = end ?? s + maxLength;
  var trimmed = false;
  if (e - s > maxLength) {
    e = s + maxLength;
    trimmed = true;
  }
  if (videoLength != null && videoLength > Duration.zero && e > videoLength) {
    e = videoLength;
  }
  return ClipRange(s, e, trimmed: trimmed);
}
