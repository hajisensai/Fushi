import 'anki_models.dart';

/// 反馈 u1ikGj0ams：已有卡「追加语境」——把这次的例句 / 图 / 音频 / 来源写进笔记类型
/// 的**下一个空编号槽**（`Sentence1/Picture1/Audio1` → `Sentence2/Picture2/Audio2`），
/// 不覆盖原来那一份、也不另建重复卡。
///
/// 槽的判定只在这里写一次（纯函数，三个后端与覆写对话框共用）：
///
/// - **槽族**：字段映射里的一个字段（`Sentence1`，或不带编号的 `Sentence`）加上这张
///   卡上与它同名、只差结尾编号的字段（`Sentence2`、`Sentence3`…；不带编号的字段认
///   `Sentence2` / `Sentence 2` / `Sentence_2` / `Sentence-2`）。没有编号兄弟的映射
///   字段（`Expression`、`Glossary`…）不成槽族，追加时一个都不动。
/// - **槽**：各槽族里编号相同的那一组字段。一个槽「空」= 这一组字段全是空的
///   （Anki 编辑器留下的 `<br>` / `&nbsp;` 也算空）。
/// - **追加**：从映射字段自己的编号起往上找第一个空槽，把这次渲染出的值写进去；
///   这次没有内容的槽族（没截图 / 没音频）不点名。槽的上限就是笔记类型里建了多少
///   组编号字段。
///
/// 与设计系统、平台无关。

/// 一个槽族：[mappedField] 是字段映射里的那个字段，[fieldBySlot] 是编号 → 字段名
/// （含 [mappedField] 自己，按编号升序，至少两项）。
final class AnkiContextSlotFamily {
  const AnkiContextSlotFamily({
    required this.mappedField,
    required this.fieldBySlot,
  });

  final String mappedField;
  final Map<int, String> fieldBySlot;
}

/// [planAppendContext] 的结论。
sealed class AnkiAppendContextPlan {
  const AnkiAppendContextPlan();
}

/// 写进第 [slot] 个槽：[fields] 是要写的字段名 → 值（非空，只含这次有内容的字段）。
final class AnkiAppendContextWrite extends AnkiAppendContextPlan {
  const AnkiAppendContextWrite({required this.slot, required this.fields});

  final int slot;
  final Map<String, String> fields;
}

/// 追加不了：[errorCode] 是 [AnkiErrorCode] 里的 `appendContext*` 之一。
final class AnkiAppendContextRejected extends AnkiAppendContextPlan {
  const AnkiAppendContextRejected({
    required this.errorCode,
    required this.message,
  });

  final String errorCode;
  final String message;

  MineOutcome toOutcome() => MineOutcome.failure(message, errorCode: errorCode);
}

final RegExp _trailingNumber = RegExp(r'^(.*?)(\d+)$');
final RegExp _blankMarkup = RegExp(
  r'<br\s*/?>|</?(?:div|p|span)\s*>|&nbsp;|\s',
  caseSensitive: false,
);

/// 字段值算不算空：空白、Anki 编辑器清空字段后留下的 `<br>` / `<div></div>` /
/// `&nbsp;` 都算空；有任何别的标签（`<img>`）或文字（含 `[sound:…]`）就不算。
bool isBlankAnkiFieldValue(String? value) =>
    value == null || value.replaceAll(_blankMarkup, '').isEmpty;

/// [mappedField] 在 [noteFields]（这张卡实际有的字段名）里的槽族；没有编号更大的
/// 兄弟字段时为 null。
AnkiContextSlotFamily? contextSlotFamilyOf(
  String mappedField,
  Iterable<String> noteFields,
) {
  final RegExpMatch? own = _trailingNumber.firstMatch(mappedField);
  final int ownSlot = own == null ? 1 : int.parse(own.group(2)!);
  // 带编号：兄弟是「同一个词干 + 别的编号」。不带编号：自己算 1 号，兄弟允许在
  // 字段名与编号之间有一个分隔符。
  final RegExp sibling = own == null
      ? RegExp('^${RegExp.escape(mappedField)}[ _-]?(\\d+)\$')
      : RegExp('^${RegExp.escape(own.group(1)!)}(\\d+)\$');
  final Map<int, String> bySlot = <int, String>{ownSlot: mappedField};
  for (final String name in noteFields) {
    if (name == mappedField) continue;
    final RegExpMatch? m = sibling.firstMatch(name);
    if (m == null) continue;
    final int slot = int.parse(m.group(1)!);
    if (slot > ownSlot) bySlot.putIfAbsent(slot, () => name);
  }
  if (bySlot.length < 2) return null;
  final List<int> order = bySlot.keys.toList()..sort();
  return AnkiContextSlotFamily(
    mappedField: mappedField,
    fieldBySlot: <int, String>{
      for (final int slot in order) slot: bySlot[slot]!,
    },
  );
}

/// [mappedFields] 里成槽族的那些（[noteFields] 里没有的映射字段不算）。
List<AnkiContextSlotFamily> contextSlotFamilies({
  required Iterable<String> mappedFields,
  required Iterable<String> noteFields,
}) {
  final List<String> onNote = noteFields.toList();
  final Set<String> known = onNote.toSet();
  // 一个字段只归一个槽族：`Sentence1` 与 `Sentence2` 都进了映射时，`Sentence2` 是
  // `Sentence1` 的 2 号槽，不再另起一族。
  final Set<String> claimed = <String>{};
  final List<AnkiContextSlotFamily> out = <AnkiContextSlotFamily>[];
  for (final String field in mappedFields) {
    if (!known.contains(field) || claimed.contains(field)) continue;
    final AnkiContextSlotFamily? family = contextSlotFamilyOf(field, onNote);
    if (family == null) continue;
    claimed.addAll(family.fieldBySlot.values);
    out.add(family);
  }
  return out;
}

/// 这种笔记类型有没有可追加的编号槽（覆写对话框据此决定出不出「追加语境」开关）。
///
/// 这里手上没有字段映射，就把每个字段都当作可能被映射的来看：只要有一组只差结尾
/// 编号的字段就算有。真正追加时按映射再判一次（[planAppendContext]）。
bool hasContextSlots(Iterable<String> noteFields) {
  final List<String> onNote = noteFields.toList();
  return contextSlotFamilies(
    mappedFields: onNote,
    noteFields: onNote,
  ).isNotEmpty;
}

/// 算出这次追加要写哪些字段。
///
/// [existingFields]：这张卡现有的字段名 → 值。[rendered]：这次按字段映射渲染出的
/// 字段名 → 值（键 = 全部映射字段，值可以为空）。
AnkiAppendContextPlan planAppendContext({
  required Map<String, String> existingFields,
  required Map<String, String> rendered,
}) {
  final List<AnkiContextSlotFamily> families = contextSlotFamilies(
    mappedFields: rendered.keys,
    noteFields: existingFields.keys,
  );
  if (families.isEmpty) {
    return const AnkiAppendContextRejected(
      errorCode: AnkiErrorCode.appendContextNoSlots,
      message:
          'This note type has no numbered fields (Sentence1, Sentence2, …) '
          'for the mapped fields — nothing to append to.',
    );
  }
  final List<AnkiContextSlotFamily> withContent = <AnkiContextSlotFamily>[
    for (final AnkiContextSlotFamily family in families)
      if (!isBlankAnkiFieldValue(rendered[family.mappedField])) family,
  ];
  if (withContent.isEmpty) {
    return const AnkiAppendContextRejected(
      errorCode: AnkiErrorCode.appendContextEmpty,
      message:
          'The numbered fields have no content for this card — '
          'nothing was changed.',
    );
  }
  final List<int> slots = <int>{
    for (final AnkiContextSlotFamily family in families)
      ...family.fieldBySlot.keys,
  }.toList()..sort();
  for (final int slot in slots) {
    final bool free = families.every(
      (AnkiContextSlotFamily family) =>
          isBlankAnkiFieldValue(existingFields[family.fieldBySlot[slot]]),
    );
    if (!free) continue;
    final Map<String, String> fields = <String, String>{
      for (final AnkiContextSlotFamily family in withContent)
        if (family.fieldBySlot[slot] case final String name)
          name: rendered[family.mappedField]!,
    };
    // 这个槽只有这次没内容的槽族才有字段（例：只剩 Picture3，而这次没截图）：
    // 写不进任何东西，继续找下一个。
    if (fields.isNotEmpty) {
      return AnkiAppendContextWrite(slot: slot, fields: fields);
    }
  }
  return AnkiAppendContextRejected(
    errorCode: AnkiErrorCode.appendContextSlotsFull,
    message:
        'All ${slots.length} numbered context slots on this card are '
        'already filled — nothing was changed.',
  );
}
