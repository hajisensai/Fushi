import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_audio/src/audiobook/audiobook_repository.dart';
import 'package:fushi_audio/src/audiobook/audiobook_storage.dart';
import 'package:fushi_audio/src/audiobook/srt_book_model.dart';
import 'package:fushi_audio/src/audiobook/srt_book_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// BUG-5828：删有声书必须连它的配对 srt_books 行一起删（一个 DB 级联），脏行愈合
/// 只撤 `audiobooks` 行，存量孤儿配对行由启动修复按窄判据收掉。
///
/// 这一层锁的是 repository / DB 契约；书架顶替规则（`audiobookShadowedBookKeys`）与
/// 互联 host / 备份剥离两个调用方在 app 侧测试里各锁一遍。
void main() {
  late Directory docsDir;
  late FushiDatabase db;

  setUp(() async {
    docsDir = await Directory.systemTemp.createTemp('fushi_ab_delete_pair_');
    AudiobookStorage.documentsRootResolver = () async => docsDir;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    AudiobookStorage.documentsRootResolver = null;
    if (docsDir.existsSync()) docsDir.deleteSync(recursive: true);
  });

  /// 工作室 / 导入对话框落下的形态：带对齐的 `audiobooks` 行，音频与对齐字幕都在
  /// `persistDir(bookKey)` 里；配对行指着同一批文件。
  Future<List<String>> seedAlignedAudiobook(
    String bookKey, {
    String? pairedUid,
  }) async {
    final Directory dir = await AudiobookStorage.ensurePersistDir(bookKey);
    final File audio = File(p.join(dir.path, 'tts_0.m4a'))
      ..writeAsStringSync('AUDIO');
    final File align = File(p.join(dir.path, 'book.srt'))
      ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nhi\n');
    final AudiobookRepository repo = AudiobookRepository(db);
    await repo.ensureAudiobook(bookKey);
    await repo.replaceAlignment(
      bookKey: bookKey,
      format: 'srt',
      path: align.path,
    );
    await repo.replaceAudio(bookKey: bookKey, audioPaths: <String>[audio.path]);
    await SrtBookRepository(db).save(
      SrtBook()
        ..uid = pairedUid ?? epubBackedSrtBookUid(bookKey)
        ..title = bookKey
        ..srtPath = align.path
        ..audioPaths = <String>[audio.path]
        ..importedAt = 1
        ..bookKey = bookKey,
    );
    return <String>[audio.path, align.path];
  }

  Future<void> seedSrtBook({
    required String uid,
    required String bookKey,
    List<String>? audioPaths,
  }) => SrtBookRepository(db).save(
    SrtBook()
      ..uid = uid
      ..title = uid
      ..srtPath = '/subs/$uid.srt'
      ..audioPaths = audioPaths
      ..importedAt = 1
      ..bookKey = bookKey,
  );

  Future<List<String>> srtUids() async =>
      <String>[for (final SrtBookRow r in await db.getAllSrtBooks()) r.uid]
        ..sort();

  group('deleteAudiobook removes the paired srt row in the same step', () {
    test(
      'studio / import-dialog paired row is gone, persist dir too',
      () async {
        final List<String> files = await seedAlignedAudiobook('BK');
        expect(await srtUids(), <String>[epubBackedSrtBookUid('BK')]);

        await AudiobookRepository(db).deleteAudiobook('BK');

        expect(await db.getAudiobookByBookKey('BK'), isNull);
        expect(await srtUids(), isEmpty);
        for (final String f in files) {
          expect(File(f).existsSync(), isFalse);
        }
      },
    );

    test('a downloaded paired row that kept the peer uid is removed too '
        '(pairing is by bookKey, not by uid shape)', () async {
      await seedAlignedAudiobook('local', pairedUid: 'srtbook_epub_host');

      await AudiobookRepository(db).deleteAudiobook('local');

      expect(await srtUids(), isEmpty);
    });

    test('standalone subtitle books survive', () async {
      await seedAlignedAudiobook('BK');
      await seedSrtBook(uid: 'srtbook_1', bookKey: '');
      await seedSrtBook(uid: 'srtbook_2', bookKey: 'generated-body');

      await AudiobookRepository(db).deleteAudiobook('BK');

      expect(await srtUids(), <String>['srtbook_1', 'srtbook_2']);
    });

    test('an unaligned (dirty) audiobooks row does not own the srt row next '
        'to it: user delete drops only the dirty row', () async {
      await seedSrtBook(uid: 'srtbook_9', bookKey: 'K');
      final AudiobookRepository repo = AudiobookRepository(db);
      await repo.ensureAudiobook('K');
      await repo.replaceAudio(bookKey: 'K', audioPaths: <String>['/old.mp3']);

      await repo.deleteAudiobook('K');

      expect(await db.getAudiobookByBookKey('K'), isNull);
      expect(await srtUids(), <String>['srtbook_9']);
    });

    test('sync everywhere writes one audiobook tombstone and no srtbook '
        'tombstone (bookKey identity covers the paired row)', () async {
      await seedAlignedAudiobook('BK');

      await AudiobookRepository(
        db,
      ).deleteAudiobook('BK', propagateDeletion: true);

      final List<SyncDeletionTombstoneRow> all = await db
          .getSyncDeletionTombstones();
      expect(
        <String>[for (final SyncDeletionTombstoneRow t in all) t.mediaType],
        <String>[SyncTombstoneKind.audiobook.dbValue],
      );
      expect(all.single.itemKey, 'BK');
    });

    test('deleteAudiobookRowOnly keeps the paired row', () async {
      await seedAlignedAudiobook('BK');

      await db.deleteAudiobookRowOnly('BK');

      expect(await db.getAudiobookByBookKey('BK'), isNull);
      expect(await srtUids(), <String>[epubBackedSrtBookUid('BK')]);
    });
  });

  group('heal keeps the paired row (row-only drop, not the user delete)', () {
    test(
      'replaceAudio heals the dirty row; paired row and its new audio '
      'survive, and the startup repair leaves the healed state alone',
      () async {
        const String key = 'H';
        await seedSrtBook(uid: epubBackedSrtBookUid(key), bookKey: key);
        final AudiobookRepository abRepo = AudiobookRepository(db);
        await abRepo.ensureAudiobook(key);
        await abRepo.replaceAudio(bookKey: key, audioPaths: <String>['/x.mp3']);
        final File picked = File(p.join(docsDir.path, 'src', 'new.mp3'))
          ..createSync(recursive: true)
          ..writeAsStringSync('NEW');

        final SrtBookRepository repo = SrtBookRepository(db);
        await repo.replaceAudio(
          uid: epubBackedSrtBookUid(key),
          pickedPaths: <String>[picked.path],
        );

        expect(await db.getAudiobookByBookKey(key), isNull);
        final SrtBook healed = (await repo.findByUid(
          epubBackedSrtBookUid(key),
        ))!;
        expect(healed.audioPaths, isNotEmpty);
        for (final String path in healed.audioPaths!) {
          expect(File(path).existsSync(), isTrue);
        }

        expect(await repo.removeOrphanedPairedRows(), 0);
        expect(await srtUids(), <String>[epubBackedSrtBookUid(key)]);
      },
    );
  });

  group('removeOrphanedPairedRows (startup repair)', () {
    /// 修复前 deleteAudiobook 的结局：audiobooks 行与持久目录没了，配对行还在。
    Future<void> seedLegacyOrphan(String bookKey) async {
      await seedAlignedAudiobook(bookKey);
      await db.deleteAudiobookRowOnly(bookKey);
      await AudiobookStorage.deletePersistDir(bookKey);
    }

    test('removes a persist-dir orphan and is idempotent', () async {
      await seedLegacyOrphan('O');
      expect(await srtUids(), <String>[epubBackedSrtBookUid('O')]);

      final SrtBookRepository repo = SrtBookRepository(db);
      expect(await repo.removeOrphanedPairedRows(), 1);
      expect(await srtUids(), isEmpty);
      expect(await repo.removeOrphanedPairedRows(), 0);
    });

    test('leaves every non-orphan alone', () async {
      // 有 audiobooks 行（音频也丢了）：不是孤儿，是断链的有声书。
      await seedAlignedAudiobook('live');
      await AudiobookStorage.deletePersistDir('live');
      // 配对行没登记音频。
      await seedSrtBook(
        uid: epubBackedSrtBookUid('noaudio'),
        bookKey: 'noaudio',
      );
      // 音频不在 persistDir(bookKey) 里（引用模式 / 别处）且丢了：与愈合态分不开。
      await seedSrtBook(
        uid: epubBackedSrtBookUid('elsewhere'),
        bookKey: 'elsewhere',
        audioPaths: <String>[p.join(docsDir.path, 'gone', 'a.mp3')],
      );
      // 独立字幕书，音频丢了。
      await seedSrtBook(
        uid: 'srtbook_5',
        bookKey: 'body',
        audioPaths: <String>[p.join(docsDir.path, 'gone', 'b.mp3')],
      );
      // 一半文件还在：不收。
      final Directory half = await AudiobookStorage.ensurePersistDir('half');
      final File kept = File(p.join(half.path, 'a.mp3'))
        ..writeAsStringSync('A');
      await seedSrtBook(
        uid: epubBackedSrtBookUid('half'),
        bookKey: 'half',
        audioPaths: <String>[kept.path, p.join(half.path, 'b.mp3')],
      );
      final List<String> before = await srtUids();

      expect(await SrtBookRepository(db).removeOrphanedPairedRows(), 0);
      expect(await srtUids(), before);
    });
  });
}
