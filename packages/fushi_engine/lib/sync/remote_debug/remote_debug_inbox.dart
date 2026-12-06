/// 远程调试收件箱（拍板台 Q-VhIhw-1v）：host 收下已配对 client 推来的日志。
///
/// 互联请求只能 client → host，client 这一侧没有端口可拉，所以 client 打开调试窗口后
/// 自己把新日志推给所连 host（`POST /api/debug/inbox`），host 在这里按设备分开存，
/// 在 host 本机（设置页 / 控制通道 / CLI）看。
///
/// 只在内存里、有界：每台设备最多 [RemoteDebugInbox.maxRecordsPerPeer] 条，最多
/// [RemoteDebugInbox.maxPeers] 台（挤掉最久没推的那台）。host 重启即清空。
///
/// 收件箱给每条记录重编自己的序号（[RemoteDebugLogRecord.withSeq]）：推送方重启后序号
/// 从头来，按推送方的序号存会和重启前的记录撞号——而崩溃前那几条恰恰最要紧。推送方的
/// 「中间丢了几条」（它自己的环挤掉的）累加进 [RemoteDebugPeerFeed.droppedAtSource]。
library;

import 'dart:collection';

import 'package:fushi_engine/sync/remote_debug/remote_debug_protocol.dart';

/// 一次推送（`POST /api/debug/inbox` 的请求体）。
final class RemoteDebugPushBatch {
  const RemoteDebugPushBatch({
    required this.epoch,
    required this.device,
    required this.status,
    required this.records,
    required this.dropped,
  });

  /// 推送方这次运行的标识（[RemoteDebugLogPage.epoch]）。
  final String epoch;

  /// 推送方自报的设备名（只用于显示）。
  final String device;

  /// 推送方的只读状态（含 `expiresAt`）。
  final Map<String, Object?> status;

  final List<RemoteDebugLogRecord> records;

  /// 推送方的环在这批之前挤掉、推不过来的条数。
  final int dropped;

  Map<String, Object?> toJson() => <String, Object?>{
    'epoch': epoch,
    'device': device,
    'status': status,
    'dropped': dropped,
    'records': <Object?>[
      for (final RemoteDebugLogRecord r in records) r.toJson(),
    ],
  };

  /// 坏形状回 null。坏记录逐条丢掉（对端数据不可信）。
  static RemoteDebugPushBatch? fromJson(Map<String, Object?> json) {
    final Object? epoch = json['epoch'];
    final Object? device = json['device'];
    final Object? records = json['records'];
    final Object? status = json['status'];
    final Object? dropped = json['dropped'];
    if (epoch is! String || epoch.isEmpty || records is! List) return null;
    if (records.length > kRemoteDebugPageMax) return null;
    return RemoteDebugPushBatch(
      epoch: epoch,
      device: device is String && device.trim().isNotEmpty
          ? _clip(device.trim(), 80)
          : '?',
      status: status is Map
          ? Map<String, Object?>.from(status)
          : const <String, Object?>{},
      dropped: dropped is int && dropped > 0 ? dropped : 0,
      records: <RemoteDebugLogRecord>[
        for (final Object? r in records) ?RemoteDebugLogRecord.fromJson(r),
      ],
    );
  }

  static String _clip(String s, int max) =>
      s.length <= max ? s : s.substring(0, max);
}

/// 一台推送设备在收件箱里的那份。
final class RemoteDebugPeerFeed {
  RemoteDebugPeerFeed._(this.id, this.epoch);

  /// 收件箱里的短 id（不是凭据哈希：凭据哈希不往外给）。
  final String id;

  /// 收件箱自己的 epoch：这份记录的游标都在它之下。
  final String epoch;

  String device = '?';
  Map<String, Object?> status = const <String, Object?>{};
  DateTime lastPushAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 推送方自己的环挤掉、没推过来的累计条数。
  int droppedAtSource = 0;

  /// 推送方上一次的 epoch 与已收到的最大序号（同一 epoch 里重发的批次去重）。
  String? _sourceEpoch;
  int _sourceSeq = 0;

  final ListQueue<RemoteDebugLogRecord> _ring = ListQueue<RemoteDebugLogRecord>();
  int _latestSeq = 0;

  /// 推送方窗口的到期时刻（它自报的状态里取）。
  DateTime? get expiresAt =>
      DateTime.tryParse('${status[kRemoteDebugExpiresAtKey] ?? ''}');

  int get recordCount => _ring.length;

  RemoteDebugLogPage read({
    required int after,
    String? clientEpoch,
    int? limit,
  }) => pageRemoteDebugLog(
    _ring,
    epoch: epoch,
    latestSeq: _latestSeq,
    after: after,
    clientEpoch: clientEpoch,
    limit: limit,
  );

  Map<String, Object?> summaryJson(DateTime now) => <String, Object?>{
    'id': id,
    'device': device,
    'lastPushAt': lastPushAt.toUtc().toIso8601String(),
    'open': expiresAt?.isAfter(now) ?? false,
    if (expiresAt case final DateTime at)
      kRemoteDebugExpiresAtKey: at.toUtc().toIso8601String(),
    'records': recordCount,
    'droppedAtSource': droppedAtSource,
    'status': status,
  };

  void _accept(RemoteDebugPushBatch batch, DateTime now, int cap) {
    device = batch.device;
    status = Map<String, Object?>.unmodifiable(batch.status);
    lastPushAt = now;
    if (batch.epoch != _sourceEpoch) {
      _sourceEpoch = batch.epoch;
      _sourceSeq = 0;
    }
    droppedAtSource += batch.dropped;
    final List<RemoteDebugLogRecord> fresh =
        batch.records
            .where((RemoteDebugLogRecord r) => r.seq > _sourceSeq)
            .toList()
          ..sort(
            (RemoteDebugLogRecord a, RemoteDebugLogRecord b) =>
                a.seq.compareTo(b.seq),
          );
    for (final RemoteDebugLogRecord r in fresh) {
      _sourceSeq = r.seq;
      _ring.addLast(r.withSeq(++_latestSeq));
      while (_ring.length > cap) {
        _ring.removeFirst();
      }
    }
  }
}

final class RemoteDebugInbox {
  RemoteDebugInbox({
    DateTime Function()? now,
    this.maxPeers = 8,
    this.maxRecordsPerPeer = 2000,
    String Function()? newId,
  }) : _now = now ?? DateTime.now,
       _newId = newId ?? newRemoteDebugEpoch;

  final DateTime Function() _now;
  final String Function() _newId;
  final int maxPeers;
  final int maxRecordsPerPeer;

  /// 键 = 推送方的配对身份（凭据哈希），只在这个 Map 里用，不往外给。
  final Map<String, RemoteDebugPeerFeed> _byIdentity =
      <String, RemoteDebugPeerFeed>{};

  /// 收下一批。[peerIdentity] 是端点表的门认出来的已配对设备身份。
  RemoteDebugPeerFeed accept(String peerIdentity, RemoteDebugPushBatch batch) {
    final RemoteDebugPeerFeed feed = _byIdentity.putIfAbsent(peerIdentity, () {
      final String id = _uniqueId();
      return RemoteDebugPeerFeed._(id, _newId());
    });
    feed._accept(batch, _now(), maxRecordsPerPeer);
    _evict();
    return feed;
  }

  /// 全部设备，最近推过的在前。
  List<RemoteDebugPeerFeed> get peers =>
      _byIdentity.values.toList()..sort(
        (RemoteDebugPeerFeed a, RemoteDebugPeerFeed b) =>
            b.lastPushAt.compareTo(a.lastPushAt),
      );

  RemoteDebugPeerFeed? byId(String id) {
    for (final RemoteDebugPeerFeed f in _byIdentity.values) {
      if (f.id == id) return f;
    }
    return null;
  }

  List<Map<String, Object?>> summaryJson() {
    final DateTime now = _now();
    return <Map<String, Object?>>[
      for (final RemoteDebugPeerFeed f in peers) f.summaryJson(now),
    ];
  }

  void clear() => _byIdentity.clear();

  String _uniqueId() {
    while (true) {
      final String id = _newId().substring(0, 6);
      if (byId(id) == null) return id;
    }
  }

  void _evict() {
    while (_byIdentity.length > maxPeers) {
      final MapEntry<String, RemoteDebugPeerFeed> oldest = _byIdentity.entries
          .reduce(
            (
              MapEntry<String, RemoteDebugPeerFeed> a,
              MapEntry<String, RemoteDebugPeerFeed> b,
            ) => a.value.lastPushAt.isBefore(b.value.lastPushAt) ? a : b,
          );
      _byIdentity.remove(oldest.key);
    }
  }
}
