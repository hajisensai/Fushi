/// 撤回刚制的卡 / 删除已制卡（反馈 JNyykxvuY9）的唯一执行点。
///
/// 两个入口共用这里：
/// * 制卡成功提示上的「撤销」（`FushiToast.showMine(undo: …)`，视频页 OSD 同理）；
/// * 已制卡 ✓ 对话框里的「从 Anki 删除这张卡」（`showAnkiMinedCardActionSheet`）。
///
/// 删除本身由后端做（[BaseAnkiRepository.deleteMinedNote]：AnkiConnect `deleteNotes`
/// / AnkiDroid ContentProvider / Fushi 复习 Rust 核心删除走同步墓碑）；这里负责门控
/// （后端删不了就**不给**按钮）、留痕，以及删完让正在显示 ✓ 的界面重新查一次
/// （[MinedStateSignal]——查词弹窗据此重问 `duplicateCheck`，✓ 变回 +）。
library;

import 'package:fushi_anki/fushi_anki.dart';

import 'package:fushi/src/anki/mined_state_signal.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/i18n/strings.g.dart';

/// 一次删除的结局。
enum MinedCardDeleteResult {
  /// 删掉了。
  deleted,

  /// 后端明确回答这张 note 已经不在了（别处先删了）。
  alreadyGone,

  /// 删除请求失败（后端不可达 / 出错），卡可能还在。
  failed,

  /// 拍板台 pr5240a：这张卡出自的那份收藏已不是 Anki 此刻用的那份（换了 Anki 应用 /
  /// profile / 地址），后端没删任何卡——同号的是另一份收藏里的别的卡。
  collectionChanged,
}

/// 删掉 [note] 并通知制卡态变了。[expression] 已知时只让这个词重新探测。
Future<MinedCardDeleteResult> deleteMinedCard({
  required BaseAnkiRepository repo,
  required AnkiNoteHandle note,
  String? expression,
}) async {
  final MinedCardDeleteResult result;
  try {
    result = await repo.deleteMinedNote(note)
        ? MinedCardDeleteResult.deleted
        : MinedCardDeleteResult.alreadyGone;
  } on AnkiNoteCollectionMismatch {
    return MinedCardDeleteResult.collectionChanged;
  } catch (e, stack) {
    ErrorLogService.instance.log('deleteMinedCard', e, stack);
    return MinedCardDeleteResult.failed;
  }
  final String word = expression?.trim() ?? '';
  if (word.isEmpty) {
    MinedStateSignal.instance.notifyAll();
  } else {
    MinedStateSignal.instance.notifyWord(word);
  }
  return result;
}

/// 制卡成功提示上「撤销」按钮背后的动作。
///
/// 只由 [MinedCardUndo.of] 构造：拿得到笔记句柄、且后端删得了时才有；否则为 null，
/// 提示上就不出按钮（AnkiMobile、互联转发、进了待发队列的卡都属于这一类）。
class MinedCardUndo {
  const MinedCardUndo._({
    required this.repo,
    required this.note,
    required this.expression,
  });

  /// 成功制卡（不含覆写、不含进待发队列）且后端支持删除时返回撤销动作。
  static MinedCardUndo? of(
    BaseAnkiRepository repo,
    MineOutcome outcome, {
    String? expression,
  }) {
    final AnkiNoteHandle? note = outcome.note;
    if (outcome.result != MineResult.success || note == null) return null;
    if (!repo.canDeleteMinedNotes) return null;
    return MinedCardUndo._(repo: repo, note: note, expression: expression);
  }

  final BaseAnkiRepository repo;
  final AnkiNoteHandle note;
  final String? expression;

  /// 删掉刚加的卡。
  Future<MinedCardDeleteResult> run() =>
      deleteMinedCard(repo: repo, note: note, expression: expression);
}

/// 删除结局的用户文案（toast 与视频 OSD 共用）。
String minedCardDeleteResultText(MinedCardDeleteResult result) =>
    switch (result) {
      MinedCardDeleteResult.deleted => t.anki_mined_card_deleted,
      MinedCardDeleteResult.alreadyGone => t.anki_mined_card_already_gone,
      MinedCardDeleteResult.failed => t.anki_mined_delete_failed,
      MinedCardDeleteResult.collectionChanged =>
        t.anki_error_note_collection_changed,
    };

/// 删除结局的提示语义色。
ToastSeverity minedCardDeleteResultSeverity(MinedCardDeleteResult result) =>
    switch (result) {
      MinedCardDeleteResult.deleted => ToastSeverity.success,
      MinedCardDeleteResult.alreadyGone => ToastSeverity.info,
      MinedCardDeleteResult.failed => ToastSeverity.error,
      MinedCardDeleteResult.collectionChanged => ToastSeverity.warning,
    };

/// 一次制卡结果提示上的**唯一**动作按钮（用户 2026-11-22 重设计：每种结果有自己的下一步）：
/// 成功 →「撤销」；复习库要升级的失败 →「打开复习」；进了待发队列 →「查看队列」；
/// 重复且调用方给了 [addAnyway] →「仍要添加」。都不适用时 null，卡片不出按钮。
/// 「重试」不在这里：只有手里有重发闭包的调用方（视频页）自己给。
MineNoticeAction? mineResultToastAction(
  BaseAnkiRepository repo,
  MineOutcome outcome, {
  String? expression,
  bool overwrite = false,
  Future<void> Function()? addAnyway,
}) =>
    minedCardUndoToastAction(
      repo,
      outcome,
      expression: expression,
      overwrite: overwrite,
    ) ??
    mineFailureToastAction(outcome) ??
    mineQueuedToastAction(outcome) ??
    mineAddAnywayToastAction(outcome, addAnyway);

/// 制卡成功 toast 上的「撤销」按钮：[outcome] 不可撤（见 [MinedCardUndo.of]）时
/// 返回 null，toast 就不出按钮。点下删卡，结局再用一条 toast 说出来。
///
/// [overwrite]：这次是覆写已有卡（结果里的 note id 是**原来那张**）——撤销等于删掉
/// 用户原有的卡，绝不能给。
MineNoticeAction? minedCardUndoToastAction(
  BaseAnkiRepository repo,
  MineOutcome outcome, {
  String? expression,
  bool overwrite = false,
}) {
  if (overwrite) return null;
  final MinedCardUndo? undo = MinedCardUndo.of(
    repo,
    outcome,
    expression: expression,
  );
  if (undo == null) return null;
  return MineNoticeAction(
    label: t.card_notice_undo,
    onPressed: () async {
      final MinedCardDeleteResult result = await undo.run();
      FushiToast.show(
        msg: minedCardDeleteResultText(result),
        severity: minedCardDeleteResultSeverity(result),
      );
    },
  );
}
