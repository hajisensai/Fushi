import 'package:drift/drift.dart' show QueryRow;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// 存储页删一张生成的音乐封面的数据库一步（拍板台 design-arch-b1-cover-anime4k）：同一个
/// 事务里清掉专辑封面与播放快照封面；服务器下载行也指着时什么都不动。
void main() {
  late FushiDatabase db;
  const String cover = '/docs/music_covers/rel-1.jpg';
  const String other = '/docs/music_covers/rel-2.jpg';

  Future<void> insertAlbum(String uid, String coverPath) => db.customStatement(
    'INSERT INTO music_albums (album_uid, title, cover_path, added_at, '
    'updated_at) VALUES (?, ?, ?, 0, 0)',
    <Object?>[uid, uid, rootRegistry.toStored(coverPath).encode()],
  );

  Future<String?> albumCover(String uid) async =>
      rootRegistry.resolveNullable((await db.getMusicAlbum(uid))?.coverPath);

  Future<List<Object?>> playEventCovers() async => <Object?>[
    for (final QueryRow row
        in await db
            .customSelect(
              'SELECT cover_path, source_cover FROM music_play_events '
              'ORDER BY id',
            )
            .get())
      (row.data['cover_path'], row.data['source_cover']),
  ];

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() => db.close());

  test('清掉指着它的专辑封面与播放快照封面，别的封面不动', () async {
    await insertAlbum('a1', cover);
    await insertAlbum('a2', cover);
    await insertAlbum('a3', other);
    final String stored = rootRegistry.toStored(cover).encode();
    await db.customStatement(
      'INSERT INTO music_play_events (track_uid, started_at, cover_path, '
      'source_cover) VALUES (?, 0, ?, ?)',
      <Object?>['t1', stored, stored],
    );

    expect(
      <String>{
        for (final (:String albumUid, title: _, coverPath: _)
            in await db.allMusicAlbumCoverPaths())
          albumUid,
      },
      <String>{'a1', 'a2', 'a3'},
    );
    expect(
      await db.releaseGeneratedMusicCover(rootRegistry.toStored(cover)),
      CoverReleaseOutcome.released,
    );

    expect(await albumCover('a1'), isNull);
    expect(await albumCover('a2'), isNull);
    expect(await albumCover('a3'), other);
    expect(await playEventCovers(), <Object?>[(null, null)]);
  });

  test('服务器下载行也指着时什么都不动', () async {
    await insertAlbum('a1', cover);
    await db.customStatement(
      'INSERT INTO music_server_downloads (track_uid, source_key, item_id, '
      'file_path, cover_path, downloaded_at) VALUES (?, ?, ?, ?, ?, 0)',
      <Object?>[
        't1',
        'k',
        'i',
        rootRegistry.toStored('/downloads/t1.flac').encode(),
        rootRegistry.toStored(cover).encode(),
      ],
    );

    expect(
      await db.releaseGeneratedMusicCover(rootRegistry.toStored(cover)),
      CoverReleaseOutcome.referencedElsewhere,
    );
    expect(await albumCover('a1'), cover);
  });
}
