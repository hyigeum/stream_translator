// app_config.dart — 앱 전체에서 쓰는 "설정값"을 한 곳에 모았어요.
// 모델 이름이나 제한값을 바꾸고 싶으면 이 파일만 고치면 됩니다.

class AppConfig {
  AppConfig._(); // 객체를 만들 일이 없는 "설정 모음" 클래스

  /// API 키는 코드에 적지 않고, 실행할 때 env.json 으로 넣어 줍니다.
  ///   flutter run --dart-define-from-file=env.json
  static const String geminiApiKey = String.fromEnvironment('GEMINI_API_KEY');

  /// "빠른" 모델 후보 (앞에서부터 시도) — 텍스트, 유튜브 자막 줄 번역, 실시간 번역에 씁니다.
  /// - 모델이 없어졌거나(404) 한도가 찼거나(429) 서버가 바쁘면(5xx) 다음 모델로 자동 전환됩니다.
  /// - 모델은 종종 종료되니, 오류가 나면 공식 목록을 보고 이 줄을 고치세요:
  ///   https://ai.google.dev/gemini-api/docs/models
  static const List<String> geminiModels = [
    'gemini-3.5-flash-lite', // 기본: 가볍고 빠르고 무료 한도가 넉넉한 편
    'gemini-3.1-flash-lite', // 예비 1
    'gemini-3.8-flash', //      예비 2 (더 똑똑하지만 무료 한도가 적은 편)
  ];

  /// "정확한" 모델 후보 — 사진/영상 글자 인식, 유튜브 영상을 직접 보고 번역할 때 씁니다.
  /// 똑똑한 모델을 먼저 쓰고, 한도가 차면 가벼운 모델로 내려갑니다.
  static const List<String> accurateModels = [
    'gemini-3.8-flash',
    'gemini-3.6-flash',
    'gemini-3.5-flash-lite',
  ];

  static const String geminiBaseUrl =
      'https://generativelanguage.googleapis.com/v1beta/models';

  /// 큰 영상 파일을 올리는 주소 (Files API) / 올린 파일 상태를 확인하는 주소
  static const String geminiUploadUrl =
      'https://generativelanguage.googleapis.com/upload/v1beta/files';
  static const String geminiApiRoot =
      'https://generativelanguage.googleapis.com/v1beta';

  /// 사진/영상을 요청에 직접 넣을 때의 크기 제한 (요청 전체 20MB, base64로 커지므로 여유 있게)
  static const int maxInlineBytes = 14 * 1024 * 1024;

  /// 이보다 큰 영상은 "업로드 방식"으로도 받지 않습니다 (폰 메모리 보호)
  static const int maxUploadBytes = 100 * 1024 * 1024;

  // ----------------------------------------------------------------- 유튜브 탭
  /// 유튜브 영상은 "시작 위치"부터 이 길이까지만 한 번에 번역합니다. (시작 위치는 화면에서 정해요)
  static const Duration youtubeMaxLength = Duration(minutes: 20);

  /// 자막을 한 번에 번역하는 줄 수 (많을수록 문맥은 좋아지고 요청 횟수는 줄어요)
  static const int captionBatchSize = 40;

  /// 다음 묶음을 번역할 때 "앞 내용"으로 같이 보여 주는 줄 수
  static const int captionContextLines = 8;

  /// [8차] 묶음을 번역할 때 "바로 뒤에 이어지는 원문"으로 같이 보여 주는 줄 수 (줄 끝에서 끊긴 문장 이해용)
  static const int captionLookaheadLines = 4;

  /// 자막이 없을 때 Gemini가 영상을 직접 보는 구간 길이
  static const Duration youtubeSegment = Duration(minutes: 5);

  // ----------------------------------------------------------------- 실시간 탭
  /// 소리를 이만큼(초) 모아서 한 번에 번역합니다. 자막이 늦게 나오는 시간의 대부분이 이 값이에요.
  ///  - 줄이면: 자막이 빨리 나옴 / 문장이 구간 사이에 더 자주 걸치고 요청 횟수(무료 한도 사용)가 늘어남
  ///  - 늘리면: 번역이 더 매끄러움 / 그만큼 늦게 나옴  (예전 값: 18)
  static const double liveChunkSeconds = 8;

  /// 번역이 밀렸을 때 한 번에 처리하는 최대 길이(초)
  static const double liveMaxChunkSeconds = 30;

  /// 번역이 이보다(초) 더 밀리면 오래된 소리는 버리고 방송 현재 시점을 따라갑니다.
  static const double liveMaxBacklogSeconds = 60;

  /// 실시간 번역 요청 하나를 기다리는 최대 시간 (이보다 오래 걸리면 그 구간은 건너뜁니다)
  static const Duration liveRequestTimeout = Duration(seconds: 40);

  /// 번역할 때 참고로 넘기는 직전 자막 줄 수
  static const int liveContextLines = 10;

  /// [9차] 정해진 길이(liveChunkSeconds)가 찬 뒤 "말이 잠깐 쉬는 틈"을 기다려 주는 최대 시간(초).
  /// 틈에서 잘라야 낱말이 반으로 잘리지 않아 빠짐·오번역이 줄어요. 늘리면 자막이 그만큼 늦어질 수 있어요.
  static const double livePauseGraceSeconds = 2.5;

  /// [9차] 쉬지 않고 빠르게 말해 틈을 못 찾았을 때, 앞 구간 끝을 다음 구간 앞에 겹쳐 보내는 길이(초)
  static const double liveOverlapSeconds = 0.5;

  /// [9차] 번역 자막을 다 쓴 뒤, 다음 줄로 넘어가기 전에 읽을 시간을 주는 속도 (1초에 몇 글자 읽는다고 볼지)
  static const double readingCharsPerSecond = 14;

  /// [9차] 한 줄을 화면에 붙잡아 두는 최소·최대 시간 (밀린 줄이 많으면 최소값 쪽으로 줄어요)
  static const Duration minHoldTime = Duration(milliseconds: 700);
  static const Duration maxHoldTime = Duration(milliseconds: 2600);

  // ----------------------------------------------------------------- 유튜브 탭: 자막 조각 합치기 (9차)
  /// 자동 생성 자막은 말이 빠르면 1~2초짜리 조각으로 잘게 나와 읽기 전에 지나가고, 조각마다 번역하면 문맥이 끊겨요.
  /// 조각을 문장 단위로 합칩니다. 합친 한 줄의 최대 글자 수 / 최대 길이 / 이보다 긴 쉼이면 끊음
  static const int captionMergeMaxChars = 44;
  static const Duration captionMergeMaxLength = Duration(seconds: 7);
  static const Duration captionMergeGap = Duration(milliseconds: 1100);

  // ----------------------------------------------------------------- 실시간 탭: 마이크로 듣기 (유튜브 방송)
  /// 마이크 녹음 샘플레이트(Hz). 말소리 인식에는 16kHz 로 충분해요.
  static const int micSampleRate = 16000;

  /// 이보다 조용한 구간은 "말소리 없음"으로 보고 번역하지 않습니다. (소리 크기 0~32767)
  /// 너무 높이면 작은 목소리를 놓치고, 너무 낮추면 잡음도 번역하려 해요.
  /// (7차: 녹음 보정 기능을 끄고 앱이 직접 소리를 키우게 바꿔서 200 → 100 으로 낮췄어요)
  static const double micSilenceRms = 100;

  /// 마이크를 켰는데 이 시간 동안 소리 데이터가 한 번도 안 오면 마이크를 한 번 다시 켜 보고,
  /// 그래도 안 오면 "마이크가 막혔다"고 오류로 알립니다. (예전에는 0초에서 끝없이 기다렸어요)
  static const Duration micNoDataTimeout = Duration(seconds: 6);

  /// 타이핑 효과 속도 (1초에 몇 글자)
  static const double typingCharsPerSecond = 40;

  // ----------------------------------------------------------------- 공통
  static const Duration requestTimeout = Duration(seconds: 120);

  /// [8차] 사진 번역 요청 하나를 기다리는 시간. 한 모델이 이보다 오래 걸리면 다음 모델로 넘어가요.
  static const Duration mediaRequestTimeout = Duration(seconds: 75);

  /// [8차] 사진을 보낼 때 긴 변의 최대 크기(픽셀). 크면 올리는 시간만 늘고 Gemini 가 어차피 줄여서 봐요.
  static const double imageMaxSide = 2048;

  /// 영상을 직접 보는 요청은 오래 걸릴 수 있어요.
  static const Duration longRequestTimeout = Duration(seconds: 300);
}
