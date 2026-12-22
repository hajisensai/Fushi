/// BT 站相关偏好里，备份 / 同步的键策略表也要点名的键（那张表各平台都在，BT 站的实现不是）。
library;

/// 迁移已跑标记（设备本地）：`migrated` = 判成老用户并迁过；`fresh` = 判成新装，
/// 不迁。标记在就不再跑——用户之后删掉迁出的站点不会被加回来。
const String kBtSitesLegacyMigrationPref = 'resource_bt_sites_legacy_migrated';
