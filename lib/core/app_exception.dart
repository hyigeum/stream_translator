/// 화면에 그대로 보여줘도 되는 "친절한 오류 메시지"를 담는 예외입니다.
///
/// 예) API 키가 없을 때, 파일이 너무 클 때, 인터넷이 끊겼을 때 ...
class AppException implements Exception {
  const AppException(this.message, {this.transient = false});

  final String message;

  /// 잠깐 뒤 다시 하면 될 가능성이 큰 오류인지 (서버 바쁨·한도 초과·응답 지연·연결 끊김)
  final bool transient;

  @override
  String toString() => message;
}
