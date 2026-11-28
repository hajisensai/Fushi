import 'ledger.dart';

/// 一种受管的框架控件（类，或 `showDatePicker` 这类弹出它的顶层函数）：该改用
/// 什么，以及哪些「组件实现层」可以用它。
final class DesignControl {
  const DesignControl(this.why, this.implementationLayer);

  /// 进违规消息：该用哪个设计系统入口、为什么。
  final String why;

  /// 仓库相对路径前缀：设计系统包装本身在这里构造原控件是本职，不计数。
  final List<String> implementationLayer;
}

/// `fushi_no_raw_design_controls` 的账：受管控件、各自的实现层、现存豁免。
/// 规则说明见 `lib/src/rules/no_raw_design_controls.dart`。
abstract final class DesignControls {
  static const String ruleName = 'fushi_no_raw_design_controls';

  /// 交互控件的包装实现层（2026-10 统一 M3E：MD3 下包装才是 M3 Expressive——
  /// 按压形变 / 尺寸档 / 波浪进度 / 开关图标，Apple 下包装才映射到 iOS 原生形态）。
  static const List<String> _interactiveLayer = <String>[
    'fushi/lib/src/utils/components/glass/',
    // FushiSelectableChip / FushiActionChip / FushiPreviewSwitch 等包装本体。
    'fushi/lib/src/utils/components/fushi_material_components.dart',
    // adaptive* 系列（含隐藏的 Cupertino 渲染器分支）。
    'fushi/lib/src/utils/adaptive/adaptive_widgets.dart',
    // 下载进度环包装（墨水屏分支的静止原环）。
    'fushi/lib/src/utils/components/fushi_download_progress.dart',
    // 视频 M3E chrome：FushiPressMorph 的 builder 里构造原按钮。
    'fushi/lib/src/media/video/video_m3e_chrome.dart',
    // FushiRefreshIndicator / 波浪进度等反馈件的包装本体。
    'fushi/lib/src/utils/components/fushi_m3e_feedback.dart',
    // FushiIconButton 包装本体：MD3 路径就是官方 M3E IconButton。
    'fushi/lib/src/utils/components/fushi_icon_button.dart',
  ];

  static const DesignControl _interactive = DesignControl(
    'use the Fushi* wrapper (FushiFilledButton / FushiSwitch / FushiSlider / '
    'FushiFab / FushiCircularProgressIndicator ..., see '
    'lib/src/utils/components/glass/fushi_glass_controls.dart).',
    _interactiveLayer,
  );

  // 分段选择一律走设计系统（用户 2026-10-16）：原生 SegmentedButton 在 Material
  // 下画旧版 MD3 描边分段，Apple 下拿不到 iOS 分段控件。BUG-4205：段宽只走
  // fushiSegmentWidths / FushiSegmentRow 一处，原生 Cupertino 分段等宽、最长段先
  // 被截断。分段控件没有实现层：唯一用到原 SegmentedButton 的是 M3E 胶囊分段
  // FushiPillSegmentedButton 的那一处继承，按 `extends SegmentedButton` 精确登记
  // 在豁免表里。
  static const DesignControl _segmented = DesignControl(
    'use adaptiveSegmentedButton(...) / AdaptiveSettingsSegmentedRow '
    '(M3E capsule / iOS segmented) or FushiSegmentedButton (multi-select, '
    'vertical, empty selection); segment widths come from fushiSegmentWidths '
    '(BUG-4205).',
    <String>[],
  );

  // 提示条 / tooltip / 徽标 / 下拉刷新 / 头像角标 / 锚定菜单 / 日期时间选择
  // （2026-10-05「所有组件都是 m3e」；后三类是 2026-11-24「material 就是
  // material，cupertino 就是 cupertino」收口时加的）：这些 SDK 件只有 M3E 外观，
  // 页面里直接用就会在 Apple 主题下混搭。它们没有按前缀放行的实现层，包装本体里
  // 的每一处都在豁免表里精确登记。
  static const DesignControl _snackBar = DesignControl(
    'use FushiSnackBar (or FushiToast).',
    <String>[],
  );
  static const DesignControl _tooltip = DesignControl(
    'use FushiTooltip / FushiRichTooltip.',
    <String>[],
  );
  static const DesignControl _badge = DesignControl(
    'use FushiBadgeControl.',
    <String>[],
  );
  static const DesignControl _refresh = DesignControl(
    'use FushiRefreshIndicator (MD3 indicator / Apple pull-to-refresh spinner).',
    <String>[],
  );
  static const DesignControl _avatar = DesignControl(
    'use FushiThumbnailPlayBadge for thumbnail play badges; a bare '
    'CircleAvatar only has the M3E look.',
    <String>[],
  );
  static const DesignControl _menuAnchor = DesignControl(
    'use FushiMenuAnchor (glass menu panel under the Apple theme).',
    <String>[],
  );
  static const DesignControl _picker = DesignControl(
    'use showFushiDatePicker / showFushiTimePicker (CupertinoDatePicker sheet '
    'under the Apple theme).',
    <String>[],
  );

  /// 受管的框架顶层函数（按函数名；函数必须来自框架库，见规则类的 `_isFrameworkLibrary`）。
  static const Map<String, DesignControl> functions = <String, DesignControl>{
    'showDatePicker': _picker,
    'showTimePicker': _picker,
    'showDateRangePicker': _picker,
  };

  /// 受管的框架控件（按类名；类必须来自框架库）。
  static const Map<String, DesignControl> controls = <String, DesignControl>{
    'ElevatedButton': _interactive,
    'FilledButton': _interactive,
    'OutlinedButton': _interactive,
    'TextButton': _interactive,
    'IconButton': _interactive,
    'FloatingActionButton': _interactive,
    'Switch': _interactive,
    'SwitchListTile': _interactive,
    'Checkbox': _interactive,
    'CheckboxListTile': _interactive,
    'Radio': _interactive,
    'RadioListTile': _interactive,
    'Slider': _interactive,
    'RangeSlider': _interactive,
    'FilterChip': _interactive,
    'ChoiceChip': _interactive,
    'ActionChip': _interactive,
    'InputChip': _interactive,
    'Chip': _interactive,
    'ToggleButtons': _interactive,
    'LinearProgressIndicator': _interactive,
    'CircularProgressIndicator': _interactive,
    'CupertinoSwitch': _interactive,
    'CupertinoSlider': _interactive,
    'CupertinoButton': _interactive,
    'CupertinoActivityIndicator': _interactive,
    'SegmentedButton': _segmented,
    'CupertinoSlidingSegmentedControl': _segmented,
    'CupertinoSegmentedControl': _segmented,
    // BUG-4205：框架 TabBar 的非滚动铺满档把每个页签包一层 Expanded 等分，最长
    // 页签先显示不全；FushiTabBar 的 MD3 分支是唯一已知存量（见豁免表）。
    'TabBar': DesignControl(
      'use FushiTabBar; the framework TabBar fill splits tabs equally '
      '(BUG-4205).',
      <String>[],
    ),
    // 列表与卡片统一为 M3E（2026-10-05）：裸控件绕过形状分级、分段列表形变、
    // Apple inset grouped 行、焦点契约与墨水屏描边。
    'ListTile': DesignControl(
      'use FushiListItem / FushiListTileControl (same parameters) or '
      'FushiGroupedList / FushiGroupedListItem / SliverFushiGroupedList.',
      <String>[],
    ),
    'Card': DesignControl(
      'use FushiCard (variant / tone) or FushiCardControl (same parameters).',
      <String>[],
    ),
    'SnackBar': _snackBar,
    'Tooltip': _tooltip,
    'Badge': _badge,
    'RefreshIndicator': _refresh,
    'CircleAvatar': _avatar,
    'MenuAnchor': _menuAnchor,
  };

  /// 2026-10 统一 M3E 时盘点出的待迁移存量（多为并行改动中的文件或隐藏的
  /// Cupertino 渲染器分支）。2026-11-28 迁入 lint 时按真实构造重新计数：旧文本
  /// 守卫把 books.part.dart 与 reader_quick_settings_sheet.dart 的注释 / 非构造
  /// 引用也算了进去，这里只剩真实构造。
  static const String _pending = '待迁移存量（2026-10 统一 M3E 盘点），改用 Fushi* 包装';

  /// 原文本守卫 m3e_raw_component_ratchet_guard_test 的白名单（2026-11-28 并入
  /// 本规则）：包装本体里的原控件，以及还没迁走的页面存量。
  static const String _m3ePending = '2026-10-05 M3E 收口时的存量（包装本体或待迁移），只减不增';

  /// 框架自带的 BackButton / CloseButton 继承 IconButton，画出来就是原 M3 图标
  /// 按钮。旧文本守卫按名字匹配看不见它们；2026-11-28 改按父类链判定时盘点出
  /// 这批存量。
  static const String _frameworkSubclass =
      '框架的 BackButton / CloseButton（继承 IconButton）存量，待改用 FushiIconButton';

  /// 「继承受管控件」这种命中的 kind。
  static String subclassKind(String control) => 'extends $control';

  // ALLOWANCES-BEGIN
  static const List<Allowance> exemptions = <Allowance>[
    Allowance(
      'fushi/lib/src/utils/components/fushi_pill_segmented_button.dart',
      'extends SegmentedButton',
      1,
      'M3E 胶囊分段本体：继承 SegmentedButton 复用选择状态机，只换 style 与 '
          '段宽分配（fushiSegmentWidths）',
    ),
    Allowance(
      'fushi/lib/src/utils/components/glass/fushi_glass_bars.dart',
      'TabBar',
      4,
      'FushiTabBar 的 MD3 分支用框架 TabBar（含分段胶囊 _FushiM3eSegmentedTabs），'
          '改自绘待拍板（BUG-4205）',
    ),
    Allowance(
      'fushi/lib/src/utils/components/glass/fushi_glass_lists.dart',
      'ListTile',
      1,
      'FushiListTileControl 的 MD3 分支构造原 ListTile',
    ),
    Allowance(
      'fushi/lib/src/utils/components/glass/fushi_glass_lists.dart',
      'Card',
      3,
      'FushiCardControl 的 MD3 分支构造原 Card / Card.filled / Card.outlined',
    ),
    Allowance(
      'fushi/lib/src/media/audiobook/audiobook_play_bar.dart',
      'LinearProgressIndicator',
      1,
      _pending,
    ),
    Allowance(
      'fushi/lib/src/media/audiobook/reader_quick_settings_sheet.dart',
      'CupertinoButton',
      1,
      _pending,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/profile_management_page.dart',
      'CupertinoButton',
      1,
      _pending,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi/chrome.part.dart',
      'IconButton',
      1,
      _pending,
    ),
    Allowance(
      'fushi/lib/src/profile/profile_selector.dart',
      'CupertinoButton',
      1,
      _pending,
    ),
    Allowance(
      'fushi/lib/src/reader/reader_panel_chrome_kit.dart',
      'LinearProgressIndicator',
      1,
      _pending,
    ),
    Allowance(
      'fushi/lib/src/reader/reader_panel_kit.dart',
      'FilledButton',
      1,
      _pending,
    ),
    Allowance(
      'fushi/lib/src/settings/master_detail_settings_sheet.dart',
      'CupertinoButton',
      1,
      _pending,
    ),
    Allowance(
      'fushi/lib/src/sync/sync_settings_schema/account.part.dart',
      'CupertinoButton',
      2,
      _pending,
    ),
    Allowance(
      'fushi/lib/src/utils/components/fushi_m3e_overlays.dart',
      'Checkbox',
      1,
      _pending,
    ),
    Allowance(
      'fushi/lib/src/utils/components/settings_shared.dart',
      'CupertinoButton',
      1,
      _pending,
    ),
    Allowance(
      'fushi/lib/src/media/audiobook/lyrics_player/lyrics_player_md3.dart',
      'Tooltip',
      1,
      _m3ePending,
    ),
    Allowance(
      'fushi/lib/src/media/video/video_m3e_chrome.dart',
      'Tooltip',
      1,
      _m3ePending,
    ),
    Allowance(
      'fushi/lib/src/utils/components/fushi_m3e_feedback.dart',
      'Tooltip',
      1,
      _m3ePending,
    ),
    Allowance(
      'fushi/lib/src/utils/components/fushi_material_components.dart',
      'Tooltip',
      2,
      _m3ePending,
    ),
    Allowance(
      'fushi/lib/src/utils/components/glass/fushi_expressive.dart',
      'Tooltip',
      1,
      _m3ePending,
    ),
    Allowance(
      'fushi/lib/src/utils/components/glass/fushi_glass_feedback.dart',
      'Tooltip',
      2,
      _m3ePending,
    ),
    Allowance(
      'fushi/lib/src/utils/components/glass/fushi_glass_overlays.dart',
      'Tooltip',
      1,
      _m3ePending,
    ),
    Allowance(
      'fushi/lib/src/utils/components/glass/fushi_glass_lists.dart',
      'Badge',
      2,
      _m3ePending,
    ),
    Allowance(
      'fushi/lib/src/utils/components/fushi_m3e_feedback.dart',
      'RefreshIndicator',
      1,
      'FushiRefreshIndicator 的 MD3 分支本体',
    ),
    Allowance(
      'fushi/lib/src/utils/components/fushi_date_time_picker.dart',
      'showDatePicker',
      1,
      'showFushiDatePicker 的 M3E 分支本体（Apple 分支是 CupertinoDatePicker）',
    ),
    Allowance(
      'fushi/lib/src/utils/components/fushi_date_time_picker.dart',
      'showTimePicker',
      1,
      'showFushiTimePicker 的 M3E 分支本体（Apple 分支是 CupertinoDatePicker）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/stat_range_bar.dart',
      'showDateRangePicker',
      1,
      '区间选择暂无 Apple 版（待补），存量',
    ),
    Allowance(
      'fushi/lib/src/utils/components/fushi_thumbnail_play_badge.dart',
      'CircleAvatar',
      1,
      'FushiThumbnailPlayBadge 的 M3E 分支本体',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/fushi_web_browser_page.dart',
      'CircleAvatar',
      1,
      _m3ePending,
    ),
    Allowance(
      'fushi/lib/src/utils/components/glass/fushi_glass_overlays.dart',
      'MenuAnchor',
      1,
      _m3ePending,
    ),
    Allowance(
      'fushi/lib/src/utils/components/glass/fushi_expressive_controls.dart',
      'MenuAnchor',
      1,
      _m3ePending,
    ),
    Allowance(
      'fushi/lib/src/utils/components/glass/fushi_glass_overlays.dart',
      'extends SnackBar',
      1,
      'FushiSnackBar 本体：继承 SnackBar 才能交给 ScaffoldMessenger，外观全部自绘',
    ),
    Allowance(
      'fushi/lib/src/media/manga/interconnect/interconnect_manga_browse_page.dart',
      'IconButton',
      1,
      _frameworkSubclass,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/gal_lookup_samples_dialog.dart',
      'IconButton',
      1,
      _frameworkSubclass,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/kavita/kavita_browse_page.dart',
      'IconButton',
      3,
      _frameworkSubclass,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/media_server/media_server_aggregate_search_view.dart',
      'IconButton',
      1,
      _frameworkSubclass,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/media_server/media_server_detail_view.dart',
      'IconButton',
      1,
      _frameworkSubclass,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/media_server/media_server_grid_view.dart',
      'IconButton',
      1,
      _frameworkSubclass,
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/media_server/media_server_home_view.dart',
      'IconButton',
      1,
      _frameworkSubclass,
    ),
  ];
  // ALLOWANCES-END

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: const <String>['fushi/lib/'],
    kinds: <String>{
      ...functions.keys,
      for (final String control in controls.keys) ...<String>[
        control,
        subclassKind(control),
      ],
    },
    allowances: exemptions,
    // 继承受管控件（`extends X`）与构造 X 用同一份实现层。
    uncounted: <String, List<String>>{
      for (final MapEntry<String, DesignControl> e in functions.entries)
        e.key: e.value.implementationLayer,
      for (final MapEntry<String, DesignControl> e in controls.entries) ...{
        e.key: e.value.implementationLayer,
        subclassKind(e.key): e.value.implementationLayer,
      },
    },
  );
}
