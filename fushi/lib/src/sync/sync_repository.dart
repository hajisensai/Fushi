import 'dart:async';
import 'dart:convert';
import 'package:fushi_engine/foundation/device_local_pref_keys.dart';
import 'package:crypto/crypto.dart' show sha256;

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:fushi/src/models/library_grid_columns.dart'
    show kLibraryGridColumnsPrefKey;
import 'package:fushi/src/models/preference_keys.dart'
    show
        kAnkiSettingsPrefKey,
        kComboMigrationNoticePendingPrefKey,
        kComboMigrationReportPrefKey,
        kOnlineLibraryLedgerPrefKey,
        kWhatsNewCardDismissedVersionPrefKey,
        kWhatsNewSeenSeqPrefKey,
        kWhatsNewSeenVersionPrefKey,
        kWorkProfileSessionPrefKey;
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/sync/auto_backup/auto_backup_pref_keys.dart'
    show kAutoBackupPrefKeys;
import 'package:fushi/src/prefs/pref_path_shapes.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show ShellLayoutInstallDefault;
import 'package:fushi/src/prefs/app_pref_keys.dart' show kReviewAppBadgePref;
import 'package:fushi/src/models/preferences_repository.dart'
    show
        kDownloadExecutionHostPrefKey,
        kFloatingLyricWindowRectPrefKey,
        kGameStreamButtonProfilePrefKey,
        kGameStreamLookupLayoutPrefKey,
        kGameStreamRemoteLaunchPrefKey,
        kGameStreamSecondScreenPrefKey,
        PreferencesRepository;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary_binding.dart'
    show kSubtitleGlossaryBindingsPref;
import 'package:fushi_engine/media/identity/pending_identity.dart'
    show kBookScrapeIgnoredPrefKey, kGameScrapeIgnoredPrefKey;
import 'package:fushi_engine/media/video/metadata/video_scrape_ignored_works.dart'
    show kVideoScrapeIgnoredWorksPrefKey;
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi/src/media/video/media_server/media_server_config.dart';
import 'package:fushi/src/media/video/media_server/media_server_registry.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart'
    show JellyfinServerConfig, JellyfinVideoClient;
import 'package:fushi/src/sync/remote_video_list_store.dart'
    show RemoteVideoListStore;
import 'package:fushi/src/sync/ssh_connection.dart'
    show kSshKnownHostPrefPrefix;
import 'package:fushi/src/sync/remote_audiobook_revision.dart'
    show kInterconnectAudiobookRevisionsPrefKey;
import 'package:fushi_engine/sync/sync_backend_type.dart' show SyncBackendType;
import 'package:fushi/src/sync/host_keyed_scope.dart';
import 'package:fushi/src/sync/host_keyed_state.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart'
    show applyIssuedInterconnectToken, InterconnectAddressOwnerConflict;
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart'
    show decodeInterconnectPublicUrls, kInterconnectPublicUrlsPref;
import 'package:fushi_engine/sync/interconnect_owner_devices.dart';
import 'package:fushi_engine/sync/interconnect_p2p.dart'
    show
        kInterconnectP2pEnabledPref,
        kInterconnectP2pRelayUrlsPref,
        kInterconnectP2pSecretPref;
import 'package:fushi_engine/sync/ai_relay_routes.dart'
    show kInterconnectAiRelayEnabledPref;
import 'package:fushi_engine/sync/interconnect_transcode_prefs.dart';
import 'package:fushi_engine/sync/pairing/interconnect_device_key.dart';
import 'package:fushi_engine/sync/sync_channel_scope.dart';
import 'package:fushi_engine/sync/collection_settled_tombstones.dart';
import 'package:fushi_engine/sync/collection_sync_baseline.dart';
import 'package:fushi_engine/sync/aggregate_push_receipt.dart'
    show kAggregateHostLedgerPrefPrefix;
import 'package:fushi_engine/sync/aggregate_sync_service.dart'
    show
        kAggregateLastPushedHashPrefBase,
        kSyncWebHistoryPrefKey,
        readWebHistorySyncEnabled;
import 'package:fushi_engine/sync/video_metadata_pull_ledger.dart';
export 'package:fushi_engine/sync/sync_channel_scope.dart'
    show SyncChannelScope;

/// 一条用户真正看过的删除版本。晚发布的离线删除不受其它资产的时间影响。
typedef DeletionReview = ({String dimension, String asset, int version});

String deletionReviewDimension(SyncChannelScope scope) =>
    'deletion.review.${scope.id}';

// sync_baselines 会随诊断导出，不能明文写入书名、收藏词或句子。
String deletionReviewAsset(String mediaType, String itemKey) => sha256
    .convert(utf8.encode(jsonEncode(<String>[mediaType, itemKey])))
    .toString();

/// 触达一台 Fushi 同步服务器的一个候选地址。
///
/// 同一台服务器通常可经多条路由触达（局域网、外网），按列表顺序尝试、第一个
/// 可达者胜出。
///
/// BUG-1550：凭据的基数必须与地址的基数一致。host 侧 per-peer token（TODO-961
/// M1b）按 `clientDeviceId` 逐台派发，而列表里的地址可能属于**不同的 host**
/// （LAN 发现里点谁配谁，每次都往同一个列表 append）。凭据若只有一个全局槽，
/// 配对第二台就会把第一台的 token 覆盖掉——之后第一台地址排在前面、依然可达、
/// 却用着第二台的 token → 401。故 token 落在**地址行上**；v185 起只有行内凭据（全局
/// 回落键已实体化成各行的行内凭据后删除，拍板台 `design-b5-host-repair-evidence` c），
/// [token] 为空的行就是还没有凭据、等配对的地址。
class FushiClientUrl implements HostAddressFacts {
  const FushiClientUrl({
    required this.url,
    this.enabled = true,
    this.fingerprintSha256,
    this.deviceName,
    this.token,
    this.hostId,
    this.learned = false,
    this.addressKind,
    this.lookupEnabled = true,
    this.aliasMergePending = false,
  });

  @override
  final String url;
  final bool enabled;

  /// https 端点的证书 SHA-256 指纹钉扎值（aa:bb:.. 形式）。null = 明文 http
  /// 老路径不钉扎（向后兼容）；非 null = https 路径，client 用它做指纹钉扎。
  /// M0 仅落地字段，钉扎接线在 M1。
  @override
  final String? fingerprintSha256;

  /// 对端展示名（M0 仅落地，UI/配对在 M1 使用）。
  final String? deviceName;

  /// 本地址专属的访问凭据（BUG-1550）。配对成功时写在这里（同一台 host 的全部地址
  /// 一起换，53NT7G_tSO）；null/空 = 这条地址还没有凭据，用不了，等配对或手贴凭据。
  ///
  /// 该字段随 `sync_hibiki_client_urls` 落库，而该键已在
  /// [SyncRepository.deviceLocalPrefKeys] 的设备本地清单里，故不会随备份/同步
  /// 携带出设备（与行内凭据同待遇）。
  @override
  final String? token;

  /// 这条地址属于哪台 host（host 的稳定设备 id，来自 `/api/ping` 与
  /// `/api/host/addresses` 回报的 `hostId`）。同 hostId 的多条地址是**同一台机器**的不同路径（LAN / IPv6 /
  /// 组网 / 公网 / P2P），选路时组内并发、列设备时合并为一台。null = 老条目或
  /// 老 host，单独成组，行为与升级前逐字一致
  /// （docs/specs/2026-09-28-interconnect-remote-reach.md §1）。读时归一：空白串当没有
  /// （[FushiClientUrl.fromJson]）。这台 host 的身份一律经 [HostIdentity.of] 判，不在
  /// 调用方拿它与地址各拼一套口径。
  @override
  final String? hostId;

  /// 由 host 公布的地址集自动学到（而非用户手输）。只有 learned 条目会被后续
  /// 刷新自动增删；手输条目永不被自动改动。
  final bool learned;

  /// learned 条目由 host 标注的地址种类（`InterconnectAddressKind.name`）。组网
  /// 网卡上的私网段（ZeroTier 10.x、Tailscale fd7a::）单看 URL 会被当成局域网，
  /// 排序要用 host 的原始判断。手输条目为 null（按 URL 推断）。
  final String? addressKind;

  /// 「用这台服务器查词典」（按配对 / host 的设备本地开关，默认 true = 与升级前一致）。
  /// false 时远端查词与服务器词典目录刷新都跳过这条地址（[isDictionaryLookupCandidate]），
  /// 同步 / 制卡 / 音频等其它互联用途不受影响。随 `sync_hibiki_client_urls` 落库，与
  /// [token] 同为设备本地。同一台 host 的多条地址由设置页一起改。
  final bool lookupEnabled;

  /// v185 把这条老地址的认领实体化成行上 [hostId] 时打的标记：它升级前按自己的地址伪
  /// id 记账的状态（旧口径别名）还没并进这台 host 的规范键。只由启动归并
  /// （[SyncRepository.settleHostKeys]）消费：主库搬键并把复习库那一半记成持久待办的
  /// 同一事务里清掉（运行时写口不再打这个标记，提交后待办见 host_keyed_state.dart）。
  final bool aliasMergePending;

  /// 这条地址此刻能否承担远端**词典**查词：已启用且没关掉 [lookupEnabled]。
  bool get isDictionaryLookupCandidate => enabled && lookupEnabled;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'url': url,
    'enabled': enabled,
    if (fingerprintSha256 != null) 'fingerprintSha256': fingerprintSha256,
    if (deviceName != null) 'deviceName': deviceName,
    if (token != null && token!.isNotEmpty) 'token': token,
    if (hostId != null) 'hostId': hostId,
    if (learned) 'learned': true,
    if (addressKind != null) 'kind': addressKind,
    // 只记非默认值：默认开着的老条目写回后逐字节不变。
    if (!lookupEnabled) 'lookupEnabled': false,
    if (aliasMergePending) 'aliasMergePending': true,
  };

  factory FushiClientUrl.fromJson(Map<String, dynamic> json) => FushiClientUrl(
    url: json['url'] as String,
    enabled: json['enabled'] as bool? ?? true,
    fingerprintSha256: json['fingerprintSha256'] as String?,
    deviceName: json['deviceName'] as String?,
    token: json['token'] as String?,
    hostId: switch ((json['hostId'] as String?)?.trim()) {
      final String id when id.isNotEmpty => id,
      _ => null,
    },
    learned: json['learned'] as bool? ?? false,
    addressKind: json['kind'] as String?,
    lookupEnabled: json['lookupEnabled'] as bool? ?? true,
    aliasMergePending: json['aliasMergePending'] as bool? ?? false,
  );

  /// 复制并覆盖部分字段（不可变更新）。`null` 入参保留原值；要显式清空请直接构造。
  FushiClientUrl copyWith({
    String? url,
    bool? enabled,
    String? fingerprintSha256,
    String? deviceName,
    String? token,
    String? hostId,
    bool? learned,
    String? addressKind,
    bool? lookupEnabled,
    bool? aliasMergePending,
  }) => FushiClientUrl(
    url: url ?? this.url,
    enabled: enabled ?? this.enabled,
    fingerprintSha256: fingerprintSha256 ?? this.fingerprintSha256,
    deviceName: deviceName ?? this.deviceName,
    token: token ?? this.token,
    hostId: hostId ?? this.hostId,
    learned: learned ?? this.learned,
    addressKind: addressKind ?? this.addressKind,
    lookupEnabled: lookupEnabled ?? this.lookupEnabled,
    aliasMergePending: aliasMergePending ?? this.aliasMergePending,
  );

  /// 行内凭据换成 [token]（null = 清掉），其余字段原样（[copyWith] 清不掉字段）。
  FushiClientUrl withToken(String? token) => FushiClientUrl(
    url: url,
    enabled: enabled,
    fingerprintSha256: fingerprintSha256,
    deviceName: deviceName,
    token: token,
    hostId: hostId,
    learned: learned,
    addressKind: addressKind,
    lookupEnabled: lookupEnabled,
    aliasMergePending: aliasMergePending,
  );

  /// 清掉 [aliasMergePending]（启动归并并掉旧口径别名之后），其余字段原样。
  FushiClientUrl withoutAliasMergePending() => FushiClientUrl(
    url: url,
    enabled: enabled,
    fingerprintSha256: fingerprintSha256,
    deviceName: deviceName,
    token: token,
    hostId: hostId,
    learned: learned,
    addressKind: addressKind,
    lookupEnabled: lookupEnabled,
  );
}

/// 「用这台服务器查词典」是按 host 的设置：一台 host 原有的地址全都关掉了它时，
/// 这次写入里**新加入**这台 host 的地址（新 URL，或原有 URL 新归到这台 host）也跟着
/// 关掉——否则配对学到一条新地址 / 手动加一条地址后，用户关掉的 host 会悄悄重新
/// 参与查词。原有地址的值（含用户刚在设置页整组打开）一律不动。没有任何变化时原样
/// 返回 [after]（调用方靠 `identical` 判断要不要落库）。host 按 [HostIdentity.of]
/// 归组（写入前后各用各自那批行判）。
List<FushiClientUrl> inheritInterconnectLookupDisabled(
  List<FushiClientUrl> before,
  List<FushiClientUrl> after,
) {
  final HostIdentityBook<FushiClientUrl> was = HostIdentityBook<FushiClientUrl>(
    before,
  );
  final Map<HostIdentity, bool> allOffByHost = <HostIdentity, bool>{};
  final Set<(HostIdentity, String)> knownMembership =
      <(HostIdentity, String)>{};
  for (final FushiClientUrl u in before) {
    final HostIdentity? host = was.identityOf(u);
    if (host == null) continue;
    allOffByHost[host] = (allOffByHost[host] ?? true) && !u.lookupEnabled;
    knownMembership.add((host, u.url));
  }
  if (!allOffByHost.containsValue(true)) return after;
  final HostIdentityBook<FushiClientUrl> now = HostIdentityBook<FushiClientUrl>(
    after,
  );
  bool joinsDisabledHost(FushiClientUrl u) {
    if (!u.lookupEnabled) return false;
    final HostIdentity? host = now.identityOf(u);
    return host != null &&
        allOffByHost[host] == true &&
        !knownMembership.contains((host, u.url));
  }

  if (!after.any(joinsDisabledHost)) return after;
  return <FushiClientUrl>[
    for (final FushiClientUrl u in after)
      joinsDisabledHost(u) ? u.copyWith(lookupEnabled: false) : u,
  ];
}

/// [book] 里此刻承担远端词典查词的 host 键集合（[FushiClientUrl.isDictionaryLookupCandidate]
/// 的地址按 [HostIdentity.of] 归组，取 [HostIdentity.key]）。词典仓库只把这些 host 的
/// 目录行混进查词过滤。
Set<String> remoteDictionaryLookupHostIdsOf(
  HostIdentityBook<FushiClientUrl> book,
) => <String>{
  for (final FushiClientUrl u in book.rows)
    if (u.isDictionaryLookupCandidate)
      if (book.identityOf(u) case final HostIdentity host) host.key,
};

/// BUG-1550：某个候选地址的凭据——地址行自带的 [FushiClientUrl.token]（v185 起没有
/// 全局回落）。空返回 null，调用方按「未配置凭据」处理。
String? interconnectTokenFor(FushiClientUrl candidate) =>
    hostAddressCredential(candidate);

/// [urls] 里是否至少有一条**已启用且带配对凭据**的主机地址（只填地址、还没完成配对或
/// 全部停用时为 false）。各处判「有没有已配对好的可用主机」统一走这里，避免只判
/// `urls.isNotEmpty` / `u.enabled` 把「只填了地址」误当成已配对。
bool hasPairedInterconnectHost(Iterable<FushiClientUrl> urls) => urls.any(
  (FushiClientUrl u) => u.enabled && interconnectTokenFor(u) != null,
);

/// 设置页「手动填写」输入框显示的凭据：[urls] 每一行都带行内凭据且彼此相同时是它
/// （手贴凭据写到每一行后就是这个形状），否则 null（各台 host 各有一份，没有「一份
/// 共同的」可显示）。
String? interconnectSharedToken(List<FushiClientUrl> urls) {
  final Set<String?> tokens = <String?>{
    for (final FushiClientUrl u in urls) interconnectTokenFor(u),
  };
  return tokens.length == 1 ? tokens.single : null;
}

/// TODO-961 M1：当一个已记录非空指纹的 https 候选地址再次出现、但带来的新指纹与
/// 已存指纹不符时抛出（疑似 MITM 或 host 重置了证书）。**绝不静默覆盖已存指纹**——
/// 由调用方告警并要求用户显式重置该条目，这是 TOFU 钉扎的硬约束（设计稿 §3.5）。
class FushiFingerprintMismatchException implements Exception {
  const FushiFingerprintMismatchException({
    required this.url,
    required this.storedFingerprint,
    required this.incomingFingerprint,
  });

  final String url;
  final String storedFingerprint;
  final String incomingFingerprint;

  @override
  String toString() =>
      'FushiFingerprintMismatchException($url: stored=$storedFingerprint '
      'incoming=$incomingFingerprint)';
}

/// 设备级「同步设置」开关的 pref key（见 [SyncRepository.isSettingsSyncEnabled]）。
const String kSyncSettingsEnabledPrefKey = 'sync_settings_enabled';

/// 合并导入备份时是否也并入可移植设置（反馈 AWp-0BtDDv，见
/// [SyncRepository.isBackupMergeSettingsEnabled]）。
const String kBackupMergeSettingsPrefKey = 'backup_merge_import_settings';

/// 互联配对配置的读取面：地址行（凭据在行上）。`InterconnectHostChannel` 只认它，
/// 不认某一种存法——[SyncRepository] 每次读库；互联同步后端的会话交出它在
/// `restoreAuth` 时读到的那份快照（一次同步几千个请求，不为每个请求读两次库）。
abstract interface class InterconnectPairingSource {
  /// 配对地址行的身份账本：通道按它选地址、判「这条地址是哪台 host」。
  Future<HostIdentityBook<FushiClientUrl>> getHostIdentityBook();
}

/// 同步配置和缓存的持久化层（基于 Preferences 表）。
///
/// 桌面 OAuth 凭据（refresh token, client secret）存储在用户级 SQLite 数据库中，
/// 采用 base64 编码。安全模型与 gcloud/aws-cli 等桌面 CLI 工具一致：
/// 依赖操作系统文件权限保护用户数据目录。
class SyncRepository implements InterconnectPairingSource {
  SyncRepository(this._db);
  final FushiDatabase _db;

  /// 本仓库读写的库。
  FushiDatabase get database => _db;

  static const _keyRootFolderId = 'sync_root_folder_id';
  static const _keyFolderCache = 'sync_folder_cache';
  // 云盘旧名 `<title>.epub` 内容资产的内容判型缓存（JSON：资产 id → {folder,
  // revision, size, kind}，见 `CloudLegacyMangaSniffer`）。按通道分槽；设备本地
  // （[_perChannelDeviceLocalBases]）：它是本机对远端字节的观测缓存，不是用户设置，
  // 不进导出。条目按后端内容版本标记校验，带到别处也不会给出错的结论。
  static const _keyContentSniffCache = 'sync_content_sniff_cache';
  static const _keySyncStats = 'sync_stats_enabled';
  // 云备份通道「同步收藏夹」（收藏词 + 收藏句及墓碑，BUG-2421）。缺行时继承
  // `sync_stats_enabled`，不复位关过旧开关的存量用户；显式写入后与统计独立。
  static const _keySyncFavorites = 'sync_favorites_enabled';
  static const _keySyncAudioBook = 'sync_audiobook_enabled';
  // 废弃：词典与本地音频源数据库不再有「同步开关」，改成设置页的显式上传 / 下载
  // 动作（见 `SyncOrchestrator.runAssetTransferOnly`）。存量库里的这两行不做 schema
  // 迁移（要冒着改动已发布版本的风险），但**必须还读一次**：升级前开着自动同步的
  // 用户，升级后同步会静默停下——「立即同步」照常报「完成 N 项」，而新导入的词典
  // 再也不上云。用户没有任何信号知道备份里已经没有词典了。这不是数据丢失，是
  // 「我以为还在备份」的静默失效，正是 never break userspace 要挡的东西。所以留一条
  // 一次性告知（见 sync_settings_schema 的 sync.asset_legacy_notice），读到 true 就
  // 在同步设置页说明改动，用户确认后写 false 关掉，此后这两个键才真正是死数据。
  static const _keyLegacySyncDictionary = 'sync_dictionary_enabled';
  static const _keyLegacySyncLocalAudio = 'sync_local_audio_enabled';
  static const _keySyncAudioBookFiles = 'sync_audiobook_files_enabled';
  static const _keySyncVideoFiles = 'sync_video_files_enabled';
  static const _keyAutoSync = 'sync_auto_enabled';
  // 互联通道专属的自动同步开关（反馈 5nWEirdCs2）；迁移规则见
  // [isInterconnectAutoSyncEnabled]。与 [_keyAutoSync] 同为行为开关，随备份恢复。
  static const _keyInterconnectAutoSync = 'interconnect_sync_auto';
  // 复习（SRS）数据的自动同步开关（反馈 VNz9dsLeIy，默认开）；见 [isSrsAutoSyncEnabled]。
  // 行为开关，随备份恢复（与上面两个自动同步开关同类）。
  static const _keySrsAutoSync = 'srs_sync_auto';
  static const _keyLastSyncMs = 'sync_last_sync_ms';
  // 已废弃的 "SMB"（实为 WebDAV 网关）后端的存量键：只有一次性迁移
  // [migrateSmbToWebDav] 读它们、读完删掉。键名冻结，不得被别的功能复用。
  static const _keyLegacySmbUrl = 'sync_smb_webdav_url';
  static const _keyLegacySmbUsername = 'sync_smb_username';
  static const _keyLegacySmbPassword = 'sync_smb_password';
  static const _keyCollectionsBaselineMs = 'sync_collections_baseline_ms';
  // 删除墓碑消费的因果基线：描述「本设备见过远端删除标记到什么时刻」。远端墓碑
  // deletedAt 晚于它才是「新闻」（弹逐条确认），早于它视为本设备已处理过、不再反复弹。
  // 设备本地（[deviceLocalPrefKeys]）：随备份跨设备会让新设备把老墓碑误判为新闻反复弹。
  static const _keyDeletionTombstonesBaselineMs =
      'sync_deletion_tombstones_baseline_ms';
  // 7c 视频刮削元数据增量拉取基线：本设备从该通道见过的最大 host updatedAt。
  // 设备本地：随备份到新设备会让它以为已见过、永远不全量拉。
  static const _keyVideoMetadataSyncSinceMs = 'sync_video_metadata_since_ms';
  // 流媒体书拉取基线（拍板台 Z2OhxAjKVv）：本设备从该通道见过的最大 host 拥有时刻。
  // 晚于它的 host 流媒体书才落到本机——早于它、本机却没有的，是本机删掉的，不再建回。
  // 设备本地：随备份到新设备会让它以为已见过、永远拉不到。
  static const _keyStreamVideoPullSinceMs = 'sync_stream_video_pull_since_ms';
  // 删除墓碑**推送**的因果基线（互联通道专用，与上面的消费基线镜像对称）：描述
  // 「本设备已把删除推给对端 host 到什么时刻」。deletedAt 晚于它的墓碑才需要推。
  // 为什么不复用墓碑行上的 `remotePublishedAt`：那个字段的语义是「已写进云端
  // `__tombstones__` 资产」。互联推送去标它，会让同时配了云备份的设备在云通道
  // `syncDeletionTombstones` 的 `remotePublishedAt == 0` 过滤里永远跳过这条——只连
  // 云的第三台设备就再也收不到这次删除了。两个通道各记各的账。
  // 设备本地（[deviceLocalPrefKeys]）：随备份跨设备会让新设备以为自己已经推过一批
  // 它从没连过的 host。
  static const _keyDeletionTombstonesPushBaselineMs =
      'sync_deletion_tombstones_push_baseline_ms';
  static const _keyDesktopCredentials = 'sync_desktop_credentials';

  /// 云备份后端选择的偏好键。读值走 [getBackendType]；互联角色判据（`interconnect_role.dart`）
  /// 经偏好缓存按这个名字同步读，两边都用 [backendTypeOfStored] 解码。
  static const backendTypePrefKey = 'sync_backend_type';
  static const _keyBackendType = backendTypePrefKey;
  // 云备份通道总开关（默认开），与互联总开关 [interconnectEnabledPrefKey] 对称；见
  // [isCloudSyncEnabled]。设备本地（[deviceLocalPrefKeys]），理由见清单处注释。
  static const cloudSyncEnabledPrefKey = 'sync_cloud_enabled';
  static const _keyCloudSyncEnabled = cloudSyncEnabledPrefKey;
  // 「与 Hoshi/ッツ 共享」开关：开启后 Google Drive 后端改用可见 My Drive /
  // ttu-reader-data + 完整 drive scope（[GoogleDriveSyncSpace]）。属设备本地（改的是
  // 本机 Drive 存储空间/scope），不随备份导入覆盖。
  static const _keySyncContent = 'sync_content_enabled';
  // 「上传漫画文件」（所有者 2026-10-21：书籍和漫画分开）。从未设置过时继承同通道
  // 「上传书籍文件」的当前值，升级后行为不变；设置过就按自己的值。
  static const _keySyncMangaContent = 'sync_manga_content_enabled';
  // BUG-988：互联通道专属的「上传内容到互联对端」开关，独立于云备份的
  // sync_*_enabled（那套只管云通道）。互联解耦(PR#223)后互联通道曾复用云备份的
  // 共享开关，用户失去「只对互联单独控制上不上传」的能力；这几个键把互联通道的内容
  // 上传拆出来单独控制。默认 false（用户显式 opt-in，不被「启用互联连接」裹挟着自动传）。
  // 词典原本也有一个（`interconnect_sync_dictionary`），BUG-2762 删掉了：互联词典只由
  // 设置页的显式上传 / 下载动作搬，库里残留的旧行不再有读取方。
  static const _keyInterconnectSyncContent = 'interconnect_sync_content';
  // 互联通道的「上传漫画文件」，继承规则同 [_keySyncMangaContent]（继承的是
  // [_keyInterconnectSyncContent]）。
  static const _keyInterconnectSyncMangaContent =
      'interconnect_sync_manga_content';
  static const _keyInterconnectSyncAudioBookFiles =
      'interconnect_sync_audiobook_files';
  static const _keyInterconnectSyncVideoFiles = 'interconnect_sync_video_files';
  // 互联「配置文件」（Profile）双向搬运的 **host 侧**开关：允许已配对设备读取 /
  // 写入本机配置。默认 false —— 入站写没有显式开关就是「无 UI 的隐形通道」
  // （BUG-988 立过的规矩），出站也一样：整份 Profile 比四个内容上传开关更敏感。
  static const _keyInterconnectProfileTransfer =
      'interconnect_profile_transfer';
  // 「允许已配对设备自动登录我的 Fushi 账户」的 **host 侧**开关（所有者 2026-10-16 拍板：
  // 默认开——已配对本身就是信任凭据）。关掉时 `/api/interconnect/leaderboard-link` 403。
  // 对端只交来它自己的公钥，本机私钥 / 恢复码从不外传。
  static const _keyInterconnectLeaderboardLinkHost =
      'interconnect_leaderboard_link_host';
  // **client 侧**开关「跟随已配对设备自动登录」（默认开）：本机没有 Fushi 账户、且连上已
  // 登录账户的已配对 host 时，后台自动把本机新生成的设备钥匙挂到同一账户。
  static const _keyLeaderboardFollowPairedLogin =
      'leaderboard_follow_paired_login';
  // host 侧「我的设备」标记（所有者 2026-10-16 拍板）与配对时验签通过的设备公钥指纹：
  // 键名与格式见引擎 `interconnect_owner_devices.dart`（[kInterconnectOwnerDevicePeersPref] /
  // [kInterconnectPeerDeviceKeysPref]，与无头服务端共用）。被标记的已配对 peer 才能跟随本机
  // 账户自动登录；升级前配对过的 peer 不在集合里 = 「仅互联」，不追溯授权。设备本地。
  // 互联「远程更新本机」的 **host 侧**开关（反馈 Pp8XPyve0N）：允许已配对设备查看并
  // 触发本机 app 更新。默认 false —— 让别的设备在本机下载安装可执行文件，必须是主机
  // 主人的显式意愿（Never break userspace：升级后什么都不会自己发生）。
  static const _keyInterconnectRemoteUpdate = 'interconnect_remote_update';
  // 互联通道专属的「共享统计 / 共享收藏夹」开关。此前互联的聚合同步（统计 + 收藏
  // 词句）无条件复用云备份的 sync_stats_enabled，用户在互联页既看不到这两类数据
  // 正在跨设备流动，也没法只对互联单独关掉——与 BUG-988 拆四个上传开关时修掉的
  // 是同一个毛病（互联通道借用云备份开关 = 用户失去分通道控制权）。
  // 缺键时**继承旧键 sync_stats_enabled 的当前值**（不是硬编码 true）：旧键是个
  // 用户可见开关，把它关掉的存量用户升级后绝不能被默认值静默复位成「又在同步」。
  // 只有用户真的动过互联这两个新开关（新键有行）时才用新值。
  static const _keyInterconnectSyncStats = 'interconnect_sync_stats';
  static const _keyInterconnectSyncFavorites = 'interconnect_sync_favorites';
  // apikey 同步设定重设计（2026-08-17）：互联 service-config（host 的外部服务
  // API key / 服务配置，interconnect_service_config.dart 白名单）此前是**无 UI、
  // 无开关**的隐形通道——用户既看不见「配对后 host 的 Jimaku/TMDB key 会同步过来」
  // 这件事，也关不掉它。默认 true 保持既有行为（TLS 开着的互联用户无感知），
  // 开关落设备本地（要不要接收 host 凭据是每台设备自己的信任决策，不跨设备跟随）。
  static const _keyInterconnectServiceConfigSync =
      'interconnect_sync_service_config';
  // 互联「来源共享」（拍板台 wOMR4_Er7s，interconnect_source_share_sync.dart）：
  // client 侧「接收 host 共享的服务器来源与插件」、host 侧「把来源共享给我的设备」。
  // 都默认开（维护者要的是自动共享；凭据只发给 host 主人标过「我的设备」的 peer，
  // 端点另有 HTTPS + per-peer token 两道门）。都落设备本地：要不要收 / 发凭据是每台
  // 设备自己的信任决策。
  static const _keyInterconnectSourceShareSync =
      'interconnect_sync_source_share';
  static const _keyInterconnectSourceShareHost =
      'interconnect_source_share_host';
  // host 主人逐项勾选共享的来源（`kind/id` 的 JSON 数组）。拍板台原文「凭据由用户逐项
  // 勾选，不能默认全量下发」：默认空 = 一条都不共享。
  static const _keyInterconnectSourceShareHostItems =
      'interconnect_source_share_host_items';
  // client 侧「也接收插件」：插件是第三方可执行代码，host 是谁标的「我的设备」是 host 单方面
  // 的判断，往本机装代码必须这台设备的主人自己点头。默认关。
  static const _keyInterconnectSourceSharePlugins =
      'interconnect_sync_source_share_plugins';
  static const _keyWebDavUrl = 'sync_webdav_url';
  static const _keyWebDavUsername = 'sync_webdav_username';
  static const _keyWebDavPassword = 'sync_webdav_password';

  static const String syncStatsPreferenceKey = _keySyncStats;
  static const String syncAudioBookPreferenceKey = _keySyncAudioBook;

  // ── Folder cache（按通道分槽，BUG-1576） ───────────────────────────
  // 根 folderId 与「书名→folderId」映射描述的是**某一个远端**的目录布局，绝不是
  // 设备的属性。双通道并存后共用一份全局键 = 后写者覆盖先写者，而互联/WebDAV 的
  // folderId 是绝对 URL，被另一条通道读回后会连同自己的凭据发往对端主机
  // （webdav_ops 的 buildRequest 对绝对 URL 直接 open + 附 Authorization）。
  // 故读写一律带 [SyncChannelScope]。

  Future<String?> getRootFolderId(SyncChannelScope scope) =>
      _db.getPref(scope.key(_keyRootFolderId));

  Future<void> setRootFolderId(SyncChannelScope scope, String? id) async {
    final String key = scope.key(_keyRootFolderId);
    if (id == null) {
      await _db.deletePrefs(<String>[key]);
      return;
    }
    await _db.putPrefRowUnstamped(key, id);
  }

  Future<Map<String, String>> getFolderCache(SyncChannelScope scope) async {
    final String? raw = await _db.getPref(scope.key(_keyFolderCache));
    if (raw == null) return {};
    return parseUntrusted<Object?, Map<String, String>>(
      'sync folder cache',
      jsonDecode(raw),
      (Object? json) => Map<String, String>.from(json! as Map<String, dynamic>),
    );
  }

  Future<void> setFolderCache(
    SyncChannelScope scope,
    Map<String, String> cache,
  ) async {
    await _db.putPrefRowUnstamped(
      scope.key(_keyFolderCache),
      jsonEncode(cache),
    );
  }

  /// [scope] 通道的云盘内容判型缓存（`CloudLegacyMangaSniffer`）；没有或损坏返回空表。
  Future<Map<String, Object?>> getContentSniffCache(
    SyncChannelScope scope,
  ) async {
    final String? raw = await _db.getPref(scope.key(_keyContentSniffCache));
    if (raw == null) return <String, Object?>{};
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      // 缓存行坏了就当没有缓存：最坏是重新嗅探一遍，不影响任何用户数据。
      return <String, Object?>{};
    }
    return decoded is Map<String, dynamic>
        ? Map<String, Object?>.of(decoded)
        : <String, Object?>{};
  }

  Future<void> setContentSniffCache(
    SyncChannelScope scope,
    Map<String, Object?> entries,
  ) async {
    await _db.putPrefRowUnstamped(
      scope.key(_keyContentSniffCache),
      jsonEncode(entries),
    );
  }

  Future<void> clearFolderCache(SyncChannelScope scope) async {
    await _db.deletePrefs(<String>[
      scope.key(_keyRootFolderId),
      scope.key(_keyFolderCache),
    ]);
  }

  /// 清掉**所有**通道的 folder 缓存（含解耦前的旧全局键）。
  ///
  /// 备份导入用：导入库里带的是**备份来源机**的目录布局，对本机保留下来的后端账号
  /// 全部无效，一条通道都不能留。键目录由 [SyncChannelScope.all] 展开，新增后端
  /// 自动被覆盖。
  Future<void> clearAllFolderCaches() async {
    final List<String> keys = <String>[
      _keyRootFolderId,
      _keyFolderCache,
      for (final SyncChannelScope scope in SyncChannelScope.all) ...<String>[
        scope.key(_keyRootFolderId),
        scope.key(_keyFolderCache),
      ],
    ];
    await _db.deletePrefs(keys);
  }

  /// 一次性清理解耦前的**全局** folder 缓存键（BUG-1576 迁移）。
  ///
  /// 迁移语义是**丢弃而不是搬运**：这两个键的值此刻已经无法归因到任何一条通道
  /// （双通道 sweep 里谁最后写的就是谁的，正是本 bug 的成因），把它搬进任何一个
  /// 槽位都等于把污染固化下来。而它本身是**纯缓存**：根目录由
  /// `findOrCreateRootFolder` 按名查找/创建、书文件夹由 `ensureBookFolder` 按名
  /// 解析，丢了只是下一轮同步多几次目录解析，不丢任何用户数据（切后端时本来就
  /// 会 [clearFolderCache]，见 `applyBackupBackendChange`）。
  ///
  /// 幂等：键已不存在时是 no-op。
  Future<void> migrateFolderCacheToPerChannel() async {
    await _db.deletePrefs(<String>[_keyRootFolderId, _keyFolderCache]);
  }

  // ── Sync settings ─────────────────────────────────────────────────

  /// 升级前这台设备是否开着词典 / 本地音频的自动同步（任一为真即算）。
  /// 只被那条一次性告知读；确认后经 [acknowledgeLegacyAssetAutoSync] 归零。
  Future<bool> hadLegacyAssetAutoSync() async =>
      await _db.getPrefTyped<bool>(_keyLegacySyncDictionary, false) ||
      await _db.getPrefTyped<bool>(_keyLegacySyncLocalAudio, false);

  /// 用户已看过告知：把两个废弃键写 false，提示不再出现。
  /// 写 false 而不是删行——`Preferences` 没有删除接口，写值不需要动已发布 schema。
  Future<void> acknowledgeLegacyAssetAutoSync() async {
    await _db.setPrefTyped<bool>(_keyLegacySyncDictionary, false);
    await _db.setPrefTyped<bool>(_keyLegacySyncLocalAudio, false);
  }

  Future<bool> isSyncStatsEnabled() =>
      _db.getPrefTyped<bool>(_keySyncStats, true);
  Future<void> setSyncStatsEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keySyncStats, v);

  /// 云备份通道「同步收藏夹」（收藏词 + 收藏句及它们的删除墓碑，BUG-2421）。
  /// 缺行时继承旧键 [isSyncStatsEnabled]（拆开关前两族由 `sync_stats_enabled` 一把管），
  /// 不复位关过旧开关的存量用户；显式写过后与 [isSyncStatsEnabled] 互相独立。
  Future<bool> isSyncFavoritesEnabled() =>
      _interconnectAggregateFlag(_keySyncFavorites);
  Future<void> setSyncFavoritesEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keySyncFavorites, v);

  Future<bool> isSyncAudioBookEnabled() async => true;
  Future<void> setSyncAudioBookEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keySyncAudioBook, true);

  /// 是否同步有声书文件（音频 + 字幕包）。默认 false：包大，需用户显式开启。
  Future<bool> isSyncAudioBookFilesEnabled() =>
      _db.getPrefTyped<bool>(_keySyncAudioBookFiles, false);
  Future<void> setSyncAudioBookFilesEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keySyncAudioBookFiles, v);

  /// 是否上传本地视频文件到云 `__videos__/` 命名空间（多端库联合视图 §2.6）。
  /// 默认 false：视频体积 / 流量大，须用户显式 opt-in。与 syncAudioBookFiles 同为
  /// 行为开关，不进 [deviceLocalPrefKeys]（当作用户设置，随备份跨设备恢复）。
  Future<bool> isSyncVideoFilesEnabled() =>
      _db.getPrefTyped<bool>(_keySyncVideoFiles, false);
  Future<void> setSyncVideoFilesEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keySyncVideoFiles, v);

  /// **云同步通道**的自动同步开关（默认关：云盘流量 / 配额由用户显式 opt-in）。
  ///
  /// 反馈 5nWEirdCs2 起它只管云通道；互联通道读自己的
  /// [isInterconnectAutoSyncEnabled]。
  Future<bool> isAutoSyncEnabled() =>
      _db.getPrefTyped<bool>(_keyAutoSync, false);

  /// 写云通道开关前先把互联开关落成显式值（[isInterconnectAutoSyncEnabled] 的
  /// 一次性迁移）：否则一个从没碰过两个开关的用户此刻关掉云同步，互联开关的「继承
  /// 旧值」判据就会把这次写入当成历史意愿，把互联也跟着关掉——两个开关从此不再独立。
  Future<void> setAutoSyncEnabled(bool v) async {
    await isInterconnectAutoSyncEnabled();
    await _db.setPrefTyped<bool>(_keyAutoSync, v);
  }

  /// **互联通道**的自动同步开关（反馈 5nWEirdCs2）。默认开：互联页向用户承诺统计 /
  /// 收藏「与已配对设备双向合并、默认开启」，而合并只发生在同步轮次里；互联通道的
  /// 重内容上传开关又全默认关，自动轮次只搬进度、统计、收藏、合集这类轻量数据。
  ///
  /// 迁移（只迁一次，读即落盘）：本键缺行时按旧的全局开关 [_keyAutoSync]
  /// （拆开关前它同时管两条通道）**是否存在**决定——
  /// - 旧键缺行 = 用户从没动过自动同步 → 取新默认 true；
  /// - 旧键有行 = 用户显式设过 → 继承它的值（关过的老用户升级后不被静默打开）。
  ///
  /// 判据只看「偏好行是否存在」，不看值是否等于默认。结论当场写进本键，此后旧键再怎么
  /// 写（用户只想关云同步）都不再影响互联；[setAutoSyncEnabled] 写旧键前也先调本方法
  /// 落盘，堵住「迁移还没发生就先写了旧键」的窗口。
  Future<bool> isInterconnectAutoSyncEnabled() async {
    if (await _db.getPref(_keyInterconnectAutoSync) != null) {
      return _db.getPrefTyped<bool>(_keyInterconnectAutoSync, true);
    }
    final bool migrated = await _db.getPref(_keyAutoSync) == null
        ? true
        : await isAutoSyncEnabled();
    await _db.setPrefTyped<bool>(_keyInterconnectAutoSync, migrated);
    return migrated;
  }

  Future<void> setInterconnectAutoSyncEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectAutoSync, v);

  /// 复习（SRS）数据的自动同步（反馈 VNz9dsLeIy，默认开）。关掉后复习数据不再在后台同步：常规同步
  /// 通道之后的复习步骤、本机写入后的推送、互联快速通道（已配对设备有新数据立刻同步）、本机作为主机
  /// 收到写入后的同步都不跑；只剩牌组列表「立即同步」、AnkiConnect `sync` 与进入复习页的节流同步
  /// （`srs_sync_scheduler.dart`）。只管复习数据，书 / 视频进度等常规同步不受影响。
  Future<bool> isSrsAutoSyncEnabled() =>
      _db.getPrefTyped<bool>(_keySrsAutoSync, true);

  Future<void> setSrsAutoSyncEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keySrsAutoSync, v);

  /// 「与 Hoshi/ッツ 共享 Google Drive」开关。默认关（老用户云端数据留在隐藏
  /// appDataFolder 原地不动）。

  /// 某条通道上次**整轮**同步完成的时刻（自动同步冷却窗判据）。
  ///
  /// 按通道分槽（BUG-1580）：解耦前是单份全局键，两条通道各写各的、却被
  /// [sync_auto_trigger] 的一次冷却判定当成同一个闸——云通道刚跑完就把互联通道
  /// 一起压住 5 分钟，反之亦然；一条通道失败重试也会被另一条的成功戳压制。
  ///
  /// 迁移：本槽位无值时回落解耦前的全局键（升级后第一轮不会因为「新键为空」而把
  /// 刚同步过的通道当成从未同步、立刻再跑一轮）。写侧只写本槽位。
  Future<int?> getLastSyncMs(SyncChannelScope scope) async {
    final s =
        await _db.getPref(scope.key(_keyLastSyncMs)) ??
        await _db.getPref(_keyLastSyncMs);
    return s == null ? null : int.tryParse(s);
  }

  Future<void> setLastSyncMs(SyncChannelScope scope, int ms) =>
      _setString(scope.key(_keyLastSyncMs), ms.toString());

  /// 本端上次**成功**合集同步的毫秒戳（多端库联合视图 §2.3：合集同步引擎的
  /// 因果基线——removedAt/deletedAt 晚于它的墓碑才是「新闻」，早于它的墓碑视为
  /// 本端已裁决过、成员/合集仍在即代表之后重加/重建）。0 = 从未同步过。
  /// 设备本地（[deviceLocalPrefKeys]）：它描述「本设备见过共享清单到什么时刻」，
  /// 随备份跨设备会让新设备把没见过的墓碑误判为旧闻而复活成员。
  ///
  /// 按通道分槽（BUG-1579）：云通道、互联 client 通道、以及本机作为互联 host 收到
  /// 对端 POST 时的合并，三方原先读写**同一个键**。双通道下的具体后果是：互联对端
  /// 推来的「成员移出墓碑」被云通道刚推进过的基线判成旧闻 → 引擎按「活胜」撤销这
  /// 次移出 → 再回传给 host，用户的移出操作被自己另一条通道悄悄撤销。因果基线描述
  /// 的是「本端相对**某一个远端**见过什么」，三条轴必须各记各的。
  ///
  /// 迁移：本槽位无值时回落解耦前的全局键作初值（升级后第一轮不会把所有历史墓碑
  /// 当成新闻重裁一遍）。写侧只写本槽位。
  Future<int> getCollectionsSyncBaselineMs(SyncChannelScope scope) =>
      readCollectionsSyncBaselineMs(_db, scope);

  Future<void> setCollectionsSyncBaselineMs(SyncChannelScope scope, int ms) =>
      writeCollectionsSyncBaselineMs(_db, scope, ms);

  /// 基线判不准新旧、但本机已裁决过的合集墓碑（BUG-6803，
  /// `collection_settled_tombstones.dart`）。设备本地、按通道分槽。
  Future<Set<CollectionTombstoneId>> getSettledCollectionTombstones(
    SyncChannelScope scope,
  ) async => decodeSettledTombstones(
    await _db.getPrefTyped<String>(
      collectionSettledTombstonesPrefKey(scope),
      '',
    ),
  );

  Future<void> setSettledCollectionTombstones(
    SyncChannelScope scope,
    Set<CollectionTombstoneId> settled,
  ) => _db.setPrefTyped<String>(
    collectionSettledTombstonesPrefKey(scope),
    encodeSettledTombstones(settled),
  );

  /// 7c 视频刮削元数据增量拉取基线：上次从该通道见过的最大 host `updatedAt`
  /// （毫秒）。0 = 从未拉过（全量）。设备本地、按通道分槽。
  Future<int> getVideoMetadataSyncSinceMs(SyncChannelScope scope) async {
    final String? s = await _db.getPref(
      scope.key(_keyVideoMetadataSyncSinceMs),
    );
    return s == null ? 0 : int.tryParse(s) ?? 0;
  }

  /// 与基线成对的账：host 的作品各落到了本机哪个目标上。
  Future<VideoMetadataPullLedger> getVideoMetadataPullLedger(
    SyncChannelScope scope,
  ) async => VideoMetadataPullLedger.decode(
    await _db.getPrefTyped<String>(videoMetadataPullLedgerPrefKey(scope), ''),
  );

  /// 基线与账一起写（同一事务）：换了 host 时账换成新 host 的而基线还是旧 host 的，
  /// 新 host 上更早刮好的作品就再也拉不到。
  Future<void> saveVideoMetadataPull(
    SyncChannelScope scope, {
    required int sinceMs,
    required VideoMetadataPullLedger ledger,
  }) => _db.transaction(() async {
    await _setString(
      scope.key(_keyVideoMetadataSyncSinceMs),
      sinceMs.toString(),
    );
    await _db.setPrefTyped<String>(
      videoMetadataPullLedgerPrefKey(scope),
      ledger.encode(),
    );
  });

  /// 流媒体书拉取基线：上次从该通道见过的最大 host 拥有时刻（毫秒，host 时钟）。
  /// 0 = 从未拉过（全量）。设备本地、按通道分槽。
  Future<int> getStreamVideoPullSinceMs(SyncChannelScope scope) async =>
      _parseStreamVideoPullSinceMs(
        await _db.getPref(scope.key(_keyStreamVideoPullSinceMs)),
      );

  /// [getStreamVideoPullSinceMs] 的快照版：从一份已读好的整表偏好（`getAllPrefs`）里
  /// 取，不再查库。视频进度 sweep 开头本来就读整表偏好，拉取基线顺手从里面拿。
  static int streamVideoPullSinceMsFromPrefs(
    SyncChannelScope scope,
    Map<String, String> prefs,
  ) => _parseStreamVideoPullSinceMs(
    prefs[scope.key(_keyStreamVideoPullSinceMs)],
  );

  static int _parseStreamVideoPullSinceMs(String? s) =>
      s == null ? 0 : int.tryParse(s) ?? 0;

  Future<void> setStreamVideoPullSinceMs(SyncChannelScope scope, int ms) =>
      _setString(scope.key(_keyStreamVideoPullSinceMs), ms.toString());

  /// 删除墓碑消费的因果基线（毫秒）。远端删除标记 deletedAt 晚于它才弹逐条确认；
  /// 早于它视为本设备已处理过、不再反复弹。0 = 从未消费过。设备本地
  /// （[deviceLocalPrefKeys]），随备份跨设备会让新设备把老墓碑误判为新闻反复骚扰。
  ///
  /// 按通道分槽（BUG-1579）：**推送**基线早就是互联通道专属的独立键（见
  /// [getDeletionTombstonesPushBaselineMs] 的理由——「两个通道各记各的账」），消费侧
  /// 却仍是一份全局键，两边不对称。后果：用户在云通道的确认框里处理完一批删除、
  /// 基线被推到 T，互联对端此前那批 deletedAt < T 的墓碑就此永远不再弹确认——那些
  /// 条目在本机留了下来，而用户以为「所有设备都删了」。消费轴按通道拆开后与推送轴
  /// 同形。
  ///
  /// 迁移：本槽位无值时回落解耦前的全局键作初值（升级后不会把用户早已复核过的老
  /// 墓碑重新当成新闻、逐条再弹一遍）。写侧只写本槽位。
  Future<int> getDeletionTombstonesBaselineMs(SyncChannelScope scope) async {
    final String? s =
        await _db.getPref(scope.key(_keyDeletionTombstonesBaselineMs)) ??
        await _db.getPref(_keyDeletionTombstonesBaselineMs);
    return s == null ? 0 : int.tryParse(s) ?? 0;
  }

  Future<void> setDeletionTombstonesBaselineMs(
    SyncChannelScope scope,
    int ms,
  ) => _setString(scope.key(_keyDeletionTombstonesBaselineMs), ms.toString());

  /// 只提交这次对话框展示的版本。复核可能排队，旧窗口最后关闭也不能倒退。
  Future<void> recordDeletionReviews(Iterable<DeletionReview> reviews) =>
      _db.transaction(() async {
        final Map<String, Map<String, int>> byDimension =
            <String, Map<String, int>>{};
        for (final DeletionReview review in reviews) {
          final Map<String, int> versions = byDimension[review.dimension] ??=
              await _db.getSyncBaselinesForDimension(review.dimension);
          if ((versions[review.asset] ?? 0) >= review.version) continue;
          await _db.setSyncBaseline(
            review.asset,
            review.dimension,
            review.version,
          );
          versions[review.asset] = review.version;
        }
      });

  /// 删除墓碑**推送**的因果基线（毫秒，互联通道专用）。本地墓碑 deletedAt 晚于它才
  /// 推给对端 host；早于它视为本设备已推过、不再重复请求。0 = 从未推送过。
  ///
  /// 单一全局键（不按 host 分）：互联是 host/client 模型且 client 侧后端是单例
  /// [InterconnectSyncBackend.instance]，实际只对一个 host 推送；消费侧基线
  /// （[getDeletionTombstonesBaselineMs]）也是同样的全局口径，两侧保持一致。
  /// 设备本地（[deviceLocalPrefKeys]），理由见键定义处注释。
  Future<int> getDeletionTombstonesPushBaselineMs() async {
    final String? s = await _db.getPref(_keyDeletionTombstonesPushBaselineMs);
    return s == null ? 0 : int.tryParse(s) ?? 0;
  }

  Future<void> setDeletionTombstonesPushBaselineMs(int ms) =>
      _setString(_keyDeletionTombstonesPushBaselineMs, ms.toString());

  // ── Desktop OAuth credentials ──────────────────────────────────────

  Future<String?> getDesktopCredentials() async {
    final encoded = await _db.getPref(_keyDesktopCredentials);
    return encoded != null ? _decodeSecret(encoded) : null;
  }

  Future<void> setDesktopCredentials(String? json) async {
    if (json == null) {
      await _deleteKey(_keyDesktopCredentials);
      return;
    }
    await _setString(_keyDesktopCredentials, _encodeSecret(json));
  }

  Future<void> clearDesktopSession() async {
    await _deleteKey(_keyDesktopCredentials);
  }

  // ── Backend type ───────────────────────────────────────────────────

  Future<SyncBackendType> getBackendType() async =>
      backendTypeOfStored(await _db.getPref(_keyBackendType));

  /// [backendTypePrefKey] 存着的原值解码成后端类型（没存 / 认不出 = Google Drive）。异步读
  /// [getBackendType] 与偏好缓存的同步读共用这一份解码。
  static SyncBackendType backendTypeOfStored(String? raw) {
    if (raw == null) return SyncBackendType.googleDrive;
    for (final SyncBackendType type in SyncBackendType.values) {
      if (type.name == raw) return type;
    }
    return SyncBackendType.googleDrive;
  }

  /// 互联角色判据（`interconnect_role.dart`）读的偏好键：设置页从偏好缓存读、同步层经
  /// [interconnectRolePrefRows] 从库读的都是这几把。
  static const List<String> interconnectRolePrefKeys = <String>[
    interconnectEnabledPrefKey,
    serverEnabledPrefKey,
    fushiClientUrlsPrefKey,
    cloudSyncEnabledPrefKey,
    backendTypePrefKey,
  ];

  /// [interconnectRolePrefKeys] 在库里的原值（没存的键不在结果里）。同步层手里只有库、
  /// 没有已装载的偏好缓存，互联角色判据经它拼出与设置页同形的输入。
  Future<Map<String, String>> interconnectRolePrefRows() async =>
      <String, String>{
        // 键逐个写明（不遍历 [interconnectRolePrefKeys]）：读的键要在调用点静态可解，
        // 偏好键登记守卫才查得到；与清单的一致由 `interconnect_role_test.dart` 对账。
        if (await _db.getPref(interconnectEnabledPrefKey) case final String raw)
          interconnectEnabledPrefKey: raw,
        if (await _db.getPref(serverEnabledPrefKey) case final String raw)
          serverEnabledPrefKey: raw,
        if (await _db.getPref(fushiClientUrlsPrefKey) case final String raw)
          fushiClientUrlsPrefKey: raw,
        if (await _db.getPref(cloudSyncEnabledPrefKey) case final String raw)
          cloudSyncEnabledPrefKey: raw,
        if (await _db.getPref(backendTypePrefKey) case final String raw)
          backendTypePrefKey: raw,
      };

  /// 云盘账号状态的进程内「已变更」广播：换了云备份后端（[setBackendType]）、登出
  /// （`signOutSyncBackend`：设置页按钮、`config run sync.account_status op=sign_out`、
  /// 鉴权失效后的自动登出）都会 bump。账号行收到后重新查登录状态，不靠只在
  /// initState 查一次的旧值。
  static final ValueNotifier<int> syncAccountRevision = ValueNotifier<int>(0);

  Future<void> setBackendType(SyncBackendType type) async {
    await _setString(_keyBackendType, type.name);
    syncAccountRevision.value++;
  }

  /// 云备份通道总开关，与 [isInterconnectEnabled] 对称。默认 true：开关出现前云通道
  /// 「只要选了后端就恒尝试」，缺行时保持这一既有行为。
  ///
  /// 关掉后 `enabledSyncChannelBackends` 不再列出云备份那一格，于是常规同步（自动 /
  /// 手动）、复习同步（`runOnAuthenticatedSyncChannels`）、资产传输、云端远端占位卡
  /// 都不再碰云盘。**只停用、不登出**：后端选择与凭据原样保留，重新打开即接着用。
  Future<bool> isCloudSyncEnabled() =>
      _db.getPrefTyped<bool>(_keyCloudSyncEnabled, true);

  Future<void> setCloudSyncEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyCloudSyncEnabled, v);

  /// [type] 这条通道在本机**是否已配置**（凭据/地址已落盘）。
  ///
  /// 纯本地 preferences 读，**零网络**——调用点包括删除确认弹窗这类不许做 IO 的 UI
  /// 路径，绝不能改成去探测连通性（互联后端的 `restoreAuth` 会探测地址）。
  ///
  /// 语义是「配置过」而非「此刻连得上」：离线时删东西、勾「从所有设备删除」，墓碑
  /// 留在本地等下次同步发布，这是正确行为，不该因为当下离线就把选项藏起来。
  ///
  /// 穷尽 switch 无 default：新增后端时编译器强制在此表态，避免新后端被默默当成
  /// 「未配置」而让用户失去删除传播选项。
  ///
  /// googleDrive 移动端的登录态由 google_sign_in 插件自己持有、不落本表，所以它多认
  /// 一个 [getRootFolderId]（同步真跑过一次就有），剩下的缺口由调用方 OR 上后端的
  /// 内存态 `isAuthenticated` 补齐（见 `hasDeletionPropagationChannel`）。
  Future<bool> hasStoredBackendConfig(SyncBackendType type) async {
    bool present(String? v) => v != null && v.isNotEmpty;
    switch (type) {
      case SyncBackendType.googleDrive:
        // BUG-1576：这里读的必须是 **Drive 自己那格** 的根 folderId。用全局键时，
        // 一台从未登录过 Drive 的设备只要跑过一轮互联同步，全局键里就躺着互联对端
        // 的 URL，于是「云已配置」为真 → `hasDeletionPropagationChannel` 放行
        // 「从所有设备删除」→ 用户以为删干净了，实际没有任何云通道去发布墓碑。
        return present(await getDesktopCredentials()) ||
            present(
              await getRootFolderId(
                SyncChannelScope.forBackendType(SyncBackendType.googleDrive),
              ),
            );
      case SyncBackendType.webDav:
        return present(await getWebDavUrl());
      case SyncBackendType.ftp:
        return present(await getFtpHost());
      case SyncBackendType.sftp:
        return present(await getSftpHost());
      case SyncBackendType.dropbox:
        return present(await getDropboxToken());
      case SyncBackendType.oneDrive:
        return present(await getOneDriveToken());
      case SyncBackendType.fushiServer:
        // 互联通道（本机作为 client 连别人）：已填对端地址。别人连本机那一向（本机当主机、
        // 对端经 `/api/tombstones` 读走墓碑）不是这条通道的配置，由
        // `hasDeletionPropagationChannel` 按主机角色另算（[hasPairedClientDevices]）。
        return (await getFushiClientUrls()).isNotEmpty;
    }
  }

  /// 有没有已配对到本机主机的设备（它们会来读本机的墓碑等）。零网络，库表读。
  Future<bool> hasPairedClientDevices() async =>
      (await pairedInterconnectDevices(_db)).isNotEmpty;

  /// 一次性迁移：把已废弃的 "SMB"(实为 WebDAV 网关) 配置并入 WebDAV，并删除全部
  /// `sync_smb_*` 死键。仅当对应 WebDAV 字段为空时才搬运，绝不覆盖用户已有的
  /// WebDAV 配置。幂等：无 SMB 数据时是 no-op。
  ///
  /// 键名是迁移自己的存量常量（[_keyLegacySmbUrl] 等），与已随后端删除的 SMB 符号
  /// 无关。
  Future<void> migrateSmbToWebDav() async {
    final String? backend = await _db.getPref(_keyBackendType);
    if (backend == 'smb') {
      // All-or-nothing: only seed WebDAV from SMB when there's no existing
      // WebDAV config at all. Avoids a hybrid (URL from one source, password
      // from the other) when the user had configured both.
      final bool hasWebDav = (await _db.getPref(_keyWebDavUrl)) != null;
      if (!hasWebDav) {
        final String? smbUrl = await _db.getPref(_keyLegacySmbUrl);
        final String? smbUser = await _db.getPref(_keyLegacySmbUsername);
        // 密码以 base64 存储，原样搬运（不解码再编码，避免双重编码）。
        final String? smbPass = await _db.getPref(_keyLegacySmbPassword);
        if (smbUrl != null) await _setString(_keyWebDavUrl, smbUrl);
        if (smbUser != null) await _setString(_keyWebDavUsername, smbUser);
        if (smbPass != null) await _setString(_keyWebDavPassword, smbPass);
        webDavCredentialsRevision.value++;
      }
      await setBackendType(SyncBackendType.webDav);
    }

    for (final String k in const <String>[
      _keyLegacySmbUrl,
      _keyLegacySmbUsername,
      _keyLegacySmbPassword,
      'sync_smb_host',
      'sync_smb_share',
      'sync_smb_domain',
    ]) {
      await _deleteKey(k);
    }
  }

  /// 一次性幂等迁移：把「互联=互斥的 backendType==fushiServer 单选」旧模型迁到
  /// 独立的 [isInterconnectEnabled] 开关（互联与云备份不再冲突，可并存）。
  ///
  /// 旧模型里选互联意味着 `sync_backend_type == 'fushiServer'`（配对设备时也会被
  /// 强写成这个值，见 interconnect UI）。迁移：这类用户置互联开关为 true，并把
  /// backendType 迁到云默认 googleDrive（未认证时云通道自动 no-op），使升级后互联
  /// 照常跑、且不再占着「云后端选择」这个位置。互联自身的持久化字段（serverEnabled
  /// / clientUrls / token 等）本就独立存储，无需搬运。
  ///
  /// 一次性：迁移过一次后（[_keyInterconnectBackendMigrated] 落盘）永远 no-op。
  /// 这点是硬要求而非优化——解耦后用户仍可主动把云备份后端选成互联（互联页的
  /// 「用互联做备份后端」按钮，把备份写到已配对对端而不是云盘）。若迁移继续只看
  /// 「backendType 是不是 fushiServer」，这个用户选择会在下次启动被当成旧数据
  /// 抹回 googleDrive，按钮变成重启即失效的假开关。
  ///
  /// 必须在任何 [getBackendType]（未知值静默回落 googleDrive）之前、init 期跑一次。
  /// 用原始 key 字符串读取 backendType，独立于枚举符号的存亡。
  Future<void> migrateInterconnectBackendToToggle() async {
    if (await _db.getPrefTyped<bool>(_keyInterconnectBackendMigrated, false)) {
      return;
    }
    final String? backend = await _db.getPref(_keyBackendType);
    if (backend == SyncBackendType.fushiServer.name) {
      await setInterconnectEnabled(true);
      await _setString(_keyBackendType, SyncBackendType.googleDrive.name);
    }
    // 无论本机是否真有旧数据要搬，都记「迁移已跑过」：新装用户同样只有这一次窗口，
    // 之后的 backendType 一律是用户的真实选择。
    await _db.setPrefTyped<bool>(_keyInterconnectBackendMigrated, true);
  }

  // ── Content sync ──────────────────────────────────────────────────

  Future<bool> isSyncContentEnabled() =>
      _db.getPrefTyped<bool>(_keySyncContent, false);
  Future<void> setSyncContentEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keySyncContent, v);

  /// 云通道「上传漫画文件」。键从未写过时继承 [isSyncContentEnabled]。
  Future<bool> isSyncMangaContentEnabled() async {
    if (await _db.getPref(_keySyncMangaContent) == null) {
      return isSyncContentEnabled();
    }
    return _db.getPrefTyped<bool>(_keySyncMangaContent, false);
  }

  Future<void> setSyncMangaContentEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keySyncMangaContent, v);

  // ── 互联通道专属上传开关（BUG-988） ────────────────────────────────
  // 只作用于互联通道（[_runSyncChannel] 的 isInterconnect==true），与上面的云备份
  // sync_*_enabled 完全解耦；默认 false，让用户独立控制「要不要把本设备内容上传到
  // 互联对端」，不被「启用互联连接」自动裹挟。位置/统计等轻量进度仍走共享开关（跨设备
  // 续读是互联本意），此处仅拆「重内容」三类：书籍/内容、有声书文件、视频文件（词典
  // 已无自动同步开关，见 BUG-2762）。

  Future<bool> isInterconnectSyncContentEnabled() =>
      _db.getPrefTyped<bool>(_keyInterconnectSyncContent, false);
  Future<void> setInterconnectSyncContentEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectSyncContent, v);

  /// 互联通道「上传漫画文件」。键从未写过时继承
  /// [isInterconnectSyncContentEnabled]。
  Future<bool> isInterconnectSyncMangaContentEnabled() async {
    if (await _db.getPref(_keyInterconnectSyncMangaContent) == null) {
      return isInterconnectSyncContentEnabled();
    }
    return _db.getPrefTyped<bool>(_keyInterconnectSyncMangaContent, false);
  }

  Future<void> setInterconnectSyncMangaContentEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectSyncMangaContent, v);

  Future<bool> isInterconnectSyncAudioBookFilesEnabled() =>
      _db.getPrefTyped<bool>(_keyInterconnectSyncAudioBookFiles, false);
  Future<void> setInterconnectSyncAudioBookFilesEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectSyncAudioBookFiles, v);

  Future<bool> isInterconnectSyncVideoFilesEnabled() =>
      _db.getPrefTyped<bool>(_keyInterconnectSyncVideoFiles, false);
  Future<void> setInterconnectSyncVideoFilesEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectSyncVideoFiles, v);

  /// host 侧：是否允许已配对设备读取 / 写入本机「配置文件」（Profile）。
  ///
  /// 端点还要求 TLS + 已配对 peer token；本开关是**用户意图**那一道，默认关。
  Future<bool> isInterconnectProfileTransferEnabled() =>
      _db.getPrefTyped<bool>(_keyInterconnectProfileTransfer, false);
  Future<void> setInterconnectProfileTransferEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectProfileTransfer, v);

  /// host 侧：是否允许已配对设备跟随本机账户自动登录（默认开）。
  Future<bool> isInterconnectLeaderboardLinkHostEnabled() =>
      _db.getPrefTyped<bool>(_keyInterconnectLeaderboardLinkHost, true);
  Future<void> setInterconnectLeaderboardLinkHostEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectLeaderboardLinkHost, v);

  /// host 侧「我的设备」标记与设备钥匙指纹（实现与无头服务端共用，见引擎
  /// `interconnect_owner_devices.dart`）。
  InterconnectOwnerDeviceStore get _ownerDevices =>
      InterconnectOwnerDeviceStore(_db);

  /// host 侧：被标记为「我的设备」的已配对 peer（peerId 集合）。
  Future<Set<String>> getOwnerDevicePeerIds() =>
      _ownerDevices.ownerDevicePeerIds();

  /// 标记 / 取消一台已配对 peer 为「我的设备」。返回最终是否为「我的设备」。
  ///
  /// 标记要求这台 peer 配对时证明过设备钥匙（[getPeerDeviceKeyFingerprints] 里有它）；
  /// 没证明过的（旧版 client / 没上报设备钥匙）标不上，返回 false。
  Future<bool> setOwnerDevicePeer(String peerId, bool owner) =>
      _ownerDevices.setOwnerDevicePeer(peerId, owner);

  /// host 侧：配对时验签通过的设备公钥指纹（peerId → fingerprint）。
  Future<Map<String, String>> getPeerDeviceKeyFingerprints() =>
      _ownerDevices.deviceKeyFingerprints();

  /// 记下 / 清掉一台 peer 的已验签设备公钥指纹（null = 本次配对没证明设备钥匙）。
  Future<void> setPeerDeviceKeyFingerprint(
    String peerId,
    String? fingerprint,
  ) => _ownerDevices.setDeviceKeyFingerprint(peerId, fingerprint);

  /// 持 [token] 的已配对 peer 是否被标记为「我的设备」（token 不属于任何现存 peer = false）。
  /// 同时要求这台 peer 有已验签的设备钥匙记录：标记集合里的 peerId 不能单独生效。
  Future<bool> isOwnerDevicePeerToken(String token) =>
      _ownerDevices.isOwnerDevicePeerToken(token);

  /// client 侧：本机无账户时是否跟随已配对设备自动登录（默认开）。
  Future<bool> isLeaderboardFollowPairedLoginEnabled() =>
      _db.getPrefTyped<bool>(_keyLeaderboardFollowPairedLogin, true);
  Future<void> setLeaderboardFollowPairedLoginEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyLeaderboardFollowPairedLogin, v);

  /// host 侧：是否允许已配对设备远程更新本机 app（`/api/host/update`）。
  ///
  /// 端点另有已配对 peer token + 一次性 nonce 几道门（不按来源网络区分）；本开关是
  /// **用户意图**那一道，默认关。
  Future<bool> isInterconnectRemoteUpdateEnabled() =>
      _db.getPrefTyped<bool>(_keyInterconnectRemoteUpdate, false);
  Future<void> setInterconnectRemoteUpdateEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectRemoteUpdate, v);

  /// 互联通道「共享统计」：阅读/观看时长、字数、逐时桶、查词与制卡计数。关掉后本设备
  /// 既不把统计推给对端，也不把对端统计折进本地——两个方向一起停，否则「关了还在收」
  /// 会让本地统计继续被对端撑大，用户看到的仍是没关掉。
  ///
  /// **缺键时继承旧开关 [isSyncStatsEnabled]**，不是硬编码 true。拆开关前互联的
  /// 统计/收藏就是由 `sync_stats_enabled` 一刀切代管的（那是个**无 visible 门控、
  /// 文案就叫「同步统计」的用户可见开关**）。存量用户把它关掉 = 明示「别同步我的
  /// 统计」；新键硬编码默认 true 会让升级后第一轮互联 sweep 就把统计 + 收藏词句推给
  /// 对端并把对端的折回本地，用户零操作、零提示 —— never break userspace。只有用户
  /// **真的动过互联那个新开关**（新键有行才成立）时才用新值。
  Future<bool> isInterconnectSyncStatsEnabled() =>
      _interconnectAggregateFlag(_keyInterconnectSyncStats);
  Future<void> setInterconnectSyncStatsEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectSyncStats, v);

  /// 设备级「同步浏览历史」：浏览器历史（及清除历史的墓碑）是否进聚合快照，云备份
  /// 与互联两条通道共用；host 侧也按它决定是否发出 / 接收历史。**缺行 = 关**——历史
  /// 不跟「共享收藏夹」走（书签仍跟收藏走），已开共享收藏的存量用户升级后不会零操作
  /// 就把整份浏览轨迹推出去。设备本地键（见 [deviceLocalPrefKeys]）。
  Future<bool> isWebHistorySyncEnabled() => readWebHistorySyncEnabled(_db);
  Future<void> setWebHistorySyncEnabled(bool v) =>
      _db.setPrefTyped<bool>(kSyncWebHistoryPrefKey, v);

  /// 设备级「同步设置」（反馈 AWp-0BtDDv）：可移植的偏好设置（见
  /// `PortableSettingsPolicy`）是否随云备份 / 互联两条通道跨设备同步。**缺行 = 关**：
  /// 开了以后别的设备上改的设置会覆盖这台的，升级不能替用户默默打开。设备本地键——
  /// 从别的设备恢复备份不得替这台设备打开「接收别人的设置」。
  Future<bool> isSettingsSyncEnabled() =>
      _db.getPrefTyped<bool>(kSyncSettingsEnabledPrefKey, false);

  ///
  /// 开关本身不携带合并状态：打开（含关掉再开）后每一轮都按每项的真实修改时刻
  /// LWW（见 `settingsToAdopt`），没有「首次以远端为准」的重置。
  Future<void> setSettingsSyncEnabled(bool v) =>
      _db.setPrefTyped<bool>(kSyncSettingsEnabledPrefKey, v);

  /// 合并导入备份时是否也并入备份里的可移植设置（`PortableSettingsPolicy`，按每项
  /// 的修改时刻取较新者）。**缺行 = 关**：合并导入一直以来的承诺是「只添加内容、
  /// 不动本机设置」，升级不能悄悄改掉这条语义。覆盖导入的「导入设置」不受它影响。
  Future<bool> isBackupMergeSettingsEnabled() =>
      _db.getPrefTyped<bool>(kBackupMergeSettingsPrefKey, false);
  Future<void> setBackupMergeSettingsEnabled(bool v) =>
      _db.setPrefTyped<bool>(kBackupMergeSettingsPrefKey, v);

  /// 互联通道「共享收藏夹」：收藏词 + 收藏句（以及它们的删除墓碑，取消收藏要能
  /// 跨端传播）。与统计同为聚合快照的一半，但语义不同——收藏是用户挑出来的内容，
  /// 值得独立开关。同样双向一起停；缺键时同样继承旧的 [isSyncStatsEnabled]
  /// （收藏族拆开关前也归它管，见 [isInterconnectSyncStatsEnabled] 的说明）。
  Future<bool> isInterconnectSyncFavoritesEnabled() =>
      _interconnectAggregateFlag(_keyInterconnectSyncFavorites);
  Future<void> setInterconnectSyncFavoritesEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectSyncFavorites, v);

  /// 聚合快照两族（统计 / 收藏）互联侧开关的统一读法：新键有行就用新值，缺行则
  /// 回退到拆开关前代管它们的旧键 `sync_stats_enabled`（其自身默认 true）。
  @rawPrefAccess
  Future<bool> _interconnectAggregateFlag(String key) async {
    if (await _db.getPref(key) == null) return isSyncStatsEnabled();
    return _db.getPrefTyped<bool>(key, true);
  }

  /// 互联 service-config 同步（host 的外部服务 API key / 服务配置随互联下发）。
  /// 默认 true = 既有行为不变；关掉后本设备不再向 host 请求 service-config，
  /// 已导入的值保持原样（不回滚——那是用户此刻正在用的配置）。
  /// client 侧：是否接收 host 共享的服务器来源与插件（默认开）。
  Future<bool> isInterconnectSourceShareEnabled() =>
      _db.getPrefTyped<bool>(_keyInterconnectSourceShareSync, true);
  Future<void> setInterconnectSourceShareEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectSourceShareSync, v);

  /// host 侧：是否把本机的服务器来源与插件共享给「我的设备」（默认开）。
  Future<bool> isInterconnectSourceShareHostEnabled() =>
      _db.getPrefTyped<bool>(_keyInterconnectSourceShareHost, true);
  Future<void> setInterconnectSourceShareHostEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectSourceShareHost, v);

  /// client 侧：是否也接收 host 共享的插件包（默认关，见 [_keyInterconnectSourceSharePlugins]）。
  Future<bool> isInterconnectSourceSharePluginsEnabled() =>
      _db.getPrefTyped<bool>(_keyInterconnectSourceSharePlugins, false);
  Future<void> setInterconnectSourceSharePluginsEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectSourceSharePlugins, v);

  /// host 侧：主人勾选共享的来源（`kind/id`）。坏值当空（= 不共享），不会因解析失败多发。
  Future<Set<String>> getInterconnectSourceShareHostItems() async {
    final String raw = await _db.getPrefTyped<String>(
      _keyInterconnectSourceShareHostItems,
      '',
    );
    if (raw.isEmpty) return <String>{};
    try {
      final Object? decoded = jsonDecode(raw);
      return <String>{
        if (decoded is List)
          for (final Object? k in decoded)
            if (k is String && k.isNotEmpty) k,
      };
    } on FormatException {
      return <String>{};
    }
  }

  /// 勾选 / 取消勾选一条（[key] = `kind/id`）。
  Future<void> setInterconnectSourceShareHostItem(
    String key, {
    required bool shared,
  }) async {
    final Set<String> items = await getInterconnectSourceShareHostItems();
    if (shared ? !items.add(key) : !items.remove(key)) return;
    await _db.setPrefTyped<String>(
      _keyInterconnectSourceShareHostItems,
      jsonEncode(<String>[...items]..sort()),
    );
  }

  Future<bool> isInterconnectServiceConfigSyncEnabled() =>
      _db.getPrefTyped<bool>(_keyInterconnectServiceConfigSync, true);
  Future<void> setInterconnectServiceConfigSyncEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectServiceConfigSync, v);

  // ── WebDAV / FTP / SFTP credentials ───────────────────────────────

  /// 三套服务器凭据各自的进程内「已变更」广播（与 [interconnectEnabledRevision]
  /// 同一范式）。凭据的写入口不止设置页表单：`config run sync.<webdav|ftp|sftp>_config`、
  /// 后端登出清凭据（FTP / SFTP 的 signOut）都会写；表单若只在 initState 读一次，
  /// 开着页面时就一直显示旧值，用户再改任一字段还会把整份旧值存回去、覆盖刚写入的
  /// 新值。bump 放在**每个写方法**里，谁写都不会漏发；消费方收到后重读真值。
  static final ValueNotifier<int> webDavCredentialsRevision =
      ValueNotifier<int>(0);

  /// FTP 凭据（含端口与 TLS）的变更广播，见 [webDavCredentialsRevision]。
  static final ValueNotifier<int> ftpCredentialsRevision = ValueNotifier<int>(
    0,
  );

  /// SFTP 凭据（含端口与私钥）的变更广播，见 [webDavCredentialsRevision]。
  static final ValueNotifier<int> sftpCredentialsRevision = ValueNotifier<int>(
    0,
  );

  /// 写一格凭据并发 [revision] 广播：凭据写方法只经这里落盘。
  static Future<void> _writeCredential(
    ValueNotifier<int> revision,
    Future<void> write,
  ) async {
    await write;
    revision.value++;
  }

  /// 有值写、null 删的凭据格（机密按 [_encodeSecret] 编码后存）。
  Future<void> _setCredential(
    ValueNotifier<int> revision,
    String key,
    String? value, {
    bool secret = false,
  }) => _writeCredential(
    revision,
    value == null
        ? _deleteKey(key)
        : _setString(key, secret ? _encodeSecret(value) : value),
  );

  Future<String?> getWebDavUrl() => _db.getPref(_keyWebDavUrl);
  Future<void> setWebDavUrl(String? url) =>
      _setCredential(webDavCredentialsRevision, _keyWebDavUrl, url);

  Future<String?> getWebDavUsername() => _db.getPref(_keyWebDavUsername);
  Future<void> setWebDavUsername(String? username) =>
      _setCredential(webDavCredentialsRevision, _keyWebDavUsername, username);

  Future<String?> getWebDavPassword() async {
    final encoded = await _db.getPref(_keyWebDavPassword);
    return encoded != null ? _decodeSecret(encoded) : null;
  }

  Future<void> setWebDavPassword(String? password) => _setCredential(
    webDavCredentialsRevision,
    _keyWebDavPassword,
    password,
    secret: true,
  );

  // ── Encoding ─────────────────────────────────────────────────────

  static String _encodeSecret(String value) => base64Encode(utf8.encode(value));

  static String _decodeSecret(String encoded) {
    try {
      return utf8.decode(base64Decode(encoded));
    } catch (_) {
      return encoded;
    }
  }

  // ── OneDrive credentials ────────────────────────────────────────

  static const _keyOneDriveToken = 'sync_onedrive_token';

  Future<String?> getOneDriveToken() async {
    final encoded = await _db.getPref(_keyOneDriveToken);
    return encoded != null ? _decodeSecret(encoded) : null;
  }

  Future<void> setOneDriveToken(String? token) async {
    if (token == null) {
      await _deleteKey(_keyOneDriveToken);
      return;
    }
    await _setString(_keyOneDriveToken, _encodeSecret(token));
  }

  // ── Dropbox credentials ─────────────────────────────────────────

  static const _keyDropboxToken = 'sync_dropbox_token';

  Future<String?> getDropboxToken() async {
    final encoded = await _db.getPref(_keyDropboxToken);
    return encoded != null ? _decodeSecret(encoded) : null;
  }

  Future<void> setDropboxToken(String? token) async {
    if (token == null) {
      await _deleteKey(_keyDropboxToken);
      return;
    }
    await _setString(_keyDropboxToken, _encodeSecret(token));
  }

  // ── FTP credentials ─────────────────────────────────────────────

  static const _keyFtpHost = 'sync_ftp_host';
  static const _keyFtpPort = 'sync_ftp_port';
  static const _keyFtpUsername = 'sync_ftp_username';
  static const _keyFtpPassword = 'sync_ftp_password';
  static const _keyFtpUseTls = 'sync_ftp_use_tls';

  Future<String?> getFtpHost() => _db.getPref(_keyFtpHost);
  Future<void> setFtpHost(String? v) =>
      _setCredential(ftpCredentialsRevision, _keyFtpHost, v);
  Future<int> getFtpPort() => _db.getPrefTyped<int>(_keyFtpPort, 21);
  Future<void> setFtpPort(int v) => _writeCredential(
    ftpCredentialsRevision,
    _db.setPrefTyped<int>(_keyFtpPort, v),
  );
  Future<String?> getFtpUsername() => _db.getPref(_keyFtpUsername);
  Future<void> setFtpUsername(String? v) =>
      _setCredential(ftpCredentialsRevision, _keyFtpUsername, v);

  Future<String?> getFtpPassword() async {
    final encoded = await _db.getPref(_keyFtpPassword);
    return encoded != null ? _decodeSecret(encoded) : null;
  }

  Future<void> setFtpPassword(String? v) =>
      _setCredential(ftpCredentialsRevision, _keyFtpPassword, v, secret: true);

  Future<bool> isFtpTlsEnabled() =>
      _db.getPrefTyped<bool>(_keyFtpUseTls, false);
  Future<void> setFtpTlsEnabled(bool v) => _writeCredential(
    ftpCredentialsRevision,
    _db.setPrefTyped<bool>(_keyFtpUseTls, v),
  );

  // ── SFTP credentials ────────────────────────────────────────────

  static const _keySftpHost = 'sync_sftp_host';
  static const _keySftpPort = 'sync_sftp_port';
  static const _keySftpUsername = 'sync_sftp_username';
  static const _keySftpPassword = 'sync_sftp_password';
  static const _keySftpPrivateKey = 'sync_sftp_private_key';

  Future<String?> getSftpHost() => _db.getPref(_keySftpHost);
  Future<void> setSftpHost(String? v) =>
      _setCredential(sftpCredentialsRevision, _keySftpHost, v);
  Future<int> getSftpPort() => _db.getPrefTyped<int>(_keySftpPort, 22);
  Future<void> setSftpPort(int v) => _writeCredential(
    sftpCredentialsRevision,
    _db.setPrefTyped<int>(_keySftpPort, v),
  );
  Future<String?> getSftpUsername() => _db.getPref(_keySftpUsername);
  Future<void> setSftpUsername(String? v) =>
      _setCredential(sftpCredentialsRevision, _keySftpUsername, v);

  Future<String?> getSftpPassword() async {
    final encoded = await _db.getPref(_keySftpPassword);
    return encoded != null ? _decodeSecret(encoded) : null;
  }

  Future<void> setSftpPassword(String? v) => _setCredential(
    sftpCredentialsRevision,
    _keySftpPassword,
    v,
    secret: true,
  );

  Future<String?> getSftpPrivateKey() async {
    final encoded = await _db.getPref(_keySftpPrivateKey);
    return encoded != null ? _decodeSecret(encoded) : null;
  }

  Future<void> setSftpPrivateKey(String? v) => _setCredential(
    sftpCredentialsRevision,
    _keySftpPrivateKey,
    v,
    secret: true,
  );

  // ── Fushi Server config ─────────────────────────────────────────

  /// 互联总开关的偏好键。读值走 [isInterconnectEnabled]；要同步读的地方（「制卡到已配对设备」
  /// 生效判据 `mine_to_server_gate.dart`）经偏好缓存按这个名字读。
  static const interconnectEnabledPrefKey = 'sync_interconnect_enabled';

  /// 「旧互联后端 → 独立开关」迁移的一次性完成标记。见
  /// [migrateInterconnectBackendToToggle]：迁移过去靠「backendType 不再是
  /// fushiServer」当哨兵，于是用户之后主动把备份后端设回互联（互联页的
  /// 「用互联做备份后端」按钮）会在下次启动被迁移当成旧数据再改回 googleDrive。
  /// 用独立标记记「本机已迁移过」，让迁移真正只跑一次。
  static const _keyInterconnectBackendMigrated =
      'sync_interconnect_backend_migrated';

  /// 「本机作为互联主机」开关的偏好键。读值走 [isServerEnabled]；同步读的地方同上。
  static const serverEnabledPrefKey = 'sync_server_enabled';
  static const _keyServerPort = 'sync_server_port';
  static const _keyServerPassword = 'sync_server_password';
  static const _keyDeviceId = 'sync_device_id';

  /// 「本机作为制卡落地设备」开关打开的时刻（毫秒）；0 = 关。跨设备中转按它与远端
  /// 认领比大小决定谁是落地设备（后打开者胜），见 `PendingMineRelay`。设备本地。
  static const _keyPendingMineLandingClaimedAt =
      'sync_pending_mine_landing_claimed_at';

  Future<int> getPendingMineLandingClaimedAt() =>
      _db.getPrefTyped<int>(_keyPendingMineLandingClaimedAt, 0);

  /// 打开时记下此刻（作为新的认领），关闭写 0。
  Future<void> setPendingMineLanding(bool enabled) => _db.setPrefTyped<int>(
    _keyPendingMineLandingClaimedAt,
    enabled ? DateTime.now().millisecondsSinceEpoch : 0,
  );
  static const _keyLanRequiresPin = 'sync_lan_requires_pin';
  static const _keyServerTlsEnabled = 'sync_server_tls_enabled';
  static const _keyInterconnectPublicUrls = kInterconnectPublicUrlsPref;
  static const _keyInterconnectP2pEnabled = kInterconnectP2pEnabledPref;
  static const _keyInterconnectP2pSecret = kInterconnectP2pSecretPref;
  static const _keyInterconnectP2pRelayUrls = kInterconnectP2pRelayUrlsPref;

  /// Single source of truth for the default Fushi sync-server port.
  /// 38765 is in the IANA User Ports range (1024–49151) but unassigned and
  /// clear of the crowded 8xxx dev-server band and the 49152+ ephemeral range,
  /// so initial bind conflicts are unlikely. Referenced everywhere the default
  /// is needed so the value can never drift between call sites.
  static const int defaultServerPort = 38765;

  /// 互联总开关，独立于 [getBackendType]（云备份后端选择）。为 true 时互联作为
  /// 一条独立的同步/端到端通道运行——连接对端、远端查词/音频/占位卡 live 数据源、
  /// 以及与云备份并行的元数据同步通道——与用户选的云后端并存、互不排斥。
  ///
  /// 历史上互联是 `SyncBackendType.fushiServer` 这个互斥单选项；已由
  /// [migrateInterconnectBackendToToggle] 迁移到本独立布尔开关。默认 false。
  Future<bool> isInterconnectEnabled() =>
      _db.getPrefTyped<bool>(interconnectEnabledPrefKey, false);

  /// 互联总开关的进程内「已变更」广播（BUG-1560）。
  ///
  /// 这个开关有两个写入口——同步设置页的「启用互联」开关和库页来源视图里的互联
  /// 虚拟来源行——而两边各自还缓存着一份内存态（设置页的 `_SyncSettingsState` 按
  /// AppModel 缓存、`load()` 一辈子只跑一次；来源视图在 initState 读一次）。谁写
  /// 完都不通知对方，另一边就一直显示旧值、互联各 section 的显隐也跟着错，直到
  /// 重启 app。
  ///
  /// 真值只有一个——preferences 里那一位；本 notifier 只是它的变更广播。bump 放在
  /// **唯一的写方法** [setInterconnectEnabled] 里，所以再多写入口也不可能漏发通知
  /// （消费方 re-read 真值，不信广播里的载荷，故没有第二份真相）。
  static final ValueNotifier<int> interconnectEnabledRevision =
      ValueNotifier<int>(0);

  Future<void> setInterconnectEnabled(bool v) async {
    await _db.setPrefTyped<bool>(interconnectEnabledPrefKey, v);
    interconnectEnabledRevision.value++;
  }

  Future<bool> isServerEnabled() =>
      _db.getPrefTyped<bool>(serverEnabledPrefKey, false);
  Future<void> setServerEnabled(bool v) =>
      _db.setPrefTyped<bool>(serverEnabledPrefKey, v);
  Future<int> getServerPort() =>
      _db.getPrefTyped<int>(_keyServerPort, defaultServerPort);
  Future<void> setServerPort(int v) => _db.setPrefTyped<int>(_keyServerPort, v);

  /// TODO-961 取舍 A：LAN 自动发现的对端是否仍需 PIN 才能配对。默认 false=
  /// 自家局域网免 PIN（公网入站恒强制，与本开关无关，见配对协议
  /// [FushiPairingProtocol.computePinRequired]）。
  /// host 侧用户填写的公网 / 反代 / DDNS 地址（有序，可多条）。经
  /// `/api/capabilities` 的地址集公布给已配对 client 自动学习
  /// （docs/specs/2026-09-28-interconnect-remote-reach.md §1）。设备本地：这是
  /// 「这台机器在外网叫什么」，换一台机器就不对了。
  Future<List<String>> getInterconnectPublicUrls() async {
    return decodeInterconnectPublicUrls(
      await _db.getPref(_keyInterconnectPublicUrls),
    );
  }

  Future<void> setInterconnectPublicUrls(List<String> urls) async {
    final List<String> cleaned = <String>[
      for (final String u in urls)
        if (u.trim().isNotEmpty) u.trim(),
    ];
    if (cleaned.isEmpty) {
      await _deleteKey(_keyInterconnectPublicUrls);
      return;
    }
    await _setString(_keyInterconnectPublicUrls, jsonEncode(cleaned));
  }

  /// host 侧「允许经 P2P 隧道远程连接」（默认关，见 [kInterconnectP2pEnabledPref]）。
  Future<bool> isInterconnectP2pEnabled() =>
      _db.getPrefTyped<bool>(_keyInterconnectP2pEnabled, false);
  Future<void> setInterconnectP2pEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyInterconnectP2pEnabled, v);

  /// 本机 iroh 私钥（设备本地；同一把钥匙出现在两台设备上就是同一个 NodeId）。
  Future<String?> getInterconnectP2pSecret() async {
    final String? encoded = await _db.getPref(_keyInterconnectP2pSecret);
    return encoded != null ? _decodeSecret(encoded) : null;
  }

  Future<void> setInterconnectP2pSecret(String v) =>
      _setString(_keyInterconnectP2pSecret, _encodeSecret(v));

  /// 自建 iroh-relay 地址（空 = iroh 默认公共中继）。
  Future<List<String>> getInterconnectP2pRelayUrls() async =>
      decodeInterconnectPublicUrls(
        await _db.getPref(_keyInterconnectP2pRelayUrls),
      );

  Future<void> setInterconnectP2pRelayUrls(List<String> urls) async {
    final List<String> cleaned = <String>[
      for (final String u in urls)
        if (u.trim().isNotEmpty) u.trim(),
    ];
    if (cleaned.isEmpty) {
      await _deleteKey(_keyInterconnectP2pRelayUrls);
      return;
    }
    await _setString(_keyInterconnectP2pRelayUrls, jsonEncode(cleaned));
  }

  Future<bool> getLanRequiresPin() =>
      _db.getPrefTyped<bool>(_keyLanRequiresPin, false);
  Future<void> setLanRequiresPin(bool v) =>
      _db.setPrefTyped<bool>(_keyLanRequiresPin, v);

  /// TODO-961 M1：host 是否以 HTTPS（自签证书 + 指纹钉扎）对外服务。默认 false=
  /// 明文 HTTP 老路径（Never break userspace：现有 LAN 用户升级后行为不变，直到
  /// 主动开 TLS）。开启后 [FushiSyncServerController] 用 [FushiTlsIdentityStore]
  /// 起 TLS 并在配对响应里回传指纹供 client TOFU 钉扎。
  Future<bool> getServerTlsEnabled() =>
      _db.getPrefTyped<bool>(_keyServerTlsEnabled, false);
  Future<void> setServerTlsEnabled(bool v) =>
      _db.setPrefTyped<bool>(_keyServerTlsEnabled, v);

  /// TODO-961 B 段：全新设备**首次**启用 hosting 时默认打开 TLS。判据是
  /// preferences 表里 [_keyServerTlsEnabled] 与 [serverEnabledPrefKey] 两个 key 都
  /// **从未写入过**——存量 hosting（或曾 hosting）设备至少写过 serverEnabled，
  /// 显式设置过 TLS 的更不动，保持明文现状（Never break userspace）。
  /// 返回是否真的应用了默认值（供 UI 同步开关显示）。
  Future<bool> applyFirstHostingTlsDefault() async {
    if (await _db.getPref(_keyServerTlsEnabled) != null) return false;
    if (await _db.getPref(serverEnabledPrefKey) != null) return false;
    await setServerTlsEnabled(true);
    return true;
  }

  Future<String?> getServerPassword() async {
    final encoded = await _db.getPref(_keyServerPassword);
    return encoded != null ? _decodeSecret(encoded) : null;
  }

  Future<void> setServerPassword(String? v) async {
    if (v == null) {
      await _deleteKey(_keyServerPassword);
      return;
    }
    await _setString(_keyServerPassword, _encodeSecret(v));
  }

  /// Stable per-install identifier used to (a) advertise this device over the
  /// LAN and (b) filter our own service out of discovery results. Generated
  /// once on first use and persisted; never overwritten by a backup import.
  Future<String> getOrCreateDeviceId() async {
    final existing = await _db.getPref(_keyDeviceId);
    if (existing != null && existing.isNotEmpty) return existing;
    final String id = FushiSyncServer.generateToken();
    await _setString(_keyDeviceId, id);
    return id;
  }

  /// client 侧：本机互联设备钥匙（首次使用时生成并落设备本地偏好）。配对时用它签
  /// host 下发的会话 nonce（`interconnect_device_key.dart`）。存的值坏了就换一把新的：
  /// 只影响之后的配对能否被标成「我的设备」，已配对关系（per-peer token）不受影响。
  ///
  /// 存储取舍：与 iroh P2P 私钥同样落 app 私有目录下的偏好表，靠设备本地清单 + 凭据红线挡住
  /// 备份 / 导出外带。仓内现在有 flutter_secure_storage（2026-10-29 为音乐插件凭据保险库的数据
  /// 密钥引入，见 `media/music/plugin/music_plugin_vault_key.dart`），这两把钥匙尚未迁过去。
  Future<InterconnectDeviceKey> getOrCreateInterconnectDeviceKey() =>
      loadOrCreateInterconnectDeviceKey(_db);

  // ── 媒体服务器（Jellyfin / Emby / Plex） ─────────────────────────────

  /// v1 单服务器键（一条 [JellyfinServerConfig] JSON）。只在 [getJellyfinServers]
  /// 的一次性迁移里读，此后不再写；常量保留是为了黑名单与迁移代码引用同一字面量。
  static const _keyJellyfinServer = 'sync_jellyfin_server';

  /// v2 多服务器键：JSON 数组，每项 [MediaServerConfig.toJson]。列表顺序 =
  /// 用户添加顺序（视频页「媒体服务器」栏目一台一张卡片按此排）。键名带
  /// `jellyfin` 是历史名（冻结）：Plex 等其它类型也落在这个数组里，按 `kind`
  /// 字段区分，缺字段 = Jellyfin。
  static const _keyJellyfinServers = 'sync_jellyfin_servers';

  /// 媒体服务器列表的偏好键：给要在登录 / 登出时跟着刷新的消费方挂监听用。
  static const String mediaServersPrefKey = _keyJellyfinServers;

  /// [mediaServersPrefKey] 的原始值 → Jellyfin 家族服务器（偏好已在内存里时同步可读）。
  static List<JellyfinServerConfig> decodeJellyfinServers(String? raw) =>
      <JellyfinServerConfig>[
        for (final MediaServerConfig s in _decodeMediaServers(raw ?? ''))
          if (s is JellyfinServerConfig) s,
      ];

  /// 已登录的全部媒体服务器（Jellyfin 家族 + Plex，按添加顺序）；未配置 → 空列表。
  ///
  /// 与 Jellyfin 共用 [_keyJellyfinServers]（键名冻结不改）：每项按
  /// `kind` 字段经 [decodeMediaServerConfig] 分发，**缺字段按 Jellyfin 读**
  /// （存量数据全是它）。认不出的 `kind` 与脏项逐项丢弃。
  ///
  /// **旧单值键迁移在读路径完成**：列表键不存在而 [_keyJellyfinServer] 存在时，把
  /// 旧值包成单元素列表写进列表键并删旧键。不走 schema migration——这只是 prefs
  /// 表里一行 JSON 的形状变化，读一次就收敛，且旧键脏 JSON 时同样删旧键（它本来
  /// 也读成「未配置」，留着只会让每次读都重跑一遍迁移）。
  ///
  /// 脏项（非 Map / 缺必填字段）逐项丢弃，不整列表作废：一台服务器的配置坏了
  /// 不该把其它几台一起登出。
  Future<List<MediaServerConfig>> getMediaServers() async {
    final String? raw = await _db.getPref(_keyJellyfinServers);
    if (raw != null) return _decodeMediaServers(raw);
    final String? legacy = await _db.getPref(_keyJellyfinServer);
    if (legacy == null) return const <MediaServerConfig>[];
    final JellyfinServerConfig? migrated = _decodeJellyfinServer(legacy);
    final List<MediaServerConfig> servers = <MediaServerConfig>[
      if (migrated != null) migrated,
    ];
    await setMediaServers(servers);
    await _deleteKey(_keyJellyfinServer);
    return servers;
  }

  /// 整表覆盖；空列表 = 删键（全部登出）。
  ///
  /// 登录 / 登出 / 改配置全都经过这里，所以「已不在列表里的服务器，它的远端视频
  /// 清单磁盘缓存一并删掉」也只在这里做一次（[RemoteVideoListStore.retainSources]）。
  Future<void> setMediaServers(List<MediaServerConfig> servers) async {
    if (servers.isEmpty) {
      await _deleteKey(_keyJellyfinServers);
    } else {
      await _setString(
        _keyJellyfinServers,
        jsonEncode(<Map<String, Object?>>[
          for (final MediaServerConfig s in servers) s.toJson(),
        ]),
      );
    }
    // 不等删文件：在册名单在调用时同步生效（之后到的写入照名单丢弃），删文件
    // 本身是缓存清理，不该拖住登录 / 登出。
    unawaited(
      RemoteVideoListStore.retainSources(<String>[
        for (final MediaServerConfig s in servers) s.sourceId,
      ]),
    );
  }

  /// 按 [MediaServerConfig.sourceId] 身份替换（原位，不打乱用户排好的顺序）或追加。
  Future<void> upsertMediaServer(MediaServerConfig config) async {
    final List<MediaServerConfig> servers = await getMediaServers();
    final int index = servers.indexWhere(
      (MediaServerConfig s) => s.sourceId == config.sourceId,
    );
    final List<MediaServerConfig> next = List<MediaServerConfig>.of(servers);
    if (index < 0) {
      next.add(config);
    } else {
      next[index] = config;
    }
    await setMediaServers(next);
  }

  /// 只登出一台（按 [MediaServerConfig.sourceId]）；不在列表里 = no-op。
  Future<void> removeMediaServer(String sourceId) async {
    final List<MediaServerConfig> servers = await getMediaServers();
    final List<MediaServerConfig> next = <MediaServerConfig>[
      for (final MediaServerConfig s in servers)
        if (s.sourceId != sourceId) s,
    ];
    if (next.length == servers.length) return;
    await setMediaServers(next);
  }

  /// 已登录的全部 Jellyfin/Emby 服务器（按添加顺序）；未配置 → 空列表。
  /// = [getMediaServers] 里 [MediaServerKind.jellyfin] 的那些（Plex 不在其中）。
  Future<List<JellyfinServerConfig>> getJellyfinServers() async =>
      <JellyfinServerConfig>[
        for (final MediaServerConfig s in await getMediaServers())
          if (s is JellyfinServerConfig) s,
      ];

  /// 覆盖全部 Jellyfin 家族服务器；**其它类型（Plex）原样保留**在原位。空列表 =
  /// 只登出全部 Jellyfin 家族服务器（整表空了才删键）。
  ///
  /// 保序口径：旧表里 Jellyfin 项的槽位按顺序由 [servers] 依次填入，多出来的
  /// 追加到末尾、少了的槽位删掉；非 Jellyfin 项位置不动。
  Future<void> setJellyfinServers(List<JellyfinServerConfig> servers) async {
    final List<MediaServerConfig> current = await getMediaServers();
    final Iterator<JellyfinServerConfig> replacements = servers.iterator;
    final List<MediaServerConfig> next = <MediaServerConfig>[
      for (final MediaServerConfig s in current)
        if (s is! JellyfinServerConfig)
          s
        else if (replacements.moveNext())
          replacements.current,
    ];
    while (replacements.moveNext()) {
      next.add(replacements.current);
    }
    await setMediaServers(next);
  }

  /// 按 `(serverUrl, userId)` 身份替换或追加一台服务器。
  ///
  /// 身份键走 [JellyfinVideoClient.sourceIdFor]（= 远端清单缓存槽的身份），同一
  /// 账号重复登录只是换令牌 / 改库选择，列表里不会出现第二张同服务器卡片；替换
  /// 保持原位，不把用户排好的顺序打乱。
  Future<void> upsertJellyfinServer(JellyfinServerConfig config) =>
      upsertMediaServer(config);

  /// 只登出一台（按 `(serverUrl, userId)` 身份）；不在列表里 = no-op。
  Future<void> removeJellyfinServer({
    required String serverUrl,
    required String userId,
  }) => removeMediaServer(
    JellyfinVideoClient.sourceIdFor(serverUrl: serverUrl, userId: userId),
  );

  /// 过渡口径：**列表第一项**（多服务器化之前只有一台，「第一台」就是那一台）。
  /// 单远端源架构的消费端（home_video_page `_resolveJellyfinVideoClient`）在改成
  /// 逐台解析前先靠它维持旧行为；新代码一律用 [getJellyfinServers]。
  @Deprecated('Use getJellyfinServers')
  Future<JellyfinServerConfig?> getJellyfinServer() async {
    final List<JellyfinServerConfig> servers = await getJellyfinServers();
    return servers.isEmpty ? null : servers.first;
  }

  /// 过渡口径：`null` = 清空全部 Jellyfin 家族服务器（旧的「登出 = 删键」语义，
  /// 多台时等于全部登出；Plex 不受影响）；非 null = [upsertJellyfinServer]。新代码
  /// 用 [upsertJellyfinServer] / [removeJellyfinServer] 点名操作。
  @Deprecated('Use upsertJellyfinServer / removeJellyfinServer')
  Future<void> setJellyfinServer(JellyfinServerConfig? config) => config == null
      ? setJellyfinServers(const <JellyfinServerConfig>[])
      : upsertJellyfinServer(config);

  static List<MediaServerConfig> _decodeMediaServers(String raw) {
    if (raw.isEmpty) return const <MediaServerConfig>[];
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is List) {
        return <MediaServerConfig>[
          for (final Object? item in decoded)
            if (item is Map<String, dynamic>)
              if (decodeMediaServerConfig(item)
                  case final MediaServerConfig config)
                config,
        ];
      }
    } catch (_) {
      // Best-effort: 脏 JSON 一律当「未配置」（下面返回空表），不弹错也不抛——
      // 这条只是读缓存里的服务器配置，设置页会让用户重新登录。
    }
    return const <MediaServerConfig>[];
  }

  static JellyfinServerConfig? _decodeJellyfinServer(String raw) {
    if (raw.isEmpty) return null;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return JellyfinServerConfig.fromJson(decoded);
      }
    } catch (_) {
      // 同上：旧单值键的脏 JSON 当「未配置」。
    }
    return null;
  }

  // ── Fushi Client (connect to another Fushi instance) ───────────

  /// 配对地址列表（本机作为 client 记住的 host）的偏好键。冻结存量名。读值走
  /// [getFushiClientUrls]；「有没有已配对的 host」经 [hasPairedHostRows] 判。
  static const fushiClientUrlsPrefKey = 'sync_hibiki_client_urls';
  static const _keyFushiClientUrls = fushiClientUrlsPrefKey;
  // v185 退役的旧单地址键与全局回落凭据键：v185 已把它们实体化进地址列表后删除，运行期
  // 不再读写。只留偏好键登记（[_prefKeyDefs]）：旧版本导出的备份里仍可能带着它们，导入
  // 时须按设备本地剔除，不能当普通设置写进本机。
  static const _keyFushiClientUrl = 'sync_hibiki_client_url';
  static const _keyFushiClientToken = 'sync_hibiki_client_token';
  // 视频模块遥控按钮上次选中的 host（hostId）。指向本设备配对的那台电脑，
  // 随备份到别的设备只会指错，属设备本地。
  static const _keyVideoRemoteLastHostId = 'video_remote_last_host_id';

  Future<String?> getVideoRemoteLastHostId() =>
      _db.getPref(_keyVideoRemoteLastHostId);
  Future<void> setVideoRemoteLastHostId(String? hostId) =>
      _setOrDelete(_keyVideoRemoteLastHostId, hostId);

  /// 有序候选地址列表（下标即优先级）。旧单地址键已由 v185 实体化成列表的一行，
  /// 这里不再拿它当种子。
  Future<List<FushiClientUrl>> getFushiClientUrls() async =>
      _fushiClientUrlsOf(await _db.getPref(_keyFushiClientUrls));

  /// [fushiClientUrlsPrefKey] 存着的原值里有没有至少一台已配对的 host（互联 client 角色的
  /// 判据输入，见 `interconnect_role.dart`）。与 [getFushiClientUrls] 同一份解码。
  static bool hasPairedHostRows(String? raw) =>
      _fushiClientUrlsOf(raw).isNotEmpty;

  /// 本机是否至少配对好了一台已启用的互联主机（[hasPairedInterconnectHost]）。
  /// 纯本地读、零网络；只填了地址还没完成配对、凭据被清空或全部停用时返回 false。
  Future<bool> hasPairedInterconnectCredentials() async =>
      hasPairedInterconnectHost(await getFushiClientUrls());

  static List<FushiClientUrl> _fushiClientUrlsOf(String? raw) {
    if (raw == null) return const <FushiClientUrl>[];
    return parseUntrusted(
      'fushi client urls',
      jsonDecode(raw),
      (Object? j) => <FushiClientUrl>[
        for (final Object? e in j! as List<Object?>)
          FushiClientUrl.fromJson((e! as Map).cast<String, dynamic>()),
      ],
    );
  }

  /// [url] 那一行的行内凭据（没有这一行 / 没有凭据 → null）。配对入口重配一条已配对的
  /// 地址时拿它向 host 取证（`FushiPairV2Client.pair(previousCredential:)`）。
  Future<String?> getFushiClientCredential(String url) async {
    for (final FushiClientUrl u in await getFushiClientUrls()) {
      if (u.url == url) return interconnectTokenFor(u);
    }
    return null;
  }

  /// 候选地址列表的进程内「已变更」广播。除了设置页，后台的地址学习
  /// （[InterconnectAddressLearner]）也会写这个列表；设置页若只认自己的内存副本，
  /// 下一次用户编辑就会把刚学到的地址整份覆盖掉。bump 放在**唯一的写方法**
  /// [setFushiClientUrls] 里（与 [interconnectEnabledRevision] 同一范式），消费方
  /// 收到后重读真值。
  static final ValueNotifier<int> fushiClientUrlsRevision = ValueNotifier<int>(
    0,
  );

  /// 配对列表的读-改-写口（与签发凭据 [setFushiClientTokenForUrl] 同一条写路径
  /// [_updatePairing]）。[transform] 返回同一个实例 = 不写盘。
  Future<List<FushiClientUrl>> updateFushiClientUrls(
    List<FushiClientUrl> Function(List<FushiClientUrl> current) transform,
  ) => _updatePairing(urls: transform);

  /// 配对事实（地址列表，每行自带凭据与 hostId）唯一的写路径（批 3 B5）：
  ///
  /// - 读、改、写与键归并全在**一个库事务**里：同一个库上的事务互斥，后台地址学习、
  ///   链接配对、设置页各自的读-改-写不会互相覆盖（并发时后写者把前者的结果、甚至用户
  ///   刚删掉的 host 连同 token 写回来，审查问题 10）。不另设进程级写链——串行化的
  ///   范围就是这个库，别的库（测试里每例一个）的写不会被排在一起。
  /// - 认领实体化（[materializeHostClaims]）：没记 hostId、但有 host 一侧证据（指纹 /
  ///   行内凭据）认得出是哪台的行，写上那台的 hostId——读侧只看行上事实，删除按行上
  ///   hostId 删一台时它随之一起删（`pr4751a`）。
  /// - 查词开关继承（[inheritInterconnectLookupDisabled]）。
  /// - 写入前后两本身份账按 [hostKeyMerges] 算出要并的键（老 host 学到 / 被实体化
  ///   真实 hostId、换了凭据、规范键随老地址增删而变），与配对事实同一事务落盘
  ///   （[mergeHostKeyedState]），任何一步失败都不落。
  /// - [issue]（配对签发凭据，与 [urls] 二选一）拿到写入前的地址列表——「同一台 host」
  ///   按写入前的身份账与 host 一侧的证据判（[applyIssuedInterconnectToken]），被证据
  ///   并入的凭据作用域交给 [hostKeyMerges] 的 `proven`：凭据与按 host 记账的状态按同一个
  ///   判定走。
  /// - [urls] / [issue] 返回同一个实例（且没有可实体化的认领）= 不写盘。
  Future<List<FushiClientUrl>> _updatePairing({
    List<FushiClientUrl> Function(List<FushiClientUrl> current)? urls,
    HostCredentialIssue<FushiClientUrl> Function(List<FushiClientUrl> current)?
    issue,
  }) async {
    assert(urls == null || issue == null, 'urls 与 issue 二选一');
    late final List<HostKeyMerge> merges;
    final (List<FushiClientUrl> after, bool changed) = await _db.transaction(
      () async {
        final List<FushiClientUrl> before = await getFushiClientUrls();
        final HostCredentialIssue<FushiClientUrl>? issued = issue?.call(before);
        final List<FushiClientUrl> edited =
            issued?.rows ?? urls?.call(before) ?? before;
        final List<FushiClientUrl> claimed = materializeHostClaims(
          edited,
          withHostId: (FushiClientUrl u, String hostId) =>
              u.copyWith(hostId: hostId),
        );
        final List<FushiClientUrl> after = identical(claimed, before)
            ? before
            : inheritInterconnectLookupDisabled(before, claimed);
        if (identical(after, before)) return (after, false);
        merges = hostKeyMerges(
          HostIdentityBook<FushiClientUrl>(after),
          before: HostIdentityBook<FushiClientUrl>(before),
          proven: issued?.provenScopes ?? const <CredentialScopeIdentity>{},
        );
        await _writeFushiClientUrls(after);
        // 主库里的搬键与「复习库也要跟着改名」的待办同一事务落盘（host_keyed_state.dart）。
        await mergeHostKeyedState(_db, merges);
        return (after, true);
      },
    );
    if (!changed) return after;
    // 配对列表的观察者要看见新值：调用方外面还套着事务时，等它提交再发。
    _db.afterCommit(() => fushiClientUrlsRevision.value++);
    await _runAfterCommit('SyncRepository._updatePairing');
    return after;
  }

  /// 提交后把独立存储那一半的键归并做掉。它失败不等于配对写入失败（主库已经生效）：
  /// 待办留在主库里，下一次写口或启动归并（[settleHostKeys]）重放，这里只记日志。
  Future<void> _runAfterCommit(String source) async {
    try {
      await runPendingHostKeyAfterCommit(_db);
    } catch (e, stack) {
      ErrorLogService.instance.log(source, e, stack);
    }
  }

  /// 启动时归并：同一份凭据下的多条老地址按旧口径（每条地址各自的伪 id）落库的状态不会
  /// 经历任何一次「写入」，所以启动时把别名并进规范键（[hostKeyMerges]，不带 before）；
  /// v185 把认领实体化成 hostId 的老地址（[FushiClientUrl.aliasMergePending]）的地址键
  /// 一并并进它行上的 hostId；复习库那一半与主库搬键同一事务记成持久待办，标记随之清掉，
  /// 提交后重放全部待办（[runPendingHostKeyAfterCommit]，含写口留下没做完的）。之后的变化
  /// 都由写口 [_updatePairing] 在写入事务里并掉。与写口一样在一个库事务里读列表并归并，
  /// 两者互斥；幂等，失败下次启动重来。
  ///
  /// 由 `AppModel` 在仓库装载后、按 host 记账的服务（词典目录等）启动前调用一次；读身份
  /// 的地方（[getHostIdentityBook]）不触发写——读不该顺带开写事务。
  Future<void> settleHostKeys() async {
    await _db.transaction<void>(() async {
      final List<FushiClientUrl> rows = await getFushiClientUrls();
      final Map<HostIdentity, Set<String>> aliases =
          <HostIdentity, Set<String>>{};
      for (final FushiClientUrl u in rows) {
        final String? hostId = HostIdentity.ownHostIdOf(u);
        if (!u.aliasMergePending || hostId == null) continue;
        (aliases[HostIdentity.hostId(hostId)] ??= <String>{}).addAll(<String>{
          u.url,
          HostIdentity.addressKeyOf(u.url),
        });
      }
      final List<HostKeyMerge> batch = hostKeyMerges(
        HostIdentityBook<FushiClientUrl>(rows),
        aliases: aliases,
      );
      await mergeHostKeyedState(_db, batch);
      // 复习库那一半已作为待办同事务落盘：v185 行标记的使命到此结束。
      if (aliases.isNotEmpty) {
        await _writeFushiClientUrls(<FushiClientUrl>[
          for (final FushiClientUrl u in rows)
            u.aliasMergePending && HostIdentity.ownHostIdOf(u) != null
                ? u.withoutAliasMergePending()
                : u,
        ]);
      }
    });
    await runPendingHostKeyAfterCommit(_db);
  }

  /// 配对地址行的身份账本（[HostIdentityBook]）：需要「这条地址是哪台 host」的地方都
  /// 从它判。按 host 记账的状态只在规范键名下（启动时 [settleHostKeys]、写口
  /// [_updatePairing] 负责归并）。
  @override
  Future<HostIdentityBook<FushiClientUrl>> getHostIdentityBook() async {
    return HostIdentityBook<FushiClientUrl>(await getFushiClientUrls());
  }

  /// 按 host 记账的状态唯一的读-改-写入口（`host_keyed_scope.dart`）：在一个库事务里
  /// （与配对写口 [_updatePairing] 互斥）把 [hostKey] 按现读的配对账本规范化
  /// （[HostIdentityBook.canonicalKeyOf]）后交给 [body]；这台 host 已不在配对列表里
  /// （被忘记 / 来源不可考）→ 放弃这一次，返回 null。写入方不在事务外拿着键整份写回。
  Future<R?> updateHostKeyedState<R>(
    String hostKey,
    Future<R> Function(HostKeyedScope scope) body,
  ) => runInHostKeyedScope<R>(
    _db,
    hostKey: hostKey,
    readBook: getHostIdentityBook,
    body: body,
  );

  /// 整份替换配对列表。与 [updateFushiClientUrls] 同一条写路径（串行化、查词开关继承、
  /// 键归并），没有绕过它的写法。
  Future<void> setFushiClientUrls(List<FushiClientUrl> urls) =>
      updateFushiClientUrls((_) => urls);

  Future<void> _writeFushiClientUrls(List<FushiClientUrl> urls) async {
    if (urls.isEmpty) {
      await _deleteKey(_keyFushiClientUrls);
    } else {
      await _setString(
        _keyFushiClientUrls,
        jsonEncode(urls.map((FushiClientUrl u) => u.toJson()).toList()),
      );
    }
  }

  /// 追加 / 升级一个候选地址（TOFU 指纹记录器）。保持原有顺序与 token 不变，返回最终列表。
  /// 用于 LAN 发现与手动配对：把对端地址加入列表，而不是覆盖整套配置。
  ///
  /// TODO-961 M1（TOFU 接线，设计稿 §3.1 / §3.5）：
  /// - [fingerprint] 非空（https 钉扎指纹）时，把它写进对应条目；这是「首次信任并
  ///   记录」(TOFU) 的落脚点。
  /// - 若该 URL 已存在且**已记录非空指纹**，而本次新指纹与之**不符**，抛
  ///   [FushiFingerprintMismatchException]，**绝不覆盖已存指纹**（疑似 MITM）。
  /// - 已存指纹为空（明文老条目）→ 允许首次写入指纹（http 升级为 https 钉扎）。
  /// - 指纹相同 / 本次 [fingerprint] 为 null（明文 http）→ 幂等：仅补 deviceName。
  Future<List<FushiClientUrl>> addFushiClientUrl(
    String url, {
    String? fingerprint,
    String? deviceName,
  }) {
    final String? incomingFp = (fingerprint != null && fingerprint.isNotEmpty)
        ? fingerprint
        : null;
    // 读改写在 [updateFushiClientUrls] 的串行链里做：与后台地址学习、链接配对、
    // 设置页编辑互斥，谁都不会拿过期快照覆盖别人刚写的条目。
    return updateFushiClientUrls((List<FushiClientUrl> urls) {
      final int existingIdx = urls.indexWhere(
        (FushiClientUrl u) => u.url == url,
      );
      if (existingIdx < 0) {
        return <FushiClientUrl>[
          ...urls,
          FushiClientUrl(
            url: url,
            fingerprintSha256: incomingFp,
            deviceName: deviceName,
          ),
        ];
      }
      final FushiClientUrl existing = urls[existingIdx];
      final String? storedFp = existing.fingerprintSha256;
      // MITM 守卫：已记录非空指纹且新指纹非空且不符 → 拒绝覆盖，抛异常告警。
      if (incomingFp != null &&
          storedFp != null &&
          storedFp.isNotEmpty &&
          !_fingerprintEquals(storedFp, incomingFp)) {
        throw FushiFingerprintMismatchException(
          url: url,
          storedFingerprint: storedFp,
          incomingFingerprint: incomingFp,
        );
      }
      // 指纹处理：已存非空（且与新值归一化相等，否则上面已抛）→ 保留原存值，
      // 不被新写法（大小写/冒号差异）改写；已存为空 → 首次写入新指纹（http→https 升级）。
      final String? nextFp = (storedFp != null && storedFp.isNotEmpty)
          ? storedFp
          : incomingFp;
      final FushiClientUrl upgraded = existing.copyWith(
        fingerprintSha256: nextFp,
        deviceName: deviceName,
      );
      if (upgraded.fingerprintSha256 == existing.fingerprintSha256 &&
          upgraded.deviceName == existing.deviceName) {
        return urls; // 无变化，避免无谓写盘。
      }
      return <FushiClientUrl>[...urls]..[existingIdx] = upgraded;
    });
  }

  /// 指纹相等比较——直接用铉扎层那份归一化（BUG-1557：原本这里自己又写了一遍
  /// 同语义的 norm，两份实现一旦漂开就会出现「铉扎握手过了、TOFU 说不符」）。
  static bool _fingerprintEquals(String a, String b) => fingerprintEquals(a, b);

  /// BUG-1550：用户在设置页手贴凭据——写到配对列表此刻的**每一行**（空 = 清掉各行的
  /// 行内凭据）。与 v185 之前「全局键改成它、同时清掉各行残留的行内凭据」的生效结果相同：
  /// 每条地址都用用户贴的这一份。之后新加的地址不借用它（没有全局回落了），各自配对或再贴。
  /// 经 [_updatePairing]：认领实体化、键归并与写入同一事务。
  Future<void> applyManualFushiClientToken(String? token) {
    final String? v = (token == null || token.isEmpty) ? null : token;
    return _updatePairing(
      urls: (List<FushiClientUrl> urls) {
        if (urls.every((FushiClientUrl u) => interconnectTokenFor(u) == v)) {
          return urls;
        }
        return <FushiClientUrl>[
          for (final FushiClientUrl u in urls) u.withToken(v),
        ];
      },
    );
  }

  /// BUG-1550：把配对拿到的 per-peer token 落在**这一条地址**上（行内凭据；地址行上的
  /// token 让「多台对端各自一份凭据」成立）。
  ///
  /// 53NT7G_tSO：host 按设备只认一份 token（重新配对即作废旧的），所以新 token 同时
  /// 写到**同一台 host 的全部地址**；[hostId]（配对时 ping 回报的身份）让还没归组的
  /// 新地址先按指纹判据归组，[evidence]（host 证明了自己是这条地址旧凭据的签发者）让
  /// 只有凭据作用域的老 host 的其余地址一起换新、并进这台，见
  /// [applyIssuedInterconnectToken]。
  ///
  /// [url] 不在列表里时什么都不写（配对流程会在此之前把地址 append 进去，正常路径
  /// 不会走到）。
  ///
  /// 地址归属闸：[url] 已归另一台 host 而 [reassignOwner] 为 false 时，变换里抛
  /// [InterconnectAddressOwnerConflict]（与 [addFushiClientUrl] 抛
  /// [FushiFingerprintMismatchException] 同一模式），列表不写。
  Future<void> setFushiClientTokenForUrl(
    String url,
    String token, {
    String? hostId,
    bool reassignOwner = false,
    IssuedCredentialEvidence? evidence,
  }) async {
    await _updatePairing(
      issue: (List<FushiClientUrl> urls) => applyIssuedInterconnectToken(
        urls,
        url: url,
        token: token,
        hostId: hostId,
        reassignOwner: reassignOwner,
        evidence: evidence,
      ),
    );
  }

  /// BUG-1557：某条地址已铉扎的证书指纹（未铉扎 / 地址不在列表里 → null）。
  ///
  /// 配对前的 TOFU 比对靠它：**先**拿这个已存值与本次握手所见指纹比，不符就
  /// 当场中止；而不是先把设备名/deviceId 送出去、等 host 都落库了才发现不对。
  Future<String?> getFushiClientFingerprint(String url) async {
    final List<FushiClientUrl> urls = await getFushiClientUrls();
    for (final FushiClientUrl u in urls) {
      if (u.url == url) {
        final String? fp = u.fingerprintSha256;
        return (fp != null && fp.isEmpty) ? null : fp;
      }
    }
    return null;
  }

  /// BUG-1557：清掉某条地址的铉扎指纹（下次配对重新 TOFU）。返回是否真清了。
  ///
  /// [addFushiClientUrl] 的 MITM 守卫故意**绝不覆盖**已存指纹，那就必须给用户一个
  /// 显式的重置入口，否则 host 真换了机器 / 重置了证书时，那条 URL 永远连不上也
  /// 修不好（只能删了重加，而用户根本不知道要那么做）。
  Future<bool> clearFushiClientFingerprint(String url) async {
    bool cleared = false;
    await updateFushiClientUrls((List<FushiClientUrl> urls) {
      final int idx = urls.indexWhere((FushiClientUrl u) => u.url == url);
      if (idx < 0) return urls;
      final FushiClientUrl existing = urls[idx];
      final String? fp = existing.fingerprintSha256;
      if (fp == null || fp.isEmpty) return urls;
      cleared = true;
      // 显式构造而非 copyWith：copyWith 的 `?? this.x` 语义根本清不掉字段。
      return <FushiClientUrl>[...urls]
        ..[idx] = FushiClientUrl(
          url: existing.url,
          enabled: existing.enabled,
          deviceName: existing.deviceName,
          token: existing.token,
          hostId: existing.hostId,
          learned: existing.learned,
          addressKind: existing.addressKind,
          lookupEnabled: existing.lookupEnabled,
          aliasMergePending: existing.aliasMergePending,
        );
    });
    return cleared;
  }

  // ── Device-local key catalog ──────────────────────────────────────

  /// 设备本地的键：导入备份时必须保留在本设备、不能被备份覆盖——后端选择 +
  /// 全部凭据/令牌 + 本机服务器配置 + 互联客户端地址/令牌（含旧单地址键）。从偏好键登记表
  /// 派生（[PrefTrait.deviceLocal]，含 [prefKeyDefs] 与各模块自带的登记），不再手写清单。
  /// `contains(key)` 按生效策略判定（固定键与键族一视同仁），`.keys` / `.families` 是同一个
  /// 集合的枚举形态。
  ///
  /// 故意不在其中：
  /// - 行为开关 `sync_auto_enabled`/`sync_stats_enabled`/`sync_audiobook_enabled`/
  ///   `sync_content_enabled`/`sync_manga_content_enabled` —— 当作用户设置，随备份恢复。
  /// - 有声书播放位置 —— 不在偏好表（v183 起是 `audiobook_progress` 表），随备份恢复。
  /// - folder cache `sync_root_folder_id`/`sync_folder_cache` —— 不还原，下次同步重建。
  static final PrefKeySelection deviceLocalPrefKeys = kFushiPrefRegistry.select(
    PrefTrait.deviceLocal,
  );

  /// 设备本地键里更严的一类：描述**本次安装**的一次性判定 / 迁移结论
  /// （[PrefTrait.installScoped]，固定键与键族一视同仁）。
  ///
  /// 和其余设备本地键一样导出时剔除、不进 Profile 快照 / 分享。导入侧更严：导入
  /// 设置的覆盖恢复（含崩溃恢复重放）会把它们**清掉**——外来值是别的机器的结论，
  /// 本机旧值依据的是恢复前的数据，两者都不留，下次启动按恢复后的数据重新判定
  /// （见 `BackupRestoreService._clearInstallScopedPrefs`）。不导入设置的恢复把设置层
  /// 整层写回本机，判定随之保留。旧版本导出的、还带着这些键的包也靠这一步兜住。
  static final PrefKeySelection installScopedPrefKeys = kFushiPrefRegistry
      .select(PrefTrait.installScoped);

  /// 按通道分槽、且属设备本地的键基名（展开进 [deviceLocalPrefKeys]）。
  ///
  /// 不含 `sync_last_sync_ms`：它解耦前就不在设备本地清单里（冷却戳随备份恢复是
  /// 既有行为），拆键不改变这一点。不含 folder 缓存：那本来就是「不还原、下次同步
  /// 重建」的一类（见上面的排除说明）。
  static const List<String> _perChannelDeviceLocalBases = <String>[
    _keyCollectionsBaselineMs,
    _keyDeletionTombstonesBaselineMs,
    _keyVideoMetadataSyncSinceMs,
    _keyStreamVideoPullSinceMs,
    _keyContentSniffCache,
    // 云后端最近一次取到的账号（BUG-4434）：文件箱进度基线按它挑槽；随备份带到
    // 登着别的账号的设备，邮箱缺失时会挑错槽，且把账号邮箱带进备份。
    syncRemoteAccountPrefBase,
  ];

  /// 按通道分槽的「云后端最近一次取到的账号」键基名（BUG-4434）；完整键见
  /// `syncRemoteAccountPrefKey`（`sync_baseline_scope.dart`）。设备本地。
  static const String syncRemoteAccountPrefBase = 'sync_remote_account';

  /// 同步 / 备份域登记的设备本地键（架构重构 F1）：凡是「只对这台设备成立、绝不随备份 /
  /// 设置同步 / Profile 走」的固定键都在这里声明一次，[deviceLocalPrefKeys]、
  /// [installScopedPrefKeys]、`PrefRedactionPolicy`、`ProfileKeys.isExcludedPref` 全部从
  /// 登记表派生。内置浏览器、页面背景、功能模块的键在各自文件里登记。
  ///
  /// BUG-1579：因果基线拆成 per-channel 键后，这里同步登记「基名 × 全部槽位」
  /// （[_perChannelDeviceLocalBases] × [SyncChannelScope.all]）。漏登的后果不是编译错误
  /// 而是静默泄漏——基线会随备份跨设备携带。
  static final List<PrefKeyDef> prefKeyDefs = <PrefKeyDef>[
    // 不分槽的旧冷却戳：拆成按通道分槽的键后只作 [getLastSyncMs] 的读回退，不再写。
    // 不在设备本地清单里（冷却戳随备份恢复）；名字是 `sync_` 设备通道的形状，不跨设备
    // 同步、不随 Profile（BUG-5990）。
    PrefKey.raw(
      _keyLastSyncMs,
      policy: PrefPolicy.unscoped,
      kind: PrefKind.state,
    ),
    // 已废弃 SMB 后端的存量键（见 [migrateSmbToWebDav]）：迁移读完即删。策略是它们
    // 未登记时按名字形状得到的那一份（`sync_` 设备通道：不同步、不随 Profile；密码按
    // 凭据不出境），登记不改变任何通道的行为。
    PrefKey.raw(
      _keyLegacySmbUrl,
      policy: PrefPolicy.unscoped,
      kind: PrefKind.setting,
    ),
    PrefKey.raw(
      _keyLegacySmbUsername,
      policy: PrefPolicy.unscoped,
      kind: PrefKind.setting,
    ),
    PrefKey.raw(
      _keyLegacySmbPassword,
      policy: PrefPolicy.credentialOnly,
      kind: PrefKind.setting,
    ),
    // 自动备份的节奏、内容与落点（定时还原点，docs/specs/2026-11-25-auto-backup-restore-points.md
    // 第二层）：描述这台设备（自定义文件夹是本机路径）；恢复备份不该替这台设备改掉它的备份设置。
    ...kAutoBackupPrefKeys,
    // 楽天ブックス书籍检索凭据：用户自己注册的应用凭据，只留在这台设备。
    // 楽天ブックス书籍检索凭据：键名没有 api_key / token 形状，必须点名。也在
    // deviceLocalPrefKeys 中。
    // 楽天ブックス书籍检索凭据。
    PrefKey<String>(
      'book_scrape_rakuten_access_key',
      defaultValue: '',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      'book_scrape_rakuten_application_id',
      defaultValue: '',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    // 「同步浏览历史」是这台设备的隐私许可：从另一台设备恢复备份不得替这台设备
    // 打开浏览轨迹外流。
    PrefKey.untyped(
      kSyncWebHistoryPrefKey,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 「同步设置」同理是这台设备「接收别处设置」的许可。
    PrefKey.untyped(
      kSyncSettingsEnabledPrefKey,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 第二块屏启动策略、已同意的副屏与查词显示屏（SecondScreenController 的键）：
    // 描述的是本机硬件，不跟去别的设备。
    PrefKey.untyped(
      'second_screen_mode',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      'second_screen_approved_displays',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      'second_screen_lookup_screen',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 手柄查词模式的开启方式（ControllerLookupStyle）：跟这台设备的手柄走。
    PrefKey.untyped(
      'controller_lookup_style',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // v105 统计按 Profile 隔离：legacy 统计归属 Profile 的值是本库自增 id，
    // 换一台设备就指向别的 Profile，绝不随备份 / Profile 分享出境。
    // v105 统计按 Profile 隔离：legacy 统计家族归属哪个 Profile 是**本库**的
    // 事实（值是本库自增 id），与 active_profile_id 同族。进快照就会被别的
    // Profile 的 applyProfile 剪掉，legacy 历史随即对所有 Profile 可见。
    PrefKey.untyped(
      kStatLegacyProfileIdPrefKey,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 主进程此刻打开的作品会话（值是本库自增配置 id，发给本机弹窗进程镜像）：策略与
    // active_profile_id 同族。弹窗进程从**自己的偏好缓存**读它（`mirrorMainProcessWorkSession`），
    // 只能靠 `prefs_version` 看到变化，所以类别是跨进程状态、写入抬水位。
    PrefKey<String>(
      kWorkProfileSessionPrefKey,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.crossProcessState,
    ),
    // 配置改成「组合」的迁移报告与「还没提示」标记（拍板台 design-combo-node-split 阶段 3）：
    // 描述**本库**那一次迁移（组合名、绑定冲突、复习库结论），与 active_profile_id 同族。
    // 进快照的话切到别的组合会把它剪掉（报告丢失）或把旧报告写回来；跟去别的设备则是
    // 一份与那边配置对不上的报告。
    PrefKey<String>(
      kComboMigrationReportPrefKey,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    PrefKey<bool>(
      kComboMigrationNoticePendingPrefKey,
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 「本版新内容」看到哪个版本：描述这台设备装过的包，跟去别的设备会误判。
    // 「本版新内容」看到哪个版本：描述本机装过的包，与新手引导标志同族。
    PrefKey<String>(
      kWhatsNewSeenVersionPrefKey,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    PrefKey<int>(
      kWhatsNewSeenSeqPrefKey,
      defaultValue: 0,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    PrefKey<String>(
      kWhatsNewCardDismissedVersionPrefKey,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 库页「每行数量」：合适的列数取决于这台设备的屏幕（BUG-4219）。
    PrefKey<String?>(
      kLibraryGridColumnsPrefKey,
      defaultValue: null,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 库页布局出厂判定（G1：新安装 = 拼贴 / 升级上来 = 封面网格 + 待弹选择框）：
    // 本设备一次性的判定结论。不进 Profile 快照 / 备份 / 设置同步，导入时保留本机
    // 值——随推荐包或老 Profile 换进来会把新用户重判成老用户（切网格并弹框）。
    // 有意不放进 [installScopedPrefKeys]：那一类导入时会被清掉、下次启动重判，
    // 而重判在已有书库的数据上必然得出「升级上来」。
    PrefKey.untyped(
      ShellLayoutInstallDefault.prefKey,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 书架文件夹导入「缺字幕就转录」：几个小时的设备端推理，跑不跑得动是这台设备
    // 的事（手机上开着、恢复到没有 ASR 算力的机器上不该跟着开）。同组的总开关
    // `audiobook_auto_transcribe` 是同步的，这一个有意设成设备本地。
    PrefKey<bool>(
      PreferencesRepository.audiobookFolderImportTranscribeKey,
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // Android 桌面小组件的默认隐私：描述这台设备的桌面。
    // Android 桌面小组件的默认隐私：描述这台设备的桌面，不随 Profile 走。
    PrefKey<bool>(
      PreferencesRepository.widgetPrivacyHideTitlesKey,
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<bool>(
      PreferencesRepository.widgetPrivacyHideDefinitionsKey,
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<bool>(
      PreferencesRepository.widgetPrivacyHideProfileKey,
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    kReviewAppBadgePref,
    PrefKey<bool>(
      PreferencesRepository.widgetShowSrsEtaKey,
      defaultValue: true,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 复习同步 v2 的文件夹存储位置：路径是这台设备的磁盘 / 挂载点，换设备恢复带过去没有意义。
    PrefKey<String>(
      PreferencesRepository.srsFolderLocationsKey,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 移除了、本机复习内核还没忘掉的位置：描述的是这台设备的内核状态，与上一项同一个事务写。
    PrefKey<String>(
      PreferencesRepository.srsForgetPendingKey,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 复习同步 v2 里关掉的通道位置：是这台设备「在不在那里同步」的选择，别的设备恢复备份不能替它关 / 开。
    PrefKey<String>(
      PreferencesRepository.srsDisabledLocationsKey,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 首次 v2 同步的确认是这台设备做的：别的设备恢复备份带过来不能替它确认。
    PrefKey<bool>(
      PreferencesRepository.srsSync2MergeConfirmedKey,
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 复习同步 v2 存储位置的加密密钥：凭据，绝不随备份 / Profile 出境（换设备时重新输入口令）。
    // 复习同步 v2 各存储位置的端到端加密密钥（hex）。
    // 复习同步 v2 各存储位置的集合密钥（hex）。
    PrefKey<String>(
      PreferencesRepository.srsLocationKeysKey,
      defaultValue: '',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.state,
    ),
    // 复习首页「已配对设备」的牌组摘要缓存（kSrsHomePairedCachePrefKey）：描述的是这台设备配对的主机与
    // 上次看到的数字，别的设备恢复备份带过来只会画出它没配对的主机。
    PrefKey.untyped(
      'srs_home_paired_cache',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // BUG-3644 统计同步的 Profile 名字别名：键是本库自增 id，同上。
    // BUG-3644 统计同步的 Profile 名字别名：键是本库自增 id，同族。
    PrefKey.untyped(
      kStudyProfileNameAliasesPrefKey,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 待确认队列里「忽略」的作品：元素是本机合集自增 id / 书 uid 拼的作品键，
    // 换一台设备就指向别的作品（反馈 Fbchzxuq6f）。
    PrefKey.untyped(
      kVideoScrapeIgnoredWorksPrefKey,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 书 / 漫画与游戏的同一种忽略（BUG-5283）：键里是本机合集 / 游戏自增 id。
    PrefKey.untyped(
      kBookScrapeIgnoredPrefKey,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    PrefKey.untyped(
      kGameScrapeIgnoredPrefKey,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    PrefKey.untyped(
      _keyBackendType,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 云备份通道开关与上一行的后端选择是同一件事的两半——「这台设备走不走云盘、
    // 走哪个」——而凭据本就设备本地。随备份 / 设置同步漂走会出错：只想在电脑上
    // 保留互联的用户一关，手机恢复备份（或收到同步过来的设置）就跟着静默停掉云备份，
    // 而对只靠云盘同步的设备，这等于用同步本身把同步通道切断。
    PrefKey.untyped(
      _keyCloudSyncEnabled,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 「新下载任务交给哪台互联 host 执行」指向的是本设备配的 host 地址，随备份
    // 到别的设备只会指错（PC 恢复手机的备份后把任务投给它自己）。
    PrefKey<String>(
      kDownloadExecutionHostPrefKey,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 「允许配对设备远程启动游戏」是本机安全开关：从另一台电脑恢复备份不得替
    // 这台电脑打开远程起进程的门。
    PrefKey<bool>(
      kGameStreamRemoteLaunchPrefKey,
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 串流查词栏尺寸按这台设备的屏幕调：平板上调大的值恢复到手机上只会不合身。
    PrefKey<String>(
      kGameStreamLookupLayoutPrefKey,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 串流手柄按键映射按这台设备的手柄配：掌机的映射恢复到手机上没有意义。
    PrefKey<String>(
      kGameStreamButtonProfilePrefKey,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 串流第二块屏开关按这台设备有没有第二块屏选：掌机的选择恢复到手机上没有意义。
    PrefKey<String>(
      kGameStreamSecondScreenPrefKey,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // Windows 悬浮字幕窗口矩形存的是本机物理像素坐标：换一台显示器布局 / DPI
    // 不同的设备恢复，窗口会落到屏幕外或尺寸错位。
    PrefKey.untyped(
      kFloatingLyricWindowRectPrefKey,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 「本机作为制卡落地设备」：换设备恢复备份若把它带过去，就会同时有两台落地设备，
    // 同一张卡被两边各落一次。
    PrefKey.untyped(
      _keyPendingMineLandingClaimedAt,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // Anki 制卡设置：AnkiConnect 地址 / apiKey（明文）/ 本机 Anki 路径都是这台设备的
    // 事实，迁 Drift 之前它活在 SharedPreferences 里，本来就不随备份 / 同步出境。
    // 同形：AnkiSettings JSON 里的 AnkiConnect apiKey 明文。
    // Anki 制卡设置整份 JSON（含 AnkiConnect apiKey）：牌组 / 笔记类型 / 映射等
    // 字段已由 [ankiSettingsToMap] 按字段随 Profile 走；整行进快照的话，切到迁 Drift
    // 之前建的老 Profile 会因「快照里没有这个键」把它删掉，Anki 设置整份清空。
    // （它同时在设备本地名单里，[isExcludedPref] 第一道判定已拦；这里点名防名单漂移。）
    // AnkiSettings JSON 里的 AnkiConnect apiKey（明文）。
    PrefKey.untyped(
      kAnkiSettingsPrefKey,
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    // （旧键 google_drive_hoshi_compat 已由 fushi_core v72 迁移清行：Hoshi 共享
    // 空间功能删除后它无任何读写方；导入的旧备份库开库时同样被清，故无需再列。）
    PrefKey.untyped(
      _keyDesktopCredentials,
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyOneDriveToken,
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyDropboxToken,
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyWebDavUrl,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyWebDavUsername,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyWebDavPassword,
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyFtpHost,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyFtpPort,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyFtpUsername,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyFtpPassword,
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyFtpUseTls,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keySftpHost,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keySftpPort,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keySftpUsername,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keySftpPassword,
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keySftpPrivateKey,
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      serverEnabledPrefKey,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyServerPort,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyServerPassword,
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyDeviceId,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    PrefKey.untyped(
      _keyLanRequiresPin,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyServerTlsEnabled,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyInterconnectPublicUrls,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // P2P：私钥外带 = 两台设备同一个 NodeId；开关与中继是本机的意愿与网络环境。
    PrefKey.untyped(
      _keyInterconnectP2pEnabled,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyInterconnectP2pSecret,
      policy: PrefPolicy.localCredential,
      kind: PrefKind.state,
    ),
    PrefKey.untyped(
      _keyInterconnectP2pRelayUrls,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 互联设备钥匙与「我的设备」：私钥外带 = 两台设备共用一个身份；host 侧的标记 /
    // 指纹描述的是**本机**配对表里的 peer，搬到别的设备上毫无意义（还会串号）。
    kInterconnectDevicePrivateKeyPrefKey,
    ...interconnectOwnershipPrefDefs,
    PrefKey.untyped(
      _keyFushiClientUrls,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyFushiClientToken,
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyFushiClientUrl,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyVideoRemoteLastHostId,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // Jellyfin 服务器绑定含访问令牌，属设备本地凭据，绝不随备份跨设备。旧单值键
    // 与新列表键都列：旧键在迁移前的备份里仍可能存在。
    PrefKey.untyped(
      _keyJellyfinServer,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyJellyfinServers,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 「要不要接收 host 的 service-config（外部服务 API key）」是每台设备自己的
    // 信任决策，跨设备携带会把 A 机的选择强加给 B 机。
    PrefKey.untyped(
      _keyInterconnectServiceConfigSync,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 来源共享的收 / 发开关与账本（记的是「这台设备从哪台 host 收下了哪条来源」）：
    // 都只对这台设备成立。
    PrefKey.untyped(
      _keyInterconnectSourceShareSync,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyInterconnectSourceShareHost,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      _keyInterconnectSourceShareHostItems,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    PrefKey.untyped(
      _keyInterconnectSourceSharePlugins,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      'interconnect_source_share_ledger',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 在线源条目同步账本（拍板台 mY5VWg1nD-）：记的是这台设备的库见过哪些在线条目，
    // 随 Profile 快照 / 备份走会让本机删过的条目被建回、或对端新加的建不出来。
    PrefKey.untyped(
      kOnlineLibraryLedgerPrefKey,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 「当 host 时愿不愿意为对端转码视频」是本机算力的意愿：一台台式机说「可以」，
    // 不代表那台跑着同一份备份的旧笔记本也愿意被烤。
    PrefKey<bool>(
      kInterconnectTranscodeEnabledPref,
      defaultValue: true,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 「当 host 时让不让已配对设备用本机的 AI 额度」同理是这台机器主人的决定。
    PrefKey<bool>(
      kInterconnectAiRelayEnabledPref,
      defaultValue: true,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 合集同步因果基线：描述「本设备见过共享清单到什么时刻」，跨设备携带会让
    // 新设备把没见过的墓碑误判成旧闻而复活成员（见 getCollectionsSyncBaselineMs）。
    // 这两条是**解耦前的全局键**：现值仍被 per-channel 读作迁移初值，故照旧不能
    // 跨设备携带；per-channel 槽位由 _perChannelDeviceLocalBases 展开补上。
    PrefKey.untyped(
      _keyCollectionsBaselineMs,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 删除墓碑消费基线：同理设备本地，跨设备携带会让新设备反复弹老墓碑确认框。
    PrefKey.untyped(
      _keyDeletionTombstonesBaselineMs,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 删除墓碑推送基线：同理设备本地，跨设备携带会让新设备以为自己已经把一批删除
    // 推给过一个它从没连过的 host（漏推 = 对端该删的没删）。
    PrefKey.untyped(
      _keyDeletionTombstonesPushBaselineMs,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // TODO-1961：下载保存根与历史根都是**本机绝对路径**（如 D:\downloads），跨设备
    // 恢复必然指向新机不存在的位置。启动校验会回退默认根并警告（不丢数据），但让它
    // 漂过去只会给用户「我明明设过怎么变了」的困惑，故按设备本地处理不随备份携带。
    // TODO-1961: the download folder (and the history of folders we still have
    // to recognise) describes this device's disks, not a reading profile.
    // Snapshotting it would make a profile switch redirect downloads onto a
    // path that may not even exist on this machine.
    // 第 3 批 D2：两者都是下载根的**定义**（不能相对 `downloads` 根自己表达），库里存
    // 逻辑路径文本（`RootDefinitionShape`）。
    PrefKey<String>(
      'download_save_root',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
      pathShape: kDownloadSaveRootPathShape,
    ),
    PrefKey<String>(
      'download_save_root_history',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
      pathShape: kDownloadSaveRootHistoryPathShape,
    ),
    // 发现/下载闭环：第三方 indexer / 字幕服务配置、下载后端路径映射和受管来源
    // 都描述本机能力。跨设备恢复会携带明文凭据、无效绝对路径或错误 source id。
    // JSON 内含 API key / OpenSubtitles 登录密码；名字本身不含 credential 形状，
    // 必须显式点名。
    PrefKey.untyped(
      'video_resource_torznab_config',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      'video_subtitle_opensubtitles_config',
      defaultValue: '',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    // 用户 BT 站清单：与 Torznab 同类（第三方 indexer 地址，可能带 passkey）。
    // 同形：用户 BT 站清单，地址里可能带站点 passkey。
    PrefKey.untyped(
      'resource_bt_sites',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    // 旧内置 BT 站迁移的已跑标记（冻结，迁移已删）：只描述旧安装，不带到别的设备。
    PrefKey.untyped(
      kBtSitesLegacyMigrationPref,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 用户自配的 AI 提供商：条目里带 base64 的 API key，且本地推理服务（Ollama /
    // LM Studio）的地址是 `http://localhost:11434` 这种只对本机成立的端点。跨设备
    // 恢复既泄付费凭据又指向一台并不在跑的服务。功能映射按 provider id 指向它们，
    // 单独漂过去只会变成一堆悬空 id，故一并设备本地。
    // AI 提供商清单：每条里带 base64 的 API key，键名本身没有 api_key/token 形状，
    // 必须显式点名，否则备份/Profile 分享时会把用户的付费 key 旁路带出设备。
    // 每条 AI 提供商记录里带 base64 的 apiKeyB64。
    PrefKey<String>(
      'ai_providers',
      defaultValue: '',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      'ai_feature_providers',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 外部 AI 操作本机时用到 AI 的部分由谁做：只管这台机器上的 CLI / MCP，与功能映射同口径。
    PrefKey<String>(
      'ai_agent_routes',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 卡片字段 AI 的提示词改动 / 变体与「AI 输出语言」：AI 配置一律设备本地（fushi/CLAUDE.md
    // 「AI 配置设备本地，不进备份 / 同步 / Profile」，用户 2026-11-25 拍板），与提供商、功能映射同一口径。
    PrefKey<String>(
      'ai_field_actions',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      'ai_output_language',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 多 key 轮换的冷却记录：按本机 key 的指纹索引，换台设备全是悬空记录。
    // 跨进程状态：引擎全局 `aiKeyHealthStore` 在每个建了 PreferencesRepository 的进程里
    // 都接到本进程的偏好缓存（`:popup` / 悬浮词典的 AI 请求也从缓存挑 key）。只在冷却
    // 状态真的变了时才写，不是高频写。
    PrefKey.untyped(
      PreferencesRepository.aiKeyHealthPrefKey,
      policy: PrefPolicy.local,
      kind: PrefKind.crossProcessState,
    ),
    // 联网搜索后端：JSON 内含 Brave API key，SearXNG 地址也可能是本机实例。
    // 同形：联网搜索配置 JSON 里的 Brave API key。
    // 联网搜索配置 JSON 里的 Brave API key。
    PrefKey<String?>(
      'ai_web_search',
      defaultValue: null,
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    // 「抓搜索结果网页交给 AI」的同意：同意的是这台设备上配的那个后端，跟着它设备本地。
    PrefKey.untyped(
      'ai_web_search_page_fetch',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 「AI 助手自主联网搜索」的首次确认：同理跟着这台设备配的后端设备本地。
    PrefKey.untyped(
      'ai_agent_web_search',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 「允许已配对设备远程使用 AI 助手」：授权的是这台机器的 AI 指派与操作目录，
    // 只对点它的那台设备成立；漂过去会让另一台设备静默对配对设备开放。
    PrefKey<bool>(
      'ai_agent_for_peers',
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // AI 助手在本机还是远端执行：远端指的是这台设备配对的执行设备，换台设备没有意义。
    PrefKey<String>(
      'ai_agent_executor',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 外部 AI 访问（MCP）的开关与配对令牌摘要：授权的是这台机器上的 MCP 客户端，
    // 漂过去会让另一台设备静默对外开放、或让旧令牌在新设备上生效。
    PrefKey<bool>(
      'ai_mcp_enabled',
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      'ai_mcp_token_sha256',
      defaultValue: '',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.state,
    ),
    // AI 助手接入的外部 MCP server：请求头里可能有 token，本地程序的命令与路径只对
    // 这台机器成立；漂到别的设备既泄凭据又会去拉起一个不存在的程序。
    // 同形：外部 MCP server 清单里 base64 的请求头 / 环境变量值（可能是 token）。
    // 外部 MCP server 清单里 base64 的请求头 / 环境变量值（可能是 token）。
    PrefKey<String>(
      'ai_mcp_client_servers',
      defaultValue: '',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    // 音乐输出设备与独占模式描述的是这台机器的声卡 / DAC：别的设备上同名设备不存在，
    // 独占在另一台机器上会让别的程序静默无声。
    PrefKey<String>(
      'music_audio_device',
      defaultValue: 'auto',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<bool>(
      'music_exclusive_output',
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // Apple Music 账号连接：授权（Apple ID / Music-User-Token）只在授权的那台设备上存在，
    // 漂过去会让另一台设备显示「已连接」却拿不到 token。
    PrefKey<bool>(
      'music_apple_music_connected',
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 漫画 OCR 大模型档位：开了就是「上传漫画页 + 按量计费」，这种同意只对点它的
    // 那台设备成立，漂过去会让另一台配了 AI 的设备静默开始上传。
    PrefKey<String>(
      'manga_ocr_ai_mode',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 视频日语字幕的 AI 校对开关与「会发送什么」的同意：与上一条同理，只对点它的
    // 那台设备成立。分段方式 / MOSS 后端取决于这台机器的显卡，换设备没有意义。
    PrefKey<bool>(
      'video_subtitle_ai_proofread',
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<bool>(
      'video_subtitle_ai_consented',
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 画面参考（AI 校对时附上视频画面）与它的同意：发图的同意同样只对点它的那台设备成立。
    PrefKey<bool>(
      'video_subtitle_ai_frames',
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // AI 校对的另外两样参考：其它语言字幕、专名表。
    PrefKey<bool>(
      'video_subtitle_ai_other_subtitles',
      defaultValue: true,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<bool>(
      'video_subtitle_ai_glossary',
      defaultValue: true,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<bool>(
      'video_subtitle_ai_frames_consented',
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 合集 / 单集选的字幕专名表：键里有本库自增的合集 id，换台设备指向别的合集。
    PrefKey<String>(
      kSubtitleGlossaryBindingsPref,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // AI 整理库：自动整理开关、开关时刻与「会发送什么」的同意——与上两条同理只对
    // 点它的那台设备成立（只在一台设备上开就够，结果靠合集同步传播）。
    PrefKey<String>(
      'library_organize_allowed_keys',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    PrefKey<bool>(
      'library_organize_auto',
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<int>(
      'library_organize_auto_since',
      defaultValue: 0,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    PrefKey<bool>(
      'library_organize_consented',
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // AI 库管家：自动开关与本机运行记录 / 水位——同理只对这台设备成立。
    PrefKey<bool>(
      'library_curate_auto',
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      'library_curate_state',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // AI 管库自动复查：开关与本机复查水位——同理只对这台设备成立（水位漂过去会让
    // 另一台设备以为已经全库复查过）。
    PrefKey<bool>(
      'library_agent_review_auto',
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      'library_agent_review_state',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    PrefKey<String>(
      'video_subtitle_segmenter',
      defaultValue: 'auto',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      'video_subtitle_moss_backend',
      defaultValue: 'auto',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 按系列记住的字幕文件夹（0PZAhFd1RO）：值是这台机器上的外部绝对路径，系列键里
    // 是本库自增的合集 id——换台设备路径不存在、id 指向别的合集。
    PrefKey<String>(
      'video_subtitle_series_dirs',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 已删除的「查词自动按句意挑词条」开关（2026-10-09 移除）：存量值仍是
    // 设备本地的计费同意，留在清单里免得旧备份把它漂到别的设备。
    PrefKey.untyped(
      'lookup_ai_context_auto',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 用户自配的 OPDS 书目服务器：条目里带 base64 密码，且服务器地址多是
    // 局域网 IP（`http://192.168.x.x:8080`），跨设备恢复既泄凭据又指向一台
    // 新机根本连不到的主机。
    // 同形：JSON 内含 base64 的 OPDS 服务器密码，键名本身没有 credential 形状。
    // 每条 OPDS 服务器记录里带 base64 的 passwordB64。
    PrefKey<String>(
      'discovery_opds_servers',
      defaultValue: '',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    // 同形：AList / OpenList 站点清单，条目里带 base64 密码。
    // 同形：AList / OpenList 站点清单里的 base64 密码。
    // 每条 AList / OpenList 站点记录里带 base64 的 passwordB64。
    PrefKey<String>(
      'discovery_alist_sites',
      defaultValue: '',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    // 同形：Kavita 服务器清单，条目里带 base64 长期 API key，服务器地址多是局域网 IP。
    // 同形：Kavita 服务器清单里的 base64 长期 API key。
    // 每条 Kavita 服务器记录里带 base64 的长期 API key。
    PrefKey.untyped(
      'kavita_servers',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    // Kavita 漫画每章「上次成功同步」时刻：只对这台设备的本地进度有意义，漂到别的
    // 设备会让进度决策的基线错位（把别处的推进误判成冲突或被覆盖）。
    PrefKey.untyped(
      'kavita_manga_sync_state',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // Kavita 漫画每章发出去、没收到答复的页：说的是这台设备自己的推送，别的设备没发过。
    PrefKey<String>(
      'kavita_manga_unanswered_pages',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 同形：Audiobookshelf 服务器清单，条目里带 base64 令牌（refresh token 会轮换，
    // 两台设备共用一枚只会互相把对方挤下线）。
    // 同形：Audiobookshelf 服务器清单里的 base64 access / refresh token。
    // 每条 Audiobookshelf 服务器记录里带 base64 的 access / refresh token。
    PrefKey<String>(
      'discovery_audiobookshelf_servers',
      defaultValue: '',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    // 同形：OpenSubsonic 服务器清单（服务器曲库），条目里带 base64 密码 / API key；
    // 混排开关按这些服务器的 id 记，跟着一起设备本地。
    // 同形：OpenSubsonic 服务器清单（服务器曲库）里的 base64 密码 / API key。
    // 每条 OpenSubsonic 服务器记录里带 base64 的 passwordB64 / apiKeyB64。
    PrefKey<String>(
      'music_subsonic_servers',
      defaultValue: '',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      'music_server_library_mix',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 音乐库生成字幕按条目记住的「先分离人声」：键是本机曲库的曲目 / 专辑身份与本库
    // 自增的来源 id，换台设备指向别的条目。
    PrefKey<String>(
      'music_subtitle_vocal_separation',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      'video_download_backend_path_mappings',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<int>(
      'video_download_target_source_id',
      defaultValue: 0,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      'video_download_embedded_installation_id',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 安装统计（updates/usage_heartbeat.dart）：回退种子 / PoW 缓存随备份漂到另一台设备，
    // 两台设备就可能被算成同一个安装；发不发统计是这台设备上的同意，上次心跳时刻也只对本机有意义。
    PrefKey<bool>(
      'usage_stats_enabled',
      defaultValue: true,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      'usage_stats_install_id',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    PrefKey<String>(
      'usage_stats_install_pow',
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    PrefKey<int>(
      'usage_stats_last_ping_at',
      defaultValue: 0,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 服务端通知（updates/notice_feed.dart）：缓存的是发给这台设备这份构建的通知，
    // 已弹过的记录也只对本机有意义。
    PrefKey.untyped(
      'notices_cache',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    PrefKey.untyped(
      'notices_seen',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 书架「仅从本机移除」的远端书：语义就是只对这台设备成立，随备份漂到另一台
    // 设备会让那边的同一份远端书也莫名消失。
    PrefKey<String?>(
      'hidden_remote_books',
      defaultValue: null,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 主库已换键、复习库还没跟上的 host 键归并待办（host_keyed_state.dart）：描述的是这台
    // 设备自己两份存储之间的差，带到别的设备上没有意义。
    PrefKey<String?>(
      kHostKeyAfterCommitPendingPrefKey,
      defaultValue: null,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 朗读声音预设：带 base64 的 API key，地址多是本机 / 局域网的 GPT-SoVITS
    // 服务（`http://127.0.0.1:9880`），跨设备带过去只会指向一台不存在的服务。
    // 当前预设 id 指向的就是这份清单里的条目，一起留在本机。
    // 同形：朗读声音预设清单里 base64 的 Azure / Google API key 与网关 Bearer。
    // 每份朗读声音预设里 base64 的 secretsB64（API key / Bearer）。
    PrefKey.untyped(
      'tts_voice_presets',
      policy: PrefPolicy.localCredential,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      'tts_selected_preset_id',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey.untyped(
      'tts_active_preset_id',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 朗读声音按作品记（本书 / 系列 + 语言 → 预设 id）：同样指向上面清单里的条目。
    PrefKey.untyped(
      'tts_media_voices',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 制卡单词音频的 TTS 兜底声音：可能是上面清单里某份预设的 id，一起留在本机。
    // 各配置自己那份按 uid 停放（`mining_tts_fallback_voice::<uid>`，
    // 偏好键登记表的设备本地键族），同样不离开本机。
    PrefKey.untyped(
      'mining_tts_fallback_voice',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // galgame 台词浮窗 TTS 设置：里面的声音也是上面清单里的预设 id。
    PrefKey.untyped(
      'gal_line_tts_settings',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 本机 GPT-SoVITS 整合包的磁盘路径与端口：换一台设备毫无意义。
    PrefKey.untyped(
      'tts_gpt_sovits_local',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 本机 Irodori-TTS-Server 的专属目录与端口：同上。
    PrefKey.untyped(
      'tts_irodori_local',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 「制卡到已配对设备」开关：这台设备是不是把卡交给它配对的主机，是设备角色、不是学习
    // 偏好。跟着设置同步 / 备份到了主机上，主机就把自己的卡往外转、又看不到开关（#4911）。
    PrefKey<bool>(
      PreferencesRepository.mineToServerKey,
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 「制卡到已配对设备」每台主机的「保存到」：按 hostId 记、指向这台设备配对过的主机，
    // 带到另一台设备上没有意义。
    PrefKey<String>(
      PreferencesRepository.mineToServerTargetsKey,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 「制卡去向」选过没有（拍板台 pr5045a）：与「制卡到已配对设备」同属这台设备的角色。
    // `:popup` 里制卡问不了时写「下次打开时问」，主进程按行重读（`popupWrittenKeys`）；主进程
    // 选完写「选过」，弹窗从自己的缓存读，所以写入要抬水位（setting）。
    PrefKey.untyped(
      PreferencesRepository.miningDestinationChoiceKey,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 本仓库的键是这台设备的同步 / 互联通道配置，绝大多数靠 `sync_` / `interconnect_`
    // 前缀走设备通道的形状兜底；下面两个名字不带前缀，按普通设置跨设备同步、随 Profile
    // 切换被改写，所以点名登记成同一策略：不同步、不随 Profile，照常进备份。守卫
    // `portable_settings_sync_test.dart` 查本文件的全部键常量都不可同步。
    //
    // 「跟随已配对设备自动登录」：互联 client 侧开关，本机要不要把自己挂到配对主机的账户上
    // （同组的 host 侧开关是 [_keyInterconnectLeaderboardLinkHost]）。
    PrefKey<bool>(
      _keyLeaderboardFollowPairedLogin,
      defaultValue: true,
      policy: PrefPolicy.unscoped,
      kind: PrefKind.setting,
    ),
    // 复习数据的自动同步开关：与 [_keyAutoSync] / [_keyInterconnectAutoSync] 同类的通道
    // 开关。跟着设置同步走时，一台设备关掉就把所有设备的复习自动同步一起关掉。
    PrefKey<bool>(
      _keySrsAutoSync,
      defaultValue: true,
      policy: PrefPolicy.unscoped,
      kind: PrefKind.setting,
    ),
    // 「本机开 Fushi API 服务」与它的端口 / 访问范围 / 网段白名单：这台设备对外开的服务，
    // 与互联主机的 [serverEnabledPrefKey] / [_keyServerPort] 同一类。以前开关与端口只因名字
    // 带 `server` / `port` 不同步、却随 Profile 切换被改写（正在跑的服务不跟着重启），访问
    // 范围与白名单则按普通设置跨设备同步：别的设备上选的「局域网可连」落到这台机器上。
    PrefKey<bool>(
      PreferencesRepository.fushiApiServerEnabledKey,
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<int>(
      PreferencesRepository.fushiApiPortKey,
      defaultValue: 19633,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      PreferencesRepository.fushiApiAccessModeKey,
      defaultValue: 'lan',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    PrefKey<String>(
      PreferencesRepository.fushiApiAllowedNetworksKey,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 从互联对端下载的有声书当时的内容版本：记的是「这台设备手上是哪一份」，带到别的
    // 设备上会让它误报 / 漏报「对端有更新」。
    PrefKey.untyped(
      kInterconnectAudiobookRevisionsPrefKey,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 电脑端「缓存其他应用的声音」：开着就常驻录这台机器的系统混音，是这台设备的
    // 录音许可，不能随备份 / 同步在别的设备上被替用户打开。
    PrefKey<bool>(
      PreferencesRepository.crossAppAudioCaptureDesktopKey,
      defaultValue: false,
      policy: PrefPolicy.local,
      kind: PrefKind.setting,
    ),
    // 跨进程状态：`:popup` / 悬浮词典 / 伴屏从自己的偏好缓存读它（`srsMiningTarget`、
    // `moduleEnabled(ModuleId.srs)`）。新装时主进程的判定只写这一把键，不抬水位的话
    // 先起来的热弹窗会一直按「判定前」读（复习按关、挖词发 Anki）直到进程被杀。
    PrefKey.untyped(
      PreferencesRepository.srsMiningTargetInstallDefaultKey,
      policy: PrefPolicy.installScopedLocal,
      kind: PrefKind.crossProcessState,
    ),
    // 跨进程状态：`:popup` 的 `initialiseForDictionaryPopup` 也跑
    // `settleRemoteLookupHostSwitches`，从自己的偏好缓存读这个标记。每个安装只写一次。
    PrefKey<bool>(
      PreferencesRepository.remoteLookupHostSwitchesMigratedKey,
      defaultValue: false,
      policy: PrefPolicy.installScopedLocal,
      kind: PrefKind.crossProcessState,
    ),
    for (final String base in _perChannelDeviceLocalBases)
      for (final SyncChannelScope scope in SyncChannelScope.all)
        PrefKey.untyped(
          scope.key(base),
          policy: PrefPolicy.local,
          kind: PrefKind.state,
        ),
    // 每轮同步都会写的按通道游标 / 目录缓存（[_perChannelRawSyncStateBases]）：只把类别登记
    // 成状态（写入不抬 `prefs_version`，同步一轮不让弹窗进程整表重载），策略照登记前的
    // 生效策略（未登记起算 + `sync_` 设备通道形状兜底 = unscoped），各通道判定不变。
    // 这三者都经 [_setString] / [_getStringOrNull] 按裸字符串读写，登记成 [PrefKey.raw]。
    for (final String base in _perChannelRawSyncStateBases)
      for (final SyncChannelScope scope in SyncChannelScope.all)
        PrefKey.raw(
          scope.key(base),
          policy: PrefPolicy.unscoped,
          kind: PrefKind.state,
        ),
    // 聚合快照的上次上传哈希：引擎 `AggregateSyncService` 每轮上传后写，类别与策略同上，
    // 但它经 `getPrefTyped<String>` / `setPrefTyped<String>` 读写（库里是带类型标签的
    // 编码），所以按真实编码登记成默认 tagged codec 的 `PrefKey<String>`。
    for (final SyncChannelScope scope in SyncChannelScope.all)
      PrefKey<String>(
        scope.key(kAggregateLastPushedHashPrefBase),
        defaultValue: '',
        policy: PrefPolicy.unscoped,
        kind: PrefKind.state,
      ),
    // 互联 host 的账（引擎 `AggregateSyncService`）：全部以 host 内容为准（ETag / 收取条件 /
    // 行摘要），对不上就自动作废；配套的快照副本在本机磁盘上，所以是设备本地。
    const PrefKeyFamily<String>(
      prefix: kAggregateHostLedgerPrefPrefix,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 刮削元数据每部作品落到了本机哪个目标上，与 [_keyVideoMetadataSyncSinceMs] 成对写。
    const PrefKeyFamily<String>(
      prefix: kVideoMetadataPullLedgerPrefPrefix,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 本机已裁决过的合集墓碑，与合集基线同理设备本地：带到新设备会把它没见过的移出 /
    // 删除当旧闻，成员复活。
    const PrefKeyFamily<String>(
      prefix: kCollectionSettledTombstonesPrefPrefix,
      defaultValue: '',
      policy: PrefPolicy.local,
      kind: PrefKind.state,
    ),
    // 已信任的 SSH 主机密钥指纹：信任是这台设备自己建立的，随备份 / 设置同步带走等于替
    // 别的设备跳过首次信任。
    const PrefKeyFamily<String?>(
      prefix: kSshKnownHostPrefPrefix,
      defaultValue: null,
      policy: PrefPolicy.local,
      kind: PrefKind.state,
      codec: PrefRawStringCodec(),
    ),
  ];

  /// 按通道分槽、每轮同步都写、但不在设备本地清单里、按裸字符串读写的状态键基名（见
  /// [prefKeyDefs] 末尾）：冷却戳（解耦前就随备份恢复，见 [_perChannelDeviceLocalBases]）、
  /// 云盘目录缓存。聚合快照的上次上传哈希按带类型标签编码读写，不在这里，单独登记。
  static const List<String> _perChannelRawSyncStateBases = <String>[
    _keyLastSyncMs,
    _keyRootFolderId,
    _keyFolderCache,
  ];

  /// 全部按通道分槽（`SyncChannelScope.key`）的偏好键基名：每个基名 ×
  /// [SyncChannelScope.all] 都在 [prefKeyDefs] 里登记成状态。守卫测试从源码里收集
  /// 每一处 `scope.key(...)` 的基名对照本清单，新增通道游标漏登即红。
  static const List<String> perChannelPrefBases = <String>[
    ..._perChannelDeviceLocalBases,
    ..._perChannelRawSyncStateBases,
    kAggregateLastPushedHashPrefBase,
  ];

  // ── Helpers ───────────────────────────────────────────────────────

  Future<void> _setOrDelete(String key, String? value) async {
    if (value == null || value.isEmpty) {
      await _deleteKey(key);
      return;
    }
    await _setString(key, value);
  }

  Future<void> _deleteKey(String key) async {
    await _db.deletePrefs(<String>[key]);
  }

  Future<void> _setString(String key, String value) async {
    await _db.putPrefRowUnstamped(key, value);
  }
}
