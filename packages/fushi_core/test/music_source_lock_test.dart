import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

void main() {
  late FushiDatabase db;
  late DatabaseRootsBinding binding;
  late int id;
  setUp(() async {
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{
        StorageRootId.documents: '/data',
      }),
    );
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    binding = await bindDatabaseDefinedRoots(db);
    id = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Folder',
        mediaKind: 'music',
        rootPath: '/library',
        createdAt: 1,
        configJson: const Value<String?>('{"iosBookmark":"old"}'),
      ),
    );
  });
  tearDown(() async {
    await binding.cancel();
    await db.close();
    rootRegistry.reset();
  });
  Future<void> scan(String uid, String? album) async {
    await db.writeMusicScanBatch(
      MusicScanBatchWrite(
        tracks: <MusicTracksCompanion>[
          MusicTracksCompanion.insert(
            trackUid: uid,
            sourceId: Value<int?>(id),
            path: StoredPath.inSource(id, '$uid.flac'),
            title: uid,
            albumUid: Value<String?>(album),
            fileMtimeAt: 1,
            fileSize: 1,
            addedAt: 1,
          ),
        ],
        albums: <MusicAlbumsCompanion>[
          if (album != null)
            MusicAlbumsCompanion.insert(
              albumUid: album,
              title: 'Album',
              addedAt: 1,
              updatedAt: 1,
            ),
        ],
        artists: const <MusicArtistsCompanion>[],
        credits: const <MusicTrackCreditsCompanion>[],
      ),
    );
  }

  Future<void> checkLocked() async {
    final List<MusicTrackRow> tracks = await db.select(db.musicTracks).get();
    expect(tracks, isNotEmpty);
    for (final MusicTrackRow track in tracks) {
      expect(
        await db.isMediaLocked(TagHostKind.musicAlbum, track.albumUid!),
        isTrue,
      );
      expect(
        await db.isMediaPrivate(TagHostKind.musicAlbum, track.albumUid!),
        isTrue,
      );
    }
  }

  test(
    'untagged tracks group by top folder and retain privacy across discs',
    () async {
      await db.lockMusicSource(id);
      await scan('first/disc1/one', null);
      await scan('first/disc2/two', null);
      await scan('second/three', null);
      final List<MusicAlbumRow> albums = await db.listMusicAlbums();
      expect(
        albums.map((MusicAlbumRow row) => row.title),
        unorderedEquals(<String>['first', 'second']),
      );
      expect(
        albums.every((MusicAlbumRow row) => !row.albumUid.contains(row.title)),
        isTrue,
      );
      await checkLocked();
    },
  );

  test(
    'locked source protects existing and rescanned loose tracks and new albums',
    () async {
      await scan('first', null);
      expect(await db.isMusicSourceLocked(id), isFalse);
      await db.lockMusicSource(id);
      await checkLocked();
      final MediaSourceRow source = (await db.getMediaSourceById(id))!;
      expect(source.isPrivate, isTrue);
      expect(sourceBookmarkFromConfig(source.configJson), 'old');
      await db.updateMediaSourceConfigJson(
        id,
        configWithSourceBookmark(null, 'new'),
      );
      expect(await db.isMusicSourceLocked(id), isTrue);
      await scan('first', null);
      await scan('second', 'album-2');
      await scan('third', null);
      await checkLocked();
    },
  );
  test('album and remote changes cannot clear inherited flags', () async {
    await db.lockMusicSource(id);
    await scan('first', 'album-1');
    const TagHostKind kind = TagHostKind.musicAlbum;
    expect(await db.lockedMusicSourceAlbumUids(), <String>{'album-1'});
    await expectLater(
      db.setMediaPrivate(kind, 'album-1', false),
      throwsArgumentError,
    );
    await expectLater(
      db.setMediaLocked(kind, 'album-1', false),
      throwsArgumentError,
    );
    final int now = DateTime.now().millisecondsSinceEpoch;
    expect(
      await db.mergeRemoteLockClock(kind, 'album-1', (
        clearedAt: now,
        lockedAt: null,
      )),
      isFalse,
    );
    expect(
      await db.mergeRemotePrivacyClock(kind, 'album-1', (
        clearedAt: now,
        privateAt: null,
      )),
      isFalse,
    );
    await checkLocked();
  });

  test('failed protection rolls back entire scan batch', () async {
    await db.lockMusicSource(id);
    await db.customStatement(
      "CREATE TRIGGER reject_lock BEFORE INSERT ON media_locked_flags BEGIN SELECT RAISE(ABORT, 'denied'); END",
    );
    await expectLater(scan('first', 'album-1'), throwsA(anything));
    expect(await db.select(db.musicTracks).get(), isEmpty);
    expect(await db.select(db.musicAlbums).get(), isEmpty);
  });
}
