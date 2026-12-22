/// 「字幕工作台」**全屏页面**：把正在看的这份内容的字幕弄到能用，然后回去接着看。
///
/// 用户带着三类问题进来，操作就按这三类分（[VideoSubtitleStudioTask]），不按实现手段分：
/// - **换字幕**：没有字幕 / 这份不行 → 在线搜索、导入文件、从语音生成（含交给 AI 的参考）；
/// - **对时间**：字幕和声音对不上 → 整体平移、「这一句就在现在说」、逐句对轴、按内嵌轨对齐；
/// - **改文字**：字不对、混着别的语言 → 逐句改、拆出日语。
///
/// 没有字幕时打开就在「换字幕」，有字幕时在「对时间」。改完好不好只有听得到才知道，所以
/// 画面是**能播的**（[VideoSubtitleStudioPlayback]），带播放 / 重播本句 / 上下句 / 进度条；
/// 选中的那一句（[_VideoSubtitleStudioPageState._selected]）整句显示在画面下面，逐句的动作
/// （改字、起点 / 终点设到播放头、还原）都作用在它身上。没选句时跟着播放头走。
///
/// 所有修改当场在播放器里生效并记住，不需要「保存」；页头的「另存为」只在想把结果带到
/// 别处用时才需要（[VideoSubtitleStudioActions.exportCopy]，手改与整体偏移都写进文件）。
///
/// 三种版面（[videoSubtitleStudioLayoutFor]）：宽屏左画面 + 逐句表格、右任务栏；矮而宽
/// （手机横屏）左画面、右任务栏；窄屏上下排。后两种没有常驻表格的地方，表格放进「改文字」。
///
/// 音乐歌词也进这一页（[VideoSubtitleStudioToolset.music]，拍板台 niQk_Ns4OV）。
///
/// 页面只渲染与分派：每个动作都是宿主页注入的回调（编排、落盘、换轨、OSD 都在宿主既有
/// 路径里），就地跑，进度与结果经 [VideoSubtitleStudioReference.notice] 转过来显示。
/// ASR / 重定时算法在上游 `fushi-subtitles`，双语拆分是 `fushi_engine` 的纯函数。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_content_language.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_edit_export.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_span_overlap.dart';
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

  /// 播放器时间轴上的位置与总长（未扣调轴；进度条用）。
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

  /// 改文字：字不对、混着别的语言。
  text,
}

/// 工作台的版面。
enum VideoSubtitleStudioLayout {
  /// 左画面 + 逐句表格，右任务栏。
  wide,

  /// 左画面，右任务栏（矮窗口 / 手机横屏）：表格在「改文字」里。
  short,

  /// 上画面、下任务栏：表格在「改文字」里。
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
    this.setCueEnd,
    this.canSetCueEnd,
    this.editCue,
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

  /// 改这一句的文字（播放立即生效并记住）；null = 这条轨不能就地改字。
  final Future<void> Function(AudioCue cue)? editCue;

  /// 把这一句的手改（文字、终点）全部还原；只在这一句改过时出按钮。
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

  /// 选中句的微调：把这一句的终点设成播放头。参数只有句子——播放头由实现方按
  /// 自己的时间轴现取（视频要扣调轴，与当前句判定同一口径），不晚于起点等拒绝情形的
  /// 提示也在实现方。null = 这条轨不能逐行改终点（每行不出按钮）。
  final Future<void> Function(AudioCue cue)? setCueEnd;

  /// [setCueEnd] 此刻可不可用；null = 只看 [setCueEnd] 是否为 null。
  final bool Function()? canSetCueEnd;

  /// 逐行改终点此刻可用。
  bool get cueEndEditable =>
      setCueEnd != null && (canSetCueEnd?.call() ?? true);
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
  double? _scrubMs;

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
    final int before = _rows.length;
    _rows = videoSubtitleStudioTable(
      primary: primary,
      secondary: secondary,
      secondaryShiftMs: shift,
    );
    // 换了一份字幕：旧下标指的不再是用户选的那一句。
    if (_rows.length != before) _selected = null;
    return _rows;
  }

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

  /// 把当前句滚到表格中间。筛选着的时候不滚：列出来的是用户在找的句子。
  void _scrollToAnchor({required bool animate}) {
    final int? anchor = _anchor;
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
    _ref.jumpToCue?.call(rows[index].cue);
  }

  /// 上 / 下一句：跟随着就只是跳播，选着一句就把选中挪过去。
  void _step(int delta) {
    final List<VideoSubtitleStudioRow> rows = _tableRows();
    final int? from = _focusIndex();
    if (from == null) return;
    final int to = (from + delta).clamp(0, rows.length - 1);
    if (_selected == null) {
      _ref.jumpToCue?.call(rows[to].cue);
    } else {
      _select(to);
    }
  }

  void _setTask(VideoSubtitleStudioTask task) {
    if (task == _task) return;
    setState(() {
      _task = task;
      if (task == VideoSubtitleStudioTask.source) _sourceBuilt = true;
    });
    // 表格刚随「改文字」出现时停在当前句上。
    schedulePostFrame((_) => _jumpToAnchorNow());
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
        child: FushiEntranceScope(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) =>
                _layout(context, constraints.biggest),
          ),
        ),
      ),
    );
  }

  Widget _layout(BuildContext context, Size size) {
    final double gap = FushiDesignTokens.of(context).spacing.card;
    final VideoSubtitleStudioLayout layout = videoSubtitleStudioLayoutFor(size);
    switch (layout) {
      case VideoSubtitleStudioLayout.wide:
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  ..._stage(
                    context,
                    pictureHeight: size.height * 0.4,
                    lineActions: true,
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
                    pictureHeight: size.height * 0.5,
                    lineActions: true,
                  ),
                ),
              ),
            ),
            SizedBox(width: gap),
            Expanded(child: _taskPane(context, tableHere: true)),
          ],
        );
      case VideoSubtitleStudioLayout.stacked:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            ..._stage(
              context,
              // 软键盘弹起后剩得太矮：先让出画面，保住正在改的句子与表格。
              pictureHeight: size.height < 440 ? 0 : size.height * 0.26,
              lineActions: _task == VideoSubtitleStudioTask.text,
            ),
            Expanded(child: _taskPane(context, tableHere: true)),
          ],
        );
    }
  }

  Widget _hint(String text, {Key? key}) =>
      Text(text, key: key, style: FushiDesignTokens.of(context).type.metadata);

  // ── 画面 + 播放 + 当前句 ──────────────────────────────────────────────────

  /// [pictureHeight] = 0 时不画画面；[lineActions] = 当前句下面摆不摆逐句动作。
  List<Widget> _stage(
    BuildContext context, {
    required double pictureHeight,
    required bool lineActions,
  }) => <Widget>[
    if (pictureHeight > 0 &&
        (widget.playback?.picture != null || _ref.captureFrame != null))
      FushiStaggeredEntrance(index: 0, child: _picture(context, pictureHeight)),
    ListenableBuilder(
      listenable: _ref.listenable,
      builder: (BuildContext context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (widget.playback case final VideoSubtitleStudioPlayback playback)
            _transport(context, playback),
          _currentLine(context, actions: lineActions),
        ],
      ),
    ),
  ];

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
    final double value = (_scrubMs ?? playback.positionMs().toDouble()).clamp(
      0,
      max,
    );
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
          () => unawaited(playback.togglePlay()),
        ),
        button(
          'next',
          FushiIcons.skipNext,
          t.video_double_tap_next_cue,
          () => _step(1),
          enabled: hasLines,
        ),
        button('replay', FushiIcons.replay, t.video_subtitle_replay, () {
          final int? at = _focusIndex();
          if (at != null) {
            unawaited(playback.replayCue(_tableRows()[at].cue));
          }
        }, enabled: hasLines),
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
                  : (double v) => setState(() => _scrubMs = v),
              onChangeEnd: (double v) {
                setState(() => _scrubMs = null);
                unawaited(playback.seek(v.round()));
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
          Text(
            '${focus + 1} · ${videoSubtitleStudioTimecode(cue.startMs)} – '
            '${videoSubtitleStudioTimecode(cue.endMs)}',
            style: context.fushiType.labelSmall.copyWith(
              color: colors.onSurfaceVariant,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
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
    final Future<void> Function(AudioCue cue)? edit = _actions.editCue;
    final Future<void> Function(AudioCue cue, int startMs)? start =
        _actions.setCueStart;
    final Future<void> Function(AudioCue cue)? end = _actions.setCueEnd;
    final Future<void> Function(AudioCue cue)? restore = _actions.restoreCue;
    return <Widget>[
      if (edit != null)
        _lineButton(
          'edit',
          FushiIcons.edit,
          t.video_subtitle_list_edit,
          () => edit(cue),
        ),
      if (start != null && _actions.cueStartEditable)
        _lineButton(
          'set-start',
          FushiIcons.flag,
          t.video_subtitle_studio_line_start_here,
          () => start(cue, _ref.primaryPositionMs()),
        ),
      if (end != null && _actions.cueEndEditable)
        _lineButton(
          'set-end',
          FushiIcons.lastPage,
          t.video_subtitle_studio_line_end_here,
          () => end(cue),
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

  Widget _table(BuildContext context) {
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
        _tableBar(context),
        Expanded(
          child: ListenableBuilder(
            listenable: _ref.listenable,
            builder: (BuildContext context, _) => _tableList(context),
          ),
        ),
      ],
    );
  }

  Widget _tableBar(BuildContext context) => Row(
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
            : const SizedBox.shrink(),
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
        onTap: () => _select(index),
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

  /// [tableHere]：版面里没有常驻表格，「改文字」自己带一张。
  Widget _taskPane(BuildContext context, {required bool tableHere}) {
    final VideoSubtitleStudioNotice? notice = _notice;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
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

  List<Widget> _sourceTask(BuildContext context) {
    final VideoSubtitleStudioAiReference? ai = widget.aiReference;
    final WidgetBuilder? generatePanel = _actions.generatePanel;
    return <Widget>[
      ..._toolRows(<_StudioTool>[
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
        if (generatePanel == null)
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
      if (generatePanel != null) ...<Widget>[
        _sectionTitle(t.video_subtitle_ai_generate_title),
        KeyedSubtree(
          key: const ValueKey<String>('video-subtitle-studio-generate-panel'),
          child: generatePanel(context),
        ),
      ],
      if (ai != null) ...<Widget>[
        _sectionTitle(t.video_subtitle_studio_ai_label),
        // 生成面板嵌进来时「参考画面」开关在面板的 AI 校对那一项里，不摆两个。
        ..._aiRows(context, ai, showFrames: generatePanel == null),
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
    VideoSubtitleStudioAiReference ai, {
    required bool showFrames,
  }) {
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
      if (showFrames)
        FushiGroupedListItem(
          index: 0,
          count: 2,
          child: FushiListTileControl(
            key: const ValueKey<String>('video-subtitle-studio-ai-frames'),
            leading: const FushiIcon(FushiIcons.image),
            title: Text(t.video_subtitle_ai_frames_label),
            subtitle: Text(
              framesHint,
              key: const ValueKey<String>(
                'video-subtitle-studio-ai-frames-hint',
              ),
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
        index: showFrames ? 1 : 0,
        count: showFrames ? 2 : 1,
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

  // ── 改文字 ────────────────────────────────────────────────────────────────

  Widget _textTask(BuildContext context, {required bool tableHere}) {
    final bool hasLines = _tableRows().isNotEmpty;
    final List<Widget> tools = <Widget>[
      if (!hasLines) _hint(t.video_subtitle_studio_nothing_to_fix),
      if (hasLines && _actions.editCue != null && !tableHere)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: _hint(t.video_subtitle_studio_text_hint),
        ),
      ..._toolRows(<_StudioTool>[
        // 只在当前字幕真是中日双语时才列：别的字幕没有东西可拆。
        if (_bilingual && _actions.splitBilingual != null)
          (
            key: 'split',
            icon: FushiIcons.language,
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
      ]),
    ];
    if (!tableHere || !hasLines) return _scroll(tools);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ...tools,
        Expanded(child: _table(context)),
      ],
    );
  }
}

/// 任务栏里的一行动作。
typedef _StudioTool = ({
  String key,
  IconData icon,
  String title,
  String? hint,
  Future<void> Function()? action,
});
