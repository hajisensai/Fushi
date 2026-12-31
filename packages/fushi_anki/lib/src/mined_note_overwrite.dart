import 'package:fushi_core/fushi_core.dart' show fushiDebugPrint;

import 'anki_models.dart';
import 'anki_note_handle.dart';

/// 覆写一张已制卡片并留下撤销它要的东西（反馈 NRFGJuBBVY：浏览器扩展能改已有的卡，就得能
/// 改回去）。
///
/// 写卡本身仍是各后端的 `updateMinedNote`（渲染、媒体、标签、「只覆写这些字段」、「追加
/// 语境」都由它决定），这里只在它前后各读一次整张卡：变了哪些字段、原来是什么，以卡上的
/// 实际内容为准，不去猜那条链路写了哪几个字段。覆写时并进去的标签不在撤销范围内。

/// 撤不回的原因。
enum MinedNoteUndoFailure {
  /// 卡已不在。
  noteGone,

  /// 覆写之后那些字段又被改过：不覆盖那份改动。
  changedSince,
}

/// 按字段改一张卡（[runMinedNoteFieldEdit]）没改成的原因；后端错误照原样抛。
class MinedNoteEditException implements Exception {
  /// 卡已不在。
  const MinedNoteEditException.noteGone() : unknownFields = const <String>[];

  /// 这张卡没有 [unknownFields] 这些字段。
  const MinedNoteEditException.unknownFields(this.unknownFields);

  final List<String> unknownFields;

  bool get noteGone => unknownFields.isEmpty;

  @override
  String toString() => noteGone
      ? 'MinedNoteEditException: note gone'
      : 'MinedNoteEditException: unknown fields ${unknownFields.join(', ')}';
}

class MinedNoteUndoException implements Exception {
  const MinedNoteUndoException(this.failure);

  final MinedNoteUndoFailure failure;

  @override
  String toString() => 'MinedNoteUndoException: ${failure.name}';
}

/// 一次覆写的撤销记录，只含真的变了的字段。
class MinedNoteOverwrite {
  const MinedNoteOverwrite({
    required this.note,
    required this.before,
    required this.after,
  });

  final AnkiNoteHandle note;

  /// 字段名 → 覆写前的值，撤销写回它。
  final Map<String, String> before;

  /// 字段名 → 覆写后读回来的值。撤销时卡上还是它，才说明没有别处再改过。
  final Map<String, String> after;
}

/// [undo] 为 null：卡没有变（覆写没成 / 内容相同），或覆写后读不回卡、无从核对。
typedef MinedNoteOverwriteResult = ({
  MineOutcome outcome,
  MinedNoteOverwrite? undo,
});

typedef MinedNoteFieldReader =
    Future<Map<String, String>?> Function(AnkiNoteHandle note);
typedef MinedNoteFieldWriter =
    Future<void> Function(AnkiNoteHandle note, Map<String, String> fields);

/// 覆写的唯一实现。[read] 在问不到后端时必须抛，不能折成「没有这张卡」。
///
/// 覆写前读不到原样就不写：那样写下去是撤不回的。覆写报失败时也照样比对——回包丢了、
/// 卡其实已经写成的情形同样要撤得回。
Future<MinedNoteOverwriteResult> runMinedNoteOverwrite({
  required AnkiNoteHandle note,
  required MinedNoteFieldReader read,
  required Future<MineOutcome> Function() update,
}) async {
  final Map<String, String>? before;
  try {
    before = await read(note);
  } on Exception catch (e, stack) {
    return (
      outcome: MineOutcome.failure(
        'The card to overwrite could not be read: $e',
        error: e,
        stackTrace: stack,
      ),
      undo: null,
    );
  }
  if (before == null) {
    return (
      outcome: MineOutcome.failure('The card to overwrite no longer exists.'),
      undo: null,
    );
  }
  final MineOutcome outcome = await update();
  final Map<String, String>? after;
  try {
    after = await read(note);
  } on Exception catch (e, stack) {
    fushiDebugPrint('runMinedNoteOverwrite: read back failed: $e\n$stack');
    return (outcome: outcome, undo: null);
  }
  if (after == null) return (outcome: outcome, undo: null);
  return (outcome: outcome, undo: _changesBetween(note, before, after));
}

/// [before] → [after] 之间变了的字段；没变为 null。
MinedNoteOverwrite? _changesBetween(
  AnkiNoteHandle note,
  Map<String, String> before,
  Map<String, String> after,
) {
  final Map<String, String> old = <String, String>{
    for (final MapEntry<String, String> e in before.entries)
      if (after.containsKey(e.key) && after[e.key] != e.value) e.key: e.value,
  };
  if (old.isEmpty) return null;
  return MinedNoteOverwrite(
    note: note,
    before: old,
    after: <String, String>{
      for (final String field in old.keys) field: after[field]!,
    },
  );
}

/// 只把 [fields] 点名的字段改成给定的值（原样写进卡，不经制卡渲染），返回撤销记录；
/// 卡上本来就是这些值时不写、返回 null。
///
/// 写报失败时照样读回来比对：回包丢了、卡其实已经改成的，算改成（有撤销记录）；没变才抛。
Future<MinedNoteOverwrite?> runMinedNoteFieldEdit({
  required AnkiNoteHandle note,
  required Map<String, String> fields,
  required MinedNoteFieldReader read,
  required MinedNoteFieldWriter write,
}) async {
  final Map<String, String>? before = await read(note);
  if (before == null) throw const MinedNoteEditException.noteGone();
  final List<String> unknown = <String>[
    for (final String name in fields.keys)
      if (!before.containsKey(name)) name,
  ];
  if (unknown.isNotEmpty) throw MinedNoteEditException.unknownFields(unknown);
  final Map<String, String> changes = <String, String>{
    for (final MapEntry<String, String> e in fields.entries)
      if (before[e.key] != e.value) e.key: e.value,
  };
  if (changes.isEmpty) return null;
  final Map<String, String> assumed = <String, String>{...before, ...changes};
  try {
    await write(note, changes);
  } on AnkiNoteCollectionMismatch {
    rethrow;
  } on Exception catch (e, stack) {
    Map<String, String>? now;
    try {
      now = await read(note);
    } on Exception catch (readError) {
      fushiDebugPrint('runMinedNoteFieldEdit: read back failed: $readError');
    }
    final MinedNoteOverwrite? landed = now == null
        ? null
        : _changesBetween(note, before, now);
    if (landed == null) Error.throwWithStackTrace(e, stack);
    return landed;
  }
  try {
    final Map<String, String>? after = await read(note);
    if (after != null) return _changesBetween(note, before, after);
  } on Exception catch (e) {
    // 写成了、只是读不回来：按写进去的值记账，撤销前会再核对一次。
    fushiDebugPrint('runMinedNoteFieldEdit: read back failed: $e');
  }
  return _changesBetween(note, before, assumed);
}

/// 撤销 [overwrite]：只把变过的字段写回原值，其余字段不提交。
Future<void> runMinedNoteOverwriteUndo({
  required MinedNoteOverwrite overwrite,
  required MinedNoteFieldReader read,
  required MinedNoteFieldWriter write,
}) async {
  final Map<String, String>? current = await read(overwrite.note);
  if (current == null) {
    throw const MinedNoteUndoException(MinedNoteUndoFailure.noteGone);
  }
  if (overwrite.after.entries.any(
    (MapEntry<String, String> e) =>
        current[e.key] != e.value && current[e.key] != overwrite.before[e.key],
  )) {
    throw const MinedNoteUndoException(MinedNoteUndoFailure.changedSince);
  }
  await write(overwrite.note, overwrite.before);
}
