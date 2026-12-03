// 방송 조각(MPEG-TS)에서 소리만 꺼내는 코드 테스트. 실행: flutter test
// 아주 작은 TS 파일을 직접 만들어서(PAT → PMT → 영상 패킷 → 소리 패킷) 시험합니다.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_translator/core/ts_audio.dart';

/// 188바이트 TS 패킷 하나를 만든다. (내용이 짧으면 "적응 필드"로 빈자리를 채움)
Uint8List packet(int pid, List<int> payload, {bool start = false}) {
  final p = Uint8List(188);
  p[0] = 0x47;
  p[1] = (start ? 0x40 : 0x00) | ((pid >> 8) & 0x1F);
  p[2] = pid & 0xFF;
  final room = 184 - payload.length;
  if (room == 0) {
    p[3] = 0x10; // 내용만
    p.setAll(4, payload);
  } else {
    p[3] = 0x30; // 적응 필드 + 내용
    p[4] = room - 1; // 적응 필드 길이
    if (room > 1) {
      p[5] = 0x00;
      for (var i = 6; i < 4 + room; i++) {
        p[i] = 0xFF;
      }
    }
    p.setAll(4 + room, payload);
  }
  return p;
}

List<int> pat(int pmtPid) => [
      0x00, // pointer
      0x00, 0xB0, 0x0D, 0x00, 0x01, 0xC1, 0x00, 0x00,
      0x00, 0x01, 0xE0 | (pmtPid >> 8), pmtPid & 0xFF,
      0, 0, 0, 0, // CRC (검사하지 않음)
    ];

List<int> pmt(int videoPid, int audioPid, {int audioType = 0x0F}) => [
      0x00, // pointer
      0x02, 0xB0, 0x17, 0x00, 0x01, 0xC1, 0x00, 0x00,
      0xE0 | (videoPid >> 8), videoPid & 0xFF, 0xF0, 0x00,
      0x1B, 0xE0 | (videoPid >> 8), videoPid & 0xFF, 0xF0, 0x00,
      audioType, 0xE0 | (audioPid >> 8), audioPid & 0xFF, 0xF0, 0x00,
      0, 0, 0, 0,
    ];

/// PES 머리말(시간표시 5바이트 포함) + 내용
List<int> pes(List<int> data) => [
      0x00, 0x00, 0x01, 0xC0, 0x00, 0x00, 0x80, 0x80, 0x05,
      0x21, 0x00, 0x01, 0x00, 0x01,
      ...data,
    ];

void main() {
  test('소리 PID 의 내용만 순서대로 꺼낸다 (PES 머리말·영상은 제외)', () {
    final frame1 = [0xFF, 0xF1, 0x50, 0x80, 1, 2, 3, 4];
    final frame2 = List<int>.generate(184, (i) => i & 0xFF); // 패킷을 꽉 채우는 이어지는 내용
    final frame3 = [0xFF, 0xF1, 9, 9, 9];

    final ts = BytesBuilder()
      ..add(packet(0x0000, pat(0x1000), start: true))
      ..add(packet(0x1000, pmt(0x0100, 0x0101), start: true))
      ..add(packet(0x0100, [0, 0, 1, 0xE0, 7, 7, 7], start: true)) // 영상: 무시돼야 함
      ..add(packet(0x0101, pes(frame1), start: true))
      ..add(packet(0x0101, frame2))
      ..add(packet(0x0101, pes(frame3), start: true));

    final audio = extractAudioFromTs(ts.takeBytes())!;
    expect(audio.mimeType, 'audio/aac');
    expect(audio.bytes, [...frame1, ...frame2, ...frame3]);
  });

  test('MP3 소리도 알아본다', () {
    final ts = BytesBuilder()
      ..add(packet(0x0000, pat(0x1000), start: true))
      ..add(packet(0x1000, pmt(0x0100, 0x0101, audioType: 0x03), start: true))
      ..add(packet(0x0101, pes([0xFF, 0xFB, 1, 2]), start: true));
    final audio = extractAudioFromTs(ts.takeBytes())!;
    expect(audio.mimeType, 'audio/mp3');
    expect(audio.bytes, [0xFF, 0xFB, 1, 2]);
  });

  test('TS 가 아니거나 소리가 없으면 null', () {
    expect(extractAudioFromTs(Uint8List.fromList(List<int>.filled(600, 1))), isNull);
    final onlyTables = BytesBuilder()
      ..add(packet(0x0000, pat(0x1000), start: true))
      ..add(packet(0x1000, pmt(0x0100, 0x0101), start: true));
    expect(extractAudioFromTs(onlyTables.takeBytes()), isNull);
  });

  test('ID3 꼬리표가 붙은 소리 전용 조각에서 AAC 만 꺼낸다', () {
    final data = Uint8List.fromList([
      0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 3, // "ID3" + 크기 3
      1, 2, 3,
      0xFF, 0xF1, 0x50, 0x80, 5, 6,
    ]);
    final audio = extractPackedAac(data)!;
    expect(audio.mimeType, 'audio/aac');
    expect(audio.bytes, [0xFF, 0xF1, 0x50, 0x80, 5, 6]);
    expect(extractPackedAac(Uint8List.fromList([1, 2, 3, 4])), isNull);
  });
}
