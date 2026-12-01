## BUG-5664 · settings-body-pages-dual-declaration
- **报告**：2026-12-01（架构审计 2026-11-28 ui-design-system / settings-body-escape-hatch-dual-declaration；方案 O3）
- **真实性**：✅ 真问题。走 `SettingsDestination.body` 逃生口的设置页，正文是自绘 widget，设置项不在 schema 树里；控制通道只能在 `fushi/lib/src/ops/ctl_settings_body_*.dart` 里照着页面再声明一遍（`ctl_settings_body_items.dart` 的 `CtlBodyPage`），设置搜索 / 伴屏看不见这些行，页面改一个选项控制通道那份不会跟着改。
- **[ ] ① 未修复（部分）** — 架构重构 O3 第一段（分支 `arch/settings-single-decl`）已迁完：发现新版本对话框、同步差异「应用」、音频来源对话框、播放页着色器视图、浏览器扩展安装助手、内容语言选择器、自定义主题编辑页、词典样式可视化规则、字体库、Jellyfin（两枚开关成为 schema 行）、Plex PIN 登录、应用图标（子页改为 schema 子页）、发现来源 / OPDS / AList / Audiobookshelf 编辑页、存储页、媒体追踪页。对话框 / 独立编辑页里的操作登记成打开它的那一行的流程入口，正文是数据视图的分类（存储、追踪）的操作登记成该分类的流程入口（操作层 `fushi/lib/src/ops/settings_flow_ops.dart`，面包屑与可见性从拥有者派生，不再手抄；设置 schema 不 import 执行体）；能画成行的值直接成为 schema 行。剩余 5 个文件里是**设置行**（开关、数值、文本、选择）被正文 widget 手画、控制通道另声明一遍，要把对应正文拆成 schema 行（每页都是用户可见的排版变化，要逐页做 + 真机 / 模拟器复核）：
  - `ctl_settings_body_anki.dart` ↔ `pages/implementations/anki_settings_page.dart`（`AnkiSettingsBody`）
  - `ctl_settings_body_anki_sync.dart` ↔ `anki/sync_client/anki_sync_client_section.dart`
  - `ctl_settings_body_downloads.dart` ↔ `torrent_settings_section.dart`
  - `ctl_settings_body_music_effects.dart` ↔ `music/music_audio_effects_page.dart`
  - `ctl_settings_body_video_providers.dart` ↔ `video_external_provider_settings_section.dart` / `bt_site_settings_section.dart`

  迁完一页：删对应 `ctl_settings_body_<页>.dart` 与该页的 `body:` / `bodySearchEntries`，收紧棘轮清单；全部迁完删 `CtlBodyPage` / `buildCtlBodyPages` 与 `buildSettingsIndex` / `CompanionSettingsService` 的 `bodyPages` 参数。控制通道 id（wire）一律原样保留。
- **[x] ② 已加自动化测试** — `fushi/test/settings/settings_single_declaration_ratchet_test.dart`：`ctl_settings_body_*.dart` 文件集、`SettingsDestination.body` 逃生口、`bodySearchEntries`、settings/ 之外手搭 `AdaptiveSettingsSection` 的文件四张清单与现状必须相等（只减不增）。
- **备注**：`settings/` 之外手搭 `AdaptiveSettingsSection` 的 72 个文件里不少是对话框 / 导入面板（不是设置页），收编时逐个判断哪些是设置页。
