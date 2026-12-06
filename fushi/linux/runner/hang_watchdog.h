#ifndef RUNNER_HANG_WATCHDOG_H_
#define RUNNER_HANG_WATCHDOG_H_

// Main-loop stall watchdog for the Linux runner (BUG-5625): the Linux
// counterpart of windows/runner/hang_watchdog.h.
//
// Why: a freeze is not a crash. Nothing is thrown, no core is written, and the
// Dart UI isolate runs on the GTK main thread, so one long blocking call there
// stops drawing and input together and leaves no trace. A Niri user's "home
// screen freezes" could only be chased by asking them to attach gdb. Now the
// app records where it was stuck by itself, and the next start folds the
// record into the error log that "Send to developers" uploads
// (lib/src/utils/misc/hang_watchdog_log.dart).
//
// How: a side thread posts a heartbeat into the default GLib main context every
// kPollIntervalMs while none is in flight; any main loop that dispatches the
// default context (the main loop, nested GTK loops) answers it. When one stays
// unanswered for kStallDumpThresholdMs, or the main loop answers but the Dart
// heartbeat (`dartHeartbeat` on `app.fushi/window`, sent every second by
// lib/src/utils/dart_heartbeat.dart) has been silent for
// kDartSilenceDumpThresholdMs, the side thread appends to the log:
//   - every thread's name, state, kernel wait channel and current syscall
//     (/proc, nothing intrusive);
//   - every thread's native backtrace, taken by the thread itself in a signal
//     handler and symbolised (module + offset, dynamic symbol) on the side
//     thread. Dart AOT code has no unwind info, so a thread busy in Dart ends
//     its backtrace in libapp.so: that alone says "stuck in Dart code".
// and one more line with the real duration when the stall ends.
//
// Monotonic time does not advance during system suspend, so a suspend is not
// a stall. Nothing is recorded while a debugger is attached. At most
// kMaxDumpsPerProcess records per process.

#include <glib.h>

#include <string>

namespace fushi::hang_watchdog {

constexpr gint64 kPollIntervalMs = 100;
constexpr gint64 kStallDumpThresholdMs = 3000;
constexpr gint64 kDartSilenceDumpThresholdMs = 10000;
constexpr int kMaxDumpsPerProcess = 3;
// A watchdog loop that wakes this late was not scheduled (process stopped,
// heavy swapping): the time in between is not counted as a stall.
constexpr gint64 kStarvedLoopMs = 2000;

struct Options {
  std::string log_path;
  gint64 stall_dump_threshold_ms = kStallDumpThresholdMs;
  gint64 dart_silence_dump_threshold_ms = kDartSilenceDumpThresholdMs;
  int max_dumps = kMaxDumpsPerProcess;
};

// `<user cache dir>/fushi/crashdumps/hang_watchdog.log`. The Dart side resolves
// the same file (HangWatchdogLog.resolveLogFile; guard:
// test/build/linux_hang_watchdog_guard_test.dart).
std::string DefaultLogPath();

// Starts the side thread. Call on the thread that runs the default GLib main
// loop: it is recorded as the main thread. A second call does nothing.
void Start(const Options& options);

// Stops the side thread and waits for it. Call once the main loop no longer
// runs, before the window is torn down.
void Stop();

// The Dart heartbeat arrived (platform-thread channel handler).
void NoteDartHeartbeat();

}  // namespace fushi::hang_watchdog

#endif  // RUNNER_HANG_WATCHDOG_H_
