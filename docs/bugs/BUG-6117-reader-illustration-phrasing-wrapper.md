## BUG-6117 · 段落内的大图被包进非法 div
- **报告**：2026-12-12（GitHub #5145）
- **真实性**：✅ 真 bug。`fushi/assets/reader_engine/core.js:1939,1960`（修前）在段落和链接中直接插入 div，VN 和连续模式的邻章路径也如此。这会生成不符合段落内容模型的 DOM，重新解析时段落可能被拆开。
- **[x] ① 已修复** — 四处统一由 R.wrapBlockImage 创建 span，保留原节点和 block-img-wrapper 的 flex 布局、图片点击和分页规则。
- **[x] ② 已加自动化测试** — `test/js/reader_illustration_wrapper.test.mjs` 测三模式中 img、svg 包装后序列化再解析，段落仍完整。`fushi/test/reader/paginated_illustration_page_harness.mjs` 检查原段落内的 span 和 flex 布局，`fushi/test/reader/vn_shell_smoke_test.dart` 检查 VN 也使用共享包装。
- **备注**：静态核实非法嵌套，未断言运行时 DOM 插入本身会触发 HTML 解析器自动闭合。
