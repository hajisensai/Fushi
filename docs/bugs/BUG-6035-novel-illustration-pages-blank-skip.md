## BUG-6035 · novel-illustration-pages-blank-skip
- **报告**：2026-12-10（用户：应用内反馈 9XCCWWj6qw / 拍板台同 id，Windows 3.4.1，2560x1440@1.5）「大部分带图片的小说前面几页左边空了一堆，往左翻页时中间的目录图片很快被跳过」
- **真实性**：✅ 真 bug。真 Chrome + 生产 CSS + 生产分页引擎复现（卷首 4 张插图「并入正文」后排在首个正文章开头，1700x900 视口）：竖排单页第 0 页封面画在 x=1023..1666、左边 0..1023 全空；第 2 页卷首彩页与目录图并排挤在同一页（目录图在左半），往左翻一页两张一起翻过去；横排双页宽插图贴在栏顶。根因：块级插图只是 multicol 流里的普通块（`fushi/lib/src/reader/reader_content_styles.dart` 的 `.block-img-wrapper` 只有 flex 居中、块向尺寸 = 图片自身），竖排时块轴水平、`margin:auto` 不在块轴居中 → 贴页右缘；没有强制分页 → 装得下就把下一张插图排进同一页。翻页模式里没有「插图页」这个概念（VN 早已让独立插图独占一屏）。
- **[x] ① 已修复** — 翻页模式新增 `ReaderContentStyles.paginatedIllustrationPageCss`：`.block-img-wrapper` 前后强制分页、块向尺寸撑满一页（`--fushi-page-block-size`，由 `core.js` `_imageMaxBox().block` 与图片上限同处推导，分页 shell `_resetImageMaxVars` 写入：竖排 = content-box 宽 / 对开 = column-height，横排 = content-box 高），图片在页内两轴居中；只发给翻页模式（连续没有页，VN 自有一屏）。
- **[x] ② 已加自动化测试** — `fushi/test/reader/paginated_illustration_page_test.dart`（真 Chrome，生产 CSS + 生产分页引擎，竖排单页 / 竖排对开 / 横排单页 / 横排双页逐页断言：每张插图独占一页、两轴居中、正文不与插图同页）。
- **备注**：同一反馈里「截图保留期调高」属 services/leaderboard，另交代理处理。
