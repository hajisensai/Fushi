## BUG-6287 · 切换配置或导入设置后仍查询上一份本地音频库
- **报告**：2026-12-22（反馈 Zbkt8KXeFw，GitHub #5471）
- **真实性**：✅ 真 bug。修复前 `fushi/lib/src/models/app_pref_mirrors.dart:60–64` 仅为弹窗进程的跨进程重载登记本地音频镜像。主进程替换偏好后，查询传入新配置的槽位编号，TtsChannel 却仍使用旧库。
- **[x] ① 已修复** — 主进程及弹窗进程在基础快照替换时一律重放现有绑定逻辑，包括清空旧句柄，不对作品叠加层重复绑定。
- **[x] ② 已加自动化测试** — `fushi/test/models/local_audio_binding_slots_test.dart` 使用真实 SQLite 音频库，通过两种进程的镜像登记与偏好快照重放验证同槽换库、空库和重新加载。同步更新 `prefs_single_cache_guard_test.dart` 的登记契约。
- **备注**：不改偏好存储格式与启用来源顺序。
