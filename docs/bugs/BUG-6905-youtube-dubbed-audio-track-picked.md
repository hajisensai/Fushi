## BUG-6905 · 多语言配音的 YouTube 视频时而进到配音音轨
- **报告**：2026-12-24（应用内反馈 `dP4CaMsjHC`，Windows 3.4.2-debug.39544：英文原片「有时候进去默认日语音轨」「变为日语很难再变回英语」）
- **真实性**：✅ 真 bug（沿代码与依赖源码确认，未联网复现）。`packages/fushi_engine/lib/media/video/youtube_source_resolver.dart:1286,1344,1633`（修复前）用 youtube_explode 的 `withHighestBitrate()`。它并非只看码率：`youtube_explode_dart-2.5.3/lib/src/videos/streams/mixins/stream_info.dart:48-60` 先筛 `audioIsDefault`，但那是 YouTube 给这次请求挑的默认语言，不等于原声。访客身份可用后一直复用（`YoutubeVisitorIdentities`），所以拿到配音后很难变回。没有任何音轨标默认时还会对空列表取 `.first` 抛错。
- **[x] ① 已修复** — `pickYoutubeAudioStream`：先取标明原声的（直链 `xtags` 的 `acont=original`，没有该标记时看显示名里的 original），再取标默认 / 无音轨信息的，最后才取全部；同组取最高码率。视频播放、音乐 / 制卡、画质菜单三处共用。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/youtube_audio_track_pick_test.dart`（含禁止直接 `audioOnly.withHighestBitrate` 的源码守卫）。
- **备注**：只修默认选择；在播放器里切换音轨语言是新增功能，另行拍板。制卡优先用的 muxed 流没有音轨信息，无法判断是否原声。已缓存的直链（`youtube_stream_cache`）过期前仍是旧选择。
