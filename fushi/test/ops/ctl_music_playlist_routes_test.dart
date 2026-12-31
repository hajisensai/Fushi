// 本地歌单的操作：列表排序（反馈 E6JyQQf6Qy）、增删改与曲目（BUG-5123 第三批）。真库，
// 经路由 / 进程内调用器调用。
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';

import 'package:fushi/src/ops/ctl_music_playlist_routes.dart';
import 'package:fushi/src/ops/op_gates.dart';

import '../helpers/music_ctl_fakes.dart';

void main() {
  late FushiDatabase db;
  late FushiOp op;
  late Map<String, String> uids;

  Future<void> writeSort(MusicPlaylistSort sort) => db.setPref(
    kMusicPlaylistSortPrefName,
    kMusicPlaylistSortPref.encode(sort.wire)!,
  );

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    uids = <String, String>{
      for (final String n in <String>['A', 'B', 'C'])
        n: (await db.createMusicPlaylist(n, at: 1)).playlistUid,
    };
    op = buildMusicPlaylistOpsFor(
      database: () => db,
      writeSort: writeSort,
      gates: OpGates.fake(moduleOn: (_) => true, readonly: () => false),
    ).firstWhere((FushiOp o) => o.decl == MusicPlaylistOps.setOrder);
  });
  tearDown(() => db.close());

  Future<Object?> call(Map<String, Object?> body) => op.route.invoke(
    CtlCall(
      method: 'POST',
      path: MusicPlaylistOps.setOrder.pattern,
      params: const <String, String>{},
      body: body,
    ),
  );

  Future<List<String>> names() async => <String>[
    for (final MusicPlaylistRow p in await listMusicPlaylistsSorted(db)) p.name,
  ];

  test('只给 order = 切到手动并按它排；没有的歌单 / 什么都没给 / 与别的排序混用都拒绝', () async {
    await call(<String, Object?>{
      'order': <String>[uids['C']!, uids['A']!],
    });
    expect(await readMusicPlaylistSort(db), MusicPlaylistSort.manual);
    expect(await names(), <String>['C', 'A', 'B']);
    Matcher status(int s) => throwsA(
      isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', s),
    );
    await expectLater(call(const <String, Object?>{}), status(400));
    await expectLater(
      call(<String, Object?>{
        'order': <String>['nope'],
      }),
      status(404),
    );
    await expectLater(
      call(<String, Object?>{
        'sort': 'name',
        'order': <String>[uids['A']!],
      }),
      status(400),
    );
  });

  test('可撤销：放回之前的排序与手动次序；之后又改过就不动', () async {
    await call(<String, Object?>{
      'order': <String>[uids['B']!, uids['C']!, uids['A']!],
    });
    final OpInvoker invoker = OpInvoker(OpCatalog(<FushiOp>[op]));
    Future<OpUndoRecord> run() async =>
        (await invoker.invoke('music.playlist.sort', <String, Object?>{
          'order': <String>[uids['A']!, uids['B']!, uids['C']!],
        }, captureUndo: true)).undo!;
    final OpUndoRecord first = await run();
    expect(await names(), <String>['A', 'B', 'C']);
    expect(
      (await op.undo!.revert(first.storagePayload)).status,
      OpUndoStatus.done,
    );
    expect(await names(), <String>['B', 'C', 'A']);

    final OpUndoRecord second = await run();
    await writeSort(MusicPlaylistSort.updated);
    expect(
      (await op.undo!.revert(second.storagePayload)).status,
      OpUndoStatus.superseded,
    );
    expect(await readMusicPlaylistSort(db), MusicPlaylistSort.updated);

    // 排序没变、只是之后又手动拖过一次，同样不动。
    final OpUndoRecord third = await run();
    await db.reorderMusicPlaylists(<String>[
      uids['C']!,
      uids['A']!,
      uids['B']!,
    ], at: 9);
    expect(
      (await op.undo!.revert(third.storagePayload)).status,
      OpUndoStatus.superseded,
    );
    expect(await names(), <String>['C', 'A', 'B']);
  });

  group('增删改与曲目', _editTests);
}

void _editTests() {
  late FushiDatabase db;
  late List<FushiOp> ops;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await seedMusicLibrary(db);
    ops = buildMusicPlaylistOpsFor(
      database: () => db,
      writeSort: (MusicPlaylistSort _) async {},
      gates: OpGates.fake(moduleOn: (_) => true, readonly: () => false),
    );
  });
  tearDown(() => db.close());

  FushiOp opOf(String id) => ops.singleWhere((FushiOp o) => o.id == id);

  Future<({Map<Object?, Object?> value, OpUndoRecord? undo})> run(
    String id,
    Map<String, Object?> args,
  ) async {
    final OpInvocation r = await OpInvoker(
      OpCatalog(ops),
    ).invoke(id, args, captureUndo: opOf(id).undo != null);
    return (value: r.result! as Map<Object?, Object?>, undo: r.undo);
  }

  Future<OpUndoStatus> revert(String id, OpUndoRecord record) async =>
      (await opOf(id).undo!.revert(record.storagePayload)).status;

  Future<List<String>> uidsOf(String playlist) async => <String>[
    for (final MusicPlaylistEntryRow e in await db.listMusicPlaylistEntries(
      playlist,
    ))
      e.trackUid,
  ];

  Future<List<String>> entriesOf(String playlist) async => <String>[
    for (final MusicPlaylistEntryRow e in await db.listMusicPlaylistEntries(
      playlist,
    ))
      '${e.id}',
  ];

  Matcher fails(int status, [String? code]) => throwsA(
    isA<CtlFailure>()
        .having((CtlFailure f) => f.status, 'status', status)
        .having((CtlFailure f) => f.code, 'code', code ?? anything),
  );

  Future<void> makeSmart(String uid) =>
      (db.update(
        db.musicPlaylists,
      )..where(($MusicPlaylistsTable t) => t.playlistUid.equals(uid))).write(
        const MusicPlaylistsCompanion(rulesJson: Value<String?>('{}')),
      );

  group('手动导入歌单', () {
    const String id = 'music.playlist.import';
    late File file;
    setUp(() async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'playlist-import-',
      );
      addTearDown(() => dir.delete(recursive: true));
      file = File('${dir.path}/Night Drive.M3U8');
    });

    test('按列表顺序创建快照，重复导入不覆盖，首次导入可撤销', () async {
      await file.writeAsString(
        '#EXTM3U\n#PLAYLIST:Night\nt-2.flac\nmissing.flac\nt-1.flac\n',
      );
      final args = <String, Object?>{'path': file.path};
      final first = await run(id, args);
      expect(first.value['outcome'], 'imported');
      final String uid = first.value['uid']! as String;
      expect(first.value['matched'], 2);
      expect((await db.getMusicPlaylist(uid))!.name, 'Night');
      expect(await uidsOf(uid), <String>['t-2', 't-1']);
      await file.writeAsString('t-4.flac\n');
      final again = await run(id, args);
      expect(again.value['outcome'], 'alreadyImported');
      expect(again.value['uid'], uid);
      expect(await uidsOf(uid), <String>['t-2', 't-1']);
      expect(await revert(id, first.undo!), OpUndoStatus.done);
      expect(await db.getMusicPlaylist(uid), isNull);
    });

    test('用户编辑过导入的快照后，撤销不会删除它', () async {
      await file.writeAsString('t-1.flac\n');
      final imported = await run(id, <String, Object?>{'path': file.path});
      expect(imported.value['outcome'], 'imported');
      final String uid = imported.value['uid']! as String;
      await db.addMusicPlaylistEntries(uid, <String>[
        't-2',
      ], at: DateTime.now().millisecondsSinceEpoch + 1);
      expect(await revert(id, imported.undo!), OpUndoStatus.superseded);
      expect(await uidsOf(uid), <String>['t-1', 't-2']);
    });

    test('没有匹配时不创建空歌单，锁定曲目不随可见曲目导入', () async {
      final args = <String, Object?>{'path': file.path};
      final int before = (await db.listMusicPlaylists()).length;
      await file.writeAsString('unknown.flac\n');
      expect((await run(id, args)).value, <String, Object?>{
        'outcome': 'noMatches',
        'matched': 0,
      });
      await db.setMediaLocked(TagHostKind.musicAlbum, 'al-2', true);
      await file.writeAsString('t-1.flac\nt-3.flac\n');
      await expectLater(run(id, args), fails(404));
      expect(await db.listMusicPlaylists(), hasLength(before));
    });

    test('拒绝相对路径、错误扩展名和不存在的文件', () async {
      await expectLater(
        run(id, <String, Object?>{'path': 'local.m3u'}),
        fails(400),
      );
      await expectLater(
        run(id, <String, Object?>{'path': '${file.path}.txt'}),
        fails(400),
      );
      await expectLater(
        run(id, <String, Object?>{'path': file.path}),
        fails(404),
      );
    });
  });

  test('新建带曲目；撤销删掉它；之后又加过歌就不删', () async {
    const String id = 'music.playlist.create';
    final ({Map<Object?, Object?> value, OpUndoRecord? undo}) first = await run(
      id,
      <String, Object?>{
        'name': ' 夜 ',
        'tracks': <String>['t-3', 't-1', 't-3'],
      },
    );
    final String uid = first.value['uid']! as String;
    expect(first.value['name'], '夜');
    expect(await uidsOf(uid), <String>['t-3', 't-1', 't-3']);
    expect(await revert(id, first.undo!), OpUndoStatus.done);
    expect(await db.getMusicPlaylist(uid), isNull);
    // 留墓碑：它可能已经同步出去了。
    expect((await db.getMusicPlaylistContent(uid))!.deletedAt, isNotNull);

    final ({Map<Object?, Object?> value, OpUndoRecord? undo}) empty = await run(
      id,
      <String, Object?>{'name': '空'},
    );
    final String emptyUid = empty.value['uid']! as String;
    await db.addMusicPlaylistEntries(emptyUid, <String>['t-1'], at: 5);
    expect(await revert(id, empty.undo!), OpUndoStatus.superseded);
    expect(await uidsOf(emptyUid), <String>['t-1']);

    await expectLater(run(id, <String, Object?>{'name': '  '}), fails(400));
    final int before = (await db.listMusicPlaylists()).length;
    await expectLater(
      run(id, <String, Object?>{
        'name': 'x',
        'tracks': <String>['nope'],
      }),
      fails(404),
    );
    expect(await db.listMusicPlaylists(), hasLength(before));
  });

  test('改名：撤销只放回名字、不动之后加的歌；又改过名就不动', () async {
    const String id = 'music.playlist.rename';
    final OpUndoRecord first = (await run(id, <String, Object?>{
      'uid': 'pl-1',
      'name': 'Night',
    })).undo!;
    await db.addMusicPlaylistEntries('pl-1', <String>['t-1'], at: 5);
    expect((await db.getMusicPlaylist('pl-1'))!.name, 'Night');
    expect(await revert(id, first), OpUndoStatus.done);
    expect((await db.getMusicPlaylist('pl-1'))!.name, 'Drive');
    expect(await uidsOf('pl-1'), <String>['t-1']);

    final OpUndoRecord second = (await run(id, <String, Object?>{
      'uid': 'pl-1',
      'name': 'Night',
    })).undo!;
    await db.renameMusicPlaylist('pl-1', 'Mine', at: 9);
    expect(await revert(id, second), OpUndoStatus.superseded);
    expect((await db.getMusicPlaylist('pl-1'))!.name, 'Mine');

    await expectLater(
      run(id, <String, Object?>{'uid': 'nope', 'name': 'x'}),
      fails(404),
    );
  });

  test('删除：撤销连 uid / 曲目 / 次序放回，修改时刻比墓碑新（同步不会再删掉）', () async {
    const String id = 'music.playlist.delete';
    await db.addMusicPlaylistEntries('pl-1', <String>[
      't-3',
      't-1',
      't-3',
    ], at: 5);
    final List<MusicPlaylistEntryRow> before = await db
        .listMusicPlaylistEntries('pl-1');
    final OpUndoRecord first = (await run(id, <String, Object?>{
      'uid': 'pl-1',
    })).undo!;
    expect(await db.getMusicPlaylist('pl-1'), isNull);
    expect(await entriesOf('pl-1'), isEmpty);
    final int tombstone = (await db.getMusicPlaylistContent(
      'pl-1',
    ))!.deletedAt!;
    expect(await revert(id, first), OpUndoStatus.done);
    final MusicPlaylistRow back = (await db.getMusicPlaylist('pl-1'))!;
    expect(back.name, 'Drive');
    expect(back.updatedAt, greaterThan(tombstone));
    expect(await db.listMusicPlaylistEntries('pl-1'), before);
    // 再撤一次：已经放回，不重复动。
    expect(await revert(id, first), OpUndoStatus.superseded);

    await expectLater(run(id, <String, Object?>{'uid': 'nope'}), fails(404));
  });

  test('放回条目时原 id 已被别的歌单占用：换新 id，不抢别人的条目', () async {
    const String id = 'music.playlist.delete';
    await db.addMusicPlaylistEntries('pl-1', <String>['t-1'], at: 5);
    final int entry = (await db.listMusicPlaylistEntries('pl-1')).single.id;
    final OpUndoRecord undo = (await run(id, <String, Object?>{
      'uid': 'pl-1',
    })).undo!;
    final String other = (await db.createMusicPlaylist('B', at: 6)).playlistUid;
    await db
        .into(db.musicPlaylistEntries)
        .insert(
          MusicPlaylistEntriesCompanion.insert(
            id: Value<int>(entry),
            playlistUid: other,
            trackUid: 't-4',
            position: 0,
            addedAt: 6,
          ),
        );
    expect(await revert(id, undo), OpUndoStatus.done);
    expect(await uidsOf('pl-1'), <String>['t-1']);
    expect(await uidsOf(other), <String>['t-4']);
  });

  test('加歌：追加到末尾；失败码；撤销与 superseded', () async {
    const String id = 'music.playlist.add-tracks';
    await db.addMusicPlaylistEntries('pl-1', <String>['t-1'], at: 5);
    final ({Map<Object?, Object?> value, OpUndoRecord? undo}) first = await run(
      id,
      <String, Object?>{
        'uid': 'pl-1',
        'tracks': <String>['t-2', 't-1'],
      },
    );
    expect(await uidsOf('pl-1'), <String>['t-1', 't-2', 't-1']);
    expect(<Object?>[
      for (final Object? t in first.value['tracks']! as List<Object?>)
        (t! as Map<Object?, Object?>)['entryId'].toString(),
    ], await entriesOf('pl-1'));
    expect(await revert(id, first.undo!), OpUndoStatus.done);
    expect(await uidsOf('pl-1'), <String>['t-1']);

    final OpUndoRecord second = (await run(id, <String, Object?>{
      'uid': 'pl-1',
      'tracks': <String>['t-2'],
    })).undo!;
    await db.addMusicPlaylistEntries('pl-1', <String>['t-3'], at: 9);
    expect(await revert(id, second), OpUndoStatus.superseded);
    expect(await uidsOf('pl-1'), <String>['t-1', 't-2', 't-3']);

    Future<void> refused(String uid, List<String> tracks, Matcher m) =>
        expectLater(
          run(id, <String, Object?>{'uid': uid, 'tracks': tracks}),
          m,
        );
    await refused('nope', <String>['t-1'], fails(404));
    await refused('pl-1', <String>['t-1', 'nope'], fails(404));
    await refused('pl-1', <String>[], fails(400));
    await db.setMediaLocked(TagHostKind.musicAlbum, 'al-2', true);
    await refused('pl-1', <String>['t-4'], fails(404));
    expect(await uidsOf('pl-1'), <String>['t-1', 't-2', 't-3']);
  });

  test('移除：按条目 id 只去掉那一条；失败码；撤销与 superseded', () async {
    const String id = 'music.playlist.remove-tracks';
    await db.addMusicPlaylistEntries('pl-1', <String>[
      't-1',
      't-2',
      't-1',
    ], at: 5);
    final List<String> ids = await entriesOf('pl-1');
    final OpUndoRecord first = (await run(id, <String, Object?>{
      'uid': 'pl-1',
      'entries': <String>[ids.first],
    })).undo!;
    expect(await uidsOf('pl-1'), <String>['t-2', 't-1']);
    expect(await revert(id, first), OpUndoStatus.done);
    expect(await entriesOf('pl-1'), ids);

    final OpUndoRecord second = (await run(id, <String, Object?>{
      'uid': 'pl-1',
      'entries': <String>[ids.last],
    })).undo!;
    await db.deleteMusicPlaylist('pl-1', at: 9);
    expect(await revert(id, second), OpUndoStatus.superseded);
    expect(await db.getMusicPlaylist('pl-1'), isNull);

    final String other = (await db.createMusicPlaylist(
      'B',
      at: 6,
      trackUids: <String>['t-1'],
    )).playlistUid;
    Future<void> refused(List<String> entries, Matcher m) => expectLater(
      run(id, <String, Object?>{'uid': other, 'entries': entries}),
      m,
    );
    final String own = (await entriesOf(other)).single;
    await refused(<String>['t-1'], fails(400));
    await refused(<String>[], fails(400));
    await refused(<String>[own, own], fails(400));
    await refused(<String>['99999'], fails(404));
  });

  test('重排：没列到的排后面；撤销与 superseded', () async {
    const String id = 'music.playlist.order-tracks';
    await db.addMusicPlaylistEntries('pl-1', <String>[
      't-1',
      't-2',
      't-3',
    ], at: 5);
    final List<String> ids = await entriesOf('pl-1');
    final OpUndoRecord first = (await run(id, <String, Object?>{
      'uid': 'pl-1',
      'entries': <String>[ids[2]],
    })).undo!;
    expect(await uidsOf('pl-1'), <String>['t-3', 't-1', 't-2']);
    expect(await revert(id, first), OpUndoStatus.done);
    expect(await entriesOf('pl-1'), ids);

    final OpUndoRecord second = (await run(id, <String, Object?>{
      'uid': 'pl-1',
      'entries': <String>[ids[2]],
    })).undo!;
    await db.reorderMusicPlaylist('pl-1', <int>[int.parse(ids[1])], at: 9);
    expect(await revert(id, second), OpUndoStatus.superseded);
    expect(await uidsOf('pl-1'), <String>['t-2', 't-3', 't-1']);
    await expectLater(
      run(id, <String, Object?>{
        'uid': 'nope',
        'entries': <String>['1'],
      }),
      fails(404),
    );
  });

  test('智能歌单：能看、能改名，不能加歌 / 移除 / 重排', () async {
    await db.addMusicPlaylistEntries('pl-1', <String>['t-1'], at: 5);
    final String entry = (await entriesOf('pl-1')).single;
    await makeSmart('pl-1');
    expect(
      (await run('music.playlist.tracks', <String, Object?>{
        'uid': 'pl-1',
      })).value['smart'],
      isTrue,
    );
    await run('music.playlist.rename', <String, Object?>{
      'uid': 'pl-1',
      'name': 'S',
    });
    await expectLater(
      run('music.playlist.add-tracks', <String, Object?>{
        'uid': 'pl-1',
        'tracks': <String>['t-2'],
      }),
      fails(409, 'smart_playlist'),
    );
    for (final String id in <String>[
      'music.playlist.remove-tracks',
      'music.playlist.order-tracks',
    ]) {
      await expectLater(
        run(id, <String, Object?>{
          'uid': 'pl-1',
          'entries': <String>[entry],
        }),
        fails(409, 'smart_playlist'),
      );
    }
    expect(await uidsOf('pl-1'), <String>['t-1']);
  });

  test('看曲目：上锁专辑的不列；没有的歌单 404', () async {
    await db.addMusicPlaylistEntries('pl-1', <String>['t-1', 't-3'], at: 5);
    await db.setMediaLocked(TagHostKind.musicAlbum, 'al-2', true);
    final Map<Object?, Object?> value = (await run(
      'music.playlist.tracks',
      <String, Object?>{'uid': 'pl-1'},
    )).value;
    expect(
      (value['tracks']! as List<Object?>).map(
        (Object? t) => (t! as Map<Object?, Object?>)['uid'],
      ),
      <String>['t-1'],
    );
    await expectLater(
      run('music.playlist.tracks', <String, Object?>{'uid': 'nope'}),
      fails(404),
    );
  });
}
