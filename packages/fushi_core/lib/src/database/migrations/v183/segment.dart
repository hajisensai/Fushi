/// v183 迁移段的类型（设计 §2.2、§2.5）。
///
/// 段是事务与重入的单位：每个库段在一个 `transaction` 里跑，第一条语句认领账本行
/// （`MigrationSegmentLedger.claim`）。段登记顺序只写在 `segments.dart` 一处；实现位先放
/// [PendingSegment]，存在它时真实旧库的升级直接抛 [Batch3IncompleteError]（库原样不动、
/// `user_version` 不前移），新装库不受影响。
library;

import 'package:drift/drift.dart';

import '../../database.dart';
import '../../database_host_context.dart';

/// 段运行时拿到的东西。
final class V183SegmentContext {
  /// 由执行器构造。
  V183SegmentContext({
    required this.db,
    required this.migrator,
    required this.host,
    required this.segmentId,
  });

  /// 正在升级的库（段在它的事务里跑）。
  final FushiDatabase db;

  /// drift 的迁移器（建表 / 加列 / 删列）。
  final Migrator migrator;

  /// 开库上下文（根表、偏好登记表、旧根提示）。
  final DatabaseHostContext host;

  /// 本段 id。
  final String segmentId;

  /// 诊断计数（改写了多少行、多少值落到 `fushi-ext:`…），段结束时写进账本
  /// `detail_json`，只写不读。
  final Map<String, Object?> detail = <String, Object?>{};

  /// 段内的中途检查点（如 D2 每批之后）：测试在这里注入崩溃，验证可重入。
  void checkpoint(String label) => host.faults?.reached(
    MigrationFaultPoint.segmentCheckpoint,
    segmentId,
    label: label,
  );
}

/// 段登记表的一项。
sealed class V183Step {
  const V183Step(this.id, {required this.owner});

  /// 段 id（单段即账本 id；段组是组 id，组内各段另有自己的 id）。
  final String id;

  /// 负责实现的 PR（设计 §8 的 PR 名），诊断与 [Batch3IncompleteError] 用。
  final String owner;
}

/// 一个库段：在一个事务里跑 [run]。
final class DbSegment extends V183Step {
  /// 见字段。
  const DbSegment(super.id, this.run, {required super.owner});

  /// 段体。在段事务里调用，账本行已认领；抛异常 = 整段回滚。
  final Future<void> Function(V183SegmentContext ctx) run;
}

/// 一组库段：组内段 id 运行期才知道（如每个来源一段 `e3/source/<id>`、每张表一段
/// `d2/<表>`）。[expand] 在事务外调用、只读；返回的每段各自一个事务。
final class DbSegmentGroup extends V183Step {
  /// 见字段。
  const DbSegmentGroup(super.id, this.expand, {required super.owner});

  /// 展开成具体的段（只读，不得写库）。
  final Future<List<DbSegment>> Function(V183SegmentContext ctx) expand;
}

/// 还没实现的段：登记位已占好，实现 PR 把它换成 [DbSegment] / [DbSegmentGroup]。
final class PendingSegment extends V183Step {
  /// 见字段。
  const PendingSegment(super.id, {required super.owner});
}

/// 升级被拒绝的全部类型（v183 设计 §2.2、§2.4、§9；升级前还原点与升级锁覆盖每一次升级，不只 v183）：库原样不动或停在最后一个已提交的
/// 段，`user_version` 不前移。
///
/// 都是开库拒绝（[FushiDatabaseOpenRefusal]）：开库拦截器按这个标记把它们从
/// `DriftRemoteException` 里剥回原类型，app 层可以 `on PreUpgradeSnapshotNoSpaceException`
/// 这样按类型分派（「腾空间」「主程序正在升级数据」……）。新增拒绝类型加在本库里、
/// 实现本类即可，拦截器与 `switch` 自动覆盖。
sealed class V183UpgradeRefusal implements FushiDatabaseOpenRefusal {}

/// 第 3 批还有段或宿主文件步骤没实现时拒绝升级真实旧库（设计 §2.2）。库原样不动，
/// `user_version` 不前移；新装库不受影响。
final class Batch3IncompleteError extends Error implements V183UpgradeRefusal {
  /// 见字段。
  Batch3IncompleteError(this.pending);

  /// 未实现的段与宿主文件步骤（`<id> (<负责 PR>)`）。
  final List<String> pending;

  @override
  String toString() =>
      'Batch3IncompleteError: the v183 migration still has unimplemented '
      'segments or host steps, refusing to upgrade an existing database: '
      '${pending.join(', ')}';
}

/// 升级前还原点（`restore_points/<id>/fushi.db`，`restore_points.dart`）写不下：卷空间不够。
/// 每次升级都先拍还原点，写不下就拒绝升级、提示腾空间，不跳过快照（batch3 设计 §2.4、§10 Q7；
/// 还原点设计 `docs/specs/2026-11-25-auto-backup-restore-points.md`）。库原样不动。
final class PreUpgradeSnapshotNoSpaceException
    implements Exception, V183UpgradeRefusal {
  /// 见字段。
  const PreUpgradeSnapshotNoSpaceException({
    required this.dbFilePath,
    required this.snapshotPath,
  });

  /// 要升级的库文件。
  final String dbFilePath;

  /// 没写成的快照路径。
  final String snapshotPath;

  @override
  String toString() =>
      'PreUpgradeSnapshotNoSpaceException: not enough free space to write the '
      'pre-upgrade restore point $snapshotPath for $dbFilePath';
}

/// 另一个进程正持有写锁做 v183 升级（主进程 + `:popup` 同时开同一个旧库），等不到锁。
/// `:popup` 显示「主程序正在升级数据」并结束本次查词，不在原地重试（设计 §9）。
final class V183UpgradeBusyException implements Exception, V183UpgradeRefusal {
  /// 见字段。
  const V183UpgradeBusyException(this.segmentId);

  /// 等锁的段。
  final String segmentId;

  @override
  String toString() =>
      'V183UpgradeBusyException: another process is upgrading this database '
      '(segment $segmentId)';
}

/// `z99/verify` 的断言不成立：迁移结果不完整，`user_version` 不前移。
final class V183VerificationError extends Error implements V183UpgradeRefusal {
  /// 见字段。
  V183VerificationError(this.message);

  /// 哪条断言、哪些行。
  final String message;

  @override
  String toString() => 'V183VerificationError: $message';
}
