// The one way to run a git transfer (fetch, pull, clone) under a time limit.
//
// git writes what it receives to a temporary file and does not remove it when
// it is killed: a transfer that is cut off leaves up to its whole size behind,
// every time (disk/git_leftovers.dart). So whoever limits one ends all of it --
// git's helpers write the file, not the git that was started -- and deletes
// what it left. git_transfer_guard_test.dart fails for a limit put around a
// transfer any other way.
//
//   dart fushi/tool/git_transfer.dart update <checkout> [--limit=<seconds>]
//       brings a checkout nobody works in (the seed of a cloud machine,
//       tool/cloud_session/start.sh) to its branch's newest commit. A shallow
//       one gets that commit alone, never the history before it: `git pull`
//       in it downloads all of that first. Exit 0: it is there; 1: it is as it
//       was, and the last line says why. Ended at any point, the next one goes
//       on from there: [updateDeployedCheckout].
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'disk/file_lock.dart' show fileLockHeld;
import 'disk/free_space.dart' show sizeText;
import 'disk/git_leftovers.dart';
import 'disk/open_paths.dart';
import 'test_flow/git_bash.dart';
import 'test_flow/step_processes.dart';

/// How a transfer ended.
class GitTransfer {
  const GitTransfer({
    required this.exitCode,
    required this.output,
    required this.overran,
    required this.left,
  });

  final int exitCode;
  final String output;

  /// It was ended at its limit.
  final bool overran;

  /// What it had left behind, now deleted.
  final GitSweep left;

  bool get ok => exitCode == 0 && !overran;

  /// Why it failed, in one line.
  String why(Duration limit) {
    if (overran) return 'it took more than ${limit.inSeconds}s';
    final List<String> lines = <String>[
      for (final String l in const LineSplitter().convert(output))
        if (l.trim().isNotEmpty) l.trim(),
    ];
    return lines.lastWhere(
      (String l) => RegExp(r'^(fatal|error)').hasMatch(l),
      orElse: () => lines.isEmpty ? 'exit $exitCode' : lines.last,
    );
  }
}

/// Runs [command] -- a git transfer into the repository at [root], or a script
/// that is one -- there for at most [limit]. When it fails or is ended, what it
/// left in the repository is deleted.
Future<GitTransfer> runTransfer(
  String root,
  List<String> command, {
  required Duration limit,
}) => inStepProcesses((StepProcesses steps) async {
  final Set<String> before = unfinishedBefore(root);
  final Process p = await steps.start(
    command.first,
    command.sublist(1),
    workingDirectory: root,
    // Asking for a password would only use up the time.
    environment: const <String, String>{'GIT_TERMINAL_PROMPT': '0'},
  );
  unawaited(p.stdin.close());
  final StringBuffer out = StringBuffer();
  final Future<void> read = Future.wait(<Future<void>>[
    for (final Stream<List<int>> s in <Stream<List<int>>>[p.stdout, p.stderr])
      s.transform(const Utf8Decoder(allowMalformed: true)).forEach(out.write),
  ]);
  bool overran = false;
  final int code = await p.exitCode.timeout(
    limit,
    onTimeout: () async {
      overran = true;
      await steps.end(p);
      return p.exitCode;
    },
  );
  await steps.end(p);
  await read;
  return GitTransfer(
    exitCode: code,
    output: '$out',
    overran: overran,
    left: code == 0 && !overran
        ? (paths: const <String>[], bytes: 0)
        : await sweepEndedTransfer(root, before: before),
  );
});

ProcessResult _git(String root, List<String> args) => Process.runSync(
  'git',
  <String>['-C', root, ...args],
  stdoutEncoding: utf8,
  stderrEncoding: utf8,
);

String? _gitSaid(String root, List<String> args) {
  final ProcessResult r = _git(root, args);
  return r.exitCode == 0 ? '${r.stdout}'.trim() : null;
}

/// Where an update of a checkout that was ended half-way was: `from` the commit
/// it was at, `to` the one its files were being changed to. `to` is there from
/// before the first file is touched until all are known to be one or the other
/// ([_takeBack]).
const String _from = 'refs/fushi/update/from';
const String _to = 'refs/fushi/update/to';

/// In the git directory, beside them: the files that were somebody's when the
/// update began, NUL after each.
const String _theirs = 'fushi-update-theirs';

/// Brings [root] to the newest commit of its branch at origin; null when it is
/// there, else why it is as it was. Nothing in it is lost: with commits of its
/// own it is left alone, and a file changed in it keeps the change or stops
/// the update (`reset --keep`).
///
/// It may be killed at any point, and the next one still gets there: whether a
/// commit is the checkout's own is asked of the commit, not of `origin/<branch>`
/// (which the fetch moves long before the files follow), files that were being
/// written are told from files somebody changed by [_from], [_to] and [_theirs],
/// and lock files of a git that was killed go once they are [stale] and closed.
///
/// The same holds for a git that failed by itself, on a full disk above all: it
/// stops where it is, with some files new, one half-written and the rest old.
/// Those are put back at once, and when there is no room even for that, by the
/// next update.
///
/// [fetch]: tool/git_fetch_commit.sh.
Future<String?> updateDeployedCheckout(
  String root, {
  required Duration limit,
  required String fetch,
  Duration stale = const Duration(minutes: 2),
}) async {
  final String? dir = _gitSaid(root, <String>[
    'rev-parse',
    '--absolute-git-dir',
  ]);
  if (dir == null) return 'it is no git checkout';
  // Two sessions that start at once: the second finds it done.
  final RandomAccessFile lock;
  try {
    lock = File('$dir/fushi-update.lock').openSync(mode: FileMode.append);
  } on FileSystemException catch (e) {
    return 'nothing can be written there: $e';
  }
  final Stopwatch waited = Stopwatch()..start();
  try {
    while (true) {
      try {
        lock.lockSync(FileLock.exclusive);
        break;
      } on FileSystemException catch (e) {
        if (!fileLockHeld(e)) return 'it cannot be locked: $e';
        if (waited.elapsed >= limit) return 'another process is updating it';
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
    return await _update(root, dir, limit: limit, fetch: fetch, stale: stale);
  } finally {
    lock.closeSync();
  }
}

Future<String?> _update(
  String root,
  String dir, {
  required Duration limit,
  required String fetch,
  required Duration stale,
}) async {
  final String? branch = _gitSaid(root, <String>[
    'symbolic-ref',
    '--quiet',
    '--short',
    'HEAD',
  ]);
  String? commit(String ref) => _gitSaid(root, <String>[
    'rev-parse',
    '--verify',
    '--quiet',
    '$ref^{commit}',
  ]);
  final String? head = commit('HEAD');
  if (branch == null || head == null) return 'it is on no branch';
  final String remote = 'refs/remotes/origin/$branch';
  _dropAbandoned(dir, <String>['refs/heads/$branch', remote], stale);
  void forget(String ref) => _git(root, <String>['update-ref', '-d', ref]);

  final File theirs = File('$dir/$_theirs');
  final String? to = commit(_to);
  if (to != null) {
    // Not when somebody has moved it to another commit since.
    if (to != head && commit(_from) == head) {
      final String? why = _takeBack(
        root,
        head,
        to,
        theirs.existsSync()
            ? theirs.readAsStringSync().split('\u0000').toSet()
            : const <String>{},
      );
      if (why != null) return _halfWay(head, to, why);
    }
    forget(_to);
  }
  if (to != head &&
      commit(_from) != head &&
      commit(remote) != head &&
      !_wasFetched(root, dir, head, remote)) {
    return 'it has commits of its own on $branch';
  }
  if (_note(root, _from, head) case final String why) return why;
  // As shallow or whole as it is: git_fetch_commit.sh sees to that.
  final GitTransfer got = await runTransfer(root, <String>[
    resolveBash(),
    fetch,
    'origin',
    'refs/heads/$branch',
  ], limit: limit);
  if (!got.ok) {
    // The one before may have been killed without the fetch it had started.
    final bool busy = got.output.contains(RegExp(r"\.lock': File exists"));
    return '${busy ? 'another git is at work there, maybe the fetch of the update before, which has not ended: ' : ''}'
        '${got.why(limit)}'
        '${got.left.paths.isEmpty ? '' : ' (deleted the ${sizeText(got.left.bytes)} it left)'}';
  }
  final String? tip = commit('FETCH_HEAD');
  if (tip == null) return 'nothing was fetched';
  // A file with new times and its old content is no change, but `--keep` takes
  // it for one: those just put back, and any that was touched.
  _git(root, <String>['update-index', '-q', '--refresh']);
  // Not one file is touched before all that takes to undo it is written.
  final Set<String> own;
  try {
    own = _ofSomebody(root, head, tip);
    theirs.writeAsStringSync(own.join('\u0000'), flush: true);
  } on Exception catch (e) {
    return 'nothing was changed: $e';
  }
  if (_note(root, _to, tip) case final String why) return why;
  final ProcessResult moved = _git(root, <String>[
    'reset',
    '--quiet',
    '--keep',
    tip,
  ]);
  if (moved.exitCode != 0 && commit('HEAD') != tip) {
    // The first line names the file, the last only that it did not go.
    final String failed = _firstLine(moved, 'git reset');
    // What it did not like it says before it touches a file, but a disk that
    // fills up stops it in the middle: its exit code is the same.
    final String? why = _takeBack(root, head, tip, own);
    if (why != null) return '$failed; ${_halfWay(head, tip, why)}';
    forget(_to);
    return failed;
  }
  _git(root, <String>['update-ref', remote, tip]);
  _git(root, <String>['update-ref', _from, tip]);
  forget(_to);
  return null;
}

/// Whether [head] came from the remote, whatever has moved since: a commit made
/// here is neither where a shallow history ends nor in the remote's.
bool _wasFetched(String root, String dir, String head, String remote) {
  final File shallow = File('$dir/shallow');
  return (shallow.existsSync() && shallow.readAsLinesSync().contains(head)) ||
      _git(root, <String>[
            'merge-base',
            '--is-ancestor',
            head,
            remote,
          ]).exitCode ==
          0;
}

/// Deletes what a git that was killed in the repository at [dir] left: its lock
/// files, which every later git would stop at, and what it had received.
void _dropAbandoned(String dir, List<String> refs, Duration stale) {
  final DateTime before = DateTime.now().subtract(stale);
  OpenPaths? open;
  for (final String name in <String>[
    'index',
    'HEAD',
    'shallow',
    'packed-refs',
    'config',
    ...refs,
    _from,
    _to,
  ]) {
    final File f = File('$dir/$name.lock');
    if (!f.existsSync()) continue;
    open ??= OpenPaths.now();
    // Windows does not say what is open, and refuses to delete it.
    if (open == null && !Platform.isWindows) return;
    try {
      if (f.lastModifiedSync().isBefore(before) &&
          !(open?.holds(f.path) ?? false)) {
        f.deleteSync();
      }
    } on FileSystemException {
      // Gone, or open.
    }
  }
  sweepGitLeftovers('$dir/objects', before: before);
}

String _firstLine(ProcessResult r, String what) => const LineSplitter()
    .convert('${r.stderr}'.trim())
    .firstWhere(
      (String l) => l.trim().isNotEmpty,
      orElse: () => '$what: exit ${r.exitCode}',
    );

/// Sets [ref] to [commit]; why it could not.
String? _note(String root, String ref, String commit) {
  final ProcessResult r = _git(root, <String>['update-ref', ref, commit]);
  return r.exitCode == 0
      ? null
      : 'nothing was changed: ${_firstLine(r, 'git update-ref')}';
}

String _halfWay(String from, String to, String why) =>
    'its files are between ${from.substring(0, 12)} and ${to.substring(0, 12)} '
    'and could not be put back yet, which the next update tries again: $why';

/// The names a git command says, NUL after each; throws when it fails.
Set<String> _gitNames(String root, List<String> args) {
  final ProcessResult r = Process.runSync(
    'git',
    <String>['-C', root, ...args],
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (r.exitCode != 0) {
    throw ProcessException(
      'git',
      args,
      _firstLine(r, 'git ${args.first}'),
      r.exitCode,
    );
  }
  return '${r.stdout}'
      .split('\u0000')
      .where((String n) => n.isNotEmpty)
      .toSet();
}

const List<String> _asNames = <String>['--name-only', '--no-renames', '-z'];

/// The files that are not as in [from], in the index too, and those there where
/// [to] has a new one.
Set<String> _ofSomebody(String root, String from, String to) => <String>{
  ..._gitNames(root, <String>['diff', ..._asNames]),
  ..._gitNames(root, <String>['diff', '--cached', ..._asNames, from]),
  for (final String n in _gitNames(root, <String>[
    'diff', '--diff-filter=A', ..._asNames, from, to, //
  ]))
    if ((_typeIn(root, n) ?? FileSystemEntityType.notFound) !=
        FileSystemEntityType.notFound)
      n,
};

/// What [name] is in [root]; null when there is a link on the way to it, for
/// then it is somewhere else.
FileSystemEntityType? _typeIn(String root, String name) {
  final List<String> parts = name.split('/');
  for (int i = 1; i < parts.length; i++) {
    if (FileSystemEntity.isLinkSync('$root/${parts.take(i).join('/')}')) {
      return null;
    }
  }
  return FileSystemEntity.typeSync('$root/$name', followLinks: false);
}

/// Undoes what `reset --keep` had done to the files of [root], which is at
/// [from], when it ended on the way to [to]. Null once every file is as in
/// [from] again, else why not.
///
/// [theirs] ([_ofSomebody] before it) are not touched: with one of them in its
/// way git does not begin. Of the others one is put back only when it is gone,
/// or holds [to]'s version, or the beginning of either (the one being written,
/// then or by an undoing that ended half-way as well): what somebody changed
/// after that holds something else and stays.
String? _takeBack(String root, String from, String to, Set<String> theirs) {
  try {
    final Set<String> changed = _gitNames(root, <String>[
      'diff', ..._asNames, from, to, //
    ]).difference(theirs);
    final Set<String> added = _gitNames(root, <String>[
      'diff', '--diff-filter=A', ..._asNames, from, to, //
    ]).difference(theirs);
    final Set<String> deleted = _gitNames(root, <String>[
      'diff', '--diff-filter=D', ..._asNames, from, to, //
    ]);
    // The index is written last, at once: [from]'s, or by now [to]'s. What
    // somebody has put in it stays there.
    final Set<String> index = _gitNames(root, <String>[
      'diff', '--cached', ..._asNames, from, //
    ]).intersection(changed);
    _inBatches(
      index,
      (List<String> some) => _git(root, <String>[
        '--literal-pathspecs', 'reset', '--quiet', from, '--', ...some, //
      ]),
    );
    Set<String> written() => <String>{
      for (final String n in added)
        if (_beginsLike(root, n, to)) n,
    };
    // `git diff`, not `diff-files`: that also names what has other times only.
    Set<String> old() => <String>{
      for (final String n in _gitNames(root, <String>[
        'diff', ..._asNames, //
      ]).intersection(changed))
        if (_typeIn(root, n) == FileSystemEntityType.notFound ||
            _onlyEmpty(root, n) ||
            (!deleted.contains(n) && _beginsLike(root, n, to)) ||
            _beginsLike(root, n, from))
          n,
    };

    // New ones first: a directory may be where a file was, or a file where a
    // directory was, and their room is needed for the old ones.
    for (final String n in written()) {
      final String path = '$root/$n';
      FileSystemEntity.isLinkSync(path)
          ? Link(path).deleteSync()
          : File(path).deleteSync();
      _dropEmpty(root, n);
    }
    _inBatches(
      old(),
      (List<String> some) => _git(root, <String>[
        'checkout-index', '--force', '--', ...some, //
      ]),
    );
    final Set<String> left = <String>{...written(), ...old()};
    return left.isEmpty ? null : '${left.length} files, ${left.first} first';
  } on Exception catch (e) {
    return '$e'.split('\n').first;
  }
}

/// Runs [git] with [names], some at a time; throws when one fails.
void _inBatches(
  Set<String> names,
  ProcessResult Function(List<String> some) git,
) {
  final List<String> all = names.toList();
  for (int i = 0; i < all.length; i += 200) {
    final ProcessResult r = git(all.skip(i).take(200).toList());
    if (r.exitCode != 0) {
      throw FileSystemException(_firstLine(r, 'git'), all[i]);
    }
  }
}

/// Whether [name] is a directory with no file in it: git makes those before
/// what goes in.
bool _onlyEmpty(String root, String name) =>
    _typeIn(root, name) == FileSystemEntityType.directory &&
    Directory('$root/$name')
        .listSync(recursive: true, followLinks: false)
        .every((FileSystemEntity e) => e is Directory);

/// Deletes the directories above [name] that have nothing in them now.
void _dropEmpty(String root, String name) {
  final List<String> parts = name.split('/');
  for (int i = parts.length - 1; i > 0; i--) {
    final Directory d = Directory('$root/${parts.take(i).join('/')}');
    if (!d.existsSync()) continue;
    if (d.listSync(followLinks: false).isNotEmpty) return;
    d.deleteSync();
  }
}

/// Whether the file [name] in [root] is that of [commit], which has one, as git
/// writes it, or its beginning. Throws when git does not say.
bool _beginsLike(String root, String name, String commit) {
  final FileSystemEntityType? type = _typeIn(root, name);
  if (type != FileSystemEntityType.file && type != FileSystemEntityType.link) {
    return false;
  }
  final ProcessResult r = Process.runSync(
    'git',
    <String>['-C', root, 'cat-file', '--filters', '$commit:$name'],
    stdoutEncoding: null,
    stderrEncoding: utf8,
  );
  if (r.exitCode != 0) {
    throw FileSystemException('git cat-file: exit ${r.exitCode}', name);
  }
  final List<int> want = r.stdout as List<int>;
  final String path = '$root/$name';
  final List<int> has = type == FileSystemEntityType.link
      ? utf8.encode(Link(path).targetSync())
      : File(path).readAsBytesSync();
  if (has.length > want.length) return false;
  for (int i = 0; i < has.length; i++) {
    if (has[i] != want[i]) return false;
  }
  return true;
}

Future<void> main(List<String> args) async {
  final List<String> words = args
      .where((String a) => !a.startsWith('--'))
      .toList();
  final int? limit = int.tryParse(
    args
        .firstWhere(
          (String a) => a.startsWith('--limit='),
          orElse: () => '--limit=90',
        )
        .substring('--limit='.length),
  );
  if (words.length != 2 || words.first != 'update' || (limit ?? 0) <= 0) {
    stderr.writeln(
      'usage: dart fushi/tool/git_transfer.dart update <checkout> '
      '[--limit=<seconds>]',
    );
    exit(64);
  }
  final String? why = await updateDeployedCheckout(
    words[1],
    limit: Duration(seconds: limit!),
    fetch: File.fromUri(
      Platform.script.resolve('../../tool/git_fetch_commit.sh'),
    ).path,
  );
  if (why != null) {
    stdout.writeln(why);
    exit(1);
  }
}
