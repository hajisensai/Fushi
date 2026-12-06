## BUG-5898 · 漫画页图比别的阅读器糊（缩放核 + 取整档 + WebView 二次插值）
- **报告**：2026-12-01（用户转来的读者反馈：同一套漫画并排对比别的阅读器，Fushi 线条发软、字体尤其糊；两套漫画都这样）。所有者拍板：从根因上解决，**每个新用户的默认设置就是最清晰的**。
- **真实性**：✅ 真 bug。页图从原图到屏幕像素被重采样了两次，第一次还用了偏柔和的核：
  1. **WebView 二次插值（主因）**：`fushi/lib/src/media/manga/manga_overlay_html.dart` `_fitWidthFor` 旧实现把宽度向上取整到 32 px 档（标准档 128），`manga_page_fit.dart` `mangaEnhancedFitTarget` 与原图差 3% 以内直接给原图——到货的图总比屏幕宽一点，WebView 再缩一遍。更要紧的是**就算宽度正好，WebView 也会再插值**：本机 Chromium（=WebView2 / Android WebView）实测，1:1 的 1 px 棋盘图在非整数 DPR（1.25 / 1.5 / 1.75 / 2.625）下细节只剩 0%～44%，DPR 2 带小数平移（阅读器 `#manga-canvas` 的 `translate(PAN)`）只剩 3%；Mac WKWebView（Apple WebKit，`ssh mac` Swift 探针）DPR 2 + 小数平移只剩 25%。`image-rendering:pixelated` 下两个引擎所有情形都是 99%～100%。
  2. **缩小核偏柔**：`manga_page_fit.dart` `kMangaEnhancedDownFilter = box`（面积平均），是 2026-11-20 设计按 OCR 代理指标选的；显示图只给人看（OCR / 制卡读原图：`manga_reader_stream_ocr.dart:305`、`manga_fushi_page.dart` `_loadMiningPageBytes`）。
  3. **Gamma 校正默认开**：`manga_reader_preferences.dart` `gammaCorrectScaling` 默认 true，OCR 框外线性光平均让画面细黑线变淡（设计文档 §2.1 自己量过笔画对比度降 10%～20%）。
- **评测**（`D:\hibiki-tmp\upscale_eval\scripts\eval_sharp.py`，4 套真书 12 页，0.45 / 0.6 / 0.8 倍，JPEG q94；尚未计入上面第 1 条的 WebView 二次插值）：

  | 倍率 | 方案 | CER（小字+正文） | 笔画对比度 | 边缘锐度 |
  |---|---|---|---|---|
  | 0.8 | 旧默认（框外线性光 box + 32 档 + 双线性缩回） | 1.85% | 145.8 | 2.32 |
  | 0.8 | **新默认（Lanczos3、精确宽度）** | 1.70% | **171.2** | **2.90** |
  | 0.6 | 旧默认 | 5.21% | 133.7 | 2.43 |
  | 0.6 | **新默认** | **3.74%** | **162.6** | **2.99** |
  | 0.45 | 旧默认 | 11.46% | 128.6 | 2.47 |
  | 0.45 | **新默认** | 10.46% | **150.2** | **3.00** |

- **[x] ① 已修复** — 页图只经内核一次重采样，然后点对点上屏：
  - `manga_page_fit.dart`：缩小核改 Lanczos3；画质档只在宽度**完全相等**时给原图（删 `kMangaEnhancedTolerance` / `kMangaEnhancedFitStep`）。
  - `manga_overlay_html.dart`：画质档（`FIT_EXACT`）按屏上精确物理像素宽要图（屏上页连 ZOOM 一起算，不再是 2 的幂档）；新增 `_updateCrisp`：页图像素与屏幕物理像素 1:1（原图尺寸 × 排版缩放 × DPR × ZOOM 与 naturalWidth/Height 差 ≤1 px）时给 `<img>` 打 `data-crisp` → `image-rendering:pixelated`；ZOOM 一变立即摘掉（手势途中不出锯齿），新图到货后 load 监听重判；选择器挂在 `.manga-page` 下，气泡放大浮层的克隆不受影响。
  - `manga_reader_preferences.dart`：`gammaCorrectScaling` 默认关（已保存过偏好的老用户保留各自的值）。
- **[x] ② 已加自动化测试** — `fushi/test/media/manga/manga_page_fit_test.dart`（精确宽度判据、Lanczos3、JS harness 跑真脚本：精确宽度 / ZOOM 精确要图 / 1:1 打 data-crisp、缩放途中与非 1:1 摘掉）、`manga_window_document_snapshot_test.dart`（默认 `fq=1`、`FIT_EXACT`）；真机 `fushi/integration_test/manga_enhanced_scaling_itest.dart`（naturalWidth 等于屏上物理宽、`data-crisp` 生效，并抓同一页开 / 关点对点的对照图）。
- **真机复测**（2026-12-01，Windows 离屏 runner，WebView2，DPR 2，《君が一等星に光るまで 01》p40 单页）：页图 `fit=1242&fq=1`、naturalWidth 1242 = 屏上物理宽 1241.7 → `data-crisp`、`image-rendering: pixelated`；同一页摘掉 `data-crisp` 对照，边缘锐度 p99 3.01 vs 2.87、平均相邻差 5.90 vs 5.16（+14%）。放大 250% 撞 2 倍预放大上限（2700 px）→ 按设计退回平滑缩放。OCR 点字照常命中。Mac WKWebView 以 Swift 探针验证 WebKit 认 `pixelated` 且 1:1 时 100% 保真。
- **备注**：标准档（关掉「画质缩放」）仍是 BUG-4704 的省内存降采样，不按精确宽度要图，但 1:1 时一样点对点。在线直读章不开 `fit=`，原图与屏幕不是 1:1 时仍交 WebView 平滑缩放。
