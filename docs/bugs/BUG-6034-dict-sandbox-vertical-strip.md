## BUG-6034 · 竖排 MDX 释义在查词卡片里挤成一条横向滚动带（沙箱 frame 按内容高度自锁）
- **报告**：2026-12-10（用户：验证物書堂转换版 MDX 渲染，大辞林等默认竖排的词典在查词结果里只剩一条）
- **真实性**：✅ 真 bug，根因 `fushi/assets/popup/popup.js` 的 `DICT_SANDBOX_HELPER_JS.reportHeight` + `__dictSandboxHandleMessage`：沙箱 frame 高度 = 内容 scrollHeight。`writing-mode: vertical-rl` 的正文块方向是水平的，每列长度就是视口高度——frame 初始很矮 → 列很短、内容往左溢出 → 量到的高度仍然很矮，自锁成约一行高（实测 16px）的横向滚动带。这是 MDX 规范内的合法内容（CSS 竖排），属 Fushi 渲染问题。
- **[x] ① 已修复** — 沙箱辅助脚本判定正文主体竖排（竖排元素承载过半文字）时在 height 消息里带 `vertical: true`；父页面对竖排 frame 不跟内容高度，给固定阅读高度（视口 60%，夹在 240–640px），标 `data-vertical`；frame 内纵向滚轮翻成横向（翻到头不拦）。横排释义行为不变。三份 popup.js 镜像同步。
- **[x] ② 已加自动化测试** — `fushi/test/pages/popup_dict_sandbox_harness.mjs` 场景 17（真 Chrome）：撤掉修复即红（height 16px、未报竖排），修复后 17/17 绿。
- **备注**：WebKit（Mac WKWebView / iOS）尚未实机复测；翻阅模式的整屏竖排阅读另见 `docs/specs/2026-12-10-mdx-browse-mode.md` §6.3。
