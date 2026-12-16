// material_ui 1.14 / cupertino_ui 1.1.8 / liquid_glass_widgets 1.30 升级的
// 真实像素预览（PR 证据图）。
//
// 不是回归测试：用生产主题工厂（buildFushiThemeData）与生产组件，在 flutter
// test 的离屏光栅里把这次切到官方实现的件画成 PNG——M3E 与 Apple 两套设计系统
// 各一张静止图、一张「按住」帧：
// - Filled / Tonal / Outlined / Text 按钮（官方 M3E 变体 + 弹簧按压）、尺寸档、
//   方形；
// - FushiToggleButton（官方 M3E toggle）未选 / 选中；
// - FushiExpressiveLoadingIndicator（MD3 = 官方 LoadingIndicator）；
// - 字阶的 emphasized 槽位（官方 TextTheme 槽位）。
//
// 默认 skip；设了 `FUSHI_DESIGN_PREVIEW_OUT=<输出目录>` 才运行。字体探测同
// redesign_preview_test.dart。
@Tags(<String>['design-preview'])
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_expressive_progress.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:material_ui/material_ui.dart';

final String? _outDir = Platform.environment['FUSHI_DESIGN_PREVIEW_OUT'];

const String _latinFamily = 'FushiPreview';
const String _cjkFamily = 'FushiPreviewCJK';
const Key _boundary = ValueKey<String>('preview-boundary');
const Key _pressTarget = ValueKey<String>('press-target');

void main() {
  if (_outDir == null || _outDir!.isEmpty) {
    test(
      'design pkgs preview（未设 FUSHI_DESIGN_PREVIEW_OUT，跳过）',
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

  for (final bool apple in <bool>[false, true]) {
    for (final Brightness brightness in Brightness.values) {
      final String tag =
          '${apple ? 'apple' : 'm3e'}_'
          '${brightness == Brightness.light ? 'light' : 'dark'}';
      testWidgets('components $tag', (WidgetTester tester) async {
        await _setView(tester, const Size(760, 560), 2);
        await tester.pumpWidget(
          _app(const _Sheet(), brightness: brightness, apple: apple),
        );
        // 官方 LoadingIndicator 不定态一直跑：推进固定时长取一帧，不 settle。
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
        await _write(tester, File('${out.path}/components_$tag.png'));

        // 按住一颗默认档 Filled 按钮，弹簧落定后取「按下」帧（M3E 收角到 8）。
        final TestGesture g = await tester.startGesture(
          tester.getCenter(find.byKey(_pressTarget)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await _write(tester, File('${out.path}/components_${tag}_pressed.png'));
        await g.up();
        await tester.pump(const Duration(milliseconds: 500));
      });
    }
  }
}

class _Sheet extends StatelessWidget {
  const _Sheet();

  @override
  Widget build(BuildContext context) {
    final FushiTypography type = FushiTypography.of(context);
    const SizedBox gap = SizedBox(width: 12, height: 12);
    Widget row(String label, List<Widget> children) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          SizedBox(width: 120, child: Text(label, style: type.labelMedium)),
          Expanded(
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: children,
            ),
          ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          row('Buttons', <Widget>[
            FushiFilledButton(
              key: _pressTarget,
              onPressed: () {},
              child: const Text('Filled'),
            ),
            FushiFilledButton.tonal(
              onPressed: () {},
              child: const Text('Tonal'),
            ),
            FushiOutlinedButton(
              onPressed: () {},
              child: const Text('Outlined'),
            ),
            FushiTextButton(onPressed: () {}, child: const Text('Text')),
            FushiFilledButton(onPressed: null, child: const Text('Disabled')),
          ]),
          row('Sizes', <Widget>[
            FushiFilledButton(
              size: FushiButtonSize.xs,
              onPressed: () {},
              child: const Text('XS'),
            ),
            FushiFilledButton(
              size: FushiButtonSize.s,
              onPressed: () {},
              child: const Text('S'),
            ),
            FushiFilledButton(
              size: FushiButtonSize.m,
              onPressed: () {},
              child: const Text('M'),
            ),
            FushiOutlinedButton(
              size: FushiButtonSize.m,
              shape: FushiButtonShape.square,
              onPressed: () {},
              child: const Text('M square'),
            ),
          ]),
          row('Toggle', <Widget>[
            for (final FushiToggleButtonVariant v
                in FushiToggleButtonVariant.values)
              for (final bool on in <bool>[false, true])
                FushiToggleButton(
                  selected: on,
                  variant: v,
                  onChanged: (_) {},
                  label: Text('${v.name}${on ? ' on' : ''}'),
                ),
          ]),
          row('Loading', const <Widget>[
            FushiExpressiveLoadingIndicator(),
            FushiExpressiveLoadingIndicator(contained: true),
            FushiExpressiveLoadingIndicator(size: 32),
          ]),
          row('Type', <Widget>[
            Text('titleLarge 标题', style: type.titleLarge),
            Text('titleLargeEmphasized 标题', style: type.titleLargeEmphasized),
            Text('labelLarge', style: type.labelLarge),
            Text('labelLargeEmphasized', style: type.labelLargeEmphasized),
          ]),
          gap,
        ],
      ),
    );
  }
}

// ───────────────────────────── 基础设施 ─────────────────────────────

Widget _app(
  Widget child, {
  required Brightness brightness,
  required bool apple,
}) {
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
    glass: apple ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
    glassDesign: apple,
  ).copyWith(platform: TargetPlatform.windows);
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: theme,
    home: FushiGlassScope(
      child: RepaintBoundary(
        key: _boundary,
        child: Scaffold(body: child),
      ),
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
