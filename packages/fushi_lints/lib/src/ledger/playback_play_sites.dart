import 'ledger.dart';

/// `fushi_playback_play_sites` 的账。规则说明见
/// `lib/src/rules/playback_play_sites.dart`。
///
/// 作用域是整个 `fushi/lib/`：任何文件里调用标了 `@startsPlayback` 的方法（控制器、
/// 输出后端端口、hold set 的续播出口……）或第三方播放器的出声 API（media_kit
/// `Player.play` / `playOrPause` / `open`、just_audio `AudioPlayer.play`），都按
/// 「文件 × 被调的方法」登记数量。
/// 替临时暂停续播的（查词、对话框、进后台、遥控查词、系统音频打断……）不许自己调，
/// 要加一个 `PlaybackHoldReason`、入口 acquire、出口 release；只有交给 hold set 的
/// 适配与用户 / 遥控的显式播放能出现在这里。控制器自己的实现文件（内部互调）不计数。
abstract final class PlaybackPlaySites {
  static const String ruleName = 'fushi_playback_play_sites';

  static const String _video = 'VideoPlayerController';
  static const String _discMenuExt = 'VideoDiscMenuController';
  static const String _audiobook = 'AudiobookPlayerController';
  static const String _music = 'MusicPlayerEngine';
  static const String _manga = 'MangaAudioPlaybackDriver';
  static const String _mangaPort = 'MangaAudioPlayerPort';

  static const String videoPlay = '$_video.play';
  static const String videoLoad = '$_video.load';
  static const String videoResume = '$_video.resumePlayback';
  static const String videoPlayOrPause = '$_video.playOrPause';
  static const String videoToggle = '$_video.togglePlayPause';
  static const String videoReplayCueThenPause =
      '$_video.replayCurrentCueThenPause';
  static const String videoReplayCue = '$_video.replayCue';
  static const String videoPlayRange = '$_video.playRangeMs';
  static const String videoPreviewRange = '$_video.previewRangeMs';
  static const String videoPlayFromCue = '$_video.playFromCue';
  static const String videoDiscNavigation = '$_discMenuExt.discNavigation';
  static const String videoDiscMenuKey = '$_discMenuExt.discMenuKey';
  static const String videoDiscClick = '$_discMenuExt.clickDiscMenu';
  static const String discRemoteMenuKey = 'VideoDiscRemoteControl.discMenuKey';
  static const String videoPlayFromPreviousCue = '$_video.playFromPreviousCue';
  static const String audiobookPlay = '$_audiobook.play';
  static const String audiobookToggle = '$_audiobook.togglePlayPause';
  static const String audiobookPlayCueOnce = '$_audiobook.playCueOnce';
  static const String audiobookPlayCueAndContinue =
      '$_audiobook.playCueAndContinue';
  static const String audiobookReplayCue = '$_audiobook.replayCurrentCue';
  static const String audiobookPlayRange = '$_audiobook.playRange';
  static const String audiobookReplaceStreamSources =
      '$_audiobook.replaceStreamSources';
  static const String musicPlay = '$_music.play';
  static const String musicPlayQueue = '$_music.playQueue';
  static const String musicToggle = '$_music.togglePlayPause';
  static const String musicPlayNext = '$_music.playNext';
  static const String musicAddToQueue = '$_music.addToQueue';
  static const String musicSkipNext = '$_music.skipNext';
  static const String musicSkipPrevious = '$_music.skipPrevious';
  static const String musicJumpTo = '$_music.jumpTo';
  static const String musicAppendToQueue = '$_music.appendToQueue';
  static const String mangaPlay = '$_manga.play';
  static const String mangaToggle = '$_manga.togglePlayPause';
  static const String mangaPlayFromLine = '$_manga.playFromLine';
  static const String mangaPortPlay = '$_mangaPort.play';
  static const String webPagePlay = '_WebVideoFushiPageState._play';
  static const String mediaKitPlay = 'Player.play';
  static const String mediaKitPlayOrPause = 'Player.playOrPause';
  static const String mediaKitOpen = 'Player.open';
  static const String justAudioPlay = 'AudioPlayer.play';
  static const String clipPlay = 'ClipAudioPlayer.play';
  static const String clipToggle = 'ClipAudioPlayer.toggle';
  static const String musicBackendPlay = 'MusicOutputBackend.play';
  static const String holdTargetResume = 'PlaybackHoldTarget.resume';

  // 端口 / 接口上会出声的声明（实现经它分派出声，见规则文档「接口分派」）与经内部调用
  // 出声、补了标记的控制器方法。
  static const String videoLoadWeb = '$_video.loadWeb';
  static const String audiobookOnReaderPageBounds =
      '$_audiobook.onReaderPageBounds';
  static const String musicBackendOpenPair = 'MusicOutputBackend.openPair';
  static const String crossfadeOpenIncoming =
      'MusicCrossfadeInstance.openIncoming';
  static const String quickActionExecute = 'QuickAction.executeAction';
  static const String mangaLookupResume = 'MangaLookupPausable.resume';
  static const String videoMediaSessionPlay = 'VideoMediaSessionTarget.play';
  static const String musicCtlPlay = 'MusicCtlPlayer.play';
  static const String musicCtlPlayQueue = 'MusicCtlPlayer.playQueue';
  static const String musicCtlSkipNext = 'MusicCtlPlayer.skipNext';
  static const String musicCtlSkipPrevious = 'MusicCtlPlayer.skipPrevious';
  static const String musicCtlJumpTo = 'MusicCtlPlayer.jumpTo';
  static const String readerCueChanged =
      'ReaderAudiobookView.onReaderCueChanged';
  static const String readerRemoteGoToPercent =
      'ReaderSessionRemote.goToBookPercent';
  static const String readerCompanionCommand =
      'ReaderCompanionPage.runReaderCommand';
  static const String controllerLookupExited =
      'ControllerLookupTarget.onModeExited';
  static const String srsClipPlay = 'SrsCardVideoPlayer.play';
  static const String srsHandlePlayFromStart =
      'SrsCardVideoHandle.playFromStart';
  static const String videoTestHookPlay = 'VideoFushiTestHooks.debugPlay';
  static const String videoRemotePlay = 'VideoPlaybackRemote.play';
  static const String videoRemoteToggle = 'VideoPlaybackRemote.toggle';
  static const String videoCompanionReplay =
      'VideoCompanionPage.replayLineThenPause';
  static const String videoDriverOpenFavoriteEpisode =
      '_VideoPlaybackDriver.openFavoriteEpisodeInPage';
  static const String webMineReplayPlay = 'WebMineReplayHost.play';
  static const String companionLibraryOpen = 'CompanionLibraryData.open';
  static const String companionNowPlayingToggle =
      'CompanionNowPlayingSource.toggle';

  /// 标记集合没闭合：控制器实现文件里（内部互调不计数）一个非私有方法直接或经
  /// 私有 helper 让媒体出声却没标 `@startsPlayback`；或一个带标记的方法覆写的声明
  /// 没标（经接口类型调用就漏数）。不吃豁免。
  static const String unmarkedStarter = 'unmarkedStarter';

  /// 播放意图没核实住：带 `@playIntentState` 的状态被写进了可能在没出声时为真的值
  /// （不是 false / 自己的播放意图 / 所在调用的出声开关 / 播放器报的状态，又不在确定
  /// 出声之后、也不在 `@startsPlayback` 方法体里），或被标的 getter 由这类值组成；或
  /// 变真之后不回落（从不写回 false、播放态转移点上没和同对象别的被标字段一起
  /// 回落）——出声开关的豁免建在它上面，信错了就是没人数的出声
  /// 调用。不吃豁免。
  static const String intentState = 'intentState';

  /// 出声开关没核实住：带 `@playbackGate` 形参的函数里有出声调用既没把开关原样传下去、
  /// 也没包在开关（或本对象播放意图）为真的分支里——开关关着的调用不计数，开关不灵
  /// 就是没人数的出声。不吃豁免。
  static const String gateContract = 'gateContract';

  static const Set<String> _all = <String>{
    videoPlay,
    videoLoad,
    videoResume,
    videoPlayOrPause,
    videoToggle,
    videoReplayCueThenPause,
    videoReplayCue,
    videoPlayRange,
    videoPreviewRange,
    videoPlayFromCue,
    videoPlayFromPreviousCue,
    audiobookPlay,
    audiobookToggle,
    audiobookPlayCueOnce,
    audiobookPlayCueAndContinue,
    audiobookReplayCue,
    audiobookPlayRange,
    audiobookReplaceStreamSources,
    musicPlay,
    musicPlayQueue,
    musicToggle,
    musicPlayNext,
    musicAddToQueue,
    musicSkipNext,
    musicSkipPrevious,
    musicJumpTo,
    musicAppendToQueue,
    mangaPlay,
    mangaToggle,
    mangaPlayFromLine,
    mangaPortPlay,
    webPagePlay,
    mediaKitPlay,
    mediaKitPlayOrPause,
    mediaKitOpen,
    justAudioPlay,
    clipPlay,
    clipToggle,
    videoDiscNavigation,
    videoDiscMenuKey,
    videoDiscClick,
    discRemoteMenuKey,
    musicBackendPlay,
    holdTargetResume,
    videoLoadWeb,
    audiobookOnReaderPageBounds,
    musicBackendOpenPair,
    crossfadeOpenIncoming,
    quickActionExecute,
    mangaLookupResume,
    videoMediaSessionPlay,
    musicCtlPlay,
    musicCtlPlayQueue,
    musicCtlSkipNext,
    musicCtlSkipPrevious,
    musicCtlJumpTo,
    readerCueChanged,
    readerRemoteGoToPercent,
    readerCompanionCommand,
    controllerLookupExited,
    srsClipPlay,
    srsHandlePlayFromStart,
    videoTestHookPlay,
    videoRemotePlay,
    videoRemoteToggle,
    videoCompanionReplay,
    videoDriverOpenFavoriteEpisode,
    webMineReplayPlay,
    companionLibraryOpen,
    companionNowPlayingToggle,
    unmarkedStarter,
    intentState,
    gateContract,
  };

  static const String _videoImpl =
      'fushi/lib/src/media/video/video_player_controller.dart';
  static const String _audiobookImpl =
      'fushi/lib/src/media/audiobook/audiobook_controller.dart';
  static const String _musicImpl =
      'fushi/lib/src/media/music/music_player_engine.dart';
  static const String _mangaImpl =
      'fushi/lib/src/media/manga/audio/manga_audio_playback_driver.dart';

  static const String _clipImpl =
      'fushi/lib/src/media/playback/clip_audio_player.dart';

  static const String _user = '用户在界面上的显式播放（点曲目 / 点句 / 播放按钮）';
  static const String _toggle = '播放键 / 快捷键：用户显式切换播放暂停';
  static const String _discMenu = '原盘菜单键 / 点按钮：暂停的蓝光主菜单上确认即放起来（用户按）';
  static const String _remote = '遥控 / CLI / AI 操作目录的显式播放命令';

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>['fushi/lib/'],
    kinds: _all,
    uncounted: <String, List<String>>{
      // 控制器实现文件里的内部互调（togglePlayPause → play 之类）。
      videoPlay: <String>[_videoImpl],
      videoLoad: <String>[_videoImpl],
      videoResume: <String>[_videoImpl],
      videoPlayOrPause: <String>[_videoImpl],
      videoToggle: <String>[_videoImpl],
      videoReplayCueThenPause: <String>[_videoImpl],
      videoReplayCue: <String>[_videoImpl],
      videoPlayRange: <String>[_videoImpl],
      videoPreviewRange: <String>[_videoImpl],
      videoPlayFromCue: <String>[_videoImpl],
      videoPlayFromPreviousCue: <String>[_videoImpl],
      mediaKitPlay: <String>[_videoImpl],
      mediaKitPlayOrPause: <String>[_videoImpl],
      mediaKitOpen: <String>[_videoImpl],
      justAudioPlay: <String>[_audiobookImpl],
      clipPlay: <String>[_clipImpl],
      clipToggle: <String>[_clipImpl],
      // 音乐引擎经输出后端端口出声（引擎的内部互调）。交叉淡入淡出与输出路由自己也是
      // 后端，转发给子后端的调用点登记在账上。
      musicBackendPlay: <String>[_musicImpl],
      musicBackendOpenPair: <String>[_musicImpl],
      videoLoadWeb: <String>[_videoImpl],
      audiobookOnReaderPageBounds: <String>[_audiobookImpl],
      audiobookPlay: <String>[_audiobookImpl],
      audiobookToggle: <String>[_audiobookImpl],
      audiobookPlayCueOnce: <String>[_audiobookImpl],
      audiobookPlayCueAndContinue: <String>[_audiobookImpl],
      audiobookReplayCue: <String>[_audiobookImpl],
      audiobookPlayRange: <String>[_audiobookImpl],
      audiobookReplaceStreamSources: <String>[_audiobookImpl],
      musicPlay: <String>[_musicImpl],
      musicPlayQueue: <String>[_musicImpl],
      musicToggle: <String>[_musicImpl],
      musicPlayNext: <String>[_musicImpl],
      musicAddToQueue: <String>[_musicImpl],
      musicSkipNext: <String>[_musicImpl],
      musicSkipPrevious: <String>[_musicImpl],
      musicJumpTo: <String>[_musicImpl],
      musicAppendToQueue: <String>[_musicImpl],
      mangaPlay: <String>[_mangaImpl],
      mangaToggle: <String>[_mangaImpl],
      mangaPlayFromLine: <String>[_mangaImpl],
      mangaPortPlay: <String>[_mangaImpl],
    },
    allowances: <Allowance>[
      // ALLOWANCES-BEGIN
      Allowance(
        'fushi/lib/src/creator/actions/play_audio_action.dart',
        clipPlay,
        1,
        '制卡快捷动作「播放音频」（用户点）',
      ),
      Allowance(
        'fushi/lib/src/creator/fields/base_audio_field.dart',
        clipToggle,
        1,
        '制卡字段的音频试听（用户点）',
      ),
      Allowance(
        'fushi/lib/src/lookup/global_lookup_controller.dart',
        audiobookReplayCue,
        1,
        '全局快捷键：有声书播放 / 暂停、重播本句',
      ),
      Allowance(
        'fushi/lib/src/lookup/global_lookup_controller.dart',
        audiobookToggle,
        1,
        '全局快捷键：有声书播放 / 暂停、重播本句',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/audiobook_play_bar.dart',
        audiobookToggle,
        3,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/audiobook_session.dart',
        audiobookToggle,
        2,
        '系统媒体会话 / 耳机按键的播放键',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/audiobook_session.dart',
        readerCueChanged,
        1,
        '会话把控制器的句子变化转给阅读器（文字领读按屏续播）',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/now_listening_mini_bar.dart',
        audiobookToggle,
        1,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/live_transcript_reader.dart',
        clipPlay,
        1,
        '边听边读：用户点句跳播',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/live_transcript_reader.dart',
        clipToggle,
        1,
        '边听边读：播放键',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/tts/studio/tts_studio_page.dart',
        clipPlay,
        1,
        'TTS 工作室试听（用户点）',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/tts/tts_read_along.dart',
        audiobookPlay,
        1,
        '用户开始 TTS 朗读（autoplay）',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/tts/tts_read_along.dart',
        audiobookPlayCueAndContinue,
        1,
        '用户开始 TTS 朗读（autoplay）',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/tts/tts_read_along.dart',
        audiobookReplaceStreamSources,
        1,
        'TTS 朗读中换声音：按换前的播放态续播（用户在设置里显式换声音）',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/tts/tts_voice_preview.dart',
        clipPlay,
        1,
        '用户明确点击试听，声音设置及选择列表共用一个播放入口',
      ),
      Allowance(
        'fushi/lib/src/media/manga/audio/manga_audio_line_editor.dart',
        clipPlay,
        1,
        '漫画配音编辑器试听（用户点）',
      ),
      Allowance(
        'fushi/lib/src/media/manga/audio/manga_audio_session.dart',
        audiobookPlay,
        1,
        'MangaAudioPlayerPort 适配：端口的 play 转给有声书控制器',
      ),
      Allowance(
        'fushi/lib/src/media/manga/audio/manga_audio_studio_page.dart',
        clipPlay,
        1,
        '漫画配音工作室试听（用户点）',
      ),
      Allowance(
        'fushi/lib/src/media/manga/reader/page/manga_read_aloud_support.dart',
        mangaPlay,
        2,
        '漫画朗读：用户点播放 / 点行播放、PlaybackHoldSet 适配续播',
      ),
      Allowance(
        'fushi/lib/src/media/manga/reader/page/manga_read_aloud_support.dart',
        mangaPlayFromLine,
        2,
        '漫画朗读：用户点播放 / 点行播放、PlaybackHoldSet 适配续播',
      ),
      Allowance(
        'fushi/lib/src/media/manga/reader/page/manga_read_aloud_support.dart',
        mangaToggle,
        1,
        '漫画朗读：用户点播放 / 点行播放、PlaybackHoldSet 适配续播',
      ),
      Allowance(
        'fushi/lib/src/media/manga/reader/manga_lookup_pause.dart',
        mangaLookupResume,
        1,
        'PlaybackHoldSet 适配续播',
      ),
      Allowance(
        'fushi/lib/src/media/manga/reader/manga_read_aloud_bar.dart',
        mangaPlay,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/media/music/mpv_music_output_backend.dart',
        mediaKitOpen,
        3,
        '音乐 mpv 输出后端本身：openPair 的 play 由引擎给出；切换期拖动重开前一首按原播放态续',
      ),
      Allowance(
        'fushi/lib/src/media/music/mpv_music_output_backend.dart',
        mediaKitPlay,
        1,
        '音乐 mpv 输出后端本身（引擎的出声出口）',
      ),
      Allowance(
        'fushi/lib/src/media/music/music_crossfade.dart',
        crossfadeOpenIncoming,
        1,
        '交叉淡入淡出后端：把引擎的命令转给出声的子实例 / 到点起下一首',
      ),
      Allowance(
        'fushi/lib/src/media/music/music_crossfade.dart',
        musicBackendOpenPair,
        3,
        '交叉淡入淡出后端：把引擎的命令转给出声的子实例 / 到点起下一首',
      ),
      Allowance(
        'fushi/lib/src/media/music/music_crossfade.dart',
        musicBackendPlay,
        2,
        '交叉淡入淡出后端：把引擎的命令转给出声的子实例 / 到点起下一首',
      ),
      Allowance(
        'fushi/lib/src/media/music/music_queue_feed.dart',
        musicAppendToQueue,
        1,
        '队列来源续接：最后一首自然放完后追加并接着放（用户开的电台式队列）',
      ),
      Allowance(
        'fushi/lib/src/media/music/music_queue_feed.dart',
        musicPlayQueue,
        1,
        '用户点开的队列来源起播',
      ),
      Allowance(
        'fushi/lib/src/media/music/music_range_preview.dart',
        musicPlay,
        1,
        '区间试听（用户点）',
      ),
      Allowance(
        'fushi/lib/src/media/music/music_routing_backend.dart',
        musicBackendOpenPair,
        2,
        '输出路由后端：把引擎的命令转给当前子后端',
      ),
      Allowance(
        'fushi/lib/src/media/music/music_routing_backend.dart',
        musicBackendPlay,
        1,
        '输出路由后端：把引擎的命令转给当前子后端',
      ),
      Allowance(
        'fushi/lib/src/media/music/music_session.dart',
        musicPlay,
        2,
        'PlaybackHoldSet 适配续播、系统媒体会话播放键',
      ),
      Allowance(
        'fushi/lib/src/media/music/music_session.dart',
        musicSkipNext,
        1,
        '系统媒体会话 / 耳机的上一首、下一首',
      ),
      Allowance(
        'fushi/lib/src/media/music/music_session.dart',
        musicSkipPrevious,
        1,
        '系统媒体会话 / 耳机的上一首、下一首',
      ),
      Allowance(
        'fushi/lib/src/media/music/music_session.dart',
        musicToggle,
        1,
        'PlaybackHoldSet 适配续播、系统媒体会话播放键',
      ),
      Allowance(
        'fushi/lib/src/media/playback/clip_audio_player.dart',
        justAudioPlay,
        1,
        '短音频试听的出声出口：各试听界面都经它',
      ),
      Allowance(
        'fushi/lib/src/media/playback/playback_hold_set.dart',
        holdTargetResume,
        1,
        'hold set 唯一的续播出口：全部原因放手、仍欠续播时',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_background_media_session.dart',
        videoMediaSessionPlay,
        1,
        'PlaybackHoldSet 适配 / 系统媒体会话的播放键',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_background_media_session.dart',
        videoResume,
        1,
        'PlaybackHoldSet 适配 / 系统媒体会话的播放键',
      ),
      Allowance(
        'fushi/lib/src/mining/mined_origin_navigation.dart',
        musicPlayQueue,
        1,
        '从卡片来源跳回原曲起播（用户点）',
      ),
      Allowance(
        'fushi/lib/src/mining/web_mine_replay.dart',
        webMineReplayPlay,
        1,
        '网页制卡回放（用户点）',
      ),
      Allowance(
        'fushi/lib/src/models/audiobook_session_host.dart',
        audiobookPlay,
        1,
        '后台听书入口：没在播时用这本书开播（用户点）',
      ),
      Allowance(
        'fushi/lib/src/models/music_host.dart',
        musicSkipNext,
        1,
        '桌面歌词 / 托盘的上一首、下一首',
      ),
      Allowance(
        'fushi/lib/src/models/music_host.dart',
        musicSkipPrevious,
        1,
        '桌面歌词 / 托盘的上一首、下一首',
      ),
      Allowance(
        'fushi/lib/src/models/music_host.dart',
        musicToggle,
        1,
        '桌面歌词 / 托盘的播放键',
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_disc_routes.dart',
        discRemoteMenuKey,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_music_routes.dart',
        musicCtlJumpTo,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_music_routes.dart',
        musicCtlPlay,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_music_routes.dart',
        musicCtlPlayQueue,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_music_routes.dart',
        musicCtlSkipNext,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_music_routes.dart',
        musicCtlSkipPrevious,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_music_routes.dart',
        musicJumpTo,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_music_routes.dart',
        musicPlay,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_music_routes.dart',
        musicPlayQueue,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_music_routes.dart',
        musicSkipNext,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_music_routes.dart',
        musicSkipPrevious,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_playback_routes.dart',
        audiobookPlay,
        2,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_playback_routes.dart',
        videoRemotePlay,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_playback_routes.dart',
        videoRemoteToggle,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_reader_routes.dart',
        readerRemoteGoToPercent,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/audio_recorder_page.dart',
        clipToggle,
        1,
        '录音页回放（用户点）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/home_nav_peek.dart',
        musicPlayQueue,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_album_page.dart',
        musicPlayQueue,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_apple_music_pages.dart',
        musicPlayQueue,
        2,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_cd_detail.dart',
        musicPlayQueue,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_disc_actions.dart',
        musicPlayQueue,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_library_page.dart',
        musicPlay,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_library_page.dart',
        musicPlayQueue,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_listen_from_video.dart',
        musicAddToQueue,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_listen_from_video.dart',
        musicPlayNext,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_listen_from_video.dart',
        musicPlayQueue,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_local_playlist_page.dart',
        musicPlayQueue,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_lyrics_mv_backdrop.dart',
        mediaKitPlay,
        1,
        'MV 背景画面跟随音乐起播（静音画面层）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_lyrics_page.dart',
        musicSkipNext,
        3,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_lyrics_page.dart',
        musicSkipPrevious,
        3,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_lyrics_page.dart',
        musicToggle,
        1,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_lyrics_page_apple.part.dart',
        musicSkipNext,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_lyrics_page_apple.part.dart',
        musicSkipPrevious,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_lyrics_page_apple.part.dart',
        musicToggle,
        1,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_mv_page.dart',
        mediaKitPlay,
        1,
        'MV 页的播放键',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_mv_page.dart',
        mediaKitPlayOrPause,
        1,
        'MV 页的播放键',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_now_playing_bar.dart',
        musicSkipNext,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_now_playing_bar.dart',
        musicSkipPrevious,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_now_playing_bar.dart',
        musicToggle,
        1,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_plugin_pages.dart',
        musicPlayQueue,
        2,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_queue_panel.dart',
        musicJumpTo,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_server_item_actions.dart',
        musicPlayQueue,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_server_pages.dart',
        musicPlayQueue,
        3,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_shortcuts.dart',
        musicSkipNext,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_shortcuts.dart',
        musicSkipPrevious,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_shortcuts.dart',
        musicToggle,
        1,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_track_actions.dart',
        musicAddToQueue,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_track_actions.dart',
        musicPlayNext,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_track_detail_page.dart',
        musicPlayQueue,
        2,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_track_list.dart',
        musicPlayQueue,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_track_selection.part.dart',
        musicAddToQueue,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_track_selection.part.dart',
        musicPlayNext,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_unified_search.dart',
        musicPlayQueue,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
        audiobookOnReaderPageBounds,
        1,
        '文字领读：用户翻屏后音频跟到新屏（正在播才接着播）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/caret.part.dart',
        audiobookToggle,
        1,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/chrome.part.dart',
        audiobookPlayCueAndContinue,
        2,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/chrome.part.dart',
        audiobookPlayRange,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/chrome.part.dart',
        audiobookToggle,
        1,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/companion.part.dart',
        audiobookToggle,
        1,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/companion.part.dart',
        readerRemoteGoToPercent,
        1,
        '副屏伴侣的显式播放命令',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/controllers/reader_audiobook_binding.dart',
        audiobookPlay,
        2,
        'PlaybackHoldSet 适配：查词按住全部放手后的续播',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/controllers/reader_lyrics_controller.dart',
        audiobookPlay,
        1,
        '用户关掉插图卡：结束停留、接着播',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/lyrics.part.dart',
        audiobookPlayCueAndContinue,
        2,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/lyrics.part.dart',
        audiobookReplayCue,
        3,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/lyrics.part.dart',
        audiobookToggle,
        1,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi_page.dart',
        audiobookPlayCueAndContinue,
        2,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi_page.dart',
        audiobookPlayCueOnce,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi_page.dart',
        audiobookPlayRange,
        1,
        _user,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi_page.dart',
        audiobookToggle,
        1,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/srs/srs_card_video_clip.dart',
        mediaKitPlay,
        1,
        '卡片视频片段的播放键',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/srs/srs_card_video_clip.dart',
        srsClipPlay,
        4,
        '卡片视频片段的播放键',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/companion.part.dart',
        videoRemoteToggle,
        1,
        '副屏伴侣的显式播放命令',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/companion.part.dart',
        videoReplayCueThenPause,
        1,
        '副屏伴侣：重播本句后停（用户点）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/controls_theme.part.dart',
        videoPlayOrPause,
        1,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/disc_menu.part.dart',
        videoDiscNavigation,
        1,
        _discMenu,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/disc_menu.part.dart',
        videoDiscMenuKey,
        2,
        _discMenu,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/disc_menu.part.dart',
        videoDiscClick,
        1,
        _discMenu,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/layout.part.dart',
        videoPlayOrPause,
        1,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/lookup_favorite.part.dart',
        videoReplayCue,
        1,
        '收藏句重播（用户点）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/lookup_mining.part.dart',
        videoPlayRange,
        1,
        '制卡区间重播（用户点，没有高级制卡会话时）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/lookup_mining.part.dart',
        videoPreviewRange,
        1,
        '高级制卡区间试听（用户点；观看位置与播放状态由 PlaybackHoldReason.dialog 归还）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/mini_window.part.dart',
        videoPlayOrPause,
        2,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/playback_remote.part.dart',
        videoDiscMenuKey,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/playback_remote.part.dart',
        videoPlay,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/playback_remote.part.dart',
        videoPlayOrPause,
        1,
        _remote,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/portrait.part.dart',
        videoPlayOrPause,
        1,
        _toggle,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/remote_control.part.dart',
        videoPlay,
        3,
        '手机遥控页的显式播放 / 区间试听',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/remote_control.part.dart',
        videoPlayRange,
        1,
        '手机遥控页的显式播放 / 区间试听',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/remote_control.part.dart',
        videoDriverOpenFavoriteEpisode,
        1,
        '用户打开收藏句：落在本条目另一集时在本页开那一集再跳（_openRemoteVideoFavorite）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart',
        videoPlay,
        1,
        '字幕波形调轴弹窗：点句试听 / 播放键',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart',
        videoToggle,
        1,
        '字幕波形调轴弹窗：点句试听 / 播放键',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/web_source.part.dart',
        videoLoadWeb,
        1,
        '网页站点当播放后端开一集（用户打开）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/web_source.part.dart',
        videoPlay,
        1,
        '跨设备接力：对端在播，按接力计划恢复播放',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi_page.dart',
        videoLoad,
        1,
        '本集载入（打开 / 换集），autoPlay 由起播入口按用户打开意图给出',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi_page.dart',
        videoPlay,
        4,
        '播放键 / 快捷键 / 点句播放与 PlaybackHoldSet 适配续播',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi_page.dart',
        videoPlayFromCue,
        1,
        '播放键 / 快捷键 / 点句播放与 PlaybackHoldSet 适配续播',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi_page.dart',
        videoPlayFromPreviousCue,
        1,
        '播放键 / 快捷键 / 点句播放与 PlaybackHoldSet 适配续播',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi_page.dart',
        videoPlayOrPause,
        7,
        '播放键 / 快捷键 / 点句播放与 PlaybackHoldSet 适配续播',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi_page.dart',
        videoReplayCueThenPause,
        1,
        '播放键 / 快捷键 / 点句播放与 PlaybackHoldSet 适配续播',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi_page.dart',
        videoResume,
        1,
        '播放键 / 快捷键 / 点句播放与 PlaybackHoldSet 适配续播',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi_page.dart',
        videoToggle,
        1,
        '播放键 / 快捷键 / 点句播放与 PlaybackHoldSet 适配续播',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/web_video_fushi_page.dart',
        webPagePlay,
        9,
        '网页播放页的播放键 / 快捷键 / 遥控与 PlaybackHoldSet 适配续播',
      ),
      Allowance(
        'fushi/lib/src/platform/home_widgets/home_widget_live_activities.dart',
        audiobookPlay,
        1,
        '锁屏 / 小组件 / 灵动岛的播放按钮',
      ),
      Allowance(
        'fushi/lib/src/platform/home_widgets/home_widget_live_activities.dart',
        audiobookToggle,
        1,
        '锁屏 / 小组件 / 灵动岛的播放按钮',
      ),
      Allowance(
        'fushi/lib/src/platform/home_widgets/home_widget_live_activities.dart',
        musicPlay,
        1,
        '锁屏 / 小组件 / 灵动岛的播放按钮',
      ),
      Allowance(
        'fushi/lib/src/platform/home_widgets/home_widget_live_activities.dart',
        musicSkipNext,
        1,
        '锁屏 / 小组件 / 灵动岛的播放按钮',
      ),
      Allowance(
        'fushi/lib/src/platform/home_widgets/home_widget_live_activities.dart',
        musicSkipPrevious,
        1,
        '锁屏 / 小组件 / 灵动岛的播放按钮',
      ),
      Allowance(
        'fushi/lib/src/platform/home_widgets/home_widget_live_activities.dart',
        musicToggle,
        1,
        '锁屏 / 小组件 / 灵动岛的播放按钮',
      ),
      Allowance(
        'fushi/lib/src/second_screen/companion/companion_bridge.dart',
        companionNowPlayingToggle,
        1,
        '副屏伴侣的显式播放命令',
      ),
      Allowance(
        'fushi/lib/src/second_screen/companion/companion_library_app_data.dart',
        musicPlayQueue,
        2,
        '副屏伴侣的显式播放命令',
      ),
      Allowance(
        'fushi/lib/src/second_screen/companion/companion_library_service.dart',
        companionLibraryOpen,
        1,
        '副屏伴侣的显式播放命令',
      ),
      Allowance(
        'fushi/lib/src/second_screen/companion/companion_main_services.dart',
        audiobookToggle,
        1,
        '副屏伴侣的显式播放命令',
      ),
      Allowance(
        'fushi/lib/src/second_screen/companion/companion_main_services.dart',
        musicToggle,
        1,
        '副屏伴侣的显式播放命令',
      ),
      Allowance(
        'fushi/lib/src/second_screen/companion/modules/audiobook_companion_commands.dart',
        audiobookPlayCueAndContinue,
        1,
        '副屏伴侣的显式播放命令',
      ),
      Allowance(
        'fushi/lib/src/second_screen/companion/modules/audiobook_companion_commands.dart',
        audiobookToggle,
        1,
        '副屏伴侣的显式播放命令',
      ),
      Allowance(
        'fushi/lib/src/second_screen/companion/modules/reader_companion_hook.dart',
        readerCompanionCommand,
        1,
        '副屏伴侣的显式播放命令',
      ),
      Allowance(
        'fushi/lib/src/second_screen/companion/modules/video_companion_hook.dart',
        videoCompanionReplay,
        1,
        '副屏伴侣的显式播放命令',
      ),
      Allowance(
        'fushi/lib/src/second_screen/input/controller_lookup_mode.dart',
        controllerLookupExited,
        2,
        '手柄查词模式退出：交还查词时的按住（阅读器续播）',
      ),
      Allowance(
        'fushi/lib/src/srs/srs_card_video_channel.dart',
        srsHandlePlayFromStart,
        1,
        '卡片视频片段的播放键（经副屏通道）',
      ),
      Allowance(
        'fushi/lib/src/utils/misc/desktop_audio_playback.dart',
        justAudioPlay,
        2,
        '桌面查词发音的播放出口（用户点发音 / 自动发音设置）',
      ),
    ],
  );
}
