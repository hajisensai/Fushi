// 设置 › 音乐 › 歌词重写（设计稿 feedback_1210_design/lyrics_settings.html，用户 2026-12-10
// 拍板）的真实像素效果图：设置页（宽屏左右并排 / 竖屏预览置顶）与歌词页快捷面板
// （横屏靠右浮动 / 竖屏底部半屏）。
//
// 不是回归测试（行为由 test/pages/music/music_lyrics_settings_test.dart 咬住）：用真实的
// 设置渲染器、schema 与面板入口在离屏光栅里画出来，写成 PNG 供 PR 对比。
//
// 默认 skip；设 `FUSHI_DESIGN_PREVIEW_OUT=<输出目录>` 才运行（与 redesign_preview_test /
// video_settings_preview_test 同一约定）。中文字体探测 `FUSHI_PREVIEW_CJK_FONT` / Windows
// 等线 / 黑体。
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
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_display_sheet.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_settings_preview.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_renderer.dart';
import 'package:fushi/src/settings/settings_schema_music_lyrics.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fushi_icon_fonts.dart';
import '../helpers/video_quick_settings_harness.dart';

final String? _outDir = Platform.environment['FUSHI_DESIGN_PREVIEW_OUT'];

const String _latinFamily = 'FushiPreview';
const String _cjkFamily = 'FushiPreviewCJK';

class _Form {
  const _Form(this.name, this.size, this.platform);

  final String name;
  final Size size;
  final TargetPlatform platform;
}

const List<_Form> _forms = <_Form>[
  _Form('desktop_landscape', Size(1280, 800), TargetPlatform.windows),
  _Form('phone_portrait', Size(400, 860), TargetPlatform.android),
];

void main() {
  if (_outDir == null || _outDir!.isEmpty) {
    test(
      'music lyrics settings preview（未设 FUSHI_DESIGN_PREVIEW_OUT，跳过）',
      () {},
      skip: 'set FUSHI_DESIGN_PREVIEW_OUT to render previews',
    );
    return;
  }
  final Directory out = Directory(_outDir!)..createSync(recursive: true);

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    LocaleSettings.setLocale(AppLocale.zhCn);
    await _loadFonts();
    await loadFushiIconFonts();
  });

  for (final _Form form in _forms) {
    for (final String tab in <String>['display', 'visualizer']) {
      testWidgets('${form.name} settings $tab', (WidgetTester tester) async {
        final VideoSheetHarness harness =
            await tester.runAsync(VideoSheetHarness.create)
                as VideoSheetHarness;
        addTearDown(() => tester.runAsync(harness.dispose));
        await _capture(
          tester,
          harness,
          File('${out.path}/lyrics_settings_${form.name}_$tab.png'),
          form: form,
          home: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? _) =>
                resolveSettingsRenderer(context).buildDetailPage(
                  settingsContext: SettingsContext(
                    context: context,
                    ref: ref,
                    readerSource: ReaderFushiSource.instance,
                    refresh: () {},
                  ),
                  destination: buildMusicLyricsDestination(),
                ),
          ),
          settle: tab == 'display'
              ? null
              : () async {
                  await tester.tap(
                    find.byKey(ValueKey<String>('settings-tab.$tab')),
                  );
                  await tester.pump(const Duration(milliseconds: 800));
                },
        );
      });
    }

    testWidgets('${form.name} quick panel', (WidgetTester tester) async {
      final VideoSheetHarness harness =
          await tester.runAsync(VideoSheetHarness.create) as VideoSheetHarness;
      addTearDown(() => tester.runAsync(harness.dispose));
      final ValueNotifier<MusicLyricsExtras> extras =
          ValueNotifier<MusicLyricsExtras>(
            MusicLyricsExtras.of(musicLyricsSampleTimeline()),
          );
      addTearDown(extras.dispose);
      final ValueNotifier<int> offset = ValueNotifier<int>(-300);
      addTearDown(offset.dispose);
      late BuildContext pageContext;
      await _capture(
        tester,
        harness,
        File('${out.path}/lyrics_quick_panel_${form.name}.png'),
        form: form,
        // 面板背后是一页「正在放」的歌词（示例歌词 + 默认背景），看面板盖不盖歌词列。
        home: Consumer(
          builder: (BuildContext context, WidgetRef ref, Widget? _) {
            pageContext = context;
            return MusicLyricsSettingsPreview(
              prefs: harness.appModel.prefsRepo,
              music: harness.appModel.musicHost,
              mode: MusicLyricsPreviewMode.lyrics,
            );
          },
        ),
        settle: () async {
          final Future<void> open = showMusicLyricsDisplaySheet(
            pageContext,
            extras: extras,
            offset: MusicLyricsOffsetControl(
              offsetMs: offset,
              nudge: (int d) => offset.value += d,
            ),
          );
          open.ignore();
          await tester.pump(const Duration(milliseconds: 800));
        },
      );
    });
  }
}

// ───────────────────────────── 基础设施 ─────────────────────────────

Future<void> _loadFonts() async {
  final String? flutterRoot = _flutterRoot();
  final FontLoader latinLoader = FontLoader(_latinFamily);
  if (flutterRoot != null) {
    for (final String w in <String>['Regular', 'Medium', 'Bold']) {
      final String path =
          '$flutterRoot/bin/cache/artifacts/material_fonts/Roboto-$w.ttf';
      if (File(path).existsSync()) latinLoader.addFont(_bytes(path));
    }
  }
  await latinLoader.load();
  final String? cjk = _findCjkFont();
  if (cjk != null) {
    await (FontLoader(_cjkFamily)..addFont(_bytes(cjk))).load();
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
    r'C:\Windows\Fonts\Deng.ttf',
    r'C:\Windows\Fonts\simhei.ttf',
    '/System/Library/Fonts/Supplemental/Songti.ttc',
  ];
  for (final String path in candidates) {
    if (File(path).existsSync()) return path;
  }
  return null;
}

ThemeData _theme(TargetPlatform platform) {
  final ThemeData base = buildFushiThemeData(
    scheme: buildFushiColorScheme(
      seedColor: kFushiDefaultSeed,
      brightness: Brightness.dark,
    ),
    textTheme: FushiTypeScale.buildTextTheme(
      const TextStyle(
        fontFamily: _latinFamily,
        fontFamilyFallback: <String>[_cjkFamily],
      ),
    ),
  );
  return base.copyWith(platform: platform);
}

Future<void> _capture(
  WidgetTester tester,
  VideoSheetHarness harness,
  File file, {
  required _Form form,
  required Widget home,
  Future<void> Function()? settle,
  double dpr = 2,
}) async {
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = form.size * dpr;
  addTearDown(tester.view.reset);
  const Key key = ValueKey<String>('preview-boundary');
  await tester.pumpWidget(
    harness.scope(
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: _theme(form.platform),
        // 边界包住整个 Navigator：浮层路由（快捷面板）也进截图。
        builder: (BuildContext context, Widget? child) => RepaintBoundary(
          key: key,
          child: FushiFocusRoot(child: child!),
        ),
        home: Scaffold(body: home),
      ),
    ),
  );
  // 示例歌词的时钟一直在走、背景可能在动：只推进固定时长，不 pumpAndSettle。
  await tester.pump(const Duration(milliseconds: 800));
  if (settle != null) await settle();
  await tester.pump(const Duration(milliseconds: 400));
  final RenderRepaintBoundary boundary = tester
      .renderObject<RenderRepaintBoundary>(find.byKey(key));
  final ui.Image image = (await tester.runAsync(
    () => boundary.toImage(pixelRatio: dpr),
  ))!;
  final ByteData? data = await tester.runAsync<ByteData?>(
    () => image.toByteData(format: ui.ImageByteFormat.png),
  );
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(data!.buffer.asUint8List());
  await tester.pumpWidget(const SizedBox.shrink());
}
