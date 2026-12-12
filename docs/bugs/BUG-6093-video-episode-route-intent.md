## BUG-6093 · 本地合集换页丢失起播意图
- **报告**：2026-12-12（反馈 0u8mZrHS82，静态审查）
- **真实性**：✅ 真 bug。本地合集的 driver 不原地换集，原 video_fushi/episode.part.dart:304-320 建下一集页面时丢失换集意图。video_fushi_page.dart:7073-7081 再把中段断点当成首次打开处理，导致「上一集」和自动连播跳过片头。
- **[x] ① 已修复** — 换页和流媒体书透传起播意图，显式回看与收藏定位优先；网页档按目标地址匹配换集意图。
- **[x] ② 已加自动化测试** — fushi/test/pages/video_playlist_auto_advance_guard_static_test.dart 贯通意图传递；video_subtitle_episode_inherit_test.dart 用真实合集和中段断点检查换页后的意图。
- **备注**：尚未进行设备播放验证。
