## BUG-7092 · manga-ai-ocr-text-loses-glyph-anchors
- **报告**：2027-01-02（用户：「怎么ocr能偏差这么大」，截图为《ささやくように恋を唄う 11》第 3 页，查「泣き」高亮落在「に泣」和半个「き」上）
- **真实性**：✅ 真 bug，用户书库的落盘数据可直接对上。同一块的本地识别原件（`manga_ocr_out/manga.json`）分行与逐字框都对：`いっ / 一度の失恋で / そんなに泣きなさんな`；大模型低置信度重读后，书根 `manga.json` 里成了 `一度 / の失恋でそ / んなに泣きなさんな`，逐字框全丢。根因是 `packages/fushi_engine/lib/ocr/manga_ai_ocr_refiner.dart` 的 `applyMangaAiOcrText`：只要文字有一个字不同就扔掉识别器给的全部逐字框，再按「行长 ÷ 行厚」把整段文字从头摊到各行（`layoutOcrTextOnLines`），字数差一点，后面每一列都错；行数碰巧相等时逐行硬对，删一行又多分一行就整块串列。
  - 规模：书库里大模型读过的 2603 块有 1519 块没有逐字框。
- **[x] ① 已修复** — 新增 `ocr_text_reanchor.dart`：新旧文字全局对齐，没变的字（含大小假名、清浊音、全半角差异）继承原来的行与字格，变了的字只在两侧锚点之间重排；分行以印刷的行为准，模型的分行只作提示。`applyMangaAiOcrText` 改走它，所以大模型重读、边读边识别、外部改字（`library.ocr.blocks.set`）与 Lens 块同时受益。旧书：开书时 `repairMangaAiVolumeGeometry` 用 `manga_ocr_out` 里的原件把已落坏的块锚回来（文字不变、不重新识别、不发请求），每卷修一次。
  - 实测（用户书库只读，能与原件配上且原件带逐字框的 1059 块；真值 = 原件里没变的字的逐字框，对齐用独立的 difflib）：点字命中 **80.86% → 98.65%**，有错字的块 336 → 121，文字 0 处改变；剩下的主要是版权页、logo 这类模型补出大量本地没读到的字的块。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/ocr/ocr_text_reanchor_test.dart`（用户原例三种分行、替换 / 漏读 / 拆字 / 乱码 / 大段新增 / 无逐字框 / 拉丁词跨行、旧块修复）、`fushi/test/media/manga/manga_ai_geometry_repair_test.dart`（整卷落盘、通知、只修一次）、`fushi/test/media/manga/manga_reader_ocr_off_test.dart`（开书触发）、`fushi/test/ocr/manga_ai_ocr_refiner_test.dart`（Lens 块热区）。
- **备注**：斜行块的逐字框本来就不落盘（覆盖层沿斜行均分），只修分行。没有 `manga_ocr_out` 原件的旧卷（手工删过）修不了，要重新识别。
