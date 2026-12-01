/// 服务端库扫描：把配置里的 `libraries[]` 目录树落进服务端自己的 DB。
///
/// 与 app 的 `SourceLibraryScanner` 走同一条入库路径（`VideoBookRepository` /
/// `EpubImporter`），所以客户端经 `/api/library/videos` / `/books` 看到的行与
/// 本机导入的一模一样。漫画根（kind=manga）走引擎 `MangaImporter` /
/// `MangaArchiveImporter`：`.mokuro` 卷、单文件卷（cbz / zip / rar …）与纯页图目录，
/// 卷归组规则与 app 共用引擎 `planMangaFolders`。
///
/// 书 / 漫画根同样登记一行 `media_sources`（kind = book / manga），入库行带 `sourceId`，
/// 并在来源扫描索引（引擎 `BookSourceIndex`）里记下「源相对路径 → 书 uid」——书 / 漫画
/// 导入会把正文拷进 `fushi_books/`，行里记不住源文件，没有这张索引就判不出源文件被删。
///
/// 有声书根（kind=audiobook）：每个「含音频的目录」（`CD1` / `Disc 2` 这类分碟子目录并进
/// 上一层）或库根下散放的单个音频文件算一本，目录里可选的 EPUB / 字幕一起交给引擎同一套
/// 判据（`classifyDiscoveryDirectory`，与代下载入库同源）：EPUB + 字幕 + 音频走对齐落库
/// （`alignAndPersistAudiobook`），字幕 + 音频成独立字幕书（`importStandaloneSubtitleBook`），
/// 只有音频的记进 [ScanSummary.audiobooksNeedSubtitle]——服务端扫描不自动转录（原因见
/// `docs/agent/server-parity-gaps.md`）。音频是**引用导入**（留在库根、库里记原路径），
/// 不像代下载那样拷进数据目录。正文行同样带 `sourceId`、记进来源扫描索引，对账与书根同一套。
///
/// 视频根与 app 的本地视频来源同构：每个根登记一行 `media_sources`（本地、递归），
/// 入库行带 `sourceId`，入库后按引擎 `VideoFolderGroupCoordinator` 把分集归成作品
/// 合集、`VideoSourceMetadataIndexer` 吃进 NFO。刮削计划器（`VideoSourceWorkPlanner`）
/// 只认「带 sourceId 的行 + 合集成员关系」，以前服务端扫描两样都不写，所以扫进来的
/// 视频永远规划不出作品、也就永远不会被刮削。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show kLearningLanguageCode;
import 'package:fushi_engine/media/collections/library_organize/library_organize_service.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_facts.dart'
    show organizeEntryKeysAddedSince;
import 'package:fushi_engine/media/collections/library_organize/library_organize_plan.dart'
    show OrganizeTrigger;
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart';
import 'package:fushi_engine/media/audiobook/book_audiobook_pairing.dart'
    show isAudiobookDiscFolderName;
import 'package:fushi_engine/media/audiobook/srt_book_reimport.dart';
import 'package:fushi_engine/media/audiobook/standalone_subtitle_book.dart';
import 'package:fushi_engine/media/collections/book_series_grouper.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi_engine/media/discovery/import/discovery_engine_importers.dart'
    show audiobookTitleForAudioPaths;
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';
import 'package:fushi_engine/media/manga/manga_archive_importer.dart';
import 'package:fushi_engine/media/manga/manga_archive_probe.dart';
import 'package:fushi_engine/media/manga/manga_folder_plan.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi_engine/media/media_extensions.dart';
import 'package:fushi_engine/media/source_library/book_library_prune.dart';
import 'package:fushi_engine/media/source_library/library_prune_guard.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/metadata/video_source_metadata_indexer.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart';
import 'package:fushi_engine/media/video/video_folder_group_coordinator.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_library_prune.dart';
import 'package:fushi_engine/media/video/video_sidecar.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_server/src/server_language.dart';

/// 有声书根登记在 `media_sources.mediaKind` 里的串。共享枚举 `SourceLibraryKind` 没有
/// 有声书（加一个值要改 app 里所有穷举 switch），而这一行只有服务端自己读，所以按原样
/// 串落库；app 侧 `SourceLibraryKind.tryParse` 对它返回 null，与其它未知种类同样跳过。
const String kAudiobookSourceMediaKind = 'audiobook';

class ScanSummary {
  int videosAdded = 0;
  int videosSkipped = 0;
  int booksAdded = 0;
  int booksSkipped = 0;
  int mangaAdded = 0;
  int mangaSkipped = 0;
  int audiobooksAdded = 0;
  int audiobooksSkipped = 0;

  /// 已导入的有声书目录里音频 / 字幕变了、就地更新的书数（补章节、换字幕）。
  int audiobooksUpdated = 0;

  /// 有声书根里只有音频、没有字幕的书数（没导入：服务端扫描不自动转录）。
  int audiobooksNeedSubtitle = 0;

  /// 扫描对账回收的失效视频条目数（行还在、文件已消失）。
  int videosPruned = 0;

  /// 扫描对账回收的失效书 / 漫画卷数（源文件已消失）。
  int booksPruned = 0;
  int mangaPruned = 0;
  int audiobooksPruned = 0;

  /// 被护栏（库根不存在 / 失效占比过高）或刮削租约拦下的库根数。
  int pruneSkipped = 0;

  /// 对账相关的说明（护栏拦下原因等），与 [errors] 分开：这些不是失败。
  final List<String> pruneNotes = <String>[];
  final List<String> errors = <String>[];

  /// 这次扫描处理成了的条目数：新入库、已在库（跳过）、就地更新、对账回收、
  /// 看过但缺字幕没导入的有声书。[errors] 非空而这里是 0 = 扫描什么都没做成
  /// （扫描任务据此判 failed，见 `scanTaskOutcome`）。
  int get handledItems =>
      videosAdded +
      videosSkipped +
      videosPruned +
      booksAdded +
      booksSkipped +
      booksPruned +
      mangaAdded +
      mangaSkipped +
      mangaPruned +
      audiobooksAdded +
      audiobooksSkipped +
      audiobooksUpdated +
      audiobooksPruned +
      audiobooksNeedSubtitle;

  @override
  String toString() =>
      'videos +$videosAdded (skipped $videosSkipped, pruned $videosPruned), '
      'books +$booksAdded (skipped $booksSkipped${booksPruned > 0 ? ', pruned $booksPruned' : ''}), '
      'manga +$mangaAdded (skipped $mangaSkipped${mangaPruned > 0 ? ', pruned $mangaPruned' : ''}), '
      '${audiobooksAdded + audiobooksSkipped + audiobooksUpdated + audiobooksPruned + audiobooksNeedSubtitle > 0 ? 'audiobooks +$audiobooksAdded (skipped $audiobooksSkipped'
                '${audiobooksUpdated > 0 ? ', updated $audiobooksUpdated' : ''}'
                '${audiobooksPruned > 0 ? ', pruned $audiobooksPruned' : ''}'
                '${audiobooksNeedSubtitle > 0 ? ', need subtitle $audiobooksNeedSubtitle' : ''}), ' : ''}'
      'errors ${errors.length}'
      '${pruneSkipped > 0 ? ', prune-skipped $pruneSkipped' : ''}';
}

/// 一个书 / 漫画根的扫描产物：来源、索引、磁盘上现存的源（索引键形态）与导入前已被
/// 认领的书 uid（对账基线）。
class _BookScan {
  _BookScan({
    required this.source,
    required this.index,
    required this.found,
    required this.baselineUids,
  });

  final SourceLibraryRow source;
  final BookSourceIndex index;
  final Set<String> found;
  final Set<String> baselineUids;

  /// 本轮枚举出的全部源（索引键形态）。重复判据（`isDuplicateSourceBook`）据此分辨
  /// 「同名书是本来源里另一个仍在场的文件导进来的」与「是这个源自己的旧行」。
  final Set<String> present = <String>{};
}

/// 一个视频根的扫描产物：磁盘上现存的归一路径 + 导入前已在库的行 uid（对账基线）。
class _VideoScan {
  _VideoScan({required this.found, required this.baselineBookUids});

  final Set<String> found;
  final Set<String> baselineBookUids;
}

class LibraryScanner {
  LibraryScanner({
    required this.db,
    required this.subtitleLanguage,
    this.extractCovers = true,
    this.pruneMissing = true,
    this.pruneThreshold = const LibraryPruneThreshold(),
    this.pruneForce = false,
    this.organizer,
  }) : _videos = VideoBookRepository(db);

  final FushiDatabase db;

  /// 配置 `subtitle_language`；空串 = 自动（视频按各自语言链挑，见 BUG-5465）。
  final String subtitleLanguage;

  /// 有声书挑字幕用的语言：配置留空（自动）时退到学习语言——有声书行在扫描时还没有
  /// 自己的语言可跟，与 app 本机导入（`kLearningLanguageCode`）同一个默认。
  String get _audiobookSubtitleLanguage => subtitleLanguage.trim().isEmpty
      ? kLearningLanguageCode
      : subtitleLanguage;
  final bool extractCovers;

  /// 扫描后是否对账回收「文件已消失」的视频 / 书 / 漫画条目（默认开）。
  ///
  /// 关掉只是不做清理，导入行为一个字不变；但库里会继续留着失效条目。
  final bool pruneMissing;
  final LibraryPruneThreshold pruneThreshold;

  /// 越过护栏阈值也照删（危险：库根整体不可达时会批量误删）。
  final bool pruneForce;
  final VideoBookRepository _videos;

  /// 扫描后对本轮新入库、规则归不了组的条目跑一次自动 AI 整理（spec
  /// `docs/specs/2026-10-20-ai-library-organize-design.md` §10.2）；null = 不整理
  /// （yaml `ai.library_organize` 没开）。
  final LibraryOrganizeService? organizer;

  /// 本轮新入库的成员行键（`mediaType NUL entryKey`），按库页域分。
  final Map<CollectionShelfDomain, Set<String>> _newMembers =
      <CollectionShelfDomain, Set<String>>{};

  Future<ScanSummary> scanAll(List<LibraryRootConfig> roots) async {
    final ScanSummary summary = ScanSummary();
    for (final LibraryRootConfig root in roots) {
      if (!root.enabled) continue;
      final Directory dir = Directory(root.path);
      if (!await dir.exists()) {
        summary.errors.add(
          tr(
            '${root.id}: 目录不存在 ${root.path}',
            '${root.id}: directory does not exist ${root.path}',
          ),
        );
        continue;
      }
      switch (root.kind) {
        case 'video':
          final _VideoScan scan = await _scanVideos(dir, root, summary);
          if (pruneMissing) await _pruneVideoRoot(dir, root.id, scan, summary);
        case 'book':
          final _BookScan scan = await _scanBooks(dir, root, summary);
          if (pruneMissing) {
            await _pruneBookRoot(
              dir,
              root.id,
              SourceLibraryKind.book,
              scan,
              summary,
            );
          }
          await _groupBookSeries(summary);
        case 'manga':
          final _BookScan scan = await _scanManga(dir, root, summary);
          if (pruneMissing) {
            await _pruneBookRoot(
              dir,
              root.id,
              SourceLibraryKind.manga,
              scan,
              summary,
            );
          }
          await _groupBookSeries(summary);
        case kAudiobookSourceMediaKind:
          final _BookScan scan = await _scanAudiobooks(dir, root, summary);
          if (pruneMissing) {
            await _pruneAudiobookRoot(dir, root.id, scan, summary);
          }
        default:
          // 配置加载（`LibraryRootConfig.fromYaml`）已拒绝未知 kind；这里只防手搓的配置对象。
          summary.errors.add(
            '${root.id}: ${unsupportedLibraryKindMessage(root.kind)}',
          );
      }
    }
    await _organizeNewEntries(summary);
    engineLog.logDiagnostic('LibraryScanner', 'scan done: $summary');
    return summary;
  }

  Future<void> _organizeNewEntries(ScanSummary summary) async {
    final LibraryOrganizeService? service = organizer;
    if (service == null) return;
    for (final CollectionShelfDomain domain in const <CollectionShelfDomain>[
      CollectionShelfDomain.books,
      CollectionShelfDomain.manga,
      CollectionShelfDomain.video,
    ]) {
      // 本轮新入库的 + 上次**跑完**的自动整理之后入库、还没处理到的（被失败 /
      // 取消截断的那批不丢，下一轮扫描接着整理）。从没跑完过时只看本轮新的——打开
      // 开关不会把整个库发给 AI。
      final int? last = await service.lastCompletedAutoRunStartedAt(domain);
      final Set<String> keys = <String>{
        ...?_newMembers[domain],
        if (last != null)
          ...await organizeEntryKeysAddedSince(db, domain, last),
      };
      if (keys.isEmpty) continue;
      final MapEntry<CollectionShelfDomain, Set<String>> e =
          MapEntry<CollectionShelfDomain, Set<String>>(domain, keys);
      try {
        final LibraryOrganizeResult r = await service.run(
          e.key,
          trigger: OrganizeTrigger.auto,
          onlyEntryKeys: e.value,
        );
        if (r.status == LibraryOrganizeStatus.failed) {
          summary.errors.add(
            tr(
              'AI 整理（${e.key.name}）中止: ${r.error}',
              'AI organizing (${e.key.name}) aborted: ${r.error}',
            ),
          );
        }
      } catch (err, stack) {
        summary.errors.add(
          tr(
            'AI 整理（${e.key.name}）失败: $err',
            'AI organizing (${e.key.name}) failed: $err',
          ),
        );
        engineLog.log('LibraryScanner.organize', err, stack);
      }
    }
    _newMembers.clear();
  }

  /// 扫描一个视频根，返回**磁盘上现存**的视频文件路径集合（归一）与导入前已在库
  /// 的行 uid（对账的基线），供对账复用。
  Future<_VideoScan> _scanVideos(
    Directory dir,
    LibraryRootConfig root,
    ScanSummary summary,
  ) async {
    final SourceLibraryRow source = await _ensureSource(
      dir,
      root,
      SourceLibraryKind.video.dbValue,
    );
    final List<String> createdPaths = <String>[];
    final List<File> files = <File>[];
    await for (final FileSystemEntity e in dir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (e is! File) continue;
      if (!_isVideo(e.path)) continue;
      files.add(e);
    }
    files.sort((File a, File b) => a.path.compareTo(b.path));
    final List<VideoBookRow> existingRows = await _videos.listAll();
    // 导入前已在库的行 uid（对账的基线）。
    final Set<String> baselineKeys = <String>{
      for (final VideoBookRow r in existingRows) r.bookUid,
    };
    final Set<String> found = <String>{
      for (final File file in files) normalizeVideoPath(file.path),
    };
    // 身份（同路径复用 / 搬家 / 新建）由入库单一入口定；已在库的无归属行不被本源认领
    // （与 app 来源扫描同一口径）。
    final List<VideoAdmissionOutcome> outcomes = await VideoLibraryIntake(db)
        .admitLocalFiles(
          <LocalVideoFileAdmission>[
            for (final File file in files)
              LocalVideoFileAdmission(
                path: file.path,
                prepare: (String bookUid, VideoBookRow? existing) async {
                  final String? sidecar = await findSidecarSubtitle(
                    file.path,
                    langCode: subtitleLanguage,
                  );
                  return VideoRowDraft(
                    title: p.basenameWithoutExtension(file.path),
                    fields: VideoBooksCompanion(
                      subtitleSource: Value<String?>(sidecar),
                      subtitleFormat: Value<String?>(
                        sidecar == null
                            ? null
                            : p
                                  .extension(sidecar)
                                  .replaceFirst('.', '')
                                  .toLowerCase(),
                      ),
                      embeddedSubtitleTrack: sidecar == null
                          ? const Value<int?>(0)
                          : const Value<int?>(null),
                    ),
                  );
                },
              ),
          ],
          sourceId: source.id,
          claim: VideoSourceClaim.newRowsOnly,
        );
    for (final VideoAdmissionOutcome outcome in outcomes) {
      switch (outcome) {
        case VideoAdmissionFailed(
          :final Object error,
          :final StackTrace stackTrace,
        ):
          summary.errors.add('${outcome.requestedPath}: $error');
          engineLog.log('LibraryScanner.video', error, stackTrace);
        case VideoAdmitted(isNew: false):
          summary.videosSkipped++;
        case VideoAdmitted(:final String bookUid):
          createdPaths.add(outcome.requestedPath);
          summary.videosAdded++;
          (_newMembers[CollectionShelfDomain.video] ??= <String>{}).add(
            '${MediaKind.video.dbValue}\u0000$bookUid',
          );
          if (extractCovers) {
            try {
              final String? cover = await extractVideoCover(
                videoPath: outcome.requestedPath,
                bookUid: bookUid,
              );
              if (cover != null) await _videos.updateCover(bookUid, cover);
            } catch (e, stack) {
              summary.errors.add('${outcome.requestedPath}: $e');
              engineLog.log('LibraryScanner.video', e, stack);
            }
          }
      }
    }
    await _organizeVideoSource(
      source,
      <String>[for (final File file in files) file.path],
      createdPaths,
      summary,
    );
    return _VideoScan(found: found, baselineBookUids: baselineKeys);
  }

  /// 库根 [path] 已登记的本地 `media_sources` 行（按 [kind] + 归一后的绝对路径）；没有返回 null。
  static Future<SourceLibraryRow?> findLocalSource(
    FushiDatabase db,
    String path,
    SourceLibraryKind kind,
  ) => findLocalSourceByMediaKind(db, path, kind.dbValue);

  /// 同 [findLocalSource]，按 `media_sources.mediaKind` 落库串查（有声书根是
  /// [kAudiobookSourceMediaKind]，不在共享枚举里）。
  static Future<SourceLibraryRow?> findLocalSourceByMediaKind(
    FushiDatabase db,
    String path,
    String mediaKind,
  ) async {
    final String rootPath = p.normalize(Directory(path).absolute.path);
    for (final SourceLibraryRow row in await db.getMediaSourcesByKind(
      mediaKind,
    )) {
      if (row.transport == 'local' &&
          p.equals(p.normalize(row.rootPath), rootPath)) {
        return row;
      }
    }
    return null;
  }

  /// 库根 → 一行本地 `media_sources`（按 kind + 归一后的绝对路径复用）。标签取库根 id。
  Future<SourceLibraryRow> _ensureSource(
    Directory dir,
    LibraryRootConfig root,
    String mediaKind,
  ) async {
    final SourceLibraryRow? existing = await findLocalSourceByMediaKind(
      db,
      dir.path,
      mediaKind,
    );
    if (existing != null) return existing;
    final String rootPath = p.normalize(dir.absolute.path);
    final int id = await db.insertMediaSource(
      MediaSourcesCompanion(
        label: Value(root.id),
        mediaKind: Value(mediaKind),
        transport: const Value('local'),
        rootPath: Value(rootPath),
        recursive: const Value(true),
        createdAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    return (await db.getMediaSourceById(id))!;
  }

  /// 入库之后的整理，与 app `SourceLibraryScanner` 视频分支同序：归组（顺带把存量
  /// 无来源的行回填到本来源）→ NFO 索引 → 记来源扫描结果。花絮（`classifyLocalVideoExtra`）
  /// 在作品识别模式下不进归组，由索引器挂到作品上。
  Future<void> _organizeVideoSource(
    SourceLibraryRow source,
    List<String> videoPaths,
    List<String> createdPaths,
    ScanSummary summary,
  ) async {
    String? error;
    try {
      await VideoFolderGroupCoordinator(
        database: db,
        repository: _videos,
      ).groupPaths(
        videoPaths: <String>[
          for (final String path in videoPaths)
            if (source.videoGroupingMode == 'folder' ||
                classifyLocalVideoExtra(path) == null)
              path,
        ],
        createdVideoPaths: createdPaths,
        sourceId: source.id,
        groupingMode: source.videoGroupingMode,
        sourceRoot: source.rootPath,
      );
      if (source.videoGroupingMode != 'folder') {
        await VideoSourceMetadataIndexer(db).index(source);
      }
    } catch (e, stack) {
      error = '$e';
      summary.errors.add(
        tr(
          '${source.label}: 归组 / NFO 索引失败: $e',
          '${source.label}: grouping / NFO indexing failed: $e',
        ),
      );
      engineLog.log('LibraryScanner.organize', e, stack);
    }
    await db.updateMediaSourceScanResult(
      id: source.id,
      mediaCount: createdPaths.length,
      lastScannedAt: DateTime.now(),
      lastScanError: error,
    );
  }

  /// 书 / 漫画根入库后，分卷按系列持久归组（与 app 来源扫描同步，BUG-3441）：
  /// 无头服务端没有书架页，不在这里归，互联 client 拿到的清单就永远不带系列归属。
  Future<void> _groupBookSeries(ScanSummary summary) async {
    try {
      await BookSeriesGrouper(db).groupAll();
    } catch (e, stack) {
      summary.errors.add(
        tr('分卷系列归组失败: $e', 'Volume series grouping failed: $e'),
      );
      engineLog.log('LibraryScanner.groupBookSeries', e, stack);
    }
  }

  /// 对一个视频根做一次对账（见 [pruneMissingVideoRows]）。
  ///
  /// 护栏 / 刮削租约拦下只记 note，不算错误：扫描因环境暂时无法安全清理，不是失败。
  /// 只在**本轮导入前**就在库里的行上判失效：本轮新导入的行文件必然在，把它们算进
  /// 分母会让整库改名 / 搬家（旧行全失效、新行等量入库）刚好卡在比例阈值上放行。
  Future<void> _pruneVideoRoot(
    Directory dir,
    String rootId,
    _VideoScan scan,
    ScanSummary summary,
  ) async {
    final LibraryPruneReport report = await pruneMissingVideoRows(
      repository: _videos,
      root: dir,
      foundPaths: scan.found,
      baselineBookUids: scan.baselineBookUids,
      threshold: pruneThreshold,
      force: pruneForce,
    );
    if (report.skipped) {
      summary.pruneSkipped++;
      summary.pruneNotes.add('$rootId: ${report.skipReason}');
      engineLog.logDiagnostic(
        'LibraryScanner.prune',
        '$rootId: skipped (${report.skipReason})',
      );
      return;
    }
    summary.videosPruned += report.deleted;
    if (report.unreachable > 0) {
      summary.pruneNotes.add(
        '$rootId: kept ${report.unreachable} missing video row(s) under an '
        'empty or unreadable folder (unmounted disk?)',
      );
    }
    if (report.missing > 0) {
      engineLog.logDiagnostic(
        'LibraryScanner.prune',
        '$rootId: removed ${report.deleted} of ${report.missing} stale video row(s)',
      );
    }
    for (final String e in report.errors) {
      summary.errors.add('$rootId: prune: $e');
      engineLog.logDiagnostic('LibraryScanner.prune', '$rootId: $e');
    }
  }

  /// 对一个书 / 漫画根做一次对账（见引擎 `pruneMissingBookRows`）。护栏同视频根；
  /// 只在本轮导入前就被索引认领的书上判失效。
  Future<void> _pruneBookRoot(
    Directory dir,
    String rootId,
    SourceLibraryKind kind,
    _BookScan scan,
    ScanSummary summary,
  ) async {
    final LibraryPruneReport report = await pruneMissingBookRows(
      db: db,
      sourceId: scan.source.id,
      root: dir,
      kind: kind,
      index: scan.index,
      foundRelPaths: scan.found,
      baselineBookUids: scan.baselineUids,
      threshold: pruneThreshold,
      force: pruneForce,
    );
    final String noun = kind == SourceLibraryKind.manga
        ? 'manga volume'
        : 'book';
    if (report.skipped) {
      summary.pruneSkipped++;
      summary.pruneNotes.add('$rootId: ${report.skipReason}');
      engineLog.logDiagnostic(
        'LibraryScanner.prune',
        '$rootId: skipped (${report.skipReason})',
      );
      return;
    }
    if (kind == SourceLibraryKind.manga) {
      summary.mangaPruned += report.deleted;
    } else {
      summary.booksPruned += report.deleted;
    }
    if (report.unreachable > 0) {
      summary.pruneNotes.add(
        '$rootId: kept ${report.unreachable} missing $noun(s) under an '
        'empty or unreadable folder (unmounted disk?)',
      );
    }
    if (report.missing > 0) {
      engineLog.logDiagnostic(
        'LibraryScanner.prune',
        '$rootId: removed ${report.deleted} of ${report.missing} stale $noun(s)',
      );
    }
    for (final String e in report.errors) {
      summary.errors.add('$rootId: prune: $e');
      engineLog.logDiagnostic('LibraryScanner.prune', '$rootId: $e');
    }
  }

  /// 书 / 漫画根扫描的公共前半：登记来源、读索引并丢掉指向已不在库的书的条目，
  /// 记下导入前已被认领的书（对账基线）。
  Future<_BookScan> _beginBookScan(
    Directory dir,
    LibraryRootConfig root,
    String mediaKind,
  ) async {
    final SourceLibraryRow source = await _ensureSource(dir, root, mediaKind);
    final BookSourceIndex index = await BookSourceIndex.load(db, source.id);
    index.retainUids(<String>{
      for (final BookSourceRow r in await loadBookSourceRows(db))
        if (r.uid.isNotEmpty) r.uid,
    });
    return _BookScan(
      source: source,
      index: index,
      found: <String>{},
      baselineUids: index.uids,
    );
  }

  /// 书 / 漫画根扫描的公共后半：落索引、记来源扫描结果；认领不上的同名书如实留痕。
  Future<void> _finishBookScan(
    String rootId,
    _BookScan scan,
    int added,
    int untracked,
  ) async {
    await scan.index.save(db);
    await db.updateMediaSourceScanResult(
      id: scan.source.id,
      mediaCount: added,
      lastScannedAt: DateTime.now(),
      lastScanError: null,
    );
    if (untracked > 0) {
      engineLog.logDiagnostic(
        'LibraryScanner.prune',
        '$rootId: $untracked source(s) match a book owned by another library or a '
            'manual import; they are not tracked and never pruned',
      );
    }
  }

  Future<_BookScan> _scanBooks(
    Directory dir,
    LibraryRootConfig root,
    ScanSummary summary,
  ) async {
    final _BookScan scan = await _beginBookScan(
      dir,
      root,
      SourceLibraryKind.book.dbValue,
    );
    final int addedBefore = summary.booksAdded;
    int untracked = 0;
    final List<String> epubs = await listEpubSourceFiles(dir);
    scan.present.addAll(<String>[
      for (final String path in epubs) bookSourceRelPath(dir.path, path),
    ]);
    for (final String path in epubs) {
      final bool tracked = await _importTracked(
        scan,
        dir,
        path,
        summary,
        isManga: false,
        format: BookFormat.epub,
        sourceFileName: p.basename(path),
        import: (DuplicatePolicy policy) => EpubImporter.importFromPath(
          db: db,
          filePath: path,
          fileName: p.basename(path),
          policy: policy,
          sourceId: scan.source.id,
        ),
      );
      if (!tracked) untracked++;
    }
    await _finishBookScan(
      root.id,
      scan,
      summary.booksAdded - addedBefore,
      untracked,
    );
    return scan;
  }

  /// 漫画根：先逐个导入 `.mokuro` 卷，再导入单文件卷（cbz / zip / rar / cbr / cb7 /
  /// 纯图 EPUB），最后把引擎归组出的纯页图卷目录逐个导入（标题 = 文件名 / 目录名，
  /// 与 app 源库扫描同口径）。重复判据是标题 + 来源路径（`isDuplicateSourceBook`）：
  /// 本来源里另一个仍在场的文件撞了标题时换名另导；单卷失败只记错误，不中断整批。
  ///
  /// 单文件卷走引擎 `MangaArchiveImporter`（rar / cbr / cb7 要 PATH 上有 7-Zip，缺了
  /// 那一卷记错误）。包旁的 `book.mokuro` sidecar 已由归组划给包，导入器自己在包旁
  /// 读它，不再另算一卷。`.zip` / `.epub` 先在后台 isolate 开包确认是页图包，词典包 /
  /// 文字书跳过并记进来源索引的负向表（指纹 = 字节数 + 修改时刻），文件不变就不再重判。
  /// PDF 不收：逐页栅格化在 app 侧（pdfium），服务端没有这条能力。
  Future<_BookScan> _scanManga(
    Directory dir,
    LibraryRootConfig root,
    ScanSummary summary,
  ) async {
    final _BookScan scan = await _beginBookScan(
      dir,
      root,
      SourceLibraryKind.manga.dbValue,
    );
    final int addedBefore = summary.mangaAdded;
    int untracked = 0;
    final MangaFolderPlan plan = planMangaFoldersInDirectory(dir);
    scan.present.addAll(<String>[
      for (final String path in <String>[
        ...plan.mokuroPaths,
        ...plan.carrierPaths,
        ...plan.imageFolders,
      ])
        bookSourceRelPath(dir.path, path),
    ]);
    scan.index.retainRejected(scan.present);
    for (final String mokuroPath in plan.mokuroPaths) {
      final bool tracked = await _importTracked(
        scan,
        dir,
        mokuroPath,
        summary,
        isManga: true,
        format: BookFormat.manga,
        import: (DuplicatePolicy policy) => MangaImporter.importFromMokuroPath(
          db: db,
          mokuroPath: mokuroPath,
          policy: policy,
          sourceId: scan.source.id,
        ),
      );
      if (!tracked) untracked++;
    }
    for (final String carrierPath in plan.carrierPaths) {
      // `.zip` / `.epub` 与词典包 / 文字书同形：与手动导入同一判据开包定性。
      // 已在来源索引里的卷不再开包，由 [_importTracked] 直接按索引跳过；判过「不是
      // 漫画」且内容没变的也不再开包。
      final String rel = bookSourceRelPath(dir.path, carrierPath);
      if (mangaArchiveNeedsContentProbe(carrierPath) &&
          scan.index.uidOf(rel) == null) {
        final String? fingerprint = localSourceContentFingerprint(carrierPath);
        if (scan.index.isRejected(rel, fingerprint)) continue;
        if (!await looksLikeImageArchiveInBackground(carrierPath, db: db)) {
          scan.index.reject(rel, fingerprint);
          continue;
        }
      }
      final bool tracked = await _importTracked(
        scan,
        dir,
        carrierPath,
        summary,
        isManga: true,
        format: BookFormat.manga,
        import: (DuplicatePolicy policy) => MangaArchiveImporter.importArchive(
          db: db,
          archivePath: carrierPath,
          title: p.basenameWithoutExtension(carrierPath),
          policy: policy,
          sourceId: scan.source.id,
        ),
      );
      if (!tracked) untracked++;
    }
    for (final String folder in plan.imageFolders) {
      final bool tracked = await _importTracked(
        scan,
        dir,
        folder,
        summary,
        isManga: true,
        format: BookFormat.manga,
        import: (DuplicatePolicy policy) => MangaImporter.importFromImageFolder(
          db: db,
          imageDirPath: folder,
          // 「系列/卷N」下探出的卷叫「系列名 卷目录名」，与 app 同口径（见引擎
          // MangaSeriesVolume.title）；随后 BookSeriesGrouper 按书名把它们收进系列合集。
          title: plan.imageFolderTitle(folder),
          policy: policy,
          sourceId: scan.source.id,
        ),
      );
      if (!tracked) untracked++;
    }
    await _retireFlattenedSeries(dir, root.id, plan, scan, summary);
    await _finishBookScan(
      root.id,
      scan,
      summary.mangaAdded - addedBefore,
      untracked,
    );
    return scan;
  }

  /// 旧版把 `系列/卷N/页图` 的整个系列目录导成一本；本轮拆出的分卷全部在库后回收那本
  /// 合订本（引擎 `retireFlattenedMangaSeries`，与 app 来源扫描同一份）。它的源目录
  /// 还在，对账不会删它，不收就是合订本与分卷各一份。
  Future<void> _retireFlattenedSeries(
    Directory dir,
    String rootId,
    MangaFolderPlan plan,
    _BookScan scan,
    ScanSummary summary,
  ) async {
    final Map<String, List<String>> volumeDirs = plan.seriesVolumeDirs;
    if (volumeDirs.isEmpty) return;
    final ({List<String> retiredUids, List<String> errors}) result =
        await retireFlattenedMangaSeries(
          db: db,
          index: scan.index,
          sourceId: scan.source.id,
          series: <FlattenedMangaSeries>[
            for (final MapEntry<String, List<String>> e in volumeDirs.entries)
              (
                seriesRel: bookSourceRelPath(dir.path, e.key),
                seriesTitle: plan.seriesVolumes[e.value.first]!.seriesTitle,
                volumeRels: <String>[
                  for (final String v in e.value)
                    bookSourceRelPath(dir.path, v),
                ],
              ),
          ],
        );
    summary.mangaPruned += result.retiredUids.length;
    if (result.retiredUids.isNotEmpty) {
      engineLog.logDiagnostic(
        'LibraryScanner.manga',
        '$rootId: retired ${result.retiredUids.length} flattened series book(s) superseded by split volumes',
      );
    }
    for (final String e in result.errors) {
      summary.errors.add('$rootId: retire flattened series: $e');
      engineLog.logDiagnostic('LibraryScanner.manga', '$rootId: $e');
    }
  }

  /// 导入一个书 / 漫画源并登记进来源索引。返回 false 表示这个源撞上了一本
  /// **认领不了**的同名书（别的库根 / 手动导入的）：它不进索引，也就永远不会被对账删。
  ///
  /// 索引里已有该源且书还在库 → 不再导入（此前每轮都重新解压整本再判重复）。
  /// 导入撞上同名书 → 引擎重复判据 `isDuplicateSourceBook`（标题 + 来源路径）：
  /// - 本来源里另一个仍在场的文件已认领那本书 → 不是重复，按 `DuplicatePolicy.suffix()`
  ///   换名另导（`系列A/Vol 1.cbz` 与 `系列B/Vol 1.cbz` 是两卷）；
  /// - 是这个源自己的旧行 → `adoptExistingBookForSource` 认领（旧版扫描进来、没记
  ///   来源的书在这里回填）；
  /// - 别的库根 / 手动导入的书 → 不认领、不导入。
  ///
  /// 单卷失败只记错误，不中断整批。
  Future<bool> _importTracked(
    _BookScan scan,
    Directory dir,
    String sourcePath,
    ScanSummary summary, {
    required bool isManga,
    required BookFormat format,
    String? sourceFileName,
    required Future<String> Function(DuplicatePolicy policy) import,
  }) async {
    final String rel = bookSourceRelPath(dir.path, sourcePath);
    scan.found.add(rel);
    if (scan.index.uidOf(rel) != null) {
      isManga ? summary.mangaSkipped++ : summary.booksSkipped++;
      return true;
    }
    Future<void> record(String bookKey) async {
      final String? uid = await bookUidForKey(db, bookKey);
      if (uid != null) {
        scan.index.put(rel, uid);
        (_newMembers[isManga
                    ? CollectionShelfDomain.manga
                    : CollectionShelfDomain.books] ??=
                <String>{})
            .add('${MediaKind.epub.dbValue}\u0000$uid');
      }
      isManga ? summary.mangaAdded++ : summary.booksAdded++;
    }

    try {
      String? duplicateTitle;
      try {
        await record(await import(const DuplicatePolicy.skip()));
      } on DuplicateImportCancelledException catch (dup) {
        duplicateTitle = dup.title;
      }
      if (duplicateTitle == null) return true;
      final SourceDuplicateVerdict verdict = await isDuplicateSourceBook(
        db: db,
        index: scan.index,
        sourceId: scan.source.id,
        rel: rel,
        proposedTitle: duplicateTitle,
        format: format,
        presentRels: scan.present,
        sourceFileName: sourceFileName,
      );
      if (verdict.kind == SourceDuplicateKind.otherSourceFile) {
        await record(await import(const DuplicatePolicy.suffix()));
        return true;
      }
      isManga ? summary.mangaSkipped++ : summary.booksSkipped++;
      if (verdict.kind != SourceDuplicateKind.sameSource) return false;
      final String? uid = await adoptExistingBookForSource(
        db: db,
        sourceId: scan.source.id,
        proposedTitle: duplicateTitle,
        format: format,
        sourceFileName: sourceFileName,
      );
      if (uid == null) return false;
      scan.index.put(rel, uid);
    } catch (err, stack) {
      summary.errors.add('$sourcePath: $err');
      engineLog.log(
        isManga ? 'LibraryScanner.manga' : 'LibraryScanner.book',
        err,
        stack,
      );
    }
    return true;
  }

  /// 有声书根：按 [planAudiobookFolders] 逐本导入并记进来源索引（键 = 书目录 / 散放
  /// 音频文件的相对路径）。索引里已有、书还在库的不再导入，而是按目录签名
  /// （[_AudiobookFolderState]）判断音频 / 字幕变没变，变了就地更新
  /// （[_refreshAudiobookFolder]）；同名书已在库（别的库根 / 手动导入 / 代下载）一律
  /// 跳过、不认领——那本书不是这个库根导入的，库根不替用户改它。
  /// 单本失败只记错误，不中断整批。
  Future<_BookScan> _scanAudiobooks(
    Directory dir,
    LibraryRootConfig root,
    ScanSummary summary,
  ) async {
    final _BookScan scan = await _beginBookScan(
      dir,
      root,
      kAudiobookSourceMediaKind,
    );
    final int addedBefore = summary.audiobooksAdded;
    int untracked = 0;
    final List<AudiobookFolder> folders = planAudiobookFolders(dir);
    for (final AudiobookFolder folder in folders) {
      final String rel = bookSourceRelPath(dir.path, folder.path);
      scan.found.add(rel);
      scan.present.add(rel);
      final String? trackedUid = scan.index.uidOf(rel);
      if (trackedUid != null) {
        try {
          final bool updated = await _refreshAudiobookFolder(
            dir,
            folder,
            rel,
            trackedUid,
            scan.index,
          );
          if (updated) {
            summary.audiobooksUpdated++;
          } else {
            summary.audiobooksSkipped++;
          }
        } catch (err, stack) {
          summary.errors.add('${folder.path}: $err');
          engineLog.log('LibraryScanner.audiobookRefresh', err, stack);
        }
        continue;
      }
      try {
        final String? bookKey = await _importAudiobookFolder(
          folder,
          scan.source.id,
          summary,
        );
        if (bookKey == null) continue;
        final String? uid = await bookUidForKey(db, bookKey);
        if (uid == null) {
          // 认领不上（没有正文行）：不记索引，也就永远不会被对账删。
          untracked++;
        } else {
          scan.index
            ..put(rel, uid)
            ..putSignature(
              rel,
              _AudiobookFolderState.of(
                dir,
                folder,
                _audiobookSubtitleLanguage,
              ).signature,
            );
        }
        summary.audiobooksAdded++;
      } catch (err, stack) {
        summary.errors.add('${folder.path}: $err');
        engineLog.log('LibraryScanner.audiobook', err, stack);
      }
    }
    await _finishBookScan(
      root.id,
      scan,
      summary.audiobooksAdded - addedBefore,
      untracked,
    );
    return scan;
  }

  /// 导入一本有声书，返回正文 bookKey；没导入（只有音频 / 同名书已在库）返回 null 并记数。
  Future<String?> _importAudiobookFolder(
    AudiobookFolder folder,
    int sourceId,
    ScanSummary summary,
  ) async {
    final DiscoveryImportPlan plan = classifyDiscoveryDirectory(
      DiscoveryMediaKind.audiobook,
      folder.files,
      subtitleLangCode: _audiobookSubtitleLanguage,
    );
    switch (plan) {
      case AlignAudiobookPlan():
        final String bookKey;
        try {
          bookKey = await EpubImporter.importFromPath(
            db: db,
            filePath: plan.contentPath,
            fileName: p.basename(plan.contentPath),
            policy: const DuplicatePolicy.skip(),
            sourceId: sourceId,
          );
        } on DuplicateImportCancelledException {
          summary.audiobooksSkipped++;
          return null;
        }
        try {
          final EpubBookRow? row = await db.getEpubBook(bookKey);
          await alignAndPersistAudiobook(
            db: db,
            audiobookRepo: AudiobookRepository(db),
            bookKey: bookKey,
            title: row?.title ?? folder.title,
            author: row?.author,
            subtitlePath: plan.subtitlePath,
            audioPaths: plan.audioPaths,
            copyAudio: false,
          );
        } catch (_) {
          // 对齐没落成：撤掉刚导入的正文，别留一本没有音频的「有声书」，下轮扫描再试。
          await _rollBackBook(bookKey);
          rethrow;
        }
        return bookKey;
      case SubtitleAudiobookPlan():
        final SrtBook book;
        try {
          book = await importStandaloneSubtitleBook(
            db: db,
            repo: SrtBookRepository(db),
            title: folder.title,
            subtitlePath: plan.subtitlePath,
            audioPaths: plan.audioPaths,
            copyAudio: false,
            policy: const DuplicatePolicy.skip(),
          );
        } on DuplicateImportCancelledException {
          summary.audiobooksSkipped++;
          return null;
        }
        if (book.bookKey.isEmpty) {
          // 字幕解析不出 cue：引擎照对话框的老规矩落一条没有正文的字幕书，但它没有
          // 正文行、进不了来源索引，库根每扫一次就会再落一条。撤掉、记成错误，字幕
          // 修好后下轮扫描照常导入。
          await rollbackStandaloneSubtitleBook(
            db: db,
            repo: SrtBookRepository(db),
            uid: book.uid,
            bookKey: '',
            savedBook: true,
            persistDir: await AudiobookStorage.ensurePersistDir(book.uid),
          );
          throw FormatException(
            'subtitle has no cues, not imported: ${plan.subtitlePath}',
          );
        }
        await (db.update(db.epubBooks)
              ..where(($EpubBooksTable t) => t.bookKey.equals(book.bookKey)))
            .write(EpubBooksCompanion(sourceId: Value<int?>(sourceId)));
        return book.bookKey;
      case TranscribeAudiobookPlan():
        summary.audiobooksNeedSubtitle++;
        engineLog.logDiagnostic(
          'LibraryScanner.audiobook',
          '${folder.path}: audio only, no subtitle; not imported',
        );
        return null;
      default:
        return null;
    }
  }

  /// 已导入的有声书目录重扫：签名（[_AudiobookFolderState.signature]）没变就什么都
  /// 不做（只花目录枚举与字幕的一次 stat）；变了才去比库里的行、就地更新，返回是否
  /// 真的改了库。写入一律走 app 同一组引擎入口，不另写服务端变体：
  ///
  /// - EPUB 有声书（有 `audiobooks` 行）：换字幕 = [alignAndPersistAudiobook]（app
  ///   「换字幕」同一函数，连同当前音频清单重新对齐）；只换音频 =
  ///   [replaceAudiobookAudio]（单时间轴字幕 + 多个文件时它按新音频重新对齐、把 cue
  ///   按各文件实测时长重新分配，BUG-4279；其余情况 cue 不动）。
  /// - 独立字幕书：[reimportSrtBook]（字幕书「重新导入」同一函数，换字幕连带按新 cue
  ///   重建正文）。
  ///
  /// 音频一律引用导入（`copyAudio: false`）。删掉的分段随新清单一起消失（整本的音频
  /// 都没了 = 目录不再算书，归对账回收）；进度键（bookKey / 字幕书 uid）不变，播放
  /// 进度按 `replaceAudio` 的判据保留或归零（断点所在文件及其之前的没变就保留）。
  /// 目录里的字幕被删掉时保留库里那份已导入的副本、只跟音频——删字幕不该把一本能读
  /// 的书变哑。目录换了形态（独立字幕书的目录里新放了 EPUB）不转换：只按新清单更新
  /// 音频 / 字幕，EPUB 忽略。
  Future<bool> _refreshAudiobookFolder(
    Directory root,
    AudiobookFolder folder,
    String rel,
    String uid,
    BookSourceIndex index,
  ) async {
    final _AudiobookFolderState state = _AudiobookFolderState.of(
      root,
      folder,
      _audiobookSubtitleLanguage,
    );
    final String? recorded = index.signatureOf(rel);
    if (recorded == state.signature) return false;

    final EpubBookRow? body = await db.getEpubBookByUid(uid);
    if (body == null) return false;
    final String bookKey = body.bookKey;
    final AudiobookRepository audiobookRepo = AudiobookRepository(db);
    final SrtBookRepository srtRepo = SrtBookRepository(db);
    final Audiobook? audiobook = await audiobookRepo.findByBookKey(bookKey);
    final SrtBook? srt = audiobook == null
        ? await srtRepo.findByBookKey(bookKey)
        : null;
    if (audiobook == null && srt == null) {
      // 正文还在、有声书部分已被用户在客户端拆掉：不替用户再挂回去。
      index.putSignature(rel, state.signature);
      return false;
    }
    final List<String> storedAudio =
        (audiobook != null ? audiobook.audioPaths : srt!.audioPaths) ??
        const <String>[];
    bool audioChanged = storedAudio.length != state.audioPaths.length;
    for (int i = 0; !audioChanged && i < storedAudio.length; i++) {
      audioChanged = !p.equals(storedAudio[i], state.audioPaths[i]);
    }
    final String? subtitle = state.subtitlePath;
    final bool subtitleChanged =
        subtitle != null &&
        (recorded != null
            ? !_AudiobookFolderState.sameSubtitle(recorded, state.signature)
            : !await _sameFileBytes(
                subtitle,
                audiobook != null ? audiobook.alignmentPath : srt!.srtPath,
              ));
    if (subtitle == null) {
      engineLog.logDiagnostic(
        'LibraryScanner.audiobook',
        '${folder.path}: no usable subtitle in the folder; '
            'keeping the imported copy',
      );
    }

    if (audiobook != null) {
      if (subtitleChanged) {
        await alignAndPersistAudiobook(
          db: db,
          audiobookRepo: audiobookRepo,
          bookKey: bookKey,
          title: body.title,
          author: body.author,
          subtitlePath: subtitle,
          audioPaths: state.audioPaths,
          copyAudio: false,
        );
      } else if (audioChanged) {
        await replaceAudiobookAudio(
          db: db,
          bookKey: bookKey,
          audioPaths: state.audioPaths,
          copyAudio: false,
        );
      }
    } else if (audioChanged || subtitleChanged) {
      await reimportSrtBook(
        db: db,
        repo: srtRepo,
        uid: srt!.uid,
        audioPaths: audioChanged ? state.audioPaths : null,
        subtitlePath: subtitleChanged ? subtitle : null,
        copyAudio: false,
      );
    }
    index.putSignature(rel, state.signature);
    if (!audioChanged && !subtitleChanged) return false;
    engineLog.logDiagnostic(
      'LibraryScanner.audiobook',
      '${folder.path}: updated in place (audio '
          '${audioChanged ? '${storedAudio.length} -> ${state.audioPaths.length} file(s)' : 'unchanged'}'
          ', subtitle ${subtitleChanged ? 'replaced' : 'unchanged'})',
    );
    return true;
  }

  /// 旧版索引（还没有签名）第一次重扫时判字幕变没变：源字幕与库里那份持久副本逐字节
  /// 比。字幕是 KB～MB 级文本，且只在没有签名的那一次比，之后走签名。副本不在算变了。
  static Future<bool> _sameFileBytes(String source, String copy) async {
    if (copy.isEmpty) return false;
    final File a = File(source);
    final File b = File(copy);
    if (!await a.exists() || !await b.exists()) return false;
    if (await a.length() != await b.length()) return false;
    final List<int> ba = await a.readAsBytes();
    final List<int> bb = await b.readAsBytes();
    for (int i = 0; i < ba.length; i++) {
      if (ba[i] != bb[i]) return false;
    }
    return true;
  }

  Future<void> _rollBackBook(String bookKey) async {
    final EpubBookRow? row = await db.getEpubBook(bookKey);
    await db.deleteEpubBook(bookKey);
    await AudiobookStorage.deletePersistDir(bookKey);
    final String extractDir = row?.extractDir ?? '';
    if (extractDir.isNotEmpty &&
        p.isWithin(await EpubStorage.baseDirectory(), extractDir)) {
      await EpubStorage.deleteBookDir(extractDir);
    }
  }

  Future<void> _pruneAudiobookRoot(
    Directory dir,
    String rootId,
    _BookScan scan,
    ScanSummary summary,
  ) async {
    final LibraryPruneReport report = await pruneAudiobookSource(
      db: db,
      source: scan.source,
      root: dir,
      index: scan.index,
      foundRelPaths: scan.found,
      baselineBookUids: scan.baselineUids,
      threshold: pruneThreshold,
      force: pruneForce,
    );
    if (report.skipped) {
      summary.pruneSkipped++;
      summary.pruneNotes.add('$rootId: ${report.skipReason}');
      engineLog.logDiagnostic(
        'LibraryScanner.prune',
        '$rootId: skipped (${report.skipReason})',
      );
      return;
    }
    summary.audiobooksPruned += report.deleted;
    if (report.unreachable > 0) {
      summary.pruneNotes.add(
        '$rootId: kept ${report.unreachable} missing audiobook(s) under an '
        'empty or unreadable folder (unmounted disk?)',
      );
    }
    for (final String e in report.errors) {
      summary.errors.add('$rootId: prune: $e');
      engineLog.logDiagnostic('LibraryScanner.prune', '$rootId: $e');
    }
  }

  /// 有声书根的对账：书根同一套 `pruneMissingBookRows`（源 = 书目录 / 散放音频文件），
  /// 之后回收被删书在 `<documents>/audiobooks/` 下的持久目录（只放字幕副本；音频是
  /// 引用导入，留在库根原处，不碰）。扫描对账与 admin「移除并清理」共用。
  ///
  /// [foundRelPaths] 不给就按 [planAudiobookFolders] 现场枚举（库根不在 = 空集）。
  static Future<LibraryPruneReport> pruneAudiobookSource({
    required FushiDatabase db,
    required SourceLibraryRow source,
    required Directory root,
    BookSourceIndex? index,
    Set<String>? foundRelPaths,
    Set<String>? baselineBookUids,
    LibraryPruneThreshold threshold = const LibraryPruneThreshold(),
    bool force = false,
  }) async {
    final Set<String> found =
        foundRelPaths ??
        (root.existsSync()
            ? <String>{
                for (final AudiobookFolder f in planAudiobookFolders(root))
                  bookSourceRelPath(root.path, f.path),
              }
            : <String>{});
    // 对账前记下本来源的书各自的持久目录键（对齐书 = bookKey，独立字幕书 = SrtBook uid）。
    final Map<String, List<String>> persistKeys = <String, List<String>>{};
    for (final BookSourceRow row in await loadBookSourceRows(db)) {
      if (row.sourceId != source.id) continue;
      final SrtBookRow? srt = await db.getSrtBookByBookKey(row.bookKey);
      persistKeys[row.bookKey] = <String>[
        row.bookKey,
        if (srt != null && srt.uid.isNotEmpty) srt.uid,
      ];
    }
    final LibraryPruneReport report = await pruneMissingBookRows(
      db: db,
      sourceId: source.id,
      root: root,
      // 只影响护栏文案（源集合已由 found 给出，不会再按 EPUB 枚举）。
      kind: SourceLibraryKind.book,
      index: index,
      foundRelPaths: found,
      baselineBookUids: baselineBookUids,
      threshold: threshold,
      force: force,
    );
    if (report.deleted > 0) {
      for (final MapEntry<String, List<String>> e in persistKeys.entries) {
        if (await db.getEpubBook(e.key) != null) continue;
        for (final String key in e.value) {
          try {
            await AudiobookStorage.deletePersistDir(key);
          } catch (err, stack) {
            engineLog.log('LibraryScanner.audiobookPrune', err, stack);
          }
        }
      }
    }
    return report;
  }

  /// 视频根收录的文件：只收视频容器（[kVideoExtensions]）。纯音频不进视频库
  /// （反馈 QAondMh4M5，判据见 [isAudioOnlyMediaPath] 文档）；服务端暂无音乐库
  /// （`server_config.dart`），视频根里的纯音频不入库。与对账枚举
  /// `enumerateLocalVideoPaths` 同一张表。
  static bool _isVideo(String path) {
    final String ext = p.extension(path).toLowerCase();
    return kVideoExtensions.contains(ext);
  }
}

/// 一个有声书目录此刻的「入库形态」：引擎判据（`classifyDiscoveryDirectory`，与首次
/// 导入同一套）挑出的音频清单（自然序）与字幕，外加廉价的目录签名。
///
/// 签名 = 音频相对路径清单 + 字幕相对路径 + 字幕的「字节数 + 修改时刻」。音频只比
/// 路径、不比内容：音频是引用导入，同名文件被换掉库里本来就指着新文件，不需要动库，
/// 也就不必为几百 MB 的音频算哈希。字幕是导入时拷进持久目录的副本，换了内容必须重新
/// 解析，所以带上它的 stat（不读内容）。EPUB 不进签名：EPUB 有声书换正文是另一回事
/// （重新导入书），重扫不碰。
class _AudiobookFolderState {
  const _AudiobookFolderState({
    required this.audioPaths,
    required this.subtitlePath,
    required this.signature,
  });

  factory _AudiobookFolderState.of(
    Directory root,
    AudiobookFolder folder,
    String subtitleLanguage,
  ) {
    final DiscoveryImportPlan plan = classifyDiscoveryDirectory(
      DiscoveryMediaKind.audiobook,
      folder.files,
      subtitleLangCode: subtitleLanguage,
    );
    final (List<String> audio, String? subtitle) = switch (plan) {
      AlignAudiobookPlan() => (plan.audioPaths, plan.subtitlePath),
      SubtitleAudiobookPlan() => (plan.audioPaths, plan.subtitlePath),
      TranscribeAudiobookPlan() => (plan.audioPaths, null),
      _ => (const <String>[], null),
    };
    return _AudiobookFolderState(
      audioPaths: audio,
      subtitlePath: subtitle,
      signature: jsonEncode(<String, Object?>{
        'audio': <String>[
          for (final String a in audio) bookSourceRelPath(root.path, a),
        ],
        if (subtitle != null) 'sub': bookSourceRelPath(root.path, subtitle),
        if (subtitle != null)
          'subFp': localSourceContentFingerprint(subtitle) ?? '',
      }),
    );
  }

  /// 引擎挑出的音频（绝对路径，播放顺序）。
  final List<String> audioPaths;

  /// 引擎挑出的字幕；目录里没有可用字幕时为 null。
  final String? subtitlePath;

  /// 存进来源索引的签名（[BookSourceIndex.putSignature]）。
  final String signature;

  /// 两份签名里的字幕（路径 + stat）是否相同；读不懂的签名按「变了」处理。
  static bool sameSubtitle(String a, String b) {
    try {
      final Object? ja = jsonDecode(a);
      final Object? jb = jsonDecode(b);
      if (ja is! Map<String, dynamic> || jb is! Map<String, dynamic>) {
        return false;
      }
      return ja['sub'] == jb['sub'] && ja['subFp'] == jb['subFp'];
    } on FormatException {
      return false;
    }
  }
}

/// 有声书根里的一本：[path] 是书目录（或库根下散放的单个音频文件），[files] 是交给
/// `classifyDiscoveryDirectory` 的音频 + 可选 EPUB / 字幕（绝对路径）。
class AudiobookFolder {
  const AudiobookFolder({
    required this.path,
    required this.title,
    required this.files,
  });

  final String path;
  final String title;
  final List<String> files;
}

/// 有声书文件名 / 目录名末尾的 `[ASIN]` 不是书名（与引擎 `audiobookTitleForAudioPaths` 同口径）。
String _stripAsin(String raw) {
  final String title = raw
      .replaceFirst(RegExp(r'\s*\[[A-Z0-9]{10}\]$'), '')
      .trim();
  return title.isEmpty ? raw : title;
}

/// 把有声书根 [root] 划成一本本书（同步枚举、不跟链接、按路径排序）：
/// - 直接含音频文件的目录算一本；目录名形如分碟（引擎 [isAudiobookDiscFolderName]，书架
///   文件夹导入的有声书配对同一条判据）且不在库根
///   正下方时并进上一层（`书名/CD1/01.mp3` + `书名/CD2/…` 是一本「书名」）；
/// - 库根正下方散放的音频文件各算一本，同主名的 EPUB / 字幕跟它走；
/// - 只收音频、EPUB 与字幕（[kDiscoverySubtitleExtensions]）——库根里的 `.txt`
///   说明文件不能被当成正文。没有音频的目录不算书。
List<AudiobookFolder> planAudiobookFolders(Directory root) {
  final String rootPath = p.normalize(root.absolute.path);
  bool isAudio(String path) => AudiobookStorage.audioExtensions.contains(
    p.extension(path).toLowerCase(),
  );
  bool isSide(String path) {
    final String ext = p.extension(path).toLowerCase();
    return ext == '.epub' || kDiscoverySubtitleExtensions.contains(ext);
  }

  final List<String> files = <String>[
    for (final FileSystemEntity e in root.absolute.listSync(
      recursive: true,
      followLinks: false,
    ))
      if (e is File && (isAudio(e.path) || isSide(e.path))) p.normalize(e.path),
  ]..sort();
  final Set<String> audioDirs = <String>{
    for (final String f in files)
      if (isAudio(f) && !p.equals(p.dirname(f), rootPath)) p.dirname(f),
  };
  // 分碟目录的上一层（不是分碟目录 / 就在库根正下方时为 null）。
  String? discParentOf(String dir) {
    final String parent = p.dirname(dir);
    if (p.equals(parent, rootPath) ||
        !isAudiobookDiscFolderName(p.basename(dir))) {
      return null;
    }
    return parent;
  }

  final Set<String> unitDirs = <String>{
    for (final String d in audioDirs) discParentOf(d) ?? d,
  };
  // 目录 → 它所属的书目录（null = 不属于任何一本）：书目录自己，或书目录下的分碟目录。
  String? unitOf(String dir) {
    if (unitDirs.contains(dir)) return dir;
    final String? parent = discParentOf(dir);
    return parent != null && unitDirs.contains(parent) ? parent : null;
  }

  final Map<String, List<String>> byUnit = <String, List<String>>{};
  final List<String> looseAudio = <String>[];
  for (final String f in files) {
    final String dir = p.dirname(f);
    if (p.equals(dir, rootPath)) {
      if (isAudio(f)) looseAudio.add(f);
      continue;
    }
    final String? unit = unitOf(dir);
    if (unit != null) (byUnit[unit] ??= <String>[]).add(f);
  }
  final List<AudiobookFolder> out = <AudiobookFolder>[
    for (final MapEntry<String, List<String>> e in byUnit.entries)
      if (e.value.any(isAudio))
        AudiobookFolder(
          path: e.key,
          title: _stripAsin(p.basename(e.key)),
          files: e.value,
        ),
  ];
  for (final String audio in looseAudio) {
    final String stem = p.basenameWithoutExtension(audio);
    out.add(
      AudiobookFolder(
        path: audio,
        title: audiobookTitleForAudioPaths(<String>[audio]),
        files: <String>[
          audio,
          for (final String f in files)
            if (isSide(f) &&
                p.equals(p.dirname(f), rootPath) &&
                p.basenameWithoutExtension(f) == stem)
              f,
        ],
      ),
    );
  }
  out.sort((AudiobookFolder a, AudiobookFolder b) => a.path.compareTo(b.path));
  return out;
}
