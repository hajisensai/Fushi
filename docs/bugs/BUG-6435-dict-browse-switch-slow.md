## BUG-6435 · 翻阅切换词条要等 0.5～1.4 秒
- **报告**：2026-12-24（用户：没做的都优化，测试一下性能问题）
- **真实性**：✅ 真 bug。每切一条都新建沙箱 frame，时间花在：① 词典 styles.css 整份随 srcdoc 重新解析，其中 50～80% 是按字切片的 `@font-face`（漢辞海 892 条、1.33 MB），全部登记一遍（`fushi/assets/popup/popup.js` `claimFonts`）；② 主页面把藏着的静态兜底副本也按词典样式排一遍（`mountDictScriptSandbox`）；③ 字体等占位加载失败才发现要用，再以 base64 传进去逐字节解码（`__dictSandboxServeFont`、`fontWanted`）；④ 判空 / 判竖排每次把全文拼出来（`visibleText`），宽度在字体换好前多报一次、多排一遍。
- **[x] ① 已修复** — 字体声明在父页面拆出来只算一次，每份 srcdoc 只带正文用得上的，脚本写进新字再按字补（`fushiDictSandboxStyles` / `fushiDictSandboxFacesFor` / `__dictSandboxServeFaces`）；上次真用过的声明在解析时就要，字节按二进制传；兜底副本 `display:none`，沙箱失败才排；判空见到第一个字就停，竖排判定按需数字数，宽度等字体换好再报。
- **[x] ② 已加自动化测试** — `fushi/test/pages/popup_dict_sandbox_harness.mjs` 场景 34（只带用得上的声明、按字补、提前要），场景 32 / 33 守着字体不闪、切换不空白。
- **备注**：真词典数据、本机 Chrome 逐条对比（中位毫秒，改前 → 改后）：明鏡「見る」1427 → 1027、「思う」841 → 654；漢辞海「学」641 → 461、「研」535 → 409。ウィズダム短词条约 5～10%。剩下的主要是浏览器解析字体与排版本身。
