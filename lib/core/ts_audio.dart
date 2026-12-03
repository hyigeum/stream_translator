// ts_audio.dart — 방송 조각(MPEG-TS, .ts 파일)에서 "소리"만 꺼냅니다.
//
// 왜 필요한가요?
//  - 유튜브 생방송 조각은 영상+소리가 섞인 .ts 파일인데, Gemini 는 .ts 를 직접 받지 않아요.
//  - 번역에는 소리만 있으면 되니, 소리(AAC)만 꺼내 작은 .aac 파일처럼 만들어 보냅니다.
//    (영상을 빼면 용량과 토큰이 크게 줄어 빠르고 무료 한도도 덜 써요.)
//
// TS 파일 구조(아주 짧게): 188바이트짜리 "패킷"이 줄줄이 이어져 있고, 패킷마다 번호(PID)가 있어요.
//  PID 0(PAT) → "프로그램 표(PMT)는 몇 번 PID" → PMT → "소리는 몇 번 PID" → 그 PID 의 내용만 모으면 끝.

import 'dart:typed_data';

class ExtractedAudio {
  const ExtractedAudio(this.bytes, this.mimeType);

  final Uint8List bytes;
  final String mimeType;
}

const int _packet = 188;
const int _sync = 0x47;

/// 이 바이트들이 MPEG-TS 인지 (188바이트 간격으로 0x47 이 반복되는지) 확인하고 시작 위치를 돌려줍니다. 아니면 -1.
int findTsStart(Uint8List data) {
  final limit = data.length < 1024 ? data.length : 1024;
  for (var i = 0; i < limit; i++) {
    if (data[i] != _sync) {
      continue;
    }
    var ok = true;
    for (var k = 1; k <= 3; k++) {
      final pos = i + k * _packet;
      if (pos >= data.length) {
        break;
      }
      if (data[pos] != _sync) {
        ok = false;
        break;
      }
    }
    if (ok && i + _packet <= data.length) {
      return i;
    }
  }
  return -1;
}

/// 패킷의 "내용(payload)"이 시작하는 위치. 내용이 없으면 -1.
int _payloadStart(Uint8List d, int p) {
  final afc = (d[p + 3] >> 4) & 0x3;
  if ((afc & 0x1) == 0) {
    return -1; // 내용 없음
  }
  var start = p + 4;
  if ((afc & 0x2) != 0) {
    start += 1 + d[p + 4]; // 적응 필드 건너뛰기
  }
  return start < p + _packet ? start : -1;
}

/// TS 조각에서 소리만 꺼냅니다. 소리를 못 찾으면 null.
///  - AAC(가장 흔함) → audio/aac
///  - MP3 → audio/mp3
ExtractedAudio? extractAudioFromTs(Uint8List data) {
  final first = findTsStart(data);
  if (first < 0) {
    return null;
  }

  // 1단계: PAT → PMT → 소리 PID 찾기
  var pmtPid = -1;
  var audioPid = -1;
  var mime = 'audio/aac';
  for (var p = first; p + _packet <= data.length; p += _packet) {
    if (data[p] != _sync) {
      continue;
    }
    final pid = ((data[p + 1] & 0x1F) << 8) | data[p + 2];
    final unitStart = (data[p + 1] & 0x40) != 0;
    if (!unitStart || (pid != 0 && pid != pmtPid)) {
      continue;
    }
    final ps = _payloadStart(data, p);
    if (ps < 0) {
      continue;
    }
    final end = p + _packet;
    final s = ps + 1 + data[ps]; // pointer_field 건너뛰기 → 표(section) 시작
    if (s + 12 > end) {
      continue;
    }
    final sectionLength = ((data[s + 1] & 0x0F) << 8) | data[s + 2];
    var sectionEnd = s + 3 + sectionLength - 4; // 끝의 CRC 4바이트 제외
    if (sectionEnd > end) {
      sectionEnd = end;
    }

    if (pid == 0 && data[s] == 0x00) {
      for (var i = s + 8; i + 4 <= sectionEnd; i += 4) {
        final program = (data[i] << 8) | data[i + 1];
        if (program != 0) {
          pmtPid = ((data[i + 2] & 0x1F) << 8) | data[i + 3];
          break;
        }
      }
    } else if (pid == pmtPid && data[s] == 0x02) {
      final infoLength = ((data[s + 10] & 0x0F) << 8) | data[s + 11];
      var mp3Pid = -1;
      for (var i = s + 12 + infoLength; i + 5 <= sectionEnd;) {
        final type = data[i];
        final esPid = ((data[i + 1] & 0x1F) << 8) | data[i + 2];
        final esInfo = ((data[i + 3] & 0x0F) << 8) | data[i + 4];
        if (type == 0x0F && audioPid < 0) {
          audioPid = esPid; // AAC (ADTS)
        } else if ((type == 0x03 || type == 0x04) && mp3Pid < 0) {
          mp3Pid = esPid; // MP3
        }
        i += 5 + esInfo;
      }
      if (audioPid < 0 && mp3Pid >= 0) {
        audioPid = mp3Pid;
        mime = 'audio/mp3';
      }
      if (audioPid >= 0) {
        break;
      }
    }
  }
  if (audioPid < 0) {
    return null;
  }

  // 2단계: 소리 PID 의 내용만 이어 붙이기 (PES 머리말은 떼어 냄)
  final out = BytesBuilder(copy: false);
  var started = false;
  for (var p = first; p + _packet <= data.length; p += _packet) {
    if (data[p] != _sync) {
      continue;
    }
    final pid = ((data[p + 1] & 0x1F) << 8) | data[p + 2];
    if (pid != audioPid) {
      continue;
    }
    var ps = _payloadStart(data, p);
    if (ps < 0) {
      continue;
    }
    final end = p + _packet;
    final unitStart = (data[p + 1] & 0x40) != 0;
    if (unitStart) {
      // PES 머리말: 00 00 01 [id] [길이 2] [표시 2] [머리말 길이 1] ...
      if (ps + 9 > end || data[ps] != 0 || data[ps + 1] != 0 || data[ps + 2] != 1) {
        continue;
      }
      ps = ps + 9 + data[ps + 8];
      started = true;
    }
    if (!started || ps >= end) {
      continue; // 조각 앞부분의 "중간부터 시작한" 소리는 버림
    }
    out.add(Uint8List.sublistView(data, ps, end));
  }
  final bytes = out.takeBytes();
  if (bytes.isEmpty) {
    return null;
  }
  return ExtractedAudio(bytes, mime);
}

/// "소리만 있는 HLS 조각"(맨 앞에 ID3 꼬리표가 붙은 .aac)에서 꼬리표를 떼고 AAC 만 돌려줍니다. 아니면 null.
ExtractedAudio? extractPackedAac(Uint8List data) {
  var pos = 0;
  while (pos + 10 <= data.length &&
      data[pos] == 0x49 &&
      data[pos + 1] == 0x44 &&
      data[pos + 2] == 0x33) {
    final size = ((data[pos + 6] & 0x7F) << 21) |
        ((data[pos + 7] & 0x7F) << 14) |
        ((data[pos + 8] & 0x7F) << 7) |
        (data[pos + 9] & 0x7F);
    pos += 10 + size;
  }
  if (pos + 2 <= data.length && data[pos] == 0xFF && (data[pos + 1] & 0xF6) == 0xF0) {
    return ExtractedAudio(Uint8List.sublistView(data, pos), 'audio/aac');
  }
  return null;
}
