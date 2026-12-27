import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/apkg/srs_anki_package.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_common.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_export.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_import.dart';
import 'package:fushi_engine/srs/apkg/srs_export_options.dart';
import 'package:fushi_engine/srs/apkg/srs_protobuf.dart';
import 'package:fushi_engine/srs/srs_browse_ops.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_legacy_lapis_migration.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/srs_purge.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/srs/srs_storage.dart';

import 'apkg_test_support.dart';
import '../support/srs_sync2_peers.dart';
import '../support/srs_stats_rows.dart';
import '../support/srs_test_storage.dart';

const String kProfile = '01928c3e-0000-7000-8000-000000000001';
const String kProfile2 = '01928c3e-0000-7000-8000-000000000002';

const int kBasic = 1700000000001;
const int kCloze = 1700000000002;
const int kDeckLang = 1700000000011;
const int kDeckJp = 1700000000010;

int ms(int y, int m, int d, [int h = 0, int min = 0]) =>
    DateTime.utc(y, m, d, h, min).millisecondsSinceEpoch;

final int crtSecs = ms(2026, 1, 1, 4) ~/ 1000;
final int crtDay = srsDateToDay(2026, 1, 1);

final List<double> fsrs6Params = <double>[
  0.212, 1.2931, 2.3065, 8.2956, 6.4133, 0.8334, 3.0194, 0.001, 1.8722, //
  0.1666, 0.796, 1.4835, 0.0614, 0.2629, 1.6483, 0.6014, 1.8729, 0.5425,
  0.0912, 0.0658, 0.1542,
];

// 来源卡与 revlog 时刻。
final int r1 = ms(2026, 3, 1, 10);
final int r2 = ms(2026, 3, 1, 10, 10);
final int r3 = ms(2026, 3, 2, 10);
final int r4 = ms(2026, 3, 5, 10);
final int c21a = ms(2026, 2, 1, 9);
final int c21reset = ms(2026, 2, 10, 9);

Map<String, Object?> legacyModels() => <String, Object?>{
  '$kBasic': <String, Object?>{
    'id': kBasic,
    'name': 'Basic (and reversed)',
    'type': 0,
    'css': '@font-face { src: url("_font.woff"); }',
    'flds': <Object?>[
      <String, Object?>{'name': 'Front', 'ord': 0, 'id': 111},
      <String, Object?>{'name': 'Back', 'ord': 1, 'id': 222},
    ],
    'tmpls': <Object?>[
      <String, Object?>{
        'name': 'Card 1',
        'ord': 0,
        'qfmt': '{{Front}}<img src="a.png">',
        'afmt': '{{FrontSide}}<hr id=answer>{{Back}}',
        'id': 333,
      },
      <String, Object?>{
        'name': 'Card 2',
        'ord': 1,
        'qfmt': '{{Back}}',
        'afmt': '{{FrontSide}}<hr id=answer>{{Front}}',
      },
    ],
  },
  '$kCloze': <String, Object?>{
    'id': kCloze,
    'name': 'Cloze',
    'type': 1,
    'css': '',
    'flds': <Object?>[
      <String, Object?>{'name': 'Text', 'ord': 0},
      <String, Object?>{'name': 'Extra', 'ord': 1},
    ],
    'tmpls': <Object?>[
      <String, Object?>{
        'name': 'Cloze',
        'ord': 0,
        'qfmt': '{{cloze:Text}}',
        'afmt': '{{cloze:Text}}<br>{{Extra}}',
      },
    ],
  },
};

Map<String, Object?> legacyDecks() => <String, Object?>{
  '1': <String, Object?>{'id': 1, 'name': 'Default', 'dyn': 0, 'conf': 1},
  '$kDeckLang': <String, Object?>{
    'id': kDeckLang,
    'name': 'Lang',
    'dyn': 0,
    'conf': 2,
    // 在 Anki 里收起了子牌组：导入后同样收起。
    'collapsed': true,
  },
  '$kDeckJp': <String, Object?>{
    'id': kDeckJp,
    'name': 'Lang::JP',
    'dyn': 0,
    'conf': 2,
  },
};

Map<String, Object?> legacyDconf() => <String, Object?>{
  '1': <String, Object?>{
    'id': 1,
    'name': 'Default',
    'new': <String, Object?>{
      'delays': <double>[1, 10],
      'perDay': 20,
    },
    'lapse': <String, Object?>{
      'delays': <double>[10],
    },
    'rev': <String, Object?>{'perDay': 200, 'maxIvl': 36500},
  },
  '2': <String, Object?>{
    'id': 2,
    'name': 'JP preset',
    'new': <String, Object?>{
      'delays': <double>[1, 10, 1440],
      'perDay': 15,
    },
    'lapse': <String, Object?>{
      'delays': <double>[10],
    },
    'rev': <String, Object?>{'perDay': 150, 'maxIvl': 3650},
    'desiredRetention': 0.85,
    'fsrsParams6': fsrs6Params,
  },
};

List<FxNote> fixtureNotes(int nowMs) => <FxNote>[
  FxNote(
    id: ms(2026, 2, 28),
    guid: 'g1',
    mid: kBasic,
    fields: <String>['猫<img src="a.png">', 'cat'],
    tags: <String>['animal', 'n5'],
    cards: <FxCard>[
      FxCard(
        id: 11,
        ord: 0,
        did: kDeckJp,
        type: 2,
        queue: 2,
        due: 70,
        ivl: 10,
        factor: 2500,
        reps: 3,
        data: '{"s":12.5,"d":5.1}',
        revlog: <FxRevlog>[
          FxRevlog(r1, type: 0, ease: 3, ivl: -600, factor: 0),
          FxRevlog(r2, type: 0, ease: 3, ivl: 1, factor: 2500),
          FxRevlog(r3, type: 1, ease: 3, ivl: 10, factor: 2500),
          FxRevlog(r4, type: 3, ease: 3, ivl: 10, factor: 2500),
        ],
      ),
      FxCard(id: 12, ord: 1, did: kDeckLang, due: 1),
    ],
  ),
  FxNote(
    id: ms(2026, 1, 20),
    guid: 'g2',
    mid: kCloze,
    fields: <String>['{{c1::東京}}は{{c2::首都}}', ''],
    cards: <FxCard>[
      FxCard(
        id: 21,
        ord: 0,
        did: 1,
        due: 5,
        revlog: <FxRevlog>[
          FxRevlog(c21a, type: 0, ease: 3, ivl: 1, factor: 2500),
          FxRevlog(c21reset, type: 4, ease: 0, ivl: 0, factor: 0),
        ],
      ),
      FxCard(id: 22, ord: 1, did: 1, queue: -1, due: 6),
    ],
  ),
  FxNote(
    id: ms(2026, 3, 3),
    guid: 'g3',
    mid: kBasic,
    fields: <String>['未来', 'future'],
    cards: <FxCard>[
      FxCard(
        id: 31,
        ord: 0,
        did: 1,
        type: 2,
        queue: 2,
        due: 3,
        ivl: 3,
        factor: 2500,
        revlog: <FxRevlog>[
          FxRevlog(nowMs + 86400000, type: 0, ease: 3, ivl: 3),
        ],
      ),
    ],
  ),
];

Uint8List legacyApkg(int nowMs, {bool fsrs = true}) =>
    zipOf(<String, List<int>>{
      'collection.anki21': buildLegacyCollection(
        crtSecs: crtSecs,
        conf: <String, Object?>{'rollover': 4, 'localOffset': 0, 'fsrs': fsrs},
        models: legacyModels(),
        decks: legacyDecks(),
        dconf: legacyDconf(),
        notes: fixtureNotes(nowMs),
      ),
      'media': utf8.encode(
        jsonEncode(<String, String>{
          '0': 'a.png',
          '1': '_font.woff',
          '2': 'unused.png',
        }),
      ),
      '0': <int>[1, 2, 3],
      '1': <int>[4, 5],
      '2': <int>[6],
    });

/// 旧行为（选项加入前）：全部导入排程与预设、合并笔记类型、从不覆盖已有内容。
const SrsAnkiImportOptions kFullOptions = SrsAnkiImportOptions(
  mergeNoteTypes: true,
  updateNotes: SrsImportUpdateCondition.never,
  updateNoteTypes: SrsImportUpdateCondition.never,
  withScheduling: true,
  withDeckConfigs: true,
);

/// 第一次校验预设参数时抛异常（模拟建牌组途中失败 / 被杀），之后正常。
class _FailFirstValidate extends FakeFsrsEngine {
  _FailFirstValidate();

  bool failed = false;

  @override
  String? validateParams(SrsAlgorithm a, List<double> p) {
    if (!failed) {
      failed = true;
      throw StateError('interrupted while mapping decks');
    }
    return null;
  }
}

/// 基础笔记类型多一个字段 `Notes`、多一条新笔记 g4（卡 41）的旧格式包：不合并笔记模板时落到确定性的副本类型上。
/// [also]：再改集合（例如给卡 41 补复习）。
Uint8List withExtraFieldApkg(int t, {void Function(Database db)? also}) {
  final Map<String, Object?> models = legacyModels();
  final Map<String, Object?> basic = models['$kBasic']! as Map<String, Object?>;
  (basic['flds']! as List<Object?>).add(<String, Object?>{
    'name': 'Notes',
    'ord': 2,
    'id': 444,
  });
  return customApkg(
    t,
    models: models,
    patch: (Database db) {
      db.execute('UPDATE notes SET flds = flds || ? WHERE mid = ?', <Object?>[
        '\x1fmemo',
        kBasic,
      ]);
      db.execute('INSERT INTO notes VALUES (?,?,?,?,?,?,?,?,?,?,?)', <Object?>[
        ms(2026, 3, 4),
        'g4',
        kBasic,
        0,
        0,
        '',
        '新\x1fnew\x1fm',
        '新',
        0,
        0,
        '',
      ]);
      db.execute(
        'INSERT INTO cards VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
        <Object?>[
          41,
          ms(2026, 3, 4),
          1,
          0,
          0,
          0,
          0,
          0,
          9,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          '',
        ],
      );
      also?.call(db);
    },
  );
}

/// 旧格式包：[models] 换笔记类型、[patch] 再改集合（例如笔记 mod / 字段）。
Uint8List customApkg(
  int nowMs, {
  Map<String, Object?>? models,
  void Function(Database db)? patch,
}) {
  Uint8List col = buildLegacyCollection(
    crtSecs: crtSecs,
    conf: <String, Object?>{'rollover': 4, 'localOffset': 0, 'fsrs': true},
    models: models ?? legacyModels(),
    decks: legacyDecks(),
    dconf: legacyDconf(),
    notes: fixtureNotes(nowMs),
  );
  if (patch != null) col = patchSqlite(col, patch);
  return zipOf(<String, List<int>>{
    'collection.anki21': col,
    'media': utf8.encode(
      jsonEncode(<String, String>{'0': 'a.png', '1': '_font.woff'}),
    ),
    '0': <int>[1, 2, 3],
    '1': <int>[4, 5],
  });
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  int t = ms(2026, 10, 14, 12);
  late SrsMemoryLocationStore dir;
  late List<String> stored;

  // 哈希由媒体 worker 算好交来（BUG-5927）：每个导入测试都顺带核对它确实是这份字节的 SHA-1。
  Future<String> storeMedia(String name, Uint8List bytes, String digest) async {
    expect(digest, sha1.convert(bytes).toString(), reason: name);
    stored.add(name);
    return 'h_$name';
  }

  setUp(() {
    t = ms(2026, 10, 14, 12);
    dir = SrsMemoryLocationStore();
    stored = <String>[];
  });

  Future<SrsImportReport> importInto(
    SrsDbStore s,
    Uint8List bytes, {
    SrsAnkiImportOptions options = kFullOptions,
  }) => importAnkiPackage(
    store: s,
    bytes: bytes,
    storeMedia: storeMedia,
    options: options,
    zstdDecompress: (Uint8List b) => null,
  );

  Future<void> syncAll(List<SrsDbStore> stores) =>
      srsSyncPeers(stores, dir, rounds: 3);

  String basicNt(String profile) => SrsKernelIds(profile).noteType(kBasic);
  String clozeNt(String profile) => SrsKernelIds(profile).noteType(kCloze);

  test(
    '① 导入：笔记 / 卡片 / 日志数正确，ID 按 SrsIds 规则；⑤ 遗忘卡写锚点为新卡；⑥ 开 RWKV 时 FSRS 预设的步长不带过来',
    () async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      final SrsImportReport rep = await importInto(s, legacyApkg(t));
      expect(rep.notesAdded, 3);
      expect(rep.cardsAdded, 5);
      expect(rep.latestFormat, isFalse);

      // 笔记类型 / 字段 / 模板身份。
      final String nt = basicNt(kProfile);
      final SrsNoteTypeView? v = await s.noteType(nt);
      expect(v, isNotNull);
      expect(v!.name, 'Basic (and reversed)');
      final String front = SrsIds.field(nt, 111);
      final String back = SrsIds.field(nt, 222);
      expect(v.fields.map((SrsFieldDef f) => f.id), <String>[front, back]);
      expect(v.fields.first.ankiNum, 111);
      final String t1 = SrsIds.template(nt, 333);
      final String t2 = SrsIds.templateByName(nt, 'Card 2');
      expect(v.templates.map((SrsTemplateDef x) => x.id), <String>[t1, t2]);
      expect(v.templates.first.front, '{{fld:$front}}<img src="h_a.png">');
      expect(v.css, contains('h__font.woff'));
      final SrsNoteTypeView? cv = await s.noteType(clozeNt(kProfile));
      expect(cv!.isCloze, isTrue);
      expect(cv.fields.first.id, SrsIds.fieldByName(clozeNt(kProfile), 'Text'));

      // 笔记：guid 原样，createdAt = 来源笔记 id，媒体引用改写。
      final String n1 = SrsKernelIds(kProfile).note('g1');
      final SrsNoteView? note = await s.note(n1);
      expect(note!.guid, 'g1');
      expect(note.createdAt, ms(2026, 2, 28));
      expect(note.field(front), '猫<img src="h_a.png">');
      expect(note.tags, <String>['animal', 'n5']);
      expect(stored.toSet(), <String>{'a.png', '_font.woff'});

      // 卡片 ID 与牌组：首选牌组 = 第一张卡的牌组，其它卡单独记。
      final SrsDeckTree tree = await s.deckTree();
      String deckNamed(String full) => tree.decks
          .firstWhere((SrsDeckView d) => tree.fullName(d.id) == full)
          .id;
      final String c11 = SrsIds.card(n1, t1, 0);
      final String c12 = SrsIds.card(n1, t2, 0);
      expect(
        (await s.cardsOfNote(n1)).map((SrsCardCacheRow c) => c.id).toSet(),
        <String>{c11, c12},
      );
      expect(note.deckId, deckNamed('Lang::JP'));
      expect((await s.cardRow(c11))!.deckId, deckNamed('Lang::JP'));
      expect((await s.cardRow(c12))!.deckId, deckNamed('Lang'));
      // Anki 旧格式 decks JSON 的 collapsed → 牌组折叠；没写的缺省展开。
      expect(tree[deckNamed('Lang')]!.collapsed, isTrue);
      expect(tree[deckNamed('Lang::JP')]!.collapsed, isFalse);

      // revlog 日志 + 锚点（Filtered 也导入，但不是评分类）。
      final SrsCardHistory h11 = await s.history(c11);
      expect(h11.all.map((SrsReviewLog l) => l.id).toSet(), <String>{
        SrsIds.importedRevlog(c11, r1),
        SrsIds.importedRevlog(c11, r2),
        SrsIds.importedRevlog(c11, r3),
        SrsIds.importedRevlog(c11, r4),
        SrsIds.importAnchor(c11, r3),
      });
      final SrsReviewLog filtered = h11.all.firstWhere(
        (SrsReviewLog l) => l.ankiRevlogId == r4,
      );
      expect(filtered.reviewType, SrsReviewType.filtered);
      expect(filtered.isRatingReview, isFalse);
      final SrsReviewLog anchor = h11.all.firstWhere(
        (SrsReviewLog l) => l.kind == SrsLogKind.importAnchor,
      );
      expect(anchor.hlc, srsImportAnchorHlc(r3));
      expect(anchor.result!.dueDay, crtDay + 70);
      expect(anchor.result!.lastReviewedAt, r3);
      expect(anchor.result!.memory!.stability, 12.5);
      expect(anchor.extra['memAlg'], 'fsrs6');
      final SrsCardCacheRow row11 = (await s.cardRow(c11))!;
      expect(row11.queue, SrsQueue.review.wire);
      expect(row11.dueDay, crtDay + 70);
      expect(h11.effectiveRatings, hasLength(3));

      // 新卡：没有历史 → 无日志无锚点。
      expect((await s.history(c12)).all, isEmpty);

      // ⑤ 遗忘过的卡：最后一条是 Manual 重置 → 写锚点，结果是新卡。
      final String n2 = SrsKernelIds(kProfile).note('g2');
      final String ct = cv.templates.single.id;
      final String c21 = SrsIds.card(n2, ct, 1);
      final String c22 = SrsIds.card(n2, ct, 2);
      final SrsCardHistory h21 = await s.history(c21);
      expect(h21.all, hasLength(3));
      final SrsReviewLog a21 = h21.all.firstWhere(
        (SrsReviewLog l) => l.kind == SrsLogKind.importAnchor,
      );
      expect(a21.id, SrsIds.importAnchor(c21, c21reset));
      expect(a21.result!.queue, SrsQueue.newCard);
      expect((await s.cardRow(c21))!.queue, SrsQueue.newCard.wire);
      expect((await s.cardRow(c22))!.suspended, isTrue);
      expect(rep.anchorsWritten, 2);
      expect(rep.reviewLogsImported, 6);

      // 未来时刻的卡：不导入排程，进报告。
      expect(rep.futureCards, <int>[31]);

      // ⑥ 开着「使用 RWKV」：FSRS 预设的步长不带过来（RWKV 不用步长），也就没有被截的步长可报（关 RWKV 时的
      // 截断见「只要牌组预设、关 RWKV」）；同一预设：父牌组 own、子牌组 inherit。
      expect(rep.truncatedSteps, isEmpty);
      final SrsDeckView jp = tree[deckNamed('Lang::JP')]!;
      final SrsDeckView lang = tree[deckNamed('Lang')]!;
      expect(jp.learnStepsSet, isFalse);
      expect(jp.relearnStepsSet, isFalse);
      expect(jp.learnStepsFor(SrsAlgorithm.rwkv), isEmpty);
      expect(jp.ownParams, isFalse);
      expect(jp.newPerDay, 15);
      expect(lang.ownParams, isTrue);
      // 带 FSRS 参数的预设也用默认的 RWKV；参数照样存下，切回 FSRS-6 时还在。
      expect(lang.algorithmWire, SrsAlgorithm.rwkv.wire);
      expect(lang.fsrs6!.params, fsrs6Params);
      expect(lang.desiredRetention, 0.85);
      expect(tree.paramsOwner(jp.id).id, lang.id);
      expect(jsonEncode(rep.toJson()), contains('JP preset'));
      // 报告列出改用 RWKV 的 FSRS 预设与它自己管参数的牌组（导入报告据此提供「继续用 FSRS」）。
      expect(rep.fsrsPresets, <String, SrsAlgorithm>{
        'JP preset': SrsAlgorithm.fsrs6,
      });
      expect(rep.fsrsDecks, <String, SrsAlgorithm>{
        lang.id: SrsAlgorithm.fsrs6,
      });
      expect(rep.defaultAlgorithmPresets, isEmpty);
    },
  );

  test('② 两台设备各导入同一个包，同步后不出重复', () async {
    final SrsDbStore a = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    final SrsDbStore b = await openTestStore(
      profileUid: kProfile,
      deviceId: 'b',
      now: () => t,
    );
    await importInto(a, legacyApkg(t));
    t += 1000;
    await importInto(b, legacyApkg(t - 1000));
    await syncAll(<SrsDbStore>[a, b]);
    for (final SrsDbStore s in <SrsDbStore>[a, b]) {
      expect(await s.listNotes(), hasLength(3));
      expect(await s.noteTypes(), hasLength(4)); // Lapis + Fushi 卡片 + 2
      final List<String> names = <String>[
        for (final SrsDeckSummary d in await s.deckSummaries()) d.fullName,
      ];
      expect(names, <String>['Default', 'Lang', 'Lang::JP']);
      expect(await s.notesPendingDecision(), isEmpty);
      expect(await s.syncConflicts(), isEmpty);
      final String n1 = SrsKernelIds(kProfile).note('g1');
      final String c11 = SrsIds.card(
        n1,
        SrsIds.template(basicNt(kProfile), 333),
        0,
      );
      expect((await s.history(c11)).all, hasLength(5));
    }
  });

  test('③ 重复导入不重复、不覆盖本地字段；「更新笔记：总是」才写新值', () async {
    final SrsDbStore s = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    await importInto(s, legacyApkg(t));
    final String n1 = SrsKernelIds(kProfile).note('g1');
    final String back = SrsIds.field(basicNt(kProfile), 222);
    await s.updateNote(n1, fieldsById: <String, String>{back: 'local edit'});
    final int logsBefore = (await s.exportAll())
        .whereType<SrsLogEvent>()
        .length;

    final SrsImportReport rep = await importInto(s, legacyApkg(t));
    expect(rep.notesAdded, 0);
    expect(rep.notesSkipped, 3);
    expect(await s.listNotes(), hasLength(3));
    expect((await s.note(n1))!.field(back), 'local edit');
    expect((await s.exportAll()).whereType<SrsLogEvent>().length, logsBefore);
    expect(await s.noteTypes(), hasLength(4));
    expect(await s.deckSummaries(), hasLength(3));

    final SrsImportReport upd = await importInto(
      s,
      legacyApkg(t),
      options: kFullOptions.copyWith(
        updateNotes: SrsImportUpdateCondition.always,
      ),
    );
    // 只有本机改过的那条内容不同；另两条内容一致，不写修改记录。
    expect(upd.notesUpdated, 1);
    expect(upd.notesSkipped, 2);
    expect((await s.note(n1))!.field(back), 'cat');
  });

  test('删牌组（保留卡片）+ 删笔记后再导入：笔记恢复、卡片回原牌组', () async {
    final SrsDbStore s = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    await importInto(s, legacyApkg(t));
    final List<SrsNoteCacheRow> imported = await s.listNotes();
    final List<String> noteIds = <String>[
      for (final SrsNoteCacheRow n in imported) n.id,
    ];
    final Map<String, String> deckOf = <String, String>{
      for (final SrsCardCacheRow c in await s.allCardRows())
        if (!c.hidden) c.id: c.deckId,
    };
    expect(deckOf, isNotEmpty);
    // 用户的路径：先把导入的牌组都删掉（保留卡片 → 卡移到默认牌组），再批量删笔记。
    final SrsDeckTree tree = await s.deckTree();
    String rootOf(String id) {
      String cur = id;
      for (String? p = tree.parentOf(cur); p != null; p = tree.parentOf(cur)) {
        cur = p;
      }
      return cur;
    }

    for (final String root in <String>{
      for (final String deck in deckOf.values)
        if (deck != s.defaultDeckId) rootOf(deck),
    }) {
      await s.deleteDeck(root);
    }
    expect(
      <String>{
        for (final SrsCardCacheRow c in await s.allCardRows())
          if (!c.hidden) c.deckId,
      },
      <String>{s.defaultDeckId},
    );
    await srsBatchDeleteNotes(s, noteIds);
    expect(await s.listNotes(), isEmpty);

    final SrsImportReport rep = await importInto(s, legacyApkg(t));
    expect(rep.notesAdded, 0);
    expect(rep.notesRestored, noteIds.length);
    expect(rep.notesSkipped, 0);
    expect(
      <String>[for (final SrsNoteCacheRow n in await s.listNotes()) n.id]
        ..sort(),
      List<String>.of(noteIds)..sort(),
    );
    for (final MapEntry<String, String> e in deckOf.entries) {
      final SrsCardCacheRow? row = await s.cardRow(e.key);
      expect(row, isNotNull);
      expect(row!.hidden, isFalse, reason: 'card ${e.key} still hidden');
      expect(row.deckId, e.value, reason: 'card ${e.key} not back in deck');
    }
    // 再导入一次：已经恢复的不再计入恢复。
    final SrsImportReport again = await importInto(s, legacyApkg(t));
    expect(again.notesRestored, 0);
    expect(again.notesSkipped, noteIds.length);
  });

  test('笔记类型 kind 不一致（普通 ↔ 填空）：不更新，笔记进冲突报告', () async {
    final SrsDbStore s = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    await importInto(s, legacyApkg(t));
    final Map<String, Object?> models = legacyModels();
    (models['$kBasic']! as Map<String, Object?>)['type'] = 1;
    final Uint8List bytes = zipOf(<String, List<int>>{
      'collection.anki2': buildLegacyCollection(
        crtSecs: crtSecs,
        conf: <String, Object?>{},
        models: models,
        decks: legacyDecks(),
        dconf: legacyDconf(),
        notes: fixtureNotes(t),
      ),
    });
    final SrsImportReport rep = await importInto(s, bytes);
    expect(
      rep.conflictNotes.map((SrsImportNoteIssue i) => i.guid).toSet(),
      <String>{'g1', 'g3'},
    );
    expect(
      rep.conflictNotes.first.reason,
      SrsImportIssueReason.noteTypeKindMismatch,
    );
    expect((await s.noteType(basicNt(kProfile)))!.isCloze, isFalse);
  });

  test('④ 往返：新建 + 复习 → 导出 → 回导同 profile：不重复、ID 不变、不写锚点', () async {
    final SrsDbStore s = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    final String noteId = await s.createNote(
      noteTypeId: s.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kProfile, 'Expression'): '食べる',
        srsLapisFieldId(kProfile, 'ExpressionReading'): 'たべる',
      },
    );
    final String cardId = (await s.cardsOfNote(noteId)).single.id;
    t += 60000;
    final SrsReviewLog review = await s.answer(cardId, 3);
    t += 86400000;
    final Map<String, String> fieldsBefore = (await s.note(noteId))!.fields;
    final SrsCardCacheRow before = (await s.cardRow(cardId))!;

    final Uint8List pkg = await exportAnkiPackage(store: s);

    // 导出的集合本身：笔记类型 id = ankiNum，revlog id = occurredAt。
    final SrsAnkiPackage p = SrsAnkiPackage.open(
      pkg,
      zstd: (Uint8List b) => null,
    );
    expect(fushiExtJsonOf(pkg)['format'], 'fushi-ext');
    expect(p.fushiExt!.usable, isTrue);
    final SrsAnkiCollection col = await SrsAnkiCollection.open(
      p.collectionBytes,
    );
    try {
      expect(
        col.noteTypes.keys.single,
        SrsIds.builtinNoteTypeAnkiNum(kSrsBuiltinLapisKey),
      );
      final List<Object?> rev = col.db
          .select('SELECT id FROM revlog')
          .map((Row r) => r['id'])
          .toList();
      expect(rev, <Object?>[review.occurredAt]);
      expect(
        col.db.select('SELECT guid FROM notes').single['guid'],
        (await s.note(noteId))!.guid,
      );
    } finally {
      await col.close();
    }

    final SrsImportReport rep = await importInto(s, pkg);
    expect(rep.notesAdded, 0);
    expect(rep.notesSkipped, 1);
    expect(rep.anchorsWritten, 0);
    expect(rep.reviewLogsImported, 0);
    expect(rep.revlogsVerifiedByExt, 1);
    expect(await s.listNotes(), hasLength(1));
    expect(await s.noteTypes(), hasLength(2));
    expect((await s.note(noteId))!.fields, fieldsBefore);
    expect((await s.cardsOfNote(noteId)).single.id, cardId);
    final SrsCardHistory h = await s.history(cardId);
    expect(h.all.map((SrsReviewLog l) => l.id), <String>[review.id]);
    final SrsCardCacheRow after = (await s.cardRow(cardId))!;
    expect(after.queue, before.queue);
    expect(after.dueAt, before.dueAt);

    // 另一个 profile：日志 ID 用 remappedLog 重映射，同样不写锚点。
    final SrsDbStore other = await openTestStore(
      profileUid: kProfile2,
      deviceId: 'b',
      now: () => t,
    );
    final SrsImportReport rep2 = await importInto(other, pkg);
    expect(rep2.notesAdded, 1);
    expect(rep2.anchorsWritten, 0);
    expect(rep2.fushiLogsRestored, 1);
    final String noteId2 = SrsKernelIds(
      kProfile2,
    ).note((await s.note(noteId))!.guid);
    final String cardId2 = (await other.cardsOfNote(noteId2)).single.id;
    expect((await other.note(noteId2))!.noteTypeId, other.lapisNoteTypeId);
    final SrsCardHistory h2 = await other.history(cardId2);
    expect(h2.all.single.id, SrsIds.remappedLog(cardId2, review.id));
    // 原 ID 随日志落库（BUG-5930）：内核别名层按 remappedLog(卡, 原 ID) 验这条 ID，不再每次收尾整表重算。
    expect(h2.all.single.extra[srsRemapOfKey], review.id);
    expect((await other.cardRow(cardId2))!.queue, before.queue);
  });

  test('回导的外来复习比本机复习早：不改本机当前排程，重导不变（第五波 规划 §6）', () async {
    final SrsDbStore a = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    final String noteId = await a.createNote(
      noteTypeId: a.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kProfile, 'Expression'): '走る',
      },
    );
    final String cardA = (await a.cardsOfNote(noteId)).single.id;
    final SrsDbStore b = await openTestStore(
      profileUid: kProfile2,
      deviceId: 'b',
      now: () => t,
    );
    await importInto(b, await exportAnkiPackage(store: a));
    final String noteB = SrsKernelIds(
      kProfile2,
    ).note((await a.note(noteId))!.guid);
    final String cardB = (await b.cardsOfNote(noteB)).single.id;
    // A 先复习（忘了），B 之后复习（很简单）。
    t += 60000;
    await a.answer(cardA, 1);
    t += 3600000;
    final SrsReviewLog mine = await b.answer(cardB, 4);
    final SrsCardCacheRow before = (await b.cardRow(cardB))!;
    // 一天后 B 回导 A 的导出包：A 那条更早的复习落到 B 的卡上，排在 B 的复习之前。
    t += 86400000;
    final Uint8List pkg = await exportAnkiPackage(store: a);
    final SrsImportReport rep = await importInto(b, pkg);
    expect(rep.fushiLogsRestored, 1);
    final SrsCardHistory h = await b.history(cardB);
    expect(h.all, hasLength(2));
    expect(h.effective.last.id, mine.id);
    final SrsCardCacheRow after = (await b.cardRow(cardB))!;
    // 最后一条有效日志仍是本机那条；外来那条排在它前面（reps 数到 2）。卡行的队列 / 到期日 / 间隔都取最后一条有效日志
    // 的结果，而那条结果是在「前面多了一条外来复习」的历史上重放出来的（设计 §4，与协议 3 同口径），所以到期日和间隔会
    // 变，不能拿导入前的值比——要比的是「卡行 = 本机那条日志重放后的结果」。复习队列的卡 dueAt 是 null（只有学习队列
    // 有），之前只比 dueAt 等于什么都没比。
    expect(h.all.first.id, isNot(mine.id));
    expect(after.lastLogId, before.lastLogId);
    expect(after.lastLogId, mine.id);
    expect(after.reps, 2);
    final Map<String, Object?> res = h.effective.last.result!.toJson();
    expect(
      (after.queue, after.dueDay, after.scheduledDays),
      (res['queue'], res['dueDay'], res['ivl']),
    );
    // 再导一次（更晚的导入时刻）：卡行逐列不变。
    t += 86400000;
    await importInto(b, pkg);
    final SrsCardCacheRow again = (await b.cardRow(cardB))!;
    expect(
      (
        again.queue,
        again.dueDay,
        again.dueAt,
        again.scheduledDays,
        again.reps,
        again.stability,
        again.lastLogId,
      ),
      (
        after.queue,
        after.dueDay,
        after.dueAt,
        after.scheduledDays,
        after.reps,
        after.stability,
        after.lastLogId,
      ),
    );
    expect((await b.history(cardB)).all, hasLength(2));
  });

  test(
    'fushi-ext 里发生时刻在未来的日志：整张卡记进 futureCards、不恢复（与 revlog 同口径，第五波复核）',
    () async {
      final SrsDbStore a = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      final String noteId = await a.createNote(
        noteTypeId: a.lapisNoteTypeId,
        fieldsById: <String, String>{
          srsLapisFieldId(kProfile, 'Expression'): '泳ぐ',
        },
      );
      final String cardA = (await a.cardsOfNote(noteId)).single.id;
      t += 60000;
      await a.answer(cardA, 3);
      final Uint8List exported = await exportAnkiPackage(store: a);
      final SrsAnkiPackage p = SrsAnkiPackage.open(
        exported,
        zstd: (Uint8List b) => null,
      );
      // 只改 fushi-ext 的日志时刻、不改 revlog：伪造包绕不过 revlog 那道未来守卫。
      final Map<String, Object?> ext = Map<String, Object?>.of(
        fushiExtJsonOf(exported),
      );
      final List<Object?> logs = List<Object?>.of(
        ext['logs']! as List<Object?>,
      );
      expect(logs, hasLength(1));
      logs[0] = Map<String, Object?>.of(
        (logs[0]! as Map<Object?, Object?>).cast<String, Object?>(),
      )..['at'] = t + 1000 * 86400000;
      ext['logs'] = logs;
      final Uint8List forged = zipOf(<String, List<int>>{
        'collection.anki21': p.collectionBytes,
        'media': utf8.encode('{}'),
        'fushi-ext': utf8.encode(jsonEncode(ext)),
      });
      final SrsDbStore b = await openTestStore(
        profileUid: kProfile2,
        deviceId: 'b',
        now: () => t,
      );
      final SrsImportReport rep = await importInto(b, forged);
      expect(rep.futureCards, <int>[SrsIds.ankiNumericId(cardA)]);
      expect(rep.fushiLogsRestored, 0);
    },
  );

  test('Anki 端在导出之后又复习：新 revlog 照常导入并写锚点', () async {
    final SrsDbStore s = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    final String noteId = await s.createNote(
      noteTypeId: s.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kProfile, 'Expression'): '見る',
      },
    );
    final String cardId = (await s.cardsOfNote(noteId)).single.id;
    await s.answer(cardId, 3);
    t += 86400000;
    final Uint8List pkg = await exportAnkiPackage(store: s);
    // 在导出的集合里追加一条 Anki 端复习，重新打包（保留 fushi-ext）。
    final SrsAnkiPackage p = SrsAnkiPackage.open(
      pkg,
      zstd: (Uint8List b) => null,
    );
    final int cid = SrsIds.ankiNumericId(cardId);
    final int ankiReview = t - 3600000;
    final Uint8List patched = patchSqlite(p.collectionBytes, (Database db) {
      db.execute('INSERT INTO revlog VALUES (?,?,?,?,?,?,?,?,?)', <Object?>[
        ankiReview,
        cid,
        -1,
        3,
        5,
        1,
        2500,
        4000,
        1,
      ]);
    });
    final Uint8List repacked = zipOf(<String, List<int>>{
      'collection.anki21': patched,
      'media': utf8.encode('{}'),
      'fushi-ext': utf8.encode(jsonEncode(fushiExtJsonOf(pkg))),
    });
    final SrsImportReport rep = await importInto(s, repacked);
    expect(rep.revlogsVerifiedByExt, 1);
    expect(rep.revlogsNotInExt, 1);
    expect(rep.reviewLogsImported, 1);
    expect(rep.anchorsWritten, 1);
    final SrsCardHistory h = await s.history(cardId);
    expect(h.lastEffective!.kind, SrsLogKind.importAnchor);
    expect(h.lastEffective!.occurredAt, ankiReview);
  });

  test('牌组折叠：新格式读 Deck.Common.study_collapsed；导出写回 collapsed，往返不丢', () async {
    final Uint8List collection = buildSqlite((Database db) {
      db.execute(legacySchema);
      db.execute(schema18Extra);
      db.execute(
        "INSERT INTO col VALUES (1,?,0,0,18,0,0,0,'','','','','')",
        <Object?>[crtSecs],
      );
      final Uint8List normal =
          (PbWriter()..message(1, PbWriter()..varint(1, 1))).toBytes();
      db.execute('INSERT INTO decks VALUES (1,?,0,0,?,?)', <Object?>[
        'Default',
        Uint8List(0),
        normal,
      ]);
      // study_collapsed = 1、browser_collapsed = 2（只认前者）。
      db.execute('INSERT INTO decks VALUES (78,?,0,0,?,?)', <Object?>[
        'Vocab',
        (PbWriter()..varint(1, 1)).toBytes(),
        normal,
      ]);
      db.execute('INSERT INTO decks VALUES (79,?,0,0,?,?)', <Object?>[
        'Other',
        (PbWriter()..varint(2, 1)).toBytes(),
        normal,
      ]);
    });
    final SrsAnkiCollection col = await SrsAnkiCollection.open(collection);
    try {
      expect(col.decks[78]!.collapsed, isTrue);
      expect(col.decks[79]!.collapsed, isFalse);
      expect(col.decks[1]!.collapsed, isFalse);
    } finally {
      await col.close();
    }

    // 往返：Fushi 里收起 → 导出 .apkg（decks JSON collapsed）→ 导入另一个 profile 仍收起。
    final SrsDbStore s = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    final String child = await s.ensureDeckPath('Book::Ch1');
    final String parent = (await s.deckTree()).parentOf(child)!;
    await s.createNote(
      noteTypeId: s.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kProfile, 'Expression'): '本',
      },
      deckId: child,
    );
    await s.setDeckCollapsed(parent, true);
    final Uint8List pkg = await exportAnkiPackage(store: s);
    final SrsAnkiPackage p = SrsAnkiPackage.open(
      pkg,
      zstd: (Uint8List b) => null,
    );
    final SrsAnkiCollection exported = await SrsAnkiCollection.open(
      p.collectionBytes,
    );
    try {
      final Map<String, bool> byName = <String, bool>{
        for (final SrsAnkiDeck d in exported.decks.values) d.name: d.collapsed,
      };
      expect(byName['Book'], isTrue);
      expect(byName['Book::Ch1'], isFalse);
    } finally {
      await exported.close();
    }
    final SrsDbStore other = await openTestStore(
      profileUid: kProfile2,
      deviceId: 'b',
      now: () => t,
    );
    await importInto(other, pkg);
    final SrsDeckTree tree = await other.deckTree();
    bool collapsedOf(String full) => tree.decks
        .firstWhere((SrsDeckView d) => tree.fullName(d.id) == full)
        .collapsed;
    expect(collapsedOf('Book'), isTrue);
    expect(collapsedOf('Book::Ch1'), isFalse);
  });

  test('protobuf 读取器：varint / string / float / packed / 嵌套 / 损坏', () {
    final Uint8List bytes = Uint8List.fromList(<int>[
      0x08, 0x96, 0x01, // 1: varint 150
      0x12, 0x02, 0x68, 0x69, // 2: "hi"
      0x1d, 0x00, 0x00, 0xc0, 0x3f, // 3: fixed32 1.5
      0x22, 0x08, 0x00, 0x00, 0x80, 0x3f, 0x00, 0x00, 0x20, 0x41, // 4: [1,10]
      0x52, 0x02, 0x08, 0x07, // 10: {1: 7}
      0x48, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01, // 9: -1
    ]);
    final SrsProtoMessage m = SrsProtoMessage.parse(bytes);
    expect(m.intOf(1), 150);
    expect(m.stringOf(2), 'hi');
    expect(m.floatOf(3), 1.5);
    expect(m.floatsOf(4), <double>[1, 10]);
    expect(m.messageOf(10).intOf(1), 7);
    expect(m.optInt(9), -1);
    expect(m.optInt(11), isNull);
    expect(m.has(10), isTrue);
    expect(
      () => SrsProtoMessage.parse(Uint8List.fromList(<int>[0x12, 0x05, 0x68])),
      throwsA(isA<SrsProtoFormatException>()),
    );
    expect(
      () => SrsProtoMessage.parse(Uint8List.fromList(<int>[0x0b])),
      throwsA(isA<SrsProtoFormatException>()),
    );
  });

  test('新格式的 zstd 段解不开（坏包）：明确报 corrupt', () async {
    final SrsDbStore s = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    final Uint8List bytes = zipOf(<String, List<int>>{
      'collection.anki21b': <int>[0x28, 0xB5, 0x2F, 0xFD, 0, 0, 0],
    });
    await expectLater(
      importInto(s, bytes),
      throwsA(
        isA<SrsImportException>().having(
          (SrsImportException e) => e.code,
          'code',
          SrsImportException.corrupt,
        ),
      ),
    );
  });

  test('⑦ 新格式（anki21b + protobuf 配置 + zstd 媒体）端到端', () async {
    // 只捕获库路径（String）：解码闭包会被送进后台 isolate，DynamicLibrary 不能跨 isolate，
    // 所以库在闭包里（isolate 内）按路径加载，不把已加载的 FushiFsrs 捕获进去。
    final String libraryPath = fushiFsrsPrebuiltPath();
    final Uint8List? probe = await pythonZstd(<int>[1, 2, 3]);
    if (probe == null) {
      markTestSkipped('new-format e2e skipped: python zstandard not found');
      return;
    }
    final Uint8List collection = buildSqlite((Database db) {
      db.execute(legacySchema);
      db.execute(schema18Extra);
      db.execute(
        "INSERT INTO col VALUES (1,?,0,0,18,0,0,0,'','','','','')",
        <Object?>[crtSecs],
      );
      void cfg(String k, Object v) => db.execute(
        'INSERT INTO config VALUES (?,0,0,?)',
        <Object?>[k, utf8.encode(jsonEncode(v))],
      );
      cfg('fsrs', true);
      cfg('rollover', 4);
      // 笔记类型：id 5000，original_id 4242（→ ankiNum 4242）。
      db.execute("INSERT INTO notetypes VALUES (5000,'Vocab',0,0,?)", <Object?>[
        (PbWriter()
              ..varint(1, 0)
              ..string(3, '.card{}')
              ..varint(10, 4242))
            .toBytes(),
      ]);
      db.execute("INSERT INTO fields VALUES (5000,0,'Word',?)", <Object?>[
        (PbWriter()..varint(9, 9001)).toBytes(),
      ]);
      db.execute("INSERT INTO fields VALUES (5000,1,'Meaning',?)", <Object?>[
        (PbWriter()..varint(9, 9002)).toBytes(),
      ]);
      db.execute(
        "INSERT INTO templates VALUES (5000,0,'Recognition',0,0,?)",
        <Object?>[
          (PbWriter()
                ..string(1, '{{Word}}<img src="pic.jpg">')
                ..string(2, '{{Meaning}}')
                ..varint(8, 7001))
              .toBytes(),
        ],
      );
      db.execute("INSERT INTO decks VALUES (1,'Default',0,0,x'',?)", <Object?>[
        (PbWriter()..message(1, PbWriter()..varint(1, 1))).toBytes(),
      ]);
      db.execute('INSERT INTO decks VALUES (77,?,0,0,x\'\',?)', <Object?>[
        'Vocab\x1fCore',
        (PbWriter()..message(1, PbWriter()..varint(1, 3))).toBytes(),
      ]);
      db.execute('INSERT INTO decks VALUES (78,?,0,0,x\'\',?)', <Object?>[
        'Vocab',
        (PbWriter()..message(1, PbWriter()..varint(1, 1))).toBytes(),
      ]);
      db.execute(
        "INSERT INTO deck_config VALUES (1,'Default',0,0,?)",
        <Object?>[
          (PbWriter()..packedFloats(1, <double>[1, 10])).toBytes(),
        ],
      );
      db.execute(
        "INSERT INTO deck_config VALUES (3,'Core preset',0,0,?)",
        <Object?>[
          (PbWriter()
                ..packedFloats(1, <double>[2, 20])
                ..packedFloats(2, <double>[15])
                ..packedFloats(6, fsrs6Params)
                ..varint(9, 30)
                ..float(37, 0.9)
                // rwkvReviewEnabled：RWKV 预设的步长照搬（开着「使用 RWKV」时非 RWKV 预设的步长不带过来，
                // 见 ① ⑥），这样新格式的步长解析（字段 1 / 2）仍有断言。
                ..varint(67, 1))
              .toBytes(),
        ],
      );
      insertNotes(db, <FxNote>[
        FxNote(
          id: ms(2026, 5, 1),
          guid: 'nf1',
          mid: 5000,
          fields: <String>['犬<img src="pic.jpg">', 'dog'],
          cards: <FxCard>[
            FxCard(
              id: 501,
              ord: 0,
              did: 77,
              type: 2,
              queue: 2,
              due: 200,
              ivl: 20,
              factor: 2300,
              reps: 4,
              revlog: <FxRevlog>[
                FxRevlog(ms(2026, 5, 2), type: 0, ease: 3, ivl: 1),
                FxRevlog(ms(2026, 5, 10), type: 1, ease: 3, ivl: 20),
              ],
            ),
          ],
        ),
      ]);
    });
    final PbWriter manifest = PbWriter()
      ..message(
        1,
        PbWriter()
          ..string(1, 'pic.jpg')
          ..varint(2, 3),
      );
    final Uint8List pkg = zipOf(<String, List<int>>{
      'collection.anki21b': (await pythonZstd(collection))!,
      'media': (await pythonZstd(manifest.toBytes()))!,
      '0': (await pythonZstd(<int>[9, 8, 7]))!,
    });

    final SrsDbStore s = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    final List<int> mediaBytes = <int>[];
    final SrsImportReport rep = await importAnkiPackage(
      store: s,
      bytes: pkg,
      options: kFullOptions,
      storeMedia: (String name, Uint8List b, String _) async {
        mediaBytes.addAll(b);
        return 'h_$name';
      },
      zstdDecompress: (Uint8List b) => FfiFsrsEngine.zstdDecompress(
        b,
        library: FushiFsrs.load(libraryPath: libraryPath),
      ),
    );
    expect(rep.latestFormat, isTrue);
    expect(rep.notesAdded, 1);
    expect(mediaBytes, <int>[9, 8, 7]);
    final String nt = SrsKernelIds(kProfile).noteType(4242);
    final SrsNoteTypeView v = (await s.noteType(nt))!;
    expect(v.fields.map((SrsFieldDef f) => f.id), <String>[
      SrsIds.field(nt, 9001),
      SrsIds.field(nt, 9002),
    ]);
    expect(v.css, '.card{}');
    final String tpl = SrsIds.template(nt, 7001);
    expect(v.templates.single.id, tpl);
    expect(
      v.templates.single.front,
      '{{fld:${SrsIds.field(nt, 9001)}}}<img src="h_pic.jpg">',
    );
    final String noteId = SrsKernelIds(kProfile).note('nf1');
    expect(
      (await s.note(noteId))!.field(SrsIds.field(nt, 9001)),
      '犬<img src="h_pic.jpg">',
    );
    final String cardId = SrsIds.card(noteId, tpl, 0);
    final SrsCardCacheRow row = (await s.cardRow(cardId))!;
    expect(row.dueDay, crtDay + 200);
    expect((await s.history(cardId)).all, hasLength(3));
    final SrsDeckTree tree = await s.deckTree();
    final SrsDeckView core = tree.decks.firstWhere(
      (SrsDeckView d) => tree.fullName(d.id) == 'Vocab::Core',
    );
    expect(row.deckId, core.id);
    expect(core.ownParams, isTrue);
    expect(core.learnSteps, <double>[2, 20]);
    expect(core.relearnSteps, <double>[15]);
    expect(core.newPerDay, 30);
    expect(core.algorithmWire, SrsAlgorithm.rwkv.wire);
    expect(core.desiredRetention, closeTo(0.9, 1e-6));
    expect(core.fsrs6!.params.first, closeTo(fsrs6Params.first, 1e-6));
  });

  group('导入选项（对齐 Anki ImportAnkiPackageOptions）', () {
    test('默认值与 Anki 相同；JSON 往返、缺项 / 坏值回落默认', () {
      const SrsAnkiImportOptions d = SrsAnkiImportOptions();
      expect(d.mergeNoteTypes, isFalse);
      expect(d.updateNotes, SrsImportUpdateCondition.ifNewer);
      expect(d.updateNoteTypes, SrsImportUpdateCondition.ifNewer);
      expect(d.withScheduling, isFalse);
      expect(d.withDeckConfigs, isFalse);
      expect(SrsAnkiImportOptions.fromJson(const <String, Object?>{}), d);
      expect(
        SrsAnkiImportOptions.fromJson(<String, Object?>{
          'updateNotes': 'bogus',
          'withScheduling': 'yes',
        }),
        d,
      );
      expect(
        SrsAnkiImportOptions.fromJson(kFullOptions.toJson()),
        kFullOptions,
      );
    });

    Future<SrsDbStore> seeded() async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      await importInto(s, legacyApkg(t));
      return s;
    }

    test('更新笔记：较新时按来源 mod 与本机最后修改比；总是 / 从不', () async {
      final String n1 = SrsKernelIds(kProfile).note('g1');
      final String back = SrsIds.field(basicNt(kProfile), 222);
      final int localEditAt = t + 60000;
      // 来源 g1 的背面改成 neko，mod 分别早于 / 晚于本机修改。
      Uint8List withMod(int modMs) => customApkg(
        t,
        patch: (Database db) => db.execute(
          "UPDATE notes SET mod = ?, flds = ? WHERE guid = 'g1'",
          <Object?>[modMs ~/ 1000, '猫<img src="a.png">\x1fneko'],
        ),
      );
      final Uint8List older = withMod(localEditAt - 30000);
      final Uint8List newer = withMod(localEditAt + 3600000);

      Future<String> run(Uint8List pkg, SrsImportUpdateCondition c) async {
        t = ms(2026, 10, 14, 12);
        final SrsDbStore s = await seeded();
        t = localEditAt;
        await s.updateNote(
          n1,
          fieldsById: <String, String>{back: 'local edit'},
        );
        t += 7200000;
        await importInto(
          s,
          pkg,
          options: kFullOptions.copyWith(updateNotes: c),
        );
        return (await s.note(n1))!.field(back);
      }

      expect(await run(older, SrsImportUpdateCondition.ifNewer), 'local edit');
      expect(await run(newer, SrsImportUpdateCondition.ifNewer), 'neko');
      expect(await run(older, SrsImportUpdateCondition.always), 'neko');
      expect(await run(newer, SrsImportUpdateCondition.never), 'local edit');
    });

    test('更新笔记时已有卡片：本机在来源卡片之后挪过牌组 / 暂停过的不改回（BUG-3554）', () async {
      final String n1 = SrsKernelIds(kProfile).note('g1');
      final String nt = basicNt(kProfile);
      final String c11 = SrsIds.card(n1, SrsIds.template(nt, 333), 0);
      final String c12 = SrsIds.card(
        n1,
        SrsIds.templateByName(nt, 'Card 2'),
        0,
      );
      final int localEditAt = t + 60000;
      // 笔记内容在来源里更新（较新），卡片的牌组 / 暂停状态没变；卡片 mod 早于 / 晚于本机改动。
      Uint8List withCardMod(int cardModMs) => customApkg(
        t,
        patch: (Database db) {
          db.execute(
            "UPDATE notes SET mod = ?, flds = ? WHERE guid = 'g1'",
            <Object?>[
              (localEditAt + 3600000) ~/ 1000,
              '猫<img src="a.png">\x1fneko',
            ],
          );
          db.execute('UPDATE cards SET mod = ? WHERE id IN (11, 12)', <Object?>[
            cardModMs ~/ 1000,
          ]);
        },
      );

      Future<(String, bool)> run(int cardModMs) async {
        t = ms(2026, 10, 14, 12);
        final SrsDbStore s = await seeded();
        t = localEditAt;
        await s.moveCard(c11, s.defaultDeckId);
        await s.setSuspended(c12, true);
        t += 7200000;
        await importInto(
          s,
          withCardMod(cardModMs),
          options: kFullOptions.copyWith(
            updateNotes: SrsImportUpdateCondition.ifNewer,
          ),
        );
        return (
          (await s.cardRow(c11))!.deckId,
          (await s.cardRow(c12))!.suspended,
        );
      }

      final String jp = srsImportedDeckId(kProfile, 'Lang::JP');
      final (String deckOld, bool suspOld) = await run(localEditAt - 30000);
      expect(deckOld, isNot(jp), reason: '本机挪牌组比来源卡片新：不改回');
      expect(suspOld, isTrue, reason: '本机暂停比来源卡片新：不取消暂停');
      final (String deckNew, bool suspNew) = await run(localEditAt + 3600000);
      // 已有卡的牌组不随重导改动（同 Anki，BUG-5274）：来源卡片更新也留在本机挪去的牌组。
      expect(deckNew, isNot(jp), reason: '已有卡不随重导换牌组');
      expect(suspNew, isFalse, reason: '暂停：来源卡片更新，按来源');
    });

    test('重导新版包：牌组改过名 / 挪过父牌组时已有卡留在原牌组，删掉新建的同源牌组不删笔记（BUG-5274）', () async {
      final SrsKernelIds ids = SrsKernelIds(kProfile);
      final String nt = basicNt(kProfile);
      final String n1 = ids.note('g1');
      final String c11 = SrsIds.card(n1, SrsIds.template(nt, 333), 0);
      final String c12 = SrsIds.card(
        n1,
        SrsIds.templateByName(nt, 'Card 2'),
        0,
      );
      final String lang = srsImportedDeckId(kProfile, 'Lang');
      final String jp = srsImportedDeckId(kProfile, 'Lang::JP');

      Future<void> run(
        String label,
        Future<void> Function(SrsDbStore s) localChange,
      ) async {
        t = ms(2026, 10, 14, 12);
        final SrsDbStore s = await seeded();
        expect((await s.cardRow(c11))!.deckId, jp, reason: label);
        expect((await s.cardRow(c12))!.deckId, lang, reason: label);
        t += 60000;
        await localChange(s);
        t += 3600000;
        // 新版包：笔记内容与卡片都比本机新（最坏情形：卡片 mod 晚于本机任何改动）。
        final int newer = (t + 3600000) ~/ 1000;
        final SrsImportReport rep = await importInto(
          s,
          customApkg(
            t,
            patch: (Database db) {
              db.execute(
                "UPDATE notes SET mod = ?, flds = ? WHERE guid = 'g1'",
                <Object?>[newer, '猫<img src="a.png">neko'],
              );
              db.execute('UPDATE cards SET mod = ?', <Object?>[newer]);
            },
          ),
          options: kFullOptions.copyWith(
            updateNotes: SrsImportUpdateCondition.ifNewer,
          ),
        );
        expect(rep.notesUpdated, greaterThan(0), reason: label);
        expect(rep.cardsKeptInDeck, 2, reason: label);
        expect(
          jsonEncode(rep.toJson()),
          contains('"cardsKeptInDeck":2'),
          reason: label,
        );
        expect((await s.note(n1))!.field(SrsIds.field(nt, 222)), 'neko');
        expect((await s.cardRow(c11))!.deckId, jp, reason: '$label：卡留在原牌组');
        expect((await s.cardRow(c12))!.deckId, lang, reason: '$label：卡留在原牌组');

        // 认不出原牌组，另建了同源的新顶层「Lang」：用户当它是重复牌组连卡删掉。
        final SrsDeckTree tree = await s.deckTree();
        final List<String> dup = <String>[
          for (final SrsDeckView d in tree.decks)
            if (tree.parentOf(d.id) == null && d.name == 'Lang' && d.id != lang)
              d.id,
        ];
        expect(dup, hasLength(1), reason: '$label：另建了同源牌组');
        final List<String> gone = await s.deleteDeck(
          dup.single,
          deleteCards: true,
        );
        expect(gone, isEmpty, reason: '$label：删新牌组不连带删旧牌组的笔记');
        expect((await s.note(n1))!.deletedAt, isNull, reason: label);
        final SrsCardCacheRow r11 = (await s.cardRow(c11))!;
        expect(r11.deckId, jp, reason: label);
        expect(r11.hidden, isFalse, reason: label);
        expect((await s.cardRow(c12))!.deckId, lang, reason: label);
      }

      await run('改名', (SrsDbStore s) async {
        await s.editFields(SrsEntityKind.deck, lang, <String, Object?>{
          SrsFieldKeys.name: '蛋卷',
        });
      });
      await run('挪到自建父牌组下', (SrsDbStore s) async {
        final String parent = await s.createDeck('01正在背');
        expect(await s.moveDeck(lang, parent), SrsDeckMoveResult.moved);
      });
    });

    test('更新笔记模板：较新时按来源 mod 比；总是 / 从不', () async {
      final String nt = basicNt(kProfile);
      final String tpl = SrsIds.template(nt, 333);
      Uint8List withMod(int modMs) {
        final Map<String, Object?> models = legacyModels();
        final Map<String, Object?> basic =
            models['$kBasic']! as Map<String, Object?>;
        basic['mod'] = modMs ~/ 1000;
        basic['css'] = '.new{}';
        ((basic['tmpls']! as List<Object?>).first!
                as Map<String, Object?>)['qfmt'] =
            'NEW {{Front}}';
        return customApkg(t, models: models);
      }

      Future<SrsNoteTypeView> run(
        int Function(int importedAt) modOf,
        SrsImportUpdateCondition c,
      ) async {
        t = ms(2026, 10, 14, 12);
        final SrsDbStore s = await seeded();
        final int importedAt = t;
        t += 3600000;
        await importInto(
          s,
          withMod(modOf(importedAt)),
          options: kFullOptions.copyWith(updateNoteTypes: c),
        );
        return (await s.noteType(nt))!;
      }

      int older(int at) => at - 86400000;
      int newer(int at) => at + 1800000;

      SrsTemplateDef card1(SrsNoteTypeView v) =>
          v.templates.firstWhere((SrsTemplateDef x) => x.id == tpl);
      final SrsNoteTypeView a = await run(
        older,
        SrsImportUpdateCondition.ifNewer,
      );
      expect(card1(a).front, isNot(startsWith('NEW')));
      expect(a.css, isNot('.new{}'));
      final SrsNoteTypeView b = await run(
        newer,
        SrsImportUpdateCondition.ifNewer,
      );
      expect(card1(b).front, startsWith('NEW'));
      expect(b.css, '.new{}');
      final SrsNoteTypeView c = await run(
        older,
        SrsImportUpdateCondition.always,
      );
      expect(card1(c).front, startsWith('NEW'));
      final SrsNoteTypeView d = await run(
        newer,
        SrsImportUpdateCondition.never,
      );
      expect(card1(d).front, isNot(startsWith('NEW')));
    });

    test('合并笔记模板：开 = 并进本机那一个；关 = 结构不同另建确定性副本，已有笔记记冲突', () async {
      final String nt = basicNt(kProfile);
      final String g1 = SrsKernelIds(kProfile).note('g1');
      final String g4 = SrsKernelIds(kProfile).note('g4');

      // 合并。
      final SrsDbStore m = await seeded();
      final SrsImportReport mr = await importInto(
        m,
        withExtraFieldApkg(t),
        options: kFullOptions.copyWith(mergeNoteTypes: true),
      );
      expect(mr.noteTypesDuplicated, isEmpty);
      expect((await m.noteType(nt))!.fields, hasLength(3));
      expect((await m.note(g4))!.noteTypeId, nt);
      expect(await m.noteTypes(), hasLength(4));

      // 不合并。
      final SrsDbStore s = await seeded();
      final SrsImportReport r = await importInto(
        s,
        withExtraFieldApkg(t),
        options: kFullOptions.copyWith(mergeNoteTypes: false),
      );
      expect(r.noteTypesDuplicated, <String>['Basic (and reversed)']);
      expect((await s.noteType(nt))!.fields, hasLength(2));
      final String dup = (await s.note(g4))!.noteTypeId;
      expect(dup, isNot(nt));
      expect((await s.noteType(dup))!.fields, hasLength(3));
      expect((await s.noteType(dup))!.name, 'Basic (and reversed)');
      expect((await s.note(g1))!.noteTypeId, nt);
      expect(
        r.conflictNotes
            .where(
              (SrsImportNoteIssue i) =>
                  i.reason == SrsImportIssueReason.noteTypeChanged,
            )
            .map((SrsImportNoteIssue i) => i.guid)
            .toSet(),
        <String>{'g1', 'g3'},
      );
      expect(await s.noteTypes(), hasLength(5));
      // 同一份包再导入：回到同一个副本，不再新建。
      final SrsImportReport again = await importInto(
        s,
        withExtraFieldApkg(t),
        options: kFullOptions.copyWith(mergeNoteTypes: false),
      );
      expect(again.noteTypesDuplicated, isEmpty);
      expect(await s.noteTypes(), hasLength(5));
      // 结构相同的包（原包）不合并时照常进本机那一个。
      final SrsImportReport same = await importInto(
        s,
        legacyApkg(t),
        options: kFullOptions.copyWith(mergeNoteTypes: false),
      );
      expect(same.noteTypesDuplicated, isEmpty);
      expect(same.conflictNotes, isEmpty);

      // 两台设备不合并导入同一个包：副本 ID 相同（铁律 C）。
      final SrsDbStore other = await openTestStore(
        profileUid: kProfile,
        deviceId: 'b',
        now: () => t,
      );
      await importInto(other, legacyApkg(t));
      await importInto(
        other,
        withExtraFieldApkg(t),
        options: kFullOptions.copyWith(mergeNoteTypes: false),
      );
      expect((await other.note(g4))!.noteTypeId, dup);
    });

    test(
      '同库另一份 profile 已有同 guid、另一个笔记类型的笔记：落到副本类型的那条记冲突，不算已添加，复习也不落（BUG-5005 复核）',
      () async {
        final int revId = t - 2 * 86400000;
        final int due = (t ~/ 1000 - crtSecs) ~/ 86400 + 1;
        Uint8List pkg() => withExtraFieldApkg(
          t,
          also: (Database db) {
            db.execute(
              'UPDATE cards SET type = 2, queue = 2, due = ?, ivl = 3, '
              'factor = 2500, reps = 1 WHERE id = 41',
              <Object?>[due],
            );
            db.execute(
              'INSERT INTO revlog VALUES (?,?,?,?,?,?,?,?,?)',
              <Object?>[revId, 41, -1, 3, 3, 0, 2500, 4000, 0],
            );
          },
        );
        final SrsStorage lib = await openTestSrsStorage();
        final SrsDbStore p1 = await openTestStore(
          profileUid: kProfile,
          deviceId: 'a',
          now: () => t,
          storage: lib,
        );
        final SrsDbStore p2 = await openTestStore(
          profileUid: kProfile2,
          deviceId: 'a',
          now: () => t,
          storage: lib,
        );
        final String g4 = SrsKernelIds(kProfile).note('g4');
        // P1：全新导入，g4 在基础笔记类型上，复习照常落。
        await importInto(p1, pkg());
        expect((await p1.note(g4))!.noteTypeId, basicNt(kProfile));
        expect(await p1.ankiImportedLogsAt(<int>[revId]), hasLength(1));

        // P2：本机的基础笔记类型是原包的两个字段，不合并时 g4 落到副本类型——与 P1 的 g4 同号、笔记类型不同。
        await importInto(p2, legacyApkg(t));
        final SrsImportReport r = await importInto(
          p2,
          pkg(),
          options: kFullOptions.copyWith(mergeNoteTypes: false),
        );
        expect(r.noteTypesDuplicated, <String>['Basic (and reversed)']);
        expect(
          <(String, String)>[
            for (final SrsImportNoteIssue i in r.conflictNotes)
              if (i.reason == SrsImportIssueReason.otherProfileNoteType)
                (i.guid, i.noteType),
          ],
          <(String, String)>[('g4', 'Basic (and reversed)')],
        );
        expect(r.notesAdded, 0);
        expect(r.cardsAdded, 0);
        // 对照：只有 P2 一份 profile 的库里同样两步，g4 照常加上、它的那条复习计入报告。被拒时报告少的正是这一条。
        final SrsDbStore solo = await openTestStore(
          profileUid: kProfile2,
          deviceId: 'b',
          now: () => t,
        );
        await importInto(solo, legacyApkg(t));
        final SrsImportReport control = await importInto(
          solo,
          pkg(),
          options: kFullOptions.copyWith(mergeNoteTypes: false),
        );
        expect(control.notesAdded, 1);
        expect(
          control.conflictNotes.map((SrsImportNoteIssue i) => i.reason),
          isNot(contains(SrsImportIssueReason.otherProfileNoteType)),
        );
        expect(await solo.ankiImportedLogsAt(<int>[revId]), hasLength(1));
        expect(r.reviewLogsImported, control.reviewLogsImported - 1);
        expect(r.cardsResetToNew, control.cardsResetToNew);
        expect(await p2.note(g4), isNull);
        expect(
          await p2.ankiImportedLogsAt(<int>[revId]),
          isEmpty,
          reason: '被拒的笔记的复习不能悬空落进 P2（会进统计与日历）',
        );
        // P1 的 g4 不受影响。
        expect((await p1.note(g4))!.noteTypeId, basicNt(kProfile));

        // 合法场景：合并笔记模板时 g4 进基础笔记类型，与 P1 是同一份内容，照常导入（并入后合成一份）。
        final SrsImportReport merged = await importInto(
          p2,
          pkg(),
          options: kFullOptions.copyWith(mergeNoteTypes: true),
        );
        expect(merged.notesAdded, 1);
        expect(merged.conflictNotes, isEmpty);
        expect((await p2.note(g4))!.noteTypeId, basicNt(kProfile2));
        expect(await p2.ankiImportedLogsAt(<int>[revId]), hasLength(1));
      },
    );

    group('被拒的笔记整份不计、卡片修改不落（BUG-5005 第二轮复核）', () {
      final String g4 = SrsKernelIds(kProfile).note('g4');

      /// 同上一条的场景（P1 先导入、P2 不合并笔记模板时 g4 落到副本类型被拒），[also] 给卡 41 造状态，[ext] 附 fushi-ext。
      /// 断言 P2 的报告与「包里没有 g4」的单 profile 对照逐项相同、只多 g4 这一条冲突；返回 (P2, P2 的报告, 带 g4 的
      /// 单 profile 对照库, 它的报告)——对照报告减 P2 报告就是 g4 本该贡献、被拒后不计的那一份。
      Future<(SrsDbStore, SrsImportReport, SrsDbStore, SrsImportReport)>
      rejectedG4({
        required void Function(Database db) also,
        Map<String, Object?>? ext,
      }) async {
        Uint8List pack(Uint8List apkg) {
          if (ext == null) return apkg;
          return zipOf(<String, List<int>>{
            'collection.anki21': SrsAnkiPackage.open(
              apkg,
              zstd: (Uint8List b) => null,
            ).collectionBytes,
            'media': utf8.encode(
              jsonEncode(<String, String>{'0': 'a.png', '1': '_font.woff'}),
            ),
            '0': <int>[1, 2, 3],
            '1': <int>[4, 5],
            'fushi-ext': utf8.encode(jsonEncode(ext)),
          });
        }

        final Uint8List withG4 = pack(withExtraFieldApkg(t, also: also));
        final Uint8List noG4 = pack(
          withExtraFieldApkg(
            t,
            also: (Database db) {
              db.execute("DELETE FROM notes WHERE guid = 'g4'");
              db.execute('DELETE FROM cards WHERE id = 41');
            },
          ),
        );
        final SrsAnkiImportOptions keepTypes = kFullOptions.copyWith(
          mergeNoteTypes: false,
        );
        final SrsStorage lib = await openTestSrsStorage();
        final SrsDbStore p1 = await openTestStore(
          profileUid: kProfile,
          deviceId: 'a',
          now: () => t,
          storage: lib,
        );
        final SrsDbStore p2 = await openTestStore(
          profileUid: kProfile2,
          deviceId: 'a',
          now: () => t,
          storage: lib,
        );
        await importInto(p1, withG4);
        await importInto(p2, legacyApkg(t));
        final SrsImportReport r = await importInto(
          p2,
          withG4,
          options: keepTypes,
        );
        expect(await p2.note(g4), isNull);

        Future<(SrsDbStore, SrsImportReport)> solo(Uint8List pkg) async {
          final SrsDbStore s = await openTestStore(
            profileUid: kProfile2,
            deviceId: 'b',
            now: () => t,
          );
          await importInto(s, legacyApkg(t));
          return (s, await importInto(s, pkg, options: keepTypes));
        }

        final (SrsDbStore _, SrsImportReport none) = await solo(noG4);
        Map<String, Object?> counts(SrsImportReport x) =>
            x.toJson()..remove('conflictNotes');
        expect(
          counts(r),
          counts(none),
          reason: '被拒的笔记对报告的每一项计数都不该有贡献（= 包里没有它）',
        );
        Set<(String, String)> issues(SrsImportReport x) => <(String, String)>{
          for (final SrsImportNoteIssue i in x.conflictNotes)
            (i.guid, i.reason),
        };
        expect(issues(r), <(String, String)>{
          ...issues(none),
          ('g4', SrsImportIssueReason.otherProfileNoteType),
        });
        expect(r.conflictNotes, hasLength(none.conflictNotes.length + 1));

        final (SrsDbStore controlStore, SrsImportReport control) = await solo(
          withG4,
        );
        expect(control.notesAdded, 1);
        return (p2, r, controlStore, control);
      }

      test('fushi-ext 恢复数、校验数、包外 revlog、锚点、日志数都不计', () async {
        final int revA = t - 3 * 86400000;
        final int revB = t - 86400000;
        final int due = (t ~/ 1000 - crtSecs) ~/ 86400 + 3;
        final SrsReviewLog extLog = SrsReviewLog(
          id: 'ext-41',
          profileUid: '01928c3e-0000-7000-8000-0000000000ff',
          cardId: 'src-41',
          kind: SrsLogKind.review,
          rating: 3,
          hlc: Hlc(revA, 0, 'x'),
          occurredAt: revA,
          timeSource: SrsTimeSource.wall,
          origin: SrsLogOrigin.fushi,
          reviewType: SrsReviewType.learn,
          durationMs: 4000,
          result: const SrsScheduleResult(
            queue: SrsQueue.review,
            scheduledDays: 1,
          ),
        );
        final (
          _,
          SrsImportReport r,
          _,
          SrsImportReport control,
        ) = await rejectedG4(
          also: (Database db) {
            db.execute(
              'UPDATE cards SET type = 2, queue = 2, due = ?, ivl = 3, '
              'factor = 2500, reps = 2 WHERE id = 41',
              <Object?>[due],
            );
            db.execute(
              'INSERT INTO revlog VALUES (?,?,?,?,?,?,?,?,?)',
              <Object?>[revA, 41, -1, 3, 1, 0, 2500, 4000, 0],
            );
            db.execute(
              'INSERT INTO revlog VALUES (?,?,?,?,?,?,?,?,?)',
              <Object?>[revB, 41, -1, 3, 3, 1, 2500, 4000, 1],
            );
          },
          ext: <String, Object?>{
            'format': srsFushiExtFormat,
            'version': srsFushiExtVersion,
            'profileUid': '01928c3e-0000-7000-8000-0000000000ff',
            'logCards': <String, Object?>{'ext-41': 41},
            'logs': <Object?>[extLog.toJson()],
            'revlogIds': <String, Object?>{'ext-41': revA},
          },
        );
        // 对照里 g4 确实贡献了这些计数：ext 日志恢复 1 条、对上 1 条 revlog、包外 1 条 revlog 照常导入、写 1 个锚点。
        expect(control.fushiLogsRestored - r.fushiLogsRestored, 1);
        expect(control.revlogsVerifiedByExt - r.revlogsVerifiedByExt, 1);
        expect(control.revlogsNotInExt - r.revlogsNotInExt, 1);
        expect(control.reviewLogsImported - r.reviewLogsImported, 1);
        expect(control.anchorsWritten - r.anchorsWritten, 1);
      });

      test('发生时刻在未来的卡不记进 futureCards', () async {
        final int future = t + 30 * 86400000;
        final (
          _,
          SrsImportReport r,
          _,
          SrsImportReport control,
        ) = await rejectedG4(
          also: (Database db) {
            db.execute(
              'UPDATE cards SET type = 2, queue = 2, ivl = 3, '
              'factor = 2500, reps = 1 WHERE id = 41',
            );
            db.execute(
              'INSERT INTO revlog VALUES (?,?,?,?,?,?,?,?,?)',
              <Object?>[future, 41, -1, 3, 3, 0, 2500, 4000, 0],
            );
          },
        );
        expect(control.futureCards, contains(41));
        expect(r.futureCards, isNot(contains(41)));
      });

      test('卡片级修改（新卡位置、暂停）不落成悬空修改；合法导入照常写', () async {
        final (SrsDbStore p2, _, SrsDbStore controlStore, _) = await rejectedG4(
          also: (Database db) {
            db.execute('UPDATE cards SET queue = -1, due = 77 WHERE id = 41');
          },
        );
        Future<List<String>> cardsOfDup(SrsDbStore s) async {
          final SrsNoteTypeView dup = (await s.noteTypes())
              .where(
                (SrsNoteTypeView v) =>
                    v.name == 'Basic (and reversed)' && v.fields.length == 3,
              )
              .single;
          return <String>[
            for (final SrsTemplateDef tpl in dup.templates)
              SrsIds.card(g4, tpl.id, 0),
          ];
        }

        // 对照：单 profile 里 g4 照常导入，它的卡带着来源的新卡位置与暂停。
        final List<String> controlCards = await cardsOfDup(controlStore);
        final List<SrsEntityEdits> written = <SrsEntityEdits>[
          for (final String c in controlCards)
            await controlStore.entityEdits(SrsEntityKind.card, c),
        ];
        expect(
          written.map(
            (SrsEntityEdits e) => e.value(SrsFieldKeys.cardNewPosition),
          ),
          contains(77),
        );
        expect(
          written.map((SrsEntityEdits e) => e.value(SrsFieldKeys.suspended)),
          contains(true),
        );
        // P2：g4 被拒，同样那几张卡（副本类型是确定性的，两边同号）一条修改都没有。
        final List<String> p2Cards = await cardsOfDup(p2);
        expect(p2Cards, controlCards);
        for (final String c in p2Cards) {
          expect(
            (await p2.entityEdits(SrsEntityKind.card, c)).keys,
            isEmpty,
            reason: '被拒笔记的卡 $c 不能留下悬空的卡片修改',
          );
        }
      });
    });

    test('来源换了笔记类型（Anki「更改笔记类型」）：本机仍在的记冲突；本机删掉后再导入按新类型恢复（BUG-3890）', () async {
      const int kKiku = 1700000000003;
      // 同一批 guid 在来源里改挂到另一个笔记类型（Anki 改类型不换 guid）。
      Uint8List retyped() {
        final Map<String, Object?> models = legacyModels();
        models['$kKiku'] = <String, Object?>{
          'id': kKiku,
          'name': 'Kiku',
          'type': 0,
          'css': '',
          'flds': <Object?>[
            <String, Object?>{'name': 'Expression', 'ord': 0, 'id': 555},
            <String, Object?>{'name': 'Meaning', 'ord': 1, 'id': 666},
          ],
          'tmpls': <Object?>[
            <String, Object?>{
              'name': 'Mining',
              'ord': 0,
              'qfmt': '{{Expression}}',
              'afmt': '{{FrontSide}}<hr id=answer>{{Meaning}}',
              'id': 777,
            },
          ],
        };
        return customApkg(
          t,
          models: models,
          patch: (Database db) {
            db.execute('UPDATE notes SET mid = ? WHERE mid = ?', <Object?>[
              kKiku,
              kBasic,
            ]);
            // Kiku 只有一个模板：原来第二张卡在 Anki 改类型时被删掉。
            db.execute(
              'DELETE FROM cards WHERE ord = 1 AND nid IN '
              '(SELECT id FROM notes WHERE mid = $kKiku)',
            );
          },
        );
      }

      final String kiku = SrsKernelIds(kProfile).noteType(kKiku);
      final String g1 = SrsKernelIds(kProfile).note('g1');
      final String g3 = SrsKernelIds(kProfile).note('g3');
      final SrsDbStore s = await seeded();

      // 本机笔记还在：与 Anki 相同，不擅自换类型，记冲突且报告带笔记类型名。
      final SrsImportReport live = await importInto(s, retyped());
      expect(
        <(String, String, String)>{
          for (final SrsImportNoteIssue i in live.conflictNotes)
            (i.guid, i.noteType, i.reason),
        },
        <(String, String, String)>{
          ('g1', 'Kiku', SrsImportIssueReason.noteTypeChanged),
          ('g3', 'Kiku', SrsImportIssueReason.noteTypeChanged),
        },
      );
      expect((await s.note(g1))!.noteTypeId, basicNt(kProfile));

      // 用户在 Fushi 里删掉这批笔记再导入：按来源的新类型恢复，卡片可见。
      await srsBatchDeleteNotes(s, <String>[g1, g3]);
      final SrsImportReport rep = await importInto(s, retyped());
      expect(rep.conflictNotes, isEmpty);
      expect(rep.notesRestored, 2);
      for (final String id in <String>[g1, g3]) {
        final SrsNoteView n = (await s.note(id))!;
        expect(n.deletedAt, isNull);
        expect(n.noteTypeId, kiku);
        expect(
          <String>[
            for (final SrsCardCacheRow c in await s.allCardRows())
              if (c.noteId == id && !c.hidden) c.templateId,
          ],
          <String>[SrsIds.template(kiku, 777)],
          reason: 'note $id should show exactly its Kiku card',
        );
      }
      expect((await s.note(g3))!.field(SrsIds.field(kiku, 666)), 'future');
      expect(<String>[
        for (final SrsNoteCacheRow n in await s.listNotes()) n.id,
      ], containsAll(<String>[g1, g3]));

      // 再导入一次：已恢复，不再计入恢复、也不再冲突。
      final SrsImportReport again = await importInto(s, retyped());
      expect(again.conflictNotes, isEmpty);
      expect(again.notesRestored, 0);
    });

    test('不含排程：全部作为新卡、无复习日志、无锚点、不暂停、去掉 leech 标签', () async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      final SrsImportReport rep = await importInto(
        s,
        customApkg(
          t,
          patch: (Database db) => db.execute(
            "UPDATE notes SET tags = ' animal leech Marked n5 ' WHERE guid = 'g1'",
          ),
        ),
        options: const SrsAnkiImportOptions(withDeckConfigs: true),
      );
      expect(rep.notesAdded, 3);
      expect(rep.cardsAdded, 5);
      expect((await s.exportAll()).whereType<SrsLogEvent>(), isEmpty);
      expect(rep.reviewLogsImported, 0);
      expect(rep.anchorsWritten, 0);
      expect(rep.futureCards, isEmpty);
      // 11（复习卡）、22（暂停）、31（复习卡）。
      expect(rep.cardsResetToNew, 3);
      expect(rep.reviewLogsSkipped, 7);
      for (final SrsNoteCacheRow n in await s.listNotes()) {
        for (final SrsCardCacheRow c in await s.cardsOfNote(n.id)) {
          expect(c.queue, SrsQueue.newCard.wire);
          expect(c.suspended, isFalse);
        }
      }
      expect((await s.note(SrsKernelIds(kProfile).note('g1')))!.tags, <String>[
        'animal',
        'n5',
      ]);
      expect(jsonEncode(rep.toJson()), contains('"cardsResetToNew":3'));
    });

    test('不含牌组预设也不含 FSRS 参数：新建牌组用本机默认设置', () async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      final SrsImportReport rep = await importInto(
        s,
        legacyApkg(t),
        options: kFullOptions.copyWith(
          withDeckConfigs: false,
          withFsrsParams: false,
        ),
      );
      expect(rep.deckPresetsSkipped, 1);
      expect(rep.truncatedSteps, isEmpty);
      final SrsDeckTree tree = await s.deckTree();
      final SrsDeckView lang = tree.decks.firstWhere(
        (SrsDeckView d) => tree.fullName(d.id) == 'Lang',
      );
      final SrsDeckView jp = tree.decks.firstWhere(
        (SrsDeckView d) => tree.fullName(d.id) == 'Lang::JP',
      );
      expect(lang.learnSteps, SrsDeckView.defaultLearnSteps);
      expect(lang.newPerDay, 20);
      expect(lang.fsrs6, isNull);
      expect(lang.desiredRetention, 0.8);
      expect(jp.ownParams, isFalse);
      expect(rep.fsrsPresets, isEmpty);
      expect(rep.fsrsDecks, isEmpty);
      // 排程照常导入。
      expect(rep.anchorsWritten, 2);
    });

    test('Anki 没开 FSRS（SM-2）：预设落到默认算法并写进报告，不静默换算法', () async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      final SrsImportReport rep = await importInto(
        s,
        legacyApkg(t, fsrs: false),
      );
      final SrsDeckTree tree = await s.deckTree();
      final SrsDeckView lang = tree.decks.firstWhere(
        (SrsDeckView d) => tree.fullName(d.id) == 'Lang',
      );
      expect(lang.localAlgorithm, srsDefaultAlgorithm);
      expect(rep.defaultAlgorithmPresets, contains('JP preset'));
      expect(rep.fsrsPresets, isEmpty);
      expect(rep.fsrsDecks, isEmpty);
    });
  });

  // 所有者 2026-10-20：「从 anki 迁移数据时，应该让用户选择是否迁移 rwkv」。
  group('导入选项「使用 RWKV 排程」关闭', () {
    Future<(SrsImportReport, SrsDeckView, SrsDeckView)> run(
      Uint8List pkg,
      SrsAnkiImportOptions options,
    ) async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      final SrsImportReport rep = await importInto(s, pkg, options: options);
      final SrsDeckTree tree = await s.deckTree();
      SrsDeckView named(String n) =>
          tree.decks.firstWhere((SrsDeckView d) => tree.fullName(d.id) == n);
      return (rep, named('Lang'), named('Lang::JP'));
    }

    test('默认开；旧偏好里没有这一项时也按开', () {
      expect(const SrsAnkiImportOptions().useRwkv, isTrue);
      expect(
        SrsAnkiImportOptions.fromJson(const <String, Object?>{}).useRwkv,
        isTrue,
      );
      expect(
        SrsAnkiImportOptions.fromJson(
          const SrsAnkiImportOptions(useRwkv: false).toJson(),
        ).useRwkv,
        isFalse,
      );
    });

    test('带 FSRS-6 参数的预设保留 FSRS-6，不提供「继续用 FSRS」', () async {
      final (SrsImportReport rep, SrsDeckView lang, SrsDeckView jp) = await run(
        legacyApkg(t),
        kFullOptions.copyWith(useRwkv: false),
      );
      expect(lang.algorithmWire, SrsAlgorithm.fsrs6.wire);
      expect(lang.fsrs6!.params, fsrs6Params);
      expect(jp.ownParams, isFalse);
      expect(rep.fsrsPresets, isEmpty);
      expect(rep.fsrsDecks, isEmpty);
      expect(rep.rwkvPresets, isEmpty);
    });

    test('没有 FSRS 参数（SM-2）：FSRS-7，进报告', () async {
      final (SrsImportReport rep, SrsDeckView lang, _) = await run(
        legacyApkg(t, fsrs: false),
        kFullOptions.copyWith(useRwkv: false),
      );
      expect(lang.algorithmWire, SrsAlgorithm.fsrs7.wire);
      expect(rep.defaultFsrsPresets, contains('JP preset'));
      expect(rep.defaultAlgorithmPresets, isEmpty);
    });

    test('不含牌组预设也不含 FSRS 参数，也不落到默认的 RWKV：顶层新牌组写 FSRS-7，子牌组随继承', () async {
      final (SrsImportReport rep, SrsDeckView lang, SrsDeckView jp) = await run(
        legacyApkg(t),
        kFullOptions.copyWith(
          withDeckConfigs: false,
          withFsrsParams: false,
          useRwkv: false,
        ),
      );
      expect(lang.algorithmWire, SrsAlgorithm.fsrs7.wire);
      expect(lang.fsrs6, isNull);
      expect(jp.ownParams, isFalse);
      expect(rep.fsrsPresets, isEmpty);
      // 对照：开着 RWKV、两项都不含时新牌组用默认算法。
      final (_, SrsDeckView langOn, _) = await run(
        legacyApkg(t),
        kFullOptions.copyWith(withDeckConfigs: false, withFsrsParams: false),
      );
      expect(langOn.localAlgorithm, srsDefaultAlgorithm);
    });

    test('不含牌组预设但导入 FSRS 参数：关 RWKV 时保留包里的 FSRS-6 与参数', () async {
      final (SrsImportReport rep, SrsDeckView lang, SrsDeckView jp) = await run(
        legacyApkg(t),
        kFullOptions.copyWith(withDeckConfigs: false, useRwkv: false),
      );
      expect(lang.algorithmWire, SrsAlgorithm.fsrs6.wire);
      expect(lang.fsrs6!.params, fsrs6Params);
      expect(jp.ownParams, isFalse);
      expect(rep.fsrsPresets, isEmpty);
      expect(rep.fsrsDecks, isEmpty);
    });

    test('Fushi 自己导出的 RWKV 牌组回导时改回 FSRS-7', () async {
      final SrsDbStore src = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      final String deck = await src.createDeck('R');
      await src.editFields(SrsEntityKind.deck, deck, <String, Object?>{
        SrsFieldKeys.deckAlgorithm: <String, Object?>{
          'alg': SrsAlgorithm.rwkv.wire,
          'auto': true,
        },
      });
      await src.createNote(
        noteTypeId: src.lapisNoteTypeId,
        fieldsById: <String, String>{
          srsLapisFieldId(kProfile, 'Expression'): '食べる',
        },
        deckId: deck,
      );
      final Uint8List pkg = await exportAnkiPackage(store: src);

      final SrsDbStore dst = await openTestStore(
        profileUid: kProfile2,
        deviceId: 'b',
        now: () => t,
      );
      await importInto(
        dst,
        pkg,
        options: kFullOptions.copyWith(useRwkv: false),
      );
      final SrsDeckTree tree = await dst.deckTree();
      final SrsDeckView r = tree.decks.firstWhere(
        (SrsDeckView d) => tree.fullName(d.id) == 'R',
      );
      expect(r.algorithmWire, SrsAlgorithm.fsrs7.wire);
    });
  });

  // 所有者 2026-10-20：导入时让用户分别选「牌组预设」与「FSRS 参数」。
  group('FSRS 参数与牌组预设分开选', () {
    Future<(SrsImportReport, SrsDeckView, SrsDeckView)> run(
      SrsAnkiImportOptions options,
    ) async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      final SrsImportReport rep = await importInto(
        s,
        legacyApkg(t),
        options: options,
      );
      final SrsDeckTree tree = await s.deckTree();
      SrsDeckView named(String n) =>
          tree.decks.firstWhere((SrsDeckView d) => tree.fullName(d.id) == n);
      return (rep, named('Lang'), named('Lang::JP'));
    }

    test('只要 FSRS 参数、关 RWKV：算法 / 参数 / 保留率照搬，步长与上限用本机默认', () async {
      final (SrsImportReport rep, SrsDeckView lang, SrsDeckView jp) = await run(
        kFullOptions.copyWith(
          withDeckConfigs: false,
          withFsrsParams: true,
          useRwkv: false,
        ),
      );
      expect(lang.algorithmWire, SrsAlgorithm.fsrs6.wire);
      expect(lang.fsrs6!.params, fsrs6Params);
      expect(lang.desiredRetention, 0.85);
      // 子牌组仍按来源继承父牌组的参数。
      expect(jp.ownParams, isFalse);
      expect(jp.learnSteps, SrsDeckView.defaultLearnSteps);
      expect(jp.newPerDay, 20);
      expect(rep.truncatedSteps, isEmpty);
      expect(rep.deckPresetsSkipped, 1);
      // 留在 FSRS 上：没有「继续用 FSRS」可提供。
      expect(rep.fsrsPresets, isEmpty);
      expect(rep.fsrsDecks, isEmpty);
    });

    test('只要 FSRS 参数、开 RWKV（默认）：用 RWKV，参数与保留率照样存下并报告可切回', () async {
      final (SrsImportReport rep, SrsDeckView lang, SrsDeckView jp) = await run(
        kFullOptions.copyWith(withDeckConfigs: false, withFsrsParams: true),
      );
      expect(lang.algorithmWire, SrsAlgorithm.rwkv.wire);
      expect(lang.fsrs6!.params, fsrs6Params);
      expect(lang.desiredRetention, 0.85);
      expect(jp.ownParams, isFalse);
      expect(jp.newPerDay, 20);
      expect(rep.fsrsPresets, <String, SrsAlgorithm>{
        'JP preset': SrsAlgorithm.fsrs6,
      });
      expect(rep.fsrsDecks, <String, SrsAlgorithm>{
        lang.id: SrsAlgorithm.fsrs6,
      });
    });

    test(
      '只要牌组预设、开 RWKV：上限照搬、FSRS 预设的步长不带（RWKV 不用步长），算法用默认 RWKV，不报「FSRS 参数已保留」',
      () async {
        final (
          SrsImportReport rep,
          SrsDeckView lang,
          SrsDeckView jp,
        ) = await run(
          kFullOptions.copyWith(withDeckConfigs: true, withFsrsParams: false),
        );
        expect(jp.learnStepsSet, isFalse);
        expect(jp.relearnStepsSet, isFalse);
        expect(jp.newPerDay, 15);
        expect(rep.truncatedSteps, isEmpty);
        expect(lang.fsrs6, isNull);
        expect(lang.desiredRetention, 0.8);
        expect(lang.localAlgorithm, srsDefaultAlgorithm);
        expect(lang.algorithmWire, isNot(SrsAlgorithm.fsrs6.wire));
        // 参数没导入：报告不能说「参数保留了，可以继续用 FSRS」，也不提供切回。
        expect(rep.fsrsPresets, isEmpty);
        expect(rep.fsrsDecks, isEmpty);
      },
    );

    test('只要牌组预设、关 RWKV：算法落 FSRS-7（默认参数），不是默认的 RWKV', () async {
      final (SrsImportReport rep, SrsDeckView lang, SrsDeckView jp) = await run(
        kFullOptions.copyWith(
          withDeckConfigs: true,
          withFsrsParams: false,
          useRwkv: false,
        ),
      );
      expect(jp.newPerDay, 15);
      expect(lang.algorithmWire, SrsAlgorithm.fsrs7.wire);
      expect(lang.fsrs6, isNull);
      expect(lang.fsrs7, isNull);
      expect(lang.desiredRetention, 0.8);
      expect(jp.ownParams, isFalse);
      // 关 RWKV：步长照搬（只写在 own 的父牌组上，继承的子牌组随它），≥ 1 天的被截掉并进报告。
      expect(lang.learnSteps, <double>[1, 10]);
      expect(jp.learnStepsSet, isFalse);
      expect(rep.truncatedSteps, hasLength(1));
      expect(rep.truncatedSteps.single.preset, 'JP preset');
      expect(rep.truncatedSteps.single.removed, <double>[1440]);
      expect(rep.fsrsPresets, isEmpty);
      expect(rep.fsrsDecks, isEmpty);
    });

    test('选项默认开 FSRS 参数；旧偏好里没有这一项时也按开', () {
      expect(const SrsAnkiImportOptions().withFsrsParams, isTrue);
      expect(
        SrsAnkiImportOptions.fromJson(const <String, Object?>{
          'withDeckConfigs': true,
        }).withFsrsParams,
        isTrue,
      );
    });
  });

  test('BUG-3455：新格式预设的 proto3 零值（上限 0 / 开关 false）导入后保持 0 / false', () async {
    // schema 18 的表放进 collection.anki21（不走 zstd）：解码路径与 anki21b 相同。
    final Uint8List collection = buildSqlite((Database db) {
      db.execute(legacySchema);
      db.execute(schema18Extra);
      db.execute(
        "INSERT INTO col VALUES (1,?,0,0,18,0,0,0,'','','','','')",
        <Object?>[crtSecs],
      );
      db.execute('INSERT INTO config VALUES (?,0,0,?)', <Object?>[
        'fsrs',
        utf8.encode(jsonEncode(true)),
      ]);
      db.execute("INSERT INTO notetypes VALUES (6000,'Z',0,0,?)", <Object?>[
        (PbWriter()..varint(10, 6060)).toBytes(),
      ]);
      db.execute("INSERT INTO fields VALUES (6000,0,'F',?)", <Object?>[
        (PbWriter()..varint(9, 6001)).toBytes(),
      ]);
      db.execute("INSERT INTO templates VALUES (6000,0,'C',0,0,?)", <Object?>[
        (PbWriter()
              ..string(1, '{{F}}')
              ..string(2, '{{F}}')
              ..varint(8, 6002))
            .toBytes(),
      ]);
      // 牌组 90 用预设 4；牌组 91 的 Normal 没写 config_id（proto3 零值）。
      db.execute("INSERT INTO decks VALUES (90,'Zero',0,0,x'',?)", <Object?>[
        (PbWriter()..message(1, PbWriter()..varint(1, 4))).toBytes(),
      ]);
      db.execute("INSERT INTO decks VALUES (91,'NoConf',0,0,x'',?)", <Object?>[
        (PbWriter()..message(1, PbWriter())).toBytes(),
      ]);
      db.execute(
        "INSERT INTO deck_config VALUES (1,'Default',0,0,?)",
        <Object?>[
          (PbWriter()
                ..packedFloats(1, <double>[1, 10])
                ..varint(9, 25)
                ..varint(10, 250))
              .toBytes(),
        ],
      );
      // 预设 4：new_per_day / reviews_per_day = 0、rwkv 关、无最大间隔 / 保留率——
      // proto3 一个都不写。
      db.execute(
        "INSERT INTO deck_config VALUES (4,'Zero preset',0,0,?)",
        <Object?>[
          (PbWriter()..packedFloats(1, <double>[3])).toBytes(),
        ],
      );
      insertNotes(db, <FxNote>[
        FxNote(
          id: ms(2026, 5, 1),
          guid: 'z1',
          mid: 6000,
          fields: <String>['a'],
          cards: <FxCard>[FxCard(id: 901, ord: 0, did: 90)],
        ),
        FxNote(
          id: ms(2026, 5, 2),
          guid: 'z2',
          mid: 6000,
          fields: <String>['b'],
          cards: <FxCard>[FxCard(id: 902, ord: 0, did: 91)],
        ),
      ]);
    });

    final SrsAnkiCollection col = await SrsAnkiCollection.open(collection);
    try {
      final SrsAnkiPreset zero = col.presets[4]!;
      expect(zero.newPerDay, 0);
      expect(zero.reviewsPerDay, 0);
      expect(zero.rwkvEnabled, isFalse);
      expect(zero.maxIntervalDays, 0);
      expect(zero.desiredRetention, 0);
      expect(zero.fsrsVersion, isNull);
      expect(zero.fsrs6Params, isEmpty);
      // config_id 缺失 = 0 → 按 Anki 回落默认预设 1。
      expect(col.decks[91]!.configId, 1);
      expect(col.decks[90]!.configId, 4);
    } finally {
      await col.close();
    }

    final SrsDbStore s = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    await importInto(
      s,
      zipOf(<String, List<int>>{
        'collection.anki21': collection,
        'media': utf8.encode('{}'),
      }),
      // 关 RWKV：这里看预设各项（含步长）原样落库；开着时非 RWKV 预设的步长不带过来。
      options: kFullOptions.copyWith(useRwkv: false),
    );
    final SrsDeckTree tree = await s.deckTree();
    SrsDeckView deck(String name) =>
        tree.decks.firstWhere((SrsDeckView d) => tree.fullName(d.id) == name);
    expect(deck('Zero').newPerDay, 0);
    expect(deck('Zero').reviewsPerDay, 0);
    expect(deck('Zero').learnSteps, <double>[3]);
    expect(deck('Zero').maxIntervalDays, 36500); // 0 = 无效，不写，走默认。
    expect(deck('NoConf').newPerDay, 25);
    expect(deck('NoConf').reviewsPerDay, 250);
  });

  group('子牌组参数继承', () {
    /// 子牌组 Lang::JP 改用预设 3：JP preset 的复制品，[edit] 再改它。
    Future<SrsDeckTree> importWithCopiedPreset(
      void Function(Map<String, Object?> preset) edit, {
      SrsAnkiImportOptions options = kFullOptions,
    }) async {
      final Map<String, Object?> dconf = legacyDconf();
      final Map<String, Object?> copy =
          jsonDecode(jsonEncode(dconf['2'])) as Map<String, Object?>;
      copy
        ..['id'] = 3
        ..['name'] = 'JP preset copy';
      edit(copy);
      dconf['3'] = copy;
      final Map<String, Object?> decks = legacyDecks();
      (decks['$kDeckJp']! as Map<String, Object?>)['conf'] = 3;
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      await importInto(
        s,
        zipOf(<String, List<int>>{
          'collection.anki21': buildLegacyCollection(
            crtSecs: crtSecs,
            conf: <String, Object?>{'rollover': 4, 'localOffset': 0},
            models: legacyModels(),
            decks: decks,
            dconf: dconf,
            notes: fixtureNotes(t),
          ),
          'media': utf8.encode('{}'),
        }),
        options: options,
      );
      return s.deckTree();
    }

    test('预设 id 不同但排程设置相同 → 继承（每日上限仍是子牌组自己的）', () async {
      final SrsDeckTree tree = await importWithCopiedPreset(
        (Map<String, Object?> p) =>
            (p['new']! as Map<String, Object?>)['perDay'] = 30,
      );
      final String lang = srsImportedDeckId(kProfile, 'Lang');
      final String jp = srsImportedDeckId(kProfile, 'Lang::JP');
      expect(tree[jp]!.ownParams, isFalse);
      expect(tree.paramsOwner(jp).id, lang);
      expect(tree[jp]!.newPerDay, 30);
      expect(tree[lang]!.newPerDay, 15);
    });

    // 步长随参数继承（拍板 design-subdeck-steps-inherit）：步长不同的子牌组要落成「单独设置」才保得住自己的步长；
    // 相同的继承，步长只写在 own 牌组上。
    test('关 RWKV 时重学步长不同 → 单独设置，生效的是子牌组自己的步长', () async {
      final SrsDeckTree tree = await importWithCopiedPreset(
        (Map<String, Object?> p) =>
            (p['lapse']! as Map<String, Object?>)['delays'] = <double>[30],
        options: kFullOptions.copyWith(useRwkv: false),
      );
      final String jp = srsImportedDeckId(kProfile, 'Lang::JP');
      expect(tree[jp]!.ownParams, isTrue);
      expect(tree.schedulingConfig(jp).relearnStepsMinutes, <double>[30]);
    });

    test('关 RWKV 时步长相同 → 继承，子牌组上不写步长，生效值来自父牌组', () async {
      final SrsDeckTree tree = await importWithCopiedPreset(
        (Map<String, Object?> p) {},
        options: kFullOptions.copyWith(useRwkv: false),
      );
      final String lang = srsImportedDeckId(kProfile, 'Lang');
      final String jp = srsImportedDeckId(kProfile, 'Lang::JP');
      expect(tree[jp]!.ownParams, isFalse);
      expect(tree[jp]!.learnStepsSet, isFalse);
      expect(tree[jp]!.relearnStepsSet, isFalse);
      expect(tree[lang]!.learnStepsSet, isTrue);
      expect(
        tree.schedulingConfig(jp).learnStepsMinutes,
        tree.schedulingConfig(lang).learnStepsMinutes,
      );
    });

    test('记忆率不同 → 单独设置', () async {
      final SrsDeckTree tree = await importWithCopiedPreset(
        (Map<String, Object?> p) => p['desiredRetention'] = 0.9,
      );
      final String jp = srsImportedDeckId(kProfile, 'Lang::JP');
      expect(tree[jp]!.ownParams, isTrue);
      expect(tree[jp]!.desiredRetention, 0.9);
    });
  });

  group('牌组音频设置（Anki autoplay / replayq）', () {
    test('旧格式 JSON：预设的 autoplay / replayq 写到 own 牌组，子牌组随继承', () async {
      final Map<String, Object?> dconf = legacyDconf();
      (dconf['2']! as Map<String, Object?>)
        ..['autoplay'] = false
        ..['replayq'] = false;
      final Uint8List pkg = zipOf(<String, List<int>>{
        'collection.anki21': buildLegacyCollection(
          crtSecs: crtSecs,
          conf: <String, Object?>{'rollover': 4, 'localOffset': 0},
          models: legacyModels(),
          decks: legacyDecks(),
          dconf: dconf,
          notes: fixtureNotes(t),
        ),
        'media': utf8.encode('{}'),
      });
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      await importInto(s, pkg);
      final SrsDeckTree tree = await s.deckTree();
      final String lang = srsImportedDeckId(kProfile, 'Lang');
      final String jp = srsImportedDeckId(kProfile, 'Lang::JP');
      expect(tree[lang]!.autoplayAudio, isFalse);
      expect(tree[lang]!.replayQuestionAudio, isFalse);
      expect(tree[jp]!.ownParams, isFalse, reason: '同一预设 → 继承');
      expect(tree.paramsOwner(jp).autoplayAudio, isFalse);
      // 预设 1（没写这两项）= Anki 缺省：开。
      expect(tree[s.defaultDeckId]!.autoplayAudio, isTrue);
      expect(tree[s.defaultDeckId]!.replayQuestionAudio, isTrue);
    });

    test(
      '新格式 protobuf：disable_autoplay = 23、skip_question_when_replaying_answer = 26',
      () async {
        final Uint8List bytes = buildSqlite((Database db) {
          db.execute(legacySchema);
          db.execute(schema18Extra);
          db.execute(
            "INSERT INTO col VALUES (1,?,0,0,18,0,0,0,'','','','','')",
            <Object?>[crtSecs],
          );
          db.execute(
            "INSERT INTO deck_config VALUES (1,'Default',0,0,?)",
            <Object?>[
              (PbWriter()..packedFloats(1, <double>[1, 10])).toBytes(),
            ],
          );
          db.execute(
            "INSERT INTO deck_config VALUES (3,'Quiet',0,0,?)",
            <Object?>[
              (PbWriter()
                    ..varint(23, 1)
                    ..varint(26, 1))
                  .toBytes(),
            ],
          );
        });
        final SrsAnkiCollection col = await SrsAnkiCollection.open(bytes);
        try {
          expect(col.presets[1]!.autoplay, isTrue);
          expect(col.presets[1]!.replayQuestion, isTrue);
          expect(col.presets[3]!.autoplay, isFalse);
          expect(col.presets[3]!.replayQuestion, isFalse);
        } finally {
          await col.close();
        }
      },
    );

    test('往返：导出写真实值（dconf autoplay / replayq），回导到另一 profile 还原', () async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      final String deck = await s.createDeck('Listening');
      await s.editFields(SrsEntityKind.deck, deck, <String, Object?>{
        SrsFieldKeys.deckAutoplay: false,
        SrsFieldKeys.deckReplayQuestion: false,
      });
      await s.createNote(
        noteTypeId: s.lapisNoteTypeId,
        deckId: deck,
        fieldsById: <String, String>{
          srsLapisFieldId(kProfile, 'Expression'): '聞く',
        },
      );
      final Uint8List pkg = await exportAnkiPackage(store: s);
      final SrsAnkiPackage p = SrsAnkiPackage.open(
        pkg,
        zstd: (Uint8List b) => null,
      );
      final SrsAnkiCollection col = await SrsAnkiCollection.open(
        p.collectionBytes,
      );
      try {
        final SrsAnkiDeck exported = col.decks.values.singleWhere(
          (SrsAnkiDeck d) => d.name == 'Listening',
        );
        final SrsAnkiPreset preset = col.presets[exported.configId]!;
        expect(preset.autoplay, isFalse);
        expect(preset.replayQuestion, isFalse);
        final SrsAnkiPreset def = col.presets[1]!;
        expect(def.autoplay, isTrue, reason: '没改过的牌组照 Anki 缺省写 true');
      } finally {
        await col.close();
      }

      final SrsDbStore other = await openTestStore(
        profileUid: kProfile2,
        deviceId: 'b',
        now: () => t,
      );
      await importInto(other, pkg);
      final SrsDeckView back = (await other
          .deckTree())[srsImportedDeckId(kProfile2, 'Listening')]!;
      expect(back.autoplayAudio, isFalse);
      expect(back.replayQuestionAudio, isFalse);
    });
  });

  test('叫停：两批之间停下抛 SrsImportStopped，已落库的是完整笔记；重导补齐、不重复', () async {
    final SrsDbStore s = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    int checks = 0;
    await expectLater(
      importAnkiPackage(
        store: s,
        bytes: legacyApkg(t),
        storeMedia: storeMedia,
        options: kFullOptions,
        zstdDecompress: (Uint8List b) => null,
        // 第一次检查在笔记之前（不停），第二次在第一条笔记落库之后（停）。
        shouldStop: () => ++checks >= 2,
      ),
      throwsA(isA<SrsImportStopped>()),
    );
    expect(await s.entityIds(SrsEntityKind.note), hasLength(1));

    final SrsImportReport rep = await importInto(s, legacyApkg(t));
    expect(rep.notesAdded, 2);
    expect(await s.entityIds(SrsEntityKind.note), hasLength(3));
  });

  test('建牌组途中失败：牌组与它的设置同一事务，重导时设置照样写上（BUG-3552）', () async {
    final _FailFirstValidate engine = _FailFirstValidate();
    final SrsStorage srsStorage = await openTestSrsStorage();
    final SrsDbStore s = await SrsDbStore.open(
      core: srsStorage.core,
      profileUid: kProfile,
      deviceId: 'a',
      engine: engine,
      trustedClock: SrsTrustedClock(wallClockMs: () => t, bootClockMs: () => t),
      fallbackRolloverHour: () => 4,
    );
    await expectLater(importInto(s, legacyApkg(t)), throwsStateError);
    // 失败那一刻 Lang 的设置还没算完：牌组本身也不应已落库（否则重导不再算新建）。
    expect(
      (await s.deckTree()).decks.where((SrsDeckView d) => d.name == 'Lang'),
      isEmpty,
    );

    await importInto(s, legacyApkg(t));
    final SrsDeckTree tree = await s.deckTree();
    final SrsDeckView lang = tree.decks.firstWhere(
      (SrsDeckView d) => d.name == 'Lang',
    );
    expect(lang.ownParams, isTrue);
    expect(lang.desiredRetention, 0.85);
    expect(lang.fsrs6!.params, fsrs6Params);
  });

  test('报告按实际新建计数：攒批期间同一条笔记已落库的不算新增（BUG-3553）', () async {
    final SrsDbStore s = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    // 夹具 3 条 + 60 条 Basic 笔记；进度在第 50 条时回调。
    final Uint8List pkg = customApkg(
      t,
      patch: (Database db) => insertNotes(db, <FxNote>[
        for (int i = 0; i < 60; i++)
          FxNote(
            id: ms(2026, 3, 1) + i,
            guid: 'x$i',
            mid: kBasic,
            fields: <String>['w$i', 'm$i'],
            cards: <FxCard>[FxCard(id: 1000 + i, ord: 0, did: kDeckLang)],
          ),
      ]),
    );
    Future<String>? sameNote;
    final SrsImportReport rep = await importAnkiPackage(
      store: s,
      bytes: pkg,
      storeMedia: storeMedia,
      options: kFullOptions,
      zstdDecompress: (Uint8List b) => null,
      onProgress: (double p) {
        // 导入已读过「本机已有哪些笔记」、x59 还没攒进本批：同一 guid 的笔记此刻落库
        // （同步应用了对端迁移的同一条笔记）。
        if (sameNote == null && p < 1) {
          sameNote = s.createNote(
            noteTypeId: basicNt(kProfile),
            fieldsById: <String, String>{
              SrsIds.field(basicNt(kProfile), 111): 'w59',
            },
            guid: 'x59',
          );
        }
      },
    );
    await sameNote;
    expect(sameNote, isNotNull, reason: '进度回调触发过');
    expect(await s.entityIds(SrsEntityKind.note), hasLength(63));
    expect(rep.notesAdded, 62, reason: 'x59 落库时已存在，不算新增');
    expect(rep.cardsAdded, 5 + 59);
  });

  test('进度按工作量分段：媒体少、笔记多的包，媒体段不再占掉半条进度（BUG-5926）', () async {
    final SrsDbStore s = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    // 夹具 3 条（引用 1～2 个媒体）+ 120 条 Basic 笔记：媒体 2 个、修改记录约 400 条。
    final Uint8List pkg = customApkg(
      t,
      patch: (Database db) => insertNotes(db, <FxNote>[
        for (int i = 0; i < 120; i++)
          FxNote(
            id: ms(2026, 3, 1) + i,
            guid: 'p$i',
            mid: kBasic,
            fields: <String>['w$i', 'm$i'],
            cards: <FxCard>[FxCard(id: 2000 + i, ord: 0, did: kDeckLang)],
          ),
      ]),
    );
    final List<double> seen = <double>[];
    await importAnkiPackage(
      store: s,
      bytes: pkg,
      storeMedia: storeMedia,
      options: kFullOptions,
      zstdDecompress: (Uint8List b) => null,
      onProgress: seen.add,
    );
    for (int i = 1; i < seen.length; i++) {
      expect(seen[i], greaterThanOrEqualTo(seen[i - 1]), reason: '进度不倒退');
    }
    expect(seen.last, 1);
    // 第一个笔记段回调在第 50 条笔记：以前媒体段固定占到 0.5，这里只剩约 0.42（50 / 123 条笔记的工作量）。
    final double firstNotes = seen.firstWhere((double p) => p > 0.03);
    expect(firstNotes, lessThan(0.5));
    expect(firstNotes, greaterThan(0.3));
  });

  test('Lapis 牌组迁移改名成 Fushi Card 后再迁移：认回改名的牌组，不另建 Lapis、卡不拆走', () async {
    final SrsDbStore s = await openTestStore(
      profileUid: kProfile,
      deviceId: 'a',
      now: () => t,
    );
    // Anki 那边的牌组叫「Lapis」/「Lapis::JP」，迁移之后也一直叫这个名字。
    Uint8List lapisApkg() => zipOf(<String, List<int>>{
      'collection.anki21': buildLegacyCollection(
        crtSecs: crtSecs,
        conf: <String, Object?>{'rollover': 4, 'localOffset': 0, 'fsrs': true},
        models: legacyModels(),
        decks: <String, Object?>{
          ...legacyDecks(),
          '$kDeckLang': <String, Object?>{
            'id': kDeckLang,
            'name': 'Lapis',
            'dyn': 0,
            'conf': 2,
          },
          '$kDeckJp': <String, Object?>{
            'id': kDeckJp,
            'name': 'Lapis::JP',
            'dyn': 0,
            'conf': 2,
          },
        },
        dconf: legacyDconf(),
        notes: fixtureNotes(t),
      ),
      'media': utf8.encode(jsonEncode(<String, String>{})),
    });

    await importInto(s, lapisApkg());
    expect(await s.renameLapisDecks(), 1);
    Map<String, String> cardDecks(
      SrsDeckTree tree,
      List<SrsCardCacheRow> rows,
    ) => <String, String>{
      for (final SrsCardCacheRow c in rows)
        if (!c.hidden) c.id: tree.fullName(c.deckId),
    };
    final SrsDeckTree renamedTree = await s.deckTree();
    final Map<String, String> before = cardDecks(
      renamedTree,
      await s.allCardRows(),
    );
    expect(
      before.values,
      containsAll(<String>['Fushi Card', 'Fushi Card::JP']),
    );
    final int deckCount = renamedTree.decks.length;

    // 重跑迁移（导入 + 改名）两次：都落回改过名的牌组。
    for (int round = 0; round < 2; round++) {
      await importInto(s, lapisApkg());
      expect(await s.renameLapisDecks(), 0, reason: 'round $round');
      final SrsDeckTree tree = await s.deckTree();
      expect(
        <String>[for (final SrsDeckView d in tree.decks) tree.fullName(d.id)]
          ..sort(),
        <String>[
          for (final SrsDeckView d in renamedTree.decks)
            renamedTree.fullName(d.id),
        ]..sort(),
        reason: 'round $round: 没有另建 Lapis',
      );
      expect(tree.decks, hasLength(deckCount));
      expect(
        tree.decks.where((SrsDeckView d) => d.name == 'Fushi Card'),
        hasLength(1),
      );
      expect(
        tree.decks.where((SrsDeckView d) => d.name.toLowerCase() == 'lapis'),
        isEmpty,
      );
      expect(cardDecks(tree, await s.allCardRows()), before);
    }
  });

  group('牌组出卡顺序（Anki newMix / reviewOrder）', () {
    test('映射表：导出与导入（Fushi 没有的顺序导入不写）', () {
      expect(
        <int>[
          for (final SrsNewCardMix m in SrsNewCardMix.values)
            srsAnkiNewMixOf(m),
        ],
        <int>[1, 2, 0],
      );
      expect(
        <int>[
          for (final SrsReviewCardOrder o in SrsReviewCardOrder.values)
            srsAnkiReviewOrderOf(o),
        ],
        <int>[7, 0, 5, 3, 8],
      );
      expect(
        <SrsNewCardMix?>[
          for (final int v in <int>[0, 1, 2, 3]) srsNewCardMixOfAnki(v),
        ],
        <SrsNewCardMix?>[
          SrsNewCardMix.mixed,
          SrsNewCardMix.afterReviews,
          SrsNewCardMix.beforeReviews,
          null,
        ],
      );
      expect(
        <SrsReviewCardOrder?>[
          for (int v = 0; v <= 12; v++) srsReviewCardOrderOfAnki(v),
        ],
        <SrsReviewCardOrder?>[
          SrsReviewCardOrder.dueDate,
          SrsReviewCardOrder.dueDate,
          SrsReviewCardOrder.dueDate,
          SrsReviewCardOrder.intervalAscending,
          null,
          SrsReviewCardOrder.difficulty,
          null,
          null,
          SrsReviewCardOrder.random,
          null,
          null,
          null,
          null,
        ],
      );
      expect(srsReviewCardOrderOfAnki(null), isNull);
      expect(srsNewCardMixOfAnki(null), isNull);
    });

    test(
      '旧格式 JSON：预设的 newMix / reviewOrder 写到 own 牌组，子牌组随继承；缺键 / Fushi 没有的不写',
      () async {
        final Map<String, Object?> dconf = legacyDconf();
        (dconf['2']! as Map<String, Object?>)
          ..['newMix'] = 2
          ..['reviewOrder'] = 5;
        (dconf['1']! as Map<String, Object?>)['reviewOrder'] = 12;
        final Uint8List pkg = zipOf(<String, List<int>>{
          'collection.anki21': buildLegacyCollection(
            crtSecs: crtSecs,
            conf: <String, Object?>{'rollover': 4, 'localOffset': 0},
            models: legacyModels(),
            decks: legacyDecks(),
            dconf: dconf,
            notes: fixtureNotes(t),
          ),
          'media': utf8.encode('{}'),
        });
        final SrsDbStore s = await openTestStore(
          profileUid: kProfile,
          deviceId: 'a',
          now: () => t,
        );
        await importInto(s, pkg);
        final SrsDeckTree tree = await s.deckTree();
        final String lang = srsImportedDeckId(kProfile, 'Lang');
        final String jp = srsImportedDeckId(kProfile, 'Lang::JP');
        expect(tree[lang]!.newCardMix, SrsNewCardMix.beforeReviews);
        expect(tree[lang]!.reviewCardOrder, SrsReviewCardOrder.difficulty);
        expect(tree[jp]!.ownParams, isFalse, reason: '同一预设 → 继承');
        expect(
          tree.paramsOwner(jp).reviewCardOrder,
          SrsReviewCardOrder.difficulty,
        );
        // 预设 1：newMix 缺键、reviewOrder = 12（相对逾期，Fushi 没有）→ 都不写，走缺省。
        final SrsEntityEdits def = tree[s.defaultDeckId]!.edits;
        expect(def[SrsFieldKeys.deckNewMix], isNull);
        expect(def[SrsFieldKeys.deckReviewOrder], isNull);
      },
    );

    test(
      '新格式 protobuf：new_mix = 30、review_order = 33；缺字段按 0（穿插 / 按到期日）',
      () async {
        final Uint8List bytes = buildSqlite((Database db) {
          db.execute(legacySchema);
          db.execute(schema18Extra);
          db.execute(
            "INSERT INTO col VALUES (1,?,0,0,18,0,0,0,'','','','','')",
            <Object?>[crtSecs],
          );
          db.execute(
            "INSERT INTO deck_config VALUES (1,'Default',0,0,?)",
            <Object?>[
              (PbWriter()..packedFloats(1, <double>[1, 10])).toBytes(),
            ],
          );
          db.execute(
            "INSERT INTO deck_config VALUES (3,'Ordered',0,0,?)",
            <Object?>[
              (PbWriter()
                    ..varint(30, 2)
                    ..varint(33, 5))
                  .toBytes(),
            ],
          );
        });
        final SrsAnkiCollection col = await SrsAnkiCollection.open(bytes);
        try {
          expect(col.presets[1]!.newMix, 0, reason: 'proto3 缺字段 = 0，不是没设置');
          expect(col.presets[1]!.reviewOrder, 0);
          expect(
            srsNewCardMixOfAnki(col.presets[1]!.newMix),
            SrsNewCardMix.mixed,
          );
          expect(
            srsReviewCardOrderOfAnki(col.presets[1]!.reviewOrder),
            SrsReviewCardOrder.dueDate,
          );
          expect(col.presets[3]!.newMix, 2);
          expect(col.presets[3]!.reviewOrder, 5);
        } finally {
          await col.close();
        }
      },
    );

    Future<SrsAnkiPreset> exportedPreset(Uint8List pkg, String deck) async {
      final SrsAnkiPackage p = SrsAnkiPackage.open(
        pkg,
        zstd: (Uint8List b) => null,
      );
      final SrsAnkiCollection col = await SrsAnkiCollection.open(
        p.collectionBytes,
      );
      try {
        final SrsAnkiDeck d = col.decks.values.singleWhere(
          (SrsAnkiDeck d) => d.name == deck,
        );
        return col.presets[d.configId]!;
      } finally {
        await col.close();
      }
    }

    test(
      '导出：缺省写 newMix = 1 / reviewOrder = 7（以前恒写 0 / 0）；FSRS 牌组按设置写，RWKV 牌组复习顺序恒 7',
      () async {
        final SrsDbStore s = await openTestStore(
          profileUid: kProfile,
          deviceId: 'a',
          now: () => t,
        );
        final String plain = await s.createDeck('Plain');
        final String fsrs = await s.createDeck('Fsrs');
        await s.editFields(SrsEntityKind.deck, fsrs, <String, Object?>{
          SrsFieldKeys.deckAlgorithm: <String, Object?>{
            'alg': SrsAlgorithm.fsrs6.wire,
            'auto': true,
          },
          SrsFieldKeys.deckNewMix: SrsNewCardMix.mixed.wire,
          SrsFieldKeys.deckReviewOrder: SrsReviewCardOrder.difficulty.wire,
        });
        final String rwkv = await s.createDeck('Rwkv');
        await s.editFields(SrsEntityKind.deck, rwkv, <String, Object?>{
          SrsFieldKeys.deckAlgorithm: <String, Object?>{
            'alg': SrsAlgorithm.rwkv.wire,
            'auto': true,
          },
          SrsFieldKeys.deckNewMix: SrsNewCardMix.beforeReviews.wire,
          SrsFieldKeys.deckReviewOrder: SrsReviewCardOrder.random.wire,
        });
        for (final String d in <String>[plain, fsrs, rwkv]) {
          await s.createNote(
            noteTypeId: s.lapisNoteTypeId,
            deckId: d,
            fieldsById: <String, String>{
              srsLapisFieldId(kProfile, 'Expression'): '聞く$d',
            },
          );
        }
        final Uint8List pkg = await exportAnkiPackage(
          store: s,
          options: const SrsAnkiExportOptions(ankiCompatible: true),
        );
        final SrsAnkiPreset p0 = await exportedPreset(pkg, 'Plain');
        expect((p0.newMix, p0.reviewOrder), (1, 7));
        final SrsAnkiPreset p1 = await exportedPreset(pkg, 'Fsrs');
        expect((p1.newMix, p1.reviewOrder), (0, 5));
        final SrsAnkiPreset p2 = await exportedPreset(pkg, 'Rwkv');
        expect((p2.newMix, p2.reviewOrder), (2, 7));

        // 往返（只走 Anki 预设，不带 fushi-ext）：回导到另一 profile 还原。
        final SrsDbStore other = await openTestStore(
          profileUid: kProfile2,
          deviceId: 'b',
          now: () => t,
        );
        await importInto(other, pkg);
        final SrsDeckTree back = await other.deckTree();
        final SrsDeckView f = back[srsImportedDeckId(kProfile2, 'Fsrs')]!;
        expect(f.newCardMix, SrsNewCardMix.mixed);
        expect(f.reviewCardOrder, SrsReviewCardOrder.difficulty);
        final SrsDeckView pl = back[srsImportedDeckId(kProfile2, 'Plain')]!;
        expect(pl.newCardMix, SrsNewCardMix.afterReviews);
        expect(pl.reviewCardOrder, SrsReviewCardOrder.retrievability);
      },
    );

    test('往返（带 fushi-ext）：寄存器原值无损还原，含 RWKV 牌组存着的复习顺序', () async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      final String rwkv = await s.createDeck('Rwkv');
      await s.editFields(SrsEntityKind.deck, rwkv, <String, Object?>{
        SrsFieldKeys.deckNewMix: SrsNewCardMix.beforeReviews.wire,
        SrsFieldKeys.deckReviewOrder: SrsReviewCardOrder.random.wire,
      });
      await s.createNote(
        noteTypeId: s.lapisNoteTypeId,
        deckId: rwkv,
        fieldsById: <String, String>{
          srsLapisFieldId(kProfile, 'Expression'): '聞く',
        },
      );
      final Uint8List pkg = await exportAnkiPackage(store: s);
      final SrsDbStore other = await openTestStore(
        profileUid: kProfile2,
        deviceId: 'b',
        now: () => t,
      );
      await importInto(other, pkg);
      final SrsDeckView back = (await other
          .deckTree())[srsImportedDeckId(kProfile2, 'Rwkv')]!;
      expect(back.newCardMix, SrsNewCardMix.beforeReviews);
      expect(back.reviewCardOrder, SrsReviewCardOrder.random);
    });

    group('新卡顺序与自动优化开关（fushi-ext）', () {
      Future<Uint8List> exported(Map<String, Object?> settings) async {
        final SrsDbStore s = await openTestStore(
          profileUid: kProfile,
          deviceId: 'a',
          now: () => t,
        );
        final String d = await s.createDeck('D');
        await s.editFields(SrsEntityKind.deck, d, settings);
        await s.createNote(
          noteTypeId: s.lapisNoteTypeId,
          deckId: d,
          fieldsById: <String, String>{
            srsLapisFieldId(kProfile, 'Expression'): '聞く',
          },
        );
        return exportAnkiPackage(store: s);
      }

      Future<SrsDeckView> imported(
        Uint8List pkg, {
        SrsAnkiImportOptions options = kFullOptions,
      }) async {
        final SrsDbStore other = await openTestStore(
          profileUid: kProfile2,
          deviceId: 'b',
          now: () => t,
        );
        final SrsImportReport report = await importInto(
          other,
          pkg,
          options: options,
        );
        expect(report.notesAdded, 1);
        return (await other.deckTree())[srsImportedDeckId(kProfile2, 'D')]!;
      }

      /// 改包里 fushi-ext 的牌组设置，其余条目原样。
      Uint8List withExtValues(
        Uint8List pkg,
        void Function(Map<String, Object?> values) change,
      ) => zipOf(<String, List<int>>{
        for (final ArchiveFile f in ZipDecoder().decodeBytes(pkg).files)
          f.name: switch (f.name) {
            'fushi-ext' => () {
              final Map<String, Object?> ext =
                  jsonDecode(utf8.decode(f.content as List<int>))
                      as Map<String, Object?>;
              for (final Object? d in ext['decks']! as List<Object?>) {
                change((d! as Map)['values'] as Map<String, Object?>);
              }
              return utf8.encode(jsonEncode(ext));
            }(),
            _ => f.content as List<int>,
          },
      });

      for (final SrsNewCardOrder order in SrsNewCardOrder.values) {
        test('往返：${order.wire}', () async {
          final SrsDeckView back = await imported(
            await exported(<String, Object?>{
              SrsFieldKeys.deckNewOrder: order.wire,
              SrsFieldKeys.deckAutoOptimize: false,
            }),
          );
          expect(back.edits.value(SrsFieldKeys.deckNewOrder), order.wire);
          expect(back.newCardOrder, order);
          expect(back.autoOptimize, isFalse);
        });
      }

      test('旧版导出的包没有这两个键：照常导入，走缺省', () async {
        final Uint8List pkg = withExtValues(
          await exported(<String, Object?>{
            SrsFieldKeys.deckNewOrder: SrsNewCardOrder.position.wire,
            SrsFieldKeys.deckNewMix: SrsNewCardMix.mixed.wire,
          }),
          (Map<String, Object?> v) => v
            ..remove(SrsFieldKeys.deckNewOrder)
            ..remove(SrsFieldKeys.deckAutoOptimize),
        );
        final SrsDeckView back = await imported(pkg);
        expect(back.edits[SrsFieldKeys.deckNewOrder], isNull);
        expect(back.newCardOrder, SrsNewCardOrder.frequency);
        expect(back.autoOptimize, isTrue);
        expect(back.newCardMix, SrsNewCardMix.mixed, reason: '其余键照旧恢复');
      });

      test('更新版本导出的未知值与未知键：照常导入，出卡按词频，原值保留', () async {
        final Uint8List pkg = withExtValues(
          await exported(const <String, Object?>{}),
          (Map<String, Object?> v) => v
            ..[SrsFieldKeys.deckNewOrder] = 'fromTheFuture'
            ..['settingFromTheFuture'] = 1,
        );
        final SrsDeckView back = await imported(pkg);
        expect(back.newCardOrder, SrsNewCardOrder.frequency);
        expect(back.edits.value(SrsFieldKeys.deckNewOrder), 'fromTheFuture');
        expect(back.edits['settingFromTheFuture'], isNull);
      });

      test('类型不对的设置丢掉并记进报告，对的照旧，牌组树照常打开（BUG-6458）', () async {
        final Uint8List pkg = withExtValues(
          await exported(<String, Object?>{SrsFieldKeys.deckMaxInterval: 123}),
          (Map<String, Object?> v) => v
            ..[SrsFieldKeys.deckRetention] = '0.9'
            ..[SrsFieldKeys.deckLimits] = <String, Object?>{'new': '20'}
            ..[SrsFieldKeys.deckNewOrder] = 7
            ..[SrsFieldKeys.deckAlgorithm] = <String, Object?>{'alg': 1},
        );
        final SrsDbStore other = await openTestStore(
          profileUid: kProfile2,
          deviceId: 'b',
          now: () => t,
        );
        final SrsImportReport report = await importInto(other, pkg);
        expect(report.notesAdded, 1);
        expect(report.invalidDeckSettings.keys, <String>['D']);
        expect(
          report.invalidDeckSettings['D'],
          unorderedEquals(<String>[
            SrsFieldKeys.deckRetention,
            SrsFieldKeys.deckLimits,
            SrsFieldKeys.deckNewOrder,
            SrsFieldKeys.deckAlgorithm,
          ]),
        );
        final SrsDeckView back = (await other
            .deckTree())[srsImportedDeckId(kProfile2, 'D')]!;
        expect(back.maxIntervalDays, 123);
        expect(back.edits[SrsFieldKeys.deckNewOrder], isNull);
      });

      test('库里已有的坏值（旧版导入或别的设备同步来的）：按没写过读，牌组照常可用', () async {
        final SrsDbStore s = await openTestStore(
          profileUid: kProfile,
          deviceId: 'a',
          now: () => t,
        );
        final String bad = await s.createDeck('Bad');
        final String good = await s.createDeck('Good');
        await s.editFields(SrsEntityKind.deck, bad, <String, Object?>{
          SrsFieldKeys.deckRetention: '0.9',
          SrsFieldKeys.deckLimits: <String, Object?>{'new': 'x', 'review': 50},
          SrsFieldKeys.deckMaxInterval: <Object?>[],
        });
        final SrsDeckTree tree = await s.deckTree();
        expect(tree[good]!.name, 'Good');
        expect(tree[bad]!.desiredRetention, 0.8);
        expect(tree[bad]!.newPerDay, 20);
        expect(tree[bad]!.reviewsPerDay, 50);
        expect(tree[bad]!.maxIntervalDays, 36500);
        // 写命令也要拼整棵牌组树：建笔记、删掉坏牌组都得成。
        await s.createNote(
          noteTypeId: s.lapisNoteTypeId,
          deckId: bad,
          fieldsById: <String, String>{
            srsLapisFieldId(kProfile, 'Expression'): '聞く',
          },
        );
        await s.deleteDeck(bad);
        expect((await s.deckTree())[bad], isNull);
      });

      test('导入开关：新卡顺序归牌组预设，自动优化归 FSRS 参数', () async {
        final Uint8List pkg = await exported(<String, Object?>{
          SrsFieldKeys.deckNewOrder: SrsNewCardOrder.position.wire,
          SrsFieldKeys.deckAutoOptimize: false,
        });
        final SrsDeckView noFsrs = await imported(
          pkg,
          options: kFullOptions.copyWith(withFsrsParams: false),
        );
        expect(noFsrs.newCardOrder, SrsNewCardOrder.position);
        expect(noFsrs.autoOptimize, isTrue);
        final SrsDeckView noConfigs = await imported(
          pkg,
          options: kFullOptions.copyWith(withDeckConfigs: false),
        );
        expect(noConfigs.newCardOrder, SrsNewCardOrder.frequency);
        expect(noConfigs.autoOptimize, isFalse);
      });
    });

    test(
      '每日上限单位：Anki 预设的复习上限按次数 / 卡片数照写，分钟写成不限；只走 Anki 预设回导落成缺省单位（次数），带 fushi-ext 还原单位',
      () async {
        final SrsDbStore s = await openTestStore(
          profileUid: kProfile,
          deviceId: 'a',
          now: () => t,
        );
        final Map<String, SrsLimitUnit?> units = <String, SrsLimitUnit?>{
          'Plain': null,
          'Cards': SrsLimitUnit.cards,
          'Minutes': SrsLimitUnit.minutes,
        };
        for (final MapEntry<String, SrsLimitUnit?> e in units.entries) {
          final String d = await s.createDeck(e.key);
          await s.editFields(SrsEntityKind.deck, d, <String, Object?>{
            SrsFieldKeys.deckLimits: <String, Object?>{'new': 20, 'review': 30},
            if (e.value != null) SrsFieldKeys.deckLimitUnit: e.value!.wire,
          });
          await s.createNote(
            noteTypeId: s.lapisNoteTypeId,
            deckId: d,
            fieldsById: <String, String>{
              srsLapisFieldId(kProfile, 'Expression'): '聞く${e.key}',
            },
          );
        }
        final Uint8List anki = await exportAnkiPackage(
          store: s,
          options: const SrsAnkiExportOptions(ankiCompatible: true),
        );
        expect((await exportedPreset(anki, 'Plain')).reviewsPerDay, 30);
        expect((await exportedPreset(anki, 'Cards')).reviewsPerDay, 30);
        expect(
          (await exportedPreset(anki, 'Minutes')).reviewsPerDay,
          srsAnkiMaxReviewsPerDay,
          reason: '30 分钟不能在 Anki 里变成 30 张',
        );
        final SrsDbStore viaAnki = await openTestStore(
          profileUid: kProfile2,
          deviceId: 'b',
          now: () => t,
        );
        await importInto(viaAnki, anki);
        final SrsDeckTree fromAnki = await viaAnki.deckTree();
        for (final String name in units.keys) {
          expect(
            fromAnki[srsImportedDeckId(kProfile2, name)]!.limitUnit,
            SrsLimitUnit.reviews,
            reason: name,
          );
          // 导入新建的牌组明写了单位，不算「加单位设置之前的存量牌组」，牌组页不提醒。
          expect(
            fromAnki[srsImportedDeckId(kProfile2, name)]!.limitUnitSet,
            isTrue,
            reason: name,
          );
        }

        final Uint8List ext = await exportAnkiPackage(store: s);
        final SrsDbStore viaExt = await openTestStore(
          profileUid: kProfile2,
          deviceId: 'c',
          now: () => t,
        );
        await importInto(viaExt, ext);
        final SrsDeckTree back = await viaExt.deckTree();
        for (final MapEntry<String, SrsLimitUnit?> e in units.entries) {
          final SrsDeckView d = back[srsImportedDeckId(kProfile2, e.key)]!;
          expect(d.limitUnit, e.value ?? SrsLimitUnit.reviews, reason: e.key);
          expect(d.reviewsPerDay, 30, reason: e.key);
        }
      },
    );

    test('多重上限：Anki 取较紧计数，Fushi 保留主限、附加限制及独立下限单位', () async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      final String parent = await s.createDeck('Root');
      final String child = await s.createDeck('Child', parentId: parent);
      await s.editFields(SrsEntityKind.deck, parent, <String, Object?>{
        SrsFieldKeys.deckLimitUnit: SrsLimitUnit.minutes.wire,
        SrsFieldKeys.deckAdditionalReviewLimits: <String, int>{
          'cards': 35,
          'reviews': 51,
        },
        SrsFieldKeys.deckMinimumReviewUnit: SrsLimitUnit.cards.wire,
      });
      await s.editFields(SrsEntityKind.deck, child, <String, Object?>{
        SrsFieldKeys.deckParamsMode: 'inherit',
        SrsFieldKeys.deckAdditionalReviewLimits: <String, int>{
          'cards': 0,
          'minutes': 10,
        },
      });
      for (final String id in <String>[parent, child]) {
        await s.createNote(
          noteTypeId: s.lapisNoteTypeId,
          deckId: id,
          fieldsById: <String, String>{
            srsLapisFieldId(kProfile, 'Expression'): '聞く$id',
          },
        );
      }
      final Uint8List pkg = await exportAnkiPackage(store: s);
      expect((await exportedPreset(pkg, 'Root')).reviewsPerDay, 35);
      expect((await exportedPreset(pkg, 'Root::Child')).reviewsPerDay, 0);
      final SrsDbStore other = await openTestStore(
        profileUid: kProfile2,
        deviceId: 'b',
        now: () => t,
      );
      await importInto(other, pkg);
      final SrsDeckTree back = await other.deckTree();
      final SrsDeckView root = back[srsImportedDeckId(kProfile2, 'Root')]!;
      final SrsDeckView sub =
          back[srsImportedDeckId(kProfile2, 'Root::Child')]!;
      expect(root.minimumReviewUnit, SrsLimitUnit.cards);
      expect(root.reviewLimits, <SrsLimitUnit, int>{
        SrsLimitUnit.minutes: 200,
        SrsLimitUnit.cards: 35,
        SrsLimitUnit.reviews: 51,
      });
      expect(sub.ownParams, isFalse);
      expect(sub.reviewLimits, <SrsLimitUnit, int>{
        SrsLimitUnit.reviews: 200,
        SrsLimitUnit.minutes: 10,
        SrsLimitUnit.cards: 0,
      });
    });

    test('每日上限单位：重新导入恢复被删的牌组时保留它原来明写的单位，不改回缺省', () async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      const SrsAnkiImportOptions noPresets = SrsAnkiImportOptions(
        mergeNoteTypes: true,
        updateNotes: SrsImportUpdateCondition.never,
        updateNoteTypes: SrsImportUpdateCondition.never,
        withScheduling: true,
        withDeckConfigs: false,
      );
      await importInto(s, legacyApkg(t), options: noPresets);
      final SrsDeckTree first = await s.deckTree();
      final List<String> imported = <String>[
        for (final SrsDeckView d in first.decks)
          if (d.id != s.defaultDeckId) d.id,
      ];
      expect(imported, isNotEmpty);
      for (final String id in imported) {
        expect(first[id]!.limitUnitSet, isTrue, reason: id);
        await s.editFields(SrsEntityKind.deck, id, <String, Object?>{
          SrsFieldKeys.deckLimitUnit: SrsLimitUnit.cards.wire,
          SrsFieldKeys.deckAdditionalReviewLimits: <String, int>{'minutes': 15},
          SrsFieldKeys.deckMinimumReviewUnit: SrsLimitUnit.reviews.wire,
        });
      }
      for (final String id in imported) {
        if (first.parentOf(id) == null) await s.deleteDeck(id);
      }
      final SrsDeckTree gone = await s.deckTree();
      for (final String id in imported) {
        expect(gone[id], isNull, reason: id);
      }

      await importInto(s, legacyApkg(t), options: noPresets);
      final SrsDeckTree back = await s.deckTree();
      for (final String id in imported) {
        expect(back[id], isNotNull, reason: id);
        expect(back[id]!.limitUnit, SrsLimitUnit.cards, reason: id);
        expect(back[id]!.additionalReviewLimits, <SrsLimitUnit, int>{
          SrsLimitUnit.minutes: 15,
        }, reason: id);
        expect(back[id]!.minimumReviewUnit, SrsLimitUnit.reviews, reason: id);
      }
    });
  });

  group('从 Anki 迁移的复习数据与新卡顺序（Lapis 用户反馈）', () {
    // 三条新卡：笔记越早建、在 Anki 里排得越靠后（Anki 里按词频重排过）。
    Uint8List newCardsApkg() => zipOf(<String, List<int>>{
      'collection.anki21': buildLegacyCollection(
        crtSecs: crtSecs,
        conf: <String, Object?>{'rollover': 4, 'localOffset': 0, 'fsrs': true},
        models: legacyModels(),
        decks: legacyDecks(),
        dconf: legacyDconf(),
        notes: <FxNote>[
          for (int i = 0; i < 3; i++)
            FxNote(
              id: ms(2026, 1, 1 + i),
              guid: 'pos$i',
              mid: kBasic,
              fields: <String>['語$i', 'w$i'],
              cards: <FxCard>[
                FxCard(id: 900 + i, ord: 0, did: kDeckJp, due: 30 - 10 * i),
              ],
            ),
          FxNote(
            id: ms(2026, 2, 1),
            guid: 'rev',
            mid: kBasic,
            fields: <String>['既習', 'seen'],
            cards: <FxCard>[
              FxCard(
                id: 990,
                ord: 0,
                did: kDeckJp,
                type: 2,
                queue: 2,
                due: 70,
                ivl: 10,
                reps: 2,
                data: '{"s":12.5,"d":5.1}',
                revlog: <FxRevlog>[
                  FxRevlog(ms(2026, 3, 1), type: 0, ease: 3, ivl: 1),
                  FxRevlog(ms(2026, 3, 2), type: 1, ease: 3, ivl: 10),
                ],
              ),
            ],
          ),
        ],
      ),
      'media': utf8.encode(jsonEncode(<String, String>{})),
    });

    /// 新卡按出卡顺序的前 3 条笔记（夹具的 Basic 有两个模板，同一笔记的卡只记一次）。
    Future<List<String>> newOrder(SrsDbStore s) async {
      final SrsDeckTree tree = await s.deckTree();
      final String deck = tree.decks
          .firstWhere((SrsDeckView d) => tree.fullName(d.id).endsWith('JP'))
          .id;
      final List<String> out = <String>[];
      final Set<String> seen = <String>{};
      String? id;
      while (out.length < 3 &&
          (id = await s.nextCard(deck, exclude: seen)) != null) {
        seen.add(id!);
        final SrsCardCacheRow c = (await s.cardRow(id))!;
        if (c.queue != SrsQueue.newCard.wire) continue;
        // 词 = 笔记类型的第一个字段（按字段序）。不取 `fields.values.first`：新代的字段表按字段 ID 出，换过笔记类型
        // （新类型的字段 ID 另派生）之后第一项不一定是第一个字段。
        final SrsNoteView n = (await s.note(c.noteId))!;
        final String word = n.field(
          (await s.noteType(n.noteTypeId))!.fields.first.id,
        );
        if (!out.contains(word)) out.add(word);
      }
      return out;
    }

    /// 把这些笔记换成别的笔记类型（旧 Lapis 迁到 Fushi 卡片同一条路：新卡继承旧卡的历史）。
    Future<void> changeType(SrsDbStore s, List<String> guids) async {
      final List<String> noteIds = <String>[
        for (final SrsNoteView n in await allNotesOf(s))
          if (guids.contains(n.guid)) n.id,
      ];
      final SrsNoteTypeView from = await s.sourceTypeOf(noteIds);
      final SrsNoteTypeView to = (await s.noteType(
        await s.cloneNoteType(from.id, 'Converted'),
      ))!;
      await s.changeNoteType(
        noteIds: noteIds,
        targetTypeId: to.id,
        fieldMap: <String, String?>{
          for (int i = 0; i < to.fields.length; i++)
            to.fields[i].id: from.fields[i].id,
        },
        templateMap: <String, String?>{
          to.templates.first.id: from.templates.first.id,
        },
      );
    }

    test('新卡按 Anki 里的位置出，而不是按笔记创建时刻', () async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      await importInto(s, newCardsApkg());
      expect(await newOrder(s), <String>['語2', '語1', '語0']);
    });

    test('换笔记类型后：牌组统计里的复习记在继承历史的新卡上，总数不变', () async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      await importInto(s, newCardsApkg());
      final int before = (await statsRowsOf(s)).reviews.length;
      expect(before, 2);
      await changeType(s, <String>['rev']);
      final StatsRows data = await statsRowsOf(s);
      expect(data.reviews, hasLength(before), reason: '不重复计数');
      final Set<String> visible = <String>{
        for (final StatCardRow c in data.cards) c.id,
      };
      expect(
        data.reviews.every((StatReviewRow r) => visible.contains(r.cardId)),
        isTrue,
        reason: '复习记在可见的新卡上，牌组筛选时不丢',
      );
    });

    test('已迁移（没带位置、又换过笔记类型）的用户再迁一次：补上位置，不动排过的', () async {
      final SrsDbStore s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
      );
      // 旧版迁移的结果：卡都在、没有新卡位置（不含排程导入同样不写位置）。
      await importInto(
        s,
        newCardsApkg(),
        options: const SrsAnkiImportOptions(
          updateNotes: SrsImportUpdateCondition.never,
        ),
      );
      await changeType(s, <String>['pos0', 'pos1', 'pos2']);
      expect(await newOrder(s), <String>['語0', '語1', '語2']);
      final SrsImportReport r = await importInto(s, newCardsApkg());
      expect(r.newPositionsRepaired, 3);
      expect(await newOrder(s), <String>['語2', '語1', '語0']);
      // 再迁一次：已经有位置的不再写。
      expect((await importInto(s, newCardsApkg())).newPositionsRepaired, 0);
    });
  });

  group(
    '删牌组 + 删笔记类型后重导同一个包（BUG：0 new / 3092 restored / 7854 updated，浏览 0 张）',
    () {
      /// 导入后、删除前的样子：每条笔记的字段、每张可见卡所在的牌组。
      Future<(Map<String, Map<String, String>>, Map<String, String>)> snapshot(
        SrsDbStore s,
      ) async => (
        <String, Map<String, String>>{
          for (final SrsNoteCacheRow n in await s.listNotes())
            n.id: Map<String, String>.of((await s.note(n.id))!.fields),
        },
        <String, String>{
          for (final SrsCardCacheRow c in await s.allCardRows())
            if (!c.hidden) c.id: c.deckId,
        },
      );

      /// 删掉导入的全部顶层牌组（[mode]：保留卡片 / 连卡片删 / 连卡片删并彻底清除），再删两个笔记类型。
      Future<void> deleteEverything(SrsDbStore s, String mode) async {
        final SrsDeckTree tree = await s.deckTree();
        for (final SrsDeckView d in tree.decks) {
          if (d.id == s.defaultDeckId || tree.parentOf(d.id) != null) continue;
          final List<String> gone = await s.deleteDeck(
            d.id,
            deleteCards: mode != 'move',
          );
          if (mode == 'purge') {
            final SrsPurgeReport report = await srsPurgeNotesNow(
              s,
              gone,
              kept: SrsPurgeKept.leave,
            );
            expect(report.keptLibraries, 0);
          }
        }
        t += 60000;
        await s.deleteNoteType(basicNt(kProfile));
        await s.deleteNoteType(clozeNt(kProfile));
        t += 60000;
        expect(await s.listNotes(), isEmpty);
        expect(<String>[
          for (final SrsNoteTypeView v in await s.noteTypes()) v.id,
        ], isNot(contains(basicNt(kProfile))));
      }

      Future<void> expectBack(
        SrsDbStore s,
        Map<String, Map<String, String>> notes,
        Map<String, String> deckOf,
      ) async {
        final Set<String> types = <String>{
          for (final SrsNoteTypeView v in await s.noteTypes()) v.id,
        };
        expect(
          types,
          containsAll(<String>[basicNt(kProfile), clozeNt(kProfile)]),
        );
        expect(<String>{
          for (final SrsNoteCacheRow n in await s.listNotes()) n.id,
        }, notes.keys.toSet());
        for (final MapEntry<String, Map<String, String>> e in notes.entries) {
          expect(
            (await s.note(e.key))!.fields,
            e.value,
            reason: 'note ${e.key}',
          );
        }
        for (final MapEntry<String, String> e in deckOf.entries) {
          final SrsCardCacheRow row = (await s.cardRow(e.key))!;
          expect(row.hidden, isFalse, reason: 'card ${e.key} still hidden');
          expect(row.deckId, e.value, reason: 'card ${e.key} not back in deck');
        }
        // 牌组列表（复习入口）里看得到这些卡。
        int total = 0;
        for (final SrsDeckSummary d in await s.deckSummaries()) {
          if (d.depth == 0) total += d.totalCards;
        }
        expect(total, deckOf.length);
      }

      for (final String mode in <String>['move', 'cards', 'purge']) {
        test('删除方式 $mode：笔记类型 / 笔记 / 卡片 / 牌组全部恢复并可见，计数为恢复', () async {
          final SrsDbStore s = await openTestStore(
            profileUid: kProfile,
            deviceId: 'a',
            now: () => t,
          );
          await importInto(s, legacyApkg(t));
          final (
            Map<String, Map<String, String>> notes,
            Map<String, String> deckOf,
          ) = await snapshot(
            s,
          );
          expect(notes, hasLength(3));
          await deleteEverything(s, mode);

          // 用户的导入用默认选项（「较新时更新」）。
          final SrsImportReport r = await importInto(
            s,
            legacyApkg(t),
            options: const SrsAnkiImportOptions(),
          );
          expect(r.notesAdded, 0);
          expect(r.notesRestored, notes.length);
          expect(r.notesUpdated, 0);
          expect(r.noteTypesRestored.toSet(), <String>{
            'Basic (and reversed)',
            'Cloze',
          });
          await expectBack(s, notes, deckOf);

          // 再导入一次：都已恢复，不再计恢复 / 更新。
          t += 60000;
          final SrsImportReport again = await importInto(
            s,
            legacyApkg(t),
            options: const SrsAnkiImportOptions(),
          );
          expect(again.notesRestored, 0);
          expect(again.notesUpdated, 0);
          expect(again.notesSkipped, notes.length);
          expect(again.noteTypesRestored, isEmpty);
          await expectBack(s, notes, deckOf);
        });
      }

      test('旧版导入留下的残局（笔记删除标记已清、笔记类型仍删除、被清除的只剩空壳）：再导入一次即恢复', () async {
        final SrsDbStore s = await openTestStore(
          profileUid: kProfile,
          deviceId: 'a',
          now: () => t,
        );
        await importInto(s, legacyApkg(t));
        final (
          Map<String, Map<String, String>> notes,
          Map<String, String> deckOf,
        ) = await snapshot(
          s,
        );
        await deleteEverything(s, 'purge');
        // 旧版导入：只清了笔记的删除标记（被清除的笔记写回的内容又被当场清掉 → 空壳），笔记类型没恢复。
        for (final String id in notes.keys) {
          await s.editFields(SrsEntityKind.note, id, <String, Object?>{
            SrsFieldKeys.deleted: null,
          });
        }
        expect(await s.listNotes(), hasLength(notes.length));
        expect(<String>[
          for (final SrsNoteTypeView v in await s.noteTypes()) v.id,
        ], isNot(contains(basicNt(kProfile))));

        final SrsImportReport r = await importInto(
          s,
          legacyApkg(t),
          options: const SrsAnkiImportOptions(),
        );
        expect(r.notesAdded, 0);
        expect(r.notesRestored, notes.length);
        expect(r.notesUpdated, 0);
        await expectBack(s, notes, deckOf);
      });

      test('清除后重导的内容经同步到另一台设备：对端也看到恢复的笔记，旧删除不再盖掉它', () async {
        final SrsDbStore a = await openTestStore(
          profileUid: kProfile,
          deviceId: 'a',
          now: () => t,
        );
        final SrsDbStore b = await openTestStore(
          profileUid: kProfile,
          deviceId: 'b',
          now: () => t,
        );
        await importInto(a, legacyApkg(t));
        final (
          Map<String, Map<String, String>> notes,
          Map<String, String> deckOf,
        ) = await snapshot(
          a,
        );
        await syncAll(<SrsDbStore>[a, b]);
        await deleteEverything(a, 'purge');
        await syncAll(<SrsDbStore>[a, b]);
        expect(await b.listNotes(), isEmpty);
        await importInto(
          a,
          legacyApkg(t),
          options: const SrsAnkiImportOptions(),
        );
        await syncAll(<SrsDbStore>[a, b]);
        await expectBack(a, notes, deckOf);
        await expectBack(b, notes, deckOf);
      });
    },
  );
}
