/// 「制作有声书」工作台：选声音 / 章节 / 校对 / 发音词典 → 排进制作队列；
/// 看本书最近一个任务的进度与校对结果，勾选被标出的句子重新生成。
///
/// 句序必须与制作流程同一口径，计划一律经 [buildStudioPlan] 构建。
library;

import 'dart:async';
import 'dart:io' show Directory, File, IOException;
import 'dart:math' as math;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart' show AiChatFailure;
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_avatar.dart';
import 'package:fushi_engine/tts/cast/cast_line_direction.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/cast/cast_name_referent_pass.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/providers/openai_compatible_tts_provider.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_audio_cache.dart';
import 'package:fushi_engine/tts/tts_direction.dart';
import 'package:fushi_engine/tts/tts_pronunciation.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:fushi_engine/tts/tts_reject_split.dart';
import 'package:fushi/src/media/playback/clip_audio_player.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/ai/ai_failure_text.dart';
import 'package:fushi/src/asr_host/asr_host.dart' show isAsrSupported;
import 'package:fushi/src/focus/fushi_focus_scroll.dart';
import 'package:fushi/src/media/audiobook/tts/cast/cast_substitutions_page.dart';
import 'package:fushi/src/media/audiobook/tts/cast/series_cast_resolver.dart';
import 'package:fushi/src/media/audiobook/package/audiobook_package_export_section.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_ai_editing.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audiobook_m4b_export_section.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotate_tasks.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotator.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_avatar_picker.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_avatars.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_lines_page.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_name_referents.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_unvoiced.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_run.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_voices.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_actions.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_chapter_audio.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_layout.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_rate_limit_panel.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_text.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_unvoiced_backfill.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_unvoiced_page.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/media/audiobook/tts/irodori_voice_packs.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_text_rules_page.dart';
import 'package:fushi/src/media/audiobook/tts/tts_ui_text.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_choice.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_settings_page.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_preview.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/crop_image_dialog_page.dart'
    show discardCroppedImage, showCropImageDialog;
import 'package:fushi/src/pages/implementations/ai_settings_route.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/settings/settings_schema_widgets.dart'
    show SettingsSectionFooter;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/engine_listenable.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/gallery_image_picker.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';

export 'package:fushi/src/media/audiobook/tts/studio/tts_studio_text.dart';

Future<void> openTtsStudioPage(
  BuildContext context, {
  required AppModel appModel,
  required String bookKey,
}) async {
  final NavigatorState navigator = Navigator.of(context);
  await TtsServices.of(appModel.prefsRepo).seedBuiltinVoiceIfUnset();
  await navigator.push<void>(
    MaterialPageRoute<void>(
      builder: (_) => TtsStudioPage(appModel: appModel, bookKey: bookKey),
    ),
  );
}

class TtsStudioPage extends StatefulWidget {
  const TtsStudioPage({
    required this.appModel,
    required this.bookKey,
    super.key,
  });

  final AppModel appModel;
  final String bookKey;

  @override
  State<TtsStudioPage> createState() => _TtsStudioPageState();
}

class _TtsStudioPageState extends State<TtsStudioPage>
    with StateResourceScope<TtsStudioPage> {
  late final TtsServices _tts = TtsServices.of(widget.appModel.prefsRepo);
  late final TtsRenderQueue _queue = ttsRenderQueueFor(widget.appModel);

  // 制作侧的声音 = 声音预设 + 声音包（选角、默认声音都能指到声音包的某组参考音频）。
  late List<TtsVoicePreset> _presets = ttsProductionPresets(
    _tts,
    widget.appModel,
  );
  late final TtsStudioVoiceSelection _voice;
  String? get _presetId => _voice.id;

  ({EpubBookRow row, EpubBook book})? _loaded;
  bool _bookMissing = false;

  /// 这本书现有的有声书（制作出来的按章认，见 `tts_chapter_set.dart`）。
  TtsExistingAudiobook _existing = const TtsExistingAudiobook.none();

  /// 各章的音频状态（只有制作出来的有声书才按章算）；[_audioStatesGeneration] 丢掉
  /// 过时的结果。
  Map<int, TtsChapterAudioState> _audioStates =
      const <int, TtsChapterAudioState>{};
  int _audioStatesGeneration = 0;

  /// 本机 ffmpeg 能不能量响度（打开制作台时查一次）。
  late final Future<bool> _loudnormAvailable = ttsStudioLoudnormAvailable()
      .catchError((Object _) => false);

  bool get _hasAudiobook => _existing.kind != TtsExistingAudiobookKind.none;

  /// 这次制作会原样保留的、已有音频的章数（没选的那些）。
  int get _keptCount => ttsChaptersKeptByRun(_existing, _selected).length;

  TtsBookPlan? _plan;
  List<TtsStudioChapter> _chapters = const <TtsStudioChapter>[];
  bool _planning = false;
  bool _planFailed = false;
  int _planGeneration = 0;

  /// 选中的章（spine 下标）。
  Set<int> _selected = <int>{};
  bool _selectionTouched = false;

  late bool _verify = isAsrSupported;
  bool _starting = false;

  /// 文本处理规则（与设置页同一份）变了：发音词典 / 合成前替换改了合成文本，重建计划。

  /// 在线声音的限流参数（沿用本书上一次任务的选择）：null = 声音预设自己的并发。
  int? _onlineConcurrency;
  int _sentenceGapMs = 0;
  TtsRateLimitAction _rateLimitAction = TtsRateLimitAction.waitRetry;

  /// 章节分组头（「只做选中的章节」滚到这里）。
  final GlobalKey _chaptersHeaderKey = GlobalKey();

  /// 校对结果里勾选重新生成的句序；随任务 id 换掉。
  final Set<int> _regenSelected = <int>{};
  String? _regenJobId;

  ClipAudioPlayer? _previewPlayer;
  StreamSubscription<PlayerState>? _previewSub;
  TtsCancelToken? _previewCancel;
  VoidCallback? _previewUnpin;

  /// 正在取音频（合成 / 读缓存）的句序。
  int? _previewing;

  /// 选角表（多声优）。标注进行中不许手改（标注结果整份换回来会盖掉手改）。
  TtsCast _cast = TtsCast();
  bool _annotating = false;

  /// 手改选角表 / 系列被锁住：本页在标注，或按系列跑正在跑（它会改盘上的选角表与
  /// 系列档案，跑完后重读）。
  bool get _castLocked =>
      _annotating || _resolvingReferents || (_seriesRun?.running ?? false);

  /// 正在判定「几个角色共用的名字写法」指的是谁（见 `tts_cast_name_referents.dart`）。
  bool _resolvingReferents = false;

  // [_pendingNameReferents] 的缓存：按选角表 / 系列档案 / 计划对象认，换了才重算
  // （整本书逐句过一遍匹配，不能每次 build 都算）。
  TtsCast? _referentCountCast;
  SeriesCastProfile? _referentCountSeries;
  TtsBookPlan? _referentCountPlan;
  int _referentCount = 0;

  /// 还没判定指的是谁的句子数（系列替换表里没有共用写法时为 0）。
  int get _pendingNameReferents {
    final TtsBookPlan? plan = _plan;
    final SeriesCastProfile? series = _series;
    if (plan == null || series == null) return 0;
    if (!identical(_referentCountCast, _cast) ||
        !identical(_referentCountSeries, series) ||
        !identical(_referentCountPlan, plan)) {
      _referentCountCast = _cast;
      _referentCountSeries = series;
      _referentCountPlan = plan;
      _referentCount = ttsPendingNameReferentCount(
        cast: _cast,
        plan: plan,
        table: series.substitutions,
        roster: series.roster,
      );
    }
    return _referentCount;
  }

  /// 让 AI 判定这些句子里的名字指的是谁，记进选角表；之后制作时按它挑读法（念的文字
  /// 变了的章缓存键跟着变，下次生成重做）。
  Future<void> _resolveNameReferents() async {
    final TtsBookPlan? plan = _plan;
    final SeriesCastProfile? series = _series;
    if (plan == null || series == null || _castLocked) return;
    final ({CastNameReferentAsk ask, void Function() close})? asker =
        ttsCastNameReferentAsk(widget.appModel);
    if (asker == null) {
      FushiToast.show(msg: t.audiobook_studio_cast_no_ai);
      return;
    }
    setState(() => _resolvingReferents = true);
    String message;
    try {
      final CastNameReferentSummary done = await runTtsCastAiEdit(
        widget.bookKey,
        () async => runTtsCastNameReferents(
          settings: await SettingMap.load(),
          cast: _cast,
          plan: plan,
          table: series.substitutions,
          roster: series.roster,
          ask: asker.ask,
          commit: _updateCast,
        ),
      );
      message = done.failure == null
          ? t.tts_name_referents_done(
              resolved: done.resolved,
              asked: done.asked,
            )
          : t.tts_name_referents_failed(code: done.failure!);
    } on TtsCastEditBlocked catch (e) {
      message = ttsCastAnnotateFailureText(TtsCastAnnotateFailure(e.code))!;
    } on AiChatFailure catch (e) {
      message = t.tts_name_referents_failed(code: aiFailureText(e.message));
    } on FormatException {
      message = t.tts_name_referents_failed(code: 'invalid_setting_map');
    } on IOException {
      message = t.tts_name_referents_failed(code: 'io_error');
    } finally {
      asker.close();
    }
    if (!mounted) return;
    setState(() {
      _resolvingReferents = false;
      _referentCountCast = null;
    });
    FushiToast.show(msg: message);
    unawaited(_refreshAudioStates());
  }

  /// 全应用的标注任务表（命令行 / AI 助手起的标注也在里面）。
  late final TtsCastAnnotateTasks _annotateTasks = ttsCastAnnotateTasksFor(
    widget.appModel,
  );

  /// 本页显示进度的那一次标注；[_ownsAnnotation] = 是本页起的（离开本页时停掉；别处起的
  /// 照跑）。
  TtsCastAnnotateTask? _annotateTask;
  bool _ownsAnnotation = false;
  bool get _annotateCancelled => _annotateTask?.cancelRequested ?? false;
  int _annotateDone = 0;
  int _annotateTotal = 0;
  String? _annotateFailureCode;
  String? _annotateFailureText;

  /// 标注阶段（`roster` / `lines`）；标注器不报阶段时为 null。
  String? _annotatePhase;

  /// 本书所属系列的档案（角色表 + 系列声音）；不属于任何系列时为 null。
  SeriesCastProfile? _series;

  /// 给角色选声音写到系列还是只写本书（有系列时默认写系列）。
  TtsVoiceScope _voiceScope = TtsVoiceScope.series;

  /// 本书的按系列跑（正在跑或刚跑完）。
  TtsSeriesRun? _seriesRun;

  /// 未配音账本里的句数；[_unvoicedSyncKey] 记上次按哪个任务状态重读过。
  int _unvoicedCount = 0;
  String? _unvoicedSyncKey;

  /// 成品选项：沿用本书上一次任务的选择。
  TtsPausePreset _pause = TtsPausePreset.standard;
  bool _loudness = true;
  bool _opus = false;

  /// 当前显示的步骤：本书已有任务时直接落到「结果」，否则从「内容」开始。
  late TtsStudioStep _step = _queue.latestFor(widget.bookKey) == null
      ? TtsStudioStep.content
      : TtsStudioStep.result;

  @override
  void initState() {
    super.initState();
    final TtsStudioRenderOptions last = TtsStudioRenderOptions.fromLastJob(
      _queue.latestFor(widget.bookKey),
    );
    _pause = last.pause;
    _loudness = last.normalizeLoudness;
    _opus = last.opus;
    _onlineConcurrency = last.onlineConcurrency;
    _sentenceGapMs = last.sentenceGapMs;
    _rateLimitAction = last.rateLimitAction;
    _voice = TtsStudioVoiceSelection(
      presets: _presets,
      preferredPresetId: _queue.latestFor(widget.bookKey)?.presetId,
      activePresetId: _tts.store.activePreset()?.id,
    );
    // 声音设置页的增删改与撤销（撤销的提示条在本页底部也点得到）都从这里跟上。
    ownSubscription(_tts.store.changes.listen((_) => _reloadPresets()));
    ownSubscription(
      _tts.textRules.changes.listen((TtsTextRuleKind kind) {
        if (kind == TtsTextRuleKind.postRecognition || !mounted) return;
        unawaited(_rebuildPlan());
      }),
    );
    listenTo(_annotateTasks, _adoptRunningAnnotation);
    ownSubscription(
      ttsCastExternalEdits.listen((_) {
        // 标注中的重读由标注收尾做。
        if (mounted && !_annotating) unawaited(_reloadCast());
      }),
    );
    unawaited(_loadBook());
  }

  @override
  void dispose() {
    if (_ownsAnnotation) _cancelAnnotate();
    _previewCancel?.cancel();
    unawaited(_releasePreview());
    super.dispose();
  }

  TtsVoicePreset? get _preset =>
      _presets.where((TtsVoicePreset p) => p.id == _presetId).firstOrNull;

  TtsProviderDescriptor? get _descriptor {
    final TtsVoicePreset? preset = _preset;
    return preset == null ? null : _tts.productionDescriptor(preset.providerId);
  }

  bool get _voiceUsable {
    final TtsVoicePreset? preset = _preset;
    return preset != null && ttsVoiceCheck(_tts, preset).usable;
  }

  void _reloadPresets() {
    final List<TtsVoicePreset> presets = ttsProductionPresets(
      _tts,
      widget.appModel,
    );
    final bool voiceChanged = _voice.resolve(
      presets: presets,
      activePresetId: _tts.store.activePreset()?.id,
    );
    setState(() => _presets = presets);
    if (voiceChanged) unawaited(_refreshAudioStates());
  }

  Future<void> _loadBook() async {
    final FushiDatabase db = widget.appModel.database;
    final ({EpubBookRow row, EpubBook book})? loaded = await loadEpubForStudio(
      db,
      widget.bookKey,
    );
    final TtsExistingAudiobook existing = await _readExisting();
    final TtsCastBundle bundle = await _loadCastBundle();
    final int unvoiced = await _loadUnvoicedCount();
    if (!mounted) return;
    final TtsSeriesRun? run = activeTtsSeriesRun;
    setState(() {
      _cast = bundle.cast;
      _series = bundle.series;
      _unvoicedCount = unvoiced;
      if (run != null && run.seriesKey == bundle.series?.seriesKey) {
        _seriesRun = run;
      }
      _loaded = loaded;
      _bookMissing = loaded == null;
      _existing = existing;
      if (_queue.latestFor(widget.bookKey) == null && existing.isGenerated) {
        _adoptOptions(existing);
      }
    });
    _adoptRunningAnnotation();
    unawaited(_loadVolumes());
    await _rebuildPlan();
  }

  /// 没有任务记录（成品是从别的设备装来的）：默认声音与成品选项从现有的章里取。
  void _adoptOptions(TtsExistingAudiobook existing) {
    final TtsStudioRenderOptions last = TtsStudioRenderOptions.forBook(
      null,
      existing,
    );
    _pause = last.pause;
    _loudness = last.normalizeLoudness;
    _opus = last.opus;
    final String? preset = ttsStudioLastPresetId(null, existing);
    if (_presets.any((TtsVoicePreset p) => p.id == preset)) {
      _voice.pick(preset!);
    }
  }

  /// 读这本书现有的有声书（与 `tts.studio.*` 操作同一个判据）。
  Future<TtsExistingAudiobook> _readExisting() =>
      readTtsStudioExistingAudiobook(widget.appModel.database, widget.bookKey);

  /// 任务做完后重读现有有声书与各章状态；用户没动过选择时按新的状态重选默认章。
  Future<void> _reloadExisting() async {
    final TtsExistingAudiobook existing = await _readExisting();
    if (!mounted) return;
    setState(() {
      _existing = existing;
      if (!_selectionTouched && _chapters.isNotEmpty) {
        _selected = ttsStudioDefaultSelection(
          sections: <int>[
            for (final TtsStudioChapter c in _chapters) c.section,
          ],
          existing: existing,
        );
      }
    });
    await _refreshAudioStates();
  }

  /// 按现在的计划 / 默认声音 / 停顿 / 响度 / 选角表重算各章的音频状态。
  Future<void> _refreshAudioStates() async {
    final TtsBookPlan? plan = _plan;
    final String? presetId = _presetId;
    final int generation = ++_audioStatesGeneration;
    if (plan == null || presetId == null || !_existing.isGenerated) {
      if (_audioStates.isNotEmpty) {
        setState(() => _audioStates = const <int, TtsChapterAudioState>{});
      }
      return;
    }
    try {
      final Map<int, TtsChapterAudioState> states =
          await loadTtsStudioChapterStates(
            appModel: widget.appModel,
            tts: _tts,
            existing: _existing,
            basePlan: plan,
            bundle: (cast: _cast, series: _series),
            defaultPresetId: presetId,
            pause: _pause,
            normalizeLoudness: _loudness,
            loudnormAvailable: await _loudnormAvailable,
          );
      if (!mounted || generation != _audioStatesGeneration) return;
      setState(() => _audioStates = states);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('TtsStudio.chapterStates', e, stack);
    }
  }

  Future<void> _rebuildPlan() async {
    final ({EpubBookRow row, EpubBook book})? loaded = _loaded;
    if (loaded == null) return;
    final int generation = ++_planGeneration;
    setState(() {
      _planning = true;
      _planFailed = false;
    });
    try {
      final TtsBookPlan plan = await buildStudioPlan(loaded.book, _tts);
      if (!mounted || generation != _planGeneration) return;
      final List<TtsStudioChapter> chapters = ttsStudioChapters(
        loaded.book,
        plan,
      );
      final Set<int> sections = <int>{
        for (final TtsStudioChapter c in chapters) c.section,
      };
      setState(() {
        _plan = plan;
        _chapters = chapters;
        // 没动过选择时：已有制作出来的章就只选还没有音频的章，否则全选。
        _selected = _selectionTouched
            ? _selected.intersection(sections)
            : ttsStudioDefaultSelection(
                sections: sections,
                existing: _existing,
              );
        _planning = false;
      });
      unawaited(_refreshAudioStates());
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('TtsStudio.buildPlan', e, stack);
      if (!mounted || generation != _planGeneration) return;
      setState(() {
        _planning = false;
        _planFailed = true;
      });
    }
  }

  /// 系列名与书名：同名的声音分组在选择弹窗里排最前。
  List<String?> get _workTitles => <String?>[_series?.title, _bookTitle];

  /// 声音选择弹窗的候选（声音预设 + 声音包）。
  List<FushiChoiceOption<String>> get _voiceOptions =>
      <FushiChoiceOption<String>>[
        for (final TtsVoicePreset p in _presets)
          ttsVoiceChoiceOption<String>(
            p,
            value: p.id,
            subtitle: ttsProviderLabel(p.providerId),
          ),
      ];

  /// 声音选择弹窗里的「添加声音」：加完重读清单，返回仍在清单里的新声音 id。
  Future<String?> _addVoice() async {
    final String? id = await addTtsVoiceFromPicker(context, _tts);
    if (!mounted) return null;
    _reloadPresets();
    return id != null && _presets.any((TtsVoicePreset p) => p.id == id)
        ? id
        : null;
  }

  Future<void> _pickPreset() async {
    final String? picked = await showTtsVoicePickDialog(
      context: context,
      previewSource: (services: _tts, presets: _presets),
      title: t.audiobook_studio_voice,
      selected: _presetId,
      options: _voiceOptions,
      workTitles: _workTitles,
      onAdd: _addVoice,
    );
    if (picked == null || !mounted) return;
    setState(() => _voice.pick(picked));
    unawaited(_refreshAudioStates());
  }

  Future<void> _openVoiceSettings() async {
    await openTtsVoiceSettingsPage(context, _tts);
    if (mounted) _reloadPresets();
  }

  void _toggleSection(int section) {
    setState(() {
      _selectionTouched = true;
      if (!_selected.remove(section)) _selected.add(section);
    });
  }

  void _selectAll(bool all) {
    setState(() {
      _selectionTouched = true;
      _selected = all
          ? <int>{for (final TtsStudioChapter c in _chapters) c.section}
          : <int>{};
    });
  }

  Future<void> _start() async {
    final TtsVoicePreset? preset = _preset;
    final ({EpubBookRow row, EpubBook book})? loaded = _loaded;
    if (preset == null || loaded == null || _selected.isEmpty) return;
    // 只有导入的有声书会被整组替换；制作出来的有声书只换这次做的章（其余保留，
    // 见 [ttsChaptersKeptByRun]，制作步骤里有提示）。
    if (_existing.kind == TtsExistingAudiobookKind.imported) {
      final bool confirmed = await showFushiConfirmDialog(
        context: context,
        title: t.audiobook_studio_title,
        message: t.audiobook_studio_replace_warning,
        confirmLabel: t.audiobook_studio_start,
        icon: FushiIcons.warning,
      );
      if (!confirmed || !mounted) return;
    }
    setState(() => _starting = true);
    try {
      await enqueueTtsStudioRender(
        queue: _queue,
        bookKey: widget.bookKey,
        title: ttsStudioBookTitle(loaded.row, loaded.book),
        voice: ttsVoiceCheck(_tts, preset),
        chapters: _chapters,
        selected: _selected,
        verify: _verify,
        verifySupported: isAsrSupported,
        options: TtsStudioRenderOptions(
          opus: _opus,
          pause: _pause,
          normalizeLoudness: _loudness,
          onlineConcurrency: _onlineConcurrency,
          sentenceGapMs: _sentenceGapMs,
          rateLimitAction: _rateLimitAction,
        ),
      );
      // 排进队列后切到「结果」看进度。
      if (mounted) setState(() => _step = TtsStudioStep.result);
    } on TtsStudioStartRejected catch (e) {
      // 开始按钮已按同一组条件置灰，走到这里是状态在按下前一刻变了（别处排了任务、
      // 声音被删掉……）。
      FushiToast.show(
        msg: ttsRenderFailureText(e.code == 'rejected' ? e.detail : e.code),
      );
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _regenerate(TtsRenderJob job) async {
    if (_regenSelected.isEmpty) return;
    await _reseedSelected();
    final TtsBookPlan? plan = _plan;
    // 只重做含这些句子的章，其余章入库时原样保留（合并）。
    final List<int> sections = plan == null
        ? job.sections
        : ttsSectionsOfSentences(plan.sentences, _regenSelected);
    try {
      await _queue.enqueue(
        bookKey: job.bookKey,
        title: job.title,
        presetId: job.presetId,
        sections: sections,
        verify: job.verify,
        regenerate: _regenSelected.toList()..sort(),
        pausePreset: job.pausePreset,
        opus: _opus,
        normalizeLoudness: job.normalizeLoudness,
        onlineConcurrency: job.onlineConcurrency,
        sentenceGapMs: job.sentenceGapMs,
        rateLimitAction: job.rateLimitAction,
      );
    } on TtsRenderRejected catch (e) {
      FushiToast.show(msg: ttsRenderFailureText(e.reason));
    }
  }

  /// 单句重生成 = 换种子重录（设计 §6）：给选中的句写下新种子。支持种子的引擎按新
  /// 种子算缓存键、自然重合成；不支持的照旧靠任务开始时丢掉这些句的缓存。走串行
  /// 读-改-写（[TtsCastStore.update]），只动这几句的种子，不覆盖并发的标注 / 补回。
  Future<void> _reseedSelected() async {
    final TtsBookPlan? plan = _plan;
    if (plan == null) return;
    final math.Random random = math.Random();
    final List<({int section, int matchStart, int seed})> seeds =
        <({int section, int matchStart, int seed})>[
          for (final int index in _regenSelected)
            if (index >= 0 && index < plan.length)
              (
                section: plan.sentences[index].section,
                matchStart: plan.sentences[index].matchStart,
                seed: random.nextInt(CastLineLimits.maxSeed),
              ),
        ];
    if (seeds.isEmpty) return;
    await _updateCast((TtsCast fresh) {
      for (final ({int section, int matchStart, int seed}) s in seeds) {
        fresh.setLineSeed(s.section, s.matchStart, s.seed);
      }
    }, logSource: 'TtsStudio.reseed');
  }

  /// 读不出的选角表 / 系列档案按空处理（记日志），不挡制作台其它功能。
  Future<TtsCastBundle> _loadCastBundle() async {
    try {
      return await loadTtsCastBundle(widget.appModel, widget.bookKey);
    } catch (e, stack) {
      ErrorLogService.instance.log('TtsStudio.loadCast', e, stack);
      return (cast: TtsCast(), series: null);
    }
  }

  /// 从盘上重读选角表与系列档案（标注 / 补回 / 按系列跑在别处改过它们）。
  Future<void> _reloadCast() async {
    final TtsCastBundle bundle = await _loadCastBundle();
    final int unvoiced = await _loadUnvoicedCount();
    if (!mounted) return;
    setState(() {
      _cast = bundle.cast;
      _series = bundle.series;
      _unvoicedCount = unvoiced;
    });
    unawaited(_loadVolumes());
    unawaited(_refreshAudioStates());
  }

  Future<int> _loadUnvoicedCount() async {
    try {
      return (await ttsVoicingStoreFor(
        widget.appModel,
      ).load(widget.bookKey)).length;
    } catch (e, stack) {
      ErrorLogService.instance.log('TtsStudio.loadVoicing', e, stack);
      return 0;
    }
  }

  /// 改系列档案：[edit] 已经改过本页的拷贝（界面即时反映），这里在最新的档案上再做
  /// 一次（[SeriesCastStore.update] 串行读-改-写：按系列跑 / 漫画制作台 / AI 标注同时
  /// 写入时谁也不覆盖谁），再换上存盘后的档案。
  Future<void> _updateSeries(
    void Function(SeriesCastProfile series) edit,
  ) async {
    final SeriesCastProfile? series = _series;
    if (series == null) return;
    try {
      final SeriesCastProfile fresh = await seriesCastStoreFor(
        widget.appModel,
      ).update(series.seriesKey, edit);
      if (fresh.title.isEmpty) fresh.title = series.title;
      if (!mounted || _series?.seriesKey != fresh.seriesKey) return;
      setState(() {
        _series = fresh;
        _cast.series = fresh.voices;
      });
    } catch (e, stack) {
      ErrorLogService.instance.log('TtsStudio.saveSeries', e, stack);
      FushiToast.show(msg: t.audiobook_studio_failure_internal);
    }
  }

  /// 改选角表：在最新落盘的选角表上做 [edit]（[TtsCastStore.update] 串行
  /// 读-改-写：后台补回 / 标注同时写入时谁也不覆盖谁），再换上存盘后的选角表。
  Future<TtsCast?> _updateCast(
    void Function(TtsCast cast) edit, {
    String logSource = 'TtsStudio.saveCast',
  }) async {
    try {
      final TtsCast fresh = await ttsCastStoreFor(
        widget.appModel,
      ).update(widget.bookKey, edit);
      fresh.series = _series?.voices ?? _cast.series;
      if (mounted) setState(() => _cast = fresh);
      return fresh;
    } catch (e, stack) {
      ErrorLogService.instance.log(logSource, e, stack);
      FushiToast.show(msg: t.audiobook_studio_failure_internal);
      return null;
    }
  }

  /// 默认声音或任一角色的声音走在线服务。
  bool get _usesOnlineVoice => ttsStudioOnlineVoices(
    ids: ttsStudioRenderVoiceIds(
      defaultPresetId: _presetId,
      cast: _cast,
      series: _series,
    ),
    presets: _presets,
    check: (TtsVoicePreset p) => ttsVoiceCheck(_tts, p),
  ).isNotEmpty;

  /// 取消正在跑的标注（没有在跑时无事发生）。
  void _cancelAnnotate() => _annotateTasks.cancel(widget.bookKey);

  /// 别处（命令行 / AI 助手）给本书起了标注：接上它显示进度并锁住手改。按系列跑的标注由
  /// 系列分组自己显示。
  void _adoptRunningAnnotation() {
    final TtsCastAnnotateTask? running = _annotateTasks.runningFor(
      widget.bookKey,
    );
    if (!mounted ||
        running == null ||
        _annotating ||
        (_seriesRun?.running ?? false)) {
      return;
    }
    unawaited(_followAnnotation(running));
  }

  Future<void> _annotate({required bool again}) async {
    final TtsBookPlan? plan = _plan;
    if (plan == null || _selected.isEmpty || _castLocked) return;
    if (again) {
      final bool confirmed = await showFushiConfirmDialog(
        context: context,
        title: t.audiobook_studio_cast_reannotate,
        message: t.audiobook_studio_cast_reannotate_confirm,
        confirmLabel: t.audiobook_studio_cast_reannotate,
        icon: FushiIcons.refresh,
      );
      if (!confirmed || !mounted) return;
    }
    try {
      // 先记下归属再起：任务表通知时 [_adoptRunningAnnotation] 会接上它。
      _ownsAnnotation = true;
      _annotateTasks.start(
        TtsCastAnnotateRequest(
          bookKey: widget.bookKey,
          plan: plan,
          sections: Set<int>.of(_selected),
          again: again,
        ),
      );
    } on TtsCastEditBlocked catch (e) {
      _ownsAnnotation = false;
      setState(() {
        _annotateFailureCode = e.code;
        _annotateFailureText = ttsCastAnnotateFailureText(
          TtsCastAnnotateFailure(e.code),
        );
      });
    }
  }

  /// 跟着 [task] 显示进度，结束后从盘上取回选角表。
  Future<void> _followAnnotation(TtsCastAnnotateTask task) async {
    void onProgress() {
      if (!mounted) return;
      setState(() {
        _annotatePhase = task.phase;
        _annotateDone = task.done;
        _annotateTotal = task.total;
      });
    }

    _annotateTask = task;
    setState(() {
      _annotating = true;
      _annotatePhase = task.phase;
      _annotateDone = task.done;
      _annotateTotal = task.total;
      _annotateFailureCode = null;
      _annotateFailureText = null;
    });
    task.addListener(onProgress);
    await task.finished;
    task.removeListener(onProgress);
    _ownsAnnotation = false;
    if (task.failure case final TtsCastAnnotateFailure failure) {
      _annotateFailureCode = failure.code;
      _annotateFailureText = ttsCastAnnotateFailureText(failure);
    }
    // 失败 / 取消时已标完的章已经落盘：从盘上取回，不丢进度。系列角色表也在标注
    // 后学过新角色，一起重读。
    final TtsCastBundle bundle = await _loadCastBundle();
    if (!mounted) return;
    setState(() {
      _cast = bundle.cast;
      _series = bundle.series;
      _annotating = false;
    });
    // 收尾重读期间别处可能又起了一次。
    _adoptRunningAnnotation();
  }

  String _voiceLabel(String? presetId) {
    if (presetId == null) return t.audiobook_studio_cast_default_voice;
    final TtsVoicePreset? preset = _presets
        .where((TtsVoicePreset p) => p.id == presetId)
        .firstOrNull;
    return preset == null
        ? t.audiobook_studio_failure_voice_missing
        : ttsVoiceDisplayName(preset);
  }

  /// 角色的声音（本书 → 系列），继承自系列的标出来。
  String _speakerVoiceLabel(String speaker) {
    final String label = _voiceLabel(_cast.voiceOf(speaker));
    return _cast.voiceInherited(speaker)
        ? t.audiobook_studio_cast_voice_inherited(voice: label)
        : label;
  }

  Future<void> _pickCastVoice(String speaker) async {
    final String? picked = await showTtsVoicePickDialog(
      context: context,
      previewSource: (services: _tts, presets: _presets),
      title: ttsCastSpeakerLabel(speaker),
      workTitles: _workTitles,
      onAdd: _addVoice,
      message: _series == null
          ? null
          : '${t.audiobook_studio_voice_scope}: ${_voiceScope == TtsVoiceScope.series ? t.audiobook_studio_voice_scope_series : t.audiobook_studio_voice_scope_book}',
      selected: _cast.voiceOf(speaker) ?? '',
      options: <FushiChoiceOption<String>>[
        FushiChoiceOption<String>(
          value: '',
          label: t.audiobook_studio_cast_default_voice,
          subtitle: _preset == null ? null : ttsVoiceDisplayName(_preset!),
          pinned: true,
        ),
        ..._voiceOptions,
      ],
    );
    if (picked == null || !mounted || _castLocked) return;
    final String? presetId = picked.isEmpty ? null : picked;
    final SeriesCastProfile? series = _series;
    final TtsVoiceScope scope = _voiceScope;
    bool seriesChanged = false;
    setState(() {
      seriesChanged = setTtsCastVoice(
        cast: _cast,
        series: series,
        speaker: speaker,
        presetId: presetId,
        scope: scope,
      );
    });
    await _updateCast((TtsCast fresh) {
      if (seriesChanged) {
        fresh.voices.remove(speaker);
      } else {
        setTtsCastVoice(
          cast: fresh,
          series: null,
          speaker: speaker,
          presetId: presetId,
          scope: TtsVoiceScope.book,
        );
      }
    });
    if (seriesChanged) {
      await _updateSeries(
        (SeriesCastProfile fresh) => setTtsCastVoice(
          cast: _cast,
          series: fresh,
          speaker: speaker,
          presetId: presetId,
          scope: scope,
        ),
      );
    }
  }

  late final Directory _avatarDir = ttsCastAvatarDirFor(widget.appModel);

  /// 系列各卷（头像的起点按它排先后）；读出来之前只当有这一本。
  List<TtsCastVolume> _volumes = const <TtsCastVolume>[];

  /// 系列关联或选角表重读后跟着重读各卷。
  Future<void> _loadVolumes() async {
    try {
      final List<TtsCastVolume> volumes = await loadTtsCastVolumes(
        widget.appModel,
        widget.bookKey,
        _series,
      );
      if (mounted) setState(() => _volumes = volumes);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('TtsStudio.volumes', e, stack);
    }
  }

  /// 「某卷 · 某章」：本书写到章名，别的卷只写书名（章名要打开那本书才知道）。
  String _avatarStartLabel(CastAvatar avatar) {
    if (avatar.origin case final CastAvatarOrigin origin) {
      return t.audiobook_studio_cast_avatar_missing_volume(title: origin.title);
    }
    if (avatar.book != widget.bookKey) {
      final String? title = _volumes
          .where((TtsCastVolume v) => v.bookKey == avatar.book)
          .firstOrNull
          ?.title;
      return title ?? avatar.book;
    }
    // 整页插画自成一章、没有句子：算到它后面那一章头上。
    final TtsStudioChapter? chapter =
        _chapters
            .where((TtsStudioChapter c) => c.section >= avatar.section)
            .firstOrNull ??
        _chapters.lastOrNull;
    final String title = _loaded?.row.title ?? '';
    return chapter == null ? title : '$title · ${chapter.label}';
  }

  /// 管理 [speaker] 的头像：做完一个动作回到列表，直到用户关掉。
  Future<void> _manageCastAvatars(String speaker) async {
    while (true) {
      if (!mounted || _castLocked) return;
      final List<CastAvatar> own =
          _cast.avatars[speaker] ?? const <CastAvatar>[];
      final TtsCastAvatarChoice? choice =
          await showAppDialog<TtsCastAvatarChoice>(
            context: context,
            builder: (_) => TtsCastAvatarDialog(
              speakerLabel: ttsCastSpeakerLabel(speaker),
              avatars: _cast.avatarsOf(speaker),
              fileOf: (CastAvatar a) => ttsCastAvatarFile(_avatarDir, a.file),
              startLabelOf: _avatarStartLabel,
              ownOf: own.contains,
              scopeLabel: _series == null
                  ? null
                  : _voiceScope == TtsVoiceScope.series
                  ? t.audiobook_studio_voice_scope_series
                  : t.audiobook_studio_voice_scope_book,
            ),
          );
      if (choice == null || !mounted || _castLocked) return;
      final CastAvatar? avatar = choice.avatar;
      switch (choice.action) {
        case TtsCastAvatarAction.fromBook:
        case TtsCastAvatarAction.fromFile:
          await _addCastAvatar(
            speaker,
            fromBook: choice.action == TtsCastAvatarAction.fromBook,
          );
        case TtsCastAvatarAction.remove:
          await _editAvatars(
            series: !own.contains(avatar),
            speaker: speaker,
            edit: (CastAvatars all) => removeCastAvatar(all, speaker, avatar!),
          );
        case TtsCastAvatarAction.moveStart:
          final int? section = await _pickAvatarStart(avatar);
          if (section == null) continue;
          await _editAvatars(
            series: !own.contains(avatar),
            speaker: speaker,
            edit: (CastAvatars all) {
              removeCastAvatar(all, speaker, avatar!);
              addCastAvatar(
                all,
                speaker,
                CastAvatar(
                  file: avatar.file,
                  book: widget.bookKey,
                  section: section,
                ),
              );
            },
          );
      }
    }
  }

  /// 从本书哪一章起用；取消返回 null。
  Future<int?> _pickAvatarStart(CastAvatar? current) async {
    if (_chapters.isEmpty) return 0;
    return showFushiChoiceDialog<int>(
      context: context,
      title: t.audiobook_studio_cast_avatar_start,
      selected: current?.book == widget.bookKey ? current?.section : null,
      options: <FushiChoiceOption<int>>[
        for (final (int i, TtsStudioChapter c) in _chapters.indexed)
          FushiChoiceOption<int>(value: i == 0 ? 0 : c.section, label: c.label),
      ],
    );
  }

  /// 加一张：插画从它所在的卷章起用；自己的图，第一张从头用、再加时问从哪章起。
  Future<void> _addCastAvatar(String speaker, {required bool fromBook}) async {
    final bool series = _series != null && _voiceScope == TtsVoiceScope.series;
    String book = widget.bookKey;
    int section = 0;
    final File? original;
    if (fromBook) {
      final TtsCastPickedImage? picked =
          await showAppDialog<TtsCastPickedImage>(
            context: context,
            builder: (_) => TtsCastBookImageDialog(
              volumes: _volumes,
              initial: widget.bookKey,
              load: _avatarBookImages,
            ),
          );
      original = picked == null ? null : File(picked.image.path);
      // 只用于这本书时，从别的卷挑来的图从本书开头起用。
      if (picked != null && (series || picked.bookKey == widget.bookKey)) {
        book = picked.bookKey;
        section = picked.image.section;
      }
    } else {
      original = await pickGalleryImageFile();
    }
    if (original == null || !mounted) return;
    final File? cropped = await showCropImageDialog(
      context,
      original,
      aspectRatio: 1,
      maxDimension: kTtsCastAvatarSourceMaxPixels,
    );
    if (cropped == null) return;
    String? name;
    try {
      if (!fromBook && mounted && _cast.avatarsOf(speaker).isNotEmpty) {
        final int? start = await _pickAvatarStart(null);
        if (start == null) return;
        section = start;
      }
      if (!mounted || _castLocked) return;
      name = await saveTtsCastAvatar(_avatarDir, cropped);
    } catch (e, stack) {
      ErrorLogService.instance.log('TtsStudio.saveAvatar', e, stack);
      FushiToast.show(msg: t.audiobook_studio_cast_avatar_failed);
    } finally {
      await discardCroppedImage(cropped);
    }
    if (name == null) return;
    final CastAvatar added = CastAvatar(
      file: name,
      book: book,
      section: section,
    );
    await _editAvatars(
      series: series,
      speaker: speaker,
      edit: (CastAvatars all) => addCastAvatar(all, speaker, added),
    );
  }

  Future<List<TtsCastBookImage>> _avatarBookImages(String bookKey) async {
    try {
      return await loadTtsCastAvatarSources(widget.appModel.database, bookKey);
    } catch (e, stack) {
      ErrorLogService.instance.log('TtsStudio.avatarImages', e, stack);
      rethrow;
    }
  }

  /// 改一层头像（[series] = 系列档案，否则本书选角表）并存盘，换下来的图片没人用了就删。
  Future<void> _editAvatars({
    required bool series,
    required String speaker,
    required void Function(CastAvatars avatars) edit,
  }) async {
    final Set<String> before = <String>{
      for (final CastAvatar a in _cast.avatarsOf(speaker)) a.file,
    };
    if (series) {
      await _updateSeries((SeriesCastProfile s) => edit(s.voices.avatars));
    } else {
      await _updateCast((TtsCast cast) => edit(cast.avatars));
    }
    // 以落盘的为准：没存进去时旧图还被引用着，不会删。
    final TtsCast saved;
    try {
      saved = (await loadTtsCastBundle(widget.appModel, widget.bookKey)).cast;
    } catch (e, stack) {
      ErrorLogService.instance.log('TtsStudio.avatarCleanup', e, stack);
      return;
    }
    final Set<String> used = <String>{
      for (final CastAvatars all in <CastAvatars>[
        saved.avatars,
        ?saved.series?.avatars,
      ])
        for (final List<CastAvatar> list in all.values)
          for (final CastAvatar a in list) a.file,
    };
    for (final String name in before.difference(used)) {
      await deleteTtsCastAvatar(_avatarDir, name);
    }
  }

  Widget _avatarButton(String speaker, {required IconData fallback}) =>
      TtsCastAvatarButton(
        key: ValueKey<String>('tts-studio-cast-avatar-$speaker'),
        file: ttsCastAvatarFile(
          _avatarDir,
          _cast
              .avatarAt(
                speaker,
                book: widget.bookKey,
                section: 0,
                volumes: <String>[
                  for (final TtsCastVolume v in _volumes) v.bookKey,
                ],
              )
              ?.file,
        ),
        fallback: fallback,
        onPressed: _castLocked
            ? null
            : () => unawaited(_manageCastAvatars(speaker)),
      );

  Future<void> _renameSpeaker(String from) async {
    final String? to = await showFushiTextInputDialog(
      context: context,
      title: t.audiobook_studio_cast_rename_title,
      initialValue: from,
      labelText: t.audiobook_studio_cast_line_speaker,
      icon: FushiIcons.edit,
    );
    if (to == null || to.isEmpty || to == from || !mounted || _castLocked) {
      return;
    }
    setState(
      () => renameTtsCastSpeaker(
        cast: _cast,
        series: _series,
        from: from,
        to: to,
      ),
    );
    await _updateCast((TtsCast fresh) => fresh.renameSpeaker(from, to));
    await _updateSeries(
      (SeriesCastProfile fresh) => fresh.renameCharacter(from, to),
    );
  }

  // 系列：关联 / 重试候选 / 按系列跑。

  Future<void> _linkSeries() async {
    const String auto = '\u0000auto';
    final List<({String key, String title})> candidates =
        await ttsSeriesCandidates(widget.appModel);
    if (!mounted) return;
    final String? picked = await showFushiChoiceDialog<String>(
      context: context,
      title: t.audiobook_studio_series_link,
      message: t.audiobook_studio_series_hint,
      icon: FushiIcons.collections,
      selected: _series?.seriesKey,
      options: <FushiChoiceOption<String>>[
        FushiChoiceOption<String>(
          value: auto,
          label: t.audiobook_studio_series_auto,
        ),
        for (final ({String key, String title}) c in candidates)
          FushiChoiceOption<String>(value: c.key, label: c.title),
        FushiChoiceOption<String>(
          value: kSeriesKeyStandalone,
          label: t.audiobook_studio_series_standalone,
          icon: FushiIcons.linkOff,
        ),
      ],
    );
    if (picked == null || !mounted || _castLocked) return;
    try {
      await seriesCastStoreFor(
        widget.appModel,
      ).link(widget.bookKey, picked == auto ? null : picked);
    } catch (e, stack) {
      ErrorLogService.instance.log('TtsStudio.linkSeries', e, stack);
      FushiToast.show(msg: t.audiobook_studio_failure_internal);
      return;
    }
    await _reloadCast();
  }

  /// 重试候选声音：有系列时是系列的（同系列各卷共用），否则是本书的。
  List<String> get _retryVoices =>
      _series?.voices.retryVoices ?? _cast.retryVoices;

  String get _retryVoicesSummary => _retryVoices.isEmpty
      ? t.audiobook_studio_retry_voices_none
      : _retryVoices.map(_voiceLabel).join(', ');

  Future<void> _editRetryVoices() async {
    // 补回会往选角表写单句覆盖：先从盘上取最新的，别拿旧副本盖掉。
    await _reloadCast();
    if (!mounted) return;
    final List<String> current = List<String>.of(_retryVoices);
    final TtsVoicePreview preview = TtsVoicePreview();
    final Set<String>? picked = await showFushiMultiChoiceDialog<String>(
      context: context,
      trailingBuilder: ttsPresetPreviewBuilder(preview, (
        services: _tts,
        presets: _presets,
      )),
      title: t.audiobook_studio_retry_voices,
      message: t.audiobook_studio_retry_voices_hint,
      initial: current.toSet(),
      search: ttsVoiceChoiceSearch(),
      groups: ttsVoiceChoiceGroups(_workTitles),
      options: _voiceOptions,
    ).whenComplete(preview.dispose);
    if (picked == null || !mounted) return;
    final List<String> next = ttsRetryVoicesAfterPick(
      current: current,
      picked: picked,
      presets: _presets,
    );
    setState(
      () => _retryVoices
        ..clear()
        ..addAll(next),
    );
    if (_series != null) {
      await _updateSeries(
        (SeriesCastProfile fresh) => fresh.voices.retryVoices
          ..clear()
          ..addAll(next),
      );
    } else {
      await _updateCast(
        (TtsCast fresh) => fresh.retryVoices
          ..clear()
          ..addAll(next),
      );
    }
  }

  /// 系列用词替换表（用于 AI 标注文字、朗读与字幕；源文件与手填念法不变）。
  Future<void> _editSubstitutions() async {
    final SeriesCastProfile? series = _series;
    if (series == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => CastSubstitutionsPage(
          seriesTitle: series.title,
          initial: series.substitutions,
          roster: series.roster.values,
          save: (List<CastTextSubstitution> next) async {
            await _updateSeries(
              (SeriesCastProfile fresh) => fresh.substitutions
                ..clear()
                ..addAll(next),
            );
            return _series?.substitutions ?? next;
          },
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _startSeriesRun() async {
    final SeriesCastProfile? series = _series;
    if (series == null || _annotating) return;
    final TtsSeriesRunMode? mode =
        await showFushiChoiceDialog<TtsSeriesRunMode>(
          context: context,
          title: t.audiobook_studio_series_run,
          message: t.audiobook_studio_series_run_hint,
          icon: FushiIcons.playlist,
          options: <FushiChoiceOption<TtsSeriesRunMode>>[
            FushiChoiceOption<TtsSeriesRunMode>(
              value: TtsSeriesRunMode.both,
              label: t.audiobook_studio_series_run_both,
            ),
            FushiChoiceOption<TtsSeriesRunMode>(
              value: TtsSeriesRunMode.annotate,
              label: t.audiobook_studio_series_run_annotate,
            ),
            FushiChoiceOption<TtsSeriesRunMode>(
              value: TtsSeriesRunMode.render,
              label: t.audiobook_studio_series_run_render,
            ),
          ],
        );
    if (mode == null || !mounted) return;
    final TtsVoicePreset? preset = _preset;
    if (mode.renders && (preset == null || !_voiceUsable)) {
      FushiToast.show(msg: t.audiobook_studio_no_voice);
      return;
    }
    final List<String> books = await ttsSeriesMemberBooks(
      widget.appModel,
      series,
    );
    if (!mounted) return;
    final TtsSeriesRun run = TtsSeriesRun.start(
      opus: _opus,
      appModel: widget.appModel,
      seriesKey: series.seriesKey,
      books: books,
      mode: mode,
      render: (
        presetId: preset?.id ?? '',
        verify: _verify && isAsrSupported,
        pausePreset: _pause.name,
        normalizeLoudness: _loudness,
      ),
    );
    setState(() => _seriesRun = run);
    unawaited(
      run.done.then((_) async {
        if (!mounted) return;
        await _reloadCast();
        FushiToast.show(
          msg: t.audiobook_studio_series_run_done(failed: run.failures.length),
        );
      }),
    );
  }

  // 未配音：列表页、补回。

  Future<List<TtsUnvoicedLineView>> _unvoicedViews() async {
    final CastVoicingLedger ledger = await ttsVoicingStoreFor(
      widget.appModel,
    ).load(widget.bookKey);
    final TtsCastBundle bundle = await _loadCastBundle();
    if (mounted) {
      setState(() {
        _cast = bundle.cast;
        _series = bundle.series;
        _unvoicedCount = ledger.length;
      });
    }
    return ttsUnvoicedLineViews(
      ledger: ledger,
      cast: bundle.cast,
      sentences: _plan?.sentences ?? const <TtsPlanSentence>[],
    );
  }

  Future<TtsBackfillResult> _backfill(
    List<TtsBackfillRequest> requests,
    void Function(int done, int total) onProgress,
  ) async {
    try {
      return await backfillTtsUnvoiced(
        appModel: widget.appModel,
        bookKey: widget.bookKey,
        requests: requests,
        onProgress: onProgress,
      );
    } on TtsBackfillFailure catch (e) {
      FushiToast.show(
        msg: e.code == 'no_voice'
            ? t.audiobook_studio_no_voice
            : ttsRenderFailureText(e.code),
      );
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('TtsStudio.backfill', e, stack);
      FushiToast.show(msg: t.audiobook_studio_failure_internal);
    }
    return const TtsBackfillResult(
      succeeded: 0,
      failed: 0,
      exhausted: 0,
      renderQueued: false,
      renderBusy: false,
    );
  }

  Future<void> _openUnvoiced() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => TtsUnvoicedPage(
          load: _unvoicedViews,
          backfill: _backfill,
          voiceOptions: () => _voiceOptions,
          previewSource: () => (services: _tts, presets: _presets),
          onAddVoice: _addVoice,
          workTitles: _workTitles,
          retryVoicesSummary: () => _retryVoicesSummary,
          onEditRetryVoices: _editRetryVoices,
        ),
      ),
    );
    await _reloadCast();
  }

  String get _bookTitle {
    final ({EpubBookRow row, EpubBook book})? loaded = _loaded;
    if (loaded == null) return '';
    return ttsStudioBookTitle(loaded.row, loaded.book);
  }

  Future<void> _pickPause() async {
    final TtsPausePreset? picked = await showFushiChoiceDialog<TtsPausePreset>(
      context: context,
      title: t.audiobook_studio_pause,
      message: t.audiobook_studio_pause_hint,
      selected: _pause,
      options: <FushiChoiceOption<TtsPausePreset>>[
        for (final TtsPausePreset p in TtsPausePreset.values)
          FushiChoiceOption<TtsPausePreset>(
            value: p,
            label: ttsPausePresetLabel(p),
          ),
      ],
    );
    if (picked == null || !mounted) return;
    setState(() => _pause = picked);
    unawaited(_refreshAudioStates());
  }

  /// 「不明」的台词一次性全指给某个角色（或新名字）。
  Future<void> _assignUnknown() async {
    const String newSpeaker = '\u0000new';
    final List<String> names = <String>[
      for (final ({String speaker, int count}) s in _cast.speakers())
        if (s.speaker != kTtsUnknown) s.speaker,
    ];
    for (final String name in _cast.roster.keys) {
      if (!names.contains(name)) names.add(name);
    }
    final String? picked = await showFushiChoiceDialog<String>(
      context: context,
      title: t.audiobook_studio_cast_assign_all,
      icon: FushiIcons.voice,
      options: <FushiChoiceOption<String>>[
        for (final String name in names)
          FushiChoiceOption<String>(
            value: name,
            label: name,
            subtitle: ttsCastCharacterTraits(_cast.roster[name]),
          ),
        FushiChoiceOption<String>(
          value: newSpeaker,
          label: t.audiobook_studio_cast_new_speaker,
          icon: FushiIcons.add,
        ),
      ],
    );
    if (picked == null || !mounted) return;
    String target = picked;
    if (picked == newSpeaker) {
      final String? typed = await showFushiTextInputDialog(
        context: context,
        title: t.audiobook_studio_cast_new_speaker,
        labelText: t.audiobook_studio_cast_line_speaker,
        icon: FushiIcons.edit,
      );
      if (typed == null || typed.isEmpty || !mounted) return;
      target = typed;
    }
    if (_castLocked) return;
    setState(
      () => renameTtsCastSpeaker(
        cast: _cast,
        series: _series,
        from: kTtsUnknown,
        to: target,
      ),
    );
    await _updateCast(
      (TtsCast fresh) => fresh.renameSpeaker(kTtsUnknown, target),
    );
    await _updateSeries(
      (SeriesCastProfile fresh) => fresh.renameCharacter(kTtsUnknown, target),
    );
  }

  Future<void> _openCastLines({bool reviewOnly = false}) async {
    final TtsBookPlan? plan = _plan;
    if (plan == null || _chapters.isEmpty) return;
    int initial = _chapters
        .map((TtsStudioChapter c) => c.section)
        .firstWhere(_selected.contains, orElse: () => _chapters.first.section);
    if (reviewOnly) {
      // 直接落到第一处有待复核行的章。
      for (final TtsPlanSentence s in plan.sentences) {
        if (ttsCastIsReviewLine(_cast, s, reviewOnly: true)) {
          initial = s.section;
          break;
        }
      }
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => TtsCastLinesPage(
          plan: plan,
          chapters: <({int section, String label})>[
            for (final TtsStudioChapter c in _chapters)
              (section: c.section, label: c.label),
          ],
          initialSection: initial,
          reviewOnly: reviewOnly,
          cast: _cast,
          onUpdate: _updateCast,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _releasePreview() async {
    _previewUnpin?.call();
    _previewUnpin = null;
    await _previewSub?.cancel();
    _previewSub = null;
    final ClipAudioPlayer? player = _previewPlayer;
    _previewPlayer = null;
    await player?.dispose();
  }

  /// 试听被标出的一句：用任务当时的声音，命中缓存直接播（缺了现合成补上）。
  Future<void> _preview(TtsRenderJob job, int sentence) async {
    final TtsBookPlan? plan = _plan;
    if (plan == null || sentence < 0 || sentence >= plan.length) return;
    final TtsVoicePreset? preset = _presets
        .where((TtsVoicePreset p) => p.id == job.presetId)
        .firstOrNull;
    final TtsProviderDescriptor? descriptor = preset == null
        ? null
        : _tts.productionDescriptor(preset.providerId);
    if (preset == null || descriptor == null) {
      FushiToast.show(msg: t.audiobook_studio_failure_voice_missing);
      return;
    }
    _previewCancel?.cancel();
    await _releasePreview();
    if (!mounted) return;
    setState(() => _previewing = sentence);
    final String text = plan.sentences[sentence].spokenText;
    final TtsCancelToken cancel = TtsCancelToken();
    _previewCancel = cancel;
    final TtsProvider provider = descriptor.create(preset, _tts.host);
    try {
      final TtsAudioCache cache = await _tts.cache();
      // 与制作同一口径带上这句的演出（种子 / 情绪 / 语气）：试听的就是成品里那一句。
      final TtsDirection direction = ttsSentenceDirection(
        support: ttsDirectionSupportOf(provider),
        cast: _cast,
        sentence: plan.sentences[sentence],
      );
      final String key = ttsSentenceCacheKey(
        voiceIdentity: descriptor.audioIdentity(preset),
        direction: direction,
        text: text,
      );
      final TtsCachedAudio audio = await cache.obtain(
        key,
        (String out) => ttsSynthesizeSplittingOnReject(
          provider,
          text,
          outputPath: out,
          cancel: cancel,
          direction: direction,
        ),
      );
      if (!mounted || cancel.isCancelled) return;
      // 播完才释放（桌面 media_kit 下 play() 发出命令即返回）。
      final ClipAudioPlayer player = ClipAudioPlayer();
      _previewPlayer = player;
      cache.pin(key);
      _previewUnpin = () => cache.unpin(key);
      _previewSub = player.playerStateStream.listen((PlayerState state) {
        if (state.processingState == ProcessingState.completed) {
          unawaited(_releasePreview());
        }
      });
      await player.setFilePath(audio.path);
      unawaited(player.play());
    } on TtsFailure catch (failure) {
      if (failure.code != TtsFailureCode.cancelled) {
        FushiToast.show(msg: ttsFailureText(failure));
      }
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('TtsStudio.preview', e, stack);
      FushiToast.show(msg: t.audiobook_studio_failure_internal);
    } finally {
      await provider.dispose();
      if (identical(_previewCancel, cancel)) _previewCancel = null;
      if (mounted && _previewing == sentence) {
        setState(() => _previewing = null);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 版面：四步（内容 / 角色与配音 / 生成 / 结果），骨架见 [TtsStudioLayout]。
  // ---------------------------------------------------------------------------

  /// 选中章节的句数 / 字数合计。
  ({int sentences, int chars}) get _selectedTotals {
    int sentences = 0, chars = 0;
    for (final TtsStudioChapter c in _chapters) {
      if (!_selected.contains(c.section)) continue;
      sentences += c.sentences;
      chars += c.chars;
    }
    return (sentences: sentences, chars: chars);
  }

  String get _chapterRatio => '${_selected.length}/${_chapters.length}';

  /// 角色步骤的一行摘要（标注中 = 进度；否则 已标章数 · 待复核）。
  String? get _castSummary {
    if (_plan == null || _plan!.isEmpty) return null;
    if (_annotating) {
      return ttsCastAnnotateProgressText(
        _annotatePhase,
        _annotateDone,
        _annotateTotal,
      );
    }
    final int annotated = ttsCastAnnotatedCount(_cast, <int>[
      for (final TtsStudioChapter c in _chapters) c.section,
    ]);
    final int review = _cast.reviewCount;
    return <String>[
      t.audiobook_studio_cast_annotated(
        done: annotated,
        total: _chapters.length,
      ),
      if (review > 0) t.audiobook_studio_cast_review(n: review),
    ].join(' · ');
  }

  String get _generateSummary => <String>[
    ttsPausePresetLabel(_pause),
    if (_verify && isAsrSupported) t.audiobook_studio_verify,
    if (_loudness) t.audiobook_studio_loudness,
  ].join(' · ');

  List<TtsStudioStepEntry> _stepEntries(TtsRenderJob? job) {
    final TtsVoicePreset? preset = _preset;
    final bool hasPlan = _plan != null && !_plan!.isEmpty;
    final bool flagged =
        job != null &&
        job.status == TtsRenderJobStatus.done &&
        job.verified &&
        job.flags.isNotEmpty;
    return <TtsStudioStepEntry>[
      TtsStudioStepEntry(
        step: TtsStudioStep.content,
        icon: FushiIcons.checklist,
        title: t.audiobook_studio_chapters,
        summary: <String>[
          if (hasPlan) _chapterRatio,
          if (preset != null) ttsVoiceDisplayName(preset),
        ].join(' · '),
        attention: preset == null || _bookMissing || _planFailed,
      ),
      TtsStudioStepEntry(
        step: TtsStudioStep.cast,
        icon: FushiIcons.voice,
        title: t.audiobook_studio_cast,
        summary: _castSummary,
        attention: _cast.reviewCount > 0 || _annotateFailureText != null,
      ),
      TtsStudioStepEntry(
        step: TtsStudioStep.generate,
        icon: FushiIcons.settings,
        title: t.audiobook_studio_start,
        summary: _generateSummary,
      ),
      TtsStudioStepEntry(
        step: TtsStudioStep.result,
        icon: FushiIcons.audiobook,
        title: t.audiobook_studio_export,
        summary: job == null
            ? null
            : flagged
            ? t.audiobook_studio_flags_title(n: job.flags.length)
            : ttsRenderJobStatusText(job),
        attention:
            flagged ||
            job?.status == TtsRenderJobStatus.failed ||
            _unvoicedCount > 0,
      ),
    ];
  }

  void _selectStep(TtsStudioStep step) {
    if (step == _step) return;
    setState(() => _step = step);
    // 选角步骤里改过声音 / 标注后回到章节：按新的选角表重算各章状态。
    if (step == TtsStudioStep.content) unawaited(_refreshAudioStates());
  }

  @override
  Widget build(BuildContext context) {
    return SettingsKitScaffold(
      title: t.audiobook_studio_title,
      leadingIcon: FushiIcons.audiobook,
      leadingTone: SettingsIconTone.purple,
      // 让位由 [TtsStudioLayout] 在固定的步骤导航之上一次性吃掉。
      bodyConsumesTopPadding: true,
      bodyBuilder:
          (
            BuildContext context,
            ScrollController controller,
            SettingsSectionSpy spy,
          ) =>
              // 单一锚点：步骤内带标题的分组不再各自登记，壳不画跳转条（导航由
              // 步骤侧栏 / 步骤选择片承担）。
              SettingsSectionAnchor(
                title: t.audiobook_studio_title,
                child: ListenableBuilder(
                  key: const ValueKey<String>('tts-studio'),
                  listenable: EngineListenable(_queue),
                  builder: (BuildContext context, Widget? _) {
                    final TtsRenderJob? job = _queue.latestFor(widget.bookKey);
                    return TtsStudioLayout(
                      steps: _stepEntries(job),
                      selected: _step,
                      onSelect: _selectStep,
                      header: _bookMissing
                          ? Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: FushiDesignTokens.of(
                                  context,
                                ).spacing.page,
                              ),
                              child: _notice(
                                'tts-studio-book-missing',
                                t.audiobook_studio_failure_book_missing,
                                FushiNoticeSeverity.error,
                              ),
                            )
                          : null,
                      body: _stepBody(context, job),
                      footerBuilder: (BuildContext context, bool wide) =>
                          _footer(context, job, wide: wide),
                    );
                  },
                ),
              ),
    );
  }

  /// 选中步骤的内容：一个独立滚动的 [CustomScrollView]，长列表（章节 / 角色 /
  /// 问题句）都是懒构建的 sliver。
  Widget _stepBody(BuildContext context, TtsRenderJob? job) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final FushiDesignTokens tokens = FushiDesignTokens.of(context);
        final double inset = settingsDetailHorizontalInset(context);
        final bool roomy = constraints.maxWidth >= 600;
        final List<Widget> slivers = switch (_step) {
          TtsStudioStep.content => _contentSlivers(context),
          TtsStudioStep.cast => _castSlivers(context, table: roomy),
          TtsStudioStep.generate => _generateSlivers(context),
          TtsStudioStep.result => _resultSlivers(context, job),
        };
        return FushiEntranceScope(
          replayKey: _step,
          child: CustomScrollView(
            key: ValueKey<String>('tts-studio-step-body-${_step.name}'),
            primary: false,
            slivers: <Widget>[
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  inset,
                  tokens.spacing.gap,
                  inset,
                  tokens.spacing.page,
                ),
                sliver: SliverMainAxisGroup(slivers: slivers),
              ),
            ],
          ),
        );
      },
    );
  }

  static Widget _box(Widget child) => SliverToBoxAdapter(child: child);

  /// 吸顶的分组头（底色取页面底，内容滚到它下面时不透字）。
  Widget _pinnedHeader(
    BuildContext context, {
    required Widget child,
    Key? key,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return PinnedHeaderSliver(
      key: key,
      child: ColoredBox(
        color: tokens.surfaces.page,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: tokens.spacing.gap / 2),
          child: child,
        ),
      ),
    );
  }

  // ① 内容：声音 + 发音词典 + 章节网格。

  List<Widget> _contentSlivers(BuildContext context) => <Widget>[
    for (final Widget w in _voiceSection()) _box(w),
    _box(TtsTextRulesSection(store: _tts.textRules)),
    ..._chaptersSlivers(context),
  ];

  List<Widget> _chaptersSlivers(BuildContext context) {
    if (_planFailed) {
      return <Widget>[
        _box(
          _notice(
            'tts-studio-plan-failed',
            t.audiobook_studio_failure_internal,
            FushiNoticeSeverity.error,
          ),
        ),
      ];
    }
    if (_planning || (_plan == null && !_bookMissing)) {
      return const <Widget>[
        SliverToBoxAdapter(
          child: Padding(
            key: ValueKey<String>('tts-studio-planning'),
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: FushiCircularProgressIndicator()),
          ),
        ),
      ];
    }
    final TtsBookPlan? plan = _plan;
    if (plan == null) return const <Widget>[];
    if (plan.isEmpty) {
      return <Widget>[
        _box(
          _notice(
            'tts-studio-empty',
            t.audiobook_tts_empty_book,
            FushiNoticeSeverity.warning,
          ),
        ),
      ];
    }
    final ({int sentences, int chars}) totals = _selectedTotals;
    final ThemeData theme = Theme.of(context);
    final Color secondary = fushiNeutralSecondaryForeground(context);
    final double gap = FushiDesignTokens.of(context).spacing.gap;
    return <Widget>[
      _pinnedHeader(
        context,
        key: const ValueKey<String>('tts-studio-chapters'),
        child: Row(
          key: _chaptersHeaderKey,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    '${t.audiobook_studio_chapters} · $_chapterRatio',
                    style: theme.textTheme.titleMedium,
                  ),
                  Text(
                    t.audiobook_studio_summary(
                      sentences: totals.sentences,
                      chars: totals.chars,
                    ),
                    key: const ValueKey<String>('tts-studio-summary'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: secondary,
                    ),
                  ),
                ],
              ),
            ),
            FushiTextButton(
              key: const ValueKey<String>('tts-studio-select-all'),
              onPressed: () => _selectAll(true),
              child: Text(t.audiobook_studio_select_all),
            ),
            FushiTextButton(
              key: const ValueKey<String>('tts-studio-select-none'),
              onPressed: () => _selectAll(false),
              child: Text(t.audiobook_studio_select_none),
            ),
          ],
        ),
      ),
      SliverGrid.builder(
        key: const ValueKey<String>('tts-studio-chapter-grid'),
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 320,
          mainAxisExtent: MediaQuery.textScalerOf(context).scale(76),
          mainAxisSpacing: gap / 2,
          crossAxisSpacing: gap / 2,
        ),
        itemCount: _chapters.length,
        itemBuilder: fushiStaggeredItemBuilder(
          (BuildContext context, int index) =>
              _chapterTile(context, _chapters[index]),
        ),
      ),
    ];
  }

  /// 章节格：整格可聚焦、Enter 切换；复选框只作展示，不另占焦点位。
  Widget _chapterTile(BuildContext context, TtsStudioChapter c) {
    final bool checked = _selected.contains(c.section);
    final ThemeData theme = Theme.of(context);
    final TtsChapterAudioState? audio = ttsStudioChapterAudioState(
      existing: _existing,
      states: _audioStates,
      section: c.section,
    );
    return FushiCard(
      key: ValueKey<String>('tts-studio-chapter-${c.section}'),
      selected: checked,
      onTap: () => _toggleSection(c.section),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Row(
        children: <Widget>[
          ExcludeFocus(
            child: FushiCheckbox(
              value: checked,
              onChanged: (_) => _toggleSection(c.section),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  c.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
                Text(
                  <String>[
                    t.audiobook_studio_chapter_count(
                      n: c.sentences,
                      chars: c.chars,
                    ),
                    if (audio != null) ttsChapterAudioStateText(audio),
                  ].join(' · '),
                  key: ValueKey<String>(
                    'tts-studio-chapter-audio-${c.section}-${audio?.name}',
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: fushiNeutralSecondaryForeground(context),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _notice(String key, String message, FushiNoticeSeverity severity) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: FushiInlineNotice(
          key: ValueKey<String>(key),
          severity: severity,
          message: message,
        ),
      );

  List<Widget> _voiceSection() {
    final TtsVoicePreset? preset = _preset;
    final TtsProviderDescriptor? descriptor = _descriptor;
    return <Widget>[
      AdaptiveSettingsSection(
        key: const ValueKey<String>('tts-studio-voice'),
        title: t.audiobook_studio_voice,
        children: <Widget>[
          if (preset == null)
            AdaptiveSettingsRow(
              key: const ValueKey<String>('tts-studio-no-voice'),
              icon: FushiIcons.voice,
              showIcon: true,
              title: t.audiobook_studio_no_voice,
              onTap: () => unawaited(_openVoiceSettings()),
            )
          else
            AdaptiveSettingsRow(
              key: const ValueKey<String>('tts-studio-voice-pick'),
              icon: (descriptor?.isOnline(preset) ?? false)
                  ? FushiIcons.cloud
                  : FushiIcons.devices,
              showIcon: true,
              title: ttsVoiceDisplayName(preset),
              subtitle: _voiceUsable
                  ? ttsProviderLabel(preset.providerId)
                  : t.audiobook_tts_voice_incomplete,
              // 只有一个声音时也能点开：弹窗末尾有「添加声音」。
              onTap: () => unawaited(_pickPreset()),
            ),
          AdaptiveSettingsRow(
            key: const ValueKey<String>('tts-studio-voice-settings'),
            icon: FushiIcons.settings,
            showIcon: true,
            title: t.audiobook_tts_voice_settings,
            onTap: () => unawaited(_openVoiceSettings()),
            trailing: const FushiRowChevron(),
          ),
        ],
      ),
      if (_usesOnlineVoice) _rateLimitPanel(context),
    ];
  }

  /// 默认声音（在线时）当前生效的并发：任务参数优先，否则声音预设自己的并发。
  int get _effectiveOnlineConcurrency {
    final TtsVoicePreset? preset = _preset;
    final TtsProviderDescriptor? descriptor = _descriptor;
    final int base = preset == null || descriptor == null
        ? 1
        : ttsEffectiveConcurrency(descriptor, preset);
    return _onlineConcurrency ?? base;
  }

  /// 本机 / 自建声音（非在线服务）的预设。
  List<TtsVoicePreset> get _localPresets => ttsStudioLocalVoices(
    presets: _presets,
    check: (TtsVoicePreset p) => ttsVoiceCheck(_tts, p),
  );

  /// 「改用本机声音」：只列本机声音；一个都没有就去朗读声音页添加。
  Future<void> _pickLocalPreset() async {
    final List<TtsVoicePreset> local = _localPresets;
    if (local.isEmpty) {
      FushiToast.show(msg: t.audiobook_studio_rate_limit_no_local);
      await _openVoiceSettings();
      return;
    }
    final TtsVoicePreview preview = TtsVoicePreview();
    final String? picked = await showFushiChoiceDialog<String>(
      context: context,
      title: t.audiobook_studio_rate_limit_use_local,
      icon: FushiIcons.devices,
      search: ttsVoiceChoiceSearch(),
      groups: ttsVoiceChoiceGroups(_workTitles),
      trailingBuilder: ttsPresetPreviewBuilder(preview, (
        services: _tts,
        presets: local,
      )),
      options: <FushiChoiceOption<String>>[
        for (final TtsVoicePreset p in local)
          ttsVoiceChoiceOption<String>(
            p,
            value: p.id,
            subtitle: ttsProviderLabel(p.providerId),
          ),
      ],
    ).whenComplete(preview.dispose);
    if (picked == null || !mounted) return;
    setState(() => _voice.pick(picked));
    unawaited(_refreshAudioStates());
  }

  /// 「只做选中的章节」：滚到章节分组，挑要做的章。
  void _revealChapters() {
    final BuildContext? target = _chaptersHeaderKey.currentContext;
    if (target == null) return;
    unawaited(
      FushiFocusScroll.ensureVisible(
        target,
        duration: fushiMotionDuration(context, FushiMotion.medium),
        curve: FushiMotion.enter,
        alignment: 0,
      ),
    );
  }

  /// 在线服务限流面板（[TtsStudioRateLimitPanel]）：参数是本书的制作参数，随任务存、
  /// 下次沿用；只作用于在线声音。
  Widget _rateLimitPanel(BuildContext context) => TtsStudioRateLimitPanel(
    sentences: _selectedTotals.sentences,
    concurrency: _effectiveOnlineConcurrency,
    sentenceGapMs: _sentenceGapMs,
    action: _rateLimitAction,
    onConcurrencyChanged: (int n) => setState(() => _onlineConcurrency = n),
    onGapChanged: (int ms) => setState(() => _sentenceGapMs = ms),
    onActionChanged: (TtsRateLimitAction v) =>
        setState(() => _rateLimitAction = v),
    onUseLocalVoice: () => unawaited(_pickLocalPreset()),
    onSelectedChaptersOnly: _revealChapters,
  );

  // ② 角色与配音：标注控制 + 旁白 / 不明 / 待复核入口 + 角色表。

  List<Widget> _castSlivers(BuildContext context, {required bool table}) {
    final TtsBookPlan? plan = _plan;
    // 计划还没好 / 失败 / 空书：与章节步骤同一套占位。
    if (plan == null || plan.isEmpty) return _chaptersSlivers(context);
    final List<int> sections = <int>[
      for (final TtsStudioChapter c in _chapters) c.section,
    ];
    final int annotatedAll = ttsCastAnnotatedCount(_cast, sections);
    final int annotatedSelected = ttsCastAnnotatedCount(_cast, _selected);
    final bool canAnnotate = !_castLocked && _selected.isNotEmpty;
    final List<({String speaker, int count})> speakers = _cast.speakers();
    final int unknownCount = ttsCastUnknownCount(speakers);
    final List<({String speaker, int count})> characters = ttsCastCharacterRows(
      _cast,
      speakers,
    );
    final int reviewCount = _cast.reviewCount;
    const Widget chevron = FushiRowChevron();
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return <Widget>[
      _box(_seriesSection(context)),
      _box(
        SettingsSectionFooter(
          t.audiobook_studio_series_hint,
          key: const ValueKey<String>('tts-studio-series-footer'),
        ),
      ),
      _box(
        AdaptiveSettingsSection(
          key: const ValueKey<String>('tts-studio-cast'),
          title: t.audiobook_studio_cast,
          children: <Widget>[
            if (_annotating)
              Padding(
                key: const ValueKey<String>('tts-studio-cast-progress'),
                padding: EdgeInsets.fromLTRB(
                  tokens.spacing.rowHorizontal,
                  12,
                  tokens.spacing.rowHorizontal,
                  12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      ttsCastAnnotateProgressText(
                        _annotatePhase,
                        _annotateDone,
                        _annotateTotal,
                      ),
                    ),
                    const SizedBox(height: 10),
                    FushiLinearProgressIndicator(
                      value: _annotateTotal <= 0
                          ? null
                          : (_annotateDone / _annotateTotal).clamp(0.0, 1.0),
                    ),
                  ],
                ),
              ),
            if (_annotating)
              AdaptiveSettingsRow(
                key: const ValueKey<String>('tts-studio-cast-cancel'),
                icon: FushiIcons.stop,
                showIcon: true,
                title: t.audiobook_studio_cancel,
                onTap: _annotateCancelled ? null : _cancelAnnotate,
              )
            else ...<Widget>[
              // 选中的章还有没标的：补标（跳过已标的章）。
              if (annotatedSelected < _selected.length || _selected.isEmpty)
                AdaptiveSettingsRow(
                  key: const ValueKey<String>('tts-studio-cast-annotate'),
                  icon: FushiIcons.voice,
                  showIcon: true,
                  title: t.audiobook_studio_cast_annotate,
                  subtitle: t.audiobook_studio_cast_annotated(
                    done: annotatedAll,
                    total: sections.length,
                  ),
                  onTap: canAnnotate
                      ? () => unawaited(_annotate(again: false))
                      : null,
                ),
              if (annotatedSelected > 0)
                AdaptiveSettingsRow(
                  key: const ValueKey<String>('tts-studio-cast-reannotate'),
                  icon: FushiIcons.refresh,
                  showIcon: true,
                  title: t.audiobook_studio_cast_reannotate,
                  subtitle: annotatedSelected < _selected.length
                      ? null
                      : t.audiobook_studio_cast_annotated(
                          done: annotatedAll,
                          total: sections.length,
                        ),
                  onTap: canAnnotate
                      ? () => unawaited(_annotate(again: true))
                      : null,
                ),
            ],
            if (_resolvingReferents || _pendingNameReferents > 0)
              AdaptiveSettingsRow(
                key: const ValueKey<String>('tts-studio-cast-name-referents'),
                icon: FushiIcons.person,
                showIcon: true,
                title: t.tts_name_referents_pending(n: _pendingNameReferents),
                titleMaxLines: 3,
                subtitle: _resolvingReferents
                    ? t.tts_name_referents_running
                    : t.tts_name_referents_hint,
                subtitleMaxLines: 4,
                onTap: _castLocked
                    ? null
                    : () => unawaited(_resolveNameReferents()),
              ),
            if (reviewCount > 0)
              AdaptiveSettingsRow(
                key: const ValueKey<String>('tts-studio-cast-review'),
                icon: FushiIcons.warning,
                showIcon: true,
                title: t.audiobook_studio_cast_review(n: reviewCount),
                subtitle: t.audiobook_studio_cast_review_hint,
                onTap: _castLocked
                    ? null
                    : () => unawaited(_openCastLines(reviewOnly: true)),
                trailing: chevron,
              ),
            AdaptiveSettingsRow(
              key: const ValueKey<String>('tts-studio-cast-lines'),
              icon: FushiIcons.checklist,
              showIcon: true,
              title: t.audiobook_studio_cast_lines_title,
              onTap: _castLocked ? null : () => unawaited(_openCastLines()),
              trailing: chevron,
            ),
          ],
        ),
      ),
      _box(
        SettingsSectionFooter(
          characters.isEmpty && unknownCount == 0
              ? '${t.audiobook_studio_cast_hint}\n${t.audiobook_studio_cast_empty}'
              : t.audiobook_studio_cast_hint,
          key: const ValueKey<String>('tts-studio-cast-footer'),
        ),
      ),
      if (_annotateFailureText case final String message)
        _box(
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: FushiInlineNotice(
              key: const ValueKey<String>('tts-studio-cast-failure'),
              severity: _annotateFailureCode == 'no_ai_provider'
                  ? FushiNoticeSeverity.warning
                  : FushiNoticeSeverity.error,
              message: message,
              actions: <Widget>[
                if (_annotateFailureCode == 'no_ai_provider')
                  FushiTextButton(
                    key: const ValueKey<String>('tts-studio-cast-ai-settings'),
                    onPressed: () => unawaited(pushAiSettingsPage(context)),
                    child: Text(t.ai_settings_title),
                  ),
              ],
            ),
          ),
        ),
      // 角色表：旁白 / 不明说话人置顶，角色按台词数懒构建。
      if (table)
        _pinnedHeader(
          context,
          key: const ValueKey<String>('tts-studio-cast-table-header'),
          child: _castTableRow(
            context,
            name: t.audiobook_studio_cast_line_speaker,
            lines: t.audiobook_studio_cast_lines_title,
            voice: t.audiobook_studio_voice,
            traits: '',
            header: true,
          ),
        ),
      SliverList.builder(
        key: const ValueKey<String>('tts-studio-cast-roster'),
        itemCount: characters.length + 1 + (unknownCount > 0 ? 1 : 0),
        itemBuilder: fushiStaggeredItemBuilder((
          BuildContext context,
          int index,
        ) {
          if (index == 0) return _narratorRow(context, table: table);
          if (unknownCount > 0 && index == 1) {
            return _unknownRow(context, unknownCount, table: table);
          }
          final int offset = unknownCount > 0 ? 2 : 1;
          return _characterRow(
            context,
            characters[index - offset],
            table: table,
          );
        }),
      ),
    ];
  }

  /// 系列分组：所属系列（可改）、选声音写入哪一层、重试候选声音、按系列跑。
  /// 有按系列跑时跟着它的进度重建。
  Widget _seriesSection(BuildContext context) {
    final TtsSeriesRun? run = _seriesRun;
    if (run == null) return _seriesSectionContent(context);
    return ListenableBuilder(
      listenable: run,
      builder: (BuildContext context, Widget? _) =>
          _seriesSectionContent(context),
    );
  }

  Widget _seriesSectionContent(BuildContext context) {
    final SeriesCastProfile? series = _series;
    final TtsSeriesRun? run = _seriesRun;
    return AdaptiveSettingsSection(
      key: const ValueKey<String>('tts-studio-series'),
      title: t.audiobook_studio_series_title,
      children: <Widget>[
        AdaptiveSettingsRow(
          key: const ValueKey<String>('tts-studio-series-link'),
          icon: series == null ? FushiIcons.linkOff : FushiIcons.collections,
          showIcon: true,
          title: series == null ? t.audiobook_studio_series_none : series.title,
          subtitle: t.audiobook_studio_series_link,
          onTap: _castLocked ? null : () => unawaited(_linkSeries()),
          trailing: const FushiRowChevron(),
        ),
        if (series != null)
          AdaptiveSettingsSegmentedRow<TtsVoiceScope>(
            key: const ValueKey<String>('tts-studio-voice-scope'),
            title: t.audiobook_studio_voice_scope,
            subtitle: t.audiobook_studio_voice_scope_avatars,
            segments: <ButtonSegment<TtsVoiceScope>>[
              ButtonSegment<TtsVoiceScope>(
                value: TtsVoiceScope.series,
                label: Text(t.audiobook_studio_voice_scope_series),
              ),
              ButtonSegment<TtsVoiceScope>(
                value: TtsVoiceScope.book,
                label: Text(t.audiobook_studio_voice_scope_book),
              ),
            ],
            selected: _voiceScope,
            onChanged: (TtsVoiceScope v) => setState(() => _voiceScope = v),
          ),
        AdaptiveSettingsRow(
          key: const ValueKey<String>('tts-studio-retry-voices'),
          icon: FushiIcons.refresh,
          showIcon: true,
          title: t.audiobook_studio_retry_voices,
          subtitle: _retryVoicesSummary,
          onTap: _castLocked ? null : () => unawaited(_editRetryVoices()),
        ),
        if (series != null)
          AdaptiveSettingsRow(
            key: const ValueKey<String>('tts-studio-substitutions'),
            icon: FushiIcons.swap,
            showIcon: true,
            title: t.tts_substitutions_title,
            subtitle: castSubstitutionsSummary(series.substitutions),
            onTap: _castLocked ? null : () => unawaited(_editSubstitutions()),
            trailing: const FushiRowChevron(),
          ),
        if (series != null)
          AdaptiveSettingsRow(
            key: const ValueKey<String>('tts-studio-series-run'),
            icon: FushiIcons.playlist,
            showIcon: true,
            title: t.audiobook_studio_series_run,
            subtitle: run != null && run.running
                ? t.audiobook_studio_series_run_progress(
                    done: run.index + 1,
                    total: run.books.length,
                    title: run.title,
                  )
                : t.audiobook_studio_series_run_hint,
            onTap: _annotating || (run?.running ?? false)
                ? null
                : () => unawaited(_startSeriesRun()),
          ),
        if (run != null && run.running) ...<Widget>[
          Padding(
            key: const ValueKey<String>('tts-studio-series-run-progress'),
            padding: EdgeInsets.fromLTRB(
              FushiDesignTokens.of(context).spacing.rowHorizontal,
              0,
              FushiDesignTokens.of(context).spacing.rowHorizontal,
              12,
            ),
            child: FushiLinearProgressIndicator(
              value: run.books.isEmpty
                  ? null
                  : ((run.index +
                                (run.annotateTotal <= 0
                                    ? 0
                                    : run.annotateDone / run.annotateTotal)) /
                            run.books.length)
                        .clamp(0.0, 1.0),
            ),
          ),
          AdaptiveSettingsRow(
            key: const ValueKey<String>('tts-studio-series-run-cancel'),
            icon: FushiIcons.stop,
            showIcon: true,
            title: t.audiobook_studio_cancel,
            onTap: run.cancelled ? null : run.cancel,
          ),
        ],
      ],
    );
  }

  /// 角色表一行的四列排版（名字 | 台词数 | 声音 | 特征）。表头与数据行共用，
  /// 列宽天然对齐。
  Widget _castTableRow(
    BuildContext context, {
    required String name,
    required String lines,
    required String voice,
    required String traits,
    bool header = false,
    Widget? leading,
    Widget? trailing,
    VoidCallback? onTap,
    Key? key,
  }) {
    final ThemeData theme = Theme.of(context);
    final Color secondary = fushiNeutralSecondaryForeground(context);
    final TextStyle? headerStyle = theme.textTheme.labelMedium?.copyWith(
      color: secondary,
    );
    final TextStyle? cellStyle = header ? headerStyle : null;
    final TextStyle? mutedStyle = header
        ? headerStyle
        : theme.textTheme.bodyMedium?.copyWith(color: secondary);
    final double gap = FushiDesignTokens.of(context).spacing.gap;
    return FushiListItem(
      key: key,
      density: FushiListDensity.compact,
      onTap: onTap,
      leading: SizedBox(width: 48, child: leading),
      title: Row(
        children: <Widget>[
          Expanded(flex: 3, child: Text(name, style: cellStyle)),
          SizedBox(width: gap),
          SizedBox(
            width: 88,
            child: Text(lines, style: mutedStyle, textAlign: TextAlign.end),
          ),
          SizedBox(width: gap * 2),
          Expanded(flex: 3, child: Text(voice, style: cellStyle)),
          SizedBox(width: gap),
          Expanded(flex: 4, child: Text(traits, style: mutedStyle)),
        ],
      ),
      trailing: trailing ?? const SizedBox(width: 40),
    );
  }

  Widget _narratorRow(BuildContext context, {required bool table}) {
    final Widget avatar = _avatarButton(
      kTtsNarrator,
      fallback: FushiIcons.audiobook,
    );
    final VoidCallback? onTap = _castLocked
        ? null
        : () => unawaited(_pickCastVoice(kTtsNarrator));
    if (table) {
      return _castTableRow(
        context,
        key: const ValueKey<String>('tts-studio-cast-narrator'),
        leading: avatar,
        name: t.audiobook_studio_cast_narrator,
        lines: '',
        voice: _speakerVoiceLabel(kTtsNarrator),
        traits: '',
        onTap: onTap,
      );
    }
    return FushiListItem(
      key: const ValueKey<String>('tts-studio-cast-narrator'),
      leading: avatar,
      title: Text(t.audiobook_studio_cast_narrator),
      subtitle: Text(_speakerVoiceLabel(kTtsNarrator)),
      onTap: onTap,
    );
  }

  Widget _unknownRow(BuildContext context, int count, {required bool table}) {
    final Widget avatar = _avatarButton(
      kTtsUnknown,
      fallback: FushiIcons.voice,
    );
    final Widget assign = FushiTextButton(
      key: const ValueKey<String>('tts-studio-cast-assign-all'),
      onPressed: _castLocked ? null : () => unawaited(_assignUnknown()),
      child: Text(t.audiobook_studio_cast_assign_all),
    );
    final VoidCallback? onTap = _castLocked
        ? null
        : () => unawaited(_pickCastVoice(kTtsUnknown));
    if (table) {
      return _castTableRow(
        context,
        key: const ValueKey<String>('tts-studio-cast-unknown'),
        leading: avatar,
        name: t.audiobook_studio_cast_unknown,
        lines: t.audiobook_studio_cast_lines(n: count),
        voice: _speakerVoiceLabel(kTtsUnknown),
        traits: '',
        onTap: onTap,
        trailing: assign,
      );
    }
    return FushiListItem(
      key: const ValueKey<String>('tts-studio-cast-unknown'),
      leading: avatar,
      title: Text(t.audiobook_studio_cast_unknown),
      subtitle: Text(
        '${t.audiobook_studio_cast_lines(n: count)}'
        ' · ${_speakerVoiceLabel(kTtsUnknown)}',
      ),
      onTap: onTap,
      trailing: assign,
    );
  }

  Widget _characterRow(
    BuildContext context,
    ({String speaker, int count}) s, {
    required bool table,
  }) {
    final Widget avatar = _avatarButton(s.speaker, fallback: FushiIcons.voice);
    final Widget rename = FushiIconButtonControl(
      key: ValueKey<String>('tts-studio-cast-speaker-${s.speaker}-rename'),
      tooltip: t.audiobook_studio_cast_rename,
      icon: const FushiIcon(FushiIcons.edit),
      onPressed: _castLocked
          ? null
          : () => unawaited(_renameSpeaker(s.speaker)),
    );
    final VoidCallback? onTap = _castLocked
        ? null
        : () => unawaited(_pickCastVoice(s.speaker));
    final String? traits = ttsCastCharacterTraits(_cast.roster[s.speaker]);
    final Key key = ValueKey<String>('tts-studio-cast-speaker-${s.speaker}');
    if (table) {
      return _castTableRow(
        context,
        key: key,
        leading: avatar,
        name: s.speaker,
        lines: t.audiobook_studio_cast_lines(n: s.count),
        voice: _speakerVoiceLabel(s.speaker),
        traits: traits ?? '',
        onTap: onTap,
        trailing: rename,
      );
    }
    return FushiListItem(
      key: key,
      leading: avatar,
      title: Text(s.speaker),
      subtitle: Text(
        <String>[
          '${t.audiobook_studio_cast_lines(n: s.count)}'
              ' · ${_speakerVoiceLabel(s.speaker)}',
          ?traits,
        ].join('\n'),
      ),
      isThreeLine: traits != null,
      onTap: onTap,
      trailing: rename,
    );
  }

  // ③ 生成：前两步回顾 + 校对 / 停顿 / 响度；开始按钮常驻在侧栏 / 底栏。

  List<Widget> _generateSlivers(BuildContext context) {
    final TtsVoicePreset? preset = _preset;
    final ({int sentences, int chars}) totals = _selectedTotals;
    const Widget chevron = FushiRowChevron();
    return <Widget>[
      _box(
        AdaptiveSettingsSection(
          key: const ValueKey<String>('tts-studio-recap'),
          children: <Widget>[
            AdaptiveSettingsRow(
              key: const ValueKey<String>('tts-studio-recap-voice'),
              icon: FushiIcons.voice,
              showIcon: true,
              title: t.audiobook_studio_voice,
              subtitle: preset == null
                  ? t.audiobook_studio_no_voice
                  : ttsVoiceDisplayName(preset),
              onTap: () => _selectStep(TtsStudioStep.content),
              trailing: chevron,
            ),
            AdaptiveSettingsRow(
              key: const ValueKey<String>('tts-studio-recap-chapters'),
              icon: FushiIcons.checklist,
              showIcon: true,
              title: t.audiobook_studio_chapters,
              subtitle:
                  '$_chapterRatio · ${t.audiobook_studio_summary(sentences: totals.sentences, chars: totals.chars)}',
              onTap: () => _selectStep(TtsStudioStep.content),
              trailing: chevron,
            ),
            if (_castSummary case final String cast)
              AdaptiveSettingsRow(
                key: const ValueKey<String>('tts-studio-recap-cast'),
                icon: FushiIcons.audiobook,
                showIcon: true,
                title: t.audiobook_studio_cast,
                subtitle: cast,
                onTap: () => _selectStep(TtsStudioStep.cast),
                trailing: chevron,
              ),
          ],
        ),
      ),
      _box(
        AdaptiveSettingsSection(
          key: const ValueKey<String>('tts-studio-options'),
          children: <Widget>[
            AdaptiveSettingsSwitchRow(
              key: const ValueKey<String>('tts-studio-verify'),
              title: t.audiobook_studio_verify,
              subtitle: isAsrSupported
                  ? t.audiobook_studio_verify_hint
                  : t.audiobook_studio_verify_unavailable,
              value: _verify && isAsrSupported,
              onChanged: isAsrSupported
                  ? (bool v) => setState(() => _verify = v)
                  : null,
            ),
            AdaptiveSettingsRow(
              key: const ValueKey<String>('tts-studio-pause'),
              title: t.audiobook_studio_pause,
              subtitle: t.audiobook_studio_pause_hint,
              onTap: () => unawaited(_pickPause()),
              trailing: Text(
                ttsPausePresetLabel(_pause),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: fushiNeutralSecondaryForeground(context),
                ),
              ),
            ),
            AdaptiveSettingsSwitchRow(
              key: const ValueKey<String>('tts-studio-opus'),
              title: t.audiobook_studio_opus,
              subtitle: t.audiobook_studio_opus_hint,
              value: _opus,
              onChanged: (bool v) => setState(() => _opus = v),
            ),
            AdaptiveSettingsSwitchRow(
              key: const ValueKey<String>('tts-studio-loudness'),
              title: t.audiobook_studio_loudness,
              subtitle: t.audiobook_studio_loudness_hint,
              value: _loudness,
              onChanged: (bool v) {
                setState(() => _loudness = v);
                unawaited(_refreshAudioStates());
              },
            ),
          ],
        ),
      ),
      // 导入的有声书整组被替换；制作出来的有声书没选的章保留，写明保留几章。
      if (_existing.kind == TtsExistingAudiobookKind.imported)
        _box(
          _notice(
            'tts-studio-replace-warning',
            t.audiobook_studio_replace_warning,
            FushiNoticeSeverity.warning,
          ),
        ),
      if (_keptCount > 0)
        _box(
          _notice(
            'tts-studio-chapters-kept',
            t.audiobook_studio_chapters_kept(n: _keptCount),
            FushiNoticeSeverity.info,
          ),
        ),
    ];
  }

  // ④ 结果：任务卡 + 校对标出的句子 + 重新生成 + 导出。

  List<Widget> _resultSlivers(BuildContext context, TtsRenderJob? job) {
    final Widget export = _exportSection(job);
    if (job == null) {
      return <Widget>[
        _box(
          _notice(
            'tts-studio-no-job',
            t.audiobook_studio_hint,
            FushiNoticeSeverity.info,
          ),
        ),
        _box(export),
      ];
    }
    if (_regenJobId != job.id) {
      _regenJobId = job.id;
      _regenSelected.clear();
    }
    // 任务每换一种结束状态就重读一次未配音账本（任务结束时才落盘）。
    final String syncKey = '${job.id}:${job.status.name}';
    if (job.isTerminal && _unvoicedSyncKey != syncKey) {
      _unvoicedSyncKey = syncKey;
      // 任务结束（做完入库 / 失败）：有声书的章可能变了。
      unawaited(_reloadExisting());
      unawaited(
        _loadUnvoicedCount().then((int n) {
          if (mounted && n != _unvoicedCount) {
            setState(() => _unvoicedCount = n);
          }
        }),
      );
    }
    return <Widget>[
      _box(_jobCard(context, job)),
      if (_unvoicedCount > 0)
        _box(
          AdaptiveSettingsSection(
            key: const ValueKey<String>('tts-studio-unvoiced'),
            children: <Widget>[
              AdaptiveSettingsRow(
                key: const ValueKey<String>('tts-studio-unvoiced-open'),
                icon: FushiIcons.warning,
                showIcon: true,
                title: t.audiobook_studio_unvoiced_count(n: _unvoicedCount),
                subtitle: t.audiobook_studio_unvoiced_hint,
                onTap: () => unawaited(_openUnvoiced()),
                trailing: const FushiRowChevron(),
              ),
            ],
          ),
        ),
      if (job.loudnessSkipped)
        _box(
          _notice(
            'tts-studio-loudness-skipped',
            t.audiobook_studio_loudness_skipped,
            FushiNoticeSeverity.info,
          ),
        ),
      if (job.status == TtsRenderJobStatus.done) ..._flagsSlivers(context, job),
      _box(export),
    ];
  }

  Widget _exportSection(TtsRenderJob? job) {
    final bool available =
        _hasAudiobook || job?.status == TtsRenderJobStatus.done;
    if (!available || _loaded == null) return const SizedBox.shrink();
    // 流程与「已附加有声书」对话框共用（[AudiobookM4bExportSection]）。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AudiobookPackageExportSection(
          bookKey: widget.bookKey,
          keyPrefix: 'tts-studio-package',
          enabled: job == null || job.isTerminal,
        ),
        const SizedBox(height: 12),
        AudiobookM4bExportSection(
          database: widget.appModel.database,
          bookKey: widget.bookKey,
          keyPrefix: 'tts-studio-export',
          title: _bookTitle,
        ),
      ],
    );
  }

  /// 常驻主操作：任务进行中显示状态 + 进度，否则显示所选章节摘要；外加「开始制作」。
  Widget _footer(
    BuildContext context,
    TtsRenderJob? job, {
    required bool wide,
  }) {
    final bool busy = job != null && !job.isTerminal;
    final ({int sentences, int chars}) totals = _selectedTotals;
    final ThemeData theme = Theme.of(context);
    final Widget status = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          busy
              ? ttsRenderJobStatusText(job)
              : t.audiobook_studio_summary(
                  sentences: totals.sentences,
                  chars: totals.chars,
                ),
          key: const ValueKey<String>('tts-studio-footer-status'),
          maxLines: wide ? 2 : 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: fushiNeutralSecondaryForeground(context),
          ),
        ),
        if (busy) ...<Widget>[
          const SizedBox(height: 6),
          FushiLinearProgressIndicator(
            key: const ValueKey<String>('tts-studio-footer-progress'),
            value: ttsRenderJobProgress(job),
          ),
        ],
      ],
    );
    final Widget start = _startButton(job);
    if (wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[status, const SizedBox(height: 12), start],
      );
    }
    return Row(
      children: <Widget>[
        Expanded(child: status),
        const SizedBox(width: 12),
        start,
      ],
    );
  }

  Widget _startButton(TtsRenderJob? job) {
    // AI 正在改选角表时不收制作（`ttsRenderAdmissionCode`）。
    final bool busy =
        _annotating || _resolvingReferents || (job != null && !job.isTerminal);
    final bool ready =
        !busy &&
        !_starting &&
        !_planning &&
        _voiceUsable &&
        _plan != null &&
        !_plan!.isEmpty &&
        _selected.isNotEmpty;
    return FushiFilledButton.icon(
      key: const ValueKey<String>('tts-studio-start'),
      onPressed: ready ? () => unawaited(_start()) : null,
      icon: const FushiIcon(FushiIcons.play),
      label: Text(t.audiobook_studio_start),
    );
  }

  Widget _jobCard(BuildContext context, TtsRenderJob job) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool retryable =
        job.status == TtsRenderJobStatus.failed ||
        job.status == TtsRenderJobStatus.cancelled;
    final List<TtsVoicePreset> deliveryOffTargets =
        ttsPresetsNeedingDeliveryOff(
          job: job,
          allPresets: _presets,
          cast: _cast,
          series: _series,
        );
    final Color statusColor = switch (job.status) {
      TtsRenderJobStatus.failed => fushiStatusColor(
        context,
        FushiStatusTone.error,
      ),
      TtsRenderJobStatus.done => fushiStatusColor(
        context,
        FushiStatusTone.success,
      ),
      _ => fushiNeutralSecondaryForeground(context),
    };
    return AdaptiveSettingsSection(
      key: const ValueKey<String>('tts-studio-job'),
      children: <Widget>[
        Padding(
          padding: EdgeInsets.fromLTRB(
            tokens.spacing.rowHorizontal,
            12,
            tokens.spacing.rowHorizontal,
            12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                ttsRenderJobStatusText(job),
                key: const ValueKey<String>('tts-studio-job-status'),
                style: Theme.of(
                  context,
                ).textTheme.bodyLarge?.copyWith(color: statusColor),
              ),
              if (!job.isTerminal) ...<Widget>[
                const SizedBox(height: 10),
                FushiLinearProgressIndicator(value: ttsRenderJobProgress(job)),
              ],
            ],
          ),
        ),
        if (!job.isTerminal)
          AdaptiveSettingsRow(
            key: const ValueKey<String>('tts-studio-job-cancel'),
            icon: FushiIcons.stop,
            showIcon: true,
            title: t.audiobook_studio_cancel,
            onTap: () => unawaited(_queue.cancel(job.id)),
          ),
        if (deliveryOffTargets.isNotEmpty)
          AdaptiveSettingsRow(
            key: const ValueKey<String>(
              'tts-studio-job-disable-delivery-instructions',
            ),
            icon: FushiIcons.settings,
            showIcon: true,
            title: t.audiobook_studio_disable_delivery_instructions,
            subtitle: t.audiobook_studio_disable_delivery_instructions_hint,
            onTap: () => unawaited(
              _disableDeliveryInstructionsAndRetry(job, deliveryOffTargets),
            ),
          ),
        if (retryable)
          AdaptiveSettingsRow(
            key: const ValueKey<String>('tts-studio-job-retry'),
            icon: FushiIcons.refresh,
            showIcon: true,
            title: t.audiobook_studio_retry,
            // 续跑按章：编码完的章重试时直接跳过，逐句缓存被淘汰也不影响它们。
            subtitle: t.audiobook_studio_retry_resume_hint,
            onTap: () => unawaited(_retryJob(job.id)),
          ),
      ],
    );
  }

  Future<void> _disableDeliveryInstructionsAndRetry(
    TtsRenderJob job,
    List<TtsVoicePreset> targets,
  ) async {
    final Set<String> targetIds = <String>{
      for (final TtsVoicePreset p in targets) p.id,
    };
    final List<TtsVoicePreset> stored = _tts.store.loadPresets();
    final List<TtsVoicePreset> updated = <TtsVoicePreset>[
      for (final TtsVoicePreset p in stored)
        if (targetIds.contains(p.id))
          p.copyWith(
            params: <String, String>{
              ...p.params,
              OpenAiCompatibleTtsDescriptor.deliveryInstructionsKey:
                  OpenAiCompatibleTtsDescriptor.deliveryOff,
            },
          )
        else
          p,
    ];
    await _tts.store.savePresets(updated);
    if (mounted) {
      _reloadPresets();
      FushiToast.show(
        msg: t.audiobook_studio_disable_delivery_instructions_done,
      );
    }
    await _retryJob(job.id);
  }

  /// 重试任务；这本书正被占着（导入 / 导出 / AI 标注）时说明原因。
  Future<void> _retryJob(String id) async {
    try {
      await _queue.retry(id);
    } on TtsRenderRejected catch (e) {
      FushiToast.show(msg: ttsRenderFailureText(e.reason));
    }
  }

  void _toggleRegen(int sentence) {
    setState(() {
      if (!_regenSelected.remove(sentence)) _regenSelected.add(sentence);
    });
  }

  List<Widget> _flagsSlivers(BuildContext context, TtsRenderJob job) {
    if (!job.verified) {
      return <Widget>[
        _box(
          _notice(
            'tts-studio-flags-unverified',
            t.audiobook_studio_flags_unverified,
            FushiNoticeSeverity.info,
          ),
        ),
      ];
    }
    if (job.flags.isEmpty) {
      return <Widget>[
        _box(
          _notice(
            'tts-studio-flags-none',
            t.audiobook_studio_flags_none,
            FushiNoticeSeverity.success,
          ),
        ),
      ];
    }
    final TtsBookPlan? plan = _plan;
    return <Widget>[
      _pinnedHeader(
        context,
        key: const ValueKey<String>('tts-studio-flags'),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                t.audiobook_studio_flags_title(n: job.flags.length),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            FushiFilledButton.icon(
              key: const ValueKey<String>('tts-studio-regenerate'),
              onPressed: _regenSelected.isEmpty
                  ? null
                  : () => unawaited(_regenerate(job)),
              icon: const FushiIcon(FushiIcons.refresh),
              label: Text(
                t.audiobook_studio_regenerate_selected(
                  n: _regenSelected.length,
                ),
              ),
            ),
          ],
        ),
      ),
      SliverList.builder(
        key: const ValueKey<String>('tts-studio-flag-list'),
        itemCount: job.flags.length,
        itemBuilder: fushiStaggeredItemBuilder(
          (BuildContext context, int index) =>
              _flagRow(context, job, job.flags[index], plan),
        ),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: 16)),
    ];
  }

  Widget _flagRow(
    BuildContext context,
    TtsRenderJob job,
    TtsRenderFlag flag,
    TtsBookPlan? plan,
  ) {
    final bool checked = _regenSelected.contains(flag.sentence);
    return FushiListItem(
      key: ValueKey<String>('tts-studio-flag-${flag.sentence}'),
      selected: checked,
      titleMaxLines: 4,
      title: Text(
        plan != null && flag.sentence < plan.length
            ? plan.sentences[flag.sentence].text
            : '#${flag.sentence + 1}',
      ),
      subtitle: Text(
        '${t.audiobook_studio_heard(text: flag.heard)}'
        ' · ${(flag.similarity * 100).round()}%'
        '${flag.tailVocalization ? ' · ${t.audiobook_studio_tail_vocalization}' : ''}',
      ),
      onTap: () => _toggleRegen(flag.sentence),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          FushiIconButtonControl(
            key: ValueKey<String>('tts-studio-flag-${flag.sentence}-play'),
            tooltip: t.audiobook_studio_play,
            icon: _previewing == flag.sentence
                ? const SizedBox.square(
                    dimension: 18,
                    child: FushiCircularProgressIndicator(strokeWidth: 2),
                  )
                : const FushiIcon(FushiIcons.play),
            onPressed: plan == null || _previewing != null
                ? null
                : () => unawaited(_preview(job, flag.sentence)),
          ),
          ExcludeFocus(
            child: FushiCheckbox(
              value: checked,
              onChanged: (_) => _toggleRegen(flag.sentence),
            ),
          ),
        ],
      ),
    );
  }
}
