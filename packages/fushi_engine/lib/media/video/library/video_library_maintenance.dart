// 视频库的后台维护（架构重构 H5，审计 video-library-projection）。
//
// 从前这些活挂在视频库页的 State 上：封面路径自愈藏在书架**读**路径里
// （`listForShelf` 每次列出都可能回写库），缺封面抽帧回填由页面 initState / 刷新 /
// 刮削回调触发、靠 `mounted` 收尾，页面不在就不补、页面重建就重来。
//
// 现在维护是库连接级的服务：app 的库会话（`AppModel` 开库处）开库后 [start] 一次，
// 换库 / 关库时 [VideoLibraryMaintenance.release]。fushi_server 只读书库行读缓存
// （互联 host 清单），不跑这份维护（无头宿主的封面回填另记 BUG-5704）。触发全部来自数据：
// - 启动：路径自愈 + 全库缺封面回填 + 存量内容指纹补算；
// - 书库行读缓存（[VideoLibraryProjection]）的变化里，**与封面相关**的那些：新增行、
//   封面从有变空、视频路径变了，且变化后缺封面（入库、刮削清理封面、拆集……任何写入方
//   都不用记得通知谁）。播放每秒一次的断点 / 时刻 / 看完标记写入不排活；
// - 用户显式刷新：[requestFullPass] 清失败账本再全库过一遍。
//
// 读路径不再写库；书架看到的新封面由读缓存按 uid 增量带上，不用整表重列。
import 'dart:async';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/video/library/cover_backfill_ledger.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart';
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// 抽一张封面：返回封面绝对路径，抽不出为 null。生产是 [extractVideoCover]。
typedef VideoCoverExtractor =
    Future<String?> Function({
      required String videoPath,
      required String bookUid,
    });

Future<String?> _extractForBackfill({
  required String videoPath,
  required String bookUid,
}) => extractVideoCover(
  videoPath: videoPath,
  bookUid: bookUid,
  // BUG-1867：回填是 best-effort 后台产线，「这文件给不出封面」（无视频流的 BDMV
  // 音轨 m2ts、seek 落在空洞区、torrent 还没下完）是预期内的正常结果，不是 app
  // 出错——书架显示占位图本身就是反馈。降级后这两段（内嵌封面 + 抽帧）的失败
  // 不计入错误计数、不落盘，转入日志页的诊断 / 取证分节。ffmpeg 起不来仍是真错误。
  diagnosticOnly: true,
);

/// 视频库后台维护，见文件头。每个库连接一份（[of]）。
final class VideoLibraryMaintenance {
  VideoLibraryMaintenance._(this._db) : _repo = VideoBookRepository(_db);

  /// [db] 这条连接的维护服务（首次取时建，不自动开工，见 [start]）。
  static VideoLibraryMaintenance of(FushiDatabase db) =>
      _byDatabase[db] ??= VideoLibraryMaintenance._(db);

  /// 换库 / 关库：停掉 [db] 的维护（在跑的一轮由库的后台工作取消机制收尾）。
  static void release(FushiDatabase db) {
    final VideoLibraryMaintenance? maintenance = _byDatabase[db];
    if (maintenance == null) return;
    _byDatabase[db] = null;
    maintenance._stop();
  }

  static final Expando<VideoLibraryMaintenance> _byDatabase =
      Expando<VideoLibraryMaintenance>('VideoLibraryMaintenance');

  final FushiDatabase _db;
  final VideoBookRepository _repo;

  /// 抽帧实现（测试替换成假的）。
  @visibleForTesting
  VideoCoverExtractor extractCover = _extractForBackfill;

  StreamSubscription<VideoLibrarySnapshot>? _rows;
  bool _started = false;
  bool _stopped = false;

  /// 待跑：整库一轮 / 只看这几个 uid。
  bool _fullPending = false;
  final Set<String> _pendingUids = <String>{};
  Future<void>? _running;

  /// 已进入的轮次数（被门挡回的也算）。测试据此断言「这次写入没有排活」。
  @visibleForTesting
  int passCount = 0;

  /// 当前这一轮（含排队中的后续轮）跑完。没有在跑时立即完成。测试与诊断用。
  @visibleForTesting
  Future<void> get idle => _running ?? Future<void>.value();

  /// 开工（幂等）：整库一轮，之后跟着书库行的变化补。
  void start() {
    if (_started || _stopped) return;
    _started = true;
    // 搬家识别：给还没有内容指纹的本地视频补算（进程内一次，见仓库方法注释）。
    unawaited(_repo.backfillContentFingerprintsOncePerProcess());
    // 只要订阅之后的变化：启动这一轮整库已覆盖当前状态。读缓存加载失败由它自己记，
    // 这里不收错误事件。
    _rows = VideoLibraryProjection.of(_db).changes().listen(_onRows);
    _schedule(full: true);
  }

  /// 用户显式「重新获取」（下拉刷新）：清掉回填失败账本，整库再过一遍。
  void requestFullPass({bool retryFailed = false}) {
    if (retryFailed) CoverBackfillLedger.instance.clearAll();
    if (!_started || _stopped) return;
    _schedule(full: true);
  }

  void _onRows(VideoLibrarySnapshot snapshot) {
    final Set<String>? changed = snapshot.changedUids;
    // 整表重读（日志失效 / 一次变更太多）：拿不到逐行前后对比，按整库一轮补。
    if (changed == null) return _schedule(full: true);
    final Iterable<String> missing = changed.where(
      (String uid) =>
          _coverWorkNeeded(snapshot.previousByUid[uid], snapshot.byUid[uid]),
    );
    if (missing.isEmpty) return;
    _pendingUids.addAll(missing);
    _schedule(full: false);
  }

  void _schedule({required bool full}) {
    if (full) _fullPending = true;
    _running ??= _drain();
  }

  Future<void> _drain() async {
    try {
      while (!_stopped && (_fullPending || _pendingUids.isNotEmpty)) {
        final bool full = _fullPending;
        _fullPending = false;
        final Set<String> uids = Set<String>.of(_pendingUids);
        _pendingUids.clear();
        if (!await _runPass(full: full, uids: uids)) {
          // 刮削资料清理正持有门：这一轮没做，清理结束后原样重排（清理期间置空的
          // 封面也在这一轮里补上）。
          if (full) _fullPending = true;
          _pendingUids.addAll(uids);
          await VideoScrapeOperationGate.whenMaintenanceIdle();
        }
      }
    } finally {
      _running = null;
    }
  }

  /// 跑一轮；被刮削资料清理的门挡回（没做）时返回 false。
  Future<bool> _runPass({required bool full, required Set<String> uids}) async {
    passCount++;
    if (VideoScrapeOperationGate.isMaintenanceActive) return false;
    try {
      return await _db.runBackgroundWork<bool>('video.libraryMaintenance', (
        DatabaseWorkToken work,
      ) async {
        final List<VideoBookRow> rows = full
            ? await _repo.listAll()
            : await _db.getVideoBooksByBookUids(uids);
        if (full && await repairMovedCoverPaths(rows, work: work) < 0) {
          return false;
        }
        return _backfillCovers(rows, work);
      });
    } on DatabaseWorkCancelledException {
      // 库要关了：剩下的下次开库再补。
      return true;
    } catch (error, stack) {
      engineLog.log('VideoLibraryMaintenance.pass', error, stack);
      return true;
    }
  }

  void _stop() {
    _stopped = true;
    unawaited(_rows?.cancel());
    _rows = null;
  }

  /// 一行从 [before] 变成 [after] 后要不要排回填：变化后缺封面，且这次变化是新增行、
  /// 封面从有变空、或视频路径变了。断点 / 播放时刻 / 看完标记等列更新不排——没封面的
  /// 流 URL 行播放时每秒都有一次断点写入，不能每秒拿一次操作租约、读一次库。
  static bool _coverWorkNeeded(VideoBookRow? before, VideoBookRow? after) {
    if (after == null || !_lacksCoverPath(after)) return false;
    if (before == null) return true;
    return !_lacksCoverPath(before) || before.videoPath != after.videoPath;
  }

  static bool _lacksCoverPath(VideoBookRow row) {
    final String? cover = row.coverPath;
    return cover == null || cover.isEmpty;
  }

  /// TODO-1255：自愈被数据根迁移遗弃的封面绝对路径。
  ///
  /// 视频封面（[extractVideoCover] / 手动设封面）恒落 `<documents>/video_covers`，
  /// DB `cover_path` 存的是**绝对路径**。桌面自定义数据根迁移会把 `video_covers/*`
  /// 物理搬到新根，但历史迁移漏改 `video_books.cover_path`（epub/srt 都改了），使这些
  /// 行的封面路径指向已空的旧 Documents → 书架封面全占位。迁移侧已补 rebase
  /// （`DataRootMigrator`），但**已经迁移过的旧库**里的坏路径无法再靠迁移修复。
  ///
  /// 某行 `cover_path` 非空且**文件不存在**，但当前 [VideoStorage.coversDir] 里有同名
  /// 文件（封面文件名由 bookUid 派生、1:1 对应），就把 `cover_path` 回写到当前根下的
  /// 真实位置（幂等、只指向已存在的文件、不搬不删）。文件名兜底同时也让**未来任何一次
  /// 数据根变动**都能自愈，不依赖迁移逐列覆盖。返回修好的行数；被刮削资料清理的门
  /// 挡回（没做）时返回 -1。
  @visibleForTesting
  Future<int> repairMovedCoverPaths(
    List<VideoBookRow> rows, {
    DatabaseWorkToken? work,
  }) async {
    if (rows.isEmpty) return 0;
    // 自动刮削 / 全量清理在隔离窗口里时不碰封面指针（见 [VideoScrapeOperationGate]）。
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) return -1;
    try {
      // 封面目录列一次成集合：绝大多数封面都在 coversDir 下，存在性查集合即可。
      // 目录外的封面（刮削写进 cover_path 的 sidecar 海报，常在网络盘上）也不逐行
      // stat：自愈的成立条件是「原路径不存在 **且** coversDir 里有同名文件」，后一半
      // 查集合即可，只有同名文件确实存在的少数行才去问原路径。目录解析失败（无数据
      // 根的测试宿主）退回逐行问文件系统。全部 async：常在网络盘上（BUG-3756）。
      final _CoverDirSnapshot? snapshot = await _CoverDirSnapshot.take();
      Directory? coversDir = snapshot?.dir;
      int repaired = 0;
      for (final VideoBookRow row in rows) {
        work?.throwIfCancelled();
        final String? cover = row.coverPath;
        if (cover == null || cover.isEmpty) continue;
        final String candidate;
        final bool candidateExists;
        if (snapshot != null) {
          candidate = p.join(snapshot.dir.path, p.basename(cover));
          candidateExists =
              candidate != cover && snapshot.names.contains(p.basename(cover));
          if (!candidateExists ||
              (snapshot.contains(cover) ?? await File(cover).exists())) {
            continue;
          }
        } else {
          if (await File(cover).exists()) continue;
          coversDir ??= await VideoStorage.coversDir();
          candidate = p.join(coversDir.path, p.basename(cover));
          candidateExists =
              candidate != cover && await File(candidate).exists();
          if (!candidateExists) continue;
        }
        // 指针回写与其他封面写入串行。锁内按 bookUid 重读当前 cover_path：这批 rows
        // 是进锁前的快照，期间用户可能刚手选了封面，拿旧快照覆盖等于把手选结果抹掉。
        final bool wrote = await VideoCoverMutationGate.runExclusive(() async {
          final VideoBookRow? current = await _db.getVideoBookByBookUid(
            row.bookUid,
          );
          if (current == null || current.coverPath != cover) return false;
          await _db.updateVideoBookCover(row.bookUid, candidate);
          return true;
        });
        if (wrote) repaired++;
      }
      return repaired;
    } finally {
      lease.release();
    }
  }

  /// 统一合集 Phase 2/6：给「缺封面的本地视频行」逐个抽一帧当封面。
  ///
  /// 播放列表拆集导入 / v38 迁移拆出的各集，只有首集在导入时承接了封面，其余各集
  /// `cover_path` 为空——但每集本是**独立视频**，理应各自有封面。ffmpeg 抽帧慢
  /// （最长 30s/次），逐个补，每抽好一张 [VideoBookRepository.updateCover] 回写，
  /// 书架经读缓存按 uid 带上（渐进出现）。候选过滤 + 失败记账（BUG-1564）：
  /// - 候选只收「本地可抽帧媒体文件」（[isLocalFrameExtractableVideoSource]）——
  ///   流 URL 行与本地 m3u8/m3u 清单行都不进队列；
  /// - 抽帧失败记进会话级 [CoverBackfillLedger]，同一文件（mtime/size 不变）不再重试，
  ///   文件被替换自动放行；用户显式下拉刷新（[requestFullPass]）清账重试。
  ///
  /// 被刮削资料清理的门挡回（没做）时返回 false，其余（含中途停下）返回 true。
  Future<bool> _backfillCovers(
    List<VideoBookRow> rows,
    DatabaseWorkToken work,
  ) async {
    if (!debugVideoCoverBackfillEnabled) return true;
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    // 全局清理已入场时不能在其隔离窗口重建同名 `<uid>.jpg`，否则新帧或稍后的
    // coverPath 会被旧快照误清；交回调用方在清理结束后重排。
    if (lease == null) return false;
    try {
      for (final VideoBookRow row in rows) {
        if (_stopped) return true;
        work.throwIfCancelled();
        if (await _hasUsableCover(row)) continue;
        final String path = row.videoPath;
        if (!isLocalFrameExtractableVideoSource(path)) {
          continue; // 空 / 流 URL / 播放列表清单：无本地帧可抽。
        }
        if (!await File(path).exists()) {
          // 文件不在磁盘上（外接盘未挂载 / 已被移走）：抽不出帧，而这条路径整个
          // ffmpeg 子进程期间都占着进程级封面写锁，判据必须在进闸门之前。
          continue;
        }
        if (!await CoverBackfillLedger.instance.shouldAttempt(path)) {
          continue; // 此前失败且文件未变：不再白烧 ffmpeg。
        }
        if (_stopped) return true;
        bool admitted = false;
        final String? extracted = await VideoCoverMutationGate.runExclusive(
          () async {
            // 快照与真正拿到封面写锁之间，路径自愈、刮削或手选封面都可能已经提交。
            // 临界区内重读当前行，已有可用封面或视频路径已变时不再拿旧快照覆盖。
            final VideoBookRow? current = await _repo.getByBookUid(row.bookUid);
            if (current == null || current.videoPath != path) return null;
            if (await _hasUsableCover(current)) return null;
            final CoverMetaStore? coverMetaStore =
                await prepareAutoFrameCoverWrite(row.bookUid);
            if (coverMetaStore == null) return null;
            admitted = true;
            final String? result = await extractCover(
              videoPath: path,
              bookUid: row.bookUid,
            );
            if (result == null) return null;
            await _repo.updateCover(row.bookUid, result);
            return await commitAutoFrameCoverWrite(coverMetaStore, row.bookUid)
                ? result
                : null;
          },
        );
        if (!admitted) continue;
        if (extracted == null) {
          await CoverBackfillLedger.instance.recordFailure(
            path,
            reason: await File(path).exists()
                ? 'extract-failed'
                : 'file-missing',
          );
          continue;
        }
        CoverBackfillLedger.instance.clear(path);
      }
      return true;
    } finally {
      lease.release();
    }
  }

  static Future<bool> _hasUsableCover(VideoBookRow row) async {
    final String? cover = row.coverPath;
    return cover != null && cover.isNotEmpty && await File(cover).exists();
  }
}

/// 自动生成的封面（抽帧）写入前的来源准入：用户手选 / 刮削的封面不让自动抽帧覆盖。
/// 准入通过返回要在写入后提交的 [CoverMetaStore]，否则 null。书库维护的回填与库页
/// 「从画面重新抽封面」共用这一份判据。
Future<CoverMetaStore?> prepareAutoFrameCoverWrite(String bookUid) async {
  try {
    final CoverMetaStore store = CoverMetaStore(await VideoStorage.coversDir());
    return await store.allowsAutoFrameWrite(bookUid) ? store : null;
  } on Object catch (error) {
    engineLog.logDiagnostic(
      'VideoLibraryMaintenance.coverProvenance',
      'admission failed: $error',
    );
    return null;
  }
}

/// [prepareAutoFrameCoverWrite] 准入后、封面落盘并写进库之后提交来源标记。返回
/// 是否提交成功（期间来源被改动 / 提交失败为 false）。
Future<bool> commitAutoFrameCoverWrite(
  CoverMetaStore store,
  String bookUid,
) async {
  try {
    final bool committed = await store.markAutoFrameAfterWrite(bookUid);
    if (!committed) {
      engineLog.logDiagnostic(
        'VideoLibraryMaintenance.coverProvenance',
        'changed during automatic write: $bookUid',
      );
    }
    return committed;
  } on Object catch (error) {
    // 旧 autoScraped/cleanupPending 标记保持不变，下一次全量清理仍会把这张
    // 自动生成物当作可重建资产收走；不能把元数据提交失败伪装成受保护成功。
    engineLog.logDiagnostic(
      'VideoLibraryMaintenance.coverProvenance',
      'commit failed: $error',
    );
    return false;
  }
}

/// [VideoStorage.coversDir] 的一次性快照：目录下的文件名集合（一次异步列举，
/// 代替逐行 stat）。目录解析失败（测试宿主没有数据根）时 [take] 返回 null，调用方
/// 退回逐个问文件系统。
class _CoverDirSnapshot {
  const _CoverDirSnapshot(this.dir, this.names);

  final Directory dir;
  final Set<String> names;

  static Future<_CoverDirSnapshot?> take() async {
    final Directory dir;
    try {
      dir = await VideoStorage.coversDir();
    } catch (_) {
      return null;
    }
    final Set<String> names = <String>{};
    try {
      if (await dir.exists()) {
        await for (final FileSystemEntity entity in dir.list(
          followLinks: false,
        )) {
          if (entity is File) names.add(p.basename(entity.path));
        }
      }
    } catch (_) {
      return null;
    }
    return _CoverDirSnapshot(dir, names);
  }

  /// [path] 在本目录下时按集合判；否则 null（调用方自己判原路径）。
  bool? contains(String path) {
    if (!p.equals(p.dirname(path), dir.path)) return null;
    return names.contains(p.basename(path));
  }
}
