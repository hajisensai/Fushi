// 挖词目标「Fushi SRS」（计划 PR3a）：SrsMiningAnkiRepository（只写复习）、落地牌组 /
// 笔记类型 / 字段映射与被删回落、
// 媒体落盘与引用改写、出处、判重（同形异读不算重复），以及「模块关着时装饰层根本不在
// ankiRepositoryProvider 的链上」。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/anki/anki_deck_reposition.dart';
import 'package:fushi/src/anki/anki_deck_reposition_runner.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/anki/delegating_anki_repository.dart';
import 'package:fushi/src/anki/mining_loudness.dart';
import 'package:fushi/src/anki/mining_sentence_tts_repository.dart';
import 'package:fushi/src/anki/mining_sentence_field_notice.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/sync/fushi_remote_mining_client.dart';
import 'package:fushi/src/sync/sync_host_assembly.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/remote_mining_target.dart';
import 'package:drift/native.dart';
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi/src/srs/srs_auto_reposition.dart';
import 'package:fushi/src/srs/srs_mining.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_new_card_positions.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:fushi/src/anki/mining_chain.dart' show MiningChainLicense;

import '../helpers/test_platform_services.dart';
import 'srs_test_support.dart';
import '../helpers/memory_prefs.dart';

/// 数复习库被问了几次出处候选（= [SrsMiningAnkiRepository.readSourceNote] 读了几次复习）。
class _CountingMiner extends SrsMiner {
  _CountingMiner({required super.store, required super.media});

  int sourceReads = 0;

  @override
  Future<List<String>> sourceNoteCandidates(String sourceId) {
    sourceReads++;
    return super.sourceNoteCandidates(sourceId);
  }
}

/// 假的内层 Anki 仓库：记录 mineEntry，结果与查重可配。
class _FakeAnki extends BaseAnkiRepository {
  _FakeAnki({this.duplicate = false});

  MineOutcome outcome = const MineOutcome.success(deckName: 'Anki deck');
  bool duplicate;
  int mined = 0;

  /// 复习模式下任何「写 Anki / 依赖 Anki」的调用都不该落到这里（见各用例）。
  int ankiCalls = 0;
  AnkiSettings settings = const AnkiSettings(tags: 'mine-tag');

  @override
  Future<AnkiSettings> loadSettings() async => settings;

  @override
  Future<MineOutcome> updateMinedNote({
    required AnkiNoteHandle note,
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    ankiCalls++;
    return const MineOutcome.success();
  }

  @override
  Future<bool> openNoteInAnki(AnkiNoteHandle note) async {
    ankiCalls++;
    return true;
  }

  @override
  Future<List<MinedNoteRef>> findMatchingNotes(
    String expression,
    String reading,
  ) async {
    ankiCalls++;
    return const <MinedNoteRef>[
      MinedNoteRef(note: AnkiNoteHandle(collection: 'test', noteId: 1)),
    ];
  }

  /// 出处不在复习里时才会问到 Anki。
  int sourceLookups = 0;

  /// Anki 里的出处笔记（null = 没有）；[patchSourceNote] 落到这里时记进 [sourcePatches]。
  AnkiSourceNote? sourceNote;
  final List<Map<String, String>> sourcePatches = <Map<String, String>>[];

  @override
  Future<AnkiSourceNote?> readSourceNote(String sourceId) async {
    sourceLookups++;
    final AnkiSourceNote? note = sourceNote;
    return note == null || note.sourceId != sourceId ? null : note;
  }

  @override
  Future<void> patchSourceNote({
    required AnkiSourceNote original,
    required Map<String, String> fields,
    bool nsfwCover = false,
  }) async => sourcePatches.add(fields);

  @override
  Future<AnkiFetchResult> fetchConfiguration() async =>
      throw UnimplementedError();

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    mined++;
    return outcome;
  }

  @override
  Future<bool> isDuplicate(String expression, String reading) async =>
      duplicate;

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async => false;

  @override
  Future<bool> createDeck(String name) async => false;
}

/// 数 [listNewCards] 调用次数的透传装饰器（验证 apply 不再整组重读字段）。
class _CountingRepo extends DelegatingAnkiRepository {
  _CountingRepo(BaseAnkiRepository inner) : super(inner: inner);

  int listCalls = 0;

  @override
  Future<List<AnkiCardInfo>> listNewCards(String deckName) {
    listCalls++;
    return super.listNewCards(deckName);
  }
}

String _payload(
  String expression,
  String reading, {
  String audio = '',
  bool allowDuplicate = false,
}) => jsonEncode(<String, Object?>{
  'expression': expression,
  'reading': reading,
  'glossary': '<ol><li>snow</li></ol>',
  'glossaryFirst': '<ol><li>snow</li></ol>',
  'audio': audio,
  if (allowDuplicate) AnkiMiningPayload.allowDuplicateKey: 'true',
});

void main() {
  late Directory tmp;
  late FushiDatabase db;
  late SrsDbStore store;
  late SrsMediaStore media;
  late File cover;
  late File sentenceAudio;
  late File wordAudio;

  // 没选过笔记类型时制卡落进内置 Fushi 卡片（2026-10-16 起的默认）。
  String fid(String key) => srsFushiCardFieldId(kSrsTestProfile, key);
  String lapisFid(String key) => srsLapisFieldId(kSrsTestProfile, key);

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('fushi_srs_mining_');
    (db, store) = await openSrsTestStore();
    media = SrsMediaStore(Directory('${tmp.path}/srs_media/$kSrsTestProfile'));
    cover = File('${tmp.path}/shot.PNG')..writeAsBytesSync(<int>[1, 2, 3, 4]);
    sentenceAudio = File('${tmp.path}/line.mp3')
      ..writeAsBytesSync(<int>[9, 9, 9]);
    wordAudio = File('${tmp.path}/word.ogg')..writeAsBytesSync(<int>[7, 7]);
  });

  tearDown(() async {
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  SrsMiningAnkiRepository repoFor(_FakeAnki inner) => SrsMiningAnkiRepository(
    license: MiningChainLicense.forTesting,
    inner: inner,
    miner: () async => SrsMiner(store: store, media: media),
  );

  AnkiMiningContext bookContext() => AnkiMiningContext(
    sentence: '雪が降る。',
    documentTitle: 'Snow Country',
    coverPath: cover.path,
    sentenceAudioPath: sentenceAudio.path,
    source: AnkiMiningSource.book,
    sourceLink: CardSourceLink(
      kind: CardSourceKind.book,
      uid: 'book_1',
      sourceId: CardSourceLink.newSourceId(),
      chapterIndex: 3,
      charOffset: 120,
      charLength: 1,
      bookKey: 'Snow Country',
    ),
  );

  Future<SrsNoteView> noteOf(String expression, String reading) async {
    final Map<String, SrsTermStatus> hit = await store.lookupTermStatus(
      <SrsTermQuery>[SrsTermQuery(expression, reading)],
    );
    expect(hit, contains(expression));
    return (await store.note(hit[expression]!.noteId))!;
  }

  test('目标 = SRS：默认落进 Fushi 卡片（字段按 fieldId），媒体按内容哈希存盘并改写引用，出处为书', () async {
    final _FakeAnki inner = _FakeAnki();
    final MineOutcome out = await repoFor(inner).mineEntry(
      rawPayloadJson: _payload('雪', 'ゆき', audio: wordAudio.path),
      context: bookContext(),
    );
    expect(out.result, MineResult.success);
    expect(inner.mined, 0, reason: '仅 SRS 时不碰 Anki');

    final SrsNoteView note = await noteOf('雪', 'ゆき');
    expect(note.noteTypeId, store.fushiCardNoteTypeId);
    expect(note.field(fid('Expression')), '雪');
    expect(note.field(fid('ExpressionReading')), 'ゆき');
    expect(note.field(fid('Sentence')), contains('降る'));

    final String coverName = SrsMediaStore.contentName('x.png', <int>[
      1,
      2,
      3,
      4,
    ]);
    final String lineName = SrsMediaStore.contentName('x.mp3', <int>[9, 9, 9]);
    final String wordName = SrsMediaStore.contentName('x.ogg', <int>[7, 7]);
    expect(note.field(fid('Picture')), contains('src="$coverName"'));
    expect(note.field(fid('SentenceAudio')), contains('[sound:$lineName]'));
    expect(note.field(fid('ExpressionAudio')), contains('[sound:$wordName]'));
    // 本地临时路径绝不进字段。
    for (final String v in note.fields.values) {
      expect(v, isNot(contains(tmp.path)));
    }
    expect(await media.load(coverName), <int>[1, 2, 3, 4]);
    expect(await media.load(lineName), <int>[9, 9, 9]);
    expect(await media.load(wordName), <int>[7, 7]);

    expect(note.tags, contains('mine-tag'));
    final SrsSourceRef src = note.source!;
    expect(src.kind, SrsSourceKind.book);
    expect(src.data['bookKey'], 'Snow Country');
    expect(src.data['section'], 3);
    expect(src.data['start'], 120);
    expect(src.title, 'Snow Country');
    expect(note.deckId, store.defaultDeckId);
  });

  test('落卡前的字段预览按复习笔记类型列字段；按字段名手改的值落进复习卡（BUG-7052）', () async {
    final SrsMiningAnkiRepository repo = repoFor(_FakeAnki());
    final Map<String, Object?> raw =
        jsonDecode(_payload('雪', 'ゆき')) as Map<String, Object?>;
    final List<MinedFieldPreview> fields = (await repo.previewMinedCard(
      payload: AnkiMiningPayload.fromJson(raw),
      context: bookContext(),
    ))!;
    final Map<String, MinedFieldPreview> byName = <String, MinedFieldPreview>{
      for (final MinedFieldPreview f in fields) f.name: f,
    };
    expect(byName.keys.where((String n) => n.contains('fld')), isEmpty);
    final MinedFieldPreview word = fields.singleWhere(
      (MinedFieldPreview f) => f.value == '雪',
    );
    final MinedFieldPreview meaning = fields.firstWhere(
      (MinedFieldPreview f) => f.suggested && !f.generatedAtMining,
    );
    expect(meaning.value, contains('snow'));
    expect(fields.any((MinedFieldPreview f) => f.generatedAtMining), isTrue);
    expect(
      media.root.existsSync() ? media.root.listSync() : <Object>[],
      isEmpty,
    );

    final MineOutcome out = await repo.mineEntry(
      rawPayloadJson: jsonEncode(<String, Object?>{
        ...raw,
        MiningRequestOverrides.wireKey: jsonEncode(<String, Object?>{
          'fields': <String, String>{meaning.name: '手改的释义'},
        }),
      }),
      context: bookContext(),
    );
    expect(out.result, MineResult.success);
    final SrsNoteView note = await noteOf('雪', 'ゆき');
    expect(note.fields.values, contains('手改的释义'));
    expect(note.field(fid('Expression')), word.value);
  });

  test('附加作品的自定义标签：复习新卡也带上，覆写不带（BUG-6976）', () async {
    final Future<List<String>> Function(CardSourceLink)? previous =
        AnkiNoteComposer.workTagNames;
    addTearDown(() => AnkiNoteComposer.workTagNames = previous);
    final List<CardSourceLink> asked = <CardSourceLink>[];
    List<String> names = <String>['N1', 'Slow Life'];
    AnkiNoteComposer.workTagNames = (CardSourceLink link) async {
      asked.add(link);
      return names;
    };
    final _FakeAnki inner = _FakeAnki();
    final SrsMiningAnkiRepository repo = repoFor(inner);

    await repo.mineEntry(
      rawPayloadJson: _payload('雨', 'あめ'),
      context: bookContext(),
    );
    expect(asked, isEmpty, reason: '开关关着时不读作品标签');
    expect((await noteOf('雨', 'あめ')).tags, isNot(contains('N1')));

    inner.settings = const AnkiSettings(
      tags: 'mine-tag',
      includeWorkTags: true,
    );
    final MineOutcome mined = await repo.mineEntry(
      rawPayloadJson: _payload('雪', 'ゆき'),
      context: bookContext(),
    );
    expect(asked.single.bookKey, 'Snow Country');
    expect(
      (await noteOf('雪', 'ゆき')).tags,
      containsAll(<String>['mine-tag', 'N1', 'Slow_Life']),
    );

    names = <String>['Later'];
    await repo.updateMinedNote(
      note: mined.note!,
      rawPayloadJson: _payload('雪', 'ゆき'),
      context: bookContext(),
    );
    expect((await noteOf('雪', 'ゆき')).tags, isNot(contains('Later')));
  });

  test('换主释义（拍板 b3m0LAqu-p）：只改复习卡自己的主释义字段，手改过的其他字段不动，可撤销', () async {
    final _FakeAnki inner = _FakeAnki();
    final SrsMiningAnkiRepository repo = repoFor(inner);
    final MineOutcome mined = await repo.mineEntry(
      rawPayloadJson: _payload('雪', 'ゆき'),
      context: bookContext(),
    );
    final AnkiNoteHandle handle = mined.note!;
    final String id = (await noteOf('雪', 'ゆき')).id;
    await store.updateNote(
      id,
      fieldsById: <String, String>{
        fid('Sentence'): '手で直した文',
        fid('MainDefinition'): '手で書いた語釈',
      },
    );
    final Map<String, String> before = (await noteOf('雪', 'ゆき')).fields;
    final String payload = jsonEncode(<String, Object?>{
      'expression': '雪',
      'reading': 'ゆき',
      'glossary': '<b>甲</b><b>乙</b>',
      'glossaryFirst': '<b>甲</b>',
      'singleGlossaries': <String, String>{
        '甲辞典': '<b>甲</b>',
        '乙辞典': '<b>乙</b>',
      },
    });

    expect(repo.canSwapMainDefinition, isTrue);
    final MainDefinitionSwap swap = await repo.swapMainDefinition(
      note: handle,
      rawPayloadJson: payload,
      dictionary: '乙辞典',
      onWriting: (_) {},
    );
    final SrsNoteView after = await noteOf('雪', 'ゆき');
    expect(after.field(fid('MainDefinition')), contains('乙'));
    expect(after.field(fid('MainDefinition')), isNot(contains('甲')));
    expect(
      <String, String>{...after.fields}..remove(fid('MainDefinition')),
      <String, String>{...before}..remove(fid('MainDefinition')),
    );

    await repo.undoMainDefinitionSwap(swap);
    expect((await noteOf('雪', 'ゆき')).fields, before);
    expect(inner.ankiCalls, 0);
  });

  test('Fushi 复习：{subtitle-timings} 与 Anki 同值，原样落进字段', () async {
    const String timings = r'[{"text":"雪 \u0026 雨","start":0.2,"end":1.5}]';
    final Map<String, String> fields = MiningRequestOverrides.attach(
      const <String, String>{'expression': '雪', 'reading': 'ゆき'},
      const MiningRequestOverrides(
        // 默认落 Fushi 卡片：它的出处字段叫 Source（Lapis 才叫 MiscInfo）。
        fieldTemplates: <String, String>{'Source': '{subtitle-timings}'},
      ),
    );
    final MineOutcome out = await repoFor(_FakeAnki()).mineEntry(
      rawPayloadJson: jsonEncode(fields),
      context: const AnkiMiningContext(
        sentence: '雪が降る。',
        subtitleTimings: timings,
      ),
    );
    expect(out.result, MineResult.success);
    expect((await noteOf('雪', 'ゆき')).field(fid('Source')), timings);
  });

  test('判重：同词同读重复；同形异读不算重复；allowDuplicate 跳过判重', () async {
    final SrsMiningAnkiRepository repo = repoFor(_FakeAnki());
    const AnkiMiningContext ctx = AnkiMiningContext(sentence: '');
    expect(
      (await repo.mineEntry(
        rawPayloadJson: _payload('上手', 'じょうず'),
        context: ctx,
      )).result,
      MineResult.success,
    );
    expect(await repo.isDuplicate('上手', 'じょうず'), isTrue);
    expect(await repo.isDuplicate('上手', 'うわて'), isFalse);
    expect(
      (await repo.mineEntry(
        rawPayloadJson: _payload('上手', 'じょうず'),
        context: ctx,
      )).result,
      MineResult.duplicate,
    );
    expect(
      (await repo.mineEntry(
        rawPayloadJson: _payload('上手', 'うわて'),
        context: ctx,
      )).result,
      MineResult.success,
      reason: '同形异读是另一个词',
    );
    expect(
      (await repo.mineEntry(
        rawPayloadJson: _payload('上手', 'じょうず', allowDuplicate: true),
        context: ctx,
      )).result,
      MineResult.success,
    );
    final Map<String, SrsTermStatus> s = await store.lookupTermStatus(
      const <SrsTermQuery>[SrsTermQuery('上手', 'じょうず')],
    );
    expect(s['上手']!.cardCount, 2);
    // 没有定位的制卡：出处为 manual。
    expect((await store.note(s['上手']!.noteId))!.source!.kind, isNotNull);
  });

  test('SRS 层二选一：制卡不发往 Anki；判重只看 SRS，Anki 那边有也不算', () async {
    final _FakeAnki inner = _FakeAnki(duplicate: true);
    final SrsMiningAnkiRepository repo = repoFor(inner);
    expect(await repo.isDuplicate('雪', 'ゆき'), isFalse);
    final MineOutcome out = await repo.mineEntry(
      rawPayloadJson: _payload('雪', 'ゆき'),
      context: const AnkiMiningContext(sentence: ''),
    );
    expect(out.result, MineResult.success);
    expect(inner.mined, 0, reason: '目标是 Fushi 复习时不再同时发往 Anki');
    expect(await repo.isDuplicate('雪', 'ゆき'), isTrue);
    expect(
      await store.lookupTermStatus(const <SrsTermQuery>[SrsTermQuery('雪')]),
      isNotEmpty,
    );
  });

  test('SRS 打不开：制卡报错（不悄悄落回 Anki），判重为否', () async {
    final _FakeAnki inner = _FakeAnki(duplicate: true);
    final SrsMiningAnkiRepository repo = SrsMiningAnkiRepository(
      license: MiningChainLicense.forTesting,
      inner: inner,
      miner: () async => null,
    );
    final MineOutcome out = await repo.mineEntry(
      rawPayloadJson: _payload('雪', 'ゆき'),
      context: const AnkiMiningContext(sentence: ''),
    );
    expect(out.result, MineResult.error);
    expect(inner.mined, 0);
    expect(await repo.isDuplicate('雪', 'ゆき'), isFalse);
  });

  /// 一个非 Lapis 的笔记类型：字段 Word / Meaning / Sentence，词条字段 = Word。
  /// [termField] = false：像从 Anki 导入的笔记类型那样不设单词字段（BUG-5943）。
  Future<String> createVocabType({bool termField = true}) async {
    const String id = 'nt-vocab';
    await store.importEvents(<SrsEvent>[
      SrsEntityEvent(
        SrsEntityRecord(
          id: id,
          profileUid: kSrsTestProfile,
          kind: SrsEntityKind.noteType,
          payload: <String, Object?>{
            'ankiNum': 1,
            'ntKind': SrsNoteTypeKind.standard,
            'createdAt': 1,
          },
        ),
      ),
    ]);
    await store.editFields(SrsEntityKind.noteType, id, <String, Object?>{
      SrsFieldKeys.name: 'Vocab',
      SrsFieldKeys.fieldDef('fw'): const SrsFieldDef(
        id: 'fw',
        name: 'Word',
        ord: 0,
      ).toValue(),
      SrsFieldKeys.fieldDef('fm'): const SrsFieldDef(
        id: 'fm',
        name: 'Meaning',
        ord: 1,
      ).toValue(),
      SrsFieldKeys.fieldDef('fs'): const SrsFieldDef(
        id: 'fs',
        name: 'Sentence',
        ord: 2,
      ).toValue(),
      SrsFieldKeys.templateDef('t1'): const SrsTemplateDef(
        id: 't1',
        name: 'Card 1',
        ord: 0,
        front: '{{fld:fw}}',
        back: '{{fld:fm}}',
      ).toValue(),
      if (termField) SrsFieldKeys.termField: 'fw',
    });
    return id;
  }

  SrsMiningAnkiRepository repoWith(SrsMiningDestination destination) =>
      SrsMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        inner: _FakeAnki(),
        miner: () async =>
            SrsMiner(store: store, media: media, destination: destination),
      );

  test('落地：选定牌组 → 卡进该牌组，回执带牌组名', () async {
    final String deck = await store.createDeck('Mining');
    final MineOutcome out = await repoWith(
      SrsMiningDestination(deckId: deck),
    ).mineEntry(rawPayloadJson: _payload('雪', 'ゆき'), context: bookContext());
    expect(out.result, MineResult.success);
    expect(out.deckName, 'Mining');
    final SrsNoteView note = await noteOf('雪', 'ゆき');
    expect(note.deckId, deck);
    expect(note.noteTypeId, store.fushiCardNoteTypeId);
  });

  test('落地（反馈 0h0e_6fqhY）：高级制卡选的牌组按全名覆写本次落地，不改偏好；名字对不上回落偏好牌组', () async {
    final String preferred = await store.createDeck('Mining');
    final String parent = await store.createDeck('Books');
    final String child = await store.createDeck('Novel', parentId: parent);
    String withDeck(String expression, String deckName) {
      final Map<String, String> fields = MiningRequestOverrides.attach(
        Map<String, String>.from(
          (jsonDecode(_payload(expression, 'よみ')) as Map<String, dynamic>)
              .cast<String, String>(),
        ),
        MiningRequestOverrides(deckName: deckName),
      );
      return jsonEncode(fields);
    }

    final SrsMiningAnkiRepository repo = repoWith(
      SrsMiningDestination(deckId: preferred),
    );
    final MineOutcome out = await repo.mineEntry(
      rawPayloadJson: withDeck('雪', 'Books::Novel'),
      context: bookContext(),
    );
    expect(out.result, MineResult.success);
    expect(out.deckName, 'Books::Novel');
    expect((await noteOf('雪', 'よみ')).deckId, child);

    final MineOutcome missing = await repo.mineEntry(
      rawPayloadJson: withDeck('雨', 'Nope'),
      context: bookContext(),
    );
    expect(missing.result, MineResult.success);
    expect(missing.deckName, 'Mining');
    expect((await noteOf('雨', 'よみ')).deckId, preferred);
  });

  test('落地：明确选了 Lapis 的仍落 Lapis（只改「没选过」的默认）', () async {
    final MineOutcome out = await repoWith(
      SrsMiningDestination(noteTypeId: store.lapisNoteTypeId),
    ).mineEntry(rawPayloadJson: _payload('雪', 'ゆき'), context: bookContext());
    expect(out.result, MineResult.success);
    final SrsNoteView note = await noteOf('雪', 'ゆき');
    expect(note.noteTypeId, store.lapisNoteTypeId);
    expect(note.field(lapisFid('Expression')), '雪');
    expect(note.field(lapisFid('ExpressionReading')), 'ゆき');
  });

  test('落地：非 Lapis 笔记类型按映射落字段；没映射过的同名字段沿用 Lapis 默认', () async {
    final String type = await createVocabType();
    final MineOutcome out = await repoWith(
      SrsMiningDestination(
        noteTypeId: type,
        fieldMappingsByType: <String, Map<String, String>>{
          type: <String, String>{'fw': '{expression}', 'fm': '{glossary}'},
        },
      ),
    ).mineEntry(rawPayloadJson: _payload('雪', 'ゆき'), context: bookContext());
    expect(out.result, MineResult.success);
    final SrsNoteView note = await noteOf('雪', 'ゆき');
    expect(note.noteTypeId, type);
    expect(note.field('fw'), '雪');
    expect(note.field('fm'), contains('snow'));
    expect(note.field('fs'), contains('降る'), reason: 'Sentence 与 Lapis 同名');
    expect(note.deckId, store.defaultDeckId);
    // 查重仍按 SRS 词状态：同一个词再制一次是重复。
    expect(
      (await repoWith(SrsMiningDestination(noteTypeId: type)).mineEntry(
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: bookContext(),
      )).result,
      MineResult.duplicate,
    );
  });

  test('fvCxyVxE9l：句子音频要不要抽看复习笔记类型自己的映射，不读 Anki 设置', () async {
    final String type = await createVocabType();
    // Anki 那边映射了 {sentence-audio}，也不能让复习目标去抽（它自己的映射里没有）。
    final _FakeAnki anki = _FakeAnki()
      ..settings = const AnkiSettings(
        fieldMappings: <String, String>{'SentenceAudio': '{sentence-audio}'},
      );
    SrsMiningAnkiRepository repoOf(SrsMiningDestination d) =>
        SrsMiningAnkiRepository(
          license: MiningChainLicense.forTesting,
          inner: anki,
          miner: () async =>
              SrsMiner(store: store, media: media, destination: d),
        );

    final SrsMiningAnkiRepository vocab = repoOf(
      SrsMiningDestination(
        noteTypeId: type,
        fieldMappingsByType: <String, Map<String, String>>{
          type: <String, String>{'fw': '{expression}', 'fm': '{glossary}'},
        },
      ),
    );
    expect(await vocab.wantsSentenceAudio(), isFalse);

    // 「高级制卡」的字段模板给 Meaning 写了 {sentence-audio} → 这一张要。
    expect(
      await vocab.wantsSentenceAudio(
        overrides: const MiningRequestOverrides(
          fieldTemplates: <String, String>{'Meaning': '{sentence-audio}'},
        ),
      ),
      isTrue,
    );

    // 内置 Lapis 有句子音频字段 → 要；但用户点了「不要音频」永远不要。
    final SrsMiningAnkiRepository lapis = repoOf(
      SrsMiningDestination(noteTypeId: store.lapisNoteTypeId),
    );
    expect(await lapis.wantsSentenceAudio(), isTrue);
    expect(
      await lapis.wantsSentenceAudio(
        overrides: const MiningRequestOverrides(omitAudio: true),
      ),
      isFalse,
    );
  });

  // PR #5223 审查：覆写按被覆写笔记自己的类型渲染并写回它的全部字段（没渲染出值的写空）。
  // 判据若按当前落点的类型问，落点类型不要句子音频时原卡的句子音频就被写空。
  test('覆写：句子音频要不要抽按被覆写笔记自己的类型判；落点类型不要、原卡类型要 → 抽，原卡句子音频不被清空', () async {
    final String vocab = await createVocabType();
    final SrsMiningDestination vocabDestination = SrsMiningDestination(
      noteTypeId: vocab,
      fieldMappingsByType: <String, Map<String, String>>{
        vocab: <String, String>{'fw': '{expression}', 'fm': '{glossary}'},
      },
    );
    // 原卡落在内置 Fushi 卡片（有句子音频字段）。
    final MineOutcome mined = await repoWith(
      const SrsMiningDestination(),
    ).mineEntry(rawPayloadJson: _payload('雪', 'ゆき'), context: bookContext());
    expect(mined.result, MineResult.success);
    final AnkiNoteHandle handle = mined.note!;
    final String audioField = fid('SentenceAudio');
    expect((await noteOf('雪', 'ゆき')).field(audioField), contains('[sound:'));

    // 之后用户把落点换成不含句子音频字段的自定义类型。
    final SrsMiningAnkiRepository repo = repoWith(vocabDestination);
    final ExistingNoteTarget into = ExistingNoteTarget.note(handle);
    expect(await repo.wantsSentenceAudio(), isFalse, reason: '新建：落点类型不要');
    expect(
      await repo.wantsSentenceAudio(into: into),
      isTrue,
      reason: '覆写：被覆写的那条是 Fushi 卡片，它有句子音频字段',
    );
    expect(
      await repo.wantsSentenceAudio(
        overrides: const MiningRequestOverrides(omitAudio: true),
        into: into,
      ),
      isFalse,
    );
    final MiningFieldMappings? ofNote = await repo.effectiveFieldMappings(
      into: into,
    );
    expect(ofNote!.store, MiningCardStore.review);
    expect(ofNote.byField[audioField], contains('{sentence-audio}'));

    // 制卡入口的形状：判据说要才把句子音频交给覆写。
    final File newLine = File('${tmp.path}/line2.mp3')
      ..writeAsBytesSync(<int>[8, 8, 8, 8]);
    final bool wants = await repo.wantsSentenceAudio(into: into);
    final MineOutcome out = await repo.updateMinedNote(
      note: handle,
      rawPayloadJson: _payload('雪', 'ゆき'),
      context: AnkiMiningContext(
        sentence: '雪が止む。',
        sentenceAudioPath: wants ? newLine.path : null,
        source: AnkiMiningSource.book,
      ),
    );
    expect(out.result, MineResult.success, reason: out.errorDetail);
    final SrsNoteView after = await noteOf('雪', 'ゆき');
    expect(after.noteTypeId, store.fushiCardNoteTypeId);
    expect(after.field(fid('Sentence')), contains('止む'));
    expect(
      after.field(audioField),
      contains(
        '[sound:${SrsMediaStore.contentName('x.mp3', <int>[8, 8, 8, 8])}]',
      ),
      reason: '原卡的句子音频字段换成新句子的音频，不是被写空',
    );
  });

  test('覆写：反方向（落点类型要、被覆写笔记类型不要）不白抽；句柄读不到 = 无法判定', () async {
    final String vocab = await createVocabType();
    final MineOutcome mined = await repoWith(
      SrsMiningDestination(
        noteTypeId: vocab,
        fieldMappingsByType: <String, Map<String, String>>{
          vocab: <String, String>{'fw': '{expression}', 'fm': '{glossary}'},
        },
      ),
    ).mineEntry(rawPayloadJson: _payload('雪', 'ゆき'), context: bookContext());
    expect((await noteOf('雪', 'ゆき')).noteTypeId, vocab);
    final SrsMiningAnkiRepository repo = repoWith(const SrsMiningDestination());
    expect(await repo.wantsSentenceAudio(), isTrue);
    expect(
      await repo.wantsSentenceAudio(into: ExistingNoteTarget.note(mined.note!)),
      isFalse,
    );
    expect(
      await repo.effectiveFieldMappings(
        into: ExistingNoteTarget.note(_review(987654321)),
      ),
      isNull,
    );
    expect(
      await repo.wantsSentenceAudio(
        into: ExistingNoteTarget.note(_review(987654321)),
      ),
      isTrue,
    );
  });

  test('回到出处改卡：按出处笔记自己的类型判；出处不在复习里由 Anki 答（答案标明落在 Anki）', () async {
    final String vocab = await createVocabType();
    final _FakeAnki anki = _FakeAnki()
      ..settings = const AnkiSettings(
        fieldMappings: <String, String>{'Word': '{expression}'},
      );
    SrsMiningAnkiRepository repoOf(SrsMiningDestination d) =>
        SrsMiningAnkiRepository(
          license: MiningChainLicense.forTesting,
          inner: anki,
          miner: () async =>
              SrsMiner(store: store, media: media, destination: d),
        );
    // 出处笔记是内置 Fushi 卡片。
    final AnkiMiningContext ctx = bookContext();
    await repoOf(
      const SrsMiningDestination(),
    ).mineEntry(rawPayloadJson: _payload('雪', 'ゆき'), context: ctx);
    final SrsMiningAnkiRepository repo = repoOf(
      SrsMiningDestination(
        noteTypeId: vocab,
        fieldMappingsByType: <String, Map<String, String>>{
          vocab: <String, String>{'fw': '{expression}', 'fm': '{glossary}'},
        },
      ),
    );
    final ExistingNoteTarget inReview = ExistingNoteTarget.source(
      ctx.sourceLink!.sourceId,
    );
    expect(await repo.wantsSentenceAudio(), isFalse);
    expect(await repo.wantsSentenceAudio(into: inReview), isTrue);
    expect(
      (await repo.effectiveFieldMappings(into: inReview))!.store,
      MiningCardStore.review,
    );

    // 切换前制进 Anki 的卡：复习里没有这个出处 → Anki 的映射。
    final String ankiSource = CardSourceLink.newSourceId();
    anki.sourceNote = AnkiSourceNote(
      sourceId: ankiSource,
      note: const AnkiNoteHandle(collection: 'com.ichi2.anki', noteId: 7),
      fields: const <String, String>{},
      location: const LocalAnkiSourceNoteLocation(),
    );
    final MiningFieldMappings? inAnki = await repo.effectiveFieldMappings(
      into: ExistingNoteTarget.source(ankiSource),
    );
    expect(inAnki!.store, MiningCardStore.anki);
    expect(inAnki.byField, <String, String>{'Word': '{expression}'});

    // 哪里都找不到这个出处 → 无法判定（改卡自己会报「出处已不在」）。
    expect(
      await repo.effectiveFieldMappings(
        into: ExistingNoteTarget.source(CardSourceLink.newSourceId()),
      ),
      isNull,
    );
  });

  // PR #5223 审查：拍板「复习目标不弹 Anki 提示」——落复习的卡没字段接句子时用复习自己的文案。
  test('句子没有字段接：落复习的提示用复习文案（不提 Anki），落点类别由仓库的答案带出', () async {
    final String vocab = await createVocabType();
    final SrsMiningAnkiRepository repo = repoWith(
      SrsMiningDestination(noteTypeId: vocab),
    );
    // Vocab 的 Sentence 字段默认接 {sentence} → 不提示。
    expect(
      unmappedSentenceFieldNotice(await repo.effectiveFieldMappings()),
      isNull,
    );
    // 这一张把 Sentence 换成别的内容 → 没有字段接句子。
    final MiningFieldMappings? mappings = await repo.effectiveFieldMappings(
      overrides: const MiningRequestOverrides(
        fieldTemplates: <String, String>{'Sentence': '{glossary}'},
      ),
    );
    expect(mappings!.store, MiningCardStore.review);
    expect(mappings.consumesSentence, isFalse);
    expect(
      unmappedSentenceFieldNotice(mappings),
      t.card_mined_unmapped_sentence_field_review,
    );
  });

  test('BUG-5943：没设单词字段的笔记类型（Anki 导入）按字段名认：查词能查到、「不允许重复」挡得住', () async {
    final String type = await createVocabType(termField: false);
    final SrsNoteTypeView view = (await store.noteType(type))!;
    expect(view.termFieldId, isNull, reason: '没有显式设置');
    expect(view.effectiveTermFieldId, 'fw', reason: '字段名 Word 认成单词字段');
    await store.createNote(
      noteTypeId: type,
      fieldsById: const <String, String>{'fw': '猫', 'fm': 'cat'},
    );
    final SrsMiningAnkiRepository repo = repoFor(_FakeAnki());
    expect(await repo.isDuplicate('猫', 'ねこ'), isTrue, reason: '查词弹窗的复习标记');
    expect(
      (await repo.mineEntry(
        rawPayloadJson: _payload('猫', 'ねこ'),
        context: bookContext(),
      )).result,
      MineResult.duplicate,
    );
    expect(await repo.isDuplicate('犬', 'いぬ'), isFalse);
  });

  test('落地：非 Lapis 类型第一字段映射成空 → 拒绝建卡', () async {
    final String type = await createVocabType();
    final MineOutcome out = await repoWith(
      SrsMiningDestination(
        noteTypeId: type,
        fieldMappingsByType: <String, Map<String, String>>{
          type: <String, String>{'fw': ''},
        },
      ),
    ).mineEntry(rawPayloadJson: _payload('雪', 'ゆき'), context: bookContext());
    expect(out.result, MineResult.error);
    expect(out.errorCode, AnkiErrorCode.firstFieldEmpty);
  });

  test('追加语境（反馈 u1ikGj0ams）：笔记类型有编号字段 → 写进下一个空槽，原句与出处不动', () async {
    final String type = await createVocabType();
    await store.editFields(SrsEntityKind.noteType, type, <String, Object?>{
      SrsFieldKeys.fieldDef('fs2'): const SrsFieldDef(
        id: 'fs2',
        name: 'Sentence2',
        ord: 3,
      ).toValue(),
    });
    final _FakeAnki inner = _FakeAnki();
    final SrsMiningAnkiRepository repo = SrsMiningAnkiRepository(
      license: MiningChainLicense.forTesting,
      inner: inner,
      miner: () async => SrsMiner(
        store: store,
        media: media,
        destination: SrsMiningDestination(
          noteTypeId: type,
          fieldMappingsByType: <String, Map<String, String>>{
            type: <String, String>{'fw': '{expression}', 'fs': '{sentence}'},
          },
        ),
      ),
    );
    final MineOutcome mined = await repo.mineEntry(
      rawPayloadJson: _payload('雪', 'ゆき'),
      context: bookContext(),
    );
    expect(mined.result, MineResult.success);
    final AnkiNoteHandle handle = mined.note!;
    final SrsNoteView before = await noteOf('雪', 'ゆき');
    expect(before.field('fs'), contains('降る'));
    expect(before.field('fs2'), isEmpty);

    inner.settings = inner.settings.withAppendContext(
      (await repo.overwriteNoteTypeName(handle))!,
      append: true,
    );
    final MineOutcome out = await repo.updateMinedNote(
      note: handle,
      rawPayloadJson: _payload('雪', 'ゆき'),
      context: const AnkiMiningContext(sentence: '雪が積もる。'),
    );
    expect(out.result, MineResult.success);
    final SrsNoteView after = (await store.note(before.id))!;
    expect(after.field('fs'), before.field('fs'), reason: '原来那一份语境不动');
    expect(after.field('fs2'), contains('積もる'));
    expect(after.field('fw'), before.field('fw'));

    // 槽满了：明确拒绝，笔记不动。
    final MineOutcome full = await repo.updateMinedNote(
      note: handle,
      rawPayloadJson: _payload('雪', 'ゆき'),
      context: const AnkiMiningContext(sentence: '三つ目。'),
    );
    expect(full.result, MineResult.error);
    expect(full.errorCode, AnkiErrorCode.appendContextSlotsFull);
    expect((await store.note(before.id))!.field('fs2'), after.field('fs2'));
  });

  test('落地：选中的牌组 / 笔记类型被删 → 回落默认牌组 + Lapis', () async {
    final String deck = await store.createDeck('Gone');
    final String type = await createVocabType();
    await store.deleteDeck(deck);
    await store.editField(
      SrsEntityKind.noteType,
      type,
      SrsFieldKeys.deleted,
      1,
    );
    final SrsMiningDestination dest = SrsMiningDestination(
      deckId: deck,
      noteTypeId: type,
    );
    final SrsResolvedMiningDestination resolved =
        await resolveSrsMiningDestination(store, dest);
    expect(resolved.deckFellBack, isTrue);
    expect(resolved.noteTypeFellBack, isTrue);
    expect(resolved.usesLapis, isTrue);
    expect(resolved.deckId, store.defaultDeckId);

    final MineOutcome out = await repoWith(
      dest,
    ).mineEntry(rawPayloadJson: _payload('雪', 'ゆき'), context: bookContext());
    expect(out.result, MineResult.success);
    final SrsNoteView note = await noteOf('雪', 'ゆき');
    expect(note.deckId, store.defaultDeckId);
    expect(note.noteTypeId, store.lapisNoteTypeId);
    expect(note.field(lapisFid('Expression')), '雪');
  });

  test('落地：没选过 = 默认牌组 + Fushi 卡片，不算回落', () async {
    final SrsResolvedMiningDestination resolved =
        await resolveSrsMiningDestination(store, const SrsMiningDestination());
    expect(resolved.deckFellBack, isFalse);
    expect(resolved.noteTypeFellBack, isFalse);
    expect(resolved.usesLapis, isFalse);
    expect(resolved.noteType?.id, store.fushiCardNoteTypeId);
    expect(resolved.deckId, store.defaultDeckId);
  });

  // 反馈 MhQHXQI-sB 审查：制卡位置写进 MiscInfo 等价字段。SRS 的映射键是 fieldId，
  // 共享渲染按字段名判落点，必须由 SrsMiner 把 fieldId 换回名字——否则位置被静默丢掉。
  test('覆写首选牌组已删的笔记：提示里的牌组名取卡片实际所在牌组，不是空（反馈 OGj5irRpo7）', () async {
    final String preferred = await store.createDeck('首选牌组');
    final String landed = await store.createDeck('卡片所在牌组');
    final String noteId = await store.createNote(
      noteTypeId: store.fushiCardNoteTypeId,
      fieldsById: <String, String>{fid('Expression'): '雪'},
      deckId: preferred,
    );
    for (final SrsCardCacheRow card in await store.cardsOfNote(noteId)) {
      await store.moveCard(card.id, landed);
    }
    await store.deleteDeck(preferred);
    final SrsDeckTree tree = await store.deckTree();
    expect((await store.note(noteId))!.deckId, preferred);
    expect(tree[preferred], isNull, reason: '前提：首选牌组已不在牌组树里');
    final MineOutcome out = await SrsMiner(store: store, media: media)
        .overwrite(
          noteId: noteId,
          settings: const AnkiSettings(),
          rawPayloadJson: _payload('雪', 'ゆき'),
          context: const AnkiMiningContext(sentence: '雪が降る。'),
        );
    expect(out.result, MineResult.success, reason: out.errorDetail);
    expect(out.deckName, tree.fullName(landed));
  });

  group('制卡位置（charPositionText）落 SRS 的 MiscInfo 等价字段', () {
    const String position = '制卡位置：第 48210 字';

    AnkiMiningContext withPosition() => const AnkiMiningContext(
      sentence: '雪が降る。',
      documentTitle: 'Snow Country',
      source: AnkiMiningSource.book,
      charPositionText: position,
    );

    test('Fushi 卡片（默认）：写进 Source 字段', () async {
      final MineOutcome out = await repoWith(
        const SrsMiningDestination(),
      ).mineEntry(rawPayloadJson: _payload('雪', 'ゆき'), context: withPosition());
      expect(out.result, MineResult.success);
      final SrsNoteView note = await noteOf('雪', 'ゆき');
      expect(note.noteTypeId, store.fushiCardNoteTypeId);
      expect(note.field(fid('Source')), endsWith(position));
      expect(note.field(fid('Sentence')), isNot(contains(position)));
      expect(note.tags.where((String t) => t.startsWith('chars_')), isEmpty);
    });

    test('Lapis：写进 MiscInfo 字段', () async {
      final MineOutcome out = await repoWith(
        SrsMiningDestination(noteTypeId: store.lapisNoteTypeId),
      ).mineEntry(rawPayloadJson: _payload('雪', 'ゆき'), context: withPosition());
      expect(out.result, MineResult.success);
      final SrsNoteView note = await noteOf('雪', 'ゆき');
      expect(note.noteTypeId, store.lapisNoteTypeId);
      expect(note.field(lapisFid('MiscInfo')), endsWith(position));
    });

    test('自建类型：写进名为 Source 的字段；没有等价字段就不写', () async {
      final String type = await createVocabType();
      final MineOutcome plain = await repoWith(
        SrsMiningDestination(noteTypeId: type),
      ).mineEntry(rawPayloadJson: _payload('雨', 'あめ'), context: withPosition());
      expect(plain.result, MineResult.success);
      final SrsNoteView rain = await noteOf('雨', 'あめ');
      for (final String id in <String>['fw', 'fm', 'fs']) {
        expect(rain.field(id), isNot(contains(position)));
      }

      await store.editFields(SrsEntityKind.noteType, type, <String, Object?>{
        SrsFieldKeys.fieldDef('fsrc'): const SrsFieldDef(
          id: 'fsrc',
          name: 'Source',
          ord: 3,
        ).toValue(),
      });
      final MineOutcome out = await repoWith(
        SrsMiningDestination(
          noteTypeId: type,
          fieldMappingsByType: <String, Map<String, String>>{
            type: <String, String>{'fsrc': '{document-title}'},
          },
        ),
      ).mineEntry(rawPayloadJson: _payload('雪', 'ゆき'), context: withPosition());
      expect(out.result, MineResult.success);
      final SrsNoteView note = await noteOf('雪', 'ゆき');
      expect(note.field('fsrc'), 'Snow Country<br>$position');
    });

    test('覆写与「回到出处改卡」预填同样带上位置（Lapis + Fushi 卡片）', () async {
      final SrsMiner lapisMiner = SrsMiner(
        store: store,
        media: media,
        destination: SrsMiningDestination(noteTypeId: store.lapisNoteTypeId),
      );
      final SrsMiner cardMiner = SrsMiner(store: store, media: media);
      const AnkiSettings settings = AnkiSettings();
      await repoWith(
        SrsMiningDestination(noteTypeId: store.lapisNoteTypeId),
      ).mineEntry(rawPayloadJson: _payload('雪', 'ゆき'), context: bookContext());
      await repoWith(
        const SrsMiningDestination(),
      ).mineEntry(rawPayloadJson: _payload('雨', 'あめ'), context: bookContext());
      final SrsNoteView lapisNote = await noteOf('雪', 'ゆき');
      final SrsNoteView cardNote = await noteOf('雨', 'あめ');
      expect(lapisNote.field(lapisFid('MiscInfo')), isNot(contains(position)));
      expect(cardNote.field(fid('Source')), isNot(contains(position)));

      final Map<String, String> lapisPrep = await lapisMiner.prepareFieldsFor(
        noteId: lapisNote.id,
        settings: settings,
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: withPosition(),
      );
      expect(lapisPrep['MiscInfo'], endsWith(position));
      final Map<String, String> cardPrep = await cardMiner.prepareFieldsFor(
        noteId: cardNote.id,
        settings: settings,
        rawPayloadJson: _payload('雨', 'あめ'),
        context: withPosition(),
      );
      expect(cardPrep['Source'], endsWith(position));

      expect(
        (await lapisMiner.overwrite(
          noteId: lapisNote.id,
          settings: settings,
          rawPayloadJson: _payload('雪', 'ゆき'),
          context: withPosition(),
        )).result,
        MineResult.success,
      );
      expect(
        (await cardMiner.overwrite(
          noteId: cardNote.id,
          settings: settings,
          rawPayloadJson: _payload('雨', 'あめ'),
          context: withPosition(),
        )).result,
        MineResult.success,
      );
      expect(
        (await noteOf('雪', 'ゆき')).field(lapisFid('MiscInfo')),
        endsWith(position),
      );
      expect(
        (await noteOf('雨', 'あめ')).field(fid('Source')),
        endsWith(position),
      );
    });
  });

  group('复习模式下的其余制卡操作走 SRS（不碰 Anki）', () {
    late _FakeAnki inner;
    late List<String> opened;
    late SrsMiningAnkiRepository repo;

    setUp(() {
      inner = _FakeAnki();
      opened = <String>[];
      repo = SrsMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        inner: inner,
        miner: () async => SrsMiner(store: store, media: media),
        openNote: (String id) async {
          opened.add(id);
          return true;
        },
      );
    });

    Future<AnkiNoteHandle> mine(String expression, String reading) async {
      final MineOutcome out = await repo.mineEntry(
        rawPayloadJson: _payload(expression, reading, allowDuplicate: true),
        context: bookContext(),
      );
      expect(out.result, MineResult.success);
      expect(out.note, isNotNull, reason: '有句柄才能进「可覆写」态');
      return out.note!;
    }

    test('撤回制卡（反馈 JNyykxvuY9）：按句柄删复习笔记（软删墓碑），判重随之变回否；再删报已不在', () async {
      expect(repo.canDeleteMinedNotes, isTrue);
      final AnkiNoteHandle handle = await mine('霧', 'きり');
      final SrsNoteView note = await noteOf('霧', 'きり');
      expect(await repo.isDuplicate('霧', 'きり'), isTrue);

      expect(await repo.deleteMinedNote(handle), isTrue);
      expect(
        (await store.note(note.id))?.deletedAt,
        isNotNull,
        reason: '走 SrsDbStore.deleteNote：记删除时刻（同步墓碑），不是物理删行',
      );
      expect(await repo.isDuplicate('霧', 'きり'), isFalse);
      expect(await repo.findMatchingNotes('霧', 'きり'), isEmpty);
      expect(await repo.deleteMinedNote(handle), isFalse);
      expect(inner.ankiCalls, 0);
    });

    test('覆写：按句柄改同一条复习笔记的字段，标签只增不减，不新建', () async {
      final AnkiNoteHandle handle = await mine('雪', 'ゆき');
      final SrsNoteView before = await noteOf('雪', 'ゆき');
      final MineOutcome out = await repo.updateMinedNote(
        note: handle,
        rawPayloadJson: jsonEncode(<String, Object?>{
          'expression': '雪',
          'reading': 'ゆき',
          'glossary': '<ol><li>snowfall</li></ol>',
          'glossaryFirst': '<ol><li>snowfall</li></ol>',
          'audio': '',
        }),
        context: const AnkiMiningContext(sentence: '雪が積もる。'),
      );
      expect(out.result, MineResult.success);
      expect(out.note, handle);
      final SrsNoteView after = (await store.note(before.id))!;
      expect(after.field(fid('Sentence')), contains('積もる'));
      expect(after.field(fid('Glossary')), contains('snowfall'));
      expect(after.tags, containsAll(before.tags));
      expect(
        (await repo.findMatchingNotes('雪', 'ゆき')).length,
        1,
        reason: '覆写不新建笔记',
      );
      expect(inner.ankiCalls, 0);
      expect(inner.mined, 0);
    });

    test('覆写只改勾选的字段（反馈 nWWjBp3Clo）：按这条笔记自己的笔记类型取选择，其余字段原样', () async {
      final AnkiNoteHandle handle = await mine('雪', 'ゆき');
      final SrsNoteView before = await noteOf('雪', 'ゆき');
      final String? typeName = await repo.overwriteNoteTypeName(handle);
      expect(typeName, isNotNull);
      inner.settings = inner.settings.withOverwriteFields(typeName!, <String>[
        'Sentence',
      ]);
      final MineOutcome out = await repo.updateMinedNote(
        note: handle,
        rawPayloadJson: jsonEncode(<String, Object?>{
          'expression': '雪',
          'reading': 'ゆき',
          'glossary': '<ol><li>snowfall</li></ol>',
          'glossaryFirst': '<ol><li>snowfall</li></ol>',
          'audio': '',
        }),
        context: const AnkiMiningContext(sentence: '雪が積もる。'),
      );
      expect(out.result, MineResult.success);
      final SrsNoteView after = (await store.note(before.id))!;
      expect(after.field(fid('Sentence')), contains('積もる'));
      expect(
        after.field(fid('Glossary')),
        before.field(fid('Glossary')),
        reason: '没勾的字段不点名，保留原值',
      );
      expect(after.tags, containsAll(before.tags));
      expect(inner.ankiCalls, 0);
    });

    test('覆写只改勾选的字段：勾的字段这次全空 → 拒绝，笔记不动', () async {
      final AnkiNoteHandle handle = await mine('雪', 'ゆき');
      final SrsNoteView before = await noteOf('雪', 'ゆき');
      final String typeName = (await repo.overwriteNoteTypeName(handle))!;
      inner.settings = inner.settings.withOverwriteFields(typeName, <String>[
        'Sentence',
      ]);
      final MineOutcome out = await repo.updateMinedNote(
        note: handle,
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: const AnkiMiningContext(sentence: ''),
      );
      expect(out.result, MineResult.error);
      expect(out.errorCode, AnkiErrorCode.overwriteFieldsEmpty);
      final SrsNoteView after = (await store.note(before.id))!;
      expect(after.field(fid('Sentence')), before.field(fid('Sentence')));
    });

    test('覆写：「覆写哪些字段」一个都没勾（拍板 lt2wobUYfE）→ 拒绝，笔记不动', () async {
      final AnkiNoteHandle handle = await mine('雪', 'ゆき');
      final SrsNoteView before = await noteOf('雪', 'ゆき');
      final String typeName = (await repo.overwriteNoteTypeName(handle))!;
      inner.settings = inner.settings.withOverwriteFields(
        typeName,
        const <String>[],
      );
      final MineOutcome out = await repo.updateMinedNote(
        note: handle,
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: const AnkiMiningContext(sentence: '雪が積もる。'),
      );
      expect(out.result, MineResult.error);
      expect(out.errorCode, AnkiErrorCode.overwriteNoFieldsSelected);
      final SrsNoteView after = (await store.note(before.id))!;
      expect(after.field(fid('Sentence')), before.field(fid('Sentence')));
      expect(inner.ankiCalls, 0);
    });

    test('追加语境（反馈 u1ikGj0ams）：笔记类型没有编号字段 → 拒绝，笔记不动', () async {
      final AnkiNoteHandle handle = await mine('雪', 'ゆき');
      final SrsNoteView before = await noteOf('雪', 'ゆき');
      final String typeName = (await repo.overwriteNoteTypeName(handle))!;
      inner.settings = inner.settings.withAppendContext(typeName, append: true);
      final MineOutcome out = await repo.updateMinedNote(
        note: handle,
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: const AnkiMiningContext(sentence: '雪が積もる。'),
      );
      expect(out.result, MineResult.error);
      expect(out.errorCode, AnkiErrorCode.appendContextNoSlots);
      final SrsNoteView after = (await store.note(before.id))!;
      expect(after.field(fid('Sentence')), before.field(fid('Sentence')));
      expect(inner.ankiCalls, 0);
    });

    test('覆写：原笔记已删 → 明确失败', () async {
      final AnkiNoteHandle handle = await mine('雪', 'ゆき');
      await store.deleteNote((await noteOf('雪', 'ゆき')).id);
      final MineOutcome out = await repo.updateMinedNote(
        note: handle,
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: const AnkiMiningContext(sentence: ''),
      );
      expect(out.result, MineResult.error);
      expect(inner.ankiCalls, 0);
    });

    test('覆写范围：仅最近一张 → null；全部 → 这个词最新的复习笔记', () async {
      await mine('雪', 'ゆき');
      final AnkiNoteHandle newer = await mine('雪', 'ゆき');
      expect(await repo.findOverwriteTargetNote('雪', 'ゆき'), isNull);
      inner.settings = inner.settings.copyWith(
        overwriteScope: AnkiOverwriteScope.all,
      );
      expect(await repo.findOverwriteTargetNote('雪', 'ゆき'), newer);
      expect(await repo.findOverwriteTargetNote('雨', 'あめ'), isNull);
    });

    test('同词反查新建的在前；读字段按字段名；已删复核只报明确删掉的', () async {
      final AnkiNoteHandle older = await mine('雪', 'ゆき');
      final AnkiNoteHandle newer = await mine('雪', 'ゆき');
      final List<MinedNoteRef> refs = await repo.findMatchingNotes('雪', 'ゆき');
      expect(refs.map((MinedNoteRef r) => r.note), <AnkiNoteHandle>[
        newer,
        older,
      ]);
      expect(refs.first.preview, '雪');
      expect((await repo.noteFields(newer))!['Term'], '雪');
      expect(await repo.noteFields(_review(12345)), isNull);

      final String olderId = (await store.noteIdForAnkiNumericId(
        older.noteId,
      ))!;
      await store.deleteNote(olderId);
      expect(
        await repo.findDeletedNotes(<AnkiNoteHandle>{older, newer}),
        <AnkiNoteHandle>{older},
      );
      expect(inner.ankiCalls, 0);
    });

    test('打开笔记 / 打开这个词：打开复习的笔记编辑页', () async {
      final AnkiNoteHandle handle = await mine('雪', 'ゆき');
      final String id = (await store.noteIdForAnkiNumericId(handle.noteId))!;
      expect(await repo.openNoteInAnki(handle), isTrue);
      expect(opened, <String>[id]);
      expect(await repo.openWordInAnki('雪', 'ゆき'), AnkiOpenWordOutcome.opened);
      expect(opened, <String>[id, id]);
      expect(await repo.openWordInAnki('雨', 'あめ'), AnkiOpenWordOutcome.noMatch);
      expect(await repo.openNoteInAnki(_review(98765)), isFalse);
      expect(inner.ankiCalls, 0);
    });

    test('回到出处改卡：出处在复习里时读写复习笔记；不在复习里才问 Anki', () async {
      final AnkiMiningContext ctx = bookContext();
      final MineOutcome out = await repo.mineEntry(
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: ctx,
      );
      final String sourceId = ctx.sourceLink!.sourceId;
      final AnkiSourceNote? original = await repo.readSourceNote(sourceId);
      expect(original, isNotNull, reason: 'MiscInfo 的出处链接带着 sourceId');
      expect(original!.note, out.note);
      expect(inner.sourceLookups, 0);

      await repo.patchSourceNote(
        original: original,
        fields: <String, String>{'Sentence': '雪が止む。'},
      );
      expect((await noteOf('雪', 'ゆき')).field(fid('Sentence')), '雪が止む。');
      final List<String> before = (await noteOf('雪', 'ゆき')).tags;
      expect(before, isNot(contains(kAnkiNsfwTag)));
      await repo.patchSourceNote(
        original: (await repo.readSourceNote(sourceId))!,
        fields: <String, String>{'Sentence': '雪が降る。'},
        nsfwCover: true,
      );
      expect(
        (await noteOf('雪', 'ゆき')).tags,
        unorderedEquals(<String>[...before, kAnkiNsfwTag]),
        reason: '改卡换上 NSFW 图要一起打标签，原有标签保留',
      );

      expect(await repo.readSourceNote(CardSourceLink.newSourceId()), isNull);
      expect(inner.sourceLookups, 1, reason: '复习里没有 → 交给 Anki（切换前的卡）');
    });

    test('回到出处改卡：写跟着句柄上的位置，别的读取 / 仓库重建都改不了它（复习里出现同出处同句柄的笔记也不改投）', () async {
      final AnkiMiningContext ctx = bookContext();
      final String sourceId = ctx.sourceLink!.sourceId;
      // 读定在 Anki 之后，复习库（经同步）出现了同出处的笔记。
      final MineOutcome out = await repo.mineEntry(
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: ctx,
      );
      final String reviewSentence = (await noteOf(
        '雪',
        'ゆき',
      )).field(fid('Sentence'));
      expect(reviewSentence, isNotEmpty);
      // 最坏情况：Anki 里那张原卡的句柄与字段都和复习里那条一致，写前重读的比对拦不住，
      // 只能靠句柄自己带的位置。
      final AnkiSourceNote readInAnki = AnkiSourceNote(
        sourceId: sourceId,
        note: out.note!,
        fields: <String, String>{'Sentence': reviewSentence},
        location: const LocalAnkiSourceNoteLocation(),
      );
      // (1) 同一仓库上别的会话 / 路径又读了一次，这次读在复习里。
      final AnkiSourceNote? other = await repo.readSourceNote(sourceId);
      expect(other!.note, out.note);
      expect(other.location, isNot(isA<LocalAnkiSourceNoteLocation>()));
      await repo.patchSourceNote(
        original: readInAnki,
        fields: const <String, String>{'Sentence': 'edited'},
      );
      // (2) 仓库因目标 / 作品会话变化重建：新实例也照句柄写。
      final SrsMiningAnkiRepository rebuilt = SrsMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        inner: inner,
        miner: () async => SrsMiner(store: store, media: media),
      );
      await rebuilt.patchSourceNote(
        original: readInAnki,
        fields: const <String, String>{'Sentence': 'edited again'},
      );
      expect(inner.sourcePatches, <Map<String, String>>[
        <String, String>{'Sentence': 'edited'},
        <String, String>{'Sentence': 'edited again'},
      ]);
      expect((await noteOf('雪', 'ゆき')).field(fid('Sentence')), reviewSentence);
    });

    test('回到出处改卡：从 wire 解出、不带位置的原卡（主机重启后收到转发的写入）读一次定位置，这次读直接当写前比对', () async {
      final AnkiMiningContext ctx = bookContext();
      await repo.mineEntry(rawPayloadJson: _payload('雪', 'ゆき'), context: ctx);
      final String sourceId = ctx.sourceLink!.sourceId;
      final AnkiSourceNote read = (await repo.readSourceNote(sourceId))!;
      final AnkiSourceNote decoded = AnkiSourceNote(
        sourceId: read.sourceId,
        note: read.note,
        fields: read.fields,
      );

      final _CountingMiner miner = _CountingMiner(store: store, media: media);
      final SrsMiningAnkiRepository restarted = SrsMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        inner: inner,
        miner: () async => miner,
      );
      await restarted.patchSourceNote(
        original: decoded,
        fields: const <String, String>{'Sentence': '雪が止む。'},
      );
      expect((await noteOf('雪', 'ゆき')).field(fid('Sentence')), '雪が止む。');
      expect(inner.sourcePatches, isEmpty);
      expect(inner.sourceLookups, 0);
      // 定位置那次读兼作写前比对，只再读一次做写后复核。
      expect(miner.sourceReads, 2);
    });

    test('Anki 专属能力在复习模式下关闭（新卡重排除外：走复习）', () async {
      expect(repo.supportsNoteTypeEditing, isFalse);
      expect(repo.supportsMediaMaintenance, isFalse);
      expect(await repo.probeMediaMaintenance(), isFalse);
      expect(repo.supportsDeckReposition, isTrue);
      // BUG-4122：探测必须跟静态位一起答「复习能重排」，不能委派给 inner（Anki 默认 false）。
      expect(await repo.probeDeckReposition(), isTrue);
      expect(await repo.rendersSynchronizedClip(), isNull);
      expect(repo.canVerifyExistingCards, isTrue);
      expect(() => repo.createDeck('X'), throwsUnsupportedError);
      expect(await repo.listNewCards('不存在的牌组'), isEmpty);
    });

    group('新卡按词频重排', () {
      late Directory snapshots;
      setUp(() {
        snapshots = Directory('${tmp.path}/reposition')..createSync();
      });

      Future<String> deckName() async =>
          (await store.deckTree()).fullName(store.defaultDeckId);

      /// 制一张卡并把它的 FreqSort 字段设成 [rank]；返回 SRS 笔记 id。
      Future<String> mineRanked(
        BaseAnkiRepository via,
        String expression,
        String reading,
        int rank,
      ) async {
        final MineOutcome out = await via.mineEntry(
          rawPayloadJson: _payload(expression, reading, allowDuplicate: true),
          context: bookContext(),
        );
        expect(out.result, MineResult.success);
        final String noteId = (await store.noteIdForAnkiNumericId(
          out.note!.noteId,
        ))!;
        await store.updateNote(
          noteId,
          fieldsById: <String, String>{fid('FreqSort'): '$rank'},
        );
        return noteId;
      }

      Future<List<String>> expressionsInOrder() async => <String>[
        for (final AnkiCardInfo c in await repo.listNewCards(await deckName()))
          c.fields['Expression']!,
      ];

      Future<String> nextExpression() async {
        final String cardId = (await store.nextCard(store.defaultDeckId))!;
        final SrsCardCacheRow row = (await store.cardRow(cardId))!;
        return (await store.note(row.noteId))!.field(fid('Expression'));
      }

      AnkiDeckRepositionRunner runner() => AnkiDeckRepositionRunner(
        repo,
        snapshotDirectory: () async => snapshots,
      );

      test('Fushi 卡片的词形 / 读音 / 词频序字段能被角色解析认出', () async {
        await mineRanked(repo, '雪', 'ゆき', 300);
        final AnkiCardInfo card = (await repo.listNewCards(
          await deckName(),
        )).single;
        expect(card.isNew, isTrue);
        expect(card.fields['Expression'], '雪');
        expect(card.fields['ExpressionReading'], 'ゆき');
        expect(card.fields['FreqSort'], '300');
        final AnkiNoteFieldRoles roles = resolveNoteFieldRoles(
          modelName: card.modelName,
          fieldNames: card.fields.keys,
          settings: const AnkiSettings(),
        );
        expect(roles.expression, 'Expression');
        expect(roles.reading, 'ExpressionReading');
        expect(roles.rank, 'FreqSort');
      });

      test('内层是缺原生重排接口的 AnkiConnect：复习照常能重排，直连 Anki 才被挡（BUG-4122）', () async {
        final _NoNativeRepositionAnki anki = _NoNativeRepositionAnki();
        final SrsMiningAnkiRepository srs = repoFor(anki);
        await mineRanked(srs, '雪', 'ゆき', 300);
        await mineRanked(srs, '犬', 'いぬ', 200);

        // 复习目标：重排写本机复习库，与内层 Anki 此刻的能力无关。
        expect(await srs.probeDeckReposition(), isTrue);
        final AnkiRepositionPlan? plan =
            await AnkiDeckRepositionRunner(
              srs,
              snapshotDirectory: () async => snapshots,
            ).plan(
              deckName: await deckName(),
              settings: const AnkiSettings(),
              options: const AnkiRepositionRankOptions(
                source: AnkiRepositionSource.field,
              ),
            );
        expect(plan, isNotNull);
        expect(plan!.total, 2);
        expect(
          plan.ordered.map((AnkiRepositionCard c) => c.expression),
          <String>['犬', '雪'],
        );
        expect(anki.probes, 0, reason: '复习目标不该去问 Anki 后端的重排能力');

        // 对照：同一个 Anki 后端直连 runner，探测为 false → 读卡前就抛。
        await expectLater(
          AnkiDeckRepositionRunner(
            anki,
            snapshotDirectory: () async => snapshots,
          ).plan(
            deckName: await deckName(),
            settings: const AnkiSettings(),
            options: const AnkiRepositionRankOptions(
              source: AnkiRepositionSource.field,
            ),
          ),
          throwsA(isA<AnkiRepositionUnsupportedException>()),
        );
        expect(anki.probes, 1);
        expect(anki.listed, 0, reason: '探测不到就不该读卡');
      });

      test('手动重排往返：计划 → 写回 → 出卡顺序按词频 → 撤销回到原顺序', () async {
        await mineRanked(repo, '雪', 'ゆき', 300);
        await mineRanked(repo, '上手', 'じょうず', 100);
        await mineRanked(repo, '犬', 'いぬ', 200);
        final List<String> before = await expressionsInOrder();

        final AnkiRepositionPlan plan = (await runner().plan(
          deckName: await deckName(),
          settings: const AnkiSettings(),
          options: const AnkiRepositionRankOptions(
            source: AnkiRepositionSource.field,
          ),
        ))!;
        expect(plan.total, 3);
        expect(plan.ranked, 3);
        expect(
          plan.ordered.map((AnkiRepositionCard c) => c.expression),
          <String>['上手', '犬', '雪'],
        );

        final AnkiRepositionOutcome outcome = await runner().apply(plan);
        expect(outcome.failures, isEmpty);
        expect(outcome.written, 3);
        expect(await expressionsInOrder(), <String>['上手', '犬', '雪']);
        // 复习的位置是带间隙的排序键（从没排过的卡按间隙追加），不是 Anki 的 1..N。
        expect(
          (await repo.listNewCards(
            await deckName(),
          )).map((AnkiCardInfo c) => c.due),
          <int>[
            kSrsNewPositionGap,
            2 * kSrsNewPositionGap,
            3 * kSrsNewPositionGap,
          ],
        );
        expect(await nextExpression(), '上手');

        final AnkiRepositionSnapshot snapshot = (await runner().latestSnapshot(
          await deckName(),
        ))!;
        final AnkiRepositionUndoOutcome undo = await runner().undo(snapshot);
        expect(undo.restored, 3);
        expect(undo.failures, isEmpty);
        expect(await expressionsInOrder(), before);
      });

      test('大牌组（2000 张新卡）里再挖 1 张：自动重排只写这 1 张、写回前不再整组读字段', () async {
        // 根因回归（用户 2026-10-27「一自动重排就卡住、白屏、同步也卡」）：旧实现每次把整个
        // 牌组连续重编 1..N，插到词频中间的一张新卡让它后面每张卡 +1——挖一个词 = O(N) 条
        // `newPos` 修改记录进发件箱（2000 张实测 998 条）；写回前还把整组连字段再读一遍。
        const int n = 2000;
        for (int i = 0; i < n; i++) {
          await store.createNote(
            noteTypeId: store.fushiCardNoteTypeId,
            fieldsById: <String, String>{
              fid('Expression'): 'w$i',
              fid('FreqSort'): '${2 * i + 2}',
            },
          );
        }
        final _CountingRepo counting = _CountingRepo(repo);
        final AnkiDeckRepositionRunner r = AnkiDeckRepositionRunner(
          counting,
          snapshotDirectory: () async => snapshots,
        );
        Future<AnkiRepositionOutcome> reposition({
          bool auto = false,
          Set<int>? onlyNoteIds,
        }) async {
          final AnkiRepositionPlan plan = (await r.plan(
            deckName: await deckName(),
            settings: const AnkiSettings(),
            options: const AnkiRepositionRankOptions(
              source: AnkiRepositionSource.field,
            ),
            onlyNoteIds: onlyNoteIds,
          ))!;
          return r.apply(plan, auto: auto);
        }

        // 首次重排（手动）：从没排过的卡全部要落位（一次性）。
        expect((await reposition()).written, n);

        // 再挖一张，词频落在正中间；自动重排只给这张新卡写位置（BUG-6356）。
        final String midNoteId = await store.createNote(
          noteTypeId: store.fushiCardNoteTypeId,
          fieldsById: <String, String>{
            fid('Expression'): 'mid',
            fid('FreqSort'): '${n + 1}',
          },
        );
        final Set<int> freshNotes = <int>{SrsIds.ankiNumericId(midNoteId)};
        counting.listCalls = 0;
        final AnkiRepositionOutcome outcome = await reposition(
          auto: true,
          onlyNoteIds: freshNotes,
        );
        expect(outcome.failures, isEmpty);
        expect(outcome.written, 1, reason: '只写新挖的那张，不重编它后面的 1000 张');
        expect(counting.listCalls, 1, reason: '整组带字段只在 plan 读一次，apply 只取 id');

        final List<AnkiCardInfo> after = await repo.listNewCards(
          await deckName(),
        );
        expect(after, hasLength(n + 1));
        expect(after[n ~/ 2].fields['Expression'], 'mid');
        for (int i = 1; i < after.length; i++) {
          expect(after[i].due, greaterThan(after[i - 1].due));
        }

        // 顺序没变再跑一次：一张都不写。
        final AnkiRepositionPlan again = (await r.plan(
          deckName: await deckName(),
          settings: const AnkiSettings(),
          options: const AnkiRepositionRankOptions(
            source: AnkiRepositionSource.field,
          ),
          onlyNoteIds: freshNotes,
        ))!;
        expect(again.changed, 0);
      }, timeout: const Timeout(Duration(minutes: 5)));

      group('制卡后自动重排（独立开关）', () {
        late bool enabled;
        late int resolved;
        late List<Object> failures;
        late SrsAutoRepositioner auto;
        late SrsMiningAnkiRepository mining;

        setUp(() {
          enabled = true;
          resolved = 0;
          failures = <Object>[];
          auto = SrsAutoRepositioner(
            resolveMiner: (String uid, SrsMiningDestination destination) async {
              expect(uid, store.profileUid);
              resolved++;
              return SrsMiner(
                store: store,
                media: media,
                destination: destination,
              );
            },
            isEnabled: () => enabled,
            onFailure: (String deck, Object error, StackTrace? stack) =>
                failures.add(error),
            debounce: const Duration(hours: 1),
            runnerFor: (NewCardRepositionTarget target) =>
                AnkiDeckRepositionRunner(
                  target,
                  snapshotDirectory: () async => snapshots,
                ),
          );
          addTearDown(auto.dispose);
          mining = SrsMiningAnkiRepository(
            license: MiningChainLicense.forTesting,
            inner: inner,
            miner: () async => SrsMiner(store: store, media: media),
            writer: LocalSrsNoteWriter(
              onMined: (SrsMiner miner, AnkiSettings settings, String deck) =>
                  auto.notifyMined(
                    miner,
                    settings.copyWith(
                      repositionSource: AnkiRepositionSource.field,
                    ),
                    deck,
                  ),
            ),
          );
        });

        Future<void> orderByPosition() => store.editFields(
          SrsEntityKind.deck,
          store.defaultDeckId,
          <String, Object?>{
            SrsFieldKeys.deckNewOrder: SrsNewCardOrder.position.wire,
          },
        );

        Future<int?> positionOf(String noteId) async =>
            (await store.cardsOfNote(noteId)).single.newPosition;

        test('按位置的牌组：一批制卡只重排一次，连同以前没排过位置的卡；再制一张只写它自己', () async {
          await orderByPosition();
          final String old = await mineRanked(repo, '雪', 'ゆき', 300);
          final String a = await mineRanked(mining, '上手', 'じょうず', 400);
          final String b = await mineRanked(mining, '犬', 'いぬ', 200);
          expect(await positionOf(a), isNull, reason: '防抖没到期');
          await auto.flushNow();
          expect(failures, isEmpty);
          expect(await expressionsInOrder(), <String>['犬', '雪', '上手']);
          expect(await nextExpression(), '犬');
          final Iterable<File> written = snapshots.listSync().whereType<File>();
          expect(written, hasLength(1), reason: '两次制卡合并成一次重排');
          final (int?, int?, int?) before = (
            await positionOf(old),
            await positionOf(a),
            await positionOf(b),
          );

          final String c = await mineRanked(mining, '猫', 'ねこ', 250);
          await auto.flushNow();
          expect(await expressionsInOrder(), <String>['犬', '猫', '雪', '上手']);
          expect(await positionOf(c), isNotNull);
          expect((
            await positionOf(old),
            await positionOf(a),
            await positionOf(b),
          ), before);
        });

        test('开关关着（默认）：不排队、不写位置', () async {
          enabled = false;
          await orderByPosition();
          final String id = await mineRanked(mining, '雪', 'ゆき', 300);
          await auto.flushNow();
          expect(resolved, 0);
          expect(await positionOf(id), isNull);
        });

        test('防抖期间关掉开关：这一批不写', () async {
          await orderByPosition();
          final String id = await mineRanked(mining, '雪', 'ゆき', 300);
          enabled = false;
          await auto.flushNow();
          expect(await positionOf(id), isNull);
        });

        test('按词频的牌组（默认）不写位置', () async {
          final String id = await mineRanked(mining, '雪', 'ゆき', 300);
          await auto.flushNow();
          expect(await positionOf(id), isNull);
          expect(snapshots.listSync(), isEmpty);
          expect(failures, isEmpty);
        });

        test('后台制卡写完同样触发', () async {
          await orderByPosition();
          final List<String> mined = <String>[];
          final SrsMiningAnkiRepository background = SrsMiningAnkiRepository(
            license: MiningChainLicense.forTesting,
            inner: inner,
            miner: () async => SrsMiner(store: store, media: media),
            backgroundMining: () => true,
            writer: LocalSrsNoteWriter(
              onMined: (SrsMiner _, AnkiSettings _, String deck) =>
                  mined.add(deck),
            ),
          );
          final MineOutcome queued = await background.mineEntry(
            rawPayloadJson: _payload('雪', 'ゆき'),
            context: bookContext(),
          );
          expect(queued.result, MineResult.queued);
          await SrsMiningAnkiRepository.debugBackgroundIdle();
          expect(mined, <String>[await deckName()]);
        });
      });

      test('写回时已不是新卡 / 找不到的进 failures、不写', () async {
        await mineRanked(repo, '雪', 'ゆき', 300);
        final AnkiCardInfo card = (await repo.listNewCards(
          await deckName(),
        )).single;
        final String cardId = (await store.cardIdForAnkiNumericId(
          card.cardId,
        ))!;
        await store.setDueDay(cardId, 100);
        final AnkiCardDueWriteResult result = await repo
            .setNewCardPositions(<AnkiCardDueUpdate>[
              AnkiCardDueUpdate(cardId: card.cardId, due: 5),
              const AnkiCardDueUpdate(cardId: 1, due: 6),
            ]);
        expect(result.written, 0);
        expect(result.failures.keys.toSet(), <int>{card.cardId, 1});
        expect((await store.cardRow(cardId))!.newPosition, isNull);
      });

      test('出卡直接按卡上的词频：刚挖的卡不用重排就按名次出，不写新卡位置', () async {
        final String snow = await mineRanked(repo, '雪', 'ゆき', 300);
        final String good = await mineRanked(repo, '上手', 'じょうず', 100);
        await mineRanked(repo, '犬', 'いぬ', 200);
        expect(await nextExpression(), '上手');
        for (final String id in <String>[snow, good]) {
          expect((await store.cardsOfNote(id)).single.newPosition, isNull);
        }

        // 位置（手动重排 / Anki 导入写的）不压过名次：按词频的牌组只在没有名次时看位置。
        await store.setNewCardPositions(<String, int>{
          (await store.cardsOfNote(snow)).single.id: 1,
          (await store.cardsOfNote(good)).single.id: 2,
        });
        expect(await nextExpression(), '上手');

        // 「新卡顺序 = 按位置」：回到位置序（排过的在前）。
        await store.editFields(
          SrsEntityKind.deck,
          store.defaultDeckId,
          <String, Object?>{
            SrsFieldKeys.deckNewOrder: SrsNewCardOrder.position.wire,
          },
        );
        expect(await nextExpression(), '雪');
      });

      test('名次随笔记字段刷新：改 FreqSort / 清空后重新落位，没有名次的排在有名次的后面', () async {
        final String snow = await mineRanked(repo, '雪', 'ゆき', 300);
        await mineRanked(repo, '上手', 'じょうず', 100);
        expect(await nextExpression(), '上手');
        await store.updateNote(
          snow,
          fieldsById: <String, String>{fid('FreqSort'): '<b>12</b>'},
        );
        expect(await nextExpression(), '雪');
        await store.updateNote(
          snow,
          fieldsById: <String, String>{fid('FreqSort'): ''},
        );
        expect((await store.cardsOfNote(snow)).single.freqRank, isNull);
        expect(await nextExpression(), '上手');
      });
    });
  });

  test('出处转换：漫画 / 本地视频 / 在线视频 / 游戏 / 无定位', () {
    SrsSourceRef ref(AnkiMiningContext c) => srsSourceRefFromMiningContext(c);
    final AnkiMiningContext context = AnkiMiningContext(sentence: 'hola');
    expect(ref(context).data.containsKey('sourceLanguage'), isFalse);
    expect(
      srsSourceRefFromMiningContext(
        context,
        sourceLanguage: 'es-MX',
      ).data['sourceLanguage'],
      'es',
    );
    expect(
      srsSourceRefFromMiningContext(
        context,
        sourceLanguage: 'und',
      ).data.containsKey('sourceLanguage'),
      isFalse,
    );
    final SrsSourceRef manga = ref(
      AnkiMiningContext(
        sentence: '',
        sourceLink: CardSourceLink(
          kind: CardSourceKind.manga,
          uid: 'book_2',
          sourceId: CardSourceLink.newSourceId(),
          chapterId: 'ch-7',
          pageIndex: 12,
          bookKey: 'Yotsuba',
        ),
      ),
    );
    expect(manga.kind, SrsSourceKind.manga);
    expect(manga.data['mangaKey'], 'Yotsuba');
    expect(manga.data['chapterKey'], 'ch-7');
    expect(manga.data['page'], 12);

    final String fp = 'a' * 64;
    final SrsSourceRef video = ref(
      AnkiMiningContext(
        sentence: '',
        clipStartMs: 1000,
        clipEndMs: 2500,
        sourceLink: CardSourceLink(
          kind: CardSourceKind.video,
          uid: 'video/ep1',
          sourceId: CardSourceLink.newSourceId(),
          fingerprint: fp,
          episodeIndex: 0,
          startMs: 900,
          endMs: 2600,
        ),
      ),
    );
    expect(video.kind, SrsSourceKind.video);
    expect(video.data['mediaKey'], fp);
    expect(video.data['startMs'], 1000);
    expect(video.data['endMs'], 2500);

    final SrsSourceRef online = ref(
      AnkiMiningContext(
        sentence: '',
        clipStartMs: 5,
        sourceLink: CardSourceLink(
          kind: CardSourceKind.video,
          uid: 'anime-source:eu.kanade.ext:123:/ep/9?x=1',
          sourceId: CardSourceLink.newSourceId(),
          fingerprint: fp,
          episodeIndex: 0,
          startMs: 5,
          endMs: 50,
        ),
      ),
    );
    expect(online.kind, SrsSourceKind.onlineVideo);
    expect(online.data['sourceId'], 'eu.kanade.ext:123');
    expect(online.data['episodeUrl'], '/ep/9?x=1');

    expect(
      ref(
        const AnkiMiningContext(
          sentence: '',
          source: AnkiMiningSource.game,
          documentTitle: 'Game',
        ),
      ).kind,
      SrsSourceKind.game,
    );
    expect(
      ref(const AnkiMiningContext(sentence: '')).kind,
      SrsSourceKind.manual,
    );
  });

  group('ankiRepositoryProvider 装饰链', () {
    // 替身 AppModel 代表「初始化完成」的进程：接一份装载好的内存偏好（没装载就读抛）。
    Future<ProviderContainer> container({
      required bool srsEnabled,
      required SrsMiningTarget target,
      bool mineToServer = false,
      bool pairedHost = false,
      bool hostingInterconnect = false,
    }) async {
      final _TargetAppModel app = _TargetAppModel(target);
      await wireMemoryPrefs(app);
      if (mineToServer) {
        // 开关只在互联 client 上生效（#4911）：互联开着，再由 [pairedHost] 决定配没配 host。
        await app.prefsRepo.setMineToServer(true);
        await app.prefsRepo.setPref(
          SyncRepository.interconnectEnabledPrefKey,
          true,
        );
      }
      if (pairedHost) {
        // client 角色 = 互联开着、配了一台 host（interconnect_role.dart）。
        await app.prefsRepo.setPref(
          SyncRepository.fushiClientUrlsPrefKey,
          jsonEncode(<Object?>[
            const FushiClientUrl(url: 'https://192.168.1.7:8443').toJson(),
          ]),
        );
      }
      if (hostingInterconnect) {
        await app.prefsRepo.setPref(SyncRepository.serverEnabledPrefKey, true);
      }
      final ProviderContainer c = ProviderContainer(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => app),
          srsModuleEnabledProvider.overrideWithValue(srsEnabled),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('模块关着：链上没有 SRS 层（不论偏好怎么设）', () async {
      for (final SrsMiningTarget t in SrsMiningTarget.values) {
        final BaseAnkiRepository repo = (await container(
          srsEnabled: false,
          target: t,
        )).read(ankiRepositoryProvider);
        expect(
          ankiRepositoryChainLabel(repo),
          isNot(contains('$SrsMiningAnkiRepository')),
        );
      }
    });

    test('复习库在换代途中（BUG-5085）：链上制卡回带分类码的失败，不吞成「复习不可用」', () async {
      final ProviderContainer c = ProviderContainer(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith(
            (Ref ref) => _TargetAppModel(SrsMiningTarget.srs),
          ),
          srsModuleEnabledProvider.overrideWithValue(true),
          srsStoreProvider.overrideWith(
            (Ref ref) async => throw const SrsStoreNotMigrated(
              'not migrated',
              SrsGenState.needsMigration,
            ),
          ),
        ],
      );
      addTearDown(c.dispose);
      final BaseAnkiRepository repo = c.read(ankiRepositoryProvider);
      expect(
        repo,
        isA<MiningSentenceTtsRepository>().having(
          (MiningSentenceTtsRepository layer) =>
              (layer.inner as MiningLoudnessRepository).inner,
          'destination',
          isA<SrsMiningAnkiRepository>(),
        ),
      );
      final MineOutcome out = await repo.mineEntry(
        rawPayloadJson: _payload('雪', 'ゆき'),
        context: const AnkiMiningContext(sentence: ''),
      );
      expect(out.result, MineResult.error);
      expect(out.errorCode, AnkiErrorCode.srsNeedsMigration);
      expect(out.error, isA<SrsStoreNotMigrated>());
      // 查词时的查重探测照旧回「不重复」。
      expect(await repo.isDuplicate('雪', 'ゆき'), isFalse);
    });

    test('模块开着、目标仍是 Anki：也不包', () async {
      final BaseAnkiRepository repo = (await container(
        srsEnabled: true,
        target: SrsMiningTarget.anki,
      )).read(ankiRepositoryProvider);
      expect(
        ankiRepositoryChainLabel(repo),
        isNot(contains('$SrsMiningAnkiRepository')),
      );
    });

    test('模块开着、目标是 Fushi 复习：音频预处理后直接进入 SRS 层、不套自动重排，快照目录与 Anki 分开', () async {
      final BaseAnkiRepository repo = (await container(
        srsEnabled: true,
        target: SrsMiningTarget.srs,
      )).read(ankiRepositoryProvider);
      // 复习的自动重排挂在写入执行方上（SrsAutoRepositioner），SRS 层外面没有 Anki 那层自动重排。
      expect(
        repo,
        isA<MiningSentenceTtsRepository>().having(
          (MiningSentenceTtsRepository layer) =>
              (layer.inner as MiningLoudnessRepository).inner,
          'destination',
          isA<SrsMiningAnkiRepository>(),
        ),
      );
      expect(repo.supportsDeckReposition, isTrue);
      expect(
        repositionSnapshotFolderFor(repo),
        AnkiDeckRepositionRunner.kSrsSnapshotFolder,
      );
      // 重排弹窗据此显示「读取 Fushi 复习的卡片」，不写「从 Anki 读取」（BUG-4255）。
      expect(repositionTargetsSrsFor(repo), isTrue);
    });

    test('制卡到已配对设备：不套本机复习层，查重与落卡都交给主机（§4.8）', () async {
      final BaseAnkiRepository repo = (await container(
        srsEnabled: true,
        target: SrsMiningTarget.srs,
        mineToServer: true,
        pairedHost: true,
      )).read(ankiRepositoryProvider);
      expect(
        ankiRepositoryChainLabel(repo),
        isNot(contains('$SrsMiningAnkiRepository')),
      );
      expect(
        ankiRepositoryChainLabel(repo),
        contains('RemoteMiningAnkiRepository'),
      );
    });

    test('#4911：只当互联主机、没配别的 host 时，同步带来的开关不让卡往外转', () async {
      final BaseAnkiRepository repo = (await container(
        srsEnabled: true,
        target: SrsMiningTarget.srs,
        mineToServer: true,
        hostingInterconnect: true,
      )).read(ankiRepositoryProvider);
      expect(
        ankiRepositoryChainLabel(repo),
        allOf(
          isNot(contains('RemoteMiningAnkiRepository')),
          contains('SrsMiningAnkiRepository'),
        ),
      );
    });

    test('目标是 Anki：重排快照仍落在 Anki 的目录', () async {
      final BaseAnkiRepository repo = (await container(
        srsEnabled: true,
        target: SrsMiningTarget.anki,
      )).read(ankiRepositoryProvider);
      expect(
        repositionSnapshotFolderFor(repo),
        AnkiDeckRepositionRunner.kAnkiSnapshotFolder,
      );
      expect(repositionTargetsSrsFor(repo), isFalse);
    });
  });

  test('偏好 wire 值', () {
    // 没设过 = 新默认 Fushi 复习（所有者 2026-10-16）；认不出的显式值仍按 Anki。
    expect(SrsMiningTarget.fromWire(null), SrsMiningTarget.srs);
    expect(SrsMiningTarget.fromWire('garbage'), SrsMiningTarget.anki);
    // 只有二选一两档。
    expect(SrsMiningTarget.values, <SrsMiningTarget>[
      SrsMiningTarget.anki,
      SrsMiningTarget.srs,
    ]);
    // 已退役的「两者」存量值读成 Anki：老用户更新后继续发 Anki。
    expect(SrsMiningTarget.fromWire('both'), SrsMiningTarget.anki);
    for (final SrsMiningTarget t in SrsMiningTarget.values) {
      expect(SrsMiningTarget.fromWire(t.wire), t);
    }
  });
}

class _TargetAppModel extends AppModel {
  _TargetAppModel(this._target) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  final SrsMiningTarget _target;

  @override
  SyncHostAssembly createSyncHost() => _MemoryMiningClientSyncHost(this);

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _TargetAppModelPrefs
            ? prefsRepo
            : _TargetAppModelPrefs(prefsRepo, this),
      );
}

/// [_TargetAppModel] 覆写的偏好成员，其余读写落到当下接着的那份偏好上。
class _TargetAppModelPrefs extends PreferencesRepository {
  _TargetAppModelPrefs(super.base, this._app) : super.sharing();

  final _TargetAppModel _app;

  @override
  SrsMiningTarget get srsMiningTarget => _app._target;
}

/// 后端类型支持重排、但连着的那一端缺原生接口（新版 AnkiConnect 无
/// `scheduling.repositionNewCards`）：探测恒 false。
class _NoNativeRepositionAnki extends _FakeAnki {
  int probes = 0;
  int listed = 0;

  @override
  bool get supportsDeckReposition => true;

  @override
  Future<bool> probeDeckReposition() async {
    probes++;
    return false;
  }

  @override
  Future<List<AnkiCardInfo>> listNewCards(String deckName) async {
    listed++;
    return const <AnkiCardInfo>[];
  }
}

/// 「制卡到服务端」的客户端发送器换成内存库上的（测试不碰真配对表）。
class _MemoryMiningClientSyncHost extends SyncHostAssembly {
  _MemoryMiningClientSyncHost(SyncHostContext context) : super(context);

  @override
  FushiRemoteMiningClient createRemoteMiningClient({
    void Function(RemoteMiningTarget? landed)? onTargetUnavailable,
  }) => FushiRemoteMiningClient(
    repo: SyncRepository(FushiDatabase.forTesting(NativeDatabase.memory())),
  );
}

/// 复习库那份收藏里的 [id] 号笔记（拍板台 pr5240a）。
AnkiNoteHandle _review(int id) => AnkiNoteHandle(
  collection: AnkiNoteHandle.fushiReviewCollection,
  noteId: id,
);
