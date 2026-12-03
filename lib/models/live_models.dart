// live_models.dart — 실시간 번역에서 오가는 작은 자료들.

/// 실시간 자막 한 줄 (들은 원문 + 번역문)
class LivePair {
  const LivePair({required this.source, required this.translation, this.at});

  final String source;
  final String translation;

  /// 방송을 듣기 시작한 뒤 이 말이 나온 대략의 시각 (모르면 null)
  final Duration? at;

  LivePair copyWith({String? source, String? translation, Duration? at}) => LivePair(
        source: source ?? this.source,
        translation: translation ?? this.translation,
        at: at ?? this.at,
      );
}

/// 소리 한 구간을 번역한 결과
class LiveChunkResult {
  const LiveChunkResult({required this.lines, this.carry = '', this.notes = ''});

  final List<LivePair> lines;

  /// 구간 끝에서 "말이 끝나지 않아" 다음 구간으로 넘기는 원문 조각
  final String carry;

  /// 지금까지 방송의 흐름 메모(화제·말하는 사람·고유명사 표기). 다음 구간에 그대로 넘겨 문맥을 이어 갑니다.
  final String notes;
}

/// [9차] 비교용으로 글을 다듬습니다 (공백·문장부호 빼기)
String _plain(String text) => text.replaceAll(RegExp(r'[\s、。，,．.！!？?…・「」『』“”"\x27~〜ー\-]'), '');

/// [9차] 구간을 겹쳐 보냈을 때 모델이 직전 자막의 끝을 다시 적은 줄인지 가립니다. (겹쳐 보낸 구간의 첫 줄만 검사)
///  - 원문이 직전 줄 원문과 같으면 → 반복
///  - 직전 줄 원문의 "끝부분"과 같으면 → 반복 (4글자 이상일 때만)
/// 겹치지 않은 구간은 같은 말이 진짜로 두 번 나온 것("はい", "はい")일 수 있어 거르지 않아요.
bool isRepeatOf(LivePair line, LivePair? previous, {bool overlapped = false}) {
  if (previous == null || !overlapped) {
    return false;
  }
  final a = _plain(line.source);
  final b = _plain(previous.source);
  if (a.isEmpty || b.isEmpty) {
    return false;
  }
  if (a == b) {
    return true;
  }
  return a.runes.length >= 4 && b.endsWith(a);
}
