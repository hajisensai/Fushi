/// 设备本地的一次性标记键：同步 / 备份的偏好登记表要认它们，写它们的功能不一定在本构建里。
library;

/// 迁移已跑标记（设备本地）：`migrated` = 判成老用户并迁过；`fresh` = 判成新装，
/// 不迁。标记在就不再跑——用户之后删掉迁出的站点不会被加回来。
const String kBtSitesLegacyMigrationPref = 'resource_bt_sites_legacy_migrated';
