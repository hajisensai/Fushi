## BUG-6489 · 管理端写请求只靠 SameSite=Strict，挡不住同主机其他端口和同域子域的页面
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5746）
- **真实性**：✅ 真问题，真 Chrome 里复现：登录过 WebUI 后，同一台主机另一个端口上的页面用 `text/plain` 的简单请求加成了扫描根。`admin_server.dart` 只认 cookie，不核对来源，而 SameSite 不分端口和子域；cookie 的值就是 `admin_token`，同主机的其他服务直接收得到。
- **[x] ① 已修复** — `admin_server.dart` `adminCookieRequestAllowed`：靠 cookie 鉴权的 API 请求与登出核对来源，判据沿用 BUG-6160（`Origin` / `Sec-Fetch-Site`，两个都没有就放行），只认同源；WebUI 自己的请求带 `X-Fushi-Admin` 头，明文 HTTP 且反代改写了 `Host` 时靠它认出；Bearer 不受影响。`admin_sessions.dart`：cookie 改为随机会话值，盘上只记 `HMAC(admin_token, 会话值)`，30 天到期、重启保留、登出即作废、换 `admin_token` 全部失效；写盘失败（盘满）不影响登录登出，隔一分钟重试、关机时再试，登出写不成新表就删掉旧表，不让登出的会话在重启后复活。页面脚本的请求收进 `ownFetch` / `ownXhr` 两个函数，头只在那里加。
- **[x] ② 已加自动化测试** — `packages/fushi_server/test/admin_session_test.dart`：来源头的拒绝 / 放行两张表、会话的重启 / 轮换 / 登出 / 到期 / 旧 cookie、打乱顺序的状态机（含盘时满时空），真 Chrome 从另一端口发起的一例，以及真 Chrome 经改写 `Host` 的明文反代走一遍各页和上传 / 词典导入 / 登出、逐个请求核对带没带头的一例。
- **备注**：升级后已登录的浏览器要重新登录一次，旧 cookie 在打开页面时清掉。管理端没有 WebSocket / SSE。完全不发 `Origin` 与 `Sec-Fetch-Site` 的浏览器仍只有 SameSite 一层。
