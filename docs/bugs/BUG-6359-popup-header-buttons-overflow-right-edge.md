## BUG-6359 · popup-header-buttons-overflow-right-edge
- **报告**：2026-12-18（用户：查词弹窗最右的按钮被弹窗右缘裁掉）
- **真实性**：✅ 真 bug。`fushi/assets/popup/popup.css` `.header-buttons`（约 640 行）是单行 flex、`flex-shrink: 0`、不折行：词头一行放不下时整组换到下一行，但组本身仍可能比弹窗宽（窄弹窗、多颗「+名字」方案按钮、「⋯」就地展开），最右的「高级制卡」按钮就伸出弹窗右缘。WebView2 DevTools 实测：M3E 260px、Apple 220px、墨水屏 260px 起最右按钮越界。同一审计还发现墨水屏下方案按钮的文字被裁上下沿：固定 `line-height: 32px` + 定高 32px + 1px 描边，内容区只剩 30px。
- **[x] ① 已修复** — `.header-buttons` 加 `flex-wrap: wrap; justify-content: flex-end; max-width: 100%`，放不下的按钮折到下一行、仍右对齐；Apple 层行间补 12px（44pt 命中区靠负外边距压成 32pt 行高，不留空会叠）。方案按钮回到与其余头部按钮同款的 inline-flex 居中盒，名字放进自己的 `.mine-scheme-label` 块收省略号（`line-height: normal`，裁剪盒不切 g/p/y 下伸部），不再靠固定行高居中。
- **[x] ② 已加自动化测试** — `fushi/test/build/popup_mine_scheme_button_width_guard_test.dart`：按钮组能折行、任何设计层不改回 nowrap / 改宽度上限；方案按钮规则不换盒型、不写固定行高；名字块的省略号与行高。
- **备注**：DevTools 审计（M3E / Apple / 墨水屏 × 360/260/220/180px，含超长名字与多颗方案按钮）修复后零越界、零裁字。
