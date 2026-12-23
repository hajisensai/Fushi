import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/video/audio_energy_probe.dart';
import 'package:fushi/src/media/video/subtitle_delay_input_debounce.dart';
import 'package:fushi/src/media/video/subtitle_delay_slider_range.dart';
import 'package:fushi/src/media/video/subtitle_waveform_painter.dart';
import 'package:fushi/src/media/video/subtitle_waveform_segments.dart';
import 'package:fushi/src/media/video/video_m3e_panel_theme.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_focusable.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi/src/utils/components/fushi_row_selector.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 字幕对轴的「音频波形」入口面板（TODO-1051 阶段B；TODO-1207 改为按钮触发的放大可交互视图）。
///
/// 挂在视频快速设置面板的「字幕调轴」区。TODO-1207 之前是一块**常驻的小波形**（纯
/// [CustomPaint]，只能看不能操作，普通用户嫌它占地方又看不清）。现在收敛成一个
/// **紧凑的可点击入口**（一行图标 + 标签 + 提示 + 放大图标）：点击弹出
/// [SubtitleWaveformZoomView]——放大的可交互视图，可横向拖动查看整条时间轴、用底部
/// 调轴控件把字幕 cue 线对齐到波形语音峰值。
///
/// **入口常驻可见（TODO-1315，勿再回退）**：入口按钮挂载即显、绝不因波形探测结果收起。
/// 它只是一个「点击进入波形对轴」的按钮，不承载任何波形数据，故不依赖探测成功与否——只
/// 要上层 [VideoQuickSettingsSheet] 判定有字幕 cue + 可抽波形（本地视频路径）就挂上本面板，
/// 入口就一直在、一直可点。历史上（TODO-1315 之前）本面板在挂载时预探测、探测返回空包络
/// 即 [SizedBox.shrink] **把整个入口收起**，弱设备 / 移动端因此「入口没了、进不去」（用户
/// 报「字幕调轴入口也没了」）；该「探测为空即隐藏入口」行为已废弃，**勿再引入**。
///
/// **懒探测（TODO-1315）**：波形数据来自 [loadWaveformSegment]（页面经 ffmpeg 按段抽逐帧
/// 音频能量）。**只在用户点击入口时**才抽，不在挂载时预跑——进字幕设置分类不再被 ffmpeg
/// 抽轨拖卡。点击时先抽播放头所在那一段（[SubtitleWaveformSegments]），其余段在放大视图里
/// 滚到才抽（反馈 EUvw-RjUE4：时间窗是片长全程，不再截在自动对轴的 20 分钟探测上界）。
/// 放大视图关闭后分段状态随之释放（页面级 `WaveformEnvelopeCache` 按段留一份供秒开）。
/// 首段返回空包络（无音轨 / ffmpeg 不可用 / 超时）就不弹窗、改在入口副标题内联提示
/// 「本设备无法生成波形」，入口仍在、可重试。
///
/// **调轴同源、零第二套状态**：放大视图里的所有调轴都经 [onCommitDelay] 写回上方快速
/// 设置的权威 `_delayMs`，与顶部滑条 / 步进 / 自动对轴完全同一个延迟值。本面板自身不落
/// 任何新持久化字段。
///
/// **cue 线随延迟平移**：要平移的延迟经 [initialDelayMs] 从上方权威传入，放大视图打开时
/// 以它为初值——上方任意手动调轴 / 自动对轴改延迟后，（若打开的）放大视图 cue 线随之平移。
///
/// 不在 paint 里跑 ffmpeg：[loadWaveformSegment] 只在点击 / 滚到某段时调（页面侧带缓存），降采样
/// （[downsampleEnergyEnvelope]，纯函数）随目标宽度算，painter 只读 0..1 桶。
class SubtitleWaveformAlignPanel extends StatefulWidget {
  const SubtitleWaveformAlignPanel({
    required this.initialDelayMs,
    required this.cues,
    required this.durationMs,
    required this.loadWaveformSegment,
    this.onCommitDelay,
    this.onAutoAlign,
    this.onSnapDelayToCue,
    this.onPlayCue,
    this.isPlaying,
    this.onTogglePlayPause,
    this.keyboardShortcuts,
    this.onSeek,
    this.positionListenable,
    this.currentPositionMs,
    super.key,
  });

  /// 当前字幕延迟（毫秒，正=字幕延后）。由上方快速设置面板的权威 `_delayMs` 传入；
  /// 作为（点击后打开的）放大对轴视图 cue 线的初值，随权威延迟一起整体平移。
  final int initialDelayMs;

  /// 当前字幕 cue 列表（取 start/end 画边界线）。不可变，面板只读，绝不改 cue 本体。
  final List<AudioCue> cues;

  /// 视频总时长（毫秒）= 波形时间窗上界（全程，见 [subtitleWaveformWindowEndMs]）。
  /// <=0（未知）时用 cue 的最晚结束时间兜底。
  final int durationMs;

  /// 抽一段 `[startMs, endMs)` 的音频能量包络（原始逐帧 dB 序列）。由页面提供（经
  /// extractAudioEnergyEnvelope 的 `-ss`/`-t` 分段抽，流音源只拉该段）；返回空列表 = 该段
  /// 拿不到波形（首段为空即降级态，入口内联提示不可用、不隐藏）。TODO-1315 起**只在用户
  /// 点击入口时**才开始抽（懒探测），不在挂载时预跑。
  final SubtitleWaveformSegmentLoader loadWaveformSegment;

  /// 把放大视图里调出的延迟写回上方权威 `_delayMs`（-> `onSetDelay` 落盘 + 实时生效）。
  /// null = 放大视图只读（不显示调轴控件），但仍可查看波形。由 [VideoQuickSettingsSheet]
  /// 传 `(ms) => _commitDelay(ms)` 保证与顶部调轴同源、零第二套状态。
  final Future<void> Function(int delayMs)? onCommitDelay;

  /// TODO-1316：一键自动对轴回调（= 页面 `_autoAlignSubtitle`：抽音频能量与字幕 cue 互
  /// 相关求整体平移并写穿延迟，返回本次实际平移 offset；低置信 / 无数据返回 null）。传入
  /// 时放大对轴视图显示「自动对轴」按钮，与顶部快速设置的自动对轴按钮同一逻辑、零第二套
  /// 状态。null = 不显示该按钮（无字幕 / 无视频路径）。
  final Future<int?> Function()? onAutoAlign;

  /// 「上一句 / 下一句字幕对齐到当前播放时间」回调（= 页面 `_snapSubtitleDelayToCue`，
  /// 与键盘 Ctrl+Shift+←/→ 同一执行体）。按目标 cue 求**绝对**偏移并写穿延迟，返回
  /// 本次写穿的新延迟供放大视图同步本地预览；已是首末句 / 位置未就绪返回 null（不改值）。
  /// 本面板只透传给 [SubtitleWaveformZoomView]。null = 不显示这两个按钮（无字幕 cue）。
  final int? Function({required bool next})? onSnapDelayToCue;

  /// TODO-1244：逐句试听回调。放大对轴视图的每句字幕旁挂一个播放按钮，点击把播放器
  /// seek 到该句（叠加当前预览延迟后的）时间并播放，方便用户核对「这段波形是哪句话」。
  /// null = 不显示逐句播放按钮（无播放器 / 只读）。由页面传 `(ms) => seek+play`，复用现有
  /// 播放器，不新建音频栈。
  final Future<void> Function(int startMs)? onPlayCue;

  /// 读当前是否正在播放（驱动放大视图内播放/暂停按钮图标）。null = 不显示该按钮。
  final bool Function()? isPlaying;

  /// 播放/暂停切换回调（放大视图内的播放条按钮点击）。复用现有播放器，不新建音频栈。
  /// null = 不显示该按钮。
  final Future<void> Function()? onTogglePlayPause;

  /// 放大对轴弹窗内生效的键盘快捷键整表（复用视频页 registry 驱动 map）。null = 弹窗内
  /// 不接管键盘。
  final Map<ShortcutActivator, VoidCallback>? keyboardShortcuts;

  /// 点击波形空白处把播放头 seek 到对应时间（毫秒）。null = 波形不可点击 seek。
  final Future<void> Function(int positionMs)? onSeek;

  /// 可选：播放位置变化的通知源（如 VideoPlayerController），用于重绘播放头。
  final Listenable? positionListenable;

  /// 可选：读当前播放位置（毫秒）。null 时不画播放头。
  final int Function()? currentPositionMs;

  @override
  State<SubtitleWaveformAlignPanel> createState() =>
      _SubtitleWaveformAlignPanelState();
}

class _SubtitleWaveformAlignPanelState
    extends State<SubtitleWaveformAlignPanel> {
  /// TODO-1315 懒加载：波形探测（ffmpeg 抽逐帧能量包络）只在用户**点开放大对轴视图**时
  /// 触发，不在面板挂载（进字幕设置分类）时预跑——弱设备开设置不再被 ffmpeg 抽轨拖卡。
  /// true = 点开后正在抽播放头所在那一段，入口显示 spinner 并防重入。
  bool _probing = false;

  /// 上次点开探测返回空包络（无音轨 / ffmpeg 不可用 / 超时的降级态）。true 时
  /// 入口副标题改显「本设备无法生成波形」，不弹放大视图（不崩不空白）；再次点击重试时清零。
  bool _probeUnavailable = false;

  /// TODO-1315 懒加载入口：点击才抽波形——先抽播放头所在那一段（页面侧按段缓存，二次点开
  /// 命中缓存秒开），非空才弹放大视图，其余段由视图滚到时再抽；首段为空（降级）改显不可用
  /// 提示、不弹窗。分段状态的生命周期 = 本次弹窗，关闭即 dispose——弱设备内存/绘制零常驻。
  Future<void> _openZoomView() async {
    if (_probing) return;
    setState(() {
      _probing = true;
      _probeUnavailable = false;
    });
    final SubtitleWaveformSegments segments = SubtitleWaveformSegments(
      durationMs: subtitleWaveformWindowEndMs(
        durationMs: widget.durationMs,
        cues: widget.cues,
      ),
      loadSegment: widget.loadWaveformSegment,
    );
    final int anchorMs = widget.currentPositionMs?.call() ?? 0;
    final bool ready = await segments.ensureSegmentAt(anchorMs);
    if (!mounted) {
      segments.dispose();
      return;
    }
    setState(() => _probing = false);
    if (!ready) {
      segments.dispose();
      setState(() => _probeUnavailable = true);
      return;
    }
    try {
      await showAppDialog<void>(
        context: context,
        useRootNavigator: true,
        builder: (BuildContext _) => SubtitleWaveformZoomView(
          segments: segments,
          cues: widget.cues,
          initialDelayMs: widget.initialDelayMs,
          onCommitDelay: widget.onCommitDelay,
          onAutoAlign: widget.onAutoAlign,
          onSnapDelayToCue: widget.onSnapDelayToCue,
          onPlayCue: widget.onPlayCue,
          isPlaying: widget.isPlaying,
          onTogglePlayPause: widget.onTogglePlayPause,
          keyboardShortcuts: widget.keyboardShortcuts,
          onSeek: widget.onSeek,
          positionListenable: widget.positionListenable,
          currentPositionMs: widget.currentPositionMs,
        ),
      );
    } finally {
      // 退出释放：分段状态随弹窗结束（页面级缓存仍按段留一份供秒开）。
      segments.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = _alignPanelScheme(context, theme.colorScheme);
    // TODO-1315：入口常驻可见（挂载即显、不预探测波形），点击才懒抽 + 弹放大视图。
    return _buildEntryButton(theme, cs);
  }

  /// 紧凑入口：一行「图标 + 标签 + 提示 + 放大/加载图标」，整行可点。TODO-1315 起入口
  /// **常驻可见**（挂载即显、不预探测），点击才懒抽波形并弹放大视图；探测中显示 spinner，
  /// 空包络（降级）副标题改显不可用提示。
  Widget _buildEntryButton(ThemeData theme, ColorScheme cs) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double gap = tokens.spacing.gap;
    final String hint = _probeUnavailable
        ? t.video_subtitle_waveform_unavailable
        : t.video_subtitle_waveform_open_hint;
    // M3E：入口是一块 tonal 分区卡（Apple 下这些容器角色已由
    // [_alignPanelScheme] 换成 Apple 填充 / 强调色淡底）（面板中性主题下的 surfaceContainer），前置
    // 波形图标放进 secondaryContainer 圆形色块，与设置侧板里的分组卡同一层级。
    final Widget content = Padding(
      padding: EdgeInsets.all(gap),
      child: Row(
        children: <Widget>[
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: cs.secondaryContainer,
              shape: BoxShape.circle,
            ),
            child: FushiIcon(
              FushiIcons.audio,
              color: cs.onSecondaryContainer,
              size: 22,
            ),
          ),
          SizedBox(width: gap),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  t.video_subtitle_waveform_open,
                  style: context.fushiType.titleSmallEmphasized,
                ),
                Text(
                  hint,
                  style: context.fushiType.bodySmall.copyWith(
                    color: _probeUnavailable ? cs.error : cs.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          SizedBox(width: gap),
          _probing
              ? SizedBox(
                  width: 22,
                  height: 22,
                  child: FushiCircularProgressIndicator(
                    strokeWidth: 2,
                    color: cs.primary,
                  ),
                )
              : FushiIcon(
                  FushiIcons.zoomIn,
                  color: cs.onSurfaceVariant,
                  size: 22,
                ),
        ],
      ),
    );
    const ValueKey<String> buttonKey = ValueKey<String>(
      'subtitle-waveform-open-button',
    );
    final BorderRadius radius = fushiCardBorderRadius(context);
    final VoidCallback? onOpen = _probing ? null : _openZoomView;
    return FushiSkinSwitch(
      material: (_) => Material(
        key: buttonKey,
        color: cs.surfaceContainer,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: onOpen, child: content),
      ),
      // Apple：卡片式按钮，系统填充底，按下变淡。
      apple: (_) => FushiPlainButton(
        key: buttonKey,
        onPressed: onOpen,
        fill: cs.surfaceContainer,
        borderRadius: radius,
        child: content,
      ),
    );
  }
}

/// **纯函数**：波形视口（滚动偏移 [scrollOffset]、视口宽 [viewportWidth]，整条时间轴
/// `[0, windowEndMs]` 铺在 [contentWidth] 上）对应的时间区间，左右各加半个视口宽的
/// 预取余量，clamp 到 `[0, windowEndMs]`。分段懒抽按它请求段。
({int startMs, int endMs}) waveformViewportRangeMs({
  required double scrollOffset,
  required double viewportWidth,
  required double contentWidth,
  required int windowEndMs,
}) {
  if (contentWidth <= 0 || windowEndMs <= 0) {
    return (startMs: 0, endMs: 0);
  }
  final double msPerPx = windowEndMs / contentWidth;
  final double margin = viewportWidth / 2;
  final double start = (scrollOffset - margin) * msPerPx;
  final double end = (scrollOffset + viewportWidth + margin) * msPerPx;
  return (
    startMs: start <= 0 ? 0 : start.floor(),
    endMs: end >= windowEndMs ? windowEndMs : end.ceil(),
  );
}

/// 放大的可交互波形对轴视图（TODO-1207）。经 [SubtitleWaveformAlignPanel] 的入口按钮
/// 弹出（showDialog）。
///
/// **交互模型（平移查看 vs 调轴，物理分离、永不冲突）**：
/// - **横向拖动上方波形区 = 平移查看**：波形按固定像素密度铺开在一条可横向滚动的时间轴
///   上，拖动 / 滚轮平移查看不同时间段。时间轴是片长全程，包络按段懒抽——滚到哪段抽哪段，
///   抽取中的段盖一层骨架闪光（反馈 EUvw-RjUE4）。可用缩放按钮改密度看细节。
/// - **横向拖动波形下方的字幕条 = 直接对轴**：抓住字幕块沿时间轴左右滑，把它对到语音波峰
///   即完成对轴（整体延迟平移，cue 线 / 字幕块 / 列表实时跟手，松手落盘）。这与上一条的
///   平移查看落在不同 widget、不同拖动手势上，永不冲突——省得为了 ±50ms 滚到底用控件条。
/// - **调轴控件条（细调兜底）**：滑条 / 步进 / 归零 / 数值输入，改动经 [onCommitDelay]
///   写回上方权威 `_delayMs`（同源、零第二套状态），与拖字幕条对轴同一个延迟值。
///
/// 两类操作作用在不同 widget（波形区 = 滚动手势；控件条 = 独立控件），故横向拖查看永不
/// 误触调轴，反之亦然。
///
/// **图例**：顶部一行标出「响度包络 / 字幕边界 / 播放头」三层颜色，解决「看不懂」。
class SubtitleWaveformZoomView extends StatefulWidget {
  const SubtitleWaveformZoomView({
    required this.segments,
    required this.cues,
    required this.initialDelayMs,
    this.onCommitDelay,
    this.onAutoAlign,
    this.onSnapDelayToCue,
    this.onPlayCue,
    this.isPlaying,
    this.onTogglePlayPause,
    this.keyboardShortcuts,
    this.onSeek,
    this.positionListenable,
    this.currentPositionMs,
    super.key,
  });

  /// 分段懒抽的音频能量包络（时间窗 = [SubtitleWaveformSegments.durationMs] = 片长全程）。
  /// 视图按视口请求段（[SubtitleWaveformSegments.ensureRange]），拼好的整条逐帧包络按放大后
  /// 的时间轴宽度降采样成波形桶。由打开方创建与 dispose，本视图只监听。
  final SubtitleWaveformSegments segments;

  /// 字幕 cue 列表（TODO-1244）。取 start/end 画边界竖线（painter 内部叠加当前延迟），
  /// 并在波形下方的文本条里按各句时间位置显示句文本 + 逐句播放按钮。只读，绝不改 cue 本体。
  final List<AudioCue> cues;

  /// 打开时的当前延迟（毫秒），本地权威初值。
  final int initialDelayMs;

  /// 调轴写回上方权威 `_delayMs`。null = 只读（不显示调轴控件）。
  final Future<void> Function(int delayMs)? onCommitDelay;

  /// TODO-1316：一键自动对轴回调（同 [SubtitleWaveformAlignPanel.onAutoAlign]）。传入时
  /// 放大对轴视图显示「自动对轴」按钮，点击调此回调求整体平移并经 [onCommitDelay] 同步；
  /// null = 不显示按钮。
  final Future<int?> Function()? onAutoAlign;

  /// 「上一句 / 下一句字幕对齐到当前播放时间」回调（同
  /// [SubtitleWaveformAlignPanel.onSnapDelayToCue]）。传入时底部调轴控件条显示这两个
  /// 按钮，点击后把回传的新延迟经 [_commit] 同步到本地预览 + cue 线；null = 不显示。
  final int? Function({required bool next})? onSnapDelayToCue;

  /// TODO-1244：逐句试听回调。文本条每句的播放按钮点击时把播放器 seek 到该句（叠加当前
  /// 预览延迟后的）时间并播放。null = 不显示播放按钮。
  final Future<void> Function(int startMs)? onPlayCue;

  /// 读当前是否正在播放（驱动播放/暂停按钮图标）。null = 不显示播放/暂停按钮。
  final bool Function()? isPlaying;

  /// 播放/暂停切换回调。null = 不显示播放/暂停按钮。
  final Future<void> Function()? onTogglePlayPause;

  /// 弹窗内生效的键盘快捷键整表（复用视频页 registry 驱动 map）。非空时把弹窗内容包进
  /// [CallbackShortcuts] + 自动聚焦，使空格暂停 / 方向键 seek / 帧步进等在弹窗打开时照常
  /// 生效（弹窗夺焦后视频页那套 media_kit 快捷键收不到按键）。null = 弹窗不接管键盘。
  final Map<ShortcutActivator, VoidCallback>? keyboardShortcuts;

  /// 点击波形把播放头 seek 到点击 x 对应的时间（毫秒）。null = 波形不可点击 seek。
  final Future<void> Function(int positionMs)? onSeek;

  /// 可选：播放位置变化通知源，驱动播放头重绘。
  final Listenable? positionListenable;

  /// 可选：读当前播放位置（毫秒），画播放头。
  final int Function()? currentPositionMs;

  @override
  State<SubtitleWaveformZoomView> createState() =>
      _SubtitleWaveformZoomViewState();
}

class _SubtitleWaveformZoomViewState extends State<SubtitleWaveformZoomView>
    with StateResourceScope<SubtitleWaveformZoomView> {
  /// 本地权威延迟（毫秒，乐观更新）。改动经 [_commit] 写回上方 `_delayMs`。
  late int _delayMs = widget.initialDelayMs;

  /// 拖动滑条 / 波形上拖字幕条时的临时预览值（松手才 [_commit] 落盘）。null = 未拖动。
  int? _dragMs;

  /// 直接在波形上横拖字幕条对轴时的精确累计延迟（毫秒，含小数）。落 [_dragMs]（取整）前
  /// 保留亚像素精度，避免每帧小位移取整丢步。null = 未在拖字幕条。
  double? _cueDragMsPrecise;

  /// TODO-1316：波形对轴视图内自动对轴进行中；true 时按钮切 spinner 并禁用（防重入）。
  bool _autoAligning = false;

  /// TODO-1316：上次自动对轴置信度低 / 无数据（[SubtitleWaveformZoomView.onAutoAlign] 返回
  /// null），未改延迟。true 时按钮下方显示「未能可信对轴」提示（放大视图内自带反馈，不依赖
  /// 被弹窗遮蔽的页面 OSD）；任一 [_commit]（手动或成功自动对轴）前清零。
  bool _autoAlignLowConfidence = false;

  /// 时间轴缩放（每毫秒像素 = _basePxPerMs * _zoom）。放大看细节、缩小看全局。
  double _zoom = 1.0;

  /// 数值输入框控制器（与滑条 / 步进共享同一权威 [_delayMs]，经 [_commit] 同步）。
  late final TextEditingController _delayController = TextEditingController(
    text: '${widget.initialDelayMs}',
  );

  /// 数值输入框「边键入边生效」去抖（BUG-918）：原字段只在 [onSubmitted]（Enter）提交、
  /// 无 [onChanged]，用户报「不按回车不更新、backspace 没反应」。改为键入即去抖 350ms 后
  /// [_commit]，无需回车。与 [VideoSubtitleSyncRow] 共享 [SubtitleDelayInputDebounce]
  /// （原两处逐行拷贝已抽出）。
  late final SubtitleDelayInputDebounce _delayInput =
      SubtitleDelayInputDebounce(
        controller: _delayController,
        isMounted: () => mounted,
        currentDelayMs: () => _delayMs,
        commit: _commit,
      );

  final ScrollController _scrollController = ScrollController();

  /// 每根波形柱的目标像素宽（含间隙）。
  static const double _barSlotPx = 3.0;

  /// 基础时间密度：每毫秒 0.12 逻辑像素（=120px/秒）@ zoom 1。
  static const double _basePxPerMs = 0.12;
  static const double _minZoom = 0.25;
  static const double _maxZoom = 8.0;

  /// 放大波形区高度（逻辑像素）。
  static const double _waveHeight = 200.0;

  /// 调轴 clamp 上界（正负 600 秒），与 VideoPlayerController 一致；滑条范围与调轴行
  /// 同一条扩展规则（[subtitleDelaySliderRangeMs]）。
  static const int _clampMs = kSubtitleDelayClampMs;

  /// TODO-1244：波形下方 cue 文本条**单 lane 时**的高度（逻辑像素）。BUG-1729 起条带
  /// 高度随实际 lane 数伸缩：1 lane 保持此值观感不变，多 lane 每行 [_multiLaneHeight]。
  static const double _stripHeight = 56.0;

  /// BUG-1729：文本条 lane 数封顶。时间重叠（.ass 同屏双行/注音）或像素假重叠（低缩放
  /// 下 [_minChipWidth] 撑宽）的 cue 竖排分行；超出封顶的挤进最后一行（接受叠画，病态
  /// ASS 特效行不把条带撑爆）。
  static const int _maxCueLanes = 3;

  /// BUG-1729：多 lane 时的每行高度（逻辑像素）。矮于单 lane 行，chip 文本随之降为一行。
  static const double _multiLaneHeight = 38.0;

  /// 文本条里每个 cue 片段的最小宽度（逻辑像素）：短句在时间轴上占位很窄，给个下限
  /// 保证文字/播放按钮可点、可读。
  static const double _minChipWidth = 48.0;

  /// 视口外裁剪余量（逻辑像素）：只为落在「可见范围 ± 该余量」内的 cue 建文本片段，
  /// 把上墙 widget 数从「窗内全部 cue」压到「可见的几十个」——密集字幕滚动/拖延迟不卡。
  static const double _cullMarginPx = 400.0;

  /// 降采样波形桶缓存：桶数只随缩放/视口宽变化，不随滚动/延迟变化。按目标桶数 memo，
  /// 避免每次滚动 setState 都对整条包络重算降采样（[FfcEnergyEnvelope.downsample] 是 O(n)）。
  int _cachedBucketCount = -1;
  List<double> _cachedBuckets = const <double>[];

  /// [_bucketsFor] 用的线性振幅包络（原生内存，随 State 释放）与它对应的 dB 源。
  FfcEnergyEnvelope? _envelope;
  List<double>? _envelopeSource;

  /// 播放条平滑刷新（根因修复「播放条更新太慢」）：`VideoPlayerController` 只在字幕**换句**
  /// 时 `notifyListeners`（`_syncCueForPosition` 的 `changed` 判据），播放头/列表若只靠它重绘
  /// 就会在句中冻结数秒。本视图自驱一个 ~30fps 定时器读实时位置喂 [_livePositionMs]，播放头
  /// 与字幕列表高亮走它——与整页节流的通知解耦，句中也平滑推进。仅 [currentPositionMs] 非空
  /// 时启动；位置无变化不写 notifier（暂停/静止时零重建）。
  Timer? _positionTicker;
  final ValueNotifier<int> _livePositionMs = ValueNotifier<int>(-1);

  /// 字幕列表滚动控制器（随播放自动滚到当前句）。
  final ScrollController _listController = ScrollController();

  /// 上次跟随到的当前句下标（仅在当前句变化时滚一次，避免每帧抖动）。波形时间轴与
  /// 字幕列表**共用**这一个记号——两者由同一个 [_followPlayhead] 驱动，绝不各滚各的。
  int _lastAutoScrollIndex = -1;

  /// 波形时间轴「播放头跟随」的视口安全边距（逻辑像素）：播放头离视口边缘不足这么多
  /// 就把它重新居中。留边距而非每句都居中，避免播放中把用户的手动平移反复拽回。
  static const double _playheadFollowMarginPx = 96.0;

  /// 字幕列表最小行高（逻辑像素，实际行高随 textScaler 放宽，见 [_listItemExtentFor]）。
  static const double _minListItemExtent = 54.0;

  /// 最近一次 build 算出的字幕列表行高，供自动滚动居中对齐同源复用。
  double _currentListItemExtent = _minListItemExtent;

  double _listItemExtentFor(BuildContext context) {
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final TextStyle? body = Theme.of(context).textTheme.bodyMedium;
    final double bodyFontSize = body?.fontSize ?? 14.0;
    final double bodyLineHeight = scaler.scale(bodyFontSize) * 1.25;
    final double tsFontSize = context.fushiType.labelSmall.fontSize ?? 11.0;
    final double tsLineHeight = scaler.scale(tsFontSize) * 1.3;
    final double content = math.max(
      bodyLineHeight * 2,
      math.max(tsLineHeight, 24.0),
    );
    return math.max(_minListItemExtent, (content + 14.0).ceilToDouble());
  }

  double _timestampColumnWidthFor(BuildContext context, List<AudioCue> cues) {
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final TextStyle style = context.fushiType.labelSmall.tabular;
    int maxStartMs = 0;
    for (final int i in _displayCueIndices) {
      if (cues[i].startMs > maxStartMs) maxStartMs = cues[i].startMs;
    }
    final String sample = maxStartMs >= 3600 * 1000
        ? _formatTime(maxStartMs)
        : '00:00.00';
    final TextPainter painter = TextPainter(
      text: TextSpan(text: sample, style: style),
      textDirection: Directionality.of(context),
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final double width = painter.width;
    painter.dispose();
    return math.max(52.0, (width + 4.0).ceilToDouble());
  }

  /// 字幕列表可视区高度（逻辑像素）。
  static const double _cueListHeight = 240.0;

  /// 字幕列表展示行：只收有文本的 cue（与波形文本条一致，空文本句不入列表）。cue 不可变、
  /// 弹窗生命周期内固定，故 initState 一次算好。每项保留在 [SubtitleWaveformZoomView.cues]
  /// 里的原始下标，用于与 [_currentCueIndex] 的高亮下标对齐 + 自动滚动定位。
  final List<int> _displayCueIndices = <int>[];

  /// 原始 cue 下标 -> 列表行位置（自动滚动把当前句滚到居中时用）。
  final Map<int, int> _origToDisplayRow = <int, int>{};

  /// 波形时间窗上界（毫秒）= 片长全程（不是自动对轴的探测上界）。
  int get _windowEndMs => widget.segments.durationMs;

  /// 本帧末是否已排了一次「按视口请求段」（去重，见 [_scheduleEnsureVisibleSegments]）。
  bool _ensureSegmentsScheduled = false;

  @override
  void initState() {
    super.initState();
    listenTo(widget.segments, _onSegmentsChanged, slot: #segments);
    // 横向滚动时重建：文本条按新视口裁剪出可见 cue 片段（[_cullMarginPx] 余量）。
    _scrollController.addListener(_onScroll);
    // 字幕列表展示行（过滤空文本）：cue 弹窗内不变，一次算好。
    for (int i = 0; i < widget.cues.length; i++) {
      if (widget.cues[i].text.trim().isEmpty) continue;
      _origToDisplayRow[i] = _displayCueIndices.length;
      _displayCueIndices.add(i);
    }
    // 自驱播放头刷新：仅在能读到播放位置时启动。
    if (widget.currentPositionMs != null) {
      _livePositionMs.value = widget.currentPositionMs!.call();
      _positionTicker = ownTimer(
        Timer.periodic(
          const Duration(milliseconds: 33),
          (_) => _onPositionTick(),
        ),
      );
      // 打开即把**两个视图**锚到播放头（BUG-1486）：滚动控制器要等首帧布局完才有
      // clients，故落在 postFrame。开场不做动画（一步到位，别让用户看着列表/波形滑过去）。
      schedulePostFrame((Duration _) {
        if (!mounted) return;
        _anchorToPlayhead(animate: false);
      });
    }
  }

  @override
  void didUpdateWidget(SubtitleWaveformZoomView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.segments, widget.segments)) {
      listenTo(widget.segments, _onSegmentsChanged, slot: #segments);
    }
  }

  void _onScroll() {
    if (mounted) setState(() {});
  }

  /// 段状态变化（开始抽 / 抽完）：重建以换上新拼的包络与加载遮罩。
  void _onSegmentsChanged() {
    if (mounted) setState(() {});
  }

  /// 每次 build 后（滚动 / 缩放 / 改宽 / 段抽完都会重建）在帧末按当前视口请求段。放帧末
  /// 而非 build 内：请求会通知监听者，build 期间不能改别的状态；且此时滚动位置已是本帧
  /// 布局后的真值。同一帧只排一次。
  void _scheduleEnsureVisibleSegments() {
    if (_ensureSegmentsScheduled) return;
    _ensureSegmentsScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      _ensureSegmentsScheduled = false;
      if (!mounted) return;
      _ensureVisibleSegments();
    });
  }

  /// 把视口（左右各再放半个视口宽的预取余量）换算成时间区间交给
  /// [SubtitleWaveformSegments.ensureRange]：视口里的段先抽，移出视口的排队请求撤销。
  void _ensureVisibleSegments() {
    final int windowEndMs = _windowEndMs;
    if (windowEndMs <= 0 || !_scrollController.hasClients) return;
    final ScrollPosition pos = _scrollController.position;
    if (!pos.hasContentDimensions || !pos.hasViewportDimension) return;
    final ({int startMs, int endMs}) range = waveformViewportRangeMs(
      scrollOffset: pos.pixels,
      viewportWidth: pos.viewportDimension,
      contentWidth: pos.viewportDimension + pos.maxScrollExtent,
      windowEndMs: windowEndMs,
    );
    widget.segments.ensureRange(range.startMs, range.endMs);
  }

  /// 30fps tick：读实时位置，仅在变化时写 [_livePositionMs]（驱动播放头+列表高亮重绘），
  /// 并按需把列表自动滚到当前句。
  void _onPositionTick() {
    final int Function()? read = widget.currentPositionMs;
    if (read == null) return;
    final int posMs = read();
    if (posMs == _livePositionMs.value) return;
    _livePositionMs.value = posMs;
    _followPlayhead(posMs);
  }

  /// 当前句下标（按有效时间 = 位置 - 当前预览延迟，落在 cue [startMs,endMs] 内）。
  /// 二分找「起点 <= 有效时间」的最后一句，再校验未越过其终点；gap 内返回 -1。
  int _currentCueIndex(int posMs) {
    final List<AudioCue> cues = widget.cues;
    if (cues.isEmpty || posMs < 0) return -1;
    final int effectiveMs = posMs - (_dragMs ?? _delayMs);
    int lo = 0;
    int hi = cues.length - 1;
    int ans = -1;
    while (lo <= hi) {
      final int mid = (lo + hi) >> 1;
      if (cues[mid].startMs <= effectiveMs) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (ans >= 0 && effectiveMs <= cues[ans].endMs) return ans;
    return -1;
  }

  /// 播放中当前句变化时，把**波形时间轴与字幕列表一起**锚到当前句（BUG-1486）。
  ///
  /// 这两块显示的是同一份 cue 的两个视图（上：铺在时间轴上的字幕条；下：竖排字幕列表），
  /// 用户拿它们互相对照「这段波形是哪句话」。历史上只有列表跟随播放头、波形横向滚动从不
  /// 跟随（开场恒在 offset 0），于是播了几分钟后**上面显示片头几句、下面高亮当前句**，
  /// 上下字幕对不上（用户报「波形对轴上下的字幕不同」）。跟随现在只此一个入口、共用
  /// [_lastAutoScrollIndex] 一个记号，两个视图不可能再各锚各的。
  ///
  /// 用户暂停 / 手动浏览时不抢滚动（判据与历史一致）；播放中波形也只在播放头接近视口边缘
  /// （[_playheadFollowMarginPx]）时才重新居中，手动平移的小偏移不会被反复拽回。
  void _followPlayhead(int posMs) {
    if (!(widget.isPlaying?.call() ?? false)) return;
    final int idx = _currentCueIndex(posMs);
    if (idx < 0 || idx == _lastAutoScrollIndex) return;
    _lastAutoScrollIndex = idx;
    _scrollCueListToCue(idx, animate: true);
    _scrollWaveformToPlayhead(
      posMs,
      animate: true,
      keepVisibleMarginPx: _playheadFollowMarginPx,
    );
  }

  /// 打开弹窗时把两个视图一次锚到播放头（BUG-1486）：波形滚到播放头居中、列表滚到当前句
  /// 居中。跟随（[_followPlayhead]）只在播放中生效，暂停打开时若不锚这一次，上下就都停在
  /// 片头、离用户真正要对的那句十万八千里。
  void _anchorToPlayhead({required bool animate}) {
    final int Function()? read = widget.currentPositionMs;
    if (read == null) return;
    final int posMs = read();
    if (posMs < 0) return;
    // 边距取无穷 => 安全区为空 => 无条件把播放头居中（「跳到播放头」按钮的历史语义，
    // 开场锚定同款：不做「够近就不动」的判断）。
    _scrollWaveformToPlayhead(
      posMs,
      animate: animate,
      keepVisibleMarginPx: double.infinity,
    );
    final int idx = _currentCueIndex(posMs);
    if (idx < 0) return;
    _lastAutoScrollIndex = idx;
    _scrollCueListToCue(idx, animate: animate);
  }

  /// 把字幕列表滚到第 [cueIndex] 句（原始 cue 下标）所在行居中。空文本句不在列表里
  /// （[_origToDisplayRow] 无该键）时不滚。
  void _scrollCueListToCue(int cueIndex, {required bool animate}) {
    final int? row = _origToDisplayRow[cueIndex];
    if (row == null || !_listController.hasClients) return;
    final double target =
        (row * _currentListItemExtent -
                _cueListHeight / 2 +
                _currentListItemExtent / 2)
            .clamp(0.0, _listController.position.maxScrollExtent);
    if (!animate) {
      _listController.jumpTo(target);
      return;
    }
    _listController.animateTo(
      target,
      duration: fushiMotionDuration(context, FushiMotion.medium),
      curve: FushiSpringCurve.effects,
    );
  }

  /// 把波形时间轴横向滚到播放头（[posMs]）。是否真滚由纯函数 [waveformFollowOffset] 判：
  /// 播放头已在视口安全区（[keepVisibleMarginPx] 边距）内就不动。内容宽 / 视口宽从
  /// [ScrollPosition] 取真值（不在 build 里碰 `context.size`）。
  void _scrollWaveformToPlayhead(
    int posMs, {
    required bool animate,
    required double keepVisibleMarginPx,
  }) {
    if (posMs < 0 || !_scrollController.hasClients) return;
    final ScrollPosition pos = _scrollController.position;
    final double viewWidth = pos.viewportDimension;
    final double contentWidth = viewWidth + pos.maxScrollExtent;
    final double x = timeToX(
      timeMs: posMs,
      windowStartMs: 0,
      windowEndMs: _windowEndMs,
      width: contentWidth,
    );
    final double? target = waveformFollowOffset(
      playheadX: x,
      viewportWidth: viewWidth,
      maxScrollExtent: pos.maxScrollExtent,
      currentOffset: pos.pixels,
      keepVisibleMarginPx: keepVisibleMarginPx,
    );
    if (target == null) return;
    if (!animate) {
      _scrollController.jumpTo(target);
      return;
    }
    _scrollController.animateTo(
      target,
      duration: fushiMotionDuration(context, FushiMotion.medium),
      curve: FushiSpringCurve.effects,
    );
  }

  /// 毫秒 -> `m:ss` / `h:mm:ss` 时间标签。
  String _formatTime(int ms) =>
      FushiTimeFormat.clock(Duration(milliseconds: ms < 0 ? 0 : ms));

  /// cue 边界（start/end 混合，未加延迟）。painter 内部叠加延迟画竖线。
  List<int> get _cueBoundariesMs {
    final List<int> out = <int>[];
    for (final AudioCue cue in widget.cues) {
      out.add(cue.startMs);
      out.add(cue.endMs);
    }
    return out;
  }

  /// 按目标桶数 memo 的降采样波形桶（见 [_cachedBucketCount]）。包络换了（按引用判）就
  /// 重建 [_envelope]、作废桶缓存；dB → 振幅只在重建时算一遍，改宽度只重跑降采样。
  List<double> _bucketsFor(int targetBuckets) {
    final List<double> raw = widget.segments.stitchedDb;
    FfcEnergyEnvelope? envelope = _envelope;
    if (envelope == null || !identical(raw, _envelopeSource)) {
      _envelopeSource = raw;
      _envelope = envelope = FfcEnergyEnvelope.fromDb(raw);
      _cachedBucketCount = -1;
    }
    if (targetBuckets == _cachedBucketCount) return _cachedBuckets;
    _cachedBucketCount = targetBuckets;
    // 未抽段是静音填充：上限分位按已抽比例换算，保证上限恒取已抽段内的第 99 分位
    // （否则只抽一两段时响段大面积削顶、每抽完一段增益跳变）。拼接包络只在段抽完时
    // 换引用，已抽比例随之变化，上面的引用判据已作废桶缓存。
    _cachedBuckets = envelope.downsample(
      targetBuckets,
      percentile: waveformCeilingPercentile(widget.segments.loadedFraction),
    );
    return _cachedBuckets;
  }

  @override
  void dispose() {
    releaseResources();
    _delayInput.dispose();
    _positionTicker?.cancel();
    _positionTicker = null;
    _livePositionMs.dispose();
    _listController.dispose();
    _scrollController.removeListener(_onScroll);
    _delayController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// 调轴权威提交：clamp -> 本地 setState -> 可选回写输入框 -> 回调写回上方 `_delayMs`。
  Future<void> _commit(int next, {bool syncField = true}) async {
    final int clamped = next.clamp(-_clampMs, _clampMs);
    // 权威提交（滑条 / 步进 / 回车回写文本的路径）取消待触发的键入去抖，免得陈旧键入值
    // 迟到覆盖刚设的值（BUG-918）。
    if (syncField) _delayInput.cancelPending();
    if (mounted) {
      setState(() {
        _delayMs = clamped;
        _autoAlignLowConfidence = false;
      });
    }
    if (syncField && _delayController.text != '$clamped') {
      _delayController.text = '$clamped';
    }
    await widget.onCommitDelay?.call(clamped);
  }

  /// TODO-1316：波形对轴视图内的一键自动对轴。调上方权威的
  /// [SubtitleWaveformZoomView.onAutoAlign]（= 页面 `_autoAlignSubtitle`：抽音频能量与字幕 cue
  /// 互相关求整体平移并写穿延迟，返回本次实际 offset；低置信 / 无数据返回 null）。拿到非 null
  /// offset 就 [_commit] 同步本地 [_delayMs] + 输入框 + 波形 cue 线（与手动调轴 / 顶部自动对轴
  /// 同源、零第二套状态）；返回 null 时置 [_autoAlignLowConfidence] 在按钮下方给不可信提示。
  /// 执行期 [_autoAligning] 切 spinner 防重入。
  Future<void> _runAutoAlign() async {
    final Future<int?> Function()? cb = widget.onAutoAlign;
    if (cb == null || _autoAligning) return;
    setState(() {
      _autoAligning = true;
      _autoAlignLowConfidence = false;
    });
    try {
      final int? alignedOffsetMs = await cb();
      if (!mounted) return;
      if (alignedOffsetMs != null) {
        await _commit(alignedOffsetMs);
      } else {
        setState(() => _autoAlignLowConfidence = true);
      }
    } finally {
      if (mounted) setState(() => _autoAligning = false);
    }
  }

  /// 「上一句 / 下一句字幕对齐到当前播放时间」（asbplayer 式绝对偏移，与键盘
  /// Ctrl+Shift+←/→ 同一执行体）。页面侧回调完成决策与写穿，这里只把回传的新延迟经
  /// [_commit] 同步进本地 [_delayMs] + 输入框 + 波形 cue 线（与自动对轴同款契约）。
  /// 返回 null（已是首末句 / 位置未就绪）时保持原值不动，也不置低置信提示——那是自动
  /// 对轴的置信度语义，与本动作无关。
  Future<void> _snapDelayToCue({required bool next}) async {
    final int? Function({required bool next})? cb = widget.onSnapDelayToCue;
    if (cb == null) return;
    final int? newDelayMs = cb(next: next);
    if (newDelayMs == null || !mounted) return;
    await _commit(newDelayMs);
  }

  void _zoomBy(double factor) {
    setState(() {
      _zoom = (_zoom * factor).clamp(_minZoom, _maxZoom);
    });
  }

  /// 「跳到播放头」按钮：把**两个视图**一起移到播放头（与开场锚定、播放中跟随同一入口，
  /// 上下永远同源）。播放头未知时 no-op。
  void _jumpToPlayhead() => _anchorToPlayhead(animate: true);

  @override
  Widget build(BuildContext context) {
    // 放大视图压在播放画面上（经根 Navigator 弹出，拿不到侧板的主题）：与设置侧板
    // 同一份播放器面板中性主题（M3E 中性深色 + app 主色强调；Apple / 墨水屏原样）。
    return VideoM3ePanelTheme(child: Builder(builder: _buildThemed));
  }

  Widget _buildThemed(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = _alignPanelScheme(context, theme.colorScheme);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double gap = tokens.spacing.gap;

    final Widget frame = FushiDialogFrame(
      maxWidth: 980,
      maxHeightFactor: 0.9,
      scrollable: true,
      padding: EdgeInsets.all(tokens.spacing.page),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildHeader(theme, cs),
          SizedBox(height: gap),
          _buildLegend(theme, cs),
          SizedBox(height: gap / 2),
          Text(
            t.video_subtitle_waveform_scroll_hint,
            style: context.fushiType.bodySmall.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
          SizedBox(height: gap),
          _buildScrollableWaveform(cs),
          SizedBox(height: gap / 2),
          _buildViewControls(cs),
          if (_displayCueIndices.isNotEmpty) ...<Widget>[
            SizedBox(height: gap),
            _buildCueList(theme, cs),
          ],
          if (widget.onCommitDelay != null) ...<Widget>[
            FushiDividerControl(height: gap * 2, color: cs.outlineVariant),
            _buildDelayControls(theme, cs, tokens),
          ],
        ],
      ),
    );

    // 弹窗夺焦后视频页那套 media_kit 快捷键收不到按键；这里用同一份 registry map 在弹窗内
    // 重挂一层（自动聚焦保证按键有落点、可冒泡到 CallbackShortcuts），空格暂停 / 方向键
    // seek / `,``.` 帧步进等照常生效。焦点落在数值输入框时文本键被其消费、不误触。
    final Map<ShortcutActivator, VoidCallback>? shortcuts =
        widget.keyboardShortcuts;
    if (shortcuts == null || shortcuts.isEmpty) return frame;
    return CallbackShortcuts(
      bindings: shortcuts,
      child: Focus(autofocus: true, child: frame),
    );
  }

  Widget _buildHeader(ThemeData theme, ColorScheme cs) {
    final String label = '${_delayMs >= 0 ? '+' : ''}$_delayMs ms';
    return Row(
      children: <Widget>[
        FushiIcon(FushiIcons.audio, color: cs.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            t.video_subtitle_waveform_open,
            // State.context 在面板中性主题之外：前景色显式取面板配色。
            style: context.fushiType.titleLargeEmphasized.copyWith(
              color: cs.onSurface,
            ),
          ),
        ),
        _delayPill(cs, label: label, active: _delayMs != 0),
        const SizedBox(width: 4),
        FushiIconButtonControl(
          icon: const FushiIcon(FushiIcons.close),
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ],
    );
  }

  /// 图例：三层颜色对应「响度包络 / 字幕边界 / 播放头」。
  Widget _buildLegend(ThemeData theme, ColorScheme cs) {
    Widget item(Color color, String text, {bool line = false}) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: line ? 3 : 12,
            height: 12,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(line ? 1 : 2),
            ),
          ),
          const SizedBox(width: 6),
          Text(text, style: theme.textTheme.bodySmall),
        ],
      );
    }

    return Wrap(
      spacing: 16,
      runSpacing: 6,
      children: <Widget>[
        item(
          cs.primary.withValues(alpha: 0.55),
          t.video_subtitle_waveform_legend_energy,
        ),
        item(cs.secondary, t.video_subtitle_waveform_legend_cue, line: true),
        item(
          cs.tertiary,
          t.video_subtitle_waveform_legend_playhead,
          line: true,
        ),
      ],
    );
  }

  /// 可横向滚动的放大波形 + 下方 cue 文本条（横向拖动 = 平移查看时间轴；不改延迟）。
  ///
  /// TODO-1244：波形下方挂一条与波形同一个横向滚动的 cue 文本条——每句字幕按其时间位置
  /// 铺在时间轴上显示句文本 + 逐句播放按钮，点句试听核对「这段波形是哪句话」。文本条与
  /// 波形放在同一 [SingleChildScrollView] 里，一次横向滚动带动两者对齐。
  Widget _buildScrollableWaveform(ColorScheme cs) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final ThemeData theme = Theme.of(context);
        final double viewWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 600.0;
        final double naturalWidth = _windowEndMs * _basePxPerMs * _zoom;
        // 内容至少铺满视图宽（短片不留大片空白），否则按时间密度展开可滚动。
        final double contentWidth = naturalWidth < viewWidth
            ? viewWidth
            : naturalWidth;
        final int targetBuckets = (contentWidth / _barSlotPx).floor().clamp(
          1,
          400000,
        );
        final List<double> buckets = _bucketsFor(targetBuckets);
        final List<int> boundaries = _cueBoundariesMs;
        // 视口滚到哪段抽哪段（帧末按真实滚动位置请求，见方法文档）。
        _scheduleEnsureVisibleSegments();

        SubtitleWaveformPainter buildPainter(int positionMs) {
          return SubtitleWaveformPainter(
            buckets: buckets,
            windowStartMs: 0,
            windowEndMs: _windowEndMs,
            cueBoundariesMs: boundaries,
            previewDelayMs: _dragMs ?? _delayMs,
            currentPositionMs: positionMs,
            waveColor: cs.primary.withValues(alpha: 0.55),
            cueLineColor: cs.secondary,
            playheadColor: cs.tertiary,
            centerLineColor: cs.outlineVariant,
          );
        }

        // 播放头走自驱 [_livePositionMs]（30fps），不再依赖被换句节流的整页通知——句中也
        // 平滑推进（修「播放条更新太慢」）。无 [currentPositionMs] 时不画播放头。
        final Widget painted = widget.currentPositionMs != null
            ? ValueListenableBuilder<int>(
                valueListenable: _livePositionMs,
                builder: (BuildContext _, int posMs, __) => CustomPaint(
                  size: Size(contentWidth, _waveHeight),
                  painter: buildPainter(posMs),
                ),
              )
            : CustomPaint(
                size: Size(contentWidth, _waveHeight),
                painter: buildPainter(-1),
              );

        // BUG-1729：先对**整条时间轴**的 cue 做贪心 lane 分配（纯函数
        // [layoutCueStripChips]）再渲染——lane 表覆盖全部 cue、与滚动位置无关，横向
        // 滚动/播放头跟随绝不让同一句跳行；视口裁剪只发生在建 widget 时。条带高度
        // 随实际 lane 数伸缩，外框跟随。
        final List<CueStripSlot?> cueSlots = layoutCueStripChips(
          cues: widget.cues,
          delayMs: _dragMs ?? _delayMs,
          windowEndMs: _windowEndMs,
          contentWidth: contentWidth,
          minChipWidth: _minChipWidth,
          maxLanes: _maxCueLanes,
        );
        int laneCount = 1;
        for (final CueStripSlot? slot in cueSlots) {
          if (slot != null && slot.lane >= laneCount) laneCount = slot.lane + 1;
        }
        final double laneHeight = laneCount <= 1
            ? _stripHeight
            : _multiLaneHeight;
        final double stripHeight = laneCount * laneHeight;

        final Widget strip = _buildCueStrip(
          theme: theme,
          cs: cs,
          delayMs: _dragMs ?? _delayMs,
          contentWidth: contentWidth,
          viewportWidth: viewWidth,
          slots: cueSlots,
          laneHeight: laneHeight,
          stripHeight: stripHeight,
        );

        return Container(
          height: _waveHeight + stripHeight,
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
            borderRadius: FushiM3eShape.smallRadius,
          ),
          clipBehavior: Clip.antiAlias,
          // 滚轮左右滚（用户实报「这里应该支持滚轮滚动左右」）：横向 Scrollable 只
          // 取 scrollDelta.dx，物理滚轮发的是 (0, dy)，裸滚轮本来毫无反应。根因与
          // 修法见 [WheelToHorizontalScroll]。本区尤其需要它——见下方为何不放开鼠标
          // 拖动滚动。
          child: WheelToHorizontalScroll(
            controller: _scrollController,
            child: FushiScrollbar(
              key: const ValueKey<String>('subtitle-waveform-hscroll'),
              controller: _scrollController,
              thumbVisibility: true,
              // 刻意**不**包 HorizontalDragScrollable（其它横向滚动区都包了，放开
              // 鼠标拖动滚动）：本区内的 cue strip 自带 onHorizontalDrag「拖字幕块
              // 调延迟」，而 GestureDetector 的横拖不受 ScrollBehavior.dragDevices
              // 约束——现在鼠标拖字幕块有效、拖空白无反应。放开滚动拖动会让两个
              // HorizontalDragGestureRecognizer 进同一个手势竞技场，赌内层胜出去换
              // 一点点便利，不值得（本区有常驻滚动条 + 滚轮可平移）。
              child: SingleChildScrollView(
                controller: _scrollController,
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: contentWidth,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SizedBox(
                        width: contentWidth,
                        height: _waveHeight,
                        // 点击波形把播放头 seek 到该 x 对应的时间（横向拖动仍归滚动，
                        // tap≠drag 不冲突）。x/contentWidth 映射回 [0, windowEndMs]。
                        child: widget.onSeek == null
                            ? _withSegmentLoadingOverlays(
                                context,
                                painted,
                                contentWidth: contentWidth,
                                viewportWidth: viewWidth,
                              )
                            : GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTapUp: (TapUpDetails details) {
                                  if (contentWidth <= 0 || _windowEndMs <= 0) {
                                    return;
                                  }
                                  final double x = details.localPosition.dx
                                      .clamp(0.0, contentWidth);
                                  final int ms =
                                      (x / contentWidth * _windowEndMs).round();
                                  widget.onSeek!.call(ms < 0 ? 0 : ms);
                                },
                                child: _withSegmentLoadingOverlays(
                                  context,
                                  painted,
                                  contentWidth: contentWidth,
                                  viewportWidth: viewWidth,
                                ),
                              ),
                      ),
                      strip,
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 在波形上给「正在抽 / 排队中」的段盖一层骨架闪光 + 「正在加载波形」字样（新 UI 状态
  /// 带动效：闪光是 [FushiSkeletonShimmer] 的有界扫光，抽完经 [AnimatedSwitcher] 淡出）。
  /// 遮罩只画在该段与「视口 ± [_cullMarginPx]」的交集上——一段在高缩放下可宽达十万像素，
  /// 字样要落在用户看得到的那截里。不拦截点击（点击 seek 照常）。[themed] 取面板中性主题
  /// 之内的 context（State.context 在主题之外）。
  Widget _withSegmentLoadingOverlays(
    BuildContext themed,
    Widget painted, {
    required double contentWidth,
    required double viewportWidth,
  }) {
    final SubtitleWaveformSegments segments = widget.segments;
    final int windowEndMs = _windowEndMs;
    if (windowEndMs <= 0 || contentWidth <= 0) return painted;
    final double viewLeft = _scrollController.hasClients
        ? _scrollController.offset
        : 0.0;
    final double visibleLeft = viewLeft - _cullMarginPx;
    final double visibleRight = viewLeft + viewportWidth + _cullMarginPx;
    final Duration fade = fushiMotionDuration(themed, FushiMotion.short);
    final ColorScheme cs = _alignPanelScheme(
      themed,
      Theme.of(themed).colorScheme,
    );
    final Color veil = fushiSkeletonColor(themed).withValues(alpha: 0.6);
    final TextStyle labelStyle = themed.fushiType.bodySmall.copyWith(
      color: cs.onSurfaceVariant,
    );
    final List<Widget> overlays = <Widget>[];
    for (int i = 0; i < segments.segmentCount; i++) {
      final WaveformSegmentRange range = segments.rangeOf(i);
      final double segLeft = range.startMs / windowEndMs * contentWidth;
      final double segRight = range.endMs / windowEndMs * contentWidth;
      final double rawLeft = segLeft > visibleLeft ? segLeft : visibleLeft;
      final double left = rawLeft < 0 ? 0 : rawLeft;
      final double right = segRight < visibleRight ? segRight : visibleRight;
      if (right <= left) continue;
      final bool loading = segments.stateOf(i) == WaveformSegmentState.loading;
      overlays.add(
        Positioned(
          key: ValueKey<String>('subtitle-waveform-segment-overlay-$i'),
          left: left,
          width: right - left,
          top: 0,
          bottom: 0,
          child: IgnorePointer(
            child: AnimatedSwitcher(
              duration: fade,
              child: loading
                  ? FushiSkeletonShimmer(
                      key: ValueKey<String>(
                        'subtitle-waveform-segment-loading-$i',
                      ),
                      child: ColoredBox(
                        color: veil,
                        child: Center(
                          child: Text(
                            t.video_subtitle_waveform_segment_loading,
                            style: labelStyle,
                          ),
                        ),
                      ),
                    )
                  : const SizedBox.expand(),
            ),
          ),
        ),
      );
    }
    if (overlays.isEmpty) return painted;
    return Stack(children: <Widget>[painted, ...overlays]);
  }

  /// TODO-1244：波形下方的 cue 文本条。每句按时间位置（[AudioCue.startMs]/[endMs] 叠加
  /// [delayMs]）铺在时间轴上，宽度 = 该句时长像素（下限 [_minChipWidth]）。
  ///
  /// BUG-1729：时间重叠（.ass 同屏双行/注音）或像素假重叠的 cue 按 [slots] 里的贪心
  /// lane 竖排分行（与主播放器 overlay「重叠 cue 都要显示、竖排堆叠」的产品行为一致，
  /// TODO-1312），不再叠画。视口外裁剪（[_cullMarginPx] 余量）把上墙片段压到可见的
  /// 几十个，密集字幕滚动/拖延迟不卡——lane 已按整条时间轴分好，裁剪不影响行位。
  Widget _buildCueStrip({
    required ThemeData theme,
    required ColorScheme cs,
    required int delayMs,
    required double contentWidth,
    required double viewportWidth,
    required List<CueStripSlot?> slots,
    required double laneHeight,
    required double stripHeight,
  }) {
    final double viewLeft = _scrollController.hasClients
        ? _scrollController.offset
        : 0.0;
    final double viewRight = viewLeft + viewportWidth;
    // 矮行（多 lane）里两行文本放不下，降为一行。
    final int chipMaxLines = laneHeight >= _stripHeight ? 2 : 1;
    final List<Widget> chips = <Widget>[];
    for (int i = 0; i < widget.cues.length; i++) {
      final CueStripSlot? slot = slots[i];
      if (slot == null) continue;
      final double right = slot.left + slot.width;
      // 视口裁剪：只为可见范围 ± 余量内的 cue 建片段（密集字幕不上墙全部）。
      if (right < viewLeft - _cullMarginPx ||
          slot.left > viewRight + _cullMarginPx) {
        continue;
      }
      chips.add(
        Positioned(
          left: slot.left,
          top: slot.lane * laneHeight,
          height: laneHeight,
          width: slot.width,
          child: _buildCueChip(
            theme,
            cs,
            widget.cues[i],
            widget.cues[i].text.trim(),
            delayMs,
            maxLines: chipMaxLines,
          ),
        ),
      );
    }
    final Widget stripBody = SizedBox(
      width: contentWidth,
      height: stripHeight,
      child: Stack(clipBehavior: Clip.hardEdge, children: chips),
    );
    // 直接在波形上横拖底部字幕条对轴（用户反馈：不想滚到底用 +/-）：横向拖 = 平移整体
    // 延迟，波形上的 cue 线 / 字幕块 / 下方字幕列表高亮随之实时移动，松手 [_commit] 落盘并
    // 实时生效——与「拖上方波形区 = 平移查看时间轴」物理分离（不同 widget、不同拖动手势），
    // 永不冲突。只在可调轴（[SubtitleWaveformZoomView.onCommitDelay] 非空）且时间窗有效时挂。
    if (widget.onCommitDelay == null ||
        _windowEndMs <= 0 ||
        contentWidth <= 0) {
      return stripBody;
    }
    // 像素↔毫秒：整条时间轴 windowEndMs 铺在 contentWidth 上，1 逻辑像素 = 该毫秒数。
    final double msPerPx = _windowEndMs / contentWidth;
    return MouseRegion(
      cursor: SystemMouseCursors.grab,
      child: GestureDetector(
        key: const ValueKey<String>('subtitle-waveform-cue-strip'),
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (DragStartDetails _) {
          _cueDragMsPrecise = (_dragMs ?? _delayMs).toDouble();
          setState(() => _dragMs = _dragMs ?? _delayMs);
        },
        onHorizontalDragUpdate: (DragUpdateDetails details) {
          // 向右拖字幕块 → 字幕出现更晚（延迟增大）；块跟手移动。
          final double base = _cueDragMsPrecise ?? _delayMs.toDouble();
          final double next = base + details.delta.dx * msPerPx;
          _cueDragMsPrecise = next;
          setState(
            () => _dragMs = next.round().clamp(-_clampMs, _clampMs).toInt(),
          );
        },
        onHorizontalDragEnd: (DragEndDetails _) {
          final int? preview = _dragMs;
          _cueDragMsPrecise = null;
          if (preview == null) return;
          setState(() => _dragMs = null);
          _commit(preview);
        },
        child: stripBody,
      ),
    );
  }

  /// 单个 cue 文本片段：显示句文本 + 逐句播放按钮。整片可点 →
  /// [SubtitleWaveformZoomView.onPlayCue] 把播放器 seek 到该句（叠加当前预览延迟后的）
  /// 时间并播放，方便核对波形段=哪句话。
  Widget _buildCueChip(
    ThemeData theme,
    ColorScheme cs,
    AudioCue cue,
    String text,
    int delayMs, {
    required int maxLines,
  }) {
    final bool canPlay = widget.onPlayCue != null;
    final int rawSeekMs = cue.startMs + delayMs;
    final int seekMs = rawSeekMs < 0 ? 0 : rawSeekMs;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1.0, vertical: 3.0),
      child: Material(
        color: cs.secondaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: canPlay ? () => widget.onPlayCue!.call(seekMs) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 2.0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (canPlay)
                  Padding(
                    padding: const EdgeInsets.only(right: 2.0, top: 1.0),
                    child: FushiIcon(
                      FushiIcons.playCircle,
                      size: 16,
                      color: cs.primary,
                    ),
                  ),
                Expanded(
                  child: Text(
                    text,
                    maxLines: maxLines,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSecondaryContainer,
                      height: 1.15,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 视图控件行（播放/暂停 + 缩放 + 跳到播放头）：只改查看/播放态，不改延迟。
  Widget _buildViewControls(ColorScheme cs) {
    final bool canJump =
        widget.currentPositionMs != null && (widget.currentPositionMs!() >= 0);
    return Row(
      children: <Widget>[
        if (widget.onTogglePlayPause != null && widget.isPlaying != null)
          // 播放态翻转即时反映：监听 positionListenable（controller 在 stream.playing 翻转时
          // notifyListeners），无则退回自驱 [_livePositionMs]。
          AnimatedBuilder(
            animation: widget.positionListenable ?? _livePositionMs,
            builder: (BuildContext _, __) {
              final bool playing = widget.isPlaying!.call();
              return FushiIconButtonControl.filledTonal(
                icon: FushiIcon(playing ? FushiIcons.pause : FushiIcons.play),
                tooltip: playing
                    ? t.shortcut_action_video_pause
                    : t.shortcut_action_video_play,
                // 立即本地重建以翻转图标（不等 controller 的 stream.playing 异步回来）；
                // 外部空格暂停等仍靠上面的 positionListenable 通知刷新。
                onPressed: () async {
                  await widget.onTogglePlayPause!.call();
                  if (mounted) setState(() {});
                },
              );
            },
          ),
        // 手机竖屏（弹窗内容宽 ~300）放不下完整的「跳到播放头」文字：按钮占住剩余宽度、
        // 靠右，文字单行省略，而不是把整行撑出 RenderFlex 溢出。宽屏时与 Spacer 等价。
        if (canJump)
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: FushiTextButton.icon(
                onPressed: _jumpToPlayhead,
                icon: const FushiIcon(FushiIcons.myLocation, size: 18),
                label: Text(
                  t.video_subtitle_waveform_jump_playhead,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          )
        else
          const Spacer(),
        FushiIconButtonControl(
          icon: const FushiIcon(FushiIcons.zoomOut),
          tooltip: t.video_subtitle_waveform_zoom_out,
          onPressed: _zoom <= _minZoom ? null : () => _zoomBy(1 / 1.5),
        ),
        FushiIconButtonControl(
          icon: const FushiIcon(FushiIcons.zoomIn),
          tooltip: t.video_subtitle_waveform_zoom_in,
          onPressed: _zoom >= _maxZoom ? null : () => _zoomBy(1.5),
        ),
      ],
    );
  }

  /// 字幕列表：按时间顺序竖排全部 cue，每行=播放图标 + 时间戳 + 句文本。点击任意行把播放器
  /// seek 到该句（叠加当前预览延迟）并播放（[onPlayCue]），当前句高亮、播放中自动滚动跟随。
  /// 高亮/跟随走自驱 [_livePositionMs]（30fps），与播放头同源、句中平滑。
  Widget _buildCueList(ThemeData theme, ColorScheme cs) {
    final bool canPlay = widget.onPlayCue != null;
    final List<AudioCue> cues = widget.cues;
    return Column(
      key: const ValueKey<String>('subtitle-waveform-cue-list'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(bottom: 6.0),
          child: Row(
            children: <Widget>[
              FushiIcon(FushiIcons.subtitles, size: 18, color: cs.primary),
              const SizedBox(width: 6),
              Text(
                t.video_subtitle_waveform_cue_list,
                style: context.fushiType.titleSmallEmphasized.copyWith(
                  color: cs.onSurface,
                ),
              ),
            ],
          ),
        ),
        Container(
          height: _cueListHeight,
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
            borderRadius: FushiM3eShape.smallRadius,
          ),
          clipBehavior: Clip.antiAlias,
          child: Builder(
            // 行高 / 时间戳列宽随字号，与位置无关：不跟着每秒 30 次的位置推送重算。
            builder: (BuildContext context) {
              final double itemExtent = _listItemExtentFor(context);
              _currentListItemExtent = itemExtent;
              final double timestampWidth = _timestampColumnWidthFor(
                context,
                cues,
              );
              return FushiScrollbar(
                controller: _listController,
                child: ListView.builder(
                  controller: _listController,
                  itemExtent: itemExtent,
                  itemCount: _displayCueIndices.length,
                  itemBuilder: (BuildContext _, int row) {
                    final int i = _displayCueIndices[row];
                    final AudioCue cue = cues[i];
                    final String text = cue.text.trim();
                    final int rawSeekMs = cue.startMs + (_dragMs ?? _delayMs);
                    final int seekMs = rawSeekMs < 0 ? 0 : rawSeekMs;
                    // 位置每秒推 30 次，换句才有行要重画：按行订阅「是不是当前句」。
                    return FushiRowSelector<bool>(
                      changes: _livePositionMs,
                      select: () =>
                          i == _currentCueIndex(_livePositionMs.value),
                      builder: (BuildContext context, bool active) => Material(
                        // M3E：当前句是 secondaryContainer tonal 色块（不叠透明主色）。
                        color: active
                            ? cs.secondaryContainer
                            : Colors.transparent,
                        child: InkWell(
                          onTap: canPlay
                              ? () => widget.onPlayCue!.call(seekMs)
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10.0,
                              vertical: 6.0,
                            ),
                            child: Row(
                              children: <Widget>[
                                if (canPlay)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 8.0),
                                    child: FushiIcon(
                                      active
                                          ? FushiIcons.play
                                          : FushiIcons.playCircle,
                                      size: 18,
                                      color: active
                                          ? cs.onSecondaryContainer
                                          : cs.onSurfaceVariant,
                                    ),
                                  ),
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minWidth: timestampWidth,
                                  ),
                                  child: Text(
                                    _formatTime(cue.startMs),
                                    maxLines: 1,
                                    softWrap: false,
                                    style: context.fushiType.labelSmall.tabular
                                        .copyWith(
                                          color: active
                                              ? cs.onSecondaryContainer
                                              : cs.onSurfaceVariant,
                                        ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    text,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: active
                                          ? cs.onSecondaryContainer
                                          : cs.onSurface,
                                      height: 1.2,
                                      fontWeight: active
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// ± 步进钮：M3E tonal 圆钮（S 档 40dp），手柄 / 方向键可逐个聚焦。
  Widget _stepButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: FushiIconButtonControl.filledTonal(
        size: ButtonSizeVariant.small,
        tooltip: tooltip,
        icon: FushiIcon(icon),
        onPressed: onPressed,
      ),
    );
  }

  /// 延迟读数胶囊：等宽数字；[active]（非零）时换 secondaryContainer 色块，颜色
  /// 过渡走 effects 弹簧（墨水屏 / 减弱动态效果下瞬时）。
  Widget _delayPill(
    ColorScheme cs, {
    required String label,
    required bool active,
    double minWidth = 0,
  }) {
    final FushiSpringSpec spring = context.fushiMotion.effectsFast;
    return AnimatedContainer(
      duration: spring.duration,
      curve: spring.curve,
      constraints: BoxConstraints(
        minWidth: minWidth,
        maxWidth: 160,
        minHeight: 36,
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: active ? cs.secondaryContainer : cs.surfaceContainer,
        borderRadius: FushiM3eShape.cardRadius,
      ),
      child: Text(
        label,
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: context.fushiType.titleMediumEmphasized.tabular.copyWith(
          color: active ? cs.onSecondaryContainer : cs.onSurfaceVariant,
        ),
      ),
    );
  }

  /// 底部调轴控件条（自动对轴 / 滑条 / 步进 / 归零 / 数值输入）：写回上方权威 `_delayMs`。
  Widget _buildDelayControls(
    ThemeData theme,
    ColorScheme cs,
    FushiDesignTokens tokens,
  ) {
    final int shownMs = _dragMs ?? _delayMs;
    final String label = '${shownMs >= 0 ? '+' : ''}$shownMs ms';
    final int sliderRangeMs = subtitleDelaySliderRangeMs(_delayMs);
    final double sliderValue = shownMs
        .clamp(-sliderRangeMs, sliderRangeMs)
        .toDouble();
    final double gap = tokens.spacing.gap;

    // TODO-1316：波形对轴视图内的「自动对轴」按钮（复用上方权威 onAutoAlign 逻辑，不重写
    // 算法）。成功后 cue 线随 [_commit] 平移、顶部标签更新即在弹窗内可见反馈；低置信在按钮
    // 下方给文字提示。null = 无自动对轴回调（无字幕 / 无视频路径）时不显示。
    final Widget? autoAlignButton = widget.onAutoAlign == null
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              FushiFilledButton.tonalIcon(
                onPressed: _autoAligning ? null : _runAutoAlign,
                icon: _autoAligning
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: FushiCircularProgressIndicator(
                          strokeWidth: 2,
                          color: cs.onSecondaryContainer,
                        ),
                      )
                    : const FushiIcon(FushiIcons.ai, size: 18),
                label: Text(t.video_subtitle_auto_align),
              ),
              // 低置信提示：共享提示横幅（中性底 + 警告色图标）。
              if (_autoAlignLowConfidence)
                Padding(
                  padding: EdgeInsets.only(top: gap / 2),
                  child: FushiInlineNotice(
                    severity: FushiNoticeSeverity.warning,
                    message: t.video_subtitle_auto_align_low_confidence,
                  ),
                ),
              SizedBox(height: gap),
            ],
          );

    // M3E：±50 / ±1000ms tonal 圆钮夹一枚等宽数字读数胶囊（与快速设置调轴行同款）；
    // 「上/下一句对齐」另成一组，窄弹窗换行时两组各自整体换行。
    final Widget buttons = Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: gap,
      runSpacing: gap / 2,
      children: <Widget>[
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _stepButton(
                icon: FushiIcons.fastRewind,
                tooltip: '-1000ms',
                onPressed: () => _commit(_delayMs - 1000),
              ),
              _stepButton(
                icon: FushiIcons.chevronLeft,
                tooltip: '-50ms',
                onPressed: () => _commit(_delayMs - 50),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: FushiFocusable(
                  onTap: shownMs == 0 ? null : () => _commit(0),
                  child: _delayPill(
                    cs,
                    label: label,
                    active: shownMs != 0,
                    minWidth: 84,
                  ),
                ),
              ),
              _stepButton(
                icon: FushiIcons.chevronRight,
                tooltip: '+50ms',
                onPressed: () => _commit(_delayMs + 50),
              ),
              _stepButton(
                icon: FushiIcons.fastForward,
                tooltip: '+1000ms',
                onPressed: () => _commit(_delayMs + 1000),
              ),
            ],
          ),
        ),
        // 「上/下一句对齐到当前时间」：与快速设置面板调轴行同一对按钮、同一执行体。
        // 在放大视图里尤其顺手——播放头就在波形上，点完立刻能看到 cue 线跳到位。
        if (widget.onSnapDelayToCue != null)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FushiIconButtonControl(
                size: ButtonSizeVariant.small,
                tooltip: t.video_subtitle_prev_cue_align,
                icon: const FushiIcon(FushiIcons.skipPrevious),
                onPressed: () => _snapDelayToCue(next: false),
              ),
              FushiIconButtonControl(
                size: ButtonSizeVariant.small,
                tooltip: t.video_subtitle_next_cue_align,
                icon: const FushiIcon(FushiIcons.skipNext),
                onPressed: () => _snapDelayToCue(next: true),
              ),
            ],
          ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (autoAlignButton != null) autoAlignButton,
        // 细调滑条（范围随当前值扩展）：拖动只本地预览，松手才落盘+实时生效。走 adaptiveSlider
        // 修全局 UI-scale 下裸 Slider 值指示器水平钳制错位（TODO-742 同款）。
        adaptiveSlider(
          context: context,
          value: sliderValue,
          min: -sliderRangeMs.toDouble(),
          max: sliderRangeMs.toDouble(),
          divisions: subtitleDelaySliderDivisions(sliderRangeMs),
          label: label,
          onChanged: (double v) => setState(() => _dragMs = v.round()),
          onChangeEnd: (double v) {
            setState(() => _dragMs = null);
            _commit(v.round());
          },
        ),
        SizedBox(height: gap / 2),
        buttons,
        SizedBox(height: gap / 2),
        AdaptiveSettingsTextField(
          controller: _delayController,
          labelText: t.video_setting_subtitle_sync_input,
          keyboardType: const TextInputType.numberWithOptions(signed: true),
          textInputAction: TextInputAction.done,
          // 边键入边去抖生效（BUG-918）：不再要求按回车，退格 / 键入实时反映到延迟；
          // 回车立即提交，非法输入回退当前权威值（共享 [SubtitleDelayInputDebounce]）。
          onChanged: _delayInput.onChanged,
          onSubmitted: _delayInput.onSubmitted,
        ),
      ],
    );
  }
}

/// BUG-1729：波形文本条上单个 cue 片段的像素槽位（左缘 / 宽 / 所在 lane 行）。
class CueStripSlot {
  const CueStripSlot({
    required this.left,
    required this.width,
    required this.lane,
  });

  /// 片段左缘（内容坐标逻辑像素，已 clamp 进 `[0, contentWidth)`）。
  final double left;

  /// 片段宽（逻辑像素，含 [layoutCueStripChips] 的最小宽度撑宽与右缘裁剪）。
  final double width;

  /// 所在行（0 = 顶行）。
  final int lane;
}

/// **纯函数**（BUG-1729）：把 cue 列表映射成文本条像素槽位并做贪心 lane 分配。
///
/// 历史 bug：文本条把全部 cue 平铺在同一行（`top: 0, bottom: 0` 占满条带全高），x 只由
/// 时间决定——.ass 同屏双行/注音这类**时间重叠**的 cue 直接叠画成一团；低缩放下
/// [minChipWidth] 撑宽还让时间不重叠的相邻句**像素级假重叠**。修法：按**撑宽后的像素
/// 区间**（而非原始时间）贪心分行，两类重叠一并消除。
///
/// - 几何与渲染同一套规则：[timeToX] 平铺、左缘 clamp 0、宽度下限 [minChipWidth]、右缘
///   裁剪到 [contentWidth]；空文本 / NaN / 左缘越界 / 可用宽 < 8 的 cue 槽位为 null
///   （不上墙、不占 lane）。
/// - 贪心：按左缘升序扫描（同左缘按原始下标定序），维护每 lane 右缘，放进第一个
///   「右缘 <= 左缘」的 lane；放不下开新 lane，封顶 [maxLanes] 后挤进最后一 lane
///   （接受叠画——病态 ASS 特效行成百上千条同屏，不能把条带撑爆）。
/// - 返回与 [cues] 等长、按原始下标对位。
List<CueStripSlot?> layoutCueStripChips({
  required List<AudioCue> cues,
  required int delayMs,
  required int windowEndMs,
  required double contentWidth,
  required double minChipWidth,
  required int maxLanes,
}) {
  final List<CueStripSlot?> slots = List<CueStripSlot?>.filled(
    cues.length,
    null,
  );
  // 第一遍：像素几何（与渲染逐像素一致的 clamp 规则）。
  final List<double> lefts = List<double>.filled(cues.length, 0);
  final List<double> widths = List<double>.filled(cues.length, 0);
  final List<int> order = <int>[];
  for (int i = 0; i < cues.length; i++) {
    final AudioCue cue = cues[i];
    if (cue.text.trim().isEmpty) continue;
    final double startX = timeToX(
      timeMs: cue.startMs + delayMs,
      windowStartMs: 0,
      windowEndMs: windowEndMs,
      width: contentWidth,
    );
    final double endX = timeToX(
      timeMs: cue.endMs + delayMs,
      windowStartMs: 0,
      windowEndMs: windowEndMs,
      width: contentWidth,
    );
    if (startX.isNaN || endX.isNaN) continue;
    final double left = startX < 0 ? 0.0 : startX;
    if (left >= contentWidth) continue;
    final double avail = contentWidth - left;
    if (avail < 8) continue;
    double width = endX - startX;
    if (width < minChipWidth) width = minChipWidth;
    if (width > avail) width = avail;
    lefts[i] = left;
    widths[i] = width;
    order.add(i);
  }
  // 第二遍：按左缘升序贪心装行。Dart 的 sort 不稳定，比较器显式用原始下标断平局。
  order.sort((int a, int b) {
    final int byLeft = lefts[a].compareTo(lefts[b]);
    return byLeft != 0 ? byLeft : a.compareTo(b);
  });
  final int laneCap = maxLanes < 1 ? 1 : maxLanes;
  final List<double> laneRightEdge = <double>[];
  for (final int i in order) {
    final double left = lefts[i];
    final double right = left + widths[i];
    int lane = laneRightEdge.indexWhere((double edge) => edge <= left);
    if (lane >= 0) {
      laneRightEdge[lane] = right;
    } else if (laneRightEdge.length < laneCap) {
      lane = laneRightEdge.length;
      laneRightEdge.add(right);
    } else {
      lane = laneCap - 1; // 封顶：挤进最后一行，接受叠画。
      if (right > laneRightEdge[lane]) laneRightEdge[lane] = right;
    }
    slots[i] = CueStripSlot(left: left, width: widths[i], lane: lane);
  }
  return slots;
}

/// 对轴面板（入口卡 + 放大视图）用到的配色角色（见 [fushiPanelLocalScheme]）。
ColorScheme _alignPanelScheme(BuildContext context, ColorScheme cs) =>
    fushiPanelLocalScheme(context, cs);
