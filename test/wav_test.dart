// 마이크 소리를 WAV 로 포장하는 도구와 "소리 크기" 계산 시험 — 인터넷이 필요 없어요.
// 실행: flutter test

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_translator/core/wav.dart';

void main() {
  test('WAV 머리말: RIFF/WAVE/fmt/data 이름과 크기 칸이 맞다', () {
    final pcm = Uint8List.fromList(List<int>.generate(100, (i) => i));
    final wav = pcm16ToWav(pcm, sampleRate: 16000);

    expect(wav.length, 144); // 머리말 44 + 소리 100
    String ascii(int from, int to) => String.fromCharCodes(wav.sublist(from, to));
    expect(ascii(0, 4), 'RIFF');
    expect(ascii(8, 12), 'WAVE');
    expect(ascii(12, 16), 'fmt ');
    expect(ascii(36, 40), 'data');

    final bd = ByteData.sublistView(wav);
    expect(bd.getUint32(4, Endian.little), 136); //    36 + 소리 길이
    expect(bd.getUint16(20, Endian.little), 1); //     PCM
    expect(bd.getUint16(22, Endian.little), 1); //     모노
    expect(bd.getUint32(24, Endian.little), 16000); // 샘플레이트
    expect(bd.getUint32(28, Endian.little), 32000); // 초당 바이트
    expect(bd.getUint16(32, Endian.little), 2); //     블록 크기
    expect(bd.getUint16(34, Endian.little), 16); //    비트 수
    expect(bd.getUint32(40, Endian.little), 100); //   소리 길이
    expect(wav.sublist(44), pcm); //                   소리 내용은 그대로
  });

  test('소리 크기(RMS): 무음은 0, 일정한 소리는 그 크기', () {
    expect(pcm16Rms(Uint8List(0)), 0);
    expect(pcm16Rms(Uint8List(200)), 0);

    final loud = ByteData(200);
    for (var i = 0; i < 100; i++) {
      loud.setInt16(i * 2, i.isEven ? 1000 : -1000, Endian.little);
    }
    expect(pcm16Rms(loud.buffer.asUint8List()), closeTo(1000, 0.001));
  });
}
