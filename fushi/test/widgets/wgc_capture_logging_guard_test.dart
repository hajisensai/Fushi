import 'dart:io';

import 'package:test/test.dart';

/// BUG-209 / TODO-398 source guard: Windows WGC structured native logging +
/// minidump install contract. Host cannot run WGC (Windows-only API), so we use
/// source-scan guards to pin invariants that cannot be behavior-tested on host:
/// log always-compiled, key lifecycle points instrumented, timer pump success
/// path not per-frame logged, crash dump handler installed and chained.
String _read(List<String> candidates, String name) {
  final File? f = candidates
      .map(File.new)
      .cast<File?>()
      .firstWhere((File? f) => f != null && f.existsSync(), orElse: () => null);
  expect(f, isNotNull, reason: '$name not found');
  return f!.readAsStringSync();
}

void main() {
  test('WGC structured native log is always compiled (not gated by NDEBUG)', () {
    final String logHeader = _read(<String>[
      'packages/flutter_inappwebview_windows/windows/utils/wgc_log.h',
      '../packages/flutter_inappwebview_windows/windows/utils/wgc_log.h',
    ], 'wgc_log.h');
    final String logSrc = _read(<String>[
      'packages/flutter_inappwebview_windows/windows/utils/wgc_log.cpp',
      '../packages/flutter_inappwebview_windows/windows/utils/wgc_log.cpp',
    ], 'wgc_log.cpp');

    expect(
      logHeader.contains('#ifndef NDEBUG'),
      isFalse,
      reason:
          'wgc_log.h must not gate WgcLog under #ifndef NDEBUG (Release must compile it)',
    );
    expect(
      logSrc.contains('#ifndef NDEBUG'),
      isFalse,
      reason: 'wgc_log.cpp must not gate writing under #ifndef NDEBUG',
    );
    expect(
      logSrc.contains('#ifdef _DEBUG'),
      isFalse,
      reason: 'wgc_log.cpp must not gate writing under #ifdef _DEBUG',
    );

    expect(
      logSrc.contains('CreateFileW'),
      isTrue,
      reason:
          'WgcLog must use raw Win32 CreateFileW (zero heap alloc on crash path)',
    );
    expect(
      logSrc.contains('WriteFile'),
      isTrue,
      reason: 'WgcLog must use raw Win32 WriteFile',
    );
    expect(
      logSrc.contains('FOLDERID_LocalAppData'),
      isTrue,
      reason:
          'WgcLog must locate path via SHGetKnownFolderPath(FOLDERID_LocalAppData)',
    );
    expect(
      logSrc.contains('Fushi'),
      isTrue,
      reason:
          'WgcLog must write under LOCALAPPDATA Fushi (same path as Dart fold-in)',
    );
    // TODO-398 regression: native wide-string path literals must use an
    // escaped double backslash. A single backslash separator is an illegal
    // escape -- MSVC raises C4129 and drops it, so the log would land at
    // "...LocalAppDataFushiwgc_capture.log" and the Dart reader
    // (Fushi + separator + wgc_capture.log) never finds it. Pin it here.
    expect(
      logSrc.contains(r'L"\\Fushi"'),
      isTrue,
      reason:
          r'wgc_log.cpp must use escaped separator L"\\Fushi", not single backslash',
    );
    expect(
      logSrc.contains(r'L"\\wgc_capture.log"'),
      isTrue,
      reason:
          r'wgc_log.cpp must use escaped separator L"\\wgc_capture.log", not single backslash',
    );
    expect(
      RegExp(r'L"\\[^\\]').hasMatch(logSrc),
      isFalse,
      reason:
          r'no single-backslash path literal allowed -- MSVC C4129 drops the separator',
    );
    expect(
      logSrc.contains('GetCurrentThreadId'),
      isTrue,
      reason: 'log line must carry thread id',
    );
    expect(
      logSrc.contains('GetCurrentProcessId'),
      isTrue,
      reason:
          'log line must carry process id so uploaded WGC logs can be attributed to the crashed Fushi process',
    );
    expect(
      logSrc.contains('GetSystemTime'),
      isTrue,
      reason: 'log line must carry timestamp',
    );
  });

  test(
    'texture_bridge.cc instruments key WGC lifecycle points; frame delivery success path not per-frame logged',
    () {
      final String src = _read(<String>[
        'packages/flutter_inappwebview_windows/windows/custom_platform_view/texture_bridge.cc',
        '../packages/flutter_inappwebview_windows/windows/custom_platform_view/texture_bridge.cc',
      ], 'texture_bridge.cc');
      final String platformViewSrc = _read(<String>[
        'packages/flutter_inappwebview_windows/windows/custom_platform_view/custom_platform_view.cc',
        '../packages/flutter_inappwebview_windows/windows/custom_platform_view/custom_platform_view.cc',
      ], 'custom_platform_view.cc');

      expect(
        src.contains('#include "../utils/wgc_log.h"'),
        isTrue,
        reason: 'texture_bridge.cc must include wgc_log.h',
      );
      expect(
        platformViewSrc.contains('#include "../utils/wgc_log.h"'),
        isTrue,
        reason:
            'custom_platform_view.cc must include wgc_log.h for CPV boundary attribution',
      );

      for (final String evt in <String>[
        'create-pool',
        'start',
        'start-skip-running',
        'retire',
        'stop',
        'recreate',
        'recreate-skip-fits',
        'createSession-fail',
        'startCapture-fail',
        'state-inactive',
        'worker-start',
        'worker-start-fail',
        'worker-run',
        'worker-stop-start',
        'worker-stop-joined',
        'worker-stop-done',
        'deliver-late-noop',
        'frame-noop',
        'frame-getfail',
        'frame-first-success',
        'frame-needs-update',
        'retire-register-start',
        'retire-register-done',
        'session-close-start',
        'session-close-done',
        'pool-close-start',
        'pool-close-done',
        'registry-size',
      ]) {
        expect(
          src.contains('WgcLog::Write("$evt"'),
          isTrue,
          reason: 'texture_bridge.cc must log WgcLog at lifecycle point: $evt',
        );
      }

      for (final String evt in <String>[
        'set-size',
        'surface-size-changed',
        'cpv-dtor-enter',
        'stop-start',
        'stop-done',
        'unregister-start',
        'unregister-done',
      ]) {
        expect(
          platformViewSrc.contains('WgcLog::Write("$evt"'),
          isTrue,
          reason:
              'custom_platform_view.cc must log WgcLog at CPV boundary point: $evt',
        );
      }

      for (final String detail in <String>[
        'GenerationDetail',
        'pool_size',
        'capture_item_size',
        'current_size',
        'lifetime_size',
        'needs_update',
        'needs_update_before',
        'bridge=',
        'has_frame',
      ]) {
        expect(
          src.contains(detail) || platformViewSrc.contains(detail),
          isTrue,
          reason:
              'TODO-506 WGC lifecycle logs must carry attribution field: $detail',
        );
      }

      expect(
        src.contains('WgcLog::Write("retire-remove-closed"'),
        isFalse,
        reason:
            'retire-remove-closed was an old FrameArrived stopgap; default WGC retire no longer subscribes',
      );
      expect(
        src.contains('WgcLog::Write("retire-defer-fail"'),
        isFalse,
        reason: 'TODO-508 removes handler-stack defer from the default path',
      );
      expect(
        src.contains('WgcLog::Write("remove-before-close-fail"'),
        isFalse,
        reason: 'default WGC retire no longer removes FrameArrived',
      );
      expect(
        src.contains('WgcLog::Write("remove-before-close-closed-unexpected"'),
        isFalse,
        reason: 'default WGC retire no longer removes FrameArrived',
      );
      expect(
        src.contains('defer_enqueue=0'),
        isFalse,
        reason:
            'frame delivery must not use the old handler-stack enqueue fallback',
      );
      expect(
        src.contains('add_FrameArrived'),
        isFalse,
        reason: 'default WGC path must not subscribe to FrameArrived',
      );
      expect(
        src.contains('remove_FrameArrived'),
        isFalse,
        reason: 'default WGC path must not remove an event it never registered',
      );

      final int retireStart = src.indexOf(
        'void TextureBridge::RetireFramePoolLocked(',
      );
      expect(retireStart, greaterThanOrEqualTo(0));
      final int retireEnd = src.indexOf(
        'void TextureBridge::',
        retireStart + 1,
      );
      final String retireBody = src.substring(retireStart, retireEnd);
      expect(
        retireBody.contains('WgcLog::Write("retire"'),
        isTrue,
        reason:
            'RetireFramePoolLocked must log the retired frame pool pointer (crash forensics)',
      );

      final int pumpStop = src.indexOf('WgcLog::Write("worker-stop-start"');
      final int removeTick = src.indexOf(
        'WgcLog::Write("worker-stop-joined"',
        pumpStop,
      );
      final int sessionCloseStart = src.indexOf(
        'WgcLog::Write("session-close-start"',
        removeTick,
      );
      final int poolCloseStart = src.indexOf(
        'WgcLog::Write("pool-close-start"',
        sessionCloseStart,
      );
      expect(
        pumpStop,
        greaterThanOrEqualTo(0),
        reason:
            'retire must log frame worker stop before closing WGC resources',
      );
      expect(
        removeTick,
        greaterThan(pumpStop),
        reason: 'worker join must be visible before session/pool close',
      );
      expect(
        sessionCloseStart,
        greaterThan(removeTick),
        reason: 'session close must happen after the frame worker is joined',
      );
      expect(
        poolCloseStart,
        greaterThan(sessionCloseStart),
        reason: 'pool close must be logged after session close starts',
      );

      final int workerStart = src.indexOf('void RunFrameWorker(');
      expect(workerStart, greaterThanOrEqualTo(0));
      final int workerEnd = src.indexOf('}  // namespace', workerStart);
      expect(workerEnd, greaterThan(workerStart));
      final String workerBody = src.substring(workerStart, workerEnd);
      expect(
        workerBody.contains('WgcLog::Write("frame-getfail"'),
        isTrue,
        reason: 'worker TryGetNextFrame failure should be observable',
      );
      expect(
        workerBody.contains('get_failure_logged'),
        isTrue,
        reason: 'the worker logs a failing TryGetNextFrame once, not per frame',
      );

      final int pumpStart = src.indexOf(
        'void TextureBridge::DeliverFrameLocked(',
      );
      expect(pumpStart, greaterThanOrEqualTo(0));
      final int pumpEnd = src.indexOf('bool TextureBridge::ShouldDropFrame()');
      expect(pumpEnd, greaterThan(pumpStart));
      final String pumpBody = src.substring(pumpStart, pumpEnd);
      final int needsUpdateIdx = pumpBody.indexOf('if (needs_update_)');
      final int seqIdx = pumpBody.indexOf('seq == delivered_seq_');
      expect(needsUpdateIdx, greaterThanOrEqualTo(0));
      expect(
        seqIdx,
        greaterThan(needsUpdateIdx),
        reason: 'resize must be handled before checking for a new frame',
      );
      final int frameAvailIdx = pumpBody.indexOf('frame_available_()');
      expect(frameAvailIdx, greaterThanOrEqualTo(0));
      final String afterDeliver = pumpBody.substring(frameAvailIdx);
      expect(
        afterDeliver.contains('WgcLog::Write'),
        isFalse,
        reason:
            'No WgcLog after successful frame delivery (per-frame fire would flood disk)',
      );
    },
  );

  test(
    'runner installs process-level minidump filter and chains the previous filter',
    () {
      final String mainCpp = _read(<String>[
        'fushi/windows/runner/main.cpp',
        'windows/runner/main.cpp',
      ], 'main.cpp');
      final String crashCpp = _read(<String>[
        'fushi/windows/runner/crash_dump.cpp',
        'windows/runner/crash_dump.cpp',
      ], 'crash_dump.cpp');

      final int installIdx = mainCpp.indexOf('InstallCrashDumpHandler()');
      final int coInitIdx = mainCpp.indexOf('CoInitializeEx');
      expect(
        installIdx,
        greaterThanOrEqualTo(0),
        reason: 'main.cpp must call InstallCrashDumpHandler',
      );
      expect(
        coInitIdx,
        greaterThan(installIdx),
        reason:
            'crash dump handler must be installed before CoInitializeEx / Flutter engine',
      );

      expect(
        crashCpp.contains('MiniDumpWriteDump'),
        isTrue,
        reason: 'crash_dump.cpp must use MiniDumpWriteDump',
      );
      // 对活着的自己写 dump 会先挂起其余线程再等它们握着的堆锁，整个进程冻死。
      // 真行为由 windows/runner/tests/crash_dump_live_threads_test.cpp 在构建期验。
      expect(
        crashCpp,
        contains('write_dump(snapshot,'),
        reason: 'dumps must be taken from a process snapshot',
      );
      expect(
        crashCpp,
        isNot(contains('write_dump(GetCurrentProcess()')),
        reason: 'never write a dump of the live process from inside itself',
      );
      // 对快照写时其余线程照常跑，dbghelp 又只许一个线程进：唯一的写出口必须先拿锁，
      // 崩溃 filter 必须先占住崩溃锁再碰共用的静态缓冲。真行为同样在上面那个 C++ 测试里验。
      final int writerIdx = crashCpp.indexOf(
        'bool WriteProcessMinidump(const wchar_t* prefix',
      );
      final int dumpLockIdx = crashCpp.indexOf(
        'DumpLockHold hold(g_dump_lock,',
        writerIdx < 0 ? 0 : writerIdx,
      );
      final int snapshotIdx = crashCpp.indexOf('PssCaptureSnapshot(');
      expect(writerIdx, greaterThanOrEqualTo(0));
      expect(
        dumpLockIdx,
        greaterThan(writerIdx),
        reason: 'WriteProcessMinidump must hold g_dump_lock',
      );
      expect(
        snapshotIdx,
        greaterThan(dumpLockIdx),
        reason: 'the lock must be taken before the snapshot and the dump',
      );
      expect(
        RegExp(r'\bwrite_dump\(').allMatches(crashCpp),
        hasLength(1),
        reason: 'dbghelp must be entered from the one locked place only',
      );
      final int crashLockIdx = crashCpp.indexOf('g_crash_lock.Acquire(');
      expect(
        crashLockIdx,
        greaterThanOrEqualTo(0),
        reason: 'the crash filter must serialize crashing threads',
      );
      expect(
        crashCpp.indexOf('WriteProcessMinidump(L"hibiki"'),
        greaterThan(crashLockIdx),
        reason: 'the crash filter must own g_crash_lock before writing',
      );
      expect(
        crashCpp.contains('SetUnhandledExceptionFilter'),
        isTrue,
        reason: 'crash_dump.cpp must SetUnhandledExceptionFilter',
      );
      expect(
        crashCpp.contains('g_previous_filter'),
        isTrue,
        reason: 'crash_dump.cpp must save the previous filter',
      );
      expect(
        RegExp(r'return\s+g_previous_filter\s*\(').hasMatch(crashCpp),
        isTrue,
        reason: 'must chain back to previous filter after writing own dump',
      );
      expect(
        crashCpp.contains('FOLDERID_LocalAppData'),
        isTrue,
        reason:
            'dump must be written into LOCALAPPDATA app dir, not relying on system WER',
      );
      expect(
        crashCpp.contains('Fushi'),
        isTrue,
        reason:
            'dump dir should share LOCALAPPDATA Fushi root with wgc_capture.log',
      );
      // TODO-398 regression: same escaped-double-backslash invariant as
      // wgc_log.cpp. A single backslash literal is C4129 in MSVC and drops the
      // separator, so dumps would land at a malformed concatenated path.
      expect(
        crashCpp.contains(r'L"\\Fushi"'),
        isTrue,
        reason:
            r'crash_dump.cpp must use escaped separator L"\\Fushi", not single backslash',
      );
      expect(
        crashCpp.contains(r'L"\\crashdumps"'),
        isTrue,
        reason:
            r'crash_dump.cpp must use escaped separator L"\\crashdumps", not single backslash',
      );
      // BUG-2588 起文件名由 WriteProcessMinidump(prefix, …) 拼装：崩溃 filter 传
      // L"hibiki"（历史文件名不变、诊断区按 *.dmp 列出），分隔符是单字符 L'\\'。
      expect(
        crashCpp.contains('WriteProcessMinidump(L"hibiki"'),
        isTrue,
        reason: 'crash filter must keep the historical "hibiki" dump prefix',
      );
      expect(
        crashCpp.contains(r"path[fp++] = L'\\';"),
        isTrue,
        reason:
            r"crash_dump.cpp must join path segments with the escaped L'\\' separator",
      );
      expect(
        RegExp(r'L"\\[^\\]').hasMatch(crashCpp),
        isFalse,
        reason:
            r'no single-backslash path literal allowed -- MSVC C4129 drops the separator',
      );
    },
  );

  test(
    'Dart startup folds WGC log into ErrorLogService upload chain (Windows only)',
    () {
      final String mainDart = _read(<String>[
        'fushi/lib/app_main.dart',
        'lib/app_main.dart',
      ], 'app_main.dart');
      expect(
        mainDart.contains('foldNativeEvidence()'),
        isTrue,
        reason:
            'app_main.dart must fold native evidence (incl. WGC log) at startup '
            '(into existing upload chain)',
      );
      final String channels = _read(<String>[
        'fushi/lib/src/diagnostics/diag_channels.dart',
        'lib/src/diagnostics/diag_channels.dart',
      ], 'diag_channels.dart');
      expect(
        channels.contains(r"relativePath: r'Fushi\wgc_capture.log'") &&
            RegExp(
              r'kNativeEvidenceChannels[^;]*wgcCaptureChannel,',
            ).hasMatch(channels),
        isTrue,
        reason: 'WGC log must stay registered as a native evidence channel',
      );
    },
  );
}
