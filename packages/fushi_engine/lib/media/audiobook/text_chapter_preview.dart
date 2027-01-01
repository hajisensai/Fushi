import 'dart:async';
import 'dart:isolate';

import 'package:fushi_core/fushi_core.dart' show spawnJobScopedIsolate;
import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart';
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';

/// 自定义章节正则在时限内没跑完。是输入本身的问题，原样重试没有用。
final class TextChapterPatternTooSlowException extends FormatException {
  TextChapterPatternTooSlowException(String pattern, Duration timeout)
    : super(
        '章节正则 ${timeout.inSeconds} 秒没跑完，在导入框里换一种写法 / '
        'The chapter pattern did not finish in ${timeout.inSeconds}s; '
        'pick another one in the import dialog',
        pattern,
      );
}

/// [content] 按 [rule] 会认出哪些标题。导入前预览用它；带自定义正则的转换
/// （`TextToEpub.convertTextInBackground`）也用它，两边认的完全相同。
///
/// 放在可以杀掉的后台 isolate 里跑：用户写的正则可能灾难性回溯，单次匹配停不下来，
/// 只能连 isolate 一起结束。超过 [timeout] 抛 [TimeoutException]；正则写错抛
/// [FormatException]。
Future<List<TextHeading>> previewTextHeadings(
  String content, {
  required TextChapterRule rule,
  Duration timeout = const Duration(seconds: 5),
}) async {
  final ReceivePort port = ReceivePort();
  Isolate? worker;
  try {
    worker = await spawnJobScopedIsolate(
      _previewWorker,
      (content, rule, port.sendPort),
      onError: port.sendPort,
      onExit: port.sendPort,
      debugName: 'previewTextHeadings',
    );
    final Object? message = await port.first.timeout(timeout);
    if (message is! IsolateSoleReply) {
      throw isolateDeath(message, 'chapter preview worker');
    }
    if (message.ok) return message.payload! as List<TextHeading>;
    final (Object error, StackTrace stack) = message.failure;
    Error.throwWithStackTrace(error, stack);
  } finally {
    worker?.kill(priority: Isolate.immediate);
    port.close();
  }
}

void _previewWorker((String, TextChapterRule, SendPort) request) {
  final (String content, TextChapterRule rule, SendPort port) = request;
  try {
    IsolateSoleReply.sendValue(
      port,
      detectTextHeadings(textBookLines(content), rule: rule),
    );
  } catch (error, stack) {
    IsolateSoleReply.sendError(port, error, stack);
  }
}
