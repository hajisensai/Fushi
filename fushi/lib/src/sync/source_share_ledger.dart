/// 来源共享账本（设备本地，[SourceShareLedger]）：按 host 键（`HostIdentity.key`）分账，
/// 记「这条是从哪台 host 收来的、收下时是什么摘要」。按 host 记账的状态：按 host 的读写
/// 只经 [HostKeyedScope]（[SourceShareLedger.entriesOf] / [SourceShareLedger.updateHost]），
/// 整本写回只给键归并（[SourceShareLedger.mergeKeys]）。从 `interconnect_source_share_sync.dart`
/// 拆出成叶子：配对列表的键归并（`host_keyed_state.dart`）要经它的编解码搬键，而合并
/// 逻辑那边 import `sync_repository.dart`。
library;

import 'dart:convert';

import 'package:fushi/src/sync/host_keyed_scope.dart';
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

  /// 这台 host（[scope] 规范化过的键）名下的条目（拷贝）。
  static Future<Map<String, SourceShareLedgerEntry>> entriesOf(
    HostKeyedScope scope,
  ) async => Map<String, SourceShareLedgerEntry>.of(
    (await load(scope.db)).hosts[scope.key] ??
        const <String, SourceShareLedgerEntry>{},
  );

  /// 只读改这台 host（[scope] 规范化过的键）那一项：[edit] 拿到的是事务内现读的条目，
  /// 原地改；别的 host 的条目照库里现值写回，不整份覆盖。
  static Future<void> updateHost(
    HostKeyedScope scope,
    void Function(Map<String, SourceShareLedgerEntry> entries) edit,
  ) async {
    final SourceShareLedger ledger = await load(scope.db);
    edit(
      ledger.hosts.putIfAbsent(
        scope.key,
        () => <String, SourceShareLedgerEntry>{},
      ),
    );
    await ledger._save(scope.db);
  }

  /// 键归并（`host_keyed_state.dart`，配对写口的库事务里）：[from] 各键名下的条目并进
  /// [into]，[into] 已有同一条目时摘要以它为准、拒收标记（[SourceShareLedgerEntry.declined]）
  /// 取并集。返回是否改了。
  static Future<bool> mergeKeys(
    FushiDatabase db, {
    required Set<String> from,
    required String into,
  }) async {
    final SourceShareLedger ledger = await load(db);
    bool changed = false;
    for (final String key in from) {
      final Map<String, SourceShareLedgerEntry>? legacy = ledger.hosts.remove(
        key,
      );
      if (legacy == null) continue;
      changed = true;
      final Map<String, SourceShareLedgerEntry> target = ledger.hosts
          .putIfAbsent(into, () => <String, SourceShareLedgerEntry>{});
      for (final MapEntry<String, SourceShareLedgerEntry> e in legacy.entries) {
        final SourceShareLedgerEntry? kept = target[e.key];
        if (kept == null) {
          target[e.key] = e.value;
        } else if (e.value.declined && !kept.declined) {
          // 同一条目两边都有：摘要以规范键为准，「本机删了、不再接收」取并集——任一边
          // 拒收过，归并后仍拒收，不把用户删掉的来源重新装回。
          target[e.key] = SourceShareLedgerEntry(kept.digest, declined: true);
        }
      }
    }
    if (changed) await ledger._save(db);
    return changed;
  }

  Future<void> _save(FushiDatabase db) => db.setPrefTyped<String>(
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
