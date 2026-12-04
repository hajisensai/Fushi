import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/import/epub_backed_srt_book.dart';
import 'package:path/path.dart' as p;

/// BUG-5828：生成 / 导入有声书后删掉它，书架必须把原书卡还回来。
///
/// 书架顶替规则 [ReaderFushiSource.audiobookShadowedBookKeys] 按「有没有同 bookKey 的
/// srt_books 行」藏原书卡；以前删除只删 `audiobooks` 半边，配对行（工作室提交 /
/// 导入对话框都经 [writeEpubBackedSrtBook] 写）留下来，原书卡永远回不来，卡上只剩
/// 一张「音频文件丢失」的有声书卡。这里用真实写入函数落配对行，再走删除弹窗
/// （`propagateDeletion: true`）、消费远端墓碑（`false`）两条调用路径与存量修复。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory docsDir;
  late FushiDatabase db;

  setUp(() async {
    docsDir = await Directory.systemTemp.createTemp('fushi_ab_unshadow_');
    AudiobookStorage.documentsRootResolver = () async => docsDir;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    AudiobookStorage.documentsRootResolver = null;
    if (docsDir.existsSync()) docsDir.deleteSync(recursive: true);
  });

  /// 工作室提交 / 导入对话框的落库顺序：对齐 + 音频进 `audiobooks`，再写配对行。
  Future<void> seedEpubAudiobook(String bookKey) async {
    final Directory dir = await AudiobookStorage.ensurePersistDir(bookKey);
    final File audio = File(p.join(dir.path, 'tts_0.m4a'))
      ..writeAsStringSync('AUDIO');
    final File srt = File(p.join(dir.path, 'book.srt'))
      ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nhi\n');
    final AudiobookRepository repo = AudiobookRepository(db);
    await repo.ensureAudiobook(bookKey);
    await repo.replaceAlignment(
      bookKey: bookKey,
      format: 'srt',
      path: srt.path,
    );
    await repo.replaceAudio(bookKey: bookKey, audioPaths: <String>[audio.path]);
    await writeEpubBackedSrtBook(
      db: db,
      bookKey: bookKey,
      title: 'Book',
      author: null,
      srtPath: srt.path,
      audioPaths: <String>[audio.path],
    );
  }

  Future<Set<String>> shadowed() async =>
      ReaderFushiSource.audiobookShadowedBookKeys(
        await SrtBookRepository(db).listAll(),
        formatOf: (String _) => BookFormat.epub,
      );

  for (final bool propagate in <bool>[true, false]) {
    test('deleteAudiobook(propagateDeletion: $propagate) gives the book card '
        'back', () async {
      await seedEpubAudiobook('BK');
      expect(await shadowed(), <String>{'BK'});

      await AudiobookRepository(
        db,
      ).deleteAudiobook('BK', propagateDeletion: propagate);

      expect(await db.getSrtBookByUid(epubBackedSrtBookUid('BK')), isNull);
      expect(await shadowed(), isEmpty);
    });
  }

  test('a subtitle-only book keeps shadowing its generated body', () async {
    await seedEpubAudiobook('BK');
    await SrtBookRepository(db).save(
      SrtBook()
        ..uid = 'srtbook_1'
        ..title = 'Subtitle book'
        ..srtPath = '/subs/1.srt'
        ..importedAt = 1
        ..bookKey = 'generated-body',
    );

    await AudiobookRepository(db).deleteAudiobook('BK');

    expect(await shadowed(), <String>{'generated-body'});
  });

  test('startup repair un-sticks a library left by the old delete', () async {
    await seedEpubAudiobook('BK');
    // 修复前的删除结局：只有 audiobooks 半边与持久目录没了。
    await db.deleteAudiobookRowOnly('BK');
    await AudiobookStorage.deletePersistDir('BK');
    expect(await shadowed(), <String>{'BK'});

    expect(await SrtBookRepository(db).removeOrphanedPairedRows(), 1);

    expect(await shadowed(), isEmpty);
  });
}
