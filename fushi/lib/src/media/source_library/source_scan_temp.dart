/// 「仅此一次」导入留下的残留清理。
///
/// 扫描器把网络来源的书 / 漫画卷 / 字幕 / 清单先下到本机临时盘再交导入器，用的是专属
/// 临时根里本进程的会话目录（fushi_core `createScratchTempSync`）：进程被杀（移动端切
/// 后台被回收等价于被杀）时留下的整卷漫画、整库书的副本，随死会话一起被回收
/// （`reclaimDeadScratchSessionsSync`，启动后清一次），活着的另一个实例（安装版与开发版
/// 同时开着）的会话不会被碰。这里只剩库里的那一半残留：临时来源行。
library;

import 'package:flutter/foundation.dart';
import 'package:fushi/src/media/source_library/source_scan_activity.dart'
    show SourceScanActivity, sourceScanActivity;
import 'package:fushi_core/fushi_core.dart';

// ── 「仅此一次」导入的临时来源行 ─────────────────────────────────────────────

// 临时行是一条普通来源行，只靠 `finally` 删；进程在扫描中途被杀时它就成了来源页上
// 一条用户没加过的常驻来源。行的 `configJson` 带 [kSourceConfigOneShotKey] 标记，下次
// 进程里就能认出并清掉（[sweepStaleOneShotSources]）。

/// 本进程里正在跑的「仅此一次」导入的临时行：清扫时不能动它们。
final Set<int> _liveOneShotSourceIds = <int>{};

/// 一条临时来源行的 `configJson`：[kSourceConfigOneShotKey] 标记，[bookmark]（iOS
/// 安全作用域书签）非空时并进同一个 JSON。
String oneShotSourceConfig(String? bookmark) =>
    encodeSourceConfig(<String, Object?>{
      kSourceConfigOneShotKey: true,
      if (bookmark != null) kSourceConfigIosBookmarkKey: bookmark,
    })!;

/// [row] 是不是「仅此一次」导入的临时来源行。
bool isOneShotSourceRow(MediaSourceRow row) =>
    decodeSourceConfig(row.configJson)[kSourceConfigOneShotKey] == true;

/// 临时行 [sourceId] 的导入开始 / 结束（[importLocalFolderOnceAt] 成对调用）。
void markOneShotSourceLive(int sourceId) => _liveOneShotSourceIds.add(sourceId);

void markOneShotSourceDone(int sourceId) =>
    _liveOneShotSourceIds.remove(sourceId);

/// 删掉**以前的进程**留下的临时来源行（带标记、且不是本进程正在跑的那几条），返回
/// 删掉的行数。与正常收尾同一个动作：释放访问授权后删行，已导入的媒体靠 FK setNull
/// 留在库里。
///
/// 每一行都在这个来源的扫描锁里删（[SourceScanActivity.tryRun]，拍板台
/// design-nmv-fyi-tail ③）：有人正在扫它（用户对着残留行点了「重新扫描」、或调用方
/// 自己就是这次扫描）就跳过，留到下一次进程再清，不把扫描脚下的行删掉；删的期间
/// 到来的扫描排在后面，拿到锁时发现行已不在（[SourceLibraryScanner.scan] 会复核）。
/// 以前靠调用方传 `keep` 排除「自己正在扫的那条」：首页首帧的清扫不在任何来源锁里，
/// 又与扫描入口共用每库一次的结果，那条 `keep` 管不到首帧之后才发起的重扫。
@writesSyncKernelTable
Future<int> sweepStaleOneShotSources(
  FushiDatabase db, {
  Future<void> Function(int sourceId)? releaseAccess,
  SourceScanActivity? activity,
}) async {
  final SourceScanActivity locks = activity ?? sourceScanActivity;
  int removed = 0;
  for (final MediaSourceRow row in await db.getAllMediaSources()) {
    if (!isOneShotSourceRow(row) || _liveOneShotSourceIds.contains(row.id)) {
      continue;
    }
    final Future<bool>? deleted = locks.tryRun<bool>(row.id, () async {
      // 拿锁前读到的行可能已被别处删掉 / 认领：锁里再确认一次。
      if (_liveOneShotSourceIds.contains(row.id) ||
          await db.getMediaSourceById(row.id) == null) {
        return false;
      }
      await releaseAccess?.call(row.id);
      await db.deleteMediaSource(row.id);
      return true;
    });
    if (deleted != null && await deleted) removed++;
  }
  return removed;
}

final Expando<Future<void>> _leftoverSweeps = Expando<Future<void>>();

/// 每个库实例只跑一次的残留清扫：以前的进程留下的临时来源行。
///
/// 清扫失败（库正忙）不能连累调用它的那次扫描，所以错误在这里报进
/// 错误日志、不向上抛；下一次进程启动再试。谁先调都一样：正在被扫的来源由扫描锁
/// 排除（[sweepStaleOneShotSources]），不依赖调用方是谁。
@writesSyncKernelTable
Future<void> sweepSourceScanLeftoversOnce(
  FushiDatabase db, {
  Future<void> Function(int sourceId)? releaseAccess,
}) => _leftoverSweeps[db] ??= () async {
  try {
    await sweepStaleOneShotSources(db, releaseAccess: releaseAccess);
  } catch (error, stack) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'source scan',
        context: ErrorDescription('sweeping leftovers of interrupted scans'),
      ),
    );
  }
}();
