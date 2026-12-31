// GENERATED-NOTE: extracted from video_fushi_page.dart (TODO-590 batch1).
part of '../video_fushi_page.dart';

/// 弹幕域页面胶水层（#5572 Batch 1）：状态、加载、过滤、样式、搜索与手动绑定已全部
/// 收口到独立的 [VideoDanmakuController]（`lib/src/media/video/video_danmaku_controller.dart`），
/// 本 part 只负责把播放页的会话身份、远端指纹能力与侧栏/OSD 反馈桥接给控制器。
extension _VideoDanmaku on _VideoFushiPageState {
  /// 远端流播时弹幕的来源（BUG-3614）：远端视频 id + host 侧集下标。来源不能算
  /// 弹弹play 指纹（[RemoteVideoDanmakuKeyFetch] 之外的媒体服务器 / 云盘 / 在线源）
  /// 或不是远端 → null，与改动前一样没有弹幕。
  ({String id, HostEpisodeIndex episodeIndex})? get _remoteDanmakuTarget =>
      _remoteDanmakuTargetOf(_episodeSlot.current);

  /// 同 [_remoteDanmakuTarget]，集序号取 [session] 那一程的（异步路径 await 之后用）。
  ({String id, HostEpisodeIndex episodeIndex})? _remoteDanmakuTargetOf(
    VideoEpisodeSession session,
  ) {
    final String? id = _driver.sourceItemId;
    if (id == null ||
        _backend.capability<RemoteVideoDanmakuKeyFetch>() == null) {
      return null;
    }
    // host 集序号只有一处来源：这一程的身份（[RemoteVideoPlaybackBackend.episodeIdentity]，与取流同一份）。
    return (id: id, episodeIndex: _hostEpisodeIndexOf(session));
  }

  /// 弹弹play 选集记忆的键。本地沿用 [_activeBookUid]；远端按「成员 id + 集下标」
  /// 分开记——合集连播里 [_activeBookUid] 恒是起播那一集，按它记会让整部剧共用
  /// 同一集的弹幕。
  String get _danmakuEpisodeUid => _danmakuEpisodeUidOf(_episodeSlot.current);

  /// [session] 那一程的弹弹play 选集记忆键（异步路径 await 之后用）。
  String _danmakuEpisodeUidOf(VideoEpisodeSession session) {
    final ({String id, HostEpisodeIndex episodeIndex})? remote =
        _remoteDanmakuTargetOf(session);
    if (remote == null) return _activeBookUid;
    return remote.episodeIndex == HostEpisodeIndex.single
        ? remote.id
        : '${remote.id}#${remote.episodeIndex.value}';
  }

  /// 弹幕是否有来源：本地文件，或能向 host 取指纹的远端流（控制条据此显示开关）。
  bool get _hasDanmakuSource =>
      _currentVideoPath != null || _remoteDanmakuTarget != null;

  Future<void> _loadDanmakuForVideo(String? videoPath) async {
    final VideoEpisodeTask seq = _episodeSlot.beginTask(
      VideoEpisodeTaskKind.danmakuLoad,
    );
    final ({String id, HostEpisodeIndex episodeIndex})? remote =
        videoPath == null ? _remoteDanmakuTarget : null;
    final RemoteVideoDanmakuKeyFetch? keyFetch = videoPath == null
        ? _backend.capability<RemoteVideoDanmakuKeyFetch>()
        : null;
    await _danmakuController.loadForVideo(
      videoPath: videoPath,
      episodeUid: _danmakuEpisodeUid,
      remoteKeyOf: remote != null && keyFetch != null
          ? () => keyFetch.remoteVideoDanmakuKey(
              remote.id,
              episodeIndex: remote.episodeIndex,
            )
          : null,
      isCurrent: () => seq.isCurrent && mounted,
    );
  }

  void _clearDanmakuForCurrentVideo() {
    _episodeSlot.cancelTask(VideoEpisodeTaskKind.danmakuLoad);
    _danmakuControllerField?.clear();
  }

  /// 经控制器落盘，写完按生效值清空可见集或通知 overlay；这里不加载弹幕：加载由
  /// [_syncDanmakuPrefs] 响应生效键统一做，手动开关与切配置走同一条路，不会各加载一遍。
  Future<void> _setVideoDanmakuEnabled(bool value) =>
      _danmakuController.setEnabled(value);

  /// 同 [_setVideoDanmakuEnabled]：经控制器落盘并通知，加载同样交给 [_syncDanmakuPrefs]。
  Future<void> _setVideoDanmakuOnlineEnabled(bool value) =>
      _danmakuController.setOnlineEnabled(value);

  Future<void> _setVideoDanmakuMaxActive(int value) async {
    await _danmakuController.setMaxActive(value);
    if (!mounted) return;
    _rebuild(() {});
  }

  /// TODO-1376：拖动中即时预览样式（不落盘），仅更新内存态让 overlay 实时变化。
  void _previewVideoDanmakuStyle(VideoDanmakuStyle style) {
    if (!mounted) return;
    _danmakuController.previewStyle(style);
  }

  /// TODO-1376：提交并持久化弹幕样式（拖动结束时）。
  Future<void> _setVideoDanmakuStyle(VideoDanmakuStyle style) async {
    await _danmakuController.commitStyle(style);
  }

  /// TODO-1376：保存屏蔽规则原文并重算可见弹幕（即改即生效）。
  Future<void> _setVideoDanmakuBlockRules(String rulesText) =>
      _danmakuController.setBlockRules(rulesText);

  /// 面板提交与切配置共用生效键通知。样式与规则由控制器按当前生效值重读；总开关与
  /// 在线开关要用本页的集身份重新加载，所以留在这里。
  void _syncDanmakuPrefs(Set<String> keys) {
    if (keys.contains('video_danmaku_style')) {
      _danmakuControllerField?.syncStyle();
    }
    if (keys.contains('video_danmaku_block_rules')) {
      _danmakuControllerField?.syncBlockRules();
    }
    // 规则先更新，重新加载的弹幕才按新规则过滤。
    if (keys.contains('video_danmaku_enabled') ||
        keys.contains('video_danmaku_online_enabled')) {
      if (_prefs.videoDanmakuEnabled) {
        unawaited(_loadDanmakuForVideo(_currentVideoPath));
      } else {
        _clearDanmakuForCurrentVideo();
      }
      // 控制条上的弹幕按钮不监听控制器，图标与提示要跟着开关换。
      _rebuild(() {});
    }
  }

  /// TODO-1376：打开手动搜索/选集侧栏（自动匹配失败或匹配错集时的兜底入口）。
  void _openDanmakuManualMatch() {
    _showVideoSidePanel(_VideoSidePanelKind.danmakuMatch);
  }

  /// 手动搜索候选集（弹弹play `searchEpisodes`）。
  Future<DandanplaySearchResult> _searchDanmakuEpisodes(String keyword) =>
      _danmakuController.searchEpisodes(keyword);

  /// 用户选定某集 → 交 [VideoDanmakuController.bindEpisode] 拉取与落盘，本页只处理
  /// 任务作废、收起侧栏与 OSD 反馈。
  ///
  /// 「仍在播这一集」按选集记忆键比，不按这一程比：同一集换档 / 换线路 / 断流重载会续
  /// 一程新的会话，用户看的还是这一集，绑定照样要生效。
  Future<void> _bindDanmakuEpisode(DandanplaySearchEpisode episode) async {
    final String episodeUid = _danmakuEpisodeUid;
    final VideoDanmakuBindResult outcome = await _danmakuController.bindEpisode(
      episode,
      episodeUid: episodeUid,
      isCurrent: () => mounted && _danmakuEpisodeUid == episodeUid,
    );
    if (!mounted) return;
    switch (outcome.status) {
      case VideoDanmakuBindStatus.stale:
        return;
      case VideoDanmakuBindStatus.networkError:
      case VideoDanmakuBindStatus.serverError:
        _showOsd(
          outcome.status == VideoDanmakuBindStatus.networkError
              ? t.video_danmaku_manual_network_error
              : t.video_danmaku_manual_bind_server_error,
          icon: Icons.error_outline,
          severity: ToastSeverity.error,
        );
        return;
      case VideoDanmakuBindStatus.exception:
        _showOsd(
          t.video_danmaku_manual_bind_failed,
          icon: Icons.error_outline,
          severity: ToastSeverity.error,
        );
        return;
      case VideoDanmakuBindStatus.bound:
        _episodeSlot.cancelTask(VideoEpisodeTaskKind.danmakuLoad);
        _hideVideoSidePanel();
        _rebuild(() {});
        if (outcome.commentCount == 0) {
          _showOsd(
            t.video_danmaku_manual_bind_empty,
            icon: Icons.info_outline,
            severity: ToastSeverity.info,
          );
        }
    }
  }

  /// 手动匹配的初始关键词：本地文件名；远端流播没有本地路径，用 host 下发的文件名
  /// （旧 host 没有就用标题——标题不是文件名，不去「扩展名」）。
  String _danmakuManualMatchKeyword() {
    final String? path = _currentVideoPath;
    if (path != null) return p.basenameWithoutExtension(path);
    return _driver.danmakuMatchKeyword;
  }

  /// 手动匹配侧栏内容：以当前视频文件名为初始关键词，注入搜索/绑定回调。
  Widget _buildDanmakuMatchSidePanel() {
    // 配色读侧栏表面**内部**的主题（M3E = 面板中性深色主题），不是页面主题。
    return Builder(
      builder: (BuildContext panelContext) => DanmakuManualMatchPanel(
        initialKeyword: _danmakuManualMatchKeyword(),
        colorScheme: Theme.of(panelContext).colorScheme,
        onSearch: _searchDanmakuEpisodes,
        onEpisodeSelected: _bindDanmakuEpisode,
      ),
    );
  }
}
