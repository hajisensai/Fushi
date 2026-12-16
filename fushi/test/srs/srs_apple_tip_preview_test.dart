// 复习首页 Apple TipKit 横幅（换成 liquid_glass_widgets 1.30 GlassTip.inline）的
// 真实像素预览（PR 前后对照证据图）。
//
// 不是回归测试：生产主题工厂 + 生产 SrsDeckListPage（内存库），Apple 设计系统
// 亮 / 暗各两张：空库引导提示、「每日上限改按作答次数计」提示。只走公共 API，
// 同一文件在换件前的提交上也能跑，出「前」图。默认 skip；设了
// `FUSHI_DESIGN_PREVIEW_OUT=<输出目录>` 才运行。
@Tags(<String>['design-preview'])
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart' show AppModel, appProvider;
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deck_list_page.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_theme.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoTheme;
import 'package:material_ui/material_ui.dart';

import 'srs_test_support.dart';

final String? _outDir = Platform.environment['FUSHI_DESIGN_PREVIEW_OUT'];

const String _latinFamily = 'FushiPreview';
const String _cjkFamily = 'FushiPreviewCJK';
const Key _boundary = ValueKey<String>('preview-boundary');

void main() {
  if (_outDir == null || _outDir!.isEmpty) {
    test(
      'srs apple tip preview（未设 FUSHI_DESIGN_PREVIEW_OUT，跳过）',
      () {},
      skip: 'set FUSHI_DESIGN_PREVIEW_OUT to render previews',
    );
    return;
  }
  final Directory out = Directory(_outDir!)..createSync(recursive: true);
  setUpAll(_loadFonts);

  for (final Brightness brightness in Brightness.values) {
    final String tag = brightness == Brightness.light ? 'light' : 'dark';
    for (final bool limitUnit in <bool>[false, true]) {
      final String name = limitUnit ? 'tip_limit_unit' : 'tip_empty';
      testWidgets('apple $name $tag', (WidgetTester tester) async {
        final SrsTestClock clock = SrsTestClock();
        final (FushiDatabase db, SrsDbStore store) = (await tester.runAsync(
          () => openSrsTestStore(clock: clock),
        ))!;
        addTearDown(() => tester.runAsync(db.close));
        if (limitUnit) {
          // 时钟拨回 30 天再评分 = 本机升级前的复习，算「存量牌组」。
          clock.advance(const Duration(days: -30));
          await tester.runAsync(() async {
            final String note = await store.createNote(
              noteTypeId: store.lapisNoteTypeId,
              fieldsById: <String, String>{
                srsLapisFieldId(store.profileUid, 'Expression'): '聞く',
              },
            );
            await store.answer((await store.cardsOfNote(note)).single.id, 3);
          });
        }
        tester.view.physicalSize = const Size(760, 560) * 2;
        tester.view.devicePixelRatio = 2;
        addTearDown(tester.view.reset);
        final AppModel appModel = SrsTestAppModel();
        await tester.pumpWidget(
          ProviderScope(
            overrides: <Override>[
              appProvider.overrideWith((Ref ref) => appModel),
              ...srsTestDonationOverrides,
              srsStoreProvider.overrideWith((Ref ref) async => store),
              srsCardFaceBuilderProvider.overrideWithValue(
                (BuildContext context, SrsCardFace face) =>
                    SrsPlainCardFace(face: face),
              ),
            ],
            child: TranslationProvider(
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildFushiThemeData(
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
                ),
                // 与 main.dart 同构：CupertinoTheme → LegacyDesignCompatibility
                // （库组件读的 SDK 旧 CupertinoTheme / 本地化由它桥出）→
                // FushiGlassScope。
                builder: (BuildContext context, Widget? child) =>
                    RepaintBoundary(
                      key: _boundary,
                      child: CupertinoTheme(
                        data: fushiCupertinoTheme(
                          Theme.of(context).colorScheme,
                        ),
                        child: LegacyDesignCompatibility(
                          child: FushiGlassScope(child: child!),
                        ),
                      ),
                    ),
                home: const SrsDeckListPage(),
              ),
            ),
          ),
        );
        await srsSettle(tester, minRounds: 16);
        await _write(tester, File('${out.path}/${name}_apple_$tag.png'));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      });
    }
  }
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
