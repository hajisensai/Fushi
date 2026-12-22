// v187 的两段各自造一个 186 形状的库（新装库只拆掉本段的列、user_version 置 186），升级后核对：
// - 段 1 `web_mine_queue.primary_subtitle` / `secondary_subtitle` 补齐、存量行一个不丢且新列为 NULL；
//   新列可写可读；
// - 段 2 `galgames.cover_origin`：存量封面原样、来源是 NULL（来源没记录，fail closed）；再开一次
//   不出错（台阶按列存在性守卫，可重跑）；新列经类型化写口与指针成对往返。
// - 段 3（BUG-5878）：库里各种写法的根外路径（`fushi-ext:`）收成规范形，JSON 形态列里的元素
//   同样；撞键时唯一键列（`video_file_specs`）按清单留最近探测的那行，非唯一列
//   （`video_books`）两行都留、一条不删；`idx_video_books_video_path` 建好、按路径查走索引；
//   再跑一遍不改任何值（幂等）。
// - 段 5（BUG-5955 同类，#4880）：删有声书漏下的配对行——没有 audiobooks 行、名下全是配对行、
//   登记的音频都在这个身份的派生持久目录里且都不在了的身份整个删掉（含从对端下载、uid 是对端
//   键的配对行）；音频还在的愈合态、还有 audiobooks 行的、引用导入（音频在目录外）的、独立
//   字幕书一律不动；宿主没登记有声书区域时什么都不删；再跑一遍不再删。
// - 段 6：`favorite_sentences` / `favorite_words` 的 `primary_subtitle` / `secondary_subtitle` 补齐、
//   存量收藏一个不丢且新列为 NULL（不回填）；新列可写可读；再开不出错。
// - 段 7（拍板台 pr4882b）：`srt_books.cues_not_split_files_json` 补齐、存量字幕书一个不丢且新列
//   为 NULL（不回填）；新列可写可读；再开不出错。
// - 段 8（拍板台 pr4608-chain）：`item_images` / `media_images` 的 `user_chosen` 补齐、存量附加图
//   记为刮削（false）；新列可写可读；再开不出错。
// - 段 11（拍板台 N1s4veFrjT）：`video_subtitle_text_overrides.edited_end_ms` 补齐、存量手改
//   字幕一个不丢且新列为 NULL（终点没改过）；新列可写可读；再开不出错。
// - 段 12（拍板台 pr5240a）：`mined_sentences.anki_collection` 补齐、存量制卡历史一个不丢、
//   note id 原样、收藏为 NULL（不知道是哪份收藏，只读）；新列经 addMinedSentence 成对往返；
//   再开不出错。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';

Future<int> _userVersion(FushiDatabase db) async =>
    (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
      'user_version',
    );

Future<Set<String>> _columns(FushiDatabase db, String table) async => <String>{
  for (final QueryRow row
      in await db.customSelect('PRAGMA table_info("$table")').get())
    row.read<String>('name'),
};

Future<void> _downgradeTo186(FushiDatabase db) async {
  await db.customStatement(
    'ALTER TABLE web_mine_queue DROP COLUMN primary_subtitle',
  );
  await db.customStatement(
    'ALTER TABLE web_mine_queue DROP COLUMN secondary_subtitle',
  );
  await db.customStatement('PRAGMA user_version = 186');
}

Future<void> _queueRow(FushiDatabase db, String sentence) => db.customStatement(
  'INSERT INTO web_mine_queue (book_uid, video_key, href, cue_start_ms, '
  'cue_end_ms, sentence, cue_sentence, fields_json, created_at) '
  "VALUES ('video/stream/a', '/watch/1', 'https://x/watch/1', 1000, 2000, "
  "?, ?, '{}', 1)",
  <Object?>[sentence, sentence],
);

void main() {
  group('段 1：网页档制卡队列字幕原文', _webMineQueueSubtitleColumns);
  group('段 2：游戏封面来源', _galgameCoverOrigin);
  group('段 3：根外路径规范形 + video_books(video_path) 索引', _externalPathCanonical);
  group('段 5：删有声书漏下的配对行', _orphanedPairedSrtRows);
  group('段 6：收藏句 / 收藏词主 / 副字幕原文', _favoriteSubtitleColumns);
  group('段 7：字幕书「cue 没能分到各音频文件」', _srtCuesNotSplitColumn);
  group('段 11：手改字幕的终点', _subtitleOverrideEndColumn);
  group('段 12：制卡历史的笔记收藏', _minedSentenceAnkiCollection);
  group('段 8：附加图来源锁', _imageUserChosenColumns);
}

void _webMineQueueSubtitleColumns() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v187_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('DDL：web_mine_queue 主 / 副字幕原文列补齐，存量行不丢、新列为空；新列往返', () async {
    final FushiDatabase seed = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    await _queueRow(seed, '一行目');
    await _queueRow(seed, '二行目');
    await _downgradeTo186(seed);
    expect(
      await _columns(seed, 'web_mine_queue'),
      isNot(contains('primary_subtitle')),
    );
    await seed.close();

    final FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    addTearDown(db.close);
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    expect(
      await _columns(db, 'web_mine_queue'),
      containsAll(<String>['primary_subtitle', 'secondary_subtitle']),
    );
    final List<WebMineQueueRow> rows = await db.select(db.webMineQueue).get();
    expect(rows.map((WebMineQueueRow r) => r.sentence).toList(), <String>[
      '一行目',
      '二行目',
    ]);
    for (final WebMineQueueRow r in rows) {
      expect(r.primarySubtitle, isNull);
      expect(r.secondarySubtitle, isNull);
    }

    final int id = await db
        .into(db.webMineQueue)
        .insert(
          WebMineQueueCompanion.insert(
            bookUid: 'video/stream/a',
            videoKey: '/watch/2',
            href: 'https://x/watch/2',
            cueStartMs: 0,
            cueEndMs: 1,
            sentence: 's',
            fieldsJson: '{}',
            createdAt: 2,
            primarySubtitle: const Value<String?>('主'),
            secondarySubtitle: const Value<String?>('sub'),
          ),
        );
    final WebMineQueueRow row = await (db.select(
      db.webMineQueue,
    )..where(($WebMineQueueTable t) => t.id.equals(id))).getSingle();
    expect(row.primarySubtitle, '主');
    expect(row.secondarySubtitle, 'sub');
  });
}

void _galgameCoverOrigin() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('migration_v187_');
    path = p.join(dir.path, 'test.db');
  });

  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：留给系统临时目录清理。
    }
  });

  test('v186 → v187：游戏封面来源列加上，存量封面来源为 NULL；重开幂等', () async {
    // 指针直接造成根相对形，不依赖本 isolate 注册过存储根。
    final StoredPath cover = StoredPath.inRoot(
      StorageRootId.documents,
      'game_covers/g1.png',
    );
    FushiDatabase db = FushiDatabase.atFile(path);
    await db.upsertGalgame(
      GalgamesCompanion.insert(
        id: 'g1',
        name: 'G1',
        exePath: null,
        workdir: null,
        addedAt: 1,
      ),
    );
    await db.setGalgameCover('g1', path: cover, origin: null);
    await db.close();

    // 退回 v186 的表形：去掉新列，user_version 回拨。
    final raw.Database downgrade = raw.sqlite3.open(path);
    downgrade.execute('ALTER TABLE galgames DROP COLUMN cover_origin');
    downgrade.execute('PRAGMA user_version = 186');
    downgrade.close();

    db = FushiDatabase.atFile(path);
    GalgameRow row = (await db.getGalgame('g1'))!;
    expect(row.coverPath, cover);
    expect(row.coverOrigin, isNull, reason: 'v187 之前的封面分不清是谁定的，不猜');
    await db.setGalgameCover(
      'g1',
      path: cover,
      origin: GalgameCoverOrigin.exeIcon,
    );
    await db.close();

    final raw.Database check = raw.sqlite3.open(path);
    expect(
      check.select('PRAGMA user_version').single.values.single,
      kFushiDbSchemaVersion,
    );
    expect(
      check
          .select("SELECT cover_origin FROM galgames WHERE id = 'g1'")
          .single
          .values
          .single,
      'exe_icon',
      reason: '落库值是冻结的 wire',
    );
    // 未来版本 / 坏值：读成「来源没记录」，不抛。
    check.execute("UPDATE galgames SET cover_origin = 'bogus' WHERE id = 'g1'");
    check.close();

    db = FushiDatabase.atFile(path);
    row = (await db.getGalgame('g1'))!;
    expect(row.coverOrigin, isNull);
    await db.close();
  });
}

void _externalPathCanonical() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('migration_v187_ext_');
    path = p.join(dir.path, 'test.db');
  });

  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：留给系统临时目录清理。
    }
  });

  /// 库里的 `video_books`（book_uid → 原始文本，按 rowid）。
  Map<String, String> videoPaths(raw.Database db) => <String, String>{
    for (final raw.Row r in db.select(
      'SELECT book_uid, video_path FROM video_books ORDER BY rowid',
    ))
      r['book_uid'] as String: r['video_path'] as String,
  };

  /// 把库退回「v186 + 存量写法各异」：删掉新索引，user_version 回拨。
  void downgrade() {
    final raw.Database db = raw.sqlite3.open(path);
    db.execute('DROP INDEX IF EXISTS idx_video_books_video_path');
    db.execute('PRAGMA user_version = 186');
    db.close();
  }

  test('存量根外路径收成规范形；撞键按清单合并、video_books 一行不删；索引建好且被用上；'
      '重跑幂等', () async {
    // 种子：新装库（当前形状）里用裸 SQL 写下 v187 之前各种写法的值——同一个文件的正斜杠 /
    // 反斜杠两种写法各成一行视频（BUG-5878 的症状：后来的写法认不出旧行，又入了一行）。
    final FushiDatabase seed = FushiDatabase.atFile(path);
    Future<void> video(
      String uid,
      String stored, {
      String? list,
    }) => seed.customStatement(
      'INSERT INTO video_books (book_uid, title, video_path, playlist_json) '
      'VALUES (?, ?, ?, ?)',
      <Object?>[uid, uid, stored, list],
    );
    await video('a', 'fushi-ext:D:/Anime/ep01.mkv');
    await video('b', r'fushi-ext:D:\Anime\ep01.mkv');
    await video('c', r'fushi-ext:D:\Anime\.\x\..\ep02.mkv');
    await video('d', 'fushi-ext:/private/var/mobile/x.mp4');
    await video('e', 'fushi-ext://nas/share/ep03.mkv');
    await video('f', 'fushi-root://documents/a.mkv');
    await video(
      'p',
      '',
      list: jsonEncode(<Map<String, Object?>>[
        <String, Object?>{'path': 'fushi-ext:E:/v/./own.mp4'},
        <String, Object?>{'path': 'fushi-root://documents/b.mkv'},
      ]),
    );
    // 唯一键列：同一文件两种写法各一条探测缓存，留最近探测的那条。
    Future<void> spec(String stored, int probedAt) => seed.customStatement(
      'INSERT INTO video_file_specs (file_path, file_size_bytes, '
      'file_modified_at, probed_at, probe_version) VALUES (?, 1, 1, ?, 1)',
      <Object?>[stored, probedAt],
    );
    await spec('fushi-ext:D:/Anime/ep01.mkv', 1);
    await spec(r'fushi-ext:D:\Anime\ep01.mkv', 2);
    await seed.close();
    downgrade();

    FushiDatabase db = FushiDatabase.atFile(path);
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    // 走类型化读口：按规范形等值查，两行都在、表序第一条在前。
    final List<VideoBookRow> hits = await db.videoBooksAtStoredPaths(
      <StoredPath>{StoredPath.external('D:/Anime/ep01.mkv')},
    );
    expect(hits.map((VideoBookRow r) => r.bookUid).toList(), <String>[
      'a',
      'b',
    ]);
    await db.close();

    raw.Database check = raw.sqlite3.open(path);
    final Map<String, String> after = videoPaths(check);
    expect(after, <String, String>{
      'a': r'fushi-ext:D:\Anime\ep01.mkv',
      'b': r'fushi-ext:D:\Anime\ep01.mkv',
      'c': r'fushi-ext:D:\Anime\ep02.mkv',
      'd': 'fushi-ext:/var/mobile/x.mp4',
      'e': r'fushi-ext:\\nas\share\ep03.mkv',
      'f': 'fushi-root://documents/a.mkv',
      'p': '',
    }, reason: 'video_books 没有唯一键：撞写法的两行（各自带进度 / 卡片）都留');
    final String playlist =
        check
                .select(
                  "SELECT playlist_json FROM video_books WHERE book_uid = 'p'",
                )
                .single
                .values
                .single!
            as String;
    expect(
      <String>[
        for (final Object? e in jsonDecode(playlist) as List)
          (e! as Map)['path']! as String,
      ],
      <String>[r'fushi-ext:E:\v\own.mp4', 'fushi-root://documents/b.mkv'],
    );
    final List<raw.Row> specs = check.select(
      'SELECT file_path, probed_at FROM video_file_specs',
    );
    expect(specs.length, 1, reason: '唯一键撞了：同一文件的旧探测缓存并掉');
    expect(specs.single['file_path'], r'fushi-ext:D:\Anime\ep01.mkv');
    expect(specs.single['probed_at'], 2, reason: '清单声明：留最近探测的那条');

    expect(
      check
          .select(
            "SELECT sql FROM sqlite_master WHERE type = 'index' "
            "AND name = 'idx_video_books_video_path'",
          )
          .length,
      1,
    );
    final String plan = check
        .select(
          'EXPLAIN QUERY PLAN SELECT * FROM video_book_entries '
          'WHERE video_path IN (?)',
          <Object?>[r'fushi-ext:D:\Anime\ep01.mkv'],
        )
        .map((raw.Row r) => r['detail'] as String)
        .join('\n');
    expect(plan, contains('idx_video_books_video_path'));
    check.close();

    // 重跑一遍（台阶中途崩溃后下次开库从头跑）：一个值都不变。
    downgrade();
    db = FushiDatabase.atFile(path);
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    await db.close();
    check = raw.sqlite3.open(path);
    expect(videoPaths(check), after);
    expect(
      check.select('SELECT count(*) AS n FROM video_file_specs').single['n'],
      1,
    );
    check.close();
  });
}

void _orphanedPairedSrtRows() {
  late Directory tmp;
  late String docs;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_v187_orphan_');
    docs = p.join(tmp.path, 'docs');
    Directory(docs).createSync(recursive: true);
    Directory(p.join(tmp.path, 'db')).createSync(recursive: true);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  StorageRootTable roots({bool withArea = true}) => StorageRootTable(
    <StorageRootId, String>{StorageRootId.documents: docs},
    managedAreas: withArea
        ? ManagedAreaTable(const <ManagedArea>[
            ManagedArea(
              kAudiobookPersistArea,
              StorageRootId.documents,
              kAudiobookPersistArea,
            ),
          ])
        : null,
  );

  DatabaseHostContext host({bool withArea = true}) =>
      DatabaseHostContext.forTests(
        resolveRoots: () async => roots(withArea: withArea),
      );

  /// 持久目录 `audiobooks/<hash(key)>/<name>` 的逻辑路径；[exists] 时在盘上落一个文件。
  StoredPath persisted(String key, String name, {bool exists = false}) {
    final String rel =
        '$kAudiobookPersistArea/${audiobookPersistDirName(key)}/$name';
    if (exists) {
      File(p.joinAll(<String>[docs, ...rel.split('/')]))
        ..createSync(recursive: true)
        ..writeAsStringSync('AUDIO');
    }
    return StoredPath.inRoot(StorageRootId.documents, rel);
  }

  Future<void> srt(
    FushiDatabase db, {
    required String uid,
    required String bookKey,
    StoredPath? audioRoot,
    List<StoredPathElement>? audio,
  }) => db
      .into(db.srtBooks)
      .insert(
        SrtBooksCompanion.insert(
          uid: uid,
          title: uid,
          srtPath: null,
          importedAt: 1,
          bookKey: Value<String>(bookKey),
          audioRoot: Value<StoredPath?>(audioRoot),
          audioPathsJson: Value<List<StoredPathElement>?>(audio),
        ),
      );

  Future<Set<String>> srtUids(FushiDatabase db) async => <String>{
    for (final SrtBookRow r in await db.select(db.srtBooks).get()) r.uid,
  };

  Future<void> reopenAt186(String dbDir, {bool withArea = true}) async {
    final FushiDatabase seed = FushiDatabase(
      dbDir,
      hostContext: host(withArea: withArea),
    );
    await seed.customStatement('PRAGMA user_version = 186');
    await seed.close();
  }

  test('收掉删有声书漏下的配对行，其余一律不动；再跑不再删', () async {
    final String dbDir = p.join(tmp.path, 'db');
    final FushiDatabase seed = FushiDatabase(dbDir, hostContext: host());
    // 卡住的书：配对行的音频在已被删的持久目录里。
    await srt(
      seed,
      uid: 'srtbook_epub_A',
      bookKey: 'A',
      audio: <StoredPathElement>[persisted('A', 'tts_0.m4a')],
    );
    // 从对端下载的配对行：uid 保留对端键，音频在按 uid 派生的目录里，也都不在了。
    await srt(
      seed,
      uid: 'srtbook_epub_peerKey',
      bookKey: 'F',
      audioRoot: StoredPath.inRoot(
        StorageRootId.documents,
        '$kAudiobookPersistArea/'
        '${audiobookPersistDirName('srtbook_epub_peerKey')}',
      ),
    );
    // 愈合态：只剩配对行，音频还在 → 合法，不动。
    await srt(
      seed,
      uid: 'srtbook_epub_B',
      bookKey: 'B',
      audio: <StoredPathElement>[persisted('B', 'a.m4a', exists: true)],
    );
    // 还有 audiobooks 行 → 不是孤儿。
    await seed
        .into(seed.audiobooks)
        .insert(
          AudiobooksCompanion.insert(
            bookKey: 'C',
            alignmentFormat: 'srt',
            alignmentPath: null,
          ),
        );
    await srt(
      seed,
      uid: 'srtbook_epub_C',
      bookKey: 'C',
      audio: <StoredPathElement>[persisted('C', 'gone.m4a')],
    );
    // 引用导入：音频是用户自己的目录（不在派生持久目录里），即使不在了也不收。
    await srt(
      seed,
      uid: 'srtbook_epub_D',
      bookKey: 'D',
      audio: <StoredPathElement>[
        StoredPath.external(p.join(tmp.path, 'user', 'gone.mp3')),
      ],
    );
    // 独立字幕书：永不命中。
    await srt(
      seed,
      uid: 'srtbook_1',
      bookKey: '',
      audio: <StoredPathElement>[persisted('srtbook_1', 'gone.mp3')],
    );
    // 正文由字幕生成的字幕书（有 bookKey、不是配对行）：不动。
    await srt(
      seed,
      uid: 'srtbook_2',
      bookKey: 'G',
      audio: <StoredPathElement>[persisted('G', 'gone.mp3')],
    );
    await seed.customStatement('PRAGMA user_version = 186');
    await seed.close();

    FushiDatabase db = FushiDatabase(dbDir, hostContext: host());
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    expect(await srtUids(db), <String>{
      'srtbook_epub_B',
      'srtbook_epub_C',
      'srtbook_epub_D',
      'srtbook_1',
      'srtbook_2',
    });
    expect(await db.getAudiobookByBookKey('C'), isNotNull);
    expect(
      await (db.select(
        db.audiobookIdentities,
      )..where((t) => t.audiobookId.equals(audiobookIdForBook('A')))).get(),
      isEmpty,
      reason: '最后一行删掉时身份行由触发器删',
    );
    await db.close();

    // 再跑一遍（台阶中途崩溃后下次开库从头跑）：不再删任何行。
    await reopenAt186(dbDir);
    db = FushiDatabase(dbDir, hostContext: host());
    expect(await srtUids(db), hasLength(5));
    await db.close();
  });

  test('宿主没登记有声书区域（判不了）：什么都不删', () async {
    final String dbDir = p.join(tmp.path, 'db');
    final FushiDatabase seed = FushiDatabase(
      dbDir,
      hostContext: host(withArea: false),
    );
    await srt(
      seed,
      uid: 'srtbook_epub_A',
      bookKey: 'A',
      audio: <StoredPathElement>[persisted('A', 'tts_0.m4a')],
    );
    await seed.customStatement('PRAGMA user_version = 186');
    await seed.close();

    final FushiDatabase db = FushiDatabase(
      dbDir,
      hostContext: host(withArea: false),
    );
    addTearDown(db.close);
    expect(await srtUids(db), <String>{'srtbook_epub_A'});
  });
}

void _favoriteSubtitleColumns() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v187_fav_'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：留给系统临时目录清理。
    }
  });

  const List<String> subtitleColumns = <String>[
    'primary_subtitle',
    'secondary_subtitle',
  ];

  test('DDL：收藏句 / 收藏词主 / 副字幕原文列补齐，存量行不丢、新列为空（不回填）；新列往返；重开幂等', () async {
    final FushiDatabase seed = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    await seed.customStatement(
      'INSERT INTO favorite_sentences (id, sentence, book_title, created_at_us, '
      "book_key, norm_char_offset, norm_char_length, source) VALUES ('hl_1', "
      "'行くぞ', 'Ep1', 1, 'video/a', 1000, 900, 'video')",
    );
    await seed.addFavoriteWord(
      expression: '行く',
      reading: 'いく',
      glossary: 'go',
      sourceType: 'video',
      dateKey: '2026-12-07',
      sentence: '行くぞ',
      normCharOffset: 1000,
      normCharLength: 900,
    );
    // 退回 v186 的表形：去掉本段四列，user_version 回拨。
    for (final String table in <String>[
      'favorite_sentences',
      'favorite_words',
    ]) {
      for (final String column in subtitleColumns) {
        await seed.customStatement('ALTER TABLE $table DROP COLUMN $column');
      }
    }
    await seed.customStatement('PRAGMA user_version = 186');
    expect(
      await _columns(seed, 'favorite_sentences'),
      isNot(contains('primary_subtitle')),
    );
    expect(
      await _columns(seed, 'favorite_words'),
      isNot(contains('secondary_subtitle')),
    );
    await seed.close();

    FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    for (final String table in <String>[
      'favorite_sentences',
      'favorite_words',
    ]) {
      expect(await _columns(db, table), containsAll(subtitleColumns));
    }
    final FavoriteSentenceRow sentence = await db
        .select(db.favoriteSentences)
        .getSingle();
    expect(sentence.sentence, '行くぞ');
    expect(sentence.normCharOffset, 1000);
    expect(sentence.primarySubtitle, isNull, reason: '存量不回填');
    expect(sentence.secondarySubtitle, isNull);
    final FavoriteWordRow word = await db.select(db.favoriteWords).getSingle();
    expect(word.expression, '行く');
    expect(word.sentence, '行くぞ');
    expect(word.primarySubtitle, isNull, reason: '存量不回填');
    expect(word.secondarySubtitle, isNull);

    // 新列可写可读：收藏词经写口冻结，空串归成 NULL。
    await db.addFavoriteWord(
      expression: '来る',
      reading: 'くる',
      glossary: 'come',
      sourceType: 'video',
      dateKey: '2026-12-07',
      sentence: '来たぞ',
      primarySubtitle: '来たぞ',
      secondarySubtitle: '',
    );
    await db.customStatement(
      'UPDATE favorite_sentences SET primary_subtitle = ?, '
      "secondary_subtitle = ? WHERE id = 'hl_1'",
      <Object?>['行くぞ', "Let's go"],
    );
    await db.close();

    // 再开一次：台阶按列存在性守卫、不重跑也不出错，写进去的值还在。
    db = FushiDatabase(tmp.path, hostContext: DatabaseHostContext.forTests());
    addTearDown(db.close);
    final FavoriteWordRow fresh = await (db.select(
      db.favoriteWords,
    )..where(($FavoriteWordsTable t) => t.expression.equals('来る'))).getSingle();
    expect(fresh.primarySubtitle, '来たぞ');
    expect(fresh.secondarySubtitle, isNull);
    final FavoriteSentenceRow updated = await db
        .select(db.favoriteSentences)
        .getSingle();
    expect(updated.primarySubtitle, '行くぞ');
    expect(updated.secondarySubtitle, "Let's go");
  });
}

void _srtCuesNotSplitColumn() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v187_srt_'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：留给系统临时目录清理。
    }
  });

  test(
    'DDL：srt_books.cues_not_split_files_json 补齐，存量行不丢、新列为空（不回填）；新列往返；重开幂等',
    () async {
      final FushiDatabase seed = FushiDatabase(
        tmp.path,
        hostContext: DatabaseHostContext.forTests(),
      );
      await seed.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srtbook_1',
          title: 'Old book',
          srtPath: StoredPath.external('/books/srtbook_1/a.srt'),
          importedAt: 7,
        ),
      );
      await seed.customStatement(
        'ALTER TABLE srt_books DROP COLUMN cues_not_split_files_json',
      );
      await seed.customStatement('PRAGMA user_version = 186');
      expect(
        await _columns(seed, 'srt_books'),
        isNot(contains('cues_not_split_files_json')),
      );
      await seed.close();

      FushiDatabase db = FushiDatabase(
        tmp.path,
        hostContext: DatabaseHostContext.forTests(),
      );
      expect(await _userVersion(db), kFushiDbSchemaVersion);
      expect(
        await _columns(db, 'srt_books'),
        contains('cues_not_split_files_json'),
      );
      final SrtBookRow row = (await db.getSrtBookByUid('srtbook_1'))!;
      expect(row.title, 'Old book');
      expect(row.importedAt, 7);
      expect(row.cuesNotSplitFilesJson, isNull, reason: '存量不回填');

      await db.patchSrtBook(
        'srtbook_1',
        const SrtBooksCompanion(cuesNotSplitFilesJson: Value('["02.mp3"]')),
      );
      await db.close();

      // 再开一次：台阶按列存在性守卫、不重跑也不出错，写进去的值还在。
      db = FushiDatabase(tmp.path, hostContext: DatabaseHostContext.forTests());
      addTearDown(db.close);
      expect(
        (await db.getSrtBookByUid('srtbook_1'))!.cuesNotSplitFilesJson,
        '["02.mp3"]',
      );
    },
  );
}

void _imageUserChosenColumns() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v187_lock_'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：留给系统临时目录清理。
    }
  });

  test('DDL：item_images / media_images 补 user_chosen，存量行记为刮削（false）；'
      '新列往返；重开幂等', () async {
    final FushiDatabase seed = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    // 退回 v186 的表形：去掉本段两列，再用裸 SQL 写下 v187 之前的存量行。
    await seed.customStatement(
      'ALTER TABLE item_images DROP COLUMN user_chosen',
    );
    await seed.customStatement(
      'ALTER TABLE media_images DROP COLUMN user_chosen',
    );
    await seed.customStatement(
      'INSERT INTO item_images (media_type, entry_key, kind, position, path, '
      "source_url) VALUES ('epub', 'u1', 'backdrop', 0, "
      "'fushi-ext:/covers/u1.jpg', 'https://x/u1.jpg')",
    );
    await seed.customStatement(
      "INSERT INTO video_books (book_uid, title, video_path) VALUES ('v1', "
      "'V1', 'fushi-ext:/videos/v1.mkv')",
    );
    await seed.customStatement(
      'INSERT INTO media_images (book_uid, kind, position, path) VALUES '
      "('v1', 'backdrop', 0, 'fushi-ext:/covers/v1.jpg')",
    );
    await seed.customStatement('PRAGMA user_version = 186');
    expect(await _columns(seed, 'item_images'), isNot(contains('user_chosen')));
    expect(
      await _columns(seed, 'media_images'),
      isNot(contains('user_chosen')),
    );
    await seed.close();

    FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    expect(await _columns(db, 'item_images'), contains('user_chosen'));
    expect(await _columns(db, 'media_images'), contains('user_chosen'));
    final ItemImageRow item = await db.select(db.itemImages).getSingle();
    expect(item.entryKey, 'u1');
    expect(item.sourceUrl, 'https://x/u1.jpg');
    expect(item.userChosen, isFalse, reason: '存量行都是刮削写的');
    final MediaImageRow media = await db.select(db.mediaImages).getSingle();
    expect(media.bookUid, 'v1');
    expect(media.userChosen, isFalse, reason: '存量行都是刮削写的');

    // 新列可写可读：用户口径上锁后，刮削口径的整格重写让路。
    await db.customStatement('UPDATE item_images SET user_chosen = 1');
    await db.customStatement('UPDATE media_images SET user_chosen = 1');
    expect(
      await db.hasUserChosenItemImage(
        MediaKind.epub,
        'u1',
        MediaImageKind.backdrop,
      ),
      isTrue,
    );
    await db.close();

    // 再开一次：台阶按列存在性守卫、不重跑也不出错，写进去的值还在。
    db = FushiDatabase(tmp.path, hostContext: DatabaseHostContext.forTests());
    addTearDown(db.close);
    expect((await db.select(db.itemImages).getSingle()).userChosen, isTrue);
    expect((await db.select(db.mediaImages).getSingle()).userChosen, isTrue);
  });
}

void _subtitleOverrideEndColumn() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_v187_subend_'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：留给系统临时目录清理。
    }
  });

  VideoSubtitleTextOverridesCompanion row({
    required int startMs,
    required String edited,
    int? editedEndMs,
    int? editedStartMs,
  }) => VideoSubtitleTextOverridesCompanion.insert(
    videoKey: 'vid-uid',
    sourceKey: 'file:ep01.srt',
    startMs: startMs,
    originalText: '元の字幕',
    editedText: edited,
    editedEndMs: Value<int?>(editedEndMs),
    editedStartMs: Value<int?>(editedStartMs),
    updatedAt: 1,
  );

  test('DDL：edited_end_ms / edited_start_ms 补齐，存量手改字幕不丢、起终点为空；新列往返；重开幂等', () async {
    final FushiDatabase seed = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    await seed.upsertVideoSubtitleTextOverride(
      row(startMs: 1000, edited: '直した字幕'),
    );
    await seed.customStatement(
      'ALTER TABLE video_subtitle_text_overrides DROP COLUMN edited_end_ms',
    );
    await seed.customStatement(
      'ALTER TABLE video_subtitle_text_overrides DROP COLUMN edited_start_ms',
    );
    await seed.customStatement('PRAGMA user_version = 186');
    expect(
      await _columns(seed, 'video_subtitle_text_overrides'),
      isNot(contains('edited_end_ms')),
    );
    await seed.close();

    FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    expect(
      await _columns(db, 'video_subtitle_text_overrides'),
      containsAll(<String>['edited_end_ms', 'edited_start_ms']),
    );
    final VideoSubtitleTextOverrideRow old =
        (await db.getVideoSubtitleTextOverrides(
          videoKey: 'vid-uid',
          sourceKey: 'file:ep01.srt',
        )).single;
    expect(old.editedText, '直した字幕');
    expect(old.editedEndMs, isNull, reason: '存量行的终点没改过');
    expect(old.editedStartMs, isNull, reason: '存量行的起点没改过');

    // 只改终点的行：文本列存原文。
    await db.upsertVideoSubtitleTextOverride(
      row(
        startMs: 5000,
        edited: '元の字幕',
        editedEndMs: 7400,
        editedStartMs: 4800,
      ),
    );
    await db.close();

    // 再开一次：台阶按列存在性守卫、不重跑也不出错，写进去的值还在。
    db = FushiDatabase(tmp.path, hostContext: DatabaseHostContext.forTests());
    addTearDown(db.close);
    final List<VideoSubtitleTextOverrideRow> rows = await db
        .getVideoSubtitleTextOverrides(
          videoKey: 'vid-uid',
          sourceKey: 'file:ep01.srt',
        );
    expect(
      <int, int?>{
        for (final VideoSubtitleTextOverrideRow r in rows)
          r.startMs: r.editedEndMs,
      },
      <int, int?>{1000: null, 5000: 7400},
    );
    expect(
      <int, int?>{
        for (final VideoSubtitleTextOverrideRow r in rows)
          r.startMs: r.editedStartMs,
      },
      <int, int?>{1000: null, 5000: 4800},
    );
  });
}

void _minedSentenceAnkiCollection() {
  late Directory tmp;

  setUp(
    () => tmp = Directory.systemTemp.createTempSync('fushi_v187_minedcol_'),
  );
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：留给系统临时目录清理。
    }
  });

  test('DDL：anki_collection 补齐，存量历史不丢、note id 原样、收藏为空；新列往返；重开幂等', () async {
    final FushiDatabase seed = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    await seed.addMinedSentence(
      source: 'book',
      dateKey: '2026-12-15',
      expression: '猫',
      sentence: '猫がいる。',
      note: (noteId: 1700000000001, collection: null),
    );
    await seed.customStatement(
      'ALTER TABLE mined_sentences DROP COLUMN anki_collection',
    );
    await seed.customStatement('PRAGMA user_version = 186');
    expect(
      await _columns(seed, 'mined_sentences'),
      isNot(contains('anki_collection')),
    );
    await seed.close();

    FushiDatabase db = FushiDatabase(
      tmp.path,
      hostContext: DatabaseHostContext.forTests(),
    );
    expect(await _userVersion(db), kFushiDbSchemaVersion);
    expect(await _columns(db, 'mined_sentences'), contains('anki_collection'));
    final MinedSentenceRow old = (await db.getAllMinedSentences()).single;
    expect(old.noteId, 1700000000001);
    expect(old.ankiCollection, isNull, reason: '存量行不知道 id 属于哪份收藏');

    await db.addMinedSentence(
      source: 'book',
      dateKey: '2026-12-15',
      expression: '犬',
      sentence: '犬がいる。',
      note: (noteId: 1700000000002, collection: 'com.ichi2.anki'),
    );
    await db.close();

    // 再开一次：台阶按列存在性守卫、不重跑也不出错，写进去的值还在。
    db = FushiDatabase(tmp.path, hostContext: DatabaseHostContext.forTests());
    addTearDown(db.close);
    expect(
      <int?, String?>{
        for (final MinedSentenceRow r in await db.getAllMinedSentences())
          r.noteId: r.ankiCollection,
      },
      <int?, String?>{1700000000001: null, 1700000000002: 'com.ichi2.anki'},
    );
  });
}
