import 'import_section_order.dart';
import 'ledger.dart';

/// `fushi_seek_target_unwrap` 的账。规则说明见
/// `lib/src/rules/seek_landing_guess.dart` 的 `SeekTargetUnwrapRule`。
///
/// seek 期间的三种位置是 fushi_core 的三个类型（`SeekTargetMs` / `LivePositionMs` /
/// `BestKnownPositionMs`，拍板台 review-pr4733-bestknown (a)）：彼此之间、和 `int`
/// 之间做算术 / 比较在编译期就写不出来。类型表达不了的只剩谁能把它们变回 `int`——
/// 唯一的出口 getter `BestKnownPositionMs.sinkMs` 的每一处读按文件登记（纯语法计数，
/// 只认那一个 getter）：新增一处就红，
/// 要么改成留在类型里，要么在这里写明它交给的是哪个汇点。
///
/// 作用域跟着类型走、不跟着 `fushi_seek_landing_guess` 的播放路径作用域走：看得到
/// 这几个类型的包（依赖闭包里有 fushi_core）都挂了插件，作用域就是挂了插件的全部包
/// （[RuleLedger.coversEveryMount]，与 [ImportSectionOrder.packages] 同一份清单；
/// `test/allowance_table_test.dart` 对齐），出口放在哪个文件都躲不掉。
abstract final class SeekTargetUnwrap {
  static const String ruleName = 'fushi_seek_target_unwrap';

  /// 读 `BestKnownPositionMs.sinkMs`（属性读、pattern 解构都算）：最佳已知位置（在途时
  /// 就是目标）交给汇点
  /// ——显示、持久化、wire / 播放器命令、按位置取句。
  static const String bestKnownSink = 'bestKnownSink';

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: ImportSectionOrder.packages,
    kinds: <String>{bestKnownSink},
    allowances: <Allowance>[
      // ALLOWANCES-BEGIN
      Allowance(
        'fushi/lib/src/media/audiobook/audiobook_controller.dart',
        bestKnownSink,
        10,
        '有声书控制器：换算时基后仍报成最佳已知位置的两个读口（cueClock 扣音画延迟、globalPosition 加前序文件时长），末文件已知时长（显示总长），出发点（跳转历史持久化、重听终点、单句试听回原位共用一个读口），快进快退的基准（播放器命令），是否听回重听终点（切回倍速的播放器命令），三条落库路径（周期写 / 退后台写穿 / 停播前采样，3），按位置查句的导航',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/audiobook_jump.dart',
        bestKnownSink,
        1,
        '用户打开整书时间跳转框时，显示当前最佳已知位置作为初始值',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/audiobook_play_bar.dart',
        bestKnownSink,
        1,
        '有声书迷你播放条共用的整书进度显示（M3E / Apple / 墨水屏）',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/audiobook_session.dart',
        bestKnownSink,
        1,
        '进度显示（`_displayPosition`：媒体通知、Discord 动态的已播 / 剩余时间）',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/now_listening_mini_bar.dart',
        bestKnownSink,
        1,
        '正在收听迷你条的圆环进度显示',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/reader_quick_settings_sheet.dart',
        bestKnownSink,
        2,
        '快捷设置里的播放进度行、导航色块里的音频时间（显示）',
      ),
      Allowance(
        'fushi/lib/src/media/audiobook/remote/audiobookshelf_progress_sync.dart',
        bestKnownSink,
        1,
        '远端书进度同步上报的全书秒数（wire）',
      ),
      Allowance(
        'fushi/lib/src/media/manga/audio/manga_audio_playback_driver.dart',
        bestKnownSink,
        6,
        '漫画有声驱动（端口直接报最佳已知位置）：按位置取条目（displayedLineIndex、_currentLineOnPage、位置流 _sync，3），按位置取页（currentPage），上 / 下一跳的基准（next、previous，发给播放器的命令，2）',
      ),
      Allowance(
        'fushi/lib/src/media/manga/reader/manga_read_aloud_bar.dart',
        bestKnownSink,
        1,
        '漫画有声播放条的进度显示',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_player_controller.dart',
        bestKnownSink,
        14,
        '视频控制器内部汇点：tick 调和后的位置交给播放区间终点 / A-B 回绕 / 字幕活动集 / 进度落库，字幕时钟按跳句快照与调轴取样后再报成最佳已知位置（3），渲染活动集重算、调轴后重算活动集，图形字幕按位置取句，重播当前句取句，记下此刻位置（A-B 端点与制卡试听归位点共用一个读口），相对 seek 的目标，上 / 下一句取句（4）',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_subtitle_jump_panel.dart',
        bestKnownSink,
        1,
        '字幕跳转面板按位置定位跟随行',
      ),
      Allowance(
        'fushi/lib/src/media/video/video_subtitle_overlay.dart',
        bestKnownSink,
        6,
        '字幕 overlay：选择器去重键里的字幕时钟（显示），ASS 动画按 cue 取轴（ad / \move / 	 / \k 时间，5 处）',
      ),
      Allowance(
        'fushi/lib/src/ops/ctl_playback_routes.dart',
        bestKnownSink,
        2,
        '互联播放快照（wire）与远程相对跳转的基准（播放器命令）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/music/music_lyrics_mv_backdrop.dart',
        bestKnownSink,
        1,
        'MV 背景：与歌曲时钟对齐的画面位置交给对齐计划（在途时取目标）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
        bestKnownSink,
        1,
        '按 cue 时钟判句内是否回到翻页时刻之前（按位置取页）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/chrome.part.dart',
        bestKnownSink,
        1,
        'AI 上下文里的播放位置文本（显示）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/companion.part.dart',
        bestKnownSink,
        1,
        '伴屏快照里的播放位置（wire）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/jump_history.part.dart',
        bestKnownSink,
        2,
        '阅读器跳转历史的音频点（持久化）与面板「当前位置」行（显示）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/reader_fushi/lyrics.part.dart',
        bestKnownSink,
        3,
        '歌词模式播放时钟（显示）、歌词行进度与插图按位置弹出、插图表按位置标已听到',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/controls_theme.part.dart',
        bestKnownSink,
        3,
        '相对 seek 基准交给 media_kit fork（wire，2 处）与 HUD 显示',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/jump_history.part.dart',
        bestKnownSink,
        6,
        '跳转历史记下的出发点 / 落点（持久化的位置记录）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/layout.part.dart',
        bestKnownSink,
        1,
        '字幕列表面板按字幕时钟定位',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/lookup_favorite.part.dart',
        bestKnownSink,
        2,
        '收藏句 / 查词取句的位置',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/lookup_mining.part.dart',
        bestKnownSink,
        1,
        '制卡取句的位置',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/mini_window.part.dart',
        bestKnownSink,
        1,
        '迷你窗播放条显示',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/playback_remote.part.dart',
        bestKnownSink,
        1,
        '遥控取句的位置',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/quality.part.dart',
        bestKnownSink,
        6,
        '按当前位置重开流（换画质 / 音轨，发给播放器的命令）',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart',
        bestKnownSink,
        1,
        '字幕面板 / 波形对齐面板按字幕时钟定位',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/video_fushi_page.dart',
        bestKnownSink,
        2,
        '字幕面板按字幕时钟定位',
      ),
      Allowance(
        'fushi/lib/src/pages/implementations/web_video_fushi_page.dart',
        bestKnownSink,
        1,
        '网页视频相对跳转的基准（发给站点播放器的命令）',
      ),
      Allowance(
        'fushi/lib/src/platform/home_widgets/home_widget_live_activities.dart',
        bestKnownSink,
        2,
        '实时活动的进度显示（全书轴剩余时长、文件内墙钟与进度）',
      ),
      Allowance(
        'fushi/lib/src/platform/widget_snapshot_source.dart',
        bestKnownSink,
        1,
        '桌面小组件播放快照（显示）',
      ),
      Allowance(
        'fushi/lib/src/reader/reader_audiobook_panel.dart',
        bestKnownSink,
        1,
        '有声书面板整书进度条、时间与剩余时长共用的一个读口（显示）',
      ),
      Allowance(
        'fushi/test/helpers/best_known_position.dart',
        bestKnownSink,
        1,
        '测试共用的断言出口 bestKnownMs（fushi/test 与 integration_test 一律经它读；不得在别的测试文件再建同类包装函数，要读就 import 它）',
      ),
      Allowance(
        'packages/fushi_audio/lib/src/audiobook/playback_coordinator.dart',
        bestKnownSink,
        1,
        '有声书协调器把位置换算到句子时间轴的唯一出口（判音频在不在本屏、取整书句、取显示句都经它）',
      ),
      Allowance(
        'packages/fushi_audio/test/audiobook/playback_coordinator_test.dart',
        bestKnownSink,
        1,
        '协调器单测的断言出口',
      ),
      // ALLOWANCES-END
    ],
    coversEveryMount: true,
  );
}
