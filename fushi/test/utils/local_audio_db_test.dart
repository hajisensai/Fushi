import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:fushi/src/utils/misc/local_audio_db.dart';

void main() {
  late Directory dir;
  late String dbPath;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fushi_local_audio');
    dbPath = '${dir.path}/audio.db';
    final Database db = sqlite3.open(dbPath);
    db.execute(
      'CREATE TABLE entries (expression TEXT, reading TEXT, file TEXT, source TEXT)',
    );
    db.execute('CREATE TABLE android (file TEXT, source TEXT, data BLOB)');
    db.execute("INSERT INTO entries VALUES ('勉強','べんきょう','a.mp3','src1')");
    final PreparedStatement stmt = db.prepare(
      'INSERT INTO android (file, source, data) VALUES (?,?,?)',
    );
    stmt.execute(<Object?>[
      'a.mp3',
      'src1',
      Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
    ]);
    stmt.dispose();
    db.dispose();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('extracts the matching blob to an .mp3 file', () {
    final String? path = LocalAudioDb.queryAndExtract(
      dbPaths: <String>[dbPath],
      expression: '勉強',
      reading: 'べんきょう',
      cacheDir: dir,
    );
    expect(path, isNotNull);
    expect(path!.endsWith('.mp3'), isTrue);
    expect(File(path).readAsBytesSync(), <int>[1, 2, 3, 4, 5]);
  });

  test('falls back to an expression-only match when the reading differs', () {
    final String? path = LocalAudioDb.queryAndExtract(
      dbPaths: <String>[dbPath],
      expression: '勉強',
      reading: 'WRONG',
      cacheDir: dir,
    );
    expect(path, isNotNull);
    expect(File(path!).readAsBytesSync(), <int>[1, 2, 3, 4, 5]);
  });

  test('returns null when the expression is absent', () {
    expect(
      LocalAudioDb.queryAndExtract(
        dbPaths: <String>[dbPath],
        expression: 'なし',
        reading: '',
        cacheDir: dir,
      ),
      isNull,
    );
  });

  test('returns null for a non-existent db path without throwing', () {
    expect(
      LocalAudioDb.queryAndExtract(
        dbPaths: <String>['/no/such/audio.db'],
        expression: '勉強',
        reading: '',
        cacheDir: dir,
      ),
      isNull,
    );
  });

  test('listSources returns the distinct sources in the db', () async {
    final Database db = sqlite3.open(dbPath);
    db.execute("INSERT INTO entries VALUES ('猫','ねこ','c.mp3','nhk16')");
    db.execute("INSERT INTO entries VALUES ('猫','ねこ','d.mp3','forvo')");
    db.dispose();

    final List<String> sources = await LocalAudioDb.listSources(dbPath);
    expect(sources.toSet(), <String>{'src1', 'nhk16', 'forvo'});
  });

  test(
    'BUG-6481: listSources tells a broken or missing library from an empty one',
    () async {
      Matcher unavailable(LocalAudioUnavailableReason reason) => throwsA(
        isA<LocalAudioUnavailableError>().having(
          (LocalAudioUnavailableError e) => e.reason,
          'reason',
          reason,
        ),
      );
      final Database db = sqlite3.open(dbPath);
      db.execute('CREATE TABLE filler (data BLOB)');
      for (int i = 0; i < 64; i++) {
        db.execute('INSERT INTO filler VALUES (randomblob(4096))');
      }
      db.dispose();
      final String torn = '${dir.path}/torn.db';
      final List<int> whole = File(dbPath).readAsBytesSync();
      File(torn).writeAsBytesSync(whole.sublist(0, whole.length ~/ 3));
      final String bare = '${dir.path}/bare.db';
      sqlite3.open(bare)
        ..execute('CREATE TABLE entries (source TEXT)')
        ..dispose();
      final String junk = '${dir.path}/junk.db';
      File(junk).writeAsStringSync('not a database at all, just some text');

      await expectLater(
        LocalAudioDb.listSources(''),
        unavailable(LocalAudioUnavailableReason.missing),
      );
      await expectLater(
        LocalAudioDb.listSources('${dir.path}/gone.db'),
        unavailable(LocalAudioUnavailableReason.missing),
      );
      await expectLater(
        LocalAudioDb.listSources(junk),
        unavailable(LocalAudioUnavailableReason.damaged),
      );
      await expectLater(
        LocalAudioDb.listSources(torn),
        unavailable(LocalAudioUnavailableReason.damaged),
      );
      expect(await LocalAudioDb.listSources(bare), isEmpty);
      // 查词同样要分得清「库坏了」与「没有这个词」。
      expect(
        () => LocalAudioDb.queryMeta(torn, '猫', 'ねこ'),
        unavailable(LocalAudioUnavailableReason.damaged),
      );
    },
  );

  test('queryMeta honors the source priority order', () {
    final Database db = sqlite3.open(dbPath);
    // 同一词在两个来源下都有音频。
    db.execute("INSERT INTO entries VALUES ('猫','ねこ','nhk.mp3','nhk16')");
    db.execute("INSERT INTO entries VALUES ('猫','ねこ','forvo.mp3','forvo')");
    db.dispose();

    // forvo 优先 → 选 forvo
    expect(
      LocalAudioDb.queryMeta(
        dbPath,
        '猫',
        'ねこ',
        order: <String>['forvo', 'nhk16'],
      )?.source,
      'forvo',
    );
    // nhk16 优先 → 选 nhk16
    expect(
      LocalAudioDb.queryMeta(
        dbPath,
        '猫',
        'ねこ',
        order: <String>['nhk16', 'forvo'],
      )?.source,
      'nhk16',
    );
  });

  test('queryMeta skips sources absent from order (disabled)', () {
    final Database db = sqlite3.open(dbPath);
    db.execute("INSERT INTO entries VALUES ('猫','ねこ','nhk.mp3','nhk16')");
    db.execute("INSERT INTO entries VALUES ('猫','ねこ','forvo.mp3','forvo')");
    db.dispose();

    // 只启用 nhk16（forvo 禁用，不在 order）→ 即便 forvo 也命中，也只返回 nhk16
    expect(
      LocalAudioDb.queryMeta(
        dbPath,
        '猫',
        'ねこ',
        order: <String>['nhk16'],
      )?.source,
      'nhk16',
    );
    // 所有命中来源都不在 order → null
    expect(
      LocalAudioDb.queryMeta(dbPath, '猫', 'ねこ', order: <String>['oald10']),
      isNull,
    );
  });

  test('queryMetaAll lists every enabled sub-source, priority-ordered', () {
    // 「选择音频源」菜单：一个 android.db 里 forvo / nhk16 / jpod 都有这个词时，
    // 只回一条（queryMeta）的话菜单里永远只露出一个子来源。
    final Database db = sqlite3.open(dbPath);
    db.execute("INSERT INTO entries VALUES ('猫','ねこ','nhk.mp3','nhk16')");
    db.execute("INSERT INTO entries VALUES ('猫','ねこ','a/f1.mp3','forvo')");
    db.execute("INSERT INTO entries VALUES ('猫','ねこ','jpod.mp3','jpod')");
    db.execute("INSERT INTO entries VALUES ('猫','ねこ','b/f2.mp3','forvo')");
    db.dispose();

    final List<({String file, String source})> all = LocalAudioDb.queryMetaAll(
      dbPath,
      '猫',
      'ねこ',
      order: <String>['forvo', 'nhk16'],
    );
    // jpod 不在 order（禁用）→ 不列；同级 forvo 保持库内顺序。
    expect(all.map((m) => m.file).toList(), <String>[
      'a/f1.mp3',
      'b/f2.mp3',
      'nhk.mp3',
    ]);
    // 首项就是单条查询会挑的那条（单击 ♪ 播的默认）。
    expect(
      LocalAudioDb.queryMeta(
        dbPath,
        '猫',
        'ねこ',
        order: <String>['forvo', 'nhk16'],
      )?.file,
      all.first.file,
    );
    // order 为空：全部命中，库内顺序。
    expect(LocalAudioDb.queryMetaAll(dbPath, '猫', 'ねこ').length, 4);
    expect(LocalAudioDb.queryMetaAll(dbPath, '狗', 'いぬ'), isEmpty);
  });

  // 应用内反馈 Dd9HikrfRx：Yomitan 本地音频库（local-audio-yomichan 生成的
  // android.db）里 forvo 子来源的 reading 列全是 NULL（Forvo 不给读音，实测真库
  // 85791 行全 NULL）。旧查询 `reading = ?` 只要 nhk16 / jpod 有一行读音精确命中，
  // forvo 的 NULL 行就整体被排除、也不再走回落 → 日语词菜单里永远没有 Forvo。
  group(
    'rows without a reading (forvo) still match an exact-reading lookup',
    () {
      setUp(() {
        final Database db = sqlite3.open(dbPath);
        db.execute("INSERT INTO entries VALUES ('猫','ねこ','nhk.mp3','nhk16')");
        db.execute("INSERT INTO entries VALUES ('猫',NULL,'a/猫.mp3','forvo')");
        db.execute("INSERT INTO entries VALUES ('猫','びょう','x.mp3','jpod')");
        db.dispose();
      });

      test('queryMetaAll lists the NULL-reading forvo row too', () {
        expect(
          LocalAudioDb.queryMetaAll(
            dbPath,
            '猫',
            'ねこ',
            order: <String>['nhk16', 'forvo', 'jpod'],
          ).map((m) => m.file).toList(),
          <String>['nhk.mp3', 'a/猫.mp3'],
          reason: '读音不同的 jpod 行不算命中；无读音的 forvo 行算',
        );
      });

      test('queryMeta can pick forvo when it is the top priority', () {
        expect(
          LocalAudioDb.queryMeta(
            dbPath,
            '猫',
            'ねこ',
            order: <String>['forvo', 'nhk16'],
          )?.source,
          'forvo',
        );
        expect(
          LocalAudioDb.queryMeta(
            dbPath,
            '猫',
            'ねこ',
            order: <String>['nhk16', 'forvo'],
          )?.source,
          'nhk16',
        );
      });

      test('without an order the exact-reading row comes before NULL rows', () {
        expect(
          LocalAudioDb.queryMetaAll(
            dbPath,
            '猫',
            'ねこ',
          ).map((m) => m.file).toList(),
          <String>['nhk.mp3', 'a/猫.mp3'],
        );
        expect(LocalAudioDb.queryMeta(dbPath, '猫', 'ねこ')?.file, 'nhk.mp3');
      });

      test('NULL-reading rows alone still answer the lookup', () {
        final Database db = sqlite3.open(dbPath);
        db.execute("INSERT INTO entries VALUES ('犬',NULL,'b/犬.mp3','forvo')");
        db.execute("INSERT INTO entries VALUES ('犬','けん','k.mp3','jpod')");
        db.dispose();
        expect(
          LocalAudioDb.queryMetaAll(
            dbPath,
            '犬',
            'いぬ',
          ).map((m) => m.file).toList(),
          <String>['b/犬.mp3'],
          reason: '有可用行（无读音）就不再回落到读音不符的 jpod 行',
        );
      });

      test('an empty reading does not filter by reading at all', () {
        expect(
          LocalAudioDb.queryMetaAll(
            dbPath,
            '猫',
            '',
          ).map((m) => m.file).toList(),
          <String>['nhk.mp3', 'a/猫.mp3', 'x.mp3'],
          reason: '读音为空（制卡增强取卡片字段可能为空）时不能只剩 NULL 读音的 forvo 行',
        );
      });
    },
  );

  test('queryMeta with empty order keeps first-match behavior', () {
    expect(LocalAudioDb.queryMeta(dbPath, '勉強', 'べんきょう')?.source, 'src1');
  });

  test('uses the .opus extension when the file name ends in .opus', () {
    final Database db = sqlite3.open(dbPath);
    db.execute("INSERT INTO entries VALUES ('opusword','','b.opus','src1')");
    final PreparedStatement stmt = db.prepare(
      'INSERT INTO android (file, source, data) VALUES (?,?,?)',
    );
    stmt.execute(<Object?>[
      'b.opus',
      'src1',
      Uint8List.fromList(<int>[9, 9, 9]),
    ]);
    stmt.dispose();
    db.dispose();

    final String? path = LocalAudioDb.queryAndExtract(
      dbPaths: <String>[dbPath],
      expression: 'opusword',
      reading: '',
      cacheDir: dir,
    );
    expect(path, isNotNull);
    expect(path!.endsWith('.opus'), isTrue);
  });

  // BUG-779：导入把关。isUsableAudioSource 是唯一真值判据。
  group('isUsableAudioSource', () {
    test('accepts a real audio db (entries + android with a row)', () {
      expect(LocalAudioDb.isUsableAudioSource(dbPath), isTrue);
    });

    test('rejects a non-existent path', () {
      expect(LocalAudioDb.isUsableAudioSource('/no/such/audio.db'), isFalse);
    });

    test('rejects a non-sqlite file (a zip / backup zip / junk)', () {
      final String junk = '${dir.path}/junk.zip';
      // PK\x03\x04 = ZIP 魔数 + 垃圾字节：sqlite3 首个 query 会抛「not a database」。
      File(junk).writeAsBytesSync(
        Uint8List.fromList(<int>[0x50, 0x4b, 0x03, 0x04, 9, 9, 9, 9]),
      );
      expect(LocalAudioDb.isUsableAudioSource(junk), isFalse);
    });

    test('rejects a valid sqlite db that lacks the audio schema', () {
      final String other = '${dir.path}/other.db';
      final Database db = sqlite3.open(other);
      db.execute('CREATE TABLE foo (a TEXT)');
      db.execute("INSERT INTO foo VALUES ('x')");
      db.dispose();
      expect(LocalAudioDb.isUsableAudioSource(other), isFalse);
    });

    test('rejects an audio db whose android table has no rows (empty)', () {
      final String empty = '${dir.path}/empty.db';
      final Database db = sqlite3.open(empty);
      db.execute(
        'CREATE TABLE entries '
        '(expression TEXT, reading TEXT, file TEXT, source TEXT)',
      );
      db.execute('CREATE TABLE android (file TEXT, source TEXT, data BLOB)');
      db.dispose(); // 结构对但没有任何音频行
      expect(LocalAudioDb.isUsableAudioSource(empty), isFalse);
    });
  });

  test('extractBlob keeps different local audio blobs on different paths', () {
    final Database db = sqlite3.open(dbPath);
    db.execute("INSERT INTO entries VALUES ('other','','b.mp3','src1')");
    final PreparedStatement stmt = db.prepare(
      'INSERT INTO android (file, source, data) VALUES (?,?,?)',
    );
    stmt.execute(<Object?>[
      'b.mp3',
      'src1',
      Uint8List.fromList(<int>[8, 7, 6]),
    ]);
    stmt.dispose();
    db.dispose();

    final String? first = LocalAudioDb.extractBlob(
      dbPath: dbPath,
      file: 'a.mp3',
      source: 'src1',
      cacheDir: dir,
    );
    final String? second = LocalAudioDb.extractBlob(
      dbPath: dbPath,
      file: 'b.mp3',
      source: 'src1',
      cacheDir: dir,
    );

    expect(first, isNotNull);
    expect(second, isNotNull);
    expect(first, isNot(second));
    expect(File(first!).readAsBytesSync(), <int>[1, 2, 3, 4, 5]);
    expect(File(second!).readAsBytesSync(), <int>[8, 7, 6]);
  });

  // 性能/并发根因守卫（索引挪到绑定期）：
  // * 索引由 ensureIndexes 在绑定库列表时一次性补齐（对齐 Android
  //   TtsChannelHandler 的做法），否则 WHERE expression=? 退回全表扫描
  //   （数十万行时每次查词几百 ms＝「查词发音特别慢」）。
  // * 查询路径（queryMeta / extractBlob）必须只读打开、零 DDL——否则与弹窗
  //   独立 isolate 并发时抢 readWrite 句柄，失败被 catch 吞成 null＝「暂无发音」。
  group('index creation lives in ensureIndexes, not the query path', () {
    bool hasIndex(String name) {
      final Database probe = sqlite3.open(dbPath, mode: OpenMode.readOnly);
      try {
        return probe.select(
          "SELECT name FROM sqlite_master WHERE type='index' AND name=?",
          <Object?>[name],
        ).isNotEmpty;
      } finally {
        probe.dispose();
      }
    }

    test('ensureIndexes builds both query indexes and is idempotent', () async {
      expect(
        hasIndex('idx_entries_expr_read'),
        isFalse,
        reason: 'setUp 建的库本无索引',
      );
      expect(hasIndex('idx_android_file_source'), isFalse);
      await LocalAudioDb.ensureIndexes(dbPath);
      expect(
        hasIndex('idx_entries_expr_read'),
        isTrue,
        reason: 'entries(expression,reading) 索引必须被建，消除全表扫描',
      );
      expect(hasIndex('idx_android_file_source'), isTrue);
      // 幂等：重复调用不抛、索引仍在（CREATE INDEX IF NOT EXISTS）。
      await LocalAudioDb.ensureIndexes(dbPath);
      expect(hasIndex('idx_entries_expr_read'), isTrue);
      expect(hasIndex('idx_android_file_source'), isTrue);
    });

    test('ensureIndexes tolerates a db missing one of the tables', () async {
      final String partial = '${dir.path}/android_only.db';
      final Database db = sqlite3.open(partial);
      db.execute('CREATE TABLE android (file TEXT, source TEXT, data BLOB)');
      db.dispose();
      await LocalAudioDb.ensureIndexes(partial); // entries 缺失：不抛
      final Database probe = sqlite3.open(partial, mode: OpenMode.readOnly);
      try {
        expect(
          probe.select(
            "SELECT name FROM sqlite_master WHERE type='index' AND name=?",
            <Object?>['idx_android_file_source'],
          ).isNotEmpty,
          isTrue,
          reason: '另一条 DDL 不被缺表的那条牵连',
        );
      } finally {
        probe.dispose();
      }
    });

    test('ensureIndexes on a missing path is a no-op (no throw)', () async {
      await LocalAudioDb.ensureIndexes('${dir.path}/no_such.db');
      await LocalAudioDb.ensureIndexes('');
    });

    test('queryMeta / extractBlob never create indexes (read-only path)', () {
      expect(
        LocalAudioDb.queryMeta(dbPath, '勉強', 'べんきょう'),
        isNotNull,
        reason: '无索引的库查询仍必须成功（只是慢）',
      );
      LocalAudioDb.extractBlob(
        dbPath: dbPath,
        file: 'a.mp3',
        source: 'src1',
        cacheDir: dir,
      );
      expect(
        hasIndex('idx_entries_expr_read'),
        isFalse,
        reason: '查询路径不得再有任何 DDL：索引只归 ensureIndexes 建',
      );
      expect(hasIndex('idx_android_file_source'), isFalse);
    });

    test(
      'query path succeeds after indexes exist (readOnly still works)',
      () async {
        await LocalAudioDb.ensureIndexes(dbPath);
        expect(LocalAudioDb.queryMeta(dbPath, '勉強', 'べんきょう')?.file, 'a.mp3');
      },
    );
  });
}
