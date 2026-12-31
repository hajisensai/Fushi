import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Rect, Size;

import 'package:flutter/foundation.dart';
import 'package:fushi/src/media/video/video_asbplayer_config.dart';
import 'package:fushi/src/diagnostics/video_diag_log.dart';
import 'package:fushi/src/diagnostics/video_diag_stats.dart';
import 'package:fushi/src/media/playback/starts_playback.dart';
import 'package:fushi/src/media/range_playback.dart';
import 'package:fushi/src/media/source_library/source_folder_access.dart';
import 'package:fushi/src/media/video/video_black_flicker_detector.dart';
import 'package:fushi/src/media/video/video_chapter.dart';
import 'package:fushi/src/media/video/video_audio_output_recovery.dart';
import 'package:fushi/src/media/video/coalesced_rereader.dart';
import 'package:fushi/src/media/video/video_disc_menu.dart';
import 'package:fushi/src/restricted/disc_decryption_feature.dart';
import 'package:fushi/src/media/video/bluray_java_runtime.dart';
import 'package:fushi/src/media/video/disc/remote_disc_menu_source.dart';
import 'package:fushi/src/media/video/video_episode_start_policy.dart';
import 'package:fushi/src/media/video/video_resume.dart';
import 'package:fushi/src/media/video/video_external_audio_tracks.dart';
import 'package:fushi/src/media/video/video_local_sidecar_audio.dart';
import 'package:fushi/src/storage/app_storage_areas.dart' show AppStorageArea;
import 'package:fushi_engine/foundation/engine_paths.dart'
    show appScratchDirectory;
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoExternalAudioTrack;
import 'package:fushi/src/startup/media_handle_registry.dart';
import 'package:fushi/src/media/video/video_lua_script_manager.dart';
import 'package:fushi/src/media/video/video_hdr_output.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart';
import 'package:fushi/src/media/video/video_playable_end.dart';
import 'package:fushi/src/media/video/mpv_cache_snapshot.dart';
import 'package:fushi/src/media/video/native_frame_capture.dart';
import 'package:fushi/src/media/video/native_seek_event_source.dart';
import 'package:fushi/src/media/video/raw_video_frame.dart';
import 'package:fushi/src/media/video/seek_tracker.dart';
import 'package:fushi_engine/media/image_kernels.dart'
    show decodeOcrRgbaImageNative;
import 'package:fushi_engine/ocr/ocr_types.dart' show OcrRgbaImage;
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show CachedMediaSnapshot;
import 'package:fushi_engine/media/video/bitmap_subtitle/bitmap_subtitle_track.dart'
    show bitmapSubtitleTrackHeaderPath;
import 'package:fushi_engine/media/video/bitmap_subtitle/bitmap_subtitle_cue.dart'
    show BitmapSubtitleCue;
import 'package:fushi_engine/media/video/bitmap_subtitle/graphic_subtitle_track_extract.dart'
    show extractGraphicSubtitleTrack, readGraphicSubtitleTrackInBackground;
import 'package:fushi/src/media/video/bilingual_cue_split.dart';
import 'package:fushi/src/media/video/player_decoded_subtitle_cues.dart';
import 'package:fushi_engine/media/video/subtitle/bilingual_line_layout.dart'
    show BilingualLineLayout;
import 'package:fushi/src/media/video/subtitle_text_override.dart';
import 'package:fushi/src/media/video/subtitle_track_pick.dart';
import 'package:fushi/src/media/video/video_graphic_subtitle_regions.dart';
import 'package:fushi/src/media/video/video_playback_source.dart';
import 'package:fushi/src/media/video/video_shader_manager.dart';
import 'package:fushi/src/media/video/video_subtitle_track_texts.dart'
    as subtitle_track_texts;
import 'package:fushi_anki/fushi_anki_core.dart' show SubtitleTrackTexts;
import 'package:fushi/src/media/video/web_video_platform_player.dart';
import 'package:fushi_engine/media/metadata/credential_redaction.dart'
    show redactCredentialsInText;
import 'package:fushi_engine/media/media_extensions.dart'
    show isAudioOnlyMediaPath;
import 'package:fushi_engine/media/video/bluray/aacs_media_session.dart';
import 'package:fushi_engine/media/video/bluray/bluray_encryption.dart';
import 'package:fushi_engine/media/video/bluray/bluray_menu_info.dart';
import 'package:fushi_engine/media/video/bluray/bluray_playlist.dart';
import 'package:fushi_engine/media/video/bluray/bluray_remote_title.dart';
import 'package:fushi_engine/media/video/bluray/bluray_source.dart';
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show discRootForMemberPath;
import 'package:fushi_engine/media/video/dvd/dvd_title_path.dart'
    show dvdPlaybackUriForTitlePath, dvdTitlePath, isDvdTitlePath;
import 'package:fushi_engine/media/media_playback_activity.dart';
import 'package:fushi_engine/media/video/video_subtitle_source.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/net/app_native_proxy.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;

// VideoChapter 搬到了叶子文件 video_chapter.dart；这里再导出，原有 import 不用改。
export 'package:fushi/src/media/video/video_chapter.dart';

part 'video_disc_menu.part.dart';
part 'video_graphic_subtitle_timing.part.dart';

@visibleForTesting
String mediaUriForVideoPath(String path, {bool? windows}) {
  final Uri? uri = Uri.tryParse(path);
  if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
    return uri.toString();
  }
  // Windows 网络共享（SMB / NAS 的 `\\server\share\…`）必须以裸路径交给
  // media_kit，不能包成 file URI：`File(path).uri` 产出 `file:///server/share/…`
  // （主机名降成了第一段路径），media_kit 的 uri_parser 再把它还原成
  // `\server\share\…`、`addPrefix` 又补上 `\\?\` → 指向本机当前盘根下一个不存在
  // 的目录，libmpv 报 Invalid argument，页面 15 秒后判「打不开」。即便写成
  // `file://server/share/…`，uri_parser 也会先把它改成三斜杠，同样丢主机。
  // 裸 UNC 路径则被 uri_parser 归一成 `//server/share/…`、`addPrefix` 认出网络前缀
  // 还原为 `\\server\share\…`（不加 `\\?\`），libmpv 能直接打开。
  if (isWindowsUncPath(path, windows: windows ?? Platform.isWindows)) {
    return path;
  }
  return File(path).uri.toString();
}

/// [path] 是否 Windows UNC 网络路径（`\\server\share\…` 或 `//server/share/…`）。
/// `\\?\` / `\\.\` 设备命名空间路径不算——它们不是网络共享。非 Windows 恒 false。
@visibleForTesting
bool isWindowsUncPath(String path, {required bool windows}) {
  if (!windows || path.length < 3) return false;
  final String head = path.substring(0, 2);
  if (head != r'\\' && head != '//') return false;
  final String third = path[2];
  return third != '?' && third != '.' && third != r'\' && third != '/';
}

/// 字幕调轴：把播放位置 [posMs] 按字幕偏移 [delayMs] 平移成「查 cue 用的等效位置」。
///
/// 正 [delayMs]＝画面/音频先于文字（字幕显得早了）→ 往回拨位置，让字幕晚出现（整体延后）；
/// 负 [delayMs]＝字幕晚于画面 → 往前拨位置，让字幕提前。下界 clamp 到 0（位置不为负）。
/// 纯函数，无副作用，是 [VideoPlayerController.updateCueForPosition] 与单测的共享真相源。
int effectiveSubtitlePositionMs(int posMs, int delayMs) =>
    (posMs - delayMs).clamp(0, 1 << 30);

/// 把 libmpv `chapter-list` 整份读出的字符串解析成 [VideoChapter] 列表。纯函数。
///
/// media_kit 按字符串读属性（`mpv_get_property_async` + `MPV_FORMAT_STRING`）；
/// `chapter-list` 是 node 数组，libmpv 把它序列化成 JSON（与 `track-list`、
/// `demuxer-cache-state` 同一条转换，见 [playableEndMicrosFromTrackList] /
/// [parseMpvSeekableRanges]）：`[{"title":"Chapter 01","time":0.000000},…]`，
/// `title` 可能缺省，`time` 是起点**秒**（浮点）。一次读完，不再逐条读
/// `chapter-list/count` + 每章 `title` / `time`（2N+1 次串行往返，c32 video-36a）。
///
/// 读不到（空串）/ 不是 JSON 数组 / 无章节都返回空列表。时间秒 → 毫秒，负值 / 非法
/// clamp 到 0；`index` 按数组下标（libmpv `chapter` 属性同一口径）。
List<VideoChapter> parseChapterListJson(String raw) {
  final String text = raw.trim();
  if (text.isEmpty) return const <VideoChapter>[];
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    return const <VideoChapter>[];
  }
  if (decoded is! List) return const <VideoChapter>[];
  final List<VideoChapter> chapters = <VideoChapter>[];
  for (int i = 0; i < decoded.length; i++) {
    final Object? item = decoded[i];
    final Object? title = item is Map ? item['title'] : null;
    final Object? time = item is Map ? item['time'] : null;
    final int ms = time is num && time.isFinite ? (time * 1000).round() : 0;
    chapters.add(
      VideoChapter(
        index: i,
        title: title is String ? title : '',
        start: Duration(milliseconds: ms < 0 ? 0 : ms),
      ),
    );
  }
  return chapters;
}

/// 纯函数：「上/下一章」目标章节下标决策（[VideoPlayerController.nextChapter] /
/// [VideoPlayerController.previousChapter] 用，抽出便于单测）。
///
/// [chapterCount] 为章节总数；[currentIndex] 为当前 `chapter`（libmpv 在首章之前可能
/// 返回 -1）；[forward] 为 true 取下一章、false 取上一章。
/// - 无章节（count <= 0）：返回 null（no-op）。
/// - forward：当前下标 + 1，越过末章返回 null（已在末章，不前进越界）；
///   currentIndex < 0（首章之前）时落首章（0）。
/// - backward：当前下标 - 1，早于首章返回 null（已在首章 / 首章之前，不后退越界）。
int? adjacentChapterIndex({
  required int chapterCount,
  required int currentIndex,
  required bool forward,
}) {
  if (chapterCount <= 0) return null;
  if (forward) {
    final int next = currentIndex < 0 ? 0 : currentIndex + 1;
    return next >= chapterCount ? null : next;
  }
  final int prev = currentIndex - 1;
  return prev < 0 ? null : prev;
}

/// 纯函数：按播放位置 [posMs] 求所在章节下标（起点 <= 位置的最后一章）。
/// 空列表 / 早于首章起点返回 -1。要求 [chapters] 按 [VideoChapter.start] 升序
/// （[parseChapterListJson] / libmpv `chapter-list` 天然升序）。章节面板高亮当前章用。
int chapterIndexForPositionIn(List<VideoChapter> chapters, int posMs) {
  int result = -1;
  for (int i = 0; i < chapters.length; i++) {
    if (chapters[i].start.inMilliseconds <= posMs) {
      result = i;
    } else {
      break;
    }
  }
  return result;
}

/// 视频播放控制器：用 media_kit 播放视频，并按字幕 cue 做 125ms 同步高亮。
///
/// cue 选择语义大体照搬有声书 [AudiobookPlayerController] 的 `_updateCurrentCue`：
/// endMs 闭区间、同句不重复 [notifyListeners]、delayMs 扣减位置。**关键差异**：
/// gap（[JsonAlignmentParser.findCueIndex] 返回 -1）时有声书保留上一句正文高亮，
/// 而视频底部字幕 overlay 必须清空——真实字幕在时间窗结束后就该消失（BUG-074）。
///
/// 与有声书的关键差异：位置来源不是 just_audio 的 positionStream，而是
/// [Timer.periodic]（125ms）读 `player.state.position`；播放后端是 media_kit
/// [Player]。
///
/// 设计约束（务必遵守）：
/// - [Player] / [VideoController] **延迟构造**：构造函数只初始化纯 cue 状态，
///   不 `new Player()`，因为测试宿主无 libmpv，构造即抛。真正实例化放在 [load]。
/// - cue 选择逻辑抽成可测的 [updateCueForPosition]，并经 [debugUpdateCueForPosition]
///   暴露给单测——单测只调 [setCues] + [debugUpdateCueForPosition]，不触发 Player。
/// 「发出过一次 seek」这个事实（[VideoPlayerController.latestSeekIssue]）。只能由控制器发，
/// 没有可以拿去比较的整数：要知道「这之后有没有再 seek 过」就问
/// [isLatestOf]。
final class SeekIssue {
  SeekIssue._();

  /// 这仍是 [controller] 最近一次发出的 seek（之后没有再发过）。
  bool isLatestOf(VideoPlayerController controller) =>
      identical(controller._latestSeekIssue, this);
}

class VideoPlayerController extends ChangeNotifier
    implements VideoPlaybackSource {
  VideoPlayerController() {
    _live.add(this);
  }

  /// 本控制器的播放会话（[MediaPlaybackActivity]）：建好即算、[dispose] 时结束。网络卷上
  /// 的整文件哈希等后台读盘据此让路，不和正在播（含暂停着）的流抢带宽（BUG-5890）。
  final void Function() _endPlaybackSession = MediaPlaybackActivity.instance
      .begin();

  /// 本进程里还没 [dispose] 的控制器（本地 libmpv 页与网页播放器页都算）。
  static final Set<VideoPlayerController> _live = <VideoPlayerController>{};

  /// 此刻有没有任何一个视频在播。后台空闲自动制卡据此不打断用户（人在看视频时
  /// 键鼠长时间不动是常态，系统空闲判据挡不住）。
  static bool get anyPlaying =>
      _live.any((VideoPlayerController c) => c.isPlaying);

  Player? _player;
  VideoController? _videoController;

  /// TODO-1212：本控制器持有的 libmpv Player 在 [MediaHandleRegistry] 的句柄释放
  /// 登记（首次建 Player 时登记，[dispose] 注销）。数据根迁移前经注册表 `await`
  /// [_releaseMediaHandles] 真放掉底层文件句柄，避免同盘 rename 撞「文件被占用」。
  MediaHandleReleaseCallback? _mediaHandleRegistration;

  List<AudioCue> _cues = <AudioCue>[];
  AudioCue? _currentCue;

  /// 主字幕的用户手改文本覆盖（反馈 gleDreKAvo / dpAsMkUjKT）。[setCues] 与 libmpv
  /// 回流的每一句都按它套一遍；页面在「视频 + 字幕源」变化时经
  /// [setCueOverrides] 换成对应那份。
  SubtitleCueOverrides _cueOverrides = SubtitleCueOverrides.empty;

  /// 当前主字幕这一份（手改字幕按它认归属，见 [SubtitleCueLayer]）。换源换新的一份。
  SubtitleCueLayer get cueLayer => _cueLayer;
  SubtitleCueLayer _cueLayer = SubtitleCueLayer();
  int _currentCueIndex = -1;

  /// [_currentCue] 上屏以来的单调时钟（[shownMsOf]）。
  final Stopwatch _currentCueShown = Stopwatch();

  /// TODO-1312：当前**主字幕**活动集（区间 [startMs,endMs] 覆盖 effective 位置的所有
  /// cue 下标，升序）。[_currentCue]/[_currentCueIndex] 仍是「代表」单条（查词锚 / 跳句
  /// / 收藏默认 / 暂停到句尾用，语义不变），本集额外承载「同一时刻重叠的多条 cue 都要
  /// 渲染」——避免越过被选那条 end 落进 gap 时 overlay 闪烁 / 只显其一（重叠 cue 都显）。
  /// [_activeCueIndices] 是下标（进 [_cues]），[setCues] 换 cue 列表时必须复位（否则旧
  /// 下标对新 [_cues] 越界）。
  List<int> _activeCueIndices = const <int>[];

  /// TODO-1312：副字幕 cue 流。与主字幕 [_cues] 独立、同一 effective 位置各自求活动集，
  /// 一起交给 Flutter overlay 多层渲染（不再走 libmpv `secondary-sid` 自渲染）——副字幕
  /// 因此也可逐字符查词。空列表 = 无副字幕。按 startMs 升序（[setSecondaryCues] 保证）。
  List<AudioCue> _secondaryCues = <AudioCue>[];

  /// 字幕源给的主字幕对白原样（没套手改、没按上下行拆），[_cues] 由它派生
  /// （[_installPrimaryCues]）。双语拆分开关换档、边播边解码补句都从它重算。
  List<AudioCue> _primarySourceCues = <AudioCue>[];

  /// 双语字幕怎么拆成主副（[setBilingualSplit]），以及这份主字幕实际按哪个版式拆着
  /// （null = 没拆：选了不拆，或不是双语）、拆分前（已套手改）的那份。
  VideoBilingualSplitMode _bilingualSplit = VideoBilingualSplitMode.none;
  BilingualLineLayout? _activeBilingualLayout;
  List<AudioCue> _bilingualInputCues = const <AudioCue>[];

  /// 从主字幕拆出来的另一行。没有另选副字幕时它就是副字幕（[_refreshSecondaryCues]）。
  List<AudioCue> _splitSecondaryCues = const <AudioCue>[];

  /// 用户另选的副字幕（文件 / 内封轨 / 站点轨）；非空时压过 [_splitSecondaryCues]。
  List<AudioCue> _chosenSecondaryCues = const <AudioCue>[];

  /// 用户把副字幕关了：拆出来的另一行也不显示。换片与重新选拆法时复位。
  bool _splitSecondaryHidden = false;

  /// 副字幕当前活动集（下标进 [_secondaryCues]，升序）。[setSecondaryCues] /
  /// [clearSecondaryCues] 换列表时复位。
  List<int> _activeSecondaryCueIndices = const <int>[];

  /// 渲染专用流：ASS `\p` 矢量绘图事件（[AudioCue.isRenderOnly]，招牌白底遮罩等）。
  /// [setCues] / [setSecondaryCues] 把它们从对白流里分出来——对白流（[cues] /
  /// [currentCue] / 活动集）继续只含可读字幕，字幕列表 / 跳句 / 制卡 / 句尾暂停一概
  /// 不见绘图；overlay 另经 [activeDrawingCues] / [secondaryActiveDrawingCues] 取
  /// 同一 effective 位置在屏的绘图，与对白同一套分组 / 定位 / z 序叠画。
  List<AudioCue> _drawingCues = <AudioCue>[];
  List<int> _activeDrawingIndices = const <int>[];
  List<AudioCue> _secondaryDrawingCues = <AudioCue>[];
  List<int> _activeSecondaryDrawingIndices = const <int>[];

  /// 最近一次「主动跳转」([skipToCue]) 的目标 cue 下标；无主动跳转待落地时为 null。
  ///
  /// **修 TODO-565 字幕列表点击高亮 off-by-one。** 高亮真相源是「实时 position 经
  /// [JsonAlignmentParser.findCueIndex] 反推」（TODO-410 无状态推导）。但 BUG-259 的
  /// 前导余量（[kCueSeekPreRollMs]）故意把 [skipToCue] 的 seek 落点偏到目标句**之前**
  /// （`cue.startMs - 180ms`）以吸收关键帧吸附——听感对，但 seek 刚落地、position 还停
  /// 在 `[startMs-preRoll, startMs)` 这段 preRoll 引导窗口里时，[findCueIndex] 据实际
  /// 位置正确地报「在上一句区间 / gap」，于是高亮先闪上一句（N-1）才在 ~180ms 后随播放
  /// 自然进入目标句变 N，用户点第 N 行看到的就是「高亮上一句」。
  ///
  /// 修法不是绕过 preRoll（听感需要它），而是把「主动跳转目标」这个**已知事实**记下来：
  /// 在 [_syncCueForPosition] 里，当 position 仍落在目标句的 preRoll 引导窗口内时，把命中
  /// 下标 snap 回目标句；position 自然进入目标句、越过它、或被另一次跳转/seek 改写时清空，
  /// 之后恢复纯位置推导。只影响「点列表/上下句跳转后那一瞬」，不碰连续播放的自动跟随。
  int? _seekTargetCueIndex;

  /// 在途 seek 的唯一记账处（见 [SeekTracker]）。
  ///
  /// media_kit 的 `player.state.position` 不随 seek 同步更新，暂停态更是长时间停在
  /// 跳转前的旧位置。需要「seek 落地了没有」的地方都读这一条在途记录：
  ///
  /// - 字幕活动集 / 字幕时钟：普通 seek 在途时按目标位置算（[SeekTracker.reconcile]），
  ///   旧字幕不会被滞后的旧位置反复确认（BUG-796 / BUG-3313）；
  /// - 跳句高亮：[skipToCue] 的 seek 在途时 [_seekTargetCueIndex] 快照一直保留，落地后才按
  ///   几何清（TODO-565 / BUG-378 / BUG-3488）；
  /// - [resumePositionMs]：按当前位置重开流（换画质 / 换音轨）取在途目标（BUG-2731）；
  /// - 进度写入：恢复上次进度的 seek 在途时不写（BUG-179 / BUG-1288）。
  ///
  /// 落地与否由后端自己的事件说了算（[_bindSeekEvents]）：libmpv 是事件队列里的
  /// `MPV_EVENT_PLAYBACK_RESTART`，网页后端是站点 `<video>` 的 seek 回执。没有拍数配额，
  /// 也不从轮询到的位置去猜：卡在缓冲、暂停着等，都一直算在途；被拒 / 换片则立刻放手。
  late final SeekTracker _seekTracker = SeekTracker(
    livePositionMs: () => _livePosition,
  );

  /// 播放器适配边界：实时位置 [positionMs] 以 [LivePositionMs] 交给 [_seekTracker]，
  /// 对外的最佳已知位置（[resumePositionMs] / [subtitleClockMs] …）都是
  /// [BestKnownPositionMs]，两者之间写不出比较。
  LivePositionMs? get _livePosition {
    final int? pos = positionMs;
    return pos == null ? null : LivePositionMs(pos);
  }

  StreamSubscription<SeekSettlement>? _seekSettledSub;
  StreamSubscription<SeekBackendEvent>? _seekEventsSub;
  Player? _seekEventsPlayer;

  /// 会回报 seek 收场的后端（[_bindSeekEvents] / [bindSeekBackend] 挂上）。没有它就
  /// 不登记在途记录——没人能让它收场（未 [load] 的控制器、不回报的后端都一样）。
  SeekEventSource? _seekBackend;

  final StreamController<void> _framePresented =
      StreamController<void>.broadcast(sync: true);

  /// 最近一次发出的 seek（[seekMs] / [notifyExternalSeek] / [skipToCue] 等全部入口各发
  /// 一个新的 [SeekIssue]）。
  SeekIssue _latestSeekIssue = SeekIssue._();

  /// 音画延迟（毫秒）：正值表示"视频比文字先播"，查 cue 时把位置往回拨。
  int _delayMs = 0;

  /// 副字幕独立调轴（毫秒，TODO-2837 主副字幕分开调轴）。**null = 未单独设置 =
  /// 跟随 [_delayMs]**（与历史「主副共用一个 offset」行为一致）；非 null = 副字幕
  /// cue 流按此值独立求活动集（主副字幕轴不同源时各调各的）。副字幕恒为 Dart 文本
  /// cue 流（无图形轨形态），不涉及 libmpv `sub-delay`。
  int? _secondaryDelayMs;

  /// 当前字幕是否走 libmpv 画面渲染的**图形内封轨**（PGS/DVD 等位图，
  /// [selectEmbeddedGraphicTrack]）。图形字幕没有文本 cue，[_delayMs] 的 Dart 侧 cue
  /// 偏移对它无效，调轴必须下发到 libmpv `sub-delay`（BUG-301）。
  ///
  /// 仅 [selectEmbeddedGraphicTrack] 选轨成功置 true；[setCues]（非空文本 cue）/
  /// [selectSubtitleTrack]（关字幕 `no()`）/ [load]（换片复位）置 false。不用
  /// `_cues.isEmpty` 推断——图形轨与「无字幕的 OP 段」都是空 cue，会误判。
  bool _graphicSubtitleActive = false;

  /// 最近一次 [selectEmbeddedGraphicTrack] 选中的轨（去 auto/no 后的序号 + mpv codec）。
  /// 只在 [_graphicSubtitleActive] 为 true 时有意义，见 [activeGraphicSubtitleTrack]。
  int? _graphicSubtitleStreamIndex;
  String? _graphicSubtitleCodec;

  /// 最近一次图形轨选中时的原盘标题代次（[_discTitleGeneration]）。重新选同一条轨
  /// 要靠它确认「还是同一个标题上的同一条轨」，见 [selectEmbeddedGraphicTrack]。
  int? _graphicSubtitleDiscGeneration;

  /// 图形字幕此刻在 libmpv 上是否可见（`sub-visibility`）。只有「隐藏」遮蔽态会把它
  /// 关掉（[setGraphicSubtitleVisible]）；选图形轨时恒打开。
  bool _graphicSubtitleVisible = true;

  /// BUG-3319：最近一次 [currentGraphicSubtitleCue] 产出的图形字幕锚点 cue。它不在
  /// [cues] / [secondaryCues] 任一条流里，[cueStreamOwning] / [delayMsForCue] 按身份
  /// 认出它，给出「它自成一条流、走主轨调轴」的口径（libmpv `sub-delay` = [_delayMs]）。
  AudioCue? _graphicAnchorCue;

  /// 图形字幕的**有效**逐句时间表（每句一个**无文字** cue，字幕文件时基，与 mpv
  /// `sub-start` 同一根轴）＝整轨抽取结果 [_graphicExtractedTimingCues] 与边播边记
  /// [_graphicLiveTimingCues] 的合并（[mergeGraphicSubtitleTimingTables]，见
  /// `video_graphic_subtitle_timing.part.dart`）。
  ///
  /// 位图字幕本身就带着每句的显示起止（PGS 显示集的 PTS），只是 libmpv 自绘、Dart
  /// 侧没有 cue；有了这张表，任何制卡入口（不只是暂停 OCR 点字）都能按播放位置
  /// 锚到那一句，裁出句子音频 / 同步片段，padding 也按真实邻句夹边。
  List<AudioCue> _graphicTimingCues = const <AudioCue>[];

  /// 整轨抽取出的时间表（本地文件 / 互联 host 整轨 / 网络流抽取）。与「模糊遮蔽」共用
  /// [graphicSubtitleRegionLoader] 的同一份结果 / 缓存。
  List<AudioCue> _graphicExtractedTimingCues = const <AudioCue>[];

  /// 边播边记的时间表：观测 mpv `sub-start` / `sub-end`，每显示一句记一句。
  List<AudioCue> _graphicLiveTimingCues = const <AudioCue>[];

  /// 边播边记里结束段还没解码（mpv 无 `sub-end`）、用了暂定时长的那句。
  AudioCue? _graphicLiveProvisionalCue;

  /// 整轨抽取的世代：每发起一次抽取 / 每次换轨换片 +1，迟到的结果按它丢弃。
  int _graphicTimingGeneration = 0;

  /// 边播边记的世代：换轨 / 换片 +1，在途采样按它丢弃。
  int _graphicLiveGeneration = 0;

  /// 挂过 `sub-start` / `sub-end` 观测的 Player（每个 Player 只挂一次）。
  Player? _graphicLiveObservedPlayer;

  bool _graphicLiveSampleRunning = false;
  bool _graphicLiveSampleAgain = false;

  /// 本次选轨由调用方显式给的整轨取数输入（互联 host 整轨）；null = 按播放源推导。
  GraphicSubtitleTimingInput? _graphicTimingInputOverride;

  /// 在途整轨抽取的取消信号（网络流抽取读整条流，换轨 / 换片 / 销毁时撤销）。
  Completer<void>? _graphicTimingCancel;

  /// 本次 [load] 自动抽内封**文本**字幕（[_loadEmbeddedSubtitleIfNeeded]）的取消信号：
  /// 换片（下一次 [load]）/ 释放媒体句柄 / 销毁时完成，撤掉本控制器对共享整轨抽取的
  /// 占用——没有别的等待方时 ffmpeg 被强杀，不在后台把旧文件读完（BUG-4838）。
  Completer<void>? _embeddedTextExtractCancel;

  void _cancelEmbeddedTextExtract() {
    final Completer<void>? cancel = _embeddedTextExtractCancel;
    _embeddedTextExtractCancel = null;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  /// 用户在字幕面板上取消「读取完整字幕」：撤掉本次 [load] 自动加载对整轨抽取的等待
  /// （与页面撤掉自己的等待一起，抽取没有别的等待方就被强杀）。已在播放器解码出字的
  /// 那条轨不受影响（[beginEmbeddedTextBridge]）。
  void cancelEmbeddedTextAutoLoadExtract() => _cancelEmbeddedTextExtract();

  /// 自动加载（[_loadEmbeddedSubtitleIfNeeded]）挑中的内封文本轨缓存未命中、开始整轨
  /// 抽取时回调（播放页据此显示「正在读取完整字幕」+ 取消入口）。这条轨此刻还没显示，不能
  /// 标成当前字幕源：等轨表的途中用户改选就作废它，见 [onEmbeddedSubtitleAutoLoadLive]。
  void Function(SubtitleSource source)? onEmbeddedSubtitleAutoLoadPending;

  /// 上面那条轨已由播放器解码顶着显示（文本桥装好、占了槽）时回调：播放页到这时才把它标成
  /// 当前字幕源。
  void Function(SubtitleSource source)? onEmbeddedSubtitleAutoLoadLive;

  /// 整轨抽取出的**位图时间表**（与 [_graphicExtractedTimingCues] 同一次结果，任何来源：
  /// 本地文件 / 网络流 / 互联 host 回传的整轨）。换轨 / 换片清空。
  final ValueNotifier<GraphicSubtitleRegionTrack?> _graphicRegionTrack =
      ValueNotifier<GraphicSubtitleRegionTrack?>(null);

  /// 当前图形轨已经到手的位图时间表（逐句起止 + 位图外包框）；还没有 / 不在图形模式为
  /// null。模糊遮蔽层据此按位图糊——互联播放时这是唯一来源：client 不许为遮蔽再整片读
  /// 流，只能用控制器已从 host 下回来的那一小份整轨（[GraphicSubtitleTimingHostTrack]）。
  ValueListenable<GraphicSubtitleRegionTrack?> get graphicSubtitleRegionTrack =>
      _graphicRegionTrack;

  /// 本次 [load] 交给播放器的原始网络流地址（交给 native 之前，未经中继改写）与
  /// 请求头；本地文件为 null / 空。网络流图形字幕整轨抽取以它为输入。
  String? _mediaUri;
  Map<String, String> _mediaHttpHeaders = const <String, String>{};

  /// 当前图形轨的逐句时间表；不在图形模式 / 两条来源都还没有句子时为空。
  List<AudioCue> get graphicSubtitleTimingCues =>
      _graphicSubtitleActive ? _graphicTimingCues : const <AudioCue>[];

  /// 远端内嵌文本轨交给 libmpv **只解码不画**、文本经 `sub-text` 回流成可点 cue
  /// （[selectEmbeddedTextTrackViaPlayer]）时的订阅。非 null = 处于该模式；
  /// [setCues]（换字幕源）/ [load] / [dispose] 时取消。
  StreamSubscription<String>? _playerDecodedTextSub;

  /// 上一句 mpv 没给 `sub-end`、用了暂定时长的 cue，等下一次字幕变化按真实位置收尾。
  AudioCue? _playerDecodedProvisionalCue;

  /// 双语拆分开着时，与 [_playerDecodedProvisionalCue] 同一句的另外几份（整句、另一行）。
  List<AudioCue> _playerDecodedProvisionalPeers = const <AudioCue>[];

  /// 副字幕版的 [_playerDecodedTextSub]（[selectEmbeddedSecondaryTextTrackViaPlayer]，
  /// libmpv `secondary-sid` 只解码不画、`secondary-sub-text` 回流成副 cue）。
  /// [setSecondaryCues] / [clearSecondaryCues] / [load] / [dispose] 时取消。
  StreamSubscription<String>? _secondaryPlayerDecodedTextSub;

  /// 副字幕版的 [_playerDecodedProvisionalCue]。
  AudioCue? _secondaryPlayerDecodedProvisionalCue;

  /// 最近一次 [setSpeed] / [load] 之倍速；player 未实例化时供 [speed] getter 回退。
  double _lastSpeed = 1.0;

  /// 最近一次 [setVolume] 请求的「可听音量」（0..[maxVolume]）；player 未实例化时供 [volume]
  /// getter 回退。**这是音量目标的单一语义**：调音量就写它，与「静音前音量」无关。
  double _lastVolume = 100.0;

  /// 进入静音那一刻捕获的「静音前音量」（0..[maxVolume]），取消静音时恢复到它。
  ///
  /// 与 [_lastVolume] 分离是 TODO-433 的根因修复：旧实现让 [_lastVolume] 同时承担
  /// 「音量目标」和「静音前音量」两种语义——静音期间任何调音量都会改写它，导致
  /// ① 静音被无意解除（[setVolume] 的 `if(_lastVolume>0)_muted=false`）、
  /// ② 取消静音恢复到被污染后的值。本字段**只在进入静音那一刻写一次**，静音期间的
  /// [setVolume] / [adjustVolume] 一律不碰它，确保取消静音必回到确定的静音前音量。
  double _volumeBeforeMute = 100.0;

  bool _muted = false;
  Future<void> Function()? _subtitleEndHoldPauseOverride;
  bool Function()? _subtitleEndHoldIsPlayingOverride;
  Future<void> Function(int positionMs)? _subtitleEndHoldSeekOverride;

  /// 测试注入：[replayCue] 的起播出口（生产为 null，走真 [play]）。无 [_player] 的
  /// 纯单测里 [play] 是 no-op，靠它断言「重播确实起播了」。
  Future<void> Function()? _replayPlayOverride;

  /// 「循环当前句」模式（Ix4j5SKUth）：开着时，**自然播放**越过当前句句尾就回到它的
  /// 句首接着播，再切一次关闭。是模式而不是「钉死某一句」：用户自己跳到别的句（上 /
  /// 下一句、点列表、拖进度条），循环的就是新进入的那句。
  final ValueNotifier<bool> _loopCurrentCue = ValueNotifier<bool>(false);

  /// 循环的武装目标：播放位置**落在句内**时记下的那句下标。只有它越过句尾才回绕。
  ///
  /// 任何一次显式 seek（[_noteSeekIssued]：[seekMs] / [_rawSeekMs] / [notifyExternalSeek]，
  /// 以及进度条开始拖动的 [clearSeekTargetSnap]）都先撤掉武装——否则从句内 seek 到句后，
  /// 下一拍「位置已越过句尾」会被误判成自然播完、把人拽回原句；回绕自己也走
  /// [skipToCue]，于是落回句首、真正进入句内才重新武装，滞后的旧位置 tick 不会连发回绕。
  int? _loopArmedCueIndex;

  /// 「循环当前句」还要回绕的次数；null = 无限循环（或循环没开）。只由 [startCueLoop]
  /// 置有限次数：每回绕一次减一，减到 0 的那次回绕同时关掉循环模式——最后一遍照常播完、
  /// 往下走（自动暂停开着时就停在这句尾，见 [_holdEnabledForCue]）。
  int? _loopRepeatsRemaining;

  /// [startCueLoop] 给的次数 N（null = 无限或循环没开），只供界面显示「×N」。
  int? _loopRepeatsChosen;

  /// 「每句播完自动暂停」（学习工具，默认关，随会话；见 [setAutoPauseAtCueEnd]）。
  /// 与一次性 [_oneShotHoldCueIndex] 走同一套句尾暂停（[_holdEnabledForCue]）。
  bool _autoPauseAtCueEnd = false;

  /// A-B 循环端点（播放器轴毫秒）。两点都有才循环；只有 A 时是「已标起点」。
  int? _abLoopAMs;
  int? _abLoopBMs;

  /// A-B 循环武装：位置落在 [A, B) 内时置位，自然播放越过 B 才回绕到 A。任何显式 seek
  /// （[_noteSeekIssued] / 进度条开始拖动 [clearSeekTargetSnap]）都撤武装——与
  /// [_loopArmedCueIndex] 同口径：用户把进度拖到 B 之后不会被拽回，回到区间内才重新生效。
  bool _abLoopArmed = false;
  int? _lastSubtitleEndPauseCueIndex;

  /// 「只播这一句就停」的一次性目标 cue 下标（[replayCue] 置，句尾停下即消耗）；
  /// null = 无一次性请求。
  ///
  /// 经 [_holdEnabledForCue] 进入句尾判定，句尾暂停的时序、seek 回句尾的落点、防重复停
  /// （[_lastSubtitleEndPauseCueIndex]）只有一套实现。
  ///
  /// **生命周期绝不能挂进 [_clearSeekTargetSnap]**（那是「主动跳转快照」的复位点）：
  /// 该方法在**自然播放越过目标句**时会被 [_applySeekTargetSnap] 自行调用，而那一刻
  /// 正是重播即将抵达句尾、最需要本字段存活的时刻——挂进去等于每次重播都在停下来
  /// 之前把自己清掉。因此只在**用户主动改变播放位置**的两个真实出口（[seekMs] /
  /// [_rawSeekMs]，后者覆盖 [skipToCue] 点别的句子）和换片换字幕（[setCues]）清。
  int? _oneShotHoldCueIndex;

  /// 「只播到这一毫秒就停」的一次性目标（播放器轴毫秒，[playRangeMs] 置，到点暂停即
  /// 消耗）；null = 无。
  ///
  /// 与 [_oneShotHoldCueIndex] 同一套生命周期（[seekMs] / [_rawSeekMs] / [setCues]
  /// 作废），但终点**不是 cue 边界**：高级制卡的试听要放的是写卡那段区间——含首尾
  /// 留白、A/V 偏移与用户的毫秒级起止微调，句尾判定接不住任意毫秒。判定点在位置
  /// 回调 [updateCueForPosition]（与句尾暂停同一个时钟），用的是调和过 seek 在途的
  /// 位置，刚 seek 回起点时滞后的旧位置不会把它误判成「已到终点」。
  ///
  /// 只经 [_endPlayRange] 作废（与 [_playRange] 一起），两者不会各走各的。
  int? _oneShotHoldUntilMs;

  /// 与 [_oneShotHoldUntilMs] 同生同灭的结果句柄：[playRangeMs] 交给调用方，这段播到
  /// 终点（[_maybeStopAtPlayRangeEnd] / 媒体播完）或被作废（seek / 换片 / 停止 / 被下一段
  /// 顶掉 / 销毁）时由 [_endPlayRange] 完成（FDN66-xurt：试听按钮据此复位）。
  RangePlayback? _playRange;

  /// [_endPlayRange] 每收尾一次就 +1：[playRangeMs] 等自己那次 seek 的时候又被作废
  /// （用户 seek / 停止 / 换片 / 销毁），据此认出来，不再起播一段已经没人要的试听。
  int _playRangeGeneration = 0;

  /// 制卡试听（[previewRangeMs]）正借着播放头：观看进度此刻实际停在哪（播放器轴毫秒）。
  /// 试听第一次挪动播放头前记下，之后再试听几次都不变；[endRangePreview] 放回去。
  ///
  /// null = 没在借，或期间用户自己定位过（[_noteSeekIssued] / [frameStep] 清掉）——播放头
  /// 现在的位置就是用户要的。借着的时候进度落库 / 上报一律用它（[_viewingPositionMs]），
  /// 试听到哪不算看到哪（拍板台 1svmxWOCYT）。
  int? _previewReturnMs;

  /// 制卡试听正借着播放头（[previewRangeMs] 到 [endRangePreview] 之间，用户没有自己定位过）：
  /// 此刻的播放 / 位置 / 播完都是试听的，不是观看的。
  bool get isRangePreviewing => _previewReturnMs != null;

  /// 正在下发试听自己的 seek：同步前缀里为真，不算用户定位（同
  /// [_automaticSubtitleEndHold] 的写法）。
  bool _previewSeekIssuing = false;

  /// 当前启用的 mpv 着色器绝对路径（[load] 复用 / [applyShaders] 实时切换）。
  List<String> _shaderPaths = <String>[];

  /// 当前 mpv 配置（[load] 复用 / [applyMpvConfig] 实时切换）。
  VideoMpvConfig _mpvConfig = VideoMpvConfig.defaults;

  /// 最近一次真正下发给 mpv 的 `audio-spdif`（null = 尚未下发）。倍速 / 音量 / 静音
  /// 变化时据此判断要不要切换直通，避免无谓地重建音频输出（[_syncAudioSpdif]）。
  String? _appliedAudioSpdif;

  /// 实际可听音量：静音时为 0（本仓静音就是把 player 音量压 0）。
  double get _outputVolume => _muted ? 0.0 : _lastVolume;

  /// 按当前倍速 / 可听音量重新判定杜比 / DTS 直通是否生效，变了才下发。
  ///
  /// 直通下 mpv 的音量 / 静音不作用于压缩码流、倍速只能整帧丢弃（见
  /// [resolveAudioSpdif]），所以倍速 ≠ 1、音量 < 100 或静音时临时改为本地解码，
  /// 回到条件内再恢复直通。用户设置 [_mpvConfig] 不动。
  Future<void> _syncAudioSpdif() async {
    final dynamic native = _player?.platform;
    if (native == null) return;
    final String next = resolveAudioSpdif(
      passthrough: _mpvConfigForCurrentSource(_mpvConfig).audioPassthrough,
      playbackSpeed: _lastSpeed,
      outputVolume: _outputVolume,
    );
    if (next == _appliedAudioSpdif) return;
    _appliedAudioSpdif = next;
    try {
      await native.setProperty('audio-spdif', next);
    } catch (_) {
      // 非 libmpv 后端：与 [applyMpvConfigToPlayer] 同口径静默跳过。
    }
  }

  Timer? _tick;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _completedSub;
  bool _completedFiredForLoad = false;
  VoidCallback? _onCompleted;

  bool _subtitleCuesLoading = false;

  /// 视频原始分辨率变化订阅（用于字幕 \pos letterbox 映射在分辨率到位后重定位）。
  StreamSubscription<int?>? _widthSub;
  StreamSubscription<int?>? _heightSub;

  // ── Windows HDR / 10-bit 输出（video_hdr_output.dart）──────────────────────
  //
  // 视频始终是 Flutter 纹理；HDR 输出只是把引擎交换链与这张纹理切到 FP16，不重建
  // Player。唯一判据在 [shouldUseHdrOutput]，四个输入分别来自：平台、用户设置
  // （[configureHdrOutput]）、显示器色彩空间（runner `displayInfo`，每次重判现读）、
  // 片源 `video-params`（[_onVideoParams]）。
  /// `video-params` 订阅：primaries / gamma 决定片源是否 HDR。
  StreamSubscription<VideoParams>? _videoParamsSub;

  /// 合成器内 HDR 是否激活：视频留在 Flutter 纹理里（FP16 extended sRGB），Flutter
  /// 自己的交换链出 FP16 scRGB（打了 `ci/patches/flutter-engine` 补丁的引擎），界面与
  /// 视频在同一张画布、同一次 present。
  final ValueNotifier<bool> hdrCompositorActive = ValueNotifier<bool>(false);

  /// 字幕 / 弹幕层要不要做 HDR 亮度归一（BUG-2951）。
  bool get hdrOutputActive => hdrCompositorActive.value;

  /// 主窗所在显示器的最近一次 runner 回报（每次重判现读）。页面据它与
  /// [hdrCompositorActive] 派生字幕 / 弹幕层的 HDR 亮度系数（[hdrGraphicsWhiteScale]）。
  final ValueNotifier<HdrDisplayInfo> hdrDisplayInfo =
      ValueNotifier<HdrDisplayInfo>(HdrDisplayInfo.unknown);

  /// 当前片源是 DV Profile 5 且本平台的纹理渲染器不会重整
  /// （[dolbyVisionColorsUnsupported]）。页面据此提示用户，BUG-2691。
  final ValueNotifier<bool> dolbyVisionColorsUnsupportedNotifier =
      ValueNotifier<bool>(false);

  /// 网络流的读取速度（bytes/s，mpv `cache-speed`：缓存层与下层 I/O 之间过去 1 秒
  /// 的吞吐）；null = 当前不是网络流 / 尚无采样。加载 overlay 与缓冲圈据此给用户
  /// 「到底在不在下」的反馈——此前裸转圈，链路停滞与慢速下载看起来一模一样。
  ///
  /// 只对网络流采样（[isNetworkSource]）：media_kit 默认开 `cache`，本地文件读盘时
  /// `cache-speed` 同样非零，不能靠「速度为 0」当本地判据。
  final ValueNotifier<double?> networkReadBytesPerSecond =
      ValueNotifier<double?>(null);

  /// 网络流已缓冲的时长（秒，mpv `demuxer-cache-duration`）；null = 非网络流 / 尚无
  /// 采样。
  ///
  /// 互联的自适应画质拿它当「带宽富余」的判据，而不是拿
  /// [networkReadBytesPerSecond]：播放器按需下载，缓冲填满后就不再全速拉流，稳态下
  /// 的读取速度≈媒体码率，看上去永远「刚好够用」，据此判富余会永远判不出来。缓冲
  /// **深度**才如实反映「拉得比放得快」。
  final ValueNotifier<double?> networkCacheSeconds = ValueNotifier<double?>(
    null,
  );

  /// 当前 [load] 的源是不是 http(s) 网络流（含互联中继的 `http://127.0.0.1`）。
  bool get isNetworkSource => _sourceIsNetwork;
  bool _sourceIsNetwork = false;

  /// 当前网络流被 libmpv 识别成 HLS（`file-format`）；由网络流采样（
  /// [_startCacheSpeedSampling]）在 open 后读出，每次 [load] 复位。决定往缓冲外
  /// seek 要不要给 demuxer 前移量（[hrSeekDemuxerOffsetForSeek]，BUG-3618）。
  bool _seekStreamIsHls = false;

  /// 最近一次采样到的 `demuxer-cache-state.seekable-ranges`（≤1 s 旧，仅 HLS 网络流采）。
  List<MpvSeekableRange> _seekableRangesSnapshot = const <MpvSeekableRange>[];

  /// 已下发给 libmpv 的 `hr-seek-demuxer-offset`（秒）；null = 本次 [load] 还没下发过
  /// （属性挂在复用的 Player 上，上一集 HLS 留下的值要在第一次 seek 前改回来）。
  double? _appliedHrSeekDemuxerOffset;

  /// `hr-seek-demuxer-offset` 写请求的代次：异步回执只在仍是最新请求时改
  /// [_appliedHrSeekDemuxerOffset]。
  int _hrSeekDemuxerOffsetGeneration = 0;

  /// [networkReadBytesPerSecond] 的 1 秒轮询；不用 `observeProperty`——换集复用同一
  /// `Player`，同名重复 observe 会抛 `Already observed`，而 mpv 该值本就是 1 秒窗口。
  Timer? _cacheSpeedTimer;
  bool _cacheSpeedSampleInFlight = false;

  /// 测试可见：模拟一次读取速度采样（widget 测试起不了 libmpv）。
  @visibleForTesting
  void debugSetNetworkReadSpeedForTesting(double? bytesPerSecond) {
    networkReadBytesPerSecond.value = bytesPerSecond;
  }

  VideoHdrOutputMode _hdrOutputMode = VideoHdrOutputMode.auto;
  bool _hdrSourceIsHdr = false;
  bool _hdrSourceIsDolbyVision = false;
  bool _sourceDolbyVisionHint = false;

  /// 已按哪种片源下发 Apple 的 `target-peak`（[resolveTextureHdrTargetPeakProperties]）。
  /// 开片按 SDR 下发并复位；`video-params` 判出 HDR 后改写。与 [_hdrSourceIsHdr] 分开
  /// 记：后者跨文件保留上次判断（Windows HDR 输出用），而开片下发的是 SDR 值。
  bool _appliedTargetPeakSourceHdr = false;
  HdrOutputChannel? _hdrOutputChannel;

  /// 重判串行链：`video-params` 会连发多次（每次解码器重配都发一次），若并发重判，
  /// 在途的进入/退出会被后来者打断。所有重判排进同一条 Future 链顺序执行，每一轮开始时
  /// 重新读状态，状态已一致就直接返回。
  Future<void> _hdrEvalChain = Future<void>.value();

  /// 引擎的 HDR 输出按窗口（view）开关，只有一份：外部打开等路径会在旧视频页仍在栈上
  /// 时新建控制器，新控制器进入 HDR 即接管，旧控制器只清自己的位；旧控制器 dispose 时
  /// 只有仍是 owner 才关引擎 HDR，否则会关掉新主人的输出。
  static VideoPlayerController? _hdrCompositorOwner;

  /// 引擎是否带合成器内 HDR（runner 解析补丁导出符号的结果，进程内不变，缓存）。
  static bool? _compositorHdrSupported;

  /// 视频纹理拒绝切 HDR 的那个 [Player]（纹理与 Player 一一对应）：只对它留在 SDR，
  /// 换片新建 Player 后重新尝试。与 [_compositorHdrSupported] 分开——那是**引擎**能力，
  /// 进程内不变；纹理失败只说明这一路输出做不到，不能把整个进程记成「不支持」。
  Player? _compositorTextureRefusedFor;

  /// 正在等纹理就绪的那个 [Player]：同一 Player 只挂一个等待（重判可能多次落进来）。
  Player? _compositorTextureAwaitedFor;

  /// 合成器内 HDR 当前下发给引擎 / 纹理 / mpv 的亮度参数；显示器变化时重下发。
  CompositorHdrTarget? _compositorTarget;

  /// TODO-1297：缓冲态变化订阅（始终挂，非诊断专用）。首开就绪判据
  /// [isReadyForFirstPaint] 依赖「缓冲结束」翻真，而缓冲结束可能不伴随宽高/播放态
  /// 变化，故单独订阅 `stream.buffering` 在其翻转时 [notifyListeners]，驱动页面
  /// 重新评估就绪并挂载 [Video]（否则只能等兜底定时器）。
  StreamSubscription<bool>? _bufferingReadySub;

  /// 中途缓冲圈该不该显示（BUG-3195）：**正在播放且在等数据**。
  ///
  /// media_kit 把 mpv 的 `core-idle` 直接当缓冲：暂停时 `core-idle` 恒为真，只是
  /// `pause()` 调用时临时屏蔽了一次。暂停状态下拖进度条跳转，seek 让 `core-idle`
  /// 落下再升起，升起那一下就被记成「缓冲中」，而暂停时它再也不会落下——画面
  /// 正中一直挂着加载圈和「0 B/s」，按播放才消失。暂停时画面不需要数据（seek 帧
  /// 出完就是静止画面），所以缓冲圈只在 [Player] 正在播放时才算数；继续播放后若
  /// 真缺数据，`core-idle` / `paused-for-cache` 照常把它点亮。
  final ValueNotifier<bool> bufferingIndicatorVisible = ValueNotifier<bool>(
    false,
  );
  StreamSubscription<bool>? _bufferingIndicatorSub;
  StreamSubscription<bool>? _playingIndicatorSub;

  /// 播放位置的事件源（毫秒，与 [positionMs] 同值）：见 [positionMsListenable]。
  final ValueNotifier<int?> _positionMsNotifier = ValueNotifier<int?>(null);
  bool _positionMsNotifierDisposed = false;
  StreamSubscription<Duration>? _positionSub;

  /// [positionMs] 变化的推送源：真 [Player] 跟 media_kit `stream.position`（libmpv
  /// `time-pos` 事件），网页播放器跟 [applyExternalPlaybackState] 注入，蓝光导航跟
  /// 导航态采样，测试覆盖跟 [debugSetPositionForTesting]。值恒等于此刻的
  /// [positionMs]（同值不重复通知）。
  ///
  /// 给要显示连续位置的 UI（折叠屏桌面姿态面板等）订阅，替代各自起定时器轮询
  /// [positionMs]——[ChangeNotifier] 本身只在 cue / 播放态变化时通知，不管位置。
  ValueListenable<int?> get positionMsListenable => _positionMsNotifier;

  /// 把此刻的 [positionMs] 发布到 [positionMsListenable]。
  void _publishPosition() {
    if (_positionMsNotifierDisposed) return;
    _positionMsNotifier.value = positionMs;
  }

  /// **纯函数**：缓冲圈显示判据（见 [bufferingIndicatorVisible]）。
  @visibleForTesting
  static bool shouldShowBufferingIndicator({
    required bool buffering,
    required bool playing,
  }) => buffering && playing;

  void _syncBufferingIndicator(Player player) {
    bufferingIndicatorVisible.value = shouldShowBufferingIndicator(
      buffering: player.state.buffering,
      playing: player.state.playing,
    );
  }

  /// 媒体时长首次就绪订阅：duration > 0 是 media_kit/libmpv 已解析媒体头的真实信号。
  /// 章节读取和进度条章节刻度都依赖这个信号，而不是 open() 返回后的时间猜测。
  StreamSubscription<Duration>? _durationReadySub;

  /// 慢网络流起播延迟恢复订阅（BUG-6246）：[_waitUntilSeekable] 超时后仍为 duration == 0
  /// 时保留 `start` 与在途恢复守护，待首个非零 duration 到来再复位 `start` 并复核对齐。
  StreamSubscription<Duration>? _deferredRestoreSub;

  /// 当前复用的 libmpv 实例上是否仍有未复位的全局 `start` 选项（BUG-6246）。
  /// 慢流在 duration 到位前被换集（新集从头起播）时，靠它确保新 open 前一定清掉旧 `start`。
  bool _mpvStartOptionArmed = false;

  /// 最近一次显式 seek 的目标（毫秒，只进 EOF 诊断日志，见 [_logEndOfFile]）。
  SeekTargetMs? _lastSeekTargetForDiag;

  /// 本次 load 的「可达末尾」时长修正（容器时长比音视频轨长时生效，见
  /// [VideoPlayableEndCorrection]）。换集 / 销毁时 dispose，不能盖到下一集的时长上。
  VideoPlayableEndCorrection? _playableEndCorrection;

  /// BUG-739：当前音频输出设备变化订阅。libmpv `audio-device=auto` 在 OS 输出设备
  /// 切换时重建 ao，其软件 `volume` 属性可能被重置/衰减，media_kit 被动把降低值镜像
  /// 进 `state.volume`（[volume] getter 的真值来源）——反复切换设备使视频音量逐步变小
  /// 甚至归零。app 只在 [load] 与用户操作时下发音量、之后从不回补，故必须在设备切换后
  /// 把「音量目标」([_lastVolume] / 静音态) 重新下发（查词音频每次播放都重设绝对音量，
  /// 天然免疫）。**随 [Player] 生命周期挂一次**（首次建 Player 时挂、[dispose] 取消），
  /// 不随换集重挂——`stream.audioDevice` 在 media_kit 内部 `distinct` 去重，首个事件
  /// 回补当前 [_lastVolume]（默认 100）无害，[load] 随后会再设一次。
  StreamSubscription<AudioDevice>? _audioDeviceSub;

  /// BUG-3767：音频输出丢失后的自动恢复（见 [VideoAudioOutputRecovery]）。mpv 在音频
  /// 设备打不开时取消选中音轨、之后再也不选回来；这里按退避重选音轨直到 ao 建起来。
  /// 随 load 重置，随 Player 销毁停止。
  late final VideoAudioOutputRecovery _audioOutputRecovery =
      VideoAudioOutputRecovery(
        reselectAudio: _reselectAudioAfterOutputLoss,
        log: (String message) =>
            videoDiag(VideoDiagCategory.video, VideoDiagLevel.info, message),
      );

  /// BUG-3767：系统音频设备列表变化订阅（mpv `audio-device-list`，wasapi 热插拔通知）。
  /// 设备回来了的最强信号，喂给 [_audioOutputRecovery] 立即重试。与 [_audioDeviceSub]
  /// 同为 Player 作用域。
  StreamSubscription<List<AudioDevice>>? _audioDevicesSub;

  /// 写回 `aid` 后等多久再读 `current-ao` 判定恢复与否：成功时 ao 初始化只要几十毫秒，
  /// 失败时 wasapi 自己的重试要一两秒才放弃。
  static const Duration _audioRecoveryVerifyDelay = Duration(
    milliseconds: 1500,
  );

  /// [_audioOutputRecovery] 的一次尝试，见 [reselectAudioAfterOutputLoss]。
  Future<VideoAudioRecoveryAttempt> _reselectAudioAfterOutputLoss() async {
    final Player? player = _player;
    if (player == null || _webBackend) {
      return VideoAudioRecoveryAttempt.abandoned;
    }
    final int loadToken = _loadToken;
    return reselectAudioAfterOutputLoss(
      player,
      isCurrent: () => _isCurrentLoad(player, loadToken),
    );
  }

  /// BUG-3767：mpv 的音轨仍处于被取消选中（`aid=no`）时写回丢失前在放的那条
  /// （[videoAudioRecoveryTargetAid]），随后以 `current-ao` 非空为恢复判据。每个
  /// await 后都问 [isCurrent]（player identity + loadToken 双判据，与本文件其它原生
  /// 下发一致，防 UAF / 写到下一集）。`aid` 不是 `no` 时不写，只读判据——旧片迟到的
  /// 丢失错误不会切掉新片正在放的音轨。
  @visibleForTesting
  static Future<VideoAudioRecoveryAttempt> reselectAudioAfterOutputLoss(
    Player player, {
    required bool Function() isCurrent,
    Duration verifyDelay = _audioRecoveryVerifyDelay,
  }) async {
    final dynamic native = player.platform;
    if (native == null) return VideoAudioRecoveryAttempt.abandoned;
    final String? target = videoAudioRecoveryTargetAid(
      player.state.track.audio.id,
      player.state.tracks.audio,
    );
    if (target == null) return VideoAudioRecoveryAttempt.abandoned;
    final String aid = (await native.getPropertyAsync('aid')).toString();
    if (!isCurrent()) return VideoAudioRecoveryAttempt.abandoned;
    if (aid.trim() == 'no') {
      await native.setProperty('aid', target);
      await Future<void>.delayed(verifyDelay);
      if (!isCurrent()) return VideoAudioRecoveryAttempt.abandoned;
    }
    final String ao = (await native.getPropertyAsync('current-ao')).toString();
    if (!isCurrent()) return VideoAudioRecoveryAttempt.abandoned;
    return ao.trim().isNotEmpty
        ? VideoAudioRecoveryAttempt.recovered
        : VideoAudioRecoveryAttempt.stillLost;
  }

  /// 每次 [load] 递增。复用同一个 [Player] 换片时，单靠 player identity 无法区分
  /// 旧媒体的异步章节读取结果；token 让旧 load 的结果可被丢弃。
  int _loadToken = 0;

  /// 第几次载入：每次 [load] / 放句柄 / [dispose] 前进。跨 await 的选轨据此判「它选的那条
  /// 流是不是已经被换掉」。
  int get loadGeneration => _subtitleStream;

  /// 选字幕轨认的「这一条流」：载入会在打开新媒体之后把 libmpv 的字幕槽清空，清空之前选进去
  /// 的跟着没了，所以不能只看 [_loadToken]（同一次载入里槽还会换一次主）。
  int get _subtitleStream => _loadToken + _subtitleSlotResets;
  int _subtitleSlotResets = 0;
  String? _discRootPath;

  /// The navigation session is a DVD (libdvdnav, `dvd://menu`), not a Blu-ray.
  /// Its selected / bound "playlist" paths then carry DVD title member paths
  /// (`<disc>/VIDEO_TS/TITLE_nn.dvdtitle`, dvd_title_path.dart).
  bool _discIsDvd = false;

  /// 流式原盘会话（远端原盘第二期）：盘在已配对 host 上，libmpv 经 HTTP 读它。
  /// 非 null 时 [_discRootPath] 是只作身份的虚拟根（[RemoteDiscMenuSource.identityRoot]）。
  RemoteDiscMenuSource? _discRemote;
  VideoDiscNavigationState? _discState;
  String? _selectedDiscPlaylistPath;
  String? _boundDiscPlaylistPath;
  bool _discNavigationSupported = false;
  bool _discMenuConfigured = false;
  bool _discNavigationOpened = false;
  bool _discInitialMenuPending = false;
  bool _discInitialMenuRequested = false;
  VideoDiscTrackOwner _discTrackOwner = VideoDiscTrackOwner.disc;
  StreamSubscription<Track>? _discTrackSub;
  StreamSubscription<Tracks>? _discTracksSub;
  StreamSubscription<PlayerLog>? _discLogSub;
  BlurayMenuAacsState _discAacsState = BlurayMenuAacsState.notProtected;
  bool _discNavigationConfirmed = false;
  String? _discResolvedAudioTrackId;
  String? _discResolvedSubtitleTrackId;
  String? _discResolvedSubtitleCodec;
  int? _discResolvedTracksGeneration;
  Player? _discObservedPlayer;

  /// Serializes disc navigation snapshot reads without dropping a request that
  /// arrives mid-read (see `_sampleDiscMenu` in video_disc_menu.part.dart).
  final CoalescedRereader _discSampler = CoalescedRereader();

  /// Whether the next disc sample must re-read the track list (see
  /// [VideoDiscTrackRefreshGate]); one per controller.
  final VideoDiscTrackRefreshGate _discTrackRefreshGate =
      VideoDiscTrackRefreshGate();
  bool _discMiningAvailable = false;
  String? _discExtractionError;
  int _discTitleGeneration = 0;
  String? _discMenuError;
  String? _discLoadStage;
  BlurayJavaRuntimeManager? _discJavaRuntimeProbe;
  // 本次 load 调用方已验证过的 BD-J 私有 Java 目录（见 load 的 verifiedBlurayJavaHome）。
  String? _discVerifiedJavaHome;

  void _notifyDiscMenuChanged() => notifyListeners();

  /// 图形字幕逐句时间表变了（`video_graphic_subtitle_timing.part.dart` 的扩展里调不到
  /// 受保护的 [notifyListeners]）。
  void _notifyGraphicTimingChanged() => notifyListeners();

  String? _bookUid;

  /// 视频文件绝对路径；制卡时按 cue 时间裁字幕音频片段用。
  String? _videoPath;

  /// 当前视频的内封章节列表（TODO-424）；[load] 成功后由 [refreshChapters] 从 libmpv
  /// `chapter-list` 读取填充，无章节 / 非 libmpv 后端时为空。章节面板 / 跳转读它。
  List<VideoChapter> _chapters = const <VideoChapter>[];

  /// 本次载入若是蓝光播放列表，这里是它的章节起点表（来自 MPLS）；否则 null。
  List<Duration>? _blurayChapters;
  final Set<AacsMediaSession> _aacsSessions = <AacsMediaSession>{};
  String? _nativeMpvLogFile;

  /// 上次持久化时的整秒位置；用于 [_maybeSavePosition] 节流到每秒至多一次。
  int _lastSavedSec = -1;

  /// 本次 [load] 的媒体是否已被底层**真正打开**（见 [mediaOpened]）。
  bool _mediaOpened = false;

  /// 上一次 [load] 是否给 libmpv 下发过 `http-header-fields`：属性跨 open 持久，
  /// 下一片没有 header 时要显式清掉，否则上一站的 Referer 串到下一站。
  bool _httpHeaderFieldsApplied = false;

  /// 位置持久化回调：整秒变化时调用，由上层（repository）落库。
  Future<void> Function(String bookUid, int positionMs)? onPositionWrite;

  /// TODO-1119：疑似「Windows 高显卡占用黑屏闪烁」运行时回调。页面（仅在 Windows）在
  /// [load] 前挂它；null 时**完全不采样**（零开销、零行为变化）。判据在
  /// [_blackFlickerDetector] 里，持续采样 libmpv 迟帧/丢帧计数器（经 getProperty，
  /// 独立于 msg-level 日志级别），连续多秒迟帧率超阈值即回调一次（每控制器生命周期一次）。
  void Function()? onSuspectedBlackFlicker;

  /// TODO-1119：黑闪判据（纯逻辑，见 [VideoBlackFlickerDetector]）。控制器生命周期内
  /// 只触发一次；换片（换集）只复位采样窗基线、不复位「已触发」。
  final VideoBlackFlickerDetector _blackFlickerDetector =
      VideoBlackFlickerDetector();

  /// 上次黑闪采样时刻（节流到 >=1s 一次），null=尚未采样过 / 换片后复位。
  DateTime? _lastFlickerSampleAt;

  /// 黑闪采样异步读属性期间的重入闸（防 125ms tick 叠发多次 getProperty）。
  bool _flickerSampleInFlight = false;

  /// hwdec 是否活跃的缓存（黑闪判据前置条件）：null=未查；查不到时 fail-open 视为活跃。
  bool? _flickerHwdecActive;

  /// 上一次诊断快照（算丢帧增量与判断静态部分是否变化的基线）。只在诊断开着时推进；
  /// 关掉再打开会从 null 重新起基线，第一行只有瞬时量、没有速率。
  VideoMpvStatsSnapshot? _lastDiagStats;

  /// BUG-5200：上一次原生出帧计数（`present` 行的增量基线）；每次 load 清空。
  VideoPresentStats? _lastPresentStats;

  @override
  AudioCue? get currentCue => _currentCue;

  /// [cue] 正显示着时，它上屏了多久（真实时间，含暂停）；不是当前句为 null。
  int? shownMsOf(AudioCue? cue) => cue != null && identical(cue, _currentCue)
      ? _currentCueShown.elapsedMilliseconds
      : null;

  @override
  int get currentCueIndex => _currentCueIndex;

  List<AudioCue> get cues => _cues;

  /// TODO-1312：当前主字幕活动集（重叠 cue 全渲染用）。overlay 据此把同一时刻区间覆盖
  /// 播放位置的所有 cue 竖排堆叠渲染；单条时与 [currentCue] 等价（退化成旧的一个字幕盒）。
  List<AudioCue> get activeCues => <AudioCue>[
    for (final int i in _activeCueIndices)
      if (i >= 0 && i < _cues.length) _cues[i],
  ];

  /// 整份主字幕（已套手改、双语也不拆开）。要另存 / 重灌字幕、或按整份内容判语言时读
  /// 它；显示 / 查词 / 制卡读 [cues]。没拆时两者是同一份。
  List<AudioCue> get wholePrimaryCues =>
      _activeBilingualLayout == null ? _cues : _bilingualInputCues;

  /// 当前主字幕的双语版式（每句两行、两种文字）；不是双语 → null。与开没开拆分无关。
  BilingualLineLayout? get bilingualLayout {
    if (!identical(_layoutProbedFor, _primarySourceCues)) {
      _layoutProbedFor = _primarySourceCues;
      _probedLayout = detectBilingualCueLayout(_primarySourceCues);
    }
    return _probedLayout;
  }

  List<AudioCue>? _layoutProbedFor;
  BilingualLineLayout? _probedLayout;

  VideoBilingualSplitMode get bilingualSplit => _bilingualSplit;

  /// 副字幕此刻是不是从主字幕拆出来的那一行（不是用户另选的轨）。
  bool get secondaryIsSplitFromPrimary =>
      _splitSecondaryCues.isNotEmpty &&
      identical(_secondaryCues, _splitSecondaryCues);

  /// 换双语字幕的拆法。只重算 cue，不碰字幕源、不停播放器解码；当前句按位置立刻找回。
  void setBilingualSplit(VideoBilingualSplitMode mode) {
    if (mode == _bilingualSplit) return;
    _bilingualSplit = mode;
    _splitSecondaryHidden = false;
    if (_primarySourceCues.isEmpty) return;
    _reinstallPrimaryCues();
    notifyListeners();
  }

  /// 同一份字幕源重算 [_cues] / 拆出的副字幕，并按当前位置找回当前句。
  void _reinstallPrimaryCues() {
    _installPrimaryCues(_primarySourceCues);
    final int? pos = _graphicSubtitleActive ? null : positionMs;
    if (pos != null) _syncCueForPosition(pos, persistPosition: false);
  }

  /// TODO-1312：副字幕全量 cue（诊断 / 测试用）；空 = 无副字幕。
  List<AudioCue> get secondaryCues => _secondaryCues;

  /// 主字幕流此刻在屏的 `\p` 绘图事件（渲染专用，见 [_drawingCues]）。
  List<AudioCue> get activeDrawingCues => <AudioCue>[
    for (final int i in _activeDrawingIndices)
      if (i >= 0 && i < _drawingCues.length) _drawingCues[i],
  ];

  /// 副字幕流此刻在屏的 `\p` 绘图事件（渲染专用）。
  List<AudioCue> get secondaryActiveDrawingCues => <AudioCue>[
    for (final int i in _activeSecondaryDrawingIndices)
      if (i >= 0 && i < _secondaryDrawingCues.length) _secondaryDrawingCues[i],
  ];

  /// 主字幕流全量 `\p` 绘图事件（诊断 / 测试用）。
  List<AudioCue> get drawingCues => _drawingCues;

  /// 按起始时间**稳定**排序（Dart `List.sort` 不稳定）：同一起始时间的事件保持来源
  /// 顺序——解析器已按文件序排好，文件序就是 libass 同层事件的绘制 z 序。
  static List<AudioCue> _sortedByStart(List<AudioCue> cues) {
    final List<int> order = List<int>.generate(cues.length, (int i) => i)
      ..sort((int a, int b) {
        final int byStart = cues[a].startMs.compareTo(cues[b].startMs);
        return byStart != 0 ? byStart : a.compareTo(b);
      });
    return <AudioCue>[for (final int i in order) cues[i]];
  }

  /// BUG-1592：制卡/上下文解析要用的「有效 cue 流」——主字幕流非空即主流，主流为空
  /// （用户把主字幕关掉、只开副字幕）时落到副字幕流。
  ///
  /// 为什么需要它：制卡的区间锚点、上下 N 句上下文历来只认 [cues] 一条流。主字幕关闭时
  /// 该流恒空 → 锚点 null → 制卡区间塌成 `0..0`：句子音频空、封面走 `atSeconds=0.0` 抽出
  /// 片头黑帧（用户报「制卡黑屏」）。副字幕本就是同构的 cue 流（TODO-1312 起与主字幕独立
  /// 求活动集、可逐字符查词），把「唯一的字幕流」这个隐含前提显式化即可，不加特例分支。
  ///
  /// 图形字幕模式下主流为空，但主字幕槽里的图形轨有逐句时间表
  /// （[graphicSubtitleTimingCues]）：它就是主字幕的句子，排在副字幕流之前。
  List<AudioCue> get miningCues {
    if (_cues.isNotEmpty) return _cues;
    final List<AudioCue> timings = graphicSubtitleTimingCues;
    return timings.isNotEmpty ? timings : _secondaryCues;
  }

  /// [miningCues] 按位置兜底取句用的时钟（BUG-3313）：取句必须跟**画面上那条字幕**走。
  ///
  /// - 文本 / 副字幕流：字幕是 Dart 按字幕时钟 [subtitleClockMs] 画的（seek 在途时停在跳转
  ///   目标），取句也读它；
  /// - 图形字幕时间表（主流为空、[graphicSubtitleTimingCues] 非空）：位图由 libmpv 按**真实
  ///   帧**画（遮蔽层同理读 [effectivePositionMs]），seek 在途时画面上还是跳转前那句，取句读
  ///   真实 [positionMs]——与 [currentGraphicSubtitleCue] 无 `sub-start` 时的按位置取句同一个
  ///   时钟，同一次操作不会出现两个「当前句」。
  BestKnownPositionMs? get miningPositionMs {
    if (!_miningStreamIsGraphicTimings) return subtitleClockMs;
    final LivePositionMs? live = _livePosition;
    return live == null ? null : BestKnownPositionMs.live(live);
  }

  /// [miningCues] 此刻是否落在图形字幕逐句时间表上（与 [miningCues] 同一判据）。
  bool get _miningStreamIsGraphicTimings =>
      _cues.isEmpty && graphicSubtitleTimingCues.isNotEmpty;

  /// BUG-1592：[cue] 所属的那条流（按身份判定，主流优先）。两条流都不含它（列表面板的
  /// 合成 cue / 已换集的陈旧 cue）时回 [miningCues]，保持「至少落在当前有效流上」。
  ///
  /// BUG-3319：图形字幕锚点（[currentGraphicSubtitleCue]）自成一条单句流——它在
  /// 两条文本流里都没有，回落 [miningCues] 会让 padding 按副字幕邻句夹边、上下文
  /// 取到副字幕的句子。
  List<AudioCue> cueStreamOwning(AudioCue cue) {
    if (_cues.any((AudioCue c) => identical(c, cue))) return _cues;
    if (_secondaryCues.any((AudioCue c) => identical(c, cue))) {
      return _secondaryCues;
    }
    final List<AudioCue> timings = graphicSubtitleTimingCues;
    if (timings.any((AudioCue c) => identical(c, cue))) return timings;
    if (identical(cue, _graphicAnchorCue)) {
      // 有时间表时锚点属于它（padding 按真实邻句夹边）；还没有时自成单句流。
      return timings.isNotEmpty ? timings : <AudioCue>[cue];
    }
    return miningCues;
  }

  /// TODO-1312：副字幕当前活动集（overlay 副层渲染用，可查词）。
  List<AudioCue> get secondaryActiveCues => <AudioCue>[
    for (final int i in _activeSecondaryCueIndices)
      if (i >= 0 && i < _secondaryCues.length) _secondaryCues[i],
  ];

  VideoController? get videoController => _videoController;

  /// 视频文件绝对路径（制卡裁字幕音频用）；未 [load] 时为空。
  String? get videoPath => _videoPath;

  /// TODO-1000：制卡 ffmpeg 抽取源。本地=videoPath；YouTube 等流媒体用可 seek 的流 URL
  /// 覆盖（[setMiningSourceOverride]），使引擎能从流 URL 按时间戳裁 GIF/音频而不动前台播放器。
  String? _miningSourceOverride;

  /// 覆盖制卡抽取源（YouTube 流 URL 等）；传 null 还原为 [videoPath]。
  void setMiningSourceOverride(String? source) =>
      _miningSourceOverride = source;

  /// 制卡抽取源：优先覆盖源（流 URL），否则本地 [videoPath]。
  String? get miningSource => isBlurayNavigationSession && !discMiningAvailable
      ? null
      : _miningSourceOverride ?? videoPath;

  /// TODO-1000：YouTube 分离流时视频流无音轨，制卡音频须从 audio-only 流裁。null =
  /// 用 [miningSource]（本地文件/muxed 自带音轨）。
  String? _miningAudioSourceOverride;

  /// 覆盖制卡音频抽取源（YouTube audio-only 流 URL）；传 null = 用 [miningSource]。
  void setMiningAudioSourceOverride(String? source) =>
      _miningAudioSourceOverride = source;

  /// 制卡音频抽取源；null 时引擎回落 [miningSource]。当前在放的是本次 load 外挂的
  /// 可选音轨（[load] 的 `externalAudioTracks`）时，从那条音轨的原地址裁。
  String? get miningAudioSource =>
      _externalAudioMiningSource ?? _miningAudioSourceOverride;

  /// 本次 load 经 `audio-add ... auto` 外挂、且确认真挂上了的可选音轨：mpv 轨 id →
  /// 原地址（EXlaIL2eKQ；见 [resolveExternalAudioTracks]）。按 id 认，不按标题——流
  /// 自带音轨可能与外挂轨同名。每次 load 开头清空。
  Map<String, String> _externalAudioSourcesByTrackId = const <String, String>{};

  String? get _externalAudioMiningSource {
    final Player? player = _player;
    if (player == null || _externalAudioSourcesByTrackId.isEmpty) return null;
    final AudioTrack selected = player.state.track.audio;
    return externalAudioMiningSource(
      sourcesByTrackId: _externalAudioSourcesByTrackId,
      selectedIsAuto: selected.id == 'auto',
      selectedId: selected.id,
      realTrackIds: <String>[
        for (final AudioTrack t in player.state.tracks.audio)
          if (t.id != 'auto' && t.id != 'no') t.id,
      ],
    );
  }

  /// 测试可注入的播放态：widget 测试用的 controller 没有真实 [Player]
  /// （[_player]==null → isPlaying 恒 false），无法驱动「播放中才模糊」
  /// （BUG-199 听力沉浸）等以 [isPlaying] 为闸的逻辑。置非 null 时覆盖。
  bool? _debugIsPlayingOverride;

  /// 测试可见：模拟播放/暂停态（驱动字幕沉浸模糊门控等）。传 null 还原真实来源。
  @visibleForTesting
  void debugSetIsPlayingForTesting(bool? playing) {
    _debugIsPlayingOverride = playing;
    notifyListeners();
  }

  @override
  bool get isPlaying => isBlurayNavigationSession && !discTitleReady
      ? false
      : _debugIsPlayingOverride ??
            _externalIsPlaying ??
            (_player?.state.playing ?? false);

  /// 是否持有真 media_kit [Player]（BUG-2544）。
  ///
  /// 网页播放器路径（WebView2 里由站点自己播，见下方「外部播放态」一节）恒 `false`：
  /// 那条从不 [load]，[play]/[pause] 是 no-op，而 [isPlaying] 读的是 JS 轮询注入的
  /// 外部态。生命周期「切后台暂停 → 回前台续播」只对真播放器成立——对网页播放器
  /// 发 [pause] 既停不住站点的播放，回来那次 [play] 也点不动它，只会凭空记下一个
  /// 永远兑现不了的「我暂停过」标记。故那条路径直接不接管（维持既有行为）。
  bool get hasNativePlayer => _player != null && !_webBackend;

  /// 当前片源由网页站点播放（[loadWeb]）：[player] 是 [WebVideoPlatformPlayer]，播放 /
  /// seek / 倍速 / 音量照常（转成页面 JS），mpv 专属能力（轨道、截图、着色器、
  /// dump-cache、属性读写）一律不可用——页面据此隐藏对应入口。
  bool get isWebBackend => _webBackend;
  bool _webBackend = false;

  /// 能否截当前画面（[screenshot] / [captureFrameWithSubtitles] 会有结果）：libmpv 恒可；网页档
  /// 只有非 DRM 站点可以（[WebVideoPlatformPlayer.frameCaptureSupported]，Netflix 不行）。
  bool get canCaptureFrame {
    if (!_webBackend) return true;
    final Object? platform = _player?.platform;
    return platform is WebVideoPlatformPlayer && platform.frameCaptureSupported;
  }

  /// 后台抽取/解析内封文本字幕 cue 是否仍在进行。
  bool get isSubtitleCuesLoading => _subtitleCuesLoading;

  /// 绑定媒体自然播放完毕后的回调。页面必须在 [load] 前设置，避免 EOF 竞态。
  void setOnCompleted(VoidCallback? callback) {
    _onCompleted = callback;
  }

  /// 当前播放位置（毫秒）；未 [load] 时为 null。换集前用它补记当前集精确进度
  /// （tick 整秒节流外的尾差）。
  @override
  int? get positionMs => isBlurayNavigationSession
      ? (discTitleReady ? (_discState!.positionSeconds * 1000).round() : null)
      : _debugPositionOverride ??
            _externalPositionMs ??
            _player?.state.position.inMilliseconds;

  /// 「按当前位置重开流」该用的位置：有未落地的 seek 时取它的目标，否则取 [positionMs]。
  ///
  /// 远端流一次 seek 要重新发 Range 请求，缓冲几秒很常见，这期间 mpv 吐的 position
  /// 还是 seek 之前的旧值——拿它重开，用户刚滑到的位置就被抹掉（BUG-2731）。
  ///
  /// 目标与实时位置二选一的最佳已知位置（[SeekTracker.bestKnownPosition]；A-B 端点、
  /// 相对 seek 的基准按它算），是位置不是目标。
  BestKnownPositionMs? get resumePositionMs => _seekTracker.bestKnownPosition();

  /// 取一次相对 seek 基准（= [resumePositionMs]）并记下（BUG-2731 后续）。
  ///
  /// 播放页把它接给 fork 的 `relativeSeekBasePosition`：fork 在一次横滑开始时只取
  /// 一次基准（整段拖动用同一个快照，拖动中途在途目标落地 / 清掉也不跳），拖动 HUD
  /// 读 [lastRelativeSeekBaseMs] 与它对齐，而不是每帧重读会变的 [resumePositionMs]。
  BestKnownPositionMs? captureRelativeSeekBaseMs() {
    _relativeSeekBaseCaptureCount++;
    return _lastRelativeSeekBaseMs = resumePositionMs;
  }

  /// [captureRelativeSeekBaseMs] 被调过几次。fork 只在横滑 / 双击这类**相对**步进
  /// 开始时取基准；播放页的「跳转回退」据此把进度条按下与随后的步进区分开（进度条
  /// 与步进共用 `onSeekEnd`，见 `VideoSeekBarJumpTracker`）。
  int get relativeSeekBaseCaptureCount => _relativeSeekBaseCaptureCount;
  int _relativeSeekBaseCaptureCount = 0;

  /// 最近一次 [captureRelativeSeekBaseMs] 取到的基准；从未取过为 null。
  BestKnownPositionMs? get lastRelativeSeekBaseMs => _lastRelativeSeekBaseMs;
  BestKnownPositionMs? _lastRelativeSeekBaseMs;

  /// 最近一次发出的 seek。消费者记下它，之后问 [SeekIssue.isLatestOf] 就知道这期间有没有
  /// 再发过 seek（截帧 / 识别途中 seek 了，结果属于旧画面），不拿整数计数去比。
  SeekIssue get latestSeekIssue => _latestSeekIssue;

  /// 登记一次即将发出的 seek：计数 +1，并在 [_seekTracker] 里记成在途（[kind] 决定在途
  /// 期间位置怎么调和）。必须在把命令交给播放器**之前**调。Player 的后端不会回报收场
  /// 时不登记，返回 null。
  SeekRequest? _noteSeekIssued(int targetMs, SeekKind kind) {
    _latestSeekIssue = SeekIssue._();
    _lastSeekTargetForDiag = SeekTargetMs(targetMs);
    // 显式 seek 撤掉「循环当前句」与 A-B 循环的武装（见 [_loopArmedCueIndex] /
    // [_abLoopArmed]）。
    _loopArmedCueIndex = null;
    _abLoopArmed = false;
    // 用户 seek 也是显式播放控制意图（见 [remoteControlRevision]）；句尾自动停下的
    // 落点 seek 不是（见 [_automaticSubtitleEndHold]）。
    if (!_automaticSubtitleEndHold) _remoteControlRevision++;
    // 试听期间用户自己定位：保留手动定位，结束试听时不再放回去。
    if (!_automaticSubtitleEndHold && !_previewSeekIssuing) {
      _previewReturnMs = null;
    }
    _voidSubtitleEndHoldOfDepartedCue();
    return _beginTrackedSeek(kind, targetMs);
  }

  /// 在 [_seekTracker] 里登记一条**紧接着就交给后端**的 seek，并把这条记录绑到那条命令
  /// 上（[SeekEventSource.tagNextSeek]）：收场事件按请求身份对回来。没有会回报的后端
  /// 时不登记（并清掉在途记录），返回 null。
  SeekRequest? _beginTrackedSeek(SeekKind kind, int targetMs) {
    final SeekEventSource? backend = _seekBackend;
    if (backend == null) {
      _seekTracker.clear();
      return null;
    }
    final SeekRequest request = _seekTracker.begin(
      kind: kind,
      targetMs: targetMs,
      fromMs: positionMs,
    );
    backend.tagNextSeek(request);
    return request;
  }

  /// 显式 seek 作废「当前句」的句尾暂停（mKqIAxIvZA）：把它记成已停过
  /// （[_lastSubtitleEndPauseCueIndex]）。
  ///
  /// 根因：句尾暂停按「[_currentCueIndex] 还是旧句、位置已越过它的 endMs」判定
  /// （[_shouldHoldAtSubtitleEnd]），而 [_currentCueIndex] 要等下一拍 tick 才跟上新位置。
  /// 用户句中按「下一句」/ ±秒 / 点字幕列表往后跳时，第一拍看到的正是「旧句 + 已越过句尾」，
  /// 于是被当成自然播完、暂停并 seek 回旧句句尾——跳句失灵。用户主动离开这一句，它的
  /// 句尾暂停就不该再触发；落点若仍在这句句尾之前（往回跳 / 句内小步 seek），
  /// [_rearmSubtitleEndPauseIfNeeded] 会照常重新武装，到句尾照停。
  ///
  /// 句尾暂停自己的落点 seek 也经过这里：那时本句已记成停过，这里是幂等的。
  void _voidSubtitleEndHoldOfDepartedCue() {
    final int current = _currentCueIndex;
    if (current < 0 || current >= _cues.length) return;
    _lastSubtitleEndPauseCueIndex = current;
  }

  /// 等 [seek]（[request] 那次 `player.seek`）交到播放器手里；抛错（播放器已销毁）说明
  /// 这次 seek 没发生，在途记录作废。命令被 libmpv 拒绝不抛错，走 [_onNativeSeekEvent]
  /// 的失败事件。
  Future<void> _awaitSeekDispatch(
    SeekRequest? request,
    Future<void>? seek,
  ) async {
    try {
      await seek;
    } catch (_) {
      if (request != null) _seekTracker.abandon(request);
      rethrow;
    }
  }

  /// 把 [player] 后端的 seek 回报接到 [_seekTracker]（[load] / [loadWeb] 各调一次；
  /// 换集复用同一 Player 时重复调用幂等，Player 换了就改挂到新的上）。
  ///
  /// - libmpv（[NativePlayer]）：media_kit 补丁的 `seekEvents`，由事件队列里的命令回执、
  ///   `MPV_EVENT_SEEK`、`MPV_EVENT_PLAYBACK_RESTART` 归到各条 seek 上；
  /// - 网页后端（[WebVideoPlatformPlayer]）：站点 `<video>` 的 seek 回执。
  ///
  /// 其它后端不回报，[_seekBackend] 保持 null，seek 不登记在途记录。
  void _bindSeekEvents(Player player) {
    if (identical(_seekEventsPlayer, player)) return;
    final Object? platform = player.platform;
    final SeekEventSource? backend = switch (platform) {
      NativePlayer() => NativeSeekEventSource(platform),
      SeekEventSource() => platform,
      _ => null,
    };
    _attachSeekBackend(backend);
    _seekEventsPlayer = player;
  }

  /// 给**没有 [Player]** 的控制器（内置网页播放页：播放器是站点自己的 `<video>`，位置经
  /// [applyExternalPlaybackState] 注入）接上会回报 seek 收场的后端。页面自己把命令发给
  /// 站点，发之前经 [skipToCue] / [notifyExternalSeek] 在这里登记；收场事件由 [backend]
  /// 送回。不接 = 这只控制器的 seek 不登记在途记录。
  void bindSeekBackend(SeekEventSource backend) {
    assert(_player == null, 'a loaded controller binds its own player backend');
    _attachSeekBackend(backend);
  }

  void _attachSeekBackend(SeekEventSource? backend) {
    // 不清在途记录：[load] 在挂后端之前已经登记了这一片的起播点。
    unawaited(_seekEventsSub?.cancel());
    _seekEventsPlayer = null;
    _seekSettledSub ??= _seekTracker.settled.listen(_onSeekSettled);
    _seekBackend = backend;
    _seekEventsSub = backend?.seekEvents.listen(_onBackendSeekEvent);
  }

  /// 后端没了（Player 销毁 / 释放句柄）：不会再有回报，在途记录作废。
  void _unbindSeekEvents() {
    unawaited(_seekEventsSub?.cancel());
    _seekEventsSub = null;
    _seekEventsPlayer = null;
    _seekBackend = null;
    _seekTracker.clear();
  }

  void _onBackendSeekEvent(SeekBackendEvent event) {
    // 与 tick / [_onSeekSettled] 读的是同一个位置来源：落地这一刻它可能还是跳转前
    // 的旧值，[SeekTracker.reconcile] 据此在它更新之前用落点顶着。
    _seekTracker.onBackendEvent(event);
    if (event.landed && !_framePresented.isClosed) _framePresented.add(null);
  }

  /// 后端每次在新位置把帧重新显示出来发一项（libmpv 的 `MPV_EVENT_PLAYBACK_RESTART`：
  /// 绝对 / 相对 / 逐帧 seek、载入、循环都算；网页后端是 seek 落地）。要「新帧已经在
  /// 屏上」这个时机的消费者（暂停态截帧 OCR）订阅它，不要按时间退避去试。
  Stream<void> get framePresented => _framePresented.stream;

  /// 一次 seek 收场了：落地 / 失败都立刻按可信位置重算一次字幕（不等下一拍 tick），并
  /// 通知监听者（暂停态截帧 OCR 等「seek 之后」的消费者据此重取）。被顶替的不管——
  /// 顶替它的那次 seek 自己会收场。
  void _onSeekSettled(SeekSettlement settlement) {
    if (settlement.outcome == SeekOutcome.superseded) return;
    final int? raw = positionMs;
    if (raw != null) updateCueForPosition(raw);
    notifyListeners();
  }

  /// 每次 seek 收场（落地 / 失败 / 被顶替）发一项。需要「seek 之后」时机的功能订阅它，
  /// 不要从轮询到的位置去猜。
  Stream<SeekSettlement> get seekSettled => _seekTracker.settled;

  /// 有 seek 在途（已发出、后端还没说落地或失败）。
  bool get seekInFlight => _seekTracker.inFlight != null;

  /// 在途的那次 seek（已发出、后端还没说落地 / 失败 / 被顶替；没有为 null）。按身份
  /// 区分不同的 seek（互联自适应画质据此只为每次 seek 记一次代价）。
  SeekRequest? get seekRequestInFlight => _seekTracker.inFlight;

  /// 测试可注入的播放位置（毫秒）：widget 测试无真实 [Player]（[positionMs] 恒 null），
  /// 无法驱动 `\fad`/`\fade` 按位置逐帧求不透明度。置非 null 时覆盖 [positionMs]（并经
  /// [subtitleClockMs] 流入字幕淡变）。传 null 还原真实来源。
  int? _debugPositionOverride;

  @visibleForTesting
  void debugSetPositionForTesting(int? positionMs) {
    _debugPositionOverride = positionMs;
    _publishPosition();
    notifyListeners();
  }

  // ── 外部播放态（网页播放器）────────────────────────────────────────────
  //
  // 内置网页播放器（WebView2 里由站点自己的播放器播放，Netflix 等）没有 media_kit
  // [Player]：本 controller 只当 cue 仓库 + 字幕定位器用（字幕列表面板 / 画面字幕叠层 /
  // 查词锚点全都只读它的 cues / currentCueIndex / positionMs / isPlaying）。播放位置、
  // 播放中、总时长由页面 JS 轮询上报，经 [applyExternalPlaybackState] 注入。
  // 优先级：测试覆盖 > 外部态 > 真 [Player]——网页播放器永不 [load]，[_player] 恒 null，
  // 外部态即唯一来源；真播放器路径从不注入外部态，读到的仍是 [Player]。
  int? _externalPositionMs;
  bool? _externalIsPlaying;
  int? _externalDurationMs;

  /// 注入一次外部播放态并同步当前 cue（[updateCueForPosition]：cue 变化才通知；
  /// 播放态 / 总时长变化另行通知）。[durationMs] 传 null = 保持上次值。
  void applyExternalPlaybackState({
    required int positionMs,
    required bool playing,
    int? durationMs,
  }) {
    final bool playingChanged = _externalIsPlaying != playing;
    final bool durationChanged =
        durationMs != null && _externalDurationMs != durationMs;
    _externalPositionMs = positionMs;
    _externalIsPlaying = playing;
    if (durationMs != null) _externalDurationMs = durationMs;
    _publishPosition();
    updateCueForPosition(positionMs);
    if (playingChanged || durationChanged) notifyListeners();
  }

  int? get _effectivePositionMs {
    final int? pos = positionMs;
    return pos == null ? null : effectiveSubtitlePositionMs(pos, _delayMs);
  }

  /// 音画延迟校正后的**真实**播放位置（毫秒）；未 [load] / 无位置时为 null。只给跟
  /// libmpv 实际显示帧走的消费者（图形字幕遮蔽层：位图是 libmpv 按真实帧画的）。
  /// Dart 自绘的文本字幕一律读 [effectiveSubtitleClockMs]。
  int? get effectivePositionMs => _effectivePositionMs;

  /// 字幕时钟（原始轴，未扣调轴；未 [load] / 无位置时 null，BUG-3313）。
  ///
  /// 「哪几条字幕在屏」（活动集）与「它们画在哪、淡到哪」（overlay 的 `\move` 定位、
  /// `\fad` / `\t` / `\k` 时间）**必须读同一个位置**。seek 刚发出时 player 吐的仍是跳转
  /// 前的旧位置，活动集已经按跳转目标算好（[SeekTracker.reconcile] /
  /// [_applySeekTargetSnap]）；动画若还读旧位置，新句子就按旧时间插值——位置落错、
  /// 淡入淡出 / 变换停在错的阶段，几条本该先后出现的事件叠在一起。
  ///
  /// 无副作用（overlay 每帧读），只镜像那两条在途判据（[SeekTracker.peek]）：seek 收场后
  /// 下一帧本 getter 自然退回真实位置。
  BestKnownPositionMs? get subtitleClockMs {
    // 与 tick 同一份调和（[SeekTracker.peek] 是 [SeekTracker.reconcile] 的无副作用版本，
    // 读的是同一个 [positionMs]）。还没有位置（未载入）时不报时钟，哪怕有预登记的在途
    // 目标。
    if (positionMs == null) return null;
    final BestKnownPositionMs? pos = _seekTracker.peek();
    if (pos == null) return null;
    // 汇点：跳句快照按字幕几何（目标句起点 / preRoll）取样，算出的时钟仍报成最佳已知
    // 位置。
    final int? snapped = _snapClockMs(pos.sinkMs);
    return snapped == null ? pos : BestKnownPositionMs(snapped);
  }

  /// [subtitleClockMs] 的主轨调轴版本（与 controller 求主字幕活动集同一根时间轴）。
  BestKnownPositionMs? get effectiveSubtitleClockMs {
    final BestKnownPositionMs? clock = subtitleClockMs;
    if (clock == null) return null;
    // 汇点：扣调轴后仍报成最佳已知位置。
    return BestKnownPositionMs(
      effectiveSubtitlePositionMs(clock.sinkMs, _delayMs),
    );
  }

  /// 跳句快照期间字幕该停在的位置（[_snapInFlightClockMs]）；没有快照返回 null，字幕
  /// 时钟就是 [posMs]（经 [SeekTracker.peek] 调和后的位置：在途时已是目标、刚落地时是
  /// 落点）。不拿它和实时位置比——那在途时就是「位置 vs 目标」。
  int? _snapClockMs(int posMs) {
    final int? snapIndex = _seekTargetCueIndex;
    return snapIndex == null ? null : _snapInFlightClockMs(posMs, snapIndex);
  }

  /// [skipToCue] 快照期间的字幕时钟：与主字幕渲染集**同一个取样点**（[cueRenderPositionMs]）。
  ///
  /// 在途（读到跳转前的旧位置）或停在目标句之前的 preRoll 引导窗口里时，渲染集按**目标句
  /// 起点**取样（BUG-3285）；动画若另读 seek 落点（句首 − preRoll），`\fad` / `\move` /
  /// `\t` / `\k` 的 elapsed 为负，连 `\fad(0,N)` 都全透明——被点的那句在途期间看不见。
  /// 所以这里不另记落点，直接返回渲染集的取样位置（换回原始轴 = + [_delayMs]）；position
  /// 落进目标句区间后两者都跟真实位置。
  ///
  /// 目标句是否仍是代表 cue 与 [_applySeekTargetSnap] 同一判据：几何上在
  /// `[startMs − preRoll, endMs]` 内，或跳句的 seek 还在途。两者皆否 = 下一拍就清快照，
  /// 返回 null 跟真实位置，不把动画拽回句首。
  int? _snapInFlightClockMs(int posMs, int snapIndex) {
    if (snapIndex < 0 || snapIndex >= _cues.length) return null;
    final AudioCue target = _cues[snapIndex];
    final int effectiveMs = effectiveSubtitlePositionMs(posMs, _delayMs);
    final (_, bool keepSnapshot) = cueSnapIndex(
      findCueIndex: snapIndex,
      effectiveMs: effectiveMs,
      targetIndex: snapIndex,
      targetStartMs: target.startMs,
      targetEndMs: target.endMs,
      preRollMs: kCueSeekPreRollMs,
    );
    if (!keepSnapshot && !_seekTracker.isInFlight(SeekKind.cue)) return null;
    final int renderMs = cueRenderPositionMs(
      effectiveMs: effectiveMs,
      primaryIdx: snapIndex,
      seekTargetIndex: snapIndex,
      cues: _cues,
    );
    return renderMs == effectiveMs ? null : renderMs + _delayMs;
  }

  /// 测试可见：模拟媒体总时长（毫秒，驱动 seek bar 章节刻度按 start/duration 算比例，
  /// TODO-432）。传 null 还原真实来源（`_player.state.duration`）。
  @visibleForTesting
  void debugSetDurationForTesting(int? durationMs) {
    _debugDurationOverride = durationMs;
    notifyListeners();
  }

  int? _debugDurationOverride;

  /// 媒体总时长（毫秒）；未 [load] / 未解析媒体头时为 null。
  @override
  int? get durationMs =>
      _debugDurationOverride ??
      _externalDurationMs ??
      _player?.state.duration.inMilliseconds;

  /// 本次 [load] 的媒体是否已被底层**真正打开**。
  ///
  /// 存在的理由是 `positionMs == 0` 背了两种互斥含义：「用户确实停在片头」与
  /// 「媒体根本没打开」。此前无处可分，于是 open 失败后第一个 125ms tick 就把 0
  /// 经 [_maybeSavePosition] 写库，**覆盖掉用户的真实进度**（BUG-2441 实测：一集
  /// 已看 135 秒，重开失败后 `lastPositionMs` 被改写成 0）。
  ///
  /// 判据是「曾观测到 duration > 0 **或** position > 0」，两条缺一不可：
  /// 点播媒体 open 成功即报 duration；直播流 duration 恒 0 但 position 会推进。
  /// 两者都恒 0 才是「没打开」——这正是 libmpv open 失败 / VO 建不出来时的形状
  /// （代码里早有同一判据：「duration > 0 是真实 ready 信号」，见
  /// [_refreshChaptersWhenDurationReady] 的调用点注释，此前只用于读章节）。
  ///
  /// 由 [load] 复位、由 [_markMediaOpenedIfEvident] 翻真、由 [dispose] 复位。
  bool get mediaOpened =>
      _mediaOpened && (!isBlurayNavigationSession || discTitleReady);

  /// 观测到「媒体确实打开了」的任一证据即翻真 [mediaOpened]（单向，本次 load 内）。
  ///
  /// 三个位置写入点与页面的首帧兜底都读它，故任何能证明媒体活着的观测都应经过这里：
  /// duration 首次就绪、125ms tick 读到非零 position、open 后的即时快照。
  void _markMediaOpenedIfEvident(Player player) {
    if (isBlurayNavigationSession && !discTitleReady) return;
    if (_mediaOpened) return;
    if (player.state.duration <= Duration.zero &&
        player.state.position <= Duration.zero) {
      return;
    }
    _mediaOpened = true;
    notifyListeners();
  }

  /// 测试注入的视频分辨率（widget 测试无真实解码帧；BUG-820 让 overlay 的
  /// 视频内容矩形几何可测）。生产恒 null。
  @visibleForTesting
  int? debugVideoWidthOverride;
  @visibleForTesting
  int? debugVideoHeightOverride;

  /// 视频原始分辨率（字幕 `\pos` letterbox 映射 + BUG-820 字号/描边缩放基准用）；
  /// 未解码时为 null。
  int? get videoWidth => debugVideoWidthOverride ?? _player?.state.width;
  int? get videoHeight => debugVideoHeightOverride ?? _player?.state.height;

  /// TODO-1276：首帧是否已解码出画（[videoWidth]/[videoHeight] 均为正）。
  ///
  /// 页面据此在**首开**时把页级加载态保持到首帧真正就绪再挂载 [Video]，杜绝页级
  /// 加载圈与 media_kit 自带缓冲圈接力显示成「转两次圈」（页级圈在 surface 底、
  /// media_kit 圈在纯黑底，用户看到转圈消失又出现）。libmpv 在 [VideoController]
  /// 创建后即向纹理解码出帧，宽高流就绪早于 Flutter 侧 [Video] 挂载，故此判据可靠。
  bool get hasFirstFrame => framePresent(videoWidth, videoHeight);

  /// 纯函数：宽高均为非空正数即视为首帧已出画。抽出便于守卫测试
  /// （media_kit 视频无法离屏跑，只能测这层判据逻辑）。
  @visibleForTesting
  static bool framePresent(int? width, int? height) =>
      width != null && width > 0 && height != null && height > 0;

  /// BUG-1863：**纯判据**——从真后台回到前台后，是否需要强制重建一次视频解码链。
  ///
  /// 症状是移动端切回来后画面「静止的地方变成灰色、运动的地方正常」。那个灰是
  /// `#808080`（`1 << (bit_depth - 1)`），正是 libavcodec 在**参考帧缺失**时 error
  /// concealment 填进帧里的中性灰；运动区域正常说明 P 帧残差解得好好的。合起来只有一个
  /// 含义：解码器在播放中途被重建过，却**没有回到关键帧**就继续喂包，DPB 里没有可参考的
  /// 前帧。移动端在 app 不可见期间被系统回收硬件解码器（MediaCodec 是有限资源，前台
  /// 应用优先）就会产生这个中途重建，而画面要等到下一个 IDR 才自愈——GOP 长的片源可能
  /// 是好几秒。
  ///
  /// media_kit 只在 **surface 真的被重建**时刷新（`android_video_controller` 的
  /// `widListener` 尾部就是 `player.seek(currentPosition)`，与这里同一手法）。但 surface
  /// 是否重建由 Flutter 的 `SurfaceProducer` 生命周期决定，与「解码器有没有被系统回收」
  /// 是两件独立的事：短暂切走 / 系统没释放 surface 时 `wid` 不变，`ValueNotifier` 压根
  /// 不通知，那条刷新路径整个不触发——正是「有时候才灰」的来源。
  ///
  /// **这不是「检测到灰了才刷」，是「每一次真后台返回都刷一次」**——必须说清楚，别被
  /// 「按需」两个字骗了。解码器被系统回收这件事**没有任何可读信号**：mpv 不上报，
  /// media_kit 不上报，画面已经解错了也不上报。下面三个入参里没有一个能区分「这次真的
  /// 需要刷」和「这次白刷」，它们只负责把**刷了也没用 / 刷了有害**的场合排除掉。代价是
  /// 每次从后台回来吃一次精确 seek 的解码延迟（media_kit 初始化时无条件下发
  /// `hr-seek=yes` + `hr-seek-framedrop=no`，所以位置精确、但不靠丢帧掩盖这段延迟），
  /// 长 GOP 片源上可感；换来的是灰屏不会一直挂到下一个 IDR。这是取舍，不是免费的。
  ///
  /// 入参，全部可测：
  ///  - [enteredRealBackground]：真进过后台（`paused` / `hidden`）。`inactive`（通知栏
  ///    下拉 / 多任务一瞥）不算——那期间 app 仍持有解码器。
  ///  - [hasVideo]：当前有解码出画的视频轨（纯音频 / 未起播时刷新毫无意义）。注意它
  ///    **只增不减**（media_kit 只在 `video-params` 到达时置位，解码器被回收后不会归零），
  ///    所以它等价于「本次 load 曾经出过画」，对「现在是否需要刷」零信息量。
  ///  - [seekable]：**时长已知且为正**。挡掉的是 duration == 0（未知时长流）——那上面
  ///    这次 seek 可能把播放头甩走。**不要把它读成「挡住直播」**：HLS / DASH 滑动窗口
  ///    直播通常上报非零 duration（= 可 seek 窗口长度），会正常穿过这条判据。
  ///
  /// [isMobile] 默认取 [isMobilePlatform]，注入仅为单测。桌面不做：窗口失焦不会让系统
  /// 回收解码器，白白 seek 只会给用户一次无谓的卡顿。**iOS 是外推**：本仓只有 Android
  /// 侧的机制证据（MediaCodec 前台优先回收），iOS 走 `NativeVideoController` +
  /// videotoolbox，「后台丢解码会话」在业界是已知现象但**本仓没有取证**，先按同类处理。
  static bool shouldRefreshDecodeOnResume({
    required bool enteredRealBackground,
    required bool hasVideo,
    required bool seekable,
    bool? isMobile,
  }) {
    if (!(isMobile ?? isMobilePlatform)) return false;
    return enteredRealBackground && hasVideo && seekable;
  }

  /// BUG-2441：首帧兜底宽限到点时，是否应判「媒体压根没打开」失败。
  ///
  /// 抽成纯函数是因为这条判据**必须可测**：它决定的是「把整页换成失败页」这种不可
  /// 忽视的用户可见后果，而错判两个方向的代价都很实在——判早了会把正在正常起播的
  /// 视频打成打不开，判晚了 / 不判就退回本 bug 的黑屏 `00:00`。
  ///
  /// 入参：
  ///  - [mediaOpened]：见 [VideoPlayerController.mediaOpened]。唯一的正面证据。
  ///  - [isLocalFile]：本次播的是本地文件（非网络流 / 互联对端）。**只对本地文件判死**
  ///    ——网络流的 open 耗时受对端与链路支配，弱网下首个分片握手拖过宽限是正常的；
  ///    直播流更是 duration 恒 0、只能等 position 推进才证明活着。对它们判死是行为倒退。
  ///  - [alreadyFailed] / [missingResource]：页面已在别的失败/缺失态里，别再盖一层。
  ///
  /// **不看 mpv 是否报过 error**：`player.stream.error` 在完全正常的播放里也会响
  /// （hwdec 候选试错、外挂轨打不开），它是证据不是判据，详见
  /// `VideoFushiPage._handlePlaybackError` 的文档。
  ///  - [networkGraceElapsed]：非本地文件专用——网络流不在首帧兜底那一档判死，但
  ///    页面会另给一段以 mpv `network-timeout`（[kMpvNetworkTimeoutSeconds]）为基准
  ///    的宽限；宽限也用尽、mpv 自己的超时都已经到了还没打开，就不再是「弱网慢」而是
  ///    「打不开」（Emby 流 URL 失效 / 会话被服务器收掉 / 中继 502）。此前网络流永远
  ///    不判死，用户对着黑屏 00:00 无提示无重试，正是「有时候无法重新播放」的观感。
  static bool shouldDiagnoseMediaNeverOpened({
    required bool mediaOpened,
    required bool isLocalFile,
    required bool alreadyFailed,
    required bool missingResource,
    bool networkGraceElapsed = false,
  }) {
    if (mediaOpened) return false;
    if (!isLocalFile && !networkGraceElapsed) return false;
    return !alreadyFailed && !missingResource;
  }

  /// BUG-1863：强制重建视频解码链——seek 到**当前位置**。
  ///
  /// mpv 的 seek 会 flush 解码器并从目标位置之前的关键帧重新解码，因而 DPB 被重新填满、
  /// error concealment 的灰块被真实像素取代。这是 media_kit 自己在 surface 重建后用的
  /// 同一手法（`android_video_controller` 的 `widListener`），不是新发明的偏方。
  ///
  /// 走 [Player.seek] 而不是 [seekMs]：这不是「用户改变了播放位置」，不该清主动跳转
  /// 快照、不该作废「只播这一句就停」、也不该触发字幕权威重算——位置根本没变。
  /// 未 [load]（无 player）时 no-op 安全。
  ///
  /// 目标位置 seek 前现读 libmpv `time-pos`（[_livePlaybackPosition]），不用
  /// `player.state.position`：后者是 `time-pos` 事件**最后一次被 Dart 事件循环消费到**
  /// 的值。视频页真后台并不暂停播放，若后台期间 Dart 侧停摆（系统冻结进程 / 长时间
  /// 不调度）而 mpv 仍在推进，缓存值就是陈旧的，拿它原地 seek 会把播放头真往回拉，
  /// 偏差 = 停摆时长（c32 video-36d）。
  Future<void> refreshDecodeAfterResume() async {
    final Player? player = _player;
    if (player == null) return;
    final int loadToken = _loadToken;
    final Duration target = await _livePlaybackPosition(player);
    if (!_isCurrentLoad(player, loadToken)) return; // 读取期间换片 / 销毁。
    await player.seek(target);
  }

  /// 拍板台 42UUu_kcwD：「后台继续播放声音」进后台时挂起的视频轨。null = 没挂起。
  /// 持有挂起时所在的 load（[_loadToken]）与当时的 `vid` 值，回前台据此还原。
  ({int loadToken, String vid})? _backgroundVideoSuspend;

  /// 视频轨当前是否因后台播放被挂起（供页面与测试读）。
  bool get videoSuspendedForBackground => _backgroundVideoSuspend != null;

  /// 拍板台 42UUu_kcwD：进后台继续放声音时把视频轨关掉（`vid=no`），只留音轨。
  ///
  /// 为什么不是「照常播、只是看不见」：
  ///  - iOS 不许 app 进后台后再向 GPU 提交 OpenGL ES 命令（违者被系统杀掉），而
  ///    media_kit 的 iOS 纹理每帧都在 worker 线程上 GL 渲染。原生侧另有一道闸
  ///    （vendored `VideoOutput.swift` 的 `gpuSuspended`），这里关轨让 libmpv 压根
  ///    不再出帧，不靠那道闸兜每一帧；
  ///  - 没人消费帧时 libmpv 的 `vo_libmpv` 每帧要等约 200 ms 超时才放弃，画面链
  ///    卡着会拖累 A/V 同步；关轨后解码器也一并停了，省电。
  ///
  /// `vid` 取 Dart 侧缓存的当前视频轨（同步，不多等一次属性往返——进后台这一刻
  /// 越早关轨越好）。本就没有视频轨（`no`）时只记下挂起、不改属性，回前台也不动。
  /// 未 load / 非 libmpv 后端时 no-op。
  Future<void> suspendVideoForBackground() async {
    final Player? player = _player;
    if (player == null || _webBackend || _backgroundVideoSuspend != null) {
      return;
    }
    final dynamic native = player.platform;
    if (native == null) return;
    final String vid = player.state.track.video.id;
    _backgroundVideoSuspend = (loadToken: _loadToken, vid: vid);
    if (vid == 'no') return;
    await native.setProperty('vid', 'no');
  }

  /// 拍板台 42UUu_kcwD：回前台把 [suspendVideoForBackground] 关掉的视频轨还原。
  ///
  /// 挂起标记**无条件先清**：判据不成立只是这一轮不还原，不能攒到下一次。后台
  /// 期间换了片（合集自动连播）时挂起前的轨号属于上一部，改回 `auto` 让 libmpv 给
  /// 新片自己挑轨。未挂起 / 未 load 时 no-op。
  Future<void> resumeVideoAfterBackground() async {
    final ({int loadToken, String vid})? suspended = _backgroundVideoSuspend;
    _backgroundVideoSuspend = null;
    if (suspended == null) return;
    final Player? player = _player;
    if (player == null) return;
    final dynamic native = player.platform;
    if (native == null) return;
    final String? target = backgroundVideoRestoreTarget(
      suspendedVid: suspended.vid,
      sameLoad: _isCurrentLoad(player, suspended.loadToken),
    );
    if (target == null) return;
    await native.setProperty('vid', target);
  }

  /// 拍板台 42UUu_kcwD：回前台时视频轨该还原成什么（纯函数，供单测直接验证）。
  ///
  /// - 挂起时本就没有视频轨（`no`）且仍是同一部 → null（不动）；
  /// - 同一部 → 挂起前的轨号（用户手选过的轨不被换掉）；
  /// - 后台期间换了片 → `auto`（旧轨号对新片没有意义，且 `vid=no` 可能已被
  ///   带进新片）。
  @visibleForTesting
  static String? backgroundVideoRestoreTarget({
    required String suspendedVid,
    required bool sameLoad,
  }) {
    if (!sameLoad) return 'auto';
    if (suspendedVid == 'no') return null;
    return suspendedVid;
  }

  /// libmpv 此刻的播放位置（`time-pos`，秒）。读不到（非 libmpv 后端 / 尚无位置 /
  /// 非法值）时退回事件缓存的 `player.state.position`。
  Future<Duration> _livePlaybackPosition(Player player) async {
    final double? seconds = double.tryParse(
      (await _getMpvProperty('time-pos')).trim(),
    );
    if (seconds == null || !seconds.isFinite || seconds < 0) {
      return player.state.position;
    }
    return Duration(microseconds: (seconds * 1000000).round());
  }

  /// libmpv 当前是否处于缓冲态（`core-idle` / `paused-for-cache`）。media_kit 的
  /// 缓冲圈据同一 `player.state.buffering` 渲染，此处读同一真值让页面的首开就绪判据
  /// 与之对齐。未 [load]（无 player）时视为非缓冲。
  bool get isBuffering =>
      _debugIsBufferingOverride ?? (_player?.state.buffering ?? false);

  /// 测试可注入的缓冲态：widget 测试无真实 [Player]（[isBuffering] 恒 false），无法驱动
  /// 「缓冲中不算 seek 已收场」（BUG-2731 后续）。置非 null 时覆盖；传 null 还原。
  bool? _debugIsBufferingOverride;

  @visibleForTesting
  void debugSetIsBufferingForTesting(bool? buffering) {
    _debugIsBufferingOverride = buffering;
  }

  /// TODO-1297：首帧解码出画**且**已不再缓冲——「首开可挂载 [Video]」的完整就绪判据。
  ///
  /// TODO-1276 只用 [hasFirstFrame]（宽高解码出画）当就绪判据，但**首帧已解码 != 可稳定
  /// 起播**：网络流常在解码出首帧（宽高就绪，[hasFirstFrame] 翻真）时仍在缓冲
  /// （`paused-for-cache`），页面据 [hasFirstFrame] 提前挂载 [Video] 后，media_kit
  /// 自带缓冲圈接着盖住画面——正是 TODO-1276 想消除的「第二个圈」，而进度条的
  /// 已缓冲填充（`demuxer-cache-time`）此刻已可见，用户看到「进度条显示已经缓冲了、
  /// 但还在加载」（TODO-1297）。故首开就绪必须叠加 [isBuffering] 取反：让 Fushi 页级
  /// 上下文加载层（[VideoLoadingOverlay]，带返回按钮、绝不困死用户）覆盖整个
  /// 解码 + 缓冲窗口，直到有稳定帧且缓冲结束再让位给 media_kit，杜绝冗余第二个圈。
  ///
  /// 纯音频没有首帧可等：媒体一打开（[mediaOpened]）就算有「画面」（页面垫封面），
  /// 否则每首曲目都要白等 2.5 秒兜底定时器才起播。
  bool get isReadyForFirstPaint => readyForFirstPaint(
    videoWidth,
    videoHeight,
    isBuffering,
    audioOnlyOpened: isAudioOnly && _mediaOpened,
  );

  /// 本次 [load] 的本地媒体是否是纯音频文件（按扩展名，见 [isAudioOnlyMediaPath]）。
  bool get isAudioOnly {
    final String? path = _videoPath;
    return path != null && isAudioOnlyMediaPath(path);
  }

  /// 纯函数：首帧已出画（或纯音频已打开）且未在缓冲即视为首开可挂载。抽出便于
  /// 守卫测试（media_kit 视频无法离屏跑，只能测这层判据逻辑）。
  @visibleForTesting
  static bool readyForFirstPaint(
    int? width,
    int? height,
    bool buffering, {
    bool audioOnlyOpened = false,
  }) => (framePresent(width, height) || audioOnlyOpened) && !buffering;

  /// 当前音画延迟（毫秒）；设置面板显示用。
  int get delayMs => _delayMs;

  /// 观看统计用的字幕轴换算（[VideoPlaybackSource.subtitleDelayMs]）：与
  /// [_syncCueForPosition] 求当前 cue 同一个 [_delayMs]。
  @override
  int get subtitleDelayMs => _delayMs;

  /// 当前播放倍速；未 [load] 时回退最近一次 [setSpeed] 之值（构造默认 1.0）。
  @override
  double get speed => _player?.state.rate ?? _lastSpeed;

  double get volume => _player?.state.volume ?? _lastVolume;

  /// 音量上限（百分比）：用户在 mpv 配置里选的 [VideoMpvConfig.volumeMax]（100 /
  /// 150 / 200）；网页播放后端是 HTML video，音量最大就是 100%。所有音量入口
  /// （[setVolume] / [adjustVolume] / [toggleMute] / 页面滑条与手势）一律按它 clamp。
  double get maxVolume =>
      isWebBackend ? 100.0 : _mpvConfig.volumeMax.toDouble();

  /// 最近一次请求的可听音量目标（不含静音），不读 libmpv 异步滞后的 `state.volume`。
  double get requestedVolume => _lastVolume;

  bool get muted => _muted;

  /// 截取当前解码帧为 JPEG 字节（制卡截图用）。未 [load] / 截帧失败返回 null（libmpv
  /// 拒绝的原因进错误日志，见 [_captureNativeFrame]）。
  /// 播放器自绘的轨道没有 Flutter 文本 cue，只能在抓取当前帧时一起截下。
  Future<Uint8List?> screenshot({bool includePlayerSubtitles = false}) async {
    final Player? player = _player;
    if (player == null) return null;
    final bool subtitles =
        includePlayerSubtitles && isPlayerRenderedSubtitleActive;
    if (!hasNativePlayer) {
      return player.screenshot(
        format: 'image/jpeg',
        includeLibassSubtitles: subtitles,
      );
    }
    return _captureNativeFrame(
      _FrameCaptureUse.still,
      format: 'image/jpeg',
      synchronized: true,
      includeLibassSubtitles: subtitles,
    );
  }

  /// 本次 load 里已记过「截帧被 libmpv 拒绝」的用途：智能遮布每秒都在抽帧，同一个
  /// 原因每次 load 每种用途只记一条。
  final Set<_FrameCaptureUse> _frameCaptureFailuresLogged =
      <_FrameCaptureUse>{};
  int _frameCaptureFailuresLoadToken = -1;

  /// libmpv 截帧的唯一入口（制卡截图 / 暂停 OCR / 智能遮布）：结果码不丢，被拒时
  /// 连同 `hwdec-current` 进错误日志（每次 load 每种用途一条），调用方照旧拿 null。
  Future<Uint8List?> _captureNativeFrame(
    _FrameCaptureUse use, {
    required String format,
    required bool synchronized,
    required bool includeLibassSubtitles,
    Uint8List? Function(int width, int height, int stride, Uint8List bgra)?
    rawTransform,
  }) async {
    final PlatformPlayer? native = _player?.platform;
    if (native is! NativePlayer) return null;
    final int loadToken = _loadToken;
    final VideoFrameCapture capture = await captureNativeVideoFrame(
      native,
      format: format,
      synchronized: synchronized,
      includeLibassSubtitles: includeLibassSubtitles,
      rawTransform: rawTransform,
    );
    final VideoFrameCaptureFailure? failure = capture.failure;
    if (failure != null) {
      if (_frameCaptureFailuresLoadToken != loadToken) {
        _frameCaptureFailuresLoadToken = loadToken;
        _frameCaptureFailuresLogged.clear();
      }
      if (_frameCaptureFailuresLogged.add(use)) {
        ErrorLogService.instance.log('video.frameCapture.${use.name}', failure);
      }
    }
    return capture.bytes;
  }

  /// 截取当前帧并合成 libmpv 自绘的字幕（mpv `screenshot-raw subtitles`），不透明 RGBA
  /// 像素。
  ///
  /// 图形字幕（PGS / VobSub / DVB）只存在于 libmpv 的渲染里，Dart 侧没有 cue；图形
  /// 字幕查词（`graphic_subtitle_ocr.dart`）靠这张合成帧做 OCR。像素无损，且**不编码**：
  /// 补丁格式 `image/x-fushi-bgra` 在截帧 isolate 上把 mpv 的 BGRA 直接换成 RGBA 交回，
  /// OCR 引擎直接吃像素（#3828 测量：以前编 PNG 约 0.9 s，编码 + 解码占整条链约 95%）。
  /// 网页播放后端只能拿到编码截图，原生解码成像素（几十毫秒）。未 [load] / 截帧失败
  /// 返回 null。
  Future<OcrRgbaImage?> captureFrameWithSubtitles() async {
    final Player? player = _player;
    if (player == null) return null;
    if (!hasNativePlayer) {
      final Uint8List? png = await player.screenshot(
        format: 'image/png',
        includeLibassSubtitles: true,
      );
      if (png == null) return null;
      return runIsolateWithRoots(() => decodeOcrRgbaImageNative(png));
    }
    // 不占 Player 的串行锁（BUG-3645）：持锁期间 play() / pause() 都得排队。补丁里
    // 持锁截帧本来也只锁取原始帧、编码在锁外（BUG-5027），这里连取帧也不排队，暂停
    // OCR 开着时按继续播放不等它。
    // 公开的 Player.screenshot 不透传 synchronized，只能直接调 NativePlayer。截帧在
    // 辅助 isolate 上跑，句柄销毁前会等它（media_kit 补丁登记进
    // `_offThreadNativeCalls`）。
    final Uint8List? bytes = await _captureNativeFrame(
      _FrameCaptureUse.ocr,
      format: kRawVideoFrameFormat,
      includeLibassSubtitles: true,
      synchronized: false,
      rawTransform: rawVideoFrameRgbaTransform,
    );
    return parseRawVideoFrameRgba(bytes);
  }

  /// 截取当前解码帧在整帧比例矩形 [fraction] 内的一块 RGBA 像素（只有视频，不合成
  /// 字幕；不做 PNG / JPEG 编码），给持续抽帧的智能遮布用。裁剪在截帧 isolate 上就地
  /// 做完，只有这一小块传回来。非 libmpv 后端 / 未 [load] / 截帧失败 / 裁剪为空返回
  /// null。
  ///
  /// 与 [captureFrameWithSubtitles] 一样不占 Player 的串行锁（BUG-3645），截帧在辅助
  /// isolate 上跑，句柄销毁前会等它。
  Future<RawVideoFrameCrop?> captureRawFrameCrop(Rect fraction) async {
    final Player? player = _player;
    if (player == null || !hasNativePlayer) return null;
    final Uint8List? bytes = await _captureNativeFrame(
      _FrameCaptureUse.mask,
      format: kRawVideoFrameFormat,
      includeLibassSubtitles: false,
      synchronized: false,
      rawTransform: rawVideoFrameCropTransform(fraction),
    );
    return parseRawVideoFrameCrop(bytes);
  }

  /// 把播放器轴 `[startMs, endMs]` 这段**已缓冲**的远端流原样落成本地文件
  /// （libmpv `dump-cache`），给在线视频制卡当本地抽取源（见 [CachedMediaSnapshot]）。
  ///
  /// 只对网络流生效；本地文件本来就能本地抽，返回 null。这段不在缓冲里（已被挤出后向
  /// 缓冲 / 用户刚跳过来）、非 libmpv 后端、落盘失败、等待期间换集或销毁，都返回 null
  /// ——调用方据此回到远端抽取，永不因为落盘而制不出卡。
  ///
  /// 起点在缓冲里、尾巴还没下载到（在一句中途点制卡）时最多等 [tailWait]：前向缓冲
  /// 正在往后读，通常不到一秒就覆盖句尾。落盘本身同步完成（实测 7～109 ms）。
  Future<CachedMediaSnapshot?> snapshotCachedRange({
    required int startMs,
    required int endMs,
    required String outputPath,
    Duration tailWait = const Duration(seconds: 8),
  }) async {
    final Player? player = _player;
    if (player == null || !_sourceIsNetwork) return null;
    final int loadToken = _loadToken;
    final Stopwatch waited = Stopwatch()..start();
    while (true) {
      final String raw = await _getMpvProperty('demuxer-cache-state');
      if (!_isCurrentLoad(player, loadToken)) return null;
      final MpvCacheDumpDecision decision = planMpvCacheDump(
        ranges: parseMpvSeekableRanges(raw),
        startMs: startMs,
        endMs: endMs,
      );
      final MpvCacheDumpPlan? plan = decision.plan;
      if (plan != null) {
        try {
          await _deleteSnapshotFile(outputPath);
          await (player.platform as dynamic).command(
            mpvDumpCacheCommand(plan, outputPath),
          );
        } catch (_) {
          // dump 中途失败可能留下半截文件：调用方拿到 null 不会再管这个路径。
          await _deleteSnapshotFile(outputPath);
          return null;
        }
        // 落盘成功但等待期间换了集 / 空文件：这份副本不会交给任何人，就地删掉，
        // 不在临时目录里越攒越多。判存在 / 长度是异步的（BUG-5605），换集检查放在
        // 它们**之后**：否则检查完、await 期间换了集，照样把上一集的副本交出去。
        final File out = File(outputPath);
        final bool written = await out.exists() && await out.length() > 0;
        if (!written || !_isCurrentLoad(player, loadToken)) {
          await _deleteSnapshotFile(outputPath);
          return null;
        }
        return CachedMediaSnapshot(path: outputPath, zeroMs: plan.zeroMs);
      }
      if (!decision.waitForTail || waited.elapsed >= tailWait) return null;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (!_isCurrentLoad(player, loadToken)) return null;
    }
  }

  /// 删掉一份不再交出去的缓冲副本。删不掉（被占用 / 已不在）不影响制卡：调用方
  /// 已经拿到 null、会回到远端抽取；这里只是不留垃圾。
  static Future<void> _deleteSnapshotFile(String path) async {
    try {
      final File file = File(path);
      if (await file.exists()) await file.delete();
    } on FileSystemException catch (e) {
      debugPrint('[video] cached snapshot cleanup failed: $path: $e');
    }
  }

  /// 当前视频可用的字幕轨（含内嵌轨）；未 [load] 时为空。
  ///
  /// 为运行时切换 + Phase 1 内嵌字幕功能预留；无法纯单测（需真实 libmpv
  /// player），靠 analyze 验证编译。
  ///
  /// 不含给 Lua 脚本挂的字幕镜像轨（[isLuaSubtitleMirrorTrack]）——它不是用户的字幕源。
  List<SubtitleTrack> get subtitleTracks => <SubtitleTrack>[
    for (final SubtitleTrack track
        in _player?.state.tracks.subtitle ?? const <SubtitleTrack>[])
      if (!isLuaSubtitleMirrorTrack(track)) track,
  ];

  /// libmpv 当前选中的字幕轨 id（`no` = 关、`auto` = 交给 mpv、其余为真实轨）；
  /// 未 [load] 为 null。远端内嵌轨的 libmpv 自绘回落（BUG-2590）用它取证。
  /// 选中的是 Lua 字幕镜像轨时按 `no` 报（libmpv 并没有在用任何真实字幕轨）。
  String? get activeSubtitleTrackId {
    final SubtitleTrack? track = _player?.state.track.subtitle;
    if (track == null) return null;
    return isLuaSubtitleMirrorTrack(track) ? 'no' : track.id;
  }

  /// 当前选中字幕轨声明的语言（BCP-47 / ISO-639，视打包者而定）。没有轨、轨未声明
  /// 语言、或值是 mpv 的占位（`und` / `auto` / `no`）时返回 null。
  ///
  /// 用途：字幕字体链的第二档真值（用户对本视频手动指定 > **这里** > 全局默认）。
  /// 内嵌轨的 language 常被打包者写错或干脆不写，外挂 SRT 更是基本没有，所以它只能
  /// 当线索用，不能当唯一依据——这正是 VideoBooks.language 手动指定存在的理由。
  String? get currentSubtitleLanguage {
    final String? resolvedId = isBlurayNavigationSession
        ? resolvedDiscSubtitleTrackId
        : null;
    final String? language =
        (isBlurayNavigationSession
                ? subtitleTracks
                      .where((SubtitleTrack track) => track.id == resolvedId)
                      .firstOrNull
                      ?.language
                : _player?.state.track.subtitle.language)
            ?.trim();
    if (language == null || language.isEmpty) return null;
    const Set<String> placeholders = <String>{'und', 'auto', 'no', 'unknown'};
    if (placeholders.contains(language.toLowerCase())) return null;
    return language;
  }

  /// 切换字幕轨（运行时 / Phase 1 预留）。未 [load] 时 no-op 安全。
  Future<void> selectSubtitleTrack(SubtitleTrack track) async {
    claimDiscTrackOwnership();
    // 关字幕 / 切到文本 overlay 都经 `no()`（图形轨改走 [selectEmbeddedGraphicTrack]
    // 的裸 `player.setSubtitleTrack`，不经此处）→ 离开图形渲染，复位图形标志（BUG-301）。
    // 这是纯 Dart 同步状态，与 await 后的原生下发无关：必须在 player 空判 / await 之前
    // 无条件执行，否则未 [load] 时关字幕不复位标志（回归 BUG-301）。
    final bool leavingGraphic = track.id == 'no' && _graphicSubtitleActive;
    if (track.id == 'no') _graphicSubtitleActive = false;
    // 离开图形渲染：在途的整轨抽取（网络流要读整条流）随之撤销，选轨期间持有的 host
    // 整轨放下。
    if (leavingGraphic) _leaveGraphicTimingSource();
    final Player? player = _player;
    if (player == null) return; // 未 load：原生下发 no-op，标志已复位即可。
    // 关字幕（`no()`）是高频路径（[_selectSubtitleOff]）：await libmpv 原生下发期间用户
    // 随时可能退出页面 / 换集，触发 [dispose]（`_loadToken++` + `unawaited(_player.dispose())`
    // 异步释放底层 libmpv NativePlayer + `_player = null`）。若仍向这里捕获的局部 [player]
    // 引用（已释放 / 已被新 load 接管的 handle）下发 setSubtitleTrack，就是原生
    // use-after-free（访问违例，AMD 更敏感）。与 [selectEmbeddedGraphicTrack] / [load]
    // 一致：await 前捕获 loadToken 快照，await 后用 [_isCurrentLoad] 双判据
    // （player identity + loadToken）重校验，过期立即放弃（TODO-409）。
    final int loadToken = _loadToken;
    final int discGeneration = _discTitleGeneration;
    await player.setSubtitleTrack(track);
    if (!_isCurrentLoad(player, loadToken)) return; // await 期间换片/销毁：放弃下发。
    if (_discTitleGeneration != discGeneration) return;
    // `no()` 把镜像轨一起取消选中了；文本 overlay 仍在时重新挂上（#2014）。
    if (track.id == 'no') _scheduleLuaSubtitleMirrorSync();
    // BUG-3104：图形字幕的 seek 预读只为它开；离开图形渲染就还原 mpv 默认值。
    if (leavingGraphic) {
      await applySubtitleMpvPropertiesToPlayer(
        player,
        buildDefaultSubtitleSeekPrerollProperties(),
      );
    }
  }

  /// 把内嵌**图形**字幕轨（PGS/DVD 等位图，无法转文本 cue）交给 libmpv 当画面字幕
  /// 渲染——用户看得到字幕（不可逐字查词，BUG-122 选定的兜底）。
  ///
  /// [streamIndex] 是 ffmpeg `-map 0:s:N` 的相对序号，映射到 libmpv
  /// `tracks.subtitle`（`[auto, no, real0, real1…]` demux 顺序，去 auto/no 后第 N
  /// 条，与 [currentAudioStreamIndex] 同范式）。等字幕轨列表就绪后选轨并清空可点
  /// overlay（图形轨无文本）。选中返回 true；未 [load] / 轨未就绪 / 序号越界返回
  /// false（调用方据此提示失败）。
  ///
  /// 选中后这条轨的逐句时间表从两条来源合成（见 `video_graphic_subtitle_timing.part.dart`）：
  /// 边播边记恒开；整轨抽取按 [timingInput]（调用方显式给的来源，如互联 host 回传的
  /// 整轨），缺省按当前播放源推导（本地文件 / 网络流）。
  ///
  /// [pick]：谁在选、途中什么情况下让位（见 [SubtitleTrackPick]）。
  Future<bool> selectEmbeddedGraphicTrack(
    int streamIndex, {
    required SubtitleTrackPick pick,
    GraphicSubtitleTimingInput? timingInput,
  }) async {
    claimDiscTrackOwnership();
    final Player? player = _player;
    if (player == null) return false;
    // 图形轨就绪等待最长 5s（[_waitUntilSubtitleTracksReady]），其后还有 3 次连续
    // 的原生下发（[setSubtitleTrack] + 两次 [applySubtitleMpvPropertiesToPlayer]）。
    // 这段窗口里用户随时可能退出页面 / 换集，触发 [dispose]（`_loadToken++` +
    // `unawaited(_player.dispose())` 异步释放底层 libmpv NativePlayer）。若仍用这里
    // 捕获的局部 [player] 引用向已释放 handle 下发 setProperty/setSubtitleTrack，就是
    // 原生 use-after-free（访问违例）。与本文件其它异步 mpv 路径
    // （[load] / [_refreshChaptersForLoad] 等）一致，**每个 await 后都用
    // [_isCurrentLoad] 双判据（player identity + loadToken）重校验**，过期立即放弃下发。
    final int loadToken = _loadToken;
    final int discGeneration = _discTitleGeneration;
    final _SlotPick turn = _SlotPick(this, _primarySlot, pick);
    // 等**目标序号那条轨**解析就绪（不是「任意一条」），否则容器多轨逐条异步解析时
    // 越界早退放弃（TODO-1295 同款竞态，与副字幕一致）。
    await _waitUntilSubtitleTracksReady(player, minTrackCount: streamIndex + 1);
    if (!_isCurrentLoad(player, loadToken)) return false; // 等待期间换片/销毁。
    if (_discTitleGeneration != discGeneration) return false;
    final List<SubtitleTrack> real = player.state.tracks.subtitle
        .where(_isRealSubtitleTrack)
        .toList(growable: false);
    if (streamIndex < 0 || streamIndex >= real.length) return false;
    if (turn.superseded) return false;
    // 重新选**同一条**图形轨（同一次 load、同一个原盘标题、同一份取数来源）：逐句
    // 时间表与在途的整轨抽取都还属于它，不作废——否则没开模糊档时控制器是抽取的唯一
    // 等待者，撤销会把 ffmpeg 杀掉从头再抽（BUG-4994）。原生下发照常重做（幂等）。
    final bool reselectingActiveTrack =
        _graphicSubtitleActive &&
        _graphicSubtitleStreamIndex == streamIndex &&
        _graphicSubtitleCodec == real[streamIndex].codec &&
        _graphicSubtitleDiscGeneration == discGeneration &&
        timingInput == _graphicTimingInputOverride;
    if (!reselectingActiveTrack) {
      // 图形字幕走 libmpv 画面渲染，清掉可点 overlay（无文本可查词）。上一条图形轨的
      // 逐句时间表作废（两张表清空、世代 +1，在途抽取撤销、迟到结果丢弃）。
      setCues(const <AudioCue>[]);
      _resetGraphicTimingTables();
    }
    turn.claim();
    await player.setSubtitleTrack(real[streamIndex]);
    if (!_isCurrentLoad(player, loadToken)) return false; // 选轨后换片/销毁。
    if (_discTitleGeneration != discGeneration) return false;
    if (turn.superseded) return false;
    // 图形 PGS 轨是 BUG-190 字幕抑制（sub-visibility=no）的唯一例外：位图字幕没有文本
    // cue，只能靠 libmpv 画面渲染。显式打开 sub-visibility=yes 覆盖 load 时设的 no，
    // 否则用户选了图形字幕却看不到（回归 BUG-122）。sub-auto 仍保持 no（轨由这里显式
    // 选定，不交给 mpv 自动选）。
    await applySubtitleMpvPropertiesToPlayer(
      player,
      buildGraphicSubtitleVisibilityProperties(),
    );
    if (!_isCurrentLoad(player, loadToken)) return false; // 设可见性后换片/销毁。
    if (_discTitleGeneration != discGeneration) return false;
    if (turn.superseded) return false;
    // BUG-3104：往回跳到一句图形字幕中间时那句要立刻出现——让 demuxer 从 seek 目标前
    // 预读，把那句的开始包读进来（见 [buildGraphicSubtitleSeekPrerollProperties]）。
    final bool matroska = isMatroskaFileFormat(await _readFileFormat(player));
    if (!_isCurrentLoad(player, loadToken)) return false;
    if (_discTitleGeneration != discGeneration) return false;
    if (turn.superseded) return false;
    await applySubtitleMpvPropertiesToPlayer(
      player,
      buildGraphicSubtitleSeekPrerollProperties(matroska: matroska),
    );
    if (!_isCurrentLoad(player, loadToken)) return false;
    if (_discTitleGeneration != discGeneration) return false;
    if (turn.superseded) return false;
    // 进入图形轨渲染：标记图形模式，并把当前字幕调轴（[_delayMs]）下发到 libmpv
    // `sub-delay`——否则图形字幕忽略 Dart 侧 cue 偏移，调轴滑条对它无效（BUG-301）。
    _graphicSubtitleActive = true;
    _graphicSubtitleVisible = true;
    _graphicSubtitleStreamIndex = streamIndex;
    _graphicSubtitleCodec = real[streamIndex].codec;
    _graphicSubtitleDiscGeneration = discGeneration;
    await applySubtitleMpvPropertiesToPlayer(
      player,
      buildSubtitleDelayProperty(_delayMs),
    );
    if (!_isCurrentLoad(player, loadToken)) return false;
    if (_discTitleGeneration != discGeneration) return false;
    if (turn.superseded) return false;
    // 边播边记：挂 `sub-start` / `sub-end` 观测（每个 Player 一次），并先记下选轨时
    // 正在显示的那句（观测只报之后的变化）。
    await _ensureGraphicLiveObserver(player);
    if (!_isCurrentLoad(player, loadToken)) return false;
    if (_discTitleGeneration != discGeneration) return false;
    if (turn.superseded) return false;
    _requestGraphicLiveSample(player);
    // 同一条轨：抽取还在途，或已经抽到了，就沿用；只有两者都没有（上次没取到）才再要。
    if (reselectingActiveTrack &&
        (_graphicTimingCancel != null ||
            _graphicExtractedTimingCues.isNotEmpty)) {
      return true;
    }
    _setGraphicTimingInputOverride(timingInput);
    _loadGraphicSubtitleTimings(
      streamIndex: streamIndex,
      codec: _graphicSubtitleCodec,
    );
    return true;
  }

  /// 当前文件的 mpv `file-format`；非 libmpv / 读不到返回 null。
  Future<String?> _readFileFormat(Player player) async {
    final dynamic native = player.platform;
    if (native == null) return null;
    try {
      final Object? value = await native.getPropertyAsync(
        'file-format',
        waitForInitialization: false,
      );
      return value is String && value.isNotEmpty ? value : null;
    } catch (_) {
      return null;
    }
  }

  /// 把容器内**文本**字幕轨交给 libmpv 解码、但**不画**：保持 `sub-visibility=no`，
  /// 订阅 `sub-text` 把每句连同 `sub-start` / `sub-end` 拼成 cue 喂回可点 overlay
  /// ——可逐字查词、字幕列表边播边累积。用于服务器抽不出内嵌轨、而直出流就是原始
  /// 容器的远端播放（兼容层 Emby，BUG-2590 的回落此前是自绘、不可查词）；不额外读流。
  ///
  /// [streamIndex] 与 [selectEmbeddedGraphicTrack] 同义（去 auto/no 后的第 N 条）。
  /// 选中返回 true；未 [load] / 轨未就绪 / 序号越界返回 false。
  /// [pick] 同 [selectEmbeddedGraphicTrack]。
  Future<bool> selectEmbeddedTextTrackViaPlayer(
    int streamIndex, {
    required SubtitleTrackPick pick,
  }) async {
    claimDiscTrackOwnership();
    final Player? player = _player;
    if (player == null) return false;
    // 与 [selectEmbeddedGraphicTrack] 同一条防 UAF 纪律：每个 await 后重校验。
    final int loadToken = _loadToken;
    final int discGeneration = _discTitleGeneration;
    final _SlotPick turn = _SlotPick(this, _primarySlot, pick);
    await _waitUntilSubtitleTracksReady(player, minTrackCount: streamIndex + 1);
    if (!_isCurrentLoad(player, loadToken)) return false;
    if (_discTitleGeneration != discGeneration) return false;
    final List<SubtitleTrack> real = player.state.tracks.subtitle
        .where(_isRealSubtitleTrack)
        .toList(growable: false);
    if (streamIndex < 0 || streamIndex >= real.length) return false;
    if (turn.superseded) return false;
    // 清掉旧 cue（同时结束上一次回流）；本模式是文本 overlay，不是图形渲染。
    setCues(const <AudioCue>[]);
    turn.claim();
    _graphicSubtitleActive = false;
    _leaveGraphicTimingSource();
    await player.setSubtitleTrack(real[streamIndex]);
    if (!_isCurrentLoad(player, loadToken)) return false;
    if (_discTitleGeneration != discGeneration) return false;
    if (turn.superseded) return false;
    // 显式复位：load 时已是 no，但上一条若是图形轨会被打开过。字幕只由 overlay 画。
    await applySubtitleMpvPropertiesToPlayer(
      player,
      buildSubtitleSuppressionProperties(),
    );
    if (!_isCurrentLoad(player, loadToken)) return false;
    if (_discTitleGeneration != discGeneration) return false;
    if (turn.superseded) return false;
    await applySubtitleMpvPropertiesToPlayer(
      player,
      buildSubtitleDelayProperty(_subtitleDelayMpvMs),
    );
    if (!_isCurrentLoad(player, loadToken)) return false;
    if (_discTitleGeneration != discGeneration) return false;
    if (turn.superseded) return false;
    // 上面几次 await 期间可能已有另一次选轨（起播恢复 + 用户手动选）装上了订阅：
    // 先结束它，否则两个订阅并存、每句处理两遍，旧的直到 player 销毁才释放。
    _stopPlayerDecodedText();
    // 选轨时正显示的那句（订阅前已上报）也要补上。
    final String current = playerSubtitleSlotText(player.state.subtitle, 0);
    late final StreamSubscription<String> sub;
    sub = playerSubtitleSlotChanges(player.stream.subtitle, 0, current).listen((
      String text,
    ) {
      if (!_isCurrentLoad(player, loadToken)) return;
      if (_discTitleGeneration != discGeneration) return;
      unawaited(_onPlayerDecodedText(player, loadToken, sub, text));
    });
    _playerDecodedTextSub = sub;
    if (current.trim().isNotEmpty) {
      unawaited(_onPlayerDecodedText(player, loadToken, sub, current));
    }
    return true;
  }

  /// 把一条**外挂**文本字幕（媒体服务器 / 在线源给的字幕 URL，如 Emby 的外挂 ASS）
  /// 交给 libmpv 按原格式读取、解码但不画，文本回流成可点 cue——与
  /// [selectEmbeddedTextTrackViaPlayer] 同一条回流，只是轨来自 `sub-add <url>` 而不是
  /// 容器（BUG-3191）。用于本端下载 / 解析不出那份字幕时：libass 认的 ASS 写法比本仓
  /// 解析器宽得多，原格式交给它不经任何转换。选中返回 true；未 [load] / 加载失败 /
  /// 播放器已换片返回 false。
  /// [pick] 同 [selectEmbeddedGraphicTrack]。
  Future<bool> selectExternalTextSubtitleViaPlayer(
    String url, {
    required SubtitleTrackPick pick,
  }) async {
    claimDiscTrackOwnership();
    final Player? player = _player;
    if (player == null) return false;
    final int loadToken = _loadToken;
    final int discGeneration = _discTitleGeneration;
    final _SlotPick turn = _SlotPick(this, _primarySlot, pick);
    if (turn.superseded) return false;
    setCues(const <AudioCue>[]);
    turn.claim();
    _graphicSubtitleActive = false;
    _leaveGraphicTimingSource();
    try {
      await player.setSubtitleTrack(SubtitleTrack.uri(url));
    } catch (e) {
      debugPrint('[VideoPlayerController] sub-add failed: $e');
      turn.abandon();
      return false;
    }
    if (!_isCurrentLoad(player, loadToken)) return false;
    if (_discTitleGeneration != discGeneration) return false;
    if (turn.superseded) return false;
    await applySubtitleMpvPropertiesToPlayer(
      player,
      buildSubtitleSuppressionProperties(),
    );
    if (!_isCurrentLoad(player, loadToken)) return false;
    if (_discTitleGeneration != discGeneration) return false;
    if (turn.superseded) return false;
    await applySubtitleMpvPropertiesToPlayer(
      player,
      buildSubtitleDelayProperty(_subtitleDelayMpvMs),
    );
    if (!_isCurrentLoad(player, loadToken)) return false;
    if (_discTitleGeneration != discGeneration) return false;
    if (turn.superseded) return false;
    _stopPlayerDecodedText();
    final String current = playerSubtitleSlotText(player.state.subtitle, 0);
    late final StreamSubscription<String> sub;
    sub = playerSubtitleSlotChanges(player.stream.subtitle, 0, current).listen((
      String text,
    ) {
      if (!_isCurrentLoad(player, loadToken)) return;
      if (_discTitleGeneration != discGeneration) return;
      unawaited(_onPlayerDecodedText(player, loadToken, sub, text));
    });
    _playerDecodedTextSub = sub;
    if (current.trim().isNotEmpty) {
      unawaited(_onPlayerDecodedText(player, loadToken, sub, current));
    }
    return true;
  }

  /// [selectEmbeddedTextTrackViaPlayer] 的**副字幕**版（远端直出容器、服务器抽不出
  /// 该轨时的副字幕回落）：libmpv `secondary-sid` 选中这条轨、`secondary-sub-visibility=no`
  /// 只解码不画，`secondary-sub-text` + `secondary-sub-start` / `secondary-sub-end`
  /// 回流成副 cue 进可点 overlay 副层——与主字幕同样零额外流量、可逐字查词。
  ///
  /// 与主字幕回流互不干扰：两条轨在 libmpv 里是 `sid` / `secondary-sid` 两个槽，
  /// media_kit 同一条 `stream.subtitle` 上报 `[主, 副]`，两边各自只响应自己那一槽的变化
  /// （[playerSubtitleSlotChanges]）。[streamIndex] 语义同 [selectEmbeddedTextTrackViaPlayer]。
  Future<bool> selectEmbeddedSecondaryTextTrackViaPlayer(
    int streamIndex, {
    required SubtitleTrackPick pick,
  }) async {
    claimDiscTrackOwnership();
    final Player? player = _player;
    if (player == null) return false;
    final int loadToken = _loadToken;
    final int discGeneration = _discTitleGeneration;
    final _SlotPick turn = _SlotPick(this, _secondarySlot, pick);
    await _waitUntilSubtitleTracksReady(player, minTrackCount: streamIndex + 1);
    if (!_isCurrentLoad(player, loadToken)) return false;
    if (_discTitleGeneration != discGeneration) return false;
    final List<SubtitleTrack> real = player.state.tracks.subtitle
        .where(_isRealSubtitleTrack)
        .toList(growable: false);
    if (streamIndex < 0 || streamIndex >= real.length) return false;
    if (turn.superseded) return false;
    // 同一条轨不能同时占主、副两个槽：libmpv 对 `secondary-sid` 报「Track already
    // selected」后静默不切，照常返回 true 就会一直等不到副字幕、还提示「随播放出现」。
    if (player.state.track.subtitle.id == real[streamIndex].id) return false;
    // 清掉旧副 cue（同时结束上一次副字幕回流）。
    setSecondaryCues(const <AudioCue>[]);
    turn.claim();
    // 先关可见性再选轨：顺序反过来 libmpv 会把副字幕画进画面一瞬。
    await applySubtitleMpvPropertiesToPlayer(
      player,
      buildSecondarySubtitleDecodeProperties(real[streamIndex].id),
    );
    if (!_isCurrentLoad(player, loadToken)) return false;
    if (_discTitleGeneration != discGeneration) return false;
    if (turn.superseded) return false;
    // await 期间另一次选副轨已装上订阅：先结束它（同主字幕那条纪律）。
    _stopSecondaryPlayerDecodedText(resetPlayerTrack: false);
    final String current = playerSubtitleSlotText(player.state.subtitle, 1);
    late final StreamSubscription<String> sub;
    sub = playerSubtitleSlotChanges(player.stream.subtitle, 1, current).listen((
      String text,
    ) {
      if (!_isCurrentLoad(player, loadToken)) return;
      if (_discTitleGeneration != discGeneration) return;
      unawaited(_onSecondaryPlayerDecodedText(player, loadToken, sub, text));
    });
    _secondaryPlayerDecodedTextSub = sub;
    if (current.trim().isNotEmpty) {
      unawaited(_onSecondaryPlayerDecodedText(player, loadToken, sub, current));
    }
    return true;
  }

  /// 当前是否由 libmpv 解码副字幕轨回流成副 cue
  /// （[selectEmbeddedSecondaryTextTrackViaPlayer]）。播放页取证钩子用。
  bool get isSecondaryPlayerDecodedTextSubtitleActive =>
      _secondaryPlayerDecodedTextSub != null;

  /// 结束副字幕回流。[resetPlayerTrack] 为 true 时顺手把 libmpv `secondary-sid`
  /// 放回 `no`：副字幕换成文件源 / 关闭后 libmpv 不必再解码那条轨。
  void _stopSecondaryPlayerDecodedText({bool resetPlayerTrack = true}) {
    final StreamSubscription<String>? sub = _secondaryPlayerDecodedTextSub;
    _secondaryPlayerDecodedTextSub = null;
    _secondaryPlayerDecodedProvisionalCue = null;
    if (sub == null) return;
    unawaited(sub.cancel());
    final Player? player = _player;
    if (resetPlayerTrack && player != null) {
      unawaited(
        applySubtitleMpvPropertiesToPlayer(player, const <String, String>{
          'secondary-sid': 'no',
        }),
      );
    }
  }

  Future<void> _onSecondaryPlayerDecodedText(
    Player player,
    int loadToken,
    StreamSubscription<String> sub,
    String text,
  ) async {
    if (!identical(sub, _secondaryPlayerDecodedTextSub)) return;
    final int positionAtEvent = player.state.position.inMilliseconds;
    final AudioCue? provisional = _secondaryPlayerDecodedProvisionalCue;
    if (provisional != null) {
      _secondaryPlayerDecodedProvisionalCue = null;
      closePlayerDecodedCue(provisional, positionAtEvent);
    }
    if (text.trim().isEmpty) return;
    final int? startMs = parseMpvSecondsToMs(
      await _getMpvProperty('secondary-sub-start'),
    );
    final int? endMs = parseMpvSecondsToMs(
      await _getMpvProperty('secondary-sub-end'),
    );
    // 与主字幕同一道核对：起止时间是事件到达后才读的，对不上当前文本就丢弃。
    final String nowText = await _getMpvProperty('secondary-sub-text');
    if (!_isCurrentLoad(player, loadToken)) return;
    if (!identical(sub, _secondaryPlayerDecodedTextSub)) return;
    if (nowText.replaceAll('\r\n', '\n').trim() !=
        text.replaceAll('\r\n', '\n').trim()) {
      return;
    }
    final AudioCue? cue = buildPlayerDecodedCue(
      text: text,
      startMs: startMs,
      endMs: endMs,
      positionMs: positionAtEvent,
    );
    if (cue == null) return;
    if (endMs == null || endMs <= cue.startMs) {
      _secondaryPlayerDecodedProvisionalCue = cue;
    }
    // 副字幕只有活动集一种下标状态，由 [_syncCueForPosition] 按位置整份重算，
    // 不需要主字幕那套插入平移。
    _chosenSecondaryCues = mergePlayerDecodedCue(
      _chosenSecondaryCues,
      cue,
    ).cues;
    _refreshSecondaryCues();
    _syncCueForPosition(
      player.state.position.inMilliseconds,
      persistPosition: false,
    );
    notifyListeners();
  }

  /// 当前是否由 libmpv 解码内嵌文本轨、文本回流成可点 cue
  /// （[selectEmbeddedTextTrackViaPlayer]）。播放页取证钩子用。
  bool get isPlayerDecodedTextSubtitleActive => _playerDecodedTextSub != null;

  void _stopPlayerDecodedText() {
    unawaited(_playerDecodedTextSub?.cancel());
    _playerDecodedTextSub = null;
    _playerDecodedProvisionalCue = null;
    // 回流一停，「先播后补」的桥也就断了：之后到的完整 cue 不能再装回来。
    _embeddedTextBridge = null;
  }

  /// 本地内封文本轨「先播后补」的桥（[beginEmbeddedTextBridge]）。非 null = 播放器
  /// 正在解码这条轨顶着，完整 cue 列表到了可以经 [completeEmbeddedTextBridge] 换上；
  /// 任何换字幕源的动作（[setCues] / 别的选轨 / [load] / [dispose]）都经
  /// [_stopPlayerDecodedText] 把它清掉。
  Object? _embeddedTextBridge;

  /// 主字幕换源的世代：每次 [setCues]（换字幕文件 / 关字幕 / 选别的轨 / 换片）+1。
  /// 后台自动加载据此判「期间用户是否自己换过字幕」（[_loadEmbeddedSubtitleIfNeeded]）。
  ///
  /// 只认「换了字幕源」：同一个源补全 / 追加 cue（内封轨抽完经
  /// [completeEmbeddedTextBridge] 换上完整列表、图形字幕 OCR 边识别边经
  /// [updateCuesInSameSource] 发布、播放器解码回流逐句累积）时间轴不变，**不** +1，
  /// 否则跨 await 的自动对轴会把同一源的结果误判为过期、无声丢弃。
  int get _cueSourceEpoch => _primarySlot.sourceEpoch;

  /// 主 / 副字幕各是一个槽，选轨的让位按槽判（[_SlotPick]）。
  final _SubtitleSlot _primarySlot = _SubtitleSlot();
  final _SubtitleSlot _secondarySlot = _SubtitleSlot();

  /// [_cueSourceEpoch] 的只读视图：页面上跨 await 的字幕操作（自动对轴）据此判
  /// 「期间主字幕是否换过源」，换过就丢弃旧结果。
  int get cueSourceEpoch => _cueSourceEpoch;

  /// 本地视频的内封文本轨要整轨抽取（慢盘上一分钟以上）时，先借播放器解码这条轨，
  /// 文本即时回流成可点 cue（与远端直出容器的 [selectEmbeddedTextTrackViaPlayer]
  /// 同一条回流：可查词、可制卡，字幕列表边播边累积），抽完再由
  /// [completeEmbeddedTextBridge] 换成完整列表。播放器本来就在 demux 这个文件，不额外
  /// 读盘。
  ///
  /// [streamIndex] 是 ffmpeg `0:s:N` 的相对序号（与 [SubtitleSource.streamIndex]、
  /// [selectEmbeddedGraphicTrack] 同义）。返回桥的令牌；选不上（未 load / 轨未就绪 /
  /// 越界 / 等待期间已换片 / 按 [pick] 让了位）返回 null，调用方照旧等完整列表。
  Future<Object?> beginEmbeddedTextBridge(
    int streamIndex, {
    required SubtitleTrackPick pick,
  }) async {
    // 蓝光导航会话里播放器的字幕轨属于当前 title，与 ffmpeg 对整盘文件的相对序号对不上。
    if (isBlurayNavigationSession) return null;
    final bool shown = await selectEmbeddedTextTrackViaPlayer(
      streamIndex,
      pick: pick,
    );
    if (!shown || _playerDecodedTextSub == null) return null;
    final Object token = Object();
    _embeddedTextBridge = token;
    return token;
  }

  /// [token] 这座桥还在（播放器仍在解码那条轨顶着、期间没换过字幕源）。
  bool isEmbeddedTextBridgeLive(Object token) =>
      identical(_embeddedTextBridge, token);

  /// 整轨抽取完成：把 [token] 那座桥上边播边累积的 cue 换成完整列表 [cues]，并让
  /// 播放器停止解码字幕轨。桥已断（期间用户换了源 / 换片）返回 false、什么都不动。
  ///
  /// 换装与「按当前位置重算当前句」之间不通知监听者，所以没有一刻是空字幕：
  /// [_replaceCues] 清空当前句后，[_syncCueForPosition] 立刻按播放位置从完整列表里
  /// 找回同一句（同一条轨、同一个时间轴，起止与回流的那句一致），之后才通知。完整
  /// 列表整份替换回流列表，不会出现同一句两份。
  bool completeEmbeddedTextBridge(Object token, List<AudioCue> cues) {
    if (!identical(_embeddedTextBridge, token)) return false;
    final Player? player = _player;
    // 同一条轨的完整列表补上边播边累积的那份：字幕源没换，不推进换源世代。
    _replaceCues(cues, newSource: false);
    if (player != null) {
      // 当前句找回时它自己会通知；下面再无条件通知一次，让列表等监听者拿到新列表。
      _syncCueForPosition(
        player.state.position.inMilliseconds,
        persistPosition: false,
      );
      // 字幕只由 overlay 画；播放器不必再解码这条轨。
      unawaited(selectSubtitleTrack(SubtitleTrack.no()));
    }
    notifyListeners();
    return true;
  }

  Future<void> _onPlayerDecodedText(
    Player player,
    int loadToken,
    StreamSubscription<String> sub,
    String text,
  ) async {
    // 只处理仍是当前那条订阅的事件：已被替换 / 结束的订阅迟到的句子一律丢弃。
    if (!identical(sub, _playerDecodedTextSub)) return;
    final int positionAtEvent = player.state.position.inMilliseconds;
    // 上一句的暂定时长按真实变化时刻收尾（空串 = 句间空档，同样是收尾时机）。
    final AudioCue? provisional = _playerDecodedProvisionalCue;
    if (provisional != null) {
      _playerDecodedProvisionalCue = null;
      // 列表里这条可能是手改副本：收尾落在字幕源那条上。
      closeProvisionalCueEnd(provisional, positionAtEvent);
      // 双语拆开时同一句另有整句与另一行两份，终点一起收。
      for (final AudioCue peer in _playerDecodedProvisionalPeers) {
        closePlayerDecodedCue(peer, positionAtEvent);
      }
      _playerDecodedProvisionalPeers = const <AudioCue>[];
    }
    if (text.trim().isEmpty) return;
    final int? startMs = parseMpvSecondsToMs(
      await _getMpvProperty('sub-start'),
    );
    final int? endMs = parseMpvSecondsToMs(await _getMpvProperty('sub-end'));
    // 起止时间是事件到达后才读的：UI 卡顿让事件晚到、mpv 已切到下一句时，读到的
    // 是下一句的时间。再读一次当前文本核对，对不上就丢弃——下一句自己的事件会补上。
    final String nowText = await _getMpvProperty('sub-text');
    // await 期间换片 / 换字幕源 / 销毁：丢弃迟到的句子。
    if (!_isCurrentLoad(player, loadToken)) return;
    if (!identical(sub, _playerDecodedTextSub)) return;
    if (nowText.replaceAll('\r\n', '\n').trim() !=
        text.replaceAll('\r\n', '\n').trim()) {
      return;
    }
    final AudioCue? decoded = buildPlayerDecodedCue(
      text: text,
      startMs: startMs,
      endMs: endMs,
      positionMs: positionAtEvent,
    );
    if (decoded == null) return;
    _primarySourceCues = mergePlayerDecodedCue(
      _primarySourceCues,
      decoded,
    ).cues;
    final bool provisionalEnd = endMs == null || endMs <= decoded.startMs;
    if (_bilingualSplit != VideoBilingualSplitMode.none &&
        _activeBilingualLayout == null &&
        bilingualLayout != null) {
      // 边播边累积到认得出是双语了：从这一句起整份按上下行拆开。
      _reinstallPrimaryCues();
      if (provisionalEnd) {
        _playerDecodedProvisionalCue = decoded;
        _playerDecodedProvisionalPeers = <AudioCue>[
          for (final AudioCue c in _cues.followedBy(_splitSecondaryCues))
            if (c.startMs == decoded.startMs && !identical(c, decoded)) c,
        ];
      }
      notifyListeners();
      return;
    }
    // 用户手改过的句子回流时同样换成改后副本（暂定时长的收尾见 [closeProvisionalCueEnd]）。
    final AudioCue cue = applySubtitleCueOverride(
      _splitDecodedCue(decoded, provisionalEnd: provisionalEnd),
      _cueOverrides,
    );
    _cueLayer.adopt(<AudioCue>[cue]);
    if (provisionalEnd) _playerDecodedProvisionalCue = cue;
    final ({List<AudioCue> cues, int index, bool inserted}) merged =
        mergePlayerDecodedCue(_cues, cue);
    _cues = merged.cues;
    // 只重算活动集，不走 [setCues]：那会复位 seek 快照 / 单句停等播放态。下标类
    // 状态必须**保持指向同一句**，不能作废：「重播本句」起播后播到目标句时 mpv 一定
    // 重新上报这一句（同起点替换），作废单句停就一路播进下一句；首尾相接的两句间
    // 事件先于 tick 到达，作废当前句就判不出上一句已结束、「字幕结束暂停」不停。
    if (merged.inserted) {
      int? shift(int? index) => shiftCueIndexForInsert(index, merged.index);
      _currentCueIndex = shift(_currentCueIndex)!;
      _oneShotHoldCueIndex = shift(_oneShotHoldCueIndex);
      _lastSubtitleEndPauseCueIndex = shift(_lastSubtitleEndPauseCueIndex);
      _seekTargetCueIndex = shift(_seekTargetCueIndex);
      _loopArmedCueIndex = shift(_loopArmedCueIndex);
      _activeCueIndices = <int>[
        for (final int index in _activeCueIndices) shift(index)!,
      ];
    } else if (_currentCueIndex == merged.index) {
      // 原地替换当前句：换成新对象，下标不动。
      _currentCue = cue;
    }
    _syncCueForPosition(
      player.state.position.inMilliseconds,
      persistPosition: false,
    );
    notifyListeners();
  }

  /// 双语拆分开着时，回流的这一句 [decoded] 也按上下行分开：另一行并进拆出的副字幕，
  /// 返回归主字幕的那一行（没拆 / 只有一行时就是 [decoded]）。
  AudioCue _splitDecodedCue(AudioCue decoded, {required bool provisionalEnd}) {
    final BilingualLineLayout? layout = _activeBilingualLayout;
    if (layout == null) return decoded;
    _bilingualInputCues = applySubtitleCueOverrides(
      _primarySourceCues,
      _cueOverrides,
    );
    final ({List<AudioCue> primary, List<AudioCue> secondary}) split =
        splitBilingualCues(
          <AudioCue>[applySubtitleCueOverride(decoded, _cueOverrides)],
          layout: layout,
          mode: _bilingualSplit,
        );
    for (final AudioCue other in split.secondary) {
      _splitSecondaryCues = mergePlayerDecodedCue(
        _splitSecondaryCues,
        other,
      ).cues;
    }
    if (split.secondary.isNotEmpty) _refreshSecondaryCues();
    if (split.primary.isEmpty) return decoded;
    final AudioCue primary = split.primary.first;
    if (provisionalEnd) {
      _playerDecodedProvisionalPeers = <AudioCue>[
        if (!identical(primary, decoded)) decoded,
        ...split.secondary,
      ];
    }
    return primary;
  }

  /// 真实字幕轨（去掉 libmpv 的 `auto`/`no` 伪轨）条数。按 ffmpeg `0:s:N` 的
  /// demux 顺序索引第 N 条时用它判「目标序号已解析就绪」
  /// （[selectEmbeddedGraphicTrack] 的越界判据）。
  static int _realSubtitleCount(List<SubtitleTrack> subs) =>
      subs.where(_isRealSubtitleTrack).length;

  /// 真实字幕轨：去掉 libmpv 的 `auto`/`no` 伪轨与给 Lua 脚本挂的镜像轨
  /// （[isLuaSubtitleMirrorTrack]）。镜像轨由 `sub-add` 追加在末尾，不占内嵌轨序号，
  /// 但会让「轨数已就绪」提前成立，必须滤掉。
  static bool _isRealSubtitleTrack(SubtitleTrack t) =>
      t.id != 'auto' && t.id != 'no' && !isLuaSubtitleMirrorTrack(t);

  /// 等 [player] 的字幕轨列表解析出**至少 [minTrackCount] 条**真实轨（`open` 后
  /// 解析容器需要时间）。最多等 5 秒；已就绪立即返回，超时尽力继续（调用方自行判越界）。
  ///
  /// **TODO-1295 根因**：容器多条内嵌字幕轨是 `player.open` 后**逐条异步**解析的。
  /// 旧实现只要「任意一条」真实轨就绪就早退（`minTrackCount` 恒等于 1），选副字幕
  /// （第 2 条，`streamIndex=1`）时若这一刻只解析出第 1 条，`real.length==1`、
  /// `streamIndex >= real.length` 越界，按 index 选轨（如图形轨
  /// [selectEmbeddedGraphicTrack]）一次性放弃下发。故按 index 选轨的路径改传
  /// `minTrackCount: streamIndex + 1`，等到**目标序号那条轨真正解析就绪**（或超时）
  /// 才继续，消除「越界早退」竞态。默认 `minTrackCount = 1` 保持其它调用者（默认文本
  /// 字幕加载 [_loadEmbeddedSubtitleIfNeeded]）的「任意一条即可」旧行为不变。
  Future<void> _waitUntilSubtitleTracksReady(
    Player player, {
    int minTrackCount = 1,
  }) async {
    await waitForSubtitleTrackCount(
      currentRealCount: () => _realSubtitleCount(player.state.tracks.subtitle),
      changes: player.stream.tracks,
      minTrackCount: minTrackCount,
    );
  }

  /// [_waitUntilSubtitleTracksReady] 的纯就绪等待内核（可单测，不依赖真 libmpv）。
  ///
  /// 事件驱动：订阅 [changes]（每次字幕轨列表变化都会发一次），每次醒来用
  /// [currentRealCount] 复读**当前**真实轨数，直到 `>= [minTrackCount]` 立即完成；
  /// 最多等 [timeout]（默认 5s，明确的超时上界，不是硬延迟）。返回 true＝目标轨数
  /// 就绪，false＝超时仍不足（调用方据此按 `real.length` 越界返回 false）。
  ///
  /// **闭合 check-then-subscribe 竞态**：初始检查与 `listen` 注册之间轨列表可能已
  /// 增长（此后不再有新事件）。`state.tracks` 恒为当前值，故 `listen` 之后**立即
  /// 再复读一次**即可闭合竞态，无需轮询。
  @visibleForTesting
  Future<bool> waitForSubtitleTrackCount({
    required int Function() currentRealCount,
    required Stream<Object?> changes,
    required int minTrackCount,
    Duration timeout = const Duration(seconds: 5),
  }) => _waitForTrackCount(
    currentRealCount: currentRealCount,
    changes: changes,
    minTrackCount: minTrackCount,
    timeout: timeout,
  );

  /// [waitForSubtitleTrackCount] 的实现，音轨就绪等待（[waitForRealAudioTracks]）共用。
  static Future<bool> _waitForTrackCount({
    required int Function() currentRealCount,
    required Stream<Object?> changes,
    required int minTrackCount,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (currentRealCount() >= minTrackCount) return true;
    final Completer<bool> ready = Completer<bool>();
    void checkReady() {
      if (!ready.isCompleted && currentRealCount() >= minTrackCount) {
        ready.complete(true);
      }
    }

    final StreamSubscription<Object?> sub = changes.listen(
      (Object? _) => checkReady(),
    );
    checkReady(); // 复读闭合 check-then-subscribe 竞态。
    try {
      return await ready.future.timeout(timeout);
    } on TimeoutException {
      return currentRealCount() >= minTrackCount;
    } finally {
      await sub.cancel();
    }
  }

  /// 当前视频可用的音轨；未 [load] 时为空。
  List<AudioTrack> get audioTracks =>
      _player?.state.tracks.audio ?? const <AudioTrack>[];

  /// 等当前这次 [load] 的音轨列表里出现 id 为 [trackId] 的轨并返回它（续播恢复音轨用）。
  ///
  /// libmpv `open` 之后音轨列表才逐步填充，时机随片源 / 读盘速度不定（大 REMUX、慢盘
  /// 可能要好几秒）。这里事件驱动：订阅 `player.stream.tracks`，每次醒来复读
  /// `state.tracks.audio`，不设固定超时。返回 null 的终止条件：
  /// - 换片（[load] 令牌变了）或 Player 被换掉；
  /// - Player 销毁（[dispose] / [_releaseMediaHandles]，流随之结束）；
  /// - 等待期间有显式选轨（[selectAudioTrack]，用户已经自己选了，不能再被恢复覆盖）。
  /// 未 [load] 时立即返回 null。
  Future<AudioTrack?> waitForAudioTrack(String trackId) async {
    final Player? player = _player;
    if (player == null) return null;
    final int loadToken = _loadToken;
    final int selectionSeq = _audioSelectionSeq;
    AudioTrack? findTrack() {
      for (final AudioTrack track in player.state.tracks.audio) {
        if (track.id == trackId) return track;
      }
      return null;
    }

    final AudioTrack? ready = findTrack();
    if (ready != null) return ready;
    final Completer<AudioTrack?> done = Completer<AudioTrack?>();
    void check() {
      if (done.isCompleted) return;
      if (!_isCurrentLoad(player, loadToken) ||
          _audioSelectionSeq != selectionSeq) {
        done.complete(null);
        return;
      }
      final AudioTrack? track = findTrack();
      if (track != null) done.complete(track);
    }

    final StreamSubscription<Tracks> sub = player.stream.tracks.listen(
      (Tracks _) => check(),
      onDone: () {
        if (!done.isCompleted) done.complete(null);
      },
    );
    check(); // 复读闭合 check-then-subscribe 竞态（同 [_waitForTrackCount]）。
    try {
      return await done.future;
    } finally {
      await sub.cancel();
    }
  }

  /// 切换音轨。未 [load] 时 no-op 安全。
  Future<void> selectAudioTrack(AudioTrack track) async {
    claimDiscTrackOwnership();
    _audioSelectionSeq++;
    await _player?.setAudioTrack(track);
  }

  /// 每次显式选轨（[selectAudioTrack]）+1。[adoptNativeAudioSelection] 读 mpv 实际
  /// 选轨要跨一个 await，期间若有显式选轨（续播恢复 / 用户点选）就放弃对齐，不能拿
  /// 读到的旧 `aid` 把刚选的轨盖回去。
  int _audioSelectionSeq = 0;

  /// 把 media_kit 的选轨状态对齐到 libmpv **实际在放**的音轨（BUG：视频卡句子音频
  /// 是英语配音，用户听的是日语轨）。
  ///
  /// media_kit 的 `state.track.audio` 只在调用 `setAudioTrack` 时更新、不跟 mpv 的
  /// `aid`；而 `open()` 会把它重置成 `auto`。mpv 这边，`aid` 一旦被设过就会沿用到之后
  /// 加载的文件（实测：选日语 → stop + loadfile 重开 → `aid` 仍是日语轨）。于是「以前
  /// 选过一次日语」的用户再打开默认轨是英语的片子：耳朵里是日语，[currentAudioStreamIndex]
  /// 却是 null，制卡 ffmpeg 不加 `-map` 选了容器默认的英语轨。
  ///
  /// 只在 media_kit 仍是 `auto` 时对齐（app 已显式选过轨就以它为准）；写回的是 mpv
  /// 当前同一个 `aid`，播放不会切轨。
  @visibleForTesting
  static Future<bool> adoptNativeAudioSelection(
    Player player, {
    required bool Function() isCurrent,
    required int Function() selectionSeq,
  }) async {
    final int seqAtStart = selectionSeq();
    try {
      final bool ready = await waitForRealAudioTracks(player);
      if (!ready || !isCurrent()) return false;
      final dynamic native = player.platform;
      if (native == null) return false;
      final Object? aid = await native.getPropertyAsync('aid');
      if (!isCurrent() || selectionSeq() != seqAtStart) return false;
      final AudioTrack? track = adoptableNativeAudioTrack(
        selectedId: player.state.track.audio.id,
        nativeAid: aid?.toString(),
        tracks: player.state.tracks.audio,
      );
      if (track == null) return false;
      await player.setAudioTrack(track);
      return true;
    } catch (_) {
      // 换片 / 销毁中途读写失败：保持原状，制卡按旧的「跟随默认」处理。
      return false;
    }
  }

  /// [adoptNativeAudioSelection] 的判定（纯函数）：media_kit 记的是 `auto`、mpv 实际
  /// `aid` 是列表里一条真实轨时返回那条轨，否则 null（不动）。
  @visibleForTesting
  static AudioTrack? adoptableNativeAudioTrack({
    required String selectedId,
    required String? nativeAid,
    required List<AudioTrack> tracks,
  }) {
    if (selectedId != 'auto') return null;
    final String? aid = nativeAid?.trim();
    if (aid == null || aid.isEmpty || aid == 'auto' || aid == 'no') {
      return null;
    }
    for (final AudioTrack track in tracks) {
      if (track.id == aid) return track;
    }
    return null;
  }

  /// 等 [player] 解析出至少两条真实音轨（单轨片子 ffmpeg 默认就选它，无需对齐）。
  /// 最多 5 秒，事件驱动，与字幕轨就绪等待同一内核。
  static Future<bool> waitForRealAudioTracks(Player player) {
    int realCount() => player.state.tracks.audio
        .where((AudioTrack t) => t.id != 'auto' && t.id != 'no')
        .length;
    return _waitForTrackCount(
      currentRealCount: realCount,
      changes: player.stream.tracks,
      minTrackCount: 2,
    );
  }

  /// 当前选中音轨在「真实音轨列表」中的 0-based 序号（ffmpeg `-map 0:a:<idx>`
  /// 的 ordinal），用于制卡时把字幕音频片段裁到用户正在听的那条轨。
  ///
  /// libmpv 的 `tracks.audio` 是 `[auto, no, real0, real1…]`（demux 顺序），与
  /// ffmpeg `0:a:N` 的音频流顺序一致；当前选中轨取 `state.track.audio`。返回值是
  /// 选中轨在「去掉 auto/no 后的真实轨」里的下标。
  ///
  /// 返回 null 表示「跟随默认」（未选过具体轨，selected 为 auto/no，或单音轨视频）
  /// ——此时 ffmpeg 不加 `-map`，用其默认音频选择，与既有行为一致。
  int? get currentAudioStreamIndex {
    final Player? player = _player;
    if (player == null) return null;
    final String? selectedId = isBlurayNavigationSession
        ? resolvedDiscAudioTrackId
        : player.state.track.audio.id;
    if (selectedId == null || selectedId == 'auto' || selectedId == 'no') {
      return null;
    }
    // 选中的是外挂可选音轨：制卡从它自己的地址裁（[miningAudioSource]），那个
    // 文件只有一条音轨，不能再按播放器的轨序号 `-map`。
    if (_externalAudioSourcesByTrackId.containsKey(selectedId)) {
      return null;
    }
    if (isBlurayNavigationSession) {
      return videoDiscResolvedTrackOrdinal(
        selectedId,
        player.state.tracks.audio.map((AudioTrack track) => track.id),
      );
    }
    final List<AudioTrack> real = player.state.tracks.audio
        .where((AudioTrack t) => t.id != 'auto' && t.id != 'no')
        .toList(growable: false);
    // 单条真实轨时无需显式映射（ffmpeg 默认就选它），返回 null 保持简单。
    if (real.length <= 1) return null;
    final int idx = real.indexWhere((AudioTrack t) => t.id == selectedId);
    return idx < 0 ? null : idx;
  }

  /// 当前选中音轨的语言标签（libmpv `lang`，如 `jpn`）；跟随默认 / 没有标签时 null。
  /// 字幕生成把在线流的整集音频拉成单轨副本后，副本里探测不到原流的标签，由它补上。
  String? get currentAudioLanguage {
    final String? lang = _player?.state.track.audio.language?.trim();
    return lang == null || lang.isEmpty ? null : lang;
  }

  /// 真实音轨（去掉 libmpv 的 auto/no 伪轨）条数；未 [load] 时为 0。
  ///
  /// 用作 ffmpeg `-map 0:a:N` 的下标上界（`N < count`）：mpv 把外挂音频也算进
  /// `tracks.audio`，其轨序号未必与 ffmpeg 容器内 `0:a:N` 一致，越界会让
  /// ffmpeg `Stream map matches no streams` 硬失败；裁剪前用此条数做边界校验，
  /// 越界则不加 `-map` 回退默认轨（BUG-345）。
  int get realAudioStreamCount {
    final Player? player = _player;
    if (player == null) return 0;
    return player.state.tracks.audio
        .where((AudioTrack t) => t.id != 'auto' && t.id != 'no')
        .length;
  }

  /// 设置 cue 列表：拷贝并按 startMs 升序排序（[JsonAlignmentParser.findCueIndex]
  /// 要求升序），重置当前 cue 状态。
  void setCues(List<AudioCue> cues) {
    _replaceCues(cues, newSource: true);
    notifyListeners();
  }

  /// 一次载入换掉上一片的字幕：装上要恢复的 [cues]。用户在载入途中已经占了槽的那一层留着
  /// 不动；他开了工还没占槽时恢复也已作废，只清掉上一片的，等他那次。
  @protected
  void installLoadSubtitles(
    List<AudioCue> cues,
    SubtitleRestoreTickets? restore,
  ) {
    if (!(restore?.secondary.yieldsToUser ?? false)) {
      _resetSecondaryForNewLoad();
    }
    final SubtitleRestoreTicket? primary = restore?.primary;
    if (primary?.yieldsToUser ?? false) {
      _stopPlayerDecodedText();
      return;
    }
    final bool restoring = primary?.isCurrent ?? true;
    setCues(restoring ? cues : const <AudioCue>[]);
    if (restoring) primary?.land();
  }

  /// 同一个字幕源的 cue 补全 / 追加（图形字幕 OCR 边识别边发布），与 [setCues] 同样
  /// 整份换装，但不推进 [cueSourceEpoch]：时间轴没变，期间跑着的自动对轴结果照样
  /// 属于当前字幕。真的换了源（另选文件 / 轨、关字幕、换片）必须走 [setCues]。
  void updateCuesInSameSource(List<AudioCue> cues) {
    _replaceCues(cues, newSource: false);
    notifyListeners();
  }

  /// [setCues] 的本体，不通知监听者：[completeEmbeddedTextBridge] 换装后要先按位置找回
  /// 当前句再通知，监听者（字幕 overlay / 字幕列表 / 第二屏快照）不会看到中间那个
  /// 「当前句为空」的状态。
  ///
  /// [newSource]：这次是换了字幕源（推进 [_cueSourceEpoch]），还是同一源补全 cue。
  void _replaceCues(List<AudioCue> cues, {required bool newSource}) {
    if (newSource) {
      _primarySlot.sourceEpoch++;
      _cueLayer = SubtitleCueLayer();
    }
    // 外部换字幕源（加载文件 / 关字幕 / 换片 / 选图形轨）一律结束 mpv 解码回流，
    // 否则迟到的 sub-text 会把旧轨的句子插进新 cue 列表。
    _stopPlayerDecodedText();
    // `\p` 绘图事件分流到渲染专用流（[_drawingCues]），对白流只留可读字幕。
    _installPrimaryCues(
      _sortedByStart(<AudioCue>[
        for (final AudioCue c in cues)
          if (!c.isRenderOnly) c,
      ]),
    );
    _drawingCues = _sortedByStart(<AudioCue>[
      for (final AudioCue c in cues)
        if (c.isRenderOnly) c,
    ]);
    _activeDrawingIndices = const <int>[];
    // 非空文本 cue → 切到可点 overlay 文本字幕，离开图形轨渲染（BUG-301）。空 cue
    // 不在此推断模式：可能是图形轨（[selectEmbeddedGraphicTrack] 先清空 cue 再选轨置
    // true）或无字幕段，故只在确有文本 cue 时复位图形标志。
    if (cues.isNotEmpty) {
      _graphicSubtitleActive = false;
      _leaveGraphicTimingSource();
    }
    if (_cues.isNotEmpty) onCuesReplaced?.call(_cues);
  }

  /// 由字幕源给的对白 [source]（按起点升序）派生 [_cues]：套手改；选了双语拆分且认出
  /// 版式时按上下行分成主副两条流。所有下标类状态一并复位（旧下标对新列表已失效）。
  void _installPrimaryCues(List<AudioCue> source) {
    _primarySourceCues = source;
    _playerDecodedProvisionalPeers = const <AudioCue>[];
    final List<AudioCue> whole = applySubtitleCueOverrides(
      source,
      _cueOverrides,
    );
    final BilingualLineLayout? layout =
        _bilingualSplit == VideoBilingualSplitMode.none
        ? null
        : bilingualLayout;
    _activeBilingualLayout = layout;
    if (layout == null) {
      _bilingualInputCues = const <AudioCue>[];
      _splitSecondaryCues = const <AudioCue>[];
      _cues = whole;
    } else {
      final ({List<AudioCue> primary, List<AudioCue> secondary}) split =
          splitBilingualCues(whole, layout: layout, mode: _bilingualSplit);
      _bilingualInputCues = whole;
      _splitSecondaryCues = split.secondary;
      _cues = applySubtitleCueOverrides(split.primary, _cueOverrides);
    }
    _refreshSecondaryCues();
    _cueLayer.adopt(_cues);
    _currentCue = null;
    _currentCueIndex = -1;
    // TODO-1312：换主 cue 列表复位活动集（旧下标对新 [_cues] 已失效、会越界）。
    _activeCueIndices = const <int>[];
    // 换字幕/换片（[load] 经此）复位主动跳转目标快照：旧目标下标对新
    // _cues 已失效，留着会让首个 tick 误 snap（TODO-565）。
    _clearSeekTargetSnap();
    // 同理复位一次性「只播这一句就停」请求与句尾防重复停记号：两者都是**旧 _cues 的
    // 下标**，对新列表已无意义，留着会让新片的某句被无缘无故停一次。
    _oneShotHoldCueIndex = null;
    _endPlayRange(RangePlaybackEnd.interrupted);
    _lastSubtitleEndPauseCueIndex = null;
    // 循环武装是旧列表的下标（模式本身保留，新列表里进入的句子照样循环）。
    _loopArmedCueIndex = null;
    // 主字幕换了：给 Lua 脚本的镜像轨跟着重挂（没装脚本时零开销）。
    _scheduleLuaSubtitleMirrorSync();
  }

  /// 副字幕显示哪一份：另选的轨优先，没有就是从主字幕拆出来的那一行。
  void _refreshSecondaryCues() {
    final List<AudioCue> next = _chosenSecondaryCues.isNotEmpty
        ? _chosenSecondaryCues
        : _splitSecondaryHidden
        ? const <AudioCue>[]
        : _splitSecondaryCues;
    if (identical(next, _secondaryCues)) return;
    _secondaryCues = next;
    _activeSecondaryCueIndices = const <int>[];
  }

  /// 换片：另选的副字幕与它的绘图一并清掉（新一集由页面 _restoreSecondarySubtitle 重挂）。
  void _resetSecondaryForNewLoad() {
    _chosenSecondaryCues = const <AudioCue>[];
    _splitSecondaryHidden = false;
    _refreshSecondaryCues();
    _secondaryDrawingCues = <AudioCue>[];
    _activeSecondaryDrawingIndices = const <int>[];
  }

  /// 换一份主字幕手改覆盖（用户改过的单条字幕文本 / 起止，见
  /// `subtitle_text_override.dart`），并就地套到当前 [cues] 上。改起点可能重排列表，下标类
  /// 状态（当前句 / 单句停 / 循环）全部仍指向同一句，不复位播放态；
  /// 起止会变，所以套完立刻按当前位置重算当前句与活动集（暂停着改也当场生效，不等
  /// tick）。之后 [setCues] 装进来的新列表与 libmpv 回流的句子也都按它套。
  void setCueOverrides(SubtitleCueOverrides overrides) {
    _cueOverrides = overrides;
    if (_activeBilingualLayout != null &&
        !_sameCueContents(
          applySubtitleCueOverrides(_primarySourceCues, overrides),
          _bilingualInputCues,
        )) {
      // 拆开之前手改的是整句：两条流都要按新内容重拆。
      _reinstallPrimaryCues();
      notifyListeners();
      return;
    }
    final List<AudioCue> next = applySubtitleCueOverrides(_cues, overrides);
    if (identical(next, _cues)) return;
    // 改起点会重排：下标类状态按字幕源那条的身份搬到新位置，仍指向同一句。
    final Map<AudioCue, int> moved = Map<AudioCue, int>.identity();
    for (int i = 0; i < next.length; i++) {
      moved[next[i].uneditedCue ?? next[i]] = i;
    }
    int? follow(int? index) => index == null || index < 0
        ? index
        : index >= _cues.length
        ? null
        : moved[_cues[index].uneditedCue ?? _cues[index]];
    _currentCueIndex = follow(_currentCueIndex) ?? -1;
    _oneShotHoldCueIndex = follow(_oneShotHoldCueIndex);
    _lastSubtitleEndPauseCueIndex = follow(_lastSubtitleEndPauseCueIndex);
    _seekTargetCueIndex = follow(_seekTargetCueIndex);
    _loopArmedCueIndex = follow(_loopArmedCueIndex);
    _activeCueIndices = <int>[
      for (final int index in _activeCueIndices) ?follow(index),
    ]..sort();
    final AudioCue? provisional = _playerDecodedProvisionalCue;
    if (provisional != null) {
      final int? at = moved[provisional.uneditedCue ?? provisional];
      _playerDecodedProvisionalCue = at == null ? provisional : next[at];
    }
    _cues = next;
    if (_currentCueIndex >= 0 && _currentCueIndex < _cues.length) {
      _currentCue = _cues[_currentCueIndex];
    }
    _scheduleLuaSubtitleMirrorSync();
    final int? pos = _graphicSubtitleActive ? null : positionMs;
    if (pos != null) _syncCueForPosition(pos, persistPosition: false);
    notifyListeners();
  }

  static bool _sameCueContents(List<AudioCue> a, List<AudioCue> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (identical(a[i], b[i])) continue;
      if (a[i].text != b[i].text ||
          a[i].startMs != b[i].startMs ||
          a[i].endMs != b[i].endMs) {
        return false;
      }
    }
    return true;
  }

  /// 当前生效的主字幕手改覆盖。
  SubtitleCueOverrides get cueOverrides => _cueOverrides;

  /// 主字幕 cue 列表整体换成了一份非空的新列表（加载 / 换轨 / 换集）。页面接到
  /// 手改字幕覆盖的重读；null = 不关心。
  void Function(List<AudioCue> cues)? onCuesReplaced;

  /// TODO-1312：设置**副字幕** cue 列表：拷贝并按 startMs 升序排序，复位副字幕活动集。
  /// 副字幕与主字幕独立、同一 effective 位置各自求活动集，一起交给 Flutter overlay 多层
  /// 渲染（不再走 libmpv `secondary-sid`）——副字幕因此也可逐字符查词。空列表 = 无副字幕。
  void setSecondaryCues(List<AudioCue> cues) {
    _secondarySlot.sourceEpoch++;
    // 外部换副字幕源一律结束 libmpv 副轨回流（同 [setCues] 对主字幕的纪律），
    // 否则迟到的 secondary-sub-text 会把旧轨的句子插进新副 cue 列表。
    _stopSecondaryPlayerDecodedText();
    _chosenSecondaryCues = _sortedByStart(<AudioCue>[
      for (final AudioCue c in cues)
        if (!c.isRenderOnly) c,
    ]);
    _refreshSecondaryCues();
    _secondaryDrawingCues = _sortedByStart(<AudioCue>[
      for (final AudioCue c in cues)
        if (c.isRenderOnly) c,
    ]);
    _activeSecondaryCueIndices = const <int>[];
    _activeSecondaryDrawingIndices = const <int>[];
    notifyListeners();
  }

  /// TODO-1312：关闭副字幕（清空副字幕 cue 流 + 活动集）。幂等：本就无副字幕时不通知。
  ///
  /// 这是用户明确关掉：双语字幕拆出来的另一行也跟着不显示（[_splitSecondaryHidden]）。
  void clearSecondaryCues() {
    _secondarySlot.sourceEpoch++;
    _stopSecondaryPlayerDecodedText();
    _splitSecondaryHidden = true;
    if (_secondaryCues.isEmpty &&
        _activeSecondaryCueIndices.isEmpty &&
        _secondaryDrawingCues.isEmpty) {
      return;
    }
    _chosenSecondaryCues = const <AudioCue>[];
    _refreshSecondaryCues();
    _activeSecondaryCueIndices = const <int>[];
    _secondaryDrawingCues = <AudioCue>[];
    _activeSecondaryDrawingIndices = const <int>[];
    notifyListeners();
  }

  /// 设置副字幕独立调轴（毫秒，TODO-2837）。null = 清除独立值、回到跟随主字幕
  /// [_delayMs]；非 null clamp 到 ±600000（与 [setDelayMs] 同界）。
  ///
  /// 与 [setDelayMs] 的 BUG-373 同理：改完**立即按当前位置重算活动集并通知**，
  /// 暂停定格微调也即时反馈、不等 125ms tick。副字幕恒为 Dart 文本 cue 流，无
  /// libmpv `sub-delay` 参与（图形轨只存在于主字幕），故无需碰 player。
  void setSecondaryDelayMs(int? delayMs) {
    _secondaryDelayMs = delayMs?.clamp(-600000, 600000);
    final int? pos = positionMs;
    if (pos == null) return;
    _syncCueForPosition(pos, persistPosition: false);
  }

  /// 副字幕独立调轴原始值；null = 跟随主字幕（未单独设置）。
  int? get secondaryDelayMs => _secondaryDelayMs;

  /// 副字幕**生效**调轴（毫秒）：独立值优先，未设置时跟随主字幕 [_delayMs]。
  /// 副字幕活动集求解 / 制卡逆变换 / 片段字幕导出的共享真相源。
  int get effectiveSecondaryDelayMs => _secondaryDelayMs ?? _delayMs;

  /// 制卡句时间窗（**播放器轴**、未加首尾留白）内主 / 副字幕流各自的原文
  /// （`{primary-subtitle}` / `{secondary-subtitle}`，反馈 di6Ket2Np7）。两条流各按自己的
  /// 生效调轴换到播放器轴再比，取法见 [subtitleTrackTextsInWindow]。图形字幕没有正文，
  /// 主字幕槽是图形轨时主字幕原文为空。
  SubtitleTrackTexts? subtitleTrackTextsInWindow({
    required int windowStartMs,
    required int windowEndMs,
  }) => subtitle_track_texts.subtitleTrackTextsInWindow(
    primaryCues: _cues,
    primaryDelayMs: _delayMs,
    secondaryCues: _secondaryCues,
    secondaryDelayMs: effectiveSecondaryDelayMs,
    windowStartMs: windowStartMs,
    windowEndMs: windowEndMs,
  );

  /// [subtitleTrackTextsInWindow] 的「字幕坐标区间」版：`[startMs, endMs)` 是 [anchor] 所属流
  /// 的字幕文件坐标（制卡句未 pad 的区间，入队 / 遥控制卡冻结的就是它），按该流的生效调轴
  /// （[delayMsForCue]）换到播放器轴再取——与本机制卡 `_resolveVideoMiningRange` 同一换法。
  SubtitleTrackTexts? subtitleTrackTextsForCueRange({
    required AudioCue anchor,
    required int startMs,
    required int endMs,
  }) {
    final int delayMs = delayMsForCue(anchor);
    return subtitleTrackTextsInWindow(
      windowStartMs: (startMs + delayMs).clamp(0, 1 << 30),
      windowEndMs: (endMs + delayMs).clamp(0, 1 << 30),
    );
  }

  /// [miningCues]（BUG-1592 有效 cue 流）对应的生效调轴：主流非空用主轨
  /// [_delayMs]，主流为空落副字幕流时用 [effectiveSecondaryDelayMs]。制卡按位置
  /// 解析锚点 / 裁剪逆变换必须与该流的 cue 命中同一根时间轴（TODO-2837）。
  int get miningDelayMs => _cues.isNotEmpty || _miningStreamIsGraphicTimings
      ? _delayMs
      : effectiveSecondaryDelayMs;

  /// [cue] 所属流的生效调轴（按身份判定，镜像 [cueStreamOwning]）：主流 cue 用
  /// [_delayMs]、副流 cue 用 [effectiveSecondaryDelayMs]；两条流都不含它（列表
  /// 面板的合成 cue / 已换集的陈旧 cue）时回 [miningDelayMs]（与
  /// [cueStreamOwning] 的兜底同一口径）。
  ///
  /// BUG-3319：图形字幕锚点走主轨 [_delayMs]——图形轨只存在于主字幕槽，libmpv
  /// `sub-delay` 下发的就是它（[_subtitleDelayMpvMs]）；图形模式下主流 [cues] 为空，
  /// 兜底 [miningDelayMs] 会错拿副轨调轴。
  int delayMsForCue(AudioCue cue) {
    if (_cues.any((AudioCue c) => identical(c, cue))) return _delayMs;
    if (_secondaryCues.any((AudioCue c) => identical(c, cue))) {
      return effectiveSecondaryDelayMs;
    }
    if (identical(cue, _graphicAnchorCue)) return _delayMs;
    if (graphicSubtitleTimingCues.any((AudioCue c) => identical(c, cue))) {
      return _delayMs;
    }
    return miningDelayMs;
  }

  /// [cue] 所属流的**调轴校正后等效位置**（毫秒；未 [load] / 无位置时 null）。
  /// 字幕 overlay 的 ASS 动画（`\fad`/`\move`/`\t`）求「cue 内已播放时长」用——
  /// 副字幕独立调轴后主副两条流的等效时间轴可以不同，按 cue 分流取轴
  /// （TODO-2837）。读字幕时钟 [subtitleClockMs] 而不是真实位置：seek 在途时动画必须与
  /// 活动集同一个时间点（BUG-3313）。
  BestKnownPositionMs? effectivePositionMsForCue(AudioCue cue) {
    final BestKnownPositionMs? pos = subtitleClockMs;
    if (pos == null) return null;
    // 汇点：按 cue 所属流扣调轴后仍报成最佳已知位置。
    return BestKnownPositionMs(
      effectiveSubtitlePositionMs(pos.sinkMs, delayMsForCue(cue)),
    );
  }

  /// 设置音画延迟（毫秒），clamp 到 ±600000（±10 分钟）。
  ///
  /// 文本字幕（可点 overlay）的偏移由 [effectiveSubtitlePositionMs] 在 Dart 侧扣减
  /// 位置，无需碰 libmpv；图形内封字幕（PGS 等，[_graphicSubtitleActive]）由 libmpv
  /// 画面渲染，必须把延迟下发到 `sub-delay` 才生效（BUG-301）。非图形模式显式写
  /// `sub-delay=0` 复位，防上一段图形轨残留的 `sub-delay` 错位后续文本/无字幕渲染。
  ///
  /// BUG-373：文本字幕调延迟后**立即按当前位置重算当前 cue 并 [notifyListeners]**，
  /// 而非等下一个 125ms tick。否则暂停定格看一句字幕微调时，调整完要等 tick 才生效
  /// （暂停态连 tick 都不推进，更明显），表现为「调了没反馈」。重算用 [_syncCueForPosition]
  /// 且 `persistPosition: false`（调延迟不该触发位置持久化）。图形字幕走 libmpv `sub-delay`
  /// 即时渲染，不需要 Dart 侧重算。
  void setDelayMs(int delayMs) {
    _delayMs = delayMs.clamp(-600000, 600000);
    final Player? player = _player;
    if (player == null) return;
    unawaited(
      applySubtitleMpvPropertiesToPlayer(
        player,
        buildSubtitleDelayProperty(_subtitleDelayMpvMs),
      ),
    );
    // 汇点：按新调轴重算字幕活动集。
    _resyncTextSubtitleAfterDelayChange(subtitleClockMs?.sinkMs);
    // 镜像 SRT 里烘着调轴，偏移变了就重挂（连拖滑条由同步合并，见调度处）。
    _scheduleLuaSubtitleMirrorSync();
  }

  /// BUG-373：调延迟后对**文本字幕**立即按 [positionMs] 重算当前 cue 并 [notifyListeners]，
  /// 让正显示的字幕同帧按新偏移刷新，而非等下一个 125ms tick。图形字幕（libmpv `sub-delay`）
  /// 即时渲染、无需 Dart 侧重算，故 [_graphicSubtitleActive] 时跳过；[positionMs] 为 null
  /// （未 load）时无可重算位置，跳过。`persistPosition: false`：调延迟不应触发位置持久化。
  /// 是 [setDelayMs] 与单测 [debugSetDelayMsForTesting] 的共享重算真相源（DRY）。
  void _resyncTextSubtitleAfterDelayChange(int? positionMs) {
    if (_graphicSubtitleActive) return;
    if (positionMs == null) return;
    _syncCueForPosition(positionMs, persistPosition: false);
  }

  /// 测试钩子（BUG-373）：在**不实例化 [Player]**（宿主无 libmpv，[positionMs] 读不到）
  /// 的前提下，模拟真实 [setDelayMs] 改延迟后的文本字幕即时重算——设 [_delayMs] 后按显式
  /// 传入的 [positionMs] 跑与 [setDelayMs] **完全同一条** [_resyncTextSubtitleAfterDelayChange]
  /// 路径，供单测断言「暂停定格调延迟，当前 cue 立即按新偏移变化」。
  @visibleForTesting
  void debugSetDelayMsForTesting(int delayMs, {required int positionMs}) {
    _delayMs = delayMs.clamp(-600000, 600000);
    _resyncTextSubtitleAfterDelayChange(positionMs);
  }

  /// 下发到 libmpv `sub-delay` 的延迟（毫秒）。图形内封字幕走 libmpv 画面渲染，用
  /// 真实 [_delayMs]；文本字幕（可点 overlay）偏移已在 Dart 侧扣减，故 `sub-delay`
  /// 必须为 0（显式复位，防图形轨残留）。是 [setDelayMs] /
  /// [selectEmbeddedGraphicTrack] 决策与单测的共享真相源（BUG-301）。给 Lua 脚本的
  /// 字幕镜像轨同样走 0：调轴已烘进镜像 SRT（见 [buildLuaSubtitleMirrorSrt]，mpv 的
  /// `sub-end` 不含 `sub-delay`）。
  int get _subtitleDelayMpvMs => _graphicSubtitleActive ? _delayMs : 0;

  /// 当前启用的着色器绝对路径（设置界面回显用）。
  List<String> get shaderPaths => List<String>.unmodifiable(_shaderPaths);

  /// 运行时切换 mpv 着色器（设置面板 toggle 即时生效）。未 [load]（无 player）时只记下，
  /// 下次 [load] 应用。五平台 libmpv 后端均生效（移动端走 vo=gpu 渲染路径，非 no-op；
  /// 见 [applyShadersToPlayer] doc 的 media_kit 源码出处）；仅非 libmpv 后端 no-op。
  Future<void> applyShaders(List<String> absolutePaths) async {
    _shaderPaths = List<String>.of(absolutePaths);
    _shadersBypassed = false; // 改动启用集即恢复非旁路，按新集生效。
    final Player? player = _player;
    if (player == null) return;
    await applyShadersToPlayer(player, _shaderPaths);
  }

  /// 本 Player 实例已装载的 Lua 脚本绝对路径。mpv 无 unload-script，重复
  /// `load-script` 会实例化第二份脚本，故装载必须每 Player 实例幂等（见
  /// video_lua_script_manager.dart 文件头）。
  ///
  /// 去重集的作用域是**单个 Player 实例**，不是 controller：controller 存活期间
  /// Player 会被销毁重建（[_releaseMediaHandles] 为 TODO-1212 数据根迁移放句柄时
  /// `dispose` 掉旧 Player 并置 null，下次 [load] 在 `_player ?? Player()` 处建新的）。
  /// 若不随之清空，新 Player 会因「路径已在集合里」一条 `load-script` 都不发，脚本
  /// 静默失效直到退出重进视频页。故 Player 置 null 的每一处都必须 clear（对照：
  /// 着色器与 mpv 配置是无条件重发的，只有 Lua 走去重，漏清就是静默失效）。
  final Set<String> _loadedLuaScripts = <String>{};

  /// BUG-2032：每脚本运行态，供设置页列表显示。键 = 已下发 `load-script` 的脚本
  /// 绝对路径（与 [_loadedLuaScripts] 同集合）；值 null = 已下发且 mpv 没报错，
  /// 非 null = 归因到该脚本的最近一条 error/fatal 日志原文。不在 map 里 = 本
  /// Player 未装载。随 [_resetLuaScriptState] 一起清空。
  final ValueNotifier<Map<String, String?>> luaScriptStates =
      ValueNotifier<Map<String, String?>>(const <String, String?>{});

  /// BUG-2032：mpv 日志订阅，只为把 `load-script` 失败 / Lua 运行时错误归因到脚本
  /// （[matchLuaLogToScripts]）。随 Player 生命周期挂一次、Player 释放时取消。
  StreamSubscription<PlayerLog>? _luaLogSub;

  /// 诊断时间轴的 mpv 日志订阅（2026-09-22）。与 [_luaLogSub] 订阅同一条广播流但
  /// 职责正交：那条只挑 Lua 相关行做脚本归因，这条把行转写进 [VideoDiagLog] 供
  /// 「卡顿 / 查词慢」排查时与帧耗时、查词阶段对齐。同样是 Player 作用域，随
  /// [_resetLuaScriptState] 一起摘。
  StreamSubscription<PlayerLog>? _diagLogSub;

  /// 播放器层错误订阅（`player.stream.error`）。随 Player 生命周期挂一次。
  ///
  /// 在此之前**全仓库没有任何一处订阅它**：libmpv 打不开媒体时既不抛异常、也不置
  /// 任何失败态，页面于是在 2.5 秒兜底定时器到点后照常挂载画面——用户看到的是黑屏
  /// ＋整套控件 ＋ `00:00 / 00:00`，一个字的错误都没有（BUG-2441 现场）。
  StreamSubscription<String>? _errorSub;

  /// 播放器层错误回调（页面挂）：媒体打不开 / 解码失败等 libmpv 侧错误经此上抛。
  ///
  /// 这是 mpv 错误到 UI 的**唯一**通道；不挂它就回到「静默黑屏」的老路。
  void Function(String message)? onPlaybackError;

  /// 本次 load 外挂的分离音轨（[load] 的 `externalAudioTrackUrl`）交给 libmpv 的实际 URI；
  /// 无外挂音轨、或已判定该音轨打开失败后为 null。每次 load 开头清空。
  String? _externalAudioNativeUri;

  /// 本次 load 的外挂分离音轨被 libmpv 拒绝打开（反馈 s3sOy3sD1J：googlevideo 对音频流
  /// 403 → mpv `Can not open external file` → 音轨被丢、画面照放、完全无声），或可选外挂
  /// 音轨（`externalAudioTracks`）一条都没挂上而主流又没有自带音轨。每次 load 开头复位；
  /// 置真的同时调一次 [onExternalAudioTrackFailed]。
  bool get externalAudioTrackFailed => _externalAudioTrackFailed;
  bool _externalAudioTrackFailed = false;

  /// 外挂分离音轨打开失败时调一次（每次 load 至多一次）。页面据此回退到自带音轨的流
  /// 或明确提示无声——此前这条错误只进日志，用户只看到「有画面没声音」。
  void Function()? onExternalAudioTrackFailed;

  /// 记下 `audio-add` 之后认出的可选外挂音轨（[resolveExternalAudioTracks]）。
  ///
  /// 一条都没挂上、主流又没有自带音轨（DASH 纯视频流的唯一音频全部打不开）时，与
  /// [load] 的 `externalAudioTrackUrl` 那条路径同一信号：置 [externalAudioTrackFailed]
  /// 并调 [onExternalAudioTrackFailed]（页面回退或 OSD 明说无声），不再静默无声播放。
  /// `track-list` 读不懂（[resolution] 为 null）时不下结论。
  void _applyExternalAudioResolution(ExternalAudioTrackResolution? resolution) {
    if (resolution == null) {
      debugPrint(
        '[VideoPlayerController] external audio: track-list unreadable',
      );
      _externalAudioSourcesByTrackId = const <String, String>{};
      return;
    }
    _externalAudioSourcesByTrackId = resolution.sourcesByTrackId;
    for (final VideoExternalAudioAdd add in resolution.failed) {
      debugPrint('[VideoPlayerController] audio-add ${add.title} did not open');
    }
    if (resolution.silent && !_externalAudioTrackFailed) {
      _externalAudioTrackFailed = true;
      onExternalAudioTrackFailed?.call();
    }
  }

  /// 纯函数：libmpv 错误 [message] 是否表示外挂音轨 [externalAudioNativeUri] 打不开。
  ///
  /// mpv 在 `audio-add` 的外挂文件打开失败时报 `Can not open external file <uri>.`
  /// （cplayer）。按 URI 精确匹配：外挂字幕 / 别的外挂文件、以及上一片的迟到错误（URI 不同）
  /// 都不算。
  static bool isExternalAudioOpenFailure(
    String message,
    String? externalAudioNativeUri,
  ) {
    if (externalAudioNativeUri == null || externalAudioNativeUri.isEmpty) {
      return false;
    }
    return message.contains('Can not open external file') &&
        message.contains(externalAudioNativeUri);
  }

  /// BUG-2032：随包 libmpv 是否编入 Lua（建 Player 后读 `mpv-configuration`，
  /// 见 [_probeLuaCapability]）。页面在 [load] 完成后落 pref，让全局设置页也能说明。
  MpvLuaCapability luaCapability = MpvLuaCapability.unknown;

  /// 装载 mpv Lua 脚本（设置面板开启开关 / 导入 / [load] 均走此入口）。幂等：已装载
  /// 的路径跳过；未 [load]（无 player）时 no-op——脚本随下次 [load] 由页面
  /// 重新解析传入。关闭开关无法从运行中的实例卸载，只对之后新建的 Player 生效。
  ///
  /// 首次真有脚本要装时先把文字 OSD 层打开（[buildLuaOsdProperties]，见管理器
  /// 文件头"OSD"段）——放在 `load-script` 之前，脚本初始化时的 `mp.osd_message`
  /// 才画得出来。没脚本的 Player 保持 media_kit 的 `osd-level=0`。
  Future<void> applyLuaScripts(List<String> absolutePaths) async {
    final Player? player = _player;
    if (player == null) return;
    final List<String> fresh = <String>[
      for (final String path in absolutePaths)
        if (_loadedLuaScripts.add(path)) path,
    ];
    if (fresh.isEmpty) return;
    luaScriptStates.value = <String, String?>{
      ...luaScriptStates.value,
      for (final String path in fresh) path: null,
    };
    await _setMpvProperties(buildLuaOsdProperties());
    if (!identical(_player, player)) return; // OSD 下发期间 Player 被换/销毁。
    await applyLuaScriptsToPlayer(player, fresh);
    // 视频播放中途才装上脚本（设置面板开关 / 导入）：当前字幕立刻镜像过去。
    _scheduleLuaSubtitleMirrorSync();
  }

  /// BUG-2032：mpv 日志 → 脚本状态。与脚本无关的行（绝大多数）直接丢。
  void _onMpvLogForLuaScripts(PlayerLog log) {
    final LuaScriptLogHit? hit = matchLuaLogToScripts(
      prefix: log.prefix,
      level: log.level,
      text: redactAacsRelayUrls(redactAppNativeProxySecrets(log.text)),
      scriptPaths: _loadedLuaScripts,
    );
    if (hit == null) return;
    luaScriptStates.value = <String, String?>{
      ...luaScriptStates.value,
      for (final String path in hit.paths) path: hit.message,
    };
  }

  /// BUG-2032：读一次 `mpv-configuration` 判断随包 libmpv 有没有编 Lua。每个
  /// controller 只探一次（同一进程内二进制不会变）；非 libmpv 后端读到空串 → 保持
  /// unknown，门控按"可能可用"处理。
  Future<void> _probeLuaCapability() async {
    if (luaCapability != MpvLuaCapability.unknown) return;
    luaCapability = parseMpvLuaCapability(
      await _getMpvProperty('mpv-configuration'),
    );
  }

  /// BUG-2032：Player 置 null 的每一处都必须走这里——去重集、状态表、日志订阅三者
  /// 的作用域都是**单个 Player 实例**，漏清任何一个就是「新 Player 一条
  /// `load-script` 都不发」或「旧 Player 的报错挂在新 Player 上」。
  void _resetLuaScriptState() {
    _loadedLuaScripts.clear();
    luaScriptStates.value = const <String, String?>{};
    unawaited(_luaLogSub?.cancel());
    _luaLogSub = null;
    // 诊断订阅与 Lua 订阅同作用域（同一个 Player 的同一条日志流），一起摘——否则
    // 旧 Player 的迟到日志行会挂在新 Player 的时间轴上，正是这类流水最忌讳的串台。
    unawaited(_diagLogSub?.cancel());
    _diagLogSub = null;
    // 镜像轨与脚本同作用域：Player 没了，轨也随之没了。
    _luaSubtitleMirrorTrackId = null;
    _luaSubtitleMirrorFileReady = false;
  }

  // ── Lua 字幕镜像（#2014，见 video_lua_script_manager.dart 文件头「字幕镜像」段）──

  /// 镜像轨在 libmpv 里的 track id；null = 当前文件上没挂。track id 按文件编号，
  /// 换片后旧 id 可能正好是新片的一条真实轨，所以只在 [_luaSubtitleMirrorLoadToken]
  /// 仍是当前 load 时才拿它去 `sub-remove`。
  String? _luaSubtitleMirrorTrackId;
  int _luaSubtitleMirrorLoadToken = -1;

  /// 当前 load 的文件已 open、libmpv 字幕抑制已下发。`sub-add` 只能挂在已加载的
  /// 文件上：[load] 前段 [setCues] 触发的同步一律等到这里再做。
  bool _luaSubtitleMirrorFileReady = false;

  /// 同步串行化：[setCues] / 关字幕 / 装脚本可能一帧内连发，`sub-remove` 与
  /// `sub-add` 交错会留下两条镜像轨。
  Future<void> _luaSubtitleMirrorChain = Future<void>.value();
  bool _luaSubtitleMirrorSyncQueued = false;

  /// 镜像 SRT 每次换新文件名（mpv 对外挂字幕按路径读，覆写同一路径在 Windows 上可能
  /// 撞上 mpv 仍持有的句柄）；[_luaSubtitleMirrorFile] 是最近一份，换新时删旧的。
  int _luaSubtitleMirrorFileSeq = 0;
  File? _luaSubtitleMirrorFile;

  bool get _luaSubtitleMirrorWanted => shouldMirrorSubtitlesForLua(
    hasLoadedScripts: _loadedLuaScripts.isNotEmpty,
    hasTextCues: _cues.isNotEmpty,
    graphicSubtitleActive: _graphicSubtitleActive,
    playerDecodedSubtitleActive: _playerDecodedTextSub != null,
    blurayNavigationSession: isBlurayNavigationSession,
  );

  /// 排一次镜像同步。没装脚本、也没挂过镜像的播放器直接返回——零开销。
  ///
  /// 已有一次排着没开始的同步就不再追加：同步开跑时才读当时的 cue / 调轴，一次就能
  /// 追上之前所有变化——调轴滑条连拖几十步也只重挂一两次。
  void _scheduleLuaSubtitleMirrorSync() {
    if (_player == null) return;
    if (_loadedLuaScripts.isEmpty && _luaSubtitleMirrorTrackId == null) return;
    if (_luaSubtitleMirrorSyncQueued) return;
    _luaSubtitleMirrorSyncQueued = true;
    _luaSubtitleMirrorChain = _luaSubtitleMirrorChain
        .then((_) => _syncLuaSubtitleMirror())
        .catchError((Object e) {
          debugPrint('[VideoPlayerController] lua subtitle mirror failed: $e');
        });
  }

  /// 按当前状态重挂镜像轨：先摘掉本文件上的旧镜像，需要时再把 [_cues] 写成 SRT
  /// `sub-add ... select`。每个 await 后用 [_isCurrentLoad] 重校验（防 UAF，与本
  /// 文件其余原生下发同一条纪律），并重判 [_luaSubtitleMirrorWanted]——await 期间
  /// 用户可能已换成图形轨 / libmpv 回流 / 关字幕，那时再选中镜像就会抢走真实 `sid`。
  Future<void> _syncLuaSubtitleMirror() async {
    _luaSubtitleMirrorSyncQueued = false;
    final Player? player = _player;
    if (player == null || !_luaSubtitleMirrorFileReady) return;
    final dynamic native = player.platform;
    if (native == null) return;
    final int loadToken = _loadToken;
    final String? staleId = _luaSubtitleMirrorLoadToken == loadToken
        ? _luaSubtitleMirrorTrackId
        : null;
    _luaSubtitleMirrorTrackId = null;
    if (staleId != null) {
      try {
        await native.command(<String>['sub-remove', staleId]);
      } catch (_) {
        // 轨已随文件消失：无需再摘。
      }
      if (!_isCurrentLoad(player, loadToken)) return;
    }
    if (!_luaSubtitleMirrorWanted) return;
    final String srt = buildLuaSubtitleMirrorSrt(_cues, delayMs: _delayMs);
    if (srt.isEmpty) return;
    final File? file = await _writeLuaSubtitleMirrorFile(
      srt,
      player,
      loadToken,
    );
    if (file == null) return;
    if (!_isCurrentLoad(player, loadToken) || !_luaSubtitleMirrorWanted) return;
    // 先确保不画再选轨：离开图形轨时 `sub-visibility` 可能还是 yes，顺序反过来
    // libmpv 会把镜像字幕画进画面，与 overlay 叠成两条。`sub-delay` 同理复位成 0
    // （图形轨残留的偏移会在烘好的时间上再叠一次）。
    await applySubtitleMpvPropertiesToPlayer(player, <String, String>{
      ...buildSubtitleSuppressionProperties(),
      ...buildSubtitleDelayProperty(_subtitleDelayMpvMs),
    });
    if (!_isCurrentLoad(player, loadToken) || !_luaSubtitleMirrorWanted) return;
    try {
      await native.command(<String>[
        'sub-add',
        file.path,
        'select',
        kLuaSubtitleMirrorTrackTitle,
      ]);
    } catch (e) {
      debugPrint('[VideoPlayerController] lua subtitle mirror sub-add: $e');
      return;
    }
    if (!_isCurrentLoad(player, loadToken)) return;
    // `select` 让新轨成为当前主字幕轨：从 `current-tracks/sub` 认回它的 id，标题对上
    // 才记。不能按 track-list 末尾认——TS / 网络流中途动态加流时末尾可能已是别的轨，
    // id 记不下来，下次同步就摘不掉它、又挂一条新的，孤儿镜像轨越积越多。
    final String id = await _getMpvProperty('current-tracks/sub/id');
    final String title = await _getMpvProperty('current-tracks/sub/title');
    if (!_isCurrentLoad(player, loadToken)) return;
    final String? mirrorId = resolveLuaSubtitleMirrorTrackId(
      selectedId: id,
      selectedTitle: title,
    );
    if (mirrorId == null) return;
    _luaSubtitleMirrorTrackId = mirrorId;
    _luaSubtitleMirrorLoadToken = loadToken;
  }

  /// 写出一份新的镜像 SRT，成为 [_luaSubtitleMirrorFile]（旧的一份随之删除）。
  ///
  /// 写盘期间可能已 dispose / 换 Player / 换片（[_isCurrentLoad] 失效）：dispose 与
  /// [_releaseMediaHandles] 已经把那时的镜像文件收走删掉，这份新文件若再挂上去就再也
  /// 没人删，留在 `<专属临时根>/fushi_lua_subtitle_mirror`。所以失效时当场删掉、返回
  /// null；写盘本身失败也删掉半成品再抛出。
  Future<File?> _writeLuaSubtitleMirrorFile(
    String srt,
    Player player,
    int loadToken,
  ) async {
    final Directory dir = appScratchDirectory(
      AppStorageArea.luaSubtitleMirrorTemp,
    );
    if (!await dir.exists()) await dir.create(recursive: true);
    final File file = File(
      p.join(
        dir.path,
        '${identityHashCode(this)}_${_luaSubtitleMirrorFileSeq++}.srt',
      ),
    );
    try {
      await file.writeAsString(srt, flush: true);
    } catch (_) {
      unawaited(discardLuaSubtitleMirrorFile(file));
      rethrow;
    }
    if (!_isCurrentLoad(player, loadToken)) {
      unawaited(discardLuaSubtitleMirrorFile(file));
      return null;
    }
    _deleteLuaSubtitleMirrorFile();
    _luaSubtitleMirrorFile = file;
    return file;
  }

  /// 摘下当前镜像 SRT 的所有权：之后它与本控制器无关，由调用方负责删。
  File? _takeLuaSubtitleMirrorFile() {
    final File? file = _luaSubtitleMirrorFile;
    _luaSubtitleMirrorFile = null;
    return file;
  }

  /// 删掉当前镜像 SRT；[after] 见 [discardLuaSubtitleMirrorFile]。
  void _deleteLuaSubtitleMirrorFile({Future<void>? after}) {
    final File? file = _takeLuaSubtitleMirrorFile();
    if (file == null) return;
    unawaited(discardLuaSubtitleMirrorFile(file, after: after));
  }

  /// 把 libmpv 经客户端 API 推来的一行日志转写进诊断时间轴（2026-09-22）。
  ///
  /// 类别是 `mpv/<mpv 自己的模块前缀>`，于是 [VideoDiagLog] 的 mpv 风格过滤串能按
  /// 模块调级（`mpv/vo=debug` 只放 VO 那一路）。级别按 mpv 的档名直接映射，映射不上
  /// 的当 info。与错误流一样经 [redactAppNativeProxySecrets] 脱敏——诊断日志是给用户
  /// 导出/上传的，代理口令不能随 URL 一起流出去。
  void _onMpvLogForDiagnostics(PlayerLog log) {
    final String prefix = log.prefix.trim();
    final String category =
        '${VideoDiagCategory.mpv}/${prefix.isEmpty ? 'mpv' : prefix}';
    final VideoDiagLevel level =
        VideoDiagLog.levelByName(log.level.trim().toLowerCase()) ??
        VideoDiagLevel.info;
    if (!videoDiagEnabledFor(category, level)) return;
    videoDiag(
      category,
      level,
      redactAacsRelayUrls(redactAppNativeProxySecrets(log.text.trim())),
    );
  }

  /// 着色器「对比原画」旁路态：true 时临时清空 libmpv 着色器（看原画），但**保留**
  /// 启用集 [_shaderPaths]，恢复时一键贴回。供效果对比用（B：缺效果预览/对比）。
  bool _shadersBypassed = false;
  bool get shadersBypassed => _shadersBypassed;

  /// 切换/设置着色器旁路（对比原画）。不改启用集，只切实际喂给 libmpv 的集合。
  /// 返回切换后的旁路态。无 player 时也记下，下次 [load] 据 [_shadersBypassed] 应用。
  Future<bool> setShaderBypass(bool bypass) async {
    _shadersBypassed = bypass;
    final Player? player = _player;
    if (player != null) {
      await applyShadersToPlayer(
        player,
        bypass ? const <String>[] : _shaderPaths,
      );
    }
    return _shadersBypassed;
  }

  /// 旁路态翻转（对比按钮/快捷键用）。
  Future<bool> toggleShaderBypass() => setShaderBypass(!_shadersBypassed);

  /// 运行时应用 mpv 配置（设置面板改动即时生效）。未 [load] 时只记下，下次 [load]
  /// 应用。五平台 libmpv 后端均生效；仅非 libmpv 后端 / 不支持的属性静默 no-op。
  Future<void> applyMpvConfig(VideoMpvConfig config) async {
    _mpvConfig = config;
    // 音量上限调低：音量目标与静音前音量一起收进新上限（mpv 收到更低的 `volume-max`
    // 不会替我们改 `volume`，播放器会停在旧的放大值上）。
    final double max = maxVolume;
    final bool volumeClamped = _lastVolume > max;
    if (volumeClamped) _lastVolume = max;
    if (_volumeBeforeMute > max) _volumeBeforeMute = max;
    final Player? player = _player;
    if (player == null) return;
    final VideoMpvConfig effective = _mpvConfigForCurrentSource(config);
    await applyMpvConfigToPlayer(
      player,
      effective,
      playbackSpeed: _lastSpeed,
      outputVolume: _outputVolume,
      sourceHdr: _appliedTargetPeakSourceHdr,
    );
    _appliedAudioSpdif = resolveAudioSpdif(
      passthrough: effective.audioPassthrough,
      playbackSpeed: _lastSpeed,
      outputVolume: _outputVolume,
    );
    if (volumeClamped && !_muted) await player.setVolume(_lastVolume);
  }

  /// BUG-2691：Android 上服务器元数据已知是 DV P5 的片源，本次开片强制软解
  /// （[shouldForceSoftwareDecodeForDolbyVision]）。只改实际下发的值，用户设置原样
  /// 保存在 [_mpvConfig]；下一个非 DV 片源开片时照常按用户设置下发。
  VideoMpvConfig _mpvConfigForCurrentSource(VideoMpvConfig config) =>
      shouldForceSoftwareDecodeForDolbyVision(
        isAndroid: Platform.isAndroid,
        sourceDolbyVision: _sourceDolbyVisionHint,
      )
      ? config.copyWith(hwdec: 'no')
      : config;

  /// 加载视频并开始播放准备：实例化 [Player] / [VideoController]、打开视频、
  /// 可选挂载外挂字幕、设置初速、seek 到初始位置、订阅播放态、启动 125ms tick。
  ///
  /// 测试宿主无 libmpv，**不要在单测里调用**（会因 `new Player()` 抛）。
  @startsPlayback
  Future<void> load({
    required String bookUid,
    File? videoFile,
    String? mediaUri,
    required List<AudioCue> cues,
    int initialPositionMs = 0,
    required EpisodeStartIntent startIntent,
    // 断点续播开关（偏好 `video_resume_mode`，video_resume.dart）：只拦按断点定起点的
    // 意图，explicitCue 的明确起点不受影响。长视频档在 open 后按真实时长再判一次。
    VideoResumeMode resumeMode = VideoResumeMode.all,
    double initialSpeed = 1.0,
    double initialVolume = 100.0,
    String? externalSubtitlePath,
    bool subtitleExplicitlyOff = false,
    int? renderGraphicStreamIndex,
    List<String> shaderPaths = const <String>[],
    List<String> luaScriptPaths = const <String>[],
    VideoMpvConfig mpvConfig = VideoMpvConfig.defaults,
    Map<String, String> httpHeaderFields = const <String, String>{},
    bool autoPlay = false,
    bool openBlurayMenu = false,
    // 互联 host 下发的蓝光标题段表（与 [mediaUri] 同时给，非 null 时取代它）。与本地
    // 蓝光同一套 EDL 拼法；[nativePlaybackUri] 对 `edl://` 逐段改写自签 https 段。
    BlurayRemoteTitle? remoteDiscTitle,
    // 流式原盘会话的盘源（与 [openBlurayMenu] 同时给；[mediaUri] 给它的设备串）。
    RemoteDiscMenuSource? remoteDisc,
    // 原盘会话（[openBlurayMenu]）调用方在开盘前刚探测 / 安装并验证过的 BD-J 私有 Java
    // 目录；给了就不再探测第二遍（见 [resolveBlurayJavaHomeForOpen]），null = 自己探测。
    String? verifiedBlurayJavaHome,
    // EXlaIL2eKQ：可选外挂音轨（在线源扩展的 `Video.audioTracks`）。与
    // [externalAudioTrackUrl] 同一时机（play / 恢复 seek 之前）以 `audio-add ... auto`
    // 外挂，不强制选中：流自带原声时仍放原声，DASH 纯视频流由 mpv 自动选中外挂音频。
    List<RemoteVideoExternalAudioTrack> externalAudioTracks =
        const <RemoteVideoExternalAudioTrack>[],
    // TODO-1280：YouTube 等分离流（video-only 主流 + audio-only 外挂）的 audio-only 流 URL。
    // 必须在本次 load 内、恢复 seek + play() **之前**经 `audio-add ... select` 外挂，libmpv
    // 才会让它随首个 seek / 起播与视频时间轴同步；若等 load 返回后再挂（play 已开始），新加的
    // 音频 demuxer 从 0 起、不会自动 seek 到当前位置 → 无声，直到用户手动 seek 才重同步。null =
    // 无分离音轨（本地文件 / muxed 自带音轨）。
    String? externalAudioTrackUrl,
    void Function(DefaultEmbeddedSubtitleLoadResult result)?
    onEmbeddedSubtitleAutoLoad,
    // 主字幕默认语言偏好（反馈 Fz9HXThdSW，见 parseSubtitleLanguagePreferences）：
    // 自动抽内封文本轨时先按它挑轨。
    List<String> preferredSubtitleLanguages = const <String>[],
    // 本视频的目标语言标签（`ja` / `zh-Hant` …，见 subtitle_language_target.dart）：
    // 偏好都没命中时按它挑最匹配的文本轨（中文先挑繁 / 简对上的）；空串 = 语言未知，
    // 退用音轨语言，再不行才取第一条文本轨（旧行为）。
    String subtitleLanguageTag = '',
    // 同一集无感热恢复（如远端流中断后静默重载）：保留当前已加载的主/副字幕 cue、
    // 双语拆分、手改覆盖、图形字幕时间表、章节与 A-B 循环，不重复清空/闪烁。
    bool preserveSubtitlesForSameMedia = false,
    // 这次载入的起播恢复票（[cues] / 图形轨 / 自动挑的内封轨都是它要恢复的）：用户在载入
    // 途中改选 / 关了字幕时据此让位，见 `subtitle_track_pick.dart`。
    SubtitleRestoreTickets? subtitleRestore,
  }) async {
    assert(
      (videoFile == null) != (mediaUri == null),
      'Provide exactly one of videoFile or mediaUri.',
    );
    final int loadToken = ++_loadToken;
    // 换片：上一片的试听归位点作废。
    _previewReturnMs = null;
    // 换片：上一片的内封文本字幕自动抽取作废（BUG-4838），本片另起一个取消信号。
    _cancelEmbeddedTextExtract();
    _embeddedTextExtractCancel = Completer<void>();
    // BUG-3767：mpv 不把上一片的 `aid=no` 沿用到新文件，上一片的音频恢复状态作废。
    _audioOutputRecovery.reset();
    // 换片：A-B 端点是旧片的时间轴，作废；有限次数循环数的是旧片那一句，连模式一起关
    // （只清次数会把「循环 N 次」变成无限循环）。无限循环模式与自动暂停是会话级开关，保留。
    // 同一集无感热恢复保持时间轴不变，保留 A-B 循环。
    if (!preserveSubtitlesForSameMedia) {
      _resetAbLoop();
      if (_loopRepeatsRemaining != null) setLoopCurrentCue(false);
    }
    // 上一片的外挂音轨判定作废（见 [externalAudioTrackFailed]）。
    _externalAudioNativeUri = null;
    _externalAudioTrackFailed = false;
    _externalAudioSourcesByTrackId = const <String, String>{};
    // iOS：来源文件夹里的视频是原地引用，libmpv 打开前必须处在安全作用域访问窗口内
    // （BUG-3697）。其它平台 / 不在任何来源下的文件 no-op。
    if (videoFile != null) {
      await SourceFolderAccess.instance.ensureForPath(videoFile.path);
      if (loadToken != _loadToken) return;
    }
    _resetDiscMenu();
    if (openBlurayMenu) _discVerifiedJavaHome = verifiedBlurayJavaHome;
    if (openBlurayMenu && remoteDisc != null) {
      // Remote disc: libbluray / libdvdnav read the host's share over HTTP; the
      // virtual root only tells titles apart, nothing reads from it.
      _discRootPath = remoteDisc.identityRoot;
      _discIsDvd = remoteDisc.isDvd;
      _discRemote = remoteDisc;
      _miningSourceOverride = null;
      _miningAudioSourceOverride = null;
    } else if (openBlurayMenu) {
      // Blu-ray `.mpls` or DVD `TITLE_nn.dvdtitle` member: both name their disc.
      final String? root = videoFile == null
          ? null
          : discRootForMemberPath(videoFile.path);
      if (root == null) throw const VideoDiscMenuException('invalid-disc-root');
      _discRootPath = root;
      _discIsDvd = isDvdTitlePath(videoFile!.path);
      _miningSourceOverride = null;
      _miningAudioSourceOverride = null;
    }
    // 换片同样要复位：上一片的「已打开」不能给新片背书，否则新片 open 失败时旧
    // 证据仍让三个位置写入点放行、把 0 写进新片的进度。
    _mediaOpened = false;
    // 上一片的镜像轨随 loadfile 消失；新片 open 之前不能 `sub-add`（#2014）。
    _luaSubtitleMirrorFileReady = false;
    _luaSubtitleMirrorTrackId = null;
    // 上一片没落地的 seek 目标不属于这一片；这一片的「在途目标」就是它的起播点
    // （BUG-2731 后续）。重开流（换档 / 换音轨 / 自适应降档）还在打开、缓冲时再换一次档，
    // 读 [resumePositionMs] 必须拿到这次要去的起点，而不是复用的 Player 上一条流的残留
    // 位置或新流起播前的 0。open 后按真实 duration 复核出 resolvedStartMs 再覆盖一次。
    final int requestedStartMs = openBlurayMenu || initialPositionMs < 0
        ? 0
        : initialPositionMs;
    final int preloadStartMs = resolveVideoStart(
      intent: startIntent,
      savedPositionMs: requestedStartMs,
      durationMs: null,
      mode: resumeMode,
    );
    SeekRequest? restoreSeek = _seekTracker.begin(
      kind: SeekKind.restore,
      targetMs: preloadStartMs,
      fromMs: null,
    );
    _bookUid = openBlurayMenu ? null : bookUid;
    // 蓝光播放列表：`videoPath` 指向 `BDMV/PLAYLIST/*.mpls` 时，先把它解析成内核吃
    // 得下的东西——单段完整覆盖给 `STREAM/*.m2ts` 真实路径，多段/需截取给 `edl://`
    // 拼接。放在 load 里而不是页面里，是为了让外部打开、画质重载这些别的入口一起覆
    // 盖到。解析不出来（盘坏了/被删了一半）时原样透传，让 libmpv 的真实错误经
    // `onPlaybackError` 浮上来，而不是在这里编一个更像样但不真的理由。
    final BluraySource? bluray =
        !openBlurayMenu &&
            videoFile != null &&
            isBlurayPlaylistPath(videoFile.path)
        ? await resolveBluraySource(videoFile.path)
        : null;
    // Keep the local identity for subtitles/mining. Only the native playback
    // URI receives a command-scoped decrypted loopback capability. The disc
    // menu (`bd://menu`) is read by libbluray itself; `resolve` returns its
    // `.mpls` path unchanged, so the session stays empty there.
    final AacsMediaSession aacsSession = AacsMediaSession();
    // A DVD title is a virtual member path: libdvdnav reads the disc
    // (`dvd://<title-1>/<disc>`), never a file at that path.
    final String? dvdTitleUri = !openBlurayMenu && videoFile != null
        ? dvdPlaybackUriForTitlePath(videoFile.path)
        : null;
    // 本地视频旁的外挂音轨（`ep01.jpn.mka`、`Audio 5.1/…mka`）：与 open 并行列目录，
    // 下面和在线源的可选外挂音轨走同一条 `audio-add … auto`，不抢原声。原盘 / DVD
    // 标题 / 播放列表不是一个文件旁的外挂件，不找。
    final Future<List<RemoteVideoExternalAudioTrack>> localSidecarAudio =
        videoFile != null &&
            !openBlurayMenu &&
            bluray == null &&
            dvdTitleUri == null
        ? discoverLocalSidecarAudioTracks(videoFile.path)
        : Future<List<RemoteVideoExternalAudioTrack>>.value(
            const <RemoteVideoExternalAudioTrack>[],
          );
    final String? localPlaybackSource;
    try {
      localPlaybackSource = videoFile == null
          ? null
          : dvdTitleUri ??
                (bluray == null
                    ? await aacsSession.resolve(videoFile.path)
                    : await aacsSession.playbackSource(bluray));
    } catch (_) {
      await aacsSession.close();
      rethrow;
    }
    if (loadToken != _loadToken) {
      await aacsSession.close();
      return;
    }
    final bool hadProtectedAacsSession = _aacsSessions.any(
      (AacsMediaSession session) => session.hasProtectedStreams,
    );
    // Preparing a successor does not detach the native player's current input.
    // Retain every adopted session until a current load successfully opens.
    _aacsSessions.add(aacsSession);
    // 下游吃 `_videoPath` 的是内嵌字幕抽取、制卡裁剪、字幕自动对轴这些 ffmpeg 链路，
    // 它们要的是一段真实码流，不是播放列表——但**只有形态 1（单段整段用满）**时第一
    // 段 m2ts 的时间轴才等于播放时间轴。`edl://` 拼接形态下播放位置在拼接后的虚拟轴
    // 上，拿它去第一段码流上按同一毫秒裁，制出来的卡音频是别的句子、截图是别的画面，
    // 而且是静默错。那时保留 `.mpls` 身份，由共享 ffmpeg 后端按同一播放列表的
    // IN/OUT 构造完整时间轴，制卡、ASR 与字幕对轴都不得借用第一段的文件时间轴。
    _videoPath = openBlurayMenu
        ? null
        : bluray != null && bluray.isPlainFile
        ? bluray.primaryStreamPath
        : videoFile?.path;
    _blurayChapters = bluray?.chapters ?? remoteDiscTitle?.chapters;
    // BUG-2455：交给 native 的 URL 统一过 [nativePlaybackUri]——互联 host 的自签
    // https 流降成明文 http 交给中继，由中继按配对指纹钉扎升回 https；本地文件 /
    // 公网流原样。native 侧从此不碰互联 host 的 TLS（随包 libmpv 换成 libcurl 后默认
    // 校验证书，自签 host 直连必失败）。
    // 互联蓝光标题的段表拼成 EDL 后同样经这里收口：`nativePlaybackUri` 对 `edl://`
    // 逐段改写（host 的自签 https 段降级给本地中继）。
    final String sourceUri = nativePlaybackUri(
      openBlurayMenu
          ? (_discIsDvd ? 'dvd://menu' : 'bd://menu')
          : remoteDiscTitle?.edlUri() ??
                mediaUri ??
                // EDL 串与解密回环 URL 都不是文件路径，不能再过 `mediaUriForVideoPath` 包成 file://。
                (localPlaybackSource!.startsWith('http://') ||
                        localPlaybackSource.startsWith('edl://') ||
                        localPlaybackSource.startsWith('dvd://')
                    ? localPlaybackSource
                    : mediaUriForVideoPath(localPlaybackSource)),
    );
    _sourceIsNetwork = isNetworkStreamUri(sourceUri);
    // 换源即作废上一条流的 HLS / 缓冲判据（BUG-3618），由网络流采样重新读。
    _seekStreamIsHls = false;
    _seekableRangesSnapshot = const <MpvSeekableRange>[];
    // 远端流 URL 带 api_key / PlaySessionId；调试日志可一键上传，先脱敏。
    debugPrint(
      '[video-load] cues=${cues.length} '
      'uri=${aacsSession.hasProtectedStreams ? '[decrypted Blu-ray]' : redactCredentialsInText(sourceUri)}',
    );
    // TODO-1312：换片复位副字幕 cue 流（旧下标对新片失效；新集副字幕由页面
    // _restoreSecondarySubtitle 重挂）。在 setCues 之前复位，让 setCues 的单次
    // notify 已反映清空后的副字幕状态。
    // 同一集无感热恢复（preserveSubtitlesForSameMedia）：只停旧容器的 libmpv 回流
    // 订阅（新 open 会重建容器轨表，调用方随后重绑），保留已在内存中的主/副字幕 cue、
    // 双语拆分、手改覆盖、图形字幕时间表与章节，避免闪烁与重复下载。
    _stopSecondaryPlayerDecodedText();
    if (!preserveSubtitlesForSameMedia) {
      installLoadSubtitles(
        openBlurayMenu ? const <AudioCue>[] : cues,
        subtitleRestore,
      );
      _clearChaptersForNewLoad();
    } else {
      _stopPlayerDecodedText();
    }
    // 换片（复用 player）复位图形字幕标志：新片默认非图形轨，仅当下面
    // [renderGraphicStreamIndex] 触发的 [selectEmbeddedGraphicTrack] 成功才重新置 true。
    // 这样复用 player 时上一段视频的图形轨 `sub-delay` 不会残留到新片（BUG-301）。
    // 不依赖 setCues(空) 复位——空 cue 也可能是图形轨场景。
    _graphicSubtitleActive = false;
    if (!preserveSubtitlesForSameMedia) {
      _resetGraphicTimingTables();
      _graphicAnchorCue = null;
    }
    // 网络流图形字幕整轨抽取的输入（交给 native 之前的原始地址 + 同一份请求头）。
    _mediaUri = openBlurayMenu ? null : mediaUri;
    _mediaHttpHeaders = Map<String, String>.unmodifiable(httpHeaderFields);

    // 重复 load（换集）：取消上一次的 tick / 订阅，但**复用同一 Player /
    // VideoController**，不 dispose 重建。复用是关键（BUG-120）——media_kit 全屏是推到
    // 根 navigator 的独立路由，绑定的是「进入全屏那一刻」的 VideoController 实例；若每次
    // 换集 dispose+new VideoController，全屏路由仍绑在旧（已 dispose）实例上 → 全屏换集
    // 黑屏、00:00（退全屏看窗口侧新实例才正常）。复用后只 player.open 换片，全屏路由始终
    // 绑同一实例 → 新视频正常渲染；也是 media_kit 切播放列表的正规姿势。
    _tick?.cancel();
    _tick = null;
    _stopCacheSpeedSampling();
    // TODO-1119：换片复位黑闪采样窗基线（新片计数器从头；不复位「已触发」——每控制器
    // 生命周期只提示一次，换集不再重复弹）。
    _blackFlickerDetector.resetWindows();
    _lastFlickerSampleAt = null;
    _lastPresentStats = null;
    _flickerHwdecActive = null;
    await _playingSub?.cancel();
    _playingSub = null;
    await _completedSub?.cancel();
    _completedSub = null;
    _completedFiredForLoad = false;
    await _widthSub?.cancel();
    _widthSub = null;
    await _heightSub?.cancel();
    _heightSub = null;
    await _bufferingReadySub?.cancel();
    _bufferingReadySub = null;
    await _bufferingIndicatorSub?.cancel();
    _bufferingIndicatorSub = null;
    await _playingIndicatorSub?.cancel();
    _playingIndicatorSub = null;
    await _positionSub?.cancel();
    _positionSub = null;
    bufferingIndicatorVisible.value = false;
    await _durationReadySub?.cancel();
    _durationReadySub = null;
    await _deferredRestoreSub?.cancel();
    _deferredRestoreSub = null;
    _playableEndCorrection?.dispose();
    _playableEndCorrection = null;
    _lastSeekTargetForDiag = null;
    _setSubtitleCuesLoading(false);

    // 裸 `Player()`：**必须保持 `PlayerConfiguration.pitch == false`（media_kit 默认）**
    // ——这是视频调速不闪退的根因不变量（TODO-116）。media_kit `setRate` 的分支由
    // `configuration.pitch` 决定（media_kit-1.2.6 `real.dart:817`）：
    //   - 开启该配置时：**每次调速**都 `_setPropertyString('af', 'scaletempo:scale=…')`
    //     重写 libmpv 用户音频滤镜链。这正是有声书在 Win 上反复重配 mpv af 滤镜图崩溃的
    //     那条路（TODO-070/BUG-070，已用 `JustAudioMediaKit.pitch=false` 修有声书侧）。
    //   - 关闭（默认）时：只 `_setPropertyDouble('speed', rate)`，不动 af 链 → 安全。
    // 视频走裸 `Player()`（不经 just_audio / JustAudioMediaKit），保音高靠在 `load` 里
    // 一次性设的 `audio-pitch-correction=yes`（VideoMpvConfig，[applyMpvConfigToPlayer]），
    // 与每次调速无关。**切勿**为「保音高」给这里的 `Player()` 传开启该配置的
    // `PlayerConfiguration`——那会让视频每次调速重写 af 滤镜图、在 Windows 上回归
    // TODO-070 的调速闪退。守卫：`fushi/test/media/video/video_speed_pitch_guard_test.dart`。
    if (_player == null) {
      // 上一个视频页的原生拆除还没落定就建新 Player = BUG-2441 的触发时序，先等它。
      await awaitPendingNativeDisposal();
      if (loadToken != _loadToken) return; // 等待期间换片/销毁。
    }
    final Player player = _player ?? Player();
    _bindSeekEvents(player);
    if (_seekBackend == null) {
      // 后端不回报 seek 收场：没人能让起播点那条记录落地，不留着它挡进度写入。
      _seekTracker.clear();
      restoreSeek = null;
    }
    if (_player == null) {
      _player = player;
      // BUG-1545：**必须**把本次 load 的 hwdec 策略随 configuration 传进
      // [VideoController]。media_kit_video 的 `NativeVideoController.create` 把
      // `configuration.hwdec == null` 兜底成 **`'auto'`**，并在建控制器时立刻
      // `setProperties({'vo', 'hwdec', 'vid'})` 下发到 libmpv（vendored
      // `third_party/media_kit_video/lib/src/video_controller/native_video_controller/
      // real.dart:121,159`）。而本类下发用户策略的 [applyMpvConfigToPlayer] 当时排在
      // `player.open` **之后**（#3722 video-19 起已挪到 open 之前，这里的时间窗仍由
      // configuration 从源头消除），于是首个文件的视频解码链是拿 `auto`
      // 初始化的——`auto` 是 mpv 的**全量**硬解列表（含非 copy 的 `cuda` / `nvdec`），
      // 而 [VideoMpvConfig] 的合法值域只有 `{no, auto-safe, auto-copy}`
      // （`video_mpv_config.dart` 的 `hwdecs` 白名单），**从不允许 `auto`**。
      // Windows + NVIDIA 上这条 CUDA 分支会在解码链初始化时调 `cuInit()` /
      // `cuCtxCreate_v2()`，在 nvcuda64.dll 内部空指针解引用，**整个进程 0xC0000005
      // 闪退**（三份 minidump 栈完全一致）。传 configuration 让策略在**第一次属性
      // 下发**就生效，`auto` 再也不会到达 libmpv——消除时间窗本身，而不是事后覆盖。
      // 与 [buildMpvProperties] 用同一个 [resolvePlatformHwdec] 解析，两处取值恒一致
      // （Android 仍是 copy 变体，BUG-465 不回归）。
      //
      // BUG-1639：**光把 `auto` 换成 `auto-safe` 并不够** —— `auto-safe` 的白名单里
      // `nvdec` 就是 CUDA，而 Windows 上 media_kit 同样走 GL 纹理渲染、`d3d11va`
      // interop 必然建不出 device，于是必然回退到它，同一条 `cuCtxCreate_v2` 崩溃复发。
      // 故 [resolvePlatformHwdec] 现在在 Windows 下发不含 CUDA 的 `d3d11va` 候选列表，
      // 让 CUDA 后端从值域里消失（详见该函数注释与 `docs/bugs/BUG-1639-*.md`）。
      _videoController = VideoController(
        player,
        configuration: VideoControllerConfiguration(
          hwdec: resolvePlatformHwdec(
            _mpvConfigForCurrentSource(mpvConfig).hwdec,
          ),
        ),
      );
      // 测试 / 取证钩子（与 runner 的 FUSHI_TEST_* 同类）：FUSHI_TEST_MPV_LOG_FILE 指定
      // 路径时让 libmpv 把 verbose 日志写到该文件（VO / 交换链 / hwdec 协商全在里面，
      // HDR 输出真机取证靠它）。不设即零行为。
      //
      // 用户 2026-09-22 的「日志尽量全一点跟 mpv 一样」在这里落地：诊断开关打开后走
      // **同一条路**，只是路径改成用户可导出的 [VideoDiagLog.mpvLogFilePath]。产出的
      // 不是「模仿 mpv 格式的自研日志」，而是 libmpv 自己写的那一份——解码器选择、
      // hwdec 协商、VO 交换链、demuxer 缓存、逐帧 framedrop 全在里面，这是任何 Dart
      // 侧埋点都复刻不出来的。取证入口优先于用户开关（真机取证时不被它干扰）：同名
      // `--dart-define` 最先（Android / iOS 真机的进程环境从外面投不进来，编译期定义
      // 是唯一入口，Android 写进 `/data/user/0/<applicationId>/files/…` 由测试自己
      // 回读），其次环境变量，最后才是诊断开关。
      const String mpvLogFileDefine = String.fromEnvironment(
        'FUSHI_TEST_MPV_LOG_FILE',
      );
      _nativeMpvLogFile = mpvLogFileDefine.isNotEmpty
          ? mpvLogFileDefine
          : Platform.environment['FUSHI_TEST_MPV_LOG_FILE'] ??
                (VideoDiagLog.instance.enabled
                    ? VideoDiagLog.instance.mpvLogFilePath
                    : null);
      // TODO-1212：登记文件句柄释放（幂等，只在首次建 Player 时登记一次）。
      // mediaPath 每次现算：换集后这个 Player 握的是另一个文件，登记时快照会让
      // 「删这一集前先放句柄」放错对象。
      _mediaHandleRegistration ??= MediaHandleRegistry.instance.register(
        _releaseMediaHandles,
        mediaPath: () =>
            _discRootPath ??
            (videoPath == null
                ? null
                : discRootForMemberPath(videoPath!) ?? videoPath),
      );
      // BUG-739：设备切换后回补音量目标（详见 [_audioDeviceSub] 字段注释）。随 Player
      // 生命周期挂一次；换集复用同一 Player 不重挂，避免叠加订阅。
      _audioDeviceSub = player.stream.audioDevice.listen((_) {
        final Player? current = _player;
        if (current == null) return;
        unawaited(current.setVolume(_muted ? 0.0 : _lastVolume));
      });
      _audioDevicesSub = player.stream.audioDevices.listen((_) {
        if (!identical(_player, player)) return;
        _audioOutputRecovery.onAudioDevicesChanged();
      });
      // BUG-2032：脚本报错归因。同样随 Player 生命周期挂一次，换集复用不重挂。
      _luaLogSub = player.stream.log.listen(_onMpvLogForLuaScripts);
      // 诊断时间轴（2026-09-22）：把 libmpv 经客户端 API 推上来的日志行也转写进
      // [VideoDiagLog]，好让 mpv 的报错与 Flutter 帧耗时 / 查词阶段在**同一条**时间
      // 轴上按同一把 uptime 尺对齐。全量 verbose 仍只进 libmpv 自己的 log-file（上面
      // 下发的那份），这里默认只留 info 及以上（过滤串 `mpv=info`），避免把统一时间轴
      // 淹掉。独立订阅、不动上面那行——它被接线守卫逐字钉住。
      _diagLogSub = player.stream.log.listen(_onMpvLogForDiagnostics);
      _discTrackSub = player.stream.track.listen((Track _) {
        _onDiscTracksChanged(player);
      });
      _discLogSub = player.stream.log.listen((PlayerLog log) {
        _onDiscNativeLog(player, log);
      });
      _discTracksSub = player.stream.tracks.listen((Tracks _) {
        _onDiscTracksChanged(player);
      });
      // BUG-2441：给 libmpv 层错误一个归宿。同样随 Player 生命周期挂一次。
      //
      // 这里**只校验 player identity、不校验 loadToken**，是因为消费端
      // （`VideoFushiPage._handlePlaybackError`）只落日志、不做任何判决：换集时上一片
      // teardown 的迟到 error 记进日志无害，反而是有用的取证。
      //
      // ⚠ 若将来把这条流接到任何**判决**上（置失败态、停播、切源……），必须先补
      // `_isCurrentLoad(player, loadToken)` 双判据——换集复用同一 Player 时单靠
      // identity 区分不出「旧片的迟到错误」和「新片的真错误」，会把正在正常加载的
      // 新一集打成失败。本文件其余 8 处原生下发都用双判据，同理。
      _errorSub = player.stream.error.listen((String message) {
        if (!identical(_player, player)) return; // 旧 Player 的迟到错误不算数。
        // BUG-3767：音频设备打不开 → 进入恢复。恢复尝试自己按双判据校验，且只在 mpv
        // 音轨确实处于 `aid=no` 时才写回，旧片迟到的这条错误不会切掉新片的音轨。
        _audioOutputRecovery.onPlayerError(message);
        // 外挂分离音轨打不开：判决只认本次 load 记下的那条 URI（上一片的迟到错误 URI 不同，
        // 匹配不上），每次 load 至多上报一次。
        if (isExternalAudioOpenFailure(message, _externalAudioNativeUri)) {
          _externalAudioNativeUri = null;
          _externalAudioTrackFailed = true;
          onExternalAudioTrackFailed?.call();
        }
        onPlaybackError?.call(
          redactAacsRelayUrls(redactAppNativeProxySecrets(message)),
        );
      });
    }
    // 下面 8 处连续原生 FFI 下发（`open` / 网络缓存 / `setSubtitleTrack(no)` / 字幕抑制
    // / 着色器 / mpv 配置 / 音量 / 速率）全用方法开头捕获的局部 [player]。这些 await 缺口
    // 内用户随时可能退出页面 / 换集，触发 [dispose]（`_loadToken++` +
    // `unawaited(_player.dispose())` 异步释放底层 libmpv NativePlayer + `_player=null`）。
    // 恢复后若仍用捕获的 [player] 向已释放 handle 下发 = 原生 use-after-free（访问违例，
    // 0xc0000005）。与本文件 [_refreshChaptersForLoad] / [selectEmbeddedGraphicTrack] 一致，
    // **每个 await 后都用 [_isCurrentLoad] 双判据（player identity + loadToken）重校验**，
    // 过期立即 `return` 干净放弃后续下发（不留半初始化——下面的订阅/tick 尚未挂起）。
    // TODO-1000（BUG-528）：防盗链 header（YouTube 流的 User-Agent 等）**必须在 open 之前**
    // 随 Media 下发——googlevideo 对 UA 不匹配的首个请求返 403，libmpv open 即失败、
    // duration/position 永远 0（黑屏卡 loading）。media_kit 用 `on_load` hook 从 Media 缓存里
    // 取 httpHeaders 设 `http-header-fields` 后才真正打开 URL（media_kit-1.2.6 real.dart:2145），
    // 故 header 走 Media 构造参数才赶得上 open。open 后的 [applyHttpHeaderFieldsToPlayer] 保留，
    // 为随后（本方法内、seek/play 之前）外挂的 audio-only 音轨设全局属性（TODO-1280）。
    // 根治 BUG-801：libmpv 默认 `sub-auto=exact` 会在 `open()` 加载文件时**自动加载与视频
    // 同名的 sidecar 外挂字幕**（用户放在视频旁的 `<video>.ass/.srt`），把它选成字幕轨、
    // 经 media_kit 的原生 `SubtitleView` 渲染，与 Fushi 自己解析同一 .ass 得到的可点
    // [VideoSubtitleOverlay] **叠成两条同句字幕**（原生较小钉底、overlay 较大随控制条避让）。
    // 抑制属性（下面 open 之后的 [buildSubtitleSuppressionProperties]）设 `sub-auto=no` 已**太迟**
    // ——sidecar 在 `open()` 那一刻就已随 `sub-auto=exact` 自动加载并选中。故必须在 **open 之前**
    // 下发 `sub-auto=no`，让 libmpv 从一开始就不自动加载 sidecar；字幕一律走 Fushi 自己的解析
    // （sidecar/内嵌文本轨抽成 cue 走 overlay，图形 PGS 轨由 [selectEmbeddedGraphicTrack]
    // 显式选轨渲染，均不受 `sub-auto=no` 影响）。open 后仍再下发一次做兜底（内嵌轨 open 后异步
    // 就绪的重选竞态，BUG-190）。仅 libmpv 后端生效，非 libmpv 静默 no-op（见 helper）。
    _setDiscLoadStage('subtitle-setup');
    await applySubtitleMpvPropertiesToPlayer(
      player,
      buildSubtitleSuppressionProperties(),
    );
    if (!_isCurrentLoad(player, loadToken)) return; // open 前抑制下发后换片/销毁。

    // BUG-1288：恢复位置必须在 **open 之前**作为加载参数（libmpv `start`）下发，而不是
    // 等 open 返回后再 seek。media_kit 的 `open()` 把真正触发加载的 `playlist-pos` 写在
    // 命令序列最后且不等它完成；open 后发的 seek 会被随后完成的 loadfile 按 `start`
    // （默认 0）覆盖 → 「闪过断点那一帧又跳回开头」。详见 [applyMpvStartPosition] 文档。
    //
    // 此处 duration 尚不可知，故按 intent 先算一次（[resolveEpisodeStart] 的 duration=null
    // 分支已把 manualPrevious/autoAdvance 归 0，不会给「本就该从头」的入口设 start）；
    // near-end 判定要等 open 后真实 duration，在下面复核并按需拉回 0。
    // （[requestedStartMs] / [preloadStartMs] 在方法开头算好，同时登记成在途目标。）
    _setDiscLoadStage('disc-prepare');
    await _prepareDiscMenu(player, loadToken);
    if (!_isCurrentLoad(player, loadToken)) return;
    if (_mpvStartOptionArmed && (openBlurayMenu || preloadStartMs <= 0)) {
      await clearMpvStartPosition(player);
      _mpvStartOptionArmed = false;
      if (!_isCurrentLoad(player, loadToken)) return;
    }
    final bool startArmed =
        !openBlurayMenu && await applyMpvStartPosition(player, preloadStartMs);
    if (startArmed) _mpvStartOptionArmed = true;
    if (!_isCurrentLoad(player, loadToken)) return; // start 下发后换片/销毁。

    // 装载 mpv Lua 脚本（开关开启时页面传入目录全集）。幂等：同一 Player 内已装载
    // 路径跳过，不会重复实例化脚本（见 [applyLuaScripts]）。
    //
    // **必须在 `open` 之前**：mpv 脚本的惯用入口是 `mp.register_event("start-file")` /
    // `"file-loaded"`，这两个事件由 loadfile 触发。装载晚于 `open` 时，本次 load 的
    // 文件事件在脚本注册回调之前就已经发完了——首个文件上所有基于文件加载事件的脚本
    // （autoload、按文件切 profile、自动字幕）全部空转，要换到下一集才开始生效，
    // 用户观感是「脚本时灵时不灵」。放在 open 前则脚本必然赶上首个 loadfile。
    // `NativePlayer.command` 自带 waitForInitialization，不需要额外等 Player 就绪。
    //
    // BUG-2032：先探一次随包 libmpv 有没有编 Lua（每 controller 一次，`getProperty`
    // 同样自带 waitForInitialization）。探测不门控下发——没编 Lua 的 libmpv 上
    // `load-script` 本就是无害 no-op，门控的意义在设置页如实说明，不在这里省一条命令。
    _setDiscLoadStage('lua-setup');
    await _probeLuaCapability();
    if (!_isCurrentLoad(player, loadToken)) return; // 能力探测后换片/销毁。
    // 编了 Lua 的 libmpv 自带 ytdl_hook：不关掉它，网络流加载失败时 mpv 会绕开
    // Dart 解析链路去拉 yt-dlp（见 [buildLuaHostBaselineProperties]）。无论装没装
    // 用户脚本都要下发，且必须早于 open。
    await _setMpvProperties(buildLuaHostBaselineProperties());
    if (!_isCurrentLoad(player, loadToken)) return; // 基线属性下发后换片/销毁。
    await applyLuaScripts(luaScriptPaths);
    if (!_isCurrentLoad(player, loadToken)) return; // 脚本装载后换片/销毁。

    // Resolve every HLS segment, redirect and external audio request in Dart.
    // Configure before loadfile so its first request uses the same policy.
    _setDiscLoadStage('proxy-setup');
    final Uri nativeProxy = await ensureAppNativeProxyEndpoint();
    if (!_isCurrentLoad(player, loadToken)) return;
    final dynamic nativePlayer = player.platform;
    try {
      await nativePlayer.setProperty('http-proxy', nativeProxy.toString());
    } on Exception catch (e) {
      throw NativeProxySetupException(e);
    }
    if (!_isCurrentLoad(player, loadToken)) return;

    // Native file logging bypasses Dart redaction. Turn it off before any
    // protected URL reaches loadfile; switching back restores it after open.
    if (aacsSession.hasProtectedStreams) {
      await nativePlayer.setProperty('log-file', '');
      if (!_isCurrentLoad(player, loadToken)) return;
    } else if (!hadProtectedAacsSession &&
        _nativeMpvLogFile != null &&
        _nativeMpvLogFile!.isNotEmpty) {
      await nativePlayer.setProperty('log-file', _nativeMpvLogFile!);
      if (!_isCurrentLoad(player, loadToken)) return;
      await nativePlayer.setProperty('msg-level', 'all=v');
      if (!_isCurrentLoad(player, loadToken)) return;
    }

    // 网络缓存/预读调优（含 `network-timeout`）**必须在 open 之前**下发。media_kit 建
    // Player 时就把 `network-timeout` 钉成 5（media_kit-1.2.6
    // `native/player/real.dart:2394`），而这里所有网络流都经上面的 Dart 中继
    // （`http-proxy`）取字节——mpv 眼里的「对端」是中继，中继要等真上游先回字节才有
    // 东西转发。在线视频源的 CDN 首字节常在 5~15s（hoster 重定向 / 冷缓存 / 限流），
    // 于是 loadfile 的第一个请求在 5s 就被 mpv 撕掉：媒体压根打不开，duration/position
    // 恒 0，页面等满宽限后报「播放器打不开该视频」——用户观感就是「点开必超时」。
    // 属性放到 open 后再设已经太迟（第一个请求早就发出去了），首次 open 永远吃 5s。
    // 这几条都是 libmpv 运行时全局属性，open 前设合法且正是 mpv 自己的配置时序。
    _setDiscLoadStage('cache-setup');
    await applyNetworkCachePropertiesToPlayer(player, sourceUri);
    if (!_isCurrentLoad(player, loadToken)) return; // 网络缓存调优后换片/销毁。

    // mpv 画质 / 解码配置与音量、倍速（#3722 video-19）：与片源无关，**在 open 之前**
    // 按序下发。open 只发出 loadfile 就返回，之后的属性写要排在 mpv 加载文件、建解码链
    // 那一轮后面逐条回包：真 libmpv 实测（1080p H.264 + AAC 本地样片、31 条配置属性）
    // 放在 open 后时「open 返回 → 首帧推进」约 360–530 ms（复用 Player 换片约
    // 170–210 ms），且首个文件的音频输出按默认声道开好后又因 `audio-channels` 重开一次；
    // 放在 open 前两者都约 80–100 ms、音频输出只开一次。`volume-max` 仍先于音量。
    // 五平台 libmpv 生效；仅非 libmpv 后端 / 不支持属性 no-op。
    _mpvConfig = mpvConfig;
    // 直通是否生效取决于开片倍速与可听音量（见 [resolveAudioSpdif]），这里按本次
    // 即将下发的初值判定，下面设音量 / 速率时不必再切一次。
    final VideoMpvConfig effectiveMpvConfig = _mpvConfigForCurrentSource(
      _mpvConfig,
    );
    final double initialOutputVolume = initialVolume
        .clamp(0.0, maxVolume)
        .toDouble();
    // 片源动态范围此时还不知道：按 SDR 下发，`video-params` 到位后由
    // [_syncHdrTargetPeak] 改写。
    _appliedTargetPeakSourceHdr = false;
    await applyMpvConfigToPlayer(
      player,
      effectiveMpvConfig,
      playbackSpeed: initialSpeed,
      outputVolume: initialOutputVolume,
    );
    _appliedAudioSpdif = resolveAudioSpdif(
      passthrough: effectiveMpvConfig.audioPassthrough,
      playbackSpeed: initialSpeed,
      outputVolume: initialOutputVolume,
    );
    if (!_isCurrentLoad(player, loadToken)) return; // mpv 配置下发后换片/销毁。

    _setDiscLoadStage('playback-properties');
    initialVolume = initialVolume.clamp(0.0, maxVolume).toDouble();
    _lastVolume = initialVolume;
    if (initialVolume > 0) _muted = false;
    await player.setVolume(initialVolume);
    if (!_isCurrentLoad(player, loadToken)) return; // 设音量后换片/销毁。

    _lastSpeed = initialSpeed;
    await player.setRate(initialSpeed);
    if (!_isCurrentLoad(player, loadToken)) return; // 设速率后换片/销毁。

    _setDiscLoadStage('open');
    await player.open(
      Media(
        sourceUri,
        httpHeaders: httpHeaderFields.isEmpty ? null : httpHeaderFields,
      ),
      play: openBlurayMenu,
    );
    if (!_isCurrentLoad(player, loadToken)) return; // open 后换片/销毁。
    if (openBlurayMenu) _discNavigationOpened = true;
    _setDiscLoadStage('opened');
    unawaited(_closeAacsSessionsExcept(aacsSession));
    if (!aacsSession.hasProtectedStreams &&
        hadProtectedAacsSession &&
        _nativeMpvLogFile != null &&
        _nativeMpvLogFile!.isNotEmpty) {
      await nativePlayer.setProperty('log-file', _nativeMpvLogFile!);
      if (!_isCurrentLoad(player, loadToken)) return;
      await nativePlayer.setProperty('msg-level', 'all=v');
      if (!_isCurrentLoad(player, loadToken)) return;
    }
    // 网络流从 open 起就在下：读取速度采样得在这里起，不能搭下面 125ms tick 的车
    // ——tick 要等 seek 之后才启动，正好错过首开缓冲这段最需要反馈的窗口。
    _startCacheSpeedSampling(player, loadToken);
    // 点播媒体 open 成功即报 duration，这里先取一次快照；直播流（duration 恒 0）与
    // 慢容器由下面 125ms tick 的同一 helper 继续观测。见 [mediaOpened]。
    _markMediaOpenedIfEvident(player);

    // 防盗链流（TODO-850 阶段①）：把用户填的 Referer/User-Agent 等注入
    // libmpv `http-header-fields`。仅 [httpHeaderFields] 非空时生效（普通流/本地文件
    // no-op），与上面的网络缓存调优同为”仅网络流才下发”的叠加属性，不改
    // 既有 `Media`/缓存判据（播放内核零改）。
    if (httpHeaderFields.isEmpty) {
      if (_httpHeaderFieldsApplied) {
        await clearHttpHeaderFieldsOnPlayer(player);
        _httpHeaderFieldsApplied = false;
      }
    } else {
      await applyHttpHeaderFieldsToPlayer(player, httpHeaderFields);
      _httpHeaderFieldsApplied = true;
    }
    if (!_isCurrentLoad(player, loadToken)) return; // header 注入后换片/销毁。

    // TODO-1280：YouTube 分离流的 audio-only 音轨在此 `audio-add ... select` 外挂。**必须在
    // 下面的恢复 seek + play() 之前**：libmpv 对 open 后运行中才 audio-add 的外挂音频不会自动
    // seek 到当前时间轴，故在起播/首个 seek 之前挂上，才能随起播（位置 0）或恢复 seek（跳到断点）
    // 与视频同步出声（修「初始无声、跳转后才有声」）。放在 header 注入之后——audio-only 流同走
    // googlevideo，UA 不匹配首个请求会 403（http-header-fields 已设为全局属性，audio-add 继承）。
    if (externalAudioTrackUrl != null && externalAudioTrackUrl.isNotEmpty) {
      // 与主流同一收口（BUG-2455）：外挂音轨也是 native 自己去取的 URL。
      final String audioNativeUri = nativePlaybackUri(externalAudioTrackUrl);
      // 先记再挂：mpv 的打开失败错误可能在 setAudioTrack 返回前就到。
      _externalAudioNativeUri = audioNativeUri;
      await player.setAudioTrack(AudioTrack.uri(audioNativeUri));
      if (!_isCurrentLoad(player, loadToken)) return; // 外挂音轨后换片/销毁。
    }
    final List<RemoteVideoExternalAudioTrack> optionalAudioTracks =
        <RemoteVideoExternalAudioTrack>[
          ...externalAudioTracks,
          ...await localSidecarAudio,
        ];
    if (!_isCurrentLoad(player, loadToken)) return; // 列目录后换片/销毁。
    if (optionalAudioTracks.isNotEmpty) {
      final dynamic native = player.platform;
      if (native != null) {
        final List<VideoExternalAudioAdd> adds = buildExternalAudioAddCommands(
          optionalAudioTracks,
          nativeUri: nativePlaybackUri,
        );
        for (final VideoExternalAudioAdd add in adds) {
          // media_kit 的 `command` 遇到 mpv 错误（403 / 失效）只记日志、不抛：成没成功
          // 下面统一从 `track-list` 认。这里只会因 dispose 竞态抛（AssertionError）：
          // 本程已作废就干净放弃，否则如实上抛。
          try {
            await native.command(add.command);
          } catch (_) {
            if (!_isCurrentLoad(player, loadToken)) return;
            rethrow;
          }
          if (!_isCurrentLoad(player, loadToken)) return;
        }
        final String trackList = await _getMpvProperty('track-list');
        if (!_isCurrentLoad(player, loadToken)) return;
        _applyExternalAudioResolution(
          resolveExternalAudioTracks(trackListJson: trackList, adds: adds),
        );
      }
    }
    // mpv 沿用上一个文件选过的 `aid`，media_kit 却在 open 时把选轨重置成 auto：对齐
    // 回实际在放的轨，制卡 / 音轨面板才和耳朵里的一致（见 [adoptNativeAudioSelection]）。
    if (!openBlurayMenu) {
      unawaited(
        adoptNativeAudioSelection(
          player,
          isCurrent: () => _isCurrentLoad(player, loadToken),
          selectionSeq: () => _audioSelectionSeq,
        ),
      );
    }

    // 关闭 libmpv 画面字幕渲染——字幕统一走可点击 overlay（cue 同步 + 逐字查词）。
    // mkv 内嵌字幕会被 libmpv 默认渲染成画面像素（不可点）；用户点它会穿透到视频层
    // 触发暂停而非查词。故一律关 libmpv 字幕，由 overlay 承载所有字幕（外挂 sidecar
    // 与内嵌抽取的 cue 都走 overlay）。externalSubtitlePath 已在上层解析成 cues 传入。
    if (!openBlurayMenu) await player.setSubtitleTrack(SubtitleTrack.no());
    if (!_isCurrentLoad(player, loadToken)) return; // 关字幕后换片/销毁。
    // 根除「字幕轨异步就绪后被 mpv 自动重选」竞态（TODO-080/092，BUG-190）：上面的
    // setSubtitleTrack(no()) 只在「调用那一刻」清掉选轨，但字幕轨是 open 后异步解析就绪
    // 的，mpv 默认 sub-auto=exact 会在轨就绪后自动重选内嵌字幕轨、覆盖掉 no()，再经
    // sub-visibility 渲染成画面像素字幕，与 media_kit 内置 SubtitleView 一起叠在可点
    // overlay 上 → 字幕透明随机 / 点字幕穿透落空 / 横竖屏残留黑底。注入 sub-auto=no +
    // sub-visibility=no 让 libmpv 永不自动选轨、永不画画面字幕（图形 PGS 轨例外，
    // selectEmbeddedGraphicTrack 内会按需打开 sub-visibility）。
    if (!openBlurayMenu) {
      await applySubtitleMpvPropertiesToPlayer(
        player,
        buildSubtitleSuppressionProperties(),
      );
      // 换片复用同一 player：上一段图形字幕开的 seek 预读不带到新片（BUG-3104），
      // 新片要渲染图形轨时由 [selectEmbeddedGraphicTrack] 重新打开。
      await applySubtitleMpvPropertiesToPlayer(
        player,
        buildDefaultSubtitleSeekPrerollProperties(),
      );
    }
    if (!_isCurrentLoad(player, loadToken)) return; // 字幕抑制后换片/销毁。
    _subtitleSlotResets++;
    // 文件已加载、字幕抑制已就位：给 Lua 脚本挂主字幕镜像（#2014）。必须在上面的
    // `setSubtitleTrack(no())` 之后，否则刚选中的镜像会被它取消选中。
    _luaSubtitleMirrorFileReady = true;
    _scheduleLuaSubtitleMirrorSync();

    // 应用启用的 mpv 着色器（Anime4K 等）。五平台 libmpv 后端均生效——移动端 media_kit
    // 走 vo=gpu 渲染路径，glsl-shaders 进管线（见 applyShadersToPlayer doc）；仅非 libmpv
    // 后端 no-op。
    _shaderPaths = List<String>.of(shaderPaths);
    await applyShadersToPlayer(player, _shaderPaths);
    if (!_isCurrentLoad(player, loadToken)) return; // 着色器下发后换片/销毁。

    // 恢复上次位置。主路径已由上面的 `start` 加载参数（[applyMpvStartPosition]）完成
    // ——mpv 在 loadfile 时就定位到断点，不存在「加载完再 seek」的竞态。这里只做两件
    // 收尾：① 用真实 duration 复核 near-end（open 前不可知），命中则把 mpv 拉回 0；
    // ② 非 libmpv 后端（[startArmed] 为 false）回退到既有的 open 后 seek 路径。
    //
    // 恢复期间的写入守护保留：它挡的是「seek 未落地期间用过渡期小值覆盖真实进度」，
    // 与本次修复正交。守护就是 [_seekTracker] 里那条 [SeekKind.restore] 在途记录：
    // 下面的对齐 seek 落地（或被拒）即解除（BUG-179）。
    //
    // BUG-6246：慢网络流（如 Emby / 反代 302）打开超过 [_waitUntilSeekable] 的 5 秒
    // 上限时，`player.state.duration` 仍为 0，说明 libmpv 尚未完成 loadfile 消费 `start`。
    // 此时绝不能提前 [clearMpvStartPosition]（会把 `start` 清回 none 让流打开后从 00:00
    // 起播），也不能在无文件态下发 `player.seek`（被 libmpv 拒绝后 [SeekTracker] 按
    // failed 解除 `_restoreInFlight`，几秒后 00:05 就会把真实断点覆盖）。保持 `start`
    // 与预登记的 [restoreSeek] 生效，待 `player.stream.duration` 首次报出 > 0 再收尾。
    bool restoreSettled = false;
    Future<void> settleRestore(int durationMs) async {
      if (restoreSettled || !_isCurrentLoad(player, loadToken)) return;
      restoreSettled = true;
      final int resolvedStartMs = resolveVideoStart(
        intent: startIntent,
        savedPositionMs: requestedStartMs,
        durationMs: durationMs,
        mode: resumeMode,
      );
      // `start` 是全局选项，会影响该 Player 后续每一次 loadfile（换集 / 画质切档复用同一
      // 实例）。此刻 duration > 0 说明本次定位已由 open 消费掉，立即复位，绝不让下一集
      // 继承上一集的起播秒数。
      if (startArmed) {
        await clearMpvStartPosition(player);
        _mpvStartOptionArmed = false;
        if (!_isCurrentLoad(player, loadToken)) return; // 复位后换片/销毁。
      }
      // 等待慢流打开期间用户若已手动 seek，新 seek 已顶替预登记的 [restoreSeek]，
      // 不再补发恢复 seek 把用户拉回旧断点。
      if (restoreSeek != null &&
          !identical(_seekTracker.inFlight, restoreSeek)) {
        return;
      }
      // 恢复 seek 同样是一次在途 seek（BUG-2731 后续）：目标换成按真实 duration 复核后的
      // 起点（near-end 翻转时就是 0），顶替 open 之前预登记的那条（那条没有对应命令，
      // 任何后端事件都收不了它），由后端的落地事件收场。不发新的 [latestSeekIssue]
      // ——那是「用户 / 页面发出的 seek」，重开本身已让自适应画质 reset。
      if (resolvedStartMs > 0 || startArmed) {
        // - resolvedStartMs > 0：startArmed 时 mpv 已停在断点，这次 seek 是幂等对齐；非
        //   libmpv 回退路径则靠它完成恢复。
        // - 0 且 startArmed：near-end 复核翻转（open 前按断点设了 start，真实 duration 显示
        //   已快看完），mpv 此刻停在断点，必须显式拉回 0，否则用户看到的是「从结尾几秒开始」。
        restoreSeek = _beginTrackedSeek(SeekKind.restore, resolvedStartMs);
        await _awaitSeekDispatch(
          restoreSeek,
          player.seek(Duration(milliseconds: resolvedStartMs)),
        );
        if (!_isCurrentLoad(player, loadToken)) return; // seek 后换片/销毁。
      } else {
        // 从头起播、也没设过 start：没有要等的 seek。
        if (restoreSeek case final SeekRequest active) {
          _seekTracker.abandon(active);
        }
      }
      _syncCueForPosition(resolvedStartMs, persistPosition: false);
    }

    if (preloadStartMs > 0) {
      await _waitUntilSeekable(player);
      if (!_isCurrentLoad(player, loadToken)) return; // 等待期间换片：放弃这次恢复
      final int readyDurationMs = player.state.duration.inMilliseconds;
      if (readyDurationMs > 0) {
        await settleRestore(readyDurationMs);
        if (!_isCurrentLoad(player, loadToken)) return;
      } else {
        // 慢流仍在打开：保留 `start` 与在途的 `restoreSeek` 守护，待 duration 就绪再收尾。
        _syncCueForPosition(preloadStartMs, persistPosition: false);
        _deferredRestoreSub = player.stream.duration.listen((
          Duration duration,
        ) {
          if (!_isCurrentLoad(player, loadToken)) return;
          if (duration <= Duration.zero) return;
          final StreamSubscription<Duration>? sub = _deferredRestoreSub;
          _deferredRestoreSub = null;
          unawaited(sub?.cancel());
          unawaited(
            settleRestore(duration.inMilliseconds).catchError((
              Object error,
              StackTrace stack,
            ) {
              if (_isCurrentLoad(player, loadToken)) {
                ErrorLogService.instance.log(
                  'VideoPlayerController.deferredRestore',
                  error,
                  stack,
                );
              }
            }),
          );
        });
        // 广播流不重放订阅前刚到的值：订阅后再复核一次快照，杜绝微窗口丢信号。
        final int lateDurationMs = player.state.duration.inMilliseconds;
        if (lateDurationMs > 0) {
          final StreamSubscription<Duration>? sub = _deferredRestoreSub;
          _deferredRestoreSub = null;
          await sub?.cancel();
          await settleRestore(lateDurationMs);
          if (!_isCurrentLoad(player, loadToken)) return;
        }
      }
    } else {
      // 从头起播、也没设过 start：没有要等的 seek。
      if (restoreSeek case final SeekRequest active) {
        _seekTracker.abandon(active);
      }
      _syncCueForPosition(0, persistPosition: false);
    }

    _attachPlaybackStreams(player, loadToken);

    // 自动播放：进页面/换集后直接开播（用户偏好）。放在恢复 seek **之后**（否则
    // 先从 0 起播再跳到恢复位置，产生可见闪跳），且放在订阅播放态之后（让
    // stream.playing 监听捕获到起播事件、即时刷新 UI）。换片守卫用 [_isCurrentLoad]
    // 双判据：换集复用同一 player 实例时单判 `_player == player` 仍成立，会向已被新
    // load 接管的 player 误发 play()；loadToken 才能区分本次 load 是否仍当前（BUG-344）。
    if (autoPlay && _isCurrentLoad(player, loadToken)) {
      await player.play();
    }
    await _afterLoadPlaybackStarted(
      player: player,
      loadToken: loadToken,
      bookUid: bookUid,
      cues: cues,
      openBlurayMenu: openBlurayMenu,
      renderGraphicStreamIndex: renderGraphicStreamIndex,
      subtitleExplicitlyOff: subtitleExplicitlyOff,
      preserveSubtitlesForSameMedia: preserveSubtitlesForSameMedia,
      restore: subtitleRestore?.primary,
      externalSubtitlePath: externalSubtitlePath,
      onEmbeddedSubtitleAutoLoad: onEmbeddedSubtitleAutoLoad,
      preferredSubtitleLanguages: preferredSubtitleLanguages,
      subtitleLanguageTag: subtitleLanguageTag,
    );
  }

  /// [load] 与 [loadWeb] 共用的播放态订阅：播放态 / 播完 / 宽高 / 色彩参数 / 缓冲 /
  /// 位置推送，以及 125 ms 的 cue 同步节拍。只读 `player.stream` / `player.state`，
  /// 与后端是 libmpv 还是网页站点无关。
  void _attachPlaybackStreams(Player player, int loadToken) {
    // 订阅播放态翻转（包括播完自动暂停、焦点丢失），即时刷新 UI 图标。
    _playingSub = player.stream.playing.listen(_onPlayingChanged);
    _completedSub = player.stream.completed.listen(_handleCompletedChanged);

    // 订阅视频原始分辨率变化：解码出分辨率后让 overlay 重新做 \pos letterbox 映射。
    _widthSub = player.stream.width.listen((_) {
      notifyListeners();
    });
    _heightSub = player.stream.height.listen((_) {
      notifyListeners();
    });
    // HDR 输出：片源色彩参数到位后重判要不要输出 HDR（换集复用同一 Player 时只挂一次）。
    // media_kit 的流是广播流：`video-params` 若在订阅前已到达就丢了，故订阅后立刻拿
    // 当前快照补判一次（快照为空时 [_onVideoParams] 自己会忽略）。
    _videoParamsSub ??= player.stream.videoParams.listen(_onVideoParams);
    _onVideoParams(player.state.videoParams);

    // TODO-1297：缓冲态翻转即 notifyListeners，让页面首开就绪判据
    // [isReadyForFirstPaint]（首帧已出画且缓冲结束）能在缓冲结束时被重新评估。
    // 缓冲结束不一定伴随宽高/播放态变化，故必须独立驱动一次通知（否则页级加载层
    // 只能靠兜底定时器让位，用户在缓冲结束后仍多看一段 media_kit 缓冲圈）。
    _bufferingReadySub = player.stream.buffering.listen((_) {
      notifyListeners();
    });
    _bufferingIndicatorSub = player.stream.buffering.listen(
      (_) => _syncBufferingIndicator(player),
    );
    _playingIndicatorSub = player.stream.playing.listen(
      (_) => _syncBufferingIndicator(player),
    );
    _syncBufferingIndicator(player);
    // 位置推送源（positionMsListenable）：跟 libmpv time-pos 事件，不另起定时器。
    _positionSub = player.stream.position.listen((_) {
      if (!_isCurrentLoad(player, loadToken)) return;
      _publishPosition();
      // 渲染活动集跟着时钟走，不等 125ms tick（BUG-4352）。
      _syncRenderActivityToClock();
    });
    _publishPosition();

    // 125ms 周期读位置，驱动 cue 同步（对齐有声书 createPositionStream 的节奏）。
    _tick = Timer.periodic(const Duration(milliseconds: 125), (_) {
      final Player? p = _player;
      if (p == null) return;
      if (!_isCurrentLoad(p, loadToken)) return;
      if (isBlurayNavigationSession) {
        unawaited(_sampleDiscMenu(p, loadToken));
        return;
      }
      // 媒体是否真的活着，只有持续观测能回答（直播流要等 position 推进，慢容器要
      // 等 duration 解析）。放在读位置之前，让本拍的位置写入已能看到正确的判据。
      _markMediaOpenedIfEvident(p);
      updateCueForPosition(p.state.position.inMilliseconds);
      // TODO-1119：同一 tick 里顺带做黑闪采样（内部自节流到 >=1s、仅 Windows 挂了
      // 回调时才真正读属性），不新起定时器。
      // 网页后端没有 mpv 属性可读（黑闪采样读的是 libmpv 的帧统计）。
      if (!_webBackend) _maybeSampleBlackFlicker(p, loadToken);
    });
  }

  /// [load] 起播之后的收尾：图形 / 内嵌字幕恢复、章节、碟片阶段（都是 libmpv 专属）。
  Future<void> _afterLoadPlaybackStarted({
    required Player player,
    required int loadToken,
    required String bookUid,
    required List<AudioCue> cues,
    required bool openBlurayMenu,
    required int? renderGraphicStreamIndex,
    required bool subtitleExplicitlyOff,
    required bool preserveSubtitlesForSameMedia,
    required SubtitleRestoreTicket? restore,
    required String? externalSubtitlePath,
    required void Function(DefaultEmbeddedSubtitleLoadResult result)?
    onEmbeddedSubtitleAutoLoad,
    required List<String> preferredSubtitleLanguages,
    required String subtitleLanguageTag,
  }) async {
    // 自动恢复的身份：这次载入的恢复票；载入时没带票的只能按「没换过源」判。
    final SubtitleTrackPick autoPick = restore == null
        ? SubtitleTrackPick.background(stillSelected: () => true)
        : SubtitleTrackPick.ticketed(restore);
    // 恢复「图形内封字幕」选择（BUG-122）：上次选的是 PGS 等位图轨，没有文本 cue，
    // 交给 libmpv 当画面字幕渲染。不阻塞首帧（轨列表 open 后才就绪，方法内等待）。
    // 与下面的「抽文本 cue 自动加载」互斥——图形轨没有可抽的文本。
    if (openBlurayMenu) {
      await _sampleDiscMenu(player, loadToken);
    } else if (renderGraphicStreamIndex != null) {
      unawaited(
        selectEmbeddedGraphicTrack(renderGraphicStreamIndex, pick: autoPick),
      );
    } else if (!subtitleExplicitlyOff &&
        (restore?.isCurrent ?? true) &&
        !preserveSubtitlesForSameMedia &&
        (externalSubtitlePath == null || externalSubtitlePath.isEmpty) &&
        cues.isEmpty) {
      // 无外挂字幕且无 cue 时，桌面端后台抽内嵌文本字幕轨成可点击 cue（不阻塞首帧）。
      // TODO-818：用户显式关闭字幕（subtitleExplicitlyOff）时不触发此自动抽取，否则
      // 关了字幕重启又被内嵌轨自动选上。同一集换流（preserveSubtitlesForSameMedia）沿用
      // 已有字幕，同样不自动抽。
      unawaited(
        _loadEmbeddedSubtitleIfNeeded(
          player: player,
          loadToken: loadToken,
          bookUid: bookUid,
          pick: autoPick,
          onResult: onEmbeddedSubtitleAutoLoad,
          preferredLanguages: preferredSubtitleLanguages,
          languageTag: subtitleLanguageTag,
        ),
      );
    }

    // 内封章节（TODO-424 / TODO-521）：等 duration 首次就绪后再读 libmpv
    // `chapter-list`。open() 返回时媒体头/章节元数据可能尚未解析完；duration > 0
    // 是真实 ready 信号。换集复用同一 player 时用 loadToken 丢弃旧媒体迟到结果。
    _refreshChaptersWhenDurationReady(player, loadToken);
    _setDiscLoadStage('ready');
  }

  bool _isCurrentLoad(Player player, int loadToken) =>
      _player == player && _loadToken == loadToken;

  /// 上一个控制器 [dispose] 时 fire-and-forget 的原生释放（进程级，同一时刻至多
  /// 一个视频页在拆）。
  ///
  /// BUG-2441 的触发侧：`dispose()` 是同步签名，只能 `unawaited(player.dispose())`
  /// 就返回；用户退出播放页再进同一集时，新页的 `Player()` / `VideoController()` 与
  /// 上一个 Player 的原生拆除（libmpv `mpv_terminate_destroy`、VideoOutput 纹理、
  /// Windows 的共享 D3D/EGL 设备）在原生侧并发——vendored media_kit 的 VideoOutput
  /// 析构持锁等一个可能永不满足的 promise、controller 表按 mpv 句柄地址索引、EGL
  /// display 拆了重建，三处进程级共享状态哪一处踩到都是「第二次打开黑屏 00:00」。
  /// 用户报的「Emby 有时候无法重新播放」就是这个形状。
  ///
  /// 收口：新 Player 建立前先等上一份释放落定（[awaitPendingNativeDisposal]），让
  /// 拆与建串行。等待有界：原生侧真卡死时不能把新页也一起卡死，超时只记日志继续。
  static Future<void>? _pendingNativeDisposal;

  /// [awaitPendingNativeDisposal] 的上限。正常释放几十毫秒；超过它说明原生侧已经
  /// 出问题，继续等也不会好，记日志后照常建新 Player。
  static const Duration kNativeDisposalWait = Duration(seconds: 5);

  @visibleForTesting
  static Future<void>? get pendingNativeDisposalForTesting =>
      _pendingNativeDisposal;

  @visibleForTesting
  static set pendingNativeDisposalForTesting(Future<void>? value) =>
      _pendingNativeDisposal = value;

  /// 等上一个 Player 的原生释放落定（有界）；无在途释放立即返回。
  static Future<void> awaitPendingNativeDisposal() async {
    final Future<void>? pending = _pendingNativeDisposal;
    if (pending == null) return;
    bool timedOut = false;
    await pending.timeout(
      kNativeDisposalWait,
      onTimeout: () {
        timedOut = true;
      },
    );
    if (identical(_pendingNativeDisposal, pending)) {
      _pendingNativeDisposal = null;
    }
    if (timedOut) {
      debugPrint(
        '[video-load] previous native player dispose did not settle within '
        '${kNativeDisposalWait.inSeconds}s; creating the next player anyway',
      );
    }
  }

  /// TODO-1119 / 2026-09-22：libmpv 属性周期采样入口（每 125ms tick 调一次，内部
  /// 自节流到 >=1s）。两个消费者**共用同一次读取**，避免各起一套定时器把 FFI 往返
  /// 放大一倍：
  ///
  ///  * 黑闪判据（[onSuspectedBlackFlicker]，页面只在 Windows 挂，触发一次即止）；
  ///  * 诊断时间轴（[VideoDiagLog] 开着时，每秒一行 mpv `stats.lua` 风格的快照）。
  ///
  /// 两者都不需要时一个属性都不读——诊断关闭的默认路径与本次改动前完全等价。
  void _maybeSampleBlackFlicker(Player player, int loadToken) {
    final bool wantFlicker =
        onSuspectedBlackFlicker != null && !_blackFlickerDetector.hasFired;
    // 按采样能产出的**最高**级别（劣化窗口的 warn）判是否采样：每秒快照行是 v、参数
    // 变化行是 info、劣化行是 warn，各自再由 [videoDiag] 按过滤串取舍。若按 v 判，过滤串
    // 把 `mpv/stats` 压到 info / warn 时整轮采样被跳过，连劣化告警也一起丢了。
    final bool wantDiag = videoDiagEnabledFor(
      VideoDiagCategory.mpvStats,
      VideoDiagLevel.warn,
    );
    if (!wantFlicker && !wantDiag) return;
    if (_flickerSampleInFlight) return;
    final DateTime now = DateTime.now();
    final DateTime? last = _lastFlickerSampleAt;
    if (last != null && now.difference(last).inMilliseconds < 1000) return;
    final int windowMs = last == null
        ? 1000
        : now.difference(last).inMilliseconds;
    _lastFlickerSampleAt = now;
    _flickerSampleInFlight = true;
    unawaited(
      _sampleBlackFlicker(
        player,
        loadToken,
        windowMs,
        wantFlicker: wantFlicker,
        wantDiag: wantDiag,
      ),
    );
  }

  /// TODO-1119：读一轮 libmpv 属性喂判据 / 喂诊断时间轴。经 `player.platform`
  /// （NativePlayer）的 `getProperty`——仅 libmpv 后端有效，属性读取**独立于
  /// msg-level 日志级别**（故 TODO-1232 诊断探针 log 级别卡 error 不影响本采样）。
  /// 每个 await 后用 [_isCurrentLoad] 双判据重校验，过期立即放弃（防向已释放
  /// NativePlayer 读属性 = 原生 UAF，与本文件其它异步 mpv 路径一致）。任何属性不可读
  /// 时**按缺失处理**（诊断行里写 `-`），绝不抛、不影响播放；黑闪判据那两个计数器读
  /// 不到才退化按 0——「读不到」与「真是 0」在排查丢帧时是相反的结论，只有旧判据的
  /// 容错语义保持原样。
  Future<void> _sampleBlackFlicker(
    Player player,
    int loadToken,
    int windowMs, {
    required bool wantFlicker,
    required bool wantDiag,
  }) async {
    try {
      final dynamic native = player.platform;
      if (native == null) return; // 非 libmpv 后端：无属性可读。
      // hwdec 前置条件只约束**黑闪判据**：黑闪与 GPU 硬解/共享纹理路径相关，软解路径
      // 不判。诊断采样不受它限制——软解跑不动同样是卡顿，而且「当前是软解」本身就是要
      // 落进日志的结论。只查一次并缓存；查不到时 fail-open（视为活跃，仍受 Windows-gate
      // + 可关闭提示兜底）。
      if (wantFlicker && _flickerHwdecActive == null) {
        try {
          final String hwdec = (await native.getPropertyAsync(
            'hwdec-current',
          )).toString();
          if (!_isCurrentLoad(player, loadToken)) return;
          final String v = hwdec.trim().toLowerCase();
          _flickerHwdecActive = v.isNotEmpty && v != 'no' && v != 'null';
        } catch (_) {
          _flickerHwdecActive = true; // 读不到 hwdec 也允许检测。
        }
      }
      final bool flickerAllowed = wantFlicker && _flickerHwdecActive != false;
      if (!flickerAllowed && !wantDiag) return; // 软解 + 未开诊断：无事可做。

      // 诊断开着时读全量快照，否则只读判据要的两个计数器——别让诊断的啰嗦程度渗进
      // 默认路径。
      final List<String> wanted = wantDiag
          ? VideoMpvStatsSnapshot.properties
          : const <String>['vo-delayed-frame-count', 'frame-drop-count'];
      // BUG-3507：一次全部发出、经 `getPropertyAsync` 等回包。同步 `getProperty`
      // 在 UI 线程上排 mpv 内核锁，内核一忙一轮 17 个属性就把事件循环堵 0.4–0.6 s，
      // 视频纹理新帧排不上合成 = 画面冻住（音频在 mpv 自己的线程上照常）。
      final List<Object?> values = await Future.wait<Object?>(
        wanted.map((String name) => _readMpvPropertyAsync(native, name)),
      );
      if (!_isCurrentLoad(player, loadToken)) return;
      final Map<String, Object?> raw = <String, Object?>{};
      for (int i = 0; i < wanted.length; i++) {
        final Object? value = values[i];
        if (value != null) raw[wanted[i]] = value;
      }
      final VideoMpvStatsSnapshot snapshot =
          VideoMpvStatsSnapshot.fromProperties(raw);

      if (wantDiag) {
        // 静态部分（vo / hwdec / 分辨率 / 像素格式 / 容器帧率）只在变化时打一行：它
        // 一变就意味着解码链重新协商过，本身是事件；每秒重复只会淹没日志。
        if (snapshot.staticDiffersFrom(_lastDiagStats)) {
          videoDiag(
            VideoDiagCategory.mpvStats,
            VideoDiagLevel.info,
            'params ${snapshot.describeStatic()}',
          );
        }
        final bool degraded = snapshot.isDegradedSince(
          _lastDiagStats,
          windowMs,
        );
        videoDiag(
          VideoDiagCategory.mpvStats,
          degraded ? VideoDiagLevel.warn : VideoDiagLevel.v,
          'playing=$isPlaying window=${windowMs}ms '
          '${snapshot.describeSince(_lastDiagStats, windowMs)}',
        );
        _lastDiagStats = snapshot;
        await _logPresentStats(player, loadToken, windowMs);
      }

      if (!flickerAllowed) return;
      final bool fired = _blackFlickerDetector.addSample(
        VideoFlickerSample(
          cumulativeLateFrames:
              (snapshot.voDelayedFrames ?? 0) + (snapshot.voDroppedFrames ?? 0),
          windowMs: windowMs,
          playing: isPlaying,
        ),
      );
      if (fired) {
        videoDiag(
          VideoDiagCategory.video,
          VideoDiagLevel.warn,
          'suspected black flicker: sustained late frames over '
          '${_blackFlickerDetector.sustainedBadWindows} windows',
        );
        onSuspectedBlackFlicker?.call();
      }
    } finally {
      _flickerSampleInFlight = false;
    }
  }

  /// BUG-5200：mpv 的 `frame-drop-count` / `vo-delayed-frame-count` 只看得到 mpv
  /// 自己有没有按时出帧；出了帧、Flutter 却没取走（被下一帧覆盖）的丢帧 mpv 不知道。
  /// Windows 原生纹理层计了这笔账（出帧 / 被 raster 取走 / 被覆盖 / 出帧到取走的延迟），
  /// 诊断开着时每秒和 mpv 快照一起打一行 `present`，取不到（别的平台 / 输出忙）不打。
  Future<void> _logPresentStats(
    Player player,
    int loadToken,
    int windowMs,
  ) async {
    final Map<String, int>? stats = await _videoController?.notifier.value
        ?.frameStats();
    if (stats == null || !_isCurrentLoad(player, loadToken)) return;
    final VideoPresentStats now = VideoPresentStats.fromMap(stats);
    final VideoPresentStats? previous = _lastPresentStats;
    _lastPresentStats = now;
    if (previous == null) return;
    final VideoPresentStats delta = now.since(previous);
    videoDiag(
      VideoDiagCategory.mpvStats,
      delta.lost > 0 && isPlaying ? VideoDiagLevel.warn : VideoDiagLevel.v,
      'present window=${windowMs}ms ${delta.describe()}',
    );
  }

  void _clearChaptersForNewLoad() {
    if (_chapters.isEmpty) return;
    _chapters = const <VideoChapter>[];
    notifyListeners();
  }

  void _refreshChaptersWhenDurationReady(Player player, int loadToken) {
    if (!_isCurrentLoad(player, loadToken)) return;
    final Duration currentDuration = player.state.duration;
    if (currentDuration > Duration.zero) {
      notifyListeners();
      unawaited(_refreshChaptersForLoad(player, loadToken));
      unawaited(_refreshPlayableEndForLoad(player, loadToken));
      return;
    }
    _durationReadySub = player.stream.duration.listen((Duration duration) {
      if (!_isCurrentLoad(player, loadToken)) return;
      notifyListeners();
      if (duration <= Duration.zero) return;
      final StreamSubscription<Duration>? sub = _durationReadySub;
      _durationReadySub = null;
      unawaited(sub?.cancel());
      unawaited(_refreshChaptersForLoad(player, loadToken));
      unawaited(_refreshPlayableEndForLoad(player, loadToken));
    });
  }

  void _handleCompletedChanged(bool completed) {
    if (!completed) return;
    _logEndOfFile();
    // 终点落在片尾之后（或贴着片尾、位置回调没来得及越过）时，媒体播完就是这段播完。
    _endPlayRange(RangePlaybackEnd.reachedEnd);
    // 试听借着播放头放到了片尾：看到哪没有变，不是看完——不报完成（停止上报 / 自动连播），
    // 也不占用这一程唯一的完成名额，归位后真的看完时照常触发。
    if (isRangePreviewing) return;
    if (isBlurayNavigationSession) return;
    if (_completedFiredForLoad) return;
    _completedFiredForLoad = true;
    _onCompleted?.call();
  }

  void _setSubtitleCuesLoading(bool loading) {
    if (_subtitleCuesLoading == loading) return;
    _subtitleCuesLoading = loading;
    notifyListeners();
  }

  /// 桌面端后台自动抽**第一条可转文本的**内嵌字幕轨 → cue → [setCues]，触发
  /// 可点击 overlay。
  ///
  /// 仅当无外挂字幕且当前无 cue 时由 [load] 末尾触发（调用方已门控）。移动端跳过
  /// （ffmpeg 不可用），无可用文本轨 / 失败静默返回，保留 libmpv 画面渲染兜底。
  ///
  /// **复用字幕菜单同一套 codec 感知逻辑**（[listAllSubtitleSources] +
  /// [loadCuesForSource]），不再硬编码 `.ass` / [AssParser] / streamIndex 0——
  /// 否则同一个 mp4（`mov_text`）菜单能出字幕、自动加载却静默失败（BUG-071 同源
  /// 不一致）。优先选能转文本 cue 的内嵌轨（跳过 pgs 等图形轨），都不行则不自动
  /// 加载。挑哪一条：[preferredLanguages] > 本视频目标语言 [languageTag] > 音轨语言 >
  /// 第一条文本轨（见 `loadDefaultTextEmbeddedSubtitleCues`）。
  ///
  /// 抽字幕较慢（ffmpeg 跑几秒），故 [load] 用 `unawaited` 后台触发不阻塞播放；
  /// 抽完才 [setCues]，overlay 此时才出现。期间若发生重新 [load]（player /
  /// [loadToken] 变化）则丢弃旧结果，避免把上一段视频的字幕错挂到新视频。
  ///
  /// **首开瞬态争用重试（TODO-572）**：首次打开大容器（冷页缓存）时，本枚举
  /// （`ffmpeg -i`）与 [prewarmEmbeddedSubtitleCache] 的整轨抽取（`ffmpeg -map`）
  /// 及 libmpv 正在 demux 播放三方争用磁盘 IO，[probeEmbeddedSubtitleTracks] 可能
  /// 超时返回 0 轨 → `enumerationTimeout`，整条链路当「无内封字幕」处理，用户必须
  /// 退出重开（此时缓存命中 / 争用消退）才出字幕。BUG-303 仅放宽超时窗口未消除
  /// 时序，故此处对**瞬态失败**（枚举超时 / 失败——即「本该有字幕但这次没拿到」）
  /// 等 libmpv 字幕轨真实就绪信号（说明容器字幕区已 demux 进页缓存、三方争用已消退）
  /// 后**重试一次**，与 BUG-313 章节首载「等就绪信号重读」同构。终态（无内封轨 /
  /// 无文本轨 / 文件缺失 / 已加载）不重试；选中轨抽取 / 解析失败（`emptyCues`）也不
  /// 重试——整轨抽取按进度判活，失败已是真失败，重跑只会把整个容器再读一遍（BUG-4838）。
  /// 抽取带 [_embeddedTextExtractCancel]，换片 / 销毁时撤销。
  Future<void> _loadEmbeddedSubtitleIfNeeded({
    required Player player,
    required int loadToken,
    required String bookUid,
    required SubtitleTrackPick pick,
    void Function(DefaultEmbeddedSubtitleLoadResult result)? onResult,
    List<String> preferredLanguages = const <String>[],
    String languageTag = '',
  }) async {
    // 桌面走系统 ffmpeg、移动端走捆绑 ffmpeg-kit（见 resolveFfmpegBackend），两端都能
    // 抽内封字幕，故不再按平台门控（早先「移动端无 ffmpeg」的限制已随捆绑解除）。
    // 真无 ffmpeg 时 listAllSubtitleSources 返回空、优雅降级，不会出错。
    final String? videoPath = _videoPath;
    if (videoPath == null) return;

    _setSubtitleCuesLoading(true);
    // 挑中的轨要整轨抽取时先借播放器解码它即时出字（[beginEmbeddedTextBridge]），
    // 抽完再换成完整列表；抽取失败 / 被取消时播放器解码的字幕继续用。
    Future<Object?>? bridge;
    // 抽取期间用户自己选了别的字幕 / 关了字幕，这次自动加载的结果就作废。桥装上时是桥那次
    // 占的槽，完整列表只补在它上面（[completeEmbeddedTextBridge] 自己核对桥还在不在）。
    final _SlotPick turn = _SlotPick(this, _primarySlot, pick);
    try {
      // 首开瞬态争用重试（TODO-572）：协调器先枚举加载一次，瞬态失败（枚举超时 /
      // 失败）时等 libmpv 字幕轨真实就绪后重试一次。换片（含复用同一
      // player）期间用 player identity + loadToken 双判据丢弃旧结果。
      final DefaultEmbeddedSubtitleLoadResult result =
          await embeddedSubtitleAutoLoader(
            videoPath: videoPath,
            bookUid: bookUid,
            waitForReady: () => _waitUntilSubtitleTracksReady(player),
            isStillCurrent: () => _isCurrentLoad(player, loadToken),
            langCode: languageTag,
            preferredLanguages: preferredLanguages,
            cancel: _embeddedTextExtractCancel?.future,
            onExtractionStarted: (SubtitleSource chosen) {
              if (!_isCurrentLoad(player, loadToken)) return;
              final int? streamIndex = chosen.streamIndex;
              if (bridge != null || streamIndex == null) return;
              if (turn.superseded) return;
              bridge = beginEmbeddedTextBridge(streamIndex, pick: pick).then((
                Object? token,
              ) {
                if (token != null && isEmbeddedTextBridgeLive(token)) {
                  onEmbeddedSubtitleAutoLoadLive?.call(chosen);
                }
                return token;
              });
              onEmbeddedSubtitleAutoLoadPending?.call(chosen);
            },
          );
      final Object? bridgeToken = await bridge;
      if (!_isCurrentLoad(player, loadToken)) return;
      if (bridgeToken == null
          ? turn.superseded
          : !isEmbeddedTextBridgeLive(bridgeToken)) {
        debugPrint('[video-embedded-sub] auto load superseded by user choice');
        return;
      }

      switch (result.status) {
        case DefaultEmbeddedSubtitleLoadStatus.loaded:
          debugPrint(
            '[video-embedded-sub] extracted ${result.cues.length} cues',
          );
          if (bridgeToken != null) {
            completeEmbeddedTextBridge(bridgeToken, result.cues);
          } else {
            setCues(result.cues);
            turn.claim();
          }
          onResult?.call(result);
          return;
        case DefaultEmbeddedSubtitleLoadStatus.noEmbeddedTracks:
          debugPrint('[video-embedded-sub] no embedded subtitle track');
          onResult?.call(result);
          return;
        case DefaultEmbeddedSubtitleLoadStatus.noTextTrack:
          debugPrint('[video-embedded-sub] no text-capable embedded track');
          onResult?.call(result);
          return;
        case DefaultEmbeddedSubtitleLoadStatus.emptyCues:
          // 按真实原因写（BUG-4838）：抽取卡住 / 抽取失败 / 读不出 / 解析不出各不相同，
          // 旧日志一律写「解析出 0 条 cue」，把读盘卡住误导成字幕轨本身是空的。
          debugPrint(
            '[video-embedded-sub] embedded track load failed: '
            '${result.cueFailure?.name ?? 'unknown'}',
          );
          onResult?.call(result);
          return;
        case DefaultEmbeddedSubtitleLoadStatus.enumerationTimeout:
        case DefaultEmbeddedSubtitleLoadStatus.enumerationFailed:
        case DefaultEmbeddedSubtitleLoadStatus.missingFile:
          debugPrint(
            '[video-embedded-sub] default load skipped: ${result.status}',
          );
          onResult?.call(result);
          return;
      }
    } finally {
      if (_isCurrentLoad(player, loadToken)) {
        _setSubtitleCuesLoading(false);
      }
    }
  }

  /// 用网页站点当播放后端开一集：原生播放器页与控制条照常工作，画面由垫在 Flutter
  /// 下面的 WebView2 自己画（[platform] 是外部渲染的，VideoController 不建纹理）。
  /// 不做任何 mpv 设置；[cues] 来自站点字幕 bridge（之后可经 [setCues] 更新）。
  @startsPlayback
  Future<void> loadWeb({
    required WebVideoPlatformPlayer platform,
    required String bookUid,
    required String pageUrl,
    List<AudioCue> cues = const <AudioCue>[],
    double initialSpeed = 1.0,
    double initialVolume = 100.0,
  }) async {
    assert(_player == null, 'loadWeb opens a fresh controller only');
    final int loadToken = ++_loadToken;
    _webBackend = true;
    _bookUid = bookUid;
    _videoPath = null;
    _sourceIsNetwork = true;
    _mediaOpened = false;
    _lastSpeed = initialSpeed;
    _lastVolume = initialVolume;
    final Player player = Player(platformPlayer: platform);
    _player = player;
    _bindSeekEvents(player);
    // 没有 libmpv：hwdec 无意义，但照常显式传 configuration（BUG-1545 守卫的口径）。
    _videoController = VideoController(
      player,
      configuration: const VideoControllerConfiguration(),
    );
    setCues(cues);
    final Future<void> opened = player.open(Media(pageUrl));
    await opened;
    if (!_isCurrentLoad(player, loadToken)) return;
    _attachPlaybackStreams(player, loadToken);
    notifyListeners();
  }

  /// 网页档的章节（站点给的片头 / 片尾标记，如 Netflix metadata）：替换整张章节表并通知。
  /// 空表 = 这一集没有章节。
  void setWebChapters(List<VideoChapter> chapters) {
    assert(_webBackend, 'setWebChapters is for the web backend only');
    if (listEquals(_chapters, chapters)) return;
    _chapters = List<VideoChapter>.unmodifiable(chapters);
    notifyListeners();
  }

  /// 网页档换书身份（站内换集 / 站点入口播起某一集）：之后的进度写回落到 [bookUid]；null =
  /// 暂不写（站点入口还没有书、站内刚换了视频还没认出是哪一集）。
  void rebindWebBook(String? bookUid) {
    assert(_webBackend, 'rebindWebBook is for the web backend only');
    _bookUid = bookUid;
  }

  /// 测试用：走 [load] 起播之后恢复字幕的同一条路（记住的图形轨 / 自动挑内封文本轨），
  /// 不走 libmpv 打开流程。先经 [debugAttachPlayerForTesting] 装好播放器。
  @visibleForTesting
  Future<void> debugRestoreSubtitleAfterLoadForTesting({
    required SubtitleRestoreTicket restore,
    int? renderGraphicStreamIndex,
    void Function(DefaultEmbeddedSubtitleLoadResult result)? onAutoLoad,
  }) => _afterLoadPlaybackStarted(
    player: _player!,
    loadToken: _loadToken,
    bookUid: '',
    cues: const <AudioCue>[],
    openBlurayMenu: false,
    renderGraphicStreamIndex: renderGraphicStreamIndex,
    subtitleExplicitlyOff: false,
    preserveSubtitlesForSameMedia: false,
    restore: restore,
    externalSubtitlePath: null,
    onEmbeddedSubtitleAutoLoad: onAutoLoad,
    preferredSubtitleLanguages: const <String>[],
    subtitleLanguageTag: '',
  );

  /// cue 同步核心：照搬有声书 `_updateCurrentCue` 语义。
  ///
  /// 1. 先 [_maybeSavePosition]（位置持久化不受 cue gap guard 影响）。
  /// 2. 空 cues 直接返回。
  /// 3. `effectiveMs = posMs - delayMs`，下界 clamp 到 0。
  /// 4. [JsonAlignmentParser.findCueIndex] 二分定位；返回 -1（gap / 早于首句）
  ///    时**清空**当前字幕（视频字幕在时间窗结束后应消失，BUG-074），仅在确有
  ///    字幕需清时 [notifyListeners]。
  /// 5. 命中下标与 [_currentCueIndex] 相同时不重复 [notifyListeners]。
  /// 6. 否则更新当前 cue 并通知。
  void updateCueForPosition(int posMs) {
    // 普通 seek 在途：把 tick 读到的滞后旧 position 调和成跳转目标位置（见
    // [_seekTracker] / [SeekTracker.reconcile]），避免旧字幕被反复确认。
    // 汇点：调和出的最佳已知位置交给播放区间终点、A-B 回绕、字幕活动集与进度落库。
    final int reconciledMs = _seekTracker
        .reconcile(LivePositionMs(posMs))
        .sinkMs;
    _maybeStopAtPlayRangeEnd(reconciledMs);
    if (_maybeWrapAbLoop(reconciledMs)) return;
    _syncCueForPosition(reconciledMs, persistPosition: true);
  }

  /// [playRangeMs] 的终点判定：播到 [_oneShotHoldUntilMs] 就暂停并消耗。只在确实在播时
  /// 触发（用户已手动暂停就不再补一次暂停）。
  void _maybeStopAtPlayRangeEnd(int positionMs) {
    final int? untilMs = _oneShotHoldUntilMs;
    if (untilMs == null || positionMs < untilMs) return;
    if (!_isPlayingForSubtitleEnd()) return;
    _endPlayRange(RangePlaybackEnd.reachedEnd);
    unawaited(_runSubtitleEndHold(_subtitleEndHoldPauseOverride ?? pause));
  }

  /// [playRangeMs] 的唯一收尾点：作废终点，并以 [reason] 完成交给调用方的句柄。
  void _endPlayRange(RangePlaybackEnd reason) {
    _playRangeGeneration++;
    _oneShotHoldUntilMs = null;
    final RangePlayback? playback = _playRange;
    _playRange = null;
    playback?.finish(reason);
  }

  /// 副字幕对白 / 主副 `\p` 绘图三条**纯渲染**流的活动集按 [posMs]（原始轴）重算；
  /// [effectiveMs] 是主轨调轴后的位置。有变化返回 true（调用方负责通知）。只改活动集、
  /// 无副作用（不存进度、不动 seek 在途状态），125ms tick 与逐次位置更新共用。
  bool _syncAuxRenderActivity(int posMs, int effectiveMs) {
    // TODO-1312：副字幕活动集（与主字幕独立求；空副字幕恒空集）。TODO-2837：副字幕
    // 用**自己的生效调轴**（[effectiveSecondaryDelayMs]，未单独设置时 == _delayMs，
    // 等价旧「同一 effective 位置」行为）求活动集——主副字幕轴不同源时各调各的。
    // 无论主字幕有无都要更新（副字幕可在无主字幕时单独显示），故放在主 cues 空判之前。
    final List<int> nextSecondary = _secondaryCues.isEmpty
        ? const <int>[]
        : JsonAlignmentParser.findActiveCueIndices(
            cues: _secondaryCues,
            positionMs: effectiveSubtitlePositionMs(
              posMs,
              effectiveSecondaryDelayMs,
            ),
            // 渲染集半开区间：相邻对白边界不产生「幻影重叠」→ 堆叠不弹跳（见
            // [JsonAlignmentParser.findActiveCueIndices] 的 endInclusive 说明）。
            endInclusive: false,
          );
    bool changed = !_intListEquals(nextSecondary, _activeSecondaryCueIndices);
    if (changed) _activeSecondaryCueIndices = nextSecondary;

    // `\p` 绘图流活动集（主 / 副各按自己的轴）：只喂 overlay，不参与代表 cue 选择。
    final List<int> nextDrawing = _drawingCues.isEmpty
        ? const <int>[]
        : JsonAlignmentParser.findActiveCueIndices(
            cues: _drawingCues,
            positionMs: effectiveMs,
            endInclusive: false,
          );
    if (!_intListEquals(nextDrawing, _activeDrawingIndices)) {
      _activeDrawingIndices = nextDrawing;
      changed = true;
    }
    final List<int> nextSecondaryDrawing = _secondaryDrawingCues.isEmpty
        ? const <int>[]
        : JsonAlignmentParser.findActiveCueIndices(
            cues: _secondaryDrawingCues,
            positionMs: effectiveSubtitlePositionMs(
              posMs,
              effectiveSecondaryDelayMs,
            ),
            endInclusive: false,
          );
    if (!_intListEquals(nextSecondaryDrawing, _activeSecondaryDrawingIndices)) {
      _activeSecondaryDrawingIndices = nextSecondaryDrawing;
      changed = true;
    }
    return changed;
  }

  /// 渲染活动集跟**播放时钟的每次位置更新**走（BUG-4352「字幕刷新率」）。
  ///
  /// 活动集原先只由 125ms tick 重算，而 overlay 的 `\fad` / `\move` / `\t` / `\k`
  /// 动画逐帧读时钟：卡拉 OK 特效常把一句拆成几十毫秒一条的逐音节 / 逐帧事件，按 8 Hz
  /// 取样时新事件最多晚 125ms 才上屏、已结束的事件最多多留 125ms（按超出时长的进度
  /// 定格画着）——就是用户看到的「刷新率低」与光晕残影。这里在 libmpv 每次推位置时按
  /// [subtitleClockMs]（seek 在途时已调和成跳转目标，与动画同一个时钟、无副作用）重算
  /// 渲染活动集；代表 cue、句尾暂停、循环、进度保存、seek 落地宽限仍归 tick 管
  /// （它们按拍计数，不能被位置事件加速）。
  void _syncRenderActivityToClock() {
    if (isBlurayNavigationSession) return;
    // 汇点：按字幕时钟重算渲染活动集。
    final int? clock = subtitleClockMs?.sinkMs;
    if (clock == null) return;
    final int effectiveMs = effectiveSubtitlePositionMs(clock, _delayMs);
    bool changed = _syncAuxRenderActivity(clock, effectiveMs);
    if (_cues.isNotEmpty) {
      // 句尾动作待触发：本句已播过 endMs、下一拍 tick 就会暂停并 seek 回句尾，或
      // 「循环当前句」回到句首。这段 overshoot 里渲染集原样冻结（仍是本句），不让
      // 下一句先上屏又被拉回。
      if (_subtitleEndHoldPendingAt(effectiveMs) ||
          _shouldLoopCurrentCue(effectiveMs)) {
        if (changed) notifyListeners();
        return;
      }
      final List<int> nextActive = _activeRenderIndices(
        _clockRepresentativeIndex(effectiveMs),
        effectiveMs,
      );
      if (!_intListEquals(nextActive, _activeCueIndices)) {
        _activeCueIndices = nextActive;
        changed = true;
      }
    } else if (_activeCueIndices.isNotEmpty) {
      _activeCueIndices = const <int>[];
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// 时钟路径（[_syncRenderActivityToClock]）并入渲染集的**代表 cue**（BUG-5279
  /// 「连续字幕上下跳」）。
  ///
  /// 不能直接用 [_currentCueIndex]：它只在 125ms tick 更新，位置事件比 tick 密得多。
  /// 相邻对白（前句 endMs == 后句 startMs，或间隔 < 一个 tick）交接时，时钟已越过前句
  /// 句尾、tick 还没换代表 cue——旧代表（前句）被并进渲染集，与按时间已上屏的后句
  /// **幻影重叠**一两帧。overlay 槽位表（`_syncGroupSlots`）据此把后句排到前句上方的
  /// 远端槽，前句随后离场只留下锚点侧隐形占位，后句整句被顶高一行；再下一句又补回
  /// 空出的锚点槽落回基线——连续对白一句高一句低地上下跳。
  ///
  /// 所以这里按**当前时钟**重算（[JsonAlignmentParser.findCueIndex]，闭区间，末句无
  /// 后继时仍保到 endMs，与 tick 同语义）。唯一沿用 [_currentCueIndex] 的情形是主动
  /// 跳转 snap（[_seekTargetCueIndex]）：preRoll 引导期目标句尚未到时，必须照样上屏，
  /// 快照的生命周期由 tick 的 [_applySeekTargetSnap] 管。
  int _clockRepresentativeIndex(int effectiveMs) {
    final int current = _currentCueIndex;
    final int? target = _seekTargetCueIndex;
    if (target != null && current == target) return current;
    return JsonAlignmentParser.findCueIndex(
      cues: _cues,
      positionMs: effectiveMs,
    );
  }

  /// 代表句开着句尾暂停、时钟已越过其 endMs 而这句还没停过：下一拍 tick 必然暂停并
  /// seek 回句尾（[_shouldHoldAtSubtitleEnd]）。「循环当前句」的回绕待触发由
  /// [_shouldLoopCurrentCue] 判（同为纯判定，tick 与时钟路径共用一份口径）。
  bool _subtitleEndHoldPendingAt(int effectiveMs) {
    final int current = _currentCueIndex;
    if (current < 0 || current >= _cues.length) return false;
    if (_subtitleEndHoldSupersededByJump(current)) return false;
    if (effectiveMs <= _cues[current].endMs) return false;
    if (_lastSubtitleEndPauseCueIndex == current) return false;
    return _holdEnabledForCue(current);
  }

  void _syncCueForPosition(int posMs, {required bool persistPosition}) {
    if (isBlurayNavigationSession && !discTitleReady) return;
    if (persistPosition) {
      _maybeSavePosition(posMs);
    }
    final int effectiveMs = effectiveSubtitlePositionMs(posMs, _delayMs);

    bool changed = _syncAuxRenderActivity(posMs, effectiveMs);

    if (_cues.isEmpty) {
      // 无主 cue：清主字幕代表 cue + 活动集残留，据 changed（含副字幕变化）决定是否通知。
      if (_currentCueIndex != -1 ||
          _currentCue != null ||
          _activeCueIndices.isNotEmpty) {
        _currentCueIndex = -1;
        _currentCue = null;
        _activeCueIndices = const <int>[];
        changed = true;
      }
      if (changed) notifyListeners();
      return;
    }

    int idx = JsonAlignmentParser.findCueIndex(
      cues: _cues,
      positionMs: effectiveMs,
    );
    // TODO-565：主动跳转（[skipToCue]）的 seek 落点因 preRoll 偏到目标句之前，落地后那一瞬
    // findCueIndex 据实际位置正确地报上一句/ gap。若仍在目标句的 preRoll 引导窗口内，把命中
    // 下标 snap 回目标句（消除「点第 N 行高亮 N-1」）；离开窗口（自然进入目标句 / 远早于窗口）
    // 时清快照、退回纯位置推导。
    idx = _applySeekTargetSnap(idx, effectiveMs);
    _rearmSubtitleEndPauseIfNeeded(effectiveMs);
    if (_shouldHoldAtSubtitleEnd(idx, effectiveMs)) {
      final AudioCue cue = _cues[_currentCueIndex];
      _pauseAndSeekForSubtitleEnd(cue, _currentCueIndex);
      return;
    }
    // Ix4j5SKUth：循环当前句——武装的那句被自然播过句尾就回到它的句首（一次性「播完
    // 就停」的 hold 优先，它已在上面返回或在 gap 路径停下）。
    if (_shouldLoopCurrentCue(effectiveMs)) {
      _consumeLoopRepeat();
      _rewindLoopCue(_cues[_currentCueIndex]);
      return;
    }
    if (idx >= 0 &&
        effectiveMs >= _cues[idx].startMs &&
        effectiveMs <= _cues[idx].endMs) {
      _loopArmedCueIndex = idx;
    }

    // TODO-1312：主字幕活动集（重叠 cue 全渲染）= 时间上区间覆盖 effective 的所有 cue，
    // 并入被 snap 选中的代表 cue（[skipToCue] preRoll 期间 idx 已 snap 到目标句、但它此刻
    // 可能还没到时间 → 也要渲染，与代表 cue「点跳即显」一致）。
    final List<int> nextActive = _activeRenderIndices(idx, effectiveMs);
    if (!_intListEquals(nextActive, _activeCueIndices)) {
      _activeCueIndices = nextActive;
      changed = true;
    }

    // Gap（两条字幕间的静音）或早于首句：清空**代表** cue。视频底部字幕 overlay 与
    // 有声书的「正文跟随高亮」语义不同——真实字幕在其时间窗 [startMs, endMs] 结束后就该
    // 消失，不能像高亮那样在 gap 里保留上一句（BUG-074）。findCueIndex 在 gap 返回 -1 正是
    // 「让上层清」的契约。此刻活动集若仍非空（重叠 cue 尚在时间窗内），overlay 继续渲染那些
    // cue（TODO-1312：越过被选那条 end 落 gap 不再整体清空 / 闪烁）。
    if (idx < 0) {
      if (_currentCueIndex != -1) {
        _pauseForSubtitleEnd();
        _currentCueIndex = -1;
        _currentCue = null;
        changed = true;
      }
      if (changed) notifyListeners();
      return;
    }
    if (idx != _currentCueIndex) {
      _currentCueIndex = idx;
      _currentCue = _cues[idx];
      _currentCueShown
        ..reset()
        ..start();
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// TODO-1312：主字幕活动渲染集 = 时间活动集（[JsonAlignmentParser.findActiveCueIndices]）
  /// 并入被 snap 选中的代表 cue [primaryIdx]（若 >=0 且不在时间集里，多为 [skipToCue]
  /// preRoll 在途）。升序返回，供 overlay 竖排堆叠多字幕盒。
  List<int> _activeRenderIndices(int primaryIdx, int effectiveMs) {
    final List<int> byTime = JsonAlignmentParser.findActiveCueIndices(
      cues: _cues,
      positionMs: cueRenderPositionMs(
        effectiveMs: effectiveMs,
        primaryIdx: primaryIdx,
        seekTargetIndex: _seekTargetCueIndex,
        cues: _cues,
      ),
      // 渲染集半开区间：相邻对白边界（前条 endMs==后条 startMs）不再同时活跃，堆叠槽位
      // 不被幻影重叠污染 → 不弹跳。末条无后继时靠下方 primaryIdx（findCueIndex 闭区间）
      // 并入兜底，不会提前 1 tick 消失（见 findActiveCueIndices 的 endInclusive 说明）。
      endInclusive: false,
    );
    if (primaryIdx < 0 || byTime.contains(primaryIdx)) return byTime;
    final List<int> merged = <int>[...byTime, primaryIdx]..sort();
    return merged;
  }

  /// 两个 int 列表逐元素相等（活动集变化判据，避免每 125ms tick 无谓 [notifyListeners]）。
  static bool _intListEquals(List<int> a, List<int> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// 应用「主动跳转目标」snap（TODO-565 / BUG-378），并维护 [_seekTargetCueIndex] 生命周期。
  ///
  /// [findCueIdx] 是按实时位置反推的命中下标，[effectiveMs] 是 effective 字幕轴位置。
  /// 委托纯函数 [cueSnapIndex] 决策几何：落在 preRoll 引导窗口或目标句区间 `[startMs-preRoll,
  /// endMs]` 内 → 返回目标下标且保留快照（`keep=true`）；越过句尾 / 远早于窗口 → `keep=false`。
  /// 本方法再叠加**seek 是否在途**（[_seekTracker]）这一维度：[skipToCue] 的 seek 落地前，
  /// 无论读到的瞬态位置在目标句之前还是之后，都保留快照、snap 回目标句；后端说落地（或
  /// 失败）之后才按几何清快照。无副作用几何全在纯函数里。
  int _applySeekTargetSnap(int findCueIdx, int effectiveMs) {
    final int? target = _seekTargetCueIndex;
    if (target == null) return findCueIdx;
    if (target < 0 || target >= _cues.length) {
      _clearSeekTargetSnap();
      return findCueIdx;
    }
    final int targetStartMs = _cues[target].startMs;
    final int targetEndMs = _cues[target].endMs;
    final (int snappedIdx, bool keepSnapshot) = cueSnapIndex(
      findCueIndex: findCueIdx,
      effectiveMs: effectiveMs,
      targetIndex: target,
      targetStartMs: targetStartMs,
      targetEndMs: targetEndMs,
      preRollMs: kCueSeekPreRollMs,
    );
    // 情形 3：position 落在 preRoll 引导窗口 [startMs-preRoll, startMs) 或目标句区间
    // [startMs, endMs] 内（含因关键帧吸附越句首落在句内）。
    if (keepSnapshot) return snappedIdx;
    // keepSnapshot==false：cueSnapIndex 判 position 不在目标句区间（情形 1 越句尾 / 情形 2
    // 远早于窗口）。该不该清快照只看 [skipToCue] 的那次 seek 落地了没有：
    // - **在途**：本 tick 读到的是跳转前的旧位置或 seek 中途的瞬态——可能在目标句之前，
    //   也可能在之后（短句关键帧吸附越过整句 / 播放态点靠前句时旧 position 本就在更后的
    //   句）。两个方向都是「seek 还没落到目标句」，一律保留快照、snap 回目标句，不被瞬态
    //   顶到别的句（BUG-378）。暂停态也一样：暂停时位置不推进，seek 回报可能要等很久
    //   （在线流要先拉到目标分片、长 GOP 要解到目标帧），等多久都不代表 seek 失败
    //   （BUG-3488）——在途与否只听后端的落地事件，不数拍。
    // - **已收场**（落地后自然播放越过目标句 / 落点被吸附到窗口之外 / seek 被拒）：按
    //   findCueIndex 命中的句子走、清快照退回纯推导，绝不把高亮钉在旧目标上（BUG-179）。
    // 用户手动 seek 经 [seekMs] 的统一清除点先清了快照（target==null 提前返回），走不到
    // 这里。
    if (_seekTracker.isInFlight(SeekKind.cue)) return target;
    _clearSeekTargetSnap();
    return snappedIdx;
  }

  /// 清「主动跳转目标」快照（[_seekTargetCueIndex]）——退回纯位置推导。换字幕 / 换片 /
  /// 用户主动 seek / 自然越过目标句都汇到这里。在途 seek 的记账不归它管（[_seekTracker]：
  /// 新的 seek 顶替旧的，换片整体清空）。
  void _clearSeekTargetSnap() {
    _seekTargetCueIndex = null;
  }

  /// 公开清除入口（TODO-565 复核退回的必修项）：供**绕过 [seekMs]** 的 seek 路径手动
  /// 作废「主动跳转目标」快照。唯一调用方是页面层 media_kit 进度条（seek bar）——它在
  /// media_kit / vendored fork 内部直接调 `player.seek`，既不经本类 [seekMs]、也不向页面
  /// 层暴露 seek 目标（fork 的 onSeekStart 只透出「开始拖动」信号、无目标位置），故
  /// [seekMs] 的统一清除点覆盖不到它。页面层在**开始拖动**（fork onSeekStart）时调本方法补清，
  /// 避免「[skipToCue] 宽限窗口内拖进度条到更早句被误 snap 回旧目标」；拖动**落点**的字幕在途
  /// 保护由 [notifyExternalSeek] 承载（见其注释）。
  void clearSeekTargetSnap() {
    _clearSeekTargetSnap();
    // 进度条开始拖动：之后的 seek 在 fork 内部直发、不经 [_noteSeekIssued]，循环武装
    // 在这里撤（见 [_loopArmedCueIndex]）；A-B 循环同理（见 [_abLoopArmed]）。
    _loopArmedCueIndex = null;
    _abLoopArmed = false;
  }

  /// 外部 seek（media_kit 进度条拖动 / 点击，绕过 [seekMs] 直接 `player.seek`）**落点**通知：
  /// 页面在 fork 的 `onSeekEnd(target)` 回调里调本方法，补上与 [seekMs] 同款「普通 seek 在途
  /// 保护」——按 [targetMs] 权威同步一次字幕（gap 立即消失）+ 抑制随后 tick 的滞后旧 position
  /// （暂停无限保持 / 播放有界宽限），**但不重复 `player.seek`**（进度条内部已 seek）。
  ///
  /// 修「进度条拖到无字幕段后旧字幕不消失」（尤其暂停重听时）：进度条走 media_kit 内部 seek，
  /// [seekMs] 的权威同步 + 在途抑制覆盖不到它，旧字幕会被滞后旧 position 逐拍确认（同 BUG-796
  /// ±秒键根因）。本方法把同一保护补到进度条落点。
  void notifyExternalSeek(int targetMs) {
    final int clampedMs = targetMs.clamp(0, 1 << 30);
    _clearSeekTargetSnap();
    _noteSeekIssued(clampedMs, SeekKind.plain);
    _syncCueForPosition(clampedMs, persistPosition: false);
    // fork 在 onSeekEnd 之后才 `player.seek`，此刻下发的前移量正好赶在这次 seek 前。
    _applyHrSeekDemuxerOffsetFor(clampedMs);
    onExternalSeekNotified?.call(clampedMs);
  }

  /// [notifyExternalSeek] 的旁听者（落点，播放器轴毫秒）：播放页的「跳转回退」靠它
  /// 拿到 media_kit 进度条 / 横滑 / 双击的落点（这几条 seek 绕过 [seekMs]）。
  void Function(int targetMs)? onExternalSeekNotified;

  /// 按 [targetMs] 给这次 seek 下发 `hr-seek-demuxer-offset`（BUG-3618，判据见
  /// [hrSeekDemuxerOffsetForSeek]）。必须在 `player.seek` **之前**同步调用：libmpv
  /// 只保证同一 client 的异步请求「可能乱序」，这里靠的是 seek 在 Dart 侧多过一层
  /// `lock.synchronized`（属性请求先入队）加 mpv 按 FIFO 派发，且 mpv 真正执行 seek
  /// 时才读这个属性；不在 seek 前 await，免得让并发 seek 的令牌交错。与上次**写成功**
  /// 的值相同就不再发。非 libmpv 后端维持默认行为；写失败记日志并作废缓存，下一次
  /// seek 按当时的判据重新下发（只退回 mpv 默认行为，不影响 seek 本身）。
  void _applyHrSeekDemuxerOffsetFor(int targetMs) {
    if (_webBackend) return;
    final dynamic native = _player?.platform;
    if (native == null) return;
    final double offset = hrSeekDemuxerOffsetForSeek(
      hlsStream: _seekStreamIsHls,
      ranges: _seekableRangesSnapshot,
      targetSeconds: targetMs / 1000,
    );
    if (offset == _appliedHrSeekDemuxerOffset) return;
    // 只认最新一次请求的结局：较早请求晚到的成功不能覆盖较新的值。
    final int generation = ++_hrSeekDemuxerOffsetGeneration;
    final Object? pending;
    try {
      pending = native.setProperty('hr-seek-demuxer-offset', offset.toString());
    } catch (e) {
      // 非 libmpv 后端没有 setProperty（NoSuchMethodError）：维持默认行为。
      debugPrint('VideoPlayerController: hr-seek-demuxer-offset skipped: $e');
      return;
    }
    if (pending is! Future) {
      _appliedHrSeekDemuxerOffset = offset;
      return;
    }
    unawaited(
      pending.then(
        (_) {
          if (generation == _hrSeekDemuxerOffsetGeneration) {
            _appliedHrSeekDemuxerOffset = offset;
          }
        },
        onError: (Object e) {
          if (generation == _hrSeekDemuxerOffsetGeneration) {
            _appliedHrSeekDemuxerOffset = null;
          }
          debugPrint(
            'VideoPlayerController: hr-seek-demuxer-offset=$offset failed: $e',
          );
        },
      ),
    );
  }

  /// 外部 seek（[notifyExternalSeek] 登记过目标的那次 `player.seek`）的下发 Future：
  /// fork 在 `player.seek` 之后经主题 `onSeekDispatched` 交过来（BUG-2731 后续）。抛错
  /// （播放器已销毁）则作废在途记录；落地 / 被拒由后端事件收场。
  void noteExternalSeekDispatched(Future<void> seek) {
    final SeekRequest? request = _seekTracker.inFlight;
    unawaited(_awaitSeekDispatch(request, seek).catchError((Object _) {}));
  }

  /// 主字幕**渲染集**取样位置（BUG-3285：上/下一句跳转时旧字幕残留、新句被顶高）。
  ///
  /// [skipToCue] 在途（快照 [seekTargetIndex] 非空且代表 cue [primaryIdx] 已被 snap 到它）时，
  /// tick 读到的 [effectiveMs] 是 seek 落地前的旧位置（还在原来那句里）或 preRoll 引导窗口
  /// （可能还压着目标句之前那条的尾巴）。按它求时间活动集，会把「旧句 + 被并入的目标句」
  /// 同时渲染：overlay 槽位表把旧句放在锚点槽、目标句追加到上方槽；旧句退场后锚点侧死槽
  /// 保留（BUG-698 不变量），目标句就一直悬在上一行，直到下一句才落回基线。
  ///
  /// 在途期间按「目标句起点那一刻」取样：渲染集 = 目标句开场时真实在屏的 cue（真正与它
  /// 重叠的字幕照样一起显示，TODO-1312 不回归），旧句不再混入。position 落进目标句区间后
  /// 用实时位置；没有快照时恒用实时位置。
  ///
  /// 字幕时钟（[subtitleClockMs]，overlay 的 `\fad` / `\move` / `\t` / `\k` 读它）在快照期间
  /// 取的也是这个位置（[_snapInFlightClockMs]）：哪几条在屏与它们淡到哪必须同一个时间点
  /// （BUG-3313）。
  @visibleForTesting
  static int cueRenderPositionMs({
    required int effectiveMs,
    required int primaryIdx,
    required int? seekTargetIndex,
    required List<AudioCue> cues,
  }) {
    if (seekTargetIndex == null || primaryIdx != seekTargetIndex) {
      return effectiveMs;
    }
    if (seekTargetIndex < 0 || seekTargetIndex >= cues.length) {
      return effectiveMs;
    }
    final AudioCue target = cues[seekTargetIndex];
    final bool landed =
        effectiveMs >= target.startMs && effectiveMs < target.endMs;
    return landed ? effectiveMs : target.startMs;
  }

  /// 主动跳转目标 snap 的纯决策（TODO-565，越界判据 BUG-378 收紧到 endMs）。所有几何在
  /// effective 字幕轴上。落地判据用「越过目标句**尾** [targetEndMs]」而非「越过句**首**
  /// [targetStartMs]」——media_kit 关键帧吸附可能把 seek 落点推到目标句首之后；当目标句
  /// 很短、吸附幅度大于句长时，落点会越过整个目标句进入下一句（`eff > targetEndMs`），
  /// 此刻 [findCueIndex] 命中下一句（或 gap 的 -1）。旧判据 `eff >= targetStartMs` 把这种
  /// 「越过整句进了下一句」误当成「自然进入目标句、可信」而清快照，导致点第 N 句高亮 N+1
  /// （多跳一句）。收紧到 endMs 后，落点在 `[startMs-preRoll, endMs]` 区间（preRoll 引导窗口
  /// 内 **或** 目标句区间内）一律 snap 回目标句，只有真正越过句尾才清。
  ///
  /// 三种情形：
  /// 1. `effectiveMs > targetEndMs`：position 已自然越过目标句**尾**，[findCueIndex] 命中
  ///    下一句（或更后），主动跳转已落定/失效——用原命中下标，**清快照**（`keep=false`）。
  /// 2. `effectiveMs < targetStartMs - preRollMs`：position 远在 preRoll 引导窗口之前
  ///    （被别的 seek 拉走 / 跳转未落地），主动跳转已失效——用原命中下标，**清快照**。
  /// 3. 其余（`targetStartMs - preRollMs <= effectiveMs <= targetEndMs`）：落在 preRoll
  ///    引导窗口内、或目标句区间内，命中下标此刻可能是目标句之前那条 / gap 的 -1 / 因吸附
  ///    越句而成的下一句——一律 snap 回目标句，**保留快照**（`keep=true`）等 position 真正
  ///    越过句尾后再清。
  ///
  /// preRollMs 取负时按 0 处理（与 [cueSeekTargetMs] 同防御）。[targetEndMs] 退化为
  /// < `targetStartMs - preRoll` 的异常输入时窗口为空，任意 position 落情形 1/2 不误 snap。
  @visibleForTesting
  static (int snappedIndex, bool keepSnapshot) cueSnapIndex({
    required int findCueIndex,
    required int effectiveMs,
    required int targetIndex,
    required int targetStartMs,
    required int targetEndMs,
    required int preRollMs,
  }) {
    final int preRoll = preRollMs < 0 ? 0 : preRollMs;
    if (effectiveMs > targetEndMs) return (findCueIndex, false);
    if (effectiveMs < targetStartMs - preRoll) return (findCueIndex, false);
    return (targetIndex, true);
  }

  @visibleForTesting
  void debugUpdateCueForPosition(int posMs) => updateCueForPosition(posMs);

  /// 测试入口：模拟 libmpv 推来一次位置更新（[_syncRenderActivityToClock]，BUG-4352），
  /// 位置取 [positionMs]（测试里用 [debugSetPositionForTesting] 注入）。
  @visibleForTesting
  void debugSyncRenderActivityToClock() => _syncRenderActivityToClock();

  @visibleForTesting
  void debugSyncInitialCueForPosition(int posMs) =>
      _syncCueForPosition(posMs, persistPosition: false);

  /// 测试钩子：在**不实例化 [Player]**（宿主无 libmpv）的前提下，把
  /// [VideoPlayerController] 摆成「load 后正处于恢复 seek 守护中」的状态，以驱动
  /// [_maybeSavePosition]→[_restoreInFlight] 的位置写入门控逻辑（BUG-179 恢复守护）。
  ///
  /// [bookUid] 模拟 [load] 设过的书 id（[_maybeSavePosition] 需非空才会写）；
  /// [restoreTargetMs] 模拟恢复目标（[load] 里那条 [SeekKind.restore] 在途记录）。设后用
  /// [debugUpdateCueForPosition] 喂位置、由 [backend]（测试里的假后端）回报落地 / 失败，
  /// 观测 [onPositionWrite] 即可断言守护的「在途跳过 / 落地恢复 / 失败放手」。
  @visibleForTesting
  void debugPrimeRestoreGuardForTesting({
    required String bookUid,
    required int restoreTargetMs,
    required SeekEventSource backend,
  }) {
    _bookUid = bookUid;
    // 本钩子摆的是「[load] 已成功、正处于恢复 seek 守护中」的状态——媒体在那个时点
    // 必然已经打开，故一并置真 [mediaOpened]，否则位置写入会被「媒体没打开」这道门
    // 挡在 [_restoreInFlight] 之前，本钩子就测不到它本来要测的守护逻辑了。
    _mediaOpened = true;
    _attachSeekBackend(backend);
    // 与 [load] 的对齐 seek 同一条登记口。
    _beginTrackedSeek(SeekKind.restore, restoreTargetMs);
    _lastSavedSec = -1;
  }

  /// 测试可见：当前恢复守护是否仍生效（恢复进度的 seek 还在途）。
  @visibleForTesting
  bool get debugRestoreGuardActive => _restoreInFlight;

  /// BUG-2441 测试钩子：把控制器摆成「[load] 已跑过（有 bookUid），但媒体**始终没被
  /// 打开**」——即 libmpv `open` 失败 / VO 建不出来时的真实状态。
  ///
  /// 与 [debugPrimeRestoreGuardForTesting] 的区别就是 [mediaOpened] 留在 false：那个
  /// 钩子模拟的是「打开成功、正在恢复 seek」，本钩子模拟的是「压根没打开」。两者不能
  /// 合并——它们要驱动的正是位置写入的两道**不同**的门。
  @visibleForTesting
  void debugPrimeUnopenedMediaForTesting({required String bookUid}) {
    _bookUid = bookUid;
    _mediaOpened = false;
    _seekTracker.clear();
    _lastSavedSec = -1;
  }

  /// 测试可见：当前「主动跳转目标」快照下标（[_seekTargetCueIndex]）；null 表示无快照。
  /// 断言「在途 seek 的 stale tick 不清快照 / seek 收场后按几何清快照」用（TODO-565 时序）。
  @visibleForTesting
  int? get debugSeekTargetCueIndex => _seekTargetCueIndex;

  /// 测试可见：当前是否处于图形内封字幕（PGS 等）渲染模式（BUG-301）。
  @visibleForTesting
  bool get debugGraphicSubtitleActive => _graphicSubtitleActive;

  /// 当前是否由 libmpv 自绘容器内字幕轨（图形轨 BUG-122，或远端抽不出的文本轨
  /// BUG-2590）——此时没有 cue、不可查词。播放页取证钩子用。
  bool get isPlayerRenderedSubtitleActive => _graphicSubtitleActive;

  /// BUG-3319：图形字幕（libmpv 自绘）此刻在屏那句的查词 / 制卡锚点 cue。
  ///
  /// 图形轨没有 Dart 侧 cue（选轨时 [setCues] 清空），暂停 OCR 层查词以前不带锚点 →
  /// 制卡区间塌成 `0..0`：没有句子音频、没有同步片段，封面抽片头 0 秒的黑帧。这里从
  /// mpv `sub-start` / `sub-end` 取当前句的真实时间窗，文本用 OCR 识别出的 [text]
  /// （见 [buildGraphicSubtitleAnchorCue]，坐标系与文本字幕 cue 相同：字幕文件原始
  /// 时基，制卡按 [delayMsForCue] = [_delayMs] 逆变换）。
  ///
  /// 非图形模式 / 未 [load] / 画面上没有字幕（mpv 无 `sub-start`）/ 读取期间换片 →
  /// null（调用方据此走「无区间 → 当前帧静图」）。
  Future<AudioCue?> currentGraphicSubtitleCue({required String text}) async {
    if (!_graphicSubtitleActive) return null;
    final Player? player = _player;
    if (player == null) return null;
    final int loadToken = _loadToken;
    final String rawStart = await _getMpvProperty('sub-start');
    final String rawEnd = await _getMpvProperty('sub-end');
    if (!_isCurrentLoad(player, loadToken)) return null;
    return _adoptGraphicSubtitleAnchor(
      text: text,
      rawStart: rawStart,
      rawEnd: rawEnd,
    );
  }

  /// [currentGraphicSubtitleCue] 与测试钩子共用的落地：按 mpv 原始秒值建锚点并登记
  /// 为 [_graphicAnchorCue]（[cueStreamOwning] / [delayMsForCue] 据此认它）。读取期间
  /// 用户切走图形轨同样作废。
  AudioCue? _adoptGraphicSubtitleAnchor({
    required String text,
    required String rawStart,
    required String rawEnd,
  }) {
    if (!_graphicSubtitleActive) return null;
    final int? mpvStart = parseMpvSecondsToMs(rawStart);
    // 有逐句时间表时以它为准：mpv 读不到 `sub-end`（部分 demuxer）时不用 5 秒暂定
    // 时长；画面上恰好没有字幕（句间空档 / 刚消失）时按播放位置锚到最近那句。
    final AudioCue? timed = _graphicTimingCueFor(mpvStart);
    final AudioCue? cue = timed != null
        ? buildGraphicSubtitleAnchorCue(
            text: text,
            startMs: timed.startMs,
            endMs: timed.endMs,
          )
        : buildGraphicSubtitleAnchorCue(
            text: text,
            startMs: mpvStart,
            endMs: parseMpvSecondsToMs(rawEnd),
          );
    if (cue != null) _graphicAnchorCue = cue;
    return cue;
  }

  /// 逐句时间表里与 mpv 当前句对应的那句：[mpvStartMs] 非空时按起点匹配（容差
  /// [kGraphicTimingMatchToleranceMs]）；为空时按播放位置取「正在显示的那句，否则
  /// 最后一句已开始的」（与制卡按位置解析同一规则、同一个时钟 [miningPositionMs]：
  /// 图形模式下即真实位置，位图由 libmpv 按真实帧画）。表为空返回 null。
  AudioCue? _graphicTimingCueFor(int? mpvStartMs) {
    final List<AudioCue> timings = graphicSubtitleTimingCues;
    if (timings.isEmpty) return null;
    if (mpvStartMs != null) {
      for (final AudioCue c in timings) {
        if ((c.startMs - mpvStartMs).abs() <= kGraphicTimingMatchToleranceMs) {
          return c;
        }
      }
      return null;
    }
    // 汇点：按位置取图形字幕时间表里的句。
    final int? pos = miningPositionMs?.sinkMs;
    if (pos == null) return null;
    final int at = effectiveSubtitlePositionMs(pos, _delayMs);
    AudioCue? floor;
    for (final AudioCue c in timings) {
      if (c.startMs > at) break;
      if (at <= c.endMs) return c;
      floor = c;
    }
    return floor;
  }

  /// 自动挑内封文本轨并抽成 cue（测试可替换）。
  EmbeddedSubtitleAutoLoader embeddedSubtitleAutoLoader =
      loadDefaultTextEmbeddedSubtitleCuesWithReadinessRetry;

  /// 图形字幕整轨时间表来源（本地文件与网络流同一个抽取器；与模糊遮蔽层共用在途任务与
  /// 缓存；测试可替换）。
  GraphicSubtitleRegionLoader graphicSubtitleRegionLoader =
      FfmpegGraphicSubtitleRegionLoader.shared;

  /// 互联 host 回传的整轨文件 → 位图时间表（测试可替换）。
  GraphicSubtitleTrackFileRegionLoad graphicSubtitleTrackFileRegionLoad =
      loadGraphicSubtitleRegionsFromTrackFile;

  /// 测试钩子（BUG-3319）：宿主无 libmpv 读不到 `sub-start` / `sub-end`，直接喂原始
  /// 属性串，走与 [currentGraphicSubtitleCue] 完全同一条 [_adoptGraphicSubtitleAnchor]。
  @visibleForTesting
  AudioCue? debugAdoptGraphicSubtitleAnchorForTesting({
    required String text,
    required String rawStart,
    required String rawEnd,
  }) => _adoptGraphicSubtitleAnchor(
    text: text,
    rawStart: rawStart,
    rawEnd: rawEnd,
  );

  /// libmpv 正在渲染的图形字幕轨：去 auto/no 后的序号 + mpv codec（如
  /// `hdmv_pgs_subtitle`）。不在图形字幕模式时为 null。图形字幕「模糊」按它抽轨拿每句
  /// 位图的坐标（`video_graphic_subtitle_regions.dart`）。
  ({int streamIndex, String? codec})? get activeGraphicSubtitleTrack {
    final int? index = _graphicSubtitleStreamIndex;
    if (!_graphicSubtitleActive || index == null) return null;
    return (streamIndex: index, codec: _graphicSubtitleCodec);
  }

  /// 图形字幕此刻是否在画面上可见（隐藏遮蔽态关掉时为 false）。
  bool get isGraphicSubtitleVisible => _graphicSubtitleVisible;

  /// 字幕「隐藏」遮蔽对图形字幕生效：只切 libmpv `sub-visibility`，不动选轨、不清
  /// 图形模式（悬停 / 暂停显形时再打开）。非图形模式 / 未 load / 状态没变为 no-op。
  Future<void> setGraphicSubtitleVisible(bool visible) async {
    if (!_graphicSubtitleActive || _graphicSubtitleVisible == visible) return;
    final Player? player = _player;
    if (player == null) return;
    _graphicSubtitleVisible = visible;
    final int loadToken = _loadToken;
    await applySubtitleMpvPropertiesToPlayer(
      player,
      visible
          ? buildGraphicSubtitleVisibilityProperties()
          : buildSubtitleSuppressionProperties(),
    );
    if (!_isCurrentLoad(player, loadToken)) return;
    notifyListeners();
  }

  /// 测试可见：[setDelayMs] / [selectEmbeddedGraphicTrack] 会下发到 libmpv
  /// `sub-delay` 的延迟（毫秒）——图形模式用真实 delay，文本模式恒 0（BUG-301）。
  /// 宿主无 libmpv（[_player] 恒 null）时 mpv 属性下发被跳过，本 getter 让单测仍能
  /// 断言「按字幕源类型选了对的 sub-delay」这个决策。
  @visibleForTesting
  int get debugSubtitleDelayMpvMs => _subtitleDelayMpvMs;

  /// 测试可见：在不实例化 [Player]（宿主无 libmpv，[selectEmbeddedGraphicTrack]
  /// 选轨即返回 false）的前提下，模拟「已进入图形字幕渲染模式」，以驱动 [setDelayMs]
  /// 的图形/文本分流决策（BUG-301）。
  @visibleForTesting
  void debugSetGraphicSubtitleActiveForTesting(
    bool active, {
    int? streamIndex,
    String? codec,
  }) {
    _graphicSubtitleActive = active;
    _graphicSubtitleStreamIndex = streamIndex;
    _graphicSubtitleCodec = codec;
  }

  /// 测试可见：直接装入图形字幕逐句时间表（宿主无 libmpv，选不了真图形轨）。
  @visibleForTesting
  void debugSetGraphicTimingCuesForTesting(List<AudioCue> cues) {
    _graphicExtractedTimingCues = List<AudioCue>.unmodifiable(cues);
    _recomputeGraphicTimingCues();
  }

  /// 测试可见：设定当前视频路径（宿主无 libmpv，走不了 [load]）。
  @visibleForTesting
  void debugSetVideoPathForTesting(String? path) => _videoPath = path;

  /// 测试可见：直接触发一次图形字幕时间表加载（走与选轨成功后完全相同的路径）。
  @visibleForTesting
  void debugLoadGraphicSubtitleTimingsForTesting({
    required int streamIndex,
    required String? codec,
  }) => _loadGraphicSubtitleTimings(streamIndex: streamIndex, codec: codec);

  @visibleForTesting
  void debugHandleCompletedForTesting(bool completed) {
    _handleCompletedChanged(completed);
  }

  @visibleForTesting
  void debugResetCompletedForNewLoadForTesting() {
    _completedFiredForLoad = false;
  }

  @visibleForTesting
  Future<void> debugAttachCompletedStreamForTesting(
    Stream<bool> completedStream,
  ) async {
    await _completedSub?.cancel();
    _completedFiredForLoad = false;
    _completedSub = completedStream.listen(_handleCompletedChanged);
  }

  /// 测试用：把一个（假 [PlatformPlayer] 撑起来的）[Player] 当作本次 [load] 的播放器
  /// 装上，不走 libmpv 打开流程。
  @visibleForTesting
  void debugAttachPlayerForTesting(Player player) {
    _loadToken++;
    _player = player;
  }

  /// 测试用：装上 [player] 并挂上 [load] / [loadWeb] 共用的播放态订阅
  /// （[_attachPlaybackStreams]），不走 libmpv 打开流程。
  @visibleForTesting
  void debugAttachPlaybackStreamsForTesting(Player player) {
    final int loadToken = ++_loadToken;
    _player = player;
    _attachPlaybackStreams(player, loadToken);
  }

  /// 测试用：走数据根迁移 / 删视频前的同一条句柄释放（[_releaseMediaHandles]）。
  @visibleForTesting
  Future<void> debugReleaseMediaHandlesForTesting() => _releaseMediaHandles();

  /// 测试可见：最近一次 `video-params` 判出的片源是否 HDR（[_onVideoParams]）。
  @visibleForTesting
  bool get debugHdrSourceIsHdr => _hdrSourceIsHdr;

  @visibleForTesting
  void debugSetSubtitleCuesLoadingForTesting(bool loading) {
    _setSubtitleCuesLoading(loading);
  }

  /// 测试可见：模拟网页播放后端（[isWebBackend]；widget 测试起不了 WebView2）。
  @visibleForTesting
  void debugSetWebBackendForTesting(bool web) {
    _webBackend = web;
    notifyListeners();
  }

  @visibleForTesting
  void debugSetSubtitleEndHoldHooksForTesting({
    bool Function()? isPlaying,
    required Future<void> Function() onPause,
    Future<void> Function(int positionMs)? onSeek,
    Future<void> Function()? onPlay,
  }) {
    _subtitleEndHoldPauseOverride = onPause;
    _subtitleEndHoldIsPlayingOverride = isPlaying;
    _subtitleEndHoldSeekOverride = onSeek;
    _replayPlayOverride = onPlay;
    _lastSubtitleEndPauseCueIndex = null;
  }

  /// 等 [player] 进入可 seek 状态（`duration > 0` 表示已解析媒体头）。
  ///
  /// media_kit 在 `open(play:false)` 刚返回时常 duration/position 仍为 0，此刻 seek
  /// 会被丢弃；等首个非零 duration 再 seek 才可靠。最多等 5 秒，超时则尽力 seek
  /// （恢复期间的写入守护兜底，不会因没落地而把真实进度覆盖成 0）。
  Future<void> _waitUntilSeekable(Player player) async {
    if (player.state.duration > Duration.zero) return;
    try {
      await player.stream.duration
          .firstWhere((Duration d) => d > Duration.zero)
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      // 超时/异常：尽力继续 seek。
    }
  }

  /// 恢复上次进度的 seek 是否还在途：是则三个写入点（tick / [flushPosition] /
  /// [_forceSavePositionSync]）都跳过持久化——此刻播放器吐的是过渡期小值 / 0，写下去就是
  /// 「每次进去都回到 0」。
  ///
  /// 后端说落地即解除；seek 没发生（被 libmpv 拒绝 / 媒体换掉）也立刻解除，不会永久
  /// 吞掉这一程的进度（BUG-179）。
  bool get _restoreInFlight => _seekTracker.isInFlight(SeekKind.restore);

  /// 此刻播放器吐出的位置能不能记成续播点——三个写入点（tick [_maybeSavePosition] /
  /// [flushPosition] / [_forceSavePositionSync]）共用的唯一判据。能写返回位置所属的
  /// 书 id，不能写返回 null：
  /// - 没 [load] 过（无书 id）；
  /// - 媒体没打开（open 失败 / VO 建不出来）：此刻的 position 不是「用户在片头」，是
  ///   「没东西可播」，写它会把真实进度抹成 0（见 [mediaOpened]）；
  /// - 恢复 seek 未落地（[_restoreInFlight]）：position 是过渡期小值，写它会覆盖真实
  ///   进度。
  ///
  /// 「这类后端的断点记不记 / 近起点算不算」不在这里判，是进度表的写入策略
  /// （`ProgressPolicy`）。
  String? get _positionWriteTarget {
    final String? bookUid = _bookUid;
    if (bookUid == null || !mediaOpened || _restoreInFlight) return null;
    return bookUid;
  }

  /// 此刻能可靠落库 / 上报远端的播放位置（毫秒）：媒体尚未打开或恢复 seek 仍在途时为
  /// null，与 [_positionWriteTarget] 同一判据，避免退出 / 换集 / 暂停上报把加载前的 0
  /// 写进本机进度或报给媒体服务器抹掉断点（BUG-6246）。
  int? get persistablePositionMs {
    if (isBlurayNavigationSession) {
      if (!discTitleReady || _discState == null) return null;
      return (_discState!.positionSeconds * 1000).round();
    }
    if (_positionWriteTarget == null) return null;
    return _viewingPositionMs;
  }

  /// 观看进度此刻在哪：试听借着播放头时是借走前的位置（[_previewReturnMs]），否则就是
  /// [positionMs]。落库 / 上报的位置都取它。
  int? get _viewingPositionMs => _previewReturnMs ?? positionMs;

  /// 经 [onPositionWrite] 写一次 [posMs]，并把整秒节流的基准挪到它。
  Future<void> _writePosition(String bookUid, int posMs) async {
    _lastSavedSec = posMs ~/ 1000;
    await onPositionWrite?.call(bookUid, posMs);
  }

  /// 整秒变化且可写（[_positionWriteTarget]）时，异步触发位置持久化（每秒至多一次）。
  void _maybeSavePosition(int posMs) {
    final String? bookUid = _positionWriteTarget;
    if (bookUid == null) return;
    // 试听借着播放头：位置不是观看进度。
    if (isRangePreviewing) return;
    if (posMs ~/ 1000 == _lastSavedSec) return;
    unawaited(_writePosition(bookUid, posMs));
  }

  /// 强制把**当前**播放位置经 [onPositionWrite] 写一次并 **await 到落库**，
  /// 绕过 [_maybeSavePosition] 的整秒节流。
  ///
  /// 周期保存只在整秒边界写，又是 fire-and-forget；用户退出（pop/dispose）那一刻
  /// 的最后几百毫秒进度（同一整秒内）会被节流吞掉，导致「退出再进没回到上次位置」。
  /// 退出前调本方法把退出瞬间的位置可靠写穿（对齐有声书
  /// [AudiobookPlayerController.flushPosition]）。
  ///
  /// 必须在 [Player] 仍存活时调用（[positionMs] 读 `_player.state.position`）：
  /// [VideoFushiPage.dispose] 先 `flushPosition()` 再 `dispose()`；换集前
  /// （[_switchEpisode]）也调一次记录当前集精确进度。未 [load]（无 player /
  /// 无 bookUid）时 no-op 安全。
  Future<void> flushPosition() async {
    if (isBlurayNavigationSession) {
      final Player? player = _player;
      if (player == null) return;
      final int token = _loadToken;
      await _sampleDiscMenu(player, token);
      if (!_isCurrentLoad(player, token)) return;
      if (!discTitleReady) return;
      final String? uid = _bookUid;
      if (uid == null) return;
      final int position = (_discState!.positionSeconds * 1000).round();
      await onPositionWrite?.call(uid, position);
      return;
    }
    final String? bookUid = _positionWriteTarget;
    final int? posMs = _viewingPositionMs;
    if (bookUid == null || posMs == null) return;
    await _writePosition(bookUid, posMs);
  }

  /// 播放控制修订号：每一次显式播放 / 暂停 / 跳转意图都 +1（含「重复暂停」这种不改
  /// 状态的命令）。手机遥控查词据此判断「结束查词时能否恢复播放」——只恢复自己造成
  /// 的暂停，期间任何一次本地控制都让恢复资格失效。
  ///
  /// 句尾自动停下（全局「字幕结束暂停」或 [replayCue] 的一次性 hold）**不**递增：
  /// 那是已计过的那次播放 / 重播意图自己的收尾，不是谁新按了什么。手机试听（经
  /// [replayCue]）播到句尾自动停下后，手机关弹框时据此仍能认出「电脑没人动过」、
  /// 把播放头放回查词前；而试听停下之后电脑前的任何拖动 / 播放都会让它变，手机就
  /// 不再回跳续播（见 [_automaticSubtitleEndHold]）。
  ///
  /// 递增点只有三处底层汇合点：[_notePlaybackIntent]（本控制器的播放 / 暂停入口）、
  /// [_noteSeekIssued]（全部用户 seek 入口，load 的恢复 seek 不经它）、以及
  /// `stream.playing` 上不是本控制器下发的翻转（media_kit 控制条按钮 / 快捷键直调
  /// `player.playOrPause()` 绕过本控制器，见 [_onPlayingChanged]）。
  int _remoteControlRevision = 0;
  int get remoteControlRevision => _remoteControlRevision;

  /// 本控制器最近一次下发、尚未在 `stream.playing` 上兑现的目标播放态。兑现那次翻转
  /// 已由下发时计过修订号，不再重复计；其它翻转一律视为外部控制。
  bool? _commandedPlaying;

  void _notePlaybackIntent(bool? targetPlaying) {
    if (!_automaticSubtitleEndHold) _remoteControlRevision++;
    _commandedPlaying = targetPlaying;
  }

  /// 正在执行句尾自动停下（[_runSubtitleEndHold]）的同步前缀：其间经
  /// [_notePlaybackIntent] / [_noteSeekIssued] 的暂停与落点 seek 不计入
  /// [remoteControlRevision]。只在同步段内为真，别的代码插不进来。
  bool _automaticSubtitleEndHold = false;

  /// 以「句尾自动停下」身份调用 [action]（暂停或落点 seek）。[pause] / [seekMs] 都在
  /// 第一个 await 之前就登记了意图，所以只需在同步调用期间置位。
  Future<void> _runSubtitleEndHold(Future<void> Function() action) {
    _automaticSubtitleEndHold = true;
    try {
      return action();
    } finally {
      _automaticSubtitleEndHold = false;
    }
  }

  void _onPlayingChanged(bool playing) {
    if (_commandedPlaying == playing) {
      _commandedPlaying = null;
    } else {
      _commandedPlaying = null;
      _remoteControlRevision++;
      // media_kit 控制条按钮 / 快捷键直调 `player.playOrPause()` 起播。
      if (playing) onUserPlaybackStart?.call();
    }
    notifyListeners();
  }

  /// 用户自己起播（[play] / [playOrPause] / 控制条按钮），不含本页替用户做的续播
  /// （[resumePlayback]）与一次性试听（[replayCue] / [playRangeMs]）。宿主据此知道按住
  /// 播放期间用户已接管（`PlaybackHoldSet.surrender`）。
  VoidCallback? onUserPlaybackStart;

  /// 只下发播放，不算用户起播。
  Future<void> _startPlayback() async {
    _notePlaybackIntent(true);
    await _player?.play();
  }

  /// 开始播放（未 load 时 no-op 安全）。
  ///
  /// 这是**用户显式播放**（播放键 / 空格 / 遥控「播放」/「从这里继续观看」）：媒体已
  /// 自然播完时照常执行——media_kit 的 `play()` 在 `completed` 态会先 seek 回 0 再播，
  /// 那正是「播完再按播放 = 重看」的预期。本页替临时暂停续播走 [resumePlayback]。
  @startsPlayback
  Future<void> play() {
    onUserPlaybackStart?.call();
    return _startPlayback();
  }

  /// 媒体是否停在自然播完处：EOF 之后、还没被 seek / 换片拉离结尾
  /// （media_kit `state.completed`；seek 与新开片都会把它清回 false）。
  ///
  /// 自动连播的「N 秒后播放下一集」倒计时只在这个状态里起（[setOnCompleted] 的回调），
  /// 所以倒计时期间它恒为 true（倒计时中用户自己 seek 回去则不再是「播完」）。
  bool get isAtNaturalEnd => _player?.state.completed ?? false;

  /// **自动续播**：把本页替某个临时状态停下的播放续上（查词浮层关闭、选词光标退出、
  /// 回前台、编辑对话框关闭）。与 [play] 分开语义——这些路径恢复的是「暂停前那段播放」，
  /// 不是用户此刻按下的播放。
  ///
  /// 媒体已自然播完（[isAtNaturalEnd]，含下一集倒计时期间）时不执行、返回 false：那段
  /// 播放已经播完，没有可续的东西；而底层 `play()` 在 completed 态会 seek 回 0，把当前
  /// 视频从头重播（反馈 ji9GSMzD4E）。暂停指令是 fire-and-forget 的，片尾最后一刻起的
  /// 查词会出现「暂停还没落地 EOF 先到」，回头的续播就撞上这个状态。
  ///
  /// 返回是否真的下发了播放。未 load 时 no-op 安全（返回 false）。
  @startsPlayback
  Future<bool> resumePlayback() async {
    if (_player == null || isAtNaturalEnd) return false;
    await _startPlayback();
    return true;
  }

  /// 暂停（未 load 时 no-op 安全）。
  Future<void> pause() async {
    _notePlaybackIntent(false);
    await _player?.pause();
  }

  @startsPlayback
  Future<void> playOrPause() async {
    final Player? player = _player;
    final bool? target = player == null ? null : !player.state.playing;
    if (target ?? false) onUserPlaybackStart?.call();
    _notePlaybackIntent(target);
    await player?.playOrPause();
  }

  Future<void> _mpvCommand(List<String> command) async {
    final dynamic native = _player?.platform;
    if (native == null) return;
    try {
      await native.command(command);
    } catch (_) {
      // Non-libmpv backends or unsupported commands are best-effort no-ops.
    }
  }

  /// mpv-style single-frame stepping. mpv requires playback to be paused first.
  ///
  /// 逐帧步进本身是一次用户发起的位置变更，与 [seekMs] 同样作废 seek 追踪状态
  /// （[_clearSeekTargetSnap]：普通 seek 在途目标 + [skipToCue] 快照）。否则暂停态 seek
  /// 后逐帧跨过句子边界，字幕时钟（[subtitleClockMs]）会因「暂停态无限期保持目标」永久
  /// 停在跳转目标上：ASS 动画、上一句 / 下一句、调轴面板与波形播放头、弹幕、按位置锚句
  /// 全部停在原处（BUG-3313）。
  Future<void> frameStep({required bool forward}) async {
    await pause();
    _clearSeekTargetSnap();
    _previewReturnMs = null;
    await _mpvCommand(<String>[forward ? 'frame-step' : 'frame-back-step']);
  }

  // ── HDR 输出 ────────────────────────────────────────────────────────────────

  HdrOutputChannel get _hdrChannel {
    return _hdrOutputChannel ??= HdrOutputChannel()
      ..onDisplayChanged = () => unawaited(_evaluateHdrOutput());
  }

  /// 单测注入假通道（必须在任何重判之前调用）。
  @visibleForTesting
  set debugHdrOutputChannel(HdrOutputChannel channel) {
    _hdrOutputChannel = channel
      ..onDisplayChanged = () => unawaited(_evaluateHdrOutput());
  }

  /// 页面把用户设置交进来；变化时当场重判，不重建播放器。
  void configureHdrOutput({required VideoHdrOutputMode mode}) {
    if (mode == _hdrOutputMode) return;
    _hdrOutputMode = mode;
    unawaited(_evaluateHdrOutput());
  }

  void _onVideoParams(VideoParams params) {
    // 卸载 / 未知时 primaries 为 null：保持上次判断，等下一个文件的参数到位。
    if (params.primaries == null) return;
    final bool hdr = isHdrVideoParams(
      primaries: params.primaries,
      gamma: params.gamma,
    );
    // 新版 libmpv（Windows）会报 colormatrix=dolbyvision；mac / iOS 的 0.36 与
    // Android 的构建不报，只能靠调用方给的服务器元数据（[setSourceDolbyVisionHint]）。
    // 只用于提示位：HDR 输出判据不看 DV（纹理路径自己重整）。
    final bool dolbyVision =
        requiresDolbyVisionReshape(params.colormatrix) ||
        _sourceDolbyVisionHint;
    // Apple：HDR 片源的映射白点对齐系统播放器（每个文件都要判，不看 unchanged）。
    unawaited(_syncHdrTargetPeak(hdr || dolbyVision));
    final bool unchanged =
        hdr == _hdrSourceIsHdr && dolbyVision == _hdrSourceIsDolbyVision;
    _hdrSourceIsHdr = hdr;
    _hdrSourceIsDolbyVision = dolbyVision;
    // 提示位所有平台都要算（非 Windows 的重判会直接返回）。
    _refreshDolbyVisionColorsUnsupported();
    if (unchanged) return;
    debugPrint(
      '[hdr] params primaries=${params.primaries} '
      'gamma=${params.gamma} matrix=${params.colormatrix} hdr=$hdr '
      'dolbyVision=$dolbyVision',
    );
    unawaited(_evaluateHdrOutput());
  }

  /// 按片源动态范围改写 Apple 的 `target-peak`（[resolveTextureHdrTargetPeakProperties]），
  /// 与已下发的一致时不动。用户在 mpv.conf 里自己写了 `target-peak` 的以它为准。
  Future<void> _syncHdrTargetPeak(bool sourceHdr) async {
    if (sourceHdr == _appliedTargetPeakSourceHdr) return;
    _appliedTargetPeakSourceHdr = sourceHdr;
    final Map<String, String> props = resolveTextureHdrTargetPeakProperties(
      sourceHdr: sourceHdr,
    );
    if (props.isEmpty) return;
    if (parseMpvConf(_mpvConfig.rawConf).containsKey('target-peak')) return;
    debugPrint('[hdr] apple target-peak sourceHdr=$sourceHdr $props');
    await _setMpvProperties(props);
  }

  /// 调用方（远端播放）按服务器元数据声明片源是否 DV P5 类；每次开片前设一次
  /// （本地文件传 false），在 `video-params` 到位时与 libmpv 的判断取或。
  void setSourceDolbyVisionHint(bool value) {
    _sourceDolbyVisionHint = value;
  }

  void _refreshDolbyVisionColorsUnsupported() {
    dolbyVisionColorsUnsupportedNotifier.value = dolbyVisionColorsUnsupported(
      isWindows: Platform.isWindows,
      isApplePlatform: Platform.isMacOS || Platform.isIOS,
      isAndroid: Platform.isAndroid,
      sourceDolbyVision: _hdrSourceIsDolbyVision,
    );
  }

  /// 排队一次重判（串行，见 [_hdrEvalChain]）。
  Future<void> _evaluateHdrOutput() {
    final Future<void> next = _hdrEvalChain.then(
      (_) => _evaluateHdrOutputNow(),
    );
    _hdrEvalChain = next.catchError((Object _) {});
    return next;
  }

  Future<void> _evaluateHdrOutputNow() async {
    if (!Platform.isWindows) return;
    final Player? player = _player;
    if (player == null) return;
    // 所有模式都现读：auto 用它判要不要输出 HDR，字幕层的 HDR 亮度归一（always 模式在
    // HDR 显示器上同样需要）用它的 SDR 白电平。
    final HdrDisplayInfo display = await _hdrChannel.displayInfo();
    if (!identical(_player, player)) return;
    hdrDisplayInfo.value = display;
    final bool displayHdr = display.isHdr;
    final bool want = shouldUseHdrOutput(
      isWindows: true,
      mode: _hdrOutputMode,
      displayHdr: displayHdr,
      sourceHdr: _hdrSourceIsHdr,
    );
    debugPrint(
      '[hdr] eval mode=${_hdrOutputMode.name} '
      'display=$displayHdr source=$_hdrSourceIsHdr '
      'dolbyVision=$_hdrSourceIsDolbyVision want=$want '
      'compositor=${hdrCompositorActive.value}',
    );
    // HDR lives inside Flutter's own swap chain (patched engine). When it cannot
    // be turned on the video simply stays an SDR texture (mpv tone-maps HDR);
    // Dolby Vision is reshaped by the texture renderer either way.
    final bool useCompositor =
        want &&
        !identical(_compositorTextureRefusedFor, player) &&
        await _isCompositorHdrSupported();
    if (!identical(_player, player)) return;
    if (useCompositor) {
      await _enterOrUpdateHdrCompositor(player, display);
    } else if (hdrCompositorActive.value) {
      await _exitHdrCompositor(player);
    }
  }

  Future<bool> _isCompositorHdrSupported() async {
    return _compositorHdrSupported ??= await _hdrChannel
        .compositorHdrSupported();
  }

  /// 进入（或按新显示器参数重下发）合成器内 HDR：引擎交换链 → 视频纹理 → mpv 目标。
  /// 任何一步做不到就整体撤回、按失败层级记住（[compositorHdrFallback]），留在 SDR。
  Future<void> _enterOrUpdateHdrCompositor(
    Player player,
    HdrDisplayInfo display,
  ) async {
    final CompositorHdrTarget target = compositorHdrTarget(display);
    if (hdrCompositorActive.value && target == _compositorTarget) return;
    final bool engineOn = await _hdrChannel.setCompositorHdrOutput(
      enabled: true,
      sdrWhiteNits: target.engineSdrWhiteNits,
    );
    if (!identical(_player, player)) return;
    final PlatformVideoController? platform = _videoController?.notifier.value;
    // The texture switches libmpv's render target in the same render-thread
    // step (see PlatformVideoController.setHdrOutput).
    final bool textureOn =
        engineOn &&
        platform != null &&
        await platform.setHdrOutput(
          enabled: true,
          referenceWhiteNits: target.referenceWhiteNits,
          targetPeakNits: target.targetPeakNits,
        );
    if (!identical(_player, player)) return;
    final CompositorHdrFallback? fallback = compositorHdrFallback(
      engineOn: engineOn,
      textureReady: platform != null,
      textureOn: textureOn,
    );
    if (fallback != null) {
      debugPrint(
        '[hdr-compositor] unavailable (engine=$engineOn '
        'texture=${platform == null ? 'not-ready' : textureOn}); '
        'staying on SDR output',
      );
      if (engineOn) {
        await _hdrChannel.setCompositorHdrOutput(
          enabled: false,
          sdrWhiteNits: kScRgbWhiteNits,
        );
      }
      if (!identical(_player, player)) return;
      switch (fallback) {
        case CompositorHdrFallback.engineUnsupported:
          _compositorHdrSupported = false;
        case CompositorHdrFallback.awaitTexture:
          // 纹理就绪的 listener 负责重判。这里再重判一次只会原样再进来：判据的输入
          // 一个都没变，于是引擎交换链被反复开 / 关直到纹理建好（每轮一次格式切换）。
          _retryCompositorWhenTextureReady(player);
          return;
        case CompositorHdrFallback.textureRefused:
          _compositorTextureRefusedFor = player;
      }
      // 记住失败后重判：判据现在排除了这一路，已激活的 HDR 会被正常退出到 SDR。
      unawaited(_evaluateHdrOutput());
      return;
    }
    final VideoPlayerController? previous = _hdrCompositorOwner;
    if (previous != null && !identical(previous, this)) {
      previous._releaseHdrCompositorOwnership();
    }
    _hdrCompositorOwner = this;
    _compositorTarget = target;
    hdrCompositorActive.value = true;
    notifyListeners();
    debugPrint('[hdr-compositor] enter $target');
  }

  /// 合成器 HDR 需要视频纹理（[PlatformVideoController]）在手；它还没建好时等它一次，
  /// 到位后重判 HDR 输出。只挂一次、到位即摘，换片（Player 变了）则不再重判。
  void _retryCompositorWhenTextureReady(Player player) {
    final VideoController? controller = _videoController;
    if (controller == null || identical(_compositorTextureAwaitedFor, player)) {
      return;
    }
    _compositorTextureAwaitedFor = player;
    late final VoidCallback listener;
    listener = () {
      if (controller.notifier.value == null) return;
      controller.notifier.removeListener(listener);
      if (identical(_compositorTextureAwaitedFor, player)) {
        _compositorTextureAwaitedFor = null;
      }
      if (identical(_player, player)) unawaited(_evaluateHdrOutput());
    };
    controller.notifier.addListener(listener);
  }

  Future<void> _exitHdrCompositor(Player player) async {
    await _videoController?.notifier.value?.setHdrOutput(
      enabled: false,
      referenceWhiteNits: kMpvReferenceWhiteNits,
      targetPeakNits: 0,
    );
    if (!identical(_player, player)) return;
    hdrCompositorActive.value = false;
    _compositorTarget = null;
    notifyListeners();
    if (identical(_hdrCompositorOwner, this)) {
      _hdrCompositorOwner = null;
      await _hdrChannel.setCompositorHdrOutput(
        enabled: false,
        sdrWhiteNits: kScRgbWhiteNits,
      );
    }
    debugPrint('[hdr-compositor] exit');
  }

  /// 被另一个控制器接管引擎 HDR：只清自己的位，引擎开关归新主人。
  void _releaseHdrCompositorOwnership() {
    hdrCompositorActive.value = false;
    notifyListeners();
  }

  /// 按 map **顺序**逐条下发 mpv 属性（[setMpvPropertiesInOrder]，被拒留痕后跳过）。
  Future<void> _setMpvProperties(Map<String, String> props) async {
    final Player? player = _player;
    if (player == null) return;
    await setMpvPropertiesInOrder(player, props);
  }

  /// 读一条 libmpv 字符串属性（[property]），best-effort：非 libmpv 后端（无
  /// `getProperty`）/ 属性不存在 / 抛异常时返回 `''`。与 [_mpvCommand]（写命令）/
  /// [applyMpvConfigToPlayer]（写属性）同范式，只是方向相反——读 `chapter-list`、
  /// `chapter` 等章节属性（TODO-424）。
  /// 播放器实际识别出的容器是不是 HLS（mpv `file-format`，lavf 的 demuxer 名；老版本
  /// 报 `hls,applehttp`）。制卡据此决定要不要给 ffmpeg 放开 HLS 分片扩展名检查——
  /// 在线源的播放列表常不带 `.m3u8` 后缀，看 URL 猜不准，播放器已经打开过它了。
  Future<bool> isHlsStream() async =>
      (await _getMpvProperty('file-format')).split(',').contains('hls');

  Future<String> _getMpvProperty(String property) async {
    final dynamic native = _player?.platform;
    if (native == null) return '';
    final Object? value = await _readMpvPropertyAsync(native, property);
    return value is String ? value : (value?.toString() ?? '');
  }

  /// 不阻塞 UI 线程地读一条 libmpv 属性（BUG-3507）：走 media_kit 补丁的
  /// `getPropertyAsync`（`mpv_get_property_async`，回包经事件循环到达），而不是同步
  /// `getProperty`——后者在 UI 线程上排 mpv 内核锁。周期采样一律走这里。读不到 /
  /// 播放器已销毁 / 非 libmpv 后端返回 null。
  Future<Object?> _readMpvPropertyAsync(dynamic native, String property) async {
    try {
      final Object? value = await native.getPropertyAsync(property);
      return value;
    } catch (_) {
      return null;
    }
  }

  /// 起 [networkReadBytesPerSecond] 的轮询：非网络流不采（值保持 null）。每次读完
  /// 都用 [_isCurrentLoad] 重校验——`getProperty` 是异步 FFI，换集 / 销毁后迟到的
  /// 样本不能写进新片的 notifier（与黑闪采样、章节读取同一条防 UAF 纪律）。
  void _startCacheSpeedSampling(Player player, int loadToken) {
    _stopCacheSpeedSampling();
    _seekStreamIsHls = false;
    _seekableRangesSnapshot = const <MpvSeekableRange>[];
    _appliedHrSeekDemuxerOffset = null;
    _hrSeekDemuxerOffsetGeneration++;
    if (!_sourceIsNetwork) return;
    // 「容器是不是 HLS」open 后才读得到，读到为止每拍试一次（见 [_seekStreamIsHls]）。
    bool formatKnown = false;
    _cacheSpeedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_cacheSpeedSampleInFlight) return;
      if (!_isCurrentLoad(player, loadToken)) return;
      _cacheSpeedSampleInFlight = true;
      unawaited(() async {
        try {
          final String raw = await _getMpvProperty('cache-speed');
          if (!_isCurrentLoad(player, loadToken)) return;
          final double? speed = double.tryParse(raw);
          if (speed != null) networkReadBytesPerSecond.value = speed;
          final String cacheRaw = await _getMpvProperty(
            'demuxer-cache-duration',
          );
          if (!_isCurrentLoad(player, loadToken)) return;
          final double? cached = double.tryParse(cacheRaw);
          if (cached != null) networkCacheSeconds.value = cached;
          // BUG-3618：HLS 往缓冲外 seek 要给 demuxer 前移量，判据要知道容器与缓冲段。
          if (!formatKnown) {
            final String format = await _getMpvProperty('file-format');
            if (!_isCurrentLoad(player, loadToken)) return;
            if (format.isNotEmpty) {
              formatKnown = true;
              _seekStreamIsHls = format.split(',').contains('hls');
            }
          }
          if (_seekStreamIsHls) {
            final String state = await _getMpvProperty('demuxer-cache-state');
            if (!_isCurrentLoad(player, loadToken)) return;
            _seekableRangesSnapshot = parseMpvSeekableRanges(state);
          }
        } finally {
          _cacheSpeedSampleInFlight = false;
        }
      }());
    });
  }

  void _stopCacheSpeedSampling() {
    _cacheSpeedTimer?.cancel();
    _cacheSpeedTimer = null;
    networkReadBytesPerSecond.value = null;
    networkCacheSeconds.value = null;
  }

  /// 当前视频的内封章节列表（TODO-424）；无章节 / 未 [load] 时为空。章节面板渲染用。
  List<VideoChapter> get chapters => List<VideoChapter>.unmodifiable(_chapters);

  /// 当前播放所在的章节下标（libmpv `chapter` 属性，0-based）；无章节 / 非 libmpv /
  /// 首章之前可能为负（章节面板据此高亮当前章；负/越界视为「无当前章」）。未 [load]
  /// 或解析失败时返回 null。
  Future<int?> currentChapterIndex() async {
    // 网页档没有 libmpv：章节来自站点数据（[setWebChapters]），按播放位置算。
    if (_webBackend) {
      final int? pos = positionMs;
      return pos == null ? null : chapterIndexForPosition(pos);
    }
    final String raw = await _getMpvProperty('chapter');
    if (raw.isEmpty) return null;
    return int.tryParse(raw.trim());
  }

  /// 从 libmpv 重新读取 `chapter-list` 填充 [_chapters]，读完 [notifyListeners]。
  ///
  /// 经 [_getMpvProperty] 整份读一次 `chapter-list`（JSON），交给纯函数
  /// [parseChapterListJson] 组装。仅 libmpv 后端；读不到时优雅降级成空列表，不影响
  /// 播放。无 [_player] 时清空并返回。[load] 末尾、换集后调用。
  Future<void> refreshChapters() async {
    final Player? player = _player;
    if (player == null) {
      if (_chapters.isNotEmpty) {
        _chapters = const <VideoChapter>[];
        notifyListeners();
      }
      return;
    }
    await _refreshChaptersForLoad(player, _loadToken);
  }

  /// 容器时长比音视频轨实际结束得晚时，把播放器总时长改成音视频的真末尾（见
  /// [VideoPlayableEndCorrection]：字幕轨比画面长的 mkv 进度条显示 23:39 / 24:02，
  /// 往 23:39 之后拖会直接 EOF 弹回最后一帧）。依据是容器逐轨统计标签，缺标签不修正。
  /// 蓝光导航会话的时长由盘上播放列表决定、网页后端没有 libmpv，都不参与。
  Future<void> _refreshPlayableEndForLoad(Player player, int loadToken) async {
    if (!_isCurrentLoad(player, loadToken)) return;
    if (_webBackend || isBlurayNavigationSession) return;
    final PlatformPlayer? platform = player.platform;
    if (platform == null) return;
    final String trackList = await _getMpvProperty('track-list');
    if (!_isCurrentLoad(player, loadToken)) return;
    final int? endMicros = playableEndMicrosFromTrackList(trackList);
    if (endMicros == null) return;
    _playableEndCorrection?.dispose();
    final Duration reported = platform.state.duration;
    _playableEndCorrection = VideoPlayableEndCorrection.attach(
      platform: platform,
      playableEnd: Duration(microseconds: endMicros),
    );
    if (_playableEndCorrection == null) return;
    videoDiag(
      VideoDiagCategory.video,
      VideoDiagLevel.info,
      'duration corrected to playable end: container='
      '${reported.inMilliseconds}ms playable=${endMicros ~/ 1000}ms '
      '(audio/video track DURATION tags)',
    );
    notifyListeners();
  }

  /// 播到 / seek 到 EOF 时记一行落点与时长（片尾 seek 落点诊断）：EOF 位置明显早于
  /// 时长就是「容器时长长于可解码末尾」，修正没生效（缺统计标签）时据此排查。
  void _logEndOfFile() {
    final Player? player = _player;
    if (player == null || _webBackend) return;
    final VideoPlayableEndCorrection? correction = _playableEndCorrection;
    final String container = correction != null && correction.active
        ? '${correction.reportedDuration.inMilliseconds}ms'
        : 'same';
    videoDiag(
      VideoDiagCategory.video,
      VideoDiagLevel.info,
      'eof: position=${player.state.position.inMilliseconds}ms '
      'duration=${player.state.duration.inMilliseconds}ms '
      'containerDuration=$container '
      'lastSeekTarget=${_lastSeekTargetForDiag ?? 'none'}',
    );
  }

  Future<void> _refreshChaptersForLoad(Player player, int loadToken) async {
    if (!_isCurrentLoad(player, loadToken)) return;
    // The disc VM can change titles inside this load. Only the currently bound
    // MPLS owns its chapter axis; an in-flight demux chapter read could be stale.
    if (isBlurayNavigationSession && _blurayChapters == null) return;
    // 蓝光：章节来自 MPLS 的 PlayListMark，不问 libmpv。EDL 拼接时 libmpv 会把每个
    // 分段的边界当成一章（分段是授权切割，不是章节），单段时它又只看得到 m2ts 里没
    // 有的容器章节——两种情况下 `chapter-list` 给的都不是这张盘的章节表。
    final List<Duration>? blurayChapters = _blurayChapters;
    if (blurayChapters != null) {
      _chapters = <VideoChapter>[
        for (int i = 0; i < blurayChapters.length; i++)
          VideoChapter(index: i, title: '', start: blurayChapters[i]),
      ];
      notifyListeners();
      return;
    }
    final String raw = await _getMpvProperty('chapter-list');
    if (!_isCurrentLoad(player, loadToken)) return; // 读取期间换片 / 销毁：丢弃。
    final List<VideoChapter> chapters = parseChapterListJson(raw);
    if (chapters.isEmpty) {
      if (_chapters.isNotEmpty) {
        _chapters = const <VideoChapter>[];
        notifyListeners();
      }
      return;
    }
    _chapters = chapters;
    notifyListeners();
  }

  /// 按播放位置 [posMs] 同步算出所在章节下标（TODO-424）：起点 <= 位置的最后一章。
  /// 无章节 / 早于首章起点时返回 -1（章节面板据此「无高亮」）。供 UI 不依赖异步
  /// libmpv `chapter` 读取就能高亮当前章。
  int chapterIndexForPosition(int posMs) =>
      chapterIndexForPositionIn(_chapters, posMs);

  /// 跳到第 [index] 章（TODO-424）：seek 到该章起点。[index] 越界 / 无章节 / 未
  /// [load] 时 no-op 安全。用 seek 而非写 `chapter` 属性——seek 走与「上/下一句」同一
  /// 条经过验证的路径（[seekMs]，含 clamp），章节起点是精确时间戳，无需关键帧前导余量。
  Future<void> seekToChapter(int index) async {
    if (index < 0 || index >= _chapters.length) return;
    await seekMs(_chapters[index].start.inMilliseconds);
  }

  /// 跳到下一章（TODO-424）：已在末章 / 无章节时 no-op。当前章取自 libmpv `chapter`，
  /// 落在首章之前（负）时前进到首章。
  Future<void> nextChapter() async {
    await _seekAdjacentChapter(forward: true);
  }

  /// 跳到上一章（TODO-424）：已在首章 / 无章节时 no-op。
  Future<void> previousChapter() async {
    await _seekAdjacentChapter(forward: false);
  }

  /// 上/下一章共用：读当前 `chapter` → [adjacentChapterIndex] 决策目标 → [seekToChapter]。
  Future<void> _seekAdjacentChapter({required bool forward}) async {
    if (_chapters.isEmpty) return;
    final int current = (await currentChapterIndex()) ?? -1;
    final int? target = adjacentChapterIndex(
      chapterCount: _chapters.length,
      currentIndex: current,
      forward: forward,
    );
    if (target == null) return;
    await seekToChapter(target);
  }

  /// 测试可见：直接注入章节列表（不依赖 libmpv），驱动章节面板 widget 测试。
  @visibleForTesting
  void debugSetChaptersForTesting(List<VideoChapter> chapters) {
    _chapters = List<VideoChapter>.of(chapters);
    notifyListeners();
  }

  /// 第 [cueIndex] 句是否该在句尾停：一次性 [replayCue] 的目标句，或「每句播完自动
  /// 暂停」开着时的每一句——但循环当前句开着时让位给循环（有限次数用完、循环关掉后
  /// 才轮到暂停）。
  bool _holdEnabledForCue(int cueIndex) =>
      _oneShotHoldCueIndex == cueIndex ||
      (_autoPauseAtCueEnd && !_loopCurrentCue.value);

  /// 消耗一次性 hold（仅当它正指向 [cueIndex]）。停下即用完，避免用户之后自然播回
  /// 同一句时被再停一次。
  void _consumeOneShotHold(int cueIndex) {
    if (_oneShotHoldCueIndex == cueIndex) _oneShotHoldCueIndex = null;
  }

  /// 句尾落进 gap（下一拍无 cue）的暂停路径。此刻 [_currentCueIndex] 仍是**刚结束
  /// 那句**（调用点在把它清成 -1 之前），故一次性 hold 按它判定并消耗。
  void _pauseForSubtitleEnd() {
    final int endedCueIndex = _currentCueIndex;
    if (!_holdEnabledForCue(endedCueIndex)) return;
    // 这句刚被相邻路径停过（[_pauseAndSeekForSubtitleEnd] 落点在句尾前，续播再落进 gap）：
    // 常开的自动暂停不能对同一句停第二次。一次性 hold 停过即消耗，本判定对它是空操作。
    if (_lastSubtitleEndPauseCueIndex == endedCueIndex) return;
    _lastSubtitleEndPauseCueIndex = endedCueIndex;
    _consumeOneShotHold(endedCueIndex);
    unawaited(_runSubtitleEndHold(_subtitleEndHoldPauseOverride ?? pause));
  }

  /// 「循环当前句」是否开着（Ix4j5SKUth，见 [_loopCurrentCue]）。
  bool get loopCurrentCue => _loopCurrentCue.value;

  /// 只在循环开关翻转时通知（画面上的循环标记订阅它，不必跟着每个位置 tick 重建）。
  ValueListenable<bool> get loopCurrentCueListenable => _loopCurrentCue;

  /// 开 / 关「循环当前句」。武装目标随播放位置一直在跟踪（与模式开关无关），所以
  /// 句中开启，这一句播完就开始回绕。
  void setLoopCurrentCue(bool enabled) {
    // 开 / 关都回到「无限」：有限次数只由 [startCueLoop] 显式给。
    final bool hadRepeats = _loopRepeatsRemaining != null;
    _loopRepeatsRemaining = null;
    _loopRepeatsChosen = null;
    if (_loopCurrentCue.value == enabled) {
      if (hadRepeats) notifyListeners();
      return;
    }
    _loopCurrentCue.value = enabled;
    notifyListeners();
  }

  /// 开始循环当前句：[times] <= 0 无限循环；n > 0 = 再回绕 n 次，之后继续往下播。
  /// 与 [setLoopCurrentCue] 是同一个循环机制（模式 + 武装），只多一个次数。
  ///
  /// 命名说明：`loopCurrentCue` 已是 bool getter，同名方法不合法，故叫 `startCueLoop`。
  void startCueLoop({int times = 0}) {
    final int? repeats = times > 0 ? times : null;
    if (_loopCurrentCue.value && _loopRepeatsRemaining == repeats) return;
    _loopRepeatsRemaining = repeats;
    _loopRepeatsChosen = repeats;
    _loopCurrentCue.value = true;
    notifyListeners();
  }

  /// 停止循环当前句（等价 `setLoopCurrentCue(false)`）。
  void stopCueLoop() => setLoopCurrentCue(false);

  /// 有限次数循环还要回绕的次数；null = 无限循环或循环没开。
  int? get loopRepeatsRemaining =>
      _loopCurrentCue.value ? _loopRepeatsRemaining : null;

  /// 当前有限次数循环的 N（[startCueLoop] 的 `times`）；null = 无限循环或循环没开。
  int? get loopRepeatTimes => _loopCurrentCue.value ? _loopRepeatsChosen : null;

  /// 句尾回绕一次的记账（调用方随后回绕）：无限循环不记；有限次数减一，减到 0 的这次
  /// 回绕就是最后一遍，同时关掉循环模式。
  void _consumeLoopRepeat() {
    final int? left = _loopRepeatsRemaining;
    if (left == null) return;
    if (left <= 1) {
      setLoopCurrentCue(false);
      return;
    }
    _loopRepeatsRemaining = left - 1;
    notifyListeners();
  }

  /// 「每句播完自动暂停」是否开着。
  bool get autoPauseAtCueEnd => _autoPauseAtCueEnd;

  /// 开 / 关「每句播完自动暂停」。停下时进度落在本句尾（[_pauseAndSeekForSubtitleEnd]），
  /// 继续播放会自然越过、走到下一句句尾再停。
  void setAutoPauseAtCueEnd(bool enabled) {
    if (_autoPauseAtCueEnd == enabled) return;
    _autoPauseAtCueEnd = enabled;
    _lastSubtitleEndPauseCueIndex = null;
    notifyListeners();
  }

  /// 重播当前句并在句尾暂停（[replayCue] 的一次性 hold）。句间空隙里没有当前句时取
  /// 位置之前最近的一句；早于首句取首句。无字幕时 no-op。
  @startsPlayback
  Future<void> replayCurrentCueThenPause() async {
    if (_cues.isEmpty) return;
    int index = _currentCueIndex;
    if (index < 0 || index >= _cues.length) {
      // 汇点：按位置取句。
      final int effectiveMs = effectiveSubtitlePositionMs(
        resumePositionMs?.sinkMs ?? 0,
        _delayMs,
      );
      index = 0;
      for (int i = 0; i < _cues.length; i++) {
        if (_cues[i].startMs > effectiveMs) break;
        index = i;
      }
    }
    await replayCue(_cues[index]);
  }

  /// A-B 循环起点（播放器轴）；null = 未标。
  Duration? get abLoopA {
    final int? a = _abLoopAMs;
    return a == null ? null : Duration(milliseconds: a);
  }

  /// A-B 循环终点（播放器轴）；null = 未标（只有 A 时尚未开始循环）。
  Duration? get abLoopB {
    final int? b = _abLoopBMs;
    return b == null ? null : Duration(milliseconds: b);
  }

  /// A、B 都已标、正在循环。
  bool get abLoopActive => _abLoopAMs != null && _abLoopBMs != null;

  /// A-B 循环三态切换：无端点 → 在当前位置标 A；只有 A → 标 B 开始循环（B 不晚于 A 时
  /// 忽略、仍等 B）；A、B 都有 → 清除。返回状态是否改变。
  bool toggleAbLoop() {
    if (_abLoopAMs == null) return setAbLoopA();
    if (_abLoopBMs == null) return setAbLoopB();
    return clearAbLoop();
  }

  /// 把用户此刻所在的位置记下来以后再用（播放器轴毫秒）：A-B 端点、制卡试听的归位点。
  /// 有未落地的 seek 取它的目标（见 [resumePositionMs]）；无位置时为 null。
  // 汇点：记下的位置。
  int? _rememberedPositionMs() => resumePositionMs?.sinkMs;

  /// 在当前位置标 A（清掉旧 B，重新等 B）。无位置时返回 false。
  bool setAbLoopA() {
    final int? now = _rememberedPositionMs();
    if (now == null) return false;
    _abLoopAMs = now;
    _abLoopBMs = null;
    _abLoopArmed = false;
    notifyListeners();
    return true;
  }

  /// 在当前位置标 B 并开始循环。没有 A、无位置或 B 不晚于 A 时返回 false。
  bool setAbLoopB() {
    final int? a = _abLoopAMs;
    final int? now = _rememberedPositionMs();
    if (a == null || now == null || now <= a) return false;
    _abLoopBMs = now;
    // 此刻就在 [A, B) 的尾部：直接武装，下一拍越过 B 即回绕。
    _abLoopArmed = true;
    notifyListeners();
    return true;
  }

  /// 清除 A-B 循环。本来就没有端点时返回 false。
  bool clearAbLoop() {
    if (_abLoopAMs == null && _abLoopBMs == null) return false;
    _resetAbLoop();
    notifyListeners();
    return true;
  }

  void _resetAbLoop() {
    _abLoopAMs = null;
    _abLoopBMs = null;
    _abLoopArmed = false;
  }

  /// A-B 回绕判定（位置 tick 里，与句尾判定同一个时钟、用调和过 seek 在途的位置）。
  /// 返回 true = 本拍已回绕，调用方不再同步这拍的字幕（[seekMs] 会按 A 权威同步）。
  bool _maybeWrapAbLoop(int positionMs) {
    final int? a = _abLoopAMs;
    final int? b = _abLoopBMs;
    if (a == null || b == null) return false;
    if (positionMs >= a && positionMs < b) {
      _abLoopArmed = true;
      return false;
    }
    if (!_abLoopArmed || positionMs < b) return false;
    if (!_isPlayingForSubtitleEnd()) return false;
    _abLoopArmed = false;
    unawaited(_runSubtitleEndHold(() => seekMs(a)));
    return true;
  }

  /// 武装的那句正被**播放中**越过句尾（[_loopArmedCueIndex] 只在位置落在句内时置、
  /// 显式 seek 即撤，故这里不会把 seek 跳走误判成播完）。
  bool _shouldLoopCurrentCue(int effectiveMs) {
    if (!_loopCurrentCue.value) return false;
    final int current = _currentCueIndex;
    if (current < 0 || current >= _cues.length) return false;
    if (_loopArmedCueIndex != current) return false;
    if (_holdEnabledForCue(current)) return false;
    if (effectiveMs <= _cues[current].endMs) return false;
    return _isPlayingForSubtitleEnd();
  }

  /// 回到 [cue] 句首接着播。走 [skipToCue]（前导余量 + cue-snap 与跳句同一套），
  /// 以「自动」身份登记，不计入遥控修订号（与句尾自动停下同口径）。
  void _rewindLoopCue(AudioCue cue) {
    unawaited(_runSubtitleEndHold(() => skipToCue(cue)));
  }

  bool _shouldHoldAtSubtitleEnd(int nextCueIndex, int effectiveMs) {
    if (nextCueIndex < 0) return false;
    if (_currentCueIndex < 0 || _currentCueIndex >= _cues.length) {
      return false;
    }
    if (!_holdEnabledForCue(_currentCueIndex)) return false;
    if (nextCueIndex == _currentCueIndex) return false;
    if (_subtitleEndHoldSupersededByJump(_currentCueIndex)) return false;
    final AudioCue cue = _cues[_currentCueIndex];
    if (effectiveMs <= cue.endMs) return false;
    if (_lastSubtitleEndPauseCueIndex == _currentCueIndex) return false;
    return _isPlayingForSubtitleEnd();
  }

  /// 主动跳句（[skipToCue]）在途、目标是**别的句**时，[cueIndex] 的句尾暂停让位
  /// （mKqIAxIvZA）：位置越过它的句尾是跳句造成的，不是这句自然播完。与
  /// [_voidSubtitleEndHoldOfDepartedCue] 互补——后者在 seek 下发时记一次，可被 seek
  /// 在途读到的旧位置（仍在旧句句尾之前）重新武装；本判定只要快照还在就一直生效。
  bool _subtitleEndHoldSupersededByJump(int cueIndex) {
    final int? target = _seekTargetCueIndex;
    return target != null && target != cueIndex;
  }

  /// 句尾暂停落回的位置（cue 时间轴）：句尾**之前** [kSubtitleEndHoldLeadMs]，不早于句首。
  ///
  /// mKqIAxIvZA：旧落点是 `endMs` 整点。相邻字幕首尾相接时这一点就是下一句的起点
  /// （[JsonAlignmentParser.findCueIndex] 精确命中 startMs 返回下一句），停下来屏幕上
  /// 已经是下一句；hr-seek 落到的帧 pts 还会再往后偏不到一帧。提前一点停，画面与字幕都还
  /// 在本句里。
  @visibleForTesting
  static int subtitleEndHoldLandingMs(AudioCue cue) {
    final int landing = cue.endMs - kSubtitleEndHoldLeadMs;
    return landing < cue.startMs ? cue.startMs : landing;
  }

  /// 见 [subtitleEndHoldLandingMs]：大于低帧率片源的一帧（24fps ≈ 42ms），
  /// 落点帧的时间戳不会越过句尾。
  static const int kSubtitleEndHoldLeadMs = 100;

  /// 位置低于句尾落点多少才算「回到这句里面了」、重新武装句尾暂停
  /// （[_rearmSubtitleEndPauseIfNeeded]）。吸收落点回报的毫秒取整误差：停在落点上
  /// 读到早 1ms 的位置不能被当成往回跳，否则续播又在同一句尾停一次。
  static const int _subtitleEndHoldRearmSlackMs = 20;

  bool _isPlayingForSubtitleEnd() {
    final bool Function()? override = _subtitleEndHoldIsPlayingOverride;
    if (override != null) return override();
    final Player? player = _player;
    if (player == null) return true;
    return player.state.playing;
  }

  void _pauseAndSeekForSubtitleEnd(AudioCue cue, int cueIndex) {
    _lastSubtitleEndPauseCueIndex = cueIndex;
    _consumeOneShotHold(cueIndex);
    unawaited(() async {
      await _runSubtitleEndHold(_subtitleEndHoldPauseOverride ?? pause);
      final Future<void> Function(int positionMs) seekToEnd =
          _subtitleEndHoldSeekOverride ?? seekMs;
      await _runSubtitleEndHold(
        () => seekToEnd(
          cueSeekTargetMs(
            cueStartMs: subtitleEndHoldLandingMs(cue),
            delayMs: _delayMs,
          ),
        ),
      );
    }());
  }

  void _rearmSubtitleEndPauseIfNeeded(int effectiveMs) {
    final int? pausedCueIndex = _lastSubtitleEndPauseCueIndex;
    if (pausedCueIndex == null) return;
    if (pausedCueIndex < 0 || pausedCueIndex >= _cues.length) {
      _lastSubtitleEndPauseCueIndex = null;
      return;
    }
    // 门槛对齐句尾暂停的落点（[subtitleEndHoldLandingMs]）：停在落点上不能自己把自己
    // 重新武装，否则续播又在同一句尾停一次。
    if (effectiveMs <
        subtitleEndHoldLandingMs(_cues[pausedCueIndex]) -
            _subtitleEndHoldRearmSlackMs) {
      _lastSubtitleEndPauseCueIndex = null;
    }
  }

  /// 切换播放/暂停（未 load 时 no-op 安全）。与 [playOrPause] 同一条路径，
  /// 让播放控制修订号只在一处递增。
  @startsPlayback
  Future<void> togglePlayPause() => playOrPause();

  /// seek 到指定毫秒位置（未 load 时 no-op 安全）。
  ///
  /// **「主动跳转目标」快照的统一清除点（TODO-565 复核退回的必修项）。** 经本方法的
  /// 每一次 seek 都先清快照：章节跳转（[seekToChapter]）、相对 seek（[seekRelative]）、
  /// 收藏句直接跳转（页面层 `seekMs`）都汇于此（[seekMs] / [_rawSeekMs] 开头都调
  /// [_clearSeekTargetSnap]），落地前用户跳更早句不再被旧 [skipToCue] 目标误 snap 回去。
  /// **唯一例外是 [skipToCue] 自己**——它要在本 seek **之后**才置快照+宽限，故先调
  /// [_rawSeekMs]（在这里把上一个快照清掉）、再置自己的快照，绝不会被本清除点自清
  /// （见 [skipToCue] 注释）。进度条拖动经 media_kit 内部 `player.seek`
  /// 绕过本方法，由页面层 [clearSeekTargetSnap] 单独清（media_kit seek bar 不暴露回调）。
  ///
  /// 除清快照外，本方法还给普通 seek 挂「在途保护」（[_seekTracker] 的 [SeekKind.plain]）：
  /// 一发 seek 就按目标位置**权威同步一次字幕**（不等滞后的 player position），字幕即时反映
  /// 跳转目的地（gap 则立即消失），随后 tick 经 [SeekTracker.reconcile] 抑制旧 position 的瞬态回跳，
  /// 修「±秒跳转到 gap 后旧字幕不消失」（尤其暂停重听时）。[skipToCue] 自带 cue-snap，走
  /// [_rawSeekMs] 不吃本保护，避免权威同步先把目标清成 preRoll gap、下一拍才 snap 回而闪烁。
  Future<void> seekMs(int positionMs) async {
    final int clampedMs = positionMs.clamp(0, 1 << 30);
    _clearSeekTargetSnap();
    // 用户主动改变播放位置 = 放弃「只播这一句就停」的意图（[_oneShotHoldCueIndex]）。
    _oneShotHoldCueIndex = null;
    _endPlayRange(RangePlaybackEnd.interrupted);
    final SeekRequest? request = _noteSeekIssued(clampedMs, SeekKind.plain);
    // 权威同步：直接按目标位置算一次字幕（不经 tick 的位置调和），gap 则立即清空。
    _syncCueForPosition(clampedMs, persistPosition: false);
    _applyHrSeekDemuxerOffsetFor(clampedMs);
    await _awaitSeekDispatch(
      request,
      _player?.seek(Duration(milliseconds: clampedMs)),
    );
  }

  /// 直发 player seek（只清「主动跳转目标」快照，**不**置普通 seek 在途保护）——[skipToCue]
  /// 专用：它自带 [_seekTargetCueIndex] 快照抑制在途 lag，且需要本清除点先清上一次快照、再由
  /// 自己在 seek **之后**置新快照（见 [skipToCue] / [_clearSeekTargetSnap] 注释）。若改走会置
  /// 在途保护的 [seekMs]，seek 前的权威同步会先把目标句清成 preRoll 落点的 gap、下一拍才随
  /// 快照 snap 回目标，凭空多一次闪烁。
  Future<void> _rawSeekMs(int positionMs) async {
    _clearSeekTargetSnap();
    // 同 [seekMs]：跳到别的句（[skipToCue]）即放弃上一次「只播这一句就停」。
    // [replayCue] 是唯一例外——它在本方法**之后**才置自己的一次性 hold，与
    // [skipToCue] 置 [_seekTargetCueIndex] 的顺序契约完全同构，故不会被自清。
    _oneShotHoldCueIndex = null;
    _endPlayRange(RangePlaybackEnd.interrupted);
    final int clampedMs = positionMs.clamp(0, 1 << 30);
    final SeekRequest? request = _noteSeekIssued(clampedMs, SeekKind.cue);
    _applyHrSeekDemuxerOffsetFor(clampedMs);
    await _awaitSeekDispatch(
      request,
      _player?.seek(Duration(milliseconds: clampedMs)),
    );
  }

  /// 相对当前位置 seek（±[deltaMs]，如 ±10 秒），clamp 到 [0, duration]。
  /// 未 load（无位置）时 no-op 安全。
  Future<void> seekRelative(int deltaMs) async {
    // 用户主动相对 seek 是「离开当前跳转目标」的明确意图：立刻作废主动跳转快照 + 在途
    // seek 宽限，让下个 tick 按真实位置纯推导高亮，不被旧 [skipToCue] 目标误 snap
    // （TODO-565：手动 seek 与 skipToCue 不同路径，手动 seek 仍能清快照）。
    // 显式清此处**仍必要**：[positionMs] 为 null 时下面提前 return、走不到 [seekMs] 的
    // 统一清除点，靠这一句保证无 position（未 load）时快照也被清；有 position 时与
    // [seekMs] 的清除二次重叠、无害幂等。
    _clearSeekTargetSnap();
    // 基准取 [resumePositionMs]（有未落地的 seek 取其目标）而不是 [positionMs]（BUG-2731
    // 后续）：远端流上一次 seek 还在缓冲时 player 位置仍是 seek 前的旧值，按它算会让
    // 连按两次 ±10 秒只剩一次位移——第二次把第一次抹掉。
    // 汇点：相对 seek 的目标（发给播放器的命令）。
    final int? pos = resumePositionMs?.sinkMs;
    if (pos == null) return;
    await seekMs(clampSeekTargetMs(pos, deltaMs, durationMs));
  }

  /// 纯函数：相对 seek 目标 clamp 到 [0, duration]（duration 未知时只保证 >=0）。
  /// 抽出便于单测（[seekRelative] 本身需真实 player 无法纯测）。
  static int clampSeekTargetMs(int posMs, int deltaMs, int? durationMs) {
    final int target = posMs + deltaMs;
    if (target < 0) return 0;
    if (durationMs != null && durationMs > 0 && target > durationMs) {
      return durationMs;
    }
    return target;
  }

  /// 设置播放倍速（未 load 时也记下 [_lastSpeed]，下次 load 不丢）。
  Future<void> setSpeed(double rate) async {
    _lastSpeed = rate;
    await _syncAudioSpdif();
    await _player?.setRate(rate);
  }

  /// 设置可听音量（0..[maxVolume]）。写非零音量即解除静音（「从静音加音量 = 从 0 起音」
  /// 的合理语义）。**只写音量目标 [_lastVolume]，绝不碰 [_volumeBeforeMute]**——
  /// 静音期间调音量不污染「静音前音量」，取消静音仍回到确定值。
  Future<void> setVolume(double value) async {
    _lastVolume = value.clamp(0.0, maxVolume).toDouble();
    if (_lastVolume > 0) _muted = false;
    await _syncAudioSpdif();
    await _player?.setVolume(_lastVolume);
  }

  /// 在当前**有效输出音量**（静音时为 0，否则为 [volume]）基础上增减 [delta] 并
  /// clamp 到 0..[maxVolume]，写穿 player，返回**确定的新音量**供 UI 直接刷新显示/OSD，
  /// 不必再去读异步滞后的 [volume]。从静音态加音量会经 [setVolume] 解除静音、从 0 起音。
  Future<double> adjustVolume(double delta) async {
    final double base = _muted ? 0.0 : volume;
    final double next = (base + delta).clamp(0.0, maxVolume).toDouble();
    await setVolume(next);
    return next;
  }

  /// 切换静音，返回**取消静音后的有效目标音量**（静音返回 0，取消静音返回静音前音量），
  /// 供 UI 直接据此刷新图标/滑条/OSD——不再读异步滞后的 [volume]（取消静音那一帧
  /// libmpv 的 `state.volume` 仍是 0，读它会让显示停在 0，恢复不了，正是 TODO-433 bug2）。
  ///
  /// 进入静音：把当前真实可听音量快照进 [_volumeBeforeMute]（优先用 player 已生效的
  /// `state.volume>0`，否则回退最近请求的 [_lastVolume]），置 [_muted]，把 player 音量
  /// 压 0。**直接 `_player.setVolume(0)` 而非走 [setVolume(0)]**——后者会把音量目标
  /// [_lastVolume] 也改成 0，污染取消静音的恢复值。
  /// 取消静音：把 player 音量恢复到 [_volumeBeforeMute]，并经 [setVolume] 让音量目标
  /// 与静音态一致回到该值。
  Future<double> toggleMute() async {
    if (_muted) {
      // 取消静音：恢复到静音前音量（setVolume 内部会清 _muted）。
      await setVolume(_volumeBeforeMute);
      return _volumeBeforeMute;
    }
    // 进入静音：先快照当前可听音量，再压 0。
    final double live = _player?.state.volume ?? _lastVolume;
    _volumeBeforeMute = (live > 0 ? live : _lastVolume)
        .clamp(0.0, maxVolume)
        .toDouble();
    _muted = true;
    await _syncAudioSpdif();
    await _player?.setVolume(0.0);
    return 0.0;
  }

  /// 句子跳转（上/下一句）的前导余量（毫秒）。
  ///
  /// media_kit / libmpv 的 [Player.seek] **不是帧精确**的：请求 seek 到某毫秒位置后，
  /// 播放器会把落点吸附到最近的可解码点（关键帧），而吸附**几乎总落在请求位置之后**
  /// 几十到几百毫秒。结果：按「上/下一句」精确 seek 到 `cue.startMs` 时，真正落点已
  /// 越过句首，听到的句子开头被吃掉 0.x 秒（BUG-259）。
  ///
  /// 修法是请求 seek 到 `cueStartMs - 前导余量`，让关键帧吸附后的实际落点回到句首或
  /// 略前，吸收吸附幅度。取 180ms 作经验值：足够吸收常见容器的关键帧间隔尾差，又不至于
  /// 大到把整句开头之前一大段静音/上一句尾巴也带进来；并由 [cueSeekTargetMs] 的「不早于
  /// 上一句起点」下界兜住，确保再大的余量也不会串到前一句。真机若仍偏，调此常量即可。
  static const int kCueSeekPreRollMs = 180;

  /// 跳到指定 cue 的起始位置。
  ///
  /// 用 [kCueSeekPreRollMs] 前导余量吸收 media_kit 关键帧吸附（BUG-259），并把下界
  /// 钳到「上一句起点」以免余量过大串回前一句。上一句起点经 [_prevCueStartMsBefore]
  /// 在升序 [_cues] 上二分求得（无上一句时为 null）。
  Future<void> skipToCue(AudioCue cue) async {
    // 解析目标下标（TODO-565）：seek 落点因 preRoll 偏到目标句之前，落地后那一瞬 position
    // 反推会判成上一句，靠这个快照让 [_syncCueForPosition] 在 preRoll 引导窗口内把高亮
    // snap 回目标句，消除「点第 N 行高亮 N-1」。解析不到下标（cue 不在 _cues）时为 null，
    // 退回纯位置推导。**在 seek 之前先算好**，避免下面 await 期间 _cues 被异步改写。
    final int? targetIndex = _resolveCueIndex(cue);
    // **顺序关键（TODO-565 复核退回的必修项）**：先 await [_rawSeekMs] 发出 seek——它开头
    // 会把**上一个**主动跳转快照清掉（统一清除点），故本句快照必须在它**之后**才置，否则会被
    // 自清成 off-by-one 又复发。await 与同步置快照在单线程事件循环里对后续 tick 等价可见
    // （tick 不会插在 await 与置快照之间读到半截状态）。用 [_rawSeekMs] 而非 [seekMs]：后者
    // 会挂普通 seek 在途保护 + 权威同步，与本路径自带的 cue-snap 抑制重复且会引入闪烁。
    final int landingMs = cueSeekTargetMs(
      cueStartMs: cue.startMs,
      delayMs: _delayMs,
      preRollMs: kCueSeekPreRollMs,
      prevCueStartMs: _prevCueStartMsBefore(cue.startMs),
    ).clamp(0, 1 << 30);
    // [_rawSeekMs] 的同步前缀已清掉上一个快照并登记了在途记录；本句快照紧跟着同步置上，
    // 不等命令下发返回——落地事件可能先于 `player.seek` 的 Future 回来，那时快照必须已经
    // 在（否则落地那一刻按 preRoll 落点反推成上一句）。seek 在途期间快照一直保留
    // （[_applySeekTargetSnap]），后端说落地后才按几何清，stale tick 清不掉它。
    final Future<void> seek = _rawSeekMs(landingMs);
    _seekTargetCueIndex = targetIndex;
    await seek;
  }

  /// 重播 [cue]：跳回句首并播放，**播到该句结尾自动暂停**（一次性）。
  ///
  /// 供查词浮层顶栏「重播本句」使用（听不清就地重听，不必手动倒回再按暂停）。
  ///
  /// 与 [skipToCue] 的差别只有两点：本方法会**主动起播**，并给这一句挂一次性
  /// [_oneShotHoldCueIndex]。句尾停下的判定、落点与防重复停走同一套句尾判定
  /// （[_shouldHoldAtSubtitleEnd] / [_pauseAndSeekForSubtitleEnd]），因此倍速、
  /// 字幕延迟（[_delayMs]）、关键帧吸附、seek 在途 lag 全部自动吃到同一份处理——
  /// **不是**在 UI 层按 `endMs - startMs` 起个定时器等句长（那种做法会被倍速、缓冲、
  /// 用户中途 seek 逐一打穿）。
  ///
  /// 一次性 hold 的作废由 [seekMs] / [_rawSeekMs] / [setCues] 负责：用户中途拖进度、
  /// 跳去别的句或换片，都立刻放弃「停在本句尾」的意图。
  ///
  /// [until] 非空时从 [cue] 句首一直播到 [until] 句尾才停（制卡「调整上下文」试听
  /// 多句合并区间用）：一次性 hold 挂在 [until] 上，中间各句照常走过。
  @startsPlayback
  Future<void> replayCue(AudioCue cue, {AudioCue? until}) async {
    // 先 seek（内部 [_rawSeekMs] 会清掉上一次的一次性 hold），再置本次目标——顺序与
    // [skipToCue] 置 [_seekTargetCueIndex] 同构，故绝不会被自清。
    await skipToCue(cue);
    final int? targetIndex = _resolveCueIndex(until ?? cue);
    if (targetIndex != null) {
      _oneShotHoldCueIndex = targetIndex;
      // 这一句可能刚被上一次重播停过。不清防重复记号的话，重播到句尾会被
      // [_shouldHoldAtSubtitleEnd] 的「停过就不再停」挡掉、直接播进下一句。
      _lastSubtitleEndPauseCueIndex = null;
    }
    // targetIndex == null（目标不在当前 cue 列表，换轨/换片竞态）：仍已 seek 到位，
    // 但没有可挂 hold 的下标，退化成「跳过去接着播」，不静默假装能停。
    // 两条分支共用同一个起播出口——分头调 play 会让退化路径绕开测试注入、也埋下
    // 「以后只改一处」的隐患。
    await (_replayPlayOverride ?? _startPlayback).call();
  }

  /// 测试可见：当前一次性「只播这一句就停」目标下标（[_oneShotHoldCueIndex]）。
  @visibleForTesting
  int? get debugOneShotHoldCueIndex => _oneShotHoldCueIndex;

  /// 从播放器轴 [startMs] 播到 [endMs]（毫秒）后自动暂停（一次性）。
  ///
  /// 高级制卡「句子音频」试听用：放的必须是**写进卡片的那段**（含首尾留白、A/V 偏移与
  /// 用户的起止微调，见 [_oneShotHoldUntilMs]），而 [replayCue] 只能停在 cue 边界。
  /// 顺序与 [replayCue] 同构：先 [seekMs]（它会作废上一次的一次性 hold），再挂本次
  /// 终点，再起播。用户中途 seek / 换片即放弃；[stopPlayRange] 显式停止。
  ///
  /// 起播后即返回一个 [RangePlayback]：这段播到终点（或媒体播完）时以
  /// [RangePlaybackEnd.reachedEnd] 完成，被 seek / 换片 / [stopPlayRange] / 下一次
  /// [playRangeMs] / [dispose] 作废时以 [RangePlaybackEnd.interrupted] 完成。调用方
  /// 的「正在试听」状态必须跟它走（FDN66-xurt）。空区间返回已结束的句柄、不起播；等 seek
  /// 的时候就被作废了（见 [_playRangeGeneration]）同样返回 interrupted、不起播。
  @startsPlayback
  Future<RangePlayback> playRangeMs(int startMs, int endMs) async {
    if (endMs <= startMs) {
      return RangePlayback.ended(RangePlaybackEnd.reachedEnd);
    }
    // seekMs 经 [_endPlayRange] 把上一段（若还在）以 interrupted 收尾。
    final Future<void> seek = seekMs(startMs);
    final int generation = _playRangeGeneration;
    await seek;
    if (generation != _playRangeGeneration) {
      return RangePlayback.ended(RangePlaybackEnd.interrupted);
    }
    final RangePlayback playback = RangePlayback();
    _oneShotHoldUntilMs = endMs;
    _playRange = playback;
    await (_replayPlayOverride ?? _startPlayback).call();
    return playback;
  }

  /// 制卡试听：借用播放头放 [startMs]–[endMs]（[playRangeMs]），观看进度另记
  /// （[_previewReturnMs]），与选中的区间、试听放到哪互不相干。可以连着试听多次，全部结束后
  /// 调一次 [endRangePreview] 放回去。
  ///
  /// 借走前在播的要不要续播不归这里：调用方用 `PlaybackHoldReason.dialog` 按住再放手。
  @startsPlayback
  Future<RangePlayback> previewRangeMs(int startMs, int endMs) {
    if (endMs > startMs) {
      _previewReturnMs ??= _rememberedPositionMs();
    }
    _previewSeekIssuing = true;
    try {
      // 异步函数的同步前缀就登记了那次 seek，标志不跨 await。
      return playRangeMs(startMs, endMs);
    } finally {
      _previewSeekIssuing = false;
    }
  }

  /// 试听全部结束（对话框导出或关闭）：停下试听，播放头放回借走前的位置并保持暂停；期间用户
  /// 自己定位过的保留在用户定位的地方。
  Future<void> endRangePreview() async {
    final int? returnMs = _previewReturnMs;
    _previewReturnMs = null;
    final Future<void> stop = stopPlayRange();
    final int generation = _playRangeGeneration;
    await stop;
    // 等暂停的时候用户又定位 / 换片了：不抢。
    if (returnMs == null || generation != _playRangeGeneration) return;
    await seekMs(returnMs);
  }

  /// 停止 [playRangeMs] 起的试听：作废终点并暂停。只 pause 不作废的话，用户之后自然
  /// 续播会在那个旧终点被莫名停一次。
  Future<void> stopPlayRange() async {
    _endPlayRange(RangePlaybackEnd.interrupted);
    await pause();
  }

  /// 测试可见：当前一次性「播到这一毫秒就停」的终点（[_oneShotHoldUntilMs]）。
  @visibleForTesting
  int? get debugPlayRangeUntilMs => _oneShotHoldUntilMs;

  /// 容器声明的帧率（mpv `container-fps`）；非 libmpv / 未 [load] / 读不到时 null。
  /// 高级制卡逐帧挪动封面帧的步长据此换算（见 `videoFrameStepMsForFps`）。
  Future<double?> containerFps() async {
    final double? fps = double.tryParse(
      (await _getMpvProperty('container-fps')).trim(),
    );
    return fps == null || !fps.isFinite || fps <= 0 ? null : fps;
  }

  /// 升序 cue 列表上按 `startMs` 二分求分界下标（要求 [cues] 已按 startMs 升序）：
  /// - [inclusive] 为 false：lower bound——返回首个 `startMs >= value` 的下标；
  /// - [inclusive] 为 true：upper bound——返回首个 `startMs > value` 的下标
  ///   （即「起点 <= value」的条数）。
  /// 全部更小 / 全部更大时相应返回 `cues.length` / 0。此前 [_resolveCueIndex] /
  /// [_prevCueStartMsBefore] / [prevCueIndexFor] gap 分支 / [_floorCueIndexByPosition]
  /// 各内联一份同形 `while (lo < hi)` 二分（仅比较符不同），收敛于此；各点的边界语义
  /// （首个 >= / 最后一个 < / 最后一个 <=）由调用方对返回值加减与判空表达。
  static int _cueStartMsBinaryBound(
    List<AudioCue> cues,
    int value, {
    required bool inclusive,
  }) {
    int lo = 0;
    int hi = cues.length;
    while (lo < hi) {
      final int mid = (lo + hi) >>> 1;
      final int startMs = cues[mid].startMs;
      if (inclusive ? startMs <= value : startMs < value) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// 求 [cue] 在升序 [_cues] 中的下标；优先按对象同一性（面板/导航传的就是 _cues 元素），
  /// 退而按 `startMs` 二分（防御性，cue 是等价副本时）。找不到返回 null。
  int? _resolveCueIndex(AudioCue cue) {
    final int direct = _cues.indexOf(cue);
    if (direct >= 0) return direct;
    // lower bound（首个 startMs >= cue.startMs），起点相等才算命中。
    final int lo = _cueStartMsBinaryBound(_cues, cue.startMs, inclusive: false);
    if (lo < _cues.length && _cues[lo].startMs == cue.startMs) return lo;
    return null;
  }

  /// 在升序 [_cues] 上求「起点严格早于 [cueStartMs] 的最后一条」的起点（即上一句起点）；
  /// 无更早的 cue 时返回 null。供 [skipToCue] 钳前导余量下界，避免 seek 串回前一句。
  int? _prevCueStartMsBefore(int cueStartMs) {
    // lower bound 左侧即「起点严格 < cueStartMs」的全部 cue，取其最后一条的起点。
    final int lo = _cueStartMsBinaryBound(_cues, cueStartMs, inclusive: false);
    return lo == 0 ? null : _cues[lo - 1].startMs;
  }

  /// 把 cue 时间轴上的目标点反算回播放器 seek 时间轴。
  ///
  /// cue 命中使用 [effectiveSubtitlePositionMs]：`effective = playerPos - delay`。
  /// 因此跳到某个 cue 起点/终点时必须做逆变换：`playerPos = cueTime + delay`。
  ///
  /// [preRollMs]：句子跳转的前导余量（>=0），在 cue 时间轴上把目标点往**前**移，吸收
  /// media_kit 关键帧吸附把落点推到句首之后的偏差（BUG-259）。默认 0 —— 字幕结束暂停
  /// （[_pauseAndSeekForSubtitleEnd] 用 [subtitleEndHoldLandingMs]）等精确 seek 不能加余量，
  /// 否则会把暂停点拉回句中，故只有 [skipToCue] 传非零余量。
  ///
  /// [prevCueStartMs]：上一句起点（cue 时间轴，可空）。前导余量减完后下界钳到它，
  /// 保证再大的余量也不会把落点拉回上一句，避免「上/下一句」误带前句尾巴。
  @visibleForTesting
  static int cueSeekTargetMs({
    required int cueStartMs,
    required int delayMs,
    int preRollMs = 0,
    int? prevCueStartMs,
  }) {
    // 1) 在 cue 时间轴上扣前导余量，下界不为负。
    int cueTarget = cueStartMs - (preRollMs < 0 ? 0 : preRollMs);
    if (cueTarget < 0) cueTarget = 0;
    // 2) 不早于上一句起点（防止余量过大串回前一句）。
    if (prevCueStartMs != null && cueTarget < prevCueStartMs) {
      cueTarget = prevCueStartMs;
    }
    // 3) 逆变换到播放器轴并 clamp。
    return (cueTarget + delayMs).clamp(0, 1 << 30).toInt();
  }

  /// 跳到下一句 cue（已是最后一句时 no-op）。
  ///
  /// 目标索引经 [nextCueIndexFor] 决策，**完全按实时 [positionMs] 定位当前句再取
  /// 下一条**（TODO-410），不读滞后的 [_currentCueIndex]：句中按位置 floor 即当前
  /// 句，下一句 = floor+1（严格排除当前句，不会「下一句跳到当前句」）；落在句间
  /// gap（[updateCueForPosition] 在 gap 把 [_currentCueIndex] 清成 -1，BUG-074）
  /// 时同样按 floor 取它的下一条，绝不裸用 `-1 + 1`（=0）打回原点（BUG-175）；
  /// 早于首句时前进到首句（BUG-176/189）。
  Future<void> skipToNextCue() async {
    if (_cues.isEmpty) return;
    final int? next = nextCueIndexFor(
      cues: _cues,
      positionMs: effectiveSubtitleClockMs?.sinkMs,
      anchorIndex: _seekTargetCueIndex,
    );
    if (next == null) return;
    await skipToCue(_cues[next]);
  }

  /// 跳到上一句 cue（已是第一句时 no-op）。
  ///
  /// 目标索引经 [prevCueIndexFor] 决策，**完全按实时 [positionMs] 定位**（TODO-410），
  /// 不读滞后的 [_currentCueIndex]：句中取当前句的前一条（严格排除当前句，方案 B）；
  /// 落在 gap（findCueIndex 返回 -1）时按 [positionMs] 二分回退到 gap 之前刚播完那条
  /// —— 旧实现裸用 `_currentCueIndex - 1`（=-2）在 gap 里恒越界 no-op，句子后退在静音
  /// 间隙完全失灵（BUG-175）。回到当前句句首「重播本句」是另一条独立路径
  /// （[skipToCue]，TODO-378/BUG-287），不走这里。
  Future<void> skipToPrevCue() async {
    if (_cues.isEmpty) return;
    final int? prev = prevCueIndexFor(
      cues: _cues,
      positionMs: effectiveSubtitleClockMs?.sinkMs,
      anchorIndex: _seekTargetCueIndex,
    );
    if (prev == null) return;
    await skipToCue(_cues[prev]);
  }

  /// 「重播当前句」：跳到 [cue] 起点**并起播**（Dbd86l4kA-，所有者 2026-10-27 拍板：
  /// 重播类动作一律起播；单纯「跳到上 / 下一句」[skipToCue] / [skipToPrevCue] /
  /// [skipToNextCue] 保持当前播放 / 暂停态不变）。与查词浮层的 [replayCue] 不同：
  /// 不挂「播到句尾就停」的一次性 hold，播完照常往下走。
  @startsPlayback
  Future<void> playFromCue(AudioCue cue) async {
    await skipToCue(cue);
    await (_replayPlayOverride ?? play).call();
  }

  /// 「重播上一句」：按 [skipToPrevCue] 的判据定位上一句，跳到其起点并起播
  /// （Dbd86l4kA-，见 [playFromCue]）。已是第一句时 no-op，不起播。
  @startsPlayback
  Future<void> playFromPreviousCue() async {
    if (_cues.isEmpty) return;
    final int? prev = prevCueIndexFor(
      cues: _cues,
      positionMs: effectiveSubtitleClockMs?.sinkMs,
      anchorIndex: _seekTargetCueIndex,
    );
    if (prev == null) return;
    await playFromCue(_cues[prev]);
  }

  /// 跳上一句字幕：有 cue 时**恒跳到相邻上一句**的开头（[skipToPrevCue]，不论上一句
  /// 离当前多远）；无 cue 时退化成回退 [seekSeconds] 秒（当回退键，让用户跨过没字幕的
  /// 转场段，TODO-119/BUG-198）。
  ///
  /// 反馈 yNNhNgXm_M：BUG-185/TODO-085 曾让键盘 Ctrl+← 在「上一句太远」时改成回退
  /// seekSeconds 秒，用户按了没跳到上一句，以为快捷键坏了。该特例已删除——所有输入
  /// （键盘 / 手柄 / 按钮 / 双击 / 远程）同一语义；纯时间回退另有 ←。转场 / 长 gap 里
  /// 按「上一句」跳到 gap 之前刚播完那句（[prevCueIndexFor]），不会 no-op 卡住（BUG-200）。
  Future<void> skipToPrevCueOrSeekBack({required num seekSeconds}) async {
    if (_cues.isEmpty) {
      await seekRelative(-VideoAsbplayerConfig.seekStepMs(seekSeconds));
      return;
    }
    await skipToPrevCue();
  }

  /// 「下一句」按钮 / 键盘用：跳到下一句字幕，但**无字幕时退化成前进 [seekSeconds]
  /// 秒**（TODO-073）。与 [skipToPrevCueOrSeekBack] 对称——后者无字幕时当回退键，这里
  /// 无字幕时当快进键。动机：用户报「OP 段没有字幕时按下一句字幕按钮，画面像回到开头
  /// 一样不前进」。根因是空 [_cues] 时旧的 [skipToNextCue] 直接 no-op，按钮毫无反应，
  /// 用户感知为「卡住 / 没动」；有字幕时 [skipToNextCue] 本就正确前进（[nextCueIndexFor]
  /// 在 OP gap 里二分定位首句、永不回原点，BUG-176）。
  ///
  /// 决策：
  /// - 空 [_cues]：前进 [seekSeconds] 秒（让用户能跨过没有字幕的 OP；下界 clamp 同
  ///   [seekRelative]，不会变成负位置 / 回开头）。
  /// - 有下一句 cue：跳到该 cue 起点（[skipToNextCue] 同源决策，OP gap 里也前进到首句）。
  /// - 已在末句之后（无下一句）：no-op（保持原位，**不**强行前进越过片尾）。
  Future<void> skipToNextCueOrSeekForward({required num seekSeconds}) async {
    if (_cues.isEmpty) {
      // 无字幕：下一句键当快进键，前进 seekSeconds 秒（与键盘 nextSubtitle 旧的
      // `cues.isEmpty ? seekRelative(+X)` 内联分支同语义，集中到此处便于单测 + 按钮共享）。
      await seekRelative(VideoAsbplayerConfig.seekStepMs(seekSeconds));
      return;
    }
    final int? next = nextCueIndexFor(
      cues: _cues,
      positionMs: effectiveSubtitleClockMs?.sinkMs,
      anchorIndex: _seekTargetCueIndex,
    );
    // next == null：已在末句之后，无下一句 → 保持 no-op（不前进越过片尾，避免误跳到结尾）。
    if (next == null) return;
    await skipToCue(_cues[next]);
  }

  /// 纯函数：「下一句」目标索引（[skipToNextCue] 决策，抽出便于单测）。
  ///
  /// **唯一真相源是实时 [positionMs]**，不再读成员变量 `_currentCueIndex`（TODO-410）：
  /// 后者由 125ms tick 的 [updateCueForPosition] 异步更新，存在滞后窗口——用户 seek
  /// 进某句后 tick 尚未追平时，旧实现裸信 `_currentCueIndex` 会算出当前句本身（在该句
  /// 内 `_currentCueIndex` 仍停在上一句、`+1` 恰好等于当前句），表现为「下一句跳到当前
  /// 句」。改用 [_floorCueIndexByPosition] 按 `positionMs` 定位「当前/最近一条起点 <=
  /// 位置」的 cue（句中或 gap 都返回它），其下一条即真正的下一句，**严格排除当前句**。
  ///
  /// - 位置早于全部 cue（floor < 0）：下一句 = 首句（索引 0）。
  /// - floor 已是末句（floor + 1 越界）：返回 null（已无下一句，保持 BUG-176/189 边界）。
  ///
  /// 注意**不能**用 [JsonAlignmentParser.findCueIndex] 求 floor ——它在 gap 内（含
  /// 「末句之后」与「首句之前」）一律返回 -1，无法区分「早于首句」与「某句之后的
  /// gap」，会把后者也误当首句之前。这里需要 floor 语义而非命中语义。
  ///
  /// [anchorIndex]（TODO-571）：上一次主动跳转（[skipToCue]）落定的目标句下标，由
  /// 调用方传 [_seekTargetCueIndex]。非空且在范围内时，**直接 `anchor + 1`**，绕过按
  /// `positionMs` 反推 floor。根因：[skipToCue] 的 seek 落点因 [kCueSeekPreRollMs]
  /// 前导余量故意偏到目标句**之前** `startMs - preRoll`（BUG-259 听感）。连续按「下一
  /// 句」时，第二次读到的 `positionMs` 正是这个偏前落点，[_floorCueIndexByPosition]
  /// 据 `startMs <= pos` 把当前句反推成**目标句的上一句**，`+1` 又指回刚跳到的目标句
  /// → 表现为「下一句按了不动 / 原地」（与「上一句跳过头」对称）。锚定权威的「刚跳到
  /// 哪句」消除这层偏移。下一句越界（已是末句）返回 null，保持末句 no-op 边界。
  ///
  /// **「一句」= 同一起点的一组 cue**（反馈 rLCxUJ-2i4）：ASS 常把一句台词拆成两条
  /// 起止相同、`\pos` 不同的 Dialogue（解析后是两条起点严格相等的 cue）。旧实现按
  /// 下标 ±1 前进，第一次只落到同组另一条（同一时刻，看着像「回到本句开头」），要按
  /// 两次才跳走。现在下一句 = 起点**严格大于**当前锚点起点的第一条 cue（下一组的组
  /// 首），返回值恒为组首下标。按严格相等分组，不设容差：起点差 1ms 也是不同的句。
  static int? nextCueIndexFor({
    required List<AudioCue> cues,
    required int? positionMs,
    int? anchorIndex,
  }) {
    if (cues.isEmpty) return null;
    if (anchorIndex != null && anchorIndex >= 0 && anchorIndex < cues.length) {
      // 锚定「上次主动跳到的目标句」：下一句 = 起点严格晚于锚点句起点的第一条（跳过
      // 同起点组内其余行），不被 preRoll 偏前落点干扰。
      return _nextCueGroupStartIndex(cues, cues[anchorIndex].startMs);
    }
    final int floor = _floorCueIndexByPosition(cues, positionMs ?? 0);
    if (floor < 0) return 0; // 早于首句：下一句 = 首句（下标 0 即首组组首）。
    // floor 是「起点 <= 位置」的最后一条，同起点组必然整组落在 floor 及之前，故按
    // floor 起点取下一组即排除当前句整组。
    return _nextCueGroupStartIndex(cues, cues[floor].startMs);
  }

  /// 纯函数：「上一句」目标索引（[skipToPrevCue] 决策，与 [nextCueIndexFor] 对称）。
  ///
  /// **唯一真相源是实时 [positionMs]**，不再读 `_currentCueIndex`（TODO-410，同
  /// [nextCueIndexFor]）。两种语义并存，按位置是否落在某句**时间窗内**区分：
  ///
  /// - **句中**（[JsonAlignmentParser.findCueIndex] 命中某句 `hit >= 0`，含句首
  ///   `pos == startMs`）：当前句 = hit，上一句 = `hit - 1`，**严格排除当前句**
  ///   （方案 B，与 [nextCueIndexFor] 对称）；hit == 0（已在首句）返回 null。回到
  ///   当前句句首「重播本句」是另一条独立路径（[skipToCue]），不走这里。
  /// - **gap / 早于首句**（findCueIndex 返回 -1）：此刻没有正在播放的句子，「上一句」=
  ///   gap 之前刚播完那条（最近一条起点 < 位置的 cue）；早于全部 cue 时落首句（索引 0）。
  ///   转场 / 长 gap 里按「上一句」因此总有落点，不会 no-op（BUG-200）。
  ///
  /// [anchorIndex]（TODO-571）：上一次主动跳转（[skipToCue]）落定的目标句下标，由
  /// 调用方传 [_seekTargetCueIndex]。非空且在范围内时，**直接 `anchor - 1`**，绕过按
  /// `positionMs` 反推。根因（与 [nextCueIndexFor] 对称）：[skipToCue] 落点因前导余量
  /// [kCueSeekPreRollMs] 偏到目标句**之前** `startMs - preRoll`（BUG-259 听感）。连续按
  /// 「上一句」时，第二次读到的 `positionMs` 是这个偏前落点，[JsonAlignmentParser.findCueIndex]
  /// 反推命中**目标句的上一句**（落点已退进上一句时间窗），`hit - 1` 于是跳到上上句
  /// → **跳过头**（跳到 N-2 而非相邻 N-1，正是用户报「感觉跳过头了」）。锚定权威的
  /// 「刚跳到哪句」消除偏移。已在首句（首组）返回 null，保持首句 no-op 边界。
  ///
  /// 与 [nextCueIndexFor] 同样按「同一起点的一组 cue = 一句」后退（反馈 rLCxUJ-2i4）：
  /// 上一句 = 起点**严格小于**当前句起点的最后一组，返回该组组首下标。句中命中时
  /// [JsonAlignmentParser.findCueIndex] 在同起点组内回的是组尾（重叠区回起点更大 / 下标
  /// 更大那条），旧实现 `hit - 1` 只退到同组另一行，要按两次才真正后退。
  static int? prevCueIndexFor({
    required List<AudioCue> cues,
    required int? positionMs,
    int? anchorIndex,
  }) {
    if (cues.isEmpty) return null;
    if (anchorIndex != null && anchorIndex >= 0 && anchorIndex < cues.length) {
      // 锚定「上次主动跳到的目标句」：上一句 = 起点严格早于锚点句起点的最后一组，
      // 不被 preRoll 偏前落点干扰。
      return _prevCueGroupStartIndex(cues, cues[anchorIndex].startMs);
    }
    final int pos = positionMs ?? 0;
    // 句中（命中某句时间窗，含句首）：当前句 = hit 所在同起点组，上一句 = 更早的
    // 一组，排除当前句整组；已在首组时无上一句（null）。
    final int hit = JsonAlignmentParser.findCueIndex(
      cues: cues,
      positionMs: pos,
    );
    if (hit >= 0) {
      return _prevCueGroupStartIndex(cues, cues[hit].startMs);
    }
    // gap / 早于首句：找起点 < 位置的最后一条（gap 之前刚播完那句）；位置正好压在
    // 某句起点上时由上面 hit 分支处理，这里恒落在 gap，故二分用严格 `<`（lower
    // bound，inclusive: false）；早于全部 cue 时落首句（索引 0）。落点取该句所在
    // 同起点组的组首。
    final int lo = _cueStartMsBinaryBound(cues, pos, inclusive: false);
    if (lo == 0) return 0;
    return _cueStartMsBinaryBound(cues, cues[lo - 1].startMs, inclusive: false);
  }

  /// 「下一组」组首：起点严格大于 [startMs] 的第一条 cue 下标（upper bound）；无更晚
  /// 的 cue 时返回 null。同起点的多条 cue（ASS 一句拆多行）视为同一句，被整组跳过。
  static int? _nextCueGroupStartIndex(List<AudioCue> cues, int startMs) {
    final int next = _cueStartMsBinaryBound(cues, startMs, inclusive: true);
    return next >= cues.length ? null : next;
  }

  /// 「上一组」组首：起点严格小于 [startMs] 的最后一组 cue 的第一条下标；无更早的
  /// cue 时返回 null。先取 lower bound 左侧最后一条（起点 < startMs），再取其起点的
  /// lower bound 回到该组组首。
  static int? _prevCueGroupStartIndex(List<AudioCue> cues, int startMs) {
    final int lo = _cueStartMsBinaryBound(cues, startMs, inclusive: false);
    if (lo == 0) return null;
    return _cueStartMsBinaryBound(cues, cues[lo - 1].startMs, inclusive: false);
  }

  /// 纯函数：asbplayer 式「字幕偏移对齐」——把**上一句 / 下一句**字幕的起点整体平移到
  /// 当前播放点 [positionMs]，返回应写入的**新 delayMs**；无相邻 cue（首/末句边界）或
  /// 位置未就绪时返回 null（调用方据此 no-op，不改延迟）。
  ///
  /// 与 z/x 的固定步进平移不同：这里按目标 cue 求**绝对**偏移，一键把整轨粗对齐到当前
  /// 台词时刻（再配合 z/x 微调）。「上一句 / 下一句」复用与 Ctrl+←/→ 跳句同一决策
  /// （[nextCueIndexFor] / [prevCueIndexFor]），认定的是同一条 cue，心智模型一致。
  ///
  /// 坐标系换算（与 controller 判 cue 命中同源）：cue 命中用等效位置
  /// `effective = playerPos - delay`（[effectiveSubtitlePositionMs]），故先把当前
  /// [positionMs] 去掉已应用的 [currentDelayMs] 得到**原始时间轴**位置 `effPos`，据此
  /// 找相邻 cue；再令目标 cue 恰好在此刻出现：`target.startMs + newDelay == positionMs`，
  /// 即 `newDelay = positionMs - target.startMs`。写穿仍走既有 setDelayMs（clamp + 落盘）。
  ///
  /// [next] 为 true 取下一句、false 取上一句。不传 anchorIndex（对轴不是主动跳转，
  /// 无 preRoll 偏前落点，纯按 effPos 反推即可）。
  static int? snapSubtitleDelayMs({
    required List<AudioCue> cues,
    required int? positionMs,
    required int currentDelayMs,
    required bool next,
  }) {
    if (cues.isEmpty || positionMs == null) return null;
    final int effPos = effectiveSubtitlePositionMs(positionMs, currentDelayMs);
    final int? idx = next
        ? nextCueIndexFor(cues: cues, positionMs: effPos)
        : prevCueIndexFor(cues: cues, positionMs: effPos);
    if (idx == null || idx < 0 || idx >= cues.length) return null;
    return positionMs - cues[idx].startMs;
  }

  /// 二分求「起点 <= [positionMs] 的最后一条 cue」的下标（floor 语义）；位置早于
  /// 全部 cue 时返回 -1。要求 [cues] 已按 `startMs` 升序（[setCues] 保证）。
  static int _floorCueIndexByPosition(List<AudioCue> cues, int positionMs) {
    // upper bound（首个 startMs > positionMs）减一即 floor。
    return _cueStartMsBinaryBound(cues, positionMs, inclusive: true) - 1;
  }

  @override
  void dispose() {
    _live.remove(this);
    _endPlaybackSession();
    _loadToken++;
    _endPlayRange(RangePlaybackEnd.interrupted);
    _loopCurrentCue.dispose();
    _discJavaRuntimeProbe?.cancel();
    _discJavaRuntimeProbe = null;
    _discObservedPlayer = null;
    _graphicLiveObservedPlayer = null;
    _graphicLiveGeneration++;
    _cancelGraphicTimingFetch();
    // 放下选轨期间持有的 host 整轨（删下载件）。
    _setGraphicTimingInputOverride(null);
    _cancelEmbeddedTextExtract();
    unawaited(_discTrackSub?.cancel());
    unawaited(_discTracksSub?.cancel());
    unawaited(_discLogSub?.cancel());
    _discTrackSub = null;
    _discTracksSub = null;
    _discLogSub = null;
    unawaited(_closeAacsSessionsExcept(null));
    // 退出前强制记录当前位置：周期保存的整秒节流会吞掉退出瞬间同一整秒内的最后
    // 几百毫秒进度。这里在 [_player] 仍存活时同步读位置并 fire-and-forget 写一次
    // （绕过节流），保证「退出再进恢复到上次位置」。可 await 的可靠落库由
    // [VideoFushiPage.dispose] 在调用本方法前先 [flushPosition] 完成。
    _forceSavePositionSync();
    _tick?.cancel();
    _tick = null;
    _stopCacheSpeedSampling();
    _stopPlayerDecodedText();
    _stopSecondaryPlayerDecodedText(resetPlayerTrack: false);
    unawaited(_playingSub?.cancel());
    _playingSub = null;
    unawaited(_completedSub?.cancel());
    _completedSub = null;
    _onCompleted = null;
    unawaited(_widthSub?.cancel());
    _widthSub = null;
    unawaited(_heightSub?.cancel());
    _heightSub = null;
    unawaited(_videoParamsSub?.cancel());
    _videoParamsSub = null;
    // 合成器内 HDR：纹理随 Player 一起释放，只需把引擎的 HDR 输出关回 8-bit。
    // （`_player = null` 在下面，排队中的重判到点后看到空 Player 直接返回。）
    hdrCompositorActive.value = false;
    if (identical(_hdrCompositorOwner, this)) {
      _hdrCompositorOwner = null;
      unawaited(
        _hdrChannel.setCompositorHdrOutput(
          enabled: false,
          sdrWhiteNits: kScRgbWhiteNits,
        ),
      );
    }
    unawaited(_bufferingReadySub?.cancel());
    _bufferingReadySub = null;
    unawaited(_bufferingIndicatorSub?.cancel());
    _bufferingIndicatorSub = null;
    unawaited(_playingIndicatorSub?.cancel());
    _playingIndicatorSub = null;
    unawaited(_positionSub?.cancel());
    _positionSub = null;
    unawaited(_durationReadySub?.cancel());
    _durationReadySub = null;
    unawaited(_deferredRestoreSub?.cancel());
    _deferredRestoreSub = null;
    _mpvStartOptionArmed = false;
    _playableEndCorrection?.dispose();
    _playableEndCorrection = null;
    unawaited(_audioDeviceSub?.cancel());
    _audioDeviceSub = null;
    unawaited(_audioDevicesSub?.cancel());
    _audioDevicesSub = null;
    _audioOutputRecovery.dispose();
    // BUG-2441：错误订阅与 Player 同作用域，随它一起摘（也断开对页面回调的引用）。
    unawaited(_errorSub?.cancel());
    _errorSub = null;
    onPlaybackError = null;
    onExternalAudioTrackFailed = null;
    // TODO-1212：注销文件句柄释放登记（迁移路径不再触达已销毁的本控制器）。
    final MediaHandleReleaseCallback? registration = _mediaHandleRegistration;
    if (registration != null) {
      MediaHandleRegistry.instance.unregister(registration);
      _mediaHandleRegistration = null;
    }
    // dispose 同步签名无法 await——底层 libmpv 释放 fire-and-forget（若迁移
    // 已先经 [_releaseMediaHandles] 放掉句柄并置 null，这里是 no-op）。但释放
    // 的 Future 要留着：下一个控制器建 Player 前先等它（见 [_pendingNativeDisposal]）。
    final Player? disposing = _player;
    Future<void>? nativeDisposal;
    if (disposing != null) {
      nativeDisposal = disposing.dispose().catchError((Object e) {
        debugPrint('[video-dispose] native player dispose failed: $e');
      });
      _pendingNativeDisposal = nativeDisposal;
    }
    _player = null;
    _unbindSeekEvents();
    unawaited(_seekSettledSub?.cancel());
    _seekSettledSub = null;
    _seekTracker.dispose();
    unawaited(_framePresented.close());
    _videoController = null;
    // Player 没了，「媒体已打开」这条证据随之作废（本控制器已不可能再有位置写入，
    // 复位是为了不让任何迟到的回调借着旧证据放行）。
    _mediaOpened = false;
    _resetLuaScriptState(); // 与 [_releaseMediaHandles] 一致，防复用残留。
    // 镜像 SRT 随 Player 作废：等 libmpv 放掉句柄再删（Windows 上仍被 mpv 打开的文件
    // 删不掉）。写盘中途的同步看到 [_isCurrentLoad] 失效会自己删掉它写出的那份。
    _deleteLuaSubtitleMirrorFile(after: nativeDisposal);
    luaScriptStates.dispose();
    _graphicRegionTrack.dispose();
    networkReadBytesPerSecond.dispose();
    networkCacheSeconds.dispose();
    bufferingIndicatorVisible.dispose();
    _positionMsNotifierDisposed = true;
    _positionMsNotifier.dispose();
    _videoPath = null;
    _chapters = const <VideoChapter>[];
    super.dispose();
  }

  /// Close a snapshot: a newer load may adopt another session while these
  /// workers exit. Keep closing entries tracked until their handles are gone,
  /// so disposal also awaits workers retired by an earlier successful load.
  Future<void> _closeAacsSessionsExcept(AacsMediaSession? retained) async {
    final List<AacsMediaSession> retired = _aacsSessions
        .where((AacsMediaSession session) => !identical(session, retained))
        .toList();
    await Future.wait(
      retired.map((AacsMediaSession session) async {
        await session.close();
        _aacsSessions.remove(session);
      }),
    );
  }

  /// TODO-1212：可 await 的文件句柄释放（[MediaHandleRegistry] 迁移前调用）。
  /// 先 `await _player.dispose()` 真放掉底层 libmpv 视频/字幕文件句柄再返回，之后
  /// 数据根 rename 不会撞「文件被占用」。置 `_player=null` 使后续 [dispose] 的
  /// fire-and-forget 释放退化为 no-op（幂等，不会二次 dispose 同一 Player）。
  Future<void> _releaseMediaHandles() async {
    _loadToken++;
    final Future<void> closingAacs = _closeAacsSessionsExcept(null);
    _discJavaRuntimeProbe?.cancel();
    _discJavaRuntimeProbe = null;
    _discObservedPlayer = null;
    _graphicLiveObservedPlayer = null;
    _graphicLiveGeneration++;
    _cancelGraphicTimingFetch();
    // 放下选轨期间持有的 host 整轨（删下载件）。
    _setGraphicTimingInputOverride(null);
    _cancelEmbeddedTextExtract();
    unawaited(_discTrackSub?.cancel());
    unawaited(_discTracksSub?.cancel());
    unawaited(_discLogSub?.cancel());
    _discTrackSub = null;
    _discTracksSub = null;
    _discLogSub = null;
    final Player? player = _player;
    if (player == null) {
      await closingAacs;
      return;
    }
    _player = null;
    _unbindSeekEvents();
    _videoController = null;
    _mediaOpened = false; // 与 [dispose] 一致：Player 没了，旧证据作废。
    unawaited(_errorSub?.cancel()); // 错误订阅与 Player 同作用域。
    _errorSub = null;
    unawaited(_audioDevicesSub?.cancel()); // BUG-3767：同为 Player 作用域。
    _audioDevicesSub = null;
    // 画面参数订阅按 `??=` 挂（换集复用同一 Player 不重挂），必须随 Player 一起置空，
    // 否则下一个新 Player 的 `video-params` 永远收不到（HDR 输出 / 杜比视界提示只剩
    // 开片那一次快照补判）。音频设备订阅同为 Player 作用域，一并取消。
    unawaited(_videoParamsSub?.cancel());
    _videoParamsSub = null;
    unawaited(_audioDeviceSub?.cancel());
    _audioDeviceSub = null;
    _audioOutputRecovery.reset();
    _resetLuaScriptState(); // 新 Player 必须重新 load-script（见字段注释）。
    // 旧 Player 的镜像轨随它消失，镜像 SRT 也一起作废。先摘下所有权（释放期间可能已
    // 建好新 Player、写出新镜像，不能误删那份），等 libmpv 放掉句柄后再删。
    final File? staleMirror = _takeLuaSubtitleMirrorFile();
    try {
      await player.dispose();
    } finally {
      if (staleMirror != null) {
        unawaited(discardLuaSubtitleMirrorFile(staleMirror));
      }
      await closingAacs;
    }
  }

  /// 同步强制写一次当前位置（绕过整秒节流），供 [dispose] 兜底调用。
  /// [onPositionWrite] 的写库 Future 在此 fire-and-forget（dispose 不能 await）。
  void _forceSavePositionSync() {
    // Disc transitions are atomic native snapshots; never save a stale cached
    // identity from synchronous dispose. The page awaits flushPosition first.
    if (isBlurayNavigationSession) return;
    final String? bookUid = _positionWriteTarget;
    final int? posMs = _viewingPositionMs;
    if (bookUid == null || posMs == null) return;
    unawaited(_writePosition(bookUid, posMs));
  }
}

/// 一个字幕槽（主 / 副）此刻归谁。
final class _SubtitleSlot {
  /// 这个槽换过几次字幕源（含关掉）；同一源补全 cue 不算。
  int sourceEpoch = 0;

  /// 最近一次把轨选进这个槽的有票选择，和那时的流、换源世代。
  ({SubtitlePickTicket ticket, int stream, int epoch})? taken;
}

/// [loadDefaultTextEmbeddedSubtitleCuesWithReadinessRetry] 的形状。
typedef EmbeddedSubtitleAutoLoader =
    Future<DefaultEmbeddedSubtitleLoadResult> Function({
      required String videoPath,
      required String bookUid,
      required Future<void> Function() waitForReady,
      required bool Function() isStillCurrent,
      String langCode,
      List<String> preferredLanguages,
      Future<void>? cancel,
      void Function(SubtitleSource chosen)? onExtractionStarted,
    });

/// 一次选轨在 [_slot] 上的让位判定：轨表就绪后、每次原生往返之后各问一次。
///
/// 规则与参与者见 `subtitle_track_pick.dart` 库注释。
final class _SlotPick {
  _SlotPick(this._controller, this._slot, this._pick)
    : _epoch = _slot.sourceEpoch,
      _stream = _controller._subtitleStream;

  final VideoPlayerController _controller;
  final _SubtitleSlot _slot;
  final SubtitleTrackPick _pick;
  final int _stream;
  int _epoch;
  bool _claimed = false;

  bool get superseded {
    // 载入把 libmpv 的字幕槽清空了：在那之前选的不算数，由调用方在新流上再选。
    if (_controller._subtitleStream != _stream) return true;
    return switch (_pick) {
      TicketedSubtitlePick(:final SubtitlePickTicket ticket) =>
        _claimed
            ? !ticket.holds || _slot.sourceEpoch != _epoch
            : !ticket.isCurrent,
      BackgroundSubtitlePick(:final bool Function() stillSelected) =>
        _slot.sourceEpoch != _epoch || _ticketTookStream || !stillSelected(),
    };
  }

  /// 有票的选择已经选进**这一条流**的槽、且还占着。它可能在本次开始之前就清过 cue（世代看
  /// 不出来），页面的选择态又要等它返回才更新。
  bool get _ticketTookStream {
    final ({SubtitlePickTicket ticket, int stream, int epoch})? taken =
        _slot.taken;
    return taken != null &&
        taken.stream == _stream &&
        // 之后没有票的后台（整轨转文字的半截结果）换过源：槽里已经不是它。
        taken.epoch == _slot.sourceEpoch &&
        taken.ticket.holds;
  }

  /// 本次开始占这个槽（刚清掉旧 cue）：那次世代前进是自己造成的，不算别人换源。
  void claim() {
    _claimed = true;
    _epoch = _slot.sourceEpoch;
    if (_pick case TicketedSubtitlePick(:final SubtitlePickTicket ticket)) {
      ticket.land();
      _slot.taken = (ticket: ticket, stream: _stream, epoch: _epoch);
    }
  }

  /// 占了槽却没选成：不再挡后台把原来的接回来。
  void abandon() {
    if (_pick case TicketedSubtitlePick(:final SubtitlePickTicket ticket)) {
      ticket.abandon();
    }
  }
}

/// 播放器原生层拒绝设置 Dart 侧网络代理（`http-proxy`）：运行期失败，加载流程的错误边界
/// 接住它进加载失败态。不退回直连——HLS 分段、重定向和外挂音轨必须走同一套 Dart 代理策略。
final class NativeProxySetupException implements Exception {
  const NativeProxySetupException(this.cause);

  final Exception cause;

  @override
  String toString() => 'Unable to configure native network proxy: $cause';
}

/// libmpv 截帧的用途，作错误日志来源的后缀（`video.frameCapture.<name>`）。
enum _FrameCaptureUse {
  /// 制卡截图（[VideoPlayerController.screenshot]）。
  still,

  /// 暂停 OCR（[VideoPlayerController.captureFrameWithSubtitles]）。
  ocr,

  /// 智能遮布抽帧（[VideoPlayerController.captureRawFrameCrop]）。
  mask,
}
