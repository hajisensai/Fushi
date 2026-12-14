import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'package:fushi/src/media/video/subtitle_waveform_segments.dart'
    show SubtitleWaveformSegmentLoader, SubtitleWaveformSegments;
import 'package:fushi/src/media/video/video_asbplayer_config.dart';
import 'package:fushi/src/media/video/video_control_customization.dart';
import 'package:fushi/src/media/video/video_custom_action_bindings.dart';
import 'package:fushi/src/media/video/video_danmaku_model.dart';
import 'package:fushi/src/media/video/video_hdr_output.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/media/video/video_immersive_control_layout.dart';
import 'package:fushi/src/media/video/video_immersive_mode.dart';
import 'package:fushi/src/media/video/video_shader_tier.dart';
import 'package:fushi/src/media/video/video_subtitle_obscure_mode.dart';
import 'package:fushi/src/media/video/video_subtitle_style.dart';
import 'package:fushi/src/settings/video_settings_host.dart';
import 'package:fushi_audio/fushi_audio.dart';

/// 画质菜单里的一档（[VideoQuickSettingsHost.qualityMenu]）。[id] 形如 `hls:auto` /
/// `hls:<i>` / `youtube:<i>` / `server:auto` / `server:original` / `server:<i>` /
/// `stream:<i>`（分组 + 下标，同一次播放内稳定）。
@immutable
class VideoQualityChoice {
  const VideoQualityChoice({
    required this.id,
    required this.label,
    required this.selected,
    this.enabled = true,
  });

  final String id;
  final String label;
  final bool selected;

  /// false = 侧栏里同样置灰（例：YouTube 分离音轨被拒时的各档）。
  final bool enabled;
}

/// 画质菜单此刻的全部档位；[loading] = YouTube 档位还在解析，稍后再问会更全。
@immutable
class VideoQualityMenu {
  const VideoQualityMenu({required this.choices, this.loading = false});

  final List<VideoQualityChoice> choices;
  final bool loading;
}

/// 视频播放页挂到 [SettingsContext.video] 的类型化能力槽（阶段 B）。
///
/// 承载 schema 投影的视频项在「播放中」需要的一切页面回调：即时应用到活播放器
/// （倍速 / mpv / 字幕样式实时预览）、页面级持久化（`_setSpeed` / `_setAsbConfig`
/// 等既有方法）与仅播放中才有的数据源（音/字幕轨、波形对轴输入）。全局设置页不
/// 构造本对象（`SettingsContext.video == null`），控制器绑定行据此自然隐藏；纯
/// pref 行在无 host 时退化为直接读写 appModel（与旧首页行为一致）。
///
/// 刻意不 import media_kit：所有播放器交互都以回调闭包进来（由视频页在构造时
/// 捕获 controller），settings/ 与 schema 依赖图保持无播放器类型。
class VideoQuickSettingsHost extends VideoSettingsHost {
  const VideoQuickSettingsHost({
    required this.uiScale,
    required this.isTouchControls,
    required this.delayMs,
    required this.onSetDelay,
    this.secondaryDelayMs,
    this.onSetSecondaryDelay,
    this.hasSecondarySubtitle,
    this.onAutoAlign,
    this.onSnapDelayToCue,
    this.subtitleWaveformCues = const <AudioCue>[],
    this.videoDurationMs = 0,
    this.loadSubtitleWaveform,
    this.onPlaySubtitleCue,
    this.subtitleIsPlaying,
    this.onToggleSubtitlePlayPause,
    this.subtitleAlignShortcuts,
    this.onSeekSubtitleWaveform,
    this.subtitlePositionListenable,
    this.currentSubtitlePositionMs,
    required this.speed,
    required this.onPreviewSpeed,
    required this.onSetSpeed,
    required this.onSetSubtitleObscureMode,
    required this.onSetSecondarySubtitleObscureMode,
    required this.subtitleStyle,
    required this.onSubtitleStylePreview,
    required this.onSubtitleStyleCommit,
    this.onEnterSubtitleDragAdjust,
    this.onEnterSubtitleMaskEdit,
    this.onEnterSubtitleDelayBar,
    this.onSubtitleObscureRevealChanged,
    this.onSecondarySubtitleObscureRevealChanged,
    this.onRespectAssStyleChanged,
    required this.onAsbConfigChanged,
    required this.onMpvConfigChanged,
    this.onLuaScriptsChanged,
    this.luaScriptStates,
    required this.onApplyShaders,
    required this.onSelectShaderTier,
    this.onMpvShaderDirChanged,
    required this.onLockWindowAspectRatioChanged,
    required this.onVideoFitModeChanged,
    this.onHdrOutputModeChanged,
    this.onYoutubeQualityChanged,
    required this.onImmersiveModeChanged,
    required this.controlLayout,
    this.onControlLayoutChanged,
    this.customActionBindings,
    this.onCustomActionBindingsChanged,
    this.immersiveControlLayout,
    this.onImmersiveControlLayoutChanged,
    this.qualityOptionCount = 0,
    this.qualityCurrentLabel,
    this.onOpenQuality,
    this.qualityMenu,
    this.onSelectQuality,
    this.onDanmakuEnabledChanged,
    this.onDanmakuOnlineEnabledChanged,
    this.onDanmakuMaxActiveChanged,
    required this.danmakuStyle,
    this.onDanmakuStylePreview,
    this.onDanmakuStyleCommit,
    this.onDanmakuBlockRulesChanged,
    this.onManualDanmakuMatch,
    this.audioTrackSection,
    this.subtitleTrackSection,
    this.onSubtitleCategoryShown,
  });

  /// 实际 app UI scale。视频路由把 [FushiAppUiScale] 中和为 1.0，面板内继承的
  /// scale 不代表全局设置值，故显式带入（字幕字重/阴影按它 resolve）。
  final double uiScale;

  /// 触屏控件（无右键菜单兜底）：控件编辑器禁止把「设置」按钮拖入 hidden（TODO-554）。
  final bool isTouchControls;

  // ── 字幕调轴（A/V 延迟，per-media DB 持久化，仅播放中有意义）──────────────
  final int Function() delayMs;
  final Future<void> Function(int delayMs) onSetDelay;

  /// TODO-2837：副字幕独立调轴当前值（null = 跟随主字幕）。三件套（本值 /
  /// [onSetSecondaryDelay] / [hasSecondarySubtitle]）齐备且副字幕轨激活时，
  /// 调轴行才显示副轨独立一段；不齐（全局设置页等无播放器上下文）自然隐藏。
  final int? Function()? secondaryDelayMs;

  /// TODO-2837：设置副字幕独立调轴（null = 重置为跟随主字幕）。
  final Future<void> Function(int? delayMs)? onSetSecondaryDelay;

  /// TODO-2837：副字幕轨当前是否激活（cue 流非空）。活值 getter——面板内切换
  /// 副字幕轨后经 [subtitlePositionListenable]（controller）的通知即时显隐。
  final bool Function()? hasSecondarySubtitle;

  final Future<int?> Function()? onAutoAlign;

  /// asbplayer 式「把上一句 / 下一句字幕对齐到当前播放时间」（按目标 cue 求**绝对**
  /// 偏移，一键把整轨粗对齐到当前台词时刻）。与键盘 Ctrl+Shift+←/→ 同一执行体
  /// （页面 `_snapSubtitleDelayToCue`），此处只是把它暴露成**可点的按钮**——触摸端
  /// 没有键盘，此前这个动作在手机上完全无法触发。
  ///
  /// 返回本次写穿的新延迟（毫秒）：调轴面板据此把本地权威镜像 / 滑条 / 数值输入框 /
  /// 波形预览同步到新值（与 [onAutoAlign] 同款契约）。已是首末句无相邻 cue、播放位置
  /// 未就绪等不改延迟的分支返回 null，面板保持原值不动。
  ///
  /// null 回调 = 当前无字幕 cue（无可对齐对象），面板不显示这两个按钮。
  final int? Function({required bool next})? onSnapDelayToCue;

  final List<AudioCue> subtitleWaveformCues;
  final int videoDurationMs;

  /// 字幕对轴波形视图按段抽包络（`[startMs, endMs)`，见 [SubtitleWaveformSegments]）。
  /// null = 无字幕 cue 或无对轴音源，不挂波形入口。视图时间窗是片长全程
  /// （[videoDurationMs]），不受自动对轴探测上界限制。
  final SubtitleWaveformSegmentLoader? loadSubtitleWaveform;
  final Future<void> Function(int startMs)? onPlaySubtitleCue;
  final bool Function()? subtitleIsPlaying;
  final Future<void> Function()? onToggleSubtitlePlayPause;
  final Map<ShortcutActivator, VoidCallback>? subtitleAlignShortcuts;
  final Future<void> Function(int positionMs)? onSeekSubtitleWaveform;
  final Listenable? subtitlePositionListenable;
  final int Function()? currentSubtitlePositionMs;

  // ── 倍速（拖动实时预览不落盘，松手提交）──────────────────────────────────
  final double Function() speed;
  final Future<void> Function(double speed) onPreviewSpeed;
  final Future<void> Function(double speed) onSetSpeed;

  // ── 字幕遮蔽 / 外观（页面持久化 + overlay 即时刷新 / 实时预览）───────────
  final Future<void> Function(VideoSubtitleObscureMode mode)
  onSetSubtitleObscureMode;
  final Future<void> Function(VideoSubtitleObscureMode mode)
  onSetSecondarySubtitleObscureMode;

  /// 页面当前生效的字幕样式（含拖动中的预览态），schema 滑条以它为权威值回显。
  final VideoSubtitleStyle Function() subtitleStyle;
  final void Function(VideoSubtitleStyle style) onSubtitleStylePreview;
  final Future<void> Function(VideoSubtitleStyle style) onSubtitleStyleCommit;

  /// 进入「拖拽调整字幕位置」模式（TODO-2838）：页面关设置侧栏 + 打开拖拽模式，
  /// 字幕 overlay 显示可拖指示、竖直拖动写回位置偏好。null = 面板不显示该入口
  /// （全局设置页 / 无播放器场景）。
  final VoidCallback? onEnterSubtitleDragAdjust;

  /// 进入「浮条调轴」模式（反馈 JsICLVdq0i：调延迟时字幕被设置面板挡住、看不到
  /// 实时效果）：页面关掉设置面板，在画面顶部挂一条只含调轴控件的紧凑浮条，字幕
  /// 区域整片让出来。null = 面板不显示该入口（全局设置页 / 无播放器场景）。
  final VoidCallback? onEnterSubtitleDelayBar;

  /// 进入「调整字幕遮布」模式：页面关设置侧栏，在画面上挂可拖动 / 缩放的遮布框。
  /// null = 面板不显示该入口（全局设置页 / 无播放器场景）。
  final VoidCallback? onEnterSubtitleMaskEdit;

  /// 遮蔽态「悬停 / 点击临时显形」总闸的页面通道：写偏好 + 立刻重建 overlay。null =
  /// 无播放器场景（全局设置页），由 schema 直接写 [AppModel]。
  final Future<void> Function(bool value)? onSubtitleObscureRevealChanged;

  /// 副字幕「临时显形」开关的页面通道，语义同 [onSubtitleObscureRevealChanged]。
  final Future<void> Function(bool value)?
  onSecondarySubtitleObscureRevealChanged;
  final Future<void> Function(bool value)? onRespectAssStyleChanged;

  // ── 手势/播放行为 JSON pref（页面持久化 + 即时生效）──────────────────────
  final Future<void> Function(VideoAsbplayerConfig config) onAsbConfigChanged;

  // ── mpv 配置（页面持久化 + applyMpvConfig 实时应用）──────────────────────
  final Future<void> Function(VideoMpvConfig config) onMpvConfigChanged;

  /// mpv_scripts 目录有变（导入了脚本）：把目录即时装载进活播放器（幂等，已装载
  /// 路径跳过；删掉的脚本无法卸载、下次进入视频页生效——见
  /// video_lua_script_manager.dart）。null = 无播放器上下文，下次进入视频页按目录装载。
  final Future<void> Function()? onLuaScriptsChanged;

  /// BUG-2032：活播放器的每脚本运行态（路径 → null=已装载无报错 / 报错原文；不在
  /// 表里=本次播放未装载），设置页脚本列表据此显示状态。null = 无播放器上下文，
  /// 列表只列文件名。
  final ValueListenable<Map<String, String?>>? luaScriptStates;

  // ── 着色器（下载/勾选/一键选档，仅播放中实时应用）────────────────────────
  final Future<void> Function(List<String> enabledNames) onApplyShaders;
  final Future<void> Function(
    VideoShaderTier tier,
    bool highQuality,
    List<String> enabledNames,
  )
  onSelectShaderTier;
  final Future<void> Function(String dir)? onMpvShaderDirChanged;

  // ── 画面/窗口/沉浸（页面持久化 + 重建 Video / 原生窗口联动）──────────────
  final Future<void> Function(bool value) onLockWindowAspectRatioChanged;
  final Future<void> Function(VideoFitMode mode) onVideoFitModeChanged;
  final Future<void> Function(VideoImmersiveMode mode) onImmersiveModeChanged;

  /// Windows HDR 直通 / 10-bit 输出模式（`video_hdr_output.dart`）：页面落盘 +
  /// 让播放器控制器当场重判是否切宿主窗。null = 无播放器场景走 AppModel 落盘。
  final Future<void> Function(VideoHdrOutputMode mode)? onHdrOutputModeChanged;

  /// 「YouTube 画质」目标高度（0 = 自动）：页面落盘 + 网页档当场下发给站点播放器。
  /// null = 无播放器场景走 AppModel 落盘（下次打开生效）。
  final Future<void> Function(int height)? onYoutubeQualityChanged;

  // ── 控制条 9 槽位布局 ─────────────────────────────────────────────────────
  final VideoControlLayout Function() controlLayout;
  final Future<void> Function(VideoControlLayout layout)?
  onControlLayoutChanged;

  /// 自定义「快捷键 1..4」按钮当前绑定的动作（活值 getter，与 [controlLayout] 同款）。
  final VideoCustomActionBindings Function()? customActionBindings;

  /// 改绑「快捷键 N」后落盘 + 实时生效。null = 编辑器不提供改绑入口。
  final Future<void> Function(VideoCustomActionBindings bindings)?
  onCustomActionBindingsChanged;

  /// 沉浸布局（锁定后屏幕左右侧栏的按钮）当前值，活值 getter。null = 宿主不提供沉浸
  /// 布局编辑（编辑器行不出现，设置页回落 AppModel 读写）。
  final VideoImmersiveControlLayout Function()? immersiveControlLayout;

  /// 改沉浸布局后落盘 + 实时生效；null 参数 = 恢复默认（回到按普通布局派生）。
  final Future<void> Function(VideoImmersiveControlLayout? layout)?
  onImmersiveControlLayoutChanged;

  // ── HLS 画质入口（仅特定流出现）─────────────────────────────────────────
  final int qualityOptionCount;
  final String? qualityCurrentLabel;
  final VoidCallback? onOpenQuality;

  /// 画质菜单的各档（与画质侧栏同一份数据、同一顺序；YouTube 流首次问时懒解析，同
  /// 点开侧栏）。控制通道用；与 [onOpenQuality] 同时接线。
  final Future<VideoQualityMenu> Function()? qualityMenu;

  /// 切到 [VideoQualityChoice.id] 那一档（与侧栏点选同一组页面切档函数）；认不出的
  /// id 抛 [ArgumentError]。
  final Future<void> Function(String id)? onSelectQuality;

  // ── 弹幕（页面持久化 + 弹幕层即时刷新 / 实时预览）────────────────────────
  final Future<void> Function(bool value)? onDanmakuEnabledChanged;
  final Future<void> Function(bool value)? onDanmakuOnlineEnabledChanged;
  final Future<void> Function(int value)? onDanmakuMaxActiveChanged;

  /// 页面当前生效的弹幕样式（含拖动中的预览态）。
  final VideoDanmakuStyle Function() danmakuStyle;
  final ValueChanged<VideoDanmakuStyle>? onDanmakuStylePreview;
  final Future<void> Function(VideoDanmakuStyle style)? onDanmakuStyleCommit;
  final Future<void> Function(String rulesText)? onDanmakuBlockRulesChanged;
  final VoidCallback? onManualDanmakuMatch;

  // ── 轨切换区（TODO-1351：由视频页构建，随页面 rebuild 刷新选中态）────────
  final Widget? audioTrackSection;
  final Widget? subtitleTrackSection;
  final VoidCallback? onSubtitleCategoryShown;
}
