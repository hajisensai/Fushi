/// 复习撤销栈：挂在 [SrsCollection] 实例上，不挂在复习页 State 上。
///
/// 以前撤销栈是 `_SrsReviewPageState` 的字段，退出复习页（State dispose）整栈随之丢失，
/// 重新进入复习页后「撤销」不可用（反馈 gvyN7EzzDD）。Anki 的撤销队列属于 Collection，
/// 离开复习界面再回来照样能撤上一次评分；这里同理按 store 持有：
///
/// - 与 store 同生命周期（[Expando]）：切 profile / 关模块时 [srsCollectionProvider] 换了 store，
///   旧栈随旧 store 一起回收，不会把别的 profile 的评分撤到当前库上。
/// - 进程内、不落库：重启 app 后为空（与 Anki 关闭集合后撤销队列清空一致）。
/// - 评分撤销仍走 [SrsDbStore.undo] 的历史校验（别的设备已复习过这张卡时返回 false）。
/// - 暂停 / 搁置 / 旗标 / 移牌组 / 删除笔记 / 编辑的撤销按撤销凭据走 [SrsDbStore.revertEdits]：只还原之后没被
///   别人动过的字段，被动过的保留现值（srs_edit_undo.dart）。
/// - 栈深上限 [kSrsReviewUndoLimit]，超出丢最早一步。
library;

import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart' show uuidV7;

/// 撤销栈最多保留的步数（超出丢最早的）。
const int kSrsReviewUndoLimit = 50;

/// 撤销栈的一步。[logId] 非 null = 撤一条评分 / 重置日志；否则按 [edits] 还原字段。
class SrsReviewUndoStep {
  const SrsReviewUndoStep({
    required this.cardId,
    this.logId,
    this.edits,
    this.ratingSession,
  }) : assert(logId != null || edits != null);

  final String cardId;
  final String? logId;
  final SrsEditUndo? edits;

  /// 只有评分带所属会话的标识，重置和别的会话里的评分不改变本次已复习数。
  final Object? ratingSession;
}

class _UndoEntry {
  _UndoEntry(this.step);
  final SrsReviewUndoStep step;
  // 跨页面、跨网络重发共用，回包丢失时主机能认出已完成的写入。
  late final String requestId = uuidV7();
}

typedef SrsReviewUndoOutcome = ({
  SrsReviewUndoStep step,
  bool blocked,
  int kept,
});

/// 一个 store 的复习撤销栈（[SrsReviewUndoStack.of]）。
class SrsReviewUndoStack {
  SrsReviewUndoStack._(this._store);

  final SrsCollection _store;

  static final Expando<SrsReviewUndoStack> _stacks =
      Expando<SrsReviewUndoStack>('srsReviewUndo');

  /// [store] 的撤销栈；首次访问时建。
  static SrsReviewUndoStack of(SrsCollection store) =>
      _stacks[store] ??= SrsReviewUndoStack._(store);

  final List<_UndoEntry> _steps = <_UndoEntry>[];
  bool _inFlight = false;

  bool get isEmpty => _steps.isEmpty;
  bool get isNotEmpty => _steps.isNotEmpty;
  int get length => _steps.length;

  void push(SrsReviewUndoStep step) {
    _steps.add(_UndoEntry(step));
    if (_steps.length > kSrsReviewUndoLimit) _steps.removeAt(0);
  }

  SrsReviewUndoStep? get latest => _steps.lastOrNull?.step;

  /// 只有拿到明确结果（含历史已变、部分撤回）才消耗凭据。失败时留在原位，
  /// 成功则在重载页面之前就消耗。按条目身份移除，不能误删等待期间新压入的步骤。
  Future<SrsReviewUndoOutcome?> undoLast() async {
    if (_inFlight || _steps.isEmpty) return null;
    _inFlight = true;
    final _UndoEntry entry = _steps.last;
    final SrsReviewUndoStep step = entry.step;
    try {
      bool blocked = false;
      int kept = 0;
      if (step.logId case final String logId) {
        blocked = !await _store.undo(
          step.cardId,
          logId,
          requestId: entry.requestId,
        );
      } else {
        final SrsEditUndoResult result = await _store.revertEdits(
          step.edits!,
          requestId: entry.requestId,
        );
        kept = result.kept.length;
      }
      _steps.remove(entry);
      return (step: step, blocked: blocked, kept: kept);
    } finally {
      _inFlight = false;
    }
  }
}
