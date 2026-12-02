// GENERATED-NOTE: extracted from video_fushi_page.dart (TODO-590 batch15).
part of '../video_fushi_page.dart';

/// Fullscreen domain methods extracted via part-of (TODO-590 batch15); shared
/// private scope. Behaviour-preserving: every body is moved character-for-
/// character except the two `State.setState(...)` rebuilds inside
/// [_pushNeutralizedVideoFullscreen] (`_videoFullscreenActive = true`) and
/// [_onVideoFullscreenRouteClosed] (`_videoFullscreenActive = false`), which are
/// routed through the main shell's `_rebuild(...)` forwarder — the established
/// part paradigm, since an extension cannot call the @protected `State.setState`
/// directly. No `@override` member is moved, so no forwarder is needed; no host
/// `static` member is referenced, so no `_VideoFushiPageState.`-qualification is
/// required (unlike batch11/12). Every symbol the bodies touch is an instance
/// getter/field/method resolved through the shared private scope (`isFullscreen`,
/// `exitFullscreen`, `isMobilePlatform`, `_videoFullscreenTransitioning`,
/// `_videoFullscreenActive`, `_videoFullscreenRoute`, `_controller`,
/// `_focusOwnership`, `_videoWithSubtitlePanel`, `_videoFitMode`,
/// `videoFitModeToBoxFit`, `_videoControlIconSize`, `_handleBackOrExit`,
/// `defaultEnterNativeFullscreen`, `defaultExitNativeFullscreen`, etc.).
///
/// Covers the self-built fullscreen-route lifecycle
/// ([_toggleVideoFullscreen] / [_pushNeutralizedVideoFullscreen] /
/// [_onVideoFullscreenRouteClosed] / [_exitVideoFullscreen]), the fullscreen
/// toggle button ([_buildFullscreenButton]), and the orientation/immersive
/// native-fullscreen enter/exit callbacks that replace media_kit defaults
/// ([_enterVideoNativeFullscreen] / [_exitVideoNativeFullscreen]).
///
/// The orientation lifecycle helpers that bracket the native callbacks
/// ([_applyVideoOrientationLock] / [_applyVideoImmersiveMode] /
/// [_restoreOrientationOnExit]) intentionally stay in the main shell — they are
/// page enter/exit orientation ownership, not fullscreen toggling. The dangling
/// doc comment that was orphaned above `_toggleVideoFullscreen` (it describes the
/// desktop controls theme, whose method `_desktopControlsTheme` left for
/// controls_theme.part.dart in batch11) is left untouched in the main shell — it
/// is a batch11 leftover, not part of this fullscreen block, so it is not moved.
extension _VideoFullscreen on _VideoFushiPageState {
  /// 当前是否真的处于 **media_kit 全屏路由**（BUG-1783）。
  ///
  /// 给叠在控制条 Stack 上的**兄弟层**（章节刻度 / 缩略图预览）判断该不该吃系统安全区用：
  /// 它们不在 controls 子树里，拿不到 media_kit 的 Fullscreen InheritedWidget，只能经
  /// [_videoControlsContext]（controls 子树内 Builder 捕获）反查。
  ///
  /// 移动端**直接短路 false**：BUG-221 已把移动端全屏路由统一 no-op 掉，横屏沉浸态是唯一
  /// 形态。短路同时避开「兄弟层在同帧早于 Builder 回调执行、只能读到上一帧 context」的时序
  /// 依赖——移动端恰恰是本 bug 的唯一暴露面，不能让它的正确性挂在帧序上。
  /// [_VideoControlsContextCapture] 被移出树时交还引用：只清它自己存进去的那个（新节点
  /// 可能已经先一步存了自己的）。重新插回树时 StatefulElement.activate 会重建、再存一次。
  void _releaseVideoControlsContext(BuildContext context) {
    if (identical(_videoControlsContext, context)) _videoControlsContext = null;
  }

  bool get _isVideoFullscreenRoute {
    if (isMobilePlatform) return false;
    final BuildContext? ctx = _videoControlsContext;
    return ctx != null && ctx.mounted && isFullscreen(ctx);
  }

  /// 控制条兄弟层与 media_kit 控制条**同源**的外层 padding（BUG-1783）。
  /// 几何收敛进纯函数 [videoControlsChromeInsets]，页面与测试同源调用。
  EdgeInsets _videoControlsChromeInsets() => videoControlsChromeInsets(
    isFullscreenRoute: _isVideoFullscreenRoute,
    systemPadding: MediaQuery.of(context).padding,
  );

  @writesSyncKernelTable
  Future<void> _toggleVideoFullscreen(BuildContext context) async {
    // BUG-221: 移动端永不进 media_kit 全屏路由（横屏沉浸态即唯一形态）。统一在此单一收口
    // no-op，杜绝任何入口（双击 / 全屏按钮 / 快捷键 / 右键菜单）把移动端推进全屏路由——
    // 全屏路由会带来「退全屏弹回竖屏」与「全屏 PopScope 吞第一次返回的两段式退出」。桌面
    // 不受影响（窗口全屏走 native window，返回行为本就合理）。
    if (isMobilePlatform) return;
    // 全屏与小窗互斥，两个方向都要收口：`DesktopMiniWindowMode.enter` 做了「进小窗先退
    // 全屏」，这里做另一个方向——小窗里按 F11 / 双击画面，先退小窗再进全屏。否则 runner
    // 全屏（巨窗 + TOPMOST）叠在小窗态之上，密度判据对小窗表面恒回 mini：整屏只有居中
    // 三键、无进度条无顶栏、顶部一条 32px 拖动带。
    if (_miniWindowSurface == VideoMiniSurface.desktopMiniWindow) {
      await _exitVideoMiniWindow();
      if (!mounted || !context.mounted) return;
    }
    // 网页档：站点画面是 WebView2 子窗口，不会跟进新推的全屏路由——只做窗口全屏，
    // 页面本身铺满（见 web_source.part.dart）。
    if (_webMode) return _toggleWebWindowFullscreen();
    return isFullscreen(context)
        ? _exitVideoFullscreen(context)
        : _pushNeutralizedVideoFullscreen(context);
  }

  /// BUG-839：从全屏页连播/换集而来的新页（[VideoFushiPage.initialFullscreen]）在首帧
  /// 就绪后自动重进全屏路由，保持连播全屏沉浸不被换集打断。
  ///
  /// 换集本地分支（[_VideoEpisode._switchEpisode]）先退旧页全屏路由再 `pushReplacement`
  /// 到本集页（否则 `pushReplacement` 会误替换栈顶全屏路由、漏栈旧集页，致 ESC 逐层退）；
  /// 新页则由本方法在就绪后重进全屏，端到端观感 = 换集全程全屏、ESC 一次退出。
  ///
  /// 一次性（[_initialFullscreen]）；仅桌面（移动端无全屏路由，[_pushNeutralizedVideoFullscreen]
  /// 本就 no-op）。controls 首建帧才设 [_videoControlsContext]、可能晚于就绪帧，所以这里
  /// 只开闸：真正的尝试由 context 赋值点 [_captureVideoControlsContext] 与失败 / 缺失态
  /// 渲染事件触发，不逐帧轮询、也没有「30 帧没等到就放弃」的上限（video-36e）。两条就绪
  /// 路径（快路径直接翻真 / 慢路径 [_promoteVideoReady]）都调它，闸门去重。
  @writesSyncKernelTable
  void _scheduleInitialFullscreenIfNeeded() {
    if (_initialFullscreen.isSettled) return;
    // 原盘会话（桌面、「播放原盘时自动全屏」开）同样在就绪后进全屏路由；退出会话时
    // 路由 pop → runner 按进入前保存的 WINDOWPLACEMENT 还原最大化 / 尺寸 / 位置。
    if (!(widget.initialFullscreen || _wantsDiscAutoFullscreen) ||
        isMobilePlatform) {
      _initialFullscreen.settle();
      return;
    }
    _initialFullscreen.arm();
  }

  /// controls 子树 [Builder] 捕获 context 的唯一写入点：写完通知重进全屏闸门（未开闸 /
  /// 已关闸时是 no-op，同帧多次捕获合并成一次帧后尝试）。
  @writesSyncKernelTable
  void _captureVideoControlsContext(BuildContext captured) {
    _videoControlsContext = captured;
    _initialFullscreen.notify();
  }

  /// 闸门的一次尝试（帧后回调里跑）：context 还没到就等下一个事件，不排下一帧。
  @writesSyncKernelTable
  VideoInitialFullscreenStep _attemptInitialFullscreen() {
    if (!mounted) return VideoInitialFullscreenStep.settled;
    // 失败/缺失态 controls 永不建 → context 永为 null，放弃。
    // BUG-2043：放弃重进全屏路由时必须把接管来的原生全屏还回去，否则窗口停在
    // 无全屏路由的原生全屏态（标题栏隐着、ESC 退页后书架铺满整屏）。
    if (_failed || _missingResource) {
      _releaseHandedOverNativeFullscreen();
      return VideoInitialFullscreenStep.settled;
    }
    final BuildContext? ctx = _videoControlsContext;
    if (ctx == null || !ctx.mounted) return VideoInitialFullscreenStep.waiting;
    if (isFullscreen(ctx)) {
      // 栈上已有全屏路由（退出由它的 pop 收口）：接管来的所有权本就归路由，放手。
      _ownsHandedOverNativeFullscreen = false;
      return VideoInitialFullscreenStep.settled;
    }
    // 所有权在 [_pushNeutralizedVideoFullscreen] 真的建出全屏路由的那一刻才翻假，
    // 不在这里提前翻——该方法开头还有 `_videoFullscreenTransitioning` 一道提前
    // return，提前翻假会让窗口停在「原生全屏但栈上无全屏路由」的悬空态，且
    // dispose 的 [_releaseHandedOverNativeFullscreen] 已成 no-op、退不回去。
    unawaited(_pushNeutralizedVideoFullscreen(ctx));
    return VideoInitialFullscreenStep.settled;
  }

  /// BUG-2043：从全屏页换集而来的新页（[VideoFushiPage.initialFullscreen]）在 initState
  /// 认领旧页留下的**原生**全屏：旧页不再退原生全屏就被摘掉，窗口此刻仍是原生全屏、
  /// 但栈上没有全屏路由（要等本页就绪才压）。认领 = 记下「本页负责收尾」+ Windows 上
  /// 立刻持有 app 标题栏 owner（旧页 dispose 会释放它自己的 owner；没有本页这份，
  /// 标题栏会在全屏尺寸的窗口顶部闪出一条）。
  void _claimHandedOverNativeFullscreen() {
    if (!widget.initialFullscreen || isMobilePlatform) return;
    _ownsHandedOverNativeFullscreen = true;
    if (Platform.isWindows) {
      FushiDesktopTitleBar.setContentFullscreen(owner: this, enabled: true);
    }
  }

  /// BUG-2043：本页还持有接管来的原生全屏、却不会再压全屏路由（就绪失败 / 超时 /
  /// 加载中被退出）时，亲自退原生全屏。幂等；所有权已移交路由或下一集时 no-op。
  void _releaseHandedOverNativeFullscreen() {
    if (!_ownsHandedOverNativeFullscreen) return;
    _ownsHandedOverNativeFullscreen = false;
    unawaited(_exitVideoNativeFullscreen());
  }

  @writesSyncKernelTable
  Future<void> _pushNeutralizedVideoFullscreen(BuildContext context) async {
    if (_videoFullscreenTransitioning || isFullscreen(context)) return;
    if (!context.mounted) return;
    _videoFullscreenTransitioning = true;
    final VideoStateInheritedWidget inherited = VideoStateInheritedWidget.of(
      context,
    );
    final VideoState stateValue = inherited.state;
    final contextNotifierValue = inherited.contextNotifier;
    final videoViewParametersNotifierValue =
        inherited.videoViewParametersNotifier;
    final VideoController controllerValue = stateValue.widget.controller;
    // 字幕跳转列表「真 push-aside」（TODO-121）在全屏路由里也要包裹自建的 Video，需本页
    // 持有的 [VideoPlayerController]（face：cues / currentCueIndex / skipToCue）。全屏只在
    // 播放中触发、_controller 必非空，缺失则退化为不包面板（画面占满，等价旧全屏）。
    final VideoPlayerController? playerController = _controller;
    final Future<void> Function() enterNativeFullscreen =
        stateValue.widget.onEnterFullscreen;
    final Future<void> Function() exitNativeFullscreen =
        stateValue.widget.onExitFullscreen;
    final MaterialVideoControlsTheme? mobileTheme =
        MaterialVideoControlsTheme.maybeOf(context);
    final MaterialDesktopVideoControlsTheme? desktopTheme =
        MaterialDesktopVideoControlsTheme.maybeOf(context);

    try {
      // 先置位再 push：同一帧里窗口侧 controls 经 [VideoControlsFocusGate] 卸载、
      // 全屏侧 controls 挂载，保证共享 [_videoFocusNode] 任意时刻只被一个 Focus
      // 持有（见 _videoFullscreenActive 的文档）。
      if (mounted) _rebuild(() => _videoFullscreenActive = true);
      // 路由本身也登记为宿主（[WindowFullscreenHostPageRoute]，BUG-3223）：子树里的
      // [WindowFullscreenHost] 要等首次 build 才登记，晚于 push 一帧；换集接管时
      // 旧集页的离场判定恰好落在这一帧里，只靠 widget 登记仍会误退全屏。
      final PageRouteBuilder<void>
      fullscreenRoute = WindowFullscreenHostPageRoute<void>(
        // 全屏就是在看同一个视频，只是换了个宿主路由：声明豁免学习计时
        // （[StudyCoverTracker] 默认把压在本页之上的路由都判成「盖住」）。全屏之上
        // 再压的菜单 / 对话框照样盖住本页，照样停表。
        settings: studyClockRouteSettings(transparent: true),
        // BUG-697（TODO-1378）：全屏路由内容必须包进与窗口模式同一个
        // [_wrapVideoGamepadControls]（Actions<GamepadButtonIntent> + 旁观 Focus）。
        // 全屏是推到根 navigator 的独立路由，窗口侧 build() 外层的手柄输入层不是
        // 这棵子树的祖先；桌面手柄轮询以 primaryFocus.context 为派发起点
        // （gamepad_service._dispatchContext），进全屏后共享 [_videoFocusNode] 被
        // 全屏侧 controls 持有，Actions.maybeInvoke 沿元素树向上找不到
        // GamepadButtonIntent 处理器 → A/D-pad 落进 GamepadService 的
        // ActivateIntent/焦点遍历兜底，在这棵无可聚焦兄弟的子树里静默 no-op；
        // 只有 B 走 navigatorKey.maybePop 兜底还活着。同一个 wrapper 让全屏子树
        // 拥有与窗口完全一致的手柄语义（A=播放/暂停、dpad=快进快退/音量、
        // B=globalBack「返回上一级」逐级退出……），不在 gamepad_service 里加全屏特判。
        // HDR 直通：全屏路由的 Material 底色在宿主窗激活时透明（同窗口侧 Scaffold），
        // 否则视频洞被路由底色填死、后方宿主窗透不出来。
        //
        // 悬浮球场景也要在全屏路由里重新登记：窗口侧那份所在的本页路由此刻被压在
        // 下面、不是当前路由，宿主只认当前路由上的场景，不重挂就退回「其它页面」
        // 的按钮。
        //
        // 全屏路由同样是**窗口全屏的合法宿主**（[WindowFullscreenHost]）：它压在本页
        // 路由之上，本页那份登记此刻不是 current。全屏路由自己不登记，注册表里就
        // 没有一个可见宿主——这期间任何一个宿主卸载（典型：剧集列表换集时被
        // removeRoute 摘掉的旧集页，它要等新页入场过渡结束才真正 dispose，而新页
        // 往往已经压上了自己的全屏路由）都会在帧末判「无宿主」并
        // [exitWindowFullscreenIfActive]，把用户正在看的全屏退掉（BUG-2913）。
        // 这份 widget 登记负责「离场时归还」；「push 即可见」由路由级登记保证。
        //
        // BUG-3449：「返回上一级」经 `Navigator.maybePop` 到达时（焦点不在本页子树里的
        // Esc、手柄 B / 鼠标侧键兜底、media_kit 自带的退全屏），栈顶是本路由、视频页
        // 的 [PopScope] 轮不到——必须在这里接上同一份逐级退出层级表，否则全屏下先退
        // 全屏、剧集轨 / 字幕列表 / 侧栏原样留着。接管层是下面的
        // [VideoFullscreenBackScope]（PopScope 在路由里的位置不影响拦截）。
        pageBuilder: (_, __, ___) => WindowFullscreenHost(
          child: _wrapVideoGamepadControls(
            _buildVideoFloatingBallScene(
              playerController,
              // BUG-3685：全屏期间查词浮层跟随的是本路由（[lookupOwnerRoute]），探针
              // 订阅它的栈顶状态，反馈 / 设置等页面压上来时刷新根 Overlay 浮层。
              child: LookupOwnerRouteProbe(
                onChanged: _onLookupOwnerRouteChanged,
                child: VideoFullscreenBackScope(
                  dismissTopLayer: () =>
                      _dismissTopForegroundLayer() ||
                      _discSessionShowBarOnBack(),
                  exitFullscreen: _exitVideoFullscreenOnBack,
                  child: Material(
                    child: FushiAppUiScaleNeutralizer(
                      child: MaterialVideoControlsTheme(
                        normal:
                            mobileTheme?.normal ??
                            kDefaultMaterialVideoControlsThemeData,
                        fullscreen:
                            mobileTheme?.fullscreen ??
                            kDefaultMaterialVideoControlsThemeDataFullscreen,
                        child: MaterialDesktopVideoControlsTheme(
                          normal:
                              desktopTheme?.normal ??
                              kDefaultMaterialDesktopVideoControlsThemeData,
                          fullscreen:
                              desktopTheme?.fullscreen ??
                              kDefaultMaterialDesktopVideoControlsThemeDataFullscreen,
                          child: VideoStateInheritedWidget(
                            state: stateValue,
                            contextNotifier: contextNotifierValue,
                            videoViewParametersNotifier:
                                videoViewParametersNotifierValue,
                            disposeNotifiers: false,
                            child: FullscreenInheritedWidget(
                              parent: stateValue,
                              child: VideoStateInheritedWidget(
                                state: stateValue,
                                contextNotifier: contextNotifierValue,
                                videoViewParametersNotifier:
                                    videoViewParametersNotifierValue,
                                disposeNotifiers: false,
                                child: ValueListenableBuilder<VideoViewParameters>(
                                  valueListenable:
                                      videoViewParametersNotifierValue,
                                  builder: (BuildContext _, VideoViewParameters params, __) {
                                    final Widget fullscreenVideo = Video(
                                      controller: controllerValue,
                                      width: null,
                                      height: null,
                                      // 全屏 fit 跟随窗口同一 [_videoFitMode] 偏好（TODO-152 子B），
                                      // 不再用 notifier 默认 `params.fit`（contain）——保证用户选的
                                      // 画面比例在窗口与全屏一致。其余 params 字段（fill/alignment
                                      // /aspectRatio 等）照旧走 notifier。
                                      fit: videoFitModeToBoxFit(_videoFitMode),
                                      fill: params.fill,
                                      alignment: params.alignment,
                                      aspectRatio: params.aspectRatio,
                                      filterQuality: params.filterQuality,
                                      controls: params.controls,
                                      wakelock: false,
                                      // BUG-2544：与窗口侧同一策略——生命周期暂停/续播由本页
                                      // 接管，media_kit 自带的那套整个关掉（理由与「为什么不是
                                      // 只把 resume 打开」见 [_buildVideoBody] 里同名参数处的
                                      // 长注释）。这里**必须显式写**：本路由是自建的、逐字段从
                                      // `params` 转发，而 [VideoViewParameters] 压根不带这两个
                                      // 字段（media_kit 自己的全屏走
                                      // `controls/methods/fullscreen.dart` 从 widget 上直取），
                                      // 不写就会退回「后台暂停、回来不续」的构造器默认值，
                                      // 全屏态下重新长出同一个 bug。
                                      pauseUponEnteringBackgroundMode: false,
                                      // 全屏路由也显式禁用内置 SubtitleView（TODO-080/092，
                                      // BUG-190）。虽然与窗口侧共享同一
                                      // videoViewParametersNotifier（窗口侧已设 visible:false 会
                                      // 传播过来），但这里不依赖隐式传播，直接覆盖成 visible:false
                                      // 消除「全屏路由快照时窗口侧 didUpdate 尚未把配置写进
                                      // notifier」的时机竞态——字幕在全屏也只由可点 overlay 承载。
                                      subtitleViewConfiguration:
                                          const SubtitleViewConfiguration(
                                            visible: false,
                                          ),
                                      focusNode: params.focusNode,
                                      onEnterFullscreen: enterNativeFullscreen,
                                      onExitFullscreen: exitNativeFullscreen,
                                    );
                                    // 字幕跳转列表「真 push-aside」（TODO-121）：全屏路由自建的
                                    // Video 同样包进 Row[Expanded(Video), 面板列]，面板可见时全屏
                                    // 画面真挤窄、不被遮（与窗口侧 [_buildVideoBody] 同一 helper）。
                                    //
                                    // 音量/亮度 HUD 与 mpv 式 OSD 不在这里重挂：全屏 Video 设
                                    // `controls: params.controls`（共享窗口侧同一 controls builder
                                    // [_buildVideoControls]），其内 [_buildVideoControlsInner] 已
                                    // 无门控挂载 [_buildLevelHudOverlay] / [_buildOsdOverlay]，且
                                    // [VideoControlsFocusGate] 只在窗口侧（`!inFullscreenRoute`）
                                    // 卸载 controls、全屏侧返回 child 照常渲染。故全屏 HUD 由共享
                                    // controls 提供，勿在此重复挂一层（TODO-563 复核：重挂会双叠）。
                                    if (playerController == null) {
                                      return fullscreenVideo;
                                    }
                                    return _videoWithSubtitlePanel(
                                      playerController,
                                      // macOS Retina：全屏是「片源被放得最大」的场景，按物理
                                      // 像素渲染的收益也最大（与窗口侧 [_buildVideoBody] 同一
                                      // 组件、同一 fit 偏好）。非 macOS 恒透传。
                                      VideoBackingRenderSize(
                                        controller: controllerValue,
                                        videoSize: videoNativeSizeOf(
                                          playerController.videoWidth,
                                          playerController.videoHeight,
                                        ),
                                        fit: videoFitModeToBoxFit(
                                          _videoFitMode,
                                        ),
                                        child: fullscreenVideo,
                                      ),
                                      // 窗口侧仍挂着、画面 GlobalKey 归它；这里不带。
                                      surfaceKey: null,
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
      );
      // BUG-2043：全屏路由真的建出来了，接管来的原生全屏所有权就此移交给它——退出由
      // 路由 pop 收口（media_kit PopScope → [_exitVideoNativeFullscreen]）。翻假点必须
      // 在本方法开头两道提前 return 之后，才不会出现「所有权已放手、路由却没压上」。
      _ownsHandedOverNativeFullscreen = false;
      _videoFullscreenRoute = fullscreenRoute;
      // 全屏路由关闭的唯一汇聚点：Esc / F / 全屏按钮 / 双击 / 系统返回全部
      // 经由路由 future 完成，无论哪条退出路径都在这里复位 + 归还焦点。
      Navigator.of(
        context,
        rootNavigator: true,
      ).push<void>(fullscreenRoute).whenComplete(_onVideoFullscreenRouteClosed);
      // The companion's claim follows the route the video is shown in.
      _companionHook.setFullscreenRoute(fullscreenRoute);
      await enterNativeFullscreen();
    } finally {
      _videoFullscreenTransitioning = false;
      // post-frame：等全屏路由 build 完、共享节点被全屏侧 Focus attach+reparent 之后
      // 再 requestFocus。同步调用可能跑在路由 build 之前——随后的 reparent 会把
      // primary focus 丢给全屏路由的 ModalScope，进全屏后快捷键直接死掉（实测见
      // video_fullscreen_focus_gate_test.dart 的机制复现）。
      if (mounted) {
        _focusOwnership.reclaimAfterFrame(FocusReclaimCause.surfaceRemounted);
      }
    }
  }

  /// 全屏路由从栈上消失后：复位 [_videoFullscreenActive] 让窗口侧 controls 重挂
  /// （其 [Focus] 在 initState 重新 attach [_videoFocusNode]），并在重挂完成的
  /// 下一帧把键盘焦点收回视频。这是所有退全屏路径共用的收口，替代在每个退出
  /// 入口各补一次 refocus。
  void _onVideoFullscreenRouteClosed() {
    _videoFullscreenRoute = null;
    _companionHook.setFullscreenRoute(null);
    if (!mounted) return;
    _rebuild(() => _videoFullscreenActive = false);
    _focusOwnership.reclaimAfterFrame(FocusReclaimCause.surfaceRemounted);
  }

  Future<void> _exitVideoFullscreen(BuildContext context) async {
    if (_videoFullscreenTransitioning || !isFullscreen(context)) return;
    if (!context.mounted) return;
    final NavigatorState navigator = Navigator.of(context);
    final VideoState parent = FullscreenInheritedWidget.of(context).parent;
    _videoFullscreenTransitioning = true;
    try {
      // BUG-3449：显式退全屏（F 键 / 全屏按钮 / 外部导航收尾 / 逐级退出的最后一级）
      // 直接 pop 全屏路由。全屏路由里的 [VideoFullscreenBackScope] 恒 `canPop: false`
      // 拦下 `maybePop` 去走层级表——那是「返回上一级」的语义；这里若仍 maybePop，
      // F 键在剧集轨开着时会被吃成「关剧集轨」。全屏路由不是栈顶（上面压着对话框）
      // 时保持原 maybePop 行为，由栈顶路由自己决定。
      if (_videoFullscreenRoute?.isCurrent ?? false) {
        navigator.pop();
      } else {
        await navigator.maybePop();
      }
      // BUG-1945: pop 后 controls element 可能仍 mounted、却已 deactivated；这里只能
      // 使用 pop 前捕获的稳定引用，不能再从旧 context 查祖先。
      if (parent.mounted) {
        parent.refreshView();
      }
    } finally {
      _videoFullscreenTransitioning = false;
      // 焦点归还由 [_onVideoFullscreenRouteClosed]（路由 future 收口）负责：
      // 此刻窗口侧 controls 可能尚未重挂，节点仍是孤儿，这里 refocus 只是兜底。
      _focusOwnership.reclaim(FocusReclaimCause.surfaceRemounted);
    }
  }

  /// 全屏路由收到「返回上一级」且已没有前台层可关时退出全屏（BUG-3449）。
  ///
  /// 优先走 [_exitVideoFullscreen]（过渡互斥 + refreshView，与键盘通道最后一级同一
  /// 执行体）；全屏 controls 尚未挂上 / 已卸载拿不到 context 时，直接 pop 本路由——
  /// 真 pop 会照常触发 media_kit 的退原生全屏与 [_onVideoFullscreenRouteClosed]。
  void _exitVideoFullscreenOnBack() {
    // 原盘会话的全屏是会话自己进的：控制栏开着再按返回 = 退出整个原盘会话（退全屏
    // 并回详情页），不是只退全屏留在菜单页。
    if (_discSessionSurfaceActive) {
      unawaited(_exitDiscSession());
      return;
    }
    final BuildContext? controlsContext = _videoControlsContext;
    if (controlsContext != null &&
        controlsContext.mounted &&
        isFullscreen(controlsContext)) {
      unawaited(_exitVideoFullscreen(controlsContext));
      return;
    }
    final PageRoute<void>? route = _videoFullscreenRoute;
    if (route != null && route.isCurrent) route.navigator?.pop();
  }

  @writesSyncKernelTable
  Widget _buildFullscreenButton({required bool desktop}) {
    // BUG-221: 移动端不提供全屏按钮。移动端视频沉浸（[_applyVideoOrientationLock] +
    // [_applyVideoImmersiveMode]），画面已占满，「全屏」无额外语义；进 media_kit 全屏路由
    // 反而引入「退全屏弹回竖屏 + 两段式返回」（全屏路由吞第一次返回）。移动端永不进全屏，
    // 故隐藏入口（与双击不再全屏、[_toggleVideoFullscreen] 移动端 no-op 一致）。
    if (isMobilePlatform) return const SizedBox.shrink();
    return Builder(
      builder: (BuildContext buttonContext) {
        return _chromeIconButton(
          icon: isFullscreen(buttonContext) || _webWindowFullscreen
              ? Icons.fullscreen_exit
              : Icons.fullscreen,
          desktop: desktop,
          onPressed: () => unawaited(_toggleVideoFullscreen(buttonContext)),
        );
      },
    );
  }

  /// BUG-221: media_kit 全屏「进入」回调，**替换** media_kit 默认
  /// [defaultEnterNativeFullscreen]。窗口侧与自建全屏路由的 [Video] 都传这个，
  /// 经由 media_kit 的 `state.widget.onEnterFullscreen` 链路生效。
  ///
  /// 移动端：语义与 [_applyVideoOrientationLock] + [_applyVideoImmersiveMode] 一致——
  /// 方向集取当前方向策略（[videoDeviceOrientationsFor]）+ 沉浸隐栏，**永不
  /// `setPreferredOrientations([])`**（病根是 media_kit 默认退全屏时放开全部方向把设备
  /// 弹回竖屏）。
  ///
  /// 桌面：**保留** media_kit 默认 [defaultEnterNativeFullscreen]，它经 MethodChannel
  /// `Utils.EnterNativeFullscreen` 把 OS 窗口切真原生全屏（覆盖任务栏）。桌面分支不碰
  /// 设备方向，无竖屏问题；之前若在桌面 no-op 会悄悄砍掉桌面「全屏 = OS 窗口真全屏」
  /// （改动前窗口侧 Video 未传回调、落 media_kit 默认 = 桌面真全屏），属本修复范围外的
  /// 桌面回归，故桌面转调默认回调原样保留。
  Future<void> _enterVideoNativeFullscreen() async {
    if (!isMobilePlatform) {
      if (Platform.isWindows) {
        // Hide the app frame before the native transition so no title-bar
        // frame remains above the fullscreen surface.
        FushiDesktopTitleBar.setContentFullscreen(owner: this, enabled: true);
        // BUG-1933：Windows 不再走 media_kit 的 `Utils.EnterNativeFullscreen`
        // ——它与 window_manager 同技法（剥 WS_CAPTION|WS_THICKFRAME），DWM
        // 重建窗口 visual 时 Flutter 子窗图层缺席一帧，露出表面色（浅色主题
        // =白帧）。改走 runner 自有保边框全屏（WindowCaptionChannel，吞平台
        // 异常故无需回滚 chrome 的 try/catch）。macOS / Linux 保留 media_kit
        // 默认回调不变。
        await WindowCaptionChannel.setFullscreen(true);
        return;
      }
      // 原盘会话在 macOS 上用应用自有的无边框全屏：系统原生全屏会把 Esc 归系统，
      // 会话的「Esc 呼出控制栏 / 再按退出」就失效了。
      if (Platform.isMacOS && widget.openBlurayMenu) {
        if (await WindowCaptionChannel.setBorderlessFullscreen(true)) {
          _macBorderlessFullscreen = true;
          return;
        }
        ErrorLogService.instance.logDiagnostic(
          'VideoDiscSession.macFullscreen',
          'borderless fullscreen refused by the runner; using native fullscreen',
        );
      }
      await defaultEnterNativeFullscreen();
      return;
    }
    if (!VideoDisplayClaim.owns(this)) return;
    await _applyVideoImmersiveMode();
    if (!VideoDisplayClaim.owns(this)) return;
    // 方向集与进页同一出口（拍板台 P9AS-fvjJh 起不再写死横屏，但仍永不空列表）。
    await SystemChrome.setPreferredOrientations(
      videoDeviceOrientationsFor(_videoOrientationLock),
    );
  }

  /// BUG-221: media_kit 全屏「退出」回调，**替换** media_kit 默认
  /// [defaultExitNativeFullscreen]。
  ///
  /// 移动端：media_kit 默认退全屏时调 `setPreferredOrientations([])` 放开全部方向
  /// （含竖屏/倒置），让设备转回竖屏。本回调退全屏时**仍按当前方向策略锁**（视频页是方向
  /// 唯一拥有者，[videoDeviceOrientationsFor]），系统栏保持沉浸隐藏（与窗口态一致，
  /// 不在退全屏瞬间闪回系统栏）。真正放开方向交给退页时的 [_restoreOrientationOnExit]。
  ///
  /// 桌面：**保留** media_kit 默认 [defaultExitNativeFullscreen]（MethodChannel
  /// `Utils.ExitNativeFullscreen` 把 OS 窗口还原回非全屏），与进入回调对称。桌面分支不碰
  /// 设备方向，无竖屏问题。
  Future<void> _exitVideoNativeFullscreen() async {
    if (!isMobilePlatform) {
      if (Platform.isWindows) {
        // BUG-1933：与进入回调对称，Windows 走 runner 自有全屏退出。await 返回
        // 时 runner 已同步还原窗口矩形，再亮出 app frame——早亮会在退出过程上
        // 闪一下标题栏。
        await WindowCaptionChannel.setFullscreen(false);
        FushiDesktopTitleBar.setContentFullscreen(owner: this, enabled: false);
        return;
      }
      if (_macBorderlessFullscreen) {
        // 与进入对称：还原无边框全屏之前的 styleMask / frame（含「缩放」后的尺寸）。
        _macBorderlessFullscreen = false;
        await WindowCaptionChannel.setBorderlessFullscreen(false);
        FushiDesktopTitleBar.reassertMacTrafficLights();
        return;
      }
      await defaultExitNativeFullscreen();
      // BUG-973: AppKit 的 `toggleFullScreen` 退出原生全屏会重建标题栏视图、可能把
      // `standardWindowButton.isHidden` 复位 → 交通灯在窗口化播放态重新遮住左上角控件。
      // 退全屏后重新断言隐藏（与 initState 的隐藏一致）。仅 macOS 有交通灯；
      // Windows / Linux 桌面 no-op。
      FushiDesktopTitleBar.reassertMacTrafficLights();
      return;
    }
    if (!VideoDisplayClaim.owns(this)) return;
    await _applyVideoImmersiveMode();
    if (!VideoDisplayClaim.owns(this)) return;
    // 方向集与进页同一出口（拍板台 P9AS-fvjJh 起不再写死横屏，但仍永不空列表）。
    await SystemChrome.setPreferredOrientations(
      videoDeviceOrientationsFor(_videoOrientationLock),
    );
  }
}
