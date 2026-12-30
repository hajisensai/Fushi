## BUG-6926 · 深色主题下，书里写死的深色字看不见
- **报告**：2026-12-30（用户：应用内反馈 -qaLcrCGA8）
- **真实性**：✅ 真 bug。主题字色只写在 `html, body` 上靠继承下放（`fushi/lib/src/reader/reader_content_styles.dart` 三种布局的 `html, body { color: … !important }`），书给元素自己写的 `color: #000` 直接生效，深色纸上就是黑底黑字。
- **[x] ① 已修复** — 新增引擎模块 `fushi/assets/reader_engine/author_styles.js`：装章时按「作者字色 + 作者底色」给带文字的元素归组（与主题无关，写在 `data-fushi-ink` 上），再按当前纸色算每组对比度，只给看不清的组换色，写进一张生成样式表。换主题只重算这张表，可逆幂等；VN 克隆、无缝邻章带着标记走。
- **[x] ② 已加自动化测试** — `fushi/test/reader/reader_author_ink_test.dart`（真 Chrome，三种阅读模式 + 无缝邻章，浅 / 深 / 自定义 / 墨水屏来回换）。
- **备注**：换色条件是对比度低于 3 且纸色把它压到白纸上的 75% 以下，作者本来就排得淡的字不动；作者自己成对写的浅底黑字、背景图上的字、链接、查词与有声书高亮都不动。自研排版引擎（试用项 `fushi_layout`）不跑这段 JS，未覆盖。
