## BUG-5642 · 网页播放页等站点状态用「截止时刻 + 定时轮询」：切音轨等 3 秒、制卡导航等 30 秒
- **报告**：2026-11-30（架构重构 playback-kernels 第五轮：`fushi_seek_landing_guess` 新增「截止时刻」判据后在真实代码上命中，PR #4676）
- **真实性**：✅ 真问题（存量，代码路径推出，未在设备上复现）。`fushi/lib/src/pages/implementations/web_video_fushi_page.dart:1534`
  切站点音轨后 `DateTime.now().add(3 秒)` 截止、每 250ms 看一次 `siteAudioTrackCurrent`；`:1662` 制卡跳转后 30 秒截止、每 250ms
  看一次表面是否就绪。到没到由轮询 + 墙钟截止推断，而站点 bridge 本来就会把音轨 / 画面状态推上来：
  慢机器上 3 秒不够就照录旧音轨（只留 warning），快的时候白等最多 250ms。
- **[x] ① 已修复** — `web_mine_site_gate.dart` 直接消费网页会话上报的状态。导航只认目标视频且有画面的回报；逐句重放前等可选轨、目标音轨实际选中且不在缓冲，未收到回报则失败。每次等待最多 30 秒，超时不能授权录制。叫停和表面丢失会中断等待。重放过程中一旦报告视频或音轨变化，整段素材作废，不落卡。
- **[x] ② 已加自动化测试** — `fushi/test/mining/web_mine_site_gate_test.dart` 模拟音轨列表和切换回报迟到、无回报、选轨命令挂起并中止、错集回报、录制中短暂切轨、导航中断及表面丢失。`web_mine_return_state_test.dart` 守住每行重放前就绪校验。未使用真实站点播放或录音。
- **备注**：已移除 `fushi_seek_landing_guess` 里两处 `deadlineLifetime` 额度。
