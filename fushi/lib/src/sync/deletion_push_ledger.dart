import 'dart:convert';

import 'package:crypto/crypto.dart' show sha1;
import 'package:fushi/src/sync/sync_baseline_scope.dart'
    show baselineStorageDimension;
import 'package:fushi_core/fushi_core.dart';

/// 一条「从所有设备删除」对某台互联 host 的推送进度。
///
/// 四个状态各是一个类型，持久化时各占一个 `sync_baselines` 维度
/// （[DeletionPushLedger]），不再把含义编码进同一个整数的正负与哨兵值里——
/// 那种写法里「结果不明」是一个读到就抛错的值，没有任何一条路能把它写成别的
/// （拍板 pr5155a）。
sealed class DeletionPushState {
  const DeletionPushState();
}

/// 还没向这台 host 发过。
final class DeletionPushUnsent extends DeletionPushState {
  const DeletionPushUnsent();
}

/// 带回执发出、还没拿到回包。host 按操作 ID 去重，用同一个 [hostCutoff] 原样
/// 重发是安全的。
final class DeletionPushPending extends DeletionPushState {
  const DeletionPushPending(this.hostCutoff);

  /// 首次派发前读到的 host 时钟；host 只删本机入库时刻不晚于它的那一份。
  final int hostCutoff;
}

/// 向不支持回执的 host 发出、没拿到回包：删没删成不知道。不能原样重发（host
/// 无从去重，删后重新入库的同键条目会被误删），由 [resolveUnacknowledged] 的
/// 证据终结。
final class DeletionPushUnacknowledged extends DeletionPushState {
  const DeletionPushUnacknowledged();
}

/// 已确认落到 host 上（拿到回包，或核对到 host 上这条已是删除状态）。
final class DeletionPushConfirmed extends DeletionPushState {
  const DeletionPushConfirmed();
}

/// [DeletionPushUnacknowledged] 的下一步。
enum UnacknowledgedDeletionStep {
  /// host 自己的删除墓碑里有这条：它现在就是删除状态（host 重新入库会清掉
  /// 自己的墓碑），删除意图已经成立。
  confirm,

  /// host 上没有这条的墓碑、但 host 现在支持回执：用当前 host 时钟当上限带回执
  /// 重发，之后的丢包由回执去重。
  resendWithReceipt,

  /// host 上没有墓碑、也不支持回执：没有任何证据，也没有安全的重发方式。这条
  /// 留在原状态、不阻塞其它删除，本轮记一条「对端版本过旧」；host 升级或它的
  /// 墓碑出现后自动走上面两条之一。
  park,
}

/// 纯函数：按能拿到的证据给 [DeletionPushUnacknowledged] 定下一步。
UnacknowledgedDeletionStep resolveUnacknowledged({
  required bool hostHasTombstone,
  required bool hostIssuesReceipts,
}) {
  if (hostHasTombstone) return UnacknowledgedDeletionStep.confirm;
  return hostIssuesReceipts
      ? UnacknowledgedDeletionStep.resendWithReceipt
      : UnacknowledgedDeletionStep.park;
}

/// 某台 host 名下的删除推送账本：操作 ID → [DeletionPushState]。
///
/// 一个操作同一时刻只占一个状态维度；[mark] 在一个事务里清掉其它两个维度再写，
/// 读不到「既待确认又已确认」的中间态。维度带 host 标签后缀
/// （[baselineStorageDimension]），host 键归并（`host_keyed_state.dart`）按后缀
/// 整体搬迁，不需要在那边登记。
class DeletionPushLedger {
  DeletionPushLedger._(
    this._db,
    this._hostTag,
    this._pending,
    this._unacknowledged,
    this._confirmed,
  );

  /// 带回执发出、待回包：值是 host 时钟上限。
  static const String pendingDimension = 'deletion.push.pending';

  /// 无回执发出、结果不明：值是墓碑的 deletedAt（只作留痕，不参与判定）。
  static const String unacknowledgedDimension = 'deletion.push.unacknowledged';

  /// 已确认：值是墓碑的 deletedAt（同上）。
  static const String confirmedDimension = 'deletion.push.confirmed';

  /// 一次读齐 [hostTag] 名下三个维度（每轮三条查询，不逐条墓碑查库）。
  static Future<DeletionPushLedger> load(
    FushiDatabase db,
    String? hostTag,
  ) async => DeletionPushLedger._(
    db,
    hostTag,
    await db.getSyncBaselinesForDimension(
      baselineStorageDimension(pendingDimension, hostTag),
    ),
    await db.getSyncBaselinesForDimension(
      baselineStorageDimension(unacknowledgedDimension, hostTag),
    ),
    await db.getSyncBaselinesForDimension(
      baselineStorageDimension(confirmedDimension, hostTag),
    ),
  );

  /// 同一条墓碑恒得同一个操作 ID（host 用它给回执去重）。
  static String operationIdOf(String deviceId, SyncDeletionTombstoneRow row) =>
      sha1
          .convert(
            utf8.encode(
              jsonEncode(<Object>[
                deviceId,
                row.mediaType,
                row.itemKey,
                row.deletedAt,
              ]),
            ),
          )
          .toString();

  final FushiDatabase _db;
  final String? _hostTag;
  final Map<String, int> _pending;
  final Map<String, int> _unacknowledged;
  final Map<String, int> _confirmed;

  DeletionPushState stateOf(String operationId) {
    if (_confirmed.containsKey(operationId)) {
      return const DeletionPushConfirmed();
    }
    final int? cutoff = _pending[operationId];
    if (cutoff != null) return DeletionPushPending(cutoff);
    if (_unacknowledged.containsKey(operationId)) {
      return const DeletionPushUnacknowledged();
    }
    return const DeletionPushUnsent();
  }

  /// 发出去了但还没终结的操作：不论它的墓碑落在推送基线窗口的哪一侧，每轮都要
  /// 再看一次——基线只管「哪些墓碑是新闻」，不管「哪些操作没结」。
  bool isOpen(String operationId) =>
      _pending.containsKey(operationId) ||
      _unacknowledged.containsKey(operationId);

  /// 把 [operationId] 记成 [state]（[deletedAt] 是那条墓碑的删除时刻）。
  Future<void> mark(
    String operationId,
    DeletionPushState state, {
    required int deletedAt,
  }) async {
    final Map<String, int>? target = switch (state) {
      DeletionPushUnsent() => null,
      DeletionPushPending() => _pending,
      DeletionPushUnacknowledged() => _unacknowledged,
      DeletionPushConfirmed() => _confirmed,
    };
    final int value = switch (state) {
      DeletionPushPending(:final int hostCutoff) => hostCutoff,
      _ => deletedAt,
    };
    final List<(String, Map<String, int>)> slots = <(String, Map<String, int>)>[
      (pendingDimension, _pending),
      (unacknowledgedDimension, _unacknowledged),
      (confirmedDimension, _confirmed),
    ];
    await _db.transaction(() async {
      for (final (String logical, Map<String, int> slot) in slots) {
        final String dimension = baselineStorageDimension(logical, _hostTag);
        if (identical(slot, target)) {
          await _db.setSyncBaseline(operationId, dimension, value);
        } else if (slot.containsKey(operationId)) {
          await _db.deleteSyncBaseline(operationId, dimension);
        }
      }
    });
    for (final (String _, Map<String, int> slot) in slots) {
      if (identical(slot, target)) {
        slot[operationId] = value;
      } else {
        slot.remove(operationId);
      }
    }
  }
}
