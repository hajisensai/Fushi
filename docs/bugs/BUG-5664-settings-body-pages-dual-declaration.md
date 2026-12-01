## BUG-5664 · settings-body-pages-dual-declaration
- **报告**：2026-12-01（架构审计 2026-11-28 ui-design-system / settings-body-escape-hatch-dual-declaration；方案 O3）
- **真实性**：✅ 真问题。走 `SettingsDestination.body` 逃生口的设置页，正文是自绘 widget，设置项不在 schema 树里；控制通道只能在 `fushi/lib/src/ops/ctl_settings_body_*.dart` 里照着页面再声明一遍（`ctl_settings_body_items.dart` 的 `CtlBodyPage`），设置搜索 / 伴屏看不见这些行，页面改一个选项控制通道那份不会跟着改。
- **[ ] ① 未修复（部分）** — 架构重构 O3 第一段（分支 `arch/settings-single-decl`）的实际进度，按三类如实记：
  - **已单一声明**（设置页 / 搜索 / 控制通道 / 伴屏同源，没有第二份）：Jellyfin 两枚开关成为 schema 行；应用图标子页改为 schema 子页（图标行自带 `cliValue`，「能否自定义」是 `app_icon_apply.dart` 的单一判据 `appIconCustomSupported`，网格、组尾说明、控制通道共用）；默认内容语言 `appearance.content_language`、查词输入法语言 `lookup.ime_language` 两行的值声明在行本身（`SettingsNavigationItem.cliValue`，选择器回调与 `write` 调同一个写入函数；旧键 `*.cli.value` 经 `settings_index.dart` 的 `kSettingsIndexKeyAliases` 解析到同一行）；杂项页（misc）的逃生口删除。
  - **对话框 / 独立编辑页里的操作 → 拥有者行的流程入口**（`fushi/lib/src/ops/settings_flow_ops.dart`，面包屑 / 可见性从拥有者派生）：发现新版本对话框、同步差异「应用」、音频来源对话框、播放页着色器视图、浏览器扩展安装助手、条目级内容语言与输入法检查、自定义主题编辑页、词典样式可视化规则、字体库、Plex PIN 登录、应用图标「自定义」。这些不是设置行，界面在对话框 / 编辑器里；其中带值读写的（着色器档位、mpv 着色器目录、字体用途链）在棘轮白名单里显式登记。
  - **未迁（界面、搜索、控制通道仍是三处分开的声明）**：以下页仍是 `SettingsDestination.body` 整页逃生口 + 手工 `bodySearchEntries` + 流程入口（或 `CtlBodyPage`）三份，只是控制通道那份从 `ctl_settings_body_*` 换成了挂在拥有者下的流程入口，**并未单一声明**：
    - 存储页：`settings_schema_storage.dart` 的 `body: StorageUsageView` + 4 条 `bodySearchEntries` ↔ `ops/settings_flow_ops_storage.dart`（`storage.cli.*`，挂在分类上）。
    - 媒体追踪页：`settings_schema_tracking.dart` 的 `body: MediaTrackingSettingsBody` + 2 条 `bodySearchEntries` ↔ `ops/settings_flow_ops_media_tracking.dart`。
    - 在线服务的记录列表页：发现来源 / OPDS / AList / Audiobookshelf（`settings_schema_services.dart` 的 `body:`）↔ `settings_flow_ops_discovery.dart`；Plex（`body: PlexConfigWidget`）↔ `plexAccountSignInFlowOps`。
    - 仍带 `CtlBodyPage` 的 5 个文件（设置行被正文 widget 手画、控制通道另声明一遍）：`ctl_settings_body_anki.dart` ↔ `AnkiSettingsBody`；`ctl_settings_body_anki_sync.dart` ↔ `anki_sync_client_section.dart`；`ctl_settings_body_downloads.dart` ↔ `torrent_settings_section.dart`；`ctl_settings_body_music_effects.dart` ↔ `music_audio_effects_page.dart`；`ctl_settings_body_video_providers.dart` ↔ `video_external_provider_settings_section.dart` / `bt_site_settings_section.dart`。
    - 其余 `body:` 逃生口页（AI、制卡、下载、漫画、漫画 OCR、模型、音乐、档案、快捷键、浏览器、BT 站点）——全量清单以棘轮 `_schemaBodyPages` / `_destinationBodyArgs` 为准。

  **迁移的结构缺口**（为什么存储 / 追踪 / 服务页不能照搬「一个 `SettingsCustomItem`」）：一个 `SettingsCustomItem` 只带一份 `cliValue` 或 `cliList` 和一组搜索标题，而存储页一页就有 3 个记录列表 + 1 个动作 + 4 个搜索落点；这些正文自带多张分组卡（`AdaptiveSettingsSection`），塞进 schema 分组会卡套卡。根本做法是把正文按分组拆成多个 schema 行（每个分组一个带 `rowsBuilder` 的自绘行，列表操作挂在该行的 `cliList` 上，搜索落点就是行本身），删 `body:` / `bodySearchEntries` / 对应流程入口，每页都是用户可见的排版变化，要逐页做 + 真机 / 模拟器复核。

  迁完一页：删该页的 `body:` / `bodySearchEntries` 与对应流程入口 / `ctl_settings_body_<页>.dart`，收紧棘轮清单；全部迁完删 `CtlBodyPage` / `buildCtlBodyPages` 与 `buildSettingsIndex` / `CompanionSettingsService` 的 `bodyPages` 参数。控制通道 id（wire）一律原样保留（改了键的进 `kSettingsIndexKeyAliases`）。
- **[x] ② 已加自动化测试** — `fushi/test/settings/settings_single_declaration_ratchet_test.dart`：不看文件名、不看字面写法——运行期遍历整棵 schema（含子页）收集带 `body` / `bodySearchEntries` 的页、`buildCtlBodyPages()` 的页与条目数、流程入口登记表（拥有者 → 条目 id）与流程入口里的 `cliValue`（白名单）；结构上统计 lib/ 全部 `CtlBodyPage(` 构造点与以 `SettingsDestination(` 实参身份出现的 `body:` / `bodySearchEntries:`（含 schema 树外独立推入的页）；另有 settings/ 之外手搭 `AdaptiveSettingsSection` 的文件清单。全部与现状**相等**（只减不增）。
- **备注**：`settings/` 之外手搭 `AdaptiveSettingsSection` 的 72 个文件里不少是对话框 / 导入面板（不是设置页），收编时逐个判断哪些是设置页。
