## BUG-7016 · Linux 把虚拟机数位板等绝对坐标指针当成手柄，焦点被「摇杆」不停推走
- **报告**：2026-12-31（在 Linux 虚拟机上跑真 app 集成测试时发现）
- **真实性**：✅ 真 bug。内核 joydev 给每个报绝对 X / Y 的设备都建 `/dev/input/jsN`，QEMU 的 USB 数位板（虚拟鼠标）也有；`gamepads_linux` 的 `connection_listener.cc`（`_list_existing` / `_wait_for_connections`）凡 `js*` 都当手柄，`gamepad.cc` 的 `open_gamepad` 不看设备是什么。指针停在角上就成了一直推到底的左摇杆，`GamepadService._dispatchStickMove`（`fushi/lib/src/shortcuts/gamepad_service.dart:644`）每个重复间隔把焦点往上 / 左推一次：开着焦点导航时 Tab 永远走不出侧栏顶部的图标。虚拟机里用 Linux 版、或接了同类数位板的用户都会遇到。
- **[x] ① 已修复** — `ci/patches/hosted/gamepads_linux-0.1.2/linux/gamepad_filter.h`：打开设备时按 `JSIOCGBTNMAP` 的按键码判断，有鼠标 / 笔按键而没有任何手柄按键的不当手柄；没有按键的踏板等照旧。
- **[x] ② 自动化测试** — `fushi/test/shortcuts/linux_gamepad_filter_test.dart`（用系统编译器真编译、真跑判据，只在 Linux 上执行）、`fushi/test/shortcuts/gamepad_backend_lifecycle_guard_test.dart`（接线守卫）。
- **备注**：在带 QEMU USB 数位板的 Ubuntu 虚拟机上用真 app 复测：修复前 `integration_test/app_smoke_test.dart` 焦点卡在 `nav-rail-logo`，修复后通过。没有用真手柄复测。
