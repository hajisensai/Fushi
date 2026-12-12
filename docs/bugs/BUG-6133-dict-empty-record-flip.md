## BUG-6133 · MDX 空记录收起后来回翻转 / 脚本晚填内容无法恢复显示
- **报告**：2026-12-11（词典翻阅第 4 批（#5140）的 itest 和 sandbox harness 中发现：BUG-6046 的 harness 场景 18 在 develop 上时红时绿）
- **真实性**：✅ 真 bug。两处根因都在 `fushi/assets/popup/popup.js` 的 `DICT_SANDBOX_HELPER_JS`，都只在记录被父页面收起（`display: none`）之后出现：
  1. **来回翻转**：被收起的记录，frame 文档不再渲染，`isEmpty()` 里的 `body.innerText` 退化成 `textContent`，把 `<script>` 源码算成文字。于是沙箱回报「不空」→ 记录重新显示 → 重新渲染后又量成空 → 再收起……如此往复，最后停在哪一态取决于时序。实测父页面收到的 `height` 消息里 `empty` 在 true / false 之间交替十几次，最终常停在显示（空白的「1.」又出现）。
  2. **无法恢复显示**：收起后 frame 不渲染，`ResizeObserver` 不再触发。脚本在记录收起之后才填进的内容，再也没有机会被重判，记录一直收着（BUG-6046 承诺的「脚本稍后才填进内容的记录会重新显示」只在收起之前成立）。
- **[x] ① 已修复**（三份 popup.js 镜像同步）：
  - 首版（#5141）按「frame 是否渲染」切两套判据（渲染时 `innerText`，不渲染时只数脚本 / 样式之外的文字），仍会翻转：只有 CSS 藏起来的文字（`<div style="display:none">` 数据块、脚本控制的折叠块）渲染时判空 → 收起 → 不渲染时判不空 → 重新显示……根因是「收起改变了判据的输入环境」，判据本身不能依赖渲染状态。集成审查后改成单一判据：`isEmpty` / `isVertical` 只用 `visibleText`——TreeWalker 遍历文字节点，跳过 script / style / template / noscript 祖先，跳过自身或祖先 computed `display:none`、或自身 computed `visibility` 不是 `visible` 的（visibility 继承、子元素可设回 visible，所以只看自身这一层）；媒体同样按 computed style 判可见，不再用 `getClientRects`。computed style 不需要布局，frame 不渲染时也取得到，收起前后结论一致。唯一依赖布局的「整体占高度」（只有背景色 / 边框的色块）只在渲染时成立，只会把显示着的记录判成不空，不会把收起的翻回来。
  - 跳过的选择器提成父文档常量 `__FUSHI_NON_RENDERED_TEXT_HOSTS`，拼进 `DICT_SANDBOX_HELPER_JS`，父文档静态判据 `__fushiGlossaryNodeEmpty` 也引用它（测试侧统一经 `test/js/dict_sandbox_helper_source.mjs` 取辅助脚本）。
  - 加 `MutationObserver`（childList / subtree / characterData / attributes），只在当前判为空时重判，内容填进来、或 class / style 变化让藏着的内容露出来后记录重新显示。
- **[x] ② 已加自动化测试** — `fushi/test/pages/popup_dict_sandbox_harness.mjs` 场景 18：
  - 占位记录、只含 `display:none` 文字的记录，一旦收起，之后 1.5 s 内一直收着（不翻转）；
  - 记录先收起、1.5 s 后脚本才填进内容，记录要重新显示（另有前置断言，确认填内容之前记录确实已收起）；
  - 300 ms 晚填的记录：用 MutationObserver 记下它的每一次收起 / 显示，断言恰好是「收起一次、再显示一次」。

  验证：
  - 首版修复后 harness 连跑 3 次全绿；未修复的 develop 连跑 2 次全红，之前 4 次里红 2 次。
  - 只含 `display:none` 文字的新用例：退回「按渲染状态二选一」的判据即红（1.5 s 内重新显示 95 次）。
- **PR #5141 头上 CI 的红（场景 18 `[true,true,true,false]`）分型**：不是 empty:false 消息丢失，是 harness 读早了。旧等待条件是「8 s 内等第三条显示 + 固定 600 ms」：沙箱首报晚于 SETTLE 时，第三条此刻还没收起过，循环立刻退出；600 ms 内它按首报收起，而 Chrome 把隐藏的跨源 frame 的计时器对齐到约 1 s（本机实测 300 ms 的填充在 frame 里 600～1800 ms 才跑），重新显示落在读数之后。本机 `Emulation.setCPUThrottlingRate` 6 倍节流、照搬旧等待，5 次红 4 次，形态与 CI 一致；每次都能在日志里看到之后到达的 empty:false。合入时的等待（「第二条已收起且第三条显示着」）有同一个缺口，只是读早时恰好断言为绿。现在改成事件驱动：等到第三条「收起过、现在显示着」再读。
- **备注**：
  - WebKit 未实机复测。
