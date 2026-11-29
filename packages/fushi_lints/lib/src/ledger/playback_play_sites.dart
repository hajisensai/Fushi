import 'ledger.dart';

/// `fushi_playback_play_sites` 的账。规则说明见
/// `lib/src/rules/playback_play_sites.dart`。
///
/// 作用域是持有 `PlaybackHoldSet`（或把播放交给它）的页面 / 宿主文件：这些文件里
/// 「让媒体出声」的每个调用点按「文件 × 被调的方法」登记数量。替临时暂停续播的
/// （查词、对话框、进后台、遥控查词、系统音频打断……）不许自己调 play，要加一个
/// `PlaybackHoldReason`、入口 acquire、出口 release；只有交给 hold set 的适配与用户 /
/// 遥控的显式播放能出现在这里。
abstract final class PlaybackPlaySites {
  static const String ruleName = 'fushi_playback_play_sites';

  static const String audiobookPlay = 'AudiobookPlayerController.play';
  static const String musicPlay = 'MusicPlayerEngine.play';
  static const String videoPlay = 'VideoPlayerController.play';
  static const String videoResume = 'VideoPlayerController.resumePlayback';
  static const String webPagePlay = '_WebVideoFushiPageState._play';

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>[
      'fushi/lib/src/media/music/music_session.dart',
      'fushi/lib/src/media/video/video_background_media_session.dart',
      'fushi/lib/src/models/app_model.dart',
      'fushi/lib/src/pages/implementations/music/music_lyrics_page.dart',
      'fushi/lib/src/pages/implementations/reader_fushi/',
      'fushi/lib/src/pages/implementations/reader_fushi_page.dart',
      'fushi/lib/src/pages/implementations/video_fushi/',
      'fushi/lib/src/pages/implementations/video_fushi_page.dart',
      'fushi/lib/src/pages/implementations/web_video_fushi_page.dart',
      'fushi/lib/src/sync/video_remote_host.dart',
    ],
    kinds: <String>{
      audiobookPlay,
      musicPlay,
      videoPlay,
      videoResume,
      webPagePlay,
    },
    allowances: <Allowance>[
      // ALLOWANCES-BEGIN
      Allowance(
        'fushi/lib/src/media/music/music_session.dart',
        musicPlay,
        2,
        'hold set 的适配 1 + 锁屏 / 耳机的「播放」意图 1',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_background_media_session.dart',
        videoResume,
        1,
        '锁屏 / 耳机的「播放」键（视频后台播放）',
      ),
      Allowance(
        'fushi/lib/src/models/app_model.dart',
        audiobookPlay,
        1,
        '桌面小组件 / 快捷方式的「后台听书」显式开播',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/lookup.part.dart',
        audiobookPlay,
        2,
        'hold set 适配的续播路径（从本句开头重播 / 直接续播）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/lyrics.part.dart',
        audiobookPlay,
        1,
        '插图停留结束后接着播（停留由 awaitImageChapterPause 记账，不是临时暂停）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/playback_remote.part.dart',
        videoPlay,
        1,
        '遥控 / CLI 的「播放」命令',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/remote_control.part.dart',
        videoPlay,
        3,
        '手机遥控的 play / seekCue 命令 + 遥控试听',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart',
        videoPlay,
        1,
        '对轴弹窗的逐句试听（seek 到该句并播放）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/web_source.part.dart',
        videoPlay,
        1,
        '制卡返回后按页面快照复位播放态（WebMineReturnPlan.setPlaying）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi_page.dart',
        videoPlay,
        4,
        '调试钩子 debugPlay 1 + 起播自动播放 1 + 快捷键「播放」1 + 波形对轴逐句试听 1',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi_page.dart',
        videoResume,
        1,
        '交给 PlaybackHoldSet 的适配（_VideoPlaybackHoldTarget.resume）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/web_video_fushi_page.dart',
        webPagePlay,
        8,
        'hold set 适配 1 + 快捷键「播放」1 + 「重播本句 / 上一句并播放」2 + 手机试听 1 + '
            '遥控 play / seekCue 2 + 制卡重放 1',
      ),
    ],
  );
}
