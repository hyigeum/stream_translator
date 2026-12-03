// wav.dart — 마이크에서 받은 PCM(날 소리 데이터)을 Gemini가 읽을 수 있는 WAV 형태로 감싸고,
//            소리가 "있는지/없는지" 가늠하는 도구. (외부 패키지 없이 순수 Dart)

import 'dart:math' as math;
import 'dart:typed_data';

/// 16비트 PCM 데이터 앞에 44바이트 WAV 머리말을 붙입니다.
Uint8List pcm16ToWav(Uint8List pcm, {int sampleRate = 16000, int channels = 1}) {
  final dataLen = pcm.lengthInBytes;
  final header = ByteData(44);

  void writeAscii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      header.setUint8(offset + i, text.codeUnitAt(i));
    }
  }

  writeAscii(0, 'RIFF');
  header.setUint32(4, 36 + dataLen, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  header.setUint32(16, 16, Endian.little); //            fmt 블록 크기
  header.setUint16(20, 1, Endian.little); //             1 = PCM
  header.setUint16(22, channels, Endian.little);
  header.setUint32(24, sampleRate, Endian.little);
  header.setUint32(28, sampleRate * channels * 2, Endian.little); // 초당 바이트
  header.setUint16(32, channels * 2, Endian.little); //  블록 크기
  header.setUint16(34, 16, Endian.little); //            샘플당 비트 수
  writeAscii(36, 'data');
  header.setUint32(40, dataLen, Endian.little);

  final out = Uint8List(44 + dataLen);
  out.setRange(0, 44, header.buffer.asUint8List());
  out.setRange(44, 44 + dataLen, pcm);
  return out;
}

/// 16비트 PCM의 "소리 크기"(RMS, 0~약 32767). 클수록 소리가 큽니다.
double pcm16Rms(Uint8List pcm) {
  final samples = pcm.lengthInBytes ~/ 2;
  if (samples == 0) {
    return 0;
  }
  final data = ByteData.sublistView(pcm);
  var sum = 0.0;
  for (var i = 0; i < samples; i++) {
    final v = data.getInt16(i * 2, Endian.little);
    sum += v * v;
  }
  return math.sqrt(sum / samples);
}
