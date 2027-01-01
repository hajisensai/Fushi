// 操作 video.iptv.import（VideoIptvOps）：失败码；重复导入删掉列表里已没有的频道要先表态；
// 撤销把删掉的放回来，并只收回这次新增且没人用过的频道 / 合集，用过的留下（partial），全被
// 用过报 superseded。
import 'dart:io';

import 'package:drift/drift.dart' show QueryRow, Table, TableInfo, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_video_iptv_routes.dart';
import 'package:fushi/src/ops/op_context.dart';

import '../helpers/fake_image_bytes.dart';

const String _opId = 'video.iptv.import';

Matcher _fails(int status, [String? code]) => throwsA(
  isA<CtlFailure>()
      .having((CtlFailure f) => f.status, 'status', status)
      .having((CtlFailure f) => f.code, 'code', code ?? anything),
);

String _list(Map<String, String> channels, {String? group}) => <String>[
  '#EXTM3U',
  for (final MapEntry<String, String> c in channels.entries) ...<String>[
    '#EXTINF:-1${group == null ? '' : ' group-title="$group"'},${c.key}',
    c.value,
  ],
].join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late EnginePaths previous;
  late FushiDatabase db;
  late File list;
  bool enabled = true;
  bool readonly = false;
  Future<http.Response> Function(http.Request request)? reply;

  setUp(() {
    enabled = true;
    readonly = false;
    reply = null;
    VideoCoverMutationGate.debugResetForTesting();
    root = Directory.systemTemp.createTempSync('iptv_op_');
    previous = enginePaths;
    enginePaths = FixedEnginePaths(documents: root, support: root, temp: root);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    list = File(p.join(root.path, 'tv.m3u'));
  });
  tearDown(() async {
    await db.close();
    enginePaths = previous;
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException catch (_) {}
  });

  FushiOp op() => buildVideoIptvOpsFor(
    database: () => db,
    gates: OpGates.fake(
      moduleOn: (ModuleId _) => enabled,
      readonly: () => readonly,
    ),
    backupDirectory: () => Directory(p.join(root.path, 'backups')),
    httpClient: MockClient((http.Request r) => reply!(r)),
  ).single;

  Future<OpInvocation> run(Map<String, Object?> args) => OpInvoker(
    OpCatalog(<FushiOp>[op()]),
  ).invoke(_opId, args, captureUndo: true);

  Future<OpInvocation> import(String content, {bool? removeMissing}) {
    list.writeAsStringSync(content);
    return run(<String, Object?>{
      'path': list.path,
      'removeMissing': ?removeMissing,
    });
  }

  /// 全库每张表的每一行（断言「什么都没改」/「完全放回来了」用）。不比较：受管文件账本与
  /// 导入活动（流水记录），断点表（删视频刻意留着断点，新频道的空断点行也会留下）。
  Future<Map<String, List<String>>> dump() async {
    final Map<String, List<String>> out = <String, List<String>>{};
    for (final TableInfo<Table, Object?> t in db.allTables) {
      final String name = t.actualTableName;
      if (name.startsWith('managed_file') ||
          t == db.activityEvents ||
          t == db.videoProgressRecords) {
        continue;
      }
      final List<String> rows = <String>[
        for (final QueryRow r
            in await db.customSelect('SELECT * FROM "$name"').get())
          '${r.data}',
      ]..sort();
      if (rows.isNotEmpty) out[name] = rows;
    }
    return out;
  }

  Future<OpUndoOutcome> undo(OpInvocation done) =>
      op().undo!.revert(done.undo!.storagePayload);

  Future<Map<String, String>> uidByTitle() async => <String, String>{
    for (final VideoBookRow r in await db.allVideoBooks()) r.title: r.bookUid,
  };

  Future<List<String>> titlesIn(int collectionId) async {
    final Map<String, String> titles = <String, String>{
      for (final MapEntry<String, String> e in (await uidByTitle()).entries)
        e.value: e.key,
    };
    return <String>[
      for (final MediaCollectionItemRow i in await db.getCollectionItems(
        collectionId,
      ))
        titles[i.entryKey] ?? i.entryKey,
    ];
  }

  Future<int> onlyCollection() async =>
      (await db.getAllMediaCollections()).single.id;

  Map<String, Object?> data(OpInvocation done) =>
      (done.result! as Map).cast<String, Object?>();

  test('失败码：来源二选一、绝对路径、http(s)、文件不在', () async {
    await expectLater(run(const <String, Object?>{}), _fails(400));
    await expectLater(
      run(<String, Object?>{'path': list.path, 'url': 'https://a.example/x'}),
      _fails(400),
    );
    await expectLater(
      run(const <String, Object?>{'path': 'tv.m3u'}),
      _fails(400),
    );
    await expectLater(
      run(const <String, Object?>{'url': 'ftp://a.example/x.m3u'}),
      _fails(400),
    );
    await expectLater(run(<String, Object?>{'path': list.path}), _fails(404));
    expect(await db.allVideoBooks(), isEmpty);
  });

  test('失败码：HLS 流、空列表、下载失败、模块关、只读', () async {
    await expectLater(
      import('#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nseg1.ts\n'),
      _fails(422, 'hls_stream'),
    );
    await expectLater(import('#EXTM3U\n'), _fails(422, 'empty_playlist'));
    reply = (_) async => http.Response('nope', 404);
    await expectLater(
      run(const <String, Object?>{'url': 'https://tv.example/x.m3u'}),
      _fails(422, 'playlist_unavailable'),
    );
    reply = (_) => throw http.ClientException('refused');
    await expectLater(
      run(const <String, Object?>{'url': 'https://tv.example/x.m3u'}),
      _fails(422, 'playlist_unavailable'),
    );
    final String content = _list(const <String, String>{'A': 'http://t/a'});
    enabled = false;
    await expectLater(import(content), _fails(422));
    enabled = true;
    readonly = true;
    await expectLater(import(content), _fails(422));
    expect(await db.allVideoBooks(), isEmpty);
  });

  test('地址里的账号口令不出现在错误文案里', () async {
    const String url =
        'http://bob:hunter2@tv.example/get.php?username=alice&password=s3cret';
    reply = (http.Request r) async =>
        throw http.ClientException('refused', r.url);
    await expectLater(
      run(<String, Object?>{'url': url}),
      throwsA(
        isA<CtlFailure>()
            .having((CtlFailure f) => f.code, 'code', 'playlist_unavailable')
            .having(
              (CtlFailure f) => f.message,
              'message',
              allOf(
                contains('tv.example'),
                isNot(contains('hunter2')),
                isNot(contains('alice')),
                isNot(contains('s3cret')),
              ),
            ),
      ),
    );
  });

  test('从地址导入；撤销收回全部新频道与新合集', () async {
    reply = (_) async => http.Response(
      _list(const <String, String>{'A': 'http://t/a', 'B': 'http://t/b'}),
      200,
    );
    final OpInvocation done = await run(const <String, Object?>{
      'url': 'https://tv.example/lists/tv.m3u',
    });
    expect(data(done)['name'], 'tv');
    expect(data(done)['channels'], 2);
    expect(data(done)['added'], 2);
    expect(await titlesIn(await onlyCollection()), <String>['A', 'B']);

    expect((await undo(done)).status, OpUndoStatus.done);
    expect(await db.allVideoBooks(), isEmpty);
    expect(await db.getAllMediaCollections(), isEmpty);
    // 再撤一次：已经没有可收回的，不报成功。
    expect((await undo(done)).status, OpUndoStatus.superseded);
  });

  test('列表里没了的频道：没表态就拒绝并点名，什么都不改；全在列表里则不问', () async {
    await import(
      _list(const <String, String>{'A': 'http://t/a', 'B': 'http://t/b'}),
    );
    final Map<String, List<String>> before = await dump();
    await expectLater(
      import(
        _list(const <String, String>{'A': 'http://t/a', 'C': 'http://t/c'}),
      ),
      throwsA(
        isA<CtlFailure>()
            .having((CtlFailure f) => f.status, 'status', 409)
            .having((CtlFailure f) => f.code, 'code', 'confirm_required')
            .having(
              (CtlFailure f) => f.message,
              'message',
              allOf(
                contains('1 个旧频道（「B」）'),
                contains('removeMissing=true'),
                contains('--yes'),
              ),
            ),
      ),
    );
    expect(await dump(), before);
    expect(Directory(p.join(root.path, 'backups')).existsSync(), isFalse);

    final OpInvocation more = await import(
      _list(const <String, String>{
        'A': 'http://t/a',
        'B': 'http://t/b',
        'C': 'http://t/c',
      }),
    );
    expect(data(more)['removed'], 0);
    expect((await db.allVideoBooks()).length, 3);
  });

  test('拒绝时不念出上锁频道的名字', () async {
    await import(
      _list(const <String, String>{'A': 'http://t/a', 'Secret': 'http://t/s'}),
    );
    await db.setMediaLocked(
      TagHostKind.video,
      (await uidByTitle())['Secret']!,
      true,
    );
    await expectLater(
      import(_list(const <String, String>{'A': 'http://t/a'})),
      throwsA(
        isA<CtlFailure>().having(
          (CtlFailure f) => f.message,
          'message',
          allOf(contains('1 个旧频道，'), isNot(contains('Secret'))),
        ),
      ),
    );
  });

  test('表态后删掉旧频道；撤销把行、标签、进度、次序、移空的合集和封面全部放回', () async {
    await import(
      <String>[
        '#EXTM3U',
        for (final (String name, String group) in const <(String, String)>[
          ('A', 'News'),
          ('B', 'News'),
          ('S', 'Sport'),
        ]) ...<String>[
          '#EXTINF:-1 group-title="$group",$name',
          'http://t/${name.toLowerCase()}',
        ],
      ].join('\n'),
    );
    final Map<String, String> uids = await uidByTitle();
    final Map<String, int> ids = <String, int>{
      for (final MediaCollectionRow c in await db.getAllMediaCollections())
        c.name.split(' · ').last: c.id,
    };
    final int tag = await db.createTag('fav', 1);
    await db.addTagToVideoBook(uids['B']!, tag);
    await db.addTagToCollection(ids['Sport']!, tag);
    await VideoProgressStore.of(db).markCompleted(uids['B']!);
    await db.setMediaLocked(TagHostKind.video, uids['S']!, true);
    await db.reorderCollectionItems(ids['News']!, <CollectionMemberKey>[
      for (final String t in <String>['B', 'A'])
        (mediaType: MediaKind.video.dbValue, entryKey: uids[t]!),
    ]);
    final File cover = File(p.join(root.path, 'video_covers', 'b.jpg'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(fakeJpegBytes());
    await VideoBookRepository(
      db,
    ).updateCover(uids['B']!, rootRegistry.toStored(cover.path));
    final Map<String, List<String>> before = await dump();

    // B 与整个 Sport 组没了，C 是新的。
    final OpInvocation done = await import(
      _list(const <String, String>{
        'A': 'http://t/a',
        'C': 'http://t/c',
      }, group: 'News'),
      removeMissing: true,
    );
    expect(data(done)['added'], 1);
    expect(data(done)['removed'], 2);
    expect((await uidByTitle()).keys.toSet(), <String>{'A', 'C'});
    expect(await db.getTagsForVideoBook(uids['B']!), isEmpty);
    // 受管文件回收器会删掉没人引用的封面。
    if (cover.existsSync()) cover.deleteSync();

    final OpUndoOutcome outcome = await undo(done);
    expect(outcome.status, OpUndoStatus.done, reason: outcome.message);
    final Map<String, List<String>> after = await dump();
    // A 离开这次新建的合集要留移出墓碑：合集可能已经同步出去，没有它对端会把成员并回来。
    expect(
      after.remove(db.collectionMemberTombstones.actualTableName),
      <Matcher>[
        allOf(
          contains('collection_name: tv, '),
          contains('entry_key: ${uids['A']}, '),
        ),
      ],
    );
    expect(after, before);
    expect(cover.readAsBytesSync(), fakeJpegBytes());
    expect(
      (await VideoProgressStore.of(
        db,
      ).readMany(<String>[uids['B']!])).values.single.completedAt,
      isNotNull,
    );
    expect((await undo(done)).status, OpUndoStatus.superseded);
  });

  test('旧频道的封面文件是坏的：没有可放回的图，其余照样全部放回', () async {
    await import(
      _list(const <String, String>{'A': 'http://t/a', 'B': 'http://t/b'}),
    );
    final String uid = (await uidByTitle())['B']!;
    final File cover = File(p.join(root.path, 'video_covers', 'b.jpg'))
      ..createSync(recursive: true)
      ..writeAsStringSync('<html>404</html>');
    await VideoBookRepository(
      db,
    ).updateCover(uid, rootRegistry.toStored(cover.path));
    final Map<String, List<String>> before = await dump();
    final OpInvocation done = await import(
      _list(const <String, String>{'A': 'http://t/a'}),
      removeMissing: true,
    );
    if (cover.existsSync()) cover.deleteSync();

    final OpUndoOutcome outcome = await undo(done);
    expect(outcome.status, OpUndoStatus.done, reason: outcome.message);
    expect(await dump(), before);
    expect(cover.existsSync(), isFalse);
  });

  test('放进自己合集的旧频道只离开列表的合集；撤销后回到原位', () async {
    await import(
      _list(const <String, String>{'A': 'http://t/a', 'B': 'http://t/b'}),
    );
    final int id = await onlyCollection();
    final int mine = await db.createMediaCollection('Mine');
    await db.addToCollection(mine, MediaKind.video, (await uidByTitle())['B']!);
    final OpInvocation done = await import(
      _list(const <String, String>{'A': 'http://t/a'}),
    );
    expect(data(done)['removed'], 0);
    expect(await titlesIn(id), <String>['A']);
    expect(await titlesIn(mine), <String>['B']);

    expect((await undo(done)).status, OpUndoStatus.done);
    expect(await titlesIn(id), <String>['A', 'B']);
  });

  test('备份不在：撤销失败且什么都不动', () async {
    await import(
      _list(const <String, String>{'A': 'http://t/a', 'B': 'http://t/b'}),
    );
    final OpInvocation done = await import(
      _list(const <String, String>{'A': 'http://t/a', 'C': 'http://t/c'}),
      removeMissing: true,
    );
    Directory(p.join(root.path, 'backups')).deleteSync(recursive: true);
    final Map<String, List<String>> before = await dump();
    expect((await undo(done)).status, OpUndoStatus.failed);
    expect(await dump(), before);
  });

  test('删掉之后标签也被删了：其余照样放回，报 partial', () async {
    await import(
      _list(const <String, String>{'A': 'http://t/a', 'B': 'http://t/b'}),
    );
    final int tag = await db.createTag('fav', 1);
    await db.addTagToVideoBook((await uidByTitle())['B']!, tag);
    final OpInvocation done = await import(
      _list(const <String, String>{'A': 'http://t/a'}),
      removeMissing: true,
    );
    await db.deleteTag(tag);
    expect((await undo(done)).status, OpUndoStatus.partial);
    expect((await uidByTitle()).keys.toSet(), <String>{'A', 'B'});
  });

  test('什么都没新增的重复导入：没有可撤销的改动', () async {
    final String content = _list(const <String, String>{'A': 'http://t/a'});
    await import(content);
    final OpInvocation again = await import(content);
    expect(data(again)['added'], 0);
    expect(
      again.undo?.payload['channels'] ?? const <String, Object?>{},
      isEmpty,
    );
    expect((await db.allVideoBooks()).length, 1);
  });

  test('改过名 / 放进别的合集的频道撤销时留下：partial；全被用过报 superseded', () async {
    final OpInvocation done = await import(
      _list(const <String, String>{
        'A': 'http://t/a',
        'B': 'http://t/b',
        'C': 'http://t/c',
      }),
    );
    final Map<String, String> uids = await uidByTitle();
    final int id = await onlyCollection();
    final int mine = await db.createMediaCollection('Mine');
    await db.addToCollection(mine, MediaKind.video, uids['A']!);
    await (db.update(db.videoBooks)..where((t) => t.bookUid.equals(uids['B']!)))
        .write(const VideoBooksCompanion(title: Value<String>('Renamed')));

    final OpUndoOutcome first = await undo(done);
    expect(first.status, OpUndoStatus.partial);
    expect((await uidByTitle()).keys.toSet(), <String>{'A', 'Renamed'});
    expect((await titlesIn(id)).toSet(), <String>{'A', 'Renamed'});
    expect(await titlesIn(mine), <String>['A']);

    expect((await undo(done)).status, OpUndoStatus.superseded);
    expect((await db.allVideoBooks()).length, 2);
  });

  test('打过标签 / 看过的频道撤销时留下', () async {
    final OpInvocation done = await import(
      _list(const <String, String>{
        'A': 'http://t/a',
        'B': 'http://t/b',
        'C': 'http://t/c',
      }),
    );
    final Map<String, String> uids = await uidByTitle();
    await db.addTagToVideoBook(uids['A']!, await db.createTag('fav', 1));
    await VideoProgressStore.of(db).markCompleted(uids['B']!);
    expect((await undo(done)).status, OpUndoStatus.partial);
    expect((await uidByTitle()).keys.toSet(), <String>{'A', 'B'});
  });

  test('新合集改过名：连同里面的频道一起留下', () async {
    final OpInvocation done = await import(
      _list(const <String, String>{'A': 'http://t/a'}),
    );
    final int id = await onlyCollection();
    await db.renameMediaCollection(id, 'My TV');
    expect((await undo(done)).status, OpUndoStatus.superseded);
    expect(await titlesIn(id), <String>['A']);
  });
}
