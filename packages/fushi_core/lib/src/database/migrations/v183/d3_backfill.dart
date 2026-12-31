/// `d3/backfill`：受管文件账本回填（设计 §3.2「回填」、§2.5 第 9 序）。
///
/// 每个属主种类一段（`ManagedFileOwnerKind.segmentId`：`d3/<表>`，派生目录种类
/// `d3/<表>/persist_dir`）：按路径清单上的账本声明（`StoredPathColumn.ledger`）与属主派生目录
/// （`ManagedDerivedDir`，有声书 / 字幕书持久目录），把属主
/// 行上落在声明区域里的 `fushi-root://` 值登记成文件行 + 引用行。与运行期对账是**同一个
/// 实现**（`ManagedFileLedger.syncOwners`），迁移不另写一套判据。
///
/// 排在 `d2/paths`（路径已是逻辑路径）与 `i1/identity` 之后。不 stat 文件：`bytes` 留 NULL，
/// 由运行期对账补（设计 §2.6）。区域外的值、解不开的值只计数写进 `detail_json`，不登记。
///
/// 区域表取自本次开库的根表（`StorageRootTable.managedAreas`）：备份包内库用的是源设备根、
/// 不带区域表，回填为空——账本是设备本地的（不进备份），恢复后由首轮对账按库里的路径重建。
library;

import '../../../storage/managed_area.dart';
import '../../managed_file_ledger.dart';
import 'managed_file_triggers.dart';
import 'segment.dart';

/// 展开成每张属主表一段。
Future<List<DbSegment>> expandD3Backfill(V183SegmentContext ctx) async =>
    <DbSegment>[
      for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values)
        DbSegment(
          kind.segmentId(ctx.db),
          (V183SegmentContext c) => _backfillOwner(c, kind),
          owner: 'D3',
        ),
    ];

Future<void> _backfillOwner(
  V183SegmentContext ctx,
  ManagedFileOwnerKind kind,
) async {
  final ManagedAreaTable areas = (await ctx.host.resolveRoots()).managedAreas;
  final ManagedLedgerSyncReport report = await ManagedFileLedger(
    ctx.db,
    areas,
    schemaVersion: 183,
  ).syncOwners(kind);
  ctx.detail.addAll(report.toDetail());
}
