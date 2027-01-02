// tests-for-changes: fushi/lib/src/ops/ctl_srs_mined_import_routes.dart
// tests-for-changes: fushi/lib/src/srs/srs_mined_history_import.dart
// tests-for-changes: packages/fushi_cli/lib/src/srs_mined_import_filter.dart

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_srs_mined_import_routes.dart';
import 'package:fushi/src/ops/ctl_srs_routes.dart';
import 'package:fushi/src/ops/op_gates.dart';
import 'package:fushi/src/srs/srs_mined_history_import.dart';
import 'package:fushi_audio/fushi_audio.dart' show SentenceSourceKind;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart';

const String _kProfileUid = '01928c3e-0000-7000-8000-0000000000cd';

String _fakeFieldId(String _, String fieldKey) => 'f:$fieldKey';

Matcher _badRequest() => throwsA(
  isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 400),
);

/// 内存假复习库：只实现制卡历史导入与预览用到的最小接口，不依赖 native FSRS 动态库。
class _FakeSrsStore implements SrsDbStore {
  final Map<String, ({String noteId, String expression, int createdAt})>
  byGuid = <String, ({String noteId, String expression, int createdAt})>{};

  int _seq = 0;

  List<String> get expressions => <String>[
    for (final ({String noteId, String expression, int createdAt}) entry
        in byGuid.values)
      entry.expression,
  ];

  @override
  String get profileUid => _kProfileUid;

  @override
  String get lapisNoteTypeId => 'lapis-model';

  @override
  Future<String?> noteIdByGuid(String guid) async => byGuid[guid]?.noteId;

  @override
  Future<String> createNote({
    required String noteTypeId,
    required Map<String, String> fieldsById,
    String? deckId,
    List<String> tags = const <String>[],
    SrsSourceRef? source,
    String? guid,
    int? createdAt,
  }) async {
    final String id = 'n${++_seq}';
    final String exprField = _fakeFieldId(_kProfileUid, 'Expression');
    byGuid[guid ?? id] = (
      noteId: id,
      expression: fieldsById[exprField] ?? '',
      createdAt: createdAt ?? 0,
    );
    return id;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

Future<FushiDatabase> _openDb() async {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

Future<void> _insertBook(
  FushiDatabase db, {
  required String bookKey,
  String? language,
}) => db.insertEpubBook(
  EpubBooksCompanion.insert(
    bookKey: bookKey,
    uid: Value<String>('uid-$bookKey'),
    title: 'Book $bookKey',
    epubPath: '/books/$bookKey.epub',
    extractDir: StoredPath.external('/books/$bookKey'),
    chapterCount: 1,
    chaptersJson: '[]',
    importedAt: 1,
    language: Value<String?>(language),
  ),
);

Future<void> _insertMined(
  FushiDatabase db, {
  required String expression,
  String reading = '',
  String sentence = '',
  required String source,
  String? bookKey,
  required int createdAt,
  String dateKey = '2026-09-01',
}) => db
    .into(db.minedSentences)
    .insert(
      MinedSentencesCompanion.insert(
        expression: Value<String>(expression),
        reading: Value<String>(reading),
        sentence: Value<String>(sentence),
        source: source,
        bookKey: Value<String?>(bookKey),
        dateKey: dateKey,
        createdAt: createdAt,
      ),
    );

void main() {
  test('CLI/路由来源白名单与 SentenceSourceKind 落库值域逐项一致', () {
    expect(kSrsMinedImportSources, <String>[
      for (final SentenceSourceKind kind in SentenceSourceKind.values)
        kind.dbValue,
    ]);
  });

  test('按语言筛选：覆盖书/合集继承/视频/游戏/字幕书/独立查词表音文字，显式语言优先，未知语言不误导', () async {
    final FushiDatabase db = await _openDb();
    final _FakeSrsStore store = _FakeSrsStore();
    final int base = DateTime.utc(2026, 9, 1, 10).millisecondsSinceEpoch;

    // 1. 显式标注语言的书：ja-JP、en-US、zh-CN（含日语引文）、zh-TW
    await _insertBook(db, bookKey: 'b-ja', language: 'ja-JP');
    await _insertBook(db, bookKey: 'b-en', language: 'en-US');
    await _insertBook(db, bookKey: 'b-zh-cn', language: 'zh-CN');
    await _insertBook(db, bookKey: 'b-zh-tw', language: 'zh-TW');
    // 2. 没写自身语言、但继承作品合集默认语言（fr）的书
    await _insertBook(db, bookKey: 'b-fr');
    final int frCol = await db.createMediaCollection('French Series');
    await db.addToCollection(frCol, MediaKind.epub, 'b-fr');
    await db.updateMediaCollectionContentLanguage(frCol, 'fr');
    // 3. 标注语言的视频（en）与游戏（ja）
    await db
        .into(db.videoBooks)
        .insert(
          VideoBooksCompanion.insert(
            bookUid: 'v-en',
            title: 'English Show',
            videoPath: StoredPath.external('/v/en.mkv'),
            language: const Value<String?>('en'),
          ),
        );
    await db
        .into(db.galgames)
        .insert(
          GalgamesCompanion.insert(
            id: 'g-ja',
            name: 'JP Game',
            exePath: null,
            workdir: null,
            addedAt: 1,
            language: const Value<String?>('ja'),
          ),
        );
    // 4. 独立字幕书（ko）
    await db
        .into(db.srtBooks)
        .insert(
          SrtBooksCompanion.insert(
            uid: 'srt-ko',
            title: 'KO Audio',
            srtPath: StoredPath.external('/s/ko.srt'),
            importedAt: 1,
            language: const Value<String?>('ko'),
          ),
        );

    await _insertMined(
      db,
      expression: '雪',
      reading: 'ゆき',
      source: 'book',
      bookKey: 'b-ja',
      createdAt: base + 1,
    );
    await _insertMined(
      db,
      expression: 'apple',
      source: 'book',
      bookKey: 'b-en',
      createdAt: base + 2,
    );
    // 中文书里的日语引文：媒体显式语言 zh-CN 胜过正文假名，选 ja 时不应误导入。
    await _insertMined(
      db,
      expression: '言葉',
      sentence: 'これは日本語の引用。',
      source: 'book',
      bookKey: 'b-zh-cn',
      createdAt: base + 3,
    );
    await _insertMined(
      db,
      expression: '繁體',
      source: 'book',
      bookKey: 'b-zh-tw',
      createdAt: base + 4,
    );
    await _insertMined(
      db,
      expression: 'bonjour',
      source: 'book',
      bookKey: 'b-fr',
      createdAt: base + 5,
    );
    await _insertMined(
      db,
      expression: 'serendipity',
      source: 'video',
      bookKey: 'v-en',
      createdAt: base + 6,
    );
    await _insertMined(
      db,
      expression: '冒険',
      source: 'game',
      bookKey: 'g-ja',
      createdAt: base + 7,
    );
    await _insertMined(
      db,
      expression: '오디오',
      source: 'audiobook',
      bookKey: 'srt-ko',
      createdAt: base + 8,
    );
    // 独立查词（无 bookKey）：带假名识别为 ja；带谚文识别为 ko；纯拉丁/纯汉字未知不误导。
    await _insertMined(
      db,
      expression: '食べる',
      reading: 'たべる',
      source: 'book',
      createdAt: base + 9,
    );
    await _insertMined(
      db,
      expression: '사랑',
      source: 'music',
      createdAt: base + 10,
    );
    await _insertMined(
      db,
      expression: 'unknownWord',
      source: 'web',
      createdAt: base + 11,
    );
    await _insertMined(
      db,
      expression: '世界',
      source: 'book',
      createdAt: base + 12,
    );

    final CtlRoute route = buildSrsMinedImportCtlRoutesFor(
      srs: SrsCtlDeps(
        store: () async => store,
        gates: OpGates.fake(moduleOn: (ModuleId _) => true),
      ),
      database: () => db,
      lapisFieldId: _fakeFieldId,
    ).single;
    Future<Map<String, Object?>> call(Map<String, Object?> body) async =>
        (await route.invoke(
              CtlCall(method: 'POST', path: kSrsMinedImportCtlPath, body: body),
            ))!
            as Map<String, Object?>;

    // 预览 ja（不传 confirm）：应命中 b-ja('雪')、g-ja('冒険')、独立查词('食べる') 共 3 条；不写入！
    final Map<String, Object?> jaPreview = await call(const <String, Object?>{
      'language': 'ja',
    });
    expect(jaPreview['dryRun'], isTrue);
    expect(jaPreview['wouldImport'], 3);
    expect(jaPreview['imported'], 0);
    expect(jaPreview['skipped'], 0);
    expect(jaPreview['matched'], 3);
    expect(jaPreview['total'], 12);
    expect(jaPreview['excluded'], 9);
    expect(store.byGuid, isEmpty);

    // 确认导入 ja：仅写入那 3 条
    final Map<String, Object?> jaConfirm = await call(const <String, Object?>{
      'language': 'ja',
      'confirm': true,
    });
    expect(jaConfirm['dryRun'], isFalse);
    expect(jaConfirm['imported'], 3);
    expect(jaConfirm['skipped'], 0);
    expect(jaConfirm['excluded'], 9);
    expect(store.expressions, <String>['雪', '冒険', '食べる']);

    // 多语言组合（en + fr）：命中 b-en、b-fr、v-en 共 3 条
    final Map<String, Object?> enFrPreview = await call(const <String, Object?>{
      'languages': <String>['en', 'fr'],
      'dryRun': true,
    });
    expect(enFrPreview['wouldImport'], 3);
    expect(enFrPreview['matched'], 3);

    // 简繁区分：zh-Hans 仅命中 b-zh-cn；zh 命中 b-zh-cn + b-zh-tw
    expect(
      (await call(const <String, Object?>{
        'language': 'zh-Hans',
      }))['wouldImport'],
      1,
    );
    expect(
      (await call(const <String, Object?>{'language': 'zh'}))['wouldImport'],
      2,
    );

    // ko：命中 srt-ko('오디오') 与 music('사랑') 共 2 条
    expect(
      (await call(const <String, Object?>{'language': 'ko'}))['wouldImport'],
      2,
    );
  });

  test('按起止时间筛选 + 来源筛选 + 组合筛选 + 预览与确认一致 + 不带筛选兼容全量', () async {
    final FushiDatabase db = await _openDb();
    final _FakeSrsStore store = _FakeSrsStore();

    await _insertBook(db, bookKey: 'jp-book', language: 'ja');
    await _insertBook(db, bookKey: 'en-book', language: 'en');
    await db
        .into(db.videoBooks)
        .insert(
          VideoBooksCompanion.insert(
            bookUid: 'jp-vid',
            title: 'JP Vid',
            videoPath: StoredPath.external('/v/jp.mkv'),
            language: const Value<String?>('ja'),
          ),
        );

    final int d1End = DateTime(2026, 9, 2).millisecondsSinceEpoch - 1;
    final int d2Start = DateTime(2026, 9, 2).millisecondsSinceEpoch;
    final int d3End = DateTime(2026, 9, 4).millisecondsSinceEpoch - 1;
    final int d4Start = DateTime(2026, 9, 4).millisecondsSinceEpoch;

    await _insertMined(
      db,
      expression: '前日',
      source: 'book',
      bookKey: 'jp-book',
      createdAt: d1End,
      dateKey: '2026-09-01',
    );
    await _insertMined(
      db,
      expression: '初日書',
      source: 'book',
      bookKey: 'jp-book',
      createdAt: d2Start,
      dateKey: '2026-09-02',
    );
    await _insertMined(
      db,
      expression: '初日英',
      source: 'book',
      bookKey: 'en-book',
      createdAt: d2Start + 1000,
      dateKey: '2026-09-02',
    );
    await _insertMined(
      db,
      expression: '末日動画',
      source: 'video',
      bookKey: 'jp-vid',
      createdAt: d3End,
      dateKey: '2026-09-03',
    );
    // 词形为空的记录落在时间窗内：计入 matched 与 skipped，不计入 wouldImport。
    await _insertMined(
      db,
      expression: '   ',
      source: 'video',
      bookKey: 'jp-vid',
      createdAt: d3End - 10,
      dateKey: '2026-09-03',
    );
    await _insertMined(
      db,
      expression: '翌日',
      source: 'book',
      bookKey: 'jp-book',
      createdAt: d4Start,
      dateKey: '2026-09-04',
    );

    final CtlRoute route = buildSrsMinedImportCtlRoutesFor(
      srs: SrsCtlDeps(
        store: () async => store,
        gates: OpGates.fake(moduleOn: (ModuleId _) => true),
      ),
      database: () => db,
      lapisFieldId: _fakeFieldId,
    ).single;
    Future<Map<String, Object?>> call(Map<String, Object?> body) async =>
        (await route.invoke(
              CtlCall(method: 'POST', path: kSrsMinedImportCtlPath, body: body),
            ))!
            as Map<String, Object?>;

    // 1. 纯日期范围 2026-09-02..2026-09-03：精确含起止全天（排除 d1End 与 d4Start）
    final Map<String, Object?> timePreview = await call(const <String, Object?>{
      'since': '2026-09-02',
      'until': '2026-09-03',
    });
    expect(timePreview['dryRun'], isTrue);
    expect(timePreview['total'], 6);
    expect(timePreview['matched'], 4);
    expect(timePreview['excluded'], 2);
    expect(timePreview['wouldImport'], 3);
    expect(timePreview['skipped'], 1);
    expect(store.byGuid, isEmpty);

    // 2. 组合筛选（语言 ja + 日期 2026-09-02..2026-09-03 + 来源 video）
    final Map<String, Object?> comboPreview = await call(
      const <String, Object?>{
        'language': 'ja',
        'from': '2026-09-02',
        'to': '2026-09-03',
        'source': 'video',
      },
    );
    expect(comboPreview['wouldImport'], 1);
    expect(comboPreview['skipped'], 1);
    expect(comboPreview['matched'], 2);
    expect(comboPreview['excluded'], 4);
    expect(store.byGuid, isEmpty);

    // 3. 确认执行组合筛选：只写入 '末日動画'
    final Map<String, Object?> comboRun = await call(const <String, Object?>{
      'language': 'ja',
      'since': '2026-09-02',
      'until': '2026-09-03',
      'source': 'video',
      'confirm': true,
    });
    expect(comboRun['dryRun'], isFalse);
    expect(comboRun['imported'], 1);
    expect(comboRun['skipped'], 1);
    expect(store.expressions, <String>['末日動画']);

    // 4. 重复预览：已导入的那条现在算进 skipped，wouldImport=0
    final Map<String, Object?> comboAgain = await call(const <String, Object?>{
      'language': 'ja',
      'since': '2026-09-02',
      'until': '2026-09-03',
      'source': 'video',
    });
    expect(comboAgain['wouldImport'], 0);
    expect(comboAgain['skipped'], 2);

    // 5. 不带任何筛选参数：先预览全部剩余，再 confirm 导入全部历史（兼容既有行为）
    final Map<String, Object?> allPreview = await call(
      const <String, Object?>{},
    );
    expect(allPreview['dryRun'], isTrue);
    expect(allPreview['total'], 6);
    expect(allPreview['matched'], 6);
    expect(allPreview['excluded'], 0);
    expect(allPreview['wouldImport'], 4);
    expect(allPreview['skipped'], 2);

    final Map<String, Object?> allRun = await call(const <String, Object?>{
      'confirm': true,
    });
    expect(allRun['dryRun'], isFalse);
    expect(allRun['imported'], 4);
    expect(allRun['skipped'], 2);
    expect(allRun['excluded'], 0);
    expect(store.expressions.toSet(), <String>{
      '前日',
      '初日書',
      '初日英',
      '末日動画',
      '翌日',
    });
  });

  test('带时区 ISO-8601 与整数毫秒时间戳筛选精确命中边界', () async {
    final FushiDatabase db = await _openDb();
    final _FakeSrsStore store = _FakeSrsStore();
    final int t0 = DateTime.utc(2026, 9, 5, 10, 0).millisecondsSinceEpoch;
    final int t1 = DateTime.utc(2026, 9, 5, 12, 0).millisecondsSinceEpoch;
    final int t2 = DateTime.utc(2026, 9, 5, 14, 0).millisecondsSinceEpoch;

    await _insertMined(db, expression: 'a', source: 'book', createdAt: t0);
    await _insertMined(db, expression: 'b', source: 'book', createdAt: t1);
    await _insertMined(db, expression: 'c', source: 'book', createdAt: t2);

    final CtlRoute route = buildSrsMinedImportCtlRoutesFor(
      srs: SrsCtlDeps(
        store: () async => store,
        gates: OpGates.fake(moduleOn: (ModuleId _) => true),
      ),
      database: () => db,
      lapisFieldId: _fakeFieldId,
    ).single;

    final Object? res = await route.invoke(
      CtlCall(
        method: 'POST',
        path: kSrsMinedImportCtlPath,
        body: const <String, Object?>{
          'since': '2026-09-05T12:00:00Z',
          'until': '2026-09-05T20:00:00+08:00',
          'confirm': true,
        },
      ),
    );
    expect((res! as Map<String, Object?>)['imported'], 1);
    expect(store.expressions, <String>['b']);

    // 毫秒时间戳边界
    final Object? msRes = await route.invoke(
      CtlCall(
        method: 'POST',
        path: kSrsMinedImportCtlPath,
        body: <String, Object?>{'since': t2, 'until': t2},
      ),
    );
    expect((msRes! as Map<String, Object?>)['wouldImport'], 1);
  });

  test('非法时间、起止倒置、冲突参数、空或非法语言/来源、dryRun=false 无 confirm 一律 400 且零写入', () async {
    final FushiDatabase db = await _openDb();
    final _FakeSrsStore store = _FakeSrsStore();
    await _insertMined(
      db,
      expression: '雪',
      reading: 'ゆき',
      source: 'book',
      createdAt: DateTime.utc(2026, 9, 1).millisecondsSinceEpoch,
    );

    final CtlRoute route = buildSrsMinedImportCtlRoutesFor(
      srs: SrsCtlDeps(
        store: () async => store,
        gates: OpGates.fake(moduleOn: (ModuleId _) => true),
      ),
      database: () => db,
      lapisFieldId: _fakeFieldId,
    ).single;
    Future<Object?> call(Map<String, Object?> body) => route.invoke(
      CtlCall(method: 'POST', path: kSrsMinedImportCtlPath, body: body),
    );

    final List<Map<String, Object?>> badBodies = <Map<String, Object?>>[
      const <String, Object?>{'since': 'not-a-date', 'confirm': true},
      const <String, Object?>{'since': '2026-02-30', 'confirm': true},
      const <String, Object?>{'until': '', 'confirm': true},
      const <String, Object?>{'since': -1, 'confirm': true},
      const <String, Object?>{
        'since': '2026-09-10',
        'until': '2026-09-01',
        'confirm': true,
      },
      const <String, Object?>{
        'since': '2026-09-01',
        'from': '2026-09-01',
        'confirm': true,
      },
      const <String, Object?>{
        'until': '2026-09-05',
        'to': '2026-09-05',
        'confirm': true,
      },
      const <String, Object?>{'language': '', 'confirm': true},
      const <String, Object?>{'language': 'und', 'confirm': true},
      const <String, Object?>{'language': 123, 'confirm': true},
      const <String, Object?>{'languages': <String>[], 'confirm': true},
      const <String, Object?>{
        'languages': <String>['ja', ''],
        'confirm': true,
      },
      const <String, Object?>{'source': 'podcast', 'confirm': true},
      const <String, Object?>{'source': '', 'confirm': true},
      const <String, Object?>{'sources': <String>[], 'confirm': true},
      const <String, Object?>{'dryRun': false},
    ];

    for (final Map<String, Object?> body in badBodies) {
      await expectLater(() => call(body), _badRequest(), reason: '$body');
    }
    expect(store.byGuid, isEmpty);
  });

  test('模块关闭时返回 422', () async {
    final FushiDatabase db = await _openDb();
    final _FakeSrsStore store = _FakeSrsStore();
    final CtlRoute route = buildSrsMinedImportCtlRoutesFor(
      srs: SrsCtlDeps(
        store: () async => store,
        gates: OpGates.fake(moduleOn: (ModuleId _) => false),
      ),
      database: () => db,
      lapisFieldId: _fakeFieldId,
    ).single;
    await expectLater(
      () => route.invoke(
        const CtlCall(
          method: 'POST',
          path: kSrsMinedImportCtlPath,
          body: <String, Object?>{'language': 'ja'},
        ),
      ),
      throwsA(
        isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 422),
      ),
    );
  });
}
