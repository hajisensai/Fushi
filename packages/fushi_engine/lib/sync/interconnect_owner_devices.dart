// host 侧「我的设备」标记与已验签设备钥匙指纹（app 与无头服务端共用一份实现）。
//
// 「我的设备」是跟随本机 Fushi 账户自动登录（`interconnect_leaderboard_link.dart`）的门：
// 只有被 host 主人标记过的已配对 peer 才能让本机账户代绑它的设备钥匙。标记只给配对时
// **设备钥匙验签通过**的 peer（自报的 deviceId 谁都能冒报，设备私钥签名冒不了，
// PR #2258 审查）。
//
// 这些记录都落 `preferences` 表（键名冻结，app 与服务端同一张表、同一编码——同一个数据根
// 被桌面 Fushi 打开时标记照样认得出来）。都是**设备本地**数据：描述的是本机配对表里的
// peer，app 的备份 / Profile 快照把这些键列在设备本地清单里。

import 'dart:convert';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';

/// 「我的设备」peerId 集合：JSON 字符串数组（排序），元素是 `fushi_paired_peers.peerId`。
/// 每次（重新）配对落库都按本次会话的结论**显式**重写这台 peer 的标记，吊销时删掉。
const String kInterconnectOwnerDevicePeersPref =
    'interconnect_owner_device_peers';

/// 配对时验签通过的互联设备公钥指纹：JSON 对象 `{peerId: fingerprint}`（键排序，见
/// `pairing/interconnect_device_key.dart`）。每次（重新）配对按本次是否验签通过显式重写。
const String kInterconnectPeerDeviceKeysPref = 'interconnect_peer_device_keys';

/// 与当前配对记录分离。仅保留已验证的设备公钥指纹；没有设备钥匙的设备不留记录。
const String kRetiredInterconnectPeerKeysPref =
    'interconnect_retired_device_keys';

/// 可以远程永久删除本机复习笔记的「我的设备」（拍板 design-srs-remote-purge 选 c）：JSON 对象
/// `{peerId: 授权那一刻已验签的设备公钥指纹}`。默认没有 = 谁都不行；只由主机主人在主机本机上逐台打开
/// （app 设置页的已配对设备列表 / 服务端本机命令行），不进操作目录、管理接口与 `config run`——AI 助手没有入口。
const String kInterconnectSrsPurgePeersPref = 'interconnect_srs_purge_peers';

/// 设备归属随本机配对表保存，不能随配置、同步或用户备份转移。
final List<PrefKeyDef> interconnectOwnershipPrefDefs =
    List<PrefKeyDef>.unmodifiable(<PrefKeyDef>[
      for (final String name in const <String>[
        kInterconnectOwnerDevicePeersPref,
        kInterconnectPeerDeviceKeysPref,
        kRetiredInterconnectPeerKeysPref,
        kInterconnectSrsPurgePeersPref,
      ])
        PrefKey.untyped(name, policy: PrefPolicy.local, kind: PrefKind.state),
    ]);

/// 「我的设备」与设备钥匙指纹的读写（无状态：每次现读 DB）。
class InterconnectOwnerDeviceStore {
  const InterconnectOwnerDeviceStore(this._db);

  final FushiDatabase _db;

  /// 被标记为「我的设备」的已配对 peer（peerId 集合）。
  Future<Set<String>> ownerDevicePeerIds() async {
    final String? raw = await _db.getPref(kInterconnectOwnerDevicePeersPref);
    if (raw == null || raw.isEmpty) return <String>{};
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! List) return <String>{};
      return <String>{
        for (final Object? e in decoded)
          if (e is String) e,
      };
    } on FormatException {
      return <String>{};
    }
  }

  /// 标记 / 取消一台已配对 peer 为「我的设备」。返回最终是否为「我的设备」。
  ///
  /// 标记要求这台 peer 配对时证明过设备钥匙（[deviceKeyFingerprints] 里有它）；
  /// 没证明过的（旧版 client / 没上报设备钥匙）标不上，返回 false。
  Future<bool> setOwnerDevicePeer(String peerId, bool owner) async {
    bool effective = owner;
    if (effective && !(await deviceKeyFingerprints()).containsKey(peerId)) {
      effective = false;
    }
    // 不再是「我的设备」：远程永久删除的授权一并收回，以后重新标记也要重新授权。
    if (!effective) await _setSrsPurgeGrant(peerId, null);
    final Set<String> ids = await ownerDevicePeerIds();
    final bool changed = effective ? ids.add(peerId) : ids.remove(peerId);
    if (!changed) return effective;
    if (ids.isEmpty) {
      await _db.deletePref(kInterconnectOwnerDevicePeersPref);
    } else {
      await _db.setPref(
        kInterconnectOwnerDevicePeersPref,
        jsonEncode(ids.toList()..sort()),
      );
    }
    return effective;
  }

  /// 配对时验签通过的设备公钥指纹（peerId → fingerprint）。
  Future<Map<String, String>> deviceKeyFingerprints() async =>
      _decodePeerMap(await _db.getPref(kInterconnectPeerDeviceKeysPref));

  static Map<String, String> _decodePeerMap(String? raw) {
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, String>{};
      return <String, String>{
        for (final MapEntry<Object?, Object?> e in decoded.entries)
          if (e.key is String && e.value is String)
            e.key! as String: e.value! as String,
      };
    } on FormatException {
      return <String, String>{};
    }
  }

  /// 记下 / 清掉一台 peer 的已验签设备公钥指纹（null = 本次配对没证明设备钥匙）。
  Future<void> setDeviceKeyFingerprint(
    String peerId,
    String? fingerprint,
  ) async {
    final Map<String, String> keys = await deviceKeyFingerprints();
    if (keys[peerId] == fingerprint) return;
    if (fingerprint == null) {
      keys.remove(peerId);
    } else {
      keys[peerId] = fingerprint;
    }
    if (keys.isEmpty) {
      await _db.deletePref(kInterconnectPeerDeviceKeysPref);
    } else {
      await _db.setPref(kInterconnectPeerDeviceKeysPref, _encodePeerMap(keys));
    }
  }

  /// 键排序，同样的内容写出同样的文本。
  static String _encodePeerMap(Map<String, String> byPeer) {
    final List<String> ids = byPeer.keys.toList()..sort();
    return jsonEncode(<String, String>{
      for (final String id in ids) id: byPeer[id]!,
    });
  }

  /// 此刻可以远程永久删除本机复习笔记的 peer：仍是「我的设备」，且设备钥匙还是授权时那一把。
  Future<Set<String>> srsPurgePeerIds() async {
    final Map<String, String> grants = _decodePeerMap(
      await _db.getPref(kInterconnectSrsPurgePeersPref),
    );
    if (grants.isEmpty) return <String>{};
    final Set<String> owners = await ownerDevicePeerIds();
    final Map<String, String> keys = await deviceKeyFingerprints();
    return <String>{
      for (final MapEntry<String, String> g in grants.entries)
        if (owners.contains(g.key) && keys[g.key] == g.value) g.key,
    };
  }

  /// 打开 / 收回一台「我的设备」的远程永久删除授权，返回最终有没有授权。不是「我的设备」、或配对时没证明过设备钥匙的
  /// 授不上。
  Future<bool> setSrsPurgePeer(String peerId, bool allowed) =>
      _db.writeLockedTransaction(() async {
        final String? key = (await deviceKeyFingerprints())[peerId];
        final bool effective =
            allowed &&
            key != null &&
            (await ownerDevicePeerIds()).contains(peerId);
        await _setSrsPurgeGrant(peerId, effective ? key : null);
        return effective;
      });

  Future<void> _setSrsPurgeGrant(String peerId, String? fingerprint) async {
    final Map<String, String> grants = _decodePeerMap(
      await _db.getPref(kInterconnectSrsPurgePeersPref),
    );
    if (grants[peerId] == fingerprint) return;
    if (fingerprint == null) {
      grants.remove(peerId);
    } else {
      grants[peerId] = fingerprint;
    }
    if (grants.isEmpty) {
      await _db.deletePref(kInterconnectSrsPurgePeersPref);
    } else {
      await _db.setPref(kInterconnectSrsPurgePeersPref, _encodePeerMap(grants));
    }
  }

  /// 持 [token] 的已配对 peer 此刻能不能远程永久删除本机复习笔记。每次现读：取消配对（配对行没了）、收回授权、
  /// 取消「我的设备」之后的下一次请求就不行。
  Future<bool> isSrsPurgePeerToken(String token) async {
    final Set<String> allowed = await srsPurgePeerIds();
    if (allowed.isEmpty) return false;
    for (final FushiPairedPeerRow peer in await _db.getPairedPeers()) {
      if (peer.token == token) return allowed.contains(peer.peerId);
    }
    return false;
  }

  /// 在配对写事务内读取。格式异常时不得当作尚未登记。
  ///
  /// 旧版本吊销没有设备钥匙的设备时写过空字符串（BUG-6807）：没有东西可核对，当作没登记，
  /// 下一次保存时一并清掉。
  Future<Map<String, String>> retiredDeviceKeys() async {
    final String? raw = await _db.getPref(kRetiredInterconnectPeerKeysPref);
    if (raw == null) return <String, String>{};
    final Object? data = jsonDecode(raw);
    if (data is! Map<String, dynamic> ||
        data.values.any((Object? value) => value is! String)) {
      throw const FormatException('Invalid retired peer records');
    }
    return Map<String, String>.from(data)
      ..removeWhere((String _, String key) => key.isEmpty);
  }

  /// 只在持有数据库写锁的配对或撤销操作内调用。
  Future<void> saveRetiredDeviceKeys(Map<String, String> keys) async {
    if (keys.isEmpty) {
      await _db.deletePref(kRetiredInterconnectPeerKeysPref);
    } else {
      await _db.setPref(kRetiredInterconnectPeerKeysPref, jsonEncode(keys));
    }
  }

  /// 一次配对落库后按**本次会话**的结论显式重写这台 peer：先记指纹（没证明设备钥匙 =
  /// 清掉），再写标记——不沿用这台 peerId 以前的任何标记（PR #2258 审查问题 1）。远程永久删除的授权同样不沿用。
  Future<void> recordPairing(FushiPairedPeerRegistration registration) async {
    await _setSrsPurgeGrant(registration.peerId, null);
    await setDeviceKeyFingerprint(
      registration.peerId,
      registration.deviceKeyFingerprint,
    );
    await setOwnerDevicePeer(registration.peerId, registration.ownerDevice);
  }

  /// 吊销一台 peer 时清掉它的标记、指纹与远程永久删除的授权（后者随标记一起清）。
  Future<void> forgetPeer(String peerId) async {
    await setOwnerDevicePeer(peerId, false);
    await setDeviceKeyFingerprint(peerId, null);
  }

  /// 持 [token] 的已配对 peer 是否被标记为「我的设备」（token 不属于任何现存 peer = false）。
  /// 同时要求这台 peer 有已验签的设备钥匙记录：标记集合里的 peerId 不能单独生效。
  Future<bool> isOwnerDevicePeerToken(String token) async {
    final Set<String> owners = await ownerDevicePeerIds();
    if (owners.isEmpty) return false;
    final Map<String, String> keys = await deviceKeyFingerprints();
    for (final FushiPairedPeerRow peer in await _db.getPairedPeers()) {
      if (peer.token == token) {
        return owners.contains(peer.peerId) && keys.containsKey(peer.peerId);
      }
    }
    return false;
  }
}
