## BUG-7070 · 远程封面磁盘缓存只留 200 张，封面多的书架每次进去都重新下载
- **报告**：2027-01-01（应用内反馈 pYjYkLQ2gp）
- **真实性**：✅ 真 bug。`fushi/lib/src/utils/net/app_http_image.dart` `AppImageCacheManager` 没设张数上限，用了 flutter_cache_manager 的默认值 200。封面超过 200 张时，先下载的很快被删，来回进页面就反复变灰、重下。
- **[x] ① 已修复** — 上限设为 3000 张（`kAppImageCacheMaxObjects`），两种构造共用一份配置；缓存位置不变，已有封面不用重下。30 天没用到的照旧删，存储管理里照旧能清。
- **[x] ② 已加自动化测试** — `fushi/test/utils/net/app_image_cache_capacity_test.dart`。
- **备注**：磁盘占用会比以前多，按常见封面 50～200 KB 算，满额约 150～600 MB。
