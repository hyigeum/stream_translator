// caption_tile.dart — 자막 한 줄 (시간 + 원문 + 그 밑에 번역 자막 + 듣기 버튼).
// 8차: "원문 위, 번역 아래" 순서로 바꿨어요. 번역은 색과 굵기로 자막처럼 눈에 띄게 보여 줍니다.
// 유튜브 탭에서는 줄을 누르면 영상이 그 시각으로 이동하고, 지금 재생 중인 줄은 색으로 표시됩니다.
// 실시간 탭·사진/영상 탭도 같은 모양을 씁니다.

import 'package:flutter/material.dart';

import '../../models/sub_line.dart';

class CaptionTile extends StatelessWidget {
  const CaptionTile({
    super.key,
    required this.line,
    required this.onSpeak,
    this.onTap,
    this.highlight = false,
    this.showTime = true,
  });

  final SubLine line;
  final VoidCallback onSpeak;

  /// 줄을 눌렀을 때 (예: 영상을 이 시각으로 이동). null 이면 눌러도 아무 일도 없어요.
  final VoidCallback? onTap;

  /// 지금 재생 중인 줄인지
  final bool highlight;

  /// 왼쪽에 "0:01:05" 시간을 보여 줄지
  final bool showTime;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasOriginal = line.original.isNotEmpty;
    final translation = line.translation.isEmpty ? '(번역 없음)' : line.translation;

    return Card(
      color: highlight ? scheme.primaryContainer : null,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showTime)
                Padding(
                  padding: const EdgeInsets.only(top: 2, right: 10),
                  child: Text(
                    line.timeLabel,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.primary,
                      fontFeatures: const [FontFeature.tabularFigures()], // 숫자 폭을 같게 → 시간이 세로로 가지런히
                    ),
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 위: 원문
                    if (hasOriginal)
                      Text(
                        line.original,
                        style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    if (hasOriginal) const SizedBox(height: 4),
                    // 아래: 번역 자막
                    Text(
                      translation,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: highlight ? scheme.onPrimaryContainer : scheme.primary,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '번역 듣기',
                icon: const Icon(Icons.volume_up),
                onPressed: onSpeak,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
