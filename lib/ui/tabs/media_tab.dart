// media_tab.dart — "사진/영상" 탭.
//  - 사진: 글 덩어리(간판·메뉴 한 줄·문단)별로 원문 → 번역 → 발음
//  - 영상: 말소리와 화면 글자를 시간표시가 붙은 자막 줄로
//
// 정확도를 위해: 사진은 고해상도로 보내고, 큰 영상은 화질을 줄이지 않고 "업로드 방식"으로 보냅니다.
// 8차(속도): 사진은 긴 변 2048px 로 줄여 보내고(올리는 시간↓), 모델의 생각 시간을 짧게(low),
//            한 모델이 75초 넘게 멈추면 다음 모델로 넘어갑니다. 기다리는 동안 몇 초째인지 보여 줘요.
//            번역 방향은 글자를 보고 자동으로(일본어 → 한국어, 한국어 → 일본어).

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/app_config.dart';
import '../../core/app_exception.dart';
import '../../core/lang_detect.dart';
import '../../models/direction.dart';
import '../../models/sub_line.dart';
import '../../models/translation_result.dart';
import '../../services/ai_agent.dart';
import '../../services/tts_service.dart';
import '../busy_mixin.dart';
import '../widgets/caption_tile.dart';
import '../widgets/result_card.dart';

class MediaTab extends StatefulWidget {
  const MediaTab({super.key, required this.agent, required this.tts, required this.direction});

  final AiAgent agent;
  final TtsService tts;
  final Direction direction;

  @override
  State<MediaTab> createState() => _MediaTabState();
}

class _MediaTabState extends State<MediaTab> with BusyMixin {
  final ImagePicker _picker = ImagePicker();
  TranslationResult? _result;
  List<SubLine> _lines = const [];
  String _locale = 'ja-JP';

  /// 기다리는 동안 "몇 초째"를 보여 주는 타이머
  Timer? _ticker;

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  /// [text] 옆에 걸린 시간(초)을 1초마다 붙여 보여 줍니다. 끝나면 [_stopTicker].
  void _startTicker(String text) {
    _ticker?.cancel();
    final watch = Stopwatch()..start();
    setStatus('$text (0초)');
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !loading) {
        _stopTicker();
        return;
      }
      setStatus('$text (${watch.elapsed.inSeconds}초)');
    });
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  String _mimeOf(XFile file, {required bool video}) {
    final fromPicker = file.mimeType;
    if (fromPicker != null && fromPicker.isNotEmpty) {
      // 아이폰 영상(.mov)은 Gemini 가 아는 이름으로 바꿔 줍니다.
      return fromPicker == 'video/quicktime' ? 'video/mov' : fromPicker;
    }
    final name = file.name.toLowerCase();
    if (name.endsWith('.png')) return 'image/png';
    if (name.endsWith('.webp')) return 'image/webp';
    if (name.endsWith('.heic')) return 'image/heic';
    if (name.endsWith('.jpg') || name.endsWith('.jpeg')) return 'image/jpeg';
    if (name.endsWith('.mov')) return 'video/mov';
    if (name.endsWith('.webm')) return 'video/webm';
    if (name.endsWith('.3gp')) return 'video/3gpp';
    if (name.endsWith('.mp4')) return 'video/mp4';
    return video ? 'video/mp4' : 'image/jpeg';
  }

  // ---------------------------------------------------------------------------
  // 사진
  // ---------------------------------------------------------------------------

  Future<void> _translateImage(ImageSource source) async {
    final XFile? file;
    try {
      // 긴 변 2048 · 화질 88: 작은 글씨도 충분히 읽히면서 파일이 3~4배 작아져 훨씬 빨리 올라가요.
      // (Gemini 는 어차피 사진을 줄여서 보기 때문에 3072 로 보내도 정확도는 거의 같고 시간만 더 걸렸어요)
      file = await _picker.pickImage(
        source: source,
        maxWidth: AppConfig.imageMaxSide,
        maxHeight: AppConfig.imageMaxSide,
        imageQuality: 88,
      );
    } catch (e) {
      toast('사진을 가져오지 못했어요: $e');
      return;
    }
    if (file == null) {
      return; // 선택 취소
    }
    final picked = file;
    final dir = widget.direction;

    await run(() async {
      setState(() {
        _result = null;
        _lines = const [];
      });
      _startTicker('사진 속 글자를 읽는 중...');
      final TranslationResult r;
      try {
        final bytes = await picked.readAsBytes();
        r = await widget.agent.translateImage(bytes, _mimeOf(picked, video: false), dir);
      } finally {
        _stopTicker();
      }
      if (!mounted) return;
      setState(() {
        _result = r;
        _locale = localeForText(r.translation, dir.targetLocale);
        status = '';
      });
    });
  }

  // ---------------------------------------------------------------------------
  // 영상
  // ---------------------------------------------------------------------------

  Future<void> _translateVideo() async {
    final XFile? file;
    try {
      file = await _picker.pickVideo(source: ImageSource.gallery);
    } catch (e) {
      toast('영상을 가져오지 못했어요: $e');
      return;
    }
    if (file == null) {
      return;
    }
    final picked = file;
    final dir = widget.direction;
    final mime = _mimeOf(picked, video: true);

    await run(() async {
      setState(() {
        _result = null;
        _lines = const [];
        status = '${picked.name} 준비 중...';
      });
      final size = await File(picked.path).length();
      if (size > AppConfig.maxUploadBytes) {
        final mb = (size / 1048576).toStringAsFixed(0);
        final limit = AppConfig.maxUploadBytes ~/ 1048576;
        throw AppException('영상이 너무 커요 (${mb}MB). ${limit}MB 이하의 영상을 골라 주세요.');
      }
      final bytes = await picked.readAsBytes();

      List<SubLine> lines;
      if (size <= AppConfig.maxInlineBytes) {
        _startTicker('영상을 보고 듣는 중...');
        try {
          lines = await widget.agent.translateVideoFile(dir, bytes: bytes, mimeType: mime);
        } finally {
          _stopTicker();
        }
      } else {
        // 큰 영상: 먼저 서버에 올린 뒤 번역 (화질을 줄이지 않아 글자·소리 인식이 정확해요)
        final uploaded = await widget.agent.uploadFile(
          bytes,
          mime,
          displayName: picked.name,
          onStatus: setStatus,
        );
        try {
          _startTicker('영상을 보고 듣는 중...');
          lines = await widget.agent.translateVideoFile(dir, uploaded: uploaded);
        } finally {
          _stopTicker();
          unawaited(widget.agent.deleteFile(uploaded)); // 지우기는 기다리지 않아요 (결과를 바로 보여 주기)
        }
      }
      if (!mounted) return;
      if (lines.isEmpty) {
        throw const AppException('영상에서 말소리나 글자를 찾지 못했어요.');
      }
      setState(() {
        _lines = lines;
        _locale = localeForText(lines.first.translation, dir.targetLocale);
        status = '완료! 총 ${lines.length}줄';
      });
    });
  }

  Future<void> _speak(String text) async {
    final problem = await widget.tts.speak(text, localeForText(text, _locale));
    if (problem != null && mounted) {
      toast(problem);
    }
  }

  @override
  Widget build(BuildContext context) {
    final limit = AppConfig.maxUploadBytes ~/ 1048576;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: loading ? null : () => _translateImage(ImageSource.gallery),
                icon: const Icon(Icons.photo_library),
                label: const Text('사진 고르기'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: loading ? null : () => _translateImage(ImageSource.camera),
                icon: const Icon(Icons.photo_camera),
                label: const Text('바로 찍기'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: loading ? null : _translateVideo,
          icon: const Icon(Icons.video_library),
          label: Text('갤러리에서 영상 고르기 (${limit}MB 이하)'),
        ),
        const SizedBox(height: 4),
        Text(
          '글자가 화면에 크게, 반듯하게, 밝게 찍힐수록 정확해요.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        ...buildProgress(),
        if (_result != null)
          ResultCard(
            result: _result!,
            onSpeak: () => _speak(_result!.translation),
          ),
        for (final line in _lines)
          CaptionTile(
            line: line,
            onSpeak: () => _speak(line.translation),
          ),
      ],
    );
  }
}
