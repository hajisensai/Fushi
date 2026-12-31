import 'dart:async';
import 'dart:isolate';

import 'package:fushi_core/fushi_core.dart' show spawnJobScopedIsolate;
import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart';
import 'package:fushi_isolate_reply/fushi_isolate_reply.dart';

/// 导入前预览：[content] 按 [rule] 会认出哪些标题，与转换时认的完全相同。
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
