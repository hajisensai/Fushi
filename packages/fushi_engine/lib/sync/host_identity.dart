/// 互联 host 身份的唯一口径（批 3 B5，审计 interconnect-client/host-identity-recipes）。
///
/// 一台已配对 host 在本机的身份只有两种来源：
///
/// - [HostIdIdentity]：host 自报的稳定设备 id（配对 / `/api/ping` / 地址集公布）。地址
///   行自己带着它，或这条老地址（没有 hostId）凭证书指纹 / 配对凭据认得出是哪台带
///   hostId 的 host（[HostIdentity.of] 的认领判据）。
/// - [CredentialScopeIdentity]：确实学不到 hostId 的老条目（配对早于 host 公布 hostId 的
///   版本），按它实际使用的配对凭据归一台：凭据是那台 host 用 `Random.secure` 签发的
///   随机值，另一台 host 不认。
///
/// 不自造 id。已经按旧口径落库的键（词典目录行与配置快照按「地址伪 id」、基线按凭据
/// 哈希）不重写，只在读时归一：凭据作用域的 [HostIdentity.key] 就是那台 host 第一条
/// 老地址的地址伪 id，[HostIdentity.baselineTag] 就是凭据哈希标签；等这台 host 第一次
/// 报出真实 hostId，由 app 的领养事务把这些键一次搬到 hostId 名下。
///
/// 守卫（`fushi/test/sync/host_identity_guard_test.dart`）：`hostId ??`（`copyWith` 的
/// `hostId ?? this.hostId` 除外）与 `.hostId == null` 只许出现在本文件，别处判身份一律经
/// [HostIdentity.of]，判「这行带没带 hostId」经 [HostIdentity.ownHostIdOf]。
library;

import 'package:fushi_engine/sync/sync_channel_scope.dart' show syncRemoteTag;
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart'
    show fingerprintEquals;
import 'package:meta/meta.dart';

/// 一条配对地址行里判定身份要用到的事实（app 的 `FushiClientUrl` 实现它）。
abstract interface class HostAddressFacts {
  /// 地址（老条目的地址伪 id 由它规整而来）。
  String get url;

  /// 行上记的 hostId；没有为 null 或空串。
  String? get hostId;

  /// https 钉扎的证书指纹；明文地址为 null。
  String? get fingerprintSha256;

  /// 这条地址专属的配对凭据；null / 空 = 回落全局凭据。
  String? get token;
}

/// [row] 实际使用的配对凭据：行内凭据优先，空时回落 [fallbackToken]；都空 → null。
String? hostAddressCredential(HostAddressFacts row, String? fallbackToken) {
  final String? own = row.token;
  if (own != null && own.isNotEmpty) return own;
  if (fallbackToken != null && fallbackToken.isNotEmpty) return fallbackToken;
  return null;
}

/// 行上记的 hostId（空串当没有）。
String? _ownHostIdOf(HostAddressFacts row) {
  final String? id = row.hostId?.trim();
  return (id == null || id.isEmpty) ? null : id;
}

/// 一台已配对 host 的身份。见库注释。
@immutable
sealed class HostIdentity {
  const HostIdentity();

  /// host 自报的稳定设备 id。
  const factory HostIdentity.hostId(String hostId) = HostIdIdentity;

  /// 学不到 hostId 的老条目：凭据作用域。[credential] 只经哈希进内存，不存明文；
  /// [addressKey] 是这台 host 的地址伪 id（[addressKeyOf]），旧口径落库的词典 / 配置
  /// 键就是它。
  factory HostIdentity.credentialScope({
    required String credential,
    required String addressKey,
  }) => CredentialScopeIdentity._(
    credentialTag: credentialTagOf(credential),
    addressKey: addressKey,
  );

  /// 候选 [candidate] 在 [candidates]（本机全部配对地址行）里的身份：
  ///
  /// 1. 行上记着 hostId → 它。
  /// 2. 老条目（没有 hostId）认得出是哪台带 hostId 的 host → 那台的 hostId。判据只用
  ///    本机已存的配对事实，不发请求：两边都钉了证书指纹 → 指纹相等才是同一台（指纹
  ///    = host 私钥），不等就不再看凭据；否则实际使用的凭据相等 → 同一台。认领到的
  ///    hostId 必须唯一，与多台都对得上（来源不可考）→ 不认领。
  /// 3. 认不出 → 凭据作用域；它的 [key] 取同一份凭据的老地址里在 [candidates] 中排最前
  ///    的那一条的地址伪 id（同一台 host 的多条老地址归一个键）。
  /// 4. 连凭据都没有（这条地址用不了）→ null。
  static HostIdentity? of(
    HostAddressFacts candidate,
    Iterable<HostAddressFacts> candidates, {
    required String? fallbackToken,
  }) {
    final String? own = _ownHostIdOf(candidate);
    if (own != null) return HostIdentity.hostId(own);
    final String? claimed = _claimedHostIdOf(
      candidate,
      candidates,
      fallbackToken,
    );
    if (claimed != null) return HostIdentity.hostId(claimed);
    final String? credential = hostAddressCredential(candidate, fallbackToken);
    if (credential == null) return null;
    HostAddressFacts first = candidate;
    for (final HostAddressFacts c in candidates) {
      if (_ownHostIdOf(c) != null) continue;
      if (hostAddressCredential(c, fallbackToken) != credential) continue;
      if (_claimedHostIdOf(c, candidates, fallbackToken) != null) continue;
      first = c;
      break;
    }
    return HostIdentity.credentialScope(
      credential: credential,
      addressKey: addressKeyOf(first.url),
    );
  }

  /// 行上自己记着的 hostId（去首尾空白；空串当没有）。只看这一行，不认领：判「这条
  /// 地址带没带 hostId」的唯一写法（守卫禁止别处写 `.hostId == null`）。
  static String? ownHostIdOf(HostAddressFacts row) => _ownHostIdOf(row);

  /// 凭据作用域的基线标签（凭据的截断哈希，[syncRemoteTag]）。
  static String credentialTagOf(String credential) =>
      syncRemoteTag('fushiServer-credential\n$credential');

  /// 地址伪 id：去掉首尾空白与结尾 `/` 的地址。只给 [CredentialScopeIdentity.key] 用。
  static String addressKeyOf(String url) {
    final String trimmed = url.trim();
    return trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
  }

  /// [key] 是不是地址伪 id（凭据作用域的键）。它是服务器地址，配置导出时必须剔掉；
  /// 真 hostId 是不透明的设备 id，照常导出。
  static bool isAddressDerivedKey(String key) => key.contains('://');

  /// 词典目录行、配置快照、复习目录、来源共享账本、会话身份等**按 host 记账**的键。
  String get key;

  /// `sync_baselines` 的远端标签（[syncRemoteTag]，存储维度 `<逻辑维度>@<tag>`）。
  String get baselineTag;
}

/// host 自报的稳定设备 id。
final class HostIdIdentity extends HostIdentity {
  const HostIdIdentity(this.hostId);

  final String hostId;

  @override
  String get key => hostId;

  @override
  String get baselineTag => syncRemoteTag('fushiServer\n$hostId');

  @override
  bool operator ==(Object other) =>
      other is HostIdIdentity && other.hostId == hostId;

  @override
  int get hashCode => Object.hash(HostIdIdentity, hostId);

  @override
  String toString() => 'host:$hostId';
}

/// 学不到 hostId 的老条目：按配对凭据归一台。相等只看凭据（同一份凭据 = 同一台）。
final class CredentialScopeIdentity extends HostIdentity {
  const CredentialScopeIdentity._({
    required this.credentialTag,
    required this.addressKey,
  });

  /// 凭据的截断哈希（[HostIdentity.credentialTagOf]）。
  final String credentialTag;

  /// 这台 host 第一条老地址的地址伪 id（[HostIdentity.addressKeyOf]）。
  final String addressKey;

  @override
  String get key => addressKey;

  @override
  String get baselineTag => credentialTag;

  @override
  bool operator ==(Object other) =>
      other is CredentialScopeIdentity && other.credentialTag == credentialTag;

  @override
  int get hashCode => Object.hash(CredentialScopeIdentity, credentialTag);

  @override
  String toString() => 'credential:$credentialTag';
}

/// 老条目 [candidate] 凭指纹 / 凭据认得出的那台 host 的 hostId；认不出或不唯一 → null。
String? _claimedHostIdOf(
  HostAddressFacts candidate,
  Iterable<HostAddressFacts> candidates,
  String? fallbackToken,
) {
  final String? fp = candidate.fingerprintSha256;
  final String? credential = hostAddressCredential(candidate, fallbackToken);
  final Set<String> matched = <String>{};
  for (final HostAddressFacts c in candidates) {
    final String? id = _ownHostIdOf(c);
    if (id == null) continue;
    final String? cFp = c.fingerprintSha256;
    if (fp != null && fp.isNotEmpty && cFp != null && cFp.isNotEmpty) {
      if (fingerprintEquals(fp, cFp)) matched.add(id);
      continue;
    }
    if (credential != null &&
        hostAddressCredential(c, fallbackToken) == credential) {
      matched.add(id);
    }
  }
  return matched.length == 1 ? matched.single : null;
}

/// 本机全部配对地址行 + 全局凭据：按 [HostIdentity.of] 给每行定身份的一本账。
///
/// 读一次配对列表就建一本，同一批行里所有身份判定都从它出，不在调用方各自拼口径。
final class HostIdentityBook<T extends HostAddressFacts> {
  HostIdentityBook(Iterable<T> rows, {required this.fallbackToken})
    : rows = List<T>.unmodifiable(rows);

  final List<T> rows;

  /// 全局配对凭据（行内凭据为空时用它）。
  final String? fallbackToken;

  /// [row] 的身份（[HostIdentity.of]）。
  HostIdentity? identityOf(HostAddressFacts row) =>
      HostIdentity.of(row, rows, fallbackToken: fallbackToken);

  /// [row] 实际使用的配对凭据。
  String? credentialOf(HostAddressFacts row) =>
      hostAddressCredential(row, fallbackToken);

  /// 属于 [identity] 的行（保持原顺序）。
  List<T> membersOf(HostIdentity identity) => <T>[
    for (final T row in rows)
      if (identityOf(row) == identity) row,
  ];

  /// 各行身份去重后的集合（按首次出现的顺序）。认不出身份的行跳过。
  List<HostIdentity> get hosts {
    final Set<HostIdentity> out = <HostIdentity>{};
    for (final T row in rows) {
      final HostIdentity? id = identityOf(row);
      if (id != null) out.add(id);
    }
    return out.toList(growable: false);
  }

  /// [identity] 是 hostId 时，同一台 host 的各行所用凭据的凭据作用域标签：这些行学到
  /// hostId 之前（或认领到它之前）写下的基线就在这些槽里，读时并入 hostId 槽。
  /// 凭据作用域本身没有前任。
  List<String> predecessorBaselineTags(HostIdentity identity) {
    if (identity is! HostIdIdentity) return const <String>[];
    final Set<String> out = <String>{};
    for (final T row in membersOf(identity)) {
      final String? credential = credentialOf(row);
      if (credential != null) out.add(HostIdentity.credentialTagOf(credential));
    }
    return out.toList(growable: false);
  }
}

/// 一次配对列表写入里**从凭据作用域变成 hostId** 的身份：[before] / [after] 是写入前后
/// 的两本账，按地址对齐。同一对（旧身份 → hostId）只出一次。领养事务按它搬键。
List<({CredentialScopeIdentity from, HostIdIdentity to})> hostIdentityAdoptions(
  HostIdentityBook<HostAddressFacts> before,
  HostIdentityBook<HostAddressFacts> after,
) {
  final Map<String, HostAddressFacts> afterByUrl = <String, HostAddressFacts>{
    for (final HostAddressFacts row in after.rows) row.url: row,
  };
  final Set<CredentialScopeIdentity> seen = <CredentialScopeIdentity>{};
  final List<({CredentialScopeIdentity from, HostIdIdentity to})> out =
      <({CredentialScopeIdentity from, HostIdIdentity to})>[];
  for (final HostAddressFacts row in before.rows) {
    final HostIdentity? was = before.identityOf(row);
    if (was is! CredentialScopeIdentity || seen.contains(was)) continue;
    final HostAddressFacts? now = afterByUrl[row.url];
    if (now == null) continue;
    final HostIdentity? becomes = after.identityOf(now);
    if (becomes is! HostIdIdentity) continue;
    seen.add(was);
    out.add((from: was, to: becomes));
  }
  return out;
}
