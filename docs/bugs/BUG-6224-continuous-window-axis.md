## BUG-6224 · 连续阅读跨视口长文本用错末边计数轴
- **报告**：2026-12-16（连续阅读位置跨宿主对照时发现）
- **真实性**：✅ 真 bug。修前 `fushi/assets/reader_engine/core.js:959-961` 的连续模式二分遇到显式末边时传 vertical 给分页函数，`pagedAxisOf` 把 false 解成 x、true 解成 y，与连续滚动轴相反。长文本节点跨过末边时可见区间错算。真 Chrome 的 3000 字单段横排算成 2235（应为 1045），竖排算成 0（应为 1024）。
- **[x] ① 已修复** — 连续模式首末边共用按书写方向判断的单字矩形比较，横排看下沿、竖排看左沿。保留首边缺省值、末端钳位和独立的分页坐标换算。
- **[x] ② 已加自动化测试** — `fushi/test/reader/continuous_progress_text_index_harness.mjs` 在两个方向各加入跨屏长段，独立使用逐字 Range 矩形计算末边预期，保留原来的全章对照和对数级查询次数检查。同步 `paged_first_visible_scan_fallback_guard_test.dart` 检查两条边不调用分页换轴。
