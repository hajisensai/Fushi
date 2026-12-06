import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// BUG-5806：`music_tracks.path_key` 按逻辑路径算、与根表无关。根一挪（数据根迁移、iOS
/// 换容器 UUID、来源换挂载点）同一个文件仍是同一个键，重扫认回原来的 `track_uid`；来源
/// 登记 / 删除时库里的值改判根，键在同一事务里跟着重算。
void main() {
  late FushiDatabase db;
  late DatabaseRootsBinding binding;

  setUp(() async {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/a'}),
    );
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    binding = await bindDatabaseDefinedRoots(db);
  });

  tearDown(() async {
    await binding.cancel();
    await db.close();
    rootRegistry.reset();
  });

  MusicScanBatchWrite batchOf(String uid, String path) => MusicScanBatchWrite(
    tracks: <MusicTracksCompanion>[
      MusicTracksCompanion.insert(
        trackUid: uid,
        path: rootRegistry.toStored(path),
        title: uid,
        fileMtimeAt: 1,
        fileSize: 1,
        addedAt: 1,
      ),
    ],
    albums: const <MusicAlbumsCompanion>[],
    artists: const <MusicArtistsCompanion>[],
    credits: const <MusicTrackCreditsCompanion>[],
  );

  test('比较键只看逻辑路径：根下取「根 + rel」，Windows 宿主上 rel 折小写', () {
    final StoredPath rooted = StoredPath.inRoot(
      StorageRootId.documents,
      'Music/A.flac',
    );
    expect(
      musicTrackStoredPathKey(rooted, context: p.posix),
      'fushi-root://documents/Music/A.flac',
    );
    expect(
      musicTrackStoredPathKey(rooted, context: p.windows),
      'fushi-root://documents/music/a.flac',
    );
    expect(
      musicTrackStoredPathKey(
        StoredPath.inSource(3, 'X/y.flac'),
        context: p.windows,
      ),
      'fushi-src://3/x/y.flac',
    );
    expect(
      musicTrackStoredPathKey(
        StoredPath.external(r'E:\Music\B.flac'),
        context: p.windows,
      ),
      musicTrackPathKey(r'E:\Music\B.flac', context: p.windows),
    );
  });

  test('根 A 下入库，换成根 B（rel 相同）后再扫描：认回同一个 track_uid', () async {
    await db.writeMusicScanBatch(batchOf('t-old', '/a/music/x.flac'));
    final String keyBefore =
        (await db.select(db.musicTracks).getSingle()).pathKey!;

    // 数据根搬家 / iOS 换容器：同一个根换了位置，库里的逻辑路径不变。
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/b'}),
    );
    final Map<String, String> remap = await db.writeMusicScanBatch(
      batchOf('t-new', '/b/music/x.flac'),
    );

    expect(remap, <String, String>{'t-new': 't-old'});
    final MusicTrackRow row = await db.select(db.musicTracks).getSingle();
    expect(row.trackUid, 't-old');
    expect(row.pathKey, keyBefore);
    expect(rootRegistry.tryResolve(row.path), '/b/music/x.flac');
  });

  test('登记来源：落在它根下的外部路径收编成 fushi-src，键随之重算，重扫认回原行', () async {
    await db.writeMusicScanBatch(batchOf('t-ext', '/mnt/m/x.flac'));
    expect(
      (await db.select(db.musicTracks).getSingle()).path,
      StoredPath.external('/mnt/m/x.flac'),
    );

    final int id = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'M',
        mediaKind: 'music',
        rootPath: '/mnt/m',
        createdAt: 1,
      ),
    );
    final MusicTrackRow adopted = await db.select(db.musicTracks).getSingle();
    expect(adopted.path, StoredPath.inSource(id, 'x.flac'));
    expect(adopted.pathKey, musicTrackStoredPathKey(adopted.path));

    final Map<String, String> remap = await db.writeMusicScanBatch(
      batchOf('t-scan', '/mnt/m/x.flac'),
    );
    expect(remap, <String, String>{'t-scan': 't-ext'});
    expect((await db.select(db.musicTracks).get()).single.trackUid, 't-ext');
  });

  test('删来源：值落回外部路径，键在同一事务里跟着重算', () async {
    final int id = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'M',
        mediaKind: 'music',
        rootPath: '/mnt/m',
        createdAt: 1,
      ),
    );
    await db.writeMusicScanBatch(batchOf('t1', '/mnt/m/x.flac'));
    expect(
      (await db.select(db.musicTracks).getSingle()).path,
      StoredPath.inSource(id, 'x.flac'),
    );

    await db.deleteMediaSource(id);
    final MusicTrackRow row = await db.select(db.musicTracks).getSingle();
    expect(row.path, StoredPath.external('/mnt/m/x.flac'));
    expect(row.pathKey, musicTrackStoredPathKey(row.path));
  });
}
