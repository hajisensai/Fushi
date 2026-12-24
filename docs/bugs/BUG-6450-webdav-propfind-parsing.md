## BUG-6450 · WebDAV 把 rclone 的子目录当成文件，名字带 & 的目录请求到错误地址
- **报告**：2026-12-24（[GitHub #5723](https://github.com/hajisensai/Fushi/issues/5723)，读代码发现）
- **真实性**：✅ 真 bug。`fushi/lib/src/sync/webdav_ops.dart:483`（行号按修复前）的 `parsePropfindResponse` 用正则认标签：`:492` 的 `collection` 不许带属性，rclone 的 `<D:collection xmlns:D="DAV:"/>` 不匹配，子目录全当成文件，来源扫描不递归、云端书目录列不出来；`href` / `displayname` / `getetag` 同样不许带属性；所有文本都没解码 XML 实体，Apache 的 `/Show%20A%20&amp;%20B/` 会被原样请求。
- **[x] ① 已修复** — 改用已有依赖 `package:xml` 解析，元素按 local name 匹配，属性、前缀、实体、CDATA 都由解析器处理；「是目录」只看 `resourcetype` 里的 `collection`。回包不是合法 XML（如被截断）时抛 `SyncBackendError`，不再当成只有前几条的目录。
- **[x] ② 已加自动化测试** — `fushi/test/sync/webdav_propfind_server_shapes_test.dart`：rclone、Apache 真实回包与 Nextcloud 形状，外加真 HTTP 递归扫描。修复前 6 项全部失败。
- **备注**：另在本机对真的 rclone v1.75.0 与 Apache 2.4.67 跑过递归扫描和读文件，子目录（含名字带 `&` 的）都能进。Nextcloud 没有真机验证。解码后 Nextcloud 的 etag 从 `&quot;…&quot;` 变成 `"…"`，以它作键的缓存升级后会失效一次，之后正常。
