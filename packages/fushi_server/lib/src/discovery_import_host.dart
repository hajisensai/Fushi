/// 服务端代下载的「按域入库」：非视频任务下载完成后，整包交给引擎的
/// `DiscoveryImportExecutor`（分类 → 需要时解压 → 各域导入原语），落进服务端
/// 自己的库，客户端经 `/api/library/books` / `/manga` / `/audiobooks` 消费。
///
/// 与 app 当 host 的差别只在域原语的装配：EPUB / 文本 / PDF / 漫画图包 / 有声书
/// 对齐与 app 共用引擎同一份（`discovery_engine_importers.dart`；PDF 经 `pdfium`
/// 钩子由 `initServerPdfium` 加载随包 PDFium）；游戏要 app 的游戏库，服务端没有——
/// 能力位不宣告 `game`。
library;

import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show kLearningLanguageCode;
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart'
    show DiscoveryImportOutcome;
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi_engine/media/discovery/import/discovery_archive_extractor.dart';
import 'package:fushi_engine/media/discovery/import/discovery_engine_importers.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_executor.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show VideoDownloadDiscoveryImporter;

/// 服务端能按域入库的发现域（`DiscoveryMediaKind.name`）。`game` 不在内：服务端
/// 没有游戏库（exe 登记只在 app 里有意义，也没有对端能消费的游戏端点）。
const Set<String> kServerDownloadDiscoveryKinds = <String>{
  'novel',
  'manga',
  'audiobook',
};

/// 服务端的域原语装配（游戏如实挡下；PDF 走引擎 `PdfImporter`，PDFium 由 `initServerPdfium` 初始化）。
DiscoveryDomainImporters buildServerDiscoveryImporters(FushiDatabase db) =>
    DiscoveryDomainImporters(
      importEpub: (String path) => importDiscoveryEpub(db, path),
      importText: (String path) => importDiscoveryText(db, path),
      importPdf: (String path) => importDiscoveryPdf(db, path),
      importAudiobook: (AlignAudiobookPlan plan) => importDiscoveryAudiobook(
        db: db,
        srtBookRepo: SrtBookRepository(db),
        audiobookRepo: AudiobookRepository(db),
        plan: plan,
      ),
      importSubtitleAudiobook: (SubtitleAudiobookPlan plan) =>
          importDiscoverySubtitleAudiobook(
            db: db,
            srtBookRepo: SrtBookRepository(db),
            plan: plan,
          ),
      // 服务端不自动转录（模型要显式 `fushi_server models pull`，转录排队也还没
      // 接）：只有音频的包与改前同一个原因码挡下。接 ASR 要补的几样见
      // docs/agent/server-parity-gaps.md（「Audiobooks with audio only」）。
      transcribeAudiobook: (TranscribeAudiobookPlan plan) async =>
          throw const DiscoveryImportBlockedException(
            DiscoveryImportBlocker.audiobookMissingSubtitle,
          ),
      importMangaArchive: (String path) =>
          importDiscoveryMangaArchive(db, path),
      // 「当漫画导入」只在 app 的下载里可选；PDF 转漫画的那一步也只在 app 里有。
      importMangaPdf: (String path) async =>
          unsupportedDiscoveryImporter('manga pdf', path),
      registerGameExes: (List<String> exePaths) async =>
          unsupportedDiscoveryImporter(
            'game',
            exePaths.isEmpty ? '' : exePaths.first,
          ),
    );

/// 管线的 `discoveryImporter` 端口。能力位之外的域（防御：旧行 / 手改 DB）在这里
/// 同样按 `unsupportedOnThisHost` 挡下，而不是交给执行器去碰没有的原语。
///
/// [extractor] 是测试缝；zip / 7z / rar 都由原生库解；加密包（服务端没有口令来源）报
/// `archivePasswordRequired`。
VideoDownloadDiscoveryImporter serverDiscoveryImporter(
  FushiDatabase db, {
  DiscoveryArchiveExtractor? extractor,
}) {
  final DiscoveryImportExecutor executor = DiscoveryImportExecutor(
    importers: buildServerDiscoveryImporters(db),
    extractor: extractor,
    subtitleLangCode: kLearningLanguageCode,
  );
  return (DiscoveryMediaKind kind, List<String> paths) async {
    if (!kServerDownloadDiscoveryKinds.contains(kind.name)) {
      throw DiscoveryImportBlockedException(
        DiscoveryImportBlocker.unsupportedOnThisHost,
        kind.name,
      );
    }
    final DiscoveryImportOutcome outcome = await executor.importPaths(
      kind,
      paths,
    );
    return outcome;
  };
}
