## BUG-6133 · MDX 空记录收起后来回翻转 / 脚本晚填内容无法恢复显示
- **报告**：2026-12-11（词典翻阅第 4 批（#5140）的 itest 和 sandbox harness 中发现：BUG-6046 的 harness 场景 18 在 develop 上时红时绿）
- **真实性**：✅ 真 bug。两处根因都在 `fushi/assets/popup/popup.js` 的 `DICT_SANDBOX_HELPER_JS`，都只在记录被父页面收起（`display: none`）之后出现：
  1. **来回翻转**：被收起的记录，frame 文档不再渲染，`isEmpty()` 里的 `body.innerText` 退化成 `textContent`，把 `<script>` 源码算成文字。于是沙箱回报「不空」→ 记录重新显示 → 重新渲染后又量成空 → 再收起……如此往复，最后停在哪一态取决于时序。实测父页面收到的 `height` 消息里 `empty` 在 true / false 之间交替十几次，最终常停在显示（空白的「1.」又出现）。
  2. **无法恢复显示**：收起后 frame 不渲染，`ResizeObserver` 不再触发。脚本在记录收起之后才填进的内容，再也没有机会被重判，记录一直收着（BUG-6046 承诺的「脚本稍后才填进内容的记录会重新显示」只在收起之前成立）。
- **[x] ① 已修复**（三份 popup.js 镜像同步）：
  - 文档不渲染时（`documentElement.getClientRects()` 为空），只数脚本 / 样式 / template / noscript 之外的文字节点；渲染时照旧用 `innerText`。
  - 加 `MutationObserver`（childList / subtree / characterData），只在当前判为空时重判，内容填进来后记录重新显示。
- **[x] ② 已加自动化测试** — `fushi/test/pages/popup_dict_sandbox_harness.mjs` 场景 18 增加两项断言：
  - 占位记录一旦收起，之后 1.5 s 内一直收着（不翻转）；
  - 记录先收起、1.5 s 后脚本才填进内容，记录要重新显示（另有前置断言，确认填内容之前记录确实已收起）。

  验证：
  - 修复后 harness 连跑 3 次全绿。
  - 未修复的 develop 连跑 2 次全红，之前 4 次里红 2 次。
  - 只撤掉第 1 处：2 次全红。
  - 只撤掉第 2 处：2 次全红（晚填内容的那条一直收着）。
- **备注**：
  - 与 #5130（`pr/sandbox-iframe-media`，harness 场景 19）会在 harness / popup.js 上冲突，以本修复为准。
  - WebKit 未实机复测。
