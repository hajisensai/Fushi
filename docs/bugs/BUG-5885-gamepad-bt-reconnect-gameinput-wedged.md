## BUG-5885 · Windows 蓝牙手柄自动关机再开后快捷键全失效，重启 Fushi 也不恢复
- **报告**：2026-10-23（用户：应用内反馈 OnotMzNmJ- / VN0cOtw4E_；拍板台 OnotMzNmJ- 决定「做」）。用户环境：Windows 10 19045，山湾 Q36 蓝牙手柄；失效前有手柄自动关机、切到别的窗口；只重启 Fushi 不恢复，系统蓝牙设置里断开重连能恢复，同时别的程序照常识别手柄；版本 3.3.0-debug.28434 已含 BUG-1541。
- **真实性**：✅ 真 bug（沿代码路径定位，未在本机复现：没有会卡住的蓝牙手柄硬件）。
  - 根因：`packages/gamepads_windows/windows/gamepad.cpp`（修前）`Gamepads::init` 只有 GameInput 一条输入路径——设备发现全靠 `RegisterDeviceCallback` 的连接回调，读数全靠 `GetCurrentReading`。GameInput 的设备状态在系统服务（Gaming Services 的 GameInputSvc）里，蓝牙手柄掉线再回来时卡在服务那边（不再来连接回调 / 读数不再变），进程内的自愈（BUG-1541 已修的回调线程 join 死锁、漏摘除、不去重、不补松开）够不着它，新进程重新 `GameInputCreate` 一样拿不到——与「重启 Fushi 不行、系统里重连才好、别的程序（XInput / HID）照常」三条现象全部吻合。
  - 同类（「后端只靠一条可能丢事件的设备路径、掉线不保证补发松开」）在其它平台的实例：
    - Linux `gamepads_linux` 0.1.2 `connection_listener.cc` `_wait_for_connections`：inotify 一批事件里遇到非 `js*` 名字就 `break`，重连时 `eventN` 排在 `jsN` 前面就把 `jsN` 的到达丢掉 → 手柄重连后一直死；`gamepad.cc` `listen` 不看 `read()` 返回值，设备没了还把没填的 `js_event` 往上送（乱按键 / 分离线程上抛异常 = `std::terminate`）；`gamepads_linux_plugin.cc` 断开时在读线程底下 `erase` 条目（UAF），`alive` 是裸 bool，channel 在读线程上直调。
    - macOS `gamepads_darwin` 0.1.2+4 / iOS vendored `packages/gamepads_ios`：断开时不补发松开，手柄按住某键时掉线，Dart 侧 `GamepadFrameState` 永久锁住该键。
- **[x] ① 已修复** — 每个后端都兑现「报给 Dart 的每次按下都有松开、掉线 / 重连不需要用户去系统里做事」：
  - Windows：新增 XInput 源（`xinput1_4.dll` 动态加载、驱动层、不经 GameInput 服务、后台可读；设备在不在就是同一次 `XInputGetState` 的返回码，空槽每秒探一次）。GameInput 只管 XInput 看不到的手柄；按 VID/PID（`XInputGetCapabilitiesEx`）与 Xbox 家族仲裁，被 XInput 盖住的 GameInput 条目先补松开、不再读 GameInput，同一只手柄绝不两路喂 Dart。`listGamepads` 改拿值快照（顺带去掉平台线程读活指针的竞态）；`~Gamepads` 同样有界处置 XInput 线程（BUG-2167 不变式）。缺 GameInput.dll 时 Xbox 兼容手柄照常可用，设置页提示改为只说「其他手柄需要 Gaming Services」。
  - Linux（`ci/patches/hosted/gamepads_linux-0.1.2`）：inotify 批逐条处理；`read()` 失败即停并按驱动 INIT 批的静止值补发松开；条目 `shared_ptr` 共享所有权 + 原子 `alive` + 互斥；channel 调用经 `g_main_context_invoke_full` 回主循环。
  - macOS（新覆盖层 `ci/patches/hosted/gamepads_darwin-0.1.2+4`）/ iOS（`packages/gamepads_ios`）：按手柄记住未回到静止的键，断开时逐个补发 0。
  提交：见分支 `fix/gamepad-backend-hotplug-xinput`（PR 正文列哈希）。
- **[x] ② 已加自动化测试** — `fushi/test/shortcuts/gamepad_backend_lifecycle_guard_test.dart`（源码扫描守卫：XInput 先于 GameInput 探测启动、动态加载、掉线补松开、14 键映射、仲裁先于 `GetCurrentReading` 且先补松开、快照列表、stop / 退出两档；Linux 逐条处理不 `break`、读失败即停、补松开、共享所有权与主循环派发；Apple 断开补发；四个平台实现都由本仓副本顶替、换回 pub.dev 原包即红）；`fushi/test/platform/gamepads_windows_exit_teardown_guard_test.dart` 加 XInput 线程的退出期处置。这是最强可落地层：原生后端在 headless 测试里跑不到真手柄与真蓝牙断连。
- **备注**：真机验证按用户规则取消，未做：需要一只会让 GameInput 卡住的蓝牙手柄复测「自动关机 → 开机 → 不重连直接可用」。Linux / macOS / iOS 本机无工具链，靠 PR CI 的原生构建编译验证。没走 Windows.Gaming.Input：它的 `Gamepad` 覆盖面与 XInput 相同（Xbox 兼容手柄），但窗口不在前台时不送输入，Galgame 场景（游戏窗口在前台用手柄查词）不可用。
