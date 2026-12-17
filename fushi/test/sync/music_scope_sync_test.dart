import 'package:drift/drift.dart' show DatabaseConnection, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/online_library_items.dart';
import 'package:fushi/src/sync/settings_sync.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart';
import 'package:fushi_engine/sync/media_link_sync.dart';
import 'package:fushi_engine/sync/tag_sync.dart';

final class _ScopedDatabase extends FushiDatabase {
  _ScopedDatabase()
    : super.forTesting(DatabaseConnection(NativeDatabase.memory()));

  @override
  Set<String> lockedMusicPluginIds() => <String>{'locked'};
}

void main() {
  test('首次设置到上锁之间不发摘要，远端不能替换，普通作品上锁后恢复同步', () async {
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    addTearDown(db.close);
    const String verifier = '{"v":1,"hash":"local"}';
    await db.setDeviceLockVerifier(verifier);
    expect((await loadLocalTagManifest(db)).lockCredential, isNull);
    expect(
      await db.mergeRemoteLockCredential((
        verifier: 'remote',
        updatedAt: DateTime.now().millisecondsSinceEpoch + 1,
      )),
      isFalse,
    );
    await db.setMediaLocked(TagHostKind.musicAlbum, 'album', true);
    expect((await loadLocalTagManifest(db)).lockCredential?.verifier, verifier);
    await db.setDeviceLockVerifier(null);
    expect((await loadLocalTagManifest(db)).lockCredential?.verifier, isNull);
  });

  for (final bool plugin in <bool>[true, false]) {
    test('本机锁不发布口令，不接受远端替换或删除，普通作品仍同步（插件=$plugin）', () async {
      final FushiDatabase db = plugin
          ? _ScopedDatabase()
          : FushiDatabase.forTesting(
              DatabaseConnection(NativeDatabase.memory()),
            );
      final FushiDatabase peer = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      addTearDown(db.close);
      addTearDown(peer.close);
      await db.setMediaLockCredential('local', at: 1);
      if (!plugin) {
        expect(
          (await loadLocalTagManifest(db)).lockCredential?.verifier,
          'local',
        );
        final int id = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Empty',
            mediaKind: SourceLibraryKind.music.dbValue,
            rootPath: '/empty',
            createdAt: 1,
          ),
        );
        await db.lockMusicSource(id);
      }
      for (final FushiDatabase side in <FushiDatabase>[db, peer]) {
        await side.insertEpubBook(
          EpubBooksCompanion.insert(
            bookKey: 'book',
            title: 'Book',
            epubPath: '/book.epub',
            extractDir: rootRegistry.toStored('/tmp/book'),
            chapterCount: 1,
            chaptersJson: '["ch1"]',
            importedAt: 0,
          ),
        );
      }
      await peer.setMediaLocked(TagHostKind.epub, 'book', true, at: 2);
      await peer.setMediaLockCredential('remote', at: 3);
      await applyTagManifest(db, await loadLocalTagManifest(peer));
      expect(await db.lockedEntryKeys(TagHostKind.epub), contains('book'));
      expect((await loadLocalTagManifest(db)).lockCredential, isNull);
      expect((await db.mediaLockCredential())?.verifier, 'local');
      await peer.setMediaLockCredential(null, at: 4);
      final TagManifest deleted = await loadLocalTagManifest(peer);
      expect(deleted.lockCredential, (verifier: null, updatedAt: 4));
      await applyTagManifest(db, deleted);
      expect((await db.mediaLockCredential())?.verifier, 'local');
      await db.setMediaLockCredential(null, at: 5);
      expect((await loadLocalTagManifest(db)).lockCredential, isNull);
    });
  }

  test('来源继承的专辑标记、曲目关联和专辑关联均不发布', () async {
    final _ScopedDatabase db = _ScopedDatabase();
    addTearDown(db.close);
    final int id = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Library',
        mediaKind: SourceLibraryKind.music.dbValue,
        rootPath: '/music',
        createdAt: 1,
      ),
    );
    await db.writeMusicScanBatch(
      MusicScanBatchWrite(
        tracks: <MusicTracksCompanion>[
          MusicTracksCompanion.insert(
            trackUid: 'track',
            path: rootRegistry.toStored('/music/test.mp3'),
            sourceId: Value<int?>(id),
            title: 'track',
            albumUid: const Value<String?>('album'),
            fileMtimeAt: 1,
            fileSize: 1,
            addedAt: 1,
          ),
        ],
        albums: <MusicAlbumsCompanion>[
          MusicAlbumsCompanion.insert(
            albumUid: 'album',
            title: 'album',
            addedAt: 1,
            updatedAt: 1,
          ),
        ],
        artists: const <MusicArtistsCompanion>[],
        credits: const <MusicTrackCreditsCompanion>[],
      ),
    );
    await db.setMediaNsfw(TagHostKind.musicAlbum, 'album', true, at: 2);
    for (final MediaLinkKind kind in <MediaLinkKind>[
      MediaLinkKind.musicAlbum,
      MediaLinkKind.musicTrack,
    ]) {
      await db.upsertManualMediaLink(
        relation: MediaLinkRelation.sameWork,
        from: (kind: MediaLinkKind.videoEpisode, key: 'video'),
        to: (
          kind: kind,
          key: kind == MediaLinkKind.musicAlbum ? 'album' : 'track',
        ),
        at: 3,
      );
    }
    expect((await loadLocalTagManifest(db)).entries, hasLength(1));
    expect((await loadLocalMediaLinkManifest(db)).links, hasLength(2));
    await db.setMediaPlayCoverage(kMediaPlayCoverageMusic, 'track', '[]');
    await db.setMediaPlayCoverage(kMediaPlayCoverageMusic, 'public', '[]');
    await db.upsertStudySegmentsIfNewer(<StudySegmentsCompanion>[
      for (final String key in <String>['track', 'public'])
        StudySegmentsCompanion.insert(
          uid: key,
          deviceId: 'device',
          mediaKind: kActivityMediaMusic,
          mediaKey: key,
          title: key,
          startAt: 100,
          endAt: 200,
          dateKey: '2026-08-29',
          hour: 12,
          durationMs: const Value<int>(100),
          updatedAt: 200,
        ),
    ]);
    await db.lockMusicSource(id);
    expect(
      (await AggregateSyncService(
        db,
      ).materializeLocalSnapshot()).studySegments.single.mediaKey,
      'public',
    );
    expect(
      (await loadLocalStateSyncEntries(db)).values.single.row,
      stateSyncCoverageRowKey(kMediaPlayCoverageMusic, 'public'),
    );
    expect((await loadLocalTagManifest(db)).entries, isEmpty);
    expect((await loadLocalMediaLinkManifest(db)).links, isEmpty);
  });

  test('锁定插件的在库和移除记录不进入在线清单，公开插件照常同步', () async {
    final _ScopedDatabase db = _ScopedDatabase();
    addTearDown(db.close);
    await db.setPref('music_online_sources', 's:[{"id":"plugin:locked"}]');
    await db.setPref('music_lyrics_providers', 's:[{"id":"plugin:locked"}]');
    final Map<String, PortableSettingValue> prefs =
        await loadLocalPortableSettings(db);
    expect(prefs.containsKey('music_online_sources'), isFalse);
    expect(prefs.containsKey('music_lyrics_providers'), isFalse);
    for (final String id in <String>['locked', 'public']) {
      await db.addMusicRemoteTrackToLibrary(
        MusicRemoteTracksCompanion.insert(
          trackUid: id,
          kind: 'plugin',
          sourceKey: id,
          itemId: 'item',
          title: 'title',
          createdAt: 1,
          updatedAt: 1,
        ),
        at: 1,
      );
    }
    expect(
      (await buildLocalOnlineLibraryManifest(
        db,
        deviceId: 'test',
      )).items.single.key,
      'public',
    );
    await db.removeMusicRemoteTrackFromLibrary('locked', at: 2);
    expect(
      (await buildLocalOnlineLibraryManifest(
        db,
        deviceId: 'test',
      )).items.single.key,
      'public',
    );
  });
}
