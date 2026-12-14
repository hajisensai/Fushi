import 'ledger.dart';

/// `fushi_seek_landing_guess` 的账。规则说明见
/// `lib/src/rules/seek_landing_guess.dart`。
///
/// 作用域是播放路径（视频控制器 / 页面 / 网页播放页、自适应画质、MV 背景、漫画有声、
/// 有声书）与共用进度条（`fushi_m3e_player.dart` 的 FushiWavySeekBar），外加有声书的
/// 播放协调状态机（`packages/fushi_audio/.../playback_coordinator.dart`：它读控制器
/// `SeekTracker` 的在途事实，曾经在 app 作用域外另写过一套「位置到目标 − 容差算落地」）。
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

  /// 截止时刻：「时钟读数 + 常量」（可以先存进字段）再与时钟读数比（关系运算，或
  /// `DateTime.isAfter` / `isBefore` / `compareTo`）。
  static const String deadlineLifetime = 'deadlineLifetime';

  /// 定时改写：以常量时长构造的 `Timer` / `Future.delayed` 在回调里、或
  /// `await Future.delayed(常量)` 之后在同一块里改写跨帧存活的数。
  static const String timedLifetime = 'timedLifetime';

  /// 拿在途 seek 的目标或最佳已知位置（fushi_core `SeekTargetMs` /
  /// `BestKnownPositionMs`）做 `==` / `!=`。它们不是 `int`：算术、关系比较、
  /// `compareTo`、包进 `Duration` 在编译期就写不出来；`==` 是 `Object` 的、类型挡不住
  /// （它是对象身份，与位置恒不相等），写出来就是在猜落地。取 `int` 只经
  /// `BestKnownPositionMs.sinkMs`，每一处读由不受本账作用域限制的
  /// `fushi_seek_target_unwrap`（`seek_target_unwrap.dart`）登记。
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
      'fushi/lib/src/utils/components/fushi_m3e_player.dart',
      'packages/fushi_audio/lib/src/audiobook/playback_coordinator.dart',
    ],
    kinds: <String>{
      fieldCountdown,
      fieldTickCounter,
      intDistance,
      toleranceWindow,
      elapsedLifetime,
      deadlineLifetime,
      timedLifetime,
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
        'fushi/lib/src/media/video/cover_ui/video_frame_cover_picker.dart',
        fieldCountdown,
        1,
        '挑帧封面的「上一帧」按钮按固定步长挪动选中的位置（用户操作，经私有 '
            '_seekTo 的形参流进字段；不判落地）',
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
        1,
        '图形字幕区间按记下的最长句时长剪枝（时间轴查找，不判落地）',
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
        'fushi/lib/src/media/video/video_player_shortcuts.dart',
        intDistance,
        1,
        '手柄按键与随后的点按是否同一次操作（时间重合窗，不判落地）',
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
        timedLifetime,
        1,
        '「已复制」角标的显示时长（UI 反馈，不推断 seek / 播放到没到）',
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
        'fushi/lib/src/pages/implementations/music/music_lyrics_mv_backdrop.dart',
        intDistance,
        1,
        'MV 背景视频与歌曲位置的漂移校正阈值（同步计划，不是 seek 在途记账）',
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
        'fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart',
        elapsedLifetime,
        1,
        '图形字幕实时识别结果的发布节流',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi_page.dart',
        elapsedLifetime,
        1,
        '双击判定间隔',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/web_video_fushi_page.dart',
        deadlineLifetime,
        2,
        'BUG-5642：等站点音轨 / 画面就绪用截止时刻轮询，改事件驱动另开一程',
      ),
      Allowance(
        'fushi/lib/src/sync/interconnect_adaptive_quality.dart',
        fieldTickCounter,
        3,
        '自适应画质的滞回拍数（缓冲健康 / 静默 / 换档后），不是 seek 寿命',
      ),
      Allowance(
        'fushi/lib/src/utils/components/fushi_m3e_player.dart',
        elapsedLifetime,
        1,
        'BUG-5631：共用进度条松手后的目标显示还在按寿命猜（收进 FushiPlaybackClock 契约的方案见该条），只许减',
      ),
      Allowance(
        'fushi/lib/src/utils/components/fushi_m3e_player.dart',
        intDistance,
        1,
        'BUG-5631：共用进度条松手后的目标显示还在按位置差猜（收进 FushiPlaybackClock 契约的方案见该条），只许减',
      ),
    ],
  );
}
