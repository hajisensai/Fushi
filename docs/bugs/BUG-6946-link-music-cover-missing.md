## BUG-6946 · 关系网与「同一作品」里的歌曲、专辑不显示封面
- **报告**：2026-12-31（录 3.5.0 视频时发现）
- **真实性**：✅ 真 bug。`resolveMediaLinkEntry` 已取到专辑封面路径，但 `fushi/lib/src/pages/implementations/work_network_page.dart` 与 `fushi/lib/src/media/links/media_links_section.dart` 的 `_cover` 都拿 `mediaKindOfLinkKind` 是否为空当「有没有封面」的判据；专辑 / 曲目不在 `MediaKind` 里，恒为空，于是一律画占位图。
- **[x] ① 已修复** — 本机封面统一由 `mediaLinkLocalCoverImage` 只看封面路径给出，两处共用。
- **[x] ② 已加自动化测试** — `fushi/test/media/links/media_link_entries_cover_test.dart` 覆盖有封面的专辑与没有封面的曲目。
