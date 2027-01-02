## BUG-7104 · 查词弹窗滚动后词典标题的点击区偏移
- **报告**：2027-01-02（GitHub #6278，由 PR #6399 修复；本条补记）
- **真实性**：✅ 真 bug，吸顶层在滚动与非 100% 缩放下向下伸出，盖住词典标题上缘。
  - `tools/popup/src/95-jump-bar.js` `__fushiNavLayoutInline` 先写 `zoom = plan.scale` 再单独改成 `plan.scale / zoom`，滚动时 `__fushiNavRefreshState` 重进 `__fushiRailUpdate` 又写回前者，按钮排变大。
  - `tools/popup/src/90-toc-search.js` 的搜索条先量高、后写计数与范围文案，折行后高度过期。
  - `.expression-scroll` 的负外边距留量在高行高字体下伸出词条头，词条头层级又比词典标题高。
- **[x] ① 已修复** — 缩放换算收进 `box.parentZoom` 一处写；搜索条写完再量并跟尺寸变化；吸顶的词条头纵向裁切（#6399）。条的布局高改按元素自己的实测比例换算，`__fushiPopupContentZoom` 乘上网页在 `html` / `body` 上写的 zoom：扩展弹窗开在自带 zoom 的网页里时，粘顶线原来会差出那一截。
- **[x] ② 已有自动化测试** — `fushi/test/dictionary/popup_sticky_header_hit_test.dart`（真 Chrome，含网页 zoom 1.2 / 0.8 两档）。原来这组场景与词条头测试挤在同一个进程、共用 180 秒上限，现在单独一个入口。
- **备注**：没有在真机上复测。
