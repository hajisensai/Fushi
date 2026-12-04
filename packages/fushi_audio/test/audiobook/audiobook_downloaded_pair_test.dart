import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_audio/src/audiobook/audiobook_repository.dart';
import 'package:fushi_audio/src/audiobook/audiobook_storage.dart';
import 'package:fushi_audio/src/audiobook/srt_book_model.dart';
import 'package:fushi_audio/src/audiobook/srt_book_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 互联下载的有声书：落在本机 bookKey 下，配对行沿用对端 uid
/// `srtbook_epub_<对端 bookKey>`，音频落在持久根下的明文目录（不是哈希目录）。
///
/// BUG-5830：「是不是配对行」只有一个判据 [srtBookIsEpubPairedHalf]（按 bookKey 的
/// `audiobooks` 行 + 行的出身），下载配对行不能被当成正文由 cue 生成的独立字幕书。
/// BUG-5831：删掉这本有声书要连明文目录里的音频一起回收，持久根之外的原件不碰。
void main() {
  late Directory docsDir;
  late FushiDatabase db;

  const String localKey = 'Local Novel (2)';
  const String hostKey = 'Local Novel';
  final String peerUid = epubBackedSrtBookUid(hostKey);

  setUp(() async {
    docsDir = await Directory.systemTemp.createTemp('fushi_ab_downloaded_');
    AudiobookStorage.documentsRootResolver = () async => docsDir;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    AudiobookStorage.documentsRootResolver = null;
    if (docsDir.existsSync()) docsDir.deleteSync(recursive: true);
  });

  /// 收包（`importAudioDatabasePackage`）落下的形态：`<root>/<安全名>` 明文目录，
  /// 两行都登记它（`audioRoot` + 文件列表），带对齐的 `audiobooks` 行。
  Future<Directory> seedDownloadedPair({
    String bookKey = localKey,
    String? dirName,
    String? srtUid,
    bool withAudiobookRow = true,
  }) async {
    final Directory dir = Directory(
      p.join(await AudiobookStorage.audiobooksRootDir(), dirName ?? bookKey),
    )..createSync(recursive: true);
    final String audio = p.join(dir.path, '01.mp3');
    final String align = p.join(dir.path, 'book.srt');
    File(audio).writeAsStringSync('AUDIO');
    File(align).writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nhi\n');
    if (withAudiobookRow) {
      await db.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: bookKey,
          audioRoot: Value(dir.path),
          audioPathsJson: Value(jsonEncode(<String>[audio])),
          alignmentFormat: 'srt',
          alignmentPath: align,
        ),
      );
    }
    await SrtBookRepository(db).save(
      SrtBook()
        ..uid = srtUid ?? peerUid
        ..title = bookKey
        ..srtPath = align
        ..audioRoot = dir.path
        ..audioPaths = <String>[audio]
        ..importedAt = 1
        ..bookKey = bookKey,
    );
    return dir;
  }

  group('srtBookIsEpubPairedHalf (BUG-5830)', () {
    test('a downloaded pair row keeps the peer uid and is still paired', () {
      expect(peerUid, isNot(epubBackedSrtBookUid(localKey)));
      expect(
        srtBookIsEpubPairedHalf(
          uid: peerUid,
          bookKey: localKey,
          ownedByAudiobookRow: false,
        ),
        isTrue,
      );
    });

    test('a standalone subtitle book is not paired', () {
      expect(
        srtBookIsEpubPairedHalf(
          uid: 'srtbook_1700000000000',
          bookKey: 'generated body',
          ownedByAudiobookRow: false,
        ),
        isFalse,
      );
      expect(
        srtBookIsEpubPairedHalf(
          uid: peerUid,
          bookKey: '',
          ownedByAudiobookRow: true,
        ),
        isFalse,
        reason: 'no bookKey = no body',
      );
    });

    test('an owning audiobooks row makes any srt row on the key paired', () {
      expect(
        srtBookIsEpubPairedHalf(
          uid: 'srtbook_1700000000000',
          bookKey: localKey,
          ownedByAudiobookRow: true,
        ),
        isTrue,
      );
    });
  });

  group('SrtBookRepository pairing lookups (BUG-5830)', () {
    test('isEpubPairedHalf: downloaded pair yes, standalone no', () async {
      await seedDownloadedPair();
      await SrtBookRepository(db).save(
        SrtBook()
          ..uid = 'srtbook_9'
          ..title = 'subs'
          ..srtPath = '/subs/a.srt'
          ..importedAt = 1
          ..bookKey = 'subs body',
      );
      // 没对齐的脏行不拥有 srt 行：旁边的独立字幕书还是独立字幕书。
      await db.ensureAudiobookRow('subs body');
      final SrtBookRepository repo = SrtBookRepository(db);
      expect(
        await repo.isEpubPairedHalf(uid: peerUid, bookKey: localKey),
        isTrue,
      );
      expect(
        await repo.isEpubPairedHalf(uid: 'srtbook_9', bookKey: 'subs body'),
        isFalse,
      );
    });

    test('pairedHalfUidFor finds the peer-uid row by bookKey', () async {
      await seedDownloadedPair();
      final SrtBookRepository repo = SrtBookRepository(db);
      expect(await repo.pairedHalfUidFor(localKey), peerUid);
      expect(await repo.pairedHalfUidFor('nothing here'), isNull);
    });

    test('orphan repair uses the same definition for peer-uid rows', () async {
      // 下载配对行、音频在 persistDir(bookKey) 里且已删、没有 audiobooks 行：孤儿。
      final Directory dir = await AudiobookStorage.ensurePersistDir('O');
      final String gone = p.join(dir.path, 'a.mp3');
      await SrtBookRepository(db).save(
        SrtBook()
          ..uid = epubBackedSrtBookUid('Host O')
          ..title = 'O'
          ..srtPath = '/subs/o.srt'
          ..audioPaths = <String>[gone]
          ..importedAt = 1
          ..bookKey = 'O',
      );
      await AudiobookStorage.deletePersistDir('O');
      // 下载配对行、明文目录里的音频还在（旧版删除漏下、仍能播）：不收。
      await seedDownloadedPair(withAudiobookRow: false);

      expect(await SrtBookRepository(db).removeOrphanedPairedRows(), 1);
      expect(
        <String>[for (final SrtBookRow r in await db.getAllSrtBooks()) r.uid],
        <String>[peerUid],
      );
    });
  });

  group('delete reclaims the downloaded audio dir (BUG-5831)', () {
    test('deleteAudiobook removes the plain-named download dir', () async {
      final Directory dir = await seedDownloadedPair();
      await AudiobookRepository(db).deleteAudiobook(localKey);
      expect(await db.getAllSrtBooks(), isEmpty);
      expect(dir.existsSync(), isFalse);
    });

    test('a dir another row still records is kept', () async {
      final Directory dir = await seedDownloadedPair();
      // 另一本书（引用导入）登记了这个目录里的文件。
      await SrtBookRepository(db).save(
        SrtBook()
          ..uid = 'srtbook_2'
          ..title = 'other'
          ..srtPath = '/subs/o.srt'
          ..audioPaths = <String>[p.join(dir.path, '01.mp3')]
          ..importedAt = 1
          ..bookKey = '',
      );
      await AudiobookRepository(db).deleteAudiobook(localKey);
      expect(dir.existsSync(), isTrue);
    });

    test(
      'referenced originals outside app storage are never touched',
      () async {
        final Directory outside = Directory(p.join(docsDir.path, 'Music'))
          ..createSync();
        final File original = File(p.join(outside.path, 'mine.mp3'))
          ..writeAsStringSync('MINE');
        await db.upsertAudiobook(
          AudiobooksCompanion.insert(
            bookKey: 'Ref',
            audioRoot: Value(outside.path),
            alignmentFormat: 'srt',
            alignmentPath: p.join(outside.path, 'mine.srt'),
          ),
        );
        await AudiobookRepository(db).deleteAudiobook('Ref');
        expect(original.existsSync(), isTrue);
        expect(outside.existsSync(), isTrue);
      },
    );

    test(
      'deleting a downloaded standalone subtitle book reclaims its dir',
      () async {
        final Directory dir = await seedDownloadedPair(
          bookKey: 'generated body',
          dirName: 'srtbook_77',
          srtUid: 'srtbook_77',
          withAudiobookRow: false,
        );
        await SrtBookRepository(db).delete('srtbook_77');
        expect(dir.existsSync(), isFalse);
      },
    );
  });

  group('AudiobookStorage.appOwnedBookDirsOf', () {
    test('keeps only top-level dirs strictly under the root', () {
      final String root = p.join(docsDir.path, 'audiobooks');
      expect(
        AudiobookStorage.appOwnedBookDirsOf(<String>[
          p.join(root, 'Book', 'a.mp3'),
          p.join(root, 'Book'),
          p.join(root, AudiobookStorage.stagingDirName, 'x.srt'),
          root,
          p.join(docsDir.path, 'Music', 'b.mp3'),
          '',
        ], audiobooksRoot: root),
        <String>[p.join(root, 'Book')],
      );
    });
  });
}
