// Drives linux/runner/hang_watchdog.cc outside Flutter
// (test/build/linux_hang_watchdog_harness_test.dart builds and runs it):
//   1. the GLib main loop busy-stalls inside FushiHarnessStuckInMainLoop until
//      the watchdog has written its stall record → a record whose main-thread
//      backtrace names that function, then "main loop answered again";
//   2. the "Dart" heartbeat beats, goes silent (the main loop keeps answering)
//      until the watchdog has written its "Dart heartbeat silent" record, then
//      resumes → "Dart heartbeat resumed"; the harness quits once that is in
//      the log.
// Every phase ends on what the watchdog wrote, not on a wall-clock schedule:
// on a loaded machine the watchdog thread can be scheduled late (it then
// restarts its count, see kStarvedLoopMs), and a fixed 1.5 s stall / 1.5 s
// silence / 5 s run ended before it recorded anything. The test's own timeout
// bounds a watchdog that never records.
// Thresholds are scaled down (stall 500 ms, Dart silence 800 ms).
// Usage: harness <log path>

#include <glib.h>

#include <cstdio>
#include <cstring>

#include "hang_watchdog.h"

namespace {

GMainLoop* g_loop = nullptr;
const char* g_log_path = nullptr;

// Whether the watchdog's log already contains [needle].
bool LogContains(const char* needle) {
  gchar* text = nullptr;
  if (!g_file_get_contents(g_log_path, &text, nullptr, nullptr)) return false;
  const bool found = strstr(text, needle) != nullptr;
  g_free(text);
  return found;
}

enum class Phase { kStall, kBeforeSilence, kSilent, kResumed };
Phase g_phase = Phase::kStall;

}  // namespace

// Busy-stalls the main loop until the watchdog has recorded the stall (its
// record carries this frame on the main thread's backtrace).
extern "C" __attribute__((noinline, visibility("default"))) void
FushiHarnessStuckInMainLoop() {
  volatile unsigned long spins = 0;
  gint64 next_check = 0;
  for (;;) {
    spins = spins + 1;
    const gint64 now = g_get_monotonic_time();
    if (now < next_check) continue;
    next_check = now + 20 * 1000;
    if (LogContains("main loop not answering for")) return;
  }
}

namespace {

gboolean Stall(gpointer) {
  FushiHarnessStuckInMainLoop();
  g_phase = Phase::kBeforeSilence;
  return G_SOURCE_REMOVE;
}

gboolean Beat(gpointer) {
  switch (g_phase) {
    case Phase::kStall:
      break;
    case Phase::kBeforeSilence:
      // Go silent once the stall's recovery line is in (the two records stay
      // apart), beating until then.
      if (LogContains("main loop answered again")) {
        g_phase = Phase::kSilent;
        return G_SOURCE_CONTINUE;
      }
      break;
    case Phase::kSilent:
      if (!LogContains("Dart heartbeat silent for")) return G_SOURCE_CONTINUE;
      g_phase = Phase::kResumed;
      break;
    case Phase::kResumed:
      if (LogContains("Dart heartbeat resumed")) {
        g_main_loop_quit(g_loop);
        return G_SOURCE_REMOVE;
      }
      break;
  }
  fushi::hang_watchdog::NoteDartHeartbeat();
  return G_SOURCE_CONTINUE;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: %s <log path>\n", argv[0]);
    return 2;
  }
  g_log_path = argv[1];
  g_loop = g_main_loop_new(nullptr, FALSE);
  fushi::hang_watchdog::Options options;
  options.log_path = argv[1];
  options.stall_dump_threshold_ms = 500;
  options.dart_silence_dump_threshold_ms = 800;
  fushi::hang_watchdog::Start(options);
  g_timeout_add(300, Stall, nullptr);
  g_timeout_add(100, Beat, nullptr);
  g_main_loop_run(g_loop);
  fushi::hang_watchdog::Stop();
  g_main_loop_unref(g_loop);
  return 0;
}
