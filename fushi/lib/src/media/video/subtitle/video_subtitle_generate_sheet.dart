/// 「生成字幕」面板（视频页单集 / 合集页整季共用）：字幕语言（日语 / 普通话，按音轨
/// 语言猜初值）、识别模型与 MOSS 的就绪状态、
/// 分段方式、AI 校对开关（默认关，首次开启说明会发送什么）、当前提供商、费用预估、
/// 专名表入口、阶段进度、取消，以及 AI 失败 / 专名表校验失败后的「继续」。
///
/// 编排全部在 [AppVideoSubtitleService]：面板只渲染它的状态、把用户的选择交给它。
/// 关掉面板不会停任务（任务属于服务；重开面板会接回同一个任务）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_asr_core/asr_core.dart' show AsrAudioProfile;
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/ai_text_completer.dart'
    show SubtitleAiUsageTally, kSubtitleAiReplyIncomplete;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart'
    show SubtitleEvidenceTrack, sameSubtitleLanguage;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart'
    show SubtitleGlossary;
import 'package:fushi_engine/media/video/jimaku_client.dart'
    show jimakuLanguageLabel;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_frame_reference.dart'
    show kSubtitleReferenceFramesPerBatch;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary_builder.dart'
    show SubtitleGlossaryProblem;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/moss_provisioning.dart'
    show MossUnavailableCode;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/ai/ai_web_search_consent.dart';
import 'package:fushi/src/ai/ai_failure_text.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_glossary_page.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_glossary_selector.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_model_ports.dart';
import 'package:fushi/src/models/preferences_repository.dart';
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
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/video/subtitle/video_subtitle_ai_reference_row.dart';

/// 识别模型判定 / 下载所属的那一套选择（见 `_planKey`）。
typedef _AsrPlanKey = ({VideoSubtitleLanguage language, bool separateVocals});

/// 面板读写的偏好（生产实现包 [PreferencesRepository]，测试注入 fake）。
abstract interface class VideoSubtitleGeneratePrefs {
  bool get proofread;
  Future<void> setProofread(bool value);

  /// 已看过「会发送什么」说明。
  bool get consented;
  Future<void> setConsented(bool value);

  /// 画面参考（AI 校对时附上视频画面）与它的「会发送什么」同意。
  bool get frames;
  Future<void> setFrames(bool value);
  bool get framesConsented;
  Future<void> setFramesConsented(bool value);

  /// 另外两样 AI 参考：视频已有的其它语言字幕、本作专名表。
  bool get otherSubtitles;
  Future<void> setOtherSubtitles(bool value);
  bool get useGlossary;
  Future<void> setUseGlossary(bool value);

  VideoSubtitleSegmenterMode get segmenter;
  Future<void> setSegmenter(VideoSubtitleSegmenterMode value);

  /// 「保存字幕文件」（写到视频旁边）上次的选择；只在面板带
  /// [VideoSubtitleInAppTranscribe] 时出现与读写。
  bool get saveBesideVideo;
  Future<void> setSaveBesideVideo(bool value);

  MossBackendPreference get mossBackend;

  /// 开 AI 生成前：配了联网搜索后端却没答过「抓前 3 页交给 AI」时问一次
  /// （`ai_web_search_consent.dart`）。
  Future<void> ensureWebSearchPageFetchDecided(BuildContext context);
}

class PrefsRepoVideoSubtitleGeneratePrefs
    implements VideoSubtitleGeneratePrefs {
  const PrefsRepoVideoSubtitleGeneratePrefs(this.prefs);

  final PreferencesRepository prefs;

  @override
  bool get proofread => prefs.videoSubtitleAiProofread;

  @override
  Future<void> setProofread(bool value) =>
      prefs.setVideoSubtitleAiProofread(value);

  @override
  bool get consented => prefs.videoSubtitleAiConsented;

  @override
  Future<void> setConsented(bool value) =>
      prefs.setVideoSubtitleAiConsented(value);

  @override
  bool get frames => prefs.videoSubtitleAiFrames;

  @override
  Future<void> setFrames(bool value) => prefs.setVideoSubtitleAiFrames(value);

  @override
  bool get framesConsented => prefs.videoSubtitleAiFramesConsented;

  @override
  Future<void> setFramesConsented(bool value) =>
      prefs.setVideoSubtitleAiFramesConsented(value);

  @override
  bool get otherSubtitles => prefs.videoSubtitleAiOtherSubtitles;

  @override
  Future<void> setOtherSubtitles(bool value) =>
      prefs.setVideoSubtitleAiOtherSubtitles(value);

  @override
  bool get useGlossary => prefs.videoSubtitleAiGlossary;

  @override
  Future<void> setUseGlossary(bool value) =>
      prefs.setVideoSubtitleAiGlossary(value);

  @override
  VideoSubtitleSegmenterMode get segmenter => prefs.videoSubtitleSegmenter;

  @override
  Future<void> setSegmenter(VideoSubtitleSegmenterMode value) =>
      prefs.setVideoSubtitleSegmenter(value);

  @override
  bool get saveBesideVideo => prefs.videoSubtitleSaveBesideVideo;

  @override
  Future<void> setSaveBesideVideo(bool value) =>
      prefs.setVideoSubtitleSaveBesideVideo(value);

  @override
  MossBackendPreference get mossBackend => prefs.videoSubtitleMossBackend;

  @override
  Future<void> ensureWebSearchPageFetchDecided(BuildContext context) =>
      ensureAiWebSearchPageFetchDecided(context, prefs);
}

/// 「生成字幕」面板里关掉「保存字幕文件」后点开始：面板先关，由视频页走「只在 Fushi
/// 里转录」那条路（转录弹层，产物进 Fushi 字幕库并当场选中）。[proofread] = 面板里
/// AI 校对开关的值，转录完就自动校对一次。
///
/// 视频页「语音识别生成字幕」与「生成日语字幕」两个入口合并成一个（反馈
/// 6Tj3ECtB0Q）后，两条原流程都从这一个面板出发：开着保存 = 生成字幕管线，关着 =
/// 原「语音识别生成字幕」。
typedef VideoSubtitleInAppTranscribe = void Function({required bool proofread});

/// AI 失败短码 → 文案（管线自己的 `reply_incomplete` 在通用映射里没有）。
String videoSubtitleAiFailureText(String code) =>
    code == kSubtitleAiReplyIncomplete
    ? t.video_subtitle_ai_error_reply_incomplete
    : aiFailureText(code);

/// 阶段名（面板与专名表页共用）。歌曲判定归在「拆分」里显示。
String videoSubtitleStageLabel(VideoSubtitleStage stage) => switch (stage) {
  VideoSubtitleStage.recognize => t.video_subtitle_ai_stage_recognize,
  VideoSubtitleStage.glossary => t.video_subtitle_ai_stage_glossary,
  VideoSubtitleStage.proofread => t.video_subtitle_ai_stage_proofread,
  VideoSubtitleStage.consistency => t.video_subtitle_ai_stage_consistency,
  VideoSubtitleStage.lyrics => t.video_subtitle_ai_stage_lyrics,
  VideoSubtitleStage.songCheck ||
  VideoSubtitleStage.split => t.video_subtitle_ai_stage_split,
  VideoSubtitleStage.export => t.video_subtitle_ai_stage_export,
};

/// 一集最终去向的文案。[language] 决定「已有 `.<语言>.srt`」类文案里的后缀。
String videoSubtitleEpisodeStatusLabel(
  VideoSubtitleEpisodeResult r, {
  VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
}) {
  final String label = _episodeStatusLabel(r, language);
  final String? reference = r.styleReference;
  return r.styledOutputPath == null || reference == null
      ? label
      : '$label · ${t.video_subtitle_ai_episode_styled_from(name: reference)}';
}

String _episodeStatusLabel(
  VideoSubtitleEpisodeResult r,
  VideoSubtitleLanguage language,
) => switch (r.status) {
  VideoSubtitleEpisodeStatus.exported => t.video_subtitle_ai_episode_exported(
    name: p.basename(r.styledOutputPath ?? r.outputPath ?? ''),
  ),
  VideoSubtitleEpisodeStatus.exportedAsAsr =>
    t.video_subtitle_ai_episode_exported_asr(
      name: p.basename(r.styledOutputPath ?? r.outputPath ?? ''),
    ),
  VideoSubtitleEpisodeStatus.skippedExistingSubtitle =>
    videoSubtitleSkippedExistingLabel(language),
  VideoSubtitleEpisodeStatus.skippedBothExist => switch (language) {
    VideoSubtitleLanguage.japanese => t.video_subtitle_ai_episode_skipped_both,
    VideoSubtitleLanguage.mandarin =>
      t.video_subtitle_ai_episode_skipped_both_zh,
  },
  VideoSubtitleEpisodeStatus.skippedSong =>
    t.video_subtitle_ai_episode_skipped_song,
  VideoSubtitleEpisodeStatus.skippedNoDialogue =>
    t.video_subtitle_ai_episode_skipped_no_dialogue,
};

/// 「已有 `.<语言>.srt`、跳过」。
String videoSubtitleSkippedExistingLabel(VideoSubtitleLanguage language) =>
    switch (language) {
      VideoSubtitleLanguage.japanese =>
        t.video_subtitle_ai_episode_skipped_existing,
      VideoSubtitleLanguage.mandarin =>
        t.video_subtitle_ai_episode_skipped_existing_zh,
    };

/// 语言选择里的名字。
String videoSubtitleLanguageLabel(VideoSubtitleLanguage language) =>
    switch (language) {
      VideoSubtitleLanguage.japanese => t.video_subtitle_ai_language_ja,
      VideoSubtitleLanguage.mandarin => t.video_subtitle_ai_language_zh,
    };

/// MOSS 用不上的原因 → 文案（有分类按分类，否则显示排查原文）。
String videoSubtitleMossProblemText(VideoSubtitleMossProblem problem) {
  final String? text = switch (problem.code) {
    null => null,
    MossUnavailableCode.unsupportedPlatform =>
      t.video_subtitle_ai_moss_code_unsupported_platform,
    MossUnavailableCode.cudaUnavailable =>
      t.video_subtitle_ai_moss_code_cuda_unavailable,
    MossUnavailableCode.noGpu => t.video_subtitle_ai_moss_code_no_gpu,
    MossUnavailableCode.noRuntimeForBackend =>
      t.video_subtitle_ai_moss_code_no_runtime_for_backend,
    MossUnavailableCode.runtimeMissing =>
      t.video_subtitle_ai_moss_code_runtime_missing,
    MossUnavailableCode.modelMissing =>
      t.video_subtitle_ai_moss_code_model_missing,
  };
  return t.video_subtitle_ai_moss_unavailable(reason: text ?? problem.reason);
}

/// token 数的紧凑写法（`12.3k` / `1.2M`）。
String videoSubtitleTokenCount(int n) {
  if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
  if (n >= 1000) return '${(n / 1000).toStringAsFixed(n >= 100000 ? 0 : 1)}k';
  return '$n';
}

/// 播放器里正对照着的字幕（视频路径 → 轨）的现值。
typedef VideoSubtitlePinnedEvidence =
    Map<String, List<SubtitleEvidenceTrack>> Function();

/// 打开面板。[onJobStarted]：任务一起就回调（视频页据此在任务结束时把字幕切过去，
/// 面板关了也照样切）。[pinnedEvidence]：播放器里正对照着的其它语言字幕（视频路径 →
/// 轨），随任务交给 AI 校对当参考。读取函数：点「开始」时现取，面板开着期间换过的字幕、
/// 调过的时间都算进去。
Future<void> showVideoSubtitleGenerateSheet({
  required BuildContext context,
  required AppVideoSubtitleService service,
  required AppVideoSubtitleTarget target,
  required VideoSubtitleGeneratePrefs prefs,
  required Future<void> Function(BuildContext context) openAiSettings,
  void Function(AppVideoSubtitleJob job)? onJobStarted,
  VideoSubtitleInAppTranscribe? onTranscribeInApp,
  VideoSubtitlePinnedEvidence? pinnedEvidence,
}) {
  Widget build(BuildContext ctx) => VideoSubtitleGenerateSheet(
    service: service,
    target: target,
    prefs: prefs,
    openAiSettings: openAiSettings,
    onJobStarted: onJobStarted,
    onTranscribeInApp: onTranscribeInApp,
    pinnedEvidence: pinnedEvidence,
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

/// 这次任务要不要带画面：[wanted]（AI 校对与「参考画面」都开着，且提供商能收图）并且
/// 用户知情。首次开 AI 校对的说明里已写明会发画面；只有在旧版说明
/// （写着「不发送画面」）下同意过的用户会在这里补看一次——点「不发画面」就把开关
/// 关掉，任务照常按纯文字校对。
Future<bool> resolveVideoSubtitleAiFrames(
  BuildContext context,
  VideoSubtitleGeneratePrefs prefs, {
  required bool wanted,
}) async {
  if (!wanted) return false;
  if (await confirmVideoSubtitleAiFrames(context, prefs)) return true;
  await prefs.setFrames(false);
  return false;
}

/// 发画面前的确认（生成面板、互联面板与字幕工作台共用）：没看过写明「会发画面」的
/// 说明就先弹一次，同意了才返回 true 并记下；看过的直接 true。
Future<bool> confirmVideoSubtitleAiFrames(
  BuildContext context,
  VideoSubtitleGeneratePrefs prefs,
) async {
  if (prefs.framesConsented) return true;
  final bool ok = await showFushiConfirmDialog(
    context: context,
    title: t.video_subtitle_ai_frames_consent_title,
    message: t.video_subtitle_ai_frames_consent_body(
      count: kSubtitleReferenceFramesPerBatch,
    ),
    confirmLabel: t.video_subtitle_ai_consent_confirm,
    cancelLabel: t.video_subtitle_ai_frames_consent_decline,
    icon: FushiIcons.image,
  );
  if (!ok) return false;
  await prefs.setFramesConsented(true);
  return true;
}

class VideoSubtitleGenerateSheet extends StatefulWidget {
  const VideoSubtitleGenerateSheet({
    super.key,
    required this.service,
    required this.target,
    required this.prefs,
    required this.openAiSettings,
    this.onJobStarted,
    this.onTranscribeInApp,
    this.pinnedEvidence,
    this.embedded = false,
  });

  /// 嵌在别的页面里（字幕工作台的工具栏）：不套弹层外框、没有标题和「关闭」按钮，
  /// 滚动交给外层。选项、任务卡、开始 / 取消 / 继续与弹层形态完全相同。
  final bool embedded;

  final AppVideoSubtitleService service;
  final AppVideoSubtitleTarget target;
  final VideoSubtitleGeneratePrefs prefs;
  final Future<void> Function(BuildContext context) openAiSettings;
  final void Function(AppVideoSubtitleJob job)? onJobStarted;

  /// 非 null 时面板多一项「保存字幕文件」开关（视频页单集入口）；关掉后「开始」改走
  /// 这条回调（见 [VideoSubtitleInAppTranscribe]）。整季 / 音乐入口不传。
  final VideoSubtitleInAppTranscribe? onTranscribeInApp;

  /// 用户指定的参考字幕（见 [showVideoSubtitleGenerateSheet]）。
  final VideoSubtitlePinnedEvidence? pinnedEvidence;

  @override
  State<VideoSubtitleGenerateSheet> createState() =>
      _VideoSubtitleGenerateSheetState();
}

class _VideoSubtitleGenerateSheetState extends State<VideoSubtitleGenerateSheet>
    with StateResourceScope<VideoSubtitleGenerateSheet> {
  AppVideoSubtitleService get _service => widget.service;

  /// 这次生成的目标；在面板里改选专名表后换成带新选择的一份。
  late AppVideoSubtitleTarget _target = widget.target;

  // 每次新任务默认本机识别。只在接回已有任务时沿用它的引擎。
  bool _cloud = false;
  late bool _proofread = widget.prefs.proofread;
  late bool _frames = widget.prefs.frames;
  late bool _otherSubtitles = widget.prefs.otherSubtitles;
  late bool _useGlossary = widget.prefs.useGlossary;

  /// 本作专名表已有几条；null = 还没生成过（或还在读）。
  int? _glossaryEntries;

  /// 播放器里对照着的、会交给 AI 的字幕语言（去掉与识别语言相同的）。
  List<String> _pinnedLanguages = const <String>[];

  void _refreshPinnedLanguages() {
    _pinnedLanguages = <String>{
      for (final List<SubtitleEvidenceTrack> tracks
          in widget.pinnedEvidence?.call().values ??
              const <List<SubtitleEvidenceTrack>>[])
        for (final SubtitleEvidenceTrack track in tracks)
          if (track.language case final String language
              when !sameSubtitleLanguage(language, _language.tag))
            language,
    }.toList();
  }

  Future<void> _refreshGlossary() async {
    final VideoSubtitleLanguage language = _language;
    final AppVideoSubtitleTarget target = _target;
    final SubtitleGlossary? glossary = await _service.loadGlossary(
      target.work,
      language: language,
    );
    // 期间换了语言 / 改选了别的表：这份条数不属于当前选择。
    if (!mounted || language != _language || target != _target) return;
    final int count = glossary?.entries.length ?? 0;
    setState(() => _glossaryEntries = count == 0 ? null : count);
  }

  late VideoSubtitleSegmenterMode _segmenter = widget.prefs.segmenter;

  /// 写到视频旁边（走管线）；false = 只在 Fushi 里转录。没有
  /// [VideoSubtitleGenerateSheet.onTranscribeInApp] 时恒为 true。接回已有管线任务时
  /// 在 [initState] 里强制为 true，免得任务卡被藏起来。
  late bool _saveBeside =
      widget.onTranscribeInApp == null || widget.prefs.saveBesideVideo;

  /// 字幕语言。初值：接回的任务用它自己的；否则先按日语，音轨探测出来后
  /// （[_guessLanguage]）若用户还没动过就换成猜到的。
  VideoSubtitleLanguage _language = VideoSubtitleLanguage.japanese;
  bool _languageTouched = false;

  /// 语言初值从哪一档来（提示「为什么选了它」）；用户自己选过 / 接回已有任务后为 null。
  VideoSubtitleLanguageSource? _languageSource;

  /// 音乐：识别前先分离人声（拍板 W_wrz-ZPU8）。初值按条目记住的
  /// （[AppVideoSubtitleService.separatesVocalsFor]，没记过默认开）；视频恒为 false。
  late bool _separateVocals = _service.separatesVocalsFor(_target);

  /// 这次转录用的素材（[AppVideoSubtitleService.asrAudioProfileFor]：视频混音；音乐
  /// 开着分离 = 歌曲档，手机内存不够时退回混音；关着 = 混音）；null = 还在判定。模型
  /// 就绪 / 下载都按它查，开跑也按它跑（[AppVideoSubtitleOptions.audioProfile]）。
  AsrAudioProfile? _audioProfile;

  /// 判定出来之前查下载进度用的猜测：音乐开着分离按歌曲（它的接回会兜到混音那条上）。
  AsrAudioProfile get _profileGuess =>
      _audioProfile ??
      (_separateVocals ? AsrAudioProfile.song : AsrAudioProfile.mixedAudio);

  /// 识别模型的判定 / 下载跟着哪一套选择走：换了语言或分离开关，旧选择那次判定与
  /// 下载的回包都不能写进当前状态。
  _AsrPlanKey get _planKey =>
      (language: _language, separateVocals: _separateVocals);

  /// 识别模型是否已下载；null = 还在查。
  bool? _modelReady;
  String? _planError;
  ModelAssetProgress? _asrDownload;
  String? _asrDownloadError;

  VideoSubtitleMossProblem? _mossProblem;
  VideoSubtitleMossState? _mossState;
  ModelAssetProgress? _mossDownload;
  String? _mossDownloadError;

  AppVideoSubtitleCostEstimate? _estimate;
  bool _estimating = false;

  AppVideoSubtitleJob? _job;
  String? _startError;

  /// 整季：已有 `<视频名>.<语言>.srt`、管线会跳过的集。initState 里 async 探好后
  /// setState（[_loadExisting]）：这些字幕在视频旁边，常在网络盘上，旧实现作为
  /// late 字段在 build 里逐集同步 stat，冷目录一次数秒、冻结 UI isolate（BUG-3756）。
  Set<String> _existing = const <String>{};

  Future<void> _loadExisting() async {
    final VideoSubtitleLanguage language = _language;
    final Set<String> existing = await _service.existingSubtitleEpisodes(
      _target,
      language: language,
    );
    if (!mounted || language != _language) return;
    setState(() => _existing = existing);
  }

  Future<void> _guessLanguage() async {
    final VideoSubtitleLanguageGuess guess = await _service.guessLanguage(
      _target,
    );
    if (!mounted || _languageTouched) return;
    setState(() => _languageSource = guess.source);
    if (guess.language != _language) await _applyLanguage(guess.language);
  }

  Future<void> _setLanguage(VideoSubtitleLanguage language) async {
    if (_running || language == _language) return;
    _languageTouched = true;
    _languageSource = null;
    await _applyLanguage(language);
  }

  String? _languageSourceHint() => switch (_languageSource) {
    null => null,
    VideoSubtitleLanguageSource.contentLanguage =>
      t.video_subtitle_ai_language_from_content,
    VideoSubtitleLanguageSource.audioTrack => t.video_subtitle_ai_language_hint,
    VideoSubtitleLanguageSource.metadata =>
      t.video_subtitle_ai_language_from_metadata,
    VideoSubtitleLanguageSource.fallback =>
      t.video_subtitle_ai_language_from_default,
  };

  /// 换语言：识别模型、已有字幕、费用预估都跟着语言走，重查一遍。
  Future<void> _applyLanguage(VideoSubtitleLanguage language) async {
    setState(() {
      _language = language;
      // 素材按语言判（各语言的包与内存估算不同），沿用上一门语言的判定会在新判定
      // 回来前拿错的素材查 / 下模型。
      _audioProfile = null;
      _modelReady = null;
      _planError = null;
      _asrDownloadError = null;
      _existing = const <String>{};
      _estimate = null;
      _glossaryEntries = null;
      _refreshPinnedLanguages();
    });
    unawaited(_refreshGlossary());
    _resumeAsrDownload();
    unawaited(_loadExisting());
    unawaited(_refreshPlan());
    if (_proofread) unawaited(_refreshEstimate());
  }

  /// 换了模型选择（语言 / 分离开关）后接回那一套模型包进行中的下载（下载归全应用
  /// 登记表），没有就清掉上一套的进度。
  void _resumeAsrDownload() {
    final Stream<ModelAssetProgress>? asr = _service.asrModelPort
        .resumeDownload(language: _language, audioProfile: _profileGuess);
    if (asr != null) {
      setState(() => _asrDownload = _starting);
      unawaited(_followAsr(asr, _planKey));
    } else {
      setState(() => _asrDownload = null);
    }
  }

  /// 「先分离人声」开关：按条目记住；素材跟着变，模型就绪 / 下载重查一遍。
  Future<void> _setSeparateVocals(bool on) async {
    if (_running || on == _separateVocals) return;
    setState(() {
      _separateVocals = on;
      _audioProfile = null;
      _modelReady = null;
      _planError = null;
      _asrDownloadError = null;
    });
    _resumeAsrDownload();
    unawaited(_refreshPlan());
    await _service.setSeparatesVocals(_target, on);
  }

  @override
  void initState() {
    super.initState();
    final AppVideoSubtitleJob? latest = _service.latestJobFor(_target);
    if (latest != null) {
      _attach(latest);
      _language = latest.options.language;
      _cloud = latest.options.cloudTranscription;
      _languageTouched = true;
      _saveBeside = true;
    } else if (!_target.isMusic) {
      // 音乐只生成日语字幕（入口与批量标题都写明日语），不猜语言、不给语言选项。
      unawaited(_guessLanguage());
    }
    _refreshPinnedLanguages();
    unawaited(_refreshGlossary());
    unawaited(_loadExisting());
    unawaited(_refreshPlan());
    unawaited(_refreshMoss());
    if (_proofread) unawaited(_refreshEstimate());
    // 下载归全应用登记表、不归弹层（kZZmXQBv7E）：关掉再打开弹层时接回进行中的
    // 那条，进度照常显示、按钮不再亮——以前这里看不到它，再点一次就起第二条写者。
    final Stream<ModelAssetProgress>? asr = _service.asrModelPort
        .resumeDownload(language: _language, audioProfile: _profileGuess);
    if (asr != null) {
      _asrDownload = _starting;
      unawaited(_followAsr(asr, _planKey));
    }
    final Stream<ModelAssetProgress>? moss = _service.mossPort.resumeEnsure();
    if (moss != null) {
      _mossDownload = _starting;
      unawaited(_followMoss(moss));
    }
  }

  @override
  void didUpdateWidget(VideoSubtitleGenerateSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 工作台里换了字幕会重建本面板：说明里写的语言跟着变。
    _refreshPinnedLanguages();
  }

  void _attach(AppVideoSubtitleJob job) {
    _job = job;
    listenTo(job, _onJobChanged, slot: #job);
  }

  void _onJobChanged() {
    if (!mounted) return;
    setState(() {});
    final AppVideoSubtitleJob? job = _job;
    // 校对结束后费用预估要按缓存重算（已完成的集不再计入）。
    if (job != null && !job.isRunning && _proofread) {
      unawaited(_refreshEstimate());
    }
  }

  bool get _running => _job?.isRunning ?? false;

  Future<void> _refreshPlan() async {
    final _AsrPlanKey key = _planKey;
    try {
      final AsrAudioProfile profile = await _service.asrAudioProfileFor(
        _target,
        key.language,
        separateVocals: key.separateVocals,
      );
      if (!mounted || key != _planKey) return;
      setState(() => _audioProfile = profile);
      final bool ready = await _service.asrModelPort.isReady(
        language: key.language,
        audioProfile: profile,
      );
      if (mounted && key == _planKey) {
        setState(() => _modelReady = ready);
      }
    } catch (error) {
      if (mounted && key == _planKey) {
        setState(() => _planError = '$error');
      }
    }
  }

  Future<void> _refreshMoss() async {
    if (_segmenter == VideoSubtitleSegmenterMode.window) {
      setState(() {
        _mossProblem = null;
        _mossState = null;
      });
      return;
    }
    final MossBackendPreference backend = widget.prefs.mossBackend;
    VideoSubtitleMossProblem? problem;
    try {
      problem = await _service.previewMossProblem(
        mode: _segmenter,
        mossBackend: backend,
      );
    } catch (error, stack) {
      // 只是预览：探测本身出错就不预告，开跑时识别器选择会照实报。
      ErrorLogService.instance.log('video.subtitleMossPreview', error, stack);
      problem = null;
    }
    VideoSubtitleMossState? state;
    try {
      state = await _service.mossPort.status(backend);
    } catch (error) {
      state = VideoSubtitleMossState(ready: false, unavailableReason: '$error');
    }
    if (!mounted) return;
    setState(() {
      _mossProblem = problem;
      _mossState = state;
    });
  }

  Future<void> _refreshEstimate() async {
    if (_estimating) return;
    final VideoSubtitleLanguage language = _language;
    setState(() => _estimating = true);
    AppVideoSubtitleCostEstimate? estimate;
    try {
      estimate = await _service.estimateCost(
        _target,
        language: language,
        frames: _frames,
        useGlossary: _useGlossary,
      );
    } catch (error, stack) {
      // 预估只是参考：读不出时长 / 缓存坏了就不显示，不拦用户（但留日志可查）。
      ErrorLogService.instance.log('video.subtitleEstimate', error, stack);
    }
    if (!mounted) return;
    setState(() {
      _estimating = false;
      // 算的是发起时那门语言（任务目录、专名表、提示词都按语言分）；期间换了语言，
      // 这份不属于当前选择，不显示。
      if (language == _language) _estimate = estimate;
    });
    // 换语言时那次刷新被上面的 `_estimating` 挡掉了：按当前语言补算一次。
    if (language != _language && _proofread) unawaited(_refreshEstimate());
  }

  static const ModelAssetProgress _starting = ModelAssetProgress(
    receivedBytes: 0,
    totalBytes: null,
    currentItem: null,
    cancelling: false,
  );

  void _downloadAsr() {
    setState(() {
      _asrDownloadError = null;
      _asrDownload = _starting;
    });
    unawaited(
      _followAsr(
        _service.asrModelPort.download(
          language: _language,
          audioProfile: _profileGuess,
        ),
        _planKey,
      ),
    );
  }

  /// 跟一条识别模型下载（[key] 那一套语言 + 分离开关的模型包）的进度。弹层关掉只摘掉
  /// 这个监听，下载本身继续。
  ///
  /// 监听绑定发起时的选择：面板换了语言 / 分离开关后这条下载属于别的模型包，它的
  /// 进度 / 失败 / 完成都不能写进当前的模型状态（换回来时 [_resumeAsrDownload] 会
  /// 重新接回）。退出 `await for` 只取消本监听，下载归全应用 `modelAssets`，照常跑完。
  Future<void> _followAsr(
    Stream<ModelAssetProgress> download,
    _AsrPlanKey key,
  ) async {
    try {
      await for (final ModelAssetProgress e in download) {
        if (!mounted || key != _planKey) return;
        setState(() => _asrDownload = e);
      }
    } on ModelAssetCancelled {
      // 别处（设置页按包）取消了：不算失败，下面重查一遍状态。
    } catch (error) {
      if (mounted && key == _planKey) {
        setState(() => _asrDownloadError = '$error');
      }
    }
    if (!mounted || key != _planKey) return;
    setState(() => _asrDownload = null);
    await _refreshPlan();
  }

  void _downloadMoss() {
    setState(() {
      _mossDownloadError = null;
      _mossDownload = _starting;
    });
    unawaited(_followMoss(_service.mossPort.ensure(widget.prefs.mossBackend)));
  }

  /// 跟一条 MOSS 下载的进度（同 [_followAsr]）。
  Future<void> _followMoss(Stream<ModelAssetProgress> download) async {
    try {
      await for (final ModelAssetProgress e in download) {
        if (!mounted) return;
        setState(() => _mossDownload = e);
      }
    } on ModelAssetCancelled {
      // 别处取消了：不算失败，下面重查一遍状态。
    } catch (error) {
      if (mounted) setState(() => _mossDownloadError = '$error');
    }
    if (!mounted) return;
    setState(() => _mossDownload = null);
    await _refreshMoss();
  }

  Future<void> _setSegmenter(VideoSubtitleSegmenterMode mode) async {
    setState(() => _segmenter = mode);
    await widget.prefs.setSegmenter(mode);
    await _refreshMoss();
  }

  /// 打开 AI 校对：首次先说明会发送什么（文本、已有字幕的台词、专名表，以及画面），
  /// 同意了才开；说明里写明了画面，所以画面的知情也一并记下。
  Future<void> _setProofread(bool on) async {
    if (on && !widget.prefs.consented) {
      final bool ok = await showFushiConfirmDialog(
        context: context,
        title: t.video_subtitle_ai_consent_title,
        message: switch (_language) {
          VideoSubtitleLanguage.japanese => t.video_subtitle_ai_consent_body,
          VideoSubtitleLanguage.mandarin => t.video_subtitle_ai_consent_body_zh,
        },
        confirmLabel: t.video_subtitle_ai_consent_confirm,
        cancelLabel: t.cancel,
        icon: FushiIcons.ai,
      );
      if (!ok || !mounted) return;
      await widget.prefs.setConsented(true);
      await widget.prefs.setFramesConsented(true);
    }
    setState(() => _proofread = on);
    await widget.prefs.setProofread(on);
    if (on) unawaited(_refreshEstimate());
  }

  /// 打开画面参考：没看过写明「会发画面」的说明就先看（[confirmVideoSubtitleAiFrames]）。
  Future<void> _setFrames(bool on) async {
    if (on && !await confirmVideoSubtitleAiFrames(context, widget.prefs)) {
      return;
    }
    if (!mounted) return;
    setState(() => _frames = on);
    await widget.prefs.setFrames(on);
    if (_proofread) unawaited(_refreshEstimate());
  }

  Future<void> _setOtherSubtitles(bool on) async {
    setState(() => _otherSubtitles = on);
    await widget.prefs.setOtherSubtitles(on);
  }

  Future<void> _setUseGlossary(bool on) async {
    setState(() => _useGlossary = on);
    await widget.prefs.setUseGlossary(on);
    if (_proofread) unawaited(_refreshEstimate());
  }

  Future<void> _setSaveBeside(bool on) async {
    setState(() {
      _saveBeside = on;
      _startError = null;
    });
    await widget.prefs.setSaveBesideVideo(on);
    if (on && _proofread) unawaited(_refreshEstimate());
  }

  /// 不保存到视频旁：关面板，交给视频页走转录弹层（见 [VideoSubtitleInAppTranscribe]）。
  /// 用 maybePop：面板总在自己的路由里，pop 掉的就是它本身。
  Future<void> _transcribeInApp() async {
    final VideoSubtitleInAppTranscribe? transcribe = widget.onTranscribeInApp;
    if (transcribe == null) return;
    final bool proofread = _proofread;
    // 转录弹层的 AI 校对同样会带画面（`appAsrProofreadHost` 现读偏好）：先把知情补上。
    await _resolveFrames();
    if (!mounted) return;
    // 嵌入形态没有自己的路由可关（pop 掉的会是整个工作台）：转录弹层直接盖在上面。
    if (!widget.embedded) await Navigator.of(context).maybePop();
    transcribe(proofread: proofread);
  }

  Future<void> _openAiSettings() async {
    await widget.openAiSettings(context);
    // 回来后现读指派（build 里求值）。
    if (!mounted) return;
    setState(() {});
    if (_proofread) unawaited(_refreshEstimate());
  }

  Future<void> _openGlossary({bool useCandidate = false}) async {
    final AppVideoSubtitleJob? job = _job;
    await Navigator.of(context).push<void>(
      adaptivePageRoute<void>(
        context: context,
        builder: (_) => VideoSubtitleGlossaryPage(
          service: _service,
          target: _target,
          candidate: useCandidate ? job?.glossaryFailure?.candidate : null,
          glossaryKey: useCandidate ? job?.glossaryFailure?.glossaryKey : null,
          openAiSettings: widget.openAiSettings,
          language: _language,
        ),
      ),
    );
    if (!mounted) return;
    unawaited(_refreshGlossary());
    if (_proofread) unawaited(_refreshEstimate());
  }

  Future<void> _selectGlossary() async {
    final AppVideoSubtitleTarget? next =
        await showVideoSubtitleGlossarySelector(
          context: context,
          service: _service,
          target: _target,
        );
    if (next == null || !mounted) return;
    setState(() => _target = next);
    unawaited(_refreshGlossary());
    if (_proofread) unawaited(_refreshEstimate());
  }

  /// 这次要不要带画面（[resolveVideoSubtitleAiFrames]）；用户点了「不发画面」时开关
  /// 跟着关掉。
  Future<bool> _resolveFrames() async {
    final bool frames = await resolveVideoSubtitleAiFrames(
      context,
      widget.prefs,
      wanted: _proofread && _frames && _service.proofreadAcceptsImages,
    );
    if (mounted && _frames && !widget.prefs.frames) {
      setState(() => _frames = false);
    }
    return frames;
  }

  Future<void> _start() async {
    setState(() => _startError = null);
    // 开 AI 才会跑歌词补齐（联网搜索抓页交给 AI）：配了后端还没答过就先问一次。
    if (_proofread) {
      await widget.prefs.ensureWebSearchPageFetchDecided(context);
      if (!mounted) return;
    }
    final bool frames = await _resolveFrames();
    if (!mounted) return;
    try {
      final AppVideoSubtitleJob job = _service.start(
        _target,
        AppVideoSubtitleOptions(
          proofread: _proofread,
          segmenter: _segmenter,
          mossBackend: widget.prefs.mossBackend,
          language: _language,
          frames: frames,
          otherSubtitles: _otherSubtitles,
          useGlossary: _useGlossary,
          pinnedEvidence:
              widget.pinnedEvidence?.call() ??
              const <String, List<SubtitleEvidenceTrack>>{},
          cloudTranscription: _cloud,
          audioProfile: _cloud ? null : _audioProfile,
        ),
      );
      setState(() => _attach(job));
      widget.onJobStarted?.call(job);
    } on AppVideoSubtitleStartRefused catch (refused) {
      setState(() {
        _startError = switch (refused.problem) {
          AppVideoSubtitleStartProblem.busy => t.video_subtitle_ai_busy(
            title: refused.activeJob?.target.title ?? '',
          ),
          AppVideoSubtitleStartProblem.noProvider =>
            _cloud && _service.settings.cloudTranscriptionProvider == null
                ? t.audiobook_transcribe_engine_cloud_unset
                : t.video_subtitle_ai_no_provider,
          AppVideoSubtitleStartProblem.noLocalEpisodes =>
            t.video_subtitle_ai_no_local_episodes,
          AppVideoSubtitleStartProblem.nothingToRerun =>
            t.video_subtitle_ai_nothing_to_rerun,
          AppVideoSubtitleStartProblem.glossaryRegenerating =>
            t.video_subtitle_ai_glossary_regenerating,
        };
      });
    }
  }

  // ── 构建 ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 不保存到视频旁时语言 / 模型 / 分段都归转录弹层管（那边语言与引擎更多），
    // 这里只留对象、保存开关与 AI 校对。
    final List<(String, Widget)> parts = <(String, Widget)>[
      (t.video_subtitle_ai_target_label, _targetSummary(context)),
      if (widget.onTranscribeInApp != null)
        (t.video_subtitle_save_label, _saveControl()),
      if (_saveBeside) ...<(String, Widget)>[
        if (!_target.isMusic)
          (t.video_subtitle_ai_language_label, _languageControl()),
        (t.video_subtitle_ai_model_label, _modelSection(context)),
        if (!_cloud) (t.video_subtitle_ai_segmenter_label, _segmenterControl()),
      ],
      (t.video_subtitle_ai_proofread_label, _proofreadControl()),
      (t.video_subtitle_ai_reference_label, _referenceControl()),
    ];
    final List<Widget> sections = <Widget>[
      for (int i = 0; i < parts.length; i++)
        _section(i, parts.length, parts[i].$1, parts[i].$2),
    ];
    final AppVideoSubtitleJob? job = _job;
    final Widget body = _body(context, tokens, sections, job);
    final Widget footer = Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: tokens.spacing.gap,
      runSpacing: tokens.spacing.gap,
      children: _footerButtons(context),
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
      title: _target.wholeSeason
          ? (_target.isMusic
                ? t.music_subtitle_batch_title
                : t.video_subtitle_ai_generate_season_title)
          : (_target.isMusic
                ? t.music_subtitle_generate
                : t.video_subtitle_ai_generate_title),
      leadingIcon: FushiIcons.subtitles,
      scrollable: true,
      bodyPadding: EdgeInsets.symmetric(horizontal: tokens.spacing.card),
      body: body,
      footer: footer,
    );
  }

  Widget _body(
    BuildContext context,
    FushiDesignTokens tokens,
    List<Widget> sections,
    AppVideoSubtitleJob? job,
  ) {
    return FushiEntranceScope(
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
                      child: _jobCard(context, job),
                    ),
                  ),
          ),
          if (_startError != null)
            Padding(
              padding: EdgeInsets.only(top: tokens.spacing.gap),
              child: Text(
                _startError!,
                key: const ValueKey<String>('video-subtitle-ai-start-error'),
                style: tokens.type.metadata.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
        ],
      ),
    );
  }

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

  Widget _hint(String text, {Key? key, bool error = false}) => Text(
    text,
    key: key,
    style: FushiDesignTokens.of(context).type.metadata.copyWith(
      color: error ? Theme.of(context).colorScheme.error : null,
    ),
  );

  Widget _targetSummary(BuildContext context) {
    final List<Widget> lines = <Widget>[
      Text(_target.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      if (_target.wholeSeason)
        _hint(switch ((_target.trackCounts, _language)) {
          (final ({int pending, int skipped}) c, _) =>
            t.music_subtitle_batch_summary(
              n: c.pending + c.skipped,
              skipped: c.skipped,
            ),
          (null, VideoSubtitleLanguage.japanese) =>
            t.video_subtitle_ai_season_summary(
              n: _target.episodes.length,
              skipped: _existing.length,
            ),
          (null, VideoSubtitleLanguage.mandarin) =>
            t.video_subtitle_ai_season_summary_zh(
              n: _target.episodes.length,
              skipped: _existing.length,
            ),
        }, key: const ValueKey<String>('video-subtitle-ai-season-summary')),
      for (final AppVideoSubtitleUnavailable u in _target.unavailable)
        _hint(switch (u.reason) {
          AppVideoSubtitleUnavailableReason.remote =>
            _target.isMusic
                ? t.music_subtitle_unavailable_remote(title: u.title)
                : t.video_subtitle_ai_unavailable_remote(title: u.title),
          AppVideoSubtitleUnavailableReason.missingFile =>
            t.video_subtitle_ai_unavailable_missing(title: u.title),
        }),
      if (_saveBeside && _proofread && _target.missingScrapedData)
        _hint(
          t.video_subtitle_ai_scrape_hint,
          key: const ValueKey<String>('video-subtitle-ai-scrape-hint'),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: lines,
    );
  }

  Widget _downloadProgress(ModelAssetProgress e) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: FushiLinearProgressIndicator(value: e.fraction),
  );

  Widget _languageControl() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      KeyedSubtree(
        key: const ValueKey<String>('video-subtitle-ai-language'),
        child: adaptiveSegmentedButton<VideoSubtitleLanguage>(
          context: context,
          segments: <ButtonSegment<VideoSubtitleLanguage>>[
            for (final VideoSubtitleLanguage l in VideoSubtitleLanguage.values)
              ButtonSegment<VideoSubtitleLanguage>(
                value: l,
                label: Text(
                  videoSubtitleLanguageLabel(l),
                  key: ValueKey<String>('video-subtitle-ai-language-${l.tag}'),
                ),
              ),
          ],
          selected: <VideoSubtitleLanguage>{_language},
          onSelectionChanged: (Set<VideoSubtitleLanguage> s) =>
              unawaited(_setLanguage(s.first)),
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
              key: const ValueKey<String>('video-subtitle-ai-language-source'),
            ),
          ),
        },
      ),
    ],
  );

  /// 模型一节：音乐先给「先分离人声」开关，再是模型就绪 / 下载。
  Widget _modelSection(BuildContext context) {
    final AiProviderConfig? provider = _cloud
        ? _service.settings.cloudTranscriptionProvider
        : null;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(child: Text(t.audiobook_transcribe_engine_cloud)),
            SizedBox(width: tokens.spacing.gap),
            KeyedSubtree(
              key: const ValueKey<String>('video-subtitle-cloud'),
              child: adaptiveSwitch(
                context: context,
                value: _cloud,
                onChanged: _running
                    ? null
                    : (bool value) => setState(() {
                        _cloud = value;
                        _startError = null;
                      }),
              ),
            ),
          ],
        ),
        if (!_cloud)
          _deviceModelSection(context)
        else if (provider == null) ...<Widget>[
          _hint(t.audiobook_transcribe_engine_cloud_unset, error: true),
          FushiFilledButton.tonalIcon(
            key: const ValueKey<String>('video-subtitle-cloud-settings'),
            icon: const FushiIcon(FushiIcons.ai, size: 18),
            label: Text(t.video_subtitle_ai_open_settings),
            onPressed: () => unawaited(_openAiSettings()),
          ),
        ] else
          _hint(
            t.audiobook_transcribe_engine_cloud_hint(
              name: provider.displayName,
            ),
          ),
      ],
    );
  }

  Widget _deviceModelSection(BuildContext context) {
    if (!_target.isMusic) return _modelStatus(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: <Widget>[_vocalSeparationControl(), _modelStatus(context)],
    );
  }

  /// 音乐「先分离人声」开关（拍板 W_wrz-ZPU8）：开 = 伴奏重时更准、要多下分离模型、
  /// 耗时数倍（手机内存不够时这次退回原音频）；关 = 直接识别原音频，广播 / 讲座快
  /// 很多，伴奏重的歌会漏句。按条目记住。
  Widget _vocalSeparationControl() {
    final AsrAudioProfile? profile = _audioProfile;
    final Widget hint = !_separateVocals
        ? _hint(
            t.music_subtitle_vocal_separation_off,
            key: const ValueKey<String>('music-subtitle-vocal-separation-off'),
          )
        : profile != null && !profile.separatesVocals
        ? _hint(
            t.music_subtitle_vocal_separation_low_memory,
            key: const ValueKey<String>(
              'music-subtitle-vocal-separation-low-memory',
            ),
          )
        : _hint(
            t.music_subtitle_vocal_separation_on,
            key: const ValueKey<String>('music-subtitle-vocal-separation-on'),
          );
    return Row(
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: <Widget>[
              Text(
                t.music_subtitle_vocal_separation_label,
                style: context.fushiType.bodyMedium,
              ),
              FushiAnimatedSize(
                duration: context.fushiMotion.spatialDefault.duration,
                curve: context.fushiMotion.spatialDefault.curve,
                alignment: Alignment.topCenter,
                child: hint,
              ),
              _hint(t.music_subtitle_vocal_separation_remembered),
            ],
          ),
        ),
        SizedBox(width: FushiDesignTokens.of(context).spacing.gap),
        KeyedSubtree(
          key: const ValueKey<String>('music-subtitle-vocal-separation'),
          child: adaptiveSwitch(
            context: context,
            value: _separateVocals,
            onChanged: _running
                ? null
                : (bool v) => unawaited(_setSeparateVocals(v)),
          ),
        ),
      ],
    );
  }

  Widget _modelStatus(BuildContext context) {
    final bool? ready = _modelReady;
    final bool zh = _language == VideoSubtitleLanguage.mandarin;
    if (_planError != null) return _hint(_planError!, error: true);
    if (ready == null) return const FushiLinearProgressIndicator();
    if (ready) {
      return _hint(
        zh
            ? t.video_subtitle_ai_model_ready_zh
            : t.video_subtitle_ai_model_ready,
        key: const ValueKey<String>('video-subtitle-ai-model-ready'),
      );
    }
    final ModelAssetProgress? progress = _asrDownload;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _hint(
          zh
              ? t.video_subtitle_ai_model_missing_zh
              : t.video_subtitle_ai_model_missing,
        ),
        const SizedBox(height: 8),
        FushiOutlinedButton.icon(
          key: const ValueKey<String>('video-subtitle-ai-model-download'),
          icon: const FushiIcon(FushiIcons.download, size: 18),
          label: Text(t.audiobook_transcribe_model_download),
          onPressed: progress == null && !_running ? _downloadAsr : null,
        ),
        if (progress != null) _downloadProgress(progress),
        if (_asrDownloadError != null) _hint(_asrDownloadError!, error: true),
      ],
    );
  }

  Widget _segmenterControl() {
    final VideoSubtitleMossState? moss = _mossState;
    final ModelAssetProgress? progress = _mossDownload;
    final bool canDownload =
        moss != null && !moss.ready && moss.unavailableReason == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiSegmentedButton<VideoSubtitleSegmenterMode>(
          key: const ValueKey<String>('video-subtitle-ai-segmenter'),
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
        if (_mossProblem != null) ...<Widget>[
          const SizedBox(height: 8),
          _hint(
            videoSubtitleMossProblemText(_mossProblem!),
            key: const ValueKey<String>('video-subtitle-ai-moss-problem'),
            error: _segmenter == VideoSubtitleSegmenterMode.moss,
          ),
        ],
        if (moss != null && moss.ready) ...<Widget>[
          const SizedBox(height: 8),
          _hint(t.video_subtitle_ai_moss_ready),
        ],
        if (canDownload) ...<Widget>[
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FushiOutlinedButton.icon(
              key: const ValueKey<String>('video-subtitle-ai-moss-download'),
              icon: const FushiIcon(FushiIcons.download, size: 18),
              label: Text(
                t.video_subtitle_ai_moss_download(
                  size: FushiByteFormat.bytes(moss.remainingBytes),
                ),
              ),
              onPressed: progress == null && !_running ? _downloadMoss : null,
            ),
          ),
          if (progress != null) _downloadProgress(progress),
        ],
        if (_mossDownloadError != null) _hint(_mossDownloadError!, error: true),
      ],
    );
  }

  Widget _saveControl() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Row(
      children: <Widget>[
        Expanded(
          child: _hint(
            _saveBeside
                ? t.video_subtitle_save_beside_hint
                : t.video_subtitle_save_off_hint,
            key: ValueKey<String>(
              _saveBeside
                  ? 'video-subtitle-save-beside-hint'
                  : 'video-subtitle-save-off-hint',
            ),
          ),
        ),
        SizedBox(width: tokens.spacing.gap),
        KeyedSubtree(
          key: const ValueKey<String>('video-subtitle-save-beside'),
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

  Widget _proofreadControl() {
    final AiProviderConfig? provider = _service.proofreadProvider;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: _hint(
                _saveBeside
                    ? t.video_subtitle_ai_proofread_hint
                    : t.video_subtitle_transcribe_proofread_hint,
              ),
            ),
            SizedBox(width: tokens.spacing.gap),
            KeyedSubtree(
              key: const ValueKey<String>('video-subtitle-ai-proofread'),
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
        FushiAnimatedSize(
          duration: context.fushiMotion.spatialDefault.duration,
          curve: context.fushiMotion.spatialDefault.curve,
          alignment: Alignment.topCenter,
          child: !_proofread
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: <Widget>[
                      if (provider == null) ...<Widget>[
                        _hint(
                          t.video_subtitle_ai_no_provider,
                          key: const ValueKey<String>(
                            'video-subtitle-ai-no-provider',
                          ),
                          error: true,
                        ),
                        FushiFilledButton.tonalIcon(
                          key: const ValueKey<String>(
                            'video-subtitle-ai-open-settings',
                          ),
                          icon: const FushiIcon(FushiIcons.ai, size: 18),
                          label: Text(t.video_subtitle_ai_open_settings),
                          onPressed: () => unawaited(_openAiSettings()),
                        ),
                      ] else
                        _hint(
                          t.video_subtitle_ai_provider(
                            name: provider.name,
                            model: provider.model,
                          ),
                          key: const ValueKey<String>(
                            'video-subtitle-ai-provider',
                          ),
                        ),
                      // 费用预估只属于管线校对。
                      if (_saveBeside) _estimateLine(),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  /// 「AI 参考」：AI 校对会看的三样东西，不管校对开没开都列出来，各自能关。用不上的写明
  /// 原因：其它语言字幕与专名表只有管线（保存字幕文件）会用，画面要提供商收得了图。
  Widget _referenceControl() {
    final AiProviderConfig? provider = _service.proofreadProvider;
    final int? glossary = _glossaryEntries;
    final String? needsSave = _saveBeside
        ? null
        : t.video_subtitle_ai_reference_needs_save;
    final bool canChange = !_running;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: <Widget>[
        if (!_proofread) _hint(t.video_subtitle_ai_reference_off_hint),
        VideoSubtitleAiReferenceRow(
          switchKey: const ValueKey<String>('video-subtitle-ai-subtitles'),
          icon: FushiIcons.language,
          label: t.video_subtitle_studio_show_secondary,
          hint: _pinnedLanguages.isEmpty
              ? t.video_subtitle_ai_subtitles_hint
              : t.video_subtitle_ai_subtitles_hint_pinned(
                  languages: <String>[
                    for (final String code in _pinnedLanguages)
                      jimakuLanguageLabel(code),
                  ].join(' / '),
                ),
          note: needsSave,
          value: _otherSubtitles && _saveBeside,
          onChanged: canChange && _saveBeside
              ? (bool v) => unawaited(_setOtherSubtitles(v))
              : null,
        ),
        VideoSubtitleAiReferenceRow(
          switchKey: const ValueKey<String>('video-subtitle-ai-use-glossary'),
          icon: FushiIcons.dictionary,
          label: t.video_subtitle_glossary_title,
          hint: glossary == null
              ? t.video_subtitle_ai_glossary_hint
              : t.video_subtitle_ai_glossary_hint_count(n: glossary),
          note: needsSave,
          value: _useGlossary && _saveBeside,
          onChanged: canChange && _saveBeside
              ? (bool v) => unawaited(_setUseGlossary(v))
              : null,
          action: !_saveBeside
              ? null
              : Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    FushiPressScale(
                      child: FushiOutlinedButton.icon(
                        key: const ValueKey<String>(
                          'video-subtitle-ai-glossary',
                        ),
                        icon: const FushiIcon(FushiIcons.edit, size: 18),
                        label: Text(t.video_subtitle_ai_glossary_edit),
                        onPressed: () => unawaited(_openGlossary()),
                      ),
                    ),
                    // 没入库的文件 / 流 / 音乐没有可记选择的身份，不出。
                    if (canSelectVideoSubtitleGlossary(_target))
                      FushiPressScale(
                        child: FushiOutlinedButton.icon(
                          key: const ValueKey<String>(
                            'video-subtitle-ai-glossary-select',
                          ),
                          icon: const FushiIcon(
                            FushiIcons.checklist,
                            size: 18,
                          ),
                          label: Text(t.video_subtitle_glossary_select),
                          onPressed: () => unawaited(_selectGlossary()),
                        ),
                      ),
                  ],
                ),
        ),
        // 音乐没有画面。转录弹层的校对同样附画面，不看「保存字幕文件」。
        if (!_target.isMusic)
          VideoSubtitleAiReferenceRow(
            switchKey: const ValueKey<String>('video-subtitle-ai-frames'),
            icon: FushiIcons.image,
            label: t.video_subtitle_ai_frames_label,
            hint: t.video_subtitle_ai_frames_hint,
            note: _frames && provider != null && !provider.acceptsImages
                ? t.video_subtitle_ai_frames_unsupported
                : null,
            noteKey: const ValueKey<String>(
              'video-subtitle-ai-frames-unsupported',
            ),
            value: _frames,
            onChanged: canChange ? (bool v) => unawaited(_setFrames(v)) : null,
          ),
      ],
    );
  }

  Widget _estimateLine() {
    final AppVideoSubtitleCostEstimate? estimate = _estimate;
    if (estimate == null) {
      return _estimating
          ? const SizedBox(width: 160, child: FushiLinearProgressIndicator())
          : const SizedBox.shrink();
    }
    if (estimate.basis == AppVideoSubtitleEstimateBasis.nothing) {
      return _hint(t.video_subtitle_ai_estimate_nothing);
    }
    return _hint(
      t.video_subtitle_ai_estimate(
            requests: estimate.cost.batches,
            input: videoSubtitleTokenCount(estimate.cost.inputTokens),
            output: videoSubtitleTokenCount(estimate.cost.outputTokens),
          ) +
          (estimate.cost.frames > 0
              ? t.video_subtitle_ai_estimate_frames(count: estimate.cost.frames)
              : '') +
          (estimate.basis == AppVideoSubtitleEstimateBasis.duration
              ? t.video_subtitle_ai_estimate_by_duration
              : t.video_subtitle_ai_estimate_by_drafts),
      key: const ValueKey<String>('video-subtitle-ai-estimate'),
    );
  }

  // ── 任务卡 ──────────────────────────────────────────────────────────────

  static const List<VideoSubtitleStage> _shownStages = <VideoSubtitleStage>[
    VideoSubtitleStage.recognize,
    VideoSubtitleStage.glossary,
    VideoSubtitleStage.proofread,
    VideoSubtitleStage.consistency,
    VideoSubtitleStage.lyrics,
    VideoSubtitleStage.split,
    VideoSubtitleStage.export,
  ];

  /// 歌曲判定算在补歌词里（紧挨着，且都只在开 AI 时出现）。
  static int _stageRank(VideoSubtitleStage s) =>
      s == VideoSubtitleStage.songCheck
      ? VideoSubtitleStage.lyrics.index
      : s.index;

  Widget _jobCard(BuildContext context, AppVideoSubtitleJob job) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiCardTone tone = switch (job.status) {
      AppVideoSubtitleJobStatus.running => FushiCardTone.secondary,
      AppVideoSubtitleJobStatus.succeeded => FushiCardTone.primary,
      AppVideoSubtitleJobStatus.cancelled => FushiCardTone.neutral,
      AppVideoSubtitleJobStatus.pausedAiFailure ||
      AppVideoSubtitleJobStatus.glossaryInvalid ||
      AppVideoSubtitleJobStatus.failed => FushiCardTone.error,
    };
    final VideoSubtitleProgress? progress = job.progress;
    final int current = progress == null ? -1 : _stageRank(progress.stage);
    final bool aiStages = job.options.proofread;
    return FushiCard(
      key: const ValueKey<String>('video-subtitle-ai-job-card'),
      tone: tone,
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: <Widget>[
          Text(
            _statusLine(job),
            key: const ValueKey<String>('video-subtitle-ai-status'),
            style: context.fushiType.bodyMedium,
          ),
          if (job.isRunning) ...<Widget>[
            for (final VideoSubtitleStage stage in _shownStages)
              if (aiStages ||
                  (stage != VideoSubtitleStage.glossary &&
                      stage != VideoSubtitleStage.proofread &&
                      stage != VideoSubtitleStage.consistency &&
                      stage != VideoSubtitleStage.lyrics))
                _stageRow(stage, current),
            FushiLinearProgressIndicator(value: progress?.fraction),
          ],
          if (job.mossProblem != null &&
              job.status != AppVideoSubtitleJobStatus.running)
            _hint(videoSubtitleMossProblemText(job.mossProblem!)),
          if (_target.wholeSeason || job.result != null)
            for (final AppVideoSubtitleEpisodeProgress e in job.episodes)
              _episodeRow(job, e),
          if (job.status == AppVideoSubtitleJobStatus.succeeded &&
              job.result != null)
            _hint(_usageLine(job.result!.usage)),
          if (job.status == AppVideoSubtitleJobStatus.glossaryInvalid)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FushiFilledButton.tonalIcon(
                key: const ValueKey<String>('video-subtitle-ai-edit-candidate'),
                icon: const FushiIcon(FushiIcons.edit, size: 18),
                label: Text(t.video_subtitle_glossary_open),
                onPressed: () => unawaited(_openGlossary(useCandidate: true)),
              ),
            ),
          SizedBox(height: tokens.spacing.gap / 2),
        ],
      ),
    );
  }

  String _statusLine(AppVideoSubtitleJob job) => switch (job.status) {
    AppVideoSubtitleJobStatus.running =>
      job.cancelRequested
          ? t.video_subtitle_ai_status_cancelling
          : job.progress == null
          ? t.video_subtitle_ai_status_starting
          : videoSubtitleStageLabel(job.progress!.stage),
    // 音乐按曲目计（一个导出文件可登记 CUE 整轨的多首，复用已有导出也算）。
    AppVideoSubtitleJobStatus.succeeded when _target.isMusic =>
      t.music_subtitle_status_done(n: job.registeredBookUids.length),
    AppVideoSubtitleJobStatus.succeeded => t.video_subtitle_ai_status_done(
      n:
          job.result?.episodes
              .where((VideoSubtitleEpisodeResult r) => r.exported)
              .length ??
          0,
    ),
    AppVideoSubtitleJobStatus.cancelled => t.video_subtitle_ai_status_cancelled,
    AppVideoSubtitleJobStatus.pausedAiFailure =>
      t.video_subtitle_ai_status_paused(
        reason: videoSubtitleAiFailureText(job.aiFailure?.reason ?? ''),
      ),
    AppVideoSubtitleJobStatus.glossaryInvalid =>
      job.glossaryFailure?.problem == SubtitleGlossaryProblem.wrongWork
          ? t.video_subtitle_ai_status_glossary_wrong_work
          : t.video_subtitle_ai_status_glossary_conflicts,
    AppVideoSubtitleJobStatus.failed => t.video_subtitle_ai_status_failed(
      reason: job.errorMessage ?? '',
    ),
  };

  Widget _stageRow(VideoSubtitleStage stage, int current) {
    final int rank = _stageRank(stage);
    final IconData icon = rank < current
        ? FushiIcons.check
        : rank == current
        ? FushiIcons.play
        : FushiIcons.radioUnchecked;
    return Row(
      children: <Widget>[
        FushiIcon(icon, size: 16),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            videoSubtitleStageLabel(stage),
            style: rank == current
                ? context.fushiType.titleSmallEmphasized
                : context.fushiType.bodySmall,
          ),
        ),
      ],
    );
  }

  Widget _episodeRow(
    AppVideoSubtitleJob job,
    AppVideoSubtitleEpisodeProgress e,
  ) {
    final VideoSubtitleEpisodeResult? result = e.result;
    final String state = result != null
        ? videoSubtitleEpisodeStatusLabel(
            result,
            language: job.options.language,
          )
        : _existing.contains(e.episode.videoPath)
        ? videoSubtitleSkippedExistingLabel(job.options.language)
        : e.stage != null
        ? videoSubtitleStageLabel(e.stage!)
        : t.video_subtitle_ai_episode_pending;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: Text(
            e.episode.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.fushiType.bodySmall,
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            state,
            textAlign: TextAlign.end,
            style: context.fushiType.bodySmall,
          ),
        ),
      ],
    );
  }

  String _usageLine(SubtitleAiUsageTally usage) {
    final String line = t.video_subtitle_ai_usage(
      input: videoSubtitleTokenCount(
        usage.inputTokens + usage.cacheReadTokens + usage.cacheWriteTokens,
      ),
      output: videoSubtitleTokenCount(usage.outputTokens),
      calls: usage.calls,
    );
    // 没带用量的调用不能当 0 计（spec 第 9 节）：单独说明有多少次未知。
    return usage.hasUnknown
        ? '$line ${t.video_subtitle_ai_usage_unknown(n: usage.callsWithoutUsage)}'
        : line;
  }

  List<Widget> _footerButtons(BuildContext context) {
    final AppVideoSubtitleJob? job = _job;
    final bool modelReady = _cloud
        ? _service.settings.cloudTranscriptionProvider != null
        : _modelReady ?? false;
    final bool providerMissing =
        _proofread && _service.proofreadProvider == null;
    final List<Widget> buttons = <Widget>[
      // 嵌在工作台里时没有自己的路由可关：这里 pop 掉的会是整个工作台。
      if (!widget.embedded)
        FushiTextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(_running ? t.video_subtitle_ai_hide : t.dialog_close),
        ),
    ];
    if (!_saveBeside) {
      // 识别模型由转录弹层自己查 / 下，这里不看 modelReady。
      buttons.add(
        FushiPressScale(
          child: FushiFilledButton.icon(
            key: const ValueKey<String>('video-subtitle-transcribe-start'),
            icon: const FushiIcon(FushiIcons.play, size: 18),
            label: Text(t.video_subtitle_ai_start),
            onPressed: providerMissing || _running
                ? null
                : () => unawaited(_transcribeInApp()),
          ),
        ),
      );
      return buttons;
    }
    final bool canStart = modelReady && !providerMissing && !_running;
    if (job != null && job.isRunning) {
      buttons.add(
        FushiFilledButton.icon(
          key: const ValueKey<String>('video-subtitle-ai-cancel'),
          icon: const FushiIcon(FushiIcons.stop, size: 18),
          label: Text(t.cancel),
          onPressed: job.cancelRequested ? null : job.cancel,
        ),
      );
      return buttons;
    }
    // 已成功：缓存里各集都有 final.json，再跑只是原样重导出，不给按钮。
    if (job?.status == AppVideoSubtitleJobStatus.succeeded) return buttons;
    final bool resumable =
        job != null &&
        (job.status == AppVideoSubtitleJobStatus.pausedAiFailure ||
            job.status == AppVideoSubtitleJobStatus.glossaryInvalid ||
            job.status == AppVideoSubtitleJobStatus.cancelled ||
            job.status == AppVideoSubtitleJobStatus.failed);
    buttons.add(
      FushiPressScale(
        child: FushiFilledButton.icon(
          key: ValueKey<String>(
            resumable ? 'video-subtitle-ai-resume' : 'video-subtitle-ai-start',
          ),
          icon: FushiIcon(
            resumable ? FushiIcons.refresh : FushiIcons.play,
            size: 18,
          ),
          label: Text(
            resumable ? t.video_subtitle_ai_resume : t.video_subtitle_ai_start,
          ),
          onPressed: canStart ? _start : null,
        ),
      ),
    );
    return buttons;
  }
}
