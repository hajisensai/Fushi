/// v185 ⑤：互联配对列表的身份事实实体化（拍板台 `design-b5-host-repair-evidence` 的 c 部分、
/// `pr4751a`；用户「根本性做完」）。
///
/// v184 及以前，配对地址行（偏好 `sync_hibiki_client_urls`，JSON 数组）上有两种「借来的」
/// 身份事实：
///
/// - **全局回落凭据**（`sync_hibiki_client_token`，base64）：行内凭据为空的行借它鉴权。它只表示
///   「最近一次配对的凭据」，不是 host 身份的证据（配对前先记下的新地址同样借着它），却让
///   老行的身份跟着它漂（`HostIdentity.of` 的凭据作用域与认领判据都看「实际使用的凭据」）。
/// - **认领**：没记 hostId 的老地址，按本机已存的配对事实认得出是哪台带 hostId 的 host 时，
///   每次读都临时算一遍归属（同步、词典、基线、删除各自经 `HostIdentity.of`）。
///
/// 本步把两者一次落成每行自己的事实：
///
/// 1. **认领 → 行上的 hostId**（先做，只认 host 一侧的证据）：没有 hostId 的行，与恰好一台带
///    hostId 的 host 对得上时，把那个 hostId 写到行上。对得上 = 两边都钉了证书指纹时指纹
///    相等（指纹 = host 私钥），否则两边的**行内**凭据相等（凭据是那台 host 签发的随机值）。
///    借全局回落凭据得来的「相等」不算证据（见上），所以这一步在第 2 步之前、只看行内凭据。
///    与多台都对得上（来源不可考）不认领。
/// 2. **全局回落凭据 → 行内凭据**：行内凭据为空的行写入全局凭据（它此刻实际用的就是这份，
///    鉴权与凭据作用域身份都不变），然后删掉全局键。
/// 3. 旧单地址键 `sync_hibiki_client_url`（地址列表键不存在时读侧拿它当种子）一并实体化成
///    地址列表的一行后删掉，读侧不再有回落来源。
///
/// 地址列表值读不出（坏 JSON / 不是数组 / 元素不是对象）时整步不动任何键：读侧本来就当它
/// 「未配置」，迁移不替它猜，也不删全局键丢掉凭据。行的其余字段与顺序原样保留。重跑幂等：
/// 全局键与旧单地址键删掉之后再跑，第 2、3 步无事可做；第 1 步只补还没有 hostId 的行。
///
/// 键名是 app 侧的冻结持久化名（`SyncRepository`），在这里按值写死：迁移只认 v184 的形状。
library;

import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../utils/cert_fingerprint.dart';
import '../../database.dart';

/// 配对地址列表键（冻结）。
const String kV185PairingUrlsPrefKey = 'sync_hibiki_client_urls';

/// 全局回落凭据键（冻结；v185 退役）。
const String kV185PairingFallbackTokenPrefKey = 'sync_hibiki_client_token';

/// 旧单地址键（冻结；v185 退役）。
const String kV185PairingLegacyUrlPrefKey = 'sync_hibiki_client_url';

/// 一次实体化的计数。
final class V185PairingReport {
  /// 地址列表读不出、整步没动。
  bool unreadable = false;

  /// 写上 hostId 的行数（认领实体化）。
  int hostIdsMaterialized = 0;

  /// 写入行内凭据的行数（全局回落实体化）。
  int credentialsMaterialized = 0;

  /// 旧单地址键实体化成地址列表的一行。
  bool legacyUrlSeeded = false;

  /// 删掉了全局回落凭据键。
  bool fallbackTokenRetired = false;
}

/// 非空字符串（与 `HostAddressFacts` 读侧同口径：凭据 / 指纹不去空白，只判空串）。
String? _nonEmpty(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

String? _ownHostId(Map<String, Object?> row) {
  final Object? id = row['hostId'];
  if (id is! String) return null;
  final String trimmed = id.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// 老行 [candidate] 凭 host 一侧证据认得出的那台 host 的 hostId（见库文档第 1 条）；认不出或
/// 不唯一为 null。
String? _claimedHostId(
  Map<String, Object?> candidate,
  List<Map<String, Object?>> rows,
) {
  final String? fp = _nonEmpty(candidate['fingerprintSha256']);
  final String? credential = _nonEmpty(candidate['token']);
  final Set<String> matched = <String>{};
  for (final Map<String, Object?> row in rows) {
    final String? id = _ownHostId(row);
    if (id == null) continue;
    final String? rowFp = _nonEmpty(row['fingerprintSha256']);
    if (fp != null && rowFp != null) {
      if (certFingerprintEquals(fp, rowFp)) matched.add(id);
      continue;
    }
    if (credential != null && _nonEmpty(row['token']) == credential) {
      matched.add(id);
    }
  }
  return matched.length == 1 ? matched.single : null;
}

/// 全局键里存的是 base64 编码的凭据；解不开时按原文（与 app `SyncRepository` 读侧同一口径）。
String _decodeSecret(String encoded) {
  try {
    return utf8.decode(base64Decode(encoded));
  } on FormatException {
    return encoded;
  }
}

Future<String?> _readPref(FushiDatabase db, String key) async {
  final QueryRow? row = await db
      .customSelect(
        'SELECT value FROM preferences WHERE key = ?',
        variables: <Variable<Object>>[Variable<String>(key)],
      )
      .getSingleOrNull();
  return row?.read<String>('value');
}

/// 跑 v185 ⑤（见库文档）。须在调用方的事务里调。
Future<V185PairingReport> materializeInterconnectPairing(
  FushiDatabase db,
) async {
  final V185PairingReport report = V185PairingReport();
  final String? urlsRaw = await _readPref(db, kV185PairingUrlsPrefKey);
  final String? legacyUrl = await _readPref(db, kV185PairingLegacyUrlPrefKey);
  final String? tokenRaw = await _readPref(
    db,
    kV185PairingFallbackTokenPrefKey,
  );

  final List<Map<String, Object?>> rows;
  if (urlsRaw != null) {
    final List<Map<String, Object?>>? parsed = _parseRows(urlsRaw);
    if (parsed == null) {
      report.unreadable = true;
      return report;
    }
    rows = parsed;
  } else if (legacyUrl != null && legacyUrl.isNotEmpty) {
    rows = <Map<String, Object?>>[
      <String, Object?>{'url': legacyUrl},
    ];
    report.legacyUrlSeeded = true;
  } else {
    rows = <Map<String, Object?>>[];
  }

  bool changed = report.legacyUrlSeeded;
  // 1. 认领 → hostId（只看写入前的行内事实）。
  final List<String?> claims = <String?>[
    for (final Map<String, Object?> row in rows)
      _ownHostId(row) == null ? _claimedHostId(row, rows) : null,
  ];
  for (int i = 0; i < rows.length; i++) {
    final String? claimed = claims[i];
    if (claimed == null) continue;
    rows[i]['hostId'] = claimed;
    report.hostIdsMaterialized++;
    changed = true;
  }
  // 2. 全局回落 → 行内凭据。
  final String? fallback = tokenRaw == null ? null : _decodeSecret(tokenRaw);
  if (fallback != null && fallback.isNotEmpty) {
    for (final Map<String, Object?> row in rows) {
      if (_nonEmpty(row['token']) != null) continue;
      row['token'] = fallback;
      report.credentialsMaterialized++;
      changed = true;
    }
  }

  if (changed) {
    await db.customStatement(
      'INSERT INTO preferences (key, value) VALUES (?, ?) '
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      <Object?>[kV185PairingUrlsPrefKey, jsonEncode(rows)],
    );
  }
  if (tokenRaw != null) {
    await db.customStatement('DELETE FROM preferences WHERE key = ?', <Object?>[
      kV185PairingFallbackTokenPrefKey,
    ]);
    report.fallbackTokenRetired = true;
  }
  if (legacyUrl != null) {
    await db.customStatement('DELETE FROM preferences WHERE key = ?', <Object?>[
      kV185PairingLegacyUrlPrefKey,
    ]);
  }
  return report;
}

List<Map<String, Object?>>? _parseRows(String raw) {
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return null;
  }
  if (decoded is! List) return null;
  final List<Map<String, Object?>> out = <Map<String, Object?>>[];
  for (final Object? e in decoded) {
    if (e is! Map) return null;
    out.add(<String, Object?>{
      for (final MapEntry<Object?, Object?> kv in e.entries)
        '${kv.key}': kv.value,
    });
  }
  return out;
}
