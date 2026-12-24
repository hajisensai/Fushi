import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart'
    show RenderParagraph, RenderRepaintBoundary;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi/src/media/discovery/media_discovery_service.dart';
import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/discovery_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_source_block.dart';
import 'package:fushi/src/pages/implementations/media_discovery_page.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/media/discovery/sources/nyaa_discovery_source.dart';
import 'package:fushi_engine/media/torrent/nyaa_client.dart';

import '../helpers/source_guard.dart';
import '../helpers/test_platform_services.dart';
import '../torrent/nyaa_html_fixture.dart';
import '../helpers/memory_prefs.dart';

/// 统一发现页的「不发请求」契约（BUG-1711）。
///
/// 用户在游戏发现页选「全部来源」时，页面曾把空搜索框当成目录浏览，扇出请求
/// 又被服务层按 `supportsBrowse` 筛成唯一一个目录型源，于是「全部来源」列出的
/// 其实是 alist.erogame.space 的根目录（两个文件夹）。修复后空查询在聚合模式下
/// 一个请求都不发，改成让用户先选来源；只支持搜索的单源同理（发出去只会换回
/// 一块 unsupported 牌坊）。
///
/// 断言点全部落在**真实行为**上：源上的调用计数必须是 0，而不是只看文案。
///
/// 后半部分是 Nyaa 小说源的做种排序 / 隐藏无人做种 / 隐藏疑似漫画 / 过滤三态
/// （设计稿 `docs/specs/2026-09-08-nyaa-novel-discovery-filters.md`）：走真
/// `NyaaDiscoverySource` + HTML fixture，偏好写穿到 Drift 内存库再回读。

class _FakeSource extends MediaDiscoverySource {
  _FakeSource({
    required this.id,
    required this.displayName,
    required this.priority,
    required DiscoveryCapabilities capabilities,
    this.searchEntries,
  }) : _capabilities = capabilities;

  /// 非 null 时 [search] 返回这些条目，而不是默认的单条 `$id-hit`。
  final List<DiscoveryEntry>? searchEntries;

  @override
  final String id;

  @override
  final String displayName;

  @override
  final int priority;

  final DiscoveryCapabilities _capabilities;

  int searchCalls = 0;
  int browseCalls = 0;

  @override
  DiscoveryCapabilities get capabilities => _capabilities;

  @override
  Future<ProviderBatchResult<DiscoveryResultPage>> search(
    DiscoveryRequest request,
  ) async {
    searchCalls++;
    final List<DiscoveryEntry>? custom = searchEntries;
    if (custom != null) return _page(custom);
    return _page(<DiscoveryEntry>[
      DiscoveryResourceItem(
        sourceId: id,
        title: '$id-hit',
        id: '$id-1',
        kind: request.kind,
        payloadKind: DiscoveryPayloadKind.httpFile,
      ),
    ]);
  }

  @override
  Future<ProviderBatchResult<DiscoveryResultPage>> browse(
    DiscoveryRequest request,
  ) async {
    browseCalls++;
    return _page(<DiscoveryEntry>[
      DiscoveryFolder(sourceId: id, title: '$id-folder', path: '/f'),
    ]);
  }

  ProviderBatchResult<DiscoveryResultPage> _page(List<DiscoveryEntry> items) {
    return ProviderBatchResult<DiscoveryResultPage>.success(
      <DiscoveryResultPage>[
        DiscoveryResultPage(entries: items, page: 1, hasMore: false),
      ],
    );
  }
}

class _FakeDiscovery extends DiscoveryHost {
  _FakeDiscovery(this._owner) : super(_owner);

  final _FakeAppModel _owner;

  @override
  MediaDiscoveryService get mediaDiscoveryService => _owner._service;

  @override
  Set<String> get discoveryDisabledSourceIds => const <String>{};

  @override
  DiscoveryDownloadQueue get discoveryDownloadQueue => _owner._queue;

  @override
  Future<String> discoveryDownloadDirFor(DiscoveryMediaKind kind) async =>
      '${Directory.systemTemp.path}/fushi-discovery-test/${kind.name}';
}

class _FakeAppModel extends AppModel {
  _FakeAppModel(this._service) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    wireMemoryHost(this, _testHost);
  }

  final MediaDiscoveryService _service;

  @override
  DiscoveryHost createDiscoveryHost() => _FakeDiscovery(this);

  bool gameNoticeDismissed = false;

  late final DiscoveryDownloadQueue _queue = DiscoveryDownloadQueue(
    resolvePayload: (DiscoveryResourceItem item) async =>
        throw UnimplementedError(),
    importer: (DiscoveryDownloadTask task, File file) async =>
        const DiscoveryImportOutcome(),
  );

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _FakeAppModelPrefs
            ? prefsRepo
            : _FakeAppModelPrefs(prefsRepo, this),
      );
}

/// [_FakeAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _FakeAppModelPrefs extends PreferencesRepository {
  _FakeAppModelPrefs(super.base, this._app) : super.sharing();

  final _FakeAppModel _app;

  @override
  bool get gameResourceNoticeDismissed => _app.gameNoticeDismissed;

  @override
  Future<void> setGameResourceNoticeDismissed() async =>
      _app.gameNoticeDismissed = true;

  @override
  bool get p2pDownloadNoticeDismissed => true;
}

/// Nyaa 小说域一页结果：做种数 / 内容形态 / 行 class 交错，专供排序与过滤用例。
const List<NyaaHtmlRow> _novelRows = <NyaaHtmlRow>[
  // 小说，做种 50。
  NyaaHtmlRow(
    title: 'Re:ZERO v01-29 [Yen Press] [Stick]',
    infoHash: 'a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1',
    id: '1',
    seeders: 50,
    size: '300.0 MiB',
    categoryId: '3_1',
  ),
  // 疑似漫画，做种 80（默认被藏）。
  NyaaHtmlRow(
    title: 'Sousou no Frieren v01-14 (Digital) (1r0n)',
    infoHash: 'b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2',
    id: '2',
    seeders: 80,
    size: '2.1 GiB',
    categoryId: '3_1',
  ),
  // 死种小说（默认被藏）。
  NyaaHtmlRow(
    title: 'Dead Novel v01 EPUB',
    infoHash: 'c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3',
    id: '3',
    size: '10.0 MiB',
    categoryId: '3_1',
  ),
  // trusted 小说，做种 120——服务端给的顺序故意不按做种排，本地兜底得排上去。
  NyaaHtmlRow(
    title: 'Mushoku Tensei v01-26 [Yen Press] [Stick]',
    infoHash: 'd4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4',
    id: '4',
    seeders: 120,
    size: '350.0 MiB',
    categoryId: '3_1',
    trusted: true,
  ),
  // remake 小说，做种 5。
  NyaaHtmlRow(
    title: 'Remake Novel v01 EPUB',
    infoHash: 'e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5',
    id: '5',
    seeders: 5,
    size: '12.0 MiB',
    categoryId: '3_1',
    remake: true,
  ),
];

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

void main() {
  setUp(() async => _testHost = await openMemoryHost());
  late _FakeSource searchOnly;
  late _FakeSource browsable;
  late MediaDiscoveryService service;
  late _FakeAppModel appModel;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    searchOnly = _FakeSource(
      id: 'search-only',
      displayName: 'SearchOnly',
      priority: 1,
      capabilities: DiscoveryCapabilities(
        kinds: <DiscoveryMediaKind>{DiscoveryMediaKind.game},
      ),
    );
    browsable = _FakeSource(
      id: 'browsable',
      displayName: 'Browsable',
      priority: 2,
      capabilities: DiscoveryCapabilities(
        kinds: <DiscoveryMediaKind>{DiscoveryMediaKind.game},
        supportsBrowse: true,
      ),
    );
    service = MediaDiscoveryService(
      sources: <MediaDiscoverySource>[searchOnly, browsable],
    );
    appModel = _FakeAppModel(service);
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    DiscoveryMediaKind kind = DiscoveryMediaKind.game,
    VoidCallback? onManageSources,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((_) => appModel)],
        child: TranslationProvider(
          child: MaterialApp(
            home: Scaffold(
              body: MediaDiscoveryPage(
                kinds: <DiscoveryMediaKind>[kind],
                onManageSources: onManageSources,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('「全部来源」+ 空查询：列出来源、一个请求都不发', (WidgetTester tester) async {
    await pumpPage(tester);

    expect(find.text(t.discovery_source_pick_hint), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('discovery_source_pick_search-only')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('discovery_source_pick_browsable')),
      findsOneWidget,
    );
    // 真行为断言：目录型源的根目录绝不能被冒充成「全部来源」的聚合结果。
    expect(browsable.browseCalls, 0);
    expect(browsable.searchCalls, 0);
    expect(searchOnly.searchCalls, 0);
    expect(find.text('browsable-folder'), findsNothing);
  });

  // 设计稿 11-20 #13：引导卡曾占三块来源卡的面积、大半空着。改成一行横幅，
  // 来源块回到首行，空位换成与来源块同尺寸的「添加来源」块。
  for (final Size size in const <Size>[Size(1280, 800), Size(402, 874)]) {
    testWidgets('${size.width.toInt()} 宽：引导是一行横幅，网格末尾是同尺寸的「添加来源」块', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      int manage = 0;
      await pumpPage(tester, onManageSources: () => manage++);

      final Finder banner = find.byKey(
        const ValueKey<String>('discovery_pick_banner'),
      );
      final Rect b = tester.getRect(banner);
      expect(b.height, lessThan(kDiscoverySourceBlockHeight * 0.75));
      final Finder add = find.byKey(
        const ValueKey<String>('discovery_guide_manage'),
      );
      final Finder source = find.byKey(
        const ValueKey<String>('discovery_source_pick_browsable'),
      );
      expect(add, findsOneWidget);
      expect(tester.getSize(add), tester.getSize(source));
      // 来源块紧跟横幅，不再排在一张大卡旁边。
      expect(
        tester
            .getTopLeft(
              find.byKey(
                const ValueKey<String>('discovery_source_pick_search-only'),
              ),
            )
            .dy,
        greaterThan(b.bottom),
      );
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(manage, 1);
      final String? shotDir = Platform.environment['FUSHI_PREVIEW_DIR'];
      if (shotDir != null) {
        await tester.runAsync(() async {
          final RenderRepaintBoundary boundary = tester
              .renderObject<RenderRepaintBoundary>(
                find
                    .ancestor(
                      of: find.byType(MediaDiscoveryPage),
                      matching: find.byType(RepaintBoundary),
                    )
                    .last,
              );
          final ui.Image image = await boundary.toImage();
          final ByteData? png = await image.toByteData(
            format: ui.ImageByteFormat.png,
          );
          final File out = File(
            '$shotDir/discovery_books_${size.width.toInt()}.png',
          );
          await out.parent.create(recursive: true);
          await out.writeAsBytes(png!.buffer.asUint8List());
        });
      }
    });
  }

  testWidgets('头部走共享组件：来源下拉与搜索框同时在场', (WidgetTester tester) async {
    await pumpPage(tester);

    expect(
      find.byKey(const ValueKey<String>('discovery_source_menu')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('discovery_search_field')),
      findsOneWidget,
    );
  });

  testWidgets('来源块标出能力 chip：目录型「可浏览」、搜索型「仅搜索」', (WidgetTester tester) async {
    await pumpPage(tester);

    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey<String>('discovery_source_pick_browsable'),
        ),
        // 只认 chip：本测试的来源名也叫 'Browsable'，与英文 chip 文案同字。
        matching: find.widgetWithText(
          DiscoverySourceChip,
          t.discovery_source_chip_browsable,
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(
          const ValueKey<String>('discovery_source_pick_search-only'),
        ),
        matching: find.text(t.discovery_source_chip_search_only),
      ),
      findsOneWidget,
    );
  });

  testWidgets('来源下拉与搜索框同高、顶边对齐', (WidgetTester tester) async {
    await pumpPage(tester);

    final Rect menu = tester.getRect(
      find.byKey(const ValueKey<String>('discovery_source_menu')),
    );
    final Rect search = tester.getRect(
      find.byKey(const ValueKey<String>('discovery_search_field')),
    );
    expect(menu.height, search.height);
    expect(menu.top, search.top);
  });

  testWidgets('选只支持搜索的来源：提示要关键词，仍不发请求', (WidgetTester tester) async {
    await pumpPage(tester);

    await tester.tap(
      find.byKey(const ValueKey<String>('discovery_source_pick_search-only')),
    );
    await tester.pumpAndSettle();

    expect(find.text(t.discovery_source_query_required), findsOneWidget);
    expect(searchOnly.searchCalls, 0);
    expect(searchOnly.browseCalls, 0);
  });

  testWidgets('选目录型来源：才真的发 browse，并在条目上标出来源名', (WidgetTester tester) async {
    await pumpPage(tester);

    await tester.tap(
      find.byKey(const ValueKey<String>('discovery_source_pick_browsable')),
    );
    await tester.pumpAndSettle();

    expect(browsable.browseCalls, 1);
    expect(find.text('browsable-folder'), findsOneWidget);
    // 目录条目必须带来源名副标题，否则用户看不出这是哪个站的目录。
    // 只找条目内部的来源名——下拉本身也显示 'Browsable'，宽松匹配会假绿。
    expect(
      find.descendant(
        of: find.widgetWithText(FushiListItem, 'browsable-folder'),
        matching: find.text('Browsable'),
      ),
      findsOneWidget,
    );
    // 非种子源：「⋯」里做种 / 疑似漫画 / Nyaa 过滤三组一个都不该凭空出现。
    await tester.tap(find.byKey(const ValueKey<String>('discovery_more_menu')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('discovery_refresh')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('discovery_filter_hide_zero_seeders')),
      findsNothing,
    );
    expect(
      find.byKey(
        const ValueKey<String>('discovery_filter_hide_suspected_manga'),
      ),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('discovery_nyaa_filter_0')),
      findsNothing,
    );
  });

  // BUG-1768：搜索命中一个**同名目录**后点进去，旧实现仍带着关键词发请求
  // （`query` 压过 `path`，`DiscoveryRequest.isSearch` 为真 → `path` 被丢弃），
  // 于是又收到同一个目录，可以无限点下去，面包屑变成
  // 「WHITE ALBUM2 / WHITE ALBUM2 / …」。
  //
  // 这里用真实站点的行为建模：`search` 是**全站递归**的，无论 path 给什么都
  // 会把那个同名目录再吐一遍——所以「没有无限嵌套」唯一可能的原因就是这次
  // 请求真的走了 browse。断言落在源上的调用种类与收到的 path 上，不看文案。
  testWidgets('搜到同名目录后点进去：走 browse 且带路径，不再自嵌套', (WidgetTester tester) async {
    final _RecursiveSearchSource site = _RecursiveSearchSource();
    service = MediaDiscoveryService(sources: <MediaDiscoverySource>[site]);
    appModel = _FakeAppModel(service);
    await pumpPage(tester);

    // 选中该源 → 提交搜索。
    await tester.tap(
      find.byKey(const ValueKey<String>('discovery_source_pick_site')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('discovery_search_field')),
      'WHITE ALBUM2',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    // 搜索框里也有 'WHITE ALBUM2'，断言必须限定在列表条目里，否则恒真。
    final Finder folderItem = find.widgetWithText(
      FushiListItem,
      'WHITE ALBUM2',
    );
    expect(site.searchCalls, 1);
    expect(folderItem, findsOneWidget);
    // 选中目录型源时已经 browse 过一次根目录，基线从这里取。
    final int browseBefore = site.browseCalls;

    // 点进那个同名目录。
    await tester.tap(folderItem);
    await tester.pumpAndSettle();

    // 核心断言：这次是 browse，而且带上了目录路径。
    expect(site.browseCalls, browseBefore + 1);
    expect(site.searchCalls, 1, reason: '进目录不该重发搜索');
    expect(site.lastBrowsePath, '/games/WHITE ALBUM2');
    // 列表换成了目录真实内容，同名目录不再作为自己的子项出现。
    expect(find.widgetWithText(FushiListItem, 'disc1.rar'), findsOneWidget);
    expect(folderItem, findsNothing);

    // 返回：回到那次搜索的结果，而不是退到源根目录。
    await tester.tap(
      find.byKey(const ValueKey<String>('discovery_breadcrumb_up')),
    );
    await tester.pumpAndSettle();
    expect(site.searchCalls, 2);
    expect(site.browseCalls, browseBefore + 1, reason: '返回不该再 browse 一次');
    expect(folderItem, findsOneWidget);
  });

  // 10-09 所有者 / 用户：第三方游戏资源站的下载结果标「直链 · HTTP」+「外部来源」，
  // 第一次下载前弹风险说明（「不再提示」默认不勾），取消就不入队。
  testWidgets('游戏资源站结果标外部来源，下载前先过风险说明', (WidgetTester tester) async {
    final _RecursiveSearchSource site = _RecursiveSearchSource();
    service = MediaDiscoveryService(sources: <MediaDiscoverySource>[site]);
    appModel = _FakeAppModel(service);
    await pumpPage(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('discovery_source_pick_site')),
    );
    await tester.pumpAndSettle();

    final Finder row = find.widgetWithText(FushiListItem, 'disc1.rar');
    expect(row, findsOneWidget);
    expect(
      find.descendant(
        of: row,
        matching: find.byKey(const ValueKey<String>('download-method-direct')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: row,
        matching: find.byKey(
          const ValueKey<String>('download-source-external'),
        ),
      ),
      findsOneWidget,
    );

    final Finder download = find.descendant(
      of: row,
      // 下载键改走设计系统按钮（FushiIconButton + FushiIcons.download），
      // 不再是 Material IconButton + Icons.download_outlined。
      matching: find.byWidgetPredicate(
        (Widget w) => w is FushiIconButton && w.icon == FushiIcons.download,
      ),
    );
    // 取消：不入队。
    await tester.tap(download);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('download-notice-gameResource')),
      findsOneWidget,
    );
    expect(find.text(t.download_game_notice_body), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('download-notice-cancel')),
    );
    await tester.pumpAndSettle();
    expect(appModel.discoveryHost.discoveryDownloadQueue.tasks, isEmpty);

    // 勾「不再提示」+ 继续：入队，偏好落下，下次不再弹。
    await tester.tap(download);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('download-notice-dont-show')),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('download-notice-continue')),
    );
    await tester.pumpAndSettle();
    expect(appModel.gameNoticeDismissed, isTrue);
    expect(appModel.discoveryHost.discoveryDownloadQueue.tasks, hasLength(1));

    // 行内状态（与 Audiobookshelf 条目页同一个组件）：测试队列的 resolver 抛错 →
    // 任务落 failed，行内显示失败原文与就地重试；任务已结束，下载按钮重新出现。
    final DiscoveryDownloadTask task =
        appModel.discoveryHost.discoveryDownloadQueue.tasks.single;
    expect(task.status, DiscoveryDownloadStatus.failed);
    final Finder status = find.byKey(
      ValueKey<String>('discovery_item_status_site_${task.item.id}'),
    );
    expect(
      find.descendant(
        of: status,
        matching: find.byKey(
          const ValueKey<String>('discovery-inline-status-failed'),
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: status,
        matching: find.textContaining(t.manga_online_failed),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: status,
        matching: find.byKey(
          const ValueKey<String>('discovery-inline-status-retry'),
        ),
      ),
      findsOneWidget,
    );
    expect(download, findsOneWidget, reason: '已结束的任务不再挡住下载按钮');

    // 就地重试复活同一条任务（不新建行），再次失败仍留在行内。
    await tester.tap(
      find.byKey(const ValueKey<String>('discovery-inline-status-retry')),
    );
    await tester.pumpAndSettle();
    expect(appModel.discoveryHost.discoveryDownloadQueue.tasks, hasLength(1));
    expect(task.status, DiscoveryDownloadStatus.failed);
  });

  test('发现页行不再用「排队中只转圈」：直链状态全交给行内组件', () {
    final String page = compactCode(
      File(
        'lib/src/pages/implementations/media_discovery_page.dart',
      ).readAsStringSync(),
    );
    expect(page, contains('DiscoveryDownloadInlineStatus('));
    expect(
      page,
      isNot(contains(')||queue.isPending(entry)?constSizedBox(')),
      reason: '排队 / 下载中的转圈由行内状态取代，只剩 torrent 解析中才转圈',
    );
    expect(page, contains('entry.isDownloadable&&!queue.isPending(entry)?'));
  });

  // BUG-1770：整源失败不得显示成「无结果」。失败徽标原先只挂在非空列表分支上，
  // 空列表直接返回 discovery_empty，于是「请求全挂了」和「真的没东西」在界面上
  // 长得一模一样——实例是 erogame.space 的 fs/list 对匿名访问恒返回
  // object not found，点进任何目录都只看到「无结果」。
  testWidgets('唯一来源整个失败：显示不可用而不是「无结果」', (WidgetTester tester) async {
    final _FailingSource dead = _FailingSource();
    service = MediaDiscoveryService(sources: <MediaDiscoverySource>[dead]);
    appModel = _FakeAppModel(service);
    await pumpPage(tester);

    await tester.tap(
      find.byKey(const ValueKey<String>('discovery_source_pick_dead')),
    );
    await tester.pumpAndSettle();

    expect(dead.browseCalls, 1);
    expect(
      find.textContaining(t.discovery_sources_unavailable),
      findsOneWidget,
    );
    expect(find.text(t.discovery_empty), findsNothing);
  });

  // 反向：源成功了但确实没条目，仍然是「无结果」——别把上面那条修成一律报错。
  testWidgets('来源成功但结果为空：仍是「无结果」', (WidgetTester tester) async {
    final _EmptySource empty = _EmptySource();
    service = MediaDiscoveryService(sources: <MediaDiscoverySource>[empty]);
    appModel = _FakeAppModel(service);
    await pumpPage(tester);

    await tester.tap(
      find.byKey(const ValueKey<String>('discovery_source_pick_empty')),
    );
    await tester.pumpAndSettle();

    expect(empty.browseCalls, 1);
    expect(find.text(t.discovery_empty), findsOneWidget);
    expect(find.textContaining(t.discovery_sources_unavailable), findsNothing);
  });

  // 用户反馈（Discord 2026-09-25，OPDS/Bookorbit）：同系列几卷书名只在末尾差
  // 卷号，旧的两行 ellipsis 恰好把卷号切掉，「看不出是哪一卷」；副标题还原样
  // 露着 `2026-09-25T04:55:58.997Z`。断言落在渲染结果上：窄屏下书名段落
  // 没有被截断、卷号真的画出来了，日期是本地 yyyy-MM-dd 而非 ISO 原文。
  testWidgets('窄屏长书名完整换行显示卷号，ISO 时间戳收成本地日期', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 测试字体没有 CJK 字形（假名汉字宽度为 0、永不换行），用罗马字同名书名
    // 才能真的把版面撑到多行。
    const String series =
        'Zettai ni Hatarakitakunai Dungeon Master ga Damin wo Musaboru made';
    const String updated = '2026-09-25T04:55:58.997Z';
    final _FakeSource opds = _FakeSource(
      id: 'opds',
      displayName: 'Bookorbit',
      priority: 1,
      capabilities: DiscoveryCapabilities(
        kinds: <DiscoveryMediaKind>{DiscoveryMediaKind.novel},
      ),
      searchEntries: <DiscoveryEntry>[
        for (final int volume in <int>[3, 2])
          DiscoveryResourceItem(
            sourceId: 'opds',
            title: '$series $volume',
            id: 'opds-$volume',
            kind: DiscoveryMediaKind.novel,
            payloadKind: DiscoveryPayloadKind.httpFile,
            dateText: updated,
            note: '鬼影スパナ',
          ),
      ],
    );
    service = MediaDiscoveryService(sources: <MediaDiscoverySource>[opds]);
    appModel = _FakeAppModel(service);
    await pumpPage(tester, kind: DiscoveryMediaKind.novel);

    await tester.tap(
      find.byKey(const ValueKey<String>('discovery_source_pick_opds')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('discovery_search_field')),
      'Hatarakitakunai',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(opds.searchCalls, 1);

    for (final int volume in <int>[3, 2]) {
      final String text = '$series $volume';
      final RenderParagraph title = tester.renderObject<RenderParagraph>(
        find.text(text),
      );
      final double lineHeight = title.getFullHeightForCaret(
        const TextPosition(offset: 0),
      );
      // 窄屏下确实折成了多于两行——旧的 maxLines: 2 在这里必然截断。
      expect(title.size.height, greaterThan(lineHeight * 2.5));
      expect(title.didExceedMaxLines, isFalse);
      // 末尾的卷号真的排进了版面（ellipsis 截掉的字符没有 box）。
      expect(
        title.getBoxesForSelection(
          TextSelection(baseOffset: text.length - 1, extentOffset: text.length),
        ),
        isNotEmpty,
      );
    }

    final DateTime local = DateTime.parse(updated).toLocal();
    final String localDate =
        '${local.year}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
    expect(find.text('Bookorbit · $localDate · 鬼影スパナ'), findsNWidgets(2));
    expect(find.textContaining('T04:55'), findsNothing);
  });

  // 反馈 80S7Esbdec：真红小站后端是字符级模糊匹配，搜「ユリアリス」会把零散命中
  // リ / ア / ス 的条目一起返回。发现页按统一相关度判据把它们折进计数行。
  testWidgets('搜索结果里疑似不相关的条目折进计数行，点开才显示，不重新请求', (WidgetTester tester) async {
    final _FakeSource fuzzy = _FakeSource(
      id: 'fuzzy',
      displayName: 'Fuzzy',
      priority: 1,
      capabilities: DiscoveryCapabilities(
        kinds: <DiscoveryMediaKind>{DiscoveryMediaKind.game},
      ),
      searchEntries: <DiscoveryEntry>[
        for (final String title in <String>['天文時計のアリア', 'ユリアリス.7z', 'ユニオリズム'])
          DiscoveryResourceItem(
            sourceId: 'fuzzy',
            title: title,
            id: title,
            kind: DiscoveryMediaKind.game,
            payloadKind: DiscoveryPayloadKind.httpFile,
          ),
      ],
    );
    service = MediaDiscoveryService(sources: <MediaDiscoverySource>[fuzzy]);
    appModel = _FakeAppModel(service);
    await pumpPage(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('discovery_source_pick_fuzzy')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('discovery_search_field')),
      'ユリアリス',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(fuzzy.searchCalls, 1);

    expect(find.widgetWithText(FushiListItem, 'ユリアリス.7z'), findsOneWidget);
    expect(find.widgetWithText(FushiListItem, '天文時計のアリア'), findsNothing);
    expect(find.widgetWithText(FushiListItem, 'ユニオリズム'), findsNothing);
    final Finder notice = find.byKey(
      const ValueKey<String>('discovery_hidden_reveal'),
    );
    expect(notice, findsOneWidget);
    expect(
      find.textContaining(t.discovery_hidden_irrelevant_count(n: 2)),
      findsOneWidget,
    );

    await tester.tap(notice);
    await tester.pumpAndSettle();
    expect(notice, findsNothing);
    expect(find.widgetWithText(FushiListItem, '天文時計のアリア'), findsOneWidget);
    expect(find.widgetWithText(FushiListItem, 'ユニオリズム'), findsOneWidget);
    // 命中的仍排在最前。
    expect(
      tester.getTopLeft(find.widgetWithText(FushiListItem, 'ユリアリス.7z')).dy,
      lessThan(
        tester.getTopLeft(find.widgetWithText(FushiListItem, '天文時計のアリア')).dy,
      ),
    );
    expect(fuzzy.searchCalls, 1, reason: '折叠是客户端行为，不重新请求');
  });

  // 阶段 3：与视频发现页同一套交互（共享件 discovery/discovery_widgets.dart）。
  testWidgets('输入停顿 350ms 自动搜索，停顿前不发请求', (WidgetTester tester) async {
    await pumpPage(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('discovery_source_pick_search-only')),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey<String>('discovery_search_field')),
      'se',
    );
    await tester.pump(const Duration(milliseconds: 349));
    // 停顿不足又改了一次：计时从头算。
    await tester.enterText(
      find.byKey(const ValueKey<String>('discovery_search_field')),
      'search',
    );
    await tester.pump(const Duration(milliseconds: 349));
    expect(searchOnly.searchCalls, 0, reason: '防抖期内一个请求都不发');

    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();
    expect(searchOnly.searchCalls, 1);
    expect(
      find.widgetWithText(FushiListItem, 'search-only-hit'),
      findsOneWidget,
    );

    // 回车立即搜，并吃掉尚未触发的防抖（不会过 350ms 再重复打一次）。
    await tester.enterText(
      find.byKey(const ValueKey<String>('discovery_search_field')),
      'search only',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(searchOnly.searchCalls, 2);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(searchOnly.searchCalls, 2, reason: '提交后残留的防抖不得再补发一次');
  });

  testWidgets('滚到离底 600 以内自动加载下一页并接在尾部', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final _PagedSource paged = _PagedSource();
    service = MediaDiscoveryService(sources: <MediaDiscoverySource>[paged]);
    appModel = _FakeAppModel(service);
    await pumpPage(tester);

    await tester.tap(
      find.byKey(const ValueKey<String>('discovery_source_pick_paged')),
    );
    await tester.pumpAndSettle();
    expect(paged.requestedPages, <int>[1]);
    expect(find.text('paged-1-0'), findsOneWidget);

    // 拖到底（行带方式标签后整页更高，-1500 已不够进入离底 600 的范围）。
    await tester.drag(
      find.byKey(const ValueKey<String>('discovery-results-scroll')),
      const Offset(0, -5000),
    );
    await tester.pumpAndSettle();
    expect(paged.requestedPages, <int>[1, 2], reason: '不用点「加载更多」');

    await tester.scrollUntilVisible(
      find.text('paged-2-0'),
      300,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey<String>('discovery-results-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.text('paged-2-0'), findsOneWidget);
    // 第 2 页 hasMore=false：继续滚到底也不再发请求。
    await tester.drag(
      find.byKey(const ValueKey<String>('discovery-results-scroll')),
      const Offset(0, -5000),
    );
    await tester.pumpAndSettle();
    expect(paged.requestedPages, <int>[1, 2]);
  });

  // PR #1707 审查：结果列表曾挂 PageStorageKey，非追加加载（新搜索 / 换来源）后的
  // 新列表会恢复上一轮的偏移，书 / 游戏两域同路由同 key 还会互串。
  testWidgets('新一轮搜索的结果从顶部开始，不恢复上一轮列表的偏移', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final _PagedSource paged = _PagedSource();
    service = MediaDiscoveryService(sources: <MediaDiscoverySource>[paged]);
    appModel = _FakeAppModel(service);
    await pumpPage(tester);

    await tester.tap(
      find.byKey(const ValueKey<String>('discovery_source_pick_paged')),
    );
    await tester.pumpAndSettle();
    final Finder results = find.byKey(
      const ValueKey<String>('discovery-results-scroll'),
    );
    ScrollPosition position() => tester
        .state<ScrollableState>(
          find.descendant(of: results, matching: find.byType(Scrollable)).first,
        )
        .position;

    // PR #3515 起搜索行是同一滚动视图的第一行、随内容滚走：先在顶部输入关键词
    // （停顿后自动搜一轮），再把结果滚下去，最后提交新一轮搜索——输入框仍持焦，
    // 提交不需要它在视口里。
    await tester.enterText(
      find.byKey(const ValueKey<String>('discovery_search_field')),
      'paged',
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    await tester.drag(results, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(position().pixels, greaterThan(0));

    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('paged-1-0'), findsOneWidget);
    expect(position().pixels, 0);
  });

  testWidgets('部分来源失败：结果照常显示，横幅点名失败来源的展示名', (WidgetTester tester) async {
    final _FailingSource dead = _FailingSource();
    service = MediaDiscoveryService(
      sources: <MediaDiscoverySource>[searchOnly, dead],
    );
    appModel = _FakeAppModel(service);
    await pumpPage(tester);

    await tester.enterText(
      find.byKey(const ValueKey<String>('discovery_search_field')),
      'hit',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(
      find.widgetWithText(FushiListItem, 'search-only-hit'),
      findsOneWidget,
    );
    final Finder banner = find.byKey(
      const ValueKey<String>('discovery_provider_warning'),
    );
    expect(banner, findsOneWidget);
    expect(
      find.descendant(of: banner, matching: find.text('Dead')),
      findsOneWidget,
      reason: '印来源展示名，不是接线 id',
    );
    expect(
      find.descendant(of: banner, matching: find.text('dead')),
      findsNothing,
    );
  });

  testWidgets('唯一来源整个失败时可重试，重试真的重新请求', (WidgetTester tester) async {
    final _FailingSource dead = _FailingSource();
    service = MediaDiscoveryService(sources: <MediaDiscoverySource>[dead]);
    appModel = _FakeAppModel(service);
    await pumpPage(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('discovery_source_pick_dead')),
    );
    await tester.pumpAndSettle();
    expect(dead.browseCalls, 1);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('discovery_sources_unavailable')),
        matching: find.text('Dead'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey<String>('discovery_retry')));
    await tester.pumpAndSettle();
    expect(dead.browseCalls, 2);
  });

  group('Nyaa 小说源：做种排序 / 隐藏无人做种 / 隐藏疑似漫画 / 过滤三态', () {
    late FushiDatabase db;
    late PreferencesRepository prefs;
    late Directory storeDir;
    late List<Uri> requests;

    setUp(() async {
      db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      storeDir = Directory.systemTemp.createTempSync('fushi_discovery_nyaa');
      requests = <Uri>[];
      final NyaaDiscoverySource nyaa = NyaaDiscoverySource(
        id: 'nyaa',
        displayName: 'Nyaa',
        categoryByKind: const <DiscoveryMediaKind, String>{
          DiscoveryMediaKind.novel: '3_0',
        },
        client: NyaaClient(
          baseUrl: 'https://nyaa.si',
          minRequestInterval: Duration.zero,
          client: MockClient((http.Request request) async {
            requests.add(request.url);
            return http.Response(nyaaSearchHtml(_novelRows), 200);
          }),
        ),
        // 与 app_model.dart 的装配同形：每次请求现读偏好。
        qualityFilter: () =>
            NyaaQualityFilter.fromIndex(prefs.discoveryNyaaQualityFilter),
      );
      service = MediaDiscoveryService(sources: <MediaDiscoverySource>[nyaa]);
      appModel = _FakeAppModel(service)
        ..wireLocalAudioForTesting(
          prefsRepo: prefs,
          databaseDirectory: storeDir,
        );
    });

    tearDown(() async {
      // prefs 归 AppModel 处置（ProviderScope 拆除时 AppModel.dispose 会 dispose
      // 它）；这里只关库。
      await db.close();
      if (storeDir.existsSync()) storeDir.deleteSync(recursive: true);
    });

    /// 选 Nyaa 源并搜一次。
    Future<void> searchNyaa(WidgetTester tester) async {
      // 结果行带下载方式 / 外部来源标签后更高：给足高度让五条结果都在视口里
      // （列表是懒构建的，视口外的行查不到）。
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpPage(tester, kind: DiscoveryMediaKind.novel);
      await tester.tap(
        find.byKey(const ValueKey<String>('discovery_source_pick_nyaa')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey<String>('discovery_search_field')),
        // 五条 fixture 标题都含 v01：搜索词要与结果相关，否则整页会被折进
        // 「疑似不相关」（反馈 80S7Esbdec），干扰本组的做种 / 漫画过滤断言。
        'v01',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
    }

    Finder item(String title) => find.widgetWithText(FushiListItem, title);

    /// 打开「⋯」并点其中一项（做种 / 疑似漫画 / Nyaa 过滤都收在「⋯」里）。
    Future<void> pickMenuItem(WidgetTester tester, String key) async {
      await tester.tap(
        find.byKey(const ValueKey<String>('discovery_more_menu')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey<String>(key)));
      await tester.pumpAndSettle();
    }

    /// 从 Drift 重新装一份仓库读回：证明是写穿到库，不是页面局部状态。
    Future<PreferencesRepository> reloadPrefs() async {
      final PreferencesRepository fresh = PreferencesRepository(db);
      await fresh.loadFromDb();
      return fresh;
    }

    testWidgets('默认藏死种与疑似漫画、源内按做种降序、徽标来自行 class', (WidgetTester tester) async {
      // 点开计数行后五条全显示：M3E 分段结果行（形状底 leading + 徽标行）比旧
      // ListTile 高，默认 800×600 下排在最末的死种落进视口下沿外的缓存区
      // （offstage）。不能靠滚动露出——滚近底部会触发自动翻页、多发请求，正好
      // 破坏本用例「客户端过滤不重新请求」的断言；给足高度让五条同屏。
      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await searchNyaa(tester);
      expect(requests, hasLength(1));
      expect(requests.single.queryParameters['c'], '3_0');
      expect(requests.single.queryParameters['s'], 'seeders');
      expect(requests.single.queryParameters['f'], '0');

      // 三条可见：120 / 50 / 5 按做种降序（服务端给的原序是 50 在 120 前）。
      expect(item('Mushoku Tensei v01-26 [Yen Press] [Stick]'), findsOneWidget);
      expect(item('Re:ZERO v01-29 [Yen Press] [Stick]'), findsOneWidget);
      expect(item('Remake Novel v01 EPUB'), findsOneWidget);
      expect(
        tester.getTopLeft(item('Mushoku Tensei v01-26 [Yen Press] [Stick]')).dy,
        lessThan(
          tester.getTopLeft(item('Re:ZERO v01-29 [Yen Press] [Stick]')).dy,
        ),
      );
      expect(
        tester.getTopLeft(item('Re:ZERO v01-29 [Yen Press] [Stick]')).dy,
        lessThan(tester.getTopLeft(item('Remake Novel v01 EPUB')).dy),
      );
      // 两条被藏。
      expect(item('Sousou no Frieren v01-14 (Digital) (1r0n)'), findsNothing);
      expect(item('Dead Novel v01 EPUB'), findsNothing);
      // 计数行：1 条无人做种 + 1 条疑似漫画。
      final Finder notice = find.byKey(
        const ValueKey<String>('discovery_hidden_reveal'),
      );
      expect(notice, findsOneWidget);
      expect(
        find.textContaining(t.discovery_hidden_zero_seeders_count(n: 1)),
        findsOneWidget,
      );
      expect(
        find.textContaining(t.discovery_hidden_suspected_manga_count(n: 1)),
        findsOneWidget,
      );
      // 徽标：trusted 绿一枚、remake 红一枚。
      expect(
        find.byKey(const ValueKey<String>('discovery_badge_trusted')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('discovery_badge_remake')),
        findsOneWidget,
      );
      // 「⋯」里两个开关默认选中；偏好默认值也是开。
      await tester.tap(
        find.byKey(const ValueKey<String>('discovery_more_menu')),
      );
      await tester.pumpAndSettle();
      for (final String key in <String>[
        'discovery_filter_hide_zero_seeders',
        'discovery_filter_hide_suspected_manga',
      ]) {
        expect(
          tester
              .widget<FushiPopupMenuItem<VoidCallback>>(
                find.byKey(ValueKey<String>(key)),
              )
              .selected,
          isTrue,
        );
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(prefs.discoveryHideZeroSeeders, isTrue);
      expect(prefs.discoveryHideSuspectedManga, isTrue);

      // 点计数行：临时全显示，不改偏好；死种条目灰显。
      await tester.tap(notice);
      await tester.pumpAndSettle();
      expect(notice, findsNothing);
      expect(item('Sousou no Frieren v01-14 (Digital) (1r0n)'), findsOneWidget);
      expect(item('Dead Novel v01 EPUB'), findsOneWidget);
      expect(prefs.discoveryHideZeroSeeders, isTrue, reason: '点开不写偏好');
      expect(prefs.discoveryHideSuspectedManga, isTrue, reason: '点开不写偏好');
      expect(
        tester
            .widget<Opacity>(
              find.byKey(
                const ValueKey<String>(
                  'discovery_item_nyaa_https://nyaa.si/view/3',
                ),
              ),
            )
            .opacity,
        0.5,
      );
      expect(
        tester
            .widget<Opacity>(
              find.byKey(
                const ValueKey<String>(
                  'discovery_item_nyaa_https://nyaa.si/view/4',
                ),
              ),
            )
            .opacity,
        1,
      );
      // 疑似漫画条目副标题带标签。
      expect(
        find.descendant(
          of: item('Sousou no Frieren v01-14 (Digital) (1r0n)'),
          matching: find.textContaining(t.discovery_content_hint_manga),
        ),
        findsOneWidget,
      );
      expect(requests, hasLength(1), reason: '客户端过滤，不重新请求');
    });

    testWidgets('两个开关写穿偏好并即时生效，切换不重新请求', (WidgetTester tester) async {
      await searchNyaa(tester);
      const String zeroItem = 'discovery_filter_hide_zero_seeders';
      const String mangaItem = 'discovery_filter_hide_suspected_manga';

      // 关「隐藏无人做种」：死种出现（灰显），疑似漫画仍藏，计数行只剩漫画。
      await pickMenuItem(tester, zeroItem);
      expect(prefs.discoveryHideZeroSeeders, isFalse);
      expect((await reloadPrefs()).discoveryHideZeroSeeders, isFalse);
      expect(item('Dead Novel v01 EPUB'), findsOneWidget);
      expect(item('Sousou no Frieren v01-14 (Digital) (1r0n)'), findsNothing);
      expect(
        find.textContaining(t.discovery_hidden_zero_seeders_count(n: 1)),
        findsNothing,
      );
      expect(
        find.textContaining(t.discovery_hidden_suspected_manga_count(n: 1)),
        findsOneWidget,
      );

      // 关「隐藏疑似漫画」：全部可见，计数行消失。
      await pickMenuItem(tester, mangaItem);
      expect(prefs.discoveryHideSuspectedManga, isFalse);
      expect((await reloadPrefs()).discoveryHideSuspectedManga, isFalse);
      expect(item('Sousou no Frieren v01-14 (Digital) (1r0n)'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('discovery_hidden_reveal')),
        findsNothing,
      );

      // 再开回「隐藏无人做种」：死种重新藏起。
      await pickMenuItem(tester, zeroItem);
      expect(prefs.discoveryHideZeroSeeders, isTrue);
      expect(item('Dead Novel v01 EPUB'), findsNothing);

      expect(requests, hasLength(1), reason: '两个开关都是客户端过滤');
    });

    testWidgets('Nyaa 过滤三态写穿偏好、透传 f 并重新请求', (WidgetTester tester) async {
      await searchNyaa(tester);
      Future<bool> selected(int index) async {
        await tester.tap(
          find.byKey(const ValueKey<String>('discovery_more_menu')),
        );
        await tester.pumpAndSettle();
        final bool value = tester
            .widget<FushiPopupMenuItem<VoidCallback>>(
              find.byKey(ValueKey<String>('discovery_nyaa_filter_$index')),
            )
            .selected;
        // 关菜单（Esc），不选任何项。
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        return value;
      }

      expect(await selected(0), isTrue);
      expect(prefs.discoveryNyaaQualityFilter, 0);
      expect(requests.last.queryParameters['f'], '0');

      await pickMenuItem(tester, 'discovery_nyaa_filter_2');
      expect(prefs.discoveryNyaaQualityFilter, 2);
      expect((await reloadPrefs()).discoveryNyaaQualityFilter, 2);
      expect(await selected(2), isTrue);
      expect(await selected(0), isFalse);
      // 服务端参数：必须重新请求且带 f=2。
      expect(requests, hasLength(2));
      expect(requests.last.queryParameters['f'], '2');

      await pickMenuItem(tester, 'discovery_nyaa_filter_1');
      expect(prefs.discoveryNyaaQualityFilter, 1);
      expect(requests, hasLength(3));
      expect(requests.last.queryParameters['f'], '1');

      // 点已选中的档不重复请求。
      await pickMenuItem(tester, 'discovery_nyaa_filter_1');
      expect(requests, hasLength(3));
    });

    test('发现域装配：nyaa.si 源按当前偏好现读过滤三态', () {
      // 按空白归一后比：断行随格式化变，不是装配变了。
      final String source = File(
        'lib/src/restricted/full/discovery_install.dart',
      ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
      expect(
        source.contains('qualityFilter: () => NyaaQualityFilter.fromIndex('),
        isTrue,
        reason: '偏好可随时改而源实例常驻，必须按次读，不能构造时定死',
      );
      expect(source.contains('prefs.discoveryNyaaQualityFilter'), isTrue);
    });
  });
}

/// browse/search 一律失败的源（模拟站点 API 整体不可用）。
class _FailingSource extends MediaDiscoverySource {
  int browseCalls = 0;

  @override
  String get id => 'dead';

  @override
  String get displayName => 'Dead';

  @override
  int get priority => 1;

  @override
  DiscoveryCapabilities get capabilities => DiscoveryCapabilities(
    kinds: <DiscoveryMediaKind>{DiscoveryMediaKind.game},
    supportsBrowse: true,
  );

  @override
  Future<ProviderBatchResult<DiscoveryResultPage>> search(
    DiscoveryRequest request,
  ) async => throw StateError('down');

  @override
  Future<ProviderBatchResult<DiscoveryResultPage>> browse(
    DiscoveryRequest request,
  ) async {
    browseCalls++;
    throw StateError('down');
  }
}

/// 成功但零条目的源。
class _EmptySource extends MediaDiscoverySource {
  int browseCalls = 0;

  @override
  String get id => 'empty';

  @override
  String get displayName => 'Empty';

  @override
  int get priority => 1;

  @override
  DiscoveryCapabilities get capabilities => DiscoveryCapabilities(
    kinds: <DiscoveryMediaKind>{DiscoveryMediaKind.game},
    supportsBrowse: true,
  );

  @override
  Future<ProviderBatchResult<DiscoveryResultPage>> search(
    DiscoveryRequest request,
  ) async => _page();

  @override
  Future<ProviderBatchResult<DiscoveryResultPage>> browse(
    DiscoveryRequest request,
  ) async {
    browseCalls++;
    return _page();
  }

  ProviderBatchResult<DiscoveryResultPage> _page() {
    return ProviderBatchResult<DiscoveryResultPage>.success(
      <DiscoveryResultPage>[
        DiscoveryResultPage(
          entries: const <DiscoveryEntry>[],
          page: 1,
          hasMore: false,
        ),
      ],
    );
  }
}

/// 建模 AList 那类**全站递归搜索**的源：`search` 忽略位置、恒从根递归，命中集
/// 里天然包含与关键词同名的目录本身；`browse` 才按 path 返回该目录的真实子项。
class _RecursiveSearchSource extends MediaDiscoverySource {
  int searchCalls = 0;
  int browseCalls = 0;
  String? lastBrowsePath;

  @override
  String get id => 'site';

  @override
  String get displayName => 'Site';

  @override
  int get priority => 1;

  @override
  DiscoveryCapabilities get capabilities => DiscoveryCapabilities(
    kinds: <DiscoveryMediaKind>{DiscoveryMediaKind.game},
    supportsBrowse: true,
  );

  @override
  Future<ProviderBatchResult<DiscoveryResultPage>> search(
    DiscoveryRequest request,
  ) async {
    searchCalls++;
    return _page(<DiscoveryEntry>[
      DiscoveryFolder(
        sourceId: id,
        title: 'WHITE ALBUM2',
        path: '/games/WHITE ALBUM2',
      ),
    ]);
  }

  @override
  Future<ProviderBatchResult<DiscoveryResultPage>> browse(
    DiscoveryRequest request,
  ) async {
    browseCalls++;
    lastBrowsePath = request.path;
    return _page(<DiscoveryEntry>[
      DiscoveryResourceItem(
        sourceId: id,
        title: 'disc1.rar',
        id: '${request.path}/disc1.rar',
        kind: request.kind,
        payloadKind: DiscoveryPayloadKind.httpFile,
      ),
    ]);
  }

  ProviderBatchResult<DiscoveryResultPage> _page(List<DiscoveryEntry> items) {
    return ProviderBatchResult<DiscoveryResultPage>.success(
      <DiscoveryResultPage>[
        DiscoveryResultPage(entries: items, page: 1, hasMore: false),
      ],
    );
  }
}

/// 可翻页的目录型源：每页 30 条，只有第 1 页 hasMore。
class _PagedSource extends MediaDiscoverySource {
  final List<int> requestedPages = <int>[];

  @override
  String get id => 'paged';

  @override
  String get displayName => 'Paged';

  @override
  int get priority => 1;

  @override
  DiscoveryCapabilities get capabilities => DiscoveryCapabilities(
    kinds: <DiscoveryMediaKind>{DiscoveryMediaKind.game},
    supportsBrowse: true,
  );

  @override
  Future<ProviderBatchResult<DiscoveryResultPage>> search(
    DiscoveryRequest request,
  ) => browse(request);

  @override
  Future<ProviderBatchResult<DiscoveryResultPage>> browse(
    DiscoveryRequest request,
  ) async {
    requestedPages.add(request.page);
    return ProviderBatchResult<DiscoveryResultPage>.success(
      <DiscoveryResultPage>[
        DiscoveryResultPage(
          entries: <DiscoveryEntry>[
            for (int i = 0; i < 30; i++)
              DiscoveryResourceItem(
                sourceId: id,
                title: 'paged-${request.page}-$i',
                id: 'paged-${request.page}-$i',
                kind: request.kind,
                payloadKind: DiscoveryPayloadKind.httpFile,
              ),
          ],
          page: request.page,
          hasMore: request.page < 2,
        ),
      ],
    );
  }
}
