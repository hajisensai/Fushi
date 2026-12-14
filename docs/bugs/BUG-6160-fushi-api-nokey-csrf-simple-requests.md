## BUG-6160 · fushi-api-nokey-csrf-simple-requests
- **报告**：2026-12-14（PR #5179 审查：BUG-6163 备注自承的既有 CSRF 面，之前没有登记）
- **真实性**：✅ 真问题（待实测复现，沿代码路径成立）。根因 `fushi/lib/src/sync/fushi_api_server.dart` `_authMiddleware`：`final String? key = _apiKey; if (key == null || key.isEmpty) return inner(request);`——没设 API key 时鉴权整个放行，而监听在回环地址、本机恒放行（网络判定）。外部网站里的页面可对 `http://127.0.0.1:19633` 盲发 `Content-Type: text/plain` 的 `POST`（浏览器视为「简单请求」，不发预检），请求体照常进入 handler，读不到响应但有副作用（如制卡、改状态）。BUG-6163 的 CORS 层只管「能不能读响应」，不管「请求会不会被执行」。
- **[ ] ① 未修复** — 根本方案（待拍板，见下）：有副作用的端点（POST / 写操作）在没设密钥时也要求请求自证来源——只接受 `Content-Type: application/json`（触发预检，由 CORS 层按 Origin 判据挡掉外部站点）或带 `Origin` 为本机页面 / 扩展 origin 的请求，拒绝带外部 `Origin`（或 `Sec-Fetch-Site: cross-site`）的非预检请求；同时不能误伤扩展（content script 的字体加载等无 `Origin` / 走 host_permissions 的请求）与 yomitan-api 兼容客户端（无 Origin 的本机进程）。波及所有写端点的行为契约，属公共契约变更，已按规则列入拍板台，拍板前不先交补丁版。
- **[ ] ② 未加自动化测试** — 修复时在 `fushi/test/sync/fushi_api_server_cors_test.dart` 补：无密钥 + 外部 `Origin` + `text/plain` POST 不得进入 handler；本机页面 / 扩展 origin / 无 Origin 的本机进程照常。
- **备注**：与 BUG-6163 同属「Fushi API 的浏览器来源判定」一类，修复时应复用 `fushiApiCorsOriginAllowed` 这一份判据（`fushi/lib/src/sync/fushi_api_cors.dart`），不另写第二套。
