/// 通知「看过 / 清掉了」的账本（反馈 Zb7o3jYFLb）：跨设备标识（`notice_sync_identity.dart`）
/// → 时刻。清单类同步（`sync/notice_state_sync.dart`）交换的就是它。
///
/// 为什么不直接同步 `update_feed_entries` 的行：清除是删行，删了就没有可以带戳的东西；而且
/// 对端可能**还没发现**这条（它的下一轮检查才投递），状态要先记着，等条目出现时再用上。
///
/// 每个标识两只只增不减的戳（看过、清掉），合并就是各取较新的——与顺序无关、重放幂等。
/// 本机做的与对端送来的分两个维度存。投递时的裁决（[NoticeStateLedger.verdictFor]）：
/// - 清掉的不分在哪台设备上清的，同一条都不再投递；更新的版本 / 新的一集是另一个标识，照常
///   提醒（拍板 `design-notice-clear-local-repeat`）；
/// - 看过的只认对端那只：本机看过的那条还在表里，插入本来就幂等。
///
/// 只属于本机的通知（`noticeLedgerKeys` 给的本机键）也在这里记「清掉了」，但不进同步清单，
/// 条数上限与同步的那批分开算。
///
/// 落在 `sync_baselines`（键 × 维度 → 整数）：设备本地、不进备份，与它所描述的
/// `update_feed_entries` 同去向。
library;

import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/updates/notice_sync_identity.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';

/// 账本的四个维度。
const String kNoticeSeenHereDimension = 'notice.seen.here';
const String kNoticeSeenPeerDimension = 'notice.seen.peer';
const String kNoticeClearedHereDimension = 'notice.cleared.here';
const String kNoticeClearedPeerDimension = 'notice.cleared.peer';

const List<String> _kDimensions = <String>[
  kNoticeSeenHereDimension,
  kNoticeSeenPeerDimension,
  kNoticeClearedHereDimension,
  kNoticeClearedPeerDimension,
];

/// 账本里一条状态保留多久。比已读条目的保留期（`kUpdateFeedSeenRetention`）长得多：离线几周
/// 的设备重新连上时还要用得上。
const Duration kNoticeStateRetention = Duration(days: 90);

/// 账本最多记多少个标识；超出时丢最旧的。各设备按同一个全序（最近一次改动的时刻，再按标识）
/// 取前 N 个，合并后剩下的是同一批。
const int kNoticeStateMaxKeys = 2000;

/// 一个标识的四只戳（毫秒；0 = 没有）。
final class NoticeStamps {
  const NoticeStamps({
    this.seenHere = 0,
    this.seenPeer = 0,
    this.clearedHere = 0,
    this.clearedPeer = 0,
  });

  final int seenHere;
  final int seenPeer;
  final int clearedHere;
  final int clearedPeer;

  /// 看过的时刻（本机或对端，取较新）。
  int get seen => _newer(seenHere, seenPeer);

  /// 清掉的时刻（同上）。
  int get cleared => _newer(clearedHere, clearedPeer);

  int get latest => _newer(seen, cleared);

  NoticeStamps _with(String dimension, int value) => NoticeStamps(
    seenHere: dimension == kNoticeSeenHereDimension ? value : seenHere,
    seenPeer: dimension == kNoticeSeenPeerDimension ? value : seenPeer,
    clearedHere: dimension == kNoticeClearedHereDimension ? value : clearedHere,
    clearedPeer: dimension == kNoticeClearedPeerDimension ? value : clearedPeer,
  );

  static int _newer(int a, int b) => a > b ? a : b;
}

/// 投递一条通知时账本的裁决。
sealed class NoticeVerdict {
  const NoticeVerdict();
}

/// 照常投递（未读、该提醒就提醒）。
final class NoticeFresh extends NoticeVerdict {
  const NoticeFresh();
}

/// 别的设备上已经看过：按已读落库，不提醒。
final class NoticeSeenElsewhere extends NoticeVerdict {
  const NoticeSeenElsewhere(this.seenAt);

  final int seenAt;
}

/// 已经清掉（本机或配对设备上）：不再投递。
final class NoticeCleared extends NoticeVerdict {
  const NoticeCleared();
}

/// 账本。方法都不自己开事务：调用方要把记账与改条目放进同一个事务。
final class NoticeStateLedger {
  NoticeStateLedger._(this._db, this._stamps, this._nowMs);

  /// 读出整本账，过期的不算数。
  static Future<NoticeStateLedger> load(
    FushiDatabase db, {
    required int nowMs,
  }) async {
    final Map<String, NoticeStamps> stamps = <String, NoticeStamps>{};
    for (final String dimension in _kDimensions) {
      final Map<String, int> rows = await db.getSyncBaselinesForDimension(
        dimension,
      );
      for (final MapEntry<String, int> e in rows.entries) {
        stamps[e.key] = (stamps[e.key] ?? const NoticeStamps())._with(
          dimension,
          trustedStoredSyncStamp(e.value, nowMs: nowMs),
        );
      }
    }
    return NoticeStateLedger._(db, stamps, nowMs);
  }

  final FushiDatabase _db;
  final Map<String, NoticeStamps> _stamps;
  final int _nowMs;

  /// 还算数的全部状态（没过期的）。
  Map<String, NoticeStamps> get live => <String, NoticeStamps>{
    for (final MapEntry<String, NoticeStamps> e in _stamps.entries)
      if (!isExpired(e.value.latest, nowMs: _nowMs)) e.key: e.value,
  };

  NoticeStamps operator [](String key) => _stamps[key] ?? const NoticeStamps();

  static bool isExpired(int stamp, {required int nowMs}) =>
      stamp < nowMs - kNoticeStateRetention.inMilliseconds;

  /// 本机看过 [rows]。
  Future<void> recordSeenHere(Iterable<UpdateFeedEntryRow> rows) => _recordHere(
    <String>{
      for (final UpdateFeedEntryRow r in rows) ...noticeSyncKeysOfRow(r),
    },
    kNoticeSeenHereDimension,
    (NoticeStamps s) => s.seen,
  );

  /// 本机清掉了 [rows]。
  Future<void> recordClearedHere(Iterable<UpdateFeedEntryRow> rows) =>
      _recordClearedKeys(<String>{
        for (final UpdateFeedEntryRow r in rows) ...noticeLedgerKeysOfRow(r),
      });

  /// 一条清掉过的通知又被检查出来（那件事仍然成立）：戳过了保留期一半就续上，不然
  /// 到期那天它会自己冒回来。
  Future<void> keepCleared({
    required UpdateFeedKind kind,
    required String targetKey,
    String? detailJson,
  }) => _recordClearedKeys(<String>{
    for (final String key in noticeLedgerKeys(
      kind: kind,
      targetKey: targetKey,
      detailJson: detailJson,
    ))
      if (this[key].cleared case final int at
          when at > 0 &&
              at < _nowMs - kNoticeStateRetention.inMilliseconds ~/ 2)
        key,
  });

  Future<void> _recordClearedKeys(Iterable<String> keys) => _recordHere(
    keys,
    kNoticeClearedHereDimension,
    (NoticeStamps s) => s.cleared,
  );

  Future<void> _recordHere(
    Iterable<String> keys,
    String dimension,
    int Function(NoticeStamps) current,
  ) async {
    final Map<String, int> writes = <String, int>{
      for (final String key in keys)
        key: localSyncStampAfter(current(this[key]), nowMs: _nowMs),
    };
    await _put(dimension, writes);
  }

  /// 把对端的一只戳并进来：严格较新才收（毒戳纪律在 [syncStampToLand] 里），过期的不收。
  /// 返回收下的标识 → 落地戳。
  Future<Map<String, int>> landPeerSeen(Map<String, int> peer) =>
      _landPeer(peer, kNoticeSeenPeerDimension, (NoticeStamps s) => s.seen);

  Future<Map<String, int>> landPeerCleared(Map<String, int> peer) => _landPeer(
    peer,
    kNoticeClearedPeerDimension,
    (NoticeStamps s) => s.cleared,
  );

  Future<Map<String, int>> _landPeer(
    Map<String, int> peer,
    String dimension,
    int Function(NoticeStamps) current,
  ) async {
    final Map<String, int> landed = <String, int>{};
    for (final MapEntry<String, int> e in peer.entries) {
      if (isExpired(e.value, nowMs: _nowMs)) continue;
      final int? stamp = syncStampToLand(
        e.value,
        current(this[e.key]),
        nowMs: _nowMs,
      );
      if (stamp != null) landed[e.key] = stamp;
    }
    await _put(dimension, landed);
    return landed;
  }

  Future<void> _put(String dimension, Map<String, int> writes) async {
    if (writes.isEmpty) return;
    for (final MapEntry<String, int> e in writes.entries) {
      _stamps[e.key] = this[e.key]._with(dimension, e.value);
    }
    await _db.setSyncBaselines(dimension, writes);
    await _trim();
  }

  /// 过期的、超出 [kNoticeStateMaxKeys] 的删掉。只属于本机的键另算一份上限：混在一起会让
  /// 各设备留下的同步键不再是同一批。
  Future<void> _trim() async {
    final List<MapEntry<String, NoticeStamps>> ordered =
        _stamps.entries.toList()..sort((
          MapEntry<String, NoticeStamps> a,
          MapEntry<String, NoticeStamps> b,
        ) {
          final int byTime = b.value.latest.compareTo(a.value.latest);
          return byTime != 0 ? byTime : a.key.compareTo(b.key);
        });
    int shared = 0;
    int local = 0;
    final List<String> dropped = <String>[
      for (final MapEntry<String, NoticeStamps> e in ordered)
        if ((isNoticeSyncKey(e.key) ? shared++ : local++) >=
                kNoticeStateMaxKeys ||
            isExpired(e.value.latest, nowMs: _nowMs))
          e.key,
    ];
    if (dropped.isEmpty) return;
    dropped.forEach(_stamps.remove);
    for (final String dimension in _kDimensions) {
      await _db.deleteSyncBaselines(dimension, dropped);
    }
  }

  /// 正要投递的一条通知该怎么落（[kind] / [targetKey] / [detailJson] 同
  /// [noticeLedgerKeys]）。清掉的不分本机对端；看过的只有**对端**的起作用，且本机后来自己
  /// 又动过的以本机为准。
  NoticeVerdict verdictFor({
    required UpdateFeedKind kind,
    required String targetKey,
    String? detailJson,
  }) {
    int seenAt = 0;
    for (final String key in noticeLedgerKeys(
      kind: kind,
      targetKey: targetKey,
      detailJson: detailJson,
    )) {
      final NoticeStamps s = this[key];
      if (isExpired(s.latest, nowMs: _nowMs)) continue;
      if (s.cleared > 0) return const NoticeCleared();
      if (s.seenPeer > s.seenHere && s.seenPeer > seenAt) {
        seenAt = s.seenPeer;
      }
    }
    return seenAt > 0 ? NoticeSeenElsewhere(seenAt) : const NoticeFresh();
  }
}
