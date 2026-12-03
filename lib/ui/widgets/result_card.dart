// result_card.dart — 번역 결과(원문/번역/발음)를 카드로 보여주고, 듣기·복사 버튼을 제공합니다.
// 사진 번역처럼 글 덩어리가 여러 개면, 덩어리마다 (원문 → 번역 → 발음)을 짝지어 보여 줍니다.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/translation_result.dart';

class ResultCard extends StatelessWidget {
  const ResultCard({super.key, required this.result, required this.onSpeak});

  final TranslationResult result;

  /// "듣기" 버튼을 눌렀을 때 실행할 동작 (실제 TTS는 탭 화면이 처리)
  final VoidCallback onSpeak;

  Widget _label(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: Theme.of(context).colorScheme.primary,
            ),
      ),
    );
  }

  List<Widget> _plain(BuildContext context) {
    return [
      if (result.original.isNotEmpty) ...[
        _label(context, '원문'),
        SelectableText(result.original),
        const Divider(height: 24),
      ],
      _label(context, '번역'),
      SelectableText(
        result.translation,
        style: Theme.of(context).textTheme.titleMedium,
      ),
      if (result.pronunciation.isNotEmpty) ...[
        const SizedBox(height: 12),
        _label(context, '발음'),
        SelectableText(result.pronunciation),
      ],
    ];
  }

  List<Widget> _blocks(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final out = <Widget>[_label(context, '읽어 낸 글 ${result.blocks.length}개')];
    for (var i = 0; i < result.blocks.length; i++) {
      final b = result.blocks[i];
      if (i > 0) {
        out.add(const Divider(height: 20));
      }
      out.add(SelectableText(b.original, style: muted));
      out.add(const SizedBox(height: 2));
      out.add(SelectableText(b.translation, style: theme.textTheme.titleMedium));
      if (b.pronunciation.isNotEmpty) {
        out.add(SelectableText(b.pronunciation, style: muted));
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (result.blocks.isNotEmpty) ..._blocks(context) else ..._plain(context),
            const SizedBox(height: 12),
            Row(
              children: [
                FilledButton.tonalIcon(
                  onPressed: onSpeak,
                  icon: const Icon(Icons.volume_up),
                  label: const Text('듣기'),
                ),
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: result.translation));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('복사했어요.')),
                    );
                  },
                  icon: const Icon(Icons.copy),
                  label: const Text('복사'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
