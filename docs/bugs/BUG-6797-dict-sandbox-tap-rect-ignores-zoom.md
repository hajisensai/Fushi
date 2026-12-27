## BUG-6797 · 放大正文后点词，查词弹窗不贴着被点的字
- **报告**：2026-12-24（用户：竖排的点击查词弹出还是横屏弹出）
- **真实性**：✅ 真 bug。沙箱 frame 报的是它自己的 px，`fushi/assets/popup/popup.js` `__dictSandboxHandleMessage` 只加了 frame 的左上角，没乘界面缩放 × 阅读字号。竖排长词条的 frame 有几千 px 宽，175% 时真实横坐标 564 的字报成 -4900，弹窗贴着屏幕左沿弹，看不出是按竖排落位的。普通查词弹窗里带脚本的词典在界面缩放不是 100% 时同样偏。
- **[x] ① 已修复** — 报给宿主的框乘回 frame 的放大倍数；点链接也带上排向（`__fushiLinkRect`、沙箱 `rectOf`），宿主三条消息共用 `_takeWireRect`。同时：竖排整条阅读的 frame 自己不再横向滚（多出一条滚动条）；竖排词典里的横排附录可以左右滑翻条。
- **[x] ② 已加自动化测试** — `tools/browser-extension/dict-script-sandbox.test.js`（放大过的 frame）、`fushi/test/pages/popup_dict_sandbox_harness.mjs` 场景 28（frame 自己不横向滚）。
- **备注**：
