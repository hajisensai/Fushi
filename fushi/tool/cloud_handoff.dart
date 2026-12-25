// What a cloud session that writes code may not do itself (write a commit
// status, delete a branch, reach the feedback database), done for it by the
// owner's machine (docs/agent/cloud-units.md). It goes through the scheduler's
// mailbox (sched/sched_cloud_box.dart), one branch each way per session.
//
// In the session:
//
//   fushi-handoff gate <PR>            the local merge gate
//   fushi-handoff delete-branch <name> a claude/ branch that was merged
//   fushi-handoff feedback <bug|suggestion|other> <title> <file>
//   fushi-handoff status               what came of them
//
// (tool/cloud_session/setup.sh puts it on the PATH: this file, with the
// environment's own Dart.) The first two are about the repository they are
// typed in, one of [kHandoffRepos], or --repo=owner/name.
//
// On the owner's machine, every two minutes (tool/cloud_session/
// install_handoff_task.ps1):
//
//   dart tool/cloud_handoff.dart serve
//
// Only the operations of [handoffRefusal], never a command line: a session
// reads web pages and other people's text, and what it was talked into must
// not run on the owner's machine. Each one checks for itself that it may be
// done; merging is not among them, that takes the owner's word.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'cloud_units.dart' show cloudUnitsRefusal, kCloudUnitsRepo;
import 'sched/sched_cloud_box.dart';
import 'sched/sched_remote_cloud.dart' show SchedCloudConfig, schedCloudId;
import 'test_flow/gh.dart' show runGh;
import 'test_flow/heavy_job.dart' show heavyStateDir;
import 'test_flow/heavy_offload.dart' show heavyOffloadConfig;
import 'test_flow/merge_permission.dart'
    show kMergeAllowlistWorkflow, parseMergeAllowlist;

/// The repositories a gate or a branch may be of -> the key of the owner's
/// checkout in cloud.local.json's `repos`; null: the one this file is in.
const Map<String, String?> kHandoffRepos = <String, String?>{
  kCloudUnitsRepo: null,
  'hajisensai/fushi-layout': 'fushi-layout',
};

/// An ask nobody got to for this long is dropped: the pull request has moved
/// on by then.
const Duration kHandoffKept = Duration(days: 2);

/// The developer account feedback is filed under (CLAUDE.md).
const String _feedbackAs = 'wBtFO05mSuEKt1Iq';

/// One thing asked for.
class HandoffAsk {
  const HandoffAsk({
    required this.id,
    required this.op,
    required this.args,
    required this.atMs,
  });

  final String id;
  final String op;
  final List<String> args;
  final int atMs;

  String encode() =>
      jsonEncode(<String, Object?>{'op': op, 'args': args, 'atMs': atMs});

  static HandoffAsk? decode(String id, String text) {
    if (!kCloudId.hasMatch(id)) return null;
    try {
      final Object? m = jsonDecode(text);
      if (m is! Map) return null;
      final Object? op = m['op'];
      final Object? args = m['args'];
      final Object? at = m['atMs'];
      if (op is! String || args is! List || at is! int) return null;
      if (!args.every((Object? a) => a is String)) return null;
      return HandoffAsk(id: id, op: op, args: args.cast<String>(), atMs: at);
    } on FormatException {
      return null;
    }
  }
}

/// Why [op] with [args] is not a thing that can be asked for; null: it is.
/// Both ends ask this, the owner's machine before anything else.
String? handoffRefusal(String op, List<String> args) {
  if (op == 'gate' || op == 'delete-branch') {
    if (args.length != 2 || !kHandoffRepos.containsKey(args[0])) {
      return '$op takes one of ${kHandoffRepos.keys.join(', ')} and what of it';
    }
  }
  switch (op) {
    case 'gate':
      return RegExp(r'^[1-9]\d{0,8}$').hasMatch(args[1])
          ? null
          : 'gate takes a pull request number';
    case 'delete-branch':
      return RegExp(
                r'^claude/[A-Za-z0-9][A-Za-z0-9._/-]*$',
              ).hasMatch(args[1]) &&
              !args[1].contains('..')
          ? null
          : 'delete-branch takes the name of a claude/ branch';
    case 'feedback':
      if (args.length != 3 ||
          !const <String>{'bug', 'suggestion', 'other'}.contains(args[0])) {
        return 'feedback takes bug|suggestion|other, a title and a text';
      }
      return args[1].trim().isEmpty ||
              args[1].length > 200 ||
              args[2].trim().isEmpty ||
              args[2].length > 20000
          ? 'feedback takes a title of up to 200 and a text of up to 20000 '
                'characters'
          : null;
  }
  return 'no such operation: $op';
}

/// How an ask stands: `running`, `done`, `refused` or `failed`, and why.
typedef HandoffOutcome = ({String state, String note});

String _encodeOutcome(HandoffOutcome o) =>
    jsonEncode(<String, Object?>{'state': o.state, 'note': o.note});

HandoffOutcome? _decodeOutcome(String text) {
  try {
    final Object? m = jsonDecode(text);
    if (m is Map && m['state'] is String && m['note'] is String) {
      return (state: m['state'] as String, note: m['note'] as String);
    }
  } on FormatException {
    // Cut short.
  }
  return null;
}

Map<String, String> _byId(Map<String, String> files) => <String, String>{
  for (final MapEntry<String, String> e in files.entries)
    if (e.key.endsWith('.json')) e.key.substring(0, e.key.length - 5): e.value,
};

/// The session's end, at [desk] of the mailbox.
class HandoffClient {
  HandoffClient({required this.box, required this.desk});
  final CloudBox box;
  final String desk;

  Future<Map<String, String>> _files(String branch) async =>
      (await box.tips()).containsKey(branch)
      ? _byId(await box.fetch(branch))
      : const <String, String>{};

  /// Every ask of this session that still counts, the oldest first.
  Future<List<HandoffAsk>> _asks(int nowMs) async {
    final List<HandoffAsk> asks = <HandoffAsk>[];
    for (final MapEntry<String, String> e in (await _files(
      cloudAskBranch(desk),
    )).entries) {
      final HandoffAsk? a = HandoffAsk.decode(e.key, await box.read(e.value));
      if (a != null && nowMs - a.atMs < kHandoffKept.inMilliseconds) {
        asks.add(a);
      }
    }
    return asks..sort((HandoffAsk a, HandoffAsk b) => a.atMs.compareTo(b.atMs));
  }

  /// Leaves the ask in the mailbox; its id. Throws [FormatException] when it
  /// is not one.
  Future<String> ask(String op, List<String> args) async {
    final String? bad = handoffRefusal(op, args);
    if (bad != null) throw FormatException(bad);
    final int now = DateTime.now().millisecondsSinceEpoch;
    final String branch = cloudAskBranch(desk);
    final HandoffAsk mine = HandoffAsk(
      id: schedCloudId(),
      op: op,
      args: args,
      atMs: now,
    );
    for (int attempt = 1; ; attempt++) {
      // Two asks at once: the second finds the branch moved, and reads again.
      final String tip = (await box.tips())[branch] ?? '';
      try {
        await box.publish(branch, <String, String>{
          for (final HandoffAsk a in <HandoffAsk>[...await _asks(now), mine])
            '${a.id}.json': await box.store(a.encode()),
        }, expect: tip);
        return mine.id;
      } on CloudBoxError {
        if (attempt == 4) rethrow;
      }
    }
  }

  /// This session's asks and how each stands; null: not got to yet.
  Future<List<(HandoffAsk, HandoffOutcome?)>> status() async {
    final Map<String, String> did = await _files(cloudDidBranch(desk));
    return <(HandoffAsk, HandoffOutcome?)>[
      for (final HandoffAsk a in await _asks(
        DateTime.now().millisecondsSinceEpoch,
      ))
        (
          a,
          did[a.id] == null ? null : _decodeOutcome(await box.read(did[a.id]!)),
        ),
    ];
  }
}

/// Does an ask that [handoffRefusal] lets through.
typedef HandoffDo = Future<HandoffOutcome> Function(HandoffAsk ask);

/// The owner's end. What was taken up is on record in [records] before it is
/// done, so nothing is ever done twice.
class HandoffServer {
  HandoffServer({
    required this.box,
    required this.records,
    required this.act,
    required this.log,
    this.poll = const Duration(seconds: 30),
  });

  final CloudBox box;
  final Directory records;
  final HandoffDo act;
  final void Function(String line) log;

  /// How often the mailbox is looked at while a gate runs.
  final Duration poll;

  final List<(String, HandoffAsk)> _gates = <(String, HandoffAsk)>[];
  final Set<String> _changed = <String>{};

  File _record(String desk, String id) =>
      File('${records.path}/$desk/$id.json');

  void _write(String desk, String id, HandoffOutcome o) {
    final File f = _record(desk, id)..parent.createSync(recursive: true);
    f.writeAsStringSync(_encodeOutcome(o), flush: true);
    _changed.add(desk);
  }

  /// Everything asked for by now, and what is asked for while it is done.
  /// Gates one after another; the rest at once, also beside a gate.
  Future<void> serve() async {
    _recover();
    await _look();
    while (_gates.isNotEmpty) {
      final (String desk, HandoffAsk ask) = _gates.removeAt(0);
      bool over = false;
      final Completer<void> ended = Completer<void>();
      unawaited(
        _do(desk, ask).whenComplete(() {
          over = true;
          ended.complete();
        }),
      );
      while (!over) {
        await Future.any(<Future<void>>[
          ended.future,
          Future<void>.delayed(poll),
        ]);
        try {
          await _look();
        } on CloudBoxError catch (e) {
          log('mailbox: $e');
        }
      }
    }
    await _tell();
  }

  /// What an earlier run was at when it was ended.
  void _recover() {
    if (!records.existsSync()) return;
    for (final FileSystemEntity d in records.listSync()) {
      if (d is! Directory) continue;
      final String desk = d.uri.pathSegments.lastWhere((String s) => s != '');
      if (!kCloudDesk.hasMatch(desk)) continue;
      for (final File f in d.listSync().whereType<File>()) {
        if (_decodeOutcome(f.readAsStringSync())?.state != 'running') continue;
        final String name = f.uri.pathSegments.last;
        _write(desk, name.substring(0, name.length - 5), (
          state: 'failed',
          note: 'the owner\'s machine stopped in the middle of it',
        ));
      }
    }
  }

  Future<void> _look() async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    for (final String desk in cloudAskingDesks((await box.tips()).keys)) {
      final Map<String, String> files = _byId(
        await box.fetch(cloudAskBranch(desk)),
      );
      for (final MapEntry<String, String> e in files.entries) {
        if (!kCloudId.hasMatch(e.key)) continue;
        if (_record(desk, e.key).existsSync()) continue;
        final HandoffAsk? ask = HandoffAsk.decode(
          e.key,
          await box.read(e.value),
        );
        if (ask == null || now - ask.atMs >= kHandoffKept.inMilliseconds) {
          continue;
        }
        final String? bad = handoffRefusal(ask.op, ask.args);
        if (bad != null) {
          _write(desk, ask.id, (state: 'refused', note: bad));
          continue;
        }
        _write(desk, ask.id, (state: 'running', note: ''));
        if (ask.op == 'gate') {
          _gates.add((desk, ask));
        } else {
          await _do(desk, ask);
        }
      }
    }
    await _tell();
  }

  Future<void> _do(String desk, HandoffAsk ask) async {
    log('$desk: ${ask.op} ${ask.args.take(2).join(' ')}');
    HandoffOutcome came;
    try {
      came = await act(ask);
    } on Object catch (e) {
      came = (state: 'failed', note: '$e');
    }
    log(
      '$desk: ${ask.op} ${ask.args.take(2).join(' ')}: ${came.state} ${came.note}',
    );
    _write(desk, ask.id, came);
  }

  /// Puts what changed where the sessions read it.
  Future<void> _tell() async {
    for (final String desk in _changed.toList()) {
      _changed.remove(desk);
      try {
        await box.publish(cloudDidBranch(desk), <String, String>{
          for (final File f in _record(
            desk,
            '',
          ).parent.listSync().whereType<File>())
            f.uri.pathSegments.last: await box.store(f.readAsStringSync()),
        });
      } on CloudBoxError {
        _changed.add(desk);
        rethrow;
      }
    }
  }
}

/// Why the branch may not be deleted: only one whose pull request was merged
/// just as the branch is now. [pulls] is `gh pr list --head=<branch>
/// --state=all --json=state,headRefOid`, [tip] the branch's commit.
String? handoffKeepBranch(Object? pulls, {required String tip}) {
  if (pulls is! List) return 'its pull requests cannot be read';
  final List<Map<String, Object?>> all = pulls
      .whereType<Map<String, Object?>>()
      .toList();
  if (all.any((Map<String, Object?> p) => p['state'] == 'OPEN')) {
    return 'it has an open pull request';
  }
  return all.any(
        (Map<String, Object?> p) =>
            p['state'] == 'MERGED' && p['headRefOid'] == tip,
      )
      ? null
      : 'no pull request was merged at ${tip.substring(0, 12)}: '
            'its commits may be nowhere else';
}

Future<String> _gh(List<String> args) async {
  final ProcessResult r = await runGh(args);
  if (r.exitCode != 0) {
    throw StateError('gh ${args.take(2).join(' ')}: ${'${r.stderr}'.trim()}');
  }
  return '${r.stdout}';
}

/// `gates` of the cloud config [json]: the repositories whose gate a session
/// may have run here. A gate executes the pull request's code as the owner, and
/// the session that asks wrote that code, so it is off until the owner says so.
Set<String> handoffGates(Object? json) {
  final Object? gates = json is Map ? json['gates'] : null;
  return <String>{
    if (gates is List)
      for (final Object? g in gates)
        if (g is String) g.toLowerCase(),
  };
}

/// Why no gate of [repo] runs here; null: the owner listed it.
String? handoffGateOff(String repo, Set<String> gates) =>
    gates.contains(repo.toLowerCase())
    ? null
    : 'the owner has not allowed it: "gates" in cloud.local.json does not '
          'list $repo';

/// Who may have a gate of fushi-layout, in its `main`; [handoffGateAuthors]
/// reads it.
const String kHandoffGatePolicy = 'tools/gate_policy.mjs';

/// The logins of `ALLOWED_AUTHORS = Object.freeze([...])` in [source]; null
/// when there is no such line: then nobody is allowed.
List<String>? handoffGateAuthors(String source) {
  final RegExpMatch? m = RegExp(
    r'export const ALLOWED_AUTHORS = Object\.freeze\(\[([^\]]*)\]\)',
  ).firstMatch(source);
  if (m == null) return null;
  return <String>[
    for (final RegExpMatch a in RegExp("'([A-Za-z0-9-]+)'").allMatches(m[1]!))
      a[1]!,
  ];
}

/// A checkout at [at] of `origin/main` as it is now, a worktree of [root]:
/// what somebody is working on in [root] is neither run nor touched.
Future<String> handoffMainCheckout(String root, String at) async {
  Future<void> git(String cwd, List<String> args) async {
    final HandoffOutcome o = await _run('git', args, cwd);
    if (o.state != 'done') {
      throw StateError('git ${args.first} in $cwd: ${o.note}');
    }
  }

  await git(root, <String>['fetch', '--quiet', 'origin', 'main']);
  if (File('$at/.git').existsSync()) {
    await git(at, <String>[
      'checkout',
      '--quiet',
      '--force',
      '--detach',
      'origin/main',
    ]);
  } else {
    await git(root, <String>[
      'worktree',
      'add',
      '--quiet',
      '--force',
      '--detach',
      at,
      'origin/main',
    ]);
  }
  return at;
}

/// [HandoffDo] on the owner's machine; [own] is this checkout, [repos] where
/// the others are, [state] where it may keep something.
Future<HandoffOutcome> _act(
  HandoffAsk ask,
  String own,
  Map<String, String> repos,
  Set<String> gates,
  Directory state,
) async {
  if (ask.op == 'gate') {
    if (handoffGateOff(ask.args[0], gates) case final String off) {
      return (state: 'refused', note: off);
    }
  }
  String repo = kCloudUnitsRepo;
  String root = own;
  if (ask.op != 'feedback') {
    repo = ask.args[0];
    if (kHandoffRepos[repo] case final String key) {
      final String? at = repos[key];
      if (at == null || !Directory(at).existsSync()) {
        return (
          state: 'refused',
          note: 'cloud.local.json does not say where "$key" is ("repos")',
        );
      }
      root = at;
    }
  }
  switch (ask.op) {
    case 'gate':
      final String pr = ask.args[1];
      final bool fushi = repo == kCloudUnitsRepo;
      final String base = fushi ? 'develop' : 'main';
      final String names = fushi ? kMergeAllowlistWorkflow : kHandoffGatePolicy;
      final String? no = cloudUnitsRefusal(
        jsonDecode(await _gh(<String>['api', 'repos/$repo/pulls/$pr']))
            as Map<String, dynamic>,
        repo: repo,
        base: base,
        // Never as the pull request has it: it could name its own author.
        allowlist: (fushi ? parseMergeAllowlist : handoffGateAuthors)(
          await _gh(<String>[
            'api',
            '-H',
            'Accept: application/vnd.github.raw',
            'repos/$repo/contents/$names?ref=$base',
          ]),
        ),
      );
      if (no != null) return (state: 'refused', note: no);
      if (!fushi) {
        return _run(
          'node',
          <String>['tools/local_gate.mjs', '--pr=$pr'],
          await handoffMainCheckout(
            root,
            '${state.path}/${kHandoffRepos[repo]}',
          ),
        );
      }
      return _run(Platform.resolvedExecutable, <String>[
        'tool/local_gate.dart',
        '--pr=$pr',
      ], '$root/fushi');
    case 'delete-branch':
      final String branch = ask.args[1];
      final Object? ref = jsonDecode(
        await _gh(<String>['api', 'repos/$repo/git/ref/heads/$branch']),
      );
      final Object? object = ref is Map ? ref['object'] : null;
      final Object? tip = object is Map ? object['sha'] : null;
      if (tip is! String) return (state: 'failed', note: 'no such branch');
      final String? no = handoffKeepBranch(
        jsonDecode(
          await _gh(<String>[
            'pr',
            'list',
            '--repo=$repo',
            '--head=$branch',
            '--state=all',
            '--json=state,headRefOid',
          ]),
        ),
        tip: tip,
      );
      if (no != null) return (state: 'refused', note: no);
      // Only as it was judged: a push meanwhile keeps it.
      return _run('git', <String>[
        'push',
        '--no-verify',
        '--force-with-lease=refs/heads/$branch:$tip',
        'origin',
        ':refs/heads/$branch',
      ], root);
    case 'feedback':
      final Directory tmp = Directory.systemTemp.createTempSync('fushi-ask-');
      try {
        final File json = File('${tmp.path}/new.json')
          ..writeAsStringSync(
            jsonEncode(<Object?>[
              <String, String>{
                'category': ask.args[0],
                'title': ask.args[1],
                'body': ask.args[2],
              },
            ]),
          );
        return await _run('node', <String>[
          'scripts/feedback.mjs',
          'new',
          '--as',
          _feedbackAs,
          '--json',
          json.path,
        ], '$root/services/leaderboard');
      } finally {
        tmp.deleteSync(recursive: true);
      }
  }
  return (state: 'refused', note: 'no such operation');
}

Future<HandoffOutcome> _run(
  String executable,
  List<String> args,
  String cwd,
) async {
  final ProcessResult r = await Process.run(
    executable,
    args,
    workingDirectory: cwd,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  final List<String> lines = <String>[
    for (final String l in const LineSplitter().convert(
      '${r.stdout}\n${r.stderr}',
    ))
      if (l.trim().isNotEmpty) l.trimRight(),
  ];
  return (
    state: r.exitCode == 0 ? 'done' : 'failed',
    note: <String>[
      if (r.exitCode != 0) 'exit ${r.exitCode}',
      ...lines.skip(max(0, lines.length - 15)),
    ].join('\n'),
  );
}

Never _usage(String why) {
  stderr.writeln(
    '$why\n'
    'usage: fushi-handoff [--repo=owner/name] gate <PR> | '
    'delete-branch <claude/...> | '
    'feedback <bug|suggestion|other> <title> <file> | status | serve',
  );
  exit(64);
}

/// The one of [kHandoffRepos] that the remote [url] is.
String? handoffRepoOf(String url) {
  final String at = url
      .trim()
      .toLowerCase()
      .replaceFirst(RegExp(r'/+$'), '')
      .replaceFirst(RegExp(r'\.git$'), '');
  for (final String repo in kHandoffRepos.keys) {
    if (RegExp('[/:]${RegExp.escape(repo.toLowerCase())}\$').hasMatch(at)) {
      return repo;
    }
  }
  return null;
}

/// `repos` of the cloud config at [path].
Map<String, String> _repos(String path) {
  final Object? m = jsonDecode(File(path).readAsStringSync());
  final Object? repos = m is Map ? m['repos'] : null;
  return <String, String>{
    if (repos is Map)
      for (final MapEntry<Object?, Object?> e in repos.entries)
        if (e.value is String) '${e.key}': e.value! as String,
  };
}

Future<void> main(List<String> argv) async {
  final List<String> args = argv.toList();
  String? repo;
  if (args.isNotEmpty && args.first.startsWith('--repo=')) {
    repo = args.removeAt(0).substring(7);
  }
  if (args.isEmpty) _usage('what?');
  final String app = File.fromUri(Platform.script).parent.parent.path;
  final String? workers = heavyOffloadConfig(Platform.environment, app);
  final SchedCloudConfig? config = workers == null
      ? null
      : SchedCloudConfig.usableBeside(workers, bad: stderr.writeln);
  if (config == null) {
    stderr.writeln('no cloud.local.json beside the workers config: no mailbox');
    exit(78);
  }
  final Directory dir = Directory('${heavyStateDir().path}/handoff')
    ..createSync(recursive: true);
  final bool serving = args.first == 'serve';
  final String? remote = serving ? config.sessionBox : config.box;
  if (remote == null) {
    stderr.writeln(
      'cloud.local.json has no "sessionBox": the mailbox of the sessions that '
      'write code, another one than "box" (docs/agent/cloud-units.md)',
    );
    exit(78);
  }
  final CloudBox box = CloudBox(
    repo: '${dir.path}/${serving ? 'sessions' : 'box'}.git',
    remote: remote,
    scratch: dir,
  );
  int code = 0;
  try {
    if (serving) {
      if (config.desk != null) _usage('serve is for the owner\'s machine');
      // One at a time, however it was started; the system lets go of it when
      // the process ends.
      final RandomAccessFile lock = File(
        '${dir.path}/serve.lock',
      ).openSync(mode: FileMode.write);
      try {
        lock.lockSync();
      } on FileSystemException {
        stdout.writeln('another one is at it');
        return;
      }
      await HandoffServer(
        box: box,
        records: Directory('${dir.path}/asks'),
        act: (HandoffAsk a) => _act(
          a,
          Directory(app).parent.path,
          _repos(config.configPath(workers!)),
          handoffGates(
            jsonDecode(File(config.configPath(workers)).readAsStringSync()),
          ),
          dir,
        ),
        log: (String l) => stdout.writeln('${DateTime.now()} $l'),
      ).serve();
      final int gone = await box.sweepDesks(DateTime.now());
      if (gone > 0) stdout.writeln('$gone branches of past sessions deleted');
      lock.closeSync();
      return;
    }
    final String? desk = config.desk;
    if (desk == null) _usage('only a cloud session hands over work');
    final HandoffClient client = HandoffClient(box: box, desk: desk);
    if (args.first == 'status') {
      final List<(HandoffAsk, HandoffOutcome?)> all = await client.status();
      if (all.isEmpty) stdout.writeln('nothing was asked for');
      for (final (HandoffAsk a, HandoffOutcome? o) in all) {
        stdout.writeln(
          '${a.id} ${a.op} ${a.args.take(2).join(' ')}: '
          '${o == null ? 'waiting for the owner\'s machine' : '${o.state} ${o.note}'}',
        );
      }
      return;
    }
    final List<String> rest = args.skip(1).toList();
    if (args.first == 'gate' || args.first == 'delete-branch') {
      repo ??= handoffRepoOf(
        '${Process.runSync('git', <String>['remote', 'get-url', 'origin']).stdout}',
      );
      if (repo == null) _usage('not in a repository of those: say --repo=');
      rest.insert(0, repo);
    }
    if (args.first == 'feedback' && rest.length == 3) {
      rest[2] = File(rest[2]).readAsStringSync();
    }
    final String id = await client.ask(args.first, rest);
    stdout.writeln(
      '$id: left for the owner\'s machine, which looks every two minutes '
      'while it is on. How it stands: fushi-handoff status',
    );
  } on FormatException catch (e) {
    _usage(e.message);
  } on Object catch (e) {
    stderr.writeln('$e');
    code = 1;
  } finally {
    await box.close();
  }
  exit(code);
}
