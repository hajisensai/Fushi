/// 互联页几行自绘设置在控制通道（`fushi_cli config run|items`）上的等价操作。
///
/// 每个函数都是界面回调**同一个**写入 / 执行函数（行的 widget 调它，CLI 也调它），
/// 这里不另写一份状态机：
///
/// - 来源共享逐项开关（`interconnect.source_share_items.list`）：
///   [loadInterconnectShareableSources] + [SyncRepository.setInterconnectSourceShareHostItem]；
/// - 主机版本 / 更新主机（`interconnect.host_update`）：[HostUpdateRemote] +
///   [startInterconnectHostUpdate]（在 `interconnect_host_update_tile.dart`）；
/// - 上传 / 下载配置（`interconnect.profile_upload|download`）：
///   [uploadInterconnectProfile] / [downloadInterconnectProfile]；
/// - 连别的 Fushi 的地址列表（`sync.fushi_server_config`）：经
///   [SyncRepository.updateFushiClientUrls] 串行写，变换与设置页共用
///   （[editInterconnectClientUrl]、[moveInterconnectUrlBefore]、
///   [withoutInterconnectHost]、[withInterconnectHostLookupEnabled]），测试连接走
///   [testInterconnectClientUrl]；
/// - 局域网发现（`sync.lan_devices`）：[LanDiscoveryService] 扫描，配对走扫码 / 深链
///   共用的 [pairWithInterconnectLink]；
/// - 主机服务（`sync.server_mode`）：[setInterconnectHostTls] /
///   [regenerateInterconnectHostToken] / [setInterconnectOwnerDevice] 等。
///
/// 令牌一律不回给终端（只报有没有）；网络错误文本经 [redactInterconnectCliSecrets]。
library;

import 'dart:async';

import 'package:fushi_core/fushi_core.dart' show FushiPairedPeerRow, ProfileRow;
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi_engine/sync/host_update/host_update_protocol.dart';
import 'package:fushi_engine/sync/interconnect_device_name.dart';
import 'package:fushi_engine/sync/interconnect_host_addresses.dart';
import 'package:fushi_engine/sync/interconnect_source_share.dart';
import 'package:fushi_engine/sync/pairing/discovered_pairing_probe.dart';
import 'package:fushi_engine/sync/pairing/fushi_pair_link.dart';
import 'package:fushi_engine/sync/tls/fushi_pinning_http.dart'
    show fingerprintEquals;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/sync/fushi_server_controller.dart';
import 'package:fushi/src/sync/interconnect_dictionary_lookup_section.dart'
    show withInterconnectHostLookupEnabled;
import 'package:fushi/src/sync/interconnect_host_update_tile.dart';
import 'package:fushi/src/sync/interconnect_link_pairing.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/interconnect_source_share_sync.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/interconnect_url.dart';
import 'package:fushi/src/sync/lan_discovery_service.dart';
import 'package:fushi/src/sync/sync_error_messages.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/webdav_ops.dart' show WebDavOps;
import 'package:fushi/src/utils/misc/error_log_service.dart';

// ── 通用 ─────────────────────────────────────────────────────────────

/// 回给终端的错误文本抹掉凭据（query 里的 token=…、Bearer 头）。与控制通道的
/// `redactCtlSecrets` 同一套规则——那个在操作层，同步层不反向 import。
String redactInterconnectCliSecrets(String message) => message
    .replaceAllMapped(
      RegExp(
        r'((?:api_key|apikey|access_token|token|password|passwd|secret)=)[^&\s"]+',
        caseSensitive: false,
      ),
      (Match m) => '${m.group(1)}***',
    )
    .replaceAllMapped(
      RegExp(r'((?:bearer|basic)\s+)[A-Za-z0-9._~+/=-]+', caseSensitive: false),
      (Match m) => '${m.group(1)}***',
    );

/// 同步层错误的人话（[friendlySyncErrorDetail]）再脱敏。
String interconnectCliErrorText(Object error) =>
    redactInterconnectCliSecrets(friendlySyncErrorDetail(error));

bool parseInterconnectCliBool(String raw, String name) {
  switch (raw.trim().toLowerCase()) {
    case 'true' || '1' || 'yes' || 'on':
      return true;
    case 'false' || '0' || 'no' || 'off':
      return false;
  }
  throw ArgumentError('$name 必须是 true / false，收到「$raw」');
}

/// 多值参数（每行一个，或逗号分隔）→ 去空白后的非空列表。
List<String> splitInterconnectCliList(String raw) => <String>[
  for (final String part in raw.split(RegExp(r'[\r\n,]+')))
    if (part.trim().isNotEmpty) part.trim(),
];

String _requireOp(Map<String, String> args, List<String> ops, String fallback) {
  final String op = (args['op'] ?? fallback).trim().toLowerCase();
  if (!ops.contains(op)) {
    throw ArgumentError('op 只能是 ${ops.join(' / ')}，收到「$op」');
  }
  return op;
}

// ── 来源共享逐项开关 ─────────────────────────────────────────────────

/// 本机可共享的服务器来源 / 插件（全量，不看是否勾选）：与「选择要共享的来源」
/// 子页列表同一份。
Future<List<InterconnectSharedSource>> loadInterconnectShareableSources(
  AppModel appModel,
) async {
  final AppInterconnectSourceShareHost host = AppInterconnectSourceShareHost(
    database: () => appModel.database,
    enabled: () async => true,
    isOwnerDevicePeer: (String _) async => false,
    pluginStores: appModel.sourceSharePluginStoresOf,
  );
  return (await host.shareableSources()).sources;
}

Map<String, Object?> _sharedSourceRecord(
  InterconnectSharedSource source,
  Set<String> selected,
) => <String, Object?>{
  'id': source.key,
  'kind': source.kind,
  'label': source.label,
  'enabled': selected.contains(source.key),
  if (source.unavailable) 'unavailable': true,
};

/// `config items interconnect.source_share_items.list ls|set <id> enabled=…`。
const SettingsCliList interconnectSourceShareCliList = SettingsCliList(
  list: _listSharedSources,
  update: _updateSharedSource,
  fields: <SettingsCliParam>[
    SettingsCliParam('enabled', help: 'true = 把这条来源 / 插件共享给标为「我的设备」的已配对设备'),
  ],
);

Future<List<Map<String, Object?>>> _listSharedSources(SettingsContext c) =>
    listInterconnectSharedSourcesForCli(c.appModel);

Future<Object?> _updateSharedSource(
  SettingsContext c,
  String id,
  Map<String, String> fields,
) => setInterconnectSharedSourceForCli(c.appModel, id, fields);

Future<List<Map<String, Object?>>> listInterconnectSharedSourcesForCli(
  AppModel appModel,
) async {
  final List<InterconnectSharedSource> sources =
      await loadInterconnectShareableSources(appModel);
  final Set<String> selected = await SyncRepository(
    appModel.database,
  ).getInterconnectSourceShareHostItems();
  return <Map<String, Object?>>[
    for (final InterconnectSharedSource s in sources)
      _sharedSourceRecord(s, selected),
  ];
}

Future<Map<String, Object?>> setInterconnectSharedSourceForCli(
  AppModel appModel,
  String id,
  Map<String, String> fields,
) async {
  final String? raw = fields['enabled'];
  if (raw == null) throw ArgumentError('只能改 enabled');
  final bool shared = parseInterconnectCliBool(raw, 'enabled');
  final List<InterconnectSharedSource> sources =
      await loadInterconnectShareableSources(appModel);
  final InterconnectSharedSource? source = sources
      .where((InterconnectSharedSource s) => s.key == id)
      .firstOrNull;
  if (source == null) {
    throw ArgumentError(
      '没有可共享的来源「$id」（config items interconnect.source_share_items.list ls）',
    );
  }
  final SyncRepository repo = SyncRepository(appModel.database);
  await repo.setInterconnectSourceShareHostItem(id, shared: shared);
  return _sharedSourceRecord(
    source,
    await repo.getInterconnectSourceShareHostItems(),
  );
}

// ── 主机版本 / 更新主机 ───────────────────────────────────────────────

Map<String, Object?> _hostUpdateStatusJson(HostUpdateStatus status) =>
    <String, Object?>{...status.toJson()}..remove('nonce');

/// `config run interconnect.host_update [--arg update=true]`：查所连 host 的版本与
/// 更新状态；`update=true` 时让它开始自更新（进度再跑一次本命令看）。
Future<Map<String, Object?>> interconnectHostUpdateForCli(
  HostUpdateRemote remote, {
  required bool update,
}) async {
  try {
    if (!await remote.isPaired()) {
      throw StateError(t.sync_err_not_paired);
    }
    final HostUpdateAnswer answer = await remote.status(refresh: !update);
    final HostUpdateStatus? status = answer.status;
    final Map<String, Object?> base = <String, Object?>{'host': answer.host};
    if (status == null) {
      if (update) throw StateError('这台主机不提供远程更新（老版本或无头服务端）');
      return <String, Object?>{...base, 'available': false};
    }
    if (!update) {
      return <String, Object?>{
        ...base,
        'available': true,
        ..._hostUpdateStatusJson(status),
        'summary': hostUpdateStatusText(status),
      };
    }
    if (status.latestVersion == null) {
      throw StateError('主机已是最新版本（${status.currentVersion}）');
    }
    final HostUpdateStatus started = await startInterconnectHostUpdate(
      remote,
      host: answer.host,
    );
    return <String, Object?>{
      ...base,
      'started': true,
      ..._hostUpdateStatusJson(started),
      'summary': hostUpdateStatusText(started),
    };
  } on HostUpdateRejected catch (e) {
    throw StateError(hostUpdateDenialText(e.denial));
  } on HostUpdateOtherHost {
    throw StateError('会话换到了另一台主机，没有发起更新；再跑一次确认');
  } on Exception catch (e) {
    // 只接「运行期失败」（网络 / 同步 / 对端拒绝都是 Exception）。TypeError 一类的
    // 编程错误是 Error，原样上抛成内部错误，不伪装成 409。本函数自己抛的 StateError
    // 同样是 Error，不会被回头接住再包一层。
    throw StateError(interconnectCliErrorText(e));
  }
}

/// 「主机版本」行的控制通道入口。
SettingsCliAction interconnectHostUpdateCliAction() => SettingsCliAction(
  params: const <SettingsCliParam>[
    SettingsCliParam(
      'update',
      help: 'true = 让主机下载安装新版本（缺省只查询版本与更新进度）',
      required: false,
    ),
  ],
  run: (SettingsContext c, Map<String, String> args) =>
      interconnectHostUpdateForCli(
        InterconnectHostUpdateRemote(SyncRepository(c.appModel.database)),
        update:
            args['update'] != null &&
            parseInterconnectCliBool(args['update']!, 'update'),
      ),
);

// ── 上传 / 下载配置（Profile）─────────────────────────────────────────

/// 把本机当前 Profile 推给 host（落成对端的一份新 Profile）。返回对端新 Profile 的
/// 名字；null = 对端不提供此能力。
Future<String?> uploadInterconnectProfile(AppModel appModel) async {
  final ProfileRepository repo = appModel.interconnectProfileRepository();
  final int activeId = await repo.getActiveProfileId();
  if (activeId < 0) throw StateError('no active profile to upload');
  final String json = await repo.exportProfileToJson(
    activeId,
    // 与「配置管理」页导出同参：剥掉指向本机 custom_fonts/ 的绝对路径。
    fontsRootDirectory: AppStorageArea.customFonts.pathUnder(
      appModel.appDirectory.path,
    ),
  );
  return InterconnectSyncBackend.instance.putRemoteProfileJson(
    json,
    repo: SyncRepository(appModel.database),
  );
}

/// 取 host 当前 Profile，在本机落成新 Profile 并切过去（所有者 2026-10-09 拍板，
/// issue #1997）。返回新 Profile 的名字；null = 对端不提供此能力。
Future<String?> downloadInterconnectProfile(SettingsContext settings) async {
  final AppModel appModel = settings.appModel;
  final String? json = await InterconnectSyncBackend.instance
      .getRemoteProfileJson(repo: SyncRepository(appModel.database));
  if (json == null) return null;
  // 导入仍是 createNew（本机既有配置一份都不覆盖），切换走配置选择器同一条
  // switchProfile：先把当前配置的实时设置快照回它自己、作废在飞草稿，再应用新配置。
  final ProfileViewModel profiles = settings.ref.read(
    profileViewModelProvider.notifier,
  );
  final int id = await profiles.importAndSwitchProfile(json);
  final ProfileRow? row = await appModel
      .interconnectProfileRepository()
      .getProfileById(id);
  return row?.name ?? '';
}

/// 「上传配置 / 下载配置」两行的控制通道入口。
SettingsCliAction interconnectProfileTransferCliAction({
  required bool upload,
}) => SettingsCliAction(
  run: (SettingsContext c, Map<String, String> _) async {
    final String? name;
    try {
      name = upload
          ? await uploadInterconnectProfile(c.appModel)
          : await downloadInterconnectProfile(c);
    } on Exception catch (e) {
      throw StateError(
        '配置${upload ? '上传' : '下载'}失败：${interconnectCliErrorText(e)}',
      );
    }
    if (name == null) {
      throw StateError('主机不提供配置读写（主机没开「允许已配对设备读写本机配置」，或版本太旧）');
    }
    if (!upload) c.refresh();
    return <String, Object?>{
      'ok': true,
      'direction': upload ? 'upload' : 'download',
      'profile': name,
      if (!upload) 'switched': true,
    };
  },
);

// ── 连别的 Fushi：地址列表 ────────────────────────────────────────────

/// 编辑地址行 [editingUrl] → [newUrl]（设置页「编辑地址」与 CLI 共用）。
///
/// 只有「还是同一个端点」（scheme+host+port 未变）才保留已钉扎的指纹（BUG-1557）；
/// 改指另一台机器时清指纹 / hostId / learned，令牌与「用它查词典」保留。
/// [editingUrl] 已不在列表、或 [newUrl] 与别的行重复 → 原样返回 [current]。
List<FushiClientUrl> editInterconnectClientUrl(
  List<FushiClientUrl> current,
  String editingUrl,
  String newUrl,
) {
  final int index = current.indexWhere(
    (FushiClientUrl u) => u.url == editingUrl,
  );
  final bool dupElsewhere = current.asMap().entries.any(
    (MapEntry<int, FushiClientUrl> e) =>
        e.key != index && e.value.url == newUrl,
  );
  if (index < 0 || dupElsewhere) return current;
  final FushiClientUrl edited = current[index];
  final List<FushiClientUrl> copy = <FushiClientUrl>[...current];
  copy[index] = isSameInterconnectEndpoint(edited.url, newUrl)
      // 用户亲手改过的条目从此归用户所有：不再随 host 地址集自动增删。
      ? edited.copyWith(url: newUrl, learned: false)
      : FushiClientUrl(
          url: newUrl,
          enabled: edited.enabled,
          deviceName: edited.deviceName,
          token: edited.token,
          lookupEnabled: edited.lookupEnabled,
        );
  return copy;
}

/// 不带 scheme 的手动地址探测完之后该落库哪一条（BUG-5519）：探明的端点；探测
/// 失败时对端确证讲 TLS 就存 https 那条，否则存最后一个候选（http）。
String interconnectSchemelessSavedUrl(
  List<FushiPairingCandidate> candidates,
  DiscoveredPairingProbeOutcome outcome,
) =>
    outcome.result?.baseUrl ??
    candidates
        .firstWhere(
          (FushiPairingCandidate c) =>
              c.baseUrl.startsWith('https://') == outcome.peerSpeaksTls,
          orElse: () => candidates.last,
        )
        .baseUrl;

/// 对地址列表里的一行（重新）配对时用的两个地址：[savedUrl] 是列表里存着的那一行，落库、
/// 比指纹、判归属都认它；[dialUrl] 是这次实际拨的。只有点对点地址两者不同。
typedef InterconnectPairTarget = ({
  String savedUrl,
  String dialUrl,
  Duration probeTimeout,
});

/// [row] 配对时拨哪里；点对点地址换不出本地转发口（隧道建不起来）回 null。
Future<InterconnectPairTarget?> interconnectPairTargetOf(
  FushiClientUrl row,
) async {
  final FushiClientUrl? dial = await resolveInterconnectTransport(row);
  if (dial == null) return null;
  return (
    savedUrl: row.url,
    dialUrl: WebDavOps.normalizeUrl(dial.url),
    // 隧道首包要等打洞 / 中继，与「测试连接」同一限时。
    probeTimeout: dial.url == row.url
        ? InterconnectSyncBackend.probeTimeout
        : InterconnectSyncBackend.sessionProbeTimeout,
  );
}

/// 一条地址的连通性测试结果：[reason] 是失败原因（成功为 null）。
typedef InterconnectUrlTestResult = ({bool ok, String? reason});

/// 测一条已配对地址（设置页「测试连接」逐行调它）：凭据逐地址取（行内 per-peer
/// token，BUG-1693），带上钉扎的证书指纹（TODO-1330）。没有凭据的不发请求。
///
/// 存下来的地址不一定能直接拨：`p2p://` 先经选路同一个隧道解析器
/// （[resolveInterconnectTransport]）换成本地转发口再测；换不出来就说隧道建不起来。
/// [probe] 收到的是换好的可拨地址。
Future<InterconnectUrlTestResult> testInterconnectClientUrl(
  FushiClientUrl url, {
  Future<void> Function({
    required String url,
    required String token,
    String? fingerprint,
  })?
  probe,
}) async {
  final String? token = interconnectTokenFor(url);
  if (token == null) return (ok: false, reason: t.sync_err_not_paired);
  final Future<void> Function({
    required String url,
    required String token,
    String? fingerprint,
  })
  run = probe ?? InterconnectSyncBackend.instance.testConnection;
  try {
    final FushiClientUrl? dial = await resolveInterconnectTransport(url);
    if (dial == null) {
      ErrorLogService.instance.logDiagnostic(
        'SyncTestAll:${url.url}',
        'P2P tunnel unavailable',
      );
      return (ok: false, reason: t.interconnect_netcheck_failure_tunnel);
    }
    // 限时由 testConnection 按这条地址走不走隧道定（隧道首包要等打洞 / 中继）。
    await run(url: dial.url, token: token, fingerprint: url.fingerprintSha256);
    return (ok: true, reason: null);
  } catch (e, stack) {
    // 记下为什么失败（凭据 / 网络 / 超时），不只给一个 ✗（HBK-AUDIT-165）。
    ErrorLogService.instance.log('SyncTestAll:${url.url}', e, stack);
    return (
      ok: false,
      reason: interconnectTestFailureReason(
        e,
        hasPinnedCertificate: (url.fingerprintSha256 ?? '').isNotEmpty,
      ),
    );
  }
}

/// 地址行的控制通道记录（令牌 / 证书只报有没有）。
Map<String, Object?> interconnectClientUrlRecord(
  FushiClientUrl url,
  int position,
  HostIdentityBook<FushiClientUrl> book,
) => <String, Object?>{
  'id': url.url,
  'position': position,
  'url': url.url,
  'enabled': url.enabled,
  if (url.deviceName != null) 'deviceName': url.deviceName,
  'host': ?book.identityOf(url)?.key,
  if (url.addressKind != null) 'addressKind': url.addressKind,
  'learned': url.learned,
  'paired': url.token?.isNotEmpty ?? false,
  'pinned': url.fingerprintSha256?.isNotEmpty ?? false,
  'lookup': url.lookupEnabled,
};

List<Map<String, Object?>> interconnectClientUrlRecords(
  List<FushiClientUrl> urls,
) {
  final HostIdentityBook<FushiClientUrl> book =
      HostIdentityBook<FushiClientUrl>(urls);
  return <Map<String, Object?>>[
    for (int i = 0; i < urls.length; i++)
      interconnectClientUrlRecord(urls[i], i, book),
  ];
}

int _parsePosition(String raw) {
  final int? value = int.tryParse(raw.trim());
  if (value == null || value < 0) {
    throw ArgumentError('position 必须是 ≥0 的整数（0 = 最先尝试）');
  }
  return value;
}

/// 把 [url] 挪到第 [position] 位（按挪动后的最终下标，超出 = 末尾）。
List<FushiClientUrl> moveInterconnectUrlTo(
  List<FushiClientUrl> current,
  String url,
  int position,
) {
  final List<FushiClientUrl> rest = <FushiClientUrl>[
    for (final FushiClientUrl u in current)
      if (u.url != url) u,
  ];
  final String? beforeUrl = position < rest.length ? rest[position].url : null;
  return moveInterconnectUrlBefore(current, url, beforeUrl);
}

FushiClientUrl _requireClientUrl(List<FushiClientUrl> urls, String id) {
  final FushiClientUrl? found = urls
      .where((FushiClientUrl u) => u.url == id)
      .firstOrNull;
  if (found == null) {
    throw ArgumentError('没有地址「$id」（config items sync.fushi_server_config ls）');
  }
  return found;
}

/// `config items sync.fushi_server_config ls`。
Future<List<Map<String, Object?>>> listInterconnectClientUrlsForCli(
  SyncRepository repo,
) async => interconnectClientUrlRecords(await repo.getFushiClientUrls());

/// `config items sync.fushi_server_config add url=… [enabled=] [position=]`：只记下
/// 地址（与设置页「添加」探测失败时保留地址同一结果），不发起配对——配对走
/// `sync.lan_devices` 的 connect，或 host 上 `peer pair-link` + 本机 `peer pair`。
/// 不带 scheme 的地址先探测对端讲 https 还是 http（BUG-5519），按探明的存。
Future<Map<String, Object?>> addInterconnectClientUrlForCli(
  SyncRepository repo,
  Map<String, String> fields, {
  Future<DiscoveredPairingProbeOutcome> Function(List<FushiPairingCandidate>)?
  probe,
}) async {
  final String? raw = fields['url'];
  if (raw == null || raw.trim().isEmpty) throw ArgumentError('需要 url');
  // 便宜的校验都排在探测（网络）与写库之前。
  final bool? enabled = fields['enabled'] == null
      ? null
      : parseInterconnectCliBool(fields['enabled']!, 'enabled');
  final int? position = fields['position'] == null
      ? null
      : _parsePosition(fields['position']!);
  final FushiInterconnectManualAddress address;
  try {
    address = parseFushiInterconnectManualAddress(raw);
  } catch (_) {
    throw ArgumentError('不是有效的互联地址：「$raw」（http(s)://主机:端口）');
  }
  String url = address.url;
  final List<FushiPairingCandidate>? candidates =
      fushiInterconnectManualPairingCandidates(address);
  if (candidates != null) {
    url = interconnectSchemelessSavedUrl(
      candidates,
      await (probe ?? probeFushiPairingCandidates)(candidates),
    );
  }
  final List<FushiClientUrl> before = await repo.getFushiClientUrls();
  if (before.any((FushiClientUrl u) => u.url == url)) {
    throw ArgumentError('已有这条地址：$url');
  }
  final List<FushiClientUrl> stored = await repo.updateFushiClientUrls((
    List<FushiClientUrl> current,
  ) {
    if (current.any((FushiClientUrl u) => u.url == url)) return current;
    final List<FushiClientUrl> added = <FushiClientUrl>[
      ...current,
      FushiClientUrl(url: url, enabled: enabled ?? true),
    ];
    return position == null
        ? added
        : moveInterconnectUrlTo(added, url, position);
  });
  final int index = stored.indexWhere((FushiClientUrl u) => u.url == url);
  return <String, Object?>{
    ...interconnectClientUrlRecord(
      stored[index],
      index,
      HostIdentityBook<FushiClientUrl>(stored),
    ),
    'hint':
        '只记下了地址，还没配对：同网段用 config run sync.lan_devices --arg op=connect，'
        '或在主机上 peer pair-link、本机 peer pair <链接> --yes',
  };
}

/// 一次 `set` 解析出来的全部变更（先全部解析 / 校验，再一次写入）。
typedef _ClientUrlChanges = ({
  String? url,
  bool? enabled,
  bool? lookup,
  int? position,
});

const Set<String> _kClientUrlSetFields = <String>{
  'url',
  'enabled',
  'lookup',
  'position',
};

/// 把 [changes] 依次（改址 → 启停 → 查词 → 排序）作用到 [rows] 里的 [id] 行。纯函数，
/// 与设置页同一批变换；`lookup` 要求这行（改址后）认得出是哪台 host，认不出返回 null。
List<FushiClientUrl>? _applyClientUrlChanges(
  List<FushiClientUrl> rows,
  String id,
  _ClientUrlChanges changes,
) {
  List<FushiClientUrl> next = rows;
  String current = id;
  final String? newUrl = changes.url;
  if (newUrl != null && newUrl != id) {
    next = editInterconnectClientUrl(next, id, newUrl);
    current = newUrl;
  }
  final bool? enabled = changes.enabled;
  if (enabled != null) {
    next = <FushiClientUrl>[
      for (final FushiClientUrl u in next)
        // copyWith 保留指纹 / 展示名（TODO-961 gap②）。
        u.url == current ? u.copyWith(enabled: enabled) : u,
    ];
  }
  final bool? lookup = changes.lookup;
  if (lookup != null) {
    final FushiClientUrl? row = next
        .where((FushiClientUrl u) => u.url == current)
        .firstOrNull;
    final String? hostKey = row == null
        ? null
        : HostIdentityBook<FushiClientUrl>(next).identityOf(row)?.key;
    if (hostKey == null) return null;
    // 同一台 host 的全部地址一起改（与设置页开关同一变换）。
    next = withInterconnectHostLookupEnabled(next, hostKey, lookup);
  }
  final int? position = changes.position;
  if (position != null) next = moveInterconnectUrlTo(next, current, position);
  return next;
}

/// `config items sync.fushi_server_config set <url> [url=] [enabled=] [lookup=]
/// [position=]`：改地址 / 启停 / 这台 host 的「用它查词典」 / 排序。
///
/// 先把全部字段解析成一个变更集并在当前列表上试算（url 合法且不与别行重复、各 bool、
/// position、lookup 要求配对），全部通过才**一次** [SyncRepository.updateFushiClientUrls]
/// 落库——任何一项不合法都不会留下半截改动。
Future<Map<String, Object?>> updateInterconnectClientUrlForCli(
  SyncRepository repo,
  String id,
  Map<String, String> fields,
) async {
  if (fields.isEmpty) {
    throw ArgumentError('至少给一个字段：url / enabled / lookup / position');
  }
  for (final String key in fields.keys) {
    if (!_kClientUrlSetFields.contains(key)) {
      throw ArgumentError('不认识的字段「$key」（url / enabled / lookup / position）');
    }
  }
  final List<FushiClientUrl> before = await repo.getFushiClientUrls();
  _requireClientUrl(before, id);
  final String? rawUrl = fields['url'];
  String? url;
  if (rawUrl != null) {
    try {
      url = parseFushiInterconnectManualAddress(rawUrl).url;
    } catch (_) {
      throw ArgumentError('不是有效的互联地址：「$rawUrl」');
    }
    if (url != id && before.any((FushiClientUrl u) => u.url == url)) {
      throw ArgumentError('已有这条地址：$url');
    }
  }
  final String? rawEnabled = fields['enabled'];
  final String? rawLookup = fields['lookup'];
  final String? rawPosition = fields['position'];
  final _ClientUrlChanges changes = (
    url: url,
    enabled: rawEnabled == null
        ? null
        : parseInterconnectCliBool(rawEnabled, 'enabled'),
    lookup: rawLookup == null
        ? null
        : parseInterconnectCliBool(rawLookup, 'lookup'),
    position: rawPosition == null ? null : _parsePosition(rawPosition),
  );
  if (_applyClientUrlChanges(before, id, changes) == null) {
    throw StateError('这条地址还没配对（认不出是哪台主机），不能设「用它查词典」');
  }
  final String current = changes.url ?? id;
  final List<FushiClientUrl> urls = await repo.updateFushiClientUrls(
    (List<FushiClientUrl> rows) =>
        _applyClientUrlChanges(rows, id, changes) ?? rows,
  );
  final int index = urls.indexWhere((FushiClientUrl u) => u.url == current);
  if (index < 0) return <String, Object?>{'id': current, 'removed': true};
  return interconnectClientUrlRecord(
    urls[index],
    index,
    HostIdentityBook<FushiClientUrl>(urls),
  );
}

/// `config items sync.fushi_server_config rm <url> --yes`：带 hostId 的条目删的是
/// **那台 host**（同组地址一起删，[withoutInterconnectHost]，与设置页删除同一变换）。
/// 服务器词典设置照设置页默认保留（重新配对时原样恢复）。
Future<void> removeInterconnectClientUrlForCli(
  SyncRepository repo,
  String id,
) async {
  _requireClientUrl(await repo.getFushiClientUrls(), id);
  await repo.updateFushiClientUrls(
    (List<FushiClientUrl> rows) => withoutInterconnectHost(rows, url: id),
  );
}

/// `sync.fushi_server_config` 的地址列表。
const SettingsCliList interconnectClientUrlsCliList = SettingsCliList(
  list: _listClientUrls,
  add: _addClientUrl,
  update: _updateClientUrl,
  remove: _removeClientUrl,
  fields: <SettingsCliParam>[
    SettingsCliParam(
      'url',
      help: 'http(s)://主机:端口（不写 scheme 时先探测主机讲 https 还是 http）',
      required: false,
    ),
    SettingsCliParam(
      'enabled',
      help: 'true / false：停用的地址不参与同步',
      required: false,
    ),
    SettingsCliParam(
      'lookup',
      help: 'true / false：用这台主机的服务器词典查词（同一台主机的地址一起改）',
      required: false,
    ),
    SettingsCliParam('position', help: '0 = 最先尝试', required: false),
  ],
);

Future<List<Map<String, Object?>>> _listClientUrls(SettingsContext c) =>
    listInterconnectClientUrlsForCli(SyncRepository(c.appModel.database));

Future<Object?> _addClientUrl(SettingsContext c, Map<String, String> fields) =>
    addInterconnectClientUrlForCli(SyncRepository(c.appModel.database), fields);

Future<Object?> _updateClientUrl(
  SettingsContext c,
  String id,
  Map<String, String> fields,
) => updateInterconnectClientUrlForCli(
  SyncRepository(c.appModel.database),
  id,
  fields,
);

Future<void> _removeClientUrl(SettingsContext c, String id) =>
    removeInterconnectClientUrlForCli(SyncRepository(c.appModel.database), id);

/// `config run sync.fushi_server_config [--arg op=test]` 测全部启用的地址；
/// `--arg op=token --secret-stdin token` 写手动令牌（覆盖每一行，与设置页「手动令牌」
/// 输入框同一写入 [SyncRepository.applyManualFushiClientToken]；不给 token = 清掉）。
Future<Map<String, Object?>> interconnectClientConfigActionForCli(
  SyncRepository repo,
  Map<String, String> args, {
  Future<InterconnectUrlTestResult> Function(FushiClientUrl url)? test,
}) async {
  final String op = _requireOp(args, const <String>['test', 'token'], 'test');
  if (op == 'token') {
    final String token = (args['token'] ?? '').trim();
    await repo.applyManualFushiClientToken(token.isEmpty ? null : token);
    return <String, Object?>{
      'ok': true,
      'token': token.isEmpty ? 'cleared' : 'set',
      'addresses': (await repo.getFushiClientUrls()).length,
    };
  }
  final List<FushiClientUrl> urls = await repo.getFushiClientUrls();
  if (urls.isEmpty) {
    throw StateError('还没有任何地址（config items sync.fushi_server_config add）');
  }
  // 只测启用的行：停用的行不参与任何真实同步，测它亮 ✓ 只会误导。
  final List<FushiClientUrl> targets = interconnectUrlsToTest(urls);
  if (targets.isEmpty) throw StateError('地址全部停用了，没有可测的');
  final Future<InterconnectUrlTestResult> Function(FushiClientUrl url) runTest =
      test ?? testInterconnectClientUrl;
  final List<Map<String, Object?>> results = <Map<String, Object?>>[
    for (final FushiClientUrl u in targets)
      await () async {
        final InterconnectUrlTestResult r = await runTest(u);
        return <String, Object?>{
          'url': u.url,
          'ok': r.ok,
          if (r.reason != null)
            'reason': redactInterconnectCliSecrets(r.reason!),
        };
      }(),
  ];
  return <String, Object?>{
    'ok': results.every((Map<String, Object?> r) => r['ok'] == true),
    'results': results,
  };
}

SettingsCliAction interconnectClientConfigCliAction() => SettingsCliAction(
  params: const <SettingsCliParam>[
    SettingsCliParam(
      'op',
      help: 'test = 测试全部启用的地址（缺省）；token = 写手动令牌（覆盖每一行）',
      required: false,
    ),
    SettingsCliParam(
      'token',
      help: 'op=token 时的主机访问令牌；不给 = 清掉手动令牌',
      required: false,
      secret: true,
    ),
  ],
  run: (SettingsContext c, Map<String, String> args) =>
      interconnectClientConfigActionForCli(
        SyncRepository(c.appModel.database),
        args,
      ),
);

// ── 局域网发现与配对 ─────────────────────────────────────────────────

/// 局域网扫描最长秒数（CLI 前台等待，别把控制通道挂太久）。
const int kInterconnectLanScanMaxSeconds = 30;

Map<String, Object?> interconnectLanDeviceRecord(
  FushiDevice device,
  List<FushiClientUrl> known,
) {
  final String endpoint = '${device.host}:${device.port}';
  return <String, Object?>{
    'id': endpoint,
    'name': device.name,
    'host': device.host,
    'port': device.port,
    'tls': device.tlsEnabled,
    'known': known.any((FushiClientUrl u) {
      final Uri? uri = Uri.tryParse(u.url);
      return uri != null &&
          uri.host.toLowerCase() == device.host.toLowerCase() &&
          uri.port == device.port;
    }),
  };
}

/// 扫 [seconds] 秒局域网，返回看到的设备（设置页「附近的设备」同一个
/// [LanDiscoveryService]，扫描期间登记到 controller，退出 app 时一起停）。
Future<List<FushiDevice>> scanInterconnectLanDevices(
  SyncRepository repo,
  FushiSyncServerController controller, {
  required Duration duration,
}) async {
  final String deviceId = await repo.getOrCreateDeviceId();
  final LanDiscoveryService discovery = LanDiscoveryService(deviceId: deviceId);
  controller.registerDiscovery(discovery);
  try {
    await discovery.startDiscovery();
    await Future<void>.delayed(duration);
    return discovery.currentDevices;
  } finally {
    controller.unregisterDiscovery(discovery);
    await discovery.dispose();
  }
}

/// `host:port`（扫描结果的 id）→ (host, port)。IPv6 写成 `[addr]:port`。
({String host, int port}) parseInterconnectLanEndpoint(String raw) {
  final String s = raw.trim();
  final RegExpMatch? m = RegExp(r'^\[?([^\[\]]+?)\]?:(\d{1,5})$').firstMatch(s);
  final int? port = m == null ? null : int.tryParse(m.group(2)!);
  if (m == null || port == null || port < 1 || port > 65535) {
    throw ArgumentError('device 写成 主机:端口（sync.lan_devices 扫描结果里的 id），收到「$raw」');
  }
  return (host: m.group(1)!, port: port);
}

/// 与探测到的端点配对：走扫码 / 深链 / NFC 共用的 [pairWithInterconnectLink]（地址
/// 归属闸、指纹不符中止、落 token + 指纹、学地址都在里面）。
///
/// 终端替代设置页的两道确认：
/// - 「核对对端身份」：https 端点要求 [fingerprint] 与探测到的证书指纹相等——不给时
///   把指纹报回来，核对后带上重跑；
/// - PIN：终端没法在 host 出 PIN 之后再输入，host 要求 PIN（跨网段 / host 强制）时
///   如实报错，改用 host 上 `peer pair-link` 签发的一次性链接。
Future<Map<String, Object?>> pairInterconnectEndpointForCli(
  AppModel appModel,
  DiscoveredPairingProbeResult probe, {
  required String? fingerprint,
  String? fallbackName,
  Future<InterconnectLinkPairingResult> Function(FushiPairLink link)? pair,
}) async {
  final String? hostId = probe.ping.hostId;
  if (!probe.ping.supportsPairV2 || hostId == null || hostId.isEmpty) {
    throw StateError('主机版本太旧（不支持 v2 配对），请在 app 的「配对与设备」里配对');
  }
  final String? deviceName = (probe.ping.deviceName?.trim().isNotEmpty ?? false)
      ? probe.ping.deviceName
      : fallbackName;
  final String? probed = probe.fingerprint;
  final bool https = probe.baseUrl.toLowerCase().startsWith('https://');
  if (https) {
    if (probed == null || probed.isEmpty) {
      throw StateError(t.sync_pair_tls_failed);
    }
    if (fingerprint == null || fingerprint.trim().isEmpty) {
      throw StateError(
        '先核对主机证书指纹（与 ${deviceName ?? probe.baseUrl} 屏幕上显示的一致），'
        '再带 --arg fingerprint=$probed 重跑',
      );
    }
    if (!fingerprintEquals(fingerprint.trim(), probed)) {
      throw ArgumentError('证书指纹不符：主机是 $probed');
    }
  }
  final FushiPairLink link = FushiPairLink(
    hostId: hostId,
    addresses: <InterconnectHostAddress>[
      InterconnectHostAddress(
        url: probe.baseUrl,
        kind: InterconnectAddressKind.lan,
      ),
    ],
    deviceName: deviceName,
    fingerprint: https ? probed : null,
  );
  final InterconnectLinkPairingResult result =
      await (pair ??
          (FushiPairLink l) async => pairWithInterconnectLink(
            repo: SyncRepository(appModel.database),
            link: l,
            localDeviceName: await resolveInterconnectDeviceName(
              appModel.platformServices.deviceInfo,
            ),
            // 终端输不了 host 现出的 PIN：返回 null = 取消。
            pinProvider: () async => null,
          ))(link);
  switch (result) {
    case InterconnectLinkPaired(:final String baseUrl):
      return <String, Object?>{
        'ok': true,
        'paired': true,
        'url': baseUrl,
        'hostId': hostId,
        'deviceName': ?deviceName,
      };
    case InterconnectLinkPairingFailed(:final String reason):
      if (reason == 'cancelled' || reason == 'pin') {
        throw StateError(
          '主机要求输入 PIN，终端没法输入：在 app 里配对，或在主机上 peer pair-link、'
          '本机 peer pair <链接> --yes',
        );
      }
      throw StateError('配对失败（$reason）：${_pairFailureText(reason)}');
  }
}

String _pairFailureText(String reason) => switch (reason) {
  'declined' => t.sync_pair_denied,
  'unavailable' => t.sync_pair_unavailable,
  'rate_limited' => t.sync_pair_rate_limited,
  'tls' => t.sync_pair_tls_failed,
  'timeout' => t.sync_pair_timeout,
  'fingerprint_changed' => t.sync_pair_fingerprint_changed,
  'address_owner_conflict' => '这条地址已归另一台已配对设备，请在 app 里确认后配对',
  'unreachable' => '连不上主机',
  _ => t.sync_pair_failed,
};

/// `config run sync.lan_devices [--arg op=scan] [--arg seconds=5]` /
/// `--arg op=connect --arg device=主机:端口 [--arg fingerprint=…]`。
Future<Map<String, Object?>> interconnectLanDevicesActionForCli(
  AppModel appModel,
  Map<String, String> args, {
  required Future<List<FushiDevice>> Function(Duration duration) scan,
  Future<DiscoveredPairingProbeOutcome> Function(String host, int port)? probe,
  Future<Map<String, Object?>> Function(
    DiscoveredPairingProbeResult result,
    String? fingerprint,
  )?
  pair,
}) async {
  final String op = _requireOp(args, const <String>['scan', 'connect'], 'scan');
  if (op == 'scan') {
    final int seconds = args['seconds'] == null
        ? 5
        : int.tryParse(args['seconds']!.trim()) ?? -1;
    if (seconds < 1 || seconds > kInterconnectLanScanMaxSeconds) {
      throw ArgumentError('seconds 取 1–$kInterconnectLanScanMaxSeconds');
    }
    final List<FushiDevice> devices = await scan(Duration(seconds: seconds));
    final List<FushiClientUrl> known = await SyncRepository(
      appModel.database,
    ).getFushiClientUrls();
    return <String, Object?>{
      'seconds': seconds,
      'devices': <Map<String, Object?>>[
        for (final FushiDevice d in devices)
          interconnectLanDeviceRecord(d, known),
      ],
    };
  }
  final String? rawDevice = args['device'];
  if (rawDevice == null || rawDevice.trim().isEmpty) {
    throw ArgumentError('op=connect 需要 device=主机:端口（先 op=scan 看 id）');
  }
  final ({String host, int port}) endpoint = parseInterconnectLanEndpoint(
    rawDevice,
  );
  final DiscoveredPairingProbeOutcome outcome =
      await (probe ??
          (String host, int port) => probeDiscoveredPairingEndpointDetailed(
            host: host,
            port: port,
            // 不知道 mDNS 的 tls 标志：https 先试（TLS host 一次握手就认出来）。
            tlsAdvertised: true,
          ))(endpoint.host, endpoint.port);
  final DiscoveredPairingProbeResult? result = outcome.result;
  if (result == null) {
    throw StateError(
      '探测不到 ${endpoint.host}:${endpoint.port} 上的 Fushi'
      '（${outcome.failure?.name ?? 'unreachable'}）',
    );
  }
  return (pair ??
      (DiscoveredPairingProbeResult r, String? fp) =>
          pairInterconnectEndpointForCli(appModel, r, fingerprint: fp))(
    result,
    args['fingerprint'],
  );
}

SettingsCliAction interconnectLanDevicesCliAction() => SettingsCliAction(
  params: const <SettingsCliParam>[
    SettingsCliParam(
      'op',
      help: 'scan = 扫描局域网（缺省）；connect = 与一台设备配对',
      required: false,
    ),
    SettingsCliParam(
      'seconds',
      help: 'op=scan 扫多少秒（1–30，缺省 5）',
      required: false,
    ),
    SettingsCliParam(
      'device',
      help: 'op=connect 的目标：扫描结果的 id（主机:端口）',
      required: false,
    ),
    SettingsCliParam(
      'fingerprint',
      help: 'op=connect 且主机是 https 时：核对过的主机证书指纹（不给时报回来供核对）',
      required: false,
    ),
  ],
  run: (SettingsContext c, Map<String, String> args) =>
      interconnectLanDevicesActionForCli(
        c.appModel,
        args,
        scan: (Duration d) => scanInterconnectLanDevices(
          SyncRepository(c.appModel.database),
          c.ref.read(syncHostProvider).syncServerController,
          duration: d,
        ),
      ),
);

// ── 主机服务（本机当 host）────────────────────────────────────────────

/// host 端口的文本 → 端口号（纯校验，不写库）。不合法抛 [ArgumentError]。
int parseInterconnectHostPort(String raw) {
  final int? port = int.tryParse(raw.trim());
  if (port == null || port < 1 || port > 65535) {
    throw ArgumentError('port 取 1–65535，收到「$raw」');
  }
  return port;
}

/// 改 host 端口（下次启动生效，不弹跳正在跑的 host）。不合法抛 [ArgumentError]。
Future<int> setInterconnectHostPort(SyncRepository repo, String raw) async {
  final int port = parseInterconnectHostPort(raw);
  await repo.setServerPort(port);
  return port;
}

/// 切 TLS 并在 host 正在跑时重启让新 scheme 立即生效；返回重启结果（没在跑 = null）。
/// scheme 变了，已配对设备的存量地址 / 指纹不再匹配，要重新配对。
Future<FushiServerStartOutcome?> setInterconnectHostTls(
  SyncRepository repo,
  FushiSyncServerController controller,
  bool enabled,
) async {
  await repo.setServerTlsEnabled(enabled);
  return controller.isRunning ? controller.restart() : null;
}

/// [setInterconnectHostTls] 之后要不要提示「已配对设备需重新配对」：只有切换真的生效才
/// 提示——host 没在跑（[outcome] 为 null，下次启动即用新 scheme）或重启成功。重启失败
/// （端口被占 / 证书生成失败）时 host 根本没在跑，只报失败原因，不叫人重新配对
/// （BUG-1563）。设置页与 CLI 共用这一个判据。
bool interconnectTlsRepairHintApplies(FushiServerStartOutcome? outcome) =>
    outcome == null || outcome is FushiServerStarted;

/// 重新生成 host 令牌（旧令牌即刻作废）；host 正在跑时重启让新令牌生效。
Future<FushiServerStartOutcome?> regenerateInterconnectHostToken(
  SyncRepository repo,
  FushiSyncServerController controller,
) async {
  await repo.setServerPassword(FushiSyncServer.generateToken());
  return controller.isRunning ? controller.restart() : null;
}

/// 标记 / 取消「我的设备」。只有配对时证明过设备钥匙的 peer 标得上（同设置页按钮
/// 只对它们出现）。返回最终是否为「我的设备」。
Future<bool> setInterconnectOwnerDevice(
  FushiSyncServerController controller,
  String peerId,
  bool owner,
) async {
  final List<FushiPairedPeerRow> peers = await controller.pairedPeers();
  if (!peers.any((FushiPairedPeerRow p) => p.peerId == peerId)) {
    throw ArgumentError(
      '没有这台已配对设备：$peerId（config run sync.server_mode --yes 看列表）',
    );
  }
  if (owner &&
      !(await controller.deviceKeyVerifiedPeerIds()).contains(peerId)) {
    throw StateError('这台设备配对时没证明过设备钥匙，不能标成「我的设备」（让它重新配对）');
  }
  return controller.setOwnerDevicePeer(peerId, owner);
}

/// host 启动 / 重启结果 → 终端文本；成功为 null。
String? interconnectHostStartError(FushiServerStartOutcome? outcome) =>
    switch (outcome) {
      null || FushiServerStarted() => null,
      FushiServerPortInUse(:final int port) => '端口 $port 已被占用，主机没在运行',
      FushiServerStartError(:final String message) =>
        '主机启动失败：${redactInterconnectCliSecrets(message)}',
    };

/// 主机服务的当前配置（令牌只报有没有）。
Future<Map<String, Object?>> interconnectHostConfigForCli(
  SyncRepository repo,
  FushiSyncServerController controller,
) async {
  final Set<String> owners = await controller.ownerDevicePeerIds();
  final Set<String> keyVerified = await controller.deviceKeyVerifiedPeerIds();
  return <String, Object?>{
    'enabled': await repo.isServerEnabled(),
    'running': controller.isRunning,
    'port': await repo.getServerPort(),
    'boundPort': ?controller.boundPort,
    'tls': await repo.getServerTlsEnabled(),
    'tokenSet': (await repo.getServerPassword())?.isNotEmpty ?? false,
    'publicUrls': await repo.getInterconnectPublicUrls(),
    'p2p': await repo.isInterconnectP2pEnabled(),
    'relayUrls': await repo.getInterconnectP2pRelayUrls(),
    if (controller.p2pLastError != null)
      'p2pError': redactInterconnectCliSecrets(controller.p2pLastError!),
    'pairedPeers': <Map<String, Object?>>[
      for (final FushiPairedPeerRow p in await controller.pairedPeers())
        <String, Object?>{
          'peerId': p.peerId,
          if (p.deviceName != null) 'deviceName': p.deviceName,
          if (p.lastSeenIp != null) 'lastSeenIp': p.lastSeenIp,
          'owner': owners.contains(p.peerId),
          'keyVerified': keyVerified.contains(p.peerId),
        },
    ],
  };
}

/// 主机服务改动后要同步到设置页内存态的事（端口摘要 / 主机角色）。
typedef InterconnectHostCliHooks = ({
  void Function(int port) portChanged,
  void Function(bool running) runningChanged,
});

/// `config run sync.server_mode --yes [--arg op=…]`：
/// - `status`（缺省）：当前配置与已配对设备；
/// - `set`：`port` / `tls` / `public_urls` / `p2p` / `relay_urls`（给哪个改哪个）；
/// - `owner`：`peer=<peerId> owner=true|false`；
/// - `reset_token`：重新生成令牌（旧令牌作废，用它的设备要重新配对 / 重填）。
/// 启停 host 用 `peer host start|stop`，吊销已配对设备用 `peer revoke`。
Future<Map<String, Object?>> interconnectHostActionForCli(
  SyncRepository repo,
  FushiSyncServerController controller,
  Map<String, String> args, {
  required InterconnectHostCliHooks hooks,
}) async {
  final String op = _requireOp(args, const <String>[
    'status',
    'set',
    'owner',
    'reset_token',
  ], 'status');
  final List<String> notes = <String>[];
  void consume(FushiServerStartOutcome? outcome) {
    if (outcome == null) return;
    final String? error = interconnectHostStartError(outcome);
    hooks.runningChanged(error == null);
    if (error != null) notes.add(error);
  }

  switch (op) {
    case 'set':
      const Set<String> keys = <String>{
        'port',
        'tls',
        'public_urls',
        'p2p',
        'relay_urls',
      };
      if (!args.keys.any(keys.contains)) {
        throw ArgumentError('op=set 至少给一个：${keys.join(' / ')}');
      }
      // 先把全部参数解析 / 校验完，再开始写：任何一个不合法都不会留下半截改动。
      final String? rawPort = args['port'];
      final int? port = rawPort == null
          ? null
          : parseInterconnectHostPort(rawPort);
      final String? rawPublicUrls = args['public_urls'];
      final List<String>? publicUrls = rawPublicUrls == null
          ? null
          : splitInterconnectCliList(rawPublicUrls);
      final String? rawTls = args['tls'];
      final bool? tls = rawTls == null
          ? null
          : parseInterconnectCliBool(rawTls, 'tls');
      final String? rawP2p = args['p2p'];
      final bool? p2p = rawP2p == null
          ? null
          : parseInterconnectCliBool(rawP2p, 'p2p');
      final String? rawRelays = args['relay_urls'];
      final List<String>? relays = rawRelays == null
          ? null
          : splitInterconnectCliList(rawRelays);

      if (port != null) {
        await repo.setServerPort(port);
        hooks.portChanged(port);
        if (controller.isRunning) notes.add('端口下次启动主机时生效');
      }
      if (publicUrls != null) {
        // 每次请求实时读，改完不必重启 host。
        await repo.setInterconnectPublicUrls(publicUrls);
      }
      if (tls != null && tls != await repo.getServerTlsEnabled()) {
        final FushiServerStartOutcome? outcome = await setInterconnectHostTls(
          repo,
          controller,
          tls,
        );
        consume(outcome);
        if (interconnectTlsRepairHintApplies(outcome)) {
          notes.add(t.sync_server_tls_repair_hint);
        }
      }
      if (p2p != null) await controller.setP2pEnabled(p2p);
      if (relays != null) await controller.setP2pRelayUrls(relays);
    case 'owner':
      final String? peer = args['peer'];
      final String? owner = args['owner'];
      if (peer == null || owner == null) {
        throw ArgumentError('op=owner 需要 peer=<peerId> 与 owner=true|false');
      }
      await setInterconnectOwnerDevice(
        controller,
        peer.trim(),
        parseInterconnectCliBool(owner, 'owner'),
      );
    case 'reset_token':
      consume(await regenerateInterconnectHostToken(repo, controller));
      notes.add('令牌已重新生成（不回显；在 app 的「主机服务」里查看 / 复制）');
  }
  return <String, Object?>{
    ...await interconnectHostConfigForCli(repo, controller),
    if (notes.isNotEmpty) 'notes': notes,
  };
}
