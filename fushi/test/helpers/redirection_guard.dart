import 'dart:io';

/// Exit code of [redirectionGuarded] when this Windows cannot enforce
/// RedirectionGuard (SetProcessMitigationPolicy refused the policy).
const int kRedirectionGuardUnavailable = 77;

/// Exit code of [redirectionGuarded] `read` when the read failed with errno
/// 448 (ERROR_UNTRUSTED_MOUNT_POINT).
const int kRedirectionGuardRefused = 3;

/// Exit code of [redirectionGuarded] `read` for any other failure.
const int kRedirectionGuardOtherError = 4;

/// Runs test/helpers/redirection_guard_run.dart with [dart]: a process that
/// first turns on Windows' RedirectionGuard for itself
/// (PROCESS_MITIGATION_REDIRECTION_TRUST_POLICY.EnforceRedirectionTrust),
/// which the processes it starts inherit, and then does [args]:
///
/// - `read <file>`: prints the file, or `errno <n>: ...` and exits
///   [kRedirectionGuardRefused] (448) / [kRedirectionGuardOtherError];
/// - `run <exe> <args...>`: runs it there and exits with its code.
///
/// Such a process refuses every junction a non-admin account made (errno
/// 448), as the processes of the OpenSSH session on the wight-win dist worker
/// did (BUG-5745 / BUG-5805). The cwd is this test process's (fushi/).
Future<ProcessResult> redirectionGuarded(
  String dart,
  List<String> args, {
  Map<String, String>? environment,
}) => Process.run(dart, <String>[
  File('test/helpers/redirection_guard_run.dart').absolute.path,
  ...args,
], environment: environment);
