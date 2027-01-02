/// 有声书面板内容（2026-12 侧板统一设计）。外壳与页头由 [ReaderSideSheet] 画，这里是
/// body，自上而下：
///  * 正在播放色块（[ReaderPanelHero]）：封面、当前句、章名、可拖的全书进度，底行
///    时间（点按 = 按时间跳转）/ 百分比 / 按倍速折算的剩余；
///  * 传输键；倍速 / 定时 / 音量 / 跟随四键，前三颗点开后原地展开；
///  * 「章节 | 字幕」列表（[ReaderAudiobookList]）；
///  * 底部固定一行「音频与字幕」，展开为来源操作。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart' show BoxHitTestResult, RenderProxyBox;
import 'package:fushi/src/focus/fushi_focus_controller.dart' show FushiFocusId;
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/utils/cover_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_section_cue_index.dart';
import 'package:fushi/src/media/audiobook/audiobook_jump.dart';
import 'package:fushi/src/media/audiobook/audiobook_play_bar.dart'
    show AudiobookPlayFab;
import 'package:fushi/src/media/audiobook/audiobook_volume_slider.dart';
import 'package:fushi/src/media/audiobook/audiobook_speed_slider.dart';
import 'package:fushi/src/media/audiobook/tts/tts_read_along.dart';
import 'package:fushi/src/media/audiobook/tts/tts_ui_text.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_choice.dart';
import 'package:fushi/src/reader/reader_audiobook_list.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show kFushiFloatingCapsuleScale;
import 'package:fushi/src/utils/components/fushi_jump_history_controls.dart'
    show FushiJumpProgressMarks, JumpProgressMarksPainter;
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_row_selector.dart';
import 'package:fushi/src/utils/components/nsfw_cover_blur.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/jump_history.dart' show JumpSource;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_compute/fushi_compute.dart' show StudyOffset;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/audiobook_bridge.dart'
    show TtuTocEntry;
import 'package:fushi/src/reader/ttu_toc_flatten.dart'
    show resolveCurrentTocEntry;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';

/// 头部（色块 + 传输键 + 播放工具，含展开区）与分段钉住、只有列表滚所需的最小高度
/// （dp，1.0 倍字号）：头部约 300、展开区约 110、分段约 60，再给列表留 ≥128 才看得见
/// 几行。
const double kReaderAudiobookPanelPinnedMinHeight = 600.0;

/// [availableHeight] 下头部是否钉住。不够高（手机竖屏半屏、横屏）时头部跟着列表一起
/// 滚走，只有分段吸顶：钉住一块占满视口的头部，列表就看不见也滚不出来。
///
/// [textScale] 放大的是头部里的字；[voiceRow] 是 TTS 朗读多出来的声音那一行。
bool readerAudiobookPanelPinsHero(
  double availableHeight, {
  double textScale = 1,
  bool voiceRow = false,
}) =>
    availableHeight >=
    kReaderAudiobookPanelPinnedMinHeight +
        math.max(0, textScale - 1) * 180 +
        (voiceRow ? 48 : 0);

class ReaderAudiobookPanel extends StatefulWidget {
  const ReaderAudiobookPanel({
    super.key,
    required this.controller,
    required this.toc,
    required this.currentSection,
    this.currentCharOffset,
    required this.onJumpSection,
    required this.title,
    required this.chapterLabel,
    required this.coverPath,
    this.onAudioImport,
    this.onOpenAudiobookStudio,
    this.onPickAlignment,
    this.onTranscribe,
    this.onStartTts,
    this.onStopTts,
    this.onOpenTtsVoices,
    this.onSwitchTtsVoice,
    this.cueStudyOffset,
    this.jumpMarks,
    this.openCues = false,
    this.tick = const Duration(seconds: 1),
  });

  /// 「跳转记录」在全书时间轴上的落点（0~1，返回点 / 前进点），画在整书进度条
  /// 的轨道上、只看不点。每次 build 现取（面板开着时也会发生跳转）；null 或刻度
  /// 设置关闭时不画。
  final ({List<double> back, List<double> forward}) Function()? jumpMarks;

  /// 打开时直接落在「字幕」页（字幕列表的各个入口）。
  final bool openCues;

  final AudiobookPlayerController? controller;
  final List<TtuTocEntry> toc;

  /// 阅读器当前章（用于「当前章节」标注）。
  final int? currentSection;

  /// 当前章内字符偏移（与 [TtuTocEntry.anchorCharOffset] 同尺），未知 null；
  /// 同一 spine 章下靠锚点分节的目录项靠它分清当前是哪一条。
  final int? currentCharOffset;
  final Future<void> Function(int sectionIndex, String? fragment) onJumpSection;
  final String title;
  final String? chapterLabel;

  /// 书籍封面文件路径；null 不显示。
  final String? coverPath;

  final VoidCallback? onAudioImport;

  /// 「有声书工作室」（BUG-5827）：挂着有声书 / 朗读时顶栏按钮与快捷键 B 打开的是
  /// 本面板，工作室要在底部「音频与字幕」里有一项。null = 本书不能进工作室，不渲染。
  final VoidCallback? onOpenAudiobookStudio;
  final VoidCallback? onPickAlignment;
  final VoidCallback? onTranscribe;

  /// 从当前位置开始实时 TTS 朗读（#6286）：挂着部分合成有声书时，未合成章节
  /// 仍可一键切回 TTS 实时朗读；null = 当前不支持或已在 TTS 朗读中。
  final VoidCallback? onStartTts;

  /// TTS 朗读会话的「停止朗读」/「朗读声音」（录音有声书时不用）。
  final VoidCallback? onStopTts;
  final VoidCallback? onOpenTtsVoices;

  /// TTS 朗读中「切换声音」：声音 chip 点开快速切换（先关面板，
  /// 换声音可能重起会话，面板持有的控制器会失效）。
  final VoidCallback? onSwitchTtsVoice;

  /// cue 可匹配坐标（[SubtitleRematchFragment.normCharStart]）→ 章内学习单位偏移
  /// （与 [TtuTocEntry.anchorCharOffset] 同尺），经阅读器的章节坐标映射表换算。阅读器页
  /// 给出；没给时带锚点的目录项退回该 spine 首句，映射不出的 cue 不参与比较（不拿可匹配
  /// 偏移顶替）。用于「同一 spine 内按锚点分节」的目录项把音频定位到锚点处的那句，而不是
  /// 整个 spine 的首句（HBK040）。
  final StudyOffset? Function(SubtitleRematchFragment fragment)? cueStudyOffset;

  /// 进度条刷新周期（控制器只在 cue 切换 / 播放暂停时 notify，拖动条需要秒级 tick）。
  final Duration tick;

  @override
  State<ReaderAudiobookPanel> createState() => _ReaderAudiobookPanelState();
}

typedef _JumpMarks = ({List<double> back, List<double> forward});

class _ReaderAudiobookPanelState extends State<ReaderAudiobookPanel>
    with StateResourceScope<ReaderAudiobookPanel> {
  /// 正在拖整书进度条时手指所在的位置（毫秒）；没在拖为 null。
  ///
  /// 只管「拖动中」：松手即清空、交给 [AudiobookPlayerController.seekGlobalMs]。
  /// seek 在途期间控制器的 [AudiobookPlayerController.globalPosition] 报的就是目标
  /// （最佳已知位置），拇指不会跳回旧位置，也就不需要再拿「位置追上目标没有」去猜
  /// 这次 seek 落没落地。
  int? _dragMs;

  final FushiRowSignal _drag = FushiRowSignal();

  /// 走时或拖动：进度条与各处读数订阅它，只重建显示的值变了的那几个。
  late final Listenable _position = Listenable.merge(<Listenable>[
    _clock,
    _drag,
  ]);

  /// 头部与列表在「钉住 / 跟着滚」之间换位置时状态跟着走。
  final GlobalKey _headKey = GlobalKey();
  final GlobalKey<ReaderAudiobookListState> _listKey =
      GlobalKey<ReaderAudiobookListState>();

  late ReaderAudiobookListTab _tab = widget.openCues
      ? ReaderAudiobookListTab.cues
      : ReaderAudiobookListTab.chapters;
  _PlaybackTool? _openTool;
  bool _sourceOpen = false;

  /// 侧板路由的进场动画是否已落定。错峰进场在它落定之后才开窗：之前进场窗口从
  /// 面板挂载起算（600ms），恰好和侧板自己的滑入（约 300–400ms）重叠，各卡的
  /// 淡入上移全被「整块滑进来」盖掉，看起来就是静态的（10-06 用户「没有动画」）。
  bool _routeSettled = true;
  Animation<double>? _routeAnimation;

  /// BUG-6400：一只钟通知当前句、时间轴和读数。各处只订阅要显示的值，
  /// 没变就不请帧。暂停时仍需观察外部 seek、跳转记录、晚到的时长和 TTS 状态。
  final FushiRowSignal _clock = FushiRowSignal();
  bool _tickerEnabled = false;
  bool _checkTimeline = false;
  Record? _panelInputs;
  int _positionMs = 0;
  List<int?> _starts = const <int?>[];
  List<File> _sourceFiles = const <File>[];
  _JumpMarks _marks = (back: const <double>[], forward: const <double>[]);

  /// 汇点：进度条与各读数用同一时刻的显示位置，避免各取一次跨过秒界。
  void _samplePosition(AudiobookPlayerController? ctrl) {
    _positionMs = ctrl?.globalPosition.sinkMs ?? 0;
  }

  /// 这些变化会改变进度分母、章节列表、倍速控件或来源卡。控制器不为所有变化
  /// 发通知（例如整书 cue 换代），沿用秒级采样。来源文件列表可就地修改；
  /// TTS 只显示声音和等待状态，不遍历它每句一个的音频文件。
  Record _inputs(AudiobookPlayerController ctrl) {
    final TtsReadAlong? tts = TtsReadAlong.forController(ctrl);
    final List<File> files = tts == null ? ctrl.audioFiles : const <File>[];
    if (!listEquals(files, _sourceFiles)) _sourceFiles = List<File>.of(files);
    return (
      duration: ctrl.totalDuration,
      cues: ctrl.allBookCuesSnapshot,
      hasChapterCues: ctrl.chapterCuesSnapshot.isNotEmpty,
      speed: ctrl.selectedSpeed,
      relistenSpeed: ctrl.relistenSpeed,
      files: _sourceFiles,
      alignment: tts == null ? ctrl.audiobook?.alignmentPath : null,
      voice: tts?.preset,
      waiting: tts?.isWaitingForCurrent,
    );
  }

  _JumpMarks _readMarks() {
    final _JumpMarks next =
        widget.jumpMarks?.call() ??
        (back: const <double>[], forward: const <double>[]);
    // 跳转记录回调每次可给出新列表。值没变就保留身份，暂停时不为同一组刻度请帧。
    if (!listEquals(next.back, _marks.back) ||
        !listEquals(next.forward, _marks.forward)) {
      _marks = (
        back: List<double>.of(next.back),
        forward: List<double>.of(next.forward),
      );
    }
    return _marks;
  }

  void _onControllerChanged() {
    // TTS refreshCueTimings 会原地校正 cue；即使全书总长没变，中间章节仍可能移动。
    _checkTimeline = true;
  }

  bool _startsChanged(AudiobookPlayerController ctrl) {
    if (_starts.length != widget.toc.length) return true;
    for (int i = 0; i < _starts.length; i++) {
      if (_entryStartMs(ctrl, i) != _starts[i]) return true;
    }
    return false;
  }

  void _tick(Timer _) {
    final AudiobookPlayerController? ctrl = widget.controller;
    if (ctrl == null) return;
    final bool check = _checkTimeline;
    _checkTimeline = false;
    if (_panelInputs != _inputs(ctrl) || (check && _startsChanged(ctrl))) {
      setState(() {});
    } else {
      _samplePosition(ctrl);
      _clock.notify();
    }
  }

  void _syncTimer() {
    if (!_tickerEnabled || widget.controller == null) {
      releaseSlot(#ticker);
      return;
    }
    ownTimer(Timer.periodic(widget.tick, _tick), slot: #ticker);
  }

  @override
  void initState() {
    super.initState();
    onTeardown(_clock.dispose);
    onTeardown(_drag.dispose);
    listenTo(widget.controller, _onControllerChanged, slot: #controller);
  }

  @override
  void didUpdateWidget(ReaderAudiobookPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool changed = oldWidget.controller != widget.controller;
    if (changed) {
      _dragMs = null;
      listenTo(widget.controller, _onControllerChanged, slot: #controller);
    }
    if (changed || oldWidget.tick != widget.tick) _syncTimer();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool enabled = TickerMode.valuesOf(context).enabled;
    if (enabled != _tickerEnabled) {
      _tickerEnabled = enabled;
      _syncTimer();
    }
    final Animation<double>? anim = ModalRoute.of(context)?.animation;
    if (identical(anim, _routeAnimation)) return;
    releaseSlot(#routeStatus);
    _routeAnimation = anim;
    final bool animating =
        anim != null &&
        anim.status == AnimationStatus.forward &&
        fushiMotionEnabled(context);
    _routeSettled = !animating;
    if (animating) {
      onTeardown(
        () => anim.removeStatusListener(_onRouteStatus),
        slot: #routeStatus,
      );
      anim.addStatusListener(_onRouteStatus);
    }
  }

  void _onRouteStatus(AnimationStatus status) {
    if (status == AnimationStatus.forward) return;
    releaseSlot(#routeStatus);
    if (mounted && !_routeSettled) {
      // 各进场窗口的 replayKey 跟着变，此刻才开窗。
      setState(() => _routeSettled = true);
    }
  }

  static String _formatDuration(Duration d) => FushiTimeFormat.clockPadded(d);

  /// 目录各项的音频起点 cue（下标 = 目录下标），按 cue 列表与目录的身份失效：带锚点的
  /// 条目要按锚点逐句换算偏移，时间轴校正与面板重建时不能每次重算。
  List<AudioCue?> _entryStartCues = const <AudioCue?>[];
  Object? _entryStartCuesSource;
  Object? _entryStartCuesToc;

  /// 目录第 [i] 项在音频里的起点 cue：无锚点（或锚在章首）= 该 spine 首句；
  /// 有锚点 = 该 spine 里锚点处及之后的第一句（HBK040）。整份目录一次算齐。
  AudioCue? _entryStartCue(AudiobookPlayerController ctrl, int i) {
    final List<AudioCue> cues = ctrl.allBookCuesSnapshot;
    if (!identical(cues, _entryStartCuesSource) ||
        !identical(widget.toc, _entryStartCuesToc)) {
      final StudyOffset? Function(SubtitleRematchFragment)? studyOffsetOf =
          widget.cueStudyOffset;
      _entryStartCues = ctrl.sectionStartCues(<SectionCueAnchor>[
        for (final TtuTocEntry e in widget.toc)
          (
            section: e.index,
            // 没有坐标换算就分不出锚点，退回该 spine 首句。
            from: StudyOffset(
              studyOffsetOf == null ? 0 : e.charOffsetInChapter,
            ),
          ),
      ], studyOffsetOf: studyOffsetOf ?? (_) => null);
      _entryStartCuesSource = cues;
      _entryStartCuesToc = widget.toc;
    }
    return _entryStartCues[i];
  }

  int? _entryStartMs(AudiobookPlayerController ctrl, int i) {
    final AudioCue? cue = _entryStartCue(ctrl, i);
    return cue == null ? null : ctrl.globalMsOfCue(cue);
  }

  /// 进度条与读数此刻显示的全书位置：拖动中跟手指，否则是播放位置。
  int get _shownMs => _dragMs ?? _positionMs;

  /// 按当前倍速，从 [_shownMs] 听到 [endMs] 还要多久；到秒。
  String _timeLeft(AudiobookPlayerController ctrl, int endMs) {
    final double speed = ctrl.selectedSpeed > 0 ? ctrl.selectedSpeed : 1.0;
    final int left = math.max(0, endMs - _shownMs);
    return t.reader_audiobook_time_left(
      time: _formatDuration(Duration(milliseconds: (left / speed).round())),
    );
  }

  void _closeThen(VoidCallback action) {
    Navigator.of(context).pop();
    action();
  }

  void _toggleTool(_PlaybackTool tool) =>
      setState(() => _openTool = _openTool == tool ? null : tool);

  void _setSpeed(AudiobookPlayerController ctrl, double speed) {
    unawaited(ctrl.setSpeed(speed));
    // 「还剩」按倍速折算，整块一起更新。
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final AudiobookPlayerController? ctrl = widget.controller;
    _panelInputs = ctrl == null ? null : _inputs(ctrl);
    _samplePosition(ctrl);
    _checkTimeline = false;
    // 进度刻度与章节列表用同一份起点，走时和拖动都不重扫目录。
    _starts = <int?>[
      for (int i = 0; i < widget.toc.length; i++)
        if (ctrl == null) null else _entryStartMs(ctrl, i),
    ];
    final bool tts =
        TtsReadAlong.forController(ctrl) != null &&
        widget.onSwitchTtsVoice != null;
    return IgnorePointer(
      ignoring: !_routeSettled,
      child: Opacity(
        opacity: _routeSettled ? 1 : 0,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints outer) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(
                child: LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints inner) {
                    final int currentEntry =
                        resolveCurrentTocEntry(
                          widget.toc,
                          widget.currentSection,
                          widget.currentCharOffset,
                        ) ??
                        -1;
                    final bool unsynthesizedCurrent =
                        _isCurrentChapterUnsynthesized(ctrl, currentEntry);
                    return _buildList(
                      context,
                      ctrl,
                      currentEntry: currentEntry,
                      unsynthesizedCurrent: unsynthesizedCurrent,
                      pinned: readerAudiobookPanelPinsHero(
                        inner.maxHeight,
                        textScale:
                            MediaQuery.textScalerOf(context).scale(16) / 16,
                        voiceRow: tts || unsynthesizedCurrent,
                      ),
                    );
                  },
                ),
              ),
              ?_buildSource(ctrl, maxHeight: outer.maxHeight / 2),
            ],
          ),
        ),
      ),
    );
  }

  /// 本书已挂非 TTS 有声书且有部分章节带音频，但阅读器当前章没有音频（#6286：
  /// TTS 工作室只合成了几章，翻到未合成章节时直接给出切回 TTS 朗读与续合成入口）。
  bool _isCurrentChapterUnsynthesized(
    AudiobookPlayerController? ctrl,
    int currentEntry,
  ) =>
      ctrl != null &&
      TtsReadAlong.forController(ctrl) == null &&
      widget.onStartTts != null &&
      currentEntry >= 0 &&
      currentEntry < _starts.length &&
      _starts[currentEntry] == null &&
      _starts.any((int? ms) => ms != null);

  /// 面板唯一的竖向滚动：头部（色块 + 传输键 + 播放工具）、吸顶的分段、列表。
  /// [pinned] 时头部也钉住；高度不够就跟着列表一起滚走。
  Widget _buildList(
    BuildContext context,
    AudiobookPlayerController? ctrl, {
    required int currentEntry,
    required bool unsynthesizedCurrent,
    required bool pinned,
  }) {
    // 从钉住的头部底下滚过去的行要被挡住：铺面板自己的底色。
    final Color surface =
        Material.maybeOf(context)?.color ??
        Theme.of(context).colorScheme.surface;
    final Widget head = ColoredBox(
      key: _headKey,
      color: surface,
      child: FushiEntranceScope(
        replayKey: _routeSettled,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: ctrl == null
              ? <Widget>[readerPanelStagger(0, _buildEmptyHero())]
              : <Widget>[
                  readerPanelStagger(0, _buildHero(ctrl)),
                  readerPanelStagger(1, _buildTransport(ctrl)),
                  readerPanelStagger(2, _buildTools(ctrl)),
                  ?_buildVoiceRow(ctrl),
                  if (unsynthesizedCurrent) ?_buildUnsynthesizedTtsRow(),
                ],
        ),
      ),
    );
    // 没有目录时只有字幕可列；没有音频时只有目录可列。
    final ReaderAudiobookListTab tab = ctrl == null
        ? ReaderAudiobookListTab.chapters
        : widget.toc.isEmpty
        ? ReaderAudiobookListTab.cues
        : _tab;
    return ReaderAudiobookList(
      key: _listKey,
      tab: tab,
      controller: ctrl,
      chapterCount: widget.toc.length,
      currentChapter: currentEntry,
      chapterBuilder: _chapterBuilder(ctrl, currentEntry),
      entranceKey: _routeSettled,
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      onCue: (AudioCue cue) =>
          _closeThen(() => unawaited(jumpToAudiobookCue(ctrl!, cue))),
      emptyCues: ReaderPanelEmpty(
        icon: FushiIcons.subtitles,
        message: t.reader_audiobook_source_no_alignment,
        actionLabel: widget.onPickAlignment == null
            ? null
            : t.audiobook_pick_alignment,
        onAction: widget.onPickAlignment == null
            ? null
            : () => _closeThen(widget.onPickAlignment!),
      ),
      header: <Widget>[
        if (pinned)
          PinnedHeaderSliver(child: head)
        else
          SliverToBoxAdapter(child: head),
        if (ctrl != null || widget.toc.isNotEmpty)
          PinnedHeaderSliver(
            child: ColoredBox(
              color: surface,
              child: _buildTabs(ctrl, tab, hasCurrent: currentEntry >= 0),
            ),
          ),
      ],
    );
  }

  /// 分段「章节 | 字幕」+ 定位当前章 / 当前句。只有一种可列时不画分段。
  Widget _buildTabs(
    AudiobookPlayerController? ctrl,
    ReaderAudiobookListTab tab, {
    required bool hasCurrent,
  }) {
    final bool cues = tab == ReaderAudiobookListTab.cues;
    return Row(
      children: <Widget>[
        Expanded(
          child: ctrl == null || widget.toc.isEmpty
              ? ReaderPanelSectionLabel(
                  cues
                      ? t.reader_audiobook_tab_cues
                      : t.reader_audiobook_tab_chapters,
                  padding: const EdgeInsets.fromLTRB(20, 12, 4, 12),
                )
              : ReaderPanelTabs<ReaderAudiobookListTab>(
                  padding: const EdgeInsets.fromLTRB(
                    kReaderPanelInset,
                    4,
                    4,
                    8,
                  ),
                  tabs: <ReaderPanelTab<ReaderAudiobookListTab>>[
                    ReaderPanelTab<ReaderAudiobookListTab>(
                      value: ReaderAudiobookListTab.chapters,
                      label: t.reader_audiobook_tab_chapters,
                      key: const ValueKey<String>(
                        'fushi_audiobook_tab_chapters',
                      ),
                    ),
                    ReaderPanelTab<ReaderAudiobookListTab>(
                      value: ReaderAudiobookListTab.cues,
                      label: t.reader_audiobook_tab_cues,
                      key: const ValueKey<String>('fushi_audiobook_tab_cues'),
                    ),
                  ],
                  selected: tab,
                  onChanged: (ReaderAudiobookListTab next) =>
                      setState(() => _tab = next),
                ),
        ),
        FushiIconButtonControl(
          key: const ValueKey<String>('fushi_audiobook_reveal_current'),
          tooltip: cues
              ? t.reader_audiobook_now_playing
              : t.reader_audiobook_current_chapter,
          onPressed: cues || hasCurrent
              ? () => _listKey.currentState?.revealCurrent()
              : null,
          icon: const FushiIcon(FushiIcons.myLocation, size: 20),
        ),
        const SizedBox(width: 8),
      ],
    );
  }

  /// 没挂音频：只给导入入口。
  Widget _buildEmptyHero() => Padding(
    padding: const EdgeInsets.fromLTRB(
      kReaderPanelInset,
      4,
      kReaderPanelInset,
      12,
    ),
    child: ReaderPanelCard(
      tone: ReaderPanelCardTone.emphasis,
      child: ReaderPanelEmpty(
        icon: FushiIcons.audiobook,
        message: widget.title.isEmpty
            ? t.reader_audiobook_empty_hint
            : '${widget.title}\n${t.reader_audiobook_empty_hint}',
        actionLabel: widget.onAudioImport == null ? null : t.audio_import,
        onAction: widget.onAudioImport == null
            ? null
            : () => _closeThen(widget.onAudioImport!),
      ),
    ),
  );

  /// 正在播放：封面、当前句 + 章名、可拖的全书进度，底行 时间 / 百分比 / 还剩。
  Widget _buildHero(AudiobookPlayerController ctrl) {
    final String? coverPath = widget.coverPath;
    final int durMs = ctrl.totalDuration.inMilliseconds;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        kReaderPanelInset,
        4,
        kReaderPanelInset,
        12,
      ),
      child: ReaderPanelHero(
        key: const ValueKey<String>('fushi_audiobook_now_playing'),
        cover: coverPath == null
            ? null
            // NSFW 书（祖先挂了要模糊的 [ShelfCoverNsfw]）封面打模糊。
            : NsfwCoverBlur(
                blur: ShelfCoverNsfw.blurOf(context),
                child: Image(
                  image: resizedFileImage(File(coverPath)),
                  key: const ValueKey<String>('fushi_audiobook_cover'),
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const SizedBox.expand(),
                ),
              ),
        headline: FushiRowSelector<String>(
          changes: _clock,
          select: () => ctrl.currentCue?.text.trim() ?? '',
          builder: (BuildContext context, String cue) => AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            switchInCurve: FushiMotion.enter,
            switchOutCurve: FushiMotion.exit,
            layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
              alignment: AlignmentDirectional.centerStart,
              children: <Widget>[...previous, if (current != null) current],
            ),
            child: ReaderPanelHeroTitle(
              key: ValueKey<String>('fushi_audiobook_cue_$cue'),
              title: cue.isEmpty ? widget.title : cue,
              subtitle: widget.chapterLabel,
            ),
          ),
        ),
        progress: _TouchSlopAbove(
          child: SizedBox(
            height: math.max(22, fushiAppleSliderThumbHeight(context)),
            child: _buildProgress(ctrl, durMs),
          ),
        ),
        footer: <Widget>[
          _buildTimeButton(ctrl, durMs),
          FushiRowSelector<String>(
            changes: _position,
            select: () {
              final double f = durMs > 0 ? _shownMs / durMs : 0;
              return '${(f * 100).clamp(0, 100).toStringAsFixed(1)}%';
            },
            builder: (_, String percent) => Text(
              percent,
              key: const ValueKey<String>('fushi_audiobook_percent'),
            ),
          ),
          FushiRowSelector<String>(
            changes: _position,
            select: () => _timeLeft(ctrl, durMs),
            builder: (_, String left) => Text(
              left,
              key: const ValueKey<String>('fushi_audiobook_remaining'),
            ),
          ),
        ],
      ),
    );
  }

  /// 已播时间；点按 = 按时间跳转。
  Widget _buildTimeButton(AudiobookPlayerController ctrl, int durMs) {
    final Widget text = FushiRowSelector<String>(
      changes: _position,
      select: () => _formatDuration(Duration(milliseconds: _shownMs)),
      builder: (_, String time) =>
          Text(time, key: const ValueKey<String>('fushi_audiobook_time')),
    );
    if (durMs <= 0) return text;
    void jump() => unawaited(showAudiobookTimeJump(context, ctrl));
    return _PanelButton(
      key: const ValueKey<String>('audiobook_jump_time'),
      focusId: 'audiobook_panel_time',
      tooltip: t.audiobook_jump_time,
      radius: 8,
      onPressed: jump,
      child: text,
    );
  }

  /// 全书进度条：章节刻度 + 跳转落点。拖动只刷新它自己和底行读数，松手才跨文件 seek。
  Widget _buildProgress(AudiobookPlayerController ctrl, int durMs) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color fg = ReaderPanelHero.foregroundOf(context);
    final List<double> ticks = <double>[
      if (durMs > 0)
        for (final int? ms in _starts)
          if (ms != null && ms > 0 && ms < durMs) ms / durMs,
    ];
    void drag(double v) {
      _dragMs = (v * durMs).round();
      _drag.notify();
    }

    Widget slider(int ms) => FushiSlider(
      key: const ValueKey<String>('fushi_audiobook_panel_slider'),
      value: durMs > 0 ? (ms / durMs).clamp(0.0, 1.0) : 0.0,
      ticks: ticks,
      // 坐在主色块上：轨道用色块的前景色，默认的灰底槽压在蓝底上发黑。
      activeColor: fg,
      inactiveColor: fg.withValues(alpha: 0.22),
      year2023: false,
      label: _formatDuration(Duration(milliseconds: ms)),
      onChangeStart: durMs > 0 ? drag : null,
      onChanged: durMs > 0 ? drag : null,
      onChangeEnd: durMs > 0
          ? (double v) {
              _positionMs = (v * durMs).round();
              _dragMs = null;
              _drag.notify();
              unawaited(ctrl.seekGlobalMs(_positionMs));
            }
          : null,
    );
    return FushiRowSelector<({int ms, _JumpMarks marks})>(
      changes: _position,
      // 跳转记录在暂停时也可能变化。
      select: () => (ms: _shownMs, marks: _readMarks()),
      builder: (BuildContext context, ({int ms, _JumpMarks marks}) at) =>
          FushiContentSkinSwitch(
            // 自绘滑条自己画章节刻度，跳转落点叠在它的轨道上。
            apple: (BuildContext context) => Stack(
              fit: StackFit.expand,
              children: <Widget>[
                slider(at.ms),
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: fushiAppleSliderTrackInset(context),
                  ),
                  child: FushiJumpProgressMarks(
                    back: at.marks.back,
                    forward: at.marks.forward,
                  ),
                ),
              ],
            ),
            material: (BuildContext context) => SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 5,
                activeTrackColor: fg,
                inactiveTrackColor: fg.withValues(alpha: 0.22),
                thumbColor: fg,
                overlayShape: SliderComponentShape.noOverlay,
                thumbSize: const WidgetStatePropertyAll<Size?>(Size(4, 18)),
                showValueIndicator: ShowValueIndicator.onDrag,
                trackShape: ReaderAudiobookChapterTrackShape(
                  fractions: ticks,
                  tickColor: fg.withValues(alpha: 0.55),
                  inner: const GappedSliderTrackShape(),
                  jumpBack: at.marks.back,
                  jumpForward: at.marks.forward,
                  jumpBackColor: scheme.tertiary,
                  jumpForwardColor: scheme.secondary,
                  jumpHaloColor: scheme.surface,
                ),
              ),
              child: slider(at.ms),
            ),
          ),
    );
  }

  /// -10 秒、上一句、播放、下一句、+10 秒。
  Widget _buildTransport(AudiobookPlayerController ctrl) {
    final Color main = FushiRoleColors.of(context).label;
    final Color quiet = FushiRoleColors.of(context).secondaryLabel;
    Widget key(
      IconData icon,
      String tooltip,
      VoidCallback onPressed, {
      required Color color,
      double size = 24,
      double? fill,
    }) => FushiIconButtonControl(
      tooltip: tooltip,
      color: color,
      iconSize: size,
      icon: FushiIcon(icon, fill: fill),
      onPressed: onPressed,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        kReaderPanelInset,
        0,
        kReaderPanelInset,
        10,
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 10,
          children: <Widget>[
            key(
              FushiIcons.replay10,
              '-10s',
              () => unawaited(ctrl.seekRelative(-10)),
              color: quiet,
            ),
            key(
              FushiIcons.skipPrevious,
              t.prev_sentence,
              () => unawaited(ctrl.skipToPrevCue()),
              color: main,
              size: 30,
              fill: 1,
            ),
            KeyedSubtree(
              key: const ValueKey<String>('fushi_audiobook_panel_play'),
              child: FushiPressScale(
                scale: 0.92,
                // 两套播放键屏上都是 58：M3E 那颗自带浮动胶囊的整体缩放，先除回去。
                child: FushiSkinSwitch(
                  apple: (_) => AudiobookPlayFab(controller: ctrl, size: 58),
                  material: (_) => AudiobookPlayFab(
                    controller: ctrl,
                    size: 58 / kFushiFloatingCapsuleScale,
                  ),
                ),
              ),
            ),
            key(
              FushiIcons.skipNext,
              t.next_sentence,
              () => unawaited(ctrl.skipToNextCue()),
              color: main,
              size: 30,
              fill: 1,
            ),
            key(
              FushiIcons.forward10,
              '+10s',
              () => unawaited(ctrl.seekRelative(10)),
              color: quiet,
            ),
          ],
        ),
      ),
    );
  }

  /// 倍速 / 定时 / 音量 / 跟随；前三颗点开后在下面原地展开。
  Widget _buildTools(AudiobookPlayerController ctrl) {
    final AudiobookSleepTimer timer = AudiobookSleepTimer.of(ctrl);
    final double? relisten = ctrl.relistenSpeed;
    final _PlaybackTool? open = _openTool;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Row(
            spacing: 4,
            children: <Widget>[
              Expanded(
                child: _ToolButton(
                  key: const ValueKey<String>('fushi_audiobook_tool_speed'),
                  focusId: 'audiobook_panel_speed',
                  icon: FushiIcons.speed,
                  label: AudiobookSpeedSlider.format(
                    ctrl.selectedSpeed,
                    relisten: relisten,
                  ),
                  tooltip: t.playback_speed,
                  active:
                      relisten != null || (ctrl.selectedSpeed - 1).abs() > 0.01,
                  expanded: open == _PlaybackTool.speed,
                  onPressed: () => _toggleTool(_PlaybackTool.speed),
                ),
              ),
              Expanded(
                // 剩余分钟由定时器自己通知，不靠面板的秒级时钟（BUG-6400）。
                child: ListenableBuilder(
                  listenable: timer,
                  builder: (BuildContext context, Widget? _) {
                    final int? left = timer.remainingMinutes;
                    return _ToolButton(
                      key: const ValueKey<String>(
                        'fushi_audiobook_sleep_timer',
                      ),
                      focusId: 'audiobook_panel_timer',
                      icon: FushiIcons.darkMode,
                      label: left == null
                          ? t.reader_audiobook_tool_timer
                          : t.stat_format_minutes(n: left),
                      tooltip: left == null
                          ? t.reader_audiobook_sleep_timer
                          : t.reader_audiobook_sleep_remaining(n: left),
                      active: left != null,
                      expanded: open == _PlaybackTool.timer,
                      onPressed: () => _toggleTool(_PlaybackTool.timer),
                    );
                  },
                ),
              ),
              Expanded(
                child: _ToolButton(
                  key: const ValueKey<String>('fushi_audiobook_tool_volume'),
                  focusId: 'audiobook_panel_volume',
                  icon: FushiIcons.volumeUp,
                  label: t.audio_volume,
                  tooltip: t.audio_volume,
                  expanded: open == _PlaybackTool.volume,
                  onPressed: () => _toggleTool(_PlaybackTool.volume),
                ),
              ),
              Expanded(
                child: ValueListenableBuilder<bool>(
                  valueListenable: ctrl.followAudio,
                  builder: (BuildContext context, bool on, Widget? _) =>
                      _ToolButton(
                        key: const ValueKey<String>(
                          'fushi_audiobook_tool_follow',
                        ),
                        focusId: 'audiobook_follow',
                        icon: on ? FushiIcons.link : FushiIcons.linkOff,
                        label: t.reader_audiobook_tool_follow,
                        tooltip: on
                            ? t.follow_audio_on_tooltip
                            : t.follow_audio_off_tooltip,
                        active: on,
                        toggled: on,
                        onPressed: () => ctrl.setFollowAudio(!on),
                      ),
                ),
              ),
            ],
          ),
        ),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.standard,
          alignment: Alignment.topCenter,
          child: open == null
              ? const SizedBox(width: double.infinity)
              : Padding(
                  key: ValueKey<_PlaybackTool>(open),
                  padding: const EdgeInsets.fromLTRB(
                    kReaderPanelInset,
                    0,
                    kReaderPanelInset,
                    12,
                  ),
                  child: ReaderPanelCard(
                    padding: const EdgeInsets.all(14),
                    child: switch (open) {
                      _PlaybackTool.speed => _buildSpeed(ctrl),
                      _PlaybackTool.timer => _buildTimer(timer),
                      _PlaybackTool.volume => _buildVolume(ctrl),
                    },
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildSpeed(AudiobookPlayerController ctrl) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      Row(
        children: <Widget>[
          Text(
            AudiobookSpeedSlider.format(ctrl.selectedSpeed),
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: AudiobookSpeedSlider(
              key: const ValueKey<String>('fushi_audiobook_panel_speed'),
              speed: ctrl.selectedSpeed,
              onChanged: (double v) => _setSpeed(ctrl, v),
            ),
          ),
        ],
      ),
      const SizedBox(height: 8),
      _ChoiceRow(
        children: <Widget>[
          for (final double v in kReaderAudiobookSpeedPresets)
            _choice(
              key: ValueKey<String>('fushi_audiobook_speed_$v'),
              label: '${v == v.roundToDouble() ? v.round() : v}x',
              selected: (ctrl.selectedSpeed - v).abs() < 0.01,
              onSelected: () => _setSpeed(ctrl, v),
            ),
        ],
      ),
    ],
  );

  Widget _buildTimer(AudiobookSleepTimer timer) => ListenableBuilder(
    listenable: timer,
    builder: (BuildContext context, Widget? _) => _ChoiceRow(
      children: <Widget>[
        for (final int minutes in kReaderAudiobookSleepMinutes)
          _choice(
            key: ValueKey<String>('fushi_audiobook_sleep_$minutes'),
            label: minutes == 0
                ? t.reader_audiobook_sleep_off
                : t.stat_format_minutes(n: minutes),
            selected: (timer.minutes ?? 0) == minutes,
            onSelected: () => timer.start(minutes),
          ),
      ],
    ),
  );

  Widget _buildVolume(AudiobookPlayerController ctrl) => ListenableBuilder(
    listenable: ctrl,
    builder: (BuildContext context, Widget? _) => AudiobookVolumeControl(
      key: const ValueKey<String>('fushi_audiobook_panel_volume'),
      color: FushiRoleColors.of(context).label,
      volume: ctrl.volume,
      onChanged: (double value) => unawaited(ctrl.setVolume(value)),
    ),
  );

  Widget _choice({
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onSelected,
  }) => FushiPressScale(
    child: FushiChoiceChip(
      key: key,
      label: SizedBox(
        width: double.infinity,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(label, maxLines: 1),
        ),
      ),
      labelPadding: EdgeInsets.zero,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      selected: selected,
      accentColor: FushiRoleColors.of(context).accent,
      showCheckmark: false,
      onSelected: (_) => onSelected(),
    ),
  );

  /// TTS 朗读中的「换声音」（换声音可能重起会话，先关面板）。
  Widget? _buildVoiceRow(AudiobookPlayerController ctrl) {
    final TtsReadAlong? tts = TtsReadAlong.forController(ctrl);
    final VoidCallback? onSwitch = widget.onSwitchTtsVoice;
    if (tts == null || onSwitch == null) return null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        kReaderPanelInset,
        0,
        kReaderPanelInset,
        8,
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: FushiPressScale(
          child: FushiChoiceChip(
            key: const ValueKey<String>(
              'fushi_audiobook_panel_tts_voice_switch',
            ),
            avatar: const FushiIcon(FushiIcons.voice, size: 18),
            label: Text(
              ttsVoiceDisplayName(tts.preset),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            tooltip: t.audiobook_tts_voices_section,
            selected: false,
            showCheckmark: false,
            onSelected: (_) => _closeThen(onSwitch),
          ),
        ),
      ),
    );
  }

  /// 当前章节不在已合成/录制有声书覆盖范围内时，直接在头部工具下方露出
  /// 「从当前位置朗读」与「制作有声书」快捷操作（#6286）。
  Widget? _buildUnsynthesizedTtsRow() {
    final VoidCallback? onStartTts = widget.onStartTts;
    if (onStartTts == null) return null;
    final VoidCallback? onStudio = widget.onOpenAudiobookStudio;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        kReaderPanelInset,
        0,
        kReaderPanelInset,
        8,
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: <Widget>[
          FushiPressScale(
            child: FushiChoiceChip(
              key: const ValueKey<String>(
                'fushi_audiobook_panel_unsynthesized_tts_chip',
              ),
              avatar: const FushiIcon(FushiIcons.voice, size: 18),
              label: Text(
                t.audiobook_tts_read_from_here,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              selected: false,
              showCheckmark: false,
              onSelected: (_) => _closeThen(onStartTts),
            ),
          ),
          if (onStudio != null)
            FushiPressScale(
              child: FushiChoiceChip(
                key: const ValueKey<String>(
                  'fushi_audiobook_panel_unsynthesized_studio_chip',
                ),
                avatar: const FushiIcon(FushiIcons.audiobook, size: 18),
                label: Text(
                  t.audiobook_studio_title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                selected: false,
                showCheckmark: false,
                onSelected: (_) => _closeThen(onStudio),
              ),
            ),
        ],
      ),
    );
  }

  /// 底部固定的一行「音频与字幕」，点开在它上方展开来源操作（都先关面板再做）。没有
  /// 音频、也没有任何操作时不画。
  Widget? _buildSource(
    AudiobookPlayerController? ctrl, {
    required double maxHeight,
  }) {
    final TtsReadAlong? tts = TtsReadAlong.forController(ctrl);
    Widget action(
      String key,
      IconData icon,
      String label,
      VoidCallback onTap,
    ) => ReaderPanelListItem(
      key: ValueKey<String>('fushi_audiobook_panel_$key'),
      leadingIcon: icon,
      title: label,
      onTap: () => _closeThen(onTap),
    );
    final List<Widget> actions = <Widget>[
      if (tts == null) ...<Widget>[
        if (widget.onStartTts case final VoidCallback run)
          action(
            'tts_start',
            FushiIcons.voice,
            t.audiobook_tts_read_from_here,
            run,
          ),
        if (widget.onPickAlignment case final VoidCallback run)
          action(
            'alignment',
            FushiIcons.alignLeft,
            t.audiobook_pick_alignment,
            run,
          ),
        if (widget.onTranscribe case final VoidCallback run)
          action(
            'transcribe',
            FushiIcons.voice,
            t.audiobook_transcribe_action,
            run,
          ),
        if (widget.onAudioImport case final VoidCallback run)
          action('import', FushiIcons.importFile, t.audio_import, run),
      ] else ...<Widget>[
        if (widget.onOpenTtsVoices case final VoidCallback run)
          action(
            'tts_voices',
            FushiIcons.voice,
            t.audiobook_tts_voice_settings,
            run,
          ),
        if (widget.onStopTts case final VoidCallback run)
          action('tts_stop', FushiIcons.stop, t.audiobook_tts_stop, run),
      ],
      if (widget.onOpenAudiobookStudio case final VoidCallback run)
        Semantics(
          identifier: 'fushi.reader.audiobook.studio',
          child: action(
            'studio',
            FushiIcons.audiobook,
            t.audiobook_studio_title,
            run,
          ),
        ),
    ];
    if (ctrl == null && actions.isEmpty) return null;
    final List<File> files = tts == null
        ? ctrl?.audioFiles ?? const <File>[]
        : const <File>[];
    final String? alignment = ctrl?.audiobook?.alignmentPath;
    final String value = tts != null
        ? tts.isWaitingForCurrent
              ? t.audiobook_tts_waiting
              : t.audiobook_tts_source_title(
                  name: ttsVoiceDisplayName(tts.preset),
                )
        : alignment == null || alignment.isEmpty
        ? t.reader_audiobook_source_no_alignment
        : p.basename(alignment);
    return _SourceBar(
      key: ValueKey<String>(
        tts == null
            ? 'fushi_audiobook_source_card'
            : 'fushi_audiobook_tts_source_card',
      ),
      value: value,
      expanded: _sourceOpen,
      onToggle: () => setState(() => _sourceOpen = !_sourceOpen),
      maxExpandedHeight: maxHeight,
      // TTS 每句一个音频文件，不列。
      notes: tts != null
          ? <String>[ttsProviderLabel(tts.preset.providerId)]
          : <String>[
              if (files.isNotEmpty)
                t.reader_audiobook_source_audio_files(n: files.length),
              if (files.length > 1)
                for (final (int i, File f) in files.indexed)
                  '${i + 1}  ${p.basename(f.path)}',
            ],
      actions: actions,
    );
  }

  /// 章节行：标题 + 该章在全书时间轴上的起点；当前章多一行本章还剩。点击先跳阅读器到
  /// 该章，再把音频定位到该章首句；没有音频的章变灰、只跳文字。
  IndexedWidgetBuilder _chapterBuilder(
    AudiobookPlayerController? ctrl,
    int currentEntry,
  ) {
    final List<int?> starts = _starts;
    final int totalMs = ctrl?.totalDuration.inMilliseconds ?? 0;
    final bool anyAudio = starts.any((int? ms) => ms != null);
    int? endOf(int i) {
      final int? start = starts[i];
      if (start == null) return null;
      for (int j = i + 1; j < starts.length; j++) {
        final int? next = starts[j];
        if (next != null && next > start) return next;
      }
      return totalMs > start ? totalMs : null;
    }

    return (BuildContext context, int i) {
      final TtuTocEntry entry = widget.toc[i];
      final bool current = i == currentEntry;
      final int? startMs = starts[i];
      final int? endMs = current ? endOf(i) : null;
      final Widget row = ReaderPanelListItem(
        key: ValueKey<String>('fushi_audiobook_chapter_$i'),
        title: entry.label,
        current: current,
        trailing: startMs == null
            ? null
            : Builder(
                builder: (BuildContext context) => DefaultTextStyle.merge(
                  // 颜色沿用行给尾部的那个（当前行与其余行不同）。
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: DefaultTextStyle.of(context).style.color,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                  // 大字号下不把章名挤没。
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 120),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerEnd,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: <Widget>[
                          Text(
                            _formatDuration(Duration(milliseconds: startMs)),
                          ),
                          if (ctrl != null && endMs != null)
                            // 走时只换这几个字，不重建行。
                            FushiRowSelector<String?>(
                              changes: _position,
                              select: () =>
                                  _shownMs >= startMs && _shownMs < endMs
                                  ? _timeLeft(ctrl, endMs)
                                  : null,
                              builder: (_, String? left) => left == null
                                  ? const SizedBox.shrink()
                                  : Text(
                                      left,
                                      key: const ValueKey<String>(
                                        'fushi_audiobook_chapter_left',
                                      ),
                                    ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
        onTap: () async {
          Navigator.of(context).pop();
          final AudioCue? first = ctrl == null ? null : _entryStartCue(ctrl, i);
          if (ctrl == null || first == null) {
            await widget.onJumpSection(entry.index, entry.fragment);
            return;
          }
          // BUG-3798：跳章 + 定音频是一次操作。跳章在飞期间音频还在旧章往下播，
          // 换句就解除手动导航护栏；新章一落地按旧章的句子判跨章，把 reader 拽回
          // 旧章（回弹）。先登记「音频马上由本处定位」，在那次 seek 发出前不发
          // 自动跨章；seek 由本处负责跳章，也不再替它发一次。
          ctrl.holdCrossChapterUntilCallerSeek();
          try {
            await widget.onJumpSection(entry.index, entry.fragment);
          } finally {
            await ctrl.skipToCue(
              first,
              callerPositionsReader: true,
              jumpSource: JumpSource.chapter,
            );
          }
        },
      );
      return anyAudio && startMs == null
          ? Opacity(opacity: 0.5, child: row)
          : row;
    };
  }
}

/// 点开后在原地展开的播放工具。
enum _PlaybackTool { speed, timer, volume }

/// 面板里的一颗自绘按钮：提示、焦点目标、读屏语义与两套按压反馈。内容由调用方画，
/// 按压外观随设计系统（MD3 水波 / Apple 变暗）。
class _PanelButton extends StatelessWidget {
  const _PanelButton({
    super.key,
    required this.focusId,
    required this.tooltip,
    required this.radius,
    required this.onPressed,
    required this.child,
    this.expanded,
    this.toggled,
  });

  final String focusId;
  final String tooltip;
  final double radius;
  final VoidCallback onPressed;
  final Widget child;
  final bool? expanded;
  final bool? toggled;

  @override
  Widget build(BuildContext context) {
    final BorderRadius border = BorderRadius.all(Radius.circular(radius));
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onPressed();
            return null;
          },
        ),
      },
      child: FushiFocusTarget(
        id: FushiFocusId(focusId),
        child: FushiTooltip(
          message: tooltip,
          child: Semantics(
            button: true,
            expanded: expanded,
            toggled: toggled,
            child: FushiSkinSwitch(
              material: (_) => Material(
                type: MaterialType.transparency,
                // Material 会把文字样式换回正文：沿用所在处的（色块底行）。
                textStyle: DefaultTextStyle.of(context).style,
                child: InkWell(
                  borderRadius: border,
                  onTap: onPressed,
                  child: child,
                ),
              ),
              apple: (_) => FushiPlainButton(
                borderRadius: border,
                onPressed: onPressed,
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 一行四键里的一颗：图标 + 短标签；生效中取强调色，展开中铺信息块底。
class _ToolButton extends StatelessWidget {
  const _ToolButton({
    super.key,
    required this.focusId,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
    this.expanded,
    this.toggled,
  });

  final String focusId;
  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback onPressed;
  final bool active;
  final bool? expanded;
  final bool? toggled;

  @override
  Widget build(BuildContext context) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final Color color = active ? roles.accent : roles.secondaryLabel;
    final Color fill = ReaderPanelCard.backgroundFor(
      context,
      ReaderPanelCardTone.neutral,
    );
    return _PanelButton(
      focusId: focusId,
      tooltip: tooltip,
      radius: 14,
      expanded: expanded,
      toggled: toggled,
      onPressed: onPressed,
      child: AnimatedContainer(
        duration: fushiMotionDuration(context, FushiMotion.short),
        curve: FushiMotion.standard,
        height: readerPanelRowMinHeight(context),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: const BorderRadius.all(Radius.circular(14)),
          color: fill.withValues(alpha: expanded ?? false ? fill.a : 0),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: <Widget>[
              FushiIcon(icon, size: 20, color: color),
              Text(
                label,
                maxLines: 1,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: color,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 一排等宽的单选胶囊。
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Row(
    spacing: 6,
    children: <Widget>[for (final Widget c in children) Expanded(child: c)],
  );
}

/// 面板底部固定的「音频与字幕 <文件名>」行，[expanded] 时来源操作在它上方展开。
/// 颜色随 [FushiRoleColors]，行与按压反馈走面板公共件。
class _SourceBar extends StatelessWidget {
  const _SourceBar({
    super.key,
    required this.value,
    required this.expanded,
    required this.onToggle,
    required this.maxExpandedHeight,
    required this.notes,
    required this.actions,
  });

  final String value;
  final bool expanded;
  final VoidCallback onToggle;
  final double maxExpandedHeight;

  /// 展开后操作之前的说明行（音频文件数、各文件名、TTS 引擎）。
  final List<String> notes;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final TextTheme text = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: roles.separator)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          FushiAnimatedSize(
            duration: fushiMotionDuration(context, FushiMotion.medium),
            curve: FushiMotion.standard,
            alignment: Alignment.bottomCenter,
            child: !expanded
                ? const SizedBox(width: double.infinity)
                : ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxExpandedHeight),
                    child: SingleChildScrollView(
                      key: const ValueKey<String>(
                        'fushi_audiobook_source_actions',
                      ),
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          for (final String note in notes)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 2, 12, 2),
                              child: Text(
                                note,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodySmall?.copyWith(
                                  color: roles.secondaryLabel,
                                ),
                              ),
                            ),
                          ...actions,
                        ],
                      ),
                    ),
                  ),
          ),
          _PanelButton(
            key: const ValueKey<String>('fushi_audiobook_source_toggle'),
            focusId: 'audiobook_panel_source',
            tooltip: t.reader_audiobook_source_title,
            radius: 0,
            expanded: expanded,
            onPressed: onToggle,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  children: <Widget>[
                    FushiIcon(
                      FushiIcons.audio,
                      size: 20,
                      color: roles.secondaryLabel,
                    ),
                    const SizedBox(width: 10),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 160),
                      child: Text(
                        t.reader_audiobook_source_title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: text.labelLarge?.copyWith(color: roles.label),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: text.bodySmall?.copyWith(
                          color: roles.secondaryLabel,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    AnimatedRotation(
                      turns: expanded ? 0.5 : 0,
                      duration: fushiMotionDuration(context, FushiMotion.short),
                      child: FushiIcon(
                        FushiIcons.expandLess,
                        size: 20,
                        color: roles.secondaryLabel,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 让 [child] 在它上方 [extra] 高的空白里也能按到：色块里的进度条画得矮，手指不该
/// 非得压中那 22 高。只扩命中、不改布局，落点夹回 child 的边缘。与设计系统无关。
class _TouchSlopAbove extends SingleChildRenderObjectWidget {
  const _TouchSlopAbove({required super.child});

  static const double extra = 10;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTouchSlopAbove();
}

class _RenderTouchSlopAbove extends RenderProxyBox {
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final bool above =
        position.dy < 0 &&
        position.dy >= -_TouchSlopAbove.extra &&
        position.dx >= 0 &&
        position.dx < size.width;
    return super.hitTest(
      result,
      position: above ? Offset(position.dx, 0) : position,
    );
  }
}

/// 全书进度条的轨道：先画默认圆角轨道，再在**同一个 trackRect** 上画章节刻度
/// （每章首句在全书时间轴上的位置）。
///
/// 刻度曾是 slider 下方单独一条 `CustomPaint`，左右硬写 24px 内缩；而 slider 的
/// 轨道内缩是 `max(overlay, thumb) / 2`（本面板 overlayRadius 12 → 12px），两者
/// 对不上，刻度整体被往中间压、离两端越远偏得越多，拇指走到章首时和刻度错开。
/// 非离散 slider 的拇指中心就是 `trackRect.left + value * trackRect.width`，刻度
/// 用同一公式即与进度恒对齐。
///
/// 「跳转记录」的返回点 / 前进点（[jumpBack] / [jumpForward]）也画在这条
/// trackRect 上（与 [JumpProgressMarksPainter] 同一套刻度外观），理由同上：
/// 叠一层同宽盒子对不齐 slider 的轨道内缩。
class ReaderAudiobookChapterTrackShape extends SliderTrackShape {
  const ReaderAudiobookChapterTrackShape({
    required this.fractions,
    required this.tickColor,
    this.inner = const RoundedRectSliderTrackShape(),
    this.jumpBack = const <double>[],
    this.jumpForward = const <double>[],
    this.jumpBackColor = const Color(0x00000000),
    this.jumpForwardColor = const Color(0x00000000),
    this.jumpHaloColor = const Color(0x00000000),
  });

  /// 章首在全书时间轴上的位置（0~1，已去掉两端）。
  final List<double> fractions;
  final Color tickColor;
  final SliderTrackShape inner;

  /// 跳转落点（0~1）：返回点 / 前进点。
  final List<double> jumpBack;
  final List<double> jumpForward;
  final Color jumpBackColor;
  final Color jumpForwardColor;
  final Color jumpHaloColor;

  /// 跳转刻度的高度（比轨道高，压在已播放填充上也看得见）。
  static const double jumpTickHeight = 16;

  /// 刻度 x 坐标：与非离散 slider 的拇指中心同一公式。
  static double tickX(Rect trackRect, double fraction, TextDirection dir) {
    final double f = dir == TextDirection.rtl ? 1 - fraction : fraction;
    return trackRect.left + f * trackRect.width;
  }

  @override
  bool get isRounded => inner.isRounded;

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) => inner.getPreferredRect(
    parentBox: parentBox,
    offset: offset,
    sliderTheme: sliderTheme,
    isEnabled: isEnabled,
    isDiscrete: isDiscrete,
  );

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isEnabled = false,
    bool isDiscrete = false,
    required TextDirection textDirection,
  }) {
    inner.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
      textDirection: textDirection,
    );
    if (fractions.isEmpty && jumpBack.isEmpty && jumpForward.isEmpty) return;
    final Rect trackRect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    _paintChapterTicks(context.canvas, trackRect, textDirection);
    if (jumpBack.isEmpty && jumpForward.isEmpty) return;
    List<double> directed(List<double> fs) => <double>[
      for (final double f in fs) textDirection == TextDirection.rtl ? 1 - f : f,
    ];
    final Canvas canvas = context.canvas;
    canvas.save();
    canvas.translate(trackRect.left, trackRect.center.dy - jumpTickHeight / 2);
    JumpProgressMarksPainter(
      back: directed(jumpBack),
      forward: directed(jumpForward),
      backColor: jumpBackColor,
      forwardColor: jumpForwardColor,
      haloColor: jumpHaloColor,
      tickWidth: 3,
      tickHeight: jumpTickHeight,
    ).paint(canvas, Size(trackRect.width, jumpTickHeight));
    canvas.restore();
  }

  void _paintChapterTicks(
    Canvas canvas,
    Rect trackRect,
    TextDirection textDirection,
  ) {
    if (fractions.isEmpty) return;
    final double half = trackRect.height / 2 + 3;
    final Paint paint = Paint()
      ..color = tickColor
      ..strokeWidth = 1.5;
    for (final double f in fractions) {
      final double x = tickX(trackRect, f, textDirection);
      canvas.drawLine(
        Offset(x, trackRect.center.dy - half),
        Offset(x, trackRect.center.dy + half),
        paint,
      );
    }
  }
}

/// 倍速预设（chip 组）。
const List<double> kReaderAudiobookSpeedPresets = <double>[
  0.75,
  1.0,
  1.25,
  1.5,
  2.0,
];

/// 睡眠定时的选项（分钟）；0 = 关闭。
const List<int> kReaderAudiobookSleepMinutes = <int>[0, 15, 30, 45, 60];

/// 有声书睡眠定时：到点暂停。计时器挂在控制器上（[Expando]），关掉侧板照样走；
/// 换书（换控制器）自然失效。
///
/// 是 [Listenable]：开 / 关 / 到点，以及运行中剩余分钟每跨一分钟都通知一次。
/// 歌词覆盖层只随控制器通知重建，暂停时控制器不再通知，之前睡眠按钮的剩余分钟
/// 提示就停在开定时那一刻；暂停中到点时 `pause()` 也不会再通知，按钮一直亮着
/// 「剩余 1 分钟」。现在覆盖层同时监听它。
class AudiobookSleepTimer extends ChangeNotifier {
  AudiobookSleepTimer._(this._onExpire);

  /// 测试用：不挂控制器，到点只回调 [onExpire]。
  @visibleForTesting
  AudiobookSleepTimer.forTesting({required VoidCallback onExpire})
    : _onExpire = onExpire;

  static final Expando<AudiobookSleepTimer> _byController =
      Expando<AudiobookSleepTimer>('audiobookSleepTimer');

  static AudiobookSleepTimer of(AudiobookPlayerController controller) =>
      _byController[controller] ??= AudiobookSleepTimer._(
        () => unawaited(controller.pause()),
      );

  /// 当前时刻（测试注入假时钟）。
  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  final VoidCallback _onExpire;
  Timer? _timer;
  Timer? _minuteTick;
  DateTime? _endsAt;
  int? _minutes;

  /// 正在跑的定时当初选的是几分钟；没开 = null。
  int? get minutes => _minutes;

  /// 剩余分钟（向上取整，至少 1）；没开定时 = null。
  int? get remainingMinutes {
    final int? ms = _remainingMs;
    return ms == null ? null : (ms / 60000).ceil();
  }

  int? get _remainingMs {
    final DateTime? end = _endsAt;
    if (end == null) return null;
    final int ms = end.difference(now()).inMilliseconds;
    return ms <= 0 ? null : ms;
  }

  /// 开 [minutes] 分钟定时；null 或 0 = 关闭。
  void start(int? minutes) {
    _cancel();
    if (minutes != null && minutes > 0) {
      final Duration d = Duration(minutes: minutes);
      _endsAt = now().add(d);
      _minutes = minutes;
      _timer = Timer(d, () {
        _cancel();
        _onExpire();
        notifyListeners();
      });
      _scheduleMinuteTick();
    }
    notifyListeners();
  }

  void _cancel() {
    _timer?.cancel();
    _timer = null;
    _minuteTick?.cancel();
    _minuteTick = null;
    _endsAt = null;
    _minutes = null;
  }

  /// 在剩余分钟（向上取整）下一次变小的那一刻通知。
  void _scheduleMinuteTick() {
    _minuteTick?.cancel();
    final int? ms = _remainingMs;
    if (ms == null) return;
    final int intoMinute = ms % 60000;
    // 恰在整分上：再过一整分钟读数才变；否则过完这一分钟的零头就变。
    final int delay = (intoMinute == 0 ? 60000 : intoMinute) + 1;
    if (delay >= ms) return; // 最后一分钟交给到点回调。
    _minuteTick = Timer(Duration(milliseconds: delay), () {
      _minuteTick = null;
      notifyListeners();
      _scheduleMinuteTick();
    });
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }
}
