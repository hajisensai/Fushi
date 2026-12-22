## BUG-6289 · Windows WebView 捕获帧池创建失败后访问空对象
- **报告**：2026-12-22（Windows 原生崩溃，3.4.2-debug.38535）
- **真实性**：✅ 真 bug。该版插件的故障指令位于创建捕获会话时读取帧池虚表的位置。`packages/flutter_inappwebview_windows/windows/custom_platform_view/graphics_context.cc:159` 在创建失败时返回空指针，修前 `texture_bridge.cc:646–656` 仅使用发布版会消失的断言，随后登记空池并解引用。捕获项初始化有同类问题。
- **[x] ① 已修复** — 激活工厂改由 COM 智能指针持有，失败记录 HRESULT。捕获项、尺寸、帧池失败时不发布无效池，创建会话失败时退役已登记的池。只在成功订阅后注销关闭事件。
- **[x] ② 已加自动化测试** — `packages/flutter_inappwebview_windows/windows/test/capture_init_test.cpp` 用 MSVC /O2 /DNDEBUG 链接真实纹理桥并注入失败，修前空池退出 0xc0000005，修后空池、空捕获项、停止后重新启动均安全返回。另有 `fushi/test/widgets/texture_bridge_stop_guard_test.dart` 检查登记前的空池处理。
- **备注**：旧版没有记录系统拒绝创建帧池的 HRESULT，尚不能判定当时具体的分配失败原因。
