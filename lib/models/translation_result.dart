/// 이미지에서 읽어 낸 글 한 덩어리 (간판 하나, 메뉴 한 줄, 문단 하나 ...)
class TextBlock {
  const TextBlock({
    required this.original,
    required this.translation,
    this.pronunciation = '',
  });

  final String original;
  final String translation;
  final String pronunciation;
}

/// 번역 결과 한 건
class TranslationResult {
  const TranslationResult({
    required this.translation,
    this.pronunciation = '',
    this.original = '',
    this.blocks = const [],
  });

  /// 덩어리 목록으로부터 결과를 만듭니다. (전체 원문/번역은 줄바꿈으로 이어 붙임)
  factory TranslationResult.fromBlocks(List<TextBlock> blocks) {
    return TranslationResult(
      original: blocks.map((b) => b.original).join('\n'),
      translation: blocks.map((b) => b.translation).join('\n'),
      pronunciation: blocks.map((b) => b.pronunciation).where((p) => p.isNotEmpty).join('\n'),
      blocks: blocks,
    );
  }

  final String translation;
  final String pronunciation;

  /// 이미지/영상에서 읽어 낸 원문 (텍스트 번역일 땐 비어 있어요)
  final String original;

  /// 이미지 번역일 때: 글 덩어리별 (원문, 번역, 발음). 그 외에는 비어 있어요.
  final List<TextBlock> blocks;
}
