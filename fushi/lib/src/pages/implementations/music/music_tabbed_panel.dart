/// 播放界面设置面板的统一版面：标题 + 关闭 + 页签 + 当前页正文。
///
/// 播放设置与动画设置共用它：相关的设置都是同一个面板里的一页，不再各开一个弹窗、更不在
/// 弹窗上叠弹窗。装在 [showMusicFloatingPanel] 的定高外壳里（换页签时面板大小不变），每页
/// 正文自己滚动。
///
/// 本层只排版面与换页动效，与设计系统无关：控件（页签分段、关闭按钮）都是分好设计系统的
/// 公共组件。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 面板里的一页。[builder] 的第二个参数翻到另一页（按 id）。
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

class MusicTabbedPanel extends StatefulWidget {
  const MusicTabbedPanel({required this.title, required this.tabs, super.key});

  final String title;

  /// 至少一页；只有一页时不画页签。可以随状态增减（当前页没了就回到第一页）。
  final List<MusicPanelTab> tabs;

  @override
  State<MusicTabbedPanel> createState() => _MusicTabbedPanelState();
}

class _MusicTabbedPanelState extends State<MusicTabbedPanel> {
  late String _selected = widget.tabs.first.id;

  void _goTo(String id) {
    if (id != _selected) setState(() => _selected = id);
  }

  @override
  Widget build(BuildContext context) {
    final MusicPanelTab current = widget.tabs.firstWhere(
      (MusicPanelTab tab) => tab.id == _selected,
      orElse: () => widget.tabs.first,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 12, 0),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  widget.title,
                  style: context.fushiType.titleLarge.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              FushiIconButtonControl(
                key: const ValueKey<String>('music_panel_close'),
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                icon: const FushiIcon(FushiIcons.close),
                onPressed: () => unawaited(Navigator.of(context).maybePop()),
              ),
            ],
          ),
        ),
        if (widget.tabs.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: adaptiveSegmentedButton<String>(
              context: context,
              segments: <ButtonSegment<String>>[
                for (final MusicPanelTab tab in widget.tabs)
                  ButtonSegment<String>(
                    value: tab.id,
                    label: Text(
                      tab.label,
                      key: ValueKey<String>('music_panel_tab_${tab.id}'),
                    ),
                  ),
              ],
              selected: <String>{current.id},
              onSelectionChanged: (Set<String> s) {
                if (s.isNotEmpty) _goTo(s.first);
              },
            ),
          ),
        Expanded(
          child: AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            // 默认居中叠放会把矮的一页（字幕 / 调整）顶到面板中间，这里铺满、顶对齐。
            layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
              fit: StackFit.expand,
              children: <Widget>[...previous, ?current],
            ),
            child: KeyedSubtree(
              key: ValueKey<String>('music_panel_page_${current.id}'),
              child: current.builder(context, _goTo),
            ),
          ),
        ),
      ],
    );
  }
}
