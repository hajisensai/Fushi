import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_import_landing.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/discovery/import/discovery_engine_importers.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';
import 'package:fushi_engine/pdf/pdf_importer.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx_engine/pdfrx_engine.dart' show pdfrxInitialize;
import 'package:test/test.dart';

import 'minimal_pdf.dart';

/// 发现页 / 代下载的 PDF 入库原语 [importDiscoveryPdf]：确定性失败分类成
/// [DiscoveryImportBlockedException]（下载管线据此落终态、不退避重试），真 PDF 落库。
void main() {
  late Directory tmp;
  late FushiDatabase db;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_discovery_pdf_');
    enginePaths = FixedEnginePaths(
      documents: Directory(p.join(tmp.path, 'documents')),
      support: Directory(p.join(tmp.path, 'support')),
      temp: Directory(p.join(tmp.path, 'temp')),
    );
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    resetEngineBindings();
    await db.close();
    await tmp.delete(recursive: true);
  });

  String writePdf(String name, List<int> bytes) {
    final File file = File(p.join(tmp.path, 'in', name))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    return file.path;
  }

  Matcher blockedBy(DiscoveryImportBlocker blocker) => throwsA(
    isA<DiscoveryImportBlockedException>().having(
      (DiscoveryImportBlockedException e) => e.blocker,
      'blocker',
      blocker,
    ),
  );

  test('宿主没有 PDFium（钩子不适用）→ unsupportedOnThisHost', () async {
    pdfiumInitializer = null;
    final String path = writePdf('a.pdf', minimalOnePagePdf());
    await expectLater(
      importDiscoveryPdf(db, path),
      blockedBy(DiscoveryImportBlocker.unsupportedOnThisHost),
    );
  });

  test('PDFium 动态库加载失败 → unsupportedOnThisHost（不是可重试错误）', () async {
    pdfiumInitializer = () async =>
        throw ArgumentError('Failed to load dynamic library pdfium');
    final String path = writePdf('a.pdf', minimalOnePagePdf());
    await expectLater(
      importDiscoveryPdf(db, path),
      blockedBy(DiscoveryImportBlocker.unsupportedOnThisHost),
    );
    expect(await db.getAllEpubBooks(), isEmpty);
  });

  test('坏 PDF → documentUnreadable，书库不动', () async {
    pdfiumInitializer = pdfrxInitialize;
    final String path = writePdf('scan.pdf', '%PDF-1.4\n'.codeUnits);
    await expectLater(
      importDiscoveryPdf(db, path),
      blockedBy(DiscoveryImportBlocker.documentUnreadable),
    );
    expect(await db.getAllEpubBooks(), isEmpty);
  });

  test('加密 PDF → documentUnreadable，书库不动', () async {
    pdfiumInitializer = pdfrxInitialize;
    final String path = writePdf('locked.pdf', encryptedOnePagePdf());
    await expectLater(
      importDiscoveryPdf(db, path),
      blockedBy(DiscoveryImportBlocker.documentUnreadable),
    );
    expect(await db.getAllEpubBooks(), isEmpty);
  });

  test('损坏的 EPUB：当书、当漫画都归成 documentUnreadable', () async {
    final String path = writePdf('broken.epub', 'not a zip'.codeUnits);
    await expectLater(
      importDiscoveryEpub(db, path),
      blockedBy(DiscoveryImportBlocker.documentUnreadable),
    );
    await expectLater(
      importDiscoveryMangaArchive(db, path),
      blockedBy(DiscoveryImportBlocker.documentUnreadable),
    );
    expect(await db.getAllEpubBooks(), isEmpty);
  });

  test('内容已丢的同名 PDF：恢复不算新建，回滚不删用户原来那一行（BUG-7041）', () async {
    pdfiumInitializer = pdfrxInitialize;
    final String path = writePdf('scan.pdf', minimalOnePagePdf());
    Future<BookImportLanding> land() => PdfImporter.landFromPath(
      db: db,
      filePath: path,
      fileName: 'scan.pdf',
      title: 'scan',
      policy: const DuplicatePolicy.skip(),
    );
    final BookImportLanding first = await land();
    expect(first.restored, isFalse);
    final EpubBookRow before = (await db.getEpubBook('scan'))!;
    Directory(
      rootRegistry.localPathOrEmpty(before.extractDir),
    ).deleteSync(recursive: true);

    final BookImportLanding again = await land();
    expect(again.restored, isTrue);
    expect(await again.rollBack(db), isFalse);
    expect((await db.getEpubBook('scan'))?.uid, before.uid);

    expect(await first.rollBack(db), isTrue, reason: '本次新建的行照撤');
    expect(await db.getAllEpubBooks(), isEmpty);
  });

  test('真 PDF 落库：format=pdf、页数、document.pdf 与封面就位', () async {
    pdfiumInitializer = pdfrxInitialize;
    final String path = writePdf('scan.pdf', minimalOnePagePdf());
    final String? bookKey = await importDiscoveryPdf(db, path);
    expect(bookKey, 'scan');
    final EpubBookRow row = (await db.getEpubBook('scan'))!;
    expect(row.format, BookFormat.pdf.dbValue);
    expect(row.chapterCount, 1);
    expect(
      File(
        p.join(rootRegistry.localPathOrEmpty(row.extractDir), row.epubPath),
      ).existsSync(),
      isTrue,
    );
    expect(row.coverPath, isNotNull);

    // 同名再导一次：跳过（返回 null），不留副本。
    expect(await importDiscoveryPdf(db, path), isNull);
    expect(await db.getAllEpubBooks(), hasLength(1));
  });
}
