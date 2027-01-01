import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/audiobook/reader_quick_settings_sheet.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/reader/reader_settings_ia.dart';
import 'package:fushi/src/settings/theme_preset_card.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/reader_settings_panel_harness.dart';

/// 阅读设置面板（外观 / 排版 / 操作 / 听书 / 查词）的真实渲染。
ReaderFushiSource get _src => ReaderFushiSource.instance;

Future<void> _pump(
  WidgetTester tester, {
  String tab = '',
  Size surface = const Size(460, 1600),
  List<ThemeExtension<dynamic>> extensions = const <ThemeExtension<dynamic>>[
    FushiGlassTheme(FushiGlassMaterial.off),
  ],
  double textScale = 1,
  VoidCallback? onAudioImport,
  ValueChanged<String>? onTab,
  bool focusRoot = false,
}) async {
  await pumpReaderSettingsHost(
    tester,
    surface: surface,
    extensions: extensions,
    textScale: textScale,
    builder: (BuildContext context, WidgetRef ref) {
      final Widget sheet = ReaderQuickSettingsSheet(
        controller: null,
        toc: const [],
        readerProgress: const (1, 3),
        onJumpSection: (_, __) async {},
        onExitReader: () {},
        ref: ref,
        isFushiReader: true,
        extractDir: '/tmp/book',
        initialSideSheetTab: tab,
        onSideSheetTabChanged: onTab,
        onAudioImport: onAudioImport,
        presentation: ReaderQuickSettingsPresentation.sideSheetAppearance,
        onStyleChanged: () async {},
        onThemeChanged: () async {},
      );
      return focusRoot ? FushiFocusRoot(child: sheet) : sheet;
    },
  );
  await tester.pumpAndSettle();
}

Finder _cell(String side) =>
    find.byKey(ValueKey<String>('stepper-cell-reading_display.margin_$side'));

/// 先滚到可见再点：标签栏与页面都会滚，控件可能在视口外。
Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Finder _tab(ReaderSettingsTab tab) =>
    find.byKey(ValueKey<String>('reader-settings-tab-${tab.id}'));

Finder _chip(String label) => find.widgetWithText(FushiFilterChip, label);

void main() {
  tearDown(() => debugHostPlatformOverride = null);

  testWidgets('外观：没有正文预览；纸色只列当前明暗；主题色点开才展开', (WidgetTester tester) async {
    await _pump(tester);
    for (final String title in <String>[
      t.reader_panel_section_text,
      t.reader_panel_section_color,
      t.reader_panel_section_book_style,
      t.reader_line_height,
      t.book_css_editor_edit_css,
    ]) {
      expect(find.text(title), findsOneWidget, reason: title);
    }
    expect(find.text(t.reader_paper_light), findsOneWidget);
    expect(find.text(t.reader_paper_dark), findsNothing);
    expect(find.byType(FushiThemePresetCard), findsNothing);

    await _tap(tester, find.text(t.reader_panel_theme_color));
    expect(find.byType(FushiThemePresetCard), findsWidgets);
    await _tap(tester, find.text(t.reader_panel_theme_color));
    expect(find.byType(FushiThemePresetCard), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('排版：四边距两列排开、各写各的偏好', (WidgetTester tester) async {
    // 测试字体每字一个字宽，英文短标题比真字体宽一倍，给足宽度。
    await _pump(tester, tab: 'layout', surface: const Size(640, 1600));
    final Rect top = tester.getRect(_cell('top'));
    final Rect bottom = tester.getRect(_cell('bottom'));
    final Rect left = tester.getRect(_cell('left'));
    expect(bottom.top, top.top);
    expect(bottom.left, greaterThan(top.right));
    expect(left.top, greaterThan(top.top));
    expect(left.left, top.left);

    final double before = _src.readerMarginRight;
    final double topBefore = _src.readerMarginTop;
    await _tap(
      tester,
      find.descendant(
        of: _cell('right'),
        matching: find.byIcon(FushiIcons.add),
      ),
    );
    expect(_src.readerMarginRight, before + 1);
    expect(_src.readerMarginTop, topBefore);
  });

  testWidgets('排版：大字号窄面板四边距退成一列，不溢出', (WidgetTester tester) async {
    await _pump(
      tester,
      tab: 'layout',
      surface: const Size(272, 1600),
      textScale: 2,
    );
    await tester.ensureVisible(_cell('bottom'));
    expect(
      tester.getRect(_cell('bottom')).top,
      greaterThan(tester.getRect(_cell('top')).top),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('排版：手柄左右调值、上下按 上→下→左→右 走完四格', (WidgetTester tester) async {
    await _pump(tester, tab: 'layout', focusRoot: true);
    final FushiFocusController focus = FushiFocusRoot.controllerOf(
      tester.element(_cell('top')),
    );
    bool focusIn(String side) => find
        .descendant(
          of: _cell(side),
          matching: find.byElementPredicate(
            (Element e) => identical(e, focus.activeContext),
          ),
        )
        .evaluate()
        .isNotEmpty;
    Future<void> press(GamepadButton button) async {
      Actions.maybeInvoke<GamepadButtonIntent>(
        focus.activeContext!,
        GamepadButtonIntent(button),
      );
      await tester.pumpAndSettle();
    }

    focus.ensureFocus();
    await tester.pumpAndSettle();
    for (int i = 0; i < 40 && !focusIn('top'); i++) {
      focus.move(FushiFocusDirection.down);
      await tester.pumpAndSettle();
    }
    expect(focusIn('top'), isTrue, reason: '从页顶往下走得到边距');
    final double before = _src.readerMarginTop;
    await press(GamepadButton.dpadRight);
    expect(_src.readerMarginTop, before + 1);
    for (final String side in <String>['bottom', 'left', 'right']) {
      focus.move(FushiFocusDirection.down);
      await tester.pumpAndSettle();
      expect(focusIn(side), isTrue, reason: side);
    }
  });

  testWidgets('只在某种模式有效的项，不在那种模式时不出现', (WidgetTester tester) async {
    await _pump(tester, tab: 'layout');
    final String vn = t.reader_vn_screen_mode;
    expect(find.text(vn), findsNothing);
    await _tap(tester, find.text(t.reader_vn));
    expect(find.text(vn), findsOneWidget);
    // 翻页动画一族只在翻页模式有效：面板里直接不列（全局设置页仍是置灰）。
    await _tap(tester, _tab(ReaderSettingsTab.controls));
    expect(find.text(t.page_turn_animation), findsNothing);
    expect(find.text(t.page_turn_animation_speed), findsNothing);

    await _tap(tester, _tab(ReaderSettingsTab.layout));
    await _tap(tester, find.text(t.reader_paginated));
    expect(find.text(vn), findsNothing);
    await _tap(tester, _tab(ReaderSettingsTab.controls));
    expect(find.text(t.page_turn_animation), findsOneWidget);
  });

  testWidgets('操作：反转方向与底部显示是多选，逐个写原来的偏好', (WidgetTester tester) async {
    debugHostPlatformOverride = HostPlatform.windows;
    await _pump(tester, tab: 'behavior');
    expect(find.text(t.reader_panel_invert_direction), findsOneWidget);
    expect(_chip(t.reader_panel_invert_volume_keys), findsNothing);

    final bool swipe = _src.invertSwipeDirection;
    final bool arrows = _src.reverseArrowPageTurn;
    await _tap(tester, _chip(t.reader_panel_invert_swipe));
    expect(_src.invertSwipeDirection, !swipe);
    expect(_src.reverseArrowPageTurn, arrows);
    expect(
      tester
          .widget<FushiFilterChip>(_chip(t.reader_panel_invert_swipe))
          .selected,
      !swipe,
    );

    final bool session = _src.showSessionChars;
    await _tap(tester, _chip(t.reader_panel_readout_session_chars));
    expect(_src.showSessionChars, !session);
    expect(_chip(t.reader_panel_readout_timer), findsOneWidget);
    expect(_chip(t.reader_panel_readout_chars_per_hour), findsOneWidget);
    debugHostPlatformOverride = null;
  });

  testWidgets('操作：按钮布局收在子页，返回原页，落点写回会话记忆', (WidgetTester tester) async {
    final List<String> landings = <String>[];
    await _pump(tester, tab: 'behavior', onTab: landings.add);
    final Finder entry = find.text(t.reader_panel_section_button_layout);
    await tester.ensureVisible(entry);
    await _tap(tester, entry);
    expect(find.text(t.reader_control_reset_layout), findsOneWidget);
    expect(find.text(t.reader_panel_section_page_turn), findsNothing);

    await _tap(
      tester,
      find.descendant(
        of: find.byKey(const ValueKey<String>('reader-settings-sub-page')),
        matching: find.byIcon(FushiIcons.back),
      ),
    );
    expect(find.text(t.reader_control_reset_layout), findsNothing);
    expect(find.text(t.reader_panel_section_page_turn), findsOneWidget);
    expect(landings, <String>['control_layout', 'behavior']);
  });

  testWidgets('子页开着时换标签页：子页收起，不会留到下次切回来', (WidgetTester tester) async {
    await _pump(tester, tab: 'control_layout');
    expect(find.text(t.reader_control_reset_layout), findsOneWidget);
    await _tap(tester, _tab(ReaderSettingsTab.appearance));
    await _tap(tester, _tab(ReaderSettingsTab.controls));
    expect(find.text(t.reader_control_reset_layout), findsNothing);
    expect(find.text(t.reader_panel_section_page_turn), findsOneWidget);
  });

  testWidgets('听书：没挂有声书时给导入入口；倍速、音量只在有声书面板', (WidgetTester tester) async {
    await _pump(tester, tab: 'listening', onAudioImport: () {});
    expect(
      find.byKey(const ValueKey<String>('reader_settings_import_audiobook')),
      findsOneWidget,
    );
    expect(find.text(t.audiobook_highlight_section), findsOneWidget);
    expect(find.text(t.show_floating_lyric), findsOneWidget);
    expect(find.text(t.floating_lyric_click_lookup), findsOneWidget);
    expect(find.textContaining(t.playback_speed), findsNothing);
    expect(find.textContaining(t.audio_volume), findsNothing);
    expect(find.text(t.srt_book_reimport), findsNothing);
    // 进不了歌词模式：切换与歌词子页入口都不出现。
    expect(find.text(t.reader_panel_lyrics_style), findsNothing);
  });

  for (final (String skin, List<ThemeExtension<dynamic>> extensions)
      in <(String, List<ThemeExtension<dynamic>>)>[
        (
          'Fushi',
          const <ThemeExtension<dynamic>>[
            FushiGlassTheme(FushiGlassMaterial.off),
          ],
        ),
        (
          'Apple',
          const <ThemeExtension<dynamic>>[
            FushiGlassTheme(FushiGlassMaterial.off, glassDesign: true),
          ],
        ),
        ('墨水屏', const <ThemeExtension<dynamic>>[FushiEinkTheme(true)]),
      ]) {
    for (final ReaderSettingsTab tab in ReaderSettingsTab.values) {
      testWidgets('$skin：${tab.name} 页在窄面板 + 1.5 倍字号下不溢出', (
        WidgetTester tester,
      ) async {
        debugHostPlatformOverride = HostPlatform.android;
        await _pump(
          tester,
          tab: tab.id,
          surface: const Size(320, 900),
          textScale: 1.5,
          extensions: extensions,
          onAudioImport: () {},
        );
        expect(
          find.byKey(PageStorageKey<String>('fushi_side_sheet_tab_${tab.id}')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
