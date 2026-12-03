// pcm_mic.dart — 폰 마이크 접근을 "작은 약속(PcmMic)" 뒤에 숨겨 둡니다.
// 실제 구현(RecordPcmMic)만 record 패키지를 쓰고, 시험할 때는 가짜 마이크로 바꿔 끼울 수 있어요.
//
// [7차 수정] 폰 스피커 소리를 못 듣고 "소리를 모으는 중 (0 / 8초)"에서 멈추던 원인
//   record 패키지는 기본값(audioInterruption: pause)으로
//     1) 녹음을 시작할 때 "오디오 포커스"를 가져가고 (→ 유튜브 플레이어가 멈추거나 소리가 줄고)
//     2) 유튜브가 재생되면서 포커스를 되찾으면 녹음을 "자동 일시정지" 합니다.
//   일시정지된 마이크는 소리 데이터를 한 바이트도 보내지 않아서 0초에서 영원히 기다렸어요.
//   → 포커스를 건드리지 않게(audioInterruption: none) 하고, 그래도 기기가 멈추면 바로 다시 켭니다.

import 'dart:async';
import 'dart:typed_data';

import 'package:record/record.dart';

abstract class PcmMic {
  /// 마이크 사용 권한을 확인하고, 없으면 폰이 허용 팝업을 띄웁니다.
  Future<bool> requestPermission();

  /// 16비트 PCM(모노) 소리 데이터를 흘려 보내기 시작합니다.
  Future<Stream<Uint8List>> start(int sampleRate);

  Future<void> stop();

  void dispose();
}

class RecordPcmMic implements PcmMic {
  RecordPcmMic([AudioRecorder? recorder]) : _recorder = recorder ?? AudioRecorder();

  final AudioRecorder _recorder;
  StreamSubscription<RecordState>? _stateSub;
  bool _running = false;

  @override
  Future<bool> requestPermission() => _recorder.hasPermission();

  @override
  Future<Stream<Uint8List>> start(int sampleRate) async {
    _running = true;
    final stream = await _recorder.startStream(
      RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: sampleRate,
        numChannels: 1,
        // 유튜브가 재생돼도 녹음을 멈추지 않고, 녹음이 유튜브 소리를 멈추게 하지도 않습니다.
        audioInterruption: AudioInterruptionMode.none,
        // 스피커 소리를 "그대로" 들어야 하므로 말소리 보정 기능은 모두 끕니다.
        // (자동 음량·잡음 제거가 켜지면 스피커 소리를 "잡음"으로 보고 깎아 버리는 기기가 있어요.
        //  소리 크기는 앱이 직접 키워서 보냅니다 → mic_audio_source.dart)
        autoGain: false,
        echoCancel: false,
        noiseSuppress: false,
        androidConfig: const AndroidRecordConfig(
          // 통화용·음성인식용 처리가 붙지 않는 "그냥 마이크"
          audioSource: AndroidAudioSource.mic,
        ),
        iosConfig: const IosRecordConfig(
          // 아이폰: 녹음 중에도 영상 소리를 (수화기가 아니라) 스피커로, 다른 소리와 섞어서 재생
          categoryOptions: [
            IosAudioCategoryOption.defaultToSpeaker,
            IosAudioCategoryOption.mixWithOthers,
          ],
        ),
      ),
    );

    // 그래도 기기·제조사 설정 때문에 일시정지되면 바로 다시 켭니다.
    await _stateSub?.cancel();
    _stateSub = _recorder.onStateChanged().listen((state) {
      if (state == RecordState.pause && _running) {
        unawaited(_recorder.resume().catchError((Object _) {}));
      }
    });
    return stream;
  }

  @override
  Future<void> stop() async {
    _running = false;
    await _stateSub?.cancel();
    _stateSub = null;
    await _recorder.stop();
  }

  @override
  void dispose() {
    _running = false;
    unawaited(_stateSub?.cancel());
    _stateSub = null;
    _recorder.dispose();
  }
}
