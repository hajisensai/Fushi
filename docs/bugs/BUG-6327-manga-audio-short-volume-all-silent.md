## BUG-6327 · 不足 12 句的漫画卷或小说章，新出的句子全失败仍替换旧音频
- **报告**：2026-12-22（审查 PR #5460 时发现）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/tts/render/tts_unvoiced.dart` 的 `ttsMostlyUnvoiced` 只在没配上的 ≥ 12 句时才成立，按声音的熔断同样要连败 12 句：短卷、或长卷里只重出几句时，这次新出的句子全部失败也照样提交，任务显示完成、旧音频被静音换掉。`manga_audio_renderer.dart` 还把纯标点气泡出的停顿算成「新配上的一句」并清零这个声音的连败，混进一句「……」就绕过「一句都没配上」。小说制作（`tts_render_runner.dart` 的 `_renderChapters`）只有熔断，同一形态。
- **[x] ① 已修复** — 新判据 `ttsNothingVoiced`（有失败、且一句真声音都没新出 → 不论句数都停）：漫画整卷经 `ttsMostlyUnvoiced`、小说制作在入库前各用这一份，抛 `TtsRenderStopped` 且不提交；纯标点的停顿不再算配上，也不清零连败。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/tts/manga_audio/manga_audio_renderer_test.dart`「不足熔断线的短卷…」（去掉 `ttsNothingVoiced`、或仍把停顿算配上，都会变红）、`test/tts/render/tts_unvoiced_test.dart`。小说侧的接线要真 ffmpeg 与缓存才能跑到，只有判据本身有单测。
- **备注**：一卷里只剩一句永远失败的句子要重出、别的都沿用时，整卷重新生成同样停下不提交；要让别的改动生效，先把这句补回、换声音或改成不读。
