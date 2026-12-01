## BUG-5656 · ext-action-popup-i18n-race
- **报告**：2026-12-01（agent 录英语宣传视频时发现：扩展工具栏面板一直显示「正在检测 Fushi…」，队列标题是英文「Cards to generate」，配置下拉是「Follow Fushi (Default)」）
- **真实性**：✅ 真 bug。面板语言包异步加载（`tools/browser-extension/i18n.js` 的 `loadLocale` fetch `locales/<tag>.json`），`vendor/action-popup.js` 的动态文案（连接行、队列标题、配置下拉、字号「跟随」、更新提示、覆盖层开关）在语言包到达前按内置英文画完、之后没人重画；连接行标题带 `data-i18n`，探测先回来时 `applyToDocument` 把它重写回 `ap_connection_checking`，面板停在「检测中」。
- **[x] ① 已修复** — `vendor/action-popup.js`：连接探测结果存成状态（`renderConnection`），配置状态 / 更新提示同理；文末订阅 `fushiI18n.onChange`，语言一变按当前状态重画全部脚本画的部分。连接行三处文案（标题 / 说明 / title）从 HTML 上摘掉 `data-i18n`、只由脚本写：脚本在 body 末尾执行时文档还在 loading，`applyToDocument` 要到 DOMContentLoaded 才跑并订阅，比面板脚本晚，挂着 `data-i18n` 就总会最后把标题改回「正在检测」（真 Chrome 实测：tone=good、标题仍是检测中）。
- **[x] ② 已加自动化测试** — `tools/browser-extension/action-popup-i18n-rerender.test.js`：装真 `i18n.js` + `action-popup.js`，按真实加载顺序（文档 loading、DOMContentLoaded 在脚本之后）、「探测先回、语言包后到」走，并点一次连接行重检，断言连接行是探测结果、队列标题与配置下拉是中文；修复前两条均红。
- **备注**：
