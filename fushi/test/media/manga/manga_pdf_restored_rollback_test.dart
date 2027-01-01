// BUG-7041：PDF 当漫画导入时，第一步可能把内容换进用户原有的同名 PDF 书（文件已丢），
// 第二步转漫画失败不能把那一行连同进度删掉；本次新建的行照样撤掉。
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/book_format_rebuild.dart';
import 'package:fushi/src/media/manga/import/manga_pdf_importer.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_import_landing.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/manga/manga_storage.dart'
    show MangaImportException;
import 'package:fushi_engine/pdf/pdf_importer.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late FushiDatabase db;
  late String pdf;

  setUp(() {
    root = Directory.systemTemp.createTempSync('manga_pdf_rollback_');
    EpubStorage.debugBaseDirectoryOverride = root.path;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    pdf = (File(
      p.join(root.path, 'scan.pdf'),
    )..writeAsStringSync('%PDF-1.4 fake')).path;
    BookFormatRebuild.debugPdfPageStager =
        (String pdfPath, Directory staging, _) async =>
            throw const MangaImportException('render failed');
  });

  tearDown(() async {
    BookFormatRebuild.debugPdfPageStager = null;
    EpubStorage.debugBaseDirectoryOverride = null;
    await db.close();
    root.deleteSync(recursive: true);
  });

  Future<BookImportLanding> land() => PdfImporter.persistRendered(
    db: db,
    filePath: pdf,
    title: 'scan',
    policy: const DuplicatePolicy.skip(),
    pageCount: 3,
    coverPng: null,
  );

  test('就地恢复后转漫画失败：原来那本书、进度都在，内容已恢复', () async {
    await land();
    final EpubBookRow before = (await db.getEpubBook('scan'))!;
    await db.upsertReaderPosition(
      ReaderPositionsCompanion.insert(
        bookUid: before.uid,
        sectionIndex: 2,
        normCharOffset: 5,
        updatedAt: 1000,
      ),
    );
    final String dir = rootRegistry.localPathOrEmpty(before.extractDir);
    Directory(dir).deleteSync(recursive: true);

    final BookImportLanding landing = await land();
    await expectLater(
      convertLandedPdfToManga(db: db, landing: landing),
      throwsA(isA<MangaImportException>()),
    );

    final EpubBookRow? after = await db.getEpubBook('scan');
    expect(after?.uid, before.uid);
    expect(after?.format, BookFormat.pdf.dbValue);
    expect((await db.getReaderPosition(before.uid))?.sectionIndex, 2);
    expect(File(p.join(dir, PdfImporter.kPdfFileName)).existsSync(), isTrue);
  });

  test('新建的行转漫画失败：撤掉，不留一本没要过的 PDF 书', () async {
    final BookImportLanding landing = await land();
    await expectLater(
      convertLandedPdfToManga(db: db, landing: landing),
      throwsA(isA<MangaImportException>()),
    );
    expect(await db.getAllEpubBooks(), isEmpty);
  });
}
