## BUG-6219 · webui-bare-switch-unclickable
- **报告**：2026-12-15（用户：fushi_server WebUI 复习页「提供」列的开关点不动，只显示一个点和一个灰圆）
- **真实性**：✅ 真 bug。`tools/browser-extension/material.css:129` 的 `:root .switch` 只给 `width` / `height` 不给 `display`，`span.switch` 只有放在 flex 的 `label.switch-row` 里才有尺寸；`packages/fushi_server/lib/src/admin/web_ui.dart:1240` 把开关直接放进表格单元格，span 保持行内元素、塌成 0×0（槽的描边成了一个点，拇指 `::after` 成了一个灰圆），而 `:root .switch input` 只有 1px，外面又没有 label，整个开关没有命中区。headless Edge 用真 CSS 复现：开关 0×0，点中心落到 `TD`。同类：任何不包 `label.switch-row` 的 `.switch`（WebUI 设置页 bool 行、扩展 options 页）都靠父级布局碰巧撑开。
- **[x] ① 已修复** — `.switch` 自给自足：`display: inline-block` + `vertical-align: middle`，透明 input `inset: 0` 铺满整个开关当命中区（`cursor: pointer`，禁用时 `default`），放在哪都能显示、能点；同步扩展镜像与 `web_kit.g.dart`。顺带给复习页每行的「提供」开关 / 「默认」单选补上带配置文件名的 `aria-label`（原来没有可访问名）。修后 headless Edge：52×32，点中心命中 input。
- **[x] ② 已加自动化测试** — `packages/fushi_server/test/web_kit_switch_test.dart`：锁住开关是定尺寸行内块、input 铺满开关而不是 1px。
- **备注**：
