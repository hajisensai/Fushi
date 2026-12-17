import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_builtin_migration.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart';

const String kProfile = '01928c3e-0000-7000-8000-000000000001';

/// 内置「Fushi 卡片」：确定性播种、与 Lapis 互不相同的 ID、读音键、内置字段不可删，
/// 以及 Lapis → Fushi 卡片 一键迁移（按字段键直映、复习历史随迁、改过名的字段照样对上）。
void main() {
  test('renamed fields keep the field ids derived from their legacy names', () {
    final String nt = srsFushiCardNoteTypeId(kProfile);
    final SrsBuiltinNoteType fushi = srsBuiltinFushiCard(kProfile);
    for (final MapEntry<String, String> e
        in FushiCardFields.legacyNames.entries) {
      // 旧实现：fieldId = field(noteTypeId, builtinFieldAnkiNum('fushi_card', 旧名))。
      final String legacyId = SrsIds.field(
        nt,
        SrsIds.builtinFieldAnkiNum(kSrsBuiltinFushiCardKey, e.value),
      );
      final SrsFieldDef def = fushi.fields.firstWhere(
        (SrsFieldDef f) => f.name == e.key,
      );
      expect(def.id, legacyId, reason: '${e.value} -> ${e.key}');
      expect(
        def.ankiNum,
        SrsIds.builtinFieldAnkiNum(kSrsBuiltinFushiCardKey, e.value),
      );
      // 新旧名都能算出同一个 fieldId。
      expect(srsFushiCardFieldId(kProfile, e.key), legacyId);
      expect(srsFushiCardFieldId(kProfile, e.value), legacyId);
    }
    expect(
      fushi.fields.map((SrsFieldDef f) => f.name),
      FushiCardNoteType.fields,
    );
    // 词条 / 词频序字段仍是原来那两个 ID。
    expect(fushi.termFieldId, srsFushiCardFieldId(kProfile, 'Expression'));
    expect(fushi.freqFieldId, srsFushiCardFieldId(kProfile, 'FreqSort'));
  });

  test('Lapis built-in field ids are untouched by the Fushi renames', () {
    final SrsBuiltinNoteType lapis = srsBuiltinLapis(kProfile);
    expect(lapis.fields.map((SrsFieldDef f) => f.name), LapisNoteType.fields);
    expect(
      lapis.fields.first.id,
      SrsIds.field(
        srsLapisNoteTypeId(kProfile),
        SrsIds.builtinFieldAnkiNum(kSrsBuiltinLapisKey, 'Expression'),
      ),
    );
  });

  int t = DateTime.utc(2026, 10, 16, 12).millisecondsSinceEpoch;
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<SrsDbStore> device(String id) =>
      openTestStore(profileUid: kProfile, deviceId: id, now: () => t);

  setUp(() => t = DateTime.utc(2026, 10, 16, 12).millisecondsSinceEpoch);

  test(
    'two built-in note types are seeded with distinct deterministic ids',
    () async {
      final SrsDbStore a = await device('a');
      final SrsDbStore b = await device('b');
      expect(a.fushiCardNoteTypeId, b.fushiCardNoteTypeId);
      expect(a.fushiCardNoteTypeId, isNot(a.lapisNoteTypeId));
      final SrsNoteTypeView fushi = (await a.noteType(a.fushiCardNoteTypeId))!;
      expect(fushi.builtinKey, kSrsBuiltinFushiCardKey);
      expect(fushi.name, FushiCardNoteType.modelName);
      expect(
        fushi.fields.map((SrsFieldDef f) => f.name),
        FushiCardNoteType.fields,
      );
      expect(fushi.fields[22].name, 'SentenceTranslation');
      expect(fushi.fields.last.name, 'IPA');
      expect(fushi.fields.last.id, srsFushiCardFieldId(kProfile, 'IPA'));
      expect(fushi.fields[23].name, 'IsClozeCard');
      expect(fushi.fields.map((SrsFieldDef f) => f.ord), <int>[
        for (int i = 0; i < FushiCardNoteType.fields.length; i++) i,
      ], reason: '新字段追加在末尾，存量字段的 ord 不变');
      expect(fushi.css, FushiCardNoteType.template.css);
      expect(fushi.templates.single.name, FushiCardNoteType.cardName);
      // Lapis 的 ID 与改造前完全一致（存量数据不动）。
      expect(
        a.lapisNoteTypeId,
        SrsKernelIds(kProfile).noteType(SrsIds.builtinNoteTypeAnkiNum('lapis')),
      );
      final Set<String> fushiFields = fushi.fields
          .map((SrsFieldDef f) => f.id)
          .toSet();
      final SrsNoteTypeView lapis = (await a.noteType(a.lapisNoteTypeId))!;
      expect(
        lapis.fields
            .map((SrsFieldDef f) => f.id)
            .toSet()
            .intersection(fushiFields),
        isEmpty,
      );
      expect(
        (await a.noteTypes()).map((SrsNoteTypeView v) => v.builtinKey),
        containsAll(<String>[kSrsBuiltinLapisKey, kSrsBuiltinFushiCardKey]),
      );
      expect(a.isBuiltinField(fushi, fushi.fields.first.id), isTrue);
      expect(a.canDeleteNoteType(fushi), isFalse);
    },
  );

  test(
    'field-definition snapshots still carrying a legacy default name show the new name',
    () async {
      final SrsDbStore a = await device('a');
      final String nt = a.fushiCardNoteTypeId;
      final String term = srsFushiCardFieldId(
        kProfile,
        FushiFieldRole.term.fushiCardName,
      );
      final String media = srsFushiCardFieldId(
        kProfile,
        FushiFieldRole.media.fushiCardName,
      );
      final String source = srsFushiCardFieldId(
        kProfile,
        FushiFieldRole.source.fushiCardName,
      );
      // 旧版本写下的整份快照：名字是旧默认名（调序 / 改说明前的写法）。
      await a.renameField(nt, term, 'Expression');
      await a.renameField(nt, media, 'Picture');
      // 用户真改过的名字。
      await a.renameField(nt, source, '出典');
      final SrsNoteTypeView before = (await a.noteType(nt))!;
      await a.reorderFields(nt, <String>[
        media,
        for (final SrsFieldDef f in before.fields)
          if (f.id != media) f.id,
      ]);
      final SrsNoteTypeView v = (await a.noteType(nt))!;
      expect(v.fields.first.id, media, reason: '调过的顺序保留');
      expect(v.fields.first.name, FushiFieldRole.media.fushiCardName);
      expect(v.fieldById(term)!.name, FushiFieldRole.term.fushiCardName);
      expect(v.fieldById(source)!.name, '出典');
      // 只在读时认：再物化一次结果不变。
      final SrsNoteTypeView again = (await a.noteType(nt))!;
      expect(
        again.fields.map((SrsFieldDef f) => f.name),
        v.fields.map((SrsFieldDef f) => f.name),
      );
    },
  );

  test('IsClozeCard (appended later) reaches libraries whose Fushi card fields '
      'were edited, and old notes read it as off', () async {
    final SrsDbStore a = await device('a');
    final String nt = a.fushiCardNoteTypeId;
    // 存量笔记（加字段之前就有的那种：没写过 IsClozeCard）。
    final String note = await a.createNote(
      noteTypeId: nt,
      fieldsById: <String, String>{
        srsFushiCardFieldId(kProfile, 'Expression'): '捕る',
        srsFushiCardFieldId(kProfile, 'Sentence'): 'ボールを<b>捕る</b>',
      },
    );
    // 用户改过内置类型的字段（写下字段定义修改记录 = 整份快照）：代码里追加的字段照样物化出来。
    await a.renameField(nt, srsFushiCardFieldId(kProfile, 'Hint'), 'Clue');
    final SrsNoteTypeView view = (await a.noteType(nt))!;
    final String cloze = srsFushiCardFieldId(kProfile, 'IsClozeCard');
    final SrsFieldDef def = view.fields.singleWhere(
      (SrsFieldDef f) => f.id == cloze,
    );
    expect(def.name, 'IsClozeCard');
    expect(view.fields[23].id, cloze);
    final String ipa = srsFushiCardFieldId(kProfile, 'IPA');
    expect(view.fields.last.id, ipa);
    expect((await a.note(note))!.field(ipa), '');
    expect(
      view.fields.map((SrsFieldDef f) => f.name),
      contains('Clue'),
      reason: '用户的改名照旧',
    );
    expect((await a.note(note))!.field(cloze), '', reason: '旧卡零迁移：开关为空');
    await a.editField(
      SrsEntityKind.note,
      note,
      SrsFieldKeys.noteField(cloze),
      'x',
    );
    expect((await a.note(note))!.field(cloze), 'x');
  });

  test('Fushi card notes get a reading key like Lapis', () async {
    final SrsDbStore a = await device('a');
    final String note = await a.createNote(
      noteTypeId: a.fushiCardNoteTypeId,
      fieldsById: <String, String>{
        srsFushiCardFieldId(kProfile, 'Expression'): '通う',
        srsFushiCardFieldId(kProfile, 'ExpressionReading'): 'かよう',
      },
    );
    final SrsNoteCacheRow row = (await a.noteRows(<String, Object?>{
      'ids': <String>[note],
    })).single;
    expect(row.termKey, isNotEmpty);
    expect(row.readingKey, isNotEmpty);
    expect(await a.cardsOfNote(note), hasLength(1));
  });

  test(
    'Lapis → Fushi card: fields map by key (even renamed), history moves',
    () async {
      final SrsDbStore a = await device('a');
      final String lapisId = a.lapisNoteTypeId;
      final SrsNoteTypeView lapis = (await a.noteType(lapisId))!;
      // 用户把 Lapis 的 Sentence 字段改过名：按字段键仍对得上。
      final String sentenceId = srsLapisFieldId(kProfile, 'Sentence');
      await a.renameField(lapisId, sentenceId, 'Context');
      final String note = await a.createNote(
        noteTypeId: lapisId,
        fieldsById: <String, String>{
          srsLapisFieldId(kProfile, 'Expression'): '切磋琢磨',
          srsLapisFieldId(kProfile, 'ExpressionReading'): 'せっさたくま',
          sentenceId: '互いに<b>切磋琢磨</b>する',
          srsLapisFieldId(kProfile, 'Glossary'): '<ol><li>gloss</li></ol>',
        },
      );
      final String oldCard = SrsIds.card(note, lapis.templates.single.id, 0);
      final SrsReviewLog l1 = await a.answer(oldCard, 3);
      t += 86400000;
      final SrsReviewLog l2 = await a.answer(oldCard, 3);

      expect(await a.lapisNoteIds(), <String>[note]);
      final SrsNoteTypeChangePreview p = await a.previewMigrateToFushiCard(
        <String>[note],
      );
      expect(p.droppedCards, 0);
      expect(p.linkedCards, 1);
      expect(await a.migrateToFushiCard(<String>[note]), 1);

      final SrsNoteView n = (await a.note(note))!;
      expect(n.noteTypeId, a.fushiCardNoteTypeId);
      expect(n.field(srsFushiCardFieldId(kProfile, 'Expression')), '切磋琢磨');
      expect(
        n.field(srsFushiCardFieldId(kProfile, 'Sentence')),
        '互いに<b>切磋琢磨</b>する',
      );
      expect(
        n.field(srsFushiCardFieldId(kProfile, 'Glossary')),
        '<ol><li>gloss</li></ol>',
      );
      expect(n.field(srsFushiCardFieldId(kProfile, 'SentenceTranslation')), '');
      final SrsNoteTypeView fushi = (await a.noteType(a.fushiCardNoteTypeId))!;
      final String newCard = SrsIds.card(note, fushi.templates.single.id, 0);
      expect(await a.cardRow(oldCard), isNull, reason: '旧卡不再生成，删缓存行；增量与重建同一张表');
      final SrsCardCacheRow c = (await a.cardRow(newCard))!;
      expect(c.hidden, isFalse);
      expect(c.lastLogId, l2.id);
      expect(
        (await a.history(newCard)).all.map((SrsReviewLog l) => l.id).toSet(),
        <String>{l1.id, l2.id},
      );
      expect(await a.lapisNoteIds(), isEmpty);
      expect((await a.noteCountsByType())[a.fushiCardNoteTypeId], 1);
    },
  );

  test(
    'preset maps: built-in keys first, extra Lapis fields by name',
    () async {
      final SrsDbStore a = await device('a');
      final String lapisId = a.lapisNoteTypeId;
      await a.addField(lapisId, 'SentenceTranslation');
      await a.addField(lapisId, 'MyNotes');
      final SrsNoteTypeView from = (await a.noteType(lapisId))!;
      final SrsNoteTypeView to = (await a.noteType(a.fushiCardNoteTypeId))!;
      final SrsBuiltinMigrationMaps maps = srsBuiltinMigrationMaps(
        kProfile,
        from,
        to,
      );
      for (final String key in LapisNoteType.fields) {
        expect(
          maps.fieldMap[srsFushiCardFieldId(kProfile, key)],
          srsLapisFieldId(kProfile, key),
          reason: key,
        );
      }
      final String userTranslation = from.fields
          .firstWhere((SrsFieldDef f) => f.name == 'SentenceTranslation')
          .id;
      expect(
        maps.fieldMap[srsFushiCardFieldId(kProfile, 'SentenceTranslation')],
        userTranslation,
      );
      expect(
        maps.templateMap[to.templates.single.id],
        from.templates.single.id,
      );
    },
  );

  test(
    'renderCard gives the definitions-only back only for an unmodified Fushi card',
    () async {
      final SrsDbStore a = await device('a');
      Future<SrsRenderedCard> render(
        String typeId,
        String Function(String) field,
      ) async {
        final String note = await a.createNote(
          noteTypeId: typeId,
          fieldsById: <String, String>{
            field('Expression'): '通う',
            field('MainDefinition'): '<ol><li>to commute</li></ol>',
          },
        );
        final SrsCardCacheRow card = (await a.cardsOfNote(note)).first;
        return (await a.renderCard(card.id))!;
      }

      final SrsRenderedCard fushi = await render(
        a.fushiCardNoteTypeId,
        (String n) => srsFushiCardFieldId(kProfile, n),
      );
      expect(fushi.fields['Term'], '通う');
      expect(fushi.fushiCardDefinitions, contains('fc-defs-only'));
      expect(fushi.fushiCardDefinitions, contains('to commute'));
      expect(fushi.fushiCardDefinitions, isNot(contains('通う')));

      final SrsNoteTypeView lapisType = (await a.noteType(a.lapisNoteTypeId))!;
      final SrsRenderedCard lapis = await render(
        a.lapisNoteTypeId,
        (String n) =>
            lapisType.fields.firstWhere((SrsFieldDef f) => f.name == n).id,
      );
      expect(lapis.fushiCardDefinitions, isNull);

      expect(fushi.fushiCardBack, kFushiCardDefaultBackItems);
      expect(fushi.fushiCardFront, kFushiCardDefaultFrontItems);

      // 调了背面区块布局（图片挪到释义后面、删掉来源、关掉读音行的音调、释义默认展开、加字段
      // 区块与 HTML 区块）、正面加了 HTML 区块：仍走原生，按新布局画，HTML 区块已按字段展开。
      final SrsNoteTypeView fushiType = (await a.noteType(
        a.fushiCardNoteTypeId,
      ))!;
      final List<FushiCardItem> layout = <FushiCardItem>[
        FushiCardBlockItem(FushiCardBlock.term),
        FushiCardBlockItem(
          FushiCardBlock.reading,
          options: <String, String>{kFushiOptPitch: '0'},
        ),
        FushiCardBlockItem(FushiCardBlock.sentence),
        FushiCardFieldItem(field: 'MainDefinition', title: '主释义'),
        FushiCardBlockItem(
          FushiCardBlock.definitions,
          options: <String, String>{kFushiOptExpand: '1'},
        ),
        FushiCardBlockItem(FushiCardBlock.picture),
        const FushiCardHtmlItem('<p>词：{{Term}}</p>'),
        FushiCardBlockItem(FushiCardBlock.frequency),
      ];
      final List<FushiCardItem> front = <FushiCardItem>[
        const FushiCardHtmlItem('<b>{{Term}}</b>'),
        ...kFushiCardDefaultFrontItems,
      ];
      final Map<String, String> ids = <String, String>{
        for (final SrsFieldDef f in fushiType.fields) f.name: f.id,
      };
      await a.updateTemplate(
        a.fushiCardNoteTypeId,
        fushiType.templates.single.id,
        front: templateNamesToIds(
          fushiCardTemplateFor(FushiCardSide.front, front),
          ids,
        ),
        back: templateNamesToIds(fushiCardBackTemplateFor(layout), ids),
      );
      final SrsRenderedCard moved = await render(
        a.fushiCardNoteTypeId,
        (String n) => srsFushiCardFieldId(kProfile, n),
      );
      expect(moved.fushiCardDefinitions, contains('to commute'));
      expect(moved.fushiCardDefinitions, contains('data-fc-opt-expand="1"'));
      expect(moved.fushiCardBack, <FushiCardItem>[
        ...layout.take(6),
        const FushiCardHtmlItem('<p>词：通う</p>'),
        layout.last,
      ]);
      expect(moved.fushiCardFront.first, const FushiCardHtmlItem('<b>通う</b>'));

      // 正面骨架改了（不在任何区块里）：整面 WebView。
      await a.updateTemplate(
        a.fushiCardNoteTypeId,
        fushiType.templates.single.id,
        front: templateNamesToIds('<p>x</p>$kFushiCardFrontTemplate', ids),
      );
      final SrsRenderedCard skeleton = await render(
        a.fushiCardNoteTypeId,
        (String n) => srsFushiCardFieldId(kProfile, n),
      );
      expect(skeleton.fushiCardDefinitions, isNull);

      // 用户改过 Fushi 卡片的样式：回到整面 WebView（不再原生渲染）。
      await a.setCss(
        a.fushiCardNoteTypeId,
        '${FushiCardNoteType.template.css} .x{}',
      );
      final SrsRenderedCard edited = await render(
        a.fushiCardNoteTypeId,
        (String n) => srsFushiCardFieldId(kProfile, n),
      );
      expect(edited.fushiCardDefinitions, isNull);
    },
  );
}
