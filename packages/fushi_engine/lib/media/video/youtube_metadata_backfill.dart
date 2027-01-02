/// YouTube 在线视频元数据（标题 + 封面）异步补取服务。
///
/// 解决「网络不好 / 断网时加入视频库的 YouTube 条目一直停在视频编号 / 占位标题且无封面，
/// 网络恢复后也不再补取」的问题（#6306）：
/// - 打开或刷新视频库时由宿主异步触发 [YoutubeMetadataBackfill.trigger]，不阻塞 UI；
/// - 仅扫描标题仍是占位（[isYoutubePlaceholderTitle]）或缺少可用封面的 YouTube 在线条目；
/// - 按 `bookUid` 去重，绝不对同一条目并发发起重复请求；
/// - 失败记录按指数退避冷却并持久化在设备本地偏好（[kYoutubeMetadataBackfillBackoffPrefKey]），
///   避免离线或已下架视频每次打开/刷新反复打网络；
/// - 绝不覆盖用户手动修改过的标题（仅缺封面时只补封面、不碰标题；标题写入前在事务内重读
///   确认仍未改名）；
/// - 封面写入遵循全仓统一闸门（[VideoScrapeOperationGate] → [VideoCoverMutationGate] →
///   [CoverMetaStore.allowsAutoFrameWrite] → [downloadVideoCoverToPath] →
///   [commitAutoFrameCoverWrite]），不覆盖用户手选 / 刮削封面，也不做同步文件 IO。
/// - 持久化后由 SQLite 变更日志自动推动 [VideoLibraryProjection] 增量刷新视频库展示。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/video/library/auto_frame_cover_write.dart'
    show commitAutoFrameCoverWrite;
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart'
    show downloadVideoCoverToPath, videoCoverFileName;
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart'
    show
        YoutubeMetadata,
        isYoutubePlaceholderTitle,
        isYoutubeUrl,
        resolveBestYoutubeThumbnailUrl,
        resolveYoutubeMetadata,
        youtubeThumbnailFallbackUrl,
        youtubeVideoIdOrNull;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// 失败退避记录的设备本地偏好键（在 app `app_pref_keys.dart` 登记为
/// `PrefPolicy.local` + `PrefKind.state`，不进备份 / 同步 / Profile）。
const String kYoutubeMetadataBackfillBackoffPrefKey =
    'youtube_metadata_backfill_backoff_json';

/// 首次补取失败后的冷却间隔。
const Duration kYoutubeMetadataBackfillInitialBackoff = Duration(minutes: 5);

/// 连续失败的冷却间隔上限（指数退避封顶）。
const Duration kYoutubeMetadataBackfillMaxBackoff = Duration(hours: 24);

/// 退避账本保留的最大条目数（防极端长尾积累）。
const int _kMaxBackoffEntries = 512;

/// 拉取 YouTube 标题 + 缩略图地址的函数签名（生产 [resolveYoutubeMetadata]）。
typedef YoutubeMetadataFetcher = Future<YoutubeMetadata> Function(String url);

/// 仅缺封面时探测最佳缩略图地址的函数签名（生产 [resolveBestYoutubeThumbnailUrl]）。
typedef YoutubeThumbnailUrlResolver = Future<String> Function(String videoId);

/// 下载封面到目标路径的函数签名（生产 [downloadVideoCoverToPath]）。
typedef YoutubeCoverDownloader =
    Future<String?> Function({
      required String coverUrl,
      required String outputPath,
    });

/// 封面目录解析签名（生产 [VideoStorage.coversDir]）。
typedef YoutubeCoversDirectoryProvider = Future<Directory> Function();

/// 第 [attempts] 次（1-based）连续失败后的冷却间隔：指数退避并封顶。
Duration youtubeMetadataBackfillCooldown(
  int attempts, {
  Duration initial = kYoutubeMetadataBackfillInitialBackoff,
  Duration max = kYoutubeMetadataBackfillMaxBackoff,
}) {
  if (attempts <= 1) return initial <= max ? initial : max;
  final int shift = attempts - 1 >= 30 ? 30 : attempts - 1;
  final int scaledUs = initial.inMicroseconds * (1 << shift);
  if (scaledUs <= 0 || scaledUs >= max.inMicroseconds) return max;
  return Duration(microseconds: scaledUs);
}

/// 单条 YouTube 视频的补取失败退避记录。
@immutable
final class YoutubeMetadataBackfillFailure {
  const YoutubeMetadataBackfillFailure({
    required this.attempts,
    required this.lastFailedAtMs,
    required this.nextRetryAtMs,
  });

  /// 连续失败次数（>= 1）。
  final int attempts;

  /// 最近一次失败时刻（epoch 毫秒）。
  final int lastFailedAtMs;

  /// 下一次允许重试的时刻（epoch 毫秒）。
  final int nextRetryAtMs;

  /// 在 [nowMs] 时刻是否仍处于冷却窗口内。
  bool isCoolingDownAt(int nowMs) => nowMs < nextRetryAtMs;

  Map<String, Object?> toJson() => <String, Object?>{
    'attempts': attempts,
    'lastFailedAtMs': lastFailedAtMs,
    'nextRetryAtMs': nextRetryAtMs,
  };

  static YoutubeMetadataBackfillFailure? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? attempts = raw['attempts'];
    final Object? lastFailed = raw['lastFailedAtMs'];
    final Object? nextRetry = raw['nextRetryAtMs'];
    if (attempts is! int ||
        attempts < 1 ||
        lastFailed is! int ||
        nextRetry is! int) {
      return null;
    }
    return YoutubeMetadataBackfillFailure(
      attempts: attempts,
      lastFailedAtMs: lastFailed,
      nextRetryAtMs: nextRetry,
    );
  }
}

/// 一轮补取的汇总统计（诊断与测试断言用）。
@immutable
final class YoutubeMetadataBackfillReport {
  const YoutubeMetadataBackfillReport({
    required this.attempted,
    required this.titlesUpdated,
    required this.coversUpdated,
    required this.failed,
    required this.skippedCooldown,
    required this.skippedInFlight,
  });

  static const YoutubeMetadataBackfillReport empty =
      YoutubeMetadataBackfillReport(
        attempted: 0,
        titlesUpdated: 0,
        coversUpdated: 0,
        failed: 0,
        skippedCooldown: 0,
        skippedInFlight: 0,
      );

  /// 实际发起补取请求的条目数。
  final int attempted;

  /// 成功写回真实标题的条目数。
  final int titlesUpdated;

  /// 成功落盘并写回封面的条目数。
  final int coversUpdated;

  /// 本轮补取失败并计入冷却的条目数。
  final int failed;

  /// 因仍在冷却间隔内而跳过的条目数。
  final int skippedCooldown;

  /// 因已有同条目请求在途而跳过的条目数。
  final int skippedInFlight;

  int get updated => titlesUpdated + coversUpdated;
}

enum _CoverBackfillResult {
  written,
  alreadyPresent,
  protectedOrigin,
  blockedByMaintenance,
  failed,
}

enum _EntryOutcome {
  notNeeded,
  skippedCooldown,
  succeeded,
  blockedByMaintenance,
  failed,
}

final class _EntryRunResult {
  const _EntryRunResult(
    this.outcome, {
    this.attempted = false,
    this.titleUpdated = false,
    this.coverUpdated = false,
  });

  final _EntryOutcome outcome;
  final bool attempted;
  final bool titleUpdated;
  final bool coverUpdated;
}

/// YouTube 在线视频元数据补取服务（每个数据库连接一份，见 [of]）。
final class YoutubeMetadataBackfill {
  YoutubeMetadataBackfill(
    this._db, {
    YoutubeMetadataFetcher? fetchMetadata,
    YoutubeThumbnailUrlResolver? resolveThumbnailUrl,
    YoutubeCoverDownloader? downloadCover,
    YoutubeCoversDirectoryProvider? coversDirectory,
    DateTime Function()? clock,
    Duration initialBackoff = kYoutubeMetadataBackfillInitialBackoff,
    Duration maxBackoff = kYoutubeMetadataBackfillMaxBackoff,
  }) : _repo = VideoBookRepository(_db),
       _fetchMetadata = fetchMetadata ?? _defaultFetchMetadata,
       _resolveThumbnailUrl =
           resolveThumbnailUrl ?? _defaultResolveThumbnailUrl,
       _downloadCover = downloadCover ?? _defaultDownloadCover,
       _coversDirectory = coversDirectory ?? VideoStorage.coversDir,
       _clock = clock ?? DateTime.now,
       _initialBackoff = initialBackoff,
       _maxBackoff = maxBackoff;

  static final Expando<YoutubeMetadataBackfill> _byDatabase =
      Expando<YoutubeMetadataBackfill>('YoutubeMetadataBackfill');

  /// 取 [db] 对应的补取服务实例（首次取时创建）。
  static YoutubeMetadataBackfill of(FushiDatabase db) =>
      _byDatabase[db] ??= YoutubeMetadataBackfill(db);

  /// 关库 / 换库时释放 [db] 对应的补取服务。
  static void release(FushiDatabase db) {
    final YoutubeMetadataBackfill? instance = _byDatabase[db];
    if (instance == null) return;
    _byDatabase[db] = null;
    instance._stopped = true;
  }

  /// 测试专用：把带假依赖 / 可控时钟的实例绑定到 [db]，让页面级打开 / 刷新链路走它。
  @visibleForTesting
  static void installForTesting(
    FushiDatabase db,
    YoutubeMetadataBackfill instance,
  ) {
    _byDatabase[db] = instance;
  }

  static Future<YoutubeMetadata> _defaultFetchMetadata(String url) =>
      resolveYoutubeMetadata(url);

  static Future<String> _defaultResolveThumbnailUrl(String videoId) =>
      resolveBestYoutubeThumbnailUrl(videoId);

  static Future<String?> _defaultDownloadCover({
    required String coverUrl,
    required String outputPath,
  }) => downloadVideoCoverToPath(coverUrl: coverUrl, outputPath: outputPath);

  final FushiDatabase _db;
  final VideoBookRepository _repo;
  final YoutubeMetadataFetcher _fetchMetadata;
  final YoutubeThumbnailUrlResolver _resolveThumbnailUrl;
  final YoutubeCoverDownloader _downloadCover;
  final YoutubeCoversDirectoryProvider _coversDirectory;
  final DateTime Function() _clock;
  final Duration _initialBackoff;
  final Duration _maxBackoff;

  /// 当前正在补取的 `bookUid` 集合（防同条目重复并发请求）。
  final Set<String> _inFlight = <String>{};

  /// 已加载到内存的失败退避账本。
  final Map<String, YoutubeMetadataBackfillFailure> _failures =
      <String, YoutubeMetadataBackfillFailure>{};
  bool _failuresLoaded = false;
  Future<void>? _failuresLoading;
  bool _failuresDirty = false;
  bool _stopped = false;
  int _activeTriggers = 0;
  Completer<void>? _idleCompleter;

  /// 当前全部经 [trigger] 发起的异步补取都结束时完成（测试用）。
  @visibleForTesting
  Future<void> get idle =>
      _activeTriggers == 0 ? Future<void>.value() : _idleCompleter!.future;

  /// 当前内存中的失败退避记录快照（测试用）。
  @visibleForTesting
  Map<String, YoutubeMetadataBackfillFailure> get debugFailures =>
      Map<String, YoutubeMetadataBackfillFailure>.unmodifiable(_failures);

  /// 异步触发一轮补取（不阻塞 UI，异常只记日志不向外抛）。
  ///
  /// [onlyBookUids] 非空时只看这几条（例如单条入库后的补齐）；null = 扫描整个视频库。
  void trigger({Iterable<String>? onlyBookUids}) {
    if (_stopped || _db.writeGate.isReadonly) return;
    _activeTriggers++;
    _idleCompleter ??= Completer<void>();
    unawaited(_runTriggered(onlyBookUids: onlyBookUids));
  }

  Future<void> _runTriggered({Iterable<String>? onlyBookUids}) async {
    try {
      await runOnce(onlyBookUids: onlyBookUids);
    } on DatabaseWorkCancelledException {
      // 库关闭或切换：静默停止，下次打开再补。
    } on Object catch (error, stack) {
      if (!_stopped) {
        engineLog.log('YoutubeMetadataBackfill.trigger', error, stack);
      }
    } finally {
      _activeTriggers--;
      if (_activeTriggers == 0) {
        final Completer<void>? completer = _idleCompleter;
        _idleCompleter = null;
        if (completer != null && !completer.isCompleted) {
          completer.complete();
        }
      }
    }
  }

  /// 执行一轮补取并等待完成，返回本轮统计。
  ///
  /// 登记为库的后台工作：关库 / 换库时取消并抛 [DatabaseWorkCancelledException]。
  Future<YoutubeMetadataBackfillReport> runOnce({
    Iterable<String>? onlyBookUids,
  }) async {
    if (_stopped || _db.writeGate.isReadonly) {
      return YoutubeMetadataBackfillReport.empty;
    }
    return _db.runBackgroundWork<YoutubeMetadataBackfillReport>(
      'video.youtubeMetadataBackfill',
      (DatabaseWorkToken token) => _runPass(token, onlyBookUids: onlyBookUids),
    );
  }

  Future<YoutubeMetadataBackfillReport> _runPass(
    DatabaseWorkToken token, {
    Iterable<String>? onlyBookUids,
  }) async {
    await _ensureFailuresLoaded();
    token.throwIfCancelled();
    if (_stopped) return YoutubeMetadataBackfillReport.empty;

    final List<VideoBookRow> rows = await VideoLibraryProjection.of(_db).rows();
    token.throwIfCancelled();

    final Set<String>? filter = onlyBookUids?.toSet();
    if (filter == null) {
      _pruneOrphanFailures(rows);
    }

    int attempted = 0;
    int titlesUpdated = 0;
    int coversUpdated = 0;
    int failed = 0;
    int skippedCooldown = 0;
    int skippedInFlight = 0;

    bool cancelled = false;
    try {
      for (final VideoBookRow row in rows) {
        if (_stopped) break;
        token.throwIfCancelled();
        if (filter != null && !filter.contains(row.bookUid)) continue;

        final String url = rootRegistry.localPathOrEmpty(row.videoPath).trim();
        if (!isYoutubeUrl(url)) continue;
        final String? videoId = youtubeVideoIdOrNull(url);
        if (videoId == null || videoId.isEmpty) continue;

        // 同步占位：并发发起的两轮补取绝不会同时请求同一条目。
        if (!_inFlight.add(row.bookUid)) {
          skippedInFlight++;
          continue;
        }
        try {
          final _EntryRunResult result = await _backfillEntry(
            row: row,
            url: url,
            videoId: videoId,
            token: token,
          );
          if (result.attempted) attempted++;
          if (result.titleUpdated) titlesUpdated++;
          if (result.coverUpdated) coversUpdated++;
          switch (result.outcome) {
            case _EntryOutcome.skippedCooldown:
              skippedCooldown++;
            case _EntryOutcome.failed:
              failed++;
            case _EntryOutcome.notNeeded:
            case _EntryOutcome.succeeded:
            case _EntryOutcome.blockedByMaintenance:
              break;
          }
        } finally {
          _inFlight.remove(row.bookUid);
        }
      }
    } on DatabaseWorkCancelledException {
      cancelled = true;
      rethrow;
    } finally {
      if (!cancelled) await _saveFailuresIfDirty();
    }

    return YoutubeMetadataBackfillReport(
      attempted: attempted,
      titlesUpdated: titlesUpdated,
      coversUpdated: coversUpdated,
      failed: failed,
      skippedCooldown: skippedCooldown,
      skippedInFlight: skippedInFlight,
    );
  }

  Future<_EntryRunResult> _backfillEntry({
    required VideoBookRow row,
    required String url,
    required String videoId,
    required DatabaseWorkToken token,
  }) async {
    final String bookUid = row.bookUid;
    final bool needsTitle = isYoutubePlaceholderTitle(
      row.title,
      url,
      bookUid: bookUid,
    );
    final bool coverMissing = !await _hasUsableCover(row.coverPath);
    token.throwIfCancelled();

    if (!needsTitle && !coverMissing) {
      _clearFailure(bookUid);
      return const _EntryRunResult(_EntryOutcome.notNeeded);
    }

    final Directory coversDir = await _coversDirectory();
    token.throwIfCancelled();

    bool needsCover = coverMissing;
    if (needsCover) {
      final bool allowed = await _allowsAutoCoverWrite(coversDir, bookUid);
      token.throwIfCancelled();
      if (!allowed) needsCover = false;
    }

    if (!needsTitle && !needsCover) {
      // 标题已非占位且封面受保护（手选 / 刮削）：无需补取，也不算失败。
      _clearFailure(bookUid);
      return const _EntryRunResult(_EntryOutcome.notNeeded);
    }

    final int nowMs = _clock().millisecondsSinceEpoch;
    final YoutubeMetadataBackfillFailure? prior = _failures[bookUid];
    if (prior != null && prior.isCoolingDownAt(nowMs)) {
      return const _EntryRunResult(_EntryOutcome.skippedCooldown);
    }

    bool titleUpdated = false;
    bool titleSatisfied = !needsTitle;
    String? coverUrl;

    if (needsTitle) {
      try {
        final YoutubeMetadata meta = await _fetchMetadata(url);
        token.throwIfCancelled();
        final String resolvedTitle = meta.title.trim();
        if (resolvedTitle.isNotEmpty &&
            !isYoutubePlaceholderTitle(resolvedTitle, url, bookUid: bookUid)) {
          titleUpdated = await _persistTitleIfStillPlaceholder(
            bookUid: bookUid,
            expectedUrl: url,
            expectedTitle: row.title,
            newTitle: resolvedTitle,
          );
          // 无论写入成功，还是请求在途期间已被用户改成非占位标题，标题需求均已满足。
          titleSatisfied = true;
        }
        final String thumb = meta.thumbnailUrl.trim();
        if (thumb.isNotEmpty) coverUrl = thumb;
      } on DatabaseWorkCancelledException {
        rethrow;
      } on Object catch (error) {
        engineLog.logDiagnostic(
          'YoutubeMetadataBackfill.metadata',
          '$bookUid: $error',
        );
        _recordFailure(bookUid);
        return const _EntryRunResult(_EntryOutcome.failed, attempted: true);
      }
    } else if (needsCover) {
      try {
        final String thumb = (await _resolveThumbnailUrl(videoId)).trim();
        token.throwIfCancelled();
        if (thumb.isNotEmpty) coverUrl = thumb;
      } on DatabaseWorkCancelledException {
        rethrow;
      } on Object catch (error) {
        engineLog.logDiagnostic(
          'YoutubeMetadataBackfill.thumbnailUrl',
          '$bookUid: $error',
        );
        _recordFailure(bookUid);
        return const _EntryRunResult(_EntryOutcome.failed, attempted: true);
      }
    }

    bool coverUpdated = false;
    bool coverSatisfied = !needsCover;
    bool blockedByMaintenance = false;

    if (needsCover) {
      if (coverUrl == null || coverUrl.isEmpty) {
        coverSatisfied = false;
      } else {
        final _CoverBackfillResult coverResult = await _persistCoverIfMissing(
          bookUid: bookUid,
          expectedUrl: url,
          coverUrl: coverUrl,
          coversDir: coversDir,
        );
        switch (coverResult) {
          case _CoverBackfillResult.written:
            coverUpdated = true;
            coverSatisfied = true;
          case _CoverBackfillResult.alreadyPresent:
          case _CoverBackfillResult.protectedOrigin:
            coverSatisfied = true;
          case _CoverBackfillResult.blockedByMaintenance:
            blockedByMaintenance = true;
          case _CoverBackfillResult.failed:
            coverSatisfied = false;
        }
      }
    }

    if (blockedByMaintenance) {
      // 仅因刮削资料清理持门而跳过封面：不记失败冷却。
      return _EntryRunResult(
        _EntryOutcome.blockedByMaintenance,
        attempted: true,
        titleUpdated: titleUpdated,
        coverUpdated: coverUpdated,
      );
    }

    if (titleSatisfied && coverSatisfied) {
      _clearFailure(bookUid);
      return _EntryRunResult(
        _EntryOutcome.succeeded,
        attempted: true,
        titleUpdated: titleUpdated,
        coverUpdated: coverUpdated,
      );
    }

    _recordFailure(bookUid);
    return _EntryRunResult(
      _EntryOutcome.failed,
      attempted: true,
      titleUpdated: titleUpdated,
      coverUpdated: coverUpdated,
    );
  }

  /// 在事务内重读当前行，仅当仍未删除、URL 未变且标题仍为发起前的占位名时写入新标题，
  /// 防止并发竞态下覆盖用户刚手动修改的标题。
  Future<bool> _persistTitleIfStillPlaceholder({
    required String bookUid,
    required String expectedUrl,
    required String expectedTitle,
    required String newTitle,
  }) => _db.transaction<bool>(() async {
    final VideoBookRow? current = await _repo.getByBookUid(bookUid);
    if (current == null) return false;
    final String currentUrl = rootRegistry
        .localPathOrEmpty(current.videoPath)
        .trim();
    if (currentUrl != expectedUrl) return false;
    if (current.title != expectedTitle) return false;
    if (!isYoutubePlaceholderTitle(
      current.title,
      currentUrl,
      bookUid: bookUid,
    )) {
      return false;
    }
    await _repo.updateTitle(bookUid, newTitle);
    return true;
  });

  /// 与导入、封面增强共用同一锁序（[VideoScrapeOperationGate] →
  /// [VideoCoverMutationGate] → [CoverMetaStore] 准入 → [downloadVideoCoverToPath]
  /// 落盘 → [VideoBookRepository.updateCover] → [commitAutoFrameCoverWrite]）。
  Future<_CoverBackfillResult> _persistCoverIfMissing({
    required String bookUid,
    required String expectedUrl,
    required String coverUrl,
    required Directory coversDir,
  }) async {
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) return _CoverBackfillResult.blockedByMaintenance;
    try {
      return await VideoCoverMutationGate.runExclusive<_CoverBackfillResult>(
        () async {
          final VideoBookRow? current = await _repo.getByBookUid(bookUid);
          if (current == null) return _CoverBackfillResult.alreadyPresent;
          final String currentUrl = rootRegistry
              .localPathOrEmpty(current.videoPath)
              .trim();
          if (currentUrl != expectedUrl) {
            return _CoverBackfillResult.alreadyPresent;
          }
          if (await _hasUsableCover(current.coverPath)) {
            return _CoverBackfillResult.alreadyPresent;
          }
          final CoverMetaStore store = CoverMetaStore(coversDir);
          if (!await _allowsAutoCoverWriteWithStore(store, bookUid)) {
            return _CoverBackfillResult.protectedOrigin;
          }
          final String outputPath = p.join(
            coversDir.path,
            videoCoverFileName(bookUid),
          );
          String? written = await _downloadCover(
            coverUrl: coverUrl,
            outputPath: outputPath,
          );
          if (written == null) {
            final String? fallback = youtubeThumbnailFallbackUrl(coverUrl);
            if (fallback != null) {
              written = await _downloadCover(
                coverUrl: fallback,
                outputPath: outputPath,
              );
            }
          }
          if (written == null) return _CoverBackfillResult.failed;
          await _repo.updateCover(bookUid, rootRegistry.toStored(written));
          await commitAutoFrameCoverWrite(store, bookUid);
          return _CoverBackfillResult.written;
        },
      );
    } finally {
      lease.release();
    }
  }

  static Future<bool> _allowsAutoCoverWrite(
    Directory coversDir,
    String bookUid,
  ) => _allowsAutoCoverWriteWithStore(CoverMetaStore(coversDir), bookUid);

  static Future<bool> _allowsAutoCoverWriteWithStore(
    CoverMetaStore store,
    String bookUid,
  ) async {
    try {
      return await store.allowsAutoFrameWrite(bookUid);
    } on Object catch (error) {
      engineLog.logDiagnostic(
        'YoutubeMetadataBackfill.coverAdmission',
        '$bookUid: $error',
      );
      return false;
    }
  }

  static Future<bool> _hasUsableCover(StoredPath? cover) async {
    if (cover == null) return false;
    final String? path = rootRegistry.tryResolve(cover);
    if (path == null || path.isEmpty) return false;
    return File(path).exists();
  }

  void _recordFailure(String bookUid) {
    final int nowMs = _clock().millisecondsSinceEpoch;
    final int attempts = (_failures[bookUid]?.attempts ?? 0) + 1;
    final Duration cooldown = youtubeMetadataBackfillCooldown(
      attempts,
      initial: _initialBackoff,
      max: _maxBackoff,
    );
    _failures[bookUid] = YoutubeMetadataBackfillFailure(
      attempts: attempts,
      lastFailedAtMs: nowMs,
      nextRetryAtMs: nowMs + cooldown.inMilliseconds,
    );
    _trimFailuresToCap();
    _failuresDirty = true;
  }

  void _clearFailure(String bookUid) {
    if (_failures.remove(bookUid) != null) {
      _failuresDirty = true;
    }
  }

  void _pruneOrphanFailures(List<VideoBookRow> rows) {
    if (_failures.isEmpty) return;
    final Set<String> liveUids = <String>{
      for (final VideoBookRow row in rows) row.bookUid,
    };
    final int before = _failures.length;
    _failures.removeWhere((String uid, _) => !liveUids.contains(uid));
    if (_failures.length != before) _failuresDirty = true;
  }

  void _trimFailuresToCap() {
    if (_failures.length <= _kMaxBackoffEntries) return;
    final List<MapEntry<String, YoutubeMetadataBackfillFailure>> entries =
        _failures.entries.toList()..sort(
          (
            MapEntry<String, YoutubeMetadataBackfillFailure> a,
            MapEntry<String, YoutubeMetadataBackfillFailure> b,
          ) => b.value.lastFailedAtMs.compareTo(a.value.lastFailedAtMs),
        );
    _failures
      ..clear()
      ..addEntries(entries.take(_kMaxBackoffEntries));
  }

  Future<void> _ensureFailuresLoaded() {
    if (_failuresLoaded) return Future<void>.value();
    return _failuresLoading ??= _loadFailures().whenComplete(
      () => _failuresLoading = null,
    );
  }

  Future<void> _loadFailures() async {
    final String? raw = await _db.getPref(
      kYoutubeMetadataBackfillBackoffPrefKey,
    );
    if (raw != null && raw.isNotEmpty) {
      try {
        final Object? decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((Object? key, Object? value) {
            if (key is! String || key.isEmpty) return;
            final YoutubeMetadataBackfillFailure? parsed =
                YoutubeMetadataBackfillFailure.tryFromJson(value);
            if (parsed != null) _failures[key] = parsed;
          });
        }
      } on FormatException {
        // 损坏的冷却记录按空账本恢复，不阻断补取。
      }
    }
    _failuresLoaded = true;
  }

  Future<void> _saveFailuresIfDirty() async {
    if (!_failuresDirty || _stopped || _db.writeGate.isReadonly) return;
    _failuresDirty = false;
    try {
      if (_failures.isEmpty) {
        await _db.deletePref(kYoutubeMetadataBackfillBackoffPrefKey);
      } else {
        final Map<String, Object?> payload = <String, Object?>{
          for (final MapEntry<String, YoutubeMetadataBackfillFailure> entry
              in _failures.entries)
            entry.key: entry.value.toJson(),
        };
        await _db.setPref(
          kYoutubeMetadataBackfillBackoffPrefKey,
          jsonEncode(payload),
        );
      }
    } on Object catch (error) {
      engineLog.logDiagnostic('YoutubeMetadataBackfill.saveFailures', error);
    }
  }
}
