// D3 受管文件账本（设计 §3.2）：`d3/<表>` 回填段、库触发器（删除 / 改值释放）、跟随者的
// 「未登记属主」查询、回收前的权威核对。
//
// 段排在 `d2/paths` 之后，种子直接写 `StoredPath` 文本（行用原始 SQL 插，不依赖列的运行期
// 类型）。
import 'package:drift/drift.dart' show QueryRow, Variable;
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

Future<String?> _state(FushiDatabase db, String rel) async =>
    (await db
            .customSelect(
              'SELECT state FROM managed_files WHERE rel_path = ?',
              variables: <Variable<Object>>[Variable<String>(rel)],
            )
            .getSingleOrNull())
        ?.read<String>('state');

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
    ledger = ManagedFileLedger(db, _areas, now: () => 1000);
  });

  tearDown(() => db.close());

  test('账本声明：每个属主种类都有账本列，账本列都在属主表上、不带行条件', () {
    for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values) {
      final List<StoredPathColumn> columns = kind.ledgerColumns();
      expect(columns, isNotEmpty, reason: kind.name);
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
          '["fushi-root://documents/audiobooks/s1/01.mp3",'
          '"fushi-src://3/book/02.mp3"]',
    );

    final Map<String, Map<String, Object?>> details = await _backfill(db);
    expect(details.keys, <String>[
      for (final ManagedFileOwnerKind kind in ManagedFileOwnerKind.values)
        'd3/${kind.ownerTable(db).actualTableName}',
    ]);
    expect(details['d3/video_books']!['outsideArea'], 1);
    expect(details['d3/video_books']!['refsAdded'], 3);
    expect(await _files(db), <Map<String, Object?>>[
      <String, Object?>{
        'root_id': 'documents',
        'rel_path': 'audiobooks/s1',
        'area_id': 'audiobooks',
        'is_dir': 1,
        'state': 'live',
        'bytes': null,
      },
      <String, Object?>{
        'root_id': 'documents',
        'rel_path': 'audiobooks/s1/01.mp3',
        'area_id': 'audiobooks',
        'is_dir': 0,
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
      'srt_book:1->documents/audiobooks/s1',
      'srt_book:1->documents/audiobooks/s1/01.mp3',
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

    // 换封面：旧值的引用释放（无人引用 → 待删），新值等跟随者补登记。
    await db.customStatement(
      "UPDATE video_books SET cover_path = '$_cover2' WHERE book_uid = 'v2'",
    );
    expect(await _refs(db), isEmpty);
    expect(await _state(db, 'video_covers/a.jpg'), 'pending_delete');
    expect(
      await ledger.uncoveredOwners(ManagedFileOwnerKind.videoBook),
      <String>{'v2'},
    );
    await ledger.syncOwners(
      ManagedFileOwnerKind.videoBook,
      ownerIds: <String>['v2'],
    );
    expect(await _refs(db), <String>[
      'video_book:v2->support/video_covers/b.jpg',
    ]);
    expect(
      await ledger.uncoveredOwners(ManagedFileOwnerKind.videoBook),
      isEmpty,
    );

    // 改了别的列（标题）不释放。
    await db.customStatement(
      "UPDATE video_books SET title = 'x' WHERE book_uid = 'v2'",
    );
    expect(await _refs(db), hasLength(1));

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
          '["fushi-root://documents/audiobooks/s1/01.mp3",'
          '"fushi-root://documents/audiobooks/s1/02.mp3"]',
    );
    await ledger.syncAll();
    expect(await _refs(db), hasLength(2));
    await db.customStatement(
      'UPDATE srt_books SET audio_paths_json = '
      '\'["fushi-root://documents/audiobooks/s1/02.mp3"]\' '
      "WHERE uid = 's1'",
    );
    expect(await _refs(db), <String>[
      'srt_book:1->documents/audiobooks/s1/02.mp3',
    ]);
    expect(await _state(db, 'audiobooks/s1/01.mp3'), 'pending_delete');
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
