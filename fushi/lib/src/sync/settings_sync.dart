/// 可移植偏好设置：判定 + 跨设备合并（反馈 AWp-0BtDDv）。
///
/// 用户诉求：备份与同步只带了少量设置（词典等），希望「除了平台相关、需要本机路径、
/// 依赖外部工具（如 AnkiConnect）的，其余设置都能带上」。所有者批准：备份 / 同步可选
/// 包含全部偏好设置，排除不可移植项，排除清单明确、有测试。
///
/// 现状核对（不是「备份里没有设置」）：
/// - 备份导出的 `settings` 类别本来就带整张 `preferences`（只剔凭据 / 设备本地），
///   但只有**覆盖导入 + 勾「导入设置」**才会用上；**合并导入**恒保留本机设置——
///   `BackupMergeEngine` 对 preferences 只合并几处点名的内容键（收藏句、有声书位置、
///   音频来源、书名改名），其余设置一行都不进来。
/// - 云同步 / 互联同步**没有任何设置通道**（互联只有「外部服务身份」小白名单与手动的
///   整份 Profile 搬运）。
///
/// 所以补的是两个开关，共用本文件这一个判定：
/// 1. 同步页「同步设置」：每台设备在同步根 `__settings__/` 下写一份自己的可移植设置
///    快照（`settings-<deviceId>.json`，按设备分文件，两台设备并发写互不覆盖），读取
///    时把所有对端快照按 key 取最新，再与本机按修改时刻 LWW（任何一轮、任何设备
///    同一规则，没有「首次开启以远端为准」）。
/// 2. 备份页「合并导入时包含设置」：合并导入时按同一判定把备份里的可移植设置并进来，
///    同样按修改时刻取较新者。
library;

import 'dart:convert';

import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/prefs/non_portable_setting_shape.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/privacy/music_sync_scope.dart';
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:meta/meta.dart';

/// 「一条 preferences key 能不能作为设置跨设备流动」的唯一判定。
///
/// 真相源是偏好键登记表的 [PrefPolicy.syncable]（[kFushiPrefRegistry] 的生效策略），
/// 本类不再自己叠名单。一个键不可同步，来自下面几种声明之一（[exclusionReason] 给出
/// 是哪一种）：
/// 1. 不随 Profile 的键——凭据 / 设备本地（`PrefRedactionPolicy` 与
///    `SyncRepository.deviceLocalPrefKeys`）、本库状态标记（版本号、首启、迁移结论、
///    激活 Profile id）、按条目的内容状态（有声书位置 / 速度、书名改名、扫描索引……）、
///    这台设备的界面布局（缩放、语言、导航栏、页签顺序）、更新通道与代理。
/// 2. 内容注册表（`backupContentPrefKeyDefs`）——收藏句 / 本地音频库 / 音频来源 /
///    字体目录：各有自己的资产通道，值里是本机文件路径。
/// 3. 名字形状兜底（登记表的形状规则）——[DeviceChannelShapeRule] 的设备通道 / 本机状态
///    前缀（同时不随 Profile），[NonPortableSettingShapeRule] 的平台状态前缀与本机路径、
///    窗口几何、平台专属、外部工具连接的切词。
abstract final class PortableSettingsPolicy {
  /// [key] 能否作为设置跨设备流动。
  static bool isPortable(String key) =>
      !kFushiPrefRegistry.has(key, PrefTrait.unsyncable);

  /// [key] 不可移植的原因（测试与诊断用）；可移植时 null。判定只看生效策略的
  /// [PrefPolicy.syncable]，下面只是把「为什么」说成人话。
  static String? exclusionReason(String key) {
    final PrefPolicy policy = kFushiPrefRegistry.policyOf(key);
    if (policy.syncable) return null;
    if (!policy.profileScoped) {
      return kDeviceChannelShapeRule.reasonFor(key) ??
          'device-local / credential / per-item state (ProfileKeys)';
    }
    if (policy.backup != PrefBackup.settings) {
      return 'content registry with its own sync channel';
    }
    return kNonPortableSettingShapeRule.reasonFor(key) ??
        'declared not syncable';
  }
}

/// 一项可移植设置：原样的持久化值 + 最后修改时刻（`preferences.updated_at`，毫秒；
/// 0 = 时刻未知，见 `Preferences.updatedAt` 的文档）。
@immutable
class PortableSettingValue {
  const PortableSettingValue(this.value, this.updatedAt);

  final String value;
  final int updatedAt;

  @override
  bool operator ==(Object other) =>
      other is PortableSettingValue &&
      other.value == value &&
      other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(value, updatedAt);
}

/// 一台设备发布的可移植设置快照（`__settings__/settings-<deviceId>.json`）。
///
/// [state] 是第 3 批 F5b 搬出偏好表的状态字段（逐条视频播放设置、学习时长覆盖、TTS
/// 断点……，`state_sync.dart` 的 [kStateSyncFields]）：v182 它们是可同步的偏好键，搬表
/// 后照样随这份快照流动（BUG-5780）。只**增**字段、不升 [version]：v182 对端只读
/// `entries`、忽略多出来的 `state`，还能照常同步偏好设置。
@immutable
class SettingsSnapshot {
  const SettingsSnapshot({
    required this.deviceId,
    required this.entries,
    this.state = const <String, StateSyncEntry>{},
  });

  static const String format = 'fushi.settings';
  static const int version = 1;

  final String deviceId;
  final Map<String, PortableSettingValue> entries;

  /// 状态字段（[StateSyncEntry.key] → 字段）。
  final Map<String, StateSyncEntry> state;

  /// 确定性编码（key 排序）：内容相同 ⇒ 字节相同，回写前据此判断要不要写。
  String canonicalJson() {
    final List<String> keys = entries.keys.toList()..sort();
    return jsonEncode(<String, Object?>{
      'format': format,
      'version': version,
      'deviceId': deviceId,
      'entries': <String, Object?>{
        for (final String k in keys)
          k: <String, Object?>{
            'v': entries[k]!.value,
            't': entries[k]!.updatedAt,
          },
      },
      if (state.isNotEmpty)
        'state': <String, Object?>{
          for (final String k in state.keys.toList()..sort())
            k: <String, Object?>{'v': state[k]!.value, 't': state[k]!.at},
        },
    });
  }

  Object? toJson() => jsonDecode(canonicalJson());

  /// 解析对端快照；格式不对抛 [FormatException]。读入时**再过一遍**
  /// [PortableSettingsPolicy]：对端可能是判定更宽的旧 / 新版本，不能因为它发了就收。
  @remoteJsonParser
  static SettingsSnapshot fromJson(Object? json) {
    if (json is! Map || json['format'] != format) {
      throw const FormatException('not a fushi settings snapshot');
    }
    final Object? v = json['version'];
    if (v is! int || v > version) {
      throw FormatException('unsupported settings snapshot version: $v');
    }
    final Object? rawEntries = json['entries'];
    if (rawEntries is! Map) {
      throw const FormatException('settings snapshot without entries');
    }
    final Map<String, PortableSettingValue> entries =
        <String, PortableSettingValue>{};
    rawEntries.forEach((Object? k, Object? e) {
      if (k is! String || e is! Map) return;
      final Object? value = e['v'];
      final Object? t = e['t'];
      if (value is! String) return;
      if (!PortableSettingsPolicy.isPortable(k)) return;
      entries[k] = PortableSettingValue(value, t is int ? t : 0);
    });
    // 状态段：键不是登记过的表 / 字段的（对端版本不同）丢掉，不进合并。
    final Map<String, StateSyncEntry> state = <String, StateSyncEntry>{};
    final Object? rawState = json['state'];
    if (rawState is Map) {
      rawState.forEach((Object? k, Object? e) {
        if (k is! String || e is! Map) return;
        final (String, String, String)? parsed = parseStateSyncKey(k);
        if (parsed == null) return;
        final Object? t = e['t'];
        final StateSyncEntry entry = StateSyncEntry(
          table: parsed.$1,
          row: parsed.$2,
          field: parsed.$3,
          value: _stateValueFromWire(e['v']),
          at: t is int && t > 0 ? t : 0,
        );
        state[entry.key] = entry;
      });
    }
    final Object? id = json['deviceId'];
    return SettingsSnapshot(
      deviceId: id is String ? id : '',
      entries: entries,
      state: state,
    );
  }
}

/// 状态段一个字段的值（对端 JSON：标量 / 列表 / 对象）逐层拷成本进程的值，交给
/// [StateSyncEntry] 的不再是对端文档的一部分。不是 JSON 值（对象键不是字符串等）抛
/// [FormatException]，整份快照按坏快照处理。
Object? _stateValueFromWire(Object? raw) => switch (raw) {
  null => null,
  final bool b => b,
  final num n => n,
  final String s => s,
  final List<Object?> list => <Object?>[
    for (final Object? item in list) _stateValueFromWire(item),
  ],
  final Map<Object?, Object?> map => <String, Object?>{
    for (final MapEntry<Object?, Object?> entry in map.entries)
      _stateKeyFromWire(entry.key): _stateValueFromWire(entry.value),
  },
  _ => throw FormatException('state value is not JSON: ${raw.runtimeType}'),
};

String _stateKeyFromWire(Object? key) => key is String
    ? key
    : throw FormatException('state value object key is not a string: $key');

/// 同步根下设置快照的命名空间与文件名。
const String kSyncSettingsNamespace = '__settings__';

/// 本设备快照的文件名。
String settingsSnapshotNameFor(String deviceId) => 'settings-$deviceId.json';

/// 是否是设置快照文件名。
bool isSettingsSnapshotName(String name) =>
    name.startsWith('settings-') && name.endsWith('.json');

/// 把多份对端快照折叠成「每个 key 最新的那份值」。时刻相同取字典序较大的值，
/// 保证与折叠顺序无关（各设备折出同一个结果）。时刻按 [trustedStoredSyncStamp] 比
/// （BUG-3367 毒戳纪律）：时钟走快的设备写下的未来戳按 0，不会在折叠里永远胜出。
Map<String, PortableSettingValue> foldSettingsSnapshots(
  Iterable<SettingsSnapshot> snapshots, {
  required int nowMs,
}) {
  int stamp(PortableSettingValue v) =>
      trustedStoredSyncStamp(v.updatedAt, nowMs: nowMs);
  final Map<String, PortableSettingValue> out =
      <String, PortableSettingValue>{};
  for (final SettingsSnapshot s in snapshots) {
    s.entries.forEach((String k, PortableSettingValue v) {
      final PortableSettingValue? cur = out[k];
      if (cur == null ||
          stamp(v) > stamp(cur) ||
          (stamp(v) == stamp(cur) && v.value.compareTo(cur.value) > 0)) {
        out[k] = v;
      }
    });
  }
  return out;
}

/// 远端设置里该落到本机的那部分：**每项按真实修改时刻严格 LWW**，对哪台设备都一样。
///
/// 本机没有这项、或远端时刻**严格更新**（且值不同）才采纳；平局保留本机（与
/// `FushiDatabase.setPrefIfNewer` 同一规则）。「更新」按 [syncStampNewer] 判（两侧的
/// 毒戳都按 0），采纳的值带 [capFutureSyncStamp] 截过的时刻——在线同步与备份合并
/// 导入共用这一份，毒戳既压不住本机、也不随采纳扩散进本库。
///
/// 没有「首次对齐以远端为准」的特例：那条规则让先开同步的新设备把它从没改过的
/// 默认值整批盖到后开同步的老设备上，且关掉再开会重演。比较键 `updated_at` 记的是
/// 「这项的值最后一次真正改变的时刻」（值没变的重写不刷新它，见
/// `FushiDatabase.setPref`），从没被改过的默认值要么根本没有行、要么停在它当初
/// 落下的时刻，不会凭「后开同步」压过别处真改过的设置。
Map<String, PortableSettingValue> settingsToAdopt({
  required Map<String, PortableSettingValue> local,
  required Map<String, PortableSettingValue> remote,
  required int nowMs,
}) {
  final Map<String, PortableSettingValue> out =
      <String, PortableSettingValue>{};
  remote.forEach((String k, PortableSettingValue r) {
    if (!PortableSettingsPolicy.isPortable(k)) return;
    final PortableSettingValue? l = local[k];
    if (l == null ||
        (syncStampNewer(r.updatedAt, l.updatedAt, nowMs: nowMs) &&
            l.value != r.value)) {
      out[k] = PortableSettingValue(
        r.value,
        capFutureSyncStamp(r.updatedAt, nowMs: nowMs),
      );
    }
  });
  return out;
}

/// 读本机全部可移植设置（key → 值 + 修改时刻）。
///
/// 值是**本机形态**：路径类键（`PrefKey.pathShape`，第 3 批 D2）在库里存逻辑路径，出境前
/// 换回本机路径（[FushiDatabase.localPrefValue]），快照的线上形态与 v182 相同（设计 §5「设置
/// 同步没有字段改形」）；入境经 [applyAdoptedSettings] → `setPrefIfNewer` 的写边界换回库内形态。
Future<Map<String, PortableSettingValue>> loadLocalPortableSettings(
  FushiDatabase db,
) async {
  final List<PreferenceRow> rows = await db.getAllPrefRows();
  // 整个列表使用一个 LWW 时钟，删除其中一项再上传会覆盖其它设备的顺序。
  final bool localSources = db.lockedMusicPluginIds().isNotEmpty;
  return <String, PortableSettingValue>{
    for (final PreferenceRow r in rows)
      if (PortableSettingsPolicy.isPortable(r.key) &&
          !(localSources &&
              (r.key == 'music_online_sources' ||
                  r.key == 'music_lyrics_providers')))
        r.key: PortableSettingValue(
          db.localPrefValue(r.key, r.value),
          r.updatedAt,
        ),
  };
}

/// 把 [adopt] 写进本机（沿用对端时刻，严格更新才写，判据与 [settingsToAdopt] 同一个
/// [nowMs]）；返回实际改动的行数。在线同步与备份合并导入都经这里落库。
///
/// 键是 [adopt] 的各个键，调用处看不出读的是哪些键（[rawPrefOpaqueAccess]）。
@rawPrefOpaqueAccess
Future<int> applyAdoptedSettings(
  FushiDatabase db,
  Map<String, PortableSettingValue> adopt, {
  required int nowMs,
}) async {
  final Set<String> wrote = await db
      .setPrefsIfNewer(<String, ({String value, int updatedAt})>{
        for (final MapEntry<String, PortableSettingValue> e in adopt.entries)
          e.key: (value: e.value.value, updatedAt: e.value.updatedAt),
      }, nowMs: nowMs);
  return wrote.length;
}

/// 本机状态字段（`state_sync.dart`）按快照键排好；本机快照的 `state` 段。
Future<Map<String, StateSyncEntry>> loadLocalStateSyncEntries(
  FushiDatabase db,
) async {
  final List<StateSyncEntry> entries = await db.readStateSyncEntries();
  final MusicSyncScope scope = await MusicSyncScope.load(db);
  bool hidden(StateSyncEntry e) {
    if (e.table != kStateSyncCoverage) return false;
    final Object? row = jsonDecode(e.row);
    return row is List &&
        row.first == kMediaPlayCoverageMusic &&
        scope.hidesTrack(row.last as String);
  }

  return <String, StateSyncEntry>{
    for (final StateSyncEntry e in entries)
      if (!hidden(e)) e.key: e,
  };
}

/// 本机状态字段相对上一份已发布快照新增 / 改了值的项数（口径同
/// [countOutgoingSettingChanges]）。
int countOutgoingStateChanges({
  required Map<String, StateSyncEntry> previous,
  required Map<String, StateSyncEntry> current,
  required Set<String> adopted,
}) {
  int n = 0;
  current.forEach((String k, StateSyncEntry v) {
    if (adopted.contains(k)) return;
    if (previous[k]?.encodedValue != v.encodedValue) n++;
  });
  return n;
}

/// 本机快照相对上一份已发布快照新增 / 改了值的设置项数（BUG-4501，手动同步摘要的
/// 「↑N 项设置」）。[adopted] 是本轮刚从对端采纳的 key：它们只是把合并结果回写进本机
/// 快照，不是本机发出的变更，不计数。
int countOutgoingSettingChanges({
  required Map<String, PortableSettingValue> previous,
  required Map<String, PortableSettingValue> current,
  required Set<String> adopted,
}) {
  int n = 0;
  current.forEach((String k, PortableSettingValue v) {
    if (adopted.contains(k)) return;
    if (previous[k]?.value != v.value) n++;
  });
  return n;
}
