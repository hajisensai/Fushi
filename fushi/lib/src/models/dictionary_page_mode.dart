/// 词典页的两种模式（spec `docs/specs/2026-12-10-mdx-browse-mode.md` §7.1）：查词 / 翻阅。
///
/// 偏好「打开词典页时」按 [name] 落盘（`lookup` / `browse`，与引入枚举前的存储值相同）。
enum DictionaryPageMode { lookup, browse }
