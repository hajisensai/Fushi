/// 下载完成钩子：`auto_ocr` 为真的章下载完后自动起整卷 OCR（设计稿 2026-09-12 §4）。
///
/// 引擎解析、跳过规则与排队都在共用的后台排队口
/// [enqueueAutoMangaOcrTargets]（导入完成钩子走的是同一个），这里只负责把
/// 「刚下载完的一章」换成识别目标。
library;

import 'package:fushi/src/media/manga/download/manga_download_service.dart';
import 'package:fushi/src/media/manga/manga_ocr_job_stream.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/manga_auto_ocr.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';

// 事件流构造口已随唯一装配点 [mangaOcrBackgroundJob] 搬进 job_stream；这里转出
// 保持既有 import 不变。
export 'package:fushi/src/media/manga/manga_ocr_job_stream.dart'
    show MangaOcrEventsBuilder;

/// 为刚下载完的一章排一个整卷 OCR 任务。返回排上的任务；跳过返回 null。
///
/// 识别目录取**章目录**（含 `manga.json` + `images/`）而不是 `images/`
/// 本身：执行器按目录递归枚举页图并以相对路径写 url，从章目录起算得到的正是
/// `images/page-000001.jpg`，与下载服务写进章 `manga.json` 的 url 逐字一致；从
/// `images/` 起算会得到裸文件名，OCR 落盘后阅读器就对不上页了。已入库本地卷的
/// 整卷 OCR（`existingBook.extractDir`）走的也是这个约定。
Future<MangaOcrRunningJob?> runAutoMangaOcrForDownloadedChapter({
  required MangaDownloadedChapter chapter,
  required MangaOcrWizardEngines engines,
  required MangaOcrJobRegistry registry,
  required MangaOcrEnginePreference preference,
  required String? lensLanguage,
  MangaOcrEventsBuilder buildEvents = mangaOcrBackgroundEvents,
}) async {
  final List<Future<MangaOcrRunningJob?>>
  starts = await enqueueAutoMangaOcrTargets(
    targets: <MangaOcrTarget>[
      MangaOcrTarget(
        bookKey: chapter.bookKey,
        directory: chapter.chapterDirectory.path,
        mangaJsonPath: chapter.mangaJsonPath,
        title: chapter.chapterTitle.isEmpty
            ? chapter.title
            : '${chapter.title} ${chapter.chapterTitle}',
      ),
    ],
    engines: engines,
    registry: registry,
    preference: preference,
    lensLanguage: lensLanguage,
    logTag:
        'MangaDownloadAutoOcr.skip ${chapter.bookKey}/${chapter.chapterKey}',
    buildEvents: buildEvents,
  );
  return starts.isEmpty ? null : starts.single;
}
