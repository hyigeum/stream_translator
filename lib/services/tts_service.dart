// tts_service.dart — 번역된 글을 소리 내어 읽어 주는 TTS(Text-To-Speech) 담당.

import 'package:flutter_tts/flutter_tts.dart';

class TtsService {
  final FlutterTts _tts = FlutterTts();

  /// 성공하면 null, 실패하면 사용자에게 보여줄 안내 문구를 돌려줍니다.
  Future<String?> speak(String text, String locale) async {
    // 유튜브 결과에 붙은 [0:12] 같은 시간 표시는 읽지 않도록 제거
    final clean = text.replaceAll(RegExp(r'\[\d{1,2}:\d{2}\]'), '').trim();
    if (clean.isEmpty) {
      return null;
    }
    await _tts.stop();
    final available = await _tts.isLanguageAvailable(locale);
    if (available != true && available != 1) {
      return '이 폰에 $locale 음성 데이터가 없어요. 설정 > 일반 > 텍스트 음성 변환에서 설치해 주세요.';
    }
    await _tts.setLanguage(locale);
    await _tts.setSpeechRate(0.45);
    await _tts.speak(clean);
    return null;
  }

  Future<void> stop() async {
    await _tts.stop();
  }
}
