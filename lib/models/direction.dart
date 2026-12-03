// direction.dart — 번역 방향(한→일 / 일→한)과, 방향에 따라 달라지는 값들.

enum Direction { koToJa, jaToKo }

extension DirectionInfo on Direction {
  String get sourceName => this == Direction.koToJa ? '한국어' : '일본어';
  String get targetName => this == Direction.koToJa ? '일본어' : '한국어';

  /// TTS(음성 합성)에서 쓰는 "번역된 언어"의 로케일 코드
  String get targetLocale => this == Direction.koToJa ? 'ja-JP' : 'ko-KR';

  /// 유튜브 자막 트랙을 고를 때 쓰는 "원문 언어" 코드
  String get sourceCode => this == Direction.koToJa ? 'ko' : 'ja';

  Direction get flipped =>
      this == Direction.koToJa ? Direction.jaToKo : Direction.koToJa;

  String get pronunciationRule => this == Direction.koToJa
      ? '번역문(일본어)을 한국어 화자가 읽을 수 있게 한글로 적기 (예: ありがとう → 아리가토)'
      : '번역문(한국어)을 일본어 화자가 읽을 수 있게 가타카나로 적기 (예: 감사합니다 → カムサハムニダ)';
}
