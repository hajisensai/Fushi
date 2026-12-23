import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/video/video_apple_chrome.dart';
import 'package:fushi/src/media/video/video_chrome_colors.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show FushiPlainButton;
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 播放器右上角的制卡队列角标：后台制卡在途时转圈，有排队卡片时是「制作 N 张排队卡片」按钮。
///
/// 按钮随控制栏一起显隐（拍板台 xkMf63Vd5C 选 b）：[chromePresence] 是控制栏的显隐进度
/// （1 = 显示，0 = 收起），收起后不画、不拦指针、读屏也摸不到。还排着多少张由首页「视频」入口
/// 的角标提醒。正在制卡的进度是短暂状态、不是按钮，控制栏收起时照样留着（只画进度、不可点）。
///
/// Fushi / 墨水屏是与播放器其它画面浮层（OSD、[VideoLoopCueBadge]）同一底色 / 文字色的
/// 胶囊，颜色由调用方给；Apple 外观是与播放器 OSD 同一块玻璃 [VideoGlassHud]。
class VideoMineQueueBadge extends StatelessWidget {
  const VideoMineQueueBadge({
    super.key,
    required this.chromePresence,
    required this.inFlight,
    required this.staged,
    required this.inProgressLabel,
    required this.stagedLabel,
    required this.onOpen,
    required this.surfaceColor,
    required this.textColor,
  });

  final double chromePresence;

  /// 后台正在制的张数。
  final int inFlight;

  /// 排队中的张数。
  final int staged;
  final String inProgressLabel;
  final String stagedLabel;
  final VoidCallback onOpen;
  final Color surfaceColor;
  final Color textColor;

  /// 角标此刻占多少位置（0..1）：下面的浮层据此让位。
  static double occupancy({
    required double chromePresence,
    required int inFlight,
    required int staged,
  }) {
    if (inFlight > 0) return 1;
    return staged > 0 ? chromePresence : 0;
  }

  @override
  Widget build(BuildContext context) {
    final double opacity = occupancy(
      chromePresence: chromePresence,
      inFlight: inFlight,
      staged: staged,
    );
    if (opacity <= 0) return const SizedBox.shrink();
    // 过半才算显示：淡出途中不再吃点击，淡入途中很快就能点。
    final bool button = staged > 0 && chromePresence > 0.5;
    final String label = button || inFlight == 0
        ? stagedLabel
        : inProgressLabel;
    Widget content(Color color) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (inFlight > 0)
            SizedBox.square(
              dimension: 14,
              child: FushiCircularProgressIndicator(
                strokeWidth: 2,
                color: color,
              ),
            )
          else
            FushiIcon(FushiIcons.checklist, size: 16, color: color),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(color: color)),
        ],
      ),
    );
    final Widget pill = KeyedSubtree(
      key: const ValueKey<String>('video-mine-queue-badge'),
      child: FushiSkinSwitch(
        apple: (BuildContext context) => VideoGlassHud(
          padding: EdgeInsets.zero,
          child: button
              ? ExcludeFocus(
                  child: FushiPlainButton(
                    onPressed: onOpen,
                    borderRadius: const BorderRadius.all(Radius.circular(999)),
                    child: content(videoChromeNeutralForeground),
                  ),
                )
              : content(videoChromeNeutralForeground),
        ),
        material: (BuildContext context) => Material(
          color: surfaceColor,
          shape: const StadiumBorder(),
          child: InkWell(
            customBorder: const StadiumBorder(),
            canRequestFocus: false,
            onTap: button ? onOpen : null,
            child: content(textColor),
          ),
        ),
      ),
    );
    return IgnorePointer(
      ignoring: !button,
      child: ExcludeSemantics(
        excluding: !button && inFlight == 0,
        child: Opacity(
          opacity: opacity,
          child: FushiPressScale(child: pill),
        ),
      ),
    );
  }
}
