import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/video/video_apple_chrome.dart'
    show VideoGlassHud;
import 'package:fushi/src/utils/components/glass/fushi_glass_presence.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 「循环当前句」开着时常驻画面的标记（Ix4j5SKUth：循环状态必须在 UI 上可见）。
///
/// [active] 翻转时淡入 / 缩放出现、淡出消失（时长取 [FushiMotion.short]，墨水屏与
/// 「减弱动态效果」下归零）；点它等价于再按一次开关（关闭循环），按压有
/// [FushiPressScale] 反馈。关闭态不占位、不拦指针。
class VideoLoopCueBadge extends StatelessWidget {
  const VideoLoopCueBadge({
    super.key,
    required this.active,
    required this.label,
    required this.tooltip,
    required this.onTap,
    required this.surfaceColor,
    required this.textColor,
  });

  final bool active;

  /// 徽章文字（「循环当前句」）。
  final String label;

  /// 悬停 / 无障碍提示（「点击停止循环」）。
  final String tooltip;

  final VoidCallback onTap;
  final Color surfaceColor;
  final Color textColor;

  /// 徽章内容；[color] 为 null 时跟随外层的图标 / 文字默认色。
  Widget _buildContent(Color? color) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        FushiIcon(FushiIcons.repeat, size: 16, color: color),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(color: color)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.short),
      switchInCurve: FushiMotion.standard,
      switchOutCurve: FushiMotion.standard,
      transitionBuilder: (Widget child, Animation<double> animation) =>
          FushiChromeFadeTransition(
            opacity: animation,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.85, end: 1).animate(animation),
              child: child,
            ),
          ),
      child: !active
          ? const SizedBox.shrink(key: ValueKey<String>('video-loop-cue-off'))
          : FushiTooltip(
              key: const ValueKey<String>('video-loop-cue-badge'),
              message: tooltip,
              child: Semantics(
                button: true,
                label: '$label · $tooltip',
                child: FushiSkinSwitch(
                  material: (_) => FushiPressScale(
                    child: Material(
                      color: surfaceColor,
                      shape: const StadiumBorder(),
                      child: InkWell(
                        customBorder: const StadiumBorder(),
                        canRequestFocus: false,
                        onTap: onTap,
                        child: _buildContent(textColor),
                      ),
                    ),
                  ),
                  // Apple：与播放器其它 HUD 同一枚玻璃胶囊，字随 HUD 取白。
                  apple: (_) => VideoGlassHud(
                    padding: EdgeInsets.zero,
                    child: ExcludeFocus(
                      child: FushiPlainButton(
                        onPressed: onTap,
                        borderRadius: const BorderRadius.all(
                          Radius.circular(999),
                        ),
                        child: _buildContent(null),
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
