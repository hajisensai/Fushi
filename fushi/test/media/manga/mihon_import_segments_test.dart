import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_store_client.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extensions_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_installed_sources_section.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/pages/implementations/browse_online_sources_view.dart';
import 'package:fushi/src/pages/implementations/media_library_shell.dart';
import 'package:fushi/src/media/online/host/online_installed_sources_section.dart';
import 'package:fushi/src/media/online/installed_online_source_row.dart';
import 'package:fushi/src/utils/components/fushi_sliver_reorderable_list.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_core/fushi_core.dart';

/// 在线来源面（2026-09-27 起住在「浏览」模块）的两块共享部件：
///
/// 1. [MihonExtensionsPage] 的 `sections`：「仓库」段只有仓库卡与仓库动作，
///    「扩展」段只有扩展目录与导入 APK，空集渲染空 sliver 且不抛；
/// 2. [MihonInstalledSourcesSection]：源行真渲染、搜索真过滤、开关真写穿 DB、
///    点行走 `onOpenSource`。
///
/// 宿主（`BrowseOnlineSourcesView` / `MangaOnlineSourcesView`）都从 `appProvider`
/// 拿整个 `AppModel`，挂起来测的是环境不是接线，接线由源码守卫
/// `test/pages/import_page_unification_guard_test.dart` 守。
void main() {
  late Directory root;
  late FushiDatabase database;
  late MihonManager manager;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    root = await Directory.systemTemp.createTemp('fushi-import-segments-');
    database = FushiDatabase.forTesting(NativeDatabase.memory());
    await database.upsertMangaExtensionStore(
      MangaExtensionStoresCompanion.insert(
        indexUrl: 'https://repo.example/index.json',
        name: 'Fixture repository',
        format: MihonStoreFormat.currentJson.name,
        signingKey: const Value<String?>('aabb'),
      ),
    );
    manager = MihonManager(
      database: database,
      rootDirectory: root,
      runtime: _PageRuntime(),
    );
    await manager.ensureLocalReady();
    manager.available = <MihonAvailableExtension>[
      _extension(
        name: 'Fixture Extension',
        packageName: 'org.example.fixture',
        sourceName: 'Fixture source',
      ),
    ];
  });

  tearDown(() async {
    manager.dispose();
    await database.close();
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<void> pumpSlivers(
    WidgetTester tester,
    List<Widget> slivers, {
    Size size = const Size(1400, 900),
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: ThemeData.light(useMaterial3: true),
          home: Scaffold(body: CustomScrollView(slivers: slivers)),
        ),
      ),
    );
    await tester.pump();
  }

  group('MihonExtensionsPage.sections', () {
    testWidgets('「仓库」段：仓库卡 + 刷新 / 添加仓库，没有扩展目录与导入 APK', (
      WidgetTester tester,
    ) async {
      await pumpSlivers(tester, <Widget>[
        MihonExtensionsPage(
          manager: manager,
          embedded: true,
          sections: const <MihonExtensionsSection>[
            MihonExtensionsSection.stores,
          ],
        ),
      ]);
      // 仓库卡：名字 + 改地址 / 删除按钮。
      expect(find.text('Fixture repository'), findsOneWidget);
      expect(find.byTooltip(t.mihon_store_remove), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('mihon_extension_refresh')),
        findsOneWidget,
      );
      expect(find.text(t.mihon_store_add), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('mihon_store_url_field')),
        findsOneWidget,
        reason: '地址栏就地添加，不再弹对话框',
      );
      // 扩展目录及其动作一个都不在这一段。
      expect(find.text('Fixture Extension'), findsNothing);
      expect(find.byTooltip(t.mihon_extension_import), findsNothing);
      expect(find.text(t.mihon_extension_bulk_install), findsNothing);
      expect(tester.takeException(), null);
    });

    testWidgets('「扩展」段：扩展目录 + 导入 APK，没有刷新、仓库卡与添加仓库', (
      WidgetTester tester,
    ) async {
      await pumpSlivers(tester, <Widget>[
        MihonExtensionsPage(
          manager: manager,
          embedded: true,
          sections: const <MihonExtensionsSection>[
            MihonExtensionsSection.catalog,
          ],
        ),
      ]);
      expect(find.text('Fixture Extension'), findsOneWidget);
      expect(find.byTooltip(t.mihon_extension_import), findsOneWidget);
      expect(
        find.byTooltip(t.mihon_store_refresh),
        findsNothing,
        reason: '刷新只在「仓库」一节',
      );
      expect(
        find.byKey(
          const ValueKey<String>(
            'mihon_extension_bulk_install_https://repo.example/index.json',
          ),
        ),
        findsOneWidget,
        reason: '批量安装挂在仓库标题上，按仓库装',
      );
      // 仓库卡不在这一段（分组表头仍会显示仓库名，所以锚在删除按钮上）。
      expect(find.byTooltip(t.mihon_store_remove), findsNothing);
      expect(find.text(t.mihon_store_add), findsNothing);
      expect(tester.takeException(), null);
    });

    testWidgets('「扩展」段带 onOpenStores：工具行尾有「扩展仓库」，点了走回调', (
      WidgetTester tester,
    ) async {
      int opened = 0;
      await pumpSlivers(tester, <Widget>[
        MihonExtensionsPage(
          manager: manager,
          embedded: true,
          onOpenStores: () => opened++,
          sections: const <MihonExtensionsSection>[
            MihonExtensionsSection.catalog,
          ],
        ),
      ]);
      final Finder button = find.byKey(
        const ValueKey<String>('mihon_extension_open_stores'),
      );
      expect(button, findsOneWidget);
      expect(find.byTooltip(t.online_sources_stores_manage), findsOneWidget);
      await tester.tap(button);
      await tester.pump();
      expect(opened, 1);
      expect(tester.takeException(), null);
    });

    testWidgets('没传 onOpenStores 时目录里不画「扩展仓库」按钮', (WidgetTester tester) async {
      await pumpSlivers(tester, <Widget>[
        MihonExtensionsPage(
          manager: manager,
          embedded: true,
          sections: const <MihonExtensionsSection>[
            MihonExtensionsSection.catalog,
          ],
        ),
      ]);
      expect(
        find.byKey(const ValueKey<String>('mihon_extension_open_stores')),
        findsNothing,
      );
    });

    testWidgets('空 sections 渲染空 sliver：兄弟节仍在、不抛', (WidgetTester tester) async {
      await pumpSlivers(tester, <Widget>[
        const SliverToBoxAdapter(child: Text('outer-section-above')),
        MihonExtensionsPage(
          manager: manager,
          embedded: true,
          sections: const <MihonExtensionsSection>[],
        ),
        const SliverToBoxAdapter(child: Text('outer-section-below')),
      ]);
      expect(find.text('outer-section-above'), findsOneWidget);
      expect(find.text('outer-section-below'), findsOneWidget);
      expect(find.text('Fixture repository'), findsNothing);
      expect(find.text('Fixture Extension'), findsNothing);
      expect(find.byTooltip(t.mihon_store_refresh), findsNothing);
      expect(tester.takeException(), null);
    });

    testWidgets('默认 sections 与旧内嵌形态相同：两节都在、三动作齐全', (WidgetTester tester) async {
      await pumpSlivers(tester, <Widget>[
        MihonExtensionsPage(manager: manager, embedded: true),
      ]);
      expect(find.text('Fixture repository'), findsWidgets);
      expect(find.text('Fixture Extension'), findsOneWidget);
      expect(find.byTooltip(t.mihon_store_refresh), findsWidgets);
      expect(find.byTooltip(t.mihon_extension_import), findsOneWidget);
      expect(find.text(t.mihon_store_add), findsOneWidget);
    });
  });

  group('来源空态去扩展', () {
    testWidgets('没有扩展源：空态给「浏览扩展」按钮，点了走 onBrowseExtensions', (
      WidgetTester tester,
    ) async {
      int browsed = 0;
      await pumpSlivers(tester, <Widget>[
        MihonInstalledSourcesSection(
          manager: manager,
          emptyLabel: t.video_online_sources_empty,
          onBrowseExtensions: () => browsed++,
        ),
      ]);
      expect(find.text(t.online_sources_empty_title), findsOneWidget);
      expect(find.text(t.video_online_sources_empty), findsOneWidget);
      final Finder button = find.byKey(
        const ValueKey<String>('mihon_sources_browse_extensions'),
      );
      expect(button, findsOneWidget);
      await tester.tap(button);
      await tester.pump();
      expect(browsed, 1);
      expect(tester.takeException(), null);
    });

    testWidgets('库页壳里 openOnlineSourceExtensions 就地切到「扩展」视图，不 push', (
      WidgetTester tester,
    ) async {
      final List<MediaLibraryViewKind> selected = <MediaLibraryViewKind>[];
      await tester.pumpWidget(
        MaterialApp(
          home: MediaLibraryShellScope(
            kinds: const <MediaLibraryViewKind>{
              MediaLibraryViewKind.onlineSources,
              MediaLibraryViewKind.extensions,
            },
            select: selected.add,
            child: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () =>
                    openOnlineSourceExtensions(context, OnlineSourceKind.anime),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pump();
      expect(selected, <MediaLibraryViewKind>[MediaLibraryViewKind.extensions]);
      expect(find.byType(BrowseSubPage), findsNothing);
    });
  });

  /// 打开「状态」下拉选一项。
  Future<void> pickStatus(WidgetTester tester, String value) async {
    await tester.tap(
      find.byKey(const ValueKey<String>('online_sources_filter_status')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey<String>('online_sources_filter_$value')),
    );
    await tester.pumpAndSettle();
  }

  group('MihonInstalledSourcesSection', () {
    setUp(() async {
      await database.replaceMangaOnlineSources(
        'org.example.fixture',
        <MangaOnlineSourcesCompanion>[
          MangaOnlineSourcesCompanion.insert(
            extensionPackage: 'org.example.fixture',
            sourceId: '1',
            name: 'Alpha source',
            language: 'ja',
            sortOrder: const Value<int>(0),
          ),
          MangaOnlineSourcesCompanion.insert(
            extensionPackage: 'org.example.fixture',
            sourceId: '2',
            name: 'Beta source',
            language: 'en',
            sortOrder: const Value<int>(1),
          ),
        ],
      );
      await manager.reload();
    });

    testWidgets('源行真渲染、搜索真过滤、开关真写穿 DB', (WidgetTester tester) async {
      await pumpSlivers(tester, <Widget>[
        const SliverToBoxAdapter(child: Text('leading-row')),
        MihonInstalledSourcesSection(
          manager: manager,
          builtins: <BuiltinOnlineSource>[
            BuiltinOnlineSource(
              name: 'builtin-row',
              language: 'ja',
              enabled: true,
              builder: (BuildContext context, InstalledRowPlace place) =>
                  Text('builtin-row ${place.index}/${place.count}'),
            ),
          ],
        ),
      ]);
      expect(find.text('leading-row'), findsOneWidget);
      expect(find.text('builtin-row 0/3'), findsOneWidget);
      expect(find.text('Alpha source'), findsOneWidget);
      expect(find.text('Beta source'), findsOneWidget);
      // 整行可拖，只在未筛选时。
      expect(find.byType(FushiSliverReorderableList), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey<String>('mihon_sources_search_field')),
        'beta',
      );
      await tester.pump();
      expect(find.text('Alpha source'), findsNothing);
      expect(find.text('Beta source'), findsOneWidget);
      expect(
        find.byType(FushiSliverReorderableList),
        findsNothing,
        reason: '筛选中的列表顺序不是真实顺序，不得提供拖拽排序',
      );
      expect(find.text(t.font_library_reorder_filtered_hint), findsOneWidget);

      await tester.tap(find.byType(Switch).first);
      await tester.pump();
      await tester.pump();
      final List<MangaOnlineSourceRow> rows = await database
          .getMangaOnlineSources();
      expect(
        rows
            .singleWhere((MangaOnlineSourceRow row) => row.sourceId == '2')
            .enabled,
        isFalse,
        reason: '开关必须写穿 manga_online_sources.enabled',
      );
      expect(tester.takeException(), null);
    });

    testWidgets('鼠标拖拽重排真写穿排序（懒建 sliver 里照样能拖）', (WidgetTester tester) async {
      await pumpSlivers(tester, <Widget>[
        MihonInstalledSourcesSection(manager: manager),
      ]);
      final Offset alpha = tester.getCenter(find.text('Alpha source'));
      final Offset beta = tester.getCenter(find.text('Beta source'));
      final TestGesture gesture = await tester.startGesture(
        alpha,
        kind: PointerDeviceKind.mouse,
      );
      // 分步越过拖动阈值，再越过 Beta 行的中线。
      final double distance = beta.dy - alpha.dy + 24;
      for (int i = 1; i <= 8; i++) {
        await gesture.moveTo(alpha + Offset(0, distance * i / 8));
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();
      final List<MangaOnlineSourceRow> rows = await database
          .getMangaOnlineSources();
      expect(
        rows.map((MangaOnlineSourceRow row) => row.name).toList(),
        <String>['Beta source', 'Alpha source'],
      );
      expect(tester.takeException(), null);
    });

    testWidgets('上千个已装源只建可见的那些行（#E5IZOyVcbm）', (WidgetTester tester) async {
      await database.replaceMangaOnlineSources(
        'org.example.fixture',
        <MangaOnlineSourcesCompanion>[
          for (int i = 0; i < 400; i++)
            MangaOnlineSourcesCompanion.insert(
              extensionPackage: 'org.example.fixture',
              sourceId: '$i',
              name: 'Bulk source $i',
              language: 'ja',
              sortOrder: Value<int>(i),
            ),
        ],
      );
      await manager.reload();
      await pumpSlivers(tester, <Widget>[
        MihonInstalledSourcesSection(manager: manager),
      ]);
      expect(find.text('Bulk source 0'), findsOneWidget);
      // skipOffstage: false 连视口外（缓存区）已建的行一起数：非懒建时是 400 行全建。
      final int built = find
          .textContaining('Bulk source ', skipOffstage: false)
          .evaluate()
          .length;
      expect(built, lessThan(60), reason: '已装源列表必须懒建，实建 $built 行');
      expect(find.text('Bulk source 399', skipOffstage: false), findsNothing);
      expect(tester.takeException(), null);
    });

    testWidgets('点行走 onOpenSource；没传回调时行不可点', (WidgetTester tester) async {
      final List<String> opened = <String>[];
      await pumpSlivers(tester, <Widget>[
        MihonInstalledSourcesSection(
          manager: manager,
          onOpenSource: (MangaOnlineSourceRow source) =>
              opened.add(source.sourceId),
        ),
      ]);
      await tester.tap(find.text('Alpha source'));
      await tester.pump();
      expect(opened, <String>['1']);

      await pumpSlivers(tester, <Widget>[
        MihonInstalledSourcesSection(manager: manager),
      ]);
      await tester.tap(find.text('Alpha source'));
      await tester.pump();
      expect(opened, <String>['1'], reason: '没有回调就不该有点击行为');
      expect(tester.takeException(), null);
    });

    for (final Size size in const <Size>[Size(390, 760), Size(1400, 900)]) {
      testWidgets('行尾：宽屏设置在外、窄屏进 ⋯，标题不被挤成零宽（${size.width}）', (
        WidgetTester tester,
      ) async {
        await pumpSlivers(tester, <Widget>[
          MihonInstalledSourcesSection(manager: manager),
        ], size: size);
        final bool wide = size.width > 600;
        expect(
          find.byTooltip(t.mihon_source_preferences),
          findsNWidgets(wide ? 2 : 0),
        );
        final Finder menu = find.byKey(
          const ValueKey<String>('mihon_source_menu_org.example.fixture_1'),
        );
        expect(menu, findsOneWidget);
        // 真实像素抓到过：五个 48dp 图标按钮排开后标题只剩 2px。标题列必须拿到
        // 像样的宽度（量的是 Text 的绘制宽，短标题也远超这个阈值）。
        final Size titleSize = tester.getSize(find.text('Alpha source'));
        expect(titleSize.width, greaterThan(60));

        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(
          find.text(t.mihon_source_preferences),
          wide ? findsNothing : findsOneWidget,
        );
        expect(find.text(t.mihon_source_move_down), findsOneWidget);
        expect(find.text(t.mihon_source_clear_data), findsOneWidget);
        expect(find.text(t.mihon_source_pin), findsOneWidget);
        // 组首的「上移」在菜单里是禁用项而不是消失。
        final PopupMenuItem<Object?> moveUp = tester
            .widget<PopupMenuItem<Object?>>(
              find.ancestor(
                of: find.text(t.mihon_source_move_up),
                matching: find.byWidgetPredicate(
                  (Widget widget) => widget is PopupMenuItem<Object?>,
                ),
              ),
            );
        expect(moveUp.enabled, isFalse);

        // 菜单里点「下移」真写穿排序：Alpha 从第一行挪到第二行。
        await tester.tap(find.text(t.mihon_source_move_down));
        await tester.pumpAndSettle();
        final List<MangaOnlineSourceRow> rows = await database
            .getMangaOnlineSources();
        expect(
          rows.map((MangaOnlineSourceRow row) => row.name).toList(),
          <String>['Beta source', 'Alpha source'],
        );
        expect(tester.takeException(), null);
      });
    }

    testWidgets('置顶源单独成组排在上方，组内顺序不受另一组影响', (WidgetTester tester) async {
      final MangaOnlineSourceRow beta = manager.sources.singleWhere(
        (MangaOnlineSourceRow row) => row.sourceId == '2',
      );
      await manager.updateSourceSettings(beta, pinned: true);
      await pumpSlivers(tester, <Widget>[
        MihonInstalledSourcesSection(manager: manager),
      ]);
      expect(find.text(t.online_sources_pinned_header), findsOneWidget);
      expect(find.text(t.online_sources_rest_header), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Beta source')).dy,
        lessThan(tester.getTopLeft(find.text('Alpha source')).dy),
      );
      // 两组各只有一行：组内没有可拖的对象。
      expect(find.byType(FushiSliverReorderableList), findsNothing);
      expect(tester.takeException(), null);
    });

    testWidgets('状态筛选只影响显示', (WidgetTester tester) async {
      final MangaOnlineSourceRow alpha = manager.sources.singleWhere(
        (MangaOnlineSourceRow row) => row.sourceId == '1',
      );
      await manager.updateSourceSettings(alpha, enabled: false);
      await pumpSlivers(tester, <Widget>[
        MihonInstalledSourcesSection(manager: manager),
      ]);
      await pickStatus(tester, 'disabled');
      expect(find.text('Alpha source'), findsOneWidget);
      expect(find.text('Beta source'), findsNothing);
      expect(manager.sources, hasLength(2), reason: '筛选不改数据');

      await pickStatus(tester, 'all');
      expect(find.text('Beta source'), findsOneWidget);
      expect(tester.takeException(), null);
    });

    test('reorderSources 按给定顺序重写 sort_order', () async {
      final List<MangaOnlineSourceRow> reversed = manager.sources.reversed
          .toList();
      await manager.reorderSources(reversed);
      expect(
        manager.sources.map((MangaOnlineSourceRow row) => row.name).toList(),
        <String>['Beta source', 'Alpha source'],
      );
    });

    testWidgets('一个扩展源都没有时显示 emptyLabel', (WidgetTester tester) async {
      await database.replaceMangaOnlineSources(
        'org.example.fixture',
        const <MangaOnlineSourcesCompanion>[],
      );
      await manager.reload();
      await pumpSlivers(tester, <Widget>[
        MihonInstalledSourcesSection(
          manager: manager,
          emptyLabel: 'nothing-installed',
        ),
      ]);
      expect(find.text('nothing-installed'), findsOneWidget);
      expect(tester.takeException(), null);
    });
  });

  // 1PKqUbCed7：同一扩展里同名的多个语言源（E-Hentai JA / EN / ZH …）合成一行；
  // 数据仍是一源一行，开关 / 语言选择逐源写穿。
  group('多语言同名源合成一行', () {
    const String pkg = 'org.example.ehentai';
    setUp(() async {
      await database.replaceMangaOnlineSources(
        pkg,
        <MangaOnlineSourcesCompanion>[
          for (final (int i, String lang) in <String>[
            'ja',
            'en',
            'zh',
            'fr',
          ].indexed)
            MangaOnlineSourcesCompanion.insert(
              extensionPackage: pkg,
              sourceId: '${i + 1}',
              name: 'E-Hentai',
              language: lang,
              sortOrder: Value<int>(i),
            ),
          MangaOnlineSourcesCompanion.insert(
            extensionPackage: pkg,
            sourceId: '9',
            name: 'ExHentai',
            language: 'all',
            sortOrder: const Value<int>(9),
          ),
        ],
      );
      await manager.reload();
    });

    Future<Map<String, bool>> enabledById() async => <String, bool>{
      for (final MangaOnlineSourceRow row
          in await database.getMangaOnlineSources())
        if (row.extensionPackage == pkg) row.sourceId: row.enabled,
    };

    test('合组：按扩展 + 名称', () {
      final List<MihonSourceGroup> groups = groupMihonSources(manager.sources);
      expect(groups, hasLength(2));
      expect(
        groups.first.members.map((MangaOnlineSourceRow s) => s.sourceId),
        <String>['1', '2', '3', '4'],
      );
      expect(groups.last.isMulti, isFalse);
    });

    testWidgets('一行显示；开关控整组；点行先选语言再进源；菜单「语言」逐语言启停', (
      WidgetTester tester,
    ) async {
      Finder inDialog(String text) =>
          find.descendant(of: find.byType(Dialog), matching: find.text(text));
      final List<String> opened = <String>[];
      await pumpSlivers(tester, <Widget>[
        MihonInstalledSourcesSection(
          manager: manager,
          onOpenSource: (MangaOnlineSourceRow source) =>
              opened.add(source.sourceId),
        ),
      ]);
      expect(find.text('E-Hentai'), findsOneWidget);
      expect(
        find.textContaining(t.online_source_language_count(n: 4)),
        findsOneWidget,
      );
      expect(find.text('ExHentai'), findsOneWidget);

      // 点行：弹语言选择，选 EN 进的是 EN 那个源。
      await tester.tap(find.text('E-Hentai'));
      await tester.pumpAndSettle();
      expect(find.text(t.mihon_source_pick_language), findsOneWidget);
      await tester.tap(inDialog(onlineSourceLanguageLabel('en')));
      await tester.pumpAndSettle();
      expect(opened, <String>['2']);

      // 菜单「语言」：取消 JA、ZH、FR，只留 EN。
      await tester.tap(
        find.byKey(const ValueKey<String>('mihon_source_menu_${pkg}_1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.mihon_source_languages));
      await tester.pumpAndSettle();
      for (final String code in <String>['ja', 'zh', 'fr']) {
        await tester.tap(inDialog(onlineSourceLanguageLabel(code)));
        await tester.pump();
      }
      await tester.tap(inDialog(t.dialog_ok));
      await tester.pumpAndSettle();
      expect(await enabledById(), <String, bool>{
        '1': false,
        '2': true,
        '3': false,
        '4': false,
        '9': true,
      });

      // 只剩一个启用的语言：点行直接进它，不再弹选择。
      await tester.tap(find.text('E-Hentai'));
      await tester.pumpAndSettle();
      expect(opened, <String>['2', '2']);

      // 组开关：关掉整组（写穿所有语言源），再打开整组。
      final Finder groupSwitch = find.descendant(
        of: find.byKey(const ValueKey<String>('mihon_source_row_${pkg}_1')),
        matching: find.byType(Switch),
      );
      await tester.tap(groupSwitch);
      await tester.pumpAndSettle();
      expect((await enabledById()).values.where((bool v) => v), <bool>[
        true,
      ], reason: '只剩 ExHentai 开着');
      await tester.tap(groupSwitch);
      await tester.pumpAndSettle();
      expect(await enabledById(), <String, bool>{
        '1': true,
        '2': true,
        '3': true,
        '4': true,
        '9': true,
      });
      expect(tester.takeException(), null);
    });
  });
}

MihonAvailableExtension _extension({
  required String name,
  required String packageName,
  required String sourceName,
  String storeUrl = 'https://repo.example/index.json',
  String language = 'ja',
}) => MihonAvailableExtension(
  storeUrl: storeUrl,
  name: name,
  packageName: packageName,
  apkUrl: 'https://repo.example/$packageName.apk',
  iconUrl: '',
  libVersion: '1.6',
  extensionVersionCode: 1,
  versionName: '1.6.1',
  language: language,
  contentWarning: 0,
  sources: <MihonAvailableSource>[
    MihonAvailableSource(
      id: packageName,
      name: sourceName,
      language: language,
      baseUrl: 'https://source.example/$packageName',
    ),
  ],
);

class _PageRuntime extends Fake implements MihonRuntime {
  @override
  Future<void> dispose() async {}
}
