## BUG-6003 · popup-sandbox-host-theme
- **报告**：2026-12-09（应用内反馈 _lJW9ZGMQb / GitHub #4914）
- **真实性**：✅ 真 bug。带脚本的词条进 BUG-3762 的不透明源沙箱 iframe，`__dictSandboxDocument`（`fushi/assets/popup/popup.js`）生成的文档不带宿主明暗，`prefers-color-scheme` 与脚本里的 `matchMedia` 都跟系统走（系统浅色 + app 深色时词典按浅色画）。
- **[x] ① 已修复** — `__dictSandboxDocument` 把宿主明暗写进沙箱：`<html data-theme>`、词典 CSS / 内联 `<style>` 里的 `(prefers-color-scheme: …)` 改写成恒真 / 恒假、辅助脚本前插 `matchMedia` 垫片。app 内 srcdoc 沙箱与浏览器扩展两层 frame 共用此函数，一处收口；三份 popup.js 镜像同步。
- **[x] ② 已加自动化测试** — `fushi/test/pages/popup_dict_sandbox_harness.mjs` 场景 16（真 Chrome 像素级：CSS 媒体查询、matchMedia、`html[data-theme]` 三路，宿主 dark / light 各一遍）。
- **备注**：未修（反馈提到的 M3E 浅底压暗 `__fushiToneDictColors` 不进沙箱）：词典自带深色样式现在生效，不再依赖压暗；没有深色样式的纯浅色词典在沙箱里仍是浅底，与主文档静态内容的压暗口径不同，需另行设计（把「深色 + M3E」传进沙箱辅助脚本）。
