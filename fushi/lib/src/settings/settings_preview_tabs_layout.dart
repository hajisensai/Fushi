/// 带页签 / 实时预览的设置详情版面（[SettingsDestination.tabs] /
/// [SettingsDestination.preview]），M3E 与 Apple 两个渲染器的推入详情页共用。
///
/// 与设计系统无关的布局层：只排「页签条 + 设置列表 + 预览窗」的位置与进场动效；页签条
/// 是双设计系统的 [LibrarySectionTabs]，设置列表由渲染器经 [SettingsPreviewTabsLayout.listBuilder]
/// 按各自设计系统渲染，预览窗内容由声明方给。
///
/// - 宽屏（≥ [kSettingsPreviewSideBySideMinWidth]）：左边页签 + 设置列表，右边预览占满余下高度；
/// - 窄屏 / 竖屏：预览在顶部（定高），下面页签 + 设置列表。
///
/// 页签只是展示上的分页：搜索跳到某一项时初始页签就是它所在的那页。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/pages/shared/library_section_tabs.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_search.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/library_section_tab.dart';
import 'package:fushi/src/utils/components/settings_section_anchor.dart'
    show SettingsSectionSpy, SettingsSectionSpyScope;

/// 宽于此（逻辑像素）时设置与预览左右并排，否则预览在顶部。
const double kSettingsPreviewSideBySideMinWidth = 840;

/// 并排时左侧设置列的宽度上下限（按总宽的 46% 取）。
const double _kListMinWidth = 380;
const double _kListMaxWidth = 560;

class SettingsPreviewTabsLayout extends StatefulWidget {
  const SettingsPreviewTabsLayout({
    required this.settingsContext,
    required this.destination,
    required this.listBuilder,
    super.key,
  });

  final SettingsContext settingsContext;
  final SettingsDestination destination;

  /// 渲染一页（已按当前页签过滤的 [SettingsDestination]）的设置列表。传入的 context 已
  /// 去掉顶部让位（版面自己让开叠放的页头），列表自管滚动。
  final Widget Function(BuildContext context, SettingsDestination page)
  listBuilder;

  @override
  State<SettingsPreviewTabsLayout> createState() =>
      _SettingsPreviewTabsLayoutState();
}

class _SettingsPreviewTabsLayoutState extends State<SettingsPreviewTabsLayout> {
  /// 当前页签 id；页面没有页签时为 null。
  String? _tab;

  /// 本版面自己的分组登记处。页内分组组件会自动登记到最近的
  /// [SettingsSectionSpyScope]；不截下来就登记进页壳的 spy，页壳会在页头下再叠
  /// 一条分组跳转条、页头副标题跟着滚动换成分组名，压在页签条与预览窗上。带页签
  /// 的页由页签分页，分组不再进页壳的跳转条（与 `_kitDetail` 给页壳传空分组表
  /// 同一条规则），所以这里登记了也不展示。
  final SettingsSectionSpy _sectionSpy = SettingsSectionSpy();

  List<SettingsDestinationTab> get _tabs => widget.destination.tabs;

  @override
  void initState() {
    super.initState();
    // 搜索跳转：挂点还没被行消费（行在本帧之后才构建），据此直接开在目标所在页签。
    final String? pending = SettingsSearchReveal.pendingItemId;
    final String? revealTab = pending == null
        ? null
        : widget.destination.tabOfItem(pending);
    _tab = revealTab ?? _tabs.firstOrNull?.id;
  }

  @override
  void dispose() {
    _sectionSpy.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(SettingsPreviewTabsLayout old) {
    super.didUpdateWidget(old);
    if (_tab != null &&
        !_tabs.any((SettingsDestinationTab t) => t.id == _tab)) {
      _tab = _tabs.firstOrNull?.id;
    }
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double top = MediaQuery.paddingOf(context).top;
    final String? tab = _tab;
    final SettingsDestination page = tab != null && _tabs.length > 1
        ? widget.destination.tabPage(tab)
        : widget.destination;
    // 换页签整列重挂：新页的分组随之重播错峰进场（渲染器的分组进场）。
    final Widget list = KeyedSubtree(
      key: ValueKey<String>('settings-tab-page.${tab ?? ''}'),
      child: SettingsSectionSpyScope(
        spy: _sectionSpy,
        child: MediaQuery.removePadding(
          context: context,
          removeTop: true,
          child: Builder(
            builder: (BuildContext context) =>
                widget.listBuilder(context, page),
          ),
        ),
      ),
    );
    final Widget? tabBar = _tabs.length > 1 && tab != null
        ? Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.spacing.page,
              tokens.spacing.gap,
              tokens.spacing.page,
              0,
            ),
            child: LibrarySectionTabs<String>(
              key: const ValueKey<String>('settings-tabs'),
              focusIdPrefix: 'settings-tab',
              tabs: <LibrarySectionTab<String>>[
                for (final SettingsDestinationTab t in _tabs)
                  LibrarySectionTab<String>(
                    value: t.id,
                    label: t.label,
                    labelKey: ValueKey<String>('settings-tab.${t.id}'),
                  ),
              ],
              selected: tab,
              onChanged: (String id) {
                if (id != _tab) setState(() => _tab = id);
              },
            ),
          )
        : null;
    final SettingsPreviewBuilder? previewBuilder = widget.destination.preview;
    final Widget? preview = previewBuilder == null
        ? null
        : _PreviewFrame(
            radius: tokens.radii.cardRadius,
            child: AnimatedSwitcher(
              duration: fushiMotionDuration(context, FushiMotion.medium),
              child: KeyedSubtree(
                key: ValueKey<String>('settings-preview.${tab ?? ''}'),
                child: previewBuilder(widget.settingsContext, tab),
              ),
            ),
          );
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double width = constraints.maxWidth;
          final Widget column = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (tabBar != null) tabBar,
              Expanded(child: list),
            ],
          );
          if (preview == null) return column;
          if (width >= kSettingsPreviewSideBySideMinWidth) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SizedBox(
                  width: (width * 0.46).clamp(_kListMinWidth, _kListMaxWidth),
                  child: column,
                ),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      0,
                      tokens.spacing.gap,
                      tokens.spacing.page,
                      tokens.spacing.page +
                          MediaQuery.paddingOf(context).bottom,
                    ),
                    child: preview,
                  ),
                ),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: EdgeInsets.fromLTRB(
                  tokens.spacing.page,
                  tokens.spacing.gap,
                  tokens.spacing.page,
                  0,
                ),
                child: SizedBox(
                  height: (width * 0.5).clamp(168.0, 240.0),
                  child: preview,
                ),
              ),
              Expanded(child: column),
            ],
          );
        },
      ),
    );
  }
}

/// 预览窗外框：圆角裁切 + 进场淡入上移（首帧随页面一起进来，不是突然出现）。
class _PreviewFrame extends StatelessWidget {
  const _PreviewFrame({required this.radius, required this.child});

  final BorderRadius radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: fushiMotionDuration(context, FushiMotion.medium),
      curve: context.fushiMotion.spatialDefault.curve,
      child: ClipRRect(
        borderRadius: radius,
        child: RepaintBoundary(child: child),
      ),
      builder: (BuildContext context, double t, Widget? child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 12 * (1 - t)),
          child: child,
        ),
      ),
    );
  }
}
