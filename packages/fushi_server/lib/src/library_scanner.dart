/// 服务端库扫描：把配置里的 `libraries[]` 目录树落进服务端自己的 DB。
///
/// 扫描本身与 app 是**同一份实现**（架构重构 E1）：引擎
/// `fushi_engine/media/library_scan/source_library_scanner.dart` 的 [SourceLibraryScanner]，
/// 本文件只做服务端的装配——
///
/// - 每个库根登记一行本地 `media_sources`（按种类 + 归一后的绝对路径复用，标签取库根 id），
///   交给引擎扫；引擎负责列目录、过滤、归类、去重 / 搬家、入库、视频归组与 NFO 索引、
///   书 / 漫画的系列归组、有声书的入库与就地更新、按种类缺失策略的对账。
/// - 服务端宿主 [ServerLibraryScanHost]：只认本地来源、没有 PDF 栅格化与音乐 / 游戏库，
///   缺失策略按种类登记取 `prune`（护栏取自配置 `scan_prune`）。
/// - 扫描后：给本轮新入库的视频抽封面（[extractVideoCover]），再对本轮之后新入库的条目
///   跑一次自动 AI 整理（配置 `ai.library_organize`）。
///
/// 哪些种类能当库根取自种类登记（`SourceLibraryKind.hostedOn(LibraryHost.server)`，
/// [kServerLibraryRootKinds]）。
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show kLearningLanguageCode;
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/collections/library_organize/library_organize_facts.dart'
    show organizeEntryKeysAddedSince;
import 'package:fushi_engine/media/collections/library_organize/library_organize_plan.dart'
    show OrganizeTrigger;
import 'package:fushi_engine/media/collections/library_organize/library_organize_service.dart';
import 'package:fushi_engine/media/library_scan/library_scan_host.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart';
import 'package:fushi_engine/media/source_library/library_prune_guard.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/server_language.dart';
import 'package:path/path.dart' as p;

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

/// 服务端的扫描宿主：本地来源、不报进度的每来源锁、没有 PDF / 音乐 / 游戏能力、
/// 跟随服务端语言的提示文案。
class ServerLibraryScanHost implements LibraryScanHost {
  ServerLibraryScanHost({
    required this.audiobookSubtitleLanguage,
    required this.prune,
  });

  /// 进程内所有服务端扫描共用一把每来源锁（扫描任务与「移除并清理」不交错）。
  static final SourceScanLocks _locks = SourceScanLocks();

  @override
  final String audiobookSubtitleLanguage;

  /// 旧版服务端扫描进来的书没记来源：重扫按「标题 + 源文件名」认领回来。
  @override
  bool get claimsUnsourcedRows => true;

  @override
  final SourceMissingPrune prune;

  @override
  LibraryHost get host => LibraryHost.server;

  @override
  SourceScanActivityPort get activity => _locks;

  @override
  SourceTransportPort get transport => const LocalOnlySourceTransport();

  @override
  Future<void> beforeScan() async {}

  @override
  Future<String?> ensureSourceAccess(SourceLibraryRow source) async => null;

  @override
  String blockedMessage(SourceScanBlock block) => switch (block) {
    SourceScanBlock.sourceRemoved => tr(
      '来源已被移除，未扫描',
      'The library source was removed; not scanned',
    ),
    SourceScanBlock.videoScrapeMaintenance => tr(
      '视频刮削资料正在清理，清理完再扫',
      'Video scrape data is being cleaned up; scan again afterwards',
    ),
  };

  @override
  DelegatedSourceScan? delegatedScanner(SourceLibraryKind kind) => null;

  @override
  PdfImportPort? get pdf => null;

  @override
  PureAudioHandoffPort? get pureAudio => null;

  @override
  Future<void> Function(int collectionId, String discRootPath)?
  get applyDiscArtwork => null;

  /// 服务端的入库后整理在整轮扫描后统一跑（[LibraryScanner] 的自动 AI 整理）。
  @override
  void onVideoGrouped(List<int> collectionIds) {}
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

  /// 配置 `subtitle_language`；空串 = 自动。
  final String subtitleLanguage;

  /// 有声书挑字幕用的语言：配置留空（自动）时退到学习语言——有声书行在扫描时还没有
  /// 自己的语言可跟，与 app 本机导入（`kLearningLanguageCode`）同一个默认。
  String get _audiobookSubtitleLanguage => subtitleLanguage.trim().isEmpty
      ? kLearningLanguageCode
      : subtitleLanguage;
  final bool extractCovers;

  /// 扫描后是否对账回收「文件已消失」的条目（默认开）。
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

  late final SourceLibraryScanner _engine = SourceLibraryScanner(
    db,
    host: ServerLibraryScanHost(
      audiobookSubtitleLanguage: _audiobookSubtitleLanguage,
      prune: SourceMissingPrune(
        enabled: pruneMissing,
        threshold: pruneThreshold,
        force: pruneForce,
      ),
    ),
    // 服务端扫描不自动转录（原因见 `docs/agent/server-parity-gaps.md`）。
    transcribeAudiobook: null,
  );

  Future<ScanSummary> scanAll(List<LibraryRootConfig> roots) async {
    final ScanSummary summary = ScanSummary();
    final int scanStartedAt = DateTime.now().millisecondsSinceEpoch;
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
      final SourceLibraryKind? kind = SourceLibraryKind.tryParse(root.kind);
      if (kind == null || !kind.isHostedOn(LibraryHost.server)) {
        // 配置加载（`LibraryRootConfig.fromYaml`）已拒绝这类 kind；这里只防手搓的配置对象。
        summary.errors.add(
          '${root.id}: ${unsupportedLibraryKindMessage(root.kind)}',
        );
        continue;
      }
      final SourceLibraryRow source = await _ensureSource(dir, root, kind);
      final SourceScanSummary result = await _engine.scan(source);
      _record(root.id, kind, result, summary);
      if (extractCovers && result.newVideoUids.isNotEmpty) {
        await _extractCovers(result.newVideoUids, summary);
      }
    }
    await _organizeNewEntries(summary, scanStartedAt);
    engineLog.logDiagnostic('LibraryScanner', 'scan done: $summary');
    return summary;
  }

  /// 移除库根前的 force 对账（admin「移除并清理」）：与扫描同一份枚举判据（引擎
  /// [SourceLibraryScanner.purgeMissing]）。该根从没被扫描过（没有来源行）时书 / 漫画 /
  /// 有声书没有可清理的条目。
  Future<LibraryPruneReport> purgeRoot(LibraryRootConfig root) async {
    final SourceLibraryKind? kind = SourceLibraryKind.tryParse(root.kind);
    if (kind == null || !kind.isHostedOn(LibraryHost.server)) {
      throw FormatException(
        'library "${root.id}": ${unsupportedLibraryKindMessage(root.kind)}',
      );
    }
    final SourceLibraryRow? source = await findLocalSource(db, root.path, kind);
    return _engine.purgeMissing(
      kind: kind,
      rootPath:
          source?.rootPath ?? p.normalize(Directory(root.path).absolute.path),
      sourceId: source?.id,
      recursive: source?.recursive ?? true,
      force: true,
    );
  }

  /// 引擎一个库根的扫描结论 → 服务端摘要计数。
  void _record(
    String rootId,
    SourceLibraryKind kind,
    SourceScanSummary result,
    ScanSummary summary,
  ) {
    final int added = result.importedMediaCount;
    // 发现了、但本轮没新入库的（已在库 / 同名书已在别处 / 不是漫画）。
    int skippedOf(int handled) =>
        math.max(0, result.discoveredPaths.length - handled);
    switch (kind) {
      case SourceLibraryKind.video:
        summary.videosAdded += added;
        summary.videosSkipped += skippedOf(added);
      case SourceLibraryKind.book:
        summary.booksAdded += added;
        summary.booksSkipped += skippedOf(added);
      case SourceLibraryKind.manga:
        summary.mangaAdded += added;
        summary.mangaSkipped += skippedOf(added);
        // 被分卷取代的旧版合订本按对账回收计。
        summary.mangaPruned += result.retiredMangaSeriesCount;
      case SourceLibraryKind.audiobook:
        summary.audiobooksAdded += added;
        summary.audiobooksUpdated += result.audiobookUpdatedCount;
        summary.audiobooksNeedSubtitle += result.audiobookMissingSubtitleCount;
        summary.audiobooksSkipped += skippedOf(
          added +
              result.audiobookUpdatedCount +
              result.audiobookMissingSubtitleCount,
        );
      case SourceLibraryKind.music:
      case SourceLibraryKind.game:
        throw StateError('${kind.dbValue} roots are not hosted on the server');
    }
    final LibraryPruneReport? report = result.prune;
    if (report != null) _recordPrune(rootId, kind, report, summary);
    final String? error = result.error;
    if (error != null) summary.errors.add('$rootId: $error');
  }

  /// 对账结论入摘要：护栏 / 刮削租约拦下只记 note，不算错误——扫描因环境暂时无法安全
  /// 清理，不是失败。
  void _recordPrune(
    String rootId,
    SourceLibraryKind kind,
    LibraryPruneReport report,
    ScanSummary summary,
  ) {
    if (report.skipped) {
      summary.pruneSkipped++;
      summary.pruneNotes.add('$rootId: ${report.skipReason}');
      engineLog.logDiagnostic(
        'LibraryScanner.prune',
        '$rootId: skipped (${report.skipReason})',
      );
      return;
    }
    final String noun;
    switch (kind) {
      case SourceLibraryKind.video:
        summary.videosPruned += report.deleted;
        noun = 'video row';
      case SourceLibraryKind.book:
        summary.booksPruned += report.deleted;
        noun = 'book';
      case SourceLibraryKind.manga:
        summary.mangaPruned += report.deleted;
        noun = 'manga volume';
      case SourceLibraryKind.audiobook:
        summary.audiobooksPruned += report.deleted;
        noun = 'audiobook';
      case SourceLibraryKind.music:
      case SourceLibraryKind.game:
        throw StateError('${kind.dbValue} roots are not hosted on the server');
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

  /// 本轮新入库的视频抽一帧当封面（服务端没有 app 的封面回填服务）。
  Future<void> _extractCovers(List<String> uids, ScanSummary summary) async {
    for (final String uid in uids) {
      final VideoBookRow? row = await _videos.getByBookUid(uid);
      if (row == null || row.videoPath.isEmpty) continue;
      try {
        final String? cover = await extractVideoCover(
          videoPath: row.videoPath,
          bookUid: uid,
        );
        if (cover != null) await _videos.updateCover(uid, cover);
      } catch (e, stack) {
        summary.errors.add('${row.videoPath}: $e');
        engineLog.log('LibraryScanner.cover', e, stack);
      }
    }
  }

  Future<void> _organizeNewEntries(
    ScanSummary summary,
    int scanStartedAt,
  ) async {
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
      final int since = last == null
          ? scanStartedAt - 1
          : math.min(last, scanStartedAt - 1);
      final Set<String> keys = await organizeEntryKeysAddedSince(
        db,
        domain,
        since,
      );
      if (keys.isEmpty) continue;
      try {
        final LibraryOrganizeResult r = await service.run(
          domain,
          trigger: OrganizeTrigger.auto,
          onlyEntryKeys: keys,
        );
        if (r.status == LibraryOrganizeStatus.failed) {
          summary.errors.add(
            tr(
              'AI 整理（${domain.name}）中止: ${r.error}',
              'AI organizing (${domain.name}) aborted: ${r.error}',
            ),
          );
        }
      } catch (err, stack) {
        summary.errors.add(
          tr(
            'AI 整理（${domain.name}）失败: $err',
            'AI organizing (${domain.name}) failed: $err',
          ),
        );
        engineLog.log('LibraryScanner.organize', err, stack);
      }
    }
  }

  /// 库根 [path] 已登记的本地 `media_sources` 行（按 [kind] + 归一后的绝对路径）；没有返回 null。
  static Future<SourceLibraryRow?> findLocalSource(
    FushiDatabase db,
    String path,
    SourceLibraryKind kind,
  ) async {
    final String rootPath = p.normalize(Directory(path).absolute.path);
    for (final SourceLibraryRow row in await db.getMediaSourcesByKind(
      kind.dbValue,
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
    SourceLibraryKind kind,
  ) async {
    final SourceLibraryRow? existing = await findLocalSource(
      db,
      dir.path,
      kind,
    );
    if (existing != null) return existing;
    final String rootPath = p.normalize(dir.absolute.path);
    final int id = await db.insertMediaSource(
      MediaSourcesCompanion(
        label: Value(root.id),
        mediaKind: Value(kind.dbValue),
        transport: const Value('local'),
        rootPath: Value(rootPath),
        recursive: const Value(true),
        createdAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    return (await db.getMediaSourceById(id))!;
  }
}
