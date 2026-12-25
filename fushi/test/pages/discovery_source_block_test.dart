import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/discovery/manga_source_catalog_section.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_source_block.dart';
import 'package:fushi/src/models/app_model.dart' show buildFushiColorScheme;
import 'package:fushi/src/utils/components/fushi_continue_card_row.dart'
    show coverColorSchemeCache;
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_generated_cover.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

/// 拼贴改版「发现」的来源色块（设计稿 DI2 / DI6 / DI17 / DI19）：
///
/// - 漫画首块右侧放置顶源，没有置顶就放前 2 个启用源；网格里不重复；
/// - 来源排序只按「置顶在前 + 现有顺序」（不做「最近使用」）；
/// - 同一来源各处同色（色相按来源 id 共享，兜底是源名哈希）；
/// - 失败态在块内给「无法连接 · 重试」，末尾「添加来源」块只做跳转；
/// - 来源块可用键盘激活（焦点驱动，不用 tester.tap）。
MangaOnlineSourceRow _mihon(String id, {bool pinned = false, int order = 0}) =>
    MangaOnlineSourceRow(
      mediaKind: 'manga',
      extensionPackage: 'pkg',
      sourceId: id,
      name: 'Source $id',
      language: 'en',
      baseUrl: 'https://example.com',
      enabled: true,
      pinned: pinned,
      sortOrder: order,
    );

Widget _wrap(Widget child) => TranslationProvider(
  child: MaterialApp(
    theme: ThemeData(useMaterial3: true),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  ),
);

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    DiscoverySourceHues.instance.resetForTest();
  });

  group('MangaSourceCatalog 排序', () {
    test('置顶排在最前，其余保持现有顺序', () {
      final MangaSourceCatalog catalog = MangaSourceCatalog(
        mokuroEnabled: true,
        mihonSources: <MangaOnlineSourceRow>[
          _mihon('a'),
          _mihon('b', pinned: true),
          _mihon('c'),
          _mihon('d', pinned: true),
          _mihon('e', pinned: true),
        ],
      );
      final List<String> ids = catalog.entries
          .map((MangaCatalogSourceEntry e) => e.id)
          .toList();
      expect(ids.take(3), <String>[
        'mihon:pkg:b',
        'mihon:pkg:d',
        'mihon:pkg:e',
      ]);
      // 其余保持现有顺序（mokuro → Mihon 原序），没有任何「最近使用」重排。
      expect(ids.skip(3), <String>['mokuro', 'mihon:pkg:a', 'mihon:pkg:c']);
    });
  });

  group('来源身份色', () {
    test('没取到图片色时用源名哈希，同一来源各处同一色相', () {
      final double a = DiscoverySourceHues.instance.hueOf(
        sourceId: 'mihon:pkg:a',
        name: 'MangaDex',
      );
      final double b = DiscoverySourceHues.instance.hueOf(
        sourceId: 'mihon:pkg:a',
        name: 'MangaDex',
      );
      expect(a, b);
      expect(a, fushiGeneratedCoverHue('MangaDex'));
      expect(
        DiscoverySourceHues.instance.originOf('mihon:pkg:a'),
        DiscoverySourceHueOrigin.nameHash,
      );
    });

    test('图标取色走封面卡同一份取色缓存；取不到色（全透明 / 加载失败）落到下一档', () async {
      // 取色结果直接登记进 coverColorSchemeCache（真实路径里是 Rust 内核的取色），
      // 测的是来源色表消费的是这份缓存、而不是框架另一套量化。
      final MemoryImage icon = MemoryImage(Uint8List.fromList(<int>[1]));
      final MemoryImage cover = MemoryImage(Uint8List.fromList(<int>[2]));
      const int red = 0xFFD03A2F;
      coverColorSchemeCache.debugStoreSeed(icon, null);
      coverColorSchemeCache.debugStoreSeed(cover, red);
      final DiscoverySourceHues hues = DiscoverySourceHues.instance;

      hues.offer(
        sourceId: 'mihon:pkg:tint',
        image: icon,
        origin: DiscoverySourceHueOrigin.icon,
      );
      await pumpEventQueue();
      expect(
        hues.originOf('mihon:pkg:tint'),
        DiscoverySourceHueOrigin.nameHash,
        reason: '图标没有可用像素：这一档记失败，不染成框架兜底的谷歌蓝',
      );

      hues.offer(
        sourceId: 'mihon:pkg:tint',
        image: cover,
        origin: DiscoverySourceHueOrigin.cover,
      );
      await pumpEventQueue();
      expect(hues.originOf('mihon:pkg:tint'), DiscoverySourceHueOrigin.cover);
      final double expected = HSLColor.fromColor(
        buildFushiColorScheme(
          seedColor: const Color(red),
          brightness: Brightness.light,
        ).primary,
      ).hue;
      expect(hues.hueOf(sourceId: 'mihon:pkg:tint', name: 'Tint'), expected);
    });

    testWidgets('结果行 glyph 与来源块同一配色', (WidgetTester tester) async {
      late Color blockGlyph;
      late Color rowGlyph;
      await tester.pumpWidget(
        _wrap(
          Column(
            children: <Widget>[
              DiscoverySourceColorsBuilder(
                sourceId: 'erogame',
                name: 'erogame.space',
                builder: (BuildContext context, FushiCoverBlockColors colors) {
                  blockGlyph = colors.onContainer;
                  return const SizedBox.shrink();
                },
              ),
              DiscoverySourceColorsBuilder(
                sourceId: 'erogame',
                name: 'erogame.space',
                builder: (BuildContext context, FushiCoverBlockColors colors) {
                  rowGlyph = colors.onContainer;
                  return const SizedBox.shrink();
                },
              ),
            ],
          ),
        ),
      );
      expect(blockGlyph, rowGlyph);
    });
  });
}
