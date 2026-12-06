// Drives linux/runner/hang_watchdog.cc outside Flutter
// (test/build/linux_hang_watchdog_guard_test.dart builds and runs it):
//   1. the GLib main loop busy-stalls 1500 ms inside
//      FushiHarnessStuckInMainLoop → a record whose main-thread backtrace
//      names that function, then "main loop answered again";
//   2. the "Dart" heartbeat beats, stops for 1500 ms while the main loop keeps
//      answering, then resumes → a "Dart heartbeat silent" record, then
//      "Dart heartbeat resumed".
// Thresholds are scaled down (stall 500 ms, Dart silence 800 ms).
// Usage: harness <log path>

#include <glib.h>

#include <cstdio>

#include "hang_watchdog.h"

namespace {

GMainLoop* g_loop = nullptr;
gint64 g_start_us = 0;
bool g_beating = true;

gint64 ElapsedMs() { return (g_get_monotonic_time() - g_start_us) / 1000; }

}  // namespace

extern "C" __attribute__((noinline, visibility("default"))) void
FushiHarnessStuckInMainLoop() {
  volatile unsigned long spins = 0;
  const gint64 until = g_get_monotonic_time() + 1500 * 1000;
  while (g_get_monotonic_time() < until) spins = spins + 1;
}

namespace {

gboolean Stall(gpointer) {
  FushiHarnessStuckInMainLoop();
  return G_SOURCE_REMOVE;
}

gboolean Beat(gpointer) {
  const gint64 t = ElapsedMs();
  // Silent between 2.5 s and 4.0 s.
  g_beating = t < 2500 || t >= 4000;
  if (g_beating) fushi::hang_watchdog::NoteDartHeartbeat();
  return G_SOURCE_CONTINUE;
}

gboolean Quit(gpointer) {
  g_main_loop_quit(g_loop);
  return G_SOURCE_REMOVE;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: %s <log path>\n", argv[0]);
    return 2;
  }
  g_start_us = g_get_monotonic_time();
  g_loop = g_main_loop_new(nullptr, FALSE);
  fushi::hang_watchdog::Options options;
  options.log_path = argv[1];
  options.stall_dump_threshold_ms = 500;
  options.dart_silence_dump_threshold_ms = 800;
  fushi::hang_watchdog::Start(options);
  g_timeout_add(300, Stall, nullptr);
  g_timeout_add(100, Beat, nullptr);
  g_timeout_add(5000, Quit, nullptr);
  g_main_loop_run(g_loop);
  fushi::hang_watchdog::Stop();
  g_main_loop_unref(g_loop);
  return 0;
}
