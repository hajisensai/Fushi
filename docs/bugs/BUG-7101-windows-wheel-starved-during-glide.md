## BUG-7101 · Windows 滚轮滑行期间输入被引擎唤醒饿死，拨了没反应、随后猛跳一段
- **报告**：2027-01-02（所有者本机，安装版，Windows 11，4K 144 Hz，200% 缩放。原话：「无论是浏览器还是查词内webview很流畅，一到flutter的ui滚动感觉很卡手」「好像是Windows才有问题，mac还是正常的」）
- **真实性**：✅ 真 bug，与 BUG-4387 / BUG-4893 同一机制。
  - 根因：`fushi/windows/runner/main.cpp:527` 的主循环是裸 `GetMessage`。Flutter 的 UI 线程就是平台线程，引擎每个任务都靠 `PostMessage(WM_NULL)` 唤醒（引擎 `task_runner_window.cc` 的 `WakeUp`），而 `GetMessage` 固定先取投递消息、后取硬件输入。高刷新率大窗口下一段滚轮滑行（`kDesktopWheelScrollDuration` 240 ms）能让队列里始终有下一条唤醒，期间的滚轮全部排不上、被系统合并成一条，滑行停了才到。
  - 前两次只清掉了 Dart 侧的空转来源，消息循环没动，所以换一个「连续出帧」的来源就复发。macOS 的事件循环没有这条优先级，不受影响。
  - 证据一（用户的 `jank_log.txt`）：滚轮事件间隔大量落在 247～257 ms（= 一段滑行），第一格 `dy=50` 之后紧跟一条合并的 `150～850`；没有滑行在跑时（`flush_no_steps`）则是 10～20 ms 一条 `50`。
  - 证据二（真实输入队列 A/B，`SendInput` 每 25 ms 一格共 12 格，线程连续跑 7 ms 的「帧」）：裸 `GetMessage` 收到 1 条、603 ms 才到、delta = -1440；输入优先收到 12 条、逐格到达。
- **[x] ① 已修复** — 新增 `fushi/windows/runner/input_first_message_pump.h`，主循环改用它：每轮先取一条输入，再按系统顺序取一条任意消息（做法同 Chromium `MessagePumpForUI`），两边都饿不死。由按键翻译出来的 `WM_CHAR` / `WM_IME_*` 先于下一条输入，打字不乱序。鼠标点击、键盘在连续出帧时同样受益。
- **[x] ② 已加自动化测试** — `fushi/windows/runner/tests/input_first_message_pump_test.cpp`（每次 Windows 构建执行：裸循环饿死输入的对照、输入与唤醒轮流、输入洪水不饿帧、字符不被下一个按键越过、`WM_QUIT`）；`fushi/test/build/windows_input_first_pump_guard_test.dart`（主循环不许退回裸 `GetMessage`）。
- **备注**：系统自带的模态循环（拖动 / 缩放窗口、原生菜单）不经过主循环，行为不变。
