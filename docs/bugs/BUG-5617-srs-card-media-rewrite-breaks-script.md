## BUG-5617 · 导入模板的卡片脚本被媒体改写弄坏：CSS url() 改写不分语境，把 JS 的 glyphUrl( 改成字符串，整段脚本语法错误
- **报告**：2026-11-28（用户转来：某个 JPDB 词汇牌组的笔记类型在 Anki 正常、在 Fushi 背面只剩模板自带的「脚本失败」兜底文字）
- **真实性**：✅ 真 bug。卡面媒体改写对整段卡片 HTML 跑正则（develop `f7628a3d5e` 行号）：
  - `fushi/lib/src/srs/srs_card_media.dart:43-46`：`_cssUrl` = `url\(` 不分大小写、前面不要求词边界，`srsLocalizeCardHtml`（`:76-89`）把它跑在整段 HTML 上，含 `<script>`。模板 JS 里的 `function glyphUrl(c, i)` 被改成 `function glyphurl("https://srs.local/media/c%2C%20i")` → `SyntaxError: Unexpected string`，背面脚本一行都不执行（node --check 与无头 Edge 复现）。
  - 同一机制：`src=` 正则也改脚本字符串、注释与正文文字里的写法；`style="…url(x)…"` 改写后直接塞双引号，把 style 属性拆坏（原测试断言的就是坏输出）。
  - 只「跳过 `<script>`」的正则修法同样会错：模板文件头注释里写着字面的 `<script>`，`<script\b[\s\S]*?</script>` 会从注释一路吞到真正的 `</script>`，中间的隐藏字段与静态图片都不再改写；`srsExtractCardStyles`（`fushi/lib/src/pages/implementations/srs/srs_card_face.dart:1428-1431` 的 `_cardScriptBlock`）就是这个写法。
- **[x] ① 已修复** — 按类修：新增 `fushi/lib/src/srs/srs_html_scan.dart`（HTML 词法子集：注释 / 假注释 / 结束标签 / 带引号与不带引号的属性 / 原始文本元素，逐字节保留未改部分），卡面媒体改写与样式抽取都改走它：只改标签的 `src` / `poster`、`style` 属性与 `<style>` 里的 CSS（`url(` 要求前面不是标识符字符），`<script>` 内容、注释、文字一律不碰；style 属性按原引号转义；`[sound:]` 仍全文替换（与 Anki 一致）。导入侧 `srsRewriteMediaRefs`（`srs_apkg_common.dart`）只按已知原名做等长替换、照 Anki rslib 的写法，不会造出新语法，不改。
- **[x] ② 已加自动化测试** — `fushi/test/srs/srs_html_scan_test.dart`（词法、合成的陷阱模板：注释里的字面 `<script>` + `glyphUrl(` + 拼 HTML 的字符串，脚本逐字节不变；style 属性转义；样式抽取）；`srs_card_media_test.dart` 改正原来断言坏输出的用例。另做了一次本地差分（未入库）：旧 / 新改写在 5 个真实 Anki 牌组（约 2400 份渲染后的卡面 + 模板 + CSS）、内置 Lapis 模板与仓库全部 HTML 夹具上逐字节比较，除了出问题的那个牌组外输出完全相同；该牌组的差异只有「不再改坏 glyphUrl」与「不再改注释里的 src」两类。
- **备注**：真机 / 桌面沙盒复测见 PR 描述（证据本地留存，不入库）。
