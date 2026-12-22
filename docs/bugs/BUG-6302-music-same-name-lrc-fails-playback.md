## BUG-6302 · 歌曲旁边有同名 lrc 就报「Can not open external file」、播放失败
- **报告**：2026-12-22（反馈 cohf4zEAoF）
- **真实性**：✅ 真 bug。libmpv 的 `sub-auto` / `cover-art-auto` 默认 `exact`，打开歌曲时自动把同名 `.lrc` / 封面当外部轨加载；反馈里的 lrc 开头两行是 JSON，FFmpeg 认不出，mpv 打一行 error 级 `Can not open external file …`，media_kit 把它送进错误流（`ci/patches/hosted/media_kit-1.2.6/lib/src/player/native/player/real.dart` 的 `cplayer` 分支），音乐后端 `_onError` 当成这首歌播放失败。视频页与卡拉 OK 页各自设过 `sub-auto=no`，音乐后端漏了；桌面端的有声书 / 试听 / 朗读走 just_audio_media_kit，同一条错误会让整个加载失败。
- **[x] ① 已修复** — media_kit 补丁在建播放器时统一写 `sub-auto=no`、`cover-art-auto=no`。Fushi 里外部字幕、音轨、画面都是显式 `sub-add` / `audio-add` / `video-add`，没有任何播放器依赖自动加载；放在这里，第三方包建的实例也盖住，不用每个后端各写一遍。
- **[x] ② 已加自动化测试** — `fushi/test/third_party/media_kit_sidecar_autoload_test.dart`（真 libmpv：旁边放 JSON 开头的 lrc 和坏 jpg，错误流为空、照常播完；另有补丁内容守卫）。
- **备注**：盘点过全仓建 mpv 播放器的地方：音乐后端、just_audio_media_kit（有声书、句子音频、TTS 试听、漫画配音、录音回放等）、视频页、歌词页 MV 背景、卡拉 OK / MV 页、复习卡视频片段、反馈视频页，全部经 media_kit 的同一个初始化。改补丁后已有 worktree 要重跑 `bash ci/apply-patches.sh`。
