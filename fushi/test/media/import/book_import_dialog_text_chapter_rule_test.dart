// 正文丢了的 TXT 书在导入框里重新导入：默认选中它存着的写法，看到的章就是导入得到的章；
// 改选就按改选的来并存下，读到的位置不丢。走真对话框 + 真识别 + 真导入。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/book_import_dialog.dart';
import 'package:fushi/src/media/import/text_chapter_section.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/audiobook/text_to_epub.dart';
import 'package:fushi_engine/stats/study_char_count.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../helpers/pump_real_until.dart';

void main() {
  const String title = '样书';
  const String marker = '标记句就在这里';
  const TextChapterRule stored = TextChapterRule.custom('^【.+】');

  /// 存着的写法 3 章，自动写法 6 章；标记句在「【二】」里的第 4 章。
  final String text = <String>[
    for (final (int i, String part) in <String>[
      '一',
      '二',
      '三',
    ].indexed) ...<String>[
      '【$part】',
      '第${i * 2 + 1}章 前',
      '前面的正文，走了很远。',
      '第${i * 2 + 2}章 后',
      '后面的正文。',
      if (i == 1) marker,
    ],
  ].join('\n');

  late Directory root;
  late FushiDatabase db;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    root = Directory.systemTemp.createTempSync('txt_rule_dialog_');
    EpubStorage.debugBaseDirectoryOverride = root.path;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() async {
    await db.close();
    EpubStorage.debugBaseDirectoryOverride = null;
    root.deleteSync(recursive: true);
  });

  String dirOf(EpubBookRow row) =>
      rootRegistry.localPathOrEmpty(row.extractDir);

  (int, int) markerIn(EpubBookRow row) {
    final EpubBook book = EpubParser.parseFromExtracted(dirOf(row));
    for (int s = 0; s < book.chapters.length; s++) {
      final String plain = book.chapterPlainText(s);
      final int at = plain.indexOf(marker);
      if (at >= 0) return (s, countStudyChars(plain.substring(0, at)));
    }
    fail('标记句不见了');
  }

  /// 库里那本：按 [stored] 切、读到标记句、正文已丢。
  Future<EpubBookRow> lostBook() async {
    final String key = await EpubImporter.import(
      db: db,
      bytes: TextToEpub.convertText(
        content: text,
        title: title,
        language: BookLanguageEvidence.none,
        chapterRule: stored,
      ),
      fileName: '$title.epub',
    );
    final EpubBookRow row = (await db.getEpubBook(key))!;
    final (int section, int offset) = markerIn(row);
    await ReaderProgressStore(db).commit(
      LocalProgressWrite(
        bookUid: row.uid,
        sectionIndex: section,
        normCharOffset: 1,
        charAnchor: ReaderCharAnchor.exact(offset),
      ),
    );
    Directory(dirOf(row)).deleteSync(recursive: true);
    return row;
  }

  Future<void> until(WidgetTester tester, Finder what) => pumpRealUntil(
    tester,
    () => what.evaluate().isNotEmpty,
    what: '$what',
    realStep: const Duration(milliseconds: 10),
  );

  for (final (String what, bool pickAnother, bool counted)
      in const <(String, bool, bool)>[
        ('默认：存着的写法，位置不变', false, true),
        ('改选：按改选的切并存下，位置跟到新章', true, true),
        ('改选、老书没有每章字数：位置不动，提示可能不准', true, false),
      ]) {
    testWidgets(what, (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 1600);
      addTearDown(tester.view.reset);
      final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
      FushiToast.navigatorKey = navigator;
      addTearDown(FushiToast.debugReset);
      final EpubBookRow old = (await tester.runAsync(lostBook))!;
      final (int, int) was = (await tester.runAsync(() async {
        if (!counted) {
          await db.updateEpubBookChapters(
            old.bookKey,
            chapterCount: old.chapterCount,
            chaptersJson: jsonEncode(<Object?>[
              for (final Object? c in jsonDecode(old.chaptersJson) as List)
                if (c case final Map<String, Object?> chapter)
                  <String, Object?>{...chapter}..remove('characters'),
            ]),
          );
        }
        final ReaderPosition pos = (await ReaderProgressStore(
          db,
        ).findByBookUid(old.uid))!;
        return (pos.sectionIndex, pos.charOffset!);
      }))!;
      // 文件名与书名不同：默认写法跟着书名走，不看文件名。
      final File txt = File(p.join(root.path, 'download.txt'))
        ..writeAsStringSync(text);
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigator,
            home: Scaffold(
              body: Center(
                child: BookImportDialog(
                  repo: SrtBookRepository(db),
                  audiobookRepo: AudiobookRepository(db),
                  db: db,
                  initialEpubPath: txt.path,
                ),
              ),
            ),
          ),
        ),
      );
      Finder count(int n) => find.text(t.book_import_chapters_count(count: n));
      await until(tester, count(6));
      await tester.enterText(find.byType(EditableText).first, title);
      await until(tester, count(3));
      if (pickAnother) {
        await tester.tap(find.text(t.book_import_chapters_title));
        await tester.pump(const Duration(seconds: 1));
        tester
            .widget<AdaptiveSettingsPickerRow<TextChapterFormat>>(
              find.descendant(
                of: find.byType(TextChapterSection),
                matching: find.byType(
                  AdaptiveSettingsPickerRow<TextChapterFormat>,
                ),
              ),
            )
            .onChanged(TextChapterFormat.automatic);
        await until(tester, count(6));
      }
      await tester.tap(find.text(t.dialog_import));
      await pumpRealUntilAsync(
        tester,
        () async =>
            await tester.runAsync(
              () async => File(
                p.join(dirOf(old), 'META-INF', 'container.xml'),
              ).existsSync(),
            ) ??
            false,
        what: '书换进原条目',
        realStep: const Duration(milliseconds: 10),
      );
      // 位置在换树之后才迁：等写法列更新、位置落到新坐标。
      // 自动：6 个标题，第一处标题之前的「【一】」自成一章。
      final int chapters = pickAnother ? 7 : 3;
      final TextChapterRule rule = pickAnother
          ? TextChapterRule.automatic
          : stored;
      await pumpRealUntilAsync(
        tester,
        () async =>
            await tester.runAsync(() async {
              final EpubBookRow row = (await db.getEpubBook(old.bookKey))!;
              final ReaderPosition pos = (await ReaderProgressStore(
                db,
              ).findByBookUid(old.uid))!;
              return row.chapterCount == chapters &&
                  TextChapterRule.tryDecode(row.textChapterRule) == rule &&
                  (pos.sectionIndex, pos.charOffset) ==
                      (counted ? markerIn(row) : was);
            }) ??
            false,
        what: '$chapters 章、写法存下、位置仍在标记句',
        realStep: const Duration(milliseconds: 10),
      );
      final Finder warned = find.textContaining(
        t.book_import_positions_uncertain,
      );
      if (counted) {
        await until(tester, find.textContaining(t.srt_import_success));
        expect(warned, findsNothing);
      } else {
        await until(tester, warned);
      }
      await tester.pump(const Duration(seconds: 5));
      expect(
        (await tester.runAsync(() => db.getAllEpubBooks()))!,
        hasLength(1),
      );
    });
  }
}
