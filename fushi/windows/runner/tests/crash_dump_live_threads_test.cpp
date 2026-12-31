// release 也要真断言（同 window_activation_policy_test.cpp 的写法说明）。
#undef NDEBUG

// 卡顿监视线程在本进程里抓 hang dump 时，别的线程照常在分配内存、写日志。
// 写 dump 不能先把它们挂住：挂住时谁正握着堆锁，写 dump 的线程就永远等不到那把锁，
// 整个进程从此冻死（实际发生过：105 个线程里 103 个 Suspended，dump 0 字节）。
//
// 做法：几个线程不停抢堆锁，同时连抓多份 dump；每份都要在限期内写完、内容像样、
// 且抓的过程中别的线程一直在往前走。再真触发一次异常，核对崩溃 dump 仍带着异常信息。
//
// 其余线程不停，就会有第二个线程同时要写 dump，而 dbghelp 只许一个线程进：后面几段核对
// 两个线程同时写、两个线程同时崩溃、崩溃途中卡顿监视也来抓，各份 dump 与摘要都对得上。
#include "../crash_dump.h"
#include "../dump_lock.h"

#include <windows.h>
#include <dbghelp.h>

#include <atomic>
#include <cstdlib>
#include <iostream>
#include <string>
#include <thread>
#include <vector>

namespace {

constexpr int kDumps = 12;
constexpr int kWorkers = 6;
constexpr DWORD kDeadlineMs = 45000;

std::atomic<bool> g_stop{false};
std::atomic<unsigned long long> g_allocations{0};

void HammerHeap() {
  while (!g_stop.load(std::memory_order_relaxed)) {
    void* blocks[32];
    for (int i = 0; i < 32; ++i) {
      blocks[i] = HeapAlloc(GetProcessHeap(), 0, 64 + i * 700);
    }
    for (void* block : blocks) HeapFree(GetProcessHeap(), 0, block);
    g_allocations.fetch_add(32, std::memory_order_relaxed);
  }
}

// 冻死时本进程里没有线程能再动，只能靠外面收尸：测试自己起一个子进程跑正题。
int RunChild(const wchar_t* exe) {
  std::wstring command = L"\"" + std::wstring(exe) + L"\" child";
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION process{};
  if (!CreateProcessW(nullptr, command.data(), nullptr, nullptr, FALSE,
                      CREATE_NO_WINDOW, nullptr, nullptr, &startup, &process)) {
    std::cerr << "FAIL: cannot start the child process\n";
    return 1;
  }
  DWORD code = 1;
  if (WaitForSingleObject(process.hProcess, kDeadlineMs) == WAIT_OBJECT_0) {
    GetExitCodeProcess(process.hProcess, &code);
    if (code != 0) std::cerr << "FAIL: child exit code " << code << '\n';
  } else {
    std::cerr << "FAIL: writing a dump froze the whole process\n";
    TerminateProcess(process.hProcess, 1);
    WaitForSingleObject(process.hProcess, 5000);
  }
  CloseHandle(process.hThread);
  CloseHandle(process.hProcess);
  return static_cast<int>(code);
}

// dump 里要有全部线程和模块表，光写出一个文件头不算数。
bool HasThreadsAndModules(const wchar_t* path, DWORD thread_id) {
  HANDLE file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, nullptr,
                            OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return false;
  HANDLE mapping = CreateFileMappingW(file, nullptr, PAGE_READONLY, 0, 0, nullptr);
  void* view = mapping ? MapViewOfFile(mapping, FILE_MAP_READ, 0, 0, 0) : nullptr;
  bool found_thread = false;
  ULONG threads = 0;
  ULONG modules = 0;
  if (view) {
    MINIDUMP_DIRECTORY* directory = nullptr;
    void* stream = nullptr;
    ULONG size = 0;
    if (MiniDumpReadDumpStream(view, ThreadListStream, &directory, &stream, &size)) {
      const auto* list = static_cast<const MINIDUMP_THREAD_LIST*>(stream);
      threads = list->NumberOfThreads;
      for (ULONG i = 0; i < threads; ++i) {
        const MINIDUMP_THREAD& thread = list->Threads[i];
        if (thread.ThreadId == thread_id && thread.Stack.Memory.DataSize > 0 &&
            thread.ThreadContext.DataSize > 0) {
          found_thread = true;
        }
      }
    }
    if (MiniDumpReadDumpStream(view, ModuleListStream, &directory, &stream, &size)) {
      modules = static_cast<const MINIDUMP_MODULE_LIST*>(stream)->NumberOfModules;
    }
    UnmapViewOfFile(view);
  }
  if (mapping) CloseHandle(mapping);
  CloseHandle(file);
  if (!found_thread || threads < kWorkers + 1 || modules < 3) {
    std::cerr << "FAIL: dump has " << threads << " threads, " << modules
              << " modules, main thread stack " << found_thread << '\n';
    return false;
  }
  return true;
}

LONG WriteCrashDump(EXCEPTION_POINTERS* exception, wchar_t* path, bool* written) {
  *written = fushi::WriteProcessMinidump(L"hibiki", GetCurrentThreadId(), exception, path);
  return EXCEPTION_EXECUTE_HANDLER;
}

// 崩溃 filter 走的是同一个函数，只是多带一份异常上下文。
bool CrashAndDump(wchar_t* path) {
  bool written = false;
  __try {
    RaiseException(0xE0F05811, 0, 0, nullptr);
  } __except (WriteCrashDump(GetExceptionInformation(), path, &written)) {
  }
  return written;
}

bool HasException(const wchar_t* path, DWORD thread_id) {
  HANDLE file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, nullptr,
                            OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return false;
  HANDLE mapping = CreateFileMappingW(file, nullptr, PAGE_READONLY, 0, 0, nullptr);
  void* view = mapping ? MapViewOfFile(mapping, FILE_MAP_READ, 0, 0, 0) : nullptr;
  MINIDUMP_DIRECTORY* directory = nullptr;
  void* stream = nullptr;
  ULONG size = 0;
  bool found = false;
  if (view && MiniDumpReadDumpStream(view, ExceptionStream, &directory, &stream, &size)) {
    const auto* exception = static_cast<const MINIDUMP_EXCEPTION_STREAM*>(stream);
    found = exception->ThreadId == thread_id &&
            exception->ExceptionRecord.ExceptionCode == 0xE0F05811 &&
            exception->ThreadContext.DataSize > 0;
  }
  if (view) UnmapViewOfFile(view);
  if (mapping) CloseHandle(mapping);
  CloseHandle(file);
  return found;
}

// 互斥本身的规矩：别的线程拿不到且限时返回；本线程重入也算拿不到；持有者没放就退出时
// 下一个等的人能接手。
bool LockRules() {
  static fushi::DumpLock lock;
  bool ok = lock.Acquire(0) && lock.IsHeld() && !lock.Acquire(0);
  std::thread([&] { ok = ok && !lock.Acquire(0) && !lock.Acquire(50); }).join();
  lock.Release();
  ok = ok && !lock.IsHeld();
  std::thread([&] { ok = ok && lock.Acquire(0); }).join();
  ok = ok && lock.Acquire(1000);
  lock.Release();
  if (!ok) std::cerr << "FAIL: dump lock rules\n";
  return ok;
}

// 一个线程写崩溃 dump、一个线程写 hang dump，同时反复写。崩溃的一方每份都要写成；
// hang 的一方可以让路，但写成的每一份都要完整。读 dump 也走 dbghelp，等两边都停了再读。
bool ConcurrentWriters(DWORD main_thread) {
  struct Dump {
    std::wstring path;
    DWORD thread_id;
  };
  std::vector<Dump> crash_dumps;
  std::vector<Dump> hang_dumps;
  std::atomic<bool> crash_done{false};
  bool crash_ok = true;
  std::thread crash([&] {
    for (int i = 0; i < 6; ++i) {
      wchar_t path[MAX_PATH] = L"";
      if (CrashAndDump(path)) {
        crash_dumps.push_back({path, GetCurrentThreadId()});
      } else {
        crash_ok = false;
      }
      Sleep(20);
    }
    crash_done.store(true);
  });
  std::thread hang([&] {
    while (!crash_done.load()) {
      wchar_t path[MAX_PATH] = L"";
      if (fushi::WriteProcessMinidump(L"hang", main_thread, nullptr, path)) {
        hang_dumps.push_back({path, main_thread});
        Sleep(20);
      } else {
        Sleep(1);
      }
    }
  });
  crash.join();
  hang.join();
  if (!crash_ok) std::cerr << "FAIL: a crash dump gave way to a hang dump\n";
  bool ok = crash_ok;
  for (const Dump& dump : crash_dumps) {
    ok = HasThreadsAndModules(dump.path.c_str(), dump.thread_id) &&
         HasException(dump.path.c_str(), dump.thread_id) && ok;
    DeleteFileW(dump.path.c_str());
  }
  for (const Dump& dump : hang_dumps) {
    ok = HasThreadsAndModules(dump.path.c_str(), dump.thread_id) && ok;
    DeleteFileW(dump.path.c_str());
  }
  return ok;
}

LPTOP_LEVEL_EXCEPTION_FILTER g_filter = nullptr;
HANDLE g_crash_written = nullptr;
HANDLE g_finish_crash = nullptr;

// 装在崩溃 filter 之前的那一个：崩溃 dump 写完后被链到。先在同一线程里再崩一次（不许
// 再写一份），再停在这里，好让别的线程来撞。
LONG WINAPI PreviousFilter(EXCEPTION_POINTERS* exception) {
  thread_local bool nested = false;
  if (nested) return EXCEPTION_EXECUTE_HANDLER;
  nested = true;
  g_filter(exception);
  Sleep(20);  // 文件名带毫秒刻度，和下一份错开
  SetEvent(g_crash_written);
  WaitForSingleObject(g_finish_crash, 20000);
  return EXCEPTION_EXECUTE_HANDLER;
}

void CrashThroughFilter() {
  __try {
    RaiseException(0xE0F05811, 0, 0, nullptr);
  } __except (g_filter(GetExceptionInformation())) {
  }
}

std::string ReadAll(const std::wstring& path) {
  std::string text;
  HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                            OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return text;
  char buffer[4096];
  DWORD read = 0;
  while (ReadFile(file, buffer, sizeof(buffer), &read, nullptr) && read > 0) {
    text.append(buffer, read);
  }
  CloseHandle(file);
  return text;
}

// 本测试程序的完整路径，编码与摘要文件一致（UTF-8）；取不到返回空。
std::string ExePathUtf8() {
  wchar_t path[MAX_PATH];
  const DWORD length = GetModuleFileNameW(nullptr, path, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) return "";
  char utf8[MAX_PATH * 3];  // 一个 UTF-16 单元最多占 3 字节
  const int bytes = WideCharToMultiByte(CP_UTF8, 0, path, static_cast<int>(length), utf8,
                                        sizeof(utf8), nullptr, nullptr);
  return bytes > 0 ? std::string(utf8, static_cast<size_t>(bytes)) : std::string();
}

// 摘要里 thread=<tid> 那一行记的 dump 文件名。没有这一行、这个线程记了不止一行，或文件名
// 后面到行尾不正好是 ` pid=<pid> exe=<exe>`（下次启动靠它认领自己的行），都返回空。
std::string SummaryDumpName(const std::string& summary, DWORD thread_id, DWORD process_id,
                            const std::string& exe) {
  const std::string key = " thread=" + std::to_string(thread_id) + " ";
  const size_t at = summary.find(key);
  if (at == std::string::npos || summary.find(key, at + 1) != std::string::npos) return "";
  const size_t end = summary.find("\r\n", at);
  if (end == std::string::npos) return "";
  const std::string line = summary.substr(at, end - at);
  const size_t dump = line.find(" dump=");
  if (dump == std::string::npos) return "";
  const size_t name = dump + 6;
  const size_t pid = line.find(" pid=", name);
  if (pid == std::string::npos) return "";
  if (exe.empty() || line.substr(pid) != " pid=" + std::to_string(process_id) + " exe=" + exe) {
    return "";
  }
  return line.substr(name, pid - name);
}

// 两个线程同时崩溃，卡顿监视又在崩溃收尾期间来抓一份。要最后跑：崩溃 filter 占着的锁
// 本来就留到进程结束。
bool CrashesThroughFilter(const std::wstring& dumps, DWORD main_thread) {
  SetUnhandledExceptionFilter(PreviousFilter);
  fushi::InstallCrashDumpHandler();
  g_filter = SetUnhandledExceptionFilter(nullptr);
  g_crash_written = CreateEventW(nullptr, FALSE, FALSE, nullptr);
  g_finish_crash = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  DWORD ids[2] = {0, 0};
  std::thread first([&] { ids[0] = GetCurrentThreadId(); CrashThroughFilter(); });
  std::thread second([&] { ids[1] = GetCurrentThreadId(); CrashThroughFilter(); });
  bool ok = WaitForSingleObject(g_crash_written, 20000) == WAIT_OBJECT_0;
  if (!ok) std::cerr << "FAIL: the crash filter never finished its dump\n";
  wchar_t hang_path[MAX_PATH] = L"";
  const ULONGLONG started = GetTickCount64();
  if (fushi::WriteProcessMinidump(L"hang", main_thread, nullptr, hang_path)) {
    std::cerr << "FAIL: a hang dump was written while the process was crashing\n";
    DeleteFileW(hang_path);
    ok = false;
  }
  if (GetTickCount64() - started > 5000) {
    std::cerr << "FAIL: the watchdog waited for the crashing thread\n";
    ok = false;
  }
  SetEvent(g_finish_crash);
  first.join();
  second.join();
  CloseHandle(g_crash_written);
  CloseHandle(g_finish_crash);

  const std::wstring summary_path = dumps + L"\\crash_summary.log";
  const std::string summary = ReadAll(summary_path);
  const std::string exe = ExePathUtf8();
  std::string names[2];
  for (int i = 0; i < 2; ++i) {
    names[i] = SummaryDumpName(summary, ids[i], GetCurrentProcessId(), exe);
    const std::wstring path = dumps + L"\\" + std::wstring(names[i].begin(), names[i].end());
    if (names[i].empty() || !HasThreadsAndModules(path.c_str(), ids[i]) ||
        !HasException(path.c_str(), ids[i])) {
      std::cerr << "FAIL: the summary does not match the dump of crash " << i << '\n';
      ok = false;
    }
  }
  if (!names[0].empty() && names[0] == names[1]) {
    std::cerr << "FAIL: both crashes point at the same dump\n";
    ok = false;
  }
  if (!ok) std::cerr << summary;
  for (const std::string& name : names) {
    if (!name.empty()) {
      DeleteFileW((dumps + L"\\" + std::wstring(name.begin(), name.end())).c_str());
    }
  }
  DeleteFileW(summary_path.c_str());
  return ok;
}

int Child() {
  wchar_t root[MAX_PATH];
  const DWORD length = GetTempPathW(MAX_PATH, root);
  if (length == 0) return 2;
  const std::wstring dir = std::wstring(root) + L"fushi_crash_dump_test_" +
                           std::to_wstring(GetCurrentProcessId());
  SetEnvironmentVariableW(L"FUSHI_TEST_ROOT", dir.c_str());
  fushi::PreloadMinidumpWriter();
  const DWORD main_thread = GetCurrentThreadId();

  std::vector<std::thread> workers;
  for (int i = 0; i < kWorkers; ++i) workers.emplace_back(HammerHeap);

  int result = 0;
  std::thread watchdog([&] {
    for (int i = 0; i < kDumps && result == 0; ++i) {
      wchar_t path[MAX_PATH] = L"";
      const unsigned long long before = g_allocations.load();
      if (!fushi::WriteProcessMinidump(L"hang", main_thread, nullptr, path)) {
        std::cerr << "FAIL: dump " << i << " was not written\n";
        result = 3;
      } else if (!HasThreadsAndModules(path, main_thread)) {
        result = 4;
      } else if (g_allocations.load() == before) {
        std::cerr << "FAIL: the other threads stood still during dump " << i << '\n';
        result = 5;
      }
      DeleteFileW(path);
      Sleep(20);  // 文件名带毫秒刻度，错开免得重名
    }
  });
  watchdog.join();
  if (result == 0) {
    wchar_t path[MAX_PATH] = L"";
    if (!CrashAndDump(path) || !HasThreadsAndModules(path, main_thread) ||
        !HasException(path, main_thread)) {
      std::cerr << "FAIL: the crash dump lost its exception\n";
      result = 6;
    }
    DeleteFileW(path);
  }
  if (result == 0 && !LockRules()) result = 7;
  if (result == 0 && !ConcurrentWriters(main_thread)) result = 8;
  if (result == 0 && !CrashesThroughFilter(dir + L"\\logs\\native\\crashdumps", main_thread)) {
    result = 9;
  }
  g_stop.store(true);
  for (std::thread& worker : workers) worker.join();
  for (const wchar_t* tail : {L"\\logs\\native\\crashdumps", L"\\logs\\native", L"\\logs", L""}) {
    RemoveDirectoryW((dir + tail).c_str());
  }
  return result;
}

}  // namespace

int wmain(int argc, wchar_t**) {
  if (argc > 1) return Child();
  wchar_t exe[MAX_PATH];
  if (GetModuleFileNameW(nullptr, exe, MAX_PATH) == 0) return 1;
  return RunChild(exe);
}
