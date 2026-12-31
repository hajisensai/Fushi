import 'package:flutter/services.dart' hide ModifierKey;
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';

class ShortcutDefaults {
  ShortcutDefaults._();

  static Map<ShortcutAction, ShortcutBindingSet> forPlatform(
    TargetPlatform platform,
  ) {
    switch (platform) {
      case TargetPlatform.macOS:
        return _macOS;
      case TargetPlatform.android:
        return _mobile;
      case TargetPlatform.iOS:
        return _iOS;
      case TargetPlatform.windows:
      case TargetPlatform.linux:
      case TargetPlatform.fuchsia:
        return _desktop;
    }
  }

  static ShortcutBindingSet _kb(
    List<InputBinding> keyboard, [
    List<GamepadBinding> gamepad = const [],
  ]) =>
      ShortcutBindingSet(keyboardBindings: keyboard, gamepadBindings: gamepad);

  static InputBinding _key(
    LogicalKeyboardKey key, [
    Set<ModifierKey> modifiers = const {},
  ]) => InputBinding(key: key, modifiers: modifiers);

  static const _gRB = GamepadBinding(GamepadButton.rb);
  static const _gLB = GamepadBinding(GamepadButton.lb);
  static const _gLT = GamepadBinding(GamepadButton.lt);
  static const _gRT = GamepadBinding(GamepadButton.rt);
  static const _gB = GamepadBinding(GamepadButton.b);
  static const _gX = GamepadBinding(GamepadButton.x);
  static const _gY = GamepadBinding(GamepadButton.y);
  static const _gDpadRight = GamepadBinding(GamepadButton.dpadRight);
  static const _gDpadLeft = GamepadBinding(GamepadButton.dpadLeft);
  static const _gDpadUp = GamepadBinding(GamepadButton.dpadUp);
  static const _gDpadDown = GamepadBinding(GamepadButton.dpadDown);
  static const _gA = GamepadBinding(GamepadButton.a);
  static const _gL3 = GamepadBinding(GamepadButton.thumbLeft);
  static const _gR3 = GamepadBinding(GamepadButton.thumbRight);
  // TODO-1342：视频播放器手柄映射用到的额外按钮常量。
  static const _gStart = GamepadBinding(GamepadButton.start);
  // Select（Xbox View / PS Create / Switch −）：查词弹窗开关目录。
  static const _gSelect = GamepadBinding(GamepadButton.select);
  // 右摇杆横推虚拟键：只给手柄查词模式（controllerLookup）用，其它 scope 不绑。
  static const _gRsLeft = GamepadBinding(GamepadButton.rightStickLeft);
  static const _gRsRight = GamepadBinding(GamepadButton.rightStickRight);

  static final Map<ShortcutAction, ShortcutBindingSet> _desktop = {
    ShortcutAction.readerPageForward: _kb(
      [
        _key(LogicalKeyboardKey.pageDown),
        _key(LogicalKeyboardKey.arrowRight),
        _key(LogicalKeyboardKey.arrowDown),
        _key(LogicalKeyboardKey.space),
      ],
      [_gRB, _gDpadRight],
    ),
    ShortcutAction.readerPageBackward: _kb(
      [
        _key(LogicalKeyboardKey.pageUp),
        _key(LogicalKeyboardKey.arrowLeft),
        _key(LogicalKeyboardKey.arrowUp),
        _key(LogicalKeyboardKey.space, {ModifierKey.shift}),
      ],
      [_gLB, _gDpadLeft],
    ),
    // 底栏开关只负责「打开/切换」底栏，键盘走 M（Esc 已让位给 readerDismissDict
    // 的「返回」语义，见下）；手柄走 Y。Esc 不再绑这里，避免与 readerDismissDict
    // 双绑同一键、被枚举顺序抢成「切底栏」而永远退不出书。
    ShortcutAction.readerToggleChrome: _kb(
      [_key(LogicalKeyboardKey.keyM)],
      [_gY],
    ),
    // TODO-728：一键打开阅读器设置菜单（_showAppearanceSheet）。键盘默认 T，
    // 在 reader 界面（reader+audiobook）里未被占用，避开 M / 方向 /
    // PageUp/Down / Enter 系 / Ctrl+方向 / Ctrl+Space。手柄留空——reader 组手柄键
    // 已被翻页/查词/句子导航占满，再绑会与分派计划冲突；用户可在设置里自绑。
    ShortcutAction.readerOpenMenu: _kb([_key(LogicalKeyboardKey.keyT)]),
    // TODO-1309①：一键打开阅读器「导航」界面直达 location 子页。键盘默认 Ctrl+F。
    // reader+audiobook 界面内 Ctrl+F 未被占用；home 组的 homeFocusSearch 同绑
    // Ctrl+F 但属不同界面（分派计划互不包含），不构成冲突。手柄留空（reader
    // 组手柄键已被翻页/查词/句子导航占满，用户可自绑）。
    ShortcutAction.readerOpenNavigation: _kb([
      _key(LogicalKeyboardKey.keyF, {ModifierKey.ctrl}),
    ]),
    // 工具栏三入口：G 画廊 / I 统计 / B 有声书。reader+audiobook 界面内未被
    // 占用（M 底栏、T 菜单、Ctrl+F 导航、方向 / PageUp/Down / Enter 系已占）。手柄
    // 留空，用户可自绑。
    ShortcutAction.readerOpenGallery: _kb([_key(LogicalKeyboardKey.keyG)]),
    ShortcutAction.readerOpenStatistics: _kb([_key(LogicalKeyboardKey.keyI)]),
    ShortcutAction.readerOpenAudiobook: _kb([_key(LogicalKeyboardKey.keyB)]),
    // 停 / 续阅读统计计时：键盘默认 P（reader+audiobook 界面内未被占用；
    // video 组的 P 是播放/暂停，属不同组、绝不同时激活）。手柄留空，用户可自绑。
    ShortcutAction.readerToggleStudyClock: _kb([_key(LogicalKeyboardKey.keyP)]),
    // 「只关词典、绝不退出」的可选专用动作：**默认空绑定**。
    //
    // Esc 已交给 universal 的 globalBack（一键阶梯：有词典先关词典、没词典才退书），
    // 这里再默认绑 Esc 就会在 reader scope 先命中、把退书永久遮蔽掉——正是本次统一
    // 之前「设置页写着退书是 Ctrl+W、实际 Esc 靠全局硬编码兜底」的那种双轨。留空
    // 而不是删掉动作：把它绑到鼠标侧键就能「关词典但不退出」（BUG-1071 的鼠标通道
    // 唯一消费者）。老用户若自己改过它，schema v8 迁移保留其自定义（见 registry）。
    ShortcutAction.readerDismissDict: const ShortcutBindingSet(),

    // R3 toggles furigana (gamepad-only; keyboard furigana stays in settings).
    ShortcutAction.readerToggleFurigana: _kb([], [_gR3]),
    // Reader lookup/card actions now live in the remappable registry instead
    // of being only hard-wired in the page. Enter/A keep the old "activate at
    // cursor" feel; Shift+Enter is an explicit plain lookup; Ctrl+Enter mines
    // the top dictionary popup entry when one is visible.
    // 手柄查词统一（2026-11-22）后两者都只有键盘通道（手柄走 ControllerLookupMode）。
    ShortcutAction.readerLookupAtCursor: _kb([_key(LogicalKeyboardKey.enter)]),
    ShortcutAction.readerShiftLookup: _kb([
      _key(LogicalKeyboardKey.enter, {ModifierKey.shift}),
    ]),
    ShortcutAction.readerCreateCardFromPopup: _kb([
      _key(LogicalKeyboardKey.enter, {ModifierKey.ctrl}),
    ]),
    // TODO-700 T7：进入选字查词光标，默认键盘 Enter。与 readerLookupAtCursor 同绑
    // Enter 是有意的并行别名（前者「进光标」、后者「进光标后查词/激活」）；
    // enter-trigger 经 bindingsFor(readerEnterCaret) 谓词查询，不经 resolve，
    // 故无枚举顺序歧义，分派计划在 reader 层登记为有意遮蔽。
    ShortcutAction.readerEnterCaret: _kb([_key(LogicalKeyboardKey.enter)]),
    ShortcutAction.homeTabBooks: _kb([
      _key(LogicalKeyboardKey.digit1, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.homeTabDict: _kb([
      _key(LogicalKeyboardKey.digit2, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.homeTabSettings: _kb([
      _key(LogicalKeyboardKey.digit3, {ModifierKey.ctrl}),
    ]),
    // LT/RT cycle the three home tabs (prev/next), per the global key map.
    // Keyboard stays on Ctrl+1/2/3 absolute jumps above.
    ShortcutAction.homeTabPrev: _kb([], [_gLT]),
    ShortcutAction.homeTabNext: _kb([], [_gRT]),
    // 跳到查词页并聚焦搜索框：Ctrl+K（macOS ⌘K）。2026-10-14 前是 Ctrl+F，库页
    // 搜索（librarySearch）接手 Ctrl+F 后让出——Ctrl+K 是浏览器 / Slack / Discord
    // 等「快速搜索 / 跳转」的通用键，home+global 组内未被占用。老用户没改过的
    // Ctrl+F 由 registry v14 迁移换过来。
    ShortcutAction.homeFocusSearch: _kb(
      [
        _key(LogicalKeyboardKey.keyK, {ModifierKey.ctrl}),
      ],
      [_gY],
    ),
    // 库页页头搜索：Ctrl+F（macOS ⌘F）+ `/`（焦点不在输入框时）。手柄留空——home
    // 组的 Y 已是 homeFocusSearch，库页卡片 X 是详情。
    ShortcutAction.librarySearch: _kb([
      _key(LogicalKeyboardKey.keyF, {ModifierKey.ctrl}),
      _key(LogicalKeyboardKey.slash),
    ]),
    // 库页网格每行个数（Apple 外壳）：Ctrl + = / −（macOS ⌘），小键盘 + / − 同义。
    ShortcutAction.libraryGridZoomIn: _kb([
      _key(LogicalKeyboardKey.equal, {ModifierKey.ctrl}),
      _key(LogicalKeyboardKey.numpadAdd, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.libraryGridZoomOut: _kb([
      _key(LogicalKeyboardKey.minus, {ModifierKey.ctrl}),
      _key(LogicalKeyboardKey.numpadSubtract, {ModifierKey.ctrl}),
    ]),
    // 音乐推荐页（Apple 外壳）重载全部来源：Ctrl + R（macOS ⌘R）。
    ShortcutAction.musicRecommendRefresh: _kb([
      _key(LogicalKeyboardKey.keyR, {ModifierKey.ctrl}),
    ]),
    // 全 app 唯一的「返回上一级 / 退出当前界面」（universal scope）。
    //
    // 键盘 **Esc**（用户拍板：关词典 / 退书 / 退漫画 / 退视频 / 退设置页都是 Esc，
    // 且只能有一个配置项）+ Alt+←（保留 TODO-700 T1 的旧默认，老用户肌肉记忆不破）；
    // 手柄 B。Esc 此前是 global_navigation 里**硬编码**的一条兜底，改键改不动它；
    // 现在它就是本动作的默认绑定，改键真的能改。
    //
    // 阅读器页手柄 B 仍是 audiobookPrevSentence（上一句）：reader/audiobook 先解析、
    // universal 只在其后兜底，故 B 在书内不退书（TODO-700 约束2/4 不回归）。
    ShortcutAction.globalBack: _kb(
      [
        _key(LogicalKeyboardKey.escape),
        _key(LogicalKeyboardKey.arrowLeft, {ModifierKey.alt}),
      ],
      [_gB],
    ),

    // 页面滚动六件套（global scope，对所有非媒体页通用）：
    //   整屏 PageDown / PageUp（+ 手柄 RB / LB）、单步 ↓ / ↑、到底 End / 到顶 Home。
    // 以前键盘位留空是怕与 reader 的 PageDown 撞语义——但 reader / manga / video 三页
    // 都在自己的 scope 先解析并消费这些键，global 只兜它们没绑的键，撞不上。
    // home+global 是同一界面，home 没绑任何裸方向 / 翻页键，不冲突。
    // 执行体见 page_scroll_shortcuts.dart（键盘 / 手柄 / 鼠标三通道共用）。
    ShortcutAction.globalScrollPageDown: _kb(
      [_key(LogicalKeyboardKey.pageDown)],
      [_gRB],
    ),
    ShortcutAction.globalScrollPageUp: _kb(
      [_key(LogicalKeyboardKey.pageUp)],
      [_gLB],
    ),
    ShortcutAction.globalScrollLineDown: _kb([
      _key(LogicalKeyboardKey.arrowDown),
    ]),
    ShortcutAction.globalScrollLineUp: _kb([_key(LogicalKeyboardKey.arrowUp)]),
    ShortcutAction.globalScrollToTop: _kb([_key(LogicalKeyboardKey.home)]),
    ShortcutAction.globalScrollToBottom: _kb([_key(LogicalKeyboardKey.end)]),
    // TODO-1093：窗口级全屏切换默认 F11（桌面惯例）。global scope、home+global
    // 界面内 F11 未被占用；手柄留空（gamepad 键在 home/global 组已被翻页/
    // 返回占用，用户可自绑）。移动端无窗口全屏语义，执行体在移动端 no-op。
    ShortcutAction.globalToggleFullscreen: _kb([_key(LogicalKeyboardKey.f11)]),
    // 呼出 AI 助手（D4 ②）：Ctrl+J（macOS 经 Ctrl→Meta 成 ⌘J）。Ctrl+K 已是
    // homeFocusSearch；Ctrl+J 在**所有** scope 的桌面 / macOS 默认表里都没被占用
    // （阅读器 / 漫画 / 视频页先解析自己的 scope，同键会把它吃掉，故按全表核，
    // 守卫 `global_open_ai_assistant_shortcut_test`）。Ctrl+Shift+Space 没选：中文
    // 输入法里 Shift+Space 是全半角切换，组合键易被 IME 截走。手柄留空。
    ShortcutAction.globalOpenAiAssistant: _kb([
      _key(LogicalKeyboardKey.keyJ, {ModifierKey.ctrl}),
    ]),
    // 打开待发卡片（应用内反馈 OElRvCndxk）：用户拍板默认不绑键，用户自己在快捷键
    // 设置里绑（键盘 / 手柄 / 鼠标侧键都行）。
    ShortcutAction.globalOpenPendingCards: const ShortcutBindingSet(),
    // 标记刚才卡了（卡顿黑匣子）：Ctrl+Shift+J（macOS ⌘⇧J）。在所有 scope 的默认表里都
    // 没被占用（页面 scope 先解析，同键会被吃掉，守卫 `global_mark_jank_shortcut_test`）。
    ShortcutAction.globalMarkJank: _kb([
      _key(LogicalKeyboardKey.keyJ, {ModifierKey.ctrl, ModifierKey.shift}),
    ]),
    // 右键菜单的默认绑定 = 鼠标右键（DOM button 2），与改造前各处硬绑
    // `onSecondaryTap*` 的行为逐字一致。键盘/手柄留空：菜单是**位置型**动作
    // （要一个 globalPosition 作锚点），键盘触发没有锚点可用。
    ShortcutAction.globalContextMenu: const ShortcutBindingSet(
      mouseBindings: [MouseBinding(2)],
    ),
    // Play/pause moved off controller A → L3: on the reader page A is now
    // "enter the char-level reading cursor" (and, once inside, "look up the word
    // at the cursor"), which the page intercepts before the audiobook scope is
    // consulted. Keeping A here would be a permanently shadowed binding. Keyboard
    // stays on Ctrl+Space.
    ShortcutAction.audiobookPlayPause: _kb(
      [
        _key(LogicalKeyboardKey.space, {ModifierKey.ctrl}),
      ],
      [_gL3],
    ),
    // TODO-700 T2：句子导航补手柄默认 —— X=下一句 / B=上一句（用户意图）。reader+
    // audiobook 同组，reader scope 先解析；readerDismissDict 已不再占 B（T2 上面挪走）。
    // 这里 B/X 落在 audiobook scope，reader scope 无 B/X 占用 → 不被遮蔽，且阅读器内 B
    // 不退书（约束2/4）。
    ShortcutAction.audiobookNextSentence: _kb(
      [
        _key(LogicalKeyboardKey.arrowRight, {ModifierKey.ctrl}),
      ],
      [_gX],
    ),
    ShortcutAction.audiobookPrevSentence: _kb(
      [
        _key(LogicalKeyboardKey.arrowLeft, {ModifierKey.ctrl}),
      ],
      [_gB],
    ),

    // 中键点句 → 跳到该句并播放。鼠标键是位置型动作，运行时不走
    // _executeShortcutAction，而是 onPointerSeek 经 resolve(reader, 鼠标) 判定后定位执行。
    ShortcutAction.audiobookSeekToClickedSentence: const ShortcutBindingSet(
      mouseBindings: [MouseBinding(1)],
    ),
    // 歌词模式按钮的快捷键：默认不绑，用户自绑（见 shortcut_action.dart）。
    ShortcutAction.audiobookReplaySentence: const ShortcutBindingSet(),
    ShortcutAction.audiobookSeekBackward: const ShortcutBindingSet(),
    ShortcutAction.audiobookSeekForward: const ShortcutBindingSet(),
    ShortcutAction.audiobookSpeedUp: const ShortcutBindingSet(),
    ShortcutAction.audiobookSpeedDown: const ShortcutBindingSet(),
    ShortcutAction.audiobookToggleLyricsMode: const ShortcutBindingSet(),
    ShortcutAction.audiobookToggleLyricsMask: const ShortcutBindingSet(),
    // Video player defaults (TODO-134). Mirror the previous hard-coded
    // buildVideoPlayerShortcuts map exactly so migrating into the registry does
    // not change any default behaviour (Never break userspace). The video page
    // resolves only the video scope, so there is no cross-scope shadowing here.
    // TODO-1342：视频播放器手柄映射（video 独立界面，与 reader/home 的手柄
    // 键不同页面绝不同时激活，互不冲突；每个按钮在 video scope 内唯一归属一个动作，
    // 由 shortcut_surface_plan_test 的默认表零冲突守卫保证）。核心遥控键：
    //   A=播放/暂停、B=退出全屏/返回、LB/RB 与 dpad 左右=快退/快进、dpad 上下=音量、
    //   X/Y=上/下一句字幕、LT=重听当前句、RT=全屏、Start=字幕跳转列表。
    // BUG-1995：「只关词典」的可选专用动作，**默认空绑定**（与 readerDismissDict
    // 同形）。存在的意义是给鼠标侧键一个没有副作用的落点——绑到真实视频动作上，
    // 浮层不可见时那个动作会照常执行。退出视频仍走 universal 的 globalBack。
    ShortcutAction.videoDismissDict: const ShortcutBindingSet(),
    ShortcutAction.videoTogglePlayPause: _kb(
      [
        _key(LogicalKeyboardKey.space),
        _key(LogicalKeyboardKey.keyP),
        _key(LogicalKeyboardKey.mediaPlayPause),
      ],
      [_gA],
    ),
    ShortcutAction.videoPlay: _kb([_key(LogicalKeyboardKey.mediaPlay)]),
    ShortcutAction.videoPause: _kb([_key(LogicalKeyboardKey.mediaPause)]),
    // Ctrl+Arrow = previous/next subtitle sentence (asbplayer style); bare
    // arrows are time seek below.
    ShortcutAction.videoPreviousSubtitle: _kb(
      [
        _key(LogicalKeyboardKey.arrowLeft, {ModifierKey.ctrl}),
      ],
      [_gX],
    ),
    ShortcutAction.videoNextSubtitle: _kb(
      [
        _key(LogicalKeyboardKey.arrowRight, {ModifierKey.ctrl}),
      ],
      [_gY],
    ),
    ShortcutAction.videoSeekBackward: _kb(
      [
        _key(LogicalKeyboardKey.arrowLeft),
        _key(LogicalKeyboardKey.keyA),
        _key(LogicalKeyboardKey.keyJ),
      ],
      [_gLB, _gDpadLeft],
    ),
    ShortcutAction.videoSeekForward: _kb(
      [
        _key(LogicalKeyboardKey.arrowRight),
        _key(LogicalKeyboardKey.keyD),
        _key(LogicalKeyboardKey.keyI),
        _key(LogicalKeyboardKey.keyF, {ModifierKey.shift}),
      ],
      [_gRB, _gDpadRight],
    ),
    // 长步进（±longSeekSeconds 秒）：Shift+←/→，与裸 ←/→ 短步进同指法、多一个修饰键
    // 即「同一动作的加强版」。video 界面内 Shift+←/→ 未被占用（Ctrl+←/→ 是
    // 跳句、Ctrl+Shift+←/→ 是字幕偏移对齐）；音乐的 Shift+←/→ 在 music 组，不同时解析。
    // 手柄不给默认（LB/RB/dpad 已被短步进占满）。
    ShortcutAction.videoLongSeekBackward: _kb([
      _key(LogicalKeyboardKey.arrowLeft, {ModifierKey.shift}),
    ]),
    ShortcutAction.videoLongSeekForward: _kb([
      _key(LogicalKeyboardKey.arrowRight, {ModifierKey.shift}),
    ]),
    ShortcutAction.videoMediaInfo: _kb([
      _key(LogicalKeyboardKey.keyI, {ModifierKey.shift}),
    ]),
    ShortcutAction.videoToggleShaderCompare: _kb([
      _key(LogicalKeyboardKey.keyC),
    ]),
    ShortcutAction.videoVolumeUp: _kb(
      [_key(LogicalKeyboardKey.arrowUp), _key(LogicalKeyboardKey.digit0)],
      [_gDpadUp],
    ),
    ShortcutAction.videoVolumeDown: _kb(
      [_key(LogicalKeyboardKey.arrowDown), _key(LogicalKeyboardKey.digit9)],
      [_gDpadDown],
    ),
    ShortcutAction.videoToggleMute: _kb([_key(LogicalKeyboardKey.keyM)]),
    ShortcutAction.videoSpeedUp: _kb([
      _key(LogicalKeyboardKey.bracketRight),
      _key(LogicalKeyboardKey.equal),
    ]),
    ShortcutAction.videoSpeedDown: _kb([
      _key(LogicalKeyboardKey.bracketLeft),
      _key(LogicalKeyboardKey.minus),
    ]),
    ShortcutAction.videoResetSpeed: _kb([_key(LogicalKeyboardKey.backspace)]),
    // 按住临时倍速（对齐手机长按画面）：默认裸 E——video 界面内空闲
    // （A/J=快退、D/I=快进、C/S/F/M/L/B/H/R/Z/X/P 等均已占用），且在 WASD 手位旁
    // 便于长按。键盘-only：手柄绑定退化成翻转语义（按一下开/再按恢复），默认不绑，
    // 用户可在设置里自绑。
    ShortcutAction.videoHoldSpeed: _kb([_key(LogicalKeyboardKey.keyE)]),
    ShortcutAction.videoPreviousFrame: _kb([_key(LogicalKeyboardKey.comma)]),
    ShortcutAction.videoNextFrame: _kb([_key(LogicalKeyboardKey.period)]),
    ShortcutAction.videoScreenshot: _kb([_key(LogicalKeyboardKey.keyS)]),
    // Shift+S：与裸 S 同指法、只多一个修饰键，"带字幕的那一版截图" 正好对应
    // "同一个动作的加强版" 这个修饰键直觉。video 界面内 Shift+S 未被占用。
    ShortcutAction.videoScreenshotSubtitled: _kb([
      _key(LogicalKeyboardKey.keyS, {ModifierKey.shift}),
    ]),
    // 识别当前画面：O = OCR。video 界面（含 universal）内裸 O 此前完全空闲。
    // 手柄留空，用户可自绑。
    ShortcutAction.videoOcrFrame: _kb([_key(LogicalKeyboardKey.keyO)]),
    ShortcutAction.videoToggleFullscreen: _kb(
      [_key(LogicalKeyboardKey.keyF), _key(LogicalKeyboardKey.f12)],
      [_gRT],
    ),
    // 小窗模式：W = window，video 界面内 W 此前完全空闲（全组唯一未占的
    // 助记字母）。手柄留空——小窗是桌面/手机的窗口概念，手柄场景（电视/掌机）
    // 用不上，用户要的话可以自绑。
    ShortcutAction.videoToggleMiniWindow: _kb([_key(LogicalKeyboardKey.keyW)]),
    // 小窗控件显隐：Shift+M。裸 M 是静音（video 组内已占），而阅读器 / 漫画的
    // 「切换界面」正是裸 M（readerToggleChrome / mangaToggleChrome）——Shift+M 既
    // 避开冲突，又留住跨页面的肌肉记忆。手柄留空，理由同 videoToggleMiniWindow。
    ShortcutAction.videoToggleMiniChrome: _kb([
      _key(LogicalKeyboardKey.keyM, {ModifierKey.shift}),
    ]),
    ShortcutAction.videoToggleSubtitleList: _kb(
      [_key(LogicalKeyboardKey.keyL)],
      [_gStart],
    ),
    // BUG-1907：字幕列表内搜索。video 组里 Ctrl+F 此前完全空闲（同键的
    // readerOpenNavigation / homeFocusSearch 属不同界面，绝不同时激活）。
    ShortcutAction.videoSearchSubtitleList: _kb([
      _key(LogicalKeyboardKey.keyF, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.videoOpenSubtitleBrowser: const ShortcutBindingSet(),
    ShortcutAction.videoToggleImmersiveLock: _kb([
      _key(LogicalKeyboardKey.keyL, {ModifierKey.shift}),
    ]),
    ShortcutAction.videoToggleSubtitleBlur: _kb([
      _key(LogicalKeyboardKey.keyB),
    ]),
    ShortcutAction.videoToggleFavoriteSentence: _kb([
      _key(LogicalKeyboardKey.keyD, {ModifierKey.ctrl}),
    ]),
    // 统计侧栏 / 停续学习计时：I / P 在 video 组已被占（快进 / 播放暂停），默认空绑定。
    ShortcutAction.videoOpenStatistics: const ShortcutBindingSet(),
    ShortcutAction.videoToggleStudyClock: const ShortcutBindingSet(),
    // 键盘字级选词查词（对齐阅读器 readerEnterCaret）：进入后方向键移光标、Enter
    // 查词、Esc 退出（激活期按键在视频页先于注册表截获）。只有键盘通道：手柄查词
    // 统一走 ControllerLookupMode（2026-11-22）。
    ShortcutAction.videoEnterCaret: _kb([_key(LogicalKeyboardKey.enter)]),
    // 循环当前句开关（Ix4j5SKUth）：默认空绑定，用户自配（见 shortcut_action）。
    ShortcutAction.videoToggleLoopCurrentSubtitle: const ShortcutBindingSet(),
    // 逐句学习工具（副屏 S6）：键盘 Ctrl+Shift+R / P / B（video 组内空闲：裸 R /
    // Shift+R 是重播当前 / 上一句，Ctrl+Shift 只占了 ← / →）；macOS 表自动换成
    // ⌘⇧R / P / B。手柄**留空**——video scope 的手柄键位已占满，手柄用户走副屏视频
    // 面板的逐句学习按钮，或在快捷键设置里自配。
    ShortcutAction.videoReplayCueThenPause: _kb([
      _key(LogicalKeyboardKey.keyR, {ModifierKey.ctrl, ModifierKey.shift}),
    ]),
    ShortcutAction.videoToggleAutoPauseAtCueEnd: _kb([
      _key(LogicalKeyboardKey.keyP, {ModifierKey.ctrl, ModifierKey.shift}),
    ]),
    ShortcutAction.videoToggleAbLoop: _kb([
      _key(LogicalKeyboardKey.keyB, {ModifierKey.ctrl, ModifierKey.shift}),
    ]),
    // 复制当前台词主 / 副（_Eb0txdN4H）：默认空绑定，用户自配（见 shortcut_action）。
    ShortcutAction.videoCopyCurrentSubtitle: const ShortcutBindingSet(),
    ShortcutAction.videoCopyCurrentSecondarySubtitle:
        const ShortcutBindingSet(),
    // 漫画：默认键位与 reader 同构（PageDown/右/下/空格 前进），左右方向键的最终
    // 朝向再由 resolveMangaArrowPageTurn 按跨页方向（日漫默认 rtl）校正，所以这里
    // 存的是**页序语义**而非物理方向。
    //
    // 手柄默认与 reader 翻页同构（RB/dpad右=前进、LB/dpad左=后退）：漫画页现在有
    // 真实的手柄解析入口（`_handleGamepadButton` → 漫画页分派计划 manga →
    // universal，桌面轮询与 Android gameButton* 汇合同一入口），dpad 左/右再由
    // resolveMangaDpadPageTurn 按跨页方向校正——与键盘方向键同一套页序语义。
    // B **刻意不绑**：退出/关弹窗归 universal 的 globalBack（手柄 B 默认在
    // universal），在 manga scope 再绑一个 B 会把两级阶梯永久遮蔽
    // （`universal_back_test` 盯着）。此前「配过 RB/LB/dpad/B 但没有解析入口」的
    // 死通道教训见 `shortcut_channel_wiring_guard_test`——通道与入口必须同增同减。
    ShortcutAction.mangaPageForward: _kb(
      [
        _key(LogicalKeyboardKey.pageDown),
        _key(LogicalKeyboardKey.arrowRight),
        _key(LogicalKeyboardKey.arrowDown),
        _key(LogicalKeyboardKey.space),
      ],
      [_gRB, _gDpadRight],
    ),
    ShortcutAction.mangaPageBackward: _kb(
      [
        _key(LogicalKeyboardKey.pageUp),
        _key(LogicalKeyboardKey.arrowLeft),
        _key(LogicalKeyboardKey.arrowUp),
      ],
      [_gLB, _gDpadLeft],
    ),
    // 「只关词典、绝不退出」（漫画版）：**默认空绑定**，理由与 readerDismissDict
    // 完全相同——Esc 归 universal 的 globalBack 一键阶梯。
    ShortcutAction.mangaDismissDict: const ShortcutBindingSet(),
    // BUG-1888：切换漫画界面。键盘 M / 手柄 Y，与 readerToggleChrome 同键——两者
    // 分属不同 scope、绝不同时激活，肌肉记忆可以跨阅读器复用。manga scope 内 M 与
    // Y 均未被占用（翻页占的是 RB/LB/dpad 与方向/空格系）。
    ShortcutAction.mangaToggleChrome: _kb(
      [_key(LogicalKeyboardKey.keyM)],
      [_gY],
    ),
    // 放大后平移视野：默认 Ctrl+方向键。裸方向键四个全被翻页占了
    // （mangaPageForward/Backward 各绑两个），同 scope 内撞绑会被靠前声明者吃掉，
    // 所以默认必须带修饰键。用户可在快捷键设置里改。
    ShortcutAction.mangaPanUp: _kb([
      _key(LogicalKeyboardKey.arrowUp, const <ModifierKey>{ModifierKey.ctrl}),
    ]),
    ShortcutAction.mangaPanDown: _kb([
      _key(LogicalKeyboardKey.arrowDown, const <ModifierKey>{ModifierKey.ctrl}),
    ]),
    ShortcutAction.mangaPanLeft: _kb([
      _key(LogicalKeyboardKey.arrowLeft, const <ModifierKey>{ModifierKey.ctrl}),
    ]),
    ShortcutAction.mangaPanRight: _kb([
      _key(LogicalKeyboardKey.arrowRight, const <ModifierKey>{
        ModifierKey.ctrl,
      }),
    ]),
    // 统计侧栏 I / 停续学习计时 P：与小说 readerOpenStatistics / readerToggleStudyClock
    // 同键（manga scope 内未被占用；与 reader 组分属不同界面）。手柄留空。
    ShortcutAction.mangaOpenStatistics: _kb([_key(LogicalKeyboardKey.keyI)]),
    ShortcutAction.mangaToggleStudyClock: _kb([_key(LogicalKeyboardKey.keyP)]),
    // 当前页书签（反馈 FhspOXxPl_）：键盘 B——manga 组内空闲（小说的 B 是
    // readerOpenAudiobook、视频的 B 是 videoToggleSubtitleBlur，都属别的 同界面
    // 组）。手柄**不绑**：手柄 B 是 universal 的 globalBack，再在 manga scope 绑会
    // 遮蔽返回阶梯（见上方翻页注释与 `universal_back_test`）。
    ShortcutAction.mangaToggleBookmark: _kb([_key(LogicalKeyboardKey.keyB)]),
    // 逐格读：Z（manga 组内空闲）。键盘-only。
    ShortcutAction.mangaToggleBubbleFocus: _kb([_key(LogicalKeyboardKey.keyZ)]),
    // 朗读 / 漫画有声：K 播放暂停、J / L 上一句 / 下一句（视频播放器的 J/K/L 肌肉
    // 记忆；manga 组内三键都空闲）。只绑键盘，手柄不绑（漫画页手柄通道归翻页与返回）。
    ShortcutAction.mangaAudioPlayPause: _kb([_key(LogicalKeyboardKey.keyK)]),
    ShortcutAction.mangaAudioPreviousLine: _kb([_key(LogicalKeyboardKey.keyJ)]),
    ShortcutAction.mangaAudioNextLine: _kb([_key(LogicalKeyboardKey.keyL)]),
    ShortcutAction.videoReplayCurrentSubtitle: _kb(
      [_key(LogicalKeyboardKey.keyR)],
      [_gLT],
    ),
    // 重播上一句（TODO-378，BUG-287）：Shift+R，纯句子后退到上一条 cue 起点（不退化）。
    ShortcutAction.videoReplayPreviousSubtitle: _kb([
      _key(LogicalKeyboardKey.keyR, {ModifierKey.shift}),
    ]),
    // 内封章节上/下一章（TODO-424）：PageUp / PageDown。video 是独立界面，
    // 与 reader 的 PageUp/PageDown 不冲突（不同页面绝不同时激活）。
    ShortcutAction.videoPreviousChapter: _kb([_key(LogicalKeyboardKey.pageUp)]),
    ShortcutAction.videoNextChapter: _kb([_key(LogicalKeyboardKey.pageDown)]),
    // TODO-840 Part B：字幕遮蔽三态循环（不遮蔽→模糊→隐藏→…）默认 Shift+B，紧挨历史
    // 的「切换模糊」B 键（videoToggleSubtitleBlur 仍保留），video 独立界面内
    // 不与其它键冲突。直接「隐藏主字幕」开关默认 H（video 组内未占用）。
    ShortcutAction.videoCycleSubtitleObscure: _kb([
      _key(LogicalKeyboardKey.keyB, {ModifierKey.shift}),
    ]),
    ShortcutAction.videoToggleSubtitleHide: _kb([
      _key(LogicalKeyboardKey.keyH),
    ]),
    // TODO-1382：副字幕遮蔽三态循环默认 Shift+G、直接隐藏副字幕默认 Shift+H——与主字幕
    // 对称（主 H 隐藏、副 Shift+H 隐藏；主 Shift+B 循环、副 Shift+G 循环）。video 独立
    // 界面内未占用，不与其它键冲突。
    ShortcutAction.videoCycleSecondarySubtitleObscure: _kb([
      _key(LogicalKeyboardKey.keyG, {ModifierKey.shift}),
    ]),
    ShortcutAction.videoToggleSecondarySubtitleHide: _kb([
      _key(LogicalKeyboardKey.keyH, {ModifierKey.shift}),
    ]),
    // 字幕对轴/匹配（用户请求）：打开波形对轴放大视图默认 Shift+A（A=Align，避开裸 A 的
    // 回退 seek）；字幕延迟 -/+ 默认 z/x（mpv 经典字幕延迟键，每次 ±100ms=mpv 0.1s）。
    // 三键在 video 界面内均未占用（裸 z/x、Shift+A 都是空闲位），无冲突。键盘-only
    // （手柄不绑，与 videoToggleMute/videoSpeedUp 同范式）。
    ShortcutAction.videoOpenSubtitleAlign: _kb([
      _key(LogicalKeyboardKey.keyA, {ModifierKey.shift}),
    ]),
    ShortcutAction.videoSubtitleDelayDecrease: _kb([
      _key(LogicalKeyboardKey.keyZ),
    ]),
    ShortcutAction.videoSubtitleDelayIncrease: _kb([
      _key(LogicalKeyboardKey.keyX),
    ]),
    // asbplayer 式「字幕偏移对齐」（用户请求）：Ctrl+Shift+← 把上一句、Ctrl+Shift+→ 把
    // 下一句字幕的起点整体平移到当前播放点（按目标 cue 求绝对偏移，与 z/x 步进微调互补）。
    // 镜像既有 Ctrl+←/→（跳句）的手感、asbplayer 用户肌肉记忆一致；Ctrl+Shift+箭头在
    // video 界面内空闲（裸箭头=seek、Ctrl+箭头=跳句、上下=音量，均不冲突）。
    // 键盘-only（手柄不绑）。macOS 表自动把 Ctrl→Meta（见 _macOS，与 Ctrl+箭头同款）。
    ShortcutAction.videoAlignSubtitleToPrev: _kb([
      _key(LogicalKeyboardKey.arrowLeft, {ModifierKey.ctrl, ModifierKey.shift}),
    ]),
    ShortcutAction.videoAlignSubtitleToNext: _kb([
      _key(LogicalKeyboardKey.arrowRight, {
        ModifierKey.ctrl,
        ModifierKey.shift,
      }),
    ]),
    // app 内浏览器（webBrowser 独立界面）：桌面浏览器的通行键位。macOS
    // 表自动 Ctrl→Meta（⌘T / ⌘W / ⌘L…），被系统占用或另有 Apple 惯例的几条见
    // [_macOSKeyboardOverrides]。
    ShortcutAction.webBrowserNewTab: _kb([
      _key(LogicalKeyboardKey.keyT, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserCloseTab: _kb([
      _key(LogicalKeyboardKey.keyW, {ModifierKey.ctrl}),
      _key(LogicalKeyboardKey.f4, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserReopenClosedTab: _kb([
      _key(LogicalKeyboardKey.keyT, {ModifierKey.ctrl, ModifierKey.shift}),
    ]),
    ShortcutAction.webBrowserNextTab: _kb([
      _key(LogicalKeyboardKey.tab, {ModifierKey.ctrl}),
      _key(LogicalKeyboardKey.pageDown, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserPreviousTab: _kb([
      _key(LogicalKeyboardKey.tab, {ModifierKey.ctrl, ModifierKey.shift}),
      _key(LogicalKeyboardKey.pageUp, {ModifierKey.ctrl}),
    ]),
    // Ctrl+1…8 / Ctrl+9：与首页 homeTab* 的 Ctrl+1/2/3 同键，但两边不同时激活
    // （webBrowser 独立界面，浏览页先解析自己的 scope）。
    ShortcutAction.webBrowserSelectTab1: _kb([
      _key(LogicalKeyboardKey.digit1, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserSelectTab2: _kb([
      _key(LogicalKeyboardKey.digit2, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserSelectTab3: _kb([
      _key(LogicalKeyboardKey.digit3, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserSelectTab4: _kb([
      _key(LogicalKeyboardKey.digit4, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserSelectTab5: _kb([
      _key(LogicalKeyboardKey.digit5, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserSelectTab6: _kb([
      _key(LogicalKeyboardKey.digit6, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserSelectTab7: _kb([
      _key(LogicalKeyboardKey.digit7, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserSelectTab8: _kb([
      _key(LogicalKeyboardKey.digit8, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserSelectLastTab: _kb([
      _key(LogicalKeyboardKey.digit9, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserNewIncognitoTab: _kb([
      _key(LogicalKeyboardKey.keyN, {ModifierKey.ctrl, ModifierKey.shift}),
    ]),
    ShortcutAction.webBrowserFocusAddress: _kb([
      _key(LogicalKeyboardKey.keyL, {ModifierKey.ctrl}),
      _key(LogicalKeyboardKey.keyD, {ModifierKey.alt}),
      _key(LogicalKeyboardKey.f6),
    ]),
    // 网页后退：**不绑 Alt+←**——那是 universal globalBack 的默认键，页面 scope 绑同键
    // 会静默遮蔽「返回上一级」（universal_back_test）。浏览器页在 universal 兜底里把
    // globalBack 解释成「能网页后退就后退、否则退出浏览器」，Alt+← 照样是网页后退；
    // 这里只放键盘上的专用「浏览器后退」键。前进没有这层顾虑，Alt+→ 照常。
    ShortcutAction.webBrowserBack: _kb([_key(LogicalKeyboardKey.browserBack)]),
    ShortcutAction.webBrowserForward: _kb([
      _key(LogicalKeyboardKey.arrowRight, {ModifierKey.alt}),
      _key(LogicalKeyboardKey.browserForward),
    ]),
    ShortcutAction.webBrowserReload: _kb([
      _key(LogicalKeyboardKey.keyR, {ModifierKey.ctrl}),
      _key(LogicalKeyboardKey.f5),
    ]),
    ShortcutAction.webBrowserFindInPage: _kb([
      _key(LogicalKeyboardKey.keyF, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserFindNext: _kb([
      _key(LogicalKeyboardKey.f3),
      _key(LogicalKeyboardKey.keyG, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserFindPrevious: _kb([
      _key(LogicalKeyboardKey.f3, {ModifierKey.shift}),
      _key(LogicalKeyboardKey.keyG, {ModifierKey.ctrl, ModifierKey.shift}),
    ]),
    ShortcutAction.webBrowserToggleBookmark: _kb([
      _key(LogicalKeyboardKey.keyD, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserZoomIn: _kb([
      _key(LogicalKeyboardKey.equal, {ModifierKey.ctrl}),
      _key(LogicalKeyboardKey.numpadAdd, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserZoomOut: _kb([
      _key(LogicalKeyboardKey.minus, {ModifierKey.ctrl}),
      _key(LogicalKeyboardKey.numpadSubtract, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserZoomReset: _kb([
      _key(LogicalKeyboardKey.digit0, {ModifierKey.ctrl}),
      _key(LogicalKeyboardKey.numpad0, {ModifierKey.ctrl}),
    ]),
    // 历史 Ctrl+H、书签管理 Ctrl+Shift+O（Chrome / Edge）。下载不用 Chrome 的 Ctrl+J：
    // 那是全局 AI 助手键，全 scope 都不许占（global_open_ai_assistant_shortcut_test），
    // 取 Firefox 的 Ctrl+Shift+Y。
    ShortcutAction.webBrowserHistoryOpen: _kb([
      _key(LogicalKeyboardKey.keyH, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.webBrowserBookmarksOpen: _kb([
      _key(LogicalKeyboardKey.keyO, {ModifierKey.ctrl, ModifierKey.shift}),
    ]),
    ShortcutAction.webBrowserDownloadsOpen: _kb([
      _key(LogicalKeyboardKey.keyY, {ModifierKey.ctrl, ModifierKey.shift}),
    ]),
    // 音乐：空格 / K 播放暂停（空格与视频页、有声书同一习惯键；文本框持焦时让路，见
    // music_shortcuts.dart）、N / P 上下曲、Shift+←/→ ±5 秒，外加媒体键；全屏播放页 /
    // 歌词页另有裸 ←/→ ±5 秒（musicPlayer scope）。
    ShortcutAction.musicTogglePlayPause: _kb([
      _key(LogicalKeyboardKey.space),
      _key(LogicalKeyboardKey.keyK),
      _key(LogicalKeyboardKey.mediaPlayPause),
    ]),
    ShortcutAction.musicNextTrack: _kb([
      _key(LogicalKeyboardKey.keyN),
      _key(LogicalKeyboardKey.mediaTrackNext),
    ]),
    ShortcutAction.musicPreviousTrack: _kb([
      _key(LogicalKeyboardKey.keyP),
      _key(LogicalKeyboardKey.mediaTrackPrevious),
    ]),
    // ±5 秒用 Shift+←/→：裸方向键在曲库网格里是焦点移动，不能被播放控制夺走。
    ShortcutAction.musicSeekForward: _kb([
      _key(LogicalKeyboardKey.arrowRight, {ModifierKey.shift}),
    ]),
    ShortcutAction.musicSeekBackward: _kb([
      _key(LogicalKeyboardKey.arrowLeft, {ModifierKey.shift}),
    ]),
    // 全屏播放页 / 歌词页没有网格焦点要移，裸 ←/→ 直接 ±5 秒（拍板台 vo1KPp0_Rh，与
    // 视频页习惯一致）；只在播放页解析，曲库页不受影响。
    ShortcutAction.musicPlayerSeekForward: _kb([
      _key(LogicalKeyboardKey.arrowRight),
    ]),
    ShortcutAction.musicPlayerSeekBackward: _kb([
      _key(LogicalKeyboardKey.arrowLeft),
    ]),
    // SRS 复习页：与改造前 `_onKey` 写死的键完全一致（反馈 itlb0djDq6 只要求可改键，
    // 不改手感）。主键 = 空格 / Enter / 小键盘 Enter / 手柄 A；评分 = 数字 1–4 与小键盘
    // 1–4；R 重播音频（对齐 Anki）；Ctrl+Z 撤销；Ctrl+= / + / 小键盘 + 放大、Ctrl+- /
    // 小键盘 - 缩小、Ctrl+0 / 小键盘 0 复原。macOS 上 Ctrl 与 ⌘ 都认（改造前就是两者
    // 都认），见 [_macOSKeyboardOverrides]。
    ShortcutAction.srsReviewPrimary: _kb(
      [
        _key(LogicalKeyboardKey.space),
        _key(LogicalKeyboardKey.enter),
        _key(LogicalKeyboardKey.numpadEnter),
      ],
      [_gA],
    ),
    ShortcutAction.srsReviewAgain: _kb([
      _key(LogicalKeyboardKey.digit1),
      _key(LogicalKeyboardKey.numpad1),
    ]),
    ShortcutAction.srsReviewHard: _kb([
      _key(LogicalKeyboardKey.digit2),
      _key(LogicalKeyboardKey.numpad2),
    ]),
    ShortcutAction.srsReviewGood: _kb([
      _key(LogicalKeyboardKey.digit3),
      _key(LogicalKeyboardKey.numpad3),
    ]),
    ShortcutAction.srsReviewEasy: _kb([
      _key(LogicalKeyboardKey.digit4),
      _key(LogicalKeyboardKey.numpad4),
    ]),
    ShortcutAction.srsReviewReplayAudio: _kb([_key(LogicalKeyboardKey.keyR)]),
    ShortcutAction.srsReviewUndo: _kb(_srsReviewUndoKeys),
    ShortcutAction.srsReviewEditNote: _kb([_key(LogicalKeyboardKey.keyE)]),
    ShortcutAction.srsReviewDeleteNote: _kb([
      _key(LogicalKeyboardKey.delete, {ModifierKey.ctrl}),
    ]),
    ShortcutAction.srsReviewFlag: const ShortcutBindingSet(),
    ShortcutAction.srsReviewBury: const ShortcutBindingSet(),
    ShortcutAction.srsReviewSuspend: const ShortcutBindingSet(),
    ShortcutAction.srsReviewMove: const ShortcutBindingSet(),
    ShortcutAction.srsReviewReset: const ShortcutBindingSet(),
    ShortcutAction.srsReviewZoomIn: _kb(_srsReviewZoomInKeys),
    ShortcutAction.srsReviewZoomOut: _kb(_srsReviewZoomOutKeys),
    ShortcutAction.srsReviewZoomReset: _kb(_srsReviewZoomResetKeys),
    // 「只关词典」：默认空绑定（与 videoDismissDict 同形），给用户自绑的键 / 手柄键一个
    // 没有副作用的落点。
    ShortcutAction.srsReviewDismissDict: const ShortcutBindingSet(),
    // 焦点导航（scope 枚举名 gamepad 冻结）：上 / 下 / 左 / 右移焦 + 确认。默认值
    // 就是改造前的硬编码键——裸方向键（键盘，`global_navigation.dart`）、dpad 四向
    // （手柄，TODO-700 T6）、Enter / 手柄 A（确认）——所以默认安装行为不变，只是
    // 可改键、可加备选键。WASD / Shift+方向键是设置页里**默认关闭**的一键预设
    // （`focus_navigation_shortcuts.dart`），不进默认表：W/A/S/D 在视频页是 seek /
    // 截图，Shift+←/→ 在音乐页是 ±5 秒。执行体：键盘 `_handleGlobalFocusNavigation`，
    // 手柄 `GamepadService._dispatchButton`。
    ShortcutAction.dpadUp: _kb([_key(LogicalKeyboardKey.arrowUp)], [_gDpadUp]),
    ShortcutAction.dpadDown: _kb(
      [_key(LogicalKeyboardKey.arrowDown)],
      [_gDpadDown],
    ),
    ShortcutAction.dpadLeft: _kb(
      [_key(LogicalKeyboardKey.arrowLeft)],
      [_gDpadLeft],
    ),
    ShortcutAction.dpadRight: _kb(
      [_key(LogicalKeyboardKey.arrowRight)],
      [_gDpadRight],
    ),
    ShortcutAction.focusActivate: _kb([_key(LogicalKeyboardKey.enter)], [_gA]),
    // TODO-1066：桌面「app 外全局查词」系统级触发热键，默认 Ctrl+Alt+D（与旧硬
    // 编码一致，行为不变，只是变成可改键）。GlobalLookupController 读此绑定注册到
    // hotkey_manager；macOS 表把 Ctrl 换成 Meta（见 _macOS）。globalExternal 是独立
    // 界面，Ctrl+Alt+D 不与任何应用内页面键冲突。
    ShortcutAction.globalExternalLookup: _kb([
      _key(LogicalKeyboardKey.keyD, {ModifierKey.ctrl, ModifierKey.alt}),
    ]),
    // 用户请求：把主窗唤到前台并直接落在查词页上。默认 Ctrl+Alt+F（F = find，与
    // 同一 scope 里已占的 Ctrl+Alt+D 相邻好记）。跟 globalExternalLookup 一样是
    // 键盘-only：鼠标侧键 3/4 已被那条占掉，手柄在 app 外只有一条单槽派发链
    // （GlobalExternalLookupRoute）且只认那条，给了绑定也永不触发。
    // macOS 表自动把 Ctrl→Meta（见 _macOS）；移动端整个 globalExternal scope 返回
    // 空绑定（见 _mobile），系统不允许第三方注册全局热键。
    ShortcutAction.globalExternalOpenLookupPage: _kb([
      _key(LogicalKeyboardKey.keyF, {ModifierKey.ctrl, ModifierKey.alt}),
    ]),
    // 「截屏识字」：默认 Ctrl+Alt+O（O = OCR），与同 scope 的 D / F 不撞；macOS 表
    // 同样 Ctrl→Meta，移动端整个 scope 为空。
    ShortcutAction.globalExternalScreenOcr: _kb([
      _key(LogicalKeyboardKey.keyO, {ModifierKey.ctrl, ModifierKey.alt}),
    ]),
    // 反馈 uvIcQB5gPG：有声书悬浮字幕的全局热键，默认**不绑键**（native 后端无绑定
    // 即不注册，零常驻代价；portal 后端只声明快捷键、由桌面让用户分配）。OS 级热键
    // 全系统吞键，不听书的用户不该被偷走任何组合键，理由见 ShortcutAction 声明处。
    ShortcutAction.globalExternalFloatingLyricToggle:
        const ShortcutBindingSet(),
    ShortcutAction.globalExternalAudiobookPlayPause: const ShortcutBindingSet(),
    ShortcutAction.globalExternalAudiobookPrevSentence:
        const ShortcutBindingSet(),
    ShortcutAction.globalExternalAudiobookNextSentence:
        const ShortcutBindingSet(),
    ShortcutAction.globalExternalAudiobookReplaySentence:
        const ShortcutBindingSet(),
    // 反馈 N8qzDdzIvD：galgame 台词朗读同样默认不绑键（OS 级热键全系统吞键，不玩
    // galgame 的用户不该被偷走组合键），要用的人在快捷键设置里自己录。
    ShortcutAction.globalExternalGalgameSpeakLine: const ShortcutBindingSet(),
    ShortcutAction.globalExternalGalgameOverlayToggle:
        const ShortcutBindingSet(),
    // 查词弹窗「上/下一个词条」：默认 Alt+滚轮（Yomitan 的 Next/Previous entry 同款
    // 手感）。裸滚轮永远滚动弹窗内容，故必须带修饰键；Alt 在 WebView 里没有默认滚轮
    // 语义（Ctrl+滚轮是缩放、Shift+滚轮是横向滚动，都不能占）。只有 dictionaryPopup 开
    // 滚轮通道，弹窗覆盖层在任何界面上都不与页面键位撞滚轮；弹窗开着时指针在弹窗外
    // （字幕 / 正文上）同样生效（LookupDismissBarrier 按计划解析）。
    // 手柄默认（P2）：dpad 下/上 = 下/上一个词条。执行链有两条，缺一不可：
    //   * GamepadService 的弹窗兜底（页面 Actions 未消费 → resolve
    //     (dictionaryPopup) → 钩子调 JS），管的是页面**没绑**这个键的场合；
    //   * 宿主页面在自己的上下文路由里给弹窗的那一次消费机会——视频页在
    //     BUG-924「已绑键关浮层」之前、阅读器在 caret 之后 reader scope 之前。
    // 只有第一条时，dpad 上下 / X / Y 在 video 和 reader+audiobook scope 全都已被
    // 占用（音量 / 上下条字幕 / 上下句 / 收起书页 chrome），页面先消费 ⇒ 这四个弹窗
    // 默认绑定在两个最主要的宿主里结构性不可达（设置里能配、按了没反应）。
    // 唯一有意让位的是阅读器 caret 激活期的 dpad 四向：方向键移动字级光标去选词，
    // 是查词的操作方式本身，不能让给词条翻页。
    ShortcutAction.popupNextEntry: const ShortcutBindingSet(
      wheelBindings: <WheelBinding>[
        WheelBinding(WheelDirection.down, modifiers: {ModifierKey.alt}),
      ],
      gamepadBindings: <GamepadBinding>[_gDpadDown],
    ),
    ShortcutAction.popupPrevEntry: const ShortcutBindingSet(
      wheelBindings: <WheelBinding>[
        WheelBinding(WheelDirection.up, modifiers: {ModifierKey.alt}),
      ],
      gamepadBindings: <GamepadBinding>[_gDpadUp],
    ),
    // 制卡（= 点弹窗里的「＋」）。默认 Ctrl+Enter，与阅读器既有的
    // readerCreateCardFromPopup 同键：两者是同一件事在不同焦点归属下的两条执行路径，
    // 键位若不一致，用户在阅读器和在 app 外查词窗就得记两个键。查词弹窗在每个界面的
    // 分派计划里是本 scope 全部通道的条件覆盖层（BUG-5968），阅读器的覆盖层排在页面层之前，
    // 两者同键登记为有意遮蔽（`ShortcutSurface.layers`）：弹窗可见时由覆盖层执行，
    // 点的是同一个按钮。
    ShortcutAction.popupMineEntry: ShortcutBindingSet(
      keyboardBindings: <InputBinding>[
        _key(LogicalKeyboardKey.enter, {ModifierKey.ctrl}),
      ],
      // 手柄 X = 制卡（P2）。阅读器 / 视频页的弹窗覆盖层排在页面层之前：弹窗可见时
      // X 制卡压过有声书下一句 / 上一句（不然制卡在这两个页面永远不可达），弹窗关着
      // 时 X 照旧归页面；漫画 / 首页词典的覆盖层排在页面层之后，它们没占 X，弹窗制卡
      // 直达。两种遮蔽都在分派计划里登记（`intentionalShadows`）。
      gamepadBindings: const <GamepadBinding>[_gX],
    ),
    // 发音（P2 新增）：默认只有手柄 Y——键盘/鼠标用户点按钮已经够近，而手柄用户
    // 此前没有任何非光标模式的发音入口。执行体是点第一个可见词条的发音按钮
    // （fushiPopupPlayFirstAudio，与制卡同一「点按钮不另起桥」纪律）。
    ShortcutAction.popupPlayAudio: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gY],
    ),
    // 目录 / 内容内搜索（PR #5330）：T 开关总目录、Ctrl+F（macOS 表自动换成 ⌘F）打开
    // 搜索，与浏览器 / 阅读器「查找」的肌肉记忆一致。只在弹窗可见时由覆盖层解析：阅读器
    // 的 T（readerOpenMenu）/ Ctrl+F（readerOpenNavigation）与视频页的 Ctrl+F（字幕列表
    // 搜索）在弹窗开着时让给弹窗（阅读器 / 视频页覆盖层排在页面层之前），首页库搜索与
    // 浏览器页内查找的 Ctrl+F 仍归页面（覆盖层排在页面层之后），都登记为有意遮蔽。
    // 手柄 Select（Xbox View / PS Create / Switch −）开关目录：所有界面的出厂表都没占它；
    // 用户把手柄查词模式设成「Select 切换」时 Select 先被模式截走（模式键不进注册表，
    // 排在一切页面分派之前），那时目录只能改绑别的键。搜索不配手柄键：要打字。
    ShortcutAction.popupToggleToc: _kb(
      [_key(LogicalKeyboardKey.keyT)],
      [_gSelect],
    ),
    ShortcutAction.popupOpenFind: _kb([
      _key(LogicalKeyboardKey.keyF, {ModifierKey.ctrl}),
    ]),
    // 上 / 下一个词典、到顶 / 到底：屏上有跳转按钮排，出厂不占键。
    ShortcutAction.popupPrevDictionary: const ShortcutBindingSet(),
    ShortcutAction.popupNextDictionary: const ShortcutBindingSet(),
    ShortcutAction.popupScrollTop: const ShortcutBindingSet(),
    ShortcutAction.popupScrollBottom: const ShortcutBindingSet(),

    // 手柄查词模式（2026-11-22 统一设计）。制卡 X / 发音 Y 与弹窗兜底键、游戏内
    // 查词卡片同键：用户松开 L1 后对着同一个弹窗仍按同一个键。controllerLookup
    // 自成 界面，只在模式激活时解析，与页面键位互不遮蔽。
    ShortcutAction.controllerLookupCursorLeft: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gDpadLeft],
    ),
    ShortcutAction.controllerLookupCursorRight: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gDpadRight],
    ),
    ShortcutAction.controllerLookupLineUp: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gDpadUp],
    ),
    ShortcutAction.controllerLookupLineDown: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gDpadDown],
    ),
    ShortcutAction.controllerLookupToggleGranularity: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gL3],
    ),
    ShortcutAction.controllerLookupShrinkEnd: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gRsLeft],
    ),
    ShortcutAction.controllerLookupExtendEnd: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gRsRight],
    ),
    ShortcutAction.controllerLookupMine: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gX],
    ),
    ShortcutAction.controllerLookupPlayAudio: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gY],
    ),
    ShortcutAction.controllerLookupNextEntry: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gRT],
    ),
    ShortcutAction.controllerLookupPrevEntry: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gLT],
    ),
    ShortcutAction.controllerLookupEnterResult: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gA],
    ),
    ShortcutAction.controllerLookupCloseOrExit: const ShortcutBindingSet(
      gamepadBindings: <GamepadBinding>[_gB],
    ),
  };

  // SRS 复习页的 Ctrl 组合键（桌面默认；macOS 另加 ⌘ 版本，见 [_withMetaTwins]）。
  static final List<InputBinding> _srsReviewUndoKeys = <InputBinding>[
    _key(LogicalKeyboardKey.keyZ, {ModifierKey.ctrl}),
  ];
  static final List<InputBinding> _srsReviewZoomInKeys = <InputBinding>[
    _key(LogicalKeyboardKey.equal, {ModifierKey.ctrl}),
    _key(LogicalKeyboardKey.add, {ModifierKey.ctrl}),
    _key(LogicalKeyboardKey.numpadAdd, {ModifierKey.ctrl}),
  ];
  static final List<InputBinding> _srsReviewZoomOutKeys = <InputBinding>[
    _key(LogicalKeyboardKey.minus, {ModifierKey.ctrl}),
    _key(LogicalKeyboardKey.numpadSubtract, {ModifierKey.ctrl}),
  ];
  static final List<InputBinding> _srsReviewZoomResetKeys = <InputBinding>[
    _key(LogicalKeyboardKey.digit0, {ModifierKey.ctrl}),
    _key(LogicalKeyboardKey.numpad0, {ModifierKey.ctrl}),
  ];

  /// [keys] 原样保留，再为每条带 Ctrl 的绑定补一条 Ctrl→⌘ 的孪生绑定（⌘ 在前）。
  ///
  /// SRS 复习页改造前写死的判据是「Ctrl **或** ⌘」，macOS 上两者都能撤销 / 缩放；
  /// 通用的 Ctrl→Meta 替换会丢掉 Ctrl 那一半，所以这几条在 macOS 走覆盖表。
  static List<InputBinding> _withMetaTwins(List<InputBinding> keys) =>
      <InputBinding>[
        for (final InputBinding b in keys)
          if (b.modifiers.contains(ModifierKey.ctrl))
            InputBinding(
              key: b.key,
              modifiers: Set<ModifierKey>.of(b.modifiers)
                ..remove(ModifierKey.ctrl)
                ..add(ModifierKey.meta),
            ),
        ...keys,
      ];

  /// BUG-2948：桌面默认里在 macOS 上**被系统先截走**、app 永远收不到的键，换成
  /// macOS 上空闲的同义键（只换键盘通道，手柄 / 鼠标照桌面默认）。
  /// * 有声书播放 / 暂停：桌面 Ctrl+Space 经 Ctrl→Meta 换成 Cmd+Space = Spotlight；
  ///   Ctrl+Space 本身又是 macOS「切换输入法」（日语学习者必开）。Option+Space 空闲。
  /// * 窗口全屏：F11 是 macOS「显示桌面」，且笔记本 F 行默认是媒体键。Ctrl+Cmd+F 是
  ///   macOS 标准全屏键（Runner 菜单「Enter Full Screen」同键，Flutter 先拿到并消费）。
  /// 老用户没改过的旧默认由 `FushiShortcutRegistry` 的 v13 迁移换过来。
  /// * 浏览器切标签页：Ctrl→Meta 会得到 Cmd+Tab = 系统切换 App。Safari / Chrome
  ///   在 macOS 上同样认 Ctrl+Tab，另加 Apple 惯例 ⌘⇧] / ⌘⇧[。
  /// * 浏览器后退 / 前进：Apple 惯例 ⌘[ / ⌘]（Safari / Chrome 同键）。后退刻意不放
  ///   ⌥←（universal globalBack 的默认键，见 [_desktop] 的注释）。
  static final Map<ShortcutAction, List<InputBinding>>
  _macOSKeyboardOverrides = <ShortcutAction, List<InputBinding>>{
    ShortcutAction.audiobookPlayPause: <InputBinding>[
      _key(LogicalKeyboardKey.space, {ModifierKey.alt}),
    ],
    ShortcutAction.globalToggleFullscreen: <InputBinding>[
      _key(LogicalKeyboardKey.keyF, {ModifierKey.ctrl, ModifierKey.meta}),
    ],
    ShortcutAction.webBrowserNextTab: <InputBinding>[
      _key(LogicalKeyboardKey.tab, {ModifierKey.ctrl}),
      _key(LogicalKeyboardKey.bracketRight, {
        ModifierKey.meta,
        ModifierKey.shift,
      }),
    ],
    ShortcutAction.webBrowserPreviousTab: <InputBinding>[
      _key(LogicalKeyboardKey.tab, {ModifierKey.ctrl, ModifierKey.shift}),
      _key(LogicalKeyboardKey.bracketLeft, {
        ModifierKey.meta,
        ModifierKey.shift,
      }),
    ],
    ShortcutAction.webBrowserBack: <InputBinding>[
      _key(LogicalKeyboardKey.bracketLeft, {ModifierKey.meta}),
      _key(LogicalKeyboardKey.browserBack),
    ],
    ShortcutAction.webBrowserForward: <InputBinding>[
      _key(LogicalKeyboardKey.bracketRight, {ModifierKey.meta}),
      _key(LogicalKeyboardKey.browserForward),
    ],
    // macOS：⌘H 是系统「隐藏应用」、⌥D 打出 ∂、⌘F4 / F6 不是 Mac 习惯，按 Safari
    // 键位换：历史 ⌘Y、书签 ⌥⌘B、下载 ⌥⌘L、地址栏只留 ⌘L、关标签只留 ⌘W。
    ShortcutAction.webBrowserCloseTab: <InputBinding>[
      _key(LogicalKeyboardKey.keyW, {ModifierKey.meta}),
    ],
    ShortcutAction.webBrowserFocusAddress: <InputBinding>[
      _key(LogicalKeyboardKey.keyL, {ModifierKey.meta}),
    ],
    ShortcutAction.webBrowserHistoryOpen: <InputBinding>[
      _key(LogicalKeyboardKey.keyY, {ModifierKey.meta}),
    ],
    ShortcutAction.webBrowserBookmarksOpen: <InputBinding>[
      _key(LogicalKeyboardKey.keyB, {ModifierKey.meta, ModifierKey.alt}),
    ],
    ShortcutAction.webBrowserDownloadsOpen: <InputBinding>[
      _key(LogicalKeyboardKey.keyL, {ModifierKey.meta, ModifierKey.alt}),
    ],
    // SRS 复习页：⌘ 与 Ctrl 都认（与改造前一致），见 [_withMetaTwins]。
    ShortcutAction.srsReviewUndo: _withMetaTwins(_srsReviewUndoKeys),
    ShortcutAction.srsReviewZoomIn: _withMetaTwins(_srsReviewZoomInKeys),
    ShortcutAction.srsReviewZoomOut: _withMetaTwins(_srsReviewZoomOutKeys),
    ShortcutAction.srsReviewZoomReset: _withMetaTwins(_srsReviewZoomResetKeys),
  };

  static final Map<ShortcutAction, ShortcutBindingSet> _macOS = {
    for (final entry in _desktop.entries)
      entry.key: ShortcutBindingSet(
        keyboardBindings:
            _macOSKeyboardOverrides[entry.key] ??
            entry.value.keyboardBindings
                .map((b) {
                  // app 外全局查词热键**不做** Ctrl→Meta：⌘⌥D 是 macOS 系统级「打开/关闭
                  // Dock 隐藏」快捷键，系统热键先于应用的 RegisterEventHotKey 处理，
                  // 应用永远收不到。Ctrl⌥D 在 macOS 上空闲，保持与 Windows 同键。
                  if (entry.key == ShortcutAction.globalExternalLookup) {
                    return b;
                  }
                  if (b.modifiers.contains(ModifierKey.ctrl)) {
                    final newMods = Set<ModifierKey>.of(b.modifiers)
                      ..remove(ModifierKey.ctrl)
                      ..add(ModifierKey.meta);
                    return InputBinding(key: b.key, modifiers: newMods);
                  }
                  return b;
                })
                .toList(growable: false),
        gamepadBindings: entry.value.gamepadBindings,
        mouseBindings: entry.value.mouseBindings,
        // 滚轮绑定的修饰键不做 Ctrl→Meta 替换：Alt+滚轮在 macOS 上同样空闲，而
        // Ctrl+滚轮在 macOS 是系统缩放，替换过去反而撞系统手势。
        wheelBindings: entry.value.wheelBindings,
      ),
  };

  static final Map<ShortcutAction, ShortcutBindingSet> _mobile = {
    for (final action in ShortcutAction.values)
      action: () {
        final desktop = _desktop[action]!;
        switch (action.scope) {
          // 浏览器同档：平板 / DeX / 外接键盘上 Ctrl+T 之类照样该用，没有外接键盘的
          // 设备上永不触发。
          case ShortcutScope.reader:
          case ShortcutScope.video:
          case ShortcutScope.manga:
          case ShortcutScope.webBrowser:
          case ShortcutScope.music:
          case ShortcutScope.musicPlayer:
          // SRS 复习页：平板 / 外接键盘上空格翻面、数字评分照样要用；手柄 A 翻面是
          // Android 上改造前就有的行为。
          case ShortcutScope.srsReview:
            return ShortcutBindingSet(
              keyboardBindings: desktop.keyboardBindings,
              gamepadBindings: desktop.gamepadBindings,
            );
          case ShortcutScope.audiobook:
            return ShortcutBindingSet(
              gamepadBindings: desktop.gamepadBindings,
              // Android 可接鼠标，保留中键 seek 绑定（移动端无害）。
              mouseBindings: desktop.mouseBindings,
            );
          // 库页搜索（2026-10-14 用户拍板）：平板 / 手机接外接键盘时库页搜索仍要
          // 能用 Ctrl+F（iPad ⌘F，见 [_iOS]）与 `/`，所以它单独保留键盘绑定。只放
          // 开这一条、不放开整个 home 组：home 组其余键（Ctrl+数字跳页签、Ctrl+K
          // 跳查词搜索…）在移动端没有对应的心智与可见入口，放开会让外接键盘上的
          // 组合键被首页悄悄吃掉。它的执行体是库页外壳的 FushiHeaderSearchKeys，
          // 不经 home 页派发，裸 `/` 在输入框里照常放行给输入框，软键盘不受影响。
          case ShortcutScope.home when action == ShortcutAction.librarySearch:
            return ShortcutBindingSet(
              keyboardBindings: desktop.keyboardBindings,
              gamepadBindings: desktop.gamepadBindings,
              mouseBindings: desktop.mouseBindings,
            );
          // 焦点导航（枚举名 gamepad）：平板 / DeX 的外接键盘同样用方向键移焦，键盘
          // 默认（与桌面同一组裸方向键 / Enter）保留，没有外接键盘的设备上永不触发。
          case ShortcutScope.gamepad:
            return ShortcutBindingSet(
              keyboardBindings: desktop.keyboardBindings,
              gamepadBindings: desktop.gamepadBindings,
            );
          case ShortcutScope.home:
          case ShortcutScope.global:
            return ShortcutBindingSet(
              gamepadBindings: desktop.gamepadBindings,
              // Android 可接鼠标（平板 / DeX / 桌面模式），与 audiobook 的中键
              // seek 同档保留鼠标绑定。丢掉它会让 globalContextMenu 在移动端解析
              // 不到——接了鼠标的 Android 上右键菜单会**整个消失**（改造前
              // `onSecondaryTap` 在 Android 一样有效）。没有鼠标的设备上永不触发。
              mouseBindings: desktop.mouseBindings,
            );
          // universal（「返回上一级」）与 reader/video/manga 同档：键盘绑定在移动端
          // 也保留。移动端主路径是系统返回手势 / 手柄 B，但外接键盘（平板 / DeX /
          // Android 桌面模式）上 Esc 同样该退一层——这三个媒体 scope 早就是这么做的，
          // 「返回」没有理由更弱。没有外接键盘的设备上它永不触发，无害。
          case ShortcutScope.universal:
            return ShortcutBindingSet(
              keyboardBindings: desktop.keyboardBindings,
              gamepadBindings: desktop.gamepadBindings,
            );
          // TODO-1066：移动端「app 外查词」= 纯系统 PROCESS_TEXT / 分享 / 悬浮球
          // 触发，操作系统不允许第三方注册系统级文本选择热键，故此 scope 在移动端
          // 无任何 app 内绑定（设置页对该 scope 显示系统级说明文案，不渲染可改键行）。
          case ShortcutScope.globalExternal:
            return const ShortcutBindingSet();
          // 查词弹窗的词条导航是纯滚轮通道：Android 可接鼠标（平板 / DeX / 桌面
          // 模式），滚轮事件同样到达弹窗 WebView 的 popup.js，故移动端保留桌面的
          // Alt+滚轮默认；没有鼠标的设备上它永不触发，无害。
          // 制卡键（popupMineEntry）刻意不进移动端：它的 JS 判定只对**桌面 app 外**的
          // 裸 WebView2 查词窗启用（in-app 宿主注入 null，由 Dart 派发），而移动端的两个
          // 弹窗宿主（Android 悬浮词典 / 独立查词页）都是 Flutter 宿主、没有 Dart 侧接线，
          // 给了绑定也永不触发——「设置里能配、按了没反应」比没有这个选项更糟。
          // 与 globalExternal 在移动端返回空绑定同理。
          // 手柄绑定（P2）移动端保留：Android 的手柄键经页面 Actions →
          // 全局 wrapper 的弹窗兜底同样走 Dart 派发，与桌面同一条链。
          case ShortcutScope.dictionaryPopup:
            return ShortcutBindingSet(
              wheelBindings: desktop.wheelBindings,
              gamepadBindings: desktop.gamepadBindings,
            );
          // 手柄查词模式只有手柄通道，移动端与桌面同一套键位（Android 手柄经
          // GamepadService 的早期键处理进模式，与桌面轮询同一条链）。
          case ShortcutScope.controllerLookup:
            return ShortcutBindingSet(gamepadBindings: desktop.gamepadBindings);
        }
      }(),
  };

  /// iOS / iPadOS：与 Android 同一份移动端默认，只有保留了键盘绑定的库页搜索
  /// 按 Apple 惯例换成 ⌘F（与 macOS 同键；`/` 不变）。
  ///
  /// 浏览器（webBrowser）刻意**不**换成 ⌘ 键位：与 reader / video / manga 一样沿用
  /// 移动端（= 桌面 Ctrl）键位，守卫 `library_search_shortcut_migration_test` /
  /// `shortcut_defaults_test` 钉死「除 librarySearch 外 iOS 与 Android 逐项相同」。
  /// 要给 iPad 外接键盘换成 ⌘T / ⌘L 需先改那两条守卫的契约。
  static final Map<ShortcutAction, ShortcutBindingSet> _iOS = {
    for (final entry in _mobile.entries)
      entry.key: entry.key == ShortcutAction.librarySearch
          ? ShortcutBindingSet(
              keyboardBindings:
                  _macOS[ShortcutAction.librarySearch]!.keyboardBindings,
              gamepadBindings: entry.value.gamepadBindings,
              mouseBindings: entry.value.mouseBindings,
            )
          : entry.value,
  };
}
