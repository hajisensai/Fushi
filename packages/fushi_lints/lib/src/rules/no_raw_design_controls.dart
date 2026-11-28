import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../ratchet.dart';

/// 一种受管的框架控件（类，或 `showDatePicker` 这类弹出它的顶层函数）：该改用
/// 什么，以及哪些「组件实现层」可以用它。
final class DesignControl {
  const DesignControl(this.why, this.implementationLayer);

  /// 进违规消息：该用哪个设计系统入口、为什么。
  final String why;

  /// 仓库相对路径前缀：设计系统包装本身在这里构造原控件是本职，不计数。
  final List<String> implementationLayer;
}

/// `fushi/lib` 下禁止直接构造会绕过设计系统分派的原生 Material / Cupertino 控件。
///
/// 按解析出的**元素**判定（不看名字字面量），所以 `FushiSegmentedButton`、
/// `SegmentedButton.styleFrom`、注释和字符串都不算；别名导入、加前缀、typedef、
/// 构造函数 tear-off（`IconButton.new`）、点简写（`.filled(...)`）也逃不掉。
///
/// 「用到原控件」有四种形状，都算命中：
/// 0. 引用受管的框架顶层函数（`showDatePicker(...)`，调用与 tear-off 都算）；
/// 1. 引用受管控件自己的构造函数（调用、tear-off、重定向工厂）；
/// 2. 声明一个继承受管控件的类（`class X extends SegmentedButton<T>`，含经中间
///    类间接继承、`class X = Y with M`）——`super(...)` 不是构造表达式，但画
///    出来的就是原控件。kind 记作 `extends <控件>`，与构造分开计数：登记了继承
///    的实现文件不因此获准再去构造原控件；
/// 3. 构造别的包里继承受管控件的类（第三方的 `class Fancy extends Switch`，
///    以及框架自带的 `BackButton` / `CloseButton`——它们继承 IconButton）。
///    本包自己的子类不在这一条里：它的声明已由第 2 条管住。
///
/// 两种放行：
/// - [DesignControl.implementationLayer]：包装 / 设计系统实现文件，不限次数；
/// - [exemptions]：尚未迁移的存量，精确到文件、控件与个数，只减不增。
class NoRawDesignControls extends RatchetedRule {
  NoRawDesignControls()
    : super(name: ruleName, description: '页面层裸 Material / Cupertino 控件');

  static const String ruleName = 'fushi_no_raw_design_controls';

  static const LintCode code = LintCode(
    ruleName,
    "Don't use the raw {0} here: {1}",
    correctionMessage:
        'Use the design-system component; only the component implementation '
        'may build the framework control (see '
        'packages/fushi_lints/lib/src/rules/no_raw_design_controls.dart).',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} raw {0} use(s) in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/rules/no_raw_design_controls.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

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

  /// 受管的框架顶层函数（按函数名；函数必须来自 [_isFrameworkLibrary]）。
  static const Map<String, DesignControl> functions = <String, DesignControl>{
    'showDatePicker': _picker,
    'showTimePicker': _picker,
    'showDateRangePicker': _picker,
  };

  /// 受管的框架控件（按类名；类必须来自 [_isFrameworkLibrary]）。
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

  /// 定义这些控件的库：拆包后的 `material_ui` / `cupertino_ui`，以及 SDK 内的
  /// 旧 `package:flutter/`（旧 import 本身另有 fushi_no_legacy_design_import 管）。
  static bool _isFrameworkLibrary(Uri uri) =>
      uri.isScheme('package') &&
      (uri.path.startsWith('material_ui/') ||
          uri.path.startsWith('cupertino_ui/') ||
          uri.path.startsWith('flutter/'));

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

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<Allowance> get allowances => exemptions;

  @override
  Set<String> get managedKinds => <String>{
    ...functions.keys,
    for (final String control in controls.keys) ...<String>[
      control,
      subclassKind(control),
    ],
  };

  @override
  bool appliesTo(String repoPath) => repoPath.startsWith('fushi/lib/');

  /// [element] 是受管的框架控件时返回它的登记名，否则 null。
  static String? managedControl(InterfaceElement element) {
    final String? name = element.name;
    return name != null &&
            controls.containsKey(name) &&
            _isFrameworkLibrary(element.library.uri)
        ? name
        : null;
  }

  /// [element] 的父类链上（不含自己）第一个受管的框架控件；没有返回 null。
  static String? managedSuperclass(InterfaceElement element) {
    final Set<InterfaceElement> seen = <InterfaceElement>{element};
    InterfaceElement? current = element.supertype?.element;
    while (current != null && seen.add(current)) {
      final String? control = managedControl(current);
      if (control != null) return control;
      current = current.supertype?.element;
    }
    return null;
  }

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final String path = repoRelativePath(context)!;
    final _Collector collector = _Collector(
      path,
      _packageOf(context.libraryElement?.uri),
    );
    unit.accept(collector);
    return collector.sites;
  }

  /// `package:<名字>/…` 的包名；别的 scheme 返回 null。
  static String? _packageOf(Uri? uri) =>
      uri != null && uri.isScheme('package') && uri.pathSegments.isNotEmpty
      ? uri.pathSegments.first
      : null;
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.path, this.ownPackage);

  final String path;

  /// 正在分析的库所属的包；本包里的子类由声明处管，构造它不算命中。
  final String? ownPackage;

  final List<RuleSite> sites = <RuleSite>[];

  void _hit(AstNode node, String control, String kind, [String prefix = '']) {
    _add(node, NoRawDesignControls.controls[control]!, kind, prefix);
  }

  void _add(AstNode node, DesignControl spec, String kind, String prefix) {
    if (spec.implementationLayer.any(path.startsWith)) return;
    sites.add(RuleSite(node, kind, '$prefix${spec.why}'));
  }

  /// 引用了 [constructor]（调用 / tear-off / 重定向工厂 / 点简写）。
  void _constructorUse(AstNode node, Element? constructor) {
    if (constructor is! ConstructorElement) return;
    final InterfaceElement type = constructor.enclosingElement;
    final String? own = NoRawDesignControls.managedControl(type);
    if (own != null) {
      _hit(node, own, own);
      return;
    }
    if (NoRawDesignControls._packageOf(type.library.uri) == ownPackage) return;
    final String? inherited = NoRawDesignControls.managedSuperclass(type);
    if (inherited != null) {
      _hit(node, inherited, inherited, '${type.name} extends $inherited; ');
    }
  }

  /// 声明了一个父类链上有受管控件的类；[superclass] 是报告位置。
  void _subclass(AstNode superclass, InterfaceElement? declared) {
    if (declared == null) return;
    final String? control = NoRawDesignControls.managedSuperclass(declared);
    if (control != null) {
      _hit(
        superclass,
        control,
        NoRawDesignControls.subclassKind(control),
        'subclassing it still renders the raw control; ',
      );
    }
  }

  @override
  void visitConstructorName(ConstructorName node) {
    // 不再往下走：下面的标识符解析到同一个构造函数，会重复计数。
    _constructorUse(node, node.element);
  }

  @override
  void visitDotShorthandConstructorInvocation(
    DotShorthandConstructorInvocation node,
  ) {
    _constructorUse(node.constructorName, node.constructorName.element);
    node.typeArguments?.accept(this);
    node.argumentList.accept(this);
  }

  /// 没被解析器改写成 ConstructorReference 的 tear-off（`Card.filled`、
  /// `m.Switch.new` 落在 PrefixedIdentifier / PropertyAccess 里）：末尾标识符解析
  /// 到构造函数。报在整个 `类.名字` 表达式上。
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final Element? element = node.element;
    if (element is TopLevelFunctionElement) {
      final DesignControl? spec = NoRawDesignControls.functions[element.name];
      if (spec != null &&
          NoRawDesignControls._isFrameworkLibrary(element.library.uri)) {
        _add(node, spec, element.name!, '');
      }
      return;
    }
    if (element is! ConstructorElement) return;
    final AstNode? parent = node.parent;
    final bool isSelector =
        (parent is PrefixedIdentifier && parent.identifier == node) ||
        (parent is PropertyAccess && parent.propertyName == node);
    _constructorUse(isSelector ? parent! : node, node.element);
  }

  /// `super(...)` / `super.named(...)` 指向父类构造函数，但这一处已经由类声明的
  /// `extends <控件>` 命中表达，不再按构造另算一次。
  @override
  void visitSuperConstructorInvocation(SuperConstructorInvocation node) {
    node.argumentList.accept(this);
  }

  /// 文档注释里的 `[Switch.new]` 是引用，不是使用；`show` / `hide` 组合子里的
  /// 名字同理。
  @override
  void visitComment(Comment node) {}

  @override
  void visitShowCombinator(ShowCombinator node) {}

  @override
  void visitHideCombinator(HideCombinator node) {}

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final NamedType? superclass = node.extendsClause?.superclass;
    if (superclass != null) {
      _subclass(superclass, node.declaredFragment?.element);
    }
    super.visitClassDeclaration(node);
  }

  @override
  void visitClassTypeAlias(ClassTypeAlias node) {
    _subclass(node.superclass, node.declaredFragment?.element);
    super.visitClassTypeAlias(node);
  }
}
