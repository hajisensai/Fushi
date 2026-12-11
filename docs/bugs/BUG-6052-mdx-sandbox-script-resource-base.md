## BUG-6052 · MDX 沙箱里的词典脚本没有资源基址：物書堂转换版查词占位壳跑不起来，卡片全空
- **报告**：2026-12-12（用户：moopoint 物書堂 MDX 查词出空卡——ジーニアス英和 第6版 `run` / `running` / `up` / `colour` / `by the way`，大辞林 `あし` / `菖蒲` / `蜻蛉` / `Ag` / `する`）
- **真实性**：✅ 真 bug，不是数据问题。
  - **词典数据**：这些键下只有一条占位壳 `<div data-mk-search-query="run"><script src="monokakido-search.js"></script></div>`，正文在 `run (40872)`、`あやめ【菖蒲】`、`あし【足・脚】` 这类键下。`monokakido-search.js`（`G6.EJ.2.mdd`）开头即 `new URL(document.currentScript.src)`，以它为基址用动态 `<script src>` 依次载入同一 MDD 里的 `monokakido-search/{search,manifest,matcher,style}.js` 与 `rows-N.js` 分片（每片调 `monokakidoSearch.put(...)`，按 `document.currentScript.src` 认领），在壳里渲染一个按词典自带索引的检索面板（Word / Idiom / … 分栏，默认「前方一致」），结果行是 `<a href="entry://run%20%2840872%29">run</a>`。GoldenDict-ng / MDict / DictTango / BlueDict 都能跑（脚本里有各自的适配分支）。机制只依赖 MDX 阅读器的通行能力：执行释义脚本、脚本有真实的 `src`、相对路径解析到本词典的资源根（MDD）、`entry://<键>` 按键打开记录。
  - **Fushi 断在三处**（修复前行号）：
    1. `fushi/assets/popup/popup.js:5043-5055` `__dictSandboxInlineScripts` 把 `<script src>` 换成内联 `<script>源码</script>`：内联脚本的 `document.currentScript.src === ""`，`new URL("")` 直接抛 `TypeError: Invalid URL`，脚本第一行就死，什么也不渲染。
    2. 即使拿到 `src`，沙箱也没有任何「按相对路径取本词典资源」的通路：`popup.js:5061` 的沙箱 CSP `script-src 'unsafe-inline' 'unsafe-eval'` 不放行任何脚本来源；词典资源 URL 是逐标签改写的扁平形（`image://?dictionary=&path=`、`dictmedia://<路径>?dictionary=`，`fushi/assets/popup/dict-media.js:44-81`，解析在 `packages/fushi_engine/lib/dictionary/dictionary_media_types.dart:113-140`），词典名在 query 里、路径在 host 里，相对解析会把两者都丢掉。
    3. `entry://<键>` 不按键走：沙箱链接回查取的是链接**可见文字**（`popup.js:5037-5039`，主文档同口径 `popup.js:11898`，制卡导出的深链 `rewriteExportedGlossaryAnchors` 也一样）。检索结果行的文字是词头（`run`），回查又落回同一个占位壳。
  - 结果：壳渲染后无可见内容，被 BUG-6046 的空记录收起逻辑收掉 → 空卡。
- **拍板**：2026-12-12 用户直接拍板做完整根本解（含 `style.css` 404），不经拍板台；浏览器扩展维持内联、作为登记的平台限制。
- **[x] ① 已修复** —
  - **层级化词典资源根**：`image://dict/<编码后的词典名>/<相对路径>`（`kDictionaryResourceHost`，`dictionary_media_types.dart` 的 `parseDictionaryMediaUrl` 同时认旧形；`..` 越级拒），与 GoldenDict 的 `bres://<词典>/` 同一模型。所有取图面（app 内 Android / Windows / iOS / macOS / Linux、桌面查词浮窗、远端结果源 `_remoteDictionaryMediaResponse`、查词音频）都只经这一个解析口，自动覆盖；桌面浮窗的原生 Content-Type 表（`global_lookup_window.cpp` / `GlobalLookupOverlay.swift` / `card_overlay.cc`）补上 `js` / `css`。
  - **沙箱**（`popup.js`）：沙箱文档带 `<base href="image://dict/<词典>/">`（`base-uri image:`），外链 `<script src>` 改写到资源根下的真实地址。脚本**字节一律经父页面的 `getDictAsset` 桥取**，不靠沙箱按 URL 加载：
    - 起初按「沙箱 CSP 放行 `image:`、脚本按 src 加载」实现，Windows 真 WebView2 实测仍是空卡（`dict_render_survey_itest`，run `bug6052-intercept`：G6 `run` / `up`、大辞林 `菖蒲` 的沙箱 frame 高度都停在 0px）——沙箱 iframe 被 Chromium 放进独立进程，WebView2 拦截器收不到它的请求（与 BUG-6035 的实测一致），各平台 WebView 的行为也不一致。所以改成下面的做法，与平台无关。
    - 初始脚本：父页面取回源码内联进 srcdoc，原位留一个不执行的占位 `<script type="text/x-fushi-dict-script" src=资源地址>`，紧跟带 `data-fushi-dict-script` 的内联源码；沙箱辅助脚本让 `document.currentScript` 在这段源码执行时指向占位元素（真实 `src`，也就是检索壳 `querySelector("script[src]").src` 认领的那个）。仍在解析期执行，脚本先后顺序和 `document.write` 不变。
    - 运行时插入的 `<script src=本词典资源根下的地址>`：辅助脚本在设 `src` 时把它改成不执行的类型，插入后经 `postMessage` 向父页面要源码（`__dictSandboxServeAsset`：只认这个 frame 所属词典资源根下的 `.js`，`..` 越级、别的词典一律不给），在沙箱里执行（`currentScript` 指向该元素），再派发 `load` / `error`。检索索引分片 `rows-N.js` 就是这样载入的。
    - 等父页面回字节期间辅助脚本不判「空」，脚本载入后重量一次高度：首次查词（字节未缓存）时检索壳的内容晚到，若先判空，记录被收起、frame 停在 0px 不再渲染（真 WebView2 实测 run `bug6052-loader` / `bug6052-loader3`：首个查询空白、后面的正常）。同时带上 #5141 的 BUG-6049 修复（cherry-pick 6b72e302676：不渲染时按非脚本文字判空、判空后靠 MutationObserver 重判）。
    - 沙箱 CSP 不放行任何按 URL 加载的脚本（`script-src` 维持 `'unsafe-inline' 'unsafe-eval'`）。
    - 浏览器扩展：初始脚本同样带占位元素；它的沙箱页没有资源根，运行时再按 src 取同包脚本的词典仍跑不起来（登记的平台限制，中继 `dict-frame.js` 不转发 `asset` 消息）。桌面应用外查词窗在 develop 上没有 `getDictAsset` 桥（#5130 才加），那里的词典脚本本来就不跑，不受影响。
  - **`entry://<键>` / `bword://<键>` 按键回查**：`dictEntryLinkTarget`；主文档 `handleGlossaryAnchorClick`、沙箱消息 `__dictSandboxHandleMessage`、制卡导出 `rewriteExportedGlossaryAnchors` 同一口径。带锚且锚就在被点的这块释义里时是页内跳转（主文档按 `[data-dictionary]` 范围找，沙箱辅助脚本在本文档找）。相对路径等其余链接仍按可见基字文本（BUG-2456）。语义与 GoldenDict 一致（`entry://` = 对这个键的查询）；键长度超过用户的扫描窗口（默认 16 码点）时受同一个查词上限约束。
  - **按视口排版内容的阅读高度**：沙箱辅助脚本判「某个纵向滚动容器里藏着的内容不少于整个文档露出的高度」（与竖排「竖排元素承载过半文字」同一思路，成立即锁定）→ 报 `viewport: true`；父页面与竖排同样给固定阅读高度（`__dictSandboxVerticalHeight`），frame 自己纵向滚动。检索面板列表不再被压到 64px。
  - **`style.css` 404**：导入时把内联进 `styles.css` 的样式表名写成 `styles.css` 第一行的标记注释 `/* fushi-inlined-stylesheets: [...] */`；存量词典由启动维护补写（见下）；`dict-media.js`（app 与扩展两份）改写 `<link>` 时丢掉名单里的。
- **[x] ② 已加自动化测试**（修复前红、修复后绿，证据见提交说明 / PR）—
  - `packages/fushi_engine/test/dictionary/dictionary_svg_ink_test.dart`：层级化资源根解析、相对引用留在同一本词典、越级拒。
  - `fushi/test/pages/popup_dict_sandbox_harness.mjs`（真 Chrome，`popup_dict_sandbox_test.dart` 驱动）场景 3 / 19 / 20 / 21 / 22：外链脚本内联且原位占位带资源根地址、视口排版内容拿固定阅读高度（修复前 139px 塌缩）、沙箱 `baseURI` 与相对解析落在本词典、沙箱 `entry://` 按键回查、检索壳式加载端到端（初始脚本读到真实 `currentScript.src`、运行时 `rows-1.js` 经桥载入并认领、越出资源根的请求拿到 `error`、内联 / 外链脚本先后不变；修复前 `Failed to construct 'URL': Invalid URL`）。
  - `fushi/integration_test/dict_render_survey_itest.dart`（真 WebView2）：探针加上各沙箱 frame 的高度与 `viewport` / `vertical` 标记。
  - `test/js/dict_glossary_crossref_link.test.mjs`、`test/js/dict_sandbox_entry_link.test.mjs`：主文档 / 沙箱辅助脚本的 `entry://键`、`bword://键`、带锚页内跳转。
  - `test/js/dict_media_inlined_stylesheet.test.mjs`：app 与扩展两份 `dict-media.js` 跳过已内联样式表的 `<link>`。
  - `tools/browser-extension/dict-script-sandbox.test.js`：沙箱文档 `<base>`、CSP、`viewport` 阅读高度。
  - `fushi/test/anki/exported_glossary_anchor_deeplink_test.js`：导出深链按键。
- **实测（Windows 真 WebView2，`dict_render_survey_itest`，manifest：G6.EJ run / up、DAIJIRIN2.J 菖蒲）**：修复前（run `bug6052-intercept`，只有资源根 + CSP 放行）三条全空、frame 0px；修复后（run `bug6052-final`）三条都渲染出检索面板（Word / Idiom / Example 分栏、结果列表），frame 为 419px 固定阅读高度，桥取脚本 14 / 25 / 38 份无缺失。macOS / iOS（WKWebView）与 Android 未实机复测。
- **备注**：
  - 已排除：词典数据缺件（`monokakido-search.js` / `search.js` / `matcher.js` 在 `G6.EJ.2.mdd`，`manifest.js` / `style.js` / `rows-*.js` / `fixed-*.js` 在 `G6.EJ.mdd`，都在）；`@@@LINK=` 与同名多记录（BUG-6044 已修，这些键下本来就只有壳）。
  - 已知限制：`entry://键#锚` 跳到别的词条后不滚到锚（查词结果页没有「落地锚点」通道）；浏览器扩展里以自身 `src` 为基址再取资源的词典脚本仍跑不起来。
