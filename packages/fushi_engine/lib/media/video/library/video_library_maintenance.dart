// 视频库的封面指针维护（架构重构 H5，审计 video-library-projection）。
//
// 从前封面路径自愈藏在书架**读**路径里（`listForShelf` 每次列出都可能回写库）。现在它是
// 库连接级的服务：app 的库会话（`AppModel` 开库处）开库后 [VideoLibraryMaintenance.start]
// 一次，换库 / 关库时 [VideoLibraryMaintenance.release]。
//
// 只管「封面指针」这一件事，产出两样：
// - 指针过期而封面目录里有同名文件（数据根迁移前存下的旧绝对路径）→ 回写到当前目录；
// - 指针还在、文件却没了 → 报给 [VideoShelfCoverSignals]，由入库后增强的封面作业
//   （`VideoCoverEnrichment`）对账重抽。
//
// 缺封面抽帧回填与内容指纹补算不在这里：它们是入库后增强队列的作业
// （`library_enrichment/`，app 与 fushi_server 的 worker 共用），失败跨重启记账。
//
// 触发全部来自数据：启动整库一轮；书库行读缓存（[VideoLibraryProjection]）的变化里
// 封面指针变了的行（新增带封面、换了封面）。播放每秒一次的断点写入不排活。
import 'dart:async';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart'
    show VideoShelfCoverSignals;
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// 视频库封面指针维护，见文件头。每个库连接一份（[of]）。
final class VideoLibraryMaintenance {
  VideoLibraryMaintenance._(this._db);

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
    // 只要订阅之后的变化：启动这一轮整库已覆盖当前状态。读缓存加载失败由它自己记，
    // 这里不收错误事件。
    _rows = VideoLibraryProjection.of(
      _db,
    ).changes(differs: _coverPointerChanged).listen(_onRows);
    _schedule(full: true);
  }

  void _onRows(VideoLibrarySnapshot snapshot) {
    final Set<String>? changed = snapshot.changedUids;
    // 整表重读（日志失效 / 一次变更太多）：拿不到逐行前后对比，按整库一轮补。
    if (changed == null) return _schedule(full: true);
    final Iterable<String> touched = changed.where(
      (String uid) => _coverPointerChanged(
        snapshot.previousByUid[uid],
        snapshot.byUid[uid],
      ),
    );
    _pendingUids.addAll(touched);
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
          // 刮削资料清理正持有门：这一轮没做，清理结束后原样重排。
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
            ? await _db.allVideoBooks()
            : await _db.getVideoBooksByBookUids(uids);
        return await repairMovedCoverPaths(rows, work: work) >= 0;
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

  /// 一行从 [before] 变成 [after] 后要不要查封面指针：变化后有封面指针，且是新增行或
  /// 指针换了。断点 / 播放时刻 / 看完标记等列更新不排。
  static bool _coverPointerChanged(VideoBookRow? before, VideoBookRow? after) {
    if (after == null || after.coverPath == null) return false;
    return before == null || before.coverPath != after.coverPath;
  }

  /// TODO-1255：自愈指向已不在的旧位置的封面指针，并把真正丢了文件的封面报出去。
  ///
  /// 视频封面（[VideoStorage.coversDir] 下 `<uid>.jpg`）从 v183 起按逻辑路径存（受管根 +
  /// 相对路径），数据根迁移不再让它失效；但 v183 之前已经被数据根迁移遗弃的旧绝对路径
  /// （历史迁移漏改 `video_books.cover_path`）升级后仍是指向已空旧根的外部路径。某行
  /// 封面指针解析出的文件**不存在**，但当前封面目录里有同名文件（封面文件名由 bookUid
  /// 派生、1:1 对应），就把指针回写到当前目录里的那个文件（幂等、只指向已存在的文件、
  /// 不搬不删）。
  ///
  /// 封面目录内的指针而文件没了（目录被清、被手动删）且没有可自愈的同名文件：经
  /// [VideoShelfCoverSignals.report] 报给封面增强重抽。目录外的封面这里不逐行 stat
  /// （常在网络盘上），由封面增强起动时的整库对账兜住。本宿主解析不了的指针（根没
  /// 登记）不是本机能判死活的文件，不动。
  ///
  /// 返回修好的行数；被刮削资料清理的门挡回（没做）时返回 -1。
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
    final Set<String> lost = <String>{};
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
        final StoredPath? stored = row.coverPath;
        if (stored == null) continue;
        final String? cover = rootRegistry.tryResolve(stored);
        if (cover == null || cover.isEmpty) continue;
        final String candidate;
        if (snapshot != null) {
          candidate = p.join(snapshot.dir.path, p.basename(cover));
          // 「封面已经就在封面目录里」按逻辑路径认（解析出的文本与 [p.join] 拼的文本
          // 分隔符 / 形态可能不同）。
          final bool candidateExists =
              rootRegistry.toStored(candidate) != stored &&
              snapshot.names.contains(p.basename(cover));
          if (!candidateExists) {
            // 目录内的封面不在集合里：文件没了，也没有可自愈的同名文件。
            if (snapshot.contains(cover) == false) lost.add(row.bookUid);
            continue;
          }
          if (snapshot.contains(cover) ?? await File(cover).exists()) continue;
        } else {
          if (await File(cover).exists()) continue;
          coversDir ??= await VideoStorage.coversDir();
          candidate = p.join(coversDir.path, p.basename(cover));
          if (candidate == cover || !await File(candidate).exists()) {
            lost.add(row.bookUid);
            continue;
          }
        }
        // 指针回写与其他封面写入串行。锁内按 bookUid 重读当前指针：这批 rows 是进锁前
        // 的快照，期间用户可能刚手选了封面，拿旧快照覆盖等于把手选结果抹掉。
        final bool wrote = await VideoCoverMutationGate.runExclusive(() async {
          final VideoBookRow? current = await _db.getVideoBookByBookUid(
            row.bookUid,
          );
          if (current == null || current.coverPath != stored) return false;
          await _db.updateVideoBookCover(
            row.bookUid,
            rootRegistry.toStored(candidate),
          );
          return true;
        });
        if (wrote) repaired++;
      }
      return repaired;
    } finally {
      lease.release();
      if (lost.isNotEmpty) VideoShelfCoverSignals.report(_db, lost);
    }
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
