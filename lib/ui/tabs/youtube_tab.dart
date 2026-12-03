// youtube_tab.dart — "유튜브" 탭.
//   위: 링크의 영상 플레이어 + 지금 재생 위치의 번역 자막
//   아래: 번역된 자막 목록 (줄을 누르면 영상이 그 시각으로 이동)
//
// 번역 구간: "시작" 칸에 적은 위치(비우면 0:00, 주소에 t= 가 있으면 자동으로 채움)부터 최대 20분.
//   "끝" 칸을 적으면 그 위치까지(20분을 넘으면 20분으로 줄임). 칸 옆 버튼으로 "지금 재생 위치"를 넣을 수 있어요.
//
// 번역 방법:
//   1) 유튜브에 자막이 있으면 → 자막 전체를 먼저 훑어 "번역 메모"(줄거리·호칭·고유명사)를 만들고,
//      40줄씩 묶어 메모 + 앞 묶음 + 바로 뒤 몇 줄과 함께 번역 (빠름)
//   2) 자막이 없으면 → Gemini 가 영상을 5분 구간씩 직접 보고 듣고 번역 (느리지만 자막 없이도 됨)
//
// 8차: 자막 언어를 보고 번역 방향을 자동으로 맞춥니다 (일본어 영상 → 한국어 자막). 시간은 항상 0:00:00 형식.
//
// 9차: 말이 빠른 영상의 자동 자막은 1~2초짜리 조각으로 잘게 나와요.
//   - 번역 전에 조각을 문장 단위로 합쳐(lib/core/caption_merge.dart) 문장의 시작·끝맺음이 한 줄에 담기게 합니다.
//   - 영상 아래 "스크립트 란"에 지금 줄 앞뒤를 함께 보여 줘서, 읽기 전에 지나간 줄도 바로 다시 읽을 수 있어요.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../../core/app_config.dart';
import '../../core/app_exception.dart';
import '../../core/caption_merge.dart';
import '../../core/clip_range.dart';
import '../../core/lang_detect.dart';
import '../../core/time_code.dart';
import '../../core/youtube_url.dart';
import '../../models/caption_line.dart';
import '../../models/direction.dart';
import '../../models/live_models.dart';
import '../../models/sub_line.dart';
import '../../services/ai_agent.dart';
import '../../services/tts_service.dart';
import '../../services/youtube_service.dart';
import '../busy_mixin.dart';
import '../widgets/caption_tile.dart';
import '../widgets/pinned_header.dart';
import '../widgets/script_panel.dart';

class YoutubeTab extends StatefulWidget {
  const YoutubeTab({
    super.key,
    required this.agent,
    required this.youtube,
    required this.tts,
    required this.direction,
    required this.active,
  });

  final AiAgent agent;
  final YoutubeService youtube;
  final TtsService tts;
  final Direction direction;

  /// 지금 이 탭이 화면에 보이는지 (다른 탭으로 가면 영상을 멈춥니다)
  final bool active;

  @override
  State<YoutubeTab> createState() => _YoutubeTabState();
}

class _YoutubeTabState extends State<YoutubeTab> with BusyMixin {
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _fromController = TextEditingController();
  final TextEditingController _toController = TextEditingController();

  /// 마지막으로 번역한 구간 (화면 안내용)
  ClipRange? _range;

  /// 지금 플레이어에 올라가 있는 영상 ID
  String? _shownId;

  YoutubePlayerController? _player;
  StreamSubscription<YoutubeVideoState>? _positionSub;

  final List<SubLine> _lines = [];
  String _locale = 'ja-JP';

  /// 지금 재생 위치에 해당하는 줄 번호 (없으면 -1)
  int _current = -1;

  /// 새 번역을 시작할 때마다 1씩 올립니다. 진행 중이던 예전 작업은 이 값이 달라진 걸 보고 스스로 멈춰요.
  int _job = 0;

  @override
  void didUpdateWidget(YoutubeTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) {
      _quiet(_player?.pauseVideo());
    }
  }

  @override
  void dispose() {
    _job++;
    _positionSub?.cancel();
    _quiet(_player?.close());
    _urlController.dispose();
    _fromController.dispose();
    _toController.dispose();
    super.dispose();
  }

  /// 플레이어 명령은 실패해도 앱에 영향이 없도록 조용히 넘깁니다.
  void _quiet(Future<void>? future) {
    if (future != null) {
      unawaited(future.catchError((Object _) {}));
    }
  }

  // ---------------------------------------------------------------------------
  // 플레이어
  // ---------------------------------------------------------------------------

  void _showVideo(String videoId, Duration start) {
    _shownId = videoId;
    final seconds = start.inMilliseconds / 1000;
    final existing = _player;
    if (existing != null) {
      _quiet(existing.cueVideoById(videoId: videoId, startSeconds: seconds));
      return;
    }
    final player = YoutubePlayerController.fromVideoId(
      videoId: videoId,
      autoPlay: false,
      startSeconds: seconds,
      params: const YoutubePlayerParams(
        showFullscreenButton: true,
        enableCaption: false, // 유튜브 자체 자막은 끄고, 아래에 번역 자막을 보여 줍니다
        strictRelatedVideos: true,
        videoStateUpdateInterval: 400,
      ),
    );
    _positionSub = player.videoStateStream.listen((state) {
      final index = lineIndexAt(_lines, state.position);
      if (index != _current && mounted) {
        setState(() => _current = index);
      }
    });
    _player = player;
  }

  void _seekTo(SubLine line) {
    final player = _player;
    if (player == null) {
      return;
    }
    _quiet(player.seekTo(seconds: line.start.inMilliseconds / 1000, allowSeekAhead: true));
    _quiet(player.playVideo());
  }

  /// 플레이어의 지금 재생 위치를 시작/끝 칸에 넣습니다.
  Future<void> _fillFromPlayer(TextEditingController target) async {
    final player = _player;
    if (player == null) {
      toast('먼저 위 칸에 유튜브 주소를 붙여넣어 주세요. (영상이 나오면 원하는 곳으로 옮긴 뒤 눌러요)');
      return;
    }
    try {
      final seconds = await player.currentTime.timeout(const Duration(seconds: 3));
      if (!mounted) return;
      setState(() => target.text = formatTimeCode(Duration(milliseconds: (seconds * 1000).round())));
    } catch (_) {
      if (!mounted) return;
      toast('재생 위치를 읽지 못했어요. 영상을 한 번 재생한 뒤 다시 눌러 주세요.');
    }
  }

  /// 주소를 붙여넣으면: 영상을 바로 플레이어에 올리고(⌖ 버튼으로 위치를 고를 수 있게),
  /// 주소에 t= 가 붙어 있으면 시작 칸을 채웁니다 (시작 칸을 직접 적었으면 건드리지 않아요)
  void _onUrlChanged(String text) {
    final t = extractStartTime(text);
    final current = _fromController.text.trim();
    final String? fillStart =
        (t != null && (current.isEmpty || parseTimeCode(current) == Duration.zero)) ? formatTimeCode(t) : null;
    final id = extractVideoId(text);
    final String? load = (!loading && id != null && id != _shownId) ? id : null;
    if (fillStart == null && load == null) {
      return;
    }
    setState(() {
      if (fillStart != null) {
        _fromController.text = fillStart;
      }
      if (load != null) {
        _showVideo(load, t ?? Duration.zero);
      }
    });
  }

  /// 플레이어가 알고 있는 영상 길이 (아직 모르면 null)
  Future<Duration?> _playerDuration() async {
    final player = _player;
    if (player == null) {
      return null;
    }
    try {
      final seconds = await player.duration.timeout(const Duration(seconds: 3));
      return seconds > 0 ? Duration(milliseconds: (seconds * 1000).round()) : null;
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // 번역
  // ---------------------------------------------------------------------------

  Future<void> _start() async {
    final input = _urlController.text.trim();
    if (input.isEmpty) {
      toast('유튜브 주소를 붙여넣어 주세요.');
      return;
    }
    final videoId = extractVideoId(input);
    if (videoId == null) {
      toast('올바른 유튜브 주소가 아니에요.');
      return;
    }
    Duration? fromInput;
    Duration? toInput;
    try {
      fromInput = readTimeField(_fromController.text, '시작');
      toInput = readTimeField(_toController.text, '끝');
      // 영상 길이를 모르는 상태에서 먼저 한 번 확인 (끝이 시작보다 앞인 경우 등)
      resolveClipRange(start: fromInput, end: toInput, maxLength: AppConfig.youtubeMaxLength);
    } on AppException catch (e) {
      toast(e.message);
      return;
    }
    FocusScope.of(context).unfocus();
    final dir = widget.direction;
    final job = ++_job;

    setState(() {
      _lines.clear();
      _current = -1;
      _range = null;
      _locale = dir.targetLocale;
      _showVideo(videoId, fromInput ?? Duration.zero);
    });

    await run(() async {
      setStatus('영상 정보를 확인하는 중...');
      final info = await widget.youtube.fetchInfo(videoId);
      if (job != _job) return;
      if (info != null && info.isLive) {
        throw const AppException('지금 방송 중인 실시간 영상이에요. 아래 "실시간" 탭에 주소를 넣어 주세요.');
      }
      final title = info?.title ?? '';
      final length = info?.duration ?? await _playerDuration();
      if (job != _job) return;
      final range = resolveClipRange(
        start: fromInput,
        end: toInput,
        videoLength: length,
        maxLength: AppConfig.youtubeMaxLength,
      );
      if (mounted) {
        setState(() => _range = range);
      }
      if (range.trimmed && mounted) {
        toast('한 번에 최대 ${AppConfig.youtubeMaxLength.inMinutes}분까지라 $range 로 맞췄어요.');
      }

      // 1단계: 자막 가져오기 (실패하면 빈 목록 → Gemini 직접 번역으로 대체)
      setStatus('자막을 찾는 중...');
      List<CaptionLine> captions;
      try {
        captions = await widget.youtube.fetchCaptions(
          videoId,
          preferredLang: dir.sourceCode,
          from: range.start,
          to: range.end,
        );
      } catch (_) {
        captions = [];
      }
      if (job != _job) return;

      // [9차] 잘게 쪼개진 자막 조각을 문장 단위로 합칩니다.
      final pieces = captions.length;
      captions = mergeCaptionFragments(
        captions,
        maxChars: AppConfig.captionMergeMaxChars,
        maxLength: AppConfig.captionMergeMaxLength,
        gap: AppConfig.captionMergeGap,
      );
      if (captions.isNotEmpty && captions.length < pieces) {
        setStatus('자막 조각 $pieces개를 문장 ${captions.length}줄로 합쳤어요.');
      }

      if (captions.isNotEmpty) {
        // [8차] 자막 글자를 보고 번역 방향을 맞춥니다. (한→일로 둔 채 일본어 영상을 넣어도 한국어로 번역)
        final auto = directionForSource(detectLangOfLines(captions.map((c) => c.text)));
        var useDir = dir;
        if (auto != null && auto != dir) {
          useDir = auto;
          if (mounted) {
            toast('자막이 ${auto.sourceName}라서 ${auto.sourceName} → ${auto.targetName}로 번역해요.');
          }
        }
        if (mounted) {
          setState(() => _locale = useDir.targetLocale);
        }
        await _translateCaptions(job, captions, useDir, title, range);
      } else {
        await _translateDirect(job, videoId, dir, title, range, knownLength: length != null);
      }
    });
  }

  /// 방법 1: 자막을 묶음 단위로 번역하고, 끝날 때마다 화면에 추가
  Future<void> _translateCaptions(
    int job,
    List<CaptionLine> captions,
    Direction dir,
    String title,
    ClipRange range,
  ) async {
    const batchSize = AppConfig.captionBatchSize;
    final total = captions.length;
    var context = <LivePair>[];

    // [8차] 먼저 자막 전체를 훑어 줄거리·말하는 사람·고유명사 표기를 정리합니다. (실패해도 번역은 계속)
    setStatus('영상 전체 흐름을 파악하는 중... (자막 $total줄)');
    final brief = await widget.agent.analyzeTranscript(
      captions.map((c) => c.text).toList(),
      dir,
      title: title,
    );
    if (!mounted || job != _job) return;

    for (var start = 0; start < total; start += batchSize) {
      final end = start + batchSize > total ? total : start + batchSize;
      final chunk = captions.sublist(start, end);
      final aheadEnd = end + AppConfig.captionLookaheadLines > total ? total : end + AppConfig.captionLookaheadLines;
      setStatus('번역 중... $start / $total 줄${brief.isEmpty ? '' : ' (전체 흐름 메모 반영)'}');
      final translated = await widget.agent.translateLines(
        chunk.map((c) => c.text).toList(),
        dir,
        title: title,
        brief: brief,
        contextBefore: context,
        contextAfter: captions.sublist(end, aheadEnd).map((c) => c.text).toList(),
      );
      if (!mounted || job != _job) return;

      final pairs = <LivePair>[];
      setState(() {
        for (var i = 0; i < chunk.length; i++) {
          _lines.add(
            SubLine(
              start: chunk[i].start,
              end: chunk[i].end,
              original: chunk[i].text,
              translation: translated[i],
            ),
          );
          pairs.add(LivePair(source: chunk[i].text, translation: translated[i]));
        }
      });
      // 다음 묶음에 "앞 내용"으로 넘길 마지막 몇 줄
      const keep = AppConfig.captionContextLines;
      context = pairs.length > keep ? pairs.sublist(pairs.length - keep) : pairs;
    }
    setStatus('완료! 총 ${_lines.length}줄 ($range 구간, 유튜브 자막을 번역했어요)');
  }

  /// 방법 2: 자막이 없을 때 — Gemini 가 영상을 구간별로 직접 보고 번역
  /// [knownLength]: 영상 길이를 알고 있는지 (모르면 말이 끊기는 곳을 영상 끝으로 봅니다)
  Future<void> _translateDirect(
    int job,
    String videoId,
    Direction dir,
    String title,
    ClipRange range, {
    required bool knownLength,
  }) async {
    final url = canonicalYoutubeUrl(videoId);
    const step = AppConfig.youtubeSegment;

    for (var start = range.start; start < range.end; start += step) {
      final end = start + step > range.end ? range.end : start + step;
      setStatus(
        '자막이 없어서 Gemini가 영상을 직접 보고 번역해요.\n'
        '${formatTimeCode(start)} ~ ${formatTimeCode(end)} 구간 처리 중... (구간마다 1~2분 걸릴 수 있어요)',
      );
      final context = _lines.length > 8 ? _lines.sublist(_lines.length - 8) : List<SubLine>.of(_lines);

      List<SubLine> part;
      try {
        part = await widget.agent.translateYoutubeSegment(
          url,
          dir,
          start: start,
          end: end,
          title: title,
          contextBefore: context,
        );
      } on AppException {
        // 영상 길이를 모르는 채로 끝을 넘어간 경우: 앞 구간까지의 결과로 마무리합니다.
        if (!knownLength && _lines.isNotEmpty) {
          break;
        }
        if (start > range.start) {
          rethrow;
        }
        // 첫 구간부터 실패: 구간 자르기가 안 되는 경우일 수 있으니,
        // 영상 전체를 넘기고 "이 구간만 옮겨 달라"고 글로 지시해서 한 번 더 시도합니다.
        setStatus('구간을 자르지 않고 영상 전체에서 $range 부분만 번역해 볼게요... (몇 분 걸릴 수 있어요)');
        part = await widget.agent.translateYoutubeSegment(
          url,
          dir,
          start: range.start,
          end: range.end,
          clip: false,
          title: title,
        );
        if (!mounted || job != _job) return;
        setState(() {
          _lines.addAll(part);
          _lines.sort((a, b) => a.start.compareTo(b.start));
        });
        break;
      }
      if (!mounted || job != _job) return;
      if (part.isEmpty && !knownLength && start > range.start) {
        break; // 더 이상 말이 없음 = 영상이 끝난 것으로 봅니다
      }
      setState(() {
        _lines.addAll(part);
        _lines.sort((a, b) => a.start.compareTo(b.start));
      });
    }
    if (_lines.isEmpty) {
      throw AppException('영상의 $range 구간에서 번역할 말소리나 자막을 찾지 못했어요.');
    }
    setStatus('완료! 총 ${_lines.length}줄 ($range 구간, Gemini가 영상을 직접 보고 번역했어요)');
  }

  void _stop() {
    _job++;
    cancelRun();
    setStatus('번역을 멈췄어요. (여기까지의 결과는 그대로 볼 수 있어요)');
  }

  Future<void> _speak(String text) async {
    final problem = await widget.tts.speak(text, localeForText(text, _locale));
    if (problem != null && mounted) {
      toast(problem);
    }
  }

  // ---------------------------------------------------------------------------
  // 화면
  // ---------------------------------------------------------------------------

  Widget _timeField(TextEditingController controller, String label, String hint) {
    return TextField(
      controller: controller,
      keyboardType: TextInputType.datetime, // 숫자와 ":" 가 있는 키보드
      enabled: !loading,
      decoration: InputDecoration(
        isDense: true,
        border: const OutlineInputBorder(),
        labelText: label,
        hintText: hint,
        suffixIcon: IconButton(
          tooltip: '지금 재생 위치 넣기',
          icon: const Icon(Icons.my_location, size: 20),
          onPressed: loading || _player == null ? null : () => _fillFromPlayer(controller),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ScriptSize>(
      valueListenable: scriptSizeSetting,
      builder: (context, scriptSize, _) => _buildBody(context, scriptSize),
    );
  }

  Widget _buildBody(BuildContext context, ScriptSize scriptSize) {
    final player = _player;
    final now = (_current >= 0 && _current < _lines.length) ? _lines[_current] : null;
    final minutes = AppConfig.youtubeMaxLength.inMinutes;
    final range = _range;

    return LayoutBuilder(
      builder: (context, box) {
        // 플레이어 높이: 화면 너비의 16:9, 단 화면 높이의 45%를 넘지 않게
        var playerHeight = box.maxWidth * 9 / 16;
        final cap = box.maxHeight * 0.45;
        if (playerHeight > cap) {
          playerHeight = cap;
        }
        if (playerHeight < 120) {
          playerHeight = 120;
        }
        final scriptHeight = fitScriptHeight(
          size: scriptSize,
          available: box.maxHeight,
          otherHeaderHeight: playerHeight + NowSubtitleBox.height,
        );

        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              sliver: SliverList(
                delegate: SliverChildListDelegate([
                  TextField(
                    controller: _urlController,
                    keyboardType: TextInputType.url,
                    onChanged: _onUrlChanged,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      hintText: 'https://www.youtube.com/watch?v=...',
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _timeField(_fromController, '시작', '0:00:00')),
                      const Padding(
                        padding: EdgeInsets.fromLTRB(6, 16, 6, 0),
                        child: Text('~'),
                      ),
                      Expanded(child: _timeField(_toController, '끝', '자동 (+$minutes분)')),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                    child: Text(
                      range == null
                          ? '시작 위치부터 최대 $minutes분을 번역해요. 시작을 비우면 0:00:00, '
                              '주소에 t= 가 있으면 그 위치가 들어가요. 칸 옆 버튼 = 영상의 지금 재생 위치'
                          : '번역 구간: $range (${formatTimeCode(range.length)})',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (loading)
                    OutlinedButton.icon(
                      onPressed: _stop,
                      icon: const Icon(Icons.stop),
                      label: const Text('번역 멈추기'),
                    )
                  else
                    FilledButton.icon(
                      onPressed: _start,
                      icon: const Icon(Icons.play_circle),
                      label: const Text('유튜브 번역 시작'),
                    ),
                  const SizedBox(height: 8),
                  ...buildProgress(),
                ]),
              ),
            ),
            if (player != null)
              SliverPersistentHeader(
                pinned: true,
                delegate: PinnedHeader(
                  height: playerHeight + NowSubtitleBox.height + scriptHeight,
                  child: Column(
                    children: [
                      Container(
                        height: playerHeight,
                        color: Colors.black,
                        alignment: Alignment.center,
                        child: YoutubePlayer(
                          controller: player,
                          aspectRatio: 16 / 9,
                          enableFullScreenOnVerticalDrag: false,
                        ),
                      ),
                      NowSubtitleBox(
                        translation: now?.translation ?? '',
                        original: now?.original ?? '',
                        hint: _lines.isEmpty ? '번역이 준비되면 여기에 자막이 나와요' : '영상을 재생하면 자막이 따라 나와요',
                      ),
                      ScriptPanel(
                        entries: [
                          for (final l in _lines) ScriptEntry(at: l.start, source: l.original, translation: l.translation),
                        ],
                        height: scriptHeight,
                        current: _current,
                        followLast: false,
                        onTap: (i) {
                          if (i >= 0 && i < _lines.length) {
                            _seekTo(_lines[i]);
                          }
                        },
                        emptyText: '번역된 자막이 여기에 쌓여요. 줄을 누르면 그 시각으로 이동해요',
                      ),
                    ],
                  ),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final line = _lines[index];
                    return CaptionTile(
                      line: line,
                      highlight: index == _current,
                      onTap: player == null ? null : () => _seekTo(line),
                      onSpeak: () => _speak(line.translation),
                    );
                  },
                  childCount: _lines.length,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
