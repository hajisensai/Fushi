import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';

Future<FushiDatabase> _openDb() async {
  final db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

MediaSourcesCompanion _source({
  String label = 'Folder',
  String mediaKind = 'book',
  String rootPath = '/srv/media',
  int sortOrder = 0,
}) => MediaSourcesCompanion.insert(
  label: label,
  mediaKind: mediaKind,
  rootPath: rootPath,
  createdAt: 1000,
  sortOrder: Value(sortOrder),
);

void main() {
  group('MediaSources table', () {
    test('insert returns id and getById round-trips with defaults', () async {
      final db = await _openDb();
      final id = await db.insertMediaSource(_source());
      expect(id, greaterThan(0));

      final row = await db.getMediaSourceById(id);
      expect(row, isNotNull);
      expect(row!.label, 'Folder');
      expect(row.mediaKind, 'book');
      expect(row.rootPath, '/srv/media');
      // Defaults (TODO-817): local transport, recursive, zero media count,
      // null config (no credentials), null scan timestamps.
      expect(row.transport, 'local');
      expect(row.recursive, isTrue);
      expect(row.mediaCount, 0);
      expect(row.configJson, isNull);
      expect(row.lastScannedAt, isNull);
      expect(row.lastScanError, isNull);
    });

    test('getById returns null for missing id', () async {
      final db = await _openDb();
      expect(await db.getMediaSourceById(999), isNull);
    });

    test('getAllMediaSources orders by sortOrder then id', () async {
      final db = await _openDb();
      final idB = await db.insertMediaSource(
        _source(label: 'B', sortOrder: 5, rootPath: '/b'),
      );
      final idA = await db.insertMediaSource(
        _source(label: 'A', sortOrder: 1, rootPath: '/a'),
      );
      final idC = await db.insertMediaSource(
        _source(label: 'C', sortOrder: 1, rootPath: '/c'),
      );

      final all = await db.getAllMediaSources();
      expect(all.map((r) => r.label).toList(), ['A', 'C', 'B']);
      // Same sortOrder (1): A inserted before C, so id tiebreak keeps A first.
      expect(all[0].id, idA);
      expect(all[1].id, idC);
      expect(all[2].id, idB);
    });

    test('getMediaSourcesByKind filters by mediaKind', () async {
      final db = await _openDb();
      await db.insertMediaSource(
        _source(label: 'Book1', mediaKind: 'book', rootPath: '/b1'),
      );
      await db.insertMediaSource(
        _source(label: 'Vid1', mediaKind: 'video', rootPath: '/v1'),
      );
      await db.insertMediaSource(
        _source(label: 'Book2', mediaKind: 'book', rootPath: '/b2'),
      );

      final books = await db.getMediaSourcesByKind('book');
      expect(books.map((r) => r.label).toSet(), {'Book1', 'Book2'});
      final videos = await db.getMediaSourcesByKind('video');
      expect(videos.map((r) => r.label).toList(), ['Vid1']);
    });

    test('updateMediaSourceScanResult writes through', () async {
      final db = await _openDb();
      final id = await db.insertMediaSource(_source());
      final scannedAt = DateTime.fromMillisecondsSinceEpoch(1700000000000);

      await db.updateMediaSourceScanResult(
        id: id,
        mediaCount: 42,
        lastScannedAt: scannedAt,
        lastScanError: 'partial',
      );
      final row = await db.getMediaSourceById(id);
      expect(row!.mediaCount, 42);
      expect(row.lastScannedAt, scannedAt);
      expect(row.lastScanError, 'partial');
    });

    test('updateMediaSourceLabel writes through', () async {
      final db = await _openDb();
      final id = await db.insertMediaSource(_source(label: 'Old'));
      await db.updateMediaSourceLabel(id, 'New');
      final row = await db.getMediaSourceById(id);
      expect(row!.label, 'New');
    });

    test('deleteMediaSource removes the row', () async {
      final db = await _openDb();
      final id = await db.insertMediaSource(_source());
      expect(await db.getAllMediaSources(), hasLength(1));
      final removed = await db.deleteMediaSource(id);
      expect(removed, 1);
      expect(await db.getAllMediaSources(), isEmpty);
    });
  });

  // TODO-1036：累计拥有数，区别于 mediaCount（上次扫描新增数）。
  group('countMediaBySourceId', () {
    Future<void> insertEpub(
      FushiDatabase db,
      String bookKey, {
      int? sourceId,
    }) => db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: bookKey,
        epubPath: '/tmp/$bookKey.epub',
        extractDir: rootRegistry.toStored('/tmp/$bookKey'),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1000,
        sourceId: Value(sourceId),
      ),
    );

    Future<void> insertVideo(
      FushiDatabase db,
      String bookUid, {
      int? sourceId,
    }) => db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: bookUid,
        title: bookUid,
        videoPath: rootRegistry.toStored('/tmp/$bookUid.mp4'),
        sourceId: Value(sourceId),
      ),
    );

    test('counts epub_books that point at the source (book kind)', () async {
      final db = await _openDb();
      final id = await db.insertMediaSource(_source(mediaKind: 'book'));

      await insertEpub(db, 'B1', sourceId: id);
      await insertEpub(db, 'B2', sourceId: id);
      await insertEpub(db, 'B3', sourceId: id);

      expect(await db.countMediaBySourceId(id, SourceLibraryKind.book), 3);
    });

    test('isolates by source_id (other source not counted)', () async {
      final db = await _openDb();
      final id = await db.insertMediaSource(_source(mediaKind: 'book'));
      final other = await db.insertMediaSource(
        _source(mediaKind: 'book', rootPath: '/other'),
      );

      await insertEpub(db, 'B1', sourceId: id);
      await insertEpub(db, 'B2', sourceId: id);
      await insertEpub(db, 'B3', sourceId: id);
      // Different source + a manual (null source) book must not leak in.
      await insertEpub(db, 'Other', sourceId: other);
      await insertEpub(db, 'Manual');

      expect(await db.countMediaBySourceId(id, SourceLibraryKind.book), 3);
      expect(await db.countMediaBySourceId(other, SourceLibraryKind.book), 1);
    });

    test('counts video_books for video kind', () async {
      final db = await _openDb();
      final id = await db.insertMediaSource(_source(mediaKind: 'video'));

      await insertVideo(db, 'video/v1', sourceId: id);
      await insertVideo(db, 'video/v2', sourceId: id);

      expect(await db.countMediaBySourceId(id, SourceLibraryKind.video), 2);
    });

    test(
      'counts live music_tracks for music kind, excluding soft-deleted',
      () async {
        final db = await _openDb();
        final id = await db.insertMediaSource(_source(mediaKind: 'music'));
        final other = await db.insertMediaSource(
          _source(mediaKind: 'music', rootPath: '/srv/other'),
        );
        Future<void> track(String uid, int? sourceId, {int? deletedAt}) => db
            .into(db.musicTracks)
            .insert(
              MusicTracksCompanion.insert(
                trackUid: uid,
                sourceId: Value(sourceId),
                path: rootRegistry.toStored('/srv/media/$uid.flac'),
                title: uid,
                fileMtimeAt: 1,
                fileSize: 1,
                addedAt: 1,
                deletedAt: Value(deletedAt),
              ),
            );
        await track('t1', id);
        await track('t2', id);
        await track('t3', id, deletedAt: 5);
        await track('t4', other);

        expect(await db.countMediaBySourceId(id, SourceLibraryKind.music), 2);
        expect(
          await db.countMediaBySourceId(other, SourceLibraryKind.music),
          1,
        );
      },
    );

    test('returns 0 for a source with no media', () async {
      final db = await _openDb();
      final id = await db.insertMediaSource(_source());
      expect(await db.countMediaBySourceId(id, SourceLibraryKind.book), 0);
    });

    // 第 3 批 E3 起游戏来源的成员也落 source_entries，这里按它的 primary 行计数（不再抛
    // ArgumentError 让调用方去扫描索引偏好里数）；有成员时的计数见 game_source_scanner_test。
    test('game sources count primary source_entries (none → 0)', () async {
      final db = await _openDb();
      final id = await db.insertMediaSource(_source());
      expect(await db.countMediaBySourceId(id, SourceLibraryKind.game), 0);
    });
  });
}
