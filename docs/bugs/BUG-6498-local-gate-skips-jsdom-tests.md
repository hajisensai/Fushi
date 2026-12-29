## BUG-6498 · 本机合并门的 browser-extension 项不跑 test/js（jsdom），绿了也可能盖过托管的红
- **报告**：2026-12-25（PR #5826：托管 browser-extension 红 8 条，本机门同一提交报 1424 条全过）
- **修复前复核（#5564，`2b7ee37dac36`）** 覆盖缺口仍在。`.github/workflows/main.yml:455–460` 在 `test/js` 安装依赖并运行测试。`local_gate.dart:2712–2783` 只启动镜像、弹窗构建和扩展测试，`kGateObservedRoots['browser-extension']` 只有 `tools/browser-extension/`。本机另用 Node 24.22.3、jsdom 26.1.0 在 `test/js` 跑 `node --test --test-concurrency=2`，177 项通过。这些测试没有被本机门的这一步执行。
- 下方原计划关于调度器换代的判断需要纠正。用 `schedSourceFiles` 核对 67 个 Dart 文件，`schedBehaviourHash` 为 `e9e22cb50449869c7e53`，与第 79 代登记一致。`local_gate.dart` 和 `test_flow/local_gate_reads.dart` 都不在集合中，只改这两个文件不会触发调度器换代。若改到其他文件，需按实际依赖重新核对。
- **真实性**：✅ 门的覆盖缺口，不是产品 bug。
- **根因**：托管 `main.yml/browser-extension` 有四步，`fushi/tool/local_gate.dart` 的 `browser-extension` 项只跑镜像核对、`tools/popup/build-popup.test.mjs` 和 `tools/browser-extension/*.test.js`，漏了「Run JS behavior tests (jsdom)」。`gate` 由本机门或托管任一写成，所以只改 popup.js 而漏改 `test/js` 时，本机门能把它放过去。
- **[ ] ① 未修**：在同一项里先 `npm install` 再 `node --test`（`test/js`），读取记录要把 `test/js` 列进 `kGateObservedRoots`；同时处理未入库的 `node_modules` 对结果复用键的影响，和装依赖失败时报「没跑成」而不是报红。改法会动调度器文件，要换代数。
- **[ ] ② 未加自动化测试**：守卫应从 `main.yml` 的 browser-extension 步骤派生，逐步核对本机门都有对应的跑法（`pre_push_ci_gates.dart` 的 `GateCoverage` 只管推送钩子，不管这里）。
- **备注**：修好之前，改到 `tools/popup/src` 的 PR 以托管 browser-extension 为准。
