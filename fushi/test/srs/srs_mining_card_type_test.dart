// 卡型作为制卡选项在 Fushi 复习这条后端（SrsMiner）上的端到端行为：设置卡型
// （AnkiSettings.cardType）与制卡按钮卡型（MiningRequestOverrides.cardType）经同一个
// MiningRequestOverrides.effectiveMapping 写进开关字段——内置 Fushi 卡片 / Lapis 的出厂映射不含开关
// 也要写得进去；Senren 式的 camelCase 开关同样认；不支持的卡型 / 没有开关的类型原样不动。
// 另钉：两个复习库各自生效、覆写也套卡型、按钮点名的笔记类型不在这个库时结果带 noteTypeFallback、
// 复习浏览的批量设卡型认 Senren 式笔记。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/srs/srs_fushi_card_plan.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi_engine/srs/srs_note_batch_edit.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_srs/fushi_srs.dart';

import 'srs_test_support.dart';

const List<String> _lapisSwitchNames = <String>[
  'IsSentenceCard',
  'IsWordAndSentenceCard',
  'IsClickCard',
  'IsAudioCard',
];

String _payload(
  String expression,
  String reading, {
  MiningRequestOverrides? overrides,
}) => jsonEncode(<String, Object?>{
  'expression': expression,
  'reading': reading,
  'glossary': '<ol><li>gloss</li></ol>',
  'glossaryFirst': '<ol><li>gloss</li></ol>',
  'audio': '',
  if (overrides != null)
    MiningRequestOverrides.wireKey: jsonEncode(overrides.toJson()),
});

/// 一张制好的卡：笔记、字段名 → 值、笔记类型名。
typedef _Mined = ({SrsNoteView note, Map<String, String> fields, String type});

Future<_Mined> _noteOf(SrsDbStore store, String noteId) async {
  final SrsNoteView note = (await store.note(noteId))!;
  final SrsNoteTypeView type = (await store.noteType(note.noteTypeId))!;
  return (
    note: note,
    fields: <String, String>{
      for (final SrsFieldDef f in type.fields) f.name: note.field(f.id),
    },
    type: type.name,
  );
}

Future<_Mined> _mined(SrsDbStore store, MineOutcome out) async {
  expect(out.result, MineResult.success, reason: out.errorDetail);
  final String? id = await store.noteIdForAnkiNumericId(out.note!.noteId);
  return _noteOf(store, id!);
}

/// Senren 式的自建笔记类型（基础类型改字段名 + 两个 camelCase 卡型开关），映射只写单词与例句。
Future<({String typeId, SrsMiningDestination destination})> _senrenLike(
  SrsDbStore store,
) async {
  final String typeId = await store.createStockNoteType(
    SrsStockNoteType.basic,
    'Senren',
  );
  final SrsNoteTypeView basic = (await store.noteType(typeId))!;
  await store.renameField(typeId, basic.fields[0].id, 'word');
  await store.renameField(typeId, basic.fields[1].id, 'sentence');
  await store.addField(typeId, 'sentenceCard');
  await store.addField(typeId, 'audioCard');
  return (
    typeId: typeId,
    destination: SrsMiningDestination(
      noteTypeId: typeId,
      fieldMappingsByType: <String, Map<String, String>>{
        typeId: <String, String>{
          basic.fields[0].id: '{expression}',
          basic.fields[1].id: '{sentence}',
        },
      },
    ),
  );
}

void main() {
  late Directory tmp;
  late SrsStorage storage;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('srs_mining_card_type_');
    storage = await openSrsTestStorage();
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  Future<(SrsDbStore, SrsMiner Function(SrsMiningDestination))> library(
    String uid,
  ) async {
    final (_, SrsDbStore store) = await openSrsTestStore(
      profileUid: uid,
      storage: storage,
    );
    return (
      store,
      (SrsMiningDestination d) => SrsMiner(
        store: store,
        media: SrsMediaStore(Directory('${tmp.path}/srs_media/$uid')),
        destination: d,
      ),
    );
  }

  const AnkiMiningContext ctx = AnkiMiningContext(sentence: '雪が降る。');

  test('built-in Fushi card + settings audio → audio card', () async {
    final (SrsDbStore store, SrsMiner Function(SrsMiningDestination) miner) =
        await library('lib-a');
    final _Mined m = await _mined(
      store,
      await miner(const SrsMiningDestination()).mine(
        settings: const AnkiSettings(cardType: CardType.audio),
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: ctx,
      ),
    );
    expect(m.note.noteTypeId, store.fushiCardNoteTypeId);
    expect(m.fields['IsAudioCard'], 'x');
    for (final String s in _lapisSwitchNames.where(
      (String n) => n != 'IsAudioCard',
    )) {
      expect(m.fields[s] ?? '', isEmpty, reason: s);
    }
    expect(m.fields['Term'], '雪');
    expect(m.fields['Sentence'], isNotEmpty);
    expect(srsFushiFrontKind(m.fields), CardType.audio);
  });

  test('built-in Fushi card + button card type beats settings', () async {
    final (SrsDbStore store, SrsMiner Function(SrsMiningDestination) miner) =
        await library('lib-a');
    final _Mined m = await _mined(
      store,
      await miner(const SrsMiningDestination()).mine(
        settings: const AnkiSettings(cardType: CardType.click),
        rawPayloadJson: _payload(
          '雨',
          'あめ',
          overrides: const MiningRequestOverrides(cardType: CardType.audio),
        ),
        context: ctx,
      ),
    );
    expect(m.fields['IsAudioCard'], 'x');
    expect(m.fields['IsClickCard'] ?? '', isEmpty);
    expect(srsFushiFrontKind(m.fields), CardType.audio);
  });

  test('no card type anywhere → factory word+sentence (unchanged)', () async {
    final (SrsDbStore store, SrsMiner Function(SrsMiningDestination) miner) =
        await library('lib-a');
    final _Mined m = await _mined(
      store,
      await miner(const SrsMiningDestination()).mine(
        settings: const AnkiSettings(),
        rawPayloadJson: _payload('風', 'かぜ'),
        context: ctx,
      ),
    );
    expect(srsFushiFrontKind(m.fields), CardType.wordAndSentence);
  });

  test('built-in Lapis + settings sentence → sentence card', () async {
    final (SrsDbStore store, SrsMiner Function(SrsMiningDestination) miner) =
        await library('lib-a');
    final _Mined m = await _mined(
      store,
      await miner(SrsMiningDestination(noteTypeId: store.lapisNoteTypeId)).mine(
        settings: const AnkiSettings(cardType: CardType.sentence),
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: ctx,
      ),
    );
    expect(m.note.noteTypeId, store.lapisNoteTypeId);
    expect(m.fields['IsSentenceCard'], 'x');
    expect(m.fields['IsWordAndSentenceCard'] ?? '', isEmpty);
    expect(
      CardTypeSwitches.of(m.fields.keys).typeOf(m.fields),
      CardType.sentence,
    );
  });

  test(
    'Senren-like note type: audio sets audioCard; click is ignored',
    () async {
      final (SrsDbStore store, SrsMiner Function(SrsMiningDestination) miner) =
          await library('lib-a');
      final (:String typeId, :SrsMiningDestination destination) =
          await _senrenLike(store);
      final _Mined audio = await _mined(
        store,
        await miner(destination).mine(
          settings: const AnkiSettings(cardType: CardType.audio),
          rawPayloadJson: _payload('雪', 'ゆき'),
          context: ctx,
        ),
      );
      expect(audio.note.noteTypeId, typeId);
      expect(audio.fields['word'], '雪');
      expect(audio.fields['audioCard'], 'x');
      expect(audio.fields['sentenceCard'] ?? '', isEmpty);

      final _Mined click = await _mined(
        store,
        await miner(destination).mine(
          settings: const AnkiSettings(
            cardType: CardType.click,
            allowDupes: true,
          ),
          rawPayloadJson: _payload('雪', 'ゆき'),
          context: ctx,
        ),
      );
      expect(click.fields['audioCard'] ?? '', isEmpty);
      expect(click.fields['sentenceCard'] ?? '', isEmpty);
    },
  );

  test('note type without switches is unchanged by a card type', () async {
    final (SrsDbStore store, SrsMiner Function(SrsMiningDestination) miner) =
        await library('lib-a');
    final String typeId = await store.createStockNoteType(
      SrsStockNoteType.basic,
      'Basic',
    );
    final SrsNoteTypeView basic = (await store.noteType(typeId))!;
    final _Mined m = await _mined(
      store,
      await miner(
        SrsMiningDestination(
          noteTypeId: typeId,
          fieldMappingsByType: <String, Map<String, String>>{
            typeId: <String, String>{
              basic.fields[0].id: '{expression}',
              basic.fields[1].id: '{glossary}',
            },
          },
        ),
      ).mine(
        settings: const AnkiSettings(cardType: CardType.audio),
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: ctx,
      ),
    );
    expect(m.fields.keys.toSet(), <String>{'Front', 'Back'});
    expect(m.fields['Front'], '雪');
  });

  test('overwrite applies the card type', () async {
    final (SrsDbStore store, SrsMiner Function(SrsMiningDestination) miner) =
        await library('lib-a');
    final SrsMiner m = miner(const SrsMiningDestination());
    final _Mined first = await _mined(
      store,
      await m.mine(
        settings: const AnkiSettings(),
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: ctx,
      ),
    );
    expect(srsFushiFrontKind(first.fields), CardType.wordAndSentence);
    final MineOutcome out = await m.overwrite(
      noteId: first.note.id,
      settings: const AnkiSettings(cardType: CardType.audio),
      rawPayloadJson: _payload('雪', 'ゆき'),
      context: ctx,
    );
    expect(out.result, MineResult.success, reason: out.errorDetail);
    final _Mined after = await _noteOf(store, first.note.id);
    expect(after.fields['IsAudioCard'], 'x');
    expect(after.fields['IsWordAndSentenceCard'] ?? '', isEmpty);
    expect(srsFushiFrontKind(after.fields), CardType.audio);
  });

  test('overwrite keeps the switches when they are not checked', () async {
    final (SrsDbStore store, SrsMiner Function(SrsMiningDestination) miner) =
        await library('lib-a');
    final SrsMiner m = miner(const SrsMiningDestination());
    final _Mined first = await _mined(
      store,
      await m.mine(
        settings: const AnkiSettings(),
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: ctx,
      ),
    );
    // 拍板 pr5153b：卡型只在开关字段被勾选覆写时才套；用户手动改过的卡型，
    // 在没勾开关字段的覆写里不被设置的卡型改掉。
    final MineOutcome out = await m.overwrite(
      noteId: first.note.id,
      settings: const AnkiSettings(
        cardType: CardType.audio,
      ).withOverwriteFields(first.type, <String>['Term']),
      rawPayloadJson: _payload('雪', 'ゆき'),
      context: ctx,
    );
    expect(out.result, MineResult.success, reason: out.errorDetail);
    final _Mined after = await _noteOf(store, first.note.id);
    for (final String s in _lapisSwitchNames) {
      expect(after.fields[s] ?? '', first.fields[s] ?? '', reason: s);
    }
    expect(srsFushiFrontKind(after.fields), CardType.wordAndSentence);
  });

  test('overwrite with no card type leaves the switches as mined', () async {
    final (SrsDbStore store, SrsMiner Function(SrsMiningDestination) miner) =
        await library('lib-a');
    final SrsMiner m = miner(const SrsMiningDestination());
    final _Mined first = await _mined(
      store,
      await m.mine(
        settings: const AnkiSettings(),
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: ctx,
      ),
    );
    final MineOutcome out = await m.overwrite(
      noteId: first.note.id,
      settings: const AnkiSettings(),
      rawPayloadJson: _payload('雪', 'ゆき'),
      context: ctx,
    );
    expect(out.result, MineResult.success, reason: out.errorDetail);
    final _Mined after = await _noteOf(store, first.note.id);
    for (final String s in _lapisSwitchNames) {
      expect(after.fields[s] ?? '', first.fields[s] ?? '', reason: s);
    }
    expect(srsFushiFrontKind(after.fields), CardType.wordAndSentence);
  });

  test('two libraries on one storage both get the button card type', () async {
    for (final (String uid, String word) in <(String, String)>[
      ('lib-ja', '雪'),
      ('lib-zh', '下雪'),
    ]) {
      final (SrsDbStore store, SrsMiner Function(SrsMiningDestination) miner) =
          await library(uid);
      final _Mined m = await _mined(
        store,
        await miner(const SrsMiningDestination()).mine(
          settings: const AnkiSettings(),
          rawPayloadJson: _payload(
            word,
            '',
            overrides: const MiningRequestOverrides(cardType: CardType.audio),
          ),
          context: ctx,
        ),
      );
      expect(m.note.noteTypeId, store.fushiCardNoteTypeId, reason: uid);
      expect(srsFushiFrontKind(m.fields), CardType.audio, reason: uid);
    }
  });

  group('button note type missing from this library', () {
    test('falls back and reports noteTypeFallback', () async {
      final (SrsDbStore store, SrsMiner Function(SrsMiningDestination) miner) =
          await library('lib-a');
      final MineOutcome out = await miner(const SrsMiningDestination()).mine(
        settings: const AnkiSettings(),
        rawPayloadJson: _payload(
          '雪',
          'ゆき',
          overrides: const MiningRequestOverrides(
            noteTypeName: 'Fushi audio',
            cardType: CardType.audio,
          ),
        ),
        context: ctx,
      );
      expect(out.noteTypeFallback, 'Fushi audio');
      final _Mined m = await _mined(store, out);
      expect(m.note.noteTypeId, store.fushiCardNoteTypeId);
      // 卡型照样生效：落在哪个类型上就设那个类型的开关。
      expect(srsFushiFrontKind(m.fields), CardType.audio);
    });

    test('present in the library → no fallback, uses it', () async {
      final (SrsDbStore store, SrsMiner Function(SrsMiningDestination) miner) =
          await library('lib-a');
      final String copy = await store.cloneNoteType(
        store.fushiCardNoteTypeId,
        'Fushi audio',
      );
      final MineOutcome out = await miner(const SrsMiningDestination()).mine(
        settings: const AnkiSettings(),
        rawPayloadJson: _payload(
          '雪',
          'ゆき',
          overrides: const MiningRequestOverrides(noteTypeName: 'Fushi audio'),
        ),
        context: ctx,
      );
      expect(out.noteTypeFallback, isNull);
      expect((await _mined(store, out)).note.noteTypeId, copy);
    });

    test('no note type named → no fallback', () async {
      final (_, SrsMiner Function(SrsMiningDestination) miner) = await library(
        'lib-a',
      );
      final MineOutcome out = await miner(const SrsMiningDestination()).mine(
        settings: const AnkiSettings(),
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: ctx,
      );
      expect(out.result, MineResult.success);
      expect(out.noteTypeFallback, isNull);
    });
  });

  test('Browse set-card-type works on a Senren-like note', () async {
    final (SrsDbStore store, SrsMiner Function(SrsMiningDestination) miner) =
        await library('lib-a');
    final (typeId: _, :SrsMiningDestination destination) = await _senrenLike(
      store,
    );
    final _Mined m = await _mined(
      store,
      await miner(destination).mine(
        settings: const AnkiSettings(),
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: ctx,
      ),
    );
    final SrsNoteFieldPlan click = await srsPlanCardType(store, <String>[
      m.note.id,
    ], CardType.click);
    expect(click.isEmpty, isTrue);
    expect(click.skipped, <String>[m.note.id]);

    final SrsNoteFieldPlan audio = await srsPlanCardType(store, <String>[
      m.note.id,
    ], CardType.audio);
    expect(audio.noteCount, 1);
    await srsApplyNoteFieldPlan(store, audio);
    final _Mined after = await _noteOf(store, m.note.id);
    expect(after.fields['audioCard'], 'x');
    expect(after.fields['sentenceCard'] ?? '', isEmpty);
    expect(
      CardTypeSwitches.of(after.fields.keys).typeOf(after.fields),
      CardType.audio,
    );
  });

  // BUG-6273：制卡方案编辑器（制卡按钮）与设置「卡型」行按 srsMiningSchemeFieldsFor 的字段名认卡型
  // 开关。内置类型以前只列出厂映射的键，映射故意不含 IsAudioCard / IsSentenceCard / IsClickCard，
  // 于是按钮只能选「单词卡 / 单词 + 例句」。字段清单必须是模板的全部字段。
  group('scheme fields of built-in note types (BUG-6273)', () {
    Future<void> expectAllFields(
      SrsDbStore store,
      SrsNoteTypeView? type,
      AnkiNoteTypeTemplate template,
      List<CardType> expected,
    ) async {
      final List<String> names = <String>[
        for (final ({String name, String template}) f
            in srsMiningSchemeFieldsFor(
              store,
              type,
              const SrsMiningDestination(),
            ))
          f.name,
      ];
      expect(names, template.fields);
      expect(CardTypeSwitches.of(names).supported, expected);
    }

    test(
      'built-in Lapis lists every field, so every card type is offered',
      () async {
        final (SrsDbStore store, _) = await library('lib-a');
        await expectAllFields(store, null, LapisNoteType.template, <CardType>[
          CardType.word,
          CardType.sentence,
          CardType.wordAndSentence,
          CardType.click,
          CardType.audio,
        ]);
      },
    );

    test(
      'built-in Fushi card lists every field, so audio and cloze are offered',
      () async {
        final (SrsDbStore store, _) = await library('lib-a');
        final SrsNoteTypeView fushiCard = (await store.noteType(
          store.fushiCardNoteTypeId,
        ))!;
        await expectAllFields(
          store,
          fushiCard,
          FushiCardNoteType.template,
          CardType.values,
        );
      },
    );
  });
}
