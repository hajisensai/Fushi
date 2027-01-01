/// 「AI 下载」页（浏览 › 发现的小说 / 漫画 / 游戏域；视频域另有对话式的
/// `ai_video_acquisition_page.dart`）。
///
/// 流程：一句话 →（AI）搜索词 →（本地）逐来源搜索 →（AI）在已取回的候选里挑
/// 推荐 → 用户点「下载」→（本地）按该条来源既有的下载路径入队 / 入库。AI 两步
/// 任一步失败都不挡流程：解析失败按原文搜，挑选失败按本地排序（做种数）列出。
/// AI 永远不直接触发下载。
library;

import 'dart:async';

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/download_tasks/download_source_method.dart';
import 'package:fushi/src/media/download_tasks/download_start_result.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi/src/ai/ai_media_acquisition_assistant.dart';
import 'package:fushi/src/media/acquisition/media_acquisition_backends.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/discovery/discovery_labels.dart';
import 'package:fushi/src/pages/implementations/ai_settings_route.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_cover_tile.dart'
    show DiscoveryBlockHeader;
import 'package:fushi/src/pages/implementations/discovery/discovery_resource_row.dart';
import 'package:fushi/src/pages/implementations/media_discovery_page.dart'
    show discoveryCoverImage;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/restricted/online_novel_acquisition_feature.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/restricted/mihon_pages_feature.dart';

/// 按域组装后端。[includeOnlineSources] 由浏览页按「来源」页签同一门
/// （模块开关 + 平台 / 合规）算好传入；漫画在线源另需 Mihon 运行时。
List<MediaAcquisitionBackend> mediaAcquisitionBackendsFor({
  required AppModel appModel,
  required AiMediaAcquisitionDomain domain,
  required bool includeOnlineSources,
}) => switch (domain) {
  AiMediaAcquisitionDomain.novel => <MediaAcquisitionBackend>[
    DiscoveryAcquisitionBackend(
      appModel: appModel,
      kinds: const <DiscoveryMediaKind>[
        DiscoveryMediaKind.novel,
        DiscoveryMediaKind.audiobook,
      ],
    ),
    if (includeOnlineSources) onlineNovelAcquisitionBackend.required(appModel),
  ],
  AiMediaAcquisitionDomain.manga => <MediaAcquisitionBackend>[
    if (includeOnlineSources && OnlineSourceKind.manga.isAvailable)
      mihonPagesFeature.required.mangaAcquisitionBackend(appModel),
    DiscoveryAcquisitionBackend(
      appModel: appModel,
      kinds: const <DiscoveryMediaKind>[DiscoveryMediaKind.manga],
    ),
  ],
  AiMediaAcquisitionDomain.game => <MediaAcquisitionBackend>[
    DiscoveryAcquisitionBackend(
      appModel: appModel,
      kinds: const <DiscoveryMediaKind>[DiscoveryMediaKind.game],
    ),
  ],
};

/// 打开「AI 下载」页。未指派提供商时先引导去「设置 › AI」，配好了再继续。
Future<void> openAiMediaAcquisition(
  BuildContext context, {
  required AppModel appModel,
  required AiMediaAcquisitionDomain domain,
  required String domainLabel,
  required bool includeOnlineSources,
  String? initialQuery,
}) async {
  if (resolveMediaAcquireAiProvider(appModel.prefsRepo) == null) {
    FushiToast.show(msg: t.ai_assist_no_provider);
    await pushAiSettingsPage(context);
    if (!context.mounted ||
        resolveMediaAcquireAiProvider(appModel.prefsRepo) == null) {
      return;
    }
  }
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (BuildContext _) => AiMediaAcquisitionPage(
        domain: domain,
        domainLabel: domainLabel,
        initialQuery: initialQuery,
        ai: createPreferencesAiMediaAcquisitionAi(appModel.prefsRepo),
        backends: mediaAcquisitionBackendsFor(
          appModel: appModel,
          domain: domain,
          includeOnlineSources: includeOnlineSources,
        ),
      ),
    ),
  );
}

/// 候选按「AI 推荐在前（按推荐序），其余按本地分降序」排好。纯函数。
List<MediaAcquisitionCandidate> orderMediaAcquisitionCandidates(
  List<MediaAcquisitionCandidate> candidates,
  List<String> picks,
) {
  final Map<String, MediaAcquisitionCandidate> byId =
      <String, MediaAcquisitionCandidate>{
        for (final MediaAcquisitionCandidate c in candidates) c.id: c,
      };
  final List<MediaAcquisitionCandidate> picked = <MediaAcquisitionCandidate>[
    for (final String id in picks)
      if (byId[id] != null) byId[id]!,
  ];
  final Set<String> pickedIds = <String>{
    for (final MediaAcquisitionCandidate c in picked) c.id,
  };
  final List<MediaAcquisitionCandidate> rest =
      <MediaAcquisitionCandidate>[
        for (final MediaAcquisitionCandidate c in candidates)
          if (!pickedIds.contains(c.id)) c,
      ]..sort(
        (MediaAcquisitionCandidate a, MediaAcquisitionCandidate b) =>
            b.score.compareTo(a.score),
      );
  return <MediaAcquisitionCandidate>[...picked, ...rest];
}

/// 一轮「AI 下载」搜索进行到哪一步。
enum MediaAcquisitionSearchPhase { parsing, searching, picking, done }

/// 一轮「AI 下载」搜索的当前快照（页面与桌面控制通道共用）。
class MediaAcquisitionSearchSnapshot {
  const MediaAcquisitionSearchSnapshot({
    required this.phase,
    this.queries = const <String>[],
    this.candidates = const <MediaAcquisitionCandidate>[],
    this.picks = const <String>[],
    this.aiDegraded = false,
  });

  final MediaAcquisitionSearchPhase phase;

  /// 实际拿去搜的词（AI 解析结果，失败时是原文）。
  final List<String> queries;

  /// 目前为止的候选；[phase] 为 done 时已按「推荐在前」排好。
  final List<MediaAcquisitionCandidate> candidates;

  /// AI 推荐的候选 id（按推荐序）。
  final List<String> picks;

  /// AI 两步里有一步失败（流程照常，只是没有智能解析 / 推荐）。
  final bool aiDegraded;
}

/// 一轮「AI 下载」搜索：① AI 把一句话解析成搜索词（失败 / 没解析出作品名就按
/// 原文搜）② 逐词、全部后端并发搜，按 id 去重 ③ AI 在已取回的候选里挑推荐（池子
/// 按本地分截前 [kAiMediaAcquisitionPickPool]，失败按本地排序）。AI 永远不触发下载。
///
/// 每推进一步把快照交给 [onUpdate]；[isStale] 为真时立刻停下、不再回调并返回 null
/// （页面换了一轮提交 / 控制通道取消了会话）。
Future<MediaAcquisitionSearchSnapshot?> runMediaAcquisitionSearch({
  required AiMediaAcquisitionAi ai,
  required AiMediaAcquisitionDomain domain,
  required List<MediaAcquisitionBackend> backends,
  required String utterance,
  required void Function(MediaAcquisitionSearchSnapshot snapshot) onUpdate,
  bool Function()? isStale,
}) async {
  bool stale() => isStale?.call() ?? false;
  bool aiDegraded = false;

  // ① 一句话 → 搜索词；失败 / 没解析出作品名就按原文搜。
  List<String> queries = <String>[utterance];
  try {
    final AiMediaAcquisitionIntent? intent = await ai.parseIntent(
      domain,
      utterance,
    );
    if (intent != null && !intent.isEmpty) queries = intent.queries;
  } on Object {
    aiDegraded = true;
  }
  if (stale()) return null;
  onUpdate(
    MediaAcquisitionSearchSnapshot(
      phase: MediaAcquisitionSearchPhase.searching,
      queries: queries,
      aiDegraded: aiDegraded,
    ),
  );

  // ② 逐词、全部后端并发搜，按 id 去重。
  final Map<String, MediaAcquisitionCandidate> found =
      <String, MediaAcquisitionCandidate>{};
  for (final String query in queries) {
    final List<List<MediaAcquisitionCandidate>> batches =
        await Future.wait(<Future<List<MediaAcquisitionCandidate>>>[
          for (final MediaAcquisitionBackend backend in backends)
            backend
                .search(query)
                .catchError((Object _) => const <MediaAcquisitionCandidate>[]),
        ]);
    if (stale()) return null;
    for (final List<MediaAcquisitionCandidate> batch in batches) {
      for (final MediaAcquisitionCandidate c in batch) {
        found.putIfAbsent(c.id, () => c);
      }
    }
    onUpdate(
      MediaAcquisitionSearchSnapshot(
        phase: MediaAcquisitionSearchPhase.searching,
        queries: queries,
        candidates: found.values.toList(),
        aiDegraded: aiDegraded,
      ),
    );
  }
  if (found.isEmpty) {
    final MediaAcquisitionSearchSnapshot empty = MediaAcquisitionSearchSnapshot(
      phase: MediaAcquisitionSearchPhase.done,
      queries: queries,
      aiDegraded: aiDegraded,
    );
    onUpdate(empty);
    return empty;
  }

  // ③ AI 在已取回的候选里挑推荐（池子按本地分截前 N）。
  onUpdate(
    MediaAcquisitionSearchSnapshot(
      phase: MediaAcquisitionSearchPhase.picking,
      queries: queries,
      candidates: found.values.toList(),
      aiDegraded: aiDegraded,
    ),
  );
  final List<MediaAcquisitionCandidate> pool = orderMediaAcquisitionCandidates(
    found.values.toList(),
    const <String>[],
  ).take(kAiMediaAcquisitionPickPool).toList();
  List<String> picks = const <String>[];
  try {
    picks =
        await ai.pick(domain, utterance, <AiMediaAcquisitionCandidateFact>[
          for (final MediaAcquisitionCandidate c in pool) c.toFact(),
        ]) ??
        const <String>[];
  } on Object {
    aiDegraded = true;
  }
  if (stale()) return null;
  final MediaAcquisitionSearchSnapshot done = MediaAcquisitionSearchSnapshot(
    phase: MediaAcquisitionSearchPhase.done,
    queries: queries,
    candidates: orderMediaAcquisitionCandidates(found.values.toList(), picks),
    picks: picks,
    aiDegraded: aiDegraded,
  );
  onUpdate(done);
  return done;
}

enum _Phase { idle, parsing, searching, picking, done }

class AiMediaAcquisitionPage extends StatefulWidget {
  const AiMediaAcquisitionPage({
    super.key,
    required this.domain,
    required this.domainLabel,
    required this.ai,
    required this.backends,
    this.initialQuery,
  });

  final AiMediaAcquisitionDomain domain;
  final String domainLabel;
  final AiMediaAcquisitionAi ai;
  final List<MediaAcquisitionBackend> backends;
  final String? initialQuery;

  @override
  State<AiMediaAcquisitionPage> createState() => _AiMediaAcquisitionPageState();
}

class _AiMediaAcquisitionPageState extends State<AiMediaAcquisitionPage>
    with StateResourceScope<AiMediaAcquisitionPage> {
  late final TextEditingController _input = TextEditingController(
    text: widget.initialQuery?.trim() ?? '',
  );
  _Phase _phase = _Phase.idle;
  List<String> _queries = const <String>[];
  List<MediaAcquisitionCandidate> _candidates =
      const <MediaAcquisitionCandidate>[];
  Set<String> _picks = const <String>{};
  bool _aiDegraded = false;

  /// 每次提交自增；旧一轮的回调看到代数变了就不再改页面。
  int _generation = 0;
  final Set<String> _acquiring = <String>{};
  final Set<String> _acquired = <String>{};

  @override
  void initState() {
    super.initState();
    if (_input.text.isNotEmpty) {
      schedulePostFrame((_) {
        if (mounted) unawaited(_submit());
      });
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  bool get _busy =>
      _phase == _Phase.parsing ||
      _phase == _Phase.searching ||
      _phase == _Phase.picking;

  Future<void> _submit() async {
    final String utterance = _input.text.trim();
    if (utterance.isEmpty || _busy) return;
    final int generation = ++_generation;
    bool stale() => !mounted || generation != _generation;
    setState(() {
      _phase = _Phase.parsing;
      _queries = const <String>[];
      _candidates = const <MediaAcquisitionCandidate>[];
      _picks = const <String>{};
      _aiDegraded = false;
    });
    await runMediaAcquisitionSearch(
      ai: widget.ai,
      domain: widget.domain,
      backends: widget.backends,
      utterance: utterance,
      isStale: stale,
      onUpdate: (MediaAcquisitionSearchSnapshot snapshot) => setState(() {
        _phase = switch (snapshot.phase) {
          MediaAcquisitionSearchPhase.parsing => _Phase.parsing,
          MediaAcquisitionSearchPhase.searching => _Phase.searching,
          MediaAcquisitionSearchPhase.picking => _Phase.picking,
          MediaAcquisitionSearchPhase.done => _Phase.done,
        };
        _queries = snapshot.queries;
        _candidates = snapshot.candidates;
        _picks = snapshot.picks.toSet();
        _aiDegraded = snapshot.aiDegraded;
      }),
    );
  }

  Future<void> _acquire(MediaAcquisitionCandidate candidate) async {
    if (!_acquiring.add(candidate.id)) return;
    setState(() {});
    try {
      final DownloadStartResult result = await candidate.backend.acquire(
        context,
        candidate,
      );
      showDownloadStartNotices(result);
      if (result.started) _acquired.add(candidate.id);
    } finally {
      _acquiring.remove(candidate.id);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    // 统一页面壳（MD3 大标题 / Apple 大标题 + 玻璃返回钮），与其它子页一致。
    return FushiPageScaffold(
      title: t.ai_media_acquire_title(domain: widget.domainLabel),
      // 输入行 / AI 改写的搜索词 / 降级提示 / 进度原本固定在正文顶部：页头浮在
      // 正文上之后（脚手架默认 extendBodyBehindHeader）它们随页头一起进
      // headerBottom 纵向堆叠，结果列表自己让开顶部。
      headerBottom: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  // 共享 M3E 搜索栏——这一栏就是「说一句话去搜」。
                  child: FushiSearchBar(
                    fieldKey: const ValueKey<String>('ai-media-acquire-input'),
                    size: FushiSearchFieldSize.page,
                    controller: _input,
                    autofocus: widget.initialQuery?.trim().isEmpty ?? true,
                    hintText: t.ai_media_acquire_hint,
                    onSubmitted: (String _) => unawaited(_submit()),
                  ),
                ),
                const SizedBox(width: 8),
                FushiFilledButton.icon(
                  key: const ValueKey<String>('ai-media-acquire-send'),
                  onPressed: _busy ? null : () => unawaited(_submit()),
                  icon: const FushiIcon(FushiIcons.ai),
                  label: Text(
                    _phase == _Phase.done
                        ? t.ai_media_acquire_again
                        : t.ai_media_acquire_send,
                  ),
                ),
              ],
            ),
          ),
          if (_queries.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _phase == _Phase.done && _candidates.isNotEmpty
                    ? t.ai_media_acquire_summary(
                        queries: _queries.join(' / '),
                        n: _candidates.length,
                      )
                    : t.ai_media_acquire_queries(queries: _queries.join(' / ')),
                key: const ValueKey<String>('ai-media-acquire-summary'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          if (_aiDegraded)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              // AI 降级是「仍可用、但没有智能推荐」的警告：统一提示块（中性底
              // + 单色警告图标），不再是一行红字像报错。
              child: FushiInlineNotice(
                key: const ValueKey<String>('ai-media-acquire-degraded'),
                severity: FushiNoticeSeverity.warning,
                message: t.ai_media_acquire_ai_failed,
              ),
            ),
          if (_busy) ...<Widget>[
            const SizedBox(height: 8),
            const FushiLinearProgressIndicator(),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(switch (_phase) {
                _Phase.parsing => t.ai_media_acquire_parsing,
                _Phase.picking => t.ai_media_acquire_picking,
                _ => t.ai_media_acquire_searching,
              }, style: theme.textTheme.bodySmall),
            ),
          ],
        ],
      ),
      // 正文用 body 子树里的 context 构建，才读得到脚手架下发的顶部让位。
      body: Builder(
        builder: (BuildContext context) => _buildResults(theme, context),
      ),
    );
  }

  Widget _buildResults(ThemeData theme, BuildContext context) {
    if (_phase == _Phase.done && _candidates.isEmpty) {
      return SafeArea(
        bottom: false,
        child: FushiPlaceholderMessage(
          key: const ValueKey<String>('ai-media-acquire-empty'),
          icon: FushiIcons.searchOff,
          message: t.ai_media_acquire_no_results,
        ),
      );
    }
    // 还没搜出任何候选：空闲时是引导态，忙时是与结果行同轮廓的骨架。
    if (_candidates.isEmpty) {
      if (_busy) return _buildSkeleton(context);
      return SafeArea(
        bottom: false,
        child: FushiPlaceholderMessage(
          key: const ValueKey<String>('ai-media-acquire-idle'),
          icon: FushiIcons.ai,
          message: t.ai_media_acquire_hint,
        ),
      );
    }
    final List<MediaAcquisitionCandidate> picked = <MediaAcquisitionCandidate>[
      for (final MediaAcquisitionCandidate c in _candidates)
        if (_picks.contains(c.id)) c,
    ];
    final List<MediaAcquisitionCandidate> others = <MediaAcquisitionCandidate>[
      for (final MediaAcquisitionCandidate c in _candidates)
        if (!_picks.contains(c.id)) c,
    ];
    // 推荐与其他结果是同一种行（与发现页的搜索结果共用），差别只在分组与按钮轻重。
    // AI 只回答「选哪几条」、不给理由，所以这里也不写理由。
    final List<DiscoveryResourceItem> items = <DiscoveryResourceItem>[
      for (final MediaAcquisitionCandidate c in _candidates)
        if (c.payload case final DiscoveryResourceItem item) item,
    ];
    final DiscoveryResourceColumns columns = DiscoveryResourceColumns(
      size: items.any((DiscoveryResourceItem e) => e.sizeBytes != null),
      seeders: items.any((DiscoveryResourceItem e) => e.seeders != null),
      date: items.any((DiscoveryResourceItem e) => e.dateText != null),
    );
    final double page = FushiDesignTokens.of(context).spacing.page;
    int order = 0;
    Widget candidate(
      MediaAcquisitionCandidate c,
      bool wide,
      bool recommended,
    ) => FushiStaggeredEntrance(
      index: order++,
      child: _candidateRow(
        theme,
        c,
        wide: wide,
        columns: columns,
        recommended: recommended,
      ),
    );
    // 错峰进场：AI 挑完（推荐分组出现）时重开窗口，新一屏再播一次。
    return FushiEntranceScope(
      replayKey: _picks.isEmpty ? _generation : -_generation,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final bool wide =
              constraints.maxWidth - page * 2 >= kDiscoveryTableBreakpoint;
          return ListView(
            key: const ValueKey<String>('ai-media-acquire-results'),
            padding: EdgeInsets.fromLTRB(
              page,
              8 + MediaQuery.paddingOf(context).top,
              page,
              24 + bottomSafeInsetOf(context),
            ),
            children: <Widget>[
              if (picked.isNotEmpty) ...<Widget>[
                _sectionLabel(t.ai_media_acquire_recommended),
                for (final MediaAcquisitionCandidate c in picked)
                  candidate(c, wide, true),
              ],
              if (others.isNotEmpty) ...<Widget>[
                if (picked.isNotEmpty) _sectionLabel(t.ai_media_acquire_others),
                for (final MediaAcquisitionCandidate c in others)
                  candidate(c, wide, false),
              ],
            ],
          );
        },
      ),
    );
  }

  /// 搜索中、尚无候选时的骨架：与结果行同尺寸。
  Widget _buildSkeleton(BuildContext context) {
    final double page = FushiDesignTokens.of(context).spacing.page;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) => ListView(
        key: const ValueKey<String>('ai-media-acquire-skeleton'),
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          page,
          8 + MediaQuery.paddingOf(context).top,
          page,
          0,
        ),
        children: <Widget>[
          DiscoveryResourceSkeleton(
            wide: constraints.maxWidth - page * 2 >= kDiscoveryTableBreakpoint,
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(String label) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 10),
    child: DiscoveryBlockHeader(title: label),
  );

  Widget _candidateRow(
    ThemeData theme,
    MediaAcquisitionCandidate c, {
    required bool wide,
    required DiscoveryResourceColumns columns,
    required bool recommended,
  }) {
    final bool acquired = _acquired.contains(c.id);
    final DiscoveryResourceItem? item = switch (c.payload) {
      final DiscoveryResourceItem item => item,
      _ => null,
    };
    final Widget action;
    if (_acquiring.contains(c.id)) {
      action = const SizedBox.square(
        dimension: 24,
        child: FushiCircularProgressIndicator(strokeWidth: 2),
      );
    } else if (acquired) {
      action = FushiTooltip(
        message: t.ai_media_acquire_started,
        child: FushiIcon(
          FushiIcons.filled(FushiIcons.success),
          color: theme.colorScheme.primary,
        ),
      );
    } else if (recommended) {
      action = FushiFilledButton(
        onPressed: () => unawaited(_acquire(c)),
        child: Text(t.ai_media_acquire_download),
      );
    } else {
      action = FushiOutlinedButton(
        onPressed: () => unawaited(_acquire(c)),
        child: Text(t.ai_media_acquire_download),
      );
    }
    final String cover = item?.coverUrl?.trim() ?? '';
    final int? size = item?.sizeBytes;
    return DiscoveryResourceRow(
      key: ValueKey<String>('ai-media-acquire-candidate-${c.id}'),
      title: c.title,
      source: c.sourceLabel,
      wide: wide,
      columns: columns,
      leading: wide || cover.isNotEmpty
          ? DiscoveryResourceLeading(
              cover: cover.isEmpty
                  ? null
                  : discoveryCoverImage(cover, item!.coverHeaders),
              source: c.sourceLabel,
              shapeIndex: c.sourceLabel.length,
              square: widget.domain == AiMediaAcquisitionDomain.game,
            )
          : null,
      // 下载方式 + 外部来源（10-09）：点「下载」前就知道走 BT 还是直链。
      tags: <Widget>[
        DownloadSourceTags(method: c.method, external: c.externalSource),
      ],
      // 发现源的大小 / 做种 / 日期各有自己的位置，其余后端的附注照原样跟在来源后。
      notes: item == null
          ? c.details
          : <String>[
              discoveryMediaKindLabel(item.kind),
              if (item.note != null) item.note!,
            ],
      sizeText: size == null ? null : formatDiscoveryBytes(size),
      seeders: item?.seeders,
      leechers: item?.leechers,
      dateText: item?.dateText == null
          ? null
          : formatDiscoveryDate(item!.dateText!),
      status: acquired ? t.ai_media_acquire_started : null,
      actions: <Widget>[?action],
    );
  }
}
