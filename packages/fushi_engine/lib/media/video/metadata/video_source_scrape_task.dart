/// 来源刮削的可观察任务状态。与 Widget 解耦，使批次在来源页/弹窗销毁后仍可继续。
library;

import 'dart:async';
import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart'
    show AiCallContext, AiPendingLog, AiPendingShelf;
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_ai_identity.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_batch_work.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_pending_note.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_scope.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart'
    show VideoSourceScrapeWork;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_notifier.dart';

enum VideoSourceScrapePhase {
  idle,
  planning,
  recognizing,
  fetching,
  applying,
  writingSidecars,
  completed,
  cancelled,
  interrupted,
  failed,
}

class SourceScrapeIssue {
  const SourceScrapeIssue({
    required this.workTitle,
    required this.message,
    this.path,
    this.providerUnavailable = false,
    this.workKey,
  }) : scopeSourceId = null;

  /// 整个刮削范围的问题（不属于某一部作品）：范围不可刮、资料源整批不可用、
  /// 整批异常。
  ///
  /// 范围用结构化的 [scopeSourceId] 标识，界面按它映射成本地化名字
  /// （`videoScrapeIssueTitle`）。engine 没有 i18n：[workTitle] 只放来源行的原始
  /// 名字，无来源范围（[sourcelessLocalVideoScrapeScope]）的 label 是空串，不能
  /// 直接拿来当标题。
  SourceScrapeIssue.scope(
    SourceLibraryRow scope, {
    required this.message,
    this.providerUnavailable = false,
  }) : workTitle = scope.label,
       scopeSourceId = scope.id,
       path = null,
       workKey = null;

  /// 解码 run 摘要用：字段原样还原。
  const SourceScrapeIssue._decoded({
    required this.workTitle,
    required this.message,
    required this.path,
    required this.scopeSourceId,
  }) : providerUnavailable = false,
       workKey = null;

  /// 作品名；范围级问题（[isScopeLevel]）是来源行的原始 label（无来源范围为空串）。
  /// 界面显示一律经 `videoScrapeIssueTitle`，不要直接拿它当标题。
  final String workTitle;
  final String message;
  final String? path;

  /// 出问题的作品（[VideoSourceScrapeWork.stableKey]）；来源级问题为 null。
  /// 补刮据此把「只因资料源临时不可用而失败」的作品撤出「已尝试」记账。
  final String? workKey;

  /// 失败原因是资料源暂时连不上（网络 / 5xx / 限流），不是作品本身有问题：
  /// 过一会儿原样再刮就可能成功。下载管线据此退避重试，而不是停下来等人处理。
  /// 只在内存里传递，不进 run 摘要 JSON。
  final bool providerUnavailable;

  /// 范围级问题所属范围的来源 id（[SourceLibraryRow.id]；无来源范围是
  /// [kSourcelessLocalVideoScrapeScopeId]）。作品级问题为 null。
  final int? scopeSourceId;

  /// 是否是整个范围的问题（见 [SourceScrapeIssue.scope]），不对应任何一部作品：
  /// 不能拿 [workTitle] 去手动指定 / 重刮作品。
  bool get isScopeLevel => scopeSourceId != null;

  /// 记在 [SourceScrapeReport.errors] 里的这一条是不是「出了错 / 没真正跑」
  /// （见 [PendingIdentityCause.isFault]）。
  ///
  /// 协调器把「查无」也记成 errors + `failedWorks`（作品停在没有身份），与资料源
  /// 5xx、写库抛错、封禁期间整批跳过记在同一个清单里；区别只在挂起原因标记
  /// （`video_scrape_pending_note.dart`）的原因码。不带标记的条目（侧车 / 图片
  /// 写入失败等）都是出错。
  bool get isFault =>
      parseVideoScrapePendingNote(message)?.cause.isFault ?? true;

  /// 给人看的原因：挂起原因标记里的文案，没有标记就是 [message] 原文。
  String get reason {
    final String? noted = parseVideoScrapePendingNote(message)?.reason;
    return noted == null || noted.isEmpty ? message : noted;
  }

  @override
  String toString() {
    final String subject = switch (scopeSourceId) {
      null => workTitle,
      final int id => 'scope $id${workTitle.isEmpty ? '' : ' $workTitle'}',
    };
    return 'SourceScrapeIssue($subject: $message'
        '${path == null ? '' : ' @ $path'})';
  }
}

class SourceScrapeReport {
  const SourceScrapeReport({
    required this.sourceIds,
    this.totalWorks = 0,
    this.succeededWorks = 0,
    this.failedWorks = 0,
    this.pendingConfirmations = 0,
    this.nfoWritten = 0,
    this.imagesWritten = 0,
    this.protectedArtifacts = 0,
    this.unchangedArtifacts = 0,
    this.warnings = const <SourceScrapeIssue>[],
    this.errors = const <SourceScrapeIssue>[],
    this.cancelled = false,
  });

  final List<int> sourceIds;
  final int totalWorks;
  final int succeededWorks;
  final int failedWorks;
  final int pendingConfirmations;
  final int nfoWritten;
  final int imagesWritten;
  final int protectedArtifacts;
  final int unchangedArtifacts;
  final List<SourceScrapeIssue> warnings;
  final List<SourceScrapeIssue> errors;
  final bool cancelled;

  /// 失败全部是资料源暂时不可用（见 [SourceScrapeIssue.providerUnavailable]），
  /// 且没有待确认 / 取消：原样重试即可，不需要人处理。
  bool get failedOnlyBecauseProviderUnavailable =>
      !cancelled &&
      pendingConfirmations == 0 &&
      errors.isNotEmpty &&
      errors.every((SourceScrapeIssue issue) => issue.providerUnavailable);

  /// [errors] 里真的出了错 / 没真正跑的那些（见 [SourceScrapeIssue.isFault]）。
  /// 成功作品的侧车写入错误也在内。
  List<SourceScrapeIssue> get faults => <SourceScrapeIssue>[
    for (final SourceScrapeIssue issue in errors)
      if (issue.isFault) issue,
  ];

  /// 出错 / 被跳过而没有结论的作品数：[failedWorks] 去掉干净跑完但查无的那些
  /// （它们每部在 [errors] 里恰有一条非出错的记录）。
  int get faultedWorks {
    final int clean = errors.length - faults.length;
    return failedWorks > clean ? failedWorks - clean : 0;
  }

  /// 干净跑完但没认出来的作品数：待确认 + 查无。
  int get unidentifiedWorks =>
      pendingConfirmations + (failedWorks - faultedWorks);

  /// AI 请求失败（或本趟已失败而跳过）留下的记录：`ai:failed` 标记记在
  /// [warnings] 里（作品本身只是待确认，协调器不把它算错）。
  List<VideoScrapeAiIdentityNote> get aiFailures => <VideoScrapeAiIdentityNote>[
    for (final SourceScrapeIssue issue in warnings)
      if (parseVideoScrapeAiIdentityNote(issue.message)
          case final VideoScrapeAiIdentityNote note
          when note.kind == VideoScrapeAiNoteKind.failed)
        note,
  ];

  /// [workKey] 挂起时的 AI 结论改成 [outcome]（外部 AI 事后说「认不出 / 不用认」）；没有这部
  /// 作品的挂起标记时原样返回。
  SourceScrapeReport withAiOutcome(
    String workKey,
    VideoScrapeAiOutcome outcome,
  ) {
    List<SourceScrapeIssue> mark(
      List<SourceScrapeIssue> issues,
    ) => <SourceScrapeIssue>[
      for (final SourceScrapeIssue issue in issues)
        if (parseVideoScrapePendingNote(issue.message)
            case final VideoScrapePendingNote note
            when note.workKeys.length == 1 && note.workKeys.single == workKey)
          SourceScrapeIssue._decoded(
            workTitle: issue.workTitle,
            message: encodeVideoScrapePendingNote(
              VideoScrapePendingNote(
                cause: note.cause,
                aiOutcome: outcome,
                candidateCount: note.candidateCount,
                workKeys: note.workKeys,
                reason: note.reason,
              ),
            ),
            path: issue.path,
            scopeSourceId: issue.scopeSourceId,
          )
        else
          issue,
    ];
    return SourceScrapeReport(
      sourceIds: sourceIds,
      totalWorks: totalWorks,
      succeededWorks: succeededWorks,
      failedWorks: failedWorks,
      pendingConfirmations: pendingConfirmations,
      nfoWritten: nfoWritten,
      imagesWritten: imagesWritten,
      protectedArtifacts: protectedArtifacts,
      unchangedArtifacts: unchangedArtifacts,
      warnings: mark(warnings),
      errors: mark(errors),
      cancelled: cancelled,
    );
  }

  SourceScrapeReport merge(SourceScrapeReport other) => SourceScrapeReport(
    sourceIds: <int>{...sourceIds, ...other.sourceIds}.toList()..sort(),
    totalWorks: totalWorks + other.totalWorks,
    succeededWorks: succeededWorks + other.succeededWorks,
    failedWorks: failedWorks + other.failedWorks,
    pendingConfirmations: pendingConfirmations + other.pendingConfirmations,
    nfoWritten: nfoWritten + other.nfoWritten,
    imagesWritten: imagesWritten + other.imagesWritten,
    protectedArtifacts: protectedArtifacts + other.protectedArtifacts,
    unchangedArtifacts: unchangedArtifacts + other.unchangedArtifacts,
    warnings: <SourceScrapeIssue>[...warnings, ...other.warnings],
    errors: <SourceScrapeIssue>[...errors, ...other.errors],
    cancelled: cancelled || other.cancelled,
  );
}

/// `video_source_scrape_runs.summaryJson` 的唯一 wire 形状。
///
/// 编解码放在一起：这份 JSON 是**跑完之后**唯一还留着的、逐条作品级事实
/// （哪个作品待确认、哪个失败、失败原因是什么）。协调器写它、历史面板读它，
/// 两侧共用同一份定义，避免字段名各写一次而悄悄漂开。
String encodeSourceScrapeReport(SourceScrapeReport report) =>
    jsonEncode(<String, Object?>{
      'sourceIds': report.sourceIds,
      'totalWorks': report.totalWorks,
      'succeededWorks': report.succeededWorks,
      'failedWorks': report.failedWorks,
      'pendingConfirmations': report.pendingConfirmations,
      'nfoWritten': report.nfoWritten,
      'imagesWritten': report.imagesWritten,
      'protectedArtifacts': report.protectedArtifacts,
      'unchangedArtifacts': report.unchangedArtifacts,
      'cancelled': report.cancelled,
      'warnings': _encodeIssues(report.warnings),
      'errors': _encodeIssues(report.errors),
    });

List<Map<String, Object?>> _encodeIssues(List<SourceScrapeIssue> issues) =>
    <Map<String, Object?>>[
      for (final SourceScrapeIssue issue in issues)
        <String, Object?>{
          'work': issue.workTitle,
          'message': issue.message,
          if (issue.path != null) 'path': issue.path,
          if (issue.scopeSourceId != null) 'scope': issue.scopeSourceId,
        },
    ];

/// 解析历史 run 的 summaryJson。任何损坏或缺字段都退化成 null / 空列表，
/// 绝不让一条陈旧记录把历史面板整段炸掉。
SourceScrapeReport? decodeSourceScrapeReport(String? json) {
  if (json == null || json.trim().isEmpty) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return null;
  }
  if (decoded is! Map<String, Object?>) return null;
  final Map<String, Object?> map = decoded;
  int intAt(String key) {
    final Object? value = map[key];
    return value is int ? value : 0;
  }

  return SourceScrapeReport(
    sourceIds: <int>[
      for (final Object? id
          in map['sourceIds'] as List<Object?>? ?? const <Object?>[])
        if (id is int) id,
    ],
    totalWorks: intAt('totalWorks'),
    succeededWorks: intAt('succeededWorks'),
    failedWorks: intAt('failedWorks'),
    pendingConfirmations: intAt('pendingConfirmations'),
    nfoWritten: intAt('nfoWritten'),
    imagesWritten: intAt('imagesWritten'),
    protectedArtifacts: intAt('protectedArtifacts'),
    unchangedArtifacts: intAt('unchangedArtifacts'),
    warnings: _decodeIssues(map['warnings']),
    errors: _decodeIssues(map['errors']),
    cancelled: map['cancelled'] == true,
  );
}

List<SourceScrapeIssue> _decodeIssues(Object? raw) => <SourceScrapeIssue>[
  if (raw is List<Object?>)
    for (final Object? entry in raw)
      if (entry is Map<String, Object?>)
        SourceScrapeIssue._decoded(
          workTitle: entry['work'] as String? ?? '',
          message: entry['message'] as String? ?? '',
          path: entry['path'] as String?,
          scopeSourceId: switch (entry['scope']) {
            final int id => id,
            _ => null,
          },
        ),
];

/// 这次 run 是否还留着**没定下身份的作品**。
///
/// 判据只看事实，不看 run 状态：一次 `completed` 的批次照样可能留下待确认或失败
/// 的作品（自动刮削没有确认回调，歧义作品只会被计数后跳过）。历史面板早先按
/// `status ∈ {failed, interrupted, cancelled}` 给重刮入口，正好把用户唯一想处理的
/// 那种 run —— 「已完成，但待确认 2、失败 4」—— 挡在门外（BUG-1721）。
bool scrapeRunHasUnresolvedWorks(VideoSourceScrapeRunRow run) =>
    run.pendingConfirmations > 0 ||
    run.failedWorks > 0 ||
    const <String>{'failed', 'interrupted', 'cancelled'}.contains(run.status);

class VideoSourceScrapeProgress {
  const VideoSourceScrapeProgress({
    this.phase = VideoSourceScrapePhase.idle,
    this.sourceId,
    this.sourceLabel,
    this.currentWorkTitle,
    this.current = 0,
    this.total = 0,
    this.report,
    this.message,
    this.confirmation,
  });

  final VideoSourceScrapePhase phase;
  final int? sourceId;
  final String? sourceLabel;
  final String? currentWorkTitle;
  final int current;
  final int total;
  final SourceScrapeReport? report;
  final String? message;
  final VideoSourceScrapeConfirmation? confirmation;

  bool get isRunning => switch (phase) {
    VideoSourceScrapePhase.planning ||
    VideoSourceScrapePhase.recognizing ||
    VideoSourceScrapePhase.fetching ||
    VideoSourceScrapePhase.applying ||
    VideoSourceScrapePhase.writingSidecars => true,
    _ => false,
  };
}

/// 严格匹配仍有多个结果时展示给用户的候选。
class VideoSourceScrapeConfirmationCandidate {
  const VideoSourceScrapeConfirmationCandidate({
    required this.lookup,
    required this.work,
  });

  final VideoMetadataLookup lookup;
  final VideoMetadataWork work;
}

/// 一个暂停中的作品级人工确认请求。
class VideoSourceScrapeConfirmation {
  VideoSourceScrapeConfirmation({
    required this.sourceId,
    required this.sourceLabel,
    required this.localWorkTitle,
    required List<VideoSourceScrapeConfirmationCandidate> candidates,
    this.aiSuggestion,
    this.strictMatches = false,
    this.workStableKey,
  }) : candidates = List<VideoSourceScrapeConfirmationCandidate>.unmodifiable(
         candidates,
       );

  /// 候选都通过了严格匹配门、只是不止一条（见
  /// `VideoMetadataResolution.strictMatches`）；false = 只是可能的候选。
  final bool strictMatches;

  final int sourceId;
  final String sourceLabel;
  final String localWorkTitle;
  final List<VideoSourceScrapeConfirmationCandidate> candidates;

  /// 待确认作品单元的键（`book:<uid>` / `collection:<id>`，与计划器 `stableKey`
  /// 同一把）。回答前据此抓认领撤销快照；不经协调器构造的确认项可以没有。
  final String? workStableKey;

  /// AI 的倾向（置信度没到自动采用门槛才会走到人工确认）；null = 没问 AI 或
  /// AI 没有倾向。只作提示，选哪条仍由用户决定。
  final VideoSourceScrapeAiSuggestion? aiSuggestion;
}

/// 人工确认框里「AI 建议」那一条。
class VideoSourceScrapeAiSuggestion {
  const VideoSourceScrapeAiSuggestion({
    required this.candidateIndex,
    required this.confidencePercent,
    this.reason = '',
  });

  /// 指向 [VideoSourceScrapeConfirmation.candidates] 的下标。
  final int candidateIndex;
  final int confidencePercent;
  final String reason;
}

typedef VideoSourceScrapeConfirmationCallback =
    Future<VideoSourceScrapeConfirmationCandidate?> Function(
      VideoSourceScrapeConfirmation confirmation,
    );

/// 一次“单来源/全部来源”用户批次内共享的作品解析结果。
///
/// 混来源合集在每个来源仍需各写自己的安全 sidecar，但在线识别和详情只做一次，
/// 后续来源复用首个确定结果，避免来源覆盖顺序改变作品资料。
class VideoSourceScrapeBatchContext {
  /// 这一批认出来的作品，按 `VideoSourceScrapeWork.stableKey`：识别结果和联网取到的资料共用，
  /// 各成员落在哪一集仍按各来源重算（[VideoScrapeBatchWork]）。
  final Map<String, VideoScrapeBatchWork> works =
      <String, VideoScrapeBatchWork>{};
}

class VideoSourceScrapeCancellationToken {
  VideoSourceScrapeCancellationToken({this.allowProtectedOverwrite = false});

  bool _cancelled = false;

  /// 仅由本次用户确认授予；来源设置本身不能绕过逐批危险确认。
  final bool allowProtectedOverwrite;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;

  void throwIfCancelled() {
    if (_cancelled) throw const VideoSourceScrapeCancelled();
  }
}

class VideoSourceScrapeCancelled implements Exception {
  const VideoSourceScrapeCancelled();
}

typedef VideoSourceScrapeProgressCallback =
    void Function(VideoSourceScrapeProgress progress);

abstract interface class VideoSourceScrapeRunner {
  /// [plannedWorks] 非空时只处理这个子集（库内自动补刮传「未识别作品」），
  /// 为空时由 runner 自己按来源计划全量展开；[runScope] 落进 run 审计行。
  Future<SourceScrapeReport> scrapeSource(
    SourceLibraryRow source, {
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
    VideoSourceScrapeConfirmationCallback? onConfirmation,
    VideoSourceScrapeBatchContext? batchContext,
    List<VideoSourceScrapeWork>? plannedWorks,
    String runScope = 'source',
  });
}

abstract interface class VideoSourceScrapeInterruptible {
  Future<void> markActiveRunInterrupted();
}

/// 计划里已经没有这个作品了（文件被删、重命名或从来源移出）。
class VideoSourceScrapeWorkNotFound implements Exception {
  const VideoSourceScrapeWorkNotFound(this.workTitle);

  final String workTitle;

  @override
  String toString() => 'VideoSourceScrapeWorkNotFound($workTitle)';
}

/// 旧历史没有稳定键，同名记录不足以决定要修改哪一个真实条目。
class VideoSourceScrapeWorkAmbiguous extends VideoSourceScrapeWorkNotFound {
  const VideoSourceScrapeWorkAmbiguous(super.workTitle);
}

/// 为「跑完之后身份仍未定」的单个作品手动指定资料源作品。
///
/// 批次内确认（[VideoSourceScrapeConfirmationCallback]）只在交互式 run 期间存在，
/// run 一结束候选就没了；而自动刮削根本没有确认回调，歧义作品只留下一个计数。
/// 这个能力把「事后为某个作品选一个 lookup」补上，并且**刻意不新开落库路径**：
/// [rescrapeWorkWithLookup] 把选中的 lookup 当作已确认身份塞回来源刮削管线，
/// 与批次内确认、与下载导入后的精确刮削共用同一条 `_store.apply` 写入。
abstract interface class VideoSourceScrapeManualBinding {
  /// 按用户输入的标题在资料源里搜索候选。作品的剧集/电影形态由来源计划决定，
  /// 调用方不需要（也不应该）自己猜。
  ///
  /// [provider] / [mediaKind] 是用户的显式指定（CLI `video candidates
  /// --provider/--type`）：给了就只搜这个资料源 / 这个形态，不再按主源链「搜到
  /// 第一个有结果的源就停」，也不再用来源计划猜形态——否则主源 AniDB 有一堆歧义
  /// 候选时 TMDB 永远搜不到，计划误判成剧集的剧场版也永远搜不到电影。
  Future<List<VideoSourceScrapeConfirmationCandidate>> searchManualCandidates({
    SourceLibraryRow? source,
    required String workTitle,
    String? workStableKey,
    required String query,
    VideoMetadataProviderKind? provider,
    VideoMetadataMediaKind? mediaKind,
  });

  /// 拉取 [lookup] 指向作品的完整资料（候选搜索结果只是摘要）。provider 不可用
  /// 返回 null。互联 7b「客户端代 host 刮削」用它拿到要回写的完整模型。
  Future<VideoMetadataWork?> fetchWorkForLookup(VideoMetadataLookup lookup);

  /// 按 [lookup] 重刮 [workTitle] 这一个作品。作品不在当前来源计划里时抛
  /// [VideoSourceScrapeWorkNotFound]。
  Future<SourceScrapeReport> rescrapeWorkWithLookup({
    required SourceLibraryRow source,
    required String workTitle,
    String? workStableKey,
    required VideoMetadataLookup lookup,
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
  });
}

/// 「让 AI 识别这一部」能力：对单个作品重跑识别，强制重问 AI（绕过同批判定
/// 缓存），资料源查无时允许 AI 给出搜索词再搜一轮。结论仍走与批次相同的门槛
/// 与写库路径；AI 的参与情况以 `ai:*` 运行警告落进返回的报告。
abstract interface class VideoSourceScrapeAiIdentify {
  /// 视频作品识别当前是否指派了可用的 AI 提供商（每次现算）。
  bool get aiIdentityAvailable;

  /// 作品不在当前来源计划里时抛 [VideoSourceScrapeWorkNotFound]。
  Future<SourceScrapeReport> identifyWorkWithAi({
    required SourceLibraryRow source,
    required String workTitle,
    String? workStableKey,
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
  });
}

/// 「TMDB 备选排序」能力（Shoko `TMDB_AlternateOrdering` +
/// `PreferredAlternateOrderingID`）：列出一部剧在资料源上的全部备选排序，供用户
/// 选一个；选定后写作品行并上 `episodeGroup` 字段锁，再经
/// [VideoSourceScrapeManualBinding.rescrapeWorkWithLookup] 用带分组 id 的
/// lookup 重刮——季集结构与 AniDB 集级链接随之按分组编排重算，不新开写库路径。
abstract interface class VideoSourceScrapeEpisodeOrdering {
  Future<List<VideoMetadataEpisodeGroupSummary>> listEpisodeGroups(
    VideoMetadataLookup lookup,
  );
}

/// 一条排队中的「手动指定作品」请求。
///
/// 手动重刮与批次刮削共用同一把互斥门（同样联网、同样受 AniDB 限流、同样写库与
/// sidecar），所以它不能并行；但「不能并行」不等于「必须拒绝」——早先第二条请求
/// 直接抛 StateError，UI 只好把所有条目的搜索按钮一起灰掉，用户被迫盯着一条刮完
/// 才能点下一条。排队后串行执行，用户可以一口气把整屏未识别作品都指定完。
class VideoSourceScrapeManualRequest {
  VideoSourceScrapeManualRequest({
    required this.source,
    required this.workTitle,
    this.workStableKey,
    required this.lookup,
  });

  /// 提交时的调用上下文：排队的请求在上一批的收尾里接棒，执行时要按提交它的那次调用
  /// 核对「AI 由谁做」，不沿用上一批的。
  final AiCallContext? aiContext = AiCallContext.current;

  final SourceLibraryRow source;
  final String workTitle;
  final String? workStableKey;

  /// 用户指定的身份；null = 「AI 识别」请求（见 [VideoSourceScrapeAiIdentify]）。
  final VideoMetadataLookup? lookup;
  final Completer<SourceScrapeReport> completer =
      Completer<SourceScrapeReport>();

  /// 当前计划按稳定键识别作品；历史记录没有键时才沿用标题。
  bool matches({
    required int sourceId,
    required String workTitle,
    String? workStableKey,
  }) =>
      source.id == sourceId &&
      (workStableKey != null
          ? this.workStableKey == workStableKey
          : this.workTitle == workTitle);
}

/// 一批排队中的作品子集（[VideoSourceScrapeTaskController.enqueueWorkSubsets]）。
class _QueuedBatch {
  _QueuedBatch(this.worksBySource);

  final Map<SourceLibraryRow, List<VideoSourceScrapeWork>> worksBySource;

  /// 提交时的 AI 调用上下文：轮到执行时已不在提交者的调用栈里。
  final AiCallContext? aiContext = AiCallContext.current;
  final Completer<SourceScrapeReport> completer =
      Completer<SourceScrapeReport>();
}

/// App/HomePage 生命周期级控制器：所有入口共用一把锁，保证同一时刻只有一个联网
/// 批次。任务 Future 不属于弹窗，关闭弹窗或切换媒体库视图不会中止它。
class VideoSourceScrapeTaskController extends EngineChangeNotifier {
  VideoSourceScrapeTaskController(this._runner);

  final VideoSourceScrapeRunner _runner;
  VideoSourceScrapeCancellationToken? _token;
  Future<SourceScrapeReport>? _active;
  Completer<VideoSourceScrapeConfirmationCandidate?>? _confirmationCompleter;
  VideoSourceScrapeConfirmation? _pendingConfirmation;
  int? _scanningSourceId;
  bool _disposed = false;
  VideoSourceScrapeProgress _progress = const VideoSourceScrapeProgress();

  /// 等待执行的手动重刮请求（FIFO）。批次跑着时也可以往里塞，批次结束后接棒。
  final List<VideoSourceScrapeManualRequest> _manualQueue =
      <VideoSourceScrapeManualRequest>[];

  /// 等待执行的作品子集批次（FIFO），排在手动重刮之后。
  final List<_QueuedBatch> _batchQueue = <_QueuedBatch>[];

  /// 正在执行的那一条手动重刮；批次刮削期间为 null。
  VideoSourceScrapeManualRequest? _activeManualRequest;

  VideoSourceScrapeProgress get progress => _progress;
  bool get isRunning => _active != null;
  Future<SourceScrapeReport>? get activeTask => _active;
  VideoSourceScrapeConfirmation? get pendingConfirmation =>
      _pendingConfirmation;
  int? get scanningSourceId => _scanningSourceId;
  bool get isScanning => _scanningSourceId != null;
  bool get isBusy => isRunning || isScanning;

  /// 正在执行的手动重刮请求（没有则为 null）。
  VideoSourceScrapeManualRequest? get activeManualRequest =>
      _activeManualRequest;

  /// 还在排队、尚未开始的手动重刮请求数。
  int get queuedManualRequestCount => _manualQueue.length;

  /// 只读队列快照，任务面板关闭后重开仍能显示每一条待执行请求。
  List<VideoSourceScrapeManualRequest> get queuedManualRequests =>
      List<VideoSourceScrapeManualRequest>.unmodifiable(_manualQueue);

  /// 只撤回尚未执行的请求，不中断当前作品或其它排队任务。
  bool cancelQueuedManualRequest(VideoSourceScrapeManualRequest request) {
    if (_disposed || !_manualQueue.remove(request)) return false;
    request.completer.completeError(
      const VideoSourceScrapeCancelled(),
      StackTrace.current,
    );
    notifyListeners();
    return true;
  }

  /// 该作品是否已提交手动重刮（正在跑或还在队列里）。UI 据此把单条标成忙，
  /// 而不是把整屏按钮一起灰掉。
  bool isManualRequestPending({
    required int sourceId,
    required String workTitle,
    String? workStableKey,
  }) =>
      _activeManualRequest?.matches(
            sourceId: sourceId,
            workTitle: workTitle,
            workStableKey: workStableKey,
          ) ==
          true ||
      _manualQueue.any(
        (VideoSourceScrapeManualRequest request) => request.matches(
          sourceId: sourceId,
          workTitle: workTitle,
          workStableKey: workStableKey,
        ),
      );

  Future<SourceScrapeReport> scrapeSource(
    SourceLibraryRow source, {
    bool interactive = false,
    bool allowProtectedOverwrite = false,
  }) => _start(
    <SourceLibraryRow>[source],
    interactive: interactive,
    allowProtectedOverwrite: allowProtectedOverwrite,
  );

  Future<SourceScrapeReport> scrapeAllSources(
    Iterable<SourceLibraryRow> sources, {
    bool interactive = false,
    bool allowProtectedOverwrite = false,
  }) => _start(
    sources.where(isVideoScrapeScope),
    interactive: interactive,
    allowProtectedOverwrite: allowProtectedOverwrite,
  );

  /// 库内自动补刮批次：只刮各来源给定的「未识别作品」子集，run 记
  /// scope='sweep'。与手动批次共用同一把互斥门、同一个进度面板；已有批次在
  /// 跑时直接返回那个批次（不排队），由调用方先看 [isBusy] 决定要不要发起。
  Future<SourceScrapeReport> scrapeWorkSubsets(
    Map<SourceLibraryRow, List<VideoSourceScrapeWork>> worksBySource,
  ) => _start(
    worksBySource.keys.where(isVideoScrapeScope),
    interactive: false,
    allowProtectedOverwrite: false,
    plannedWorksBySource: <int, List<VideoSourceScrapeWork>>{
      for (final MapEntry<SourceLibraryRow, List<VideoSourceScrapeWork>> entry
          in worksBySource.entries)
        entry.key.id: entry.value,
    },
    runScope: 'sweep',
  );

  /// [scrapeWorkSubsets] 的排队版：门被占着就等前面的跑完再接棒，返回的一定是自己这一批的结果。
  /// 等门和提交都在控制器里同步完成；调用方自己等 [isBusy] 变 false 再提交，会被队列里的下一条
  /// 抢先，拿到别人的结果。
  Future<SourceScrapeReport> enqueueWorkSubsets(
    Map<SourceLibraryRow, List<VideoSourceScrapeWork>> worksBySource,
  ) {
    if (_disposed) {
      return Future<SourceScrapeReport>.error(StateError('视频来源任务控制器已释放'));
    }
    final _QueuedBatch batch = _QueuedBatch(worksBySource);
    _batchQueue.add(batch);
    _pumpQueue();
    return batch.completer.future;
  }

  /// 当前 runner 是否支持「AI 识别」单个作品。
  bool get supportsAiIdentify => _runner is VideoSourceScrapeAiIdentify;

  /// 视频作品识别当前是否指派了可用的 AI（每次现算；不支持时 false）。
  bool get aiIdentityAvailable {
    // Object 而不是 Runner：能力接口不是 Runner 的子类型，声明成 Runner 不提升。
    final Object runner = _runner;
    return runner is VideoSourceScrapeAiIdentify && runner.aiIdentityAvailable;
  }

  /// 让 AI 重新识别单个作品。与手动指定共用同一条 FIFO 队列与互斥门。
  Future<SourceScrapeReport> identifyWorkWithAi({
    required SourceLibraryRow source,
    required String workTitle,
    String? workStableKey,
  }) {
    if (_disposed) {
      return Future<SourceScrapeReport>.error(StateError('视频来源任务控制器已释放'));
    }
    if (_runner is! VideoSourceScrapeAiIdentify) {
      return Future<SourceScrapeReport>.error(StateError('当前刮削实现不支持 AI 识别'));
    }
    return _enqueueManual(
      VideoSourceScrapeManualRequest(
        source: source,
        workTitle: workTitle,
        workStableKey: workStableKey,
        lookup: null,
      ),
    );
  }

  /// 当前 runner 是否支持事后手动指定作品。
  bool get supportsManualBinding => _runner is VideoSourceScrapeManualBinding;

  bool get supportsEpisodeOrdering =>
      _runner is VideoSourceScrapeEpisodeOrdering;

  /// 只读：[lookup] 那部剧的全部备选排序；实现不支持 / 非剧集 → 空表。
  Future<List<VideoMetadataEpisodeGroupSummary>> listEpisodeGroups(
    VideoMetadataLookup lookup,
  ) {
    if (_disposed || _runner is! VideoSourceScrapeEpisodeOrdering) {
      return Future<List<VideoMetadataEpisodeGroupSummary>>.value(
        const <VideoMetadataEpisodeGroupSummary>[],
      );
    }
    return (_runner as VideoSourceScrapeEpisodeOrdering).listEpisodeGroups(
      lookup,
    );
  }

  /// 只读的候选搜索：不写库、不抢刮削互斥门，用户可以在批次跑着时先查。
  Future<List<VideoSourceScrapeConfirmationCandidate>> searchManualCandidates({
    SourceLibraryRow? source,
    required String workTitle,
    String? workStableKey,
    required String query,
    VideoMetadataProviderKind? provider,
    VideoMetadataMediaKind? mediaKind,
  }) {
    if (_disposed || _runner is! VideoSourceScrapeManualBinding) {
      return Future<List<VideoSourceScrapeConfirmationCandidate>>.value(
        const <VideoSourceScrapeConfirmationCandidate>[],
      );
    }
    return (_runner as VideoSourceScrapeManualBinding).searchManualCandidates(
      source: source,
      workTitle: workTitle,
      workStableKey: workStableKey,
      query: query,
      provider: provider,
      mediaKind: mediaKind,
    );
  }

  /// 拉取 [lookup] 的完整作品资料（7b 回写用）；实现不支持手动绑定时返回 null。
  Future<VideoMetadataWork?> fetchWorkForLookup(VideoMetadataLookup lookup) {
    if (_disposed || _runner is! VideoSourceScrapeManualBinding) {
      return Future<VideoMetadataWork?>.value(null);
    }
    return (_runner as VideoSourceScrapeManualBinding).fetchWorkForLookup(
      lookup,
    );
  }

  /// 按用户手动选中的身份重刮单个作品。
  ///
  /// 与批次共用同一把互斥门——它同样联网、同样写库、同样写 sidecar，不能和批次
  /// 并行跑。但重复提交不再被拒绝：请求进 FIFO 队列，门一空就按提交顺序接棒，
  /// 所以用户可以连着指定多个作品而不必等前一条刮完（返回的 Future 仍然对应
  /// 调用方自己那一条的结果）。
  Future<SourceScrapeReport> rescrapeWorkWithLookup({
    required SourceLibraryRow source,
    required String workTitle,
    String? workStableKey,
    required VideoMetadataLookup lookup,
  }) {
    if (_disposed) {
      return Future<SourceScrapeReport>.error(StateError('视频来源任务控制器已释放'));
    }
    if (_runner is! VideoSourceScrapeManualBinding) {
      return Future<SourceScrapeReport>.error(StateError('当前刮削实现不支持手动指定作品'));
    }
    return _enqueueManual(
      VideoSourceScrapeManualRequest(
        source: source,
        workTitle: workTitle,
        workStableKey: workStableKey,
        lookup: lookup,
      ),
    );
  }

  Future<SourceScrapeReport> _enqueueManual(
    VideoSourceScrapeManualRequest request,
  ) {
    _manualQueue.add(request);
    if (!_disposed) notifyListeners();
    _pumpQueue();
    return request.completer.future;
  }

  /// 最近几批外部 AI 发起的刮削里交给它判断的作品（用户选了由外部 AI 自己做），旧的在前。
  /// 批次在后台跑，结论只能从状态操作里取；每批自己有条数与字节上限（[AiPendingLog]）。
  final AiPendingShelf _aiPending = AiPendingShelf();

  Iterable<AiPendingLog> get aiPending => _aiPending.logs;

  Future<SourceScrapeReport> _keepingAiPending(
    AiCallContext? context,
    Future<SourceScrapeReport> Function() run,
  ) {
    if (context != null && context.origin.isExternalAi) {
      _aiPending.keep(context.pending);
    }
    return AiCallContext.runIn(context, run);
  }

  /// 队列泵：门空了就取队首执行（手动重刮先于批次）；门被批次或扫描占着就什么也不做——它们的
  /// 收尾会再调一次本方法接棒。
  void _pumpQueue() {
    if (_disposed || _active != null || _scanningSourceId != null) return;
    if (_manualQueue.isNotEmpty) {
      _startNextManual();
    } else if (_batchQueue.isNotEmpty) {
      final _QueuedBatch batch = _batchQueue.removeAt(0);
      batch.completer.complete(
        AiCallContext.runIn(
          batch.aiContext,
          () => scrapeWorkSubsets(batch.worksBySource),
        ),
      );
    }
  }

  void _startNextManual() {
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) {
      // 资料清理期间整条队列都跑不了，逐条报错比让它们无限期挂着诚实。
      _failQueued(VideoScrapeMaintenanceActiveError());
      return;
    }
    final VideoSourceScrapeManualRequest request = _manualQueue.removeAt(0);
    final VideoSourceScrapeCancellationToken token =
        VideoSourceScrapeCancellationToken();
    _token = token;
    _activeManualRequest = request;
    _progress = VideoSourceScrapeProgress(
      phase: VideoSourceScrapePhase.planning,
      sourceId: request.source.id,
      sourceLabel: request.source.label,
      currentWorkTitle: request.workTitle,
      total: 1,
    );
    final VideoMetadataLookup? lookup = request.lookup;
    final Future<SourceScrapeReport> future = _runManualRescrape(
      request.source,
      () => _keepingAiPending(
        request.aiContext,
        () => lookup == null
            ? (_runner as VideoSourceScrapeAiIdentify).identifyWorkWithAi(
                source: request.source,
                workTitle: request.workTitle,
                workStableKey: request.workStableKey,
                cancellationToken: token,
                onProgress: _publish,
              )
            : (_runner as VideoSourceScrapeManualBinding)
                  .rescrapeWorkWithLookup(
                    source: request.source,
                    workTitle: request.workTitle,
                    workStableKey: request.workStableKey,
                    lookup: lookup,
                    cancellationToken: token,
                    onProgress: _publish,
                  ),
      ),
    );
    _active = future;
    notifyListeners();
    void clear() {
      lease.release();
      if (identical(_active, future)) {
        _active = null;
        _token = null;
        _activeManualRequest = null;
        _clearPendingConfirmation();
        if (!_disposed) notifyListeners();
      }
      _pumpQueue();
    }

    future.then<void>(
      (SourceScrapeReport report) {
        if (!request.completer.isCompleted) request.completer.complete(report);
        clear();
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!request.completer.isCompleted) {
          request.completer.completeError(error, stackTrace);
        }
        clear();
      },
    );
  }

  /// 清空队列并把每条请求以 [error] 结束。取消、释放和门不可用都走这里，
  /// 保证调用方的 Future 不会永远挂着。
  void _failQueued(Object error) {
    final List<_QueuedBatch> batches = List<_QueuedBatch>.of(_batchQueue);
    _batchQueue.clear();
    for (final _QueuedBatch batch in batches) {
      batch.completer.completeError(error, StackTrace.current);
    }
    if (_manualQueue.isEmpty) return;
    final List<VideoSourceScrapeManualRequest> pending =
        List<VideoSourceScrapeManualRequest>.of(_manualQueue);
    _manualQueue.clear();
    for (final VideoSourceScrapeManualRequest request in pending) {
      if (!request.completer.isCompleted) {
        request.completer.completeError(error, StackTrace.current);
      }
    }
    if (!_disposed) notifyListeners();
  }

  /// 与联网刮削共用的应用级互斥门。扫描完成即释放，随后自动刮削可以顺序接棒。
  Future<T> runSourceScan<T>(
    int sourceId,
    Future<T> Function() operation,
  ) async {
    if (_disposed) throw StateError('视频来源任务控制器已释放');
    if (_active != null || _scanningSourceId != null) {
      throw StateError('已有视频来源扫描或刮削任务正在运行');
    }
    final Future<T>? started = tryRunSourceScan(sourceId, operation);
    if (started == null) throw VideoScrapeMaintenanceActiveError();
    return started;
  }

  /// [runSourceScan] 的非抛出版：门被占（已有扫描 / 刮削在跑、刮削资料正在清理、
  /// 控制器已释放）时**不启动**、返回 null，由调用方决定改天再来。来源自动扫描
  /// 用它——自动任务撞上用户手动的刮削 / 清理是常态，不是错误。
  Future<T>? tryRunSourceScan<T>(int sourceId, Future<T> Function() operation) {
    if (_disposed || _active != null || _scanningSourceId != null) {
      return null;
    }
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) return null;
    return _runSourceScanHolding(sourceId, lease, operation);
  }

  Future<T> _runSourceScanHolding<T>(
    int sourceId,
    VideoScrapeOperationLease lease,
    Future<T> Function() operation,
  ) async {
    _scanningSourceId = sourceId;
    notifyListeners();
    try {
      return await operation();
    } finally {
      if (_scanningSourceId == sourceId) _scanningSourceId = null;
      lease.release();
      if (!_disposed) notifyListeners();
      _pumpQueue();
    }
  }

  /// 现在发起 [scrapeSource] / [scrapeAllSources] 会不会被同步挡回：会则返回 [_start]
  /// 将以之失败的那个错误，不会（能开始，或会接到正在跑的批次上）返回 null。
  ///
  /// 手动发起的入口在发起前同步调一次，挡回时只出一条「为什么没开始」的提示，而不是
  /// 先报「已在后台开始」再报失败（拍板台 design-nmv-fyi-tail ②）。与随后的发起之间
  /// 没有 await 时结论与 [_start] 一致：控制器状态与刮削门都只在本 isolate 内同步变化。
  Object? startBlocker() {
    if (_disposed) return StateError('视频来源任务控制器已释放');
    if (_active != null) return null;
    if (_scanningSourceId != null) return VideoSourceScanInProgressError();
    if (VideoScrapeOperationGate.isMaintenanceActive) {
      return VideoScrapeMaintenanceActiveError();
    }
    return null;
  }

  Future<SourceScrapeReport> _start(
    Iterable<SourceLibraryRow> sourceIterable, {
    required bool interactive,
    required bool allowProtectedOverwrite,
    Map<int, List<VideoSourceScrapeWork>>? plannedWorksBySource,
    String runScope = 'source',
  }) {
    final Future<SourceScrapeReport>? running = _active;
    if (running != null && !_disposed) return running;
    final Object? blocker = startBlocker();
    if (blocker != null) return Future<SourceScrapeReport>.error(blocker);
    final List<SourceLibraryRow> sources = sourceIterable.toList(
      growable: false,
    );
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) {
      return Future<SourceScrapeReport>.error(
        VideoScrapeMaintenanceActiveError(),
      );
    }
    final VideoSourceScrapeCancellationToken token =
        VideoSourceScrapeCancellationToken(
          allowProtectedOverwrite: allowProtectedOverwrite,
        );
    _token = token;
    _progress = const VideoSourceScrapeProgress(
      phase: VideoSourceScrapePhase.planning,
    );
    final Future<SourceScrapeReport> future = _keepingAiPending(
      AiCallContext.current,
      () => _run(
        sources,
        token,
        interactive: interactive,
        plannedWorksBySource: plannedWorksBySource,
        runScope: runScope,
      ),
    );
    _active = future;
    // 后台入口依赖 listener 立即展示全局任务按钮；必须在 _active 就绪后通知，
    // 否则监听者会在 planning 阶段读到 isBusy=false，直到下一条网络进度才出现。
    notifyListeners();
    void clear() {
      lease.release();
      if (identical(_active, future)) {
        _active = null;
        _token = null;
        _clearPendingConfirmation();
        if (!_disposed) notifyListeners();
      }
      // 批次占门期间用户可能已经手动指定了几个作品：门一空立刻接棒，
      // 不要等下一次用户交互才把队列跑起来。
      _pumpQueue();
    }

    future.then<void>((_) => clear(), onError: (_, __) => clear());
    return future;
  }

  Future<SourceScrapeReport> _run(
    List<SourceLibraryRow> sources,
    VideoSourceScrapeCancellationToken token, {
    required bool interactive,
    Map<int, List<VideoSourceScrapeWork>>? plannedWorksBySource,
    String runScope = 'source',
  }) async {
    SourceScrapeReport aggregate = SourceScrapeReport(
      sourceIds: <int>[
        for (final SourceLibraryRow source in sources) source.id,
      ],
    );
    final VideoSourceScrapeBatchContext batchContext =
        VideoSourceScrapeBatchContext();
    try {
      for (final SourceLibraryRow source in sources) {
        token.throwIfCancelled();
        final SourceScrapeReport report = await _runner.scrapeSource(
          source,
          cancellationToken: token,
          onProgress: _publish,
          onConfirmation: interactive ? _requestConfirmation : null,
          batchContext: batchContext,
          plannedWorks: plannedWorksBySource?[source.id],
          runScope: runScope,
        );
        aggregate = aggregate.merge(report);
      }
      _publish(
        VideoSourceScrapeProgress(
          phase: VideoSourceScrapePhase.completed,
          current: aggregate.totalWorks,
          total: aggregate.totalWorks,
          report: aggregate,
        ),
      );
      return aggregate;
    } on VideoSourceScrapeCancelled {
      aggregate = SourceScrapeReport(
        sourceIds: aggregate.sourceIds,
        totalWorks: aggregate.totalWorks,
        succeededWorks: aggregate.succeededWorks,
        failedWorks: aggregate.failedWorks,
        pendingConfirmations: aggregate.pendingConfirmations,
        nfoWritten: aggregate.nfoWritten,
        imagesWritten: aggregate.imagesWritten,
        protectedArtifacts: aggregate.protectedArtifacts,
        unchangedArtifacts: aggregate.unchangedArtifacts,
        warnings: aggregate.warnings,
        errors: aggregate.errors,
        cancelled: true,
      );
      _publish(
        VideoSourceScrapeProgress(
          phase: VideoSourceScrapePhase.cancelled,
          report: aggregate,
        ),
      );
      return aggregate;
    } catch (error) {
      _publish(
        VideoSourceScrapeProgress(
          phase: VideoSourceScrapePhase.failed,
          report: aggregate,
          message: error.toString(),
        ),
      );
      rethrow;
    }
  }

  /// 单作品重刮的终态发布。与批次 [_run] 的收尾保持一致：面板照样能看到
  /// 「已完成 / 失败」和这次的报告，而不是停在最后一条中间进度上。
  Future<SourceScrapeReport> _runManualRescrape(
    SourceLibraryRow source,
    Future<SourceScrapeReport> Function() operation,
  ) async {
    try {
      final SourceScrapeReport report = await operation();
      _publish(
        VideoSourceScrapeProgress(
          phase: report.cancelled
              ? VideoSourceScrapePhase.cancelled
              : VideoSourceScrapePhase.completed,
          sourceId: source.id,
          sourceLabel: source.label,
          current: report.totalWorks,
          total: report.totalWorks,
          report: report,
        ),
      );
      return report;
    } on VideoSourceScrapeCancelled {
      final SourceScrapeReport report = SourceScrapeReport(
        sourceIds: <int>[source.id],
        cancelled: true,
      );
      _publish(
        VideoSourceScrapeProgress(
          phase: VideoSourceScrapePhase.cancelled,
          sourceId: source.id,
          sourceLabel: source.label,
          report: report,
        ),
      );
      return report;
    } catch (error) {
      _publish(
        VideoSourceScrapeProgress(
          phase: VideoSourceScrapePhase.failed,
          sourceId: source.id,
          sourceLabel: source.label,
          message: error.toString(),
        ),
      );
      rethrow;
    }
  }

  /// 仅文案变化（ED2K 每读 1 MiB 一条字节进度）的通知最小间隔。
  static const Duration progressMessageInterval = Duration(milliseconds: 250);
  DateTime? _lastProgressNotifyAt;
  Timer? _progressNotifyTimer;

  /// 进度状态总是立即更新；**通知**分两档：阶段 / 作品 / 计数 / 确认 / 报告变化
  /// 立即发，只有 [VideoSourceScrapeProgress.message] 变的（哈希字节进度）节流到
  /// [progressMessageInterval] 一次并补尾沿。监听方里有整页 setState 的外壳，不节流
  /// 时一个 1.5 GB 的文件就是一千多次全树重建——刮削期间 UI 卡顿的主因。
  void _publish(VideoSourceScrapeProgress next) {
    if (_disposed) return;
    final VideoSourceScrapeProgress previous = _progress;
    _progress = next;
    if (!_isMessageOnlyChange(previous, next)) {
      _notifyProgressNow();
      return;
    }
    if (_progressNotifyTimer != null) return; // 尾沿已排队，届时读最新 _progress。
    final DateTime now = DateTime.now();
    final DateTime? last = _lastProgressNotifyAt;
    final Duration elapsed = last == null
        ? progressMessageInterval
        : now.difference(last);
    if (elapsed >= progressMessageInterval) {
      _notifyProgressNow();
      return;
    }
    _progressNotifyTimer = Timer(progressMessageInterval - elapsed, () {
      _progressNotifyTimer = null;
      if (!_disposed) _notifyProgressNow();
    });
  }

  void _notifyProgressNow() {
    _progressNotifyTimer?.cancel();
    _progressNotifyTimer = null;
    _lastProgressNotifyAt = DateTime.now();
    notifyListeners();
  }

  static bool _isMessageOnlyChange(
    VideoSourceScrapeProgress a,
    VideoSourceScrapeProgress b,
  ) =>
      a.phase == b.phase &&
      a.sourceId == b.sourceId &&
      a.sourceLabel == b.sourceLabel &&
      a.currentWorkTitle == b.currentWorkTitle &&
      a.current == b.current &&
      a.total == b.total &&
      identical(a.report, b.report) &&
      identical(a.confirmation, b.confirmation);

  Future<VideoSourceScrapeConfirmationCandidate?> _requestConfirmation(
    VideoSourceScrapeConfirmation confirmation,
  ) {
    if (_disposed || _token?.isCancelled == true) {
      return Future<VideoSourceScrapeConfirmationCandidate?>.value();
    }
    final Completer<VideoSourceScrapeConfirmationCandidate?> completer =
        Completer<VideoSourceScrapeConfirmationCandidate?>();
    _confirmationCompleter = completer;
    _pendingConfirmation = confirmation;
    _progress = VideoSourceScrapeProgress(
      phase: VideoSourceScrapePhase.recognizing,
      sourceId: confirmation.sourceId,
      sourceLabel: confirmation.sourceLabel,
      currentWorkTitle: confirmation.localWorkTitle,
      current: _progress.current,
      total: _progress.total,
      confirmation: confirmation,
    );
    notifyListeners();
    return completer.future.whenComplete(_clearPendingConfirmation);
  }

  /// 用 [candidate] 回答当前待确认项。app 内确认框与桌面 CLI（`video confirm`）
  /// 回答的是同一个待决状态：谁先答算谁的，后到的一方拿到 false（此时完成器已
  /// 完成、只是清理还没跑到微任务，[pendingConfirmation] 可能仍非空，所以「答没
  /// 答上」只能看返回值）。
  bool confirmPending(VideoSourceScrapeConfirmationCandidate candidate) {
    final Completer<VideoSourceScrapeConfirmationCandidate?>? completer =
        _confirmationCompleter;
    if (completer == null || completer.isCompleted) return false;
    completer.complete(candidate);
    return true;
  }

  /// 跳过当前待确认项（作品留在待确认清单里）。返回值语义同 [confirmPending]。
  bool skipPendingConfirmation() {
    final Completer<VideoSourceScrapeConfirmationCandidate?>? completer =
        _confirmationCompleter;
    if (completer == null || completer.isCompleted) return false;
    completer.complete();
    return true;
  }

  void _clearPendingConfirmation() {
    _confirmationCompleter = null;
    _pendingConfirmation = null;
    if (!_disposed) notifyListeners();
  }

  void cancel() {
    _token?.cancel();
    skipPendingConfirmation();
    // 取消是「停下现在这批刮削」，还没轮到的请求一并作废，否则取消完
    // 队列会自己接着跑起来，用户看到的是「取消了个寂寞」。
    _failQueued(const VideoSourceScrapeCancelled());
  }

  /// 应用退出/数据库关闭前调用。网络请求无法保证立刻被底层 socket 取消，但下一阶段
  /// 边界会停止；持久 run 由 runner 标成 interrupted。
  void markInterrupted() {
    cancel();
    if (_runner case final VideoSourceScrapeInterruptible interruptible) {
      unawaited(interruptible.markActiveRunInterrupted());
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _progressNotifyTimer?.cancel();
    _progressNotifyTimer = null;
    _token?.cancel();
    _failQueued(StateError('视频来源任务控制器已释放'));
    final Completer<VideoSourceScrapeConfirmationCandidate?>? completer =
        _confirmationCompleter;
    if (completer != null && !completer.isCompleted) completer.complete();
    _confirmationCompleter = null;
    _pendingConfirmation = null;
    super.dispose();
  }
}
