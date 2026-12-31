/// 覆写已有卡片的撤销（反馈 NRFGJuBBVY）的 app 侧：撤销要的旧内容留在这里，一次会话内、
/// 每张卡一份最近的，查词卡关掉再打开仍能撤。写卡与核对规则在 `runMinedNoteOverwrite`。
library;

import 'package:fushi_anki/fushi_anki.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/delegating_anki_repository.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 一次撤销给用户看的结局：[message] 恒有，[ok] 为真即卡已恢复。
typedef MinedNoteUndoReply = ({bool ok, String message});

class MinedNoteOverwriteUndo {
  MinedNoteOverwriteUndo._();

  static final MinedNoteOverwriteUndo instance = MinedNoteOverwriteUndo._();

  /// 最多记这么多张卡：旧内容是整张卡的字段，不无限攒。
  static const int maxUndo = 20;

  final Map<AnkiNoteHandle, MinedNoteOverwrite> _undo =
      <AnkiNoteHandle, MinedNoteOverwrite>{};

  bool canUndo(AnkiNoteHandle note) => _undo.containsKey(note);

  /// 经它覆写的卡都记下覆写前的内容；其余行为与 [repo] 完全一致。覆写可能隔着一整条取媒体
  /// 的链路（沉浸制卡），所以挂在仓库上、读旧内容紧挨着写入，而不是包在链路外面。
  BaseAnkiRepository recording(BaseAnkiRepository repo) =>
      _OverwriteRecordingRepository(inner: repo, undo: this);

  void _remember(AnkiNoteHandle note, MinedNoteOverwrite? overwrite) {
    // 没有新记录 = 这次没写成，或读不回来核对：前者旧记录仍然有效（撤销时会再核对一次），
    // 后者旧记录同样会在核对时被判「又改过」。
    if (overwrite == null) return;
    _undo.remove(note);
    _undo[note] = overwrite;
    if (_undo.length > maxUndo) _undo.remove(_undo.keys.first);
  }

  /// 把 [note] 恢复成最近一次覆写之前的样子。写回失败时旧内容留着，可以再试。
  Future<MinedNoteUndoReply> undo({
    required BaseAnkiRepository repo,
    required AnkiNoteHandle note,
  }) async {
    final MinedNoteOverwrite? last = _undo[note];
    if (last == null) return (ok: false, message: t.anki_overwrite_undo_none);
    try {
      await repo.undoMinedNoteOverwrite(last);
      _undo.remove(note);
      return (ok: true, message: t.anki_overwrite_undone);
    } on MinedNoteUndoException catch (e) {
      // 两种情形再试都不会成：不再给出撤销入口。
      _undo.remove(note);
      return (
        ok: false,
        message: switch (e.failure) {
          MinedNoteUndoFailure.noteGone => t.anki_mined_card_already_gone,
          MinedNoteUndoFailure.changedSince =>
            t.anki_overwrite_undo_changed_since,
        },
      );
    } on AnkiNoteCollectionMismatch {
      return (ok: false, message: t.anki_error_note_collection_changed);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('MinedNoteOverwriteUndo.undo', e, stack);
      return (ok: false, message: t.anki_card_action_failed);
    }
  }
}

class _OverwriteRecordingRepository extends DelegatingAnkiRepository {
  _OverwriteRecordingRepository({required super.inner, required this.undo});

  final MinedNoteOverwriteUndo undo;

  @override
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    final MinedNoteOverwriteResult result = await inner
        .overwriteMinedNoteUndoably(
          note: note,
          rawPayloadJson: rawPayloadJson,
          context: context,
        );
    undo._remember(note, result.undo);
    return result.outcome;
  }
}
