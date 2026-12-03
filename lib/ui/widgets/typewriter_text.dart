// typewriter_text.dart — 글자가 한 자씩 "타이핑되듯" 나타나는 글.

import 'package:flutter/material.dart';

import '../../core/app_config.dart';

class TypewriterText extends StatefulWidget {
  const TypewriterText({
    super.key,
    required this.text,
    this.style,
    this.maxLines,
    this.textAlign,
    this.animate = true,
    this.onDone,
    this.charsPerSecond = AppConfig.typingCharsPerSecond,
  });

  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextAlign? textAlign;

  /// false 면 처음부터 전체 글을 보여 줍니다(이미 한 번 타이핑이 끝난 줄).
  final bool animate;

  /// 마지막 글자까지 나타났을 때 한 번 불립니다.
  final VoidCallback? onDone;
  final double charsPerSecond;

  @override
  State<TypewriterText> createState() => _TypewriterTextState();
}

class _TypewriterTextState extends State<TypewriterText> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  /// 이모지 같은 글자가 반으로 잘려 깨지지 않도록 "글자 단위" 목록으로 다룹니다.
  late List<int> _runes;

  @override
  void initState() {
    super.initState();
    _runes = widget.text.runes.toList();
    final ms = (_runes.length / widget.charsPerSecond * 1000).round();
    _controller = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: ms < 1 ? 1 : ms),
    );
    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        widget.onDone?.call();
      }
    });
    if (widget.animate) {
      _controller.forward();
    } else {
      _controller.value = 1;
    }
  }

  @override
  void didUpdateWidget(TypewriterText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _runes = widget.text.runes.toList();
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final count = (_runes.length * _controller.value).floor();
        final shown = count >= _runes.length
            ? widget.text
            : '${String.fromCharCodes(_runes.take(count))}▍';
        return Text(
          shown,
          style: widget.style,
          maxLines: widget.maxLines,
          textAlign: widget.textAlign,
          overflow: widget.maxLines == null ? null : TextOverflow.ellipsis,
        );
      },
    );
  }
}
