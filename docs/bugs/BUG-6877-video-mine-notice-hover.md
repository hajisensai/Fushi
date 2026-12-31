## BUG-6877 · 悬停视频制卡气泡时撤销按钮上下闪动，撤销后下一张卡停表
- **报告** 2026-11-30，[GitHub #4704](https://github.com/hajisensai/Fushi/issues/4704)，反馈 hk4QnRKfp5。Windows 3.4.2+33142，视频制卡后鼠标移向左上角气泡准备撤销，气泡反复闪动。
- **真实性** ✅ 真 bug。修前 `fushi/lib/src/pages/implementations/video_fushi/layout.part.dart:585-612,894` 将制卡提示盖在桌面控制条上。鼠标命中气泡时，下层 `third_party/media_kit_video/lib/media_kit_video_controls/src/controls/material_desktop.dart:1077-1085` 收到退出事件并收起顶栏。`video_fushi/volume_osd.part.dart:133-147,382-457` 让气泡跟着顶栏上移，鼠标重新命中下层又把顶栏唤回，气泡回到指针下方，鼠标静止也会重复进出。
  - `fushi/lib/src/utils/components/fushi_mine_notice_stack.dart:427-435,466-485` 悬停时暂停倒计时，撤销最后一张后直接卸载 MouseRegion，Flutter 不再派发退出事件。下一张卡会继承暂停。
- **[x] ① 已修复** 顶部浮层共用 `VideoTopChromeFollower`。仅在子树实际命中时冻结当前过渡进度，通过既有的 `holdVisible` 通道保住进入时可见的控制条。离开后从原进度继续。队列空时保留悬停与焦点监听，整个浮层卸载时分别释放它持有的控制条和计时暂停。
- **[x] ② 自动化测试** `fushi/test/media/video/video_top_chrome_follower_test.dart` 用真实鼠标事件跟踪、制卡栈与撤销按钮，覆盖静止悬停、过渡中移入、顶栏已隐藏、撤销不穿透、下一张卡自动消失和浮层卸载。`fushi/test/pages/video_osd_card_created_alignment_guard_test.dart` 核对播放页接线。
- **验证** Windows 上以相同的鼠标进出事件模拟 media_kit 桌面控制条，实测真实制卡组件。指针停在撤销按钮初始中心，连续 64 帧、每帧 16 ms。修前下层收到 11 次退出，53 帧按钮矩形未包含指针，撤销后下一张卡超过 4 秒仍在。修后只有首次进入气泡时下层收到 1 次退出，64 帧按钮中心纵坐标均为 80，下一张卡 4 秒到期。`fushi/test/widgets/mine_notice_stack_test.dart` 另覆盖悬停中切换队列和多个暂停来源。
- **备注** 未启动实际视频解码器或写入牌组。仍待 Windows 完整播放器实机复测。
