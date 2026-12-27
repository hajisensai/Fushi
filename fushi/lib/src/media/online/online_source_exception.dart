/// 在线内容取数失败的结构化异常（带稳定错误码），以及「源站要求浏览器验证」这一型。
///
/// 扩展宿主、阅读器取页、下载服务与互联 / Kavita 直读都抛 / 认这两个类型；它们不依赖任何
/// 扩展运行时，所以住在公共层。
library;

class MihonRuntimeException implements Exception {
  const MihonRuntimeException(
    this.code,
    this.message, {
    this.cause,
    this.details,
  });

  final String code;
  final String message;
  final Object? cause;

  /// 原生侧回传的完整堆栈（`PlatformException.details`）。
  ///
  /// 不进 [toString]：它会被直接渲染到页面上，几 KB 堆栈堆到
  /// 屏幕上反而把真正可操作的 [message] 顶掉。堆栈只走诊断对话框
  /// 和日志（见 [diagnostics]）。
  final String? details;

  /// 诊断通道（可复制对话框 / 日志）用的全文。
  String get diagnostics {
    final String? stack = details;
    if (stack == null || stack.isEmpty) return toString();
    return '${toString()}\n\n$stack';
  }

  @override
  String toString() => 'MihonRuntimeException($code): $message';
}

class MihonCloudflareChallengeException extends MihonRuntimeException {
  const MihonCloudflareChallengeException(
    this.url, {
    this.userAgent,
    super.cause,
    super.details,
  }) : super(
         'CLOUDFLARE_CHALLENGE_REQUIRED',
         'Source requires browser verification',
       );

  final Uri url;
  final String? userAgent;
}
