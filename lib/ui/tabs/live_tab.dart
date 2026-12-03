// live_tab.dart — "실시간" 탭: 방송을 틀어 놓으면 번역 자막이 타이핑되듯 나옵니다.
//
// 소리를 받는 방법 (주소에 따라 자동으로 정해져요)
//   - 유튜브 방송 주소 : 유튜브가 허용한 플레이어로 방송을 재생하고, 앱은 폰 "마이크"로 그 소리를 듣습니다.
//   - .m3u8 재생목록 주소 : 공개된 HLS 스트림에서 소리 조각을 직접 받아 옵니다.
//
// 동작 순서 (계속 반복):
//   소리를 약 8초씩 모음 → 직전 자막·끝나지 않은 문장과 함께 Gemini 에 보냄 → 번역 자막을 한 줄씩 타이핑
//
// 그래서 자막은 실제 방송보다 10~15초쯤 늦게 나옵니다. (모으는 시간 + 번역 시간)
// 더 빠르게/더 매끄럽게 조절하려면 lib/core/app_config.dart 의 liveChunkSeconds 를 바꾸세요.
//
// [9차] 말이 빠를 때 자막이 읽기도 전에 넘어가던 문제
//   - 지금 자막 상자 아래에 "스크립트 란"(접기/작게/크게)을 두어, 들어온 자막을 바로 차례로 쌓아 보여 줍니다.
//     (타이핑 차례를 기다리는 줄도 스크립트에는 먼저 나와요)
//   - 한 줄을 다 쓴 뒤 글 길이에 맞춰 잠깐 붙잡아 두고 다음 줄로 넘어갑니다. 밀린 줄이 많을 때만 짧게 줄여요.

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../../core/app_config.dart';
import '../../core/app_exception.dart';
import '../../core/lang_detect.dart';
import '../../core/youtube_url.dart';
import '../../models/direction.dart';
import '../../models/live_models.dart';
import '../../models/sub_line.dart';
import '../../services/ai_agent.dart';
import '../../services/live_audio_source.dart';
import '../../services/live_session.dart';
import '../../services/mic_audio_source.dart';
import '../../services/pcm_mic.dart';
import '../../services/tts_service.dart';
import '../../services/youtube_service.dart';
import '../busy_mixin.dart';
import '../widgets/caption_tile.dart';
import '../widgets/pinned_header.dart';
import '../widgets/script_panel.dart';
import '../widgets/typewriter_text.dart';

class LiveTab extends StatefulWidget {
  const LiveTab({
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

  /// 지금 이 탭이 화면에 보이는지 (다른 탭으로 가면 영상 소리만 멈추고, 번역은 계속합니다)
  final bool active;

  @override
  State<LiveTab> createState() => _LiveTabState();
}

class _LiveTabState extends State<LiveTab> with BusyMixin {
  static const double _nowBoxHeight = 132;

  final TextEditingController _urlController = TextEditingController();

  YoutubePlayerController? _player;
  bool _showPlayer = false;

  /// 지금 방송을 "마이크로 듣는 중"인지 (그러면 영상 소리를 끄면 안 돼요)
  bool _micMode = false;
  LiveSession? _session;
  String _locale = 'ja-JP';

  /// 타이핑이 끝난 자막들 (최신이 맨 앞)
  final List<LivePair> _done = [];

  /// [9차] 스크립트 란에 보여 줄 모든 자막 (들어온 순서대로, 타이핑 차례를 기다리는 줄도 포함)
  final List<ScriptEntry> _script = [];

  /// 아직 화면에 나오지 않은 자막들 (차례를 기다리는 줄)
  final Queue<LivePair> _waiting = Queue<LivePair>();

  /// 지금 타이핑 중인 자막
  LivePair? _typing;
  int _typingId = 0;

  /// 시작 버튼을 누를 때마다 1씩 올립니다 (몇 번째 방송인지).
  int _runNumber = 0;

  /// 한 번이라도 시작했는지 (그때부터 플레이어·자막 상자를 보여 줍니다)
  bool _started = false;

  @override
  void didUpdateWidget(LiveTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active && !_micMode) {
      _quiet(_player?.pauseVideo());
    }
  }

  @override
  void dispose() {
    _session?.stop();
    _quiet(_player?.close());
    _urlController.dispose();
    super.dispose();
  }

  void _quiet(Future<void>? future) {
    if (future != null) {
      unawaited(future.catchError((Object _) {}));
    }
  }

  // ---------------------------------------------------------------------------
  // 시작 / 정지
  // ---------------------------------------------------------------------------

  Future<void> _start() async {
    final input = _urlController.text.trim();
    if (input.isEmpty) {
      toast('방송 주소를 붙여넣어 주세요.');
      return;
    }
    final isPlaylist = input.contains('.m3u8');
    final videoId = isPlaylist ? null : extractVideoId(input);
    if (!isPlaylist && videoId == null) {
      toast('유튜브 방송 주소(또는 .m3u8 재생목록 주소)를 넣어 주세요.');
      return;
    }
    FocusScope.of(context).unfocus();
    final dir = widget.direction;

    _session?.stop();
    final runNo = ++_runNumber;
    setState(() {
      _started = true;
      _done.clear();
      _script.clear();
      _waiting.clear();
      _typing = null;
      _locale = dir.targetLocale;
      _showPlayer = videoId != null;
      _micMode = videoId != null;
      if (videoId != null) {
        _playVideo(videoId);
      } else {
        _quiet(_player?.pauseVideo());
      }
    });

    await run(() async {
      // 마이크 공급원이 보내는 안내(조용해서 건너뜀 등)를 세션의 "모으는 중" 글 아래에 붙이기 위한 연결 고리
      LiveSession? sessionRef;
      LiveSoundSource source;
      var title = '';
      var startStatus = '방송에 연결하는 중...';
      if (videoId != null) {
        // 유튜브 방송: 소리는 유튜브가 허용한 플레이어로 재생되고, 앱은 폰 마이크로 그 소리를 "듣습니다".
        // (유튜브의 비공개 주소를 건드리지 않아요.) 제목은 문맥용이라 3초 안에 못 가져오면 없이 진행합니다.
        final info = await widget.youtube.fetchInfo(videoId).timeout(
              const Duration(seconds: 3),
              onTimeout: () => null,
            );
        title = info?.title ?? '';
        source = MicAudioSource(
          mic: RecordPcmMic(),
          onNote: (text) {
            if (runNo == _runNumber) {
              final current = sessionRef;
              if (current != null) {
                current.note(text);
              } else {
                setStatus(text);
              }
            }
          },
        );
        startStatus = '마이크를 켜는 중... (허용 팝업이 뜨면 "앱 사용 중에만 허용"을 눌러 주세요)';
      } else {
        final parsed = Uri.tryParse(input);
        if (parsed == null || !parsed.hasScheme) {
          throw const AppException('주소 형식이 올바르지 않아요.');
        }
        source = LiveAudioSource(
          playlistUri: parsed,
          primeSeconds: AppConfig.liveChunkSeconds,
          maxBufferSeconds: AppConfig.liveMaxBacklogSeconds,
        );
      }
      if (!mounted) {
        source.stop();
        return;
      }

      final session = LiveSession(
        agent: widget.agent,
        source: source,
        startStatus: startStatus,
        direction: dir,
        title: title,
        // 예전 방송의 자막·알림이 뒤늦게 와도 무시하도록 "몇 번째 방송인지"를 확인합니다.
        onLine: (line) {
          if (runNo == _runNumber) {
            _onLine(line);
          }
        },
        onStatus: (text) {
          if (runNo == _runNumber) {
            setStatus(text);
          }
        },
      );
      sessionRef = session;
      _session = session;
      try {
        await session.run();
      } finally {
        session.stop();
      }
    });
  }

  void _stop() {
    _session?.stop();
    _session = null;
    _runNumber++;
    cancelRun();
    setStatus('정지했어요.');
  }

  void _playVideo(String videoId) {
    final existing = _player;
    if (existing != null) {
      _quiet(existing.loadVideoById(videoId: videoId));
      return;
    }
    _player = YoutubePlayerController.fromVideoId(
      videoId: videoId,
      autoPlay: true,
      params: const YoutubePlayerParams(
        showFullscreenButton: true,
        enableCaption: false,
        strictRelatedVideos: true,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 타이핑: 자막을 한 줄씩 차례로 보여 줍니다
  // ---------------------------------------------------------------------------

  void _onLine(LivePair line) {
    if (!mounted) {
      return;
    }
    setState(() {
      _script.add(ScriptEntry(at: line.at, source: line.source, translation: line.translation));
    });
    _waiting.add(line);
    _typeNext();
  }

  void _typeNext() {
    if (_typing != null || _waiting.isEmpty || !mounted) {
      return;
    }
    setState(() {
      _typing = _waiting.removeFirst();
      _typingId++;
    });
  }

  void _onTyped() {
    final finished = _typing;
    if (finished == null || !mounted) {
      return;
    }
    final id = _typingId;
    // [9차] 다 쓴 줄을 읽을 시간만큼 붙잡아 둔 뒤 다음 줄로 넘어갑니다. (예전에는 밀린 줄이 있으면 바로 넘어가서
    // 말이 빠르면 읽기도 전에 사라졌어요. 놓친 줄은 스크립트 란에서 다시 볼 수 있어요)
    final hold = holdTimeFor(finished.translation, waiting: _waiting.length);
    Future<void>.delayed(hold, () {
      if (!mounted || id != _typingId || !identical(_typing, finished)) {
        return; // 그사이 새로 시작했거나 정지함
      }
      setState(() {
        _done.insert(0, finished);
        _typing = null;
      });
      _typeNext();
    });
  }

  Future<void> _speak(String text) async {
    // 말한 언어에 따라 번역 언어가 정해지므로(일본어 방송 → 한국어), 번역문 글자를 보고 읽을 목소리를 고릅니다.
    final problem = await widget.tts.speak(text, localeForText(text, _locale));
    if (problem != null && mounted) {
      toast(problem);
    }
  }

  // ---------------------------------------------------------------------------
  // 화면
  // ---------------------------------------------------------------------------

  /// 위에 원문, 그 밑에 번역 자막 (번역은 타이핑되듯 나타남)
  Widget _nowBox(BuildContext context) {
    final theme = Theme.of(context);
    final typing = _typing;
    final latest = typing ?? (_done.isNotEmpty ? _done.first : null);
    final originalStyle = theme.textTheme.bodyMedium?.copyWith(color: Colors.white, height: 1.2);
    final subtitleStyle = theme.textTheme.titleMedium?.copyWith(
      color: subtitleColor,
      fontWeight: FontWeight.w600,
      height: 1.25,
    );

    if (latest == null) {
      return Container(
        height: _nowBoxHeight,
        width: double.infinity,
        color: Colors.black,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Text(
          loading ? '방송 소리를 듣고 있어요...' : '시작하면 여기에 원문과 번역 자막이 나와요',
          textAlign: TextAlign.center,
          style: theme.textTheme.titleSmall?.copyWith(color: Colors.white54),
        ),
      );
    }

    Widget translation;
    if (typing != null) {
      // 밀린 줄이 많을수록 빨리 타이핑해서 따라잡습니다. (너무 빨라 못 읽지 않게 최대 4배까지)
      final speed = AppConfig.typingCharsPerSecond * (1 + math.min(_waiting.length, 3));
      translation = TypewriterText(
        key: ValueKey<int>(_typingId),
        text: typing.translation,
        style: subtitleStyle,
        maxLines: 3,
        textAlign: TextAlign.center,
        charsPerSecond: speed,
        onDone: _onTyped,
      );
    } else {
      translation = Text(
        latest.translation,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: subtitleStyle,
      );
    }

    return Container(
      height: _nowBoxHeight,
      width: double.infinity,
      color: Colors.black,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // 위: 들은 원문 (바로 보여 줌)
          if (latest.source.isNotEmpty)
            Text(
              latest.source,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: originalStyle,
            ),
          if (latest.source.isNotEmpty) const SizedBox(height: 4),
          // 아래: 번역 자막
          Flexible(child: translation),
        ],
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
    final player = _showPlayer ? _player : null;
    final seconds = AppConfig.liveChunkSeconds.round();

    return LayoutBuilder(
      builder: (context, box) {
        var playerHeight = box.maxWidth * 9 / 16;
        final cap = box.maxHeight * 0.4;
        if (playerHeight > cap) {
          playerHeight = cap;
        }
        if (playerHeight < 120) {
          playerHeight = 120;
        }
        final aboveScript = (player != null ? playerHeight : 0.0) + _nowBoxHeight;
        final scriptHeight = fitScriptHeight(
          size: scriptSize,
          available: box.maxHeight,
          otherHeaderHeight: aboveScript,
        );
        final headerHeight = aboveScript + scriptHeight;

        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              sliver: SliverList(
                delegate: SliverChildListDelegate([
                  TextField(
                    controller: _urlController,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      hintText: '유튜브 방송 주소 (또는 .m3u8 재생목록 주소)',
                      helperText: '유튜브 방송은 폰 마이크로 소리를 들어요. 폰 볼륨을 올리고 이어폰·블루투스 스피커는 빼 주세요. '
                          '소리를 약 $seconds초씩 (말이 잠깐 쉬는 곳에서) 잘라 문맥과 함께 번역해서 방송보다 10~15초쯤 늦게 나와요. '
                          '말하는 언어를 알아서 판단해 반대 언어로 옮겨요(일본어 방송 → 한국어 자막).',
                      helperMaxLines: 5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (loading)
                    FilledButton.tonalIcon(
                      onPressed: _stop,
                      icon: const Icon(Icons.stop),
                      label: const Text('정지'),
                    )
                  else
                    FilledButton.icon(
                      onPressed: _start,
                      icon: const Icon(Icons.sensors),
                      label: const Text('실시간 번역 시작'),
                    ),
                  const SizedBox(height: 8),
                  ...buildProgress(),
                ]),
              ),
            ),
            if (_started)
              SliverPersistentHeader(
                pinned: true,
                delegate: PinnedHeader(
                  height: headerHeight,
                  child: Column(
                    children: [
                      if (player != null)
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
                      _nowBox(context),
                      ScriptPanel(
                        entries: _script,
                        height: scriptHeight,
                        emptyText: '번역된 말이 여기에 차례로 쌓여요. 놓친 자막은 여기서 다시 읽어요',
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
                    final line = _done[index];
                    return CaptionTile(
                      line: SubLine(
                        start: line.at ?? Duration.zero,
                        original: line.source,
                        translation: line.translation,
                      ),
                      showTime: line.at != null, // 듣기 시작한 뒤 몇 시 몇 분 몇 초쯤의 말인지
                      onSpeak: () => _speak(line.translation),
                    );
                  },
                  childCount: _done.length,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// [9차] 다 쓴 자막 한 줄을 화면에 붙잡아 둘 시간. 글이 길수록 길게, 밀린 줄이 많을수록 짧게.
Duration holdTimeFor(String text, {int waiting = 0}) {
  final chars = text.runes.length;
  var ms = chars / AppConfig.readingCharsPerSecond * 1000;
  ms = ms.clamp(
    AppConfig.minHoldTime.inMilliseconds.toDouble(),
    AppConfig.maxHoldTime.inMilliseconds.toDouble(),
  ).toDouble();
  if (waiting > 0) {
    // 밀린 줄이 있으면 따라잡아야 하니 줄여요. 그래도 최소 0.35초는 보여 줍니다.
    ms = math.max(350.0, ms / (1 + waiting));
  }
  return Duration(milliseconds: ms.round());
}
