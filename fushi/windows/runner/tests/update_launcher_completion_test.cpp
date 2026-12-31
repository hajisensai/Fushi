// The included functions are extracted verbatim from update_launcher.cpp at
// configure time. Every OS, process, clock and disk boundary is inert here.
//
// release 也要真断言（assert_liveness_guard_test 按文件强制），与其余 runner 测试同一写法。
#undef NDEBUG

#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <map>
#include <string>
#include <utility>
#include <vector>

using DWORD = std::uint32_t;
using HANDLE = void*;
constexpr DWORD WAIT_OBJECT_0 = 0;
constexpr DWORD WAIT_TIMEOUT = 258;
constexpr DWORD WAIT_FAILED = 0xffffffffu;
constexpr DWORD ERROR_SUCCESS = 0;
constexpr DWORD ERROR_INVALID_HANDLE = 6;
constexpr DWORD kInstallerExitTimeoutMs = 1800000;
constexpr DWORD kAppRelaunchWaitMs = 20000;
struct ParsedArgs {
  std::wstring marker_path = L"fixture.json";
  std::wstring app_exe_path = L"fixture-fushi.exe";
  bool elevate_installer = false;
};
struct InstallerRun {
  HANDLE process = reinterpret_cast<HANDLE>(static_cast<std::uintptr_t>(1));
};

namespace {
DWORD next_wait = WAIT_OBJECT_0;
bool app_alive = false;
int starts = 0;
int waits = 0;
int closes = 0;
int alive_waits = 0;
int alive_peeks = 0;
// 别人的安装器（BUG-6965-windows-update-concurrent-launcher-installer-race）：开头在途几轮等待；其中观察窗口之后又冒出来的轮数；等待是否超时。
int foreign_installs = 0;
int foreign_after_window = 0;
bool foreign_wait_times_out = false;
int install_waits = 0;
std::map<std::string, std::string> marker;
}  // namespace

DWORD WaitForSingleObject(HANDLE, DWORD timeout) {
  ++waits;
  if (timeout != kInstallerExitTimeoutMs) std::abort();
  return next_wait;
}
DWORD GetLastError() { return 1234; }
bool GetExitCodeProcess(HANDLE, DWORD* code) {
  *code = 7;  // A failed installation still needs app recovery after real exit.
  return true;
}
bool CloseHandle(HANDLE) { ++closes; return true; }
bool WaitForAppAlive(DWORD timeout) {
  if (timeout != kAppRelaunchWaitMs) std::abort();
  ++alive_waits;
  return app_alive;
}
// 提权安装（BUG-3567）：.iss 不再自启 app，只看一眼互斥体，不进 20 s 观察窗口。
bool SingleInstanceMutexHeld() {
  ++alive_peeks;
  return app_alive;
}
bool InstallOrSetupInProgress() {
  if (foreign_installs > 0) return true;
  if (foreign_after_window == 0) return false;
  --foreign_after_window;
  ++foreign_installs;
  return true;
}
bool WaitForActiveInstallToFinish(const std::wstring&, DWORD timeout,
                                  bool* deferred) {
  if (timeout != kInstallerExitTimeoutMs) std::abort();
  if (foreign_installs == 0) return true;
  ++install_waits;
  *deferred = true;
  if (foreign_wait_times_out) return false;
  --foreign_installs;
  return true;
}
std::wstring AppExecutablePath(const std::wstring& path) { return path; }
bool StartApp(const std::wstring&) { ++starts; return true; }
std::string ToUtf8(const std::wstring&) { return "fixture-fushi.exe"; }
std::string JsonString(const std::string& value) { return value; }
std::string NowIsoUtc() { return "fixture-clock"; }
void AppendMarkerFields(
    const std::wstring&,
    const std::vector<std::pair<std::string, std::string>>& fields) {
  for (const auto& field : fields) marker[field.first] = field.second;
}

#include "update_launcher_completion_production.inc"

int main() {
  struct Case {
    const char* name;
    DWORD wait;
    bool alive;
    bool launched;
    bool has_handle;
    int expected_starts;
    bool expected_exit_marker;
    bool elevated;
    int foreign = 0;
    int foreign_later = 0;
    bool foreign_timeout = false;
    int expected_alive_waits = -1;
    int expected_alive_peeks = -1;
  };
  const Case cases[] = {
      {"signaled-failed-install-no-app", WAIT_OBJECT_0, false, true, true, 1, true, false},
      {"timeout-installer-still-active", WAIT_TIMEOUT, false, true, true, 0, false, false},
      {"failed-wait-exit-unproven", WAIT_FAILED, false, true, true, 0, false, false},
      {"signaled-exit-app-already-alive", WAIT_OBJECT_0, true, true, true, 0, true, false},
      {"installer-never-launched", WAIT_OBJECT_0, false, false, false, 1, false, false},
      {"missing-handle-exit-unproven", WAIT_FAILED, false, true, false, 0, false, false},
      {"timeout-app-already-alive", WAIT_TIMEOUT, true, true, true, 0, false, false},
      {"elevated-signaled-relaunch-unelevated", WAIT_OBJECT_0, false, true, true, 1, true, true},
      {"elevated-uac-declined-relaunch", WAIT_OBJECT_0, false, false, false, 1, false, true},
      {"elevated-app-already-alive", WAIT_OBJECT_0, true, true, true, 0, true, true},
      {"elevated-timeout-installer-still-active", WAIT_TIMEOUT, false, true, true, 0, false, true},
      // 别人的安装器在途：等它结束再拉起；等过之后提权也要给观察窗口（它的 [Run] 可能正在拉起新版）。
      {"foreign-install-then-relaunch", WAIT_OBJECT_0, false, true, true, 1, true, false, 1, 0, false, 1, 0},
      {"elevated-foreign-install-then-relaunch", WAIT_OBJECT_0, false, true, true, 1, true, true, 1, 0, false, 1, 0},
      {"foreign-install-brought-app-back", WAIT_OBJECT_0, true, true, true, 0, true, true, 1, 0, false, 1, 0},
      {"foreign-install-appears-during-window", WAIT_OBJECT_0, false, true, true, 1, true, false, 0, 1, false, 2, 0},
      {"elevated-foreign-install-appears-after-peek", WAIT_OBJECT_0, false, true, true, 1, true, true, 0, 1, false, 1, 1},
      {"foreign-install-never-finishes", WAIT_OBJECT_0, false, true, true, 0, true, false, 1, 0, true, 0, 0},
      {"foreign-install-when-launch-failed", WAIT_OBJECT_0, false, false, false, 1, false, false, 1, 0, false, 1, 0},
  };
  int failures = 0;
  for (const Case& c : cases) {
    next_wait = c.wait;
    app_alive = c.alive;
    starts = waits = closes = alive_waits = alive_peeks = 0;
    foreign_installs = c.foreign;
    foreign_after_window = c.foreign_later;
    foreign_wait_times_out = c.foreign_timeout;
    install_waits = 0;
    marker.clear();
    ParsedArgs args;
    args.elevate_installer = c.elevated;
    int code = 0;
    if (c.launched) {
      InstallerRun run;
      if (!c.has_handle) run.process = nullptr;
      code = CompleteInstallerWait(args, run);
    } else {
      // Exact CreateProcess-failure recovery call from the production entry.
      EnsureAppBack(args, 0, false);
    }
    const bool exit_marker = marker.count("installerExitedAt") != 0;
    bool passed = starts == c.expected_starts &&
        exit_marker == c.expected_exit_marker &&
        waits == (c.launched && c.has_handle ? 1 : 0) && closes == waits;
    // 走到 EnsureAppBack 且没等过别人的安装器时：提权只看一眼互斥体、绝不进观察窗口；非提权正相反。
    const bool reached_recovery = !c.launched || c.expected_exit_marker;
    passed &= alive_waits == (c.expected_alive_waits >= 0
        ? c.expected_alive_waits : (reached_recovery && !c.elevated ? 1 : 0));
    passed &= alive_peeks == (c.expected_alive_peeks >= 0
        ? c.expected_alive_peeks : (reached_recovery && c.elevated ? 1 : 0));
    passed &= install_waits == c.foreign + c.foreign_later;
    if (c.launched) {
      passed &= code == (c.expected_exit_marker ? 0 : 5);
      passed &= marker["installerExitObserved"] == (c.expected_exit_marker ? "true" : "false");
      if (!c.expected_exit_marker) {
        passed &= marker.count("installerExitCode") == 0;
        passed &= marker["installerWaitResult"] == std::to_string(c.wait);
        passed &= marker["installerWaitTimedOut"] == (c.wait == WAIT_TIMEOUT ? "true" : "false");
        const DWORD expected_error = !c.has_handle ? ERROR_INVALID_HANDLE :
            c.wait == WAIT_FAILED ? 1234 : ERROR_SUCCESS;
        passed &= marker["installerWaitError"] == std::to_string(expected_error);
      }
    }
    std::cout << c.name << " starts=" << starts << " exitMarker=" << exit_marker
              << " return=" << code << " verdict=" << (passed ? "PASS" : "FAIL") << '\n';
    if (!passed) ++failures;
  }
  std::cout << "cases=" << (sizeof(cases) / sizeof(cases[0])) << " failures=" << failures << " processSideEffects=0\n";
  return failures == 0 ? 0 : 1;
}
