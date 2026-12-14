## BUG-6166 · 漫画整卷 OCR 跑着时翻页越来越慢、退出重进才恢复
- **报告**：2026-12-14（用户：应用内反馈，拍板台 CL9cgrzfJ1 / CL9cgrzfJ1-ask1；Windows 3.4.0-debug.32862，《魔法少女にあこがれて》2 卷，双页）
- **真实性**：✅ 真 bug，本机真 app 复现（Windows 离屏 runner，反馈里那一卷的只读副本 152 页 + 本机 ONNX 模型，数字见备注）。
  正文 WebView 文档里 OCR 字符节点只该挂在当前跨页（「OCR 窗口」），窗口淘汰靠页 div 上的
  `data-ocr-loaded="1"` 标记：翻页脚本只摘带这个标记的页。但整卷任务逐页出结果的热替换是另一条路——
  - `fushi/lib/src/media/manga/reader/page/manga_reader_ocr_controller.dart` `_handleVolumeEvent`
    对**每一页**进度事件都调 `ocrHostReplacePageOverlay`，不看这页在不在窗口里（同文件的
    `_recoverIncrementalCache` / `_finishVolume` 是筛过的，唯独逐页这条没筛；直读识别的
    `putRecognizedPage` 同样没筛）；
  - `fushi/lib/src/media/manga/manga_overlay_html.dart` 旧 `window.__mangaReplaceOcr` 把节点插进该页，
    却**不记 `data-ocr-loaded`**；
  - `fushi/lib/src/media/manga/reader/page/manga_window_document_loader.dart` 旧 `replaceSpreadOcr`
    只摘 `data-ocr-loaded === '1'` 的页。

  于是桌面上本地模型识别得比读者翻得快时，窗口外每识别完一页，文档里就永久多一页 OCR 节点（一页上百个
  绝对定位、带容器查询单位的节点）；读者后来翻到那一页时 `replaceSpreadOcr` 见标记是 `0` 还会再插一份
  （重复节点，离开时才连同旧的一起摘）。文档随识别过的页数一路涨，退出重进时按当前跨页重建文档才回到
  一跨页的规模——正是「越来越慢、重进才恢复」。附带的同类缺口：装文档时窗口外已识别页的文字框签名
  `data-tb` 按摘掉文字块的副本算成了「没有框」，文字感知 Gamma 校正只对首屏那一跨页生效。
- **[x] ① 已修复** — 「哪些页挂 OCR 节点」收成唯一判据 `mangaOcrWindowPages`
  （`manga_reader_page_pure.dart`），由窗口装载器在 `replacePageOcrOverlay` 里统一筛：窗口里的页整层替换，
  窗口外的页只更新文字框签名（`__mangaSetPageTextBoxes`），节点等翻到时由 `__mangaSetOcrWindow` 从正文
  payload 挂；控制器对每一页变化都报、不再自己筛。文档脚本守不变量「挂过节点的页一定记
  `data-ocr-loaded="1"`」（`__mangaReplaceOcr` 补上标记；窗口挪动的脚本从装载器内联 JS 收进文档脚本
  `__mangaSetOcrWindow`，与热替换共用同一对挂 / 摘函数）。换窗在脚本发出前同步完成，避免等脚本期间到的
  结果按旧窗口被跳过。`data-tb` 改按整页真实文字框算。
- **[x] ② 已加自动化测试** —
  `fushi/test/media/manga/manga_ocr_window_js_test.dart`（真 Chromium 跑生产文档脚本：热替换 / 窗口外结果 /
  翻页淘汰后文档里始终只有窗口这一页的 OCR 节点，不重复插入）；
  `fushi/test/pages/manga_fushi_page_pure_test.dart`（`mangaOcrWindowPages`、窗口外结果的脚本不带任何 OCR
  节点、挪窗脚本、窗口外已识别页的 `data-tb`）；
  `fushi/integration_test/manga_auto_volume_ocr_itest.dart`（真引擎整卷识别完，停在第 1 页，文档里只有
  第 1 页挂着 OCR 节点）；
  `fushi/integration_test/manga_ocr_pageturn_perf_itest.dart`（私有素材：真实卷 + 本地模型，没识别 / 边识别
  边读 / 退出重进三态各翻 30 跨页，断言文档规模一致并打印翻页耗时）。
- **备注**：本机实测（`manga_ocr_pageturn_perf_itest.dart`，双页模式，读者停在首屏等整卷 152 页识别完——本机
  GPU 102 秒——再往后翻 30 跨页；A 没识别过 / B 边识别边读 / C 退出重进）：

  | | 整卷识别完时的文档元素数（挂 OCR 节点的页数） | 翻页中位数 | 翻页期间最长一帧 |
  |---|---|---|---|
  | 修复前 A | 555（0） | 106 ms | 12 ms |
  | 修复前 B | 12148（143） | 457 ms | 518 ms |
  | 修复前 C | 596（1） | 106 ms | 38 ms |
  | 修复后 A | 555（0） | 106 ms | 47 ms |
  | 修复后 B | 595（1） | 105 ms | 40 ms |
  | 修复后 C | 596（1） | 104 ms | 40 ms |

  修复前 B 每翻一页卡半秒，重进后（C）立刻回到 106 ms，与反馈一致；修复后三态一致。翻页耗时含翻页动画与
  探针轮询，是相对量。`paginated`（分页）与 `continuous`（长条）两种模式走同一个窗口判据，长条另把视口里的页
  并进窗口——长条只有 Chromium 脚本层与纯函数覆盖，没有真机滚动复测；漫画阅读器没有 `vn` 模式。
