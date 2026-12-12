// The one spelling of a checkout's identity on this machine.
//
// Two runs write the same build/ when their checkout roots name the same
// directory, however they were spelled: `D:\a\b`, `d:/a/b/`, or a junction /
// symlink to it. Everything that compares checkouts -- the worktree lock's
// "held by my parent" check (heavy_job.dart) and the scheduler's
// worktree-exclusive placement (sched_model.dart SchedWorktree, made from a
// wire field by sched_protocol.dart) -- goes through [heavyWorktreeKey], so
// two spellings of one checkout can never pass as two checkouts.
// 2026-11-30: heavy.dart sent `D:\...` (Directory.absolute) and jobs sent
// `D:/...`; the daemon compared the strings, and a lease's test run and a
// job's local batch of the same checkout ran at once.

import 'dart:io';

/// [root] in one spelling for comparing checkouts: absolute, links and
/// junctions resolved when it exists, `/` separators, no trailing
/// separator, case-folded where the file system is (Windows, macOS).
String heavyWorktreeKey(String root) {
  String s = root;
  try {
    if (FileSystemEntity.isDirectorySync(s)) {
      s = Directory(s).resolveSymbolicLinksSync();
    }
  } on FileSystemException {
    // Gone or unreadable: compare it as spelled.
  }
  s = Uri.file(
    s,
    windows: Platform.isWindows,
  ).normalizePath().toFilePath(windows: false);
  if (!s.startsWith('/') && !RegExp(r'^[A-Za-z]:').hasMatch(s)) {
    s = '${Directory.current.path.replaceAll(r'\', '/')}/$s';
  }
  s = s.replaceAll(r'\', '/');
  while (s.length > 1 && s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return Platform.isWindows || Platform.isMacOS ? s.toLowerCase() : s;
}
