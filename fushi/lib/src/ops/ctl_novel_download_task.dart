import 'dart:async';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';

import 'package:fushi/src/media/novel/online/lnreader_book_download.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/ops/ctl_online_support.dart';

/// CLI 发起的 LNReader 整本下载：与作品页下载对话框同一个 [LnReaderBookDownload.run]，
/// 只是没有对话框承载进度——登记进 [CtlOnlineTaskRegistry]，`source task` 查进度、
/// `source task <id> --cancel` 取消（章节之间的检查点，同对话框「取消」）。重名按
/// 程序化入库口径留副本（[DuplicatePolicy.suffix]，与「加入书架」的占位书一致）。
///
/// `source dl --kind novel` 与 AI 下载会话里确认的小说候选共用这一处。
CtlOnlineTask startCtlNovelDownloadTask({
  required LnReaderBookDownload download,
  required LnReaderInstalledPlugin plugin,
  required LnReaderNovel novel,
  required List<LnReaderChapter> chapters,
  required void Function() onShelfChanged,
  CtlOnlineTaskRegistry? registry,
}) {
  final CtlOnlineTaskRegistry tasks =
      registry ?? CtlOnlineTaskRegistry.instance;
  final CtlOnlineTask task = tasks.start(
    kind: OnlineSourceKind.novel.name,
    title: novel.name,
    total: chapters.length,
  );
  unawaited(() async {
    try {
      final OnlineShelfWrite<String> shelf =
          await captureOnlineShelfWrite<String>(
            download.database,
            () => download.run(
              plugin: plugin,
              novel: novel,
              chapters: chapters,
              policy: const DuplicatePolicy.suffix(),
              onProgress: (int done, int total) => task.done = done,
              isCancelled: () => task.cancelRequested,
            ),
            (String key) => key,
          );
      onShelfChanged();
      tasks.finish(
        task,
        status: 'done',
        resultKey: shelf.result,
        bookReceipt: shelf.receipt,
      );
    } on LnReaderDownloadCancelled {
      tasks.finish(task, status: 'cancelled');
    } on LnReaderChapterDownloadException catch (error) {
      tasks.finish(
        task,
        status: 'failed',
        error: '${error.chapter.name}: ${error.cause}',
      );
    } on Object catch (error) {
      tasks.finish(task, status: 'failed', error: '$error');
    }
  }());
  return task;
}
