import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_layout.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_list_layout.dart';
import 'package:fushi/src/media/video/video_chapter_panel.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/shortcut_settings_page.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleRow;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

/// BUG-7047：选中行的底色由行组件铺，行里的文字 / 图标必须在那块底上读得清。
/// 调用点按别的底色写死前景（主色实底上写 onSecondaryContainer）就会红。
class _ShortcutModel extends AppModel {
  _ShortcutModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _Theme();
    shortcutRegistry.loadDefaults(TargetPlatform.windows);
  }

  @override
  ModuleVisibility get moduleVisibility => ModuleVisibility.all(
    isWindows: true,
    isDesktop: true,
    isIOS: false,
    isAndroid: false,
  );
}

class _Theme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

double _contrast(Color fg, Color bg) {
  final double a = Color.alphaBlend(fg, bg).computeLuminance();
  final double b = bg.computeLuminance();
  return a > b ? (a + 0.05) / (b + 0.05) : (b + 0.05) / (a + 0.05);
}

/// 检查每个铺了底的选中行，返回检查过的文字 / 图标数。[skip]：自带底色的件里的字。
/// 比的是色相配对，按不透明算：副标题的 0.8 透明度是行组件自己的层级，不归这里管。
int _checkSelectedRows(
  WidgetTester tester,
  String reason, {
  Set<String> skip = const <String>{},
}) {
  int checked = 0;
  for (final Element row in find.byType(FushiAppleRow).evaluate()) {
    final FushiAppleRow widget = row.widget as FushiAppleRow;
    final Color? fill = widget.selectedBackground;
    if (!widget.selected || fill == null || fill.a < 1) continue;
    final Finder texts = find.descendant(
      of: find.byElementPredicate((Element e) => e == row),
      matching: find.byType(RichText),
    );
    for (final RichText text in tester.widgetList<RichText>(texts)) {
      final String plain = text.text.toPlainText();
      if (plain.trim().isEmpty || skip.contains(plain)) continue;
      final Color? color = text.text.style?.color;
      expect(color, isNotNull, reason: '$reason: $plain');
      expect(
        _contrast(color!.withValues(alpha: 1), fill),
        greaterThanOrEqualTo(3),
        reason: '$reason：「$plain」$color 压在 $fill 上看不清',
      );
      checked++;
    }
  }
  return checked;
}

void main() {
  declareMemoryMediaSourceDb();
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  Future<void> pump(
    WidgetTester tester,
    Widget Function(ColorScheme scheme) build, {
    required Brightness brightness,
    required bool glass,
    AppModel? model,
  }) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ColorScheme scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF1A3DFF),
      brightness: brightness,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          if (model != null) appProvider.overrideWith((Ref _) => model),
        ],
        child: TranslationProvider(
          child: MaterialApp(
            theme: buildFushiThemeData(
              scheme: scheme,
              textTheme: brightness == Brightness.dark
                  ? Typography.material2021().white
                  : Typography.material2021().black,
              glassDesign: glass,
            ),
            builder: (BuildContext context, Widget? child) =>
                FushiGlassScope(child: child!),
            home: Scaffold(body: build(scheme)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final Brightness brightness in Brightness.values) {
    for (final bool glass in <bool>[false, true]) {
      final String look = '${glass ? 'Apple' : 'Fushi'} ${brightness.name}';

      testWidgets('视频章节：当前章 · $look', (WidgetTester tester) async {
        final VideoPlayerController controller = VideoPlayerController();
        addTearDown(controller.dispose);
        controller.debugSetChaptersForTesting(const <VideoChapter>[
          VideoChapter(index: 0, title: 'Intro', start: Duration.zero),
          VideoChapter(index: 1, title: 'Body', start: Duration(seconds: 90)),
        ]);
        await pump(
          tester,
          (ColorScheme scheme) => VideoChapterPanel(
            controller: controller,
            currentIndex: 0,
            colorScheme: scheme,
            emptyHint: '',
            onTapChapter: (_) {},
          ),
          brightness: brightness,
          glass: glass,
        );
        final int checked = _checkSelectedRows(
          tester,
          look,
          skip: <String>{'1'}, // 序号压在自己的主色徽标上
        );
        // Apple 是平铺行 + 主色字，不铺底。
        expect(checked, glass ? 0 : greaterThanOrEqualTo(3));
      });

      testWidgets('制作台步骤侧栏 · $look', (WidgetTester tester) async {
        await pump(
          tester,
          (_) => TtsStudioLayout(
            steps: const <TtsStudioStepEntry>[
              TtsStudioStepEntry(
                step: TtsStudioStep.content,
                icon: Icons.list,
                title: 'Content',
                summary: '12/20',
              ),
              TtsStudioStepEntry(
                step: TtsStudioStep.result,
                icon: Icons.audiotrack,
                title: 'Result',
              ),
            ],
            selected: TtsStudioStep.content,
            onSelect: (_) {},
            body: const SizedBox.expand(),
            footerBuilder: (_, _) => const SizedBox.shrink(),
          ),
          brightness: brightness,
          glass: glass,
        );
        expect(_checkSelectedRows(tester, look), greaterThanOrEqualTo(3));
      });

      testWidgets('朗读声音列表 · $look', (WidgetTester tester) async {
        await pump(
          tester,
          (_) => TtsVoiceListLayout(
            voices: const <TtsVoiceListEntry>[
              TtsVoiceListEntry(
                id: 'a',
                title: 'Voice A',
                subtitle: 'Online',
                icon: Icons.cloud,
                incomplete: true,
              ),
            ],
            activeId: 'a',
            selectedId: 'a',
            onSelect: (_) {},
            onOpen: (_) {},
            onUse: (_) {},
            onDelete: (_) async => false,
            onMoveToGroup: (_) async => false,
            suggestedGroups: const <String>[],
            onGroupByName: () {},
            onAdd: (_) {},
            detailBuilder: (_, _) => const SizedBox.shrink(),
            cacheSubtitle: '',
            onClearCache: () {},
          ),
          brightness: brightness,
          glass: glass,
        );
        expect(_checkSelectedRows(tester, look), greaterThanOrEqualTo(2));
      });

      testWidgets('快捷键分类侧栏（有改动点） · $look', (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          final _ShortcutModel model = _ShortcutModel();
          model.shortcutRegistry.updateBinding(
            ShortcutAction.globalBack,
            model.shortcutRegistry
                .bindingsFor(ShortcutAction.globalBack)
                .copyWith(mouseBindings: const <MouseBinding>[MouseBinding(3)]),
          );
          await pump(
            tester,
            (_) => const ShortcutSettingsPage(),
            brightness: brightness,
            glass: glass,
            model: model,
          );
          expect(_checkSelectedRows(tester, look), greaterThanOrEqualTo(3));
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  }
}
