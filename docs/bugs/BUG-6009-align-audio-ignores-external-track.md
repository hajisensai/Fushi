## BUG-6009 · 在线源自动对轴与波形截音频不认外挂音轨
- **报告**：2026-12-09（修 BUG-6008 时盘点同类调用点发现；无用户报告）
- **真实性**：⚠️ 读码推断，未真机复现。`_streamAlignAudioSource`（`fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart:5873`）只取 `controller.miningSource`（视频主流），`_fetchStreamAlignAudio` 按 `controller.currentAudioStreamIndex` 裁；而选中外挂音轨时 `currentAudioStreamIndex` 返回 null（`video_player_controller.dart` 「选中的是外挂可选音轨」分支）。结果：在线源选了外挂音轨时，自动对轴 / 波形视图截的是主流的默认音轨（另一种语言），DASH 纯视频主流则没有音轨可截。制卡、人声检测、整集音频现取都已经认 `miningAudioSource`（BUG-6008 把它们收到同一中继口径），只剩这一处。
- **[ ] ① 未修复** — 根本修法：对轴 / 波形的流音频来源也走 `currentVideoStreamSubtitleAudio(miningSource:, miningAudioSource:)` 这一个选源函数（外挂音轨优先、只有一条音轨不 `-map`），缓存键带上 `ext` / 轨号；不在本次反馈修复范围内（涉及对轴缓存键与 OSD 流程）。
- **[ ] ② 未加自动化测试** — 随修复：源码守卫断言 `_streamAlignAudioSource` 经同一选源函数，选外挂音轨时不带 `-map`。
- **备注**：
