// 마이크 방식 실시간 번역 시험 — "가짜 마이크 + 가짜 Gemini"로 시험해서 폰·인터넷·API 키가 필요 없어요.
// 실행: flutter test

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:stream_translator/core/app_exception.dart';
import 'package:stream_translator/core/wav.dart';
import 'package:stream_translator/models/direction.dart';
import 'package:stream_translator/models/live_models.dart';
import 'package:stream_translator/services/ai_agent.dart';
import 'package:stream_translator/services/live_session.dart';
import 'package:stream_translator/services/mic_audio_source.dart';
import 'package:stream_translator/services/pcm_mic.dart';

/// 폰 마이크 대신 쓰는 가짜 마이크. controller 에 넣은 소리가 그대로 "들린" 것처럼 흘러요.
class FakeMic implements PcmMic {
  FakeMic({this.allowed = true});

  final bool allowed;
  final StreamController<Uint8List> controller = StreamController<Uint8List>();
  bool stopped = false;
  bool disposed = false;
  int? startedRate;

  @override
  Future<bool> requestPermission() async => allowed;

  @override
  Future<Stream<Uint8List>> start(int sampleRate) async {
    startedRate = sampleRate;
    return controller.stream;
  }

  @override
  Future<void> stop() async {
    stopped = true;
  }

  @override
  void dispose() {
    disposed = true;
  }
}

Future<void> yieldSleep(Duration _) => Future<void>.delayed(Duration.zero);

/// [seconds]초 동안 이어지는 "소리 있음" (크기 [amp])
Uint8List tone(double seconds, int amp) {
  final samples = (seconds * 16000).round();
  final data = ByteData(samples * 2);
  for (var i = 0; i < samples; i++) {
    data.setInt16(i * 2, i.isEven ? amp : -amp, Endian.little);
  }
  return data.buffer.asUint8List();
}

/// [seconds]초 동안 이어지는 "무음"
Uint8List silence(double seconds) => Uint8List((seconds * 32000).round());

http.Response gemini(Object answer) {
  final body = jsonEncode({
    'candidates': [
      {
        'content': {
          'parts': [
            {'text': jsonEncode(answer)},
          ],
        },
      },
    ],
  });
  return http.Response.bytes(utf8.encode(body), 200);
}

/// 켜지기는 하는데 소리 데이터를 한 바이트도 안 보내는 마이크 (7차 이전의 "0 / 8초 무한 대기" 상황)
/// [workAfter] 번째로 켤 때부터는 [data] 를 보내요. (0 이면 끝까지 안 보냄)
class SilentMic implements PcmMic {
  SilentMic({this.workAfter = 0, this.data});

  final int workAfter;
  final Uint8List? data;
  int starts = 0;
  int stops = 0;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<Stream<Uint8List>> start(int sampleRate) async {
    starts++;
    if (workAfter > 0 && starts >= workAfter && data != null) {
      return Stream<Uint8List>.value(data!);
    }
    return StreamController<Uint8List>().stream; // 아무것도 안 옴
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  void dispose() {}
}

void main() {
  group('7차: 마이크 데이터가 안 들어올 때', () {
    late DateTime clock;
    DateTime now() => clock;
    Future<void> fakeSleep(Duration d) async {
      clock = clock.add(d);
      await Future<void>.delayed(Duration.zero);
    }

    setUp(() => clock = DateTime(2026, 11, 26));

    test('끝없이 기다리지 않고, 한 번 다시 켜 본 뒤 오류로 알린다', () async {
      final mic = SilentMic();
      final notes = <String>[];
      final source = MicAudioSource(mic: mic, onNote: notes.add, sleep: fakeSleep, now: now);

      await expectLater(
        source.next(minSeconds: 8, maxSeconds: 30),
        throwsA(isA<AppException>().having((e) => e.message, 'message', contains('들어오지 않아요'))),
      );
      expect(mic.starts, 2); // 처음 + 다시 켜기 1번
      expect(notes.any((n) => n.contains('다시 켜는 중')), isTrue);
    });

    test('다시 켠 뒤 소리가 오면 정상적으로 이어진다', () async {
      final mic = SilentMic(workAfter: 2, data: tone(2, 3000));
      final source = MicAudioSource(mic: mic, sleep: fakeSleep, now: now);

      final chunk = await source.next(minSeconds: 2, maxSeconds: 5);

      expect(chunk, isNotNull);
      expect(chunk!.seconds, closeTo(2, 0.001));
      expect(mic.starts, 2);
      expect(source.inputLevel, closeTo(3000, 1));
    });
  });

  test('작은 소리는 키우고, 이미 큰 소리는 그대로 둔다', () {
    final quiet = tone(0.1, 1000);
    final boosted = boostPcm16(quiet);
    expect(pcm16Rms(boosted), closeTo(8000, 1)); // 최대 8배
    expect(boosted.length, quiet.length);

    final loud = tone(0.1, 30000);
    expect(identical(boostPcm16(loud), loud), isTrue);
  });

  test('소리 크기 막대', () {
    expect(levelBar(0), '▯▯▯▯▯▯▯▯▯▯');
    expect(levelBar(6000), '▮▮▮▮▮▮▮▮▮▮');
    expect(levelBar(400).contains('▮'), isTrue);
    expect(levelBar(400).length, 10);
  });

  test('소리가 쌓이면 WAV 한 구간으로 돌려준다', () async {
    final mic = FakeMic();
    final source = MicAudioSource(mic: mic, sleep: yieldSleep);

    final future = source.next(minSeconds: 2, maxSeconds: 5);
    await pumpEventQueue(); // 마이크가 켜질 시간
    mic.controller.add(tone(2.5, 3000));
    final chunk = await future;

    expect(chunk, isNotNull);
    expect(chunk!.mimeType, 'audio/wav');
    expect(chunk.seconds, closeTo(2.5, 0.001));
    expect(chunk.bytes.length, 44 + 80000); // WAV 머리말 + 2.5초(16kHz·16비트)
    expect(mic.startedRate, 16000);
  });

  test('조용한 구간은 건너뛰고 말소리 구간만 돌려준다', () async {
    final mic = FakeMic();
    final notes = <String>[];
    final source = MicAudioSource(mic: mic, onNote: notes.add, sleep: yieldSleep);

    final future = source.next(minSeconds: 2, maxSeconds: 2);
    await pumpEventQueue();
    mic.controller.add(silence(2));
    mic.controller.add(tone(2, 3000));
    final chunk = await future;

    expect(chunk, isNotNull);
    expect(pcm16Rms(Uint8List.sublistView(chunk!.bytes, 44)), greaterThan(1000));
    expect(notes, hasLength(1)); // "조용해서 건너뛰었어요" 안내가 한 번
  });

  test('마이크 권한이 없으면 안내 오류', () async {
    final source = MicAudioSource(mic: FakeMic(allowed: false), sleep: yieldSleep);

    await expectLater(
      source.next(minSeconds: 1, maxSeconds: 2),
      throwsA(isA<AppException>().having((e) => e.message, 'message', contains('마이크 권한'))),
    );
  });

  test('번역이 밀리면 오래된 소리를 버리고 최근 소리를 남긴다', () async {
    final mic = FakeMic();
    final source = MicAudioSource(mic: mic, maxBufferSeconds: 3, sleep: yieldSleep);

    source.start();
    await pumpEventQueue();
    mic.controller.add(tone(2.5, 3000));
    mic.controller.add(tone(2.5, 3000));
    await pumpEventQueue();

    expect(source.droppedSeconds, closeTo(2.0, 0.01));
    expect(source.bufferedSeconds, closeTo(3.0, 0.01));
  });

  test('stop() 하면 마이크를 끄고, 이후 next() 는 null', () async {
    final mic = FakeMic();
    final source = MicAudioSource(mic: mic, sleep: yieldSleep);

    source.start();
    await pumpEventQueue();
    source.stop();
    await pumpEventQueue();

    expect(mic.stopped, isTrue);
    expect(mic.disposed, isTrue);
    expect(await source.next(minSeconds: 1, maxSeconds: 2), isNull);
  });

  test('마이크 소리 → 번역 → 자막 줄까지 이어지고, 소리는 WAV 로 보내진다', () async {
    final mic = FakeMic();
    final source = MicAudioSource(mic: mic, sleep: yieldSleep);

    String? sentMime;
    int? sentBytes;
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final parts = ((body['contents'] as List).first as Map)['parts'] as List;
      final inline = (parts.first as Map)['inline_data'] as Map;
      sentMime = inline['mime_type'] as String;
      sentBytes = base64Decode(inline['data'] as String).length;
      return gemini({
        'lines': [
          {'src': '안녕하세요', 'tr': 'こんにちは'},
        ],
        'carry': '',
      });
    });

    final got = <LivePair>[];
    late LiveSession session;
    session = LiveSession(
      agent: AiAgent(client: client, apiKey: 'k', models: ['m1'], sleep: (_) async {}),
      source: source,
      direction: Direction.koToJa,
      title: '시험 방송',
      chunkSeconds: 2,
      maxChunkSeconds: 2,
      startStatus: '마이크를 켜는 중...',
      onLine: (line) {
        got.add(line);
        session.stop(); // 한 줄 받으면 끝낸다
      },
      onStatus: (_) {},
    );

    final running = session.run();
    await pumpEventQueue();
    mic.controller.add(tone(2, 3000));
    await running;

    expect(got.single.translation, 'こんにちは');
    expect(sentMime, 'audio/wav');
    expect(sentBytes, 44 + 64000);
    expect(mic.stopped, isTrue);
  });
}
