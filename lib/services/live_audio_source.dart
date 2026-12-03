// live_audio_source.dart — 생방송(HLS)에서 "소리 구간"을 계속 받아 오는 담당.
//
// 하는 일:
//  1) 재생목록(.m3u8)을 몇 초마다 다시 읽어 새로 생긴 조각을 찾고
//  2) 조각을 내려받아 소리만 꺼내 쌓아 두었다가
//  3) next() 를 부르면 쌓인 소리를 한 덩어리로 이어 붙여 돌려줍니다.
//
// 번역이 오래 걸려도 그동안의 방송을 놓치지 않도록, 받아 오는 일은 뒤에서 계속 돌아갑니다.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/app_exception.dart';
import '../core/hls.dart';
import '../core/ts_audio.dart';
import 'live_sound_source.dart';

// 예전 코드·시험이 AudioChunk 를 이 파일에서 가져와도 되도록 다시 내보냅니다.
export 'live_sound_source.dart';

class _Piece {
  _Piece(this.bytes, this.mimeType, this.seconds);

  final Uint8List bytes;
  final String mimeType;
  final double seconds;
}

class LiveAudioSource implements LiveSoundSource {
  LiveAudioSource({
    required this.playlistUri,
    http.Client? client,
    Future<void> Function(Duration)? sleep,
    this.maxBufferSeconds = 240,
    this.primeSeconds = 10,
    this.renew,
    this.maxRenewals = 4,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _sleep = sleep ?? ((d) => Future<void>.delayed(d));

  /// 마스터 또는 미디어 재생목록 주소
  final Uri playlistUri;

  /// 번역이 너무 밀리면 이보다 오래된 소리는 버립니다.
  final double maxBufferSeconds;

  /// 시작할 때 "방송 현재 시점에서 이만큼(초) 앞"의 조각부터 받습니다.
  /// 첫 번역 구간 길이와 같게 두면, 시작하자마자 첫 구간을 번역할 수 있어요.
  final double primeSeconds;

  /// 방송 주소가 막히거나 만료됐을 때 새 주소를 받아 오는 함수 (없으면 그대로 실패)
  final Future<Uri> Function()? renew;

  /// 주소를 연달아 새로 받는 최대 횟수 (조각을 한동안 잘 받으면 다시 0부터 셉니다)
  final int maxRenewals;

  final http.Client _client;
  final bool _ownsClient;
  final Future<void> Function(Duration) _sleep;

  final List<_Piece> _buffer = [];
  bool _started = false;
  bool _stopped = false;
  bool _ended = false;
  AppException? _error;
  Uint8List? _initSegment;
  bool _initHasVideo = false;
  Uri? _initUri;
  int _lastSequence = -1;
  int _goodSinceRenew = 0;

  /// 번역이 밀려서 버린 소리의 길이(초) — 화면에 알려 주는 용도
  double droppedSeconds = 0;

  /// 아직 번역하지 않고 쌓여 있는 소리 길이(초)
  double get bufferedSeconds {
    var total = 0.0;
    for (final p in _buffer) {
      total += p.seconds;
    }
    return total;
  }

  bool get isEnded => _ended;

  /// 재생목록 방식은 마이크 소리 크기가 없어요.
  @override
  double? get inputLevel => null;

  /// 받아 오기를 시작합니다. (여러 번 불러도 한 번만 시작)
  void start() {
    if (_started) {
      return;
    }
    _started = true;
    unawaited(_pump());
  }

  void stop() {
    _stopped = true;
    if (_ownsClient) {
      _client.close();
    }
  }

  /// 소리가 [minSeconds] 이상 쌓이면 최대 [maxSeconds] 만큼 꺼내 돌려줍니다.
  /// 방송이 끝났거나 stop() 되면 null. 받아 오기에 실패하면 AppException.
  Future<AudioChunk?> next({required double minSeconds, required double maxSeconds}) async {
    start();
    while (true) {
      if (_stopped) {
        return null;
      }
      final have = bufferedSeconds;
      if (have >= minSeconds || (_ended && have > 0)) {
        return _take(maxSeconds);
      }
      if (_error != null) {
        throw _error!;
      }
      if (_ended) {
        return null;
      }
      await _sleep(const Duration(milliseconds: 150));
    }
  }

  /// [9차] 마지막으로 꺼낸 덩어리와 그 조각들 — 번역에 실패하면 requeue() 로 맨 앞에 되돌립니다.
  AudioChunk? _lastChunk;
  List<_Piece> _lastPieces = const [];

  @override
  bool requeue(AudioChunk chunk) {
    if (_stopped || !identical(chunk, _lastChunk) || _lastPieces.isEmpty) {
      return false;
    }
    if (bufferedSeconds + chunk.seconds > maxBufferSeconds) {
      return false; // 이미 많이 밀렸으면 되돌리지 않고 현재 방송을 따라갑니다
    }
    _buffer.insertAll(0, _lastPieces);
    _lastChunk = null;
    _lastPieces = const [];
    return true;
  }

  AudioChunk _take(double maxSeconds) {
    final taken = <_Piece>[];
    final builder = BytesBuilder(copy: false);
    final mime = _buffer.first.mimeType;
    var seconds = 0.0;
    // fMP4 는 맨 앞에 "초기화 조각"이 있어야 재생할 수 있어요.
    if (_initSegment != null && mime != 'audio/aac' && mime != 'audio/mp3') {
      builder.add(_initSegment!);
    }
    while (_buffer.isNotEmpty) {
      final p = _buffer.first;
      if (p.mimeType != mime || (seconds > 0 && seconds + p.seconds > maxSeconds)) {
        break;
      }
      builder.add(p.bytes);
      seconds += p.seconds;
      taken.add(p);
      _buffer.removeAt(0);
    }
    final chunk = AudioChunk(bytes: builder.takeBytes(), mimeType: mime, seconds: seconds);
    _lastChunk = chunk;
    _lastPieces = taken;
    return chunk;
  }

  // ---------------------------------------------------------------------------
  // 뒤에서 계속 도는 "받아 오기" 루프
  // ---------------------------------------------------------------------------

  Future<void> _pump() async {
    try {
      var master = playlistUri;
      var renewals = 0;
      while (!_stopped) {
        try {
          await _follow(master);
          break; // 방송이 끝남
        } on AppException {
          final renewer = renew;
          if (_stopped || renewer == null) {
            rethrow;
          }
          if (_goodSinceRenew >= 12) {
            renewals = 0; // 한동안 잘 받았으면 "연달아 실패"가 아니에요
          }
          if (renewals >= maxRenewals) {
            rethrow;
          }
          renewals++;
          _goodSinceRenew = 0;
          // 주소가 막혔거나 만료됨 → 새 주소를 받아 이어서 받습니다.
          master = await renewer();
          _initUri = null;
          _initSegment = null;
          _initHasVideo = false;
        }
      }
    } on AppException catch (e) {
      _error = e;
    } catch (e) {
      if (!_stopped) {
        _error = AppException('방송을 받아 오는 중 문제가 생겼어요. ($e)');
      }
    } finally {
      _ended = true;
    }
  }

  /// 재생목록 하나를 방송이 끝날 때까지 따라갑니다. 계속 실패하면 AppException.
  Future<void> _follow(Uri master) async {
    final mediaUri = await _resolveMediaPlaylist(master);
    // 새 주소를 받을 수 있으면 오래 버티지 않고 빨리 갈아탑니다.
    final failLimit = renew == null ? 5 : 3;
    var failures = 0;

    while (!_stopped) {
      HlsMediaPlaylist list;
      try {
        list = parseMediaPlaylist(await _getText(mediaUri), mediaUri);
        failures = 0;
      } on AppException {
        failures++;
        if (failures >= failLimit) {
          rethrow;
        }
        await _sleep(const Duration(seconds: 2));
        continue;
      }
      if (list.encrypted) {
        throw const AppException('이 방송은 암호화되어 있어서 소리를 받아 올 수 없어요.');
      }
      if (list.usesByteRange) {
        throw const AppException('이 방송의 조각 형식(byte-range)은 아직 지원하지 않아요.');
      }
      if (list.initUri != null && list.initUri != _initUri) {
        _initUri = list.initUri;
        final init = await _getBytes(list.initUri!);
        _initSegment = init;
        _initHasVideo = _containsAscii(init, 'vide');
      }

      final fresh = _pickFresh(list.segments);
      for (final seg in fresh) {
        if (_stopped) {
          return;
        }
        _lastSequence = seg.sequence;
        try {
          final data = await _getBytes(seg.uri);
          _buffer.add(_toPiece(data, seg.seconds));
          failures = 0;
          _goodSinceRenew++;
        } on AppException {
          failures++;
          if (failures >= failLimit) {
            rethrow;
          }
        }
        _trimBuffer();
      }

      if (list.ended) {
        return;
      }
      // 새 조각이 있었으면 조각 길이의 절반쯤 뒤에, 없었으면 더 빨리 다시 확인합니다.
      // (새 조각을 늦게 발견하는 만큼 자막도 늦어지기 때문)
      final wait = fresh.isEmpty
          ? _clamp(list.targetSeconds / 4, 0.7, 1.5)
          : _clamp(list.targetSeconds / 2, 1.0, 3.0);
      await _sleep(Duration(milliseconds: (wait * 1000).round()));
    }
  }

  /// 재생목록의 조각들 중 "이번에 새로 받을 것"을 고릅니다.
  List<HlsSegment> _pickFresh(List<HlsSegment> segments) {
    if (segments.isEmpty) {
      return const [];
    }
    final fresh = segments.where((s) => s.sequence > _lastSequence).toList();
    // 이어서 받는 평소 상황: 바로 다음 번호부터 있으면 그대로 받습니다.
    final continues = _lastSequence >= 0 &&
        fresh.isNotEmpty &&
        fresh.first.sequence <= _lastSequence + 1;
    if (continues) {
      return fresh;
    }
    if (_lastSequence >= 0 && fresh.isEmpty && segments.last.sequence >= _lastSequence - 30) {
      return const []; // 아직 새 조각이 없음
    }
    // 처음이거나, 중간이 비었거나(너무 밀림), 번호가 새로 매겨진 경우(주소를 새로 받음):
    // 방송 현재 시점에 가깝게, 맨 끝에서 primeSeconds 만큼만 받습니다. (이미 받은 조각은 다시 받지 않아요)
    final pool = fresh.isNotEmpty ? fresh : segments;
    var start = pool.length;
    var seconds = 0.0;
    while (start > 0 && (start == pool.length || seconds < primeSeconds)) {
      start--;
      seconds += pool[start].seconds;
    }
    return pool.sublist(start);
  }

  static double _clamp(double v, double low, double high) => v < low ? low : (v > high ? high : v);

  /// 마스터 재생목록이면 가장 가벼운 재생목록을 골라 그 주소를 돌려줍니다.
  Future<Uri> _resolveMediaPlaylist(Uri playlistUri) async {
    final text = await _getText(playlistUri);
    if (!isHlsPlaylist(text)) {
      throw const AppException('생방송 재생목록(.m3u8)이 아니에요. 주소를 확인해 주세요.');
    }
    if (!isMasterPlaylist(text)) {
      return playlistUri;
    }
    final best = pickLightestVariant(parseMasterPlaylist(text, playlistUri));
    if (best == null) {
      throw const AppException('재생목록에서 방송 주소를 찾지 못했어요.');
    }
    return best.uri;
  }

  _Piece _toPiece(Uint8List data, double seconds) {
    final ts = extractAudioFromTs(data);
    if (ts != null) {
      return _Piece(ts.bytes, ts.mimeType, seconds);
    }
    final packed = extractPackedAac(data);
    if (packed != null) {
      return _Piece(packed.bytes, packed.mimeType, seconds);
    }
    if (_initSegment != null) {
      // fMP4 조각 (초기화 조각과 함께 보냄). 영상이 섞여 있으면 video/mp4, 소리만 있으면 audio/m4a.
      return _Piece(data, _initHasVideo ? 'video/mp4' : 'audio/m4a', seconds);
    }
    throw const AppException('이 방송의 소리 형식을 읽지 못했어요. (지원: MPEG-TS/AAC)');
  }

  /// 바이트들 안에 영문 글자열이 들어 있는지 (mp4 초기화 조각에 영상 트랙 표시 'vide' 가 있는지 볼 때 씀)
  static bool _containsAscii(Uint8List data, String word) {
    final w = word.codeUnits;
    for (var i = 0; i + w.length <= data.length; i++) {
      var same = true;
      for (var k = 0; k < w.length; k++) {
        if (data[i + k] != w[k]) {
          same = false;
          break;
        }
      }
      if (same) {
        return true;
      }
    }
    return false;
  }

  void _trimBuffer() {
    while (_buffer.length > 1 && bufferedSeconds > maxBufferSeconds) {
      droppedSeconds += _buffer.first.seconds;
      _buffer.removeAt(0);
    }
  }

  Future<http.Response> _get(Uri uri) async {
    try {
      return await _client.get(uri).timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw const AppException('방송 서버 응답이 너무 느려요.');
    } catch (e) {
      throw AppException('인터넷 연결을 확인해 주세요. ($e)');
    }
  }

  Future<String> _getText(Uri uri) async {
    final r = await _get(uri);
    if (r.statusCode != 200) {
      throw AppException('방송 재생목록을 받지 못했어요 (${r.statusCode}). 방송이 끝났거나 주소가 만료됐을 수 있어요.');
    }
    return utf8.decode(r.bodyBytes, allowMalformed: true);
  }

  Future<Uint8List> _getBytes(Uri uri) async {
    final r = await _get(uri);
    if (r.statusCode != 200) {
      throw AppException('방송 조각을 받지 못했어요 (${r.statusCode}).');
    }
    return r.bodyBytes;
  }
}
