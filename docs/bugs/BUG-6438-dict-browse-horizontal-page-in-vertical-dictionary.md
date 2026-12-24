## BUG-6438 · 竖排词典里的横排附录 / 索引页挤成右边一窄条，也不好滚
- **报告**：2026-12-24（用户：明鏡的附录、索引「没法看，拖动也难」）
- **真实性**：✅ 真 bug。翻阅的排向按整本词典定（`fushi/assets/popup/popup.js` `__fushiSetArticle` 的 `vertical`），沙箱文档随之在根上写死 `writing-mode:vertical-rl`。物書堂的附录、索引、扫描页自己写着横排或什么都没写：前者缩成内容最小宽贴在右沿、滚轮被翻成横向；后者（アルファベット索引）继承成了竖排。
- **[x] ① 已修复** — 词典声明的排向只作起点（`declaredVertical`），每一页的正文看过自己的排向后上报（沙箱 `settleOrientation`、非沙箱 `__fushiArticleStaticVertical`），正文自己不是竖排的那一页按横排呈现：占满宽度、上下滚、左右滑翻条。排向的 class 挂在正文容器上，切换时留在原位的上一条不受影响。竖排页的横向滚动条常显并加粗。
- **[x] ② 已加自动化测试** — `fushi/test/pages/popup_dict_sandbox_harness.mjs` 场景 35（有脚本 / 没脚本两条路，竖排、横排、未声明、再回竖排，改字号不变排向）。
- **备注**：
