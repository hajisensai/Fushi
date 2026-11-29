import 'ledger.dart';

/// `fushi_seek_landing_guess` 的账。规则说明见
/// `lib/src/rules/seek_landing_guess.dart`。
///
/// 作用域是播放路径（视频控制器 / 页面 / 网页播放页、自适应画质、MV 背景、漫画有声、
/// 有声书控制器）。
/// 豁免是 2026-11-29 迁入 lint 时盘点出的现存命中，每条写明它为什么不是「猜 seek
/// 落地」（棘轮：只减不增）。
abstract final class SeekLandingGuess {
  static const String ruleName = 'fushi_seek_landing_guess';

  /// 对非局部 int 存储（字段 / 顶层变量）往下数（`--` / `-=` / `x = x - k`）：按拍数
  /// 倒计时的寿命。
  static const String fieldCountdown = 'fieldCountdown';

  /// 非局部 int 存储往上数（`++` / `+=` / `x = x + k`），同一变量又和非零常量比大小。
  static const String fieldTickCounter = 'fieldTickCounter';

  /// 两个 int 的距离（差取 `.abs()` / 三元互换相减）：位置容差猜测的形状。
  static const String intDistance = 'intDistance';

  /// 单侧容差：`pos >= target - tol` 这类一侧是 `x ± 常量`、读了记下的 int 的比较。
  static const String toleranceWindow = 'toleranceWindow';

  /// 时间寿命：`DateTime.difference` / `Stopwatch.elapsed*` / 「现在 − 记下的时间戳」
  /// 与常量比大小。
  static const String elapsedLifetime = 'elapsedLifetime';

  /// 拿 `SeekRequest.targetMs` 做算术 / 比较。
  static const String trackerTargetArithmetic = 'trackerTargetArithmetic';

  /// 构造 `SeekBackendEvent`：只有播放后端能宣布 seek 收场。
  static const String eventFabrication = 'seekEventFabrication';

  /// 实现 `SeekEventSource`：会回报 seek 收场的后端是登记清单。
  static const String eventSourceImpl = 'seekEventSourceImpl';

  static const String _refCount = '引用计数（持有者数 / 在途任务数），不是 seek 的寿命';

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>[
      'fushi/lib/src/media/audiobook/',
      'fushi/lib/src/media/manga/audio/',
      'fushi/lib/src/media/video/',
      'fushi/lib/src/pages/implementations/music/music_lyrics_mv_backdrop.dart',
      'fushi/lib/src/pages/implementations/video_fushi/',
      'fushi/lib/src/pages/implementations/video_fushi_page.dart',
      'fushi/lib/src/pages/implementations/web_video_fushi_page.dart',
      'fushi/lib/src/sync/interconnect_adaptive_quality.dart',
    ],
    kinds: <String>{
      fieldCountdown,
      fieldTickCounter,
      intDistance,
      toleranceWindow,
      elapsedLifetime,
      trackerTargetArithmetic,
      eventFabrication,
      eventSourceImpl,
    },
    allowances: <Allowance>[
      // ALLOWANCES-BEGIN
      Allowance(
        'fushi/lib/src/media/audiobook/audiobook_controller.dart',
        intDistance,
        1,
        '进回退历史的「跳转」判定：一次挪动有多远（不判落地）',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/audiobook_controller.dart',
        toleranceWindow,
        4,
        'BUG-5630：有声书显式 seek 还没收编进 SeekTracker（迁移计划见该条），只许减',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/audiobook_jump_threshold.dart',
        intDistance,
        2,
        '跳转阈值取最接近的档位（设置值换算）',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/book_import_dialog.dart',
        fieldCountdown,
        2,
        _refCount,
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/lyrics_mode_html.dart',
        intDistance,
        1,
        '歌词行离当前行几行（渲染远近样式）',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/lyrics_player/lyrics_player_apple.dart',
        elapsedLifetime,
        1,
        'BUG-5630：有声书显式 seek 还没收编进 SeekTracker（迁移计划见该条），只许减',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/lyrics_player/lyrics_player_apple.dart',
        intDistance,
        1,
        'BUG-5630：有声书显式 seek 还没收编进 SeekTracker（迁移计划见该条），只许减',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/mining_audio_clip.dart',
        toleranceWindow,
        1,
        '制卡音频片段的最短时长（不判落地）',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/remote/audiobookshelf_progress_sync.dart',
        elapsedLifetime,
        2,
        '进度同步的节流间隔（网络上报频率）',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/tts/studio/tts_render_voices.dart',
        fieldCountdown,
        1,
        _refCount,
      ),
      Allowance(
        'fushi/lib/src/media/manga/audio/manga_audio_playback_driver.dart',
        eventFabrication,
        1,
        '漫画有声的后端出口：just_audio 的 seek 在平台确认落地后才返回',
      ),
      Allowance(
        'fushi/lib/src/media/video/media_server/media_server_route_failover.dart',
        toleranceWindow,
        1,
        '断流时离片尾还有多远（是否值得换线路续播）',
      ),
      Allowance(
        'fushi/lib/src/media/video/native_seek_event_source.dart',
        eventFabrication,
        1,
        'libmpv 后端：把 NativeSeekEvent 翻成 SeekBackendEvent',
      ),
      Allowance(
        'fushi/lib/src/media/video/native_seek_event_source.dart',
        eventSourceImpl,
        1,
        'libmpv 后端',
      ),
      Allowance(
        'fushi/lib/src/media/video/stream_book_episodes.dart',
        elapsedLifetime,
        1,
        '剧集列表缓存的过期时间',
      ),
      Allowance(
        'fushi/lib/src/media/video/subtitle/video_subtitle_studio_page.dart',
        elapsedLifetime,
        1,
        '字幕工作台自动截帧的间隔',
      ),
      Allowance(
        'fushi/lib/src/media/video/theme_song/video_theme_song_tracker.dart',
        elapsedLifetime,
        1,
        '片头自动跳过的生效窗口（进片头多久内）',
      ),
      Allowance(
        'fushi/lib/src/media/video/underlay_composition.dart',
        fieldCountdown,
        1,
        _refCount,
      ),
      Allowance(
        'fushi/lib/src/media/video/video_background_media_session.dart',
        intDistance,
        1,
        '锁屏卡要不要重推：位置与按速度外推的期望值偏差（不是 seek 在途记账）',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_graphic_subtitle_regions.dart',
        fieldCountdown,
        2,
        _refCount,
      ),
      Allowance(
        'fushi/lib/src/media/video/video_graphic_subtitle_regions.dart',
        toleranceWindow,
        3,
        '图形字幕区间按播放位置取前后余量（时间轴查找）',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_graphic_subtitle_timing.part.dart',
        fieldCountdown,
        1,
        _refCount,
      ),
      Allowance(
        'fushi/lib/src/media/video/video_home_layout.dart',
        elapsedLifetime,
        1,
        '「最近添加」的时间窗',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_jump_history.dart',
        intDistance,
        2,
        '跳转历史：两次跳转起止相距多远才入栈 / 算同一处（不判落地）',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_library_overview.dart',
        elapsedLifetime,
        1,
        '资料库概览的「近期导入」天数',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_live_chat_panel.dart',
        toleranceWindow,
        1,
        '直播弹幕回放的当前显示窗',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_live_chat_replay.dart',
        fieldCountdown,
        1,
        _refCount,
      ),
      Allowance(
        'fushi/lib/src/media/video/video_player_controller.dart',
        elapsedLifetime,
        1,
        '闪烁采样诊断的节流（每秒最多一次）',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_player_controller.dart',
        intDistance,
        1,
        '图形字幕轨的时间轴匹配：mpv 报的 sub-start 对哪条 cue（不判落地）',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_player_controller.dart',
        toleranceWindow,
        1,
        '句尾暂停的重新武装门槛：位置退回落点之前多少才算离开（不判 seek 落地）',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_slim_progress_bar.dart',
        elapsedLifetime,
        1,
        '拖动进度条时 seek 的节流',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_specs_service.dart',
        fieldCountdown,
        1,
        _refCount,
      ),
      Allowance(
        'fushi/lib/src/media/video/video_specs_service.dart',
        fieldTickCounter,
        1,
        _refCount,
      ),
      Allowance(
        'fushi/lib/src/media/video/video_subtitle_jump_panel.dart',
        toleranceWindow,
        1,
        '跳句面板合并相邻句的间隔',
      ),
      Allowance(
        'fushi/lib/src/media/video/web_mine_return_state.dart',
        elapsedLifetime,
        1,
        '制卡返回后复位站点状态的重试间隔',
      ),
      Allowance(
        'fushi/lib/src/media/video/web_mine_return_state.dart',
        intDistance,
        1,
        '制卡返回后核对站点播放状态是否已复位到快照（复位计划，不是 seek 在途记账）',
      ),
      Allowance(
        'fushi/lib/src/media/video/web_video_bridge.dart',
        elapsedLifetime,
        1,
        '网页 seek 诊断日志的节流',
      ),
      Allowance(
        'fushi/lib/src/media/video/web_video_platform_player.dart',
        eventSourceImpl,
        1,
        '内置网页播放页后端（收场经 WebVideoSeekLedger）',
      ),
      Allowance(
        'fushi/lib/src/media/video/web_video_resume.dart',
        intDistance,
        1,
        '续播点与站点自己恢复的位置是否已一致（起播前一次性判断）',
      ),
      Allowance(
        'fushi/lib/src/media/video/web_video_seek_ledger.dart',
        eventFabrication,
        2,
        '网页后端：seek 回执 / 新帧事件',
      ),
      Allowance(
        'fushi/lib/src/media/video/web_video_seek_ledger.dart',
        eventSourceImpl,
        1,
        '网页后端的 seek 事件源',
      ),
      Allowance(
        'fushi/lib/src/media/video/youtube_range_relay.dart',
        fieldCountdown,
        1,
        _refCount,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/disc_menu.part.dart',
        fieldCountdown,
        1,
        '按下的指针计数',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/disc_menu.part.dart',
        fieldTickCounter,
        1,
        '按下的指针计数',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/mine_queue.part.dart',
        fieldCountdown,
        1,
        _refCount,
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi_page.dart',
        elapsedLifetime,
        1,
        '双击判定间隔',
      ),
      Allowance(
        'fushi/lib/src/sync/interconnect_adaptive_quality.dart',
        fieldTickCounter,
        3,
        '自适应画质的滞回拍数（缓冲健康 / 静默 / 换档后），不是 seek 寿命',
      ),
      Allowance(
        'fushi/lib/src/sync/interconnect_adaptive_quality.dart',
        toleranceWindow,
        1,
        '缓冲是否覆盖到某位置（缓存秒数换算），不是 seek 落地',
      ),
    ],
  );
}
