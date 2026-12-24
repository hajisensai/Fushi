## BUG-6440 · Mac / iPhone 上放大正文后，带脚本的词典页排得过宽、竖排开头几列看不见
- **报告**：2026-12-24（修 BUG-6439 时在 Mac WebKit 上用 175% 字号复测发现）
- **真实性**：✅ 真 bug。frame 被父页面的 CSS zoom 放大时，WebKit（macOS 27.2 实测）里根元素的 `clientWidth` / `clientHeight` 与排版宽度、`vh` 都多乘了一遍 zoom，`innerWidth` 没有。沙箱辅助脚本按 `scrollWidth`（不小于 `clientWidth`）报宽度撑 frame，量一次大一次，涨到 20 万 px 上限；竖排从看不见的右沿起笔，每列末尾的字被切掉。
- **[x] ① 已修复** — `fushi/assets/popup/popup.js`：`fitRoot` 把根元素按回看得见的宽度；`contentExtent` 在 client 尺寸不可信时量内容自己的框；`fillHeight` 高出整屏的竖排块也压回，外边距在放开高度之后再读。判据是量出来的，不按引擎名分支。
- **[ ] ② 自动化测试** — 仓库的沙箱测试跑在 Chrome 上，没有这个缺陷，复现不了；只有 Chrome 侧的回归（`popup_dict_sandbox_harness.mjs` 场景 28、35）。修复用 Mac 真 WebKit（WKWebView，zoom 1.1 × 1.75，明鏡「思う」「索引について」「利活用索引」）截图与点字坐标核对过。
- **备注**：
