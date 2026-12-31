import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/book_import_dialog.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart'
    show ReaderFushiSource;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show ReaderFushiPage;
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/sync/external_reader_import/hoshi_position_mapping.dart';
import 'package:fushi/utils.dart' show showAppDialog;
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/media/audiobook/text_book_split.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart';
import 'package:fushi_engine/media/audiobook/text_to_epub.dart';
import 'package:fushi_engine/media/import/generated_book_language.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/focus_driver.dart';
import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// TXT 分章真 app 端到端：真导入对话框（预览 → 导入）、真库、真阅读器。
///
/// 默认用生成的 TXT。给一个装着真书的文件夹时改用里面的每本 `.txt`（书不入库）：
///   .\tool\run_windows_itest.ps1 integration_test/txt_chapter_import_itest.dart `
///     -DartDefine FUSHI_TXT_DIR=D:/txt
///
/// 1. 每本书：对话框写的章数 = 导入后目录的章名，逐条一致；
/// 2. 库里按旧分法（按长度）切的同名书：再导入一次后它的章、位置都不变；
/// 3. 新书与旧书在 paginated / continuous / vn 下都按存的位置打开。
const String _dir = String.fromEnvironment('FUSHI_TXT_DIR');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('TXT 导入：预览、目录与阅读位置', (WidgetTester tester) async {
    await launchFushiTestApp();
    expect(await waitForHome(tester), isTrue, reason: '主页应在 90s 内出现');
    await tester.pump(const Duration(seconds: 2));
    final AppModel appModel = await enableFocusNavigation(tester);
    final FushiDatabase db = appModel.database;
    final FocusDriver driver = FocusDriver(tester);
    expect(await db.getEpubBookMetas(), isEmpty, reason: '需要空库：换一个 -RunId');

    final List<File> books = _dir.isEmpty
        ? <File>[_generatedBook()]
        : (Directory(_dir)
              .listSync()
              .whereType<File>()
              .where((File f) => f.path.endsWith('.txt'))
              .toList()
            ..sort((File a, File b) => a.path.compareTo(b.path)));
    expect(books, isNotEmpty);

    // ── 旧版本导入的书：按长度切，读到中间 ────────────────────────────
    final File first = books.first;
    final String title = p.basenameWithoutExtension(first.path);
    final String text = await readTextWithEncoding(first);
    final String oldKey = await EpubImporter.import(
      db: db,
      bytes: TextToEpub.convertText(
        content: text,
        title: title,
        language: BookLanguageEvidence.none,
        split: TextBookSplit.bySize,
      ),
      fileName: '$title.epub',
    );
    final EpubBookRow oldBook = (await db.getEpubBook(oldKey))!;
    final int oldSection =
        parseFushiChapterRefs(oldBook.chaptersJson).length ~/ 2;
    await _setPosition(db, oldBook, oldSection);

    // ── 逐本经对话框导入 ─────────────────────────────────────────────
    final List<String> problems = <String>[];
    EpubBookRow? newBook;
    for (int i = 0; i < books.length; i++) {
      final String name = p.basenameWithoutExtension(books[i].path);
      final List<String> expected = <String>[
        for (final TextHeading h in detectTextHeadings(
          textBookLines(await readTextWithEncoding(books[i])),
        ))
          h.title,
      ];
      final Set<String> before = <String>{
        for (final EpubBookMeta m in await db.getEpubBookMetas()) m.bookKey,
      };
      unawaited(
        showAppDialog<bool>(
          context: appModel.navigatorKey.currentContext!,
          builder: (BuildContext _) => BookImportDialog(
            prefs: appModel.prefsRepo,
            repo: SrtBookRepository(db),
            audiobookRepo: AudiobookRepository(db),
            db: db,
            initialEpubPath: books[i].path,
          ),
        ),
      );
      final String summary = expected.isEmpty
          ? t.book_import_chapters_none
          : t.book_import_chapters_count(count: expected.length);
      expect(
        await _until(tester, () => find.text(summary).evaluate().isNotEmpty),
        isTrue,
        reason: '$name: 对话框应写「$summary」',
      );
      if (i == 0 || expected.any((String s) => s.startsWith('卷'))) {
        final Finder section = find.byKey(
          const ValueKey<String>('text-chapter-section'),
        );
        expect(await driver.focusWidget(section), isTrue);
        await driver.activate();
        await _pumpFor(tester, const Duration(seconds: 1));
        expect(find.text(expected.first), findsOneWidget);
        await captureFlutterFrame(tester, 'txt-01-preview-$i');
      }
      await _activateButton(tester, driver, t.dialog_import);
      if (i == 0) {
        expect(
          await _until(
            tester,
            () => find.text(t.book_import_duplicate_keep).evaluate().isNotEmpty,
          ),
          isTrue,
          reason: '同名旧书在库里，应先问',
        );
        await _activateButton(tester, driver, t.book_import_duplicate_keep);
      }
      expect(
        await _until(
          tester,
          () => find.byType(BookImportDialog).evaluate().isEmpty,
          polls: 480,
        ),
        isTrue,
        reason: '$name: 导入应完成',
      );
      final EpubBookMeta added = (await db.getEpubBookMetas()).singleWhere(
        (EpubBookMeta m) => !before.contains(m.bookKey),
      );
      final EpubBookRow row = (await db.getEpubBook(added.bookKey))!;
      final List<String> toc = _tocTitles(row);
      // 首章之前的文字自成一条，用书名；没有章名的书照旧按长度切。
      final int missing = expected.where((String s) => !toc.contains(s)).length;
      debugPrint(
        '[txt] ${added.bookKey}: expected=${expected.length} toc=${toc.length} '
        'sections=${parseFushiChapterRefs(row.chaptersJson).length} '
        'missing=$missing first=${toc.take(3).toList()}',
      );
      if (missing > 0 ||
          (expected.isNotEmpty &&
              (toc.length < expected.length ||
                  toc.length > expected.length + 1))) {
        problems.add('$name: toc=${toc.length} expected=${expected.length}');
      }
      if (i == 0) newBook = row;
      await _pumpFor(tester, const Duration(milliseconds: 500));
    }
    expect(problems, isEmpty);

    // ── 旧书原样 ─────────────────────────────────────────────────────
    final EpubBookRow oldAfter = (await db.getEpubBook(oldKey))!;
    expect(oldAfter.uid, oldBook.uid);
    expect(oldAfter.chaptersJson, oldBook.chaptersJson);
    expect(oldAfter.tocJson, oldBook.tocJson);
    expect((await db.getReaderPosition(oldBook.uid))!.sectionIndex, oldSection);
    expect(newBook!.uid, isNot(oldBook.uid));
    expect(await db.getReaderPosition(newBook.uid), isNull);

    // ── 三种视图都按存的位置打开 ──────────────────────────────────────
    final int newSection =
        parseFushiChapterRefs(newBook.chaptersJson).length ~/ 2;
    await _setPosition(db, newBook, newSection);
    final ReaderFushiSource source = ReaderFushiSource.instance;
    final ReaderViewMode baseMode = source.readerViewMode;
    try {
      for (final ReaderViewMode mode in <ReaderViewMode>[
        ReaderViewMode.paginated,
        ReaderViewMode.continuous,
        ReaderViewMode.vn,
      ]) {
        await source.setReaderViewMode(mode);
        for (final (EpubBookRow book, int section, String tag)
            in <(EpubBookRow, int, String)>[
              (newBook, newSection, 'new'),
              (oldBook, oldSection, 'old'),
            ]) {
          await _pumpFor(tester, const Duration(milliseconds: 800));
          await openBookViaProductionPath(tester, book.bookKey);
          expect(
            await _until(
              tester,
              () =>
                  find
                      .byKey(const ValueKey<String>('fushi_content_ready'))
                      .evaluate()
                      .isNotEmpty &&
                  ReaderFushiPage.debugEvaluateJavascript != null,
              polls: 240,
            ),
            isTrue,
            reason: '$tag ${mode.name}: 正文应就绪',
          );
          await _pumpFor(tester, const Duration(seconds: 3));
          await captureReaderWebView('txt-02-$tag-${mode.name}');
          final String shown =
              '${await ReaderFushiPage.debugEvaluateJavascript!('(document.baseURI||"").split("/").pop()')}'
                  .replaceAll('"', '');
          final String want = p.posix.basename(
            parseFushiChapterRefs(book.chaptersJson)[section].href,
          );
          debugPrint('[txt] $tag ${mode.name}: want=$want shown=$shown');
          expect(shown, want, reason: '$tag ${mode.name}');
          if (tag == 'new' && mode == ReaderViewMode.paginated) {
            // 目录面板（readerOpenNavigation 的默认键）。
            await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
            await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
            await _pumpFor(tester, const Duration(seconds: 2));
            // 快捷键落在「搜索」页，切到「目录」。
            await _activateButton(tester, driver, t.reader_nav_tab_contents);
            await _pumpFor(tester, const Duration(seconds: 1));
            await captureFlutterFrame(tester, 'txt-03-reader-contents');
            expect(
              find.text(_tocTitles(book)[section + 1]),
              findsWidgets,
              reason: '目录应列出下一章（正在读的那章页头也会写）',
            );
            await driver.back();
            await _pumpFor(tester, const Duration(seconds: 1));
          }
          Navigator.of(tester.element(find.byType(ReaderFushiPage))).pop();
          expect(
            await _until(
              tester,
              () => find.byType(ReaderFushiPage).evaluate().isEmpty,
              polls: 80,
            ),
            isTrue,
          );
          await _pumpFor(tester, const Duration(seconds: 1));
          expect(
            (await db.getReaderPosition(book.uid))!.sectionIndex,
            section,
            reason: '$tag ${mode.name}: 关书后位置不变',
          );
        }
      }
    } finally {
      await source.setReaderViewMode(baseMode);
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}

File _generatedBook() {
  final StringBuffer text = StringBuffer('书前的话\n\n');
  for (int volume = 1; volume <= 2; volume++) {
    text.writeln('第$volume卷 卷名$volume\n');
    for (int chapter = 1; chapter <= 12; chapter++) {
      final int number = (volume - 1) * 12 + chapter;
      text.writeln('第$number章 章名$number\n');
      for (int line = 0; line < 60; line++) {
        text.writeln('　　第$number章的正文，林秋石抬头看了眼阴沉沉的天空，心里想着接下来该往哪里走。');
      }
    }
  }
  final Directory dir = Directory.systemTemp.createTempSync('txt_chapters_');
  return File(p.join(dir.path, '分章样书.txt'))..writeAsStringSync('$text');
}

Future<void> _setPosition(FushiDatabase db, EpubBookRow book, int section) =>
    db.upsertReaderPosition(
      ReaderPositionsCompanion(
        bookUid: Value<String>(book.uid),
        sectionIndex: Value<int>(section),
        normCharOffset: const Value<int>(0),
        updatedAt: Value<int>(DateTime.now().millisecondsSinceEpoch),
      ),
    );

/// 阅读器用的目录：解压树里的 nav，所有层按显示顺序（库里的 tocJson 只有顶层）。
List<String> _tocTitles(EpubBookRow row) {
  List<String> titles(List<EpubTocItem> items) => <String>[
    for (final EpubTocItem e in items) ...<String>[
      e.label,
      ...titles(e.children),
    ],
  ];
  return titles(
    EpubParser.parseFromExtracted(
      rootRegistry.localPathOrEmpty(row.extractDir),
    ).toc,
  );
}

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  const Duration step = Duration(milliseconds: 250);
  for (Duration d = Duration.zero; d < total; d += step) {
    await tester.pump(step);
  }
}

Future<bool> _until(
  WidgetTester tester,
  bool Function() ready, {
  int polls = 120,
}) async {
  for (int i = 0; i < polls; i++) {
    if (ready()) return true;
    await tester.pump(const Duration(milliseconds: 250));
  }
  return ready();
}

/// 焦点驱动按下按钮：Tab 遍历到文案为 [label] 的按钮，再 Enter。
Future<void> _activateButton(
  WidgetTester tester,
  FocusDriver driver,
  String label,
) async {
  final Finder text = find.text(label);
  expect(text, findsWidgets, reason: '按钮「$label」应在树上');
  expect(
    await driver.focusWidget(text.last),
    isTrue,
    reason: '按钮「$label」应可经 Tab 聚焦',
  );
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pump(const Duration(milliseconds: 300));
}
