import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:fushi/src/utils/cover_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/components/fushi_m3e_player.dart'
    show fushiPlayKeyStyle;
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_jump.dart';
import 'package:fushi/src/utils/components/fushi_expressive_progress.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_jump_history_controls.dart'
    show FushiJumpProgressMarks;
import 'package:fushi/src/focus/fushi_focus_controller.dart' show FushiFocusId;
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/fushi_apple_glyph_button.dart'
    show FushiApplePlayPauseButton;
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/media/audiobook/audiobook_bar_key.dart';

/// 有声书播放控制条（紧凑型，固定于阅读器底部）。
///
/// Row 只放最常用的实时控件：⏮ ⏯ ⏭、Follow 磁铁、设置齿轮。
/// 倍速 / 音画同步 / 阅读进度 / 章节列表 / 添加书签 / 全屏 / 退出 放进
/// [onOpenSettings] 回调展开的底部设置面板 —— ttu 原生顶部工具栏被隐藏
/// 后这些功能的统一入口。
class AudiobookPlayBar extends StatelessWidget {
  const AudiobookPlayBar({
    required this.controller,
    required this.onOpenSettings,
    this.skipActionSeconds = 0,
    this.backgroundColor,
    this.foregroundColor,
    this.reversed = false,
    this.invertSkip = false,
    this.trailing,
    this.trailingStatus,
    this.showSettingsButton = true,
    this.omitKeys = const <AudiobookBarKey>{},
    this.leading = const <Widget>[],
    this.center = const <Widget>[],
    super.key,
  });

  final AudiobookPlayerController controller;
  final Color? backgroundColor;

  /// 阅读器纸张主题的前景色（[_themeTextColor]）。注入后整条 bar 的图标 /
  /// cue 文本 / 播放按钮都跟随该主题，而不是全局 Material 主题——避免
  /// 「纸张主题为亮色但 app 处于暗色（或反之）」时前景对比度错乱。
  /// 为 null 时回退到 Material 主题色（用于独立 widget 测试或其它场景）。
  final Color? foregroundColor;

  /// 0 = skip by sentence, 5/10/15/30 = skip by N seconds.
  final int skipActionSeconds;

  /// 跟随「反转底栏方向」偏好（[PreferencesRepository.reverseNavigationBar]）。
  /// 为 true 时镜像整条 bar 的控件位置（反转顶层 children 顺序）。⏮⏯⏭ 播放
  /// 三联键被打包成一个原子组，镜像时整组换边但**内部方向不变**——快退/上一句
  /// 永远在左、快进/下一句永远在右（否则方向语义错乱，BUG-021）。cue 文本
  /// 内部方向同样保留。
  final bool reversed;

  /// 跟随「反转底栏前进后退按钮」偏好（[ReaderSettings.invertAudiobookSkipDirection]）。
  /// 为 true 时把 ⏮ / ⏭ 两键的**功能**互换——左键变下一句/快进、右键变上一句/快退
  /// （onPressed + tooltip / 读屏标签一起换），**箭头图标不动**：左键永远指向左、
  /// 右键永远指向右（#4543）。竖排日文从右往左读，指向左的键就是「往后读」，所以
  /// 用户要的是「左箭头 = 下一句」，而不是把箭头也换过去变成 ⏭ ▶ ⏮。
  ///
  /// 与 [reversed] 严格正交：[reversed] 只镜像顶层控件的屏幕左右位置（barItems
  /// 顺序），不碰任何 onPressed/图标；[invertSkip] 只换三联键两侧的功能，不碰位置
  /// 与图标。两维度互不连带（BUG-021 契约的延伸）。
  final bool invertSkip;

  /// 用户点 ⚙ 设置按钮后触发。由 reader 页面侧注入，因为设置面板要
  /// 访问 WebView controller 才能 probe ttu 当前章节 / TOC、触发书签。
  final VoidCallback onOpenSettings;

  /// 跟随键之前的可选尾部按钮（底栏槽位按钮并进播放条右端）。放不下时横向滚动。
  final Widget? trailing;

  /// 紧跟 [trailing] 之后的状态读数（桌面端把状态行读数并进播放条右端）。
  ///
  /// 它**不进** [trailing] 的横向滚动容器：滚动容器给子树的是无界宽度，读数在那里
  /// 只能按一个静态估计值排版，宽度降级（`readerStatusPickDensity`）与 FittedBox
  /// 缩放兜底都不起作用，字号放大 / 位数变多时读数被挤出视口。这里它先于
  /// [trailing] 排版，拿到的是跟随键之前那段剩余宽度的真实上界；按钮拿剩下的宽度、
  /// 放不下照常横滚。
  final Widget? trailingStatus;

  /// Shared reader header already exposes settings, so its playback bar can omit
  /// the duplicate button and leave room for full-size transport touch targets.
  final bool showSettingsButton;

  /// 不画的自带键：用户在布局编辑器里单独摆了的那几颗，改由 [leading] / [center] /
  /// [trailing] 按用户的布局画。默认空 = 整组都画。
  final Set<AudiobookBarKey> omitKeys;

  /// 用户摆在底栏左槽 / 中槽的传输键：左槽的排在条首，中槽的宽屏居中、窄屏紧跟左槽
  /// （右边那段要留给 [trailing]）。都是定宽按钮，不进横滚区，始终完整可点；[reversed]
  /// 时整组换边、组内次序照用户摆的。
  final List<Widget> leading;
  final List<Widget> center;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Color? fg = foregroundColor;
    // 播放/暂停键回到原生 [IconButton.filledTonal]：标准 MD3 圆形 tonal 容器 +
    // state-layer + ripple（TODO-297 还原「图标 + 圆框 md3」旧版观感）。注入纸张
    // 前景色时（c3dbe59a1）用 12% tonal 底 + 满前景色，保证任何纸张主题上都有
    // 对比度且不泄漏 app Material 主题的 secondaryContainer；为 null 时回退到
    // filledTonal 的默认 secondaryContainer/onSecondaryContainer 配色。
    //
    // Apple：iOS 播放键的 `.glassProminent` 形态——纸张前景色实心圆 + 反色
    // 字形（不透明前景色经 [fushiGlassFill] 的 tint 档按 0.82 重铺）。不用
    // 12% 前景色的轻着色：玻璃本身已是中性灰底，再叠一层淡色圆对比度不够。
    //
    // MD3 外形是统一的主播放键多边形（[fushiPlayButtonBorder]），固定形状、不再
    // 随按压形变；Apple 不变。
    final ButtonStyle? playStyle = fushiPlayKeyStyle(context, fg);
    // 上一句/下一句、设置齿轮按旧版是无框原生 [IconButton]（仅图标），纸张主题
    // 前景色经 [IconButton.styleFrom] 的 foregroundColor 注入。
    final ButtonStyle? flatStyle = fg != null
        ? IconButton.styleFrom(foregroundColor: fg)
        : null;
    // ⏮⏯⏭ 是一个原子组：reversed 镜像整条 bar 时这组只换边、内部方向不动，
    // 否则快退/快进会左右颠倒（BUG-021）。用 min-size Row 包住三键。
    //
    // [invertSkip] 是与 reversed 正交的功能维度：只换两键做什么（onPressed +
    // tooltip / 读屏标签），箭头图标钉在屏幕左右不动（#4543），见
    // [audiobookSkipKeys]。
    final ({AudiobookSkipKey left, AudiobookSkipKey right}) skipKeys =
        audiobookSkipKeys(
          controller: controller,
          skipActionSeconds: skipActionSeconds,
          invertSkip: invertSkip,
        );
    final AudiobookSkipKey leftKey = skipKeys.left;
    final AudiobookSkipKey rightKey = skipKeys.right;
    // 用户 2026-09-14：底栏不再挂 -10s / +10s 两颗跳秒键。三联键（上一句 / 播放 /
    // 下一句）是底栏的全部传输面；要按秒跳就把「跳转动作」设成 5/10/15/30 秒，
    // 左右两键本身就变成快退 / 快进（[skipActionSeconds] 分支），不必再多两颗。
    final Widget playbackControls = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (!omitKeys.contains(AudiobookBarKey.previous))
          _FocusableBarButton(
            id: const FushiFocusId('audiobook_prev'),
            icon: FushiIcon(leftKey.icon),
            iconSize: 22,
            style: flatStyle,
            tooltip: leftKey.tooltip,
            onPressed: leftKey.onPressed,
          ),
        if (!omitKeys.contains(AudiobookBarKey.playPause))
          _FocusableBarButton(
            id: const FushiFocusId('audiobook_play'),
            filledTonal: true,
            icon: FushiIcon(
              controller.isPlaying ? FushiIcons.pause : FushiIcons.play,
            ),
            iconSize: 24,
            style: playStyle,
            onPressed: controller.togglePlayPause,
            tooltip: controller.isPlaying ? t.pause : t.play,
          ),
        if (!omitKeys.contains(AudiobookBarKey.next))
          _FocusableBarButton(
            id: const FushiFocusId('audiobook_next'),
            icon: FushiIcon(rightKey.icon),
            iconSize: 22,
            style: flatStyle,
            tooltip: rightKey.tooltip,
            onPressed: rightKey.onPressed,
          ),
      ],
    );
    // 时间与字幕跳转放进可横滚区，窄屏仍完整保留传输与跟随键。
    final bool hasJumps =
        controller.totalDuration > Duration.zero ||
        controller.allBookCuesSnapshot.isNotEmpty ||
        controller.chapterCueCount > 0;
    final bool centerApart =
        center.isNotEmpty &&
        MediaQuery.sizeOf(context).width >= _kCenterSlotMinWidth;
    final List<Widget> barItems = <Widget>[
      if (leading.isNotEmpty)
        Row(mainAxisSize: MainAxisSize.min, children: leading),
      playbackControls,
      if (centerApart) const Spacer(),
      if (center.isNotEmpty)
        Row(mainAxisSize: MainAxisSize.min, children: center),
      SizedBox(width: tokens.spacing.gap / 2),
      // 2026-10 体验优化：trailing（底栏槽位按钮 + 状态读数）原本是定宽 Row
      // 紧跟 Spacer，360dp 下拖进 3 颗以上按钮整条 bar 就溢出。改成占满剩余
      // 宽度、贴着跟随键对齐、放不下时横向滚动——三联键与跟随键永远完整可点。
      if (hasJumps || trailing != null || trailingStatus != null) ...<Widget>[
        Expanded(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final Widget? buttons = hasJumps
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        if (!reversed) ?trailing,
                        AudiobookJumpActions(controller: controller, color: fg),
                        if (reversed) ?trailing,
                      ],
                    )
                  : trailing;
              final Widget? status = trailingStatus;
              final double statusGap = buttons != null && status != null
                  ? tokens.spacing.gap / 2
                  : 0;
              return Align(
                alignment: reversed
                    ? Alignment.centerLeft
                    : Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (buttons != null)
                      Flexible(
                        // 桌面端默认 dragDevices 不含鼠标：放不下时鼠标也得拖得动。
                        child: HorizontalDragScrollable(
                          child: SingleChildScrollView(
                            key: const ValueKey<String>(
                              'audiobook_play_bar_trailing',
                            ),
                            scrollDirection: Axis.horizontal,
                            reverse: !reversed,
                            child: buttons,
                          ),
                        ),
                      ),
                    if (statusGap > 0) SizedBox(width: statusGap),
                    // Row 给非 flex 子项的是无界宽度；读数的上界要显式给成这段
                    // 剩余宽度，它内部才能按真实宽度降级 / 缩放。
                    if (status != null)
                      ConstrainedBox(
                        key: const ValueKey<String>(
                          'audiobook_play_bar_trailing_status',
                        ),
                        constraints: BoxConstraints(
                          maxWidth: math.max(
                            0,
                            constraints.maxWidth - statusGap,
                          ),
                        ),
                        child: status,
                      ),
                  ],
                ),
              );
            },
          ),
        ),
        SizedBox(width: tokens.spacing.gap),
      ] else
        const Spacer(),
      if (!omitKeys.contains(AudiobookBarKey.follow))
        AudiobookFollowAudioButton(controller: controller, foregroundColor: fg),
      if (showSettingsButton)
        _FocusableBarButton(
          id: const FushiFocusId('audiobook_settings'),
          key: const ValueKey<String>('fushi_reader_audiobook_settings_button'),
          semanticsIdentifier: 'fushi.reader.audiobook.settings',
          icon: const FushiIcon(FushiIcons.settings),
          iconSize: 20,
          style: flatStyle,
          onPressed: onOpenSettings,
          tooltip: t.reader_settings_section,
        ),
    ];
    return ColoredBox(
      color: backgroundColor ?? Theme.of(context).colorScheme.surface,
      child: SizedBox(
        height: 56,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.spacing.gap),
          child: Row(
            children: reversed ? barItems.reversed.toList() : barItems,
          ),
        ),
      ),
    );
  }
}

/// 播放条至少这么宽，用户摆在中槽的传输键才真的居中；更窄时居中要空出左半边，条尾的
/// 按钮就没地方了。
const double _kCenterSlotMinWidth = 600;

/// 迷你播放器按钮行下方留给进度线的那条带子（高度）。拖动命中区正好占满它：再高
/// 就会盖住按钮行的下沿，点按钮底边会变成跳转进度。
const double _kMiniPlayerScrubBandHeight = 14;

/// M3E 悬浮迷你播放条实渲最小高度：上内边距 8 + 52px 播放 FAB + 底部波浪进
/// 度带 14 = 74px（此前写死 72 导致挤压态预留比实渲矮，压到正文末行）。
const double kAudiobookMiniPlayerExpressiveMinHeight = 74;

/// 迷你播放条在当前 [textScaler] 下的实渲预留高度（与 [AudiobookMiniPlayer]
/// 排版同源，默认 1.0x 返回 [baseExtent]，系统大字号时同步扩容避免遮字）。
double audiobookMiniPlayerScaledExtent({
  required double baseExtent,
  TextScaler textScaler = TextScaler.noScaling,
  bool expressive = true,
}) {
  final double textDriven = expressive
      ? textScaler.scale(14) * 1.45 +
            textScaler.scale(11) * 1.45 +
            8 +
            8 +
            _kMiniPlayerScrubBandHeight
      : textScaler.scale(14) * 1.45 + 36;
  return math.max(baseExtent, textDriven.ceilToDouble());
}

/// 迷你播放器底边的进度线：点一下 / 横向拖动 = 在全书时间轴上定位，松手才 seek。
/// 命中区是按钮行下方的整条留白带（线只有 3px），拖动期间显示拖到的位置而不是播放位置。
class _ScrubbableProgress extends StatefulWidget {
  const _ScrubbableProgress({
    required this.controller,
    required this.fraction,
    required this.child,
  });

  final AudiobookPlayerController controller;
  final double fraction;
  final Widget Function(double shown) child;

  @override
  State<_ScrubbableProgress> createState() => _ScrubbableProgressState();
}

class _ScrubbableProgressState extends State<_ScrubbableProgress> {
  double? _scrub;

  double _fractionAt(double dx, double width) =>
      width <= 0 ? 0 : (dx / width).clamp(0.0, 1.0);

  void _commit(double fraction) {
    final int totalMs = widget.controller.totalDuration.inMilliseconds;
    setState(() => _scrub = null);
    if (totalMs <= 0) return;
    unawaited(widget.controller.seekGlobalMs((fraction * totalMs).round()));
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final double width = box.maxWidth;
        return GestureDetector(
          key: const ValueKey<String>('audiobook_mini_player_scrub'),
          behavior: HitTestBehavior.opaque,
          onTapUp: (TapUpDetails d) =>
              _commit(_fractionAt(d.localPosition.dx, width)),
          onHorizontalDragStart: (DragStartDetails d) =>
              setState(() => _scrub = _fractionAt(d.localPosition.dx, width)),
          onHorizontalDragUpdate: (DragUpdateDetails d) =>
              setState(() => _scrub = _fractionAt(d.localPosition.dx, width)),
          onHorizontalDragEnd: (DragEndDetails _) =>
              _commit(_scrub ?? widget.fraction),
          onHorizontalDragCancel: () => setState(() => _scrub = null),
          child: SizedBox(
            height: _kMiniPlayerScrubBandHeight,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: widget.child(_scrub ?? widget.fraction),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Follow audio 开关按钮（磁铁图标；PR8b）。
///
/// 独立于 [AudiobookPlayBar] 的 [ListenableBuilder] 订阅 —— 按钮只随
/// [AudiobookPlayerController.followAudio] 变化重绘，避免每次 cue 更新
/// 整条 play bar 都跟着刷新时这颗按钮也 rebuild。点击 toggle 并持久化
/// （controller 侧内部调 onCrossChapter 用户传入的 persist 回调）。
class AudiobookFollowAudioButton extends StatelessWidget {
  const AudiobookFollowAudioButton({
    required this.controller,
    this.foregroundColor,
    super.key,
  });

  final AudiobookPlayerController controller;

  /// 阅读器纸张主题前景色；为 null 时回退到 Material 主题色。开启态用满
  /// 前景色，关闭态用 60% 前景色，保持与同条 bar 其它图标一致的主题来源。
  final Color? foregroundColor;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: controller.followAudio,
      builder: (context, on, _) {
        final ColorScheme colors = Theme.of(context).colorScheme;
        final Color onColor = foregroundColor ?? colors.primary;
        final Color offColor = foregroundColor != null
            ? foregroundColor!.withValues(alpha: 0.6)
            : colors.onSurfaceVariant;
        // 旧版 follow 键是无框原生 [IconButton]（仅图标着色），还原其观感的同时
        // 保留 c3dbe59a1 的纸张前景色注入：开启态用满前景色 / 关闭态 60%。
        return _FocusableBarButton(
          id: const FushiFocusId('audiobook_follow'),
          icon: FushiIcon(on ? FushiIcons.link : FushiIcons.linkOff),
          iconSize: 20,
          color: on ? onColor : offColor,
          tooltip: on ? t.follow_audio_on_tooltip : t.follow_audio_off_tooltip,
          onPressed: () {
            // persist 回调在 reader 页面把 controller 和 repo 绑上；这里
            // 只翻内存状态，controller.setFollowAudio 内部会用绑好的回调
            // 落库，按钮自己不碰 Isar。
            controller.setFollowAudio(!on);
          },
        );
      },
    );
  }
}

/// 有声书播放控制条上的一个图标按钮，已注册为应用焦点目标（[FushiFocusTarget]）。
///
/// 裸 Material [IconButton] 的焦点节点不会进入 [FushiFocusController] 的目标表，
/// 所以在 `experimentalFocusNavigation` 下方向键 / 手柄方向只在已注册的
/// [FushiFocusTarget] 之间移动，永远跳不到播放条这几个按钮（TODO-712：用户报
/// 「这三个按钮好像没焦点」）。这里把按钮包进 [FushiFocusTarget] 让它成为可达
/// 的焦点目标。
///
/// [FushiFocusTarget] 自己持有焦点节点（[Focus]）；A / Enter 经
/// `Actions.maybeInvoke<ActivateIntent>(primaryFocus.context, ...)` 从该焦点节点
/// **向上**走 Actions 链分发，而 [IconButton] 内建的 [ActivateIntent] 处理器在
/// 子树**下方**够不到——所以这里在 [FushiFocusTarget] 之上显式挂一层
/// `Actions{ActivateIntent → onPressed}`，与导航项 `_NavFocusCell` 同款做法，
/// 否则焦点能到但确认键按不动按钮。
class _FocusableBarButton extends StatelessWidget {
  const _FocusableBarButton({
    required this.id,
    required this.icon,
    required this.iconSize,
    required this.onPressed,
    required this.tooltip,
    this.style,
    this.color,
    this.filledTonal = false,
    this.semanticsIdentifier,
    super.key,
  });

  final FushiFocusId id;
  final Widget icon;
  final double iconSize;
  final VoidCallback onPressed;
  final String tooltip;

  /// 透传给底层 [IconButton] 的 [ButtonStyle]（纸张主题前景色注入）。
  final ButtonStyle? style;

  /// 透传给底层 [IconButton] 的 [IconButton.color]（follow 键按开/关态着色用）。
  final Color? color;

  /// true 时底层用 [IconButton.filledTonal]（播放/暂停键的 MD3 圆框 tonal 容器）。
  final bool filledTonal;

  /// Stable native accessibility id for UI automation.
  final String? semanticsIdentifier;

  @override
  Widget build(BuildContext context) {
    Widget button = filledTonal
        ? FushiIconButtonControl.filledTonal(
            icon: icon,
            iconSize: iconSize,
            style: style,
            color: color,
            tooltip: tooltip,
            onPressed: onPressed,
          )
        : FushiIconButtonControl(
            icon: icon,
            iconSize: iconSize,
            style: style,
            color: color,
            tooltip: tooltip,
            onPressed: onPressed,
          );
    if (semanticsIdentifier != null) {
      button = Semantics(identifier: semanticsIdentifier, child: button);
    }
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (ActivateIntent intent) {
            onPressed();
            return null;
          },
        ),
      },
      child: FushiFocusTarget(id: id, child: button),
    );
  }
}

/// ⏮⏯⏭ 三联键里的一颗跳转键：图标、tooltip（也是读屏标签）、动作。
typedef AudiobookSkipKey = ({
  IconData icon,
  String tooltip,
  VoidCallback onPressed,
});

/// 三联键左右两颗跳转键的唯一实现（[AudiobookPlayBar] 与 [AudiobookMiniPlayer]
/// 以及用户单独摆进底栏的
/// 上一句 / 下一句键共用，不各写一份）。
///
/// 图标跟**屏幕位置**走：左键永远是指向左的 ⏮ / ⏪，右键永远是指向右的 ⏭ / ⏩，
/// 与三联键「后退在左、前进在右」的排布一致（BUG-021）。功能跟设置走：
/// [skipActionSeconds] 为 0 按句跳、否则按 N 秒跳；[invertSkip] 只把两键的动作
/// 与 tooltip 互换，不碰图标（#4543）——竖排日文从右往左读，用户要的是指向左的键
/// 去下一句，若图标也跟着换，屏幕上就变成 ⏭ ▶ ⏮，箭头与阅读方向反了。
({AudiobookSkipKey left, AudiobookSkipKey right}) audiobookSkipKeys({
  required AudiobookPlayerController controller,
  required int skipActionSeconds,
  required bool invertSkip,
}) {
  final bool bySentence = skipActionSeconds == 0;
  final ({String tooltip, VoidCallback onPressed}) backward = (
    tooltip: bySentence ? t.prev_sentence : '-${skipActionSeconds}s',
    onPressed: () {
      if (bySentence) {
        controller.skipToPrevCue();
      } else {
        controller.seekRelative(-skipActionSeconds);
      }
    },
  );
  final ({String tooltip, VoidCallback onPressed}) forward = (
    tooltip: bySentence ? t.next_sentence : '+${skipActionSeconds}s',
    onPressed: () {
      if (bySentence) {
        controller.skipToNextCue();
      } else {
        controller.seekRelative(skipActionSeconds);
      }
    },
  );
  final ({String tooltip, VoidCallback onPressed}) leftAction = invertSkip
      ? forward
      : backward;
  final ({String tooltip, VoidCallback onPressed}) rightAction = invertSkip
      ? backward
      : forward;
  return (
    left: (
      icon: bySentence ? FushiIcons.skipPrevious : FushiIcons.fastRewind,
      tooltip: leftAction.tooltip,
      onPressed: leftAction.onPressed,
    ),
    right: (
      icon: bySentence ? FushiIcons.skipNext : FushiIcons.fastForward,
      tooltip: rightAction.tooltip,
      onPressed: rightAction.onPressed,
    ),
  );
}

/// M3 Expressive 悬浮迷你播放条（2026-10，工具栏样式 = 悬浮时阅读器底部用它取代
/// 整宽 [AudiobookPlayBar]）。与 [FushiFloatingToolbar] 同一视觉：64 高全圆角胶囊 +
/// 阴影，内容 `[上一句] [当前句 + 波浪进度] [下一句] [跟随]`；中间信息区可点
/// （[onOpenPanel] = 展开有声书侧板）。播放键默认不在条里——它是条旁的 M3E 形状
/// 变形 FAB（[AudiobookPlayFab]，圆 ↔ 圆角方），整块底部只有一颗播放键；
/// [showPlayButton] 为 true 时（无 FAB 的调用方）放进条内。
///
/// 进度：全书时间轴上的 [FushiWavyLinearProgress]，播放中波动、暂停收平成直线
/// （[FushiWavyLinearProgress.waving]）。Apple 设计系统下胶囊是分组卡面 + 发丝描边，
/// 进度是 3px 细线。
///
/// 上一句 / 下一句与 [AudiobookPlayBar] 同一实现（[audiobookSkipKeys]）：跟随
/// 「跳转方式」（按句 / 按 N 秒），[invertSkip] 只换功能、箭头图标不动（#4543）。
class AudiobookMiniPlayer extends StatefulWidget {
  const AudiobookMiniPlayer({
    required this.controller,
    this.onOpenPanel,
    this.skipActionSeconds = 0,
    this.invertSkip = false,
    this.showPlayButton = false,
    this.colors,
    this.tick = const Duration(milliseconds: 500),
    this.coverPath,
    this.chapterLabel,
    this.jumpMarks,
    this.omitKeys = const <AudiobookBarKey>{},
    super.key,
  });

  final AudiobookPlayerController controller;
  final VoidCallback? onOpenPanel;

  /// 不画的自带键（用户单独摆进了下面那条悬浮工具栏），同 [AudiobookPlayBar.omitKeys]。
  final Set<AudiobookBarKey> omitKeys;

  /// 「跳转记录」在全书时间轴上的落点（0~1，返回点 / 前进点），画在底边进度线上、
  /// 只看不点（拖动命中区照旧是整条带子）。null = 不画。
  final ({List<double> back, List<double> forward})? jumpMarks;
  final int skipActionSeconds;
  final bool invertSkip;
  final bool showPlayButton;
  final FushiFloatingToolbarColors? colors;

  /// 封面文件（M3E 形态下裁成四瓣 cookie 放在条左端）；null 画书本图标。
  final String? coverPath;

  /// 当前章名（当前句下面一行小字）。
  final String? chapterLabel;

  /// 播放中进度刷新周期（控制器只在 cue / 播放态变化时 notify）。
  final Duration tick;

  /// 条高（M3E 悬浮工具栏规格 64）。
  static const double height = kFushiFloatingToolbarExtent;

  @override
  State<AudiobookMiniPlayer> createState() => _AudiobookMiniPlayerState();
}

class _AudiobookMiniPlayerState extends State<AudiobookMiniPlayer>
    with StateResourceScope<AudiobookMiniPlayer> {
  Timer? _ticker;

  /// 所在子树的 [TickerMode]（被歌词覆盖层盖住 / 被别的路由盖住时为 false）。
  bool _tickerModeEnabled = true;

  @override
  void initState() {
    super.initState();
    listenTo(widget.controller, _onController, slot: #controller);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 依赖 TickerMode：它翻转时这里重跑、随后照常 build——恢复时这一帧就按控制器
    // 现值画出进度，不等下一个 tick。
    _tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    _syncTicker();
  }

  @override
  void didUpdateWidget(AudiobookMiniPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      listenTo(widget.controller, _onController, slot: #controller);
    }
    _syncTicker();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _onController() {
    if (!mounted) return;
    _syncTicker();
    setState(() {});
  }

  /// 只在播放中、且所在子树看得见（[TickerMode] 开）时跑周期刷新：暂停时进度不动，
  /// 被盖住时刷了也没人看（BUG-4126），都不常驻计时器。
  void _syncTicker() {
    final bool run = widget.controller.isPlaying && _tickerModeEnabled;
    if (run && _ticker == null) {
      _ticker = ownTimer(
        Timer.periodic(widget.tick, (_) {
          if (mounted) setState(() {});
        }),
        slot: #ticker,
      );
    } else if (!run) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  /// 各套迷你播放条共用同一处整书进度显示，跳转在途时显示目标位置。
  double get _progressFraction {
    final AudiobookPlayerController c = widget.controller;
    final int totalMs = c.totalDuration.inMilliseconds;
    if (totalMs <= 0) return 0.0;
    return (c.globalPosition.sinkMs / totalMs).clamp(0.0, 1.0);
  }

  /// 进度线叠上跳转落点刻度（刻度比 3px 线高，上下溢出画，不改线占的高度）。
  Widget _withJumpMarks(Widget progress) {
    final ({List<double> back, List<double> forward})? marks = widget.jumpMarks;
    if (marks == null || (marks.back.isEmpty && marks.forward.isEmpty)) {
      return progress;
    }
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        progress,
        Positioned(
          left: 0,
          right: 0,
          top: -4,
          bottom: -4,
          child: FushiJumpProgressMarks(
            back: marks.back,
            forward: marks.forward,
            tickHeight: 11,
          ),
        ),
      ],
    );
  }

  bool _shows(AudiobookBarKey key) => !widget.omitKeys.contains(key);

  ({AudiobookSkipKey left, AudiobookSkipKey right}) _skipKeys() =>
      audiobookSkipKeys(
        controller: widget.controller,
        skipActionSeconds: widget.skipActionSeconds,
        invertSkip: widget.invertSkip,
      );

  /// M3 Expressive 形态（Material 设计系统）：整条是饱和 primaryContainer 大圆角
  /// 胶囊——左端四瓣 cookie 裁切的封面，中间当前句 + 章名小字（可点 = 展开侧板），
  /// 右端连接式按钮组「上一句 / 播放（形状变形 FAB，按下回弹）/ 下一句」，按下的
  /// 键变宽、邻键让出（[FushiButtonGroup]，弹簧）；全书进度是一条贴着胶囊底边的
  /// 波浪线（播放中流动、暂停收平）。
  Widget _buildExpressive(BuildContext context) {
    final AudiobookPlayerController c = widget.controller;
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    final Color bg = cs.primaryContainer;
    final Color fg = cs.onPrimaryContainer;
    final ButtonStyle flat = IconButton.styleFrom(foregroundColor: fg);
    final ({AudiobookSkipKey left, AudiobookSkipKey right}) skipKeys =
        _skipKeys();
    final AudiobookSkipKey left = skipKeys.left;
    final AudiobookSkipKey right = skipKeys.right;
    final double fraction = _progressFraction;
    final String cue = c.currentCue?.text.trim() ?? '';
    final String label = cue.isEmpty ? t.reader_audiobook_now_playing : cue;
    final String chapter = widget.chapterLabel?.trim() ?? '';
    final String? coverPath = widget.coverPath;
    final OutlinedBorder coverShape = MaterialShapeBorder(
      shape: MaterialShapes.cookie4Sided,
    );
    final Widget cover = SizedBox.square(
      dimension: 44,
      child: coverPath == null
          ? DecoratedBox(
              decoration: ShapeDecoration(color: cs.primary, shape: coverShape),
              child: Center(
                child: FushiIcon(
                  FushiIcons.audiobook,
                  color: cs.onPrimary,
                  size: 22,
                ),
              ),
            )
          : ClipPath(
              clipper: ShapeBorderClipper(shape: coverShape),
              child: Image(
                image: resizedFileImage(
                  File(coverPath),
                  width: kMiniCoverDecodePixelWidth,
                ),
                key: const ValueKey<String>('audiobook_mini_player_cover'),
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => ColoredBox(color: cs.primary),
              ),
            ),
    );
    final Widget info = Expanded(
      child: Semantics(
        button: widget.onOpenPanel != null,
        label: t.reader_mini_player_open,
        child: InkWell(
          key: const ValueKey<String>('audiobook_mini_player_open'),
          borderRadius: const BorderRadius.all(Radius.circular(20)),
          onTap: widget.onOpenPanel,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                AnimatedSwitcher(
                  duration: fushiMotionDuration(context, FushiMotion.short),
                  switchInCurve: FushiMotion.enter,
                  switchOutCurve: FushiMotion.exit,
                  layoutBuilder: (Widget? current, List<Widget> previous) =>
                      Stack(
                        alignment: AlignmentDirectional.centerStart,
                        children: <Widget>[
                          ...previous,
                          if (current != null) current,
                        ],
                      ),
                  child: Text(
                    label,
                    key: ValueKey<String>('mini_cue_$label'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (chapter.isNotEmpty)
                  Text(
                    chapter,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: fg.withValues(alpha: 0.72),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    final List<Widget> transport = <Widget>[
      if (_shows(AudiobookBarKey.previous))
        _FocusableBarButton(
          id: const FushiFocusId('audiobook_prev'),
          icon: FushiIcon(left.icon),
          iconSize: 26,
          style: flat,
          tooltip: left.tooltip,
          onPressed: left.onPressed,
        ),
      if (_shows(AudiobookBarKey.playPause))
        AudiobookPlayFab(controller: c, size: 52),
      if (_shows(AudiobookBarKey.next))
        _FocusableBarButton(
          id: const FushiFocusId('audiobook_next'),
          icon: FushiIcon(right.icon),
          iconSize: 26,
          style: flat,
          tooltip: right.tooltip,
          onPressed: right.onPressed,
        ),
    ];
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: kAudiobookMiniPlayerExpressiveMinHeight,
      ),
      child: FushiFloatingPill(
        key: const ValueKey<String>('audiobook_mini_player'),
        color: bg,
        padding: EdgeInsets.zero,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(28)),
        ),
        child: Stack(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                10,
                8,
                8,
                _kMiniPlayerScrubBandHeight,
              ),
              child: Row(
                children: <Widget>[
                  cover,
                  info,
                  if (transport.isNotEmpty)
                    FushiButtonGroup(spacing: 2, children: transport),
                  if (_shows(AudiobookBarKey.follow))
                    AudiobookFollowAudioButton(
                      controller: c,
                      foregroundColor: fg,
                    ),
                ],
              ),
            ),
            Positioned(
              left: 24,
              right: 24,
              bottom: 0,
              child: _ScrubbableProgress(
                controller: c,
                fraction: fraction,
                child: (double shown) => _withJumpMarks(
                  FushiWavyLinearProgress(
                    key: const ValueKey<String>(
                      'audiobook_mini_player_progress',
                    ),
                    value: shown,
                    waving: c.isPlaying,
                    strokeWidth: 3,
                    color: fg,
                    trackColor: fg.withValues(alpha: 0.18),
                    stopIndicatorColor: Colors.transparent,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    apple: (BuildContext context) =>
        _buildCompact(context, progressBar: _appleProgress),
    material: (BuildContext context) => isEinkTheme(context)
        ? _buildCompact(context, progressBar: _einkProgress)
        : _buildExpressive(context),
  );

  /// Apple：系统细进度条（[FushiLinearProgressIndicator] 的 Apple 分支，全圆角
  /// 强调色细轨、值变化平滑过渡）。
  Widget _appleProgress(BuildContext context, double fraction, Color fg) =>
      FushiLinearProgressIndicator(
        value: fraction,
        minHeight: 3,
        color: appleColorsOf(context).accent,
        backgroundColor: fg.withValues(alpha: 0.16),
      );

  /// 墨水屏：无动画的 Material 细条。
  Widget _einkProgress(BuildContext context, double fraction, Color fg) =>
      ClipRRect(
        borderRadius: const BorderRadius.all(Radius.circular(2)),
        child: LinearProgressIndicator(
          value: fraction,
          minHeight: 3,
          color: fg,
          backgroundColor: fg.withValues(alpha: 0.16),
        ),
      );

  /// Apple 与墨水屏共用的紧凑迷你播放条，只有进度条 [progressBar] 各取一套。
  Widget _buildCompact(
    BuildContext context, {
    required Widget Function(BuildContext context, double fraction, Color fg)
    progressBar,
  }) {
    final AudiobookPlayerController c = widget.controller;
    final ThemeData theme = Theme.of(context);
    final ({
      Color container,
      Color foreground,
      Color selectedContainer,
      Color selectedForeground,
    })
    palette = fushiFloatingToolbarPalette(context, colors: widget.colors);
    final Color fg = palette.foreground;
    final ButtonStyle flat = IconButton.styleFrom(foregroundColor: fg);
    final ({AudiobookSkipKey left, AudiobookSkipKey right}) skipKeys =
        _skipKeys();
    final AudiobookSkipKey left = skipKeys.left;
    final AudiobookSkipKey right = skipKeys.right;
    final double fraction = _progressFraction;
    final String cue = c.currentCue?.text.trim() ?? '';
    final String label = cue.isEmpty ? t.reader_audiobook_now_playing : cue;
    final Widget progress = _withJumpMarks(progressBar(context, fraction, fg));
    final Widget infoContent = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            switchInCurve: FushiMotion.enter,
            switchOutCurve: FushiMotion.exit,
            layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
              alignment: AlignmentDirectional.centerStart,
              children: <Widget>[...previous, if (current != null) current],
            ),
            child: Text(
              label,
              key: ValueKey<String>('mini_cue_$label'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: fg,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(height: 6),
          progress,
        ],
      ),
    );
    const ValueKey<String> openKey = ValueKey<String>(
      'audiobook_mini_player_open',
    );
    const BorderRadius openRadius = BorderRadius.all(Radius.circular(20));
    final Widget info = Expanded(
      child: Semantics(
        button: widget.onOpenPanel != null,
        label: t.reader_mini_player_open,
        child: FushiSkinSwitch(
          material: (_) => InkWell(
            key: openKey,
            borderRadius: openRadius,
            onTap: widget.onOpenPanel,
            child: infoContent,
          ),
          apple: (_) => FushiPlainButton(
            key: openKey,
            borderRadius: openRadius,
            onPressed: widget.onOpenPanel,
            child: infoContent,
          ),
        ),
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: AudiobookMiniPlayer.height),
      child: FushiFloatingPill(
        key: const ValueKey<String>('audiobook_mini_player'),
        color: palette.container,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          children: <Widget>[
            // 与 MD3 版同一顺序（用户 2026-11-03）：字幕与进度条在左占满，上一句 /
            // 播放 / 下一句成组在右。
            info,
            if (_shows(AudiobookBarKey.previous))
              _FocusableBarButton(
                id: const FushiFocusId('audiobook_prev'),
                icon: FushiIcon(left.icon),
                iconSize: 24,
                style: flat,
                tooltip: left.tooltip,
                onPressed: left.onPressed,
              ),
            if (widget.showPlayButton && _shows(AudiobookBarKey.playPause))
              AudiobookPlayFab(controller: c, size: 48),
            if (_shows(AudiobookBarKey.next))
              _FocusableBarButton(
                id: const FushiFocusId('audiobook_next'),
                icon: FushiIcon(right.icon),
                iconSize: 24,
                style: flat,
                tooltip: right.tooltip,
                onPressed: right.onPressed,
              ),
            if (_shows(AudiobookBarKey.follow))
              AudiobookFollowAudioButton(controller: c, foregroundColor: fg),
          ],
        ),
      ),
    );
  }
}

/// 有声书播放键（MD3 = [FushiToolbarFab] playButton 的统一播放键多边形，播放中
/// 转半瓣；Apple = Apple Music 式裸字形 [FushiApplePlayPauseButton]：无底、无着色、
/// label 色实心 play / pause，命中区沿用 [size]），悬浮工具栏 / 迷你播放条旁共用。
/// 只随控制器重建。
class AudiobookPlayFab extends StatelessWidget {
  const AudiobookPlayFab({required this.controller, this.size = 56, super.key});

  final AudiobookPlayerController controller;
  final double size;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? _) {
        final bool playing = controller.isPlaying;
        return FushiSkinSwitch(
          apple: (BuildContext context) => FushiFocusTarget(
            id: const FushiFocusId('audiobook_play'),
            child: Semantics(
              identifier: 'fushi.reader.audiobook.play_fab',
              container: true,
              child: FushiApplePlayPauseButton(
                key: const ValueKey<String>('audiobook_play_fab'),
                isPlaying: playing,
                tooltip: playing ? t.pause : t.play,
                glyphSize: size * 0.55,
                extent: math.max(size, 48),
                onPressed: () => controller.togglePlayPause(),
              ),
            ),
          ),
          material: (BuildContext context) => FushiFocusTarget(
            id: const FushiFocusId('audiobook_play'),
            child: FushiToolbarFab(
              key: const ValueKey<String>('audiobook_play_fab'),
              icon: playing ? FushiIcons.pause : FushiIcons.play,
              tooltip: playing ? t.pause : t.play,
              morphing: true,
              playButton: true,
              rounded: playing,
              size: size,
              semanticsId: 'fushi.reader.audiobook.play_fab',
              onPressed: () => controller.togglePlayPause(),
            ),
          ),
        );
      },
    );
  }
}
