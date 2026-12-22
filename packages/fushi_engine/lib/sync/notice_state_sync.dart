import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart';
import 'package:fushi_engine/updates/notice_state_ledger.dart';
import 'package:fushi_engine/updates/notice_sync_identity.dart';

/// 更新中心里每条通知「看过 / 清掉了」的跨设备同步（反馈 Zb7o3jYFLb）。
///
/// 载体是清单类种类（`NoticeStatesManifestKind`，登记表 `SyncKindId.noticeStates`）：
/// - 互联：`GET / POST /api/library/notice-states`。老 host 没有这条路由（404）→ 同步报告记
///   一条「对端版本过旧」，这一项跳过，其余照常；老 client 从不访问它。
/// - 文件箱：各设备写自己的 `notice-states-<deviceId>.json`，读时逐份并入。
///
/// 清单只有「标识摘要 → 两只戳」，不带通知内容；哪些通知参与、标识怎么来见
/// `notice_sync_identity.dart`，合并与留存规则见 `notice_state_ledger.dart`。只动更新中心的
/// 条目，不碰观看 / 阅读进度。
class NoticeStateManifest implements CanonicalJsonManifest {
  const NoticeStateManifest({
    this.version = currentVersion,
    this.states = const <NoticeStateEntry>[],
  });

  static const int currentVersion = 1;
  static const String _label = 'notice state manifest';

  final int version;

  /// 按 [NoticeStateEntry.key] 排序、键唯一。
  final List<NoticeStateEntry> states;

  /// 结构非法 / 版本过新抛 [FormatException]（调用方把这份当损坏跳过）。没有正戳的条目没有
  /// 意义，丢弃；同一个键出现多次时两只戳各取较新的。
  @remoteJsonParser
  factory NoticeStateManifest.fromJson(Object? json) {
    final Map<String, dynamic> map = requireManifestObject(json, _label);
    return NoticeStateManifest(
      version: requireManifestVersion(
        map,
        currentVersion: currentVersion,
        label: _label,
      ),
      states: _normalized(<NoticeStateEntry>[
        for (final Object? e in requireManifestList(map, 'states', _label))
          NoticeStateEntry.fromJson(e),
      ]),
    );
  }

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'version': version,
    'states': <Map<String, dynamic>>[
      for (final NoticeStateEntry e in states) e.toJson(),
    ],
  };

  @override
  Map<String, dynamic> contentJson() => toJson();

  @override
  String canonicalJson() => canonicalManifestJson(this);

  static List<NoticeStateEntry> _normalized(
    Iterable<NoticeStateEntry> raw, {
    int? nowMs,
  }) {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    int? positive(int? stamp) => stamp != null && stamp > 0 ? stamp : null;
    final Map<String, NoticeStateEntry> byKey = <String, NoticeStateEntry>{};
    for (final NoticeStateEntry e in raw) {
      final NoticeStateEntry? held = byKey[e.key];
      final NoticeStateEntry merged = NoticeStateEntry(
        key: e.key,
        seenAtMs: newerSyncStamp(
          held?.seenAtMs,
          positive(e.seenAtMs),
          nowMs: now,
        ),
        clearedAtMs: newerSyncStamp(
          held?.clearedAtMs,
          positive(e.clearedAtMs),
          nowMs: now,
        ),
      );
      if (merged.seenAtMs == null && merged.clearedAtMs == null) continue;
      byKey[e.key] = merged;
    }
    return List<NoticeStateEntry>.unmodifiable(<NoticeStateEntry>[
      for (final String k in byKey.keys.toList()..sort()) byKey[k]!,
    ]);
  }
}

/// 一条通知的状态：标识 [key] + 看过 / 清掉的时刻（null = 没有过）。
class NoticeStateEntry {
  const NoticeStateEntry({required this.key, this.seenAtMs, this.clearedAtMs});

  final String key;
  final int? seenAtMs;
  final int? clearedAtMs;

  @remoteJsonParser
  factory NoticeStateEntry.fromJson(Object? json) {
    if (json is! Map) {
      throw const FormatException('notice state: not a JSON object');
    }
    final Object? key = json['key'];
    if (key is! String || !isNoticeSyncKey(key)) {
      throw const FormatException('notice state: bad key');
    }
    int? intOf(String field) => switch (json[field]) {
      final int v => v,
      final num v when v == v.truncate() => v.toInt(),
      null => null,
      _ => throw FormatException('notice state: bad "$field"'),
    };
    return NoticeStateEntry(
      key: key,
      seenAtMs: intOf('seenAt'),
      clearedAtMs: intOf('clearedAt'),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'key': key,
    'seenAt': ?seenAtMs,
    'clearedAt': ?clearedAtMs,
  };

  @override
  bool operator ==(Object other) =>
      other is NoticeStateEntry &&
      other.key == key &&
      other.seenAtMs == seenAtMs &&
      other.clearedAtMs == clearedAtMs;

  @override
  int get hashCode => Object.hash(key, seenAtMs, clearedAtMs);

  @override
  String toString() =>
      'NoticeStateEntry($key, seen=$seenAtMs, cleared=$clearedAtMs)';
}

/// 本机账本里还算数的全部状态。host 的 GET、client 的推送、文件箱本端文件用同一份。
Future<NoticeStateManifest> loadLocalNoticeStateManifest(
  FushiDatabase db, {
  int? nowMs,
}) async {
  final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final NoticeStateLedger ledger = await NoticeStateLedger.load(db, nowMs: now);
  int? stampOf(int stamp) => stamp > 0 ? stamp : null;
  return NoticeStateManifest(
    states: NoticeStateManifest._normalized(<NoticeStateEntry>[
      for (final MapEntry<String, NoticeStamps> e in ledger.live.entries)
        if (isNoticeSyncKey(e.key))
          NoticeStateEntry(
            key: e.key,
            seenAtMs: stampOf(e.value.seen),
            clearedAtMs: stampOf(e.value.cleared),
          ),
    ], nowMs: now),
  );
}

/// 把 [remote] 并进本机账本，并把**这次收下的**状态投影到更新中心已有的条目上：清掉的删行、
/// 看过的标已读（时刻用对端那只）。返回收下的状态数。
///
/// 本机还没有的条目只记账，等它被投递时由 [NoticeStateLedger.verdictFor] 裁决。
Future<int> applyNoticeStateManifest(
  FushiDatabase db,
  NoticeStateManifest remote, {
  int? nowMs,
}) async {
  if (remote.states.isEmpty) return 0;
  final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  return db.transaction(() async {
    final NoticeStateLedger ledger = await NoticeStateLedger.load(
      db,
      nowMs: now,
    );
    final Map<String, int> cleared = await ledger.landPeerCleared(<String, int>{
      for (final NoticeStateEntry e in remote.states) e.key: ?e.clearedAtMs,
    });
    final Map<String, int> seen = await ledger.landPeerSeen(<String, int>{
      for (final NoticeStateEntry e in remote.states) e.key: ?e.seenAtMs,
    });
    if (cleared.isEmpty && seen.isEmpty) return 0;

    final List<String> toDelete = <String>[];
    final Map<int, List<String>> toMark = <int, List<String>>{};
    for (final UpdateFeedEntryRow row in await db.updateFeedEntriesWhere()) {
      final List<String> keys = noticeSyncKeysOfRow(row);
      if (keys.any(cleared.containsKey)) {
        toDelete.add(row.entryId);
        continue;
      }
      if (row.seenAt != null) continue;
      // 旧版本里清掉之后又投递回来的那条，不被清掉之前的「看过」标成已读。
      final int? seenAt = keys
          .where((String k) => (seen[k] ?? 0) > ledger[k].cleared)
          .map((String k) => seen[k])
          .firstOrNull;
      if (seenAt != null) (toMark[seenAt] ??= <String>[]).add(row.entryId);
    }
    await db.deleteUpdateFeedEntries(toDelete);
    for (final MapEntry<int, List<String>> e in toMark.entries) {
      await db.markUpdateFeedEntriesSeen(e.value, seenAt: e.key);
    }
    return <String>{...cleared.keys, ...seen.keys}.length;
  });
}

/// [remote] 是否已包含 [local] 的全部状态（与落地同一口径，[syncStampCovers]）。true ⇒ 不必
/// 推。[local] 是并入 [remote] 之后的本机清单，两边按同一个上限与全序裁剪，推一次即收敛。
bool noticeStateManifestCovers(
  NoticeStateManifest remote,
  NoticeStateManifest local, {
  int? nowMs,
}) {
  final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final Map<String, NoticeStateEntry> held = <String, NoticeStateEntry>{
    for (final NoticeStateEntry e in remote.states) e.key: e,
  };
  return local.states.every(
    (NoticeStateEntry e) =>
        syncStampCovers(held[e.key]?.seenAtMs, e.seenAtMs, nowMs: now) &&
        syncStampCovers(held[e.key]?.clearedAtMs, e.clearedAtMs, nowMs: now),
  );
}
