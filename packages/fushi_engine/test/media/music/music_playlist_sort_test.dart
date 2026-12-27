import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';
import 'package:test/test.dart';

void main() {
  late FushiDatabase db;
  late Map<String, String> uids;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    uids = <String, String>{
      for (final (String name, int at) in <(String, int)>[
        ('CD 10', 3),
        ('CD 2', 1),
        ('Album', 2),
      ])
        name: (await db.createMusicPlaylist(name, at: at)).playlistUid,
    };
    // 改名推进 updated_at：CD 2 成了最近修改。
    await db.renameMusicPlaylist(uids['CD 2']!, 'CD 2', at: 10);
  });
  tearDown(() => db.close());

  Future<List<String>> names(MusicPlaylistSort sort) async => <String>[
    for (final MusicPlaylistRow p in sortMusicPlaylists(
      await db.listMusicPlaylists(),
      sort,
    ))
      p.name,
  ];

  Future<void> reorder(List<String> order, {int at = 50}) =>
      db.reorderMusicPlaylists(<String>[
        for (final String n in order) uids[n]!,
      ], at: at);

  test('名称按数字自然序；创建 / 修改时间新的在前', () async {
    expect(await names(MusicPlaylistSort.name), <String>[
      'Album',
      'CD 2',
      'CD 10',
    ]);
    expect(await names(MusicPlaylistSort.created), <String>[
      'CD 10',
      'Album',
      'CD 2',
    ]);
    expect((await names(MusicPlaylistSort.updated)).first, 'CD 2');
  });

  test('手动：按拖出来的次序；没列到的接在后面；拖动不算「修改」；新建的排最前', () async {
    final Map<String, int> before = <String, int>{
      for (final MusicPlaylistRow p in await db.listMusicPlaylists())
        p.name: p.updatedAt,
    };
    await reorder(<String>['CD 10', 'CD 2', 'Album']);
    expect(await names(MusicPlaylistSort.manual), <String>[
      'CD 10',
      'CD 2',
      'Album',
    ]);
    await reorder(<String>['Album'], at: 51);
    expect(await names(MusicPlaylistSort.manual), <String>[
      'Album',
      'CD 10',
      'CD 2',
    ]);
    expect(<String, int>{
      for (final MusicPlaylistRow p in await db.listMusicPlaylists())
        p.name: p.updatedAt,
    }, before);
    await db.createMusicPlaylist('New', at: 60);
    expect((await names(MusicPlaylistSort.manual)).first, 'New');
  });

  test('第一次切到手动先记下当前看到的次序；排过之后再切不覆盖', () async {
    MusicPlaylistSort stored = MusicPlaylistSort.created;
    Future<void> go(MusicPlaylistSort next) => switchMusicPlaylistSort(
      db,
      current: stored,
      next: next,
      at: 70,
      write: (MusicPlaylistSort s) async => stored = s,
    );
    await go(MusicPlaylistSort.manual);
    expect(stored, MusicPlaylistSort.manual);
    expect(await names(stored), <String>['CD 10', 'Album', 'CD 2']);
    await reorder(<String>['CD 2', 'Album', 'CD 10']);
    await go(MusicPlaylistSort.name);
    await go(MusicPlaylistSort.manual);
    expect(await names(stored), <String>['CD 2', 'Album', 'CD 10']);
  });

  test('偏好决定 listMusicPlaylistsSorted 的次序；不认识的值按名称', () async {
    await reorder(<String>['CD 10', 'Album', 'CD 2']);
    Future<List<String>> listed(String wire) async {
      await db.setPref(
        kMusicPlaylistSortPrefName,
        kMusicPlaylistSortPref.encode(wire)!,
      );
      return <String>[
        for (final MusicPlaylistRow p in await listMusicPlaylistsSorted(db))
          p.name,
      ];
    }

    expect(await listed('manual'), <String>['CD 10', 'Album', 'CD 2']);
    expect(await listed('someday'), <String>['Album', 'CD 2', 'CD 10']);
  });
}
