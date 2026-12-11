## BUG-6052 · MDX 沙箱里的词典脚本没有资源基址：物書堂转换版查词占位壳跑不起来，卡片全空
- **报告**：2026-12-12（用户：moopoint 物書堂 MDX 查词出空卡——ジーニアス英和 第6版 `run` / `running` / `up` / `colour` / `by the way`，大辞林 `あし` / `菖蒲` / `蜻蛉` / `Ag` / `する`）
- **真实性**：✅ 真 bug，不是数据问题。
  - **词典数据**：这些键下只有一条占位壳 `<div data-mk-search-query="run"><script src="monokakido-search.js"></script></div>`，正文在 `run (40872)`、`あやめ【菖蒲】`、`あし【足・脚】` 这类键下。`monokakido-search.js`（`G6.EJ.2.mdd`）开头即 `new URL(document.currentScript.src)`，以它为基址用动态 `<script src>` 依次载入同一 MDD 里的 `monokakido-search/{search,manifest,matcher,style}.js` 与 `rows-N.js` 分片（每片调 `monokakidoSearch.put(...)`，按 `document.currentScript.src` 认领），在壳里渲染一个按词典自带索引的检索面板（Word / Idiom / … 分栏，默认「前方一致」），结果行是 `<a href="entry://run%20%2840872%29">`。GoldenDict-ng / MDict / DictTango / BlueDict 都能跑（脚本里有各自的适配分支）。机制只依赖 MDX 阅读器的通行能力：执行释义脚本、脚本有真实的 `src`、相对路径解析到本词典的资源根（MDD）、`entry://<键>` 按键打开记录。
  - **Fushi 断在三处**：
    1. `fushi/assets/popup/popup.js:5043-5055` `__dictSandboxInlineScripts` 把 `<script src>` 换成内联 `<script>源码</script>`：内联脚本的 `document.currentScript.src === ""`，`new URL("")` 直接抛 `TypeError: Invalid URL`（node 实测），脚本第一行就死，什么也不渲染。
    2. 即使拿到 `src`，沙箱也没有任何「按相对路径取本词典资源」的通路：`popup.js:5061` 的沙箱 CSP `script-src 'unsafe-inline' 'unsafe-eval'` 不放行任何脚本来源；词典资源 URL 是逐标签改写的扁平形（`image://?dictionary=&path=`、`dictmedia://<路径>?dictionary=`，`fushi/assets/popup/dict-media.js:44-81`，解析在 `packages/fushi_engine/lib/dictionary/dictionary_media_types.dart:113-140`），词典名在 query 里、路径在 host 里，相对解析会把两者都丢掉，脚本无法从自身位置推出兄弟资源。
    3. `entry://<键>` 不按键走：沙箱链接回查取的是链接**可见文字**（`popup.js:5037-5039`，主文档同口径 `popup.js:11898`）。检索结果行的文字是词头（`run`），回查又落回同一个占位壳。
  - 结果：壳渲染后无可见内容，被 BUG-6046 的空记录收起逻辑收掉 → 空卡。
- **[ ] ① 未修复** — 根本解跨弹窗沙箱 / 词典媒体 URL 契约（fushi_engine + 四个宿主的 scheme 拦截 + 远端结果源 + 浏览器扩展）/ 交叉引用导航语义，且改变用户可见行为，按仓库规则上拍板台，拍板前不交补丁版。根本方案：
  - **给沙箱一个层级化的词典资源基址**（与 GoldenDict 的 `bres://<词典>/` 同一模型）：新增 `image://res/<编码后的词典名>/<相对路径>` 形（parser 同时认旧形），沙箱文档写 `<base href>` 指向它；app 宿主不再内联脚本，CSP `script-src` / `base-uri` 放行该来源。脚本因此有真实 `src`，相对资源（脚本、图片、`../style.css`）自然解析。浏览器扩展的沙箱页没有 scheme 通路，维持内联，作为登记的平台限制。
  - **`entry://<键>` 按键打开记录**：链接 href 是 `entry://`（非页内 `#id`）时以解码后的键为准，走按键取释义（browse-mode 规格 D17 已写明「不影响按键取释义（查词、`entry://`…）」），而不是拿可见文字做模糊查词。
  - **视口假设**：检索面板用 `visualViewport.height` 定列表高度，Fushi 的沙箱 frame 按内容撑高，二者互相收缩会把列表压到 64px；需给这类面板一个固定阅读高度（同竖排释义 `__dictSandboxVerticalHeight` 的做法）或等价机制，须在拍板时一并定。
  - 验证面：Windows itest（WebView2）、`ssh mac`（WKWebView）、Android；被否决的「回落到相似显示键」启发式不在方案内。
- **[ ] ② 未加自动化测试** — 拍板后随根本修复一起加：popup 沙箱文档里 `<script src>` 保留可解析的资源 URL、相对资源解析到同一词典根（JS 行为测试）；parser 认层级形（Dart 单测）；`entry://键` 回查用键（JS 行为测试）。
- **备注**：
  - 同一渲染路径上的 `dictmedia://style.css` 404 **不同根因**：导入时 `native/fushidicts/fushidicts_src/importer.cpp:1725` 把 `<link href="style.css">` 指向的 .mdx 旁散文件内联成作用域化的 `styles.css`（刻意不让它未作用域地进主文档），媒体库只收 `<script src>` / `<img src>` / CSS `url()` 引用的散文件（`importer.cpp:1760-1774`），而弹窗把每个 `<link href>` 都改写成 `dictmedia://<路径>?dictionary=`（`dict-media.js:69-77`）→ 引擎媒体库没有 `style.css` → `fushi/lib/src/pages/implementations/dictionary_webview_media.dart:451` 回 404。样式本身已经经 `styles.css` 生效，404 只是一条多余的失败请求；把散 css 收进媒体库会让它在主文档里不带作用域地生效（重涂别的词典），不是正确修法。正确修法要让导入记下「已内联的样式表名」、弹窗对这些 `<link>` 不再发请求（持久化格式变更），随本条一起拍板。
  - 已排除：词典数据缺件（`monokakido-search.js` / `search.js` / `matcher.js` 在 `G6.EJ.2.mdd`，`manifest.js` / `style.js` / `rows-*.js` / `fixed-*.js` 在 `G6.EJ.mdd`，都在）；`@@@LINK=` 与同名多记录（BUG-6044 已修，这些键下本来就只有壳）。
