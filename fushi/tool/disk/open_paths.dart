// What this machine's processes have open right now, for deciding that a
// directory nobody wrote to for a while is not in use either (a test that
// only reads its build, a git that is resolving deltas). Only dart:* imports:
// tool/bug.dart runs without a package config.
import 'dart:io';

/// The files, directories and mapped libraries that processes hold.
class OpenPaths {
  OpenPaths(Iterable<String> paths) : _paths = paths.toList()..sort();

  final List<String> _paths;

  /// As things are now, or null where the system does not say (Windows: there
  /// a directory with an open file in it cannot get another name, which room.dart
  /// goes by; a POSIX without /proc or lsof).
  ///
  /// Of processes of other users nothing is known: their files are not this
  /// user's to delete either.
  static OpenPaths? now({Directory? proc}) {
    if (Platform.isWindows && proc == null) return null;
    final Directory root = proc ?? Directory('/proc');
    if (proc != null || Platform.isLinux) {
      return root.existsSync() ? OpenPaths(_linux(root)) : null;
    }
    try {
      final ProcessResult r = Process.runSync('lsof', <String>['-nPw', '-Fn']);
      // lsof exits 1 for anything it could not read.
      final List<String> open = <String>[
        for (final String line in '${r.stdout}'.split('\n'))
          if (line.startsWith('n/')) line.substring(1),
      ];
      return open.isEmpty ? null : OpenPaths(open);
    } on ProcessException {
      return null;
    }
  }

  /// What is in [root]. The listing looks at each entry after reading its name,
  /// and fails as a whole when that process ended in between: what there is now
  /// is another listing then.
  static List<FileSystemEntity> _processes(Directory root) {
    while (true) {
      try {
        return root.listSync(followLinks: false);
      } on PathNotFoundException catch (e) {
        if (e.path == null || e.path == root.path || !root.existsSync()) {
          rethrow;
        }
      }
    }
  }

  static Set<String> _linux(Directory root) {
    final Set<String> open = <String>{};
    void link(String path) {
      try {
        final String target = Link(path).targetSync();
        if (target.startsWith('/')) open.add(target);
      } on FileSystemException {
        // Gone meanwhile, or another user's.
      }
    }

    for (final FileSystemEntity p in _processes(root)) {
      if (int.tryParse(p.path.split('/').last) == null) continue;
      link('${p.path}/cwd');
      link('${p.path}/exe');
      try {
        for (final FileSystemEntity fd in Directory(
          '${p.path}/fd',
        ).listSync(followLinks: false)) {
          link(fd.path);
        }
        for (final String line in File(
          '${p.path}/maps',
        ).readAsStringSync().split('\n')) {
          final int at = line.indexOf('/');
          if (at > 0) open.add(line.substring(at));
        }
      } on FileSystemException {
        // As above.
      }
    }
    return open;
  }

  /// Whether a process holds [path] or, for a directory, anything in it.
  bool holds(String path) {
    int low = 0;
    int high = _paths.length;
    while (low < high) {
      final int mid = (low + high) >> 1;
      if (_paths[mid].compareTo(path) < 0) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    // Sorted: [path] itself, then what starts with it; `path-x` may come
    // before `path/x`.
    for (int i = low; i < _paths.length && _paths[i].startsWith(path); i++) {
      if (_paths[i].length == path.length || _paths[i][path.length] == '/') {
        return true;
      }
    }
    return false;
  }
}
