## BUG-6383 · 漫画源的接口在另一个域名上被 Cloudflare 拦时，验证通过了仍一直要求验证
- **报告**：2026-12-23（来源：PR #5497 修复的独立复审）
- **真实性**：✅ 代码路径确认，未在真 app 里复现。`fushi/lib/src/media/manga/mihon/desktop_mihon_runtime.dart` 的 `_headersFor` 只按源的 baseUrl 域名挑放行 cookie 与直接放行记录；被拦地址属于另一个注册域（如 baseUrl 在 a.com、接口在 api.b.com）时，验证结果存进了 jar 却不会交给 sidecar，重试仍报需要验证。小说桥按请求 URL 取，不受影响。
- **[ ] ① 未修复** — 要记下「哪个源触发了哪个域名的验证」，把那些域名的放行一并交出；不能改成把整个 jar 都发给扩展。
- **[ ] ② 未加自动化测试** —
- **备注**：放行 cookie 原来就有这个限制，不是 PR #5497 引入。
