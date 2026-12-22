/// 已经做好的卡片，事后把主释义换成另一本词典的释义（拍板 b3m0LAqu-p）的 app 侧
/// 唯一执行点：app 内的已制卡对话框（`AnkiMainDefinitionSwapper`）与 app 外查词卡的
/// 页内面板（桥 `swapMainDefinition`）都走这里。写卡规则在 `runMainDefinitionSwap`。
library;

import 'dart:convert';

import 'package:collection/collection.dart' show MapEquality;
import 'package:fushi_anki/fushi_anki.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 查词弹窗载荷 [fields] 里有这个词释义的词典，按弹窗里的顺序。没有载荷 / 坏形状为空，
/// 界面据此不出入口。
List<String> mainDefinitionDictionaries(Map<String, String>? fields) {
  final String raw = fields?['singleGlossaries'] ?? '';
  if (raw.isEmpty) return const <String>[];
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return const <String>[];
  }
  if (decoded is! Map) return const <String>[];
  return <String>[
    for (final MapEntry<Object?, Object?> e in decoded.entries)
      if (e.key is String && '${e.value ?? ''}'.trim().isNotEmpty)
        e.key! as String,
  ];
}

/// 一次替换 / 撤销给用户看的结局：[message] 恒有，[ok] 为真即已写进卡片。
typedef MainDefinitionReply = ({bool ok, String message});

/// 替换与撤销。撤销要的旧值留在这里（一次会话内、每张卡一份最近的），对话框或查词卡
/// 关掉再打开仍能撤。
class MinedCardMainDefinition {
  MinedCardMainDefinition._();

  static final MinedCardMainDefinition instance = MinedCardMainDefinition._();

  /// 最多记这么多张卡：旧值是整段释义 HTML，不无限攒。
  static const int maxUndo = 20;

  final Map<AnkiNoteHandle, MainDefinitionSwap> _undo =
      <AnkiNoteHandle, MainDefinitionSwap>{};

  bool canUndo(AnkiNoteHandle note) => _undo.containsKey(note);

  /// 把 [note] 的主释义换成 [dictionary] 的。[fields] 是查词弹窗的制卡载荷，词典图片
  /// 须已由调用方落进缓存（`writeDictionaryMediaCache`，与制卡同一前置）。
  Future<MainDefinitionReply> swap({
    required BaseAnkiRepository repo,
    required AnkiNoteHandle note,
    required Map<String, String> fields,
    required String dictionary,
  }) => _guard('swap', () async {
    final MainDefinitionSwap done = await repo.swapMainDefinition(
      note: note,
      rawPayloadJson: jsonEncode(fields),
      dictionary: dictionary,
    );
    // 连着换几本时撤销回到最初那份（可能是用户手写的），不是上一本。中间被别处改过就
    // 从这次的旧值算起。
    final MainDefinitionSwap? previous = _undo.remove(note);
    _undo[note] =
        previous != null &&
            const MapEquality<String, String>().equals(
              previous.after,
              done.before,
            )
        ? MainDefinitionSwap(
            note: note,
            dictionary: dictionary,
            before: previous.before,
            after: done.after,
          )
        : done;
    if (_undo.length > maxUndo) _undo.remove(_undo.keys.first);
    return t.anki_main_definition_changed(dictionary: dictionary);
  });

  /// 撤销 [note] 的替换，回到这次会话里第一次换之前。写回失败时旧值留着，可以再试。
  Future<MainDefinitionReply> undo({
    required BaseAnkiRepository repo,
    required AnkiNoteHandle note,
  }) => _guard('undo', () async {
    final MainDefinitionSwap? last = _undo[note];
    if (last == null) {
      throw const MainDefinitionSwapException(
        MainDefinitionSwapFailure.changedSince,
      );
    }
    await repo.undoMainDefinitionSwap(last);
    _undo.remove(note);
    return t.anki_main_definition_restored;
  });

  Future<MainDefinitionReply> _guard(
    String action,
    Future<String> Function() body,
  ) async {
    try {
      return (ok: true, message: await body());
    } on MainDefinitionSwapException catch (e) {
      return (
        ok: false,
        message: switch (e.failure) {
          MainDefinitionSwapFailure.noMainDefinitionField =>
            t.anki_main_definition_no_field,
          MainDefinitionSwapFailure.dictionaryHasNoEntry =>
            t.anki_main_definition_no_entry,
          MainDefinitionSwapFailure.noteGone => t.anki_mined_card_already_gone,
          MainDefinitionSwapFailure.changedSince =>
            t.anki_main_definition_changed_since,
        },
      );
    } on AnkiNoteCollectionMismatch {
      return (ok: false, message: t.anki_error_note_collection_changed);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('MinedCardMainDefinition.$action', e, stack);
      return (ok: false, message: t.anki_card_action_failed);
    } on StateError catch (e, stack) {
      // 后端用 StateError 表示「笔记读不到 / 没有这个字段」。
      ErrorLogService.instance.log('MinedCardMainDefinition.$action', e, stack);
      return (ok: false, message: t.anki_card_action_failed);
    }
  }
}
