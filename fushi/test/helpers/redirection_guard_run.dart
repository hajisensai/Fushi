// Turns on Windows' RedirectionGuard for this process, then reads a file or
// runs a command under it. Started by redirection_guard.dart
// (redirectionGuarded); see there for the arguments and exit codes.
//
// Microsoft Learn, PROCESS_MITIGATION_REDIRECTION_TRUST_POLICY:
// EnforceRedirectionTrust "prevent[s] the process from following filesystem
// junctions created by non-admin users". The processes this one starts
// inherit it (measured 2026-12-02: a cmd started from such a process could
// not go through a junction an unguarded one could), so `run` stands in for
// a whole session that enforces it.
import 'dart:ffi';
import 'dart:io';

import 'redirection_guard.dart';

typedef _SetPolicyC = Int32 Function(Int32, Pointer<Uint32>, IntPtr);
typedef _SetPolicyDart = int Function(int, Pointer<Uint32>, int);
typedef _LocalAllocC = Pointer<Uint32> Function(Uint32, IntPtr);
typedef _LocalAllocDart = Pointer<Uint32> Function(int, int);

/// PROCESS_MITIGATION_POLICY.ProcessRedirectionTrustPolicy.
const int _kProcessRedirectionTrustPolicy = 16;

/// Errno of a path through an untrusted junction (ERROR_UNTRUSTED_MOUNT_POINT).
const int _kUntrustedMountPoint = 448;

bool _enforceRedirectionTrust() {
  if (!Platform.isWindows) return false;
  final DynamicLibrary kernel32 = DynamicLibrary.open('kernel32.dll');
  final _LocalAllocDart alloc = kernel32
      .lookupFunction<_LocalAllocC, _LocalAllocDart>('LocalAlloc');
  final _SetPolicyDart set = kernel32
      .lookupFunction<_SetPolicyC, _SetPolicyDart>(
        'SetProcessMitigationPolicy',
      );
  // LPTR (fixed, zeroed); EnforceRedirectionTrust is bit 0.
  final Pointer<Uint32> flags = alloc(0x40, 4);
  flags.value = 1;
  return set(_kProcessRedirectionTrustPolicy, flags, 4) != 0;
}

Future<void> main(List<String> args) async {
  if (!_enforceRedirectionTrust()) {
    stdout.writeln('RedirectionGuard cannot be enforced here');
    exit(kRedirectionGuardUnavailable);
  }
  switch (args.first) {
    case 'read':
      try {
        stdout.write(File(args[1]).readAsStringSync());
      } on FileSystemException catch (e) {
        final int? errno = e.osError?.errorCode;
        stdout.writeln('errno $errno: ${e.message}, ${e.path}');
        exit(
          errno == _kUntrustedMountPoint
              ? kRedirectionGuardRefused
              : kRedirectionGuardOtherError,
        );
      }
    case 'run':
      final Process p = await Process.start(
        args[1],
        args.sublist(2),
        mode: ProcessStartMode.inheritStdio,
      );
      exit(await p.exitCode);
    default:
      stderr.writeln(
        'usage: redirection_guard_run.dart read <file> | run <exe> <args...>',
      );
      exit(2);
  }
}
