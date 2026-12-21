## BUG-5420 · 网页视频露出站点控件后 Flutter 持焦时左右键快退快进没反应
- **报告**：2026-11-24（用户：应用内反馈 yPaPsQ6JYv「方向左右键也失效」，Windows，截图是 YouTube 自带播放器界面全屏态）
- **真实性**：✅ Windows 与 macOS 焦点驱动测试复现。PR #4400 后用户从网页视频入口进入原生播放器页，旧的 WebVideoFushiPage 只作制卡重放宿主。截图露出站点控件并不能确定当时哪一层持有 OS 焦点。
- **根因**：fushi/lib/src/media/video/web_video_surface_layers.dart:66 在站点层卸载整棵 Video，连同持有播放器焦点节点的控件一起卸载。页级按键处理器只接冒泡，本身不可聚焦。此时即使 PageFocusOwnership 归还焦点，节点也挂不到视频页；WebView2 的 DOM 键盘桥只接浏览器收到的键，无法补回交给 Flutter 的按键。原来的注册表测试自带一个始终挂载的 Focus，跳过了这一步。
- **[x] ① 已修复** — 114d7e377b5。站点层提示区与原生控件互斥接管同一页级焦点节点，WebView 不重挂。web_source.part.dart:778 在有焦点的播放器转回站点时经 PageFocusOwnership 于新宿主挂载后交接，保留路由和面板门控。未改快捷键映射、步进设置或 DOM 输入框规则。
- **[x] ② 已加自动化测试** — fushi/test/media/video/video_web_backend_shortcut_keys_test.dart 在真实 WebVideoSurfaceLayers 中交替切换两层，按左右键经过注册表、VideoPlayerController 和 WebVideoPlatformPlayer，断言网页端收到准确的前进、后退指令。修前首个站点层断言在 Windows 与 macOS 均失败，修后 6 套共 69 项通过。integration_test/youtube_import_open_itest.dart 另核对暂停时 YouTube 正片的实际 currentTime，按设置的步进断言。
- **备注**：2026-12-21 Windows 离屏真实 YouTube 导入、打开和播放通过。正片自然播放满一个步长后暂停，Flutter 持焦时右键、左键使页面 DOM 时钟从 3017 ms 到 6017 ms 再回 3017 ms，符合默认 3 秒步长。尚未复核站点自身全屏且 WebView2 持焦的路径。
