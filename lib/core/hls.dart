// hls.dart — 생방송(HLS) 재생목록(.m3u8) 글자를 읽어서 "조각 주소 목록"으로 바꿉니다.
// 외부 패키지를 쓰지 않는 순수 Dart 코드라 테스트하기 쉬워요.
//
// HLS 는 방송을 몇 초짜리 조각 파일로 잘라 두고, 재생목록에 그 주소를 계속 추가하는 방식입니다.
//  - 마스터 재생목록: 화질별 재생목록 주소가 들어 있음
//  - 미디어 재생목록: 실제 조각(.ts 등) 주소가 들어 있음

class HlsVariant {
  const HlsVariant({
    required this.uri,
    required this.bandwidth,
    this.codecs = '',
    this.audioOnly = false,
  });

  final Uri uri;
  final int bandwidth;
  final String codecs;

  /// 소리만 들어 있는 재생목록인지
  final bool audioOnly;
}

class HlsSegment {
  const HlsSegment({required this.uri, required this.seconds, required this.sequence});

  final Uri uri;
  final double seconds;

  /// 방송 시작부터 매겨지는 조각 번호 (새 조각인지 구분하는 데 씀)
  final int sequence;
}

class HlsMediaPlaylist {
  const HlsMediaPlaylist({
    required this.segments,
    required this.targetSeconds,
    required this.ended,
    this.initUri,
    this.encrypted = false,
    this.usesByteRange = false,
  });

  final List<HlsSegment> segments;
  final double targetSeconds;

  /// 방송이 끝났는지 (#EXT-X-ENDLIST)
  final bool ended;

  /// fMP4 방식일 때 맨 앞에 붙여야 하는 "초기화 조각" 주소
  final Uri? initUri;
  final bool encrypted;
  final bool usesByteRange;
}

bool isHlsPlaylist(String text) => text.trimLeft().startsWith('#EXTM3U');

bool isMasterPlaylist(String text) =>
    text.contains('#EXT-X-STREAM-INF') || text.contains('#EXT-X-MEDIA:');

/// `KEY=value,KEY="va,lue"` 꼴의 속성들을 Map 으로 바꿉니다.
Map<String, String> parseHlsAttributes(String line) {
  final out = <String, String>{};
  final colon = line.indexOf(':');
  final body = colon >= 0 ? line.substring(colon + 1) : line;
  for (final m in RegExp(r'([A-Z0-9-]+)=("[^"]*"|[^,]*)').allMatches(body)) {
    var value = m.group(2) ?? '';
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      value = value.substring(1, value.length - 1);
    }
    out[m.group(1)!] = value;
  }
  return out;
}

List<String> _lines(String text) =>
    text.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();

/// 마스터 재생목록 → 고를 수 있는 재생목록들
List<HlsVariant> parseMasterPlaylist(String text, Uri base) {
  final lines = _lines(text);
  final out = <HlsVariant>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.startsWith('#EXT-X-MEDIA:')) {
      final a = parseHlsAttributes(line);
      final uri = a['URI'];
      if (a['TYPE'] == 'AUDIO' && uri != null && uri.isNotEmpty) {
        out.add(HlsVariant(uri: base.resolve(uri), bandwidth: 0, codecs: 'mp4a', audioOnly: true));
      }
    } else if (line.startsWith('#EXT-X-STREAM-INF:')) {
      final a = parseHlsAttributes(line);
      // 다음에 오는 "# 으로 시작하지 않는 줄"이 주소입니다.
      var j = i + 1;
      while (j < lines.length && lines[j].startsWith('#')) {
        j++;
      }
      if (j >= lines.length) {
        break;
      }
      final codecs = a['CODECS'] ?? '';
      final hasVideo = codecs.contains('avc') ||
          codecs.contains('hvc') ||
          codecs.contains('hev') ||
          codecs.contains('vp0') ||
          codecs.contains('av01') ||
          a.containsKey('RESOLUTION');
      out.add(
        HlsVariant(
          uri: base.resolve(lines[j]),
          bandwidth: int.tryParse(a['BANDWIDTH'] ?? '') ?? 0,
          codecs: codecs,
          audioOnly: codecs.isNotEmpty && !hasVideo,
        ),
      );
      i = j;
    }
  }
  return out;
}

/// 번역에는 소리만 필요하니: 소리 전용이 있으면 그것, 없으면 가장 가벼운(저화질) 것을 고릅니다.
HlsVariant? pickLightestVariant(List<HlsVariant> variants) {
  if (variants.isEmpty) {
    return null;
  }
  final audio = variants.where((v) => v.audioOnly).toList();
  final pool = audio.isNotEmpty ? audio : variants;
  var best = pool.first;
  for (final v in pool) {
    if (v.bandwidth > 0 && (best.bandwidth == 0 || v.bandwidth < best.bandwidth)) {
      best = v;
    }
  }
  return best;
}

/// 미디어 재생목록 → 조각 목록
HlsMediaPlaylist parseMediaPlaylist(String text, Uri base) {
  final segments = <HlsSegment>[];
  var sequence = 0;
  var target = 5.0;
  var ended = false;
  var encrypted = false;
  var byteRange = false;
  Uri? initUri;
  double? pending;

  for (final line in _lines(text)) {
    if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
      sequence = int.tryParse(line.substring(22).trim()) ?? 0;
    } else if (line.startsWith('#EXT-X-TARGETDURATION:')) {
      target = double.tryParse(line.substring(22).trim()) ?? 5.0;
    } else if (line.startsWith('#EXTINF:')) {
      final v = line.substring(8).split(',').first.trim();
      pending = double.tryParse(v) ?? target;
    } else if (line.startsWith('#EXT-X-ENDLIST')) {
      ended = true;
    } else if (line.startsWith('#EXT-X-KEY:')) {
      final method = parseHlsAttributes(line)['METHOD'] ?? 'NONE';
      if (method != 'NONE') {
        encrypted = true;
      }
    } else if (line.startsWith('#EXT-X-BYTERANGE')) {
      byteRange = true;
    } else if (line.startsWith('#EXT-X-MAP:')) {
      final uri = parseHlsAttributes(line)['URI'];
      if (uri != null && uri.isNotEmpty) {
        initUri = base.resolve(uri);
      }
    } else if (!line.startsWith('#')) {
      segments.add(
        HlsSegment(uri: base.resolve(line), seconds: pending ?? target, sequence: sequence),
      );
      sequence++;
      pending = null;
    }
  }
  return HlsMediaPlaylist(
    segments: segments,
    targetSeconds: target,
    ended: ended,
    initUri: initUri,
    encrypted: encrypted,
    usesByteRange: byteRange,
  );
}
