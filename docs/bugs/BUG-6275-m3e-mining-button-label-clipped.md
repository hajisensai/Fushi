## BUG-6275 · m3e-mining-button-label-clipped
- **报告**：2026-12-18（测 BUG-6273 时在 Windows 实机看到：M3E 查词弹窗里名为「Audio video」的制卡按钮显示成「udio vid」）
- **真实性**：✅ 真 bug。M3E 设计系统下查词弹窗里额外的制卡按钮（「+名字」）名字两头被裁：名字「Audio video」只剩「udio vid」。根因 `fushi/assets/popup/popup.css` 的 `html.fushi-m3e .header-buttons > .inline-action-button`（定宽 `--fushi-m3e-action-size` 的圆形图标按钮、padding 0）同样套在方案按钮上；Apple 层有一条给方案按钮放开 `width: auto` 的规则，M3E 层没有，文字塞进圆里居中后两头溢出被裁。同类：M3E 层也没有方案按钮的已制卡 / 最新可改态颜色，被 secondaryContainer 盖掉，只剩字形区分。
- **[x] ① 已修复** — M3E 层加方案按钮的药丸规则（`width: auto`、左右 12px、圆角取高度一半的真实像素，排在按压规则之前，按下形变照旧由 `:active` 接管）；基础层 `.inline-action-button.mine-scheme-button` 给所有设计层封顶 10em、超长用省略号（完整名字在提示与 aria-label）；M3E 的 `.duplicate` / `.latest` 与「+」共用规则。扩展的 popup.css / content.css 镜像同步重生成。
- **[x] ② 已加自动化测试** — `fushi/test/build/popup_mine_scheme_button_width_guard_test.dart`：按类守卫「凡给头部按钮定宽的设计层都要给方案按钮放开宽度」、基础层省略号、M3E 药丸圆角按下不钳成 0（同 BUG-3308 的数值核对）、M3E 状态色。修复前 4 条全红，修复后全绿。
- **备注**：
