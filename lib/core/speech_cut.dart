// speech_cut.dart — [9차] 마이크 소리를 "말이 잠깐 쉬는 곳"에서 자르기 위한 작은 도구. (외부 패키지 없이 순수 Dart)
//
// 예전에는 소리를 정확히 8초마다 잘랐어요. 말이 빠르면 낱말 한가운데가 잘려
//   - 잘린 낱말이 앞 구간에도 뒤 구간에도 제대로 안 들려 빠지거나(스킵),
//   - 반쪽 낱말 때문에 문장이 엉뚱하게 이어져 오번역이 났어요.
// 이제 정해진 길이 근처에서 "가장 조용한 짧은 틈"을 찾아 그곳에서 자릅니다.
// 틈이 없으면(쉬지 않고 빠르게 말함) 가장 조용한 곳에서 자르고, 앞 구간 끝 약 0.5초를 다음 구간 앞에 겹쳐 보냅니다.

import 'dart:math' as math;
import 'dart:typed_data';

/// 소리 크기를 잴 작은 칸의 길이(초). 20ms 칸 여러 개를 묶어 "틈"을 찾습니다.
const double speechBlockSeconds = 0.02;

/// 16비트 PCM 을 20ms 칸으로 나눠 칸마다의 소리 크기(RMS)를 돌려줍니다.
List<double> blockLevels(Uint8List pcm, int sampleRate, {double blockSeconds = speechBlockSeconds}) {
  final perBlock = math.max(1, (sampleRate * blockSeconds).round());
  final samples = pcm.lengthInBytes ~/ 2;
  final data = ByteData.sublistView(pcm);
  final out = <double>[];
  for (var start = 0; start < samples; start += perBlock) {
    final end = math.min(samples, start + perBlock);
    var sum = 0.0;
    for (var i = start; i < end; i++) {
      final v = data.getInt16(i * 2, Endian.little);
      sum += v * v;
    }
    out.add(math.sqrt(sum / (end - start)));
  }
  return out;
}

/// 말소리가 들린 시간(초) — [threshold] 이상인 칸의 길이를 더합니다.
/// 예전처럼 "구간 전체의 평균 크기"로 판단하면, 조용한 구간 속 짧은 말("네", "えっ")을 통째로 버렸어요.
double voicedSeconds(List<double> levels, double threshold, {double blockSeconds = speechBlockSeconds}) {
  var n = 0;
  for (final l in levels) {
    if (l >= threshold) {
      n++;
    }
  }
  return n * blockSeconds;
}

/// 자를 곳을 찾은 결과
class SpeechCut {
  const SpeechCut({required this.seconds, required this.isPause});

  /// 앞에서부터 몇 초 지점에서 자르는지
  final double seconds;

  /// 말이 실제로 쉬는 틈에서 자르는지 (false 면 "그나마 가장 조용한 곳")
  final bool isPause;
}

/// [fromSeconds] ~ [toSeconds] 사이에서 자를 곳을 찾습니다.
///
///  - 약 [windowSeconds] 길이의 창을 밀며 평균 소리 크기를 잽니다.
///  - "틈" 기준: 말소리 크기(상위 25% 칸의 크기)의 [pauseRatio] 배 이하, 또는 [silenceRms] 이하
///  - 틈이 여러 개면 [toSeconds] 에 가장 가까운(= 가장 많이 담는) 틈을 고릅니다.
///  - 틈이 없으면 [preferPause] 가 false 일 때만 가장 조용한 곳을 돌려줍니다(isPause=false). true 면 null.
///    단, 그곳도 말소리 크기의 [quietRatio] 배보다 크면(어디나 똑같이 시끄러움) 자를 이유가 없으니 null.
SpeechCut? findSpeechCut(
  List<double> levels, {
  required double fromSeconds,
  required double toSeconds,
  required double silenceRms,
  bool preferPause = true,
  double windowSeconds = 0.12,
  double pauseRatio = 0.2,
  double quietRatio = 0.6,
  double blockSeconds = speechBlockSeconds,
}) {
  if (levels.isEmpty) {
    return null;
  }
  final win = math.max(1, (windowSeconds / blockSeconds).round());
  final first = math.max(0, (fromSeconds / blockSeconds).floor());
  final last = math.min(levels.length - win, (toSeconds / blockSeconds).floor() - win);
  if (last < first) {
    return null;
  }

  // 말소리 크기 기준: 조용하지 않은 칸들 중 상위 25% 지점
  final loud = [for (final l in levels) if (l > silenceRms) l]..sort();
  final speech = loud.isEmpty ? silenceRms : loud[math.min(loud.length - 1, (loud.length * 0.75).floor())];
  final pauseLevel = math.max(silenceRms, speech * pauseRatio);

  // 누적 합으로 창 평균을 빠르게 구합니다.
  final prefix = List<double>.filled(levels.length + 1, 0);
  for (var i = 0; i < levels.length; i++) {
    prefix[i + 1] = prefix[i] + levels[i];
  }
  double avg(int start) => (prefix[start + win] - prefix[start]) / win;

  int? bestPause;
  var quietest = first;
  var quietestLevel = double.infinity;
  for (var s = first; s <= last; s++) {
    final a = avg(s);
    if (a <= pauseLevel) {
      bestPause = s; // 뒤로 갈수록 덮어써서 "가장 늦은 틈"이 남아요
    }
    if (a <= quietestLevel) {
      // 똑같이 조용하면 뒤쪽(더 많이 담는 쪽)을 고릅니다.
      quietestLevel = a;
      quietest = s;
    }
  }
  double centerOf(int s) => (s + win / 2) * blockSeconds;
  if (bestPause != null) {
    return SpeechCut(seconds: centerOf(bestPause), isPause: true);
  }
  if (preferPause || quietestLevel > speech * quietRatio) {
    return null;
  }
  return SpeechCut(seconds: centerOf(quietest), isPause: false);
}
