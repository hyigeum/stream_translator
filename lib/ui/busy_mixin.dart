// busy_mixin.dart — 탭 화면들이 같이 쓰는 "오래 걸리는 작업" 도우미.
//   로딩 표시 → 작업 실행 → 오류가 나면 화면에 친절한 문구로 표시

import 'package:flutter/material.dart';

import '../core/app_exception.dart';

mixin BusyMixin<T extends StatefulWidget> on State<T> {
  bool loading = false;
  String status = '';
  String? error;

  void toast(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  void setStatus(String text) {
    if (mounted) {
      setState(() => status = text);
    }
  }

  /// run() 을 부른 횟수. 예전 작업이 뒤늦게 끝나도 새 작업의 표시를 건드리지 않게 하는 데 씁니다.
  int _runs = 0;

  /// 오래 걸리는 작업을 안전하게 실행합니다.
  Future<void> run(Future<void> Function() job) async {
    final id = ++_runs;
    setState(() {
      loading = true;
      error = null;
      status = '';
    });
    try {
      await job();
    } on AppException catch (e) {
      if (mounted && id == _runs) {
        setState(() => error = e.message);
      }
    } catch (e) {
      if (mounted && id == _runs) {
        setState(() => error = '예상하지 못한 오류가 났어요: $e');
      }
    } finally {
      if (mounted && id == _runs) {
        setState(() => loading = false);
      }
    }
  }

  /// 진행 중인 작업의 "로딩 표시"를 끕니다. (작업 자체를 멈추는 건 각 화면이 따로 처리)
  void cancelRun() {
    _runs++;
    if (mounted) {
      setState(() => loading = false);
    }
  }

  /// 진행 막대 + 안내 글 + 오류 카드 (탭 화면에 그대로 끼워 넣어 씁니다)
  List<Widget> buildProgress() {
    return [
      if (loading) ...[
        const LinearProgressIndicator(),
        const SizedBox(height: 8),
      ],
      if (status.isNotEmpty) ...[
        Text(status),
        const SizedBox(height: 8),
      ],
      if (error != null)
        Card(
          color: Theme.of(context).colorScheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: SelectableText(error!),
          ),
        ),
    ];
  }
}
