// pinned_header.dart — 목록을 내려도 화면 위쪽에 "붙어 있는" 영역(영상 플레이어 + 지금 자막)을 만드는 도우미.

import 'package:flutter/material.dart';

class PinnedHeader extends SliverPersistentHeaderDelegate {
  PinnedHeader({required this.height, required this.child});

  final double height;
  final Widget child;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      elevation: overlapsContent ? 2 : 0,
      child: SizedBox(height: height, child: child),
    );
  }

  @override
  bool shouldRebuild(PinnedHeader oldDelegate) =>
      oldDelegate.height != height || oldDelegate.child != child;
}

/// 번역 자막 색 (검은 바탕에서 잘 보이는 연노랑 — 방송 자막처럼)
const Color subtitleColor = Color(0xFFFFE27A);

/// 플레이어 바로 아래에 지금 나오는 자막을 크게 보여 주는 상자
/// 8차: 위에 원문, 그 밑에 번역 자막(연노랑, 크게)을 보여 줍니다.
class NowSubtitleBox extends StatelessWidget {
  const NowSubtitleBox({super.key, required this.translation, this.original = '', this.hint = ''});

  static const double height = 108;

  final String translation;
  final String original;

  /// 자막이 아직 없을 때 보여 줄 안내
  final String hint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final empty = translation.isEmpty && original.isEmpty;
    return Container(
      height: height,
      width: double.infinity,
      color: Colors.black,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      alignment: Alignment.center,
      child: empty
          ? Text(
              hint,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall?.copyWith(color: Colors.white54),
            )
          : Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (original.isNotEmpty)
                  Text(
                    original,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(color: Colors.white, height: 1.2),
                  ),
                if (original.isNotEmpty && translation.isNotEmpty) const SizedBox(height: 4),
                if (translation.isNotEmpty)
                  Flexible(
                    child: Text(
                      translation,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: subtitleColor,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
