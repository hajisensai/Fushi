part of '../video_fushi_page.dart';

/// 在线视频后台制卡 / 看完再制卡的页面侧（见 [VideoOnlineMiningMode]）：在途计数、
/// 待制卡计数、右上角角标、待制卡列表、离开页面时统一写入。
///
/// 字段（[_minesInFlight] / [_stagedMineCount] / [_backgroundMineJobs]）留在主壳——
/// extension 不能带字段；这里只放方法，与其余 part 同一范式。
extension _VideoMineQueuePart on _VideoFushiPageState {
  /// 暂存队列（`<support>/video_mine_queue`）。不在 initState 同步取：support 目录与
  /// 数据库都要等 AppModel 初始化。
  Future<VideoMineQueue> _videoMineQueue() async {
    final Directory support = await AppPaths.supportRootDirectory();
    return VideoMineQueue(
      db: appModel.database,
      root: Directory(AppStorageArea.videoMineQueue.pathUnder(support.path)),
    );
  }

  /// 重读本视频的待制卡数（待写入 + 写入失败）。best-effort：未初始化的最小宿主
  /// （smoke / widget 测试没有 AppModel）直接当 0。
  Future<void> _refreshStagedMineCount() async {
    // 网页档的待制卡是 web_mine_queue（等内置档重放），不是看完再制卡的暂存。
    await _driver.refreshStagedMineCount();
  }

  /// 本机播放器的待制卡暂存数。
  Future<void> _refreshPlayerStagedMineCount() async {
    try {
      final VideoMineQueue queue = await _videoMineQueue();
      final int count = await queue.openCount(_activeBookUid);
      if (mounted) _stagedMineCount.value = count;
    } catch (_) {}
  }

  /// 一张卡进了待制卡列表（看完再制卡的「成功」）。
  Future<void> _onVideoMineStaged() async {
    await _refreshStagedMineCount();
    if (!mounted) return;
    _showOsd(
      t.video_mine_staged(count: _stagedMineCount.value),
      icon: Icons.playlist_add_check,
    );
  }

  /// 登记一个后台制卡任务：在途计数 +1，结束 -1；异常报 OSD 并记日志（不能静默——
  /// 弹窗早就关了，失败只剩这里能告诉用户）。[retry] 非空时结果卡带「重试」
  /// （反馈 OeS0m8tLHc）。
  void _trackBackgroundMine(Future<void> job, {VoidCallback? retry}) {
    _minesInFlight.value++;
    late final Future<void> tracked;
    tracked = job
        .catchError((Object error, StackTrace stack) {
          try {
            ErrorLogService.instance.log(
              'mineVideoCard.background',
              error,
              stack,
            );
          } catch (_) {}
          final String message = t.card_export_failed_detail(reason: '$error');
          if (retry != null) {
            _showMineOsd(message, MineToastStatus.failed, retry: retry);
          } else {
            _showOsd(message, severity: ToastSeverity.error);
          }
        })
        .whenComplete(() {
          _backgroundMineJobs.remove(tracked);
          if (mounted && _minesInFlight.value > 0) _minesInFlight.value--;
        });
    _backgroundMineJobs.add(tracked);
  }

  /// 把本视频的待制卡全部写入 Anki。
  Future<VideoMineCommitSummary> _commitStagedMines({
    void Function(int done, int total)? onProgress,
  }) async {
    final VideoMineQueue queue = await _videoMineQueue();
    // 跨了 async gap：页面可能已经关了，不能再 `ref.read`（见 [_providerContainer]）。
    final BaseAnkiRepository repo = _providerContainer.read(
      ankiRepositoryProvider,
    );
    final VideoMineCommitSummary summary = await queue.commitAll(
      bookUid: _activeBookUid,
      repo: repo,
      // 待制卡列表的「全部写入」：用户明说要写，之前失败的一并重试。
      retryFailed: true,
      onProgress: onProgress,
    );
    await _refreshStagedMineCount();
    return summary;
  }

  /// 打开待制卡列表。
  Future<void> _openVideoMineQueue() async {
    // await 之前先抓住 element：unmount 之后再取 `this.context` 本身就会抛，而抓住的
    // element 在卸载后 `mounted` 只返回 false。
    final BuildContext context = this.context;
    final VideoMineQueue queue = await _videoMineQueue();
    if (!context.mounted) return;
    final VideoMineCommitSummary? summary = await showVideoMineQueueDialog(
      context: context,
      queue: queue,
      bookUid: _activeBookUid,
      commit: (void Function(int done, int total) onProgress) =>
          _commitStagedMines(onProgress: onProgress),
      onChanged: () => unawaited(_refreshStagedMineCount()),
    );
    await _refreshStagedMineCount();
    if (summary != null) _showCommitSummary(summary);
  }

  void _showCommitSummary(VideoMineCommitSummary summary) {
    _showOsd(
      videoMineCommitMessage(summary),
      prominent: true,
      severity: videoMineCommitSeverity(summary),
    );
  }

  /// 离开播放页 = 看完了：等在途的暂存任务收尾，再把本视频的待制卡统一写入。
  ///
  /// 在 [dispose] 里调用：此时 element 已经 deactivated，**不能** `ref.read`（见
  /// [_providerContainer]），Anki 后端从 [didChangeDependencies] 抓住的 container 读；
  /// 后面的异步链不再碰本页状态，结果由 [commitStagedVideoMinesAfterExit] 报（OSD 随
  /// 页面没了）。什么都没有就什么都不做。
  void _flushStagedMinesOnExit() {
    final List<Future<void>> inFlight = List<Future<void>>.of(
      _backgroundMineJobs,
    );
    if (_stagedMineCount.value == 0 && inFlight.isEmpty) return;
    // 网页档的角标数是重放队列（留给内置档），退页不提交任何东西。
    if (!_driver.commitsStagedMinesOnExit) return;
    final String bookUid = _activeBookUid;
    final BaseAnkiRepository repo;
    try {
      repo = _providerContainer.read(ankiRepositoryProvider);
    } on Exception catch (error, stack) {
      // 不静默：这里失败 = 这批待制卡本次没写（行还在，下次进页可写）。dispose 不能
      // 因此中断，所以记日志后返回。
      ErrorLogService.instance.log('mineVideoCard.flushStaged', error, stack);
      return;
    }
    commitStagedVideoMinesAfterExit(
      queue: _videoMineQueue(),
      bookUid: bookUid,
      repo: repo,
      inFlight: inFlight,
    );
  }

  /// 右上角角标：后台制卡在途时转圈 +「正在制卡 N」，有待制卡时显示「待制卡 N」、
  /// 点开列表。两者都没有时零尺寸。只有角标本身吃点击（外层 [Align] 不命中空白处），
  /// 且不抢键盘焦点——播放页的快捷键焦点归属不因它变化。窗口与全屏共用（监听 notifier，
  /// 与 OSD 同源）。
  /// 「循环当前句」常驻标记（Ix4j5SKUth）：右上角、与制卡队列角标同一锚点，角标在时
  /// 让到它下面一格。点它关闭循环。
  Widget _buildLoopCueBadgeOverlay(VideoPlayerController controller) {
    return Positioned.fill(
      child: SafeArea(
        child: AnimatedBuilder(
          animation: Listenable.merge(<Listenable>[
            controller.loopCurrentCueListenable,
            _minesInFlight,
            _stagedMineCount,
          ]),
          builder: (BuildContext context, _) {
            final bool mineBadgeShown =
                _minesInFlight.value > 0 || _stagedMineCount.value > 0;
            final ColorScheme cs = _videoChromeColorScheme(context);
            // 跟着顶栏显隐上下（[_followTopChrome]）；制卡队列角标在时让到它下面一格。
            return _followTopChrome(
              (BuildContext context, double top) => Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: EdgeInsets.only(
                    right: 16,
                    top: top + (mineBadgeShown ? 40 * _videoUiScale : 0),
                  ),
                  child: VideoLoopCueBadge(
                    active: controller.loopCurrentCue,
                    label: t.video_loop_cue_badge_label,
                    tooltip: t.video_loop_cue_badge_tooltip,
                    onTap: () => controller.setLoopCurrentCue(false),
                    surfaceColor: _osdSurfaceColor(cs),
                    textColor: _osdTextColor(cs),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildMineQueueBadgeOverlay() {
    return Positioned.fill(
      child: SafeArea(
        child: AnimatedBuilder(
          animation: Listenable.merge(<Listenable>[
            _minesInFlight,
            _stagedMineCount,
          ]),
          builder: (BuildContext context, _) {
            final int inFlight = _minesInFlight.value;
            final int staged = _stagedMineCount.value;
            if (inFlight == 0 && staged == 0) return const SizedBox.shrink();
            final ColorScheme cs = _videoChromeColorScheme(context);
            // 网页档的角标是重放队列：点一下逐句重放落卡。「画质优先」档的帧截不到，重放要换到
            // 可截图的「制卡优先」——就是这里的提示（拍板 cbKi3PN0G7-r2）。
            final String label = staged == 0
                ? t.video_mine_in_progress(count: inFlight)
                : _driver.stagedMineBadge(staged);
            final VoidCallback? onTap = staged > 0
                // 网页档：切到可捕获的内置档逐句重放落卡。
                ? () => unawaited(_driver.openStagedMines())
                : null;
            Widget content(Color color) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (inFlight > 0)
                    SizedBox.square(
                      dimension: 14,
                      child: FushiCircularProgressIndicator(
                        strokeWidth: 2,
                        color: color,
                      ),
                    )
                  else
                    FushiIcon(Icons.playlist_add_check, size: 16, color: color),
                  const SizedBox(width: 6),
                  Text(label, style: TextStyle(color: color)),
                ],
              ),
            );
            return _followTopChrome(
              (BuildContext context, double top) => Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: EdgeInsets.only(right: 16, top: top),
                  child: KeyedSubtree(
                    key: const ValueKey<String>('video-mine-queue-badge'),
                    child: FushiSkinSwitch(
                      apple: (BuildContext context) => VideoGlassHud(
                        padding: EdgeInsets.zero,
                        child: onTap == null
                            ? content(videoChromeNeutralForeground)
                            : ExcludeFocus(
                                child: FushiPlainButton(
                                  onPressed: onTap,
                                  borderRadius: const BorderRadius.all(
                                    Radius.circular(999),
                                  ),
                                  child: content(videoChromeNeutralForeground),
                                ),
                              ),
                      ),
                      material: (BuildContext context) => Material(
                        color: _osdSurfaceColor(cs),
                        shape: const StadiumBorder(),
                        child: InkWell(
                          customBorder: const StadiumBorder(),
                          canRequestFocus: false,
                          onTap: onTap,
                          child: content(_osdTextColor(cs)),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
