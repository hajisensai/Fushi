// 词典翻阅功能开关：app 与无头服务端共用 engine 里的那一个（启动期补建键表两个宿主都按它）。
export 'package:fushi_engine/dictionary/dictionary_startup_backfill.dart'
    show kDictBrowseFeatureEnabled;

/// 词典页的两种模式（spec `docs/specs/2026-12-10-mdx-browse-mode.md` §7.1）：查词 / 翻阅。
///
/// 偏好「打开词典页时」按 [name] 落盘（`lookup` / `browse`，与引入枚举前的存储值相同）。
enum DictionaryPageMode { lookup, browse }
