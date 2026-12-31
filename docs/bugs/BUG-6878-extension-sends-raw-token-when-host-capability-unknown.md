## BUG-6878 · 扩展问不出词典媒体该用哪种凭据时，把原 token 交给页面拼进图片地址
- **报告**：2026-12-27（让扩展直连无头 `fushi_server` 时代码审查发现）
- **真实性**：✅ 真 bug。行号按 3a5b24fa2c。`tools/browser-extension/background.js:293` 的 `lookupDictMediaCapability` 把「状态请求失败」和「host 答了话但不支持 `fmk1` 作用域 key」都归成 `null`，`dictMediaQueryToken` 于是回原 token。页面加载那一刻服务端恰好在重启，这一页之后的词典图片地址就都带着原 token：弹窗在 open shadow root 里，网页脚本读得到 `<img src>`，反向代理的访问日志也会记下来。`fushi_server` 的查询串只认共享密钥和作用域 key，扩展 token 的原值进去也取不到图，纯属白白暴露。`bridge-shim.js` / `side-panel.js` / `nested-popup.js` 又只在加载时问一次，之后不再更正。
- **[x] ① 已修复** — 三种结果分开：host 报了 `fmk1` → 派生 key；确实答了话的 Fushi 没报（本机 app、旧 app）→ 原 token；没问到（连不上、出错、回包不是 Fushi 的）→ `{ok: false}`，不带任何凭据。能力位在连接诊断（`diagnoseConnection`）里一并记下，不再另写一条状态查询。页面侧没拿到时不留旧值，每次查词前再问。
- **[x] ② 已加自动化测试** — `tools/browser-extension/dict-media-key.test.js`（真 background：500 / 502 / 401 / 连不上 / 不是 Fushi 都不给凭据且下次再查，旧 app 仍回原 token；真 bridge-shim：没问到不设值、再问、换连接后丢掉旧值）
- **备注**：本机 app 的查询串目前只认原 token（没有 `fmk1`），仍按原样发，是既有限制。
