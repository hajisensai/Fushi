// D3 受管文件账本（设计 §3.2）：`d3/<表>` 回填段、库触发器（删除 / 改值释放、同事务
// 入队）、待分类队列的排空、回收前的权威核对。
//
// 段排在 `d2/paths` 之后，种子直接写 `StoredPath` 文本（行用原始 SQL 插，不依赖列的运行期
// 类型）。
import 'dart:convert';

import 'package:drift/drift.dart' show GeneratedColumn, QueryRow, Variable;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_core/src/database/migrations/v183/d3_backfill.dart';
import 'package:test/test.dart';

final ManagedAreaTable _areas = ManagedAreaTable(const <ManagedArea>[
  ManagedArea('video_covers', StorageRootId.support, 'video_covers'),
  ManagedArea('video_subtitles', StorageRootId.support, 'video_subtitles'),
  ManagedArea('audiobooks', StorageRootId.documents, 'audiobooks'),
  ManagedArea('epub_books', StorageRootId.documents, 'fushi_books'),
]);

const String _cover = 'fushi-root://support/video_covers/a.jpg';
const String _cover2 = 'fushi-root://support/video_covers/b.jpg';

Future<void> _video(
  FushiDatabase db,
  String uid, {
  String? cover,
  String? subtitle,
}) => db.customStatement(
  'INSERT INTO video_books (book_uid, title, video_path, cover_path, '
  'subtitle_source) VALUES (?, ?, ?, ?, ?)',
  <Object?>[uid, uid, 'fushi-ext:E:/v/$uid.mkv', cover, subtitle],
);

Future<void> _srt(
  FushiDatabase db,
  String uid, {
  String? audioRoot,
  String? audioPaths,
}) => db.customStatement(
  'INSERT INTO srt_books (uid, title, audio_root, audio_paths_json, srt_path, '
  "imported_at, book_key, audiobook_id) VALUES (?, ?, ?, ?, ?, 1, '', ?)",
  <Object?>[
    uid,
    uid,
    audioRoot,
    audioPaths,
    'fushi-ext:E:/s/$uid.srt',
    'srt:$uid',
  ],
);

Future<List<Map<String, Object?>>> _files(FushiDatabase db) async =>
    <Map<String, Object?>>[
      for (final QueryRow row
          in await db
              .customSelect(
                'SELECT root_id, rel_path, area_id, is_dir, state, bytes '
                'FROM managed_files ORDER BY root_id, rel_path',
              )
              .get())
        row.data,
    ];

/// [key] 的有声书 / 字幕书持久目录（区域 `audiobooks` 下按键派生，BUG-5825）。
String _home(String key) => 'audiobooks/${audiobookPersistDirName(key)}';

Future<void> _audiobook(
  FushiDatabase db,
  String bookKey, {
  String? audioPaths,
}) => db.customStatement(
  'INSERT INTO audiobooks (book_key, audio_paths_json, alignment_format, '
  "alignment_path) VALUES (?, ?, 'srt', '')",
  <Object?>[bookKey, audioPaths],
);

Future<List<String>> _refs(FushiDatabase db) async => <String>[
  for (final QueryRow row
      in await db
          .customSelect(
            'SELECT root_id, rel_path, owner_kind, owner_id FROM '
            'managed_file_refs ORDER BY 1, 2, 3, 4',
          )
          .get())
    '${row.read<String>('owner_kind')}:${row.read<String>('owner_id')}'
        '->${row.read<String>('root_id')}/${row.read<String>('rel_path')}',
];

/// 待分类队列（`<owner_kind>:<owner_id>:<column>=<value>`，按入队顺序）。
Future<List<String>> _intake(FushiDatabase db) async => <String>[
  for (final QueryRow row
      in await db
          .customSelect(
            'SELECT owner_kind, owner_id, column_name, value FROM '
            'managed_file_intake ORDER BY seq',
          )
          .get())
    '${row.read<String>('owner_kind')}:${row.read<String>('owner_id')}:'
        '${row.read<String>('column_name')}=${row.read<String>('value')}',
];

Future<void> _clearIntake(FushiDatabase db) =>
    db.customStatement('DELETE FROM managed_file_intake');

Future<String?> _state(FushiDatabase db, String rel) async =>
    (await db
            .customSelect(
              'SELECT state FROM managed_files WHERE rel_path = ?',
              variables: <Variable<Object>>[Variable<String>(rel)],
            )
            .getSingleOrNull())
        ?.read<String>('state');

/// 量 [rel] 一次并写回 [bytes]（测量口：取令牌、按令牌写回）。
Future<bool> _measured(ManagedFileLedger ledger, String rel, int bytes) async {
  final ManagedMeasureTicket ticket = (await ledger.checkoutForMeasure(
    unmeasuredOnly: false,
  )).singleWhere((ManagedMeasureTicket t) => t.key.rel == rel);
  return ledger.recordMeasured(ticket, present: true, bytes: bytes);
}

/// [rel] 的（字节, 核对时刻）。
Future<List<Object?>> _bytesOf(FushiDatabase db, String rel) async {
  final QueryRow row = await db
      .customSelect(
        'SELECT bytes, last_verified_at FROM managed_files WHERE rel_path = ?',
        variables: <Variable<Object>>[Variable<String>(rel)],
      )
      .getSingle();
  return <Object?>[
    row.readNullable<int>('bytes'),
    row.readNullable<int>('last_verified_at'),
  ];
}

/// 最外层在盘条目 → 账本字节（存储页读的那一份）。
Future<Map<String, int?>> _usage(ManagedFileLedger ledger) async =>
    <String, int?>{
      for (final ManagedUsageEntry e in await ledger.usageEntries())
        e.key.rel: e.bytes,
    };

V183SegmentContext _ctx(FushiDatabase db, String id) => V183SegmentContext(
  db: db,
  migrator: db.createMigrator(),
  host: DatabaseHostContext.forTests(
    resolveRoots: () async => StorageRootTable(const <StorageRootId, String>{
      StorageRootId.documents: '/data/docs',
      StorageRootId.support: '/data/support',
    }, managedAreas: _areas),
  ),
  segmentId: id,
);

Future<Map<String, Map<String, Object?>>> _backfill(FushiDatabase db) async {
  final Map<String, Map<String, Object?>> details =
      <String, Map<String, Object?>>{};
  for (final DbSegment segment in await expandD3Backfill(
    _ctx(db, 'd3/backfill'),
  )) {
    final V183SegmentContext ctx = _ctx(db, segment.id);
    await db.transaction(() => segment.run(ctx));
    details[segment.id] = ctx.detail;
  }
  return details;
}

void main() {
  late FushiDatabase db;
  late ManagedFileLedger ledger;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    ledger = ManagedFileLedger(
      db,
      _areas,
      schemaVersion: kFushiDbSchemaVersion,
      now: () => 1000,
    );
  });

  tearDown(() => db.close());

  test('账本声明：每个属主种类恰有一种登记来源（账本列 / 派生目录），都在属主表上、不带行条件', () {
    for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values) {
      final List<StoredPathColumn> columns = kind.ledgerColumnsAt(
        kFushiDbSchemaVersion,
      );
      final ManagedDerivedDir? derived = kind.derivedDir;
      expect(
        columns.isNotEmpty != (derived != null),
        isTrue,
        reason: '${kind.name}：账本列与派生目录有且只有一种',
      );
      if (derived != null) {
        final GeneratedColumn<String> key = derived.keyColumn(db);
        expect(key.tableName, kind.ownerTable(db).actualTableName);
        expect(
          storedPathColumnsAt(kFushiDbSchemaVersion).any(
            (StoredPathColumn c) =>
                c.of(db).tableName == key.tableName &&
                c.of(db).name == key.name,
          ),
          isFalse,
          reason: '${kind.name}：派生目录的键不是路径列',
        );
        expect(managedLedgerAreaIds(), contains(derived.areaId));
      }
      for (final StoredPathColumn column in columns) {
        expect(
          column.of(db).tableName,
          kind.ownerTable(db).actualTableName,
          reason: '${kind.name}: ${column.of(db).name}',
        );
        expect(column.rowFilter, isNull);
        expect(column.ledger!.areas, isNotEmpty);
      }
    }
  });

  test('回填：每张属主表一段；区域内的登记、共享文件一行多引用、区域外只计数', () async {
    await _video(db, 'v1', cover: _cover, subtitle: 'embedded:2');
    await _video(
      db,
      'v2',
      cover: _cover,
      subtitle: 'fushi-root://support/video_subtitles/v2.ja.srt',
    );
    await _video(db, 'v3', cover: 'fushi-root://support/elsewhere/c.jpg');
    await _video(db, 'v4', cover: 'fushi-ext:E:/covers/d.jpg');
    await _srt(
      db,
      's1',
      audioRoot: 'fushi-root://documents/audiobooks/s1',
      audioPaths:
          '["fushi-root://documents/${_home('s1')}/01.mp3",'
          '"fushi-root://documents/audiobooks/s1/rev-hmrw3k9x2a-0/01.mp3",'
          '"fushi-root://documents/audiobooks/s1/rev-hmrw3k9x2a-0/02.mp3",'
          '"fushi-root://documents/audiobooks/s1/users.mp3",'
          '"fushi-src://3/book/02.mp3"]',
    );

    final Map<String, Map<String, Object?>> details = await _backfill(db);
    expect(details.keys, <String>[
      for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values)
        kind.segmentId(db),
    ]);
    expect(details.keys.toSet(), hasLength(details.length), reason: '段名不重');
    expect(details['d3/video_books']!['outsideArea'], 1);
    expect(details['d3/video_books']!['refsAdded'], 3);
    expect(details['d3/srt_books/persist_dir']!['refsAdded'], 1);
    expect(
      details['d3/srt_books']!['outsideArea'],
      2,
      reason: '证明不了归 Fushi 的 audio_root 与音频只计数（BUG-6440）',
    );
    expect(await _files(db), <Map<String, Object?>>[
      <String, Object?>{
        'root_id': 'documents',
        'rel_path': _home('s1'),
        'area_id': 'audiobooks',
        'is_dir': 1,
        'state': 'live',
        'bytes': null,
      },
      <String, Object?>{
        'root_id': 'documents',
        'rel_path': '${_home('s1')}/01.mp3',
        'area_id': 'audiobooks',
        'is_dir': 0,
        'state': 'live',
        'bytes': null,
      },
      <String, Object?>{
        'root_id': 'documents',
        'rel_path': 'audiobooks/s1/rev-hmrw3k9x2a-0',
        'area_id': 'audiobooks',
        'is_dir': 1,
        'state': 'live',
        'bytes': null,
      },
      <String, Object?>{
        'root_id': 'support',
        'rel_path': 'video_covers/a.jpg',
        'area_id': 'video_covers',
        'is_dir': 0,
        'state': 'live',
        'bytes': null,
      },
      <String, Object?>{
        'root_id': 'support',
        'rel_path': 'video_subtitles/v2.ja.srt',
        'area_id': 'video_subtitles',
        'is_dir': 0,
        'state': 'live',
        'bytes': null,
      },
    ]);
    expect(await _refs(db), <String>[
      'srt_book_persist_dir:1->documents/${_home('s1')}',
      'srt_book:1->documents/${_home('s1')}/01.mp3',
      'srt_book:1->documents/audiobooks/s1/rev-hmrw3k9x2a-0',
      'video_book:v1->support/video_covers/a.jpg',
      'video_book:v2->support/video_covers/a.jpg',
      'video_book:v2->support/video_subtitles/v2.ja.srt',
    ]);

    // 重入：同一输入再跑一遍不改任何东西。
    final Map<String, Map<String, Object?>> again = await _backfill(db);
    expect(again['d3/video_books']!['refsAdded'], 0);
    expect(again['d3/video_books']!['refsReleased'], 0);
  });

  test('备份包内库（根表不带区域表）回填为空', () async {
    await _video(db, 'v1', cover: _cover);
    final V183SegmentContext ctx = V183SegmentContext(
      db: db,
      migrator: db.createMigrator(),
      host: DatabaseHostContext.forTests(
        resolveRoots: () async => StorageRootTable(
          const <StorageRootId, String>{StorageRootId.support: '/src/support'},
        ),
      ),
      segmentId: 'd3/video_books',
    );
    for (final DbSegment segment in await expandD3Backfill(ctx)) {
      await db.transaction(() => segment.run(ctx));
    }
    expect(await _files(db), isEmpty);
  });

  test('触发器：删属主释放引用，最后一个引用没了置待删；改值释放旧值', () async {
    await _video(db, 'v1', cover: _cover);
    await _video(db, 'v2', cover: _cover);
    await ledger.syncAll();
    expect(await _state(db, 'video_covers/a.jpg'), 'live');

    await db.customStatement("DELETE FROM video_books WHERE book_uid = 'v1'");
    expect(await _refs(db), <String>[
      'video_book:v2->support/video_covers/a.jpg',
    ]);
    expect(await _state(db, 'video_covers/a.jpg'), 'live');

    // 换封面：旧值的引用释放（无人引用 → 待删），新值在同一事务里入队、排空时登记。
    await _clearIntake(db);
    await db.customStatement(
      "UPDATE video_books SET cover_path = '$_cover2' WHERE book_uid = 'v2'",
    );
    expect(await _refs(db), isEmpty);
    expect(await _state(db, 'video_covers/a.jpg'), 'pending_delete');
    expect(await _intake(db), <String>['video_book:v2:cover_path=$_cover2']);
    expect(await ledger.drainIntake(), 1);
    expect(await _refs(db), <String>[
      'video_book:v2->support/video_covers/b.jpg',
    ]);
    expect(await _intake(db), isEmpty);

    // 改了别的列（标题）不释放、不入队。
    await db.customStatement(
      "UPDATE video_books SET title = 'x' WHERE book_uid = 'v2'",
    );
    expect(await _refs(db), hasLength(1));
    expect(await _intake(db), isEmpty);

    // 被重新引用的待删文件复活。
    await db.customStatement(
      "UPDATE video_books SET cover_path = '$_cover' WHERE book_uid = 'v2'",
    );
    await ledger.syncOwners(
      ManagedFileOwnerKind.videoBook,
      ownerIds: <String>['v2'],
    );
    expect(await _state(db, 'video_covers/a.jpg'), 'live');
    expect(await _state(db, 'video_covers/b.jpg'), 'pending_delete');
  });

  test('外挂字幕副本是粘性的：换字幕不释放旧副本，删属主时一并释放', () async {
    const String sub1 = 'fushi-root://support/video_subtitles/ep1.srt';
    const String sub2 = 'fushi-root://support/video_subtitles/ep2.srt';
    await _video(db, 'v1', cover: _cover, subtitle: sub1);
    await ledger.syncAll();
    await db.customStatement(
      "UPDATE video_books SET subtitle_source = '$sub2', cover_path = NULL "
      "WHERE book_uid = 'v1'",
    );
    // 封面改值释放；ep1 的字幕副本留着（换回前一集还要用）。
    expect(await _state(db, 'video_covers/a.jpg'), 'pending_delete');
    expect(await _refs(db), <String>[
      'video_book:v1->support/video_subtitles/ep1.srt',
    ]);
    await ledger.syncAll();
    expect(await _refs(db), <String>[
      'video_book:v1->support/video_subtitles/ep1.srt',
      'video_book:v1->support/video_subtitles/ep2.srt',
    ]);
    await db.customStatement("DELETE FROM video_books WHERE book_uid = 'v1'");
    expect(await _refs(db), isEmpty);
    expect(await _state(db, 'video_subtitles/ep1.srt'), 'pending_delete');
    expect(await _state(db, 'video_subtitles/ep2.srt'), 'pending_delete');
  });

  // 字幕书的主键是自增 id：引用的 owner_id 是它的文本形态。
  test('JSON 列：成员还在新值里不释放，移出后释放', () async {
    await _srt(
      db,
      's1',
      audioPaths:
          '["fushi-root://documents/${_home('s1')}/01.mp3",'
          '"fushi-root://documents/${_home('s1')}/02.mp3"]',
    );
    await ledger.syncAll();
    // 两个音频 + 按 uid 派生的持久目录（BUG-5825）。
    expect(await _refs(db), hasLength(3));
    await db.customStatement(
      'UPDATE srt_books SET audio_paths_json = '
      "? WHERE uid = 's1'",
      <Object>['["fushi-root://documents/${_home('s1')}/02.mp3"]'],
    );
    expect(await _refs(db), <String>[
      'srt_book_persist_dir:1->documents/${_home('s1')}',
      'srt_book:1->documents/${_home('s1')}/02.mp3',
    ]);
    expect(await _state(db, '${_home('s1')}/01.mp3'), 'pending_delete');
  });

  test('全表重建：不在表里的属主的残留引用释放；无引用的 live 行置待删', () async {
    await _video(db, 'v1', cover: _cover);
    await ledger.syncAll();
    await db.customStatement(
      'INSERT INTO managed_files (root_id, rel_path, area_id, is_dir, state, '
      "state_since, attempts, created_at) VALUES ('support', "
      "'video_covers/ghost.jpg', 'video_covers', 0, 'live', 1, 0, 1)",
    );
    await db.customStatement(
      'INSERT INTO managed_file_refs (root_id, rel_path, owner_kind, owner_id, '
      "created_at) VALUES ('support', 'video_covers/ghost.jpg', 'video_book', "
      "'gone', 1)",
    );
    final ManagedLedgerSyncReport report = await ledger.syncAll();
    expect(report.refsReleased, 1);
    expect(await _state(db, 'video_covers/ghost.jpg'), 'pending_delete');

    await db.customStatement(
      "UPDATE managed_files SET state = 'live' WHERE rel_path = "
      "'video_covers/ghost.jpg'",
    );
    expect(await ledger.releaseUnreferenced(), 1);
    expect(await _state(db, 'video_covers/ghost.jpg'), 'pending_delete');
    expect(await _state(db, 'video_covers/a.jpg'), 'live');
  });

  test('回收前权威核对：任何路径列（含非账本列、JSON 列、目录内的值）都算引用', () async {
    const ManagedFileKey cover = ManagedFileKey(
      StorageRootId.support,
      'video_covers/a.jpg',
    );
    const ManagedFileKey dir = ManagedFileKey(
      StorageRootId.documents,
      'audiobooks/s1',
    );
    const ManagedFileKey lone = ManagedFileKey(
      StorageRootId.support,
      'video_covers/lone.jpg',
    );
    expect(
      await ledger.referencedAnywhere(<(ManagedFileKey, bool)>[
        (cover, false),
        (dir, true),
        (lone, false),
      ]),
      isEmpty,
    );
    // 「最近打开」快照（非账本列）指着封面；字幕书的音频清单里有目录里的文件。
    await db.customStatement(
      'INSERT INTO media_open_history (media_type, media_source, media_id, '
      'snapshot_json, opened_at) VALUES (?, ?, ?, ?, ?)',
      <Object?>['video', 'local', 'k', '{"imageUrl":"$_cover"}', 1],
    );
    await _srt(
      db,
      's9',
      audioPaths: '["fushi-root://documents/audiobooks/s1/01.mp3"]',
    );
    expect(
      await ledger.referencedAnywhere(<(ManagedFileKey, bool)>[
        (cover, false),
        (dir, true),
        (lone, false),
      ]),
      <ManagedFileKey>{cover, dir},
    );
  });

  group('回收前权威核对：目录里面的值写成根外路径', () {
    // 根名里的 emoji：按长度截前缀会因 Dart（UTF-16）与 SQLite（码点）计长不同而认不出。
    for (final (String style, String root, String external)
        in <(String, String, String)>[
          ('Windows', r'D:\lib\docs', r'D:\lib\docs\audiobooks\X\01.mp3'),
          ('POSIX', '/lib/docs', '/lib/docs/audiobooks/X/01.mp3'),
          (
            'Windows + emoji',
            'D:\\\u{1F4DA}\\docs',
            'D:\\\u{1F4DA}\\docs\\audiobooks\\X\\01.mp3',
          ),
        ]) {
      for (final bool json in <bool>[false, true]) {
        test('$style，${json ? 'JSON 列' : '整值列'}', () async {
          rootRegistry.registerRoots(
            StorageRootTable(<StorageRootId, String>{
              StorageRootId.documents: root,
            }, managedAreas: _areas),
          );
          addTearDown(rootRegistry.reset);
          final String value = ExternalPath(external).encode();
          await _srt(
            db,
            'x',
            audioPaths: json ? jsonEncode(<String>[value]) : null,
          );
          if (!json) {
            await db.customStatement(
              'UPDATE srt_books SET srt_path = ?',
              <Object>[value],
            );
          }
          const ManagedFileKey dir = ManagedFileKey(
            StorageRootId.documents,
            'audiobooks/X',
          );
          const ManagedFileKey sibling = ManagedFileKey(
            StorageRootId.documents,
            'audiobooks/X/0',
          );
          expect(
            await ledger.referencedAnywhere(<(ManagedFileKey, bool)>[
              (dir, true),
              (sibling, true),
            ]),
            <ManagedFileKey>{dir},
          );
        });
      }
    }
  });

  group('待分类队列（属主写入的同一事务里入队）', () {
    test('入队只认受管根上的值：区域外的照样入队（由分类丢弃），外部路径不入队', () async {
      await _video(
        db,
        'v1',
        cover: 'fushi-root://support/elsewhere/x.jpg',
        subtitle: 'fushi-ext:E:/s/v1.srt',
      );
      expect(await _intake(db), <String>[
        'video_book:v1:cover_path=fushi-root://support/elsewhere/x.jpg',
      ]);
      await ledger.drainIntake();
      expect(await _files(db), isEmpty);
      expect(await _intake(db), isEmpty);
    });

    test('属主写下后在分类前就被删（导入失败后补偿删行）：文件照样入账、直接待删', () async {
      await db.customStatement(
        'INSERT INTO epub_books (book_key, title, epub_path, extract_dir, '
        "chapter_count, chapters_json, imported_at) VALUES ('bk', 'bk', "
        "'book.epub', 'fushi-root://documents/fushi_books/bk', 0, '[]', 1)",
      );
      await _video(db, 'v1', cover: _cover);
      await db.customStatement("DELETE FROM epub_books WHERE book_key = 'bk'");
      await db.customStatement("DELETE FROM video_books WHERE book_uid = 'v1'");
      // 分类之前，孤儿扫描（找回孤儿书）已能认出它们有主。
      expect(
        await managedKeysAwaitingReclaim(db),
        containsAll(<ManagedFileKey>[
          const ManagedFileKey(StorageRootId.documents, 'fushi_books/bk'),
          const ManagedFileKey(StorageRootId.support, 'video_covers/a.jpg'),
        ]),
      );

      expect(await ledger.drainIntake(), 2);
      expect(await _refs(db), isEmpty);
      expect(await _files(db), <Map<String, Object?>>[
        <String, Object?>{
          'root_id': 'documents',
          'rel_path': 'fushi_books/bk',
          'area_id': 'epub_books',
          'is_dir': 1,
          'state': 'pending_delete',
          'bytes': null,
        },
        <String, Object?>{
          'root_id': 'support',
          'rel_path': 'video_covers/a.jpg',
          'area_id': 'video_covers',
          'is_dir': 0,
          'state': 'pending_delete',
          'bytes': null,
        },
      ]);
      expect(await _intake(db), isEmpty);
    });

    test('还活着的属主排空后登记引用、文件 live；已有引用的文件不被改回待删', () async {
      await _video(db, 'v1', cover: _cover);
      await ledger.drainIntake();
      expect(await _state(db, 'video_covers/a.jpg'), 'live');
      // 另一个属主借用同一张图：入队值命名的文件已 live，INSERT OR IGNORE 不动它。
      await _video(db, 'v2', cover: _cover);
      await db.customStatement("DELETE FROM video_books WHERE book_uid = 'v2'");
      await ledger.drainIntake();
      expect(await _state(db, 'video_covers/a.jpg'), 'live');
      expect(await _refs(db), <String>[
        'video_book:v1->support/video_covers/a.jpg',
      ]);
    });

    test('主键改变：旧主键的引用释放，新主键的引用由入队值登记', () async {
      await _video(db, 'v1', cover: _cover);
      await ledger.drainIntake();
      await db.customStatement(
        "UPDATE video_books SET book_uid = 'v9' WHERE book_uid = 'v1'",
      );
      expect(await _refs(db), isEmpty);
      await ledger.drainIntake();
      expect(await _refs(db), <String>[
        'video_book:v9->support/video_covers/a.jpg',
      ]);
      expect(await _state(db, 'video_covers/a.jpg'), 'live');
    });

    test('分批排空：超过一批的队列分几个事务排完', () async {
      for (int i = 0; i < 7; i++) {
        await _video(
          db,
          'v$i',
          cover: 'fushi-root://support/video_covers/$i.jpg',
        );
      }
      expect(await ledger.drainIntake(batch: 3), 7);
      expect(await _refs(db), hasLength(7));
      expect(await _intake(db), isEmpty);
    });
  });

  group('有声书 / 字幕书持久目录按书键派生登记（BUG-5825）', () {
    test('写行即入队；排空后登记成目录型受管文件，删行置待删', () async {
      await _audiobook(db, 'B');
      expect(await _intake(db), <String>['audiobook_persist_dir:1:book_key=B']);
      await ledger.drainIntake();
      expect(await _state(db, _home('B')), 'live');
      expect(await _refs(db), <String>[
        'audiobook_persist_dir:1->documents/${_home('B')}',
      ]);
      final List<Map<String, Object?>> files = await _files(db);
      expect(files.single['is_dir'], 1);
      expect(files.single['area_id'], 'audiobooks');

      await db.customStatement("DELETE FROM audiobooks WHERE book_key = 'B'");
      expect(await _refs(db), isEmpty);
      expect(await _state(db, _home('B')), 'pending_delete');
    });

    test('同一行的路径列改值不释放持久目录；换书键释放旧目录、登记新目录', () async {
      await _audiobook(
        db,
        'B',
        audioPaths: '["fushi-root://documents/${_home('B')}/01.mp3"]',
      );
      await ledger.drainIntake();
      await _clearIntake(db);
      await db.customStatement(
        "UPDATE audiobooks SET audio_paths_json = '[]' WHERE book_key = 'B'",
      );
      expect(await _state(db, _home('B')), 'live', reason: '路径列改值不碰持久目录');
      expect(await _state(db, '${_home('B')}/01.mp3'), 'pending_delete');

      await db.customStatement(
        "UPDATE audiobooks SET book_key = 'B2' WHERE book_key = 'B'",
      );
      expect(await _state(db, _home('B')), 'pending_delete');
      await ledger.drainIntake();
      expect(await _state(db, _home('B2')), 'live');
    });

    test('属主写下后在排空前就删掉：持久目录照样以待删入账；空键不派生', () async {
      await _srt(db, 'gone');
      await db.customStatement("DELETE FROM srt_books WHERE uid = 'gone'");
      await _audiobook(db, '');
      await ledger.drainIntake();
      expect(await _state(db, _home('gone')), 'pending_delete');
      expect(
        (await _files(db)).map((Map<String, Object?> f) => f['rel_path']),
        <String>[_home('gone')],
        reason: '空书键不派生持久目录',
      );
    });

    test('回收前权威核对：还有属主行的键派生出它就算被引用', () async {
      await _audiobook(db, 'Live');
      final Set<ManagedFileKey> hit = await ledger
          .referencedAnywhere(<(ManagedFileKey, bool)>[
            (ManagedFileKey(StorageRootId.documents, _home('Live')), true),
            (ManagedFileKey(StorageRootId.documents, _home('Dead')), true),
            (ManagedFileKey(StorageRootId.documents, _home('Live')), false),
          ]);
      expect(hit, <ManagedFileKey>{
        ManagedFileKey(StorageRootId.documents, _home('Live')),
      });
    });
  });

  test('用量：只取最外层在盘条目（目录里登记过的文件不重复计）；目录里有在盘待测的文件时目录也算待测', () async {
    await db.customStatement(
      'INSERT INTO managed_files (root_id, rel_path, area_id, is_dir, bytes, '
      "state, state_since, created_at, last_verified_at) VALUES "
      "('documents', 'audiobooks/d', 'audiobooks', 1, 100, 'live', 1, 1, 1), "
      "('documents', 'audiobooks/d/01.mp3', 'audiobooks', 0, 60, 'live', 1, 1, 1), "
      "('documents', 'audiobooks/e.mp3', 'audiobooks', 0, NULL, 'live', 1, 1, NULL), "
      "('documents', 'audiobooks/f', 'audiobooks', 1, NULL, 'missing', 1, 1, 1), "
      "('documents', 'audiobooks/g', 'audiobooks', 1, 7, 'pending_delete', 1, 1, 1), "
      "('documents', 'audiobooks/g/02.mp3', 'audiobooks', 0, 5, 'live', 1, 1, 1), "
      "('documents', 'audiobooks/h', 'audiobooks', 1, 9, 'live', 1, 1, 1), "
      "('documents', 'audiobooks/h/x.mp3', 'audiobooks', 0, NULL, 'live', 1, 1, NULL), "
      "('documents', 'audiobooks/i', 'audiobooks', 1, 3, 'live', 1, 1, 1), "
      "('documents', 'audiobooks/i/y.mp3', 'audiobooks', 0, NULL, 'missing', 1, 1, 1)",
    );
    expect(
      await _usage(ledger),
      <String, int?>{
        'audiobooks/d': 100,
        'audiobooks/e.mp3': null,
        'audiobooks/g/02.mp3': 5,
        'audiobooks/h': null,
        'audiobooks/i': 3,
      },
      reason:
          'f 不在盘上；g 待删、不再罩着 g/02.mp3；h 里有在盘待测的 x.mp3（内容变过），'
          'h 的整树字节跟着待测；i 里只是 missing 的文件，不连累 i',
    );
    expect(
      <String>[
        for (final ManagedMeasureTicket t in await ledger.checkoutForMeasure(
          unmeasuredOnly: true,
        ))
          t.key.rel,
      ],
      <String>[
        'audiobooks/e.mp3',
        'audiobooks/f',
        'audiobooks/h',
        'audiobooks/h/x.mp3',
        'audiobooks/i/y.mp3',
      ],
      reason: '只补量待测的：字节为空的（含 missing）与里面有待测文件的目录；d 不重量',
    );
  });

  group('字节由写入侧失效（BUG-5818 复审）', () {
    test('属主行一写（不论哪一列），它引用的条目清成待测；别的属主的条目不动', () async {
      await _video(db, 'v1', cover: _cover);
      await _video(db, 'v2', cover: _cover2);
      await ledger.syncAll();
      expect(await _measured(ledger, 'video_covers/a.jpg', 42), isTrue);
      expect(await _measured(ledger, 'video_covers/b.jpg', 7), isTrue);
      expect(await _bytesOf(db, 'video_covers/a.jpg'), <Object?>[42, 1000]);

      await db.customStatement(
        "UPDATE video_books SET title = 'renamed' WHERE book_uid = 'v1'",
      );
      expect(await _bytesOf(db, 'video_covers/a.jpg'), <Object?>[null, null]);
      expect(await _bytesOf(db, 'video_covers/b.jpg'), <Object?>[7, 1000]);
      expect(
        <String>[
          for (final ManagedMeasureTicket t in await ledger.checkoutForMeasure(
            unmeasuredOnly: true,
          ))
            t.key.rel,
        ],
        <String>['video_covers/a.jpg'],
        reason: '存储页打开时只补量这一条',
      );
    });

    test('有声书行一写：持久目录与目录里登记过的音频一起待测（换音频 / 重新制作 TTS）', () async {
      await _audiobook(
        db,
        'B',
        audioPaths: '["fushi-root://documents/${_home('B')}/01.mp3"]',
      );
      await ledger.drainIntake();
      await _measured(ledger, _home('B'), 100);
      await _measured(ledger, '${_home('B')}/01.mp3', 60);
      expect(await _usage(ledger), <String, int?>{_home('B'): 100});
      expect(await ledger.checkoutForMeasure(unmeasuredOnly: true), isEmpty);

      await db.customStatement(
        "UPDATE audiobooks SET health_reason = 'x' WHERE book_key = 'B'",
      );
      expect(await _usage(ledger), <String, int?>{_home('B'): null});
    });

    test('INSERT 也失效：同主键重插（INSERT OR REPLACE）时旧引用还挂在这个主键上', () async {
      await _video(db, 'v1', cover: _cover);
      await ledger.syncAll();
      await _measured(ledger, 'video_covers/a.jpg', 42);
      await db.customStatement(
        'INSERT OR REPLACE INTO video_books (book_uid, title, video_path, '
        "cover_path) VALUES ('v1', 'again', 'fushi-ext:E:/v/v1.mkv', ?)",
        <Object?>[_cover],
      );
      expect(await _bytesOf(db, 'video_covers/a.jpg'), <Object?>[null, null]);
    });

    test('测量令牌：量的过程中属主行被写过，这次结果作废、条目留在待测里', () async {
      await _video(db, 'v1', cover: _cover);
      await ledger.syncAll();
      final ManagedMeasureTicket ticket = (await ledger.checkoutForMeasure(
        unmeasuredOnly: true,
      )).single;
      await db.customStatement(
        "UPDATE video_books SET title = 'changed' WHERE book_uid = 'v1'",
      );
      expect(
        await ledger.recordMeasured(ticket, present: true, bytes: 42),
        isFalse,
      );
      expect(await _bytesOf(db, 'video_covers/a.jpg'), <Object?>[null, null]);

      // 量的过程中被释放（待删）也作废。
      final ManagedMeasureTicket again = (await ledger.checkoutForMeasure(
        unmeasuredOnly: true,
      )).single;
      await db.customStatement("DELETE FROM video_books WHERE book_uid = 'v1'");
      expect(
        await ledger.recordMeasured(again, present: true, bytes: 42),
        isFalse,
      );
    });

    test('结果与账本相同时不写库', () async {
      await _video(db, 'v1', cover: _cover);
      await ledger.syncAll();
      expect(await _measured(ledger, 'video_covers/a.jpg', 42), isTrue);
      expect(await _measured(ledger, 'video_covers/a.jpg', 42), isFalse);
      expect(await _measured(ledger, 'video_covers/a.jpg', 43), isTrue);
    });
  });

  test('usageEntries：最外层在盘条目，目录里登记过的文件的属主并到目录上（存储页按属主聚合，BUG-5818）', () async {
    await _audiobook(
      db,
      'B',
      audioPaths: '["fushi-root://documents/${_home('B')}/01.mp3"]',
    );
    await _audiobook(db, 'Gone');
    await ledger.drainIntake();
    await db.customStatement(
      "UPDATE managed_files SET bytes = 70 WHERE rel_path = ?",
      <Object>[_home('B')],
    );
    await db.customStatement(
      'UPDATE managed_files SET bytes = 30 WHERE rel_path = ?',
      <Object>['${_home('B')}/01.mp3'],
    );
    await db.customStatement("DELETE FROM audiobooks WHERE book_key = 'Gone'");

    final List<ManagedUsageEntry> entries = await ledger.usageEntries();
    final ManagedUsageEntry home = entries.single;
    expect(home.key, ManagedFileKey(StorageRootId.documents, _home('B')));
    expect(home.areaId, 'audiobooks');
    expect(home.isDir, isTrue);
    expect(home.bytes, 70);
    expect(home.owners, <ManagedFileOwner>{
      (kind: ManagedFileOwnerKind.audiobookPersistDir, id: '1'),
      (kind: ManagedFileOwnerKind.audiobook, id: '1'),
    }, reason: '目录里的 01.mp3 不单列，它的属主并到持久目录上；待删的 Gone 不算');
  });

  test('最外层判定按路径段：同前缀的兄弟（b-x 排在 b 与 b/c 之间）不算在 b 里面', () async {
    await db.customStatement(
      'INSERT INTO managed_files (root_id, rel_path, area_id, is_dir, bytes, '
      "state, state_since, created_at) VALUES "
      "('documents', 'audiobooks/b', 'audiobooks', 1, 10, 'live', 1, 1), "
      "('documents', 'audiobooks/b-x', 'audiobooks', 0, 3, 'live', 1, 1), "
      "('documents', 'audiobooks/b/c', 'audiobooks', 0, 4, 'live', 1, 1), "
      "('documents', 'audiobooks/bc', 'audiobooks', 0, 5, 'live', 1, 1), "
      "('support', 'audiobooks/b/c', 'audiobooks', 0, 6, 'live', 1, 1)",
    );
    await db.customStatement(
      'INSERT INTO managed_file_refs (root_id, rel_path, owner_kind, owner_id, '
      "created_at) VALUES ('documents', 'audiobooks/b/c', 'audiobook', '7', 1), "
      "('documents', 'audiobooks/b-x', 'audiobook', '8', 1)",
    );
    final List<ManagedUsageEntry> entries = await ledger.usageEntries();
    expect(
      <String, int?>{
        for (final ManagedUsageEntry e in entries) e.key.encoded: e.bytes,
      },
      <String, int?>{
        'fushi-root://documents/audiobooks/b': 10,
        'fushi-root://documents/audiobooks/b-x': 3,
        'fushi-root://documents/audiobooks/bc': 5,
        'fushi-root://support/audiobooks/b/c': 6,
      },
      reason: '别的根上同名的路径不被 documents 的目录罩着',
    );
    expect(
      <String, Set<String>>{
        for (final ManagedUsageEntry e in entries)
          e.key.encoded: <String>{
            for (final ManagedFileOwner o in e.owners)
              '${o.kind.sqlValue}:${o.id}',
          },
      },
      <String, Set<String>>{
        'fushi-root://documents/audiobooks/b': <String>{'audiobook:7'},
        'fushi-root://documents/audiobooks/b-x': <String>{'audiobook:8'},
        'fushi-root://documents/audiobooks/bc': <String>{},
        'fushi-root://support/audiobooks/b/c': <String>{},
      },
      reason: 'b/c 的引用并到 b 上；b-x 自己的引用归它自己',
    );
    expect(
      entries.fold<int>(0, (int n, ManagedUsageEntry e) => n + (e.bytes ?? 0)),
      24,
    );
  });

  test('用量随条目数线性增长：2 万行（5% 目录、每行一条引用）几秒内读完（复审：前缀自连接是 O(n²)）', () async {
    const int dirs = 1000;
    const int total = 20000;
    final List<String> files = <String>[];
    final List<String> refs = <String>[];
    for (int i = 0; i < total; i++) {
      final bool isDir = i < dirs;
      // 一半的文件落在某个目录里，另一半在区域顶层。
      final String rel = isDir
          ? 'audiobooks/d$i'
          : i.isEven
          ? 'audiobooks/d${i % dirs}/f$i.mp3'
          : 'audiobooks/f$i.mp3';
      files.add(
        "('documents', '$rel', 'audiobooks', ${isDir ? 1 : 0}, 1, 'live', 1, 1)",
      );
      refs.add("('documents', '$rel', 'audiobook', '$i', 1)");
    }
    for (int i = 0; i < total; i += 500) {
      await db.customStatement(
        'INSERT INTO managed_files (root_id, rel_path, area_id, is_dir, bytes, '
        'state, state_since, created_at) VALUES '
        '${files.sublist(i, i + 500).join(', ')}',
      );
      await db.customStatement(
        'INSERT INTO managed_file_refs (root_id, rel_path, owner_kind, '
        'owner_id, created_at) VALUES ${refs.sublist(i, i + 500).join(', ')}',
      );
    }
    final Stopwatch watch = Stopwatch()..start();
    final List<ManagedUsageEntry> entries = await ledger.usageEntries();
    final List<ManagedMeasureTicket> pending = await ledger.checkoutForMeasure(
      unmeasuredOnly: true,
    );
    watch.stop();
    const int topLevelFiles = (total - dirs) ~/ 2;
    expect(entries, hasLength(dirs + topLevelFiles));
    expect(pending, isEmpty, reason: '全都测过：存储页打开不补量任何一条');
    expect(
      entries.fold<int>(0, (int n, ManagedUsageEntry e) => n + e.owners.length),
      total,
      reason: '每条引用都归到一个最外层条目上',
    );
    // 旧实现（前缀自连接）在这个规模上要 49 s + 64 s；线性实现是百毫秒级。
    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
  });

  test('待删复活清掉字节与核对时刻：释放之后盘上可能已是别的内容，由下一轮测量补', () async {
    await _video(db, 'v1', cover: _cover);
    await ledger.syncAll();
    await _measured(ledger, 'video_covers/a.jpg', 42);
    await db.customStatement("DELETE FROM video_books WHERE book_uid = 'v1'");
    expect(await _state(db, 'video_covers/a.jpg'), 'pending_delete');

    Future<List<Object?>> measured() => _bytesOf(db, 'video_covers/a.jpg');

    // 属主重新引用（排空 / 同步登记）复活。
    await _video(db, 'v2', cover: _cover);
    await ledger.syncAll();
    expect(await _state(db, 'video_covers/a.jpg'), 'live');
    expect(await measured(), <Object?>[null, null]);

    // 回收前核对复活。
    await _measured(ledger, 'video_covers/a.jpg', 42);
    await db.customStatement("DELETE FROM video_books WHERE book_uid = 'v2'");
    await ledger.revive(<ManagedFileKey>[
      ManagedFileKey(StorageRootId.support, 'video_covers/a.jpg'),
    ]);
    expect(await measured(), <Object?>[null, null]);
  });

  test('discard：账本区域里没登记的路径以待删交给回收器；已在账本里的不动；区域外不归账本', () async {
    await _audiobook(db, 'B');
    await ledger.drainIntake();
    expect(
      await ledger.discard(
        RootedPath(StorageRootId.documents, _home('orphan')),
        isDir: true,
        unchanged: () async => true,
      ),
      isTrue,
    );
    expect(await _state(db, _home('orphan')), 'pending_delete');
    expect(
      await ledger.discard(
        RootedPath(StorageRootId.documents, 'audiobooks/users'),
        isDir: true,
        unchanged: () async => true,
      ),
      isTrue,
      reason: '证明不了归 Fushi：留着，也不让调用方自己删',
    );
    expect(await _state(db, 'audiobooks/users'), isNull);
    expect(
      await ledger.discard(
        RootedPath(StorageRootId.documents, _home('B')),
        isDir: true,
        unchanged: () async => true,
      ),
      isTrue,
    );
    expect(await _state(db, _home('B')), 'live', reason: '已在账本里的键不动');
    expect(
      await ledger.discard(
        RootedPath(StorageRootId.documents, 'elsewhere/x'),
        isDir: true,
        unchanged: () async => true,
      ),
      isFalse,
    );
    expect(
      await ledger.discard(
        ExternalPath('E:/x'),
        isDir: true,
        unchanged: () async => true,
      ),
      isFalse,
    );
  });

  test('区域表：最长前缀、只认受管根、区域本身不算在区域里', () {
    final ManagedAreaTable table = ManagedAreaTable(const <ManagedArea>[
      ManagedArea('covers', StorageRootId.support, 'video_covers'),
      ManagedArea('items', StorageRootId.support, 'video_covers/items'),
      ManagedArea('books', StorageRootId.documents, 'fushi_books'),
    ]);
    expect(
      table.areaOf(StorageRootId.support, 'video_covers/a.jpg')?.id,
      'covers',
    );
    expect(
      table.areaOf(StorageRootId.support, 'video_covers/items/a.jpg')?.id,
      'items',
    );
    expect(table.areaOf(StorageRootId.support, 'video_covers'), isNull);
    expect(table.areaOf(StorageRootId.support, 'video_coversX/a.jpg'), isNull);
    expect(
      table.areaOf(StorageRootId.androidAltDocuments, 'fushi_books/k')?.id,
      'books',
    );
    expect(table.areaOf(StorageRootId.appCache, 'video_covers/a.jpg'), isNull);
  });
}
