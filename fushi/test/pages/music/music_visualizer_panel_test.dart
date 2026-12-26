// 全屏歌词动画的设置面板：样式 / 调整 / 动画 / 字幕在同一个面板里分页，改了立即作用在画面上，
// 不关面板、不叠第二层弹窗。
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/pages/implementations/music/music_side_panel.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/music/music_lyric_visualizer_view.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_display_sheet.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart'
    show kAudiobookVisualizerModePref, kAudiobookVisualizerRandomPref;
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';

import '../../helpers/video_quick_settings_harness.dart';

Finder _key(String key) => find.byKey(ValueKey<String>(key));

/// 有声书的接法：两个偏好走 `prefs.set`，只通知单键监听者（整仓不通知）。
MusicVisualizerStyleBinding _audiobookBinding(PreferencesRepository prefs) =>
    MusicVisualizerStyleBinding(
      changes: Listenable.merge(<Listenable>[
        prefs.listenable(kAudiobookVisualizerModePref),
        prefs.listenable(kAudiobookVisualizerRandomPref),
      ]),
      mode: () => prefs.get(kAudiobookVisualizerRandomPref)
          ? LyricVisualizerMode.monet
          : LyricVisualizerMode.fromPref(
              prefs.get(kAudiobookVisualizerModePref),
            ),
      random: () => prefs.get(kAudiobookVisualizerRandomPref),
      setMode: (LyricVisualizerMode mode) =>
          prefs.set(kAudiobookVisualizerModePref, mode.prefValue),
      setRandom: (bool random) =>
          prefs.set(kAudiobookVisualizerRandomPref, random),
    );

Future<PreferencesRepository> _open(
  WidgetTester tester, {
  Size size = const Size(1280, 860),
  bool random = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final VideoSheetHarness harness =
      await tester.runAsync(VideoSheetHarness.create) as VideoSheetHarness;
  addTearDown(() => tester.runAsync(harness.dispose));
  final PreferencesRepository prefs = harness.appModel.prefsRepo;
  await tester.runAsync(() async {
    await prefs.set(
      kAudiobookVisualizerModePref,
      LyricVisualizerMode.cappella.prefValue,
    );
    await prefs.set(kAudiobookVisualizerRandomPref, random);
  });
  await tester.pumpWidget(
    harness.scope(
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              key: const ValueKey<String>('open'),
              onPressed: () => showMusicSidePanel(
                context: context,
                initial: 'visualizer',
                panels: <MusicSidePanel>[
                  MusicSidePanel(
                    id: 'visualizer',
                    icon: FushiIcons.animation,
                    label: t.music_visualizer_open,
                    builder: (BuildContext _) => MusicVisualizerPanel(
                      style: _audiobookBinding(prefs),
                      omit: kMusicOnlyVisualizerItemIds,
                    ),
                  ),
                ],
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(_key('open'));
  await tester.pumpAndSettle();
  return prefs;
}

LyricVisualizerStylePage _stylePage(WidgetTester tester) => tester
    .widget<LyricVisualizerStylePage>(find.byType(LyricVisualizerStylePage));

/// 让偏好的真写库落地，再推帧。
Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 50)),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  testWidgets('四页在同一个面板里；当前样式打开就在视口里', (WidgetTester tester) async {
    await _open(tester);
    for (final String id in <String>[
      'style',
      'tuning',
      'section_0',
      'section_1',
    ]) {
      expect(_key('music_panel_tab_$id'), findsOneWidget, reason: id);
    }
    expect(
      _key('music_visualizer_style_cappella').hitTestable(),
      findsOneWidget,
    );

    await tester.tap(_key('music_panel_tab_section_0'));
    await tester.pumpAndSettle();
    expect(_key('music.visualizer_intensity'), findsOneWidget);
    // 样式页已有的两行、只对音乐起作用的两行都不列。
    for (final String id in <String>[
      'music.visualizer_mode',
      'music.visualizer_random',
      ...kMusicOnlyVisualizerItemIds,
    ]) {
      expect(_key(id), findsNothing, reason: id);
    }
    await tester.tap(_key('music_panel_tab_section_1'));
    await tester.pumpAndSettle();
    expect(_key('music.visualizer_subtitle_hide'), findsOneWidget);
    expect(_key('music.visualizer_intensity'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('点样式立即换、面板不关；开着随机时点一张就关掉随机', (WidgetTester tester) async {
    final PreferencesRepository prefs = await _open(tester, random: true);
    expect(_stylePage(tester).current, LyricVisualizerMode.monet);
    expect(_stylePage(tester).random, isTrue);

    _stylePage(tester).onPick(LyricVisualizerMode.tilt);
    await _settle(tester);
    expect(prefs.get(kAudiobookVisualizerRandomPref), isFalse);
    expect(
      prefs.get(kAudiobookVisualizerModePref),
      LyricVisualizerMode.tilt.prefValue,
    );
    expect(_key('music_visualizer_panel'), findsOneWidget);
    expect(_stylePage(tester).current, LyricVisualizerMode.tilt);
    expect(_stylePage(tester).random, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('当前样式卡的参数按钮翻到「调整」页，不叠弹窗；改了立即落库', (WidgetTester tester) async {
    final PreferencesRepository prefs = await _open(tester);
    await tester.tap(_key('music_visualizer_tune_cappella'));
    await tester.pumpAndSettle();
    expect(find.byType(LyricVisualizerTuningPage), findsOneWidget);
    expect(_key('music_visualizer_panel'), findsOneWidget);

    final Finder toggle = find
        .descendant(
          of: _key('music_visualizer_style_tuning_cappella'),
          matching: find.byType(FushiSwitchListTile),
        )
        .first;
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await _settle(tester);
    expect(
      MusicPreferences(
        prefs,
      ).musicVisualizerTunings[LyricVisualizerMode.cappella.prefValue],
      hasLength(1),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('窄屏：底部弹层里同样四页，不溢出', (WidgetTester tester) async {
    await _open(tester, size: const Size(390, 844));
    for (final String id in <String>['tuning', 'section_0', 'section_1']) {
      await tester.tap(_key('music_panel_tab_$id'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: id);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
