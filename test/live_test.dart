// 실시간 번역 흐름 테스트 — "가짜 방송 서버 + 가짜 Gemini"로 시험해서 인터넷·API 키가 필요 없어요.
// 실행: flutter test

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:stream_translator/core/app_exception.dart';
import 'package:stream_translator/models/direction.dart';
import 'package:stream_translator/models/live_models.dart';
import 'package:stream_translator/services/ai_agent.dart';
import 'package:stream_translator/services/live_audio_source.dart';
import 'package:stream_translator/services/live_session.dart';

/// "소리 전용 조각"(ID3 꼬리표 + AAC) 흉내. 내용 바이트로 조각을 구분한다.
Uint8List fakeSegment(int n) => Uint8List.fromList([
      0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 0, // 빈 ID3
      0xFF, 0xF1, n, n, n, n,
    ]);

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

void main() {
  test('소리 받기: 마스터 재생목록 → 가벼운 재생목록 → 최근 조각부터 이어 붙인다', () async {
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/master.m3u8') {
        return http.Response(
          '#EXTM3U\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=900000,CODECS="avc1,mp4a"\nhigh.m3u8\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=100000,CODECS="avc1,mp4a"\nlow.m3u8\n',
          200,
        );
      }
      if (path == '/low.m3u8') {
        return http.Response(
          '#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXT-X-MEDIA-SEQUENCE:10\n'
          '#EXTINF:5.0,\ns10.aac\n#EXTINF:5.0,\ns11.aac\n#EXTINF:5.0,\ns12.aac\n#EXTINF:5.0,\ns13.aac\n'
          '#EXT-X-ENDLIST\n',
          200,
        );
      }
      final m = RegExp(r'^/s(\d+)\.aac$').firstMatch(path);
      if (m != null) {
        return http.Response.bytes(fakeSegment(int.parse(m.group(1)!)), 200);
      }
      return http.Response('not found', 404);
    });

    final source = LiveAudioSource(
      playlistUri: Uri.parse('https://live.test/master.m3u8'),
      client: client,
      sleep: (_) async {},
    );
    final chunk = await source.next(minSeconds: 8, maxSeconds: 60);

    // 처음에는 가장 최근 조각 2개(12, 13)부터 시작한다
    expect(chunk, isNotNull);
    expect(chunk!.mimeType, 'audio/aac');
    expect(chunk.seconds, 10.0);
    expect(chunk.bytes, [0xFF, 0xF1, 12, 12, 12, 12, 0xFF, 0xF1, 13, 13, 13, 13]);
    // 방송이 끝났고 남은 소리가 없으면 null
    expect(await source.next(minSeconds: 8, maxSeconds: 60), isNull);
    source.stop();
  });

  test('소리 받기: 재생목록이 계속 실패하면 안내 메시지와 함께 끝난다', () async {
    final client = MockClient((request) async => http.Response('gone', 403));
    final source = LiveAudioSource(
      playlistUri: Uri.parse('https://live.test/x.m3u8'),
      client: client,
      sleep: (_) async {},
    );
    await expectLater(
      source.next(minSeconds: 5, maxSeconds: 30),
      throwsA(isA<AppException>().having((e) => e.message, 'message', contains('403'))),
    );
  });

  test('실시간 번역: 끝나지 않은 말(carry)과 직전 자막을 다음 구간으로 넘긴다', () async {
    var playlistReads = 0;
    final prompts = <String>[];

    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/live.m3u8') {
        // 읽을 때마다 조각이 하나씩 늘어나고, 4번째에 방송이 끝난다
        playlistReads++;
        final count = playlistReads > 4 ? 4 : playlistReads;
        final b = StringBuffer('#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXT-X-MEDIA-SEQUENCE:0\n');
        for (var i = 0; i < count; i++) {
          b.write('#EXTINF:10.0,\ns$i.aac\n');
        }
        if (count == 4) {
          b.write('#EXT-X-ENDLIST\n');
        }
        return http.Response(b.toString(), 200);
      }
      if (path.endsWith('.aac')) {
        return http.Response.bytes(fakeSegment(1), 200);
      }
      // 그 외는 Gemini 요청
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final parts = ((body['contents'] as List).first as Map)['parts'] as List;
      prompts.add((parts[1] as Map)['text'] as String);
      if (prompts.length == 1) {
        return gemini({
          'lines': [
            {'src': '一つ目', 'tr': '첫 번째'},
          ],
          'carry': '二つ目の途中',
        });
      }
      return gemini({
        'lines': [
          {'src': '二つ目の途中です', 'tr': '두 번째입니다'},
        ],
        'carry': '',
      });
    });

    final got = <LivePair>[];
    final statuses = <String>[];
    final session = LiveSession(
      agent: AiAgent(client: client, apiKey: 'k', models: ['m1'], sleep: (_) async {}),
      source: LiveAudioSource(
        playlistUri: Uri.parse('https://live.test/live.m3u8'),
        client: client,
        sleep: (_) async {},
        primeSeconds: 20, // 시작할 때 최근 20초(조각 2개)부터 받는다
      ),
      direction: Direction.jaToKo,
      title: '시험 방송',
      chunkSeconds: 20,
      maxChunkSeconds: 20,
      onLine: got.add,
      onStatus: statuses.add,
    );
    await session.run();

    expect(got.map((l) => l.translation).toList(), ['첫 번째', '두 번째입니다']);
    expect(prompts.length, 2);
    expect(prompts[0], contains('시험 방송'));
    // 두 번째 요청에는 앞 구간의 자막과, 끝나지 않은 말이 들어 있어야 한다
    expect(prompts[1], contains('一つ目 → 첫 번째'));
    expect(prompts[1], contains('二つ目の途中'));
    expect(session.translatedSeconds, 40.0);
    expect(statuses.last, '방송이 끝났어요.');
  });
  test('소리 받기: 시작할 때는 방송 현재 시점에서 primeSeconds 만큼만 받는다', () async {
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/long.m3u8') {
        final b = StringBuffer('#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:100\n');
        for (var i = 100; i < 130; i++) {
          b.write('#EXTINF:2.0,\ns$i.aac\n');
        }
        b.write('#EXT-X-ENDLIST\n');
        return http.Response(b.toString(), 200);
      }
      final m = RegExp(r'^/s(\d+)\.aac$').firstMatch(path);
      return http.Response.bytes(fakeSegment(int.parse(m!.group(1)!)), 200);
    });
    final source = LiveAudioSource(
      playlistUri: Uri.parse('https://live.test/long.m3u8'),
      client: client,
      sleep: (_) async {},
      primeSeconds: 8,
    );
    final chunk = await source.next(minSeconds: 8, maxSeconds: 60);
    // 2초 조각 30개 중 마지막 4개(126~129)만
    expect(chunk!.seconds, 8.0);
    expect(chunk.bytes.where((b) => b != 0xFF && b != 0xF1).toSet(), {126, 127, 128, 129});
    source.stop();
  });

  test('소리 받기: 주소가 막히면 새 주소를 받아 끊긴 다음 조각부터 이어 받는다', () async {
    var oldReads = 0;
    var renewCalls = 0;
    final fetched = <String>[];
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/old.m3u8') {
        oldReads++;
        // 처음 두 번(형식 확인 + 조각 목록)만 통하고 그 뒤로는 막힌다
        if (oldReads > 2) {
          return http.Response('expired', 403);
        }
        return http.Response(
          '#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXT-X-MEDIA-SEQUENCE:10\n'
          '#EXTINF:5.0,\nold/s10.aac\n#EXTINF:5.0,\nold/s11.aac\n',
          200,
        );
      }
      if (path == '/new.m3u8') {
        return http.Response(
          '#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXT-X-MEDIA-SEQUENCE:10\n'
          '#EXTINF:5.0,\nnew/s10.aac\n#EXTINF:5.0,\nnew/s11.aac\n'
          '#EXTINF:5.0,\nnew/s12.aac\n#EXTINF:5.0,\nnew/s13.aac\n#EXT-X-ENDLIST\n',
          200,
        );
      }
      fetched.add(path);
      final m = RegExp(r'/s(\d+)\.aac$').firstMatch(path);
      return http.Response.bytes(fakeSegment(int.parse(m!.group(1)!)), 200);
    });
    final source = LiveAudioSource(
      playlistUri: Uri.parse('https://live.test/old.m3u8'),
      client: client,
      sleep: (_) async {},
      renew: () async {
        renewCalls++;
        return Uri.parse('https://live.test/new.m3u8');
      },
    );
    final chunk = await source.next(minSeconds: 20, maxSeconds: 60);
    expect(renewCalls, 1);
    // 이미 받은 10, 11 은 다시 받지 않고 12, 13 만 새 주소에서 받는다
    expect(fetched, ['/old/s10.aac', '/old/s11.aac', '/new/s12.aac', '/new/s13.aac']);
    expect(chunk!.seconds, 20.0);
    source.stop();
  });

  test('소리 받기: 새 주소를 받아도 계속 막히면 정해진 횟수 뒤에 그만둔다', () async {
    var renewCalls = 0;
    final source = LiveAudioSource(
      playlistUri: Uri.parse('https://live.test/x.m3u8'),
      client: MockClient((request) async => http.Response('gone', 403)),
      sleep: (_) async {},
      maxRenewals: 2,
      renew: () async {
        renewCalls++;
        return Uri.parse('https://live.test/y$renewCalls.m3u8');
      },
    );
    await expectLater(
      source.next(minSeconds: 5, maxSeconds: 30),
      throwsA(isA<AppException>().having((e) => e.message, 'message', contains('403'))),
    );
    expect(renewCalls, 2);
  });

  test('실시간 번역: [9차] 서버가 잠깐 바쁜 구간은 한 번 되돌려 다시 보내고, 또 실패하면 건너뛰고 계속한다', () async {
    var geminiCalls = 0;
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/live.m3u8') {
        final b = StringBuffer('#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXT-X-MEDIA-SEQUENCE:0\n');
        for (var i = 0; i < 4; i++) {
          b.write('#EXTINF:10.0,\ns$i.aac\n');
        }
        b.write('#EXT-X-ENDLIST\n');
        return http.Response(b.toString(), 200);
      }
      if (path.endsWith('.aac')) {
        return http.Response.bytes(fakeSegment(1), 200);
      }
      geminiCalls++;
      if (geminiCalls <= 3) {
        return http.Response('{"error":{"message":"high demand"}}', 503);
      }
      return gemini({
        'lines': [
          {'src': 'やっと', 'tr': '드디어'},
        ],
        'carry': '',
      });
    });

    final got = <LivePair>[];
    final statuses = <String>[];
    final waits = <Duration>[];
    final session = LiveSession(
      agent: AiAgent(client: client, apiKey: 'k', models: ['m1'], sleep: (_) async {}),
      source: LiveAudioSource(
        playlistUri: Uri.parse('https://live.test/live.m3u8'),
        client: client,
        sleep: (_) async {},
        primeSeconds: 40,
      ),
      direction: Direction.jaToKo,
      chunkSeconds: 10,
      maxChunkSeconds: 10,
      onLine: got.add,
      onStatus: statuses.add,
      sleep: (d) async => waits.add(d),
    );
    await session.run();

    // 1구간: 실패 → 되돌려 다시 보냄 → 또 실패 → 건너뜀
    // 2구간: 실패 → 되돌려 다시 보냄 → 성공 / 3·4구간: 성공
    expect(geminiCalls, 6);
    expect(got.map((l) => l.translation).toList(), ['드디어', '드디어', '드디어']);
    expect(statuses.where((s) => s.contains('다시 보낼게요')).length, 2);
    expect(statuses.where((s) => s.contains('건너뜁니다')).length, 1);
    // 실시간 요청 안에서는 "15초 기다렸다 다시"를 하지 않고, 연달아 실패할 때만 구간 사이에 잠깐 쉰다
    expect(waits, [const Duration(seconds: 2), const Duration(seconds: 4)]);
    expect(session.translatedSeconds, 30.0);
  });

  test('실시간 번역: 키 오류처럼 기다려도 소용없는 실패는 3번 만에 멈춘다', () async {
    var geminiCalls = 0;
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/live.m3u8') {
        final b = StringBuffer('#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXT-X-MEDIA-SEQUENCE:0\n');
        for (var i = 0; i < 6; i++) {
          b.write('#EXTINF:10.0,\ns$i.aac\n');
        }
        b.write('#EXT-X-ENDLIST\n');
        return http.Response(b.toString(), 200);
      }
      if (path.endsWith('.aac')) {
        return http.Response.bytes(fakeSegment(1), 200);
      }
      geminiCalls++;
      return http.Response('{"error":{"message":"API key not valid"}}', 403);
    });
    final session = LiveSession(
      agent: AiAgent(client: client, apiKey: 'k', models: ['m1'], sleep: (_) async {}),
      source: LiveAudioSource(
        playlistUri: Uri.parse('https://live.test/live.m3u8'),
        client: client,
        sleep: (_) async {},
        primeSeconds: 60,
      ),
      direction: Direction.jaToKo,
      chunkSeconds: 10,
      maxChunkSeconds: 10,
      onLine: (_) {},
      onStatus: (_) {},
      sleep: (_) async {},
    );
    await expectLater(
      session.run(),
      throwsA(isA<AppException>().having((e) => e.transient, 'transient', isFalse)),
    );
    expect(geminiCalls, 3);
  });
}
