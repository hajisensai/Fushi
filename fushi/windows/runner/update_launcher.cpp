#include <windows.h>
#include <bcrypt.h>
#include <shellapi.h>

#include <cstdlib>
#include <cstdio>
#include <string>
#include <utility>
#include <vector>

namespace {

constexpr DWORD kParentExitTimeoutMs = 120000;
// After the parent PID exits we still poll the single-instance mutex until
// it is truly released. WaitForSingleObject on the parent handle returns as
// soon as that one PID dies, but a second fushi.exe (or a lingering
// WebView2 child) can keep FushiSingleInstanceMutex held; launching Inno
// then still trips the AppMutex "is currently running" abort. This closes
// the "only waited on the parent PID" blind spot. The .iss [Code]
// InitializeSetup layer is the primary guard; this is belt-and-suspenders.
constexpr wchar_t kFushiSingleInstanceMutex[] = L"FushiSingleInstanceMutex";
// BUG-6965：整条更新交接链的单实例互斥量。同一时刻只允许一个 launcher 活着，
// 防止旧链尚在运行（如杀软扫描 300MB setup.exe 或等待旧进程退出）时又拉起第二份
// launcher + 第二份安装器并发写 {app}（反馈 T-2jEdoSC8）。
// 名字与 windows_updater.dart 的 kWindowsUpdateLauncherMutex 逐字一致。
constexpr wchar_t kUpdateLauncherMutex[] = L"FushiUpdateLauncherMutex";
// 与 fushi.iss [Setup] SetupMutex 及 windows_updater.dart 的
// kWindowsSetupInProgressMutex 逐字一致：任一 Inno 安装器存活期间持续持有。
constexpr wchar_t kSetupInProgressMutex[] = L"FushiSetupInProgressMutex";
// BUG-4028 / BUG-6965：与 fushi.iss FushiInstallGateMutexName、main.cpp
// kInstallInProgressMutex、windows_updater.dart kWindowsInstallInProgressMutex
// 逐字一致：安装器替换目录期间持有。
constexpr wchar_t kInstallInProgressMutex[] = L"FushiInstallInProgressMutex";
constexpr DWORD kMutexReleaseTimeoutMs = 10000;
// 安装器退出后，等 app 自己回来的观察窗口。安装成功时 .iss 的 [Run] 会拉起 fushi.exe，
// Flutter 冷启到建互斥体通常 1~3s；给足余量再判定「没人回来」。
constexpr DWORD kAppRelaunchWaitMs = 20000;
// 等安装器跑完的上限。Inno 静默安装几十秒量级，30 分钟是防挂死的兜底，不是预期值。
constexpr DWORD kInstallerExitTimeoutMs = 1800000;
constexpr DWORD kMutexPollIntervalMs = 250;

std::string ToUtf8(const std::wstring& value) {
  if (value.empty()) {
    return std::string();
  }
  const int length = ::WideCharToMultiByte(CP_UTF8, 0, value.c_str(),
                                           static_cast<int>(value.size()),
                                           nullptr, 0, nullptr, nullptr);
  if (length <= 0) {
    return std::string();
  }
  std::string result(static_cast<size_t>(length), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, value.c_str(),
                        static_cast<int>(value.size()), result.data(), length,
                        nullptr, nullptr);
  return result;
}

std::string JsonEscape(const std::string& value) {
  std::string result;
  result.reserve(value.size() + 8);
  for (const char ch : value) {
    switch (ch) {
      case '\\':
        result += "\\\\";
        break;
      case '"':
        result += "\\\"";
        break;
      case '\b':
        result += "\\b";
        break;
      case '\f':
        result += "\\f";
        break;
      case '\n':
        result += "\\n";
        break;
      case '\r':
        result += "\\r";
        break;
      case '\t':
        result += "\\t";
        break;
      default:
        if (static_cast<unsigned char>(ch) < 0x20) {
          char buffer[8];
          std::snprintf(buffer, sizeof(buffer), "\\u%04x",
                        static_cast<unsigned int>(
                            static_cast<unsigned char>(ch)));
          result += buffer;
        } else {
          result += ch;
        }
        break;
    }
  }
  return result;
}

std::string JsonString(const std::string& value) {
  return "\"" + JsonEscape(value) + "\"";
}

std::string NowIsoUtc() {
  SYSTEMTIME time;
  ::GetSystemTime(&time);
  char buffer[32];
  std::snprintf(buffer, sizeof(buffer),
                "%04u-%02u-%02uT%02u:%02u:%02u.%03uZ",
                static_cast<unsigned>(time.wYear),
                static_cast<unsigned>(time.wMonth),
                static_cast<unsigned>(time.wDay),
                static_cast<unsigned>(time.wHour),
                static_cast<unsigned>(time.wMinute),
                static_cast<unsigned>(time.wSecond),
                static_cast<unsigned>(time.wMilliseconds));
  return std::string(buffer);
}

std::string FormatErrorMessage(DWORD error, const std::string& action) {
  LPWSTR raw = nullptr;
  const DWORD length = ::FormatMessageW(
      FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM |
          FORMAT_MESSAGE_IGNORE_INSERTS,
      nullptr, error, MAKELANGID(LANG_NEUTRAL, SUBLANG_DEFAULT),
      reinterpret_cast<LPWSTR>(&raw), 0, nullptr);
  std::wstring message;
  if (length > 0 && raw != nullptr) {
    message.assign(raw, length);
    while (!message.empty() &&
           (message.back() == L'\r' || message.back() == L'\n')) {
      message.pop_back();
    }
  }
  if (raw != nullptr) {
    ::LocalFree(raw);
  }
  return action + " failed (" + std::to_string(error) + "): " +
         ToUtf8(message);
}

std::string LastErrorMessage(const std::string& action) {
  return FormatErrorMessage(::GetLastError(), action);
}

bool ReadTextFile(const std::wstring& path, std::string* output) {
  HANDLE file = ::CreateFileW(path.c_str(), GENERIC_READ,
                              FILE_SHARE_READ | FILE_SHARE_WRITE |
                                  FILE_SHARE_DELETE,
                              nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                              nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    output->assign("{}");
    return false;
  }

  LARGE_INTEGER size;
  if (!::GetFileSizeEx(file, &size) || size.QuadPart < 0 ||
      size.QuadPart > 16 * 1024 * 1024) {
    ::CloseHandle(file);
    output->assign("{}");
    return false;
  }

  output->assign(static_cast<size_t>(size.QuadPart), '\0');
  DWORD read = 0;
  const BOOL ok = output->empty()
                      ? TRUE
                      : ::ReadFile(file, output->data(),
                                   static_cast<DWORD>(output->size()), &read,
                                   nullptr);
  ::CloseHandle(file);
  if (!ok) {
    output->assign("{}");
    return false;
  }
  output->resize(read);
  return true;
}

bool WriteTextFile(const std::wstring& path, const std::string& contents) {
  HANDLE file = ::CreateFileW(path.c_str(), GENERIC_WRITE, FILE_SHARE_READ,
                              nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL,
                              nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return false;
  }
  DWORD written = 0;
  const BOOL ok =
      contents.empty()
          ? TRUE
          : ::WriteFile(file, contents.data(),
                        static_cast<DWORD>(contents.size()), &written,
                        nullptr);
  ::CloseHandle(file);
  return ok && static_cast<size_t>(written) == contents.size();
}

bool AppendMarkerFields(
    const std::wstring& marker_path,
    const std::vector<std::pair<std::string, std::string>>& fields) {
  std::string json;
  ReadTextFile(marker_path, &json);
  const size_t end = json.find_last_of('}');
  if (end == std::string::npos) {
    json = "{}";
  } else {
    json.erase(end);
  }

  bool has_field = false;
  for (const char ch : json) {
    if (ch != '{' && ch != ' ' && ch != '\r' && ch != '\n' && ch != '\t') {
      has_field = true;
      break;
    }
  }

  for (const auto& field : fields) {
    if (has_field) {
      json += ",";
    }
    json += "\n  ";
    json += JsonString(field.first);
    json += ": ";
    json += field.second;
    has_field = true;
  }
  json += "\n}";
  return WriteTextFile(marker_path, json);
}

std::wstring QuoteArg(const std::wstring& arg) {
  if (arg.empty()) {
    return L"\"\"";
  }
  bool needs_quotes = false;
  for (const wchar_t ch : arg) {
    if (ch == L' ' || ch == L'\t' || ch == L'"' || ch == L'&') {
      needs_quotes = true;
      break;
    }
  }
  if (!needs_quotes) {
    return arg;
  }

  std::wstring result = L"\"";
  int backslashes = 0;
  for (const wchar_t ch : arg) {
    if (ch == L'\\') {
      backslashes++;
      continue;
    }
    if (ch == L'"') {
      result.append(static_cast<size_t>(backslashes * 2 + 1), L'\\');
      result.push_back(ch);
      backslashes = 0;
      continue;
    }
    result.append(static_cast<size_t>(backslashes), L'\\');
    backslashes = 0;
    result.push_back(ch);
  }
  result.append(static_cast<size_t>(backslashes * 2), L'\\');
  result.push_back(L'"');
  return result;
}

std::wstring BuildCommandLine(const std::wstring& executable,
                              const std::vector<std::wstring>& args) {
  std::wstring command_line = QuoteArg(executable);
  for (const std::wstring& arg : args) {
    command_line.push_back(L' ');
    command_line += QuoteArg(arg);
  }
  return command_line;
}

struct ParsedArgs {
  std::wstring marker_path;
  DWORD parent_pid = 0;
  std::wstring installer_path;
  // 要拉回来的 fushi.exe 绝对路径。BUG-1786：launcher 现在从**安装目录之外**的副本
  // 运行（否则它自己占着 {app}\fushi_update_launcher.exe，Inno 装到这个文件必然
  // DeleteFile code 5、静默 Abort、整包回滚），所以「同目录找 fushi.exe」这个旧判据
  // 在副本处失效，必须由 app 显式下发。空 = 老调用方，回退同目录（向后兼容）。
  std::wstring app_exe_path;
  // 安装目录以普通权限写不进去（手动提权装进 Program Files）时由 app 下发 --elevate：
  // 只把安装器经 UAC 提权，launcher 自己保持普通权限，装完再以普通权限拉回 app。
  bool elevate_installer = false;
  // --installer-sha256：发布方公布的安装包 SHA-256（小写十六进制）。提权路径必须有它，
  // 见 LockAndVerifyInstaller（BUG-3567）。
  std::wstring installer_sha256;
  std::vector<std::wstring> installer_args;
};

bool ParseArgs(int argc, wchar_t** argv, ParsedArgs* parsed) {
  int i = 1;
  while (i < argc) {
    const std::wstring arg = argv[i];
    if (arg == L"--") {
      i++;
      break;
    }
    if (arg == L"--marker" && i + 1 < argc) {
      parsed->marker_path = argv[i + 1];
      i += 2;
      continue;
    }
    if (arg == L"--parent-pid" && i + 1 < argc) {
      parsed->parent_pid = static_cast<DWORD>(_wtoi(argv[i + 1]));
      i += 2;
      continue;
    }
    if (arg == L"--installer" && i + 1 < argc) {
      parsed->installer_path = argv[i + 1];
      i += 2;
      continue;
    }
    if (arg == L"--app-exe" && i + 1 < argc) {
      parsed->app_exe_path = argv[i + 1];
      i += 2;
      continue;
    }
    if (arg == L"--elevate") {
      parsed->elevate_installer = true;
      i += 1;
      continue;
    }
    if (arg == L"--installer-sha256" && i + 1 < argc) {
      parsed->installer_sha256 = argv[i + 1];
      i += 2;
      continue;
    }
    return false;
  }
  for (; i < argc; i++) {
    parsed->installer_args.push_back(argv[i]);
  }
  return !parsed->marker_path.empty() && parsed->parent_pid > 0 &&
         !parsed->installer_path.empty();
}

void MarkLaunchFailed(const std::wstring& marker_path,
                      const std::string& error) {
  AppendMarkerFields(marker_path,
                     {{"installerLaunchSucceeded", "false"},
                      {"installerLaunchFailedAt", JsonString(NowIsoUtc())},
                      {"launchError", JsonString(error)}});
}

// Decides what to record (and that we keep going) when OpenProcess for the
// parent PID returns nullptr.
//
// OpenProcess(SYNCHRONIZE) here exists ONLY to obtain a wait handle so we can
// block on the old fushi.exe exiting before launching Inno. A failure to open
// that handle is never proof that the old process is still running, and this
// launcher is a detached process whose exit code nobody reads -- so abandoning
// the install on such a failure silently strands an already-downloaded update
// with no recovery path. We therefore ALWAYS continue:
//   * ERROR_INVALID_PARAMETER (87) -- the PID no longer maps to a live process,
//     which additionally PROVES the parent has already exited; record
//     parentExitObserved=true.
//   * Any other code (e.g. ERROR_ACCESS_DENIED 5, transient errors) -- we could
//     not prove the parent is alive and could not arrange a wait, so record
//     parentExitObserved=false plus the diagnostic error, but still fall through
//     to WaitForMutexReleased (the downstream bounded safety wait) and the
//     AppMutex-guarded installer instead of failing.
struct ParentOpenFailureOutcome {
  bool parent_exit_proven;  // Only ERROR_INVALID_PARAMETER proves prior exit.
};

ParentOpenFailureOutcome ClassifyParentOpenFailure(DWORD error) {
  return ParentOpenFailureOutcome{
      /*parent_exit_proven=*/error == ERROR_INVALID_PARAMETER};
}

// Waits (bounded) for the old fushi.exe parent to exit, recording the outcome
// in the marker. This step is best-effort and NEVER abandons the install: see
// ClassifyParentOpenFailure for why an OpenProcess failure is not a fatal error.
// On a genuine wait timeout we still proceed -- the downstream mutex-release
// poll and the installer's own AppMutex check are the real gate.
void WaitForParentExit(const ParsedArgs& args) {
  HANDLE parent = ::OpenProcess(SYNCHRONIZE, FALSE, args.parent_pid);
  if (parent == nullptr) {
    const DWORD error = ::GetLastError();
    const ParentOpenFailureOutcome outcome = ClassifyParentOpenFailure(error);
    if (outcome.parent_exit_proven) {
      AppendMarkerFields(args.marker_path,
                         {{"parentExitObserved", "true"},
                          {"parentExitObservedAt", JsonString(NowIsoUtc())}});
    } else {
      // Could not open or wait on the parent, but never abandon the install:
      // record the diagnostic and proceed to the mutex-release wait + installer.
      AppendMarkerFields(
          args.marker_path,
          {{"parentExitObserved", "false"},
           {"parentExitObservedAt", JsonString(NowIsoUtc())},
           {"parentOpenFailed", "true"},
           {"parentOpenError",
            JsonString(FormatErrorMessage(error, "OpenProcess parent"))}});
    }
    return;
  }

  const DWORD wait = ::WaitForSingleObject(parent, kParentExitTimeoutMs);
  ::CloseHandle(parent);
  const bool observed = wait == WAIT_OBJECT_0;
  AppendMarkerFields(args.marker_path,
                     {{"parentExitObserved", observed ? "true" : "false"},
                      {"parentExitObservedAt", JsonString(NowIsoUtc())}});
  if (!observed) {
    // The wait genuinely timed out: the old process is still alive after the
    // full timeout. Record it for diagnostics, but still proceed -- the
    // mutex-release poll and the installer's own AppMutex check remain the
    // gate, and abandoning here would strand the downloaded update for no gain.
    AppendMarkerFields(
        args.marker_path,
        {{"parentExitTimedOut", "true"},
         {"parentExitTimedOutAt", JsonString(NowIsoUtc())},
         {"parentExitTimedOutError",
          JsonString(
              "Timed out waiting for the Fushi parent process to exit")}});
  }
}

// Returns true once FushiSingleInstanceMutex is no longer present, or false
// if it is still held after kMutexReleaseTimeoutMs. OpenMutexW succeeds (and
// must then be closed) only while some process still holds the named mutex;
// ERROR_FILE_NOT_FOUND means it is gone. We never create the mutex here, so
// probing cannot itself keep the app "running".
bool WaitForMutexReleased() {
  const DWORD deadline = ::GetTickCount() + kMutexReleaseTimeoutMs;
  for (;;) {
    HANDLE mutex = ::OpenMutexW(SYNCHRONIZE, FALSE, kFushiSingleInstanceMutex);
    if (mutex == nullptr) {
      return true;  // Mutex released (or never existed): safe to launch Inno.
    }
    ::CloseHandle(mutex);
    if (static_cast<LONG>(deadline - ::GetTickCount()) <= 0) {
      return false;  // Still held after the timeout; fall through anyway.
    }
    ::Sleep(kMutexPollIntervalMs);
  }
}

// 安装器退出后把 app 拉回来所需的一切。见 RelaunchAppIfInstallerFailed。
struct InstallerRun {
  DWORD pid = 0;
  HANDLE process = nullptr;
};

// 只读、拒绝他人写 / 删 / 改名地打开的安装包。析构时放开（launcher 退出前一直握着）。
struct InstallerFileLock {
  InstallerFileLock() = default;
  InstallerFileLock(const InstallerFileLock&) = delete;
  InstallerFileLock& operator=(const InstallerFileLock&) = delete;
  ~InstallerFileLock() {
    if (handle != INVALID_HANDLE_VALUE) ::CloseHandle(handle);
  }
  HANDLE handle = INVALID_HANDLE_VALUE;
  // 由句柄解析出的真实路径（穿过所有 junction / 符号链接）。提权启动用它而不是
  // app 下发的原始路径：原始路径的某一级若是 junction，校验后可以被改指到别处。
  std::wstring final_path;
};

bool IsLowerHexSha256(const std::wstring& value) {
  if (value.size() != 64) return false;
  for (const wchar_t ch : value) {
    if (!((ch >= L'0' && ch <= L'9') || (ch >= L'a' && ch <= L'f'))) {
      return false;
    }
  }
  return true;
}

// 对已打开的 [file] 从头算 SHA-256，输出小写十六进制。
bool Sha256OfHandle(HANDLE file, std::wstring* hex, std::string* error) {
  LARGE_INTEGER zero = {};
  if (!::SetFilePointerEx(file, zero, nullptr, FILE_BEGIN)) {
    *error = LastErrorMessage("SetFilePointerEx installer");
    return false;
  }
  BCRYPT_ALG_HANDLE algorithm = nullptr;
  NTSTATUS status = ::BCryptOpenAlgorithmProvider(
      &algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0);
  if (!BCRYPT_SUCCESS(status)) {
    *error = "BCryptOpenAlgorithmProvider failed (" +
             std::to_string(static_cast<long>(status)) + ")";
    return false;
  }
  BCRYPT_HASH_HANDLE hash = nullptr;
  status = ::BCryptCreateHash(algorithm, &hash, nullptr, 0, nullptr, 0, 0);
  if (!BCRYPT_SUCCESS(status)) {
    ::BCryptCloseAlgorithmProvider(algorithm, 0);
    *error = "BCryptCreateHash failed (" +
             std::to_string(static_cast<long>(status)) + ")";
    return false;
  }
  std::vector<unsigned char> buffer(1 << 20);
  bool ok = true;
  for (;;) {
    DWORD read = 0;
    if (!::ReadFile(file, buffer.data(), static_cast<DWORD>(buffer.size()),
                    &read, nullptr)) {
      *error = LastErrorMessage("ReadFile installer");
      ok = false;
      break;
    }
    if (read == 0) break;
    status = ::BCryptHashData(hash, buffer.data(), read, 0);
    if (!BCRYPT_SUCCESS(status)) {
      *error = "BCryptHashData failed (" +
               std::to_string(static_cast<long>(status)) + ")";
      ok = false;
      break;
    }
  }
  unsigned char digest[32] = {};
  if (ok) {
    status = ::BCryptFinishHash(hash, digest, sizeof(digest), 0);
    if (!BCRYPT_SUCCESS(status)) {
      *error = "BCryptFinishHash failed (" +
               std::to_string(static_cast<long>(status)) + ")";
      ok = false;
    }
  }
  ::BCryptDestroyHash(hash);
  ::BCryptCloseAlgorithmProvider(algorithm, 0);
  if (!ok) return false;
  static const wchar_t kHex[] = L"0123456789abcdef";
  hex->clear();
  for (const unsigned char byte : digest) {
    hex->push_back(kHex[byte >> 4]);
    hex->push_back(kHex[byte & 0x0f]);
  }
  return true;
}

// 去掉 GetFinalPathNameByHandleW 的 `\\?\` 前缀，换回 ShellExecuteExW 认的普通形式。
std::wstring StripExtendedPathPrefix(const std::wstring& path) {
  static const std::wstring kUnc = L"\\\\?\\UNC\\";
  static const std::wstring kLocal = L"\\\\?\\";
  if (path.compare(0, kUnc.size(), kUnc) == 0) {
    return L"\\\\" + path.substr(kUnc.size());
  }
  if (path.compare(0, kLocal.size(), kLocal) == 0) {
    return path.substr(kLocal.size());
  }
  return path;
}

// 提权前的完整性门（BUG-3567）。安装包在用户可写的 updates 目录里，同用户的任何进程
// 都能在「app 校验过」与「UAC 拉起」之间把它换掉，换成什么都会以管理员身份运行。所以：
// 1. 只读打开、共享模式只给 FILE_SHARE_READ——从此刻起没人能写它、删它、给它改名，
//    它所在的各级目录也因为里面有打开的文件而改不了名；
// 2. 握着这个句柄重算 SHA-256，与 app 下发的发布方哈希比对；
// 3. 用句柄解析出的真实路径去提权启动，并一直握着句柄直到 launcher 退出（安装器自己
//    读 setup 数据、映像加载都只要读共享，不受影响）。
bool LockAndVerifyInstaller(const ParsedArgs& args, InstallerFileLock* lock) {
  auto fail = [&](const std::string& error) {
    AppendMarkerFields(args.marker_path,
                       {{"installerIntegrityCheckFailed", "true"}});
    MarkLaunchFailed(args.marker_path, error);
    return false;
  };
  if (!IsLowerHexSha256(args.installer_sha256)) {
    return fail(
        "Refusing to elevate the installer: no valid --installer-sha256 "
        "digest was provided");
  }
  lock->handle = ::CreateFileW(args.installer_path.c_str(), GENERIC_READ,
                               FILE_SHARE_READ, nullptr, OPEN_EXISTING,
                               FILE_ATTRIBUTE_NORMAL | FILE_FLAG_SEQUENTIAL_SCAN,
                               nullptr);
  if (lock->handle == INVALID_HANDLE_VALUE) {
    return fail(LastErrorMessage("CreateFile installer (exclusive read)"));
  }
  std::wstring actual;
  std::string error;
  if (!Sha256OfHandle(lock->handle, &actual, &error)) return fail(error);
  if (actual != args.installer_sha256) {
    return fail("Refusing to elevate the installer: SHA-256 mismatch (expected " +
                ToUtf8(args.installer_sha256) + ", got " + ToUtf8(actual) + ")");
  }
  std::vector<wchar_t> buffer(MAX_PATH);
  for (;;) {
    const DWORD length = ::GetFinalPathNameByHandleW(
        lock->handle, buffer.data(), static_cast<DWORD>(buffer.size()),
        FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
    if (length == 0) {
      return fail(LastErrorMessage("GetFinalPathNameByHandle installer"));
    }
    if (length < buffer.size()) {
      lock->final_path =
          StripExtendedPathPrefix(std::wstring(buffer.data(), length));
      break;
    }
    buffer.resize(static_cast<size_t>(length) + 1);
  }
  AppendMarkerFields(args.marker_path,
                     {{"installerIntegrityVerified", "true"}});
  return true;
}

// UAC 同意框的前台锚点（BUG-3567）。consent 只在发起方传入的 hwnd 处于前台时才直接
// 弹出，否则只在任务栏闪一个盾牌——而此刻 app 已经退出，launcher 本身没有窗口，用户
// 看到的就是「Fushi 关掉了、什么都没发生」。Windows 前台锁规则下，一个后台进程能
// SetForegroundWindow 只有几种情形：它是前台进程、前台进程用 AllowSetForegroundWindow
// 把权限让给了它、或当前根本没有前台窗口。app 在退出前对 launcher 的 pid 调了
// AllowSetForegroundWindow（platform_updater.dart），所以这里建一个 1x1 的不抢眼弹出
// 窗口并把它置前台，作为 ShellExecuteExW 的 hwnd。拿不到前台也照常发起提权（退化为
// 任务栏闪烁，与没有锚点时一样），结果记进 marker 供诊断。
class ForegroundAnchor {
 public:
  ForegroundAnchor() {
    HINSTANCE instance = ::GetModuleHandleW(nullptr);
    WNDCLASSW window_class = {};
    window_class.lpfnWndProc = ::DefWindowProcW;
    window_class.hInstance = instance;
    window_class.lpszClassName = kClassName;
    ::RegisterClassW(&window_class);
    const int x = ::GetSystemMetrics(SM_CXSCREEN) / 2;
    const int y = ::GetSystemMetrics(SM_CYSCREEN) / 2;
    hwnd_ = ::CreateWindowExW(WS_EX_TOOLWINDOW, kClassName, L"Fushi",
                              WS_POPUP, x, y, 1, 1, nullptr, nullptr,
                              instance, nullptr);
    if (hwnd_ == nullptr) return;
    ::ShowWindow(hwnd_, SW_SHOWNORMAL);
    ::SetForegroundWindow(hwnd_);
    foreground_ = ::GetForegroundWindow() == hwnd_;
  }
  ForegroundAnchor(const ForegroundAnchor&) = delete;
  ForegroundAnchor& operator=(const ForegroundAnchor&) = delete;
  ~ForegroundAnchor() {
    if (hwnd_ != nullptr) ::DestroyWindow(hwnd_);
  }
  HWND hwnd() const { return hwnd_; }
  bool foreground() const { return foreground_; }

 private:
  static constexpr wchar_t kClassName[] = L"FushiUpdateUacAnchor";
  HWND hwnd_ = nullptr;
  bool foreground_ = false;
};

// 安装器的参数串（不含可执行文件本身）。ShellExecuteExW 把可执行与参数分开传。
std::wstring BuildArgumentString(const std::vector<std::wstring>& args) {
  std::wstring result;
  for (const std::wstring& arg : args) {
    if (!result.empty()) result.push_back(L' ');
    result += QuoteArg(arg);
  }
  return result;
}

// 经 UAC 提权启动安装器。CreateProcessW 无法跨越完整性级别，必须走 ShellExecuteExW
// 的 runas 动词；SEE_MASK_NOCLOSEPROCESS 让我们照样拿到进程句柄，后续「等安装器结束
// → 把 app 拉回来」逻辑与非提权路径完全一致。用户在 UAC 里点「否」时返回
// ERROR_CANCELLED，按启动失败处理（app 由 EnsureAppBack 拉回，并在 marker 里留因）。
bool LaunchInstallerElevated(const ParsedArgs& args, InstallerRun* run,
                             InstallerFileLock* lock) {
  if (!LockAndVerifyInstaller(args, lock)) return false;
  const std::wstring parameters = BuildArgumentString(args.installer_args);
  const ForegroundAnchor anchor;
  AppendMarkerFields(
      args.marker_path,
      {{"installerElevationForeground", anchor.foreground() ? "true" : "false"}});
  SHELLEXECUTEINFOW info = {};
  info.cbSize = sizeof(info);
  info.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC;
  info.hwnd = anchor.hwnd();
  info.lpVerb = L"runas";
  info.lpFile = lock->final_path.c_str();
  info.lpParameters = parameters.c_str();
  info.nShow = SW_SHOWNORMAL;
  if (!::ShellExecuteExW(&info)) {
    const DWORD error = ::GetLastError();
    AppendMarkerFields(args.marker_path,
                       {{"installerElevationDeclined",
                         error == ERROR_CANCELLED ? "true" : "false"}});
    MarkLaunchFailed(args.marker_path,
                     FormatErrorMessage(error, "ShellExecuteEx runas Inno"));
    return false;
  }
  run->process = info.hProcess;
  run->pid = info.hProcess != nullptr ? ::GetProcessId(info.hProcess) : 0;
  return true;
}

bool LaunchInstaller(const ParsedArgs& args, InstallerRun* run,
                     InstallerFileLock* lock) {
  if (args.elevate_installer) {
    AppendMarkerFields(args.marker_path,
                       {{"installerElevationRequested", "true"}});
    return LaunchInstallerElevated(args, run, lock);
  }
  std::wstring command_line =
      BuildCommandLine(args.installer_path, args.installer_args);
  STARTUPINFOW startup = {};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION process = {};
  const BOOL ok = ::CreateProcessW(
      args.installer_path.c_str(), command_line.data(), nullptr, nullptr, FALSE,
      CREATE_NEW_PROCESS_GROUP, nullptr, nullptr, &startup, &process);
  if (!ok) {
    MarkLaunchFailed(args.marker_path, LastErrorMessage("CreateProcess Inno"));
    return false;
  }
  run->pid = process.dwProcessId;
  // 句柄留着：安装结束后要据它判断该不该把 app 拉回来（见 EnsureAppBack）。
  run->process = process.hProcess;
  ::CloseHandle(process.hThread);
  return true;
}

// 单实例互斥体在不在？在 = 已经有一个 Fushi 活着。
bool SingleInstanceMutexHeld() {
  HANDLE mutex = ::OpenMutexW(SYNCHRONIZE, FALSE, kFushiSingleInstanceMutex);
  if (mutex == nullptr) return false;
  ::CloseHandle(mutex);
  return true;
}

// 命名互斥体是否存在（不创建，不延活）。提权进程建的互斥体对普通权限 OpenMutexW
// 会返回 ERROR_ACCESS_DENIED，同样视为存在（与 main.cpp InstallInProgress 同口径）。
bool NamedMutexExists(const wchar_t* name) {
  HANDLE mutex = ::OpenMutexW(SYNCHRONIZE, FALSE, name);
  if (mutex != nullptr) {
    ::CloseHandle(mutex);
    return true;
  }
  return ::GetLastError() == ERROR_ACCESS_DENIED;
}

// 是否有另一份 Inno 安装器正在运行或替换目录（BUG-6965）。
bool InstallOrSetupInProgress() {
  return NamedMutexExists(kInstallInProgressMutex) ||
         NamedMutexExists(kSetupInProgressMutex);
}

// 有界等待别的安装器（手动打开的安装包）整个退出。返回 true = 现在没有安装在进行；
// [deferred] 记下是否真的等过。停在向导页也算在途，所以上限与等自己拉起的安装器相同。
bool WaitForActiveInstallToFinish(const std::wstring& marker_path,
                                  DWORD timeout_ms, bool* deferred) {
  if (!InstallOrSetupInProgress()) return true;
  *deferred = true;
  AppendMarkerFields(marker_path,
                     {{"appRelaunchDeferredToActiveInstall", "true"},
                      {"appRelaunchDeferredAt", JsonString(NowIsoUtc())}});
  const DWORD deadline = ::GetTickCount() + timeout_ms;
  while (InstallOrSetupInProgress()) {
    if (static_cast<LONG>(deadline - ::GetTickCount()) <= 0) {
      AppendMarkerFields(marker_path,
                         {{"activeInstallWaitTimedOut", "true"},
                          {"activeInstallWaitFinishedAt",
                           JsonString(NowIsoUtc())}});
      return false;
    }
    ::Sleep(kMutexPollIntervalMs);
  }
  AppendMarkerFields(
      marker_path,
      {{"activeInstallWaitTimedOut", "false"},
       {"activeInstallWaitFinishedAt", JsonString(NowIsoUtc())}});
  return true;
}

// BUG-6965：launcher 自身单实例守卫。持有期间阻止第二份 fushi_update_launcher
// 并发覆写 update-handoff.json 或拉起第二份 Inno Setup；若前任已异常退出遗留
// WAIT_ABANDONED 互斥体，允许本实例接管。
class LauncherSingleInstanceGuard {
 public:
  LauncherSingleInstanceGuard() {
    ::SetLastError(ERROR_SUCCESS);
    handle_ = ::CreateMutexW(nullptr, TRUE, kUpdateLauncherMutex);
    if (handle_ == nullptr) {
      // ERROR_ACCESS_DENIED = 另一份（更高权限）launcher 已在运行。
      owns_ = false;
      return;
    }
    if (::GetLastError() != ERROR_ALREADY_EXISTS) {
      owns_ = true;
      return;
    }
    const DWORD wait = ::WaitForSingleObject(handle_, 0);
    owns_ = wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED;
    if (!owns_) {
      ::CloseHandle(handle_);
      handle_ = nullptr;
    }
  }

  ~LauncherSingleInstanceGuard() {
    if (owns_ && handle_ != nullptr) {
      ::ReleaseMutex(handle_);
    }
    if (handle_ != nullptr) {
      ::CloseHandle(handle_);
    }
  }

  LauncherSingleInstanceGuard(const LauncherSingleInstanceGuard&) = delete;
  LauncherSingleInstanceGuard& operator=(const LauncherSingleInstanceGuard&) =
      delete;

  bool owns() const { return owns_; }

 private:
  HANDLE handle_ = nullptr;
  bool owns_ = false;
};

// 等 app 自己回来（安装成功时由 .iss 的 [Run] 条目拉起，实测 /VERYSILENT 下照常执行）。
// Flutter 冷启到创建互斥体要一两秒，所以给一个有界的观察窗口而不是一次性判断。
bool WaitForAppAlive(DWORD timeout_ms) {
  const DWORD deadline = ::GetTickCount() + timeout_ms;
  for (;;) {
    if (SingleInstanceMutexHeld()) return true;
    if (static_cast<LONG>(deadline - ::GetTickCount()) <= 0) return false;
    ::Sleep(kMutexPollIntervalMs);
  }
}

// 要拉回来的 fushi.exe。[explicit_path] 由 app 经 --app-exe 下发（BUG-1786 起
// launcher 从安装目录外的副本运行，副本同目录没有 fushi.exe）；为空时回退到
// 「与 launcher 同目录」的旧判据，保证老调用方与手工执行仍可用。
std::wstring AppExecutablePath(const std::wstring& explicit_path) {
  if (!explicit_path.empty()) return explicit_path;
  wchar_t buffer[MAX_PATH] = {0};
  const DWORD length = ::GetModuleFileNameW(nullptr, buffer, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) return std::wstring();
  std::wstring path(buffer, length);
  const size_t slash = path.find_last_of(L"\\/");
  if (slash == std::wstring::npos) return std::wstring();
  return path.substr(0, slash + 1) + L"fushi.exe";
}

bool StartApp(const std::wstring& executable) {
  std::wstring command_line = QuoteArg(executable);
  STARTUPINFOW startup = {};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION process = {};
  const BOOL ok = ::CreateProcessW(executable.c_str(), command_line.data(),
                                   nullptr, nullptr, FALSE, 0, nullptr, nullptr,
                                   &startup, &process);
  if (!ok) return false;
  ::CloseHandle(process.hThread);
  ::CloseHandle(process.hProcess);
  return true;
}

// 更新链路的最后一环：**保证 app 回来**。
//
// 在此之前，这条链上没有任何一环对「app 还活着」负责。app 为了让出文件锁主动 exit(0)，
// 安装器只要没走到成功路径（PrepareToInstall 中止、复制阶段 DeleteFile 失败后回滚、
// 用户取消、setup 自己崩溃），[Run] 条目就不会执行，于是 Fushi 从用户桌面上**静默消失**，
// 而 /SUPPRESSMSGBOXES 连失败原因都吞掉了。用户现场：2026-08-16 起连续五次更新如此，
// 版本卡在三天前（BUG-1708）。
//
// 判据刻意不是「Inno 退出码等于几」——退出码语义随版本和失败类型漂移，枚举它等于给每种
// 失败加一条特例。只问一件事：安装器结束后，还有没有 Fushi 活着？没有就拉起来。
// 安装成功时 [Run] 已经把新版拉起来，互斥体被持有，这里自然什么都不做，不会有双实例。
void EnsureAppBack(const ParsedArgs& args, DWORD installer_exit_code,
                   bool installer_exit_observed) {
  // BUG-6965：另一份安装器（SetupMutex / 安装门）还在时绝不拉起 fushi.exe——它静态导入
  // libmpv-2.dll 与 120+ 个 fbd*.dll，在进 wWinMain 检查 InstallInProgress 之前就会被
  // OS Loader 弹 STATUS_DLL_NOT_FOUND。但也不能就此撒手：那份安装器可能被用户取消，
  // 它的 [Run] 就不会执行，而 app 已经为这次更新退出了。所以等它结束，再照同一个判据
  // 看 app 回来没有；观察窗口里又冒出新的安装器就再等一轮。
  bool deferred = false;
  for (;;) {
    if (!WaitForActiveInstallToFinish(args.marker_path, kInstallerExitTimeoutMs,
                                      &deferred)) {
      return;
    }
    // 自己提权拉起的安装器带 /FUSHINORELAUNCH 跳过 [Run]，没有人会自己回来：只看一眼
    // 就拉起，不白等观察窗口。等过别人的安装器则不同，它的 [Run] 可能正在拉起新版。
    if (args.elevate_installer && !deferred
            ? SingleInstanceMutexHeld()
            : WaitForAppAlive(kAppRelaunchWaitMs)) {
      AppendMarkerFields(args.marker_path,
                         {{"appAliveAfterInstaller", "true"},
                          {"appAliveCheckedAt", JsonString(NowIsoUtc())}});
      return;
    }
    if (!InstallOrSetupInProgress()) break;
  }
  const std::wstring app = AppExecutablePath(args.app_exe_path);
  const bool started = !app.empty() && StartApp(app);
  AppendMarkerFields(
      args.marker_path,
      {{"appAliveAfterInstaller", "false"},
       {"appAliveCheckedAt", JsonString(NowIsoUtc())},
       {"installerExitObserved", installer_exit_observed ? "true" : "false"},
       {"installerExitCode", std::to_string(installer_exit_code)},
       {"appRelaunchedByLauncher", started ? "true" : "false"},
       {"appRelaunchPath", JsonString(ToUtf8(app))}});
}

}  // namespace

int APIENTRY wWinMain(HINSTANCE, HINSTANCE, wchar_t*, int) {
  int argc = 0;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return 2;
  }

  ParsedArgs args;
  const bool parsed = ParseArgs(argc, argv, &args);
  ::LocalFree(argv);
  if (!parsed) {
    return 2;
  }

  // BUG-6965：另一份 launcher 仍在运行 → 立即退出，不写 marker（避免污染在途交接记录）、
  // 不拉第二份安装器；把 app 拉回来由在途的那份 launcher 负责。
  // 退出码用 6（与 TODO-600 退役的旧退出码 3 区分）。
  // 只有安装器在途、没有 launcher 在途时不在这里退出：本进程是唯一对「app 回来」负责的
  // 一环，走到下面拉安装器之前的那处检查，等那份安装器结束再收尾。
  LauncherSingleInstanceGuard launcher_guard;
  if (!launcher_guard.owns()) {
    return 6;
  }

  AppendMarkerFields(args.marker_path,
                     {{"launcherStartedAt", JsonString(NowIsoUtc())},
                      {"launcherPid",
                       std::to_string(::GetCurrentProcessId())},
                      {"parentProcessId", std::to_string(args.parent_pid)}});

  // Best-effort, bounded wait for the old parent to exit. This never aborts the
  // install (an OpenProcess failure or wait timeout is recorded but not fatal),
  // because the launcher is detached and the installer is AppMutex-guarded.
  WaitForParentExit(args);

  // Close the "only waited on the parent PID" blind spot: a second fushi.exe
  // or a leftover WebView2 child can still hold the mutex after the parent
  // dies. Wait (bounded) for it to be released before launching Inno.
  const bool mutex_released = WaitForMutexReleased();
  AppendMarkerFields(
      args.marker_path,
      {{"launcherMutexReleased", mutex_released ? "true" : "false"},
       {"launcherMutexCheckedAt", JsonString(NowIsoUtc())}});

  // BUG-6965：已有另一份安装器（如手动打开的安装包）在途，或等旧进程退出期间（最长 130s）
  // 启动了一份，绝不再拉起第二份安装器。app 已经退出，由 EnsureAppBack 等那份安装器结束
  // 后确认 app 回来（用户取消它时没有别人会拉）。
  if (InstallOrSetupInProgress()) {
    AppendMarkerFields(
        args.marker_path,
        {{"installerLaunchDeferredToActiveInstall", "true"},
         {"installerLaunchDeferredAt", JsonString(NowIsoUtc())}});
    EnsureAppBack(args, /*installer_exit_code=*/0,
                  /*installer_exit_observed=*/false);
    return 6;
  }

  InstallerRun run;
  // 提权路径下锁住安装包直到本进程退出（析构放开），见 LockAndVerifyInstaller。
  InstallerFileLock installer_lock;
  if (!LaunchInstaller(args, &run, &installer_lock)) {
    // 安装器根本没起来：app 已经为这次更新退出了，必须把它拉回来，否则用户的 Fushi
    // 就这么没了（本函数的调用方是分离进程，没有人会看这个返回码）。
    EnsureAppBack(args, /*installer_exit_code=*/0,
                  /*installer_exit_observed=*/false);
    return 4;
  }

  AppendMarkerFields(args.marker_path,
                     {{"installerLaunchSucceeded", "true"},
                      {"installerLaunchedAt", JsonString(NowIsoUtc())},
                      {"installerPid", std::to_string(run.pid)}});

  // Only a signaled installer handle proves its copy/rollback phase is over.
  // On timeout or a failed wait, restarting the app could execute a partially
  // replaced bundle and lock files the installer is still changing.
  DWORD exit_code = 0;
  bool exit_observed = false;
  DWORD wait_result = WAIT_FAILED;
  DWORD wait_error = ERROR_INVALID_HANDLE;
  if (run.process != nullptr) {
    wait_result = ::WaitForSingleObject(run.process, kInstallerExitTimeoutMs);
    wait_error = wait_result == WAIT_FAILED ? ::GetLastError() : ERROR_SUCCESS;
    exit_observed = wait_result == WAIT_OBJECT_0;
    if (exit_observed && !::GetExitCodeProcess(run.process, &exit_code)) {
      exit_code = 0;
    }
    ::CloseHandle(run.process);
    run.process = nullptr;
  }
  if (!exit_observed) {
    AppendMarkerFields(
        args.marker_path,
        {{"installerExitObserved", "false"},
         {"installerWaitFinishedAt", JsonString(NowIsoUtc())},
         {"installerWaitResult", std::to_string(wait_result)},
         {"installerWaitTimedOut", wait_result == WAIT_TIMEOUT ? "true" : "false"},
         {"installerWaitError", std::to_string(wait_error)}});
    // The installer remains responsible for its own lifecycle and successful
    // [Run] action. Do not terminate it or launch into an unconfirmed bundle.
    return 5;
  }
  AppendMarkerFields(args.marker_path,
                     {{"installerExitedAt", JsonString(NowIsoUtc())},
                      {"installerExitObserved", "true"},
                      {"installerExitCode", std::to_string(exit_code)}});
  EnsureAppBack(args, exit_code, exit_observed);
  return 0;
}
