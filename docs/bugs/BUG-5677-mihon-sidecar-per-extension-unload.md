## BUG-5677 · Mihon 侧车卸载单个扩展仍要整体重启侧车（架构 M3 sidecar-session-state 第②步未做）
- **报告**：2026-12-01（架构重构 M3 内部发现，非用户报告）
- **真实性**：✅ 真 · 设计缺口：`fushi/lib/src/media/manga/mihon/desktop_mihon_runtime.dart` 的 `invalidateExtensions`（~:468）与 `clearSourceData`（~:461）都走 `_restart()`——卸载 / 更新一个扩展就整体重启侧车，所有源的内存 cookie jar、已解析页图引用（stale page ref）一起作废。侧车会话已收成单一 `_SidecarSession`（M3 sidecar-session-state 第①步），但审计方案第②步「侧车支持按扩展卸载、宿主不重启」要改侧车协议（新增 /unload 端点，跨 Kotlin 侧车 + Dart 宿主），本批未做。另：`manga_download_service` 在侧车重启后不重新解析过期页引用，未核实，一并在此评估。
- **[ ] ① 未修复** — 方案：侧车加按包名卸载端点，`invalidateExtensions` 走它；只有协议不支持（旧侧车）时才整体重启。
- **[ ] ② 未加自动化测试** — 计划：`desktop_mihon_runtime` 单测：卸载一个扩展后另一个源的 page ref 仍可取图、cookie 不丢。
- **备注**：
