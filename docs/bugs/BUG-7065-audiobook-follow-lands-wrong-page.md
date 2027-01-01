## BUG-7065 · 听书时个别句子让页面多翻一页，下一句又翻回来
- **报告**：2026-12-23（反馈 AIm4f112jP，macOS 横排分页听书）
- **真实性**：✅ 真 bug。`fushi/assets/reader_engine/core.js` `getRect` 取 Range 的第一个矩形。句子从行首起排时 WebKit 会先报一个留在上一行末尾的零宽矩形，按它算出来的页不是句子所在的页。
- **[x] ① 已修复** — `getRect` 与页度量改取第一个真有面积的矩形（`firstPaintedRect`），与 `audioCueCharRect` 同一口径；都没有面积时仍返回第一个。
- **[x] ② 已加自动化测试** — `reader_selection_viewport_behavior_test.js`「getRect skips the empty rect」。
- **备注**：根因由录屏与代码推断，没有在 macOS 真机上复测；更新后仍跳页要看那一句的矩形读数。
