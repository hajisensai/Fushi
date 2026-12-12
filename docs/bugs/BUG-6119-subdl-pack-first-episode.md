## BUG-6119 · SubDL 整季包同时标有首集时漏掉后续集字幕
- **报告**：2026-12-12（拍板 7zlINQNf8N，核验 SubDL 在线字幕契约）
- **真实性**：✅ 真 bug。[官方搜索协议](https://subdl.com/api-doc) 的样例同时提供首集号与整季范围，修复前 `packages/fushi_engine/lib/media/video/subtitle/subdl_client.dart:174-176,664` 按首集号过滤并将整包投影为单集，搜索后续集漏掉整包。
- **[x] ① 已修复** — 识别整季标记与多集范围，整包按范围筛选，按目标集选文件并将全部条目交给合集下载。没有匹配项时不以首集替代，普通单集上传维持原行为。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/subdl_client_test.dart` 按协议构造同时带首集号与区间的响应，验证边界、搜索和从压缩包取第二集、合集文件列表及缺集处理。
- **接入核对**：[服务条款](https://subdl.com/terms/) 允许用户自带个人 API key。沿用现有 App 的用户配置和匿名下载，不内置共享凭据，不执行带真实密钥的请求。字幕服务用于已有视频，沿用与 OpenSubtitles 相同的平台边界。
