// BUG-6041：笔记类型编辑器里不改任何缓存行的编辑（加字段、字段改名、删一个没被正面引用的字段、只改模板背面、
// 改浏览副字段、改名笔记类型）不让内核把这一类的笔记全部重算：缓存代号不动（没有笔记记进变更记录）、笔记 / 卡片
// 缓存行逐行不变。改排序字段这种真改了笔记行的编辑只重算笔记行里由类型派生的列，卡片缓存行不变。以前每一步都
// 把整类笔记重算一遍，两万多条笔记的类型每步十几秒（内核测试见 native/fushi_fsrs
// `note_type_edits_that_leave_every_row_alone_do_not_recompute_its_notes`、
// `note_type_edits_that_change_only_note_columns_skip_cards_replay_and_stats`）。
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart' show FakeFsrsEngine;
import 'support/srs_test_storage.dart';

const String kProfile = '01928c3e-0000-7000-8000-0000000060e1';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('不改缓存行的笔记类型编辑不重算这一类的笔记；改排序字段照样重算', () async {
    final SrsStorage storage = await openTestSrsStorage();
    final SrsDbStore s = await SrsDbStore.open(
      core: storage.core,
      profileUid: kProfile,
      deviceId: 'a',
      engine: const FakeFsrsEngine(),
      fallbackRolloverHour: () => 4,
    );
    final String typeId = await s.createStockNoteType(
      SrsStockNoteType.basicReversed,
      'Scope',
    );
    final SrsNoteTypeView t0 = (await s.noteType(typeId))!;
    final String front = t0.fields[0].id;
    final String back = t0.fields[1].id;
    for (int i = 0; i < 3; i++) {
      await s.createNote(
        noteTypeId: typeId,
        fieldsById: <String, String>{front: '表$i', back: '裏$i'},
      );
    }

    int gen() =>
        (storage.core.debugSelectRaw('SELECT gen FROM cache_gen').single['gen']
            as int?) ??
        0;
    final List<String> notes = derivedTableRows(storage.core, 'notes');
    final List<String> cards = derivedTableRows(storage.core, 'cards');
    expect(cards, hasLength(6), reason: '3 notes × 2 card types');
    final int g0 = gen();

    Future<void> untouched(String label, Future<void> Function() op) async {
      await op();
      expect(gen(), g0, reason: '$label: no note recomputed');
      expect(derivedTableRows(storage.core, 'notes'), notes, reason: label);
      expect(derivedTableRows(storage.core, 'cards'), cards, reason: label);
    }

    late String extra;
    await untouched('addField', () async {
      extra = await s.addField(typeId, 'Extra');
    });
    await untouched(
      'renameField(new)',
      () => s.renameField(typeId, extra, 'Extra2'),
    );
    await untouched(
      'renameField(referenced by id)',
      () => s.renameField(typeId, front, 'Question'),
    );
    final SrsTemplateDef tpl = t0.templates.first;
    await untouched(
      'updateTemplate(back only)',
      () => s.updateTemplate(typeId, tpl.id, back: '${tpl.back}<hr>{{Extra2}}'),
    );
    await untouched(
      'setBrowseFields',
      () => s.setBrowseFields(typeId, <String>[extra]),
    );
    await untouched('deleteField(new)', () => s.deleteField(typeId, extra));
    await untouched(
      'renameNoteType',
      () => s.renameNoteType(typeId, 'Scope 2'),
    );

    await s.setSortField(typeId, back);
    expect(gen(), greaterThan(g0), reason: 'sort field feeds the note rows');
    expect(derivedTableRows(storage.core, 'notes'), isNot(notes));
    // 只重算笔记行里由类型派生的列，卡片缓存行不动（BUG-6041）。
    expect(
      derivedTableRows(storage.core, 'cards'),
      cards,
      reason: 'sort field does not feed the card rows',
    );
  });
}
