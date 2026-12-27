import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/discovery/manga_source_catalog_section.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_source_glyph.dart';
import 'package:fushi/src/models/app_model.dart' show buildFushiColorScheme;
import 'package:fushi/src/utils/components/fushi_continue_card_row.dart'
    show coverColorSchemeCache;
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_generated_cover.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

/// - 漫画来源排序只按「置顶在前 + 现有顺序」（不做「最近使用」）；
/// - 导入页的来源身份色：同一来源各处同色（色相按来源 id 共享，兜底是源名哈希）。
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
    });

    test('取色走封面卡同一份取色缓存；取不到色（全透明 / 加载失败）停在源名哈希', () async {
      // 取色结果直接登记进 coverColorSchemeCache（真实路径里是 Rust 内核的取色），
      // 测的是来源色表消费的是这份缓存、而不是框架另一套量化。
      final MemoryImage blank = MemoryImage(Uint8List.fromList(<int>[1]));
      final MemoryImage cover = MemoryImage(Uint8List.fromList(<int>[2]));
      const int red = 0xFFD03A2F;
      coverColorSchemeCache.debugStoreSeed(blank, null);
      coverColorSchemeCache.debugStoreSeed(cover, red);
      final DiscoverySourceHues hues = DiscoverySourceHues.instance;

      hues.offer(sourceId: 'media-source-blank', cover: blank);
      await pumpEventQueue();
      expect(
        hues.hueOf(sourceId: 'media-source-blank', name: 'Blank'),
        fushiGeneratedCoverHue('Blank'),
        reason: '封面没有可用像素：停在源名哈希，不染成框架兜底的谷歌蓝',
      );

      hues.offer(sourceId: 'media-source-tint', cover: cover);
      await pumpEventQueue();
      final double expected = HSLColor.fromColor(
        buildFushiColorScheme(
          seedColor: const Color(red),
          brightness: Brightness.light,
        ).primary,
      ).hue;
      expect(hues.hueOf(sourceId: 'media-source-tint', name: 'Tint'), expected);
    });

    testWidgets('同一来源的两处取到同一配色', (WidgetTester tester) async {
      late Color first;
      late Color second;
      await tester.pumpWidget(
        _wrap(
          Column(
            children: <Widget>[
              DiscoverySourceColorsBuilder(
                sourceId: 'erogame',
                name: 'erogame.space',
                builder: (BuildContext context, FushiCoverBlockColors colors) {
                  first = colors.onContainer;
                  return const SizedBox.shrink();
                },
              ),
              DiscoverySourceColorsBuilder(
                sourceId: 'erogame',
                name: 'erogame.space',
                builder: (BuildContext context, FushiCoverBlockColors colors) {
                  second = colors.onContainer;
                  return const SizedBox.shrink();
                },
              ),
            ],
          ),
        ),
      );
      expect(first, second);
    });
  });
}
