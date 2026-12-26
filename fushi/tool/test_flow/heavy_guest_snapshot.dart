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

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../sched/sched_dist_job.dart' show SchedJobSource;
import '../sched/sched_work.dart' show SchedSnapshot;
import 'dist_snapshot.dart';
import 'heavy_commands.dart';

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
  final String of = sha1
      .convert(utf8.encode(common.toLowerCase()))
      .toString()
      .substring(0, 10);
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

/// The snapshot of the checkout at [root] of [repo], for the other machines;
/// null (said through [log]) when git cannot make one: the run stays here.
Future<SchedJobSource?> heavyGuestSource(
  String root,
  HeavyGuestRepo repo,
  Directory stateDir,
  void Function(String line) log,
) async {
  final Directory scratch = Directory.systemTemp.createTempSync('heavy_guest_');
  try {
    final ({String own, String common}) dirs = guestGitDirs(root);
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
      '--name-only',
      s.tree,
    ]);
    if (listing.exitCode != 0) {
      throw DistSnapshotError('cannot verify the guest tree');
    }
    final Set<String> names = (listing.stdout as String).split('\x00').toSet();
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
    log(
      'snapshot ${s.commit.substring(0, 12)} of ${repo.id}'
      '${s.isHead ? ' (= HEAD)' : ' (HEAD + working tree)'}',
    );
    return SchedJobSource(
      snapshot: SchedSnapshot(
        repoRoot: _slash(store.absolute.path),
        commit: s.commit,
        base: s.base,
        tree: s.tree,
        guest: true,
      ),
      guestKey:
          'guest:${repo.id}:'
          '${lock.exitCode == 0 ? (lock.stdout as String).trim() : s.tree}',
    );
  } on DistSnapshotError catch (e) {
    log('no snapshot of $root (${e.message}): this machine only');
    return null;
  } on IOException catch (e) {
    log('no snapshot of $root ($e): this machine only');
    return null;
  } finally {
    scratch.deleteSync(recursive: true);
  }
}
