/// 互联远端视频的「生成日语字幕」面板：管线在放视频的 host 上跑
/// （[RemoteVideoSubtitleService]），本面板只选分段方式 / AI 校对、显示 host 的阶段
/// 进度与报错、取消与继续。识别模型、MOSS、AI 提供商都是 host 自己的，所以没有本机
/// 面板里的模型下载与费用预估。host 在 capability 里列出多种语言（`languages`）时多一项
/// 语言选择；老 host 只出日语，不显示。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_ai_reference_row.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart'
    show VideoSubtitleEpisodeResult, VideoSubtitleEpisodeStatus;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_host_job_runner.dart'
    show kVideoSubtitleJobKind;

import 'package:fushi/src/media/video/subtitle/remote_video_subtitle_service.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_generate_sheet.dart'
    show
        VideoSubtitleGeneratePrefs,
        VideoSubtitleInAppTranscribe,
        confirmVideoSubtitleAiFrames,
        resolveVideoSubtitleAiFrames,
        videoSubtitleEpisodeStatusLabel,
        videoSubtitleLanguageLabel,
        videoSubtitleStageLabel;
import 'package:fushi/src/sync/interconnect_job_client.dart' show HostJobTarget;
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 远端一集的最终去向文案（host summary 的状态名；认不出就原样显示）。null = 还没结束。
String? remoteVideoSubtitleEpisodeResultLabel(
  RemoteVideoSubtitleEpisodeProgress e, {
  VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
}) {
  final String? status = e.status;
  if (!e.done || status == null) return null;
  final VideoSubtitleEpisodeStatus? known = VideoSubtitleEpisodeStatus.values
      .where((VideoSubtitleEpisodeStatus s) => s.name == status)
      .firstOrNull;
  if (known == null) {
    return e.reason == null ? status : '$status (${e.reason})';
  }
  return videoSubtitleEpisodeStatusLabel(
    VideoSubtitleEpisodeResult(
      videoPath: e.episode.title,
      status: known,
      outputPath: e.subtitle?.path,
    ),
    language: language,
  );
}

/// 打开远端面板。[onJobStarted]：任务一起就回调（视频页据此在结束时加载字幕）。
Future<void> showRemoteVideoSubtitleSheet({
  required BuildContext context,
  required RemoteVideoSubtitleService service,
  required RemoteVideoSubtitleTarget target,
  required VideoSubtitleGeneratePrefs prefs,
  void Function(RemoteVideoSubtitleJob job)? onJobStarted,
  VideoSubtitleInAppTranscribe? onTranscribeInApp,
}) {
  Widget build(BuildContext ctx) => RemoteVideoSubtitleSheet(
    service: service,
    target: target,
    prefs: prefs,
    onJobStarted: onJobStarted,
    onTranscribeInApp: onTranscribeInApp,
  );
  if (isDesktopPlatform) {
    return showAppDialog<void>(
      context: context,
      builder: (BuildContext ctx) => FushiDialogFrame(
        maxWidth: 560,
        maxHeightFactor: 0.85,
        scrollable: false,
        child: build(ctx),
      ),
    );
  }
  return adaptiveModalSheet<void>(
    context: context,
    showDragHandle: true,
    // 与桌面分支（showAppDialog）一致开在 root navigator 上：字幕工作台是 root 上的
    // 整页，面板从它下面的视频页起，不在 root 上会被整页挡住。
    useRootNavigator: true,
    builder: build,
  );
}

class RemoteVideoSubtitleSheet extends StatefulWidget {
  const RemoteVideoSubtitleSheet({
    super.key,
    required this.service,
    required this.target,
    required this.prefs,
    this.onJobStarted,
    this.onTranscribeInApp,
    this.embedded = false,
  });

  /// 嵌在字幕工作台的工具栏里：不套弹层外框、没有标题和「关闭」按钮，滚动交给外层
  /// （与 `VideoSubtitleGenerateSheet.embedded` 同一约定）。
  final bool embedded;

  final RemoteVideoSubtitleService service;
  final RemoteVideoSubtitleTarget target;
  final VideoSubtitleGeneratePrefs prefs;
  final void Function(RemoteVideoSubtitleJob job)? onJobStarted;

  /// 非 null 时多一项「保存字幕文件」开关：关掉后「开始」不在 host 上跑管线，改由视频页
  /// 在本机转录 host 裁回的整集音轨（见 [VideoSubtitleInAppTranscribe]）。
  final VideoSubtitleInAppTranscribe? onTranscribeInApp;

  @override
  State<RemoteVideoSubtitleSheet> createState() =>
      _RemoteVideoSubtitleSheetState();
}

class _RemoteVideoSubtitleSheetState extends State<RemoteVideoSubtitleSheet>
    with StateResourceScope<RemoteVideoSubtitleSheet> {
  late bool _proofread = widget.prefs.proofread;
  late bool _frames = widget.prefs.frames;
  late bool _otherSubtitles = widget.prefs.otherSubtitles;
  late bool _useGlossary = widget.prefs.useGlossary;
  late VideoSubtitleSegmenterMode _segmenter = widget.prefs.segmenter;

  /// 在 host 上跑管线、字幕写在 host 的视频旁；false = 本机转录。没有
  /// [RemoteVideoSubtitleSheet.onTranscribeInApp] 时恒为 true，接回已有任务时也强制 true。
  late bool _saveBeside =
      widget.onTranscribeInApp == null || widget.prefs.saveBesideVideo;
  bool _probing = true;
  HostJobTarget? _host;
  RemoteVideoSubtitleJob? _job;
  String? _startError;

  /// 要生成的语言。接回已有任务时取它的语言；否则按目标手里的证据猜
  /// （[RemoteVideoSubtitleTarget.languageGuess]，与本机面板同一套排序），host 探测回来
  /// 不认猜到的语言、用户又没动过时退回日语（[_probe]）。
  VideoSubtitleLanguage _language = VideoSubtitleLanguage.japanese;
  bool _languageTouched = false;

  /// 语言初值从哪一档来（提示「为什么选了它」）；用户自己选过 / 接回已有任务后为 null。
  VideoSubtitleLanguageSource? _languageSource;

  /// 按当前语言的目标：整季的「已有字幕跳过」随语言重算。
  RemoteVideoSubtitleTarget get _target => widget.target.forLanguage(_language);

  @override
  void initState() {
    super.initState();
    final RemoteVideoSubtitleJob? latest = widget.service.latestJobFor(
      widget.target,
    );
    if (latest != null) {
      _language = latest.options.language;
      _languageTouched = true;
      _attach(latest);
      _saveBeside = true;
    } else {
      final VideoSubtitleLanguageGuess guess = widget.target.languageGuess;
      _language = guess.language;
      _languageSource = guess.source;
    }
    unawaited(_probe());
  }

  void _attach(RemoteVideoSubtitleJob? job) {
    _job = job;
    if (job != null) {
      listenTo(job, _onJob, slot: #job);
    } else {
      onTeardown(() {}, slot: #job);
    }
  }

  /// host 声明认的语言（capability 的 `languages`）；空 = 老 host，只出日语。
  List<VideoSubtitleLanguage> get _hostLanguages {
    final HostJobTarget? host = _host;
    return host == null
        ? const <VideoSubtitleLanguage>[]
        : hostVideoSubtitleLanguages(host);
  }

  /// 换语言：跟着换成这个语言上最近一次任务（没有就清掉任务卡）。
  void _setLanguage(VideoSubtitleLanguage language) {
    if (_running || language == _language) return;
    setState(() {
      _language = language;
      _languageTouched = true;
      _languageSource = null;
      _startError = null;
      _attach(widget.service.latestJobFor(widget.target, language: language));
    });
  }

  /// 选的语言 host 跑不了（接回的任务是别的语言、host 后来换成老版本）。
  bool get _languageBlocked {
    final HostJobTarget? host = _host;
    return host != null &&
        _hostSupportsKind &&
        !hostAcceptsVideoSubtitleLanguage(host, _language);
  }

  void _onJob() {
    if (mounted) setState(() {});
  }

  Future<void> _probe() async {
    HostJobTarget? host;
    try {
      host = await widget.service.probe();
    } catch (error, stack) {
      // 探测失败按「没有可用的电脑」显示，真实原因进日志。
      ErrorLogService.instance.log('video.subtitleRemoteProbe', error, stack);
      host = null;
    }
    if (!mounted) return;
    setState(() {
      _host = host;
      _probing = false;
      // 猜到的语言 host 跑不了（老 host 只认日语）：用户没动过就退回日语，不把一条
      // 「host 太旧」的拦截挂在用户根本没选过的语言上。接回的任务语言不动（如实拦）。
      if (host != null &&
          !_languageTouched &&
          !hostAcceptsVideoSubtitleLanguage(host, _language)) {
        _language = VideoSubtitleLanguage.japanese;
        _languageSource = null;
      }
    });
  }

  String? _languageSourceHint() => switch (_languageSource) {
    null || VideoSubtitleLanguageSource.contentLanguage => null,
    VideoSubtitleLanguageSource.audioTrack => t.video_subtitle_ai_language_hint,
    VideoSubtitleLanguageSource.metadata =>
      t.video_subtitle_ai_language_from_metadata,
    VideoSubtitleLanguageSource.fallback =>
      t.video_subtitle_ai_language_from_default,
  };

  bool get _hostSupportsKind => _host?.supports(kVideoSubtitleJobKind) ?? false;

  /// 目标里有 host 播放列表第 2 集起的集，而 host 没声明 `acceptsEpisode`（老 host
  /// 会静默跑第 1 集）。
  bool get _episodeBlocked {
    final HostJobTarget? host = _host;
    return host != null &&
        _target.needsEpisodeSupport &&
        !hostAcceptsVideoSubtitleEpisode(host);
  }

  /// 目标里有要 host 按（盘, title）定位的原盘 title，而 host 没声明认它的那种形态
  /// （`acceptsDiscTitle` / 蓝光角度 / DVD title / DVD 角度，见
  /// [RemoteVideoSubtitleTarget.discTitlesSupportedBy]）：与服务发任务前同一判据。
  bool get _discTitleBlocked {
    final HostJobTarget? host = _host;
    return host != null && !_target.discTitlesSupportedBy(host);
  }

  /// 目标要 host 识别播放器当前音轨，而 host 没声明 `acceptsAudioTrack`：任务照发（不带
  /// 音轨），host 按识别语言挑——降级而非错结果，只如实提示一句。
  bool get _audioTrackDowngraded {
    final HostJobTarget? host = _host;
    return host != null &&
        _hostSupportsKind &&
        _target.wantsAudioTrack &&
        !hostAcceptsVideoSubtitleAudioTrack(host);
  }

  bool get _supported =>
      _hostSupportsKind &&
      !_episodeBlocked &&
      !_discTitleBlocked &&
      !_languageBlocked;

  /// host 的校对提供商能不能收图（capability 的 `framesAvailable`）；null = 老 host
  /// 不认画面参考，面板不显示这个开关、也不带参数。
  bool? get _hostFramesAvailable {
    final Object? entry = _host?.capability[kVideoSubtitleJobKind];
    final Object? value = entry is Map ? entry['framesAvailable'] : null;
    return value is bool ? value : null;
  }

  /// host 认不认另外两样参考的开关（capability 的 `acceptsReferenceToggles`）；老 host
  /// 恒用它们，不给开关。
  bool get _hostAcceptsReferenceToggles {
    final Object? entry = _host?.capability[kVideoSubtitleJobKind];
    return entry is Map && entry['acceptsReferenceToggles'] == true;
  }

  bool get _running => _job?.isRunning ?? false;

  Future<void> _setProofread(bool on) async {
    if (on && !widget.prefs.consented) {
      final bool ok = await showFushiConfirmDialog(
        context: context,
        title: t.video_subtitle_ai_consent_title,
        message: t.video_subtitle_ai_consent_body,
        confirmLabel: t.video_subtitle_ai_consent_confirm,
        cancelLabel: t.cancel,
        icon: FushiIcons.ai,
      );
      if (!ok || !mounted) return;
      await widget.prefs.setConsented(true);
      // 说明里写明了画面：画面的知情一并记下。
      await widget.prefs.setFramesConsented(true);
    }
    setState(() => _proofread = on);
    await widget.prefs.setProofread(on);
  }

  /// 「参考画面」开关（与本机面板共用同一偏好与知情）。
  Future<void> _setFrames(bool on) async {
    if (on && !await confirmVideoSubtitleAiFrames(context, widget.prefs)) {
      return;
    }
    if (!mounted) return;
    setState(() => _frames = on);
    await widget.prefs.setFrames(on);
  }

  Future<void> _setOtherSubtitles(bool on) async {
    setState(() => _otherSubtitles = on);
    await widget.prefs.setOtherSubtitles(on);
  }

  Future<void> _setUseGlossary(bool on) async {
    setState(() => _useGlossary = on);
    await widget.prefs.setUseGlossary(on);
  }

  Future<void> _setSaveBeside(bool on) async {
    setState(() {
      _saveBeside = on;
      _startError = null;
    });
    await widget.prefs.setSaveBesideVideo(on);
  }

  /// 本机转录：关面板，交给视频页（面板总在自己的路由里，maybePop 掉的就是它）。
  Future<void> _transcribeInApp() async {
    final VideoSubtitleInAppTranscribe? transcribe = widget.onTranscribeInApp;
    if (transcribe == null) return;
    final bool proofread = _proofread;
    // 嵌入形态没有自己的路由可关（pop 掉的会是整个工作台）。
    if (!widget.embedded) await Navigator.of(context).maybePop();
    transcribe(proofread: proofread);
  }

  Future<void> _setSegmenter(VideoSubtitleSegmenterMode mode) async {
    setState(() => _segmenter = mode);
    await widget.prefs.setSegmenter(mode);
  }

  Future<void> _start() async {
    setState(() => _startError = null);
    // host 能收图才谈得上带画面；用户点了「不发画面」时开关跟着关掉。
    final bool frames = await resolveVideoSubtitleAiFrames(
      context,
      widget.prefs,
      wanted: _proofread && _frames && (_hostFramesAvailable ?? false),
    );
    if (!mounted) return;
    if (_frames && !widget.prefs.frames) setState(() => _frames = false);
    try {
      final RemoteVideoSubtitleJob job = widget.service.start(
        _target,
        RemoteVideoSubtitleOptions(
          proofread: _proofread,
          segmenter: _segmenter,
          mossBackend: widget.prefs.mossBackend,
          frames: frames,
          otherSubtitles: !_hostAcceptsReferenceToggles || _otherSubtitles,
          useGlossary: !_hostAcceptsReferenceToggles || _useGlossary,
          language: _language,
        ),
      );
      setState(() => _attach(job));
      widget.onJobStarted?.call(job);
    } on StateError {
      setState(
        () => _startError = t.video_subtitle_ai_busy(
          title: widget.service.activeJob?.target.title ?? '',
        ),
      );
    }
  }

  Widget _hint(String text, {Key? key, bool error = false}) => Text(
    text,
    key: key,
    style: FushiDesignTokens.of(context).type.metadata.copyWith(
      color: error ? Theme.of(context).colorScheme.error : null,
    ),
  );

  Widget _referenceControl() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: <Widget>[
      if (!_proofread) _hint(t.video_subtitle_ai_reference_off_hint),
      if (_hostAcceptsReferenceToggles) ...<Widget>[
        VideoSubtitleAiReferenceRow(
          switchKey: const ValueKey<String>('remote-subtitle-other-subtitles'),
          icon: FushiIcons.language,
          label: t.video_subtitle_studio_show_secondary,
          hint: t.video_subtitle_ai_subtitles_hint,
          value: _otherSubtitles,
          onChanged: _running
              ? null
              : (bool v) => unawaited(_setOtherSubtitles(v)),
        ),
        VideoSubtitleAiReferenceRow(
          switchKey: const ValueKey<String>('remote-subtitle-glossary'),
          icon: FushiIcons.dictionary,
          label: t.video_subtitle_glossary_title,
          hint: t.video_subtitle_ai_glossary_hint,
          value: _useGlossary,
          onChanged: _running
              ? null
              : (bool v) => unawaited(_setUseGlossary(v)),
        ),
      ],
      if (_hostFramesAvailable != null)
        VideoSubtitleAiReferenceRow(
          switchKey: const ValueKey<String>('remote-subtitle-frames'),
          icon: FushiIcons.image,
          label: t.video_subtitle_ai_frames_label,
          hint: t.video_subtitle_ai_frames_hint,
          note: _frames && _hostFramesAvailable == false
              ? t.video_subtitle_ai_frames_unsupported
              : null,
          noteKey: const ValueKey<String>('remote-subtitle-frames-unsupported'),
          value: _frames,
          onChanged: _running ? null : (bool v) => unawaited(_setFrames(v)),
        ),
    ],
  );

  Widget _section(int index, int count, String label, Widget child) =>
      FushiStaggeredEntrance(
        index: index,
        child: FushiGroupedListItem(
          index: index,
          count: count,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(label, style: context.fushiType.titleSmallEmphasized),
                const SizedBox(height: 8),
                child,
              ],
            ),
          ),
        ),
      );

  Widget _hostLine() {
    if (_probing) return _hint(t.video_subtitle_ai_remote_probing);
    final HostJobTarget? host = _host;
    if (host == null) {
      return _hint(
        t.video_subtitle_ai_remote_unreachable,
        key: const ValueKey<String>('remote-subtitle-unreachable'),
        error: true,
      );
    }
    if (!_hostSupportsKind) {
      return _hint(
        t.video_subtitle_ai_remote_unsupported,
        key: const ValueKey<String>('remote-subtitle-unsupported'),
        error: true,
      );
    }
    if (_episodeBlocked) {
      return _hint(
        t.video_subtitle_ai_remote_episode_host_outdated,
        key: const ValueKey<String>('remote-subtitle-episode-unsupported'),
        error: true,
      );
    }
    if (_discTitleBlocked) {
      return _hint(
        t.video_subtitle_ai_remote_disc_title_host_outdated,
        key: const ValueKey<String>('remote-subtitle-disc-title-unsupported'),
        error: true,
      );
    }
    if (_languageBlocked) {
      return _hint(
        t.video_subtitle_ai_remote_language_host_outdated,
        key: const ValueKey<String>('remote-subtitle-language-unsupported'),
        error: true,
      );
    }
    return _hint(
      t.video_subtitle_ai_remote_host(host: host.label),
      key: const ValueKey<String>('remote-subtitle-host'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final RemoteVideoSubtitleTarget target = _target;
    // 能选语言（host 列了不止一种）时标题不写死「日语」。
    final bool languageChoice = _hostLanguages.length > 1;
    // 本机转录时 host 状态、分段方式都不相干（转录弹层自己选语言 / 引擎）。
    final List<(String, Widget)> parts = <(String, Widget)>[
      (
        t.video_subtitle_ai_target_label,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: <Widget>[
            Text(target.title, maxLines: 2, overflow: TextOverflow.ellipsis),
            if (target.wholeSeason)
              _hint(switch (_language) {
                VideoSubtitleLanguage.japanese =>
                  t.video_subtitle_ai_season_summary(
                    n: target.episodes.length + target.skippedExisting.length,
                    skipped: target.skippedExisting.length,
                  ),
                VideoSubtitleLanguage.mandarin =>
                  t.video_subtitle_ai_season_summary_zh(
                    n: target.episodes.length + target.skippedExisting.length,
                    skipped: target.skippedExisting.length,
                  ),
              }, key: const ValueKey<String>('remote-subtitle-season-summary')),
            if (_saveBeside) _hostLine(),
            if (_saveBeside && _audioTrackDowngraded)
              _hint(
                t.video_subtitle_ai_remote_audio_track_host_outdated,
                key: const ValueKey<String>(
                  'remote-subtitle-audio-track-downgraded',
                ),
              ),
          ],
        ),
      ),
      if (widget.onTranscribeInApp != null)
        (t.video_subtitle_save_label, _saveControl()),
      if (_saveBeside && languageChoice)
        (t.video_subtitle_ai_language_label, _languageControl()),
      if (_saveBeside)
        (
          t.video_subtitle_ai_segmenter_label,
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              FushiSegmentedButton<VideoSubtitleSegmenterMode>(
                key: const ValueKey<String>('remote-subtitle-segmenter'),
                segments: <ButtonSegment<VideoSubtitleSegmenterMode>>[
                  ButtonSegment<VideoSubtitleSegmenterMode>(
                    value: VideoSubtitleSegmenterMode.auto,
                    label: Text(t.video_subtitle_ai_segmenter_auto),
                  ),
                  ButtonSegment<VideoSubtitleSegmenterMode>(
                    value: VideoSubtitleSegmenterMode.moss,
                    label: Text(t.video_subtitle_ai_segmenter_moss),
                  ),
                  ButtonSegment<VideoSubtitleSegmenterMode>(
                    value: VideoSubtitleSegmenterMode.window,
                    label: Text(t.video_subtitle_ai_segmenter_window),
                  ),
                ],
                selected: <VideoSubtitleSegmenterMode>{_segmenter},
                showSelectedIcon: false,
                onSelectionChanged: _running
                    ? null
                    : (Set<VideoSubtitleSegmenterMode> s) =>
                          unawaited(_setSegmenter(s.first)),
              ),
              const SizedBox(height: 8),
              _hint(t.video_subtitle_ai_remote_segmenter_hint),
            ],
          ),
        ),
      (
        t.video_subtitle_ai_proofread_label,
        Row(
          children: <Widget>[
            Expanded(
              child: _hint(
                _saveBeside
                    ? t.video_subtitle_ai_remote_proofread_hint
                    : t.video_subtitle_transcribe_proofread_hint,
              ),
            ),
            SizedBox(width: tokens.spacing.gap),
            KeyedSubtree(
              key: const ValueKey<String>('remote-subtitle-proofread'),
              child: adaptiveSwitch(
                context: context,
                value: _proofread,
                onChanged: _running
                    ? null
                    : (bool v) => unawaited(_setProofread(v)),
              ),
            ),
          ],
        ),
      ),
      // host 上的管线用它自己那份视频的字幕、专名表与画面。老 host 不认的开关不显示。
      if (_saveBeside &&
          (_hostAcceptsReferenceToggles || _hostFramesAvailable != null))
        (t.video_subtitle_ai_reference_label, _referenceControl()),
    ];
    final List<Widget> sections = <Widget>[
      for (int i = 0; i < parts.length; i++)
        _section(i, parts.length, parts[i].$1, parts[i].$2),
    ];
    final RemoteVideoSubtitleJob? job = _job;
    final Widget body = FushiEntranceScope(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ...sections,
          FushiAnimatedSize(
            duration: context.fushiMotion.spatialDefault.duration,
            curve: context.fushiMotion.spatialDefault.curve,
            alignment: Alignment.topCenter,
            child: job == null || !_saveBeside
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: EdgeInsets.only(top: tokens.spacing.rowVertical),
                    child: FushiStaggeredEntrance(
                      index: sections.length,
                      child: _jobCard(job),
                    ),
                  ),
          ),
          if (_startError != null)
            Padding(
              padding: EdgeInsets.only(top: tokens.spacing.gap),
              child: _hint(_startError!, error: true),
            ),
        ],
      ),
    );
    final Widget footer = Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: tokens.spacing.gap,
      runSpacing: tokens.spacing.gap,
      children: _footer(job),
    );
    if (widget.embedded) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          body,
          Padding(
            padding: EdgeInsets.only(top: tokens.spacing.rowVertical),
            child: footer,
          ),
        ],
      );
    }
    return FushiModalSheetFrame(
      // 合并入口（带本机转录）的单集面板与本机面板同名「生成字幕」。
      title: target.wholeSeason
          ? languageChoice
                ? t.video_subtitle_ai_generate_season_title
                : t.video_subtitle_ai_season_title
          : widget.onTranscribeInApp != null || languageChoice
          ? t.video_subtitle_ai_generate_title
          : t.video_subtitle_ai_title,
      leadingIcon: FushiIcons.subtitles,
      scrollable: true,
      bodyPadding: EdgeInsets.symmetric(horizontal: tokens.spacing.card),
      body: body,
      footer: footer,
    );
  }

  Widget _languageControl() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      KeyedSubtree(
        key: const ValueKey<String>('remote-subtitle-language'),
        child: adaptiveSegmentedButton<VideoSubtitleLanguage>(
          context: context,
          segments: <ButtonSegment<VideoSubtitleLanguage>>[
            for (final VideoSubtitleLanguage l in _hostLanguages)
              ButtonSegment<VideoSubtitleLanguage>(
                value: l,
                label: Text(
                  videoSubtitleLanguageLabel(l),
                  key: ValueKey<String>('remote-subtitle-language-${l.tag}'),
                ),
              ),
          ],
          selected: <VideoSubtitleLanguage>{_language},
          onSelectionChanged: (Set<VideoSubtitleLanguage> s) =>
              _setLanguage(s.first),
        ),
      ),
      FushiAnimatedSize(
        duration: context.fushiMotion.spatialDefault.duration,
        curve: context.fushiMotion.spatialDefault.curve,
        alignment: Alignment.topCenter,
        child: switch (_languageSourceHint()) {
          null => const SizedBox(width: double.infinity),
          final String hint => Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _hint(
              hint,
              key: const ValueKey<String>('remote-subtitle-language-source'),
            ),
          ),
        },
      ),
    ],
  );

  Widget _saveControl() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Row(
      children: <Widget>[
        Expanded(
          child: _hint(
            _saveBeside
                ? t.video_subtitle_save_remote_hint
                : t.video_subtitle_save_off_hint,
            key: ValueKey<String>(
              _saveBeside
                  ? 'remote-subtitle-save-beside-hint'
                  : 'remote-subtitle-save-off-hint',
            ),
          ),
        ),
        SizedBox(width: tokens.spacing.gap),
        KeyedSubtree(
          key: const ValueKey<String>('remote-subtitle-save-beside'),
          child: adaptiveSwitch(
            context: context,
            value: _saveBeside,
            onChanged: _running
                ? null
                : (bool v) => unawaited(_setSaveBeside(v)),
          ),
        ),
      ],
    );
  }

  String _statusLine(RemoteVideoSubtitleJob job) => switch (job.status) {
    RemoteVideoSubtitleJobStatus.probing => t.video_subtitle_ai_remote_probing,
    RemoteVideoSubtitleJobStatus.running =>
      job.cancelRequested
          ? t.video_subtitle_ai_status_cancelling
          : job.episodes[job.current].stage == null
          ? t.video_subtitle_ai_status_starting
          : videoSubtitleStageLabel(job.episodes[job.current].stage!),
    RemoteVideoSubtitleJobStatus.succeeded => t.video_subtitle_ai_status_done(
      n: job.episodes
          .where((RemoteVideoSubtitleEpisodeProgress e) => e.subtitle != null)
          .length,
    ),
    RemoteVideoSubtitleJobStatus.unsupported =>
      t.video_subtitle_ai_remote_unsupported,
    RemoteVideoSubtitleJobStatus.episodeUnsupported =>
      t.video_subtitle_ai_remote_episode_host_outdated,
    RemoteVideoSubtitleJobStatus.discTitleUnsupported =>
      t.video_subtitle_ai_remote_disc_title_host_outdated,
    RemoteVideoSubtitleJobStatus.languageUnsupported =>
      t.video_subtitle_ai_remote_language_host_outdated,
    RemoteVideoSubtitleJobStatus.unreachable =>
      t.video_subtitle_ai_remote_unreachable,
    RemoteVideoSubtitleJobStatus.failed =>
      t.video_subtitle_ai_remote_host_error(reason: job.error ?? ''),
    RemoteVideoSubtitleJobStatus.cancelled =>
      t.video_subtitle_ai_status_cancelled,
  };

  String _episodeState(
    RemoteVideoSubtitleEpisodeProgress e,
    int index,
    int current,
  ) {
    final String? result = remoteVideoSubtitleEpisodeResultLabel(
      e,
      language: _job?.options.language ?? _language,
    );
    if (result != null) return result;
    if (e.stage != null) return videoSubtitleStageLabel(e.stage!);
    return index < current ? '' : t.video_subtitle_ai_episode_pending;
  }

  Widget _jobCard(RemoteVideoSubtitleJob job) {
    final bool bad =
        job.status == RemoteVideoSubtitleJobStatus.failed ||
        job.status == RemoteVideoSubtitleJobStatus.unsupported ||
        job.status == RemoteVideoSubtitleJobStatus.episodeUnsupported ||
        job.status == RemoteVideoSubtitleJobStatus.discTitleUnsupported ||
        job.status == RemoteVideoSubtitleJobStatus.languageUnsupported ||
        job.status == RemoteVideoSubtitleJobStatus.unreachable;
    return FushiCard(
      key: const ValueKey<String>('remote-subtitle-job-card'),
      tone: bad
          ? FushiCardTone.error
          : job.isRunning
          ? FushiCardTone.secondary
          : FushiCardTone.primary,
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: <Widget>[
          Text(
            _statusLine(job),
            key: const ValueKey<String>('remote-subtitle-status'),
            style: context.fushiType.bodyMedium,
          ),
          if (job.isRunning) ...<Widget>[
            if (job.episodes[job.current].message != null)
              _hint(job.episodes[job.current].message!),
            FushiLinearProgressIndicator(
              value: job.status == RemoteVideoSubtitleJobStatus.running
                  ? job.episodes[job.current].progress
                  : null,
            ),
          ],
          if (_target.wholeSeason || !job.isRunning)
            for (int i = 0; i < job.episodes.length; i++)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Text(
                      job.episodes[i].episode.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.fushiType.bodySmall,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      _episodeState(job.episodes[i], i, job.current),
                      textAlign: TextAlign.end,
                      style: context.fushiType.bodySmall,
                    ),
                  ),
                ],
              ),
        ],
      ),
    );
  }

  List<Widget> _footer(RemoteVideoSubtitleJob? job) {
    final List<Widget> buttons = <Widget>[
      if (!widget.embedded)
        FushiTextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(_running ? t.video_subtitle_ai_hide : t.dialog_close),
        ),
    ];
    if (!_saveBeside) {
      // 本机转录不需要 host 支持 video_subtitle 任务，只要能裁回音轨（入口已判）。
      buttons.add(
        FushiPressScale(
          child: FushiFilledButton.icon(
            key: const ValueKey<String>('remote-subtitle-transcribe-start'),
            icon: const FushiIcon(FushiIcons.play, size: 18),
            label: Text(t.video_subtitle_ai_start),
            onPressed: _running ? null : () => unawaited(_transcribeInApp()),
          ),
        ),
      );
      return buttons;
    }
    if (job != null && job.isRunning) {
      buttons.add(
        FushiFilledButton.icon(
          key: const ValueKey<String>('remote-subtitle-cancel'),
          icon: const FushiIcon(FushiIcons.stop, size: 18),
          label: Text(t.cancel),
          onPressed: job.cancelRequested ? null : job.cancel,
        ),
      );
      return buttons;
    }
    if (job?.status == RemoteVideoSubtitleJobStatus.succeeded) return buttons;
    final bool resumable = job != null;
    buttons.add(
      FushiPressScale(
        child: FushiFilledButton.icon(
          key: ValueKey<String>(
            resumable ? 'remote-subtitle-resume' : 'remote-subtitle-start',
          ),
          icon: FushiIcon(
            resumable ? FushiIcons.refresh : FushiIcons.play,
            size: 18,
          ),
          label: Text(
            resumable ? t.video_subtitle_ai_resume : t.video_subtitle_ai_start,
          ),
          onPressed: _supported && !_running ? _start : null,
        ),
      ),
    );
    return buttons;
  }
}
