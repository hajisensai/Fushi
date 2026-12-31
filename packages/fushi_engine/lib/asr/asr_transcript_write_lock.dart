/// 一份语音转录稿（`transcript.srt` 与逐字时间）的写方互斥。写它的有三方：弹层的「AI 校对」、
/// 「还原原稿」，外部 AI 的逐行写回与撤销。三方都经引擎里的文件级函数，锁就在那些函数里取，
/// 调用方拿不到绕过它的写法。
///
/// 按稿子的路径各一把，先到先写。「AI 校对」要跑几分钟、写下的是开跑时那份稿改出来的
/// 整份：它排上之后外部 AI 的读写直接拒绝（[AsrTranscriptBusy]），不排在后面等，也不会
/// 先写进去再被它整份盖掉。
library;

import 'dart:async';

import 'package:path/path.dart' as p;

/// 这份稿正在 AI 校对，结束之前不能读来改、也不能写。
class AsrTranscriptBusy implements Exception {
  const AsrTranscriptBusy();

  @override
  String toString() => 'AsrTranscriptBusy';
}

class _Lane {
  Future<void> tail = Future<void>.value();
  int users = 0;
  int proofreading = 0;
}

abstract final class AsrTranscriptWriteLock {
  static final Map<String, _Lane> _lanes = <String, _Lane>{};

  static String _keyOf(String srtPath) => p.canonicalize(srtPath);

  /// [srtPath] 正在（或已经排上）AI 校对。
  static bool isProofreading(String srtPath) =>
      (_lanes[_keyOf(srtPath)]?.proofreading ?? 0) > 0;

  /// 轮到自己时执行 [body]；不可重入。[proofreading] = 这一段是 AI 校对。
  static Future<T> run<T>(
    String srtPath,
    Future<T> Function() body, {
    bool proofreading = false,
  }) async {
    final String key = _keyOf(srtPath);
    final _Lane lane = _lanes[key] ??= _Lane();
    final Future<void> previous = lane.tail;
    final Completer<void> done = Completer<void>();
    lane.tail = done.future;
    lane.users++;
    if (proofreading) lane.proofreading++;
    try {
      await previous;
      return await body();
    } finally {
      if (proofreading) lane.proofreading--;
      if (--lane.users == 0) _lanes.remove(key);
      done.complete();
    }
  }
}
