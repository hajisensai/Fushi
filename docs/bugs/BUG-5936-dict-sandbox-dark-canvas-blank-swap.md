## BUG-5936 · 深色主题下带脚本的词典词条换入沙箱后白底、换入时整块空白
- **报告**：2026-12-05（用户：Windows 版，深色模式「深色」、统一词典样式关，查 OALDPEX En-Cn 精装版
  V2026.11.24：「先短暂出现深色模式，然后辞典内容消失（内容为空），再然后显示浅色界面；有时只是短暂
  内容为空后直接出现浅色界面」）
- **真实性**：✅ 真 bug，两个独立成因，都落在带脚本的 HTML 释义换入沙箱那一步（BUG-3762）。用安装版同款
  `popup.js`（WebView2 Runtime 158）+ 词典真实的 `styles.css` / 脚本 + 词条「a」在真 Chromium 里复现并逐像素验证：
  - **白底**：`color-scheme` 是继承属性。popup.css 的 `html[data-theme="dark"] { color-scheme: dark; }`
    （`fushi/assets/popup/popup.css:2268`）被沙箱 iframe 元素继承，而 `__dictSandboxDocument`
    （`fushi/assets/popup/popup.js:4895`）拼出的沙箱文档根没有声明（`normal`）。两者不一致时 Chromium 给
    子 frame 画一层**不透明**画布（白色）：OALDPEX 按 `prefers-color-scheme` 配的深色调色板在沙箱里是对的，
    却衬在白底上，看起来就是「浅色界面」。frame 的内联样式（`popup.js:5017`，浏览器扩展路径 `:4955`）只写了
    `background: transparent`，没管 `color-scheme`。浅色主题下两边都是浅色，所以不出现。
  - **换入空白**：`mountDictScriptSandbox` 在桥锁定、取回外联脚本后 `wrapper.replaceChildren(frame)`
    （`popup.js:5031`，扩展路径 `:4994`）——静态内容当场被换掉，而 frame 以 `height: 0` 挂入，要等沙箱文档
    加载、词典脚本跑完、辅助脚本报出第一个高度才撑开。OALDPEX 的词条带 6 个外联 `<script src>`，
    `__dictSandboxInlineScripts` 逐个 `await` 取回，这段空白肉眼可见。
    换入前的静态副本走的是词典 CSS 的 `@media (prefers-color-scheme: dark)`（主文档里词典 CSS 被
    `[data-dictionary]` 前缀作用域化，`html[data-theme="dark"] .oaldpex` 一类规则在主文档不命中），
    「先深色 → 空白 → 白底」正好对上用户看到的三段。
- **[x] ① 已修复** — `fushi/assets/popup/popup.js`（两处 vendor 镜像字节同步）：
  - `DICT_SANDBOX_FRAME_STYLE`（约 4927 行）：沙箱 frame 的内联样式收成一份常量，加 `color-scheme: normal`
    ——沙箱文档自己透明、不带主题，嵌入它的元素不替它声明配色方案，与文档根始终一致。实测（Edge 158，
    系统深 / 浅色各一遍）：frame 元素为 `normal` 时，深色、浅色、宿主热切换之后画布都透明。**没有**选
    「沙箱文档根显式写宿主的 `color-scheme`」：那样宿主热切换主题后两边重新错配，又得多一层父子同步。
  - `__dictSandboxKeepStatic` / `__dictSandboxReveal`（约 4803 行）：frame 以 0 高挂进词典块时静态副本先
    留着，`__dictSandboxHandleMessage` 收到第一个 `height` 时先撑高再撤静态副本（同一回调，中间不经过
    绘制）。沙箱报不出高度时静态副本就是兜底，与「桥没锁定 → 只留静态内容」同一口径。
  - `docs/specs/2026-10-23-dictionary-script-sandbox.md`「页面侧」补这两条，「已知未做」补沙箱文档不继承宿主主题。
- **[x] ② 已加自动化测试** —
  - `fushi/test/pages/popup_dict_sandbox_harness.mjs`（真 Chrome）场景 14：深色主题下截沙箱 frame 内没有
    内容的一角，逐通道等于 frame 外的页面底色（改动前是 `rgb(255,255,255)`）；宿主切到浅色后再截，仍透明。
    场景 15：沙箱报不出高度时静态副本还在、frame 保持 0 高；正常沙箱在 frame 挂入那一刻（MutationObserver
    回调里量）静态副本与 frame 并存，报出第一个高度后只剩 frame。`popup_dict_sandbox_test.dart`
    场景计数 13 → 15。
  - `tools/browser-extension/dict-script-sandbox.test.js`：两条挂载路径（扩展两层 frame / app 内 srcdoc）
    都断言 frame 内联样式带 `color-scheme: normal`、静态副本留到第一个高度。
- **备注**：
  - 两处改动都验过「改动前红、改动后绿」：场景 14 在未改的 `popup.js` 上报 `actual [255,255,255]`，
    场景 15 报静态副本被清掉；node 单测在未改的 `popup.js` 上红 2 条。
  - 真词典端到端对照（Edge 158，系统深色 + 宿主深色；生产 `popup.js` / `popup.css` / `dict-media.js` +
    词典真实 `styles.css`、6 个外联脚本、词条「a」）：改动前换入瞬间词条块容器从 1794 px 塌到 114 px
    （空白），稳定后沙箱衬在一层不透明白底上；改动后换入瞬间静态副本仍在（1794 px），稳定后画布透明，
    深色调色板直接落在弹窗卡面上，沙箱内计算色两版逐项相同。
  - 不在本次范围（已写进设计文档）：沙箱文档拿不到宿主的 `data-theme` / 内联 CSS 变量，
    `html[data-theme="dark"] …` 一类词典规则在沙箱里照旧不命中，深色只认 `prefers-color-scheme`——系统浅色
    而宿主深色时，沙箱里的词条是词典的浅色配色；沙箱文档根是 `color-scheme: normal`，表单控件等 UA 默认色
    按浅色（与改动前一致）。
  - 提交者本机（Windows）没做仓库引导（`ci/apply-patches.sh` 会给本机 Flutter SDK 打补丁），没跑 Dart 守卫。
    harness 用 Edge 158（`CHROME_PATH`）直接 `node` 跑（15 场景过），`node --test *.test.js` 1299 过 0 红，
    `sync-mirrors.mjs --check` 一致；Dart 字节守卫与 `popup_dict_sandbox_test.dart` 交 PR CI。
  - 未做设备肉眼复测原始失败路径（WebView2 上跑真词典）：提交者本机没构建 app。
