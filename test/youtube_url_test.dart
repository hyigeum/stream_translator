// 유튜브 주소에서 영상 ID를 잘 뽑는지 확인하는 테스트 (인터넷 필요 없음).
// 실행: flutter test

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_translator/core/youtube_url.dart';

void main() {
  const id = 'dQw4w9WgXcQ'; // 11자리 예시 ID

  test('여러 형태의 주소에서 같은 ID를 뽑는다', () {
    expect(extractVideoId('https://www.youtube.com/watch?v=$id'), id);
    expect(extractVideoId('https://youtu.be/$id?si=abc'), id);
    expect(extractVideoId('https://www.youtube.com/shorts/$id'), id);
    expect(extractVideoId('https://m.youtube.com/watch?feature=share&v=$id'), id);
    expect(extractVideoId('  $id  '), id);
  });

  test('이상한 입력은 null', () {
    expect(extractVideoId(''), isNull);
    expect(extractVideoId('abc'), isNull);
    expect(extractVideoId('https://example.com/video'), isNull);
  });

  test('표준 주소로 바꾼다', () {
    expect(canonicalYoutubeUrl(id), 'https://www.youtube.com/watch?v=$id');
  });

  test('주소에 붙은 시작 시각(t=)을 읽는다', () {
    expect(extractStartTime('https://youtu.be/$id?t=754'), const Duration(seconds: 754));
    expect(extractStartTime('https://www.youtube.com/watch?v=$id&t=90s'), const Duration(seconds: 90));
    expect(extractStartTime('https://www.youtube.com/watch?v=$id&t=12m34s'), const Duration(minutes: 12, seconds: 34));
    expect(extractStartTime('https://www.youtube.com/watch?v=$id&t=1h2m3s'), const Duration(hours: 1, minutes: 2, seconds: 3));
    expect(extractStartTime('https://www.youtube.com/watch?v=$id#t=1:05'), const Duration(minutes: 1, seconds: 5));
    expect(extractStartTime('https://www.youtube.com/embed/$id?start=30'), const Duration(seconds: 30));
    expect(extractStartTime('https://www.youtube.com/watch?v=$id'), isNull);
    expect(extractStartTime('https://www.youtube.com/watch?v=$id&t=abc'), isNull);
  });
}
