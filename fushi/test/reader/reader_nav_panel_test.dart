import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart';
import 'package:fushi/src/media/audiobook/reader_quick_settings_sheet.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi_audio/fushi_audio.dart' show Bookmark;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';

/// 小说导航面板：色块读数、目录当前行的章内进度、收藏里的书签行、搜索页。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  Future<void> pumpNav(
    WidgetTester tester, {
    bool apple = false,
    bool data = true,
    List<Bookmark> bookmarks = const <Bookmark>[],
    void Function(int offset)? onCharJump,
  }) async {
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    final ThemeNotifier themeNotifier = ThemeNotifier(
      db,
      () => const TextTheme(),
    )..loadFromPrefsSnapshot(<String, String>{});
    final AppModel model = AppModel(testPlatformServices())
      ..themeNotifier = themeNotifier;
    final ReaderSettings? previous = ReaderFushiSource.readerSettings;
    ReaderFushiSource.readerSettings = ReaderSettings(db)
      ..applyPrefsSnapshot(const <String, String>{});
    addTearDown(() async {
      ReaderFushiSource.readerSettings = previous;
      themeNotifier.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => model),
        ],
        child: MaterialApp(
          theme: ThemeData(
            platform: TargetPlatform.android,
            extensions: <ThemeExtension<dynamic>>[
              FushiGlassTheme(FushiGlassMaterial.off, glassDesign: apple),
            ],
          ),
          home: Scaffold(
            body: Consumer(
              builder: (BuildContext context, WidgetRef ref, _) =>
                  ReaderQuickSettingsSheet(
                    controller: null,
                    toc: <TtuTocEntry>[
                      for (int i = 0; i < 4; i++)
                        TtuTocEntry(index: i, label: '第$i話'),
                    ],
                    readerProgress: data ? (1, 4) : null,
                    chapterLabel: data ? '第1話' : null,
                    charProgress: data ? (69689, 123039) : null,
                    pageProgress: data ? (3, 28) : null,
                    chapterCharProgress: data ? (920, 1000) : null,
                    bookmarks: bookmarks,
                    onAddBookmark: () async => null,
                    bookmarkChapterLabel: (_) => 'Ch',
                    bookmarkPositionLabel: (_) => '55.9%',
                    onJumpToCharOffset: onCharJump == null
                        ? null
                        : (int offset) async => onCharJump(offset),
                    epubBook: EpubBook(
                      title: 'Book',
                      chapters: <EpubChapter>[
                        EpubChapter(
                          id: 'a',
                          href: 'a.xhtml',
                          mediaType: 'x',
                          html: '<p>a</p>',
                        ),
                      ],
                    ),
                    onSearchJump: (_, __) async {},
                    onJumpSection: (_, __) async {},
                    onExitReader: () {},
                    ref: ref,
                    isFushiReader: true,
                    presentation:
                        ReaderQuickSettingsPresentation.sideSheetNavigation,
                    onStyleChanged: () async {},
                    onThemeChanged: () async {},
                  ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openTab(WidgetTester tester, String tab) async {
    final Finder target = find.byKey(ValueKey<String>('reader-nav-tab-$tab'));
    // 测试字体比真字体宽，页签排不下时横滚。
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  for (final bool apple in <bool>[false, true]) {
    testWidgets('色块读数与当前章的章内进度（apple=$apple）', (WidgetTester tester) async {
      await pumpNav(tester, apple: apple);
      expect(find.textContaining('56.6'), findsOneWidget);
      expect(
        find.text(
          '${t.reader_nav_progress_chapter(current: 2, total: 4)} · '
          '${t.page_progress(current: 3, total: 28)}',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          t.reader_nav_progress_chars(current: '69,689', total: '123,039'),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey<String>('reader_toc_current_progress')),
            )
            .data,
        '92%',
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('什么都还没算出来：不画色块，目录照常', (WidgetTester tester) async {
    await pumpNav(tester, data: false);
    expect(
      find.byKey(const ValueKey<String>('reader_nav_progress_card')),
      findsNothing,
    );
    expect(find.text('第2話'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('reader_toc_current_progress')),
      findsNothing,
    );
  });

  testWidgets('搜索页：提示写在框里、没有空态图；按字数跳转带现在与总字数', (WidgetTester tester) async {
    final List<int> jumps = <int>[];
    await pumpNav(tester, onCharJump: jumps.add);
    await openTab(tester, 'search');
    expect(find.text(t.reader_nav_search_hint), findsOneWidget);
    expect(find.byType(ReaderPanelEmpty), findsNothing);
    expect(find.text('69,689'), findsOneWidget);
    expect(
      find.text(t.reader_nav_chars_total(total: '123,039')).hitTestable(),
      findsOneWidget,
      reason: '输入框空着没聚焦时也看得见总字数',
    );
    await tester.enterText(find.byType(EditableText).last, '500');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(jumps, <int>[500]);
  });

  testWidgets('收藏页：加书签是一行，书签行带全书位置', (WidgetTester tester) async {
    await pumpNav(
      tester,
      bookmarks: <Bookmark>[
        Bookmark(
          id: 1,
          sectionIndex: 1,
          normCharOffset: 1000,
          label: 'x',
          createdAt: DateTime(2026, 12, 22),
          charOffset: 5,
        ),
      ],
    );
    await openTab(tester, 'favorites');
    expect(find.text(t.reader_nav_bookmark_add_here), findsOneWidget);
    expect(find.text('Ch'), findsOneWidget);
    expect(find.text('55.9%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
