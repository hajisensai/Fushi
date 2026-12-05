## BUG-5868 · o2-video-page-skin-branches
- **报告**：2026-12-05（架构重构第 5 批 h7-s2 遗留，PR #4909）
- **真实性**：✅ 真问题（结构缺陷，非用户可见 bug）。O2「功能页不再出现设计系统分支」在视频播放页没做：`fushi/lib/src/pages/implementations/video_fushi_page.dart:1763` `bool get _appleChrome => videoAppleChrome(context);` 读一次皮肤判据（`skin_branch_leak_baseline.txt` 里 `video_fushi_page.dart: 1`、`video_fushi/episode.part.dart: 1`），之后 `_appleChrome` 在主壳与 `apple_chrome` / `controls_theme` / `disc_menu` / `layout` / `mini_window` / `volume_osd` / `web_source` 七个 part 里分支约 46 处（尺寸、前景色、标题样式、溢出图标、整块 chrome 布局）。棘轮只数「读判据」那一处，分支本身数不到，所以基线行看着小。
- **[ ] ① 未修复** — 根本方案：在 `utils/components`（或 `utils/adaptive`）立视频播放器 chrome 的样式契约（两套实现：M3E / Apple liquid_glass，取值从现在页面里的两侧原样搬过去，不改任何一侧外观），页面只读契约上的值；整块结构不同的（Apple 分层 chrome vs M3E 底栏、小窗控件）收成 `FushiSkinSwitch` 两套实现或组件变体。`_appleChrome` / `_m3eChrome` 两个 getter 与 `videoAppleChrome` 删除，基线这两行清零。
- **[ ] ② 未加自动化测试** — 现有 `test/widgets/glass/skin_branch_leak_ratchet_test.dart` 只数读判据处；收尾时这两行清零即由它守住。
- **备注**：H7 第二步网页档已做完（BUG-5839 进度），本条与 BUG-5839 余下的远端 / 原盘分支互不依赖。
