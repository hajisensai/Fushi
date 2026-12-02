// GENERATED-NOTE: extracted from video_fushi_page.dart (TODO-590 batch11).
part of '../video_fushi_page.dart';

/// media_kit controls-theme domain methods extracted via part-of (TODO-590
/// batch11); shared private scope. Behaviour-preserving: every body is moved
/// character-for-character. None of these methods call `State.setState` — both
/// theme builders are pure assemblers of `Material*VideoControlsThemeData`, so
/// there is no `setState→_rebuild` normalisation here.
///
/// Two `static const` host fields read by these builders are fully qualified
/// through `_VideoFushiPageState.` — an extension cannot resolve a host
/// class's `static` member by bare name: [_VideoFushiPageState._videoBottomChromeBaseline]
/// (mobile bottom-chrome baseline) and
/// [_VideoFushiPageState._videoVerticalGestureSensitivity] (mobile vertical
/// gesture sensitivity). Every other symbol the builders touch is an instance
/// getter/field/method (`_videoControlsTransitionDuration`,
/// `_videoButtonBarHeight`, `_videoControlIconSize`, `_videoSeekBar*`,
/// `_mediaKitControlsVisible`, `_brightness`, `_enterBrightness`,
/// `_onMediaKitVolumeChanged`, `_onMediaKitBrightnessChanged`,
/// `_topBarSlotGroup`, `_topBarTitle`,
/// `_centeredBottomControlBar`, `_videoBottomSystemInset`, `_videoTopBarMargin`)
/// and stays bare,
/// resolved through the shared private scope.
///
/// Covers the desktop ([_desktopControlsTheme]) and mobile
/// ([_mobileControlsTheme]) `media_kit` controls themes; the
/// [VideoControlsThemePair] wiring, the per-kind builders, the slot/chip
/// renderers and every collaborator above stay in the main shell.
extension _VideoControlsTheme on _VideoFushiPageState {
  MaterialDesktopVideoControlsThemeData _desktopControlsTheme(
    VideoPlayerController controller,
    VideoControlLayout layout,
  ) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    // Apple 分支只覆盖少数外观字段；MD3 分支一律回填 fork 构造器默认值（[fork]），
    // 与「不传」逐像素等价。
    final bool apple = _appleChrome;
    const MaterialDesktopVideoControlsThemeData fork =
        MaterialDesktopVideoControlsThemeData();
    return MaterialDesktopVideoControlsThemeData(
      // 无操作 2 秒后控制条自动隐藏（TODO-056，media_kit 默认 3 秒偏长）。
      controlsHoverDuration: const Duration(seconds: 2),
      // M3E 浮动工具栏：顶栏胶囊离播放区上沿留一点呼吸（左右沿用 fork 默认 16）。
      // 桌面自绘顶栏在播放页悬停才浮出、画面铺满整窗：胶囊再让出它的高度，
      // 浮出的窗口按钮不压住顶栏（用户 2026-10-30）。
      topButtonBarMargin:
          (apple
                  ? fork.topButtonBarMargin
                  : const EdgeInsets.fromLTRB(16, 8, 16, 0))
              .copyWith(
                top:
                    (apple ? fork.topButtonBarMargin.top : 8) +
                    FushiDesktopTitleBar.immersiveCaptionInset,
              ),
      // 中途缓冲圈带网络流读取速度（本地文件与 fork 默认外观一致）。
      bufferingIndicatorBuilder: (_) => VideoBufferingIndicator(
        readSpeed: _networkReadSpeedOf(controller),
        visible: controller.bufferingIndicatorVisible,
      ),
      // 控制条淡入淡出时长（TODO-435）：与侧边锁按钮 / 浮动 rail 读同一真相源
      // [_videoControlsTransitionDuration]，让三者同速淡入淡出（值等于 media_kit
      // 桌面默认 150ms，显式写出后改一处全部跟随）。
      controlsTransitionDuration: _videoControlsTransitionDuration,
      // Apple：控制条里有液态玻璃（顶栏玻璃钮 / 胶囊），整层 Opacity 会让玻璃采不到
      // 画面、淡出时剩灰色空胶囊（用户 2026-11-24「视频也是，会闪」）。显隐交给
      // [fushiChromeFade]：玻璃走着色器 visibility，非玻璃控件各自
      // [FushiGlassPresenceFade]。MD3 传 null = fork 原样的整层 Opacity。
      controlsFadeBuilder: apple ? fushiChromeFade : null,
      // TODO-364：media_kit 控制条把它**真实**的 `visible` 推进这个 notifier，字幕避让
      // 唯一消费它（见 [_mediaKitControlsVisible] / [_applyControlsVisibilityFromMediaKit]），
      // 不再另建镜像 + 第二个 Timer（旧实现两套计时相位反 = 本 BUG 根因）。
      visibilityNotifier: _mediaKitControlsVisible,
      // BUG-2453：控制条唤醒走显式信号（fork 侧收到即调自己的 onHover：唤起 +
      // 重排隐藏 Timer），取代旧的「往视频区中心派合成 hover」——那会在 Flutter
      // MouseTracker 留下一条永不注销的假鼠标设备，退出播放器后一直悬停在库页中心卡上。
      wakeSignal: _restartHideTimerSignal,
      holdVisible: _controlsHeld,
      // TODO-565：进度条（seek bar）经 media_kit 内部 player.seek 绕过 controller 的
      // seekMs 统一清除点，用户开始拖动时清掉「主动跳转目标」快照——否则点字幕行后
      // 的在途 seek 宽限窗口内拖进度条到更早句，会被误 snap 回旧目标句。fork 的 seek
      // bar 把内部 onSeekStart 与本回调合并调用（third_party/media_kit_video）。
      // 「跳转回退」：进度条按下记出发点，落点经 notifyExternalSeek 旁听判定
      // （jump_history.part.dart）。
      onSeekStart: () {
        controller.clearSeekTargetSnap();
        _onSeekBarJumpStart(controller);
      },
      // BUG-796 后续：进度条拖动/点击落点经 media_kit 内部 player.seek 绕过 controller.seekMs
      // 的「权威同步 + 在途抑制」——暂停态拖到无字幕段旧字幕不消失（同 ±秒键根因）。fork 在
      // onSeekEnd 透出落点 target，页面补调 notifyExternalSeek 应用同款保护（不重复 seek）。
      onSeekEnd: (Duration target) =>
          controller.notifyExternalSeek(target.inMilliseconds),
      // BUG-2731 后续（同移动 theme）：进度条落点那次 player.seek 的 Future。
      onSeekDispatched: controller.noteExternalSeekDispatched,
      // 网页档（站点视频）拖进度条只挪滑块、松手 seek 一次：每次指针移动都是一次页面往返，
      // 长距离拖动会把几十次大跨度 seek 灌进 Netflix 播放器直到卡死（远跳卡住）。
      seekOnDrag: !controller.isWebBackend,
      // TODO-669：进度条 hover 缩略图预览。seek bar hover 时 fork 把 hover 比例
      // （轨道内宽权威值）回调给 [_onSeekBarHover]，桌面转发到取帧调度器、移动端不接
      // （触屏无 hover，故仅桌面 theme 接线）。null 时 fork 零行为变化。
      onHoverPosition: _onSeekBarHover,
      // 控制条隐藏时一并隐藏鼠标光标（默认 false 会让光标常驻，BUG-106）。
      // BUG-391「管 1」（源头层，机理最硬）：字幕跳转列表侧栏开启时禁用本隐藏。机制——
      // fork material_desktop.dart:746-750 的控制条 MouseRegion 在 `mount=false`（控制条隐藏）
      // 时取 `cursor:none` 分支、否则 `basic`（走 MouseTracker，几何只覆盖视频列 Expanded）；
      // hideMouseOnControlsRemoval 翻 false 后，列表开态视频列 controls MouseRegion 恒走 basic
      // 分支、视频列光标从未隐藏 → 鼠标跨进侧栏前那次 none→basic 转换根本不存在 → 从源头消除
      // #84039 竞态来源（不是缩小窗口）。**这是框架层 MouseRegion，不是 native SetCursor**。
      // r5：选集列表 [_episodeListVisible] 与字幕列表同为 push-aside 侧栏（[_videoWithSubtitlePanel]
      // 的 Row 兄弟列），机理完全相同 → 必须一并排除，否则切到选集列表时视频列 controls MouseRegion
      // 仍走 cursor:none 分支、跨列 none→basic 竞态复现（此前只排除字幕列表 = 选集列表光标照样隐藏）。
      // BUG-1798：**查词浮层**（[_lookupOverlayActive]）同样必须排除，且这是本条最要紧的一项。
      // 它与两个 push-aside 侧栏的机理不同但结论相同：浮层是盖在视频列**正上方**的根 Overlay，
      // 用户此刻全部注意力和指针操作都在弹窗里（点词、点发音、拖 resize 把手、滚正文），而控制条
      // 照常 2s 自动淡出 → fork 的控制条 MouseRegion（`mount=false` 分支）把整条视频列判成
      // `cursor:none`，鼠标悬在弹窗上时 OS 光标直接消失（查词浮层子树除右下角 resize 把手外不声明
      // 任何 cursor，解析必然下穿到这层）。Fushi 侧 [_buildCursorOverlay] 那层 `none` 已由
      // [_hasVideoOverlay] 纳入 [_lookupOverlayActive] 修掉，但**两层是独立的**：只修一层，另一层
      // 照样把光标吃掉，必须同时排除才有效。
      // ⚠️ 防哑火：本值依赖 [_subtitleListVisible] / [_episodeListVisible] / [_lookupOverlayActive]，
      // 但构造本 theme 的 builder（layout.part.dart :_buildVideoControlsInner）必须同时监听这三个
      // notifier、否则其翻转时 theme 不重建 = 改了值也白改（见 layout.part.dart 的
      // ListenableBuilder.merge）。仅桌面 theme，移动端不动。
      hideMouseOnControlsRemoval:
          !(_subtitleListVisible.value ||
              _liveChatVisible.value ||
              _episodeListVisible.value ||
              _lookupOverlayActive.value),
      // 单击画面 = 播放/暂停（media_kit 桌面默认 false，故此前点画面毫无反应，
      // BUG-130）。字幕字符点击在更上层 [VideoSubtitleOverlay] 的 opaque GestureDetector
      // 独立处理、不会冒泡到这里，故启用后点字幕仍是查词、点空白区才暂停，不冲突。
      // 用户设置 [_asbConfig.tapTogglesPlayback] 可关掉（默认开 = 旧行为）：关掉后单击
      // 只唤醒/收起控制条，不改播放态。theme 在 [_setAsbConfig] 的 setState 后重建，
      // 改完立即生效。
      playAndPauseOnTap: _asbConfig.tapTogglesPlayback,
      // Windows 触屏（Surface 等）：手指不会 hover，桌面控制条原本只能靠鼠标悬停唤出，
      // 单击又被上面的 playAndPauseOnTap 吃成暂停——触屏用户只能双击进全屏「顺带」看到
      // 控制条。按指针类型分流：touch / stylus 单击走移动端口径（切换控制条显隐、
      // 底栏带内点按只续命、自动隐藏计时照常），鼠标单击行为不变。双击左 / 右区快退 /
      // 快进与中带双击由页面外层 Listener（[_handleVideoPointerUp]）处理，本就不分指针
      // 类型；这里让单击不再改播放态，双击 seek 才不会顺带暂停又恢复。
      touchTapTogglesControls: true,
      // 触屏滑动手势（用户 2026-10-05 拍板，Surface）：与移动控制条同一套口径——横滑
      // seek 同一 resolver（[_resolveTouchSeekDelta]）、同一相对基准快照、同一居中
      // HUD（[_buildSeekIndicator]）；右半竖滑调音量同一回调 / HUD 与用户开关；左半
      // 竖滑调亮度只在 [ScreenBrightnessController.canControl] 为真时开（桌面恒为假
      // ——Windows / macOS 无窗口级背光 API，诚实降级为只有音量，不做画面暗化层冒充
      // 亮度）。fork 侧只认 touch / stylus 指针（[TouchSwipeGestureLayer]），鼠标拖动
      // 一律不进这些识别器；手势层在控制条下方、起点落在按钮 / 进度条上时让给控件。
      touchSeekGesture: true,
      horizontalSeekResolver: _resolveTouchSeekDelta,
      relativeSeekBasePosition: () => Duration(
        milliseconds: controller.captureRelativeSeekBaseMs()?.sinkMs ?? 0,
      ),
      seekIndicatorBuilder: (BuildContext context, Duration delta) =>
          _buildSeekIndicator(controller, delta),
      touchVolumeGesture: _asbConfig.volumeSwipeGesture,
      onVolumeChanged: _onMediaKitVolumeChanged,
      currentVolume: () =>
          (controller.volume / controller.maxVolume).clamp(0.0, 1.0).toDouble(),
      touchBrightnessGesture:
          _brightness.canControl && _asbConfig.brightnessSwipeGesture,
      onBrightnessChanged: _onMediaKitBrightnessChanged,
      currentBrightness: () => _enterBrightness ?? 0.5,
      verticalGestureSensitivity:
          _VideoFushiPageState._videoVerticalGestureSensitivity,
      toggleFullscreenOnDoublePress: false,
      // 播放器 chrome 前景固定亮色（UI 巡检 PR-4 P1）：控制条压在 fork 固定深色
      // scrim（material_desktop.dart 0x61000000）上，表面固定深色 OSD 体系不随
      // colorScheme——此前 cs.primary 在浅色 / eink 主题下是深色，黑压黑不可读。
      // [_videoChromeAccent] 恒取亮 tone primary，深色主题取值与旧实现一致。
      seekBarPositionColor: _videoChromeAccent(cs),
      seekBarThumbColor: _videoChromeAccent(cs),
      buttonBarButtonColor: _videoChromeButtonForeground(cs),
      // Apple（iOS / macOS 26，见 video_apple_chrome.dart）：fork 的 38% 黑渐变换成
      // 透明——很淡的顶 / 底暗化与底栏玻璃胶囊由 [VideoAppleChromeBackdrop] 在控制条
      // 下面画；进度条是 AVKit 的圆头细轨（4，悬停 / 拖动加粗到 10，无滑块），已播放
      // 白、缓冲浅白、未播灰；进度条与按钮行收进胶囊（左右内缩 + 整体抬离底边
      // [_floatingChromeBottomLift]）。MD3 分支全部取 fork 默认值，像素不变。
      // M3E 浮动工具栏（2026-10-05）：同样不要整屏暗化——控件是悬浮胶囊、自带底色，
      // 画面不被任何贴边实体栏或渐变遮挡；控件隐藏后就是纯画面。
      backdropColor: const Color(0x00000000),
      seekBarRadius: apple ? 999 : fork.seekBarRadius,
      seekBarHeight: apple ? _videoSeekBarTrackHeight : fork.seekBarHeight,
      seekBarHoverHeight: apple
          ? _VideoFushiPageState._videoAppleSeekBarActiveHeightBase *
                _videoUiScale
          : fork.seekBarHoverHeight,
      seekBarColor: apple ? const Color(0x40FFFFFF) : fork.seekBarColor,
      seekBarHoverColor: apple
          ? const Color(0x1FFFFFFF)
          : fork.seekBarHoverColor,
      seekBarBufferColor: apple
          ? const Color(0x66FFFFFF)
          : fork.seekBarBufferColor,
      seekBarThumbSize: apple ? 0 : fork.seekBarThumbSize,
      // 两套设计系统都内缩到浮动底栏里（Apple 玻璃胶囊 / M3E 轨道槽对齐胶囊外缘）。
      // Apple 桌面行内进度条：道宽由底部条排版给定，不再内缩。
      seekBarMargin: _appleInlineSeekLane
          ? EdgeInsets.zero
          : EdgeInsets.symmetric(horizontal: _videoSeekBarSideInset),
      // MD3 Expressive：进度条轨道交给宿主画（波浪已播段 / 竖条手柄 / 时间气泡 /
      // 字幕密度刻度，[VideoM3eSeekTrack]）；手势、seek 落点与上面的回调仍归 fork。
      seekBarTrackBuilder: apple
          ? null
          : (BuildContext _, VideoSeekBarVisual visual) =>
                _m3eSeekTrack(controller, visual),
      // Apple 桌面：单行玻璃条外缘离播放区左右 [kVideoAppleChromeEdgeInset]。
      bottomButtonBarMargin: apple
          ? EdgeInsets.fromLTRB(
              kVideoAppleChromeEdgeInset,
              0,
              kVideoAppleChromeEdgeInset,
              _floatingChromeBottomLift,
            )
          : EdgeInsets.fromLTRB(
              _videoM3eBottomBarSideInset,
              0,
              _videoM3eBottomBarSideInset,
              _floatingChromeBottomLift,
            ),
      // 控制条几何随密度档缩小（小窗 / 窄窗，见 video_controls_density.dart）。
      // 字幕避让的 reserve 乘的是同一个 [_controlsDensityScale]，两边同一口径。
      buttonBarHeight: _videoButtonBarHeight * _controlsDensityScale,
      buttonBarButtonSize: _videoControlIconSize * _controlsDensityScale,
      // BUG-1224：进度条触摸热区高与「骑按钮行上沿的下压量」显式传入（取值 = fork 原本
      // 的默认 36 / 16，桌面渲染逐像素不变）。目的是让**控制条实际布局**与**字幕避让计算**
      // 读同一份常量：此前避让只让出一个按钮行高，而热区上缘其实还高出 36−16=20px，字幕
      // 恰好压住那条带 → 点进度条上缘被字幕 glyph 命中层吸走成查词（seek 收不到指针）。
      seekBarContainerHeight:
          _VideoFushiPageState._videoDesktopSeekBarContainerHeight *
          _controlsDensityScale,
      seekBarBottomButtonBarOverlap:
          _VideoFushiPageState._videoDesktopSeekBarButtonBarOverlap *
          _controlsDensityScale,
      // mini 档（桌面小窗 / 被拖到 480 逻辑像素以下的窗口）收掉整条进度条：那点宽度
      // 里一条可拖的 seek bar 既难命中又把画面压没了，进度改由视频最下方那条细线
      // 承担（[VideoSlimProgressBar]，要拖进度请退出小窗）。fork 早有这个旋钮
      // （`displaySeekBar`，默认 true），本仓此前从未设过。
      // Apple 桌面：进度条在底部条行内（[_appleInlineSeekLaneContent] 自己挂
      // [MaterialDesktopSeekBar]），fork 不再单独画一条。
      displaySeekBar: _controlsDensity.showSeekBar && !_appleInlineSeekLane,
      // 方案 D（BUG-1864 同源缺口）：media_kit 这层**故意留空**，不再是视频快捷键的
      // 挂载点。它只包 `AdaptiveVideoControls` 子树，而字幕列表 / 剧集轨 / 侧栏是
      // `Video` 的**兄弟**——焦点一进面板（[PanelFocusScope] 会主动抢），整张表就够不
      // 着了：注册表声明的作用域是整页（[ShortcutScope.video]），挂载点却只在 controls
      // 子树，scope ≠ mount 就是那个根因。整表已上移到 [_wrapVideoGamepadControls] 的
      // `Focus.onKeyEvent`（[_handleVideoKeyboardShortcut]，press-time 解析）。
      //
      // 传空表而不是 null：fork 的实现是 `keyboardShortcuts ?? _defaultKeyboardShortcuts`
      // （`material_desktop.dart`），给 null 会把 media_kit 自己那套默认键装回来，
      // 与注册表打架。
      keyboardShortcuts: const <ShortcutActivator, VoidCallback>{},
      // 画面中央不挂任何键（shishamo 反馈「中间这个太挡视野」）：桌面底栏已有完全
      // 相同的 −Ns / 播放暂停 / +Ns，键盘（空格 / Enter / 方向键）走整页快捷键表，
      // 桌面触屏有单击切控制栏 + 双击暂停 / 快退快进。fork 默认值本就是空表，这里
      // 显式传空是为了让「桌面中央无键」成为一处可见的决定。缓冲指示不受影响。
      primaryButtonBar: _m3eCenterControlsBar(controller, desktop: true),
      // 视频内顶栏（替代被删的 Scaffold AppBar，BUG-102）：左右按钮和标题均从用户布局
      // slot 渲染；标题仍监听 _titleNotifier。
      topButtonBar: <Widget>[
        // 整条顶栏交给 [VideoTopBarSlots] 统一分宽（按钮按需优先、标题吃剩余），与底栏
        // 用单个 [Expanded] 承接 [_centeredBottomControlBar] 同一套路。不能再把三段
        // 直接摊成 fork 那条 Row 的 flex child——那会被 Flex 平分成 1/3，右上角按钮
        // 永远拿不到自己需要的宽。
        // mini 档整条顶栏收起：那点宽度放不下标题 + 一排按钮，「退出小窗」另由自绘
        // mini chrome 提供（[_buildMiniWindowTopChrome]）。
        // Apple（Cupertino，判据唯一 `isGlassDesign`）：方案 C 分层顶栏
        // （apple_chrome.part.dart）；M3E 原样走下面的槽位顶栏。
        if (apple)
          ..._appleTopButtonBar(controller, layout, desktop: true)
        else if (_controlsDensity.showTopBar)
          Expanded(
            // MD3 Expressive：显隐时顶栏上滑（叠在 fork 的淡入淡出上）。
            child: VideoM3eChromeSlide(
              enabled: !apple,
              visible: _mediaKitControlsVisible,
              hiddenOffset: Offset(0, -24 * _videoUiScale),
              child: VideoTopBarSlots(
                leftLead: _topBarSlotGroup(
                  VideoControlSlot.topLeft,
                  controller,
                  layout: layout,
                  desktop: true,
                  segment: VideoTopBarSegment.lead,
                ),
                leftTail: _topBarSlotGroup(
                  VideoControlSlot.topLeft,
                  controller,
                  layout: layout,
                  desktop: true,
                  segment: VideoTopBarSegment.tail,
                ),
                title: _topBarTitle(),
                titlePlacement: _topBarTitlePlacement(),
                rightLead: _topBarSlotGroup(
                  VideoControlSlot.topRight,
                  controller,
                  layout: layout,
                  desktop: true,
                  segment: VideoTopBarSegment.lead,
                ),
                rightTail: _topBarSlotGroup(
                  VideoControlSlot.topRight,
                  controller,
                  layout: layout,
                  desktop: true,
                  segment: VideoTopBarSegment.tail,
                ),
              ),
            ),
          ),
      ],
      bottomButtonBar: <Widget>[
        // 三区 Stack 布局把 play 钉在几何中心（BUG-257）：左时间 / 右尾部按钮 / 居中
        // seek 簇。±Ns 带可见标注（旧底栏只有 tooltip，用户看不懂图标）。media_kit 把
        // bottomButtonBar 放进 Row，用单个 [Expanded] 占满整宽承接三区布局。
        // 进度/时长文字吃「界面大小」（TODO-128）、5 键带 Tooltip（BUG-247）均在
        // [_centeredBottomControlBar] 内保留。
        // mini 档整行让位给本仓自绘的居中大三键（[_buildMiniWindowCenterControls]，
        // 即系统画中画那种观感）；系统画中画下连三键也不画（系统自带控件）。
        // Apple：方案 C 底栏（桌面单行条、进度条行内 / 触屏两枚胶囊），播放 / ±N
        // 在底栏首位，画面中央不放控件。M3E 原样。
        if (apple)
          ..._appleBottomButtonBar(controller, layout, desktop: true)
        else if (_controlsDensity.showBottomButtonBar)
          Expanded(
            // MD3 Expressive：显隐时底栏小胶囊 spring 下滑。
            child: VideoM3eChromeSlide(
              enabled: !apple,
              visible: _mediaKitControlsVisible,
              hiddenOffset: Offset(0, 24 * _videoUiScale),
              child: FushiGlassPresenceFade(
                child: _centeredBottomControlBar(controller, desktop: true),
              ),
            ),
          ),
      ],
    );
  }

  /// 触屏横滑 seek 的增量换算（移动控制条与桌面触屏共用，BUG-1485）：
  /// [VideoHorizontalSeekGesture]「拖过整屏 = 固定一段时长」，档位现读
  /// [_asbConfig.dragSeekSensitivity]，设置改完立即生效。
  Duration _resolveTouchSeekDelta({
    required double dragDx,
    required double surfaceWidth,
    required Duration duration,
    required Duration position,
  }) => VideoHorizontalSeekGesture.resolveDelta(
    dragDx: dragDx,
    surfaceWidth: surfaceWidth,
    duration: duration,
    position: position,
    sensitivity: _asbConfig.dragSeekSensitivity,
  );

  /// media_kit 移动控制主题（Android/iOS）：[AdaptiveVideoControls] 在移动端渲染
  /// [MaterialVideoControls]（读本主题），桌面端渲染 [MaterialDesktopVideoControls]
  /// （读 [MaterialDesktopVideoControlsTheme]），两套互斥，故两层主题都配置安全。
  ///
  /// 手机控制条：顶栏直接暴露截图、字幕、音轨、设置等常用入口，不再依赖右上角「⋮」
  /// 小目标；底栏窄屏时隐藏 10 秒跳转，宽屏/横屏/平板仍保留。
  MaterialVideoControlsThemeData _mobileControlsTheme(
    VideoPlayerController controller,
    VideoControlLayout layout,
  ) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    // 控制条密度缩放（小窗 / 窄窗按档缩小控件，见 video_controls_density.dart）。
    // 取成局部量只为让下面几条几何行留在一行内——字幕避让 reserve 乘的是同一个
    // [_controlsDensityScale]，两边永远同一口径。
    final double density = _controlsDensityScale;
    // 进度条 / 底部按钮条的底部留白（BUG-184）：基线 + 系统导航栏/手势栏 inset，
    // 让进度条回到「底部按钮条同一基线、抬离屏幕物理最底」的控制条惯例位置，而不是
    // 用 media_kit 构造器默认的 `bottom: 0` 贴在屏幕最下面。
    // Apple：底栏玻璃胶囊把整组控件再抬一点（[_floatingChromeBottomLift]，MD3 恒 0）。
    final double bottomChromeInset =
        _VideoFushiPageState._videoBottomChromeBaseline +
        _videoBottomSystemInset() +
        _floatingChromeBottomLift;
    // 同桌面 theme：Apple 分支只覆盖外观字段，MD3 回填 fork 构造器默认值。
    final bool apple = _appleChrome;
    const MaterialVideoControlsThemeData fork =
        MaterialVideoControlsThemeData();
    // 进度条抬到底部按钮条上方（TODO-156/BUG-217）：media_kit 把进度条与按钮条放同一
    // 个 bottomCenter Stack、都按 bottom 对齐，进度条 bottom 必须 = 按钮条底部基线 +
    // 按钮条高 + 间距，否则两者落同一基线重叠。保留 [bottomChromeInset]（BUG-184 抬离
    // 系统栏）作为按钮条基线，进度条偏移叠加其上。
    // 按钮条高与间距同样吃密度档缩放（小窗 / 窄窗），否则进度条会按未缩小的按钮条
    // 高度抬起、在缩小后的底栏上方凭空浮一截。
    // BUG-3062：与章节刻度 / 暗角 / 胶囊读同一个纯函数，不再各写一份加法。
    final double seekBarBottom = videoSeekBarContainerBottom(
      isDesktop: false,
      buttonBarHeight: _videoButtonBarHeight * density,
      seekBarButtonGap: _videoSeekBarButtonGap * density,
      floatingLift: _floatingChromeBottomLift,
      bottomChromeBaseline: _VideoFushiPageState._videoBottomChromeBaseline,
      bottomSystemInset: _videoBottomSystemInset(),
      desktopButtonBarOverlap: 0,
    );
    return MaterialVideoControlsThemeData(
      // 无操作 2 秒后控制条自动隐藏（TODO-056，media_kit 默认 3 秒偏长）。
      controlsHoverDuration: const Duration(seconds: 2),
      // 中途缓冲圈带网络流读取速度（本地文件与 fork 默认外观一致）。
      bufferingIndicatorBuilder: (_) => VideoBufferingIndicator(
        readSpeed: _networkReadSpeedOf(controller),
        visible: controller.bufferingIndicatorVisible,
      ),
      // 控制条淡入淡出时长（TODO-435）：与侧边锁按钮 / 浮动 rail 读同一真相源
      // [_videoControlsTransitionDuration]，让三者同速淡入淡出（值等于 media_kit
      // 移动默认 300ms，显式写出后改一处全部跟随）。
      controlsTransitionDuration: _videoControlsTransitionDuration,
      // Apple：控制条里有液态玻璃（顶栏玻璃钮 / 胶囊），整层 Opacity 会让玻璃采不到
      // 画面、淡出时剩灰色空胶囊（用户 2026-11-24「视频也是，会闪」）。显隐交给
      // [fushiChromeFade]：玻璃走着色器 visibility，非玻璃控件各自
      // [FushiGlassPresenceFade]。MD3 传 null = fork 原样的整层 Opacity。
      controlsFadeBuilder: apple ? fushiChromeFade : null,
      // TODO-364：移动控制条的真实 `visible`（含 onTap toggle）推进同一个 notifier，字幕避让
      // 唯一消费它，移动端不再用 Fushi 镜像独立 toggle（旧实现并发操作时方向反 = 本 BUG 根因）。
      visibilityNotifier: _mediaKitControlsVisible,
      // TODO-1059：把重启自动隐藏计时的信号接进 fork。fork 侧订阅它，在底部按钮栏
      // play / 快进 / 快退按下（经 [_pokeControlsVisible] → [_restartHideTimerSignal.poke]）
      // 时于控制条可见态续命隐藏 Timer，消除「按着按钮控制条却自动隐藏 → 手指落到画面
      // 误触」。仅移动 theme 需要（桌面走合成 hover 经 media_kit 自身 MouseRegion 续命）。
      restartHideTimerSignal: _restartHideTimerSignal,
      holdVisible: _controlsHeld,
      // TODO-565：进度条（seek bar）经 media_kit 内部 player.seek 绕过 controller 的
      // seekMs 统一清除点，用户开始拖动时清掉「主动跳转目标」快照——否则点字幕行后
      // 的在途 seek 宽限窗口内拖进度条到更早句，会被误 snap 回旧目标句。fork 的 seek
      // bar 把内部 onSeekStart 与本回调合并调用（third_party/media_kit_video）。
      // 「跳转回退」：进度条按下记出发点，落点经 notifyExternalSeek 旁听判定
      // （jump_history.part.dart）。
      onSeekStart: () {
        controller.clearSeekTargetSnap();
        _onSeekBarJumpStart(controller);
      },
      // BUG-796 后续（同桌面 theme）：进度条落点补调 notifyExternalSeek，暂停态拖到无字幕段
      // 旧字幕立即消失、不被滞后旧 position 拉回；不重复 seek（进度条内部已 seek）。
      onSeekEnd: (Duration target) =>
          controller.notifyExternalSeek(target.inMilliseconds),
      // BUG-2731 后续：横滑 / 双击快进快退是**相对** seek，基准取 controller 的
      // [VideoPlayerController.resumePositionMs]（有在途 seek 取其目标，否则取当前位置）。
      // 远端流上一次 seek 还在缓冲时 player 位置仍是旧值，按它算第二次滑动会把第一次
      // 的位移整个抹掉（录屏里 HUD 一直 ±0:00、只能反复小幅滑动）。
      // fork 在一次横滑开始时只取一次（快照），HUD 经 lastRelativeSeekBaseMs 读同一值。
      relativeSeekBasePosition: () => Duration(
        milliseconds: controller.captureRelativeSeekBaseMs()?.sinkMs ?? 0,
      ),
      // BUG-2731 后续：fork 把横滑 / 双击 / 进度条落点那次 player.seek 的 Future 交过来，
      // 等它完成才开始按「正常推进」判 seek 收场（seek 还在排队时旧内容照常推进）。
      onSeekDispatched: controller.noteExternalSeekDispatched,
      // 网页档（站点视频）拖进度条只挪滑块、松手 seek 一次：每次指针移动都是一次页面往返，
      // 长距离拖动会把几十次大跨度 seek 灌进 Netflix 播放器直到卡死（远跳卡住）。
      seekOnDrag: !controller.isWebBackend,
      // TODO-057: 启用 media_kit 移动控制条内建的「左半区竖滑调亮度 / 右半区竖滑
      // 调音量」手势，指示器由 Fushi 的左右百分比 HUD 接管。仅移动端有此控制条；桌面走
      // [_desktopControlsTheme]（鼠标无此手势；触屏经 touch* 字段复用同一套口径，屏幕亮度桌面不可控只开音量）。横滑 seek
      // 见下方 [seekGesture] + [horizontalSeekResolver]（TODO-916 症状①；换算已在
      // BUG-1485 改成「拖过整屏 = 固定一段时长」的 [VideoHorizontalSeekGesture]，与
      // 视频总时长**解耦**——这里原先写着「按时长比例换算」，那正是被换掉的旧公式，
      // 别照着它推断当前行为。居中 HUD 显目标绝对时间；与既有 seek 键 085/090 /
      // 双击全屏语义并存，竞技场先达成者胜）。
      // 单击暂停 / 字幕点击查词不受影响：media_kit 的竖直 drag 与 tap 同一手势 arena，
      // 纯点击时 drag 不启动。亮度回调经 [ScreenBrightnessController]（桌面 no-op）。
      // issue #1525：两侧手势各有用户开关（[_asbConfig.brightnessSwipeGesture] /
      // [_asbConfig.volumeSwipeGesture]，默认开 = 旧行为），关掉后改走系统亮度条 / 实体
      // 音量键，避免误触。fork 每个竖滑事件现读 theme，设置改完经 `_setAsbConfig` 的
      // setState 重建即时生效。
      volumeGesture: _asbConfig.volumeSwipeGesture,
      volumeIndicatorBuilder: (BuildContext _, double __) =>
          const SizedBox.shrink(),
      brightnessGesture:
          _brightness.canControl && _asbConfig.brightnessSwipeGesture,
      brightnessIndicatorBuilder: (BuildContext _, double __) =>
          const SizedBox.shrink(),
      // 竖滑灵敏度降到约 1/3（TODO-172/BUG-230）：media_kit 默认 100 太敏感，轻划即
      // 拉满亮度/音量。值越大越不敏感（见 [_videoVerticalGestureSensitivity]）。
      verticalGestureSensitivity:
          _VideoFushiPageState._videoVerticalGestureSensitivity,
      // TODO-916 症状①：启用 fork 的横滑 seek（third_party/media_kit_video 的
      // MaterialVideoControls.onHorizontalDragUpdate/End）：拖动中算目标、松手
      // player.seek，拖回原点（增量 0）自动取消。仅移动端 theme 启用；桌面
      // [_desktopControlsTheme] 不含此字段（鼠标拖进度条 + 键盘 seek 键，诚实降级）。
      seekGesture: true,
      // BUG-1485：把像素→时间的换算从 fork 内建公式换成 Fushi 侧纯函数。fork 默认
      // `seconds = dragDx * duration / 1000` 让**每像素跨越的时间与总时长成正比**，
      // 2 小时的片子每像素 7.2 秒、拖满屏宽 = 48 分钟，用户「一拽就起飞」的根因。
      // [VideoHorizontalSeekGesture] 改成「拖过整屏 = 固定一段时长」（与总时长解耦）
      // + 超长/超短片钳制 + 幂函数阻尼，档位由用户设置 [_asbConfig.dragSeekSensitivity]
      // 决定。闭包每次调用现读 `_asbConfig`，设置改完立即生效（无需重开播放页）。
      horizontalSeekResolver: _resolveTouchSeekDelta,
      // 居中 HUD：fork 默认只显增量，这里替换成「目标绝对时间 + 增量」两行（主流
      // 播放器手感）。builder 每帧随拖动重建，以本次横滑开始时快照的相对 seek 基准
      // （controller.lastRelativeSeekBaseMs，有在途 seek 时是其目标）+ 增量算目标时间
      // （clamp [0,duration]），与 fork 松手落点同一口径。delta 为 fork 回传的有符号
      // swipeDuration。
      seekIndicatorBuilder: (BuildContext context, Duration delta) =>
          _buildSeekIndicator(controller, delta),
      onVolumeChanged: _onMediaKitVolumeChanged,
      onBrightnessChanged: _onMediaKitBrightnessChanged,
      initialVolume: (controller.volume / controller.maxVolume)
          .clamp(0.0, 1.0)
          .toDouble(),
      initialBrightness: _enterBrightness,
      onBrightnessReset: () =>
          unawaited(_brightness.restore(previous: _enterBrightness)),
      // 进度条抬到按钮条上方（TODO-156）：bottom = 按钮条基线 + 按钮条高 + 间距，
      // 不再与按钮条同基线重叠。
      seekBarMargin: EdgeInsets.only(
        left: _videoSeekBarSideInset,
        right: _videoSeekBarSideInset,
        bottom: seekBarBottom,
      ),
      // 底部按钮条留在系统栏上方基线（沿用 media_kit 默认的左右 16/8）。Apple 下
      // 按钮行收进玻璃胶囊，左右对称内缩。
      // M3E 按钮行收进底部面板（面板外缘 = [_videoM3eFloatingSideInset]），左右对称内缩。
      bottomButtonBarMargin: EdgeInsets.only(
        left: apple
            ? _videoAppleButtonBarSideInset
            : _videoM3eBottomBarSideInset,
        right: apple
            ? _videoAppleButtonBarSideInset
            : _videoM3eBottomBarSideInset,
        bottom: bottomChromeInset,
      ),
      // 进度条触摸热区 / 滑块 / 轨道整体抬高（TODO-157/BUG-218）：media_kit 默认
      // seekBarContainerHeight=36 / seekBarThumbSize=12.8 / seekBarHeight=2.4 在手机上
      // 太细、难命中（手指比默认热区窄，滑不到 / 拖不动）。改用随界面缩放的基线放大
      // 命中区与可视轨道。三者由 [_videoSeekBarButtonGap] 把进度条整体抬到按钮条上方
      // 后才有竖直空间承接更高的热区（向上长，不向下侵入系统边缘手势区）。
      seekBarContainerHeight: _videoSeekBarContainerHeight * density,
      seekBarThumbSize: _videoSeekBarThumbSize * density,
      seekBarHeight: _videoSeekBarTrackHeight * density,
      // 同桌面 theme：mini 档收掉整条进度条，进度交给视频最下方的细线。
      displaySeekBar: _controlsDensity.showSeekBar,
      // chrome 前景固定亮色（同桌面 theme，UI 巡检 PR-4 P1）：压固定深色 scrim
      // （material.dart 0x66000000），不随 colorScheme。
      seekBarPositionColor: _videoChromeAccent(cs),
      seekBarThumbColor: _videoChromeAccent(cs),
      buttonBarButtonColor: _videoChromeButtonForeground(cs),
      // Apple（同桌面 theme）：整屏 40% 黑 backdrop 换成透明（很淡的暗化与胶囊玻璃
      // 由 [VideoAppleChromeBackdrop] 画）；圆头细轨，按住加粗（iOS 26 scrubber），
      // 已播放白、缓冲浅白、未播灰。
      // 同桌面：两套设计系统都不画整屏 backdrop（M3E 浮动工具栏自带胶囊底色）。
      backdropColor: const Color(0x00000000),
      seekBarRadius: apple ? 999 : fork.seekBarRadius,
      seekBarActiveHeight: apple
          ? _VideoFushiPageState._videoAppleSeekBarActiveHeightBase *
                _videoUiScale *
                density
          : fork.seekBarActiveHeight,
      seekBarColor: apple ? const Color(0x40FFFFFF) : fork.seekBarColor,
      seekBarBufferColor: apple
          ? const Color(0x66FFFFFF)
          : fork.seekBarBufferColor,
      // MD3 Expressive 轨道（同桌面 theme）。
      seekBarTrackBuilder: apple
          ? null
          : (BuildContext _, VideoSeekBarVisual visual) =>
                _m3eSeekTrack(controller, visual),
      // 控制条几何随密度档缩小（小窗 / 窄窗，见 video_controls_density.dart）。
      // 字幕避让的 reserve 乘的是同一个 [_controlsDensityScale]，两边同一口径。
      buttonBarHeight: _videoButtonBarHeight * _controlsDensityScale,
      buttonBarButtonSize: _videoControlIconSize * _controlsDensityScale,
      // 触屏中央只在暂停时留一个无底板的小播放图标（[_m3eCenterControlsBar]）。
      primaryButtonBar: _m3eCenterControlsBar(controller, desktop: false),
      // 视频内顶栏抬离状态栏 / 刘海（BUG-463）：移动端视频永不进 media_kit 全屏路由
      // （BUG-221），fork 只在全屏分支给顶栏套 `MediaQuery.padding` 顶部内缩、窗口分支恒
      // `EdgeInsets.zero` → 顶栏按钮永远贴 y=0 被系统栏 / 刘海盖住。这里把系统顶部 / 左 / 右
      // inset 补进 `topButtonBarMargin`（[_videoTopBarMargin]），与底栏 `bottomButtonBarMargin`
      // 的 [_videoBottomSystemInset] 对称。仅移动端 theme；桌面 theme 不含本字段、无系统栏。
      topButtonBarMargin: _videoTopBarMargin(),
      // 视频内顶栏（替代被删的 Scaffold AppBar，BUG-102）：左右按钮和标题均从用户布局
      // slot 渲染；标题仍监听 _titleNotifier。
      topButtonBar: <Widget>[
        // 与桌面同源：整条顶栏交给 [VideoTopBarSlots] 分宽（按钮按需优先、标题吃剩余），
        // 不再让三段各占 fork 顶栏 Row 的 1/3 flex 份额。
        // 同桌面：mini 档整条顶栏收起。
        // Apple（Cupertino，判据唯一 `isGlassDesign`）：方案 C 分层顶栏
        // （apple_chrome.part.dart）；M3E 原样走下面的槽位顶栏。
        if (apple)
          ..._appleTopButtonBar(controller, layout, desktop: false)
        else if (_controlsDensity.showTopBar)
          Expanded(
            // MD3 Expressive：显隐时顶栏上滑（叠在 fork 的淡入淡出上）。
            child: VideoM3eChromeSlide(
              enabled: !apple,
              visible: _mediaKitControlsVisible,
              hiddenOffset: Offset(0, -24 * _videoUiScale),
              child: VideoTopBarSlots(
                leftLead: _topBarSlotGroup(
                  VideoControlSlot.topLeft,
                  controller,
                  layout: layout,
                  desktop: false,
                  segment: VideoTopBarSegment.lead,
                ),
                leftTail: _topBarSlotGroup(
                  VideoControlSlot.topLeft,
                  controller,
                  layout: layout,
                  desktop: false,
                  segment: VideoTopBarSegment.tail,
                ),
                title: _topBarTitle(),
                titlePlacement: _topBarTitlePlacement(),
                rightLead: _topBarSlotGroup(
                  VideoControlSlot.topRight,
                  controller,
                  layout: layout,
                  desktop: false,
                  segment: VideoTopBarSegment.lead,
                ),
                rightTail: _topBarSlotGroup(
                  VideoControlSlot.topRight,
                  controller,
                  layout: layout,
                  desktop: false,
                  segment: VideoTopBarSegment.tail,
                ),
              ),
            ),
          ),
      ],
      bottomButtonBar: <Widget>[
        // 三簇控制条（[VideoControlBar]，BUG-2792/2832）把 play 钉在几何中心（BUG-257）：左时间 / 右尾部按钮 / 居中
        // seek 簇，与桌面同源（[_centeredBottomControlBar]）。±Ns 带可见标注、5 键带
        // Tooltip（BUG-247）、上/下一句走动态 cue 导航（无字幕段对称回退/前进，TODO-073/
        // TODO-119/BUG-198，动态 _asbConfig.seekSeconds 不写死）均在 helper 内保留。
        // 同桌面：mini 档整行让位给自绘居中三键。
        // Apple：方案 C 底栏（桌面单行条、进度条行内 / 触屏两枚胶囊），播放 / ±N
        // 在底栏首位，画面中央不放控件。M3E 原样。
        if (apple)
          ..._appleBottomButtonBar(controller, layout, desktop: false)
        else if (_controlsDensity.showBottomButtonBar)
          Expanded(
            // MD3 Expressive：显隐时底栏小胶囊 spring 下滑。
            child: VideoM3eChromeSlide(
              enabled: !apple,
              visible: _mediaKitControlsVisible,
              hiddenOffset: Offset(0, 24 * _videoUiScale),
              child: FushiGlassPresenceFade(
                child: _centeredBottomControlBar(controller, desktop: false),
              ),
            ),
          ),
      ],
    );
  }

  /// TODO-916 症状①：横滑 seek 居中 HUD（替换 fork 默认只显增量的 HUD）。
  ///
  /// fork 的 `seekIndicatorBuilder` 只回传增量 [delta]（有符号 swipeDuration）。主流
  /// 播放器横滑时显示**目标绝对时间**，故这里读 [controller] 的基准位置/时长，经纯函数
  /// [VideoSeekIndicatorLabel.target] /
  /// [VideoSeekIndicatorLabel.deltaSigned] 算出「目标时间」与「±增量」
  /// 两行。fork 把本 widget 套在居中 `IgnorePointer + AnimatedOpacity` 里，故这里只画
  /// 圆角半透明盒，不再处理定位/淡入淡出。
  Widget _buildSeekIndicator(VideoPlayerController controller, Duration delta) {
    // 与 fork 横滑落点同一基准（relativeSeekBasePosition，BUG-2731 后续）：fork 在横滑
    // 开始时取一次快照（经 captureRelativeSeekBaseMs 记下），HUD 读同一快照——在途 seek
    // 未落地时从那次 seek 的目标算起，拖动途中目标落地 / 清掉也不跳。
    final Duration position = Duration(
      milliseconds:
          (controller.lastRelativeSeekBaseMs ?? controller.resumePositionMs)
              ?.sinkMs ??
          0,
    );
    final Duration duration = Duration(
      milliseconds: controller.durationMs ?? 0,
    );
    final String targetLabel = VideoSeekIndicatorLabel.target(
      position,
      delta,
      duration,
    );
    final String deltaLabel = VideoSeekIndicatorLabel.deltaSigned(delta);
    // UI 巡检 PR-4：HUD 表面 / 前景与页内其余 OSD 同源（[_osdSurfaceColor] /
    // [_osdTextColor]，inverseSurface 自配对），字号 / 内边距吃 [_videoUiScale]
    // ——此前硬编码 0xCC000000 / 白 / 22px，是页内唯一不吃缩放的 OSD。
    final ColorScheme cs = _videoChromeColorScheme(context);
    final double scale = _videoUiScale;
    // Apple：横滑跳转提示是一枚深色液态玻璃胶囊（与音量 HUD / 通知同一材质），
    // 目标时间用等宽数字白字、增量降一级透明度。
    final bool apple = _appleChrome;
    final Color textColor = apple
        ? videoChromeNeutralForeground
        : _osdTextColor(cs);
    final Widget labels = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          targetLabel,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 22 * scale,
            fontWeight: FontWeight.w600,
            color: textColor,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 2),
        Text(
          deltaLabel,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14 * scale,
            color: textColor.withValues(alpha: 0.8),
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
    if (apple) {
      return VideoGlassHud(
        radius: 22 * scale,
        padding: EdgeInsets.symmetric(
          horizontal: 22 * scale,
          vertical: 12 * scale,
        ),
        child: labels,
      );
    }
    return Container(
      alignment: Alignment.center,
      padding: EdgeInsets.symmetric(
        horizontal: 20 * scale,
        vertical: 12 * scale,
      ),
      decoration: BoxDecoration(
        color: _osdSurfaceColor(cs),
        borderRadius: BorderRadius.circular(12),
      ),
      child: labels,
    );
  }

  /// MD3 Expressive 进度条轨道（fork `seekBarTrackBuilder`）。缩略图预览在时（桌面
  /// 本地文件）不出时间气泡——预览自带时间戳，两个时间叠在一起反而乱。
  Widget _m3eSeekTrack(
    VideoPlayerController controller,
    VideoSeekBarVisual visual,
  ) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final double scale = _videoUiScale * _controlsDensityScale;
    final double? trackBottomInset = _isDesktopVideoControls
        ? _videoM3eDesktopTrackBottomInset
        : null;
    final Widget track = VideoM3eSeekTrack(
      visual: visual,
      color: _videoChromeAccent(cs),
      scale: scale,
      hoverBubble: _thumbnailPreview == null,
      cueDensity: _m3eCueDensity(controller, visual.duration),
      // 不画轨道槽：细轨直接压在画面上（底部只有一条很矮的暗角垫着）。桌面把轨道
      // 抬到底栏小胶囊上方（热区容器骑按钮行上沿，轨道离容器底缘 overlap + 10）。
      trackBottomInset: trackBottomInset,
    );
    // 「跳转记录」落点刻度：叠在轨道中线上（同一真相
    // [videoM3eSeekTrackCenterFromBottom]），与轨道同宽；刻度层 IgnorePointer，拖动 /
    // 点击照旧落到 fork 的进度条热区。
    final double tickHeight = 14 * scale;
    final bool rtl = Directionality.of(context) == TextDirection.rtl;
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: <Widget>[
        track,
        LayoutBuilder(
          builder: (BuildContext _, BoxConstraints constraints) {
            final double h = constraints.maxHeight;
            final double centerY =
                h -
                videoM3eSeekTrackCenterFromBottom(
                  containerHeight: h,
                  scale: scale,
                  alignment: visual.alignment,
                  trackBottomInset: trackBottomInset,
                );
            return Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                Positioned(
                  left: 0,
                  right: 0,
                  top: centerY - tickHeight / 2,
                  height: tickHeight,
                  child: _videoJumpProgressMarks(
                    controller: controller,
                    tickWidth: 3 * scale,
                    tickHeight: tickHeight,
                    rtl: rtl,
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  /// 画面中央控制行（fork `primaryButtonBar`）。原先是 `[−Ns] [▶ 96dp] [+Ns]`
  /// 半透明大圆块，正压在画面中心（shishamo 反馈「太挡视野」），现收成：
  ///
  /// - 桌面（[desktop]，含桌面触屏模式）：空。底栏已有同一组传输键，触屏有单击切
  ///   控制栏 + 双击暂停 / 快退快进。
  /// - 移动端：只在**暂停时**画一个无底板、低不透明度的小播放图标（点它续播），播放
  ///   中什么都不画——暂停 / 快退快进交给双击与底栏，和单击切控制栏的口径一致。
  /// - Apple、mini 档（底栏整行让位给自绘居中三键）与系统画中画下恒为空。
  List<Widget> _m3eCenterControlsBar(
    VideoPlayerController controller, {
    required bool desktop,
  }) {
    if (desktop || _appleChrome || !_controlsDensity.showBottomButtonBar) {
      return const <Widget>[];
    }
    // compact 档（窄窗 / 小屏）缩到 0.72，与底栏同一密度口径。
    final double k =
        _videoUiScale *
        (_controlsDensity.density == VideoControlsDensity.full ? 1 : 0.72);
    return <Widget>[
      ListenableBuilder(
        listenable: controller,
        builder: (BuildContext _, Widget? __) {
          if (controller.isPlaying) return const SizedBox.shrink();
          return VideoCenterPausedHint(
            extent: 44 * k,
            semanticLabel: t.video_bottom_play_pause,
            onPressed: () {
              _pokeControlsVisible();
              unawaited(controller.playOrPause());
            },
          );
        },
      ),
    ];
  }
}
