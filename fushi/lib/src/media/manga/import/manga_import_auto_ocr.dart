/// 导入完成钩子：「导入后自动识别文字」开着时，新入库的漫画卷自动排整卷 OCR
/// （拍板 xermqKZnVP，设置项默认关）。
///
/// 触发源是引擎的入库事件 [MangaImportEvents]（所有导入入口共用的两个落库口各发
/// 一次），不是某个导入对话框：拖入、来源库扫描、ctl / CLI 导入的卷同样会被识别。
/// 识别目标的判据与书卡「识别文字」是同一个（[pendingMangaOcrTargets]）：自带
/// 文字层的卷（`.mokuro`、向导刚识别完的、有声漫画成品包）没有待识别内容，自然
/// 不排；在线作品的章节由下载完成钩子负责，这里也不会排到。
library;

import 'dart:async';

import 'package:fushi/src/media/manga/library/manga_book_ocr.dart';
import 'package:fushi/src/media/manga/manga_ocr_job_stream.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/manga_auto_ocr.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi_core/fushi_core.dart';

/// 为刚入库的 [bookKey] 排后台整卷 OCR，返回排上的任务数（书不在 / 不是漫画 /
/// 没有待识别内容 / 没有后台可用的引擎 → 0）。
Future<int> runAutoMangaOcrForImportedBook({
  required FushiDatabase database,
  required String bookKey,
  required MangaOcrWizardEngines engines,
  required MangaOcrJobRegistry registry,
  required MangaOcrEnginePreference preference,
  required String lensLanguage,
  MangaOcrEventsBuilder buildEvents = mangaOcrBackgroundEvents,
}) async {
  final EpubBookRow? row = await database.getEpubBook(bookKey);
  if (row == null || row.format != BookFormat.manga.dbValue) return 0;
  final List<MangaOcrTarget> targets = await pendingMangaOcrTargets(row);
  if (targets.isEmpty) return 0;
  final List<Future<MangaOcrRunningJob?>> starts =
      await enqueueAutoMangaOcrTargets(
        targets: targets,
        engines: engines,
        registry: registry,
        preference: preference,
        lensLanguage: lensLanguage,
        logTag: 'MangaImportAutoOcr.skip $bookKey',
        buildEvents: buildEvents,
      );
  // 启动 Future 不等：同书 / 全局名额排队可能要几分钟。
  for (final Future<MangaOcrRunningJob?> start in starts) {
    unawaited(start);
  }
  return starts.length;
}
