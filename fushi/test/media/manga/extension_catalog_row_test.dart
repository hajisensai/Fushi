import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/extension_management_tile.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_store_client.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extensions_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/pages/implementations/browse_online_sources_view.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_core/fushi_core.dart';

/// 回归：「在线源 › 扩展」目录在宽屏打不开（2026-11-16 拼贴改版）。
///
/// 根因：[ExtensionCatalogSliver] 把同一显示行的卡片放进
/// `Table(defaultVerticalAlignment: TableCellVerticalAlignment.fill)`。fill 格不参与
/// 行高计算，整行全是 fill 时行高为 0——每个多列显示行都是 0 高，卡片被压扁、
/// 所有行叠在同一个 y 上，按钮命中区为 0，目录看起来是空的 / 点不动。漫画、视频
/// （Mihon）与小说（LNReader）三域共用这一个 sliver，宽度够排两列以上就中招。
void main() {
  Widget host(Widget sliver) => MaterialApp(
    theme: ThemeData.light(useMaterial3: true),
    home: Scaffold(body: CustomScrollView(slivers: <Widget>[sliver])),
  );

  testWidgets('多列显示行按最高的卡片等高，行不塌成 0、不互相重叠', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    // 0 号表头；1..5 号卡片，高度各不相同。
    const List<double> heights = <double>[0, 40, 90, 60, 30, 70];
    await tester.pumpWidget(
      host(
        ExtensionCatalogSliver(
          isHeader: <bool>[for (int i = 0; i < heights.length; i++) i == 0],
          itemBuilder: (BuildContext context, int index, _) => index == 0
              ? const SizedBox(key: ValueKey<int>(0), height: 48)
              : LayoutBuilder(
                  // 卡片内部有 LayoutBuilder（拿不到固有尺寸）也要排得动。
                  key: ValueKey<int>(index),
                  builder: (BuildContext context, BoxConstraints c) => Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(height: heights[index]),
                  ),
                ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);

    Rect rectOf(int i) => tester.getRect(find.byKey(ValueKey<int>(i)));
    // 宽屏两列：1/2、3/4、5。
    expect(rectOf(1).top, rectOf(2).top);
    expect(rectOf(3).top, rectOf(4).top);
    // 等高 = 本行最高那张。
    for (final (int i, double height) in const <(int, double)>[
      (1, 90),
      (2, 90),
      (3, 60),
      (4, 60),
      (5, 70),
    ]) {
      expect(rectOf(i).height, height, reason: '第 $i 张');
    }
    // 下一行排在上一行下面，不叠在同一个 y 上。
    expect(rectOf(3).top, greaterThanOrEqualTo(rectOf(1).bottom));
    expect(rectOf(5).top, greaterThanOrEqualTo(rectOf(3).bottom));
    // 同一行左右排开、互不重叠；未满的行从起始边排。
    expect(rectOf(2).left, greaterThan(rectOf(1).right));
    expect(rectOf(3).left, rectOf(1).left);
    expect(rectOf(5).left, rectOf(1).left);
  });

  testWidgets('RTL 下槽位从右往左排', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: CustomScrollView(
              slivers: <Widget>[
                ExtensionCatalogSliver(
                  isHeader: const <bool>[false, false],
                  itemBuilder: (BuildContext context, int index, _) =>
                      SizedBox(key: ValueKey<int>(index), height: 20),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    final Rect first = tester.getRect(find.byKey(const ValueKey<int>(0)));
    final Rect second = tester.getRect(find.byKey(const ValueKey<int>(1)));
    expect(first.left, greaterThan(second.right));
  });

  // BUG-6389：第二遍布局曾把卡片钉成紧约束，卡片成了布局边界——装扩展时进度条
  // 展开，新高度传不到行，行高停在旧值，卡片内容溢出。逐帧看：弹簧展开的每一帧
  // 都不许溢出，收起后行高要回到原样。
  for (final TargetPlatform platform in <TargetPlatform>[
    TargetPlatform.windows,
    TargetPlatform.iOS,
  ]) {
    testWidgets('多列时一张卡开始安装，整行跟着长高、不溢出（${platform.name}）', (
      WidgetTester tester,
    ) async {
      LocaleSettings.setLocale(AppLocale.en);
      await tester.binding.setSurfaceSize(const Size(1100, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final ValueNotifier<bool> busy = ValueNotifier<bool>(false);
      addTearDown(busy.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: Scaffold(
            body: CustomScrollView(
              slivers: <Widget>[
                ExtensionCatalogSliver(
                  isHeader: const <bool>[false, false, false],
                  itemBuilder: (BuildContext context, int index, _) =>
                      ValueListenableBuilder<bool>(
                        key: ValueKey<int>(index),
                        valueListenable: busy,
                        builder: (BuildContext context, bool value, _) =>
                            MangaExtensionManagementTile(
                              title: 'Extension $index',
                              index: index,
                              count: 3,
                              busy: value && index == 0,
                              primaryLabel: t.mihon_extension_install,
                              onPrimary: () {},
                              subtitle: 'JA · v1.6.3',
                            ),
                      ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      Rect rectOf(int i) => tester.getRect(find.byKey(ValueKey<int>(i)));
      final double idle = rectOf(0).height;
      expect(rectOf(1).top, rectOf(0).top, reason: '两张卡要在同一行才测得到');

      Future<void> settle() async {
        for (int frame = 0; frame < 60; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.takeException(), isNull, reason: '第 $frame 帧');
          expect(rectOf(1).height, rectOf(0).height, reason: '第 $frame 帧等高');
          expect(
            rectOf(2).top,
            greaterThanOrEqualTo(rectOf(0).bottom),
            reason: '第 $frame 帧下一行不被压住',
          );
        }
      }

      busy.value = true;
      await settle();
      expect(rectOf(0).height, greaterThan(idle));

      busy.value = false;
      await settle();
      expect(rectOf(0).height, moreOrLessEquals(idle, epsilon: 0.5));
    });
  }

  // 从手机宽到桌面两列宽逐档扫三种真实组合（没装 / 有更新 / 已装），任何宽度都不许
  // 溢出。
  for (final double width in <double>[280, 360, 420, 480, 560, 900]) {
    testWidgets('长标题 + NSFW + 满行尾，宽 $width 不溢出', (WidgetTester tester) async {
      LocaleSettings.setLocale(AppLocale.en);
      await tester.binding.setSurfaceSize(const Size(1000, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final List<FushiFlatMenuAction> menu = <FushiFlatMenuAction>[
        FushiFlatMenuAction(
          label: t.mihon_extension_uninstall,
          icon: FushiIcons.delete,
          onTap: () {},
        ),
      ];
      MangaExtensionManagementTile tile(
        int index, {
        String? secondary,
        String? primary,
        List<FushiFlatMenuAction> menuActions = const <FushiFlatMenuAction>[],
        bool? enabled,
      }) => MangaExtensionManagementTile(
        title: 'A rather long extension name for overflow checks',
        index: index,
        count: 3,
        contentWarning: true,
        subtitle: 'English · v1.0.0 · 1.5k downloads',
        secondaryLabel: secondary,
        onSecondary: secondary == null ? null : () {},
        primaryLabel: primary,
        onPrimary: primary == null ? null : () {},
        menuActions: menuActions,
        enabled: enabled,
        onEnabledChanged: enabled == null ? null : (_) {},
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(useMaterial3: true),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    tile(
                      0,
                      secondary: t.mihon_extension_preview,
                      primary: t.mihon_extension_install,
                    ),
                    tile(
                      1,
                      primary: t.mihon_extension_update,
                      menuActions: menu,
                    ),
                    tile(2, menuActions: menu, enabled: true),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey<String>('extension_tile_nsfw_badge')),
        findsNWidgets(3),
      );
    });
  }

  group('扩展目录在二级页里真渲染', () {
    late Directory root;
    late FushiDatabase database;
    late MihonManager manager;

    setUp(() async {
      LocaleSettings.setLocale(AppLocale.en);
      root = await Directory.systemTemp.createTemp('fushi-ext-catalog-row-');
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
      await manager.reload();
      manager.available = <MihonAvailableExtension>[
        for (int i = 0; i < 5; i++) _extension(i),
      ];
    });

    tearDown(() async {
      manager.dispose();
      await database.close();
      if (await root.exists()) await root.delete(recursive: true);
    });

    testWidgets('Windows 宽屏：目录卡片逐行排开、行高非 0、按钮点得到', (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData.light(useMaterial3: true),
            home: BrowseSubPage(
              title: 'Extensions',
              child: CustomScrollView(
                slivers: <Widget>[
                  MihonExtensionsPage(
                    manager: manager,
                    embedded: true,
                    sections: const <MihonExtensionsSection>[
                      MihonExtensionsSection.catalog,
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final Object? error = tester.takeException();
      final Finder ext0 = find.text('Extension 0');
      final Finder ext2 = find.text('Extension 2');
      final double top0 = tester.getBottomLeft(ext0).dy;
      final double top2 = tester.getTopLeft(ext2).dy;
      final int hits = find
          .text(t.mihon_extension_install)
          .hitTestable()
          .evaluate()
          .length;
      debugDefaultTargetPlatformOverride = null;

      expect(error, isNull);
      // 两列：0 与 2 在相邻两行的同一列，2 必须排在 0 那一行下面（回归前两者
      // 的 y 完全相同——两行都塌成 0 高叠在一起）。
      expect(top2, greaterThan(top0));
      // 卡片有真实高度：每张卡的「安装」按钮都在命中测试里够得到。
      expect(hits, 5);
    });
  });
}

MihonAvailableExtension _extension(int i) => MihonAvailableExtension(
  storeUrl: 'https://repo.example/index.json',
  name: 'Extension $i',
  packageName: 'org.example.e$i',
  apkUrl: 'https://repo.example/e$i.apk',
  iconUrl: '',
  libVersion: '1.6',
  extensionVersionCode: 1,
  versionName: '1.6.1',
  language: 'ja',
  contentWarning: 0,
  // 源数不同 → 卡片高度不同（有的带「展开全部 N 个源」按钮）。
  sources: <MihonAvailableSource>[
    for (int s = 0; s < (i.isEven ? 1 : 5); s++)
      MihonAvailableSource(
        id: 'e$i-$s',
        name: 'Source $i-$s',
        language: 'ja',
        baseUrl: 'https://source.example/$i/$s',
      ),
  ],
);

class _PageRuntime extends Fake implements MihonRuntime {
  @override
  Future<void> dispose() async {}
}
