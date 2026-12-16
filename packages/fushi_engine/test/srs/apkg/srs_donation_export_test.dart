// 复习历史捐赠文件（docs/specs/2026-11-26-srs-review-donation.md）：导出的 `.revlog`（anki.stats.Dataset）
// 用独立的线型解码器逐项核对，并与同一个库的 .apkg 导出逐行对照（同一份 Fushi→Anki 映射）；外加捐赠身份。
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_export.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_import.dart';
import 'package:fushi_engine/srs/apkg/srs_donation_export.dart';
import 'package:fushi_engine/srs/apkg/srs_export_options.dart';
import 'package:fushi_engine/srs/apkg/srs_revlog_dataset.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'apkg_test_support.dart';
import 'revlog_dataset_decoder.dart';

const String kProfile = '01928c3e-0000-7000-8000-000000000001';

const int kVocabNt = 1700000000101;
const int kBasicNt = 1700000000102;

int ms(int y, int m, int d, [int h = 0, int min = 0]) =>
    DateTime.utc(y, m, d, h, min).millisecondsSinceEpoch;

/// 来源 Anki 的 revlog 时刻（ms），导出后应原样作 revlog id。
final int ankiCatRev1 = ms(2026, 9, 1, 10);
final int ankiCatRev2 = ms(2026, 9, 3, 10);
final int ankiSentenceRev = ms(2026, 9, 2, 10);
final int ankiDogRev = ms(2026, 9, 2, 11);

/// Anki 筛选牌组里的复习（revlog.type 3，评分 2）。
final int ankiDogFilteredRev = ms(2026, 9, 4, 11);

Map<String, Object?> _models() => <String, Object?>{
  '$kVocabNt': <String, Object?>{
    'id': kVocabNt,
    'name': 'My Secret Vocab',
    'type': 0,
    'css': '.secret {}',
    'flds': <Object?>[
      <String, Object?>{'name': 'Expression', 'ord': 0},
      <String, Object?>{'name': 'Reading', 'ord': 1},
      <String, Object?>{'name': 'Meaning', 'ord': 2},
    ],
    'tmpls': <Object?>[
      <String, Object?>{
        'name': 'Recognition',
        'ord': 0,
        'qfmt': '{{Expression}} secret template text',
        'afmt': '{{FrontSide}}<hr id=answer>{{Reading}} {{Meaning}}',
      },
    ],
  },
  '$kBasicNt': <String, Object?>{
    'id': kBasicNt,
    'name': 'Basic',
    'type': 0,
    'css': '',
    'flds': <Object?>[
      <String, Object?>{'name': 'Front', 'ord': 0},
      <String, Object?>{'name': 'Back', 'ord': 1},
    ],
    'tmpls': <Object?>[
      <String, Object?>{
        'name': 'Card 1',
        'ord': 0,
        'qfmt': '{{Front}}',
        'afmt': '{{FrontSide}}<hr id=answer>{{Back}}',
      },
    ],
  },
};

FxCard _reviewedCard(int id, List<FxRevlog> revlog) => FxCard(
  id: id,
  ord: 0,
  did: 1,
  type: 2,
  queue: 2,
  due: 300,
  ivl: 3,
  factor: 2500,
  reps: revlog.length,
  revlog: revlog,
);

Uint8List _ankiApkg() => zipOf(<String, List<int>>{
  'collection.anki21': buildLegacyCollection(
    crtSecs: ms(2026, 1, 1, 4) ~/ 1000,
    conf: <String, Object?>{'rollover': 4, 'localOffset': 0, 'fsrs': true},
    models: _models(),
    decks: <String, Object?>{
      '1': <String, Object?>{'id': 1, 'name': 'Default', 'dyn': 0, 'conf': 1},
    },
    dconf: <String, Object?>{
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
    },
    notes: <FxNote>[
      FxNote(
        id: ms(2026, 8, 1),
        guid: 'anki-cat',
        mid: kVocabNt,
        fields: <String>['<b>猫</b>', 'ねこ', 'cat (secret meaning)'],
        tags: <String>['shared_deck_x'],
        cards: <FxCard>[
          _reviewedCard(901, <FxRevlog>[
            FxRevlog(ankiCatRev1, type: 0, ease: 3, ivl: 1, time: 120000),
            FxRevlog(ankiCatRev2, type: 1, ease: 3, ivl: 3, time: 4000),
          ]),
        ],
      ),
      FxNote(
        id: ms(2026, 8, 2),
        guid: 'anki-sentence',
        mid: kVocabNt,
        fields: <String>['私は猫が好きです。', 'わたしはねこがすきです', 'I like cats'],
        cards: <FxCard>[
          _reviewedCard(902, <FxRevlog>[
            FxRevlog(ankiSentenceRev, type: 0, ease: 3, ivl: 1),
          ]),
        ],
      ),
      FxNote(
        id: ms(2026, 8, 3),
        guid: 'anki-dog',
        mid: kBasicNt,
        fields: <String>['犬', 'dog'],
        cards: <FxCard>[
          _reviewedCard(903, <FxRevlog>[
            FxRevlog(ankiDogRev, type: 0, ease: 3, ivl: 1),
            FxRevlog(ankiDogFilteredRev, type: 3, ease: 2, ivl: 4),
          ]),
        ],
      ),
    ],
  ),
  'media': utf8.encode('{}'),
});

/// 打开 apkg 里的集合（sqlite3 直接读）；[body] 结束后关库删临时文件。
T withCollection<T>(File apkg, T Function(Database db, Archive zip) body) {
  final Archive zip = ZipDecoder().decodeBytes(apkg.readAsBytesSync());
  final Directory dir = Directory.systemTemp.createTempSync('don_test_');
  final File db = File('${dir.path}${Platform.pathSeparator}c.anki21')
    ..writeAsBytesSync(zip.findFile('collection.anki21')!.content as List<int>);
  final Database d = sqlite3.open(db.path);
  try {
    return body(d, zip);
  } finally {
    d.close();
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // 句柄晚释放。
    }
  }
}

Map<String, Object?> _json(Database db, String col) =>
    (jsonDecode(db.select('SELECT $col FROM col').single[col] as String) as Map)
        .cast<String, Object?>();

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('srsDonationIdentity', () {
    final ({String donorId, String donorKey}) id = srsDonationIdentity(
      kProfile,
    );
    expect(
      id.donorId,
      sha256
          .convert(utf8.encode('fushi-srs-donation-id:$kProfile'))
          .toString()
          .substring(0, 32),
    );
    expect(id.donorId, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(id.donorKey, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(
      id.donorKey,
      sha256
          .convert(utf8.encode('fushi-srs-donation-key:$kProfile'))
          .toString(),
    );
    expect(srsDonationIdentity(kProfile), id, reason: '同 profile 恒得同一对');
  });

  test('附加文件体积：30 万条 revlog gzip 后仍在几 MB 内', () {
    final Random rnd = Random(7);
    int id = ms(2020, 1, 1, 0);
    final List<SrsRevlogExtra> extras = <SrsRevlogExtra>[
      for (int i = 0; i < 300000; i++)
        SrsRevlogExtra(
          id: id += 1 + rnd.nextInt(600000),
          origin: rnd.nextInt(10) < 7 ? 'fushi' : 'anki',
          questionMs: rnd.nextInt(10) < 3 ? null : 500 + rnd.nextInt(20000),
        ),
    ];
    final Uint8List bytes = encodeSrsDonationExtras(
      SrsRevlogDatasetExport(
        dataset: AnkiDataset(
          revlogs: const <AnkiRevlogEntry>[],
          cards: const <AnkiCardEntry>[],
          decks: const <AnkiDeckEntry>[],
          nextDayAt: 0,
        ),
        extras: extras,
        cardSources: const <SrsRevlogCardSource>[],
        utcOffsetMin: 540,
        rolloverHour: 4,
      ),
      appVersion: '1.0.0',
      exportedAtMs: 0,
    );
    // ignore: avoid_print
    print('extras 300k: ${bytes.length} bytes');
    expect(bytes.length, lessThan(4 * 1024 * 1024));
    final Map<String, Object?> x =
        jsonDecode(utf8.decode(gzip.decode(bytes))) as Map<String, Object?>;
    final Map<String, Object?> cols = x['revlogs']! as Map<String, Object?>;
    expect((cols['id']! as List<Object?>).length, 300000);
    expect((x['originNames']! as List<Object?>).toSet(), <String>{
      'fushi',
      'anki',
    });
  });

  group('捐赠包', () {
    late int t;
    late SrsDbStore s;
    late Directory tmp;
    late String lapisReviewed;
    late String lapisFurigana;
    late String lapisNever;
    late String fushiNote;
    late String privateDeck;
    late String subDeck;

    String lapisField(String k) => srsLapisFieldId(kProfile, k);
    String fushiField(String k) => srsFushiCardFieldId(kProfile, k);

    setUp(() async {
      t = ms(2026, 10, 1, 12);
      tmp = Directory.systemTemp.createTempSync('don_export_');
      s = await openTestStore(
        profileUid: kProfile,
        deviceId: 'a',
        now: () => t,
        localOffsetMin: () => 540,
      );
      await importAnkiPackage(
        store: s,
        bytes: _ankiApkg(),
        storeMedia: (String name, Uint8List b, String _) async => name,
        options: const SrsAnkiImportOptions(
          mergeNoteTypes: true,
          updateNotes: SrsImportUpdateCondition.never,
          updateNoteTypes: SrsImportUpdateCondition.never,
          withScheduling: true,
          withDeckConfigs: true,
        ),
        zstdDecompress: (Uint8List b) => null,
      );
      privateDeck = await s.createDeck('Private Stuff');
      subDeck = await s.createDeck('Secret Sub', parentId: privateDeck);
      lapisReviewed = await s.createNote(
        noteTypeId: s.lapisNoteTypeId,
        deckId: subDeck,
        tags: <String>['my_private_tag'],
        fieldsById: <String, String>{
          lapisField('Expression'): '食べる',
          lapisField('ExpressionReading'): 'たべる',
          lapisField('ExpressionFurigana'): '食[た]べる',
          lapisField('MainDefinition'): 'to eat (secret)',
        },
      );
      lapisFurigana = await s.createNote(
        noteTypeId: s.lapisNoteTypeId,
        fieldsById: <String, String>{
          lapisField('Expression'): '漢字[かんじ]',
          lapisField('ExpressionReading'): 'かんじ',
        },
      );
      lapisNever = await s.createNote(
        noteTypeId: s.lapisNoteTypeId,
        fieldsById: <String, String>{lapisField('Expression'): '未習'},
      );
      fushiNote = await s.createNote(
        noteTypeId: s.fushiCardNoteTypeId,
        fieldsById: <String, String>{
          fushiField(FushiFieldRole.term.fushiCardName): '見る',
          fushiField(FushiFieldRole.termReading.fushiCardName): 'みる',
        },
      );
      t += 60000;
      final String c1 = (await s.cardsOfNote(lapisReviewed)).single.id;
      await s.answer(c1, 3, durationMs: 90000, questionMs: 70000);
      t += 600000;
      await s.answer(c1, 3, durationMs: 3000);
      t += 60000;
      // 手动改期：普通导出写进 revlog，捐赠包丢弃。
      await s.setDueDay(c1, (await s.dayContext()).dayIndexOf(t) + 5);
      t += 60000;
      await s.answer((await s.cardsOfNote(lapisFurigana)).single.id, 3);
      t += 60000;
      await s.answer((await s.cardsOfNote(fushiNote)).single.id, 4);
      t += 86400000;
    });

    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // 句柄晚释放。
      }
    });

    Future<(File, SrsDonationCounts)> export() async {
      final File f = File('${tmp.path}${Platform.pathSeparator}d.revlog');
      if (f.existsSync()) f.deleteSync();
      final SrsDonationCounts c = await exportSrsDonationFile(
        store: s,
        file: f,
        extrasFile: File('${tmp.path}${Platform.pathSeparator}d.extras'),
        appVersion: '3.4.0+7',
      );
      return (f, c);
    }

    Map<String, Object?> extrasJson() =>
        jsonDecode(
              utf8.decode(
                gzip.decode(
                  File(
                    '${tmp.path}${Platform.pathSeparator}d.extras',
                  ).readAsBytesSync(),
                ),
              ),
            )
            as Map<String, Object?>;

    test('附加文件：与 .revlog 逐条对齐的来源 / 翻面前用时，整份日界与 app 版本', () async {
      final (File f, _) = await export();
      expect(
        File('${tmp.path}${Platform.pathSeparator}d.extras.part').existsSync(),
        isFalse,
      );
      final DecodedDataset d = decodeRevlogDataset(f.readAsBytesSync());
      final Map<String, Object?> x = extrasJson();
      expect(x['format'], srsDonationExtrasFormat);
      expect(x['version'], srsDonationExtrasVersion);
      expect(x['appVersion'], '3.4.0+7');
      expect(x['exportedAt'], isA<int>());
      expect(x['utcOffsetMin'], 540);
      expect(x['rolloverHour'], (await s.dayContext()).rolloverHour);
      expect(x['nextDayAt'], d.nextDayAt);
      final List<Object?> names = x['originNames']! as List<Object?>;
      expect(names.toSet(), <String>{'fushi', 'anki'});
      final Map<String, Object?> cols = x['revlogs']! as Map<String, Object?>;
      final List<Object?> ids = cols['id']! as List<Object?>;
      final List<Object?> origin = cols['origin']! as List<Object?>;
      final List<Object?> qms = cols['questionMs']! as List<Object?>;
      // 与 .revlog 的 revlogs 同长、同序、同 id。
      expect(ids, <int>[for (final Map<int, int> r in d.revlogs) r[1]!]);
      expect(origin, hasLength(ids.length));
      expect(qms, hasLength(ids.length));
      final List<String> originOf = <String>[
        for (final Object? o in origin) names[o! as int]! as String,
      ];
      // 4 条在 Fushi 作答、5 条从 Anki 导入。
      expect(originOf.where((String o) => o == 'fushi'), hasLength(4));
      expect(originOf.where((String o) => o == 'anki'), hasLength(5));
      // 只有第一次作答记了翻面前用时（70 s），其余缺省为 null。
      expect(qms.whereType<int>().toList(), <int>[70000]);
      final int at = qms.indexOf(70000);
      expect(originOf[at], 'fushi');
      expect(d.revlogs[at][8], 90000);
    });

    test('revlog / cards / decks / next_day_at 与数量', () async {
      final (File f, SrsDonationCounts counts) = await export();
      expect(File('${f.path}.part').existsSync(), isFalse);
      final DecodedDataset d = decodeRevlogDataset(f.readAsBytesSync());

      // revlog：4 条 Fushi 复习 + 5 条 Anki 导入的复习（含 1 条筛选牌组复习）；手动改期不进。
      expect(d.revlogs, hasLength(9));
      expect(d.revlogs.every((Map<int, int> r) => r[3] == 0), isTrue);
      expect(
        d.revlogs.every((Map<int, int> r) => r[4]! >= 1 && r[4]! <= 4),
        isTrue,
      );
      // 按 (cid, id) 排序，同 Anki 的数据集导出。
      for (int i = 1; i < d.revlogs.length; i++) {
        final Map<int, int> a = d.revlogs[i - 1];
        final Map<int, int> b = d.revlogs[i];
        expect(a[2]! < b[2]! || (a[2] == b[2] && a[1]! < b[1]!), isTrue);
      }
      final Map<int, Map<int, int>> byId = <int, Map<int, int>>{
        for (final Map<int, int> r in d.revlogs) r[1]!: r,
      };
      expect(
        byId.values.map((Map<int, int> r) => r[8]),
        contains(90000),
        reason: '超过 60 s 的用时不截断',
      );
      // 从 Anki 导入的日志保留原 Anki 时间戳作 revlog id、用时原样。
      expect(
        byId.keys,
        containsAll(<int>[
          ankiCatRev1,
          ankiCatRev2,
          ankiSentenceRev,
          ankiDogRev,
        ]),
      );
      expect(byId[ankiCatRev1]![8], 120000);
      // 筛选牌组复习（review_kind 3）保留原评分。
      expect(byId[ankiDogFilteredRev]![9], 3);
      expect(byId[ankiDogFilteredRev]![4], 2);

      // cards：有复习的笔记的全部卡（没复习过的笔记不进），revlog 的卡都在里面。
      expect(d.cards, hasLength(6));
      final Set<int> cardIds = <int>{
        for (final Map<int, int> c in d.cards) c[1]!,
      };
      expect(
        cardIds,
        containsAll(<int>{for (final Map<int, int> r in d.revlogs) r[2]!}),
      );
      expect(
        d.cards.map((Map<int, int> c) => c[2]),
        isNot(contains(SrsIds.ankiNumericId(lapisNever))),
      );

      // decks：默认牌组 1（顶层）、Private Stuff（顶层）、Secret Sub（父 = Private Stuff）。
      final Map<int, Map<int, int>> decks = <int, Map<int, int>>{
        for (final Map<int, int> k in d.decks) k[1]!: k,
      };
      expect(decks.keys.toSet(), <int>{
        1,
        SrsIds.ankiNumericId(privateDeck),
        SrsIds.ankiNumericId(subDeck),
      });
      expect(decks[1]![2], 0);
      expect(decks[SrsIds.ankiNumericId(privateDeck)]![2], 0);
      expect(
        decks[SrsIds.ankiNumericId(subDeck)]![2],
        SrsIds.ankiNumericId(privateDeck),
      );
      expect(d.decks.every((Map<int, int> k) => k[3]! > 0), isTrue);
      expect(
        d.cards.singleWhere(
          (Map<int, int> c) => c[2] == SrsIds.ankiNumericId(lapisReviewed),
        )[3],
        SrsIds.ankiNumericId(subDeck),
      );

      // next_day_at：「今天」之后那一天的开始（秒）。
      final SrsDayContext day = await s.dayContext();
      expect(d.nextDayAt, day.dayStartMs(day.dayIndexOf(t) + 1) ~/ 1000);
      expect(d.nextDayAt, greaterThan(t ~/ 1000));
      expect(d.nextDayAt, lessThanOrEqualTo(t ~/ 1000 + 86400));

      // 数量：导出回的、预览算的、文件里的三者一致。
      final SrsDonationPreview p = await previewSrsDonation(store: s);
      for (final SrsDonationCounts c in <SrsDonationCounts>[counts, p]) {
        expect(c.reviewCount, 9);
        expect(c.cardCount, 6);
        expect(
          c.firstReviewAt,
          DateTime.fromMillisecondsSinceEpoch(ankiCatRev1, isUtc: true),
        );
      }
    });

    test('不含任何卡面内容（.revlog 与附加文件）', () async {
      final (File f, _) = await export();
      final String raw =
          latin1.decode(f.readAsBytesSync()) +
          latin1.decode(utf8.encode(jsonEncode(extrasJson())));
      for (final String leak in <String>[
        '食べる',
        'たべる',
        '猫',
        'ねこ',
        '見る',
        'cat',
        'secret',
        'Private Stuff',
        'Secret Sub',
        'my_private_tag',
        'shared_deck_x',
        'anki-cat',
        'My Secret Vocab',
        'Lapis',
      ]) {
        expect(
          raw,
          isNot(contains(latin1.decode(utf8.encode(leak)))),
          reason: leak,
        );
      }
    });

    test('与 .apkg 导出同一份 Fushi→Anki 映射', () async {
      final (File f, _) = await export();
      final DecodedDataset d = decodeRevlogDataset(f.readAsBytesSync());
      final File apkg = File('${tmp.path}${Platform.pathSeparator}all.apkg');
      await exportAnkiPackageFile(
        store: s,
        file: apkg,
        options: const SrsAnkiExportOptions(ankiCompatible: true),
      );
      withCollection(apkg, (Database db, Archive _) {
        final Map<int, Row> rev = <int, Row>{
          for (final Row r in db.select('SELECT * FROM revlog'))
            r['id'] as int: r,
        };
        for (final Map<int, int> r in d.revlogs) {
          final Row a = rev[r[1]]!;
          expect(r[2], a['cid']);
          expect(r[4], a['ease']);
          expect(r[5], a['ivl']);
          expect(r[7], a['factor']);
          expect(r[9], a['type']);
          expect(min(r[8]!, kSrsMaxAnswerDurationMs), a['time']);
        }
        final Map<int, Row> cards = <int, Row>{
          for (final Row c in db.select('SELECT * FROM cards'))
            c['id'] as int: c,
        };
        final Map<int, int> notetypeOf = <int, int>{
          for (final Row n in db.select('SELECT id, mid FROM notes'))
            n['id'] as int: n['mid'] as int,
        };
        for (final Map<int, int> c in d.cards) {
          final Row a = cards[c[1]]!;
          expect(c[2], a['nid']);
          expect(c[3], a['did']);
          expect(c[4], a['ord']);
          expect(c[5], notetypeOf[a['nid']]);
        }
        final Map<String, Object?> decks = _json(db, 'decks');
        for (final Map<int, int> k in d.decks) {
          final Map<String, Object?> a = (decks['${k[1]}']! as Map)
              .cast<String, Object?>();
          expect(k[3], a['conf']);
        }
      });
    });
  });
}
