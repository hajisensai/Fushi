import 'ledger.dart';

/// `fushi_seek_landing_guess` 的账。规则说明见
/// `lib/src/rules/seek_landing_guess.dart`。
///
/// 作用域是播放路径（视频控制器 / 页面 / 网页播放页、自适应画质、MV 背景、漫画有声）。
/// 豁免是 2026-11-29 迁入 lint 时盘点出的现存命中，每条写明它为什么不是「猜 seek
/// 落地」（棘轮：只减不增）。
abstract final class SeekLandingGuess {
  static const String ruleName = 'fushi_seek_landing_guess';

  /// 对非局部 int 存储（字段 / 顶层变量）做 `--` / `-=`：按拍数倒计时的寿命。
  static const String fieldCountdown = 'fieldCountdown';

  /// 两个 int 之差取 `.abs()`：按「位置离目标多近」判断，是位置容差猜测的形状。
  static const String intDistance = 'intDistance';

  /// 构造 `SeekBackendEvent`：只有播放后端能宣布 seek 收场。
  static const String eventFabrication = 'seekEventFabrication';

  /// 实现 `SeekEventSource`：会回报 seek 收场的后端是登记清单。
  static const String eventSourceImpl = 'seekEventSourceImpl';

  static const String _refCount = '引用计数（持有者数 / 在途任务数），不是 seek 的寿命';

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>[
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
      intDistance,
      eventFabrication,
      eventSourceImpl,
    },
    allowances: <Allowance>[
      // ALLOWANCES-BEGIN
      Allowance(
        'fushi/lib/src/media/manga/audio/manga_audio_playback_driver.dart',
        eventFabrication,
        1,
        '漫画有声的后端出口：just_audio 的 seek 在平台确认落地后才返回',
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
        'fushi/lib/src/media/video/video_graphic_subtitle_timing.part.dart',
        fieldCountdown,
        1,
        _refCount,
      ),
      Allowance(
        'fushi/lib/src/media/video/video_jump_history.dart',
        intDistance,
        2,
        '跳转历史：两次跳转起止相距多远才入栈 / 算同一处（不判落地）',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_live_chat_replay.dart',
        fieldCountdown,
        1,
        _refCount,
      ),
      Allowance(
        'fushi/lib/src/media/video/video_player_controller.dart',
        intDistance,
        1,
        '图形字幕轨的时间轴匹配：mpv 报的 sub-start 对哪条 cue（不判落地）',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_specs_service.dart',
        fieldCountdown,
        1,
        _refCount,
      ),
      Allowance(
        'fushi/lib/src/media/video/web_mine_return_state.dart',
        intDistance,
        1,
        '制卡返回后核对站点播放状态是否已复位到快照（复位计划，不是 seek 在途记账）',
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
        'fushi/lib/src/pages/implementations/video_fushi/mine_queue.part.dart',
        fieldCountdown,
        1,
        _refCount,
      ),
    ],
  );
}
