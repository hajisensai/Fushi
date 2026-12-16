// Apple 设计系统换成 liquid_glass_widgets 1.30 库组件的公共件真实像素预览（PR
// 前后对照证据图）。
//
// 不是回归测试：用生产主题工厂（buildFushiThemeData）与生产公共组件，在 flutter
// test 的离屏光栅里把这次换掉的件画成 PNG，Apple 设计系统亮 / 暗各一张：
// - 文本选区菜单（FushiTextContextMenu，触屏形态）；
// - 文本放大镜（fushiTextMagnifierConfiguration 的 Apple 放大镜）；
// - toggle 按钮（FushiToggleButton 未选 / 选中 / 禁用）；
// - 懒建分组列表（SliverFushiGroupedList）；
// - 设置行行尾颜色指示（FushiColorWell；换件前的对照图跑同一文件时它还不存在，
//   对照版用 FushiColorSwatch）。
//
// 只用公共组件 API，同一文件在换件前的提交上也能跑，出「前」图。默认 skip；设了
// `FUSHI_DESIGN_PREVIEW_OUT=<输出目录>` 才运行。字体探测同
// design_pkgs_upgrade_preview_test.dart。
@Tags(<String>['design-preview'])
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_theme.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoTheme;
import 'package:material_ui/material_ui.dart';

final String? _outDir = Platform.environment['FUSHI_DESIGN_PREVIEW_OUT'];

const String _latinFamily = 'FushiPreview';
const String _cjkFamily = 'FushiPreviewCJK';
const Key _boundary = ValueKey<String>('preview-boundary');

void main() {
  if (_outDir == null || _outDir!.isEmpty) {
    test(
      'apple lgw130 preview（未设 FUSHI_DESIGN_PREVIEW_OUT，跳过）',
      () {},
      skip: 'set FUSHI_DESIGN_PREVIEW_OUT to render previews',
    );
    return;
  }
  final Directory out = Directory(_outDir!)..createSync(recursive: true);

  late bool Function() originalShaderSupport;
  setUpAll(() async {
    await _loadFonts();
  });
  setUp(() {
    originalShaderSupport = debugShaderFilterSupported;
    debugShaderFilterSupported = () => true;
  });
  tearDown(() => debugShaderFilterSupported = originalShaderSupport);

  for (final Brightness brightness in Brightness.values) {
    final String tag = brightness == Brightness.light ? 'light' : 'dark';
    for (final (String, Size, Widget Function()) sample
        in <(String, Size, Widget Function())>[
          ('edit_menu', const Size(520, 260), () => const _EditMenuSample()),
          ('magnifier', const Size(520, 260), () => const _MagnifierSample()),
          ('toggle', const Size(520, 200), () => const _ToggleSample()),
          ('grouped_list', const Size(520, 420), () => const _GroupedSample()),
          ('color_well', const Size(520, 240), () => const _ColorWellSample()),
        ]) {
      testWidgets('apple ${sample.$1} $tag', (WidgetTester tester) async {
        await _setView(tester, sample.$2, 2);
        await tester.pumpWidget(_app(sample.$3(), brightness: brightness));
        for (int i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
        await _write(tester, File('${out.path}/${sample.$1}_apple_$tag.png'));
      });
    }
  }
}

/// 页面底：一段正文，选区菜单 / 放大镜压在它上面。
class _Body extends StatelessWidget {
  const _Body();

  @override
  Widget build(BuildContext context) {
    final FushiTypography type = FushiTypography.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 110, 24, 24),
      child: Text(
        '吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。'
        'The quick brown fox jumps over the lazy dog.',
        style: type.bodyLarge,
      ),
    );
  }
}

class _EditMenuSample extends StatelessWidget {
  const _EditMenuSample();

  @override
  Widget build(BuildContext context) {
    // 生产里选区菜单由 ContextMenuController 插进根 Overlay；这里直接放进页面的
    // Overlay 层（Stack），锚点给 Overlay 本地坐标。
    return Stack(
      children: <Widget>[
        const Positioned.fill(child: _Body()),
        Positioned.fill(
          child: Overlay(
            initialEntries: <OverlayEntry>[
              OverlayEntry(
                builder: (BuildContext context) => FushiTextContextMenu(
                  anchors: const TextSelectionToolbarAnchors(
                    primaryAnchor: Offset(200, 112),
                    secondaryAnchor: Offset(200, 160),
                  ),
                  buttonItems: <ContextMenuButtonItem>[
                    ContextMenuButtonItem(
                      type: ContextMenuButtonType.copy,
                      onPressed: () {},
                    ),
                    ContextMenuButtonItem(
                      type: ContextMenuButtonType.selectAll,
                      onPressed: () {},
                    ),
                    ContextMenuButtonItem(
                      type: ContextMenuButtonType.lookUp,
                      onPressed: () {},
                    ),
                    ContextMenuButtonItem(label: '查词', onPressed: () {}),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _MagnifierSample extends StatefulWidget {
  const _MagnifierSample();

  @override
  State<_MagnifierSample> createState() => _MagnifierSampleState();
}

class _MagnifierSampleState extends State<_MagnifierSample> {
  final MagnifierController _controller = MagnifierController();
  final ValueNotifier<MagnifierInfo> _info = ValueNotifier<MagnifierInfo>(
    const MagnifierInfo(
      globalGesturePosition: Offset(150, 128),
      currentLineBoundaries: Rect.fromLTRB(24, 112, 496, 140),
      fieldBounds: Rect.fromLTRB(24, 110, 496, 200),
      caretRect: Rect.fromLTRB(150, 112, 152, 140),
    ),
  );

  @override
  void dispose() {
    _info.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final TextMagnifierConfiguration config = fushiTextMagnifierConfiguration(
      context,
    );
    return Stack(
      children: <Widget>[
        const Positioned.fill(child: _Body()),
        Positioned.fill(
          child: Overlay(
            initialEntries: <OverlayEntry>[
              OverlayEntry(
                builder: (BuildContext context) =>
                    config.magnifierBuilder(context, _controller, _info) ??
                    const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ToggleSample extends StatelessWidget {
  const _ToggleSample();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Wrap(
        spacing: 12,
        runSpacing: 16,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          FushiToggleButton(
            selected: false,
            onChanged: (_) {},
            icon: const Icon(Icons.bookmark_border),
            label: const Text('正文字体'),
          ),
          FushiToggleButton(
            selected: true,
            onChanged: (_) {},
            icon: const Icon(Icons.bookmark_border),
            selectedIcon: const Icon(Icons.check),
            label: const Text('界面字体'),
          ),
          FushiToggleButton(
            selected: false,
            onChanged: (_) {},
            label: const Text('Ruby'),
          ),
          FushiToggleButton(
            selected: true,
            onChanged: (_) {},
            label: const Text('Ruby'),
          ),
          const FushiToggleButton(
            selected: false,
            onChanged: null,
            icon: Icon(Icons.block),
            label: Text('不支持'),
          ),
        ],
      ),
    );
  }
}

class _GroupedSample extends StatelessWidget {
  const _GroupedSample();

  @override
  Widget build(BuildContext context) {
    const List<(IconData, String, String)> rows = <(IconData, String, String)>[
      (Icons.menu_book, '吾輩は猫である', '夏目漱石 · Aozora'),
      (Icons.movie, 'Spirited Away', 'TMDB · 2001'),
      (Icons.music_note, 'Lemon', '米津玄師'),
      (Icons.sports_esports, 'Steins;Gate', 'VNDB'),
      (Icons.menu_book, '羅生門', '芥川龍之介'),
      (Icons.movie, 'Your Name.', 'TMDB · 2016'),
    ];
    return CustomScrollView(
      slivers: <Widget>[
        const SliverPadding(padding: EdgeInsets.only(top: 24)),
        SliverFushiGroupedList(
          itemCount: rows.length,
          itemMargin: const EdgeInsets.symmetric(horizontal: 20),
          separatorIndent: 56,
          itemBuilder: (BuildContext context, int index) => FushiListItem(
            leading: Icon(rows[index].$1),
            title: Text(rows[index].$2),
            subtitle: Text(rows[index].$3),
            onTap: () {},
          ),
        ),
      ],
    );
  }
}

class _ColorWellSample extends StatelessWidget {
  const _ColorWellSample();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: FushiCard(
        padding: EdgeInsets.zero,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (final (String label, Color color) in <(String, Color)>[
              ('字幕颜色', const Color(0xFFFFD54F)),
              ('注音颜色', const Color(0xFF7E57C2)),
              ('悬浮窗高亮', const Color(0xFF26A69A)),
            ])
              FushiListItem(
                title: Text(label),
                trailing: _swatch(color),
                onTap: () {},
              ),
          ],
        ),
      ),
    );
  }
}

/// 设置行行尾的颜色指示（换件后 = FushiColorWell）。
Widget _swatch(Color color) => FushiColorWell(color: color, size: 28);

Widget _app(Widget child, {required Brightness brightness}) {
  final ThemeData theme = buildFushiThemeData(
    scheme: buildFushiColorScheme(
      seedColor: kFushiDefaultSeed,
      brightness: brightness,
    ),
    textTheme: FushiTypeScale.buildTextTheme(
      const TextStyle(
        fontFamily: _latinFamily,
        fontFamilyFallback: <String>[_cjkFamily],
      ),
    ),
    glass: FushiGlassMaterial.premium,
    glassDesign: true,
  ).copyWith(platform: TargetPlatform.iOS);
  // 与 main.dart 同构：CupertinoTheme（fushiCupertinoTheme）→
  // LegacyDesignCompatibility（把主题 / 本地化桥给库组件用的 SDK 旧 Cupertino）
  // → FushiGlassScope。
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: theme,
    builder: (BuildContext context, Widget? navigator) => CupertinoTheme(
      data: fushiCupertinoTheme(theme.colorScheme),
      child: LegacyDesignCompatibility(
        child: FushiGlassScope(child: navigator!),
      ),
    ),
    home: RepaintBoundary(
      key: _boundary,
      child: Scaffold(body: child),
    ),
  );
}

Future<void> _setView(WidgetTester tester, Size size, double dpr) async {
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = size * dpr;
  addTearDown(tester.view.reset);
}

Future<void> _write(WidgetTester tester, File file) async {
  final RenderRepaintBoundary boundary = tester
      .renderObject<RenderRepaintBoundary>(find.byKey(_boundary));
  final ui.Image image = (await tester.runAsync(
    () => boundary.toImage(pixelRatio: tester.view.devicePixelRatio),
  ))!;
  final ByteData? data = await tester.runAsync<ByteData?>(
    () => image.toByteData(format: ui.ImageByteFormat.png),
  );
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(data!.buffer.asUint8List());
  image.dispose();
}

Future<void> _loadFonts() async {
  final String? flutterRoot = _flutterRoot();
  final FontLoader latin = FontLoader(_latinFamily);
  if (flutterRoot != null) {
    for (final String w in <String>['Regular', 'Medium', 'Bold']) {
      final String path =
          '$flutterRoot/bin/cache/artifacts/material_fonts/Roboto-$w.ttf';
      if (File(path).existsSync()) latin.addFont(_bytes(path));
    }
  }
  await latin.load();
  final String? cjk = _findCjkFont();
  if (cjk != null) {
    await (FontLoader(_cjkFamily)..addFont(_bytes(cjk))).load();
  }
  if (flutterRoot != null) {
    final String icons =
        '$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
    if (File(icons).existsSync()) {
      await (FontLoader('MaterialIcons')..addFont(_bytes(icons))).load();
    }
  }
}

Future<ByteData> _bytes(String path) async =>
    ByteData.sublistView(File(path).readAsBytesSync());

String? _flutterRoot() {
  final String? env = Platform.environment['FLUTTER_ROOT'];
  if (env != null && Directory(env).existsSync()) return env;
  Directory dir = File(Platform.resolvedExecutable).parent;
  for (int i = 0; i < 6; i++) {
    if (File('${dir.path}/bin/flutter').existsSync()) return dir.path;
    dir = dir.parent;
  }
  return null;
}

String? _findCjkFont() {
  final List<String> candidates = <String>[
    if (Platform.environment['FUSHI_PREVIEW_CJK_FONT'] case final String p) p,
    '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
    r'C:\Windows\Fonts\msyh.ttc',
    '/System/Library/Fonts/PingFang.ttc',
  ];
  for (final String path in candidates) {
    if (File(path).existsSync()) return path;
  }
  return null;
}
