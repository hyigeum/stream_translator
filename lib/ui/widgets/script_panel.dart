// script_panel.dart — [9차] "스크립트 란": 지나간 자막을 영상 바로 아래에서 다시 읽는 작은 칸.
//
// 말이 빠르면 자막 상자의 글이 다 읽기도 전에 다음 줄로 넘어가요. 이 칸에는 들어온 자막이 차례로 쌓여서
// 놓친 줄을 눈만 내려 바로 다시 읽을 수 있어요. (파일은 만들지 않고 화면 안에서만 보여 줘요)
//
// 시야를 덜 가리도록 크기를 세 단계로 바꿀 수 있어요. 고른 크기는 실시간·유튜브 탭이 함께 기억해요.
//   접기 : 얇은 줄 하나 (가장 최근 번역 한 줄만 미리 보기)
//   작게 : 3~4줄
//   크게 : 화면의 약 1/3
//
// 사용감
//   - 새 줄이 오면 저절로 따라 내려가요. 위로 밀어 지난 줄을 읽는 동안에는 멈추고 「최신으로」 단추가 나와요.
//   - 유튜브 탭에서는 지금 재생 중인 줄을 따라가고, 줄을 누르면 영상이 그 시각으로 이동해요.
//   - 「원문」 단추로 원문 줄을 숨기면 번역만 촘촘하게 볼 수 있어요.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/time_code.dart';
import 'pinned_header.dart';

enum ScriptSize { folded, small, large }

/// 스크립트 칸 크기 (두 탭이 함께 씀, 앱을 켜 둔 동안 기억)
final ValueNotifier<ScriptSize> scriptSizeSetting = ValueNotifier<ScriptSize>(ScriptSize.small);

/// 원문 줄을 같이 보여 줄지 (두 탭이 함께 씀)
final ValueNotifier<bool> scriptShowSourceSetting = ValueNotifier<bool>(true);

/// 스크립트 한 줄
class ScriptEntry {
  const ScriptEntry({required this.source, required this.translation, this.at});

  final Duration? at;
  final String source;
  final String translation;
}

class ScriptPanel extends StatefulWidget {
  const ScriptPanel({
    super.key,
    required this.entries,
    required this.height,
    this.current = -1,
    this.followLast = true,
    this.onTap,
    this.emptyText = '자막이 나오면 여기에 차례로 쌓여요',
  });

  /// 접었을 때의 높이 (= 위쪽 손잡이 줄 높이)
  static const double barHeight = 30;

  /// 크기 단계별 전체 높이. [available] 은 탭 화면 높이.
  static double heightFor(ScriptSize size, double available) => switch (size) {
        ScriptSize.folded => barHeight,
        ScriptSize.small => barHeight + 92,
        ScriptSize.large => barHeight + (available * 0.32).clamp(150.0, 280.0).toDouble(),
      };

  final List<ScriptEntry> entries;
  final double height;

  /// 강조하고 따라갈 줄 번호 (유튜브: 지금 재생 중인 줄). -1 이면 없음.
  final int current;

  /// true 면 새 줄이 올 때마다 맨 아래(최신)로 따라갑니다 (실시간 탭).
  final bool followLast;

  /// 줄을 눌렀을 때 (유튜브: 그 시각으로 이동)
  final ValueChanged<int>? onTap;
  final String emptyText;

  @override
  State<ScriptPanel> createState() => _ScriptPanelState();
}

class _ScriptPanelState extends State<ScriptPanel> {
  static const Color _bg = Color(0xFF151515);
  static const Color _barBg = Color(0xFF222222);

  final ScrollController _scroll = ScrollController();
  final GlobalKey _currentKey = GlobalKey();

  /// 새 줄/재생 위치를 저절로 따라가는 중인지 (사용자가 위로 밀면 멈춤)
  bool _follow = true;

  @override
  void initState() {
    super.initState();
    _scheduleFollow(jump: true);
  }

  @override
  void didUpdateWidget(ScriptPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final grew = widget.entries.length != oldWidget.entries.length;
    final moved = widget.current != oldWidget.current;
    if (widget.entries.isEmpty) {
      _follow = true;
    }
    if (_follow && (grew || moved || widget.height != oldWidget.height)) {
      _scheduleFollow(jump: widget.height != oldWidget.height);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _scheduleFollow({bool jump = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _goToTarget(jump: jump));
  }

  /// 따라갈 곳(최신 줄 또는 지금 재생 중인 줄)으로 스크롤합니다.
  void _goToTarget({bool jump = false}) {
    if (!mounted || !_scroll.hasClients) {
      return;
    }
    final position = _scroll.position;
    if (widget.followLast || widget.current < 0) {
      if (!widget.followLast) {
        return; // 유튜브 탭에서 아직 재생 위치가 없음
      }
      final target = position.maxScrollExtent;
      if ((position.pixels - target).abs() < 2) {
        return;
      }
      if (jump) {
        _scroll.jumpTo(target);
      } else {
        _scroll.animateTo(target, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
      }
      return;
    }
    // 유튜브: 지금 줄이 칸 안 위에서 1/3 쯤에 오게
    final ctx = _currentKey.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.35,
        duration: jump ? Duration.zero : const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    } else {
      // 아직 그려지지 않은 먼 줄: 대략 위치로 먼저 옮기고 다음 화면에서 정확히 맞춥니다.
      final guess = (widget.current * 40.0).clamp(0.0, position.maxScrollExtent).toDouble();
      _scroll.jumpTo(guess);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final again = _currentKey.currentContext;
        if (mounted && again != null) {
          Scrollable.ensureVisible(again, alignment: 0.35);
        }
      });
    }
  }

  bool _onScroll(ScrollNotification n) {
    if (n is UserScrollNotification) {
      // 손가락으로 밀기 시작하면 따라가기를 멈춥니다.
      if (_follow) {
        setState(() => _follow = false);
      }
    } else if (n is ScrollEndNotification && widget.followLast && !_follow) {
      // 실시간 탭: 맨 아래까지 다시 내리면 저절로 따라가기를 다시 켭니다.
      final p = n.metrics;
      if (p.pixels >= p.maxScrollExtent - 8) {
        setState(() => _follow = true);
      }
    }
    return false;
  }

  void _resume() {
    setState(() => _follow = true);
    _goToTarget();
  }

  void _setSize(ScriptSize size) {
    scriptSizeSetting.value = size;
  }

  ScriptSize get _size => scriptSizeSetting.value;

  // ---------------------------------------------------------------------------
  // 화면
  // ---------------------------------------------------------------------------

  Widget _bar(BuildContext context) {
    final theme = Theme.of(context);
    final folded = _size == ScriptSize.folded;
    final latest = widget.entries.isEmpty ? null : widget.entries.last;
    final small = theme.textTheme.labelMedium?.copyWith(color: Colors.white70);

    return Material(
      color: _barBg,
      child: InkWell(
        // 손잡이 줄을 누르면 접기 ↔ 펼치기
        onTap: () => _setSize(folded ? ScriptSize.small : ScriptSize.folded),
        child: SizedBox(
          height: ScriptPanel.barHeight,
          child: Row(
            children: [
              const SizedBox(width: 10),
              const Icon(Icons.subject, size: 16, color: Colors.white70),
              const SizedBox(width: 6),
              Text('스크립트 ${widget.entries.length}줄', style: small),
              const SizedBox(width: 8),
              Expanded(
                child: folded && latest != null
                    // 접혀 있을 때는 가장 최근 번역 한 줄만 살짝 보여 줘요.
                    ? Text(
                        latest.translation.isEmpty ? latest.source : latest.translation,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(color: subtitleColor.withValues(alpha: 0.85)),
                      )
                    : const SizedBox.shrink(),
              ),
              if (!folded)
                ValueListenableBuilder<bool>(
                  valueListenable: scriptShowSourceSetting,
                  builder: (context, show, _) => _barButton(
                    tooltip: show ? '원문 숨기기' : '원문 보이기',
                    child: Text(
                      '원문',
                      style: small?.copyWith(
                        color: show ? Colors.white : Colors.white38,
                        decoration: show ? null : TextDecoration.lineThrough,
                      ),
                    ),
                    onTap: () => scriptShowSourceSetting.value = !show,
                  ),
                ),
              _barButton(
                tooltip: _size == ScriptSize.large ? '작게' : '크게',
                child: Icon(
                  _size == ScriptSize.large ? Icons.unfold_less : Icons.unfold_more,
                  size: 18,
                  color: Colors.white70,
                ),
                onTap: () => _setSize(_size == ScriptSize.large ? ScriptSize.small : ScriptSize.large),
              ),
              _barButton(
                tooltip: folded ? '펼치기' : '접기',
                child: Icon(folded ? Icons.expand_more : Icons.expand_less, size: 18, color: Colors.white70),
                onTap: () => _setSize(folded ? ScriptSize.small : ScriptSize.folded),
              ),
              const SizedBox(width: 2),
            ],
          ),
        ),
      ),
    );
  }

  Widget _barButton({required String tooltip, required Widget child, required VoidCallback onTap}) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: child,
        ),
      ),
    );
  }

  Widget _row(BuildContext context, int index, bool showSource) {
    final theme = Theme.of(context);
    final e = widget.entries[index];
    final isCurrent = index == widget.current;
    final at = e.at;
    final row = Container(
      key: isCurrent ? _currentKey : null,
      color: isCurrent ? Colors.white.withValues(alpha: 0.10) : null,
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (at != null)
            Padding(
              padding: const EdgeInsets.only(top: 1, right: 8),
              child: Text(
                formatTimeCode(at),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: isCurrent ? subtitleColor : Colors.white38,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (showSource && e.source.isNotEmpty)
                  Text(
                    e.source,
                    style: theme.textTheme.bodySmall?.copyWith(color: Colors.white60, height: 1.25),
                  ),
                Text(
                  e.translation.isEmpty ? '(번역 중이거나 번역하지 못했어요)' : e.translation,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: e.translation.isEmpty ? Colors.white38 : subtitleColor,
                    fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                    height: 1.25,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    final onTap = widget.onTap;
    if (onTap == null) {
      return row;
    }
    return InkWell(onTap: () => onTap(index), child: row);
  }

  @override
  Widget build(BuildContext context) {
    final folded = _size == ScriptSize.folded;
    return SizedBox(
      height: widget.height,
      child: Column(
        children: [
          _bar(context),
          if (!folded)
            Expanded(
              child: Container(
                color: _bg,
                child: widget.entries.isEmpty
                    ? Center(
                        child: Text(
                          widget.emptyText,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white38),
                        ),
                      )
                    : Stack(
                        children: [
                          NotificationListener<ScrollNotification>(
                            onNotification: _onScroll,
                            child: ValueListenableBuilder<bool>(
                              valueListenable: scriptShowSourceSetting,
                              builder: (context, showSource, _) => ListView.builder(
                                controller: _scroll,
                                padding: const EdgeInsets.symmetric(vertical: 4),
                                itemCount: widget.entries.length,
                                itemBuilder: (context, index) => _row(context, index, showSource),
                              ),
                            ),
                          ),
                          if (!_follow)
                            Positioned(
                              right: 8,
                              bottom: 6,
                              child: ActionChip(
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                avatar: Icon(
                                  widget.followLast ? Icons.arrow_downward : Icons.my_location,
                                  size: 16,
                                ),
                                label: Text(widget.followLast ? '최신으로' : '지금 위치로'),
                                onPressed: _resume,
                              ),
                            ),
                        ],
                      ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 실시간·유튜브 탭에서 고정 영역(플레이어 + 지금 자막 + 스크립트)의 높이를 정할 때 쓰는 도우미.
/// 스크립트 칸이 너무 커서 아래 목록이 아예 안 보이지 않게 [available] 의 [maxRatio] 를 넘지 않도록 줄입니다.
double fitScriptHeight({
  required ScriptSize size,
  required double available,
  required double otherHeaderHeight,
  double maxRatio = 0.82,
}) {
  final wanted = ScriptPanel.heightFor(size, available);
  final room = available * maxRatio - otherHeaderHeight;
  return math.max(ScriptPanel.barHeight, math.min(wanted, room));
}
