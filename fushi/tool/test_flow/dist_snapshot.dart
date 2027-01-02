/// The commit a `tool/dist_test.dart` run ships to its workers: HEAD plus the
/// working tree's uncommitted changes, minus the real secret values.
///
/// Built through a throw-away index (`GIT_INDEX_FILE`), so the real index, the
/// stash stack (shared by every worktree) and HEAD are never touched.
///
/// The secret rule (docs/specs/2026-10-24-distributed-unit-tests.md §1): the
/// real baked-in secrets live in gitignored `*_secret.dart` files, which
/// `git add -A` never picks up (the worker generates empty ones from their
/// templates, fushi/tool/baked_secrets.dart). A skip-worktree file -- the
/// scheme those secrets used before 2026-12-02, and still possible for any
/// other local override -- carries no skip-worktree bit in a fresh index, so a
/// plain `git add -A` would ship its local content; skip-worktree files are
/// excluded from the add, and the finished tree is checked blob by blob
/// against HEAD before anything leaves the box.
library;

import 'dart:convert' show utf8;
import 'dart:io';

/// A finished snapshot.
class DistSnapshot {
  const DistSnapshot({
    required this.commit,
    required this.base,
    required this.tree,
    required this.isHead,
    required this.protectedPaths,
  });

  final String commit;

  /// HEAD: [commit] itself, or its parent.
  final String base;

  final String tree;

  /// True when the working tree had no change: [commit] is HEAD itself.
  final bool isHead;

  /// The skip-worktree paths that were held at their HEAD content.
  final List<String> protectedPaths;
}

class DistSnapshotError implements Exception {
  DistSnapshotError(this.message);
  final String message;
  @override
  String toString() => 'DistSnapshotError: $message';
}

/// A checkout's top level ([root]), running `git` there.
///
/// A class with a `git` method rather than a function value: every call site
/// reads `repo.git(<String>[…])`, so the git-entry guard
/// (fushi/test/tools/git_entry_env_test.dart) reads its argument list by name.
/// A function value runs under whatever name it was bound to, and a call site
/// with a name that does not say git is never scanned.
class GitCheckout {
  const GitCheckout(this.root);

  final String root;

  Future<ProcessResult> git(
    List<String> args, {
    Map<String, String>? environment,
  }) => Process.run(
    'git',
    args,
    workingDirectory: root,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
    environment: environment,
  );
}

Future<String> _git(
  GitCheckout repo,
  List<String> args, {
  Map<String, String>? environment,
}) async {
  final ProcessResult r = await repo.git(args, environment: environment);
  if (r.exitCode != 0) {
    throw DistSnapshotError(
      'git ${args.join(' ')} failed (${r.exitCode}): '
      '${(r.stderr as String).trim()}',
    );
  }
  return (r.stdout as String).trim();
}

/// With -z even names containing spaces or quotes are literal pathspecs.
/// A lower-case 's' is skip-worktree plus assume-unchanged.
Future<({List<String> protected, bool ordinary})> _indexFlags(
  GitCheckout repo,
) async {
  final String out = await _git(repo, <String>['ls-files', '-v', '-z']);
  final protected = <String>[];
  bool ordinary = true;
  for (final entry in out.split('\x00')) {
    if (entry.isEmpty) continue;
    if (entry.startsWith('S ') || entry.startsWith('s ')) {
      protected.add(entry.substring(2));
    }
    // Never inherit an assume-unchanged bit, a conflict or a sparse
    // checkout's skip flags. Those checkouts use the original fresh index.
    if (!entry.startsWith('H ')) ordinary = false;
  }
  return (protected: protected..sort(), ordinary: ordinary);
}

Future<List<String>> skipWorktreePaths(GitCheckout repo) async =>
    (await _indexFlags(repo)).protected;

/// Single-tree read-tree -m carries stat data across only for entries whose
/// content matches HEAD. Use a private copy so no checkout lock is taken.
/// Preserve the old index timestamp for Git's racy-file checks. If the
/// source index changes underneath us or cannot be used, start fresh.
Future<bool> _seedSnapshotIndex(
  GitCheckout repo,
  File copy,
  String head,
) async {
  try {
    final path = await _git(repo, <String>[
      'rev-parse',
      '--path-format=absolute',
      '--git-path',
      'index',
    ]);
    final source = File(path);
    final before = await source.stat();
    if (before.type != FileSystemEntityType.file || await copy.exists()) {
      return false;
    }
    await source.copy(copy.path);
    await copy.setLastModified(before.modified);
    final after = await source.stat();
    if (after.modified != before.modified || after.size != before.size) {
      return false;
    }
    final result = await repo.git(
      <String>['read-tree', '-m', '-i', head],
      environment: <String, String>{'GIT_INDEX_FILE': copy.path},
    );
    return result.exitCode == 0;
  } on FileSystemException {
    return false;
  } on DistSnapshotError {
    return false;
  }
}

/// Builds the snapshot. [scratchDir] holds the temporary index and is left
/// to the caller to delete.
Future<DistSnapshot> createDistSnapshot(
  GitCheckout repo, {
  required Directory scratchDir,
  // Only an identified generated directory may be excluded. Never leave
  // tracked files at an earlier version or conceal a staged source.
  Set<String> generatedDirectories = const <String>{},
}) async {
  if (generatedDirectories.isNotEmpty) {
    for (final String dir in generatedDirectories) {
      if (dir.contains(RegExp(r'[\\:\x00-\x1f]')) ||
          dir
              .split('/')
              .any(
                (String s) =>
                    s.isEmpty ||
                    s == '..' ||
                    s == '.' ||
                    s.toLowerCase() == '.git',
              )) {
        throw DistSnapshotError('invalid generated directory');
      }
    }
    final String tracked = await _git(repo, <String>[
      'ls-files',
      '--cached',
      '-z',
      '--',
      for (final String dir in generatedDirectories) ':(top,literal)$dir',
    ]);
    if (tracked.isNotEmpty) {
      throw DistSnapshotError('generated directory contains tracked files');
    }
  }
  final flags = await _indexFlags(repo);
  final protectedPaths = flags.protected;
  final String head = await _git(repo, <String>['rev-parse', 'HEAD']);
  final String headTree = await _git(repo, <String>[
    'rev-parse',
    '$head^{tree}',
  ]);

  final copy = File('${scratchDir.absolute.path}/dist-seed.index');
  final reused = flags.ordinary && await _seedSnapshotIndex(repo, copy, head);
  final Map<String, String> env = <String, String>{
    'GIT_INDEX_FILE': reused
        ? copy.path
        : '${scratchDir.absolute.path}/dist.index',
  };
  if (!reused) await _git(repo, <String>['read-tree', head], environment: env);
  await _git(repo, <String>[
    'add',
    '-A',
    '--',
    ':/',
    for (final String path in protectedPaths) ':(top,exclude,literal)$path',
    for (final String path in generatedDirectories)
      ':(top,exclude,literal)$path',
  ], environment: env);
  final String tree = await _git(repo, <String>[
    'write-tree',
  ], environment: env);

  await verifySnapshotKeepsHeadSecrets(
    repo,
    tree: tree,
    protectedPaths: protectedPaths,
  );

  if (tree == headTree) {
    return DistSnapshot(
      commit: head,
      base: head,
      tree: tree,
      isHead: true,
      protectedPaths: protectedPaths,
    );
  }
  final String commit = await _git(
    repo,
    <String>['commit-tree', tree, '-p', head, '-m', 'dist_test snapshot'],
    environment: <String, String>{
      // Fixed identity: the snapshot never lands on a branch, and a missing
      // user.email must not abort a test run.
      'GIT_AUTHOR_NAME': 'dist_test',
      'GIT_AUTHOR_EMAIL': 'dist_test@localhost',
      'GIT_COMMITTER_NAME': 'dist_test',
      'GIT_COMMITTER_EMAIL': 'dist_test@localhost',
    },
  );
  return DistSnapshot(
    commit: commit,
    base: head,
    tree: tree,
    isHead: false,
    protectedPaths: protectedPaths,
  );
}

/// Throws unless every [protectedPaths] entry has the same blob (or the same
/// absence) in [tree] as in HEAD. The last gate before a push.
Future<void> verifySnapshotKeepsHeadSecrets(
  GitCheckout repo, {
  required String tree,
  required List<String> protectedPaths,
}) async {
  for (final String path in protectedPaths) {
    final ProcessResult inHead = await repo.git(<String>[
      'rev-parse',
      '--verify',
      '--quiet',
      'HEAD:$path',
    ]);
    final ProcessResult inTree = await repo.git(<String>[
      'rev-parse',
      '--verify',
      '--quiet',
      '$tree:$path',
    ]);
    final String headBlob = inHead.exitCode == 0
        ? (inHead.stdout as String).trim()
        : '';
    final String treeBlob = inTree.exitCode == 0
        ? (inTree.stdout as String).trim()
        : '';
    if (headBlob != treeBlob) {
      throw DistSnapshotError(
        'snapshot tree $tree carries a working-tree version of the '
        'skip-worktree file $path (HEAD blob "$headBlob", snapshot blob '
        '"$treeBlob"); refusing to ship a real secret to another machine',
      );
    }
  }
}
