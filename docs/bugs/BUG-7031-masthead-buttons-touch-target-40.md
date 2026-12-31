## BUG-7031 · 手机页头的图标按钮只有 40 宽可点
- **报告**：2026-12-31（develop 全量测试：`music_library_page_test` 稳定红）
- **真实性**：✅ 真 bug。`FushiMastheadActionGroup`（`fushi/lib/src/utils/components/fushi_page_masthead.dart`）给每颗按钮留了 48 的格子，但按钮在格子里居中、按自己的 40 排，四周那圈点不到。所有页面的 M3E 页头都一样，音乐页的搜索钮是被测试量到的那一颗。
- **[x] ① 已修复** — 动作组下发 `FushiTouchTargetCells`，里面的 `FushiIconButton` 在触控平台上把可点范围撑到 48；外观与桌面不变。
- **[x] ② 已加自动化测试** — `fushi/test/pages/music_library_page_test.dart`「手机窄屏、长标题语言：搜索 / 导入 / ⋯ 三颗都完整露出，不压标题」（修前红：40 < 44）。
- **备注**：
