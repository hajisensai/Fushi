## BUG-6806 · 更新视频场景被当成离屏跑
- **报告**：2026-12-24（准备下一期更新视频时检查录屏装置发现）
- **真实性**：✅ 真 bug（沿代码路径确认，未在旧代码上实录复现）。`f373cdd270e`（11-30，官网全貌改离屏）在 `fushi/tool/site_previews/record_site_previews.ps1` 里手写了要录屏的名单 `$recordScenes = @('video', 'manga', 'gal', 'audiobook', 'selftest')`，更新视频分支的 `uv-*` 场景不在里面；两条分支 12-06 合流后，`-Only uv-…` 一律走离屏分支（窗口停在 -32000），而录屏件用桌面复制（ddagrab）按窗口坐标取屏，录不到窗口。缺的机制：场景名单在脚本、测试、分镜三处各写一份，没有登记源，也没有守卫；写错场景名还会静默什么都不录。
- **[x] ① 已修复** — 场景收成登记文件 `fushi/tool/site_previews/scenes.json`，脚本据它决定录不录屏、要不要书库，未登记的名字直接拒跑。录屏改为按窗口句柄（ffmpeg `gfxcapture`），窗口经 `FUSHI_TEST_CLOAKED` 在屏内隐形（`fushi/windows/runner/startup_reveal_policy.h` 的 `ShouldKeepTestWindowCloaked`），不再依赖窗口露在桌面上。
- **[x] ② 已加自动化测试** — `fushi/test/build/update_video_rig_guard_test.dart`（登记 ↔ 测试派发 ↔ 分镜一致、脚本从登记取名单、不录桌面）；`fushi/windows/runner/tests/startup_reveal_policy_test.cpp`（隐形只对测试窗生效，用户启动永远不会卡在隐形）。
- **备注**：停在屏外或只露一条边都不行，DWM 会裁掉屏外的 swapchain，录到黑帧（2026-12-24 用 3.4.x 真 app 实测）；屏内隐形窗口能录到完整 2880×1620（独立动画小窗实测；真 app 的 `selftest`、`video` 场景实录 2560×1440 并走完后期与合成）。装置说明见 `docs/agent/release-video.md`。
