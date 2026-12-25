// release 也要真断言（同 window_activation_policy_test.cpp 的写法说明）。
#undef NDEBUG

// 卡顿监视线程在本进程里抓 hang dump 时，别的线程照常在分配内存、写日志。
// 写 dump 不能先把它们挂住：挂住时谁正握着堆锁，写 dump 的线程就永远等不到那把锁，
// 整个进程从此冻死（实际发生过：105 个线程里 103 个 Suspended，dump 0 字节）。
//
// 做法：几个线程不停抢堆锁，同时连抓多份 dump；每份都要在限期内写完、内容像样、
// 且抓的过程中别的线程一直在往前走。最后真触发一次异常，核对崩溃 dump 仍带着异常信息。
#include "../crash_dump.h"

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
