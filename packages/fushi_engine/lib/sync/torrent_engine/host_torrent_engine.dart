/// 互联 host 把自己的 BT 引擎借给已配对设备当下载后端（`/api/torrent-engine`）。
///
/// 与代下载（`/api/downloads`）的区别：代下载是「交一条磁链，host 下到**它自己的**
/// 库里」；这里是「client 的下载管线照常跑在 client 上，只有 BT 引擎在 host」——
/// 任务行、整理、入库全在 client，host 只执行 [TorrentBackend] 的粗粒度命令。
/// client 经路径映射看到 host 写出的文件（典型：host 把 client 的媒体库共享目录
/// 挂载进来，下载直接落进 client 的库）。
///
/// 两道边界由 host 守，不信 client：
///
/// * **租约**（[PeerTorrentLeaseStore]）：只有经本路由加进来的种子才对远程可见、
///   可操作；host 自己管线的种子对远程不存在。租约落盘，host 重启时并进内置引擎的
///   resume 保留集合——否则 resume 剪枝会把远程任务当无主文件删掉。
/// * **落盘范围**（[HostTorrentPathPolicy]）：保存目录 / 移动目标只能在 host
///   主人配置的根目录下，已配对设备不能让 host 往任意路径写。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/torrent/remote_torrent_wire.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:path/path.dart' as p;

/// 远程租约文件名（服务端在 `<support>/torrent/` 下，app 在下载数据根下）。
const String kPeerTorrentLeaseFileName = 'peer_leases.json';

abstract interface class HostTorrentEngine {
  /// `/api/capabilities.torrentEngine`。
  Future<TorrentEngineCapability> capability();

  /// 用当前可用的后端执行 [action]；没有可用后端 → null，不调用 [action]。
  /// 后端视图的生命周期（建 / 关）归实现方。
  Future<R?> withBackend<R>(Future<R> Function(TorrentBackend backend) action);

  /// 远程任务的租约；null = host 此刻还没就绪（例如 app 的下载中心还没起，租约
  /// 文件的位置都还定不下来），路由回 503。
  Future<PeerTorrentLeaseStore?> leases();

  /// 远程任务允许落盘的根目录（现算：用户改了下载目录 / 媒体来源即生效）。
  Future<HostTorrentPathPolicy> paths();
}

/// 远程任务允许落盘的根目录（host 视角的绝对路径）。
class HostTorrentPathPolicy {
  HostTorrentPathPolicy(Iterable<String> roots, {p.Context? context})
    : _context = context ?? p.context,
      roots = List<String>.unmodifiable(<String>[
        for (final String r in roots)
          if (r.trim().isNotEmpty) (context ?? p.context).normalize(r.trim()),
      ]);

  final p.Context _context;
  final List<String> roots;

  /// [raw] 规范化后落在某个根下（含根本身）就返回规范化路径，否则 null。
  /// 相对路径一律拒绝：client 不知道 host 的工作目录，相对路径只可能是错。
  String? confine(String raw) {
    final String trimmed = raw.trim();
    if (trimmed.isEmpty || !_context.isAbsolute(trimmed)) return null;
    final String normalized = _context.normalize(trimmed);
    for (final String root in roots) {
      if (_context.equals(root, normalized) ||
          _context.isWithin(root, normalized)) {
        return normalized;
      }
    }
    return null;
  }
}

/// 种子内相对路径（改名目标）是否安全：非空、非绝对、不含 `..` 段。
bool isSafeTorrentRelativePath(String raw) {
  final String value = raw.trim();
  if (value.isEmpty) return false;
  if (value.startsWith('/') || value.startsWith(r'\')) return false;
  if (RegExp(r'^[A-Za-z]:').hasMatch(value)) return false;
  for (final String part in value.split(RegExp(r'[\\/]'))) {
    if (part == '..') return false;
  }
  return true;
}

/// 分类名是否安全：内置引擎把分类当下载根下的子目录名用。
bool isSafeTorrentCategory(String raw) {
  final String value = raw.trim();
  if (value.isEmpty || value == '.' || value == '..') return false;
  return !value.contains('/') && !value.contains(r'\');
}

/// 一条远程租约。
class PeerTorrentLease {
  const PeerTorrentLease({
    required this.hash,
    required this.owner,
    required this.createdAt,
    this.legacyOwnerFingerprint,
  });

  /// infohash（小写十六进制）。
  final String hash;

  /// 持有它的已配对设备的稳定身份（配对记录的 peerId，
  /// `InterconnectPairedCaller.peerIdentity`）。访问控制的判据：远程只看得到、只能操作
  /// owner 等于自己身份的租约（见 [PeerTorrentLeaseStore.ownedBy]）。重新配对只轮换
  /// 口令、不换 peerId，所以租约不随口令轮换易主。
  ///
  /// null = 无主：v1 文件里按凭据指纹记主、而那枚凭据在升级时已经不属于任何已配对
  /// 设备的租约（设备重新配对过，旧口令已作废，认不出原来是哪一台）。无主租约照样
  /// 进 resume 保留集合；第一台按 infohash 点名它的已配对设备把它认领走
  /// （[PeerTorrentLeaseStore.ownedByOrClaim]）。v2 起新登记的租约恒有主。
  final String? owner;

  /// v1 文件里记的 owner（加入它的那枚配对凭据的 sha256 指纹）。只在 [owner] 还没
  /// 定下来的租约上留着：升级核对前是换算 peerId 的依据，核对后（无主）只当证据。
  final String? legacyOwnerFingerprint;
  final int createdAt;

  PeerTorrentLease _ownedBy(String peerId) =>
      PeerTorrentLease(hash: hash, owner: peerId, createdAt: createdAt);
}

/// 租约文件的格式版本。v1：`owner` 是凭据指纹（随重新配对轮换，轮换后旧租约对那台
/// 设备全部 404）；v2：`owner` 是 peerId（可为 null = 无主），v1 的指纹挪到
/// `legacyOwner`。
const int kPeerTorrentLeaseFileVersion = 2;

/// 解码后的租约文件：[leases] 与「owner 是否还是 v1 的凭据指纹、没换算过」。
typedef PeerTorrentLeaseFile = ({
  List<PeerTorrentLease> leases,
  bool legacyOwnersPending,
});

/// 租约文件（[kPeerTorrentLeaseFileName]）解码后的内容 → 租约（同一 hash 后者覆盖前者）。
/// 形状不对的条目跳过；整份不是租约文件形状时为空。v1 文件的 `owner`（凭据指纹）读进
/// [PeerTorrentLease.legacyOwnerFingerprint]、[PeerTorrentLease.owner] 为 null，并标
/// `legacyOwnersPending`。纯函数。
PeerTorrentLeaseFile decodePeerTorrentLeaseFile(Object? decoded) {
  if (decoded is! Map || decoded['leases'] is! List) {
    return (leases: const <PeerTorrentLease>[], legacyOwnersPending: false);
  }
  final bool v1 = decoded['version'] != kPeerTorrentLeaseFileVersion;
  String? text(Object? value) {
    final String s = '${value ?? ''}'.trim();
    return s.isEmpty ? null : s;
  }

  final List<PeerTorrentLease> leases = <PeerTorrentLease>[
    for (final Object? entry in decoded['leases'] as List<Object?>)
      if (entry is Map)
        if ('${entry['hash'] ?? ''}'.trim().toLowerCase() case final String hash
            when hash.isNotEmpty)
          PeerTorrentLease(
            hash: hash,
            owner: v1 ? null : text(entry['owner']),
            legacyOwnerFingerprint: text(
              v1 ? entry['owner'] : entry['legacyOwner'],
            ),
            createdAt: entry['createdAt'] is num
                ? (entry['createdAt'] as num).toInt()
                : 0,
          ),
  ];
  return (leases: leases, legacyOwnersPending: v1 && leases.isNotEmpty);
}

/// [decodePeerTorrentLeaseFile] 的租约部分：只关心「有哪些 hash」的读者用（服务端 v183
/// 布局步骤只读核对 v182 租约，`server_layout_step.dart`）。
List<PeerTorrentLease> decodePeerTorrentLeases(Object? decoded) =>
    decodePeerTorrentLeaseFile(decoded).leases;

/// 远程任务租约的持久化（一个 JSON 文件，原子替换写）。
///
/// 写入串行化：并发的 add / remove 按调用顺序落盘，不会互相覆盖。
///
/// 读到 v1 文件时 owner 还是凭据指纹：归属类的读写（[ownedBy] / [hashesOwnedBy] /
/// [ownedByOrClaim] / [add] / [remove]）在 [resolveLegacyOwners] 把它们换算成 peerId
/// 之前一律抛 [StateError]——指纹和 peerId 不是同一种东西，不能拿来互相比。只读全集
/// 的 [hashes] / [contains] / [all] 不受影响（resume 保留集合不分设备）。
class PeerTorrentLeaseStore {
  PeerTorrentLeaseStore(
    this.file, {
    DateTime Function()? now,
    void Function(Set<String> hashes)? onChanged,
  }) : _now = now ?? DateTime.now,
       _onChanged = onChanged;

  final File file;
  final DateTime Function() _now;

  /// 每次写盘成功后带着最新的全部 hash 调用：宿主据此立刻更新 resume 保留集合，
  /// 不等下一轮刷新（其间的周期剪枝会删掉刚交来的远程任务的 resume）。
  final void Function(Set<String> hashes)? _onChanged;
  Map<String, PeerTorrentLease>? _leases;
  bool _legacyOwnersPending = false;
  Future<void> _writes = Future<void>.value();

  Future<Map<String, PeerTorrentLease>> _load() async {
    final Map<String, PeerTorrentLease>? cached = _leases;
    if (cached != null) return cached;
    final Map<String, PeerTorrentLease> loaded = <String, PeerTorrentLease>{};
    bool pending = false;
    try {
      if (await file.exists()) {
        final PeerTorrentLeaseFile decoded = decodePeerTorrentLeaseFile(
          jsonDecode(await file.readAsString()),
        );
        for (final PeerTorrentLease lease in decoded.leases) {
          loaded[lease.hash] = lease;
        }
        pending = decoded.legacyOwnersPending;
      }
    } on Object catch (e, s) {
      // 坏文件不能当「没有租约」悄悄覆盖掉：那样下一次剪枝就删远程任务。记日志并
      // 把原文件挪开留证，再从空集开始。
      engineLog.log('PeerTorrentLeaseStore.load', e, s);
      try {
        await file.rename(
          '${file.path}.corrupt-${_now().millisecondsSinceEpoch}',
        );
      } on Object {
        // 挪不开就留在原地；下一次写会覆盖它。
      }
    }
    final Map<String, PeerTorrentLease>? raced = _leases;
    if (raced != null) return raced;
    _legacyOwnersPending = pending;
    return _leases = loaded;
  }

  /// 归属类读写的入口：v1 的 owner 还没换算时抛（见类注释）。
  Future<Map<String, PeerTorrentLease>> _loadOwned() async {
    final Map<String, PeerTorrentLease> leases = await _load();
    if (_legacyOwnersPending) {
      throw StateError(
        'peer torrent lease owners are still v1 credential fingerprints; '
        'call resolveLegacyOwners first',
      );
    }
    return leases;
  }

  /// 把 v1 文件里按凭据指纹记主的租约换算成按 peerId 记主，并落成 v2（只做一次：
  /// 落盘后文件就是 v2，之后每次调用都是空操作，不读 [peerIdsByCredentialFingerprint]）。
  ///
  /// [peerIdsByCredentialFingerprint]：此刻全部已配对设备的「凭据指纹 → peerId」
  /// （host 的配对表）。指纹在表里的租约归那台设备；不在表里的（那枚凭据已被重新
  /// 配对轮换掉 / 设备已吊销）成为无主租约，等设备按 infohash 认领
  /// （[ownedByOrClaim]）。读配对表失败时原样抛、什么都不落盘，下次再来。
  Future<void> resolveLegacyOwners(
    Future<Map<String, String>> Function() peerIdsByCredentialFingerprint,
  ) async {
    await _load();
    if (!_legacyOwnersPending) return;
    await _enqueue(() async {
      final Map<String, PeerTorrentLease> leases = await _load();
      if (!_legacyOwnersPending) return;
      final Map<String, String> peerIds =
          await peerIdsByCredentialFingerprint();
      final Map<String, PeerTorrentLease> resolved = <String, PeerTorrentLease>{
        for (final PeerTorrentLease lease in leases.values)
          lease.hash: switch (peerIds[lease.legacyOwnerFingerprint]) {
            final String peerId => lease._ownedBy(peerId),
            null => lease,
          },
      };
      await _persist(resolved);
      leases
        ..clear()
        ..addAll(resolved);
      _legacyOwnersPending = false;
      engineLog.logDiagnostic(
        'PeerTorrentLeaseStore',
        'lease owners migrated to peer ids: ${resolved.length} leases, '
            '${resolved.values.where((PeerTorrentLease l) => l.owner == null).length} '
            'left unowned (their credential is no longer paired)',
      );
    });
  }

  /// 全部租约的 infohash（宿主的 resume 保留集合用，不分设备）。
  Future<Set<String>> hashes() async => (await _load()).keys.toSet();

  /// [owner] 持有的租约的 infohash：远程列表的唯一来源。
  Future<Set<String>> hashesOwnedBy(String owner) async => <String>{
    for (final PeerTorrentLease l in (await _loadOwned()).values)
      if (l.owner == owner) l.hash,
  };

  /// 是否有这条租约（不论属于哪台设备）。
  Future<bool> contains(String hash) async =>
      (await _load()).containsKey(hash.trim().toLowerCase());

  /// 这条租约是否由 [owner] 持有。别的设备的租约和 host 自己的种子一样，对 [owner]
  /// 来说「不存在」。只读；按 infohash 点名的访问判据是 [ownedByOrClaim]。
  Future<bool> ownedBy(String hash, String owner) async =>
      (await _loadOwned())[hash.trim().toLowerCase()]?.owner == owner;

  /// 远程按 infohash 点名一颗种子时的访问判据：租约由 [owner] 持有 → true；租约无主
  /// （[PeerTorrentLease.owner] 为 null）→ 归 [owner] 并落盘 → true；没有这条租约或
  /// 属于别的设备 → false。
  Future<bool> ownedByOrClaim(String hash, String owner) async {
    final String key = hash.trim().toLowerCase();
    final PeerTorrentLease? lease = (await _loadOwned())[key];
    if (lease == null) return false;
    if (lease.owner != null) return lease.owner == owner;
    bool claimed = false;
    await _mutate((Map<String, PeerTorrentLease> leases) {
      // 排队期间别的设备可能先认领走了：以落盘那一刻的归属为准。
      final PeerTorrentLease? current = leases[key];
      if (current == null) return;
      if (current.owner == null) leases[key] = current._ownedBy(owner);
      claimed = leases[key]!.owner == owner;
    });
    return claimed;
  }

  Future<List<PeerTorrentLease>> all() async =>
      (await _load()).values.toList(growable: false);

  /// 登记一条租约（已存在则保留原登记）。
  Future<void> add(String hash, {required String owner}) =>
      _mutate((Map<String, PeerTorrentLease> leases) {
        final String key = hash.trim().toLowerCase();
        leases.putIfAbsent(
          key,
          () => PeerTorrentLease(
            hash: key,
            owner: owner,
            createdAt: _now().millisecondsSinceEpoch,
          ),
        );
      });

  Future<void> remove(String hash) => _mutate(
    (Map<String, PeerTorrentLease> leases) =>
        leases.remove(hash.trim().toLowerCase()),
  );

  Future<void> _mutate(void Function(Map<String, PeerTorrentLease>) change) =>
      _enqueue(() async {
        final Map<String, PeerTorrentLease> leases = await _loadOwned();
        change(leases);
        await _persist(leases);
        _onChanged?.call(leases.keys.toSet());
      });

  Future<void> _enqueue(Future<void> Function() write) {
    final Future<void> next = _writes.then((_) => write());
    // 一次写失败不能卡死后续写：链上只挂吞掉错误的版本，调用方拿到原 future。
    _writes = next.catchError((Object _) {});
    return next;
  }

  Future<void> _persist(Map<String, PeerTorrentLease> leases) async {
    await file.parent.create(recursive: true);
    final File tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode(<String, Object?>{
        'version': kPeerTorrentLeaseFileVersion,
        'leases': <Map<String, Object?>>[
          for (final PeerTorrentLease l in leases.values)
            <String, Object?>{
              'hash': l.hash,
              'owner': l.owner,
              'legacyOwner': ?l.legacyOwnerFingerprint,
              'createdAt': l.createdAt,
            },
        ],
      }),
      flush: true,
    );
    await tmp.rename(file.path);
  }
}
