## BUG-6498 · 本机合并门的 browser-extension 项不跑 test/js（jsdom），绿了也可能盖过托管的红
- **报告**：2026-12-25（PR #5826：托管 browser-extension 红 8 条，本机门同一提交报 1424 条全过）
- **真实性**：✅ 门的覆盖缺口，不是产品 bug。
- **根因**：托管 `main.yml/browser-extension` 有四步，`fushi/tool/local_gate.dart` 的 `browser-extension` 项只跑镜像核对、`tools/popup/build-popup.test.mjs` 和 `tools/browser-extension/*.test.js`，漏了「Run JS behavior tests (jsdom)」。`gate` 由本机门或托管任一写成，所以只改 popup.js 而漏改 `test/js` 时，本机门能把它放过去。
- **[x] ① 已修**。原入口见 `8cb267190a:fushi/tool/local_gate.dart:2712–2791`。现在 `runBrowserExtensionGate` 在 `test/js` 先执行 `npm install` 再执行 `node --test`。安装失败时报告 `error`、退出 70，保留其他项目记录。测试失败或零执行均不通过。
- **[x] ② 已加自动化测试**。`fushi/test/tools/local_gate_browser_extension_guard_test.dart` 从 `main.yml` 逐步核对实际命令和目录，覆盖缓存命中后仍检出失败、安装失败、零执行与仅剩 JS 时跳过 Flutter 初始化。`fushi/test/tools/local_gate_reads_test.dart` 覆盖 `test/js` 的清单、测试和样本变动。
- **复用范围**。`kGateObservedRoots` 纳入 `test/js/`。仓库忽略 npm 锁文件，传递依赖可能变化，故只复用镜像、扩展和弹窗检查。每次都重新安装并跑 jsdom，`node_modules` 不参与前三步的读取记录，未跟踪文件的检查保持严格。
