## BUG-6247 · 自动播放测试把验证时序用的提示音送到真实输出设备
- **报告**：2026-12-21（反馈 debvEIv23o，运行测试时重复响）
- **真实性**：✅ 真 bug。修前 fushi/integration_test/srs_rate_next_frame_itest.dart:114,193–205 和 srs_review_reveal_os_focus_itest.dart:196,228 各自合成 440 Hz 正弦并作为卡面的自动播放音频。local_audio_cache_recovery_itest.dart:45 和 video_lua_subtitle_mirror_itest.dart:182 等只要求解码或计时的路径同样用了音调。fushi/test/media/video/video_audio_output_recovery_test.dart:327 在切换真实设备时只靠播放器音量屏蔽音调。
- **[x] ① 已修复** — 真实播放时序用例共享数字静音 WAV，保留各自采样率、帧数与播放器链路。FFmpeg 素材改用等长静音音轨，不依赖播放器音量或系统静音。
- **[x] ② 已加自动化测试** — fushi/test/media/silent_playback_wav_test.dart 校验三种时长和采样率对应的 RIFF / PCM 结构及所有样本。
- **备注**：反馈未提供具体测试名，不能确认是哪一次播放。Windows 串流默认验收窗口与音轨，要求真实非零能量的独立采集用例须显式传入 -DartDefine FUSHI_CAPTURE_SPIKE_AUDIBLE=true；离线分析仍保留信号。
