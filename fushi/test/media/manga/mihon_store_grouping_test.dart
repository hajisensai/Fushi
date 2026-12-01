import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/extension_catalog_controls.dart';
import 'package:fushi/src/media/manga/extension_management_tile.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_store_client.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extensions_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/media/online/host/online_extensions_section.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_core/fushi_core.dart';

/// 用户反馈（漫画 →「导入」tab 截图）：扩展列表里每个扩展下面铺着几十行
/// 「Akuma (xx) — https://akuma.moe」，整页看不到头 —— 「这里支持下根据仓库折叠」。
///
/// 两处都要治：① 扩展按**仓库**分组、可折叠；② 每个扩展的「包含的源」默认只露几条。
const String kStoreA = 'https://repo-a.example/index.json';
const String kStoreB = 'https://repo-b.example/index.json';

MihonAvailableExtension _ext(
  String name, {
  required String storeUrl,
  int sourceCount = 1,
  int? downloadCount,
}) {
  return MihonAvailableExtension(
    storeUrl: storeUrl,
    name: name,
    packageName: 'org.example.${name.toLowerCase().replaceAll(' ', '')}',
    apkUrl: 'https://repo.example/$name.apk',
    iconUrl: '',
    libVersion: '1.6',
    extensionVersionCode: 1,
    versionName: '1.6.1',
    language: 'all',
    contentWarning: 0,
    downloadCount: downloadCount,
    sources: <MihonAvailableSource>[
      for (int i = 0; i < sourceCount; i++)
        MihonAvailableSource(
          id: '$name-$i',
          name: '$name source $i',
          language: 'en',
          baseUrl: 'https://source.example/$i',
        ),
    ],
  );
}

/// 仓库表行在宿主契约里的视图（顺序即仓库表顺序，sortOrder 由列表位置表达）。
ExtensionStoreEntry _store(String indexUrl, String name) =>
    ExtensionStoreEntry(indexUrl: indexUrl, name: name);

/// Mihon 目录按共用的 [buildExtensionCatalogRows] 分组（页面走的就是这一份）。
List<ExtensionCatalogListRow<MihonAvailableExtension>> buildMihonGroupedRows({
  required List<ExtensionStoreEntry> stores,
  required List<MihonAvailableExtension> extensions,
  required bool Function(String indexUrl, int count) expanded,
}) => buildExtensionCatalogRows<MihonAvailableExtension>(
  stores: stores,
  entries: <ExtensionCatalogEntry<MihonAvailableExtension>>[
    for (final MihonAvailableExtension item in extensions)
      mihonCatalogEntry(item),
  ],
  expanded: expanded,
);

List<MihonAvailableExtension> sortMihonExtensionsByDownloads(
  List<MihonAvailableExtension> input,
) => sortExtensionsByDownloads<MihonAvailableExtension>(
  input,
  downloads: (MihonAvailableExtension item) => item.downloadCount,
  name: (MihonAvailableExtension item) => item.name,
);

void main() {
  group('按下载量排序', () {
    test('组内按公开下载量降序，没有数据的排在最后', () {
      final List<ExtensionCatalogListRow<MihonAvailableExtension>> rows =
          buildMihonGroupedRows(
            stores: <ExtensionStoreEntry>[_store(kStoreA, 'Repo A')],
            extensions: <MihonAvailableExtension>[
              _ext('Cold', storeUrl: kStoreA, downloadCount: 12),
              _ext('Unknown', storeUrl: kStoreA),
              _ext('Hot', storeUrl: kStoreA, downloadCount: 1172),
              _ext('Warm', storeUrl: kStoreA, downloadCount: 599),
            ],
            expanded: (String indexUrl, int count) => true,
          );

      expect(
        rows
            .whereType<ExtensionCatalogEntryRow<MihonAvailableExtension>>()
            .map(
              (ExtensionCatalogEntryRow<MihonAvailableExtension> row) =>
                  row.entry.name,
            )
            .toList(),
        <String>['Hot', 'Warm', 'Cold', 'Unknown'],
      );
    });

    test('同档内按名字稳定排序（并列时顺序不随输入顺序漂）', () {
      List<String> namesFor(List<MihonAvailableExtension> input) =>
          sortMihonExtensionsByDownloads(
            input,
          ).map((MihonAvailableExtension item) => item.name).toList();

      final List<MihonAvailableExtension> forward = <MihonAvailableExtension>[
        _ext('bbb', storeUrl: kStoreA, downloadCount: 100),
        _ext('aaa', storeUrl: kStoreA, downloadCount: 100),
      ];
      final List<MihonAvailableExtension> reversed = <MihonAvailableExtension>[
        _ext('aaa', storeUrl: kStoreA, downloadCount: 100),
        _ext('bbb', storeUrl: kStoreA, downloadCount: 100),
      ];

      expect(namesFor(forward), <String>['aaa', 'bbb']);
      expect(namesFor(reversed), <String>['aaa', 'bbb']);
    });

    test('一个完全没有下载量数据的仓库保持名字序，不被当成全 0', () {
      // null 当 0 会让「没有公开计数的仓库」看起来像「所有扩展都没人下」。
      expect(
        sortMihonExtensionsByDownloads(<MihonAvailableExtension>[
          _ext('ccc', storeUrl: kStoreA),
          _ext('aaa', storeUrl: kStoreA),
          _ext('bbb', storeUrl: kStoreA),
        ]).map((MihonAvailableExtension item) => item.name).toList(),
        <String>['aaa', 'bbb', 'ccc'],
      );
    });

    test('排序不动仓库分组顺序（sortOrder 仍然说了算）', () {
      final List<ExtensionCatalogListRow<MihonAvailableExtension>> rows =
          buildMihonGroupedRows(
            stores: <ExtensionStoreEntry>[
              _store(kStoreA, 'Repo A'),
              _store(kStoreB, 'Repo B'),
            ],
            extensions: <MihonAvailableExtension>[
              // B 仓库的扩展下载量远高于 A，但仓库顺序不受影响。
              _ext('B hot', storeUrl: kStoreB, downloadCount: 9999),
              _ext('A cold', storeUrl: kStoreA, downloadCount: 1),
            ],
            expanded: (String indexUrl, int count) => true,
          );

      expect(
        rows
            .whereType<ExtensionCatalogHeaderRow<MihonAvailableExtension>>()
            .map(
              (ExtensionCatalogHeaderRow<MihonAvailableExtension> row) =>
                  row.label,
            )
            .toList(),
        <String>['Repo A', 'Repo B'],
      );
    });
  });

  group('buildExtensionCatalogRows（Mihon 目录）', () {
    test('按仓库分组，顺序跟随仓库表（sortOrder 是用户排的）', () {
      final List<ExtensionCatalogListRow<MihonAvailableExtension>> rows =
          buildMihonGroupedRows(
            stores: <ExtensionStoreEntry>[
              _store(kStoreA, 'Repo A'),
              _store(kStoreB, 'Repo B'),
            ],
            extensions: <MihonAvailableExtension>[
              _ext('b1', storeUrl: kStoreB),
              _ext('a1', storeUrl: kStoreA),
              _ext('a2', storeUrl: kStoreA),
            ],
            expanded: (_, __) => true,
          );

      expect(
        rows
            .whereType<ExtensionCatalogHeaderRow<MihonAvailableExtension>>()
            .map((r) => r.label)
            .toList(),
        <String>['Repo A', 'Repo B'],
      );
      final ExtensionCatalogHeaderRow<MihonAvailableExtension> first =
          rows.first as ExtensionCatalogHeaderRow<MihonAvailableExtension>;
      expect(first.count, 2);
      expect(rows.length, 5, reason: '2 个表头 + 3 个扩展');
    });

    test('收起的仓库只贡献一行表头（列表才不会被 1900 条撑爆）', () {
      final List<ExtensionCatalogListRow<MihonAvailableExtension>> rows =
          buildMihonGroupedRows(
            stores: <ExtensionStoreEntry>[_store(kStoreA, 'Repo A')],
            extensions: <MihonAvailableExtension>[
              _ext('a1', storeUrl: kStoreA),
              _ext('a2', storeUrl: kStoreA),
            ],
            expanded: (_, __) => false,
          );

      expect(rows.length, 1);
      final ExtensionCatalogHeaderRow<MihonAvailableExtension> header =
          rows.single as ExtensionCatalogHeaderRow<MihonAvailableExtension>;
      expect(header.expanded, isFalse);
      expect(header.count, 2, reason: '收起态下条数是「这仓库有没有东西」的唯一线索。');
    });

    test('storeUrl 指向已删仓库的孤儿扩展不会凭空消失，排在最后', () {
      final List<ExtensionCatalogListRow<MihonAvailableExtension>> rows =
          buildMihonGroupedRows(
            stores: <ExtensionStoreEntry>[_store(kStoreA, 'Repo A')],
            extensions: <MihonAvailableExtension>[
              _ext('a1', storeUrl: kStoreA),
              _ext('orphan', storeUrl: 'https://gone.example/index.json'),
            ],
            expanded: (_, __) => true,
          );

      final List<String> labels = rows
          .whereType<ExtensionCatalogHeaderRow<MihonAvailableExtension>>()
          .map(
            (ExtensionCatalogHeaderRow<MihonAvailableExtension> r) => r.label,
          )
          .toList();
      expect(labels, <String>['Repo A', 'https://gone.example/index.json']);
      expect(
        rows
            .whereType<ExtensionCatalogEntryRow<MihonAvailableExtension>>()
            .length,
        2,
      );
    });

    test('展开判据拿得到条数（自适应阈值靠它）', () {
      final List<int> seen = <int>[];
      buildMihonGroupedRows(
        stores: <ExtensionStoreEntry>[_store(kStoreA, 'Repo A')],
        extensions: <MihonAvailableExtension>[
          _ext('a1', storeUrl: kStoreA),
          _ext('a2', storeUrl: kStoreA),
          _ext('a3', storeUrl: kStoreA),
        ],
        expanded: (String url, int count) {
          seen.add(count);
          return true;
        },
      );
      expect(seen, <int>[3]);
    });

    test('空分组不产表头（筛掉整仓后不该剩一个空壳）', () {
      final List<ExtensionCatalogListRow<MihonAvailableExtension>> rows =
          buildMihonGroupedRows(
            stores: <ExtensionStoreEntry>[
              _store(kStoreA, 'Repo A'),
              _store(kStoreB, 'Repo B'),
            ],
            extensions: <MihonAvailableExtension>[
              _ext('a1', storeUrl: kStoreA),
            ],
            expanded: (_, __) => true,
          );
      expect(
        rows
            .whereType<ExtensionCatalogHeaderRow<MihonAvailableExtension>>()
            .length,
        1,
      );
    });
  });

  group('页面行为', () {
    late Directory root;
    late FushiDatabase database;
    late MihonManager manager;

    setUp(() async {
      LocaleSettings.setLocale(AppLocale.en);
      root = await Directory.systemTemp.createTemp('fushi-mihon-grouping-');
      database = FushiDatabase.forTesting(NativeDatabase.memory());
      await database.upsertMangaExtensionStore(
        MangaExtensionStoresCompanion.insert(
          indexUrl: kStoreA,
          name: 'Big repository',
          format: MihonStoreFormat.currentJson.name,
          signingKey: const Value<String?>('aabb'),
        ),
      );
      manager = MihonManager(
        database: database,
        rootDirectory: root,
        runtime: _StubRuntime(),
      );
      await manager.ensureLocalReady();
    });

    tearDown(() async {
      manager.dispose();
      await database.close();
      if (await root.exists()) await root.delete(recursive: true);
    });

    Future<void> pump(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData.light(useMaterial3: true),
            home: Scaffold(body: MihonExtensionsPage(manager: manager)),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('大仓库默认收起，点表头才铺开', (WidgetTester tester) async {
      manager.available = <MihonAvailableExtension>[
        for (int i = 0; i < kExtensionStoreAutoCollapseThreshold + 1; i++)
          _ext('ext$i', storeUrl: kStoreA),
      ];
      await pump(tester);

      expect(find.text('ext0'), findsNothing, reason: '超过阈值的仓库默认收起。');

      // 按 indexUrl 定位分组表头：页面顶部的仓库**管理**卡也画着同一个 name，
      // 按名字找会先撞上那张卡（它没有 onTap，点了什么都不会发生）。
      final Finder header = find.byKey(
        const ValueKey<String>('mihon-store-group-$kStoreA'),
      );
      expect(header, findsOneWidget);
      await tester.tap(header);
      await tester.pump();
      expect(find.text('ext0'), findsOneWidget);
    });

    testWidgets('小仓库默认展开（一眼扫得完就别让人多点一下）', (WidgetTester tester) async {
      manager.available = <MihonAvailableExtension>[
        _ext('only-one', storeUrl: kStoreA),
      ];
      await pump(tester);

      expect(find.text('only-one'), findsOneWidget);
    });

    testWidgets('搜索强制展开：结果躲在收起的分组里等于搜索失效', (WidgetTester tester) async {
      // 判据链是 `_storeExpanded`：① 搜索非空 → true；② 用户的 override；
      // ③ count <= 阈值。**必须让 ① 成为唯一还能展开的理由**，否则这条用例恒真：
      // 分组吃的是搜索**过滤之后**的列表，搜一个只命中 1 条的词 → count 1 <= 20
      // → 走 ③ 也一样展开，把 ① 整条删掉照样绿（原版就是这个形状）。
      // 所以先用小仓库（默认展开，走 ③）→ 手动点表头收起，写下 override=false
      // → 这时只有 ① 能再把它打开。
      manager.available = <MihonAvailableExtension>[
        for (int i = 0; i < 3; i++) _ext('ext$i', storeUrl: kStoreA),
      ];
      await pump(tester);
      // 断言用条目**独有**的文本：搜索框自己也画着 'ext1'，find.text('ext1')
      // 会连 EditableText 一起命中（2 个），把断言变成一道谜题。
      expect(
        find.textContaining('ext1 source 0'),
        findsOneWidget,
        reason: '前置：小仓库默认展开',
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('mihon-store-group-$kStoreA')),
      );
      await tester.pump();
      expect(
        find.textContaining('ext1 source 0'),
        findsNothing,
        reason: '前置：用户手动收起，override=false 已写下',
      );

      await tester.enterText(
        find.byKey(const ValueKey<String>('mihon_extension_search_field')),
        'ext1',
      );
      await tester.pump();

      expect(
        find.textContaining('ext1 source 0'),
        findsOneWidget,
        reason: '搜索必须盖过用户的收起，否则结果躲在收起的分组里等于搜索失效',
      );
    });

    testWidgets('「包含的源」默认只露前 3 条，可展开全部', (WidgetTester tester) async {
      manager.available = <MihonAvailableExtension>[
        _ext('many', storeUrl: kStoreA, sourceCount: 12),
      ];
      await pump(tester);

      expect(find.textContaining('many source 0'), findsOneWidget);
      expect(find.textContaining('many source 2'), findsOneWidget);
      expect(
        find.textContaining('many source 3'),
        findsNothing,
        reason: '截图里那一屏的主因就是这里：一个扩展铺了几十行源。',
      );

      final Finder toggle = find.byKey(
        const ValueKey<String>('mihon-sources-toggle-org.example.many'),
      );
      expect(toggle, findsOneWidget);
      await tester.tap(toggle);
      await tester.pump();

      expect(find.textContaining('many source 11'), findsOneWidget);
    });

    testWidgets('「展开全部源」的状态不得随行表位移串到别的扩展上', (WidgetTester tester) async {
      // `_AvailableExtensionTile` 是 StatefulWidget，自己持有 `_showAllSources`；
      // 而 SliverChildBuilderDelegate 按**位置槽**复用 Element，没有
      // findChildIndexCallback。两者都没有 key 时 `Widget.canUpdate` 恒真，同一个
      // index 上换了扩展，State 连同 `_showAllSources` 被原样复用 —— 另一个扩展
      // 显示成「已展开全部源」，按钮还写着「收起源列表」。
      manager.available = <MihonAvailableExtension>[
        _ext('aaa', storeUrl: kStoreA, sourceCount: 12),
        _ext('bbb', storeUrl: kStoreA, sourceCount: 12),
      ];
      await pump(tester);

      // 展开第一条（它占着 aaa 之后的那个位置槽）。
      await tester.tap(
        find.byKey(
          const ValueKey<String>('mihon-sources-toggle-org.example.aaa'),
        ),
      );
      await tester.pump();
      expect(find.textContaining('aaa source 11'), findsOneWidget);
      expect(
        find.textContaining('bbb source 3'),
        findsNothing,
        reason: '前置：bbb 仍是默认的只露前 3 条',
      );

      // 搜索把 aaa 过滤掉 → bbb 上移，落进 aaa 刚才那个位置槽。
      await tester.enterText(
        find.byKey(const ValueKey<String>('mihon_extension_search_field')),
        'bbb',
      );
      await tester.pump();

      expect(
        find.textContaining('bbb source 0'),
        findsOneWidget,
        reason: '前置：搜到 bbb 了',
      );
      expect(
        find.textContaining('bbb source 3'),
        findsNothing,
        reason: 'bbb 没被展开过，不该继承 aaa 的「已展开全部源」状态',
      );
    });

    testWidgets('源数不超过 3 条时不出「展开全部」按钮', (WidgetTester tester) async {
      manager.available = <MihonAvailableExtension>[
        _ext('few', storeUrl: kStoreA, sourceCount: 2),
      ];
      await pump(tester);

      expect(
        find.byKey(
          const ValueKey<String>('mihon-sources-toggle-org.example.few'),
        ),
        findsNothing,
      );
    });
  });
}

class _StubRuntime extends Fake implements MihonRuntime {
  @override
  Future<void> dispose() async {}
}
