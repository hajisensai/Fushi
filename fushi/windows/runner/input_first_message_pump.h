#ifndef RUNNER_INPUT_FIRST_MESSAGE_PUMP_H_
#define RUNNER_INPUT_FIRST_MESSAGE_PUMP_H_

// 主线程消息循环：硬件输入不被引擎唤醒饿死。
//
// Flutter 的 UI 线程就是 Windows 平台线程，引擎每个任务（含每一帧）都靠
// `PostMessage(WM_NULL)` 唤醒（task_runner_window.cc）。而 `GetMessage` 的取用顺序
// 固定是「投递消息先、硬件输入后」：只要处理一条唤醒的时间里又来了下一条，鼠标 /
// 键盘就一直排不上。4K 144 Hz 下一段滚轮滑行（240 ms）足以占满线程，期间的滚轮
// 全被系统合并，动画停了才一次涌进来——拨了没反应，然后猛跳一段。BUG-4387 /
// BUG-4893 的「窗口在动、点不了」是同一机制的极端情形。
//
// 做法同 Chromium 的 MessagePumpForUI：投递消息与输入轮流取。每轮
//   1. 先取一条由按键翻译出来的投递消息（WM_CHAR / WM_IME_*），没有才取一条输入；
//   2. 再按系统顺序取一条任意消息。
// 每轮至多一条输入，所以高回报率鼠标也饿不到帧。第 1 步的先后不能反：
// `TranslateMessage` 把 WM_CHAR 投进队列，下一个按键要是越过它，字就乱序了。

#include <windows.h>

namespace fushi {

// 真实 Win32 队列；测试换成假的。
struct Win32MessageQueue {
  bool Peek(MSG* msg, UINT first, UINT last, UINT flags) {
    return ::PeekMessageW(msg, nullptr, first, last, flags) != FALSE;
  }
  // 阻塞；返回 false = WM_QUIT 或出错，循环结束。
  bool Get(MSG* msg) { return ::GetMessageW(msg, nullptr, 0, 0) > 0; }
  void Dispatch(const MSG& msg) {
    ::TranslateMessage(&msg);
    ::DispatchMessageW(&msg);
  }
};

template <typename Queue>
bool TakeTranslatedKeyMessage(Queue& queue, MSG* msg) {
  constexpr UINT kPosted = PM_REMOVE | PM_QS_POSTMESSAGE;
  // WM_KEYFIRST..WM_IME_KEYLAST 含 WM_CHAR 与 WM_IME_*COMPOSITION；
  // WM_IME_SETCONTEXT..WM_IME_KEYUP 含 WM_IME_NOTIFY / WM_IME_CHAR。
  return queue.Peek(msg, WM_KEYFIRST, WM_IME_KEYLAST, kPosted) ||
         queue.Peek(msg, WM_IME_SETCONTEXT, WM_IME_KEYUP, kPosted);
}

// 跑到 WM_QUIT 为止。
template <typename Queue>
void RunInputFirstMessageLoop(Queue& queue) {
  MSG msg;
  for (;;) {
    if (TakeTranslatedKeyMessage(queue, &msg) ||
        queue.Peek(&msg, 0, 0, PM_REMOVE | PM_QS_INPUT)) {
      // PeekMessage 不论过滤条件都可能交出 WM_QUIT。
      if (msg.message == WM_QUIT) return;
      queue.Dispatch(msg);
    }
    if (!queue.Get(&msg)) return;
    queue.Dispatch(msg);
  }
}

}  // namespace fushi

#endif  // RUNNER_INPUT_FIRST_MESSAGE_PUMP_H_
