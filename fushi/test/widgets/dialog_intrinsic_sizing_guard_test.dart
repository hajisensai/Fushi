// tests-for-changes: fushi/lib/src/utils/components/**
// tests-for-changes: fushi/lib/src/utils/adaptive/**
//
// BUG-6355 按类守卫：会进对话框正文的公共控件必须能回答固有尺寸。
//
// Flutter 的 AlertDialog（因而 FushiAlertDialog 的 MD3 分支）与 FushiAlertDialog
// 的 Apple sheet 都把正文包进 IntrinsicWidth；正文里任何一层裸 LayoutBuilder 在
// debug 下都会断言「LayoutBuilder does not support returning intrinsic
// dimensions」，对话框布局失败（随后 MouseTracker 卡死）。widget 测试默认
// TargetPlatform.android，桌面分支从没被量过，所以这里固定在 Windows / macOS、
// 两套设计系统（MD3 / Apple，Apple 再分玻璃关与 premium 玻璃）下，把每个控件
// 放进 FushiAlertDialog（默认 scrollable）与裸 AlertDialog 各布局一次。
//
// 新增一个可能进对话框的公共控件 = [_controls] 里加一行。
//
// 修法统一用 `FushiIntrinsicSize`（utils/components/fushi_intrinsic_size.dart）
// 替 LayoutBuilder 回答固有尺寸，或在用时量渲染尺寸（FushiDropdown）。
//
// 第二部分是源码棘轮：`utils/components/**` 与 `utils/adaptive/**` 里每个文件的
// 裸 `LayoutBuilder(` 个数不得增加。新写 LayoutBuilder 时先想清楚它会不会进
// 对话框：会进就别用 LayoutBuilder（在用时量渲染尺寸，或写回答固有尺寸的
// RenderBox），并把控件加进上面的表；确实只在页面级（页头、栏、封面墙……）
// 才调高本文件里的计数，并在 [_pageLevelLayoutBuilders] 的注释里写明理由。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_dialog_color_picker.dart';
import 'package:fushi/src/utils/components/fushi_dropdown.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_list_tile.dart';
import 'package:fushi/src/utils/components/fushi_marquee.dart';
import 'package:fushi/src/utils/components/fushi_pill_segmented_button.dart';
import 'package:fushi/src/utils/components/fushi_tag.dart';
import 'package:fushi/src/utils/components/batch_action_bar.dart';
import 'package:fushi/src/utils/components/fushi_expandable_text.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/source_corpus.dart';

/// 一个会进对话框正文的公共控件。
class _Control {
  const _Control(this.name, this.build);

  final String name;
  final Widget Function(BuildContext context) build;
}

const List<ButtonSegment<int>> _segments = <ButtonSegment<int>>[
  ButtonSegment<int>(value: 0, label: Text('Chapter')),
  ButtonSegment<int>(value: 1, label: Text('Volume')),
];

void _noop<T>(T _) {}

final List<_Control> _controls = <_Control>[
  _Control(
    'FushiDropdown',
    (_) => FushiDropdown<String>(
      options: const <String>['Same as settings', 'Mining'],
      initialOption: 'Same as settings',
      generateLabel: (String v) => v,
      onChanged: _noop,
    ),
  ),
  _Control(
    'FushiExpandableText',
    (_) => FushiExpandableText(List<String>.filled(80, 'synopsis').join(' ')),
  ),
  _Control(
    'BatchActionBar',
    (_) => BatchActionBar(
      selectedCount: 3,
      onSelectAll: () {},
      onInvertSelection: () {},
      onExit: () {},
      actions: <BatchAction>[
        BatchAction(
          key: 'share',
          label: 'Share',
          icon: Icons.share,
          onPressed: () {},
        ),
      ],
    ),
  ),
  _Control('FushiSwitch', (_) => FushiSwitch(value: true, onChanged: _noop)),
  _Control(
    'adaptiveSwitch',
    (BuildContext c) =>
        adaptiveSwitch(context: c, value: false, onChanged: _noop),
  ),
  _Control('FushiSlider', (_) => FushiSlider(value: 0.4, onChanged: _noop)),
  _Control(
    'FushiSlider (vertical)',
    (_) => SizedBox(
      height: 160,
      child: FushiSlider(value: 0.4, axis: Axis.vertical, onChanged: _noop),
    ),
  ),
  _Control(
    'FushiSlider (divisions)',
    (_) =>
        FushiSlider(value: 2, min: 0, max: 5, divisions: 5, onChanged: _noop),
  ),
  _Control(
    'adaptiveSlider',
    (BuildContext c) =>
        adaptiveSlider(context: c, value: 0.4, onChanged: _noop),
  ),
  _Control(
    'FushiRangeSlider',
    (_) =>
        FushiRangeSlider(values: const RangeValues(0.2, 0.7), onChanged: _noop),
  ),
  _Control(
    'FushiCheckbox',
    (_) => FushiCheckbox(value: true, onChanged: _noop),
  ),
  _Control(
    'FushiRadio',
    (_) => FushiRadio<int>(value: 1, groupValue: 1, onChanged: _noop),
  ),
  _Control(
    'FushiCheckboxListTile',
    (_) => FushiCheckboxListTile(
      value: true,
      onChanged: _noop,
      title: const Text('Remember my choice'),
    ),
  ),
  _Control(
    'FushiRadioListTile',
    (_) => FushiRadioListTile<int>(
      value: 1,
      groupValue: 1,
      onChanged: _noop,
      title: const Text('Mining deck'),
    ),
  ),
  _Control(
    'FushiSwitchListTile',
    (_) => FushiSwitchListTile(
      value: true,
      onChanged: _noop,
      title: const Text('Add audio'),
    ),
  ),
  _Control(
    'FushiSegmentedButton (single)',
    (_) => FushiSegmentedButton<int>(
      segments: _segments,
      selected: const <int>{0},
      onSelectionChanged: _noop,
    ),
  ),
  _Control(
    'FushiSegmentedButton (multi, expanded)',
    (_) => FushiSegmentedButton<int>(
      segments: _segments,
      selected: const <int>{},
      emptySelectionAllowed: true,
      multiSelectionEnabled: true,
      expandedInsets: EdgeInsets.zero,
      onSelectionChanged: _noop,
    ),
  ),
  _Control(
    'adaptiveSegmentedButton',
    (BuildContext c) => adaptiveSegmentedButton<int>(
      context: c,
      segments: _segments,
      selected: const <int>{0},
      onSelectionChanged: _noop,
    ),
  ),
  _Control(
    'FushiPillSegmentedButton',
    (_) => FushiPillSegmentedButton<int>(
      segments: _segments,
      selected: const <int>{1},
      onSelectionChanged: _noop,
    ),
  ),
  _Control(
    'FushiTextFieldControl',
    (_) => const FushiTextFieldControl(
      decoration: InputDecoration(labelText: 'Deck name'),
    ),
  ),
  _Control(
    'AdaptiveSettingsTextField',
    (_) => const AdaptiveSettingsTextField(hintText: 'Deck name'),
  ),
  _Control(
    'FushiChoiceChip',
    (_) => FushiChoiceChip(
      label: const Text('Sentence'),
      selected: true,
      onSelected: _noop,
    ),
  ),
  _Control(
    'FushiFilterChip',
    (_) => FushiFilterChip(
      label: const Text('Audio'),
      selected: false,
      onSelected: _noop,
    ),
  ),
  _Control('FushiChip', (_) => const FushiChip(label: Text('Word'))),
  _Control(
    'FushiInputChip',
    (_) => FushiInputChip(label: const Text('Tag'), onPressed: () {}),
  ),
  _Control(
    'FushiActionChipControl',
    (_) => FushiActionChipControl(label: const Text('Add'), onPressed: () {}),
  ),
  _Control(
    'FushiListTileControl',
    (_) => FushiListTileControl(
      leading: const Icon(Icons.style),
      title: const Text('Basic card'),
      subtitle: const Text('Front / back'),
      onTap: () {},
    ),
  ),
  _Control(
    'FushiListTile',
    (_) => FushiListTile(
      title: 'Audio card',
      subtitle: 'Listening',
      icon: Icons.headphones,
      selected: false,
      onTap: () {},
    ),
  ),
  _Control(
    'FushiExpansionTile',
    (_) => const FushiExpansionTile(
      title: Text('Advanced'),
      children: <Widget>[Text('Hidden option')],
    ),
  ),
  _Control(
    'FushiLinearProgressIndicator',
    (_) => const FushiLinearProgressIndicator(value: 0.3),
  ),
  _Control(
    'FushiCircularProgressIndicator',
    (_) => const FushiCircularProgressIndicator(),
  ),
  _Control(
    'FushiInlineNotice',
    (_) => const FushiInlineNotice(message: 'Cards are added to the deck.'),
  ),
  _Control(
    'FushiTag',
    (_) => const FushiTag(text: 'New', tone: FushiTagTone.neutral),
  ),
  _Control(
    'FushiMarquee',
    (_) => const FushiMarquee(text: 'A long scrolling title'),
  ),
  _Control(
    'FushiToggleButton',
    (_) => FushiToggleButton(
      selected: true,
      onChanged: _noop,
      label: const Text('Bold'),
    ),
  ),
  _Control(
    'FushiSplitButton',
    (_) => FushiSplitButton(
      label: const Text('Export'),
      onPressed: () {},
      menuChildren: const <Widget>[Text('As CSV')],
    ),
  ),
  _Control(
    'FushiFilledButton',
    (_) => FushiFilledButton(onPressed: () {}, child: const Text('Save')),
  ),
  _Control(
    'FushiDialogColorPicker',
    (_) =>
        FushiDialogColorPicker(pickerColor: Colors.teal, onColorChanged: _noop),
  ),
  _Control(
    'AdaptiveSettingsRow',
    (_) => const AdaptiveSettingsRow(
      title: 'Field',
      subtitle: 'Where the word goes',
      trailing: Text('Front'),
    ),
  ),
  _Control(
    'AdaptiveSettingsSwitchRow',
    (_) => AdaptiveSettingsSwitchRow(
      title: 'Add audio',
      value: true,
      onChanged: _noop,
    ),
  ),
  _Control(
    'AdaptiveSettingsSegmentedRow',
    (_) => AdaptiveSettingsSegmentedRow<int>(
      title: 'Unit',
      segments: _segments,
      selected: 0,
      onChanged: _noop,
    ),
  ),
  _Control(
    'FushiSegmentedStrip',
    (_) => FushiSegmentedStrip<int>(
      segments: _segments,
      selected: 0,
      onChanged: _noop,
    ),
  ),
  _Control(
    'AdaptiveSettingsPickerRow',
    (_) => AdaptiveSettingsPickerRow<int>(
      title: 'Note type',
      options: const <AdaptiveSettingsPickerOption<int>>[
        AdaptiveSettingsPickerOption<int>(value: 0, label: 'Basic'),
        AdaptiveSettingsPickerOption<int>(value: 1, label: 'Audio'),
      ],
      selected: 0,
      onChanged: _noop,
    ),
  ),
  _Control(
    'AdaptiveSettingsStepperRow',
    (_) => AdaptiveSettingsStepperRow(
      title: 'New cards per day',
      value: 20,
      step: 1,
      min: 0,
      max: 100,
      format: (double v) => v.toStringAsFixed(0),
      onChanged: _noop,
    ),
  ),
  _Control(
    'AdaptiveSettingsStepperGridRow',
    (_) => AdaptiveSettingsStepperGridRow(
      cells: <SettingsStepperCell>[
        for (final String side in <String>['Top', 'Bottom', 'Left', 'Right'])
          SettingsStepperCell(
            id: side,
            label: side,
            semanticLabel: '$side margin',
            value: 4,
            step: 1,
            min: 0,
            max: 50,
            format: (double v) => v.toStringAsFixed(0),
            onChanged: _noop,
          ),
      ],
    ),
  ),
  _Control(
    'AdaptiveSettingsSliderRow',
    (_) => AdaptiveSettingsSliderRow(
      title: 'Volume',
      value: 0.5,
      onChanged: _noop,
    ),
  ),
  _Control(
    'FushiTabBar',
    (_) => const DefaultTabController(
      length: 2,
      child: FushiTabBar(
        tabs: <Widget>[
          Tab(text: 'Chapter'),
          Tab(text: 'Volume'),
        ],
      ),
    ),
  ),
  _Control(
    'FushiTextFieldControl (numeric form row)',
    (_) => const FushiAppleFormRowScope(
      label: 'Font size',
      child: FushiTextFieldControl(
        keyboardType: TextInputType.number,
        decoration: InputDecoration(suffixText: 'px'),
      ),
    ),
  ),
  _Control(
    'AdaptiveSettingsNavigationRow',
    (_) => AdaptiveSettingsNavigationRow(title: 'Fields', onTap: () {}),
  ),
];

enum _Design {
  fushi('Fushi', glassDesign: false, glass: FushiGlassMaterial.off),
  // 默认外观的控件改走自绘实色件（2026-12-24 拍板）后，M3E 分支只剩墨水屏。
  m3e(
    'M3E e-ink',
    glassDesign: false,
    glass: FushiGlassMaterial.off,
    eink: true,
  ),
  apple('Apple', glassDesign: true, glass: FushiGlassMaterial.off),
  appleGlass(
    'Apple premium glass',
    glassDesign: true,
    glass: FushiGlassMaterial.premium,
  );

  const _Design(
    this.label, {
    required this.glassDesign,
    required this.glass,
    this.eink = false,
  });

  final String label;
  final bool glassDesign;
  final FushiGlassMaterial glass;
  final bool eink;
}

/// 对话框宿主：FushiAlertDialog 默认（scrollable: null → FushiDialogContentScroll）
/// 与 Flutter 裸 AlertDialog。正文是典型表单列：标签 + 控件，横向撑满。
Widget _host(bool fushi, Widget control) {
  final Widget content = Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[const Text('Setting'), control],
  );
  final List<Widget> actions = <Widget>[
    TextButton(onPressed: () {}, child: const Text('OK')),
  ];
  return fushi
      ? FushiAlertDialog(
          title: const Text('Dialog'),
          content: content,
          actions: actions,
        )
      : AlertDialog(
          title: const Text('Dialog'),
          content: content,
          actions: actions,
        );
}

Future<void> _pumpInDialog(
  WidgetTester tester, {
  required _Design design,
  required TargetPlatform platform,
  required bool fushiDialog,
  required _Control control,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        textTheme: Typography.material2021().black,
        glass: design.glass,
        glassDesign: design.glassDesign,
        eink: design.eink,
      ).copyWith(platform: platform),
      builder: (BuildContext context, Widget? child) =>
          FushiGlassScope(child: child!),
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (BuildContext context) =>
                _host(fushiDialog, control.build(context)),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

/// 每个文件允许的裸 `LayoutBuilder(` 个数（不含注释）。这些要么是页面级组件，
/// 要么已由外层回答固有尺寸（`FushiIntrinsicSize` / `settingsRowIntrinsicSize` /
/// FushiMarquee 的 _MarqueeIntrinsics），不会把 LayoutBuilder 暴露给对话框的
/// IntrinsicWidth（逐项理由见注释）。只减不增：删掉一个就把数字调小。
const Map<String, int> _pageLevelLayoutBuilders = <String, int>{
  // 页面级（页头 / 标题栏 / 导航 / 外壳 / 封面墙 / 继续阅读 / 播放器 / 统计图 /
  // 菜单路由 / 背景层），不会成为对话框正文。
  'lib/src/utils/adaptive/adaptive_navigation.dart': 6,
  'lib/src/utils/adaptive/fushi_tabletop_split.dart': 1,
  // 封面放大进详情：整页路由的过场层，尺寸就是整屏。
  'lib/src/utils/adaptive/fushi_zoom_layer.dart': 1,
  'lib/src/utils/adaptive/nav_rail/apple_sidebar_tabs.part.dart': 1,
  'lib/src/utils/adaptive/nav_rail/nav_rail_peek.part.dart': 1,
  'lib/src/utils/components/apple/apple_bar_chart.dart': 1,
  // 屏幕底部的提示浮层，不在对话框里。
  'lib/src/utils/components/fushi_apple_toast_hud.dart': 1,
  'lib/src/utils/components/fushi_continue_blocks.dart': 3,
  'lib/src/utils/components/fushi_continue_card_row.dart': 1,
  'lib/src/utils/components/fushi_continue_hero.dart': 2,
  'lib/src/utils/components/fushi_cover_block.dart': 3,
  'lib/src/utils/components/fushi_cover_block_layout.dart': 2,
  'lib/src/utils/components/fushi_desktop_title_bar.dart': 1,
  'lib/src/utils/components/fushi_download_progress.dart': 1,
  // 「浏览」页正文的左栏外壳：按正文宽判左栏 / chip，整页组件，不进对话框。
  'lib/src/utils/components/browse_rail.dart': 1,
  // 第二处是页头 tier 版式：按页宽判标题与页签分段同一行还是各占一行。
  // 「在线源」工具行：按正文宽把筛选摆成下拉还是收进搜索框尾，整页组件，不进对话框。
  'lib/src/utils/components/fushi_flat_list.dart': 1,
  'lib/src/utils/components/fushi_floating_chrome.dart': 2,
  'lib/src/utils/components/fushi_floating_toolbar.dart': 1,
  'lib/src/utils/components/fushi_logo_title.dart': 2,
  'lib/src/utils/components/fushi_m3e_player.dart': 4,
  'lib/src/utils/components/fushi_masthead_scaffold.dart': 7,
  // 自 fushi_material_components.dart 拆出（#5577）：日志面板（整页），合计不变（1 + 3 = 4）。
  'lib/src/utils/components/fushi_log_and_editor_panels.dart': 1,
  // 页头行 / 页头动作 / 工具页脚手架。
  'lib/src/utils/components/fushi_material_components.dart': 3,
  // 制卡结果浮层（toast），不在对话框里。
  'lib/src/utils/components/fushi_mine_notice_card.dart': 1,
  'lib/src/utils/components/fushi_now_playing_bar.dart': 1,
  'lib/src/utils/components/fushi_now_playing_bar_apple.part.dart': 1,
  // 其中一处是「浏览」的并列标题按可用宽缩字号 / 折行，只由页头
  // （FushiFloatingChromeBar）画。
  'lib/src/utils/components/fushi_page_masthead.dart': 4,
  'lib/src/utils/components/fushi_poster_block.dart': 1,
  'lib/src/utils/components/fushi_reorderable_grid.dart': 1,
  'lib/src/utils/components/fushi_search.dart': 1,
  // 顶栏 / 底栏的滚动边缘渐隐，Positioned 定尺寸。
  'lib/src/utils/components/glass/fushi_apple_scroll_chrome.dart': 1,
  'lib/src/utils/components/glass/fushi_glass_overlays.dart': 1,
  'lib/src/utils/components/page_backdrop_layer.dart': 1,
  'lib/src/utils/components/prebaked_blur_image.dart': 1,
  // 第三处是卡片副行尾部的标签（ShelfMetaTags 按可用宽决定平铺几枚），恒在
  // ShelfCardMeta 自己那层 LayoutBuilder 之内。
  'lib/src/utils/components/shelf_cover_material.dart': 3,
  // 从 shelf_card_widgets.dart 原样搬出（卡片标题 / 页头页名的全名提示）。
  'lib/src/utils/components/title_overflow_tooltip.dart': 1,
  'lib/src/utils/components/stat_contribution_heatmap.dart': 1,
  // 装盒字号：按父级给的盒子（宽高都有界）取字号，只用在封面块 / 发现块的
  // 固定标题盒里；对话框正文没有可装的盒子。
  'lib/src/utils/components/fushi_fit_text.dart': 1,
  'lib/src/utils/components/fushi_fit_title.dart': 1,
  // 带文字的 FAB（页面浮动按钮）。
  'lib/src/utils/components/glass/fushi_expressive_controls.dart': 1,
  // 以下在对话框里安全：外层由 `FushiIntrinsicSize` 回答固有尺寸（表里的
  // 控件覆盖），或 LayoutBuilder 位于定尺寸父级之内、固有查询到不了它。
  // 取色器（FushiIntrinsicSize）。
  'lib/src/utils/components/fushi_dialog_color_picker.dart': 1,
  // 五个是页面级导航栏 / 工具栏；另一个是铺满档页签条（FushiIntrinsicSize，表里
  // 的 FushiTabBar 覆盖）。
  'lib/src/utils/components/glass/fushi_glass_bars.dart': 6,
  // 表单行里的数值字段（FushiIntrinsicSize）。
  'lib/src/utils/components/glass/fushi_glass_inputs.dart': 1,
  // 多选栏（FushiIntrinsicSize）。
  'lib/src/utils/components/batch_action_bar.dart': 1,
  // 可展开的长文（_ExpandableIntrinsics，高度随宽度变）。
  'lib/src/utils/components/fushi_expandable_text.dart': 1,
  // 跑马灯（_MarqueeIntrinsics，带基线）。
  'lib/src/utils/components/fushi_marquee.dart': 1,
  // Apple 滑条（竖直时按列宽缩圆钮）/ 区间滑条、Apple 分段
  // 主形态与分段控件本体（FushiIntrinsicSize）。
  'lib/src/utils/components/glass/fushi_glass_toggles.dart': 5,
  // 设置行、分段行、分段条、Apple 选择行、步进网格行（FushiIntrinsicSize /
  // settingsRowIntrinsicSize）；MD3 选择行的下拉、滑条行的 trailing 与紧凑档
  // 标题都在 AdaptiveSettingsRow 之内。
  'lib/src/utils/components/settings_shared.dart': 8,
};

final RegExp _layoutBuilderCall = RegExp(r'\bLayoutBuilder\(');

Map<String, int> _scanLayoutBuilders() {
  final Map<String, int> counts = <String, int>{};
  for (final String root in <String>[
    'lib/src/utils/components',
    'lib/src/utils/adaptive',
  ]) {
    for (final SourceFile file in dartSourcesUnder(root)) {
      final int n = _layoutBuilderCall.allMatches(file.maskedCode).length;
      if (n > 0) counts[file.path] = n;
    }
  }
  return counts;
}

void main() {
  late bool Function() originalShaderSupport;
  setUp(() {
    originalShaderSupport = debugShaderFilterSupported;
    debugShaderFilterSupported = () => true;
  });
  tearDown(() => debugShaderFilterSupported = originalShaderSupport);

  for (final _Design design in _Design.values) {
    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.windows,
      TargetPlatform.macOS,
    ]) {
      group('${design.label} / ${platform.name}', () {
        for (final _Control control in _controls) {
          testWidgets('${control.name} lays out inside FushiAlertDialog and '
              'AlertDialog', (WidgetTester tester) async {
            tester.view.physicalSize = const Size(1200, 900);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            for (final bool fushiDialog in <bool>[true, false]) {
              await _pumpInDialog(
                tester,
                design: design,
                platform: platform,
                fushiDialog: fushiDialog,
                control: control,
              );
              final Object? error = tester.takeException();
              expect(
                error,
                isNull,
                reason:
                    '${control.name} in '
                    '${fushiDialog ? 'FushiAlertDialog' : 'AlertDialog'} '
                    '(${design.label}, ${platform.name}) threw: $error',
              );
              // 换宿主前清树，免得上一棵树的状态（动画、焦点）带进下一轮。
              await tester.pumpWidget(const SizedBox.shrink());
            }
          });
        }
      });
    }
  }

  test('no new bare LayoutBuilder in shared components (ratchet)', () {
    final Map<String, int> actual = _scanLayoutBuilders();
    final List<String> problems = <String>[];
    for (final MapEntry<String, int> e in actual.entries) {
      final int allowed = _pageLevelLayoutBuilders[e.key] ?? 0;
      if (e.value > allowed) {
        problems.add(
          '${e.key}: ${e.value} LayoutBuilder(s), allowed $allowed. A '
          'LayoutBuilder cannot answer intrinsic sizes, so it breaks any '
          'dialog (IntrinsicWidth) it ends up in. Measure the rendered size '
          'when you need it or answer intrinsics in a RenderBox, and add the '
          'control to the table in this test; only bump the count for '
          'page-level widgets that never sit in dialog content.',
        );
      }
    }
    for (final MapEntry<String, int> e in _pageLevelLayoutBuilders.entries) {
      final int now = actual[e.key] ?? 0;
      if (now < e.value) {
        problems.add(
          '${e.key}: allowance ${e.value} but only $now left; lower it '
          '(ratchet only goes down).',
        );
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });
}
