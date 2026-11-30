import 'package:flutter/services.dart'
    show
        HardwareKeyboard,
        KeyDownEvent,
        KeyEvent,
        KeyRepeatEvent,
        KeyUpEvent,
        LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:fushi/src/shortcuts/input_binding.dart'
    show GamepadButton, InputBinding, ModifierKey;
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';

/// Coalesces a controller button and the synthetic secondary mouse click that
/// some desktop controller mappers emit for the same physical press.
///
/// Steam Input's desktop layout is a common source: Fushi receives the real
/// controller button through GameInput, while Windows also receives a right
/// click through the pointer channel. Neither Flutter event carries a shared
/// source identifier, so the only reliable app-side boundary is their tightly
/// correlated arrival time. Real mouse right-clicks outside this narrow window
/// remain untouched.
class VideoGamepadSecondaryTapDeduper {
  /// The desktop gamepad poller ticks every 60 ms. Waiting slightly longer lets
  /// a pointer-first synthetic click meet its controller half before a menu is
  /// opened.
  static const Duration settleDelay = Duration(milliseconds: 80);

  /// Covers either delivery order plus normal UI-thread scheduling jitter.
  static const Duration coincidenceWindow = Duration(milliseconds: 120);

  Duration? _lastGamepadPressAt;

  void recordGamepadPress(Duration at) {
    _lastGamepadPressAt = at;
  }

  bool shouldSuppressSecondaryTap(Duration tapAt) {
    final Duration? gamepadAt = _lastGamepadPressAt;
    if (gamepadAt == null) return false;
    final Duration delta = gamepadAt - tapAt;
    return delta.abs() <= coincidenceWindow;
  }
}

void _noopShortcut() {}

class VideoPlayerShortcutActions {
  const VideoPlayerShortcutActions({
    required this.togglePlayPause,
    required this.play,
    required this.pause,
    required this.previousSubtitle,
    required this.nextSubtitle,
    required this.seekBackward,
    required this.seekForward,
    this.longSeekBackward = _noopShortcut,
    this.longSeekForward = _noopShortcut,
    required this.toggleShaderCompare,
    required this.volumeUp,
    required this.volumeDown,
    required this.toggleMute,
    required this.speedUp,
    required this.speedDown,
    required this.resetSpeed,
    required this.toggleHoldSpeed,
    required this.previousFrame,
    required this.nextFrame,
    required this.screenshot,
    required this.screenshotSubtitled,
    required this.ocrFrame,
    required this.toggleFullscreen,
    required this.toggleMiniWindow,
    required this.toggleMiniChrome,
    required this.toggleSubtitleList,
    required this.searchSubtitleList,
    required this.toggleImmersiveLock,
    required this.toggleSubtitleBlur,
    required this.cycleSubtitleObscure,
    required this.toggleSubtitleHide,
    required this.cycleSecondarySubtitleObscure,
    required this.toggleSecondarySubtitleHide,
    required this.toggleFavoriteSentence,
    required this.replayCurrentSubtitle,
    required this.replayPreviousSubtitle,
    required this.copyCurrentSubtitle,
    required this.copyCurrentSecondarySubtitle,
    required this.toggleLoopCurrentSubtitle,
    this.replayCueThenPause = _noopShortcut,
    this.toggleAutoPauseAtCueEnd = _noopShortcut,
    this.toggleAbLoop = _noopShortcut,
    required this.previousChapter,
    required this.nextChapter,
    required this.openSubtitleAlign,
    required this.subtitleDelayIncrease,
    required this.subtitleDelayDecrease,
    required this.alignSubtitleToPrev,
    required this.alignSubtitleToNext,
    required this.enterCaret,
    required this.openStudyStatistics,
    required this.toggleStudyClock,
    required this.escape,
  });

  final VoidCallback togglePlayPause;
  final VoidCallback play;
  final VoidCallback pause;
  final VoidCallback previousSubtitle;
  final VoidCallback nextSubtitle;
  final VoidCallback seekBackward;
  final VoidCallback seekForward;

  /// 长步进（±longSeekSeconds 秒，默认 Shift+←/→）。默认 no-op 只为测试哑实例省事；
  /// 两个视频页都显式接线。
  final VoidCallback longSeekBackward;
  final VoidCallback longSeekForward;
  final VoidCallback toggleShaderCompare;
  final VoidCallback volumeUp;
  final VoidCallback volumeDown;
  final VoidCallback toggleMute;
  final VoidCallback speedUp;
  final VoidCallback speedDown;
  final VoidCallback resetSpeed;

  /// 按住临时倍速（对齐手机长按画面，默认裸 E）。**键盘与手柄都不经本表**：按住
  /// 语义需要松开沿，键盘由视频页最外层 Focus.onKeyEvent 判定（_handleHoldSpeedKey），
  /// 手柄由页面按下 / 松开两个入口判定（_handleHoldSpeedGamepadEdge，BUG-3330）。本回调
  /// 只服务**没有松开沿**的入口——鼠标侧键绑定、屏幕自定义按钮——退化成翻转语义：
  /// 按一下切到长按倍速、再按恢复原速。
  final VoidCallback toggleHoldSpeed;
  final VoidCallback previousFrame;
  final VoidCallback nextFrame;
  final VoidCallback screenshot;

  /// 带字幕截图：与 [screenshot] 同一条取帧路径，区别只在把屏幕上那条字幕
  /// 合成回画面（字幕是 Flutter overlay 画的，不在解码帧里）。
  final VoidCallback screenshotSubtitled;

  /// 识别一次当前画面（OCR 点字查词，默认裸 O）：正在播放先暂停，再对当前帧识别。
  final VoidCallback ocrFrame;
  final VoidCallback toggleFullscreen;

  /// 进/出小窗模式（默认裸 W 键）：桌面把主窗缩成无边框置顶小窗，Android 进系统
  /// 画中画。iOS 不支持（libmpv 走 Flutter texture，拿不到 AVPlayerLayer），
  /// 那里按下去是 no-op，入口按钮也不会出现。
  final VoidCallback toggleMiniWindow;

  /// 切换小窗控件显隐（默认 Shift+M）：小窗常态只剩画面 + 字幕 + 底部细线，本动作
  /// 显式唤出 / 收起顶部拖动带 + 退出钮与居中三键。只在桌面小窗那一档有效（常规窗口
  /// chrome 归 media_kit 的 hover 语义、系统画中画归系统），其余情形按下去是 no-op。
  final VoidCallback toggleMiniChrome;

  /// 打开/关闭字幕跳转列表面板（TODO-069，默认裸 L 键；asbplayer 式 transcript 列表）。
  final VoidCallback toggleSubtitleList;

  /// BUG-1907：打开字幕列表并聚焦搜索框（默认 Ctrl+F）。列表已开则只聚焦。
  final VoidCallback searchSubtitleList;

  /// 翻转锁定 / 沉浸模式（TODO-101，默认 Shift+L）。锁定后控制条按钮不再随鼠标/触摸弹出，
  /// 视频纯画面播放，但查词与快捷键仍可用；再按一次（或点常驻解锁按钮）退出。
  final VoidCallback toggleImmersiveLock;

  /// 翻转字幕模糊（默认 B 键，asbplayer 同款）。原本挂在 video 本体内层独立
  /// CallbackShortcuts，TODO-134 起并入可重映射注册表，与其它视频键统一。
  final VoidCallback toggleSubtitleBlur;

  /// 循环字幕遮蔽模式（TODO-840 Part B，默认 Shift+B）：不遮蔽 → 模糊 → 隐藏 → …。
  final VoidCallback cycleSubtitleObscure;

  /// 开/关「隐藏主字幕」（TODO-840 Part B，默认 H）：在隐藏与不遮蔽之间切换。
  final VoidCallback toggleSubtitleHide;

  /// 循环**副字幕**遮蔽模式（TODO-1382，默认 Shift+G）：不遮蔽 → 模糊 → 隐藏 → …。
  final VoidCallback cycleSecondarySubtitleObscure;

  /// 开/关「隐藏副字幕」（TODO-1382，默认 Shift+H）：在隐藏与不遮蔽之间切换。
  final VoidCallback toggleSecondarySubtitleHide;

  final VoidCallback toggleFavoriteSentence;
  final VoidCallback replayCurrentSubtitle;

  /// 重播上一句（TODO-378，BUG-287）：纯句子跳转到上一条 cue 起点并播放，不退化回退。
  final VoidCallback replayPreviousSubtitle;

  /// 复制当前台词（_Eb0txdN4H）：主字幕 / 副字幕正在显示的那句写进剪贴板。
  final VoidCallback copyCurrentSubtitle;
  final VoidCallback copyCurrentSecondarySubtitle;

  /// 循环当前句开关（Ix4j5SKUth）：开着时自然播过句尾就回到句首，再按关闭。
  final VoidCallback toggleLoopCurrentSubtitle;

  /// 逐句学习工具（副屏 S6，默认 Ctrl+Shift+R / P / B）：重播当前句并在句尾暂停 /
  /// 开关「每句播完自动暂停」/ A-B 循环三态。可选、默认 no-op：没有这些能力的宿主
  /// （网页视频页）和只关心别的动作的测试不必接线。
  final VoidCallback replayCueThenPause;
  final VoidCallback toggleAutoPauseAtCueEnd;
  final VoidCallback toggleAbLoop;

  /// 内封章节上/下一章（TODO-424）：seek 到相邻章起点，无章节时 no-op。
  final VoidCallback previousChapter;
  final VoidCallback nextChapter;

  /// 打开字幕波形对轴放大视图（用户请求，默认 Shift+A）：复用快速设置面板里的
  /// SubtitleWaveformZoomView，一键从键盘直达埋得很深的「字幕调轴」。无字幕 / 无本地
  /// 视频路径 / 移动端抽不到波形时降级弹提示、不弹窗。
  final VoidCallback openSubtitleAlign;

  /// 字幕延迟 +/-（用户请求，默认 z/x）：像 mpv 一样按固定步进整体平移字幕延迟，
  /// 走现有 _setDelayMs 写穿 delayMs 落盘 + OSD 反馈。
  final VoidCallback subtitleDelayIncrease;
  final VoidCallback subtitleDelayDecrease;

  /// asbplayer 式「字幕偏移对齐」（用户请求，默认 Ctrl+Shift+←/→）：把上一句 / 下一句
  /// 字幕的起点整体平移到当前播放点（按目标 cue 求绝对偏移，一键粗对齐整轨）。决策走
  /// 纯函数 VideoPlayerController.snapSubtitleDelayMs，写穿仍经 _setDelayMs（与 z/x 同源）。
  final VoidCallback alignSubtitleToPrev;
  final VoidCallback alignSubtitleToNext;

  /// 进入字级选词光标（videoEnterCaret，默认 Enter，仅键盘通道）。光标已激活时
  /// 本回调等价于「对光标字符查词」（与阅读器 readerLookupAtCursor 的双语义一致）；
  /// 激活期的方向/确认/退出键不经本表，由页面先于注册表截获。
  final VoidCallback enterCaret;

  /// 打开 / 关闭统计侧栏（videoOpenStatistics，默认不绑键）：与控制条「统计」键同一
  /// 执行体。没有统计侧栏的宿主（网页档视频页）传空操作。
  final VoidCallback openStudyStatistics;

  /// 停 / 续学习计时（videoToggleStudyClock，默认不绑键）：与控制条计时键、统计侧栏
  /// 暂停键同一执行体。
  final VoidCallback toggleStudyClock;

  final VoidCallback escape;
}

/// Maps each video [ShortcutAction] to the callback that runs it. This is the
/// single fixed wiring between the (remappable) registry actions and the
/// concrete player operations; the keys themselves come from the registry so
/// users can rebind them (TODO-134).
/// 能绑到视频页**屏幕按钮**（自定义「快捷键 1..4」）上的动作全集。
///
/// 真相源是 [videoActionCallbacks]：只有它接过线的动作才真的能在本页执行，把别的动作
/// 放进选择列表 = 用户配得上、按了没反应。这里之所以另写一份常量而不是直接取
/// `videoActionCallbacks(...).keys`，是因为**设置页拿不到 live 的
/// [VideoPlayerShortcutActions]**（那需要一个正在播放的 controller），而选择列表在没
/// 打开视频时也要能展示。
///
/// ⚠️ 两份必须一致：守卫测试 `video_custom_action_bindings_test` 用一个哑实例调
/// [videoActionCallbacks] 并与本表逐个比对，漏加 / 多加即红。顺序 = 选择列表的展示
/// 顺序，按「播放 → 字幕 → 对轴 → 音量 → 画面 → 学习」分簇，与设置页快捷键分组同序。
const List<ShortcutAction> kVideoAssignableActions = <ShortcutAction>[
  // 播放控制
  ShortcutAction.videoTogglePlayPause,
  ShortcutAction.videoPlay,
  ShortcutAction.videoPause,
  ShortcutAction.videoSeekBackward,
  ShortcutAction.videoSeekForward,
  ShortcutAction.videoLongSeekBackward,
  ShortcutAction.videoLongSeekForward,
  ShortcutAction.videoPreviousFrame,
  ShortcutAction.videoNextFrame,
  // 倍速
  ShortcutAction.videoSpeedUp,
  ShortcutAction.videoSpeedDown,
  ShortcutAction.videoResetSpeed,
  ShortcutAction.videoHoldSpeed,
  // 字幕跳转 / 重播
  ShortcutAction.videoPreviousSubtitle,
  ShortcutAction.videoNextSubtitle,
  ShortcutAction.videoReplayCurrentSubtitle,
  ShortcutAction.videoReplayPreviousSubtitle,
  ShortcutAction.videoCopyCurrentSubtitle,
  ShortcutAction.videoCopyCurrentSecondarySubtitle,
  ShortcutAction.videoToggleLoopCurrentSubtitle,
  ShortcutAction.videoReplayCueThenPause,
  ShortcutAction.videoToggleAutoPauseAtCueEnd,
  ShortcutAction.videoToggleAbLoop,
  // 章节
  ShortcutAction.videoPreviousChapter,
  ShortcutAction.videoNextChapter,
  // 字幕显示 / 遮蔽
  ShortcutAction.videoToggleSubtitleList,
  ShortcutAction.videoSearchSubtitleList,
  ShortcutAction.videoToggleSubtitleBlur,
  ShortcutAction.videoCycleSubtitleObscure,
  ShortcutAction.videoToggleSubtitleHide,
  ShortcutAction.videoCycleSecondarySubtitleObscure,
  ShortcutAction.videoToggleSecondarySubtitleHide,
  // 字幕对轴
  ShortcutAction.videoOpenSubtitleAlign,
  ShortcutAction.videoSubtitleDelayIncrease,
  ShortcutAction.videoSubtitleDelayDecrease,
  ShortcutAction.videoAlignSubtitleToPrev,
  ShortcutAction.videoAlignSubtitleToNext,
  // 音量
  ShortcutAction.videoVolumeUp,
  ShortcutAction.videoVolumeDown,
  ShortcutAction.videoToggleMute,
  // 画面 / 杂项
  ShortcutAction.videoToggleFullscreen,
  ShortcutAction.videoToggleMiniWindow,
  ShortcutAction.videoToggleMiniChrome,
  ShortcutAction.videoScreenshot,
  ShortcutAction.videoScreenshotSubtitled,
  ShortcutAction.videoOcrFrame,
  ShortcutAction.videoToggleShaderCompare,
  ShortcutAction.videoToggleImmersiveLock,
  // 学习
  ShortcutAction.videoToggleFavoriteSentence,
  ShortcutAction.videoEnterCaret,
  ShortcutAction.videoOpenStatistics,
  ShortcutAction.videoToggleStudyClock,
  // 「返回上一级」：视频页把它解释成逐级退出阶梯（关字幕列表 → 退侧栏 → … → 退页）。
  ShortcutAction.globalBack,
  // 全局全屏键（默认 F11）：视频页把它解释成**与双击 / F 完全相同**的视频全屏
  // （全屏路由 + 原生窗口全屏），而不是 app 根那条只切窗口的裸 F11（BUG-2462：
  // 用户裁定 F11 与双击全屏在视频页必须是同一件事）。
  ShortcutAction.globalToggleFullscreen,
];

Map<ShortcutAction, VoidCallback> videoActionCallbacks(
  VideoPlayerShortcutActions actions,
) {
  return <ShortcutAction, VoidCallback>{
    ShortcutAction.videoTogglePlayPause: actions.togglePlayPause,
    ShortcutAction.videoPlay: actions.play,
    ShortcutAction.videoPause: actions.pause,
    ShortcutAction.videoPreviousSubtitle: actions.previousSubtitle,
    ShortcutAction.videoNextSubtitle: actions.nextSubtitle,
    ShortcutAction.videoSeekBackward: actions.seekBackward,
    ShortcutAction.videoSeekForward: actions.seekForward,
    ShortcutAction.videoLongSeekBackward: actions.longSeekBackward,
    ShortcutAction.videoLongSeekForward: actions.longSeekForward,
    ShortcutAction.videoToggleShaderCompare: actions.toggleShaderCompare,
    ShortcutAction.videoVolumeUp: actions.volumeUp,
    ShortcutAction.videoVolumeDown: actions.volumeDown,
    ShortcutAction.videoToggleMute: actions.toggleMute,
    ShortcutAction.videoSpeedUp: actions.speedUp,
    ShortcutAction.videoSpeedDown: actions.speedDown,
    ShortcutAction.videoResetSpeed: actions.resetSpeed,
    ShortcutAction.videoHoldSpeed: actions.toggleHoldSpeed,
    ShortcutAction.videoPreviousFrame: actions.previousFrame,
    ShortcutAction.videoNextFrame: actions.nextFrame,
    ShortcutAction.videoScreenshot: actions.screenshot,
    ShortcutAction.videoScreenshotSubtitled: actions.screenshotSubtitled,
    ShortcutAction.videoOcrFrame: actions.ocrFrame,
    ShortcutAction.videoToggleFullscreen: actions.toggleFullscreen,
    ShortcutAction.videoToggleMiniWindow: actions.toggleMiniWindow,
    ShortcutAction.videoToggleMiniChrome: actions.toggleMiniChrome,
    ShortcutAction.videoToggleSubtitleList: actions.toggleSubtitleList,
    ShortcutAction.videoSearchSubtitleList: actions.searchSubtitleList,
    ShortcutAction.videoToggleImmersiveLock: actions.toggleImmersiveLock,
    ShortcutAction.videoToggleSubtitleBlur: actions.toggleSubtitleBlur,
    ShortcutAction.videoCycleSubtitleObscure: actions.cycleSubtitleObscure,
    ShortcutAction.videoToggleSubtitleHide: actions.toggleSubtitleHide,
    ShortcutAction.videoCycleSecondarySubtitleObscure:
        actions.cycleSecondarySubtitleObscure,
    ShortcutAction.videoToggleSecondarySubtitleHide:
        actions.toggleSecondarySubtitleHide,
    ShortcutAction.videoToggleFavoriteSentence: actions.toggleFavoriteSentence,
    ShortcutAction.videoReplayCurrentSubtitle: actions.replayCurrentSubtitle,
    ShortcutAction.videoReplayPreviousSubtitle: actions.replayPreviousSubtitle,
    ShortcutAction.videoCopyCurrentSubtitle: actions.copyCurrentSubtitle,
    ShortcutAction.videoCopyCurrentSecondarySubtitle:
        actions.copyCurrentSecondarySubtitle,
    ShortcutAction.videoToggleLoopCurrentSubtitle:
        actions.toggleLoopCurrentSubtitle,
    ShortcutAction.videoReplayCueThenPause: actions.replayCueThenPause,
    ShortcutAction.videoToggleAutoPauseAtCueEnd:
        actions.toggleAutoPauseAtCueEnd,
    ShortcutAction.videoToggleAbLoop: actions.toggleAbLoop,
    ShortcutAction.videoPreviousChapter: actions.previousChapter,
    ShortcutAction.videoNextChapter: actions.nextChapter,
    ShortcutAction.videoOpenSubtitleAlign: actions.openSubtitleAlign,
    ShortcutAction.videoSubtitleDelayIncrease: actions.subtitleDelayIncrease,
    ShortcutAction.videoSubtitleDelayDecrease: actions.subtitleDelayDecrease,
    ShortcutAction.videoAlignSubtitleToPrev: actions.alignSubtitleToPrev,
    ShortcutAction.videoAlignSubtitleToNext: actions.alignSubtitleToNext,
    ShortcutAction.videoEnterCaret: actions.enterCaret,
    ShortcutAction.videoOpenStatistics: actions.openStudyStatistics,
    ShortcutAction.videoToggleStudyClock: actions.toggleStudyClock,
    // 「返回上一级」（universal scope，默认 Esc / Alt+← / 手柄 B）。它不是 video
    // scope 的动作，但执行体属于本页——视频的逐级退出阶梯（控件编辑 → 字幕列表 →
    // 剧集列表 → 侧栏 → 沉浸锁 → 全屏 → 浮层 → 退页）只有本页知道。
    // [buildVideoPlayerShortcutsFromRegistry] 按 action 读 `bindingsFor`（与 scope
    // 无关），故它照常拿到当前绑定、改键立即生效。
    ShortcutAction.globalBack: actions.escape,
    // 全局全屏键（global scope，默认 F11）→ 视频自己的全屏切换，与双击 / F 同一
    // 执行体（BUG-2462）。不映射它时，F11 会穿到 app 根的
    // `_handleGlobalToggleFullscreen`，只切原生窗口、不压全屏路由——与双击行为分叉。
    ShortcutAction.globalToggleFullscreen: actions.toggleFullscreen,
  };
}

/// 长按**不**连发的视频动作（按一下翻一次）。TODO-840 Part B 起是模糊切换 / 遮蔽
/// 循环 / 隐藏切换；进入选词光标与制卡同属此类（长按不该连发查词 / 连发制卡）。
///
/// **真正逐条生效的只有页级 press-time 通道**：[resolveVideoKeyboardShortcut] 把本集合
/// 翻译成「[KeyRepeatEvent] 不消费」，5 个成员条条管用。
///
/// 还在用 activator 表的那条路径（[buildVideoPlayerShortcutsFromRegistry]，只服务字幕
/// 对轴弹窗与网页视频页）只翻译得到其中 3 个：`videoEnterCaret` 被那个函数显式
/// `continue` 掉、根本不进表；`popupMineEntry` 属 dictionaryPopup scope，压根不在
/// [videoActionCallbacks] 里、也就不在被遍历的动作集合里。所以这不是「两条通道逐字
/// 等价」的真相源，而是「press-time 通道的真相源 + activator 表尽力翻译的子集」——
/// 读成前者就会以为往集合里加一个动作两边都生效，那正是漏改一侧的起点。
const Set<ShortcutAction> kVideoPressEdgeOnlyActions = <ShortcutAction>{
  ShortcutAction.videoToggleSubtitleBlur,
  ShortcutAction.videoCycleSubtitleObscure,
  ShortcutAction.videoToggleSubtitleHide,
  ShortcutAction.videoEnterCaret,
  ShortcutAction.popupMineEntry,
  // BUG-2462：F11 改由本页接管后仍只认按下沿——app 根那条路本就只认
  // [KeyDownEvent]，按住（或卡顿时积压的重复沿）不能来回翻转全屏。
  ShortcutAction.globalToggleFullscreen,
  // 小窗切换同理：进 / 退各是七八次 platform 往返的一条链，按住 W 让 OS key-repeat
  // 以重复率连发 `enter`，后到者在首个 setBounds 之后读到的已是小窗框并覆盖还原框。
  ShortcutAction.videoToggleMiniWindow,
  // chrome 显隐是翻转型动作：按住让它以 key-repeat 的频率来回翻，小窗里就是一片
  // 疯狂闪烁的按钮。
  ShortcutAction.videoToggleMiniChrome,
  // 统计侧栏开关 / 计时停续都是翻转型：按住连发 = 侧栏开关闪烁、计时来回翻。
  ShortcutAction.videoOpenStatistics,
  ShortcutAction.videoToggleStudyClock,
};

/// 把注册表里的视频键盘绑定冻结成一张 `Map<ShortcutActivator, VoidCallback>`
/// （TODO-134）。
///
/// **这不是视频页的主键盘通道**。主通道是 press-time 解析的
/// [resolveVideoKeyboardShortcut]（挂在视频页最外层 `Focus.onKeyEvent`，与手柄
/// [FushiShortcutRegistry.resolveGamepad] 派发同构）。本函数只服务**推到 Navigator
/// 上的独立弹窗**（字幕波形对轴视图）——那些路由不在视频页 Focus 的祖先链上，收不到
/// 主通道，只能自带一张表。
///
/// build 时冻结意味着表建好之后注册表改键不会自动反映到已挂载的弹窗上，也无法表达
/// 「命中了但这次不消费」（见下面两个 `continue` 的注释）；弹窗是短生命周期、按键面
/// 也窄，这两条限制在那里可以接受，在整页主通道上则不行——那正是主通道改成 press-time
/// 的原因。[exclude] 让调用点摘掉会破坏弹窗自身的动作（Esc / 全屏 / 打开字幕列表…）。
Map<ShortcutActivator, VoidCallback> buildVideoPlayerShortcutsFromRegistry(
  FushiShortcutRegistry registry,
  VideoPlayerShortcutActions actions, {
  Set<ShortcutAction> exclude = const <ShortcutAction>{},
}) {
  final Map<ShortcutAction, VoidCallback> callbacks = videoActionCallbacks(
    actions,
  );
  final Map<ShortcutActivator, VoidCallback> result =
      <ShortcutActivator, VoidCallback>{};
  for (final MapEntry<ShortcutAction, VoidCallback> entry
      in callbacks.entries) {
    final ShortcutAction action = entry.key;
    // 调用点可排除个别动作（如字幕对轴弹窗复用本 map 时排除 Escape / 全屏 / 打开字幕列表 /
    // 沉浸锁，避免它们拦掉弹窗自身的关闭或在弹窗后面改变布局）。
    if (exclude.contains(action)) continue;
    // 这两个动作**永远不进 activator 表**，因为它们要表达的语义 [SingleActivator]
    // 根本表达不了；两者都由主通道 [resolveVideoKeyboardShortcut] 在 press-time 处理。
    //
    // · videoHoldSpeed：按住加速 / 松开恢复需要 keyup 边沿，activator 只有按下沿。
    // · videoEnterCaret（默认 Enter）：需要「命中了绑定键但仍然放行」——Enter 是本
    //   app 唯一的焦点确认键（裸空格已被中和成 DoNothingIntent，见
    //   `global_navigation.dart`），焦点落在弹窗按钮上时必须继续上浮到
    //   Enter→ActivateIntent。[CallbackShortcuts] 一旦匹配就无条件 handled，回调里
    //   再怎么判断也收不回这次消费。
    if (action == ShortcutAction.videoHoldSpeed) continue;
    if (action == ShortcutAction.videoEnterCaret) continue;
    final bool includeRepeats = !kVideoPressEdgeOnlyActions.contains(action);
    for (final binding in registry.bindingsFor(action).keyboardBindings) {
      // Last writer wins if two actions share a key; the settings UI's conflict
      // check prevents users from creating that within the video scope, and the
      // defaults are collision-free.
      result[binding.toActivator(includeRepeats: includeRepeats)] = entry.value;
    }
  }
  return result;
}

/// 字级选词光标会话的「暂停 → 再播放」迁移追踪（videoEnterCaret）。
///
/// 光标必须在暂停下工作（activeCues 随播放每帧重算，不暂停必失锚），所以「外部
/// 恢复播放」（用户按空格 / 触屏点画面 / 自动连播）就是「用户不想选词了」，光标
/// 应当自动退出。判据不能只看 `playing == true`——进光标那一下的 pause 是
/// fire-and-forget，还没落地时也是 playing，会当场自退。
///
/// 因此必须先见过一次暂停、再见到播放才算迁移。要害在**初值**：视频本来就是暂停
/// 态时进光标，不会调 pause、播放态不翻转、播放器也就不再通知，「见过暂停」这个
/// 标记如果初始化成 false 就**永远置不上位**，自动退出在这条路径上永久失效
/// （用户按空格续播后光标还活着、方向键继续被吞）。把初值绑进构造函数，让
/// 「进入时是否已暂停」成为类型契约的一部分，这个特殊情况就不存在了。
class SubtitleCaretPauseTracker {
  SubtitleCaretPauseTracker({required bool playingAtEntry})
    : _sawPaused = !playingAtEntry;

  bool _sawPaused;

  /// 已观测到暂停生效（进入时本就暂停，或进入时的 fire-and-forget pause 已落地）。
  bool get sawPaused => _sawPaused;

  /// 喂一次播放器 tick，返回**是否应自动退出光标**。
  bool onTick({required bool playing}) {
    if (!playing) {
      _sawPaused = true;
      return false;
    }
    return _sawPaused;
  }
}

/// 按住临时倍速键盘状态机的单步结论（[resolveHoldSpeedKeyTransition]）。
enum HoldSpeedKeyTransition {
  /// 命中绑定的 keydown：进入临时倍速并记录触发键。
  engage,

  /// 按住期间的重复/重入事件：消费掉、状态不变（阻止 OS key-repeat 冒泡成别的行为）。
  swallow,

  /// 触发键的 keyup：恢复原速并清空触发键。
  release,

  /// 与按住倍速无关：不消费，交回既有解析路径。
  none,
}

/// 按住临时倍速的键盘状态机（纯函数，供视频页最外层 Focus.onKeyEvent 调用与单测）。
///
/// 语义与手机长按画面一致：按下进入临时倍速、松开恢复。SingleActivator 只有按下
/// 边沿，表达不了「松开」，故本动作不进 CallbackShortcuts activator 表（见
/// [buildVideoPlayerShortcutsFromRegistry] 的跳过分支），按下/松开都在这里判定。
///
/// [activeTriggerKey] 非空 = 正在按住中。keyup/repeat 只按**触发键本身**识别、
/// 不看修饰键——用户按住期间松开修饰键时 keyup 仍能命中，绝不把倍速卡在加速态。
/// [matchesHoldSpeedBinding] 是 keydown 是否命中注册表绑定（[keyDownMatchesHoldSpeed]），
/// 非 keydown 事件传什么都不影响结论。
HoldSpeedKeyTransition resolveHoldSpeedKeyTransition({
  required KeyEvent event,
  required LogicalKeyboardKey? activeTriggerKey,
  required bool matchesHoldSpeedBinding,
}) {
  final HoldSpeedEdge edge;
  if (event is KeyUpEvent) {
    edge = HoldSpeedEdge.release;
  } else if (event is KeyRepeatEvent) {
    edge = HoldSpeedEdge.repeat;
  } else if (event is KeyDownEvent) {
    edge = HoldSpeedEdge.press;
  } else {
    return HoldSpeedKeyTransition.none;
  }
  return resolveHoldSpeedTransition<LogicalKeyboardKey>(
    edge: edge,
    trigger: event.logicalKey,
    activeTrigger: activeTriggerKey,
    matchesHoldSpeedBinding: matchesHoldSpeedBinding,
  );
}

/// 一次输入在「按住临时倍速」状态机里的边沿。
enum HoldSpeedEdge { press, repeat, release }

/// 按住临时倍速的状态机本体，与输入设备无关：键盘的触发物是逻辑键，手柄的是
/// [GamepadButton]（BUG-3330：手柄此前没有松开沿，只能退化成点按翻转，用户报「长按也
/// 只被当成一次点按」）。两条通道共用这一份判据，按下 / 重复 / 松开的语义逐字一致。
///
/// [activeTrigger] 非空 = 正在按住中。重复 / 松开只认**触发物本身**；按住期间同一触发物
/// 的再次按下（个别平台把重复报成按下、桌面手柄 D-pad 的自动重复也是按下）照旧消费；
/// 其它触发物不接管。[matchesHoldSpeedBinding] 只在空闲态的按下沿有意义。
HoldSpeedKeyTransition resolveHoldSpeedTransition<T extends Object>({
  required HoldSpeedEdge edge,
  required T trigger,
  required T? activeTrigger,
  required bool matchesHoldSpeedBinding,
}) {
  final bool isActiveTrigger = activeTrigger == trigger;
  switch (edge) {
    case HoldSpeedEdge.release:
      return isActiveTrigger
          ? HoldSpeedKeyTransition.release
          : HoldSpeedKeyTransition.none;
    case HoldSpeedEdge.repeat:
      return isActiveTrigger
          ? HoldSpeedKeyTransition.swallow
          : HoldSpeedKeyTransition.none;
    case HoldSpeedEdge.press:
      if (activeTrigger != null) {
        return isActiveTrigger
            ? HoldSpeedKeyTransition.swallow
            : HoldSpeedKeyTransition.none;
      }
      return matchesHoldSpeedBinding
          ? HoldSpeedKeyTransition.engage
          : HoldSpeedKeyTransition.none;
  }
}

/// 快进键「短按快进、长按临时倍速」（用户请求，对齐 B 站网页播放器）：按住超过这个
/// 时长仍未松开，就进入临时倍速；在它之前松开算短按，松开时快进一次。
const Duration kVideoSeekForwardHoldThreshold = Duration(milliseconds: 350);

/// 快进键按下之后，后续按键事件在「短按 / 长按」状态机里的结论
/// （[resolveSeekForwardTapHoldFollowUp]）。
enum SeekForwardTapHoldTransition {
  /// 与这次按住无关：不消费，交回既有解析路径。
  none,

  /// 按住期间的重复沿（或个别平台报成按下的重复）：消费、什么都不做——不能再让
  /// OS key-repeat 冒泡成连发快进。
  swallow,

  /// 阈值前松开：是一次短按，执行一次快进。
  tapSeek,

  /// 已进入临时倍速后松开：恢复原速，不快进。
  releaseHold,
}

/// 快进键按下沿已被接管（[pendingKey] 非空）后，后续事件的判定（纯函数，供视频页
/// 最外层 Focus.onKeyEvent 调用与单测）。
///
/// 只认**触发键本身**、不看修饰键：按住期间松开修饰键时 keyup 仍能命中，绝不把倍速
/// 卡在加速态（与 [resolveHoldSpeedTransition] 同一条原则）。[holdEngaged] 为 true 表示
/// 阈值已到、这次按住真的接管了临时倍速。
SeekForwardTapHoldTransition resolveSeekForwardTapHoldFollowUp({
  required KeyEvent event,
  required LogicalKeyboardKey? pendingKey,
  required bool holdEngaged,
}) {
  if (pendingKey == null || event.logicalKey != pendingKey) {
    return SeekForwardTapHoldTransition.none;
  }
  if (event is KeyUpEvent) {
    return holdEngaged
        ? SeekForwardTapHoldTransition.releaseHold
        : SeekForwardTapHoldTransition.tapSeek;
  }
  return SeekForwardTapHoldTransition.swallow;
}

/// keydown 是否命中注册表里 [ShortcutAction.videoHoldSpeed] 的键盘绑定。
///
/// 修饰键取 [HardwareKeyboard] 实时状态（与 SingleActivator 同口径）；physicalKey
/// 透传给 [FushiShortcutRegistry.resolveKeyboard] 供 IME 改写回退（TODO-847）。
/// [hasEditableFocus] 为 true 时按**与主通道同一条** [editableFocusClaimsKey] 判：文本框
/// 自己会用的键让位（默认裸 E 正是这一类，输入时不会误触加速），它用不上的硬修饰组合
/// 照常命中。这条通道排在主通道之前，判据必须与主通道同源，否则两条路径会在同一个键上
/// 给出相反答案。
bool keyDownMatchesHoldSpeed(
  FushiShortcutRegistry registry,
  KeyDownEvent event, {
  required bool hasEditableFocus,
}) {
  final Set<ModifierKey> modifiers = currentKeyboardModifiers(
    HardwareKeyboard.instance,
  );
  if (hasEditableFocus &&
      editableFocusClaimsKey(
        logicalKey: event.logicalKey,
        modifiers: modifiers,
      )) {
    return false;
  }
  return registry.resolveKeyboard(
        event.logicalKey,
        modifiers: modifiers,
        scope: ShortcutScope.video,
        physicalKey: event.physicalKey,
      ) ==
      ShortcutAction.videoHoldSpeed;
}

/// 手柄重设计 P3：浮层面板（字幕列表 / 剧集轨 / 侧栏）打开时**让位给通用焦点导航**
/// 的按钮集合——D-pad 移焦、A 激活聚焦行（视频页把这些按钮直接交回 GamepadService
/// 兜底，而不是解析成音量 / seek / 播放暂停）。其余按钮照常解析 video scope
/// （LB/RB seek、Y 下一句等在面板开着时仍可用），B 经 universal globalBack 走既有
/// 逐级退出阶梯关面板。
bool isVideoPanelFocusNavButton(GamepadButton button) {
  switch (button) {
    case GamepadButton.dpadUp:
    case GamepadButton.dpadDown:
    case GamepadButton.dpadLeft:
    case GamepadButton.dpadRight:
    case GamepadButton.a:
      return true;
    default:
      return false;
  }
}

/// [isVideoPanelFocusNavButton] 的**键盘对应物**：浮层面板（剧集轨 / 侧栏；字幕
/// 列表不领焦点，见 BUG-2040）持焦时让位给 Flutter 通用焦点遍历的按键。
///
/// D-pad 四向 ↔ 裸方向键，一一对应。手柄那侧的 A（激活聚焦行）在键盘侧是 Enter，
/// 它绑着 [ShortcutAction.videoEnterCaret]，由「视频画面**精确**持焦才算选词键」
/// 那条 contextual 判据天然让位（面板持焦时画面必不持焦），不必在这里重复列一遍。
///
/// 让位只对**不带硬修饰**（Ctrl/Alt/Meta）的方向键成立：Ctrl+←/→（上/下一句字幕）、
/// Ctrl+Shift+←/→（字幕偏移对齐）是明确的视频动作，面板开着时照常执行。Shift 不算硬
/// 修饰（Shift+方向键在列表里是扩选，仍归焦点遍历），用的是与
/// [videoCaretKeyboardTakesPrecedence] / [editableFocusClaimsKey] 同一条
/// [hasHardModifier]。这条判据与「焦点确实已不在画面上」一起由调用方
/// [resolveVideoKeyboardShortcut] 施加。
bool isVideoPanelFocusNavKey(LogicalKeyboardKey key) {
  return key == LogicalKeyboardKey.arrowUp ||
      key == LogicalKeyboardKey.arrowDown ||
      key == LogicalKeyboardKey.arrowLeft ||
      key == LogicalKeyboardKey.arrowRight;
}

/// 一次按键在视频页键盘通道里的去向（[resolveVideoKeyboardShortcut] 的判决）。
enum VideoKeyboardDispatch {
  /// 本层**不消费**，事件继续冒泡。涵盖：未绑定、文本框持焦、面板持焦时的裸方向键、
  /// press-edge-only 动作的重复事件、以及「命中了绑定键但按 contextual 判据应放行」
  /// （videoEnterCaret 在画面不持焦时）。
  ignore,

  /// 执行 [VideoKeyboardResolution.action] 并消费。
  run,

  /// 命中了某个视频动作，但有可见词典浮层：先关顶层浮层并消费（BUG-924）。
  dismissPopup,

  /// 消费掉但**不执行**：命中了一个「长按不该连发」的动作的重复沿。
  ///
  /// 与 [ignore] 的区别是这次按键必须被吃掉。放行会漏给 WidgetsApp 默认的
  /// space→ActivateIntent，长按空格就变成连点激活当前焦点控件——全局
  /// `_neutralizeBareSpace` 只把**按下沿**中和成 DoNothingIntent，挡不住重复沿。
  ///
  /// 这是旧 `PageSpaceOverrideDecision.swallowRepeat` 的等价物。press-time 判决把
  /// 「不消费」升成一等结论时必须把它一并带上，否则就是拿「命中但不消费」顶替
  /// 「消费但不做」，两者在冒泡语义上根本不是一回事。
  swallowRepeat,
}

/// [resolveVideoKeyboardShortcut] 的判决 + 命中的动作。
@immutable
class VideoKeyboardResolution {
  const VideoKeyboardResolution(this.dispatch, [this.action]);

  final VideoKeyboardDispatch dispatch;

  /// 仅 [VideoKeyboardDispatch.run] 时非空。
  final ShortcutAction? action;

  static const VideoKeyboardResolution ignored = VideoKeyboardResolution(
    VideoKeyboardDispatch.ignore,
  );
  static const VideoKeyboardResolution dismissPopup = VideoKeyboardResolution(
    VideoKeyboardDispatch.dismissPopup,
  );
  static const VideoKeyboardResolution swallowedRepeat =
      VideoKeyboardResolution(VideoKeyboardDispatch.swallowRepeat);

  @override
  bool operator ==(Object other) =>
      other is VideoKeyboardResolution &&
      other.dispatch == dispatch &&
      other.action == action;

  @override
  int get hashCode => Object.hash(dispatch, action);

  @override
  String toString() => 'VideoKeyboardResolution($dispatch, $action)';
}

/// 当前物理修饰键状态（与 [SingleActivator] 同口径），供 press-time 解析取值。
Set<ModifierKey> currentKeyboardModifiers(HardwareKeyboard keyboard) {
  return <ModifierKey>{
    if (keyboard.isControlPressed) ModifierKey.ctrl,
    if (keyboard.isShiftPressed) ModifierKey.shift,
    if (keyboard.isAltPressed) ModifierKey.alt,
    if (keyboard.isMetaPressed) ModifierKey.meta,
  };
}

/// 「硬修饰键」= Ctrl / Alt / Meta。**Shift 不算**。
///
/// 视频页有两个会临时抢走键盘的模态输入宿主——字级选词光标与文本框——「这次按键归
/// 宿主还是归视频通道」用的是同一条线：宿主只认领**不带硬修饰**的键。理由两边一致：
/// 裸键与 Shift 组合是宿主的正常输入（移动光标 / Shift+Tab 后退一字 / 打大写字母），
/// 而 Ctrl/Alt/Meta 组合从来不是「输入一个字符」，那是命令。面板持焦时的方向键让位
/// （[isVideoPanelFocusNavKey]）同理。
///
/// 两个宿主之间**只有一处差异，且是宿主自身能力的差异、不是第二套模型**：文本框对一小
/// 撮硬修饰组合另有用途（Ctrl+←/→ 按词移动、Ctrl+A/C/V/X/Z 编辑），那份清单在
/// [isTextEditingCombination]；光标那份是空集，所以它不需要第二个判据。
bool hasHardModifier(Set<ModifierKey> modifiers) {
  return modifiers.contains(ModifierKey.ctrl) ||
      modifiers.contains(ModifierKey.alt) ||
      modifiers.contains(ModifierKey.meta);
}

/// 文本框在**带硬修饰**时仍会自己消费的键。
///
/// 这不是「所有能在文本框里按的键」，而是 Flutter 桌面端 `DefaultTextEditingShortcuts`
/// 真正注册了 Ctrl/Alt/Meta 组合的那一小撮：按词 / 按行移动与扩选（方向键、Home/End）、
/// 按词删除（Backspace/Delete）、剪贴板与撤销重做（A/C/V/X/Z/Y）。
///
/// 为什么必须显式列出来，而不是「有硬修饰就一律归视频」：video scope 的 Ctrl+←/→ 是
/// 「上/下一句字幕」。不排除的话，用户在 mpv.conf 编辑框 / 弹幕规则框 / 侧栏搜索框里按
/// Ctrl+← 就不再是按词左移而是跳字幕——那是**新造**的回归（旧实现里文本框根本够不到那张
/// 表）。反过来 Ctrl+Enter（制卡）、Ctrl+F（字幕列表搜索）、Ctrl+D（收藏句子）不在表里，
/// 文本框对它们没有任何用途，交回视频通道才是对的。
///
/// 判据只看**逻辑键**、不看按的是哪个修饰键：macOS 的 Meta+←/A/C/V 与 Windows/Linux 的
/// Ctrl+… 是同一批键，一份清单同时覆盖两端。
bool isTextEditingCombination(LogicalKeyboardKey key) {
  return key == LogicalKeyboardKey.arrowLeft ||
      key == LogicalKeyboardKey.arrowRight ||
      key == LogicalKeyboardKey.arrowUp ||
      key == LogicalKeyboardKey.arrowDown ||
      key == LogicalKeyboardKey.home ||
      key == LogicalKeyboardKey.end ||
      key == LogicalKeyboardKey.backspace ||
      key == LogicalKeyboardKey.delete ||
      key == LogicalKeyboardKey.keyA ||
      key == LogicalKeyboardKey.keyC ||
      key == LogicalKeyboardKey.keyV ||
      key == LogicalKeyboardKey.keyX ||
      key == LogicalKeyboardKey.keyY ||
      key == LogicalKeyboardKey.keyZ;
}

/// 文本框持焦时，这次按键是否归**文本框**（= 视频键盘通道必须整条让位）。
///
/// BUG-962 的本体是第一条：不带硬修饰的键一律让位——裸空格、裸字母、裸方向键、
/// Shift+字母（打大写）、Shift+方向键（扩选）全在内。少了它就是在 mpv.conf 多行框里
/// 打一个 `f` 直接切全屏。
///
/// 第二条只在带硬修饰时才问：那是不是文本框自己也要用的组合（[isTextEditingCombination]）。
/// 两条合起来正好是「宿主认领它用得上的键，用不上的交回视频」，与
/// [videoCaretKeyboardTakesPrecedence] 同一个模型（光标那侧第二条恒为假）。
bool editableFocusClaimsKey({
  required LogicalKeyboardKey logicalKey,
  required Set<ModifierKey> modifiers,
}) {
  if (!hasHardModifier(modifiers)) return true;
  return isTextEditingCombination(logicalKey);
}

/// 字级选词光标激活期，一次键盘事件是否**先于注册表解析**交给光标路由
/// （`ReaderCaretRouter.decideKeyboard`）。
///
/// 选词是模态操作：激活期的裸方向键是移动光标，不是 seek / 调音量。但**带硬修饰
/// （Ctrl/Alt/Meta）的组合键不是光标键**——Ctrl+←/→ 是上/下一句字幕、Ctrl+Shift+←/→
/// 是字幕偏移对齐，光标激活时照常执行（跳句后页面会自动重锚）。Shift 不算硬修饰：
/// 它是光标语义的一部分（Shift+Tab = 后退一字，与阅读器一致），透传给光标路由。
/// 判据就是共享的 [hasHardModifier]——与文本框那侧同一条线；光标不像文本框那样对硬
/// 修饰组合另有用途，所以这里不需要 [isTextEditingCombination] 那份清单。
///
/// 方案 D 之前这条豁免写在套在 media_kit 表外面的 caret 守卫里，键盘通道合并为一条
/// 之后搬到这里。少了它，光标一开 Ctrl+← 就变成「光标左移一字」。
bool videoCaretKeyboardTakesPrecedence({
  required KeyEvent event,
  required Set<ModifierKey> modifiers,
  required bool caretActive,
  required bool hasEditableFocus,
}) {
  if (!caretActive) return false;
  if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
  if (hasEditableFocus) return false;
  return !hasHardModifier(modifiers);
}

/// 给仍使用 activator 表的网页视频页增加「词典浮层优先关闭」语义。
///
/// 原生视频页已经改为 [resolveVideoKeyboardShortcut] 的页级 press-time 单通道，不再
/// 调用本函数；网页视频页仍持有短生命周期的 [CallbackShortcuts] 表，因此继续复用
/// 这个无页面依赖的包装器。浮层可见时只关闭顶层浮层并消费按键，否则执行原动作。
///
/// 与主通道的两处**有意**差异（网页视频页那张表的形状决定的，不要照抄原生页语义）：
/// ① 无条件包住表里**每一个** activator，没有制卡豁免——`popupMineEntry` 不在
///    [videoActionCallbacks] 里，那张表里根本没有制卡键可豁免；
/// ② 只作用于表里已有的键，未绑定的键不进表、也就不会被吞。
/// 回归覆盖在 `test/media/video/web_video_popup_dismiss_guard_test.dart`。
Map<ShortcutActivator, VoidCallback> guardVideoShortcutsWithPopupDismiss(
  Map<ShortcutActivator, VoidCallback> base, {
  required bool Function() isPopupVisible,
  required VoidCallback dismissPopup,
}) {
  return base.map(
    (ShortcutActivator activator, VoidCallback callback) =>
        MapEntry(activator, () {
          if (isPopupVisible()) {
            dismissPopup();
            return;
          }
          callback();
        }),
  );
}

/// 视频页键盘通道的 **press-time 解析**：每次按键当场问注册表要动作，与手柄通道
/// （[FushiShortcutRegistry.resolveGamepad] → [videoActionCallbacks] 派发）同构。
///
/// 为什么不是一张 activator 表：[CallbackShortcuts] 一旦 activator 匹配就**无条件**
/// 返回 handled，表达不了「命中了但这次不该消费」。视频页恰恰有三处必须这么表达——
/// 按住倍速要 keyup 边沿、Enter 在 chrome 持焦时要放行给焦点确认、面板持焦时裸方向键
/// 要让位给焦点遍历——旧实现只能靠「把这些动作从表里剔除 + 在别处另写一条路径」绕开，
/// 每绕一次就多一个特例分支和一处真相源。press-time 解析让「不消费」成为一等结论，
/// 三个特例收敛回同一个判决函数。build 时冻结的另一个毛病也一并消失：全屏路由的
/// `pageBuilder` 只跑一次，冻结的表在那条路径上会陈旧，press-time 永远读当前注册表。
///
/// 纯函数（[modifiers] 由调用方用 [currentKeyboardModifiers] 取），无页面依赖，可单测。
/// 判据顺序即优先级，逐条都对应一条既有语义，改动顺序会改行为。
VideoKeyboardResolution resolveVideoKeyboardShortcut(
  FushiShortcutRegistry registry,
  KeyEvent event, {
  required Set<ModifierKey> modifiers,
  required bool hasEditableFocus,
  required bool hasVisiblePopup,
  required bool videoSurfaceHoldsFocus,
  required bool videoNavigablePanelOpen,
}) {
  // 只解析按下 / 重复沿。keyup 属于按住倍速状态机（页面在本函数之前一层处理）。
  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
    return VideoKeyboardResolution.ignored;
  }
  // 文本框持焦（含 IME composing）：文本框认领的键整条通道让位，一个视频动作都不解析。
  // 判据是 [editableFocusClaimsKey]——与选词光标那侧同一条修饰键模型：不带硬修饰的键
  // 全让（BUG-962 的本体），带硬修饰的只让文本框自己也要用的那一小撮编辑组合。
  if (hasEditableFocus &&
      editableFocusClaimsKey(
        logicalKey: event.logicalKey,
        modifiers: modifiers,
      )) {
    return VideoKeyboardResolution.ignored;
  }

  // 手柄重设计 P3 的键盘对应物：可导航面板打开、且焦点确实已不在画面上时，不带硬修饰
  // 的方向键让位给通用焦点遍历（见 [isVideoPanelFocusNavKey]）。必须在解析之前——方向
  // 键在注册表里绑着 seek / 音量，解析之后再让位就等于「先执行再后悔」。
  //
  // `!videoSurfaceHoldsFocus` 这一半不是冗余：让位的**理由**是「焦点在面板里、方向键
  // 此刻是在面板内选行」。今天这个前提由**另一个模块**的门控间接成立（页面的
  // `_canOwnVideoFocus` 在面板打开时不抢焦），本函数拿不到任何保证。那条门控一改，
  // 面板开着而焦点仍在画面上时裸方向键就既不移焦、也不 seek——静默失效，没有任何报错。
  // 把前提就地判掉，这个远程依赖就不存在了。
  if (videoNavigablePanelOpen &&
      !videoSurfaceHoldsFocus &&
      !hasHardModifier(modifiers) &&
      isVideoPanelFocusNavKey(event.logicalKey)) {
    return VideoKeyboardResolution.ignored;
  }

  final ShortcutAction? action = _resolveVideoKeyboardAction(
    registry,
    event,
    modifiers,
  );
  if (action == null) return VideoKeyboardResolution.ignored;

  // 长按不连发的动作：重复沿不消费（等价旧表的 includeRepeats:false）。
  if (event is KeyRepeatEvent && kVideoPressEdgeOnlyActions.contains(action)) {
    return VideoKeyboardResolution.ignored;
  }

  // 播放/暂停的重复沿：消费但不重复执行（旧 PageSpaceOverrideDecision.swallowRepeat）。
  // 这里不能像上面那样返回 ignored：放行会漏给 WidgetsApp 默认的
  // space→ActivateIntent，长按空格变成连点激活当前焦点控件；返回 run 则是按 OS
  // 重复率连点播放/暂停。两个都不对，所以必须是「消费但不做」。
  if (event is KeyRepeatEvent &&
      action == ShortcutAction.videoTogglePlayPause) {
    return VideoKeyboardResolution.swallowedRepeat;
  }

  // 按住临时倍速：keyup 边沿语义，由页面的状态机独占（本函数之前一层已消费按下沿）。
  if (action == ShortcutAction.videoHoldSpeed) {
    return VideoKeyboardResolution.ignored;
  }

  // 制卡（popupMineEntry）必须绕开下面那条「浮层可见 → 先关浮层」：它恰恰只在浮层
  // 可见时才有意义，被守卫吃掉就永远制不了卡（旧实现靠「合并在守卫之后」达到同样
  // 效果）。浮层不可见时照旧消费成 no-op（执行体自带 idx<0 早返回）。
  if (action == ShortcutAction.popupMineEntry) {
    return const VideoKeyboardResolution(
      VideoKeyboardDispatch.run,
      ShortcutAction.popupMineEntry,
    );
  }

  // 进入字级选词光标：命中绑定键（默认 Enter）但**画面不精确持焦**时必须放行，让
  // Enter 继续上浮到 WidgetsApp 的 Enter→ActivateIntent，否则控制条 / 面板上每个
  // 按钮的焦点确认被整片吃掉。浮层可见优先于焦点判据（与旧 decideVideoEnterCaretKey
  // 的分支顺序一致）。
  if (action == ShortcutAction.videoEnterCaret) {
    if (hasVisiblePopup) return VideoKeyboardResolution.dismissPopup;
    if (!videoSurfaceHoldsFocus) return VideoKeyboardResolution.ignored;
  }

  // BUG-924：浮层可见时任一已绑视频键先关顶层浮层，不穿透去控制后面的视频。
  if (hasVisiblePopup) return VideoKeyboardResolution.dismissPopup;
  return VideoKeyboardResolution(VideoKeyboardDispatch.run, action);
}

/// 按键 → 动作的查表部分（[resolveVideoKeyboardShortcut] 内部）。
///
/// 解析顺序 = 旧 activator 表的写入优先级：制卡键最后写入、覆盖同键的视频动作，故这里
/// 最先查；video scope 未命中才落到 universal（globalBack 的逐级退出），与手柄
/// [FushiShortcutRegistry.resolveGamepad] 的两段式兜底逐字对应。
ShortcutAction? _resolveVideoKeyboardAction(
  FushiShortcutRegistry registry,
  KeyEvent event,
  Set<ModifierKey> modifiers,
) {
  final InputBinding target = InputBinding(
    key: event.logicalKey,
    modifiers: modifiers,
  );
  for (final InputBinding binding
      in registry.bindingsFor(ShortcutAction.popupMineEntry).keyboardBindings) {
    if (binding == target) return ShortcutAction.popupMineEntry;
  }
  return registry.resolveKeyboard(
        event.logicalKey,
        modifiers: modifiers,
        scope: ShortcutScope.video,
        physicalKey: event.physicalKey,
      ) ??
      registry.resolveKeyboard(
        event.logicalKey,
        modifiers: modifiers,
        scope: ShortcutScope.universal,
        physicalKey: event.physicalKey,
      ) ??
      _resolveGlobalToggleFullscreen(registry, event, modifiers);
}

/// global scope 里**只**认领全屏键（BUG-2462）：视频页要把 F11 接成自己的全屏切换，
/// 其余 global 动作（翻页滚动、右键菜单……）照旧留给 app 根处理，不在这里截胡。
ShortcutAction? _resolveGlobalToggleFullscreen(
  FushiShortcutRegistry registry,
  KeyEvent event,
  Set<ModifierKey> modifiers,
) {
  final ShortcutAction? action = registry.resolveKeyboard(
    event.logicalKey,
    modifiers: modifiers,
    scope: ShortcutScope.global,
    physicalKey: event.physicalKey,
  );
  return action == ShortcutAction.globalToggleFullscreen ? action : null;
}
