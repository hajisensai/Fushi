## BUG-6977 · KiriKiri 游戏内查词弹卡后，台词只亮点中的一个字
- **报告**：2026-12-31（用户：反馈 KV0dysdvSo / 2DKJm2jxrA / 2vpzDV2ozV / jRNpR5cMEP，GitHub issue #6012）
- **真实性**：✅ 真 bug。卡片改走直连窗口后，宿主 `fushi/windows/runner/voice_hook_reader.cpp` 的 `HandleLookupPresent` 投一张**收卡帧**来撤旧位图，再补一张只带高亮区间的帧。KiriKiri 侧把收卡帧当真（`kirikiri_adapter.inc` 的 `fushiLookupDismissNow → fushiLookupClearHover`），清掉了命中的那一行；补来的高亮帧因此没有字形可画，静默跳过。鼠标随后一动又重报悬停命中，画回单字，还让那张高亮帧过不了序号闸。BUG-2114 只去掉了「卡片层可见」那道门，没有动这条清理路径。另外，被查整词与悬停命中共用一份状态：即使画上了，鼠标离开台词或在词内换一个字也会缩回单字；整词用图像坐标、单字用图层坐标，底图有偏移的游戏里两者错位。
- **[x] ① 已修复** — 新增独立的 `kLookupFrameDirectSurface` 帧：收旧位图层、保留这笔查词，并在同一帧里带上整词区间；宿主不再用收卡帧代替，Dart 也不再补第二张帧。KiriKiri 的被查整词改为独立状态（所在行、区间、坐标），收卡或下一次点击才结束；悬停词外的字时画那个字，其余时候画整词。通用呈现器同样识别新帧。
- **[x] ② 已加自动化测试** — `fushi/test/lookup/kirikiri_term_highlight_test.dart` 真执行注入脚本的 18 步高亮状态；`tests/lookup_presenter_wiring_guard_test.py` 锁「直连呈现不得投收卡帧、两个呈现器都认新帧」；`tests/lookup_ipc_contract_test.cpp` 加新帧的序号闸与标志互斥用例。
- **备注**：没有 Windows 环境，尚未在真实游戏里复验（`implemented_unverified`）。
