/// 自动备份设置的偏好键（类型化登记；键名见 `preference_keys.dart`，冻结）。
///
/// 描述这台设备（自定义文件夹是本机路径）：[PrefPolicy.local]，恢复备份不替这台设备改掉它的
/// 备份设置。`SyncRepository.prefKeyDefs` 登记这里的同一批对象，读写只经
/// `auto_backup_settings.dart` 的 `readAutoBackupSettings` / `writeAutoBackupSettings`。
///
/// 单独一个文件、只依赖 fushi_core：`sync_repository.dart` 要登记它们，而
/// `auto_backup_settings.dart` 经备份服务间接依赖 `sync_repository.dart`，放那里会多一条 import 环。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/models/preference_keys.dart'
    show
        kAutoBackupCategoriesPrefKey,
        kAutoBackupCloudMeteredPrefKey,
        kAutoBackupCloudPrefKey,
        kAutoBackupFolderPrefKey,
        kAutoBackupIntervalPrefKey,
        kAutoBackupMirrorFolderPrefKey,
        kAutoBackupMirrorLabelPrefKey,
        kAutoBackupServerPrefKey,
        kAutoBackupSrsMediaPrefKey,
        kAutoBackupTimePrefKey;

/// 间隔（`AutoBackupInterval.name`），缺省每天（D1）。
const PrefKey<String> kAutoBackupIntervalPref = PrefKey<String>(
  kAutoBackupIntervalPrefKey,
  defaultValue: 'daily',
  policy: PrefPolicy.local,
  kind: PrefKind.setting,
);

/// 偏好时刻（当天第几分钟）；-1 = 不指定。
const PrefKey<int> kAutoBackupTimePref = PrefKey<int>(
  kAutoBackupTimePrefKey,
  defaultValue: -1,
  policy: PrefPolicy.local,
  kind: PrefKind.setting,
);

/// 带哪些文件树（JSON 字符串数组）；'' = 默认（字体）。
const PrefKey<String> kAutoBackupCategoriesPref = PrefKey<String>(
  kAutoBackupCategoriesPrefKey,
  defaultValue: '',
  policy: PrefPolicy.local,
  kind: PrefKind.setting,
);

/// 带不带复习媒体（D2，缺省不带）。
const PrefKey<bool> kAutoBackupSrsMediaPref = PrefKey<bool>(
  kAutoBackupSrsMediaPrefKey,
  defaultValue: false,
  policy: PrefPolicy.local,
  kind: PrefKind.setting,
);

/// 桌面端自定义文件夹；'' = 默认还原点目录。
const PrefKey<String> kAutoBackupFolderPref = PrefKey<String>(
  kAutoBackupFolderPrefKey,
  defaultValue: '',
  policy: PrefPolicy.local,
  kind: PrefKind.setting,
);

/// 移动端用户文件夹的授权句柄（Android SAF 树 URI / iOS 安全作用域书签）；'' = 没设。只在这台设备有效。
const PrefKey<String> kAutoBackupMirrorFolderPref = PrefKey<String>(
  kAutoBackupMirrorFolderPrefKey,
  defaultValue: '',
  policy: PrefPolicy.local,
  kind: PrefKind.setting,
);

/// [kAutoBackupMirrorFolderPref] 那个文件夹的显示名；'' = 用句柄本身。
const PrefKey<String> kAutoBackupMirrorLabelPref = PrefKey<String>(
  kAutoBackupMirrorLabelPrefKey,
  defaultValue: '',
  policy: PrefPolicy.local,
  kind: PrefKind.setting,
);

/// 每份定时备份也复制到已配置的同步服务（缺省关）。
const PrefKey<bool> kAutoBackupCloudPref = PrefKey<bool>(
  kAutoBackupCloudPrefKey,
  defaultValue: false,
  policy: PrefPolicy.local,
  kind: PrefKind.setting,
);

/// 云端副本也用计流量的网络上传（缺省关 = 只在不计流量的网络上传）。
const PrefKey<bool> kAutoBackupCloudMeteredPref = PrefKey<bool>(
  kAutoBackupCloudMeteredPrefKey,
  defaultValue: false,
  policy: PrefPolicy.local,
  kind: PrefKind.setting,
);

/// 每份定时备份也复制到已配对的 Fushi 服务器（第 4 期 A，缺省关；与 [kAutoBackupCloudPref] 互不影响）。
const PrefKey<bool> kAutoBackupServerPref = PrefKey<bool>(
  kAutoBackupServerPrefKey,
  defaultValue: false,
  policy: PrefPolicy.local,
  kind: PrefKind.setting,
);

/// 全部自动备份偏好键（登记用）。
const List<PrefKeyDef> kAutoBackupPrefKeys = <PrefKeyDef>[
  kAutoBackupCategoriesPref,
  kAutoBackupCloudMeteredPref,
  kAutoBackupCloudPref,
  kAutoBackupFolderPref,
  kAutoBackupIntervalPref,
  kAutoBackupMirrorFolderPref,
  kAutoBackupMirrorLabelPref,
  kAutoBackupServerPref,
  kAutoBackupSrsMediaPref,
  kAutoBackupTimePref,
];
