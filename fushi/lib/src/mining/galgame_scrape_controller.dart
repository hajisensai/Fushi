/// 刮削编排的 UI 侧入口：把「用户输入一串文字」变成「一批候选」再变成「一份 draft」。
///
/// 契约 §2.5 的交互规则全在这里：
/// - 输入即 ID（某源 `validateId` 命中）→ 跳过搜索直接 `fetchById`；
/// - 多结果 → 交给调用方弹候选列表（本类只负责把多源候选拼成一条列表）；
/// - mixed 下部分源失败 → 该源降级为空，**全部源失败**才抛。
///
library;

import 'package:fushi/src/mining/metadata/galgame_metadata_adapter.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_draft.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_service.dart';
import 'package:fushi_core/fushi_core.dart' show GalgameSourceRow;
import 'package:fushi_engine/mining/metadata/galgame_metadata_source.dart';

/// 一次搜索的结果：候选列表 + 各源失败原因（部分失败时用于给用户可读提示）。
class GalgameScrapeSearchResult {
  const GalgameScrapeSearchResult({
    required this.candidates,
    this.failures = const <GalgameMetadataSource, String>{},
  });

  /// 全部源的候选合并列表（按源枚举顺序，源内保序）。
  final List<SourceCandidate> candidates;

  /// 失败的源 → 可读原因。全源失败时 [candidates] 为空且这里非空。
  final Map<GalgameMetadataSource, String> failures;

  bool get isEmpty => candidates.isEmpty;
}

class GalgameScrapeController {
  GalgameScrapeController({List<GalgameMetadataAdapter>? adapters})
    : _adapters = adapters ?? GalgameMetadataService.defaultAdapters();

  /// 进程级单例（页面用）。测试注入假 adapter 时直接替换。
  static GalgameScrapeController instance = GalgameScrapeController();

  final List<GalgameMetadataAdapter> _adapters;

  List<GalgameMetadataAdapter> get adapters =>
      List<GalgameMetadataAdapter>.unmodifiable(_adapters);

  GalgameMetadataAdapter? adapterFor(GalgameMetadataSource source) {
    for (final GalgameMetadataAdapter adapter in _adapters) {
      if (adapter.source == source) return adapter;
    }
    return null;
  }

  /// 该源某 ID 的网页外链；无对应 adapter 返回 null。
  String? externalUrl(GalgameMetadataSource source, String externalId) =>
      adapterFor(source)?.externalUrl(externalId);

  /// 一条已绑定资料的条目页：源能从 ID 推出地址就用它，推不出的（IGDB）用资料里存下的
  /// 地址；都没有返回 null。
  String? pageUrlOf(GalgameSourceRow row) {
    final GalgameMetadataSource? source = GalgameMetadataSource.fromKey(
      row.source,
    );
    final String? id = row.externalId?.trim();
    if (source == null || id == null || id.isEmpty) return null;
    return externalUrl(source, id) ??
        GalgameMetadataDraft.decode(row.dataJson).pageUrl;
  }

  /// 按用户输入搜索候选。
  ///
  /// [sources] 限定参与的源（默认全部已启用的；要凭据又没配置的源不参与，名字不会发给它）。
  /// 点名了没配置的源时照样带上它，由它报「没配置」，不当成「搜不到」。
  ///
  /// 输入被某源识别为 ID 时**只**查那个源并直接取详情（省一次搜索往返，也避免把 ID 当
  /// 关键词搜出一堆无关条目）。
  Future<GalgameScrapeSearchResult> search(
    String query, {
    Set<GalgameMetadataSource>? sources,
    int limit = 10,
  }) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const GalgameScrapeSearchResult(candidates: <SourceCandidate>[]);
    }
    final List<GalgameMetadataAdapter> used = <GalgameMetadataAdapter>[
      for (final GalgameMetadataAdapter a in _adapters)
        if (sources?.contains(a.source) ??
            (a is! CredentialedGalgameMetadataAdapter || a.isEnabled))
          a,
    ];

    // 输入即 ID：直接取详情包成单条候选。
    for (final GalgameMetadataAdapter adapter in used) {
      if (!adapter.validateId(trimmed)) continue;
      final GalgameMetadataDraft? draft = await adapter.fetchById(trimmed);
      if (draft == null) {
        return const GalgameScrapeSearchResult(candidates: <SourceCandidate>[]);
      }
      return GalgameScrapeSearchResult(
        candidates: <SourceCandidate>[
          SourceCandidate(
            source: adapter.source,
            externalId: draft.externalId ?? trimmed,
            name: draft.name,
            nameCn: draft.nameCn,
            coverUrl: draft.coverUrl,
            releaseDate: draft.releaseDate,
            summary: summaryExcerpt(draft.summary),
          ),
        ],
      );
    }

    final List<SourceCandidate> candidates = <SourceCandidate>[];
    final Map<GalgameMetadataSource, String> failures =
        <GalgameMetadataSource, String>{};
    for (final GalgameMetadataAdapter adapter in used) {
      try {
        candidates.addAll(await adapter.searchByName(trimmed, limit: limit));
      } on GalgameMetadataException catch (e) {
        // 单源失败降级为空（§2.5），不整体失败；统一补齐源名与 HTTP 状态码，
        // 避免某个 adapter 漏写时弹窗只剩无主报错。
        failures[adapter.source] = formatGalgameSourceFailure(
          adapter.source,
          e.message,
          statusCode: e.statusCode,
        );
      } catch (e) {
        failures[adapter.source] = formatGalgameSourceFailure(
          adapter.source,
          e.toString(),
        );
      }
    }
    if (candidates.isEmpty &&
        failures.length == used.length &&
        used.isNotEmpty) {
      // 全部源都失败：这不是「搜不到」，必须让 UI 报错而不是显示空列表。
      throw GalgameMetadataException(failures.values.join('; '));
    }
    return GalgameScrapeSearchResult(
      candidates: candidates,
      failures: failures,
    );
  }

  /// 取某源某 ID 的完整 draft（候选选中后补全）。未找到返回 null。
  Future<GalgameMetadataDraft?> fetchById(
    GalgameMetadataSource source,
    String externalId,
  ) async {
    final GalgameMetadataAdapter? adapter = adapterFor(source);
    if (adapter == null) {
      return null;
    }
    return adapter.fetchById(externalId);
  }
}

/// 规范单源失败文案：必定包含资料源名（[GalgameMetadataSource.label]）与非空 HTTP
/// 状态码，不重复拼接。
String formatGalgameSourceFailure(
  GalgameMetadataSource source,
  String rawMessage, {
  int? statusCode,
}) {
  String reason = rawMessage.trim();
  if (statusCode != null && !reason.contains('HTTP $statusCode')) {
    reason = reason.isEmpty ? 'HTTP $statusCode' : '$reason (HTTP $statusCode)';
  }
  if (reason.isEmpty) {
    return '${source.label}: request failed';
  }
  if (!reason.toLowerCase().contains(source.label.toLowerCase())) {
    reason = '${source.label}: $reason';
  }
  return reason;
}
