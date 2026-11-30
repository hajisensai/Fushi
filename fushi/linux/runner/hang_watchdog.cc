#include "hang_watchdog.h"

#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <semaphore.h>
#include <signal.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdlib>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace fushi::hang_watchdog {
namespace {

constexpr int kMaxFrames = 64;
// The main thread is what a record is about; other threads get their top
// frames only.
constexpr int kMaxOtherThreadFrames = 24;
// A main-loop round trip at least this long also held up Dart (same thread).
constexpr gint64 kDartBaselineResetMs = 1000;
// How long one thread gets to answer the backtrace signal. A thread with the
// signal blocked, or in uninterruptible sleep (D), does not answer; its /proc
// line (state, wchan, syscall) is all the record has for it.
constexpr long kBacktraceAnswerTimeoutMs = 200;

Options g_options;
std::mutex g_lifecycle_mutex;
std::thread g_thread;
std::mutex g_wake_mutex;
std::condition_variable g_wake;
bool g_stop_requested = false;  // Guarded by g_wake_mutex.
bool g_started = false;         // Guarded by g_lifecycle_mutex.

pid_t g_pid = 0;
pid_t g_main_tid = 0;
pid_t g_watchdog_tid = 0;

// Monotonic microseconds the in-flight heartbeat was posted at; 0 when none is
// in flight. The main loop clears it when it answers.
std::atomic<gint64> g_pending_since_us{0};
// Length of the last answered heartbeat round trip, set by the main loop.
std::atomic<gint64> g_last_round_trip_us{0};
// Monotonic microseconds of the last Dart heartbeat; 0 until the first one.
std::atomic<gint64> g_last_dart_heartbeat_us{0};

// Backtrace signal: one request at a time. g_bt_target holds the tid asked to
// answer; the handler claims it by swapping it to -1, writes g_bt_frames and
// posts g_bt_done. The watchdog withdraws a request that timed out by swapping
// the tid back to 0, so a late answer never lands in the next thread's slot.
int g_bt_signal = 0;
std::atomic<pid_t> g_bt_target{0};
void* g_bt_frames[kMaxFrames];
int g_bt_frame_count = 0;
sem_t g_bt_done;

pid_t CurrentTid() { return static_cast<pid_t>(syscall(SYS_gettid)); }

void BacktraceSignalHandler(int, siginfo_t*, void*) {
  const int saved_errno = errno;
  pid_t expected = CurrentTid();
  if (g_bt_target.compare_exchange_strong(expected, -1)) {
    // backtrace() is safe here: Start() called it once, so libgcc_s is loaded
    // and nothing is allocated now.
    g_bt_frame_count = backtrace(g_bt_frames, kMaxFrames);
    sem_post(&g_bt_done);
  }
  errno = saved_errno;
}

// A real-time signal nobody handles yet. Its default action terminates the
// process, so it is only ever sent once the handler is installed.
int InstallBacktraceSignal() {
  for (int sig = SIGRTMIN + 5; sig <= SIGRTMAX - 1; ++sig) {
    struct sigaction old = {};
    if (sigaction(sig, nullptr, &old) != 0) continue;
    if (!(old.sa_flags & SA_SIGINFO) && old.sa_handler != SIG_DFL) continue;
    if ((old.sa_flags & SA_SIGINFO) && old.sa_sigaction != nullptr) continue;
    struct sigaction action = {};
    action.sa_sigaction = BacktraceSignalHandler;
    action.sa_flags = SA_SIGINFO | SA_RESTART;
    sigemptyset(&action.sa_mask);
    if (sigaction(sig, &action, nullptr) == 0) return sig;
  }
  return 0;
}

std::string ReadSmallFile(const std::string& path) {
  FILE* f = fopen(path.c_str(), "re");
  if (f == nullptr) return {};
  std::string out;
  char buf[4096];
  size_t n;
  while ((n = fread(buf, 1, sizeof(buf), f)) > 0) out.append(buf, n);
  fclose(f);
  while (!out.empty() && (out.back() == '\n' || out.back() == '\0')) {
    out.pop_back();
  }
  return out;
}

bool DebuggerAttached() {
  const std::string status = ReadSmallFile("/proc/self/status");
  const size_t at = status.find("TracerPid:");
  if (at == std::string::npos) return false;
  return atoi(status.c_str() + at + strlen("TracerPid:")) != 0;
}

std::string LocalTimestamp() {
  const time_t now = time(nullptr);
  struct tm local = {};
  localtime_r(&now, &local);
  char buf[32];
  strftime(buf, sizeof(buf), "%Y-%m-%d %H:%M:%S", &local);
  return buf;
}

// Same line shape as the Windows watchdog and HangWatchdogLog.appendLine:
// `[YYYY-MM-DD HH:MM:SS] pid=<pid> <text>`; a dump's detail follows on
// indented lines.
void AppendToLog(const std::string& text) {
  if (g_options.log_path.empty()) return;
  const std::string line =
      "[" + LocalTimestamp() + "] pid=" + std::to_string(g_pid) + " " + text +
      (text.empty() || text.back() != '\n' ? "\n" : "");
  const int fd =
      open(g_options.log_path.c_str(), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC,
           0644);
  if (fd < 0) return;
  size_t off = 0;
  while (off < line.size()) {
    const ssize_t n = write(fd, line.data() + off, line.size() - off);
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0) break;
    off += static_cast<size_t>(n);
  }
  fsync(fd);
  close(fd);
}

struct Mapping {
  uintptr_t start;
  uintptr_t end;
  uintptr_t file_offset;
  std::string path;
};

// /proc/self/maps rather than dladdr for module + offset: dladdr takes the
// dynamic loader lock, which the stuck thread may be holding (a hang inside
// dlopen). The symbol names (dladdr) are a second pass, after the raw record
// is already on disk.
std::vector<Mapping> ReadMappings() {
  std::vector<Mapping> out;
  FILE* f = fopen("/proc/self/maps", "re");
  if (f == nullptr) return out;
  char line[4096];
  while (fgets(line, sizeof(line), f) != nullptr) {
    unsigned long start = 0, end = 0, offset = 0;
    char perms[8] = {};
    int path_at = 0;
    if (sscanf(line, "%lx-%lx %7s %lx %*s %*s %n", &start, &end, perms, &offset,
               &path_at) < 4) {
      continue;
    }
    if (perms[2] != 'x') continue;
    std::string path = path_at > 0 ? line + path_at : "";
    while (!path.empty() && (path.back() == '\n' || path.back() == ' ')) {
      path.pop_back();
    }
    out.push_back({start, end, offset, path});
  }
  fclose(f);
  return out;
}

std::string DescribeAddress(void* address, const std::vector<Mapping>& maps) {
  const uintptr_t a = reinterpret_cast<uintptr_t>(address);
  char buf[512];
  for (const Mapping& m : maps) {
    if (a < m.start || a >= m.end) continue;
    const char* base = strrchr(m.path.c_str(), '/');
    snprintf(buf, sizeof(buf), "0x%lx %s+0x%lx", static_cast<unsigned long>(a),
             m.path.empty() ? "[anon]" : (base != nullptr ? base + 1 : m.path.c_str()),
             static_cast<unsigned long>(a - m.start + m.file_offset));
    return buf;
  }
  snprintf(buf, sizeof(buf), "0x%lx ?", static_cast<unsigned long>(a));
  return buf;
}

std::string ProcStatState(const std::string& stat) {
  // `pid (comm) S ...`: comm may hold spaces and parentheses; the state follows
  // the last ')'.
  const size_t close = stat.rfind(')');
  if (close == std::string::npos || close + 2 >= stat.size()) return "?";
  return stat.substr(close + 2, 1);
}

std::vector<pid_t> ListThreads() {
  std::vector<pid_t> tids;
  DIR* dir = opendir("/proc/self/task");
  if (dir == nullptr) return tids;
  while (struct dirent* entry = readdir(dir)) {
    const pid_t tid = static_cast<pid_t>(atoi(entry->d_name));
    if (tid > 0) tids.push_back(tid);
  }
  closedir(dir);
  // Main thread first: it is the one the record is about.
  for (size_t i = 0; i < tids.size(); ++i) {
    if (tids[i] == g_main_tid) {
      std::swap(tids[0], tids[i]);
      break;
    }
  }
  return tids;
}

// Asks thread `tid` for its backtrace. Returns the frame count, -1 when it did
// not answer in time.
int RequestBacktrace(pid_t tid, void** frames) {
  if (g_bt_signal == 0) return -1;
  while (sem_trywait(&g_bt_done) == 0) {
  }
  g_bt_target.store(tid);
  if (syscall(SYS_tgkill, g_pid, tid, g_bt_signal) != 0) {
    g_bt_target.store(0);
    return -1;
  }
  struct timespec deadline = {};
  clock_gettime(CLOCK_REALTIME, &deadline);
  deadline.tv_nsec += kBacktraceAnswerTimeoutMs * 1000000L;
  deadline.tv_sec += deadline.tv_nsec / 1000000000L;
  deadline.tv_nsec %= 1000000000L;
  while (sem_timedwait(&g_bt_done, &deadline) != 0) {
    if (errno == EINTR) continue;
    pid_t expected = tid;
    if (g_bt_target.compare_exchange_strong(expected, 0)) return -1;
    // The handler claimed the request just now: its post is coming.
    while (sem_wait(&g_bt_done) != 0 && errno == EINTR) {
    }
    break;
  }
  g_bt_target.store(0);
  const int n = g_bt_frame_count;
  memcpy(frames, g_bt_frames, sizeof(void*) * static_cast<size_t>(n));
  return n;
}

// One record: why, every thread's /proc view and backtrace, then symbol names.
void WriteDump(const std::string& reason) {
  const std::vector<Mapping> maps = ReadMappings();
  std::string text = reason + " — all threads (main first; frames: module+offset)\n";
  std::vector<void*> all_frames;
  std::vector<std::pair<pid_t, std::vector<void*>>> printed;
  for (const pid_t tid : ListThreads()) {
    const std::string task = "/proc/self/task/" + std::to_string(tid);
    const std::string comm = ReadSmallFile(task + "/comm");
    const std::string state = ProcStatState(ReadSmallFile(task + "/stat"));
    std::string wchan = ReadSmallFile(task + "/wchan");
    if (wchan.empty() || wchan == "0") wchan = "-";
    std::string sys = ReadSmallFile(task + "/syscall");
    const size_t space = sys.find(' ');
    if (space != std::string::npos) sys.resize(space);
    text += "  thread " + std::to_string(tid) + " \"" + comm + "\"" +
            (tid == g_main_tid ? " [main]" : "") + " state=" + state +
            " wchan=" + wchan + " syscall=" + (sys.empty() ? "-" : sys) + "\n";
    if (tid == g_watchdog_tid) continue;
    void* frames[kMaxFrames];
    const int n = RequestBacktrace(tid, frames);
    if (n < 0) {
      text += "    (no backtrace: the thread did not answer)\n";
      continue;
    }
    // Idle pools (raster workers, Dart / tokio worker threads) share one wait
    // point: print their frames once, so a record stays well inside the error
    // log's per-entry limit (ErrorLogService, 512 KB).
    std::vector<void*> stack(frames, frames + n);
    pid_t same_as = 0;
    for (const auto& [seen_tid, seen_stack] : printed) {
      if (seen_stack == stack) {
        same_as = seen_tid;
        break;
      }
    }
    if (same_as != 0) {
      text += "    (same frames as thread " + std::to_string(same_as) + ")\n";
      continue;
    }
    printed.emplace_back(tid, stack);
    // Frame 0..1 are the signal handler and the kernel's signal trampoline.
    const int shown = tid == g_main_tid ? n : std::min(n, kMaxOtherThreadFrames);
    for (int i = 0; i < shown; ++i) {
      text += "    #" + std::to_string(i) + " " + DescribeAddress(frames[i], maps) + "\n";
      all_frames.push_back(frames[i]);
    }
  }
  AppendToLog(text);

  std::string symbols = "symbols for the record above:\n";
  std::vector<void*> seen;
  for (void* frame : all_frames) {
    bool dup = false;
    for (void* s : seen) dup = dup || s == frame;
    if (dup) continue;
    seen.push_back(frame);
    Dl_info info = {};
    if (dladdr(frame, &info) == 0 || info.dli_sname == nullptr) continue;
    char buf[640];
    snprintf(buf, sizeof(buf), "    0x%lx %s+0x%lx\n",
             static_cast<unsigned long>(reinterpret_cast<uintptr_t>(frame)),
             info.dli_sname,
             static_cast<unsigned long>(reinterpret_cast<uintptr_t>(frame) -
                                        reinterpret_cast<uintptr_t>(info.dli_saddr)));
    symbols += buf;
  }
  AppendToLog(symbols);
}

gint64 NowUs() { return g_get_monotonic_time(); }

gboolean OnHeartbeat(gpointer) {
  const gint64 posted = g_pending_since_us.exchange(0);
  if (posted != 0) g_last_round_trip_us.store(NowUs() - posted);
  return G_SOURCE_REMOVE;
}

void PostHeartbeat(gint64 now_us) {
  g_pending_since_us.store(now_us);
  // Every main loop that dispatches the default context answers this, nested
  // GTK loops included; HIGH so a flood of DEFAULT-priority work (frames) does
  // not read as a stall.
  g_main_context_invoke_full(nullptr, G_PRIORITY_HIGH, OnHeartbeat, nullptr,
                             nullptr);
}

void WatchdogLoop() {
  g_watchdog_tid = CurrentTid();
  int dumps = 0;
  // An episode (one stall, one Dart silence) is looked at once; *_dumped says
  // whether it got a record, and so whether its end is worth a line.
  bool stall_seen = false;
  bool stall_dumped = false;
  bool dart_silence_seen = false;
  bool dart_silence_dumped = false;
  gint64 last_wake_us = NowUs();
  // Dart silence counts from whichever is later: the last Dart heartbeat, or
  // the moment the main loop (which Dart runs on) came back from a long gap. A
  // 15 s main-loop stall is one stall record, not also a "Dart silent" one.
  gint64 dart_baseline_us = 0;
  for (;;) {
    {
      std::unique_lock<std::mutex> lock(g_wake_mutex);
      g_wake.wait_for(lock, std::chrono::milliseconds(kPollIntervalMs),
                      [] { return g_stop_requested; });
      if (g_stop_requested) return;
    }
    const gint64 now = NowUs();
    const gint64 wake_gap_ms = (now - last_wake_us) / 1000;
    last_wake_us = now;
    gint64 pending = g_pending_since_us.load();
    if (wake_gap_ms >= kStarvedLoopMs && pending != 0) {
      // This thread was not scheduled either: the gap says nothing about the
      // main loop. Count from now.
      g_pending_since_us.compare_exchange_strong(pending, now);
      dart_baseline_us = now;
      continue;
    }

    if (pending == 0) {
      const gint64 round_trip_ms = g_last_round_trip_us.exchange(0) / 1000;
      if (round_trip_ms >= kDartBaselineResetMs) dart_baseline_us = now;
      if (stall_dumped) {
        AppendToLog("main loop answered again after " +
                    std::to_string(round_trip_ms) + " ms");
      }
      stall_seen = stall_dumped = false;
      PostHeartbeat(now);
    } else {
      const gint64 stalled_ms = (now - pending) / 1000;
      if (!stall_seen && stalled_ms >= g_options.stall_dump_threshold_ms) {
        stall_seen = true;
        if (dumps < g_options.max_dumps && !DebuggerAttached()) {
          ++dumps;
          stall_dumped = true;
          WriteDump("main loop not answering for " + std::to_string(stalled_ms) +
                    " ms (UI frozen: drawing and input stopped)");
        }
      }
      continue;
    }

    // The main loop is alive. Is Dart? Only once Dart has been heard from:
    // debug builds and the first seconds of startup send nothing.
    const gint64 last_dart = g_last_dart_heartbeat_us.load();
    if (last_dart == 0) continue;
    const gint64 silent_ms = (now - std::max(last_dart, dart_baseline_us)) / 1000;
    if (silent_ms < g_options.dart_silence_dump_threshold_ms) {
      if (dart_silence_dumped) AppendToLog("Dart heartbeat resumed");
      dart_silence_seen = dart_silence_dumped = false;
    } else if (!dart_silence_seen) {
      dart_silence_seen = true;
      if (dumps < g_options.max_dumps && !DebuggerAttached()) {
        ++dumps;
        dart_silence_dumped = true;
        WriteDump("Dart heartbeat silent for " + std::to_string(silent_ms) +
                  " ms while the main loop answers (Dart UI isolate stuck)");
      }
    }
  }
}

}  // namespace

std::string DefaultLogPath() {
  return std::string(g_get_user_cache_dir()) + "/fushi/crashdumps/hang_watchdog.log";
}

void Start(const Options& options) {
  std::lock_guard<std::mutex> lock(g_lifecycle_mutex);
  if (g_started) return;
  g_started = true;
  g_options = options;
  g_pid = getpid();
  g_main_tid = CurrentTid();
  if (!g_options.log_path.empty()) {
    gchar* dir = g_path_get_dirname(g_options.log_path.c_str());
    g_mkdir_with_parents(dir, 0755);
    g_free(dir);
  }
  sem_init(&g_bt_done, 0, 0);
  // Loads libgcc_s now, so the signal handler never has to.
  void* warmup[2];
  backtrace(warmup, 2);
  g_bt_signal = InstallBacktraceSignal();
  {
    std::lock_guard<std::mutex> wake_lock(g_wake_mutex);
    g_stop_requested = false;
  }
  g_thread = std::thread(WatchdogLoop);
  pthread_setname_np(g_thread.native_handle(), "hang-watchdog");
}

void Stop() {
  std::lock_guard<std::mutex> lock(g_lifecycle_mutex);
  if (!g_started || !g_thread.joinable()) return;
  {
    std::lock_guard<std::mutex> wake_lock(g_wake_mutex);
    g_stop_requested = true;
  }
  g_wake.notify_all();
  g_thread.join();
}

void NoteDartHeartbeat() { g_last_dart_heartbeat_us.store(NowUs()); }

}  // namespace fushi::hang_watchdog
