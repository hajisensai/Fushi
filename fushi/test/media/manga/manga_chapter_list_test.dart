import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/media/detail/media_detail_kit.dart';
import 'package:fushi/src/media/detail/work_detail_sections.dart';
import 'package:fushi/src/media/manga/library/manga_chapter_list.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;

import '../../helpers/shortcut_scope.dart';

/// 章节列表被**两个**界面共用（作品页正文 + 阅读器里的章节弹层）。两处对
/// 「已读怎么显示、当前章怎么高亮、排序默认哪个方向」的答案必须一致，所以这些
/// 语义钉在组件上而不是各自的宿主页面上。
void main() {
  const OnlineMangaChapter newest = OnlineMangaChapter(
    key: '/c/3',
    name: 'Chapter 3',
    number: 3,
    raw: <String, Object?>{},
  );
  const OnlineMangaChapter middle = OnlineMangaChapter(
    key: '/c/2',
    name: 'Chapter 2',
    number: 2,
    scanlator: 'Fixture scans',
    raw: <String, Object?>{},
  );
  const OnlineMangaChapter oldest = OnlineMangaChapter(
    key: '/c/1',
    name: 'Chapter 1',
    number: 1,
    raw: <String, Object?>{},
  );

  // 源按新→旧返回，列表 0 是最新一话。
  const List<OnlineMangaChapter> chapters = <OnlineMangaChapter>[
    newest,
    middle,
    oldest,
  ];

  OnlineMangaLibraryEntry entryWith(List<OnlineMangaChapter> items) =>
      OnlineMangaLibraryEntry(
        runtime: OnlineMangaRuntimeKind.mihon,
        extensionPackage: 'org.example.fixture',
        sourceId: '1',
        series: const OnlineMangaSeries(
          key: '/s',
          title: 'Fixture',
          raw: <String, Object?>{},
        ),
        chapters: items,
      );

  Future<void> pumpList(
    WidgetTester tester, {
    required OnlineMangaLibraryEntry? entry,
    Map<String, MangaChapterStateRow> states =
        const <String, MangaChapterStateRow>{},
    bool newestFirst = true,
    bool unreadOnly = false,
    String? currentChapterKey,
    void Function(OnlineMangaChapter)? onChapterTap,
  }) async {
    await tester.pumpWidget(
      withShortcutScope(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: <Widget>[
                MangaChapterList(
                  entry: entry,
                  states: states,
                  newestFirst: newestFirst,
                  unreadOnly: unreadOnly,
                  currentChapterKey: currentChapterKey,
                  onChapterTap: onChapterTap ?? (OnlineMangaChapter _) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// 按屏幕纵坐标读出当前可见的章节标题顺序。
  List<String> visibleTitles(WidgetTester tester) {
    final List<({double dy, String text})> found =
        <({double dy, String text})>[];
    for (final Element element in find.byType(Text).evaluate()) {
      final Text widget = element.widget as Text;
      final String? data = widget.data;
      if (data == null || !data.startsWith('Chapter ')) continue;
      found.add((dy: tester.getTopLeft(find.byWidget(widget)).dy, text: data));
    }
    found.sort(
      (({double dy, String text}) a, ({double dy, String text}) b) =>
          a.dy.compareTo(b.dy),
    );
    return found.map((({double dy, String text}) e) => e.text).toList();
  }

  testWidgets('默认保持源顺序（新→旧）；翻转后第 1 话在前', (WidgetTester tester) async {
    await pumpList(tester, entry: entryWith(chapters));
    expect(visibleTitles(tester), <String>[
      'Chapter 3',
      'Chapter 2',
      'Chapter 1',
    ]);

    await pumpList(tester, entry: entryWith(chapters), newestFirst: false);
    expect(visibleTitles(tester), <String>[
      'Chapter 1',
      'Chapter 2',
      'Chapter 3',
    ], reason: '「最早在前」必须真的翻转，而不是只改按钮文案');
  });

  // 已读 = 行尾「看过」+ 整行降透明度、读了一半 = 「读到第 N 页」、未读两样都没有。
  testWidgets('已读 / 读了一半 / 未读三态可区分', (WidgetTester tester) async {
    await pumpList(
      tester,
      entry: entryWith(chapters),
      states: <String, MangaChapterStateRow>{
        '/c/3': _state(chapterKey: '/c/3', readAt: 1),
        '/c/2': _state(chapterKey: '/c/2', lastPage: 5),
      },
    );

    final Finder completed = find.text(t.online_work_read_manga);
    expect(completed, findsOneWidget, reason: 'readAt != null = 已读');
    expect(
      find.descendant(
        of: find.ancestor(
          of: find.text('Chapter 3'),
          matching: find.byType(WorkItemRow),
        ),
        matching: completed,
      ),
      findsOneWidget,
      reason: '「看过」落在已读的那一行',
    );
    expect(
      find.textContaining(t.manga_series_read_progress_partial(page: '6')),
      findsOneWidget,
      reason: '有状态行、没读完、且真的翻过页 = 读了一半',
    );
  });

  testWidgets('lastPage 为 0 不算「读了一半」', (WidgetTester tester) async {
    await pumpList(
      tester,
      entry: entryWith(<OnlineMangaChapter>[oldest]),
      states: <String, MangaChapterStateRow>{
        '/c/1': _state(chapterKey: '/c/1'),
      },
    );
    expect(
      find.textContaining(t.manga_series_read_progress_partial(page: '1')),
      findsNothing,
      reason: '开了一下就退出不该显示成「读到第 1 页」，那是误导',
    );
    expect(find.text(t.online_work_read_manga), findsNothing);
  });

  testWidgets('当前章整行高亮', (WidgetTester tester) async {
    await pumpList(
      tester,
      entry: entryWith(chapters),
      currentChapterKey: '/c/2',
    );
    // 几百话的表里，一个 trailing 小图标扫不到；整行底色才是能一眼定位的信号。
    final List<WorkItemRow> rows = tester
        .widgetList<WorkItemRow>(find.byType(WorkItemRow))
        .toList();
    expect(rows, hasLength(3));
    expect(rows.where((WorkItemRow row) => row.current), hasLength(1));
    expect(
      rows.singleWhere((WorkItemRow row) => row.current).title,
      'Chapter 2',
    );
  });

  testWidgets('章节行带话数序号、逐行平铺且不被撑高', (WidgetTester tester) async {
    await pumpList(tester, entry: entryWith(chapters));
    final List<WorkItemRow> rows = tester
        .widgetList<WorkItemRow>(find.byType(WorkItemRow))
        .toList();
    expect(rows, hasLength(3));
    expect(rows.map((WorkItemRow row) => row.number), <String>[
      '3',
      '2',
      '1',
    ], reason: '整数话不带小数点');
    final Rect first = tester.getRect(find.byWidget(rows.first));
    final Rect second = tester.getRect(find.byWidget(rows[1]));
    expect(second.top, first.bottom);
    expect(first.height, lessThanOrEqualTo(72));
  });

  testWidgets('标题旁写总话数与看到第几话；没有当前章只写总数', (WidgetTester tester) async {
    await pumpList(tester, entry: entryWith(chapters));
    expect(find.text(t.online_work_count_manga(n: 3)), findsOneWidget);
    await pumpList(
      tester,
      entry: entryWith(chapters).copyWith(currentChapterIndex: 1),
    );
    expect(
      find.text(t.online_work_progress_manga(count: 3, at: '2')),
      findsOneWidget,
    );
  });

  testWidgets('没下的章行尾有下载钮，点它只下那一章；已下载的没有', (WidgetTester tester) async {
    final List<String> downloaded = <String>[];
    await tester.pumpWidget(
      withShortcutScope(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: <Widget>[
                MangaChapterList(
                  entry: entryWith(chapters),
                  states: const <String, MangaChapterStateRow>{},
                  newestFirst: true,
                  unreadOnly: false,
                  downloadedChapterKeys: const <String>{'/c/3'},
                  onDownload: (OnlineMangaChapter c) => downloaded.add(c.key),
                  onChapterTap: (OnlineMangaChapter _) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Finder button(String key) =>
        find.byKey(ValueKey<String>('manga_chapter_download_button_$key'));
    expect(button('/c/3'), findsNothing);
    await tester.tap(button('/c/2'));
    expect(downloaded, <String>['/c/2']);
  });

  testWidgets('只看未读会滤掉已读的章', (WidgetTester tester) async {
    await pumpList(
      tester,
      entry: entryWith(chapters),
      unreadOnly: true,
      states: <String, MangaChapterStateRow>{
        '/c/3': _state(chapterKey: '/c/3', readAt: 1),
      },
    );
    expect(visibleTitles(tester), <String>['Chapter 2', 'Chapter 1']);
  });

  testWidgets('全读完 + 只看未读 → 提示「都读完了」，而不是空白', (WidgetTester tester) async {
    await pumpList(
      tester,
      entry: entryWith(chapters),
      unreadOnly: true,
      states: <String, MangaChapterStateRow>{
        for (final OnlineMangaChapter chapter in chapters)
          chapter.key: _state(chapterKey: chapter.key, readAt: 1),
      },
    );
    expect(visibleTitles(tester), isEmpty);
    expect(find.text(t.manga_series_all_read), findsOneWidget);
  });

  testWidgets('没有章节时给出明确提示', (WidgetTester tester) async {
    await pumpList(tester, entry: entryWith(const <OnlineMangaChapter>[]));
    expect(find.text(t.manga_series_no_chapters), findsOneWidget);
  });

  testWidgets('entry 为 null（还没加载出来）不崩，走空态', (WidgetTester tester) async {
    await pumpList(tester, entry: null);
    expect(find.text(t.manga_series_no_chapters), findsOneWidget);
  });

  testWidgets('副标题带上翻译组与章内进度', (WidgetTester tester) async {
    await pumpList(
      tester,
      entry: entryWith(<OnlineMangaChapter>[middle]),
      states: <String, MangaChapterStateRow>{
        '/c/2': _state(chapterKey: '/c/2', lastPage: 7, pageCount: 24),
      },
    );
    // lastPage 是 0-based，显示要 +1。
    expect(find.textContaining('Fixture scans'), findsOneWidget);
    expect(
      find.textContaining(t.manga_series_read_progress(page: '8', total: '24')),
      findsOneWidget,
      reason: 'lastPage 是 0-based，显示必须 +1，否则用户看到的页码永远少一页',
    );
  });

  testWidgets('已下载的章菜单出「打开文件位置」不出「下载」；未下载的章相反', (WidgetTester tester) async {
    final List<String> revealed = <String>[];
    Future<void> pumpOne({required bool downloaded}) async {
      await tester.pumpWidget(
        withShortcutScope(
          MaterialApp(
            home: Scaffold(
              body: CustomScrollView(
                slivers: <Widget>[
                  MangaChapterList(
                    entry: entryWith(const <OnlineMangaChapter>[middle]),
                    states: const <String, MangaChapterStateRow>{},
                    newestFirst: true,
                    unreadOnly: false,
                    onChapterTap: (OnlineMangaChapter _) {},
                    downloadedChapterKeys: downloaded
                        ? <String>{middle.key}
                        : const <String>{},
                    onDownload: (OnlineMangaChapter _) {},
                    onRevealDownload: (OnlineMangaChapter chapter) =>
                        revealed.add(chapter.key),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byType(FushiOverflowMenu<String>));
      await tester.pumpAndSettle();
    }

    await pumpOne(downloaded: true);
    expect(find.text(t.manga_chapter_download_action), findsNothing);
    await tester.tap(find.text(t.media_file_location_open));
    await tester.pumpAndSettle();
    expect(revealed, <String>[middle.key], reason: '菜单项必须回调到那一章');

    await pumpOne(downloaded: false);
    expect(find.text(t.manga_chapter_download_action), findsOneWidget);
    expect(
      find.text(t.media_file_location_open),
      findsNothing,
      reason: '没下载的章没有文件可定位',
    );
  });

  // 反馈 wCgL364tgM ②③：已读行整体降透明度、「已下载」改成中性描边图标，
  // 行尾每枚状态图标都有 tooltip。
  testWidgets('已读行降透明度；状态图标带 tooltip，已下载不再是主题色', (WidgetTester tester) async {
    await tester.pumpWidget(
      withShortcutScope(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: <Widget>[
                MangaChapterList(
                  entry: entryWith(chapters),
                  states: <String, MangaChapterStateRow>{
                    '/c/3': _state(chapterKey: '/c/3', readAt: 1),
                  },
                  newestFirst: true,
                  unreadOnly: false,
                  downloadedChapterKeys: const <String>{'/c/2'},
                  ocrCompletedChapterKeys: const <String>{'/c/2'},
                  onChapterTap: (OnlineMangaChapter _) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    double contentOpacity(String title) => tester
        .widget<AnimatedOpacity>(
          find.descendant(
            of: find.ancestor(
              of: find.text(title),
              matching: find.byType(WorkItemRow),
            ),
            matching: find.byKey(const ValueKey<String>('work-item-content')),
          ),
        )
        .opacity;
    expect(contentOpacity('Chapter 3'), kMediaDetailCompletedOpacity);
    expect(contentOpacity('Chapter 2'), 1.0);

    expect(find.text(t.online_work_read_manga), findsOneWidget);
    expect(_statusTooltip(t.media_detail_status_downloaded), findsOneWidget);
    expect(_statusTooltip(t.manga_chapter_status_ocr_done), findsOneWidget);
    // 读屏名称：每枚状态图标都有显式语义标签（不只靠 tooltip）。可点的行会把子节点
    // 语义并进行节点，所以按「行节点的标签里含这一句」找。
    for (final String label in <String>[
      t.online_work_read_manga,
      t.media_detail_status_downloaded,
      t.manga_chapter_status_ocr_done,
    ]) {
      expect(
        find.bySemanticsLabel(RegExp(RegExp.escape(label))),
        findsWidgets,
        reason: label,
      );
    }

    final BuildContext ctx = tester.element(find.byType(MangaChapterList));
    final ColorScheme cs = Theme.of(ctx).colorScheme;
    final FushiIcon downloaded = tester.widget<FushiIcon>(
      find.byKey(const ValueKey<String>('media-detail-item-downloaded')),
    );
    expect(downloaded.color, cs.onSurfaceVariant, reason: '已下载是中性状态，不用强调色');
    expect(downloaded.color, isNot(cs.primary));
  });

  testWidgets('正在识别的章不挂「已识别」标识', (WidgetTester tester) async {
    await tester.pumpWidget(
      withShortcutScope(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: <Widget>[
                MangaChapterList(
                  entry: entryWith(chapters),
                  states: const <String, MangaChapterStateRow>{},
                  newestFirst: true,
                  unreadOnly: false,
                  downloadedChapterKeys: const <String>{'/c/2'},
                  ocrCompletedChapterKeys: const <String>{'/c/2'},
                  ocrRunningChapterKey: '/c/2',
                  onChapterTap: (OnlineMangaChapter _) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('manga_chapter_ocr_done')),
      findsNothing,
    );
  });

  testWidgets('多选态：行首勾选标记、收起行尾菜单；长按 / 右键回调选择手势', (WidgetTester tester) async {
    final List<String> gestures = <String>[];
    Future<void> pump({Set<String>? selected}) async {
      await tester.pumpWidget(
        withShortcutScope(
          MaterialApp(
            home: Scaffold(
              body: CustomScrollView(
                slivers: <Widget>[
                  MangaChapterList(
                    entry: entryWith(chapters),
                    states: const <String, MangaChapterStateRow>{},
                    newestFirst: true,
                    unreadOnly: false,
                    selectedChapterKeys: selected,
                    onChapterSelectGesture: (OnlineMangaChapter c) =>
                        gestures.add(c.key),
                    onToggleRead: (OnlineMangaChapter _) {},
                    onChapterTap: (OnlineMangaChapter _) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pump();
    expect(find.byType(FushiOverflowMenu<String>), findsNWidgets(3));
    await tester.longPress(find.text('Chapter 2'));
    await tester.pumpAndSettle();
    expect(gestures, <String>['/c/2']);
    await tester.tap(find.text('Chapter 1'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(gestures, <String>['/c/2', '/c/1']);

    await pump(selected: const <String>{'/c/2'});
    expect(find.byType(FushiOverflowMenu<String>), findsNothing);
    final Iterable<WorkItemRow> rows = tester.widgetList<WorkItemRow>(
      find.byType(WorkItemRow),
    );
    expect(
      <String, bool?>{for (final WorkItemRow r in rows) r.title: r.selected},
      <String, bool?>{
        'Chapter 3': false,
        'Chapter 2': true,
        'Chapter 1': false,
      },
    );
  });

  testWidgets('点某一行回调的是那一行对应的章', (WidgetTester tester) async {
    final List<String> tapped = <String>[];
    await pumpList(
      tester,
      entry: entryWith(chapters),
      onChapterTap: (OnlineMangaChapter chapter) => tapped.add(chapter.key),
    );
    await tester.tap(find.text('Chapter 2'));
    await tester.pump();
    expect(tapped, <String>['/c/2']);
  });
}

MangaChapterStateRow _state({
  required String chapterKey,
  int lastPage = 0,
  int? pageCount,
  int? readAt,
  int updatedAt = 1,
}) => MangaChapterStateRow(
  bookUid: 'uid',
  chapterKey: chapterKey,
  lastPage: lastPage,
  lastFraction: -1,
  pageCount: pageCount,
  readAt: readAt,
  updatedAt: updatedAt,
);

/// 行尾状态图标的 tooltip 关了自身语义（读屏名由外层 Semantics 显式给），这时
/// `find.byTooltip` 只认 package:flutter 的 Tooltip 类、认不出 material_ui 的
/// Tooltip，所以按 material_ui Tooltip 的 message 直接找。
Finder _statusTooltip(String message) =>
    find.byWidgetPredicate((Widget w) => w is Tooltip && w.message == message);
