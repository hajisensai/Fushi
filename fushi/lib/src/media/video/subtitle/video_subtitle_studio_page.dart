/// 「字幕工作台」**全屏页面**：把正在看的这份内容的字幕弄到能用，然后回去接着看。
///
/// 用户带着三类问题进来，操作就按这三类分（[VideoSubtitleStudioTask]），不按实现手段分：
/// - **换字幕**：没有字幕 / 这份不行 → 从语音生成（含 AI 校对与它的参考）、在线搜索、导入文件；
/// - **对时间**：字幕和声音对不上 → 整体平移、「这一句就在现在说」、逐句对轴、按内嵌轨对齐；
/// - **逐句改**：个别句子起止不准、字不对 → 打轴：波形上拖两端、按键打点、文字就地改；
///   混着别的语言 → 拆出日语。
///
/// 没有字幕时打开就在「换字幕」，有字幕时在「对时间」。改完好不好只有听得到才知道，所以
/// 画面是**能播的**（[VideoSubtitleStudioPlayback]），带播放 / 重播本句 / 上下句 / 进度条；
/// 选中的那一句（[_VideoSubtitleStudioPageState._selected]）整句显示在画面下面，逐句的动作
/// 都作用在它身上。没选句时跟着播放头走。
///
/// 「逐句改」的操作参照 Aegisub 与 Subtitle Edit：时间轴（[SubtitleTimingStrip]）、逐句
/// 表格、文字框同屏；按键见 [_VideoSubtitleStudioPageState._onKey]，触屏有等价按钮。
///
/// 所有修改当场在播放器里生效并记住，不需要「保存」；页头的「另存为」只在想把结果带到
/// 别处用时才需要（[VideoSubtitleStudioActions.exportCopy]，手改与整体偏移都写进文件）。
///
/// 三种版面（[videoSubtitleStudioLayoutFor]）：宽屏左画面 + 逐句表格、右任务栏；矮而宽
/// （手机横屏）左画面、右任务栏；窄屏上下排。后两种没有常驻表格的地方，表格放进「逐句改」。
///
/// 音乐歌词也进这一页（[VideoSubtitleStudioToolset.music]，拍板台 niQk_Ns4OV）。
///
/// 页面只渲染与分派：每个动作都是宿主页注入的回调（编排、落盘、换轨、OSD 都在宿主既有
/// 路径里），就地跑，进度与结果经 [VideoSubtitleStudioReference.notice] 转过来显示。
/// ASR / 重定时算法在上游 `fushi-subtitles`，双语拆分是 `fushi_engine` 的纯函数。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_content_language.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_edit_export.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_span_overlap.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_timing_strip.dart';
import 'package:fushi/src/media/video/subtitle_waveform_segments.dart'
    show SubtitleWaveformSegmentLoader;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 参考区的数据源。全部是**读取函数**而不是快照：面板开着时视频照常播，
/// [listenable]（播放位置推送）一响就按当前值重算对照表。
class VideoSubtitleStudioReference {
  const VideoSubtitleStudioReference({
    required this.listenable,
    required this.primaryCues,
    required this.secondaryCues,
    required this.primaryPositionMs,
    required this.secondaryPositionMs,
    required this.primaryLanguage,
    this.captureFrame,
    this.jumpToCue,
    this.delayMs,
    this.exportSourcePath,
    this.notice,
    this.noticeListenable,
  });

  /// 播放位置变化的推送源（视频页给 `positionMsListenable`）。
  final Listenable listenable;

  /// 当前主字幕轨的 cue（文本轨；图形字幕没有 cue）。
  final List<AudioCue> Function() primaryCues;

  /// 当前副字幕轨（其它语言字幕）的 cue；没选副字幕时为空。
  final List<AudioCue> Function() secondaryCues;

  /// 主 / 副字幕各自的「查 cue 用等效位置」（已扣各自的调轴偏移）。
  final int Function() primaryPositionMs;
  final int Function() secondaryPositionMs;

  /// 主字幕正文语言；决定「拆出日语」能不能点。读取函数：工具就地跑完会换主字幕
  /// （拆分 / 对轴另存的新档被选中），语言跟着变。
  final SubtitleContentLanguage Function() primaryLanguage;

  /// 播放页当前的提示（OSD）。工具的进度与结果都走播放页的 OSD，工作台是整页、盖住了
  /// 它，所以由这里转给工作台显示；null = 现在没有提示。
  final VideoSubtitleStudioNotice? Function()? notice;

  /// [notice] 变化的推送源。
  final Listenable? noticeListenable;

  /// 整条主字幕此刻的偏移（毫秒，正 = 字幕推迟），显示在状态行里；null = 不显示。
  final int Function()? delayMs;

  /// 截取当前画面（裸画面 JPEG）：没有能嵌进来的活画面（[VideoSubtitleStudioPlayback.
  /// picture]）时的替代，换句时重截；null = 截不了。
  final Future<Uint8List?> Function()? captureFrame;

  /// 点对照表某句跳过去；null = 只读。
  final void Function(AudioCue cue)? jumpToCue;

  /// 当前外挂字幕（缺省取媒体文件），仅用来预填另存为对话框。
  final String? Function()? exportSourcePath;
}

/// 工作台里的播放控制（宿主页的播放器，不另起一个）。null 的宿主没有这一条。
class VideoSubtitleStudioPlayback {
  const VideoSubtitleStudioPlayback({
    required this.isPlaying,
    required this.togglePlay,
    required this.positionMs,
    required this.durationMs,
    required this.seek,
    required this.replayCue,
    this.picture,
  });

  /// 活画面（同一个播放器的第二处显示）；null = 嵌不进来（网页播放器）或没有画面（音乐）。
  final WidgetBuilder? picture;

  final bool Function() isPlaying;
  final Future<void> Function() togglePlay;

  /// 播放器时间轴上的位置与总长（未扣调轴；进度条用）。跳转在途时位置报目标，不报跳转
  /// 前的旧值。
  final int Function() positionMs;
  final int Function() durationMs;
  final Future<void> Function(int positionMs) seek;

  /// 从句首重播这一句。
  final Future<void> Function(AudioCue cue) replayCue;
}

/// 工具跑出来的一条提示（进度 / 结果 / 失败原因）。
class VideoSubtitleStudioNotice {
  const VideoSubtitleStudioNotice({
    required this.message,
    required this.severity,
  });

  final String message;
  final ToastSeverity severity;
}

/// 画面现在发不到 AI 手里的原因（面板写在「参考画面」那一行下面）。
enum VideoSubtitleStudioFramesProblem {
  /// 「字幕校对」没指派提供商。
  noProvider,

  /// 指派的提供商没开图片输入。
  providerRejectsImages,

  /// 不是本机视频文件，管线取不到画面。
  notLocalFile,
}

/// 「交给 AI 的参考」区的数据源（视频页注入）。全部是读取函数：开关改完面板现读。
class VideoSubtitleStudioAiReference {
  const VideoSubtitleStudioAiReference({
    required this.framesEnabled,
    required this.setFramesEnabled,
    required this.framesProblem,
  });

  /// 「参考画面」开关的现值（设备本地偏好，与生成面板里的是同一个）。
  final bool Function() framesEnabled;

  /// 改「参考画面」。打开时由实现负责首次的「会发送什么」说明；用户没同意就不改。
  final Future<void> Function(BuildContext context, bool value)
  setFramesEnabled;

  /// 画面现在发不出去的原因；null = 发得出去。
  final VideoSubtitleStudioFramesProblem? Function() framesProblem;
}

/// 用户带着哪一类问题进来（见 library 注释）。
enum VideoSubtitleStudioTask {
  /// 换字幕：没有字幕，或这一份不行。
  source,

  /// 对时间：字幕和声音对不上。
  timing,

  /// 逐句改：起止不准、字不对、混着别的语言。
  text,
}

/// 工作台的版面。
enum VideoSubtitleStudioLayout {
  /// 左画面 + 逐句表格，右任务栏。
  wide,

  /// 左画面，右任务栏（矮窗口 / 手机横屏）：表格在「逐句改」里。
  short,

  /// 上画面、下任务栏：表格在「逐句改」里。
  stacked,
}

/// **纯函数**：按可用尺寸定版面。
VideoSubtitleStudioLayout videoSubtitleStudioLayoutFor(Size size) {
  final bool tall = size.height >= 520;
  if (tall && size.width >= 840) return VideoSubtitleStudioLayout.wide;
  if (!tall && size.width >= 600) return VideoSubtitleStudioLayout.short;
  return VideoSubtitleStudioLayout.stacked;
}

/// 工作台给哪一类媒体用：决定工具区列哪些工具。
enum VideoSubtitleStudioToolset {
  /// 视频：生成、拆分双语、逐句对轴、按内嵌字幕对齐。
  video,

  /// 音乐歌词（拍板台 niQk_Ns4OV：歌词走通用字幕工作台，不另立编辑界面）：生成字幕、
  /// 纯文本歌词自动对时；视频专属的拆分 / 对轴 / 内嵌对齐不列。
  music,
}

/// 工具区的动作。null = 当前视频用不了这一项（面板显示原因、按钮置灰）。
class VideoSubtitleStudioActions {
  const VideoSubtitleStudioActions({
    this.toolset = VideoSubtitleStudioToolset.video,
    this.searchOnline,
    this.importFile,
    this.generate,
    this.generatePanel,
    this.timingPanel,
    this.alignToCue,
    this.splitBilingual,
    this.retime,
    this.alignEmbedded,
    this.syncPlainText,
    this.canSyncPlainText,
    this.setCueStart,
    this.canSetCueStart,
    this.editCue,
    this.loadWaveform,
    this.restoreCue,
    this.exportCopy,
  });

  final VideoSubtitleStudioToolset toolset;

  /// 在线搜索字幕（下载后当场应用）；null = 这个来源没有在线搜索，不列。
  final Future<void> Function()? searchOnline;

  /// 导入一个字幕文件并应用；null = 不列。
  final Future<void> Function()? importFile;

  /// 整体平移的调轴控件（播放页设置里的同一块：步进 / 滑条 / 自动对轴 / 波形）。null =
  /// 没有整体平移（音乐的整首偏移在歌词页）。
  final WidgetBuilder? timingPanel;

  /// 「这一句就在现在说」：整条平移，让这一句的起点落在播放头。null = 不列。
  final Future<void> Function(AudioCue cue)? alignToCue;

  /// 改这一句的文字 / 起点 / 终点（字幕时间），没给的保持不变；播放立即生效并记住。[cue]
  /// 可能已经不在播放器里（打字期间换了字幕）：实现按句子认归属，写回它原来的字幕。
  /// null = 这条轨不能就地改，「逐句改」没有时间轴与文字框。
  final Future<void> Function(
    AudioCue cue, {
    String? text,
    int? startMs,
    int? endMs,
  })?
  editCue;

  /// 给时间轴抽一段波形；null = 拿不到音频，时间轴只画字幕块。
  final SubtitleWaveformSegmentLoader? loadWaveform;

  /// 把这一句的手改（文字、起止）全部还原；只在这一句改过时出按钮。
  final Future<void> Function(AudioCue cue)? restoreCue;

  /// 把现在的样子（手改 + 整体偏移）另存成 SRT。null = 页头不出这个按钮。
  final Future<void> Function(BuildContext context)? exportCopy;

  /// 「生成字幕」的选项面板，直接嵌在工具栏里（对象、语言、识别模型、分段方式、
  /// AI 校对、任务进度、开始 / 取消 / 继续都在原地）：本机管线与互联 host 管线各有
  /// 一块。null = 这个视频只能本机转录（不在媒体库里、蓝光、非互联的远端流），退回
  /// [generate] 那一行按钮，点了转录弹层盖在工作台上。
  final WidgetBuilder? generatePanel;

  /// 生成字幕（原「生成字幕」入口：管线 / 本机转录分流）。
  final Future<void> Function()? generate;

  /// 拆出双语字幕中的日语（只在主字幕被检测为中日双语时可点）。
  final Future<void> Function()? splitBilingual;

  /// 按每句语音逐句对轴（模型重定时）。
  final Future<void> Function()? retime;

  /// 按视频内嵌文本字幕轨对齐。
  final Future<void> Function()? alignEmbedded;

  /// 纯文本（没有时间轴）的正文按本机转录逐行对时（[VideoSubtitleStudioToolset.music]
  /// 才列）。null = 当前正文已有时间轴或没有正文。
  final Future<void> Function()? syncPlainText;

  /// [syncPlainText] 此刻可不可用（工作台开着时会换曲、对完时间）；null = 只看
  /// [syncPlainText] 是否为 null。
  final bool Function()? canSyncPlainText;

  /// 纯文本对时此刻可用。
  bool get plainTextSyncable =>
      syncPlainText != null && (canSyncPlainText?.call() ?? true);

  /// 选中句的微调：把这一句的起点设成 `startMs`（[VideoSubtitleStudioReference.
  /// primaryPositionMs] 的当前值，即播放头）。null = 这条轨不能逐行改（每行不出按钮）。
  final Future<void> Function(AudioCue cue, int startMs)? setCueStart;

  /// [setCueStart] 此刻可不可用（工具跑完可能变，例如刚对完时）；null = 只看
  /// [setCueStart] 是否为 null。
  final bool Function()? canSetCueStart;

  /// 逐行微调此刻可用。
  bool get cueStartEditable =>
      setCueStart != null && (canSetCueStart?.call() ?? true);
}

/// 逐句表格的一行：主字幕一句 + 同一时刻的其它语言字幕。
class VideoSubtitleStudioRow {
  const VideoSubtitleStudioRow({
    required this.cue,
    required this.secondaryText,
  });

  final AudioCue cue;

  /// 与这一句时间重叠的副字幕正文（多句用换行连）；没有重叠为 null。
  final String? secondaryText;
}

/// **纯函数**：整条主字幕的逐句表格（全集，不再只取播放头附近几句）。
///
/// 副字幕按 [secondaryShiftMs]（= 副等效位置 − 主等效位置）把主句的时间窗平移到副字幕
/// 轴上再找重叠，两条轨各自的调轴偏移因此都算进去了。渲染专用 cue（ASS 矢量绘图）和
/// 空文本 cue 不进表。重叠按单趟扫描配对（[overlappingSubtitleSpans]，BUG-5935）。
List<VideoSubtitleStudioRow> videoSubtitleStudioTable({
  required List<AudioCue> primary,
  required List<AudioCue> secondary,
  required int secondaryShiftMs,
}) {
  final List<AudioCue> rows = primary
      .where(_studioReadable)
      .toList(growable: false);
  final List<AudioCue> others = secondary
      .where(_studioReadable)
      .toList(growable: false);
  final List<List<int>> overlaps = overlappingSubtitleSpans(
    primary: <SubtitleTimeSpan>[
      for (final AudioCue c in rows)
        (
          startMs: c.startMs + secondaryShiftMs,
          endMs: c.endMs + secondaryShiftMs,
        ),
    ],
    secondary: <SubtitleTimeSpan>[
      for (final AudioCue c in others) (startMs: c.startMs, endMs: c.endMs),
    ],
  );
  return <VideoSubtitleStudioRow>[
    for (int i = 0; i < rows.length; i++)
      VideoSubtitleStudioRow(
        cue: rows[i],
        secondaryText: overlaps[i].isEmpty
            ? null
            : overlaps[i].map((int s) => others[s].text.trim()).join('\n'),
      ),
  ];
}

/// 逐句表格收的 cue：有可读正文、不是渲染专用（ASS 矢量绘图）。
bool _studioReadable(AudioCue c) => !c.isRenderOnly && c.text.trim().isNotEmpty;

/// **纯函数**：表格跟随播放时要滚到的那一行——「起点 ≤ 播放头的最后一句」（播放头在
/// 第一句之前时是第一句）；空表为 null。[rows] 按起点升序（字幕轨本来的顺序）。
int? videoSubtitleStudioAnchorIndex(
  List<VideoSubtitleStudioRow> rows,
  int positionMs,
) {
  if (rows.isEmpty) return null;
  int lo = 0;
  int hi = rows.length - 1;
  int anchor = 0;
  while (lo <= hi) {
    final int mid = (lo + hi) >> 1;
    if (rows[mid].cue.startMs <= positionMs) {
      anchor = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return anchor;
}

/// 播放头正落在这一句里（句间空隙里没有任何一句是当前句）。
bool videoSubtitleStudioRowIsCurrent(
  VideoSubtitleStudioRow row,
  int positionMs,
) => row.cue.startMs <= positionMs && positionMs < row.cue.endMs;

/// **纯函数**：播放器里一条字幕轨 → 交给 AI 校对的参考轨（`SubtitleEvidenceTrack`）。
///
/// [delayMs] 是这条轨在播放器里的调轴偏移：cue 的时刻加上它才是视频时间（播放器查
/// cue 用 `位置 − 偏移`），所以用户眼前对齐成什么样，AI 拿到的就是什么样。渲染专用
/// cue 与空文本不收；语言按文字判（判不出 → null：不知道是什么语言的轨不能当参考）。
/// 与目标语言相同的轨由管线那头丢掉（`SubtitleEvidenceWithPinnedTracks`）。
SubtitleEvidenceTrack? videoSubtitleStudioEvidenceTrack({
  required List<AudioCue> cues,
  required int delayMs,
  required String label,
}) {
  final List<SubtitleEvidenceCue> lines =
      <SubtitleEvidenceCue>[
        for (final AudioCue c in cues)
          if (!c.isRenderOnly &&
              c.text.trim().isNotEmpty &&
              c.endMs > c.startMs)
            SubtitleEvidenceCue(
              startMs: c.startMs + delayMs,
              endMs: c.endMs + delayMs,
              text: c.text.trim(),
              role: classifyPlainEvidenceText(c.text),
            ),
      ]..sort(
        (SubtitleEvidenceCue a, SubtitleEvidenceCue b) =>
            a.startMs.compareTo(b.startMs),
      );
  if (lines.isEmpty) return null;
  final String? language = detectSubtitleTextLanguage(<String>[
    for (final SubtitleEvidenceCue c in lines) c.text,
  ]);
  if (language == null) return null;
  return SubtitleEvidenceTrack(
    label: label,
    kind: SubtitleEvidenceKind.text,
    language: language,
    cues: lines,
  );
}

/// 逐句表格的时间码 `m:ss.cc`（≥1 小时 `h:mm:ss.cc`），精确到 1/100 秒。
String videoSubtitleStudioTimecode(int ms) {
  final int v = ms < 0 ? 0 : ms;
  final int h = v ~/ 3600000;
  final int m = (v ~/ 60000) % 60;
  final String s = ((v ~/ 1000) % 60).toString().padLeft(2, '0');
  final String cs = ((v ~/ 10) % 100).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$s.$cs' : '$m:$s.$cs';
}

/// 当前字幕语言的显示名（母语写法，与字幕搜索同口径）；检测不出时「语言未知」。
String videoSubtitleStudioLanguageLabel(SubtitleContentLanguage language) =>
    subtitleContentLanguageNativeLabel(language) ??
    t.video_subtitle_studio_language_unknown;

/// 打开字幕工作台：**全屏页面**。root navigator：播放页全屏态自建的路由在 root 上，
/// 工作台必须盖在它之上（与字幕搜索页 `SubtitleWorkbenchPage.open` 同一做法）。
Future<void> openVideoSubtitleStudioPage({
  required BuildContext context,
  required VideoSubtitleStudioReference reference,
  required VideoSubtitleStudioActions actions,
  VideoSubtitleStudioAiReference? aiReference,
  VideoSubtitleStudioPlayback? playback,
  VideoSubtitleStudioTask? initialTask,
}) {
  return Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => VideoSubtitleStudioPage(
        reference: reference,
        actions: actions,
        aiReference: aiReference,
        playback: playback,
        initialTask: initialTask,
      ),
    ),
  );
}

class VideoSubtitleStudioPage extends StatefulWidget {
  const VideoSubtitleStudioPage({
    super.key,
    required this.reference,
    required this.actions,
    this.aiReference,
    this.playback,
    this.initialTask,
  });

  final VideoSubtitleStudioReference reference;
  final VideoSubtitleStudioActions actions;

  /// 播放控制与活画面；null = 只有逐句表格。
  final VideoSubtitleStudioPlayback? playback;

  /// 打开时停在哪一类；null = 有字幕对时间、没字幕换字幕。
  final VideoSubtitleStudioTask? initialTask;

  /// 「交给 AI 的参考」区；null = 这个视频走不了带 AI 校对的生成管线，不显示这一区。
  final VideoSubtitleStudioAiReference? aiReference;

  @override
  State<VideoSubtitleStudioPage> createState() =>
      _VideoSubtitleStudioPageState();
}

class _VideoSubtitleStudioPageState extends State<VideoSubtitleStudioPage>
    with StateResourceScope<VideoSubtitleStudioPage> {
  static const double _taskPaneWidth = 400;

  /// 截图代替活画面时：换句重截一张，两次之间至少隔这么久（截图要编码一帧 JPEG）。
  static const Duration _autoCaptureInterval = Duration(milliseconds: 1500);

  VideoSubtitleStudioReference get _ref => widget.reference;
  VideoSubtitleStudioActions get _actions => widget.actions;

  late VideoSubtitleStudioTask _task =
      widget.initialTask ??
      (_tableRows().isEmpty
          ? VideoSubtitleStudioTask.source
          : VideoSubtitleStudioTask.timing);

  /// 「换字幕」建过没有：建过就一直留着（切走只是藏起来），生成面板里选到一半的选项、
  /// 正在拉的音频不因为看一眼别的任务就丢。
  late bool _sourceBuilt = _task == VideoSubtitleStudioTask.source;

  bool _showSecondary = true;
  bool _searching = false;
  String _query = '';

  /// 用户选中的那一句（[_tableRows] 的下标）；null = 跟着播放头走。
  int? _selected;

  /// 表格跟随播放头滚动。用户自己拖 / 滚表格或选了一句时关掉，点「跟随播放」重新打开
  /// （同时取消选中）。
  bool _follow = true;

  Uint8List? _frame;
  bool _capturing = false;
  bool _frameFailed = false;
  DateTime? _lastAutoCapture;

  final ScrollController _tableScroll = ScrollController();

  /// 正在就地跑的工具的 key；跑着时其它工具不能点。
  String? _busyTool;

  /// 播放页转过来的最后一条提示。OSD 自己两三秒就消失，工作台留着最后一条。
  VideoSubtitleStudioNotice? _notice;

  /// 上一次跟随到的行（[videoSubtitleStudioAnchorIndex]）；换行才滚、才重截画面。
  int? _anchor;

  /// 拖进度条时的临时位置（松手才 seek）。
  final ValueNotifier<double?> _scrubMs = ValueNotifier<double?>(null);

  /// 页面自己的焦点：停在这里时单键（空格、Z、X……）是打轴按键。
  final FocusNode _keys = FocusNode(debugLabel: 'video-subtitle-studio-keys');

  /// 逐句文字框。
  final FocusNode _textFocus = FocusNode(
    debugLabel: 'video-subtitle-studio-text',
  );

  final GlobalKey<_CueTextFieldState> _textField =
      GlobalKey<_CueTextFieldState>();

  /// 时间轴缩放按钮。
  final SubtitleTimingZoom _stripZoom = SubtitleTimingZoom();

  /// 只听一小段（[_playSpan]）：播到这里停（媒体时间）。跳转发出之后才设——宿主报的
  /// 位置在途时就是目标，不会拿跳转前的旧位置判成「播过头了」。
  int? _stopAtMs;

  // 逐句表格按「cue 列表 + 两轨相对偏移」缓存：播放位置每次推送都要读它，不能每一帧
  // 重算重叠配对。
  List<VideoSubtitleStudioRow> _rows = const <VideoSubtitleStudioRow>[];
  List<AudioCue>? _rowsPrimary;
  List<AudioCue>? _rowsSecondary;
  int _rowsShift = 0;

  /// 只有嵌不进活画面时才截图。
  bool get _usesFrames =>
      widget.playback?.picture == null && _ref.captureFrame != null;

  @override
  void initState() {
    super.initState();
    listenTo(_ref.listenable, _onPosition, slot: #position);
    _listenNotice();
    if (_usesFrames) unawaited(_capture());
    // 首帧排完版才有滚动范围：直接跳到当前句（不做动画，打开就在位置上）。
    schedulePostFrame((_) => _jumpToAnchorNow());
  }

  void _jumpToAnchorNow() {
    if (!mounted) return;
    _anchor = _anchorNow();
    if (_follow) _scrollToAnchor(animate: false);
  }

  @override
  void didUpdateWidget(VideoSubtitleStudioPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.reference.listenable, _ref.listenable)) {
      listenTo(_ref.listenable, _onPosition, slot: #position);
    }
    if (!identical(
      oldWidget.reference.noticeListenable,
      _ref.noticeListenable,
    )) {
      _listenNotice();
    }
  }

  /// 挂 / 换提示通知源；没有时用空撤销顶掉旧槽位。
  void _listenNotice() {
    final Listenable? notice = _ref.noticeListenable;
    if (notice != null) {
      listenTo(notice, _onNotice, slot: #notice);
    } else {
      onTeardown(() {}, slot: #notice);
    }
  }

  @override
  void dispose() {
    releaseResources();
    _tableScroll.dispose();
    _scrubMs.dispose();
    _stripZoom.dispose();
    _keys.dispose();
    _textFocus.dispose();
    super.dispose();
  }

  // ── 逐句表格的数据 ────────────────────────────────────────────────────────

  /// 逐个按身份比：宿主每次可能包一层新 List，手改一句则只换中间那一条 cue。
  static bool _sameCues(List<AudioCue> a, List<AudioCue> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  List<VideoSubtitleStudioRow> _tableRows() {
    final List<AudioCue> primary = _ref.primaryCues();
    final List<AudioCue> secondary = _showSecondary
        ? _ref.secondaryCues()
        : const <AudioCue>[];
    final int shift = _ref.secondaryPositionMs() - _ref.primaryPositionMs();
    final List<AudioCue>? cachedPrimary = _rowsPrimary;
    final List<AudioCue>? cachedSecondary = _rowsSecondary;
    if (cachedPrimary != null &&
        cachedSecondary != null &&
        _rowsShift == shift &&
        _sameCues(cachedPrimary, primary) &&
        _sameCues(cachedSecondary, secondary)) {
      return _rows;
    }
    _rowsPrimary = primary;
    _rowsSecondary = secondary;
    _rowsShift = shift;
    final int? selected = _selected;
    final AudioCue? picked = selected != null && selected < _rows.length
        ? _sourceOf(_rows[selected].cue)
        : null;
    _rows = videoSubtitleStudioTable(
      primary: primary,
      secondary: secondary,
      secondaryShiftMs: shift,
    );
    // 选中认的是那一句、不是行号：改起点会重排，换了一份字幕则不再有那一句。
    if (picked != null) {
      final int at = _rows.indexWhere(
        (VideoSubtitleStudioRow r) => identical(_sourceOf(r.cue), picked),
      );
      _selected = at < 0 ? null : at;
    }
    return _rows;
  }

  static AudioCue _sourceOf(AudioCue cue) => cue.uneditedCue ?? cue;

  int? _anchorNow() =>
      videoSubtitleStudioAnchorIndex(_tableRows(), _ref.primaryPositionMs());

  /// 逐句动作作用的那一句：选中的，没选时是播放头所在（或刚说完）的一句。
  int? _focusIndex() {
    final int length = _tableRows().length;
    final int? selected = _selected;
    if (selected != null && selected < length) return selected;
    return _anchorNow();
  }

  /// 表格此刻列出的行（搜索筛过）在 [_tableRows] 里的下标。
  List<int> _visibleRows(List<VideoSubtitleStudioRow> rows) => <int>[
    for (final (int i, VideoSubtitleStudioRow row) in rows.indexed)
      if (_query.isEmpty ||
          row.cue.text.toLowerCase().contains(_query) ||
          (row.secondaryText?.toLowerCase().contains(_query) ?? false))
        i,
  ];

  bool get _hasSecondary => _ref.secondaryCues().any(_studioReadable);

  bool get _secondaryColumnShown => _showSecondary && _hasSecondary;

  /// 表格行高固定（主字幕一行 + 可选的对照一行，超长省略）：定高才能按行号直接算出
  /// 滚动位置，全集几百上千句也只建可见的那几行。整句在画面下面看。
  double get _rowExtent => _secondaryColumnShown ? 64 : 48;

  void _onPosition() {
    _stopSpanIfDone();
    final List<VideoSubtitleStudioRow> before = _rows;
    final int? anchor = _anchorNow();
    // 播放器里的字幕被换掉 / 改掉了（生成完成、手改生效）：整页跟着变。
    if (!identical(before, _rows)) setState(() {});
    if (anchor == _anchor) return;
    _anchor = anchor;
    if (_follow) _scrollToAnchor(animate: true);
    if (_usesFrames) {
      final DateTime now = DateTime.now();
      final DateTime? last = _lastAutoCapture;
      if (last == null || now.difference(last) >= _autoCaptureInterval) {
        _lastAutoCapture = now;
        unawaited(_capture());
      }
    }
  }

  void _scrollToAnchor({required bool animate}) =>
      _scrollToRow(_anchor, animate: animate);

  /// 把一行滚到表格中间。筛选着的时候不滚：列出来的是用户在找的句子。
  void _scrollToRow(int? anchor, {required bool animate}) {
    if (anchor == null || _query.isNotEmpty || !_tableScroll.hasClients) return;
    final ScrollPosition position = _tableScroll.position;
    final double extent = _rowExtent;
    final double target =
        (anchor * extent - (position.viewportDimension - extent) / 2).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
    if (!animate) {
      _tableScroll.jumpTo(target);
      return;
    }
    unawaited(
      _tableScroll.animateTo(
        target,
        duration: context.fushiMotion.spatialDefault.duration,
        curve: context.fushiMotion.spatialDefault.curve,
      ),
    );
  }

  void _stopFollowing() {
    if (_follow) setState(() => _follow = false);
  }

  void _toggleFollow() {
    setState(() {
      _follow = !_follow;
      if (_follow) _selected = null;
    });
    if (_follow) {
      _anchor = _anchorNow();
      _scrollToAnchor(animate: true);
    }
  }

  /// 选中一句并跳过去。选中后播放往前走也不换句：要改的始终是选的那一句。
  void _select(int index) {
    final List<VideoSubtitleStudioRow> rows = _tableRows();
    if (index < 0 || index >= rows.length) return;
    setState(() {
      _selected = index;
      _follow = false;
    });
    _stopAtMs = null;
    _ref.jumpToCue?.call(rows[index].cue);
  }

  /// 把选中挪到 [index]，播放头不动。
  void _pin(int index) {
    if (_selected == index && !_follow) return;
    setState(() {
      _selected = index;
      _follow = false;
    });
    _scrollToRow(index, animate: true);
  }

  /// 上 / 下一句：跟随着就只是跳播，选着一句就把选中挪过去。
  void _step(int delta) {
    final List<VideoSubtitleStudioRow> rows = _tableRows();
    final int? from = _focusIndex();
    if (from == null) return;
    final int to = (from + delta).clamp(0, rows.length - 1);
    if (_selected == null && !_editing) {
      _ref.jumpToCue?.call(rows[to].cue);
    } else {
      _select(to);
      _scrollToRow(to, animate: true);
    }
  }

  // ── 打轴 ────────────────────────────────────────────────────────────────

  /// 「逐句改」开着、这条轨也能就地改：画面下面是时间轴与文字框。
  bool get _editing =>
      _task == VideoSubtitleStudioTask.text &&
      _actions.editCue != null &&
      _tableRows().isNotEmpty;

  /// 提交一句的改动。不走 [_run]：打轴是连着按的，不能每次都把别的按钮锁住；先后由
  /// 宿主排队。
  Future<void> _edit(AudioCue cue, {String? text, int? startMs, int? endMs}) =>
      _actions.editCue?.call(cue, text: text, startMs: startMs, endMs: endMs) ??
      Future<void>.value();

  /// 起点设到播放头。播放头已经过了这一句的终点时整句挪过去，时长不变。
  void _markStart() {
    final int? at = _focusIndex();
    if (at == null) return;
    final AudioCue cue = _tableRows()[at].cue;
    final int start = math.max(0, _ref.primaryPositionMs());
    _pin(at);
    unawaited(
      _edit(
        cue,
        startMs: start,
        endMs: start + kSubtitleTimingMinDurationMs <= cue.endMs
            ? null
            : start + (cue.endMs - cue.startMs),
      ),
    );
  }

  /// 终点设到播放头，接着选中下一句（播放头不动，边放边打不会被拽走）。
  void _markEnd() {
    final int? at = _focusIndex();
    if (at == null) return;
    final List<VideoSubtitleStudioRow> rows = _tableRows();
    final AudioCue cue = rows[at].cue;
    final int end = _ref.primaryPositionMs();
    if (end < cue.startMs + kSubtitleTimingMinDurationMs) {
      setState(
        () => _notice = VideoSubtitleStudioNotice(
          message: t.video_subtitle_list_end_before_start,
          severity: ToastSeverity.warning,
        ),
      );
      return;
    }
    unawaited(_edit(cue, endMs: end));
    _pin(math.min(at + 1, rows.length - 1));
  }

  void _replayFocused() {
    final int? at = _focusIndex();
    if (at == null) return;
    _stopAtMs = null;
    unawaited(widget.playback?.replayCue(_tableRows()[at].cue));
  }

  /// 只听句首 / 句尾半秒：切得准不准一听就知道。
  void _playEdge({required bool head}) {
    final int? at = _focusIndex();
    if (at == null) return;
    final AudioCue cue = _tableRows()[at].cue;
    unawaited(
      head
          ? _playSpan(cue.startMs, math.min(cue.startMs + 500, cue.endMs))
          : _playSpan(math.max(cue.startMs, cue.endMs - 500), cue.endMs),
    );
  }

  Future<void> _playSpan(int startMs, int endMs) async {
    final VideoSubtitleStudioPlayback? playback = widget.playback;
    if (playback == null) return;
    final int delay = _ref.delayMs?.call() ?? 0;
    _stopAtMs = null;
    await playback.seek(math.max(0, startMs + delay));
    if (!mounted) return;
    _stopAtMs = endMs + delay;
    if (!playback.isPlaying()) await playback.togglePlay();
  }

  void _stopSpanIfDone() {
    final int? stopAt = _stopAtMs;
    final VideoSubtitleStudioPlayback? playback = widget.playback;
    if (stopAt == null || playback == null) return;
    if (playback.positionMs() < stopAt) return;
    _stopAtMs = null;
    if (playback.isPlaying()) unawaited(playback.togglePlay());
  }

  void _togglePlay() {
    _stopAtMs = null;
    unawaited(widget.playback?.togglePlay());
  }

  void _seekTo(int mediaMs) {
    _stopAtMs = null;
    unawaited(widget.playback?.seek(mediaMs));
  }

  /// 去改这一句：切到「逐句改」并把光标放进文字框。
  void _beginEdit() {
    final int? at = _focusIndex();
    if (at == null) return;
    _setTask(VideoSubtitleStudioTask.text);
    _pin(at);
    schedulePostFrame((_) => _textFocus.requestFocus());
  }

  /// 打轴按键。焦点在输入框里时一律不管；空格 / 回车只在焦点停在页面本身时才收，按钮
  /// 上的照常是按下按钮。方向键留给焦点导航，上下句用 Alt + ↑ / ↓。
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || _tableRows().isEmpty) {
      return KeyEventResult.ignored;
    }
    final BuildContext? focused = FocusManager.instance.primaryFocus?.context;
    if (focused?.findAncestorStateOfType<EditableTextState>() != null) {
      return KeyEventResult.ignored;
    }
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed || keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final LogicalKeyboardKey key = event.logicalKey;
    if (keyboard.isAltPressed) {
      if (key != LogicalKeyboardKey.arrowUp &&
          key != LogicalKeyboardKey.arrowDown) {
        return KeyEventResult.ignored;
      }
      _step(key == LogicalKeyboardKey.arrowUp ? -1 : 1);
      return KeyEventResult.handled;
    }
    final bool playable = widget.playback != null;
    final VoidCallback? action = switch (key) {
      LogicalKeyboardKey.space when playable && node.hasPrimaryFocus =>
        _togglePlay,
      LogicalKeyboardKey.keyS when playable => _replayFocused,
      LogicalKeyboardKey.keyE when playable && _editing => () => _playEdge(
        head: true,
      ),
      LogicalKeyboardKey.keyD when playable && _editing => () => _playEdge(
        head: false,
      ),
      LogicalKeyboardKey.keyZ when _editing => _markStart,
      LogicalKeyboardKey.keyX when _editing => _markEnd,
      LogicalKeyboardKey.keyG when _editing => () => _step(1),
      LogicalKeyboardKey.enter when _editing && node.hasPrimaryFocus =>
        _beginEdit,
      _ => null,
    };
    if (action == null) return KeyEventResult.ignored;
    action();
    return KeyEventResult.handled;
  }

  void _setTask(VideoSubtitleStudioTask task) {
    if (task == _task) return;
    setState(() {
      _task = task;
      if (task == VideoSubtitleStudioTask.source) _sourceBuilt = true;
    });
    // 表格刚随「逐句改」出现时停在当前句上。
    schedulePostFrame((_) {
      _jumpToAnchorNow();
      if (mounted && !_follow) _scrollToRow(_selected, animate: false);
    });
  }

  Future<void> _capture() async {
    final Future<Uint8List?> Function()? capture = _ref.captureFrame;
    if (capture == null || _capturing) return;
    setState(() {
      _capturing = true;
      _frameFailed = false;
    });
    Uint8List? bytes;
    try {
      bytes = await capture();
    } on Exception catch (error, stack) {
      // 截不到就在面板里说「截不到当前画面」，原因留日志可查。
      ErrorLogService.instance.log('video.subtitleStudioFrame', error, stack);
      bytes = null;
    }
    if (!mounted) return;
    setState(() {
      _capturing = false;
      _frame = bytes ?? _frame;
      _frameFailed = bytes == null;
    });
  }

  void _onNotice() {
    final VideoSubtitleStudioNotice? notice = _ref.notice?.call();
    // 提示消失（null）不清：留着最后一条，结果不会一闪而过。
    if (notice == null || !mounted) return;
    setState(() => _notice = notice);
  }

  /// 跑一个工具：留在工作台里跑——期间其它工具不能点，进度与结果由播放页的提示转
  /// 过来显示（[VideoSubtitleStudioReference.notice]），跑完换了主字幕表格当场跟着
  /// 变。工具自己起的弹层（转录、确认）都开在 root navigator 上，盖在工作台之上，
  /// 五个平台同一行为。
  Future<void> _run(String key, Future<void> Function() action) async {
    if (_busyTool != null) return;
    setState(() {
      _busyTool = key;
      _notice = null;
    });
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busyTool = null);
    }
  }

  bool get _bilingual =>
      _ref.primaryLanguage() == SubtitleContentLanguage.bilingualJaZh;

  // ── 版面 ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Future<void> Function(BuildContext context)? exportCopy =
        _actions.exportCopy;
    return FushiPageScaffold(
      title: t.video_subtitle_studio_title,
      // 不叠放：正文是定高版面（表格自己滚、任务栏自己滚），不是单一滚动视图，叠到
      // 页头底下顶部控件会被胶囊盖住。
      extendBodyBehindHeader: false,
      actions: <Widget>[
        if (exportCopy != null)
          KeyedSubtree(
            key: const ValueKey<String>('video-subtitle-studio-export'),
            child: FushiIconButton(
              icon: FushiIcons.save,
              tooltip: t.video_subtitle_studio_save_copy,
              enabled: _busyTool == null && _tableRows().isNotEmpty,
              onTap: () => unawaited(_run('export', () => exportCopy(context))),
            ),
          ),
      ],
      body: Padding(
        padding: withBottomSafeInset(
          context,
          EdgeInsets.fromLTRB(tokens.spacing.card, 4, tokens.spacing.card, 8),
        ),
        child: Focus(
          focusNode: _keys,
          autofocus: true,
          onKeyEvent: _onKey,
          child: FushiEntranceScope(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) =>
                  _layout(context, constraints.biggest),
            ),
          ),
        ),
      ),
    );
  }

  // 「逐句改」时画面以外几块的高度：播放条、时间轴、当前句（时间 + 文字框 + 一行按钮）。
  static const double _transportHeight = 48;
  static const double _stripHeight = 96;
  static const double _stripHeightCompact = 72;
  static const double _editorHeight = 148;

  /// 画面矮于这个就不画：看不清，不如把地方让给时间轴与表格。
  static const double _pictureMinHeight = 96;

  static double _pictureFit(double room, double limit) {
    final double height = math.min(room, limit);
    return height < _pictureMinHeight ? 0 : height;
  }

  Widget _layout(BuildContext context, Size size) {
    final double gap = FushiDesignTokens.of(context).spacing.card;
    final bool editing = _editing;
    switch (videoSubtitleStudioLayoutFor(size)) {
      case VideoSubtitleStudioLayout.wide:
        const double tableMin = 160;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  ..._stage(
                    context,
                    pictureHeight: editing
                        ? _pictureFit(
                            size.height -
                                _transportHeight -
                                _stripHeight -
                                _editorHeight -
                                tableMin,
                            size.height * 0.4,
                          )
                        : size.height * 0.4,
                    stripHeight: _stripHeight,
                    lineActions: true,
                    compact: size.width < 1120,
                  ),
                  Expanded(child: _table(context)),
                ],
              ),
            ),
            SizedBox(width: gap),
            SizedBox(
              width: _taskPaneWidth,
              child: _taskPane(context, tableHere: false),
            ),
          ],
        );
      case VideoSubtitleStudioLayout.short:
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _stage(
                    context,
                    pictureHeight: editing
                        ? _pictureFit(
                            size.height -
                                _transportHeight -
                                _stripHeightCompact -
                                _editorHeight,
                            size.height * 0.5,
                          )
                        : size.height * 0.5,
                    stripHeight: _stripHeightCompact,
                    lineActions: true,
                    compact: true,
                  ),
                ),
              ),
            ),
            SizedBox(width: gap),
            Expanded(child: _taskPane(context, tableHere: true)),
          ],
        );
      case VideoSubtitleStudioLayout.stacked:
        // 状态行 + 任务切换 + 表格工具条 + 至少两行句子。
        const double paneMin = 260;
        // 软键盘弹起后剩得太矮：先让出时间轴与画面，保住正在改的句子与表格。
        final double strip = size.height < 520 ? 0 : _stripHeightCompact;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            ..._stage(
              context,
              pictureHeight: editing
                  ? _pictureFit(
                      size.height -
                          _transportHeight -
                          strip -
                          _editorHeight -
                          paneMin,
                      size.height * 0.26,
                    )
                  : size.height < 440
                  ? 0
                  : size.height * 0.26,
              stripHeight: strip,
              lineActions: _task == VideoSubtitleStudioTask.text,
              compact: true,
            ),
            Expanded(
              child: _taskPane(
                context,
                tableHere: true,
                // 剩得太矮时先省掉「这是哪份字幕」那行，留给表格。
                showStatus: !editing || size.height >= 520,
              ),
            ),
          ],
        );
    }
  }

  Widget _hint(String text, {Key? key}) =>
      Text(text, key: key, style: FushiDesignTokens.of(context).type.metadata);

  // ── 画面 + 播放 + 当前句 ──────────────────────────────────────────────────

  /// [pictureHeight] / [stripHeight] = 0 时不画那一块；[lineActions] = 当前句下面摆不摆
  /// 逐句动作；[compact] = 逐句动作只给图标。
  List<Widget> _stage(
    BuildContext context, {
    required double pictureHeight,
    required double stripHeight,
    required bool lineActions,
    required bool compact,
  }) {
    final VideoSubtitleStudioPlayback? playback = widget.playback;
    final bool editing = _editing;
    return <Widget>[
      if (pictureHeight > 0 &&
          (playback?.picture != null || _ref.captureFrame != null))
        FushiStaggeredEntrance(
          index: 0,
          child: _picture(context, pictureHeight),
        ),
      if (playback != null)
        ListenableBuilder(
          listenable: Listenable.merge(<Listenable>[_ref.listenable, _scrubMs]),
          builder: (BuildContext context, _) => _transport(context, playback),
        ),
      if (editing && stripHeight > 0 && playback != null)
        SubtitleTimingStrip(
          key: const ValueKey<String>('video-subtitle-studio-strip'),
          height: stripHeight,
          listenable: _ref.listenable,
          positionMs: playback.positionMs,
          delayMs: () => _ref.delayMs?.call() ?? 0,
          durationMs: playback.durationMs,
          cues: () => <AudioCue>[
            for (final VideoSubtitleStudioRow row in _tableRows()) row.cue,
          ],
          focus: _focusIndex,
          onSelect: (int index) {
            _keys.requestFocus();
            _pin(index);
          },
          onSeek: (int ms) {
            _keys.requestFocus();
            _seekTo(ms);
          },
          onTimingChanged: (AudioCue cue, SubtitleTimingSpan span) =>
              _edit(cue, startMs: span.startMs, endMs: span.endMs),
          loadWaveform: _actions.loadWaveform,
          zoom: _stripZoom,
        ),
      ListenableBuilder(
        listenable: _ref.listenable,
        builder: (BuildContext context, _) => editing
            ? _lineEditor(
                context,
                compact: compact,
                zoomable: stripHeight > 0 && playback != null,
              )
            : _currentLine(context, actions: lineActions),
      ),
    ];
  }

  /// 「逐句改」的当前句：时间、就地改的文字、打点按钮（与按键一一对应）。
  Widget _lineEditor(
    BuildContext context, {
    required bool compact,
    required bool zoomable,
  }) {
    final int? focus = _focusIndex();
    if (focus == null) return const SizedBox.shrink();
    final VideoSubtitleStudioRow row = _tableRows()[focus];
    final AudioCue cue = row.cue;
    final Future<void> Function(AudioCue cue)? restore = _actions.restoreCue;
    final bool playable = widget.playback != null;
    Widget button(
      String key,
      IconData icon,
      String label,
      VoidCallback onTap, {
      bool iconOnly = false,
    }) {
      final ValueKey<String> id = ValueKey<String>(
        'video-subtitle-studio-$key',
      );
      final bool enabled = _busyTool == null;
      if (compact || iconOnly) {
        return KeyedSubtree(
          key: id,
          child: FushiIconButton(
            icon: icon,
            tooltip: label,
            enabled: enabled,
            onTap: onTap,
          ),
        );
      }
      return FushiPressScale(
        child: FushiOutlinedButton.icon(
          key: id,
          icon: FushiIcon(icon, size: 18),
          label: Text(label),
          onPressed: enabled ? onTap : null,
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
      child: Column(
        key: const ValueKey<String>('video-subtitle-studio-line'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 4,
        children: <Widget>[
          _lineTime(context, focus, cue),
          _CueTextField(
            key: _textField,
            cue: cue,
            focusNode: _textFocus,
            onEditing: () {
              final int? at = _focusIndex();
              if (at != null) _pin(at);
            },
            onCommit: (AudioCue cue, String text) =>
                unawaited(_edit(cue, text: text)),
            onNext: () => _step(1),
            onExit: _keys.requestFocus,
          ),
          // 图标一行放不下时横着滚，不换行：换行会把表格挤没。
          HorizontalDragScrollable(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: compact ? 0 : 8,
                children: <Widget>[
                  button(
                    'set-start',
                    FushiIcons.firstPage,
                    t.video_subtitle_studio_line_start_here,
                    _markStart,
                  ),
                  button(
                    'set-end',
                    FushiIcons.lastPage,
                    t.video_subtitle_studio_line_end_next,
                    _markEnd,
                  ),
                  if (playable) ...<Widget>[
                    button(
                      'play-head',
                      FushiIcons.fastRewind,
                      t.video_subtitle_studio_play_head,
                      () => _playEdge(head: true),
                      iconOnly: true,
                    ),
                    button(
                      'play-tail',
                      FushiIcons.fastForward,
                      t.video_subtitle_studio_play_tail,
                      () => _playEdge(head: false),
                      iconOnly: true,
                    ),
                  ],
                  if (restore != null && cue.uneditedCue != null)
                    button(
                      'restore',
                      FushiIcons.undo,
                      t.video_subtitle_studio_line_restore,
                      () {
                        _textField.currentState?.showSource();
                        unawaited(_run('restore', () => restore(cue)));
                      },
                    ),
                  if (zoomable) ...<Widget>[
                    button(
                      'zoom-out',
                      FushiIcons.zoomOut,
                      t.video_subtitle_waveform_zoom_out,
                      _stripZoom.zoomOut,
                      iconOnly: true,
                    ),
                    button(
                      'zoom-in',
                      FushiIcons.zoomIn,
                      t.video_subtitle_waveform_zoom_in,
                      _stripZoom.zoomIn,
                      iconOnly: true,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _lineTime(BuildContext context, int index, AudioCue cue) => Text(
    '${index + 1} · ${videoSubtitleStudioTimecode(cue.startMs)} – '
    '${videoSubtitleStudioTimecode(cue.endMs)} · '
    '${((cue.endMs - cue.startMs) / 1000).toStringAsFixed(1)}s',
    style: context.fushiType.labelSmall.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    ),
  );

  Widget _picture(BuildContext context, double height) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final VideoSubtitleStudioPlayback? playback = widget.playback;
    final WidgetBuilder? live = playback?.picture;
    final Uint8List? frame = _frame;
    final Widget content = live != null
        ? KeyedSubtree(
            key: const ValueKey<String>('video-subtitle-studio-picture'),
            child: live(context),
          )
        : frame != null
        ? Image.memory(
            frame,
            key: const ValueKey<String>('video-subtitle-studio-frame-image'),
            fit: BoxFit.contain,
            gaplessPlayback: true,
          )
        : Center(
            child: _frameFailed
                ? _hint(t.video_subtitle_studio_frame_unavailable)
                : const SizedBox(
                    width: 120,
                    child: FushiLinearProgressIndicator(),
                  ),
          );
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: height),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(tokens.radii.control),
            child: ColoredBox(color: tokens.surfaces.overlay, child: content),
          ),
        ),
      ),
    );
  }

  Widget _transport(
    BuildContext context,
    VideoSubtitleStudioPlayback playback,
  ) {
    final int? focus = _focusIndex();
    final bool hasLines = focus != null;
    final int duration = playback.durationMs();
    final double max = duration <= 0 ? 1 : duration.toDouble();
    final double value = (_scrubMs.value ?? playback.positionMs().toDouble())
        .clamp(0, max);
    Widget button(
      String key,
      IconData icon,
      String tooltip,
      VoidCallback onTap, {
      bool enabled = true,
    }) => KeyedSubtree(
      key: ValueKey<String>('video-subtitle-studio-$key'),
      child: FushiIconButton(
        icon: icon,
        tooltip: tooltip,
        enabled: enabled,
        onTap: onTap,
      ),
    );
    return Row(
      children: <Widget>[
        button(
          'prev',
          FushiIcons.skipPrevious,
          t.video_double_tap_prev_cue,
          () => _step(-1),
          enabled: hasLines,
        ),
        button(
          'play',
          playback.isPlaying() ? FushiIcons.pause : FushiIcons.play,
          t.video_control_play_pause,
          _togglePlay,
        ),
        button(
          'next',
          FushiIcons.skipNext,
          t.video_double_tap_next_cue,
          () => _step(1),
          enabled: hasLines,
        ),
        button(
          'replay',
          FushiIcons.replay,
          t.video_subtitle_replay,
          _replayFocused,
          enabled: hasLines,
        ),
        Expanded(
          child: KeyedSubtree(
            key: const ValueKey<String>('video-subtitle-studio-seek'),
            child: adaptiveSlider(
              context: context,
              value: value,
              max: max,
              label: videoSubtitleStudioTimecode(value.round()),
              onChanged: duration <= 0
                  ? null
                  : (double v) => _scrubMs.value = v,
              onChangeEnd: (double v) {
                _scrubMs.value = null;
                _seekTo(v.round());
              },
            ),
          ),
        ),
      ],
    );
  }

  /// 逐句动作作用的那一句，整句显示。
  Widget _currentLine(BuildContext context, {required bool actions}) {
    final int? focus = _focusIndex();
    if (focus == null) return const SizedBox.shrink();
    final ColorScheme colors = Theme.of(context).colorScheme;
    final VideoSubtitleStudioRow row = _tableRows()[focus];
    final AudioCue cue = row.cue;
    final String? secondary = row.secondaryText;
    final List<Widget> buttons = actions ? _lineActions(cue) : const <Widget>[];
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
      child: Column(
        key: const ValueKey<String>('video-subtitle-studio-line'),
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: <Widget>[
          _lineTime(context, focus, cue),
          Text(
            cue.text.trim(),
            key: const ValueKey<String>('video-subtitle-studio-line-text'),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: context.fushiType.titleMediumEmphasized,
          ),
          if (secondary != null && _secondaryColumnShown)
            Text(
              secondary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.fushiType.bodyMedium.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          if (buttons.isNotEmpty)
            Wrap(spacing: 8, runSpacing: 4, children: buttons),
        ],
      ),
    );
  }

  List<Widget> _lineActions(AudioCue cue) {
    final Future<void> Function(AudioCue cue, int startMs)? start =
        _actions.setCueStart;
    final Future<void> Function(AudioCue cue)? restore = _actions.restoreCue;
    return <Widget>[
      if (_actions.editCue != null)
        _lineButton(
          'edit',
          FushiIcons.edit,
          t.video_subtitle_list_edit,
          () async => _beginEdit(),
        ),
      if (start != null && _actions.cueStartEditable)
        _lineButton(
          'set-start',
          FushiIcons.flag,
          t.video_subtitle_studio_line_start_here,
          () => start(cue, _ref.primaryPositionMs()),
        ),
      if (restore != null && cue.uneditedCue != null)
        _lineButton(
          'restore',
          FushiIcons.undo,
          t.video_subtitle_studio_line_restore,
          () => restore(cue),
        ),
    ];
  }

  Widget _lineButton(
    String key,
    IconData icon,
    String label,
    Future<void> Function() action,
  ) => FushiPressScale(
    child: FushiOutlinedButton.icon(
      key: ValueKey<String>('video-subtitle-studio-$key'),
      icon: FushiIcon(icon, size: 18),
      label: Text(label),
      onPressed: _busyTool == null ? () => unawaited(_run(key, action)) : null,
    ),
  );

  // ── 逐句表格 ──────────────────────────────────────────────────────────────

  /// [tools]：没有任务栏说明的版面里，这一类的工具收在表格工具条左边。
  Widget _table(
    BuildContext context, {
    List<_StudioTool> tools = const <_StudioTool>[],
  }) {
    if (_tableRows().isEmpty) {
      return Align(
        alignment: AlignmentDirectional.topStart,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: _hint(
            t.video_subtitle_studio_no_primary,
            key: const ValueKey<String>('video-subtitle-studio-no-primary'),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _tableBar(context, tools),
        Expanded(
          child: ListenableBuilder(
            listenable: _ref.listenable,
            builder: (BuildContext context, _) => _tableList(context),
          ),
        ),
      ],
    );
  }

  Widget _tableBar(BuildContext context, List<_StudioTool> tools) => Row(
    children: <Widget>[
      Expanded(
        child: _searching
            ? FushiSearchBar(
                key: const ValueKey<String>('video-subtitle-studio-search-bar'),
                hintText: t.video_subtitle_list_search_hint,
                autofocus: true,
                onQueryChanged: (String value) =>
                    setState(() => _query = value.trim().toLowerCase()),
              )
            : Row(
                children: <Widget>[
                  for (final _StudioTool tool in tools)
                    KeyedSubtree(
                      key: ValueKey<String>(
                        'video-subtitle-studio-${tool.key}',
                      ),
                      child: FushiIconButton(
                        icon: tool.icon,
                        tooltip: tool.title,
                        enabled: tool.action != null && _busyTool == null,
                        onTap: () {
                          if (tool.action
                              case final Future<void> Function() action) {
                            unawaited(_run(tool.key, action));
                          }
                        },
                      ),
                    ),
                ],
              ),
      ),
      KeyedSubtree(
        key: const ValueKey<String>('video-subtitle-studio-search'),
        child: FushiIconButton(
          icon: FushiIcons.search,
          tooltip: t.video_subtitle_list_search,
          selected: _searching,
          onTap: () => setState(() {
            _searching = !_searching;
            _query = '';
          }),
        ),
      ),
      if (_hasSecondary)
        KeyedSubtree(
          key: const ValueKey<String>('video-subtitle-studio-secondary'),
          child: FushiIconButton(
            icon: FushiIcons.language,
            tooltip: t.video_subtitle_studio_show_secondary,
            selected: _showSecondary,
            onTap: () => setState(() => _showSecondary = !_showSecondary),
          ),
        ),
      KeyedSubtree(
        key: const ValueKey<String>('video-subtitle-studio-follow'),
        child: FushiIconButton(
          icon: FushiIcons.myLocation,
          tooltip: t.video_subtitle_studio_follow_playhead,
          selected: _follow,
          onTap: _toggleFollow,
        ),
      ),
    ],
  );

  Widget _tableList(BuildContext context) {
    final List<VideoSubtitleStudioRow> rows = _tableRows();
    final List<int> visible = _visibleRows(rows);
    if (visible.isEmpty) {
      return Align(
        alignment: AlignmentDirectional.topStart,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: _hint(t.video_subtitle_list_search_empty),
        ),
      );
    }
    final int positionMs = _ref.primaryPositionMs();
    final bool showSecondary = _secondaryColumnShown;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) =>
          NotificationListener<ScrollStartNotification>(
            // 手指 / 鼠标拖表格 = 用户要自己看别处，停止跟随。程序滚动
            // （animateTo）没有 dragDetails，不会误关。
            onNotification: (ScrollStartNotification notification) {
              if (notification.dragDetails != null) _stopFollowing();
              return false;
            },
            child: Listener(
              // 滚轮 / 触控板滚动不带 dragDetails，单独收。
              onPointerSignal: (_) => _stopFollowing(),
              child: ListView.builder(
                key: const ValueKey<String>('video-subtitle-studio-table'),
                controller: _tableScroll,
                itemExtent: _rowExtent,
                itemCount: visible.length,
                itemBuilder: (BuildContext context, int at) => _tableRow(
                  context,
                  visible[at],
                  rows[visible[at]],
                  current: videoSubtitleStudioRowIsCurrent(
                    rows[visible[at]],
                    positionMs,
                  ),
                  showSecondary: showSecondary,
                  // 窄屏放不下「时长」一列：先保正文。
                  compact: constraints.maxWidth < 480,
                ),
              ),
            ),
          ),
    );
  }

  Widget _tableRow(
    BuildContext context,
    int index,
    VideoSubtitleStudioRow row, {
    required bool current,
    required bool showSecondary,
    required bool compact,
  }) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final AudioCue cue = row.cue;
    final bool selected = _selected == index;
    final TextStyle mono = context.fushiType.labelSmall.copyWith(
      color: colors.onSurfaceVariant,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    final BorderRadius radius = BorderRadius.circular(tokens.radii.control);
    return Material(
      key: ValueKey<String>('video-subtitle-studio-row-$index'),
      // 底色 = 正在说的一句；描边 = 选中、逐句动作作用的一句。
      color: current ? colors.secondaryContainer : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: selected
            ? BorderSide(color: colors.primary, width: 2)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          _keys.requestFocus();
          _select(index);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: <Widget>[
              SizedBox(width: 40, child: Text('${index + 1}', style: mono)),
              SizedBox(
                width: 76,
                child: Text(
                  videoSubtitleStudioTimecode(cue.startMs),
                  style: mono,
                ),
              ),
              if (!compact)
                SizedBox(
                  width: 52,
                  child: Text(
                    '${((cue.endMs - cue.startMs) / 1000).toStringAsFixed(1)}s',
                    style: mono,
                  ),
                ),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      cue.text.trim().replaceAll('\n', ' '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: current
                          ? context.fushiType.titleSmallEmphasized
                          : context.fushiType.bodyMedium,
                    ),
                    if (showSecondary)
                      Text(
                        (row.secondaryText ?? '—').replaceAll('\n', ' '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.fushiType.bodySmall.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              if (cue.uneditedCue != null)
                Semantics(
                  label: t.video_subtitle_studio_line_edited,
                  child: FushiIcon(
                    FushiIcons.edit,
                    key: ValueKey<String>(
                      'video-subtitle-studio-edited-$index',
                    ),
                    size: 16,
                    color: colors.primary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ── 任务栏 ────────────────────────────────────────────────────────────────

  /// [tableHere]：版面里没有常驻表格，「逐句改」自己带一张。
  Widget _taskPane(
    BuildContext context, {
    required bool tableHere,
    bool showStatus = true,
  }) {
    final VideoSubtitleStudioNotice? notice = _notice;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (showStatus)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
            child: ListenableBuilder(
              listenable: _ref.listenable,
              builder: (BuildContext context, _) => _hint(
                _statusText(),
                key: const ValueKey<String>('video-subtitle-studio-language'),
              ),
            ),
          ),
        KeyedSubtree(
          key: const ValueKey<String>('video-subtitle-studio-tasks'),
          child: adaptiveSegmentedButton<VideoSubtitleStudioTask>(
            context: context,
            segments: <ButtonSegment<VideoSubtitleStudioTask>>[
              for (final VideoSubtitleStudioTask task
                  in VideoSubtitleStudioTask.values)
                ButtonSegment<VideoSubtitleStudioTask>(
                  value: task,
                  label: Text(_taskLabel(task)),
                ),
            ],
            selected: <VideoSubtitleStudioTask>{_task},
            onSelectionChanged: (Set<VideoSubtitleStudioTask> s) =>
                _setTask(s.first),
          ),
        ),
        if (_busyTool != null)
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 12, 4, 0),
            child: FushiLinearProgressIndicator(
              key: ValueKey<String>('video-subtitle-studio-busy'),
            ),
          ),
        if (notice != null) _noticeRow(context, notice),
        const SizedBox(height: 8),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              if (_sourceBuilt)
                Visibility(
                  visible: _task == VideoSubtitleStudioTask.source,
                  maintainState: true,
                  child: _scroll(_sourceTask(context)),
                ),
              if (_task == VideoSubtitleStudioTask.timing)
                _scroll(_timingTask(context)),
              if (_task == VideoSubtitleStudioTask.text)
                _textTask(context, tableHere: tableHere),
            ],
          ),
        ),
      ],
    );
  }

  String _taskLabel(VideoSubtitleStudioTask task) => switch (task) {
    VideoSubtitleStudioTask.source => t.video_subtitle_studio_task_source,
    VideoSubtitleStudioTask.timing => t.video_subtitle_studio_task_timing,
    VideoSubtitleStudioTask.text => t.video_subtitle_studio_task_text,
  };

  /// 一行说清现在是哪份字幕：语言、句数、整体偏移。
  String _statusText() {
    final int count = _tableRows().length;
    if (count == 0) return t.video_subtitle_studio_no_primary;
    final int delay = _ref.delayMs?.call() ?? 0;
    return <String>[
      videoSubtitleStudioLanguageLabel(_ref.primaryLanguage()),
      t.video_subtitle_studio_line_count(n: count),
      if (delay != 0)
        t.video_subtitle_studio_offset(ms: delay > 0 ? '+$delay' : '$delay'),
    ].join(' · ');
  }

  Widget _scroll(List<Widget> children) => SingleChildScrollView(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final (int i, Widget child) in children.indexed)
          FushiStaggeredEntrance(index: i, child: child),
      ],
    ),
  );

  Widget _sectionTitle(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
    child: Text(label, style: context.fushiType.titleSmallEmphasized),
  );

  Widget _noticeRow(BuildContext context, VideoSubtitleStudioNotice notice) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final IconData? icon = toastSeverityPalette(notice.severity)?.icon;
    // 图标形状区分四态（灰阶屏上颜色会塌）；颜色取主题色，深浅主题下都够对比。
    final Color tint = switch (notice.severity) {
      ToastSeverity.error => colors.error,
      ToastSeverity.warning => colors.tertiary,
      _ => colors.primary,
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
      child: Row(
        key: const ValueKey<String>('video-subtitle-studio-notice'),
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: <Widget>[
          if (icon != null) FushiIcon(icon, size: 18, color: tint),
          Expanded(
            child: Text(notice.message, style: context.fushiType.bodyMedium),
          ),
        ],
      ),
    );
  }

  /// 一组动作行；[_StudioTool.action] 为 null 时置灰，说明写在 hint 里。
  List<Widget> _toolRows(List<_StudioTool> tools) => <Widget>[
    for (final (int i, _StudioTool tool) in tools.indexed)
      FushiGroupedListItem(
        index: i,
        count: tools.length,
        child: FushiPressScale(
          child: FushiListTileControl(
            key: ValueKey<String>('video-subtitle-studio-${tool.key}'),
            leading: FushiIcon(tool.icon),
            title: Text(tool.title),
            subtitle: tool.hint == null ? null : Text(tool.hint!),
            enabled: tool.action != null && _busyTool == null,
            onTap: switch (tool.action) {
              null => null,
              final Future<void> Function() action => () => unawaited(
                _run(tool.key, action),
              ),
            },
          ),
        ),
      ),
  ];

  // ── 换字幕 ────────────────────────────────────────────────────────────────

  /// 生成排最前：多数人来这里就是要它。面板里直接列着语言、模型、AI 校对和它的三样参考。
  List<Widget> _sourceTask(BuildContext context) {
    final VideoSubtitleStudioAiReference? ai = widget.aiReference;
    final WidgetBuilder? generatePanel = _actions.generatePanel;
    final List<_StudioTool> existing = <_StudioTool>[
      if (_actions.searchOnline != null)
        (
          key: 'search-online',
          icon: FushiIcons.cloudDownload,
          title: t.video_subtitle_search_open,
          hint: t.video_subtitle_studio_search_hint,
          action: _actions.searchOnline,
        ),
      if (_actions.importFile != null)
        (
          key: 'import',
          icon: FushiIcons.importFile,
          title: t.video_subtitle_import_file,
          hint: null,
          action: _actions.importFile,
        ),
    ];
    return <Widget>[
      _sectionTitle(t.video_subtitle_ai_generate_title),
      if (generatePanel != null)
        KeyedSubtree(
          key: const ValueKey<String>('video-subtitle-studio-generate-panel'),
          child: generatePanel(context),
        )
      else ...<Widget>[
        ..._toolRows(<_StudioTool>[
          (
            key: 'generate',
            icon: FushiIcons.subtitles,
            title: t.video_subtitle_ai_generate_title,
            hint: _actions.generate == null
                ? t.video_subtitle_studio_needs_audio
                : t.video_subtitle_generate_entry_hint,
            action: _actions.generate,
          ),
        ]),
        // 面板自己带着参考开关；没有面板时在这里说明。
        if (ai != null) ...<Widget>[
          _sectionTitle(t.video_subtitle_studio_ai_label),
          ..._aiRows(context, ai),
        ],
      ],
      if (existing.isNotEmpty) ...<Widget>[
        _sectionTitle(t.video_subtitle_studio_existing_label),
        ..._toolRows(existing),
      ],
    ];
  }

  Future<void> _setAiFrames(VideoSubtitleStudioAiReference ai, bool on) async {
    await ai.setFramesEnabled(context, on);
    if (mounted) setState(() {});
  }

  /// 副字幕的语言名（给「其它语言字幕」那行）；没选副字幕 → null。
  String? _secondaryLanguageLabel() {
    final List<AudioCue> secondary = _ref.secondaryCues();
    final String text = <String>[
      for (final AudioCue c in secondary)
        if (_studioReadable(c)) c.text,
    ].join('\n');
    if (text.isEmpty) return null;
    return videoSubtitleStudioLanguageLabel(
      detectSubtitleContentLanguage(text),
    );
  }

  List<Widget> _aiRows(
    BuildContext context,
    VideoSubtitleStudioAiReference ai,
  ) {
    final VideoSubtitleStudioFramesProblem? problem = ai.framesProblem();
    final bool framesOn = ai.framesEnabled();
    final String framesHint = switch (problem) {
      null => t.video_subtitle_ai_frames_hint,
      VideoSubtitleStudioFramesProblem.noProvider =>
        t.video_subtitle_ai_no_provider,
      VideoSubtitleStudioFramesProblem.providerRejectsImages =>
        t.video_subtitle_ai_frames_unsupported,
      VideoSubtitleStudioFramesProblem.notLocalFile =>
        t.video_subtitle_studio_ai_frames_not_local,
    };
    final bool framesLocked =
        problem == VideoSubtitleStudioFramesProblem.notLocalFile;
    final String? secondaryLanguage = _secondaryLanguageLabel();
    return <Widget>[
      FushiGroupedListItem(
        index: 0,
        count: 2,
        child: FushiListTileControl(
          key: const ValueKey<String>('video-subtitle-studio-ai-frames'),
          leading: const FushiIcon(FushiIcons.image),
          title: Text(t.video_subtitle_ai_frames_label),
          subtitle: Text(
            framesHint,
            key: const ValueKey<String>('video-subtitle-studio-ai-frames-hint'),
          ),
          enabled: !framesLocked,
          trailing: KeyedSubtree(
            key: const ValueKey<String>(
              'video-subtitle-studio-ai-frames-switch',
            ),
            child: adaptiveSwitch(
              context: context,
              value: framesOn && !framesLocked,
              onChanged: framesLocked
                  ? null
                  : (bool v) => unawaited(_setAiFrames(ai, v)),
            ),
          ),
        ),
      ),
      FushiGroupedListItem(
        index: 1,
        count: 2,
        child: FushiListTileControl(
          key: const ValueKey<String>('video-subtitle-studio-ai-subtitles'),
          leading: const FushiIcon(FushiIcons.language),
          title: Text(t.video_subtitle_studio_show_secondary),
          subtitle: Text(
            secondaryLanguage == null
                ? t.video_subtitle_studio_ai_subtitles_auto
                : t.video_subtitle_studio_ai_subtitles_secondary(
                    language: secondaryLanguage,
                  ),
            key: const ValueKey<String>(
              'video-subtitle-studio-ai-subtitles-hint',
            ),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
        child: _hint(
          t.video_subtitle_studio_ai_scope_hint,
          key: const ValueKey<String>('video-subtitle-studio-ai-scope'),
        ),
      ),
    ];
  }

  // ── 对时间 ────────────────────────────────────────────────────────────────

  List<Widget> _timingTask(BuildContext context) {
    final bool hasLines = _tableRows().isNotEmpty;
    final WidgetBuilder? timingPanel = _actions.timingPanel;
    final Future<void> Function(AudioCue cue)? align = _actions.alignToCue;
    final bool video = _actions.toolset == VideoSubtitleStudioToolset.video;
    if (video && !hasLines) {
      return <Widget>[_hint(t.video_subtitle_studio_nothing_to_fix)];
    }
    return <Widget>[
      if (align != null)
        ListenableBuilder(
          listenable: _ref.listenable,
          builder: (BuildContext context, _) {
            final int? focus = _focusIndex();
            final AudioCue? cue = focus == null
                ? null
                : _tableRows()[focus].cue;
            return Column(
              children: _toolRows(<_StudioTool>[
                (
                  key: 'align-here',
                  icon: FushiIcons.flag,
                  title: t.video_subtitle_studio_align_here,
                  hint: t.video_subtitle_studio_align_here_hint(
                    text: cue?.text.trim().replaceAll('\n', ' ') ?? '',
                  ),
                  action: cue == null ? null : () => align(cue),
                ),
              ]),
            );
          },
        ),
      if (timingPanel != null)
        KeyedSubtree(
          key: const ValueKey<String>('video-subtitle-studio-timing-panel'),
          child: timingPanel(context),
        ),
      if (video) _sectionTitle(t.video_subtitle_studio_drift_label),
      ..._toolRows(<_StudioTool>[
        if (video) ...<_StudioTool>[
          (
            key: 'retime',
            icon: FushiIcons.modelTraining,
            title: t.video_subtitle_retime_action,
            hint: _actions.retime == null
                ? t.video_subtitle_studio_needs_audio
                : t.video_subtitle_studio_retime_hint,
            action: _actions.retime,
          ),
          (
            key: 'align',
            icon: FushiIcons.sync,
            title: t.video_subtitle_reference_sync_action,
            hint: _actions.alignEmbedded == null
                ? t.video_subtitle_studio_needs_local_file
                : t.video_subtitle_studio_align_hint,
            action: _actions.alignEmbedded,
          ),
        ] else
          (
            key: 'sync-plain',
            icon: FushiIcons.timer,
            title: t.music_lyrics_auto_sync_action,
            hint: _actions.plainTextSyncable
                ? t.music_lyrics_auto_sync_hint
                : t.music_lyrics_auto_sync_not_plain,
            action: _actions.plainTextSyncable ? _actions.syncPlainText : null,
          ),
      ]),
    ];
  }

  // ── 逐句改 ────────────────────────────────────────────────────────────────

  Widget _textTask(BuildContext context, {required bool tableHere}) {
    final bool hasLines = _tableRows().isNotEmpty;
    final List<_StudioTool> tools = <_StudioTool>[
      // 只在当前字幕真是中日双语时才列：别的字幕没有东西可拆。
      if (_bilingual && _actions.splitBilingual != null)
        (
          key: 'split',
          icon: FushiIcons.splitscreen,
          title: t.video_subtitle_studio_split_action,
          hint: t.video_subtitle_studio_split_hint,
          action: _actions.splitBilingual,
        ),
      // 不能就地改字的宿主（音乐歌词）：改的是导出的那一份。
      if (hasLines && _actions.editCue == null)
        (
          key: 'edit-export',
          icon: FushiIcons.edit,
          title: t.video_subtitle_studio_edit_export,
          hint: t.video_subtitle_studio_export_hint,
          action: () async {
            await openSubtitleExportEditor(
              context: context,
              timeline: _ref.primaryCues(),
              sourcePath: _ref.exportSourcePath?.call(),
            );
          },
        ),
    ];
    if (tableHere && hasLines) return _table(context, tools: tools);
    return _scroll(<Widget>[
      if (!hasLines) _hint(t.video_subtitle_studio_nothing_to_fix),
      if (_editing) ...<Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: _hint(t.video_subtitle_studio_text_hint),
        ),
        _sectionTitle(t.video_subtitle_studio_keys_label),
        for (final (String keys, String label) in _keyHelp())
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: 96,
                  child: Text(
                    keys,
                    style: context.fushiType.labelLargeEmphasized,
                  ),
                ),
                Expanded(
                  child: Text(label, style: context.fushiType.bodyMedium),
                ),
              ],
            ),
          ),
      ],
      ..._toolRows(tools),
    ]);
  }

  /// 与 [_onKey] 对应的按键表。
  List<(String, String)> _keyHelp() => <(String, String)>[
    if (widget.playback != null) ...<(String, String)>[
      ('Space', t.video_control_play_pause),
      ('S', t.video_subtitle_replay),
      ('E / D', t.video_subtitle_studio_key_edges),
    ],
    ('Z', t.video_subtitle_studio_line_start_here),
    ('X', t.video_subtitle_studio_line_end_next),
    ('G', t.video_double_tap_next_cue),
    ('Alt + ↑ / ↓', t.video_subtitle_studio_key_step),
    ('Enter', t.video_subtitle_studio_key_text),
    ('Esc', t.video_subtitle_studio_key_exit),
  ];
}

/// 当前句的文字框：就地改。Enter 保存并到下一句（Shift + Enter 换行），Esc 放弃这次输入
/// 并回到打轴按键；失焦、换句、关页面时也保存。清空不算改动（删句子不在这里做）。
class _CueTextField extends StatefulWidget {
  const _CueTextField({
    super.key,
    required this.cue,
    required this.focusNode,
    required this.onEditing,
    required this.onCommit,
    required this.onNext,
    required this.onExit,
  });

  final AudioCue cue;
  final FocusNode focusNode;

  /// 光标进来了：把这一句钉住，播放往前走也不换句。
  final VoidCallback onEditing;
  final void Function(AudioCue cue, String text) onCommit;
  final VoidCallback onNext;
  final VoidCallback onExit;

  @override
  State<_CueTextField> createState() => _CueTextFieldState();
}

class _CueTextFieldState extends State<_CueTextField>
    with StateResourceScope<_CueTextField> {
  late final TextEditingController _text = TextEditingController(
    text: widget.cue.text,
  );

  /// 已经提交过的（或字幕里现有的）文字。提交是异步落库的，换句、失焦可能紧接着再来
  /// 一次，跟它一样就不重复提交；自己提交的结果回来时也不动正在输入的内容。
  late String _saved;

  /// 已经提交、等这一帧过去再交给页面的保存。
  final List<VoidCallback> _saves = <VoidCallback>[];

  @override
  void initState() {
    super.initState();
    _saved = widget.cue.text;
    listenTo(widget.focusNode, _onFocus);
  }

  @override
  void didUpdateWidget(_CueTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final AudioCue old = oldWidget.cue;
    final AudioCue now = widget.cue;
    if (!identical(old.uneditedCue ?? old, now.uneditedCue ?? now)) {
      _commit(oldWidget);
      _text.text = _saved = now.text;
    } else if (old.text != now.text) {
      if (now.text != _saved) _text.text = now.text;
      _saved = now.text;
    }
  }

  @override
  void dispose() {
    releaseResources();
    _commit(widget);
    // 登记过的微任务到这里就不跑了：用户改过的字不能跟着页面一起丢，剩下的在这里交出去。
    if (_saves.isNotEmpty) scheduleMicrotask(_flushSaves);
    _text.dispose();
    super.dispose();
  }

  /// 要还原这一句：框里换回字幕源的原文，没提交的输入作废——晚到的失焦保存不能把它又
  /// 写回来。
  void showSource() => _text.text = _saved = widget.cue.sourceText;

  void _onFocus() {
    if (widget.focusNode.hasFocus) {
      widget.onEditing();
    } else {
      _commit(widget);
    }
  }

  void _commit(_CueTextField from) {
    final String text = _text.text.trim();
    if (text.isEmpty || text == _saved.trim()) return;
    _saved = text;
    // 可能在 build / dispose 里（换句、关页面）：保存会通知整页，挪出这一帧。
    _saves.add(() => from.onCommit(from.cue, text));
    scheduleScopedMicrotask(_flushSaves);
  }

  void _flushSaves() {
    final List<VoidCallback> saves = List<VoidCallback>.of(_saves);
    _saves.clear();
    for (final VoidCallback save in saves) {
      save();
    }
  }

  void _submit() {
    _commit(widget);
    widget.onNext();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // 输入法还在选字：回车 / Esc 归它。
    final TextEditingValue value = _text.value;
    if (value.isComposingRangeValid && !value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _text.text = widget.cue.text;
      widget.onExit();
      return KeyEventResult.handled;
    }
    if (event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isShiftPressed) {
      final TextSelection at = value.selection;
      if (at.isValid) {
        _text.value = value.replaced(
          TextRange(start: at.start, end: at.end),
          '\n',
        );
      }
    } else {
      _submit();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _onKey,
    child: FushiTextField(
      key: const ValueKey<String>('video-subtitle-studio-line-text'),
      controller: _text,
      focusNode: widget.focusNode,
      minLines: 1,
      maxLines: 2,
      showInputAssist: false,
      textInputAction: TextInputAction.done,
      // 软键盘的「完成」：同样保存并到下一句，光标留在框里接着改。
      onSubmitted: (_) {
        _submit();
        widget.focusNode.requestFocus();
      },
    ),
  );
}

/// 任务栏里的一行动作。
typedef _StudioTool = ({
  String key,
  IconData icon,
  String title,
  String? hint,
  Future<void> Function()? action,
});
