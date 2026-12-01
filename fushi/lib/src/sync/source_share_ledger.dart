/// 来源共享账本（设备本地，[SourceShareLedger]）：按 host 键（`HostIdentity.key`）分账，
/// 记「这条是从哪台 host 收来的、收下时是什么摘要」。从 `interconnect_source_share_sync.dart`
/// 拆出成叶子：配对列表的键归并（`host_keyed_state.dart`）要经它的编解码搬键，而合并
/// 逻辑那边 import `sync_repository.dart`。
library;

import 'dart:convert';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/interconnect_source_share.dart'
    show kSourceShareLedgerPrefKey;

/// 账本里的一条：收下时的摘要；[declined] = 用户在本机删了，不再接收。
final class SourceShareLedgerEntry {
  const SourceShareLedgerEntry(this.digest, {this.declined = false});

  final String digest;
  final bool declined;

  Map<String, Object?> toJson() => <String, Object?>{
    'd': digest,
    if (declined) 'x': true,
  };

  static SourceShareLedgerEntry? tryFromJson(Object? json) {
    if (json is! Map) return null;
    final Object? d = json['d'];
    if (d is! String) return null;
    return SourceShareLedgerEntry(d, declined: json['x'] == true);
  }

  @override
  bool operator ==(Object other) =>
      other is SourceShareLedgerEntry &&
      other.digest == digest &&
      other.declined == declined;

  @override
  int get hashCode => Object.hash(digest, declined);
}

/// 设备本地账本：hostId → (`kind/id` → 条目)。
final class SourceShareLedger {
  SourceShareLedger(this.hosts);

  /// 偏好键（设备本地：在 `SyncRepository.deviceLocalPrefKeys`，不随备份 / 设置同步出境）。
  static const String prefKey = kSourceShareLedgerPrefKey;

  final Map<String, Map<String, SourceShareLedgerEntry>> hosts;

  static Future<SourceShareLedger> load(FushiDatabase db) async {
    final String raw = await db.getPrefTyped<String>(prefKey, '');
    final Map<String, Map<String, SourceShareLedgerEntry>> hosts =
        <String, Map<String, SourceShareLedgerEntry>>{};
    if (raw.isNotEmpty) {
      try {
        final Object? decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final MapEntry<Object?, Object?> host in decoded.entries) {
            final Object? entries = host.value;
            if (host.key is! String || entries is! Map) continue;
            hosts[host.key! as String] = <String, SourceShareLedgerEntry>{
              for (final MapEntry<Object?, Object?> e in entries.entries)
                if (e.key is String)
                  if (SourceShareLedgerEntry.tryFromJson(e.value)
                      case final SourceShareLedgerEntry entry)
                    e.key! as String: entry,
            };
          }
        }
      } on FormatException {
        // 坏账本当空：最坏是把本机已有的同一份配置重新认领一次，不丢数据。
      }
    }
    return SourceShareLedger(hosts);
  }

  Future<void> save(FushiDatabase db) => db.setPrefTyped<String>(
    prefKey,
    jsonEncode(<String, Object?>{
      for (final MapEntry<String, Map<String, SourceShareLedgerEntry>> h
          in hosts.entries)
        if (h.value.isNotEmpty)
          h.key: <String, Object?>{
            for (final MapEntry<String, SourceShareLedgerEntry> e
                in h.value.entries)
              e.key: e.value.toJson(),
          },
    }),
  );
}
