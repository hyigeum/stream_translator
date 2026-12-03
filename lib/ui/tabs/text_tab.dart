// text_tab.dart — "텍스트" 탭: 문장을 입력하면 번역 + 발음을 보여 줍니다.

import 'package:flutter/material.dart';

import '../../models/direction.dart';
import '../../models/translation_result.dart';
import '../../services/ai_agent.dart';
import '../../services/tts_service.dart';
import '../busy_mixin.dart';
import '../widgets/result_card.dart';

class TextTab extends StatefulWidget {
  const TextTab({super.key, required this.agent, required this.tts, required this.direction});

  final AiAgent agent;
  final TtsService tts;
  final Direction direction;

  @override
  State<TextTab> createState() => _TextTabState();
}

class _TextTabState extends State<TextTab> with BusyMixin {
  final TextEditingController _controller = TextEditingController();
  TranslationResult? _result;

  /// 번역이 끝난 시점의 "번역 언어" (나중에 방향을 바꿔도 읽어 주는 언어는 그대로)
  String _locale = 'ja-JP';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _translate() async {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      toast('번역할 문장을 입력해 주세요.');
      return;
    }
    FocusScope.of(context).unfocus();
    final dir = widget.direction;

    await run(() async {
      setState(() {
        _result = null;
        status = '번역 중...';
      });
      final r = await widget.agent.translateText(text, dir);
      if (!mounted) return;
      setState(() {
        _result = r;
        _locale = dir.targetLocale;
        status = '';
      });
    });
  }

  Future<void> _speak(String text) async {
    final problem = await widget.tts.speak(text, _locale);
    if (problem != null && mounted) {
      toast(problem);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: _controller,
          maxLines: 5,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            hintText: '${widget.direction.sourceName} 문장을 입력하세요',
          ),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: loading ? null : _translate,
          icon: const Icon(Icons.translate),
          label: const Text('번역하기'),
        ),
        const SizedBox(height: 16),
        ...buildProgress(),
        if (_result != null)
          ResultCard(
            result: _result!,
            onSpeak: () => _speak(_result!.translation),
          ),
      ],
    );
  }
}
