import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/online/online_source_browse_page.dart';
import 'package:fushi/src/media/online/online_source_filters.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';

import '../../helpers/glass_unwrap.dart';

/// 三域共用源浏览页（2026-09-27「浏览」阶段 2）的行为契约，用假适配器驱动：
/// 列表切换 / 搜索 / 筛选落点 / 离底自动翻页 / 全重复页停翻 / 过期响应丢弃。
void main() {
  Future<void> pumpPage(
    WidgetTester tester,
    _FakeCatalog catalog, {
    Size size = const Size(800, 600),
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(home: OnlineSourceBrowsePage<String>(catalog: catalog)),
    );
    await tester.pump();
    await tester.pump();
  }

  /// 窄屏：打开筛选面板并应用。
  Future<void> applyFilters(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey<String>('fake_filters')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('fake_filters_apply')));
    await tester.pumpAndSettle();
  }

  Finder field() => find.byKey(const ValueKey<String>('fake_search_field'));

  testWidgets('进页取第一个列表；切列表按那个列表重新取第一页', (WidgetTester tester) async {
    final _FakeCatalog catalog = _FakeCatalog();
    await pumpPage(tester, catalog);
    expect(catalog.calls.single.$1.listingId, 'popular');
    expect(catalog.calls.single.$2, 1);
    expect(
      find.byKey(const ValueKey<String>('fake_item_popular-p1-0')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey<String>('fake_listing')), findsOneWidget);

    await tester.tap(find.text('Latest'));
    await tester.pump();
    await tester.pump();
    expect(catalog.calls.last.$1.listingId, 'latest');
    expect(catalog.calls.last.$1.isSearch, isFalse);
    expect(catalog.calls.last.$2, 1);
    expect(
      find.byKey(const ValueKey<String>('fake_item_latest-p1-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('fake_item_popular-p1-0')),
      findsNothing,
      reason: '切列表是重置，不与旧列表拼接。',
    );
  });

  testWidgets('搜索框提交走搜索查询，带上搜索词', (WidgetTester tester) async {
    final _FakeCatalog catalog = _FakeCatalog();
    await pumpPage(tester, catalog);
    await tester.enterText(field(), '  異世界 ');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump();
    final OnlineBrowseQuery query = catalog.calls.last.$1;
    expect(query.isSearch, isTrue);
    expect(query.listingId, isNull);
    expect(query.text, '異世界');
    expect(catalog.calls.last.$2, 1);
    expect(
      find.byKey(const ValueKey<String>('fake_item_search:異世界-p1-0')),
      findsOneWidget,
    );
  });

  testWidgets('已提交 A 后修改草稿，翻页仍取 A 的第二页', (WidgetTester tester) async {
    final _FakeCatalog catalog = _FakeCatalog(pageSize: 1);
    await pumpPage(tester, catalog);
    await tester.enterText(field(), 'A');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump();
    final OnlineBrowseQuery submitted = catalog.calls.last.$1;
    await tester.enterText(field(), 'B');
    await tester.tap(find.byKey(const ValueKey<String>('fake_more')));
    await tester.pump();
    await tester.pump();
    expect(catalog.calls.last, (submitted, 2));
    expect(
      find.byKey(const ValueKey<String>('fake_item_search:A-p2-0')),
      findsOneWidget,
    );
  });

  testWidgets('新查询首页失败后，验证重试复用已提交的首页，丢弃旧列表', (WidgetTester tester) async {
    final _FakeCatalog catalog = _FakeCatalog(pageSize: 1);
    await pumpPage(tester, catalog);
    final Completer<OnlineBrowsePageResult<String>> first =
        Completer<OnlineBrowsePageResult<String>>();
    catalog.pending = <Completer<OnlineBrowsePageResult<String>>>[first];
    await tester.enterText(field(), 'B');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    final OnlineBrowseQuery submitted = catalog.calls.last.$1;
    first.completeError(Exception('login required'));
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('fake_item_popular-p1-0')),
      findsNothing,
    );
    await tester.enterText(field(), 'C');
    await catalog.retry!();
    await tester.pump();
    await tester.pump();
    expect(catalog.calls.last, (submitted, 1));
    expect(
      find.byKey(const ValueKey<String>('fake_item_search:B-p1-0')),
      findsOneWidget,
    );
  });

  testWidgets('筛选落到第一个列表时清空搜索词，查询标记 filtered', (WidgetTester tester) async {
    final _FakeCatalog catalog = _FakeCatalog()
      ..filterTarget = OnlineBrowseFilterTarget.firstListing;
    await pumpPage(tester, catalog);
    await tester.enterText(field(), 'query');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump();
    expect(catalog.calls.last.$1.isSearch, isTrue);

    await applyFilters(tester);
    expect(catalog.filterEdits, 1);
    final OnlineBrowseQuery query = catalog.calls.last.$1;
    expect(query.listingId, 'popular');
    expect(query.isSearch, isFalse);
    expect(query.filtered, isTrue);
    expect(
      tester
          .widget<TextField>(glassUnwrap<TextField>(field()))
          .controller!
          .text,
      isEmpty,
    );
  });

  // PR #1707 审查：小说筛选按钮的提示曾变成 Mihon 的「来源偏好」。筛选与来源设置现在是
  // 两个入口，筛选按钮的提示三域同一句。
  testWidgets('窄屏筛选按钮的提示是「筛选」', (WidgetTester tester) async {
    await pumpPage(tester, _FakeCatalog());
    expect(find.byTooltip(t.novel_source_filters_title), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('fake_filter_panel')),
      findsNothing,
    );
  });

  testWidgets('窄屏面板：关掉不应用就什么都不变', (WidgetTester tester) async {
    final _FakeCatalog catalog = _FakeCatalog();
    await pumpPage(tester, catalog);
    await tester.tap(find.byKey(const ValueKey<String>('fake_filters')));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(catalog.filterEdits, 0);
    expect(catalog.calls, hasLength(1));
  });

  testWidgets('宽屏筛选固定在右侧，就地应用', (WidgetTester tester) async {
    final _FakeCatalog catalog = _FakeCatalog();
    await pumpPage(tester, catalog, size: const Size(1300, 800));
    final Finder panel = find.byKey(
      const ValueKey<String>('fake_filter_panel'),
    );
    expect(panel, findsOneWidget);
    expect(find.byKey(const ValueKey<String>('fake_filters')), findsNothing);
    expect(tester.getRect(panel).right, greaterThan(1200));
    await tester.tap(find.byKey(const ValueKey<String>('fake_filters_apply')));
    await tester.pumpAndSettle();
    expect(catalog.filterEdits, 1);
    expect(catalog.calls.last.$1.filtered, isTrue);
    expect(panel, findsOneWidget);
  });

  testWidgets('筛选落到搜索时切成搜索查询并保留搜索词', (WidgetTester tester) async {
    final _FakeCatalog catalog = _FakeCatalog()
      ..filterTarget = OnlineBrowseFilterTarget.search;
    await pumpPage(tester, catalog);
    await tester.enterText(field(), 'kept');
    await applyFilters(tester);
    final OnlineBrowseQuery query = catalog.calls.last.$1;
    expect(query.isSearch, isTrue);
    expect(query.text, 'kept');
    expect(query.filtered, isTrue);
  });

  testWidgets('滚到离底 600 以内自动取下一页，未到不取', (WidgetTester tester) async {
    final _FakeCatalog catalog = _FakeCatalog(pageSize: 40);
    await pumpPage(tester, catalog);
    expect(catalog.calls.map(((OnlineBrowseQuery, int) c) => c.$2), <int>[1]);

    // 小幅滚动：离底仍远，不翻页。
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -100));
    await tester.pump();
    await tester.pump();
    expect(catalog.calls.map(((OnlineBrowseQuery, int) c) => c.$2), <int>[1]);

    final ScrollableState scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      ),
    );
    final ScrollPosition position = scrollable.position;
    expect(position.extentAfter, greaterThan(kOnlineBrowseAutoLoadExtent));
    // 第 2 页挂起：拖动手势还在发滚动通知时不让它提前回来（否则通知里的旧度量
    // 会再触发一页，与本用例要钉的「过线取下一页」无关）。
    final Completer<OnlineBrowsePageResult<String>> page2 =
        Completer<OnlineBrowsePageResult<String>>();
    catalog.pending = <Completer<OnlineBrowsePageResult<String>>>[page2];
    await tester.drag(
      find.byType(CustomScrollView),
      Offset(0, -(position.extentAfter - kOnlineBrowseAutoLoadExtent + 50)),
    );
    await tester.pump();
    await tester.pump();
    expect(catalog.calls.map(((OnlineBrowseQuery, int) c) => c.$2), <int>[
      1,
      2,
    ]);
    expect(catalog.calls.last.$1.listingId, 'popular');
    page2.complete((
      items: <String>[for (int i = 0; i < 40; i++) 'popular-p2-$i'],
      hasNextPage: true,
    ));
    await tester.pump();
    await tester.pump();
    // 网格列数按库页拼贴块目标宽排（#3515），一行比旧的 180 一列更高：不再假定
    // 固定拖 300 就能看到第 2 页首项，往下滚到它出现为止（每步 200）。
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey<String>('fake_item_popular-p2-0')),
      200,
      scrollable: find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      ),
    );
    expect(
      find.byKey(const ValueKey<String>('fake_item_popular-p2-0')),
      findsOneWidget,
      reason: '第 2 页接在第 1 页后面。',
    );
    expect(catalog.calls.length, 2, reason: '接上第 2 页后离底又远了，不连翻。');
  });

  testWidgets('源立即返回时，同一次拖动只自动翻一页（旧度量不再连翻）', (WidgetTester tester) async {
    final _FakeCatalog catalog = _FakeCatalog(pageSize: 40);
    await pumpPage(tester, catalog);
    final ScrollPosition position = tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    // 一次拖动里的多个 move 事件之间不出帧：第 2 页的 fetch 立即完成、_loading
    // 已回落，后面几个 move 触发的滚动通知带的仍是第 2 页排进网格前的度量。
    await tester.drag(
      find.byType(CustomScrollView),
      Offset(0, -(position.extentAfter - kOnlineBrowseAutoLoadExtent + 400)),
      touchSlopY: 0,
    );
    await tester.pumpAndSettle();
    expect(catalog.calls.map(((OnlineBrowseQuery, int) c) => c.$2), <int>[
      1,
      2,
    ], reason: '第 2 页排进网格后离底又远了，不能因为旧度量再翻第 3 页。');
  });

  testWidgets('下一页全是重复条目时停止翻页，「加载更多」消失', (WidgetTester tester) async {
    final _FakeCatalog catalog = _FakeCatalog(pageSize: 2)
      ..duplicatePagesAfterFirst = true;
    await pumpPage(tester, catalog);
    final Finder more = find.byKey(const ValueKey<String>('fake_more'));
    expect(more, findsOneWidget);

    await tester.tap(more);
    await tester.pump();
    await tester.pump();
    expect(catalog.calls.map(((OnlineBrowseQuery, int) c) => c.$2), <int>[
      1,
      2,
    ]);
    expect(more, findsNothing, reason: '源仍报 hasNextPage，但这一页没有新条目。');
    expect(
      find.byWidgetPredicate(
        (Widget w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('fake_item_'),
      ),
      findsNWidgets(2),
      reason: '重复条目按 keyOf 去重，不重复渲染。',
    );
  });

  testWidgets('过期响应（旧一代请求晚到）被丢弃，不覆盖新结果', (WidgetTester tester) async {
    final _FakeCatalog catalog = _FakeCatalog();
    await pumpPage(tester, catalog);

    final Completer<OnlineBrowsePageResult<String>> latest =
        Completer<OnlineBrowsePageResult<String>>();
    final Completer<OnlineBrowsePageResult<String>> search =
        Completer<OnlineBrowsePageResult<String>>();
    catalog.pending = <Completer<OnlineBrowsePageResult<String>>>[
      latest,
      search,
    ];

    await tester.tap(find.text('Latest'));
    await tester.pump();
    await tester.enterText(field(), 'fresh');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(catalog.calls.length, 3);

    search.complete((items: <String>['search-hit'], hasNextPage: false));
    await tester.pump();
    await tester.pump();
    latest.complete((items: <String>['latest-hit'], hasNextPage: true));
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('fake_item_search-hit')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('fake_item_latest-hit')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey<String>('fake_more')), findsNothing);
  });
}

class _FakeCatalog extends OnlineSourceCatalog<String> {
  _FakeCatalog({int pageSize = 6}) : session = _FakeSession(pageSize);

  @override
  final _FakeSession session;

  OnlineBrowseFilterTarget filterTarget = OnlineBrowseFilterTarget.search;
  int filterEdits = 0;
  Future<void> Function()? retry;

  List<(OnlineBrowseQuery, int)> get calls => session.calls;

  set duplicatePagesAfterFirst(bool value) =>
      session.duplicatePagesAfterFirst = value;

  set pending(List<Completer<OnlineBrowsePageResult<String>>> value) =>
      session.pending = value;

  @override
  String get title => 'Fake source';

  @override
  String get searchHint => 'Search fake';

  @override
  String get keyPrefix => 'fake';

  @override
  OnlineFilterDraft createFilterDraft() => _FakeDraft(this);

  @override
  ShelfCoverMaterial get coverMaterial => ShelfCoverMaterial.glossyBook;

  @override
  Widget buildCover(BuildContext context, String item) =>
      const ColoredBox(color: Colors.grey);

  @override
  void Function(BuildContext context, String item)? get openDetail => null;

  @override
  Widget buildVerifyAction(
    BuildContext context, {
    required Object? error,
    required Future<void> Function() onVerified,
  }) {
    retry = onVerified;
    return const SizedBox.shrink();
  }
}

class _FakeDraft extends OnlineFilterDraft {
  _FakeDraft(this.catalog);

  final _FakeCatalog catalog;
  bool value = false;

  @override
  List<OnlineFilterField> get fields => <OnlineFilterField>[
    OnlineFilterSwitch(
      'Completed',
      id: 'completed',
      value: value,
      onChanged: (bool next) {
        value = next;
        notifyListeners();
      },
    ),
  ];

  @override
  void reset() {
    value = false;
    notifyListeners();
  }

  @override
  OnlineBrowseFilterTarget apply() {
    catalog.filterEdits++;
    return catalog.filterTarget;
  }
}

class _FakeSession extends OnlineSourceSession<String> {
  _FakeSession(this.pageSize);

  final int pageSize;
  final List<(OnlineBrowseQuery, int)> calls = <(OnlineBrowseQuery, int)>[];
  bool duplicatePagesAfterFirst = false;

  /// 非空时后续 fetch 依次挂在这些 completer 上（测过期响应）。
  List<Completer<OnlineBrowsePageResult<String>>> pending =
      <Completer<OnlineBrowsePageResult<String>>>[];

  @override
  Future<void> prepare() async {}

  @override
  List<OnlineBrowseListing> get listings => const <OnlineBrowseListing>[
    OnlineBrowseListing(id: 'popular', label: 'Popular'),
    OnlineBrowseListing(id: 'latest', label: 'Latest'),
  ];

  @override
  bool get hasFilters => true;

  @override
  OnlineBrowseFilterTarget get filterTarget => OnlineBrowseFilterTarget.search;

  @override
  bool get reportsHasNextPage => true;

  @override
  Future<OnlineBrowsePageResult<String>> fetch(
    OnlineBrowseQuery query,
    int page,
  ) {
    calls.add((query, page));
    if (pending.isNotEmpty) return pending.removeAt(0).future;
    final String scope = query.isSearch
        ? 'search:${query.text}'
        : query.listingId!;
    final int effectivePage = duplicatePagesAfterFirst ? 1 : page;
    return Future<OnlineBrowsePageResult<String>>.value((
      items: <String>[
        for (int i = 0; i < pageSize; i++) '$scope-p$effectivePage-$i',
      ],
      hasNextPage: true,
    ));
  }

  @override
  String keyOf(String item) => item;

  @override
  String titleOf(String item) => item;

  @override
  String? coverOf(String item) => null;
}
