// ai_agent.dart — "에이전트의 두뇌": Gemini API와 대화하는 부분입니다.
//  - 텍스트 번역
//  - 사진 속 글자 인식(OCR) + 번역  (글 덩어리별로)
//  - 영상 파일 번역 (시간표시가 붙은 자막 줄로)
//  - 유튜브 자막 여러 줄을 문맥과 함께 번역
//  - 유튜브 영상을 구간별로 직접 보고 번역 (자막이 없을 때의 대비책)
//  - 생방송 소리 한 구간을 앞 문맥과 함께 번역
//
// 공식 SDK(google_generative_ai)는 지원 중단되어, http 패키지로 REST API를 직접 호출합니다.
// (요청/응답 구조가 눈에 보여서 공부하기에도 좋아요.)

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/app_config.dart';
import '../core/app_exception.dart';
import '../core/lang_detect.dart';
import '../core/time_code.dart';
import '../models/direction.dart';
import '../models/live_models.dart';
import '../models/sub_line.dart';
import '../models/translation_result.dart';

/// Gemini 에 올려 둔 파일 (큰 영상용)
class UploadedFile {
  const UploadedFile({required this.name, required this.uri, required this.mimeType});

  /// 예: files/abc123  (상태 확인·삭제에 씀)
  final String name;

  /// 번역 요청에 넣는 주소
  final String uri;
  final String mimeType;
}

class AiAgent {
  AiAgent({
    http.Client? client,
    String? apiKey,
    List<String>? models,
    List<String>? accurateModels,
    Future<void> Function(Duration)? sleep,
  })  : _client = client ?? http.Client(),
        _apiKey = apiKey ?? AppConfig.geminiApiKey,
        _fastModels = models ?? AppConfig.geminiModels,
        // 테스트처럼 models 만 지정하면 "정확한 모델"도 같은 목록을 씁니다.
        _accurateModels = accurateModels ?? models ?? AppConfig.accurateModels,
        _sleep = sleep ?? ((d) => Future<void>.delayed(d));

  final http.Client _client;
  final String _apiKey;
  final List<String> _fastModels;
  final List<String> _accurateModels;
  final Future<void> Function(Duration) _sleep;

  /// 404(모델 없음)가 확인된 모델 이름들 — 다음부터는 건너뜁니다.
  final Set<String> _unavailable = <String>{};

  bool get hasApiKey => _apiKey.isNotEmpty;

  // ---------------------------------------------------------------------------
  // 응답 형식(JSON 스키마): 모델이 정해진 모양으로만 답하도록 강제합니다.
  // propertyOrdering: 이 순서대로 쓰게 합니다 → "원문을 먼저 정확히 적고, 그다음 번역"하게 되어 정확도가 올라가요.
  // ---------------------------------------------------------------------------
  static const Map<String, dynamic> _resultSchema = {
    'type': 'OBJECT',
    'properties': {
      'original': {'type': 'STRING'},
      'translation': {'type': 'STRING'},
      'pronunciation': {'type': 'STRING'},
    },
    'required': ['translation', 'pronunciation'],
  };

  static const Map<String, dynamic> _blocksSchema = {
    'type': 'OBJECT',
    'properties': {
      'blocks': {
        'type': 'ARRAY',
        'items': {
          'type': 'OBJECT',
          'properties': {
            'original': {'type': 'STRING'},
            'translation': {'type': 'STRING'},
            'pronunciation': {'type': 'STRING'},
          },
          'required': ['original', 'translation', 'pronunciation'],
          'propertyOrdering': ['original', 'translation', 'pronunciation'],
        },
      },
    },
    'required': ['blocks'],
  };

  static const Map<String, dynamic> _numberedSchema = {
    'type': 'ARRAY',
    'items': {
      'type': 'OBJECT',
      'properties': {
        'n': {'type': 'INTEGER'},
        't': {'type': 'STRING'},
      },
      'required': ['n', 't'],
      'propertyOrdering': ['n', 't'],
    },
  };

  static const Map<String, dynamic> _timedSchema = {
    'type': 'ARRAY',
    'items': {
      'type': 'OBJECT',
      'properties': {
        'time': {'type': 'STRING'},
        'original': {'type': 'STRING'},
        'translation': {'type': 'STRING'},
      },
      'required': ['time', 'original', 'translation'],
      'propertyOrdering': ['time', 'original', 'translation'],
    },
  };

  static const Map<String, dynamic> _liveSchema = {
    'type': 'OBJECT',
    'properties': {
      'lines': {
        'type': 'ARRAY',
        'items': {
          'type': 'OBJECT',
          'properties': {
            'src': {'type': 'STRING'},
            'tr': {'type': 'STRING'},
          },
          'required': ['src', 'tr'],
          'propertyOrdering': ['src', 'tr'],
        },
      },
      'carry': {'type': 'STRING'},
      'notes': {'type': 'STRING'},
    },
    'required': ['lines', 'carry', 'notes'],
    'propertyOrdering': ['lines', 'carry', 'notes'],
  };

  /// 자막 전체를 먼저 훑어 만드는 "번역 메모" (줄거리·말하는 사람·고유명사 표기)
  static const Map<String, dynamic> _briefSchema = {
    'type': 'OBJECT',
    'properties': {
      'summary': {'type': 'STRING'},
      'speakers': {'type': 'STRING'},
      'tone': {'type': 'STRING'},
      'glossary': {
        'type': 'ARRAY',
        'items': {
          'type': 'OBJECT',
          'properties': {
            'src': {'type': 'STRING'},
            'tr': {'type': 'STRING'},
          },
          'required': ['src', 'tr'],
          'propertyOrdering': ['src', 'tr'],
        },
      },
    },
    'required': ['summary', 'speakers', 'tone', 'glossary'],
    'propertyOrdering': ['summary', 'speakers', 'tone', 'glossary'],
  };

  // ---------------------------------------------------------------------------
  // 공개 기능
  // ---------------------------------------------------------------------------

  /// 1) 텍스트 번역
  Future<TranslationResult> translateText(String text, Direction dir) async {
    final prompt = '${_instruction(dir)}\n\n[번역할 글]\n$text';
    final raw = await _generate(
      [
        {'text': prompt},
      ],
      schema: _resultSchema,
    );
    return _parseResult(raw);
  }

  /// 2) 사진 속 글자 인식 + 번역. 글 덩어리(간판·메뉴 한 줄·문단)별로 돌려줍니다.
  Future<TranslationResult> translateImage(
    Uint8List bytes,
    String mimeType,
    Direction dir,
  ) async {
    if (bytes.lengthInBytes > AppConfig.maxInlineBytes) {
      throw const AppException('사진이 너무 커요. 14MB 이하의 사진을 골라 주세요.');
    }
    final prompt = '${_instruction(dir)}\n\n'
        '위 이미지에 있는 글자를 빠짐없이 읽고 번역하세요. 아래 순서를 지키세요.\n'
        '① 이미지 전체를 훑어 글자가 있는 곳을 모두 찾습니다. '
        '(작은 글씨, 세로쓰기, 손글씨, 기울어지거나 휘어진 글자, 숫자·가격·단위 포함)\n'
        '② 글 덩어리(간판 하나, 메뉴 한 항목, 문단 하나, 말풍선 하나)마다 blocks 에 한 칸씩 넣습니다. '
        '순서는 사람이 읽는 순서(위→아래, 왼쪽→오른쪽 / 세로쓰기는 오른쪽 줄부터)입니다.\n'
        '③ 칸마다:\n'
        '- original: 보이는 글자를 그대로 옮겨 적기. 고치거나 요약하거나 짐작해서 채우지 마세요. '
        '가려지거나 흐려서 읽을 수 없는 글자는 □ 로 적으세요.\n'
        '- translation: 그 글이 놓인 상황(메뉴판·표지판·안내문·문서·대화)을 고려한 자연스러운 번역. '
        '일본어 글자는 한국어로, 한국어 글자는 일본어로, 그 밖의 언어(영어 등)는 ${dir.targetName}로 옮기세요. '
        '원문을 그대로 베끼지 마세요. '
        '상호·인명·지명은 소리 나는 대로 옮기고, 숫자·가격·단위는 그대로 두세요.\n'
        '- pronunciation: 번역문의 발음. 번역문이 일본어면 한글로(예: ありがとう → 아리가토), '
        '한국어면 가타카나로(예: 감사합니다 → カムサハムニダ) 적기\n'
        '글자가 전혀 없으면 blocks 를 빈 배열로 두세요.';

    final raw = await _generate(
      [
        {
          'inline_data': {
            'mime_type': mimeType,
            'data': base64Encode(bytes),
          },
        },
        {'text': prompt},
      ],
      schema: _blocksSchema,
      models: _accurateModels,
      mediaResolution: 'MEDIA_RESOLUTION_HIGH', // 작은 글씨까지 읽도록 고해상도로
      // [8차] 사진이 지나치게 느리던 가장 큰 이유는 모델의 "생각 시간"이었어요. 글자 읽기에는 짧게 생각해도 충분해요.
      thinking: 'low',
      timeout: AppConfig.mediaRequestTimeout, // 한 모델이 오래 멈추면 기다리지 않고 다음 모델로
      busyRetries: 1, // 모든 모델이 "서버 바쁨(503)"이면 15초 뒤 한 번 더 시도
    );
    return parseBlocks(raw);
  }

  /// 3) 영상 파일 번역: 말소리와 화면 글자를 시간표시가 붙은 줄로 돌려줍니다.
  ///    작은 파일은 [bytes] 로 직접, 큰 파일은 [uploadFile] 로 올린 뒤 [uploaded] 로 넘깁니다.
  Future<List<SubLine>> translateVideoFile(
    Direction dir, {
    Uint8List? bytes,
    String? mimeType,
    UploadedFile? uploaded,
  }) async {
    final Map<String, dynamic> media;
    if (uploaded != null) {
      media = {
        'file_data': {'mime_type': uploaded.mimeType, 'file_uri': uploaded.uri},
      };
    } else if (bytes != null && mimeType != null) {
      if (bytes.lengthInBytes > AppConfig.maxInlineBytes) {
        throw const AppException('파일이 너무 커요. 큰 영상은 업로드 방식으로 보내야 해요.');
      }
      media = {
        'inline_data': {'mime_type': mimeType, 'data': base64Encode(bytes)},
      };
    } else {
      throw const AppException('번역할 영상이 없어요.');
    }

    final maxMinutes = AppConfig.youtubeMaxLength.inMinutes;
    final prompt = '${_videoRules(dir)}\n'
        '- 화면에만 나오는 글자(자막·간판·문서)도 처음 나타나는 시각에 한 줄로 넣고, original 앞에 "[화면] "을 붙이세요. '
        '말소리와 같은 내용의 화면 자막은 중복해서 넣지 마세요.\n'
        '- time 은 영상 처음을 0:00:00 으로 한 "시:분:초"입니다. (예: 0:01:05)\n'
        '- 영상이 $maxMinutes분보다 길면 앞 $maxMinutes분만 처리하세요.';

    final raw = await _generate(
      [
        media,
        {'text': prompt},
      ],
      schema: _timedSchema,
      models: _accurateModels,
      // [8차] 영상은 말소리가 중심이라 화면은 가볍게(LOW), 생각 시간도 짧게 → 훨씬 빨라져요.
      mediaResolution: 'MEDIA_RESOLUTION_LOW',
      thinking: 'low',
      timeout: AppConfig.longRequestTimeout,
      busyRetries: 1,
    );
    return fixUntranslatedSubLines(parseTimedLines(raw), dir);
  }

  /// 4) 유튜브 영상의 한 구간([start]~[end])을 Gemini가 직접 보고 번역 (공개 영상만 가능)
  ///    [contextBefore]: 앞 구간의 마지막 자막들 — 문맥·말투·고유명사를 이어 가게 합니다.
  ///    [clip]: true 면 영상을 그 구간만 잘라서 넘깁니다. false 면 영상 전체를 넘기고
  ///            "이 구간만 옮기라"고 글로 지시합니다 (구간 자르기가 안 될 때의 대비책).
  ///    [end] 를 주지 않으면 구간 없이 영상 처음부터 처리합니다.
  Future<List<SubLine>> translateYoutubeSegment(
    String url,
    Direction dir, {
    Duration start = Duration.zero,
    Duration? end,
    bool clip = true,
    String title = '',
    String brief = '',
    List<SubLine> contextBefore = const [],
  }) async {
    final from = formatTimeCode(start);
    final useClip = end != null && clip;
    final prompt = StringBuffer()..writeln(_videoRules(dir));
    if (end != null && !clip) {
      prompt
        ..writeln('- 영상 전체가 주어지지만, $from ~ ${formatTimeCode(end)} 구간의 말만 처음부터 끝까지 옮기세요. 그 밖의 부분은 출력하지 마세요.')
        ..writeln('- time 은 영상 처음을 0:00:00 으로 한 "시:분:초"입니다. (예: 0:12:40)');
    } else if (end != null) {
      prompt
        ..writeln('- 지금은 영상의 $from ~ ${formatTimeCode(end)} 구간만 주어졌습니다. 이 구간의 말을 처음부터 끝까지 옮기세요.')
        ..writeln('- time 은 "영상 전체" 기준 "시:분:초"입니다. 이 구간의 첫 순간이 $from 입니다.');
    } else {
      final maxMinutes = AppConfig.youtubeMaxLength.inMinutes;
      prompt
        ..writeln('- time 은 영상 처음을 0:00:00 으로 한 "시:분:초"입니다.')
        ..writeln('- 영상이 $maxMinutes분보다 길면 앞 $maxMinutes분만 처리하세요.');
    }
    prompt.writeln('- 말소리가 없고 화면 자막만 있으면 화면 자막을 번역하세요.');
    if (title.isNotEmpty) {
      prompt.writeln('\n[영상 제목] $title');
    }
    if (brief.isNotEmpty) {
      prompt.writeln('\n[지금까지의 번역 메모 — 흐름·호칭·고유명사 표기를 이어 가세요]\n$brief');
    }
    if (contextBefore.isNotEmpty) {
      prompt.writeln('\n[바로 앞 구간의 마지막 자막 — 문맥 참고용, 다시 출력하지 마세요]');
      for (final l in contextBefore) {
        prompt.writeln('${l.original} → ${l.translation}');
      }
    }

    final raw = await _generate(
      [
        {
          'file_data': {'file_uri': url},
          if (useClip)
            'videoMetadata': {
              'startOffset': toOffsetString(start),
              'endOffset': toOffsetString(end),
            },
        },
        {'text': prompt.toString()},
      ],
      schema: _timedSchema,
      models: _accurateModels,
      mediaResolution: 'MEDIA_RESOLUTION_LOW', // 말소리 위주라 화면은 가볍게 → 빠르고 한도를 덜 써요
      thinking: 'low',
      timeout: AppConfig.longRequestTimeout,
      busyRetries: 2,
    );
    final lines = await fixUntranslatedSubLines(parseTimedLines(raw), dir);
    if (end == null) {
      return lines;
    }
    if (useClip) {
      return shiftIntoSegment(lines, start, end);
    }
    // 영상 전체를 넘긴 경우: 지시한 구간 밖의 줄은 버립니다 (경계는 5초 여유)
    const slack = Duration(seconds: 5);
    final stop = end + slack;
    return lines.where((l) => l.start + slack >= start && l.start <= stop).toList();
  }

  /// 5) 자막 여러 줄을 한 번에 번역 (같은 개수, 같은 순서로 돌려줍니다)
  ///    [contextBefore]: 바로 앞 묶음의 (원문, 번역) 몇 줄 — 문맥을 이어 가게 합니다.
  ///    [contextAfter]: 바로 뒤에 올 원문 몇 줄 — 줄 끝에서 끊긴 문장을 제대로 이해하게 합니다.
  ///    [brief]: 자막 전체를 먼저 훑어 만든 번역 메모 ([analyzeTranscript])
  ///  [8차] 번역이 비었거나 원문 그대로(같은 언어)인 줄은 더 엄격한 지시로 한 번 더 번역합니다.
  Future<List<String>> translateLines(
    List<String> lines,
    Direction dir, {
    String title = '',
    String brief = '',
    List<LivePair> contextBefore = const [],
    List<String> contextAfter = const [],
  }) async {
    final out = await _translateLinesOnce(
      lines,
      dir,
      title: title,
      brief: brief,
      contextBefore: contextBefore,
      contextAfter: contextAfter,
    );
    final bad = <int>[
      for (var i = 0; i < lines.length; i++)
        if (looksUntranslated(lines[i], out[i])) i,
    ];
    if (bad.isEmpty) {
      return out;
    }
    try {
      final retry = await _translateLinesOnce(
        [for (final i in bad) lines[i]],
        dir,
        title: title,
        brief: brief,
        contextBefore: contextBefore,
        strict: true,
        models: _accurateModels,
      );
      for (var k = 0; k < bad.length; k++) {
        if (retry[k].isNotEmpty && !looksUntranslated(lines[bad[k]], retry[k])) {
          out[bad[k]] = retry[k];
        } else if (out[bad[k]].isEmpty) {
          out[bad[k]] = retry[k];
        }
      }
    } on AppException {
      // 다시 번역하지 못해도 첫 결과는 살려 둡니다.
    }
    return out;
  }

  Future<List<String>> _translateLinesOnce(
    List<String> lines,
    Direction dir, {
    String title = '',
    String brief = '',
    List<LivePair> contextBefore = const [],
    List<String> contextAfter = const [],
    bool strict = false,
    List<String>? models,
  }) async {
    final prompt = StringBuffer()
      ..writeln('당신은 한국어와 일본어 영상 자막 전문 번역가입니다.')
      ..writeln('아래 [번역할 자막]은 번호가 붙은 영상 자막 ${lines.length}줄입니다. '
          '자동 자막일 수 있어서 한 문장이 여러 줄에 끊겨 있거나 잘못 받아 적은 낱말이 섞여 있을 수 있습니다.')
      ..writeln('- 먼저 [번역 메모]와 앞뒤 내용까지 전체를 읽어 누가 무엇에 대해 말하는지 파악한 뒤, 각 줄을 번역하세요.')
      ..writeln(_pairRule(dir))
      ..writeln('- 줄 수와 번호를 그대로 지키세요(줄을 합치거나 나누지 않기). '
          '한 문장이 여러 줄에 걸쳐 있으면 이어 읽었을 때 자연스럽도록 나눠 담으세요.')
      ..writeln('- 말투(존댓말/반말), 호칭, 고유명사, 숫자를 처음부터 끝까지 일관되게 유지하세요. [번역 메모]의 표기를 따르세요.')
      ..writeln('- 문맥상 분명히 잘못 받아 적은 낱말은 바로잡아 번역하되, 없는 내용을 보태지 마세요.')
      ..writeln('- [음악], [박수] 같은 표시는 번역할 언어의 표기로 바꾸세요.')
      ..writeln('- 답은 JSON 배열로만: [{"n": 번호, "t": "번역문"}, ...]');
    if (strict) {
      prompt.writeln('- [중요] 이 줄들은 앞에서 번역되지 않고 원문 그대로 나왔습니다. '
          '이번에는 반드시 모든 줄을 다른 언어로 옮기세요. 짧은 감탄사·말버릇도 뜻이 통하게 번역합니다.');
    }
    if (title.isNotEmpty) {
      prompt.writeln('\n[영상 제목] $title');
    }
    if (brief.isNotEmpty) {
      prompt.writeln('\n[번역 메모 — 영상 전체를 미리 훑어 정리한 것]\n$brief');
    }
    if (contextBefore.isNotEmpty) {
      prompt.writeln('\n[앞 내용 — 문맥 참고용, 다시 번역하지 마세요]');
      for (final c in contextBefore) {
        prompt.writeln('${c.source} → ${c.translation}');
      }
    }
    prompt.writeln('\n[번역할 자막]');
    for (var i = 0; i < lines.length; i++) {
      prompt.writeln('${i + 1}. ${lines[i]}');
    }
    if (contextAfter.isNotEmpty) {
      prompt.writeln('\n[바로 뒤에 이어지는 말 — 문맥 참고용, 번역하지 마세요]');
      for (final c in contextAfter) {
        prompt.writeln(c);
      }
    }

    final raw = await _generate(
      [
        {'text': prompt.toString()},
      ],
      schema: _numberedSchema,
      models: models,
      thinking: 'low',
      busyRetries: 3,
    );
    return parseNumbered(raw, lines.length);
  }

  /// [8차] 자막 전체를 먼저 한 번 훑어 "번역 메모"를 만듭니다.
  /// (줄거리, 말하는 사람과 서로의 호칭, 말투, 고유명사의 번역 표기)
  /// 묶음마다 이 메모를 같이 넘겨서, 앞부분만 보고 번역할 때 생기던 호칭·이름 불일치를 줄여요.
  /// 실패해도 번역은 계속되도록 빈 글을 돌려줍니다.
  Future<String> analyzeTranscript(List<String> lines, Direction dir, {String title = ''}) async {
    if (lines.isEmpty) {
      return '';
    }
    // 너무 길면 앞뒤를 고루 보도록 자릅니다 (요청이 너무 커지지 않게 약 1만 2천 글자)
    final text = StringBuffer();
    for (final l in lines) {
      if (text.length + l.length > 12000) {
        break;
      }
      text.writeln(l);
    }
    final prompt = StringBuffer()
      ..writeln('아래는 영상 자막 전체(또는 앞부분)입니다. 번역가가 일관되게 번역할 수 있도록 메모를 만드세요.')
      ..writeln('- summary: 무엇에 대한 영상인지 2~3문장 (${dir.targetName})')
      ..writeln('- speakers: 말하는 사람들과 서로 부르는 호칭, 관계 (${dir.targetName}, 모르면 빈 문자열)')
      ..writeln('- tone: 말투(존댓말/반말, 방송 분위기) 한 줄')
      ..writeln('- glossary: 사람 이름·지명·작품명·게임 용어처럼 일관되게 옮겨야 할 말 최대 30개. '
          'src=원문 표기, tr=번역 표기 (${dir.targetName}). 자동 자막의 오타로 보이면 바른 표기로.');
    if (title.isNotEmpty) {
      prompt.writeln('\n[영상 제목] $title');
    }
    prompt.writeln('\n[자막]\n$text');
    try {
      final raw = await _generate(
        [
          {'text': prompt.toString()},
        ],
        schema: _briefSchema,
        thinking: 'low',
        busyRetries: 1,
      );
      return formatBrief(raw);
    } on AppException {
      return '';
    }
  }

  /// 6) 생방송 소리 한 구간을 받아 적고 번역합니다.
  ///  - [context]: 직전 자막들(원문→번역). 흐름·호칭·말투를 이어 가게 합니다.
  ///  - [notes]: 지금까지의 방송 메모(화제·말하는 사람·고유명사 표기). 모델이 매번 갱신해서 돌려줍니다.
  ///  - [carry]: 앞 구간 끝에서 끝나지 않은 말(원문). 이번 소리의 첫 부분과 이어 붙여 번역합니다.
  ///  - [flushCarry]: true 면 이번에는 미완성 문장도 미루지 않고 번역합니다.
  Future<LiveChunkResult> translateLiveAudio(
    Uint8List bytes,
    String mimeType,
    Direction dir, {
    double seconds = 0,
    String title = '',
    List<LivePair> context = const [],
    String notes = '',
    String carry = '',
    bool flushCarry = false,
    double leadOverlapSeconds = 0,
    bool? endsAtPause,
  }) async {
    if (bytes.lengthInBytes > AppConfig.maxInlineBytes) {
      throw const AppException('소리 구간이 너무 커요.');
    }
    final prompt = StringBuffer()
      ..writeln('당신은 한국어·일본어 생방송을 자막으로 옮기는 전문 동시통역사입니다.')
      ..writeln('첨부한 소리는 생방송에서 방금 잘라 낸 ${seconds > 0 ? '약 ${seconds.round()}초 ' : ''}구간입니다. '
          '문장 중간에서 시작하거나 문장 중간에서 끝날 수 있습니다.')
      ..writeln('규칙:')
      ..writeln('1. 말소리를 들리는 대로 원래 언어 그대로 받아 적고(src), 문장 단위로 번역(tr)해 lines 에 순서대로 넣으세요.')
      ..writeln('2. ${_pairRule(dir).substring(2)}')
      ..writeln('3. [방송 메모]와 [직전 자막]의 흐름·화제·호칭·말투·고유명사를 이어받아 문맥에 맞게 번역하세요. '
          '잘 안 들린 낱말은 문맥으로 판단하되, 들리지 않은 내용을 지어내지 마세요.')
      ..writeln('4. 직역하지 말고, 방송을 보는 사람이 바로 이해할 수 있는 자연스러운 자막 문장으로 쓰세요.')
      ..writeln('5. 말소리가 없으면(음악·효과음·침묵뿐) lines 는 빈 배열로 두세요. 노래 가사는 옮기지 마세요.')
      // [9차] 말이 빠를 때 모델이 요약하거나 뒷부분을 빼먹던 문제
      ..writeln('6. 말이 빠르거나 여러 사람이 겹쳐 말해도 들린 말은 하나도 빼지 말고 처음부터 끝까지 모두 받아 적고 번역하세요. '
          '요약·생략·합치기 금지. 맞장구("네", "えっ")나 짧은 감탄도 한 줄로 넣으세요. '
          '한 문장이 길면 뜻이 끊기지 않는 곳에서 짧은 줄 여러 개로 나눠도 됩니다(한 줄은 원문 약 40자 이내).')
      ..writeln('7. 각 줄의 src 는 문장의 시작부터 끝맺음까지 온전한 말이어야 합니다. '
          'tr 은 그 줄의 src 만 옮기세요(다음 줄 내용을 미리 당겨 오거나 앞 줄과 섞지 마세요).');
    if (leadOverlapSeconds > 0) {
      prompt.writeln('8. 이 소리의 처음 약 ${leadOverlapSeconds.toStringAsFixed(1)}초는 직전 구간의 끝과 겹치게 다시 보낸 부분입니다. '
          '[직전 자막]의 마지막 줄이나 [앞 구간에서 끝나지 않은 말]에 이미 있는 말은 다시 적지 말고, 그 뒤부터 이어서 적으세요.');
    }
    if (flushCarry) {
      prompt.writeln('9. 이번에는 소리가 문장 도중에 끝나더라도 들린 데까지 모두 번역해 lines 에 넣고, carry 는 빈 문자열로 두세요.');
    } else {
      final cutNote = endsAtPause == true
          ? '이 소리는 말이 잠깐 쉬는 곳에서 잘랐습니다. 그래도 마지막 문장이 문법적으로 끝나지 않았다면(조사·연결어미·「て」「けど」 등으로 끝남) '
          : '이 소리는 말 도중에 잘렸을 수 있습니다. ';
      prompt.writeln('9. $cutNote소리가 문장 도중에 끝나면, 끝나지 않은 마지막 부분은 lines 에 넣지 말고 '
          '받아 적은 원문 그대로 carry 에 넣으세요(다음 구간에서 이어서 번역합니다). 문장이 다 끝났으면 carry 는 빈 문자열.');
    }
    prompt.writeln('10. notes 에는 [방송 메모]를 이번 구간까지 반영해 고쳐 쓰세요: 지금 화제 한 줄, 말하는 사람과 호칭, '
        '고유명사의 "원문=번역" 표기. 모두 합쳐 6줄 이내.');
    if (title.isNotEmpty) {
      prompt.writeln('\n[방송 제목] $title');
    }
    if (notes.isNotEmpty) {
      prompt.writeln('\n[방송 메모 — 지금까지의 흐름]\n$notes');
    }
    if (context.isNotEmpty) {
      prompt.writeln('\n[직전 자막 — 문맥 참고용, 다시 출력하지 마세요]');
      for (final c in context) {
        prompt.writeln('${c.source} → ${c.translation}');
      }
    }
    if (carry.isNotEmpty) {
      prompt
        ..writeln('\n[앞 구간에서 끝나지 않은 말 — 이번 소리의 첫 부분과 이어서 한 문장으로 완성해 번역하세요]')
        ..writeln(carry);
    }

    final raw = await _generate(
      [
        {
          'inline_data': {'mime_type': mimeType, 'data': base64Encode(bytes)},
        },
        {'text': prompt.toString()},
      ],
      schema: _liveSchema,
      // 실시간은 "기다렸다 다시"(15초~)를 하지 않습니다. 모델 후보를 한 바퀴 돌아도 안 되면
      // 이 구간은 바로 포기하고 다음 구간으로 넘어가야 자막이 밀리지 않아요.
      timeout: AppConfig.liveRequestTimeout,
      thinking: 'low',
      nextModelOnTimeout: false,
    );
    final result = parseLiveChunk(raw);
    return LiveChunkResult(
      lines: await _fixUntranslatedPairs(result.lines, dir, context: context),
      carry: result.carry,
      notes: result.notes,
    );
  }

  /// [8차] 원문 그대로(같은 언어) 나온 줄만 골라 빠른 모델로 한 번 더 번역합니다.
  Future<List<LivePair>> _fixUntranslatedPairs(
    List<LivePair> pairs,
    Direction dir, {
    List<LivePair> context = const [],
  }) async {
    final bad = <int>[
      for (var i = 0; i < pairs.length; i++)
        if (pairs[i].source.isNotEmpty &&
            (pairs[i].translation.isEmpty || looksUntranslated(pairs[i].source, pairs[i].translation)))
          i,
    ];
    if (bad.isEmpty) {
      return pairs;
    }
    final out = List<LivePair>.of(pairs);
    try {
      final fixed = await _translateLinesOnce(
        [for (final i in bad) pairs[i].source],
        dir,
        contextBefore: context,
        strict: true,
      );
      for (var k = 0; k < bad.length; k++) {
        if (fixed[k].isNotEmpty) {
          out[bad[k]] = pairs[bad[k]].copyWith(translation: fixed[k]);
        }
      }
    } on AppException {
      // 다시 번역하지 못하면 처음 결과를 그대로 둡니다.
    }
    return out;
  }

  /// [8차] 시간표시 자막 줄 중 원문 그대로 나온 줄을 다시 번역합니다. (영상 파일 · 유튜브 직접 번역)
  Future<List<SubLine>> fixUntranslatedSubLines(List<SubLine> lines, Direction dir) async {
    final pairs = [for (final l in lines) LivePair(source: l.original.replaceFirst('[화면] ', ''), translation: l.translation)];
    final fixed = await _fixUntranslatedPairs(pairs, dir);
    return [
      for (var i = 0; i < lines.length; i++)
        identical(fixed[i], pairs[i])
            ? lines[i]
            : SubLine(start: lines[i].start, end: lines[i].end, original: lines[i].original, translation: fixed[i].translation),
    ];
  }

  // ---------------------------------------------------------------------------
  // 큰 파일 올리기 (Files API): 14MB 가 넘는 영상은 먼저 올린 뒤 주소로 넘깁니다. (48시간 뒤 자동 삭제)
  // ---------------------------------------------------------------------------

  Future<UploadedFile> uploadFile(
    Uint8List bytes,
    String mimeType, {
    String displayName = 'upload',
    void Function(String status)? onStatus,
  }) async {
    _requireKey();
    if (bytes.lengthInBytes > AppConfig.maxUploadBytes) {
      final mb = AppConfig.maxUploadBytes ~/ (1024 * 1024);
      throw AppException('파일이 너무 커요. ${mb}MB 이하의 영상을 골라 주세요.');
    }

    // 1단계: "이만 한 파일을 올릴게요" 하고 알리면, 올릴 주소를 응답 헤더로 돌려줍니다.
    onStatus?.call('업로드 준비 중...');
    final http.Response start;
    try {
      start = await _client
          .post(
            Uri.parse(AppConfig.geminiUploadUrl),
            headers: {
              'x-goog-api-key': _apiKey,
              'X-Goog-Upload-Protocol': 'resumable',
              'X-Goog-Upload-Command': 'start',
              'X-Goog-Upload-Header-Content-Length': '${bytes.lengthInBytes}',
              'X-Goog-Upload-Header-Content-Type': mimeType,
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'file': {'display_name': displayName},
            }),
          )
          .timeout(AppConfig.requestTimeout);
    } on TimeoutException {
      throw const AppException('업로드 준비가 너무 오래 걸려요. 잠시 뒤 다시 시도해 주세요.');
    } catch (e) {
      throw AppException('인터넷 연결을 확인해 주세요. ($e)');
    }
    if (start.statusCode != 200) {
      throw AppException(
        _explainHttpError(start.statusCode, utf8.decode(start.bodyBytes, allowMalformed: true), 'upload'),
      );
    }
    final uploadUrl = start.headers['x-goog-upload-url'];
    if (uploadUrl == null || uploadUrl.isEmpty) {
      throw const AppException('업로드 주소를 받지 못했어요. 잠시 뒤 다시 시도해 주세요.');
    }

    // 2단계: 파일 내용을 그 주소로 보냅니다.
    final mb = (bytes.lengthInBytes / 1048576).toStringAsFixed(1);
    onStatus?.call('영상 올리는 중... (${mb}MB)');
    final http.Response sent;
    try {
      sent = await _client
          .post(
            Uri.parse(uploadUrl),
            headers: {
              'X-Goog-Upload-Offset': '0',
              'X-Goog-Upload-Command': 'upload, finalize',
            },
            body: bytes,
          )
          .timeout(const Duration(minutes: 10));
    } on TimeoutException {
      throw const AppException('업로드가 너무 오래 걸려요. 와이파이에서 다시 시도해 주세요.');
    } catch (e) {
      throw AppException('업로드 중 연결이 끊겼어요. ($e)');
    }
    if (sent.statusCode != 200) {
      throw AppException(
        _explainHttpError(sent.statusCode, utf8.decode(sent.bodyBytes, allowMalformed: true), 'upload'),
      );
    }
    var file = _fileFrom(utf8.decode(sent.bodyBytes));

    // 3단계: 서버가 영상을 처리할 때까지(상태가 ACTIVE 가 될 때까지) 기다립니다.
    final name = (file['name'] ?? '').toString();
    for (var i = 0; i < 100; i++) {
      final state = (file['state'] ?? 'ACTIVE').toString();
      if (state == 'ACTIVE') {
        break;
      }
      if (state == 'FAILED') {
        throw const AppException('서버가 이 영상을 처리하지 못했어요. 다른 형식(mp4)으로 다시 시도해 주세요.');
      }
      if (i == 99) {
        throw const AppException('영상 처리가 너무 오래 걸려요. 더 짧은 영상으로 시도해 주세요.');
      }
      onStatus?.call('서버가 영상을 처리하는 중...');
      await _sleep(const Duration(seconds: 3));
      final http.Response check;
      try {
        check = await _client.get(
          Uri.parse('${AppConfig.geminiApiRoot}/$name'),
          headers: {'x-goog-api-key': _apiKey},
        ).timeout(AppConfig.requestTimeout);
      } catch (_) {
        continue; // 확인 요청 한 번 실패는 그냥 다시 시도
      }
      if (check.statusCode == 200) {
        file = _fileFrom(utf8.decode(check.bodyBytes));
      }
    }

    final uri = (file['uri'] ?? '').toString();
    if (uri.isEmpty) {
      throw const AppException('올린 파일의 주소를 받지 못했어요.');
    }
    return UploadedFile(
      name: name,
      uri: uri,
      mimeType: (file['mimeType'] ?? mimeType).toString(),
    );
  }

  /// 올린 파일을 지웁니다. (실패해도 48시간 뒤 자동으로 지워지니 조용히 넘어갑니다)
  Future<void> deleteFile(UploadedFile file) async {
    if (file.name.isEmpty) {
      return;
    }
    try {
      await _client.delete(
        Uri.parse('${AppConfig.geminiApiRoot}/${file.name}'),
        headers: {'x-goog-api-key': _apiKey},
      ).timeout(const Duration(seconds: 20));
    } catch (_) {
      // 무시
    }
  }

  void dispose() => _client.close();

  // ---------------------------------------------------------------------------
  // 응답 해석 (테스트하기 쉽게 static 으로 꺼내 두었어요)
  // ---------------------------------------------------------------------------

  /// {"blocks":[{original, translation, pronunciation}]} → TranslationResult
  static TranslationResult parseBlocks(String raw) {
    try {
      final decoded = jsonDecode(_stripFence(raw));
      final list = decoded is Map<String, dynamic> ? decoded['blocks'] : decoded;
      if (list is! List) {
        // 예전 모양({original, translation, pronunciation})으로 답한 경우
        return _parseResult(raw);
      }
      final blocks = <TextBlock>[];
      for (final item in list) {
        if (item is! Map) {
          continue;
        }
        final original = (item['original'] ?? '').toString().trim();
        final translation = (item['translation'] ?? '').toString().trim();
        if (original.isEmpty && translation.isEmpty) {
          continue;
        }
        blocks.add(
          TextBlock(
            original: original,
            translation: translation,
            pronunciation: (item['pronunciation'] ?? '').toString().trim(),
          ),
        );
      }
      if (blocks.isEmpty) {
        return const TranslationResult(translation: '인식된 글자가 없어요');
      }
      return TranslationResult.fromBlocks(blocks);
    } catch (_) {
      return TranslationResult(translation: raw.trim());
    }
  }

  /// [{"n":1,"t":"..."}] 또는 ["...", "..."] → 길이가 [count] 인 번역문 목록 (빠진 줄은 빈 문자열)
  static List<String> parseNumbered(String raw, int count) {
    final out = List<String>.filled(count, '');
    List<dynamic> decoded;
    try {
      decoded = jsonDecode(_stripFence(raw)) as List<dynamic>;
    } catch (_) {
      // JSON 이 아니면 줄 단위로 나눠 순서대로 채웁니다.
      final lines = raw.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
      for (var i = 0; i < lines.length && i < count; i++) {
        out[i] = lines[i].replaceFirst(RegExp(r'^\d+[.)]\s*'), '');
      }
      return out;
    }
    var position = 0; // 번호가 없는 항목은 순서대로 채움
    for (final item in decoded) {
      if (item is Map) {
        final rawN = item['n'];
        final n = rawN is int ? rawN : int.tryParse('$rawN');
        final index = n != null ? n - 1 : position;
        if (index >= 0 && index < count) {
          out[index] = (item['t'] ?? '').toString().trim();
        }
        position = index + 1;
      } else {
        if (position < count) {
          out[position] = item.toString().trim();
        }
        position++;
      }
    }
    return out;
  }

  /// [{"time":"0:12","original":"...","translation":"..."}] → 시간순 자막 줄
  static List<SubLine> parseTimedLines(String raw) {
    final out = <SubLine>[];
    List<dynamic> decoded;
    try {
      final j = jsonDecode(_stripFence(raw));
      decoded = j is List ? j : ((j as Map<String, dynamic>)['lines'] as List<dynamic>? ?? const []);
    } catch (_) {
      // JSON 이 아니면 "[0:12] 번역문" 줄 형식으로 읽어 봅니다.
      for (final line in raw.split('\n')) {
        final m = RegExp(r'^\s*\[?(\d{1,2}(?::\d{2}){1,2})\]?\s*(.+)$').firstMatch(line);
        if (m != null) {
          out.add(
            SubLine(
              start: parseTimeCode(m.group(1)!) ?? Duration.zero,
              original: '',
              translation: m.group(2)!.trim(),
            ),
          );
        }
      }
      return out;
    }
    var last = Duration.zero;
    for (final item in decoded) {
      if (item is! Map) {
        continue;
      }
      final translation = (item['translation'] ?? '').toString().trim();
      final original = (item['original'] ?? '').toString().trim();
      if (translation.isEmpty && original.isEmpty) {
        continue;
      }
      final start = parseTimeCode((item['time'] ?? '').toString()) ?? last;
      last = start;
      out.add(SubLine(start: start, original: original, translation: translation));
    }
    return out;
  }

  /// 모델이 "구간 기준 시각"(0:00부터)으로 답했으면 "영상 전체 기준"으로 옮겨 줍니다.
  /// (구간이 5:00~10:00 인데 모든 줄이 5:00 보다 앞이면, 구간 기준으로 답한 것으로 봅니다)
  static List<SubLine> shiftIntoSegment(List<SubLine> lines, Duration start, Duration end) {
    if (lines.isEmpty || start == Duration.zero) {
      return lines;
    }
    final length = end - start;
    final allBefore = lines.every((l) => l.start < start);
    final fits = lines.every((l) => l.start <= length + const Duration(seconds: 5));
    if (!(allBefore && fits)) {
      return lines;
    }
    return [
      for (final l in lines)
        SubLine(start: l.start + start, original: l.original, translation: l.translation),
    ];
  }

  /// {"lines":[{"src":"...","tr":"..."}],"carry":"..."} → LiveChunkResult
  static LiveChunkResult parseLiveChunk(String raw) {
    try {
      final j = jsonDecode(_stripFence(raw));
      final list = j is Map<String, dynamic> ? j['lines'] : j;
      final lines = <LivePair>[];
      if (list is List) {
        for (final item in list) {
          if (item is! Map) {
            continue;
          }
          final tr = (item['tr'] ?? item['translation'] ?? '').toString().trim();
          final src = (item['src'] ?? item['original'] ?? '').toString().trim();
          // [9차] 번역만 비어 있는 줄도 버리지 않습니다(예전엔 말이 빠를 때 이런 줄이 통째로 빠졌어요).
          // 원문이 있으면 남겨 두고 뒤에서 다시 번역해요.
          if (tr.isEmpty && src.isEmpty) {
            continue;
          }
          lines.add(LivePair(source: src, translation: tr));
        }
      }
      final carry = j is Map<String, dynamic> ? (j['carry'] ?? '').toString().trim() : '';
      final notes = j is Map<String, dynamic> ? (j['notes'] ?? '').toString().trim() : '';
      return LiveChunkResult(lines: lines, carry: carry, notes: notes);
    } catch (_) {
      final text = raw.trim();
      if (text.isEmpty) {
        return const LiveChunkResult(lines: []);
      }
      return LiveChunkResult(lines: [LivePair(source: '', translation: text)]);
    }
  }

  /// {"summary","speakers","tone","glossary":[{src,tr}]} → 프롬프트에 넣을 짧은 메모 글
  static String formatBrief(String raw) {
    try {
      final j = jsonDecode(_stripFence(raw));
      if (j is! Map) {
        return '';
      }
      final b = StringBuffer();
      void add(String label, Object? v) {
        final t = (v ?? '').toString().trim();
        if (t.isNotEmpty) {
          b.writeln('$label: $t');
        }
      }

      add('줄거리', j['summary']);
      add('말하는 사람·호칭', j['speakers']);
      add('말투', j['tone']);
      final g = j['glossary'];
      if (g is List && g.isNotEmpty) {
        final terms = <String>[];
        for (final item in g) {
          if (item is Map) {
            final src = (item['src'] ?? '').toString().trim();
            final tr = (item['tr'] ?? '').toString().trim();
            if (src.isNotEmpty && tr.isNotEmpty) {
              terms.add('$src=$tr');
            }
          }
        }
        if (terms.isNotEmpty) {
          b.writeln('표기: ${terms.join(', ')}');
        }
      }
      return b.toString().trim();
    } catch (_) {
      return '';
    }
  }

  // ---------------------------------------------------------------------------
  // 내부 구현
  // ---------------------------------------------------------------------------

  /// [8차] 번역 방향 규칙: "말한 언어의 반대 언어"로 옮깁니다.
  /// (예전에는 고른 방향만 따랐기 때문에, 한→일 상태에서 일본어 방송을 들으면 일본어가 그대로 나왔어요)
  String _pairRule(Direction dir) => '- 번역 방향: 원문이 일본어면 한국어로, 한국어면 일본어로 옮기세요'
      '(그 밖의 언어는 ${dir.targetName}로). 번역문(tr/t/translation)을 원문과 같은 언어로 쓰거나 원문을 그대로 베끼면 안 됩니다. '
      '짧은 감탄사·말버릇(예: だって → 그치만, えっ → 엣?)도 반드시 번역하세요.';

  String _instruction(Direction dir) => '당신은 한국어와 일본어를 모두 원어민처럼 구사하는 전문 통번역가입니다.\n'
      '- 원문 언어는 ${dir.sourceName}, 번역할 언어는 ${dir.targetName}입니다.\n'
      '- 직역보다 문맥과 말투(존댓말/반말)를 살려 자연스럽게 번역하세요.\n'
      '- 고유명사와 숫자는 정확히 유지하세요.\n'
      '- pronunciation에는 다음 규칙으로 발음을 적으세요: ${dir.pronunciationRule}\n'
      '- 번역 결과 외의 설명이나 인사말은 쓰지 마세요.';

  /// 영상을 직접 보고 번역할 때의 공통 규칙
  String _videoRules(Direction dir) => '당신은 한국어와 일본어 영상 전문 통번역가입니다.\n'
      '이 영상을 보고 들으며, 말소리를 번역해 자막을 만드세요.\n'
      '${_pairRule(dir)}\n'
      '- 자막 한 줄 = 한 문장(길면 의미 단위로 나눔). 각 줄에 그 말이 시작되는 시각(time), '
      '들은 원문(original), 번역문(translation)을 넣으세요.\n'
      '- 모든 말을 순서대로 빠짐없이 옮기되, 들리지 않은 내용을 지어내지 마세요.\n'
      '- 먼저 전체 흐름(누가, 무엇에 대해 말하는지)을 파악하고, 말투·호칭·고유명사를 끝까지 일관되게 유지하세요.\n'
      '- 화면에 보이는 이름·지명·자막 표기를 참고해 고유명사를 정확히 적으세요.\n'
      '- 직역하지 말고 자연스러운 자막 문장으로 쓰세요.';

  void _requireKey() {
    if (!hasApiKey) {
      throw const AppException(
        'API 키가 설정되지 않았어요.\n'
        '프로젝트 폴더에 env.json 을 만들고 아래처럼 실행해 주세요.\n'
        'flutter run --dart-define-from-file=env.json',
      );
    }
  }

  /// 요청 본문(JSON)을 만듭니다.
  /// ※ temperature/top_p/top_k 는 Gemini 3 계열에서 지원 중단되어 넣지 않습니다.
  Map<String, dynamic> _buildBody(
    List<Map<String, dynamic>> parts,
    Map<String, dynamic>? schema,
    String? mediaResolution, [
    String? thinking,
  ]) {
    final body = <String, dynamic>{
      'contents': [
        {
          'role': 'user',
          'parts': parts,
        },
      ],
    };
    final config = <String, dynamic>{};
    if (schema != null) {
      config['responseMimeType'] = 'application/json';
      config['responseSchema'] = schema;
    }
    if (mediaResolution != null) {
      config['mediaResolution'] = mediaResolution;
    }
    if (thinking != null) {
      // Gemini 3 계열: 모델이 답하기 전에 "생각"하는 양. low 면 훨씬 빨리 답해요.
      config['thinkingConfig'] = {'thinkingLevel': thinking};
    }
    if (config.isNotEmpty) {
      body['generationConfig'] = config;
    }
    return body;
  }

  /// 모델 후보를 차례로 시도해서, 답변 "텍스트"만 꺼내 돌려줍니다.
  ///  - [busyRetries]: 모든 모델이 "한도 초과(429)/서버 바쁨(5xx)"일 때 잠깐 기다렸다가 다시 도는 횟수.
  ///    (긴 영상처럼 요청을 여러 번 보내는 작업이 중간에 멈추지 않게 해 줍니다)
  ///  - [thinking]: 생각 양(low 등). 이 옵션을 모르는 모델이면 빼고 다시 보냅니다.
  ///  - [nextModelOnTimeout]: 한 모델이 시간 안에 답하지 않으면 다음 모델로 넘어갈지
  ///    (실시간처럼 늦으면 의미가 없는 요청은 false → 바로 포기)
  Future<String> _generate(
    List<Map<String, dynamic>> parts, {
    Map<String, dynamic>? schema,
    List<String>? models,
    String? mediaResolution,
    String? thinking,
    Duration? timeout,
    int busyRetries = 0,
    bool nextModelOnTimeout = true,
  }) async {
    _requireKey();
    final candidates = models ?? _fastModels;
    var resolution = mediaResolution;
    var think = thinking;
    var body = jsonEncode(_buildBody(parts, schema, resolution, think));
    AppException? lastError;

    for (var round = 0; round <= busyRetries; round++) {
      if (round > 0) {
        await _sleep(Duration(seconds: 15 * round)); // 15초, 30초, 45초 ... 기다렸다 재시도
      }
      var onlyBusy = true;
      var tried = 0;

      for (var i = 0; i < candidates.length; i++) {
        final model = candidates[i];
        if (_unavailable.contains(model)) {
          continue;
        }
        tried++;
        final http.Response response;
        try {
          response = await _post(model, body, timeout ?? AppConfig.requestTimeout);
        } on AppException catch (e) {
          // [8차] 한 모델이 너무 오래 걸리거나 연결이 끊기면, 전체를 실패시키지 않고 다음 모델로 넘어갑니다.
          if (!nextModelOnTimeout || !e.transient) {
            rethrow;
          }
          lastError = e;
          continue;
        }
        // 한글/일본어가 깨지지 않도록 bodyBytes를 직접 utf8로 해석합니다.
        final raw = utf8.decode(response.bodyBytes, allowMalformed: true);
        final status = response.statusCode;

        if (status == 200) {
          return _extractText(raw);
        }

        // 해상도 옵션을 모르는 모델/버전이면 그 옵션만 빼고 같은 모델로 한 번 더 시도합니다.
        if (status == 400 && resolution != null && raw.toLowerCase().contains('resolution')) {
          resolution = null;
          body = jsonEncode(_buildBody(parts, schema, null, think));
          i--;
          tried--;
          continue;
        }
        // 생각 양 옵션을 모르는 모델이면 그 옵션만 빼고 같은 모델로 한 번 더 시도합니다.
        if (status == 400 && think != null && raw.toLowerCase().contains('thinking')) {
          think = null;
          body = jsonEncode(_buildBody(parts, schema, resolution, null));
          i--;
          tried--;
          continue;
        }

        lastError = AppException(
          _explainHttpError(status, raw, model),
          transient: status == 429 || status >= 500,
        );
        if (status == 404) {
          _unavailable.add(model); // 사라진 모델: 앞으로 건너뜀
          onlyBusy = false;
          continue;
        }
        if (status == 429 || status >= 500) {
          continue; // 이 모델의 한도가 찼거나 서버가 바쁨: 다음 모델 시도 (한도는 모델마다 따로 계산돼요)
        }
        throw lastError; // 그 외 오류(키 오류 등)는 모델을 바꿔도 소용없으니 바로 알림
      }

      if (tried == 0 || !onlyBusy) {
        break; // 쓸 모델이 없거나, 기다려도 소용없는 경우
      }
    }

    throw lastError ??
        const AppException('사용할 수 있는 모델이 없어요. lib/core/app_config.dart 의 geminiModels 를 확인해 주세요.');
  }

  Future<http.Response> _post(String model, String body, Duration timeout) async {
    try {
      return await _client
          .post(
            Uri.parse('${AppConfig.geminiBaseUrl}/$model:generateContent'),
            headers: {
              'Content-Type': 'application/json',
              'x-goog-api-key': _apiKey,
            },
            body: body,
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const AppException('응답이 너무 오래 걸려요. 잠시 뒤 다시 시도해 주세요.', transient: true);
    } catch (e) {
      throw AppException('인터넷 연결을 확인해 주세요. ($e)', transient: true);
    }
  }

  Map<String, dynamic> _fileFrom(String raw) {
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final f = j['file'];
      return f is Map<String, dynamic> ? f : j;
    } catch (_) {
      throw const AppException('업로드 응답을 이해하지 못했어요. 잠시 뒤 다시 시도해 주세요.');
    }
  }

  /// 응답 JSON에서 모델이 쓴 글만 이어 붙여 꺼냅니다.
  String _extractText(String raw) {
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final candidates = json['candidates'] as List<dynamic>?;

    if (candidates == null || candidates.isEmpty) {
      final feedback = json['promptFeedback'] as Map<String, dynamic>?;
      final block = feedback?['blockReason'];
      throw AppException(
        block != null ? '안전 필터에 의해 차단됐어요 ($block).' : '모델이 빈 응답을 보냈어요.',
      );
    }

    final first = candidates.first as Map<String, dynamic>;
    final content = first['content'] as Map<String, dynamic>?;
    final parts = content?['parts'] as List<dynamic>?;
    if (parts == null || parts.isEmpty) {
      final reason = first['finishReason'];
      throw AppException('모델이 답을 만들지 못했어요 (사유: $reason).');
    }

    final buffer = StringBuffer();
    for (final p in parts) {
      final part = p as Map<String, dynamic>;
      if (part['thought'] == true) {
        continue; // 모델의 "생각 과정"은 답이 아니므로 건너뜀
      }
      final t = part['text'];
      if (t is String) {
        buffer.write(t);
      }
    }
    final out = buffer.toString().trim();
    if (out.isEmpty) {
      throw const AppException('모델이 빈 텍스트를 보냈어요. 다시 시도해 주세요.');
    }
    return out;
  }

  String _explainHttpError(int status, String raw, String model) {
    // 2026년부터 AI Studio 키는 "AQ." 로 시작합니다. 드물게 이 키가 특정 프로젝트에서
    // 인증되지 않아 401(ACCESS_TOKEN_TYPE_UNSUPPORTED)이 나는 경우가 보고돼 있어 따로 안내합니다.
    final tokenTypeProblem = raw.contains('ACCESS_TOKEN_TYPE_UNSUPPORTED');
    final keyHint = tokenTypeProblem
        ? '이 키(AQ. 형식)가 이 프로젝트에서 인증되지 않았어요. AI Studio에서 다른 프로젝트로 키를 새로 만들어 env.json 에 넣어 보세요.'
        : '키를 다시 복사해 env.json 에 넣어 주세요. (앞뒤 공백, 따옴표, 잘린 글자가 없는지 확인)';

    var detail = '';
    try {
      final err = (jsonDecode(raw) as Map<String, dynamic>)['error'] as Map<String, dynamic>?;
      detail = (err?['message'] ?? '').toString();
    } catch (_) {
      // 오류 본문이 JSON이 아니면 detail은 비워 둡니다.
    }

    switch (status) {
      case 400:
        return '요청이 올바르지 않아요 (400). 파일 형식이나 영상 주소(공개 영상인지)를 확인해 주세요.\n$detail';
      case 401:
      case 403:
        return 'API 키가 거절됐어요 ($status).\n$keyHint\n$detail';
      case 404:
        return '모델을 찾을 수 없어요 (404, $model). app_config.dart 의 geminiModels 를 확인해 주세요.\n$detail';
      case 429:
        return '무료 사용량 한도에 걸렸어요 (429, $model). 1분쯤 기다렸다가 다시 해 보세요.\n$detail';
      default:
        if (status >= 500) {
          return 'Gemini 서버가 바빠요 ($status). 잠시 뒤 다시 시도해 주세요.\n$detail';
        }
        return '알 수 없는 오류가 났어요 ($status).\n$detail';
    }
  }

  static TranslationResult _parseResult(String raw) {
    try {
      final map = jsonDecode(_stripFence(raw)) as Map<String, dynamic>;
      return TranslationResult(
        original: (map['original'] ?? '').toString(),
        translation: (map['translation'] ?? '').toString(),
        pronunciation: (map['pronunciation'] ?? '').toString(),
      );
    } catch (_) {
      // JSON이 아니어도 앱이 멈추지 않게, 받은 글 그대로 보여 줍니다.
      return TranslationResult(translation: raw.trim());
    }
  }

  /// 혹시 ```json ... ``` 코드블록으로 감싸져 오면 벗겨냅니다.
  static String _stripFence(String s) {
    var t = s.trim();
    if (t.startsWith('```')) {
      t = t.replaceFirst(RegExp(r'^```[a-zA-Z]*\s*'), '');
      t = t.replaceFirst(RegExp(r'\s*```$'), '');
    }
    return t.trim();
  }
}
