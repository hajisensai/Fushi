/// 漫画在线偏好的默认值与取值范围：设置页与偏好仓库读写，所有平台都有。
library;

/// 默认目录站点（偏好 `manga_online_catalog_base_url` 空值时的回退）。
const String kMokuroMoeDefaultBaseUrl = 'https://mokuro.moe';

/// 在线封面磁盘缓存的保留天数（偏好 `manga_cover_cache_max_age_days`）的范围与默认值。
///
/// 用户诉求是「缓存失效时间拉长」（BUG-2450）：封面几乎不变，旧默认 30 天让常翻的
/// 源每月整批重下一遍。默认 180 天；下限 30 天保住「封面真换了也能在一个月内跟上」，
/// 上限 360 天配合 512 条 / 64 MB 的容量整理，条目不会真的永驻。
const int kMangaCoverCacheMinDays = 30;
const int kMangaCoverCacheMaxDays = 360;
const int kMangaCoverCacheDefaultMaxAgeDays = 180;
