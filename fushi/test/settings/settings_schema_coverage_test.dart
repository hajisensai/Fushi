import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/diagnostics/jank_black_box.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/settings/material_settings_renderer.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_schema.dart';
import 'package:fushi/src/settings/settings_schema_floating_ball.dart';
import 'package:fushi/src/sync/remote_debug_service.dart';
import 'package:fushi/src/sync/texthooker_ws_client.dart';
import 'package:fushi/src/sync/texthooker_ws_client_manager.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show fushiM3eMenuAnimationStyle;
import 'package:fushi/src/utils/adaptive/page_backdrop_style.dart';
import 'package:fushi/src/utils/components/page_backdrop_layer.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart'
    show LibraryShapeBackdrop;
import 'package:fushi/src/web_adblock/web_adblock_service.dart';
import 'package:fushi_web_core/fushi_web_core.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../integration_test/helpers/effect_probes.dart';
import '../../integration_test/helpers/focus_driver.dart';
import '../../integration_test/helpers/schema_settings_verifier.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';
import '../helpers/book_stream_overrides.dart';

/// 这些设置在 widget/unit 覆盖 harness 里观测不到「真生效」（消费点在真实
/// WebView popup.js / 原生通知 / Android-only 更新路径 / 音量键回调 / 单例
/// 不进 settings DB），但各自有专项测试或登记为设备集成 backlog。映射到证据，
/// 让覆盖测试不对「别处已覆盖」的项裸喊 UNVERIFIED/FAIL，且强制每个 changed
/// 但未 effect-verified 的设置都必须有去处（no silent caps）。
/// 悬浮球三个场景（阅读器 / 漫画 / 视频）专属按钮勾选行的共同证据，见
/// [kCoveredElsewhere] 里对应那组的注释。
const String _kFloatingBallSceneButtons =
    'test/floating_ball/app_floating_ball_host_test.dart: 只显示为当前场景勾选的按钮 / '
    '各场景的勾选互不影响 / 勾选了但页面此刻没提供的专属按钮跳过';

const Map<String, String> kCoveredElsewhere = <String, String>{
  // 「外部 AI 操作时」：只影响外部 AI 经命令行 / MCP 的调用，页面上看不出效果。决定怎样
  // 拦下请求由 test/ops/ai_route_choice_routes_test.dart 与 ai_route_guard_test.dart 管，
  // 界面读写由 test/settings/ai_agent_route_section_test.dart 管。
  'ai/All features': 'test/ops/ai_route_choice_routes_test.dart',
  // 页眉 / 页脚分区手势（拍板台 JONk4qmF8V）：生效点是阅读器页眉 / 页脚的分区
  // 点按 / 长按，harness 设置页里没有阅读器。偏好编解码（宽松解码、不可绑动作丢弃）、
  // 分区命中（绑了的格子跑动作、没绑的落回整条栏）与「每个可绑动作在执行体里有
  // 分支」由专项单测咬住。
  'reading/Header left · Tap':
      'test/reader/reader_status_bar_test.dart（ReaderStatusBarActions + 分区手势）',
  'reading/Header left · Long press':
      'test/reader/reader_status_bar_test.dart（ReaderStatusBarActions + 分区手势）',
  'reading/Header center · Tap':
      'test/reader/reader_status_bar_test.dart（ReaderStatusBarActions + 分区手势）',
  'reading/Header center · Long press':
      'test/reader/reader_status_bar_test.dart（ReaderStatusBarActions + 分区手势）',
  'reading/Header right · Tap':
      'test/reader/reader_status_bar_test.dart（ReaderStatusBarActions + 分区手势）',
  'reading/Header right · Long press':
      'test/reader/reader_status_bar_test.dart（ReaderStatusBarActions + 分区手势）',
  'reading/Footer left · Tap':
      'test/reader/reader_status_bar_test.dart（ReaderStatusBarActions + 分区手势）',
  'reading/Footer left · Long press':
      'test/reader/reader_status_bar_test.dart（ReaderStatusBarActions + 分区手势）',
  'reading/Footer center · Tap':
      'test/reader/reader_status_bar_test.dart（ReaderStatusBarActions + 分区手势）',
  'reading/Footer center · Long press':
      'test/reader/reader_status_bar_test.dart（ReaderStatusBarActions + 分区手势）',
  'reading/Footer right · Tap':
      'test/reader/reader_status_bar_test.dart（ReaderStatusBarActions + 分区手势）',
  'reading/Footer right · Long press':
      'test/reader/reader_status_bar_test.dart（ReaderStatusBarActions + 分区手势）',
  // 外壳样式（PR #3397）：生效点是外壳侧栏 / 库页 / 色块墙 / 主题层表面形状，
  // harness 设置页里没有外壳与库页。偏好 → 应用主题 [FushiShellTheme] 扩展由
  // 专项单测咬住，各消费方只读这一份扩展。
  // 拼贴打磨（设计稿 G1）起「侧栏样式 / 库页布局 / 色块排法」三行改成带预览卡的
  // 自绘行（SettingsCustomItem → AdaptiveSettingsRow，不再是分段行），焦点遍历
  // （_focusedSettingsRow）不识别它们、不会再产出这三个 id；登记留作证据指针，
  // 偏好写穿与生效仍由下面的专项单测咬住；行布局（紧凑选择块、无溢出、焦点选中）
  // 由 test/settings/shell_style_preview_layout_test.dart 咬住。原先的整块组合
  // 预览行 appearance.shell_preview 已删（所有者反馈太占位置）。
  'appearance/Sidebar style':
      'test/settings/shell_style_settings_effect_test.dart（切色脊 → 主题扩展跟着变）',
  'appearance/Library layout':
      'test/settings/shell_style_settings_effect_test.dart（切封面网格 → 主题扩展跟着变）',
  'appearance/Block arrangement':
      'test/settings/shell_style_settings_effect_test.dart（选交错 → 主题扩展带上所选值）',
  'appearance/Smooth corners':
      'test/settings/shell_style_settings_effect_test.dart（关平滑圆角 → 主题扩展跟着变）',
  // 页面大标题样式三项（拍板台 DN2p82rNPg）：生效点是外壳页头大字与 Apple 大标题，
  // 设置页 harness 里没有外壳页头。
  'appearance/Title size':
      'test/utils/components/page_title_style_test.dart（比例 → 页头大字 / Apple 大标题字号）',
  'appearance/Title weight':
      'test/utils/components/page_title_style_test.dart（粗细 → 页名字重）',
  'appearance/Title color':
      'test/utils/components/page_title_style_test.dart（强调色 → 页名颜色）',
  // 「目标」子页（通用 › 学习计时与小组件页两处入口）：生效点是首页「今日」格 /
  // 「语言目标」格与小组件快照，harness 设置页里没有首页。目标记录的增删改走目标
  // 面板（自绘行，焦点遍历不产出 id），由面板与首页专项测试咬住；主目标 / 左右
  // 滑动 → 今日格由首页专项测试咬住；单位 → 快照 / 预设由快照与面板单测咬住。
  // harness 里没有目标记录时主目标只有「第一个目标」一项、观测不到变化。
  'general/Text unit':
      'test/platform/widget_snapshot_test.dart（词数目标）+ test/stats/study_goal_language_scope_test.dart（单位 → 预设）',
  'general/Main goal':
      'test/pages/home_dashboard_page_test.dart（今日格目标翻页 / 主目标 / 其余目标行）',
  'general/Swipe through':
      'test/pages/home_dashboard_page_test.dart（左右滑动：每日 / 全部目标）',
  'general/Layout':
      'test/pages/home_dashboard_page_test.dart（今日格总览版式：全部目标列表、矮格「还有 N 个」）',
  'general/Week starts on':
      'test/stats/study_goal_period_test.dart（周从周一 / 周日 / 周六开始：周窗口与 weekFromKey）',
  'general/Your goals':
      'test/stats/study_goal_language_scope_test.dart（目标面板新建 / 编辑 / 删除）',
  // 桌面小组件隐私（仅 Android）：生效点是推给原生侧的快照 `privacy` 字段与 Glance
  // 小组件渲染，harness 设置页里没有小组件。偏好 → 快照字段由快照单测咬住，原生侧
  // 隐藏标题 / 释义 / Profile 名见 docs/agent/android-widgets.md（设备验证）。
  'widgets/Hide titles':
      'test/platform/widget_snapshot_test.dart（privacy 原样进快照，内容不随之改变）',
  'widgets/Hide definitions':
      'test/platform/widget_snapshot_test.dart（privacy 原样进快照，内容不随之改变）',
  'widgets/Hide profile name':
      'test/platform/widget_snapshot_test.dart（privacy / profile 原样进快照）',
  // 「做完还要多久」（#5057）：生效点同样是推给原生侧的快照——关掉时
  // `WidgetSnapshotSource._showSrsEta` 不读 due_cost，输入里没有 etaMs，快照就不带
  // 估算文本；harness 设置页里没有小组件。
  'widgets/Show time to finish':
      'test/platform/widget_snapshot_test.dart（snapshot carries the estimate text only when cards are due：有 etaMs 才带 etaShort / etaLong）',
  // 首页「继续」混排 Audiobookshelf（opt-in）：生效点是首页 dashboard 的取数与混排，
  // harness 设置页里没有首页。
  'services/Show in Home Continue':
      'test/pages/home_dashboard_page_test.dart（opt-in 关着：不问服务器、不混排；'
      '打开后立即混进来）',
  // app 内浏览器（系统 › 浏览器）：生效点在全屏浏览页 / 标签页 WebView，harness 设置页
  // 没有浏览页。浏览页每次打开现读这些偏好。
  'webBrowser/Tab style':
      'test/pages/fushi_web_browser_shell_test.dart（桌面侧边栏 ↔ 顶部标签栏、偏好写穿）',
  'webBrowser/Hide toolbar while scrolling':
      'test/web_browser/web_browser_layout_test.dart（收起状态机 / 可收起判据）+ '
      'test/pages/fushi_web_browser_shell_test.dart（往下滚收成小地址条）',
  'webBrowser/Search engine':
      'test/web_browser/web_browser_search_engines_test.dart（选中引擎决定搜索地址）',
  'webBrowser/Dark mode for web pages':
      'test/web_browser/tab_view/web_browser_tab_view_logic_test.dart（forceDark 进 WebView 设置）',
  'webBrowser/Open desktop sites by default':
      'test/pages/fushi_web_browser_shell_test.dart（新标签页默认桌面版）',
  'webBrowser/Fushi handles video full screen':
      'test/web_browser/web_browser_fullscreen_test.dart（页内全屏脚本：接管 → 伪全屏；'
      '不接管 → 不改全屏 API）+ test/pages/web_browser_settings_page_test.dart（偏好写穿）',
  'webBrowser/Restore tabs from last time':
      'test/web_browser/web_browser_tabs_controller_test.dart（关闭会话持久化时不读不写）+ '
      'test/pages/fushi_web_browser_shell_test.dart（恢复上次的标签页）',
  // 音乐播放（无缝 / ReplayGain）：生效点是音乐引擎下发给独立 libmpv 实例的属性
  // （gapless-audio / prefetch-playlist / replaygain），harness 里没有在播的 mpv。
  // 设置值 → 引擎输出设置 → mpv 属性这条链由 music_player_engine_test 咬住。
  // 本批合入的三组新设置（拍板 R721ZgWVSB / EuOLprw_dV / zTedU_pOQF）：生效点分别在
  // 漫画阅读器的翻页手势、截屏识字浮层的制卡、视频页的聊天回放栏，harness 设置页里
  // 都没有。偏好 → 生效的链由各自专项测试咬住。
  // 漫画「反转方向键翻页」（反馈 uz_2m0E_Eu ④）：生效点是漫画页的键盘解析，harness
  // 设置页里没有漫画页；偏好 → resolveMangaArrowPageTurn(reverse:) 的链由专项测试咬住。
  'manga/Reverse arrow-key page turns':
      'test/shortcuts/page_turn_unify_test.dart（reverse 对调跨页方向校正结果；漫画页按 mangaReverseArrowPageTurn 传 reverse）',
  'manga/Swipe page-turn sensitivity':
      'test/media/manga/manga_swipe_sensitivity_test.dart（阈值 = 基准 / 灵敏度，注入手势 JS 后慢拖翻不翻页随值变）',
  'floatingBall/Frame the screenshot when adding a card':
      'test/lookup/screen_ocr_overlay_mining_frame_test.dart（开 → 制卡前弹框选；任一偏好关 → 不弹）',
  'video/Open chat replay automatically':
      'test/media/video/video_live_chat_panel_test.dart（videoLiveChatOpensOnLoad：设置开 → 换上聊天回放即开栏）',
  'video/Show names in chat replay':
      'test/media/video/video_live_chat_panel_test.dart（关掉「显示用户名」后不出发送者）',
  'music/Gapless playback': 'test/media/music/music_player_engine_test.dart',
  // 视频目录里发现的 CD / OST 收不收：生效点是扫描与下载入库，设置页里看不出。三档的效果
  // （先问 / 总是收 / 从不）由专项测试管。
  'music/Music found in video folders':
      'test/media/music/music_adopt_offers_test.dart + test/media/music/music_adopt_prompt_test.dart',
  'music/Open the player when playing':
      'test/pages/music/music_continue_listening_test.dart',
  // 歌词页 MV 背景（#4249）：生效点是正在开着的歌词页里的 MusicMvBackdropController
  // （harness 设置页里没有歌词页、也没有在播的曲目）。歌词页把偏好原样赋给
  // controller.enabled（music_lyrics_page.dart），开 / 关 / 再开对画面来源订阅的效果
  // 由专项测试咬住。
  // 歌词页背景三选一（MV / 流体 / 封面，设置 › 音乐 › 歌词「背景」页签）：由存量两键
  // 派生（MV 开关 + 流体样式），写入映射由 music_lyrics_settings_test 咬住；MV 开关 →
  // MusicMvBackdropController 的效果由专项测试咬住。
  'music/Background':
      'test/pages/music/music_lyrics_settings_test.dart + test/pages/music_lyrics_mv_backdrop_setting_effect_test.dart',
  // 全屏歌词动画：生效点是歌词页里的全屏动画层（harness 设置页里没有正在播的歌词页）。
  // 歌词页把这几项偏好原样交给宿主，宿主 → 样式 context 由专项测试咬住。
  'music/Animated lyrics style':
      'test/media/music/visualizer/lyric_visualizer_settings_effect_test.dart',
  'music/Random style for each song':
      'test/media/music/visualizer/lyric_visualizer_settings_effect_test.dart',
  'music/Animation intensity':
      'test/media/music/visualizer/lyric_visualizer_settings_effect_test.dart',
  'music/Animated lyrics text size':
      'test/media/music/visualizer/lyric_visualizer_settings_effect_test.dart',
  'music/Hide animated lyrics subtitles':
      'test/media/music/visualizer/lyric_visualizer_settings_effect_test.dart',
  'music/Animated lyrics subtitle content':
      'test/media/music/visualizer/lyric_visualizer_settings_effect_test.dart',
  'music/Animated lyrics subtitle size':
      'test/media/music/visualizer/lyric_visualizer_settings_effect_test.dart',
  'music/Animated lyrics subtitle font':
      'test/media/music/visualizer/lyric_visualizer_settings_effect_test.dart',
  'music/Animation background':
      'test/media/music/visualizer/lyric_visualizer_host_test.dart（宿主按请求画背景）',
  // 动作行：打开模型管理对话框；下载 / 删除与状态由专项测试咬住。
  'music/Audio analysis models':
      'test/media/music/analysis/music_analysis_wiring_test.dart',
  // 在线插件音质：生效点是插件曲目在 mpv 后端打开时经 musicPluginPlaybackHost.quality 取档，
  // harness 里没有插件也没有在播的 mpv。设置值 → 持久化 → 取流装配点拿到新档、清掉「只对这首」
  // 由 app_model_music_plugin_quality_test 咬住；只重开插件曲目 / 只重排下一首由
  // music_engine_reopen_current_test 咬住。
  'music/Online plugin quality':
      'test/models/app_model_music_plugin_quality_test.dart + test/media/music/music_engine_reopen_current_test.dart',
  // 逐曲断点续播：行为型偏好（只影响之后打开的曲目从哪开始放，无渲染树效果）。
  'music/Resume playback':
      'test/media/music/music_resume_test.dart + test/media/music/music_resume_session_test.dart',
  'music/ReplayGain': 'test/media/music/music_player_engine_test.dart',
  // 交叉淡入：设置值 → 引擎判衔接（MusicTransition）→ 双实例编排由 music_crossfade_test
  // 咬住；真 libmpv 上的样本级曲线 / 实时对齐在 music_crossfade_real_test。
  'music/Between songs':
      'test/media/music/music_crossfade_test.dart + test/media/music/music_smart_transition_test.dart',
  'music/Crossfade length': 'test/media/music/music_crossfade_test.dart',
  'music/Crossfade gapless tracks too':
      'test/media/music/music_crossfade_test.dart',
  // 预放大 / 独占 / DSD 采样率：设置值 → 引擎输出设置 → mpv 属性由
  // music_player_engine_test 咬住；真 libmpv 上的实际效果（volume-gain 电平、
  // WASAPI 独占 audio-out-params、DSD 逐文件 audio-samplerate）在
  // music_mpv_backend_real_test。
  'music/ReplayGain pre-amp': 'test/media/music/music_player_engine_test.dart',
  'music/Exclusive (bit-perfect) output':
      'test/media/music/music_player_engine_test.dart',
  'music/DSD to PCM sample rate':
      'test/media/music/music_player_engine_test.dart',
  // 响度扫描开关：生效点是后台 FFmpeg ebur128 写库，harness 没有 FFmpeg 与曲目。
  'music/Measure loudness of untagged tracks':
      'test/media/music/music_loudness_scanner_test.dart',
  // 在线歌词（LRCLIB）：生效点是 MusicLyricsService.resolve 是否出网，harness 没有在播的
  // 曲目。开关关闭即不出网、打开按标题 / 艺人 / 专辑 / 时长精确匹配由
  // music_lyrics_service_test 咬住。
  'music/Online lyrics (LRCLIB)':
      'test/media/music/lyrics/music_lyrics_service_test.dart',
  // 歌词来源列表里的 LRCLIB 启停（与歌词插件同一份有序列表）：生效点是 MusicLyricsService
  // 解析时问不问 LRCLIB，harness 没有在播的曲目。停用后不问 LRCLIB 由
  // music_lyrics_service_plugins_test 咬住，开关写入来源列表偏好由 music_lyrics_providers_test 咬住。
  'music/LRCLIB':
      'test/media/music/lyrics/music_lyrics_service_plugins_test.dart + test/pages/music/music_lyrics_providers_test.dart',
  // 查词时暂停：生效点在歌词页查词回调与桌面歌词点词（BUG-4198），都经
  // PlaybackHoldSet.acquire(pause: 设置值)，harness 设置页两者都没有；判据由
  // playback_hold_set_test 咬住。
  // 开关值经 MusicScrapeService 的 vgmdbEnabled 读取器交给 VgmdbProvider（关 = 不发请求）。
  'music/VGMdb lookup':
      'test/media/music/metadata/music_scrape_service_test.dart',
  // 开关值由 loadMusicServerBrowsers 读：开 = 来源清单里加 AppleMusicCatalogClient（带设置的
  // storefront），关 = 不加、不发请求。
  // （服务器曲库 2026-11-07 起住 设置 › 在线服务 › 媒体服务器，所以记在 services 名下。）
  'services/Apple Music catalog':
      'test/media/music/server/music_server_test.dart',
  // storefront 同一条测试咬住：开着时 catalog 客户端用的就是设置里的区域。
  'services/Storefront': 'test/media/music/server/music_server_test.dart',
  'music/Pause while looking up words':
      'test/media/music/lyrics/music_lyrics_page_logic_test.dart',
  // 歌词显示（设置 › 音乐 › 歌词「显示」页签）：生效点是歌词页 / MV 页里的 KaraokeLyricsView，
  // harness 设置页没有在播的曲目与歌词视图。非当前行三态（取代「模糊非当前行」，含旧布尔
  // 兼容读取）/ 字号 / 对齐 / 逐字高亮 → 偏好快照 → appearance.withDisplay、隐藏 / 清晰下
  // 非当前行的透明度与模糊层由 music_lyrics_settings_test 咬住；偏好 → 歌词页 appearance
  // 即时生效由 music_lyrics_page_test 咬住。
  'music/Other lines':
      'test/pages/music/music_lyrics_settings_test.dart + test/pages/music_lyrics_page_test.dart',
  'music/Lyrics text size': 'test/pages/music/music_lyrics_settings_test.dart',
  'music/Alignment': 'test/pages/music/music_lyrics_settings_test.dart',
  'music/Word-by-word highlight':
      'test/pages/music/music_lyrics_settings_test.dart',
  // 歌词副行三开关：设置值 → AppModel.musicLyricsShow* → 歌词页 KaraokeLyricsView
  // 的 appearance.showTranslation / showRomanization / showRuby 由 music_lyrics_page_test
  // 咬住；三个开关关掉后对应副行 / 注音不渲染由 karaoke_lyrics_view_test 咬住。
  'music/Show translation': 'test/pages/music_lyrics_page_test.dart',
  'music/Show romanization': 'test/pages/music_lyrics_page_test.dart',
  'music/Show furigana': 'test/pages/music_lyrics_page_test.dart',
  // 服务器曲库的码率上限：生效点是播放服务器曲目时向服务器要的流（直出 / 转码），harness
  // 里没有服务器。设置值 → musicServerBitrateLimit → streamFor 的直出 / 转码与信号路径源
  // 属性由 music_server_test 咬住。
  'services/Server streaming quality':
      'test/media/music/server/music_server_test.dart',
  // 音效（原图示均衡器）：body 逃生口页（曲线 / 竖推子 / 宽屏双栏），生效点是音乐 libmpv
  // 实例的 `af`，harness 里没有在播的 mpv。偏好 → 设置 → `af` 链由 music_audio_effects_test 咬住，真 libmpv 上的增益 / 关与全部
  // 中性时逐样本不变 / 与交叉淡入同链在 music_audio_effects_real_test，页面交互在
  // music_audio_effects_page_test。
  'music/Enable audio effects':
      'test/media/music/music_audio_effects_test.dart',
  'music/Bass': 'test/media/music/music_audio_effects_test.dart',
  'music/Bass turnover': 'test/media/music/music_audio_effects_test.dart',
  'music/Treble': 'test/media/music/music_audio_effects_test.dart',
  'music/Treble turnover': 'test/media/music/music_audio_effects_test.dart',
  'music/Balance': 'test/media/music/music_audio_effects_test.dart',
  'music/Stereo width': 'test/media/music/music_audio_effects_test.dart',
  'music/Mono': 'test/media/music/music_audio_effects_test.dart',
  'music/Swap left and right': 'test/media/music/music_audio_effects_test.dart',
  'music/Anti-clipping limiter':
      'test/media/music/music_audio_effects_test.dart',
  'music/Preamp': 'test/media/music/music_audio_effects_test.dart',
  // ASS 卡拉 OK 字幕默认显示：生效点是卡拉 OK 字幕页打开时选哪种叠加
  // （musicKaraokeDefaultOverlay），harness 设置页没有在播的曲目与 mpv；设置值 → 默认
  // 叠加的判据由 karaoke_stage_plan_test 咬住。
  'music/ASS karaoke subtitles':
      'test/media/music/karaoke/karaoke_stage_plan_test.dart',
  // 桌面歌词 / 锁屏歌词：生效点是 MusicLyricsLive（解析当前曲目歌词、按位置推当前行到
  // 原生悬浮窗 / 媒体会话副标题），harness 没有在播的曲目与原生窗口。开关开 = 弹窗推
  // 双行块与已唱高亮、关 = 隐藏 / 不给副标题、两项都关 = 不解析，由
  // music_lyrics_live_test 咬住。
  'music/Progressive line highlight':
      'test/pages/music/music_lyrics_settings_test.dart + test/media/music/karaoke/karaoke_lyrics_view_test.dart',
  'music/Desktop lyrics': 'test/media/music/lyrics/music_lyrics_live_test.dart',
  'music/Lyrics on the lock screen':
      'test/media/music/lyrics/music_lyrics_live_test.dart',
  // 听歌计入学习（D4）：生效点是 MusicStudyTracker 起停 StudyClock、写 study_segments，
  // harness 没有在播的曲目。开 = 在播即计、关 = 只在学习动作后的空闲窗口内计，由
  // music_study_tracker_test 咬住。
  'general/Count listening as study time':
      'test/media/music/music_study_tracker_test.dart',
  // 歌词页流体背景（动效 / 样式 / 饱和度）：生效点是歌词页的 MusicLyricsBackdrop，
  // harness 设置页没有歌词页。静态只渲染一次 / 样式切换 / 饱和度矩阵由
  // music_lyrics_backdrop_test 咬住。
  'music/Background motion': 'test/pages/music_lyrics_backdrop_test.dart',
  'music/Fluid style': 'test/pages/music_lyrics_backdrop_test.dart',
  'music/Background saturation': 'test/pages/music_lyrics_backdrop_test.dart',
  // 静态铺图（封面 / 自选图片）的模糊强度（反馈 z4z3oO-4Il）：生效点同上。强度 → 离屏图
  // 尺寸 / 重画由 music_lyrics_backdrop_test 咬住，滑条读写与显隐由
  // music_lyrics_settings_test 咬住。
  'music/Background blur':
      'test/pages/music_lyrics_backdrop_test.dart + test/pages/music/music_lyrics_settings_test.dart',
  // 网页广告拦截：生效点在 InAppWebView 的逐请求拦截 / cosmetic 注入，harness 设置页
  // 没有 WebView。总开关、订阅集、白名单都是 Rust 核心（fushi_web_core）的状态，行改动经
  // WebAdblockService 转成命令，由 web_adblock_service_test（开关 / 白名单下一次请求即生效、
  // 订阅集决定下载哪些列表、状态跨实例落盘）与 web_adblock_wiring_test（每次请求都交给策略）
  // 咬住；规则本身在 native/fushi_web_core 的 cargo 单测。
  'webBrowser/Block ads and trackers on web pages':
      'test/web_adblock/web_adblock_service_test.dart + test/web_adblock/web_adblock_wiring_test.dart',
  'webBrowser/EasyList': 'test/web_adblock/web_adblock_service_test.dart',
  'webBrowser/EasyPrivacy': 'test/web_adblock/web_adblock_service_test.dart',
  'webBrowser/AdGuard Chinese':
      'test/web_adblock/web_adblock_service_test.dart',
  'webBrowser/AdGuard Japanese':
      'test/web_adblock/web_adblock_service_test.dart',
  // 悬浮球「显示按钮文字」：生效点在悬浮球展开态（应用内球 / 系统球原生面），
  // 设置页 harness 里没有展开的悬浮球。行为由 floating_ball_labels_test 咬住。
  'floatingBall/Show button labels':
      'test/floating_ball/floating_ball_labels_test.dart',
  // 悬浮球「大小」「不透明度」：生效点在应用内悬浮球本体，设置页 harness 里没有球。
  // 球径 / 收起态不透明度驱动球面、偏好读写与夹值由 floating_ball_size_opacity_test 咬住。
  'floatingBall/Ball size':
      'test/floating_ball/floating_ball_size_opacity_test.dart',
  'floatingBall/Ball opacity':
      'test/floating_ball/floating_ball_size_opacity_test.dart',
  // 「跳转记录」顶栏图标开关（小说 / 漫画 / 视频三页共用，页面现读 jumpHistoryToolbar）：
  // 生效点在阅读 / 播放页顶栏，harness 设置页里没有这些页。行为由三页各自的专项测试咬住。
  'floatingBall/Jump history':
      'test/utils/jump_history_controls_test.dart + '
      'test/media/video/video_jump_history_test.dart + '
      'test/media/manga/reader/manga_jump_history_chrome_test.dart',
  // 视频「续播」（关 / 仅长视频 / 全部）：生效点是打开剧集时的起点，harness 里没有播放页。
  // 判据 resolveVideoStart 由 video_resume_test 咬住，播放页读偏好走它由静态守卫咬住。
  'video/Resume playback':
      'test/media/video/video_resume_test.dart + '
      'test/media/video/video_lifecycle_static_test.dart（播放页起点认 resolveVideoStart）',
  // 配字幕的固定选项：生效点是字幕下载的排序与控制通道的识别拦截，harness 里没有。
  'video/Preferred subtitle format':
      'packages/fushi_engine/test/media/video/subtitle/subtitle_user_choices_test.dart + '
      'test/ops/ctl_video_subtitle_choice_routes_test.dart',
  'video/When AI finds no subtitle':
      'test/ops/ctl_video_subtitle_choice_routes_test.dart',
  // 视频「下一集顺序」（顺序 / 随机）：生效点是自动连播选下一集，harness 里没有播放页。
  // 选集判据由 video_playlist_order_test 咬住，连播接线由静态守卫咬住。
  'video/Next episode order':
      'test/media/video/video_playlist_order_test.dart + '
      'test/pages/video_playlist_auto_advance_guard_static_test.dart',
  // 吉祥物图标换色开关：生效点是全局 appLogoFollowsAccent 与 AccentLogoImage
  // 的着色——harness 设置页里没有 logo 渲染面，渲染输入无变化。行为由
  // theme_app_icon_link_test（发布到全局开关）与 accent_logo_image_test 咬住。
  'appearance/Logo follows theme color':
      'test/models/theme_app_icon_link_test.dart + test/widgets/accent_logo_image_test.dart',
  // 吉祥物光晕开关：生效点是全局 mascotGlowEnabled 与悬浮球吉祥物上的
  // MascotGlow 光晕层——harness 设置页里没有展开的悬浮球，渲染输入无变化。行为由
  // theme_app_icon_link_test（发布到全局开关）与 mascot_glow_test（光晕层）咬住。
  'appearance/Mascot glow':
      'test/models/theme_app_icon_link_test.dart + test/utils/components/mascot_glow_test.dart',
  // NSFW 两个开关（拍板台 w04vrhUAaX；qiqSbvdxrk 起从外观挪到「通用 › 作品隐私」，
  // id 与偏好键不变）：生效点是库页 / 继续卡的封面框（模糊）与
  // 制卡时的卡图（模糊副本）——harness 设置页里既没有库页封面也不制卡。封面框读
  // ShelfCoverNsfw 打模糊、制卡图片开关关 / 开的行为由 media_nsfw_test 咬住。
  'general/Blur NSFW covers': 'test/media/nsfw/media_nsfw_test.dart',
  'general/Blur card images too': 'test/media/nsfw/media_nsfw_test.dart',
  // 上锁作品（拍板台 qiqSbvdxrk）：「显示已上锁的作品」是内存里的会话状态（不落
  // 偏好，打开要过口令 / 系统验证），口令摘要随上锁标记同步——harness 设置页里既
  // 没有库页也没有上锁作品。解锁 / 重新藏、口令设 / 改 / 删的验证规则与显示口径由
  // media_lock_test 咬住。
  'general/Show locked titles': 'test/media/privacy/media_lock_test.dart',
  'general/Unlock passcode': 'test/media/privacy/media_lock_test.dart',
  'general/Remove unlock passcode': 'test/media/privacy/media_lock_test.dart',
  // 墨水屏每 N 页全刷：生效点是小说三种 view mode 与漫画阅读器的翻页计数和全刷画布，
  // harness 设置页里没有阅读器。间隔值 → 每 N 次翻页触发一次、0 = 关、阅读器接线由
  // eink_full_refresh_test 咬住。
  'appearance/E-ink full refresh': 'test/reader/eink_full_refresh_test.dart',
  // 词典统一 M3E 配色：生效点在查词弹窗 WebView 里的 popup.js / popup.css，
  // harness 没有 WebView。注入接线、默认值与 CSS 层由
  // popup_dict_unified_style_test 咬住。
  'lookup/Unify dictionary styles':
      'test/pages/popup_dict_unified_style_test.dart',
  // 简繁互查开关：生效点是引擎 flag（中文查词多出另一种字形的变体），harness 没有装
  // 中文词典。开关→判据由 app_model_search_pure_logic_test 咬住，远端接线由
  // remote_lookup_request_language_test，引擎 flag 关/开由
  // native/fushidicts/tests/chinese_simp_trad_lookup_test.cpp。
  'lookup/Match simplified and traditional Chinese':
      'test/models/app_model_search_pure_logic_test.dart + test/sync/remote_lookup_request_language_test.dart',
  // v101 更新提醒的五个开关：写 prefsRepo（changed=true），生效点在
  // UpdateFeedService.publishBatch——关掉的域整批丢弃（不投递/不红点/不通知）、
  // 系统通知总开关只掐通知不掐红点。harness 里没有投递方（订阅检查、漫画刷新、
  // 扩展索引、版本检查都要联网），观测不到。行为由服务层用例逐条咬住：
  // 「关掉的域整批丢弃」「系统通知总开关只关通知不关红点」。
  'system/Notify about new anime episodes':
      'test/updates/update_feed_service_test.dart（关掉的域整批丢弃）',
  'system/Notify about new manga chapters':
      'test/updates/update_feed_service_test.dart（关掉的域整批丢弃）',
  'system/Notify about manga extension updates':
      'test/updates/update_feed_service_test.dart（关掉的域整批丢弃）',
  // 视频扩展域与上面四个域同一条机制：开关经 UpdateFeedKind.enabledPrefKey 落
  // prefsRepo，publishBatch 按 kind 整批丢弃，与具体域无关；该域的投递归属另由
  // mihon_extension_update_probe_test「视频扩展域：投递落 animeExtension」咬住。
  'system/Notify about video extension updates':
      'test/updates/update_feed_service_test.dart（关掉的域整批丢弃） + '
      'test/updates/mihon_extension_update_probe_test.dart（视频扩展域投递落 animeExtension）',
  // 小说插件扩展域：同一条机制（开关经 enabledPrefKey 落 prefsRepo）；投递归属由
  // mihon_extension_update_probe_test「小说插件域：投递落 novelExtension」咬住。
  'system/Notify about novel plugin updates':
      'test/updates/update_feed_service_test.dart（关掉的域整批丢弃） + '
      'test/updates/mihon_extension_update_probe_test.dart（小说插件域投递落 novelExtension）',
  // 扩展后台自动更新（mihon_extension_auto_update）：写 prefsRepo（changed=true），
  // 生效点是启动期的扩展更新探针——AppModel 按开关决定给不给
  // ExtensionAutoUpdater、以及 dueOnStart 是否含各扩展域。harness 里没有
  // Mihon sidecar 与扩展仓库索引，观测不到。行为由探针层用例咬住：「关着（autoUpdate
  // = null）不装只投递」「开着且空闲装同签名的」「不空闲一个都不装」「dueOnStart
  // 启动轮照查」。
  'system/Auto-update extensions in the background':
      'test/updates/mihon_extension_update_probe_test.dart（关着不装 / 开着且空闲才装 / dueOnStart）',
  // 媒体库在线作品自动补新集（video_library_auto_update，PR#2493）：写 prefsRepo
  // （changed=true），生效点是后台调度器里番剧新集域的补集探针——要联网取媒体服务器
  // / 在线源的新集，harness 观测不到。接线 updateCheckKindGate 由调度器用例咬住：
  // 关掉它提醒开着也不跑、关提醒不停补集。
  'system/Auto-add new episodes to the video library':
      'test/updates/update_check_scheduler_test.dart（番剧新集域只看 '
      'video_library_auto_update，不看提醒开关）',
  // 「关闭时最小化到托盘」：只在 Windows 显示（visible: hostPlatform.isWindows），Linux CI
  // 的 harness 看不到它，Windows 本机才会枚举到。写 prefsRepo 后推给原生托盘通道，
  // 生效点在原生侧拦 SC_CLOSE；由托盘通道用例与原生关闭契约守卫咬住。
  'system/Minimize to tray when closing':
      'test/platform/desktop/desktop_tray_test.dart（开关变化立即重推 closeToTray；'
      '原生只拦 SC_CLOSE 且受 close_to_tray_ 门控）',
  'system/Notify about app releases':
      'test/updates/update_feed_service_test.dart（关掉的域整批丢弃）',
  'system/System notifications':
      'test/updates/update_feed_service_test.dart（总开关只关通知不关红点）',
  // 「反馈有新回复时通知我」：写 prefsRepo（changed=true），生效点是移动端后台任务
  // 的排 / 撤与桌面定时 tick 的系统通知——harness 里没有 workmanager 与本机反馈。
  // 行为由服务层用例咬住：「开 + 有未结案 → 排；关 → 撤」「关着 → 不发请求」。
  'system/Notify me of feedback replies':
      'test/feedback/feedback_reply_background_test.dart（开关 ↔ 后台排程 / tick）',
  // 「自动发送闪退日志」：故意不进 settings DB——启动即闪退时数据库还没打开也要读得到，
  // 存在错误日志目录的 crash_report_state.json（CrashReporter 单例），harness 的 prefs
  // 快照观测不到（changed=false）。生效点是下次启动的闪退报告流程，由服务层用例咬住：
  // 「默认关、改了落盘」「开着时启动即闪退直接提交、不弹提示」。
  'system/Automatically send crash logs':
      'test/feedback/crash_report_test.dart（开关落盘 / 开着时启动前直接提交）',
  // 「发送使用统计」：写 prefsRepo（changed=true），生效点是 UsageHeartbeat 每个 tick
  // 读开关、提交反馈时 usageStatsInstallIdForFeedback 读开关——harness 里没有心跳与
  // 反馈提交。行为由服务层用例咬住：「关掉开关不发」「关掉后反馈不带安装 id」。
  'system/Share usage statistics':
      'test/updates/usage_heartbeat_test.dart（关掉开关不发心跳、反馈不带安装 id）',
  // v92 阅读空闲门（分钟）：写 prefsRepo（changed=true），生效点是阅读器建
  // StudyClock 时读一次 appModel.prefsRepo.readingIdleTimeout——harness 里没有阅读器。
  // 空闲门行为由 study_clock_test「阅读空闲门」用例咬住，接线由
  // statistics_write_convergence_guard_test ⑤ 咬住。
  'general/Idle timeout':
      'test/media/audiobook/study_clock_test.dart（空闲门）+ '
      'test/tools/statistics_write_convergence_guard_test.dart',
  // 「功能模块」里**有底栏 tab 的那些**（首页 / 库页 / 浏览 / 查词 / 浏览器扩展）
  // 自 #2198 起不再是 schema 开关行，而是自绘的 NavModuleOrderList（开关 + 拖拽 /
  // 上下移排序），本 harness 的焦点遍历不把它当 switchRow 驱动，故不在本表登记。
  // 开关生效（tab 隐藏）由 home_page_tabs_test / home_module_home_optional_test 咬住，
  // 排序与列表交互由 test/models/module_nav_order_test.dart 与
  // test/settings/nav_module_order_list_test.dart 咬住。
  // 互联「允许已配对设备读写本机配置」（host 侧许可，默认关）。写 prefsRepo
  // （changed=true），生效点在 **HTTP 端点**里：host 收到 GET/PUT
  // /api/interconnect/profile 时先查这个开关，关着回 403。harness 里没有起 server、
  // 也没有 TLS 会话与已配对 peer，探不到。由专项测试逐条咬住：开关默认关、开启后
  // 可用、依赖未接线时即使开着也不可用、以及端点三道门（TLS → peer token → 能力
  // → 本开关）的顺序守卫。
  "interconnect/Read and write this device's profiles":
      'test/sync/interconnect_profile_transfer_test.dart',
  // 互联「允许已配对设备远程更新本机」（反馈 Pp8XPyve0N，host 侧许可，默认关）。
  // 生效点在 **HTTP 端点** /api/host/update：每次 POST 实时读开关，关着回
  // remote_update_disabled。harness 里没有起 server，探不到；端点门禁（开关 / 平台 /
  // 信任区 / nonce）由专项测试咬住，开关实时读由 host_self_update_service_test 咬住。
  'interconnect/Update this device remotely':
      'test/sync/fushi_sync_server_host_update_test.dart',
  // 「跟随已配对设备自动登录」（client 侧）与「允许已配对设备自动登录我的账户」
  // （host 侧总闸）：生效点分别在首页后台 tick 的 LeaderboardPairedLogin（开关关 =
  // 一个请求都不发）与 HTTP 端点 /api/interconnect/leaderboard-link（关着回 403
  // disabled）。harness 里没有起 TLS server 与已配对 peer，探不到；由专项测试咬住。
  "interconnect/Sign in with a paired device's account":
      'test/leaderboard/leaderboard_paired_login_test.dart',
  'interconnect/Sign in to my account automatically':
      'test/leaderboard/leaderboard_paired_login_test.dart',
  // 互联「为对端转码视频」（host 侧许可，默认开）。写 prefsRepo（changed=true），
  // 生效点同样在 **HTTP 端点**里：host 每次处理 /streamurl 与 /api/capabilities 时
  // 实时读它，关着就退回原文件直传、能力位报 false。harness 里没有起 server，探不到。
  // 由专项测试咬住：能力位随开关实时翻转、关着时报了画质档也退回直传。
  'interconnect/Transcode video for peers':
      'test/sync/fushi_sync_server_transcode_test.dart',
  // 「互联主机」AI 转发（host 侧许可，默认开）。写 prefsRepo（changed=true），生效点在
  // **HTTP 端点**：sync server 每次处理 `/api/capabilities` 与 `/api/ai/relay/*` 都现读
  // 该偏好，关着就不声明 aiRelayV1、转发请求被拒。harness 里没有起 server，探不到。
  "interconnect/Use this device's AI providers":
      'packages/fushi_engine/test/ai/ai_relay_host_test.dart（关掉后能力位消失、'
      '转发请求被拒）',
  // 游戏串流「允许远程启动」（host 侧许可，默认关，只在 Windows 出现）。写
  // prefsRepo（changed=true），生效点在 **HTTP 端点**：app 把
  // `prefsRepo.gameStreamRemoteLaunchEnabled` 实时注入成 host 的
  // `isLaunchEnabled`（app_model），`/api/game-stream/launch` 每次处理都读它，关着就
  // 403 `disabled`、不起进程。harness 里没有起 server，探不到。由专项测试咬住。
  'interconnect/Launch games remotely':
      'packages/fushi_engine/test/game_stream_launch_settings_test.dart',
  // 「功能模块」后加的四个横切开关（听书/制卡/在线服务/同步备份）。它们**没有底栏
  // tab**，homeActiveTabs 那套用例咬不到；写 prefsRepo（changed=true）之后能观测到的
  // 生效点是**设置一级分类整条消失**（列表 + 搜索索引），而 harness 观测的是本行自己
  // 所在的那棵渲染树，看不到「另一条 destination 没了」。由专项测试逐个模块咬住：
  // 关掉它 → 名下分类从可见列表消失、从搜索索引消失，且不波及别的分类。
  'navigation/Listening': 'test/settings/settings_module_gating_test.dart',
  'navigation/Card creation': 'test/settings/settings_module_gating_test.dart',
  'navigation/Online services':
      'test/settings/settings_module_gating_test.dart',
  'navigation/Sync & backup': 'test/settings/settings_module_gating_test.dart',
  // Media tracking（ModuleId.tracking，默认关）：同上，没有底栏 tab；生效点是
  // 「设置 › 媒体追踪」分类与「首页追踪」面板行消失，运行时（不同步、不上报）由
  // preferences_repository_test / module_registry_test 咬住。
  'navigation/Media tracking':
      'test/settings/settings_module_gating_test.dart（Media tracking module off）',
  // AI（2026-10-13 起独立模块）：同上，生效点是「设置 › AI」整条分类消失，另有
  // 运行时投影（每个 AiFeature 解析不到提供商）由 preferences_repository_test 咬住，
  // 各页入口由 test/models/ai_module_gate_guard_test.dart 守。
  // AI 模块的开关行标签取自它的设置分类标题（2026-10-13 起是 LLM 子页的「LLM」，
  // 见 settings_module_labels_match_nav_test）。
  'navigation/AI': 'test/settings/settings_module_gating_test.dart',
  // 漫画观看偏好五项。写 prefsRepo（changed=true），生效点全部在**漫画阅读器的
  // WebView 文档**里——这些值被注入成 CSS 过渡声明 / JS 常量（ZOOM_SENS、
  // TAP_ZONE_PAGING、IS_RTL、PAGE_ANIM），widget harness 里没有 WebView，也就没有
  // 可探的渲染输入。由 manga_overlay_html_test 逐项咬住：同一份生成器在不同参数下
  // 必须产出不同的文档（缩放上下限/灵敏度、点击翻页开关与 RTL 镜像、三种翻页动画
  // 各自的过渡声明），阅读方向另有既有的 RTL 几何用例。
  // v112 漫画阅读器的两项全局默认（阅读模式 / 图片缩放）：写 prefsRepo
  // （changed=true），生效点是阅读器按 MangaReaderPreferences 铺页面几何——
  // 布局枚举决定页序与滚动方向、缩放模式决定每页的投影矩形，harness 里没有
  // 挂漫画阅读器也就没有可探的几何。由偏好模型与几何用例逐项咬住：稀疏覆盖
  // 的合并/序列化往返，以及六种缩放模式各自的目标矩形。
  'manga/Reading mode':
      'test/media/manga/manga_reader_preferences_test.dart + '
      'test/media/manga/manga_page_geometry_test.dart',
  'manga/Image scaling':
      'test/media/manga/manga_reader_preferences_test.dart + '
      'test/media/manga/manga_page_geometry_test.dart',
  // AI 分镜逐格导航：写 appModel（changed=true），生效点全在阅读器里——开关关着
  // 时既不建 ONNX detector 也不接管翻页，harness 里没有挂漫画阅读器。由源码守卫
  // 咬住两个消费点确实都按这个开关收口（并且用的是四值枚举语义而不是裸比
  // spread/webtoon），以及检测本身的预处理/释放契约。
  'manga/AI panel navigation':
      'test/media/manga/manga_panel_detection_offload_guard_test.dart'
      '（两个消费点都按开关 + isWebtoon 收口）'
      ' + packages/fushi_engine/test/panel_detection_test.dart（检测契约）',
  // 一键制卡按分格裁图：写 appModel（changed=true），生效点是阅读器制卡时的
  // 裁切决策（resolveMangaCardImagePlan 的 cropToPanelByDefault），harness 里
  // 没有挂漫画阅读器。决策函数按开关取舍、阅读器把这个开关接进决策，两件事
  // 都在同一个测试文件里咬住。
  'manga/Crop one-click cards to the panel':
      'test/media/manga/manga_mining_crop_test.dart'
      '（cropToPanelByDefault 决策 + 阅读器接线守卫）',
  'manga/Reading direction': 'test/media/manga/manga_overlay_html_test.dart',
  // 制卡例句范围（按句 / 前后各一句 / 整段）：生效点是漫画阅读器查词制卡时截例句
  // （manga_lookup_mining_controller 读偏好 → cutMangaMiningSentence），harness 里没有
  // 挂漫画阅读器。截句三档与未知键回默认由专项用例咬住。
  'manga/Mining sentence range':
      'test/media/manga/reader/manga_mining_sentence_test.dart'
      '（cutMangaMiningSentence 三档 + MangaMiningSentenceScope.fromKey 回默认）',
  // 导入后自动识别文字：生效点是入库事件钩子（AppModel 订阅 MangaImportEvents →
  // runAutoMangaOcrForImportedBook），harness 里不导入漫画。开着时排 / 自带文字层与
  // 导入方自理时不排、设置项与订阅接线由专项用例咬住。
  'manga/Recognize text after import':
      'test/media/manga/manga_import_auto_ocr_test.dart'
      '（导入钩子排 / 不排 + 设置项与订阅接线守卫）',
  // 「OCR 忽略振假名」（漫画页 / 模型页两处入口同一偏好）：生效点是 CtcColumnOcrRecognizer
  // 识别前裁注音带（开关两态逐列断言）与缓存签名 `_noruby` 后缀；harness 设置页没有 OCR 会话。
  'manga/Ignore furigana': 'test/ocr/ocr_ruby_trim_test.dart',
  'models/Ignore furigana': 'test/ocr/ocr_ruby_trim_test.dart',
  // 作品名挂到分类标签下：开关由 Anki 标签组装读取（开 = `<分类>::<作品名>`，关 = 平级）；
  // 默认受「加来源分类标签」门控 disabled，harness 驱动不动属预期。
  'cardCreation/Nest title tags under the category tag':
      '../packages/fushi_anki/test/note_tags_nested_title_test.dart',
  // 连续收听提醒的间隔档位：默认受「连续收听提醒」开关门控 disabled，harness 驱动不动属
  // 预期；生效点（档位改了对正在进行的这一轮立即生效、档位外存值归档）由单测守。
  'general/Remind after': 'test/media/listening_reminder_test.dart',
  // 连续收听提醒开关本身：生效点是全局收听计时器（开 = 播放中按档位计时到点提醒，
  // 关 = 停计时清计数），harness 设置页里没有在播的播放器。开 / 关对计时器的效果由
  // listening_reminder_test 咬住，开关经 enableListeningReminder 接到 AppModel 由
  // listening_reminder_app_test 咬住。
  'general/Listening break reminder':
      'test/media/listening_reminder_test.dart + test/media/listening_reminder_app_test.dart',
  // 句子音频来源：生效点在制卡 ffmpeg 抽音参数（中置声道 pan 滤镜 / 音轨选择）。
  'cardCreation/Sentence audio source':
      'test/mining/sentence_audio_source_test.dart',
  'manga/Default zoom': 'test/media/manga/manga_overlay_html_test.dart',
  'manga/Zoom sensitivity': 'test/media/manga/manga_overlay_html_test.dart',
  'manga/Page turn animation': 'test/media/manga/manga_overlay_html_test.dart',
  // 翻页动画速度 / 拖动跟手：同上，生效点是注入文档的 PAGE_ANIM_MS / FOLLOW_DRAG
  // 与跟手手势机。注入串由 overlay 用例咬住，跟手的提交 / 回弹 / 阻尼由真跑生成
  // 脚本的 node 用例咬住，偏好映射另有专项。
  'manga/Animation speed':
      'test/media/manga/manga_overlay_html_test.dart（PAGE_ANIM_MS 三档）'
      ' + test/media/manga/manga_page_animation_prefs_test.dart（值域）',
  'manga/Follow finger while dragging':
      'test/media/manga/manga_swipe_follow_js_test.dart（跟手行为）'
      ' + test/media/manga/manga_overlay_html_test.dart（FOLLOW_DRAG 注入）',
  'manga/Tap edges to turn pages':
      'test/media/manga/manga_overlay_html_test.dart',
  // 跨页偏移 / 宽页独占：写 prefsRepo（changed=true），生效点是阅读器打开书时
  // 用它们构建 spread 序列（_buildSpreadsFor），harness 里没有阅读器。配对算法
  // 是纯函数 buildMangaSpreads，由专项测试逐场景咬死（含「每页恰好出现一次且
  // 升序」这条丢页守卫）。
  'manga/Spread offset':
      'test/media/manga/manga_wide_page_spread_test.dart（跨页偏移 0/1）',
  'manga/Wide pages alone':
      'test/media/manga/manga_wide_page_spread_test.dart（宽页独占 + 页序重对齐）',
  // 底色：写 prefsRepo（changed=true），生效点在阅读器——WebView 文档的
  // html,body 背景 + 页面 Scaffold 底色两处同源，harness 里没有阅读器。由专项
  // 测试咬住「偏好值域往返」与「注入的文档真的换了背景且不残留旧的 #000」。
  'manga/Background':
      'test/media/manga/manga_overlay_background_tap_zone_test.dart（底色注入）'
      ' + test/media/manga/manga_tap_zones_test.dart（值域往返）',
  // 点击热区布局：同上。几何与 RTL 镜像是纯函数（mangaTapZones），由
  // manga_tap_zones_test 逐布局咬死；注入串由 overlay 专项测试咬住。
  'manga/Tap zone layout':
      'test/media/manga/manga_tap_zones_test.dart（四种布局几何 + RTL 镜像）'
      ' + test/media/manga/manga_overlay_background_tap_zone_test.dart（注入表）',
  // 顶栏悬浮/固定：写 prefsRepo（changed=true），生效点是阅读器打开书时读一次
  // appModel.prefsRepo.mangaChromeFloating 决定栏形态与正文让位——harness 里没有阅读器。
  // 由 manga_reader_chrome_test 咬住让位/绘制两条纯函数，manga_fushi_page_test
  // 「悬浮顶栏」用例咬住偏好 → 页面形态的接线。
  'manga/Floating toolbar':
      'test/media/manga/manga_reader_chrome_test.dart + '
      'test/pages/manga_fushi_page_test.dart（悬浮顶栏）',
  // BUG-2450：在线源封面磁盘缓存保留天数。写 prefsRepo（changed=true），生效点是
  // MihonCoverCache.maxAge（过期条目下次读取删掉重取），harness 里没有封面缓存
  // 目录可探。由专项测试咬住：过期封面重新联网、未过期命中磁盘、偏好改动即时
  // 写穿到已建 manager 的缓存实例。
  // 继续阅读落点（跳过读完的章节 / 最后阅读位置）。写 prefsRepo（changed=true），生效点是
  // 打开在线漫画作品时 continueMangaChapterIndex 按偏好挑章——harness 里没有在线
  // 漫画作品可开。由专项测试咬住：偏好键默认/回落/写穿 DB，以及两种口径各自落到
  // 哪一章、从第几页开始的纯函数。
  'manga/Reopen at':
      'test/media/manga/manga_resume_point_test.dart（偏好写穿 + 两种口径选章）',
  'manga/Cover cache retention':
      'test/media/manga/manga_cover_retry_test.dart（maxAge 过期重取 + 偏好写穿）',
  // galgame 窗口超分三态开关（PR#430）。写 prefsRepo（changed=true），生效点整条在
  // 本进程之外 —— 改写 Magpie 自己的 config.json、拉起 / 收掉一个独立的 Magpie 进程、
  // 由它去做全屏缩放，widget harness 里没有任何可探的渲染输入；而且它 Windows-only，
  // CI（Linux）连控件都不该渲染。由三层专项测试咬住：三态 → 后端裁决的纯函数、
  // profile 增量改写的每一条降级分支、以及「开/关对称」的生命周期编排（含退出清理、
  // 启动期孤儿对账、第二局仍能拉起），外加 native 广播监听的源码守卫。
  'lookup/Game window upscaling':
      'test/mining/magpie_upscaling_test.dart + '
      'test/mining/magpie_native_guard_test.dart + '
      'test/mining/magpie_installer_test.dart',
  // 游戏内查词开关（KiriKiri/KAGEX）。写 prefsRepo（changed=true），生效点整条在
  // 本进程之外：置 header->lookup_enabled → 注入进游戏进程的 hook 装 TJS 传感器 →
  // 卡片像素经共享内存回投、由**游戏自己的渲染树**画出来。widget harness 里既没有
  // 目标游戏进程也没有共享内存，没有任何可探的渲染输入；且 Windows-only，CI（Linux）
  // 连控件都不该渲染。由四层专项测试咬住：Dart 侧命中→定位→投帧的契约测试、native
  // 侧 v14 契约测试（区寻址 + 帧闸门 + ShouldApplyLookupFrame 真值表）、会话 replay
  // （7 个变异体实测全红），以及禁止把查词链路搬回游戏进程的源码扫描守卫。
  // galgame 台词浮窗的九项外观设置（PR#938）。写 prefsRepo（changed=true），生效点
  // 全部在 runner 自有的 Win32 分层窗里：Direct2D/DirectWrite 直绘，widget harness
  // 既没有那个 HWND 也没有渲染目标，没有任何可探的渲染输入；而且整条 Windows-only，
  // CI（Linux）连控件都不该渲染。由三层源码守卫咬住：
  //   ① appearance 守卫：每个字段都真的过 MethodChannel 落进 native style，并被
  //      对应的绘制点消费（不是「接进来了但没人读」）；
  //   ② lyric-style 守卫：描边/字重的门控与**默认值等于改造前硬编码值**；
  //   ③ ruby-render 守卫：行距门控与默认行高恒等 1.0。
  // ②③ 那两条默认值断言是这批登记的前提：可配置化如果顺手改了默认观感，
  // 「没探针」就会变成「没人发现所有老用户的浮窗都变样了」。
  // hook 台词浮窗的交互三件套（单击查词 / 工具条自动隐藏 / 穿透时是否拦截鼠标）。
  // 写 prefsRepo（changed=true），生效点全在 runner 自有的 Win32 分层浮窗里：
  // 前者是 native 的 click_lookup_enabled_ 门控，后两者一个决定工具条窗显不显示、
  // 一个决定穿透态要不要铺行盒 catch fill——本进程内没有任何可探的渲染输入，故无
  // 适用探针。由偏好行为用例 + runner 源码守卫咬住（含「设置项必须 live 下发」
  // 这条：只落盘不推 channel = 开关本局不生效，要退出重进一局）。
  //
  // 「查词触发方式」是下拉（picker）不是开关。它以前根本不在 _focusedSettingsRow 的
  // 识别名单里，所以既不在遍历中、也不在此表——现在两者都补上了（见本表末尾「下拉型
  // 设置项」那一段）。
  // 台词朗读（Game › Line read-aloud）四项：写进 GalLineTtsSettings JSON，生效点是
  // GalLineTtsPlayer（harness 里没有文本钩子和 TTS 引擎）。decideGalLineTts 咬住
  // 自动朗读开关与「读哪些句子」，播放器测试咬住音量 / 倍速原样传给播放。
  'game/Auto-read lines': 'test/lookup/gal_line_tts_test.dart',
  'game/What to read': 'test/lookup/gal_line_tts_test.dart',
  'game/TTS volume': 'test/lookup/gal_line_tts_test.dart',
  'game/TTS speed': 'test/lookup/gal_line_tts_test.dart',
  'game/Tap a word to look it up':
      'test/lookup/gal_hook_overlay_interaction_prefs_test.dart',
  // 台词平时变淡 / 隐藏：生效点在 runner 自有的 Win32 覆盖窗；偏好 → show 载荷由下面两条
  // 咬住，收起 / 亮出的时机由 runner 的 caption_idle_reveal_test.cpp 咬住，真显示要真机。
  'game/Hide text when idle':
      'test/lookup/gal_hook_overlay_interaction_prefs_test.dart + '
      'test/settings/gal_hook_toolbar_labels_effect_test.dart + '
      'DEVICE: hook overlay caption idle hide',
  'game/Auto-hide the toolbar':
      'test/lookup/gal_hook_overlay_interaction_prefs_test.dart',
  'game/Caption still catches clicks while clicking through':
      'test/lookup/gal_hook_overlay_interaction_prefs_test.dart',
  // 台词折叠开关。写 prefsRepo（changed=true），生效点在 TexthookerService 这个
  // 进程级单例的 buffer 折叠上——harness 里没有跑着的 hook 会话，也就没有可探的
  // 输入。由折叠判据的纯函数用例 + service 级行为用例咬住（前缀/后缀/等长/过短
  // 四种形状 + 关掉开关必须退回旧的逐条追加行为）。
  'game/Merge split dialogue lines':
      'test/sync/texthooker_progressive_fold_test.dart',
  'game/In-game dictionary lookup':
      'test/lookup/gal_ingame_lookup_contract_test.dart + '
      'native/galgame_hook/tests/lookup_ipc_contract_test.cpp + '
      'native/galgame_hook/tests/lookup_session_replay_test.cpp + '
      'native/galgame_hook/tests/kirikiri_lookup_source_guard_test.py',
  // BUG-2066：游戏内查词卡独立尺寸开关。写 prefsRepo（changed=true），生效点在
  // runner 的直连覆盖窗（真实 HWND + WebView2），本进程内没有可探的渲染输入。
  // 由 test/lookup/gal_card_size_cap_test.dart 咬住这个开关唯一的行为后果：
  // galCard route 读 gal 那组键、桌面 route 继续读 overlay 那组，两组值不互串；
  // 关掉开关时跟随 app 内共享值。
  // 归属：与 #938 同一条理由，本项已从 settings_schema_lookup.dart 移进
  // settings_schema_game.dart 的双重 Platform.isWindows 门后，故 destId 是 game。
  // 兄弟两项（最大宽/高滑杆）带 visible 门：遍历先把上面的开关切到 ON 时它们会
  // 出现并被驱动——生效点同在直连覆盖窗，由同一份专项测试咬住（gal 组键读写、
  // 与 overlay 组不互串）。
  // 要自备凭据的游戏资料源：设置页只写偏好，效果是「刮削资料」时带不带这个源、用哪份凭据，
  // 由适配器测试咬住（偏好 → 凭据 → 请求）。
  'game/Use IGDB': 'test/mining/metadata/credentialed_sources_test.dart',
  'game/IGDB Client ID': 'test/mining/metadata/credentialed_sources_test.dart',
  'game/IGDB Client Secret':
      'test/mining/metadata/credentialed_sources_test.dart',
  'game/Use SteamGridDB': 'test/mining/metadata/credentialed_sources_test.dart',
  'game/SteamGridDB API key':
      'test/mining/metadata/credentialed_sources_test.dart',
  'game/Independent card size': 'test/lookup/gal_card_size_cap_test.dart',
  'game/In-game card max width': 'test/lookup/gal_card_size_cap_test.dart',
  'game/In-game card max height': 'test/lookup/gal_card_size_cap_test.dart',
  // e147b5b：Hook 覆盖窗工具栏按钮下的文字标签。生效点在 runner 自有 Win32
  // 覆盖窗（不是 Flutter 树）；由偏好默认值 + 「写 pref 后立刻推 channel」源码
  // 守卫咬住，真显示要真机。
  'game/Show button labels':
      'test/lookup/gal_hook_overlay_interaction_prefs_test.dart + '
      'DEVICE: hook overlay toolbar labels',
  // BUG-1095：galgame Hook 台词浮窗字号。写 prefsRepo（changed=true），生效点在
  // runner 自有的 Win32 分层浮窗（Direct2D/DirectWrite 直绘，不是 Flutter widget
  // 树），本进程内没有任何可探的渲染输入，故无适用探针；由三层专项测试咬住：
  // 偏好边界（默认/钳位/脏值）、控制器把字号经 show/updateStyle 真推给 native、
  // 以及 native 源码守卫（hook 模式不再按窗高缩放字号）。
  // 归属：#938 把整个 gal_hook_overlay section 从 settings_schema_lookup.dart 移到
  // settings_schema_game.dart（destination 级 + section 级双重 Platform.isWindows
  // 门控，比原先更严），故登记键的 destId 随之从 lookup 变 game。
  'game/Font size':
      'test/models/preferences_repository_gal_hook_font_test.dart + '
      'test/lookup/gal_hook_text_overlay_controller_test.dart + '
      'test/build/gal_overlay_font_decoupled_guard_test.dart',
  // #938 的浮窗外观八项（字距/行高/字重/对齐/底板不透明度/描边宽度/内边距/圆角）。
  // 与上面的字号同一个消费点：runner 自有的 Win32 分层浮窗（Direct2D/DirectWrite
  // 直绘），本进程内没有任何可探的渲染输入——和 listening/ 那批有声书浮窗项同型
  // （其实是同一个 floating_lyric_window.cpp，galgame 走 hook_text_mode_ 分支）。
  //
  // 通路由 gal_overlay_appearance_guard 逐字段咬住：MethodChannel 上的
  // letterSpacing/lineHeight/bold/textAlignment/outlineWidth/textPadding/
  // cornerRadius/bgColor 必须接到 runner，且间距与对齐必须落在**同一个**
  // text_layout_ 上（否则点字命中会和显示错位）。渲染语义另由样式守卫咬：字重只
  // 在 hook 模式生效、描边半径每一处都经 clamp、默认底板全透明且 ◐ 恢复值非零、
  // ruby 让出的行距只在有注音时加。落到实际像素仍需 Windows 真机点验。
  'game/Letter spacing':
      'test/build/gal_overlay_appearance_guard_test.dart + '
      'DEVICE: native hook overlay character spacing',
  'game/Line height':
      'test/build/gal_overlay_appearance_guard_test.dart + '
      'test/build/overlay_ruby_render_guard_test.dart + '
      'DEVICE: native hook overlay line spacing',
  'game/Bold text':
      'test/build/gal_overlay_appearance_guard_test.dart + '
      'test/build/gal_overlay_lyric_style_guard_test.dart + '
      'DEVICE: native hook overlay font weight',
  'game/Text direction':
      'test/lookup/gal_hook_text_overlay_controller_test.dart + '
      'test/build/gal_overlay_vertical_text_guard_test.dart + '
      'NATIVE: windows/runner/tests/lyric_vertical_text_test.cpp',
  'game/Text alignment':
      'test/build/gal_overlay_appearance_guard_test.dart + '
      'DEVICE: native hook overlay text alignment',
  // BUG-1890：垂直对齐——与上面那个水平「文字对齐」**正交的另一个轴**（不是三选一
  // 的第三档）。同一个消费点：floating_lyric_window.cpp 的 SetParagraphAlignment，
  // 同样没有可探的渲染输入。由专项测试咬住：偏好白名单二值收敛（真 DB，含「改水平
  // 对齐不冲掉垂直对齐」）、通道 String→int 编码，以及 native 源码守卫（每帧覆写处
  // 读该字段、且 hook_text_mode_ 门住不误伤有声书歌词条）。
  'game/Vertical alignment':
      'test/lookup/gal_hook_text_vertical_alignment_test.dart + '
      'test/build/gal_overlay_appearance_guard_test.dart + '
      'DEVICE: native hook overlay vertical alignment',
  'game/Window background opacity':
      'test/build/gal_overlay_appearance_guard_test.dart + '
      'test/build/gal_overlay_lyric_style_guard_test.dart + '
      'DEVICE: native hook overlay backplate alpha',
  'game/Outline width':
      'test/build/gal_overlay_appearance_guard_test.dart + '
      'test/build/gal_overlay_lyric_style_guard_test.dart + '
      'DEVICE: native hook overlay outline radius',
  'game/Horizontal text padding':
      'test/build/gal_overlay_appearance_guard_test.dart + '
      'DEVICE: native hook overlay text padding',
  'game/Window corner radius':
      'test/build/gal_overlay_appearance_guard_test.dart + '
      'DEVICE: native hook overlay corner radius',
  // AniDB ED2K 文件哈希识别总闸（commit 9e7c1e322d「MAL 主源 + TMDB 兜底 + AniDB
  // ED2K」新增，落在新的 services destination·「元数据刮削」分区）。写 prefsRepo
  // kVideoAniDbHashEnabledPref（changed=true），生效点是
  // VideoSourceScrapeGlobalConfig.hashEnabled → AnidbHashIdentityService.identifyFile
  // 开头的进场门（关=不算 ED2K、不发一个 AniDB UDP 包），既不在 reader CSS 也不在
  // 主题树，harness 里没有待识别文件也没有 UDP 对端，无适用探针。由两层专项测试咬住：
  // ① 偏好 → runtime 快照（含默认 false、密码字节不被 trim）；② 服务层负向守卫
  // 「disabled and unconfigured skip file hashing」——关着时直接回 disabled、不哈希。
  'services/Identify files with AniDB ED2K':
      'test/media/video/metadata/anidb_hash_config_test.dart + '
      'test/media/video/metadata/anidb_app_client_test.dart（默认关）+ '
      'test/media/video/anidb_hash_identity_service_test.dart'
      '（disabled 直接 skip file hashing）',
  // 下载字幕按内嵌字幕轨自动对齐。写 prefsRepo（changed=true），生效点在各下载路径
  // 写盘前的对齐钩子（AppModel.alignDownloadedSubtitle = gatedAutomaticSubtitleAligner，
  // 每次调用现读开关）——要下载 + 真视频内嵌轨，不是 reader CSS / 主题树，无适用
  // 探针；由专项测试咬住（关=原样返回且不调用对齐器、运行中改开关下一次即生效）。
  // 原盘会话三项（BD/DVD 原盘交互改造第 8 项）。写 prefsRepo（changed=true），生效点
  // 都不在 harness 能观测的树里：自动全屏要真窗口（runner 的 SetFullscreen 与退出时的
  // WINDOWPLACEMENT 还原）、启动动画只在从库里进原盘会话的播放页出现、「默认进入菜单」
  // 决定原盘作品详情页主按钮——各由专项测试咬住判据，真窗口那条走 Windows itest。
  'video/Full screen for disc playback':
      'integration_test/bluray_disc_session_itest.dart'
      '（真窗口：进原盘自动全屏、退出恢复尺寸 / 位置 / 最大化；需真盘）',
  'video/Disc launch animation':
      'test/media/video/disc/disc_session_controls_test.dart'
      '（DiscLaunchCoverTransition：放大铺满再淡出、减弱动效下不画）',
  'video/Open disc menu by default':
      'test/media/video/disc/disc_session_entry_test.dart'
      '（resolveDiscPrimaryKind：设置关 = 主按钮直接播正片）',
  // 作品图谱 L2（OP / ED 声纹识别后自动跳过）。写 prefsRepo（changed=true），
  // 生效点在视频页的状态机：harness 里没有带识别结果的正在播放的视频。
  'video/Skip intros and credits automatically':
      'test/media/video/video_theme_song_tracker_test.dart'
      '（VideoThemeSongTracker：开关每次现读，只在刚进段 3 s 内自动跳一次）',
  // 「跳转记录」三项（小说 / 漫画 / 视频共用，生效点在三个媒体页的顶栏与进度条，
  // harness 里没有打开的媒体页）：判据纯函数与按钮行为由专项测试咬住。
  'navigation/Show back / forward in the top bar':
      'test/utils/jump_history_controls_test.dart'
      '（jumpHistoryToolbarVisible：关掉不画图标，历史照记）',
  'navigation/Mark jump points on progress bars':
      'test/utils/jump_history_controls_test.dart'
      '（jumpHistoryMarkFractions / 刻度几何）',
  'navigation/Auto-hide top bar jump buttons':
      'test/utils/jump_history_controls_test.dart'
      '（JumpHistoryAutoHide：单调计时到点收起、改时长即时重排；默认 0 不隐藏、旧视频设置折算）',
  'video/Auto-align downloaded subtitles':
      'test/media/video/embedded_reference_subtitle_sync_test.dart'
      '（gatedAutomaticSubtitleAligner：开关每次现读）',
  // 字幕遮蔽的「暂停 / 悬停时显形」开关（BUG-2256「暂停 / 查词的自动显形并入
  // 显形总闸」新增）。写 prefsRepo（changed=true），生效点在
  // VideoSubtitleOverlay 的显形门：关掉之后**所有**显形来源都不再揭开被遮蔽的
  // 字幕——悬停（MouseRegion 的 onEnter/onExit）、点击、以及暂停 / 查词浮层触发的
  // 自动显形。harness 里没有真播放器、没有指针悬停、也没有查词浮层，无适用探针；
  // 由专项 widget 测试咬住四条显形来源与总闸的关系。
  'video/Primary: reveal when paused or hovered':
      'test/media/video/video_subtitle_hide_hover_reveal_test.dart'
      '（悬停 / 点击 / 暂停 / 查词四条显形来源同属一个总闸）',
  'video/Secondary: reveal when paused or hovered':
      'test/media/video/video_subtitle_hide_hover_reveal_test.dart'
      '（⑫ 主 / 副显形开关各管各的层）',
  // 沉浸锁定 + 字幕遮蔽中点画面显示当前句：生效点在播放页点画面抬起（要真播放器与
  // 沉浸锁），harness 无适用探针。判据纯函数与 overlay 显形句柄由专项测试咬住，页面
  // 接线由源码守卫咬住。
  // 字幕遮布（开关 / 外观 / 强度）：写 prefsRepo 的 JSON 偏好，生效点在播放页画面上的
  // VideoSubtitleMaskLayer（要真播放器的画面尺寸），harness 无适用探针；由专项 widget
  // 测试咬住「关 = 不画、模糊 / 纯色按外观出层、位置按画面内容区（含黑边）映射」。
  'video/Subtitle mask':
      'test/media/video/video_subtitle_mask_test.dart（关闭不画 / 开启按内容区落位）',
  'video/Mask look':
      'test/media/video/video_subtitle_mask_test.dart（模糊 / 纯色两种外观各出各的层）',
  // 遮布定位方式（手动 / 智能）：同样写 video_subtitle_mask JSON 偏好（mode 字段），
  // 生效点是遮布层是否建采样器 + 识别器（要真播放器抽帧），harness 无适用探针。
  'video/Positioning':
      'test/media/video/smart_subtitle_mask_test.dart（偏好 mode 字段往返 / 旧偏好'
      '缺省手动；遮布层只在开启 + 智能模式时建识别器，切回手动即拆）',
  'video/Mask strength':
      'test/media/video/video_subtitle_mask_test.dart（强度 → 纯色不透明度）',
  'video/Look up on-screen subtitles by touch':
      'test/pages/video_subtitle_lookup_trigger_test.dart'
      '（三种触发 × 字幕上 / 字幕外 × 单击 / 双击 / 长按的归属）',
  'video/Tap picture to show subtitles':
      'test/media/video/video_immersive_tap_reveal_test.dart'
      '（判据四条件 + 句柄显示 / 遮回 / 换句遮回）；页面接线见 '
      'test/pages/video_immersive_tap_reveal_wiring_guard_test.dart',
  // BUG-3314：暂停时识别画面文字的范围（所有视频 / 仅图片字幕 / 关闭）。写 prefsRepo
  // （changed=true），生效点在播放页暂停 OCR 覆盖层的识别门——要真播放器暂停、截帧
  // 与 OCR 引擎，harness 无适用探针；由专项测试咬住判据（图形字幕必识别、文字字幕在屏
  // 时让位、关闭一律不识别）。
  'video/Recognize on-screen text when paused':
      'test/media/video/graphic_subtitle_pause_ocr_test.dart'
      '（VideoPauseOcrScope.shouldRecognize 三档判据）',
  // 视频条目自动刮削总闸。写 prefsRepo（changed=true），生效点在
  // VideoScrapeAutoService.sweep 的进场门（关=零网络请求、零资料落库），不是
  // reader CSS / 主题树，无适用探针；由专项服务测试咬住（关=不发请求、关→开
  // 同一实例下轮即刮）。
  // BUG-2268：作品资料的主源二选一（MAL ↔ TMDB，另一源恒为兜底）。写 prefsRepo
  // （changed=true），生效点在下一批刮削时协调器选哪家问、歧义时问不问兜底源——
  // 要网络、要一次完整识别链，不是 reader CSS / 主题树，无适用探针；由专项测试
  // 直接驱动协调器咬住（全局偏好 / 来源级 override / 双源歧义合并候选）。
  'video/Primary metadata source':
      'test/media/video/metadata/video_source_scrape_provider_override_test.dart',
  'video/Auto-fetch series info':
      'test/media/video/scraper/auto_scrape_service_test.dart',
  // 库内自动补刮总闸。写 prefsRepo（changed=true），生效点在
  // VideoLibraryScrapeSweep.sweepRound 的进场门（关=不发起任何补刮批次），不是
  // reader CSS / 主题树，无适用探针；由专项测试咬住（总闸关=不补刮但队列仍可见、
  // 总闸开=只补无规范身份的作品）。
  'video/Auto-fill missing series info':
      'test/media/video/metadata/video_library_scrape_sweep_test.dart',
  // 图片保留张数（Shoko MaxAutoPosters / Backdrops / Logos）与演职员头像落地。
  // 写 prefsRepo（changed=true），生效点在下一批刮削：配置快照读上限
  // （anidb_hash_config_test 咬住读偏好 / 指纹）、选图端按上限保留
  // （video_metadata_merge_test 咬住上限 / 0 不限 / 原语槽）、头像落地要联网下载。
  'video/Covers kept per work':
      'test/media/video/metadata/anidb_hash_config_test.dart + video_metadata_merge_test.dart',
  'video/Backdrops kept per work':
      'test/media/video/metadata/anidb_hash_config_test.dart + video_metadata_merge_test.dart',
  'video/Logos kept per work':
      'test/media/video/metadata/anidb_hash_config_test.dart + video_metadata_merge_test.dart',
  'video/Download cast & staff photos':
      'test/media/video/metadata/anidb_hash_config_test.dart（读偏好 / 指纹；落盘要联网）',
  // BUG-1698：刮削完成后给仍缺字幕的视频补一条在线字幕。写 prefsRepo
  // （changed=true），生效点在 AppModel._backfillSubtitlesForScrapedWork 的进场门
  // （关=刮削回调直接 return，零字幕网络请求），不是 reader CSS / 主题树，无适用
  // 探针；由专项纯函数测试咬住「刮削结论 → 字幕目标」这一步——那才是这个功能的
  // 全部准确率所在（外部 id / 原名 / 季集号怎么传给 provider）。
  'video/Auto-fetch subtitles after scraping':
      '../packages/fushi_engine/test/media/video/subtitle/scraped_subtitle_targets_test.dart',
  // BUG-2728 自动上传的开关（默认开）。写 prefsRepo（changed=true），生效点是视频页
  // _uploadRemoteSubtitleToHost 的进场门（关=不发 PUT、不提示），只在互联远端视频
  // 导入 / 重定时字幕时触发——harness 里没有视频页、没有已配对 host，无适用探针。
  // 偏好默认值 / 往返由 pref 测试咬住，「关 → 不调 putRemoteVideoSubtitleAsDefault」
  // 由源码守卫咬住。
  'video/Auto-upload imported subtitles to host':
      'test/media/video/video_subtitle_auto_upload_pref_test.dart + '
      'test/sync/interconnect_video_default_subtitle_test.dart',
  // Jimaku 默认字幕语言（BUG-1189/1190 那批「Jimaku 设置统一到设置页」）。写
  // prefsRepo（changed=true），生效点是三个 Jimaku 界面打开时的语言预选（没有该
  // 系列的语言记忆时用它兜底），不在 reader CSS / 主题树里，无适用探针；由专项
  // 测试三层咬住（偏好往返 + AppModel 归一含仓库未就绪回退 + 番剧下载对话框
  // 真按它预选语言 chip）。
  'video/Default subtitle language':
      'test/pages/jimaku_default_language_test.dart',
  // e53dc0f 把 AJATT / 默认字幕语言从自绘卡拆成「在线服务」下的标准行，焦点
  // 遍历开始能驱动它们。默认字幕语言同上一条专项测试；AJATT 的生效点是
  // configured_subtitle_providers.dart 按开关装不装 AjattVideoSubtitleProvider，
  // 专项测试走设置行写偏好 → 生产装配函数（假 HTTP 客户端）断言装 / 不装。
  'video/Language for subtitle search':
      'test/pages/jimaku_default_language_test.dart',
  'services/AJATT subtitle library':
      'test/media/video/subtitle/ajatt_setting_effect_test.dart',
  // 在线字幕来源（Jimaku / OpenSubtitles / SubDL）各自的「启用」与 OpenSubtitles 的
  // 「允许不安全 HTTP」：2026-12 起是分组里的标准开关行，遍历开始能驱动它们。写穿与
  // 默认值由 video_external_provider_settings_section_test.dart 咬住；生效点是来源装配
  // 时装不装那一家，由下面的专项测试咬住。明文 HTTP 被拒存也在前一个文件里。
  'services/Enabled':
      'test/media/video/configured_subtitle_providers_preferences_test.dart',
  'services/Allow insecure HTTP':
      'test/settings/video_external_provider_settings_section_test.dart',
  // mpv Lua 脚本装载开关。写 prefsRepo（changed=true），生效点在视频播放器创建后
  // 经 libmpv `load-script` 命令装载脚本目录（widget harness 无 libmpv Player，
  // 无可探渲染输入）；由专项测试咬住目录枚举（仅顶层 .lua、排序）、load-script
  // 命令构建与导入落盘，装载幂等语义见 video_lua_script_manager.dart 文件头。
  'video/Load Lua scripts':
      'test/media/video/video_lua_script_manager_test.dart',
  // 多端库联合视图（spec 2026-07-12 §2.6）：上传视频文件开关。写 SyncRepository
  // gate（changed=true），生效点在 SyncOrchestrator 云后端上传阶段（非 reader
  // CSS / 主题树），无适用探针；由专项 orchestrator 行为测试咬住（关=零上传、
  // 开=上传缺失+清单正确、重复跑幂等）。
  'syncBackup/Upload video files':
      'test/sync/sync_orchestrator_video_test.dart',
  // 多端库联合视图（spec §2.1）：显示远端条目开关。写 prefsRepo（changed=true），
  // 生效点在书架/视频页占位卡渲染门控；由两页 mixed-grid 专项 widget 测试咬住
  // （关=占位全隐藏、开=混排+云角标）。
  'syncBackup/Show remote entries':
      'test/pages/home_video_remote_mixed_grid_test.dart + test/pages/reader_remote_mixed_grid_test.dart',
  // （原「与 Hoshi/ッツ 共享」开关条目已删：Hoshi 共享空间功能按用户决策移除
  // （2026-08-07，恒用隐藏 appData 空间），设置项不复存在；残留偏好行
  // google_drive_hoshi_compat 由 fushi_core v72 迁移清行。）
  // 互联解耦（用户诉求「互联和同步后端不冲突」）：互联总开关，独立于 backendType
  // 云备份后端。写 SyncRepository（changed=true），生效点在同步触发的双通道门控 +
  // 互联各 section 可见性 + 远端内容来源选择（非 reader CSS / 主题树），无适用探针；
  // 由迁移守卫（fushiServer→独立开关）+ 可见性守卫（开关常显、配置区门控）咬住。
  'interconnect/Enable interconnect':
      'test/sync/sync_interconnect_decouple_migration_test.dart + test/sync/sync_settings_visibility_test.dart',
  // 漫画「在线目录」站点根 URL（O1 mokuro.moe 目录源）：网络端点，写穿偏好后
  // 消费点在 MokuroMoeClient 的请求 URL 拼接（widget harness 观测不到真生效）；
  // 由 client 专项测试咬住（base URL 归一 + URL 编码 + 端点拼接）。
  'reading/Online catalog URL':
      'test/media/manga/online/mokuro_moe_client_test.dart',
  // 专项 unit/widget 生效探针（docs/specs/2026-06-03-t4-effect-probes-plan.md T1–T9）
  'reading/Text orientation': 'test/reader/reader_content_styles_test.dart',
  'reading/Typography engine': 'test/reader/fushi_layout_integration_test.dart',
  'reading/Dictionary popup engine':
      'test/reader/fushi_layout_integration_test.dart',
  'reading/Line grid (Kihon-hanmen)':
      'test/reader/fushi_layout_integration_test.dart',
  'reading/Hanging punctuation':
      'test/reader/fushi_layout_integration_test.dart',
  'reading/Cross-script font harmonization':
      'test/reader/fushi_layout_integration_test.dart',
  'reading/Punctuation width style':
      'test/reader/fushi_layout_integration_test.dart',
  'reading/Font kerning (vertical)':
      'test/reader/reader_content_styles_test.dart',
  'reading/VPAL (vertical alt)': 'test/reader/reader_content_styles_test.dart',
  'reading/Corner brackets for quotes':
      'test/reader/reader_vertical_quote_font_test.dart',
  // 首页「AI 助手」条显示档：显隐判据与持久化在专项测试里钉死。
  'navigation/AI assistant': 'test/pages/home_ai_agent_panel_test.dart',
  // 首页「媒体库全景」面板显示档：显隐判据在专项测试里钉死。
  'navigation/Library panorama': 'test/pages/home_panorama_panel_test.dart',
  // 悬浮球「AI」按钮：默认勾选 / 平台可用 / 场景上下文在专项测试里钉死。
  'floatingBall/AI': 'test/floating_ball/floating_ball_ai_action_test.dart',
  // 手柄查词模式开启方式（副屏 S6）：偏好的读取与默认（一律按住 L1，单屏也是）
  // 和按键行为由 ControllerLookupMode 的专项测试钉死（生效点在手柄分派层）。
  'general/Controller lookup mode':
      'test/second_screen/controller_lookup_mode_test.dart',
  'appearance/Design system': 'test/models/theme_notifier_test.dart',
  'appearance/UI size': 'test/models/theme_notifier_test.dart',
  'reading/Spread mode': 'test/epub/epub_spread_map_test.dart',
  // 「单双页」（reading_display.page_columns，旧「每页列数」改三档，id / 持久化键沿用）。
  // 阶段 G 重排后，「模式」分区（含 view_mode）在设置页排在「排版」分区之前，覆盖
  // harness 焦点遍历会先把 view_mode 从 paginated 切走，随后驱动单双页时 reader 已非
  // 翻页态、T1 reader CSS 探针看不到 column-count 变化（多列模型只在
  // _paginatedLayoutCss）。单双页的 CSS 生效（翻页态双页发 column-count、连续/VN 态
  // 不发）与 paginated-only 可见性由专项测试咬住；「自动」按窗口 / 折痕的解析由
  // reader_page_spread_test 咬住。
  'reading/Page spread': 'test/settings/page_columns_paginated_only_test.dart',
  // 中缝折痕（reading_display.page_crease）：纯 CSS 键，只在翻页且一屏恰好两栏时发
  // （harness 默认单栏，渲染输入不变属预期）。发 / 不发的全部组合与书本姿态自动两栏
  // 由专项纯函数测试咬住。
  'reading/Page crease': 'test/reader/reader_page_crease_css_test.dart',
  // 反馈 sYPkmtitOM「跟随原书排版」（reading_display.follow_book_layout）：只在有打开
  // 的书登记了书本排版时才改生效值，harness 设置页里没有打开的书，渲染输入不变属
  // 预期。OPF 元数据解析、覆盖 / 回落 / 多阅读器叠放与设置项置灰由专项测试咬住。
  "reading/Follow the book's layout":
      'test/reader/reader_follow_book_layout_test.dart + '
      'test/epub/epub_original_layout_test.dart',
  // TODO-1128：合并插图页到正文（reading_display.merge_image_pages）。结构性布局键，
  // 焦点遍历能切到并写穿 DB（changed=true），但生效点在 reader 分页布局（
  // notifyReaderLayoutChanged 需活 reader/WebView 重排），无适用 T4 探针；合并语义/
  // charOffset 不变/spread 优先由专项纯函数测试守住，渲染效果需真机验。
  'reading/Merge illustration pages into text':
      'test/epub/epub_spread_map_test.dart: mergeImagePages absorb/spread-priority/charOffset (reader layout effect needs live WebView, DEVICE for render)',
  // 悬浮球一级分类（#1772）：应用内开关与各场景按钮勾选的生效点都在宿主
  // AppFloatingBallHost（画不画球 / 按当前场景挑按钮），由宿主 widget 测试钉住；
  // 应用外常驻要 Android 原生服务，设备验收见 docs/specs/2026-09-28-floating-ball.md。
  'floatingBall/Show in app':
      'test/floating_ball/app_floating_ball_host_test.dart: 设置里关掉应用内悬浮球：不画球',
  'floatingBall/Look up':
      'test/floating_ball/app_floating_ball_host_test.dart: 只显示为当前场景勾选的按钮 / 各场景的勾选互不影响',
  'floatingBall/Look up clipboard':
      'test/floating_ball/app_floating_ball_host_test.dart: 剪贴板查词把剪贴板文字交给应用内查词弹窗 + 场景勾选',
  // 「拍照查词」按钮与截屏会话、点球动作等只在部分平台显示；下面「各平台的行
  // 都要登记」的用例按声明逐行核对，不看此刻跑在哪个平台。
  'floatingBall/App-external lookup':
      'test/floating_ball/app_floating_ball_host_test.dart: 查词模块关着时应用外查词照常下发 + 点「应用外查词」按钮的用例（popup_lookup）',
  'floatingBall/Photo lookup':
      'test/floating_ball/app_floating_ball_host_test.dart（勾选后出现在球上）+ test/floating_ball/camera_ocr_photo_test.dart',
  'floatingBall/Open Fushi':
      'test/floating_ball/round8_system_ball_motion_test.dart: open-Fushi switch resyncs the native ball (BUG-3678)',
  'floatingBall/Tap the ball to':
      'test/floating_ball/round8_system_ball_motion_test.dart: tap-action setting resyncs the native ball with the action id',
  'floatingBall/Keep screen capture session':
      'test/floating_ball/screen_ocr_session_and_card_image_guard_test.dart: 截完帧保持时不停投屏 / 关掉选项会停会话（真机投屏需设备）',
  'floatingBall/Sync now':
      'test/floating_ball/app_floating_ball_host_test.dart: 立即同步走与设置页同一个手动同步入口 / 唤起主窗再走手动同步入口 / Android openSync',
  'floatingBall/Feedback':
      'test/floating_ball/app_floating_ball_host_test.dart: 反馈按钮打开反馈中心 / 场景勾选里去掉反馈：球上没有反馈按钮',
  'floatingBall/Switch profile':
      'test/floating_ball/app_floating_ball_host_test.dart: 切换配置（桌面系统球原地切 / 选当前配置或关菜单不切 / Android 回 Toast）',
  // 跨应用语音挖掘（b212740665 起电脑端也有）：分区只在 CrossAppAudioCapture
  // .platformAvailable（Android / Windows）时出现，所以只在 Windows 主机上进账。开关的值
  // 是原生录环此刻在不在录，打开要原生采集真起来才落 crossAppAudioCaptureDesktop
  // 偏好（起不来只弹 Toast、不写库）——harness 没有原生录音端，故 changed=false，这是
  // 「起不来就不记成开」的正确行为，不是驱动失败。起停 / 租约 / 录环快照与制卡取句的
  // 生效由专项用例咬住；真录系统混音需真机验。
  'floatingBall/Capture other apps\' audio':
      'test/mining/cross_app_audio_capture_test.dart: start/stop 翻 running、电脑端租约起停与快照 / prepareSentenceAudio（真录音需真机）',
  // 阅读器 / 漫画 / 视频三个场景的专属按钮勾选。三组与上面几行是同一个
  // `_buttonsSection` 生成器（写 floatingBallButtons(scope)），生效点同样在宿主按
  // 当前场景挑按钮。这组分区只在对应模块（书 / 漫画 / 视频）开着时出现：#2198 之前
  // 本 harness 会在「外观」里先把这些模块开关逐个翻成关、到末尾才全局还原，遍历到
  // 悬浮球页时三组都被藏掉，于是从没进过账；导航模块改成自绘的拖拽排序列表后不再被
  // 翻关，三组如实露出。勾选 → 场景里出现 / 不出现、各场景互不影响、页面没提供的
  // 专属按钮跳过，由宿主测试按场景咬住。
  'floatingBall/Screen OCR': _kFloatingBallSceneButtons,
  'floatingBall/Back': _kFloatingBallSceneButtons,
  'floatingBall/Lyrics mode': _kFloatingBallSceneButtons,
  'floatingBall/Navigation': _kFloatingBallSceneButtons,
  'floatingBall/Bookmarks & saved sentences': _kFloatingBallSceneButtons,
  'floatingBall/Browse illustrations': _kFloatingBallSceneButtons,
  'floatingBall/Reading statistics': _kFloatingBallSceneButtons,
  'floatingBall/Pause / resume reading timer': _kFloatingBallSceneButtons,
  'floatingBall/Audiobook': _kFloatingBallSceneButtons,
  'floatingBall/Toggle fullscreen': _kFloatingBallSceneButtons,
  'floatingBall/Hide top and bottom bars': _kFloatingBallSceneButtons,
  'floatingBall/Reader settings': _kFloatingBallSceneButtons,
  'floatingBall/Previous sentence': _kFloatingBallSceneButtons,
  'floatingBall/Play / Pause': _kFloatingBallSceneButtons,
  'floatingBall/Next sentence': _kFloatingBallSceneButtons,
  'floatingBall/Rewind 10 seconds': _kFloatingBallSceneButtons,
  'floatingBall/Forward 10 seconds': _kFloatingBallSceneButtons,
  'floatingBall/Follow audio': _kFloatingBallSceneButtons,
  'floatingBall/Floating subtitle': _kFloatingBallSceneButtons,
  'floatingBall/Previous page': _kFloatingBallSceneButtons,
  'floatingBall/Next page': _kFloatingBallSceneButtons,
  'floatingBall/Show recognized text regions': _kFloatingBallSceneButtons,
  'floatingBall/Recognize this volume': _kFloatingBallSceneButtons,
  'floatingBall/Re-run OCR on this volume…': _kFloatingBallSceneButtons,
  'floatingBall/Chapters': _kFloatingBallSceneButtons,
  'floatingBall/Play/Pause': _kFloatingBallSceneButtons,
  'floatingBall/Previous subtitle': _kFloatingBallSceneButtons,
  'floatingBall/Next subtitle': _kFloatingBallSceneButtons,
  'floatingBall/Favorite current sentence': _kFloatingBallSceneButtons,
  'floatingBall/Screenshot': _kFloatingBallSceneButtons,
  // 应用外开关（2026-09-30 起桌面也可见）：生效点是宿主起停原生系统球。
  // 截屏识字制卡带图：生效点是制卡那一刻（词典弹窗 mixin / 覆盖窗委托读偏好、按截图
  // 裁卡图），设置页里没有制卡面。裁图与通道载荷由专项测试钉住。
  'floatingBall/Add screenshot to cards':
      'test/floating_ball/screen_ocr_card_image_test.dart + '
      'test/floating_ball/screen_ocr_session_and_card_image_guard_test.dart',
  // 截屏识字引擎（反馈 Eemf0HOZhj / BUG-4069，仅桌面）：生效点是宿主截屏识字那一刻按
  // 设置解析识别器，设置页里没有截屏面。解析表与宿主选识别器由专项测试钉住。
  'floatingBall/Screen OCR engine':
      'test/ocr/screen_ocr_engine_test.dart + '
      'test/floating_ball/app_floating_ball_host_test.dart: 反馈 Eemf0HOZhj 截屏识字引擎三条',
  'floatingBall/Show over other apps':
      'test/floating_ball/app_floating_ball_host_test.dart: 桌面应用外球：打开开关即起原生球…；Android 原生服务见 BUG-2793 真机记录',
  // 关闭后自动恢复三态：生效点是宿主处理「关闭」与回到前台。
  'floatingBall/Auto-restore floating ball':
      'test/floating_ball/app_floating_ball_host_test.dart: 自动恢复含应用内 / 不自动恢复 / 桌面应用外球「应用内外」三条',
  'lookup/Popup max width': 'test/pages/dictionary_popup_layer_test.dart',
  // 查词页两个开关（反馈 3D-JH966Kr / cczhbM7ZOI）：生效点在 HomeDictionaryPage
  // （结果顶部下拉是否清空、导航点进 / 清空后是否聚焦搜索框），开 / 关两态都有
  // 真 widget 行为断言。
  'lookup/When opening the dictionary page':
      'test/pages/dict_browse/home_dictionary_browse_mode_test.dart（窄屏根页）',
  'lookup/Default dictionary':
      'test/pages/dict_browse/dict_browse_widgets_test.dart（索引首选词典）',
  'lookup/Show vertical dictionaries vertically':
      'test/pages/dict_browse/dict_browse_widgets_test.dart（竖排总开关）',
  'lookup/Pull down at the top to clear the search':
      'test/pages/home_dictionary_lookup_page_toggles_test.dart',
  'lookup/Focus search when opening Lookup':
      'test/pages/home_dictionary_lookup_page_toggles_test.dart',
  // 弹出查词 / 浏览器扩展弹窗的独立尺寸：生效点是有效尺寸解析（解锁前跟随
  // app 内共享值、解锁后用自身宽高），由 AppModel 接线测试咬住；窗口真尺寸要
  // 原生弹出窗 / 扩展宿主，widget 测不到。
  'lookup/Pop-out lookup max width':
      'test/models/lookup_effective_size_wiring_test.dart',
  'lookup/Pop-out lookup max height':
      'test/models/lookup_effective_size_wiring_test.dart',
  'lookup/Extension popup max width':
      'test/models/lookup_effective_size_wiring_test.dart',
  'lookup/Extension popup max height':
      'test/models/lookup_effective_size_wiring_test.dart',
  'lookup/Popup max height': 'test/pages/dictionary_popup_layer_test.dart',
  // TODO-776: 查词弹窗「词典最多列数（自动填充）」（实验性）。PR#83 语义收敛后文案
  // 从「Dictionaries per row」改为「Max dictionary columns (auto-fill)」（底层算法不变，
  // 仍是 effective = min(用户值, 视口可容)），故此处登记键随标题更新。焦点遍历能切到滑块
  // 并写穿 DB（changed=true），但生效点在 popup WebView 的 CSS grid（--dict-columns 注入 +
  // popup.css grid 渲染，非 reader CSS / 主题树），无适用的 reader/appearance 探针；
  // 由专项 widget 契约 + popup.css/注入源码守卫覆盖。
  'lookup/Max dictionary columns':
      'test/settings/popup_dictionary_columns_test.dart',
  // 弹窗尺寸精细化（spec 2026-07-13 §3）：app 外覆盖窗 / 浏览器扩展的「独立尺寸」开关
  // （PR#83 新增）。焦点遍历切到 switch 并写穿 DB（changed=true），但生效点在
  // effectiveLookupSize 解析——决定弹窗宽高取自身场景键还是回退 app 内共享值（overlay
  // 走原生窗尺寸测算、extension 经 theme 下发 --fushi-popup-max-*），无适用的
  // reader/appearance 探针；由专项纯函数 + AppModel 接线测试咬住（解锁切源 / 场景隔离 /
  // 关闭仍跟随共享值）。解锁后才可见的宽/高滑杆随开关一并被这两组测试覆盖。
  'lookup/Separate size for pop-out lookup':
      'test/lookup/effective_lookup_size_test.dart + test/models/lookup_effective_size_wiring_test.dart',
  'lookup/Separate size for browser extension':
      'test/lookup/effective_lookup_size_test.dart + test/models/lookup_effective_size_wiring_test.dart',
  'lookup/Instant popup scroll': 'test/reader/reader_caret_scripts_test.dart',
  // BUG-1026：滚轮速度倍率的生效面在 popup.js（WebView 内的 wheel 监听器），widget
  // 层没有可观测探针；由专项测试逐环锁死注入链路（偏好 → 注入/theme 下发 → 三份
  // popup.js 读取并乘进 factor）。
  'lookup/Popup scroll speed': 'test/reader/popup_wheel_speed_asset_test.dart',
  // 反馈 2jGkpD-iD6：查词弹窗独立缩放。生效面是弹窗 WebView 的 CSS zoom 注入与弹窗
  // 顶栏缩放（非 reader CSS / 主题树），由取值 / zoom 纯函数 + 偏好往返 + 注入 memo
  // 失效用例咬住。
  'lookup/Popup UI scale':
      'test/lookup/popup_ui_scale_test.dart + test/pages/popup_settings_injection_memo_test.dart',
  // 瞬时滚动步长（滚轮 / 触摸）：生效面同样在 popup.js 的 wheel / touch 监听器，由
  // 专项守卫逐环锁死（偏好 clamp → 注入 / theme 下发 → 三份 popup.js 读取并替代常量）。
  'lookup/Instant scroll wheel step':
      'test/dictionary/popup_instant_scroll_step_guard_test.dart',
  'lookup/Instant scroll touch step':
      'test/dictionary/popup_instant_scroll_step_guard_test.dart',
  // 弹窗跳转条（MDu3nqGVHc）与词头行放不下时的去处：写 prefsRepo；注入 / theme 下发与真 Chrome
  // 里跳转条的样式、左右、上下位置、分组、第二排由专项测试覆盖；app 内画在卡片外侧的那份见
  // test/lookup/popup_jump/（harness 设置页里没有弹窗）。
  'lookup/Jump buttons':
      'test/pages/popup_settings_injection_memo_test.dart + test/dictionary/popup_nav_buttons_test.dart',
  'lookup/Jump buttons on the': 'test/dictionary/popup_nav_buttons_test.dart',
  'lookup/Jump button position': 'test/dictionary/popup_nav_buttons_test.dart',
  'lookup/Jump button size': 'test/dictionary/popup_nav_buttons_test.dart',
  'lookup/Previous / next dictionary':
      'test/dictionary/popup_nav_buttons_test.dart',
  'lookup/Previous / next entry': 'test/dictionary/popup_nav_buttons_test.dart',
  'lookup/Top and bottom': 'test/dictionary/popup_nav_buttons_test.dart',
  'cardCreation/When pinned buttons do not fit':
      'test/dictionary/popup_settings_panel_test.dart',
  // TODO-108 / BUG-4713: 底部停靠开关——每个媒体模块一条独立开关 + 非模块宿主一条。
  // 生效点在纯函数 dockedPopupRect 与 base_source_page/dictionary_page_mixin 的路由分流
  // （非 reader CSS / 主题树），无 reader/appearance 探针；由专项纯函数 + widget 测试覆盖。
  'lookup/Dock in novels':
      'test/models/popup_bottom_docked_per_module_test.dart + test/settings/popup_bottom_docked_switch_test.dart',
  'lookup/Dock in manga':
      'test/models/popup_bottom_docked_per_module_test.dart + test/settings/popup_bottom_docked_switch_test.dart',
  'lookup/Dock in videos':
      'test/models/popup_bottom_docked_per_module_test.dart + test/settings/popup_bottom_docked_switch_test.dart',
  'lookup/Dock in games':
      'test/models/popup_bottom_docked_per_module_test.dart + test/settings/popup_bottom_docked_switch_test.dart',
  'lookup/Dock elsewhere (dictionary search, floating popups)':
      'test/pages/dictionary_popup_layer_test.dart + test/settings/popup_bottom_docked_switch_test.dart',
  // AI 按句意挑词条的自动开关：生效点在 BaseSourcePage 查词完成后的 AI 重排（不进
  // reader CSS / 主题树），由 widget 测试覆盖开 / 关 / 未指派提供商不发请求三种。
  'lookup/Pick meaning from context with AI':
      'test/pages/base_source_page_ai_pick_test.dart: 自动判断开着：查词后 AI 回来即换到最前 / 没指派提供商：自动开着也不发请求',
  'cardCreation/Add custom work tags to new cards':
      'packages/fushi_anki/test/note_tags_nested_title_test.dart',
  'cardCreation/Card audio loudness':
      'test/settings/mining_audio_follow_playback_volume_test.dart + test/anki/mining_loudness_test.dart',
  // 持久化/焦点/写穿由 settings_flatten_anki_profile_test 覆盖；真正加标签的消费点在
  // 制卡路径 reader_fushi/mining.part.dart 与 video_fushi/lookup_mining.part.dart 的
  // bookTitleTag（读 appModel.prefsRepo.autoAddBookNameToTags）。原 tags_field_auto_add_book_test
  // 测的是已删死契约 TagsField.onCreatorOpenAction，已随该契约删除。
  'cardCreation/Auto-add work title to tags':
      'test/settings/settings_flatten_anki_profile_test.dart + live consume in '
      'reader_fushi/mining.part.dart & video_fushi/lookup_mining.part.dart (bookTitleTag)',
  // 制卡位置写进 MiscInfo（反馈 MhQHXQI-sB，原「chars_12345 标签」）。写 prefsRepo
  // （changed=true），真正的消费点在制卡路径 reader_fushi/mining.part.dart 的
  // charPositionText（读 appModel.prefsRepo.autoAddCharPositionToTags），harness 里没有阅读器、
  // 也没有 Anki，探不到「卡上 MiscInfo 真写了位置」。两端各有专项测试咬住：注入点由源码
  // 守卫钉死（开关门控 + 走 absoluteCharOffsetOf + 负数哨兵不退化成 0），落字段由
  // fushi_anki 的 charPositionTargetField / buildMinedFields 用例钉死。
  'cardCreation/Write mining position to MiscInfo':
      'test/pages/reader_mining_char_position_tag_guard_test.dart + '
      'packages/fushi_anki/test/mining_char_position_misc_info_test.dart',
  // TODO-1650: 制卡图片/GIF 清晰度 + 音频质量两滑块（替代旧「压缩」开关）。写
  // AppModel.miningImageQuality / miningAudioQuality（prefsRepo），焦点遍历能切到
  // 并写穿 DB（changed=true），但消费点在 ffmpeg/截图编码参数（非 reader CSS / 主题
  // 树），无适用探针；由专项纯函数（档位工厂 + GIF 原片滤镜）+ pref round-trip 守卫覆盖。
  'cardCreation/Image / GIF quality':
      'test/settings/mining_media_quality_guard_test.dart + test/utils/desktop_audio_clipper_test.dart',
  'cardCreation/Audio quality':
      'test/settings/mining_media_quality_guard_test.dart + test/utils/desktop_audio_clipper_test.dart',
  // 拍板 KVaud-OVEf：句子音频编码格式（AAC / MP3）。写 prefsRepo（changed / persisted
  // 可见），生效点是制卡时 ffmpeg 的编码器与产物扩展名（miningAudioFormat →
  // sentenceAudioCodecArgs / extension），harness 里没有制卡链可探；格式 ↔ 编码器 ↔ 扩展名、
  // 本机编码器探测落回 AAC、各制卡调用点只读同一出口都在专项测试里。
  'cardCreation/Sentence audio format':
      'test/mining/sentence_audio_format_test.dart + test/settings/mining_media_quality_guard_test.dart + test/utils/misc/sentence_audio_ffmpeg_routing_guard_test.dart',
  // 句子音频头/尾 padding：效果在裁剪区间（padSentenceRange），纯函数 + 偏好写穿 +
  // 两条制卡链调用点源码守卫都在专项测试里。
  // 在线视频制卡方式（后台 / 看完再制卡）：写 prefsRepo，生效点是视频页
  // 点制卡时的模式判定（纯函数 resolveVideoMineDispatch）与暂存队列，harness 里
  // 没有在线视频播放器可探；判定、队列落卡、弹窗与引擎暂存契约都在专项测试里。
  'cardCreation/Online video mining':
      'test/media/video/mpv_cache_snapshot_test.dart + test/mining/video_mine_queue_test.dart + test/mining/immersion_mining_cached_snapshot_test.dart',
  // 「保存到」（挖词目标，Anki / Fushi 复习，制卡页「卡片去向」的分段行）：写 prefsRepo；
  // 复习模块关着时切到 Fushi 复习先弹确认框（harness 取消它，按没有变化判）。生效点是 ankiRepositoryProvider 最外层的 SrsMiningAnkiRepository
  // ——制卡时卡片落进复习库还是 Anki。harness 里没有复习库可探；三种目标的落卡、
  // 判重、合并规则与「模块关着时链上没有这一层」由专项测试咬死。
  'cardCreation/Save to': 'test/srs/srs_mining_test.dart',
  // 制卡按钮提示详情（pr5389b）：写 prefsRepo；生效点是下发给 popup.js 的按钮提示行。
  'cardCreation/Show card details in button tips':
      'test/models/popup_header_buttons_test.dart + test/utils/misc/popup_asset_behavior_test.js',
  'cardCreation/Audio padding before sentence':
      'test/settings/mining_audio_padding_guard_test.dart',
  'cardCreation/Audio padding after sentence':
      'test/settings/mining_audio_padding_guard_test.dart',
  // 拍板台 lmJyeqpCaO：无字幕时间时的句子音频（三档 + 窗口长度 / 最长滑条，滑条标题随档位
  // 换）。生效点在视频页画面 OCR 查词的合成锚点（harness 里没有无字幕视频可查词）；
  // 区间纯函数、ffmpeg 参数与页面接线契约在专项测试里咬死。
  'cardCreation/Sentence audio without subtitle timing':
      'test/mining/untimed_sentence_audio_test.dart',
  'cardCreation/Window length': 'test/mining/untimed_sentence_audio_test.dart',
  'cardCreation/Maximum length': 'test/mining/untimed_sentence_audio_test.dart',
  // 有声书倍速制卡：效果在 ffmpeg `-af atempo`（纯函数 buildFfmpegAtempoFilter /
  // buildFfmpegClipArgs tempo 参数）+ 偏好写穿 + 阅读器制卡调用点源码守卫，都在专项测试里。
  'cardCreation/Match sentence audio to playback speed':
      'test/settings/mining_audio_follow_playback_speed_guard_test.dart + test/utils/desktop_audio_clipper_test.dart',
  // 制卡句子音频跟随播放音量（d7mXlstcv9）：效果在 ffmpeg `-af volume`（纯函数
  // buildFfmpegVolumeFilter / 增益换算）+ 偏好写穿 + 歌曲 / 有声书制卡调用点，都在专项测试里。
  'cardCreation/Match sentence audio to playback volume':
      'test/settings/mining_audio_follow_playback_volume_test.dart + test/pages/music_lyrics_page_test.dart + test/utils/desktop_audio_clipper_test.dart',
  // TODO-135: 默认标签区现无条件显示（fushi/分类两开关移出 isConfigured 门控），
  // focus-driven 现能驱动到它们；但它们写的是 AnkiSettings（经 SharedPreferences，
  // 非本测试的内存 DB），故 changed=false。标签拼装行为本体由 fushi_anki 真制卡
  // 测试咬住（tagIncludeHibiki/tagIncludeCategory 开/关各分支）。
  // 制卡页重做（2026-10-16）：「卡片内容」分组两种目标都生效、不再藏在「Anki 已
  // 配置」门控后，焦点驱动现能驱动到这三项；同上写 AnkiSettings（SharedPreferences，
  // 非本测试的内存 DB），故 changed=false。行为本体由专项测试咬住。
  'cardCreation/Allow duplicates':
      'test/anki/anki_duplicate_check_cooldown_test.dart + '
      'test/srs/srs_mining_test.dart',
  // 卡型（AnkiSettings.cardType，schema 项 card_creation.anki.card_type）：同上写 AnkiSettings
  // （SharedPreferences），changed=false。选项随笔记类型、不支持时的说明、token 读写由
  // schema 项测试咬住；制卡时把卡型叠进字段映射的效果在 fushi_anki
  // （MiningRequestOverrides.effectiveMapping / applyCardType）与复习制卡测试里。
  'cardCreation/Card type': 'test/anki/card_type_setting_item_test.dart',
  'cardCreation/Overwrite range':
      'test/anki/anki_overwrite_scope_test.dart + test/srs/srs_mining_test.dart',
  'cardCreation/Compact glossaries':
      'test/anki/anki_compact_glossaries_guard_test.dart',
  // 「制卡提示」两个开关（反馈 zNuGKLIhmT / aK5wv0CnWf）：写的是内存 DB 里的偏好，
  // changed / persisted 已由本测试证实；效果（哪类 toast 不弹）在 widget 树里看不见
  // （FushiToast 走全局 navigatorKey 的 overlay），由纯函数裁决 + 接线源码守卫咬住。
  'cardCreation/Show mining confirmations':
      'test/anki/mine_notice_toggle_test.dart',
  'cardCreation/Show duplicate-card notices':
      'test/anki/mine_notice_toggle_test.dart',
  // 「动图只播放一次」（反馈 ZxyIMK-C5V）：效果在 ffmpeg 产物的循环计数里，widget
  // 树看不到；参数映射与两条动图链的接线由专项测试咬住（-loop 口径已实测）。
  'cardCreation/Play animated images once':
      'test/mining/mining_animated_play_once_test.dart',
  'cardCreation/Add "fushi" tag':
      'packages/fushi_anki/test/mining_tag_and_parallel_test.dart',
  // 效果在出卡处：来源是识别字幕时标签进 note 的 tags。
  'cardCreation/Tag cards from speech-recognized subtitles':
      'packages/fushi_anki/test/speech_subtitle_tag_test.dart + '
      'test/srs/srs_mining_settings_visibility_test.dart',
  'cardCreation/Add source category tag':
      'packages/fushi_anki/test/mining_tag_and_parallel_test.dart',
  // 媒体去重的两个自动开关。与上面两个标签开关同因：写的是 AnkiSettings
  // （经 SharedPreferences，非本测试的内存 DB），故 changed=false；而「自动直接
  // 删除」还是**从属开关**，自动处理关着（默认）时刻意 disabled，焦点驱动本就
  // 拨不动它。行为本体由专项测试咬死：默认关 / 打开后只干跑并要求确认 / 只有再
  // 显式打开自动直接删除才真删 / 7 天节流边界 / 源码守卫。
  'cardCreation/Automatic processing':
      'test/anki/anki_media_dedup_auto_test.dart + '
      'test/settings/settings_flatten_anki_profile_test.dart',
  'cardCreation/Delete automatically without asking':
      'test/anki/anki_media_dedup_auto_test.dart + '
      'test/settings/settings_flatten_anki_profile_test.dart',
  // 批量制卡：同上，写的是 AnkiSettings（经 SharedPreferences，非本测试的内存 DB），
  // 故 changed=false。生效点在 ankiRepositoryProvider 最外层的待发队列装饰器——
  // 开着时制卡不碰后端、一律入队；行为由专项测试咬死。
  'cardCreation/Batch mining':
      'test/anki/pending_mining_anki_repository_test.dart (批量模式)',
  // 连不上 Anki 时暂存卡片：同上写 AnkiSettings，故 changed=false。生效点同在待发
  // 队列装饰器——默认关时拒绝连接原样报失败、开着才入队；行为由专项测试咬死。
  'cardCreation/Hold cards when Anki is unreachable':
      'test/anki/pending_mining_anki_repository_test.dart (连不上时暂存)',
  // issue #1949「启动 Fushi 时自动启动 Anki」：同上写 AnkiSettings，故 changed=false。
  // 生效点在 main() 启动后的 AnkiDesktopLauncher.autoLaunchOnStartup（拉起外部进程，
  // harness 里无从探测）；开关默认关 / 同步客户端后端与远程 AnkiConnect 不启动 /
  // 本机已监听不重复启动 / 路径解析与回填由专项测试咬死。
  'cardCreation/Launch Anki when Fushi starts':
      '../packages/fushi_anki/test/anki_desktop_launcher_test.dart',
  // 本机作为制卡落地设备：写同步域设备本地偏好（认领时刻），生效点在下一轮同步的
  // 跨设备中转（harness 里没有同步后端可探）；认领 / 上传 / 收卡 / 回执全流程由
  // 专项测试用内存资产层两台设备对跑咬死。
  'cardCreation/Receive cards from other devices':
      'test/anki/pending_mine_relay_test.dart',
  // PR#343: 互联「制卡到服务端」开关。写 prefsRepo mine_to_server（changed=true），
  // 生效点在 ankiRepositoryProvider——开关开时把本地仓库包一层 RemoteMiningAnkiRepository，
  // mineEntry/isDuplicate 经互联链路转发到已配对主机（用主机 Anki 落卡），配置类方法仍委派
  // 本地（非 reader CSS / 主题树），无适用 widget 探针；由专项测试咬住转发路由/字段透传/
  // 序列化契约（远端制卡仓库包装 + 转发载荷 + 服务端 handler）。
  // 归属：开关已从「制卡」分类移到「Fushi 互联」→「交给已配对设备」（它的前置条件、
  // 目标设备、失效条件全由互联决定），故登记键的 destId 随之从 cardCreation 变 interconnect。
  'cardCreation/Mine to Fushi Interconnect server':
      'test/anki/remote_mining_anki_repository_test.dart + '
      'test/sync/forwarded_mine_payload_test.dart + '
      'test/sync/fushi_remote_mining_service_test.dart',
  'general/Low memory mode': 'test/models/app_model_low_memory_mode_test.dart',
  'general/Keyboard & gamepad focus navigation':
      'test/shortcuts/global_space_no_activate_test.dart + main.dart 门控安装 FushiFocusRoot/Ring',
  'lookup/Swipe dismiss sensitivity':
      'test/widgets/swipe_dismiss_wrapper_test.dart',
  // BUG-2418：滑动关闭弹窗的「关闭动画」开关（默认 true，关掉＝松手当帧就关）。与上面
  // 两项滑关设置同源、同一条 MediaSource 偏好通道，harness 里同样观测不到写穿与生效：
  // 生效点是 AnimationController.duration 被设成 Duration.zero，既不是 reader CSS
  // 也不是主题树，没有适用的 T4 渲染探针。由专项 widget 行为测试覆盖（「只 pump 一帧」
  // 判别：开着当帧仍在补间、关掉当帧就 onDismiss，另含 eink 不被开关覆盖一条）。
  'lookup/Popup close animation':
      'test/widgets/swipe_dismiss_wrapper_test.dart',
  'reading/Reverse keyboard left/right page-turn direction':
      'test/reader/reader_space_pause_test.dart + test/shortcuts/global_navigation_test.dart',
  // TODO-436/407②：查词弹窗"滑动关闭"开关。归「查词」分组（destId=lookup）。生效点
  // 在 DictionaryPopupLayer 的 swipe 边界（仅顶栏可滑）+ 平台默认纯函数
  // ReaderSettings.defaultSwipeToClose，由专项 widget 行为 + 纯函数真值表测试覆盖
  // （非 reader CSS / 主题树）。
  'lookup/Swipe to close popup':
      'test/pages/dictionary_popup_swipe_close_test.dart',
  // 2026-09-23：滚动模式「继续滚动即关闭查词弹窗」开关（仅连续模式可见）。生效点是
  // LookupDismissBarrier 的沿轴拖动通道 + 阅读器页的滚轮/拖动转发，非 reader CSS /
  // 主题树；barrier 契约由专项 widget 测试覆盖，页面接线由源码守卫覆盖。
  'lookup/Close popup when scrolling':
      'test/pages/lookup_dismiss_barrier_test.dart + '
      'test/reader/reader_popup_scroll_dismiss_wiring_test.dart',
  // 拍板台 8ldy3d8XFA：「制卡后行为」按模块单选（取代 q16Apecgbg 的全局开关）。与上面
  // 两项同一条 MediaSource 偏好通道，harness 里观测不到写穿；生效点是制卡回调落地后的
  // 关栈 + 是否续播（DictionaryPopupLayer.mineSettlement），由专项行为测试、按模块解析的纯
  // 函数测试与两条车道接线守卫覆盖。模块行随模块开关可见，harness 里不一定都出现。
  'lookup/After creating a card in novels':
      'test/pages/close_popup_after_mining_test.dart',
  'lookup/After creating a card in manga':
      'test/pages/close_popup_after_mining_test.dart',
  'lookup/After creating a card in videos':
      'test/pages/close_popup_after_mining_test.dart',
  'lookup/After creating a card in music':
      'test/pages/close_popup_after_mining_test.dart',
  'lookup/After creating a card in games':
      'test/pages/close_popup_after_mining_test.dart',
  'lookup/After creating a card in lookup and elsewhere':
      'test/pages/close_popup_after_mining_test.dart',
  // TODO-861②：「扫描非日文文字」查词开关（PreferencesRepository.scanNonJapaneseText，
  // 默认 true）。焦点遍历能切到并写穿 DB（changed=true），但生效点在注入 JS 的
  // window.scanNonJapaneseText + reader_selection_scripts 的 `scanNonJapaneseText
  // === false` 选区边界分支（非 reader CSS / 主题树），无适用 T4 探针；由专项持久化
  // 往返 + webview 注入 + 选区消费端源码守卫覆盖。
  'lookup/Scan non-Japanese text': 'test/reader/todo861_hoshi_ports_test.dart',
  // TODO-1030 M0：全局查词（应用外）抓取选中文本上下文开关（隐私敏感，默认关，仅桌面）。
  // 焦点遍历能切到并写穿 DB（changed=true），但生效点在 Windows UIA native 捕获 +
  // 纯函数句子裁剪 + 制卡 {sentence} 上下文（非 reader CSS / 主题树），无适用 T4 探针；
  // 由纯函数守卫（含与阅读器分隔符表的双端一致性）+ pref 往返覆盖。
  'lookup/Capture selection context':
      'test/lookup/sentence_extraction_test.dart',
  'system/Enable debug log': 'test/utils/misc/debug_log_service_test.dart',
  // BUG-2628 视频 / 查词性能诊断日志开关：与上面的调试日志同族，落裸
  // SharedPreferences 而不是 prefsRepo（诊断开关不进 Profile 快照，也要能在
  // AppModel 起来前读到），故 harness 的 DB 往返探针看不到它的写入。生效点是
  // 「此后每一条埋点记不记」——由 video_diag_log_test 的门控用例（关着时 add
  // 一行都不进内存环、不建文件；开着时落盘并受 msg-level 过滤）直接咬住。
  'system/Video, manga OCR & lookup diagnostics log':
      'test/diagnostics/video_diag_log_test.dart',
  // 卡顿黑匣子 / 深度归因：与上面的调试日志同族，落裸 SharedPreferences（不进 prefsRepo，
  // harness 的 DB 往返探针看不到写入）；生效点是 JankBlackBox 此后记不记 / 记不记起点调用点，
  // 由 jank_black_box_test 的开关用例直接咬住。
  'system/Stutter black box': 'test/diagnostics/jank_black_box_test.dart',
  'system/Deep attribution': 'test/diagnostics/jank_black_box_test.dart',
  // BUG-1980 代理模式三态（自动/直连/手动）：写 prefsRepo（changed=true），生效点是
  // app_proxy.dart 的出口裁决与 HttpClient.findProxy / authenticateProxy 装配——
  // harness 里没有真实公网出站可探。三态语义（direct 忽略 env 与已填地址、manual
  // 归一失败时安全直连不偷用系统代理、legacy 存量值 fail-open、407 凭据只交付一次）
  // 由 app_proxy_local_bypass_test 的纯判据用例咬住。
  'system/Proxy mode': 'test/utils/net/app_proxy_local_bypass_test.dart',
  // P2P 代理三档（direct/proxy/mixed）：写 prefsRepo（changed=true），生效点是
  // libtorrent session 的 proxy 设置，harness 里没有原生引擎可探。档位语义
  // （默认直连 / 改档才跟全局出口 / mixed=tracker 经代理、DHT 与 peer 直连）
  // 由 resolveP2pProxyHostPort 纯函数用例 + C ABI 桥源码守卫 + overlay 补丁
  // 守卫咬住。
  'system/P2P (torrent) proxy':
      'test/torrent/download_http_client_proxy_test.dart',
  // GitHub 加速镜像开关（b5312214f2，拍板台 0E-r9q489Y）：写 prefsRepo（changed=true），
  // 生效点是请求时现读的镜像候选名单（gitHubMirrorCandidates / 仓库文件候选），
  // harness 里没有出站下载可探。关掉只剩直连与 jsDelivr、重新打开立即恢复、
  // 镜像 URL 分档不受影响，由专项用例咬住。
  'system/Use GitHub download mirrors':
      'test/utils/net/github_mirrors_test.dart: 用户关掉 GitHub 加速镜像（拍板台 0E-r9q489Y）',
  'syncBackup/Auto sync': 'test/sync/sync_gating_test.dart',
  // 自动备份（docs/specs/2026-11-25-auto-backup-restore-points.md）：写 auto_backup_* 设备本地偏好，
  // 生效点是 AutoBackupController 的到期判定 / 建点内容 / 副本目标；harness 里没有定时备份在跑，专项
  // 测试咬住「间隔、带哪些文件、复习媒体、复制到云端 / 服务器」的偏好往返与控制器行为。
  'syncBackup/Frequency': 'test/sync/auto_backup_controller_test.dart',
  'syncBackup/Dictionaries': 'test/sync/auto_backup_controller_test.dart',
  'syncBackup/Books': 'test/sync/auto_backup_controller_test.dart',
  'syncBackup/Audiobook audio': 'test/sync/auto_backup_controller_test.dart',
  'syncBackup/Custom fonts': 'test/sync/auto_backup_controller_test.dart',
  'syncBackup/Videos': 'test/sync/auto_backup_controller_test.dart',
  'syncBackup/Local audio databases':
      'test/sync/auto_backup_controller_test.dart',
  'syncBackup/Games': 'test/sync/auto_backup_controller_test.dart',
  'syncBackup/Include review media':
      'test/sync/auto_backup_controller_test.dart',
  'syncBackup/Copy to cloud':
      'test/sync/auto_backup_controller_test.dart: 云端副本（D8–D11）',
  'syncBackup/Copy to server':
      'test/sync/auto_backup_controller_test.dart: 服务器副本（第四期 D12–D13）',
  // 云备份通道总开关：写 sync_cloud_enabled，生效点是 enabledSyncChannelBackends 不再列出
  // 云通道（常规 / 复习同步与资产传输都从这份枚举取通道）；harness 里没有同步在跑，
  // 专项测试咬住「关掉后通道枚举里没有云通道、凭据保留、复习同步入口不调 body」。
  'syncBackup/Enable cloud sync': 'test/sync/cloud_sync_toggle_test.dart',
  // 复习数据的自动同步（反馈 VNz9dsLeIy）：写 srs_sync_auto，生效点是 SrsSyncScheduler 的几个
  // 自动触发口（常规同步后置步骤 / 互联快速通道 / 本机写入后推送 / host 收到写入）；harness 里没有
  // 复习同步在跑，专项测试咬住「关掉后各自动口不跑、手动与进复习页照跑」。
  'syncBackup/Auto-sync review data': 'test/srs/srs_sync_scheduler_test.dart',
  'syncBackup/Sync statistics': 'test/sync/sync_gating_test.dart',
  // 关掉后云通道不再收发收藏词 / 收藏句，与「同步统计」互相独立。
  'syncBackup/Sync favorites':
      'test/sync/bug_2421_favorite_words_sync_test.dart',
  // 「同步设置」（反馈 AWp-0BtDDv）：写 sync_settings_enabled，生效点是同步一轮里的
  // SyncPhase.settings（读对端快照 → LWW 采纳 → 写本机快照）；harness 里没有同步在跑，
  // 排除清单与两台设备经同一资产存储往返由专项测试咬住。
  'syncBackup/Sync settings': 'test/sync/portable_settings_sync_test.dart',
  // 「合并导入时包含设置」：写 backup_merge_import_settings，生效点是 BackupMergeEngine
  // 合并导入时按 LWW 套用备份里的可移植设置；harness 里不做真导入，专项测试咬住。
  'syncBackup/Include settings when merging a backup':
      'test/sync/backup_merge_import_test.dart',
  // 设备级「同步浏览历史」：生效点是聚合快照按族裁剪（云 / 互联 client / host 三条路径）。
  'syncBackup/Sync browsing history':
      'test/sync/aggregate_web_history_share_gate_test.dart',
  'syncBackup/Upload book files': 'test/sync/sync_gating_test.dart',
  // 「上传漫画文件」（书籍和漫画分开，2026-10-21）：按格式分流的上传 / 不上传、旧名
  // `.epub` 漫画包去重都在这条专项测试里咬住。
  'syncBackup/Upload manga files':
      'test/sync/cloud_manga_content_sync_test.dart',
  'syncBackup/Sync dictionaries': 'test/sync/sync_gating_test.dart',
  'syncBackup/Upload audiobook files': 'test/sync/sync_orchestrator_test.dart',
  'syncBackup/Sync local audio': 'test/sync/sync_orchestrator_test.dart',
  // TODO-212: video destination items are behavior-heavy; schema coverage proves
  // focus/change/persist/restore here, while these narrower probes guard their
  // runtime consumption or the desktop/device seam.
  // TODO-639: auto-play-next is a behavior-only pref (it gates the EOF episode
  // advance, no render-tree effect). Schema coverage proves focus/change/persist/
  // restore through the DB; the runtime gate is covered by the pure-predicate +
  // wiring guards below.
  'video/Auto-play next episode':
      'test/media/video/video_episode_start_policy_test.dart + test/pages/video_playlist_auto_advance_guard_static_test.dart',
  // 底部细进度条：纯渲染开关，生效点在 media_kit controls 子树里，而那棵树在
  // headless 宿主渲染不出来（无 libmpv）——harness 的探针够不到，故登记 backlog。
  // 判据是纯函数（逐条单测）、组件是纯 widget（widget 测试），页面那段接线由源码
  // 守卫钉死，三者合起来覆盖整条链。
  'video/Slim progress bar at the bottom':
      'test/media/video/video_controls_density_test.dart + test/media/video/video_slim_progress_bar_test.dart + test/pages/video_slim_progress_bar_wiring_guard_test.dart',
  'video/Immersive mode':
      'test/pages/video_immersive_mode_levels_guard_test.dart + test/pages/video_statusbar_immersive_guard_test.dart',
  'video/Picture scaling':
      'test/pages/video_fit_mode_test.dart + test/pages/video_window_aspect_lock_static_test.dart',
  'video/Double-tap seek':
      'test/pages/video_double_tap_seek_guard_test.dart + test/pages/video_immersive_mode_levels_guard_test.dart',
  'video/Double-tap zone width':
      'test/media/video/video_double_tap_zone_test.dart',
  // 只在手机上出现；分区与开关往返由手势测试覆盖。
  'video/Swipe up in the middle for subtitles':
      'test/media/video/video_subtitle_browser_gesture_test.dart',
  'video/Lock window to video aspect':
      'test/pages/video_window_aspect_lock_static_test.dart',
  // 截图去向（对话框 / 剪贴板 / 目录）：写 prefsRepo（changed=true），生效点在
  // `_saveScreenshot` 的三分支里，而那条路要么弹系统保存对话框、要么写系统剪贴板、
  // 要么真落盘，harness 里一条都探不到。由枚举往返 + Profile 归属（目录不随 Profile
  // 走）+ 执行体源码守卫（三个分支各自存在、剪贴板真调写入口、直写目录复用重名计数）
  // 咬住。
  'video/Screenshot destination':
      'test/media/video/video_screenshot_destination_test.dart + '
      'test/pages/video_screenshot_filename_test.dart',
  // 点击画面播放/暂停：生效点在 media_kit 桌面控制条主题（鼠标单击），真实手势
  // arena，harness 里探不到。由 config round-trip（含默认 true / 旧档回落）+ 源码守卫
  // （桌面主题接线不得写死、schema 行经双路写穿、只在桌面可见）咬住。
  'video/Tap video to play/pause':
      'test/media/video/video_asbplayer_config_test.dart + '
      'test/pages/video_double_tap_seek_guard_test.dart',
  // 双击画面播放/暂停（BUG-3310）：生效点在 _handleVideoPointerUp 的触屏双击判据。
  // 真实移动控制条 + 宿主 Listener 的手势行为测试驱动触屏双击并断言播放态切换；
  // 判据纯函数、config 旧档回落（不继承 tapTogglesPlayback）与页面接线守卫各有专项。
  'video/Double-tap video to play/pause':
      'test/pages/video_mobile_double_tap_pause_test.dart + '
      'test/media/video/video_double_tap_center_action_test.dart + '
      'test/media/video/video_asbplayer_config_test.dart + '
      'test/pages/video_double_tap_seek_guard_test.dart',
  'video/Obscure subtitles':
      'test/media/video/video_subtitle_obscure_mode_test.dart + test/media/video/video_subtitle_overlay_test.dart + test/shortcuts/video_shortcut_registry_test.dart',
  'video/Obscure secondary subtitle':
      'test/media/video/video_secondary_subtitle_obscure_test.dart + test/media/video/video_subtitle_overlay_test.dart',
  // 遮蔽态「悬停 / 点击显形」总闸（默认开）：写 prefsRepo（changed=true），生效点在
  // [VideoSubtitleOverlay] 的显形状态机——门控落在 MouseRegion 的 onEnter/onExit 与
  // 遮蔽态热区的 onTap 上，harness 里既没有播放器也没有字幕层，没有可探的渲染输入。
  // 由专项测试第 ⑩ 组咬住：关掉后悬停 / 点击对模糊与隐藏都不再揭开、开着时两者照常
  // 显形（两条防恒真基准）、关掉后热区仍拦住盒面上的字符点击、播放中关掉立刻收回
  // 已有的显形态。
  'video/Reveal on hover or tap':
      'test/media/video/video_subtitle_hide_hover_reveal_test.dart',
  // TODO-286: pref-only video settings surfaced in home settings for parity with
  // the in-player sheet. Schema coverage here proves focus/change/persist/restore
  // through the DB; the runtime effect of each underlying config is guarded by the
  // model round-trip / apply tests below (they all flow into the controller on the
  // next play via applyMpvConfigToPlayer / VideoSubtitleOverlay / asb config).
  'video/Long-press speed':
      'test/media/video/video_asbplayer_config_test.dart + test/pages/video_settings_schema_guard_test.dart',
  // 键盘长按快进键临时倍速开关：生效点在视频页 Focus.onKeyEvent 的按键状态机，
  // harness 设置页里没有播放页（且播放页要真实 libmpv）。由纯函数状态机逐条单测 +
  // config 往返（默认开 / 旧档回落）+ 页内接线源码守卫（开关门住按下沿、follow-up
  // 排在主通道前、进入 / 恢复走共用临时倍速）咬住。
  'video/Hold → for temporary speed':
      'test/media/video/video_seek_forward_tap_hold_test.dart + '
      'test/media/video/video_asbplayer_config_test.dart',
  'video/Seek seconds':
      'test/media/video/video_asbplayer_config_test.dart + test/media/video/video_seek_relative_test.dart',
  // 第二档「长步进」秒数：消费点是视频页 Shift+←/→ 快捷键、控制条长步进按钮与
  // 手机遥控 seekStep，harness 设置页里没有播放页。
  'video/Long seek step':
      'test/media/video/video_asbplayer_config_test.dart（longSeekSeconds 默认 / 旧档 / 夹值）+ '
      'test/shortcuts/video_shortcut_registry_test.dart（Shift+←/→ 派发长步进回调）+ '
      'test/sync/video_remote_host_seek_step_test.dart（快照 longSeekSeconds / seekStep 命令）',
  'video/Subtitle pause playback mode':
      'test/media/video/video_asbplayer_config_test.dart',
  'video/Quality enhancement':
      'test/media/video/video_mpv_config_test.dart + test/media/video/video_shader_manager_test.dart',
  // TODO-1120/BUG-538：sigmoid 上采样开关（画质增强/着色器等级组内并列开关），mpv 纯
  // pref，下次开视频 applyMpvConfigToPlayer 应用——效果需真机放视频验，单测覆盖默认关 +
  // encode/decode 往返 + emit yes/no。
  'video/Sigmoid upscaling': 'test/media/video/video_mpv_config_test.dart',
  'video/Hardware decoding': 'test/media/video/video_mpv_config_test.dart',
  'video/Debanding': 'test/media/video/video_mpv_config_test.dart',
  'video/Loop file': 'test/media/video/video_mpv_config_test.dart',
  // HDR：值写穿 videoMpvConfig，生效点在 libmpv（tone-mapping /
  // hdr-compute-peak），harness 探不到渲染输入。round-trip + 白名单挡脏值
  // 由下面这个文件咬住；真实 HDR 片源的映射效果需桌面设备验。
  'video/HDR tone mapping': 'test/media/video/video_hdr_tone_mapping_test.dart',
  'video/Dynamic peak detection':
      'test/media/video/video_hdr_tone_mapping_test.dart',
  // TODO-1247：把播放页内 mpv 详情（画质余项/几何/色彩/音频）平移到首页后，这些
  // 纯 pref 项写穿 videoMpvConfig（下次开视频 applyMpvConfig 应用）；结构化字段
  // round-trip + buildMpvProperties 生效由 video_mpv_config_test.dart 咬住，真实
  // libmpv 渲染效果需桌面设备验（无 widget 探针）。
  'video/Dithering': 'test/media/video/video_mpv_config_test.dart',
  'video/Motion interpolation': 'test/media/video/video_mpv_config_test.dart',
  'video/Deinterlace': 'test/media/video/video_mpv_config_test.dart',
  'video/Linear downscaling': 'test/media/video/video_mpv_config_test.dart',
  'video/Rotation': 'test/media/video/video_mpv_config_test.dart',
  'video/Aspect ratio': 'test/media/video/video_mpv_config_test.dart',
  'video/Zoom': 'test/media/video/video_mpv_config_test.dart',
  'video/Pan & scan (crop borders)':
      'test/media/video/video_mpv_config_test.dart',
  'video/Brightness': 'test/media/video/video_mpv_config_test.dart',
  'video/Contrast': 'test/media/video/video_mpv_config_test.dart',
  'video/Saturation': 'test/media/video/video_mpv_config_test.dart',
  'video/Gamma': 'test/media/video/video_mpv_config_test.dart',
  'video/Hue': 'test/media/video/video_mpv_config_test.dart',
  'video/Preserve pitch when speeding':
      'test/media/video/video_mpv_config_test.dart',
  'video/Channels': 'test/media/video/video_mpv_config_test.dart',
  'video/Normalize downmix loudness':
      'test/media/video/video_mpv_config_test.dart',
  // 直通：下发值由 mpv 配置测试咬住；真正的码流直通要接功放 / 回音壁才能验。
  'video/Dolby / DTS passthrough':
      'test/media/video/video_mpv_config_test.dart',
  // 音量上限（W-qZRr3lwK）：volume-max 下发与编解码由 mpv 配置测试咬住，各音量入口
  // 按上限 clamp 由控制器测试咬住；实际放大响度要真机听。
  'video/Volume limit': 'test/media/video/video_player_controller_test.dart',
  // TODO-1247：尊重 .ass 自带样式开关平移到首页（videoRespectAssStyle 纯 pref）；
  // 生效点在字幕 overlay 标记渲染，由 video_subtitle_overlay_markup_test.dart 咬住。
  "video/Respect subtitle's own style":
      'test/media/video/video_subtitle_overlay_markup_test.dart',
  'video/Font size':
      'test/media/video/video_subtitle_style_test.dart + test/media/video/video_subtitle_overlay_test.dart',
  'video/Font weight':
      'test/media/video/video_subtitle_style_test.dart + test/media/video/video_subtitle_font_consistency_test.dart',
  'video/Shadow': 'test/media/video/video_subtitle_style_test.dart',
  // #xif6-gtSz7：统一外观字幕描边粗细（写 videoSubtitleStyle blob），生效点在
  // VideoSubtitleOverlay 描边层，由专项 widget 测试咬住（描边色 / strokeWidth / 投影层次）。
  'video/Outline width':
      'test/media/video/video_subtitle_user_outline_test.dart',
  'video/Background opacity': 'test/media/video/video_subtitle_style_test.dart',
  'video/Vertical position':
      'test/media/video/video_subtitle_style_test.dart + test/pages/video_subtitle_push_up_guard_test.dart',
  // TODO-2838：主字幕垂直锚定（底/顶）。写 videoSubtitleStyle blob（changed=true），
  // 生效点在 VideoSubtitleOverlay 的统一锚定解析（resolveLayerForcedAnchor →
  // _positionCueGroup 强制置顶 + padding 语义变离顶距离），本 harness 的 video 分组
  // 无适用探针（与主/副字幕位置滑杆同理）。由专项测试咬住：解析纯函数优先级 /
  // overlay 顶锚真几何 / top reserve 避让 / 持久化 round-trip + 旧 blob 兼容。
  'video/Main subtitle anchor':
      'test/media/video/video_subtitle_anchor_drag_test.dart',
  // PR#610「主/副字幕垂直位置分开调节」新增的副字幕位置滑杆（与上面主字幕
  // 'Vertical position' 同量纲、各自独立）。写 prefsRepo（changed=true），生效点在
  // VideoSubtitleOverlay 副字幕层的真几何（_layerBaseline），需真播放器 + media_kit，
  // 本 harness 的 video 分组无适用探针（主字幕位置同理登记）。由专项测试四层咬住：
  // overlay 真几何两层各吃各自基线 / 改一层不牵动另一层 / null=跟随主字幕 /
  // 持久化 round-trip，外加「设置滑杆 → style → 视频页 → overlay」接线源码守卫
  // （群④）——否则删掉滑杆或断掉 layout.part.dart 传参时几何测试照样全绿。
  'video/Secondary subtitle position':
      'test/media/video/video_subtitle_secondary_position_test.dart '
      '(①②③ overlay 真几何/跟随/持久化 + ④ 设置滑杆→视频页→overlay 接线守卫)',
  'video/Show danmaku':
      'test/media/video/video_danmaku_settings_test.dart + test/pages/video_danmaku_wiring_guard_test.dart',
  'video/Online Dandanplay match':
      'test/media/video/video_danmaku_settings_test.dart + test/pages/video_danmaku_wiring_guard_test.dart',
  'video/Active danmaku limit':
      'test/media/video/video_danmaku_settings_test.dart + test/media/video/video_danmaku_layout_test.dart',
  // PR#227: 番剧下载后端选择（外部 qBittorrent / 内置 libtorrent 引擎）。生效点在
  // QbConnectionConfig.backend 字段（编解码 / 向后兼容 / isConfigured），由专项
  // codec 测试覆盖；真实引擎切换是桌面 native 集成，widget 测不到。
  'video/Download backend':
      'test/media/torrent/anime_download_config_backend_test.dart',
  // PR#267: 内置引擎「上传 / 做种」总开关（默认关）。写 QbConnectionConfig.uploadEnabled
  // （changed=true），生效点在纯函数 torrent_upload_policy.shouldAllowUpload +
  // EmbeddedTorrentHost.sweepUploadPolicy 每 tick 下发 native ht_set_upload_mode（非
  // reader CSS / 主题树），无适用 widget 探针；由专项纯函数 + host sweep 测试覆盖，
  // 真实做种回传是桌面/Android native 集成，widget 测不到。
  'video/Enable upload / seeding':
      'test/media/torrent/torrent_upload_policy_test.dart',
  // 阶段 G：「下载」destination 经 body 逃生口内联既有 TorrentSettingsSection
  // 组件（PR#300 在改其内部，不改写）。该组件的 AdaptiveSettingsSwitchRow 开关全部
  // 写 QbConnectionConfig（changed=true），焦点覆盖 harness 能切到并翻转它们，但
  // 生效点在内置 libtorrent 引擎的 session/anti-leech/上传策略下发（native，widget
  // 测不到）；由专项纯函数/编解码测试覆盖。桌面默认后端=embedded，故这些开关在
  // harness 里可达——全部登记（含反吸血二级开关，超集登记无害）。
  'downloads/Enable upload / seeding':
      'test/media/torrent/torrent_upload_policy_test.dart',
  // 「下载引擎」分段行（内置引擎 / 外接 qBittorrent / 互联设备）：写
  // QbConnectionConfig.backend（changed=true），生效点是下载后端的装配
  // （resolveBackend → 哪个引擎接任务），widget 树里没有可探的渲染输入；平台门控与
  // 后端规约由专项测试咬住。
  'downloads/Download engine':
      'test/pages/torrent_settings_android_backend_gating_test.dart + test/media/torrent/anime_download_config_backend_test.dart',
  // 「自动为新任务添加订阅 tracker」：生效点是 addTorrent 之后**多打一次**
  // `/api/v2/torrents/properties` + `addTrackers`（qB 后端，先确认非私有种子）／原生
  // ht_add_trackers（内置引擎，私有种子拒绝），
  // 都在 widget 树之外。torrent_backend_test 咬住的是真行为而不只是编解码：开关为真时
  // 断言请求序列是 add → properties → addTrackers 且 urls 正是订阅拉回来的那两条。
  'downloads/Automatically add subscription trackers to new downloads':
      'test/torrent/torrent_backend_test.dart',
  // 「限速也作用于局域网」：生效点在 native（ht_apply_limits_ex 把上限写进
  // libtorrent 的 local peer class），widget 测不到；由编解码 + 下发透传测试覆盖。
  'downloads/Apply limits to LAN peers':
      'test/media/torrent/anime_download_config_backend_test.dart',
  'downloads/DHT': 'test/media/torrent/anime_download_config_backend_test.dart',
  'downloads/Local peer discovery (LSD)':
      'test/media/torrent/anime_download_config_backend_test.dart',
  'downloads/UPnP port mapping':
      'test/media/torrent/anime_download_config_backend_test.dart',
  'downloads/NAT-PMP port mapping':
      'test/media/torrent/anime_download_config_backend_test.dart',
  'downloads/Anonymous mode':
      'test/media/torrent/anime_download_config_backend_test.dart',
  'downloads/Enable anti-leech':
      'test/media/torrent/anime_download_config_backend_test.dart',
  'downloads/Ban progress cheat':
      'test/media/torrent/anime_download_config_backend_test.dart',
  'downloads/Ban relative progress cheat':
      'test/media/torrent/anime_download_config_backend_test.dart',
  // 「对等加密」2026-10 起从自绘分段条换成标准分段设置行，焦点遍历开始能驱动它；
  // 生效点同样在 native session 下发，由编解码测试覆盖。
  'downloads/Peer encryption':
      'test/media/torrent/anime_download_config_backend_test.dart',
  // 设备/集成 backlog（消费点真机/WebView/Android-only，widget 测不到）
  'reading/Spread direction': 'DEVICE: spread page order in WebView',
  // 标题随 BUG-4368（#3088）改成「单击查词」，持久化 key highlight_on_tap 不变。
  'reading/Look up words on tap':
      'test/reader/reader_tap_zones_test.dart + test/reader/tap_gate_mirror_guard_test.dart'
      ' + DEVICE: WebView onTap lookup',
  // galgame 句子音频长度策略：生效点在 Hook 制卡采集链裁剪音频，harness 设置页没有 Hook 会话。
  'cardCreation/Game card sentence audio':
      'test/mining/gal_mining_settings_test.dart（不裁 / 上限 / 定长 / 关）'
      ' + test/mining/gal_hook_mining_coordinator_test.dart（limit 透传到采集）',
  'cardCreation/Game card audio length':
      'test/mining/gal_mining_settings_test.dart（秒数夹到 1..60、按帧截断 / 补静音）'
      ' + test/mining/gal_hook_mining_coordinator_test.dart（limit 透传到采集）',
  // TODO-1029：开关显示名改为「悬浮控制栏」(en: 'Floating control bar')，覆盖 map
  // 的 key 按渲染英文标签命名，故同步改名。生效=WebView onTapEmpty 收 chrome（设备）
  // + TODO-975 决策#3 底栏切悬浮模式（reader_chrome_floating_test 覆盖）。
  'reading/Floating control bar':
      'DEVICE: WebView onTapEmpty chrome + test/reader/reader_chrome_floating_test.dart',
  // 关掉顶栏和底栏（悬浮球接管）：生效点在阅读器页的 chrome 状态机与悬浮球宿主，
  // 由生效判据真值表 + 页面源码守卫 + 宿主接管 widget 测试覆盖。
  'reading/Hide top and bottom bars':
      'test/reader/reader_hide_toolbars_guard_test.dart + '
      'test/floating_ball/app_floating_ball_host_test.dart',
  // TODO-727: 顶部「阅读进度」百分比指示的显隐开关。生效点在 reader 页 _showTopProgress
  // getter 末尾的 && ReaderFushiSource.showTopProgressBar 与门（WebView 阅读器顶栏 Text
  // 显隐，非 reader CSS / 主题树）；由专项 getter 真值表 + 源码守卫覆盖。默认 true=保持现状。
  'reading/Reading progress indicator':
      'test/settings/top_progress_toggle_guard_test.dart',
  // 底部状态行左段「阅读计时器」（计时器图标 + 字/时 + 本次时长）的显隐开关。生效点
  // 在状态行组件自身的 showTimer 门控与 readerStatusFooterEnabled（两段都关时整条行
  // 连同 28px 底部预留一起消失），既不进 reader CSS 也不进主题树，harness 的渲染输入
  // 观测不到；由专项纯函数真值表 + widget 行为用例覆盖。默认 true=保持现状。
  'reading/Show reading timer': 'test/reader/reader_status_footer_test.dart',
  // 读数胶囊的另两段「本次字数」「字每时」：与「阅读计时器」同一生效点——状态行组件
  // 的 showChars / showSpeed 门控，以及 readerStatusFooterEnabled 的四段门控（计时 /
  // 字数 / 字每时 / 进度都关时整条行连同底部预留一起消失）；不进 reader CSS 也不进
  // 主题树，harness 的渲染输入观测不到。由专项纯函数真值表 + 「session readouts」
  // widget 用例覆盖。
  'reading/Show characters read this session':
      'test/reader/reader_status_footer_test.dart',
  'reading/Show characters per hour':
      'test/reader/reader_status_footer_test.dart',
  // 「收起控制栏时保留读数」：生效点在悬浮态下 readerStatusFooterReserve /
  // readerStatusFooterVisible / readerStatusFooterResting 的 persistent 分支（常驻时
  // 按挤压式占预留、控制栏收起后胶囊仍画、转静息态），同样只作用于状态行组件与
  // 预留高，harness 观测不到；由这三个纯函数的 persistent 真值表 + 静息胶囊 widget
  // 用例覆盖。
  'reading/Keep readouts when controls hide':
      'test/reader/reader_status_footer_test.dart',
  // 视觉小说模式的六个控件：只在 view_mode=vn 时显示——本 harness 驱动「翻页 /
  // 滚动」时会走到 VN，于是它们进入遍历。生效点在 VN 引擎（WebView 分屏 /
  // 逐字显现 / 点空白推进），reader CSS 探针看不到；仅 VN 可见性、每项写穿与
  // 触发一次布局重载由专项 widget 测试咬住，引擎输入由生产 JS 行为测试咬住。
  'reading/Text reveal speed':
      'test/settings/vn_settings_m1_test.dart + '
      'test/reader/reader_production_js_behavior_test.dart',
  'reading/Screen content':
      'test/settings/vn_settings_m1_test.dart + '
      'test/reader/reader_production_js_behavior_test.dart',
  'reading/Sentences per screen':
      'test/settings/vn_settings_m1_test.dart + '
      'test/reader/reader_production_js_behavior_test.dart',
  'reading/Keep dialogue together':
      'test/settings/vn_settings_m1_test.dart + '
      'test/reader/reader_production_js_behavior_test.dart',
  'reading/Keep spoken sentence on one screen':
      'test/settings/vn_settings_m1_test.dart',
  // 「屏末音频」（文字领读，PR #3078）：同属 VN-only，生效点是有声书控制器的屏末
  // 停播 / 翻屏续播，reader CSS 探针看不到。偏好写穿、选「暂停」时顺带打开合并
  // 跨屏朗读句并重载布局由专项 widget 测试咬住，控制器行为由 text_leads 测试咬住。
  'reading/Audio at end of page':
      'test/settings/vn_settings_m1_test.dart + '
      'test/media/audiobook/text_leads_controller_test.dart + '
      'test/media/audiobook/text_leads_page_stop_test.dart',
  'reading/Blank tap advances':
      'test/settings/vn_settings_m1_test.dart + '
      'test/reader/vn_blank_tap_chrome_reveal_bug1195_test.dart',
  // 2026-10 M3E 波次新增的四个设置（harness 能改、能写穿 DB，但生效点不在
  // reader CSS / 主题渲染输入里）：
  // · 阅读计时起点（f68f88c）：生效点是阅读器 StudyClock 的初始暂停 / 首次翻页
  //   起表，由纯函数真值表 + 页面接线源码守卫覆盖。
  'general/Reading timer start':
      'test/stats/reader_study_clock_start_mode_test.dart + '
      'test/pages/reader_study_clock_start_mode_wiring_guard_static_test.dart',
  // · 阅读器工具栏样式（77a4712）：悬浮 / 贴边。阅读器页要活 WebView，专项测试
  //   走设置行写偏好 → readerToolbarsFloating 换算（页面只经它，源码守卫）→
  //   生产 ReaderStatusFooter 渲染形态（胶囊 vs 整宽实体条）。
  'reading/Toolbar style':
      'test/reader/reader_toolbar_style_setting_effect_test.dart',
  // · 纯黑深色（4c32e76）：只在深色下把 surface 压成纯黑，harness 的 t2 渲染
  //   输入观测不到；由 ThemeNotifier 配色真值测试覆盖。
  'appearance/Pure black dark':
      'test/models/theme_notifier_test.dart: '
      'pure black: legacy black-theme users keep it; toggle is independent',
  // · 底栏标签（690c490）：只影响首页 M3E 悬浮底栏的标签显隐，设置页 harness
  //   不挂首页 shell；专项测试走设置行写偏好 → 生产 adaptiveBottomBar 标签画 /
  //   不画（+ 首页接线源码守卫）。
  'navigation/Show navigation bar labels':
      'test/widgets/nav_bar_labels_setting_effect_test.dart',
  // · 底栏样式（2026-10-15 原型）：同上，只影响首页底栏形态；专项测试走
  //   设置行写偏好 → 生产 adaptiveBottomBar 平铺 / 分页滑动切换（+ 首页接线
  //   源码守卫）。
  'navigation/Bottom bar style':
      'test/widgets/nav_bar_style_setting_effect_test.dart',
  // TODO-975: 顶部进度悬浮开关 + 悬浮控件自动隐藏延时。生效点在 reader 页悬浮
  // chrome 状态机（_topProgressReserve/_bottomChromeReserve 派生 + 自动隐藏定时器，
  // 非 reader CSS / 主题树）；由专项纯函数真值表 + 持久化 + 源码守卫覆盖。
  'reading/Floating reading progress':
      'test/reader/reader_chrome_floating_test.dart',
  'reading/Auto-hide floating controls after':
      'test/reader/reader_chrome_floating_test.dart',
  'reading/Invert swipe page turn direction': 'DEVICE: WebView swipe direction',
  // TODO-120: 反转键盘方向键翻页方向——生效点在 reader 键盘处理器（纯函数
  // resolveReaderArrowPageTurn 的 reverse 参数），由专项纯函数测试覆盖。
  'reading/Reverse arrow-key page turn direction':
      'test/reader/reader_space_pause_test.dart',
  'reading/Mouse wheel page-turn interval':
      'DEVICE: WebView wheel page-turn throttle',
  'reading/Swipe page-turn sensitivity':
      'test/reader/swipe_page_turn_sensitivity_test.dart',
  // 小说翻页动画：效果 / 速度 / 跟手经 C（ReaderEngineConfig + updateLive）下发分页
  // shell，持久化 / 置灰由专项测试守，JS 行为（View Transition / 跟手阈值）由 node
  // 真跑生产 shell 的行为测试覆盖；真实动画观感是 WebView 设备项。
  'reading/Page turn animation':
      'test/settings/reader_page_turn_animation_settings_test.dart'
      ' + test/reader/page_turn_animation_behavior_test.dart',
  'reading/Animation speed':
      'test/settings/reader_page_turn_animation_settings_test.dart'
      ' + test/reader/page_turn_animation_behavior_test.dart',
  'reading/Follow finger while dragging':
      'test/settings/reader_page_turn_animation_settings_test.dart'
      ' + test/reader/page_turn_animation_behavior_test.dart',
  // indZkg2A0I 点击翻页区域：消费端在点击时现读 ReaderFushiSource，不进渲染输入；
  // 模板几何 / 偏好 / 宿主接线（空白才分发、弹窗与 VN 点击前进优先）由专项测试守，
  // 真实点按翻页是 WebView 设备项。
  'reading/Tap zones to turn pages':
      'test/reader/reader_tap_zones_test.dart (DEVICE for real WebView taps)',
  'reading/Keep screen awake': 'DEVICE: WakelockPlus channel',
  'reading/Volume button page turning': 'DEVICE: native VolumeKeyChannel',
  'reading/Invert volume buttons': 'DEVICE: native volume-key direction',
  'lookup/Pause on lookup': 'DEVICE: audiobook pause on selection',
  // 查词暂停后关弹窗从被查词那句句首重播：恢复点判据 + 阅读器接线由专项测试守，
  // 真实跳句起播随「查词时暂停」同属设备 backlog。
  'lookup/Restart sentence after lookup':
      'test/media/audiobook/lookup_restart_sentence_test.dart '
      '(DEVICE: resume from sentence start after popup close)',
  // TODO-756b：悬停即查词（视频 onCharHover 门控 + 阅读器 window.__hoverAutoLookup
  // JS 门控）。change/persist/restore 经 DB 由本测试守，运行时悬停查词分流由
  // 行为测试 test/media/video/video_subtitle_hover_lookup_test.dart 覆盖。
  'lookup/Look up on hover':
      'test/media/video/video_subtitle_hover_lookup_test.dart',
  // 悬停查词按键（Shift / Ctrl / Alt）。change/persist/restore 经 DB 由本测试守；值域与
  // 下发给 WebView 的全局名由 test/lookup/hover_lookup_modifier_test.dart 咬住，各入口
  // 改读这一个设置由源码守卫咬住（阅读器 / 歌词 / 漫画 / 字幕列表）。真按键需要真 OS
  // 修饰键 + 真 WebView，widget 层跑不到。
  'lookup/Hover lookup key':
      'test/lookup/hover_lookup_modifier_test.dart + '
      'test/media/audiobook/lyrics_mode_html_test.dart + '
      'test/reader/reader_host_hover_lookup_test.dart',
  // 悬停查词的收尾：离开字幕与浮层即自动关浮层 + 续播。change/persist/restore 经 DB 由
  // 本测试守；运行时的判据与接线（barrier hover 的离开臂、浮层 MouseRegion、关栈汇聚点
  // 复位）由专项测试咬住——真效果需要真播放器 + 真 WebView 浮层 + 真 OS hover，widget
  // 层跑不到。
  'lookup/Resume when leaving lookup':
      'test/pages/video_hover_leave_resume_test.dart',
  'lookup/Aggregate word frequencies': 'DEVICE: popup.js frequency aggregation',
  'lookup/Auto search': 'WIDGET-TODO: HomeDictionaryPage debounce gate',
  // 「允许连接」三态：偏好 → AppModel.fushiApiAccessPolicy（seed 测试）→ 服务端监听地址与
  // 逐请求放行判定（access 测试用本机局域网地址真连，非本机无密钥 403 / 白名单外 403 /
  // 仅本机连 TCP 都建不起来）。harness 里不起真实非回环连接，观测不到。
  'localServices/Allow connections from':
      'test/sync/fushi_api_server_access_test.dart + test/models/fushi_api_key_seed_on_enable_test.dart',
  'localServices/Fushi API server':
      'INTEGRATION: yomitan-api server lifecycle (test/sync/fushi_api_server_manager_test.dart)',
  'lookup/Texthooker (receive text)':
      'INTEGRATION: texthooker WS client lifecycle (test/sync/texthooker_ws_client_manager_test.dart)',
  // 阶段 E：防截屏开关。效果是 native SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)
  // （Windows-only，widget 树测不到）；写穿 + 即时重应用由专项测试咬住。
  'lookup/Block screen capture':
      'test/settings/settings_block_capture_test.dart (native display affinity)',
  'lookup/Auto read word on lookup': 'DEVICE: TTS auto-read',
  'lookup/Lookup audio volume':
      'test/reader/lookup_audio_volume_settings_test.dart + test/utils/misc/lookup_audio_volume_wiring_static_test.dart + test/settings/settings_renderer_test.dart',
  'lookup/Collapse dictionaries': 'DEVICE: popup.js collapse',
  // TODO-845: 折叠词典时仍展开前 N 本。效果在 popup.js createGlossarySection 的
  // <details>.open（WebView 渲染，widget 测不到）；由 node 行为守卫真执行覆盖。
  'lookup/Auto-expand rows':
      'test/pages/popup_auto_expand_dictionaries_test.js (popup.js node behaviour guard) + test/pages/popup_auto_expand_dictionaries_test.dart',
  'lookup/Show expression tags': 'DEVICE: popup.js expression tags',
  // BUG-2284：紧凑释义。效果在 popup.js 的释义排版（WebView 渲染，widget 测不到），
  // 与同组的 collapse / expression tags 同一类；注入侧由
  // test/dictionary/popup_instant_scroll_guard_test.dart 与
  // test/pages/popup_settings_injection_memo_test.dart 钉住。
  'lookup/Compact glossaries': 'DEVICE: popup.js compact glossaries',
  'lookup/Deduplicate pitch accents': 'DEVICE: popup.js pitch dedup',
  // 下面这批「有声书 / 悬浮字幕」项住独立的「听书」一级分类，key 前缀是
  // `listening/`。本表的 key 是「destination/标题」，归属或标题一换 key 就得跟着换。
  //
  // TODO-702: 有声书退出即停（默认）/ 后台续播（可选）。pref-only（门控阅读器
  // dispose 时是否 stop 会话，无渲染树效果）；schema coverage 证 focus/change/
  // persist/restore 经 DB，运行时分流由偏好默认 + dispose 源码守卫覆盖。
  'listening/Keep playing after exit':
      'test/models/preferences_repository_test.dart + test/media/audiobook/audiobook_exit_stop_policy_static_test.dart',
  'listening/Show media notification':
      'DEVICE: native AudioHandler notification',
  // TODO-038: now visible on Windows desktop too (no longer Android-only). The
  // strip is a runner-owned Win32 window, so the real overlay needs a desktop;
  // covered by source guards + device backlog.
  'listening/Floating lyric overlay':
      'test/media/audiobook/floating_lyric_click_through_guard_test.dart + test/settings/floating_lyric_settings_visibility_guard_test.dart + DEVICE: native always-on-top strip',
  'listening/Floating subtitle font size':
      'test/media/audiobook/desktop_floating_lyric_test.dart + DEVICE: native strip font size',
  // TODO-370: 文字 / 按钮底色透明度作用于 ARGB alpha 通道，效果由 scaleAlpha 纯函数测试
  // 覆盖；落到原生悬浮窗的实际像素需真机。
  'listening/Floating subtitle text opacity':
      'test/media/audiobook/floating_lyric_opacity_test.dart (scaleAlpha) + DEVICE: native strip text alpha',
  'listening/Floating subtitle button background opacity':
      'test/media/audiobook/floating_lyric_opacity_test.dart (scaleAlpha) + DEVICE: native strip button alpha',
  // TODO-576: 条背景透明度（默认 70=更不挡视野）作用于条背景 ARGB alpha；缩放由
  // scaleAlpha 纯函数测试覆盖，落到原生悬浮窗的实际像素需真机。
  'listening/Floating subtitle background opacity':
      'test/media/audiobook/floating_lyric_opacity_test.dart (scaleAlpha) + test/settings/floating_lyric_bg_opacity_test.dart + DEVICE: native strip bg alpha',
  // TODO-708 P2: 圆角半径 / 宽度（dp，0=平台原生观感）。偏好往返 + 默认哨兵 + 两个样式
  // 构造点喂入由专项测试覆盖；落到原生悬浮窗的实际圆角/窗宽像素需真机点验。
  'listening/Floating subtitle corner radius':
      'test/media/audiobook/floating_lyric_style_dimensions_test.dart + DEVICE: native strip corner radius (Android GradientDrawable / Windows D2D)',
  'listening/Floating subtitle width':
      'test/media/audiobook/floating_lyric_style_dimensions_test.dart + DEVICE: native strip window width (Android LayoutParams / Windows SetWindowPos)',
  // TODO-708 P4: 悬浮字幕前后 N 行上下文块（N=0 单行）。偏好往返 + 上下文行区间
  // 构建（当前行 start/length 高亮）由专项测试覆盖；落到原生悬浮窗的多行渲染 +
  // 当前行明暗需真机点验。
  'listening/Floating subtitle context lines':
      'test/media/audiobook/floating_lyric_context_pref_test.dart + test/media/audiobook/floating_lyric_context_test.dart + DEVICE: native strip multi-line context + current-line highlight (Android FloatingLyricService / Windows floating_lyric_window)',
  'listening/Tap floating subtitle to look up':
      'test/media/audiobook/floating_lyric_click_through_guard_test.dart + DEVICE: native strip tap lookup',
  'listening/Volume key sentence navigation':
      'DEVICE: native volume-key cue nav',
  'system/Update channel': 'DEVICE: Android-only UpdateChecker (beta/stable)',
  "system/Don't remind me about updates": 'DEVICE: Android-only UpdateChecker',
  'system/Auto-install updates': 'DEVICE: Android-only UpdateChecker install',
  'navigation/Reverse navigation bar': 'WIDGET-TODO: HomePage nav order',
  // 「启动页」住「导航与首页」（item id 的 appearance. 前缀不变，destId 随所属
  // destination）。反馈 #PwEC1evz1E 起泛化为「启动页」
  // 下拉（只列可见模块）；落点判据 homeInitialTab 由纯函数测试钉住，旧开关迁移由
  // preferences_repository_test 钉住。
  'navigation/Startup page':
      'test/pages/home_page_tabs_test.dart + test/models/preferences_repository_test.dart',
  'reading/Reverse reader bottom bar':
      'DEVICE: reader bottom-bar layout order (like reverse nav bar)',
  // TODO-830: 反转有声书底栏 ⏮⏭ 前进/后退按钮的功能方向（per-reader）。change/
  // persist/restore 经 DB 由本测试守；运行时把 ⏮/⏭ 的 icon+tooltip+onPressed 互换
  // 的功能维度由专项 widget 行为测试覆盖（与 reverse-bottom-bar 的位置镜像正交）。
  'listening/Invert bottom-bar skip buttons':
      'test/media/audiobook/audiobook_play_bar_reverse_test.dart',
  // TODO-728: bottom-bar current-sentence toggle. change/persist/restore proven
  // here through the DB; the render effect (cue Text shown/hidden without a
  // layout jump) is covered by a dedicated widget test, and the per-reader
  // layering by the source pref round-trip.
  'reading/Show current sentence':
      'test/media/audiobook/audiobook_play_bar_show_cue_test.dart + test/media/sources/reader_chrome_prefs_728_test.dart',
  // TODO-728: top reading-progress position (left/center/right). Effect point is
  // the reader page _buildTopProgressBar Align/textAlign (WebView reader chrome,
  // not reader CSS / theme tree); covered by pure-fn mapping + tap-toggle guard.
  'reading/Progress position':
      'test/reader/reader_top_progress_test.dart + test/media/sources/reader_chrome_prefs_728_test.dart',

  // ───────────────────────────────────────────────────────────────────────────
  // 下拉型设置项（`SettingsSegmentedItem(dropdown: true)` → AdaptiveSettingsPickerRow）。
  //
  // 这一整类以前**结构性地**逃出了本测试：`_focusedSettingsRow()` 只认 switch /
  // slider / stepper / segmented 四种 widget，下拉行连「被看见」都没有，谈不上覆盖。
  // 补上识别 + 专属驱动（Enter 开菜单 → 方向键 → Enter 提交，见 _driveDropdownRow）
  // 之后，下面这些行第一次进入账目：绝大多数是「改了确实写穿 DB，但生效点在 libmpv /
  // ffmpeg 参数 / 远端制卡载荷 / 同步编排，本 harness 无渲染探针」。
  // 另有一批 changed=false 的，原因**不是**驱动失败而是写的根本不是 `preferences`
  // 表（`db.getAllPrefs()` 的 diff 结构上看不见），逐条在下面写明落点。
  //
  // 「真的被驱动」这一步由 main() 末尾的 picker 数量断言兜底（认出来 ≥20 行、真写穿
  // ≥18 行），所以这里登记的不是「没验」，而是「写穿已验、渲染生效无探针」。

  // 界面语言：pref 写入 + LocaleSettings 真切换 + 顶层 Key 重挂（整树重建才让 t 重算）。
  'general/Interface language':
      'test/settings/locale_switch_no_restart_test.dart',
  // HDR/10-bit 输出：storageValue 往返 + shouldUseHdrOutput 三态真值表 + 控制器只走
  // 合成器 HDR 的源码守卫；真实 HDR 片源效果需桌面设备验。
  'video/HDR / 10-bit output': 'test/media/video/video_hdr_output_test.dart',
  // YouTube 画质：消费点是 pickVideoStreamForTargetHeight（目标档优先/降档省流），
  // 外加「playbackTargetHeight 真被传下去」的接线守卫。
  'video/YouTube quality':
      'test/media/video/youtube_playback_stream_pick_test.dart + '
      'test/media/video/youtube_fast_load_guard_test.dart',
  // galgame 查词触发方式：偏好钳位/往返 + AppModel→controller 下发 + MethodChannel
  // 载荷 lookupTrigger + runner 侧读取，全在同一份偏好行为用例里。
  'game/Wrapped line indent':
      'test/lookup/gal_lookup_surface_profile_test.dart',
  'game/Lookup trigger':
      'test/lookup/gal_hook_overlay_interaction_prefs_test.dart',
  // 视频制卡图片模式：真下发进 ImmersionMiningRequest，且单帧模式一次都不调动图抽取器。
  'cardCreation/Video card image':
      'test/mining/remote_mining_image_mode_test.dart + '
      'test/mining/immersion_capture_test.dart',
  // 动图/静图格式：ffmpeg 参数按格式分派 + 扩展名跟实际字节 + 编码器缺失降级。
  'cardCreation/Video card animation format':
      'test/mining/mining_animated_format_test.dart + '
      'test/mining/remote_mining_animated_format_test.dart',
  'cardCreation/Video card screenshot format':
      'test/mining/mining_still_format_test.dart',
  // 设置页没有播放器。schema 写穿偏好，视频页按偏好锁帧并提供字幕图层，
  // 引擎把合成后的静图导入卡片，动图不叠加。
  'cardCreation/Include subtitles in video card screenshots':
      'test/settings/card_media_schema_test.dart + '
      'test/pages/video_advanced_mining_wiring_guard_test.dart + '
      'test/mining/immersion_mining_engine_test.dart',
  'cardCreation/Galgame card image':
      'test/mining/gal_hook_mining_coordinator_test.dart',
  'cardCreation/Keep game animations at source resolution':
      'test/settings/card_media_schema_test.dart',
  'cardCreation/Game card animation format':
      'test/mining/mining_animated_format_test.dart',
  'cardCreation/Game card screenshot format':
      'test/mining/gal_hook_mining_coordinator_test.dart + '
      'test/mining/mining_still_format_test.dart',
  // 音画同步片段格式：ffmpeg 参数按格式分派（视频页 / gal 窗口）+ 偏好推导（老 MP4 片段
  // 用户保持 MP4）+ 编码器缺失 AV1→VP9→MP4 降级且扩展名跟随实际产物 + WebM 卡片内嵌渲染。
  'cardCreation/Video clip format':
      'test/mining/mining_clip_format_test.dart + '
      'test/mining/synchronized_video_mining_test.dart + '
      'test/mining/immersion_capture_video_test.dart + '
      '../packages/fushi_anki/test/inline_video_cover_test.dart',
  'cardCreation/Game clip format':
      'test/mining/mining_clip_format_test.dart + '
      'test/mining/synchronized_video_mining_test.dart',
  // 同步后端选择：syncChannelScopeOf 是 resolveSyncBackend 的逆（选哪个就解析出哪个），
  // 外加 applyBackupBackendChange 真改变通道归属。
  'syncBackup/Storage backend':
      'test/sync/sync_channel_scope_test.dart + '
      'test/sync/interconnect_backup_backend_test.dart',
  // 首选下载源：所选来源在分片计划里是最优偏好档、不被测速顶掉，不适用时降级可观测，
  // 正负对照都在这两个文件里。
  'system/Preferred download source':
      'test/utils/misc/update_checker_mirror_fallback_test.dart + '
      'test/utils/misc/update_download_sources_test.dart',

  // ── 下面这批 changed=false，因为值不写 `preferences` 表 ──
  // Profile 选择器写的确实是 preferences 的 active_profile_id，但 harness 里只有一个
  // Profile，onChanged 对同一个 id 直接 return——没有第二个值可切，不是驱动失败。
  'profiles/Profile': 'test/profile/profile_repository_test.dart',
  // 八个媒体类型绑定写的是 `media_type_profiles` 表，getAllPrefs() 的 diff 结构上
  // 看不到。穷尽断言「每个 ProfileMediaKind 都有绑定行」+ 表级往返 + resolveProfileId
  // 优先级链共同咬住；epub/srtbook/audiobook/lyrics 四类共用同一条
  // resolveProfileId/enterWorkSession 链，没有逐类型 guard。
  'profiles/Book': _kMediaTypeBindingEvidence,
  'profiles/Subtitle book': _kMediaTypeBindingEvidence,
  'profiles/Audiobook': _kMediaTypeBindingEvidence,
  'profiles/Lyrics mode': _kMediaTypeBindingEvidence,
  'profiles/Video': _kMediaTypeBindingEvidence,
  'profiles/Manga': _kMediaTypeBindingEvidence,
  'profiles/Game': _kMediaTypeBindingEvidence,
  'profiles/Browser': _kMediaTypeBindingEvidence,
  // 语言绑定（v99）与上面八行同理：写的是 `language_profiles` 表，prefs diff 里
  // 结构上看不到。行标签是内容语言选择器的自称显示名（`contentLanguageLabelOf`），
  // 与 `kContentLanguageOptions` 一一对应——那份候选变了，这里要跟着变。
  'profiles/日本語 (ja)': _kLanguageBindingEvidence,
  'profiles/简体中文 (zh-Hans)': _kLanguageBindingEvidence,
  'profiles/繁體中文 (zh-Hant)': _kLanguageBindingEvidence,
  'profiles/한국어 (ko)': _kLanguageBindingEvidence,
  'profiles/English (en)': _kLanguageBindingEvidence,
  'profiles/हिन्दी (hi)': _kLanguageBindingEvidence,
  // 制卡字号写的是 SharedPreferences 里的 AnkiSettings JSON blob（与本表既有的
  // cardCreation 开关同因），消费点是 composeLapisCss(fontScalePercent:)。
  'cardCreation/Card font scale':
      'packages/fushi_anki/test/lapis_styling_test.dart',

  // ───────────────────────────────────────────────────────────────────────────
  // 互联开关。这批行以前压根没被遍历到（下拉行接入后菜单开合改变了列表滚动位置，更多
  // 懒构建的行才进入 widget tree），不是新增设置，是新暴露的账目缺口。
  //
  // 前四条写的是**互联专属**键（setInterconnectSync*Enabled），与 syncBackup/* 那套
  // 云侧开关是两套；不能复用云侧的 orchestrator 证据（那条只咬云通道）。
  'interconnect/Upload book files':
      'test/sync/interconnect_upload_toggles_test.dart',
  // 互联「上传漫画文件」：键路由与继承在 toggles 测试，live 上传按格式过滤在
  // sync_orchestrator_live_book_test。
  'interconnect/Upload manga files':
      'test/sync/interconnect_upload_toggles_test.dart',
  'interconnect/Upload dictionaries':
      'test/sync/interconnect_upload_toggles_test.dart',
  'interconnect/Upload audiobook files':
      'test/sync/interconnect_upload_toggles_test.dart',
  'interconnect/Upload video files':
      'test/sync/interconnect_upload_toggles_test.dart',
  // 统计/收藏分享：AggregateSnapshot 按族裁剪、syncOverClient 上下行都裁、两个都关时
  // 整轮不发请求。
  'interconnect/Share statistics':
      'test/sync/interconnect_share_scope_test.dart',
  'interconnect/Share favorites':
      'test/sync/interconnect_share_scope_test.dart',
  // 互联通道自己的自动同步（反馈 5nWEirdCs2 / BUG-3668）：开关写 interconnect_sync_auto，
  // 效果是自动路径只跑开着的通道（关互联云照跑 / 关云互联照跑），迁移三态在
  // sync_repository_test。
  'interconnect/Auto sync': 'test/sync/sync_channel_isolation_test.dart',
  // service-config 同步：开关是请求前的进场门（关 = 连请求都不发），且是设备本地键。
  'interconnect/Sync service configuration from host':
      'test/sync/interconnect_service_config_test.dart',
  // 互联「限时远程调试」窗口开关（拍板台 Q-VhIhw-1v）：开关只开 / 关 **进程内**的
  // AppRemoteDebugService 窗口（到点强制关，故意不落任何偏好 / DB——重启即关），
  // harness 的「写后读回持久化」探不到；生效点在 /api/debug/* 端点的窗口门（关着回 404）
  // 与本机日志往 host 推。窗口开 / 关 / 到点、门禁与推送状态机由 remote_debug_service_test
  // 咬住，开关行与设置页入口的存在性由 sync_settings_visibility_test 咬住。
  'interconnect/Remote debugging':
      'test/sync/remote_debug_service_test.dart + test/sync/sync_settings_visibility_test.dart',
  // 互联「来源共享」（拍板台 wOMR4_Er7s）：client 开关关 = 一个请求都不发；host 开关在
  // HTTP 端点 /api/interconnect/source-share 里按请求现读（关着 403 disabled）。harness
  // 里没有起 TLS server 与已配对 peer，探不到；由专项测试咬住。
  'interconnect/Receive shared sources':
      'test/sync/interconnect_source_share_test.dart',
  'interconnect/Share sources with my devices':
      'test/sync/interconnect_source_share_test.dart',
  // client「也接收插件」（默认关）：关着时插件整类跳过（专项测试咬住）。
  'interconnect/Also receive plugins':
      'test/sync/interconnect_source_share_test.dart',
  // 开服开关：持久化的是「想开服」的意图（绑定失败也保留），启动失败映射成
  // FushiServerStartError 而不是把开关卡在「已开启」。
  'interconnect/Enable sync server':
      'test/sync/server_enabled_persist_test.dart + '
      'test/sync/server_start_lifecycle_test.dart',
  // 互联 TLS：设置项接 setServerTlsEnabled + 首次 hosting 默认 + TOFU 指纹保留；
  // 打开后真发生的事（自签证书被 SecurityContext 接受、pin 对则 200 / 错则握手失败）。
  'interconnect/Interconnect encryption (HTTPS/TLS)':
      'test/sync/interconnect_tls_entry_guard_test.dart + '
      'test/sync/tls/fushi_tls_identity_test.dart',
  // 互联 P2P 隧道（host 侧许可，默认关）：写设备本地键（changed=true），生效点是
  // FushiServerController 起 iroh 端点 + host 信任区监听口；harness 里没有 server
  // 也没有原生库，探不到。专项测试咬住信任区判据（隧道请求按公网走 PIN、审批框标
  // 「P2P tunnel」）与真隧道端到端；跨 NAT 真打洞仍是设备 backlog。
  'interconnect/Allow remote connections over a P2P tunnel':
      'test/sync/interconnect_p2p_tunnel_test.dart + '
      'INTEGRATION: 跨 NAT 真机打洞',
  // 远端查词的全局开关已删除（2026-11-09 并入每台 host 的「用这台服务器查词典」，
  // 查词 › 词典服务器只剩导航行，不在本覆盖面内）。总闸派生见
  // test/models/app_model_remote_local_merge_test.dart，一次性迁移见
  // test/models/remote_lookup_host_switch_migration_test.dart。
  // 显示远端条目：与 syncBackup/Show remote entries 是同一份 item 定义、同一个消费点。
  'interconnect/Show remote entries':
      'test/pages/home_video_remote_mixed_grid_test.dart + test/pages/reader_remote_mixed_grid_test.dart',
  // 「AI 下视频」两个默认值（下拉，changed=true 写 prefsRepo）：生效点是对话流程
  // 的 reducer——打开对话时读一次偏好快照决定「问不问 / 勾选框初值」，harness 里
  // 没有那条对话。由窄测试咬住写穿 + 选项由代码枚举生成 + 类型化封装往返，
  // reducer 侧的三态行为由 test/media/video/acquisition/ 的 reducer 用例咬住。
  // 视频日语字幕的分段方式 / MOSS 后端：写 prefsRepo（changed=true），生效点在
  // 「生成日语字幕」任务挑识别器时（视频页面板 / 合集页 / 桌面 CLI 都经
  // AppVideoSubtitleService，没给显式值就取这两个偏好），harness 里没有起任务。
  'models/Segmentation':
      'test/ops/ctl_video_subtitle_routes_test.dart（没给 segmenter 用设置里的值）',
  'models/MOSS backend':
      'test/ops/ctl_video_subtitle_routes_test.dart（没给 mossBackend 用设置里的值）',
  // TTS 兜底发音倍速（Models › Fallback voice speed）：写设备本地偏好
  // tts_fallback_speed，生效点是查词 / 制卡的 TTS 兜底合成（倍速烧进音频文件），
  // harness 里没有 TTS 引擎。窄测试咬住读写夹范围 + 合成按倍速变速且按倍速分缓存。
  'cardCreation/Fallback voice speed':
      'test/creator/mining_tts_fallback_test.dart',
  // AI 输出语言：生效点是卡片字段 AI 拼请求时交给模型的语言名（harness 里没有 AI 提供商），
  // 专项测试咬住写穿 + 语言名 + 空值跟随界面语言。
  'ai/AI output language': 'test/settings/ai_field_actions_settings_test.dart',
  'ai/Default quality':
      'test/settings/ai_video_download_settings_test.dart + '
      'test/ai/ai_video_acquisition_preferences_test.dart',
  'ai/Subtitle language':
      'test/settings/ai_video_download_settings_test.dart + '
      'test/ai/ai_video_acquisition_preferences_test.dart',
  // 片源 / 码率偏好：同上，生效点是 reducer 重过滤时的版本排序
  // （filterResourceGroups → rankResourceGroups），由 resource_picker 用例咬住。
  'ai/Preferred source':
      'test/settings/ai_video_download_settings_test.dart + '
      'test/media/video/acquisition/video_acquisition_resource_picker_test.dart',
  'ai/Bitrate':
      'test/settings/ai_video_download_settings_test.dart + '
      'test/media/video/acquisition/video_acquisition_resource_picker_test.dart',
  // 跳过特典：生效点是下载管线的文件优先级（每轮现读偏好）与 AI 下视频的候选清洗，
  // harness 里没有种子。
  'ai/Skip extras':
      'test/settings/ai_video_download_settings_test.dart + '
      'test/media/video/download/video_download_pipeline_service_test.dart + '
      'test/media/video/acquisition/video_acquisition_resource_picker_test.dart',
  // 导入后自动 AI 整理：生效点是自动路径每轮现读开关 / 同意 / 打开时刻（harness 里
  // 没有导入与 AI 提供商），由专项测试咬住（关着不发请求、同意撤回不发、只看打开之后
  // 新入库的）。
  'ai/Organize with AI after import':
      'test/media/collections/library_organize_runner_test.dart',
  // AI 库管家自动路径（默认开）：生效点是去抖后的自动路径每次现读开关与各步 AI
  // 指派（harness 里没有导入、操作上下文与 AI 提供商）。专项测试咬住默认开、没指派
  // 任何 AI 不调度、开着时接管旧自动整理的触发点，编排逻辑由引擎测试覆盖。
  'ai/Curate the library automatically':
      'test/ops/ctl_library_curate_routes_test.dart',
  // AI 管库自动复查（默认开）：生效点是库管家自动路径跑完后的无人值守助手会话
  // （harness 里没有导入、操作上下文与 AI 提供商）。专项测试咬住开关关 / 没指派
  // 助手不跑、首次全库 → 无新条目不跑 → 增量、请求失败不推进水位、流水线关着也复查。
  'ai/Review the library with the AI assistant after imports':
      'test/media/library_curate/library_agent_review_test.dart',
  // 允许已配对设备使用 AI 助手：生效点是互联 host 的 /api/assistant agent 门（harness
  // 里没有互联服务器）。专项测试咬住「关着 → disabled、不建模型」与控制通道写不进去。
  "interconnect/Use this device's AI assistant":
      'test/sync/app_agent_assistant_host_test.dart + '
      'test/settings/ai_agent_peer_access_setting_test.dart',
  // 外部 AI 访问（MCP）：生效点是 MCP 服务端连上来时的令牌 / 开关门（harness 里没有
  // MCP 客户端）。专项测试咬住默认关、AI 写不进去、令牌只在设置页生成、设备本地；
  // 工具宿主测试咬住关着时拒绝调用。
  'ai/External AI access (MCP)':
      'test/settings/ai_mcp_access_setting_test.dart + '
      'test/ai/mcp/ai_mcp_tool_host_test.dart',
  // 联网资料内置站开关：生效点是 AI 下视频 / 视频识别构造 WebKnowledgeClient 时读的
  // 站点集合，harness 里没有那条链路。窄测试咬住写穿 + 空集不回落默认，客户端
  // 测试咬住「只请求传入的站点」。
  'ai/Wikipedia (中文)':
      'test/settings/ai_web_knowledge_settings_test.dart + '
      'test/ai/web_knowledge_test.dart',
  'ai/Wikipedia (日本語)':
      'test/settings/ai_web_knowledge_settings_test.dart + '
      'test/ai/web_knowledge_test.dart',
  'ai/Wikipedia (English)':
      'test/settings/ai_web_knowledge_settings_test.dart + '
      'test/ai/web_knowledge_test.dart',
  'ai/Moegirlpedia (萌娘百科)':
      'test/settings/ai_web_knowledge_settings_test.dart + '
      'test/ai/web_knowledge_test.dart',
  'ai/Anime News Network':
      'test/settings/ai_web_knowledge_settings_test.dart + '
      'test/ai/web_knowledge_test.dart',
  'ai/TVmaze':
      'test/settings/ai_web_knowledge_settings_test.dart + '
      'test/ai/web_knowledge_test.dart',
  // 联网搜索后端（SearXNG / Brave）：生效点是字幕生成装配歌词补齐的查词后端（有可用
  // 配置时加 WebSearchSubtitleLyricsFinder），harness 里没有字幕管线。生效测试从设置项
  // 的写入助手一路走到服务交给管线的 lyricsFinder；偏好读写与客户端（含抓页 SSRF 防护）
  // 各有窄测试。
  'ai/Search backend':
      'test/media/video/subtitle/video_subtitle_web_search_setting_effect_test.dart + '
      'test/ai/ai_web_search_prefs_test.dart + '
      '../packages/fushi_engine/test/ai/web_search_test.dart',
  // 「把抓到的网页交给 AI」（首次确认落下的决定）：没答过 / 关着时 AI 功能读到的联网
  // 搜索是 null。生效测试同上：关着时管线只装 LRCLIB，打开后装上网页搜索。
  'ai/Send fetched pages to AI':
      'test/media/video/subtitle/video_subtitle_web_search_setting_effect_test.dart + '
      'test/ai/ai_web_search_prefs_test.dart',
};

/// 八个媒体类型 → Profile 绑定行共用的证据（同一条 resolveProfileId /
/// enterWorkSession 链 + 同一张 `media_type_profiles` 表）。
const String _kMediaTypeBindingEvidence =
    'test/profile/media_type_binding_new_kinds_guard_test.dart + '
    'test/profile/media_type_binding_video_guard_test.dart + '
    'test/profile/profile_repository_test.dart + '
    'test/database/profiles_test.dart';

/// 语言级 Profile 绑定（v99）的证据链：归一化键的契约、四级优先级（book >
/// language > mediaType > active）、以及建表 + cascade 的迁移测试。
const String _kLanguageBindingEvidence =
    'test/profile/language_binding_test.dart + '
    'test/profile/profile_repository_test.dart + '
    'test/database/migration_v99_language_profiles_test.dart';

/// 焦点驱动的 settings schema **全分组**覆盖测试（Phase 1 Task 4）。
///
/// 用仓库验证过的 settings_renderer harness（测试 AppModel + 内存 DB + 真实
/// schema + 真实 MaterialSettingsRenderer）逐个渲染**每个** destination 的明细
/// 页，再用 [FocusDriver] 以 Tab 焦点遍历整页：每个可聚焦节点若落在某个
/// `AdaptiveSettings*Row` 上就驱动它（Switch 用 Space 激活；Slider / Stepper /
/// Segmented 都是 _GamepadAdjustableValue 单一焦点停靠点，用 Left/Right 方向键
/// 原地调值），验证「改值 → 写穿 DB → 真生效 → 全局可还原」。
///
/// 生效探针按 destination 分派：reading → T1（`ReaderContentStyles.css` 渲染
/// 输入）；appearance → T2（`themeNotifier.theme` 渲染输入）；其余分组多为行为/
/// 持久类，暂无适用探针 → 按设计 §5 显式记为 UNVERIFIED 缺口（待 T4 行为探针），
/// 不静默放水也不误判失败。
///
/// 比 flutter drive 跑 app.main 更确定、更快、无 live-app 后台噪音；逐设置校验
/// 平台无关。整 app 流程的真机/桌面验证由 app_smoke 等承担（Phase 2-4）。
void main() {
  test('reverse arrow setting keeps schema title wired to i18n', () {
    // TODO-586：reverse_arrow 项随 reading destination 搬到 reading 领域文件。
    final String source = File(
      'lib/src/settings/settings_schema_reading.dart',
    ).readAsStringSync();

    expect(source, contains("id: 'reading_controls.reverse_arrow_page_turn'"));
    expect(source, contains('title: t.reverse_arrow_page_turn'));
  });

  // 遍历用例只看得见当前平台显示的行：「截屏识字」按钮在 Linux 上不显示，漏登记时 CI 全绿、
  // 到 Mac 上才红。悬浮球这一页没有行为探针，行又按平台出现得最多，所以按声明核对每一行。
  test('悬浮球设置：各平台的行都要登记，不只当前平台显示的', () {
    final List<String> missing = <String>[
      for (final SettingsSection section
          in buildFloatingBallDestination().sections)
        for (final SettingsItem item in section.items)
          if (item is SettingsSwitchItem ||
              item is SettingsSegmentedItem ||
              item is SettingsSliderItem ||
              item is SettingsStepperItem)
            if (!kCoveredElsewhere.containsKey(
              '${SettingsDestinationId.floatingBall.name}/${item.title}',
            ))
              item.title,
    ];
    expect(missing.toSet(), isEmpty, reason: '写明由哪个用例守着，登记到 kCoveredElsewhere');
  });

  testWidgets(
    'all settings destinations: focus-driven, change persists and takes effect',
    (WidgetTester tester) async {
      // 折叠 section 默认收起会把行移出 widget 树、Tab 焦点驱动够不到它们，静默削弱
      // 本覆盖守卫。强制全展开，让每个 section 的每一行都能被驱动到（见
      // debugSettingsForceExpandAllSections）。
      debugSettingsForceExpandAllSections = true;
      addTearDown(() => debugSettingsForceExpandAllSections = false);
      // 「接收文本（texthooker）」切 ON 会让 TexthookerWsClientManager 连出去：换成永远
      // 连不上的替身，不碰 testWidgets 的假 HttpClient（原因见 channelFactory 注释），
      // 收尾停掉客户端——app 级单例不停就一直活到进程结束。
      final TexthookerWsClientManager texthooker =
          TexthookerWsClientManager.instance;
      final WsChannelFactory previousTexthookerFactory =
          texthooker.channelFactory;
      texthooker.channelFactory = (String url) => _PendingWsChannel();
      addTearDown(() async {
        await texthooker.stop();
        texthooker.channelFactory = previousTexthookerFactory;
      });
      // cardCreation 详情页现在内联渲染 AnkiSettingsBody（扁平化后不再藏在子路由
      // 后），它经 ankiViewModelProvider → BaseAnkiRepository 调
      // SharedPreferences.getInstance()；host 无插件实现会抛 MissingPluginException。
      // mock 空初值让其确定性成功，不依赖异步异常逃逸 takeException 窗口。
      SharedPreferences.setMockInitialValues(<String, Object>{});

      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);

      final ReaderSettings? prevReaderSettings =
          ReaderFushiSource.readerSettings;
      final ReaderSettings readerSettings = ReaderSettings(db);
      await readerSettings.refreshFromDb();
      ReaderFushiSource.readerSettings = readerSettings;
      addTearDown(() => ReaderFushiSource.readerSettings = prevReaderSettings);

      final ThemeNotifier themeNotifier =
          ThemeNotifier(db, () => const TextTheme())
            ..loadFromPrefsSnapshot(<String, String>{
              'design_system': PrefCodec.encode('material'),
              'app_theme_key': PrefCodec.encode('system-theme'),
              'brightness_mode': PrefCodec.encode('system'),
              'custom_theme_seed': PrefCodec.encode(0xFF1F4959),
            });
      addTearDown(themeNotifier.dispose);
      // 页面背景设置发布在进程级 notifier 上，驱动过的值不带出本测试。
      addTearDown(
        () => pageBackdropSettings.value = const PageBackdropSettings(),
      );
      // 用现成公开 seam 把 schema 渲染需要的子系统全部 wire 到同一内存 DB（不改
      // app_model.dart，避开并发 agent 冲突）：wireDatabaseForTesting 设 database；
      // wireLocalAudioForTesting 设 prefsRepo(+localAudioManager) —— prefsRepo 是
      // appearance/lookup/cardCreation/listening/system 绝大多数 blocker 的根源。
      final Directory tmpDir = Directory.systemTemp.createTempSync(
        'fushi_settings_cov_',
      );
      addTearDown(() {
        try {
          tmpDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final PreferencesRepository prefsRepo = PreferencesRepository(db);
      await prefsRepo.loadFromDb();
      final PlatformServices platformServices = testPlatformServices();
      final AppModel appModel = _CoverageAppModel(platformServices)
        ..themeNotifier = themeNotifier
        ..wireDatabaseForTesting(db)
        ..wireLocalAudioForTesting(
          prefsRepo: prefsRepo,
          databaseDirectory: tmpDir,
        )
        // 语言选择器读 locales late-Map；populateLanguages/Locales 是公开纯 Dart
        // 静态注册（startup 也调它们），填好 system 分组的语言项才能渲染。
        ..populateLanguages()
        ..populateLocales();
      await appModel.dictRepo.loadFromDb();

      // 探针：reading→T1 reader CSS；appearance→T2 themeNotifier.theme 渲染输入。
      final ReaderCssEffectProbe readerProbe = ReaderCssEffectProbe(
        () => readerSettings,
      );
      // 「外观 › 页面背景」的强度 / 缓慢漂移不改配色，消费点是路由层背景
      // （LibraryShapeBackdrop → PageBackdropLayer）。harness 把设置页垫在真实的
      // LibraryShapeBackdrop 上，探针读**挂载出来的那一层**画了什么：各形状的
      // 填充色 / 柔光晕染的渐变色（强度改不透明度）与是否在跑漂移动画（AnimatedBuilder 只在动画
      // 控制器存在时出现）。设置页里的预设缩略图也是 PageBackdropLayer，按
      // [settingsPageKey] 排除，只看路由层那一份。
      final GlobalKey settingsPageKey = GlobalKey(debugLabel: 'settings-page');
      String routeBackdropRender() {
        final Finder pageLayers = find.descendant(
          of: find.byKey(settingsPageKey),
          matching: find.byType(PageBackdropLayer),
        );
        final Set<Element> thumbnails = pageLayers.evaluate().toSet();
        final List<Element> routeLayers = find
            .descendant(
              of: find.byType(LibraryShapeBackdrop),
              matching: find.byType(PageBackdropLayer),
            )
            .evaluate()
            .where((Element e) => !thumbnails.contains(e))
            .toList();
        if (routeLayers.isEmpty) return 'backdrop:none';
        final Finder layer = find.byElementPredicate(
          (Element e) => identical(e, routeLayers.single),
        );
        final List<String> fills = find
            .descendant(of: layer, matching: find.byType(DecoratedBox))
            .evaluate()
            .map((Element e) => (e.widget as DecoratedBox).decoration)
            .map(
              (Decoration d) => switch (d) {
                // 形状类预设：形状填充色（强度改不透明度）。
                ShapeDecoration(:final Color? color) => '$color',
                // 柔光晕染（默认预设）：径向渐变色斑，强度改渐变各档不透明度。
                BoxDecoration(:final Gradient gradient) => '${gradient.colors}',
                _ => null,
              },
            )
            .whereType<String>()
            .toList();
        final bool drifting = find
            .descendant(of: layer, matching: find.byType(AnimatedBuilder))
            .evaluate()
            .isNotEmpty;
        return 'backdrop:fills=$fills,drifting=$drifting';
      }

      final RenderInputProbe themeProbe = RenderInputProbe(
        () =>
            '${themeNotifier.theme.colorScheme}|'
            '${themeNotifier.darkTheme.colorScheme}|'
            '${themeNotifier.brightnessMode}|${themeNotifier.appThemeKey}|'
            '${routeBackdropRender()}',
        tier: EffectTier.t2WidgetTree,
      );
      EffectProbe? probeFor(SettingsDestinationId id) => switch (id) {
        SettingsDestinationId.reading => readerProbe,
        SettingsDestinationId.appearance => themeProbe,
        _ => null,
      };

      final ValueNotifier<SettingsDestination?> destNotifier =
          ValueNotifier<SettingsDestination?>(null);
      addTearDown(destNotifier.dispose);
      final Directory adblockDir = Directory.systemTemp.createTempSync(
        'coverage_adblock_',
      );
      addTearDown(() => adblockDir.deleteSync(recursive: true));
      List<SettingsDestination> destinations = const <SettingsDestination>[];

      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith((Ref ref) => appModel),
            // 拼贴打磨（PR #3515）起外观页的外壳样式预览 `ref.watch`
            // fushiBooksProvider 取书封（shell_style_preview.dart），它连带订阅
            // drift `.watch()` 的 StreamProvider。测试结束卸载树时 drift
            // `StreamQueryStore.markAsClosed` 排一个零延时 timer，紧接着的
            // pending-timer 校验必红并挂到 10 分钟超时（同 home_dashboard_page_test
            // 的 bookStreamOverrides）。harness 设置页不测书封，打桩成空书架。
            completedEpubBookKeysOneShotOverride(),
            fushiBooksProvider.overrideWith(
              (ref, language) async => const <MediaItem>[],
            ),
            platformServicesProvider.overrideWithValue(platformServices),
            // 网页广告拦截的状态在 Rust 核心里、落在数据目录下；本 harness 的 AppModel 没走
            // initialise()（没有数据目录），给它一个临时目录，下载一律离线失败（不联网）。
            webAdblockServiceProvider.overrideWith(
              (Ref ref) => WebAdblockService(
                dataDir: () => adblockDir,
                fetcher:
                    (Uri url, {String? etag, String? lastModified}) async =>
                        const AdblockFetchResponse(statusCode: 503),
              ),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(
              useMaterial3: true,
              platform: TargetPlatform.android,
              colorScheme: ColorScheme.fromSeed(
                seedColor: const Color(0xFF386A58),
              ),
            ),
            home: Consumer(
              builder: (BuildContext ctx, WidgetRef ref, Widget? _) {
                final SettingsContext sctx = SettingsContext(
                  context: ctx,
                  ref: ref,
                  readerSource: ReaderFushiSource.instance,
                  refresh: () {},
                );
                // 子 schema 页（SettingsNavigationItem.child）里的行也要进遍历：
                // 顶层枚举不到它们，覆盖会静默缩水。展平走 [_withSubPages]（带深度
                // 上限——child 是闭包、每次返回新实例，基于 identical 的环检测无效）。
                final List<SettingsDestination> all = _withSubPages(
                  buildSettingsSchema(sctx),
                );
                destinations = all;
                // 真实路由层背景垫在设置页下面（与 FushiPageBackdrop 同一组件），
                // 页面背景的设置才有可观测的消费点（见 routeBackdropRender）。
                return LibraryShapeBackdrop(
                  child: KeyedSubtree(
                    key: settingsPageKey,
                    child: ValueListenableBuilder<SettingsDestination?>(
                      valueListenable: destNotifier,
                      builder: (_, SettingsDestination? dest, __) {
                        return MaterialSettingsRenderer().buildDetailPage(
                          settingsContext: sctx,
                          destination: dest ?? all.first,
                        );
                      },
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      final Map<String, String> initial = Map<String, String>.from(
        await db.getAllPrefs(),
      );

      final FocusDriver driver = FocusDriver(tester);
      final List<ItemVerdict> verdicts = <ItemVerdict>[];
      final List<String> destFindings = <String>[];

      for (final SettingsDestination dest in destinations) {
        destNotifier.value = dest;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        // 渲染该分组时可能抛多个异常（最小 harness 缺真实 AppModel 子系统状态）；
        // 全部 drain，记下第一条当发现，跳过该分组（不让残留异常判挂整测）。
        Object? renderEx;
        Object? e;
        while ((e = tester.takeException()) != null) {
          renderEx ??= e;
        }
        if (renderEx != null) {
          destFindings.add('${dest.id.name}: render threw $renderEx');
          debugPrint(
            '[schema-coverage] DEST ${dest.id.name} render FAILED: $renderEx',
          );
          continue;
        }
        final EffectProbe? probe = probeFor(dest.id);
        final Set<FocusNode> seen = <FocusNode>{};
        final Set<String> driven = <String>{};
        int stale = 0;
        for (int step = 0; step < 400; step++) {
          final FocusNode? node = FocusManager.instance.primaryFocus;
          if (node != null && !seen.contains(node)) {
            seen.add(node);
            final _FocusedRow? row = _focusedSettingsRow();
            if (row != null && driven.add(row.title)) {
              verdicts.add(
                await _verifyFocusedNode(
                  tester: tester,
                  driver: driver,
                  db: db,
                  readerSettings: readerSettings,
                  probe: probe,
                  destId: dest.id.name,
                  row: row,
                ),
              );
            }
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump(const Duration(milliseconds: 16));
          final FocusNode? now = FocusManager.instance.primaryFocus;
          if (now == null || seen.contains(now)) {
            if (++stale > 8) break;
          } else {
            stale = 0;
          }
        }
      }

      // 两条会在窄行渲染成菜单的分段项必须真的被驱动；只数总行数无法发现
      // 菜单按键串错行后遍历缩水（此前57行仍能越过>40门）。
      for (final String id in <String>[
        'reading/Reading mode',
        'reading/Furigana display',
      ]) {
        final List<ItemVerdict> rows = verdicts
            .where((ItemVerdict v) => v.id == id)
            .toList();
        expect(rows, hasLength(1), reason: '$id 必须在真实焦点遍历中可达');
        expect(rows.single.changed, isTrue, reason: '$id 必须真正改值');
        expect(rows.single.persisted, isTrue, reason: '$id 必须写穿DB');
        expect(
          rows.single.effectVerified,
          isTrue,
          reason: '$id 必须改变reader CSS渲染输入',
        );
      }

      // 全局还原：改过的 key 写回初值，测试新增的 key 删除，再校验快照一致。
      final Map<String, String> afterAll = Map<String, String>.from(
        await db.getAllPrefs(),
      );
      for (final MapEntry<String, String> e in initial.entries) {
        if (e.key == PreferencesRepository.prefsVersionKey) continue;
        if (afterAll[e.key] != e.value) {
          await db.setPref(e.key, e.value);
        }
      }
      for (final String k in afterAll.keys) {
        if (k == PreferencesRepository.prefsVersionKey) continue;
        if (!initial.containsKey(k)) {
          await db.deletePref(k);
        }
      }
      await readerSettings.refreshFromDb();
      final Map<String, String> restored = Map<String, String>.from(
        await db.getAllPrefs(),
      );
      final List<String> restoreDiff = _mapDiff(initial, restored);
      final bool globallyRestored = restoreDiff.isEmpty;

      // 「Fushi API server」开关被焦点遍历真切到 ON 时会 shelf_io.serve 绑定一个
      // 真实 HttpServer，它带一个 2 分钟 idleTimeout 周期 Timer。全局还原只写回 DB
      // pref，不会停服 → 该 Timer 残留，触发测试结束的「A Timer is still pending」
      // 断言（原 develop 基线红）。必须在**测试 body 内**（FakeAsync 区、pending-
      // timer 校验之前）停服；放 addTearDown 太晚（teardown 在 timer 校验之后跑）。
      // stopFushiApiServer() 是 async，但调用它会**同步**求值到 HttpServer.close()
      // ——close() 在第一个 await 挂起前就同步取消了 idleTimeout Timer。故只需触发调
      // 用、不能 await 它（await 真 socket-close 的 I/O Future 在 FakeAsync 区会死锁；
      // 用 tester.runAsync 又会冲掉无关的 image-cache 真异步引出 path_provider
      // MissingPluginException）。socket 真关闭随后在真实事件循环兑现，与本断言无关。
      // 仅 Yomitan 留 Timer（texthooker/clipboard 切 ON 不留 fake Timer），故只停它。
      unawaited(appModel.browserExtensionHost.stopFushiApiServer());
      // 卡顿黑匣子 / 深度归因开关切到 ON 时，单例 JankBlackBox 持着 StatusMonitor 的 1 秒
      // 周期 Timer（全局还原只写回 pref，不放手）。两个 set 的同步段就关掉开关、取消
      // Timer，同样只触发、不 await（后面的 prefs 写入是真异步）。
      unawaited(JankBlackBox.instance.setDeepAttribution(false));
      unawaited(JankBlackBox.instance.setEnabled(false));
      // 互联「限时远程调试」开关被焦点遍历切到 ON 时，单例 AppRemoteDebugService 的窗口
      // 到点定时器与往 host 推日志的周期 Timer 都挂着；窗口状态在进程内、不进 pref，全局
      // 还原管不到。close() 同步取消两者（窗口状态流回调里 _stopPushing 同步执行）。
      AppRemoteDebugService.instance.close();

      for (final ItemVerdict v in verdicts) {
        debugPrint('[schema-coverage] ${_describe(v)}');
      }
      final int changed = verdicts.where((ItemVerdict v) => v.changed).length;
      final int effect = verdicts
          .where((ItemVerdict v) => v.effectVerified)
          .length;
      final int unverified = verdicts
          .where((ItemVerdict v) => v.changed && !v.effectVerified)
          .length;
      debugPrint(
        '[schema-coverage] ALL destinations: rows=${verdicts.length} '
        'changed=$changed effectVerified=$effect '
        'unverified(待 T4)=$unverified globallyRestored=$globallyRestored '
        'destFindings=${destFindings.length}',
      );
      for (final String f in destFindings) {
        debugPrint('[schema-coverage] DEST-FINDING: $f');
      }

      // 账目：每个 changed 但未 effect-verified 的设置，要么有专项探针、要么登记
      // 设备 backlog（kCoveredElsewhere），不允许静默缺口。
      final List<ItemVerdict> stillUnaccounted = verdicts
          .where(
            (ItemVerdict v) =>
                !v.effectVerified && !kCoveredElsewhere.containsKey(v.id),
          )
          .toList();
      for (final ItemVerdict v in stillUnaccounted) {
        debugPrint(
          '[schema-coverage] STILL-UNACCOUNTED: ${v.id} '
          '(${v.controlType}) — 既无探针也未登记 backlog',
        );
      }
      debugPrint(
        '[schema-coverage] coverage accounting: '
        'effectVerified=$effect '
        'coveredElsewhere=${verdicts.where((ItemVerdict v) => !v.effectVerified && kCoveredElsewhere.containsKey(v.id)).length} '
        'stillUnaccounted=${stillUnaccounted.length}',
      );

      expect(
        stillUnaccounted,
        isEmpty,
        reason:
            '每个 changed 但未 effect-verified 的设置都必须登记到 '
            'kCoveredElsewhere（专项测试或设备 backlog），不允许静默缺口。'
            '未登记: ${stillUnaccounted.map((ItemVerdict v) => v.id).join(", ")}',
      );

      expect(
        destFindings,
        isEmpty,
        reason:
            '全部 8 个 destination 都应能渲染（根本性修复：测试侧 wire 全部'
            '子系统）。渲染失败: ${destFindings.join("; ")}',
      );
      expect(
        verdicts.length,
        greaterThan(40),
        reason: '应遍历到跨全部 8 个分组的大量可操作控件（焦点可达）',
      );
      final List<ItemVerdict> notPersisted = verdicts
          .where((ItemVerdict v) => v.changed && !v.persisted)
          .toList();
      expect(
        notPersisted,
        isEmpty,
        reason:
            '改了却没写穿 DB 的控件: '
            '${notPersisted.map((ItemVerdict v) => v.id).join(", ")}',
      );
      expect(
        verdicts.where((ItemVerdict v) => v.effectVerified).length,
        greaterThanOrEqualTo(8),
        reason: 'reading(T1)+appearance(T2) 应有多项被探针确认真生效',
      );
      // 下拉行（`SettingsSegmentedItem(dropdown: true)`）以前根本不在 _focusedSettingsRow
      // 的识别名单里，整类设置项一条账都没有。光「认出来」不够——`FocusDriver.adjust` 的
      // 左右键在 DropdownMenu 里被映射成文本光标 intent，一步都动不了，认出来也全是
      // changed=false。所以这里钉的是「真的被驱动、真的写穿了 DB 的下拉行数量」：
      // _driveDropdownRow 的 Enter→方向键→Enter 序列一旦退化，这条先红。
      final List<ItemVerdict> pickers = verdicts
          .where((ItemVerdict v) => v.controlType == _RowKind.picker.name)
          .toList();
      expect(
        pickers.length,
        greaterThanOrEqualTo(20),
        reason: '全仓下拉型设置项应被遍历到（认出来这一步）',
      );
      // 「驱动那一步」以前钉的是绝对数（写穿 >= 18）——那数的是**当前平台恰好有
      // 多少行**，不是不变式。下拉行里有 4 条挂着 `Platform.isWindows`
      // （`game/Lookup trigger` 与 cardCreation 的三条 Game* 卡图格式），于是本机
      // 36 条里 21 条写穿、Linux CI 少掉那 4 条只剩 17，同一份代码 Win 绿 Linux 红。
      //
      // 真正要守的是「驱动序列没退化」，那与平台无关，直接钉两条：
      // ① 凡是真被驱动动了的下拉行（changed），必须写穿 DB —— 一条都不许漏；
      // ② 至少一半被认出来的下拉行真的驱动得动 —— `_driveDropdownRow` 退化成
      //    认得出、动不了（changed 全 false）时这条先红。
      // 剩下驱动不动的是 `profiles/*`（changed=false，见下）与
      // `cardCreation/Card font scale`（`SettingsBodySearchEntry`，真控件在 Lapis
      // 模板编辑器自绘 body 里，本来就不经通用驱动器）。
      final List<ItemVerdict> drivenPickers = pickers
          .where((ItemVerdict v) => v.changed)
          .toList();
      final List<ItemVerdict> drivenNotPersisted = drivenPickers
          .where((ItemVerdict v) => !v.persisted)
          .toList();
      expect(
        drivenNotPersisted,
        isEmpty,
        reason:
            '被驱动动了却没写穿 DB 的下拉行: '
            '${drivenNotPersisted.map((ItemVerdict v) => v.id).join(", ")}',
      );
      expect(
        drivenPickers.length * 2,
        greaterThanOrEqualTo(pickers.length),
        reason:
            '下拉行必须真的驱动得动（驱动那一步）：认出 ${pickers.length} 条、'
            '只驱动得动 ${drivenPickers.length} 条。驱动不动的: '
            '${pickers.where((ItemVerdict v) => !v.changed).map((ItemVerdict v) => v.id).join(", ")}',
      );
      expect(
        globallyRestored,
        isTrue,
        reason: '全部设置必须能还原到初始快照。diff: ${restoreDiff.join("; ")}',
      );
    },
  );
}

String _describe(ItemVerdict v) {
  final String status = v.isPass
      ? 'PASS'
      : (v.changed && !v.effectVerified ? 'UNVERIFIED' : 'FAIL');
  return '[${v.controlType}] ${v.id} reached=${v.reached} '
      'changed=${v.changed} persisted=${v.persisted} '
      'effect=${v.effectVerified} restored=${v.restored} $status'
      '${v.note.isEmpty ? "" : " — ${v.note}"}';
}

_FocusedRow? _focusedSettingsRow() {
  final BuildContext? ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return null;
  _FocusedRow? found;
  bool sawChoiceMenu = false;
  ctx.visitAncestorElements((Element el) {
    final Widget w = el.widget;
    if (w is SettingsChoiceMenuRow) sawChoiceMenu = true;
    if (w is AdaptiveSettingsSwitchRow) {
      found = _FocusedRow(title: w.title, kind: _RowKind.switchRow);
      return false;
    }
    if (w is AdaptiveSettingsSliderRow) {
      found = _FocusedRow(title: w.title, kind: _RowKind.slider);
      return false;
    }
    if (w is AdaptiveSettingsStepperRow) {
      found = _FocusedRow(title: w.title, kind: _RowKind.stepper);
      return false;
    }
    if (w is AdaptiveSettingsSegmentedRow) {
      found = _FocusedRow(
        title: (w as dynamic).title as String,
        kind: _RowKind.segmented,
        optionCount: ((w as dynamic).segments as List<Object?>).length,
        renderedAsMenu: sawChoiceMenu,
      );
      return false;
    }
    // `SettingsSegmentedItem(dropdown: true)` 渲染成 picker 行而不是分段条
    // （settings_schema_widgets.dart 的 `_segmented`）。这一支以前根本不在识别名单里，
    // 于是**所有**下拉型设置项都逃出了「改了能写穿 DB」的账目——不是没覆盖到，是压根
    // 没被看见。泛型 `<T>` 用 dynamic 取 title，同 segmented 那支。
    if (w is AdaptiveSettingsPickerRow) {
      found = _FocusedRow(
        title: (w as dynamic).title as String,
        kind: _RowKind.picker,
        optionCount: ((w as dynamic).options as List<Object?>).length,
      );
      return false;
    }
    return true;
  });
  return found;
}

/// 当前在树里的路由（页面 + 对话框 / 菜单）个数：每个 [ModalRoute] 建一个
/// `_ModalScope`。驱动后变多 = 弹出了模态框。
int _modalScopeCount() => find
    .byWidgetPredicate(
      (Widget w) => w.runtimeType.toString().startsWith('_ModalScope<'),
      skipOffstage: false,
    )
    .evaluate()
    .length;

Future<ItemVerdict> _verifyFocusedNode({
  required WidgetTester tester,
  required FocusDriver driver,
  required FushiDatabase db,
  required ReaderSettings readerSettings,
  required EffectProbe? probe,
  required String destId,
  required _FocusedRow row,
}) async {
  await readerSettings.refreshFromDb();
  final EffectSnapshot? effBefore = probe?.capture();
  final Map<String, String> before = Map<String, String>.from(
    await db.getAllPrefs(),
  );
  // 界面语言本身也是一个可驱动的设置，而 verdict 的身份键是**渲染出来的标题**。驱动
  // 它一次，之后每一行的 id 都换成另一种语言，与账本（英文标题）整批对不上——本轮的
  // 覆盖结论就会变成「几十条从没见过的新项」，而磁盘上什么都没少覆盖。所以驱动完立刻
  // 把渲染语言复位，让身份键在整轮里恒是同一种语言；语言 pref 本身由全局还原兜底。
  final AppLocale localeBefore = LocaleSettings.currentLocale;
  final int routesBefore = _modalScopeCount();

  if (row.kind == _RowKind.switchRow) {
    await driver.activate();
    await tester.pump(const Duration(milliseconds: 50));
  } else if (row.kind == _RowKind.segmented && row.renderedAsMenu) {
    // 分段项在窄行里退化成菜单行（M3E 连接式按钮组更宽，2026-10 设置 kit
    // 详情栏里 800 宽 harness 的「翻页/滚动」「隐藏注音」都走这条）。菜单行
    // 不接左右键：照分段条那样 adjust(±4) 只会把焦点挪出这一行，随后的 Enter
    // 落到下一行、改错设置。按菜单的真实焦点序列驱动，保持与分段条相同的
    // 「往一端走 4 步，没变就往另一端」语义。
    await _driveChoiceMenuRow(
      tester: tester,
      driver: driver,
      db: db,
      before: before,
    );
  } else if (row.kind == _RowKind.picker) {
    await _driveDropdownRow(
      tester: tester,
      driver: driver,
      db: db,
      before: before,
    );
  } else {
    await driver.adjust(steps: 4);
    await tester.pump(const Duration(milliseconds: 50));
    if (_mapsEqual(before, await db.getAllPrefs())) {
      await driver.adjust(steps: -4);
      await tester.pump(const Duration(milliseconds: 50));
    }
    // MD3 重设计：选项多 / 文字长 / 行太窄时分段行退回 Android 16 ListPreference
    // 形态的菜单选择行（SettingsChoiceMenuRow，settingsChoiceUsesSegments 判据）。
    // 它的焦点模型与下拉行相同：Enter 开菜单 → 方向键选项 → Enter 确认，左右键
    // 不逐段切换。仍按真实焦点序列驱动，不放宽「改了能写穿 DB」的判据。
    if (row.kind == _RowKind.segmented &&
        _mapsEqual(before, await db.getAllPrefs())) {
      await _driveDropdownRow(
        tester: tester,
        driver: driver,
        db: db,
        before: before,
      );
    }
  }
  // 有的选项切过去要先确认（制卡页「保存到」切到 Fushi 复习而复习模块关着时，
  // 弹「开启 Fushi 复习」确认框）。驱动后等收尾动画走完（下拉 / 菜单的退场），
  // 还多出来的路由就是驱动弹出的模态框：取消它（设置不变，按没有变化判），
  // 否则它挡住后面所有行，整轮焦点都卡在框里。
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  if (_modalScopeCount() > routesBefore) {
    await tester.state<NavigatorState>(find.byType(Navigator).first).maybePop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }
  if (LocaleSettings.currentLocale != localeBefore) {
    LocaleSettings.setLocale(localeBefore);
    await tester.pump(const Duration(milliseconds: 50));
  }
  final Object? thrown = tester.takeException();

  final Map<String, String> after = Map<String, String>.from(
    await db.getAllPrefs(),
  );
  await readerSettings.refreshFromDb();
  final bool persisted = !_mapsEqual(before, after);
  final bool changed = persisted;

  bool effectVerified = false;
  String note = '';
  if (probe != null && effBefore != null && changed) {
    effectVerified = probe.compare(effBefore, probe.capture()).changed;
    if (!effectVerified) {
      note = 'EFFECT UNVERIFIED: ${probe.kind.name} 渲染输入无变化（多为行为类设置，待 T4）';
    }
  } else if (!changed) {
    note =
        'no change observed（驱动键不对 / 控件被门控 disabled）'
        '${row.kind == _RowKind.picker ? "; options=${row.optionCount}" : ""}';
  } else {
    note = 'EFFECT UNVERIFIED: 该分组暂无适用探针（待 T4 行为探针）';
  }
  if (thrown != null) {
    note = '${note.isEmpty ? "" : "$note; "}THREW: $thrown';
  }

  return ItemVerdict(
    id: '$destId/${row.title}',
    controlType: row.kind.name,
    reached: true,
    changed: changed,
    persisted: persisted,
    effectVerified: effectVerified,
    restored: true,
    note: note,
  );
}

/// 焦点驱动一个下拉（picker）设置行。
///
/// 它不是「左右键调一格」的控件，所以 [FocusDriver.adjust] 那条路一步都动不了：
/// Tab 落在 `DropdownMenu` 尾部的展开 IconButton 上，而 `DropdownMenu` 把左右键映射
/// 成**文本光标** intent（`ExtendSelectionByCharacterIntent`），值永远不变。真实序列是
/// Enter 开菜单（焦点转到 DropdownMenu 内部节点）→ 方向键移动高亮 → Enter 提交选中。
///
/// 先试「下一项」，值没变再试「上一项」——当前值已经是列表末项时下一项会绕回自身。
Future<void> _driveDropdownRow({
  required WidgetTester tester,
  required FocusDriver driver,
  required FushiDatabase db,
  required Map<String, String> before,
}) async {
  for (final LogicalKeyboardKey key in <LogicalKeyboardKey>[
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowUp,
  ]) {
    await driver.activate();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(key);
    await tester.pump(const Duration(milliseconds: 50));
    await driver.activate();
    await tester.pump(const Duration(milliseconds: 100));
    if (!_mapsEqual(before, await db.getAllPrefs())) return;
  }
}

/// 焦点驱动一个「退化成菜单」的分段设置行（[SettingsChoiceMenuRow]）。
///
/// Enter 打开菜单（键盘打开时焦点落在当前项）→ 方向键走最多 4 项（菜单不回绕，
/// 到端即停，与分段条 adjust(4) 的夹取同语义）→ Enter 选中。值没变（当前项已在
/// 那一端）就反方向再来一次。
Future<void> _driveChoiceMenuRow({
  required WidgetTester tester,
  required FocusDriver driver,
  required FushiDatabase db,
  required Map<String, String> before,
}) async {
  for (final LogicalKeyboardKey key in <LogicalKeyboardKey>[
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowUp,
  ]) {
    await driver.activate();
    // 等菜单路由开完（fushiM3eMenuAnimationStyle 300ms）、焦点落进菜单项
    // （_focusInitial 在首帧后）。设置页可能有常驻动画，不用 pumpAndSettle。
    await tester.pump();
    await tester.pump(fushiM3eMenuAnimationStyle.duration! * 2);
    for (int i = 0; i < 4; i++) {
      await tester.sendKeyEvent(key);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await driver.activate();
    await tester.pump();
    await tester.pump(fushiM3eMenuAnimationStyle.reverseDuration! * 2);
    if (!_mapsEqual(before, await db.getAllPrefs())) return;
  }
}

bool _mapsEqual(Map<String, String> a, Map<String, String> b) {
  if (a.length != b.length) return false;
  for (final MapEntry<String, String> e in a.entries) {
    if (b[e.key] != e.value) return false;
  }
  return true;
}

List<String> _mapDiff(Map<String, String> before, Map<String, String> after) {
  final List<String> out = <String>[];
  final Set<String> keys = <String>{...before.keys, ...after.keys};
  for (final String key in keys) {
    if (key == PreferencesRepository.prefsVersionKey) continue;
    if (!before.containsKey(key)) {
      out.add('+$key=${after[key]}');
    } else if (!after.containsKey(key)) {
      out.add('-$key=${before[key]}');
    } else if (before[key] != after[key]) {
      out.add('$key: ${before[key]} -> ${after[key]}');
    }
  }
  out.sort();
  return out;
}

enum _RowKind { switchRow, slider, stepper, segmented, picker }

/// 永远停在「连接中」的 WS 通道：`ready` 不完成，客户端既不监听 stream，也不排重连 timer。
class _PendingWsChannel implements WebSocketChannel {
  @override
  Future<void> get ready => Completer<void>().future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FocusedRow {
  const _FocusedRow({
    required this.title,
    required this.kind,
    this.optionCount = 0,
    this.renderedAsMenu = false,
  });
  final String title;
  final _RowKind kind;

  /// [_RowKind.segmented] 的项此刻被渲染成菜单选择行（[SettingsChoiceMenuRow]，
  /// `settingsChoiceUsesSegments` 判据：行宽放不下连接式按钮组时）。
  final bool renderedAsMenu;

  /// [_RowKind.picker] 的可选项数（其它 kind 恒 0）。
  final int optionCount;
}

class _CoverageAppModel extends AppModel {
  _CoverageAppModel(PlatformServices platformServices)
    : super(platformServices);

  final PackageInfo _packageInfo = PackageInfo(
    appName: 'Fushi',
    packageName: 'jp.fushi.test',
    version: '9.8.7',
    buildNumber: '654',
  );

  @override
  PackageInfo get packageInfo => _packageInfo;
}

/// 顶层 destination + 它们经 [SettingsNavigationItem.child] 挂出来的**子 schema 页**。
///
/// C0 引入子页之后，本 harness 如果只枚举 `buildSettingsSchema()` 的顶层结果，
/// 那么 C1/C2 把同步/互联的行搬进子页的那一刻，这些行就**静默退出**了覆盖面——
/// 测试照样绿，只是少测了 N 行。而本文件头部写的契约恰恰是「no silent caps：
/// 每个 changed 但未 effect-verified 的设置都必须有去处」，静默缩小枚举面正是
/// 它要防的事。
///
/// 子页复用 [SettingsDetailPage] 同一套详情壳，所以在这里把它们展平成同级
/// destination 喂给同一个渲染 + Tab 遍历循环即可（子页共用父分类的 id，
/// `probeFor(dest.id)` 因此继续命中父分类的探针）。
///
/// 深度上限 3：`child` 是闭包，每次调用返回新实例，基于 identical 的环检测无效，
/// A→B→A 这种写法会直接栈溢出。
List<SettingsDestination> _withSubPages(List<SettingsDestination> tops) {
  final List<SettingsDestination> out = <SettingsDestination>[];
  void visit(SettingsDestination destination, int depth) {
    out.add(destination);
    if (depth >= 3) return;
    for (final SettingsSection section in destination.sections) {
      for (final SettingsItem item in section.items) {
        if (item is SettingsNavigationItem && item.child != null) {
          final SettingsDestination child = item.child!();
          if (child.tabs.length > 1) {
            // 带页签的子页一次只渲染一个页签的分组：逐页签展平，每页的行都进遍历
            // （否则只有首个页签的行被覆盖，其余静默缩水）。
            for (final SettingsDestinationTab tab in child.tabs) {
              visit(child.tabPage(tab.id), depth + 1);
            }
          } else {
            visit(child, depth + 1);
          }
        }
      }
    }
  }

  for (final SettingsDestination destination in tops) {
    visit(destination, 0);
  }
  return out;
}
