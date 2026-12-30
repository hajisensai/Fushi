/// 设备本地的一次性标记键：同步 / 备份的偏好登记表要认它们，写它们的功能不一定在本构建里。
library;

/// 旧内置 BT 站升级迁移的已跑标记。迁移已删除（安装包不带任何站点地址），这个键冻结、
/// 不再读写；旧安装里还留着它，登记表继续认它，备份 / 同步才不会把它带到别的设备。
const String kBtSitesLegacyMigrationPref = 'resource_bt_sites_legacy_migrated';
