## BUG-5819 · b3-integration-stale-guards
- **报告**：2026-12-03（D2-app 代理：在 `integration/batch3` 尖端 + D2-app 改动上跑定向测试时发现）
- **真实性**：✅ 真红，两台机器复跑都红（dist_test 判 real red），红的条目全在 D2-app 没碰过的文件 / 键族上，是 `integration/batch3` 别的流合入后守卫没跟上：
  - `fushi/test/prefs/state_pref_family_disposition_guard_test.dart:61`：去向表 `packages/fushi_core/lib/src/database/migrations/v183/state_family_dispositions.dart:78` 起还列着已退役的 `srt_book_audio_missing_dismissed_` / `srt_book_detached_audio_paths_`（I1）、`video_duration_ms_` / `video_remote_completed(_at)_` / `video_remote_position(_at)_`（H1 / F5b）。
  - `fushi/test/models/preference_keys_guard_test.dart:310`：抽查的动态键族 `video_duration_ms_*` 已随 H1 搬表从 lib 里消失。（已修：第 3 批集成合 PR #4842 后换成同写法的 `gal_mining_overrides::*`——前缀常量 + 跨文件调用的顶层键构造函数——并补上注释里说了却没抽查的插值字面量 `media_source_secret_*`。）
  - `fushi/test/storage/scratch_root_guard_test.dart:127`：专属临时根调用点多出 `packages/fushi_server/lib/src/server_database_host_context.dart`（未登记）。
  - `fushi/test/storage/storage_area_derivation_guard_test.dart:948`：`fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart:6359` 手拼 `fushi_remote_graphic_…` 比只减清单多 1 处。
- **[ ] ① 未修复** — 归各自的流（I1 / H1 / D2-server / 字幕）在 `integration/batch3` 上修；整批对 `develop` 开 PR 前必须清零。
- **[ ] ② 未加自动化测试** — 守卫本身就是自动化测试，修复后转绿即可。
- **备注**：D2-app（PR arch/b3-d2-app）把动态键族下限从 17 调到 12（现值 16 的八成；减少的一部分来自删 rebaser，一部分来自 H1 搬表），没改上述任何去向 / 登记。
