/// 播放界面的侧边栏：歌词 / 搜索 / 歌词动画 / 播放队列 / 声音 / 设置共用一条路由，与小说、
/// 视频、漫画同一套外壳（[showReaderSideSheet] + [ReaderPanelSwitcher]）——宽窗从右贴边
/// 滑出、旁边一排图标原地切换面板；窄窗是底部弹层，同一排图标横在弹层底部。
///
/// 播放界面不再有第二种容器（浮卡、居中大卡、对话框、下拉菜单各弹各的）：新面板加一项
/// [MusicSidePanel]，不另写外壳。
///
/// 本层只管路由、页签与换页动效，与设计系统无关：外壳、页签、切换条都是分好设计系统的
/// 公共组件。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/reader/reader_desktop_chrome.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';

/// 侧边栏里的一块面板。[builder] 给出整块内容（外壳用 [MusicPanelSheet]）。
@immutable
class MusicSidePanel {
  const MusicSidePanel({
    required this.id,
    required this.icon,
    required this.label,
    required this.builder,
    this.onShown,
  });

  final String id;
  final IconData icon;
  final String label;
  final WidgetBuilder builder;

  /// 从别的面板切过来时调一次（打开时就落在这块上的不调，由打开方自己处理）。
  final VoidCallback? onShown;
}

/// 切换条与各项的稳定 key 前缀（`music_panel_switch_<id>`）。
const String _kKeyPrefix = 'music_panel';

/// 打开侧边栏，落在 [initial] 上。[startHalf]：窄窗时弹层先停在半屏（要露出背后正在变的
/// 画面的面板用），仍可往上拖满。
Future<void> showMusicSidePanel({
  required BuildContext context,
  required List<MusicSidePanel> panels,
  required String initial,
  bool startHalf = false,
}) {
  // 路由的 Future 在反向转场之前完成，内容此时仍监听着它，所以不在这里 dispose。
  final ValueNotifier<String> current = ValueNotifier<String>(initial);
  final ReaderPanelSwitcher switcher = ReaderPanelSwitcher(
    current: current,
    onSelect: (String id) {
      if (id == current.value) return;
      panels.firstWhere((MusicSidePanel p) => p.id == id).onShown?.call();
      current.value = id;
    },
    items: <({String id, IconData icon, String label})>[
      for (final MusicSidePanel p in panels)
        (id: p.id, icon: p.icon, label: p.label),
    ],
  );
  // 窗口跨过窄屏断点时内容在侧板与弹层两棵布局之间搬家，不丢页签与滚动位置。
  final GlobalKey body = GlobalKey(debugLabel: 'music-side-panel');
  return showReaderSideSheet<void>(
    context: context,
    bottomSheetWhenCompact: true,
    bottomSheetStartsHalf: startHalf,
    switcher: switcher,
    switcherKeyPrefix: _kKeyPrefix,
    builder: (BuildContext context) {
      final Widget content = KeyedSubtree(
        key: body,
        child: ValueListenableBuilder<String>(
          valueListenable: current,
          builder: (BuildContext context, String id, Widget? _) => _PanelSwitch(
            id: id,
            child: panels
                .firstWhere((MusicSidePanel p) => p.id == id)
                .builder(context),
          ),
        ),
      );
      if (ReaderPanelScope.of(context) != ReaderPanelPresentation.bottom ||
          panels.length < 2) {
        return content;
      }
      // 弹层盖住了播放页自己的按钮：切换条放在弹层底部（顶部那段归拖动把手）。
      return Column(
        children: <Widget>[
          Expanded(child: content),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: ReaderPanelSwitcherRail(
              switcher: switcher,
              axis: Axis.horizontal,
              keyPrefix: _kKeyPrefix,
            ),
          ),
        ],
      );
    },
  );
}

/// 换面板 / 换页签：淡入并轻微横移，铺满、顶对齐（默认居中叠放会把矮的一页顶到中间）。
class _PanelSwitch extends StatelessWidget {
  const _PanelSwitch({required this.id, required this.child});

  final String id;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: fushiMotionDuration(context, FushiMotion.medium),
    switchInCurve: FushiMotion.enter,
    switchOutCurve: FushiMotion.exit,
    layoutBuilder: (Widget? current, List<Widget> previous) =>
        Stack(fit: StackFit.expand, children: <Widget>[...previous, ?current]),
    transitionBuilder: (Widget child, Animation<double> a) => FadeTransition(
      opacity: a,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0.04, 0),
          end: Offset.zero,
        ).animate(a),
        child: child,
      ),
    ),
    child: KeyedSubtree(
      key: ValueKey<String>('${_kKeyPrefix}_page_$id'),
      child: child,
    ),
  );
}

/// 面板里的一页。正文自己滚动；[builder] 的第二个参数翻到另一页（按 id）。
@immutable
class MusicPanelTab {
  const MusicPanelTab({
    required this.id,
    required this.label,
    required this.builder,
  });

  final String id;
  final String label;
  final Widget Function(BuildContext context, ValueChanged<String> goTo)
  builder;
}

/// 一块面板的外壳：页头（图标 + 标题 + 副标题 + 关闭）+ 页签 + 当前页。
class MusicPanelSheet extends StatefulWidget {
  const MusicPanelSheet({
    required this.title,
    required this.icon,
    required this.tabs,
    this.subtitle,
    this.initialTab,
    this.headerActions = const <Widget>[],
    super.key,
  });

  /// 只有一页内容的面板。
  MusicPanelSheet.single({
    required this.title,
    required this.icon,
    required WidgetBuilder builder,
    this.subtitle,
    this.headerActions = const <Widget>[],
    super.key,
  }) : initialTab = null,
       tabs = <MusicPanelTab>[
         MusicPanelTab(
           id: 'main',
           label: title,
           builder: (BuildContext context, ValueChanged<String> _) =>
               builder(context),
         ),
       ];

  final String title;
  final IconData icon;

  /// 标题下的上下文（正在播的歌名）。
  final String? subtitle;

  /// 至少一页；只有一页时不画页签。可以随状态增减（当前页没了就回到第一页）。
  final List<MusicPanelTab> tabs;
  final String? initialTab;
  final List<Widget> headerActions;

  @override
  State<MusicPanelSheet> createState() => _MusicPanelSheetState();
}

class _MusicPanelSheetState extends State<MusicPanelSheet> {
  late String _selected = widget.initialTab ?? widget.tabs.first.id;

  void _goTo(String id) {
    if (id != _selected) setState(() => _selected = id);
  }

  @override
  Widget build(BuildContext context) {
    final MusicPanelTab current = widget.tabs.firstWhere(
      (MusicPanelTab tab) => tab.id == _selected,
      orElse: () => widget.tabs.first,
    );
    return ReaderSideSheet(
      title: widget.title,
      subtitle: widget.subtitle,
      icon: widget.icon,
      headerActions: widget.headerActions,
      onClose: () => unawaited(Navigator.of(context).maybePop()),
      scrollable: false,
      bottom: widget.tabs.length < 2
          ? null
          : ReaderPanelTabs<String>(
              selected: current.id,
              onChanged: _goTo,
              tabs: <ReaderPanelTab<String>>[
                for (final MusicPanelTab tab in widget.tabs)
                  ReaderPanelTab<String>(
                    value: tab.id,
                    label: tab.label,
                    key: ValueKey<String>('${_kKeyPrefix}_tab_${tab.id}'),
                  ),
              ],
            ),
      child: _PanelSwitch(
        id: current.id,
        child: current.builder(context, _goTo),
      ),
    );
  }
}
