import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart';
import 'package:fushi_engine/media/audiobook/standalone_subtitle_book.dart';
import 'package:fushi_engine/media/import/epub_backed_srt_book.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// BUG-5830：互联下载的有声书落在本机 bookKey 下，配对行沿用对端 uid
/// `srtbook_epub_<对端 bookKey>`。引擎里按「本机 bookKey 现算 uid」找配对行、或按
/// uid 形态判正文来源的地方，都必须认这一行是那本书的有声书半边。
void main() {
  late Directory tmp;
  late FushiDatabase db;

  const String localKey = 'Novel (2)';
  final String peerUid = epubBackedSrtBookUid('Novel');

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_downloaded_pair_');
    AudiobookStorage.documentsRootResolver = () async => tmp;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    AudiobookStorage.documentsRootResolver = null;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  String source(String name) {
    final File f = File(p.join(tmp.path, 'library', name))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(<int>[1, 2, 3]);
    return f.path;
  }

  Future<void> seedDownloadedPair(String audio) async {
    await db.upsertAudiobook(
      AudiobooksCompanion.insert(
        bookKey: localKey,
        alignmentFormat: 'srt',
        alignmentPath: '/dl/book.srt',
      ),
    );
    await SrtBookRepository(db).save(
      SrtBook()
        ..uid = peerUid
        ..title = 'Novel'
        ..srtPath = '/dl/book.srt'
        ..audioPaths = <String>[audio]
        ..importedAt = 7
        ..bookKey = localKey,
    );
  }

  Future<List<String>> srtUids() async => <String>[
    for (final SrtBookRow r in await db.getAllSrtBooks()) r.uid,
  ];

  test('re-importing the audiobook updates the downloaded pair row in place '
      'instead of adding a second row on the same bookKey', () async {
    await seedDownloadedPair(source('old.mp3'));
    final String fresh = source('new.mp3');

    await writeEpubBackedSrtBook(
      db: db,
      bookKey: localKey,
      title: 'Novel',
      author: null,
      srtPath: '/persist/new.srt',
      audioPaths: <String>[fresh],
    );

    expect(await srtUids(), <String>[peerUid]);
    final SrtBookRow row = (await db.getSrtBookByBookKey(localKey))!;
    expect(row.srtPath, '/persist/new.srt');
    expect(row.importedAt, 7, reason: '原位更新，不是新导入');
  });

  test(
    'replacing the audio also replaces it on the downloaded pair row',
    () async {
      await seedDownloadedPair(source('old.mp3'));
      final String a = source('01.mp3');

      await replaceAudiobookAudio(
        db: db,
        bookKey: localKey,
        audioPaths: <String>[a],
        copyAudio: false,
      );

      final SrtBook paired = (await SrtBookRepository(db).findByUid(peerUid))!;
      expect(paired.audioPaths, <String>[a]);
    },
  );

  test('the body of a downloaded pair is never a rebuildable generated body; '
      'a true standalone subtitle book still is', () async {
    for (final String key in <String>[localKey, 'generated']) {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: key,
          title: key,
          epubPath: '$key.epub',
          extractDir: p.join(tmp.path, key),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1,
        ),
      );
    }
    await seedDownloadedPair(source('old.mp3'));
    await SrtBookRepository(db).save(
      SrtBook()
        ..uid = 'srtbook_1700000000000'
        ..title = 'subs'
        ..srtPath = '/subs/a.srt'
        ..importedAt = 1
        ..bookKey = 'generated',
    );

    expect(
      await generatedSubtitleBodyRow(db, uid: peerUid, bookKey: localKey),
      isNull,
    );
    expect(
      (await generatedSubtitleBodyRow(
        db,
        uid: 'srtbook_1700000000000',
        bookKey: 'generated',
      ))?.bookKey,
      'generated',
    );
  });
}
