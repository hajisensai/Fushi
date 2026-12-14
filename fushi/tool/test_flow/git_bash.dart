// Which bash to start: split out of pre_push_ci_gates.dart so a test that
// only needs a shell does not import that ledger (and its scan scope).
import 'dart:io';

/// Git Bash on Windows (a bare `bash` there is System32's WSL launcher),
/// `bash` elsewhere.
String resolveBash() {
  if (!Platform.isWindows) return 'bash';
  final ProcessResult where = Process.runSync('where', <String>['git']);
  for (final String line in '${where.stdout}'.split(RegExp(r'\r?\n'))) {
    if (line.trim().isEmpty) continue;
    Directory dir = File(line.trim()).parent;
    for (int i = 0; i < 3; i++) {
      final File bash = File('${dir.path}/bin/bash.exe');
      if (bash.existsSync()) return bash.path;
      dir = dir.parent;
    }
  }
  return 'bash';
}
