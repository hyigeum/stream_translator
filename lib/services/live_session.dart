// live_session.dart — 실시간 번역 한 판(시작 ~ 정지)을 진행하는 담당.
//
//   소리 구간 받기(LiveAudioSource) → 앞 문맥과 함께 번역(AiAgent) → 자막 줄을 화면에 전달
//
// "문맥을 최대한 파악"하기 위해 번역할 때마다 아래 네 가지를 같이 넘깁니다.
//   1) 방송 제목
//   2) 방송 메모 (8차: 화제·말하는 사람·고유명사 표기를 모델이 구간마다 고쳐 써서 계속 이어 감)
//   3) 직전 자막 몇 줄 (원문 → 번역)
//   4) 앞 구간 끝에서 끝나지 않은 말 (다음 구간의 첫 부분과 이어 붙여 한 문장으로 번역)
//
// [9차] 말이 빠를 때 빠짐(스킵)·미번역·문맥 끊김을 줄이려고
//   - 소리를 "말이 쉬는 틈"에서 자르고(마이크), 틈이 없으면 끝을 겹쳐 보냅니다 → 겹친 정도를 번역기에 알려 줌
//   - 번역에 실패한 구간을 버리지 않고 되돌려 다음 구간과 합쳐 다시 보냅니다 (한 번까지)
//   - 겹쳐 보내서 생긴 "직전 줄 반복"은 걸러 냅니다

import 'dart:async';
import 'dart:math' as math;

import '../core/app_config.dart';
import '../core/app_exception.dart';
import '../models/direction.dart';
import '../models/live_models.dart';
import 'ai_agent.dart';
import 'live_sound_source.dart';

class LiveSession {
  LiveSession({
    required this.agent,
    required this.source,
    required this.direction,
    required this.onLine,
    required this.onStatus,
    this.title = '',
    this.chunkSeconds = AppConfig.liveChunkSeconds,
    this.maxChunkSeconds = AppConfig.liveMaxChunkSeconds,
    this.contextLines = AppConfig.liveContextLines,
    this.maxFailures = 6,
    this.startStatus = '방송에 연결하는 중...',
    Future<void> Function(Duration)? sleep,
  }) : _sleep = sleep ?? ((d) => Future<void>.delayed(d));

  final AiAgent agent;
  final LiveSoundSource source;
  final Direction direction;
  final String title;
  final double chunkSeconds;
  final double maxChunkSeconds;
  final int contextLines;

  /// "잠깐 뒤면 풀릴" 실패(서버 바쁨·한도·지연)가 이만큼 연달아 나면 멈춥니다.
  /// 그 밖의 실패(키 오류 등)는 기다려도 소용없으니 3번 만에 멈춰요.
  final int maxFailures;

  /// 시작할 때 보여 줄 안내 글 (마이크일 때는 "마이크를 켜는 중...")
  final String startStatus;
  final Future<void> Function(Duration) _sleep;

  /// 새 자막 줄이 나올 때마다 불립니다.
  final void Function(LivePair line) onLine;

  /// 진행 상황 안내 글이 바뀔 때마다 불립니다.
  final void Function(String status) onStatus;

  final List<LivePair> _recent = [];

  /// [8차] 방송 전체의 흐름 메모 (모델이 구간마다 고쳐 써서 돌려줌) — 오래 들을수록 문맥이 쌓여요.
  String _notes = '';
  String get notes => _notes;

  /// 지금까지 받은(번역했거나 건너뛴) 소리 길이(초) — 자막 줄에 "몇 분 몇 초쯤의 말"인지 붙이는 데 씀
  double _heardSeconds = 0;
  String _carry = '';
  int _carryRounds = 0;
  bool _stopped = false;

  /// [9차] 바로 앞 구간이 "실패해서 되돌린" 것인지 (같은 소리를 두 번 넘게 되돌리지 않기 위해)
  bool _lastWasRequeued = false;

  /// 지금까지 번역한 소리 길이(초)
  double translatedSeconds = 0;

  bool get isStopped => _stopped;

  void stop() {
    _stopped = true;
    source.stop();
  }

  /// 방송이 끝나거나 stop() 될 때까지 계속 돕니다. 계속 실패하면 AppException 으로 끝납니다.
  Future<void> run() async {
    var failures = 0;
    source.start();
    onStatus(startStatus);

    while (!_stopped) {
      // [7차 수정] 예전에는 기다리기 전에 한 번만 글을 바꿔서, 소리가 쌓여도 "0 / 8초"에 멈춘 것처럼 보였어요.
      // 이제 기다리는 동안 0.5초마다 쌓인 시간과 마이크 소리 크기를 다시 보여 줍니다.
      Timer? ticker;
      if (source.bufferedSeconds < chunkSeconds) {
        _showCollecting();
        ticker = Timer.periodic(const Duration(milliseconds: 500), (_) {
          if (!_stopped) {
            _showCollecting();
          }
        });
      }
      final AudioChunk? chunk;
      try {
        chunk = await source.next(minSeconds: chunkSeconds, maxSeconds: maxChunkSeconds);
      } finally {
        ticker?.cancel();
      }
      _lastCollecting = null;
      _note = '';
      if (chunk == null || _stopped) {
        break;
      }

      final behind = source.bufferedSeconds;
      final dropped = source.droppedSeconds.round();
      onStatus(
        '번역 중... (${chunk.seconds.round()}초 분량'
        '${behind > chunkSeconds ? ', ${behind.round()}초 밀림' : ''}'
        '${dropped > 0 ? ', 밀려서 건너뛴 소리 $dropped초' : ''})',
      );

      // 같은 미완성 문장을 두 번 넘게 미루거나 너무 길어지면, 이번에는 미루지 말고 번역하게 합니다.
      final flush = _carryRounds >= 2 || _carry.length > 160;
      // 이 구간이 시작된 대략의 시각 = 앞에서 받은 소리 + 밀려서 건너뛴 소리 (겹쳐 보낸 앞부분은 빼고)
      final chunkAt = Duration(
        milliseconds: (math.max(0.0, _heardSeconds + source.droppedSeconds - chunk.leadOverlapSeconds) * 1000).round(),
      );
      _heardSeconds += chunk.newSeconds;
      try {
        final result = await agent.translateLiveAudio(
          chunk.bytes,
          chunk.mimeType,
          direction,
          seconds: chunk.seconds,
          title: title,
          context: _recent,
          notes: _notes,
          carry: _carry,
          flushCarry: flush,
          leadOverlapSeconds: chunk.leadOverlapSeconds,
          endsAtPause: chunk.endsAtPause,
        );
        failures = 0;
        _lastWasRequeued = false;
        translatedSeconds += chunk.newSeconds;
        if (_stopped) {
          break;
        }
        if (result.notes.isNotEmpty) {
          _notes = result.notes.length > 600 ? result.notes.substring(0, 600) : result.notes;
        }
        var first = true;
        for (final line in result.lines) {
          // 겹쳐 보낸 구간에서 직전 줄을 다시 적은 경우는 건너뜁니다.
          if (isRepeatOf(line, _recent.isEmpty ? null : _recent.last, overlapped: first && chunk.leadOverlapSeconds > 0)) {
            first = false;
            continue;
          }
          first = false;
          final stamped = line.copyWith(at: chunkAt);
          _recent.add(stamped);
          onLine(stamped);
        }
        while (_recent.length > contextLines) {
          _recent.removeAt(0);
        }
        if (result.carry.isEmpty || flush) {
          _carry = '';
          _carryRounds = 0;
        } else {
          _carry = result.carry;
          _carryRounds++;
        }
      } on AppException catch (e) {
        failures++;
        if (failures >= (e.transient ? maxFailures : 3)) {
          rethrow;
        }
        // [9차] 실패한 구간은 버리지 않고 되돌려, 다음 구간과 합쳐 한 번 더 보냅니다. (같은 소리는 한 번까지만)
        final reason = e.message.split('\n').first;
        if (!_stopped && !_lastWasRequeued && source.requeue(chunk)) {
          _lastWasRequeued = true;
          _heardSeconds -= chunk.newSeconds;
          onStatus('번역이 늦어져 이 구간을 다음 구간과 합쳐 다시 보낼게요: $reason');
        } else {
          _lastWasRequeued = false;
          // 가끔의 실패(한도·서버 바쁨)는 그 구간만 건너뛰고 계속합니다. 연달아 실패하면 조금씩 더 쉬었다가 시도해요.
          onStatus('이 구간은 번역하지 못해 건너뜁니다: $reason');
        }
        if (failures >= 2) {
          await _sleep(Duration(seconds: 2 * (failures - 1)));
        }
      }
    }
    onStatus(source.isEnded && !_stopped ? '방송이 끝났어요.' : '정지했어요.');
  }

  String? _lastCollecting;
  String _note = '';

  /// 소리 공급원이 보내는 짧은 안내(조용해서 건너뜀, 마이크 다시 켜는 중 등)를 "모으는 중" 글 아래에 붙여 보여 줍니다.
  void note(String text) {
    if (_stopped) {
      return;
    }
    _note = text;
    _lastCollecting = null;
    _showCollecting(force: true);
  }

  void _showCollecting({bool force = false}) {
    final waiting = source.bufferedSeconds;
    final level = source.inputLevel;
    if (!force && waiting <= 0 && level == null && translatedSeconds == 0) {
      // 아직 소리가 하나도 안 왔어요 (마이크 허용 팝업·방송 연결 중) → 시작 안내를 그대로 둡니다.
      return;
    }
    var text = '소리를 모으는 중... (${waiting.floor()} / ${chunkSeconds.round()}초)';
    if (level != null) {
      text += '\n마이크 소리 크기 ${levelBar(level)}';
      if (level < AppConfig.micSilenceRms) {
        text += '  (거의 안 들려요 — 영상 재생·폰 볼륨을 확인해 주세요)';
      }
    }
    if (_note.isNotEmpty) {
      text += '\n$_note';
    }
    if (text != _lastCollecting) {
      _lastCollecting = text;
      onStatus(text);
    }
  }
}

/// 소리 크기(RMS 0~32767)를 ▮▮▮▯▯ 모양 막대로 바꿉니다. (사람 귀처럼 로그 눈금)
String levelBar(double rms, {int cells = 10}) {
  // 약 30(아주 조용) ~ 6000(아주 큼) 사이를 칸 수로 나눕니다.
  const low = 30.0;
  const high = 6000.0;
  var ratio = rms <= low ? 0.0 : (math.log(rms / low) / math.log(high / low));
  ratio = ratio.clamp(0.0, 1.0).toDouble();
  final filled = (ratio * cells).round();
  return '${'▮' * filled}${'▯' * (cells - filled)}';
}
