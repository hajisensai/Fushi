// GENERATED-NOTE: extracted from video_fushi_page.dart (TODO-590 batch4).
part of '../video_fushi_page.dart';

/// episode (剧集底部横向轨道 + 自动连播倒计时) domain methods extracted via
/// part-of (TODO-590 batch4); shared private scope. Behaviour-preserving: bodies
/// are verbatim copies — this domain references no `setState(` (so no `_rebuild(`
/// forwarding). UI 巡检 PR-4 后 [_buildAutoAdvanceOverlay] 引用了一个 host
/// `static`（`_VideoFushiPageState._videoBottomChromeBaseline`，倒计时卡几何
/// 推导），按 batch3 惯例全限定。`kAutoPlayNextCountdownSeconds` is a
/// top-level const in `video_episode_start_policy.dart` (already imported by the
/// main shell), not a host-class static, so it stays a bare reference. The
/// `_episodeListVisible` / `_autoAdvanceCountdownNotifier` notifiers, their
/// timers/fields, and the `_episodes` / `_currentEpisode` playlist state stay in
/// the main shell; the build-subtree parent `_videoWithSubtitlePanel` (subtitle
/// domain) keeps calling the extracted `_episodeOverlayPanel` through shared private
/// scope.
extension _VideoEpisode on _VideoFushiPageState {
  /// TODO-885: 远端单条目多集换集——本端无 VideoBooks 行：开新一程（[_openRemoteEpisode]
  /// → [VideoEpisodeSlot.open]）时旧一程按它自己的身份收尾（同步释放流 → 精确位置落
  /// 按集 prefs → 上报停止，不等落库），再按 host 集序号重新建流，取代慢路径旧集。
  /// 每集一本流媒体书的列表（[_streamBookEpisodes]）不经这里：它和本地合集一样换页
  /// （远端键见 [RemoteVideoPlaybackBackend.episodeIdentity]）。
  Future<void> _switchRemoteEpisodeInPage(
    RemoteVideoPlaybackBackend remote,
    int index, {
    required EpisodeStartIntent intent,
  }) async {
    // BUG-2119：与本地分支同律，远端换集也不等落库——旧一程的收尾 future 由
    // [_episodeSlot] 交给 [_remoteTeardown] 托管、错误只记日志，落库抛错 / 挂死都
    // 挡不住换集。
    final VideoEpisodeExit exit = _remoteEpisodeExit(remote);
    _watchTracker?.onEpisodeChanged();
    // 视频源扩展取流是秒到几十秒级：这段时间旧集不能继续响着播——先停，换集 OSD
    // （[_buildRemoteSwitchOverlay]）接手反馈；新集 load 内 autoPlay 起播。
    await _controller?.pause();
    if (!mounted) return;
    await _openRemoteEpisode(remote, index, startIntent: intent, exit: exit);
  }

  void _handlePlaybackCompleted() => _handlePlaybackEnded(
    positionMs: _controller?.positionMs,
    durationMs: _controller?.durationMs,
  );

  /// 播放器报 EOF（[_handlePlaybackCompleted]）：[positionMs] / [durationMs] 是 EOF
  /// 那一刻的位置与时长。
  void _handlePlaybackEnded({
    required int? positionMs,
    required int? durationMs,
  }) {
    if (_controller?.isBlurayNavigationSession == true) return;
    if (_sourceReviewActive) return;
    // EOF 属于此刻在放的这一程：断流重载与「播完」收尾都绑它。
    final VideoEpisodeSession session = _episodeSlot.current;
    // 直播没有片尾：EOF 就是断流，绝不走「播完 → 下一集」。
    if (_liveChannel) {
      unawaited(_recoverLiveChannel(session));
      return;
    }
    // 远端的流在播放途中断了（EOF 远在片尾之前）：流断了不是播完，绝不进自动连播
    // （否则长剧集播到一半断流就弹「下一集」）。媒体服务器先问一次线路故障转移器，
    // 换到另一条可达线路就按当前位置重新取流；换不了 / 没有线路概念就在当前线路上
    // 按断点续播；同一处续不上才停在失败态（拍板台 design-media-server-failover-transport）。
    if (session.remotePlayback != null &&
        !_streamRouteFailoverInFlight &&
        isInterruptedStreamEnd(
          positionMs: positionMs,
          durationMs: durationMs,
        )) {
      unawaited(
        _recoverInterruptedStream(
          session,
          _backend.capability<RemoteVideoRouteFailover>(),
          positionMs!,
        ),
      );
      return;
    }
    _finishPlaybackCompleted(session, positionMs);
  }

  /// 流断了之后的恢复（[_handlePlaybackEnded]）：[failover] 在（媒体服务器）且改走了
  /// 新线路时，与换档同一条路收尾旧会话、按 [positionMs] 重新取流（取流地址带新
  /// host），弹「已换线路」OSD；换不了 / 没有 [failover] 时在当前线路上同样按
  /// [positionMs] 续播（HTTP 连接掉了，重新取流就能接着播）。同一集上一次续播之后没
  /// 往前播出 [kInterruptedStreamReconnectMinProgressMs] 就又断
  /// （[shouldReconnectInterruptedStream]），说明这里续不上：上报停止（断点落在
  /// [positionMs]）并停在失败态，用户可重试或返回——不当作播完，不弹自动连播。整程
  /// 绑定发起时的那一程（[_reloadRemoteEpisode]）：问线路、停止上报、重新取流任一
  /// 等待期间用户换了集（那一程被取代）或退出页面，就什么都不做（HBK-AUDIT-005）。
  Future<void> _recoverInterruptedStream(
    VideoEpisodeSession session,
    RemoteVideoRouteFailover? failover,
    int positionMs,
  ) async {
    // 断的是播放器此刻放的那一档；在同一处又断就记成续不上，下一次取流（自动重连或用户
    // 重试）跳过它（[VideoQualityHealth]）。
    final VideoEpisodeState episode = session.state;
    final VideoQualityRung? quality = episode.loadedQuality;
    if (quality != null) {
      episode.qualityHealth.noteInterrupted(quality, positionMs);
    }
    bool switched = false;
    if (failover != null) {
      _streamRouteFailoverInFlight = true;
      try {
        switched = await failover.failoverRemoteVideoRoute(
          const MediaServerStreamInterrupted(),
        );
      } finally {
        _streamRouteFailoverInFlight = false;
      }
      if (!mounted || !session.isCurrent) return;
    }
    final EpisodeProgressKey key = session.identity.progressKey;
    final ({EpisodeProgressKey key, int positionMs})? last =
        _interruptedStreamReconnect;
    if (!switched &&
        !shouldReconnectInterruptedStream(
          lastReconnectAtMs: last != null && last.key == key
              ? last.positionMs
              : null,
          positionMs: positionMs,
        )) {
      unawaited(session.reportRemoteStopped(positionMs));
      _rebuild(() {
        _failed = true;
        _failureHealsOnOpen = false;
        _failReason = t.video_stream_interrupted_failed;
        _failTorrentVideo = null;
      });
      return;
    }
    _interruptedStreamReconnect = (key: key, positionMs: positionMs);
    // 走无感热恢复：不弹居中切换遮罩、不重复下载字幕、不抢焦点。同线路续播成功后保持
    // 静默（不弹 OSD 打扰观影）；仅多线路真正切到备用线路时告知一次。
    if (!await _reloadRemoteEpisode(
      session,
      positionMs: positionMs,
      silentRecovery: true,
    )) {
      return;
    }
    if (switched) {
      _showOsd(t.video_media_server_route_switched, icon: FushiIcons.swap);
    }
  }

  /// [session] 这一程「播完」的收尾：上报这一程的流停止，满足条件时进自动连播倒计时。
  void _finishPlaybackCompleted(VideoEpisodeSession session, int? positionMs) {
    if (positionMs != null) {
      unawaited(session.reportRemoteStopped(positionMs));
    }
    if (!mounted) return;
    // 有目标集才连播：顺序模式单集 / 末集 / 越界不推进，停在本集结束；随机模式
    // 只要合集多于一集就挑一集（拍板台 QHbRRctQdW）。
    final int? nextEpisode = _autoAdvanceTargetEpisode();
    // TODO-639　三门控(自动连播开关/有下一集/未在换集)任一不满足都停在本集结束。
    if (!shouldAutoPlayNextOnCompletion(
      autoPlayNextEnabled: appModel.prefsRepo.videoAutoPlayNext,
      hasNextEpisode: nextEpisode != null,
      alreadyAdvancing: _autoAdvanceInFlight,
    )) {
      return;
    }
    // 不直接进下一集，先弹一个可取消的倒计时 OSD(「N 秒后播放下一集 · 取消」)。
    // 倒计时归零→进下一集；用户点取消→停在本集([_cancelAutoAdvanceCountdown])。
    _startAutoAdvanceCountdown(nextEpisode!);
  }

  /// 自动连播的目标集（拍板台 QHbRRctQdW）。顺序模式 = 下一集（单集 / 末集 / 越界
  /// 为 null）；随机模式 = 本轮还没播过的随机一集（[VideoShuffleRounds] 记轮次，
  /// 本地每集一个页面实例也能跨换集接上）。随机结果按（集清单, 当前集）记忆，
  /// 预热与 EOF 拿到同一集。
  int? _autoAdvanceTargetEpisode() {
    if (_liveChannel) return null;
    final List<_PlaylistEpisodeRef> episodes = _episodes;
    final int cur = _currentEpisode;
    if (appModel.prefsRepo.videoPlaylistOrder ==
        VideoPlaylistOrder.sequential) {
      return sequentialNextEpisode(count: episodes.length, current: cur);
    }
    final ({List<_PlaylistEpisodeRef> episodes, int current, int? target})?
    memo = _shuffleTargetMemo;
    if (memo != null &&
        identical(memo.episodes, episodes) &&
        memo.current == cur) {
      return memo.target;
    }
    final int? target = VideoShuffleRounds.instance.next(
      playlistKey: VideoShuffleRounds.playlistKey(<String>[
        for (int i = 0; i < episodes.length; i++)
          episodes[i].bookUid ??
              (episodes[i].path.isNotEmpty
                  ? episodes[i].path
                  : '#$i:${episodes[i].title}'),
      ]),
      count: episodes.length,
      current: cur,
    );
    _shuffleTargetMemo = (episodes: episodes, current: cur, target: target);
    return target;
  }

  /// 只允许由本页（或其持有的全屏页）占据栈顶时换页。弹窗、其它内容页
  /// 都不是本页的路由，pushReplacement 会把它们提前关闭并留下旧集页。
  bool get _episodeRouteIsCurrent {
    final ModalRoute<Object?>? page = _ownerRoute;
    if (page == null || !page.isActive) return false;
    final PageRoute<void>? fullscreen = _videoFullscreenRoute;
    if (fullscreen != null && fullscreen.isActive) {
      return fullscreen.isCurrent &&
          (identical(fullscreen.navigator, page.navigator) || page.isCurrent);
    }
    return page.isCurrent;
  }

  /// 启动自动连播倒计时(TODO-639)。每秒 -1，归零调 [_runAutoAdvance] 进下一集。
  void _startAutoAdvanceCountdown(int targetEpisode) {
    _autoAdvanceCountdownTimer?.cancel();
    _autoAdvanceCountdownTarget = targetEpisode;
    _autoAdvanceCountdownNotifier.value = kAutoPlayNextCountdownSeconds;
    _autoAdvanceCountdownTimer = Timer.periodic(const Duration(seconds: 1), (
      _,
    ) {
      if (!mounted) {
        _cancelAutoAdvanceCountdown();
        return;
      }
      // 遮挡期间暂停计数，回到播放页后仍有机会取消。
      if (!_episodeRouteIsCurrent) return;
      final int remaining = (_autoAdvanceCountdownNotifier.value ?? 0) - 1;
      if (remaining <= 0) {
        final int? target = _autoAdvanceCountdownTarget;
        _cancelAutoAdvanceCountdown();
        if (target != null) _runAutoAdvance(target);
      } else {
        _autoAdvanceCountdownNotifier.value = remaining;
      }
    });
  }

  /// 取消 / 清掉自动连播倒计时(用户点「取消」、倒计时归零推进前、或页面销毁时)。
  void _cancelAutoAdvanceCountdown() {
    _autoAdvanceCountdownTimer?.cancel();
    _autoAdvanceCountdownTimer = null;
    _autoAdvanceCountdownTarget = null;
    _autoAdvanceCountdownNotifier.value = null;
  }

  /// 真正进下一集(倒计时归零后调用)。重入由 [_autoAdvanceInFlight] 守。
  void _runAutoAdvance(int targetEpisode) {
    if (_autoAdvanceInFlight) return;
    if (!mounted) return;
    _autoAdvanceInFlight = true;
    unawaited(() async {
      try {
        if (!mounted) return;
        await _switchEpisode(
          targetEpisode,
          intent: EpisodeStartIntent.autoAdvance,
        );
      } on Exception catch (e, stack) {
        debugPrint('[VideoFushiPage] auto-advance failed: $e\n$stack');
      } finally {
        _autoAdvanceInFlight = false;
      }
    }());
  }

  /// 切到第 [index] 集。统一合集 Phase 3：本地每集是独立 VideoBooks 行 → 换集 =
  /// pushReplacement 到该集的单视频页；远端保持原地 host 驱动换流。切前先把当前集
  /// 精确位置补记落库（tick 只整秒写，补这一下避免丢尾部几百 ms），确保回到本集精确续播。
  Future<void> _switchEpisode(
    int index, {
    required EpisodeStartIntent intent,
    bool openBlurayMenu = false,
  }) async {
    if (!openBlurayMenu && (index < 0 || index >= _episodes.length)) return;
    if (!openBlurayMenu && index == _currentEpisode) return;
    // 同一个频道可以在几个分组里：换的只是列表里的位置，流不重开。
    if (_liveChannel && _episodes[index].bookUid == _activeBookUid) {
      _rebuild(() => _currentEpisode = index);
      return;
    }
    // 离开的这一集：任何 await 之前定下，本地换页落断点按它的身份。
    final EpisodeIdentity leavingIdentity = _episodeIdentity;
    // TODO-639：任何换集（手动上/下一集、列表选集、倒计时推进）都先清掉挂着的自动连播
    // 倒计时 overlay，避免它停在旧目标上。
    _cancelAutoAdvanceCountdown();

    // 网页档（站点视频）：剧集来自站点（Netflix metadata）或每集一本书的列表（YouTube 播放
    // 列表 / 合集），换集 = 同一个 WebView 导航到那一集的播放页；落书 / 进度 / 字幕身份由
    // [_onWebState] 按新地址接上。列表里那一集不是网页站地址（合集里混着直链 / 本地文件）
    // 就照本地换集换页，新页按它自己的地址分流。
    // 远端单条目多集在本页按 host 集序号重新取流（[_switchRemoteEpisodeInPage]）。
    if (await _driver.switchEpisodeInPage(index, intent: intent)) return;

    // 反馈（无编号，子代理发现）：本地换集的 pause / pushReplacement 之间隔着 await，
    // 手动点选与自动连播倒计时归零可同时进入（`_autoAdvanceInFlight` 只挡连播自己）。
    // 第二次进来会再压一页新集页，并对已被第一次摘掉的本页路由再 removeRoute（抛
    // 异常）。本页同一时刻只允许一次本地换集在飞；先到者为准，后到者丢弃——它们的
    // 目标集在第一次完成后本页已被替换，不再有意义。远端换集不受此限（它靠
    // `_episodeSlot` 让后一次请求取代前一次）。
    if (!mounted || _localEpisodeSwitchInFlight) return;
    _localEpisodeSwitchInFlight = true;
    try {
      // 统一合集 Phase 3：本地每集是独立 VideoBooks 行 → 换集 = pushReplacement 到兄弟集
      // 的单视频页（同 playlistCollectionId 让新页仍带剧集面板/上下集/连播；_activeBookUid
      // 恒为当前集，整套单视频 load/cue/收藏/持久化机制原样复用）。先落当前集精确位置
      // （tick 只整秒写，补这一下避免丢尾部几百 ms）；新页按本次意图决定是否续播。
      final String? targetUid = openBlurayMenu
          ? _activeBookUid
          : await _episodeTargetBookUid(index);
      if (targetUid == null || !context.mounted) return;
      // 目标书解析与暂停都会让出执行权。只在本页仍持有导航权时提交换集。
      // 若连播刚归零就被弹窗盖住，恢复可取消的倒计时；手动换集不排队。
      bool canNavigate() {
        if (_episodeRouteIsCurrent) return true;
        if (intent == EpisodeStartIntent.autoAdvance &&
            _ownerRoute?.isActive == true) {
          _startAutoAdvanceCountdown(index);
        }
        return false;
      }

      if (!canNavigate()) return;
      // BUG-839：全屏播放时 app 全屏路由压在剧集页之上（fullscreen.part.dart 推到 root
      // navigator）。裸 pushReplacement 会替换掉栈顶的**全屏路由**、把本集页漏在栈里 →
      // 每连播一集残留一层、ESC 需逐层退。
      //
      // BUG-2043：BUG-839 的第一版修法是「先 pop 全屏路由再 pushReplacement、新页就绪再重进
      // 全屏」。pop 会经 media_kit 的 PopScope 触发一次**原生退全屏**（Windows：runner 还原
      // 窗口矩形 + app 标题栏闪现），新页就绪后再进一次——一次换集窗口尺寸来回抖两轮，
      // Windows 同步 resize 与 media_kit 纹理拆建叠在一起偶发卡死 / 布局错位；字幕列表
      // 也随旧页一起丢。现在改为**接管**：新页直接压在全屏路由之上（原生全屏全程不退），
      // 以 initialFullscreen 承接原生全屏所有权、就绪后压自己的全屏路由；本页随即用
      // removeRoute 静默摘掉旧全屏路由与本页——removeRoute 不经 pop，不触发 PopScope 的
      // 原生退全屏，栈仍恒平（[home, 新集页] → 新集页就绪后 [home, 新集页, 新全屏路由]）。
      // 新页若就绪失败 / 中途退出，由它自己释放原生全屏（[_releaseHandedOverNativeFullscreen]）。
      final int? curPos = _controller?.persistablePositionMs;
      if (curPos != null) {
        // BUG-2119：换集不等落库（同退出汇聚点 [_handleBackOrExit]）。此前 `await`
        // 在这里——连接被毒化时 `setPref` 事务 COMMIT 抛错 / 挂死，换集按钮、剧集列表、
        // 连播全部卡死。drift 请求已同步排进队列，新页读该集行排在它之后。
        // 每集一本流媒体书的列表从内核 / 网页档换页：本集按它自己那条路落断点。
        final String uid = _activeBookUid;
        persistInBackground(
          persist: () => switch (_backend) {
            WebVideoPlaybackBackend() => _recordWebProgress(uid, curPos),
            final RemoteVideoPlaybackBackend remote =>
              _recordAndReportRemoteProgress(remote, leavingIdentity, curPos),
            LocalVideoPlaybackBackend() || RemoteDiscVideoPlaybackBackend() =>
              _recordLocalProgress(uid, curPos),
          },
          onPersistError: (Object error, StackTrace stack) => ErrorLogService
              .instance
              .log('VideoFushiPage.switchEpisodePersist', error, stack),
        );
      }
      // BUG-823：本地换集用 pushReplacement，Flutter 语义下旧路由要等新页入场过渡动画
      // 结束才被移除并 dispose（旧页 dispose 里才 _controller?.dispose() 停播）。过渡窗口
      // 内旧页 controller 仍在放音，而新页 _init 已新建 player 并 autoPlay 起播 → 两条音轨
      // 短暂同响（观感：切集时上一个视频还在播）。换集前先 pause 旧播放器，音轨即刻静音，
      // 不再依赖延迟 dispose。远端分支同样先 pause（在线源扩展取流可达数十秒，旧集不能响着等）。
      await _controller?.pause();
      if (!context.mounted) return;
      if (!canNavigate()) return;
      final PageRoute<void>? oldFullscreenRoute = _videoFullscreenRoute;
      // 以暂停完成时的全屏状态和路由归属为准。
      final NavigatorState navigator = Navigator.of(context);
      final NavigatorState rootNavigator = Navigator.of(
        context,
        rootNavigator: true,
      );
      final Route<Object?>? currentRoute = ModalRoute.of(context);
      // 「接管 vs 顶替」与「是否把原生全屏交给新页」收敛进纯函数（真值表单测：
      // test/media/video/video_episode_start_policy_test.dart）。这里不再手写布尔
      // 表达式，杜绝「条件被改成恒真/恒假、接管块整体变死代码」这类源码守卫抓不到的回归。
      final EpisodeSwitchPlan plan = resolveEpisodeSwitchPlan(
        fullscreenRouteActive: oldFullscreenRoute?.isActive ?? false,
        ownsHandedOverNativeFullscreen: _ownsHandedOverNativeFullscreen,
        hasCurrentRoute: currentRoute != null,
      );
      final Route<void> nextRoute = adaptivePageRoute<void>(
        context: context,
        builder: (_) => VideoFushiPage.neutralized(
          bookUid: targetUid,
          initialEpisodeIntent: intent,
          openBlurayMenu: openBlurayMenu,
          repo: widget.repo,
          playlistCollectionId: openBlurayMenu
              ? widget.playlistCollectionId
              : _episodes[index].collectionId ?? widget.playlistCollectionId,
          // 列表上下文随集走（网页档里站内点进的播放列表也算，见 [_adoptWebHrefPlaylist]）。
          youtubePlaylistId: _streamBookYoutubePlaylistId,
          webBackToBrowser: widget.webBackToBrowser,
          // BUG-2043：字幕列表随集常驻——换集前开着就带到新页，不再随旧页一起丢。
          initialSubtitleListVisible: _subtitleListVisible.value,
          initialFullscreen: plan.handOverNativeFullscreen,
          // cehHSgF04K：沉浸锁定随集常驻（手动换集与自动连播同一条路径）。
          initialImmersiveLocked: _immersiveLocked.value,
          sourceReviewSession: _sourceReviewSession,
        ),
      );
      if (plan.mode == EpisodeSwitchMode.replace) {
        await navigator.pushReplacement<void, void>(nextRoute);
        return;
      }
      // 原生全屏所有权随 initialFullscreen 交给新页：本页不再在 dispose 里释放它，
      // 挂着的一次性重进全屏回调也不得再压路由（本页马上被摘）。
      _ownsHandedOverNativeFullscreen = false;
      _initialFullscreen.settle();
      unawaited(navigator.push<void>(nextRoute));
      if (oldFullscreenRoute != null && oldFullscreenRoute.isActive) {
        rootNavigator.removeRoute<void>(oldFullscreenRoute);
      }
      // `!` 安全：走到这里 plan.mode == takeover，而 takeover 蕴含入参
      // hasCurrentRoute 为真（见 [resolveEpisodeSwitchPlan]——摘不掉本页会漏栈，
      // 所以拿不到 ModalRoute 时它一律退回 replace 并在上面早退）。
      navigator.removeRoute<Object?>(currentRoute!);
    } finally {
      _localEpisodeSwitchInFlight = false;
    }
  }

  /// 第 [index] 集的书身份：本地合集成员已有；每集一本流媒体书的列表在真的换到那一集时
  /// 才落书（[ensureStreamBookEpisode]，已有就原样用）。落不了返回 null（不换）。
  Future<String?> _episodeTargetBookUid(int index) async {
    final _PlaylistEpisodeRef ref = _episodes[index];
    final String? uid = ref.bookUid;
    if (!_streamBookEpisodes || uid == null) return uid;
    try {
      return await ensureStreamBookEpisode(
        widget.repo,
        StreamBookEpisode(
          bookUid: uid,
          url: ref.path,
          title: ref.title,
          coverUrl: ref.coverUrl,
        ),
      );
    } on Object catch (e, st) {
      ErrorLogService.instance.log('VideoFushiPage.streamBookEpisode', e, st);
      return null;
    }
  }

  /// 合集快照 → 选集（本地合集与流媒体书合集同一份映射）。
  ///
  /// v68 Jellyfin 对齐：剧集面板要 ①集级刮削集名 ②合集横图回退链 ③看完/在看角标。
  /// 作品名作集名判据（集名缺失时集级刮削会把作品名回填进 title，那不是集名——与合集
  /// 详情页 `_scrapedEpisodeTitle` 同判据）。
  List<_PlaylistEpisodeRef> _collectionEpisodeRefs(
    CollectionPlaybackSnapshot snapshot,
  ) {
    final String? workTitle = snapshot.collectionMeta?.title.trim();
    final List<_PlaylistEpisodeRef> refs = <_PlaylistEpisodeRef>[];
    // 季分栏与合集详情页同一个入口（手动分栏 / 手动季集指定优先，拍板台
    // iR6ccUys9H）：一次批量查齐。
    final Map<String, String> sectionKeys = snapshot.sectionKeys;
    // 非视频成员与孤儿成员（集行已删）已在快照里按读取期过滤掉。
    for (final VideoBookRow er in snapshot.episodes) {
      String? scrapedName;
      final VideoScrapeMetaRow? em = snapshot.episodeMeta[er.bookUid];
      if (em != null && em.episodeNumber != null) {
        final String t = em.title.trim();
        if (t.isNotEmpty && t != workTitle) scrapedName = t;
      }
      refs.add(
        _PlaylistEpisodeRef(
          bookUid: er.bookUid,
          title: er.title,
          displayTitle: scrapedName,
          path: rootRegistry.localPathOrEmpty(er.videoPath),
          coverPath: rootRegistry.tryResolveNullable(er.coverPath),
          completed: er.completedAt != null,
          started: er.lastPositionMs > 0,
          sectionKey: sectionKeys[er.bookUid],
          positionMs: er.lastPositionMs,
        ),
      );
    }
    return refs;
  }

  /// 流媒体书的列表上下文（[_initVideo] 流媒体分支在分流前调）：从 YouTube 播放列表打开
  /// 的跟那份列表；合集里打开的读合集快照。当前集不在列表里 / 列表不足两集时不建。
  Future<void> _loadStreamBookEpisodes() async {
    if (_liveChannel) {
      await _loadChannelLineup();
      return;
    }
    final String? playlistId = widget.youtubePlaylistId;
    if (playlistId != null) {
      _attachYoutubePlaylist(playlistId);
      return;
    }
    final int? collectionId = widget.playlistCollectionId;
    if (collectionId == null) return;
    final CollectionPlaybackSnapshot snapshot = await widget.repo
        .collectionPlaybackSnapshot(collectionId);
    if (!mounted) return;
    final List<_PlaylistEpisodeRef> refs = _collectionEpisodeRefs(snapshot);
    final int idx = refs.indexWhere(
      (_PlaylistEpisodeRef e) => e.bookUid == _activeBookUid,
    );
    if (refs.length < 2 || idx < 0) return;
    _playlistCollectionImages = snapshot.images;
    _streamBookSeriesTitle = snapshot.collection?.name;
    _applyStreamBookEpisodes(refs, idx);
    // 剧照与封面来源后台读，不挡首帧（与本地合集同一条）。
    unawaited(_loadPlaylistEpisodeThumbSources(refs));
  }

  /// 跟上 [playlistId] 这份 YouTube 播放列表（已在跟就不动）。条目在进程内共享，换页后的
  /// 新页拿到的是已拉好的那份。
  void _attachYoutubePlaylist(String playlistId) {
    if (_youtubePlaylist?.playlistId == playlistId) return;
    _youtubePlaylist?.removeListener(_onYoutubePlaylistChanged);
    final YoutubePlaylistEpisodes list = YoutubePlaylistEpisodes.forPlaylist(
      playlistId,
    );
    _youtubePlaylist = list;
    list.addListener(_onYoutubePlaylistChanged);
    _onYoutubePlaylistChanged();
  }

  /// 网页档里站内点进了播放列表里的视频（地址带 `list`）：跟上那份列表。没带 `list` 的地址
  /// 不摘已有列表——列表里换集导航到的就是不带 `list` 的规范观看页。
  void _adoptWebHrefPlaylist(String href) {
    final String? playlistId = youtubeWatchPlaylistIdOf(Uri.tryParse(href));
    if (playlistId != null) _attachYoutubePlaylist(playlistId);
  }

  /// 播放列表条目到了一批：带上已落书各集的进度 / 本机封面（一次批量查库）后换上。
  void _onYoutubePlaylistChanged() {
    final YoutubePlaylistEpisodes? list = _youtubePlaylist;
    if (!mounted || list == null) return;
    unawaited(_applyYoutubePlaylist(list, list.entries));
  }

  Future<void> _applyYoutubePlaylist(
    YoutubePlaylistEpisodes list,
    List<YoutubePlaylistEntry> entries,
  ) async {
    if (entries.length < 2) return;
    final List<StreamBookEpisode> episodes =
        await loadYoutubePlaylistBookEpisodes(widget.repo, entries);
    // 期间换了列表 / 列表又到了新一批：以最新那次为准。
    if (!mounted ||
        !identical(_youtubePlaylist, list) ||
        !identical(list.entries, entries)) {
      return;
    }
    final List<_PlaylistEpisodeRef> refs = <_PlaylistEpisodeRef>[
      for (final StreamBookEpisode e in episodes)
        _PlaylistEpisodeRef(
          bookUid: e.bookUid,
          title: e.title,
          path: e.url,
          coverPath: e.coverPath,
          coverUrl: e.coverUrl,
          coverCacheKey: e.coverCacheKey,
          episodeNumber: e.episodeNumber,
          sectionKey: e.sectionKey,
          completed: e.completed,
          started: e.started,
          progress: e.progress,
          positionMs: e.positionMs,
        ),
    ];
    final int idx = refs.indexWhere(
      (_PlaylistEpisodeRef e) => e.bookUid == _activeBookUid,
    );
    // 当前这条还没拉到（长列表从后面点开）：等后面的批次。
    if (idx < 0) return;
    _applyStreamBookEpisodes(refs, idx);
  }

  /// 换上一份每集一本书的列表（[refs] 里第 [current] 集是本页这本书）。
  void _applyStreamBookEpisodes(List<_PlaylistEpisodeRef> refs, int current) {
    _rebuild(() {
      _streamBookEpisodes = true;
      _episodes = refs;
      _currentEpisode = current;
    });
  }

  /// 网页档原地换了集（[_bindWebEpisode] 绑上了新一集的书）：当前集跟到它在列表里的位置；
  /// 站内点到了列表外的视频，列表上下文就没了，面板收掉。
  void _syncStreamBookCurrentEpisode() {
    if (!_streamBookEpisodes) {
      // 跟着的播放列表早已拉完、当时这一集还没绑上书（当前集对不上）：绑上后再对一次。
      if (_youtubePlaylist != null) _onYoutubePlaylistChanged();
      return;
    }
    final int idx = _episodes.indexWhere(
      (_PlaylistEpisodeRef e) => e.bookUid == _activeBookUid,
    );
    if (idx == _currentEpisode) return;
    if (idx >= 0) {
      _rebuild(() => _currentEpisode = idx);
      return;
    }
    _youtubePlaylist?.removeListener(_onYoutubePlaylistChanged);
    _youtubePlaylist = null;
    _rebuild(() {
      _streamBookEpisodes = false;
      _episodes = const <_PlaylistEpisodeRef>[];
      _currentEpisode = 0;
    });
  }

  /// 剧集列表入口（控制条剧集按钮）。保留 `_showEpisodeList` 作为控制条入口，
  /// 呈现层由 [_episodeOverlayPanel] 在视频底部画非模态横向轨道。
  void _showEpisodeList() {
    _toggleEpisodeList();
  }

  /// 翻转剧集横向轨道可见性（控制条剧集按钮入口）。
  ///
  /// 与字幕列表（[_toggleSubtitleJumpList]）保持互斥：开剧集轨道先关字幕列表
  /// （[_subtitleListVisible]）与任何打开的浮层（[_videoSidePanel]），避免多个
  /// 浏览/设置表面同时争抢视频空间。打开时唤醒控制条让用户看到入口。
  void _toggleEpisodeList() {
    // 竖屏学习版式：选集是下半屏的一个页签，不在画面上开横轨（拍板台 P9AS-fvjJh）。
    if (_routeToPortraitPane(VideoPortraitTab.episodes)) return;
    final bool next = !_episodeListVisible.value;
    if (next) {
      _clearRailHover();
      // 与浮层互斥：开剧集轨道前关掉任何打开的浮层（设置/音轨/倍速等）。
      _hideVideoControlEditOverlay(revealControls: false);
      // 与字幕列表互斥：同一时刻右栏只占其一。
      if (_subtitleListVisible.value) {
        _closeSubtitleJumpList();
      }
      if (_liveChatVisible.value) _liveChatVisible.value = false;
      _episodeListVisible.value = true;
      if (_videoSidePanel.value != null) {
        _hideVideoSidePanel();
      }
      // 面板浮在播放条上方，播放条全程保持显示（[_syncControlsHold] 按住它）。移动端
      // 的续命信号不会唤起已隐藏的控制条（手柄 / 键盘打开时），补一次点画面信号。
      if (_isDesktopVideoControls) {
        _pokeControlsVisible();
      } else if (!_mediaKitControlsVisible.value) {
        _videoSurfaceTapSignal.poke();
      }
      _focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
    } else {
      _closeEpisodeList();
    }
  }

  /// 关闭剧集轨道。**三条关闭路径的单一真相源**：面板头部 ×
  /// 按钮（[VideoEpisodePanel.onClose]）、Esc 键、控制条剧集按钮（后两者经
  /// [_toggleEpisodeList] 的关闭分支）都调它，避免「关闭副作用各写一份」分叉。关闭时
  /// 必须：隐藏列表（[_episodeListVisible]）、唤回控制条（[_pokeControlsVisible]）、把焦点
  /// 归还视频（[_focusOwnership]，否则键盘 / 手柄后续失焦）。
  void _closeEpisodeList() {
    _episodeListVisible.value = false;
    _pokeControlsVisible();
    _focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
  }

  /// 点剧集列表里某集：切到该集（复用 [_switchEpisode]）。换集后保持列表常驻（用户可
  /// 连续浏览/切集）；当前集高亮由面板按 currentIndex
  /// 自动跟随。
  void _handleEpisodeListTap(int index) {
    _pokeControlsVisible();
    _switchEpisode(index, intent: EpisodeStartIntent.listSelect);
  }

  /// 选集面板（横屏轨道与竖屏「选集」页签同一个 [VideoEpisodePanel]）的字号：
  /// 面板默认字号乘视频页自管的界面缩放（media_kit 控制层不吃全局「界面大小」，
  /// 见 [_videoUiScale]）。两种版式共用这一处，不各写一份数字。
  double get _episodePanelFontSize => 14 * _videoUiScale;

  /// 把内部集表示 [_PlaylistEpisodeRef] 解析成面板要的 [VideoEpisodeEntry]。
  ///
  /// 封面来源判断**不在这里手写分支**——统一走 [resolveMediaCoverImage]：本地集给
  /// `coverPath`、互联远端集给 `coverUrl` + 稳定缓存键，解析器按固定优先级出图。
  ///
  /// 取图顺序与合集选集页同一套（拍板 design-player-episode-rail-stills，复用
  /// [videoPanelEpisodeThumbCandidates] → `videoEpisodeThumbCandidates`）：用户手动
  /// 设置的封面 > 这一集的刮削剧照（[videoFileEpisodeStillImage]，本地文件优先、
  /// 其次远程 URL）> 自动截图 > 合集段回落；首选图加载失败依次回落
  /// （[VideoEpisodeEntry.coverFallbacks]）。未入库的远端集没有剧照，只有 host 封面。
  ///
  /// v68 Jellyfin 对齐三件套：
  /// * 集名：集级刮削集名优先（[_PlaylistEpisodeRef.displayTitle]），回落文件名；
  /// * 封面回退链的合集段：本集无图 → 合集 titleCard → backdrop
  ///   （Episode Primary → Series Thumb → Backdrop 的本仓版），此前直接掉到
  ///   灰色占位图标；
  /// * 看完/在看角标（Jellyfin played 勾）：轨道本就支持，把数据喂上。
  /// 旧单行 playlist 远端模型（`RemoteVideoEpisode`）不下发封面，全部图源皆空 →
  /// 返回 null，面板退回纯序号形态。
  ///
  /// 结果按输入身份 memo（见 [_episodePanelEntriesMemo]）：面板常驻在树里、页面
  /// 每次 setState 都重建它，不 memo 就是每帧对全部 N 集重跑正则 + 重建 provider。
  List<VideoEpisodeEntry> _episodePanelEntries() {
    final RemoteCoverFetcher? fetcher = _episodeCoverFetcher;
    final List<VideoEpisodeEntry>? memo = _episodePanelEntriesMemo;
    if (memo != null &&
        identical(_episodePanelEntriesEpisodes, _episodes) &&
        identical(_episodePanelEntriesFetcher, fetcher) &&
        identical(_episodePanelEntriesImages, _playlistCollectionImages) &&
        identical(_episodePanelEntriesStills, _playlistFileEpisodes) &&
        identical(_episodePanelEntriesCoverMeta, _playlistCoverMeta)) {
      return memo;
    }
    final ImageProvider? seriesFallback = _playlistSeriesFallbackCover();
    // 集号**整批**解析（BUG-2369）：逐个文件名解析在「不补零」的目录里会
    // 1..9 解不出、10.. 解得出，一半卡片掉回顺位号；整批交给解析器，解不出的
    // 由同目录兄弟文件差分补齐。键与下面查表口径必须一致。
    final List<String> numberKeys = <String>[
      for (final _PlaylistEpisodeRef e in _episodes)
        e.path.isNotEmpty ? e.path : e.title,
    ];
    // 频道自带台号，不从地址里解析（几千个频道的列表也不值得跑一遍正则）。
    final List<int?> numbers = _liveChannel
        ? List<int?>.filled(numberKeys.length, null)
        : parsedEpisodeNumbersOf(numberKeys);
    // 切了集的原盘分集按顺序跨盘编号，特典不编号（与合集详情页同口径，BUG-5391）。
    final List<int?> discOrdinals = _liveChannel
        ? numbers
        : discEpisodeOrdinalsOf(numberKeys);
    final Map<String, int?> numberByKey = <String, int?>{
      for (int i = 0; i < numberKeys.length; i++)
        numberKeys[i]: discOrdinals[i] ?? numbers[i],
    };
    final Map<String, CoverMeta>? coverMeta = _playlistCoverMeta;
    List<ImageProvider> thumbs(_PlaylistEpisodeRef e) {
      final String? uid = e.coverUid;
      // 入库的媒体服务器集有两路图：鉴权 URL 是集剧照，不能盖过手动封面。
      final bool fromLibrary = e.localCoverUid != null;
      return videoPanelEpisodeThumbCandidates(
        cover: resolveMediaCoverImage(
          kind: MediaKind.video,
          localPath: e.coverPath,
          remoteUrl: fromLibrary ? null : e.coverUrl,
          remoteFetcher: fetcher,
          remoteCacheKey: e.coverCacheKey,
        ),
        remoteStill: fromLibrary
            ? resolveMediaCoverImage(
                kind: MediaKind.video,
                remoteUrl: e.coverUrl,
                remoteFetcher: fetcher,
                remoteCacheKey: e.coverCacheKey,
              )
            : null,
        // 未入库的远端集没有封面来源表，host 封面就是唯一一张。
        coverIsUserChosen: uid == null
            ? false
            : switch (coverMeta) {
                null => null,
                final Map<String, CoverMeta> meta =>
                  meta[uid]?.origin.isUserChosen ?? false,
              },
        still: uid == null
            ? null
            : videoFileEpisodeStillImage(
                _playlistFileEpisodes[uid],
                positionMs: e.positionMs,
                localExists: _playlistStillExists.lookupOptional,
              ),
        seriesFallback: seriesFallback,
      );
    }

    VideoEpisodeEntry entryOf(_PlaylistEpisodeRef e) {
      final List<ImageProvider> images = thumbs(e);
      final List<VideoFileEpisodeStills> bound =
          _playlistFileEpisodes[e.coverUid] ?? const <VideoFileEpisodeStills>[];
      // 媒体服务器入库的集只有「作品名 S02E03 集名」这样的整串标题，集名在绑定的
      // 分集资料里。一个文件绑多集时没有单一集名，照旧用整串。
      final String boundTitle = bound.length == 1
          ? bound.single.title?.trim() ?? ''
          : '';
      final int runtimeMinutes = bound.fold<int>(
        0,
        (int sum, VideoFileEpisodeStills ep) => sum + (ep.runtimeMinutes ?? 0),
      );
      return VideoEpisodeEntry(
        title: e.displayTitle ?? (boundTitle.isEmpty ? e.title : boundTitle),
        runtimeMinutes: runtimeMinutes > 0 ? runtimeMinutes : null,
        // 角标集号取**文件名解析值**而非列表下标（BUG-1544）：缺集时下标必然
        // 说谎。远端集无路径 → 退回按标题解析；再解不出由卡片回落顺位号。
        // 播放列表的集号是列表顺位（[_PlaylistEpisodeRef.episodeNumber]），标题里的数字不是。
        episodeNumber:
            e.episodeNumber ??
            numberByKey[e.path.isNotEmpty ? e.path : e.title],
        // 季分组与合集详情页季 tab 同源（文件名纯函数，BUG-2520）：多季合集
        // 在播放器内也能切季，而不是一条混着 S01/S02/PV 的长轨道。
        // 本地集带着预先解析好的生效分栏（手动分栏 / 季集指定优先）。
        groupKey:
            e.sectionKey ??
            collectionGroupKeyForFilename(e.path.isNotEmpty ? e.path : e.title),
        cover: images.firstOrNull,
        coverFallbacks: images.skip(1).toList(growable: false),
        completed: e.completed,
        started: e.started,
        progress: e.progress,
        unavailable: e.unavailable,
      );
    }

    final List<VideoEpisodeEntry> entries = <VideoEpisodeEntry>[
      for (final _PlaylistEpisodeRef e in _episodes) entryOf(e),
    ];
    _episodePanelEntriesEpisodes = _episodes;
    _episodePanelEntriesFetcher = fetcher;
    _episodePanelEntriesImages = _playlistCollectionImages;
    _episodePanelEntriesStills = _playlistFileEpisodes;
    _episodePanelEntriesCoverMeta = _playlistCoverMeta;
    return _episodePanelEntriesMemo = entries;
  }

  /// 后台读选集面板取图链要的两份数据（拍板 design-player-episode-rail-stills）：
  /// 各本地集的分集剧照（一次批量查库，[FushiDatabase.getVideoFileEpisodeRows]，
  /// 与合集选集页同一份聚合 [videoFileEpisodeStillsByBook]）与封面来源表
  /// （[loadVideoCoverMetaByUid]）。两者并行读，落定后整体替换并重建；期间成员
  /// 列表已被换掉（[refs] 不再是 [_episodes]）则丢弃结果。
  Future<void> _loadPlaylistEpisodeThumbSources(
    List<_PlaylistEpisodeRef> refs,
  ) async {
    final List<String> uids = <String>[
      for (final _PlaylistEpisodeRef e in refs) ?e.coverUid,
    ];
    if (uids.isEmpty) return;
    final Future<Map<String, CoverMeta>> coverMeta = loadVideoCoverMetaByUid(
      'VideoFushiPage._loadPlaylistEpisodeThumbSources',
    );
    // 本方法以 unawaited 起跑：查库失败只让剧照一环缺席（面板照旧按截图 / 合集段
    // 取图），记诊断后继续，不让它变成未处理的异步异常。
    Map<String, List<VideoFileEpisodeStills>> stills =
        const <String, List<VideoFileEpisodeStills>>{};
    try {
      stills = videoFileEpisodeStillsByBook(
        await appModel.database.getVideoFileEpisodeRows(uids),
      );
    } on Object catch (error) {
      ErrorLogService.instance.logDiagnostic(
        'VideoFushiPage._loadPlaylistEpisodeThumbSources',
        error,
      );
    }
    final Map<String, CoverMeta> meta = await coverMeta;
    if (!mounted || !identical(_episodes, refs)) return;
    _rebuild(() {
      _playlistFileEpisodes = stills;
      _playlistCoverMeta = meta;
    });
  }

  /// 远端集封面（[_PlaylistEpisodeRef.coverUrl]）的取图器：来源后端的封面能力
  /// （网页档是站点取图器，远端流按来源客户端，见 [VideoPlaybackBackend.capability]）。
  /// 剧集面板与手机遥控选集（`_remoteEpisodeCover`）共用。
  RemoteCoverFetcher? get _episodeCoverFetcher => _streamBookEpisodes
      // 每集一本书的列表：远端封面是站点公开 CDN 上的缩略图（YouTube），与网页档同一个取图器。
      ? const WebVideoCoverFetcher()
      : _backend.capability<RemoteCoverFetcher>();

  /// 季 chip 文案：`s<N>` → 「第 N 季」；extras → 「PV·特典」（与合集详情页
  /// `_groupLabel` 同一套 i18n）。
  String _episodeSeasonLabel(String groupKey) {
    final String? channelGroup = _channelGroupLabels[groupKey];
    if (channelGroup != null) return channelGroup;
    final int? season = seasonNumberOfGroupKey(groupKey);
    return season == null
        ? t.collection_group_extras
        : t.collection_group_season(n: season);
  }

  /// 剧集卡封面回退链的合集段（v68）：原盘盘面图 → 合集带字横图 → 无字背景；
  /// 全缺 → null（面板占位图标）。整组只解析一次，面板 N 张卡共享同一 provider。
  ImageProvider? _playlistSeriesFallbackCover() {
    for (final MediaImageKind kind in const <MediaImageKind>[
      MediaImageKind.discArt,
      MediaImageKind.titleCard,
      MediaImageKind.backdrop,
    ]) {
      for (final MediaImageRow row in _playlistCollectionImages) {
        if (row.kind == kind.dbValue &&
            rootRegistry.localPathOrEmpty(row.path).isNotEmpty) {
          return resolveMediaCoverImage(
            kind: MediaKind.video,
            localPath: rootRegistry.localPathOrEmpty(row.path),
          );
        }
      }
    }
    return null;
  }

  /// 选集面板底边离画面底边的距离：正好落在播放条上方（与字幕避让同一个几何
  /// 来源）；小窗那一档没有播放条，只留 12。
  double get _episodePanelBottom => math.max(12, _videoBarBottomReserve());

  /// 剧集列表是浮在**播放条上方**的横向轨道：画面继续作为沉浸式背景，不把
  /// 16:9 视频挤成窄栏，字幕抬到面板上方（[_subtitleControlsBottomReserve]）。字幕跳转列表仍是 push-aside；两者沿用既有互斥状态。
  ///
  /// 隐藏态留在树里做 slide + fade，经 [FadingChromeGate] 保证不可见层不吃画面点击
  /// **且不可聚焦**（BUG-1301：旧实现只有 [IgnorePointer]，挡不住焦点遍历——手柄
  /// 浏览剧集卡片后关面板，焦点滞留在 opacity=0 的卡片 InkWell 上，焦点环在画面上
  /// 画出一个空框）。× / Esc / 控制条按钮仍全部经 [_closeEpisodeList]，关闭副作用不分叉。
  Widget _episodeOverlayPanel(bool visible) {
    // M3E：剧集轨道与设置侧板同一层播放器 chrome——无色相中性深色渐变底 +
    // 面板中性主题（季 chip、卡片文字读白前景，强调色仍是 app 主色）；Apple /
    // 墨水屏照旧跟页面主题。
    final ColorScheme cs = VideoPanelSkin.of(
      context,
    ).panelScheme(_videoChromeColorScheme(context));
    // M3E 进出场：透明度走 effects 弹簧（不过冲），位移 + 轻微缩放走 spatial
    // 弹簧（带一点回弹）；墨水屏 / 减弱动态效果下 token 时长归零，瞬时到位。
    final FushiMotionScheme motion = context.fushiMotion;
    final double bottom = _episodePanelBottom;
    // 定位层铺满播放条以上的区域只为拿到可用高度（面板再让出顶栏，横屏手机上缩小
    // 剧照而不是压住顶栏）；它自己不吃指针，命中的只有面板。
    return PositionedDirectional(
      start: 0,
      end: 0,
      top: 0,
      bottom: bottom,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints box) => Align(
          alignment: Alignment.bottomCenter,
          child: FadingChromeGate(
            visible: visible,
            duration: motion.effectsDefault.duration,
            curve: motion.effectsDefault.curve,
            child: AnimatedSlide(
              offset: visible ? Offset.zero : const Offset(0, 0.14),
              duration: motion.spatialDefault.duration,
              curve: motion.spatialDefault.curve,
              child: AnimatedScale(
                scale: visible ? 1 : 0.97,
                alignment: Alignment.bottomCenter,
                duration: motion.spatialDefault.duration,
                curve: motion.spatialDefault.curve,
                child: SafeArea(
                  top: false,
                  bottom: false,
                  child: FushiHeightReporter(
                    onHeight: (double height) {
                      if (!mounted || _episodePanelHeight == height) return;
                      _rebuild(() => _episodePanelHeight = height);
                    },
                    // 手柄重设计 P3：轨道打开即把焦点领进面板（关闭还给页面焦点），
                    // D-pad 才能选集——本面板常驻挂载靠 FadingChromeGate 显隐，认领
                    // 必须跟 visible 边沿走而非挂载。
                    child: _withSidePanelOpaqueCursor(
                      PanelFocusScope(
                        visible: visible,
                        restoreFocus: () => _focusOwnership.reclaim(
                          FocusReclaimCause.overlayClosed,
                        ),
                        child: VideoM3ePanelTheme(
                          child: VideoEpisodePanel(
                            key: const ValueKey<String>('video-episode-panel'),
                            episodes: _episodePanelEntries(),
                            currentIndex: _currentEpisode,
                            onTapEpisode: _handleEpisodeListTap,
                            onClose: _closeEpisodeList,
                            colorScheme: cs,
                            title: _episodeListTitle,
                            emptyHint: _episodeListEmptyHint,
                            seasonLabelOf: _episodeSeasonLabel,
                            fontSize: _episodePanelFontSize,
                            visible: visible,
                            allowNumberGrid: !_liveChannel,
                            maxHeight: math.max(
                              0,
                              box.maxHeight - _subtitleControlsTopReserve(),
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
    );
  }

  // BUG-1301 note: 上面的 [FadingChromeGate] 同时承担旧 IgnorePointer + AnimatedOpacity
  // 的职责（少一层嵌套），几何与动画时序不变。

  /// 远端换集在途 OSD：居中「转圈 + 阶段文案 + 网络读取速度」，只在
  /// [_remoteSwitchPhase] 非 null 时渲染，纯展示套 [IgnorePointer]（控制条照常可点，
  /// 用户随时能再切别的集 / 退出）。窗口 / 全屏复用（挂在同一 controls Stack）。
  Widget _buildRemoteSwitchOverlay() {
    final ColorScheme cs = _videoChromeColorScheme(context);
    return Positioned.fill(
      child: IgnorePointer(
        child: ValueListenableBuilder<_VideoLoadPhase?>(
          valueListenable: _remoteSwitchPhase,
          builder: (BuildContext _, _VideoLoadPhase? phase, __) {
            if (phase == null) return const SizedBox.shrink();
            final double scale = _videoUiScale;
            final ValueListenable<double?>? speed = _networkReadSpeedOf(
              _controller,
            );
            final EdgeInsets padding = EdgeInsets.symmetric(
              horizontal: 20 * scale,
              vertical: 16 * scale,
            );
            Widget content(Color color) => Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                SizedBox(
                  width: 32 * scale,
                  height: 32 * scale,
                  child: FushiCircularProgressIndicator(color: color),
                ),
                SizedBox(height: 12 * scale),
                Text(
                  _loadingPhaseLabel(phase),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14 * scale, color: color),
                ),
                if (speed != null)
                  Padding(
                    padding: EdgeInsets.only(top: 6 * scale),
                    child: VideoReadSpeedLabel(
                      readSpeed: speed,
                      color: color.withValues(alpha: 0.8),
                    ),
                  ),
              ],
            );
            return Center(
              child: KeyedSubtree(
                key: const ValueKey<String>('video-remote-switch-overlay'),
                child: FushiSkinSwitch(
                  apple: (BuildContext context) => VideoGlassHud(
                    radius: 12,
                    padding: padding,
                    child: content(videoChromeNeutralForeground),
                  ),
                  material: (BuildContext context) => Container(
                    padding: padding,
                    decoration: BoxDecoration(
                      color: _osdSurfaceColor(cs),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: content(_osdTextColor(cs)),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 自动连播倒计时 overlay（TODO-639）。一集播完且自动连播开关开着时，画面右下角弹出
  /// 「N 秒后播放下一集」+「取消」可点按钮；点取消调 [_cancelAutoAdvanceCountdown] 停在
  /// 本集。**不**套 [IgnorePointer]（取消按钮必须可点），与纯展示的 [_buildOsdOverlay]
  /// 区分；非倒计时态渲染零尺寸、不拦截画面手势。窗口 / 全屏复用（挂在同一 controls
  /// Stack，与 OSD 同源）。
  Widget _buildAutoAdvanceOverlay() {
    final ColorScheme cs = _videoChromeColorScheme(context);
    // 倒计时卡底部避让从进度条真实几何推导（UI 巡检 PR-4）：与章节刻度层同源的
    // [videoSeekBarTrackBand]（tickHeight 取轨道高 → band 顶缘 = 轨道上缘），卡片
    // 底缘 = 轨道上缘 + 16×缩放 呼吸间距——此前固定 88 不吃 [_videoUiScale] 也不
    // 吃系统 inset，缩放 >1 或手势导航高 inset 时压进进度条 / 按钮条。
    final ({double bottom, double height}) band = videoSeekBarTrackBand(
      trackCenter: _videoSeekBarTrackCenter,
      tickHeight: _videoSeekBarTrackHeight * _controlsDensityScale,
    );
    final double countdownBottom =
        band.bottom + band.height + 16 * _videoUiScale;
    return Positioned(
      right: 0,
      bottom: 0,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.only(right: 16, bottom: countdownBottom),
          child: ValueListenableBuilder<int?>(
            valueListenable: _autoAdvanceCountdownNotifier,
            builder: (BuildContext _, int? seconds, __) {
              if (seconds == null) return const SizedBox.shrink();
              Widget content(Color color) => Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    FushiIcon(
                      Icons.playlist_play_outlined,
                      size: 18,
                      color: color,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      t.video_auto_play_next_countdown(seconds: seconds),
                      style: TextStyle(color: color, fontSize: 14, height: 1.2),
                    ),
                    const SizedBox(width: 8),
                    FushiTextButton(
                      onPressed: _cancelAutoAdvanceCountdown,
                      style: TextButton.styleFrom(
                        foregroundColor: color,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                      ),
                      child: Text(t.video_auto_play_next_cancel),
                    ),
                  ],
                ),
              );
              return FushiSkinSwitch(
                apple: (BuildContext context) => VideoGlassHud(
                  padding: EdgeInsets.zero,
                  child: content(videoChromeNeutralForeground),
                ),
                material: (BuildContext context) => Material(
                  color: _osdSurfaceColor(cs),
                  borderRadius: BorderRadius.circular(8),
                  clipBehavior: Clip.antiAlias,
                  child: content(_osdTextColor(cs)),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
