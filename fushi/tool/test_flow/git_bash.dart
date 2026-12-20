// Which bash to start: split out of pre_push_ci_gates.dart so a test that
// only needs a shell does not import that ledger (and its scan scope).
import 'dart:io';

/// Git Bash on Windows (a bare `bash` there is System32's WSL launcher),
/// `bash` elsewhere.
String resolveBash() => _resolveGitShell('bash');

/// Git hooks use sh semantics. Git for Windows can put only cmd/git.exe
/// on PATH, leaving the sibling bin/sh.exe invisible to direct launches.
final String shExecutable = _resolveGitShell('sh');

String _resolveGitShell(String name) {
  if (!Platform.isWindows) return name;
  final ProcessResult where = Process.runSync('where', <String>['git']);
  for (final String line in '${where.stdout}'.split(RegExp(r'\r?\n'))) {
    if (line.trim().isEmpty) continue;
    Directory dir = File(line.trim()).parent;
    for (int i = 0; i < 3; i++) {
      final File shell = File('${dir.path}/bin/$name.exe');
      if (shell.existsSync()) return shell.path;
      dir = dir.parent;
    }
  }
  return name;
}
