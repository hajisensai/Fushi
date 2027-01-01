import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/reader/manga_navigation_panel.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_bookmarks.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_page_grid.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi_audio/fushi_audio.dart' show Bookmark;
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

class _Prefetcher extends ChangeNotifier implements MangaPageGridPrefetcher {
  int stops = 0;

  @override
  void requestPages(List<int> orderedPages) {}

  @override
  void stop() => stops++;
}

/// 章节 / 页面 / 书签合成一个右侧面板：三个入口各自直达对应的段；用不了的段不出现。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  const Key sheet = ValueKey<String>('fushi_reader_side_sheet');
  Finder tab(String name) =>
      find.byKey(ValueKey<String>('manga-nav-tab-$name'));
  final Map<MangaNavigationTab, Finder> bodies = <MangaNavigationTab, Finder>{
    MangaNavigationTab.chapters: find.byKey(
      const ValueKey<String>('manga_reader_chapter_drawer'),
    ),
    MangaNavigationTab.pages: find.byKey(
      const ValueKey<String>('manga_page_grid'),
    ),
    MangaNavigationTab.bookmarks: find.byKey(
      const ValueKey<String>('manga_bookmark_toggle'),
    ),
  };

  final OnlineMangaLibraryEntry entry = OnlineMangaLibraryEntry(
    runtime: OnlineMangaRuntimeKind.mihon,
    extensionPackage: 'org.example',
    sourceId: '1',
    series: const OnlineMangaSeries(
      key: '/s',
      title: 'Fixture',
      raw: <String, Object?>{},
    ),
    chapters: <OnlineMangaChapter>[
      for (int n = 5; n >= 1; n--)
        OnlineMangaChapter(
          key: '/c/$n',
          name: 'Rating $n',
          number: n.toDouble(),
          raw: const <String, Object?>{},
        ),
    ],
  );
  final Bookmark bookmark = Bookmark(
    id: 1,
    sectionIndex: 3,
    normCharOffset: 0,
    label: 'Page 4',
    createdAt: DateTime(2026, 12, 22, 9),
  );

  late ValueNotifier<int> page;
  late List<MangaNavigationTarget?> results;
  late List<_Prefetcher> prefetchers;

  Future<void> open(
    WidgetTester tester,
    MangaNavigationTab initial, {
    Size size = const Size(1000, 900),
    bool apple = false,
    bool chapters = true,
    int pageCount = 27,
    bool bookmarks = true,
    double? msPerPage = 20000,
  }) async {
    page = ValueNotifier<int>(16);
    addTearDown(page.dispose);
    results = <MangaNavigationTarget?>[];
    prefetchers = <_Prefetcher>[];
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: ThemeData(
            extensions: <ThemeExtension<dynamic>>[
              FushiGlassTheme(FushiGlassMaterial.off, glassDesign: apple),
            ],
          ),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () async => results.add(
                  await showMangaNavigationPanel(
                    context: context,
                    initialTab: initial,
                    page: page,
                    title: 'Rating 4',
                    loadMsPerPage: () async => msPerPage,
                    position: () => (
                      chapterCurrent: pageCount == 0 ? null : page.value + 1,
                      chapterTotal: pageCount == 0 ? null : pageCount,
                      bookCurrent: chapters ? 4 : null,
                      bookTotal: chapters ? 5 : null,
                    ),
                    chapters: !chapters
                        ? null
                        : MangaNavigationChapters(
                            entry: entry,
                            currentChapterKey: '/c/4',
                            initialNewestFirst: true,
                            load: () async => (
                              states: const <String, MangaChapterStateRow>{},
                              downloaded: const <String>{},
                            ),
                          ),
                    pages: pageCount == 0
                        ? null
                        : MangaNavigationPages(
                            currentPages: () => <int>{page.value},
                            thumbnail: (_) => null,
                            createPrefetcher: () {
                              final _Prefetcher p = _Prefetcher();
                              prefetchers.add(p);
                              return p;
                            },
                          ),
                    bookmarks: !bookmarks
                        ? null
                        : MangaBookmarkPaneActions(
                            load: () async => <Bookmark>[bookmark],
                            onScreen: (_) => null,
                            toggleCurrent: (_) async {},
                            onDelete: (_) async {},
                            onEdit: (_) async {},
                            titleOf: mangaBookmarkTitle,
                            thumbnailOf: (_) => null,
                          ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  for (final MangaNavigationTab initial in MangaNavigationTab.values) {
    testWidgets('${initial.name} 入口直达对应的段，面板在右侧', (WidgetTester tester) async {
      await open(tester, initial);
      expect(find.text(t.section_navigation), findsOneWidget);
      expect(tester.getRect(find.byKey(sheet)).right, closeTo(1000, 24));
      for (final MangaNavigationTab other in MangaNavigationTab.values) {
        expect(tab(other.name), findsOneWidget);
        expect(
          bodies[other],
          other == initial ? findsOneWidget : findsNothing,
          reason: other.name,
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('色块：话名、第几章、页数、百分比、还需时间；翻页跟着走', (WidgetTester tester) async {
    await open(tester, MangaNavigationTab.bookmarks);
    expect(find.text('Rating 4'), findsOneWidget);
    expect(
      find.text(t.reader_nav_progress_chapter(current: 4, total: 5)),
      findsOneWidget,
    );
    expect(find.textContaining('63'), findsOneWidget);
    expect(
      find.text(t.reader_stats_position_progress_pages(current: 17, total: 27)),
      findsOneWidget,
    );
    // 剩 11 页（含当前页）× 20 秒 = 3 分多钟。
    expect(
      find.text(t.manga_nav_time_to_finish(time: t.stat_format_minutes(n: 3))),
      findsOneWidget,
    );
    page.value = 26;
    await tester.pumpAndSettle();
    expect(find.textContaining('100'), findsOneWidget);
  });

  testWidgets('本地卷没样本：没有章节段，也不显示第几章与还需时间', (WidgetTester tester) async {
    await open(
      tester,
      MangaNavigationTab.pages,
      chapters: false,
      msPerPage: null,
    );
    expect(tab('chapters'), findsNothing);
    expect(tab('pages'), findsOneWidget);
    expect(
      find.text(t.reader_nav_progress_chapter(current: 4, total: 5)),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('manga_nav_time_to_finish')),
      findsNothing,
    );
  });

  testWidgets('要直达的段用不了就不打开', (WidgetTester tester) async {
    await open(tester, MangaNavigationTab.pages, pageCount: 0);
    expect(find.byKey(sheet), findsNothing);
    expect(results, <MangaNavigationTarget?>[null]);
  });

  testWidgets('点页面 / 章节 / 书签返回对应的去处', (WidgetTester tester) async {
    await open(tester, MangaNavigationTab.pages);
    await tester.tap(
      find.byKey(const ValueKey<String>('manga_page_grid_item_17')),
    );
    await tester.pumpAndSettle();
    expect((results.single! as MangaPageTarget).page, 17);

    await open(tester, MangaNavigationTab.chapters);
    await tester.tap(find.byKey(const ValueKey<String>('manga_chapter_/c/2')));
    await tester.pumpAndSettle();
    expect((results.single! as MangaChapterTarget).index, 3);

    await open(tester, MangaNavigationTab.bookmarks);
    await tester.tap(find.text(t.reader_bookmark_page_label(page: '4')));
    await tester.pumpAndSettle();
    expect((results.single! as MangaBookmarkTarget).bookmark, same(bookmark));
  });

  testWidgets('切走页面段停掉预取，切回来用新的一个', (WidgetTester tester) async {
    await open(tester, MangaNavigationTab.pages);
    expect(prefetchers, hasLength(1));
    await tester.tap(tab('bookmarks'));
    await tester.pumpAndSettle();
    expect(prefetchers.single.stops, 1);
    await tester.tap(tab('pages'));
    await tester.pumpAndSettle();
    expect(prefetchers, hasLength(2));
    expect(prefetchers.last.stops, 0);
  });

  testWidgets('侧板里一行 4 格', (WidgetTester tester) async {
    await open(tester, MangaNavigationTab.pages);
    double top(int i) => tester
        .getTopLeft(find.byKey(ValueKey<String>('manga_page_grid_item_$i')))
        .dy;
    expect(top(15), top(12));
    expect(top(16), greaterThan(top(15)));
  });

  for (final bool apple in <bool>[false, true]) {
    testWidgets('窄窗是底部弹层，不溢出（apple=$apple）', (WidgetTester tester) async {
      await open(
        tester,
        MangaNavigationTab.pages,
        size: const Size(390, 800),
        apple: apple,
      );
      expect(tester.getRect(find.byKey(sheet)).bottom, closeTo(800, 24));
      expect(tester.takeException(), isNull);
    });
  }
}
