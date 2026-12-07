## BUG-5827 · audiobook-card-studio-unreachable
- **报告**：2026-12-04（用户：书配上音频后找不到有声书工作室）
- **真实性**：✅ 真 bug（沿代码路径定位，行号为 develop @ e06e60ac7c；未在真机上复现，见备注）。
  - 书架：一本 EPUB 配上有声书后，书卡被配对 `srt_books` 行的有声书卡顶替
    （`ReaderFushiSource.audiobookShadowedBookKeys`，`reader_fushi_source.dart:433`）。书卡菜单
    `_epubExtraActions`（`reader_fushi_history_page.dart:4775`）有「制作有声书」（`:4822`），有声书卡菜单
    `_srtExtraActions`（`reader_history/books.part.dart:330`）是**另一份手抄清单**，没有它；同类缺口还有
    「追踪」「同一作品」「统计」「打开文件位置」「从对端重新拉取有声书」（后者只挂在书卡上，而本机有了有声书时
    书卡恰好被藏掉）。有声书卡的「内容语言」写的是 `SrtBooks.language`，EPUB 有声书开书时读的是
    `EpubBooks.language`，等于写了没人读。
  - 阅读器：开书时 `_resolveAudioSlot()`（`reader_fushi_page.dart:3360`）经
    `AudiobookSessionLauncher.resolve`（`audiobook_session_launcher.dart:56-70`，audiobooks 行有可播音频即返回）
    起会话并在 `_startAndAttachSession` / `_attachExistingSession` 里赋 `_audiobookController`
    （`reader_fushi/audiobook.part.dart:480` / `:379`）；工作室做完回来同样
    `_resolveAudioSlot(forceReload: true)`（`tts.part.dart:112`）；TTS 朗读在 `tts.part.dart:342` 赋值。
    控制器非空时顶栏按钮（`chrome.part.dart:2122-2126`）与快捷键 B（`caret.part.dart:749-753`）都改开
    有声书面板（`chrome.part.dart:2558` → `ReaderAudiobookPanel`），面板与「阅读设置 › 有声书」页
    （`reader_quick_settings_sheet.dart:2643`）都没有工作室；`_openListenEntry` 只有这两处调用，`_openTtsStudio`
    另一处调用（`tts.part.dart:298`）只在听书入口起朗读失败时走到。所以音频健康时阅读器里也进不了工作室，
    只有音频解析失败（控制器为空）时才进得去。
  - 根因：一本书的菜单动作没有单一登记源，两种卡各抄一份；「能不能进工作室」也没有单一判据，阅读器只在
    「没挂音频」的入口上给了它。
- **[x] ① 已修复** —
  - 新建登记表 `reader_history/book_menu_actions.part.dart`：`BookMenuAction`（每个动作登记一次，含所在卡种类
    `BookMenuHost` 与是否落在书行上）、`bookBackedSrtCardExemptions`（书卡有、有声书卡刻意没有的动作及理由）。
    书卡、有声书卡、合集成员卡的菜单都由 `books.part.dart` 的 `_bookMenuActions` 按登记表派生，
    `_epubExtraActions` / `_srtExtraActions` 只委托。有声书卡补上制作有声书、追踪、同一作品、统计、
    打开文件位置、从对端重新拉取；「重新导入」占工作台的「导入」位（拍板 Ew0AxAgycu 的顺序不变）；
    内容语言按正文所在行写。
  - 新建唯一判据 `audiobookStudioAvailable`（`media/audiobook/tts/studio/audiobook_studio_availability.dart`）：
    EPUB + 听书模块开着 + 正文是用户自己的书（不是字幕生成的）。书架两种卡、阅读器听书入口、阅读器有声书面板
    （工具卡按钮）与「阅读设置 › 有声书」页（动作行）都按它露出工作室，走同一个 `_openTtsStudio`。
  - 提交：（见本分支提交）
- **[x] ② 已加自动化测试** — `test/pages/book_menu_actions_parity_guard_test.dart`（登记表对齐守卫 +
  构建点源码守卫）、`test/pages/book_menu_audiobook_card_test.dart`（真书架页右键有声书卡 / 书卡）、
  `test/media/audiobook/tts/studio/audiobook_studio_availability_test.dart`（判据 + 阅读器接线）、
  `test/reader/reader_audiobook_panel_test.dart`（面板工作室按钮显隐与点按）、
  `test/pages/book_card_audio_actions_test.dart`（重新导入 + 制作的顺序）。
- **备注**：阅读器 / 书架类修复，需在真实 app 上复测原始失败路径（配好音频的 EPUB：书架有声书卡右键 →
  「制作有声书」；开书按 B / 顶栏耳机 → 有声书面板「工具」卡 →「有声书工作室」），待补。
- **集成 #4881 时的修正**：工作室判据 `audiobookStudioAvailable` 改按 I1 单一判据 `isPairedSrtBookRow`（`srtbook_epub_` 前缀）认配对行，不再比 `uid == epubBackedSrtBookUid(bookKey)`（从对端下载、uid 保留对端键的书原来会被判成不能开工作室）；书格式随 develop 的 `ReaderBookSession.format`。PR 附带行为变化第 3 项（独立字幕书的「重新导入」变成高亮工作台入口）拆出未做，独立字幕书保持原快捷按钮，登记拍板台 `pr4881c`。
