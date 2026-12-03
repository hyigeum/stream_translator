// AiAgent 를 "가짜 인터넷(MockClient)"으로 시험하는 테스트 — 실제 API 키·인터넷이 필요 없어요.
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

/// Gemini 가 보내는 것과 같은 모양의 성공 응답을 만든다.
http.Response okResponse(String modelText) {
  final body = jsonEncode({
    'candidates': [
      {
        'content': {
          'parts': [
            {'text': modelText},
          ],
        },
      },
    ],
  });
  return http.Response.bytes(
    utf8.encode(body),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

http.Response errorResponse(int status) {
  return http.Response(jsonEncode({'error': {'message': 'test error $status'}}), status);
}

void main() {
  test('텍스트 번역: 요청 형식과 응답 해석', () async {
    late Map<String, dynamic> sentBody;
    late String sentKey;
    final client = MockClient((request) async {
      sentBody = jsonDecode(request.body) as Map<String, dynamic>;
      sentKey = request.headers['x-goog-api-key'] ?? '';
      return okResponse(jsonEncode({'translation': 'こんにちは', 'pronunciation': '콘니치와'}));
    });

    final agent = AiAgent(client: client, apiKey: 'test-key', models: ['m1']);
    final result = await agent.translateText('안녕하세요', Direction.koToJa);

    expect(result.translation, 'こんにちは');
    expect(result.pronunciation, '콘니치와');
    expect(sentKey, 'test-key');
    // Gemini 3 에서 지원 중단된 temperature 를 보내지 않아야 한다
    final config = sentBody['generationConfig'] as Map<String, dynamic>;
    expect(config.containsKey('temperature'), isFalse);
    expect(config['responseMimeType'], 'application/json');
  });

  test('모델이 404면 다음 모델로 넘어가고, 이후에는 죽은 모델을 건너뛴다', () async {
    final called = <String>[];
    final client = MockClient((request) async {
      called.add(request.url.path);
      if (request.url.path.contains('m1:')) {
        return errorResponse(404);
      }
      return okResponse(jsonEncode({'translation': 'OK', 'pronunciation': ''}));
    });

    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1', 'm2']);
    await agent.translateText('a', Direction.koToJa);
    await agent.translateText('b', Direction.koToJa);

    expect(called.length, 3); // m1(404) → m2, 그다음 호출은 m2 만
    expect(called[0], contains('m1'));
    expect(called[1], contains('m2'));
    expect(called[2], contains('m2'));
  });

  test('모든 모델이 429면 429 안내 오류', () async {
    final client = MockClient((request) async => errorResponse(429));
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1', 'm2']);

    await expectLater(
      agent.translateText('a', Direction.koToJa),
      throwsA(isA<AppException>().having((e) => e.message, 'message', contains('429'))),
    );
  });

  test('키 오류(403)는 모델을 바꾸지 않고 바로 알린다', () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      return errorResponse(403);
    });
    final agent = AiAgent(client: client, apiKey: 'bad', models: ['m1', 'm2']);

    await expectLater(
      agent.translateText('a', Direction.koToJa),
      throwsA(isA<AppException>()),
    );
    expect(calls, 1);
  });

  test('AQ. 키 인증 오류(ACCESS_TOKEN_TYPE_UNSUPPORTED)면 새 키 발급 안내를 붙인다', () async {
    final client = MockClient((request) async {
      final body = jsonEncode({
        'error': {
          'code': 401,
          'message': 'unauthenticated',
          'status': 'UNAUTHENTICATED',
          'details': [
            {'reason': 'ACCESS_TOKEN_TYPE_UNSUPPORTED'},
          ],
        },
      });
      return http.Response(body, 401);
    });
    final agent = AiAgent(client: client, apiKey: 'AQ.test', models: ['m1']);

    await expectLater(
      agent.translateText('a', Direction.koToJa),
      throwsA(isA<AppException>().having((e) => e.message, 'message', contains('새로 만들어'))),
    );
  });

  test('API 키가 없으면 안내 메시지와 함께 실패', () async {
    final agent = AiAgent(apiKey: '', models: ['m1']);
    expect(agent.hasApiKey, isFalse);
    await expectLater(
      agent.translateText('a', Direction.koToJa),
      throwsA(isA<AppException>().having((e) => e.message, 'message', contains('env.json'))),
    );
  });

  test('자막 번역: 모델이 줄 수를 덜 주면 빠진 줄만 한 번 더 번역하고, 그래도 없으면 빈 문자열', () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      return okResponse(jsonEncode(calls == 1 ? ['하나'] : <String>[]));
    });
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1']);

    final out = await agent.translateLines(['a', 'b', 'c'], Direction.jaToKo);
    expect(out, ['하나', '', '']);
    expect(calls, 2); // 첫 번역 + 빠진 2줄 다시 번역
  });

  test('자막 번역: 번호가 붙은 답을 번호대로 채우고, 앞 내용·제목을 프롬프트에 넣는다', () async {
    final prompts = <String>[];
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      prompts.add((((body['contents'] as List).first as Map)['parts'] as List).first['text'] as String);
      if (prompts.length > 1) {
        return okResponse(jsonEncode(<Object>[])); // 빠진 줄 다시 번역: 이번에도 답이 없음
      }
      // 일부러 순서를 뒤섞고 2번을 빼먹은 답
      return okResponse(jsonEncode([
        {'n': 3, 't': '셋'},
        {'n': 1, 't': '하나'},
      ]));
    });
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1']);

    final out = await agent.translateLines(
      ['a', 'b', 'c'],
      Direction.jaToKo,
      title: '테스트 영상',
      brief: '표기: 田中=다나카',
      contextBefore: const [LivePair(source: '前の行', translation: '앞 줄')],
      contextAfter: const ['次の行'],
    );
    expect(out, ['하나', '', '셋']);
    final prompt = prompts.first;
    expect(prompt, contains('테스트 영상'));
    expect(prompt, contains('田中=다나카'));
    expect(prompt, contains('前の行 → 앞 줄'));
    expect(prompt, contains('3. c'));
    expect(prompt, contains('次の行'));
  });

  test('서버가 바쁘면(503) 다음 모델로 넘어간다', () async {
    final called = <String>[];
    final client = MockClient((request) async {
      called.add(request.url.path);
      if (request.url.path.contains('m1:')) {
        return errorResponse(503);
      }
      return okResponse(jsonEncode({'translation': 'OK', 'pronunciation': ''}));
    });
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1', 'm2']);
    final r = await agent.translateText('a', Direction.koToJa);
    expect(r.translation, 'OK');
    expect(called.length, 2);
  });

  test('긴 작업: 모든 모델이 한도 초과면 기다렸다가 다시 시도한다', () async {
    var calls = 0;
    final waits = <Duration>[];
    final client = MockClient((request) async {
      calls++;
      if (calls <= 2) {
        return errorResponse(429); // 첫 바퀴: m1, m2 모두 한도 초과
      }
      return okResponse(jsonEncode([
        {'n': 1, 't': '번역'},
      ]));
    });
    final agent = AiAgent(
      client: client,
      apiKey: 'k',
      models: ['m1', 'm2'],
      sleep: (d) async => waits.add(d),
    );
    final out = await agent.translateLines(['a'], Direction.jaToKo);
    expect(out, ['번역']);
    expect(calls, 3);
    expect(waits, [const Duration(seconds: 15)]);
  });

  test('사진 번역: 고해상도 옵션을 보내고, 글 덩어리별 결과를 읽는다', () async {
    late Map<String, dynamic> sent;
    final client = MockClient((request) async {
      sent = jsonDecode(request.body) as Map<String, dynamic>;
      return okResponse(jsonEncode({
        'blocks': [
          {'original': 'ラーメン 800円', 'translation': '라멘 800엔', 'pronunciation': 'ラミョン'},
          {'original': '営業中', 'translation': '영업 중', 'pronunciation': 'ヨンオプ ジュン'},
        ],
      }));
    });
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1']);
    final r = await agent.translateImage(Uint8List.fromList([1, 2, 3]), 'image/jpeg', Direction.jaToKo);

    expect(r.blocks.length, 2);
    expect(r.blocks[0].original, 'ラーメン 800円');
    expect(r.translation, '라멘 800엔\n영업 중');
    final config = sent['generationConfig'] as Map<String, dynamic>;
    expect(config['mediaResolution'], 'MEDIA_RESOLUTION_HIGH');
    final parts = ((sent['contents'] as List).first as Map)['parts'] as List;
    expect((parts.first as Map).containsKey('inline_data'), isTrue);
  });

  test('해상도 옵션을 모르는 서버면 그 옵션만 빼고 다시 보낸다', () async {
    final configs = <Map<String, dynamic>>[];
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final config = body['generationConfig'] as Map<String, dynamic>;
      configs.add(config);
      if (config.containsKey('mediaResolution')) {
        return http.Response(
          jsonEncode({'error': {'message': 'Unknown name "mediaResolution"'}}),
          400,
        );
      }
      return okResponse(jsonEncode({'blocks': []}));
    });
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1']);
    final r = await agent.translateImage(Uint8List.fromList([1]), 'image/png', Direction.jaToKo);

    expect(configs.length, 2);
    expect(configs[1].containsKey('mediaResolution'), isFalse);
    expect(r.translation, '인식된 글자가 없어요');
  });

  test('유튜브 구간 번역: 구간(시작~끝)을 요청에 넣고, 구간 기준 시각은 영상 기준으로 옮긴다', () async {
    late Map<String, dynamic> part;
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      part = (((body['contents'] as List).first as Map)['parts'] as List).first as Map<String, dynamic>;
      // 모델이 "구간 기준"(0:10)으로 답한 경우
      return okResponse(jsonEncode([
        {'time': '0:10', 'original': 'こんにちは', 'translation': '안녕하세요'},
      ]));
    });
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1']);
    final lines = await agent.translateYoutubeSegment(
      'https://www.youtube.com/watch?v=abcdefghijk',
      Direction.jaToKo,
      start: const Duration(minutes: 5),
      end: const Duration(minutes: 10),
    );

    expect((part['file_data'] as Map)['file_uri'], 'https://www.youtube.com/watch?v=abcdefghijk');
    expect(part['videoMetadata'], {'startOffset': '300s', 'endOffset': '600s'});
    expect(lines.single.start, const Duration(minutes: 5, seconds: 10));
    expect(lines.single.translation, '안녕하세요');
  });

  test('유튜브 전체 번역(대비책): 끝 시각을 주지 않으면 구간 지정 없이 보낸다', () async {
    late Map<String, dynamic> part;
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      part = (((body['contents'] as List).first as Map)['parts'] as List).first as Map<String, dynamic>;
      return okResponse(jsonEncode([
        {'time': '0:03', 'original': 'やあ', 'translation': '안녕'},
      ]));
    });
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1']);
    final lines = await agent.translateYoutubeSegment('https://youtu.be/abcdefghijk', Direction.jaToKo);

    expect(part.containsKey('videoMetadata'), isFalse);
    expect(lines.single.start, const Duration(seconds: 3));
  });

  test('유튜브 구간 번역(대비책): clip=false 면 영상은 자르지 않고, 지시한 구간 밖의 줄은 버린다', () async {
    late Map<String, dynamic> part;
    late String prompt;
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final parts = ((body['contents'] as List).first as Map)['parts'] as List;
      part = parts.first as Map<String, dynamic>;
      prompt = (parts[1] as Map)['text'] as String;
      return okResponse(jsonEncode([
        {'time': '1:00', 'original': 'まえ', 'translation': '앞'},
        {'time': '12:40', 'original': 'なか', 'translation': '안'},
        {'time': '40:00', 'original': 'あと', 'translation': '뒤'},
      ]));
    });
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1']);
    final lines = await agent.translateYoutubeSegment(
      'https://youtu.be/abcdefghijk',
      Direction.jaToKo,
      start: const Duration(minutes: 12, seconds: 30),
      end: const Duration(minutes: 32, seconds: 30),
      clip: false,
    );

    expect(part.containsKey('videoMetadata'), isFalse);
    expect(prompt, contains('0:12:30 ~ 0:32:30'));
    expect(lines.map((l) => l.translation), ['안']);
  });

  test('시간표시 자막 해석: 영상 기준 시각이면 그대로 두고, JSON 이 아니면 [분:초] 줄로 읽는다', () {
    final kept = AiAgent.shiftIntoSegment(
      AiAgent.parseTimedLines(jsonEncode([
        {'time': '5:10', 'original': 'a', 'translation': 'A'},
        {'time': '6:00', 'original': 'b', 'translation': 'B'},
      ])),
      const Duration(minutes: 5),
      const Duration(minutes: 10),
    );
    expect(kept.first.start, const Duration(minutes: 5, seconds: 10));

    final plain = AiAgent.parseTimedLines('[0:12] 안녕하세요\n[1:05] 반갑습니다');
    expect(plain.length, 2);
    expect(plain[1].start, const Duration(minutes: 1, seconds: 5));
    expect(plain[1].translation, '반갑습니다');
  });

  test('실시간 번역: 직전 자막과 끝나지 않은 말을 프롬프트에 넣고, 결과를 읽는다', () async {
    late String prompt;
    late Map<String, dynamic> audio;
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final parts = ((body['contents'] as List).first as Map)['parts'] as List;
      audio = (parts[0] as Map)['inline_data'] as Map<String, dynamic>;
      prompt = (parts[1] as Map)['text'] as String;
      return okResponse(jsonEncode({
        'lines': [
          {'src': '今日は天気がいいですね', 'tr': '오늘은 날씨가 좋네요'},
        ],
        'carry': 'それで明日は',
      }));
    });
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1']);
    final r = await agent.translateLiveAudio(
      Uint8List.fromList([0xFF, 0xF1, 0, 0]),
      'audio/aac',
      Direction.jaToKo,
      seconds: 18,
      title: '아침 방송',
      context: const [LivePair(source: 'おはよう', translation: '좋은 아침')],
      carry: '今日は',
    );

    expect(audio['mime_type'], 'audio/aac');
    expect(prompt, contains('아침 방송'));
    expect(prompt, contains('おはよう → 좋은 아침'));
    expect(prompt, contains('今日は'));
    expect(r.lines.single.translation, '오늘은 날씨가 좋네요');
    expect(r.carry, 'それで明日は');
  });

  test('큰 영상 올리기: 올릴 주소 받기 → 올리기 → 처리 끝날 때까지 기다리기', () async {
    final steps = <String>[];
    final client = MockClient((request) async {
      if (request.url.path == '/upload/v1beta/files') {
        steps.add('start');
        expect(request.headers['X-Goog-Upload-Command'], 'start');
        expect(request.headers['X-Goog-Upload-Header-Content-Length'], '4');
        return http.Response('{}', 200, headers: {'x-goog-upload-url': 'https://upload.test/session1'});
      }
      if (request.url.host == 'upload.test') {
        steps.add('upload');
        expect(request.bodyBytes, [1, 2, 3, 4]);
        return http.Response(
          jsonEncode({
            'file': {'name': 'files/abc', 'uri': 'https://files.test/abc', 'state': 'PROCESSING'},
          }),
          200,
        );
      }
      if (request.method == 'GET' && request.url.path == '/v1beta/files/abc') {
        steps.add('check');
        return http.Response(
          jsonEncode({'name': 'files/abc', 'uri': 'https://files.test/abc', 'state': 'ACTIVE', 'mimeType': 'video/mp4'}),
          200,
        );
      }
      return http.Response('unexpected', 500);
    });
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1'], sleep: (_) async {});
    final file = await agent.uploadFile(Uint8List.fromList([1, 2, 3, 4]), 'video/mp4');

    expect(steps, ['start', 'upload', 'check']);
    expect(file.name, 'files/abc');
    expect(file.uri, 'https://files.test/abc');
  });

  test('[8차] 실시간: 번역이 원문 그대로(일본어→일본어) 나오면 그 줄만 다시 번역하고, 방송 메모를 주고받는다', () async {
    final prompts = <String>[];
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final parts = ((body['contents'] as List).first as Map)['parts'] as List;
      prompts.add((parts.last as Map)['text'] as String);
      if (prompts.length == 1) {
        return okResponse(jsonEncode({
          'lines': [
            {'src': 'だって、だって', 'tr': 'だって、だって'}, // 스크린샷처럼 원문 그대로
            {'src': 'そうなんだ', 'tr': '그렇구나'},
          ],
          'carry': '',
          'notes': '화제: 게임 이야기',
        }));
      }
      return okResponse(jsonEncode([
        {'n': 1, 't': '그치만, 그치만'},
      ]));
    });
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1']);
    final r = await agent.translateLiveAudio(
      Uint8List.fromList([1, 2, 3]),
      'audio/wav',
      Direction.koToJa, // 방향을 한→일로 둔 채 일본어 방송을 들은 경우
      notes: '화제: 인사',
    );

    expect(prompts.length, 2);
    expect(prompts[0], contains('화제: 인사'));
    expect(prompts[0], contains('일본어면 한국어로'));
    expect(prompts[1], contains('1. だって、だって'));
    expect(r.lines.map((l) => l.translation), ['그치만, 그치만', '그렇구나']);
    expect(r.notes, '화제: 게임 이야기');
  });

  test('[8차] 자막 번역: 원문 그대로 나온 줄만 골라 정확한 모델로 다시 번역한다', () async {
    final called = <String>[];
    final client = MockClient((request) async {
      called.add(request.url.path);
      if (called.length == 1) {
        return okResponse(jsonEncode([
          {'n': 1, 't': 'えっ'},
          {'n': 2, 't': '그렇구나'},
        ]));
      }
      return okResponse(jsonEncode([
        {'n': 1, 't': '엣?'},
      ]));
    });
    final agent = AiAgent(client: client, apiKey: 'k', models: ['fast'], accurateModels: ['smart']);
    final out = await agent.translateLines(['えっ', 'そうなんだ'], Direction.jaToKo);

    expect(out, ['엣?', '그렇구나']);
    expect(called[0], contains('fast'));
    expect(called[1], contains('smart'));
  });

  test('[8차] 번역 메모: 자막 전체를 훑은 결과를 짧은 메모 글로 바꾼다', () async {
    final client = MockClient((request) async => okResponse(jsonEncode({
          'summary': '두 사람이 게임을 한다',
          'speakers': '하루 ↔ 유이 (반말)',
          'tone': '반말, 들뜬 분위기',
          'glossary': [
            {'src': '速効遊和', 'tr': '속효유화'},
          ],
        })));
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1']);
    final brief = await agent.analyzeTranscript(['えっ', 'そうなんだ'], Direction.jaToKo, title: '게임 방송');

    expect(brief, contains('줄거리: 두 사람이 게임을 한다'));
    expect(brief, contains('速効遊和=속효유화'));
    expect(AiAgent.formatBrief('JSON 아님'), '');
  });

  test('[8차] 생각 양(thinkingConfig) 옵션을 모르는 모델이면 빼고 다시 보낸다', () async {
    final configs = <Map<String, dynamic>>[];
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final config = body['generationConfig'] as Map<String, dynamic>;
      configs.add(config);
      if (config.containsKey('thinkingConfig')) {
        return http.Response(jsonEncode({'error': {'message': 'Unknown name "thinkingConfig"'}}), 400);
      }
      return okResponse(jsonEncode({'blocks': []}));
    });
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1']);
    await agent.translateImage(Uint8List.fromList([1]), 'image/jpeg', Direction.jaToKo);

    expect(configs.length, 2);
    expect((configs[0]['thinkingConfig'] as Map)['thinkingLevel'], 'low');
    expect(configs[1].containsKey('thinkingConfig'), isFalse);
    expect(configs[1]['mediaResolution'], 'MEDIA_RESOLUTION_HIGH'); // 다른 옵션은 그대로
  });

  test('JSON이 아닌 답이 와도 앱이 멈추지 않는다', () async {
    final client = MockClient((request) async => okResponse('그냥 글자'));
    final agent = AiAgent(client: client, apiKey: 'k', models: ['m1']);

    final r = await agent.translateText('a', Direction.koToJa);
    expect(r.translation, '그냥 글자');
  });
}
