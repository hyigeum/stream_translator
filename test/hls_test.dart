// 생방송 재생목록(.m3u8) 읽기 테스트. 실행: flutter test

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_translator/core/hls.dart';

void main() {
  final base = Uri.parse('https://example.com/live/master.m3u8');

  test('마스터 재생목록에서 화질별 주소를 읽고 가장 가벼운 것을 고른다', () {
    const text = '#EXTM3U\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1200000,CODECS="avc1.4d401f,mp4a.40.2",RESOLUTION=1280x720\n'
        'hd/index.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=200000,CODECS="avc1.42c00b,mp4a.40.5",RESOLUTION=256x144\n'
        'https://cdn.example.com/low/index.m3u8?a=1&b=2\n';
    expect(isHlsPlaylist(text), isTrue);
    expect(isMasterPlaylist(text), isTrue);

    final variants = parseMasterPlaylist(text, base);
    expect(variants.length, 2);
    expect(variants[0].uri.toString(), 'https://example.com/live/hd/index.m3u8');
    expect(variants[0].audioOnly, isFalse);

    final best = pickLightestVariant(variants)!;
    expect(best.bandwidth, 200000);
    expect(best.uri.toString(), 'https://cdn.example.com/low/index.m3u8?a=1&b=2');
  });

  test('소리 전용 재생목록이 있으면 그것을 고른다', () {
    const text = '#EXTM3U\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="main",URI="audio/index.m3u8"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=200000,CODECS="avc1.42c00b",AUDIO="aud"\n'
        'low/index.m3u8\n';
    final best = pickLightestVariant(parseMasterPlaylist(text, base))!;
    expect(best.audioOnly, isTrue);
    expect(best.uri.toString(), 'https://example.com/live/audio/index.m3u8');
  });

  test('미디어 재생목록에서 조각 번호·길이·주소를 읽는다', () {
    const text = '#EXTM3U\n'
        '#EXT-X-VERSION:3\n'
        '#EXT-X-TARGETDURATION:5\n'
        '#EXT-X-MEDIA-SEQUENCE:120\n'
        '#EXTINF:5.005,\n'
        'seg120.ts\n'
        '#EXT-X-DISCONTINUITY\n'
        '#EXTINF:4.5,title\n'
        'seg121.ts\n';
    expect(isMasterPlaylist(text), isFalse);

    final list = parseMediaPlaylist(text, Uri.parse('https://example.com/live/low/index.m3u8'));
    expect(list.targetSeconds, 5.0);
    expect(list.ended, isFalse);
    expect(list.encrypted, isFalse);
    expect(list.segments.length, 2);
    expect(list.segments[0].sequence, 120);
    expect(list.segments[0].seconds, closeTo(5.005, 0.0001));
    expect(list.segments[1].sequence, 121);
    expect(list.segments[1].uri.toString(), 'https://example.com/live/low/seg121.ts');
  });

  test('방송 종료·암호화·초기화 조각 표시를 알아본다', () {
    const text = '#EXTM3U\n'
        '#EXT-X-TARGETDURATION:4\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
        '#EXT-X-MAP:URI="init.mp4"\n'
        '#EXTINF:4.0,\n'
        'a0.m4s\n'
        '#EXT-X-ENDLIST\n';
    final list = parseMediaPlaylist(text, base);
    expect(list.ended, isTrue);
    expect(list.encrypted, isTrue);
    expect(list.initUri.toString(), 'https://example.com/live/init.mp4');
  });
}
