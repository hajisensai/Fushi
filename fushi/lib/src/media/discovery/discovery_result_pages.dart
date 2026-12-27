/// 发现页一轮查询的结果，按「来源 × 页」存放。
library;

import 'package:collection/collection.dart' show mergeSort;
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/external_provider.dart';

import 'package:fushi/src/media/discovery/media_discovery_service.dart';

/// 某个来源某一页此刻的应答。
class _SourcePage {
  const _SourcePage({
    required this.request,
    required this.succeeded,
    required this.hasMore,
    required this.entries,
    required this.failures,
  });

  /// 写下它的那次请求（[DiscoveryResultPages.beginRequest]）。
  final int request;
  final bool succeeded;
  final bool hasMore;
  final List<DiscoveryEntry> entries;
  final List<ExternalProviderFailure> failures;
}

/// 一轮查询（同一关键词 / 目录 / 来源范围）已经拿到的结果。
///
/// 首页的渐进交付、翻页、单源重试会同时在途、先后不定：每次应答只写自己那几个
/// 「来源 × 页」，整张列表、失败与「还有没有下一页」都由各份派生，不存在一方拿旧快照
/// 覆盖另一方。同一份有两次请求在写时，以后发出的那次为准，与谁先返回无关。
class DiscoveryResultPages {
  DiscoveryResultPages({required int Function(String sourceId) sourceOrder})
    : _sourceOrder = sourceOrder;

  /// 来源的先后（注册表里的 priority 顺序）：同一页内按它排。
  final int Function(String sourceId) _sourceOrder;

  final Map<(String, int), _SourcePage> _pages = <(String, int), _SourcePage>{};
  int _lastRequest = 0;

  List<DiscoveryEntry> _entries = const <DiscoveryEntry>[];
  List<ExternalProviderFailure> _failures = const <ExternalProviderFailure>[];

  /// 全部条目：先按页、同页按来源顺序，跨页重复的只留第一条。
  List<DiscoveryEntry> get entries => _entries;

  /// 各份里的失败（未去重）。
  List<ExternalProviderFailure> get failures => _failures;

  /// 有失败，且没有任何来源的任何一页成功过。
  bool get isTotalFailure =>
      _failures.isNotEmpty &&
      !_pages.values.any((_SourcePage page) => page.succeeded);

  /// 第 [page] 页之后还有没有。
  bool hasMoreAfter(int page) => _pages.entries.any(
    (MapEntry<(String, int), _SourcePage> e) =>
        e.key.$2 == page && e.value.hasMore,
  );

  /// [sourceId] 有失败的那几页，从前往后。
  List<int> failedPagesOf(String sourceId) => <int>[
    for (final MapEntry<(String, int), _SourcePage> e in _pages.entries)
      if (e.key.$1 == sourceId && e.value.failures.isNotEmpty) e.key.$2,
  ]..sort();

  /// 发请求前取号，写回时交给 [write]。
  int beginRequest() => ++_lastRequest;

  /// 换了一轮查询：旧结果全部作废。号不回退。
  void clear() {
    _pages.clear();
    _derive();
  }

  /// 把第 [page] 页的应答（渐进的部分结果也走这里）写进它涉及的来源。
  void write(int request, int page, DiscoveryAggregateResult result) {
    final Set<String> sourceIds = <String>{
      ...result.successfulSourceIds,
      for (final ExternalProviderFailure f in result.failures) f.providerId,
    };
    for (final String sourceId in sourceIds) {
      final (String, int) key = (sourceId, page);
      final _SourcePage? previous = _pages[key];
      if (previous != null && previous.request > request) continue;
      final Iterable<DiscoverySourceSlice> slices = result.slices.where(
        (DiscoverySourceSlice slice) => slice.sourceId == sourceId,
      );
      final List<ExternalProviderFailure> failures = <ExternalProviderFailure>[
        for (final ExternalProviderFailure f in result.failures)
          if (f.providerId == sourceId) f,
      ];
      // 一个来源按媒体域各问一次，可能只成了一半。重试没全成时，上一次已经拿到的
      // 那一半不丢。
      final _SourcePage? kept =
          failures.isNotEmpty && previous != null && previous.request < request
          ? previous
          : null;
      _pages[key] = _SourcePage(
        request: request,
        succeeded:
            result.successfulSourceIds.contains(sourceId) ||
            (kept?.succeeded ?? false),
        hasMore:
            slices.any((DiscoverySourceSlice slice) => slice.page.hasMore) ||
            (kept?.hasMore ?? false),
        entries: <DiscoveryEntry>[
          for (final DiscoverySourceSlice slice in slices)
            ...slice.page.entries,
          ...?kept?.entries,
        ],
        failures: failures,
      );
    }
    _derive();
  }

  void _derive() {
    final List<(String, int)> keys = _pages.keys.toList();
    final Map<String, int> order = <String, int>{
      for (final (String id, int _) in keys) id: _sourceOrder(id),
    };
    mergeSort<(String, int)>(
      keys,
      compare: ((String, int) a, (String, int) b) {
        final int byPage = a.$2.compareTo(b.$2);
        return byPage != 0 ? byPage : order[a.$1]!.compareTo(order[b.$1]!);
      },
    );
    // 几个域一起翻页时，已经到底的那个域会把最后一页再给一遍。
    final Set<String> known = <String>{};
    _entries = List<DiscoveryEntry>.unmodifiable(<DiscoveryEntry>[
      for (final (String, int) key in keys)
        for (final DiscoveryEntry e in _pages[key]!.entries)
          if (known.add(_entryKey(e))) e,
    ]);
    _failures = List<ExternalProviderFailure>.unmodifiable(
      <ExternalProviderFailure>[
        for (final (String, int) key in keys) ..._pages[key]!.failures,
      ],
    );
  }

  static String _entryKey(DiscoveryEntry e) => switch (e) {
    DiscoveryFolder() => '${e.sourceId}\u0000dir\u0000${e.path}',
    DiscoveryResourceItem() => '${e.sourceId}\u0000${e.id}\u0000${e.kind.name}',
  };
}
