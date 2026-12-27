import 'package:flutter/widgets.dart';

import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';

/// 字幕面板里一条轨（主字幕 / 副字幕）的折叠行（拍板 3g6YdW5W91-rest 第 1 项）：收起时副行
/// 直接写出正在用哪条，展开就是这条轨的全部可选源。本机 / 远端面板与网页档共用这一个。
///
/// 外观由 [FushiExpansionTile] 分设计系统（Fushi / Apple 同一套内容层折叠行、墨水屏 M3E），
/// 展开动画也由它带，本组件只管布局。
class VideoSubtitleTrackSection extends StatelessWidget {
  const VideoSubtitleTrackSection({
    super.key,
    required this.icon,
    required this.title,
    required this.current,
    required this.initiallyExpanded,
    required this.onExpansionChanged,
    required this.children,
  });

  final Widget icon;
  final String title;

  /// 正在用的轨名（关着时是「关闭字幕」）；null = 轨名还不知道，不写副行。
  final String? current;

  /// 首次挂载时展不展开（之后由用户点，与 [ExpansionTile] 同语义）。
  final bool initiallyExpanded;

  /// 用户展开 / 收起；页面落偏好，下次打开面板保持原样。
  final ValueChanged<bool> onExpansionChanged;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final String? current = this.current;
    return FushiExpansionTile(
      // TODO-1350：表头图标与兄弟 ListTile 同一缩进（默认水平 16px，不覆盖 tilePadding）；
      // 展开项本身是带默认 contentPadding 的 ListTile，childrenPadding 保持零。
      leading: icon,
      title: Text(title),
      subtitle: current == null
          ? null
          : Text(current, maxLines: 1, overflow: TextOverflow.ellipsis),
      initiallyExpanded: initiallyExpanded,
      onExpansionChanged: onExpansionChanged,
      childrenPadding: EdgeInsets.zero,
      shape: const Border(),
      collapsedShape: const Border(),
      children: children,
    );
  }
}
