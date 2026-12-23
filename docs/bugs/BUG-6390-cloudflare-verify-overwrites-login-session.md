## BUG-6390 · 过一次 Cloudflare 站点验证，已登录的漫画 / 小说源会掉登录
- **报告**：2026-12-23（合并审查 PR #5497 时沿代码路径发现，没有用户报告）
- **真实性**：✅ 真 bug。验证页完成时把 WebView 里的整组 cookie 交给 `MangaCookieJar.replaceForHost`，按注册域整体替换 jar（修复前 `fushi/lib/src/media/manga/cookie/cloudflare_challenge_page.dart` 的 `_export`）。但验证页不是登录快照：jar 里的会话可能被扩展运行时轮转过，也可能是从系统浏览器导入、没写进这个 WebView 的；WebView 里同名的旧会话 / 匿名会话于是盖掉或抹掉已登录的那份。
- **[x] ① 已修复** — `MangaCookieJar.recordBrowserVerification` 成为验证页唯一的回存入口：只有 Cloudflare 自己的 cookie（`cf_*` / `__cf*` / `_cf*`）以浏览器为准，其余只补 jar 没有的；已被拒的旧 `cf_clearance` 一律删掉。`replaceForHost` 随之删除（没有别的调用方）。
- **[x] ② 已加自动化测试** — `mihon_cookie_jar_test.dart`「验证页不是登录快照：已登录的会话不被浏览器里的匿名会话盖掉」、`lnreader_fetch_bridge_test.dart`「验证页换掉的放行 cookie 立刻生效，桥里已有的会话照旧」。
- **备注**：没有在真站上复现，结论来自代码路径与单元测试。
