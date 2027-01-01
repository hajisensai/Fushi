## BUG-7057 · mihon-sidecar-login-session-header-overflow
- **报告**：2027-01-01（应用内反馈 u1cDoZg0ws：Windows，登录 B 站后漫画源全部失败，cookie 超过 8 KB）
- **真实性**：✅ 真 bug（沿代码路径定位，并有本机 HTTP 层测试）。`fushi/lib/src/media/manga/mihon/desktop_mihon_runtime.dart` 每次调用把该站全部登录 cookie（连同域、有效期、浏览器 UA）编成一个请求头 `X-Fushi-Cookies`。sidecar 用的 NanoHTTPD 把「请求行 + 全部请求头」读进一个固定 8 KB 缓冲，登录 B 站后这个头有 13 KB，于是每次调用在进任何处理函数之前就失败，目录、正文、图片全打不开。cookie 多大由站点决定，别的站登录后也会遇到。
- **[x] ① 已修复** — 登录态从请求头搬进 JSON 请求体（`hostSession` 字段，sidecar 的 `HostSession`），桥接调用与图片请求两条路同一个写法；请求体按 Content-Length 读，没有这条上限。旧请求头删掉，两端随包一起发，不留兼容分支。
- **[x] ② 已有自动化测试** — `fushi/test/media/manga/mihon_cookie_jar_test.dart`（40 条 cookie、超过 8 KB 整份进请求体）、`third_party/m_extension_server/overlay/server/src/test/kotlin/mextensionserver/controller/BridgeRequestsTest.kt`（经真的 NanoHTTPD 收到完整登录态）。
- **备注**：没有用真的 B 站账号在 Windows 上复测。sidecar 回传 cookie 的响应头不经 NanoHTTPD 的请求缓冲，不受影响。
