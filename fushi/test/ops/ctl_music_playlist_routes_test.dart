// `music.playlist.sort`（反馈 E6JyQQf6Qy）：真库，经路由调用。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';

import 'package:fushi/src/ops/ctl_music_playlist_routes.dart';
import 'package:fushi/src/ops/op_gates.dart';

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
    ).single;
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
}
