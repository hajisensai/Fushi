import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart'
    show FushiAppleFloatingSurface;
import 'package:fushi/src/utils/components/glass/fushi_glass_presence.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 制卡队列重放给用户看的状态（手动点「制作队列中的卡片」与空闲自动制卡共用）：跑的期间是
/// 进度，结束后留一枚结果胶囊直到用户关掉（空闲时人不在电脑前，Toast 早过期了；全屏时顶栏
/// 标题也看不到）。
sealed class WebMineAutoStatus {
  const WebMineAutoStatus();
}

/// 正在重放：已处理 [done] / 共 [total]；[auto] = 空闲自动制卡（文案提示「有操作即暂停」）。
final class WebMineAutoRunning extends WebMineAutoStatus {
  const WebMineAutoRunning({
    required this.done,
    required this.total,
    this.auto = true,
  });
  final int done;
  final int total;
  final bool auto;
}

/// 一轮结束：成功 [ok]、失败 [failed]；[remaining] > 0 = 用户回来让位、余下的留在队列。
/// [errored] = 这一轮出错中止（见 `webMineRoundEndedOnError`）：此时 [remaining] 不是
/// 让位留下的，文案不能说「已完成」或「你回来了已暂停」。
final class WebMineAutoFinished extends WebMineAutoStatus {
  const WebMineAutoFinished({
    required this.ok,
    required this.failed,
    required this.remaining,
    this.auto = true,
    this.errored = false,
  });
  final int ok;
  final int failed;
  final int remaining;
  final bool auto;
  final bool errored;
}

/// 一轮结束后给用户看的那句话（结果胶囊与交接页 / 后台页的 Toast 共用）。
/// [forToast]：Toast 场景下自动跑不区分「让位暂停」（页已经交还 / 关掉，胶囊才说得清）。
String webMineFinishedText(WebMineAutoFinished s, {bool forToast = false}) {
  // 准备步骤抛出时计数是 0 / 0：旧文案「已制卡 0，失败 0」读起来像「没东西可做」。
  if (s.errored) {
    return t.web_video_mine_queue_errored(ok: s.ok, failed: s.failed);
  }
  if (!s.auto) {
    return t.web_video_mine_queue_finished(ok: s.ok, failed: s.failed);
  }
  if (!forToast && s.remaining > 0) {
    return t.web_video_mine_auto_paused(
      ok: s.ok,
      failed: s.failed,
      count: s.remaining,
    );
  }
  return t.web_video_mine_auto_finished(ok: s.ok, failed: s.failed);
}

/// 静音录音起不来（系统不支持 process loopback / 找不到 WebView2 进程），本轮跳过——
/// 绝不退回会外放的系统混音。
final class WebMineAutoUnavailable extends WebMineAutoStatus {
  const WebMineAutoUnavailable();
}

/// 顶部居中的状态胶囊：状态切换交叉淡入 + 自上滑入（时长走 [fushiMotionDuration]，
/// 墨水屏 / 减弱动态效果下直接到位）；结果态带关闭钮。
class WebMineAutoStatusChip extends StatelessWidget {
  const WebMineAutoStatusChip({
    required this.status,
    required this.onDismiss,
    super.key,
  });

  /// null = 不显示。
  final WebMineAutoStatus? status;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final WebMineAutoStatus? s = status;
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      reverseDuration: fushiMotionDuration(context, FushiMotion.short),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.enter,
      transitionBuilder: (Widget child, Animation<double> animation) =>
          FushiChromeFadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, -0.4),
                end: Offset.zero,
              ).animate(animation),
              child: child,
            ),
          ),
      child: s == null
          ? const SizedBox.shrink(key: ValueKey<String>('web-mine-auto-none'))
          : _chip(context, s),
    );
  }

  Widget _chip(BuildContext context, WebMineAutoStatus s) {
    final (IconData icon, String text, bool dismissible) = switch (s) {
      WebMineAutoRunning(:final int done, :final int total, :final bool auto) =>
        (
          FushiIcons.ankiCard,
          auto
              ? t.web_video_mine_auto_running(done: done, total: total)
              : t.web_video_mine_queue_running(done: done, total: total),
          false,
        ),
      WebMineAutoFinished(:final int failed, :final bool errored) => (
        errored
            ? FushiIcons.error
            : failed > 0
            ? FushiIcons.warning
            : FushiIcons.check,
        webMineFinishedText(s),
        true,
      ),
      WebMineAutoUnavailable() => (
        FushiIcons.error,
        t.web_video_mine_auto_unavailable,
        true,
      ),
    };
    Widget content(BuildContext context, Color foreground) => Padding(
      padding: EdgeInsetsDirectional.only(
        start: 16,
        end: dismissible ? 4 : 16,
        top: 8,
        bottom: 8,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          FushiIcon(icon, size: 18, color: foreground),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              text,
              style: Theme.of(
                context,
              ).textTheme.labelLarge?.copyWith(color: foreground),
            ),
          ),
          if (dismissible) ...<Widget>[
            const SizedBox(width: 4),
            FushiPressScale(
              child: FushiIconButtonControl(
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                iconSize: 18,
                color: foreground,
                onPressed: onDismiss,
                icon: const FushiIcon(FushiIcons.close),
              ),
            ),
          ],
        ],
      ),
    );
    final Key key = ValueKey<String>('web-mine-auto-${s.runtimeType}');
    // M3E：inverseSurface 提示条；Apple：悬浮玻璃胶囊（压在网页上，label 色字）。
    return FushiSkinSwitch(
      material: (BuildContext context) {
        final ColorScheme cs = Theme.of(context).colorScheme;
        return Material(
          key: key,
          color: cs.inverseSurface,
          shape: const StadiumBorder(),
          elevation: 3,
          child: content(context, cs.onInverseSurface),
        );
      },
      apple: (BuildContext context) => FushiAppleFloatingSurface(
        key: key,
        shape: const StadiumBorder(),
        child: content(context, FushiRoleColors.of(context).label),
      ),
    );
  }
}
