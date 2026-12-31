/// 互联 host 判门的拒绝回包（架构重构 A2，拍板 design-arch-b1-host-gates）：host 与各 client 共用的唯一
/// 词汇表。纯 Dart，不依赖 shelf——client 侧只需要解析。
///
/// **线上格式只有一种**：状态码 [InterconnectDenial.httpStatus]，正文
/// `{"error": "<code>", "message": "<给人看的英文原因>"}`，`Content-Type: application/json`。判门顺序见
/// `interconnect_module.dart` 的 `InterconnectGate`。功能自己的业务拒绝（开关关着、参数不对、资源不在……）
/// 沿用同一个 `{"error": code}` 形状，码由各功能自己定义，不在这张表里。
library;

import 'dart:convert';

/// 路由表在进 handler 之前给出的拒绝。**枚举顺序不是判门顺序**：判门顺序只在
/// `interconnect_module.dart` 的 `_admitInOrder` 写一次（认人 / 验票 → 凭据作用域 → 功能在不在 → HTTPS → 已配对 →
/// 我的设备）；`methodNotAllowed` 是「路径归某个功能、没有路由受理这个方法」，在认人之后给出。
enum InterconnectDenial {
  /// 请求路径解不出来（非法 UTF-8 转义等），无从路由。
  malformedPath(400, 'malformed_path', 'Malformed request path'),

  /// 没带 / 带了无效的 Basic 凭据。
  unauthorized(401, 'unauthorized', 'Valid credentials required'),

  /// 凭据有效，但它的作用域不含这条路径（签给浏览器扩展的凭据用在了扩展以外的端点上）。
  credentialScope(
    403,
    'credential_scope',
    'This credential is not allowed on this endpoint',
  ),

  /// 免 Basic 的面：URL 里的短时票据缺失、无效、过期，或签发它的凭据已被吊销。
  invalidTicket(403, 'invalid_ticket', 'Missing, expired or revoked ticket'),

  /// 路径归某个功能，但没有路由受理这个方法。
  methodNotAllowed(405, 'method_not_allowed', 'Method not allowed'),

  /// 这台 host 没接这个功能（装配方没提供 / 平台不支持）。
  notAvailable(404, 'not_available', 'Feature not available on this host'),

  /// 这条路由只在 HTTPS 会话上提供，host 现在是明文。
  httpsRequired(403, 'https_required', 'HTTPS required'),

  /// 只收已配对设备自己的专属凭据；共享 token / legacy 行不行。
  pairedPeerRequired(
    403,
    'paired_peer_required',
    'Paired-device credential required',
    legacyCodes: <String>{'peer_token_required'},
  ),

  /// 只收 host 主人标记过「我的设备」的已配对设备。
  notOwnerDevice(403, 'not_owner_device', 'Owner device required');

  const InterconnectDenial(
    this.httpStatus,
    this.code,
    this.message, {
    this.legacyCodes = const <String>{},
  });

  final int httpStatus;

  /// 线上的 `error` 值。
  final String code;

  /// 线上的 `message` 值（英文，给日志与没有本地化文案的 client 看）。
  final String message;

  /// 统一判门之前的 host 对同一种拒绝用过的码。只用于 client 解析旧版 host 的回包，host 不再发。
  final Set<String> legacyCodes;

  /// 线上码 → 拒绝；不认得回 null。也认 [legacyCodes]（对端是旧版 host）。
  static InterconnectDenial? fromCode(Object? raw) {
    if (raw is! String) return null;
    for (final InterconnectDenial d in InterconnectDenial.values) {
      if (d.code == raw || d.legacyCodes.contains(raw)) return d;
    }
    return null;
  }

  /// 从已解出的 JSON 回包里取拒绝（没有认得的 `error` 码 → null）。
  static InterconnectDenial? fromJson(Map<Object?, Object?>? json) =>
      json == null ? null : fromCode(json['error']);

  /// 从错误响应正文里取拒绝（不是 JSON 对象 / 没有认得的 `error` 码 → null）。
  static InterconnectDenial? parseBody(String body) {
    try {
      final Object? decoded = jsonDecode(body);
      return decoded is Map ? fromJson(decoded) : null;
    } on FormatException {
      return null;
    }
  }

  /// 拒绝回包的正文。
  String get body =>
      jsonEncode(<String, String>{'error': code, 'message': message});
}

/// 拒绝回包的头（不含 401 的 `WWW-Authenticate`，那一项由 host 侧加）。
const Map<String, String> kInterconnectDenialHeaders = <String, String>{
  'Content-Type': 'application/json; charset=utf-8',
  'Cache-Control': 'no-store',
};
