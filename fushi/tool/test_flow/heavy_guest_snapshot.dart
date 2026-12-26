// The snapshot of another repository's checkout (heavy_guest.dart), as
// dist_snapshot.dart makes this one's: HEAD plus everything changed or new
// that is not ignored.
//
// Nothing is written into that repository, and git's refusal of a checkout
// another account owns does not apply: git is given the directories instead of
// finding them, and new objects go into a store of the scheduler's own, which
// reads the repository's as an alternate. That store is also what the snapshot
// is pushed from.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../sched/sched_dist_job.dart' show SchedJobSource;
import '../sched/sched_work.dart' show SchedSnapshot;
import 'dist_snapshot.dart';
import 'heavy_commands.dart';
import 'heavy_project_consent.dart';

/// Where git keeps the checkout at [root]: its own directory, and the one its
/// worktrees share. Read from its files (gitrepository-layout).
({String own, String common}) guestGitDirs(String root) {
  String own = '$root/.git';
  if (FileSystemEntity.isFileSync(own)) {
    final String line = File(own).readAsStringSync().trim();
    if (!line.startsWith('gitdir:')) {
      throw DistSnapshotError('$own names no git directory');
    }
    own = p.join(root, line.substring('gitdir:'.length).trim());
  }
  if (!Directory(own).existsSync()) {
    throw DistSnapshotError('no git directory at $own');
  }
  final File shared = File('$own/commondir');
  return (
    own: _slash(p.normalize(own)),
    common: _slash(
      p.normalize(
        shared.existsSync()
            ? p.join(own, shared.readAsStringSync().trim())
            : own,
      ),
    ),
  );
}

String _slash(String path) => path.replaceAll(r'\', '/');

class _GuestCheckout extends GitCheckout {
  const _GuestCheckout(super.root, this.env);
  final Map<String, String> env;

  @override
  Future<ProcessResult> git(
    List<String> args, {
    Map<String, String>? environment,
  }) => super.git(args, environment: <String, String>{...env, ...?environment});
}

/// How long one object store takes new snapshots; one two periods old has
/// nothing in it that a run still needs.
const Duration _storeAge = Duration(days: 7);

/// The store for snapshots of the repository at [common], made on first use.
Future<Directory> _store(Directory stateDir, String id, String common) async {
  final int period =
      DateTime.now().millisecondsSinceEpoch ~/ _storeAge.inMilliseconds;
  final String of = heavyProjectStoreTag(common);
  stateDir.createSync(recursive: true);
  for (final Directory d in stateDir.listSync().whereType<Directory>()) {
    final RegExpMatch? m = RegExp(
      r'-(\d+)\.git$',
    ).firstMatch(p.basename(d.path));
    if (m != null && int.parse(m[1]!) < period - 1) {
      try {
        d.deleteSync(recursive: true);
      } on FileSystemException {
        // Another run does it, or git still reads it.
      }
    }
  }
  final Directory store = Directory('${stateDir.path}/$id-$of-$period.git');
  final ProcessResult r = await GitCheckout(
    stateDir.path,
  ).git(<String>['init', '--quiet', '--bare', store.path]);
  if (r.exitCode != 0) {
    throw DistSnapshotError('git init ${store.path}: ${r.stderr}'.trim());
  }
  final File alternates = File('${store.path}/objects/info/alternates');
  final String line = '$common/objects\n';
  if (!alternates.existsSync() || alternates.readAsStringSync() != line) {
    alternates.parent.createSync(recursive: true);
    alternates.writeAsStringSync(line);
  }
  return store;
}

/// A guest does not necessarily have Fushi's ignore rules. Check the
/// *finished* tree, including tracked files and probes, before publishing
/// it. Refuse the entire upload instead of testing an incomplete tree.
/// This recognizes common local files, not secrets embedded in source.
bool heavyGuestPrivatePath(String name) {
  final String file = p.posix.basename(name).toLowerCase();
  if (file == '.env.example' || file == '.env.sample') return false;
  return const <String>{
        '.env',
        '.npmrc',
        '.pypirc',
        '.netrc',
        '_netrc',
        'local.properties',
        'key.properties',
        'credentials.json',
        'credentials.toml',
        'id_ed25519',
        'id_rsa',
        'id_ecdsa',
        'service-account.json',
      }.contains(file) ||
      file.startsWith('.env.') ||
      RegExp(
        r'(?:_secret\.dart|\.local\.json|\.(?:key|p12|pfx|pem|jks|keystore))$',
      ).hasMatch(file);
}

/// Additional conservative checks for projects outside the fixed catalog.
/// A detected risk leaves the *whole* run here, never a partial snapshot.
bool heavyProjectPrivatePath(String name) {
  final String path = name.replaceAll(r'\', '/').toLowerCase();
  return path
          .split('/')
          .any(
            const <String>{
              '.ssh',
              '.aws',
              '.gnupg',
              '.azure',
              '.kube',
              '.codex',
              '.claude',
              '.secrets',
              '.credentials',
              'node_modules',
              '.venv',
              '.dart_tool',
            }.contains,
          ) ||
      RegExp(
        r'(^|/)(?:\.git-credentials|\.envrc|\.pypirc|\.npmrc|auth\.json|secrets?(?:\..+)?|[^/]+\.(?:token|sqlite|sqlite3|db|kdbx|ovpn|mobileprovision))$',
      ).hasMatch(path);
}

/// The snapshot of the checkout at [root] of [repo], for the other machines;
/// null (said through [log]) when git cannot make one: the run stays here.
Future<SchedJobSource?> heavyGuestSource(
  String root,
  HeavyGuestRepo repo,
  Directory stateDir,
  void Function(String line) log, {
  String? workersConfig,
}) async {
  final bool project = repo.profile != null;
  final HeavyProjectRecord? grant = project
      ? HeavyProjectStore(stateDir.parent).read(heavyProjectId(repo.id) ?? '')
      : null;
  bool allowed({String? store, String? commit, String? tree}) =>
      !project ||
      heavyProjectMayUpload(
        repoId: repo.id,
        root: root,
        stateDir: stateDir.parent,
        workersConfig: workersConfig,
        snapshotRepo: store,
        snapshotCommit: commit,
        snapshotTree: tree,
      );
  if ((project && grant?.allowed != true) || !allowed()) {
    log('project upload not approved; running here');
    return null;
  }
  final Directory scratch = Directory.systemTemp.createTempSync('heavy_guest_');
  try {
    final ({String own, String common}) dirs = project
        ? heavyProjectGit(root)
        : guestGitDirs(root);
    final Directory store = await _store(stateDir, repo.id, dirs.common);
    final _GuestCheckout checkout = _GuestCheckout(root, <String, String>{
      'GIT_DIR': dirs.own,
      'GIT_WORK_TREE': root,
      'GIT_OBJECT_DIRECTORY': '${_slash(store.absolute.path)}/objects',
      'GIT_ALTERNATE_OBJECT_DIRECTORIES': '${dirs.common}/objects',
      'GIT_OPTIONAL_LOCKS': '0',
    });
    final DistSnapshot s = await createDistSnapshot(
      checkout,
      scratchDir: scratch,
    );
    final ProcessResult listing = await checkout.git(<String>[
      'ls-tree',
      '-r',
      '-z',
      s.tree,
    ]);
    if (listing.exitCode != 0) {
      throw DistSnapshotError('cannot verify the guest tree');
    }
    final Set<String> names = <String>{};
    for (final String row in (listing.stdout as String).split('\x00')) {
      if (row.isEmpty) continue;
      final int tab = row.indexOf('\t');
      if (tab < 0 ||
          (project &&
              !row.startsWith('100644 blob ') &&
              !row.startsWith('100755 blob '))) {
        log(
          'guest snapshot withheld: unverifiable file, symlink or submodule; running here',
        );
        return null;
      }
      final String name = row.substring(tab + 1);
      if (project && heavyProjectPrivatePath(name)) {
        log(
          'project snapshot withheld: potentially private files; running here',
        );
        return null;
      }
      names.add(name);
    }
    if (!names.containsAll(repo.markers) || names.any(heavyGuestPrivatePath)) {
      log(
        'guest snapshot withheld: missing project markers or local credential files; running here',
      );
      return null;
    }
    final ProcessResult lock = await checkout.git(<String>[
      'rev-parse',
      '--verify',
      '--quiet',
      '${s.tree}:${repo.lockFile}',
    ]);
    // The cloud transport needs a commit object as well as the tree.
    // Never send the original author's details, message or parent ids.
    String commit = s.commit;
    if (project) {
      final ProcessResult anon = await checkout.git(
        <String>['commit-tree', s.tree, '-m', 'project test snapshot'],
        environment: const <String, String>{
          'GIT_AUTHOR_NAME': 'scheduler',
          'GIT_AUTHOR_EMAIL': 'scheduler@localhost',
          'GIT_COMMITTER_NAME': 'scheduler',
          'GIT_COMMITTER_EMAIL': 'scheduler@localhost',
          'GIT_AUTHOR_DATE': '2026-01-01T00:00:00Z',
          'GIT_COMMITTER_DATE': '2026-01-01T00:00:00Z',
        },
      );
      commit = (anon.stdout as String).trim();
      if (anon.exitCode != 0 ||
          !RegExp(r'^[a-f0-9]{40}(?:[a-f0-9]{24})?$').hasMatch(commit)) {
        log('project snapshot unavailable; running here');
        return null;
      }
      final File checked = grant!.checkedSnapshot(
        store.path,
        repo.id,
        commit,
        s.tree,
      );
      if (!checked.existsSync()) {
        try {
          checked.createSync(exclusive: true);
        } on FileSystemException {
          // An identical snapshot may have completed concurrently.
          if (!checked.existsSync()) rethrow;
        }
      }
      if (!allowed(store: store.absolute.path, commit: commit, tree: s.tree)) {
        log('project snapshot unavailable or approval withdrawn; running here');
        return null;
      }
    }
    log(
      'snapshot ${commit.substring(0, 12)} of ${repo.id}'
      '${project
          ? ' (anonymous working tree)'
          : s.isHead
          ? ' (= HEAD)'
          : ' (HEAD + working tree)'}',
    );
    return SchedJobSource(
      snapshot: SchedSnapshot(
        repoRoot: _slash(store.absolute.path),
        commit: commit,
        base: project ? commit : s.base,
        tree: s.tree,
        guest: true,
      ),
      guestKey:
          'guest:${repo.id}:'
          '${lock.exitCode == 0 ? (lock.stdout as String).trim() : s.tree}',
    );
  } on DistSnapshotError catch (e) {
    log(
      project
          ? 'project snapshot not available; running here'
          : 'no snapshot of $root (${e.message}): this machine only',
    );
    return null;
  } on IOException catch (e) {
    log(
      project
          ? 'project snapshot not available; running here'
          : 'no snapshot of $root ($e): this machine only',
    );
    return null;
  } finally {
    scratch.deleteSync(recursive: true);
  }
}
