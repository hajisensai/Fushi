// release 也要真断言：NDEBUG 会把 assert 编成空语句，本文件的断言就会整批
// 消失、测试空跑照样"通过"。与 window_activation_policy_test.cpp 同一写法。
#undef NDEBUG

#include "../native_window_menu_policy.h"

#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <set>
#include <sstream>
#include <string>

#ifndef FUSHI_RUNNER_SOURCE_DIR
#error FUSHI_RUNNER_SOURCE_DIR must identify the Windows runner source tree
#endif

namespace {

bool Expect(bool condition, const std::string& message) {
  if (condition) {
    return true;
  }
  std::cerr << "FAIL: " << message << '\n';
  return false;
}

std::string ReadFile(const std::filesystem::path& path) {
  std::ifstream input(path, std::ios::binary);
  return std::string((std::istreambuf_iterator<char>(input)),
                     std::istreambuf_iterator<char>());
}

// Drops `//` line comments so prose that names a style does not count as a
// window being created with it.
std::string CodeOnly(const std::string& source) {
  std::istringstream lines(source);
  std::string line;
  std::string code;
  while (std::getline(lines, line)) {
    const size_t comment = line.find("//");
    code += comment == std::string::npos ? line : line.substr(0, comment);
    code += '\n';
  }
  return code;
}

}  // namespace

int main() {
  bool passed = true;

  // Keyboard paths into the window menu: Alt tap (lparam 0), Alt+Space
  // (lparam ' '), F10 and Alt+<letter> all arrive as SC_KEYMENU; the low four
  // bits of wparam are system-internal and must not defeat the match.
  passed &= Expect(OpensNativeWindowMenu(WM_SYSCOMMAND, SC_KEYMENU),
                   "Alt / Alt+Space / F10 (SC_KEYMENU) must not open the menu");
  passed &= Expect(OpensNativeWindowMenu(WM_SYSCOMMAND, SC_KEYMENU | 0x0003),
                   "SC_KEYMENU with internal low bits is still the menu");
  passed &= Expect(OpensNativeWindowMenu(WM_SYSCOMMAND, SC_MOUSEMENU),
                   "a click on the system-menu area must not open the menu");
  passed &= Expect(OpensNativeWindowMenu(WM_CONTEXTMENU, 0),
                   "right-click on the caption area must not open the menu");

  // Everything else the window menu used to offer keeps its own path.
  passed &= Expect(!OpensNativeWindowMenu(WM_SYSCOMMAND, SC_CLOSE),
                   "Alt+F4 / close-to-tray (SC_CLOSE) passes through");
  passed &= Expect(!OpensNativeWindowMenu(WM_SYSCOMMAND, SC_MAXIMIZE),
                   "the drawn maximize button (SC_MAXIMIZE) passes through");
  passed &= Expect(!OpensNativeWindowMenu(WM_SYSCOMMAND, SC_MINIMIZE),
                   "the drawn minimize button (SC_MINIMIZE) passes through");
  passed &= Expect(!OpensNativeWindowMenu(WM_SYSCOMMAND, SC_RESTORE),
                   "restore (SC_RESTORE) passes through");
  passed &= Expect(!OpensNativeWindowMenu(WM_SYSCOMMAND, SC_MOVE | HTCAPTION),
                   "window_manager startDragging (SC_MOVE) passes through");
  passed &= Expect(!OpensNativeWindowMenu(WM_SYSKEYDOWN, VK_SPACE),
                   "the key events themselves still reach Flutter");
  passed &= Expect(!OpensNativeWindowMenu(WM_SYSKEYUP, VK_MENU),
                   "the Alt key-up itself still reaches Flutter");

  // Wiring: the main window's WndProc applies the policy before any plugin
  // (FlutterWindow::MessageHandler hands messages to plugins first) and
  // before DefWindowProc.
  const std::filesystem::path runner(FUSHI_RUNNER_SOURCE_DIR);
  const std::string win32_window =
      CodeOnly(ReadFile(runner / "win32_window.cpp"));
  const size_t wndproc = win32_window.find("Win32Window::WndProc(");
  passed &= Expect(wndproc != std::string::npos,
                   "Win32Window::WndProc must exist in win32_window.cpp");
  if (wndproc != std::string::npos) {
    const size_t policy =
        win32_window.find("OpensNativeWindowMenu(message, wparam)", wndproc);
    const size_t dispatch = win32_window.find("that->MessageHandler(", wndproc);
    passed &= Expect(policy != std::string::npos &&
                         dispatch != std::string::npos && policy < dispatch,
                     "WndProc must consult OpensNativeWindowMenu before "
                     "dispatching to MessageHandler / plugins");
  }

  // Class guard: a runner window created with a system-menu style opens the
  // window menu unless it goes through Win32Window::WndProc. Every source
  // naming such a style must be on this list (and route through the policy).
  const std::set<std::string> routed = {"win32_window.cpp"};
  const char* const kSystemMenuStyles[] = {"WS_OVERLAPPEDWINDOW", "WS_SYSMENU",
                                           "WS_CAPTION", "WS_TILEDWINDOW"};
  size_t scanned = 0;
  for (const auto& entry : std::filesystem::directory_iterator(runner)) {
    const std::string ext = entry.path().extension().string();
    if (!entry.is_regular_file() || (ext != ".cpp" && ext != ".h")) {
      continue;
    }
    ++scanned;
    const std::string name = entry.path().filename().string();
    const std::string code = CodeOnly(ReadFile(entry.path()));
    for (const char* style : kSystemMenuStyles) {
      if (code.find(style) != std::string::npos && routed.count(name) == 0) {
        passed &= Expect(false, name + " uses " + style +
                                    " outside Win32Window: route its window "
                                    "procedure through OpensNativeWindowMenu "
                                    "(native_window_menu_policy.h)");
      }
    }
  }
  passed &= Expect(scanned > 10, "the runner source scan must see the sources");

  return passed ? 0 : 1;
}
