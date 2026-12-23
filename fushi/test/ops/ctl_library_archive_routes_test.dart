// `library.video.archive` / `library.video.unarchive`（视频「删除文件，保留记录与封面」，
// 用户 2026-12-17）的操作契约：真库 + 真文件，经路由调用。
//
// 钉子：
// - 归档删原件、行留着并标归档；合集参数展开成它的视频成员；键不是 video: / 合集不存在 /
//   什么都没给在动手前拒绝；
// - 归档撤销不了（irreversible，先确认）；取消归档可撤销，撤销按原时刻放回，期间文件回到盘上
//   的不放回；
// - 两条都按「视频」模块开关与存储只读判门。
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_library_archive_routes.dart';
import 'package:fushi/src/ops/op_gates.dart';

Matcher _status(int status) => throwsA(
  isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', status),
);

Future<Object?> _call(
  List<FushiOp> ops,
  String path, {
  Map<String, Object?> body = const <String, Object?>{},
}) {
  for (final FushiOp op in ops) {
    final CtlRoute route = op.route;
    if (route.method != 'POST') continue;
    final Map<String, String>? params = route.match(path);
    if (params == null) continue;
    return route.invoke(
      CtlCall(method: 'POST', path: path, params: params, body: body),
    );
  }
  throw StateError('没有路由 POST $path');
}

void main() {
  late FushiDatabase db;
  late Directory temp;
  bool videoOn = true;
  bool readonly = false;
  late List<FushiOp> ops;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    temp = await Directory.systemTemp.createTemp('fushi-ctl-archive-');
    videoOn = true;
    readonly = false;
    ops = buildLibraryArchiveOpsFor(
      database: () => db,
      pipeline: () => null,
      gates: OpGates.fake(
        moduleOn: (ModuleId m) => m != ModuleId.video || videoOn,
        readonly: () => readonly,
      ),
    );
  });

  tearDown(() async {
    await db.close();
    if (temp.existsSync()) await temp.delete(recursive: true);
  });

  Future<String> addVideo(String name) async {
    final File file = File(p.join(temp.path, name))
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
    final String uid = 'video/$name';
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value(uid),
        title: Value(name),
        videoPath: Value(rootRegistry.toStored(file.path)),
        importedAt: const Value(1),
      ),
    );
    return uid;
  }

  Future<int?> archivedAt(String uid) async =>
      (await db.getVideoBookByBookUid(uid))?.archivedAt;

  FushiOp op(OpSpec spec) => ops.firstWhere((FushiOp o) => o.id == spec.id);

  test('声明：归档不可逆（先确认），取消归档可撤销', () {
    expect(LibraryArchiveOps.archive.risk, OpRisk.irreversible);
    expect(LibraryArchiveOps.archive.needsConfirmation, isTrue);
    expect(op(LibraryArchiveOps.archive).undo, isNull);
    expect(LibraryArchiveOps.unarchive.risk, OpRisk.write);
    expect(op(LibraryArchiveOps.unarchive).undo, isNotNull);
  });

  test('按条目键归档：删原件、行留着并标归档；回执用条目键', () async {
    final String uid = await addVideo('a.mkv');
    final Map<Object?, Object?> r =
        await _call(
              ops,
              '${LibraryArchiveOps.root}/archive',
              body: <String, Object?>{
                'keys': <String>['video:$uid'],
              },
            )
            as Map<Object?, Object?>;
    expect(r['archived'], <String>['video:$uid']);
    expect(r['removedFiles'], 1);
    expect(File(p.join(temp.path, 'a.mkv')).existsSync(), isFalse);
    expect(await db.getVideoBookByBookUid(uid), isNotNull);
    expect(await archivedAt(uid), isNotNull);
  });

  test('按合集归档：展开成视频成员，合集本身保留', () async {
    final String a = await addVideo('s1e1.mkv');
    final String b = await addVideo('s1e2.mkv');
    final String loose = await addVideo('loose.mkv');
    await db.customStatement(
      'INSERT INTO media_collections (id, name, collection_type, created_at, '
      "origin) VALUES (3, 'S1', 'playlist', 1, 'user')",
    );
    for (final String uid in <String>[a, b]) {
      await db.customStatement(
        'INSERT INTO media_collection_items (collection_id, media_type, '
        "entry_key) VALUES (3, 'video', ?)",
        <Object?>[uid],
      );
    }
    final Map<Object?, Object?> r =
        await _call(
              ops,
              '${LibraryArchiveOps.root}/archive',
              body: <String, Object?>{
                'collections': <String>['3'],
              },
            )
            as Map<Object?, Object?>;
    expect((r['archived']! as List<Object?>).toSet(), <String>{
      'video:$a',
      'video:$b',
    });
    expect(await archivedAt(loose), isNull);
    expect(await db.getMediaCollectionById(3), isNotNull);
    expect((await db.getCollectionItems(3)).length, 2);
  });

  test('参数错在动手前拒绝：没给目标 / 不是视频键 / 合集不存在', () async {
    final String uid = await addVideo('keep.mkv');
    const String path = '${LibraryArchiveOps.root}/archive';
    expect(() => _call(ops, path), _status(400));
    expect(
      () => _call(
        ops,
        path,
        body: <String, Object?>{
          'keys': <String>['book:x', 'video:$uid'],
        },
      ),
      _status(400),
    );
    expect(
      () => _call(
        ops,
        path,
        body: <String, Object?>{
          'collections': <String>['99'],
        },
      ),
      _status(404),
    );
    expect(File(p.join(temp.path, 'keep.mkv')).existsSync(), isTrue);
    expect(await archivedAt(uid), isNull);
  });

  test('门：视频模块关着 / 存储只读时不执行', () async {
    final String uid = await addVideo('g.mkv');
    final Map<String, Object?> body = <String, Object?>{
      'keys': <String>['video:$uid'],
    };
    videoOn = false;
    await expectLater(
      () => _call(ops, '${LibraryArchiveOps.root}/archive', body: body),
      throwsA(isA<CtlFailure>()),
    );
    videoOn = true;
    readonly = true;
    await expectLater(
      () => _call(ops, '${LibraryArchiveOps.root}/archive', body: body),
      throwsA(isA<CtlFailure>()),
    );
    expect(File(p.join(temp.path, 'g.mkv')).existsSync(), isTrue);
    expect(await archivedAt(uid), isNull);
  });

  test('取消归档只清标记；撤销按原时刻放回，期间文件回来的不放回', () async {
    final String a = await addVideo('u1.mkv');
    final String b = await addVideo('u2.mkv');
    final String fileB = p.join(temp.path, 'u2.mkv');
    await _call(
      ops,
      '${LibraryArchiveOps.root}/archive',
      body: <String, Object?>{
        'keys': <String>['video:$a', 'video:$b'],
      },
    );
    await db.customStatement(
      "UPDATE video_books SET archived_at = 111 WHERE book_uid = '$a'",
    );
    await db.customStatement(
      "UPDATE video_books SET archived_at = 222 WHERE book_uid = '$b'",
    );

    final FushiOp unarchive = op(LibraryArchiveOps.unarchive);
    final OpArgs args = OpArgs.direct(
      LibraryArchiveOps.unarchive,
      body: <String, Object?>{
        'keys': <String>['video:$a', 'video:$b'],
      },
    );
    final Map<String, Object?> before = await unarchive.undo!.capture!(args);
    final Map<Object?, Object?> r =
        await _call(
              ops,
              '${LibraryArchiveOps.root}/unarchive',
              body: <String, Object?>{
                'keys': <String>['video:$a', 'video:$b'],
              },
            )
            as Map<Object?, Object?>;
    expect(r['unarchived'], <String>['video:$a', 'video:$b']);
    expect(await archivedAt(a), isNull);
    expect(await archivedAt(b), isNull);
    final OpUndoRecord record = unarchive.undo!.record(args, before, r);

    // b 的文件期间回到了盘上：撤销不把它标回归档。
    File(fileB).writeAsStringSync('back');
    final OpUndoOutcome outcome = await unarchive.undo!.revert(record.payload);
    expect(outcome.status, OpUndoStatus.partial);
    expect(await archivedAt(a), 111);
    expect(await archivedAt(b), isNull);
  });

  test('sync：默认只在本机；勾了才同步标记，取消与撤销同样收敛', () async {
    const String archive = '${LibraryArchiveOps.root}/archive';
    const String unarchive = '${LibraryArchiveOps.root}/unarchive';
    final String uid = await addVideo('sync.mkv');
    Map<String, Object?> body({bool? sync}) => <String, Object?>{
      'keys': <String>['video:$uid'],
      'sync': ?sync,
    };
    Future<VideoArchiveMark> mark() async =>
        (await db.videoArchiveMarks())[uid]!;

    await _call(ops, archive, body: body());
    expect((await mark()).isShared, isFalse);

    // 已归档的条目可以只补同步。
    await _call(ops, archive, body: body(sync: true));
    final VideoArchiveMark shared = await mark();
    expect(shared.isSharedArchived, isTrue);
    expect(shared.sharedArchivedAt, await archivedAt(uid));

    // 只在本机取消：同步标记不动。
    await _call(ops, unarchive, body: body());
    expect(await archivedAt(uid), isNull);
    expect((await mark()).sharedAt, shared.sharedAt);
    expect((await mark()).isSharedArchived, isTrue);

    // 连同步标记一起取消（本机此刻已不是归档状态也行），撤销再同步回去。
    final FushiOp op_ = op(LibraryArchiveOps.unarchive);
    final OpArgs args = OpArgs.direct(
      LibraryArchiveOps.unarchive,
      body: body(sync: true),
    );
    final Map<String, Object?> before = await op_.undo!.capture!(args);
    final Object? r = await _call(ops, unarchive, body: body(sync: true));
    final VideoArchiveMark cleared = await mark();
    expect(cleared.isShared, isTrue);
    expect(cleared.isSharedArchived, isFalse);
    expect(cleared.sharedAt, greaterThan(shared.sharedAt));
    final OpUndoOutcome undone = await op_.undo!.revert(
      op_.undo!.record(args, before, r).payload,
    );
    expect(undone.status, OpUndoStatus.done);
    expect((await mark()).sharedArchivedAt, shared.sharedArchivedAt);
    expect((await mark()).sharedAt, greaterThan(cleared.sharedAt));
  });

  test('library.video.unarchive 条件撤销：无冲突时回到原归档时刻，全部变化时判 superseded', () async {
    expect(LibraryArchiveOps.unarchive.id, 'library.video.unarchive');
    final String a = await addVideo('done.mkv');
    final String fileA = p.join(temp.path, 'done.mkv');
    await _call(
      ops,
      '${LibraryArchiveOps.root}/archive',
      body: <String, Object?>{
        'keys': <String>['video:$a'],
      },
    );
    await db.customStatement(
      "UPDATE video_books SET archived_at = 333 WHERE book_uid = '$a'",
    );

    final FushiOp unarchive = op(LibraryArchiveOps.unarchive);
    final OpArgs args = OpArgs.direct(
      LibraryArchiveOps.unarchive,
      body: <String, Object?>{
        'keys': <String>['video:$a'],
      },
    );
    final Map<String, Object?> before = await unarchive.undo!.capture!(args);
    final Object? r = await _call(
      ops,
      '${LibraryArchiveOps.root}/unarchive',
      body: <String, Object?>{
        'keys': <String>['video:$a'],
      },
    );
    final OpUndoRecord record = unarchive.undo!.record(args, before, r);

    // 正向执行后原件仍不在盘上：撤销完全恢复原归档时刻。
    final OpUndoOutcome restored = await unarchive.undo!.revert(record.payload);
    expect(restored.status, OpUndoStatus.done);
    expect(await archivedAt(a), 333);

    // 再次取消归档且原件回到盘上：撤销判冲突，不覆盖用户重新导入的文件。
    await _call(
      ops,
      '${LibraryArchiveOps.root}/unarchive',
      body: <String, Object?>{
        'keys': <String>['video:$a'],
      },
    );
    File(fileA).writeAsStringSync('reimported');
    final OpUndoOutcome conflict = await unarchive.undo!.revert(record.payload);
    expect(conflict.status, OpUndoStatus.superseded);
    expect(await archivedAt(a), isNull);
  });

  test('原盘：只给一部分标题 → discsInUse 说清是谁；整张盘 → 只删码流，撤销取消归档放得回', () async {
    final String root = p.join(temp.path, 'Disc');
    File at(String rel) => File(p.join(root, rel))
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
    final File stream = at('BDMV/STREAM/00001.m2ts');
    for (final String id in <String>['00001', '00002']) {
      final File mpls = at('BDMV/PLAYLIST/$id.mpls');
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/$id'),
          title: Value(id),
          videoPath: Value(rootRegistry.toStored(mpls.path)),
          importedAt: const Value(1),
        ),
      );
    }
    final Map<Object?, Object?> partial =
        await _call(
              ops,
              '${LibraryArchiveOps.root}/archive',
              body: <String, Object?>{
                'keys': <String>['video:video/00001'],
              },
            )
            as Map<Object?, Object?>;
    expect(partial['archived'], isEmpty);
    expect(partial['discsInUse'], <Map<String, Object?>>[
      <String, Object?>{
        'entry': 'video:video/00001',
        'otherEntries': <String>['video:video/00002'],
      },
    ]);
    expect(stream.existsSync(), isTrue);

    final Map<String, Object?> both = <String, Object?>{
      'keys': <String>['video:video/00001', 'video:video/00002'],
    };
    await _call(ops, '${LibraryArchiveOps.root}/archive', body: both);
    expect(stream.existsSync(), isFalse);
    expect(stream.parent.existsSync(), isTrue);
    expect(await archivedAt('video/00001'), isNotNull);

    final FushiOp unarchive = op(LibraryArchiveOps.unarchive);
    final OpArgs args = OpArgs.direct(LibraryArchiveOps.unarchive, body: both);
    final Map<String, Object?> before = await unarchive.undo!.capture!(args);
    final Object? r = await _call(
      ops,
      '${LibraryArchiveOps.root}/unarchive',
      body: both,
    );
    final OpUndoRecord record = unarchive.undo!.record(args, before, r);
    expect(
      (await unarchive.undo!.revert(record.payload)).status,
      OpUndoStatus.done,
    );
    expect(await archivedAt('video/00001'), isNotNull);

    await _call(ops, '${LibraryArchiveOps.root}/unarchive', body: both);
    stream.writeAsStringSync('back');
    expect(
      (await unarchive.undo!.revert(record.payload)).status,
      OpUndoStatus.superseded,
    );
  });
}
