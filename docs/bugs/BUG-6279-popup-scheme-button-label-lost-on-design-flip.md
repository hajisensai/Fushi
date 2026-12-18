## BUG-6279 · popup-scheme-button-label-lost-on-design-flip
- **报告**：2026-12-18（审计 BUG-6278 时发现：切换设计系统后「+Audio video」只剩「+」）
- **真实性**：✅ 真 bug。`fushi/assets/popup/popup.js` `window.__fushiRefreshIcons`（约 1200 行）在 Material ↔ Apple 翻转时按 `[data-mine-glyph]` 找到所有制卡按钮并调 `__fushiPaintMineGlyph` 重画；制卡方案按钮也带 `data-mine-glyph`，却另有一个只由 setMineState 调的画法函数，于是翻转后被画成一键「+」：名字丢了，Apple 下还变成 SF plus 图标。
- **[x] ① 已修复** — 方案名随按钮走（`data-mine-scheme-label`），`__fushiPaintMineGlyph` 是「+」与方案按钮唯一的画法入口，见到方案名就画「+名字」；setMineState、首次渲染、翻转重画都经它。
- **[x] ② 已加自动化测试** — `tools/browser-extension/popup-apple-icons-flip.test.js`「设计系统翻转：方案按钮保留「+名字」与 ✓ 状态」（旧代码红、新代码绿）；`fushi/test/utils/misc/popup_asset_behavior_test.js` 的假 DOM 的 textContent 改成真 DOM 语义（读含子节点、写清子节点）。
- **备注**：DevTools 实测：注入修复后反复切 M3E / Apple / 墨水屏，三颗方案按钮始终是「+Audio video」。
