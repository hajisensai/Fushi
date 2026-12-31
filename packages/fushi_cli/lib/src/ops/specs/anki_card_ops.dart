/// 已有 Anki 卡片的操作声明（拍板台 W_Qgzh5FzV）：按词查到是哪几张、改字段、删，以及制卡
/// （含「已有就更新」）。实现在 app `fushi/lib/src/ops/ctl_anki_card_routes.dart`，CLI 命令在
/// `commands/dictionary_commands.dart` 的 `anki` 组，都引用这里的同一个对象。
///
/// 改字段与制卡都能撤销（撤销前先核对卡没有被别处再改过）；删卡会丢掉复习进度、撤不回来，
/// 所以是 [OpRisk.irreversible]，每次都要用户确认。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class AnkiCardOps {
  static const String _root = '/api/admin/anki';

  /// 笔记句柄的两半，线上键名与 `AnkiNoteHandle.toJson` 相同。
  static const OpParam noteId = OpParam.string(
    'noteId',
    description: 'Note id from anki.note.find or anki.mine.',
    required: true,
    inPath: true,
  );
  static const OpParam noteCollection = OpParam.string(
    'noteCollection',
    description:
        'noteCollection returned together with the note id (which Anki '
        'collection it is in). The operation is refused if Anki has switched '
        'to another collection since.',
    required: true,
  );

  static const OpParam expression = OpParam.string(
    'expression',
    description: 'Word (expression) on the card.',
    required: true,
  );
  static const OpParam reading = OpParam.string(
    'reading',
    description: 'Reading, to tell homographs apart.',
  );
  static const OpParam limit = OpParam.integer(
    'limit',
    min: 1,
    description: 'Maximum number of notes; default 10, newest first.',
  );
  static const OpParam maxFieldChars = OpParam.integer(
    'maxFieldChars',
    min: 0,
    description:
        'Cut each field value to this many characters; default 2000, 0 = '
        'whole values. Cut fields are named in truncatedFields: read them '
        'whole before rewriting them.',
  );

  static const OpSpec find = OpSpec(
    id: 'anki.note.find',
    method: 'GET',
    pattern: '$_root/notes',
    summary:
        'Find the existing Anki notes for a word (same matching as the '
        'duplicate check): note id, note type, decks, tags and field values '
        '(HTML).',
    params: <OpParam>[expression, reading, limit, maxFieldChars],
  );

  static const OpParam fields = OpParam.object(
    'fields',
    description:
        'Field values to write {field name: HTML}. Only these fields change; '
        'names must exist on the note (see anki.note.find).',
    required: true,
  );

  static const OpSpec update = OpSpec(
    id: 'anki.note.update',
    method: 'PUT',
    pattern: '$_root/notes/:noteId',
    summary:
        'Change some fields of one existing Anki note, leaving its other '
        'fields, tags, deck and review progress alone. Undo restores the old '
        'values.',
    risk: OpRisk.write,
    params: <OpParam>[noteId, noteCollection, fields],
  );

  static const OpSpec delete = OpSpec(
    id: 'anki.note.delete',
    method: 'DELETE',
    pattern: '$_root/notes/:noteId',
    summary:
        'Delete one Anki note with all its cards and their review progress. '
        'Cannot be undone.',
    risk: OpRisk.irreversible,
    params: <OpParam>[noteId, noteCollection],
  );

  static const OpParam word = OpParam.string(
    'word',
    description: 'Word (expression) for the card.',
    required: true,
  );
  static const OpParam mineReading = OpParam.string(
    'reading',
    description: 'Reading override.',
  );
  static const OpParam glossary = OpParam.string(
    'glossary',
    description: 'Glossary override (HTML).',
  );
  static const OpParam sentence = OpParam.string(
    'sentence',
    description: 'Example sentence.',
  );
  static const OpParam source = OpParam.string(
    'source',
    description: 'Source title (document name).',
  );
  static const OpParam extraFields = OpParam.object(
    'fields',
    description: 'Extra card fields {name: value}.',
  );
  static const OpParam lookup = OpParam.boolean(
    'lookup',
    description: 'Fill missing fields from the dictionaries; default true.',
  );
  static const OpParam language = OpParam.string(
    'language',
    description:
        'Lookup language (BCP-47, e.g. zh-CN); Chinese also tries '
        'traditional spellings. Default: the current lookup language.',
  );
  static const OpParam allowDuplicate = OpParam.boolean(
    'allowDuplicate',
    description: 'Add even if Anki already has this word.',
  );
  static const OpParam updateExisting = OpParam.boolean(
    'updateExisting',
    description:
        'If Anki already has exactly one note for this word, overwrite that '
        'note instead of adding one (creates a card when there is none; '
        'refused when several match: pick one and use anki.note.update).',
  );

  static const OpSpec mine = OpSpec(
    id: 'anki.mine',
    method: 'POST',
    pattern: '$_root/mine',
    summary:
        'Create an Anki card for a word, or update the existing one with '
        'updateExisting; missing reading / glossary is filled from the '
        'dictionaries. Undo removes the new card (or restores the old one) '
        'unless it has been edited since.',
    risk: OpRisk.write,
    confirm: true,
    params: <OpParam>[
      word,
      mineReading,
      glossary,
      sentence,
      source,
      extraFields,
      lookup,
      language,
      allowDuplicate,
      updateExisting,
    ],
  );
}
