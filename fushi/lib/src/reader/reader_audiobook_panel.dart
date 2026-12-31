/// 有声书侧板内容（2026-10 重设计，用户：「有声书的侧边栏那块也优化一下」）。
///
/// 页头（图标 / 标题 / 当前章 / 关闭）由外壳 [ReaderSideSheet] 画；本组件是 body：
///  * 「正在播放」卡：M3E primaryContainer 饱和色块（Apple 分组卡）——封面、当前句
///    （交叉淡入）、可拖动的全书进度（章节刻度 + 随播放波动的波浪）、大号时间、
///    传输行（中间是形状变形的播放 FAB）、倍速滑块（与歌词模式同款）与跟随键；
///  * 章节列表：从概览与资源入口开始，当前章高亮且可按需定位；点章跳转阅读与
///    音频位置。音量 / 速度 / 延迟 / 播放条等播放设置在「阅读设置 › 有声书」页
///    （2026-10-09 起本面板不再有重复的「设置」页签）。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:fushi/src/utils/cover_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_section_cue_index.dart';
import 'package:fushi/src/media/audiobook/audiobook_jump.dart';
import 'package:fushi/src/media/audiobook/audiobook_play_bar.dart'
    show AudiobookFollowAudioButton, AudiobookPlayFab;
import 'package:fushi/src/media/audiobook/audiobook_volume_slider.dart';
import 'package:fushi/src/media/audiobook/audiobook_speed_slider.dart';
import 'package:fushi/src/media/audiobook/tts/tts_read_along.dart';
import 'package:fushi/src/media/audiobook/tts/tts_ui_text.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_choice.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/components/fushi_jump_history_controls.dart'
    show JumpProgressMarksPainter;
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
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:fushi/src/reader/reader_panel_skin.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';

/// 「信息卡固定 + tab 内容独立滚动」形态所需的最小可用高度（dp）。
///
/// 固定部分在**挂了控制器**时（封面 + 当前句 + 进度条 + 大号时间 + 五颗传输键含
/// 80 的播放 FAB + 倍速 chip 组 + 倍速滑块行 + 标签栏 + 间距）约 520dp；再留
/// ≥128dp 给 tab 视口，才够看见几行章节。低于此高度就得整块面板一起滚——见
/// [readerAudiobookPanelPinsHero]。曾是 440（按没有控制器的空状态卡估的），挂上
/// 真实控制器后 400×460 底部溢出 108px（HBK039）。
const double kReaderAudiobookPanelPinnedMinHeight = 660.0;

/// 给定可用高度下，面板是否还能把信息卡钉住、只让 tab 内容滚。
///
/// 为什么需要这道判据：面板原先恒为「Column(min) + Flexible(tab 滚动区)」。
/// `Flexible` 在高度不够时**不会溢出报错，而是被压到 ~0**——手机横屏（如
/// 768×348dp，bottom sheet 只有 0.9×348≈313dp）下实测 tab 视口只剩 1.2px，
/// `maxScrollExtent` 也近乎 0：标签栏以下的资源 / 章节 / 设置既看不见、也**滚不
/// 出来**，且因为没有 overflow 报错而在测试里毫无痕迹。
bool readerAudiobookPanelPinsHero(double availableHeight) =>
    availableHeight.isFinite &&
    availableHeight >= kReaderAudiobookPanelPinnedMinHeight;

/// 「有声书」面板只剩章节一页（2026-10-09 用户拍板砍掉面板里的「设置」子页签：
/// 它与「阅读设置 › 有声书」页重复；音量 / 速度 / 延迟 / 播放条等行已并进那一页，
/// 见 `ReaderQuickSettingsSheet._buildSettingsTabContent`）。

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
    this.onStopTts,
    this.onOpenTtsVoices,
    this.onSwitchTtsVoice,
    this.cueStudyOffset,
    this.jumpMarks,
    this.tick = const Duration(seconds: 1),
  });

  /// 「跳转记录」在全书时间轴上的落点（0~1，返回点 / 前进点），画在整书进度条
  /// 的轨道上、只看不点。每次 build 现取（面板开着时也会发生跳转）；null 或刻度
  /// 设置关闭时不画。
  final ({List<double> back, List<double> forward}) Function()? jumpMarks;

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
  /// 本面板，工作室要在「工具」卡里有一颗按钮。null = 本书不能进工作室，不渲染。
  final VoidCallback? onOpenAudiobookStudio;
  final VoidCallback? onPickAlignment;
  final VoidCallback? onTranscribe;

  /// TTS 朗读会话的「停止朗读」/「朗读声音」（录音有声书时不用）。
  final VoidCallback? onStopTts;
  final VoidCallback? onOpenTtsVoices;

  /// TTS 朗读中「切换声音」：正在播放卡上的声音 chip 点开快速切换（先关面板，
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

  /// 侧板路由的进场动画是否已落定。错峰进场在它落定之后才开窗：之前进场窗口从
  /// 面板挂载起算（600ms），恰好和侧板自己的滑入（约 300–400ms）重叠，各卡的
  /// 淡入上移全被「整块滑进来」盖掉，看起来就是静态的（10-06 用户「没有动画」）。
  bool _routeSettled = true;
  Animation<double>? _routeAnimation;

  /// BUG-6400：一只钟通知当前句、时间轴和概览数字。各处只订阅要显示的值，
  /// 没变就不请帧。暂停时仍需观察外部 seek、跳转记录、晚到的时长和 TTS 状态。
  final FushiRowSignal _clock = FushiRowSignal();
  bool _tickerEnabled = false;
  bool _checkTimeline = false;
  Record? _panelInputs;
  int _positionMs = 0;
  List<int?> _starts = const <int?>[];
  List<File> _sourceFiles = const <File>[];
  _JumpMarks _marks = (back: const <double>[], forward: const <double>[]);

  /// 汇点：概览三格与时间轴的刷新判据用同一时刻的显示位置，避免各取一次跨过秒界。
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
      setState(() {
        _routeSettled = true;
        // 内容重挂载（进场窗口此刻才开）：章节列表从顶部展示概览与资源入口。
      });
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

  static String _formatMsValue(double ms) =>
      _formatDuration(Duration(milliseconds: ms.round()));

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AudiobookPlayerController? ctrl = widget.controller;
    _panelInputs = ctrl == null ? null : _inputs(ctrl);
    _samplePosition(ctrl);
    _checkTimeline = false;
    // 进度刻度与章节列表用同一份起点，走时和拖动都不重扫目录。
    _starts = <int?>[
      for (int i = 0; i < widget.toc.length; i++)
        if (ctrl == null) null else _entryStartMs(ctrl, i),
    ];
    final List<Widget> head = <Widget>[
      readerPanelStagger(0, _buildHero(theme, ctrl)),
      const SizedBox(height: 12),
    ];
    // 章节列表自带一个进场窗口（新挂载的 scope），与「正在播放」卡错峰进场。
    Widget chaptersBody({Widget? header}) => KeyedSubtree(
      key: const ValueKey<String>('fushi_audiobook_tab_chapters'),
      child: FushiEntranceScope(
        child: _buildChaptersTab(theme, ctrl, header: header),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          // 高度够 → 「正在播放」卡钉住、只有章节列表滚；不够（手机竖屏 sheet 去掉
          // 标题后常 < 660，横屏更矮）→ 「正在播放」卡与章节列表并进**同一条**
          // 滚动（CustomScrollView），一指滚到底。曾是「外层滚动 + 固定高度的内层
          // 章节列表」两层嵌套：手指落在列表上只滚内层，外层够不到底，章节只露
          // 一小截且滚不到底（k2ykdRRxC3）。
          final bool pinned = readerAudiobookPanelPinsHero(
            constraints.maxHeight,
          );
          Widget gate(Widget child) => _routeSettled
              ? KeyedSubtree(
                  key: const ValueKey<String>('fushi_audiobook_settled'),
                  child: child,
                )
              : IgnorePointer(child: Opacity(opacity: 0, child: child));
          if (pinned) {
            return gate(
              FushiEntranceScope(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    ...head,
                    Expanded(child: chaptersBody()),
                  ],
                ),
              ),
            );
          }
          if (!constraints.maxHeight.isFinite) {
            return gate(
              FushiEntranceScope(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    ...head,
                    SizedBox(height: 320, child: chaptersBody()),
                  ],
                ),
              ),
            );
          }
          // 单滚动：「正在播放」卡作为列表头 sliver 进的是 [chaptersBody] 自己的
          // 进场 scope，外面不再套一层。
          return gate(
            chaptersBody(
              header: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: head,
              ),
            ),
          );
        },
      ),
    );
  }

  /// 「正在播放」卡：M3E primaryContainer 饱和色块（Apple 分组卡）——封面 + 当前句
  /// + 全书进度（可拖动，章节刻度）+ 大号时间 + 传输行（形状变形播放 FAB）+ 倍速与
  /// 跟随。没挂控制器时只给导入入口。
  Widget _buildHero(ThemeData theme, AudiobookPlayerController? ctrl) {
    const ReaderPanelCardTone tone = ReaderPanelCardTone.emphasis;
    final Color fg = ReaderPanelCard.foregroundFor(context, tone);
    final String? coverPath = widget.coverPath;
    if (ctrl == null) {
      return ReaderPanelCard(
        tone: tone,
        child: ReaderPanelEmpty(
          icon: FushiIcons.audiobook,
          message: widget.title.isEmpty
              ? t.reader_audiobook_empty_hint
              : '${widget.title}\n${t.reader_audiobook_empty_hint}',
          actionLabel: widget.onAudioImport == null ? null : t.audio_import,
          onAction: widget.onAudioImport == null
              ? null
              : () {
                  Navigator.of(context).pop();
                  widget.onAudioImport!();
                },
        ),
      );
    }
    return ReaderPanelCard(
      key: const ValueKey<String>('fushi_audiobook_now_playing'),
      tone: tone,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (coverPath != null) ...<Widget>[
                // M3E 大封面：大圆角 + 两层投影把它从色块里托起来；Apple 小圆角。
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.all(
                      Radius.circular(ReaderPanelSkin.of(context).coverRadius),
                    ),
                    boxShadow: ReaderPanelSkin.of(context).coverShadows,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.all(
                      Radius.circular(ReaderPanelSkin.of(context).coverRadius),
                    ),
                    // NSFW 书（祖先挂了要模糊的 [ShelfCoverNsfw]）封面打模糊。
                    child: NsfwCoverBlur(
                      blur: ShelfCoverNsfw.blurOf(context),
                      child: Image(
                        image: resizedFileImage(File(coverPath)),
                        key: const ValueKey<String>('fushi_audiobook_cover'),
                        width: 92,
                        height: 128,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            const SizedBox(width: 92, height: 128),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      t.reader_audiobook_now_playing,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: fg.withValues(alpha: 0.75),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if ((widget.chapterLabel ?? '').trim().isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          widget.chapterLabel!.trim(),
                          key: const ValueKey<String>(
                            'fushi_audiobook_hero_chapter',
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: fg.withValues(alpha: 0.7),
                          ),
                        ),
                      ),
                    const SizedBox(height: 4),
                    FushiRowSelector<String>(
                      changes: _clock,
                      select: () => ctrl.currentCue?.text.trim() ?? '',
                      builder: (BuildContext context, String cueText) =>
                          AnimatedSwitcher(
                            duration: fushiMotionDuration(
                              context,
                              FushiMotion.short,
                            ),
                            switchInCurve: FushiMotion.enter,
                            switchOutCurve: FushiMotion.exit,
                            layoutBuilder:
                                (Widget? current, List<Widget> previous) =>
                                    Stack(
                                      alignment: AlignmentDirectional.topStart,
                                      children: <Widget>[
                                        ...previous,
                                        if (current != null) current,
                                      ],
                                    ),
                            child: Text(
                              cueText.isEmpty ? widget.title : cueText,
                              key: ValueKey<String>(
                                'fushi_audiobook_cue_$cueText',
                              ),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: fg,
                                fontWeight: FontWeight.w600,
                                height: 1.4,
                              ),
                            ),
                          ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _buildTransport(theme, ctrl, fg),
        ],
      ),
    );
  }

  /// 整书进度条与时间。拖动只刷新本段，松手才跨文件 seek。概览始终显示实际播放位置。
  Widget _buildProgress(
    ThemeData theme,
    AudiobookPlayerController ctrl,
    Color fg,
    List<double> ticks,
    _JumpMarks jumps,
    StateSetter update,
    Widget jumpActions,
  ) {
    final Duration dur = ctrl.totalDuration;
    final int durMs = dur.inMilliseconds;
    final Duration pos = Duration(
      // 汇点：整书进度条与大号时间（显示）。
      milliseconds: _dragMs ?? ctrl.globalPosition.sinkMs,
    );
    final double value = durMs > 0
        ? (pos.inMilliseconds / durMs).clamp(0.0, 1.0)
        : 0.0;
    final ColorScheme scheme = theme.colorScheme;
    Widget slider(SliderThemeData data, {required bool? year2023}) =>
        SliderTheme(
          data: data,
          child: FushiSlider(
            key: const ValueKey<String>('fushi_audiobook_panel_slider'),
            value: value,
            ticks: ticks,
            year2023: year2023,
            label: _formatDuration(pos),
            onChangeStart: durMs > 0
                ? (double v) => update(() => _dragMs = (v * durMs).round())
                : null,
            onChanged: durMs > 0
                ? (double v) => update(() => _dragMs = (v * durMs).round())
                : null,
            onChangeEnd: durMs > 0
                ? (double v) {
                    update(() => _dragMs = null);
                    unawaited(ctrl.seekGlobalMs((v * durMs).round()));
                  }
                : null,
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        // M3E：粗轨道滑块（S 档 24，竖条把手、按下变窄、拖动时时间气泡），章节刻度
        // 与跳转落点刻度画在同一条轨道上；Apple 保持细轨道 iOS 滑块（year2023 跟主题）。
        FushiSkinSwitch(
          apple: (BuildContext context) {
            final SliderThemeData base = SliderTheme.of(context);
            return slider(
              base.copyWith(
                trackHeight: 3,
                trackShape: ReaderAudiobookChapterTrackShape(
                  fractions: ticks,
                  tickColor: fg.withValues(alpha: 0.55),
                  jumpBack: jumps.back,
                  jumpForward: jumps.forward,
                  jumpBackColor: scheme.tertiary,
                  jumpForwardColor: scheme.secondary,
                  jumpHaloColor: scheme.surface,
                ),
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              ),
              year2023: null,
            );
          },
          material: (BuildContext context) {
            final SliderThemeData base = SliderTheme.of(context);
            return slider(
              fushiSliderSizeTheme(
                base.copyWith(
                  activeTrackColor: fg,
                  inactiveTrackColor: fg.withValues(alpha: 0.22),
                  thumbColor: fg,
                  valueIndicatorColor: theme.colorScheme.inverseSurface,
                  trackShape: ReaderAudiobookChapterTrackShape(
                    fractions: ticks,
                    tickColor: theme.colorScheme.primaryContainer.withValues(
                      alpha: 0.9,
                    ),
                    inner: const GappedSliderTrackShape(),
                    jumpBack: jumps.back,
                    jumpForward: jumps.forward,
                    jumpBackColor: scheme.tertiary,
                    jumpForwardColor: scheme.secondary,
                    jumpHaloColor: scheme.surface,
                  ),
                  thumbShape: const HandleThumbShape(),
                  showValueIndicator: ShowValueIndicator.onDrag,
                ),
                FushiSliderSize.s,
              ),
              year2023: false,
            );
          },
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              // 窄面板（320）里大号时间按比例缩小，不把右侧剩余时间挤出去（HBK039）。
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.bottomStart,
                  child: ReaderStatNumber(
                    key: const ValueKey<String>('fushi_audiobook_time'),
                    value: _formatDuration(pos),
                    color: fg,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              jumpActions,
              // 右端：剩余（-m:ss，按原速）在上、总时长在下。
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  _RollingText(
                    key: const ValueKey<String>('fushi_audiobook_remaining'),
                    text:
                        '-${_formatDuration(dur > pos ? dur - pos : Duration.zero)}',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                  Text(
                    _formatDuration(dur),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: fg.withValues(alpha: 0.7),
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTransport(
    ThemeData theme,
    AudiobookPlayerController ctrl,
    Color fg,
  ) {
    final int durMs = ctrl.totalDuration.inMilliseconds;
    final List<double> ticks = <double>[
      if (durMs > 0)
        for (final int? ms in _starts)
          if (ms != null && ms > 0 && ms < durMs) ms / durMs,
    ];
    final Widget jumpActions = AudiobookJumpActions(
      controller: ctrl,
      color: fg,
    );
    final ButtonStyle flat = IconButton.styleFrom(foregroundColor: fg);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        FushiRowSelector<({int ms, _JumpMarks marks})>(
          changes: _clock,
          // 拖动时滑块只跟手指，概览继续走。跳转记录在暂停时也可能变化。
          select: () => (ms: _dragMs ?? _positionMs, marks: _readMarks()),
          builder:
              (BuildContext context, ({int ms, _JumpMarks marks}) progress) =>
                  StatefulBuilder(
                    builder: (BuildContext context, StateSetter update) =>
                        _buildProgress(
                          theme,
                          ctrl,
                          fg,
                          ticks,
                          progress.marks,
                          update,
                          jumpActions,
                        ),
                  ),
        ),
        const SizedBox(height: 4),
        // 五颗传输键（含 80 的播放 FAB）自然宽约 300：窄面板里整排等比缩小，
        // 不溢出、不丢键（HBK039）。
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FushiIconButtonControl(
                tooltip: '-10s',
                style: flat,
                icon: const FushiIcon(Icons.replay_10_rounded),
                onPressed: () => unawaited(ctrl.seekRelative(-10)),
              ),
              FushiIconButtonControl(
                tooltip: t.prev_sentence,
                style: flat,
                iconSize: 36,
                icon: const FushiIcon(Icons.skip_previous_rounded),
                onPressed: () => unawaited(ctrl.skipToPrevCue()),
              ),
              const SizedBox(width: 6),
              KeyedSubtree(
                key: const ValueKey<String>('fushi_audiobook_panel_play'),
                child: FushiPressScale(
                  scale: 0.92,
                  child: AudiobookPlayFab(controller: ctrl, size: 80),
                ),
              ),
              const SizedBox(width: 6),
              FushiIconButtonControl(
                tooltip: t.next_sentence,
                style: flat,
                iconSize: 36,
                icon: const FushiIcon(Icons.skip_next_rounded),
                onPressed: () => unawaited(ctrl.skipToNextCue()),
              ),
              FushiIconButtonControl(
                tooltip: '+10s',
                style: flat,
                icon: const FushiIcon(Icons.forward_10_rounded),
                onPressed: () => unawaited(ctrl.seekRelative(10)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        // 倍速预设 chip 组（M3E），下面一行是同款自定义拖动条；睡眠定时 chip。
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            for (final double v in kReaderAudiobookSpeedPresets)
              FushiPressScale(
                child: FushiChoiceChip(
                  key: ValueKey<String>('fushi_audiobook_speed_$v'),
                  label: Text(AudiobookSpeedSlider.format(v)),
                  selected: (ctrl.selectedSpeed - v).abs() < 0.01,
                  // 选中态铺主色（MD3 默认的 secondaryContainer 淡粉在
                  // primaryContainer 卡上几乎看不出选中；Apple 胶囊用同色实底）。
                  accentColor: theme.colorScheme.primary,
                  showCheckmark: false,
                  onSelected: (_) {
                    unawaited(ctrl.setSpeed(v));
                    setState(() {});
                  },
                ),
              ),
            if (TtsReadAlong.forController(ctrl) case final TtsReadAlong tts
                when widget.onSwitchTtsVoice != null)
              FushiPressScale(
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
                  onSelected: (_) {
                    Navigator.of(context).pop();
                    widget.onSwitchTtsVoice!();
                  },
                ),
              ),
            FushiPressScale(child: _SleepTimerChip(controller: ctrl)),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: <Widget>[
            FushiIcon(Icons.speed_rounded, color: fg, size: 20),
            const SizedBox(width: 6),
            // 定宽让拖动条不随读数抖；重听时的长读数（「1.00x → 1.95x」）撑开它。
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 52),
              child: Text(
                AudiobookSpeedSlider.format(
                  ctrl.selectedSpeed,
                  relisten: ctrl.relistenSpeed,
                ),
                style: theme.textTheme.labelLarge?.copyWith(
                  color: fg,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ),
            Expanded(
              child: AudiobookSpeedSlider(
                key: const ValueKey<String>('fushi_audiobook_panel_speed'),
                speed: ctrl.selectedSpeed,
                onChanged: (double v) {
                  unawaited(ctrl.setSpeed(v));
                  setState(() {});
                },
              ),
            ),
            AudiobookFollowAudioButton(controller: ctrl, foregroundColor: fg),
          ],
        ),
        ListenableBuilder(
          listenable: ctrl,
          builder: (BuildContext context, Widget? child) =>
              AudiobookVolumeControl(
                key: const ValueKey<String>('fushi_audiobook_panel_volume'),
                color: fg,
                volume: ctrl.volume,
                onChanged: (double value) => unawaited(ctrl.setVolume(value)),
              ),
        ),
      ],
    );
  }

  /// 「设置」页：音量 / 速度 / 延迟等（调用方提供），底部次级分组收低频的资源操作
  /// （音频文件、对齐文件、转录、导入音频）。
  /// 「对齐与转录」卡：对齐文件（当前文件名 / 未选）+ 音频文件数，下面一排 tonal
  /// 按钮是低频的资源操作（重新选对齐文件 / 设备转录 / 导入音频），多文件时再列出
  /// 各文件名。只读控制器已有的数据，操作都是调用方原有的回调。
  Widget _buildSourceCard(ThemeData theme, AudiobookPlayerController? ctrl) {
    final TtsReadAlong? tts = TtsReadAlong.forController(ctrl);
    if (tts != null) return _buildTtsSourceCard(theme, tts);
    final List<File> files = ctrl?.audioFiles ?? const <File>[];
    final String? alignmentPath = ctrl?.audiobook?.alignmentPath;
    final String? alignmentName = alignmentPath == null || alignmentPath.isEmpty
        ? null
        : p.basename(alignmentPath);
    void closeThen(VoidCallback action) {
      Navigator.of(context).pop();
      action();
    }

    final Color fg = ReaderPanelCard.foregroundFor(
      context,
      ReaderPanelCardTone.neutral,
    );
    final List<Widget> actions = <Widget>[
      if (widget.onPickAlignment != null)
        FushiFilledButton.tonalIcon(
          key: const ValueKey<String>('fushi_audiobook_panel_alignment'),
          size: FushiButtonSize.xs,
          onPressed: () => closeThen(widget.onPickAlignment!),
          icon: const FushiIcon(FushiIcons.alignLeft, size: 18),
          label: Text(t.audiobook_pick_alignment),
        ),
      if (widget.onTranscribe != null)
        FushiFilledButton.tonalIcon(
          key: const ValueKey<String>('fushi_audiobook_panel_transcribe'),
          size: FushiButtonSize.xs,
          onPressed: () => closeThen(widget.onTranscribe!),
          icon: const FushiIcon(FushiIcons.voice, size: 18),
          label: Text(t.audiobook_transcribe_action),
        ),
      if (widget.onAudioImport != null)
        FushiFilledButton.tonalIcon(
          key: const ValueKey<String>('fushi_audiobook_panel_import'),
          size: FushiButtonSize.xs,
          onPressed: () => closeThen(widget.onAudioImport!),
          icon: const FushiIcon(FushiIcons.importFile, size: 18),
          label: Text(t.audio_import),
        ),
      ?_buildStudioButton(closeThen),
    ];
    return ReaderPanelCard(
      key: const ValueKey<String>('fushi_audiobook_source_card'),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              const ReaderPanelIconBadge(icon: FushiIcons.audio),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      alignmentName ?? t.reader_audiobook_source_no_alignment,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: fg,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (files.isNotEmpty)
                      Text(
                        t.reader_audiobook_source_audio_files(n: files.length),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: fg.withValues(alpha: 0.7),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (files.length > 1) ...<Widget>[
            const SizedBox(height: 10),
            for (int i = 0; i < files.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: 28,
                      child: Text(
                        '${i + 1}',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: fg.withValues(alpha: 0.6),
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        p.basename(files[i].path),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(color: fg),
                      ),
                    ),
                  ],
                ),
              ),
          ],
          if (actions.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: actions),
          ],
        ],
      ),
    );
  }

  /// TTS 朗读时的「音频来源」卡：当前声音 + 引擎，操作是换声音 / 停止朗读。
  /// 「工具」卡里的「有声书工作室」按钮（录音有声书与 TTS 朗读两种来源卡共用）。
  /// 先关面板再开工作室（与同排其它资源操作同一约定）；没有回调时不渲染。按钮自带
  /// 文字标签，读屏按标签朗读；外观随设计系统分派（[FushiFilledButton]）。
  Widget? _buildStudioButton(void Function(VoidCallback action) closeThen) {
    final VoidCallback? open = widget.onOpenAudiobookStudio;
    if (open == null) return null;
    return Semantics(
      identifier: 'fushi.reader.audiobook.studio',
      child: FushiFilledButton.tonalIcon(
        key: const ValueKey<String>('fushi_audiobook_panel_studio'),
        size: FushiButtonSize.xs,
        onPressed: () => closeThen(open),
        icon: const FushiIcon(FushiIcons.voice, size: 18),
        label: Text(t.audiobook_studio_title),
      ),
    );
  }

  Widget _buildTtsSourceCard(ThemeData theme, TtsReadAlong tts) {
    void closeThen(VoidCallback action) {
      Navigator.of(context).pop();
      action();
    }

    final Color fg = ReaderPanelCard.foregroundFor(
      context,
      ReaderPanelCardTone.neutral,
    );
    final String name = ttsVoiceDisplayName(tts.preset);
    return ReaderPanelCard(
      key: const ValueKey<String>('fushi_audiobook_tts_source_card'),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              const ReaderPanelIconBadge(icon: FushiIcons.voice),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      t.audiobook_tts_source_title(name: name),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: fg,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      tts.isWaitingForCurrent
                          ? t.audiobook_tts_waiting
                          : ttsProviderLabel(tts.preset.providerId),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: fg.withValues(alpha: 0.7),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              if (widget.onOpenTtsVoices != null)
                FushiFilledButton.tonalIcon(
                  key: const ValueKey<String>(
                    'fushi_audiobook_panel_tts_voices',
                  ),
                  size: FushiButtonSize.xs,
                  onPressed: () => closeThen(widget.onOpenTtsVoices!),
                  icon: const FushiIcon(FushiIcons.voice, size: 18),
                  label: Text(t.audiobook_tts_voice_settings),
                ),
              if (widget.onStopTts != null)
                FushiFilledButton.tonalIcon(
                  key: const ValueKey<String>('fushi_audiobook_panel_tts_stop'),
                  size: FushiButtonSize.xs,
                  onPressed: () => closeThen(widget.onStopTts!),
                  icon: const FushiIcon(FushiIcons.stop, size: 18),
                  label: Text(t.audiobook_tts_stop),
                ),
              ?_buildStudioButton(closeThen),
            ],
          ),
        ],
      ),
    );
  }

  /// 「收听概览」卡：已听百分比 / 按当前倍速的剩余时长 / 本章剩余，并排的大号
  /// 数字（窄于 360 时两列换行）。全部由控制器的全书位置、总时长、倍速与各章
  /// 起点推出来，不新增数据。
  Widget _buildOverviewCard(
    ThemeData theme,
    AudiobookPlayerController ctrl, {
    required int? chapterEndMs,
  }) {
    final int durMs = ctrl.totalDuration.inMilliseconds;
    final double speed = ctrl.selectedSpeed > 0 ? ctrl.selectedSpeed : 1.0;
    double leftMs(int endMs) => endMs > _positionMs
        ? ((endMs - _positionMs) / speed).roundToDouble()
        : 0;
    final List<Widget> bookStats = <Widget>[
      _OverviewStat(
        key: const ValueKey<String>('fushi_audiobook_overview_listened'),
        icon: FushiIcons.history,
        changes: _clock,
        target: () => durMs > 0
            ? (_positionMs / durMs * 100).clamp(0, 100).toDouble()
            : 0,
        format: (double v) => durMs > 0 ? '${v.toStringAsFixed(1)}%' : '—',
        label: t.reader_audiobook_overview_listened,
      ),
      _OverviewStat(
        key: const ValueKey<String>('fushi_audiobook_overview_left'),
        icon: FushiIcons.timer,
        changes: _clock,
        target: () => leftMs(durMs),
        format: _formatMsValue,
        label:
            '${t.reader_audiobook_overview_left} · '
            '${AudiobookSpeedSlider.format(speed)}',
      ),
    ];
    return ReaderPanelCard(
      key: const ValueKey<String>('fushi_audiobook_overview_card'),
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
      // 只在跨过章末（含往回 seek）时增减一格。走时只让各格里的数字补间。
      child: FushiRowSelector<bool>(
        changes: _clock,
        select: () => chapterEndMs != null && chapterEndMs > _positionMs,
        builder: (BuildContext context, bool showChapter) {
          final List<Widget> stats = <Widget>[
            ...bookStats,
            if (showChapter && chapterEndMs != null)
              _OverviewStat(
                key: const ValueKey<String>(
                  'fushi_audiobook_overview_chapter_left',
                ),
                icon: FushiIcons.bulletList,
                changes: _clock,
                target: () => leftMs(chapterEndMs),
                format: _formatMsValue,
                label: t.reader_audiobook_overview_chapter_left,
              ),
          ];
          return LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              if (constraints.maxWidth >= 360) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    for (final Widget w in stats) Expanded(child: w),
                  ],
                );
              }
              final double cell = (constraints.maxWidth - 8) / 2;
              return Wrap(
                spacing: 8,
                runSpacing: 14,
                children: <Widget>[
                  for (final Widget w in stats) SizedBox(width: cell, child: w),
                ],
              );
            },
          );
        },
      ),
    );
  }

  /// 「章节」页：目录 + 该章首句在全书音频时间轴上的起点；当前章高亮。点击先跳
  /// 阅读器到该章，再把音频定位到该章首句（无 cue 的章只跳文字）。
  ///
  /// [header] 非空 = 整块面板单滚动模式：它作为列表最顶上的 sliver 与章节同滚。
  Widget _buildChaptersTab(
    ThemeData theme,
    AudiobookPlayerController? ctrl, {
    Widget? header,
  }) {
    final int currentEntry =
        resolveCurrentTocEntry(
          widget.toc,
          widget.currentSection,
          widget.currentCharOffset,
        ) ??
        -1;
    final int totalMs = ctrl?.totalDuration.inMilliseconds ?? 0;
    final List<int?> starts = _starts;
    int? durationFor(int i) {
      final int? start = starts[i];
      if (start == null) return null;
      for (int j = i + 1; j < starts.length; j++) {
        final int? next = starts[j];
        if (next != null && next > start) return next - start;
      }
      return totalMs > start ? totalMs - start : null;
    }

    // 当前章的音频终点（下一章起点 / 全书末）：概览卡的「本章剩余」。
    final int? currentStart = currentEntry >= 0 && currentEntry < starts.length
        ? starts[currentEntry]
        : null;
    final int? currentDur = currentStart == null
        ? null
        : durationFor(currentEntry);
    final int? chapterEndMs = currentStart == null || currentDur == null
        ? null
        : currentStart + currentDur;
    // 章节列表之前是「收听概览」与「音频来源」两张卡（句子列表砍掉后面板显空，
    // 2026-10-06 用户）。它们和章节在同一条滚动里，钉住的只有「正在播放」卡。
    final List<Widget> lead = <Widget>[
      if (ctrl != null) ...<Widget>[
        ReaderPanelSectionLabel(
          t.reader_audiobook_section_overview,
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
        ),
        _buildOverviewCard(theme, ctrl, chapterEndMs: chapterEndMs),
      ],
      if (ctrl != null ||
          widget.onPickAlignment != null ||
          widget.onTranscribe != null ||
          widget.onAudioImport != null ||
          widget.onOpenAudiobookStudio != null) ...<Widget>[
        ReaderPanelSectionLabel(t.reader_audiobook_section_tools),
        _buildSourceCard(theme, ctrl),
      ],
    ];
    final int leadCount = lead.length + (widget.toc.isEmpty ? 0 : 1);
    return _AudiobookChapterList(
      currentEntry: currentEntry,
      leadCount: leadCount,
      itemCount: leadCount + widget.toc.length,
      builder:
          (
            BuildContext context,
            ScrollController scroll,
            GlobalKey currentRowKey,
            VoidCallback revealCurrent,
          ) {
            final NullableIndexedWidgetBuilder itemBuilder =
                fushiStaggeredItemBuilder((BuildContext context, int index) {
                  if (index < lead.length) return lead[index];
                  if (index < leadCount) {
                    return ReaderPanelSectionLabel(
                      t.reader_audiobook_tab_chapters,
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            '${widget.toc.length}',
                            style: theme.textTheme.labelMedium,
                          ),
                          FushiIconButtonControl(
                            key: const ValueKey<String>(
                              'fushi_audiobook_reveal_current_chapter',
                            ),
                            tooltip: t.reader_audiobook_current_chapter,
                            constraints: const BoxConstraints(
                              minWidth: 48,
                              minHeight: 48,
                            ),
                            onPressed: currentEntry < 0 ? null : revealCurrent,
                            icon: const FushiIcon(FushiIcons.myLocation),
                          ),
                        ],
                      ),
                    );
                  }
                  final int i = index - leadCount;
                  final TtuTocEntry entry = widget.toc[i];
                  final int? startMs = starts[i];
                  final int? dms = durationFor(i);
                  final String? subtitle = <String>[
                    if (i == currentEntry) t.reader_audiobook_current_chapter,
                    if (dms != null)
                      _formatDuration(Duration(milliseconds: dms)),
                  ].join(' · ').let((String s) => s.isEmpty ? null : s);
                  return ReaderPanelListItem(
                    key: i == currentEntry ? currentRowKey : null,
                    title: entry.label,
                    subtitle: subtitle,
                    current: i == currentEntry,
                    trailing: Text(
                      startMs == null
                          ? '—'
                          : _formatDuration(Duration(milliseconds: startMs)),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                    onTap: () async {
                      Navigator.of(context).pop();
                      final AudioCue? first = ctrl == null
                          ? null
                          : _entryStartCue(ctrl, i);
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
                });
            final int count = leadCount + widget.toc.length;
            const Key listKey = ValueKey<String>('fushi_audiobook_chapters');
            if (header == null) {
              return ListView.builder(
                key: listKey,
                controller: scroll,
                itemCount: count,
                itemBuilder: itemBuilder,
              );
            }
            return CustomScrollView(
              key: listKey,
              controller: scroll,
              slivers: <Widget>[
                SliverToBoxAdapter(child: header),
                SliverList.builder(itemCount: count, itemBuilder: itemBuilder),
              ],
            );
          },
    );
  }
}

/// 章节页的列表：自己持有滚动控制器与当前章行的 GlobalKey，按需（定位按钮，
/// 或播放跨章且旧当前章正在视野里时）把当前章滚进视野（偏上 1/3）。每个挂载实例独立，页签切换动画里新旧两份同时存活也不会
/// 共享 GlobalKey / ScrollController（HBK045）。
class _AudiobookChapterList extends StatefulWidget {
  const _AudiobookChapterList({
    required this.currentEntry,
    required this.leadCount,
    required this.itemCount,
    required this.builder,
  });

  /// 当前章在目录里的下标（-1 = 无）。
  final int currentEntry;

  /// 目录行之前的非目录项个数（概览卡等）。
  final int leadCount;

  /// 列表总项数（lead + 目录）。
  final int itemCount;

  final Widget Function(
    BuildContext context,
    ScrollController scroll,
    GlobalKey currentRowKey,
    VoidCallback revealCurrent,
  )
  builder;

  @override
  State<_AudiobookChapterList> createState() => _AudiobookChapterListState();
}

class _AudiobookChapterListState extends State<_AudiobookChapterList>
    with StateResourceScope<_AudiobookChapterList> {
  /// 目标行没被懒构建时最多迭代估算几轮；每轮一帧，收敛不了就放手（不无界重试）。
  static const int _maxRevealAttempts = 12;

  final ScrollController _scroll = ScrollController();
  final GlobalKey _currentRowKey = GlobalKey();

  /// 正在定位的章；定位进行中 ticker 重建不重复调度。
  int _revealingEntry = -1;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _AudiobookChapterList oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 播放跨章：只有旧的当前章此刻在视野里（用户正看着章节列表）才跟到新章；
    // 用户停在顶部概览 / 资源区时不把内容拉走。打开面板时不定位（停在顶部）。
    if (widget.currentEntry != oldWidget.currentEntry &&
        widget.currentEntry >= 0 &&
        oldWidget.currentEntry >= 0 &&
        _currentRowVisible()) {
      _scheduleReveal();
    }
  }

  /// 当前章行（[_currentRowKey] 仍指向重建前的那一行）是否与视口有交集。
  bool _currentRowVisible() {
    if (!_scroll.hasClients) return false;
    final RenderObject? row = _currentRowKey.currentContext?.findRenderObject();
    if (row is! RenderBox || !row.attached || !row.hasSize) return false;
    final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
      row,
    );
    if (viewport == null) return false;
    final ScrollPosition pos = _scroll.position;
    final double top = viewport.getOffsetToReveal(row, 0).offset - pos.pixels;
    return top < pos.viewportDimension && top + row.size.height > 0;
  }

  void _scheduleReveal() {
    final int entry = widget.currentEntry;
    if (entry < 0 || entry == _revealingEntry) {
      return;
    }
    _revealingEntry = entry;
    _revealStep(entry, 0);
  }

  void _revealStep(int entry, int attempt) {
    schedulePostFrame((_) {
      if (!mounted) return;
      if (entry != widget.currentEntry) {
        // 当前章在定位途中变了：放弃这一轮，交给新章的定位。
        if (_revealingEntry == entry) _revealingEntry = -1;
        _scheduleReveal();
        return;
      }
      final BuildContext? row = _currentRowKey.currentContext;
      if (row != null) {
        _revealingEntry = -1;
        unawaited(
          _scroll.position.ensureVisible(
            row.findRenderObject()!,
            alignment: 0.3,
            duration: fushiMotionDuration(context, FushiMotion.medium),
            curve: FushiMotion.standard,
          ),
        );
        return;
      }
      if (attempt >= _maxRevealAttempts || !_scroll.hasClients) {
        _revealingEntry = -1;
        return;
      }
      final ScrollPosition pos = _scroll.position;
      final int index = widget.leadCount + entry;
      // 首轮还没有实测行高：按最小行高估（最贴近 lead 卡之后的真实布局下界）。
      // 之后用列表自己的平均项高（maxScrollExtent 是 SliverList 按已布局子项的
      // 平均高度外推的，跳过去后真实行参与平均，逐轮收敛）。
      final int itemCount = widget.itemCount;
      final double average = itemCount <= 0
          ? 0
          : (pos.maxScrollExtent + pos.viewportDimension) / itemCount;
      final double estimate = attempt == 0
          ? widget.leadCount * 120.0 + entry * readerPanelRowMinHeight(context)
          : index * average - pos.viewportDimension * 0.3;
      final double target = estimate.clamp(
        pos.minScrollExtent,
        pos.maxScrollExtent,
      );
      if (attempt > 0 && (target - pos.pixels).abs() < 1) {
        // 估算原地不动却仍看不到目标：再跳也一样，放手。
        _revealingEntry = -1;
        return;
      }
      _scroll.jumpTo(target);
      _revealStep(entry, attempt + 1);
    });
    // post-frame callbacks do not request a frame (notably with reduced motion).
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    return widget.builder(context, _scroll, _currentRowKey, _scheduleReveal);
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

/// 概览卡里的一格：小图标 + 大号等宽数字（放不下时缩小）+ 说明文字。
class _OverviewStat extends StatelessWidget {
  const _OverviewStat({
    super.key,
    required this.icon,
    required this.changes,
    required this.target,
    required this.format,
    required this.label,
  });

  final IconData icon;

  /// 数值目标；首次出现从 0 计数到它（count-up），之后变化从当前值补间过去。
  final double Function() target;
  final Listenable changes;
  final String Function(double) format;
  final String label;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color fg = ReaderPanelCard.foregroundFor(
      context,
      ReaderPanelCardTone.neutral,
    );
    final Color accent = ReaderPanelSkin.of(context).quietAccent;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          FushiIcon(icon, size: 18, color: accent),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: FushiRowSelector<double>(
              changes: changes,
              select: target,
              builder: (BuildContext context, double value) =>
                  TweenAnimationBuilder<double>(
                    tween: Tween<double>(begin: 0, end: value),
                    duration: fushiMotionDuration(
                      context,
                      FushiMotion.long * 2,
                    ),
                    curve: FushiMotion.standard,
                    builder: (BuildContext context, double v, Widget? _) =>
                        Text(
                          format(v),
                          maxLines: 1,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            color: fg,
                            fontWeight: FontWeight.w700,
                            height: 1.2,
                            fontFeatures: const <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                  ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(
              color: fg.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }
}

/// 数字变化时新值自下滚入、旧值向上滚出（剩余时间的「滚动数字」）。减弱动态 /
/// 墨水屏下时长归零，直接换字。
class _RollingText extends StatelessWidget {
  const _RollingText({super.key, required this.text, this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: AnimatedSwitcher(
        duration: fushiMotionDuration(context, FushiMotion.short),
        switchInCurve: FushiMotion.enter,
        switchOutCurve: FushiMotion.exit,
        layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
          alignment: AlignmentDirectional.centerEnd,
          children: <Widget>[...previous, if (current != null) current],
        ),
        transitionBuilder: (Widget child, Animation<double> a) {
          final bool incoming = child.key == ValueKey<String>(text);
          return FadeTransition(
            opacity: a,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: Offset(0, incoming ? 0.6 : -0.6),
                end: Offset.zero,
              ).animate(a),
              child: child,
            ),
          );
        },
        child: Text(text, key: ValueKey<String>(text), style: style),
      ),
    );
  }
}

extension _Let<T> on T {
  R let<R>(R Function(T) f) => f(this);
}

/// 倍速预设（chip 组）。
const List<double> kReaderAudiobookSpeedPresets = <double>[
  0.75,
  1.0,
  1.25,
  1.5,
  2.0,
];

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

  /// 开 [minutes] 分钟定时；null = 关闭。
  void start(int? minutes) {
    _cancel();
    if (minutes != null && minutes > 0) {
      final Duration d = Duration(minutes: minutes);
      _endsAt = now().add(d);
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

/// 睡眠定时 chip：点开选 关闭 / 15 / 30 / 45 / 60 分钟；开着时显示剩余分钟。
class _SleepTimerChip extends StatelessWidget {
  const _SleepTimerChip({required this.controller});

  final AudiobookPlayerController controller;

  static const List<int> _options = <int>[15, 30, 45, 60];

  @override
  Widget build(BuildContext context) {
    final AudiobookSleepTimer timer = AudiobookSleepTimer.of(controller);
    Future<void> open(BuildContext anchor) async {
      final int? choice = await showFushiMenu<int>(
        context: anchor,
        positionBuilder: fushiMenuAnchorPosition(anchor),
        items: <PopupMenuEntry<int>>[
          PopupMenuItem<int>(
            value: 0,
            child: Text(t.reader_audiobook_sleep_off),
          ),
          for (final int m in _options)
            PopupMenuItem<int>(
              value: m,
              child: Text(t.stat_format_minutes(n: m)),
            ),
        ],
      );
      if (choice == null) return;
      timer.start(choice == 0 ? null : choice);
    }

    // 剩余分钟由定时器自己通知（开 / 关 / 跨分钟 / 到点）：面板只在它显示的值变了时才重建，
    // 不能靠面板的秒级时钟刷新（BUG-6400）。
    return ListenableBuilder(
      listenable: timer,
      builder: (BuildContext anchor, Widget? _) {
        final int? remaining = timer.remainingMinutes;
        return FushiMenuPressHold(
          onOpen: () => unawaited(open(anchor)),
          child: FushiChoiceChip(
            key: const ValueKey<String>('fushi_audiobook_sleep_timer'),
            avatar: const FushiIcon(Icons.bedtime_outlined, size: 18),
            label: Text(
              remaining == null
                  ? t.reader_audiobook_sleep_timer
                  : t.reader_audiobook_sleep_remaining(n: remaining),
            ),
            selected: remaining != null,
            showCheckmark: false,
            onSelected: (_) => unawaited(open(anchor)),
          ),
        );
      },
    );
  }
}
