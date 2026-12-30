// GENERATED-NOTE: extracted from video_fushi_page.dart (TODO-590 batch16).
part of '../video_fushi_page.dart';

/// 字幕的内容语言：用户对本视频手动指定（VideoBooks.language）> 所在作品的默认语言 > 当前字幕轨声明的
/// language > 全局默认内容语言。三档全空 → null，字幕层退回历史兜底链（逐像素不变）。
///
/// 顺便登记为**查词来源语言**：在视频里查词时，词头是字幕里的那个词，语言由字幕
/// 决定。这是个纯标量登记，不触发重建，所以放在 build 路径上是安全的；写在这里是
/// 因为字幕轨可以中途切换（换轨即换语言），而这是唯一同时知道「视频 + 当前轨」的
/// 地方。
extension _VideoSubtitleLanguage on _VideoFushiPageState {
  String? _resolveSubtitleLanguage(VideoPlayerController controller) {
    final String? resolved = resolveContentLanguage(
      explicit: _declaredContentLanguage,
      metadata: controller.currentSubtitleLanguage,
      globalDefault: appModel.prefsRepo.defaultContentLanguage,
    );
    appModel.currentLookupLanguage = resolved;
    return resolved;
  }
}

/// Video-layout / render-tree domain methods extracted via part-of (TODO-590
/// batch16); shared private scope. Behaviour-preserving: every body is moved
/// character-for-character with no edits — no `State.setState(...)` call lives in
/// this block (only doc comments mention setState),
/// so no `_rebuild(...)` forwarder is needed; no `@override` member is moved, so
/// no forwarder is needed; no host `static` member is referenced, so no
/// `_VideoFushiPageState.`-qualification is required (unlike batch11/12). Every
/// symbol the bodies touch is an instance getter/field/method resolved through
/// the shared private scope.
///
/// This is the tail render-tree block: the contiguous run from [_buildVideoBody]
/// through the subtitle drag-adjust helpers (end of the file). It covers the
/// page body and the full media_kit-controls subtree that ride into the
/// fullscreen route via the shared controls builder: the video body
/// ([_buildVideoBody]), the controls wrappers and inner tree
/// ([_buildVideoControls] / [_videoControlsHoverWrap] / [_buildCursorOverlay] /
/// [_buildVideoControlsInner]), the right-edge action rail and its hover
/// keep-alive helpers ([_railHoverKeepAlive] / [_lockButtonHoverKeepAlive] /
/// [_buildVideoSideActionRail] / [_buildVideoSideRailFor] /
/// [_mergeRailSafeAreaPadding]), the push-aside subtitle/episode side-panel
/// layout ([_videoWithSubtitlePanel]) and the immersive lock toggle button
/// ([_buildLockToggleButton]).
///
/// `build(BuildContext)` (the @override entry point) stays in the main shell — it
/// only delegates to [_buildScaffold]. [_buildScaffold] / [_pageDropTarget] and
/// the pointer/gesture handlers ([_handleVideoPointerUp] / [_handleDoubleTapSeek]
/// / [_handleSecondaryTap] / [_buildVideoContextMenuItems])
/// also stay in the main shell: they sit between `build` and [_buildVideoBody] and
/// are not part of this contiguous render-tree run (cutting them would require
/// splitting a non-contiguous subset).
/// 字幕 / 弹幕这类画在视频平面上的图形层：HDR 输出时按显示器的 SDR 白电平压到
/// HDR 图形白（[hdrGraphicsWhiteScale]），与 mpv 输出的画面同一亮度基准；其余情况
/// 原样。只重建滤镜一层，[child] 不随 HDR 输出状态 / 显示器信息重建。
Widget _hdrGraphicsWhiteLevel(VideoPlayerController controller, Widget child) {
  return ListenableBuilder(
    listenable: Listenable.merge(<Listenable>[
      controller.hdrCompositorActive,
      controller.hdrDisplayInfo,
    ]),
    builder: (BuildContext _, Widget? subtree) => HdrGraphicsWhiteLevel(
      linearScale: hdrGraphicsWhiteScale(
        outputActive: controller.hdrOutputActive,
        display: controller.hdrDisplayInfo.value,
      ),
      child: subtree!,
    ),
    child: child,
  );
}

extension _VideoLayout on _VideoFushiPageState {
  /// 视频本体：media_kit [Video] + 可点字幕 overlay。查词浮层栈不在这里渲染——它走
  /// 根 Overlay（[_syncPopupOverlay] / [_buildPopupOverlay]），以便全屏时浮在全屏
  /// 路由之上。每次 build 在 post-frame 同步根 Overlay 与当前栈。
  Widget _buildVideoBody(
    VideoPlayerController controller,
    VideoController videoController,
  ) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncPopupOverlay());
    final ({
      MaterialVideoControlsThemeData mobile,
      MaterialDesktopVideoControlsThemeData desktop,
    })
    controlsTheme = _currentVideoControlsTheme(controller, _controlLayout);
    // 两层主题嵌套：[AdaptiveVideoControls] 按平台互斥择一渲染（桌面读 Desktop
    // 主题、移动读 Material 主题），故同时提供两套互不干扰，让字幕/音轨/设置入口
    // 在桌面、移动、全屏三种场景都可达。嵌套顺序不影响——各自被对应平台 controls 读取。
    // 'B' 切换字幕模糊（TODO-134）已并入可重映射注册表（video scope），随其它视频键
    // 一起走**页级 press-time 单通道**（[_handleVideoKeyboardShortcut] →
    // [resolveVideoKeyboardShortcut]，挂在 [_wrapVideoGamepadControls] 上），不再需要
    // 本页内层的独立 CallbackShortcuts。media_kit 那层的 `keyboardShortcuts` 现在是
    // 显式空表（见 controls_theme.part.dart）——它只包 `AdaptiveVideoControls` 子树，
    // 够不到面板，正是 BUG-1864 的 scope≠mount 根因。「长按不连发」由
    // [kVideoPressEdgeOnlyActions] 在那条通道上翻译成「重复沿不消费」。
    //
    // BUG-3685：探针挂在本页路由里，路由被压住 / 回到栈顶时刷新根 Overlay 浮层。
    return LookupOwnerRouteProbe(
      onChanged: _onLookupOwnerRouteChanged,
      child: VideoControlsThemePair(
        mobile: controlsTheme.mobile,
        desktop: controlsTheme.desktop,
        // 字幕跳转列表「真 push-aside」（TODO-121）：面板可见时把 Video 包进
        // Row[Expanded(Video), 面板列]，画面真挤窄、不被遮（见 [_videoWithSubtitlePanel]）。
        child: _videoWithSubtitlePanel(
          controller,
          // macOS Retina：让 mpv 直接渲染到画面实际占用的物理像素（IINA 同款做法），
          // 否则 1080p 片源在 Retina 上永远是「原生纹理被 Flutter 双线性拉大」= 发虚。
          // 非 macOS 恒透传（见 [VideoBackingRenderSize]）。
          VideoBackingRenderSize(
            controller: videoController,
            videoSize: videoNativeSizeOf(
              controller.videoWidth,
              controller.videoHeight,
            ),
            fit: videoFitModeToBoxFit(_videoFitMode),
            child: Video(
              controller: videoController,
              // BUG-2544：**由本页接管**「切后台暂停 / 回前台续播」，故显式关掉 media_kit
              // 自带的那套。media_kit 的默认值是 `pauseUponEnteringBackgroundMode: true` +
              // `resumeUponEnteringForegroundMode: false`（video_texture.dart 的构造器默认
              // 参数），即**暂停了却永远不恢复**——用户报「视频切屏会暂停，切回来没续上」
              // 就是这条不对称链：它在 `paused`/`detached` 里 pause 并把「暂停前在播」的标记
              // 记在自己的私有字段上，回前台那一支被 `resumeUponEnteringForegroundMode`
              // 默认 false 直接跳过，而标记本身只在恢复分支里清，外面谁也读不到。
              // 不选「只把 resume 打开」而选整套接管，有三个理由：
              //  ① 全屏路由另起一个 [Video]（[fullscreen.part.dart]）而窗口侧这棵仍挂载，
              //     两个 VideoState 各自是 observer、各自持一份标记，暂停/恢复要靠两边
              //     恰好只有一个抢到 `state.playing == true` 才不打架；
              //  ② 恢复必须排在 [_refreshDecodeAfterResumeIfNeeded] 的重建 seek **之后**
              //     （BUG-1863），而第三方 observer 的通知顺序不是本页能定的；
              //  ③ 查词浮层那条暂停与后台暂停记在同一个 [PlaybackHoldSet] 里，
              //     后台恢复必须和它互斥，判据得在本页可读、可测。
              // 接管后的实现见 [_VideoFushiPageState.didChangeAppLifecycleState] 的
              // `paused` 分支与 [_resumeAfterBackgroundIfNeeded]。
              pauseUponEnteringBackgroundMode: false,
              // 用本页持有的 FocusNode 替换 Video 内置的匿名节点，以便覆盖层（对话框 /
              // bottom sheet / 文件选择器）关闭后能主动把键盘焦点还给它，恢复空格等内置
              // 快捷键（见 [_focusOwnership]）。
              focusNode: _videoFocusNode,
              // 禁用 media_kit 内置 SubtitleView（TODO-080/092，BUG-190）：字幕统一由
              // [VideoSubtitleOverlay] 单层承载（cue 同步 + 逐字查词）。SubtitleView 默认
              // visible:true，会把 libmpv 解析的字幕渲染成一整块不可点 Text（白字 +
              // 0xaa000000 半透明黑底），叠在可点 overlay 之上 → 点字幕穿透到 media_kit
              // 自己的手势层（落句首词/点不到句中/呼出键盘，080-3）、随字幕轨异步刷新时有
              // 时无（080-1 随机透明）、横竖屏 Video 子树重建时残留黑底（092）。这里显式
              // visible:false 让 video_texture.dart 的 `if(...visible && ...)` 不渲染
              // SubtitleView；窗口与全屏共享 videoViewParametersNotifier，全屏路由侧再显式
              // 覆盖一次（不靠隐式传播，消除快照时机竞态）。
              subtitleViewConfiguration: const SubtitleViewConfiguration(
                visible: false,
              ),
              // 窗口模式画面缩放/比例由用户偏好 [_videoFitMode] 决定（TODO-152 子B），
              // 新安装默认 [VideoFitMode.contain] → `BoxFit.contain` 保持比例完整适应；
              // 已有用户偏好 [cover]/[fill] 会按持久化值恢复；
              // 不会被新安装初始值覆盖。
              // 根因背景：media_kit 默认 `BoxFit.contain` 在「媒体框宽高比 ≠ 视频宽高比」时
              // 两侧补黑。桌面虽有窗口比例锁（[_syncWindowAspectRatioLock] → window_manager
              // `setAspectRatio`），但其 Windows 实现只在用户**拖动窗口边框**时（WM_SIZING）
              // 约束比例、不矫正当前窗口尺寸 → 非全屏非最大化的当前窗口若比例不等于视频，
              // contain 仍留黑边（平台限制）。用户改选 [VideoFitMode.cover] 即铺满并裁切
              // 超出边缘（比例锁稳态下窗口贴合视频比例 → cover≈contain 几乎不裁）；
              // [VideoFitMode.fill] 则拉伸填满。
              // 字幕是独立 overlay 层（[VideoSubtitleOverlay]，不在 [Video] 内）不受裁切影响。
              // 全屏路由的 Video 在其 builder 内读同一 [_videoFitMode] 换算，跟随同偏好。
              fit: videoFitModeToBoxFit(_videoFitMode),
              // letterbox/pillarbox 填充色固定纯黑（TODO-053）：cover 稳态下无外围，但
              // 视频解码前 / 极端比例残留边缘仍按播放器惯例用黑底，不跟随主题 surface。
              // 网页档透明：站点画面在下面的 WebView2 子窗口里（底层合成），页面自己铺黑边
              // （glue 的 video-only 样式给 <video> 垫黑底）。
              fill: _driver.videoShowsThroughPage
                  ? Colors.transparent
                  : Colors.black,
              // 字幕 overlay + 拖拽挂载都包进 controls builder：media_kit 全屏推独立 root
              // 路由并复用同一 controls，故 overlay 随全屏一起进路由，全屏时字幕仍显示且
              // 可点查词、拖字幕也能挂载（见 [_buildVideoControls]）。
              controls: (VideoState state) =>
                  _buildVideoControls(state, controller),
              // BUG-221: 替换 media_kit 默认全屏方向回调，禁止移动端退全屏时
              // `setPreferredOrientations([])` 弹回竖屏。自建全屏路由（[_pushNeutralizedVideoFullscreen]）
              // 经 `state.widget.onEnterFullscreen`/`onExitFullscreen` 取的就是这俩，故窗口侧设
              // 一次即覆盖全部全屏方向行为。移动端门控在 helper 内（只锁横屏，永不放开方向）；
              // 桌面转调 media_kit 默认回调，保留「全屏 = OS 窗口真全屏」（不碰设备方向）。
              onEnterFullscreen: _enterVideoNativeFullscreen,
              onExitFullscreen: _exitVideoNativeFullscreen,
            ),
          ),
          surfaceKey: _videoSurfaceKey,
        ),
      ),
    );
  }

  /// media_kit `controls` builder：默认桌面控制条 + 可点字幕 [VideoSubtitleOverlay]
  /// 叠加。返回的 widget 同时用于普通与全屏路由（media_kit 复用同一 builder），
  /// 故全屏时字幕一并显示。
  Widget _buildVideoControls(
    VideoState state,
    VideoPlayerController controller,
  ) {
    // 拖字幕文件到正在播放的视频上 → 即时挂载（asbplayer 式）。包在 controls
    // overlay 层（而非 [_buildVideoBody] 外层）：media_kit 全屏推独立 root 路由、
    // 复用同一 controls builder，故拖拽目标随全屏一起进路由——窗口与全屏两种场景
    // 用同一个目标都能挂载（覆盖 overlay 即视频可视区）。仅桌面三端启用
    // （[FushiFileDropTarget] 内部门控），其余平台透传 child 零开销。只取第一个
    // 受支持字幕；拖入纯视频/图片等忽略。desktop_drop 只接管 OS 文件拖放、不吃
    // Flutter 指针事件，故内层字幕点击查词（onCharTap）不受影响；不夺焦故无需
    // _focusOwnership。
    //
    // [VideoControlsFocusGate]：全屏路由在栈上时卸载窗口侧本子树（全屏侧实例因
    // 能看到 FullscreenInheritedWidget 不受影响），保证共享 [_videoFocusNode]
    // 任意时刻只被一个 Focus 持有——否则退全屏后节点被摘成永久孤儿、全部快捷键
    // 死亡（见 gate 的类文档，TODO-040/042 根因）。顺带保证 [_videoControlsContext]
    // 在全屏期间必是全屏子树的 context（窗口侧 Builder 不再运行），Esc/F 的
    // isFullscreen 判定不会被窗口侧重建覆写。
    return VideoControlsFocusGate(
      fullscreenRouteActive: _videoFullscreenActive,
      child: _wrapVideoControlsBackKey(
        // 控制条密度档（小窗 / 窄窗按档缩控件，见 video_controls_density.dart）依赖
        // **播放区实际尺寸**，而尺寸只有到布局期才知道。把整棵 controls 子树都建在
        // 布局期回调里：theme、字幕避让 reserve、底部细进度条读到的都是**同一帧同一
        // 个值**，不会出现「theme 已经缩了、字幕还按旧几何让位」的跨帧错位。约束恒
        // 有界（本 builder 由 media_kit 铺在 Video 上），非有限 / 0 的退化情形由
        // [resolveVideoControlsDensity] 兜回 full 档。
        // 只在**换档**时重建：字幕跳转侧栏开 / 关的宽度动画每帧都改播放区宽度，裸
        // LayoutBuilder 会把整套 chrome 重建几十次（字幕列表开关卡顿）。
        VideoControlsDensityBuilder(
          surface: _miniSurface,
          builder: (BuildContext context, VideoControlsDensitySpec spec) {
            _activeControlsDensity = spec;
            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                _buildAudioOnlyBackdrop(controller),
                _buildVideoControlsInner(state, controller),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 纯音频（专辑曲目等）没有画面：在 controls 最底层垫一张封面（无封面时一个
  /// 音符图标），代替一整片黑。
  ///
  /// 放在 controls builder 里而不是 [Video] 外面：controls 由 media_kit 铺在纹理
  /// 之上、字幕 / 控制条之下，窗口与全屏路由复用同一 builder，一处覆盖两种场景。
  /// libmpv 若自己把音频内嵌封面当画面解码出来（[hasFirstFrame]），就让位给它。
  Widget _buildAudioOnlyBackdrop(VideoPlayerController controller) {
    if (!controller.isAudioOnly) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? _) {
        if (controller.hasFirstFrame) return const SizedBox.shrink();
        final String? cover = rootRegistry.tryResolveNullable(
          _bookRow?.coverPath,
        );
        final Widget placeholder = FushiIcon(
          Icons.music_note_rounded,
          size: 96,
          // 压在固定深色底上，前景走 chrome 固定亮色体系（不随主题）。
          color: videoChromeNeutralForeground.withValues(alpha: 0.24),
        );
        return IgnorePointer(
          child: ColoredBox(
            color: Colors.black,
            child: Center(
              child: cover == null || cover.isEmpty
                  ? placeholder
                  : Image(
                      image: resizedFileImage(File(cover), width: 1920),
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => placeholder,
                    ),
            ),
          ),
        );
      },
    );
  }

  /// BUG-1862：把「返回上一级」键的兜底装在 controls builder 的**最外层**，覆盖那些
  /// 挂在 media_kit controls 旁边、却不在它快捷键表作用域里的自建 overlay。
  ///
  /// 历史成因：当时视频快捷键是一张冻结的 activator 表，装在 media_kit 自己的
  /// [CallbackShortcuts] 上，而那层只包住 media_kit 的 controls 子树；本页的设置 / 速度
  /// / 章节侧栏、side rail、控制按钮 popover、布局编辑层都是本 builder 里 [Stack] 的
  /// **兄弟节点**。侧栏打开时 `PanelFocusScope` 会把键盘焦点领进侧栏，于是 Esc 的冒泡
  /// 路径根本不经过那张表，一路走到全局 back 把整页 pop 掉——用户看到「侧栏开着按 Esc，
  /// 页面退了、侧栏还在」。本层是这些 overlay 的共同祖先，两种场景一并覆盖。
  ///
  /// **BUG-1864 之后那个根因已经在上游修掉**：整表上提到 [_wrapVideoGamepadControls] 的
  /// press-time 单通道（窗口 `build()` 与全屏路由 `pageBuilder` 的唯一共同外层，也是
  /// 面板的祖先），media_kit 那层只留一张显式空表。当年「面板持焦 ⇒ 够不着那张表」的
  /// 缺口——包括这段注释原来记为「全屏模式下是已知缺口」的 push-aside 字幕跳转列表
  /// （TODO-314）与剧集轨（TODO-638）——都由页级通道覆盖了。
  ///
  /// 本层因此**不再是 Esc 的唯一依靠，但也不是死代码**：它是页级通道的后代，冒泡先到
  /// 这里，且判据比页级那条宽一档——页级通道在文本框持焦时按 [editableFocusClaimsKey]
  /// 整条让位（裸 Esc 属于让位范围），本层不看文本框、照常吃 Esc 去关一层。于是「本
  /// builder [Stack] 内某个兄弟层（侧栏等）的输入框里按 Esc 先关掉那一层」只有本层给得
  /// 出。覆盖面仍以本 builder 的 [Stack] 为界：push-aside 字幕跳转列表与剧集轨由
  /// [_videoWithSubtitlePanel] 包在 `Video` **外面**，是本 builder 的兄弟而非后代，它们
  /// 的 Esc 走页级通道。两层的执行体是同一个 [_dismissTopForegroundLayer]，且本层只在
  /// **真的关掉了一层**时消费，语义不会打架。
  ///
  /// 只在 [_dismissTopForegroundLayer] **真的关掉了一层**时消费按键；没有前台层可关时
  /// 返回 [KeyEventResult.ignored] 原样放行，退全屏 / 退页仍走既有路径——不新增第二条
  /// 退出语义，也不吞任何其它按键。文本框持焦时关闭物理键回退（与 `_handleGlobalBack`
  /// 同款判据，避免 IME 打字误触，TODO-847）。
  Widget _wrapVideoControlsBackKey(Widget child) {
    return Focus(
      // 纯观察层：不夺焦、不进 Tab 遍历，只在键盘事件冒泡路上看一眼。
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (FocusNode _, KeyEvent event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final PhysicalKeyboardKey? imeFallbackPhysicalKey =
            focusedEditableText() == null ? event.physicalKey : null;
        if (!appModel.shortcutRegistry.triggers(
          ShortcutAction.globalBack,
          KeyboardShortcutInput(
            event.logicalKey,
            modifiers: activeModifierKeys(),
            physicalKey: imeFallbackPhysicalKey,
          ),
        )) {
          return KeyEventResult.ignored;
        }
        return _dismissTopForegroundLayer()
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
      },
      child: child,
    );
  }

  ({
    MaterialVideoControlsThemeData mobile,
    MaterialDesktopVideoControlsThemeData desktop,
  })
  _currentVideoControlsTheme(
    VideoPlayerController controller,
    VideoControlLayout layout,
  ) {
    return (
      mobile: _mobileControlsTheme(controller, layout),
      desktop: _desktopControlsTheme(controller, layout),
    );
  }

  /// 桌面 hover 追踪层（TODO-129）：覆盖整个视频控制区，镜像 media_kit 自己的
  /// `MouseRegion.onEnter/onHover/onExit` 翻 [_videoControlsVisible]，让字幕动态避让进度
  /// 条。`opaque:false`：不阻断 hover hit-test 继续下探到 media_kit 的 `MouseRegion`，
  /// 故 media_kit 控制条仍照常被鼠标唤起、字幕逐字查词 / 点击不受影响（与字幕层
  /// BUG-198 同款 non-opaque 纪律）。仅桌面挂 hover；移动端无 hover 语义，可见性走
  /// [_handleVideoPointerUp] 的点画面 toggle，故透传 child 零开销。本层与字幕 overlay
  /// 同在 controls builder 内，全屏复用同一 builder → 窗口与全屏共用同一追踪。
  Widget _videoControlsHoverWrap({required Widget child}) {
    if (!_isDesktopVideoControls) return child;
    return MouseRegion(
      opaque: false,
      // 鼠标移动也唤回视频左侧锁 / 解锁按钮（TODO-126）。[_pokeLockButton] 不被锁 gate
      // （[_markControlsVisible] 在沉浸态强制 false），故沉浸态解锁按钮淡出后能被鼠标唤回。
      // onExit 不立即收起锁按钮——交给 [_pokeLockButton] 的 2s 计时器自然淡出（无操作淡出）。
      onEnter: _handleVideoControlsHover,
      onHover: _handleVideoControlsHover,
      onExit: _handleVideoControlsHoverExit,
      child: child,
    );
  }

  /// OS 光标隐藏统一胜出层（TODO-318 / BUG-258）。放在 controls Stack **最顶层**
  /// （front-most），cursor 解析按 front-to-back 取第一个非 defer：故隐藏时本层 `none`
  /// 胜过下方所有 chrome（锁按钮 rail / 字幕面板 / OSD 等）的 click cursor。`opaque:false`
  /// 不阻断指针下探（按钮 hover / 点击照常到下层 chrome），故不回归 BUG-198 hover 穿透；
  /// `IgnorePointer` 在不隐藏时彻底让出（cursor: defer 透明）。仅桌面有 OS 光标，移动端
  /// 调用方根本不挂本层。
  Widget _buildCursorOverlay() {
    return Positioned.fill(
      child: ValueListenableBuilder<bool>(
        valueListenable: _cursorHidden,
        builder: (BuildContext _, bool hidden, __) {
          if (!hidden) return const SizedBox.shrink();
          return const MouseRegion(
            opaque: false,
            cursor: SystemMouseCursors.none,
          );
        },
      ),
    );
  }

  /// [_buildVideoControls] 的实体（gate 之内）：拖放目标 + controls + 字幕 overlay
  /// + OSD。
  Widget _buildVideoControlsInner(
    VideoState state,
    VideoPlayerController controller,
  ) {
    // BUG-391「管 1」防哑火：本 builder 旧只监听 [_controlLayoutNotifier]，但桌面 theme 的
    // `hideMouseOnControlsRemoval` 现在依赖 [_subtitleListVisible] **和 [_episodeListVisible]**
    // （两者都是 push-aside 侧栏，见 controls_theme.part.dart）→ 必须把两个可见性 notifier 都并入
    // 监听，否则任一翻转时 theme 不重建 = 管 1 改了值也白改（r5：选集列表此前漏监听 = 切选集列表
    // 时 hideMouseOnControlsRemoval 不重算）。用 ListenableBuilder.merge 同时听三者，builder 内重
    // 新读 [_controlLayoutNotifier] 的当前值。
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        controller,
        _controlLayoutNotifier,
        _videoOverlayPrefs,
        _subtitleListVisible,
        _episodeListVisible,
        _liveChatVisible,
        // BUG-1798：查词浮层也进 theme 的 `hideMouseOnControlsRemoval` 判据
        // （controls_theme.part.dart），同 r5 的教训——不并进来就是「值改了、theme 不重建」，
        // 弹窗一开控制条 theme 仍是上一轮的 true，光标照样被 fork 那层 cursor:none 吃掉。
        _lookupOverlayActive,
        // 自定义「快捷键」按钮绑定：改绑后按钮的图标 / tooltip / 执行体全变，且
        // 「从未绑定变成已绑定」还决定它显不显示（见 `_shouldRenderControlItem`）。
        // 不并进来就是「设置里改了、播放器上纹丝不动」。
        _customActionBindingsNotifier,
        // 小窗表面（桌面小窗 / 系统画中画）决定密度档，而密度档决定 theme 的
        // 按钮行高、进度条显隐、顶/底栏是否渲染。同 r5 / BUG-1798 那条教训：
        // 不并进来就是「进了小窗、控制条还是老样子」。
        _miniSurface,
      ]),
      builder: (BuildContext context, _) {
        if (controller.isBlurayNavigationSession &&
            (controller.discMenuActive || !controller.discTitleReady)) {
          // Video only stores this node in its view parameters. The normal
          // AdaptiveVideoControls widget owns the actual Focus host, so the
          // authored-menu replacement must host it too. The outer shared
          // VideoControlsFocusGate keeps exactly one host across fullscreen.
          return _VideoControlsContextCapture(
            onRelease: _releaseVideoControlsContext,
            builder: (BuildContext captured) {
              _captureVideoControlsContext(captured);
              return BlurayDiscMenuFocusHost(
                focusNode: _videoFocusNode,
                onAttached: _reclaimDiscMenuFocusAfterAttachment,
                child: Stack(
                  children: <Widget>[
                    Positioned.fill(child: _buildDiscMenuSurface(controller)),
                    // 栏内「章节」（正片上的盘弹出菜单阶段）用的同一套侧栏。
                    _buildVideoSidePanelOverlay(controller),
                    _buildDiscMenuChrome(controller),
                    Positioned.fill(child: _buildDiscExitHoldRing()),
                    Positioned.fill(child: _buildOsdOverlay()),
                  ],
                ),
              );
            },
          );
        }
        final VideoControlLayout layout = _controlLayoutNotifier.value;
        final ({
          MaterialVideoControlsThemeData mobile,
          MaterialDesktopVideoControlsThemeData desktop,
        })
        controlsTheme = _currentVideoControlsTheme(controller, layout);
        return VideoControlsThemePair(
          mobile: controlsTheme.mobile,
          desktop: controlsTheme.desktop,
          child: _videoControlsHoverWrap(
            child: FushiFileDropTarget(
              debugLabel: 'video-playback-controls',
              onDrop: (List<String> paths, Offset _) {
                _handlePlaybackDrop(controller, paths);
              },
              child: Listener(
                behavior: HitTestBehavior.translucent,
                // BUG-2403：按下侧记下「这次是不是非主键」。[PointerUpEvent.buttons]
                // 抬起时恒为 0，按钮号只在按下事件里有，所以 [_handleVideoPointerUp]
                // 的「只有左键双击才切全屏」这个判据只能靠这条记账成立。必须与
                // onPointerUp 挂在同一个 Listener 上：换一层挂载点两者命中集合就不再
                // 一致，会出现「记了账收不到抬起」或反过来。
                onPointerDown: _recordVideoPointerButton,
                onPointerCancel: _forgetVideoPointerButton,
                onPointerUp: _handleVideoPointerUp,
                // TODO-1058：桌面在画面上滚鼠标滚轮调音量（门控见 _handleVideoWheelSignal）。
                // PointerSignal 不进手势竞技场，与单击暂停 / 长按横拖 seek 正交、互不干扰。
                onPointerSignal: _handleVideoWheelSignal,
                // 桌面右键 = 视频上下文菜单（TODO-048c）。BUG-2111 之后不再硬绑次按钮：
                // [ContextMenuTrigger] 按绑定表判定哪个鼠标键唤出菜单（默认右键），并复用
                // 鼠标绑定的单槽认领——所以在视频页把右键绑给别的动作时，菜单会自动让位而不是
                // 与它双触发。阶梯用本页那条（video 先、universal / global 兜底）。左键双击全屏
                // 仍走外层 Listener.onPointerUp（两路指针语义互不干扰）。触屏按下折不出鼠标
                // 按钮号、永不触发，[_handleSecondaryTap] 内另有一道平台门控（双保险）。
                // 「左键双击全屏」这句在 BUG-2403 之前只是注释：双击判定不看按钮号，
                // 右键 / 中键 / 侧键双击画面同样切全屏。判据现在由上面的
                // onPointerDown 记账真的写进了实现。
                child: ContextMenuTrigger(
                  // 右键菜单改由绑定表决定唤出键（默认仍是右键）；右键被别的动作占用时自动让位。
                  onInvoke: (Offset position) => _handleSecondaryTap(position),
                  surface: ShortcutSurface.video,
                  // 3sDHeyPQ-I：长按临时倍速的会话绑到发起它的指针上，抬起 / 取消 /
                  // 识别器重置 / 卸载都恰好收尾一次（识别器在长按被接受后遇到取消
                  // 不回调任何东西，只接 onLongPressEnd 会让徽章与倍速卡住）。
                  child: VideoLongPressSessionDetector(
                    onLongPressStart: _handleVideoLongPressStart,
                    onLongPressMoveUpdate: _handleVideoLongPressMoveUpdate,
                    onLongPressEnd: _handleVideoLongPressEnd,
                    child: Stack(
                      children: <Widget>[
                        // 字幕遮布（盖住烧进画面的硬字幕）：画面之上、控制条与 Fushi
                        // 字幕之下——不糊按钮，Fushi 字幕仍压在遮布上可读可查词。
                        // IgnorePointer；关闭时零尺寸。
                        Positioned.fill(
                          child: ValueListenableBuilder<VideoSubtitleMaskConfig>(
                            valueListenable:
                                appModel.prefsRepo.videoSubtitleMaskListenable,
                            builder:
                                (
                                  BuildContext context,
                                  VideoSubtitleMaskConfig config,
                                  Widget? _,
                                ) => VideoSubtitleMaskLayer(
                                  controller: controller,
                                  fit: videoFitModeToBoxFit(_videoFitMode),
                                  config: config,
                                  draftRect: _subtitleMaskDraft,
                                  createSmartDetector:
                                      _createSmartSubtitleMaskDetector,
                                  smartDetectorIdentity:
                                      _smartSubtitleMaskDetectorIdentity,
                                  onSmartUnavailable: () {
                                    // 正在下载：下完身份一变就会重建，不必提示。
                                    if (_mangaOcrModelDownloads.isActive(
                                      _smartSubtitleMaskOcrModel,
                                    )) {
                                      return;
                                    }
                                    _showOsd(
                                      t.video_subtitle_mask_smart_unavailable,
                                      severity: ToastSeverity.warning,
                                    );
                                  },
                                  onSmartError:
                                      (Object error, StackTrace stack) =>
                                          ErrorLogService.instance.log(
                                            'VideoFushiPage.smartSubtitleMask',
                                            error,
                                            stack,
                                          ),
                                ),
                          ),
                        ),
                        // Apple（iOS / macOS 26）：控制条背后的很淡的顶 / 底暗化 + 底栏液态
                        // 玻璃胶囊。必须排在 media_kit 控制条**之前**（画在按钮 / 进度条
                        // 下面、画面上面）；外层 padding 与控制条同源（BUG-1783），显隐跟
                        // 控制条同一个 notifier、同速淡入淡出。MD3 / 墨水屏下是零尺寸盒。
                        Positioned.fill(
                          child: Padding(
                            padding: _videoControlsChromeInsets(),
                            child: _chromeSkin.chromeBackdrop(this),
                          ),
                        ),
                        // M3E：控件显示时画面最下方一条很矮的暗角（同样排在控制条之前、
                        // IgnorePointer、与控制条同速淡入淡出，恒在字幕避让线以下）。
                        // Apple / mini 档 / 墨水屏为空。
                        Positioned.fill(
                          child: Padding(
                            padding: _videoControlsChromeInsets(),
                            child: VideoM3eBottomScrim(
                              visible: _videoControlsVisible,
                              duration: _videoControlsTransitionDuration,
                              height: _m3eBottomScrimHeight(),
                            ),
                          ),
                        ),
                        // Builder 捕获 media_kit controls 子树内的 context（[_videoControlsContext]），
                        // 供覆盖后的键盘快捷键调用全屏 helper（isFullscreen/toggle/exitFullscreen）——
                        // 本页 build context 是它们的祖先，找不到 media_kit 的 Fullscreen/VideoState
                        // InheritedWidget。全屏复用同一 builder，故全屏路由会重新捕获其子树 context。
                        Positioned.fill(
                          child: _VideoControlsContextCapture(
                            onRelease: _releaseVideoControlsContext,
                            builder: (BuildContext controlsContext) {
                              _captureVideoControlsContext(controlsContext);
                              // 锁定 / 沉浸模式（TODO-101）：用 IgnorePointer 拦掉送往 media_kit
                              // controls 的所有指针事件——其 MouseRegion.onHover/onEnter 收不到
                              // 鼠标移动 → 控制条不再被唤起（顶/底栏按钮不弹）。IgnorePointer 只
                              // 过滤指针，不影响键盘：media_kit 的 CallbackShortcuts + Focus 是
                              // MouseRegion 的祖先（见 media_kit material_desktop.dart），快捷键照常
                              // 收键；字幕逐字查词由更上层 [VideoSubtitleOverlay] 承载（在本 Stack
                              // AdaptiveVideoControls 之上），点字幕仍能查词。可见性走 ValueNotifier
                              // 让全屏路由也响应（BUG-120 同源）。
                              //
                              // 侧栏 / 字幕列表打开时也一并 gate（BUG-253 / TODO-329）：overlay 盖在
                              // 控制条上，但 media_kit 自己的 MouseRegion 仍会在鼠标移过透明背景区时
                              // 把控制条弹回到 overlay 后面，且其 `hideMouseOnControlsRemoval` 会在
                              // 控制条 2s 自动收起后隐藏视频区光标（用户报「沉浸/锁屏下鼠标放字幕被
                              // 隐藏」的画面区分支）。把 [IgnorePointer] 同时绑 [_videoSidePanel] 与
                              // [_subtitleListVisible]，overlay 期间 media_kit 收不到 hover → 背景控制条
                              // 不再冒出来、其 cursor:none 也不接管光标。键盘仍不受影响（同上）。
                              // BUG-371：[_subtitleListVisible] 不再 gate media_kit
                              // controls 指针——字幕跳转列表是 push-aside 侧栏（画面挤窄、
                              // 不遮控制条），开列表时 media_kit 顶 / 底栏按钮应继续可点
                              // （左侧按钮可用）；仅沉浸锁 / 真 overlay 面板 / 编辑态拦截
                              // 指针；选集面板浮在播放条上方，也不拦。
                              return ListenableBuilder(
                                listenable: Listenable.merge(<Listenable>[
                                  _immersiveLocked,
                                  _videoSidePanel,
                                  _videoControlEditMode,
                                ]),
                                builder: (BuildContext _, __) => IgnorePointer(
                                  ignoring: _videoControlsIgnorePointers,
                                  child: AdaptiveVideoControls(state),
                                ),
                              );
                            },
                          ),
                        ),
                        // 进度条章节刻度层（TODO-432）：叠在 seek bar 同一几何上画每章一条竖线。
                        // IgnorePointer 纯视觉、不拦 seek bar 拖动；随控制条显隐、仅有章节时画。
                        _chromeSkin.onStandaloneSeekBar(
                          this,
                          () => _buildChapterMarkersOverlay(controller),
                        ),
                        // 视频最下方那条主题色细进度条（开关 + 小窗档的唯一进度
                        // 指示）。排在控制条之后 = 画在 scrim 之上；纯装饰、
                        // IgnorePointer，不抢 seek bar 的命中区。
                        _buildVideoSlimProgressBar(controller),
                        // MD3 Expressive 双击快进 / 快退涟漪（纯视觉；Apple 不发事件）。
                        Positioned.fill(
                          child: VideoM3eDoubleTapRipple(
                            events: _doubleTapRipple,
                          ),
                        ),
                        // 改「双击区域宽度」时把左右两块闪一下。
                        Positioned.fill(
                          child: VideoDoubleTapZoneFlash(
                            percent: _asbConfig.doubleTapZonePercent,
                            color: Theme.of(
                              context,
                            ).colorScheme.primary.withValues(alpha: 0.32),
                          ),
                        ),
                        // mini 档自绘 chrome：顶部拖动带 + 退出钮、居中大三键。
                        // 非 mini 档两者都返回 SizedBox.shrink()，零开销。
                        _buildMiniWindowTopChrome(),
                        _buildMiniWindowCenterControls(controller),
                        Positioned.fill(
                          child: _hdrGraphicsWhiteLevel(
                            controller,
                            ListenableBuilder(
                              listenable: _danmakuController,
                              builder: (BuildContext context, Widget? _) =>
                                  VideoDanmakuOverlay(
                                    // TODO-1376：送屏蔽过滤后的可见弹幕 + 当前样式（字号/透明度/速度/区域）。
                                    items: _danmakuController.visibleItems,
                                    enabled: _danmakuController.enabled,
                                    maxActive: _danmakuController.maxActive,
                                    positionMs: () =>
                                        controller.subtitleClockMs?.sinkMs ?? 0,
                                    // 播放器时钟 ~200ms 才更新，overlay 内按帧插值需知道是否在播放
                                    // 与当前速率，才能平滑外推且暂停时冻结、倍速时同步。
                                    isPlaying: () => controller.isPlaying,
                                    speed: () => controller.speed,
                                    style: _danmakuController.style,
                                  ),
                            ),
                          ),
                        ),
                        Positioned.fill(
                          // 竖屏学习版式的视频条也照常画主 + 副字幕（拍板台 jJt0PSb1LO
                          // 设计图 A：与横屏同一套字幕样式；此前竖屏整层 Offstage，副字幕
                          // 在视频条上和当前句区都看不到）。字号按这一层自己的画面区域缩放
                          // （[videoSubtitleEffectiveFontSize] 的 surface），竖屏视频条上
                          // 字幕占画面的比例与横屏全屏一致，不按整屏放大挤满视频条。
                          child: LayoutBuilder(
                            builder: (BuildContext context, BoxConstraints surfaceBox) => _hdrGraphicsWhiteLevel(
                              controller,
                              // video-36f：字幕样式是 notifier，滑条拖动只重建这一层。
                              ValueListenableBuilder<VideoSubtitleStyle>(
                                valueListenable: _subtitleStyleNotifier,
                                builder:
                                    (
                                      BuildContext context,
                                      VideoSubtitleStyle style,
                                      Widget? _,
                                    ) => VideoSubtitleOverlay(
                                      controller: controller,
                                      // 字幕字体链的语言：用户对本视频手动指定 > 当前字幕轨
                                      // 声明的 language > 全局默认内容语言。三档全空时字幕层
                                      // 退回历史兜底链，渲染逐像素不变。
                                      contentLanguage: _resolveSubtitleLanguage(
                                        controller,
                                      ),
                                      onCharTap: _handleSubtitleLookupTap,
                                      touchLookup: _subtitleTouchLookup,
                                      // TODO-756a 桌面 Shift-鼠标悬停查词：走去重入口 [_handleSubtitleHoverLookup]
                                      // →（[_handleSubtitleLookupTap] → [_lookupAt]，内部已 _immersiveAllowsLookup
                                      // 门控），故按住 Shift 悬停字幕字符与点击该字符行为一致。移动端无 hover、
                                      // 自然不触发；节流由 VideoSubtitleOverlay 内部承载。BUG-861：与浮层 barrier
                                      // hover（[_onDismissBarrierHover]）共用同一「同句同 grapheme」去重键，避免
                                      // 字符未被浮层遮住时两条 hover 路径同时命中导致同词双查闪烁。
                                      onCharHover: _handleSubtitleHoverLookup,
                                      // TODO-756b：开了“悬停即查词”则纯悬停（无需 Shift）即查词；
                                      // 关闭退回 756a 的 Shift+悬停。视频与阅读器共享 instance。
                                      hoverAutoLookupEnabled: ReaderFushiSource
                                          .instance
                                          .hoverAutoLookup,
                                      hoverLookupModifier: ReaderFushiSource
                                          .instance
                                          .hoverLookupModifier,
                                      onHoverChanged: _handleSubtitleHover,
                                      hitTester: _subtitleHitTester,
                                      // 沉浸锁定态点画面显示 / 遮回当前句
                                      // （[_maybeToggleImmersiveSubtitleReveal]）。
                                      revealHandle: _subtitleRevealHandle,
                                      // 字级选词光标环（videoEnterCaret，手柄/键盘查词）。
                                      caretEntryIndex: _subtitleCaretEntry,
                                      // BUG-2091：被查词在字幕上垫底色高亮（与阅读器正文查词
                                      // 高亮同语义），弹窗栈全关即 null（派生值，不靠关栈路径复位）。
                                      lookupHighlight:
                                          _activeSubtitleLookupHighlight,
                                      // 当前句已收藏时在字幕盒角标实心星（TODO-301）。读同一收藏缓存
                                      // [_favoritedVideoSentences]（[_isCueFavorited]）；收藏 / 取消收藏
                                      // 后 setState 触发本 builder 重建，标记即时更新。
                                      isCueFavorited: _isCueFavorited,
                                      // TODO-840 Part B：字幕遮蔽模式三态映射成 overlay 的两个
                                      // 正交标志——模糊态走 blurEnabled、隐藏态走 subtitleHidden
                                      // （互斥，至多一个为 true）。不遮蔽时两者皆 false（历史外观）。
                                      blurEnabled:
                                          appModel
                                              .prefsRepo
                                              .videoSubtitleObscureMode ==
                                          VideoSubtitleObscureMode.blur,
                                      subtitleHidden:
                                          appModel
                                              .prefsRepo
                                              .videoSubtitleObscureMode ==
                                          VideoSubtitleObscureMode.hide,
                                      // TODO-1382：副字幕遮蔽三态同样映射成两正交标志（独立于主字幕）。
                                      secondaryBlurEnabled:
                                          appModel
                                              .prefsRepo
                                              .videoSecondarySubtitleObscureMode ==
                                          VideoSubtitleObscureMode.blur,
                                      secondaryHidden:
                                          appModel
                                              .prefsRepo
                                              .videoSecondarySubtitleObscureMode ==
                                          VideoSubtitleObscureMode.hide,
                                      // 遮蔽态「悬停 / 点击显形」总闸（默认开）：关掉后模糊 /
                                      // 隐藏不再被悬停或点击临时揭开。主 / 副字幕分开配置。
                                      obscureRevealOnInteraction: appModel
                                          .prefsRepo
                                          .videoSubtitleObscureReveal,
                                      secondaryObscureRevealOnInteraction: appModel
                                          .prefsRepo
                                          .videoSecondarySubtitleObscureReveal,
                                      // BUG-2235：查词浮层还开着就算「用户在看」，遮蔽让位到
                                      // 关栈为止——否则浮层顶栏「重播本句」一起播，刚让位的
                                      // 字幕在重播那几秒又被遮回去（用户正对着浮层核对原句）。
                                      // 选词光标会话同理：主字幕得先显形，光标才能落上去
                                      // （[_openSubtitleCaretSession]）。
                                      lookupPopupVisible:
                                          _hasVisiblePopup || _videoCaretActive,
                                      // aJqIVUPxnd：移动端点开控制条（进度条）= 想看一眼这句，
                                      // 遮蔽让位；桌面鼠标一动控制条就出来，不计入（另有悬停显形）。
                                      revealWhileControlsVisible:
                                          !_isDesktopVideoControls,
                                      // TODO-1199：字幕字号=用户基准 × 屏幕自适应因子。用户设置的
                                      // fontSize 仍是基准（手动可调、不被改写），渲染时乘按视口短边
                                      // 算出的 [subtitleScreenScaleFactor]，使字幕占屏比例在小屏手机 /
                                      // 大屏平板 / 桌面上物理观感一致（自动缩放恒开、叠加在基准之上）。
                                      // MediaQuery.sizeOf 建立尺寸依赖：横竖屏切换 / 窗口缩放会重建本
                                      // builder 重算因子。
                                      // CcT_7VQIQr：实际字号再夹到随视口变化的上限
                                      // （videoSubtitleEffectiveFontSize），与设置滑条上限同源。
                                      fontSize: videoSubtitleEffectiveFontSize(
                                        style.fontSize,
                                        MediaQuery.sizeOf(context),
                                        surface: surfaceBox.biggest,
                                      ),
                                      textColor: style.resolveTextColor(),
                                      fontWeight: style.resolveFontWeight(
                                        _videoUiScale,
                                      ),
                                      shadowColor: style.resolveShadowColor(
                                        _subtitleShadowColor(
                                          _videoChromeColorScheme(context),
                                        ),
                                      ),
                                      shadowThickness: style
                                          .resolveShadowThickness(
                                            _videoUiScale,
                                          ),
                                      outlineColor: style.resolveOutlineColor(),
                                      outlineThickness: style.outlineThickness,
                                      backgroundColor: style
                                          .resolveBackgroundColor(
                                            _subtitleBackgroundColor(
                                              _videoChromeColorScheme(context),
                                            ),
                                          ),
                                      backgroundOpacity:
                                          style.backgroundOpacity,
                                      bottomPadding: style.bottomPadding,
                                      // 副字幕独立位置：null = 用户没单独调过，overlay 内回落到
                                      // bottomPadding（历史行为）。非 null 时副字幕层用自己的基线，
                                      // 主字幕位置滑杆不再把副字幕一起挪走。
                                      secondaryBottomPadding:
                                          style.secondaryBottomPadding,
                                      // TODO-2838：主/副字幕用户垂直锚定（底/顶）+ 拖拽调整模式。
                                      // 拖拽松手把落点锚定 + 距边距离写回 style 偏好并持久化。
                                      mainAnchor: style.mainAnchor,
                                      secondaryAnchor: style.secondaryAnchor,
                                      dragAdjustEnabled:
                                          _subtitleDragAdjustActive,
                                      onDragAdjustEnd:
                                          _handleSubtitleDragAdjustEnd,
                                      // 控制条可见性驱动动态避让（TODO-129）：进度条出现时字幕底缘对
                                      // 进度条上缘取下限（max，非加法——BUG-226 防顶飞）、隐藏落回。全屏
                                      // 复用同一 builder + ValueNotifier，故窗口与全屏都跟随（BUG-120 同源）。
                                      controlsVisible: _videoControlsVisible,
                                      // 进度条上缘距视频底边的真实高度（按平台控制条几何加总 + 随界面
                                      // 缩放，BUG-238）。旧默认常量 56 既不随缩放、又低于默认基线 75 →
                                      // 移动端 `max(75, 56)=75` 把字幕留在被抬高的进度条下面被遮（用户报
                                      // 「只动一点点」）。显式传入真实几何让移动端真正抬升盖过进度条；
                                      // 桌面仍只让一个按钮行高（保 BUG-228 观感）。TODO-568：移动端改抬到
                                      // **可见轨道上缘 + 呼吸间距**（≈101×缩放，而非旧的整段热区高 140），
                                      // 字幕骑进度条上方一点点、不顶飞 ~47×缩放 的透明命中区空白。
                                      controlsBottomReserve:
                                          _subtitleControlsBottomReserve(),
                                      // BUG-1069：顶部锚字幕在控制条可见时同样避让顶栏（标题栏 +
                                      // 右上角菜单），整体下移到顶栏下方 → UI 赢重叠、不被字幕盖住。
                                      controlsTopReserve:
                                          _subtitleControlsTopReserve(),
                                      fontFamily: appModel.subtitleFontFamily,
                                      // TODO-1105：尊重 .ass 自带样式（字体/主色/描边/阴影）。开关默认开；
                                      // 关时 overlay 全走上面的统一样式，外观与历史像素级一致。
                                      respectAssStyle: appModel
                                          .prefsRepo
                                          .videoRespectAssStyle,
                                    ),
                              ),
                            ),
                          ),
                        ),
                        // 图形字幕的模糊 / 隐藏遮蔽（与文本字幕同一个三态开关与显形门；
                        // 非图形字幕零尺寸）。挂在 OCR 查词层之下，暂停时的可点字在上面。
                        Positioned.fill(
                          child: VideoGraphicSubtitleObscureLayer(
                            controller: controller,
                            fit: videoFitModeToBoxFit(_videoFitMode),
                            obscure: switch (appModel
                                .prefsRepo
                                .videoSubtitleObscureMode) {
                              VideoSubtitleObscureMode.none =>
                                GraphicSubtitleObscure.none,
                              VideoSubtitleObscureMode.blur =>
                                GraphicSubtitleObscure.blur,
                              VideoSubtitleObscureMode.hide =>
                                GraphicSubtitleObscure.hide,
                            },
                            revealOnInteraction:
                                appModel.prefsRepo.videoSubtitleObscureReveal,
                            lookupPopupVisible:
                                _hasVisiblePopup || _videoCaretActive,
                            // aJqIVUPxnd：与文本字幕同一条门（仅移动端控制条）。
                            touchControlsVisible: _isDesktopVideoControls
                                ? null
                                : _videoControlsVisible,
                            // 网络流图形轨：与逐句时间表同一份抽取输入（同一个在途任务，
                            // 整条流只读一遍）；本地文件由遮蔽层按路径推导。
                            regionInput:
                                controller.activeGraphicSubtitleRemoteInput,
                            // 控制器已到手的位图时间表（逐句时间表同一份）：互联播放
                            // 时 client 不读整片，按位图糊只能用它从 host 下回来的整轨。
                            regionTrack: controller.graphicSubtitleRegionTrack,
                          ),
                        ),
                        // 图形字幕（PGS / VobSub / DVB）没有 cue：暂停时对画面做 OCR，
                        // 识别出的字原位铺可点区域查词（非图形字幕 / 播放中零尺寸）。
                        Positioned.fill(
                          child: _buildGraphicSubtitleOcrOverlay(controller),
                        ),
                        // 图形字幕整轨转文字的进度卡（没在跑时零尺寸）。
                        _buildGraphicSubtitleOcrProgressOverlay(),
                        // 进度条 hover 缩略图预览层（TODO-669）：桌面 hover seek bar 时在指针
                        // 上方弹缩略图 + 时间戳。纯视觉 IgnorePointer（不拦 seek bar 拖动），
                        // hover 位置经 fork onHoverPosition → [_onSeekBarHover] 取得。
                        // KKxMNpG99t：必须排在弹幕 / 文本字幕 / 图形字幕各层**之后**——
                        // 用户正在 hover 进度条找画面，预览是此刻的焦点；排在字幕前面时
                        // 底部字幕（控制条可见时恰好抬到进度条上方）把缩略图压在下面。
                        // IgnorePointer，挪层不改任何命中。
                        _chromeSkin.onStandaloneSeekBar(
                          this,
                          () => _buildThumbnailPreviewOverlay(controller),
                        ),
                        Positioned.fill(child: _buildOsdOverlay()),
                        // 在线视频后台制卡 / 看完再制卡的右上角角标（无任务时零尺寸）。
                        _buildMineQueueBadgeOverlay(),
                        // Ix4j5SKUth：「循环当前句」开着时的常驻标记（关着零尺寸）。
                        _buildLoopCueBadgeOverlay(controller),
                        // TODO-1154：长按倍速徽章跟随指针（在 OSD 之后、其余 chrome 之前挂）。
                        _buildLongPressSpeedBadgeOverlay(),
                        _buildAutoAdvanceOverlay(),
                        // 远端换集在途 OSD（纯展示，IgnorePointer；非换集态零尺寸）。
                        _buildRemoteSwitchOverlay(),
                        // TODO-1119：Windows 黑闪运行时提示条（可点按钮，非
                        // IgnorePointer；隐藏态零尺寸）。挂在 auto-advance 之后、
                        // level HUD 之前，与其它 chrome overlay 同源。
                        _buildBlackFlickerNoticeOverlay(),
                        // 远端原盘反复缓冲时的非强制提示（建议下载到本机）。
                        _driver.bufferingNoticeOverlay(),
                        // TODO-2838：拖拽调整字幕位置模式的顶部横幅（提示 + 「完成」退出）。
                        // 非模式态零尺寸。
                        _buildSubtitleDragAdjustBanner(),
                        // 浮条调轴（反馈 JsICLVdq0i）：画面顶部的紧凑调轴浮条。非模式态零尺寸。
                        _buildSubtitleDelayBar(),
                        // 字幕遮布编辑框 + 顶部横幅（非编辑态零尺寸）。
                        ..._buildSubtitleMaskEditOverlays(controller),
                        _buildLevelHudOverlay(),
                        _buildVideoSideActionRail(controller),
                        // 竖屏学习版式里控件只盖视频那一条，设置 / 速度等侧栏挂到整页
                        // （portrait.part.dart 的 [_buildPortraitLayout]），否则会被压进
                        // 16:9 那一条里。
                        if (_portraitLayoutKind(context) ==
                            VideoPortraitLayoutKind.none)
                          _buildVideoSidePanelOverlay(controller),
                        _buildVideoControlPopoverOverlay(controller),
                        ValueListenableBuilder<bool>(
                          valueListenable: _videoControlEditMode,
                          builder: (BuildContext _, bool editing, __) {
                            if (!editing) return const SizedBox.shrink();
                            return Positioned.fill(
                              child: VideoControlLayoutEditOverlay(
                                layout: layout,
                                onLayoutChanged: _setVideoControlLayout,
                                onClose: _hideVideoControlEditOverlay,
                                // TODO-554：触屏保留「设置」按钮入口不可移除。
                                isTouchControls: !_isDesktopVideoControls,
                                customActionBindings: _customActionBindings,
                              ),
                            );
                          },
                        ),
                        // TODO-318：光标隐藏统一胜出层放 Stack 最顶（front-most），隐藏时其
                        // cursor:none 胜过下方所有 chrome 的 click cursor；桌面才挂（移动端无 OS 光标）。
                        if (_isDesktopVideoControls) _buildCursorOverlay(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 给浮动 rail 的按钮列套「hover 保活」MouseRegion（BUG-283）。`opaque:false`：不阻断
  /// 指针下探到下层 chrome / media_kit（按钮点击、画面 hover 不受影响，沿用 BUG-198 的
  /// non-opaque 纪律）。鼠标进按钮列即置 [_railHovered]=true → rail 显隐判据据此保持显示，
  /// 杜绝「opaque 按钮遮挡 media_kit MouseRegion 触发 onExit → 收 rail → 重新 onEnter」的
  /// 闪烁振荡；同时 [_pokeControlsVisible] 喂合成 hover 让底层控制条一并保活（media_kit 自
  /// 身设计的续命路径）。移出按钮列置 false，rail 可见性回落到 [_videoControlsVisible]，鼠标
  /// 落回画面会命中 media_kit region 自然续命、2s 后随控制条一起淡出。仅桌面挂（移动端无
  /// hover，透传 child 零开销）。
  Widget _railHoverKeepAlive({required Widget child}) {
    if (!_isDesktopVideoControls) return child;
    return MouseRegion(
      opaque: false,
      onEnter: (_) {
        _railHovered.value = true;
        _pokeControlsVisible();
      },
      onHover: (_) {
        // 鼠标在按钮列内移动时持续保活：续命 media_kit 控制条隐藏定时，避免停留期 timer
        // 到期把底层控制条收走（rail 本身由 [_railHovered] 顶住、不受影响）。
        _railHovered.value = true;
        _pokeControlsVisible();
      },
      onExit: (_) => _railHovered.value = false,
      child: child,
    );
  }

  /// 给侧边锁 / 解锁（沉浸）按钮套「hover 保活」MouseRegion（TODO-388，BUG-294）。与
  /// [_railHoverKeepAlive] 同款：`opaque:false` 不阻断指针下探（按钮点击 / 画面 hover 不受
  /// 影响），鼠标进按钮置 [_lockButtonHovered]=true 顶住可见、并 [_pokeLockButton] 续命自动
  /// 淡出定时；移出置 false，可见性回落到 [_lockButtonVisible] 的 2s 自然淡出。仅桌面挂
  /// （移动端无 hover，透传 child 零开销，沿用 [_railHoverKeepAlive] 的纪律）。
  Widget _lockButtonHoverKeepAlive({required Widget child}) {
    if (!_isDesktopVideoControls) return child;
    return MouseRegion(
      opaque: false,
      onEnter: (_) {
        _lockButtonHovered.value = true;
        _pokeLockButton();
      },
      onHover: (_) {
        _lockButtonHovered.value = true;
        _pokeLockButton();
      },
      onExit: (_) => _lockButtonHovered.value = false,
      child: child,
    );
  }

  /// TODO-1287（沉浸模式退出按钮「不消失」）：沉浸锁定态整层侧栏（沉浸布局的左右两条，
  /// 含锁按钮）共用的 2s 自动淡出门控。
  ///
  /// 历史根因：锁按钮曾有「固定左侧解锁钮」与「拖到侧栏的锁」两条渲染路径，后者缺这层
  /// 门控 → 无操作 2s 后仍常驻可见，用户报「沉浸模式按钮不会消失」。沉浸布局（2026-10-25）
  /// 之后只剩一条路径：沉浸态所有按钮都在本 wrapper 里。
  ///
  /// `_lockButtonVisible || _lockButtonHovered` 决定显隐、[_videoControlsTransitionDuration] +
  /// easeInOut 淡入淡出、淡出时 [IgnorePointer] 不拦点击（Esc / Shift+L 始终另有退出口，故
  /// 淡出不会让用户失去退出入口），[_lockButtonHoverKeepAlive] 让鼠标悬在按钮上时顶住可见并
  /// 续命淡出定时。`_pokeLockButton` 由画面 hover（[_handleVideoControlsHover]）、触屏点画面
  /// （[_handleVideoPointerUp]）与本 wrapper 的 keep-alive 共同武装 2s 定时。
  Widget _withImmersiveLockAutoHide({required Widget child}) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        _lockButtonVisible,
        _lockButtonHovered,
      ]),
      builder: (BuildContext _, __) {
        final bool visible =
            _lockButtonVisible.value || _lockButtonHovered.value;
        // BUG-1301：淡出后不可点**且不可聚焦**（FadingChromeGate 统一门控），
        // 根除焦点滞留在隐形按钮上画出空焦点框。
        return FadingChromeGate(
          visible: visible,
          duration: _videoControlsTransitionDuration,
          child: _lockButtonHoverKeepAlive(child: child),
        );
      },
    );
  }

  /// 浮动侧栏（TODO-274/312 phase 2）：把 screenLeft / screenRight 两个屏幕侧槽
  /// （竖直居中浮条）的自定义按钮分别渲染。默认配置右侧保留学习按钮，左侧承接
  /// 可调整的沉浸锁；用户把按钮拖到任一侧后按真实 slot 显示。
  ///
  /// TODO-421 phase 1：topLeft / topRight 两个顶部槽不再渲染成「固定顶栏下方的浮动竖条」
  /// ——用户嫌它名不副实（选「Top bar (左/右)」却落在顶栏下方）。改为把这两槽的按钮注入
  /// 固定顶栏行本身（[_topBarSlotGroup] → [_desktopControlsTheme] / [_mobileControlsTheme]
  /// 的 `topButtonBar`），此处只剩屏幕左 / 右两条浮条。
  Widget _buildVideoSideActionRail(VideoPlayerController controller) {
    Widget right() => _buildVideoSideRailFor(
      controller,
      VideoControlSlot.screenRight,
      Alignment.centerRight,
      const EdgeInsets.only(right: 12),
    );
    Widget left() => _buildVideoSideRailFor(
      controller,
      VideoControlSlot.screenLeft,
      Alignment.centerLeft,
      const EdgeInsets.only(left: 12),
    );
    return Positioned.fill(
      // rail 的显隐由「控制条可见」**或**「鼠标正悬在 rail 上」决定（BUG-283）：后者保证
      // hover 期间 rail 永不被 media_kit 控制条的瞬时 visible 抖动收走，根除 opaque 按钮
      // 遮挡 media_kit MouseRegion 触发 onExit → 收 rail → 重新 onEnter 的闪烁振荡。
      child: ListenableBuilder(
        listenable: Listenable.merge(<Listenable>[
          _videoControlsVisible,
          _railHovered,
          _immersiveLocked,
          _videoSidePanel,
          _subtitleListVisible,
          _episodeListVisible,
          _videoControlEditMode,
          _controlLayoutNotifier,
          _immersiveControlLayoutJson,
        ]),
        builder: (BuildContext context, __) {
          final bool controlsVisible = _videoControlsVisible.value;
          final bool railHovered = _railHovered.value;
          // 选集面板铺满播放条以上的宽度，侧边按钮在它与点外关闭层底下，收起。
          if (_videoSidePanel.value != null || _episodeListVisible.value) {
            return const SizedBox.shrink();
          }
          if (_immersiveLocked.value) {
            // 沉浸锁定态：屏幕上只剩**沉浸布局**里的按钮（设计案
            // docs/specs/2026-10-25-video-immersive-one-hand.md §3.2），与普通布局无关；
            // 锁按钮恒在其中（模型必选）。整层与解锁口同一套 2s 淡出门控
            // （[_withImmersiveLockAutoHide]，TODO-1287）：点画面唤出、无操作淡出。
            // 这里不按 [VideoImmersiveMode] 过滤——按钮放了就能点，档位只管画面与按键。
            final VideoImmersiveControlLayout immersive =
                _immersiveControlLayout;
            return _withImmersiveLockAutoHide(
              child: Stack(
                children: <Widget>[
                  for (final VideoImmersiveSlot side
                      in VideoImmersiveSlot.railSlots)
                    _buildVideoSideRailFor(
                      controller,
                      side.controlSlot,
                      side == VideoImmersiveSlot.screenLeft
                          ? Alignment.centerLeft
                          : Alignment.centerRight,
                      side == VideoImmersiveSlot.screenLeft
                          ? const EdgeInsets.only(left: 12)
                          : const EdgeInsets.only(right: 12),
                      items: _immersiveRailItems(immersive, side),
                    ),
                ],
              ),
            );
          }
          if (_videoSideActionRailStronglySuppressed) {
            return const SizedBox.shrink();
          }
          if (!controlsVisible && !railHovered) return const SizedBox.shrink();
          return Stack(children: <Widget>[left(), right()]);
        },
      ),
    );
  }

  /// 沉浸布局 [side] 侧栏实际渲染的按钮（按用户排的顺序）。与普通侧栏同一道
  /// [_shouldRenderControlItem]（网页档不支持的按钮照样不画）；锁按钮不受它影响。
  List<VideoControlItem> _immersiveRailItems(
    VideoImmersiveControlLayout layout,
    VideoImmersiveSlot side,
  ) {
    return <VideoControlItem>[
      for (final VideoImmersiveItem item in layout.itemsIn(side))
        if (item == VideoImmersiveItem.immersiveLock ||
            _shouldRenderControlItem(item.controlItem))
          item.controlItem,
    ];
  }

  /// 单条浮动侧栏：渲染 [slot] 槽的学习按钮成一列圆形按钮，靠 [alignment] 贴边。
  /// 槽为空返回空白（不占位）。
  ///
  /// TODO-388：rail 按钮与其它控件一致地吃「界面大小」+「主题」（之前硬编码
  /// `Colors.black`/`Colors.white` 背景与图标、且 `IconButton` 不传 `iconSize` →
  /// 永远默认 24px、不随 appUiScale 缩放，也不随主题色变）。改为图标尺寸走
  /// [_videoControlIconSize]（base × [_videoUiScale]），背景 / 图标走
  /// [_videoChromeColorScheme]（与侧边锁按钮 [_buildLockToggleButton] 同源），让左 / 右
  /// 浮动 rail 与底栏 / 顶栏 / 侧边锁按钮在缩放与配色上完全统一。
  Widget _buildVideoSideRailFor(
    VideoPlayerController controller,
    VideoControlSlot slot,
    AlignmentGeometry alignment,
    EdgeInsetsGeometry padding, {
    List<VideoControlItem>? items,
  }) {
    // TODO-399 decision 3b: rails render EVERY chip-renderable item the user
    // placed here (learning + transport/nav keys), not just the five learning
    // keys. Rails are pure custom overlays with no media_kit chrome, so adding
    // transport keys here never collides / doubles with the bottom bar.
    // 沉浸锁定态由调用方传入沉浸布局的按钮（[items]），不读普通布局。
    // Apple（方案 C）：被挪进底部条 / 右上胶囊的出厂项（字幕列表）不在侧栏重复画。
    final List<VideoControlItem> railItems =
        items ?? _chromeSkin.railItems(this, slot);
    if (railItems.isEmpty) return const SizedBox.shrink();

    Widget buttonFor(VideoControlItem item) {
      // 沉浸锁定态的锁按钮是唯一退出口：画成带圆底的解锁按钮（闭锁图标 + 「解锁」
      // 提示），裸图标压在画面上不够醒目。
      if (item == VideoControlItem.immersiveLock && _immersiveLocked.value) {
        return _buildLockToggleButton(locked: true);
      }
      final LayerLink? popoverLink = item == VideoControlItem.speed
          ? _controlPopoverLinkFor(slot, item)
          : null;
      // TODO-635：去掉 rail 按钮外层圆形半透明 `Material(surface@0.55)` 背景——
      // 用户嫌左 / 右浮条按钮的圆底碍眼，要求只留裸图标浮在画面上。IconButton 自带
      // InkWell 仍提供点击涟漪，故去掉 Material 容器不丢点击反馈。图标仍走主题强调色
      // cs.primary + iconSize 走 _videoControlIconSize（吃 appUiScale，TODO-388/604 不变）。
      // Apple：浮在画面上的单钮是一枚透明液态玻璃圆钮（iOS 26 悬浮控件），
      // 玻璃垫在按钮背后；MD3 下玻璃层为空，仍是 TODO-635 的裸图标。
      final Widget button = _chromeSkin.glassSurface(
        child: FushiIconButtonControl(
          tooltip: _videoControlItemTooltip(item),
          iconSize: _videoControlIconSize,
          icon: FushiIcon(_videoControlItemIcon(item)),
          // TODO-604：与底栏 / 顶栏按钮的 buttonBarButtonColor 同源。UI 巡检 PR-4：
          // 同源改为 chrome 固定亮色强调色 [_videoChromeAccent]（裸图标浮在画面 /
          // 固定深色 scrim 上，跟随 cs.primary 在浅色 / eink 主题下黑压黑）。
          // 2026-10-06：字形改中性前景，强调色只留给主操作与进度。
          // 2026-10-14：胶囊里的按钮前景跟随 app 日间 / 深色模式
          // （[_videoChromeButtonForeground]），这枚是**裸压画面**的单钮、没有胶囊
          // 垫底，日间近黑会在暗画面上看不见，所以固定近白。
          color: videoChromeNeutralForeground,
          onPressed: () => _activateVideoControlItem(
            item,
            controller,
            popoverLink: popoverLink,
            sourceSlot: slot,
          ),
        ),
      );
      if (popoverLink == null) return button;
      return _controlPopoverAnchor(
        kind: _VideoControlPopoverKind.speed,
        link: popoverLink,
        desktop: _isDesktopVideoControls,
        sourceSlot: slot,
        sourceItem: VideoControlItem.speed,
        child: button,
      );
    }

    return Align(
      alignment: alignment,
      // TODO-658/BUG-383: 圆角 / 刘海手机（styles.xml `shortEdges` 把画面画进 cutout 区，
      // 故 `viewPadding.left/right` 非零）上，旧实现 `SafeArea`（按 viewPadding 内缩四边）
      // **外套** `Padding(只 left/right:12)` 的控件自有 margin = 两段**相加**双重内缩，把
      // 左 / 右浮条推离侧边形成对称大留白。改为**逐边取 max**（控件 margin 与系统安全区取
      // 较大者，而非叠加）：既不被圆角真正裁掉（仍 ≥ 安全区），又消除多余留白（安全区 ≥
      // 12 时控件正贴安全区内缘、不再额外 +12）。竖直方向同理 max 兜底横屏顶 / 底 cutout。
      child: Padding(
        padding: _mergeRailSafeAreaPadding(padding),
        // 只在真正的按钮列上挂 keep-alive hover（不是整片 Positioned.fill）——否则鼠标
        // 在画面任意处都会被当成「悬在 rail 上」、rail 永不淡出（BUG-283）。
        child: _railHoverKeepAlive(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (int i = 0; i < railItems.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(height: 8),
                buttonFor(railItems[i]),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 浮动侧栏内缩：把控件自有 margin [railMargin] 与系统安全区（[MediaQuery.viewPadding]，
  /// 含圆角 / 刘海 cutout）**逐边取 max** 合并（TODO-658/BUG-383）。
  ///
  /// 取 max 而非旧 `SafeArea`(安全区) + `Padding`(margin) 的**相加**：相加在 `shortEdges`
  /// cutout 手机上让左 / 右浮条被双重内缩、推离侧边留大白边；逐边取 max 保证控件既不被圆角
  /// 裁掉（结果 ≥ 安全区），又不在安全区已够大时再叠 margin（结果 = max，不再额外加 12）。
  EdgeInsets _mergeRailSafeAreaPadding(EdgeInsetsGeometry railMargin) {
    final EdgeInsets margin = railMargin.resolve(Directionality.of(context));
    final EdgeInsets safe = MediaQuery.of(context).viewPadding;
    return EdgeInsets.fromLTRB(
      math.max(margin.left, safe.left),
      math.max(margin.top, safe.top),
      math.max(margin.right, safe.right),
      math.max(margin.bottom, safe.bottom),
    );
  }

  /// 桌面姿态下半屏的播放面板（见 [VideoTabletopPanel]）。
  Widget _videoTabletopPanel(VideoPlayerController controller) {
    return VideoTabletopPanel(
      key: const ValueKey<String>('video_tabletop_panel'),
      listenable: Listenable.merge(<Listenable>[controller, _titleNotifier]),
      positionListenable: controller.positionMsListenable,
      title: () => _titleNotifier.value,
      isPlaying: () => controller.isPlaying,
      position: () => Duration(milliseconds: controller.positionMs ?? 0),
      duration: () => Duration(milliseconds: controller.durationMs ?? 0),
      onPlayPause: () => unawaited(controller.playOrPause()),
      onSeek: (Duration d) {
        _recordVideoJumpDeparture(
          d.inMilliseconds,
          source: JumpSource.progressBar,
        );
        unawaited(controller.seekMs(d.inMilliseconds));
      },
      onSeekRelative: (num seconds) => unawaited(
        controller.seekRelative(VideoAsbplayerConfig.seekStepMs(seconds)),
      ),
      seekSeconds: _asbConfig.seekSeconds,
      longSeekSeconds: _asbConfig.longSeekSeconds,
    );
  }

  /// 把 [video]（media_kit `Video` 控件）与字幕跳转列表面板组成「真 push-aside」横向
  /// 布局（TODO-121，asbplayer 同款）。面板可见时返回 `Row[Expanded(video), 面板列]`：
  /// `Expanded` 收窄 `Video` 的 `Container` 宽度 → libmpv 纹理的 `FittedBox` 真正缩窄
  /// （画面整体左移、不被遮），而面板作为同级兄弟列占右侧固定宽度（不再 overlay 盖画面）。
  /// 隐藏时面板列宽收成 0、`Video` 占满整行（像素级等价于无面板的旧布局）。
  ///
  /// 窗口与全屏两条路径都各自调本函数包裹自己那棵 `Video`（窗口在 [_buildVideoBody]，
  /// 全屏在 [_pushNeutralizedVideoFullscreen] 自建的全屏路由里）——media_kit 全屏推独立
  /// root 路由、复用同一 controls builder，但 `Video` 控件由我们两处分别构建，故两路径
  /// 都能真挤窄、且字幕 overlay（在 `Video` controls 内 `Positioned.fill`）随收窄后的
  /// `Video` 区自动受限，不会画到被挤走的右侧或飘上面板。
  ///
  /// 可见性走 [_subtitleListVisible]（[ValueNotifier]，全屏路由也响应，BUG-120 同源）。
  /// 面板列宽按界面宽取 ~28%（横屏右侧栏，clamp 240..420），参照 asbplayer / YouTube
  /// transcript 侧栏占比。
  ///
  /// [surfaceKey]：画面的 GlobalKey 身份，**只有窗口宿主传**（[_videoSurfaceKey]）。
  /// 全屏路由压在窗口页之上时窗口侧那棵 `Video` 仍挂在树里（路由 maintainState），
  /// 两处同时挂同一个 GlobalKey 会让框架把 element 在两个宿主间抢来抢去——全屏后
  /// 窗口与全屏两边都没有 `Video`，整屏只剩路由底色（BUG：一全屏就白屏）。全屏路由
  /// 只在桌面出现、不会切竖屏学习版式，用不着跨版式保留身份，传 null。
  Widget _videoWithSubtitlePanel(
    VideoPlayerController controller,
    Widget surface, {
    required GlobalKey? surfaceKey,
  }) {
    // 画面在横屏布局与竖屏学习版式之间搬家时保留同一个 element（拍板台 P9AS-fvjJh）。
    final Widget video = surfaceKey == null
        ? surface
        : KeyedSubtree(key: surfaceKey, child: surface);
    // TODO-637：字幕列表是「带 × 的非阻塞侧栏」——画面区不再叠任何 barrier。此前
    // BUG-256 在画面区叠一层不透明（opaque）的「点画面关列表」barrier，它罩在画面
    // 字幕 overlay（[VideoSubtitleOverlay] 的查词手势）之上吃掉所有画面点击 → 列表
    // 开着时画面字幕查不了词（TODO-636 根因）。删 barrier 后画面区是裸 [video]，画面
    // 字幕命中恢复、可查词；关列表统一走 × / Esc / 控制条字幕按钮，三者都经
    // [_closeSubtitleJumpList]（单一真相源：清挖词选择 + 隐藏列表 + 唤回控制条 +
    // 归还焦点；见 _subtitleJumpSidePanel 里面板的 onClose 与 _toggleSubtitleJumpList 的关闭
    // 分支）。barrier 删除后列表锁定（TODO-611，原本
    // 唯一作用是把 barrier 门控成 no-op）失去意义，一并移除（TODO-634）。
    //
    // TODO-638 后续视觉升级：字幕列表继续 push-aside；剧集列表改成视频底部的横向
    // overlay rail（[_episodeOverlayPanel]），以画面本身作沉浸式背景。两者仍互斥，
    // 所以剧集轨道出现时字幕侧栏宽度必为 0。
    //
    // 折叠屏桌面姿态（半开平放、横向折痕）：整块播放区——画面、字幕侧栏、选集横轨
    // 及其点外关闭层——都留在折痕上方，下半屏常驻播放面板。切分必须包在这一整块
    // 外面：只切画面那一格时，横轨的 opaque 关闭层（Positioned.fill）与贴底的横轨会
    // 铺到下半屏面板上，横轨开着时点面板只会关横轨；字幕侧栏也会整列跨过折痕。
    // 窗口与全屏两处 Video 都经这里，一处接线；小窗 / 画中画不切分（系统或小窗
    // chrome 接管）。
    final Widget playbackArea = ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        _subtitleListVisible,
        _episodeListVisible,
        // 聊天回放栏（拍板台 zTedU_pOQF）与字幕列表同为推挤式侧栏、互斥；查词浮层开 / 关
        // 时聊天栏上的被查词高亮跟着亮灭。
        _liveChatVisible,
        _lookupOverlayActive,
      ]),
      builder: (BuildContext _, __) {
        final bool visible = _subtitleListVisible.value;
        final bool episodeVisible = _episodeListVisible.value;
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            _subtitleJumpSidePanel(
              controller,
              visible,
              // 聊天回放栏是画面格里再挤出的一列：两列互斥，同一时刻至多一列展开。
              _liveChatSidePanel(
                controller,
                _liveChatVisible.value,
                // 网页档：站点 WebView 垫在画面槽最底层（随字幕列表挤窄），
                // 见 web_source.part.dart。
                _driver.wrapVideoSurface(video),
              ),
            ),
            // BUG-1501：选集横轨打开时，底部面板之外的视频区域就是点外关闭面。
            // barrier 放在视频之上、横轨之下：点视频只关选集且不穿透播放器手势；
            // 横轨卡片 / X 位于其后绘制，仍优先命中自身。隐藏态完全不挂，零拦截。
            if (episodeVisible)
              Positioned.fill(
                // 顶栏与播放条留给它们自己：面板开着时按钮与进度条照常可点。
                top: _subtitleControlsTopReserve(),
                bottom: _videoBarBottomReserve(),
                child: GestureDetector(
                  key: const ValueKey<String>('video-episode-dismiss-barrier'),
                  behavior: HitTestBehavior.opaque,
                  onTap: _closeEpisodeList,
                ),
              ),
            _episodeOverlayPanel(episodeVisible),
          ],
        );
      },
    );
    final Widget page = ValueListenableBuilder<VideoMiniSurface>(
      valueListenable: _miniSurface,
      builder: (BuildContext context, VideoMiniSurface surface, __) {
        // 拍板台 P9AS-fvjJh：手机 / 平板竖屏看横版视频 → 竖屏学习版式（视频贴顶、
        // 当前句 + 页签在下）。竖版视频、关了「竖屏时显示字幕列表」、小窗都走下面
        // 的普通布局（画面铺满、字幕压在画面上、右侧竖排按钮）。
        final VideoPortraitLayoutKind portrait = _portraitLayoutKind(context);
        // 记下视频条下沿，供竖屏查词卡停靠（根 Overlay 里读，见 portrait.part.dart）。
        _portraitVideoBottom = videoPortraitVideoBottom(
          kind: portrait,
          screen: MediaQuery.sizeOf(context),
          topInset: MediaQuery.paddingOf(context).top,
          videoAspectRatio: _videoAspectRatio,
        );
        if (portrait != VideoPortraitLayoutKind.none) {
          return _buildPortraitLayout(controller, video, portrait);
        }
        return FushiTabletopSplit(
          enabled: surface == VideoMiniSurface.none,
          top: playbackArea,
          bottomBuilder: (BuildContext _) => _videoTabletopPanel(controller),
        );
      },
    );
    return _withSubtitleBrowser(
      controller,
      page,
      windowHost: surfaceKey != null,
    );
  }

  /// 控制条背后的顶 / 底暗化层（[_VideoChromeSkin.chromeBackdrop]）：[dimmed] =
  /// 很淡的顶 / 底暗化（Apple）；否则是零尺寸盒（MD3 / 墨水屏）。显隐跟控制条同一个
  /// notifier、同速淡入淡出。
  Widget _videoChromeBackdrop({required bool dimmed}) =>
      VideoAppleChromeBackdrop(
        enabled: dimmed,
        visible: _videoControlsVisible,
        duration: _videoControlsTransitionDuration,
        // 方案 C：底部玻璃挂在控制条子树里（与按钮同一条淡入淡出进度），这一层只剩
        // 触屏的顶 / 底暗化；桌面不压暗画面（用户 2026-12-22）。
        capsule: null,
        showTopScrim: !_isDesktopVideoControls && _controlsDensity.showTopBar,
        showBottomScrim:
            !_isDesktopVideoControls && _controlsDensity.showBottomButtonBar,
      );

  /// 锁 / 解锁按钮本体（带圆底，TODO-126 起的侧边锁样式）。沉浸锁定态侧栏里的锁按钮
  /// 走这里（[_buildVideoSideRailFor]）——它是沉浸态唯一常驻可点的退出口，比裸图标醒目。
  ///
  /// 图标是**状态语义**（锁住=闭锁图标），与悬浮字幕锁 / OSD（[_toggleImmersiveLock] 里
  /// 锁定用 [Icons.lock_outline] / 解锁用 [Icons.lock_open_outlined]）/ Android FloatingLyricService
  /// / Windows floating_lyric_window 统一（TODO-153/BUG-216，原先反成「动作提示」语义=锁住却
  /// 显示开锁，与用户预期相反）。tooltip 仍是**动作语义**（锁住时「点击解锁」合理）。
  ///
  /// 可见性不在这里：沉浸态整层侧栏由 [_withImmersiveLockAutoHide] 管（[_lockButtonVisible]
  /// 2s 淡出、点画面 / 鼠标移动唤回）。淡出后不拦点击，但 Esc / Shift+L 始终可解锁（守卫
  /// 已钉）——故淡出不会让用户失去退出口。
  Widget _buildLockToggleButton({required bool locked}) {
    final ColorScheme cs = _videoChromeColorScheme(context);
    final _VideoChromeSkin skin = _chromeSkin;
    // Apple：锁钮是一枚透明液态玻璃圆钮 + 白色字形（玻璃垫在背后，Material 圆底换成
    // 透明只留裁切）；MD3 带自有 surface 圆底（[_VideoChromeSkin.lockButtonColors]）。
    final ({Color fill, Color glyph}) colors = skin.lockButtonColors(cs);
    return skin.glassSurface(
      child: Material(
        color: colors.fill,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: FushiIconButtonControl(
          tooltip: locked ? t.video_immersive_unlock : t.video_menu_lock,
          iconSize: _videoControlIconSize,
          // TODO-604：与左 / 右侧浮条按钮、底 / 顶栏按钮统一用主题强调色 cs.primary。
          color: colors.glyph,
          // 状态语义（TODO-153/BUG-216）：锁住=闭锁图标、未锁=开锁图标。
          icon: FushiIcon(
            locked ? Icons.lock_outline : Icons.lock_open_outlined,
          ),
          onPressed: _toggleImmersiveLock,
        ),
      ),
    );
  }

  // ── 拖拽调整字幕位置（TODO-2838）─────────────────────────────────────────

  /// 进入拖拽调整模式（设置面板「拖拽调整位置」入口，经
  /// [VideoQuickSettingsHost.onEnterSubtitleDragAdjust] 调到这里）：先关设置侧栏
  /// （面板盖着画面没法拖），再打开模式让字幕 overlay 切换到拖拽指针面。
  void _enterSubtitleDragAdjust() {
    _hideVideoSidePanel();
    _rebuild(() => _subtitleDragAdjustActive = true);
  }

  /// 进入「浮条调轴」模式（设置面板「字幕调轴」行的浮条按钮，经
  /// [VideoQuickSettingsHost.onEnterSubtitleDelayBar] 调到这里）：关掉设置侧栏（它
  /// 盖着字幕看不到实时效果），在画面顶部挂一条只含调轴控件的浮条。
  void _enterSubtitleDelayBar() {
    _hideVideoSidePanel();
    _rebuild(() => _subtitleDelayBarActive = true);
  }

  /// 「浮条调轴」浮条：画面顶部居中一条紧凑浮层（与设置面板同一中性深色表面），
  /// 内容是 [VideoSubtitleSyncRow] 的浮条形态——±步进 + 可点按输入的读数 + 上/下句
  /// 对齐到此刻 + 自动对轴 + 完成。字幕区域（画面底部）完全不遮，调一下立刻看到
  /// 效果；「完成」退出。非模式态零尺寸。布局（缩放层必须在对齐外面，否则浮条被
  /// 撑成盖住画面的大板）见 [VideoTopFloatBarLayer]。
  Widget _buildSubtitleDelayBar() {
    if (!_subtitleDelayBarActive) return const SizedBox.shrink();
    return VideoTopFloatBarLayer(
      scale: _videoUiScale,
      surfaceKey: const ValueKey<String>('video-subtitle-delay-bar'),
      child: PanelFocusScope(
        visible: true,
        restoreFocus: () =>
            _focusOwnership.reclaim(FocusReclaimCause.overlayClosed),
        child: VideoSubtitleSyncRow(
          host: _buildVideoQuickSettingsHost(),
          floatBar: true,
          onDone: () => _rebuild(() => _subtitleDelayBarActive = false),
        ),
      ),
    );
  }

  // ── 字幕遮布编辑 ─────────────────────────────────────────────────────────

  /// 智能遮布的识别器：设置里选的本机 OCR 模型（离线、不上传），与截屏识字 / 硬字幕
  /// OCR 同一个入口；遮布层随智能模式开关建 / 拆。
  SmartSubtitleMaskDetector _createSmartSubtitleMaskDetector() =>
      LocalOcrSmartSubtitleMaskDetector(
        LocalScreenOcr(
          createMangaOcrService(localModel: _smartSubtitleMaskOcrModel),
        ),
      );

  /// 进入「调整字幕遮布」模式（设置面板入口）：关设置侧栏（面板盖着画面没法拖），
  /// 打开编辑框。开关是关的也照样显示遮布，方便先摆好再开。
  void _enterSubtitleMaskEdit() {
    _hideVideoSidePanel();
    _subtitleMaskDraft.value = appModel.prefsRepo.videoSubtitleMask.rect;
    _rebuild(() => _subtitleMaskEditing = true);
  }

  void _exitSubtitleMaskEdit() {
    _subtitleMaskDraft.value = null;
    _rebuild(() => _subtitleMaskEditing = false);
  }

  void _commitSubtitleMaskRect(Rect rect) {
    unawaited(
      appModel.prefsRepo.setVideoSubtitleMask(
        appModel.prefsRepo.videoSubtitleMask.copyWith(rect: rect),
      ),
    );
  }

  /// 编辑框（全画面层，只有框和四角吃指针）+ 顶部横幅（提示 / 重置 / 完成）。
  List<Widget> _buildSubtitleMaskEditOverlays(
    VideoPlayerController controller,
  ) {
    if (!_subtitleMaskEditing) return const <Widget>[];
    final ColorScheme cs = _videoChromeColorScheme(context);
    final TextStyle? labelStyle = Theme.of(
      context,
    ).textTheme.labelLarge?.copyWith(color: cs.onSurface);
    return <Widget>[
      Positioned.fill(
        child: Theme(
          data: Theme.of(context).copyWith(colorScheme: cs),
          child: ValueListenableBuilder<VideoSubtitleMaskConfig>(
            valueListenable: appModel.prefsRepo.videoSubtitleMaskListenable,
            builder:
                (
                  BuildContext context,
                  VideoSubtitleMaskConfig config,
                  Widget? _,
                ) => VideoSubtitleMaskEditLayer(
                  controller: controller,
                  fit: videoFitModeToBoxFit(_videoFitMode),
                  config: config,
                  draftRect: _subtitleMaskDraft,
                  onCommit: _commitSubtitleMaskRect,
                ),
          ),
        ),
      ),
      SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: FushiStaggeredEntrance(
              index: 0,
              child: _chromeSkin.noticePanel(
                color: cs.surfaceContainer.withValues(
                  alpha: kVideoOverlaySolidAlpha,
                ),
                radius: FushiBorderRadius.dialog,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      FushiIcon(
                        FushiIcons.subtitleMask,
                        size: 18,
                        color: cs.primary,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          appModel.prefsRepo.videoSubtitleMask.mode ==
                                  VideoSubtitleMaskMode.smart
                              ? t.video_subtitle_mask_smart_edit_hint
                              : t.video_subtitle_mask_edit_hint,
                          style: labelStyle,
                        ),
                      ),
                      const SizedBox(width: 12),
                      FushiTextButton(
                        key: const Key('video-subtitle-mask-reset'),
                        onPressed: () {
                          _subtitleMaskDraft.value =
                              VideoSubtitleMaskConfig.kDefaultRect;
                          _commitSubtitleMaskRect(
                            VideoSubtitleMaskConfig.kDefaultRect,
                          );
                        },
                        child: Text(t.video_subtitle_mask_reset),
                      ),
                      const SizedBox(width: 4),
                      FushiFilledButton(
                        key: const Key('video-subtitle-mask-done'),
                        onPressed: _exitSubtitleMaskEdit,
                        child: Text(t.dialog_done),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  /// 拖拽松手回调（[VideoSubtitleOverlay.onDragAdjustEnd]）：把落点解析出的锚定边 +
  /// 距边距离写回 [_subtitleStyle] 对应层的字段并持久化（复用 [_persistSubtitleStyle]
  /// 的「更新页面快照 + 落 pref + setState」全链路）。主副各自独立：拖主字幕写
  /// mainAnchor/bottomPadding，拖副字幕写 secondaryAnchor/secondaryBottomPadding。
  void _handleSubtitleDragAdjustEnd({
    required bool isSecondary,
    required SubtitleLayerVAnchor anchor,
    required double padding,
  }) {
    final VideoSubtitleStyle next = isSecondary
        ? _subtitleStyle.copyWith(
            secondaryAnchor: anchor,
            secondaryBottomPadding: padding,
          )
        : _subtitleStyle.copyWith(mainAnchor: anchor, bottomPadding: padding);
    unawaited(_persistSubtitleStyle(next));
  }

  /// 拖拽调整模式的顶部横幅：提示文案 + 「完成」按钮退出。非模式态返回零尺寸盒。
  /// 挂在 chrome 层（OSD 之后），不参与字幕 overlay 的指针面。圆角走
  /// [FushiBorderRadius] 共享 token、面色用非分档 surfaceContainer（MD3 守卫纪律）。
  Widget _buildSubtitleDragAdjustBanner() {
    if (!_subtitleDragAdjustActive) return const SizedBox.shrink();
    final ColorScheme cs = _videoChromeColorScheme(context);
    final TextStyle? labelStyle = Theme.of(
      context,
    ).textTheme.labelLarge?.copyWith(color: cs.onSurface);
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: _chromeSkin.noticePanel(
            color: cs.surfaceContainer.withValues(
              alpha: kVideoOverlaySolidAlpha,
            ),
            radius: FushiBorderRadius.dialog,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  FushiIcon(
                    Icons.open_with_outlined,
                    size: 18,
                    color: cs.primary,
                  ),
                  const SizedBox(width: 8),
                  Text(t.video_subtitle_drag_adjust_hint, style: labelStyle),
                  const SizedBox(width: 12),
                  FushiFilledButton(
                    key: const Key('video-subtitle-drag-adjust-done'),
                    onPressed: () =>
                        _rebuild(() => _subtitleDragAdjustActive = false),
                    child: Text(t.dialog_done),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 捕获 [_VideoFushiPageState._videoControlsContext] 的那个子树节点：被移出树（网页档在
/// 播放器档 / 网页之间切、原盘菜单换正片、全屏路由换宿主）时立刻交还引用。只靠
/// `context.mounted` 不够——停用（deactivate）到真卸载之间 mounted 仍是 true，这一帧里
/// 兄弟层读全屏态（[isFullscreen]）就是在停用节点上查祖先（「Looking up a deactivated
/// widget's ancestor is unsafe」）。
class _VideoControlsContextCapture extends StatefulWidget {
  const _VideoControlsContextCapture({
    required this.onRelease,
    required this.builder,
  });

  final void Function(BuildContext context) onRelease;
  final WidgetBuilder builder;

  @override
  State<_VideoControlsContextCapture> createState() =>
      _VideoControlsContextCaptureState();
}

class _VideoControlsContextCaptureState
    extends State<_VideoControlsContextCapture> {
  @override
  void deactivate() {
    widget.onRelease(context);
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}
