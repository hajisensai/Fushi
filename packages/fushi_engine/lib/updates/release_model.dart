/// 自更新的 GitHub release 模型：唯一一份 tag / 版本规范化、版本比较、通道准入、
/// 资产字段解析。
///
/// app（`fushi/lib/src/utils/misc/update_checker*.dart`、`platform_updater.dart`、
/// 两份换包交接 `update_handoff.dart` / `mac_update_handoff.dart`）与 `fushi_server`
/// 的自更新（`packages/fushi_server/lib/src/self_update/`）都从这里取判据，不再各写
/// 一套 draft / prerelease / digest / 版本段比较（`update_stack_single_source_guard_test.dart`
/// 守着）。纯 Dart、无 I/O。
///
/// 通道准入是**嵌套合集**（BUG-846）：stable 只收 stable；beta 收 {stable, beta}；
/// debug 收 {stable, beta, debug}。两个宿主的差别只在「某个 release 属于哪条轨」
/// 的认法上，由 [ReleaseTrackPolicy] 参数化表达：app 的轨道全由 tag 形状决定；
/// 服务端额外有一个不带版本号的滚动 tag（`debug-rolling`），它属于 debug 轨。
library;

import 'package:fushi_core/sha256_digest.dart';

/// 更新通道（= 发布轨道）。
enum UpdateChannel { stable, beta, debug }

final RegExp _kBetaReleaseTagPattern = RegExp(r'^v\d+(?:\.\d+)*-beta\.\d+$');
final RegExp _kDebugReleaseTagPattern = RegExp(
  r'^v\d+(?:\.\d+)*-debug\.\d+\+[0-9A-Fa-f]{7,40}$',
);
final RegExp _kServerDebugReleaseTagPattern = RegExp(
  r'^v\d+(?:\.\d+)*-debug\.\d+$',
);
final RegExp _kBetaVersionPattern = RegExp(r'^\d+(?:\.\d+)*-beta\.\d+$');
final RegExp _kDebugVersionPattern = RegExp(r'^\d+(?:\.\d+)*-debug\.\d+$');
final RegExp _kVersionPattern = RegExp(
  r'^\d+(?:\.\d+)*(?:-[0-9A-Za-z][0-9A-Za-z.-]*)?(?:\+[0-9A-Za-z][0-9A-Za-z.-]*)?$',
);

// ---------------------------------------------------------------------------
// 版本串
// ---------------------------------------------------------------------------

/// tag（`v1.2.3` / `v1.2.3-debug.45+abcdef0`）→ 去前导 v、剪掉 `+build` 的版本串；
/// 不是版本号形状（`vendored-binaries`、`debug-rolling` …）→ null。
String? normalizeReleaseVersionTag(String tag) {
  final String normalized = _stripLeadingV(tag.trim());
  if (!_kVersionPattern.hasMatch(normalized)) return null;
  return _stripBuildMetadata(normalized);
}

/// 版本串的可比形态：去首尾空白、去前导 v、剪掉 `+build`。
String canonicalReleaseVersion(String version) =>
    _stripBuildMetadata(_stripLeadingV(version.trim()));

/// 版本串的基版本段（`v2.2.1-beta.30+7` → `2.2.1`）：只收数字段的原生版本字段
/// （Windows 版本资源等）里落地的就是这个值。
String releaseVersionBase(String version) {
  final String stripped = canonicalReleaseVersion(version);
  final int hyphen = stripped.indexOf('-');
  return hyphen < 0 ? stripped : stripped.substring(0, hyphen);
}

/// 版本串的预发布段（`1.2.3-debug.45` → `debug.45`）；正式版 → null。
String? releaseVersionPrerelease(String version) {
  final String stripped = canonicalReleaseVersion(version);
  final int hyphen = stripped.indexOf('-');
  if (hyphen < 0 || hyphen == stripped.length - 1) return null;
  return stripped.substring(hyphen + 1);
}

/// 只比基版本段（`1.2.3`），逐段数值比，缺段按 0。
int compareReleaseVersionBase(String a, String b) {
  final List<int> left = _baseSegments(canonicalReleaseVersion(a));
  final List<int> right = _baseSegments(canonicalReleaseVersion(b));
  final int length = left.length > right.length ? left.length : right.length;
  for (int i = 0; i < length; i++) {
    final int lv = i < left.length ? left[i] : 0;
    final int rv = i < right.length ? right[i] : 0;
    if (lv != rv) return lv.compareTo(rv);
  }
  return 0;
}

/// 比两个预发布段（semver 规则：数字段按数值，数字段 < 字母段，前缀短者小）。
int compareReleasePrerelease(String a, String b) {
  final List<String> left = a.split('.');
  final List<String> right = b.split('.');
  final int length = left.length > right.length ? left.length : right.length;
  for (int i = 0; i < length; i++) {
    if (i >= left.length) return -1;
    if (i >= right.length) return 1;
    final int part = _comparePrereleasePart(left[i], right[i]);
    if (part != 0) return part;
  }
  return 0;
}

/// semver 全序：先基版本，基版本相同时无预发布段 > 有预发布段，再比预发布段。
int compareReleaseVersions(String a, String b) {
  final int base = compareReleaseVersionBase(a, b);
  if (base != 0) return base;
  final String? leftPre = releaseVersionPrerelease(a);
  final String? rightPre = releaseVersionPrerelease(b);
  if (leftPre == null && rightPre == null) return 0;
  if (leftPre == null) return 1;
  if (rightPre == null) return -1;
  return compareReleasePrerelease(leftPre, rightPre);
}

/// 两个版本串是否指向同一次发布目标：去首尾空白、去前导 v 后精确相等。保留预发布段
/// 与 `+build`（debug 构建用 `+<sha>` 区分，语义比较会把不同构建判成同一版本）。
bool isSameReleaseTarget(String a, String b) {
  final String left = _stripLeadingV(a.trim());
  return left.isNotEmpty && left == _stripLeadingV(b.trim());
}

/// [remote] 是否按 semver 严格新于 [local]（不看通道、不看发布序号）。
bool isVersionNewer(String remote, String local) =>
    compareReleaseVersions(remote, local) > 0;

/// debug 构建的版本串：`<基版本>-debug.<发布序号>`（[channelForUpdateVersion] 认得的形状）。
String debugReleaseVersion(String baseVersion, int sequence) =>
    '$baseVersion-debug.$sequence';

/// 从版本串推断它属于哪条轨：`-debug.<n>` → debug，`-beta.<n>` → beta，其余 stable。
UpdateChannel channelForUpdateVersion(String version) {
  final String normalized = canonicalReleaseVersion(version);
  if (_kDebugVersionPattern.hasMatch(normalized)) return UpdateChannel.debug;
  if (_kBetaVersionPattern.hasMatch(normalized)) return UpdateChannel.beta;
  return UpdateChannel.stable;
}

/// 用户通道 [channel] 接纳的所有轨道，从最保守到本通道（BUG-846 嵌套合集）。
List<UpdateChannel> channelsAdmittedBy(UpdateChannel channel) {
  return switch (channel) {
    UpdateChannel.stable => const <UpdateChannel>[UpdateChannel.stable],
    UpdateChannel.beta => const <UpdateChannel>[
      UpdateChannel.stable,
      UpdateChannel.beta,
    ],
    UpdateChannel.debug => const <UpdateChannel>[
      UpdateChannel.stable,
      UpdateChannel.beta,
      UpdateChannel.debug,
    ],
  };
}

/// [version] 所属轨道在 [channel] 合集里的位置：越接近用户自己的通道越大，供同一次
/// 构建多轨并列时的选包平局判定。
int releaseTrackRank(String version, UpdateChannel channel) =>
    channelsAdmittedBy(channel).indexOf(channelForUpdateVersion(version));

// ---------------------------------------------------------------------------
// 发布序号（`git rev-list --count HEAD`，三通道同一把尺）
// ---------------------------------------------------------------------------

/// 版本的发布序号：预发布串 `-<channel>.<seq>` 的尾号就是 seq；正式版没有预发布段，
/// seq 由 [explicitSeq]（清单顶层 `releaseSequence` / 本机构建号反解）提供。
int? releaseSequenceOf(String version, int? explicitSeq) {
  final String? pre = releaseVersionPrerelease(version);
  if (pre != null) {
    final int? seq = int.tryParse(pre.split('.').last);
    if (seq != null) return seq;
  }
  return explicitSeq;
}

/// 从平台构建号还原发布序号（BUG-457）。
///
/// * Android release APK 的 versionCode = `1e9 + 100*seq + abiOffset`（abiOffset ∈ [0,3]）。
/// * 桌面构建把原始 build number（= seq）直接透出，`< 1e9` 时原样返回。
///
/// 非数字 / 非正 / abiOffset 越界 → null（调用方保守不更新）。
int? releaseSequenceFromPlatformBuildNumber(String? buildNumber) {
  final int? parsed = int.tryParse(buildNumber?.trim() ?? '');
  if (parsed == null || parsed <= 0) return null;

  const int androidVersionCodeBase = 1000000000;
  if (parsed < androidVersionCodeBase) return parsed;

  final int adjusted = parsed - androidVersionCodeBase;
  final int abiOffset = adjusted % 100;
  if (abiOffset > 3) return null;
  final int releaseSequence = adjusted ~/ 100;
  return releaseSequence > 0 ? releaseSequence : null;
}

/// 本机安装版本的发布序号（BUG-846「谁后用谁」）：版本串带 `-<channel>.<seq>` 取尾号，
/// 否则用平台构建号反解。取不到 → null。只提取序号、不改轨道标签。
int? currentReleaseSequence({
  required String version,
  required String? buildNumber,
}) => releaseSequenceOf(
  version,
  releaseSequenceFromPlatformBuildNumber(buildNumber),
);

/// 通道感知的「远端 [remote] 是不是比本机 [local] 新」。
///
/// 远端轨道不在 [channel] 合集里 → 不是更新。两侧发布序号都已知 → 序号大者新
/// （先于基版本：正式版从 main 发、基版本高，构建却可能更早，BUG-846）。任一侧序号
/// 未知 → 高基视为更新，同基保守不更新。
bool isUpdateVersionNewer(
  String remote,
  String local,
  UpdateChannel channel, {
  int? remoteSeq,
  int? localSeq,
}) {
  if (!channelsAdmittedBy(channel).contains(channelForUpdateVersion(remote))) {
    return false;
  }
  final int? rSeq = releaseSequenceOf(remote, remoteSeq);
  final int? lSeq = releaseSequenceOf(local, localSeq);
  if (rSeq != null && lSeq != null) return rSeq > lSeq;
  final int baseCompare = compareReleaseVersionBase(remote, local);
  if (baseCompare != 0) return baseCompare > 0;
  return false;
}

/// 候选新旧比较（供合集并集排序）：`>0` 表示 [a] 比 [b] 新。与 [isUpdateVersionNewer]
/// 同尺：两侧序号都已知按序号，否则按基版本。
int compareReleaseRecency(String a, String b, {int? seqA, int? seqB}) {
  final int? ra = releaseSequenceOf(a, seqA);
  final int? rb = releaseSequenceOf(b, seqB);
  if (ra != null && rb != null) return ra.compareTo(rb);
  return compareReleaseVersionBase(a, b);
}

// ---------------------------------------------------------------------------
// release 的轨道与准入
// ---------------------------------------------------------------------------

/// 「一个 GitHub release 属于哪条轨」的认法。两个宿主唯一的差别都在这里。
class ReleaseTrackPolicy {
  const ReleaseTrackPolicy._({
    required this.debugTagPattern,
    this.rollingDebugTag,
  });

  /// app 仓：debug 预发布 tag 带 `+<commit>`（`v1.2.3-debug.45+abcdef0`）。
  static final ReleaseTrackPolicy app = ReleaseTrackPolicy._(
    debugTagPattern: _kDebugReleaseTagPattern,
  );

  /// 服务端发布仓：debug 轨是一个不带版本号的滚动 tag [rollingDebugTag]；带版本号的
  /// debug 预发布（`v1.2.3-debug.45`）同样归 debug 轨。
  factory ReleaseTrackPolicy.withRollingDebugTag(String rollingDebugTag) =>
      ReleaseTrackPolicy._(
        debugTagPattern: _kServerDebugReleaseTagPattern,
        rollingDebugTag: rollingDebugTag,
      );

  /// 预发布 release 的 tag 匹配它即属 debug 轨。
  final RegExp debugTagPattern;

  /// 滚动 debug release 的固定 tag；null = 没有滚动 release。
  final String? rollingDebugTag;
}

/// 是否为**应用版本** release：非草稿、tag 是版本号。同仓库里只挂资产的 release
/// （`vendored-binaries`、`flutter-engine-*`、模型、rolling 等）不是。
bool isAppVersionRelease(Map<String, dynamic> release) {
  if (release['draft'] == true) return false;
  final Object? tag = release['tag_name'];
  return tag is String && normalizeReleaseVersionTag(tag) != null;
}

/// [release] 属于哪条轨；草稿、不是版本号的 tag、预发布标记与 tag 形状对不上 → null。
UpdateChannel? releaseTrackOf(
  Map<String, dynamic> release, {
  ReleaseTrackPolicy? policy,
}) {
  final ReleaseTrackPolicy p = policy ?? ReleaseTrackPolicy.app;
  if (release['draft'] == true) return null;
  final Object? rawTag = release['tag_name'];
  if (rawTag is! String) return null;
  final String tag = rawTag.trim();
  if (p.rollingDebugTag != null && tag == p.rollingDebugTag) {
    return UpdateChannel.debug;
  }
  final String? version = normalizeReleaseVersionTag(tag);
  if (version == null) return null;
  if (release['prerelease'] != true) {
    return releaseVersionPrerelease(version) == null
        ? UpdateChannel.stable
        : null;
  }
  if (_kBetaReleaseTagPattern.hasMatch(tag)) return UpdateChannel.beta;
  if (p.debugTagPattern.hasMatch(tag)) return UpdateChannel.debug;
  return null;
}

/// [release] 恰好属于 [channel] 这条轨（精确匹配，不含嵌套合集）。
bool releaseMatchesUpdateChannel(
  Map<String, dynamic> release,
  UpdateChannel channel, {
  ReleaseTrackPolicy? policy,
}) => releaseTrackOf(release, policy: policy) == channel;

/// [release] 所属轨被用户通道 [channel] 的嵌套合集接纳。
bool releaseEligibleForChannel(
  Map<String, dynamic> release,
  UpdateChannel channel, {
  ReleaseTrackPolicy? policy,
}) {
  final UpdateChannel? track = releaseTrackOf(release, policy: policy);
  return track != null && channelsAdmittedBy(channel).contains(track);
}

// ---------------------------------------------------------------------------
// 资产
// ---------------------------------------------------------------------------

/// 资产名属于哪条轨——「资产命名」的唯一判据。CI 把版本串原样嵌进资产文件名：debug
/// 构建带 `-debug.<seq>`，beta 带 `-beta.<seq>`，其余是正式版命名。各平台安装器只回答
/// 「这是不是本平台的包」（后缀），轨道一律问这里。
UpdateChannel assetTrackOf(String assetName) {
  if (assetName.contains('-debug.')) return UpdateChannel.debug;
  if (assetName.contains('-beta.')) return UpdateChannel.beta;
  return UpdateChannel.stable;
}

/// 资产 [assetName] 能否装给用户通道 [channel]：debug 通道只装 debug 构建的包；
/// stable / beta 通道只装发布构建的包（beta 包与正式包同属发布构建，release 级的轨道
/// 准入已由 [releaseEligibleForChannel] 把过关）。
bool assetMatchesChannel(String assetName, UpdateChannel channel) {
  final bool debugBuild = assetTrackOf(assetName) == UpdateChannel.debug;
  return channel == UpdateChannel.debug ? debugBuild : !debugBuild;
}

/// 资产 JSON 里的来源印记：值为 true = 名称 / 地址 / 版本 / 哈希来自直连 GitHub 的 TLS 响应（或验签
/// 通过的清单）。它不是上游字段——拉取方对每份响应都要覆写它，响应自带的同名键不算数。
const String kAssetMetadataTrustedKey = 'metadataTrusted';

/// release（或更新清单）里的一个可下载资产。
class UpdateAsset {
  const UpdateAsset({
    required this.name,
    required this.url,
    this.sizeBytes,
    this.sha256Digest,
    this.version,
    this.dbSchemaVersion,
    this.metadataTrusted = false,
  });

  /// 从 GitHub release 资产 / 更新清单资产 JSON 解析。摘要取 `digest`（GitHub）或
  /// `sha256`（清单），统一经 [normalizeSha256Digest]。
  factory UpdateAsset.fromReleaseAsset(Map<String, dynamic> asset) {
    return UpdateAsset(
      name: asset['name'] as String? ?? '',
      url: asset['browser_download_url'] as String? ?? '',
      sizeBytes: releaseAssetSizeBytes(asset['size']),
      sha256Digest: normalizeSha256Digest(asset['digest'] ?? asset['sha256']),
      version: _assetVersionStamp(asset['version']),
      dbSchemaVersion: _assetDbSchemaVersion(asset['dbSchemaVersion']),
      metadataTrusted: asset[kAssetMetadataTrustedKey] == true,
    );
  }

  final String name;
  final String url;
  final int? sizeBytes;

  /// 发布方公布的 SHA-256（小写 hex）；没有 → null。
  final String? sha256Digest;

  /// TODO-1205：清单里写在**每个资产**上的「本资产自身版本」（如 `1.0.1-debug.6621`）。
  /// 清单顶层 tag 是全平台最大 seq，落后平台的资产停在自己更旧的 seq；判「有无更新」
  /// 必须用资产自身版本。非清单来源 / 旧清单 → null，调用方回退顶层 tag。
  final String? version;

  /// 清单写在每个资产上的「这个包带的用户库 schema」。比本机低 = 装上后用户库比程序
  /// 新、app 拒绝打开，选包时一律跳过。非清单来源 / 旧清单 → null。
  final int? dbSchemaVersion;

  /// 这些字段是否来自可信来源（[kAssetMetadataTrustedKey]）。false = 第三方镜像给的：
  /// [sha256Digest] 与包可能出自同一个镜像，相符不能证明包没被换。
  final bool metadataTrusted;

  UpdateAsset copyWith({
    String? name,
    String? url,
    int? sizeBytes,
    String? sha256Digest,
    String? version,
    int? dbSchemaVersion,
    bool? metadataTrusted,
  }) => UpdateAsset(
    name: name ?? this.name,
    url: url ?? this.url,
    sizeBytes: sizeBytes ?? this.sizeBytes,
    sha256Digest: sha256Digest ?? this.sha256Digest,
    version: version ?? this.version,
    dbSchemaVersion: dbSchemaVersion ?? this.dbSchemaVersion,
    metadataTrusted: metadataTrusted ?? this.metadataTrusted,
  );
}

/// release 资产的 `size`：非负整数（数字或数字串）；其余 → null。
int? releaseAssetSizeBytes(Object? raw) {
  if (raw is int && raw >= 0) return raw;
  if (raw is num && raw >= 0) return raw.toInt();
  if (raw is String) {
    final int? parsed = int.tryParse(raw.trim());
    if (parsed != null && parsed >= 0) return parsed;
  }
  return null;
}

int? _assetDbSchemaVersion(Object? raw) => raw is int && raw > 0 ? raw : null;

String? _assetVersionStamp(Object? raw) {
  if (raw is! String) return null;
  final String trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

String _stripLeadingV(String value) => value.replaceFirst(RegExp(r'^[vV]'), '');

String _stripBuildMetadata(String value) => value.split('+').first;

List<int> _baseSegments(String version) => version
    .split('-')
    .first
    .split('.')
    .map((String part) => int.tryParse(part) ?? 0)
    .toList(growable: false);

int _comparePrereleasePart(String a, String b) {
  final int? ai = int.tryParse(a);
  final int? bi = int.tryParse(b);
  if (ai != null && bi != null) return ai.compareTo(bi);
  if (ai != null) return -1;
  if (bi != null) return 1;
  return a.compareTo(b);
}
