// release 也要真断言（同 window_activation_policy_test.cpp 的写法说明）。
#undef NDEBUG

#include "../input_first_message_pump.h"

#include <deque>
#include <functional>
#include <iostream>
#include <string>
#include <vector>

namespace {

bool Expect(bool condition, const std::string& message) {
  if (condition) return true;
  std::cerr << "FAIL: " << message << '\n';
  return false;
}

// 按 Win32 的取用顺序建模：不带过滤时投递消息先、硬件输入后。
struct FakeQueue {
  std::deque<UINT> posted;
  std::deque<UINT> input;
  std::vector<UINT> dispatched;
  std::function<void(UINT)> on_dispatch;
  int turns_left = 100;  // 防止坏实现把测试挂死

  static bool TakeFrom(std::deque<UINT>& from, MSG* msg, UINT first,
                       UINT last) {
    for (auto it = from.begin(); it != from.end(); ++it) {
      const bool in_range = (first == 0 && last == 0) ||
                            (*it >= first && *it <= last) || *it == WM_QUIT;
      if (!in_range) continue;
      *msg = MSG{};
      msg->message = *it;
      from.erase(it);
      return true;
    }
    return false;
  }

  bool Peek(MSG* msg, UINT first, UINT last, UINT flags) {
    if ((flags & PM_QS_POSTMESSAGE) == PM_QS_POSTMESSAGE &&
        TakeFrom(posted, msg, first, last)) {
      return true;
    }
    return (flags & PM_QS_INPUT) != 0 && TakeFrom(input, msg, first, last);
  }

  bool Get(MSG* msg) {
    if (--turns_left <= 0) return false;
    if (!TakeFrom(posted, msg, 0, 0) && !TakeFrom(input, msg, 0, 0)) {
      return false;
    }
    return msg->message != WM_QUIT;
  }

  void Dispatch(const MSG& msg) {
    dispatched.push_back(msg.message);
    if (on_dispatch) on_dispatch(msg.message);
  }
};

int Count(const FakeQueue& q, UINT message) {
  int n = 0;
  for (const UINT m : q.dispatched) n += m == message ? 1 : 0;
  return n;
}

// 引擎连续出帧：处理完一条唤醒时下一条已经在队列里。
void KeepWaking(FakeQueue& q) {
  q.posted.push_back(WM_NULL);
  q.on_dispatch = [&q](UINT m) {
    if (m == WM_NULL) q.posted.push_back(WM_NULL);
  };
}

}  // namespace

int main() {
  bool passed = true;

  {
    FakeQueue q;
    KeepWaking(q);
    q.input = {WM_MOUSEWHEEL};
    MSG msg;
    while (q.Get(&msg)) q.Dispatch(msg);
    passed &= Expect(Count(q, WM_MOUSEWHEEL) == 0,
                     "model check: a plain GetMessage loop starves input");
  }
  {
    FakeQueue q;
    KeepWaking(q);
    q.input = {WM_MOUSEWHEEL, WM_LBUTTONDOWN, WM_KEYDOWN};
    fushi::RunInputFirstMessageLoop(q);
    passed &= Expect(
        q.dispatched.size() > 5 &&
            std::vector<UINT>(q.dispatched.begin(), q.dispatched.begin() + 6) ==
                std::vector<UINT>{WM_MOUSEWHEEL, WM_NULL, WM_LBUTTONDOWN,
                                  WM_NULL, WM_KEYDOWN, WM_NULL},
        "input alternates with engine wake-ups, in input order");
  }
  {
    FakeQueue q;
    q.posted = {WM_NULL};
    q.input = {WM_MOUSEMOVE};
    q.on_dispatch = [&q](UINT m) {
      if (m == WM_MOUSEMOVE) q.input.push_back(WM_MOUSEMOVE);
      if (m == WM_NULL) q.posted.push_back(WM_NULL);
    };
    fushi::RunInputFirstMessageLoop(q);
    passed &= Expect(Count(q, WM_NULL) >= Count(q, WM_MOUSEMOVE) - 1,
                     "a flood of mouse input does not starve frames");
  }
  {
    FakeQueue q;
    q.posted = {WM_NULL, WM_NULL, WM_NULL};
    q.input = {WM_KEYDOWN, WM_KEYUP};
    q.on_dispatch = [&q](UINT m) {
      if (m == WM_KEYDOWN) q.posted.push_back(WM_CHAR);  // TranslateMessage
    };
    fushi::RunInputFirstMessageLoop(q);
    passed &= Expect(
        q.dispatched == std::vector<UINT>{WM_KEYDOWN, WM_NULL, WM_CHAR, WM_NULL,
                                          WM_KEYUP, WM_NULL},
        "a translated character is never overtaken by the next key");
  }
  {
    FakeQueue q;
    q.posted = {WM_QUIT, WM_NULL};
    fushi::RunInputFirstMessageLoop(q);
    passed &= Expect(q.dispatched.empty(), "WM_QUIT ends the loop from Peek");
  }

  if (passed) std::cout << "input_first_message_pump_test passed\n";
  return passed ? 0 : 1;
}
