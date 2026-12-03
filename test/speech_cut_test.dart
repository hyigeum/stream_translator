// [9차] 소리를 "말이 쉬는 틈"에서 자르는지 시험합니다. (폰·인터넷 없이 실행)
// 실행: flutter test

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_translator/core/speech_cut.dart';
import 'package:stream_translator/models/live_models.dart';
import 'package:stream_translator/services/mic_audio_source.dart';
import 'package:stream_translator/services/pcm_mic.dart';

const int rate = 16000;

/// 빠른 말 흉내: 0.12초 음절 + 0.03초 살짝 작아짐 을 되풀이. [pauseAt] 초에서 [pauseLen] 초 동안 쉼.
Uint8List fastSpeech(double seconds, {double? pauseAt, double pauseLen = 0.25}) {
  final out = BytesBuilder();
  var t = 0.0;
  void add(double sec, int amp) {
    final n = (sec * rate).round();
    final d = ByteData(n * 2);
    for (var i = 0; i < n; i++) {
      d.setInt16(i * 2, (amp * math.sin(i * 0.3)).round(), Endian.little);
    }
    out.add(d.buffer.asUint8List());
    t += sec;
  }

  while (t < seconds - 1e-9) {
    if (pauseAt != null && t >= pauseAt && t < pauseAt + pauseLen) {
      add(pauseLen, 40);
      continue;
    }
    add(0.12, 3000);
    add(0.03, 600);
  }
  return out.toBytes();
}

class StreamMic implements PcmMic {
  final StreamController<Uint8List> controller = StreamController<Uint8List>();

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<Stream<Uint8List>> start(int sampleRate) async => controller.stream;

  @override
  Future<void> stop() async {}

  @override
  void dispose() {}
}

void main() {
  test('정해진 길이 근처의 "쉬는 틈"을 찾는다', () {
    final pcm = fastSpeech(10.2, pauseAt: 9.1);
    final cut = findSpeechCut(blockLevels(pcm, rate), fromSeconds: 4.8, toSeconds: 10.05, silenceRms: 100);
    expect(cut, isNotNull);
    expect(cut!.isPause, isTrue);
    expect(cut.seconds, inInclusiveRange(9.1, 9.5));
  });

  test('틈이 없으면 null, 대신 가장 조용한 음절 사이를 돌려준다', () {
    final levels = blockLevels(fastSpeech(8.5), rate);
    expect(findSpeechCut(levels, fromSeconds: 4.8, toSeconds: 8.35, silenceRms: 100), isNull);
    final quiet = findSpeechCut(
      levels,
      fromSeconds: 7.0,
      toSeconds: 8.5,
      silenceRms: 100,
      preferPause: false,
      windowSeconds: 0.04,
    );
    expect(quiet, isNotNull);
    expect(quiet!.isPause, isFalse);
    expect(quiet.seconds, inInclusiveRange(7.0, 8.5));
  });

  test('말소리가 들린 시간: 조용한 구간 속 짧은 대답도 센다', () {
    final pcm = BytesBuilder()
      ..add(Uint8List(rate * 2 * 3)) // 3초 무음
      ..add(fastSpeech(0.6)); //       짧은 대답 0.6초
    final voiced = voicedSeconds(blockLevels(pcm.toBytes(), rate), 120);
    expect(voiced, greaterThan(0.25));
  });

  test('마이크: 8초가 지나도 말이 쉬는 틈에서 자르고, 틈이 없으면 끝을 겹쳐 보낸다', () async {
    var clock = DateTime(2026, 11, 30);
    final mic = StreamMic();
    final source = MicAudioSource(
      mic: mic,
      now: () => clock,
      sleep: (d) async {
        clock = clock.add(d);
        await Future<void>.delayed(Duration.zero);
      },
    );
    source.start();
    await pumpEventQueue();

    // 1) 9.1초에 쉼이 있는 10.5초 분량 → 9.1~9.5초 사이에서 잘림, 겹침 없음
    mic.controller.add(fastSpeech(10.5, pauseAt: 9.1));
    await pumpEventQueue();
    final a = await source.next(minSeconds: 8, maxSeconds: 30);
    expect(a!.endsAtPause, isTrue);
    expect(a.seconds, inInclusiveRange(9.1, 9.5));
    expect(a.leadOverlapSeconds, 0);

    // 2) 쉼 없이 계속 빠르게 말함 → 기다려 준 뒤 가장 조용한 곳에서 자르고, 다음 구간 앞에 0.5초 겹침
    final b0 = source.bufferedSeconds;
    mic.controller.add(fastSpeech(30));
    await pumpEventQueue();
    final b = await source.next(minSeconds: 8, maxSeconds: 12);
    expect(b!.endsAtPause, isFalse);
    expect(b.seconds, greaterThan(b0 + 6));
    final c = await source.next(minSeconds: 8, maxSeconds: 12);
    expect(c!.leadOverlapSeconds, closeTo(0.5, 0.01));
    source.stop();
  });

  test('번역에 실패한 구간은 되돌려 다음 구간과 합쳐 다시 보낸다 (마지막 구간만, 한 번)', () async {
    final mic = StreamMic();
    final source = MicAudioSource(mic: mic, sleep: (_) => Future<void>.delayed(Duration.zero));
    source.start();
    await pumpEventQueue();
    mic.controller.add(fastSpeech(3));
    await pumpEventQueue();

    final first = await source.next(minSeconds: 2, maxSeconds: 2);
    expect(source.bufferedSeconds, lessThan(3.0));
    expect(source.requeue(first!), isTrue);
    // 겹쳐 남겨 둔 끝부분은 한 번만 들어가므로, 되돌리면 처음 들은 3초 그대로가 됩니다.
    expect(source.bufferedSeconds, closeTo(3.0, 0.01));
    expect(source.requeue(first), isFalse); // 같은 덩어리를 두 번 되돌리지 않음
    source.stop();
  });

  test('겹쳐 보낸 구간의 첫 줄이 직전 줄을 되풀이하면 걸러 낸다', () {
    const prev = LivePair(source: '今日はみんなでゲームをやります', translation: '오늘은 다 같이 게임을 해요');
    expect(isRepeatOf(const LivePair(source: 'ゲームをやります', translation: '게임을 해요'), prev, overlapped: true), isTrue);
    expect(isRepeatOf(const LivePair(source: 'ゲームをやります', translation: '게임을 해요'), prev), isFalse);
    expect(isRepeatOf(const LivePair(source: 'はい', translation: '네'), const LivePair(source: 'はい', translation: '네')), isFalse);
    expect(isRepeatOf(const LivePair(source: '次は何？', translation: '다음은?'), prev, overlapped: true), isFalse);
  });
}
