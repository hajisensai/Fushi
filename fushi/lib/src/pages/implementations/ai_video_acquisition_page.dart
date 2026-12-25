/// 「AI 下视频」对话页：气泡记录 + 当前问题的 chip + 底部输入框。
///
/// 页面**只渲染** [VideoAcquisitionService] 的状态，不含任何决策：问什么、什么时候提交
/// 都在 reducer 里；chip 点击直接落槽位（永不经 AI），文本才交给 AI 解析。文案全部
/// 从 [VideoAcquisitionSay] / 问题选项的 (slot, id) 取 i18n——AI 的输出里没有自由文本。
///
/// 不挂 Riverpod（与 `VideoDiscoveryResourceSearchPage` 同一姿态）：所有外部能力经
/// service 的端口注入，widget 测试不带 `ProviderScope` 直接 pump。
///
/// 页面只认 [VideoAcquisitionSession] 与它的 [VideoAcquisitionView]：会话可以是本机
/// 的 `VideoAcquisitionService`，也可以是经互联交给电脑代办的远端会话（此时
/// [AiVideoAcquisitionPage.executorLabel] 是那台设备的名字，显示在标题下）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassTextField, LiquidRoundedSuperellipse;
import 'package:fushi/src/pages/implementations/discovery/video/video_discovery_labels.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show fushiFloatingPillDecoration;
import 'package:fushi_engine/media/video/acquisition/video_acquisition_models.dart';
import 'package:fushi/src/media/discovery/discovery_labels.dart'
    show formatDiscoveryBytes;
import 'package:fushi_engine/media/video/acquisition/video_acquisition_reducer.dart';
import 'package:fushi_engine/media/video/acquisition/video_acquisition_view.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi/src/pages/implementations/ai_provider_settings_section.dart'
    show aiFailureText;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/acquisition/remote_video_acquisition_session.dart'
    show
        kRemoteVideoAcquisitionAuthRejected,
        kRemoteVideoAcquisitionCertificateMismatch,
        kRemoteVideoAcquisitionNotPaired;
import 'package:fushi/src/pages/implementations/discovery/discovery_layout.dart'
    show DiscoveryImageCover;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/components/fushi_latest_list.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart'
    show subtitleLanguageNativeName;
import 'package:fushi_engine/media/video/video_library_naming.dart'
    show videoSeasonToken;

class AiVideoAcquisitionPage extends StatefulWidget {
  const AiVideoAcquisitionPage({
    required this.service,
    this.initialQuery,
    this.onConfigureBackend,
    this.executorLabel,
    super.key,
  });

  final VideoAcquisitionSession service;

  /// 入口处已经输入的文字（发现页搜索框）：非空就直接当第一句话发出去。
  final String? initialQuery;

  /// 「去配置下载后端」端口；宿主没接线时失败态只报事实、不渲染按不动的按钮。
  final Future<bool> Function(BuildContext context)? onConfigureBackend;

  /// 会话交给了哪台设备执行（远端代办时非空）；null = 本机。
  final String? executorLabel;

  @override
  State<AiVideoAcquisitionPage> createState() => _AiVideoAcquisitionPageState();
}

class _AiVideoAcquisitionPageState extends State<AiVideoAcquisitionPage>
    with StateResourceScope<AiVideoAcquisitionPage> {
  final TextEditingController _input = TextEditingController();
  final FocusNode _inputFocus = FocusNode(debugLabel: 'ai-video-acquire-input');
  final FushiLatestListController _scroll = FushiLatestListController();

  /// 浮在底部的输入栏占的高度（胶囊 + 上下留白）：对话列表底部留出这么多，
  /// 滚到底时最后一条消息落在输入栏上方。
  static const double _kComposerReserve = 84;

  /// 正文至少这么宽才在右侧常驻条件面板。
  static const double _kPanelMinWidth = 920;
  late VideoAcquisitionView _state = widget.service.view;

  /// 当前问题里「以后默认」勾选框的值（问题切换时重置为 `rememberDefault`）。
  /// 按问题的结构签名判断「切换」：远端会话每次更新都是新解码的对象，按对象身份
  /// 比会把用户刚改的勾选冲掉。
  bool _remember = true;
  String? _rememberFor;

  /// 已经用 SnackBar 报过的失败条目数，避免同一条 failed 重复弹。
  int _reportedFailures = 0;

  @override
  void initState() {
    super.initState();
    ownSubscription(widget.service.views.listen(_onState));
    final String initial = widget.initialQuery?.trim() ?? '';
    if (initial.isNotEmpty && widget.service.view.transcript.isEmpty) {
      unawaited(widget.service.submitText(initial));
    }
  }

  @override
  void dispose() {
    _input.dispose();
    _inputFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onState(VideoAcquisitionView state) {
    if (!mounted) return;
    setState(() => _state = state);
    _reportNewFailure(state);
  }

  /// 失败气泡已经在记录里；SnackBar 只为给一颗**能解决它**的按钮（配置后端 / 重试）。
  void _reportNewFailure(VideoAcquisitionView state) {
    final int failures = state.transcript
        .whereType<VideoAcquisitionAssistantMessage>()
        .where(
          (VideoAcquisitionAssistantMessage m) =>
              m.say.kind == VideoAcquisitionSayKind.failed,
        )
        .length;
    if (failures <= _reportedFailures) return;
    _reportedFailures = failures;
    SnackBarAction? action;
    String message = _sayText(
      state.transcript.whereType<VideoAcquisitionAssistantMessage>().last.say,
    );
    switch (state.failureHint) {
      case VideoAcquisitionFailureHint.configureBackend:
        action = _backendSetupAction();
      case VideoAcquisitionFailureHint.backendNotConfigured:
        message = t.download_backend_not_configured;
        action = _backendSetupAction();
      case VideoAcquisitionFailureHint.retry:
        action = SnackBarAction(
          label: t.retry,
          onPressed: () => unawaited(widget.service.confirm()),
        );
      case VideoAcquisitionFailureHint.none:
        break;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      FushiSnackBar(
        content: Text(message),
        duration: const Duration(seconds: 10),
        action: action,
      ),
    );
  }

  SnackBarAction? _backendSetupAction() {
    final Future<bool> Function(BuildContext context)? configure =
        widget.onConfigureBackend;
    if (configure == null) return null;
    return SnackBarAction(
      label: t.download_backend_setup_start,
      onPressed: () => unawaited(_configureBackendAndRetry(configure)),
    );
  }

  /// 配完后**自动重试提交**（与资源搜索页同一姿态）：用户点这个按钮的意图是「把这次
  /// 下载办成」；返回 false（没配完）或页面已卸载时不重试。
  Future<void> _configureBackendAndRetry(
    Future<bool> Function(BuildContext context) configure,
  ) async {
    final bool configured = await configure(context);
    if (!configured || !mounted) return;
    await widget.service.confirm();
  }

  Future<void> _send() async {
    final String text = _input.text.trim();
    if (text.isEmpty || _state.busy) return;
    _input.clear();
    // 自己发的一句要看得见，哪怕刚才正往上翻着看。
    _scroll.showLatest(context);
    await widget.service.submitText(text);
    if (mounted) _inputFocus.requestFocus();
  }

  Future<void> _choose(VideoAcquisitionQuestion question, String optionId) =>
      widget.service.choose(
        question.slot,
        optionId,
        remember: question.rememberToggle ? _remember : null,
      );

  // ---------------------------------------------------------------------------
  // 文案
  // ---------------------------------------------------------------------------

  String _sayText(VideoAcquisitionSay say) {
    final Map<String, Object?> a = say.args;
    String arg(String key) => '${a[key] ?? ''}';
    // BUG-4270：已有任务管着同一颗种子的条目不算失败，单独补一句「已在队列」。
    String withAlreadyQueued(String text) {
      final Object? n = a['alreadyQueued'];
      return n is int && n > 0
          ? '$text ${t.download_batch_already_queued(n: n)}'
          : text;
    }

    return switch (say.kind) {
      VideoAcquisitionSayKind.greeting => t.ai_video_acquire_greeting,
      VideoAcquisitionSayKind.workNotFound => t.ai_video_acquire_work_not_found(
        query: arg('query'),
      ),
      VideoAcquisitionSayKind.workAliasResolved =>
        t.ai_video_acquire_work_alias_resolved(
          query: arg('query'),
          titles: arg('titles'),
        ),
      VideoAcquisitionSayKind.aiPicked => t.ai_video_acquire_ai_picked(
        title: arg('title'),
        confidence: _percent(a['confidence']),
      ),
      VideoAcquisitionSayKind.workChosen => t.ai_video_acquire_work_chosen(
        title: arg('title'),
      ),
      VideoAcquisitionSayKind.alreadyInLibrary =>
        a['highestEpisode'] == null
            ? t.ai_video_acquire_already_in_library(title: arg('title'))
            : t.ai_video_acquire_already_in_library_episode(
                title: arg('title'),
                episode: arg('highestEpisode'),
              ),
      VideoAcquisitionSayKind.alreadySubscribed =>
        t.ai_video_acquire_already_subscribed(title: arg('title')),
      VideoAcquisitionSayKind.airingUnknown =>
        t.ai_video_acquire_airing_unknown,
      VideoAcquisitionSayKind.subtitleLanguageResolved =>
        t.ai_video_acquire_subtitle_resolved(
          language: _languageLabel(arg('language')),
          evidence: _evidenceLabel(arg('evidence')),
        ),
      VideoAcquisitionSayKind.subtitleLanguageUnresolved =>
        t.ai_video_acquire_subtitle_unresolved,
      VideoAcquisitionSayKind.subtitleLanguageRemembered =>
        t.ai_video_acquire_subtitle_remembered(
          language: _languageLabel(arg('language')),
        ),
      VideoAcquisitionSayKind.summary => _summaryText(a),
      VideoAcquisitionSayKind.noMoreVersions =>
        t.ai_video_acquire_no_more_versions,
      VideoAcquisitionSayKind.recommendation => _recommendationText(a),
      VideoAcquisitionSayKind.submitted =>
        a['mode'] == VideoAcquisitionMode.subscribe.name
            ? t.ai_video_acquire_submitted_subscribe
            : withAlreadyQueued(
                t.ai_video_acquire_submitted_download(count: arg('count')),
              ),
      VideoAcquisitionSayKind.failed => t.ai_video_acquire_failed(
        message: _failureText(arg('message')),
      ),
      VideoAcquisitionSayKind.franchiseSearching =>
        t.ai_video_acquire_franchise_searching(title: arg('title')),
      VideoAcquisitionSayKind.franchiseFound =>
        t.ai_video_acquire_franchise_found(
          name: arg('name'),
          series: arg('series'),
          movies: arg('movies'),
        ),
      VideoAcquisitionSayKind.franchiseTruncated =>
        t.ai_video_acquire_franchise_truncated(name: arg('name')),
      VideoAcquisitionSayKind.franchiseProgress =>
        t.ai_video_acquire_franchise_progress(
          name: arg('name'),
          series: arg('series'),
          movies: arg('movies'),
        ),
      VideoAcquisitionSayKind.franchiseNotFound =>
        t.ai_video_acquire_franchise_not_found(title: arg('title')),
      VideoAcquisitionSayKind.franchiseUnavailable =>
        t.ai_video_acquire_franchise_unavailable(title: arg('title')),
      VideoAcquisitionSayKind.franchiseReady =>
        t.ai_video_acquire_franchise_ready(
          ready: arg('ready'),
          total: arg('total'),
        ),
      VideoAcquisitionSayKind.franchiseSubmitted => withAlreadyQueued(
        t.ai_video_acquire_franchise_submitted(
          downloads: arg('downloads'),
          subscriptions: arg('subscriptions'),
          failed: arg('failed'),
        ),
      ),
      VideoAcquisitionSayKind.cancelled => t.ai_video_acquire_cancelled,
      VideoAcquisitionSayKind.aiUnavailable =>
        t.ai_video_acquire_ai_unavailable(reason: aiFailureText(arg('code'))),
      VideoAcquisitionSayKind.unclear => t.ai_video_acquire_unclear,
      VideoAcquisitionSayKind.question => '',
    };
  }

  /// reducer 的固定失败键翻成人话；其余（已脱敏的来源 / 后端消息）原样。
  String _failureText(String message) => switch (message) {
    kVideoAcquisitionFailureNoCandidates =>
      t.ai_video_acquire_failure_no_candidates,
    kVideoAcquisitionFailureNoPlannableVersion =>
      t.ai_video_acquire_failure_no_plannable_version,
    kVideoAcquisitionFailureNoSources => t.ai_video_acquire_failure_no_sources,
    kVideoAcquisitionFailureNothingSelected =>
      t.ai_video_acquire_failure_nothing_selected,
    kVideoAcquisitionFailureRemoteUnavailable =>
      t.ai_video_acquire_failure_remote_unavailable,
    kRemoteVideoAcquisitionAuthRejected =>
      t.interconnect_host_failure_auth_rejected,
    kRemoteVideoAcquisitionCertificateMismatch =>
      t.interconnect_host_failure_certificate_mismatch,
    kRemoteVideoAcquisitionNotPaired => t.interconnect_host_failure_not_paired,
    _ => message,
  };

  /// 「哪个最好」的回答（BUG-2933）：理由（按偏好排序 / 按用户给的条件）与
  /// 结果（就是当前这个 / 已切换过去）两维正交，各一句模板。
  String _recommendationText(Map<String, Object?> a) {
    final String index = '${a['index'] ?? ''}';
    final bool current = a['current'] == true;
    if (a['byCriteria'] == true) {
      return current
          ? t.ai_video_acquire_recommend_criteria_current(index: index)
          : t.ai_video_acquire_recommend_criteria_switch(index: index);
    }
    return current
        ? t.ai_video_acquire_recommend_preference_current(index: index)
        : t.ai_video_acquire_recommend_preference_switch(index: index);
  }

  /// 一个版本的可比较事实（`videoAcquisitionVersionArgs`）：当前版本卡与候选版本
  /// chip 共用，两处说法一致才比得出差别（BUG-2958）。
  String _versionBody(Map<String, Object?> a) {
    final String version = <String>[
      for (final String key in const <String>[
        'releaseGroup',
        'resolution',
        'source',
        'traits',
        'provider',
      ])
        if ('${a[key] ?? ''}'.isNotEmpty) '${a[key]}',
    ].join(' · ');
    return a['batch'] == true
        ? t.ai_video_acquire_summary_batch(
            version: version,
            seeders: '${a['seeders'] ?? 0}',
          )
        : t.ai_video_acquire_summary(
            version: version,
            count: '${a['count'] ?? 0}',
            seeders: '${a['seeders'] ?? 0}',
          );
  }

  String _summaryText(Map<String, Object?> a) {
    final List<String> lines = <String>[
      _versionBody(a),
      <String>[
        if (a['total'] is int && (a['total']! as int) > 1)
          t.ai_video_acquire_summary_position(
            index: '${a['index']}',
            total: '${a['total']}',
          ),
        if (a['bytesPerEpisode'] is int)
          t.ai_video_acquire_summary_size(
            size: formatDiscoveryBytes(a['bytesPerEpisode']! as int),
          ),
      ].join(' · '),
    ];
    final Object? missing = a['missing'];
    if (missing is List && missing.isNotEmpty) {
      lines.add(
        t.ai_video_acquire_summary_missing(episodes: missing.join(', ')),
      );
    }
    return lines.where((String line) => line.isNotEmpty).join('\n');
  }

  String _questionText(VideoAcquisitionQuestion q) => switch (q.slot) {
    VideoAcquisitionSlot.work => t.ai_video_acquire_ask_work,
    VideoAcquisitionSlot.season => t.ai_video_acquire_ask_season,
    VideoAcquisitionSlot.mode => t.ai_video_acquire_ask_mode,
    VideoAcquisitionSlot.quality => t.ai_video_acquire_ask_quality,
    VideoAcquisitionSlot.subtitleLanguage =>
      t.ai_video_acquire_ask_subtitle_language,
    VideoAcquisitionSlot.targetSource => t.ai_video_acquire_ask_target_source,
    VideoAcquisitionSlot.resource => t.ai_video_acquire_ask_resource,
    VideoAcquisitionSlot.resolutionFallback =>
      t.ai_video_acquire_ask_resolution_fallback(
        wanted: '${q.args['wanted'] ?? ''}',
      ),
    VideoAcquisitionSlot.subscribeFallback =>
      t.ai_video_acquire_ask_subscribe_fallback,
    VideoAcquisitionSlot.presence => t.ai_video_acquire_ask_presence,
    // 清单卡上方已经有 franchiseReady 那句说明，问句本身不再重复。
    VideoAcquisitionSlot.franchise => '',
    VideoAcquisitionSlot.franchiseFallback =>
      t.ai_video_acquire_ask_franchise_fallback(
        title: '${q.args['title'] ?? ''}',
      ),
  };

  String _optionLabel(VideoAcquisitionSlot slot, VideoAcquisitionOption o) {
    if (o.label != null) return o.label!;
    switch (o.id) {
      case kVideoAcquisitionOptionConfirm:
        return t.ai_video_acquire_option_confirm;
      case kVideoAcquisitionOptionNext:
        return t.ai_video_acquire_option_next;
      case kVideoAcquisitionOptionCancel:
        return t.cancel;
      case kVideoAcquisitionOptionContinue:
        return t.ai_video_acquire_option_continue;
      case kVideoAcquisitionOptionNone:
        return t.ai_video_acquire_option_none;
      case kVideoAcquisitionOptionAll:
        return t.ai_video_acquire_option_all;
      case kVideoAcquisitionOptionLatest:
        return t.ai_video_acquire_option_latest;
      case kVideoAcquisitionOptionSubmitAll:
        return t.ai_video_acquire_option_submit_all(
          count:
              '${_state.franchise.where((VideoAcquisitionFranchiseRowView r) => r.submittable).length}',
        );
    }
    if (o.id.startsWith(kVideoAcquisitionOptionAltPrefix)) {
      return _alternativeLabel(o);
    }
    return switch (slot) {
      VideoAcquisitionSlot.mode || VideoAcquisitionSlot.subscribeFallback =>
        o.id == VideoAcquisitionMode.subscribe.name
            ? t.ai_video_acquire_option_subscribe
            : t.ai_video_acquire_option_download,
      VideoAcquisitionSlot.quality => _qualityLabel(o.id),
      VideoAcquisitionSlot.subtitleLanguage => _languageLabel(o.id),
      VideoAcquisitionSlot.season => switch (int.tryParse(o.id)) {
        final int season => videoSeasonToken(season),
        null => o.id,
      },
      _ => o.id,
    };
  }

  /// 候选版本 chip：与当前版本卡同一份事实（组 · 分辨率 · 片源 · 编码 · 站点 ·
  /// 集数 / 合集 · 做种 · 每集体积）。旧 host 的选项不带 args，退回它投影好的
  /// 字面量标签。
  String _alternativeLabel(VideoAcquisitionOption o) {
    if (o.args.isNotEmpty) {
      return <String>[
        _versionBody(o.args),
        if (o.args['bytesPerEpisode'] is int)
          t.ai_video_acquire_summary_size(
            size: formatDiscoveryBytes(o.args['bytesPerEpisode']! as int),
          ),
      ].join(' · ');
    }
    final int? index = int.tryParse(
      o.id.substring(kVideoAcquisitionOptionAltPrefix.length),
    );
    if (index == null ||
        index < 0 ||
        index >= _state.alternativeLabels.length) {
      return o.id;
    }
    return _state.alternativeLabels[index];
  }

  /// 作品候选的副标题：reducer 给的年份 / 原名 + 这里翻译的类别。
  String? _workHint(VideoAcquisitionOption o) {
    final int? index = int.tryParse(o.id);
    if (index == null ||
        index < 0 ||
        index >= _state.workCandidateCategories.length) {
      return o.hint;
    }
    final VideoDiscoveryCategory? kind = _state.workCandidateCategories[index];
    if (kind == null) return o.hint;
    final String category = videoDiscoveryCategoryLabel(kind);
    return o.hint == null ? category : '${o.hint} · $category';
  }

  String _workActionLabel(String id) {
    if (id == kVideoAcquisitionOptionNone) {
      return t.ai_video_acquire_action_change_work;
    }
    return switch (VideoAcquisitionScope.fromStorageKey(
      id.substring(kVideoAcquisitionOptionScopePrefix.length),
    )) {
      VideoAcquisitionScope.franchise => t.ai_video_acquire_action_scope_all,
      VideoAcquisitionScope.franchiseMovies =>
        t.ai_video_acquire_action_scope_movies,
      VideoAcquisitionScope.franchiseSeries =>
        t.ai_video_acquire_action_scope_series,
      VideoAcquisitionScope.work => t.ai_video_acquire_action_scope_work,
      null => id,
    };
  }

  String _languageLabel(String code) => switch (code) {
    kVideoAcquisitionSubtitleOriginal =>
      t.ai_video_download_subtitle_language_original,
    kVideoAcquisitionSubtitleNone => t.ai_video_download_subtitle_language_none,
    _ => subtitleLanguageNativeName(code),
  };

  String _evidenceLabel(String evidence) => switch (evidence) {
    'originalLanguage' => t.ai_video_acquire_evidence_original_language,
    'countries' => t.ai_video_acquire_evidence_countries,
    'titleScript' => t.ai_video_acquire_evidence_title_script,
    _ => evidence,
  };

  static String _percent(Object? confidence) {
    final double value = switch (confidence) {
      num n => n.toDouble(),
      _ => 0,
    };
    return '${(value * 100).round()}%';
  }

  // ---------------------------------------------------------------------------
  // 渲染
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final VideoAcquisitionQuestion? question = _state.question;
    final String? questionKey = question == null
        ? null
        : '${question.slot.name}|'
              '${question.options.map((VideoAcquisitionOption o) => o.id).join(',')}|'
              '${_state.transcript.length}';
    if (questionKey != _rememberFor) {
      _rememberFor = questionKey;
      _remember = question?.rememberDefault ?? true;
    }
    final bool finished = _state.finished;
    final bool submitting = _state.stage == VideoAcquisitionStage.submitting;
    // 提交在飞时不许退出：返回会让用户以为「没下」，而入队仍在后台继续。
    return PopScope(
      canPop: !submitting,
      // 统一页面壳：M3E 浮动页头 / Apple 大标题；远端代办时执行设备作副标题。
      child: FushiPageScaffold(
        title: t.ai_video_acquire_title,
        subtitle: widget.executorLabel == null
            ? null
            : t.ai_video_acquire_remote_executor(device: widget.executorLabel!),
        actions: <Widget>[
          // 说到一半想换一部：清空从头来。结束后对话末尾另有「再下一部」。
          if (_state.stage != VideoAcquisitionStage.idle && !finished)
            FushiIconButton(
              key: const ValueKey<String>('ai-video-acquire-restart'),
              icon: FushiIcons.restart,
              tooltip: t.ai_video_acquire_start_over,
              label: t.ai_video_acquire_start_over,
              enabled: !_state.busy && !submitting,
              onTap: _state.busy || submitting
                  ? null
                  : () => unawaited(widget.service.restart()),
            ),
        ],
        // 对话流铺满左栏，输入栏浮在它底部；宽窗右侧一块面板列出已定下的条件。
        // 列表底部留出输入栏的高度，最后一条消息不会被压住。
        body: SafeArea(
          top: false,
          bottom: false,
          child: LayoutBuilder(
            builder: (BuildContext bodyContext, BoxConstraints constraints) {
              final bool wide = constraints.maxWidth >= _kPanelMinWidth;
              // 页头浮在对话流上（脚手架默认 extendBodyBehindHeader）：顶部让位
              // 从 body 子树的 context 读（State 的 context 在脚手架之上）。
              final double top =
                  tokens.spacing.gap + MediaQuery.paddingOf(bodyContext).top;
              final Widget conversation = Stack(
                children: <Widget>[
                  Positioned.fill(
                    child: _transcriptList(
                      padding: EdgeInsets.fromLTRB(
                        tokens.spacing.page,
                        top,
                        tokens.spacing.page,
                        _kComposerReserve + bottomSafeInsetOf(context),
                      ),
                      question: finished ? null : question,
                      finished: finished,
                      sidePanel: wide,
                    ),
                  ),
                  // 结束后照样能打字：直接说下一部就是「再下一部」。
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: _composer(context, enabled: !_state.busy),
                  ),
                ],
              );
              if (!wide) return conversation;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(child: conversation),
                  const SizedBox(width: 24),
                  SizedBox(
                    width: 320,
                    child: SingleChildScrollView(
                      primary: false,
                      padding: EdgeInsets.only(
                        top: top,
                        bottom: 16 + bottomSafeInsetOf(context),
                      ),
                      child: _selectionPanel(
                        context,
                        finished ? null : question,
                      ),
                    ),
                  ),
                  SizedBox(width: tokens.spacing.page),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// 挑中一个版本、等用户点头：这时「就这个 / 换一个版本」在条件面板上。
  static bool _confirmsResource(VideoAcquisitionQuestion? question) =>
      question?.slot == VideoAcquisitionSlot.resource;

  /// 「准备下载」：把会话里已经定下来的条件列出来，本身不做任何判断。
  Widget _selectionPanel(
    BuildContext context,
    VideoAcquisitionQuestion? question,
  ) {
    final VideoAcquisitionSelectionView? selection = _state.selection;
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextStyle muted = context.fushiType.bodyMedium.copyWith(
      color: cs.onSurfaceVariant,
    );
    final List<(String, String)> rows = selection == null
        ? const <(String, String)>[]
        : _selectionRows(selection);
    final String poster = selection?.posterUrl?.trim() ?? '';
    return FushiCard(
      key: const ValueKey<String>('ai-video-acquire-selection'),
      padding: const EdgeInsets.all(24),
      borderRadius: BorderRadius.circular(24),
      color: _ChatSurface.of(context).neutral,
      child: FushiAnimatedSize(
        duration: fushiMotionDuration(context, FushiMotion.medium),
        curve: FushiMotion.standard,
        alignment: AlignmentDirectional.topStart,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              t.ai_video_acquire_panel_title,
              style: context.fushiType.titleLargeEmphasized,
            ),
            const SizedBox(height: 12),
            if (selection == null)
              Text(t.ai_video_acquire_panel_empty, style: muted)
            else ...<Widget>[
              if (poster.isNotEmpty) ...<Widget>[
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: _workPoster(poster, width: 120),
                ),
                const SizedBox(height: 14),
              ],
              Text(
                <String>[
                  selection.title,
                  if (selection.season case final int season)
                    t.collection_episode_link_season(number: season),
                ].join(' · '),
                style: context.fushiType.titleMediumEmphasized,
              ),
              const SizedBox(height: 8),
              for (final (String label, String value) in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SizedBox(width: 76, child: Text(label, style: muted)),
                      Expanded(
                        child: Text(value, style: context.fushiType.bodyMedium),
                      ),
                    ],
                  ),
                ),
            ],
            if (_confirmsResource(question))
              for (final VideoAcquisitionOption option in question!.options)
                if (option.id == kVideoAcquisitionOptionConfirm)
                  Padding(
                    padding: const EdgeInsets.only(top: 20),
                    child: FushiPressScale(
                      scale: 0.97,
                      child: FushiFilledButton.icon(
                        key: _optionKey(question, option),
                        size: FushiButtonSize.m,
                        onPressed: _state.busy
                            ? null
                            : () => unawaited(_choose(question, option.id)),
                        icon: const FushiIcon(FushiIcons.check),
                        label: Text(_optionLabel(question.slot, option)),
                      ),
                    ),
                  )
                else if (option.id == kVideoAcquisitionOptionNext)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: FushiPressScale(
                      scale: 0.97,
                      child: FushiFilledButton.tonal(
                        key: _optionKey(question, option),
                        onPressed: _state.busy
                            ? null
                            : () => unawaited(_choose(question, option.id)),
                        child: Text(t.ai_video_acquire_panel_change_version),
                      ),
                    ),
                  ),
          ],
        ),
      ),
    );
  }

  List<(String, String)> _selectionRows(
    VideoAcquisitionSelectionView selection,
  ) => <(String, String)>[
    if (selection.mode case final VideoAcquisitionMode mode)
      (
        t.ai_video_acquire_panel_mode,
        mode == VideoAcquisitionMode.subscribe
            ? t.ai_video_acquire_option_subscribe
            : t.ai_video_acquire_option_download,
      ),
    if (selection.releaseGroup case final String group)
      (t.subscription_edit_release_group, group),
    if (selection.quality case final String quality)
      (t.ai_video_acquire_panel_quality, _qualityLabel(quality)),
    if (selection.subtitleLanguage case final String language)
      (t.ai_video_download_subtitle_language, _languageLabel(language)),
    if (selection.bytesPerEpisode case final int bytes)
      (
        t.ai_video_acquire_panel_size,
        t.ai_video_acquire_summary_size(size: formatDiscoveryBytes(bytes)),
      ),
    if (selection.targetLabel case final String target)
      (t.ai_video_acquire_panel_target, target),
  ];

  String _qualityLabel(String key) =>
      switch (VideoAcquisitionQuality.fromStorageKey(key)) {
        VideoAcquisitionQuality.best => t.ai_video_download_quality_best,
        VideoAcquisitionQuality.any => t.ai_video_download_quality_any,
        _ => key,
      };

  Widget _workPoster(String url, {required double width}) => SizedBox(
    width: width,
    child: AspectRatio(
      aspectRatio: 7 / 10,
      child: ShelfCoverMaterialScope(
        material: ShelfCoverMaterial.glossyPoster,
        child: ShelfCoverFrame(
          density: width < 100
              ? ShelfCoverDensity.compact
              : ShelfCoverDensity.regular,
          child: DiscoveryImageCover(
            image: url.isEmpty ? null : AppCachedHttpImage(url),
            placeholderIcon: FushiIcons.video,
          ),
        ),
      ),
    ),
  );

  /// 对话流：消息在前，当前要用户处理的卡片 / 按钮 / 进度跟在后面。
  Widget _transcriptList({
    required EdgeInsets padding,
    required VideoAcquisitionQuestion? question,
    required bool finished,
    required bool sidePanel,
  }) {
    const Key listKey = ValueKey<String>('ai-video-acquire-transcript');
    final List<VideoAcquisitionMessage> transcript = _state.transcript;
    // 消息只追加，下标就是稳定身份；后面几块各有固定名字。
    final List<(Object, Widget)> items = <(Object, Widget)>[
      if (transcript.isEmpty) ...<(Object, Widget)>[
        ('greeting', _greetingHeader(context)),
        (
          'greeting-bubble',
          _assistantBubble(context, Text(t.ai_video_acquire_greeting)),
        ),
      ],
      for (final (int i, VideoAcquisitionMessage message) in transcript.indexed)
        (i, _message(context, message)),
      if (_state.franchise.isNotEmpty) ('franchise', _franchiseCard(context)),
      // 没有侧栏的窄窗：要点头提交时把条件面板放进对话里。
      if (!sidePanel && _confirmsResource(question))
        ('selection', _inlineSelection(context, question)),
      if (question != null) ('question', _questionChips(context, question)),
      if (_state.workActions.isNotEmpty) ('actions', _workActions(context)),
      if (finished) ('restart', _restartChip()),
      if (_state.busy) ('busy', _busyIndicator(context)),
    ];
    if (transcript.isEmpty) {
      // 还没开始说话：引导内容从头看起，不套「停在最新」的列表。
      return ListView(
        key: listKey,
        primary: false,
        padding: padding,
        children: <Widget>[for (final (_, Widget child) in items) child],
      );
    }
    return FushiLatestList(
      key: listKey,
      controller: _scroll,
      padding: padding,
      itemCount: items.length,
      idAt: (int i) => items[i].$1,
      itemBuilder: (BuildContext _, int i) => items[i].$2,
    );
  }

  Widget _inlineSelection(
    BuildContext context,
    VideoAcquisitionQuestion? question,
  ) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: _selectionPanel(context, question),
      ),
    ),
  );

  Widget _message(BuildContext context, VideoAcquisitionMessage message) =>
      switch (message) {
        VideoAcquisitionUserMessage(:final String text) => _userBubble(
          context,
          text,
        ),
        VideoAcquisitionAssistantMessage(
          :final VideoAcquisitionSay say,
          question: final VideoAcquisitionQuestion? q,
        ) =>
          _assistantBubble(
            context,
            Text(
              q != null && say.kind == VideoAcquisitionSayKind.question
                  ? _questionText(q)
                  : _sayText(say),
            ),
          ),
      };

  Widget _restartChip() => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Align(
      alignment: Alignment.centerLeft,
      child: FushiActionChipControl(
        key: const ValueKey<String>('ai-video-acquire-restart'),
        avatar: const FushiIcon(FushiIcons.add, size: 16),
        label: Text(t.ai_video_acquire_restart),
        onPressed: () => unawaited(widget.service.restart()),
      ),
    ),
  );

  Widget _busyIndicator(BuildContext context) => FushiStaggeredEntrance(
    index: 0,
    child: Padding(
      padding: EdgeInsets.only(top: FushiDesignTokens.of(context).spacing.gap),
      child: const FushiLinearProgressIndicator(
        key: ValueKey<String>('ai-video-acquire-busy'),
      ),
    ),
  );

  Widget _userBubble(BuildContext context, String text) =>
      _bubble(context, fromUser: true, child: Text(text));

  Widget _assistantBubble(BuildContext context, Widget child) =>
      _bubble(context, fromUser: false, child: child);

  /// 聊天气泡（内容层实色，不是玻璃）：
  /// - MD3：用户 = 主题色实底、AI = 浮在页面底上的浅底（[_ChatSurface]）；
  /// - Apple（iMessage）：用户 = 强调色实底 + onAccent、AI = secondarySystemFill
  ///   + label；
  /// - 墨水屏：不靠底色区分（灰阶下塌掉），改用前景色细描边。
  ///
  /// 大圆角，发送方那一侧的下角收小，读作「从这一边说出来」；宽度最多占
  /// 内容区 78%，长句换行而不是横贯全屏。
  Widget _bubble(
    BuildContext context, {
    required bool fromUser,
    required Widget child,
  }) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final _ChatSurface colors = _ChatSurface.of(context);
    final Color fill = fromUser ? colors.user : colors.neutral;
    final Color foreground = fromUser ? colors.onUser : colors.onNeutral;
    const Radius big = Radius.circular(22);
    const Radius tail = Radius.circular(8);
    final double maxWidth = MediaQuery.sizeOf(context).width * 0.78;
    // 新消息挂载时弹入（淡入 + 弹簧上移）；已显示的气泡 rebuild 不重播。
    // 不包 FushiEntranceScope：窗口常开，对话里每条新消息都该有进场。
    return FushiStaggeredEntrance(
      index: 0,
      child: _bubbleBody(
        context,
        fromUser: fromUser,
        fill: fill,
        foreground: foreground,
        border: eink ? Border.all(color: scheme.onSurface) : null,
        big: big,
        tail: tail,
        maxWidth: maxWidth,
        child: child,
      ),
    );
  }

  Widget _bubbleBody(
    BuildContext context, {
    required bool fromUser,
    required Widget child,
    required Color fill,
    required Color foreground,
    required Border? border,
    required Radius big,
    required Radius tail,
    required double maxWidth,
  }) {
    return Align(
      alignment: fromUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(top: 14),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxWidth < 640 ? maxWidth : 640,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.only(
                topLeft: big,
                topRight: big,
                bottomLeft: fromUser ? big : tail,
                bottomRight: fromUser ? tail : big,
              ),
              border: border,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: DefaultTextStyle.merge(
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: foreground,
                  height: 1.35,
                ),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Key _optionKey(VideoAcquisitionQuestion q, VideoAcquisitionOption o) =>
      ValueKey<String>('ai-video-acquire-option-${q.slot.name}-${o.id}');

  Widget _questionChips(BuildContext context, VideoAcquisitionQuestion q) {
    final bool confirm = _confirmsResource(q);
    final List<Widget> chips = <Widget>[
      // hint 已经拼进 label，不再另套 Tooltip：hint 为空时那是一个悬停出空气泡的
      // 提示框，有 hint 时又是同一句话说两遍。
      for (final (int i, VideoAcquisitionOption option) in q.options.indexed)
        // 「就这个 / 换一个版本」在条件面板上，这里只剩其它选项。
        if (confirm &&
            (option.id == kVideoAcquisitionOptionConfirm ||
                option.id == kVideoAcquisitionOptionNext))
          ...const <Widget>[]
        else if (q.slot == VideoAcquisitionSlot.work &&
            _workCandidateIndex(option) != null)
          _workCandidate(
            context,
            q,
            option,
            preselected: q.preselectedIndex == i,
          )
        else
          FushiActionChipControl(
            key: _optionKey(q, option),
            avatar: q.preselectedIndex == i
                ? const FushiIcon(FushiIcons.star, size: 16)
                : null,
            label: Text(switch (option.hint) {
              null => _optionLabel(q.slot, option),
              final String hint => '${_optionLabel(q.slot, option)} · $hint',
            }),
            onPressed: _state.busy
                ? null
                : () => unawaited(_choose(q, option.id)),
          ),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: chips,
          ),
          if (q.rememberToggle)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  FushiCheckbox(
                    key: const ValueKey<String>('ai-video-acquire-remember'),
                    value: _remember,
                    onChanged: (bool? value) =>
                        setState(() => _remember = value ?? false),
                  ),
                  Text(t.ai_video_acquire_remember_default),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 选项对应第几个作品候选；「都不是」之类的动作项为 null。
  int? _workCandidateIndex(VideoAcquisitionOption o) {
    final int? index = int.tryParse(o.id);
    return index != null &&
            index >= 0 &&
            index < _state.workCandidateCategories.length
        ? index
        : null;
  }

  /// 一个作品候选：海报 + 作品名 + 年份 / 类别；AI 倾向的那部带勾并描主题色边。
  Widget _workCandidate(
    BuildContext context,
    VideoAcquisitionQuestion q,
    VideoAcquisitionOption option, {
    required bool preselected,
  }) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final int index = _workCandidateIndex(option)!;
    final String poster = index < _state.workCandidatePosters.length
        ? _state.workCandidatePosters[index]?.trim() ?? ''
        : '';
    final String? hint = _workHint(option);
    return SizedBox(
      width: 310,
      child: FushiPressScale(
        scale: 0.98,
        child: FushiCard(
          key: _optionKey(q, option),
          padding: const EdgeInsets.all(8),
          borderRadius: BorderRadius.circular(18),
          color: _ChatSurface.of(context).neutral,
          borderColor: preselected ? cs.primary : null,
          onTap: _state.busy ? null : () => unawaited(_choose(q, option.id)),
          child: Row(
            children: <Widget>[
              _workPoster(poster, width: 56),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      _optionLabel(q.slot, option),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.fushiType.titleSmallEmphasized,
                    ),
                    if (hint != null)
                      Text(
                        hint,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.fushiType.bodySmall.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              if (preselected)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: FushiIcon(
                    FushiIcons.filled(FushiIcons.success),
                    size: 22,
                    color: cs.primary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 作品操作条：换一部 / 整个系列 / 全部剧场版…（非阻塞，提交前一直可点）。
  Widget _workActions(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: <Widget>[
          for (final String id in _state.workActions)
            FushiActionChipControl(
              key: ValueKey<String>('ai-video-acquire-action-$id'),
              avatar: FushiIcon(
                id == kVideoAcquisitionOptionNone
                    ? FushiIcons.swap
                    : FushiIcons.collection,
                size: 16,
              ),
              label: Text(_workActionLabel(id)),
              onPressed: () => unawaited(
                widget.service.choose(VideoAcquisitionSlot.work, id),
              ),
            ),
        ],
      ),
    );
  }

  /// 整套清单：每部一行，勾选框只在清单就绪后能动；未找到资源的行灰掉。
  Widget _franchiseCard(BuildContext context) {
    final bool editable =
        _state.stage == VideoAcquisitionStage.awaitingFranchiseConfirm &&
        !_state.busy;
    final List<VideoAcquisitionFranchiseRowView> entries = _state.franchise;
    // 共享分组列表（MD3 分段卡 / Apple inset grouped），每部一行。
    return FushiGroupedList(
      key: const ValueKey<String>('ai-video-acquire-franchise'),
      padding: const EdgeInsets.only(top: 8),
      children: <Widget>[
        for (int i = 0; i < entries.length; i++)
          _franchiseRow(
            index: i,
            entry: entries[i],
            toggle:
                editable &&
                    entries[i].status ==
                        VideoAcquisitionFranchiseEntryStatus.ready
                ? () => unawaited(widget.service.toggleFranchiseEntry(i))
                : null,
          ),
      ],
    );
  }

  Widget _franchiseRow({
    required int index,
    required VideoAcquisitionFranchiseRowView entry,
    required VoidCallback? toggle,
  }) {
    return FushiListItem(
      key: ValueKey<String>('ai-video-acquire-franchise-$index'),
      density: FushiListDensity.compact,
      leading: FushiCheckbox(
        value: entry.selected,
        onChanged: toggle == null ? null : (_) => toggle(),
      ),
      title: Text(_franchiseTitle(entry)),
      subtitle: Text(_franchiseStatus(entry)),
      onTap: toggle,
    );
  }

  String _franchiseTitle(VideoAcquisitionFranchiseRowView entry) =>
      entry.year == null ? entry.title : '${entry.title} (${entry.year})';

  String _franchiseStatus(VideoAcquisitionFranchiseRowView entry) {
    final String status = switch (entry.status) {
      VideoAcquisitionFranchiseEntryStatus.pending =>
        t.ai_video_acquire_franchise_entry_pending,
      VideoAcquisitionFranchiseEntryStatus.noResource =>
        t.ai_video_acquire_franchise_entry_none,
      VideoAcquisitionFranchiseEntryStatus.ready => switch (entry.mode) {
        VideoAcquisitionMode.download =>
          t.ai_video_acquire_franchise_entry_download(
            version: entry.versionLabel ?? '',
          ),
        VideoAcquisitionMode.subscribe =>
          t.ai_video_acquire_franchise_entry_subscribe(
            version: entry.versionLabel ?? '',
          ),
      },
    };
    return entry.owned
        ? '$status · ${t.ai_video_acquire_franchise_entry_owned}'
        : status;
  }

  /// 底部输入栏：
  /// - Apple（iOS 26 Messages）：无色透明液态玻璃胶囊浮在对话上，栏本身无底；
  /// - MD3：页面底色的输入条里一枚填充式胶囊（surfaceContainerHigh，无描边）。
  /// 发送是实心圆钮，取消是普通圆钮。
  Widget _composer(BuildContext context, {required bool enabled}) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextStyle? inputStyle = Theme.of(context).textTheme.bodyLarge;
    final Widget input = FushiSkinSwitch(
      apple: (BuildContext context) => GlassTextField(
        key: const ValueKey<String>('ai-video-acquire-input'),
        controller: _input,
        focusNode: _inputFocus,
        enabled: enabled,
        autofocus: true,
        textInputAction: TextInputAction.send,
        onSubmitted: (_) => unawaited(_send()),
        placeholder: t.ai_video_acquire_input_hint,
        textStyle: inputStyle?.copyWith(color: appleColorsOf(context).label),
        placeholderStyle: inputStyle?.copyWith(
          color: appleColorsOf(context).tertiaryLabel,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        shape: const LiquidRoundedSuperellipse(borderRadius: 22),
        settings: fushiClearGlassSettings(context, bar: true),
        quality: fushiGlassQuality(context),
        useOwnLayer: true,
      ),
      material: (BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          color: isEinkTheme(context)
              ? scheme.surface
              : scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(28),
          border: isEinkTheme(context)
              ? Border.all(color: scheme.onSurface)
              : null,
        ),
        child: FushiTextFieldControl(
          key: const ValueKey<String>('ai-video-acquire-input'),
          controller: _input,
          focusNode: _inputFocus,
          enabled: enabled,
          autofocus: true,
          textInputAction: TextInputAction.send,
          onSubmitted: (_) => unawaited(_send()),
          style: inputStyle,
          decoration: InputDecoration(
            hintText: t.ai_video_acquire_input_hint,
            // 胶囊由外层 DecoratedBox 画；输入框本身无边框无填充。
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            disabledBorder: InputBorder.none,
            filled: false,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 14,
            ),
          ),
        ),
      ),
    );
    final Widget row = Row(
      children: <Widget>[
        Expanded(child: input),
        SizedBox(width: tokens.spacing.gap),
        FushiIconButtonControl.filled(
          key: const ValueKey<String>('ai-video-acquire-send'),
          tooltip: t.ai_video_acquire_send,
          onPressed: enabled ? () => unawaited(_send()) : null,
          icon: FushiIcon(fushiSendIcon(context)),
        ),
        SizedBox(width: tokens.spacing.gap),
        FushiIconButtonControl(
          key: const ValueKey<String>('ai-video-acquire-cancel'),
          tooltip: t.cancel,
          onPressed: switch (_state.stage) {
            // 提交在飞：取消不了（reducer 同样不接），按钮禁用而不是假装取消。
            VideoAcquisitionStage.submitting => null,
            VideoAcquisitionStage.done || VideoAcquisitionStage.cancelled =>
              () => Navigator.of(context).maybePop(),
            _ => () => unawaited(widget.service.cancel()),
          },
          icon: const FushiIcon(FushiIcons.close),
        ),
      ],
    );
    final EdgeInsets outer = EdgeInsets.fromLTRB(
      tokens.spacing.page,
      tokens.spacing.gap,
      tokens.spacing.page,
      tokens.spacing.gap + tokens.spacing.gap / 2 + bottomSafeInsetOf(context),
    );
    // Apple：玻璃胶囊直接压在对话上；墨水屏：页面底色托住；M3E：浮起的
    // 工具条胶囊（与浮动页头同一套 pill 装饰），对话从它下面滚过。
    return FushiSkinSwitch(
      apple: (_) => Padding(padding: outer, child: row),
      material: (BuildContext context) => isEinkTheme(context)
          ? ColoredBox(
              color: scheme.surface,
              child: Padding(padding: outer, child: row),
            )
          : Padding(
              padding: outer,
              child: DecoratedBox(
                decoration: fushiFloatingPillDecoration(
                  context,
                  color: scheme.surfaceContainer,
                ),
                child: Padding(padding: const EdgeInsets.all(6), child: row),
              ),
            ),
    );
  }

  /// 空对话时气泡上方的引导头：cookie 形 AI 色块 + 标题（M3E 饱和色块；
  /// Apple 走强调色方块）。
  Widget _greetingHeader(BuildContext context) {
    return FushiStaggeredEntrance(
      index: 0,
      child: Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 8),
        child: Row(
          children: <Widget>[
            const FushiListLeadingIcon(
              FushiIcons.ai,
              shape: FushiLeadingShape.cookie,
              tone: FushiCardTone.primary,
              size: 48,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                t.ai_video_acquire_title,
                style: context.fushiType.titleLargeEmphasized,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 对话面的成对色。Apple 与墨水屏取共享的 [FushiChatColors]；默认外观的定稿是「自己
/// 说的 = 主题色实底，对方说的与条件面板 = 页面底上的一层浅底」。
@immutable
final class _ChatSurface implements FushiSkinStyle {
  const _ChatSurface({
    required this.user,
    required this.onUser,
    required this.neutral,
    required this.onNeutral,
  });

  factory _ChatSurface._shared(BuildContext context) {
    final FushiChatColors colors = FushiChatColors.of(context);
    return _ChatSurface(
      user: colors.userBubble,
      onUser: colors.onUserBubble,
      neutral: colors.neutralFill,
      onNeutral: colors.onNeutralFill,
    );
  }

  factory _ChatSurface.of(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return fushiStyleBySkin<_ChatSurface>(
      context,
      material: () => isEinkTheme(context)
          ? _ChatSurface._shared(context)
          : _ChatSurface(
              user: cs.primary,
              onUser: cs.onPrimary,
              neutral: cs.surfaceContainerLowest,
              onNeutral: cs.onSurface,
            ),
      apple: () => _ChatSurface._shared(context),
    );
  }

  final Color user;
  final Color onUser;
  final Color neutral;
  final Color onNeutral;
}
