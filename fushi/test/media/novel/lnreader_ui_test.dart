import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/media/manga/extension_catalog_controls.dart';
import 'package:fushi/src/media/manga/extension_management_tile.dart';
import 'package:fushi/src/media/manga/cookie/manga_cookie_jar.dart';
import 'package:fushi/src/media/novel/online/lnreader_cloudflare.dart';
import 'package:fushi/src/media/novel/online/lnreader_cloudflare_action.dart';
import 'package:fushi/src/media/novel/online/lnreader_extensions_section.dart';
import 'package:fushi/src/media/novel/online/lnreader_installed_sources_section.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_state_store.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_novel_detail_page.dart';
import 'package:fushi/src/media/novel/online/lnreader_source_browse_page.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_book_descriptor.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_installed.dart';
import 'package:fushi/src/media/online/host/online_extensions_section.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';

import 'fake_lnreader_runtime.dart';
import 'lnreader_test_store.dart';

/// 小说源三段与浏览页的真渲染：行用的是和漫画 / 视频同一个
/// [MangaExtensionManagementTile]、仓库不内置（旧内置仓库迁移成普通可删行、全新
/// 安装是空态引导）、开关真写穿、浏览按模式分派。
/// 导入页接线（book 域才挂、过合规门）由 `ios_store_compliance_guard_test` 守。
void main() {
  late Directory root;
  late FakeLnReaderRuntime runtime;
  late LnReaderManager manager;
  late FushiDatabase db;
  late LnReaderStateStore store;

  const String builtin = 'https://builtin.example/plugins.min.json';

  LnReaderRepoPlugin repoPlugin(
    String id,
    String lang, {
    String version = '1.0.0',
  }) => LnReaderRepoPlugin(
    id: id,
    name: id,
    site: 'https://$id.example/',
    lang: lang,
    version: version,
    url: 'https://$id.example/p.js',
    iconUrl: '',
    storeUrl: builtin,
  );

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    root = await Directory.systemTemp.createTemp('lnreader_ui_test');
    runtime = FakeLnReaderRuntime(
      items: const <LnReaderNovelItem>[
        LnReaderNovelItem(name: 'Novel A', path: '/a'),
        LnReaderNovelItem(name: 'Novel B', path: '/b'),
      ],
    );
    // 预置一个已装插件（表 + 源码文件），其余目录由 debugSetAvailable 给。仓库表里
    // 是导入时由旧内置仓库迁移来的那条普通记录（migrateLegacyBuiltinLnReaderStore）。
    (:db, :store) = newLnReaderTestStore();
    await seedLnReaderState(
      db,
      stores: const <LnReaderStore>[
        LnReaderStore(indexUrl: builtin, name: 'LNReader'),
      ],
      plugins: <LnReaderInstalledPlugin>[
        testInstalledLnReaderPlugin(
          'syosetu',
          name: 'Syosetu',
          site: 'https://syosetu.example/',
          storeUrl: builtin,
        ),
      ],
    );
    manager = LnReaderManager(
      rootDirectory: root,
      runtime: runtime,
      httpClientFactory: HttpClient.new,
      store: store,
      ensureImported: lnReaderAlreadyImported,
    );
    await manager.initialise();
    await manager.pluginFile('syosetu').create(recursive: true);
    manager.debugSetAvailable(<LnReaderRepoPlugin>[
      repoPlugin('syosetu', '日本語', version: '1.2.0'),
      repoPlugin('kakuyomu', '日本語'),
      repoPlugin('royalroad', 'English'),
    ]);
  });

  tearDown(() async {
    manager.dispose();
    await db.close();
    await root.delete(recursive: true);
  });

  Future<void> pump(WidgetTester tester, Widget child) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: ThemeData.light(useMaterial3: true),
          home: child,
        ),
      ),
    );
    await tester.pump();
  }

  /// 等真实 IO（插件源码读盘 → 假运行时）落定。页面的续体排在 FakeAsync 区，
  /// 只有 pump 才冲洗；真实 IO 只在 runAsync 里推进——所以两者交替，条件达成即
  /// 返回，5 秒兜底失败。
  Future<void> untilCalled(WidgetTester tester, String call) async {
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!runtime.calls.contains(call)) {
      if (DateTime.now().isAfter(deadline)) {
        fail('runtime never received $call (got ${runtime.calls})');
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    // 结果回来后的 setState 再出一帧。
    await tester.pump();
    await tester.pump();
  }

  Future<void> pumpSlivers(WidgetTester tester, List<Widget> slivers) =>
      pump(tester, Scaffold(body: CustomScrollView(slivers: slivers)));

  testWidgets('仓库段：迁移来的旧内置仓库是普通仓库，可编辑 / 删除', (WidgetTester tester) async {
    await pumpSlivers(tester, <Widget>[
      LnReaderExtensionsSection(
        manager: manager,
        showStores: true,
        showCatalog: false,
      ),
    ]);
    expect(manager.stores.map((LnReaderStore s) => s.indexUrl), <String>[
      builtin,
    ], reason: '装过来自旧内置仓库的插件 → 迁移成一条普通仓库记录');
    expect(find.byTooltip(t.mihon_store_remove), findsOneWidget);
    expect(find.byTooltip(t.mihon_store_edit), findsOneWidget);
    expect(find.text(t.novel_store_empty), findsNothing);
    // 「添加仓库」是仓库页顶部的主操作按钮。
    expect(find.text(t.mihon_store_add), findsOneWidget);
    expect(find.byType(MangaExtensionManagementTile), findsNothing);
  });

  testWidgets('仓库段：全新安装没有任何仓库，空态说明不内置并给出添加入口', (WidgetTester tester) async {
    // 放在 setUp 的临时根下，随 tearDown 一起删。
    final ({FushiDatabase db, LnReaderStateStore store}) fresh =
        newLnReaderTestStore();
    addTearDown(fresh.db.close);
    final LnReaderManager empty = LnReaderManager(
      rootDirectory: Directory('${root.path}/fresh'),
      store: fresh.store,
      runtime: runtime,
      httpClientFactory: HttpClient.new,
      ensureImported: lnReaderAlreadyImported,
    );
    addTearDown(empty.dispose);
    await tester.runAsync(empty.initialise);
    expect(empty.stores, isEmpty);
    await pumpSlivers(tester, <Widget>[
      LnReaderExtensionsSection(
        manager: empty,
        showStores: true,
        showCatalog: false,
      ),
    ]);
    expect(find.text(t.novel_store_empty), findsOneWidget);
    // 添加入口就在上面的地址栏旁，空态不再重复摆一个。
    expect(find.text(t.mihon_store_add), findsOneWidget);
  });

  /// 旧状态导入（m2/lnreader_import）读旧文件失败的 manager：[blocker] 在就失败。
  /// 删掉它之后同一个 manager 的下一次 initialise 就导入成功（空的新库）。
  Future<(LnReaderManager, File)> unreadableManager() async {
    final File blocker = File('${root.path}/blocked');
    await blocker.writeAsString('state.json unreadable');
    final ({FushiDatabase db, LnReaderStateStore store}) fresh =
        newLnReaderTestStore();
    addTearDown(fresh.db.close);
    final LnReaderManager broken = LnReaderManager(
      rootDirectory: Directory('${root.path}/broken'),
      store: fresh.store,
      runtime: runtime,
      httpClientFactory: HttpClient.new,
      ensureImported: () async {
        if (await blocker.exists()) {
          throw FileSystemException('Access is denied', blocker.path);
        }
      },
    );
    return (broken, blocker);
  }

  /// 交替推进真实 IO 与帧，直到 [done]；5 秒兜底失败。
  Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!done()) {
      if (DateTime.now().isAfter(deadline)) fail('condition never met');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pump();
  }

  Finder stateFailed() =>
      find.byKey(const ValueKey<String>('online-host-load-failed'));

  testWidgets('旧状态导入失败：已装源段说「读取失败」而不是「还没有小说源」，重试能恢复', (
    WidgetTester tester,
  ) async {
    final (LnReaderManager broken, File blocker) = (await tester.runAsync(
      unreadableManager,
    ))!;
    addTearDown(broken.dispose);
    await tester.runAsync(broken.initialise);
    expect(broken.loadError, isNotNull);

    await pumpSlivers(tester, <Widget>[
      LnReaderInstalledSourcesSection(
        manager: broken,
        onOpenSource: (LnReaderInstalledPlugin _) {},
      ),
    ]);
    // initState 里的 initialise 再失败一次、落定后骨架让位。
    await pumpUntil(tester, () => stateFailed().evaluate().isNotEmpty);
    // 修复前：这里画「还没有小说源」，引用户去重新安装，而安装必然被拒。
    expect(find.textContaining(t.novel_online_sources_empty), findsNothing);
    expect(find.text(t.novel_sources_state_load_failed), findsOneWidget);

    // 恢复后点「重试」：重跑导入成功，错误态让位给真实（这里是全新）状态。
    await tester.runAsync(blocker.delete);
    await tester.tap(find.text(t.retry));
    await pumpUntil(tester, () => broken.loadError == null);
    await tester.pump();
    expect(stateFailed(), findsNothing);
    expect(find.textContaining(t.novel_online_sources_empty), findsOneWidget);
  });

  testWidgets('旧状态导入失败：仓库段说「读取失败」而不是「还没有仓库」，同屏的扩展目录不重复', (
    WidgetTester tester,
  ) async {
    final (LnReaderManager broken, File _) = (await tester.runAsync(
      unreadableManager,
    ))!;
    addTearDown(broken.dispose);
    await tester.runAsync(broken.initialise);
    await pumpSlivers(tester, <Widget>[
      LnReaderExtensionsSection(
        manager: broken,
        showStores: true,
        showCatalog: true,
      ),
    ]);
    await pumpUntil(tester, () => stateFailed().evaluate().isNotEmpty);
    // 修复前：画「还没有仓库」+ 添加入口，添加必然被拒。
    expect(find.text(t.novel_store_empty), findsNothing);
    expect(stateFailed(), findsOneWidget);
  });

  testWidgets('旧状态导入失败：只显示扩展目录时也给错误态', (WidgetTester tester) async {
    final (LnReaderManager broken, File _) = (await tester.runAsync(
      unreadableManager,
    ))!;
    addTearDown(broken.dispose);
    await tester.runAsync(broken.initialise);
    await pumpSlivers(tester, <Widget>[
      LnReaderExtensionsSection(
        manager: broken,
        showStores: false,
        showCatalog: true,
      ),
    ]);
    await pumpUntil(tester, () => stateFailed().evaluate().isNotEmpty);
    expect(find.text(t.novel_sources_state_load_failed), findsOneWidget);
  });

  testWidgets('扩展段：共享扩展行 + 无下载量时按名字排 + 有更新显示版本跳变 + 语言筛选生效', (
    WidgetTester tester,
  ) async {
    await pumpSlivers(tester, <Widget>[
      LnReaderExtensionsSection(
        manager: manager,
        showStores: false,
        showCatalog: true,
      ),
    ]);
    final Finder tiles = find.byType(MangaExtensionManagementTile);
    expect(tiles, findsNWidgets(3));
    expect(
      tester
          .widgetList<MangaExtensionManagementTile>(tiles)
          .map((MangaExtensionManagementTile tile) => tile.title)
          .toList(),
      <String>['syosetu', 'kakuyomu', 'royalroad'],
      reason: '可更新的单独一组排最前；其余组内按下载量排，没有数据的同档按名字排。',
    );
    expect(
      find.textContaining(
        t.mihon_extension_download_count_unknown,
        findRichText: true,
      ),
      findsNWidgets(2),
      reason: '可更新的那行副标题让给版本跳变，下载量点行展开看',
    );
    // M3E：可更新的行副标题写版本跳变。
    expect(
      find.textContaining('1.0.0 → 1.2.0', findRichText: true),
      findsOneWidget,
    );
    // 站点收在行的展开说明里：点行才出。
    expect(
      find.textContaining('syosetu.example', findRichText: true),
      findsNothing,
    );
    await tester.tap(find.text('syosetu'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('syosetu.example', findRichText: true),
      findsOneWidget,
    );
    expect(find.text(t.mihon_extension_update), findsOneWidget);
    expect(find.text(t.mihon_extension_install), findsNWidgets(2));

    // 语言筛选是下拉胶囊（`novel_extension_language_filter`），菜单项 key
    // `novel_extension_language_<lang>`。
    final Finder languageFilter = find.byKey(
      const ValueKey<String>('novel_extension_language_filter'),
    );
    await tester.ensureVisible(languageFilter);
    await tester.pumpAndSettle();
    await tester.tap(languageFilter);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('novel_extension_language_english')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MangaExtensionManagementTile), findsOneWidget);
    expect(find.text('royalroad'), findsOneWidget);
  });

  testWidgets('扩展段：与漫画 / 视频同形态——按仓库分组可折叠，一键更新在「可更新」标题上', (
    WidgetTester tester,
  ) async {
    manager.debugSetAvailable(<LnReaderRepoPlugin>[
      for (int i = 0; i <= kExtensionStoreAutoCollapseThreshold; i++)
        repoPlugin('plugin$i', '日本語'),
      repoPlugin('syosetu', '日本語', version: '1.2.0'),
    ]);
    await pumpSlivers(tester, <Widget>[
      LnReaderExtensionsSection(
        manager: manager,
        showStores: false,
        showCatalog: true,
      ),
    ]);
    final Finder header = find.byKey(
      const ValueKey<String>('novel-store-group-$builtin'),
    );
    expect(header, findsOneWidget);
    // 超过阈值的仓库默认收起：只剩表头，组内插件行一条都不建。
    expect(
      find.byWidgetPredicate(
        (Widget w) =>
            w is MangaExtensionManagementTile && w.title.startsWith('plugin'),
      ),
      findsNothing,
    );
    await tester.tap(header);
    await tester.pumpAndSettle();
    expect(find.text('plugin0'), findsOneWidget);

    expect(
      find.byKey(const ValueKey<String>('novel_extension_update_all')),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (Widget w) =>
            w is FushiIconButton && w.label == t.mihon_extension_update_all,
      ),
      findsNothing,
      reason: '一键更新与漫画 / 视频一样挂在「可更新」标题上，不在顶部动作行',
    );
  });

  testWidgets('扩展段：下载量排行 + 行内下载量 + 最低下载量筛选 + 一键更新先确认', (
    WidgetTester tester,
  ) async {
    LnReaderRepoPlugin counted(String id, int? downloads) =>
        repoPlugin(id, 'English').withDownloadCount(downloads);
    manager.debugSetAvailable(<LnReaderRepoPlugin>[
      counted('cold', 3),
      counted('unknown', null),
      counted('hot', 1500),
      counted('warm', 80),
      repoPlugin('syosetu', '日本語', version: '1.2.0').withDownloadCount(60),
    ]);
    await pumpSlivers(tester, <Widget>[
      LnReaderExtensionsSection(
        manager: manager,
        showStores: false,
        showCatalog: true,
      ),
    ]);
    List<String> titles() => tester
        .widgetList<MangaExtensionManagementTile>(
          find.byType(MangaExtensionManagementTile),
        )
        .map((MangaExtensionManagementTile tile) => tile.title)
        .toList();
    expect(titles(), <String>['syosetu', 'hot', 'warm', 'cold', 'unknown']);
    expect(
      find.textContaining(
        t.mihon_extension_download_count(count: '1.5k'),
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        t.mihon_extension_download_count_unknown,
        findRichText: true,
      ),
      findsOneWidget,
    );

    // 与漫画 / 视频同一个动作行：下载量门槛 + 批量安装 + 一键更新。
    // 下载量门槛是下拉胶囊（key `novel_extension_min_downloads`，菜单项 key
    // `novel_extension_min_downloads_<档位>`）：先开菜单再点 50 档。
    final Finder minDownloads = find.byKey(
      const ValueKey<String>('novel_extension_min_downloads'),
    );
    expect(minDownloads, findsOneWidget);
    await tester.ensureVisible(minDownloads);
    await tester.pumpAndSettle();
    await tester.tap(minDownloads);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('novel_extension_min_downloads_50')),
    );
    await tester.pumpAndSettle();
    expect(titles(), <String>[
      'syosetu',
      'hot',
      'warm',
    ], reason: '设了门槛时没有数据的一律排除');

    await tester.tap(
      find.byKey(const ValueKey<String>('novel_extension_update_all')),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(t.mihon_extension_update_all_confirm(count: 1)),
      findsOneWidget,
      reason: '一键更新与漫画 / 视频一样先弹确认框，不再直接开装',
    );
    await tester.tap(find.text(t.dialog_cancel));
    await tester.pumpAndSettle();
    expect(runtime.calls, isEmpty);
  });

  test('buildExtensionCatalogRows（小说插件目录）：按仓库表顺序分组，孤儿仓库兜底，收起只留表头', () {
    const String other = 'https://other.example/plugins.min.json';
    const String orphan = 'https://gone.example/plugins.min.json';
    LnReaderRepoPlugin at(String id, String store) => LnReaderRepoPlugin(
      id: id,
      name: id,
      site: 'https://$id.example/',
      lang: 'English',
      version: '1.0.0',
      url: 'https://$id.example/p.js',
      iconUrl: '',
      storeUrl: store,
    );
    final List<ExtensionCatalogListRow<LnReaderRepoPlugin>> rows =
        buildExtensionCatalogRows<LnReaderRepoPlugin>(
          stores: const <ExtensionStoreEntry>[
            ExtensionStoreEntry(indexUrl: other, name: 'Other'),
            ExtensionStoreEntry(indexUrl: builtin, name: 'Builtin'),
          ],
          entries: <ExtensionCatalogEntry<LnReaderRepoPlugin>>[
            for (final LnReaderRepoPlugin plugin in <LnReaderRepoPlugin>[
              at('a', builtin),
              at('b', orphan),
              at('c', other),
              at('d', builtin),
            ])
              lnReaderCatalogEntry(plugin),
          ],
          expanded: (String indexUrl, int count) => indexUrl != other,
        );
    expect(
      rows
          .map(
            (ExtensionCatalogListRow<LnReaderRepoPlugin> row) => switch (row) {
              ExtensionCatalogHeaderRow<LnReaderRepoPlugin>(
                :final String label,
                :final int count,
                :final bool expanded,
              ) =>
                'H:$label:$count:$expanded',
              ExtensionCatalogUpdatesRow<LnReaderRepoPlugin>(
                :final int count,
              ) =>
                'U:$count',
              ExtensionCatalogEntryRow<LnReaderRepoPlugin>(
                :final ExtensionCatalogEntry<LnReaderRepoPlugin> entry,
              ) =>
                entry.id,
            },
          )
          .toList(),
      <String>[
        'H:Other:1:false',
        'H:Builtin:2:true',
        'a',
        'd',
        'H:$orphan:1:true',
        'b',
      ],
    );
  });

  testWidgets('在线源段：开关真写穿，点行进源，停用的行不可点', (WidgetTester tester) async {
    final List<String> opened = <String>[];
    await pumpSlivers(tester, <Widget>[
      LnReaderInstalledSourcesSection(
        manager: manager,
        onOpenSource: (LnReaderInstalledPlugin plugin) => opened.add(plugin.id),
      ),
    ]);
    expect(find.text('Syosetu'), findsOneWidget);
    await tester.tap(find.text('Syosetu'));
    expect(opened, <String>['syosetu']);

    await tester.runAsync(() async {
      await manager.setExtensionEnabled(manager.installed.single, false);
    });
    await tester.pump();
    expect(
      (await tester.runAsync(() => store.plugin('syosetu')))!.enabled,
      isFalse,
    );
    await tester.tap(find.text('Syosetu'));
    expect(opened, <String>['syosetu'], reason: '停用的源不能进浏览页。');
  });

  testWidgets('浏览页：热门进页即拉，切最新 / 提交搜索各走各的调用面', (WidgetTester tester) async {
    await pump(
      tester,
      LnReaderSourceBrowsePage(
        manager: manager,
        plugin: manager.installed.single,
      ),
    );
    await untilCalled(tester, 'popular:1:false');
    expect(find.text('Novel A'), findsOneWidget);
    expect(runtime.calls.first, 'popular:1:false');
    expect(
      runtime.popularFilters.first,
      isNull,
      reason: '用户没动筛选时不传，宿主会补插件自带的默认值。',
    );

    await tester.tap(find.text(t.mihon_source_latest));
    await untilCalled(tester, 'popular:1:true');

    await tester.enterText(
      find.byKey(const ValueKey<String>('novel_browse_search_field')),
      '異世界',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await untilCalled(tester, 'search:異世界:1');
  });

  testWidgets('下载范围对话框：行内默认只选该章，仍可改成全部', (WidgetTester tester) async {
    const List<LnReaderChapter> chapters = <LnReaderChapter>[
      LnReaderChapter(name: '一', path: '/1'),
      LnReaderChapter(name: '二', path: '/2'),
      LnReaderChapter(name: '三', path: '/3'),
    ];
    RangeValues? result;
    await pump(
      tester,
      Builder(
        builder: (BuildContext context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              result = await showDialog<RangeValues>(
                context: context,
                builder: (_) => const LnReaderChapterRangeDialog(
                  chapters: chapters,
                  initialChapter: 1,
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(
      find.text(t.novel_download_range_hint(from: 2, to: 2, count: 1)),
      findsOneWidget,
    );
    await tester.tap(find.text(t.novel_download_range_all));
    await tester.pump();
    expect(
      find.text(t.novel_download_range_hint(from: 1, to: 3, count: 3)),
      findsOneWidget,
    );
    await tester.tap(find.text(t.novel_download_start));
    await tester.pumpAndSettle();
    expect(result, const RangeValues(0, 2));
  });

  test('连载状态：标准值本地化、Unknown 不显示、非标准值原样', () {
    expect(lnReaderStatusLabel(null), isNull);
    expect(lnReaderStatusLabel('Unknown'), isNull);
    expect(lnReaderStatusLabel('Ongoing'), t.novel_status_ongoing);
    expect(lnReaderStatusLabel('On Hiatus'), t.novel_status_on_hiatus);
    expect(
      lnReaderStatusLabel('Publishing Finished'),
      t.novel_status_publishing_finished,
    );
    expect(lnReaderStatusLabel('連載中（毎週更新）'), '連載中（毎週更新）');
  });

  LnReaderCloudflare newCloudflare() =>
      LnReaderCloudflare(MangaCookieJar(File('${root.path}/cookies.json')));

  LnReaderCloudflareChallenge challenge() => LnReaderCloudflareChallenge(
    url: Uri.parse('https://syosetu.example/rank'),
  );

  const ValueKey<String> verifyKey = ValueKey<String>(
    'novel_source_cloudflare_verify_syosetu',
  );

  testWidgets('浏览页：被 Cloudflare 拦下回空列表时给出「站点验证」，未拦时不占位', (
    WidgetTester tester,
  ) async {
    runtime.items = const <LnReaderNovelItem>[];
    final LnReaderCloudflare cloudflare = newCloudflare();
    final LnReaderManager guarded = LnReaderManager(
      rootDirectory: root,
      runtime: runtime,
      httpClientFactory: HttpClient.new,
      store: store,
      ensureImported: lnReaderAlreadyImported,
      cloudflare: cloudflare,
    );
    addTearDown(guarded.dispose);
    // 真实文件 IO 在 FakeAsync 区里永远不完成，必须出区跑。
    await tester.runAsync(guarded.initialise);
    await pump(
      tester,
      LnReaderSourceBrowsePage(
        manager: guarded,
        plugin: guarded.installed.single,
      ),
    );
    await untilCalled(tester, 'popular:1:false');
    expect(find.text(t.novel_source_no_results), findsOneWidget);
    expect(find.byKey(verifyKey), findsNothing);

    // 桥在这次调用里撞上挑战（fetchText 吞掉 403，插件只回空列表）。
    cloudflare.record('syosetu', challenge());
    await tester.tap(find.text(t.mihon_source_latest));
    await untilCalled(tester, 'popular:1:true');
    expect(find.byKey(verifyKey), findsOneWidget);
  });

  testWidgets('站点验证：同 UA 打开被拦地址，解开后挑战作废并重新加载', (WidgetTester tester) async {
    final LnReaderCloudflare cloudflare = newCloudflare()
      ..record('syosetu', challenge());
    LnReaderCloudflareChallenge? opened;
    int reloads = 0;
    await pump(
      tester,
      Scaffold(
        body: LnReaderCloudflareAction(
          cloudflare: cloudflare,
          pluginId: 'syosetu',
          onVerified: () => reloads++,
          pageBuilder: (LnReaderCloudflareChallenge challenge) {
            opened = challenge;
            return Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('solved'),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.byKey(verifyKey));
    await tester.pumpAndSettle();
    expect(opened?.url.toString(), 'https://syosetu.example/rank');
    await tester.tap(find.text('solved'));
    await tester.pumpAndSettle();
    expect(reloads, 1);
    expect(cloudflare.challengeFor('syosetu'), isNull);
  });
}
