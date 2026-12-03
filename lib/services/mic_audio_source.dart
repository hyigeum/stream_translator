// mic_audio_source.dart — 폰 마이크로 "들리는 소리"를 받아 번역기에 넘길 구간으로 잘라 줍니다.
//
// 유튜브 방송은 유튜브가 허용한 공식 플레이어로 재생하고, 앱은 그 소리를 마이크로 듣습니다.
// (유튜브의 내부 주소를 건드리지 않으므로 유튜브가 접근 방식을 바꿔도 영향을 받지 않아요.)
//
//   마이크(PCM 흐름) → 쌓기 → next() 때 소리 크기를 맞추고 WAV 로 포장해 한 구간으로 돌려줌
//   조용한 구간(말소리 없음)은 번역하지 않고 버립니다.
//
// [7차 수정]
//   - 마이크에서 소리 데이터가 아예 안 들어오면 영원히 기다리지 않고, 한 번 다시 켜 본 뒤 그래도 안 되면 오류로 알립니다.
//   - 스피커 → 마이크로 들은 소리는 작기 때문에, 번역기에 보내기 전에 앱이 직접 소리 크기를 키웁니다.
//   - 화면에 "마이크에 들리는 소리 크기"를 보여 줄 수 있게 inputLevel 을 제공합니다.
//
// [9차 수정] 말이 빠르면 자막이 빠지거나(스킵) 문맥이 끊겨 오번역 나던 문제
//   - 정확히 N초에서 자르지 않고, N초 근처에서 "말이 잠깐 쉬는 틈"을 찾아 자릅니다. (최대 [pauseGraceSeconds]초 더 기다림)
//   - 틈이 없으면 가장 조용한 곳에서 자르고, 앞 구간 끝 [overlapSeconds]초를 다음 구간 앞에 겹쳐 보냅니다.
//   - "조용한 구간" 판단을 평균 크기 대신 "말소리가 들린 시간"으로 바꿔, 짧은 대답을 버리지 않아요.
//   - 번역에 실패한 구간은 requeue() 로 되돌려 다음 구간과 합쳐 다시 보냅니다.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../core/app_config.dart';
import '../core/app_exception.dart';
import '../core/speech_cut.dart';
import '../core/wav.dart';
import 'live_sound_source.dart';
import 'pcm_mic.dart';

class MicAudioSource implements LiveSoundSource {
  MicAudioSource({
    required this.mic,
    this.sampleRate = AppConfig.micSampleRate,
    this.silenceRms = AppConfig.micSilenceRms,
    this.maxBufferSeconds = AppConfig.liveMaxBacklogSeconds,
    this.noDataTimeout = AppConfig.micNoDataTimeout,
    this.pauseGraceSeconds = AppConfig.livePauseGraceSeconds,
    this.overlapSeconds = AppConfig.liveOverlapSeconds,
    this.onNote,
    Future<void> Function(Duration)? sleep,
    DateTime Function()? now,
  })  : _sleep = sleep ?? ((d) => Future<void>.delayed(d)),
        _now = now ?? DateTime.now;

  final PcmMic mic;
  final int sampleRate;

  /// 이보다 조용한 구간은 "말소리 없음"으로 보고 건너뜁니다.
  final double silenceRms;

  /// 번역이 너무 밀리면 이보다 오래된 소리는 버립니다.
  final double maxBufferSeconds;

  /// 마이크를 켰는데 이 시간 동안 소리 데이터가 한 번도 안 오면 "마이크가 막힌 것"으로 봅니다.
  final Duration noDataTimeout;

  /// [9차] 정해진 길이가 찬 뒤 "말이 쉬는 틈"을 기다려 주는 최대 시간(초)
  final double pauseGraceSeconds;

  /// [9차] 틈 없이 잘랐을 때 다음 구간 앞에 겹쳐 보낼 길이(초)
  final double overlapSeconds;

  /// 화면에 알려 줄 짧은 안내 (예: 조용해서 건너뜀)
  final void Function(String note)? onNote;
  final Future<void> Function(Duration) _sleep;
  final DateTime Function() _now;

  final BytesBuilder _buffer = BytesBuilder(copy: false);
  StreamSubscription<Uint8List>? _sub;
  AppException? _error;
  bool _started = false;
  bool _stopped = false;
  bool _restarting = false;
  int _restarts = 0;
  double _dropped = 0;
  double _level = 0;

  /// [9차] 정해진 길이가 처음 찬 때 (여기서부터 "틈"을 최대 pauseGraceSeconds 동안 기다림)
  DateTime? _fullSince;

  /// [9차] 다음에 꺼낼 덩어리 앞에 겹쳐 붙어 있는 길이(초)
  double _leadOverlap = 0;

  /// [9차] 마지막으로 꺼낸 덩어리(되돌리기용): 원래 소리, 그 뒤에 다시 남겨 둔 겹침 길이(바이트)
  AudioChunk? _lastChunk;
  Uint8List? _lastRaw;
  int _lastKeptTail = 0;

  /// 마이크 데이터를 기다리기 시작한 때 (권한 팝업이 끝나고 마이크가 켜진 순간)
  DateTime? _listeningSince;

  /// 마지막으로 소리 데이터가 들어온 때
  DateTime? _lastDataAt;

  int get _bytesPerSecond => sampleRate * 2; // 16비트 = 2바이트

  @override
  double get bufferedSeconds => _buffer.length / _bytesPerSecond;

  @override
  double get droppedSeconds => _dropped;

  /// 최근에 마이크로 들린 소리 크기 (RMS, 0~32767)
  @override
  double? get inputLevel => _lastDataAt == null ? null : _level;

  /// 마이크는 stop() 할 때까지 계속 듣습니다.
  @override
  bool get isEnded => false;

  @override
  void start() {
    if (_started) {
      return;
    }
    _started = true;
    unawaited(_begin());
  }

  Future<void> _begin() async {
    try {
      final allowed = await mic.requestPermission();
      if (!allowed) {
        _error = const AppException(
          '마이크 권한이 필요해요.\n폰 설정 > 앱 > stream_translator > 권한 > 마이크 를 "허용"으로 바꾼 뒤 다시 시작해 주세요.',
        );
        return;
      }
      await _openMic();
    } catch (e) {
      _error = AppException('마이크를 켜지 못했어요. 다른 앱(통화·녹음·음성 비서)이 마이크를 쓰고 있지 않은지 확인해 주세요. ($e)');
    }
  }

  Future<void> _openMic() async {
    if (_stopped) {
      return;
    }
    final stream = await mic.start(sampleRate).timeout(
          const Duration(seconds: 10),
          onTimeout: () => throw TimeoutException('마이크가 10초 안에 켜지지 않았어요'),
        );
    if (_stopped) {
      await mic.stop();
      return;
    }
    await _sub?.cancel();
    _sub = stream.listen(
      _onData,
      onError: (Object e) {
        _error = AppException('마이크에서 소리를 받지 못했어요: $e');
      },
    );
    _listeningSince = _now();
  }

  /// 소리 데이터가 안 오면 마이크를 한 번 껐다 켭니다. 그래도 안 오면 오류.
  Future<void> _restartMic() async {
    _restarting = true;
    _restarts++;
    onNote?.call('마이크 소리가 들어오지 않아 마이크를 다시 켜는 중이에요...');
    try {
      await _sub?.cancel();
      _sub = null;
      try {
        await mic.stop();
      } catch (_) {
        // 이미 멈춘 경우
      }
      await _openMic();
    } catch (e) {
      _error = AppException('마이크를 다시 켜지 못했어요. ($e)');
    } finally {
      _restarting = false;
    }
  }

  void _onData(Uint8List data) {
    if (_stopped || data.isEmpty) {
      return;
    }
    _lastDataAt = _now();
    // 화면 표시용 소리 크기 (조금씩 부드럽게 따라감)
    final rms = pcm16Rms(data);
    _level = _level == 0 ? rms : _level * 0.6 + rms * 0.4;

    _buffer.add(data);
    final maxBytes = (maxBufferSeconds * _bytesPerSecond).round();
    if (_buffer.length > maxBytes) {
      final all = _buffer.takeBytes();
      var cut = all.length - maxBytes;
      cut -= cut % 2; // 16비트(2바이트) 경계에 맞춤
      _dropped += cut / _bytesPerSecond;
      _buffer.add(Uint8List.sublistView(all, cut));
    }
  }

  /// 마이크가 켜졌는데 데이터가 너무 오래 안 오는지 확인합니다.
  Future<void> _checkNoData() async {
    final since = _lastDataAt ?? _listeningSince;
    if (since == null || _restarting) {
      return; // 아직 권한 팝업 중이거나 켜는 중
    }
    if (_now().difference(since) < noDataTimeout) {
      return;
    }
    if (_restarts < 1) {
      await _restartMic();
      return;
    }
    _error = AppException(
      '마이크에서 소리 데이터가 ${noDataTimeout.inSeconds}초 넘게 들어오지 않아요.\n'
      '- 다른 앱(통화·녹음·음성 비서·화면 녹화)이 마이크를 쓰고 있으면 끄고 다시 시작해 주세요.\n'
      '- 폰 설정 > 개인정보 보호 > 마이크 접근이 켜져 있는지 확인해 주세요.\n'
      '- 그래도 안 되면 앱을 완전히 껐다 켜 주세요.',
    );
  }

  @override
  Future<AudioChunk?> next({required double minSeconds, required double maxSeconds}) async {
    start();
    while (true) {
      if (_stopped) {
        return null;
      }
      if (_error != null) {
        throw _error!;
      }
      if (bufferedSeconds >= minSeconds) {
        final chunk = _tryCut(minSeconds, maxSeconds);
        if (chunk != null) {
          return chunk;
        }
        // 아직 "말이 쉬는 틈"을 기다리는 중 (또는 조용한 구간을 버렸음) → 조금 더 모읍니다.
      } else {
        _fullSince = null;
      }
      await _checkNoData();
      if (_error != null) {
        throw _error!;
      }
      await _sleep(const Duration(milliseconds: 150));
    }
  }

  /// 쌓인 소리에서 한 구간을 잘라 봅니다. 아직 자를 때가 아니면 null.
  AudioChunk? _tryCut(double minSeconds, double maxSeconds) {
    final all = _buffer.toBytes();
    final buffered = all.length / _bytesPerSecond;
    final limit = math.min(buffered, maxSeconds);
    final levels = blockLevels(Uint8List.sublistView(all, 0, _alignedBytes(limit)), sampleRate);

    // 1) 말소리가 거의 없으면(0.25초 미만) 번역하지 않고 버립니다.
    //    단 끝 0.5초는 남겨 둡니다 (말이 막 시작되는 중일 수 있어요).
    if (voicedSeconds(levels, silenceRms * 1.2) < 0.25) {
      _dropFront(_alignedBytes(math.max(0, limit - 0.5)));
      _leadOverlap = 0;
      _fullSince = null;
      onNote?.call('조용한 구간이라 건너뛰었어요. 영상이 재생 중인지, 폰 볼륨이 충분히 큰지 확인해 주세요.');
      return null;
    }

    final now = _now();
    _fullSince ??= now;
    final waited = now.difference(_fullSince!).inMilliseconds / 1000;
    final stalled = _lastDataAt == null || now.difference(_lastDataAt!).inMilliseconds >= 400;
    final mustCut = buffered >= maxSeconds || waited >= pauseGraceSeconds;

    // 2) 정해진 길이 근처에서 "말이 쉬는 틈"을 찾습니다. (끝에서 0.15초는 다음 소리가 막 들어오는 중이라 빼요)
    final searchFrom = math.max(0.5, minSeconds * 0.6);
    final pause = findSpeechCut(
      levels,
      fromSeconds: searchFrom,
      toSeconds: limit - 0.15,
      silenceRms: silenceRms,
    );
    if (pause != null) {
      final upto = (pause.seconds / speechBlockSeconds).floor().clamp(0, levels.length).toInt();
      if (voicedSeconds(levels.sublist(0, upto), silenceRms * 1.2) < 0.25) {
        // 틈 앞쪽이 거의 조용함 (말이 틈 뒤에서 막 시작됨) → 앞쪽만 버리고 계속 모읍니다.
        _dropFront(_alignedBytes(pause.seconds));
        _leadOverlap = 0;
        _fullSince = null;
        return null;
      }
      return _emit(all, _alignedBytes(pause.seconds), keepTail: 0, endsAtPause: true);
    }

    // 3) 틈이 없음: 소리가 더 안 들어오고 있으면 있는 만큼 다 보내고,
    //    아직 들어오는 중이면 틈을 조금 더 기다립니다.
    if (stalled && buffered <= maxSeconds) {
      return _emit(all, all.length, keepTail: 0, endsAtPause: false);
    }
    if (!mustCut) {
      return null;
    }

    // 4) 쉬지 않고 빠르게 말하는 중: 끝 1.5초 안에서 가장 조용한 곳을 자르고, 끝 부분을 다음 구간 앞에 겹쳐 둡니다.
    final quiet = findSpeechCut(
      levels,
      fromSeconds: math.max(searchFrom, limit - 1.5),
      toSeconds: limit,
      silenceRms: silenceRms,
      preferPause: false,
      windowSeconds: 0.04, // 빠른 말의 음절 사이 아주 짧은 틈까지 찾도록 좁은 창으로
    );
    final cutBytes = _alignedBytes(quiet?.seconds ?? limit);
    final keep = cutBytes >= all.length ? 0 : _alignedBytes(math.min(overlapSeconds, cutBytes / _bytesPerSecond / 2));
    return _emit(all, cutBytes, keepTail: keep, endsAtPause: false);
  }

  /// 앞에서 [cut] 바이트를 한 구간으로 내보내고, 남은 소리(+ 겹칠 끝부분 [keepTail] 바이트)는 다시 쌓아 둡니다.
  AudioChunk _emit(Uint8List all, int cut, {required int keepTail, required bool endsAtPause}) {
    final raw = Uint8List.fromList(Uint8List.sublistView(all, 0, cut));
    _buffer.clear();
    _buffer.add(Uint8List.sublistView(all, cut - keepTail));
    final loud = boostPcm16(raw);
    final chunk = AudioChunk(
      bytes: pcm16ToWav(loud, sampleRate: sampleRate),
      mimeType: 'audio/wav',
      seconds: raw.lengthInBytes / _bytesPerSecond,
      leadOverlapSeconds: _leadOverlap,
      endsAtPause: endsAtPause,
    );
    _leadOverlap = keepTail / _bytesPerSecond;
    _fullSince = null;
    _lastChunk = chunk;
    _lastRaw = raw;
    _lastKeptTail = keepTail;
    return chunk;
  }

  @override
  bool requeue(AudioChunk chunk) {
    final raw = _lastRaw;
    if (_stopped || raw == null || !identical(chunk, _lastChunk)) {
      return false;
    }
    if (bufferedSeconds + chunk.newSeconds > maxBufferSeconds) {
      return false; // 이미 많이 밀렸으면 되돌리지 않고 현재 방송을 따라갑니다
    }
    // 겹쳐 남겨 둔 끝부분은 이미 버퍼 맨 앞에 있으니, 그만큼은 빼고 앞에 붙입니다.
    final rest = _buffer.takeBytes();
    _buffer
      ..add(Uint8List.sublistView(raw, 0, raw.length - _lastKeptTail))
      ..add(rest);
    _leadOverlap = chunk.leadOverlapSeconds;
    _lastChunk = null;
    _lastRaw = null;
    _lastKeptTail = 0;
    return true;
  }

  /// 초 → 16비트 경계에 맞춘 바이트 수 (버퍼 길이를 넘지 않게)
  int _alignedBytes(double seconds) {
    var n = (seconds * _bytesPerSecond).round();
    n -= n % 2;
    final max = _buffer.length - _buffer.length % 2;
    return n.clamp(0, max).toInt();
  }

  void _dropFront(int bytes) {
    final all = _buffer.takeBytes();
    _buffer.add(Uint8List.sublistView(all, bytes));
  }

  @override
  void stop() {
    if (_stopped) {
      return;
    }
    _stopped = true;
    unawaited(_sub?.cancel());
    _sub = null;
    unawaited(_shutdownMic());
  }

  Future<void> _shutdownMic() async {
    try {
      await mic.stop();
    } catch (_) {
      // 이미 멈춘 경우
    }
    mic.dispose();
  }
}

/// 작은 소리를 번역기가 잘 알아듣도록 키웁니다. (가장 큰 소리가 약 [targetPeak]가 되게, 최대 [maxGain]배)
/// 이미 충분히 크면 그대로 돌려줍니다.
Uint8List boostPcm16(Uint8List pcm, {int targetPeak = 26000, double maxGain = 8}) {
  final samples = pcm.lengthInBytes ~/ 2;
  if (samples == 0) {
    return pcm;
  }
  final src = ByteData.sublistView(pcm);
  var peak = 0;
  for (var i = 0; i < samples; i++) {
    final v = src.getInt16(i * 2, Endian.little).abs();
    if (v > peak) {
      peak = v;
    }
  }
  if (peak == 0) {
    return pcm;
  }
  final gain = math.min(maxGain, targetPeak / peak);
  if (gain <= 1.05) {
    return pcm;
  }
  final out = ByteData(samples * 2);
  for (var i = 0; i < samples; i++) {
    final v = (src.getInt16(i * 2, Endian.little) * gain).round().clamp(-32768, 32767);
    out.setInt16(i * 2, v, Endian.little);
  }
  return out.buffer.asUint8List();
}
