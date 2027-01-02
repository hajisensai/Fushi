#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <shellapi.h>
#include <windows.h>
#include <audiopolicy.h>
#include <mmdeviceapi.h>
#include <wrl/client.h>

#include <cstdio>
#include <cwctype>
#include <memory>
#include <string>
#include <vector>

#include "crash_dump.h"
#include "external_video_handoff.h"
#include "flutter_window.h"
#include "hang_watchdog.h"
#include "input_first_message_pump.h"
#include "single_instance_mutex.h"
#include "startup_reveal_policy.h"
#include "tray_icon.h"
#include "startup_trace.h"
#include "utils.h"
#include "window_capture.h"

namespace {

// 从本进程 argv 里挑出第一个「文件」参数（跳过以 `-` 开头的 flag / 调试器注入参数）。
// 这是「用 Fushi 打开视频」时资源管理器 / 命令行传进来的 `"%1"`。只做字符串级判定，
// 真正的视频扩展名白名单 + 存在性校验仍由首实例 Dart 侧（firstExternalVideoArg +
// File.existsSync）负责——这里转交的是「候选路径」，首实例自行决定是否打开。
std::wstring FirstFileArgFromCommandLine() {
  int argc = 0;
  wchar_t **argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return std::wstring();
  }
  std::wstring file_arg;
  // 跳过 argv[0]（binary 名）。
  for (int i = 1; i < argc; ++i) {
    if (argv[i] == nullptr || argv[i][0] == 0) {
      continue;
    }
    if (argv[i][0] == L'-') {
      continue;  // flag（如调试器注入），不是文件路径。
    }
    file_arg = argv[i];
    break;
  }
  ::LocalFree(argv);
  return file_arg;
}

// TODO-935 BUG: 数据迁移成功后的自动重启（DesktopLifecycleService.restartApp）
// 带的重启标志。必须与 Dart 侧 DesktopLifecycleService.restartMarkerArg 逐字符一致。
// 见到它说明本次启动是「旧进程刚迁完数据、主动拉起的新进程」，而非用户二次点击图标。
constexpr wchar_t kRestartMarkerArg[] = L"--fushi-restarted";

// 等旧实例释放单实例互斥量的上界（数据迁移重启 / 首实例正在退出 / 窗口尚未出现三处
// 共用）。下限由 Dart 侧退出看门狗推出：main.dart 的 `_exitWatchdogTimeout` = 退出链
// 各串行步骤超时之和 + 余量（当前约 14.1s），退出中的旧进程最长活这么久；本上界必须
// 再留出进程拆除的余量，否则退出链拖满时这里先超时，把文件转交给一个马上就没的进程。
// 守卫 test/platform/exit_watchdog_runner_wait_guard_test.dart 把两者钉在一起。
constexpr DWORD kPreviousInstanceWaitMs = 20000;

// BUG-4028：安装器替换安装目录期间持有的「请勿启动」门（fushi.iss 的
// FushiInstallGateMutexName，PrepareToInstall 清场之前建、ssPostInstall 放开）。名字两侧
// 必须逐字一致，守卫 test/build/windows_installer_launch_gate_guard_test.dart 钉住。
constexpr wchar_t kInstallInProgressMutex[] = L"FushiInstallInProgressMutex";

// 安装器此刻是否正在替换安装目录。
//
// 应用内更新的现场（反馈 umcyzpaebn）：旧实例退出、安装器清场之后，一个由 shell 拉起的
// 新 fushi.exe 把插件 DLL 映射进来，复制阶段 DeleteFile code 5 → 整包回滚 → 半更新态。
// 本进程映像（fushi.exe）与静态链接的插件 DLL 在 wWinMain 之前就已映射，只能**立即退出**
// 让锁随进程消失（安装器的 DeleteFile 自带重试）；等待门放开则会一直占着这些文件，
// 正好把安装卡死。安装成功后 [Run] / launcher 会把新版拉起来，这次启动不会白丢。
//
// 门由安装器建：提权安装时那是管理员令牌建的对象，普通权限 OpenMutexW 会得到
// ERROR_ACCESS_DENIED——拒绝访问同样说明它存在。
bool InstallInProgress() {
  HANDLE gate = ::OpenMutexW(SYNCHRONIZE, FALSE, kInstallInProgressMutex);
  if (gate != nullptr) {
    ::CloseHandle(gate);
    return true;
  }
  return ::GetLastError() == ERROR_ACCESS_DENIED;
}

// 本进程 argv 是否带 [kRestartMarkerArg]（自动重启拉起的新进程）。
bool HasRestartMarker() {
  int argc = 0;
  wchar_t **argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return false;
  }
  bool found = false;
  for (int i = 1; i < argc; ++i) {
    if (argv[i] != nullptr && ::wcscmp(argv[i], kRestartMarkerArg) == 0) {
      found = true;
      break;
    }
  }
  ::LocalFree(argv);
  return found;
}

// TODO-1003: 本进程是否为自动化集成测试 runner。itest harness（tool/run_windows_itest.ps1）
// 在离屏/置屏两模式下都恒设 FUSHI_TEST_HIDDEN（同 win32_window.cpp 的 IsTestHiddenMode）。
// 测试模式下**必须跳过**下面的单实例守卫：测试 runner 本就该以首实例语义启动，哪怕用户
// 自己的 Fushi 正开着；否则守卫会看到用户实例持有 FushiSingleInstanceMutex，走
// FindWindow→前置→return EXIT_SUCCESS 分支，在 Flutter engine 初始化**之前**就退出 →
// flutter_tool 永远拿不到 VM service URI（报 "log reader stopped unexpectedly"，整套
// Windows itest 无法 attach）。跳过是安全的：守卫唯一目的是防两进程共享默认 WebView2
// userDataFolder（BUG-437），而 harness 已用 FUSHI_WEBVIEW2_USER_DATA_FOLDER 把测试
// runner 的 WebView2 profile 隔离开，冲突不存在。生产侧该变量只会被下面的
// EnsureWritableWebView2UserDataFolder 按 exe 路径确定性地设置（BUG-1483），同一
// exe 的多进程仍指向同一目录，守卫职责不变。
bool IsTestRunnerMode() {
  return ::GetEnvironmentVariableW(L"FUSHI_TEST_HIDDEN", nullptr, 0) > 0;
}

// 集成测试 runner 下把本进程的默认音频会话静音：itest 素材是 ffmpeg 生成的
// 440/880 Hz 正弦波（视频轨、查词发音），真 libmpv / just_audio_media_kit 播出来
// 就是持续的「嘟嘟」声。静音在 WASAPI 会话层做，一处覆盖本进程所有播放器，且
// mpv 的 volume / mute 属性、时间轴推进都不受影响（测音量 duck 的用例照样成立）。
// 只作用于本进程（GUID_NULL + 非跨进程会话）：WebView2 在 msedgewebview2 子进程里
// 出声，不在此列。对枚举时已激活的每个输出设备都静音；测试中途插拔出的新设备不覆盖。
class TestRunnerAudioMute {
 public:
  TestRunnerAudioMute() {
    Microsoft::WRL::ComPtr<IMMDeviceEnumerator> enumerator;
    if (FAILED(::CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                  CLSCTX_ALL, IID_PPV_ARGS(&enumerator)))) {
      return;
    }
    Microsoft::WRL::ComPtr<IMMDeviceCollection> devices;
    if (FAILED(enumerator->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE,
                                              &devices))) {
      return;
    }
    UINT count = 0;
    devices->GetCount(&count);
    for (UINT i = 0; i < count; ++i) {
      Microsoft::WRL::ComPtr<IMMDevice> device;
      Microsoft::WRL::ComPtr<IAudioSessionManager> manager;
      Microsoft::WRL::ComPtr<ISimpleAudioVolume> volume;
      if (FAILED(devices->Item(i, &device)) ||
          FAILED(device->Activate(__uuidof(IAudioSessionManager), CLSCTX_ALL,
                                  nullptr, &manager)) ||
          FAILED(manager->GetSimpleAudioVolume(nullptr, FALSE, &volume)) ||
          FAILED(volume->SetMute(TRUE, nullptr))) {
        continue;
      }
      muted_.push_back(std::move(volume));
    }
  }

  // 退出时解除静音：Windows 会按 exe 记住应用音量，不还原的话同一份构建产物
  // 之后手动 `flutter run` 也会是哑的。
  ~TestRunnerAudioMute() {
    for (const Microsoft::WRL::ComPtr<ISimpleAudioVolume> &volume : muted_) {
      volume->SetMute(FALSE, nullptr);
    }
  }

  TestRunnerAudioMute(const TestRunnerAudioMute &) = delete;
  TestRunnerAudioMute &operator=(const TestRunnerAudioMute &) = delete;

 private:
  std::vector<Microsoft::WRL::ComPtr<ISimpleAudioVolume>> muted_;
};

// 开发期与已安装的 Fushi 并存（`flutter run` 热重载时用户还开着自己的 Fushi 在看书）。
// 只在 debug 构建、且显式设了 FUSHI_DEV_SIDE_BY_SIDE 时生效，release 包恒为 false。
// 跳过单实例守卫同样安全，理由与 IsTestRunnerMode 相同：debug exe 在构建目录里，
// 默认 WebView2 userDataFolder（<exe>.WebView2）与已安装实例不是同一个目录。数据根
// 由调用方用 FUSHI_TEST_ROOT 隔离（见 docs/agent/build.md「与已安装版并存的热重载」）。
bool IsDevSideBySideMode() {
#ifdef NDEBUG
  return false;
#else
  return ::GetEnvironmentVariableW(L"FUSHI_DEV_SIDE_BY_SIDE", nullptr, 0) > 0;
#endif
}

// BUG-1483: [dir] 下能否创建文件（进而创建 WebView2 数据目录）。用一次性探针文件
// 实测 ACL，FILE_FLAG_DELETE_ON_CLOSE 保证句柄一关探针即消失，不留垃圾。
bool DirectoryWritable(const std::wstring &dir) {
  const std::wstring probe = dir + L"\\.fushi-webview2-write-probe";
  HANDLE handle = ::CreateFileW(
      probe.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
      FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, nullptr);
  if (handle == INVALID_HANDLE_VALUE) {
    return false;
  }
  ::CloseHandle(handle);
  return true;
}

// BUG-1483: WebView2 不传 userDataFolder 时默认把数据目录建在 exe 旁
// （<exe>.WebView2\EBWebView）。装进 Program Files 这类普通用户不可写的目录后，
// msedgewebview2 建不出数据目录 → 每次启动弹「无法创建数据目录」、阅读器/查词
// WebView 整体不可用。fork 的两个环境创建点（in_app_webview.cpp 默认环境 +
// webview_environment.cpp 自定义环境）都以 FUSHI_WEBVIEW2_USER_DATA_FOLDER 为
// 唯一覆盖入口，所以在引擎起来之前探测一次：
// - 变量已设（itest harness，TODO-1003）→ 原样尊重；
// - exe 旁可写（含既有 <exe>.WebView2 profile 本身可写）→ 什么都不做，存量
//   安装的 profile 位置字节不变（Never break userspace）；
// - 不可写 → 把变量指到 %LOCALAPPDATA%\Fushi\WebView2（与全局查词浮窗的
//   OverlayUserDataFolder 同根不同叶，不会撞 0x8007139F 选项冲突）。
// 值只由 exe 路径与 ACL 决定，同一 exe 的两个进程仍会算出同一目录，单实例
// 守卫（BUG-437）防并发共享的职责不变。
void EnsureWritableWebView2UserDataFolder() {
  if (::GetEnvironmentVariableW(L"FUSHI_WEBVIEW2_USER_DATA_FOLDER", nullptr,
                                0) > 0) {
    return;
  }
  wchar_t exe_path[MAX_PATH];
  const DWORD len = ::GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) {
    return;  // 拿不到 exe 路径：维持默认行为，错误留给 WebView2 自己浮现。
  }
  const std::wstring exe(exe_path, len);
  const size_t slash = exe.find_last_of(L'\\');
  if (slash == std::wstring::npos) {
    return;
  }
  const std::wstring default_folder = exe + L".WebView2";
  const DWORD attrs = ::GetFileAttributesW(default_folder.c_str());
  const bool has_default_dir = attrs != INVALID_FILE_ATTRIBUTES &&
                               (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0;
  // 既有 profile 在就探它自己（它可写即可继续用），否则探 exe 目录
  // （WebView2 需要在这里新建 <exe>.WebView2）。
  if (DirectoryWritable(has_default_dir ? default_folder
                                        : exe.substr(0, slash))) {
    return;
  }
  wchar_t local_appdata[MAX_PATH];
  const DWORD n =
      ::GetEnvironmentVariableW(L"LOCALAPPDATA", local_appdata, MAX_PATH);
  if (n == 0 || n >= MAX_PATH) {
    return;
  }
  std::wstring fallback(local_appdata, n);
  fallback += L"\\Fushi";
  ::CreateDirectoryW(fallback.c_str(), nullptr);
  fallback += L"\\WebView2";
  ::CreateDirectoryW(fallback.c_str(), nullptr);
  ::SetEnvironmentVariableW(L"FUSHI_WEBVIEW2_USER_DATA_FOLDER",
                            fallback.c_str());
}

// 着色器程序磁盘缓存的目录（引擎补丁 engine-program-binary-cache.patch，
// ci/patches/flutter-engine/<版本>/README.md）。Impeller 每次冷启动都在
// ContentContext 构造里把全部管线经 ANGLE→d3dcompiler 重编一遍（约 1 秒，主线程
// 在 NotifyCreated 上干等）；引擎把 ANGLE 链好的程序落盘后，第二次起直接取回。
// 目录跟 WebView2 userDataFolder 同一套「由 exe 决定、按测试根隔离」的思路：
// - FUSHI_TEST_ROOT（itest harness / 测速脚本）→ <测试根>\cache\shader-programs，
//   与 crash_dump.cpp 的测试根分流同一判据，测试进程绝不碰别处；
// - exe 旁可写 → <exe>.ShaderCache（与默认的 <exe>.WebView2 并排）。安装版与各个
//   开发构建天然各用各的，开发构建（含编进 FUSHI_TEST_ROOT dart-define 的
//   Release）只写在自己的构建目录里，不会落进生产数据根 %APPDATA%\Fushi\Fushi；
// - exe 旁不可写（装进 Program Files）→ %LOCALAPPDATA%\Fushi\ShaderCache\<exe 路径哈希>。
// 这只是缓存：引擎把内容放进以「本引擎构建」命名的子目录、总量封顶、坏文件 / 写不进
// 一律退回照常编译。目录算不出来就不开缓存，行为与原版引擎相同。
std::wstring ResolveProgramBinaryCacheDirectory() {
  wchar_t test_root[MAX_PATH];
  const DWORD test_root_len =
      ::GetEnvironmentVariableW(L"FUSHI_TEST_ROOT", test_root, MAX_PATH);
  if (test_root_len > 0 && test_root_len < MAX_PATH) {
    return std::wstring(test_root, test_root_len) + L"\\cache\\shader-programs";
  }
  wchar_t exe_path[MAX_PATH];
  const DWORD len = ::GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) {
    return std::wstring();
  }
  const std::wstring exe(exe_path, len);
  const size_t slash = exe.find_last_of(L'\\');
  if (slash == std::wstring::npos) {
    return std::wstring();
  }
  const std::wstring beside_exe = exe + L".ShaderCache";
  const DWORD attrs = ::GetFileAttributesW(beside_exe.c_str());
  const bool has_dir = attrs != INVALID_FILE_ATTRIBUTES &&
                       (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0;
  if (DirectoryWritable(has_dir ? beside_exe : exe.substr(0, slash))) {
    return beside_exe;
  }
  wchar_t local_appdata[MAX_PATH];
  const DWORD n =
      ::GetEnvironmentVariableW(L"LOCALAPPDATA", local_appdata, MAX_PATH);
  if (n == 0 || n >= MAX_PATH) {
    return std::wstring();
  }
  // 不区分大小写的 exe 路径哈希（FNV-1a 64）：同一安装位置稳定，不同安装互不相扰。
  unsigned long long hash = 0xcbf29ce484222325ull;
  for (wchar_t c : exe) {
    const wchar_t lower = static_cast<wchar_t>(::towlower(c));
    hash ^= static_cast<unsigned long long>(lower);
    hash *= 0x100000001b3ull;
  }
  wchar_t hex[17];
  ::swprintf_s(hex, L"%016llx", hash);
  return std::wstring(local_appdata, n) + L"\\Fushi\\ShaderCache\\" + hex;
}

// 引擎起来之前把目录交给补丁引擎。原版引擎没有这个导出：GetProcAddress 落空就
// 什么都不做（照常每次编译）。
void ConfigureProgramBinaryCache() {
  using SetProgramBinaryCacheDirectoryFn = bool (*)(const wchar_t *);
  HMODULE engine = ::GetModuleHandleW(L"flutter_windows.dll");
  if (engine == nullptr) {
    return;
  }
  const auto set_directory = reinterpret_cast<SetProgramBinaryCacheDirectoryFn>(
      ::GetProcAddress(engine, "FlutterDesktopSetProgramBinaryCacheDirectory"));
  if (set_directory == nullptr) {
    return;
  }
  const std::wstring directory = ResolveProgramBinaryCacheDirectory();
  if (directory.empty() || !set_directory(directory.c_str())) {
    ::OutputDebugStringW(L"Fushi: program binary cache not configured.\n");
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  ::fushi::StartupTraceMark("winmain");
  // PrintWindow can synchronously enter an unresponsive target window. Keep
  // that call in a killable helper process before any Flutter, WebView2, or
  // single-instance initialization so a timeout cannot strand the app's
  // runner thread or its global capture gate.
  const int print_window_helper_exit =
      ::fushi::RunPrintWindowCaptureHelperIfRequested();
  if (print_window_helper_exit >= 0) {
    return print_window_helper_exit;
  }

  // Inno Setup 静默更新靠这个命名互斥量检测并关闭运行中的实例（见 fushi.iss AppMutex）。
  // TODO-904 / BUG-437: 真单实例守卫。第二个 fushi.exe 与首实例共享同一 WebView2
  // 默认 userDataFolder（基于 exe 名），而 WebView2 契约不允许多进程并发同一
  // userDataFolder → 第二实例 env 创建锁冲突失败 → `Cannot create the InAppWebView
  // instance!`。原本只 CreateMutexW 不查 ERROR_ALREADY_EXISTS = 没有真单实例。
  // 此处检测已有实例则把首实例窗口前置并退出本进程，消除双实例锁冲突放大器。
  // 集成测试 runner（FUSHI_TEST_HIDDEN 非空）跳过整套单实例守卫——见 IsTestRunnerMode
  // 注释：否则撞用户实例的互斥量会在引擎初始化前退出，itest 无法 attach。
  const bool dev_side_by_side = IsDevSideBySideMode();
  const bool test_runner = IsTestRunnerMode() || dev_side_by_side;
  // BUG-4028：安装器正在替换安装目录 → 立即退出，不碰单实例互斥量、不建引擎。
  if (!test_runner && InstallInProgress()) {
    ::OutputDebugStringW(L"Fushi: installer is replacing the app; exiting.\n");
    return EXIT_SUCCESS;
  }
  ::fushi::SingleInstanceMutex single_instance_mutex(
      L"FushiSingleInstanceMutex", !test_runner);
  if (!test_runner && !single_instance_mutex.valid()) {
    ::OutputDebugStringW(L"Fushi: cannot acquire single-instance guard.\n");
    return EXIT_FAILURE;  // Fail closed: never start an unguarded engine.
  }
  bool another_instance = !test_runner && !single_instance_mutex.owns();
  // TODO-935 BUG 修复：数据迁移后的自动重启会以 detached 模式拉起带 [kRestartMarkerArg]
  // 的新进程，但此刻旧进程尚未走完退出序列、仍持有单实例互斥量。若直接按「二次启动」
  // 退出本进程，则重启落空：数据已迁到新根、data_root pref 已写，但应用从未重新初始化
  // 去读新根 → 用户看到「弹了下进度就重启、位置没变」。带重启标志时改为**等待**旧进程
  // 释放互斥量（旧进程 exit(0) 后句柄关闭），取得所有权后继续正常启动，新进程的
  // AppPaths.resolve() 即读到新 data_root。等待加 10s 上界，旧进程异常不退时退回二次
  // 启动语义（前置旧窗口 + 退出），不永久卡死。普通用户二次点击图标无此标志，行为不变。
  if (another_instance && HasRestartMarker()) {
    if (single_instance_mutex.Wait(kPreviousInstanceWaitMs)) {
      another_instance = false;  // 已接管单实例所有权：按首实例正常启动。
    }
  }
  // 首实例可能正在**退出**：main.dart 的退出链第一步就 windowManager.hide()，此后
  // 进程最长还要活到退出看门狗到点（见 kPreviousInstanceWaitMs）才真正消失，
  // 而互斥量在整个过程里一直被它持有、隐藏窗口也照样被 FindWindowW 找得到。此时走下面那条「转交 + 前置 + 退出」
  // 是两头落空：文件转交给一个马上就没的进程 = 路径整个丢掉；前置一个看不见的窗口
  // = 用户双击视频「点了没反应」（TODO-904 修过的正是这个形态）。
  //
  // 窗口已销毁或尚未创建时也必须等待所有权，不能凭窗口不存在放行。
  // 「主窗不可见」有两种含义，必须分开（startup_reveal_policy.h）：普通启动隐藏建窗、
  // 等 Dart 首帧才显窗，所以**启动中**的首实例同样不可见。区分靠首实例看门狗在主窗
  // 第一次可见时挂的 kMainWindowShownProp；主窗被「关闭到托盘」藏着时另挂
  // kTrayHiddenWindowProp（kInTray，照常转交并显窗，退出链隐藏主窗前会先摘掉它）。
  // 除此之外显示过又不可见 ⇔ 正在退出（`windowManager.hide()` 全仓只有退出链那一个
  // 调用点）→ 等它释放互斥量再按首实例
  // 正常启动，新实例自己就能打开那个视频；从没显示过 ⇔ 启动中 → 直接走下面的转交
  // （窗口过程已在收 WM_COPYDATA；卡在启动里的首实例由它自己的启动期限显窗），
  // 不再白等 kPreviousInstanceWaitMs。
  if (another_instance && !test_runner) {
    const HWND existing_window = ::FindWindowW(nullptr, L"Fushi");
    const ::fushi::ExistingInstanceState existing_state =
        ::fushi::ClassifyExistingInstance(
            existing_window != nullptr,
            existing_window != nullptr && ::IsWindowVisible(existing_window),
            existing_window != nullptr &&
                ::GetPropW(existing_window, ::fushi::kMainWindowShownProp) !=
                    nullptr,
            existing_window != nullptr &&
                ::GetPropW(existing_window, ::fushi::kTrayHiddenWindowProp) !=
                    nullptr);
    if (existing_state == ::fushi::ExistingInstanceState::kExiting) {
      // 显示过、现在不可见 ⇔ 正在退出：等它释放所有权即可按首实例启动。
      if (single_instance_mutex.Wait(kPreviousInstanceWaitMs)) {
        another_instance = false;
      }
    } else if (existing_state == ::fushi::ExistingInstanceState::kNoWindow) {
      // 窗口还没出现，两种可能分不开：①首实例正在启动（它这辈子都不会释放互斥量，
      // 裸 Wait(kPreviousInstanceWaitMs) 必然跑满上界——资源管理器多选两个视频「用 Fushi
      // 打开」就是这个形状，第二个进程白卡满上界才转交）；②上一个进程已经走干净、只剩别人手里
      // 一个未关句柄。分片等待并每片探一次窗口：情况②在第一片就拿到所有权；情况①
      // 一见到窗口就立刻回落到转交；真正卡死不退的旧进程仍等满上界。
      for (DWORD waited = 0; waited < kPreviousInstanceWaitMs; waited += 100) {
        if (single_instance_mutex.Wait(100)) {
          another_instance = false;
          break;
        }
        if (::FindWindowW(nullptr, L"Fushi") != nullptr) {
          break;
        }
      }
    }
  }
  if (another_instance) {
    // 已有实例在跑：找到首实例主窗口。
    HWND existing = ::FindWindowW(nullptr, L"Fushi");
    if (existing != nullptr) {
      // TODO-904 P0 回归修复：本次启动若带视频文件参数（文件关联 / 拖到 exe /
      // CLI `fushi.exe "%1"`），必须把路径**转交**首实例，否则第二实例只前置窗口
      // 就退出 → 视频路径整个丢掉、首实例从不知情 →「点了没反应」。用 WM_COPYDATA
      // 把 UTF-8 路径字节跨进程发给首实例的窗口过程（见 flutter_window.cpp 的
      // WM_COPYDATA 处理 → app.fushi/external_video MethodChannel →
      // _openExternalVideo）。无文件参数（纯第二次启动）则只前置 + 退出。
      const std::wstring file_arg = FirstFileArgFromCommandLine();
      if (!file_arg.empty()) {
        ::fushi::SendExternalVideoPath(existing, file_arg);
      }
      // 主窗口被「关闭到托盘」藏着：再次启动 = 用户要把它找回来。
      if (::GetPropW(existing, ::fushi::kTrayHiddenWindowProp) != nullptr) {
        ::ShowWindow(existing, SW_SHOW);
      }
      if (::IsIconic(existing)) {
        ::ShowWindow(existing, SW_RESTORE);
      }
      ::SetForegroundWindow(existing);
    }
    return EXIT_SUCCESS;
  }

  // BUG-4028：上面「首实例正在退出 → 等它放开互斥量」最长等 kPreviousInstanceWaitMs，
  // 应用内更新时等到的正是为安装让路而退出的旧实例——等完安装器多半已经开工。拿到
  // 单实例所有权后、建引擎之前再看一次门。
  if (!test_runner && InstallInProgress()) {
    ::OutputDebugStringW(L"Fushi: installer is replacing the app; exiting.\n");
    return EXIT_SUCCESS;
  }

  // BUG-1483：必须在 Flutter engine（进而 WebView2 环境）创建之前决定用户数据
  // 目录，见函数注释。
  ::fushi::StartupTraceMark("single-instance");
  EnsureWritableWebView2UserDataFolder();
  ::fushi::StartupTraceMark("webview2-folder");

  // 同理必须在引擎（进而 ANGLE 显示）创建之前：第一个管线链接就要走缓存。
  ConfigureProgramBinaryCache();

  // BUG-209 / TODO-398：在 Flutter engine / COM 初始化之前安装进程级 minidump
  // 写出（写进 %LOCALAPPDATA%\Fushi\crashdumps\，链回引擎既有 filter），让
  // GraphicsCapture 延迟 UAF 崩溃必留可被 cdb 分析的 dump，不再赌系统 WER。
  ::fushi::InstallCrashDumpHandler();

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  // 只有 itest runner 才静音；生命周期包住整个消息循环，在 CoUninitialize 之前析构。
  std::unique_ptr<TestRunnerAudioMute> test_audio_mute;
  if (IsTestRunnerMode() && !dev_side_by_side) {
    test_audio_mute = std::make_unique<TestRunnerAudioMute>();
  }

  ::fushi::StartupTraceMark("crash-handler+com");
  flutter::DartProject project(L"data");
  // 全线 Impeller，不留 Skia 回退（docs/specs/2026-10-23-music-module-design.md
  // D13）。显式钉住而不是依赖引擎默认：环境变量 FLUTTER_ENGINE_SWITCHES 的
  // --enable-impeller=false 在默认档下仍会生效。合成器内 HDR 在 Impeller 下由
  // ci/patches/flutter-engine/<版本>/engine-impeller-hdr.patch 接上；没有它的
  // 引擎产物会让 HDR 视频静默退回 SDR（守卫 compositor_hdr_engine_guard_test）。
  project.set_impeller_switch(flutter::ImpellerSwitch::Enabled);
  // Flutter GPU（package:flutter_gpu）：全屏歌词「镜台」的真 3D 渲染器。只是放开 Dart 侧
  // 拿 GpuContext，不改 Impeller 后端；拿不到时样式自己退回 Canvas 实现
  // （lib/src/media/music/lyrics/visualizer/modes/diorama/diorama_gpu.dart）。
  project.set_enable_flutter_gpu(true);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  // 并存模式下换标题：已安装实例的二次启动（文件关联转交）按标题 FindWindow 找主窗，
  // 不能把用户双击的视频转交给开发实例。
  if (!window.CreateAndShow(dev_side_by_side ? L"Fushi Dev" : L"Fushi", origin,
                            size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);
  ::fushi::StartupTraceMark("window-ready");

  // BUG-2588：主线程停泵看门狗——卡死（非崩溃）时从旁路线程抓一份全线程栈
  // minidump 到 crashdumps 目录，让「查词后整机卡死、只能强杀」的报告有可分析
  // 的二进制证据。消息循环退出后先停掉，退出期不泵消息不算卡死。
  ::fushi::StartHangWatchdog(window.GetHandle());

  // 不能写成裸 GetMessage 循环：连续出帧时鼠标 / 键盘会被引擎唤醒饿死
  // （input_first_message_pump.h）。
  ::fushi::Win32MessageQueue message_queue;
  ::fushi::RunInputFirstMessageLoop(message_queue);

  ::fushi::StopHangWatchdog();
  test_audio_mute.reset();
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
