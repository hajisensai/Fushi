/// 互联 host 身份的唯一口径（批 3 B5，审计 interconnect-client/host-identity-recipes）。
///
/// 一台已配对 host 在本机的身份只看**每条配对地址行自己的事实**（v185 起；拍板台
/// `design-b5-host-repair-evidence` c、`pr4751a`），只有两种来源：
///
/// - [HostIdIdentity]：行上记着的 host 稳定设备 id（配对 / `/api/ping` / 地址集公布时
///   host 自报；或有 host 一侧证据的老地址被实体化写上的，见 [materializeHostClaims]）。
/// - [CredentialScopeIdentity]：确实学不到 hostId 的老条目（配对早于 host 公布 hostId 的
///   版本），按行内配对凭据归一台：凭据是那台 host 用 `Random.secure` 签发的随机值，另一台
///   host 不认。
///
/// 没有「借来的」事实：全局回落凭据已由 v185 实体化成行内凭据后删除，读侧不再回落；
/// 「凭指纹 / 凭据认得出是哪台」的认领不在读时临时算，而由配对列表唯一写口在写入事务里
/// 实体化成行上的 hostId（v185 对存量做一次）。于是同步、词典、基线、删除看到的是同一份
/// 行上事实：删除按行上 hostId 删一台，被证据认领的老地址随之一起删，没证据的失效别名仍
/// 可单删（`pr4751a`）。
///
/// 不自造 id。按 host 记账的状态只有一个规范键 [HostIdentity.key]：hostId，或凭据作用域
/// 里**字典序最小**的那条老地址的地址伪 id（与列表顺序无关；只有一条老地址的 host 升级
/// 前后键不变）。旧口径按「每条地址各自的伪 id」落库的键是这台 host 的**别名**
/// （[HostIdentityBook.legacyKeysOf]）；app 启动时与配对列表每次写入时在同一个库事务
/// 里把别名、前任键并进规范键（[hostKeyMerges]），读侧只认规范键。
///
/// 守卫（`fushi/test/sync/host_identity_guard_test.dart`）：配对地址行上记的 hostId
/// （`FushiClientUrl.hostId` / [HostAddressFacts.hostId]）只许本文件、序列化与地址行
/// 机制（选路 / 学习合并 / 地址归属闸）读来比较或判空；别处判「是哪台 host」一律经
/// [HostIdentity.of]（[HostIdentityBook]），判「这行带没带 hostId」经
/// [HostIdentity.ownHostIdOf]。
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

  /// 这条地址的配对凭据；null / 空 = 这条地址没有凭据（用不了，等配对）。
  String? get token;
}

/// [row] 的配对凭据（行内凭据；空串当没有）。
String? hostAddressCredential(HostAddressFacts row) {
  final String? own = row.token;
  return (own != null && own.isNotEmpty) ? own : null;
}

/// host 一侧的证据：这次签发新凭据的 host，正是本机旧凭据 [previousCredential] 的签发者
/// （配对时取得：新 host 回执旧凭据挑战应答，或老 host 在签发前接受了旧凭据的一次带鉴权
/// 请求；`FushiPairV2Success.previousCredentialProven`）。
@immutable
final class IssuedCredentialEvidence {
  const IssuedCredentialEvidence(this.previousCredential);

  /// 被证明的那份旧凭据（锚点写入前的行内凭据）。
  final String previousCredential;
}

/// 一次签发的结果：改写后的行，与因 host 证据而并入的写入前凭据作用域
/// （[hostKeyMerges] 的 `proven`：它们的凭据都换了，「凭据没变」这一条证据不再成立，
/// 由这份证据代替）。
@immutable
final class HostCredentialIssue<T extends HostAddressFacts> {
  const HostCredentialIssue(this.rows, {required this.provenScopes});

  final List<T> rows;
  final Set<CredentialScopeIdentity> provenScopes;
}

/// 链接配对时 host 给本机签发了新凭据 [credential]：算出每一行此后的凭据（与 hostId）。
///
/// [before] 是写入前的那本账；[rows] 是已改写完行标签（地址归属闸让锚点脱离旧 host、
/// 锚点补标 hostId）的行，与 `before.rows` 下标一一对应。[anchor] 是配对用的那一行在
/// [rows] 里的下标（不在列表里 → null，什么都不改）。
///
/// **与锚点是同一台 host 的全部行**换成行内 [credential]（host 按设备只认一份凭据，重新
/// 配对即作废旧的，53NT7G_tSO）。「同一台」只认 host 一侧的证据：
///
/// - host 这次自报的 hostId（[reportedHostId]）：锚点写入后行上记着 hostId H → 行上记着
///   H 的行；锚点写入前就记着 [reportedHostId]（[anchorDetached] 为 false）→ 那台的全部
///   成员（host 自己证实了它）。
/// - [evidence]：锚点写入前属于凭据作用域 S（[CredentialScopeIdentity]），且 host 证明了
///   自己是 S 的签发者（证据里的旧凭据恰是锚点写入前的行内凭据）→ S 的全部老地址：一起
///   换上新凭据，锚点写入后记着 hostId 时一并写上它（认领实体化，`pr4751a`），S 计入
///   [HostCredentialIssue.provenScopes]，它名下按 host 记账的状态与基线槽随之并进这台。
///
/// 没有证据时锚点写入前的凭据作用域**不算**：本机数据里没有任何一项能说明此刻在锚点 URL
/// 上应答的还是那份凭据的签发者。行内凭据只说明这条地址**当初**连的是它（DHCP 改分给别的
/// 机器后照样带着，BUG-4434 取舍 T6「URL 不是 host 身份」）；凭它并组，新 host 的凭据就会
/// 发给老 host 的其余地址（在老 host 上 401），老 host 名下的状态与基线槽整体并给新 host。
/// 证据取不到（锚点不可达、host 不认旧凭据）时其余老地址保留旧凭据，用户对它们各重配一次
/// 即恢复，状态不丢（BUG-5758）。
///
/// 没有要改的行 → `rows` 原样（同一个实例）。[rewrite] 造一份行内凭据为 `credential`、
/// `hostId` 非 null 时行上 hostId 为它的行（app 的 `FushiClientUrl.copyWith`）。
HostCredentialIssue<T> issueHostCredential<T extends HostAddressFacts>(
  HostIdentityBook<T> before,
  List<T> rows, {
  required int? anchor,
  required String credential,
  required String? reportedHostId,
  required bool anchorDetached,
  required IssuedCredentialEvidence? evidence,
  required T Function(T row, {required String credential, String? hostId})
  rewrite,
}) {
  if (rows.length != before.rows.length) {
    throw ArgumentError.value(
      rows.length,
      'rows',
      'must be index-aligned with before.rows (${before.rows.length})',
    );
  }
  if (anchor == null) {
    return HostCredentialIssue<T>(
      rows,
      provenScopes: const <CredentialScopeIdentity>{},
    );
  }
  final Set<int> sameHost = <int>{anchor};
  final Set<int> stamp = <int>{};
  final Set<CredentialScopeIdentity> proven = <CredentialScopeIdentity>{};
  final String? anchorHostId = _ownHostIdOf(rows[anchor]);
  final String? reported = reportedHostId?.trim();
  final HostIdentity? anchorWas = anchorDetached
      ? null
      : before.identityOf(before.rows[anchor]);
  final Set<String> hostIds = <String>{?anchorHostId};
  if (reported != null &&
      reported.isNotEmpty &&
      anchorWas is HostIdIdentity &&
      anchorWas.hostId == reported) {
    hostIds.add(reported);
  }
  for (int i = 0; i < rows.length; i++) {
    final String? own = _ownHostIdOf(rows[i]);
    final String? was = _ownHostIdOf(before.rows[i]);
    if ((own != null && hostIds.contains(own)) ||
        (was != null && hostIds.contains(was))) {
      sameHost.add(i);
    }
  }
  if (evidence != null &&
      anchorWas is CredentialScopeIdentity &&
      before.credentialOf(before.rows[anchor]) == evidence.previousCredential) {
    proven.add(anchorWas);
    for (int i = 0; i < rows.length; i++) {
      if (before.identityOf(before.rows[i]) != anchorWas) continue;
      sameHost.add(i);
      if (anchorHostId != null && _ownHostIdOf(rows[i]) == null) stamp.add(i);
    }
  }
  bool changed = false;
  final List<T> out = <T>[];
  for (int i = 0; i < rows.length; i++) {
    final T row = rows[i];
    if (!sameHost.contains(i) ||
        (row.token == credential && !stamp.contains(i))) {
      out.add(row);
      continue;
    }
    changed = true;
    out.add(
      rewrite(
        row,
        credential: credential,
        hostId: stamp.contains(i) ? anchorHostId : null,
      ),
    );
  }
  return HostCredentialIssue<T>(changed ? out : rows, provenScopes: proven);
}

/// 认领实体化（`pr4751a`；v185 对存量做过同一件事）：没记 hostId 的行，与**恰好一台**
/// 带 hostId 的 host 有 host 一侧的证据时，把那个 hostId 写到行上。证据 = 两边都钉了证书
/// 指纹时指纹相等（指纹 = host 私钥；不等就不再看凭据），否则两边的行内凭据相等（凭据是
/// 那台 host 签发的随机值）。与多台都对得上（来源不可考）不认领。所有认领按写入前的同一批
/// 行一次算出，不因先写上的 hostId 连锁认领。
///
/// 配对列表唯一写口每次写入都在同一事务里跑它：读侧（[HostIdentity.of]）因此只看行上
/// hostId，删除按行上 hostId 删一台时，被证据认领的老地址随之一起删。没有要写的行 →
/// [rows] 原样（同一个实例）。
List<T> materializeHostClaims<T extends HostAddressFacts>(
  List<T> rows, {
  required T Function(T row, String hostId) withHostId,
}) {
  final List<String?> claims = <String?>[
    for (final T row in rows)
      _ownHostIdOf(row) == null ? _claimedHostIdOf(row, rows) : null,
  ];
  if (!claims.any((String? c) => c != null)) return rows;
  return <T>[
    for (int i = 0; i < rows.length; i++)
      if (claims[i] case final String id) withHostId(rows[i], id) else rows[i],
  ];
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
  /// [addressKey] 是这台 host 的规范地址伪 id（[addressKeyOf]，见 [of] 第 2 条）。
  factory HostIdentity.credentialScope({
    required String credential,
    required String addressKey,
  }) => CredentialScopeIdentity._(
    credentialTag: credentialTagOf(credential),
    addressKey: addressKey,
  );

  /// 候选 [candidate] 在 [candidates]（本机全部配对地址行）里的身份，只看行上事实：
  ///
  /// 1. 行上记着 hostId → 它。
  /// 2. 没有 hostId、有行内凭据 → 凭据作用域；它的 [key] 取同一份凭据、同样没有 hostId
  ///    的老地址里地址伪 id 字典序最小的那一条（同一台 host 的多条老地址归一个键，与列表
  ///    顺序无关）。
  /// 3. 连凭据都没有（这条地址用不了）→ null。
  static HostIdentity? of(
    HostAddressFacts candidate,
    Iterable<HostAddressFacts> candidates,
  ) {
    final String? own = _ownHostIdOf(candidate);
    if (own != null) return HostIdentity.hostId(own);
    final String? credential = hostAddressCredential(candidate);
    if (credential == null) return null;
    String key = addressKeyOf(candidate.url);
    for (final HostAddressFacts c in candidates) {
      if (_ownHostIdOf(c) != null) continue;
      if (hostAddressCredential(c) != credential) continue;
      final String other = addressKeyOf(c.url);
      if (other.compareTo(key) < 0) key = other;
    }
    return HostIdentity.credentialScope(
      credential: credential,
      addressKey: key,
    );
  }

  /// 行上自己记着的 hostId（去首尾空白；空串当没有）：判「这条地址带没带 hostId」的
  /// 唯一写法（守卫禁止别处写 `.hostId == null`）。
  static String? ownHostIdOf(HostAddressFacts row) => _ownHostIdOf(row);

  /// 凭据作用域的基线标签（凭据的截断哈希，[syncRemoteTag]）。
  static String credentialTagOf(String credential) =>
      syncRemoteTag('fushiServer-credential\n$credential');

  /// 地址伪 id：去掉首尾空白与结尾 `/` 的地址。[CredentialScopeIdentity.key] 与旧口径
  /// 别名（[HostIdentityBook.legacyKeysOf]）用。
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

  /// 这台 host 的老地址里字典序最小的地址伪 id（[HostIdentity.addressKeyOf]）。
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

/// 老条目 [candidate] 凭 host 一侧证据（指纹 / 行内凭据）认得出的那台 host 的 hostId；
/// 认不出或不唯一 → null（[materializeHostClaims]）。
String? _claimedHostIdOf(
  HostAddressFacts candidate,
  Iterable<HostAddressFacts> candidates,
) {
  final String? fp = candidate.fingerprintSha256;
  final String? credential = hostAddressCredential(candidate);
  final Set<String> matched = <String>{};
  for (final HostAddressFacts c in candidates) {
    final String? id = _ownHostIdOf(c);
    if (id == null) continue;
    final String? cFp = c.fingerprintSha256;
    if (fp != null && fp.isNotEmpty && cFp != null && cFp.isNotEmpty) {
      if (fingerprintEquals(fp, cFp)) matched.add(id);
      continue;
    }
    if (credential != null && hostAddressCredential(c) == credential) {
      matched.add(id);
    }
  }
  return matched.length == 1 ? matched.single : null;
}

/// 本机全部配对地址行：按 [HostIdentity.of] 给每行定身份的一本账。
///
/// 读一次配对列表就建一本，同一批行里所有身份判定都从它出，不在调用方各自拼口径。
final class HostIdentityBook<T extends HostAddressFacts> {
  HostIdentityBook(Iterable<T> rows) : rows = List<T>.unmodifiable(rows);

  final List<T> rows;

  /// [row] 的身份（[HostIdentity.of]）。
  HostIdentity? identityOf(HostAddressFacts row) => HostIdentity.of(row, rows);

  /// [row] 的配对凭据（[hostAddressCredential]）。
  String? credentialOf(HostAddressFacts row) => hostAddressCredential(row);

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

  /// [identity] 名下按旧口径（每条地址各自的身份）落库过的键：每条没有 hostId 的成员
  /// 行的地址原样与它的地址伪 id（[HostIdentity.addressKeyOf]；远端书来源 / 有声书版本
  /// 记录当年记的是所连地址原样，词典目录 / 配置快照记的是地址伪 id）。不含 [identity]
  /// 自己的规范键。
  Set<String> legacyKeysOf(HostIdentity identity) => <String>{
    for (final T row in membersOf(identity))
      if (_ownHostIdOf(row) == null) ...<String>[
        row.url,
        HostIdentity.addressKeyOf(row.url),
      ],
  }..remove(identity.key);

  /// 把一个按 host 记账的键 [key] 规范到这本账里的规范键：写入方在会话开头拿到键、
  /// 隔了网络往返才落库，期间配对写口可能已把它并进别的键（`host_keyed_state.dart`
  /// 的读-改-写入口在库事务里用它核对）。
  ///
  /// 1. [key] 就是某台现存 host 的规范键 → 原样。
  /// 2. [key] 是某一台 host 的别名（[legacyKeysOf]，没有 hostId 的老地址的旧口径键）
  ///    → 那台的规范键。
  /// 3. [key] 是某条地址学到 / 被实体化 hostId **之前**的地址伪 id（那条地址此刻行上记着
  ///    hostId）→ 那条地址现在的身份；对上的地址落在多台上 → 来源不可考。
  /// 4. 都对不上（host 被忘记、凭据换了导致旧作用域整体消失且来源不可考）→ null：
  ///    调用方放弃这一次写入，不在一个已不存在的键名下造孤儿。
  String? canonicalKeyOf(String key) {
    final List<HostIdentity> live = hosts;
    for (final HostIdentity h in live) {
      if (h.key == key) return key;
    }
    final Set<String> aliasOf = <String>{
      for (final HostIdentity h in live)
        if (legacyKeysOf(h).contains(key)) h.key,
    };
    if (aliasOf.length == 1) return aliasOf.single;
    if (aliasOf.length > 1) return null;
    final Set<String> landed = <String>{
      for (final T row in rows)
        if (row.url == key || HostIdentity.addressKeyOf(row.url) == key)
          if (identityOf(row) case final HostIdentity id) id.key,
    };
    return landed.length == 1 ? landed.single : null;
  }

  /// [identity] 是 hostId 时，同一台 host 的各行所用凭据的凭据作用域标签：这些行学到
  /// hostId 之前（或被实体化 hostId 之前）写下的基线就在这些槽里，由 [hostKeyMerges]
  /// 并入 hostId 槽。凭据作用域本身没有前任。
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

/// 一次键归并：把 [keys]（别名 / 前任规范键）名下按 host 记账的状态并进 [into] 的
/// 规范键，把 [baselineTags]（前任基线标签）名下的基线槽并进 [into] 的基线槽。
@immutable
final class HostKeyMerge {
  const HostKeyMerge({
    required this.into,
    required this.keys,
    required this.baselineTags,
  });

  final HostIdentity into;

  /// 要并进 `into.key` 的旧键（不含任何一台现存 host 的规范键）。
  final Set<String> keys;

  /// 要并进 `into.baselineTag` 的旧基线标签（不含任何一台现存 host 的标签）。
  final Set<String> baselineTags;

  @override
  String toString() => 'HostKeyMerge($into <- $keys, $baselineTags)';
}

/// 配对列表此刻（[after]）要做的全部键归并。[before] 是这次写入之前的那本账（启动时
/// 没有写入，传 null）。幂等：旧键名下没有行时，各存储的归并是空操作。
///
/// - **别名**：每台 host 的老地址（没有 hostId 的行）各自的旧口径键
///   （[HostIdentityBook.legacyKeysOf]），以及 [aliases] 里点名的额外别名（v185 把认领
///   实体化成行上 hostId 的老地址：它们升级前按地址伪 id 记账，实体化之后已不在
///   「没有 hostId 的行」里，由调用方按行上标记交来，见 app `FushiClientUrl.aliasMergePending`）。
/// - **前任基线槽**：hostId 那台 host 各行所用凭据的凭据作用域标签
///   （[HostIdentityBook.predecessorBaselineTags]）。
/// - **前任规范键**（只在有 [before] 时）：写入前的某个凭据作用域 B——
///   - 写入后仍在（同一份凭据），规范键却变了（字典序最小的那条老地址被删 / 新加了更
///     小的）→ 旧键并进新键；
///   - 写入后不在了，它的地址行（按 URL 对齐）写入后全落在**同一台** host A 上，且有
///     host 一侧的证据说明「B 就是 A」→ B 的键、别名与基线标签并进 A。证据是：至少有一行
///     **凭据没变**落到 A（同一份凭据学到 / 被实体化 A 的 hostId：凭据是那台 host 签发的
///     随机值），或 B 在 [proven] 里（签发新凭据的 host 证明了自己是 B 的凭据的签发者，
///     [issueHostCredential]）。只靠 URL 对齐、凭据却换了又没有证据（可能已是另一台机器）
///     不算，不并：首轮判冲突，不丢数据，也不把别的 host 的状态并进来（BUG-4434 取舍 T6
///     「URL 不是 host 身份」）；签发凭据与状态按同一个判定走。落在多台上 → 来源不可考，
///     不并。hostId 身份消失不并（地址改归另一台 host 是换了机器）。
///
/// 任何一台现存 host 的规范键 / 基线标签都不会被当成旧键并走。
List<HostKeyMerge> hostKeyMerges<T extends HostAddressFacts>(
  HostIdentityBook<T> after, {
  HostIdentityBook<T>? before,
  Set<CredentialScopeIdentity> proven = const <CredentialScopeIdentity>{},
  Map<HostIdentity, Set<String>> aliases = const <HostIdentity, Set<String>>{},
}) {
  final List<HostIdentity> hosts = after.hosts;
  final Set<String> liveKeys = <String>{
    for (final HostIdentity h in hosts) h.key,
  };
  final Set<String> liveTags = <String>{
    for (final HostIdentity h in hosts) h.baselineTag,
  };
  final Map<HostIdentity, Set<String>> keys = <HostIdentity, Set<String>>{
    for (final HostIdentity h in hosts)
      h: <String>{...after.legacyKeysOf(h), ...?aliases[h]},
  };
  final Map<HostIdentity, Set<String>> tags = <HostIdentity, Set<String>>{
    for (final HostIdentity h in hosts)
      h: after.predecessorBaselineTags(h).toSet(),
  };
  if (before != null) {
    final Map<String, T> afterByUrl = <String, T>{
      for (final T row in after.rows) row.url: row,
    };
    for (final HostIdentity was in before.hosts) {
      if (was is! CredentialScopeIdentity) continue;
      final Set<String> wasKeys = <String>{
        was.key,
        ...before.legacyKeysOf(was),
      };
      final Set<String>? still = keys[was];
      if (still != null) {
        // 同一份凭据仍在：只可能是规范键换了。
        still.addAll(wasKeys);
        continue;
      }
      final Set<HostIdentity> landed = <HostIdentity>{};
      final Set<HostIdentity> sameCredential = <HostIdentity>{};
      for (final T row in before.membersOf(was)) {
        final T? now = afterByUrl[row.url];
        if (now == null) continue;
        final HostIdentity? id = after.identityOf(now);
        if (id == null) continue;
        landed.add(id);
        if (after.credentialOf(now) == before.credentialOf(row)) {
          sameCredential.add(id);
        }
      }
      if (landed.length != 1) continue;
      if (!proven.contains(was) && !sameCredential.contains(landed.single)) {
        continue;
      }
      keys[landed.single]!.addAll(wasKeys);
      tags[landed.single]!.add(was.baselineTag);
    }
  }
  final List<HostKeyMerge> out = <HostKeyMerge>[];
  for (final HostIdentity h in hosts) {
    final Set<String> k = keys[h]!.difference(liveKeys);
    final Set<String> t = tags[h]!.difference(liveTags);
    if (k.isEmpty && t.isEmpty) continue;
    out.add(HostKeyMerge(into: h, keys: k, baselineTags: t));
  }
  return out;
}
