/// 词典页的两种模式（spec `docs/specs/2026-12-10-mdx-browse-mode.md` §7.1）：查词 / 翻阅。
///
/// 偏好「打开词典页时」按 [name] 落盘（`lookup` / `browse`，与引入枚举前的存储值相同）。
enum DictionaryPageMode { lookup, browse }

/// 词典翻阅（MDX 翻阅 UI 与启动期后台补建 `headwords.index`）功能开关。
///
/// 暂时隐藏：翻阅功能体验与后台建索引性能问题待重做后再开放；关闭时隐藏所有 UI 入口与
/// 设置项，并不再在启动期补建键表或在查词后拉取翻阅桥候选。
const bool kDictBrowseFeatureEnabled = false;
