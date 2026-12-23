/// 互联聚合端点（`/api/library/aggregate`）的两样可选约定与 client 侧的账。
///
/// - **回执**：client 在 PUT 上带 [kAggregateReceiptRequestHeader]，host 在应答体里回
///   [AggregatePushReceipt]——这次推来的哪些行 host 不收（host 删过这本书的统计、没开
///   「同步浏览历史」、墓碑的 Profile 在 host 上对不上……）。不带这个头的 client（旧端）
///   照旧拿空的 200；不认识这个头的 host（旧端）照旧回空的 200。
/// - **收取条件**：host 在 GET 的 [kAggregateAcceptanceHeader] 与回执里给出同一个不透明的
///   标记，它覆盖「决定 host 收不收」的全部设置与数据（
///   `AggregateSyncService.acceptanceToken`）。client 记住的「不收」只在标记没变时有效：
///   host 打开了浏览历史同步、清掉了统计墓碑、建了同名 Profile，标记就变，这些行重新推。
///
/// - **推完之后的正文**：PUT 再带上手上那份 host 正文的 ETag（`body_delta.dart` 的
///   [kBodyDeltaHeader]），回执就附上 [AggregatePushReceipt.copy]，client 当场把副本改到
///   推完之后的样子，下一轮直接 304——自己刚推的行不再下载一遍。
///
/// 全是可选新增：缺了就回到「没有这回事」的旧行为。
library;

import 'dart:convert';

import 'package:fushi_engine/sync/body_delta.dart';
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/sync_channel_scope.dart';

/// GET 应答与回执里的收取条件标记（不透明，只比较相等）。
const String kAggregateAcceptanceHeader = 'X-Fushi-Aggregate-Acceptance';

/// PUT 请求头：值为 `1` 表示要回执。
const String kAggregateReceiptRequestHeader = 'X-Fushi-Aggregate-Receipt';

/// host 对一次聚合 PUT 的回执。
final class AggregatePushReceipt {
  const AggregatePushReceipt({
    required this.acceptance,
    this.refusedFamilies = const <String>{},
    this.refusedRows = const <String, List<int>>{},
    this.copy,
  });

  /// host 落库**之后**的收取条件标记。
  final String acceptance;

  /// 整族不收的家族（快照的顶层键名），例如 host 没开浏览历史同步时的 `webHistory`。
  final Set<String> refusedFamilies;

  /// 不收的单行：家族 → 该行在请求体那个数组里的下标。用下标而不是行内容，两端版本
  /// 不同（行里多了对方不认识的字段）时也指得准。
  final Map<String, List<int>> refusedRows;

  /// 从 client 手上那份 host 正文改到落库之后的正文，与后者的 ETag。client 没报手上有
  /// 哪一份、host 不认得那一份、或别处同时改了很多（见 [kReceiptCopyMaxInsert]）时没有。
  final AggregateCopyUpdate? copy;

  AggregatePushReceipt withCopy(AggregateCopyUpdate? copy) =>
      AggregatePushReceipt(
        acceptance: acceptance,
        refusedFamilies: refusedFamilies,
        refusedRows: refusedRows,
        copy: copy,
      );

  Map<String, Object?> toJson() => <String, Object?>{
    'acceptance': acceptance,
    'refusedFamilies': refusedFamilies.toList(),
    'refusedRows': refusedRows,
    if (copy case final AggregateCopyUpdate c)
      'copy': <String, Object?>{'etag': c.etag, 'delta': c.delta.toJson()},
  };

  /// 形状不对返回 null（按「host 没给回执」处理，只是下一轮多推一次）。
  @remoteJsonParser
  static AggregatePushReceipt? fromJson(Object? json) {
    if (json is! Map) return null;
    final Object? acceptance = json['acceptance'];
    if (acceptance is! String || acceptance.isEmpty) return null;
    return AggregatePushReceipt(
      acceptance: acceptance,
      refusedFamilies: <String>{
        if (json['refusedFamilies'] case final List<Object?> families)
          for (final Object? f in families)
            if (f is String) f,
      },
      refusedRows: <String, List<int>>{
        if (json['refusedRows'] case final Map<Object?, Object?> rows)
          for (final MapEntry<Object?, Object?> e in rows.entries)
            if ((e.key, e.value) case (
              final String family,
              final List<Object?> indexes,
            ))
              family: <int>[
                for (final Object? i in indexes)
                  if (i is int) i,
              ],
      },
      copy: switch (json['copy']) {
        {'etag': final String etag, 'delta': final Object delta} =>
          switch (BodyDelta.fromJson(delta)) {
            final BodyDelta parsed => (etag: etag, delta: parsed),
            null => null,
          },
        _ => null,
      },
    );
  }
}

/// [AggregatePushReceipt.copy]。
typedef AggregateCopyUpdate = ({String etag, BodyDelta delta});

/// 回执附带的正文增量最多插入这么多字节（不算指代请求体的部分）：回执在 client 的主
/// isolate 上解析，再多就留给下一轮 GET 的增量去带，那条路在后台解析。
const int kReceiptCopyMaxInsert = 64 * 1024;

/// [AggregateHostLedger] 的偏好键族前缀：设备本地、纯缓存、不抬 `prefs_version`。
const String kAggregateHostLedgerPrefPrefix = 'sync_aggregate_host_ledger__';

/// 通道 [scope] 的 [AggregateHostLedger]（[AggregateHostLedger.encode]）存在哪个偏好键。
String aggregateHostLedgerPrefKey(SyncChannelScope scope) =>
    '$kAggregateHostLedgerPrefPrefix${scope.id}';

/// client 对**一条互联通道**记的账（设备本地偏好，纯缓存：丢了最多多传一次）。
///
/// 全部字段都以内容为准（ETag、收取条件标记、行摘要），换一台 host 时自然对不上、自动
/// 作废，不需要按 host 分槽。
final class AggregateHostLedger {
  const AggregateHostLedger({
    this.etag,
    this.acceptance,
    this.refusedFamilies = const <String>{},
    this.refusedRows = const <String>{},
    this.settled,
  });

  /// 本地存着的那份 host 快照副本的 ETag；null = 没有副本。
  final String? etag;

  /// 记下 [refusedFamilies] / [refusedRows] 时 host 的收取条件标记。
  final String? acceptance;

  /// host 整族不收的家族。
  final Set<String> refusedFamilies;

  /// host 不收的行（行摘要，`AggregateSyncService.rowDigest`）。
  final Set<String> refusedRows;

  /// 上一次「折完什么都没写下、也什么都不用推」时两端内容的摘要；host 回 304 且本机
  /// 摘要仍等于它，这一轮就没有任何事可做。
  final String? settled;

  /// 此刻 host 的标记是 [current] 时仍然有效的「不收」记录。
  ({Set<String> families, Set<String> rows}) refusalsUnder(String? current) =>
      current != null && current == acceptance
      ? (families: refusedFamilies, rows: refusedRows)
      : (families: const <String>{}, rows: const <String>{});

  /// 存成偏好的字符串；空账是空串。
  String encode() => etag == null && acceptance == null && settled == null
      ? ''
      : jsonEncode(<String, Object?>{
          'etag': ?etag,
          'acceptance': ?acceptance,
          if (refusedFamilies.isNotEmpty)
            'families': refusedFamilies.toList()..sort(),
          if (refusedRows.isNotEmpty) 'rows': refusedRows.toList()..sort(),
          'settled': ?settled,
        });

  /// [encode] 的逆；空串或读坏了 = 空账。
  static AggregateHostLedger decode(String raw) {
    if (raw.isEmpty) return const AggregateHostLedger();
    final Map<String, Object?> json;
    try {
      if (jsonDecode(raw) case final Map<String, Object?> decoded) {
        json = decoded;
      } else {
        return const AggregateHostLedger();
      }
    } on FormatException {
      return const AggregateHostLedger();
    }
    String? text(String key) => switch (json[key]) {
      final String s when s.isNotEmpty => s,
      _ => null,
    };
    Set<String> texts(String key) => <String>{
      if (json[key] case final List<Object?> list)
        for (final Object? v in list)
          if (v is String) v,
    };
    return AggregateHostLedger(
      etag: text('etag'),
      acceptance: text('acceptance'),
      refusedFamilies: texts('families'),
      refusedRows: texts('rows'),
      settled: text('settled'),
    );
  }
}
