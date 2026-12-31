## BUG-6876 · 浏览器扩展只会说 http，连不上放在 https 后面的 fushi_server
- **报告**：2026-12-27（让扩展直连无头 `fushi_server` 时走查代码发现）
- **真实性**：✅ 真 bug。行号按 3a5b24fa2c：`tools/browser-extension/background.js:128` 的 `resolveConnection` 恒拼 `http://主机:端口`，没有 https 这条路；Host 栏填 `https://fushi.example.com` 会拼成 `http://https://fushi.example.com:19633`，每个请求都失败，设置页既不拒绝也不说明，状态卡只说「Fushi 未启动」。同一处的端口另有两份推算（`background.js` 连接诊断读 `URL.port`、`options.js` 的 `effectivePort`），在 80 / 443 时会显示成 19633。
- **[x] ① 已修复** — 地址只在 `tools/browser-extension/connection-address.js` 一处解析（裸主机 / `主机:端口` / IPv6 / `http(s)://` 完整地址），后台请求、词典图片与字体地址、连接诊断、设置页都从它取 base 和端口。没写端口的完整地址按协议取 80 / 443，裸主机仍用自动配置的端口，已保存的设置行为不变。带用户名密码、路径、其它协议的地址，以及 Host 与端口栏定的端口不同的（完整地址没写端口就是 80 / 443，以前存过的端口还留在端口栏里会被接上去），设置页不保存并说明原因；已经存着的坏地址不发请求，状态卡说明错在哪。
- **[x] ② 已加自动化测试** — `tools/browser-extension/connection-address.test.js`（解析规则）、`connection-server-host.test.js`（真 background：https 地址下的请求、端口、词典媒体与字体地址，坏地址不发请求）、`options-restore-auto-config.test.js`（保存前检查）
- **备注**：service worker 的请求只认浏览器信任的证书，用户在标签页里点过「继续前往」对它无效，所以自签证书的服务端仍连不上，提示里写明了这一点；要用反向代理、Tailscale 之类带受信任证书的地址。https 页面里直接加载 http 局域网地址的词典图片受浏览器混合内容规则限制，是原有限制，未处理。
