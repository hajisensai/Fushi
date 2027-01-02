import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_compute/fushi_compute.dart' show FfcImageFormat;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_content_restore.dart'
    show writeRestoredBookMetadata;
import 'package:fushi_engine/epub/book_content_restore.dart' as restore;
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/image_kernels.dart';
import 'package:fushi_engine/media/manga/import/image_size_probe.dart';
import 'package:fushi_engine/media/manga/manga_import_events.dart';
import 'package:fushi_engine/media/manga/manga_json_lock.dart';
import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:fushi_engine/media/manga/manga_volume_update.dart';
import 'package:fushi_engine/media/manga/mokuro_legacy_html.dart';
import 'package:fushi_engine/media/manga/manga_json_background.dart';
import 'package:fushi_engine/media/manga/manga_json_document.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/manga_ocr_folder_job.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi_engine/media/media_extensions.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/source_library/source_dismissals.dart'
    show recordBookImportSource;
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';

/// 页图来源目录归谁——决定页图是**拷**进书目录还是**移**进去。
enum MangaPageSource {
  /// 用户自己的目录（选中的页图文件夹、`.mokuro` 同级页图、来源库）：只读，逐页拷贝，
  /// 绝不动原文件。所有入口的默认值。
  borrowed,

  /// 调用方自己建的临时目录、导入完即整个删掉（压缩包解出的 staging、PDF 栅格化 /
  /// EPUB 铺页的暂存目录）：页图直接**移动**进书目录。同卷是一次 rename、不占额外
  /// 空间；跨卷（临时目录与书目录不在同一文件系统）才回退成「拷贝 + 删源」。
  ///
  /// 此前这些暂存目录也走拷贝：导入一个 4 GiB 的包，磁盘峰值是「原包 + 暂存 4 GiB +
  /// 书目录 4 GiB」，空间紧的平板会在拷贝中途写满。
  disposable,
}

/// BUG-5569：「就地重建」的目标——一本**已入库**漫画卷的主键与书目录。
///
/// 来源扫描发现一卷的书目录丢了（原件还在）时，把它交给导入入口（[MangaImporter]
/// 的 `rebuildInto`）：导入器照常校验 / 解压 / 备页，但不定书名、不插新行，而是把
/// 暂存目录原子换到 [extractDir] 上、只回写这一行的页数（封面指针失效时一并回写）。
/// bookKey / uid / 阅读进度 / 合集 / 标签全挂在原行上，原样保留。
class MangaRebuildTarget {
  const MangaRebuildTarget({
    required this.bookKey,
    required this.extractDir,
    this.kind = MangaRebuildKind.missingContent,
  });

  /// 原行主键。
  final String bookKey;

  /// 原行的书目录（`extract_dir` 列，绝对路径），重建后不变。
  final String extractDir;

  final MangaRebuildKind kind;
}

/// 为什么要就地重建（[MangaRebuildTarget.kind]）。
enum MangaRebuildKind {
  /// 书目录丢了，照原件补回来。
  missingContent,

  /// 内容还在，来源里的卷相对入库时记下的那份变了（反馈 deFNprtjZ6）：换成新版本，旧
  /// 版本上的 OCR 结果并进新页表，按页号记的位置迁到新页号（`manga_volume_update.dart`）。
  sourceChanged,

  /// 同 [sourceChanged]，但入库时没记下来源是什么样（升级前入库 / 按书名认领的行），
  /// 「变了」是与书里现有的页比出来的推断：新旧版本一页都对不上时不动这本书。
  sourceChangedUnrecorded,
}

/// 已知漫画页图扩展名（mokuro 惯例）＝漫画页图共享表（基集 + `.avif`）。
///
/// 与整卷 OCR 的白名单 `kMangaOcrImageExtensions`（manga_ocr_folder_job.dart）
/// 同源取共享表：导入这道关认的页图，OCR 那道关必须能扫（BUG-1121——两表曾各自
/// 手写漂移，bmp 漫画 OCR 静默缺页），守卫测试钉死两关口径一致。
const Set<String> kMangaImageExtensions = kMangaPageImageExtensions;

/// **载体分类**判据：[paths] 中至少有一个 `.mokuro` 文件，且其同级目录（含一层子目录）
/// 里有图片来源——即「这看起来是一卷 mokuro 漫画」，用于对话框即时禁用按钮 / 拖入分流。
///
/// **不是导入必定成功的保证**，也不该被当成保证使用：页图能不能对上取决于 `.mokuro` 里
/// 的 `img_path` 惯例（见 [resolveMokuroPageRoot]），而那要读并解析可能几 MB 的 JSON，
/// 不能塞进一个每帧都可能被调的同步判据里。真正的校验在 [MangaImporter.importFromMokuroPath]
/// 内：解析页图根 + 逐页校验，失败时给出指名道姓的可诊断错误。
///
/// BUG-1830 之前这里与导入器是**两套**判据（这里探一层子目录、导入器硬编码同级），
/// 于是卷子目录布局「门放行、执行必失败」。现在导入器认识两种惯例，门与执行不再打架；
/// 门保持宽松且**廉价**，是有意的分工，不是遗漏。
///
/// 纯判定（仅同步文件系统探测，无平台通道、无 async），便于单测与对话框即时禁用按钮。
bool mangaImportCanImport(List<String> paths) {
  for (final String path in paths) {
    // mokuro 旧版产物（`.html` + `_ocr/`）：页图就在同名卷目录里。
    if (isLegacyMokuroHtmlVolume(path)) {
      if (_dirHasMangaImage(Directory(legacyMokuroImageDir(path)))) return true;
      continue;
    }
    if (p.extension(path).toLowerCase() != '.mokuro') continue;
    final Directory parent = Directory(p.dirname(path));
    if (!parent.existsSync()) continue;
    for (final FileSystemEntity entity in parent.listSync()) {
      if (entity is File && _isMangaImageFile(entity.path)) return true;
      if (entity is Directory) {
        try {
          final bool hasImage = entity.listSync().any(
            (FileSystemEntity e) => e is File && _isMangaImageFile(e.path),
          );
          if (hasImage) return true;
        } catch (_) {
          // 无权限/瞬时 IO：跳过该子目录，继续探测其它来源。
        }
      }
    }
  }
  return false;
}

bool _dirHasMangaImage(Directory dir) {
  try {
    return listTreeSync(
      dir.path,
      followLinks: true,
    ).any((FileSystemEntity e) => e is File && _isMangaImageFile(e.path));
  } catch (_) {
    return false;
  }
}

bool _isMangaImageFile(String path) =>
    kMangaImageExtensions.contains(p.extension(path).toLowerCase());

/// 从 `.mokuro`（v0.2+）+ 同级图片导入一本漫画，落进 `EpubBooks` 表（`format='manga'`，
/// 第三种「书」），复用整套书架 / 进度 / 删除管线，而非另建平行表。
///
/// 落盘与 [EpubImporter] 同一套（BUG-4840）：页图与 `manga.json` 先备进书库根下本次
/// 导入独占的 `.tmp-*` 暂存目录，再在落位锁内「重取快照 → 挪进 `<bookKey>/` → 插行」。
/// 书目录在落位之前不存在于别人看得见的名字下，失败回滚只删本次自己建的东西。
///
/// 落库列映射（与 PDF 同语义）：
/// - `epubPath` = `manga.json`（书目录内页/框结构文件名，阅读器 `extractDir/epubPath` 还原）。
/// - `extractDir` = 书目录（`<fushi_books>/<bookKey>/`）。
/// - `coverPath` = 第一页页图的相对路径（`images/...`，书架封面复用同一解析）。
/// - `chapterCount` = 页数；`chaptersJson = '[]'`。
/// - `mangaReadingMode` = null（导入时留空 = 跟随阅读器按页图长宽比自动判定）。
/// 批导入的一卷已暂存漫画（[MangaImporter.stageFromImageFolder] /
/// [MangaImporter.stageFromMokuroPath] 产出）：
/// 已在锁外完成校验、拷页图与写 `manga.json` 到独占暂存目录 [stagedDir]，尚未落位到
/// 书库目录、也尚未写入数据库。提交由 [MangaImporter.commitStagedBatch] 统一在单事务内
/// 完成；若未提交即放弃，调用 [disposeStaging] 清理暂存目录。
class StagedMangaImport {
  StagedMangaImport._({
    required this.stagedDir,
    required this.pageCount,
    required this.coverRel,
    required this.proposedTitle,
    required this.sourceFilePath,
    required this.policy,
    required this.ocrOwner,
    this.sourceId,
    this.sourceMetadata,
  });

  final String stagedDir;
  final int pageCount;
  final String coverRel;
  final String proposedTitle;
  final String sourceFilePath;
  final DuplicatePolicy policy;
  final MangaImportOcrOwner ocrOwner;
  final int? sourceId;
  final String? sourceMetadata;

  /// 清理尚未提交的暂存目录（已提交并挪走时为空操作）。
  void disposeStaging() {
    try {
      final Directory d = Directory(stagedDir);
      if (d.existsSync()) d.deleteSync(recursive: true);
    } catch (_) {}
  }
}

/// [MangaImporter.commitStagedBatch] 对单卷暂存漫画的落库结局。
sealed class StagedMangaCommitOutcome {
  const StagedMangaCommitOutcome(this.item);

  final StagedMangaImport item;
}

/// 新导入或就地恢复成功。
class StagedMangaImported extends StagedMangaCommitOutcome {
  const StagedMangaImported({
    required StagedMangaImport item,
    required this.bookKey,
    required this.storedTitle,
    required this.importedAtMs,
    required this.restored,
  }) : super(item);

  final String bookKey;
  final String storedTitle;
  final int importedAtMs;
  final bool restored;
}

/// 按 [DuplicatePolicy.skip] 跳过重复卷（暂存目录已清理）。
class StagedMangaSkippedDuplicate extends StagedMangaCommitOutcome {
  const StagedMangaSkippedDuplicate({
    required StagedMangaImport item,
    required this.existingTitle,
  }) : super(item);

  final String existingTitle;
}

class MangaImporter {
  MangaImporter._();

  /// Import a folder of naturally sorted page images as an immediately
  /// readable manga. OCR blocks start empty and can be filled by any whole
  /// volume engine later; an OCR failure therefore never removes the book.
  ///
  /// [sourceMetadata] 原样写进书行的 `sourceMetadata`。纯图 EPUB 卷经这里落库时由
  /// [MangaArchiveImporter.importArchive] 传 OPF 系列描述符（`encodeEpubSeriesMetadata`）：
  /// 页图拷出来后原 EPUB 不在书目录里，存量回填读不到 OPF，导入这一刻是唯一能留下
  /// 系列声明的时机（iycDWb7ys6：分卷名里没有系列线索时靠它归合集）。
  ///
  /// [ocrOwner]：这一卷的整卷文字识别归谁，随入库事件带给订阅者。导入之后要自己
  /// 识别这一卷、或用户明确选了「不识别」的调用方传 [MangaImportOcrOwner.importer]
  /// （否则「导入后自动识别文字」会再排一份同书识别）。带文字层的入口
  /// （`.mokuro` / `manga.json`）没有这个参数：它们落库时识别已经做完了。
  static Future<String> importFromImageFolder({
    required FushiDatabase db,
    required String imageDirPath,
    String? title,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    void Function(int done, int total)? onProgress,
    int? sourceId,
    String? sourceMetadata,
    MangaPageSource pageSource = MangaPageSource.borrowed,
    MangaRebuildTarget? rebuildInto,
    MangaImportOcrOwner ocrOwner = MangaImportOcrOwner.subscribers,
  }) async {
    final Directory root = Directory(imageDirPath);
    final String proposedTitle = title?.trim().isNotEmpty == true
        ? title!.trim()
        : (p.basename(root.path).isEmpty ? 'manga' : p.basename(root.path));
    // 跳过策略在逐页读尺寸之前判重（manga-10）：重导一个大半已入库的文件夹时，
    // 已有的卷不再把每页读一遍才被跳过。目录不在时照旧报「not found」。
    // 就地重建（[rebuildInto]）不判重：标题本来就是库里那一行的。
    if (rebuildInto == null && root.existsSync()) {
      await precheckSkippedDuplicate(
        db: db,
        proposedTitle: proposedTitle,
        policy: policy,
      );
    }
    final MokuroPayload payload = await payloadFromImageFolder(root);
    return recordBookImportSource(
      db,
      path: imageDirPath,
      bookKey: await _copyAndInsert(
        db: db,
        srcDir: root,
        payload: payload,
        proposedTitle: proposedTitle,
        policy: policy,
        onProgress: onProgress,
        sourceId: sourceId,
        sourceMetadata: sourceMetadata,
        pageSource: pageSource,
        ocrOwner: ocrOwner,
        rebuildInto: rebuildInto,
      ),
    );
  }

  /// 仅在锁外完成页图目录枚举、校验与拷图进独占暂存目录，不落位最终书目录、不写库。
  /// 供来源库首扫分批写库（[commitStagedBatch]）调用。
  static Future<StagedMangaImport> stageFromImageFolder({
    required FushiDatabase db,
    required String imageDirPath,
    required String sourceFilePath,
    String? title,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    void Function(int done, int total)? onProgress,
    int? sourceId,
    String? sourceMetadata,
    MangaPageSource pageSource = MangaPageSource.borrowed,
    MangaImportOcrOwner ocrOwner = MangaImportOcrOwner.subscribers,
  }) async {
    final Directory root = Directory(imageDirPath);
    final String proposedTitle = title?.trim().isNotEmpty == true
        ? title!.trim()
        : (p.basename(root.path).isEmpty ? 'manga' : p.basename(root.path));
    if (root.existsSync()) {
      await precheckSkippedDuplicate(
        db: db,
        proposedTitle: proposedTitle,
        policy: policy,
      );
    }
    final MokuroPayload payload = await payloadFromImageFolder(root);
    return _stageArtifacts(
      db: db,
      srcDir: root,
      payload: payload,
      proposedTitle: proposedTitle,
      sourceFilePath: sourceFilePath,
      policy: policy,
      onProgress: onProgress,
      sourceId: sourceId,
      sourceMetadata: sourceMetadata,
      pageSource: pageSource,
      ocrOwner: ocrOwner,
    );
  }

  /// 仅在锁外完成 `.mokuro` / 旧版 `.html` 解析、校验与拷图进独占暂存目录，
  /// 不落位最终书目录、不写库。供来源库首扫分批写库（[commitStagedBatch]）调用。
  static Future<StagedMangaImport> stageFromMokuroPath({
    required FushiDatabase db,
    required String mokuroPath,
    required String sourceFilePath,
    String? title,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    void Function(int done, int total)? onProgress,
    int? sourceId,
    MangaPageSource pageSource = MangaPageSource.borrowed,
  }) async {
    final File mokuroFile = File(mokuroPath);
    if (!mokuroFile.existsSync()) {
      throw MangaImportException('Mokuro file not found: $mokuroPath');
    }
    final String jsonStr = isMokuroLegacyHtmlPath(mokuroPath)
        ? await legacyMokuroJson(mokuroPath)
        : await mokuroFile.readAsString();
    final MokuroDocument document = parseMokuroDocument(jsonStr);
    final MokuroPayload payload = document.payload;
    if (payload.images.isEmpty) {
      throw const MangaImportException('Mokuro file has no pages');
    }
    final Directory mokuroDir = mokuroFile.parent;
    final String volumeName = p.basenameWithoutExtension(mokuroPath);
    final List<String>? pageRoot = resolveMokuroPageRoot(
      payload: payload,
      volumeName: volumeName,
      pageExists: (String rel) =>
          mokuroPageFile(mokuroDir.path, rel).existsSync(),
    );
    if (pageRoot == null) {
      final String searched = mokuroPageRootCandidates(volumeName: volumeName)
          .map(
            (List<String> candidate) =>
                p.joinAll(<String>[mokuroDir.path, ...candidate]),
          )
          .join(', ');
      throw MangaImportException(
        'Missing manga page image: ${payload.images.first.url} '
        '(searched: $searched)',
      );
    }
    final Directory srcDir = pageRoot.isEmpty
        ? mokuroDir
        : Directory(p.joinAll(<String>[mokuroDir.path, ...pageRoot]));
    final String proposedTitle = (title != null && title.trim().isNotEmpty)
        ? title.trim()
        : deriveMokuroTitle(document.root, mokuroPath);
    return _stageArtifacts(
      db: db,
      srcDir: srcDir,
      payload: payload,
      proposedTitle: proposedTitle,
      sourceFilePath: sourceFilePath,
      policy: policy,
      onProgress: onProgress,
      sourceId: sourceId,
      pageSource: pageSource,
      ocrOwner: MangaImportOcrOwner.subscribers,
    );
  }

  static Future<StagedMangaImport> _stageArtifacts({
    required FushiDatabase db,
    required Directory srcDir,
    required MokuroPayload payload,
    required String proposedTitle,
    required String sourceFilePath,
    required DuplicatePolicy policy,
    void Function(int done, int total)? onProgress,
    int? sourceId,
    String? sourceMetadata,
    required MangaPageSource pageSource,
    required MangaImportOcrOwner ocrOwner,
  }) async {
    final List<String> destRels = planMangaDestRels(
      srcDir: srcDir,
      payload: payload,
    );
    final String stagedDir = await EpubImporter.createStagingDir(db);
    try {
      final ({int pageCount, String coverRel}) artifacts =
          await copyMangaArtifacts(
            srcDir: srcDir,
            payload: payload,
            destRels: destRels,
            bookDir: stagedDir,
            onProgress: onProgress,
            pageSource: pageSource,
          );
      return StagedMangaImport._(
        stagedDir: stagedDir,
        pageCount: artifacts.pageCount,
        coverRel: artifacts.coverRel,
        proposedTitle: proposedTitle,
        sourceFilePath: sourceFilePath,
        policy: policy,
        ocrOwner: ocrOwner,
        sourceId: sourceId,
        sourceMetadata: sourceMetadata,
      );
    } catch (_) {
      try {
        final Directory d = Directory(stagedDir);
        if (d.existsSync()) d.deleteSync(recursive: true);
      } catch (_) {}
      rethrow;
    }
  }

  /// 把一批已暂存的漫画卷在一次落位锁 + **单个数据库事务**内原子落位并写库
  /// （`epub_books` + `activity_events` + `recordBookImportSource` + 调用方的
  /// [onBeforeTransactionCommit]）。
  ///
  /// 任一步失败时 SQLite 事务自动回滚，本批所有已落位但未提交的书目录与剩余暂存目录
  /// 一并清理，不留半截数据；事务提交成功后触发 [MangaImportEvents.notifyImported]。
  static Future<List<StagedMangaCommitOutcome>> commitStagedBatch({
    required FushiDatabase db,
    required List<StagedMangaImport> batch,
    Future<void> Function(List<StagedMangaCommitOutcome> outcomes)?
    onBeforeTransactionCommit,
  }) async {
    if (batch.isEmpty) return const <StagedMangaCommitOutcome>[];
    final List<StagedMangaCommitOutcome> outcomes =
        await EpubStorage.withBookPlacementLock(() async {
          final List<String> placedDirs = <String>[];
          final Set<String> unplacedTemps = <String>{
            for (final StagedMangaImport item in batch) item.stagedDir,
          };
          final List<({String bookDir, String stagedDir})> restoredRollbacks =
              <({String bookDir, String stagedDir})>[];
          try {
            final List<StagedMangaCommitOutcome> result =
                <StagedMangaCommitOutcome>[];
            await db.transaction(() async {
              List<String>? cachedLiveDirs;
              Future<List<String>> liveExtractDirs() async {
                if (cachedLiveDirs != null) return cachedLiveDirs!;
                final List<EpubBookMeta> rows = await db.getEpubBookMetas();
                return cachedLiveDirs = <String>[
                  for (final EpubBookMeta row in rows)
                    if (rootRegistry.localPathOrEmpty(row.extractDir)
                        case final String path when path.isNotEmpty)
                      path,
                ];
              }

              final Map<String, String> batchTakenTitles = <String, String>{};
              for (final StagedMangaImport staged in batch) {
                final EpubBookRow? restorable = staged.policy.restoreMissing
                    ? await restore.findRestorableDuplicate(
                        db: db,
                        proposedTitle: staged.proposedTitle,
                        format: BookFormat.manga.dbValue,
                      )
                    : null;
                if (restorable != null &&
                    !batchTakenTitles.containsKey(restorable.bookKey)) {
                  final String bookDir = rootRegistry.localPathOrEmpty(
                    restorable.extractDir,
                  );
                  await EpubStorage.moveDirIntoPlace(
                    srcDir: Directory(staged.stagedDir),
                    targetDir: bookDir,
                    liveExtractDirs: const <String>[],
                  );
                  unplacedTemps.remove(staged.stagedDir);
                  restoredRollbacks.add((
                    bookDir: bookDir,
                    stagedDir: staged.stagedDir,
                  ));
                  await restore.writeRestoredBookMetadata(
                    db: db,
                    existing: restorable,
                    chapterCount: staged.pageCount,
                    chaptersJson: restorable.chaptersJson,
                    coverPath: staged.coverRel,
                  );
                  await recordBookImportSource(
                    db,
                    path: staged.sourceFilePath,
                    bookKey: restorable.bookKey,
                  );
                  batchTakenTitles[restorable.bookKey] = restorable.title;
                  result.add(
                    StagedMangaImported(
                      item: staged,
                      bookKey: restorable.bookKey,
                      storedTitle: restorable.title,
                      importedAtMs: restorable.importedAt,
                      restored: true,
                    ),
                  );
                  continue;
                }

                final List<EpubBookMeta> existingBooks = await db
                    .getEpubBookMetas(sharingTitle: staged.proposedTitle);
                final List<String> existingTitles = <String>[
                  for (final EpubBookMeta b in existingBooks) b.title,
                  ...batchTakenTitles.values,
                ];
                final String storedTitle;
                try {
                  storedTitle = await resolveDuplicateTitle(
                    existingTitles: existingTitles,
                    proposedTitle: staged.proposedTitle,
                    policy: staged.policy,
                  );
                } on DuplicateImportCancelledException catch (e) {
                  unplacedTemps.remove(staged.stagedDir);
                  staged.disposeStaging();
                  result.add(
                    StagedMangaSkippedDuplicate(
                      item: staged,
                      existingTitle: e.title,
                    ),
                  );
                  continue;
                }

                final String bookKey = sanitizeTtuFilename(storedTitle);
                final String bookDir = await EpubStorage.placeBookDir(
                  srcDir: Directory(staged.stagedDir),
                  targetDir: await MangaStorage.bookPath(bookKey),
                  liveExtractDirs: liveExtractDirs,
                );
                unplacedTemps.remove(staged.stagedDir);
                placedDirs.add(bookDir);
                cachedLiveDirs?.add(bookDir);

                final int importedAtMs = DateTime.now().millisecondsSinceEpoch;
                await db.insertEpubBook(
                  bookRowFor(
                    bookKey: bookKey,
                    title: storedTitle,
                    coverRel: staged.coverRel,
                    bookDir: bookDir,
                    pageCount: staged.pageCount,
                    importedAt: importedAtMs,
                    sourceId: staged.sourceId,
                    sourceMetadata: staged.sourceMetadata,
                  ),
                );
                try {
                  await db.addActivityEvent(
                    eventType: kActivityAdded,
                    mediaType: kActivityMediaBook,
                    title: storedTitle,
                    mediaKey: bookKey,
                    timestampMs: importedAtMs,
                  );
                } catch (e) {
                  engineLog.log(
                    'MangaImporter.addActivityEvent',
                    e,
                    StackTrace.current,
                  );
                }
                await recordBookImportSource(
                  db,
                  path: staged.sourceFilePath,
                  bookKey: bookKey,
                );
                batchTakenTitles[bookKey] = storedTitle;
                result.add(
                  StagedMangaImported(
                    item: staged,
                    bookKey: bookKey,
                    storedTitle: storedTitle,
                    importedAtMs: importedAtMs,
                    restored: false,
                  ),
                );
              }

              await onBeforeTransactionCommit?.call(result);
            });
            return result;
          } catch (_) {
            for (final ({String bookDir, String stagedDir}) rb
                in restoredRollbacks.reversed) {
              try {
                await EpubStorage.moveDirIntoPlace(
                  srcDir: Directory(rb.bookDir),
                  targetDir: rb.stagedDir,
                  liveExtractDirs: const <String>[],
                );
                final Directory d = Directory(rb.stagedDir);
                if (d.existsSync()) d.deleteSync(recursive: true);
              } catch (_) {}
            }
            for (final String dir in placedDirs) {
              try {
                final Directory d = Directory(dir);
                if (d.existsSync()) d.deleteSync(recursive: true);
              } catch (_) {}
            }
            for (final String dir in unplacedTemps) {
              try {
                final Directory d = Directory(dir);
                if (d.existsSync()) d.deleteSync(recursive: true);
              } catch (_) {}
            }
            rethrow;
          }
        });

    for (final StagedMangaCommitOutcome outcome in outcomes) {
      if (outcome is StagedMangaImported && !outcome.restored) {
        MangaImportEvents.notifyImported(
          MangaImportedEvent(
            bookKey: outcome.bookKey,
            ocrOwner: outcome.item.ocrOwner,
          ),
        );
      }
    }
    return outcomes;
  }

  /// [DuplicatePolicy.skip] 的导入前预检（manga-10）：[proposedTitle] 已在书库里、且
  /// 撞上的行不能就地恢复（受管内容完好 / 不是漫画，判据见 `book_content_restore.dart`）
  /// 时抛 [DuplicateImportCancelledException]，否则什么都不做。
  ///
  /// 给「定书名之前要先做重活」的入口用（压缩包整包解压、页图文件夹逐页读尺寸）；
  /// 落位时 [EpubImporter.placeUnderResolvedTitle] 的判重照旧保留。其它策略直接返回，
  /// 不碰数据库（[DuplicatePolicy.ask] 的「先做完再问」次序不变）。
  static Future<void> precheckSkippedDuplicate({
    required FushiDatabase db,
    required String proposedTitle,
    required DuplicatePolicy policy,
  }) => restore.precheckSkippedDuplicate(
    db: db,
    proposedTitle: proposedTitle,
    format: BookFormat.manga.dbValue,
    policy: policy,
  );

  /// 「一个装着页图的文件夹」→ [MokuroPayload] 的**唯一**枚举/解码口径：自然序枚举
  /// [root] 下的页图，逐张解码取真实宽高（`bakeOrientation` 后，EXIF 旋转过的页不会
  /// 把宽高读反），OCR 框留空。
  ///
  /// 抽成公开函数是因为「导入一本新漫画」与「把已在库的书就地转成漫画」
  /// （`book_format_rebuild.dart`）用的是同一批页图事实：两处各写一遍枚举/解码，
  /// 排序或宽高口径一旦漂开，转化产出的 `manga.json` 就与导入产出的不是同一种东西。
  ///
  /// [originals]：[root] 里的页图（相对路径）→ 它刚刚拷自的原件，尺寸从原件量。内容相同，
  /// 但刚写出来的文件头一次打开要等系统的实时防护扫描（Windows 上两千页约 8 秒，量原件
  /// 不到 1 秒）。
  static Future<MokuroPayload> payloadFromImageFolder(
    Directory root, {
    Map<String, File> originals = const <String, File>{},
  }) async {
    if (!root.existsSync()) {
      throw MangaImportException('Manga image folder not found: ${root.path}');
    }
    final List<MangaOcrPageFile> files = enumerateMangaPages(root);
    if (files.isEmpty) {
      throw const MangaImportException('Manga image folder has no pages');
    }
    final List<MokuroImage> pages = <MokuroImage>[];
    for (final MangaOcrPageFile page in files) {
      pages.add(
        MokuroImage(
          url: page.relativeUrl,
          size: await pageSizeOfFile(
            originals[page.relativeUrl] ?? page.file,
            page.relativeUrl,
          ),
          blocks: const <MokuroBlock>[],
        ),
      );
    }
    return MokuroPayload(images: pages);
  }

  /// 探尺寸时先读的前缀长度：JPEG 的 APP 段（EXIF / ICC）单段上限 64 KiB，给两段
  /// 的余量；漫画页多在 1~5 MB，前缀只占其中几个百分点。
  static const int kPageSizeProbePrefixBytes = 128 * 1024;

  /// 页图文件 [file] 的宽高（已按显示方向）：先只读前
  /// [kPageSizeProbePrefixBytes] 字节，能凭前缀定论的格式（[probeImageSizeFromPrefix]：
  /// PNG、头部在前缀内的 JPEG）直接返回；其余读全量走 [_pageSize]（manga-29c，此前
  /// 每页整张读进内存只为读头）。
  ///
  /// 读全量时用**同一个句柄**接着读前缀之后的部分（HBK-AUDIT-051）：此前关掉句柄、
  /// `readAsBytes` 从头再读整页，WebP / AVIF 每页开两次文件、前缀读两遍。
  static Future<MokuroSize> pageSizeOfFile(
    File file,
    String relativeUrl,
  ) async {
    final RandomAccessFile handle = await file.open();
    final Uint8List bytes;
    try {
      final int length = await handle.length();
      final Uint8List prefix = await handle.read(kPageSizeProbePrefixBytes);
      final ({int width, int height})? header = probeImageSizeFromPrefix(
        prefix,
      );
      if (header != null) {
        return MokuroSize(header.width.toDouble(), header.height.toDouble());
      }
      bytes = prefix.length >= length
          ? prefix
          : await _readRest(handle, prefix, length);
    } finally {
      await handle.close();
    }
    if (isMangaTranscodedPage(file.path)) {
      // 导入时要转成 PNG 的页（TIFF、JPEG XL）：尺寸必须与转码产物一致，而转码按原生解码器
      // 读到的方向标签转正——尺寸也只问原生内核（Dart 头探测不看 TIFF 方向）。
      return _nativePageSize(bytes, relativeUrl);
    }
    return _pageSize(bytes, relativeUrl);
  }

  /// 已从 [handle] 读出 [prefix]：把剩余部分接着读进一块 [length] 大小的缓冲，返回
  /// 整页字节。文件在两次读之间被截短时返回实际读到的部分（与 `readAsBytes` 读到
  /// 什么算什么同一语义）。
  static Future<Uint8List> _readRest(
    RandomAccessFile handle,
    Uint8List prefix,
    int length,
  ) async {
    final Uint8List bytes = Uint8List(length)
      ..setRange(0, prefix.length, prefix);
    int filled = prefix.length;
    while (filled < length) {
      final int read = await handle.readInto(bytes, filled, length);
      if (read <= 0) break;
      filled += read;
    }
    return filled == length ? bytes : Uint8List.sublistView(bytes, 0, filled);
  }

  /// [path] 是不是导入时转码成 PNG 落盘的页图（[kMangaImportTranscodedPageExtensions]）。
  static bool isMangaTranscodedPage(String path) =>
      kMangaImportTranscodedPageExtensions.contains(
        p.extension(path).toLowerCase(),
      );

  /// 把 [src]（[isMangaTranscodedPage] 的页图）在后台 isolate 里转成 PNG 写到 [dest]。
  /// 解不开抛 [MangaImportException]（与探尺寸失败同一种「坏页」错误）。
  static Future<void> transcodePageFile(
    File src,
    File dest,
    String relativeUrl,
  ) async {
    final Uint8List bytes = await src.readAsBytes();
    final Uint8List? png = await runIsolateWithRoots(
      () => encodeImageAsPng(bytes),
    );
    if (png == null) {
      throw MangaImportException('Could not decode manga page: $relativeUrl');
    }
    await dest.writeAsBytes(png, flush: true);
  }

  static MokuroSize _nativePageSize(Uint8List bytes, String relativeUrl) {
    final ({int width, int height, FfcImageFormat format})? native =
        probeImageNative(bytes);
    if (native == null) {
      throw MangaImportException('Could not decode manga page: $relativeUrl');
    }
    return MokuroSize(native.width.toDouble(), native.height.toDouble());
  }

  /// 页图宽高（已按显示方向）：先走 Dart 头部探测（[probeOrientedImageSize]，JPEG /
  /// PNG / WebP 等），认不出的格式交给原生内核只读头（[probeImageNative]，含 AVIF——
  /// 它的 irot 宽高互换在原生侧完成）。原生也认不出才算坏页。
  ///
  /// 以前的回退是 `package:image` 整张解码：AVIF 页到这里直接抛「Could not decode」，
  /// 整卷导入失败。
  static MokuroSize _pageSize(Uint8List bytes, String relativeUrl) {
    final ({int width, int height})? header = probeOrientedImageSize(bytes);
    if (header != null) {
      return MokuroSize(header.width.toDouble(), header.height.toDouble());
    }
    final ({int width, int height, FfcImageFormat format})? native =
        probeImageNative(bytes);
    if (native == null) {
      throw MangaImportException('Could not decode manga page: $relativeUrl');
    }
    return MokuroSize(native.width.toDouble(), native.height.toDouble());
  }

  /// 第一遍（纯校验，零副作用）：为 [payload] 的每页规划书目录内的 destRel
  /// （`images/...`，sanitize + 保留子目录 + 去重 + 防穿越），并校验源图在 [srcDir]
  /// 里确实存在。返回值与 `payload.images` 一一对应、同序。
  ///
  /// 与 [copyMangaArtifacts] 拆成两步不是为了好看：调用方（导入器）必须在**建书目录
  /// 与问用户同名冲突之前**跑完校验，否则一次注定失败的导入会先弹一个同名弹窗、
  /// 再留下一个空书目录。
  static List<String> planMangaDestRels({
    required Directory srcDir,
    required MokuroPayload payload,
  }) {
    final List<String> destRels = mangaDestRelsOf(<String>[
      for (final MokuroImage page in payload.images) page.url,
    ]);
    for (final MokuroImage page in payload.images) {
      final File src = mokuroPageFile(srcDir.path, page.url);
      if (!src.existsSync()) {
        throw MangaImportException('Missing manga page image: ${page.url}');
      }
    }
    return destRels;
  }

  /// 页 [urls]（相对页图根，按页序）落进书目录后的 destRel（`images/...`）：纯路径规划，
  /// 不碰磁盘。来源扫描也用它判「书里现有的页是不是来源现在的这些」。
  static List<String> mangaDestRelsOf(List<String> urls) {
    final List<String> destRels = <String>[];
    final Set<String> usedDestRels = <String>{};
    for (final String url in urls) {
      // sanitizeRelSegments 对含 `..` 的 img_path 抛 MangaImportException（防穿越红线）。
      final List<String> segments = MangaStorage.sanitizeRelSegments(url);
      // TIFF / JPEG XL 页落盘成 PNG（[copyMangaArtifacts] 转码），destRel 先换好扩展名：
      // manga.json 的 url 与书目录里的文件名一致，且与同名 `.png` 页一起去重。
      if (segments.isNotEmpty && isMangaTranscodedPage(segments.last)) {
        final String last = segments.last;
        segments[segments.length - 1] =
            p.withoutExtension(last) +
            mangaStoredPageExtension(p.extension(last));
      }
      destRels.add(MangaStorage.uniqueDestRel(segments, usedDestRels));
    }
    return destRels;
  }

  /// 第二遍（落盘）：把页图从 [srcDir] 拷进 `<bookDir>/images/<destRel>`，再写
  /// `<bookDir>/manga.json`（`url` 已改写成 destRel）。返回页数与封面相对路径
  /// （= 第一页页图，书架封面解析器 `p.join(extractDir, coverPath)` 直接可用）。
  ///
  /// **不碰数据库**：导入走 `insertEpubBook`、转化走 `updateEpubBookFormat`，
  /// 但两者产出的磁盘产物必须逐字节同构，故这一段只有一份实现。
  static Future<({int pageCount, String coverRel})> copyMangaArtifacts({
    required Directory srcDir,
    required MokuroPayload payload,
    required List<String> destRels,
    required String bookDir,
    void Function(int done, int total)? onProgress,
    MangaPageSource pageSource = MangaPageSource.borrowed,
  }) async {
    // 逐页 await 让主 isolate 有机会喂进度不卡 UI。
    final int total = payload.images.length;
    final List<MokuroImage> rewritten = <MokuroImage>[];
    // disposable 模式下已经移走的源 → 它在书目录里的新位置：多页引用同一张源图时，
    // 第二次起从书目录里那份拷（源已经不在原处）。
    final Map<String, File> moved = <String, File>{};
    for (int i = 0; i < total; i++) {
      final MokuroImage page = payload.images[i];
      final String destRel = destRels[i];
      final File src = mokuroPageFile(srcDir.path, page.url);
      final File dest = MangaStorage.destFile(bookDir, destRel);
      dest.parent.createSync(recursive: true);
      if (isMangaTranscodedPage(src.path)) {
        // TIFF / JPEG XL：转成 PNG 写进书目录（destRel 已在 [planMangaDestRels] 换成 .png）。
        // disposable 的源留在暂存目录里随它一起删；同一张源被多页引用时照样从书目录
        // 里那份拷，不重复转码。
        final String key = p.canonicalize(src.path);
        final File? earlier = moved[key];
        if (earlier != null) {
          await earlier.copy(dest.path);
        } else {
          await transcodePageFile(src, dest, page.url);
          moved[key] = dest;
        }
        rewritten.add(
          MokuroImage(url: destRel, size: page.size, blocks: page.blocks),
        );
        onProgress?.call(i + 1, total);
        continue;
      }
      switch (pageSource) {
        case MangaPageSource.borrowed:
          await src.copy(dest.path);
        case MangaPageSource.disposable:
          final String key = p.canonicalize(src.path);
          final File? earlier = moved[key];
          if (earlier != null) {
            await earlier.copy(dest.path);
          } else {
            await movePageFile(src, dest);
            moved[key] = dest;
          }
      }
      rewritten.add(
        MokuroImage(url: destRel, size: page.size, blocks: page.blocks),
      );
      onProgress?.call(i + 1, total);
    }

    // 写序列化页/框结构（url 已改写为 destRel；mangaPayloadToJson 保留 lines_coords）。
    final MangaJsonDocument document = await encodeMangaJsonInSlices(
      MokuroPayload(images: rewritten, ocr: payload.ocr),
    );
    await File(
      p.join(bookDir, MangaStorage.kMangaJsonFileName),
    ).writeAsBytes(document.bytes, flush: true);

    return (pageCount: total, coverRel: destRels.first);
  }

  /// 把 [src] 移到 [dest]（覆盖已存在的 [dest]）：同一文件系统内是一次 rename；
  /// 跨文件系统（EXDEV / Windows ERROR_NOT_SAME_DEVICE）回退成拷贝后删源。其它失败
  /// 照常抛出。
  static Future<void> movePageFile(File src, File dest) async {
    try {
      await src.rename(dest.path);
    } on FileSystemException catch (e) {
      if (!_isCrossDevice(e)) rethrow;
      await copyFileToDisk(src, dest.path);
      await src.delete();
    }
  }

  /// rename 失败是不是「源与目标不在同一文件系统」：POSIX `EXDEV`（18）、Windows
  /// `ERROR_NOT_SAME_DEVICE`（17）。
  static bool _isCrossDevice(FileSystemException e) {
    final int? code = e.osError?.errorCode;
    return Platform.isWindows ? code == 17 : code == 18;
  }

  /// 从 [mokuroPath] 指向的 `.mokuro` 文件导入一本漫画，返回新建的 `bookKey`。
  ///
  /// [title]：由导入对话框传入的用户可编辑标题（优先）；缺省则从 mokuro 顶层 `title`/
  /// `volume` 组合派生，再退化文件名。同名卷冲突走 [resolveDuplicateTitle]（与 EPUB/PDF
  /// 一致）：有 [DuplicatePolicy.ask] 回调则询问用户加后缀/取消，无回调自动加后缀。
  /// [onProgress] 在每复制完一页图片后回报 `(done, total)`。校验失败（非法文件夹 / 路径穿越
  /// / 缺图）抛 [MangaImportException]；用户取消同名弹窗抛 [DuplicateImportCancelledException]。
  static Future<String> importFromMokuroPath({
    required FushiDatabase db,
    required String mokuroPath,
    String? title,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    void Function(int done, int total)? onProgress,
    int? sourceId,
    MangaPageSource pageSource = MangaPageSource.borrowed,
    MangaRebuildTarget? rebuildInto,
  }) async {
    final File mokuroFile = File(mokuroPath);
    if (!mokuroFile.existsSync()) {
      throw MangaImportException('Mokuro file not found: $mokuroPath');
    }
    // mokuro 0.1 旧版产物（`.html` + `_ocr/`）先拼回 `.mokuro` 形状，之后同一条管线。
    final String jsonStr = isMokuroLegacyHtmlPath(mokuroPath)
        ? await legacyMokuroJson(mokuroPath)
        : await mokuroFile.readAsString();
    return recordBookImportSource(
      db,
      path: mokuroPath,
      bookKey: await importMokuroDocument(
        db: db,
        document: parseMokuroDocument(jsonStr),
        mokuroPath: mokuroPath,
        title: title,
        policy: policy,
        onProgress: onProgress,
        sourceId: sourceId,
        pageSource: pageSource,
        rebuildInto: rebuildInto,
      ),
    );
  }

  /// [importFromMokuroPath] 的落库段：清单已经解析好（[document]，一次解析同时带出
  /// 页模型与顶层标题），不再读盘、不再重复解析（manga-29b：压缩包里的清单此前要
  /// 写回暂存目录、再读回来解析两遍）。
  ///
  /// [mokuroPath] 只用来定位页图根（所在目录 + 卷名 = 去扩展名的文件名）与回退标题，
  /// 文件本身不必存在。顶层不是对象时 `root` 为空，标题退化文件名。
  static Future<String> importMokuroDocument({
    required FushiDatabase db,
    required MokuroDocument document,
    required String mokuroPath,
    String? title,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    void Function(int done, int total)? onProgress,
    int? sourceId,
    MangaPageSource pageSource = MangaPageSource.borrowed,
    MangaRebuildTarget? rebuildInto,
  }) async {
    final MokuroPayload payload = document.payload;
    if (payload.images.isEmpty) {
      throw const MangaImportException('Mokuro file has no pages');
    }
    final Map<String, Object?> root = document.root;
    final File mokuroFile = File(mokuroPath);

    // 页图根**解析**出来，不硬编码成 `.mokuro` 同级（BUG-1830 的根因）：mokuro 的
    // `img_path` 有两种并存惯例，卷子目录布局下裸文件名相对同级解析必然落空。判据与
    // 远端扫描镜像、下游逐页校验共用 [resolveMokuroPageRoot] 一份实现。
    final Directory mokuroDir = mokuroFile.parent;
    final String volumeName = p.basenameWithoutExtension(mokuroPath);
    final List<String>? pageRoot = resolveMokuroPageRoot(
      payload: payload,
      volumeName: volumeName,
      pageExists: (String rel) =>
          mokuroPageFile(mokuroDir.path, rel).existsSync(),
    );
    if (pageRoot == null) {
      // 两种惯例都不成立：把搜过的目录逐条报出来。这条文案是用户唯一能拿到的线索，
      // 只说「缺图」而不说「在哪找的」正是当初排查要靠逐帧截图的原因。
      final String searched = mokuroPageRootCandidates(volumeName: volumeName)
          .map(
            (List<String> candidate) =>
                p.joinAll(<String>[mokuroDir.path, ...candidate]),
          )
          .join(', ');
      throw MangaImportException(
        'Missing manga page image: ${payload.images.first.url} '
        '(searched: $searched)',
      );
    }
    final Directory srcDir = pageRoot.isEmpty
        ? mokuroDir
        : Directory(p.joinAll(<String>[mokuroDir.path, ...pageRoot]));

    // 标题 → 冲突解析 → bookKey（= 净化标题即主键，与 EpubImporter/PdfImporter 同口径）。
    final String proposedTitle = (title != null && title.trim().isNotEmpty)
        ? title.trim()
        : deriveMokuroTitle(root, mokuroPath);

    return _copyAndInsert(
      db: db,
      srcDir: srcDir,
      payload: payload,
      proposedTitle: proposedTitle,
      policy: policy,
      onProgress: onProgress,
      sourceId: sourceId,
      pageSource: pageSource,
      rebuildInto: rebuildInto,
    );
  }

  /// 从内部 `manga.json`（[parseMangaJson] 格式，= 内置 OCR 引擎 `ocrFolder` 的产出）
  /// 导入一本漫画。与 [importFromMokuroPath] 共用同一两遍式落库内核 [_copyAndInsert]，
  /// 差异只在**入口格式**：
  /// - 解析走 [parseMangaJson]（`{pages:[{url,width,height,...}]}`）而非 mokuro 的
  ///   `{pages:[{img_path,img_width,...}]}`；
  /// - 图片默认相对 [mangaJsonPath] 同级目录解析；[imageRootPath] 非 null 时改以
  ///   它为根——OCR 引擎（`ocrFolder` / 远程代跑）把 manga.json 落在被扫描目录的
  ///   `manga_ocr_out/` 子目录里，而页 `url` 相对**被扫描目录**（P3 修正：旧注释
  ///   误以为引擎把页图与 manga.json 同放输出目录），向导据此显式传所选文件夹；
  /// - 标题优先取调用方 [title]（向导里的卷名/用户可编辑标题），缺省退化输出目录名——
  ///   manga.json 序列化格式不含顶层 title/volume（[mangaPayloadToJson] 只写 `pages`）。
  ///
  /// 校验失败（缺文件 / 无页 / 缺图 / 路径穿越）抛 [MangaImportException]；同名卷冲突与
  /// 用户取消语义与 [importFromMokuroPath] 完全一致。
  static Future<String> importFromMangaJson({
    required FushiDatabase db,
    required String mangaJsonPath,
    String? imageRootPath,
    String? title,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    void Function(int done, int total)? onProgress,
    int? sourceId,
    MangaPageSource pageSource = MangaPageSource.borrowed,
  }) async {
    final File jsonFile = File(mangaJsonPath);
    if (!jsonFile.existsSync()) {
      throw MangaImportException('Manga JSON not found: $mangaJsonPath');
    }
    final MokuroPayload payload = await readMangaJsonInBackground(
      jsonFile.path,
    );
    if (payload.images.isEmpty) {
      throw const MangaImportException('Manga JSON has no pages');
    }

    final Directory srcDir = imageRootPath != null
        ? Directory(imageRootPath)
        : jsonFile.parent;
    final String proposedTitle = (title != null && title.trim().isNotEmpty)
        ? title.trim()
        : (p.basename(srcDir.path).isNotEmpty
              ? p.basename(srcDir.path)
              : 'manga');

    return _copyAndInsert(
      db: db,
      srcDir: srcDir,
      payload: payload,
      proposedTitle: proposedTitle,
      policy: policy,
      onProgress: onProgress,
      sourceId: sourceId,
      pageSource: pageSource,
    );
  }

  /// 两遍式落库内核（[importFromMokuroPath] / [importFromMangaJson] 共用）：
  /// 第一遍纯校验（规划 destRel + 防穿越 + 校验源图存在，零副作用），第二遍拷图 +
  /// 写 manga.json + 落位 + 插 `EpubBooks` 行 + 活动事件；任一步失败整体回滚。
  ///
  /// [srcDir] 是页图来源目录（.mokuro 或 manga.json 的同级目录），[payload] 的每页
  /// `url` 相对它解析。[proposedTitle] 已由各入口按各自规则派生。
  ///
  /// 书目录**不是**边拷边建在 `<fushi_books>/<bookKey>/` 上的（BUG-4840 之前是）：
  /// `EpubStorage.bookDirectory` 存在即复用，于是两次同名导入、或一次导入撞上崩溃
  /// 留下的同名孤儿目录，都在往同一个目录里混写；失败回滚又无条件整个删掉——删的可能
  /// 是赢家那本书，也可能是「找回书库」本可恢复的孤儿。现在的次序：
  ///
  /// 1. 锁外定书名（同名弹窗在这一步，校验失败的导入根本走不到这里）；
  /// 2. 页图 + `manga.json` 备进本次独占的 `.tmp-*`（与书库同卷，落位是一次 rename）；
  /// 3. 落位锁内重取快照，经 [EpubStorage.moveDirIntoPlace] 落位（活行占着的目录
  ///    绝不碰，改落 `~n`；无主的同名目录按 EPUB 的既有取舍带 `.bak` 回滚替换），
  ///    紧接着插行。
  ///
  /// 回滚只删两样：自己的暂存目录、自己刚落位而行没插成的目录。
  static Future<String> _copyAndInsert({
    required FushiDatabase db,
    required Directory srcDir,
    required MokuroPayload payload,
    required String proposedTitle,
    DuplicatePolicy policy = const DuplicatePolicy.suffix(),
    void Function(int done, int total)? onProgress,
    int? sourceId,
    String? sourceMetadata,
    MangaPageSource pageSource = MangaPageSource.borrowed,
    MangaRebuildTarget? rebuildInto,
    MangaImportOcrOwner ocrOwner = MangaImportOcrOwner.subscribers,
  }) async {
    // 第一遍：规划每页 destRel（sanitize + 保留子目录 + 去重）并校验源图存在 + 防路径穿越。
    // 全部在任何落盘/落库之前完成——校验失败零副作用，无需回滚。
    final List<String> destRels = planMangaDestRels(
      srcDir: srcDir,
      payload: payload,
    );
    if (rebuildInto != null) {
      return _rebuildInPlace(
        db: db,
        srcDir: srcDir,
        payload: payload,
        destRels: destRels,
        target: rebuildInto,
        onProgress: onProgress,
        pageSource: pageSource,
      );
    }

    String? stagedDir;
    ({int pageCount, String coverRel})? artifacts;
    String? placedDir;
    String? insertedKey;
    try {
      final ({
        String storedTitle,
        String bookKey,
        int importedAtMs,
        bool restored,
      })
      placed = await EpubImporter.placeUnderResolvedTitle(
        db: db,
        proposedTitle: proposedTitle,
        policy: policy,
        format: BookFormat.manga.dbValue,
        // 同名漫画受管内容已丢（UXtYShn4Yj）：备好的页图 + manga.json 原子换进它的
        // 书目录，回写页数（封面按 [writeRestoredBookMetadata] 的同一规则）。
        restore: (EpubBookRow existing) async {
          await EpubStorage.moveDirIntoPlace(
            srcDir: Directory(stagedDir!),
            targetDir: rootRegistry.localPathOrEmpty(existing.extractDir),
            liveExtractDirs: const <String>[],
          );
          await writeRestoredBookMetadata(
            db: db,
            existing: existing,
            chapterCount: artifacts!.pageCount,
            chaptersJson: existing.chaptersJson,
            coverPath: artifacts!.coverRel,
          );
          return (
            storedTitle: existing.title,
            bookKey: existing.bookKey,
            importedAtMs: existing.importedAt,
            restored: true,
          );
        },
        // 第二遍：拷图 + 写 manga.json，进暂存目录。书名键在锁内被别人占了要
        // 重新定夺时会再进来一次，已备好的不重做。
        stage: () async {
          if (artifacts != null) return;
          final String dir = await EpubImporter.createStagingDir(db);
          stagedDir = dir;
          artifacts = await copyMangaArtifacts(
            srcDir: srcDir,
            payload: payload,
            destRels: destRels,
            bookDir: dir,
            onProgress: onProgress,
            pageSource: pageSource,
          );
        },
        place:
            (
              String storedTitle,
              String bookKey,
              LiveExtractDirs liveExtractDirs,
            ) async {
              final String bookDir = await EpubStorage.placeBookDir(
                srcDir: Directory(stagedDir!),
                targetDir: await MangaStorage.bookPath(bookKey),
                liveExtractDirs: liveExtractDirs,
              );
              placedDir = bookDir;
              final int importedAtMs = DateTime.now().millisecondsSinceEpoch;
              // 封面 = 第一页页图的相对路径（书架封面解析器
              // `p.join(extractDir, coverPath)`）。
              insertedKey = await db.insertEpubBook(
                bookRowFor(
                  bookKey: bookKey,
                  title: storedTitle,
                  coverRel: artifacts!.coverRel,
                  bookDir: bookDir,
                  pageCount: artifacts!.pageCount,
                  importedAt: importedAtMs,
                  sourceId: sourceId,
                  sourceMetadata: sourceMetadata,
                ),
              );
              return (
                storedTitle: storedTitle,
                bookKey: bookKey,
                importedAtMs: importedAtMs,
                restored: false,
              );
            },
      );
      // 就地恢复不是新导入：不写「added」活动事件。
      if (placed.restored) return placed.bookKey;

      // 与 EPUB/PDF 一致：写一条「added」活动事件喂首页时间轴。best-effort。
      try {
        await db.addActivityEvent(
          eventType: kActivityAdded,
          mediaType: kActivityMediaBook,
          title: placed.storedTitle,
          mediaKey: placed.bookKey,
          timestampMs: placed.importedAtMs,
        );
      } catch (e) {
        engineLog.log('MangaImporter.addActivityEvent', e, StackTrace.current);
      }

      // 新卷已落库：通知「导入之后」的订阅者（见 [MangaImportEvents]），并把
      // 导入方声明的识别归属带过去。
      MangaImportEvents.notifyImported(
        MangaImportedEvent(bookKey: placed.bookKey, ocrOwner: ocrOwner),
      );
      return placed.bookKey;
    } catch (e) {
      // 回滚：删掉可能已插入的行，以及**本次自己建的**目录——暂存目录，和已经落位
      // 但行没插成的书目录。别人的目录（活行的、孤儿的）从头到尾没被写过。
      final String? inserted = insertedKey;
      if (inserted != null) {
        try {
          await db.deleteEpubBook(inserted);
        } catch (rollbackError, stack) {
          engineLog.log('MangaImporter.rollbackDelete', rollbackError, stack);
        }
      }
      // 行已插成的：上面删掉那一行，账本把落位的书目录交给回收器（受管区域只有回收器
      // 删，BUG-5825），这里不删第二遍。
      for (final (String? own, WriteResidueKind kind)
          in <(String?, WriteResidueKind)>[
            if (inserted == null) (placedDir, WriteResidueKind.uncommitted),
            (stagedDir, WriteResidueKind.staging),
          ]) {
        if (own == null || (inserted != null && own == placedDir)) continue;
        try {
          deleteWriteResidueSync(Directory(own), kind);
        } catch (cleanupError, stack) {
          engineLog.log('MangaImporter.rollbackDir', cleanupError, stack);
        }
      }
      rethrow;
    }
  }

  /// [_copyAndInsert] 的就地重建分支（BUG-5569）：页图 + `manga.json` 照常备进本次
  /// 独占的 `.tmp-*`，持落位锁经 [EpubStorage.moveDirIntoPlace] 原子换到
  /// [MangaRebuildTarget.extractDir] 上（目标就是这本书自己的目录，`liveExtractDirs`
  /// 传空 = 允许覆盖它；中途失败 `.bak` 回滚），再回写原行的页数。封面列只在它为空、
  /// 或指着的文件在新目录里已不存在时才换成新的第一页——用户换过的封面不被覆盖。
  /// 不插行、不写「added」活动事件。
  ///
  /// [MangaRebuildTarget.kind] 是「来源变了」时，换上去之前先把旧版本的 OCR 结果与附属
  /// 文件并进新版本（[carryMangaVolumeState]），换完把按页号记的位置迁到新页号
  /// （[relocateMangaPageAnchors]），有声漫画的演出稿与成品同样换到新页号
  /// （[MangaAudioPageUpdates]）。
  static Future<String> _rebuildInPlace({
    required FushiDatabase db,
    required Directory srcDir,
    required MokuroPayload payload,
    required List<String> destRels,
    required MangaRebuildTarget target,
    void Function(int done, int total)? onProgress,
    MangaPageSource pageSource = MangaPageSource.borrowed,
  }) async {
    final EpubBookRow? row = await db.getEpubBook(target.bookKey);
    if (row == null) {
      throw MangaImportException('Book to rebuild is gone: ${target.bookKey}');
    }
    final String staged = await EpubImporter.createStagingDir(db);
    try {
      final ({int pageCount, String coverRel}) artifacts =
          await copyMangaArtifacts(
            srcDir: srcDir,
            payload: payload,
            destRels: destRels,
            bookDir: staged,
            onProgress: onProgress,
            pageSource: pageSource,
          );
      Future<void> place() => EpubStorage.withBookPlacementLock(() async {
        await EpubStorage.moveDirIntoPlace(
          srcDir: Directory(staged),
          targetDir: target.extractDir,
          liveExtractDirs: const <String>[],
        );
      });
      final MangaPageRelocation? relocation;
      if (target.kind == MangaRebuildKind.missingContent) {
        relocation = null;
        await place();
      } else {
        // 读旧 manga.json → 并进新版本 → 换目录整段持它的写锁：中间落盘的整卷 OCR
        // 结果不能被旧的一份盖掉。外面再占住这一卷的有声产物：演出稿与成品按旧页号
        // 做的，要跟着页表一起换（正在标注 / 生成就抛忙，这一卷留到下一轮扫描）。
        final String oldDir = target.extractDir;
        relocation = await MangaAudioPageUpdates.guarded(
          db,
          target.bookKey,
          () async {
            final MangaPageRelocation? pages;
            final Map<String, MangaArchivedPage> returnable =
                await MangaAudioPageUpdates.returnablePages(target.bookKey);
            try {
              pages = await runExclusiveOnMangaJson(
                p.join(oldDir, MangaStorage.kMangaJsonFileName),
                () async {
                  final MangaVolumeCarry carry =
                      await carryMangaVolumeStateInBackground(
                        oldDir: oldDir,
                        stagedDir: staged,
                        archived: returnable,
                      );
                  if (!carry.pages.related &&
                      target.kind == MangaRebuildKind.sourceChangedUnrecorded) {
                    return null;
                  }
                  await MangaAudioPageUpdates.begin(
                    db,
                    bookKey: target.bookKey,
                    stagedDir: staged,
                    carry: carry,
                  );
                  await place();
                  return carry.pages;
                },
              );
            } finally {
              // 换成了就照日志做完，没换成日志在这里作废。
              await MangaAudioPageUpdates.finish(db, target.bookKey);
            }
            return pages;
          },
        );
        if (relocation == null) {
          deleteWriteResidueSync(Directory(staged), WriteResidueKind.staging);
          engineLog.logDiagnostic(
            'MangaImporter.rebuildInPlace',
            'no page of the source volume matches ${target.bookKey}; '
                'library copy kept',
          );
          return target.bookKey;
        }
      }
      await writeRestoredBookMetadata(
        db: db,
        existing: row,
        chapterCount: artifacts.pageCount,
        chaptersJson: row.chaptersJson,
        coverPath: artifacts.coverRel,
      );
      if (relocation != null) {
        await relocateMangaPageAnchors(
          db: db,
          bookUid: row.uid,
          bookKey: row.bookKey,
          pages: relocation,
        );
      }
      return target.bookKey;
    } catch (_) {
      try {
        deleteWriteResidueSync(Directory(staged), WriteResidueKind.staging);
      } catch (cleanupError, stack) {
        engineLog.log('MangaImporter.rebuildInPlace', cleanupError, stack);
      }
      rethrow;
    }
  }

  /// 本地漫画书目录 → `EpubBooks` 行：导入（[_copyAndInsert]）与「孤儿书目录
  /// 重新登记」（[registerExistingBookDir]，BUG-4701）共用的唯一行构造口径。
  static EpubBooksCompanion bookRowFor({
    required String bookKey,
    required String title,
    required String coverRel,
    required String bookDir,
    required int pageCount,
    required int importedAt,
    int? sourceId,
    String? sourceMetadata,
  }) {
    return EpubBooksCompanion.insert(
      bookKey: bookKey,
      title: title,
      coverPath: Value(coverRel),
      epubPath: MangaStorage.kMangaJsonFileName,
      extractDir: rootRegistry.toStored(bookDir),
      chapterCount: pageCount,
      chaptersJson: '[]',
      importedAt: importedAt,
      format: Value(BookFormat.manga.dbValue),
      // mangaReadingMode 留 absent(null)：跟随阅读器自动判定（P1-L4 契约）。
      sourceId: sourceId != null ? Value(sourceId) : const Value.absent(),
      sourceMetadata: sourceMetadata != null
          ? Value(sourceMetadata)
          : const Value.absent(),
    );
  }

  /// 把盘上已有、但没有书库行的本地漫画书目录 [bookDir]（`manga.json` + `images/`，
  /// 即 [copyMangaArtifacts] 的产物）重新登记成书（BUG-4701）。[bookKey] 由调用方
  /// 给定（= 目录名），不重新派生。页数 = `manga.json` 的页数，封面 = 第一页（与
  /// [copyMangaArtifacts] 返回的 coverRel 同一规则）。`manga.json` 缺失 / 无页抛
  /// [MangaImportException]。
  static Future<String> registerExistingBookDir({
    required FushiDatabase db,
    required String bookKey,
    required String title,
    required String bookDir,
  }) async {
    final File jsonFile = File(
      p.join(bookDir, MangaStorage.kMangaJsonFileName),
    );
    if (!jsonFile.existsSync()) {
      throw MangaImportException('Manga JSON not found: ${jsonFile.path}');
    }
    final MokuroPayload payload = await readMangaJsonInBackground(
      jsonFile.path,
    );
    if (payload.images.isEmpty) {
      throw const MangaImportException('Manga JSON has no pages');
    }
    // 插行持落位锁，理由同 `EpubImporter.registerExtractedBook`：不让登记插进并发
    // 导入的「判归属 → 挪目录」中间。
    return EpubStorage.withBookPlacementLock(
      () => db.insertEpubBook(
        bookRowFor(
          bookKey: bookKey,
          title: title,
          coverRel: payload.images.first.url,
          bookDir: bookDir,
          pageCount: payload.images.length,
          importedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      ),
    );
  }

  /// mokuro 0.1 旧版产物 [htmlPath]（`<父>/<卷名>.html`）→ 一份 `.mokuro` 形状的
  /// JSON 文本（见 `mokuro_legacy_html.dart`）。
  ///
  /// 页序与 mokuro 一致：卷目录 `<父>/<卷名>/` 下的页图按自然序枚举（与
  /// [payloadFromImageFolder] 同一个 [enumerateMangaPages]）；每页的文字层取
  /// `<父>/_ocr/<卷名>/<页相对路径去扩展名>.json`，宽高 / 框原样搬过来，`img_path`
  /// 写成相对 `.html` 所在目录的 `<卷名>/<页>`（`.mokuro` 惯例 A），于是下游的页图根
  /// 解析、逐页校验、拷贝与普通 `.mokuro` 卷逐字节同构。某页没有 JSON（mokuro 半途
  /// 失败）时该页照常入卷、文字层为空、宽高从页图头部探测——少一页字好过整卷失败。
  ///
  /// 卷目录或 `_ocr/<卷名>/` 不在，抛 [MangaImportException] 并指出缺的是哪个目录。
  static Future<String> legacyMokuroJson(String htmlPath) async {
    final Directory imageDir = Directory(legacyMokuroImageDir(htmlPath));
    final Directory ocrDir = Directory(legacyMokuroOcrDir(htmlPath));
    for (final Directory required in <Directory>[imageDir, ocrDir]) {
      if (!required.existsSync()) {
        throw MangaImportException(
          'Not a mokuro volume: missing folder ${required.path}',
        );
      }
    }
    final String volumeName = p.basename(imageDir.path);
    final List<MangaOcrPageFile> files = enumerateMangaPages(imageDir);
    if (files.isEmpty) {
      throw MangaImportException(
        'Manga image folder has no pages: ${imageDir.path}',
      );
    }
    final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
    for (final MangaOcrPageFile page in files) {
      final File json = File(
        p.joinAll(<String>[
          ocrDir.path,
          ...legacyMokuroPageJsonRel(page.relativeUrl).split('/'),
        ]),
      );
      Map<String, Object?>? ocr;
      if (json.existsSync()) {
        final Object? decoded = jsonDecode(await json.readAsString());
        if (decoded is Map) ocr = decoded.cast<String, Object?>();
      }
      final Object? width = ocr?['img_width'];
      final Object? height = ocr?['img_height'];
      final MokuroSize size =
          width is num && height is num && width > 0 && height > 0
          ? MokuroSize(width.toDouble(), height.toDouble())
          : await pageSizeOfFile(page.file, page.relativeUrl);
      final Object? blocks = ocr?['blocks'];
      pages.add(<String, Object?>{
        'img_path': '$volumeName/${page.relativeUrl}',
        'img_width': size.width,
        'img_height': size.height,
        'blocks': blocks is List ? blocks : const <Object?>[],
      });
    }
    return jsonEncode(<String, Object?>{
      ...legacyMokuroRoot(htmlPath),
      'pages': pages,
    });
  }

  /// 把相对 [rawUrl]（正斜杠或反斜杠）解析成 [srcDirPath] 下的源图 [File]。
  ///
  /// 公开是因为「造出一个 mokuro 卷目录」与「读一个 mokuro 卷目录」必须是同一套
  /// 口径：[MangaArchiveImporter] 把压缩包里的页图铺进临时目录时，如果另用一套
  /// 路径派生（例如 `MangaStorage.sanitizeRelSegments`——它会剥掉前导 `images/`
  /// 段、还会改写 Windows 非法字符），铺出来的文件名在读取侧永远找不到，整卷导入
  /// 必报 `Missing manga page image`。写入方与读取方共用本函数即消除该错位。
  static File mokuroPageFile(String srcDirPath, String rawUrl) =>
      File(p.joinAll(<String>[srcDirPath, ...rawUrl.split(RegExp(r'[\\/]+'))]));

  /// 从 mokuro 顶层 `title` + `volume` 派生显示标题（进而派生 bookKey）。组合 `title volume`
  /// 让同系列不同卷得到唯一 bookKey（否则两卷 sanitize 后撞主键、被迫加 `(2)` 后缀）。缺 title
  /// 退化文件名（mokuro 惯例文件名即卷名，天然唯一）。
  ///
  /// 公开是给来源库扫描的网络去重预检用（SourceLibraryScanner 先读远端 `.mokuro`
  /// 派生标题、命中已入库即跳过整卷下载）：预检必须与导入器同一套身份派生，
  /// 不允许出现第二套判重规则。
  static String deriveMokuroTitle(
    Map<String, Object?> root,
    String mokuroPath,
  ) {
    final Object? rawTitle = root['title'];
    final Object? rawVolume = root['volume'];
    final String title = rawTitle is String ? rawTitle.trim() : '';
    final String volume = rawVolume is String ? rawVolume.trim() : '';
    final String base = p.basenameWithoutExtension(mokuroPath);
    if (title.isEmpty) return base.isNotEmpty ? base : 'manga';
    if (volume.isNotEmpty && !title.contains(volume)) return '$title $volume';
    return title;
  }
}
