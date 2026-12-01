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

/// [issueHostCredential] 的结果。
@immutable
final class HostCredentialIssue<T extends HostAddressFacts> {
  const HostCredentialIssue(this.rows, {this.reissued});

  /// 签发后的配对地址行；没有要改的行时就是传入的那个实例。
  final List<T> rows;

  /// 锚点写入前的身份——这次签发认定它就是锚点此后所在的那台 host，把它的全部行换上了
  /// 新凭据（[issueHostCredential] 第 1 条第二款）。[hostKeyMerges] 的 `reissued` 收它：
  /// 这台 host 的凭据因重新配对而换掉、旧凭据作用域随之消失时，它名下的状态照样并进
  /// 新身份，不因「凭据变了」被当成没有身份证据。没有锚点 / 锚点刚脱离旧 host → null。
  final HostIdentity? reissued;
}

/// 链接配对时 host 给本机签发了新凭据 [credential]（全局键随之改成它）：算出每一行此后
/// 的凭据（[HostCredentialIssue.rows]）。
///
/// [before] 是写入前的那本账（行 + 旧全局凭据）；[rows] 是已改写完行标签（地址归属闸
/// 让锚点脱离旧 host、锚点补标 hostId）的行，与 `before.rows` 下标一一对应。[anchor] 是
/// 配对用的那一行在 [rows] 里的下标（不在列表里 → null，只做下面第 2 条）。
///
/// 1. **与锚点是同一台 host 的全部行**换成行内 [credential]（host 按设备只认一份凭据，
///    重新配对即作废旧的，53NT7G_tSO）。「同一台」看写入前的身份账，不看裸 hostId 相等：
///    - 锚点写入后行上记着 hostId H → 行上记着 H 的行，以及写入前被认领成 H 的老行
///      （凭指纹 / 凭据相等，[HostIdentity.of] 第 2 条；手补的 DDNS 地址、BUG-1550
///      之前没有 hostId、靠全局键鉴权的行）。
///    - 锚点写入前的身份（[anchorDetached] 为 false 时）的全部成员，前提是锚点自己
///      证得了这个身份：锚点行上记着 hostId 或带着行内凭据（host 签发给这条地址的）——
///      身份是 hostId 时还要与 [reportedHostId]（host 这次自报的）一致；锚点只是借用
///      全局回落凭据的，只有被认领到的 hostId 恰是 [reportedHostId] 才算（host 自己证实）。
///      借用全局凭据**不是**锚点身份的证据：配对前先记下的新地址同样借着它，与老 host
///      的行落在同一个作用域里，凭它并组就会把新 host 的凭据发给老 host（老 host 401、
///      状态并过去）。锚点刚经地址归属闸脱离旧 host → 那台的行不算。
/// 2. **其余行**：行内凭据为空、靠旧全局凭据鉴权的，实体化为行内旧凭据。全局回落凭据
///    只表示「最近一次配对的凭据」，不是 host 身份的证据：另一台 host 的老行若跟着它漂到
///    [credential]，就会按凭据相等被认领成刚配对的那台（[HostIdentity.of] 第 2 条），把
///    那台的按 host 记账的状态并过去，鉴权也随之 401。
///
/// 结果：配对另一台 host 时老行的身份与鉴权都不变；重配同一台 host 时它的全部地址都换上
/// 新凭据，并继续归在这台 host 下，它名下的状态随之并进此后的身份
/// （[HostCredentialIssue.reissued]）。各行都只借全局凭据、谁也没有行内凭据的老配置
/// （BUG-1550 之前配对的）里经其中一条重配：这份数据与「先记下新 host 的地址再配对」
/// 一模一样，判不出其余老行是不是同一台，所以锚点归新身份，其余老行实体化旧凭据、仍按
/// 那份凭据归一台（它们的状态不丢，也不并给新身份）；根本解是退役全局回落凭据（拍板台）。
/// 没有要改的行 → [HostCredentialIssue.rows] 就是
/// [rows]（同一个实例）。[withCredential] 造一份行内凭据为给定值的行（app 的
/// `FushiClientUrl.copyWith`）。
HostCredentialIssue<T> issueHostCredential<T extends HostAddressFacts>(
  HostIdentityBook<T> before,
  List<T> rows, {
  required int? anchor,
  required String credential,
  required String? reportedHostId,
  required bool anchorDetached,
  required T Function(T row, String credential) withCredential,
}) {
  if (rows.length != before.rows.length) {
    throw ArgumentError.value(
      rows.length,
      'rows',
      'must be index-aligned with before.rows (${before.rows.length})',
    );
  }
  final Set<int> sameHost = <int>{};
  HostIdentity? reissued;
  if (anchor != null) {
    sameHost.add(anchor);
    final List<HostIdentity?> was = <HostIdentity?>[
      for (final T row in before.rows) before.identityOf(row),
    ];
    final String? anchorHostId = _ownHostIdOf(rows[anchor]);
    if (anchorHostId != null) {
      final HostIdentity host = HostIdentity.hostId(anchorHostId);
      for (int i = 0; i < rows.length; i++) {
        if (_ownHostIdOf(rows[i]) == anchorHostId || was[i] == host) {
          sameHost.add(i);
        }
      }
    }
    final HostIdentity? anchorWas = anchorDetached ? null : was[anchor];
    final T anchorBefore = before.rows[anchor];
    final String? anchorOwnToken = anchorBefore.token;
    final bool ownEvidence =
        _ownHostIdOf(anchorBefore) != null ||
        (anchorOwnToken != null && anchorOwnToken.isNotEmpty);
    final String? reported = reportedHostId?.trim();
    final bool hasReported = reported != null && reported.isNotEmpty;
    final bool wasSameHost = switch (anchorWas) {
      null => false,
      CredentialScopeIdentity() => ownEvidence,
      HostIdIdentity(:final String hostId) =>
        hasReported ? reported == hostId : ownEvidence,
    };
    if (wasSameHost) {
      reissued = anchorWas;
      for (int i = 0; i < rows.length; i++) {
        if (was[i] == anchorWas) sameHost.add(i);
      }
    }
  }
  final String? from = before.fallbackToken;
  final bool pin = from != null && from.isNotEmpty && from != credential;
  bool changed = false;
  final List<T> out = <T>[];
  for (int i = 0; i < rows.length; i++) {
    final T row = rows[i];
    final String? own = row.token;
    if (sameHost.contains(i)) {
      if (own == credential) {
        out.add(row);
      } else {
        changed = true;
        out.add(withCredential(row, credential));
      }
    } else if (pin && (own == null || own.isEmpty)) {
      changed = true;
      out.add(withCredential(row, from));
    } else {
      out.add(row);
    }
  }
  return HostCredentialIssue<T>(changed ? out : rows, reissued: reissued);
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
  /// [addressKey] 是这台 host 的规范地址伪 id（[addressKeyOf]，见 [of] 第 3 条）。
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
  /// 3. 认不出 → 凭据作用域；它的 [key] 取同一份凭据、同样认不出的老地址里地址伪 id
  ///    字典序最小的那一条（同一台 host 的多条老地址归一个键，与列表顺序无关）。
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
    String key = addressKeyOf(candidate.url);
    for (final HostAddressFacts c in candidates) {
      if (_ownHostIdOf(c) != null) continue;
      if (hostAddressCredential(c, fallbackToken) != credential) continue;
      if (_claimedHostIdOf(c, candidates, fallbackToken) != null) continue;
      final String other = addressKeyOf(c.url);
      if (other.compareTo(key) < 0) key = other;
    }
    return HostIdentity.credentialScope(
      credential: credential,
      addressKey: key,
    );
  }

  /// 行上自己记着的 hostId（去首尾空白；空串当没有）。只看这一行，不认领：判「这条
  /// 地址带没带 hostId」的唯一写法（守卫禁止别处写 `.hostId == null`）。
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
  /// 3. [key] 是某条地址学到 / 认领到 hostId **之前**的地址伪 id（那条地址此刻行上记着
  ///    hostId，或被认领到某台 hostId）→ 那条地址现在的身份；对上的地址落在多台上 →
  ///    来源不可考。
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
  /// hostId 之前（或认领到它之前）写下的基线就在这些槽里，由 [hostKeyMerges] 并入
  /// hostId 槽。凭据作用域本身没有前任。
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
///   （[HostIdentityBook.legacyKeysOf]），含被认领到某台 hostId 的老地址——升级前它们
///   就按地址伪 id 记账，升级当下就收编，不等「学到 hostId」那一刻。
/// - **前任基线槽**：hostId 那台 host 各行所用凭据的凭据作用域标签
///   （[HostIdentityBook.predecessorBaselineTags]）。
/// - **前任规范键**（只在有 [before] 时）：写入前的某个凭据作用域 B——
///   - 写入后仍在（同一份凭据），规范键却变了（字典序最小的那条老地址被删 / 新加了更
///     小的）→ 旧键并进新键；
///   - 写入后不在了，它的地址行（按 URL 对齐）写入后全落在**同一台** host A 上，且至少
///     有一行是**凭据没变**落到 A 的（同一份凭据学到 / 认领到 A 的 hostId：凭据是那台
///     host 签发的随机值，这才是「B 就是 A」的身份证据）→ B 的键、别名与基线标签并进 A。
///     只靠 URL 对齐、凭据却换了（可能已是另一台机器；全局凭据改了而老行回落到它）不算
///     证据，不并：首轮判冲突，不丢数据，也不把别的 host 的状态并进来（BUG-4434 取舍 T6
///     「URL 不是 host 身份」）。例外是 [reissued]：链接配对这一次签发已认定 B 就是锚点
///     此后所在的 host、把 B 的全部行换上了新凭据（[HostCredentialIssue.reissued]）——
///     凭据与状态按同一个判定走，不让行跟过去、状态留在一个已消失的键名下。落在多台上
///     → 来源不可考，不并。
///     hostId 身份消失不并（地址改归另一台 host 是换了机器）。
///
/// 任何一台现存 host 的规范键 / 基线标签都不会被当成旧键并走。
List<HostKeyMerge> hostKeyMerges<T extends HostAddressFacts>(
  HostIdentityBook<T> after, {
  HostIdentityBook<T>? before,
  HostIdentity? reissued,
}) {
  final List<HostIdentity> hosts = after.hosts;
  final Set<String> liveKeys = <String>{
    for (final HostIdentity h in hosts) h.key,
  };
  final Set<String> liveTags = <String>{
    for (final HostIdentity h in hosts) h.baselineTag,
  };
  final Map<HostIdentity, Set<String>> keys = <HostIdentity, Set<String>>{
    for (final HostIdentity h in hosts) h: after.legacyKeysOf(h),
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
      if (!sameCredential.contains(landed.single) && was != reissued) continue;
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
