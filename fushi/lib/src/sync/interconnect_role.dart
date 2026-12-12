/// 互联角色的单一判据（拍板台 review-interconnect-role-single-source，维护者选 B：两种角色可并存）。
///
/// 以前互联角色没有派生值：设置的显隐按「互联开着 / 本机不是主机」藏，运行时读原始开关——
/// 互联总开关关着时旧的 `serverEnabled=true` 照样在启动时拉起主机服务；本机当主机、同时配着
/// 对端地址时，client 轮次照跑，client 区（共享 / 上传 / 使用主机的能力）与云通道的自动 / 立即
/// 同步却按主机身份藏着。现在：
///
/// - 角色由三个存值派生成 [InterconnectRoles]：host = 互联总开关开 且 主机开关开；client = 互联
///   总开关开 且 有已配对的 host。两者互相独立，同一台设备可以既当主机又连别的主机。总开关
///   关着时两种角色都不成立：主机服务不起、client 轮次不跑。
/// - 设置页（同步读偏好缓存）与同步层（只有库，经 [loadSyncApplicabilityInputs] 读同几把键
///   在库里的原值）走同一个读法 [interconnectRolesOf] 与同一个 [InterconnectRoles.derive]。
/// - 依赖角色的设置行 / 分组用下面几个 [SettingApplicability] 声明显隐，运行时经它们的
///   `.effective` 读生效值（守卫 `setting_applicability_guard_test.dart`）。
library;

import 'package:fushi/src/models/module_id.dart'
    show ModuleId, ModuleVisibility;
import 'package:fushi/src/models/module_registry.dart'
    show isSettingsDestinationVisible;
import 'package:fushi/src/settings/setting_applicability.dart';
import 'package:fushi/src/settings/settings_destination_id.dart'
    show SettingsDestinationId;
import 'package:fushi/src/sync/interconnect_sync_backend.dart'
    show InterconnectSyncBackend;
import 'package:fushi/src/sync/sync_module_gate.dart' show syncModuleGate;
import 'package:fushi/src/sync/sync_repository.dart' show SyncRepository;
import 'package:fushi_core/fushi_core.dart' show PrefCodec, rawPrefAccess;
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/sync/sync_backend_type.dart' show SyncBackendType;

/// 这台设备此刻在互联里担任的角色（可并存）。
final class InterconnectRoles {
  const InterconnectRoles._({required this.hosting, required this.client});

  /// 唯一的派生规则。
  factory InterconnectRoles.derive({
    required bool interconnectEnabled,
    required bool serverEnabled,
    required bool hasPairedHost,
  }) => InterconnectRoles._(
    hosting: interconnectEnabled && serverEnabled,
    client: interconnectEnabled && hasPairedHost,
  );

  /// 本机作为主机：别的设备连进来（主机服务该跑）。
  final bool hosting;

  /// 本机作为 client：连已配对的 host（互联通道的同步轮次、共享 / 上传 / 使用主机的能力）。
  final bool client;

  /// 至少担任一种角色。
  bool get any => hosting || client;

  @override
  bool operator ==(Object other) =>
      other is InterconnectRoles &&
      other.hosting == hosting &&
      other.client == client;

  @override
  int get hashCode => Object.hash(hosting, client);

  @override
  String toString() => 'InterconnectRoles(hosting: $hosting, client: $client)';
}

/// 同步通道这一侧的派生事实：在 [InterconnectRoles] 之上再叠云备份通道的两个存值。
final class SyncRoleFacts {
  const SyncRoleFacts({
    required this.roles,
    required this.cloudSyncEnabled,
    required this.backendType,
  });

  /// 互联角色。
  final InterconnectRoles roles;

  /// 云备份通道总开关。
  final bool cloudSyncEnabled;

  /// 云备份那一格选的后端（选成互联时那一格跑的就是互联链路）。
  final SyncBackendType backendType;

  bool get _backendIsInterconnect => backendType == SyncBackendType.fushiServer;

  /// 云备份那一格这一轮跑不跑：总开关开着，且选的不是互联、或本机是互联 client（备份后端
  /// 选成互联时那一格就是 client 轮次，与互联通道同一个判据）。
  bool get cloudChannelRuns =>
      cloudSyncEnabled && (!_backendIsInterconnect || roles.client);

  /// 互联通道这一轮跑不跑：本机是互联 client。
  bool get interconnectChannelRuns => roles.client;

  /// 同步方式选的是互联、本机只当主机（不是 client）：主机是被动数据源，由连进来的 client
  /// 发起同步，本机没有出站同步可做（BUG-084）。
  bool get hostServesOnly =>
      _backendIsInterconnect && roles.hosting && !roles.client;
}

/// [prefs] 上的互联角色。设置页给偏好缓存（`PreferencesRepository`），同步层给库里读出的
/// 同几把键（[loadSyncApplicabilityInputs]）：读法与解码在这里只写一次。
InterconnectRoles interconnectRolesOf(PrefStore prefs) =>
    InterconnectRoles.derive(
      interconnectEnabled: prefs.prefOf<bool>(
        SyncRepository.interconnectEnabledPrefKey,
        false,
      ),
      serverEnabled: prefs.prefOf<bool>(
        SyncRepository.serverEnabledPrefKey,
        false,
      ),
      hasPairedHost: SyncRepository.hasPairedHostRows(
        _nonEmptyStored(
          prefs.prefOf<String>(SyncRepository.fushiClientUrlsPrefKey, ''),
        ),
      ),
    );

/// [prefs] 上的同步通道事实（读法同 [interconnectRolesOf]）。
SyncRoleFacts syncRoleFactsOf(PrefStore prefs) => SyncRoleFacts(
  roles: interconnectRolesOf(prefs),
  cloudSyncEnabled: prefs.prefOf<bool>(
    SyncRepository.cloudSyncEnabledPrefKey,
    true,
  ),
  backendType: SyncRepository.backendTypeOfStored(
    _nonEmptyStored(
      prefs.prefOf<String>(SyncRepository.backendTypePrefKey, ''),
    ),
  ),
);

/// 无标签存的字符串行（配对列表 JSON、后端名）：没存 = null。
///
/// 调用点各自带着静态的键读值再交给它：键不经形参转手，偏好键登记守卫查得到。
String? _nonEmptyStored(String raw) => raw.isEmpty ? null : raw;

bool _interconnectPageVisible(SettingApplicabilityInputs inputs) =>
    isSettingsDestinationVisible(
      SettingsDestinationId.interconnect,
      inputs.modules,
    );

bool _syncBackupPageVisible(SettingApplicabilityInputs inputs) =>
    isSettingsDestinationVisible(
      SettingsDestinationId.syncBackup,
      inputs.modules,
    );

/// 本机是互联 client 时才起作用的设置：「与已配对设备共享」「上传到互联对端」「使用主机的
/// 能力」三区，以及制卡分类里的「制卡到已配对设备」。运行时：互联通道的枚举、它的自动同步
/// 开关与分资产开关、跟随登录都经它读。
final SettingApplicability kInterconnectClientApplicability =
    SettingApplicability(
      id: 'interconnect.client',
      appliesWhen: (SettingApplicabilityInputs inputs) =>
          _interconnectPageVisible(inputs) &&
          interconnectRolesOf(inputs.prefs).client,
    );

/// 限时远程调试：本机当主机（已配对设备来拉）或当 client（推给所连 host）都讲得通，一种
/// 角色都没有时窗口没有对象可给。运行时：窗口的推送经它读。
final SettingApplicability kInterconnectRemoteDebugApplicability =
    SettingApplicability(
      id: 'interconnect.remote_debug',
      appliesWhen: (SettingApplicabilityInputs inputs) =>
          _interconnectPageVisible(inputs) &&
          interconnectRolesOf(inputs.prefs).any,
    );

/// 云备份通道的「自动同步」开关：云通道总开关开着、且不是「同步方式选互联而本机只当主机」。
/// 运行时：云通道的自动同步开关经它读。
final SettingApplicability kCloudAutoSyncApplicability = SettingApplicability(
  id: 'sync.cloud_auto_sync',
  appliesWhen: (SettingApplicabilityInputs inputs) {
    final SyncRoleFacts facts = syncRoleFactsOf(inputs.prefs);
    return _syncBackupPageVisible(inputs) &&
        facts.cloudSyncEnabled &&
        !facts.hostServesOnly;
  },
);

/// 「立即同步」「比较」：只在「同步方式选互联而本机只当主机」时没有意义（由 client 发起，
/// 那时换成一行说明）。运行时：`runManualFullSync` 经它判，答 [hostServesOnly] 而不是
/// 「没配置」。
final SettingApplicability kManualSyncApplicability = SettingApplicability(
  id: 'sync.manual_sync',
  appliesWhen: (SettingApplicabilityInputs inputs) =>
      _syncBackupPageVisible(inputs) &&
      !syncRoleFactsOf(inputs.prefs).hostServesOnly,
);

/// 同步层看到的模块可见性：同步层只认自己的模块门（[syncModuleGate]，AppModel 按同一份
/// `ModuleVisibility` 开合），所以这里只有 [ModuleId.sync] 这一维。上面这些判据只经
/// 「同步与备份 / 互联」两个分类的模块门读模块（都归 [ModuleId.sync]），测试
/// `interconnect_role_test.dart` 钉住它们与别的模块无关，这份视图对它们是精确的。
ModuleVisibility syncLayerModuleView() =>
    ModuleVisibility(<ModuleId>{if (syncModuleGate.isOpen) ModuleId.sync});

/// 同步层（只有库、没有已装载的偏好缓存）读上面这些判据用的输入：判据读的那几把键
/// （[SyncRepository.interconnectRolePrefKeys]）在库里的原值，模块一维取 [syncLayerModuleView]。
Future<SettingApplicabilityInputs> loadSyncApplicabilityInputs(
  SyncRepository repo,
) async => SettingApplicabilityInputs(
  modules: syncLayerModuleView(),
  prefs: _StoredRolePrefs(await repo.interconnectRolePrefRows()),
);

/// 同步层读互联角色（主机服务的启停、只问角色的消费方用）。
Future<InterconnectRoles> loadInterconnectRoles(SyncRepository repo) async =>
    interconnectRolesOf(
      _StoredRolePrefs(await repo.interconnectRolePrefRows()),
    );

/// 库里读出的判据键原值上的只读偏好视图；解码与偏好缓存同一个 [PrefCodec]。
final class _StoredRolePrefs implements PrefStore {
  const _StoredRolePrefs(this._rows);

  final Map<String, String> _rows;

  @override
  @rawPrefAccess
  Object? getPref(String key, {Object? defaultValue}) {
    final String? raw = _rows[key];
    return raw == null ? defaultValue : PrefCodec.decode(raw, defaultValue);
  }

  @override
  Future<void> setPref(String key, Object? value) =>
      throw UnsupportedError('read-only interconnect role view');
}

/// 本机作为互联 client 时、已鉴权的互联后端；不是 client（互联关着 / 没有已配对的 host）或
/// 鉴权失败返回 null。「从已配对 host 拿数据」的消费方（远端书架 / 视频 / 收藏来源、首页
/// 远端数据、制卡查重来源、复习快速通道……）一律经它，不各自拼「总开关 + restoreAuth」。
Future<InterconnectSyncBackend?> authenticatedInterconnectClient(
  SyncRepository repo,
) async {
  if (!(await loadInterconnectRoles(repo)).client) return null;
  final InterconnectSyncBackend backend = InterconnectSyncBackend.instance;
  return await backend.restoreAuth(repo) ? backend : null;
}
