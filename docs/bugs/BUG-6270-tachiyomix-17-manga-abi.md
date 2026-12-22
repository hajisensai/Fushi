## BUG-6270 · keiyoushi 漫画源全部报 `SManga$ContentRating`：宿主缺 tachiyomix 1.7 ABI
- **报告**：2026-12-17（用户转来的第三方报告：Linux flatpak `3.4.2-debug.38218`，keiyoushi 仓库的 SoraRaw、Rawkuma 打开即报 `eu/kanade/tachiyomi/source/model/SManga$ContentRating`，登录后仍然一样）
- **真实性**：✅ 真 bug。用已安装的桌面 sidecar 运行时 + `tachiyomi-ja.rawkuma-v1.6.44.apk` 经 `tool/mihon/verify_desktop_extension_e2e.ps1` 复现：HTTP 500 `NoClassDefFoundError: eu/kanade/tachiyomi/source/model/SManga$ContentRating`（`keiyoushi.source.Generated.getPopularManga`）。根因 `third_party/m_extension_server/upstream_src/server/src/main/kotlin/eu/kanade/tachiyomi/source/model/SManga.kt:8`（桌面宿主的模型停在 extensions-lib 1.4 / tachiyomix 1.6）与 `fushi/android/app/build.gradle:12`（Android 宿主钉的 Mihon commit 早于 1.7）。
- **[x] ① 已修复** — 两个宿主都提供 tachiyomix 1.7 ∪ 1.6 ∪ 1.4 的并集 ABI（见下）。
- **[x] ② 已加自动化测试** — sidecar `MangaExtensionAbiTest`（真实 APK 引用表逐条解析）、`TachiyomiXCompatibilityTest` 新增 5 例、`HostDetailsMergeTest`（漫画 + 视频）、`AnimeBridgeMetadataTest`；Android `AppInfoAbiTest.maxContentRatingMatchesTachiyomix17Descriptor`；Dart 守卫 `mihon_desktop_host_abi_parity_test`（两端钉同一个 Mihon commit）、`mihon_host_reader_image_formats_guard_test`、`mihon_host_abi_keep_guard_test` / `mihon_host_app_info_guard_test` / `mihon_detail_identity_test`（两端不许在共用文件外另写详情合并）/ `mihon_vendored_server_guard_test`（sidecar 只在共用文件里把 wire 条目还原成模型）扩充。
- **备注**：SoraRaw 修好后会走到 `CLOUDFLARE_CHALLENGE_REQUIRED`，那是正常的站点验证，需要在 app 里点「登录」过一次网页验证。

### 根因

keiyoushi 在 2026-12-15 把全部扩展迁到新的 `keiyoushi.source` 内核，编译目标是 Mihon 的 tachiyomix 1.7 source-api（mihonapp/mihon#4411），但 `extensionLib` 仍标 1.6，所以安装闸照常放行。内核在运行时按 `AppSupport` 反射探测宿主能力，可 JVM / ART 链接一个**引用了缺失类型**的类时照样失败：只要宿主没有 `SManga$ContentRating`、`SChapter$Thumbnail`、`SManga.setGenres(List)`、`Page(String,String,String)` 等，`Generated` 类一加载就 `NoClassDefFoundError` / `NoSuchMethodError`，与登录无关。

- 桌面：sidecar 的 `eu.kanade.tachiyomi.source.*` 来自 vendored M-Extension-Server 上游，是 1.4 形状。
- Android：`prepareMihonSourceApi` 钉在 1.7 之前的 Mihon commit。

### 修法

- 桌面 sidecar overlay 换上 Mihon `2e4a8e036c` 的 `SManga` / `SMangaImpl` / `SChapter` / `SChapterImpl` / `Page` / `SMangaUpdate` / `ResolvableSource`，并保留宿主自己的旧成员（`Page.number`、状态回调等），做成并集。1.7 的 `Source.language` 与 `HttpSource.musicRequest` 不抄：扩展只覆写、从不经宿主调用（1731 个 APK 逐个核过），Fushi 自己也不读。
- `MihonInvoker` 从构建补丁移进 overlay：`manga()` / `chapters()` 回调式更新；页号按列表位置而不是 `Page.index`（1.7 的页不再带 index，读它会抛）；`MihonImageProxy.register` 收 `position`。
- `MihonMetadataCache` 改成存整份快照：1.7 不过线的字段（genres 列表、contentRating、trackers、章节 number / scanlators 等）在无状态桥上来回不丢；旧 wire 字段被改过时不回填过期的派生值。
- 详情增量合并抽成两端共用的 `HostDetailsMerge.kt`（Android 构建拷入），漫画与视频各一个，非 wire 字段按「增量有值才覆盖」合并。
- 同类问题（按类修）：视频一侧同样丢字段。Android 的视频详情合并只抄 9 个 wire 字段，把 lib 17 的 `memo`、lib 16 的 `background_url` / `fetch_type` / `season_number` 丢了，接着拉集数的源拿到的是空 memo；桌面视频一侧完全无状态，这些字段与集数的 `fillermark` / `summary` / `preview_url` / `memo` 每次调用都是空的。现在两端共用视频合并，`MihonMetadataCache` 也存视频与集数快照；桌面的 wire → 模型转换收进唯一的 `WireEntries.kt`（取流路径 `DalvikHandler.loadEpisodeVideos` 以前自己另抄一份，补不回缓存）。
- `AppInfo`：两端 `getSupportedImageMimeTypes` 共用 `HostReaderImageFormats`（与 Dart 阅读器能解的格式对齐守卫），新增 `getMaxContentRating() = Adults`（Fushi 无分级过滤）。
- Android：Mihon pin 升到 `2e4a8e036cf08228d837c6276b45acd22b894ea3`，`MihonChannelHandler` 用回调式更新与按位置的页号。
- 新工具 `tool/mihon/extract_extension_abi_refs.py`：只读 dex / class 表，从 APK 或宿主 jar 抽出 `eu/kanade/tachiyomi/*` 的类与成员引用，生成 `manga-extension-abi-refs.txt`（1731 个 keiyoushi APK ∪ develop 宿主 jar 的公开类与成员，旧扩展的链接面不丢）。类引用（父类、实现的接口、强转目标）与「经扩展自己的类调到的继承成员」也算：缺了同样让扩展加载失败。单测 `extract_extension_abi_refs_test.py` 由 `ci-config-gate.yml` 跑。

- 卸载扩展实例时按源清缓存：`MExtensionServerLoader.LoadedExtension.close` 原来只挑漫画 `Source`，缓存开始存视频快照后视频源会被漏掉（快照连同扩展的类加载器一直留着），改为所有源都清。
- 「清数据」不残留 memo：`/source-data/clear` 自 BUG-5713 起不加载扩展、不碰缓存，但桌面宿主 `DesktopMihonRuntime.clearSourceData` 随后总会退掉 sidecar 进程，快照随进程消失；Android `clearSourceData` 先 `loader.invalidate`，条目缓存挂在扩展实例上一起丢弃。所以不另加按 sourceId 的清理入口，由 `mihon_vendored_server_guard_test` 守住「清完必退进程」。

### 验证

- sidecar `:server:test`：31 个测试类 / 142 例全绿；修复前的 develop jar 上 `MangaExtensionAbiTest` 报缺 35 项。
- 新运行时 e2e：Rawkuma（热门 24 / 搜索 1 / 111 章 / 16 页 / JPEG）、MangaDex（JPEG）、WeebCentral（PNG）、AsuraScans（WebP）全通；SoraRaw 越过崩溃，停在 Cloudflare 验证。
- Android 构建本机未跑（内存余量不够），交 PR CI。
