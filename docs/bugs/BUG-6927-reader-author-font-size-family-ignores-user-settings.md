## BUG-6927 · 书里写死字号 / 字体时，阅读设置落不到正文
- **报告**：2026-12-30（用户：应用内反馈 faNr7qYulV、y638RgXk6b）
- **真实性**：✅ 真 bug。字号、行高、字体只写在 `body` 上（`fushi/lib/src/reader/reader_content_styles.dart` 三种布局的 `body { font-family / font-size }`），书给段落写了绝对字号或字体就盖掉它；`html` 没有基准字号，用 rem 写的书也不跟着变；「优先书籍样式」只管插图尺寸，关掉不影响字体。
- **[x] ① 已修复** — `author_styles.js` 装章时把书的绝对字号改写成「原值 × `--fushi-font-scale`」、行高乘 `--fushi-line-scale`、字体前面接 `--fushi-book-font-prefix`（外链、`<style>`、`@import`、内联、`<font>` 同一套函数）；变量由 `ReaderContentStyles._authorTypeCss` 下发，字号倍率始终生效，行高与字体只在关掉「优先书籍样式」时生效。
- **[x] ② 已加自动化测试** — `fushi/test/reader/reader_author_typography_test.dart`（真 Chrome，三种阅读模式 + 无缝晋升；绝对 / 相对 / rem / 关键字 / 内联 / `!important` / `font` 简写 / 生僻字）。
- **备注**：1 倍 = 出厂字号 22、行高 1.65，没调过的人看到的不变。书用 `font-size: var(--x)` 定字号的不缩放（声明里带变量的一律不改写，改写过的声明也靠这一点不会再乘一遍）。代码、公式、图形、注音和只画零星一两个字的自带字体不换。自研排版引擎（试用项 `fushi_layout`）不跑这段 JS，未覆盖。
