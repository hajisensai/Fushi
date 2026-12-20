# 有声书制作：章节音频可选 Opus（「更小的文件」）设计提案

日期：2026-12-19　状态：**提案，待维护者拍板**（拍板前不写代码）。待拍事项见文末「待拍板」。

## 一句话

在制作台「生成」一步加一个「章节音频格式」选项：默认仍是 AAC 96 kbps；可选 **Opus 32 kbps**，听感与现在相同、文件约小三分之二。
只为省空间（手机、同步、备份），不为音质：TTS 声音本身是 24 kHz 单声道（Edge 声音到手已是 48 kbps MP3），现在的 AAC 96 kbps 已经把它原样保住了。

## 现状

- 每章编码参数写死在 `buildTtsChapterEncodeArgs`（`fushi/lib/src/media/audiobook/tts/studio/tts_render_encode.dart`）：
  单声道、`-c:a aac -b:a 96k`、MP4 容器、扩展名 `.m4a`。没有任何设置项。
- 每章有 sidecar `TtsChapterManifest`（同文件）：缓存键、每句时长、停顿预设、`loudnorm` 等；全部一致才算「同一章」（续跑直接沿用）。
- 响度归一化是任务选项 `normalizeLoudness`（`tts_studio_actions.dart`；制作台取上一次任务的值，`tts_series_run.dart` 整个系列沿用）；
  本机 ffmpeg 没有 `loudnorm` 时自动跳过并标 `loudnessSkipped`。
- 统一 FFmpeg（桌面 + 移动）已编进 `libopus`（`tool/ffmpeg-unified/capabilities.json`、`windows/build_ffmpeg_msys2.sh`、`mobile/verify_mobile_outputs.py`）。
- 导出 M4B（`audiobook_export_audio_plan.dart` / `tts_audiobook_export.dart`）已经认 Opus：`kAudiobookM4bCopyCodecs` 含 `opus`，
  走通用 `mp4` 封装器（`ipod` 封装器只收 `kAudiobookIpodCodecs = {aac, alac, ac3}`）；各章参数不一致时整本重编为 AAC-LC。
- 播放：Windows / Linux 走 media_kit（mpv）；安卓 just_audio（ExoPlayer）；iOS / macOS just_audio 原生 AVQueuePlayer。

## 体积估算（单声道语音）

| 格式 | 每小时 | 一卷中文网文（约 20 万字，12–14 小时） |
|---|---|---|
| AAC 96 kbps（现状） | ~43 MB | ~550 MB |
| Opus 32 kbps（提案） | ~14 MB | ~190 MB |
| Opus 96 kbps | ~43 MB | ~550 MB——体积不省、音质不升、还丢 Apple 兼容，**不提供** |

## 方案

1. **单一来源**：新增 `TtsChapterCodec`（`aac96` / `opus32`），各自给出 ffmpeg 编码参数：
   - `aac96`：`-c:a aac -b:a 96k`（与现在逐字节同参数）；
   - `opus32`：`-c:a libopus -b:a 32k -application voip`（采样率交给 ffmpeg 协商到 libopus 支持的档位）。
   `buildTtsChapterEncodeArgs` 只从它取参数，不再写死。
2. **容器与扩展名不变**：Opus 同样封进 MP4、仍叫 `.m4a`。`tts_chapter_set.dart` / `tts_render_runner.dart` / 导出 / 同步里
   写死 `.m4a` 的六七处全部不动，续跑、改名、互联同步的路径语义不变。
3. **任务选项**：`TtsStudioRenderOptions` 与持久化的任务（`tts_render_jobs.json`）加 `codec` 字段，缺省 = `aac96`（旧任务原样）；
   制作台取上一次任务的值，系列制作沿用，与 `normalizeLoudness` 同一条路。
4. **sidecar 记录格式**：`TtsChapterManifest` 加 `codec`，缺省 = `aac96`（旧 sidecar 原样解码，版本号不变）。
   是否参与「同一章」判断见待拍板 ②。
5. **能力门**：与 `loudnorm` 同法探测本机 ffmpeg 的编码器列表（`ffmpegEncodersListHas(encoders, 'libopus')`）；
   没有 `libopus`（Linux 系统 ffmpeg、用户指定的外部 ffmpeg）时选项置灰并说明原因，任务按 `aac96` 编。
6. **导出**：不改也能用（Opus 章原样拷进通用 MP4 的 `.m4b`；混合格式整本重编 AAC）。另加「Apple 兼容（AAC）」导出开关
   强制走已有的重编码路径，见待拍板 ③。
7. **界面**：制作台「生成」一步，响度开关旁加一行单选 `adaptiveSegmentedButton`（M3E / Cupertino 两套都走公共组件）：
   「标准（AAC）」/「更小（Opus）」，副标题写一句体积与兼容性；i18n 新 key 走 `i18n_sync.dart --add`。
8. **漫画配音**（`manga_audio_render_plan.dart` 的 `.m4a`）不在本提案范围，维持 AAC。

## 风险与必须先验的事

- **Apple 端播放（最大风险）**：iOS / macOS 的 AVQueuePlayer 能否播 MP4 里的 Opus 没有把握，必须真机验证（iPhone + Mac 各一次）。
  验不过则 Apple 端不提供该选项；别的设备做好、经互联同步到 Apple 端的 Opus 书需要处理，见待拍板 ③。
- **安卓**：ExoPlayer 支持 MP4 里的 Opus，仍需真机播一次（含拖动进度与倍速）。
- **章节标记与字幕时间轴**：时长取自 sidecar 的逐句时长与停顿，不依赖编码器；Opus 有 312 样本的编码延迟（pre-skip），
  MP4 里由 edit list 抵消，需在导出的 `.m4b` 上核对 cue 对齐（三端各看一章首尾）。
- **二次有损**：把现有 AAC 章转成 Opus 是二次有损，所以无论 ② 选哪个，都不做「AAC 成品直接转 Opus」，只从逐句音频重新编码。

## 测试计划

- 单元：两种 codec 的编码参数；`TtsChapterManifest` 新旧 sidecar 编解码往返；任务 JSON 缺字段 = `aac96`；
  导出计划在「全 Opus」「AAC + Opus 混合」「Apple 兼容开关」三种输入下的决定；无 `libopus` 时选项不可用。
- 集成：Windows itest 生成两章 Opus、续跑不重编、导出 `.m4b` 后用 ffprobe 核对编码与章节；Android / iOS 真机播放（见上）。

## 待拍板

| # | 问题 | 选项 | 建议 |
|---|---|---|---|
| ① | 要不要这个选项 | 做 / 不做 / 以后 | 做：纯省空间、默认不变、对现有书零影响 |
| ② | 切换格式后，已做好的章算不算过期 | (a) 算过期：`codec` 参与「同一章」判断，再做会重编（逐句缓存被淘汰时要重新合成，付费声音有成本）；(b) 不算：`codec` 只记录不比较，只影响之后新做的章，一本书可混合两种格式 | (b)：切换不该悄悄触发重新合成；播放与导出都已支持混合 |
| ③ | Apple 端 | (a) 导出加「Apple 兼容（AAC）」开关，Apple 端真机验不过就在 Apple 端隐藏选项、同步到 Apple 端的 Opus 书提示用户在原设备导出 AAC 版；(b) 先只做真机验证，结果出来再定 | (a)，但先跑完真机验证再动 Apple 相关部分 |

拍板后按选定方案一个 PR 做完（编码参数 + 任务字段 + sidecar + 能力门 + 制作台选项 + 导出开关 + 测试），不拆补丁版。
