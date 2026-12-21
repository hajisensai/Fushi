## BUG-6283 · 删字体文件只看当前这份目录，别的配置还引用的文件被删
- **报告**：2026-12-16（审查 BUG-6282 时发现）
- **真实性**：✅ 真 bug。`<appDirectory>/custom_fonts` 是所有配置共用的一个目录，字体目录随配置走（`profile_settings` 快照、作品级组合）。`deleteCustomFontFileIfUnreferenced`（`fushi/lib/src/pages/implementations/custom_fonts_page.dart:254`，旧行号）只查删除后的当前目录 `rows`，且按字符串相等比路径：配置 A 删一款字体，配置 B 还挂着的同一文件被删 → B 的字体库「无法加载此字体」、阅读器回落到下一款字体。
- **[x] ① 已修复** — 新增 `customFontFileReferencedElsewhere`：live 偏好的生效值与全局值（经 PrefsCore）+ 非激活配置快照里的字体路径行（`profileSettingValuesOf`，含存量 `reader` category，经 `FushiDatabase.localPrefValue` 换成本机路径）都没引用才删；路径按 `p.equals` 比较。激活配置的快照是切走时才刷新的旧副本，不算引用。页面与控制通道共用。
- **[x] ② 已加自动化测试** — `fushi/test/reader/custom_font_catalog_stored_paths_test.dart`（别的配置快照引用的文件保留、只有激活配置旧快照引用的文件真删；路径按值比较）。
- **备注**：
