// What a git transfer that was cut off leaves in a repository, and nobody else
// ever deletes.
//
// `git fetch` / `pull` / `clone` write what they receive to
// objects/pack/tmp_pack_* and rename it once it is whole. A transfer that ends
// before that -- killed by a time limit, a lost connection, a machine going to
// sleep -- leaves the file, as large as what had arrived; the next one starts
// again with a new one. Only `git prune` removes them, after two weeks, and
// only `git gc` runs that (off in a cloud checkout: gc.auto = 0). 2026-12-30: a
// cloud session's seed was pulled with a 90 s limit at every start, each try
// was killed 2 GB in, and six of them left 11.4 GB (BUG-6922).
//
// So every transfer with a time limit goes through this after it was ended
// (fushi/tool/git_transfer.dart; git_transfer_guard_test.dart holds that), and
// fushi/tool/disk_room.dart sweeps what the ones without leave.
//
// Only dart:* imports: tool/bug.dart runs without a package config.
import 'dart:io';

import 'open_paths.dart';

/// Nothing a git at work leaves unwritten for this long and has not open.
const Duration kGitLeftoverIdle = Duration(hours: 1);

/// The object directory of the checkout or bare repository at [root], read
/// from its files (no git: the caller's GIT_* must not matter), or null when
/// there is none.
String? gitObjects(String root) {
  String clean(String p) => p.replaceAll(r'\', '/');
  String from(String base, String p) =>
      p.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(p) ? p : '$base/$p';
  String git = '${clean(root)}/.git';
  if (FileSystemEntity.isFileSync(git)) {
    final String line = File(git).readAsStringSync().trim();
    if (!line.startsWith('gitdir:')) return null;
    git = from(clean(root), clean(line.substring(7).trim()));
    final File common = File('$git/commondir');
    if (common.existsSync()) {
      git = from(git, clean(common.readAsStringSync().trim()));
    }
  } else if (!Directory(git).existsSync()) {
    git = clean(root);
  }
  final Directory objects = Directory('$git/objects');
  if (!objects.existsSync() || !File('$git/HEAD').existsSync()) return null;
  return clean(objects.resolveSymbolicLinksSync());
}

final RegExp _packs = RegExp(
  r'^(tmp_(pack|idx|rev|mtimes|bitmap)_\w+|\.tmp-\d+-pack-.*)$',
);
final RegExp _looseDir = RegExp(r'^[0-9a-f]{2}$');
final RegExp _loose = RegExp(r'^tmp_obj_\w+$');

/// What a push that is being received is kept in until it is accepted.
final RegExp _quarantine = RegExp(r'^(tmp_objdir-)?incoming-\w+$');

/// The unfinished files (and quarantine directories) in [objects]. Loose
/// object directories are only looked at with [loose]: there are 256.
List<FileSystemEntity> gitUnfinished(String objects, {bool loose = true}) {
  String name(FileSystemEntity e) =>
      e.path.replaceAll(r'\', '/').split('/').last;
  List<FileSystemEntity> list(String dir) {
    try {
      return Directory(dir).listSync(followLinks: false);
    } on FileSystemException {
      return const <FileSystemEntity>[];
    }
  }

  return <FileSystemEntity>[
    for (final FileSystemEntity e in list('$objects/pack'))
      if (e is File && _packs.hasMatch(name(e))) e,
    for (final FileSystemEntity d
        in loose ? list(objects) : const <FileSystemEntity>[])
      if (d is Directory && _quarantine.hasMatch(name(d)))
        d
      else if (d is Directory && _looseDir.hasMatch(name(d)))
        for (final FileSystemEntity e in list(d.path))
          if (e is File && _loose.hasMatch(name(e))) e,
  ];
}

/// What [sweepGitLeftovers] deleted.
typedef GitSweep = ({List<String> paths, int bytes});

/// Deletes the unfinished files in [objects] that no process has open and that
/// were last written before [before]. [dryRun]: only says which.
///
/// Where nothing tells what is open (Windows), deleting an open file fails,
/// which says the same. [only]: none but these paths.
GitSweep sweepGitLeftovers(
  String objects, {
  required DateTime before,
  bool dryRun = false,
  bool loose = true,
  Set<String>? only,
  OpenPaths? Function() openPaths = OpenPaths.now,
}) {
  final List<String> gone = <String>[];
  int bytes = 0;
  final List<FileSystemEntity> found = gitUnfinished(objects, loose: loose);
  if (found.isEmpty) return (paths: gone, bytes: 0);
  final OpenPaths? open = openPaths();
  // Neither: nothing says whether a git is at work on them.
  if (open == null && !Platform.isWindows) return (paths: gone, bytes: 0);
  for (final FileSystemEntity e in found) {
    final String path = e.path.replaceAll(r'\', '/');
    if (only != null && !only.contains(path)) continue;
    try {
      if (!e.statSync().modified.isBefore(before) ||
          (open?.holds(path) ?? false)) {
        continue;
      }
      int size = 0;
      if (e is File) {
        size = e.lengthSync();
      } else if (e is Directory) {
        for (final FileSystemEntity f in e.listSync(recursive: true)) {
          if (f is File) size += f.lengthSync();
        }
      }
      if (!dryRun) e.deleteSync(recursive: true);
      gone.add(path);
      bytes += size;
    } on FileSystemException {
      // Finished or deleted meanwhile, or open (Windows).
    }
  }
  return (paths: gone, bytes: bytes);
}

/// The unfinished files in the repository at [root] now: what a transfer about
/// to start there did not make ([sweepEndedTransfer]).
Set<String> unfinishedBefore(String root) {
  final String? objects = gitObjects(root);
  return <String>{
    if (objects != null)
      for (final FileSystemEntity e in gitUnfinished(objects, loose: false))
        e.path.replaceAll(r'\', '/'),
  };
}

/// After a transfer into the repository at [root] was ended: deletes what it
/// left, which is what is there now and was not [before] it. Older ones are
/// another git's, maybe at work between two looks (a repack writes several
/// files, one after the other), or go once they are [kGitLeftoverIdle].
///
/// A child of it that is still on its way out holds its file for a moment more.
/// A transfer that somebody else started meanwhile keeps its own: it has that
/// open, but for the moment between closing and renaming it, which is why a
/// file goes only once it was closed at two looks.
Future<GitSweep> sweepEndedTransfer(
  String root, {
  required Set<String> before,
  Duration patience = const Duration(seconds: 5),
}) async {
  final String? objects = gitObjects(root);
  if (objects == null) return (paths: <String>[], bytes: 0);
  Set<String> its() => unfinishedBefore(root).difference(before);
  GitSweep sweep(Set<String> only, {required bool dryRun}) => sweepGitLeftovers(
    objects,
    before: DateTime.now().add(const Duration(minutes: 1)),
    loose: false,
    only: only,
    dryRun: dryRun,
  );
  final List<String> paths = <String>[];
  int bytes = 0;
  Set<String> closed = const <String>{};
  final Stopwatch sw = Stopwatch()..start();
  while (its().isNotEmpty) {
    final GitSweep s = sweep(closed, dryRun: false);
    paths.addAll(s.paths);
    bytes += s.bytes;
    if (sw.elapsed > patience) break;
    closed = sweep(its(), dryRun: true).paths.toSet();
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  return (paths: paths, bytes: bytes);
}
