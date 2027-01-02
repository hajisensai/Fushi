/// 音乐播放页 / 歌词页（设计 §6.1–6.2、§11.2、§12）：封面 ↔ 逐字歌词共享轴切换，Apple /
/// MD3 两套背景，宽屏双栏 / 窄屏单栏几何取自 `media/shared/lyrics_shell/`（与有声书歌词模式
/// 同一份）。
///
/// - 歌词：`MusicLyricsService.resolve`（sidecar → 内嵌 → LRCLIB），`KaraokeLyricsView`
///   原生渲染，时钟是本地插值的 [MusicLyricsClock]，逐帧不跨 FFI；
/// - 偏移：顶栏「歌词显示」快捷面板里 ±100 ms，实时生效并持久化到该来源的
///   `music_lyrics.offset_ms`（主控件区不再放偏移，用户 2026-12-10）；
/// - 查词：长按 / 点词 → 既有查词弹窗（本页是 [BaseSourcePage]，弹窗层就在树里），
///   查词时按设置自动暂停；
/// - 制卡（§12）：句子 = 查词所在那行，音频片段 = 该行前后各扩 0.5 s，卡图 = 封面，出处 =
///   `music` 来源链接 + 制卡历史 `position_ms` / `duration_ms`（L3）；「高级制卡」可加减
///   前后文行（句子与音频片段跟着合并）、微调片段起止并试听（反馈 l8XrV_IfXH）；
/// - AB 循环一行 / 多行（mpv 原生 ab-loop）；
/// - 来源：选来源（本地候选 + 在线模糊搜索）写成用户行，可恢复自动来源，可显式导出 TTML。
///   不做歌词编辑与自动注音（所有者 2026-10-24 拍板，设计 D11）；
/// - 卡拉 OK 字幕页（P3，§6.3 / §9.2）：歌词来源是 ASS 或音频旁有同名 `.cdg` 时出现入口；
///   ASS 带字幕组特效且设置为「自动 / 原样」时，歌词区顶上提示去原样渲染。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart' show LogicalKeyboardKey, KeyDownEvent;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:fushi_core/fushi_core.dart'
    show
        createScratchTemp,
        FushiDatabase,
        TagHostKind,
        kStatSourceMusic,
        runIsolateWithRoots;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show FushiRubySpan, TokenizationService;
import 'package:fushi/src/pages/implementations/music/music_plugin_labels.dart';
import 'package:fushi/src/media/nsfw/nsfw_card_image.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue, AudioPlaybackRange;
import 'package:fushi_engine/media/video/subtitle/subtitle_content_language.dart'
    show detectSubtitleContentLanguage, SubtitleContentLanguage;
import 'package:fushi_music/fushi_music.dart';

import 'package:fushi/src/anki/mined_card_undo.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/media/music/music_disc_art.dart'
    show MusicDiscArtIndex, isLocalMusicTrackPath;
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/music/music_range_preview.dart';
import 'package:fushi/src/media/playback/playback_hold_set.dart';
import 'package:fushi/src/media/range_playback.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_channel.dart';
import 'package:fushi/src/media/favorites/favorite_lookup_context.dart';
import 'package:fushi/src/lookup/latin_word_lookup.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_lyrics_view.dart';
import 'package:fushi/src/media/music/lyrics/karaoke/karaoke_stage_plan.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_clock.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/analysis/music_audio_analysis_service.dart'
    show
        MusicAudioAnalysisService,
        MusicAudioAnalysisSnapshot,
        MusicAudioAnalysisTarget;
import 'package:fushi/src/media/music/analysis/music_audio_analysis_target.dart';
import 'package:fushi/src/models/app_model.dart'
    show AppModel, dictionaryLookupProvider, musicHostProvider;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/music/music_play_mode_face.dart';
import 'package:fushi/src/utils/components/fushi_apple_glyph_button.dart';
import 'package:fushi/src/pages/implementations/music/music_lyric_visualizer_view.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_controller.dart';
import 'package:fushi/src/pages/implementations/ai_settings_route.dart'
    show pushAiSettingsPage;
import 'package:fushi/src/media/import/real_path_directory_picker.dart'
    show pickSystemFilePath;
import 'package:fushi/src/media/privacy/music_track_privacy.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_learning.dart';
import 'package:fushi/src/media/music/lyrics/lyrics_candidate_scoring.dart'
    show LyricsScript;
import 'package:fushi/src/media/music/lyrics/music_lyrics_auto_sync.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_live.dart'
    show musicLyricsTrackRefOf;
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_studio_page.dart';
import 'package:fushi_engine/media/music/lyrics/music_lyrics_sources.dart'
    show MusicLyricsSource, kLyricFileExtensions, pickCdgCompanion;
import 'package:fushi/src/media/music/music_clip_source.dart';
import 'package:fushi/src/media/music/music_mining_origin.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/floating_ball/floating_ball_config.dart'
    show FloatingBallScope;
import 'package:fushi/src/floating_ball/floating_ball_scene.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_favorites.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugins.dart'
    show isMusicPluginPath, MusicPluginStreamResolver, resolveMusicPluginStream;
import 'package:fushi/src/media/playback_route_marks.dart';
import 'package:fushi/src/media/shared/lyrics_shell/lyrics_shell_layout.dart';
import 'package:fushi/src/mining/immersion_mining_engine.dart'
    show RemoteAudioMaterializer;
import 'package:fushi/src/mining/mining_playback_volume_gain.dart'
    show musicMiningClipGainDb;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/lookup/lookup_match_measure.dart';
import 'package:fushi/src/pages/base_source_page.dart';
import 'package:fushi/src/second_screen/companion/companion_context.dart'
    show companionContexts;
import 'package:fushi/src/second_screen/companion/companion_page_link.dart';
import 'package:fushi/src/second_screen/companion/companion_protocol.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show ReaderHeaderAction;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show AdvancedMineFields, MinePopupResult;
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_cover.dart'
    show musicCoverLocalFile;
import 'package:fushi/src/pages/implementations/music/music_cover.dart';
import 'package:fushi_engine/media/music/music_cover_source.dart'
    show MusicCoverSource;
import 'package:fushi/src/utils/components/shelf_card_widgets.dart'
    show shelfCoverRadius;
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/pages/implementations/music/music_disc_face.dart';
import 'package:fushi/src/pages/implementations/music/music_preview_badge.dart';
import 'package:fushi/src/pages/implementations/music/music_item_links.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_backdrop.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_mv_backdrop.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_pref_backdrop.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_companion.dart';
import 'package:fushi/src/pages/implementations/music/music_playback_panels.dart';
import 'package:fushi/src/pages/implementations/music/music_side_panel.dart';
import 'package:fushi/src/pages/implementations/music/music_shortcuts.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/pages/implementations/music/music_audio_effects_page.dart';
import 'package:fushi/src/pages/implementations/music/music_quality_sheet.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_appearance.dart';
import 'package:fushi/src/pages/implementations/music/music_lyrics_display_sheet.dart';
import 'package:fushi/src/media/music/asr/music_server_asr_audio.dart'
    show musicItemIsTranscribableServerTrack;
import 'package:fushi/src/pages/implementations/music/music_subtitle_actions.dart';
import 'package:fushi/src/pages/implementations/music/music_now_playing_bar.dart'
    show MusicEngineClock, MusicVolumeButton, musicPlayModeButton;
import 'package:fushi/src/pages/implementations/music/music_mv_page.dart'
    show MusicKaraokeTrack, openMusicKaraokePage;
import 'package:fushi/src/utils/adaptive/fushi_page_transitions.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_desktop_title_bar.dart'
    show
        FushiTitleBarColorScope,
        FushiTitleBarDragBandScope,
        FushiWindowDragArea,
        fushiTitleBarColorsOn;
import 'package:fushi/src/utils/components/fushi_m3e_player.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_form_dialog.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiAppleMenuDivider, FushiAppleMenuSectionHeader, FushiMenuAnchor;
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart'
    show FushiSlider;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/tts_channel.dart';
import 'package:fushi/src/media/shared/controller_lookup_steps.dart';
import 'package:fushi/src/second_screen/input/controller_lookup_mode.dart';
import 'package:fushi/src/second_screen/input/controller_lookup_target.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_continue_card_row.dart'
    show coverColorSchemeCache;
import 'package:fushi_engine/srs/srs_lookup_events.dart';
part 'music_lyrics_controller_lookup.part.dart';
part 'music_lyrics_page_apple.part.dart';

/// 播放项旁同名 `.cdg`（CD+G，设计 §9.2）：CUE 曲目不认（一份整轨对应的是整张盘）。
/// 列目录用同步 API（与歌词 sidecar 同一口径；异步 `Directory.list` 在 widget 测试的
/// fake-async 里永远不完成）。
/// [musicCdgCompanionOf] 放后台 isolate 跑（大目录同步列目录会卡开页）。顶层函数：
/// 闭包要是写在 State 方法里，会把整个 State（含 Ticker 等不可发送对象）一起捕获，
/// `Isolate.run` 直接抛「对象不可发送」。插件 / 服务器曲目没有本地目录，不起 isolate。
Future<String?> musicCdgCompanionInBackground(MusicPlayItem item) async {
  if (item.startMs != null || !File(item.path).isAbsolute) return null;
  final String path = item.path;
  try {
    return await runIsolateWithRoots(() => _cdgCompanionOfPath(path));
  } on Object {
    return null;
  }
}

String? _cdgCompanionOfPath(String path) {
  final List<String> siblings;
  try {
    siblings = <String>[
      for (final FileSystemEntity e in File(path).parent.listSync())
        if (e is File) e.path,
    ];
  } on FileSystemException {
    return null;
  }
  return pickCdgCompanion(path, siblings);
}

String? musicCdgCompanionOf(MusicPlayItem item) {
  if (item.startMs != null) return null;
  final List<String> siblings;
  try {
    siblings = <String>[
      for (final FileSystemEntity e in File(item.path).parent.listSync())
        if (e is File) e.path,
    ];
  } on FileSystemException {
    return null;
  }
  return pickCdgCompanion(item.path, siblings);
}

/// 纯函数：查词命中 → 查词起点在行内的下标。拉丁单词字符回退到词首（点 `world` 的
/// `r` 从 `w` 起查，与视频字幕 / 截屏识字同一规则 [latinWordRangeAt]）；其余脚本
/// 起点就是被点字本身。越界夹到 `[0, 行长]`。
int musicLyricsLookupStart(KaraokeLookupHit hit) =>
    musicLyricsLookupStartAt(hit.lineText, hit.charIndexInLine);

/// 纯函数：[musicLyricsLookupStart] 的文本版（行文本 + 行内 UTF-16 下标），手柄查词
/// 模式没有命中矩形时用。
int musicLyricsLookupStartAt(String lineText, int charIndex) {
  final int at = charIndex.clamp(0, lineText.length);
  return latinWordRangeAt(lineText, at)?.start ?? at;
}

/// 纯函数：全屏动画里点中的字 → 歌词行的查词命中。动画里的文字去掉了首尾空白，下标换回
/// [line] 原文（查词的注音、制卡句子都按原文认）。
KaraokeLookupHit musicVisualizerLookupHit(
  LyricVisualizerTextHit hit,
  LyricLine line,
) {
  final int lead = line.text.indexOf(hit.text);
  final String text = lead < 0 ? hit.text : line.text;
  final int at = hit.charIndex + math.max(0, lead);
  int syllable = 0;
  int end = 0;
  for (int i = 0; i < line.syllables.length; i++) {
    syllable = i;
    end += line.syllables[i].text.length;
    if (at < end) break;
  }
  return KaraokeLookupHit(
    lineIndex: hit.timelineIndex,
    syllableIndex: syllable,
    charIndexInLine: at,
    lineText: text,
    globalRect: hit.globalRect,
  );
}

/// 纯函数：查词命中 → 查词起点文本（从 [musicLyricsLookupStart] 到行尾，查词引擎
/// 自己取最长匹配）。[maxGraphemes]（手柄查词模式的选区右端上限，null = 不截）把它
/// 截到最多这么多个字素，至少 1 个。
String musicLyricsLookupTerm(KaraokeLookupHit hit, {int? maxGraphemes}) {
  final String term = hit.lineText.substring(musicLyricsLookupStart(hit));
  if (maxGraphemes == null) return term;
  return term.characters.take(math.max(1, maxGraphemes)).toString();
}

/// 纯函数：副屏接手查词时发过去的查询（行文本 + 行内下标）。不截时原样是整行 +
/// 命中字；截了就是「行首到截断词尾」+ 查词起点（拉丁词中段的光标也已回退到词首，
/// 截短的行里不会越界）。制卡句子另由调用方给整行。
({String text, int charIndex}) musicLyricsCompanionQuery(
  KaraokeLookupHit hit, {
  int? maxGraphemes,
}) {
  if (maxGraphemes == null) {
    return (text: hit.lineText, charIndex: hit.charIndexInLine);
  }
  final int start = musicLyricsLookupStart(hit);
  final String term = musicLyricsLookupTerm(hit, maxGraphemes: maxGraphemes);
  return (
    text: hit.lineText.substring(0, start + term.length),
    charIndex: start,
  );
}

/// 纯函数：手柄查词模式的选区右端上限——行文本从光标处的查词起点
/// （[musicLyricsLookupStartAt]，拉丁词回退到词首，与真正查的串同起点）到行尾的
/// 字素数。
int musicLyricsGraphemesFromCursor(String lineText, int charIndex) => lineText
    .substring(musicLyricsLookupStartAt(lineText, charIndex))
    .characters
    .length;

/// 纯函数：[musicLyricsLookupTerm] 查词串上的源注音区间（坐标系 = 查词串）。
///
/// [syllables] 是命中行的音节（行文本 = 音节文本拼接），只取起点不早于
/// [charIndexInLine]（= [musicLyricsLookupStart]）的音节：被查词起点截断的注音基字丢弃。只用解析器读出的
/// `LyricSyllable.ruby`，不推断读音。
///
/// [termLength]（查词串被手柄右端上限截短时的长度）：越过截断处的注音一并丢弃。
List<FushiRubySpan> musicLyricsRubySpans(
  List<LyricSyllable> syllables,
  int charIndexInLine, {
  int? termLength,
}) {
  final List<FushiRubySpan> spans = <FushiRubySpan>[];
  int offset = 0;
  for (final LyricSyllable s in syllables) {
    final int start = offset;
    offset += s.text.length;
    final String reading = (s.ruby ?? '').trim();
    if (reading.isEmpty || s.text.isEmpty || start < charIndexInLine) continue;
    if (termLength != null && offset - charIndexInLine > termLength) break;
    spans.add(
      FushiRubySpan(
        start: start - charIndexInLine,
        end: offset - charIndexInLine,
        reading: reading,
      ),
    );
  }
  return spans;
}

/// 全行歌词制卡：时间窗去掉了两端空白，先核对音节与正文，再平移原文注音。
List<FushiRubySpan> musicLyricSentenceRubySpans(
  List<LyricSyllable> syllables,
  String sentence,
) {
  final String source = syllables.map((LyricSyllable s) => s.text).join();
  if (source.trim() != sentence || sentence.isEmpty) {
    return const <FushiRubySpan>[];
  }
  return musicLyricsRubySpans(
    syllables,
    source.length - source.trimLeft().length,
    termLength: sentence.length,
  );
}

/// 截一段音频（制卡句子音频）。生产 = ffmpeg（[TtsChannel.extractAudioSegment]）；widget
/// 测试换成不起子进程的替身。失败返回 null，原因经 [onFailure] 带出。
///
/// [inputPath] 已经是 [resolveMusicClipSource] 解析过的可读源（本机路径或插件流 URL），
/// [httpHeaders] 是流的请求头（本机文件为空）。
typedef MusicLyricsClipExtractor =
    Future<String?> Function({
      required String inputPath,
      required Map<String, String> httpHeaders,
      required int startMs,
      required int endMs,
      required String outputPath,
      required int audioChannels,
      required String audioBitrate,
      required double? gainDb,
      required void Function(String summary) onFailure,
    });

Future<String?> _ffmpegClip({
  required String inputPath,
  required Map<String, String> httpHeaders,
  required int startMs,
  required int endMs,
  required String outputPath,
  required int audioChannels,
  required String audioBitrate,
  required double? gainDb,
  required void Function(String summary) onFailure,
}) => TtsChannel.instance.extractAudioSegment(
  inputPath: inputPath,
  startMs: startMs,
  endMs: endMs,
  outputPath: outputPath,
  audioChannels: audioChannels,
  audioBitrate: audioBitrate,
  onFailure: onFailure,
  httpHeaders: httpHeaders,
  gainDb: gainDb,
);

@visibleForTesting
MusicLyricsClipExtractor musicLyricsClipExtractor = _ffmpegClip;

/// 制卡截音频时插件曲目的取流（null = 全局装配点 [resolveMusicPluginStream]）；
/// widget 测试注入替身。
@visibleForTesting
MusicPluginStreamResolver? musicLyricsClipPluginResolver;

/// 制卡截音频前远端流的物化（null = [materializeMusicClipSource] 的缺省 range 分片下载）；
/// widget 测试注入替身。
@visibleForTesting
RemoteAudioMaterializer? musicLyricsClipMaterializer;

/// 一次「高级制卡」对话框会话的音乐侧状态：打开时的曲目与播放位置 / 播放态、试听前
/// 撤下的 A-B 循环（循环覆盖的行）、是否试听过（挪过播放头）。
typedef _MusicAdvancedMiningSession = ({
  String trackUid,
  Duration lookupPosition,
  (int, int)? suspendedLoop,
  bool previewed,
});

/// 一行歌词时间窗 → 制卡草稿用的音频区间（曲目时间；一首歌只有一个时间轴，
/// `audioFileIndex` 恒 0）。零长窗口（没有可用终点）不给区间，只合文本。
AudioPlaybackRange? _musicLineRange(MusicLyricLineWindow w) => w.durationMs > 0
    ? AudioPlaybackRange(audioFileIndex: 0, startMs: w.startMs, endMs: w.endMs)
    : null;

/// 按下「制卡」那一刻的曲目、行窗口与注音；此后换行、换曲、锁定或解锁都不影响这一笔。
typedef _MusicMiningInputs = ({
  MusicPlayItem? item,
  MusicLyricLineWindow? window,
  String? sentence,
  ({int startMs, int endMs})? trackClip,
  LyricTimeline? timeline,
  ({String furigana, String reading}) ruby,
  bool speechLyrics,
  int lookupGeneration,
});

class MusicLyricsPage extends BaseSourcePage {
  const MusicLyricsPage({super.key, this.startWithLyrics = true})
    : super(item: null);

  /// true = 打开就在歌词面（窄屏）；false = 封面面。
  final bool startWithLyrics;

  @override
  BaseSourcePageState<MusicLyricsPage> createState() => _MusicLyricsPageState();
}

// 侧边栏里歌词页自己的几块（队列 / 声音见 music_playback_panels.dart）。
const String _kPanelLyrics = 'lyrics';
const String _kPanelSearch = 'search';
const String _kPanelVisualizer = 'visualizer';
const String _kPanelSettings = 'settings';

/// 歌词页顶栏在两套设计系统下不成对的差异（由 [FushiSkinSwitch] 各给一份）：
/// - [filledWhenSelected]：开着的动作换实心字形（Apple 裸字形口径）；
/// - [colors]：顶栏前景色（null = 顶栏默认）；
/// - [mergedLayouts]：分栏 / 舞台合成一个布局，宽屏也只留分栏 + 唱片。
typedef _LyricsTopBarStyle = ({
  bool filledWhenSelected,
  FushiFloatingToolbarColors? colors,
  bool mergedLayouts,
});

class _MusicLyricsPageState extends BaseSourcePageState<MusicLyricsPage> {
  // 进程级单例，不随 provider 变：initState 里挂监听时读一次，之后（含 dispose）用同一个。
  // initState 里还不能 ref.watch（要读 inherited widget，debug 下开页即断言），所以用 read。
  late final MusicSession _musicSession = ref
      .read(musicHostProvider)
      .musicSession;
  MusicPlayerEngine get _engine => _musicSession.engine;
  MusicLyricsService get _service => appModelNoUpdate.musicHost.musicLyrics;

  late final MusicLyricsClock _clock = MusicLyricsClock(_engine);

  /// MV 背景（有本机 MV 时默认盖在流体背景上）。它的显隐变了要重建：全屏歌词动画据此
  /// 决定共享背景让不让位。
  late final MusicMvBackdropController _mvBackdrop = MusicMvBackdropController(
    engine: _engine,
    clock: _clock,
    database: appModelNoUpdate.database,
    enabled: MusicPreferences(appModelNoUpdate.prefsRepo).musicLyricsMvBackdrop,
  )..addListener(_onMvBackdrop);
  bool _mvBackdropShowing = false;
  bool _cleanMv = false;
  void _exitCleanMv() {
    if (_cleanMv) setState(() => _cleanMv = false);
  }

  void _onMvBackdrop() {
    if (!mounted || _mvBackdrop.showing == _mvBackdropShowing) return;
    setState(() {
      _mvBackdropShowing = _mvBackdrop.showing;
      if (!_mvBackdropShowing) _cleanMv = false;
    });
  }

  late bool _showLyrics = widget.startWithLyrics;

  String? _loadedUid;
  MusicLyricsResolution? _lyricsValue;

  /// 当前这首歌词带了哪些副行（翻译 / 罗马音 / 注音），随 [_lyrics] 同步。歌词显示面板
  /// 订阅它：面板开着时切歌，置灰状态跟着新歌词走（不是打开那一刻的快照）。
  final ValueNotifier<MusicLyricsExtras> _lyricsExtras =
      ValueNotifier<MusicLyricsExtras>(MusicLyricsExtras.none);

  MusicLyricsResolution? get _lyrics => _lyricsValue;

  /// 换歌词的唯一入口：同时刷新 [_lyricsExtras]，不让两份状态各改各的。
  set _lyrics(MusicLyricsResolution? value) {
    _lyricsValue = value;
    _lyricsExtras.value = MusicLyricsExtras.of(value?.timeline);
  }

  /// 音频旁同名 `.cdg`（CD+G 画面，§9.2）；CUE 曲目不认。
  String? _cdgPath;
  bool _loading = false;

  /// [_loadedUid] 那首有没有歌词已有定论：[_load] 跑完且没有查询失败。失败（无网 /
  /// 歌词库出错）不等于没有歌词，AI 主题据此不把它当纯音乐自动生成（BUG-6313）。
  bool _lyricsResolved = false;

  /// 当前曲目的歌词解析（[_load]：sidecar 读文件、后台 isolate 找 `.cdg`）是否已落地。
  /// 测试据此推帧到真 IO 跑完为止，而不是猜一段真实时长（慢机器上猜短了就是伪红）。
  @visibleForTesting
  bool get lyricsLoadSettled {
    final String? uid = _engine.current?.trackUid;
    return uid != null && uid == _loadedUid && !_loading;
  }

  /// 在线搜歌词进行中（LRCLIB + 各歌词插件串行，装了插件可能要几秒）：歌词区显示进度、
  /// 「选择来源 / 搜索在线歌词」置灰，防止用户以为没反应重复触发叠出多个候选框。
  bool _searchingOnline = false;
  Object? _error;

  /// 整首偏移（正 = 歌词提前）。歌词显示快捷面板经 [MusicLyricsOffsetControl] 订阅同一个
  /// 值，面板开着时调偏移 / 换歌都跟着变。
  final ValueNotifier<int> _offset = ValueNotifier<int>(0);
  int get _offsetMs => _offset.value;
  set _offsetMs(int value) => _offset.value = value;

  /// 「查词时暂停」的记账：音乐会话唯一的那份（页内弹窗、副屏查词页、对话框各是一个
  /// 持有者，与系统音频打断、桌面歌词查词同在一份里）。
  PlaybackHoldSet get _lookupHolds => _musicSession.holds;

  /// 本页可能按着的来源：离页时只销账、不续播。
  static const List<PlaybackHoldReason> _pageHoldReasons = <PlaybackHoldReason>[
    PlaybackHoldReason.lookup,
    PlaybackHoldReason.companionLookup,
    PlaybackHoldReason.dialog,
  ];

  /// 最近一次查词所在的行（制卡的句子 / 音频片段取它）。
  int? _lookupLine;

  /// 最近一次查词在 [_lookupLine] 行内的字符位置（高级制卡句子分区高亮查到的词）。
  int? _lookupCharIndex;

  /// 「高级制卡」选的前后文行（反馈 l8XrV_IfXH）：与阅读器 / 视频同一套草稿模型，
  /// 每句的音频区间是该行自己的曲目时间窗（`audioFileIndex` 恒 0：一首歌一个时间轴）。
  /// 换词查询 / 换曲 / 查词浮层栈全关 / 制卡成功时清空。
  final MiningSentenceDraft _miningDraft = MiningSentenceDraft();

  /// 高级制卡对话框里的句子音频试听（只播写进卡片的那一段）。
  late final MusicRangePreview _rangePreview = MusicRangePreview(_engine);

  /// 当前这次高级制卡对话框（关窗时据此停试听、放回循环与播放头，与视频车道同一语义：
  /// 用户回到查词时那一刻）；没开对话框为 null。
  _MusicAdvancedMiningSession? _advancedMiningSession;

  /// AB 循环覆盖的行（含）；没开为 null。
  (int, int)? _loopLines;

  // 封面取色（与有声书歌词播放器、封面卡同一份 [coverColorSchemeCache]）：MD3 下
  // 整页按钮 / 进度条 / 高亮换成封面的颜色，不再是应用主题色。取色是异步的，取到
  // 前先用应用主题。
  ImageProvider? _schemeSource;
  Brightness? _schemeBrightness;
  int _schemeRequest = 0;
  ColorScheme? _coverScheme;
  ThemeData? _themedBase;
  ColorScheme? _themedScheme;
  ThemeData? _themed;

  /// 封面主题之下的一个节点：页内弹出的对话框 / 浮窗用它的 context 打开，
  /// [showDialog] 会把这里的主题捕获进弹窗路由。
  final GlobalKey _themedKey = GlobalKey();

  BuildContext get _themedContext => _themedKey.currentContext ?? context;

  /// build 里调：封面或明暗变了才重新取色。
  void _resolveCoverScheme(
    String? coverPath,
    String? embeddedFromPath,
    Brightness brightness,
  ) {
    final ImageProvider? cover = musicLyricsBackdropCoverProvider(
      coverPath,
      embeddedFromPath: embeddedFromPath,
    );
    // ImageProvider 按值比较（FileImage 比路径），同一封面不重取。
    if (cover == _schemeSource && brightness == _schemeBrightness) return;
    _schemeSource = cover;
    _schemeBrightness = brightness;
    final int request = ++_schemeRequest;
    if (cover == null) {
      _coverScheme = null;
      return;
    }
    // 没有可用像素（透明占位）/ 解码失败得到 null：退回应用主题配色。
    coverColorSchemeCache.resolve(cover, brightness).then((
      ColorScheme? scheme,
    ) {
      if (!mounted || request != _schemeRequest) return;
      setState(() => _coverScheme = scheme);
    });
  }

  /// [rethemeFushiWithScheme] 按 (base, scheme) 缓存，整页重建不重算组件主题。
  ThemeData _themeFor(ThemeData base, ColorScheme scheme) {
    final ThemeData? cached = _themed;
    if (cached != null &&
        identical(base, _themedBase) &&
        identical(scheme, _themedScheme)) {
      return cached;
    }
    _themedBase = base;
    _themedScheme = scheme;
    return _themed = rethemeFushiWithScheme(base, scheme);
  }

  /// 纯文本歌词自动对时进行中（对齐在后台 isolate，长歌要一两秒）：入口置灰防重复点。
  bool _autoSyncing = false;

  @override
  void initState() {
    super.initState();
    listenTo(_engine, _onEngine);
    listenTo(_musicSession, _onSessionCover);
    // 生成字幕写进当前这首（任务常在页面打开期间或之后才结束）、或控制通道换了它的歌词
    // 来源：重新解析显示它。原来的循环行号对不上了（同 [_afterSourceChanged]）。
    ownSubscription(
      _service.generatedUpdates.listen((String uid) {
        final MusicPlayItem? item = _engine.current;
        if (!mounted || item == null || uid != item.trackUid) return;
        if (_loopLines != null) unawaited(_engine.setAbLoop(null));
        unawaited(_load(item));
      }),
    );
    // 等转录的歌词自动对时跑完（[MusicLyricsService.autoSyncResults]）：提示结果。
    ownSubscription(
      _service.autoSyncResults.listen(
        (MusicLyricsAutoSyncEvent e) => _showAutoSyncOutcome(e.outcome),
      ),
    );
    _companion.startSnapshots(_companionSnapshot);
    ControllerLookupMode.instance.attach(_controllerLookupTarget);
    schedulePostFrame((_) => _onEngine());
  }

  /// Controller lookup mode (S6, hold L1 / Select): cursor drawn by the
  /// lyrics view, adapter in `music_lyrics_controller_lookup.part.dart`.
  final KaraokeLyricsCursor _lookupCursor = KaraokeLyricsCursor();
  late final _MusicControllerLookupTarget _controllerLookupTarget =
      _MusicControllerLookupTarget(this, prefs: appModelNoUpdate.prefsRepo);

  /// 把本页路由登记成「播放页」：底下的浏览页据此让网页别跟着播（BUG-4084）。
  final PlaybackRouteMark _playbackRouteMark = PlaybackRouteMark();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _playbackRouteMark.attach(ModalRoute.of(context));
    _companionRoute = ModalRoute.of(context);
    _claimCompanion(force: true);
  }

  @override
  void dispose() {
    _controllerLookupTarget._detached = true;
    ControllerLookupMode.instance.detach(_controllerLookupTarget);
    _lookupCursor.dispose();
    _rangePreview.dispose();
    _companion.dispose();
    _lyricsExtras.dispose();
    _offset.dispose();
    _playbackRouteMark.dispose();
    for (final PlaybackHoldReason reason in _pageHoldReasons) {
      if (_lookupHolds.holds(reason)) {
        _lookupHolds.release(reason, resume: false);
      }
    }
    _releaseAnalysis();
    _aiTheme.dispose();
    _mvBackdrop
      ..removeListener(_onMvBackdrop)
      ..dispose();
    _clock.dispose();
    super.dispose();
  }

  /// 上次整页重建时引擎的「形状」：曲目 / 播放态 / 时长 / 循环。位置变化不在
  /// 里面——进度条、单行歌词各自听引擎，整页不跟着每个位置事件重建（之前每次
  /// 位置通知都整页 setState，连带左栏材质封面、顶栏测宽、所有歌词行 widget 一起
  /// 重建，是歌词页卡顿的一半）。
  Object? _engineShape;

  void _onEngine() {
    if (!mounted) return;
    final MusicPlayItem? item = _engine.current;
    if (item != null && item.trackUid != _loadedUid) {
      unawaited(_load(item));
    }
    // 引擎换曲 / 关循环后，页上的循环行跟着清。
    if (_loopLines != null && _engine.abLoop == null) _loopLines = null;
    final Object shape = (
      item?.trackUid,
      item?.coverPath,
      item?.embeddedCoverPath,
      _engine.isPlaying,
      _engine.duration,
      _engine.abLoop,
      _loopLines,
      _engine.repeatMode,
      _engine.shuffled,
    );
    if (shape == _engineShape) return;
    _engineShape = shape;
    setState(() {});
    _claimCompanion();
    _companion.publishNow();
  }

  // ── 副屏（双屏掌机）伴侣：本页在顶时认领 music 上下文 ─────────────────────

  final CompanionPageLink _companion = CompanionPageLink();
  Route<Object?>? _companionRoute;
  String? _companionTrack;

  /// 认领 / 换曲后更新标题（同一首不重复认领）。
  void _claimCompanion({bool force = false}) {
    final MusicPlayItem? item = _engine.current;
    if (!force && item?.trackUid == _companionTrack) return;
    _companionTrack = item?.trackUid;
    _companion.claim(
      CompanionContext(CompanionContextKind.music, title: item?.title),
      route: _companionRoute,
      onCommand: _onCompanionCommand,
      onLookupCounted: recordCompanionLookup,
      onLookupOpened: () => _pauseForLookup(PlaybackHoldReason.companionLookup),
      onLookupClosed: _companionLookupClosed,
    );
  }

  /// 伴屏的封面：内嵌封面已落成文件、NSFW 已遮挡（与锁屏卡、小组件同一入口）。
  String? get _companionCover {
    final MusicPlayItem? item = _engine.current;
    return item == null ? null : _musicSession.surfaceCover(item);
  }

  String? _companionCoverShown;

  /// 封面提取好 / 遮挡判定变了：引擎没有变化，由会话通知。
  void _onSessionCover() {
    if (!mounted) return;
    final String? cover = _companionCover;
    if (cover == _companionCoverShown) return;
    _companionCoverShown = cover;
    _companion.publishNow();
  }

  Map<String, Object?>? _companionSnapshot() => buildMusicCompanionSnapshot(
    item: _engine.current,
    cover: _companionCover,
    playing: _engine.isPlaying,
    positionMs: _engine.position.inMilliseconds,
    durationMs: _engine.duration?.inMilliseconds ?? _engine.current?.durationMs,
    canPrevious: _engine.canSkipPrevious,
    canSeek: _engine.canSeek,
    timeline: _timeline,
    lyricsLoading: _loading,
    userSource: _lyrics?.timeline.isUserEdited ?? false,
  );

  void _onCompanionCommand(String action, Map<String, Object?> args) {
    if (!mounted) return;
    unawaited(
      handleMusicCompanionCommand(
        action,
        args,
        MusicCompanionTarget(
          togglePlayPause: _togglePlayPause,
          skipPrevious: _engine.skipPrevious,
          skipNext: _engine.skipNext,
          seek: _engine.seek,
          timeline: () => _timeline,
          trackDurationMs: () => _engine.duration?.inMilliseconds,
          nudgeOffset: (int direction) =>
              _nudgeOffset(direction * kMusicLyricsOffsetStepMs),
          chooseSource: _chooseSource,
          resetSource: _resetSource,
        ),
      ).then((_) => _companion.publishNow()),
    );
  }

  MusicLyricsLayout get _layout => MusicLyricsLayout.fromPref(
    MusicPreferences(appModelNoUpdate.prefsRepo).musicLyricsLayout,
  );

  void _setLayout(MusicLyricsLayout layout) {
    if (layout == _layout) return;
    unawaited(
      MusicPreferences(
        appModel.prefsRepo,
      ).setMusicLyricsLayout(layout.prefValue),
    );
    setState(() {});
  }

  // ── 全屏歌词动画（folia-major 式样式；群唱可点字查词） ─────────────────

  /// 正在全屏歌词动画里。不落库：每次进歌词页回到原布局。
  bool _visualizerOn = false;

  /// 每首的 AI 主题（读缓存 / 生成 / 撤销），全屏动画的设置面板里有入口。
  late final LyricVisualizerAiThemeController _aiTheme =
      LyricVisualizerAiThemeController.forPrefs(
        appModelNoUpdate.prefsRepo,
        database: () => appModelNoUpdate.database,
        openAiSettings: pushAiSettingsPage,
      );

  /// 本首实际用的样式：开了「每首随机」时按曲目种子挑。
  LyricVisualizerMode _visualizerModeFor(MusicPlayItem? item) {
    final MusicPreferences musicPrefs = MusicPreferences(appModel.prefsRepo);
    if (musicPrefs.musicVisualizerRandom && item != null) {
      return lyricVisualizerRandomModeFor(item.trackUid);
    }
    return LyricVisualizerMode.fromPref(musicPrefs.musicVisualizerMode);
  }

  /// 工具栏「歌词动画」：进全屏，并打开设置面板的样式页（背后就是正在动的画面）。
  Future<void> _openVisualizer() async {
    _showVisualizer();
    await _openPanel(_kPanelVisualizer);
  }

  void _showVisualizer() {
    if (!_visualizerOn) setState(() => _visualizerOn = true);
  }

  /// 打开播放界面的侧边栏，落在 [id] 那块（歌词 / 搜索 / 歌词动画 / 队列 / 声音 / 设置）；
  /// 开着时点旁边那排图标原地切换。本页所有面板都从这里开，不另弹浮卡 / 对话框 / 菜单。
  Future<void> _openPanel(String id, {MusicSoundTab? soundTab}) async {
    await showMusicSidePanel(
      context: _themedContext,
      panels: _sidePanels(soundTab),
      initial: id,
      // 动画面板要看得见背后正在变的画面。
      startHalf: id == _kPanelVisualizer,
    );
    // 功能图标的高亮 / 预设名跟着面板里的改动刷新。
    if (mounted) setState(() {});
  }

  List<MusicSidePanel> _sidePanels(MusicSoundTab? soundTab) {
    final PreferencesRepository prefs = appModel.prefsRepo;
    final LyricTimeline? timeline = _lyrics?.timeline;
    return <MusicSidePanel>[
      MusicSidePanel(
        id: _kPanelLyrics,
        icon: FushiIcons.subtitles,
        label: t.music_lyrics_title,
        builder: (BuildContext _) => MusicPanelSheet.single(
          title: t.music_lyrics_title,
          subtitle: _engine.current?.title,
          builder: (BuildContext _) => MusicLyricsSourceBody(
            changes: Listenable.merge(<Listenable>[_engine, _lyricsExtras]),
            options: _sourceActionOptions,
            onRun: (int action) => unawaited(_runSourceAction(action)),
          ),
        ),
      ),
      if (timeline != null && timeline.lines.isNotEmpty && timeline.isSynced)
        MusicSidePanel(
          id: _kPanelSearch,
          icon: FushiIcons.search,
          label: t.music_lyrics_search_in_track,
          builder: (BuildContext _) => MusicPanelSheet.single(
            title: t.music_lyrics_search_in_track,
            subtitle: _engine.current?.title,
            // 面板开着时可能切了歌：搜的永远是切到这块时正在显示的歌词。
            builder: (BuildContext _) => MusicLyricsSearchSheet(
              timeline: _lyrics?.timeline ?? timeline,
              onJump: (int ms) =>
                  _engine.seek(Duration(milliseconds: ms < 0 ? 0 : ms)),
            ),
          ),
        ),
      MusicSidePanel(
        id: _kPanelVisualizer,
        icon: FushiIcons.animation,
        label: t.music_visualizer_open,
        // 切到这块就进动画：样式要对着画面挑。
        onShown: _showVisualizer,
        builder: (BuildContext _) => MusicVisualizerPanel(
          subtitle: _engine.current?.title,
          aiTheme: _aiTheme,
          style: MusicVisualizerStyleBinding(
            // 换歌（随机时换样式）与改偏好。
            changes: Listenable.merge(<Listenable>[_engine, prefs]),
            mode: () => _visualizerModeFor(_engine.current),
            random: () => MusicPreferences(prefs).musicVisualizerRandom,
            setMode: (LyricVisualizerMode mode) =>
                MusicPreferences(prefs).setMusicVisualizerMode(mode.prefValue),
            setRandom: MusicPreferences(prefs).setMusicVisualizerRandom,
          ),
        ),
      ),
      ...musicPlaybackPanels(
        host: appModelNoUpdate.musicHost,
        prefs: prefs,
        soundTab: soundTab,
      ),
      MusicSidePanel(
        id: _kPanelSettings,
        icon: FushiIcons.settings,
        label: t.settings,
        builder: (BuildContext _) => MusicPlayerSettingsPanel(
          settingsRef: ref,
          subtitle: _engine.current?.title,
          extras: _lyricsExtras,
          hasLyrics: _lyrics?.timeline.lines.isNotEmpty ?? false,
          offset: (_lyrics?.timeline.isSynced ?? false)
              ? MusicLyricsOffsetControl(
                  offsetMs: _offset,
                  nudge: _nudgeOffset,
                  autoSync: musicLyricsCanAutoSync(_lyrics?.timeline)
                      ? () => unawaited(_autoSyncLyrics())
                      : null,
                )
              : null,
        ),
      ),
    ];
  }

  /// 动画里点中的字 → 与歌词行点字同一条查词链路。
  Future<void> _onVisualizerLookup(LyricVisualizerTextHit hit) async {
    final LyricTimeline? timeline = _timeline;
    if (timeline == null || hit.timelineIndex >= timeline.lines.length) return;
    final KaraokeLookupHit at = musicVisualizerLookupHit(
      hit,
      timeline.lines[hit.timelineIndex],
    );
    _visualizerLookup.markLookup(null);
    final int matched = await _onLookup(at);
    if (!mounted || matched <= 0 || !dictionaryPopupShown) return;
    // 查词起点换回气泡文字的下标（气泡文字去掉了行首空白）。
    final int start =
        musicLyricsLookupStart(at) - (at.charIndexInLine - hit.charIndex);
    _visualizerLookup.markLookup(
      LyricVisualizerTextMark(
        timelineIndex: hit.timelineIndex,
        start: start,
        end:
            start +
            musicLyricsLookupTerm(at).characters.take(matched).string.length,
      ),
    );
  }

  final LyricVisualizerLookupLink _visualizerLookup =
      LyricVisualizerLookupLink();

  /// 页内有层可退时的返回（Esc / 系统返回 / 动画里的退出）：查词弹窗先逐层关，再退出
  /// 纯净 MV / 歌词动画。
  void _backOut() {
    if (dictionaryPopupShown) {
      dismissTopPopup();
    } else if (_cleanMv) {
      _exitCleanMv();
    } else {
      _exitVisualizer();
    }
  }

  void _exitVisualizer() {
    if (_visualizerOn) setState(() => _visualizerOn = false);
    _releaseAnalysis();
  }

  /// 本首的整首音频分析（只在全屏歌词动画开着时要；样式经 `context.audio` 读）。
  ValueListenable<MusicAudioAnalysisSnapshot>? _analysis;
  MusicAudioAnalysisTarget? _analysisTarget;

  /// 换到 [item] 这首的分析：同一首不重复请求；顺带预取队列里下一首，别的排队任务取消。
  ValueListenable<MusicAudioAnalysisSnapshot>? _analysisFor(
    MusicPlayItem? item,
  ) {
    final MusicAudioAnalysisTarget? target = musicAudioAnalysisTargetOf(item);
    if (target == _analysisTarget) return _analysis;
    final MusicAudioAnalysisService service =
        MusicAudioAnalysisService.instance;
    _analysisTarget = target;
    if (target == null) {
      _analysis = null;
      service.retainOnly(this, const <MusicAudioAnalysisTarget>{});
      return null;
    }
    _analysis = service.analyze(target, owner: this);
    final List<MusicPlayItem> queue = _engine.queue;
    final int next = _engine.index + 1;
    final MusicAudioAnalysisTarget? ahead = next >= 0 && next < queue.length
        ? musicAudioAnalysisTargetOf(queue[next])
        : null;
    service.retainOnly(this, <MusicAudioAnalysisTarget>{
      target,
      if (ahead != null) ahead,
    });
    if (ahead != null) {
      service.prefetch(<MusicAudioAnalysisTarget>[ahead], owner: this);
    }
    return _analysis;
  }

  /// 退出全屏动画 / 离开页面：不再要分析，排队和正在跑的都取消（已落盘的结果留着）。
  void _releaseAnalysis() {
    if (_analysisTarget == null) return;
    _analysisTarget = null;
    _analysis = null;
    MusicAudioAnalysisService.instance.retainOnly(
      this,
      const <MusicAudioAnalysisTarget>{},
    );
  }

  Widget _buildVisualizer(BuildContext context, MusicPlayItem? item) {
    final PreferencesRepository prefs = appModel.prefsRepo;
    final ValueListenable<MusicAudioAnalysisSnapshot>? analysis = _analysisFor(
      item,
    );
    if (analysis == null) return _visualizerView(item, prefs, null);
    return ValueListenableBuilder<MusicAudioAnalysisSnapshot>(
      valueListenable: analysis,
      builder: (BuildContext context, MusicAudioAnalysisSnapshot s, _) =>
          _visualizerView(item, prefs, s.audio),
    );
  }

  Widget _visualizerView(
    MusicPlayItem? item,
    PreferencesRepository prefs,
    LyricVisualizerAudio? audio,
  ) {
    final MusicPreferences musicPrefs = MusicPreferences(prefs);
    return MusicLyricVisualizerView(
      key: const ValueKey<String>('music_visualizer'),
      audio: audio,
      aiTheme: _aiTheme,
      lyricsResolved: _lyricsResolved && item?.trackUid == _loadedUid,
      mode: _visualizerModeFor(item),
      timeline: _lyrics?.timeline,
      clock: _clock,
      offsetMs: _offsetMs,
      playing: _engine.isPlaying,
      trackUid: item?.trackUid ?? '',
      trackPath: item?.path,
      albumUid: item?.albumUid,
      tunings: musicPrefs.musicVisualizerTunings,
      fontScale: musicPrefs.musicVisualizerFontScale,
      intensity: LyricVisualizerIntensity.fromPref(
        musicPrefs.musicVisualizerIntensity,
      ),
      backgroundId: musicPrefs.musicVisualizerBackground,
      mvBackdrop: _mvBackdrop.showing,
      subtitle: LyricVisualizerSubtitleSettings(
        content: LyricVisualizerSubtitleContent.fromPref(
          musicPrefs.musicVisualizerSubtitleContent,
        ),
        hideTranslation: musicPrefs.musicVisualizerSubtitleHide,
        fontScale: musicPrefs.musicVisualizerSubtitleFontScale,
        font: LyricVisualizerSubtitleFont.fromPref(
          musicPrefs.musicVisualizerSubtitleFont,
        ),
      ),
      cover: item?.coverSource,
      title: item?.title,
      artist: item?.artist,
      album: item?.album,
      onExit: _backOut,
      onLookup: (LyricVisualizerTextHit hit) =>
          unawaited(_onVisualizerLookup(hit)),
      lookupLink: _visualizerLookup,
      onOpenSettings: () => unawaited(_openPanel(_kPanelVisualizer)),
      onSeek: (int ms) => unawaited(_engine.seek(Duration(milliseconds: ms))),
    );
  }

  Future<void> _load(MusicPlayItem item) async {
    _loadedUid = item.trackUid;
    setState(() {
      _loading = true;
      _lyricsResolved = false;
      _error = null;
      _lyrics = null;
      _lyricsAutoSynced = false;
      _cdgPath = null;
      _lookupLine = null;
      _lookupCharIndex = null;
      _loopLines = null;
    });
    // 换曲：上一首选的（锁定的也一样）前后文行属于旧时间轴。
    _miningDraft.reset();
    // 换曲：旧歌词上的手柄查词光标作废（模式仍开着时下一次输入落到新歌词的当前行）。
    _lookupCursor.clear();
    MusicLyricsResolution? r;
    Object? error;
    try {
      r = await _service.resolve(musicLyricsTrackRefOf(item));
    } on Object catch (e) {
      // 在线查询失败（无网 / LRCLIB 5xx）：显示「在线歌词查询失败」，不当成「没有歌词」。
      error = e;
    }
    if (!mounted || _loadedUid != item.trackUid) return;
    // 生效的是不是自动对时存下的（字幕工作台据此给逐行微调）：与时间轴同一次载入，
    // 换曲 / 换来源 / 对时 / 微调后都跟着这份时间轴走，不另存一份会过期的标记。
    final bool autoSynced =
        r?.source == MusicLyricsSource.user &&
        await _service.hasAutoSynced(item.trackUid);
    if (!mounted || _loadedUid != item.trackUid) return;
    // 同目录列一遍找 .cdg：大目录同步 listSync 会卡开页，放后台。
    final String? cdg = await musicCdgCompanionInBackground(item);
    if (!mounted || _loadedUid != item.trackUid) return;
    setState(() {
      _loading = false;
      _lyricsResolved = error == null;
      _lyrics = r;
      _lyricsAutoSynced = autoSynced;
      _cdgPath = cdg;
      _error = error;
      _offsetMs = r?.timeline.offsetMs ?? 0;
    });
    _companion.publishNow();
  }

  /// 当前生效的时间轴（带界面上实时调的偏移）。
  LyricTimeline? get _timeline =>
      _lyrics?.timeline.copyWith(offsetMs: _offsetMs);

  void _nudgeOffset(int deltaMs) {
    final MusicLyricsResolution? r = _lyrics;
    if (r == null) return;
    setState(() => _offsetMs += deltaMs);
    // 每次点按直接落库（单行 UPDATE，远比一帧便宜），不做防抖。
    unawaited(
      _service
          .setOffset(_loadedUid!, r.source, _offsetMs)
          .then((_) => appModel.musicHost.musicLyricsLive.reload()),
    );
    // 循环区间跟着偏移走（循环点是曲目时间，偏移改的是歌词 ↔ 曲目的对应）。
    final (int, int)? loop = _loopLines;
    if (loop != null) unawaited(_applyLoop(loop.$1, loop.$2));
  }

  /// 查 [hit] 处的词：点按 / 长按与手柄查词模式（[_MusicControllerLookupTarget]）
  /// 同一条链路。[maxGraphemes] = 手柄模式的选区右端上限（null = 不截，交给词典
  /// 最长匹配），只截查询串。返回命中高亮长度（字素数）；查不到、被后一次查词取代、
  /// 或副屏接手而 [measureMatch] 为 false 时 = 0。[measureMatch]：副屏接手时也在
  /// 本机按同一查询量一次命中长度（同查词缓存，手柄右端微调要用）。
  Future<int> _onLookup(
    KaraokeLookupHit hit, {
    int? maxGraphemes,
    bool measureMatch = false,
  }) async {
    _lookupLine = hit.lineIndex;
    final int lookupStart = musicLyricsLookupStart(hit);
    _lookupCharIndex = lookupStart;
    // 换词查询：上下文从零开始，不带上一个词选的前后文（与阅读器 / 视频同语义）。
    _miningDraft.clear();
    appModel.musicHost.musicStudy.noteLearningAction();
    final String term = musicLyricsLookupTerm(hit, maxGraphemes: maxGraphemes);
    final LyricTimeline? timeline = _timeline;
    final LyricLine? line =
        timeline != null &&
            hit.lineIndex >= 0 &&
            hit.lineIndex < timeline.lines.length
        ? timeline.lines[hit.lineIndex]
        : null;
    final List<FushiRubySpan> rubySpans =
        line != null && line.text == hit.lineText
        ? musicLyricsRubySpans(
            line.syllables,
            lookupStart,
            termLength: term.length,
          )
        : const <FushiRubySpan>[];
    // 副屏在用：查词结果显示在副屏「查词」页，本页不弹窗；否则照常弹窗（未启用副屏
    // 时这里只是一次同步判断，不多等一拍）。「查词时暂停」两边同一入口：副屏接手查词
    // 时由副屏注册表调 [_pauseForLookup]，副屏关查词时 [_companionLookupClosed] 续播。
    if (companionContexts.routesLookups) {
      final ({String text, int charIndex}) query = musicLyricsCompanionQuery(
        hit,
        maxGraphemes: maxGraphemes,
      );
      if (await routeMusicLyricLookup(
        hit,
        text: query.text,
        charIndex: query.charIndex,
      )) {
        if (!measureMatch || !mounted) return 0;
        return measureLookupMatchGraphemes(
          ref.read(dictionaryLookupProvider),
          term,
          rubySpans: rubySpans,
        );
      }
      if (!mounted) return 0;
    }
    _pauseForLookup(PlaybackHoldReason.lookup);
    // 换词：已开着的页内查词（连同嵌套层）先收回热槽，新词原地复用热槽，不在上面
    // 再叠一层顶层弹窗。不走关栈（[clearDictionaryResult] / [dismissTopPopup]）：那是
    // 「关查词」，会经 [onAllPopupsDismissed] 续播。
    if (dictionaryPopupShown) prunePopupStack(0);
    final int highlight = await searchDictionaryResult(
      searchTerm: term,
      rubySpans: rubySpans,
      selectionRect: hit.globalRect,
    );
    return lookupMatchedGraphemes(term, highlight);
  }

  /// 「查词时暂停」（页内弹窗与副屏查词页同一入口，含副屏歌词上点的词）：设置开着
  /// 且正在播才暂停并欠一次续播，查词全部关掉时据此续播。重复调用无副作用。
  void _pauseForLookup(PlaybackHoldReason reason) {
    if (!mounted) return;
    _lookupHolds.acquire(
      reason,
      pause: MusicPreferences(appModel.prefsRepo).musicLyricsLookupPause,
    );
  }

  /// 整条查词浮层栈关闭 = 一次查词会话结束，点空白清整栈、逐层关到最后一层、滑动关闭
  /// 都汇到这里：放手查词暂停；丢掉没用上的前后文选择（制卡成功已清过，这里兜住「选了
  /// 前后文但没制卡就关掉」）。
  @override
  void onAllPopupsDismissed() {
    _miningDraft.clear();
    // 副屏查词页上为本页打开的查词还开着时暂停归它，关它时再续播。
    _lookupHolds.release(PlaybackHoldReason.lookup);
    _visualizerLookup.markLookup(null);
    super.onAllPopupsDismissed();
  }

  /// 副屏查词关闭（[resume]：用户关的）或随副屏消失（false：只销账、保持暂停）。
  /// 页内弹窗还开着时暂停归弹窗。
  void _companionLookupClosed({required bool resume}) {
    if (!mounted) return;
    _lookupHolds.release(PlaybackHoldReason.companionLookup, resume: resume);
  }

  /// 制卡后「关闭弹窗、不续播」（拍板台 8ldy3d8XFA）：销掉欠的续播，随后的
  /// [onAllPopupsDismissed] 就不续播。
  @override
  void dropLookupPauseMark() => _lookupHolds.surrender();

  // ── 学习闭环：统计归属 / 收藏上下文 / 制卡 ──────────────────────────────

  @override
  String get dictionarySourceType => kStatSourceMusic;

  /// 「制卡后行为」听音乐那一行（拍板台 8ldy3d8XFA）。音乐不在「底部停靠」的细分
  /// 模块里，停靠照旧只听总开关。
  @override
  ModuleId? get lookupHostModule => ModuleId.music;

  @override
  SrsLookupSource get lookupEventSource => SrsLookupSource.other;

  @override
  ({String? bookKey, String? title})? get lookupBookIdentity {
    final MusicPlayItem? item = _engine.current;
    if (item == null) return null;
    return (bookKey: item.trackUid, title: item.title);
  }

  MusicLyricLineWindow? get _lookupWindow {
    final LyricTimeline? t = _timeline;
    final int? line = _lookupLine;
    if (t == null || line == null) return null;
    return musicLyricLineWindow(
      t,
      line,
      trackDurationMs: _engine.duration?.inMilliseconds,
    );
  }

  /// 当前查词行原文（有时间与无时间歌词共用）。
  String? get _lookupLineText {
    final MusicLyricLineWindow? w = _lookupWindow;
    if (w != null) return w.text;
    final LyricTimeline? t = _timeline;
    final int? line = _lookupLine;
    if (t == null || line == null || line < 0 || line >= t.lines.length) {
      return null;
    }
    final String text = t.lines[line].text.trim();
    return text.isEmpty ? null : text;
  }

  /// 当前查词行在歌词时间轴里有没有可加减的相邻行。
  bool get _hasLyricContextNeighbours {
    final LyricTimeline? t = _timeline;
    final int? line = _lookupLine;
    if (t == null || line == null) return false;
    final ({List<int> prev, List<int> next}) around = musicLyricContextLines(
      t,
      line,
      prevCount: 1,
      nextCount: 1,
    );
    return around.prev.isNotEmpty || around.next.isNotEmpty;
  }

  /// 合成后的卡片句子文本（有时间 / 无时间歌词、锁定上下文均适用）。
  String? get _miningSentenceText {
    if (_miningDraft.isLocked) return _miningDraft.composeText('');
    final String? base = _lookupLineText;
    if (base == null || base.isEmpty) return null;
    return _miningDraft.composeText(base);
  }

  /// 收藏词的上下文：查词所在那行；时间锚点沿用收藏句的音乐口径（起点 / 时长毫秒复用
  /// normCharOffset / normCharLength，制卡历史边界上再拆成 position_ms / duration_ms）。
  @override
  FavoriteLookupContext? get favoriteLookupContext {
    final MusicLyricLineWindow? w = _lookupWindow;
    if (w == null || w.text.isEmpty) return super.favoriteLookupContext;
    return FavoriteLookupContext(
      sentence: w.text,
      normCharOffset: w.startMs,
      normCharLength: w.durationMs,
    );
  }

  // ── 高级制卡：前后文行 + 句子音频区间（反馈 l8XrV_IfXH）────────────────────

  /// 查词那一行并上高级制卡选的前后文：句子 = 「上文 → 本行 → 下文」合成，时间窗 =
  /// 各行时间窗合并（首行起 → 末行止，被移除的行不参与）。没选前后文时就是本行。
  /// 对话框的区间显示、试听与 [onMineFromPopup] 写卡都只经这里（试听与写卡同源）。
  MusicLyricLineWindow? get _miningWindow {
    final MusicLyricLineWindow? line = _lookupWindow;
    if (line == null) return null;
    final AudioPlaybackRange? merged = _miningDraft.composeAudioRange(
      _musicLineRange(line),
    );
    return line.withContext(
      text: _miningDraft.composeText(line.text),
      startMs: merged?.startMs,
      endMs: merged?.endMs,
    );
  }

  /// 写进卡片的句子音频区间（曲目时间加 [fileOffsetMs] = 文件时间）：[_miningWindow]
  /// 前后扩留白再加本次起止微调。没有可截的区间（零长）时为 null。
  ({int startMs, int endMs})? _miningClip({
    required int startDeltaMs,
    required int endDeltaMs,
    int fileOffsetMs = 0,
  }) {
    final MusicLyricLineWindow? w = _miningWindow;
    if (w == null || w.durationMs <= 0) return null;
    return w.clipInFile(
      fileOffsetMs: fileOffsetMs,
      trackDurationMs: _engine.current?.durationMs,
      startDeltaMs: startDeltaMs,
      endDeltaMs: endDeltaMs,
    );
  }

  @override
  ValueListenable<bool> get sentenceContextLocked => _miningDraft.locked;

  /// 锁定 / 解锁当前上下文（换曲时连锁一起丢；有时间与无时间歌词均可锁定）。
  Future<void> _setContextLocked(bool locked) async {
    final MusicLyricLineWindow? line = _lookupWindow;
    final LyricTimeline? timeline = _timeline;
    final int? lineIndex = line?.lineIndex ?? _lookupLine;
    final String? text = _lookupLineText;
    if (!locked) {
      _miningDraft.unlock();
    } else if (timeline != null &&
        lineIndex != null &&
        lineIndex >= 0 &&
        lineIndex < timeline.lines.length &&
        text != null &&
        text.isNotEmpty) {
      _miningDraft.lock(
        MiningDraftSentence(
          sentence: text,
          rubySpans: musicLyricSentenceRubySpans(
            timeline.lines[lineIndex].syllables,
            text,
          ),
          audioRange: line == null ? null : _musicLineRange(line),
        ),
      );
    }
  }

  /// 高级制卡「上 N 句 / 下 N 句」：以查词那一行为锚取相邻主行（整体替换），返回上下文
  /// 行数。每行的音频区间是它自己的曲目时间窗，不经文本匹配推断。
  Future<int> _setMiningContext(int prevCount, int nextCount) async {
    final LyricTimeline? t = _timeline;
    final int? line = _lookupLine;
    if (t == null || line == null) {
      _miningDraft.setContext();
      return 0;
    }
    final ({List<int> prev, List<int> next}) around = musicLyricContextLines(
      t,
      line,
      prevCount: prevCount,
      nextCount: nextCount,
    );
    final int? trackDurationMs = _engine.duration?.inMilliseconds;
    MiningDraftSentence entry(int index) {
      final MusicLyricLineWindow? w = musicLyricLineWindow(
        t,
        index,
        trackDurationMs: trackDurationMs,
      );
      final String sentence = w?.text ?? t.lines[index].text.trim();
      return MiningDraftSentence(
        sentence: sentence,
        rubySpans: musicLyricSentenceRubySpans(
          t.lines[index].syllables,
          sentence,
        ),
        audioRange: w == null ? null : _musicLineRange(w),
      );
    }

    _miningDraft.setContext(
      prev: <MiningDraftSentence>[for (final int i in around.prev) entry(i)],
      next: <MiningDraftSentence>[for (final int i in around.next) entry(i)],
    );
    return _miningDraft.length;
  }

  /// 「高级制卡」对话框里本页提供的分区：句子（前后文行，有时间与无时间歌词共用，
  /// 只有单行无邻居且未锁定时不显示）+ 句子音频（仅带时间歌词提供区间显示、起止微调
  /// 与试听）。卡图只有封面，「不要图片」由覆盖项的 omitImage 承载，不给图片分区。
  @override
  Future<AdvancedMiningSections> buildAdvancedMiningSections({
    required String matched,
  }) async {
    final MusicPlayItem? item = _engine.current;
    if (item == null) {
      return AdvancedMiningSections.none;
    }
    final MusicLyricLineWindow? window = _lookupWindow;
    final String? lineText = _lookupLineText;
    final bool showSentence =
        _miningDraft.isLocked || _hasLyricContextNeighbours;
    if (!showSentence && window == null) {
      return AdvancedMiningSections.none;
    }
    if (window != null) {
      _advancedMiningSession = (
        trackUid: item.trackUid,
        lookupPosition: _engine.position,
        suspendedLoop: null,
        previewed: false,
      );
    }
    return AdvancedMiningSections(
      sentence: showSentence
          ? AdvancedMiningSentenceSection(
              fetchPreview: () async => buildSentenceContextPreview(
                draft: _miningDraft,
                current: lineText ?? '',
                currentOffset: _lookupCharIndex,
              ),
              setContext: _setMiningContext,
              draft: _miningDraft,
              editSentence:
                  (SentenceContextSlot slot, int index, String text) async {
                    _miningDraft.editSentence(
                      slot: slot,
                      index: index,
                      text: text,
                    );
                  },
              removeSentence:
                  (SentenceContextSlot slot, int index, bool removed) async {
                    _miningDraft.setSentenceRemoved(
                      slot: slot,
                      index: index,
                      removed: removed,
                    );
                  },
              setLocked: _setContextLocked,
            )
          : null,
      audio: window == null
          ? null
          : AdvancedMiningAudioSection(
              describe: (int startDeltaMs, int endDeltaMs) async {
                final ({int startMs, int endMs})? clip = _miningClip(
                  startDeltaMs: startDeltaMs,
                  endDeltaMs: endDeltaMs,
                );
                if (clip == null || clip.endMs <= clip.startMs) return null;
                return AdvancedMiningAudioWindow(
                  startMs: clip.startMs,
                  endMs: clip.endMs,
                );
              },
              preview: _previewMiningAudio,
              stopPreview: _rangePreview.stop,
              nudgeStepMs: appModel.prefsRepo.advancedMiningAudioNudgeStepMs,
              onNudgeStepChanged: (int ms) => unawaited(
                appModel.prefsRepo.setAdvancedMiningAudioNudgeStepMs(ms),
              ),
            ),
      onClosed: window == null ? null : _closeAdvancedMiningSession,
    );
  }

  /// 试听写进卡片的那一段（曲目时间，与 [_miningClip] 同一个值）。A-B 循环会把播放头
  /// 拽回循环起点：区间越出循环就先撤下，关窗时恢复（[_closeAdvancedMiningSession]）。
  Future<RangePlayback?> _previewMiningAudio(
    int startDeltaMs,
    int endDeltaMs,
  ) async {
    final ({int startMs, int endMs})? clip = _miningClip(
      startDeltaMs: startDeltaMs,
      endDeltaMs: endDeltaMs,
    );
    final _MusicAdvancedMiningSession? session = _advancedMiningSession;
    if (clip == null || session == null || clip.endMs <= clip.startMs) {
      return null;
    }
    final Duration start = Duration(milliseconds: clip.startMs);
    final Duration end = Duration(milliseconds: clip.endMs);
    (int, int)? suspended = session.suspendedLoop;
    final MusicAbLoop? loop = _engine.abLoop;
    if (loop != null && (start < loop.a || end > loop.b)) {
      suspended ??= _loopLines;
      await _engine.setAbLoop(null);
    }
    _advancedMiningSession = (
      trackUid: session.trackUid,
      lookupPosition: session.lookupPosition,
      suspendedLoop: suspended,
      previewed: true,
    );
    // 试听借走了播放头：对话框算一个按住播放的持有者（此刻在播就记一次欠的续播），
    // 关窗时放手。还有别的持有者（查词浮层）按着就不会自己播起来。
    _lookupHolds.acquire(PlaybackHoldReason.dialog, pause: true);
    return _rangePreview.play(start, end);
  }

  /// 对话框关闭（确认或取消）：试听过的，停试听、恢复撤下的 A-B 循环、把播放头放回
  /// 查词时的位置，然后放手（[PlaybackHoldReason.dialog]）：试听前正在播、且没有别的
  /// 持有者按着才接着播（查词暂停的由关查词弹窗统一续播）。
  Future<void> _closeAdvancedMiningSession() async {
    final _MusicAdvancedMiningSession? session = _advancedMiningSession;
    _advancedMiningSession = null;
    if (session == null || !session.previewed) return;
    await _rangePreview.stop();
    if (!mounted || _engine.current?.trackUid != session.trackUid) {
      // 换了曲 / 页面没了：只销账，不替用户播。
      _lookupHolds.release(PlaybackHoldReason.dialog, resume: false);
      return;
    }
    final (int, int)? loop = session.suspendedLoop;
    if (loop != null) await _applyLoop(loop.$1, loop.$2);
    await _engine.seek(session.lookupPosition);
    _lookupHolds.release(PlaybackHoldReason.dialog);
  }

  _MusicMiningInputs _captureMiningInputs(MiningRequestOverrides? overrides) {
    final LyricTimeline? timeline = _timeline;
    final MusicLyricLineWindow? current = _lookupWindow;
    final int? lineIndex = current?.lineIndex ?? _lookupLine;
    final String? lineText = _lookupLineText;
    final bool validLine =
        timeline != null &&
        lineIndex != null &&
        lineIndex >= 0 &&
        lineIndex < timeline.lines.length &&
        lineText != null &&
        lineText.isNotEmpty;
    return (
      item: _engine.current,
      window: _miningWindow,
      sentence: _miningSentenceText,
      trackClip: _miningClip(
        startDeltaMs: overrides?.audioStartDeltaMs ?? 0,
        endDeltaMs: overrides?.audioEndDeltaMs ?? 0,
      ),
      timeline: timeline,
      ruby: validLine
          ? _miningDraft.composeRuby(
              lineText,
              musicLyricSentenceRubySpans(
                timeline.lines[lineIndex].syllables,
                lineText,
              ),
            )
          : _miningDraft.isLocked
          ? _miningDraft.composeRuby('', const <FushiRubySpan>[])
          : (furigana: '', reading: ''),
      // 句子取自本机识别生成的歌词；切歌后 [_lyrics] 就是下一首的了。
      speechLyrics: _lyrics?.source == MusicLyricsSource.asr,
      lookupGeneration: activeLookupGeneration,
    );
  }

  @override
  AdvancedMiningSubmission createMiningHandoff(bool Function() isCurrent) =>
      AdvancedMiningSubmission(isCurrent, capture: _captureMiningInputs);

  /// 查词弹窗点「+」制卡（设计 §12）：句子 = 查词那行，音频片段 = 该行（前后扩 0.5 s），
  /// 卡图 = 封面，出处 = `music` 来源链接（复习时「回到出处」按它播原曲片段）。
  ///
  /// 「高级制卡」（反馈 l8XrV_IfXH）：选了前后文时句子与时间窗换成合并后的
  /// [_miningWindow]；覆盖项（[MiningRequestOverrides]，随 fields 走）里的起止微调加在
  /// 音频片段上，不要音频 / 不要图片各自跳过。卡组与手改字段由后端从同一份 fields 读。
  @override
  Future<MinePopupResult> onMineFromPopup(Map<String, String> fields) =>
      _mineFromPopup(fields);

  /// 点 ✓ 选「覆盖这张」：与新制同一条路（同一份句子 / 音频片段 / 封面 / 出处），只把
  /// 最后一步换成 `updateMinedNote`。BUG-4933：此前落到基类空实现，覆写静默无效。
  @override
  Future<MinePopupResult> onUpdateFromPopup(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) => _mineFromPopup(fields, overwriteNote: note);

  /// [overwriteNote] 非空 = 覆写那张卡：不计入制卡统计 / 历史，也不给「撤销」（撤销 =
  /// 删卡，会把被覆写的旧卡一并删掉）。
  Future<MinePopupResult> _mineFromPopup(
    Map<String, String> fields, {
    AnkiNoteHandle? overwriteNote,
  }) async {
    final MiningRequestOverrides? overrides = MiningRequestOverrides.readFrom(
      fields,
    );
    // 高级制卡用提交那一刻冻结的；一键「+」在第一个 await 之前读齐：排队期间用户可能
    // 已经点了别的行。
    final (
      :item,
      :window,
      sentence: capturedSentence,
      :trackClip,
      :timeline,
      ruby: lineRuby,
      :speechLyrics,
      :lookupGeneration,
    ) = AdvancedMineFields.inputsOf<_MusicMiningInputs>(fields) ??
        _captureMiningInputs(overrides);
    // 与音频片段同在曲目时间上裁，换成相对片段开头的秒数。
    final String subtitleTimings = trackClip == null || timeline == null
        ? ''
        : AnkiHandlebarRenderer.encodeSubtitleTimings(
            musicLyricCueTimings(
              timeline,
              trackDurationMs: _engine.duration?.inMilliseconds,
            ),
            clipStartMs: trackClip.startMs,
            clipEndMs: trackClip.endMs,
          );
    final bool wantImage = !(overrides?.omitImage ?? false);
    final String? effectiveCaptured = capturedSentence?.isNotEmpty ?? false
        ? capturedSentence
        : (window?.text.isNotEmpty ?? false ? window!.text : null);
    final String sentence = effectiveCaptured ?? (fields['sentence'] ?? '');
    final ({String furigana, String reading}) ruby =
        effectiveCaptured != null && effectiveCaptured == sentence
        ? lineRuby
        : (furigana: '', reading: '');
    final BaseAnkiRepository repo = ref.read(ankiRepositoryProvider);
    // 落点没有字段要句子音频就不裁（[BaseAnkiRepository.wantsSentenceAudio]，含「不要音频」）；
    // 覆写按被覆写那条笔记自己的类型判。同步启动、下面才 await，不拖后上面读齐的状态快照。
    final Future<bool> wantAudioFuture = repo.wantsSentenceAudio(
      overrides: overrides,
      into: overwriteNote == null
          ? null
          : ExistingNoteTarget.note(overwriteNote),
    );
    final String rawPayloadJson = jsonEncode(fields);
    if (fields is AdvancedMineFields) fields.handoff.captured();
    appModel.musicHost.musicStudy.noteLearningAction();
    Directory? tempDir;
    try {
      String? audioPath;
      // Apple Music 整曲受 DRM 保护（resolver 统一判定）：不是失败，降级成纯文本 + 封面卡，
      // 成功提示里说明原因。
      bool audioProtected = false;
      MusicClipSource? source;
      if (await wantAudioFuture &&
          item != null &&
          window != null &&
          trackClip != null) {
        // 逻辑曲目路径（插件 / CD / 光盘章节 / Apple Music）不能直接交给 ffmpeg：先解析成可读源。
        try {
          source = await resolveMusicClipSource(
            item,
            pluginResolver: musicLyricsClipPluginResolver,
          );
        } on MusicClipSourceProtected {
          audioProtected = true;
        } on MusicClipSourceUnavailable catch (e, st) {
          final String reason = 'sentence audio export failed: ${e.message}';
          ErrorLogService.instance.log('MusicLyricsPage.mineAudio', e, st);
          return MinePopupResult.failed(
            MineOutcome(MineResult.error, errorDetail: reason),
            message: reason,
          );
        }
      }
      if (item != null && trackClip != null && source != null) {
        // 曲目时间 → 文件时间（CUE 段首）：与对话框显示 / 试听的是同一段。
        final ({int startMs, int endMs}) clip = (
          startMs: trackClip.startMs + source.fileOffsetMs,
          endMs: trackClip.endMs + source.fileOffsetMs,
        );
        final PreferencesRepository prefs = appModel.prefsRepo;
        final MiningMediaCompression compression =
            MiningMediaCompression.resolve(
              imageTier: prefs.miningImageQuality,
              audioTier: prefs.miningAudioQuality,
              audioFormat: prefs.miningAudioFormat,
              format: prefs.videoMiningAnimatedFormat,
            );
        tempDir = await createScratchTemp('fushi_music_mine_audio_');
        // googlevideo 流先整段物化到本地再裁（远端 -ss 会被限速卡到超时）；下载失败带原因报失败。
        final MusicClipSource cutSource;
        try {
          cutSource = await materializeMusicClipSource(
            source,
            workDir: tempDir.path,
            materializer: musicLyricsClipMaterializer,
          );
        } on MusicClipSourceUnavailable catch (e, st) {
          final String reason = 'sentence audio export failed: ${e.message}';
          ErrorLogService.instance.log('MusicLyricsPage.mineAudio', e, st);
          return MinePopupResult.failed(
            MineOutcome(MineResult.error, errorDetail: reason),
            message: reason,
          );
        }
        // 句子音频跟随播放音量（d7mXlstcv9）：与播放同一份 ReplayGain + 当前音量滑块；
        // 开关关 → null，参数与原始电平裁剪逐字节相同。
        final double? gainDb = musicMiningClipGainDb(
          followPlayback: appModel.prefsRepo.miningAudioFollowPlaybackVolume,
          item: item,
          settings: _engine.currentSettings,
        );
        String? failure;
        audioPath = await musicLyricsClipExtractor(
          inputPath: cutSource.inputPath,
          httpHeaders: cutSource.httpHeaders,
          startMs: clip.startMs,
          endMs: clip.endMs,
          outputPath: p.join(
            tempDir.path,
            'sentence.${compression.audioFormat.extension}',
          ),
          audioChannels: compression.audioChannels,
          audioBitrate: compression.audioBitrate,
          gainDb: gainDb,
          onFailure: (String summary) => failure ??= summary,
        );
        if (audioPath == null) {
          // 有歌词行、有音频文件却截不出片段：不悄悄降成纯文字卡，报失败（多半是
          // ffmpeg 缺失 / 文件被移走）。
          final String reason = failure == null
              ? 'sentence audio export failed'
              : 'sentence audio export failed: $failure';
          ErrorLogService.instance.log(
            'MusicLyricsPage.mineAudio',
            reason,
            StackTrace.current,
          );
          return MinePopupResult.failed(
            MineOutcome(MineResult.error, errorDetail: reason),
            message: reason,
          );
        }
      }
      // 与播放页显示的同一份封面来源：只有内嵌封面的歌把图读出来交给卡片。
      final MusicCoverSource? cardCover = wantImage ? item?.coverSource : null;
      if (cardCover?.embeddedFromPath != null) {
        tempDir ??= await createScratchTemp('fushi_music_mine_audio_');
      }
      final String? cover = cardCover == null
          ? null
          : await musicCoverLocalFile(cardCover, workDir: tempDir?.path);
      // NSFW 专辑 + 「制卡图片也模糊」：存原图、打 NSFW 标签让卡面遮住。
      final bool nsfwCover = await shouldMaskNsfwCardImage(
        db: appModel.database,
        path: cover,
        maskCardImages: appModel.prefsRepo.blurNsfwCardImages,
        kind: TagHostKind.musicAlbum,
        entryKey: item?.albumUid,
      );
      final AnkiMiningContext miningContext = AnkiMiningContext(
        sentence: sentence,
        cueSentence: audioPath != null && sentence.isNotEmpty ? sentence : null,
        sentenceFurigana: ruby.furigana,
        sentenceReading: ruby.reading,
        documentTitle: item?.title,
        coverPath: cover,
        nsfwCover: nsfwCover,
        speechSubtitle: speechLyrics,
        sentenceAudioPath: audioPath,
        // 音乐卡单独打 `music` 分类标签（所有者 2026-10-24），与收藏夹批量制卡
        // 的 ankiMiningSourceOf 同口径。
        source: AnkiMiningSource.music,
        bookTitleTag: appModel.prefsRepo.autoAddBookNameToTags
            ? BaseAnkiRepository.sanitizeTitleTag(item?.title)
            : null,
        clipStartMs: window?.startMs,
        clipEndMs: window?.endMs,
        subtitleTimings: subtitleTimings,
        sourceLink: item == null || window == null
            ? null
            : musicCardSourceLink(
                trackUid: item.trackUid,
                lineStartMs: window.startMs,
                lineEndMs: window.endMs,
              ),
      );
      FushiToast.showMine(
        msg: t.card_mining_pending,
        status: MineToastStatus.pending,
        term: fields['expression'],
        reading: fields['reading'],
      );
      final MineOutcome outcome = overwriteNote != null
          ? await repo.updateMinedNote(
              note: overwriteNote,
              rawPayloadJson: rawPayloadJson,
              context: miningContext,
            )
          : await repo.mineEntry(
              rawPayloadJson: rawPayloadJson,
              context: miningContext,
            );
      final described = describeMineOutcome(
        outcome,
        overwrite: overwriteNote != null,
      );
      if (described.record && item != null) {
        unawaited(
          _recordMined(
            item: item,
            window: window,
            fields: fields,
            sentence: sentence,
            note: outcome.note,
          ),
        );
      }
      if (described.success) {
        // 选的前后文已经进卡：清掉，下一次「+」回到单行。期间换过词（代次变了）就不碰
        // ——那份草稿属于新的查词。
        if (mounted &&
            lookupGeneration == activeLookupGeneration &&
            AdvancedMineFields.ownsDraft(fields)) {
          _miningDraft.clear();
        }
        FushiToast.showMine(
          msg: audioProtected
              ? '${described.message}\n${t.music_apple_music_card_audio_unavailable}'
              : described.message,
          status: described.status,
          detail: described.detail,
          term: fields['expression'],
          reading: fields['reading'],
          // 反馈 JNyykxvuY9：成功带「撤销」；进待发队列带「查看队列」；复习库要升级带「打开复习」。
          action: overwriteNote != null
              ? null
              : mineResultToastAction(repo, outcome),
        );
        return MinePopupResult.mined(outcome);
      }
      return MinePopupResult.failed(outcome, message: described.message);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('MusicLyricsPage.onMineFromPopup', e, stack);
      return MinePopupResult.error(e);
    } finally {
      final Directory? dir = tempDir;
      if (dir != null) {
        // 后端在 mineEntry 时已把音频读走；临时片段到这里就没人要了。
        unawaited(
          dir
              .delete(recursive: true)
              .then<void>((_) {}, onError: (Object _) {}),
        );
      }
    }
  }

  /// 制卡统计（按曲目）+ 制卡历史（`mined_sentences`，source = music，可回到出处）。
  Future<void> _recordMined({
    required MusicPlayItem item,
    required MusicLyricLineWindow? window,
    required Map<String, String> fields,
    required String sentence,
    required AnkiNoteHandle? note,
  }) async {
    final FushiDatabase db = appModel.database;
    try {
      await db.recordMiningEvent(
        bookKey: item.trackUid,
        title: item.title,
        sourceType: kStatSourceMusic,
        at: DateTime.now(),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('MusicLyricsPage.recordMining', e, stack);
    }
    try {
      await recordMusicMinedSentence(
        db: db,
        trackUid: item.trackUid,
        dateKey: await db.resolveActiveStatDateKey(DateTime.now()),
        lineStartMs: window?.startMs ?? _engine.position.inMilliseconds,
        lineEndMs: window?.endMs,
        trackTitle: item.title,
        artist: item.artist,
        expression: fields['expression'] ?? '',
        reading: fields['reading'] ?? '',
        glossary: fields['glossary'] ?? '',
        sentence: sentence,
        note: note,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('MusicLyricsPage.recordMined', e, stack);
    }
  }

  // ── AB 循环 ─────────────────────────────────────────────────────────

  /// 当前（或查词）所在的主行；都没有为 -1。
  int get _anchorLine {
    final LyricTimeline? t = _timeline;
    if (t == null) return -1;
    final int cur = musicLyricCurrentLine(t, _engine.position.inMilliseconds);
    return cur >= 0 ? cur : (_lookupLine ?? -1);
  }

  Future<void> _applyLoop(int first, int last) async {
    final LyricTimeline? t = _timeline;
    if (t == null) return;
    final MusicAbLoop? loop = musicAbLoopForLines(
      t,
      first,
      last,
      trackDurationMs: _engine.duration?.inMilliseconds,
    );
    if (loop == null) return;
    setState(() => _loopLines = (first, last));
    await _engine.setAbLoop(loop);
    // 从循环起点开始：用户点的是「循环这一行」，不是「下次播到这里再循环」。
    final Duration pos = _engine.position;
    if (pos < loop.a || pos >= loop.b) await _engine.seek(loop.a);
  }

  Future<void> _toggleLoop() async {
    if (_loopLines != null) {
      setState(() => _loopLines = null);
      await _engine.setAbLoop(null);
      return;
    }
    final int line = _anchorLine;
    if (line < 0) return;
    appModel.musicHost.musicStudy.noteLearningAction();
    await _applyLoop(line, line);
  }

  Future<void> _extendLoop() async {
    final (int, int)? loop = _loopLines;
    final LyricTimeline? t = _timeline;
    if (loop == null || t == null) return;
    final int next = musicLyricNextMainLine(t, loop.$2);
    if (next < 0) return;
    appModel.musicHost.musicStudy.noteLearningAction();
    await _applyLoop(loop.$1, next);
  }

  // ── 来源 ─────────────────────────────────────────────────────────────

  /// 跑一次在线歌词搜索并维护 [_searchingOnline]。已有一次在跑时直接返回 null（不叠第二次）；
  /// 失败把错误放进 [_error] 并返回 null。
  Future<List<MusicLyricsCandidate>?> _runOnlineSearch(
    Future<List<MusicLyricsCandidate>> Function() search,
  ) async {
    if (_searchingOnline) return null;
    setState(() => _searchingOnline = true);
    try {
      return await search();
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
      return null;
    } finally {
      if (mounted) setState(() => _searchingOnline = false);
    }
  }

  Future<void> _chooseSource() async {
    if (_searchingOnline) return;
    final MusicPlayItem? item = _engine.current;
    if (item == null) return;
    final MusicLyricsTrackRef ref = musicLyricsTrackRefOf(item);
    List<MusicLyricsCandidate> candidates = await _service.localCandidates(ref);
    if (!mounted) return;
    if (candidates.isEmpty) {
      // 在线查询失败（错误已显示在歌词区）也照样往下：还能从文件选。
      candidates =
          await _runOnlineSearch(() => _service.searchOnline(ref)) ??
          const <MusicLyricsCandidate>[];
    }
    if (!mounted) return;
    // 不留痕的曲目（主机上临时解锁的）存不下手动指定：不给「从文件选择」。
    final bool canPickFile = MusicTrackPrivacy.pathMayLeaveTrace(ref.path);
    final ({MusicLyricsCandidate? candidate})? choice =
        await showFushiChoiceDialog(
          context: _themedContext,
          title: t.music_lyrics_choose_source,
          icon: FushiIcons.lyrics,
          message: candidates.isEmpty ? t.music_lyrics_no_candidates : null,
          options: <FushiChoiceOption<({MusicLyricsCandidate? candidate})>>[
            for (final MusicLyricsCandidate c in candidates)
              FushiChoiceOption<({MusicLyricsCandidate? candidate})>(
                value: (candidate: c),
                label: musicLyricsCandidateTitle(c.source, c.label),
                subtitle: musicLyricsCandidateSubtitle(c, withTiming: true),
              ),
            if (canPickFile)
              FushiChoiceOption<({MusicLyricsCandidate? candidate})>(
                value: (candidate: null),
                label: t.music_lyrics_pick_file,
                subtitle: t.music_lyrics_pick_file_hint,
                icon: FushiIcons.folderOpen,
              ),
          ],
        );
    if (choice == null || !mounted) return;
    final MusicLyricsCandidate? picked =
        choice.candidate ?? await _pickLyricsFile(ref);
    if (picked == null) return;
    await _service.choose(item.trackUid, picked);
    await _afterSourceChanged(item);
  }

  /// 「从文件选择」：选中的歌词 / 字幕文件读成候选；取消返回 null，文件用不了提示后返回 null。
  Future<MusicLyricsCandidate?> _pickLyricsFile(MusicLyricsTrackRef ref) async {
    final String? path = await pickSystemFilePath(
      context: _themedContext,
      allowedExtensions: kLyricFileExtensions,
    );
    if (path == null) return null;
    final MusicLyricsCandidate? candidate = await _service.fileCandidate(
      ref,
      path,
    );
    if (candidate == null) {
      FushiToast.show(
        msg: t.music_lyrics_pick_file_unusable,
        severity: ToastSeverity.error,
      );
    }
    return candidate;
  }

  /// 「搜索在线歌词」：先让用户改关键词（默认填曲目元数据；YouTube 翻唱、视频标题与歌名
  /// 对不上时手动改），再按这组关键词搜 LRCLIB 与已启用的歌词插件。
  Future<void> _searchOnline() async {
    if (_searchingOnline) return;
    final MusicPlayItem? item = _engine.current;
    if (item == null) return;
    final MusicLyricsTrackRef ref = musicLyricsTrackRefOf(item);
    final List<String>? keywords = await showFushiFormDialog(
      context: _themedContext,
      title: t.music_lyrics_search_online,
      icon: FushiIcons.search,
      message: t.music_lyrics_online_search_hint,
      confirmLabel: t.search,
      fields: <FushiFormField>[
        FushiFormField(
          label: t.music_lyrics_search_title_label,
          initialValue: ref.title,
        ),
        FushiFormField(
          label: t.music_lyrics_search_artist_label,
          initialValue: ref.artist ?? '',
          optional: true,
        ),
      ],
    );
    if (keywords == null || !mounted) return;
    final List<MusicLyricsCandidate>? found = await _runOnlineSearch(
      () => _service.searchOnline(ref, title: keywords[0], artist: keywords[1]),
    );
    if (found == null || !mounted) return;
    final MusicLyricsCandidate? picked = await showFushiChoiceDialog(
      context: _themedContext,
      title: t.music_lyrics_search_online,
      icon: FushiIcons.search,
      message: found.isEmpty ? t.music_lyrics_no_candidates : null,
      options: <FushiChoiceOption<MusicLyricsCandidate>>[
        for (final MusicLyricsCandidate c in found)
          FushiChoiceOption<MusicLyricsCandidate>(
            value: c,
            label: c.label,
            subtitle: <String>[
              musicLyricsOnlineSourceName(c.source),
              musicLyricsCandidateSubtitle(c),
            ].join(' · '),
          ),
      ],
    );
    if (picked == null) return;
    await _service.choose(item.trackUid, picked);
    await _afterSourceChanged(item);
  }

  Future<void> _resetSource() async {
    final MusicPlayItem? item = _engine.current;
    if (item == null) return;
    await _service.clearUserEdit(item.trackUid);
    await _afterSourceChanged(item);
  }

  Future<void> _afterSourceChanged(MusicPlayItem item) async {
    // 换了歌词，原来的循环行号对不上了。
    if (_loopLines != null) await _engine.setAbLoop(null);
    unawaited(appModel.musicHost.musicLyricsLive.reload());
    if (mounted) await _load(item);
  }

  /// 当前曲目能不能出「生成日语字幕」（本机有转录能力，且是本机文件、在线音源插件曲目或
  /// 媒体服务器曲目）。
  bool get _canGenerateSubtitles {
    final MusicPlayItem? item = _engine.current;
    return item != null && musicSubtitleGenerationAvailableForItem(item);
  }

  Future<void> _generateSubtitles() async {
    final MusicPlayItem? item = _engine.current;
    if (item == null) return;
    // 插件曲目没有本机文件：先把音频取到本机再开同一个面板（反馈 NXOjldMQZd）。
    if (isMusicPluginPath(item.path)) {
      await openMusicPluginSubtitleGenerateSheet(
        context: _themedContext,
        appModel: appModelNoUpdate,
        item: item,
      );
      return;
    }
    // 媒体服务器曲目（Jellyfin / Subsonic）同样先从服务器取音频，登记到服务器曲目 uid。
    if (musicItemIsTranscribableServerTrack(item)) {
      await openMusicServerSubtitleGenerateSheet(
        context: _themedContext,
        appModel: appModelNoUpdate,
        items: <MusicPlayItem>[item],
        title: item.title,
        key: 'music:track:${item.trackUid}',
      );
      return;
    }
    await openMusicSubtitleGenerateSheet(
      context: _themedContext,
      appModel: appModelNoUpdate,
      resolve: (t) => t.forTrack(item.trackUid),
    );
  }

  /// 歌词自动对时（拍板台 niQk_Ns4OV、vvXkGg78Ab）：拿这首的生成字幕当时间参照对时间，另存一份。
  /// 还没有生成字幕时先开生成面板，转录落库后服务接着对（结果经
  /// [MusicLyricsService.autoSyncResults] 回来提示）。
  Future<void> _autoSyncLyrics() async {
    final MusicPlayItem? item = _engine.current;
    final LyricTimeline? lyrics = _lyrics?.timeline;
    if (item == null || _autoSyncing || !musicLyricsCanAutoSync(lyrics)) return;
    final MusicLyricsTrackRef ref = musicLyricsTrackRefOf(item);
    setState(() => _autoSyncing = true);
    final MusicLyricsAutoSyncOutcome outcome;
    try {
      outcome = await _service.autoSyncLyrics(ref, lyrics!);
    } on Object catch (e) {
      FushiToast.show(
        msg: t.music_lyrics_auto_sync_failed(error: e.toString()),
        severity: ToastSeverity.error,
      );
      return;
    } finally {
      if (mounted) setState(() => _autoSyncing = false);
    }
    if (outcome.status == MusicLyricsAutoSyncStatus.needsTranscript) {
      if (!_canGenerateSubtitles) {
        _showAutoSyncOutcome(outcome);
        return;
      }
      _service.autoSyncWhenGenerated(ref, lyrics);
      FushiToast.show(
        msg: t.music_lyrics_auto_sync_waiting,
        severity: ToastSeverity.info,
      );
      if (mounted) await _generateSubtitles();
      return;
    }
    _showAutoSyncOutcome(outcome);
    if (outcome.status == MusicLyricsAutoSyncStatus.synced) {
      await _afterSourceChanged(item);
    }
  }

  void _showAutoSyncOutcome(MusicLyricsAutoSyncOutcome outcome) {
    final (String msg, ToastSeverity severity) = switch (outcome.status) {
      MusicLyricsAutoSyncStatus.synced => (
        t.music_lyrics_auto_sync_done(lines: outcome.lines),
        ToastSeverity.success,
      ),
      MusicLyricsAutoSyncStatus.unreliable => (
        t.music_lyrics_auto_sync_unreliable,
        ToastSeverity.warning,
      ),
      MusicLyricsAutoSyncStatus.noLines => (
        t.music_lyrics_auto_sync_no_lines,
        ToastSeverity.warning,
      ),
      MusicLyricsAutoSyncStatus.needsTranscript => (
        t.music_lyrics_auto_sync_needs_transcript,
        ToastSeverity.warning,
      ),
      MusicLyricsAutoSyncStatus.failed => (
        t.music_lyrics_auto_sync_failed(error: outcome.error ?? ''),
        ToastSeverity.error,
      ),
    };
    FushiToast.show(msg: msg, severity: severity);
  }

  /// 字幕工作台里逐句表格的 cue（按时间轴身份缓存：表格每次位置推送都要读）。
  LyricTimeline? _studioCuesOf;
  List<AudioCue> _studioPrimary = const <AudioCue>[];
  List<AudioCue> _studioSecondary = const <AudioCue>[];
  SubtitleContentLanguage _studioLanguage = SubtitleContentLanguage.unknown;

  /// 当前显示的歌词是自动对时存下的（工作台据此给逐行微调）。随 [_load] 与 [_lyrics]
  /// 一起更新。
  bool _lyricsAutoSynced = false;

  void _refreshStudioCues() {
    final LyricTimeline? timeline = _lyrics?.timeline;
    if (identical(timeline, _studioCuesOf)) return;
    _studioCuesOf = timeline;
    final List<LyricLine> lines = timeline == null || !timeline.isSynced
        ? const <LyricLine>[]
        : timeline.lines;
    AudioCue cue(int i, int startMs, int endMs, String text) => AudioCue()
      ..bookKey = _loadedUid ?? ''
      ..chapterHref = ''
      ..sentenceIndex = i
      ..textFragmentId = ''
      ..text = text
      ..startMs = startMs
      ..endMs = endMs
      ..audioFileIndex = 0;
    _studioPrimary = <AudioCue>[
      for (final (int i, LyricLine l) in lines.indexed)
        cue(i, l.startMs, l.endMs, l.text),
    ];
    _studioSecondary = <AudioCue>[
      for (final (int i, LyricLine l) in lines.indexed)
        if (l.primaryTranslation case final String tr when tr.trim().isNotEmpty)
          cue(i, l.startMs, l.endMs, tr),
    ];
    _studioLanguage = detectSubtitleContentLanguage(
      lines.map((LyricLine l) => l.text).join('\n'),
    );
  }

  /// 用户按的播放 / 暂停（页面按钮、伴屏、字幕工作台）。
  Future<void> _togglePlayPause() => _engine.togglePlayPause();

  /// 打开通用字幕工作台（音乐工具集）：参考区是歌词逐行表格（跟随播放、点句跳转），工具是
  /// 生成字幕与纯文本歌词自动对时；自动对时的结果可逐行把起点设成播放头。
  Future<void> _openSubtitleStudio() async {
    final MusicPlayItem? item = _engine.current;
    if (item == null) return;
    Future<void> seekLine(AudioCue cue) => _engine.seek(
      Duration(milliseconds: math.max(0, cue.startMs - _offsetMs)),
    );
    await openVideoSubtitleStudioPage(
      context: _themedContext,
      playback: VideoSubtitleStudioPlayback(
        isPlaying: () => _engine.isPlaying,
        togglePlay: _togglePlayPause,
        positionMs: () => _engine.position.inMilliseconds,
        durationMs: () => _engine.duration?.inMilliseconds ?? 0,
        seek: (int ms) => _engine.seek(Duration(milliseconds: ms)),
        replayCue: (AudioCue cue) async {
          await seekLine(cue);
          if (!_engine.playIntent) await _togglePlayPause();
        },
      ),
      reference: VideoSubtitleStudioReference(
        listenable: _engine,
        exportSourcePath: () {
          final MusicPlayItem? current = _engine.current;
          return current != null &&
                  current.trackUid == _loadedUid &&
                  musicLyricsTrackRefOf(current).isLocalFile
              ? current.path
              : null;
        },
        primaryCues: () {
          _refreshStudioCues();
          return _studioPrimary;
        },
        secondaryCues: () {
          _refreshStudioCues();
          return _studioSecondary;
        },
        // 表格里是时间轴时间：显示时间 = 播放位置 + 整首偏移（正 = 歌词提前）。
        primaryPositionMs: () => _engine.position.inMilliseconds + _offsetMs,
        secondaryPositionMs: () => _engine.position.inMilliseconds + _offsetMs,
        primaryLanguage: () {
          _refreshStudioCues();
          return _studioLanguage;
        },
        jumpToCue: (AudioCue cue) => unawaited(seekLine(cue)),
      ),
      actions: VideoSubtitleStudioActions(
        toolset: VideoSubtitleStudioToolset.music,
        generate: _canGenerateSubtitles ? _generateSubtitles : null,
        syncLyrics: _autoSyncLyrics,
        // 工作台开着时会换曲、对完时间：可用与否按当前这份歌词现算。
        canSyncLyrics: () => musicLyricsCanAutoSync(_lyrics?.timeline),
        setCueStart: _studioSetCueStart,
        canSetCueStart: () => _lyricsAutoSynced,
      ),
    );
  }

  Future<void> _studioSetCueStart(AudioCue cue, int startMs) async {
    final MusicPlayItem? item = _engine.current;
    // 表格里的句子属于载入时那首（[AudioCue.bookKey]）：换曲后旧表格的点按不落到新曲上。
    if (item == null ||
        !_lyricsAutoSynced ||
        cue.bookKey != item.trackUid ||
        _loadedUid != item.trackUid) {
      return;
    }
    final bool changed = await _service.setAutoSyncedLineStart(
      musicLyricsTrackRefOf(item),
      cue.sentenceIndex,
      startMs,
    );
    if (!changed || !mounted) return;
    unawaited(appModel.musicHost.musicLyricsLive.reload());
    await _load(item);
  }

  Future<void> _exportTtml() async {
    final MusicPlayItem? item = _engine.current;
    final MusicLyricsResolution? r = _lyrics;
    if (item == null || r == null) return;
    try {
      await _service.exportBesideAudio(
        musicLyricsTrackRefOf(item),
        r.timeline,
        'ttml',
      );
    } on FileSystemException catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _toggleDesktopLyrics() async {
    await appModel.musicHost.setMusicDesktopLyrics(
      !MusicPreferences(appModel.prefsRepo).musicDesktopLyrics,
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final MusicPlayItem? item = _engine.current;
    // 背景不再画有声书几何的「歌词底板」：音乐页布局与那套几何对不上，底板落在
    // 歌词区中间、什么都不托（用户截图里那块空的大深色面板）。流体背景两套设计
    // 系统共用（样式 / 动效 / 饱和度见 设置 › 音乐 › 歌词页背景）。
    // 有本机 MV 时 MV 画面盖在流体背景上（设置可关；开关在这里同步，切换推迟到微任务）。
    _mvBackdrop.enabled = MusicPreferences(
      appModel.prefsRepo,
    ).musicLyricsMvBackdrop;
    final Widget background = Stack(
      fit: StackFit.expand,
      children: <Widget>[
        if (_cleanMv)
          const ColoredBox(color: Colors.black)
        else
          MusicLyricsPrefBackdrop(
            prefs: appModel.prefsRepo,
            coverPath: item?.coverPath,
            embeddedFromPath: item?.embeddedCoverPath,
          ),
        MusicLyricsMvBackdrop(controller: _mvBackdrop, clean: _cleanMv),
      ],
    );
    // 整页（歌词 + 同坐标系的查词弹窗）放在界面缩放中和层下：查词 WebView 要求
    // 净缩放 = 1，只包弹窗会和歌词选区的坐标对不上（同 reader_fushi_source）。
    Widget page = Scaffold(
      backgroundColor: Colors.transparent,
      body: FushiAppUiScaleNeutralizer(
        child: Stack(
          children: <Widget>[
            // 空白背景按住拖动 = 拖动整个窗口（BUG-4115）；上面的封面 / 按钮 /
            // 歌词列表照常先命中。
            Positioned.fill(child: FushiWindowDragArea(child: background)),
            if (_cleanMv)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _exitCleanMv,
                  child: const SizedBox.expand(),
                ),
              )
            else ...<Widget>[
              Positioned.fill(
                // 全屏歌词动画铺满整窗（含顶栏拖动条与系统安全区那一条）：场景是
                // 整页画面，让出一条会露出下面的封面背景；动画自己的悬停条 /
                // 字幕按安全区内缩（见 MusicLyricVisualizerView）。
                child: SafeArea(
                  left: !_visualizerOn,
                  top: !_visualizerOn,
                  right: !_visualizerOn,
                  bottom: !_visualizerOn,
                  child: LayoutBuilder(
                    builder: (BuildContext context, BoxConstraints box) {
                      final bool wide = lyricsPlayerIsWide(box.biggest);
                      return AnimatedSwitcher(
                        duration: fushiMotionDuration(
                          context,
                          FushiMotion.medium,
                        ),
                        child: KeyedSubtree(
                          key: ValueKey<String>(
                            _visualizerOn
                                ? 'visualizer'
                                : '${_layout.name}-$wide',
                          ),
                          child: switch ((_layout, wide)) {
                            _ when _visualizerOn => _buildVisualizer(
                              context,
                              item,
                            ),
                            // 唱片布局两套共用。
                            (MusicLyricsLayout.disc, _) => _buildDisc(
                              context,
                              item,
                              wide: wide,
                            ),
                            (final MusicLyricsLayout l, final bool w) =>
                              FushiSkinSwitch(
                                // Apple：分栏 / 舞台合成 Apple Music 全屏歌词布局
                                // （宽窗两列、窄窗 iPhone 式封面 / 歌词两态）。
                                apple: (BuildContext context) => w
                                    ? _buildAppleWide(context, item)
                                    : _buildAppleNarrow(context, item),
                                material: (BuildContext context) =>
                                    switch ((l, w)) {
                                      (MusicLyricsLayout.split, true) =>
                                        _buildSplit(context, item),
                                      (MusicLyricsLayout.stage, true) =>
                                        _buildStage(context, item),
                                      _ => _buildNarrow(context, item),
                                    },
                              ),
                          },
                        ),
                      );
                    },
                  ),
                ),
              ),
              buildDictionary(),
              // 悬浮球按登记场景处的主题画：登记在封面主题之下，球也跟封面取色。
              const FloatingBallScene(
                scope: FloatingBallScope.general,
                actions: <String, ReaderHeaderAction>{},
              ),
            ],
          ],
        ),
      ),
    );
    // 弹窗 / 浮窗从 [_themedContext]（这层主题之下）打开，才会带上封面配色。
    page = KeyedSubtree(key: _themedKey, child: page);
    // 与阅读器 / 视频同为沉浸页：桌面自绘顶栏不占一行，悬停才浮出（用户
    // 2026-10-30「视频、小说、漫画、音乐都要占满」）。配色取封面主题的表面色，
    // 只用来托窗口按钮的柔光；macOS 红绿灯收不起，不上报，保持原来的叠放。
    page = _TitleBarScope(black: _cleanMv, child: page);
    // 查词弹窗、全屏歌词动画、纯净 MV 里按返回 = 先退那一层，不离开歌词页。
    page = ListenableBuilder(
      listenable: dictionaryPopupListenable,
      builder: (BuildContext _, Widget? child) => PopScope<Object?>(
        canPop: !dictionaryPopupShown && !_visualizerOn && !_cleanMv,
        onPopInvokedWithResult: (bool didPop, Object? _) {
          if (!didPop) _backOut();
        },
        child: child!,
      ),
      child: page,
    );
    // 播放控制键（空格 / K / N / P / Shift+←→ / 媒体键）与曲库页同一份执行体，另加播放页
    // 独有的裸 ←/→ ±5 秒（ShortcutSurface.musicPlayer）；autofocus 让打开歌词页即能收键
    // （页内没有别的控件持焦时主焦点落在这里）。
    page = Focus(
      autofocus: true,
      onKeyEvent: (FocusNode node, KeyEvent event) {
        if (_cleanMv && event.logicalKey == LogicalKeyboardKey.escape) {
          if (event is KeyDownEvent) _backOut();
          return KeyEventResult.handled;
        }
        return handleMusicShortcutKey(
          event,
          registry: appModel.shortcutRegistry,
          engine: _engine,
          surface: ShortcutSurface.musicPlayer,
        );
      },
      child: page,
    );
    final Widget content = page;
    return FushiSkinSwitch(
      // Apple：Apple Music 全屏歌词恒为深色层级，不取封面配色。
      apple: (BuildContext context) => FushiAppleDarkTier(child: content),
      material: (BuildContext context) {
        final ThemeData base = Theme.of(context);
        _resolveCoverScheme(
          item?.coverPath,
          item?.embeddedCoverPath,
          base.brightness,
        );
        final ColorScheme? scheme = _coverScheme;
        // 结构恒定（没取到色时也挂一层原主题）：换色不重挂整页。
        return Theme(
          data: scheme == null ? base : _themeFor(base, scheme),
          child: content,
        );
      },
    );
  }

  // ---------------------------------------------------------------------------
  // 三种布局（用户 2026-10-29：「ABC 都做可切换，C 底下留一行歌词」，设计稿
  // fushi/build/music_design/lyrics_page.html）
  // ---------------------------------------------------------------------------

  /// A：左封面 + 控件列，右边整块歌词。
  Widget _buildSplit(BuildContext context, MusicPlayItem? item) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints c) {
        // 左右各占一半（用户 2026-10-29 参考图）：左半封面在中线上居中，歌名 /
        // 歌手居中跟在下面，再往下是波浪进度与按钮组；右半歌词左对齐、从半区
        // 起点留一段空再开始。顶栏横贯整页：返回在左上，动作固定在右上角。
        final double cover = math
            .min(c.maxWidth * 0.5 * 0.5, c.maxHeight * 0.42)
            .clamp(180.0, 360.0);
        // 列宽要装下封面 + 右侧露出的半张唱片（约 1.42 倍封面宽）。
        final double controls = math.max(cover * 1.45, 320.0);
        final ColorScheme cs = Theme.of(context).colorScheme;
        return Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
              child: _buildTopActions(context, showBack: true),
            ),
            Expanded(
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Center(
                      child: SingleChildScrollView(
                        // 右半歌词列表才是本页的主滚动；两个都认 PrimaryScrollController
                        // 时桌面滚动条报「一个控制器挂了两个位置」。
                        primary: false,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 16,
                        ),
                        child: SizedBox(
                          width: controls,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              _buildSleeveWithDisc(context, item, cover),
                              const SizedBox(height: 40),
                              Text(
                                item?.title ?? '',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: context.fushiType.titleLarge.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 4),
                              _buildArtistAlbumLinks(
                                context,
                                item,
                                context.fushiType.bodyMedium.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                                align: TextAlign.center,
                              ),
                              const SizedBox(height: 20),
                              _buildSeek(),
                              const SizedBox(height: 12),
                              _buildTransport(context),
                              const SizedBox(height: 4),
                              _buildTools(context, actions: true),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: 24,
                        end: 48,
                      ),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 760),
                          child: _buildLyricsArea(context, item),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// A 布局的封面：唱片插在封面（当封套）后面、从封面右边缘错出约四成，播放时转
  /// （用户 2026-11-22：「显示歌词的这里也有 CD 好看一点」；2026-12-10 拍板 D2 方案
  /// A「盘在封面后面，像真 CD 套」——原先盘压在封面上、挡住封面右侧大半）。封面
  /// 完整可见，封面的投影落在露出的盘面上。只有专辑带盘面扫描图才摆唱片；
  /// 没有就只摆封面、不画任何唱片（拍板台 SsFKKF0bo0，2026-11-23：「没有 cd 的
  /// 删掉吧」——银色 CD 兜底被开发者反馈难看，黑胶兜底之前也被否过）。盘面图是
  /// 异步现找的，找到后唱片照常从封面正中滑出。
  Widget _buildSleeveWithDisc(
    BuildContext context,
    MusicPlayItem? item,
    double cover,
  ) {
    return _DiscArtLookup(
      albumUid: item?.albumUid,
      trackPath: item?.path,
      builder: (BuildContext context, String? discArt) => discArt == null
          // 封面框本身不定尺寸（按父级宽度铺满），这里钉成与封套同一个方块，
          // 不随左栏列宽（为错出的唱片留的宽度）放大。
          ? SizedBox.square(
              key: const ValueKey<String>('music-player-sleeve-plain'),
              dimension: cover,
              child: _LyricsCover(item: item, size: cover),
            )
          : _buildSleeve(context, item, cover, discArt),
    );
  }

  /// 有盘面扫描图时的封套 + 唱片：进场时唱片从封面正中（藏在封面后面）滑到右侧
  /// 露出；整组随露出量往左挪一半（[musicSleeveCenteringShift]），滑完后整体在左半区
  /// 居中。3D 倾斜套在整组外面，封面和唱片一起倾斜，不会两层错开。
  Widget _buildSleeve(
    BuildContext context,
    MusicPlayItem? item,
    double cover,
    String discArt,
  ) {
    final double disc = cover * 0.94;
    final double peek = cover * 0.42;
    final double inset = (cover - disc) / 2;
    final Widget sleeve = TweenAnimationBuilder<double>(
      key: const ValueKey<String>('music-player-sleeve-disc'),
      tween: Tween<double>(begin: 0, end: 1),
      duration: fushiMotionDuration(context, FushiMotion.long),
      curve: FushiMotion.enter,
      builder: (BuildContext context, double t, Widget? child) =>
          Transform.translate(
            offset: Offset(
              -musicSleeveCenteringShift(inset: inset, slide: peek * t),
              0,
            ),
            // 封面与唱片共用这一层倾斜（封面框自带的那层被 group 收掉），
            // 唱片不会留在平面上、两层不会错开。
            child: FushiTilt(
              group: true,
              child: SizedBox.square(
                dimension: cover,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    // 唱片在下层，封面盖在它上面。
                    Positioned(
                      left: inset + peek * t,
                      top: inset,
                      child: _SpinningDisc(
                        coverPath: item?.coverPath,
                        embeddedFromPath: item?.embeddedCoverPath,
                        discArtPath: discArt,
                        size: disc,
                        spinning: _engine.isPlaying,
                      ),
                    ),
                    // 封面压在唱片上的投影（往右下落，盖在露出的盘面上）：封面框
                    // 自带的投影很浅，叠在盘面上分不出前后层次。
                    Positioned.fill(
                      child: ShelfCoverMaterialScope(
                        material: ShelfCoverMaterial.glossyAlbum,
                        child: Builder(
                          builder: (BuildContext context) => DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: shelfCoverRadius(context),
                              boxShadow: <BoxShadow>[
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.4),
                                  blurRadius: cover * 0.06,
                                  offset: Offset(cover * 0.015, cover * 0.025),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    child!,
                  ],
                ),
              ),
            ),
          ),
      child: Positioned.fill(
        child: _LyricsCover(item: item, size: cover, tilt: false),
      ),
    );
    return FushiHoverLift(
      scale: kMusicHoverLiftScale,
      builder: (_, _) => sleeve,
    );
  }

  /// B：歌词居中占满舞台，底部停靠控件条（与宽屏迷你播放条同一套）。
  Widget _buildStage(BuildContext context, MusicPlayItem? item) {
    return Column(
      children: <Widget>[
        _buildHeaderRow(context, item),
        // 歌词在舞台中间一栏（最宽 880），不贴着窗口左边缘。
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 880),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 48),
                child: _buildLyricsArea(context, item),
              ),
            ),
          ),
        ),
        _buildDock(context),
      ],
    );
  }

  /// C：居中唱片（饼干形封面嵌在唱片里，播放时转）+ 底下一行当前歌词。
  Widget _buildDisc(
    BuildContext context,
    MusicPlayItem? item, {
    required bool wide,
  }) {
    return Column(
      children: <Widget>[
        _buildHeaderRow(context, item, showCover: false),
        Expanded(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints c) {
              final TextScaler scaler = MediaQuery.textScalerOf(context);
              final double titleH =
                  scaler.scale(context.fushiType.headlineSmall.fontSize ?? 24) *
                  1.3;
              final double artistH =
                  scaler.scale(context.fushiType.bodyMedium.fontSize ?? 14) *
                  1.4;
              final double lyricH =
                  scaler.scale(
                        context.fushiType.headlineMedium.fontSize ?? 28,
                      ) *
                      1.25 *
                      2 +
                  scaler.scale(context.fushiType.bodyLarge.fontSize ?? 16) *
                      1.3 *
                      2 +
                  scaler.scale(context.fushiType.titleMedium.fontSize ?? 16) *
                      1.3 +
                  8;
              final bool compact = c.maxHeight < 480;
              final double gapTop = compact ? 12.0 : 28.0;
              final double gapBottom = compact ? 10.0 : 20.0;
              final double reserved =
                  titleH + artistH + lyricH + gapTop + gapBottom;
              final double availDisc = math.max(0.0, c.maxHeight - reserved);
              final double disc = math
                  .min(c.maxWidth * 0.74, availDisc)
                  .clamp(0.0, 560.0);
              return Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  if (disc >= 48)
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: _DiscArtLookup(
                          albumUid: item?.albumUid,
                          trackPath: item?.path,
                          builder: (BuildContext context, String? discArt) =>
                              _SpinningDisc(
                                coverPath: item?.coverPath,
                                embeddedFromPath: item?.embeddedCoverPath,
                                discArtPath: discArt,
                                size: disc,
                                spinning: _engine.isPlaying,
                              ),
                        ),
                      ),
                    ),
                  if (disc >= 48) SizedBox(height: gapTop),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Text(
                      item?.title ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.fushiType.headlineSmall.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  _buildArtistAlbumLinks(
                    context,
                    item,
                    context.fushiType.bodyMedium.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    align: TextAlign.center,
                  ),
                  SizedBox(height: gapBottom),
                  Flexible(flex: 0, child: _buildSingleLine(context)),
                ],
              );
            },
          ),
        ),
        if (wide)
          _buildDock(context)
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _buildSeek(),
                _buildTransport(context),
                _buildTools(context, actions: true),
              ],
            ),
          ),
      ],
    );
  }

  /// 窄屏（A / B 共用）：顶行 + 封面 / 歌词切换 + 底部控件。
  Widget _buildNarrow(BuildContext context, MusicPlayItem? item) {
    final Widget face = _showLyrics
        ? KeyedSubtree(
            key: const ValueKey<String>('lyrics'),
            child: _buildLyricsArea(context, item),
          )
        : KeyedSubtree(
            key: const ValueKey<String>('cover'),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: _LyricsCover(item: item, size: 320),
                ),
              ),
            ),
          );
    return Column(
      children: <Widget>[
        _buildTopActions(context, showBack: true, showFaceToggle: true),
        Expanded(
          // 封面 ↔ 歌词共享轴切换（时长取动效令牌，减弱动态 / 墨水屏归零）。
          child: AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.medium),
            transitionBuilder: (Widget child, Animation<double> a) =>
                FushiSharedAxisTransition(
                  animation: a,
                  secondaryAnimation: const AlwaysStoppedAnimation<double>(0),
                  child: child,
                ),
            child: face,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _buildMeta(context, item),
              _buildSeek(),
              Center(child: _buildTransport(context)),
              _buildTools(context, actions: true),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 共用零件
  // ---------------------------------------------------------------------------

  /// 顶部动作：返回 + 布局切换 + 卡拉 OK / 桌面歌词 / 更多（放不下自适应收进「⋯」）。
  Widget _buildTopActions(
    BuildContext context, {
    required bool showBack,
    bool showFaceToggle = false,
  }) => FushiSkinSwitch(
    material: (BuildContext context) => _buildTopBar(
      context,
      showBack: showBack,
      showFaceToggle: showFaceToggle,
      style: const (
        filledWhenSelected: false,
        colors: null,
        mergedLayouts: false,
      ),
    ),
    // Apple：Apple Music 播放页的工具图标——静止 secondaryLabel 裸字形，开着的
    // （当前布局 / 卡拉 OK 原样 / 桌面歌词）提到 label 色并换实心字形，不染强调色、
    // 不铺底（用户 2026-11-24「cupertino 按钮就不要着色和背景了」）。分栏 / 舞台
    // 本就是同一个 Apple Music 布局，只留分栏 + 唱片。
    apple: (BuildContext context) {
      final FushiAppleColors palette = appleColorsOf(context);
      return _buildTopBar(
        context,
        showBack: showBack,
        showFaceToggle: showFaceToggle,
        style: (
          filledWhenSelected: true,
          colors: FushiFloatingToolbarColors(
            foreground: palette.secondaryLabel,
            selectedForeground: palette.label,
          ),
          mergedLayouts: true,
        ),
      );
    },
  );

  Widget _buildTopBar(
    BuildContext context, {
    required bool showBack,
    required bool showFaceToggle,
    required _LyricsTopBarStyle style,
  }) {
    IconData glyph(IconData icon, bool selected) =>
        style.filledWhenSelected && selected ? FushiIcons.filled(icon) : icon;
    final FushiFloatingToolbarColors? colors = style.colors;
    final bool merged = style.mergedLayouts;
    return FushiFloatingTopBar(
      key: const ValueKey<String>('music_lyrics_back'),
      // 右上动作与左上返回一样裸露图标，不套悬浮胶囊（用户 2026-10-29）。
      bare: true,
      colors: colors,
      leading: <FushiToolbarItem>[if (showBack) fushiBackToolbarItem(context)],
      actions: <List<FushiToolbarItem>>[
        <FushiToolbarItem>[
          // 窄屏下「分栏」「舞台」都落成同一个竖排版面，只留一个（选中时记为分栏），
          // 不然两个按钮看着重复（用户 2026-10-29）。
          // Apple 下分栏 / 舞台本就是同一个 Apple Music 布局，也只留分栏 + 唱片。
          for (final MusicLyricsLayout l
              in lyricsPlayerIsWide(MediaQuery.sizeOf(context)) && !merged
                  ? MusicLyricsLayout.values
                  : const <MusicLyricsLayout>[
                      MusicLyricsLayout.split,
                      MusicLyricsLayout.disc,
                    ])
            FushiToolbarItem(
              key: ValueKey<String>('music_lyrics_layout_${l.name}'),
              icon: glyph(l.icon, _layoutSelected(context, l, merged: merged)),
              label: l.label,
              selected: _layoutSelected(context, l, merged: merged),
              onPressed: () => _setLayout(l),
            ),
        ],
        <FushiToolbarItem>[
          if (showFaceToggle && _layout != MusicLyricsLayout.disc)
            FushiToolbarItem(
              key: const ValueKey<String>('music_lyrics_toggle_face'),
              icon: _showLyrics ? FushiIcons.image : FushiIcons.lyrics,
              label: _showLyrics
                  ? t.music_lyrics_show_cover
                  : t.music_lyrics_title,
              onPressed: () => setState(() => _showLyrics = !_showLyrics),
            ),
          if (_mvBackdropShowing)
            FushiToolbarItem(
              key: const ValueKey<String>('music_lyrics_clean_mv'),
              icon: FushiIcons.pictureInPicture,
              label: t.music_mv_clean,
              onPressed: () {
                if (_mvBackdrop.showing) setState(() => _cleanMv = true);
              },
            ),
          FushiToolbarItem(
            key: const ValueKey<String>('music_lyrics_visualizer'),
            icon: FushiIcons.animation,
            label: t.music_visualizer_open,
            onPressed: () => unawaited(_openVisualizer()),
          ),
          if (_hasKaraokeStage)
            FushiToolbarItem(
              key: const ValueKey<String>('music_lyrics_karaoke'),
              icon: glyph(FushiIcons.mic, _prefersOriginal),
              label: t.music_karaoke_open,
              selected: _prefersOriginal,
              onPressed: () => unawaited(_openKaraoke()),
            ),
          if (FloatingLyricChannel.supported)
            FushiToolbarItem(
              key: const ValueKey<String>('music_lyrics_desktop'),
              icon: glyph(
                FushiIcons.pictureInPicture,
                MusicPreferences(appModel.prefsRepo).musicDesktopLyrics,
              ),
              label: t.music_desktop_lyrics_title,
              selected: MusicPreferences(appModel.prefsRepo).musicDesktopLyrics,
              onPressed: () => unawaited(_toggleDesktopLyrics()),
            ),
          if ((_lyrics?.timeline.lines.isNotEmpty ?? false) &&
              (_lyrics?.timeline.isSynced ?? false))
            FushiToolbarItem(
              key: const ValueKey<String>('music_lyrics_search'),
              icon: FushiIcons.search,
              label: t.music_lyrics_search_in_track,
              onPressed: () => unawaited(_openPanel(_kPanelSearch)),
            ),
          // 歌词来源 / 生成 / 对时 / 导出（原来 M3E 弹选择框、Apple 弹下拉菜单）。
          FushiToolbarItem(
            key: const ValueKey<String>('music_lyrics_more'),
            icon: FushiIcons.subtitles,
            label: t.music_lyrics_title,
            onPressed: () => unawaited(_openPanel(_kPanelLyrics)),
          ),
          // 播放设置：一个入口，面板里分「歌词」（副行 / 字号 / 非当前行 / 背景 / 整首
          // 偏移）与「音乐」（设置页「音乐」分类的同一份 schema）两页。
          FushiToolbarItem(
            key: const ValueKey<String>('music_lyrics_settings'),
            icon: FushiIcons.settings,
            label: t.settings,
            onPressed: () => unawaited(_openPanel(_kPanelSettings)),
          ),
        ],
      ],
    );
  }

  /// 顶栏布局按钮的选中态：窄屏下「分栏」「舞台」落成同一个竖排版面，只留分栏
  /// （选中时记为分栏）；[merged]（两者本就合成一个布局）时宽屏也一样。
  bool _layoutSelected(
    BuildContext context,
    MusicLyricsLayout l, {
    required bool merged,
  }) =>
      l == MusicLyricsLayout.split &&
          (!lyricsPlayerIsWide(MediaQuery.sizeOf(context)) || merged)
      ? _layout != MusicLyricsLayout.disc
      : _layout == l;

  /// B / C 的顶行：小封面 + 歌名在左，动作在右。
  Widget _buildHeaderRow(
    BuildContext context,
    MusicPlayItem? item, {
    bool showCover = true,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Row(
              children: <Widget>[
                FushiIconButtonControl(
                  icon: const FushiIcon(FushiIcons.back),
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  onPressed: () => unawaited(Navigator.of(context).maybePop()),
                ),
                if (showCover) ...<Widget>[
                  const SizedBox(width: 12),
                  SizedBox.square(
                    dimension: 64,
                    child: _LyricsCover(item: item, size: 64, compact: true),
                  ),
                  const SizedBox(width: 14),
                  Flexible(child: _buildMeta(context, item, dense: true)),
                ],
              ],
            ),
          ),
          Flexible(child: _buildTopActions(context, showBack: false)),
        ],
      ),
    );
  }

  /// 歌名 + 歌手。
  Widget _buildMeta(
    BuildContext context,
    MusicPlayItem? item, {
    bool dense = false,
  }) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          item?.title ?? '',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: dense
              ? context.fushiType.titleMedium.copyWith(
                  fontWeight: FontWeight.w800,
                )
              : context.fushiType.headlineSmall.copyWith(
                  fontWeight: FontWeight.w800,
                ),
        ),
        _buildArtistAlbumLinks(
          context,
          item,
          context.fushiType.bodyMedium.copyWith(color: cs.onSurfaceVariant),
        ),
      ],
    );
  }

  /// 「歌手 · 专辑」一行：两段各自可点（用户 2026-10-29：歌词页点歌手进歌手页、
  /// 点专辑进专辑页）。来源不支持跳转的那段只是普通文字。
  Widget _buildArtistAlbumLinks(
    BuildContext context,
    MusicPlayItem? item,
    TextStyle style, {
    TextAlign align = TextAlign.start,
    String separator = ' · ',
  }) {
    if (item == null) return const SizedBox.shrink();
    final String? artist = item.artist?.isEmpty ?? true ? null : item.artist;
    final String? album = item.album?.isEmpty ?? true ? null : item.album;
    final List<Widget> parts = <Widget>[
      if (artist != null)
        _LinkText(
          key: const ValueKey<String>('music_lyrics_artist_link'),
          text: artist,
          style: style,
          onTap: musicItemHasArtistLink(item)
              ? () => unawaited(openMusicArtistOf(context, appModel, item))
              : null,
        ),
      if (artist != null && album != null) Text(separator, style: style),
      if (album != null)
        _LinkText(
          key: const ValueKey<String>('music_lyrics_album_link'),
          text: album,
          style: style,
          onTap: musicItemHasAlbumLink(item)
              ? () => unawaited(openMusicAlbumOf(context, appModel, item))
              : null,
        ),
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: align == TextAlign.center
          ? MainAxisAlignment.center
          : MainAxisAlignment.start,
      children: <Widget>[
        for (final Widget w in parts) w is _LinkText ? Flexible(child: w) : w,
        // 试听片段（未接整曲的 Apple Music）：进度条约 30 秒就到头，这里说明为什么。
        MusicPreviewBadgeSwitcher(visible: item.isPreview),
      ],
    );
  }

  /// 波浪进度（自带位置监听与拖动，不随整页重建）。
  Widget _buildSeek() => FushiWavySeekBar(
    key: const ValueKey<String>('music_lyrics_seek'),
    clock: MusicEngineClock(_engine),
    clockListenable: _engine,
    isPlaying: _engine.isPlaying,
    // 电台（MusicKit 管队列）没有时长时不能拖。
    onSeek: _engine.canSeek ? (Duration d) => unawaited(_engine.seek(d)) : null,
    strokeWidth: 4,
    barHeight: 20,
    debugLabel: 'music-lyrics-seek',
  );

  /// 功能图标（音质 / 音效 / 队列）：与偏移、AB 循环同款的裸图标按钮，无底色无文字，
  /// 说明放 tooltip（用户 2026-11-08「有点突兀，无底色和其他选项并列」「无文字」）。
  Widget _buildActionRow(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge(<Listenable>[
      _engine,
      appModelNoUpdate.prefsRepo,
    ]),
    builder: (BuildContext context, _) {
      final MusicPlayItem? item = _engine.current;
      final String? quality = item != null && musicItemQualitySelectable(item)
          ? musicPluginQualityLabel(
              appModelNoUpdate.musicHost.musicPluginQualityFor(item.path),
            )
          : null;
      final String effects =
          appModelNoUpdate.musicHost.musicAudioEffects.enabled
          ? '${t.music_effects_title} · '
                '${musicEqPresetLabel(appModelNoUpdate.musicHost.musicEqPreset)}'
          : '${t.music_effects_title} · ${t.music_eq_off}';
      return FushiSkinSwitch(
        apple: (BuildContext context) {
          return _buildAppleActionRow(
            context,
            quality: quality,
            effects: effects,
          );
        },
        material: (BuildContext context) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              // 音质（在线插件曲目才有）：点开换档、原位重取。
              if (quality != null)
                FushiIconButtonControl(
                  key: const ValueKey<String>('music_lyrics_quality'),
                  icon: const FushiIcon(FushiIcons.highQuality),
                  tooltip: t.music_quality_chip_semantics(quality: quality),
                  onPressed: () => unawaited(
                    _openPanel(
                      kMusicPanelSound,
                      soundTab: MusicSoundTab.quality,
                    ),
                  ),
                ),
              // 音效（能处理信号的后端才有）：处理中时高亮。
              if (_engine.capabilities.signalPath)
                FushiIconButtonControl(
                  key: const ValueKey<String>('music_lyrics_effects'),
                  icon: const FushiIcon(FushiIcons.barChart),
                  isSelected:
                      appModelNoUpdate.musicHost.musicAudioEffects.isActive,
                  tooltip: effects,
                  onPressed: () => unawaited(
                    _openPanel(
                      kMusicPanelSound,
                      soundTab: MusicSoundTab.effects,
                    ),
                  ),
                ),
              FushiIconButtonControl(
                key: const ValueKey<String>('music_lyrics_queue'),
                icon: const FushiIcon(FushiIcons.playlist),
                tooltip: t.music_queue_button_count(
                  count: _engine.queue.length,
                ),
                onPressed: () => unawaited(_openPanel(kMusicPanelQueue)),
              ),
            ],
          );
        },
      );
    },
  );

  /// [_buildActionRow] 的 Apple 版：Apple Music 播放页底部那排工具图标——音量
  /// （从按钮行挪来，Apple Music 的音量不和传输键同排）· 音质 · 音效 · 队列，全是
  /// secondaryLabel 裸字形；音效处理中 / 音量滑杆展开时提到 label 色 + 实心字形。
  Widget _buildAppleActionRow(
    BuildContext context, {
    required String? quality,
    required String effects,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const MusicVolumeButton(
          appleExtent: _kAppleToolExtent,
          appleSecondary: true,
        ),
        if (quality != null)
          FushiAppleGlyphButton(
            key: const ValueKey<String>('music_lyrics_quality'),
            icon: FushiIcons.highQuality,
            tooltip: t.music_quality_chip_semantics(quality: quality),
            extent: _kAppleToolExtent,
            onPressed: () => unawaited(
              _openPanel(kMusicPanelSound, soundTab: MusicSoundTab.quality),
            ),
          ),
        if (_engine.capabilities.signalPath)
          FushiAppleGlyphButton(
            key: const ValueKey<String>('music_lyrics_effects'),
            icon: FushiIcons.barChart,
            selected: appModelNoUpdate.musicHost.musicAudioEffects.isActive,
            tooltip: effects,
            extent: _kAppleToolExtent,
            onPressed: () => unawaited(
              _openPanel(kMusicPanelSound, soundTab: MusicSoundTab.effects),
            ),
          ),
        FushiAppleGlyphButton(
          key: const ValueKey<String>('music_lyrics_queue'),
          icon: FushiIcons.playlist,
          tooltip: t.music_queue_button_count(count: _engine.queue.length),
          extent: _kAppleToolExtent,
          onPressed: () => unawaited(_openPanel(kMusicPanelQueue)),
        ),
      ],
    );
  }

  /// 播放器按钮行（用户 2026-10-29 参考图）：播放模式 · 上一首 · 播放 · 下一首 ·
  /// 收藏 · 音量，六格等宽、等距、同一行，图标同一尺寸，只有播放键是实心圆。音量与
  /// 迷你条同一枚按钮，点开弹滑杆（用户 2026-10-30「做成和底栏一样点击打开的，
  /// 按钮都在同一行」）。
  Widget _buildTransport(BuildContext context) {
    final MusicSession session = _musicSession;
    final MusicPlayerEngine engine = session.engine;
    final ColorScheme cs = Theme.of(context).colorScheme;
    return FushiSkinSwitch(
      apple: (BuildContext context) => LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) =>
            _buildAppleTransportRow(
              context,
              engine,
              session,
              constraints.maxWidth,
            ),
      ),
      material: (BuildContext context) {
        return LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            // 六格 64dp + 五道 12dp 间距 = 444dp；窄于此（手机竖屏的歌词栏常只有 320dp 上下）
            // 时格子等比收窄，下限 48dp 命中区；格子到下限后再收间距（下限 4），不让按钮行
            // 溢出、不换行。
            const double maxSlot = 64;
            const double maxGap = 12;
            const int slots = 6;
            final double width = constraints.maxWidth;
            final double fit = width.isFinite
                ? (width - (slots - 1) * maxGap) / slots
                : maxSlot;
            final double slot = fit.clamp(48, maxSlot).toDouble();
            final double gap = width.isFinite
                ? ((width - slots * slot) / (slots - 1))
                      .clamp(4, maxGap)
                      .toDouble()
                : maxGap;
            return _buildTransportRow(context, engine, session, cs, slot, gap);
          },
        );
      },
    );
  }

  Widget _buildTransportRow(
    BuildContext context,
    MusicPlayerEngine engine,
    MusicSession session,
    ColorScheme cs,
    double slot,
    double gap,
  ) {
    const double icon = 30;
    Widget cell(Widget child) => SizedBox(
      width: slot,
      height: slot,
      child: Center(child: child),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        cell(musicPlayModeButton(context, engine, iconSize: icon)),
        SizedBox(width: gap),
        cell(
          FushiIconButtonControl(
            iconSize: icon,
            tooltip: t.shortcut_action_music_previous_track,
            onPressed: engine.canSkipPrevious
                ? () => unawaited(engine.skipPrevious())
                : null,
            icon: const FushiIcon(FushiIcons.skipPrevious),
          ),
        ),
        SizedBox(width: gap),
        cell(
          FushiExpressivePlayButton(
            key: const ValueKey<String>('music_lyrics_play_pause'),
            isPlaying: engine.isPlaying,
            size: slot,
            onPressed: () => unawaited(_togglePlayPause()),
          ),
        ),
        SizedBox(width: gap),
        cell(
          FushiIconButtonControl(
            iconSize: icon,
            tooltip: t.shortcut_action_music_next_track,
            onPressed: () => unawaited(engine.skipNext()),
            icon: const FushiIcon(FushiIcons.skipNext),
          ),
        ),
        SizedBox(width: gap),
        cell(_buildFavoriteButton(session, icon, cs)),
        SizedBox(width: gap),
        cell(MusicVolumeButton(iconSize: icon)),
      ],
    );
  }

  /// Apple Music（iOS 27 / macOS 27）「正在播放」传输行：播放模式 · 上一首 ·
  /// **播放** · 下一首 · 喜欢，五格对称。上一首 / 播放 / 下一首是 label 色实心大字形
  /// （播放键约为两侧的 1.7 倍），播放模式与喜欢是两翼的小号开关字形（开 = 实心 +
  /// label，关 = secondaryLabel 描边）。全部无底、无着色，按下才浮出半透明圆高亮。
  /// 音量挪到底部工具排（[_buildAppleActionRow]）。宽度不够时整行等比收窄，命中区
  /// 下限 44。
  Widget _buildAppleTransportRow(
    BuildContext context,
    MusicPlayerEngine engine,
    MusicSession session,
    double width,
  ) {
    // 满尺寸：两翼 48 + 两侧 64 + 播放 80 + 四道 12 间距 = 352。
    const double full = 352;
    final double k = width.isFinite
        ? (width / full).clamp(0.8, 1.0).toDouble()
        : 1.0;
    final double wing = math.max(44, 48 * k);
    final double side = math.max(44, 64 * k);
    final double play = 80 * k;
    final double gap = 12 * k;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: gap,
      children: <Widget>[
        SizedBox.square(
          dimension: wing,
          child: Center(
            child: musicPlayModeButton(
              context,
              engine,
              iconSize: 22 * k,
              appleExtent: wing,
            ),
          ),
        ),
        FushiAppleGlyphButton(
          key: const ValueKey<String>('music_lyrics_previous'),
          icon: FushiIcons.skipPrevious,
          tooltip: t.shortcut_action_music_previous_track,
          prominent: true,
          glyphSize: 36 * k,
          extent: side,
          onPressed: engine.canSkipPrevious
              ? () => unawaited(engine.skipPrevious())
              : null,
        ),
        FushiApplePlayPauseButton(
          key: const ValueKey<String>('music_lyrics_play_pause'),
          isPlaying: engine.isPlaying,
          tooltip: engine.isPlaying ? t.pause : t.play,
          glyphSize: 60 * k,
          extent: play,
          onPressed: () => unawaited(_togglePlayPause()),
        ),
        FushiAppleGlyphButton(
          key: const ValueKey<String>('music_lyrics_next'),
          icon: FushiIcons.skipNext,
          tooltip: t.shortcut_action_music_next_track,
          prominent: true,
          glyphSize: 36 * k,
          extent: side,
          onPressed: () => unawaited(engine.skipNext()),
        ),
        SizedBox.square(
          dimension: wing,
          child: Center(
            child: _buildAppleFavoriteButton(session, 22 * k, wing),
          ),
        ),
      ],
    );
  }

  /// [_buildFavoriteButton] 的 Apple 版：喜欢 = 实心心形（label 色，与 Apple Music
  /// 播放页收藏字形同色），未喜欢 = secondaryLabel 描边；不画红色实心块。
  Widget _buildAppleFavoriteButton(
    MusicSession session,
    double glyph,
    double extent,
  ) {
    return ListenableBuilder(
      listenable: session,
      builder: (BuildContext context, _) {
        final MusicPlayItem? item = session.engine.current;
        if (item == null || !session.canFavorite(item)) {
          return const SizedBox.shrink();
        }
        final bool liked = session.isFavorite(item);
        return FushiAppleGlyphButton(
          key: const ValueKey<String>('music_lyrics_favorite'),
          icon: FushiIcons.favorite,
          selected: liked,
          tooltip: liked ? t.music_favorite_remove : t.music_favorite_add,
          glyphSize: glyph,
          extent: extent,
          onPressed: () => unawaited(_toggleFavorite(session, item)),
        );
      },
    );
  }

  /// 收藏（在线平台的「喜欢」）：只有声明了收藏能力的插件曲目才有，其余留空位
  /// 保持六格对称。
  Widget _buildFavoriteButton(
    MusicSession session,
    double icon,
    ColorScheme cs,
  ) {
    return ListenableBuilder(
      listenable: session,
      builder: (BuildContext context, _) {
        final MusicPlayItem? item = session.engine.current;
        if (item == null || !session.canFavorite(item)) {
          return const SizedBox.shrink();
        }
        final bool liked = session.isFavorite(item);
        return FushiIconButtonControl(
          key: const ValueKey<String>('music_lyrics_favorite'),
          iconSize: icon,
          tooltip: liked ? t.music_favorite_remove : t.music_favorite_add,
          onPressed: () => unawaited(_toggleFavorite(session, item)),
          icon: AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            transitionBuilder: (Widget child, Animation<double> a) =>
                ScaleTransition(scale: a, child: child),
            child: FushiIcon(
              liked
                  ? FushiIcons.filled(FushiIcons.favorite)
                  : FushiIcons.favorite,
              key: ValueKey<bool>(liked),
              color: liked ? const Color(0xFFFF4D6D) : null,
            ),
          ),
        );
      },
    );
  }

  Future<void> _toggleFavorite(MusicSession session, MusicPlayItem item) async {
    try {
      await session.toggleFavorite(item);
    } on MusicFavoriteLoginRequired catch (e) {
      final String name =
          session.favorites?.states
              .where((MusicPluginLikeState s) => s.manifest.id == e.pluginId)
              .firstOrNull
              ?.manifest
              .name ??
          e.pluginId;
      FushiToast.show(
        msg: t.music_favorite_login_required(name: name),
        severity: ToastSeverity.warning,
      );
    } on MusicFavoriteUnsupported {
      // 按钮只在能收藏时出现；竞态下插件刚被停用，静默。
    } catch (e) {
      FushiToast.show(
        msg: t.music_favorite_failed(error: musicPluginErrorText(e)),
        severity: ToastSeverity.error,
      );
    }
  }

  /// AB 循环（有逐行时间轴才有；偏移在「歌词显示」快捷面板里）；[actions] 时同一行后面接功能图标
  /// （[_buildActionRow]）。
  Widget _buildTools(BuildContext context, {bool actions = false}) {
    final bool synced = _lyrics?.timeline.isSynced ?? false;
    if (!synced) {
      return actions
          ? Center(child: _buildActionRow(context))
          : const SizedBox.shrink();
    }
    return FushiSkinSwitch(
      apple: (BuildContext context) => _buildAppleTools(context, actions),
      material: (BuildContext context) {
        return Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            // 托管播放的后端（MusicKit 等）做不了音频时间轴上的循环：不给入口。
            if (_engine.capabilities.abLoop)
              FushiIconButtonControl(
                key: const ValueKey<String>('music_lyrics_ab_loop'),
                icon: const FushiIcon(FushiIcons.repeat),
                isSelected: _loopLines != null,
                tooltip: _loopLines == null
                    ? t.music_lyrics_ab_loop_line
                    : t.music_lyrics_ab_loop_off,
                onPressed: () => unawaited(_toggleLoop()),
              ),
            // 循环开着时才出现「再加一行」（多行循环），带进出场动效。
            AnimatedSwitcher(
              duration: fushiMotionDuration(context, FushiMotion.short),
              child: _loopLines == null
                  ? const SizedBox.shrink()
                  : FushiIconButtonControl(
                      key: const ValueKey<String>(
                        'music_lyrics_ab_loop_extend',
                      ),
                      icon: const FushiIcon(FushiIcons.addCircle),
                      tooltip: t.music_lyrics_ab_loop_extend,
                      onPressed: () => unawaited(_extendLoop()),
                    ),
            ),
            if (actions) _buildActionRow(context),
          ],
        );
      },
    );
  }

  /// [_buildTools] 的 Apple 版：AB 循环（· 再加一行）是
  /// secondaryLabel 裸字形，循环开着时 label 色 + 实心字形；[actions] 时同一排接
  /// [_buildActionRow]（音量 · 音质 · 音效 · 队列）。
  Widget _buildAppleTools(BuildContext context, bool actions) {
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        if (_engine.capabilities.abLoop)
          FushiAppleGlyphButton(
            key: const ValueKey<String>('music_lyrics_ab_loop'),
            icon: FushiIcons.repeat,
            selected: _loopLines != null,
            tooltip: _loopLines == null
                ? t.music_lyrics_ab_loop_line
                : t.music_lyrics_ab_loop_off,
            extent: _kAppleToolExtent,
            onPressed: () => unawaited(_toggleLoop()),
          ),
        AnimatedSwitcher(
          duration: fushiMotionDuration(context, FushiMotion.short),
          child: _loopLines == null
              ? const SizedBox.shrink()
              : FushiAppleGlyphButton(
                  key: const ValueKey<String>('music_lyrics_ab_loop_extend'),
                  icon: FushiIcons.addCircle,
                  tooltip: t.music_lyrics_ab_loop_extend,
                  extent: _kAppleToolExtent,
                  onPressed: () => unawaited(_extendLoop()),
                ),
        ),
        if (actions) _buildActionRow(context),
      ],
    );
  }

  /// B / C 宽屏底部控件：不再画整宽的实色底板（用户 2026-10-29：「好丑」，
  /// 右侧大半截空着）。居中一列、最宽 720：波浪进度在上，按钮组居中，偏移 /
  /// AB 循环收在左侧、右侧留同宽占位让按钮组真居中；底下一层渐隐压暗保证
  /// 流体背景上的可读性。
  Widget _buildDock(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Colors.black.withValues(alpha: 0),
            Colors.black.withValues(alpha: 0.22),
          ],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _buildSeek(),
                const SizedBox(height: 6),
                Row(
                  children: <Widget>[
                    Expanded(
                      // AB 循环一行，放不下就等比缩小，不折行。
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: _buildTools(context),
                      ),
                    ),
                    _buildTransport(context),
                    // 右侧放功能行（设计稿 W1：底栏右边是音效 / 队列）。
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerEnd,
                        child: _buildActionRow(context),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 唱片布局底下的一行当前歌词（+ 下一行淡出）。没歌词时换成「纯音乐 · 找歌词」。
  Widget _buildSingleLine(BuildContext context) {
    final LyricTimeline? timeline = _timeline;
    if (timeline == null || timeline.lines.isEmpty) {
      return _buildNoLyrics(context);
    }
    return _CurrentLyricLine(
      engine: _engine,
      timeline: timeline,
      synced: timeline.isSynced,
    );
  }

  /// 没有歌词（或加载失败）：纯音乐提示 + 找歌词。
  Widget _buildNoLyrics(BuildContext context) {
    if (_loading || _searchingOnline) {
      return const FushiCircularProgressIndicator(
        key: ValueKey<String>('music_lyrics_online_searching'),
      );
    }
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      children: <Widget>[
        Text(
          _error != null ? t.music_lyrics_online_failed : t.music_lyrics_empty,
          style: context.fushiType.bodyLarge,
        ),
        FushiFilledButton.tonalIcon(
          key: const ValueKey<String>('music_lyrics_find'),
          onPressed: () => unawaited(_openPanel(_kPanelLyrics)),
          icon: const FushiIcon(FushiIcons.search),
          label: Text(t.music_lyrics_search_online),
        ),
        // 广播剧 CD 等没有歌词的本机曲目：最直接的入口是就地生成字幕。
        if (_canGenerateSubtitles)
          FushiPressScale(
            child: FushiFilledButton.tonalIcon(
              key: const ValueKey<String>('music_lyrics_generate'),
              onPressed: () => unawaited(_generateSubtitles()),
              icon: const FushiIcon(FushiIcons.subtitles),
              label: Text(t.music_subtitle_generate),
            ),
          ),
      ],
    );
  }

  /// 有 ASS 原文或 CD+G 时才有卡拉 OK 字幕页可开。
  bool get _hasKaraokeStage => _lyrics?.rawAss != null || _cdgPath != null;

  /// 这份 ASS 打开卡拉 OK 字幕页时默认走原样渲染（特效检测 + 设置项）。
  bool get _prefersOriginal =>
      _lyrics?.rawAss != null &&
      musicKaraokeDefaultOverlay(
            hasRawAss: true,
            hasEffects: _lyrics?.timeline.hasEffects ?? false,
            hasTimeline: _lyrics?.timeline.isSynced ?? false,
            preference: MusicPreferences(
              appModel.prefsRepo,
            ).musicKaraokeAssRender,
          ) ==
          MusicKaraokeOverlay.original;

  Future<void> _openKaraoke() async {
    final MusicPlayItem? item = _engine.current;
    if (item == null) return;
    await openMusicKaraokePage(
      context: context,
      track: MusicKaraokeTrack.fromPlayItem(item),
      cdgPath: _cdgPath,
    );
  }

  /// 侧边栏「歌词」面板的动作清单：来源 / 导出 / 生成字幕 / 对时，由 [_runSourceAction] 执行。
  List<FushiChoiceOption<int>> _sourceActionOptions() {
    final MusicPlayItem? item = _engine.current;
    return <FushiChoiceOption<int>>[
      FushiChoiceOption<int>(
        value: 0,
        label: t.music_lyrics_choose_source,
        icon: FushiIcons.lyrics,
        enabled: !_searchingOnline,
      ),
      FushiChoiceOption<int>(
        value: 1,
        label: t.music_lyrics_search_online,
        icon: FushiIcons.search,
        enabled: !_searchingOnline,
      ),
      if (_lyrics?.timeline.isUserEdited ?? false)
        FushiChoiceOption<int>(
          value: 2,
          label: t.music_lyrics_reset_source,
          icon: FushiIcons.undo,
        ),
      // 「导出到文件旁边」只对本机文件：网络来源 / 插件 / 服务器曲目没有可写的旁边。
      if (_lyrics != null &&
          item != null &&
          musicLyricsTrackRefOf(item).isLocalFile)
        FushiChoiceOption<int>(
          value: 3,
          label: t.music_lyrics_export_ttml,
          icon: FushiIcons.save,
        ),
      if (_canGenerateSubtitles)
        FushiChoiceOption<int>(
          value: 5,
          label: t.music_subtitle_generate,
          icon: FushiIcons.subtitles,
        ),
      // 按这首的本机转录对时间：纯文本与时间不准的都能对（拍板台 niQk_Ns4OV、vvXkGg78Ab）。
      if (musicLyricsCanAutoSync(_lyrics?.timeline))
        FushiChoiceOption<int>(
          value: 7,
          label: t.music_lyrics_auto_sync_action,
          subtitle: t.music_lyrics_auto_sync_hint,
          icon: FushiIcons.timer,
          enabled: !_autoSyncing,
        ),
      // 通用字幕工作台（歌词逐行表格 + 生成 / 对时工具 + 对时结果逐行微调）。
      if (_lyrics != null || _canGenerateSubtitles)
        FushiChoiceOption<int>(
          value: 8,
          label: t.video_subtitle_studio_title,
          icon: FushiIcons.modelTraining,
        ),
    ];
  }

  Future<void> _runSourceAction(int? choice) async {
    switch (choice) {
      case 0:
        await _chooseSource();
      case 1:
        await _searchOnline();
      case 2:
        await _resetSource();
      case 3:
        await _exportTtml();
      case 5:
        if (mounted) await _generateSubtitles();
      case 7:
        if (mounted) await _autoSyncLyrics();
      case 8:
        if (mounted) await _openSubtitleStudio();
      default:
    }
  }

  Widget _buildLyricsArea(BuildContext context, MusicPlayItem? item) {
    final MusicLyricsResolution? r = _lyrics;
    if (r == null || r.timeline.lines.isEmpty) {
      // 没歌词时歌词区只留提示与找歌词（用户 2026-11-08：歌词区再画一张唱片不合理，
      // 封面已在左半 / 封面面）。
      if (_loading) {
        return const Center(child: FushiCircularProgressIndicator());
      }
      return Center(child: _buildNoLyrics(context));
    }
    Widget view(KaraokeLyricsAppearance appearance) => KaraokeLyricsView(
      key: ValueKey<String>('karaoke_${_loadedUid}_${r.source}'),
      timeline: r.timeline,
      clock: _clock,
      playing: _engine.isPlaying,
      offsetMs: _offsetMs,
      onSeek: (int ms) => unawaited(_engine.seek(Duration(milliseconds: ms))),
      onLookup: (KaraokeLookupHit hit) => unawaited(_onLookup(hit)),
      // 与有声书歌词模式同一套手势（用户 2026-11-02「正常设计就该一点就是查词」「不要做成
      // 不同模块交互方式都不一样」）：点字查词、点行内字外跳到这一句、中键（与有声书
      // 共用「点句跳转」绑定）点行跳转；长按仍查词。
      tapLooksUp: true,
      isSeekPointer: (int buttons) =>
          isMusicLyricsSeekPointer(appModel.shortcutRegistry, buttons),
      cursor: _lookupCursor,
      appearance: appearance,
    );
    // 字幕组特效 ASS：结构化会丢特效，提示去卡拉 OK 字幕页原样渲染（§6.3）。
    // 来源自带的注音轨对不上：整首不挂（宁缺不错位），但说一句，免得用户以为这首歌本来就
    // 没注音（拍板台 left3645 方案 B）。
    final List<Widget> notices = <Widget>[
      if (_prefersOriginal)
        FushiInlineNotice(
          key: const ValueKey<String>('music_lyrics_karaoke_notice'),
          message: t.music_karaoke_effects_hint,
          icon: FushiIcons.mic,
          actions: <Widget>[
            FushiTextButton(
              key: const ValueKey<String>('music_lyrics_karaoke_notice_open'),
              onPressed: () => unawaited(_openKaraoke()),
              child: Text(t.music_karaoke_open),
            ),
          ],
        ),
      if (r.timeline.rubyDropped)
        FushiInlineNotice(
          key: const ValueKey<String>('music_lyrics_ruby_dropped_notice'),
          message: t.music_lyrics_ruby_dropped_notice,
          icon: FushiIcons.info,
        ),
    ];
    return Column(
      children: <Widget>[
        if (_searchingOnline)
          const FushiLinearProgressIndicator(
            key: ValueKey<String>('music_lyrics_online_searching'),
          ),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: context.fushiMotion.spatialDefault.curve,
          child: notices.isEmpty
              ? const SizedBox(width: double.infinity)
              : Column(
                  children: <Widget>[
                    for (final Widget notice in notices)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: notice,
                      ),
                  ],
                ),
        ),
        Expanded(
          // 用户的歌词显示偏好（字号 / 对齐 / 非当前行 / 逐字高亮 / 三条副行）叠在各设计
          // 系统的基准外观上：设置页、快捷面板改的都是这一份。
          child: FushiSkinSwitch(
            apple: (BuildContext context) => view(
              musicAppleLyricsAppearance(appleColorsOf(context)).withDisplay(
                MusicPreferences(appModel.prefsRepo).musicLyricsDisplay,
              ),
            ),
            material: (BuildContext context) => view(
              const KaraokeLyricsAppearance().withDisplay(
                MusicPreferences(appModel.prefsRepo).musicLyricsDisplay,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Apple 下播放页工具图标（偏移 / AB 循环 / 音量 / 音质 / 音效 / 队列）的命中区
/// 直径：iOS 最小触控区 44。
const double _kAppleToolExtent = 44;

/// 歌词页布局（偏好 `music_lyrics_layout`）。
enum MusicLyricsLayout {
  /// A：左封面 + 右歌词。
  split('split'),

  /// B：歌词居中 + 底部停靠条。
  stage('stage'),

  /// C：唱片 + 一行歌词。
  disc('disc');

  const MusicLyricsLayout(this.prefValue);

  final String prefValue;

  static MusicLyricsLayout fromPref(String value) =>
      MusicLyricsLayout.values
          .where((MusicLyricsLayout l) => l.prefValue == value)
          .firstOrNull ??
      MusicLyricsLayout.split;

  IconData get icon => switch (this) {
    MusicLyricsLayout.split => FushiIcons.sidebar,
    MusicLyricsLayout.stage => FushiIcons.lyrics,
    MusicLyricsLayout.disc => FushiIcons.music,
  };

  String get label => switch (this) {
    MusicLyricsLayout.split => t.music_lyrics_layout_split,
    MusicLyricsLayout.stage => t.music_lyrics_layout_stage,
    MusicLyricsLayout.disc => t.music_lyrics_layout_disc,
  };
}

/// 封套 + 唱片整组为在列里居中要往左挪的量：唱片（与封面同心、比封面小一圈，四周
/// 各缩进 [inset]）往右滑出 [slide] 后，整组外框右缘只多出 `slide - inset`（没滑过
/// 缩进时唱片还整张藏在封面范围里，外框不变），挪它的一半。唱片在封面前后不影响外框。
@visibleForTesting
double musicSleeveCenteringShift({
  required double inset,
  required double slide,
}) => math.max(0.0, slide - inset) / 2;

/// 歌词页封面：专辑材质；[compact] 是顶行小缩略图。
class _LyricsCover extends StatelessWidget {
  const _LyricsCover({
    required this.item,
    required this.size,
    this.compact = false,
    this.tilt = true,
  });

  final MusicPlayItem? item;
  final double size;
  final bool compact;

  /// 大封面跟随指针 3D 倾斜；外层已有整组倾斜（封面 + 唱片）时传 false。
  final bool tilt;

  @override
  Widget build(BuildContext context) => musicMaterialCover(
    MusicCover(
      coverPath: item?.coverPath,
      embeddedFromPath: item?.embeddedCoverPath,
      size: compact ? size : 640,
    ),
    compact: compact,
    // 播放器里的大封面跟随指针 3D 倾斜（用户 2026-10-29：「加回去」）；顶行的
    // 小封面不倾斜。
    tilt: tilt && !compact,
  );
}

/// 当前专辑的盘面扫描图：先看曲库页发布的映射（[MusicDiscArtIndex]，含标签不一致
/// 拆开的版本共用，BUG-5058），没有再按曲目所在的专辑目录现找一次（从别处直接进
/// 播放页、曲库页还没发布过时）。找到前 / 没有时 [builder] 拿到 null。
class _DiscArtLookup extends StatefulWidget {
  const _DiscArtLookup({
    required this.albumUid,
    required this.trackPath,
    required this.builder,
  });

  /// 当前曲目所属的曲库专辑（已配对设备的曲目是那台设备上的专辑，盘面图由目录发布）；插件 /
  /// 服务器曲目为 null（没有盘面图）。
  final String? albumUid;

  /// 当前曲目路径（现找盘面图用）。
  final String? trackPath;

  final Widget Function(BuildContext context, String? discArt) builder;

  @override
  State<_DiscArtLookup> createState() => _DiscArtLookupState();
}

class _DiscArtLookupState extends State<_DiscArtLookup>
    with StateResourceScope<_DiscArtLookup> {
  /// 曲库页没发布到、按曲目目录现找出的盘面图（专辑 uid → 路径；找过没有记 null）。
  final Map<String, String?> _lookedUp = <String, String?>{};

  @override
  void initState() {
    super.initState();
    listenTo(MusicDiscArtIndex.instance.albums, _onDiscArt);
    _lookUp();
  }

  void _onDiscArt() {
    if (mounted) setState(() {});
  }

  String? get _discArtPath {
    final String? album = widget.albumUid;
    if (album == null) return null;
    return MusicDiscArtIndex.instance.albums.value[album] ?? _lookedUp[album];
  }

  void _lookUp() {
    final String? album = widget.albumUid;
    final String? path = widget.trackPath;
    if (album == null ||
        path == null ||
        !isLocalMusicTrackPath(path) ||
        _lookedUp.containsKey(album) ||
        MusicDiscArtIndex.instance.albums.value.containsKey(album)) {
      return;
    }
    _lookedUp[album] = null;
    unawaited(
      MusicDiscArtIndex.instance
          .resolve(<String, List<String>>{
            album: <String>[path],
          })
          .then((Map<String, String> found) {
            final String? hit = found[album];
            if (hit == null || !mounted) return;
            setState(() => _lookedUp[album] = hit);
          }),
    );
  }

  @override
  void didUpdateWidget(_DiscArtLookup old) {
    super.didUpdateWidget(old);
    if (old.albumUid != widget.albumUid) _lookUp();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _discArtPath);
}

/// 唱片：有盘面扫描图（[discArtPath]，由 [_DiscArtLookup] 查好传进来）时转的就是
/// 那张真盘面；没有才画黑胶盘面、中央贴圆形封面（只有 C 唱片布局会走到黑胶）。
/// 播放时匀速转，暂停停在原角度。
class _SpinningDisc extends StatefulWidget {
  const _SpinningDisc({
    required this.coverPath,
    required this.embeddedFromPath,
    required this.discArtPath,
    required this.size,
    required this.spinning,
  });

  final String? coverPath;

  /// 没有 [coverPath] 时读内嵌封面的音频文件。
  final String? embeddedFromPath;

  /// 当前专辑的盘面扫描图；null 时画黑胶。
  final String? discArtPath;
  final double size;
  final bool spinning;

  @override
  State<_SpinningDisc> createState() => _SpinningDiscState();
}

class _SpinningDiscState extends State<_SpinningDisc>
    with SingleTickerProviderStateMixin {
  /// 一圈 12 秒（与设计稿一致；慢到不抢歌词的注意力）。
  late final AnimationController _turn = AnimationController(
    vsync: this,
    duration: _kDiscTurnPeriod,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_SpinningDisc old) {
    super.didUpdateWidget(old);
    if (old.spinning != widget.spinning) _sync();
  }

  void _sync() {
    final bool motion = fushiMotionEnabled(context);
    if (widget.spinning && motion) {
      if (!_turn.isAnimating) unawaited(_turn.repeat());
    } else {
      _turn.stop();
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double size = widget.size;
    final String? discArt = widget.discArtPath;
    if (discArt != null) {
      // 真盘面：按量出的印刷区圆心转（不晃），透明边与轮毂不画扫描底板的白。
      return RepaintBoundary(
        key: const ValueKey<String>('music-player-real-disc'),
        child: SizedBox.square(
          dimension: size,
          child: MusicDiscFace(
            path: discArt,
            coverPath: widget.coverPath,
            embeddedFromPath: widget.embeddedFromPath,
            turns: _turn,
            shadows: <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.45),
                blurRadius: size * 0.1,
                offset: Offset(0, size * 0.05),
              ),
            ],
          ),
        ),
      );
    }
    // 黑胶（用户 2026-10-29：「唱片那个材质改成黑胶」）：密纹盘面 + 两道随盘面
    // 转动的扇形反光 + 中央圆形贴标（封面）+ 中心轴孔。整张一起转，反光跟着转
    // 读作「光打在转动的胶片上」。
    // 贴标约占盘面 2/3（用户 2026-10-29 参考图：封面显示大一点）。
    final double label = size * 0.66;
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.5),
                blurRadius: size * 0.1,
                offset: Offset(0, size * 0.05),
              ),
            ],
          ),
          child: RotationTransition(
            turns: _turn,
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                const Positioned.fill(
                  child: CustomPaint(painter: _VinylPainter()),
                ),
                ClipOval(
                  child: SizedBox.square(
                    dimension: label,
                    child: MusicCover(
                      coverPath: widget.coverPath,
                      embeddedFromPath: widget.embeddedFromPath,
                      size: label,
                      borderRadius: BorderRadius.zero,
                    ),
                  ),
                ),
                // 中心轴孔。
                Container(
                  width: size * 0.028,
                  height: size * 0.028,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: Color(0xFF0B0B0D),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 黑胶盘面：近黑底、一圈圈细密纹（亮暗交替的同心圆）、外缘一道唇边、贴标外
/// 一圈无纹带，再叠两道对角的扇形反光（SweepGradient）。
class _VinylPainter extends CustomPainter {
  const _VinylPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final Offset c = size.center(Offset.zero);
    final double r = size.shortestSide / 2;
    canvas.drawCircle(c, r, Paint()..color = const Color(0xFF121214));
    // 密纹：从贴标外的无纹带到外缘唇边。
    final Paint groove = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;
    final double inner = r * 0.69;
    final double outer = r * 0.955;
    int i = 0;
    for (double rr = inner; rr < outer; rr += 1.6, i++) {
      groove.color = i.isEven
          ? const Color(0x14FFFFFF)
          : const Color(0x22000000);
      canvas.drawCircle(c, rr, groove);
    }
    // 几道较宽的「曲间空隙」。
    final Paint gap = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..color = const Color(0xFF0A0A0B);
    for (final double f in <double>[0.76, 0.85, 0.92]) {
      canvas.drawCircle(c, r * f, gap);
    }
    // 外缘唇边。
    canvas.drawCircle(
      c,
      r * 0.985,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * 0.03
        ..color = const Color(0xFF1B1B1E),
    );
    // 扇形反光：两道对角的亮楔。
    final Rect box = Rect.fromCircle(center: c, radius: r);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = const SweepGradient(
          colors: <Color>[
            Color(0x00FFFFFF),
            Color(0x2EFFFFFF),
            Color(0x00FFFFFF),
            Color(0x00FFFFFF),
            Color(0x24FFFFFF),
            Color(0x00FFFFFF),
            Color(0x00FFFFFF),
          ],
          stops: <double>[0.02, 0.1, 0.18, 0.52, 0.6, 0.68, 1],
        ).createShader(box),
    );
  }

  @override
  bool shouldRepaint(covariant _VinylPainter oldDelegate) => false;
}

/// 唱片布局底下的一行当前歌词 + 淡出的下一行；只这一小块跟着播放位置重建。
class _CurrentLyricLine extends StatelessWidget {
  const _CurrentLyricLine({
    required this.engine,
    required this.timeline,
    required this.synced,
  });

  final MusicPlayerEngine engine;
  final LyricTimeline timeline;
  final bool synced;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: engine,
      builder: (BuildContext context, _) {
        final int cur = synced
            ? musicLyricCurrentLine(timeline, engine.position.inMilliseconds)
            : 0;
        final int i = cur < 0 ? 0 : cur;
        final LyricLine line = timeline.lines[i];
        final LyricLine? next = i + 1 < timeline.lines.length
            ? timeline.lines[i + 1]
            : null;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.medium),
            child: Column(
              key: ValueKey<int>(i),
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  line.text,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: context.fushiType.headlineMedium.copyWith(
                    fontWeight: FontWeight.w800,
                    color: cur < 0 ? cs.onSurfaceVariant : cs.onSurface,
                  ),
                ),
                if (line.translations.isNotEmpty)
                  Text(
                    line.translations.first.text,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.fushiType.bodyLarge.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                if (next != null && synced)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      next.text,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.fushiType.titleMedium.copyWith(
                        color: cs.onSurface.withValues(alpha: 0.4),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 可点的一段文字：悬停加下划线、鼠标变手形；[onTap] 为 null 时就是普通文字。
class _LinkText extends StatefulWidget {
  const _LinkText({
    super.key,
    required this.text,
    required this.style,
    required this.onTap,
  });

  final String text;
  final TextStyle style;
  final VoidCallback? onTap;

  @override
  State<_LinkText> createState() => _LinkTextState();
}

class _LinkTextState extends State<_LinkText> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final Widget text = Text(
      widget.text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: _hover
          ? widget.style.copyWith(
              decoration: TextDecoration.underline,
              decorationColor: widget.style.color,
            )
          : widget.style,
    );
    final VoidCallback? onTap = widget.onTap;
    if (onTap == null) return text;
    return Semantics(
      link: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: text,
        ),
      ),
    );
  }
}

/// 把歌词页登记成桌面自绘顶栏的沉浸页（见 [FushiTitleBarColorScope]）；在封面
/// 主题之下取色。
class _TitleBarScope extends StatelessWidget {
  const _TitleBarScope({required this.black, required this.child});

  /// 纯画面 MV：整页垫黑，不是封面主题的表面色。
  final bool black;
  final Widget child;

  @override
  Widget build(BuildContext context) => FushiTitleBarColorScope(
    colors: fushiTitleBarColorsOn(
      black ? Colors.black : Theme.of(context).colorScheme.surface,
    ),
    // 顶栏（返回 / 动作组）常驻，版面经 SafeArea 把标题行那一条让给背景：标题行
    // 是隐形拖动条——始终可拖窗口 / 双击最大化，窗口按钮指针进入才淡入
    // （BUG-4115；不表态时只能靠窗口最顶边 8px 停留浮出，那 8px 在 Windows
    // 窗口化时压着 resize 把手）。
    child: FushiTitleBarDragBandScope(child: child),
  );
}

/// 书写系统 → 界面名（选来源 / 在线搜索候选列表用来区分原文版与罗马音 / 翻译版）。
String musicLyricsScriptLabel(LyricsScript script) => switch (script) {
  LyricsScript.kana => t.music_lyrics_script_kana,
  LyricsScript.han => t.music_lyrics_script_han,
  LyricsScript.hangul => t.music_lyrics_script_hangul,
  LyricsScript.latin => t.music_lyrics_script_latin,
};

/// 候选列表的副标题：格式（· 时间精度）· 正文书写系统（判不出时省略）。
String musicLyricsCandidateSubtitle(
  MusicLyricsCandidate c, {
  bool withTiming = false,
}) {
  final LyricsScript? script = c.script;
  return <String>[
    c.format,
    if (withTiming) c.timeline.timingQuality.dbName,
    if (script != null) musicLyricsScriptLabel(script),
  ].join(' · ');
}

/// 唱片转一圈 12 秒（与设计稿一致；慢到不抢歌词的注意力）。repeat 只在
/// [fushiMotionEnabled] 时启动。
const Duration _kDiscTurnPeriod = Duration(seconds: 12);
