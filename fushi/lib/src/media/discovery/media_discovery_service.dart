/// 发现源聚合：把一次请求扇出到（按能力筛过的）多个源，保留部分成功。
///
/// 刻意**不做**跨源去重合并——资源发现（种子/直链）不同于视频元数据发现：
/// 同名资源在不同源就是不同的下载物（版本/压制/打包都不同），合并只会
/// 抹掉用户要做的选择。结果按源分片（[DiscoverySourceSlice]）返回，
/// UI 想平铺就用 [DiscoveryAggregateResult.entries]，想分组就用 slices。
///
/// 搜索请求的每个分片在这里统一按相关度重排（`discovery_search_relevance.dart`，
/// 反馈 80S7Esbdec）：源后端的匹配口径不可控（shinnku 是字符级模糊匹配），
/// 聚合层是所有消费方（发现页 / AI 下载 / ctl）共同的唯一出口。
library;

import 'dart:async';

import 'package:fushi_core/fushi_core.dart' show ContractError;
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi/src/media/discovery/discovery_search_relevance.dart';
import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi/src/utils/misc/bounded_concurrency.dart';

/// 一个源贡献的结果分片。
class DiscoverySourceSlice {
  const DiscoverySourceSlice({required this.sourceId, required this.page});

  final String sourceId;
  final DiscoveryResultPage page;
}

/// 聚合结果：分片按源 priority 顺序排列；失败与成功并存（部分成功语义
/// 与 `ProviderBatchResult` 一致：单源挂了亮徽标，不拖垮整页）。
class DiscoveryAggregateResult {
  DiscoveryAggregateResult({
    Iterable<DiscoverySourceSlice> slices = const <DiscoverySourceSlice>[],
    Iterable<ExternalProviderFailure> failures =
        const <ExternalProviderFailure>[],
    Iterable<String> successfulSourceIds = const <String>[],
  }) : slices = List<DiscoverySourceSlice>.unmodifiable(slices),
       failures = List<ExternalProviderFailure>.unmodifiable(failures),
       successfulSourceIds = Set<String>.unmodifiable(successfulSourceIds);

  final List<DiscoverySourceSlice> slices;
  final List<ExternalProviderFailure> failures;

  /// 至少有一个媒体域应答成功的来源（空结果也算）。
  final Set<String> successfulSourceIds;

  int get successfulSourceCount => successfulSourceIds.length;

  /// 平铺视图（保持源 priority 顺序）。
  List<DiscoveryEntry> get entries => <DiscoveryEntry>[
    for (final DiscoverySourceSlice slice in slices) ...slice.page.entries,
  ];

  bool get hasMore =>
      slices.any((DiscoverySourceSlice slice) => slice.page.hasMore);

  bool get hasFailures => failures.isNotEmpty;

  /// 空结果 + 一个源宕机 ≠ 全绿的空结果——语义对齐 `ProviderBatchResult.isPartial`。
  bool get isPartial => successfulSourceCount > 0 && hasFailures;
  bool get isTotalFailure => successfulSourceCount == 0 && hasFailures;
}

/// 发现源注册表 + 请求扇出。无状态（源开关/默认源等用户偏好由组装点筛好
/// 再构造，或经 [sourceById] 单源直查），生命周期由持有者管理。
class MediaDiscoveryService {
  MediaDiscoveryService({required Iterable<MediaDiscoverySource> sources})
    : _sources = List<MediaDiscoverySource>.of(sources)
        ..sort(
          (MediaDiscoverySource a, MediaDiscoverySource b) =>
              a.priority.compareTo(b.priority),
        );

  final List<MediaDiscoverySource> _sources;

  List<MediaDiscoverySource> get sources =>
      List<MediaDiscoverySource>.unmodifiable(_sources);

  MediaDiscoverySource? sourceById(String id) {
    for (final MediaDiscoverySource source in _sources) {
      if (source.id == id) return source;
    }
    return null;
  }

  /// 支持 [kind] 的源，按 priority 排序（源切换下拉的选项列表）。
  List<MediaDiscoverySource> sourcesFor(DiscoveryMediaKind kind) => _sources
      .where((MediaDiscoverySource s) => s.capabilities.kinds.contains(kind))
      .toList();

  /// 执行一次发现请求。
  ///
  /// [sourceId] null = 「全部源」：扇出到所有支持该域且支持搜索的源。
  ///
  /// **聚合模式只做搜索**：目录浏览（不带 query）整个是源内语义——深层路径
  /// （`request.path != null`）固然只对单一源有意义，根目录同理：把 N 个源的
  /// 根目录混在一张列表里，用户既看不出哪条属于谁，也没法继续下钻。更糟的是
  /// 「全部源」会被静默退化成「恰好声明了 supportsBrowse 的那一个源」，把单源
  /// 的根目录冒充成聚合结果（BUG-1711）。所以非搜索请求必须指定 [sourceId]，
  /// 否则 [ArgumentError]；UI 侧的空查询聚合态应当让用户先选来源。
  ///
  /// [disabledSourceIds] 只作用于聚合扇出（默认聚合排除的源，如 18+ 源）；
  /// 显式指定 [sourceId] 时不受它限制——用户点名即同意。
  ///
  /// [onUpdate]：**渐进交付**（模式取自漫画全源搜索）——每有一个源完成就用
  /// 当前累积结果回调一次，快源不等慢源；分片顺序始终按 priority，不随完成
  /// 顺序跳动。最终完整结果仍由返回值给出。[maxConcurrent] 限流只为不让
  /// 几十个源同时打出去。
  Future<DiscoveryAggregateResult> load(
    DiscoveryRequest request, {
    String? sourceId,
    Set<String> disabledSourceIds = const <String>{},
    void Function(DiscoveryAggregateResult partial)? onUpdate,
    int maxConcurrent = 6,
  }) async {
    if (sourceId == null && !request.isSearch) {
      throw ContractError(
        'browsing is source-local; aggregate mode only supports search, '
        'pass sourceId',
      );
    }

    final List<MediaDiscoverySource> candidates;
    if (sourceId != null) {
      final MediaDiscoverySource? source = sourceById(sourceId);
      if (source == null) {
        throw ContractError.value(sourceId, 'sourceId', 'unknown source');
      }
      candidates = <MediaDiscoverySource>[source];
    } else {
      // 聚合恒为搜索（上面的入参约束已挡下非搜索），只按搜索能力筛。
      candidates = sourcesFor(request.kind)
          .where(
            (MediaDiscoverySource s) =>
                !disabledSourceIds.contains(s.id) &&
                s.capabilities.supportsSearch,
          )
          .toList();
    }
    if (candidates.isEmpty) return DiscoveryAggregateResult();

    final List<ProviderBatchResult<DiscoveryResultPage>?> results =
        List<ProviderBatchResult<DiscoveryResultPage>?>.filled(
          candidates.length,
          null,
        );
    await runBoundedTasks(
      List<int>.generate(candidates.length, (int i) => i),
      maxConcurrent: maxConcurrent,
      task: (int i) async {
        results[i] = _rankByRelevance(
          await _invoke(candidates[i], request),
          request,
        );
        onUpdate?.call(_assemble(candidates, results));
      },
    );
    return _assemble(candidates, results);
  }

  /// 同一次请求对 [kinds] 里每个媒体域各发一遍再合并（书页的「全部」= 小说 + 有声书）。
  ///
  /// 指定 [sourceId] 时只对该源支持的域发。目录 / 直链类的源（AList）对每个域返回同
  /// 一份列表：同源同 id 且来自同一地址的条目只留一条，域按 [preferKind] 定（域决定
  /// 下载目录与导入器）。分片按源 priority 排，同源的几个域并成相邻的分片。
  Future<DiscoveryAggregateResult> loadKinds(
    List<DiscoveryMediaKind> kinds,
    DiscoveryRequest Function(DiscoveryMediaKind kind) requestFor, {
    required DiscoveryMediaKind Function(DiscoveryResourceItem item) preferKind,
    String? sourceId,
    Set<String> disabledSourceIds = const <String>{},
    void Function(DiscoveryAggregateResult partial)? onUpdate,
  }) async {
    final Set<DiscoveryMediaKind>? supported = sourceId == null
        ? null
        : sourceById(sourceId)?.capabilities.kinds;
    final List<DiscoveryMediaKind> active = <DiscoveryMediaKind>[
      for (final DiscoveryMediaKind kind in kinds)
        if (supported == null || supported.contains(kind)) kind,
    ];
    final List<DiscoveryAggregateResult?> parts =
        List<DiscoveryAggregateResult?>.filled(active.length, null);
    DiscoveryAggregateResult merged() => active.length == 1
        ? parts.single ?? DiscoveryAggregateResult()
        : _mergeKinds(<DiscoveryAggregateResult>[
            for (final DiscoveryAggregateResult? part in parts)
              if (part != null) part,
          ], preferKind);
    await Future.wait(<Future<void>>[
      for (int i = 0; i < active.length; i++)
        () async {
          parts[i] = await load(
            requestFor(active[i]),
            sourceId: sourceId,
            disabledSourceIds: disabledSourceIds,
            onUpdate: onUpdate == null
                ? null
                : (DiscoveryAggregateResult partial) {
                    parts[i] = partial;
                    onUpdate(merged());
                  },
          );
        }(),
    ]);
    return merged();
  }

  DiscoveryAggregateResult _mergeKinds(
    List<DiscoveryAggregateResult> parts,
    DiscoveryMediaKind Function(DiscoveryResourceItem item) preferKind,
  ) {
    // 同一条目跨域时该留哪一份：先收齐，再按 preferKind 取；都不是首选域就留先到的。
    String idOf(DiscoveryEntry entry) => switch (entry) {
      DiscoveryFolder() => 'dir\u0000${entry.path}',
      DiscoveryResourceItem() => switch (entry.payload) {
        // 同一条书目的正文与有声版是两个不同的文件（OPDS），不合并。
        DiscoveryHttpPayload(:final String url) =>
          'item\u0000${entry.id}\u0000$url',
        _ => 'item\u0000${entry.id}',
      },
    };
    final Map<String, DiscoveryEntry> chosen = <String, DiscoveryEntry>{};
    final List<DiscoverySourceSlice> slices = <DiscoverySourceSlice>[
      for (final MediaDiscoverySource source in _sources)
        for (final DiscoveryAggregateResult part in parts)
          for (final DiscoverySourceSlice slice in part.slices)
            if (slice.sourceId == source.id) slice,
    ];
    String keyOf(DiscoverySourceSlice slice, DiscoveryEntry entry) =>
        '${slice.sourceId}\u0000${idOf(entry)}';
    for (final DiscoverySourceSlice slice in slices) {
      for (final DiscoveryEntry entry in slice.page.entries) {
        final String key = keyOf(slice, entry);
        final bool preferred =
            entry is DiscoveryResourceItem && entry.kind == preferKind(entry);
        if (preferred || !chosen.containsKey(key)) chosen[key] = entry;
      }
    }
    final Set<String> placed = <String>{};
    return DiscoveryAggregateResult(
      slices: <DiscoverySourceSlice>[
        for (final DiscoverySourceSlice slice in slices)
          DiscoverySourceSlice(
            sourceId: slice.sourceId,
            page: DiscoveryResultPage(
              entries: <DiscoveryEntry>[
                for (final DiscoveryEntry entry in slice.page.entries)
                  if (placed.add(keyOf(slice, entry)))
                    chosen[keyOf(slice, entry)]!,
              ],
              page: slice.page.page,
              hasMore: slice.page.hasMore,
            ),
          ),
      ],
      failures: <ExternalProviderFailure>[
        for (final DiscoveryAggregateResult part in parts) ...part.failures,
      ],
      successfulSourceIds: <String>{
        for (final DiscoveryAggregateResult part in parts)
          ...part.successfulSourceIds,
      },
    );
  }

  /// 把（可能尚未全部完成的）逐源结果拼成聚合快照；未完成的源直接跳过。
  static DiscoveryAggregateResult _assemble(
    List<MediaDiscoverySource> candidates,
    List<ProviderBatchResult<DiscoveryResultPage>?> results,
  ) {
    final List<DiscoverySourceSlice> slices = <DiscoverySourceSlice>[];
    final List<ExternalProviderFailure> failures = <ExternalProviderFailure>[];
    final Set<String> successfulSourceIds = <String>{};
    for (int i = 0; i < candidates.length; i++) {
      final ProviderBatchResult<DiscoveryResultPage>? result = results[i];
      if (result == null) continue;
      for (final DiscoveryResultPage page in result.items) {
        slices.add(
          DiscoverySourceSlice(sourceId: candidates[i].id, page: page),
        );
      }
      failures.addAll(result.failures);
      if (result.successfulProviderCount > 0) {
        successfulSourceIds.add(candidates[i].id);
      }
    }
    return DiscoveryAggregateResult(
      slices: slices,
      failures: failures,
      successfulSourceIds: successfulSourceIds,
    );
  }

  /// 搜索请求：每页条目按相关度降序**稳定**重排（命中的在前，同档保持源给的
  /// 原序）。不删条目——源可能按聚合层看不到的字段（作者 / 系列）命中，折叠
  /// 与否交给 UI（发现页折进「疑似不相关」）。浏览请求原样返回。
  static ProviderBatchResult<DiscoveryResultPage> _rankByRelevance(
    ProviderBatchResult<DiscoveryResultPage> result,
    DiscoveryRequest request,
  ) {
    final String? query = request.query;
    if (!request.isSearch || query == null) return result;
    return ProviderBatchResult<DiscoveryResultPage>(
      items: <DiscoveryResultPage>[
        for (final DiscoveryResultPage page in result.items)
          DiscoveryResultPage(
            entries: rankDiscoveryEntriesByRelevance(query, page.entries),
            page: page.page,
            hasMore: page.hasMore,
          ),
      ],
      failures: result.failures,
      successfulProviderCount: result.successfulProviderCount,
    );
  }

  /// 单源调用：源实现抛出的任何东西都收敛成脱敏失败，绝不让一个源的异常
  /// 炸掉整次扇出。
  Future<ProviderBatchResult<DiscoveryResultPage>> _invoke(
    MediaDiscoverySource source,
    DiscoveryRequest request,
  ) async {
    try {
      return request.isSearch
          ? await source.search(request)
          : await source.browse(request);
    } catch (e) {
      return ProviderBatchResult<DiscoveryResultPage>.failure(
        ExternalProviderFailure.fromException(
          providerId: source.id,
          operation: request.isSearch ? 'search' : 'browse',
          error: e,
        ),
      );
    }
  }

  void close() {
    for (final MediaDiscoverySource source in _sources) {
      source.close();
    }
  }
}
