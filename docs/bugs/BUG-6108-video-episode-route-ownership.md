## BUG-6108 · 本地连播错误替换弹窗路由
- **报告**：2026-12-12（反馈 xurjx8MAIW，静态审查）
- **真实性**：✅ 真 bug。原 video_fushi/episode.part.dart:158-174 倒计时不检查路由归属，:302-323 暂停后即替换栈顶。待制卡弹窗在前时会被提前关闭，旧集仍占一层。
- **[x] ① 已修复** — 倒计时被遮挡时暂停；目标解析及暂停完成后复核本页或本页全屏路由是否持有栈顶，路由方案按提交时的状态计算。遥控收藏跨页同样核验。
- **[x] ② 已加自动化测试** — fushi/test/pages/video_subtitle_episode_inherit_test.dart 用 NavigatorObserver 验证遮挡期间不跳集、关闭后仅替换原播放路由；video_playlist_auto_advance_guard_static_test.dart 检查两次异步边界。
- **备注**：尚未进行设备播放验证。
