// live_sound_source.dart — 실시간 번역이 "소리 구간"을 받아 오는 공급원들의 공통 약속.
//
// 공급원이 두 가지예요.
//   - MicAudioSource  : 폰 마이크로 "들리는 소리"를 받음 (유튜브 방송은 이 방식)
//   - LiveAudioSource : 공개된 HLS 재생목록(.m3u8) 주소에서 소리 조각을 받음

import 'dart:typed_data';

/// 번역기에 넘길 소리 한 덩어리
class AudioChunk {
  const AudioChunk({
    required this.bytes,
    required this.mimeType,
    required this.seconds,
    this.leadOverlapSeconds = 0,
    this.endsAtPause,
  });

  final Uint8List bytes;
  final String mimeType;

  /// 이 덩어리의 길이(초). [leadOverlapSeconds] 를 포함합니다.
  final double seconds;

  /// [9차] 앞 구간 끝과 겹쳐서 다시 보내는 앞부분 길이(초).
  /// 쉬지 않고 빠르게 말해 "말 사이 틈"에서 자르지 못했을 때, 잘린 낱말을 살리려고 겹쳐 보내요.
  final double leadOverlapSeconds;

  /// [9차] 말이 잠깐 쉬는 곳에서 잘랐는지 (true: 쉬는 곳 / false: 말 도중일 수 있음 / null: 모름 — 재생목록 방식)
  final bool? endsAtPause;

  /// 겹친 부분을 뺀 "새로 들은" 길이(초)
  double get newSeconds => seconds - leadOverlapSeconds;
}

abstract class LiveSoundSource {
  /// 소리 받기를 시작합니다. (여러 번 불러도 한 번만 시작)
  void start();

  /// 받기를 멈추고 자원을 정리합니다.
  void stop();

  /// 소리가 [minSeconds] 이상 쌓이면 최대 [maxSeconds] 만큼 꺼내 돌려줍니다.
  /// 끝났거나 stop() 되면 null. 받기에 실패하면 AppException.
  Future<AudioChunk?> next({required double minSeconds, required double maxSeconds});

  /// 지금 쌓여서 아직 번역 안 된 소리 길이(초)
  double get bufferedSeconds;

  /// 번역이 밀려서 버린 소리 길이(초)
  double get droppedSeconds;

  /// 소리가 더 오지 않고 끝났는지
  bool get isEnded;

  /// 지금 들리는 소리 크기 (RMS, 0~32767). 마이크가 아닌 공급원이거나 아직 소리가 없으면 null.
  double? get inputLevel;

  /// [9차] 방금 next() 로 꺼낸 덩어리를 번역하지 못했을 때 "맨 앞에 되돌려" 다음 덩어리와 합쳐 다시 보내게 합니다.
  /// (예전에는 실패한 구간을 그냥 버려서 그 사이의 말이 통째로 미번역으로 빠졌어요)
  /// 되돌렸으면 true. 마지막으로 꺼낸 덩어리가 아니거나 너무 밀려 있으면 false.
  bool requeue(AudioChunk chunk);
}
