## BUG-6001 · 悬浮球剪贴板查词只查到首词（整段文字走了下标 0 的分词路径）
- **报告**：2026-12-09（应用内反馈 fHVNnONskc：PC 应用内外、手机应用内只查到剪贴板第一个词，手机应用外才显示完整内容）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/floating_ball/app_floating_ball_host.dart`：`_clipboardLookup` / 外部查词 / 手输查词都调 `FloatingLyricLookupNotifier.requestLookup(text, 0)`，`FloatingLyricLookupHost._lookup` 按下标 0 `lookupWordAtIndex` 分词，只剩首词且无源文本条；桌面应用外 `'clipboard'` 走全局覆盖窗 `lookupText`，覆盖窗同样无源文本条（整句只进制卡兜底）。
- **[x] ① 已修复** — 整段文字（剪贴板 / 深链 / 手输）统一走 `_lookupWholeText` → `AppModel.queueExternalLookup`（主窗查词页，源文本条显示全文、可点字重查，与 Android 应用外同一形态）；桌面应用外覆盖窗不可用时退回主窗，同样走整句路径。桌面应用外（覆盖窗可用）保持原行为：覆盖窗查词、不抢前台、带跨应用句子音频（拍板 design-cross-app-audio-desktop）。
- **[x] ② 已加自动化测试** — `fushi/test/floating_ball/floating_ball_whole_text_lookup_guard_test.dart`（源码守卫：宿主不得再有下标 0 的 `requestLookup`）
- **备注**：桌面应用外覆盖窗仍只查到首词（覆盖窗没有源文本条，要显示全文需原生 / popup.js 改动）。覆盖窗是否也走整句路径已上拍板台 `design-clipboard-overlay-whole`，拍板前不改。需 PC / 手机真机复测。
