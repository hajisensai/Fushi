[根目录](../../CLAUDE.md) > **fushi/** (Flutter app) 模块说明

> 原 `fushi/CLAUDE.md`（2026-10-29 挪到这里：子目录 CLAUDE.md 在读该目录文件时会整份加载进上下文，这份 2.3 万字符的模块说明几乎每个会话都在付费）。`fushi/CLAUDE.md` 现只留硬规则摘要。

# hibiki -- 主应用模块

## 模块职责

Hibiki 的 Flutter 多平台主应用：日语 EPUB 阅读器，集成划词查词、有声书同步、Anki 卡片创建、阅读统计。基于 Flutter 跨平台框架，`auto` 下 Android / iOS / macOS / Windows / Linux 统一走 Material Design 3；另一档 Apple（glass）设计系统；隐藏的 Cupertino / macOS 渲染器已于 2026-11-28 整删；并通过 fork 的 `flutter_inappwebview_windows` 支持 Windows 桌面端。

## 入口与启动

- **主入口**：`lib/main.dart` -- `main()` 函数，启动流程：
  1. `WidgetsFlutterBinding.ensureInitialized()`
  2. 系统 UI 配置（edge-to-edge、方向锁定、splash 颜色获取）
  3. 创建 `ProviderContainer`，立即 `runApp(FushiReaderApp())`
  4. 初始化错误日志服务（`ErrorLogService` / `DebugLogService`）
  5. `FushiDicts.preloadTransforms()` 预加载词典变换表
  6. `appModel.initialise()` 完成后 `isInitialised=true`，从 `LoadingPage` 跳转到 `HomePage`
  7. 后台预热 WebView 引擎（仅移动端非低内存模式）
- **弹窗词典入口**：`lib/popup_main.dart` -- `@pragma('vm:entry-point') popupMain()`

## 对外接口

本模块是最终应用层，不对外暴露 library API。**一律直接 import 用到的库，不 import 顶层 barrel**（`lib/creator.dart` / `media.dart` / `models.dart` / `pages.dart` / `utils.dart`）：barrel 把几十个库捆成一个 import，`flutter test` 一个小测试也要编进整个 app（2026-11-05 量到 frontend_server 约 3 GB）。barrel 文件暂留给并发分支过渡，守卫 `fushi/test/build/import_cycle_guard_test.dart` 禁止引用；合并后报红就在仓库根跑 `tool/barrel_imports/bin/expand_barrel_imports.dart`（用法见文件头）机械换掉。

## 关键子系统

### 1. EPUB 阅读器 (`lib/src/epub/`)

- `EpubParser` -- EPUB 解析。
- `EpubImporter` -- EPUB 导入到数据库。
- `EpubBook` -- EPUB 书籍模型。
- `EpubStorage` -- EPUB 文件存储管理。
- `BookCssRepository` -- 自定义 CSS 管理。
- `EpubSpreadAnalyzer` / `EpubSpreadMap` / `EpubEdgeMatcher` -- 双页展开分析。

### 2. 阅读器渲染 (`lib/src/reader/`)

- `ReaderContentStyles` -- 阅读器内容 CSS 样式。
- `ReaderPaginationScripts` -- 分页 JavaScript。
- `ReaderResourceSanitizer` -- 资源路径安全处理。
- `ReaderSelectionData` / `ReaderSelectionScripts` -- 划词选择处理。
- `ReaderSettings` -- 阅读器设置。

### 3. 有声书桥接 (`lib/src/media/audiobook/`)

- `AudiobookBridge` / `HighlightBridge` -- WebView-音频同步桥接。
- `AudiobookImportDialog` / `BookImportDialog` -- 导入对话框。
- `FloatingLyricChannel` -- 悬浮歌词通道。
- `LyricsModeHtml` -- 歌词模式 HTML 生成。
- `visualizer/audiobook_lyric_timeline.dart` -- 歌词模式的全屏歌词动画（默认群唱聊天气泡）：把当前章的 cue 换成音乐动画宿主 `MusicLyricVisualizerView` 的时间轴，说话人只取选角表（`TtsCast`），没有选角按引号分旁白 / 台词；右侧主角按章定、可多位，在制作台「台词」页指定（`TtsCast.leads`），没指定时自动取本章叙述者或台词最多的角色。角色头像在制作台选角表的行首设（上传或从书中插画框选），一人可多张，每张从某卷某章起用、播到哪章用已到起点里最靠后的一张，只有一张时全系列都用；与声音同样分本书 / 系列两层（`TtsCast.avatarAt`、`packages/fushi_engine/lib/tts/cast/cast_avatar.dart`），图片在 `<support>/tts_cast/avatars/`（`tts/studio/tts_cast_avatars.dart`）；没设的用样式自己的自动头像。有声书的群唱只在说话人明确、这句有表情、且该头像旁有对应截图时才插表情；表情先看选角表标注的情绪（`TtsCastLine.emotion` → `BookMood.ofEmotion`，经 `lineMoods` 传给样式），没标注才按台词短句规则判断（不用「自定义表情包」设置）：截图用操作 `tts.studio.cast.avatar.mood.set` 设（`fushi_cli` / AI 助手，制作台没有入口，也可手动放），与头像同目录、文件名是「头像文件名.表情.png」，表情取 `smile` / `laugh` / `sad` / `angry`（如 `1766600000000000.png.smile.png`，`music/lyrics/visualizer/book_reactions.dart`）；头像文件名是保存时的时间戳，换成新头像后要给新的那张重新设。书中插画按歌词页同一把尺（`lyrics_illustrations.dart`）作为图片消息插进群唱气泡流，其余样式弹插图卡。
- `SasayakiRematch` -- 重新匹配。
- `TextToEpub` -- 文本转 EPUB。TXT 按章节标题分章（`text_chapter_detector.dart`，认不出才按字数切）；导入对话框的 `TextChapterSection` 预览同一份识别结果，可换标题写法或写正则。同名书正文丢失后重新导入会换进原条目，默认沿用它存着的写法（`textChapterRuleFor`，`epub_books.text_chapter_rule`）；换了写法时位置、书签、收藏与有声书 cue 按全书第几个字迁到新章（`text_split_anchor_remap.dart`）。

### 4. Anki 卡片创建器 (`lib/src/creator/`)

- 20+ 字段实现（term / reading / meaning / sentence / image / audio / pitch / frequency / cloze / tags 等）。
- 15+ 增强功能（词典搜索 / 句子选择 / 音频录制 / 图片裁剪 / 文本分段 等）。
- 4 个快捷操作（添加到暂存 / 复制 / 分享 / 播放音频）。

### 5. 应用模型 (`lib/src/models/`)

- `AppModel` -- 全局应用状态（Riverpod `appProvider`，5149 行），管理初始化、主题、语言、词典、导航。
  - **初始化流程** (`initialise()`): PackageInfo → 目录创建 → Drift DB 打开 → 偏好加载 → Profile 确保 → 词典缓存 → 媒体历史 → 主题调色板 → 语言/格式/增强/快捷操作注册 → 搜索预热
  - **词典搜索** (`searchDictionary()`): emoji/标点/孤立代理项清洗 → 缓存查找 → FushiDicts FFI lookup → 结果构建
  - **词典导入** (`importDictionary()` / `importDictionaryFromDirectory()`): 格式自动检测(zip/dsl/mdx) → hoshidicts FFI 导入 → 资源目录写入 → 词典类型检测(term/freq/pitch/kanji)
  - **媒体管理** (`openMedia()` / `closeMedia()`): 沉浸模式 → 自适应路由 → 音频服务；屏幕常亮不在这两步里开关，由打开媒体的那条路由持有（`MediaSessionWakelock.holdUntilClosed`），路由关闭时释放
  - **子系统委托**: 主题 → `ThemeNotifier`，偏好 → `PreferencesRepository`，历史 → `MediaHistoryRepository`，词典 → `DictionaryRepository`
  - **弹窗词典入口** (`initialiseForDictionaryPopup()`): 精简初始化路径（跳过 MediaSource、QuickAction）
- `CreatorModel` -- 卡片创建器状态。
- `DictionaryRepository` -- 词典仓库。
- `MediaHistoryRepository` -- 媒体历史仓库。
- `PreferencesRepository` -- 偏好仓库。不存副本：它和 `ThemeNotifier`、`MediaSource`、`ReaderSettings`、服务端 `ServerPrefs` 都是连接上那份 `PrefsCore`（`packages/fushi_core/lib/src/prefs/prefs_core.dart`，app 侧只经 `appPrefsCore(db)` / `prefsRepo.core` 取，已叠作品级配置会话）的视图。
  - 读偏好：widget 用 `ref.watch(prefProvider(<PrefKey>))`（`prefs/pref_providers.dart`），非 widget 用 `prefsRepo.listenable(key)` / `core.addKeyListener`；只在该键**生效值**变了时通知。新代码不写 `ref.watch(appProvider)`（存量清单在 `test/prefs/prefs_single_cache_guard_test.dart`，只减不增）。
  - 从偏好派生、必须持有副本的进程状态（静态字段、单例字段、原生句柄、注册表）：在消费方旁边 `core.registerMirror(PrefMirror(...))` 登记一条。切 Profile / 设置同步导入 / 别的进程改过 / 作品叠加层进出都走 `PrefsCore` 的同一条管线重放它，**没有「切完要刷新谁」的名单可加**；`AppModel.refreshPrefCache(cause)` 只发事件。
  - `preferences` 表只经连接的偏好入口读写（lint `fushi_preferences_via_prefs_core` 按解析出的表访问器 / SQL 表名逐文件钉数，存量在它的账本里只减不增）：写入走 `setPref` / `setPrefs` / `deletePref` / `deletePrefs`，不参与跨设备 LWW 的行（同步游标、目录缓存）走 `putPrefRowUnstamped`；抬不抬跨进程水位 `prefs_version` 由写库入口按键类别（`PrefKind`）决定，调用方不挑；库内批量语句包进 `writePrefRowsDirect`（都会进提交报告、缓存跟着走）；整表被换（应用配置快照等）之后调一次 `refreshPrefCache(<来源>)`。
- `ThemeNotifier` -- 主题状态管理。

### 6. Profile 系统 (`lib/src/profile/`)

- `ProfileRepository` / `ProfileSelector` / `ProfileViewModel` -- 多 Profile 管理。
- `ProfileKeys` -- Profile 设置键定义。

### 7. 自适应 UI (`lib/src/utils/adaptive/`)

- `AdaptivePlatform` -- 平台检测。
- `AdaptiveNavigation` -- 自适应导航。
- `AdaptiveTheme` -- 自适应主题。
- `AdaptiveWidgets` -- 自适应组件。
- `FushiAdaptive` -- 统一入口。

### 8. 页面 (`lib/src/pages/implementations/`)

85 个页面实现，主要包括：
- `home_page.dart` -- 首页外壳；`home_dashboard_page.dart` -- 首页 dashboard；同级 tab 页 `home_reader_page.dart` / `home_video_page.dart` / `home_game_page.dart` / `home_dictionary_page.dart`。
- `reader_fushi_page.dart` (~3200 行主体 + `reader_fushi/` 下 8 个域 part 文件) -- 核心阅读器页面：
  - **WebView 架构**: `InAppWebView` + `fushi.local` 虚拟域名拦截（`shouldInterceptRequest`），EPUB HTML/CSS/字体/图片全部经过安全校验后在拦截器中提供。
  - **分页系统**: JS 端 `fushiReader` 分页引擎 + Dart 端 `ReaderPaginationScripts`，支持分页/连续两种模式。
  - **文本选择**: JS `onTextSelected` → Dart `ReaderSelectionData` → 词典查询 → 浮层展示。
  - **手势系统**: 触摸/指针/滚轮统一处理（滑动翻页、点击高亮、振假名三态 off/toggle/hidden（toggle 态点隐藏注音的 ruby 揭示、不查词）、图片点击查看）。
  - **有声书集成**: `AudiobookPlayerController` + `AudiobookBridge` + `HighlightBridge`，支持 cue 同步高亮、跨章节追踪、音量键句子导航。
  - **歌词模式**: 独立 HTML 页面（`LyricsModeHtml`），支持收藏句子高亮、实时样式更新。
  - **位置保存**: section + normCharOffset (0-10000) 双维度，debounce 写入 DB。
  - **阅读统计**: `ReadingTimeTracker` + 字符计数，session 级别统计。
  - **Profile 系统**: 按 bookUid + mediaType 自动解析并切换 Profile。
  - **自定义字体**: 白名单校验 + 文件头魔数验证（TrueType/OpenType/WOFF/WOFF2/TTC）。
- `reader_fushi_history_page.dart` -- 阅读器与书架。
- `dictionary_*` 系列 -- 词典相关页面。
- 设置：schema 化体系在 `lib/src/settings/`（`settings_home_page.dart` 主从入口 + `settings_schema_*.dart` 各分类 schema）；`fushi_settings_page.dart` 是应用内入口壳，`anki_settings_page.dart` / `shortcut_settings_page.dart` / `miscellaneous_settings_page.dart` 走 `SettingsDestination.body` 逃生口（旧 `display_settings_page.dart` / `switch_settings_page.dart` 已删除）。
- `profile_management_page.dart` -- Profile 管理。
- `collections_page.dart` / `tag_*` 系列 -- 集合与标签。
- `reading_statistics_page.dart` -- 阅读统计。

### 9. 视频播放 (`video_fushi_page.dart` + `lib/src/media/video/`)

- `lib/src/pages/implementations/video_fushi_page.dart`（6358 行主体）+ `video_fushi/` 下 18 个 part（共 6966 行，最大 `subtitle.part.dart` 1375 行）-- 视频播放页：字幕查词/制卡、倍速、沉浸模式。
- `home_video_page.dart`（3080 行）-- 视频首页（书架/合集/继续观看）。
- `lib/src/media/video/` -- 视频导入与管理（含 `video_import_dialog.dart`）。
- 播放栈 media_kit（`third_party/` vendored，Windows 构建需下载 mpv/ANGLE）。
- **小窗 / 控件密度（2026-09-22）**：控制条按**播放区宽度**分 full / compact / mini 三档（判据是纯函数 `lib/src/media/video/video_controls_density.dart`，页面只消费结论；密度只在控制条 theme 与字幕避让两处乘 `_controlsDensityScale`，**不折进** `_videoUiScale`）。小窗有两种且 chrome 归属相反：桌面把主窗变无边框置顶小窗（`lib/src/platform/desktop/desktop_mini_window_mode.dart`，chrome 本仓自绘，见 `video_fushi/mini_window.part.dart`）、Android 走系统画中画（`lib/src/platform/mobile/android_picture_in_picture.dart`，chrome 全部让位给系统）；**iOS 不提供**——libmpv 渲染进 Flutter texture，拿不到 `AVPlayerLayer`，入口整个不出现（技术限制，与 `StoreRestrictedCapability` 无关）。底部细进度条是独立开关 `video_slim_progress_bar`（默认关），颜色走 `videoChromeAccentColor` 而非裸 `colorScheme.primary`，并**可直接点击 / 横拖跳转**（纯函数 `videoSlimProgressSeekFraction` 换算、走 `controller.seekMs`、四个遮挡门控下退回纯装饰）。桌面小窗的自绘 chrome **hover 不再唤起**：常态只剩画面 + 字幕 + 细线（字幕悬停制卡照常），顶部拖动带 / 退出钮 / 居中三键由 `ShortcutAction.videoToggleMiniChrome`（默认 Shift+M）显式唤出，判据是纯函数 `videoMiniChromeVisible`，进小窗时引导性亮 3 秒。设计见 `docs/specs/2026-09-22-video-mini-window.md`。
- **视频 / 查词性能诊断日志（2026-09-22，BUG-2628）**：`lib/src/diagnostics/`——`VideoDiagLog`（行格式 / 级别名 / `--msg-level` 过滤三样对齐 libmpv，默认**关闭**，开关与导出在 设置 › 诊断）、`video_diag_stats.dart`（mpv 属性周期快照 + Flutter 帧耗时聚合，纯函数）、`video_frame_timing_probe.dart`（`addTimingsCallback`，随视频页起停）、`lookup_perf_trace.dart`（查词分阶段计时）、`video_diag_export.dart`（导出三段）。诊断开启时**还会给 libmpv 下发它自己的 `log-file` + `msg-level=all=v`**（`video_player_controller.dart`，沿用 `FUSHI_TEST_MPV_LOG_FILE` 那条路），产出的是货真价实的 mpv 日志。周期采样与黑闪判据共用同一次属性读取；关闭时全链路零开销。埋点缺失是静默的，接线由 `test/diagnostics/video_diag_wiring_guard_test.dart` 咬住。

### 10. 互联/同步 (`lib/src/sync/`)

- `interconnect_*.dart` -- 局域网互联（设备配对、远程书库/视频、远程查词）。
- `aggregate_sync_service.dart` / `backup_merge/backup_merge_engine.dart` -- 聚合同步与备份合并引擎。
- `cloud_remote_book_client.dart` -- 云端远程书籍客户端；另有 Google Drive / WebDAV / Dropbox / FTP 等 backend。
- DB 侧配对设备表 `FushiPairedPeers`（定义在 `fushi_core`）。

### 11. torrent 下载 (`lib/src/media/torrent/`)

- `embedded_torrent_backend.dart` -- 内置引擎的 `TorrentBackend` 实现；同目录含番剧下载/nyaa/qBittorrent 客户端。
- 引擎在 `packages/fushi_torrent`（Dart FFI）+ `native/fushi_torrent`（libtorrent C ABI）；桌面 + Android 可用，原生库（Windows DLL / macOS `Contents/Frameworks` dylib / Android `.so`）缺失时回退外接 qBittorrent（`qb_torrent_backend.dart`）。

### 12. galgame 制卡 (`lib/src/lookup/` + `lib/src/mining/`)

- `lib/src/lookup/gal_hook_text_overlay_controller.dart` / `overlay_window_channel.dart` -- Hook 文本浮窗通道。
- `lib/src/mining/galgame_*`（含 `galgame_helper_installer.dart`）-- 场景制卡/语音捕获/波形选段。
- C++ hook 在仓库根 `native/galgame_hook/`。产物先构建成两架构 helper zip 与源码指纹，随后在 Windows 构建期校验并解压为主包内 `voice_hook/<arch>/` 普通文件；运行前再按内容分版暂存到 app data，整个链路无独立 release、无网络回退，helper 也不链接进 `Fushi.exe`。
- 修改本子系统、helper IPC、引擎能力或支持状态前，必须先读 [Galgame Hook 引擎适配 SOP](galgame-hooking.md) 并遵守其中的身份/阶段证据门。消费端与 native 采集实现现在同仓，改 IPC 契约必须两侧同一 PR 落地。

### 13. AI 功能 (`lib/src/ai/`)

- `ai_provider_config.dart` / `ai_chat_client.dart` -- 多提供商 LLM 调用层（OpenAI 兼容 / Anthropic / Gemini 三种 wire 协议，17 家预设含 Ollama、LM Studio 本地）；chat 请求一律流式（三家的流各自拼回非流式应答体，判活只看多久没收到字节，没有整体时限；互联转发由主机写心跳）；错误一律脱敏成短码。`complete` 统一走 `AiRateLimiter`（按提供商的 `requestsPerMinute` 均匀排开、遵守 429 的 `Retry-After`），临时性失败（网络 / 超时、429、5xx）指数退避最多试 `kAiChatMaxAttempts` 次（2026-10-13 用户拍板：网络波动不能让一批直接作废）；鉴权 / 4xx 不重试，要求等超过 60 秒或客户端已关闭不再重试。
- `ai_feature.dart` -- 「功能 → 提供商」指派表 `AiFeature`（galgame 文本清洗 / 词典弹窗样式 / Lapis 卡片样式 / 视频识别 / 视频搜索辅助（仅后台补字幕重排）/ 自定义主题配色 / AI 下视频 / AI 下载（小说 / 漫画 / 游戏））。新增 AI 功能 = 加枚举值 + 一个 `ai_*_assistant.dart`（提示词 + 解析 + 本地校验）+ 入口按钮；设置页功能行自动列出。
- `ai_reply_json.dart` -- 共享的「从回复里抠 JSON」工具，所有助手共用。
- `ai_video_acquisition_assistant.dart` + `lib/src/media/video/acquisition/` -- 「AI 下视频」（2026-09-22）：对话页里说作品名，纯函数状态机 `reduceVideoAcquisition` 决定缺什么 / 问什么 / 何时提交，AI 只做一句话 → 结构化意图补丁与多义作品选择；资源选择 / 入队 / 建订阅全是确定性代码。旧「AI 排序 / 补词」页面按钮已移除。设计见 `docs/specs/2026-09-22-ai-video-acquisition.md`。「下载执行设备」指向已配对电脑时整场对话交给电脑跑（`/api/assistant` 会话，手机只渲染与语言无关的 `VideoAcquisitionView`；对话页只认 `VideoAcquisitionSession`，端口装配只在 `app_video_acquisition_assembly.dart` 写一次），见 `docs/specs/2026-09-28-remote-ai-assistant.md`。
- `ai_media_acquisition_assistant.dart` + `lib/src/media/acquisition/` + `ai_media_acquisition_page.dart` -- 「AI 下载」（2026-09-28，浏览 › 发现的小说 / 漫画 / 游戏域搜索行的 ✨ 按钮）：AI 只把一句话变成搜索词、在已取回的候选里挑推荐；搜索与下载复用各域既有路径（发现源 → `startDiscoveryItemDownload`；Mihon 漫画 → 加入书架 + 全部未锁章节入队；LNReader 小说 → 整本下载对话框），下载由用户逐条确认。
- 漫画 OCR 大模型识别（2026-10-03，`AiFeature.mangaOcr`）：`packages/fushi_engine/lib/ocr/manga_ai_ocr_refiner.dart` + `lib/src/media/manga/ocr/manga_ai_ocr_stream.dart`。框与排版仍由本地 / 原引擎给，框里的字裁图交视觉模型重读；档位 `manga_ocr_ai_mode`（off / low_confidence / all，设备本地；空串 = 没选过，见下）。「只读低置信度」靠本地识别器新带出的 `OcrRecognition.confidence`（CTC 取吐字帧最小 softmax 概率；kha-white manga-ocr 本地模型已于 2026-10 删除），落进 manga.json 的可选 `confidence` / `ai_recognized` 字段；整卷是任务的跟随步骤 `MangaAiOcrJobFollower`（`mangaOcrJobFollower(spec)` 装配，注册表驱动：finished 立即落盘并释放 OCR 名额，剩余页任务结束后再经 `runExclusiveOnMangaJson` 按页签名 CAS 回写、按页补发更新；取消 / 同目录新任务会中止在途请求），在线直读章在 `prepareMangaStreamOcr` 一处（两段式：本地结果先交，大模型进页级顺序队列回来后同页再交），装配点 `createMangaAiOcrRefiner`。回复须过本地校验才替换，失败一律保留本地文字。**2026-10-13 用户拍板改默认**：低置信度结果默认交给 LLM——档位没选过（空串）时，用户在场的入口（漫画直读 OCR、视频图形字幕查词 / 整轨转文字，经 `prepareMangaStreamOcr` 的 `decideAiDefault`）第一次真要发送前弹 `ensureMangaAiOcrDefaultDecided` 确认一次，结果写回同一个档位键；确认前与后台路径（下载后自动 OCR、整卷任务）一律按 off、不发请求。没有分数的引擎（Lens / 系统 OCR / 旧卷）在低置信度档按 `isSuspectMangaOcrText`（乱码、文字与期望语言不符）挑块，想全送选 all。请求带上下文只为消歧：每块本地猜测 + 附近已读文字（漫画同页其它块、字幕前几条）+ 标题 + 期望语言（`MangaAiOcrContext`），字幕用 `kSubtitleAiOcrSystemPrompt`。设置入口在「设置 › 模型」（LLM / OCR / 语音转录 / 语音合成 / 模型文件），原「AI」分类降为其中的 LLM 子页。
- 硬规则：**AI 的写操作必须可回滚**（所有者 2026-10-26 拍板，取代旧写法「AI 只产出配置或在候选里排序 / 选择、产物先进草稿 / 待确认」——那从来不是所有者的规定，已删）。AI 可以直接执行操作、直接落库，不要求先进草稿或逐条审批；但每个写操作都要记账并能撤销。做不到撤销的操作（删用户磁盘文件、清扩展数据、运行未签名 / 明文 http 来源的扩展等），要么先补成可撤销（软删 / 执行前快照），要么执行前让用户确认。其余约束：未指派提供商时**不发任何 AI 请求**（2026-09-26 所有者拍板：入口可以可见，点击引导去「设置 › AI」指派，见 BUG-2694；入口仍须过 iOS 合规门与用户关掉的模块门）；AI 产物落地前仍要过本地格式校验（正则可编译、CSS 选择器白名单、候选 key 在集合内），这是防坏数据，不是审批门。AI 配置是设备本地的，不进备份/同步/Profile。AI 代办操作的设计见 `docs/specs/2026-10-26-ai-operations-agent-design.md`；早期功能扩展见 `docs/specs/2026-09-15-ai-feature-expansion.md`（其中「先进草稿」一条已被本规则取代）。

### 14. 浏览器扩展 (仓库根 `tools/browser-extension/`)

- `content.js` / `background.js` 等 -- 浏览器内查词扩展，与 app 经本地 HTTP 通信。
- 弹窗样式须与 app 内弹窗三镜像同步（popup / 扩展 content.css）。

## 关键依赖与配置

- **状态管理**：`flutter_riverpod: ^2.3.6`
- **数据库**：`drift: ">=2.33.0 <2.34.0"` + `sqlite3` 3.x（原生库由其 build hook 作为 native asset 随包；**不要**加 `sqlite3_flutter_libs`，它只配 2.x、会多塞一份 SQLite）
- **WebView**：`flutter_inappwebview: ^6.1.5`
- **音频**：`just_audio: ^0.9.31`（通过 `fushi_audio`）
- **国际化**：`slang: ^3.13.0` / `slang_flutter`，17 种语言
- **内部包**：`fushi_core` / `fushi_dictionary` / `fushi_anki` / `fushi_audio` / `fushi_platform`
- **dependency_overrides**：`flutter_inappwebview_windows` / `flutter_inappwebview_android` / `network_to_file_image` / `carousel_slider` / `fading_edge_scrollview` / `ffmpeg_kit_next_flutter`（统一 FFmpeg，`tool/ffmpeg-unified`）/ `media_kit_*` 等 vendored 本地包（见 `fushi/pubspec.yaml` 与 `docs/agent/build.md`）；`file_picker` 用 pub.dev 版（**不是** fork）

## 数据模型

数据模型全部定义在 `fushi_core`（120 张 Drift 表，schema v136），本模块仅消费。互联配对设备表 `FushiPairedPeers` 也在其中。

## 测试与质量

测试覆盖范围广泛，位于 `test/` 下，约 100+ 测试文件：

| 目录 | 覆盖范围 |
|------|----------|
| `test/database/` | 数据库 CRUD、迁移、并发、外键 |
| `test/epub/` | EPUB 解析、存储、CSS、spread map |
| `test/creator/` | 卡片字段值、频率、pitch accent |
| `test/media/audiobook/` | 全部字幕解析器、匹配算法、播放控制 |
| `test/models/` | AppModel、仓库层 |
| `test/pages/` | 页面 widget 测试 |
| `test/reader/` | 阅读器 CSS/JS/分页/选区 |
| `test/widgets/` | 共享组件 |
| `test/goldens/` | 黄金截图测试 |
| `test/i18n/` | 国际化完整性 |
| `test/utils/` | 转换器测试 |
| `test/profile/` | Profile 键测试 |
| `integration_test/` | 冒烟测试、回归测试、用户路径、阅读器词典测试 |

## Android 原生代码 (`android/`)

20 个 Java 文件，包括：
- `MainActivity.java` -- 主 Activity。
- `PopupDictFlutterActivity.kt` -- 弹窗词典 Activity（`:popup` 进程的 Flutter 弹窗，入口 `popupMain`）。
- `FloatingDictService.java` / `FloatingLyricService.java` / `BaseFloatingService.java` -- 悬浮窗服务。
- `AnkiChannelHandler.java` / `AnkiDroidHelper.java` -- AnkiDroid 集成。
- `TtsChannelHandler.java` -- TTS 通道。
- `FushiFileProvider.java` -- 文件提供者。

## 资产文件 (`assets/`)

- `assets/meta/` -- 启动图标、splash 图。
- `assets/popup/` -- 弹窗词典 HTML/JS/CSS。其中 `popup.js` 是产物：只改仓库根 `tools/popup/src/`，再跑 `node tools/browser-extension/scripts/sync-mirrors.mjs --sync-popup`（拼装 + 同步扩展镜像）；拆分前开出的分支怎么搬见 [tools/popup/README.md](../../tools/popup/README.md)。
- `assets/transforms/` -- 语言变换表 JSON（ja/en/ko/zh 等 20 种语言）。
- `assets/licenses/` -- 开源许可。

## 相关文件清单

`lib/src/` 一级目录 19 个：anki / creator / dictionary / epub / focus / lookup / media / mining / models / pages / platform / profile / reader / settings / shortcuts / startup / storage / sync / utils。

- `lib/main.dart` -- 主入口
- `lib/popup_main.dart` -- 弹窗词典入口
- `lib/creator.dart` / `lib/media.dart` / `lib/models.dart` / `lib/pages.dart` / `lib/utils.dart` -- 旧 barrel，禁止 import（见上「对外接口」）
- `lib/src/epub/` -- EPUB 处理（9 文件）
- `lib/src/reader/` -- 阅读器 JS/CSS 注入封装（17 文件）
- `lib/src/media/` -- 媒体子系统，下分 `audiobook/`（24 文件）/ `video/`（72 文件）/ `torrent/`（15 文件）/ `sources/` / `collections/` / `drag_drop/` 等
- `lib/src/sync/` -- 互联/同步/备份（94 文件）
- `lib/src/lookup/` -- 查词浮窗/galgame Hook 浮窗通道（18 文件）
- `lib/src/mining/` -- galgame/沉浸制卡（18 文件）
- `lib/src/creator/` -- 卡片创建器（47 文件）
- `lib/src/models/` -- 应用模型（18 文件）
- `lib/src/pages/implementations/` -- 页面实现（85 文件）
- `lib/src/shortcuts/` -- 全局快捷键与手柄绑定（18 文件，含 `global_navigation.dart`）
- `lib/src/utils/` -- 工具（87 文件）
- `lib/src/profile/` -- Profile 系统（4 文件）
- `lib/src/anki/` -- Anki ViewModel（3 文件）
- `i18n_src/` -- 国际化真相源（`<域>/<语言>.json`，17 语言）；`lib/i18n/` -- 生成的 `strings.g.dart`（不入库）
- 仓库根 `tools/browser-extension/` -- 浏览器扩展（content.js / background.js）

## 变更记录 (Changelog)

- 2026-05-23: 初始文档生成。
- 2026-07-21: 校准数字（表数 46/schema v50、AppModel 5149 行、页面 85、Java 20、drift 版本等），补视频/互联/torrent/galgame/浏览器扩展五大子系统入口与目录总览。
