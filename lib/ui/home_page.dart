// home_page.dart — 메인 화면. 위에는 번역 방향, 아래에는 탭 4개(텍스트 / 사진·영상 / 유튜브 / 실시간).
// 실제 기능은 ui/tabs/ 안의 탭 화면들이 맡고, 여기서는 탭을 바꿔 끼우기만 합니다.

import 'package:flutter/material.dart';

import '../models/direction.dart';
import '../services/ai_agent.dart';
import '../services/tts_service.dart';
import '../services/youtube_service.dart';
import 'tabs/live_tab.dart';
import 'tabs/media_tab.dart';
import 'tabs/text_tab.dart';
import 'tabs/youtube_tab.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final AiAgent _agent = AiAgent();
  final YoutubeService _youtube = YoutubeService();
  final TtsService _tts = TtsService();

  Direction _dir = Direction.koToJa;
  int _tab = 0;

  @override
  void dispose() {
    _tts.stop();
    _agent.dispose();
    _youtube.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('한 ↔ 일 번역 에이전트'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(48),
          child: _buildDirectionBar(),
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (!_agent.hasApiKey) _buildKeyWarning(),
            Expanded(
              // IndexedStack: 탭을 바꿔도 다른 탭의 결과(번역, 영상 위치)가 사라지지 않아요.
              child: IndexedStack(
                index: _tab,
                children: [
                  TextTab(agent: _agent, tts: _tts, direction: _dir),
                  MediaTab(agent: _agent, tts: _tts, direction: _dir),
                  YoutubeTab(
                    agent: _agent,
                    youtube: _youtube,
                    tts: _tts,
                    direction: _dir,
                    active: _tab == 2,
                  ),
                  LiveTab(
                    agent: _agent,
                    youtube: _youtube,
                    tts: _tts,
                    direction: _dir,
                    active: _tab == 3,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (index) {
          FocusScope.of(context).unfocus();
          setState(() => _tab = index);
        },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.keyboard), label: '텍스트'),
          NavigationDestination(icon: Icon(Icons.image), label: '사진/영상'),
          NavigationDestination(icon: Icon(Icons.smart_display), label: '유튜브'),
          NavigationDestination(icon: Icon(Icons.sensors), label: '실시간'),
        ],
      ),
    );
  }

  Widget _buildKeyWarning() {
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      color: Theme.of(context).colorScheme.tertiaryContainer,
      child: const Padding(
        padding: EdgeInsets.all(12),
        child: Text(
          'API 키가 없어요. 아래처럼 실행해야 번역이 동작해요.\n'
          'flutter run --dart-define-from-file=env.json',
        ),
      ),
    );
  }

  Widget _buildDirectionBar() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Chip(label: Text(_dir.sourceName)),
        IconButton(
          tooltip: '번역 방향 바꾸기',
          icon: const Icon(Icons.swap_horiz),
          onPressed: () => setState(() => _dir = _dir.flipped),
        ),
        Chip(label: Text(_dir.targetName)),
      ],
    );
  }
}
