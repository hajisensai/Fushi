import 'dart:convert';

import 'package:fushi_core/sha256_digest.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fushi_engine/sync/forwarded_mine_payload.dart';
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/interconnect_host_fanout.dart';
import 'package:fushi_engine/sync/remote_mining_target.dart';
import 'package:fushi_engine/sync/remote_source_note.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:http/http.dart' as http;

/// BUG-1185：远端查重的三态结果。查重是「用户据此决定要不要再制一张卡」的信息，
/// 所以**「没查成」必须与「查过了、不重复」分开**：token 被对端拒绝时把结果压成
/// 「不重复」，用户看到的是 ➕（可制卡）——他会以为这张卡没做过，而实际上根本没查。
///
/// 可重试的失败（无可达候选 / 超时 / 连接被拒 / 坏响应体）仍按既有 fail-soft 语义
/// 降级为 [notDuplicate]，绝不让远端抖动阻断查词——那是有意的降级，不是错误答案。
enum RemoteDuplicateCheck {
  /// 主机确认已有同词卡。
  duplicate,

  /// 主机确认没有同词卡，**或**可重试失败后的 fail-soft 降级。
  notDuplicate,

  /// token 被主机拒绝（401）——查重根本没执行，答案未知，不得当成 [notDuplicate]。
  authRejected,
}

/// 「制卡到服务端」发送器的窄接口（供 [RemoteMiningAnkiRepository] 依赖，便于单测注入假实现，
/// 不必拉起真实 HTTP + SyncRepository）。生产实现是 [FushiRemoteMiningClient]。
abstract class RemoteSourceNoteSender {
  Future<void> bindSourcePeer(
    String sourceId,
    String peerUrl, {
    required String pairingIdentity,
  });
  Future<AnkiSourceNote?> readSourceNote(String sourceId);

  /// 在 [original] 读到的那台设备上渲染（见 [PairedDeviceSourceNoteLocation]）。
  Future<Map<String, String>> prepareForwardedSourceNote(
    ForwardedMinePayload payload, {
    required AnkiSourceNote original,
  });

  /// 写到 [original] 读到的那台设备。
  Future<void> patchSourceNote({
    required AnkiSourceNote original,
    required Map<String, String> fields,
    bool nsfwCover = false,
  });
}

/// 出处笔记读自哪台已配对设备（[AnkiSourceNote.location]）。只在进程内随句柄走：[peer]
/// 带生效凭据，不上 wire、不进草稿；草稿只存 [peerUrl]（安全的展示地址）与 [peerIdentity]。
class PairedDeviceSourceNoteLocation extends AnkiSourceNoteLocation {
  PairedDeviceSourceNoteLocation(this.peer, {required this.identity});

  /// 读到这条笔记的配对条目（含本次生效的凭据）。
  final FushiClientUrl peer;

  /// 读到时按完整配对列表判出的 host 身份（[HostIdentity.of]）；null = 认不出。
  final HostIdentity? identity;

  @override
  String get peerUrl => peer.url;

  @override
  String get peerIdentity => sourcePeerPairingIdentity(peer, identity);
}

/// Non-secret identity of an authenticated pairing. A reused network address
/// must not let a draft move to another device after the client restarts.
/// [peer.token] must be the effective credential (including legacy fallback).
///
/// [identity]（[HostIdentity.of]，按完整配对列表判）是 hostId 时身份是 **host + 凭据**
/// （v2），与经哪条地址到达无关：同一台 host 可经 LAN / IPv6 / 组网 / P2P 到达（被认领
/// 到它的老地址也一样），把地址编进身份会让出门后草稿再也续不上
/// （docs/specs/2026-09-28-interconnect-remote-reach.md）。认不出 hostId 的老条目仍是 v1。
String sourcePeerPairingIdentity(FushiClientUrl peer, HostIdentity? identity) {
  final String? token = peer.token;
  if (token == null || token.isEmpty) {
    throw StateError('Source pairing has no effective credential');
  }
  if (identity case HostIdIdentity(:final String hostId)) {
    return sha256
        .convert(
          utf8.encode(
            jsonEncode(<Object?>['fushi-source-pairing-v2', hostId, token]),
          ),
        )
        .toString();
  }
  return legacySourcePeerPairingIdentity(peer);
}

/// v1 身份（scheme + host + port + 凭据 + 指纹）。升级前保存的草稿存的是它；
/// 对应条目后来学到 / 认领到 hostId 之后，续草稿时两种都要认。
String legacySourcePeerPairingIdentity(FushiClientUrl peer) {
  final Uri uri = Uri.parse(peer.url);
  final String? token = peer.token;
  if (token == null || token.isEmpty) {
    throw StateError('Source pairing has no effective credential');
  }
  return sha256
      .convert(
        utf8.encode(
          jsonEncode(<Object?>[
            'fushi-source-pairing-v1',
            uri.scheme,
            uri.host,
            uri.port,
            token,
            peer.fingerprintSha256,
          ]),
        ),
      )
      .toString();
}

/// 一台主机 `POST /api/mine/targets` 的回包（§4.8），连同回话的那台主机。
class RemoteMiningTargetsReply {
  const RemoteMiningTargetsReply({
    required this.hostId,
    required this.hostUrl,
    required this.json,
  });

  /// 回话主机的稳定 id（老条目没学到 hostId 时为 null：这时「保存到」无处可记）。
  final String? hostId;
  final String hostUrl;
  final Map<String, dynamic> json;
}

/// 转发制卡的结果未知：对端回过话（非 2xx / 坏 JSON）但没给出结果，或请求发出后
/// 等应答超时。主机可能已经落了卡，所以不能当「没送到」去入队重发。
class RemoteMineOutcomeUnknown implements Exception {
  const RemoteMineOutcomeUnknown();

  @override
  String toString() =>
      'The Fushi Interconnect server may have received the card, but did not confirm it.';
}

/// 已配对主机连上了、但它此刻不收卡：制卡端点回 404 / 405（没有这个端点，或主机上没有任何可写的落点——服务端没带
/// Anki helper、提供的复习库又都不可用时 `/api/mine/forward` 回 404 `Mining off`；协议 3 的服务端读到新代客户端立的
/// 围栏后复习库进「需要升级」，正是这种情况）。请求没被执行，卡**确定没送到**，可以入队等主机好了再发。
class RemoteMineRefused implements Exception {
  const RemoteMineRefused();

  @override
  String toString() =>
      'The Fushi Interconnect server is reachable but is not accepting cards.';
}

abstract class RemoteMineSender {
  /// 转发一次制卡；返回服务端 `{result, message?, detail?}`。
  ///
  /// 返回 null **只**表示「确定没送到」（没有已配对设备，或全部候选在建连阶段就失败），
  /// 调用方可以把这张卡入队稍后重发；主机连上了但制卡端点回 404 / 405（不收卡、什么都没做），抛
  /// [RemoteMineRefused]（同样确定没送到）；对端回过话却没给出结果、或请求发出后超时，抛
  /// [RemoteMineOutcomeUnknown]（主机可能已经落卡，重发会造重复卡）；token 被拒抛
  /// [SyncAuthError]。
  Future<Map<String, dynamic>?> mineForward(ForwardedMinePayload payload);

  /// 远端查重。三态：命中 / 未命中 / token 被拒（见 [RemoteDuplicateCheck]）。
  /// 可重试失败仍 fail-soft 降级为 [RemoteDuplicateCheck.notDuplicate]。
  Future<RemoteDuplicateCheck> isDuplicate({
    required String expression,
    required String reading,
  });

  // ── 互联 Lapis 客制化：主机端 note type 模板读写 ──────────────────────
  // 三个方法与 `BaseAnkiRepository` 同名同契约（RemoteMiningAnkiRepository 直接
  // 转发），区别只在错误语义：token 被拒抛 [SyncAuthError]；全部候选传输层不可达
  // 抛 [StateError]（客制化是显式用户操作，必须报「设备不可达」而不是谎报
  // 「模型不存在/不支持」）。

  /// 读主机端 [modelName] 的完整定义。主机后端不支持、模型不存在或主机版本
  /// 过旧（无此端点）返回 null。
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(String modelName);

  /// 覆写主机端 [modelName] 的 styling。false = 主机不支持/版本过旧。
  Future<bool> updateNoteTypeStyling(String modelName, String css);

  /// 覆写主机端 [modelName] 的全部卡模板。false = 主机不支持/版本过旧。
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  );

  // ── 互联媒体存储优化：主机端 collection.media 字节级去重 ────────────────

  /// 主机端此刻能不能做媒体去重。false = 主机不支持/版本过旧（无此端点）。
  /// 全部候选不可达抛 [StateError]（同上：不可达 ≠ 不支持）。
  Future<bool> probeMediaMaintenance();

  /// 在主机端跑一轮去重。null = 主机不支持/版本过旧。
  Future<AnkiMediaDedupReport?> runMediaDedup({required bool dryRun});
}

/// 互联「制卡到服务端」的客户端发送器。传输走共享的 [InterconnectHostFanout]
/// （enabled 候选按序 fallback / `Basic base64(hibiki:token)` / https 带指纹走钉扎 client /
/// 每候选独立回收），本类只管端点 `/api/mine/forward` 与 `/api/duplicate`，以及更长的
/// 默认超时（制卡请求体带媒体字节，LAN 上可能几 MB）。
class FushiRemoteMiningClient
    implements RemoteMineSender, RemoteSourceNoteSender {
  FushiRemoteMiningClient({
    required SyncRepository repo,
    http.Client? httpClient,
    http.Client Function(String expectedFingerprint)? pinnedClientFactory,
    Duration mineTimeout = const Duration(seconds: 60),
    Duration duplicateTimeout = const Duration(seconds: 5),
    Duration noteTypeTimeout = const Duration(seconds: 15),
    Duration mediaDedupTimeout = const Duration(minutes: 30),
    Future<String?> Function()? activeProfileUid,
    RemoteMiningTarget? Function(String hostId)? chosenTarget,
    void Function(String hostId, RemoteMiningTarget? landed)?
    onTargetUnavailable,
  }) : _repo = repo,
       _activeProfileUid = activeProfileUid,
       _chosenTarget = chosenTarget,
       _onTargetUnavailable = onTargetUnavailable,
       _transport = InterconnectHostFanout(
         repo: repo,
         httpClient: httpClient,
         pinnedClientFactory: pinnedClientFactory,
       ),
       _mineTimeout = mineTimeout,
       _duplicateTimeout = duplicateTimeout,
       _noteTypeTimeout = noteTypeTimeout,
       _mediaDedupTimeout = mediaDedupTimeout;

  final SyncRepository _repo;
  final InterconnectHostFanout _transport;

  /// 本机当前 profile 的 uid：「主机默认」也带上它，主机服务同一份 profile 时卡落进那份（§4.1）。
  final Future<String?> Function()? _activeProfileUid;

  /// 用户给这台主机选的「保存到」（null = 主机默认）。
  final RemoteMiningTarget? Function(String hostId)? _chosenTarget;

  /// 主机说所选的落点它没有、卡落到了它的默认（回包 `targetUnavailable`）：调用方把这台主机的
  /// 「保存到」退回主机默认并提示。
  final void Function(String hostId, RemoteMiningTarget? landed)?
  _onTargetUnavailable;
  final Duration _mineTimeout;
  final Duration _duplicateTimeout;

  /// 每条出处只向哪台设备读（[bindSourcePeer] 续草稿时绑定，或上一次成功读到它的设备），
  /// 连同绑定时按完整配对列表判出的 host 身份：同一出处的后续读取不改投到别的主机。写入 /
  /// 渲染不查这张表，跟着句柄上的位置走（[PairedDeviceSourceNoteLocation]）；只有从 wire
  /// 解出、不带位置的句柄才按这里的绑定定位置，没有绑定就拒绝，绝不重新挑一台主机。
  final Map<String, _SourcePeer> _sourcePeers = <String, _SourcePeer>{};

  @override
  Future<void> bindSourcePeer(
    String sourceId,
    String peerUrl, {
    required String pairingIdentity,
  }) async {
    CardSourceLink.validateSourceId(sourceId);
    if (!isSha256Hex(pairingIdentity)) {
      throw const FormatException('Missing or invalid saved pairing identity');
    }
    final Uri? saved = Uri.tryParse(peerUrl);
    if (saved == null ||
        saved.userInfo.isNotEmpty ||
        saved.hasQuery ||
        saved.hasFragment ||
        (saved.path.isNotEmpty && saved.path != '/') ||
        !<String>['http', 'https'].contains(saved.scheme) ||
        saved.host.isEmpty) {
      throw const FormatException('Invalid saved peer URL');
    }
    final HostIdentityBook<FushiClientUrl> book = await _repo
        .getHostIdentityBook();
    final List<FushiClientUrl> matches = <FushiClientUrl>[];
    for (final FushiClientUrl candidate in book.rows) {
      final Uri? uri = Uri.tryParse(candidate.url);
      final String? token = book.credentialOf(candidate);
      if (candidate.enabled &&
          token != null &&
          uri != null &&
          uri.scheme == saved.scheme &&
          uri.host == saved.host &&
          uri.port == saved.port) {
        matches.add(candidate.copyWith(token: token));
      }
    }
    if (matches.length != 1) {
      throw StateError('The saved peer is not uniquely paired and enabled.');
    }
    final HostIdentity? identity = book.identityOf(matches.single);
    if (sourcePeerPairingIdentity(matches.single, identity) !=
            pairingIdentity &&
        legacySourcePeerPairingIdentity(matches.single) != pairingIdentity) {
      throw StateError('The saved draft belongs to a different pairing.');
    }
    final FushiClientUrl? bound = _sourcePeers[sourceId]?.peer;
    if (bound != null &&
        (bound.url != matches.single.url ||
            bound.token != matches.single.token ||
            bound.fingerprintSha256 != matches.single.fingerprintSha256)) {
      throw StateError('This source edit is already bound to another pairing.');
    }
    _sourcePeers[sourceId] = (peer: matches.single, identity: identity);
  }

  @override
  Future<AnkiSourceNote?> readSourceNote(String sourceId) async {
    CardSourceLink.validateSourceId(sourceId);
    final InterconnectPostOutcome outcome = await _transport.post(
      path: '/api/anki/source/read',
      body: <String, dynamic>{'sourceId': sourceId},
      timeout: _noteTypeTimeout,
      idempotent: true,
      authErrorMessage:
          'The Fushi Interconnect server rejected source editing.',
      onlyCandidate: _sourcePeers[sourceId]?.peer,
    );
    final Map<String, dynamic> json = _requireSourceResponse(outcome);
    if (!json.containsKey('note')) {
      throw const FormatException('Missing source note response');
    }
    if (json['note'] == null) return null;
    final AnkiSourceNote note = decodeRemoteSourceNote(json['note']);
    if (note.sourceId != sourceId || outcome.candidate == null) {
      throw const FormatException('Source note identity mismatch');
    }
    final _SourcePeer bound = await _stableSourcePeer(outcome.candidate!);
    _sourcePeers[sourceId] = bound;
    return note.locatedAt(
      PairedDeviceSourceNoteLocation(bound.peer, identity: bound.identity),
    );
  }

  /// 草稿记下的对端要稳定：属于一台带 hostId 的 host（[HostIdentity.of]）时取该 host
  /// 的身份代表（手输条目，永不被自动删改），而不是本次恰好连上的那条（可能是随
  /// host 换 IP 被删的 learned 地址，或每次运行都换端口的 P2P 本地转发口）。凭据沿用
  /// 本次实际生效的那份。
  Future<_SourcePeer> _stableSourcePeer(FushiClientUrl used) async {
    final HostIdentityBook<FushiClientUrl> book = await _repo
        .getHostIdentityBook();
    final HostIdentity? identity = book.identityOf(used);
    if (identity is HostIdIdentity) {
      for (final FushiClientUrl rep in interconnectPeerRepresentatives(book)) {
        if (book.identityOf(rep) == identity) {
          return (peer: rep.copyWith(token: used.token), identity: identity);
        }
      }
    }
    return (peer: used, identity: identity);
  }

  @override
  Future<Map<String, String>> prepareForwardedSourceNote(
    ForwardedMinePayload payload, {
    required AnkiSourceNote original,
  }) async {
    if (payload.sourceLink?.sourceId != original.sourceId) {
      throw StateError('Missing source identity');
    }
    final Map<String, dynamic> json = await _postBoundSource(
      peer: _peerOf(original),
      path: '/api/anki/source/prepare',
      body: payload.toJson(),
    );
    return decodeRemoteSourceFields(json['fields']);
  }

  @override
  Future<void> patchSourceNote({
    required AnkiSourceNote original,
    required Map<String, String> fields,
    bool nsfwCover = false,
  }) async {
    if (fields.isEmpty) return;
    await _postBoundSource(
      peer: _peerOf(original),
      path: '/api/anki/source/patch',
      body: <String, dynamic>{
        'original': encodeRemoteSourceNote(original),
        'fields': fields,
        if (nsfwCover) 'nsfwCover': true,
      },
    );
  }

  /// [original] 读到的那台设备：句柄带位置就用它；从 wire 解出、不带位置的按本客户端对这条
  /// 出处的读取绑定（[_sourcePeers]）；都没有就拒绝。读在本机 / 复习里的句柄不经对端写。
  FushiClientUrl _peerOf(AnkiSourceNote original) {
    final AnkiSourceNoteLocation? location = original.location;
    if (location is PairedDeviceSourceNoteLocation) return location.peer;
    if (location != null) {
      throw StateError('The source note was not read on a paired device.');
    }
    final FushiClientUrl? peer = _sourcePeers[original.sourceId]?.peer;
    if (peer == null) {
      throw StateError('Read the source note before editing it.');
    }
    return peer;
  }

  Future<Map<String, dynamic>> _postBoundSource({
    required FushiClientUrl peer,
    required String path,
    required Map<String, dynamic> body,
  }) async {
    return _requireSourceResponse(
      await _transport.post(
        path: path,
        body: body,
        timeout: _mineTimeout,
        // prepare 会在主机上备好媒体、patch 改写已有卡：都不重发。
        idempotent: false,
        authErrorMessage:
            'The Fushi Interconnect server rejected source editing.',
        onlyCandidate: peer,
      ),
    );
  }

  Map<String, dynamic> _requireSourceResponse(InterconnectPostOutcome outcome) {
    final Map<String, dynamic>? json = outcome.json;
    if (json == null) {
      throw const AnkiSourceNoteException(
        'The Fushi Interconnect server is unavailable or does not support source editing.',
      );
    }
    if (json['ok'] != true) {
      final Object? message = json['message'];
      throw AnkiSourceNoteException(
        message is String ? message : 'Source edit failed.',
      );
    }
    return json;
  }

  /// Lapis 模板读写的超时：请求体是纯文本（CSS/模板最多几百 KB），LAN 上比制卡
  /// （媒体字节几 MB）快得多，但仍留出比查重宽裕的窗口。
  final Duration _noteTypeTimeout;

  /// 媒体去重的超时：主机端要扫全库 collection.media（几万文件）并对同尺寸候选
  /// 逐字节比对，分钟级是常态。这是**一次**长请求，不是心跳——超时短了会把正常
  /// 运行截断成「主机不可达」，而客户端此时无从知道主机那边删到哪了。
  final Duration _mediaDedupTimeout;

  /// 是否已配置可达的已配对主机（enabled 候选 + token）。用于设置页/开关判断能否远端制卡。
  Future<bool> hasTarget() async {
    final List<FushiClientUrl> candidates = (await _repo.getFushiClientUrls())
        .where((FushiClientUrl u) => u.enabled)
        .toList(growable: false);
    // BUG-1550：凭据落在地址行上（per-peer token）；任一候选拿得出凭据就算有目标。
    return candidates.any(
      (FushiClientUrl u) => interconnectTokenFor(u) != null,
    );
  }

  /// 转发一次制卡到已配对主机。返回服务端 `{result, message?, detail?}`；
  /// 无可达候选/全部失败返回 null；token 被拒抛 [SyncAuthError]。
  @override
  Future<Map<String, dynamic>?> mineForward(
    ForwardedMinePayload payload,
  ) async {
    final Map<String, dynamic> body = payload.toJson();
    bool endpointOff = false;
    final InterconnectPostOutcome outcome = await _transport.post(
      path: '/api/mine/forward',
      // 已探明离线的路不再串行重拨。写出后仍等完整制卡时限，绝不按离线入队。
      skipUnreachableRoutes: true,
      body: body,
      timeout: _mineTimeout,
      // 重发 = 重复卡。
      idempotent: false,
      authErrorMessage: 'Fushi server rejected remote mining token',
      bodyFor: await _targetedBody(body),
      onRejectedResponse: (int status, Map<String, dynamic>? _) {
        if (status == 404 || status == 405) {
          endpointOff = true;
        }
      },
    );
    final Map<String, dynamic>? json = outcome.json;
    if (json != null) {
      final FushiClientUrl? via = outcome.candidate;
      if (json['targetUnavailable'] == true && via != null) {
        final String? hostId = _hostIdOf(
          await _repo.getHostIdentityBook(),
          via,
        );
        if (hostId != null) {
          _onTargetUnavailable?.call(
            hostId,
            RemoteMiningTarget.fromJson(json['landed']),
          );
        }
      }
      return json;
    }
    // null 在契约里 = 「确定没送到」（调用方据此允许入队重发）。对端回过话（非 2xx /
    // 坏 JSON）或请求发出后超时，主机可能已经落了卡——这不是「没送到」，重发会造
    // 重复卡，必须报成结果未知。
    if (outcome.mayHaveDelivered) throw const RemoteMineOutcomeUnknown();
    // 连上了、只拿到「没有这个端点 / 没接线」：主机不收卡，不是连不上（以前这里报成「结果未知」，用户看到的是
    // 「主机可能收到了卡但没确认」，卡也进不了待发队列）。
    if (endpointOff) throw const RemoteMineRefused();
    return null;
  }

  /// 查重（`+`→`✓`）：命中主机 Anki 后端。
  ///
  /// BUG-1185：可重试失败（无可达候选 / 超时 / 非 2xx / 坏 JSON）仍 fail-soft 降级为
  /// [RemoteDuplicateCheck.notDuplicate]，绝不让远端抖动阻断查词；但 token 被主机拒绝
  /// （[SyncAuthError]，与 [mineForward] 同一条 401 契约）时**不再压成「不重复」**——
  /// 那是把「没查成」冒充成「查过了、没有」，用户会据此重复制卡。
  @override
  Future<RemoteDuplicateCheck> isDuplicate({
    required String expression,
    required String reading,
  }) async {
    try {
      final Map<String, dynamic> body = <String, dynamic>{
        'expression': expression,
        'reading': reading,
      };
      // 查重用制卡同一个落点：「已在牌组里」= 在卡要去的那份收藏里（§4.8）。
      final Map<String, dynamic>? json = (await _transport.post(
        path: '/api/duplicate',
        skipUnreachableRoutes: true,
        body: body,
        timeout: _duplicateTimeout,
        idempotent: true,
        authErrorMessage: 'Fushi server rejected remote mining token',
        bodyFor: await _targetedBody(body),
      )).json;
      return json?['duplicate'] == true
          ? RemoteDuplicateCheck.duplicate
          : RemoteDuplicateCheck.notDuplicate;
    } on SyncAuthError {
      return RemoteDuplicateCheck.authRejected;
    } catch (_) {
      return RemoteDuplicateCheck.notDuplicate;
    }
  }

  /// 发给 [candidate] 那台主机的 `target`（§4.8）：用户给它选过就用所选；否则只带本机 profile uid
  /// （= 主机默认，主机服务这份 profile 时落进这份）。都没有 = 不带（老行为）。
  @visibleForTesting
  RemoteMiningTarget? targetFor(
    FushiClientUrl candidate,
    String? profileUid,
    HostIdentityBook<FushiClientUrl> book,
  ) {
    final String? hostId = _hostIdOf(book, candidate);
    final RemoteMiningTarget? chosen = hostId == null
        ? null
        : _chosenTarget?.call(hostId);
    if (chosen != null && !chosen.isEmpty) return chosen;
    return profileUid == null ? null : RemoteMiningTarget(profile: profileUid);
  }

  Future<Map<String, dynamic>? Function(FushiClientUrl)?> _targetedBody(
    Map<String, dynamic> body,
  ) async {
    if (_activeProfileUid == null && _chosenTarget == null) return null;
    String? uid;
    try {
      uid = await _activeProfileUid?.call();
    } catch (_) {
      // 读不到本机 profile：照样发卡，只是不带 uid（落主机默认 profile）。
      uid = null;
    }
    final HostIdentityBook<FushiClientUrl> book = await _repo
        .getHostIdentityBook();
    return (FushiClientUrl candidate) {
      final RemoteMiningTarget? target = targetFor(candidate, uid, book);
      return target == null
          ? null
          : <String, dynamic>{...body, 'target': target.toJson()};
    };
  }

  /// 主机能让手机挑的落点（`POST /api/mine/targets`）。主机不支持（老主机 / 桌面 host）或都不可达 → null。
  /// [only] 限定问哪台主机（同一 hostId 的任一地址都行）。
  Future<RemoteMiningTargetsReply?> miningTargets({
    FushiClientUrl? only,
  }) async {
    final InterconnectPostOutcome outcome = await _transport.post(
      path: '/api/mine/targets',
      body: const <String, dynamic>{},
      timeout: _noteTypeTimeout,
      idempotent: true,
      authErrorMessage: 'Fushi server rejected remote mining token',
      onlyCandidate: only,
    );
    final Map<String, dynamic>? json = outcome.json;
    final FushiClientUrl? candidate = outcome.candidate;
    if (json == null || candidate == null) return null;
    return RemoteMiningTargetsReply(
      hostId: candidate.hostId,
      hostUrl: candidate.url,
      json: json,
    );
  }

  /// 主机端 Lapis note type 读取。null 的三种来源统一表示「主机侧没有可用定义」：
  /// 主机后端不支持模板读写 / 模型不存在 / 主机版本过旧（404，无此端点）。
  /// 全部候选传输层不可达抛 [StateError]——客制化是显式用户操作，「设备不可达」
  /// 必须原样报给用户，压成 null 会被 UI 误报成「Lapis 卡型不存在」。
  @override
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(
    String modelName,
  ) async {
    final Map<String, dynamic>? json = await _postNoteType(
      path: '/api/anki/note-type/read',
      idempotent: true,
      body: <String, dynamic>{'modelName': modelName},
    );
    final Object? noteType = json?['noteType'];
    if (noteType is! Map) return null;
    return AnkiNoteTypeDefinition.fromJson(Map<String, dynamic>.from(noteType));
  }

  @override
  Future<bool> updateNoteTypeStyling(String modelName, String css) async {
    final Map<String, dynamic>? json = await _postNoteType(
      path: '/api/anki/note-type/styling',
      idempotent: true,
      body: <String, dynamic>{'modelName': modelName, 'css': css},
    );
    return json?['ok'] == true;
  }

  @override
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  ) async {
    final Map<String, dynamic>? json = await _postNoteType(
      path: '/api/anki/note-type/templates',
      idempotent: true,
      body: <String, dynamic>{
        'modelName': modelName,
        'templates': templates.map((AnkiCardTemplate t) => t.toJson()).toList(),
      },
    );
    return json?['ok'] == true;
  }

  @override
  Future<bool> probeMediaMaintenance() async {
    final Map<String, dynamic>? json = await _postNoteType(
      path: '/api/anki/media/dedup/probe',
      idempotent: true,
      body: const <String, dynamic>{},
    );
    return json?['available'] == true;
  }

  @override
  Future<AnkiMediaDedupReport?> runMediaDedup({required bool dryRun}) async {
    final Map<String, dynamic>? json = await _postNoteType(
      path: '/api/anki/media/dedup/run',
      body: <String, dynamic>{'dryRun': dryRun},
      // 试运行只读；真跑会删媒体，分钟级，不重发。
      idempotent: dryRun,
      // 去重要扫全库媒体 + 逐字节比对，几万个文件时分钟级；套用模板读写的
      // 15 秒会把一次正常运行截成「主机不可达」。
      timeout: _mediaDedupTimeout,
    );
    final Object? report = json?['report'];
    if (report is! Map) return null;
    return AnkiMediaDedupReport.fromJson(Map<String, dynamic>.from(report));
  }

  /// note type 端点与制卡侧 [_post] 的唯一差别：消费 `allUnreachable`，把
  /// 「配对主机全部不可达」升格成异常（见 [readNoteTypeDefinition]）。
  Future<Map<String, dynamic>?> _postNoteType({
    required String path,
    required Map<String, dynamic> body,
    required bool idempotent,
    Duration? timeout,
  }) async {
    final InterconnectPostOutcome outcome = await _transport.post(
      path: path,
      body: body,
      timeout: timeout ?? _noteTypeTimeout,
      authErrorMessage: 'Fushi server rejected remote mining token',
      idempotent: idempotent,
    );
    if (outcome.json == null && outcome.allUnreachable) {
      throw StateError(
        'No Fushi Interconnect server is reachable for Lapis template editing.',
      );
    }
    return outcome.json;
  }
}

/// 一条来源编辑绑定的对端与它的 host 身份（[HostIdentity.of]）。
typedef _SourcePeer = ({FushiClientUrl peer, HostIdentity? identity});

/// [candidate] 所属 host 的 hostId（[HostIdentity.of]：被认领的老地址算那台）；认不出
/// hostId → null。「保存到」落点按 hostId 记。
String? _hostIdOf(
  HostIdentityBook<FushiClientUrl> book,
  FushiClientUrl candidate,
) => switch (book.identityOf(candidate)) {
  HostIdIdentity(:final String hostId) => hostId,
  _ => null,
};
