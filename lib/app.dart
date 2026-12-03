// app.dart — 앱 전체의 제목, 테마(색상), 첫 화면을 정합니다.

import 'package:flutter/material.dart';

import 'ui/home_page.dart';

class TranslatorApp extends StatelessWidget {
  const TranslatorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '한일 번역 에이전트',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.indigo),
      home: const HomePage(),
    );
  }
}
