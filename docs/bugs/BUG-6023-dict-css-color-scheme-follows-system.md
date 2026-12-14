## BUG-6023 · dict-css-color-scheme-follows-system
- **报告**：2026-12-10（PR #5066 审查发现；同源于应用内反馈 _lJW9ZGMQb / GitHub #4914）
- **真实性**：✅ 真 bug（与 BUG-6003 同一类：词典样式的 `prefers-color-scheme` 按系统求值、不按 app 明暗）。BUG-6003 只把沙箱文档（`__dictSandboxDocument`，`fushi/assets/popup/popup.js`）收口了，同类的其余面还没接：
  1. 主文档静态词条：`fushi/assets/popup/popup.js` 里 `ensureDictionaryStyle(dictName, …constructDictCss(stripDictCssRemoteRefs(dictStyle), dictName))`（约 8313 行）原样保留 `@media (prefers-color-scheme: …)`；弹窗 WebView 没有对齐 app 配色（`fushi/lib` 无 WebView2 `PreferredColorScheme` / Android 夜间模式 / iOS `overrideUserInterfaceStyle` 调用），浏览器扩展的 shadow 弹窗跟浏览器 / 系统走。结果：同一本词典带脚本的词条（沙箱，已跟 app）与不带脚本的词条（主文档，跟系统）明暗口径不同；带脚本词条在「静态副本 → 沙箱」换入时仍会变脸（系统浅色 + app 深色：静态是浅色调色板 + M3E 压暗，沙箱是词典自己的深色调色板；反向组合同理）。
  2. 自定义词典 CSS：`applyCustomCSS`（popup.js 约 9350 / 9362 行，`constructDictCss(d.raw, d.dictName)`）同上。
  3. `fushi/assets/popup/definition.js` `renderDefinition`（约 531 行）手上有 `isDark`，但词典 CSS 的 `prefers-color-scheme` 也未改写。
  4. 主文档里 `html[data-theme="dark"] .x` 这类词典规则被 `constructDictCss` 加成 `[data-dictionary="…"] html[…] .x`，永不命中；沙箱里（BUG-6003 后有 `<html data-theme>`）会命中——两边又不一致。
  5. 热切换：`__dictSandboxDocument` 只在生成时取一次宿主明暗（`__dictSandboxHostTheme`），宿主热更新只改 `data-theme`、不重建词条时（`__fushiObserveM3eToneHosts` 的场景），已挂上的沙箱保持旧明暗，`matchMedia` 垫片也不会发 change；修前它至少跟系统实时变。
  6. 改写面不全：只改写词典 CSS 与内联 `<style>` 的内容，`<style media="(prefers-color-scheme: …)">`、`<picture><source media=…>`、脚本运行时拼出来再插入的 CSS 都不经过改写。
- **[x] ① 已修复** — 拍板 _GLgTI6hhM 选择方案 B。dict-media.js 用同一个 rewriteDictScheme 处理宿主配色，作用域缓存区分明暗。主文档、用户样式、definition.js 与浏览器扩展按宿主重新求值，导出给 Anki 的原始条件不变。明暗变化时原地更新样式，通过原有 frame 和扩展私有端口通知沙箱。沙箱保留脚本状态，动态样式、media 属性和 matchMedia 监听器随之更新。
- **[x] ② 已加自动化测试** — popup_dict_sandbox_harness.mjs 场景 16 验证深浅双向热切换、静态样式、用户 CSS、媒体属性、脚本动态插入样式、matchMedia change 与沙箱实际像素。popup_dict_sandbox_test.dart 守卫非导出入口，扩展 dict-script-sandbox.test.js 验证未加载完时的切换和私有端口消息边界。Chrome 18 个场景通过。
- **备注**：BUG-6003（PR #5066）本身无回归：每个沙箱词条的最终明暗都更对了；本条是同类剩余面。
