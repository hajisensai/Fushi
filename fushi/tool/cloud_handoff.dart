// What a cloud session that writes code may not do itself (write a commit
// status, delete a branch, reach the feedback database), done for it by the
// owner's machine (docs/agent/cloud-units.md). It goes through the scheduler's
// mailbox (sched/sched_cloud_box.dart), one branch each way per session.
//
// In the session:
//
//   fushi-handoff gate <PR>            the local merge gate
//   fushi-handoff itest <PR> <file...> desktop integration tests of it, on the
//                                      owner's Windows and Mac (cloud_itest.dart)
//   fushi-handoff delete-branch <name> a claude/ branch that was merged
//   fushi-handoff release <beta|formal> [<PR or commit>...]
//                                      builds and publishes that release of
//                                      develop; of its earliest good commit
//                                      with all that is named; a beta pauses
//                                      debug builds (cloud_release.dart)
//   fushi-handoff release resume-debug ends that pause
//   fushi-handoff feedback <bug|suggestion|other> <title> <file>
//   fushi-handoff status               what came of them
//   fushi-handoff result <id>          all that one of them printed
//   fushi-handoff feedback-queue, feedback-show, decision-list, ...
//                                      one step of going through the feedback
//                                      or the decision board ([kHandoffDesk]);
//                                      waits for it and prints what it said
//
// (tool/cloud_session/setup.sh puts it on the PATH: this file, with the
// environment's own Dart.) The first four are about the repository they are
// typed in, one of [kHandoffRepos], or --repo=owner/name (itest, release: this one).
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

import 'cloud_itest.dart';
import 'cloud_release.dart';
import 'cloud_units.dart' show cloudUnitsRefusal, kCloudUnitsRepo;
import 'sched/sched_cloud_box.dart';
import 'sched/sched_client.dart';
import 'sched/sched_model.dart';
import 'sched/sched_proc.dart' show collectDistProcess;
import 'sched/sched_session_queue.dart';
import 'sched/sched_remote_cloud.dart' show SchedCloudConfig, schedCloudId;
import 'test_flow/gh.dart' show runGh;
import 'test_flow/heavy_job.dart' show heavyStateDir;
import 'test_flow/heavy_offload.dart' show heavyOffloadConfig;
import 'test_flow/merge_permission.dart'
    show kMergeAllowlistWorkflow, parseMergeAllowlist;
import 'test_flow/step_processes.dart' show StepProcesses, inStepProcesses;

/// The repositories a gate or a branch may be of -> the key of the owner's
/// checkout in cloud.local.json's `repos`; null: the one this file is in.
const Map<String, String?> kHandoffRepos = <String, String?>{
  kCloudUnitsRepo: null,
  'hajisensai/fushi-layout': 'fushi-layout',
};

/// An ask nobody got to for this long is dropped: the pull request has moved
/// on by then.
const Duration kHandoffKept = Duration(days: 2);

/// How long a session waits for the answer to a step of [kHandoffDesk].
const Duration kHandoffAnswerWait = Duration(minutes: 6);

/// The most one command of an ask may take, but for a gate's own and an
/// itest's (those may be hours in the queue): less than whoever asked waits
/// for it, and the asks behind it are not held up by one that never comes
/// back.
const Duration kHandoffCommandMost = Duration(minutes: 5);

/// The developer account feedback is filed under (CLAUDE.md).
const String _feedbackAs = 'wBtFO05mSuEKt1Iq';

/// What one argument of a [kHandoffDesk] operation may be. `text` is given as
/// a file in the session.
enum HandoffArg {
  feedbackId(r'^[A-Za-z0-9_-]{8,16}$'),
  decisionId(r'^[A-Za-z0-9_-]{1,40}$'),
  state(r'^(open|in_progress|resolved|wont_fix|duplicate|closed)$'),
  sha(r'^[0-9a-f]{40}$'),
  scope(r'^(app|no-app)$'),
  text(null);

  const HandoffArg(this.pattern);
  final String? pattern;

  bool takes(String v) => pattern == null
      ? v.trim().isNotEmpty && v.length <= 20000
      : RegExp(pattern!).hasMatch(v) && !v.startsWith('-');
}

/// Going through the feedback and the decision board, one step each: what it
/// takes, and the command of services/leaderboard/scripts it is, where `@n`
/// is argument n and `@n:file` a file with it. Deciding (`verdict`) is not
/// among them: that is the owner's.
const Map<String, ({List<HandoffArg> args, List<String> run})> kHandoffDesk =
    <String, ({List<HandoffArg> args, List<String> run})>{
      'feedback-queue': (
        args: <HandoffArg>[],
        run: <String>['feedback.mjs', 'queue'],
      ),
      'feedback-show': (
        args: <HandoffArg>[HandoffArg.feedbackId],
        run: <String>['feedback.mjs', 'show', '@0', '--log'],
      ),
      'feedback-summarize': (
        args: <HandoffArg>[HandoffArg.feedbackId, HandoffArg.text],
        run: <String>['feedback.mjs', 'summarize', '@0', '--file', '@1:file'],
      ),
      'feedback-reply': (
        args: <HandoffArg>[HandoffArg.feedbackId, HandoffArg.text],
        run: <String>[
          'feedback.mjs',
          'reply',
          '@0',
          '--as',
          _feedbackAs,
          '--file',
          '@1:file',
        ],
      ),
      'feedback-status': (
        args: <HandoffArg>[
          HandoffArg.feedbackId,
          HandoffArg.state,
          HandoffArg.text,
        ],
        run: <String>[
          'feedback.mjs',
          'status',
          '@0',
          '@1',
          '--as',
          _feedbackAs,
          '--file',
          '@2:file',
        ],
      ),
      'feedback-fixed': (
        args: <HandoffArg>[
          HandoffArg.feedbackId,
          HandoffArg.sha,
          HandoffArg.scope,
        ],
        run: <String>['feedback.mjs', 'fixed', '@0', '--sha', '@1', '--@2'],
      ),
      'decision-list': (
        args: <HandoffArg>[],
        run: <String>['decisions.mjs', 'list'],
      ),
      'decision-show': (
        args: <HandoffArg>[HandoffArg.decisionId],
        run: <String>['decisions.mjs', 'show', '@0'],
      ),
      'decision-add': (
        args: <HandoffArg>[HandoffArg.text],
        run: <String>['decisions.mjs', 'add', '--json', '@0:file'],
      ),
      'decision-note': (
        args: <HandoffArg>[HandoffArg.decisionId, HandoffArg.text],
        run: <String>['decisions.mjs', 'note', '@0', '--file', '@1:file'],
      ),
      'decision-close': (
        args: <HandoffArg>[HandoffArg.decisionId, HandoffArg.text],
        run: <String>['decisions.mjs', 'close', '@0', '--file', '@1:file'],
      ),
      // What the scheduler of the session found wrong with itself
      // (sched/sched_health.dart); only known fields of it are read.
      'sched-health': (
        args: <HandoffArg>[HandoffArg.text],
        run: <String>['sched_health.mjs', 'apply', '@0:file', '--session'],
      ),
    };

/// The arguments of node for [op] of [kHandoffDesk]; [file] puts a text in a
/// file and gives its path.
List<String> handoffDeskCommand(
  String op,
  List<String> args,
  String Function(String text) file,
) => <String>[
  for (final (int i, String part) in kHandoffDesk[op]!.run.indexed)
    if (i == 0)
      'scripts/$part'
    else if (part == '--@2')
    // That it needs no new app is a flag; that it does is the default.
    ...<String>[
      if (args[2] == 'no-app') '--no-app',
    ] else if (RegExp(r'^@(\d)(:file)?$').firstMatch(part) case final Match m)
      m[2] == null ? args[int.parse(m[1]!)] : file(args[int.parse(m[1]!)])
    else
      part,
];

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

final RegExp _pullNumber = RegExp(r'^[1-9]\d{0,8}$');

/// Why [op] with [args] is not a thing that can be asked for; null: it is.
/// Both ends ask this, the owner's machine before anything else.
String? handoffRefusal(String op, List<String> args) {
  if (kHandoffDesk[op]
      case final ({List<HandoffArg> args, List<String> run}) step) {
    final bool fits =
        args.length == step.args.length &&
        <bool>[
          for (final (int i, HandoffArg a) in step.args.indexed)
            a.takes(args[i]),
        ].every((bool ok) => ok);
    return fits
        ? null
        : '$op takes: ${step.args.map((HandoffArg a) => a.name).join(', ')}';
  }
  if (op == 'itest') {
    return args.length < 3 ||
            args[0] != kCloudUnitsRepo ||
            !_pullNumber.hasMatch(args[1])
        ? 'itest takes a pull request number of $kCloudUnitsRepo and test files'
        : cloudItestFilesRefusal(args.sublist(2));
  }
  if (op == 'release') {
    return args.length >= 2 &&
            args.length <= 2 + 30 &&
            args[0] == kCloudUnitsRepo &&
            (args[1] == kCloudReleaseResumeDebug
                ? args.length == 2
                : kCloudReleaseChannels.contains(args[1]) &&
                      args.skip(2).every(kCloudReleaseNeed.hasMatch))
        ? null
        : 'release takes one of ${kCloudReleaseChannels.join(', ')}, of '
              '$kCloudUnitsRepo, and the pull requests or commits it must '
              'have; or only $kCloudReleaseResumeDebug';
  }
  if (op == 'gate' || op == 'delete-branch') {
    if (args.length != 2 || !kHandoffRepos.containsKey(args[0])) {
      return '$op takes one of ${kHandoffRepos.keys.join(', ')} and what of it';
    }
  }
  switch (op) {
    case 'gate':
      return _pullNumber.hasMatch(args[1])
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

/// [o] of an [op] where only a little of it belongs: nothing of what people
/// wrote, and of a run of tests its verdict without the log.
String handoffLine(String op, HandoffOutcome o) => kHandoffDesk.containsKey(op)
    ? o.state
    : '${o.state} ${op == 'itest' || op == 'release' ? o.note.split('\n').first : o.note}';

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
      } on CloudBoxError catch (e) {
        if (attempt == 4) {
          throw CloudBoxError(
            '${e.message}; it may have got there all the same: look at '
            'fushi-handoff status before asking again',
          );
        }
      }
    }
  }

  /// What came of [id], waited for; null: nothing [within] that. A look that
  /// fails says nothing of it: it is still asked for.
  Future<HandoffOutcome?> answer(
    String id, {
    Duration within = kHandoffAnswerWait,
    Duration every = const Duration(seconds: 5),
  }) async {
    final Stopwatch waited = Stopwatch()..start();
    while (waited.elapsed < within) {
      await Future<void>.delayed(every);
      try {
        final HandoffOutcome? o = await outcome(id);
        if (o != null && o.state != 'running') return o;
      } on CloudBoxError {
        // The next look.
      }
    }
    return null;
  }

  /// What came of the ask [id]; null: not got to yet.
  Future<HandoffOutcome?> outcome(String id) async {
    final String? blob = (await _files(cloudDidBranch(desk)))[id];
    return blob == null ? null : _decodeOutcome(await box.read(blob));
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
///
/// Nothing here waits for anything but the look at the mailbox itself
/// ([_look]): that is what the jobs of the sessions live by ([queue]: its
/// beat, their cancelling, new ones). What is asked for is read beside it
/// ([_errands]) and done beside it ([_begin]), and may fail or hang there.
class HandoffServer {
  HandoffServer({
    required this.box,
    required this.records,
    required this.act,
    required this.log,
    this.poll = const Duration(seconds: 30),
    this.linger = Duration.zero,
    this.queue,
  });

  final CloudBox box;
  final Directory records;
  final HandoffDo act;
  final void Function(String line) log;

  /// How often the mailbox is looked at while something is at work.
  final Duration poll;

  /// How long to go on looking after something of [kHandoffDesk] was done:
  /// whoever goes through the feedback asks for the next step soon.
  final Duration linger;
  final SessionQueue? queue;
  final Stopwatch _sinceDesk = Stopwatch();

  /// The last of each: the gates one after another, the integration tests, the
  /// releases, and everything else.
  final Map<String, Future<void>> _lanes = <String, Future<void>>{};

  /// How many of them are not over.
  int _open = 0;

  Future<void>? _errand;

  /// What is asked for is to be read, also when nothing is at work: somebody
  /// may have asked since it last was.
  bool _again = true;
  Completer<void> _moved = Completer<void>();

  /// Desks that have not been told all of theirs; [_untold] on disk.
  final Set<String> _changed = <String>{};

  File _untold(String desk) => File('${records.path}/$desk.untold');

  File _record(String desk, String id) =>
      File('${records.path}/$desk/$id.json');

  void _write(String desk, String id, HandoffOutcome o) {
    final File f = _record(desk, id)..parent.createSync(recursive: true);
    _untold(desk).writeAsStringSync('');
    f.writeAsStringSync(_encodeOutcome(o), flush: true);
    _changed.add(desk);
  }

  void _wake() {
    if (!_moved.isCompleted) _moved.complete();
  }

  bool get _busy =>
      _open > 0 ||
      queue?.busy == true ||
      (_sinceDesk.isRunning && _sinceDesk.elapsed < linger);

  bool get _more => _busy || _errand != null || _again;

  /// Everything asked for by now, and what is asked for while it is done.
  /// What may take hours one after another, by its kind, the rest beside it.
  Future<void> serve() async {
    _recover();
    await _look();
    while (_more) {
      await Future.any(<Future<void>>[
        _moved.future,
        Future<void>.delayed(poll),
      ]);
      if (_moved.isCompleted) _moved = Completer<void>();
      if (_more) await _look();
    }
    await _tell();
  }

  /// What an earlier run was at when it was ended.
  void _recover() {
    if (!records.existsSync()) return;
    for (final FileSystemEntity d in records.listSync()) {
      if (d is File) {
        final String name = d.uri.pathSegments.last;
        if (name.endsWith('.untold')) {
          _changed.add(name.substring(0, name.length - 7));
        }
      }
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

  /// One look at the mailbox. One that fails is one that saw nothing: what is
  /// at work goes on, and the next one looks again.
  Future<void> _look() async {
    await queue?.beat();
    final Map<String, String> refs;
    try {
      refs = await box.tips();
      queue?.poll(refs);
    } on Exception catch (e) {
      log('mailbox: $e');
      queue?.poll(null);
      // With nothing at work, the next run is the next look.
      _again = false;
      return;
    }
    if (_errand != null || !(_again || _busy)) return;
    _again = false;
    _errand = _errands(refs).whenComplete(() {
      _errand = null;
      if (!_busy) _wake();
    });
  }

  /// Reads what is asked for in [refs] and has it done, and tells what came of
  /// what was. A desk that cannot be read does not hold up the others.
  Future<void> _errands(Map<String, String> refs) async {
    for (final String desk in cloudAskingDesks(refs.keys)) {
      final List<HandoffAsk> taken = <HandoffAsk>[];
      try {
        await _read(desk, taken);
      } on Object catch (e) {
        log('$desk: $e');
      }
      // That they are at work, before they are.
      if (taken.isNotEmpty) await _tell();
      for (final HandoffAsk ask in taken) {
        _begin(desk, ask);
      }
    }
    await _tell();
  }

  /// Takes up what [desk] asks for and is not on record: into [taken].
  Future<void> _read(String desk, List<HandoffAsk> taken) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final Map<String, String> files = _byId(
      await box.fetch(cloudAskBranch(desk)),
    );
    for (final MapEntry<String, String> e in files.entries) {
      if (!kCloudId.hasMatch(e.key)) continue;
      if (_record(desk, e.key).existsSync()) continue;
      final HandoffAsk? ask = HandoffAsk.decode(e.key, await box.read(e.value));
      if (ask == null || now - ask.atMs >= kHandoffKept.inMilliseconds) {
        continue;
      }
      final String? bad = handoffRefusal(ask.op, ask.args);
      if (bad != null) {
        _write(desk, ask.id, (state: 'refused', note: bad));
        continue;
      }
      _write(desk, ask.id, (state: 'running', note: ''));
      taken.add(ask);
    }
  }

  void _begin(String desk, HandoffAsk ask) {
    // What runs tests first. A release does when nobody has said yet that its
    // commit is green (cloud_release.dart `check`): half an hour, and whoever
    // goes through the feedback waits six minutes ([kHandoffAnswerWait]).
    final String lane = kHandoffOwnerAllows.containsKey(ask.op) ? ask.op : '';
    _open++;
    _lanes[lane] = (_lanes[lane] ?? Future<void>.value())
        .then((_) => _do(desk, ask))
        .catchError((Object e) => log('$desk: ${ask.op}: $e'))
        .whenComplete(() {
          _open--;
          _again = true;
          _wake();
        });
  }

  Future<void> _do(String desk, HandoffAsk ask) async {
    // What people wrote stays out of the log.
    final bool step = kHandoffDesk.containsKey(ask.op);
    final String what =
        '${ask.op} ${ask.args.take(step ? 1 : 2).join(' ').split('\n').first}';
    log('$desk: $what');
    HandoffOutcome came;
    try {
      came = await act(ask);
    } on Object catch (e) {
      came = (state: 'failed', note: '$e');
    }
    log('$desk: $what: ${handoffLine(ask.op, came)}');
    _write(desk, ask.id, came);
    if (step) {
      _sinceDesk
        ..reset()
        ..start();
    }
  }

  /// Puts what changed where the sessions read it. What does not get there
  /// stays on record for the next time, also of another run.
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
        if (!_changed.contains(desk) && _untold(desk).existsSync()) {
          _untold(desk).deleteSync();
        }
      } on Object catch (e) {
        _changed.add(desk);
        log('$desk: $e');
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

/// [CloudReleaseGit] in the checkout [root].
class _ReleaseGit implements CloudReleaseGit {
  _ReleaseGit(this.root);
  final String root;

  Future<ProcessResult> _git(List<String> args) =>
      handoffProcess('git', args, cwd: root, within: kHandoffCommandMost);

  List<String> _lines(ProcessResult r) {
    if (r.exitCode != 0) throw StateError('git: ${r.stderr}');
    return const LineSplitter().convert('${r.stdout}'.trim());
  }

  @override
  Future<List<String>> develop(int most) async {
    _lines(
      await _git(<String>[
        'fetch',
        '-q',
        '--no-tags',
        'origin',
        '+refs/heads/develop:refs/remotes/origin/develop',
      ]),
    );
    return _lines(
      await _git(<String>[
        'rev-list',
        '--first-parent',
        '--max-count=$most',
        'refs/remotes/origin/develop',
      ]),
    );
  }

  @override
  Future<String?> full(String commit) async {
    final ProcessResult r = await _git(<String>[
      'rev-parse',
      '--verify',
      '-q',
      '$commit^{commit}',
    ]);
    return r.exitCode == 0 ? '${r.stdout}'.trim() : null;
  }

  @override
  Future<bool> within(String a, String b) async =>
      (await _git(<String>['merge-base', '--is-ancestor', a, b])).exitCode == 0;

  @override
  Future<List<String>> merges(String from, String to) async => _lines(
    await _git(<String>[
      'log',
      '--first-parent',
      '--format=%H %s',
      '$from..$to',
    ]),
  );
}

/// Starts [channel] of [repo] from the checkout [root] whose `origin` it is, or
/// says why not ([cloudRelease]). The one way both a session's ask and
/// release_start.dart take.
Future<HandoffOutcome> releaseNow({
  required String repo,
  required String root,
  required String channel,
  List<String> needs = const <String>[],
}) {
  return cloudRelease(
    repo: repo,
    channel: channel,
    needs: needs,
    gh: _gh,
    git: _ReleaseGit(root),
    stateOf: (String sha) async {
      final ProcessResult r = await handoffProcess(
        Platform.isWindows ? 'python' : 'python3',
        <String>['tool/release_promote.py', 'ready', sha, '--channel=$channel'],
        cwd: root,
        env: <String, String>{'GITHUB_REPOSITORY': repo},
        within: kHandoffCommandMost,
      );
      if (r.exitCode != 0) {
        throw StateError('release_promote.py ready $sha: ${r.stderr}');
      }
      final Map<Object?, Object?> said =
          jsonDecode('${r.stdout}') as Map<Object?, Object?>;
      return (
        gate: said['gate']! as String,
        packages: said['packages']! as String,
      );
    },
    check: (String sha) async {
      // Its own output is the reason: every red is in it, however many.
      final HandoffOutcome o = await _run(
        Platform.resolvedExecutable,
        <String>[
          'tool/local_gate.dart',
          '--release-static=$sha',
          '--repo=$repo',
        ],
        '$root/fushi',
        whole: true,
        within: null,
      );
      return o.state == 'done' ? null : o.note;
    },
    clear: () async {
      final HandoffOutcome o = await _run('node', <String>[
        'tool/ci_queue.mjs',
        'sweep',
      ], root);
      if (o.state != 'done') throw StateError(o.note);
      return o.note;
    },
  );
}

Future<String> _gh(List<String> args) async {
  final ProcessResult r = await runGh(
    args,
    by: (String gh, List<String> a) =>
        handoffProcess(gh, a, within: kHandoffCommandMost),
  );
  if (r.exitCode != 0) {
    throw StateError('gh ${args.take(2).join(' ')}: ${'${r.stderr}'.trim()}');
  }
  return '${r.stdout}';
}

/// The operations the owner has to allow -> the key of the cloud config that
/// lists the repositories whose sessions may ask for it. `gate` and `itest`
/// execute the pull request's code as the owner, and the session that asks
/// wrote that code; `release` publishes to every user. Each is off until the owner
/// says so, and none comes with another: a gate runs unit tests, an itest
/// starts the app on the desktop.
const Map<String, String> kHandoffOwnerAllows = <String, String>{
  'gate': 'gates',
  'itest': 'itests',
  'release': 'releases',
};

/// Why no [op] of [repo] runs here by the cloud config [config]; null: it is
/// none of [kHandoffOwnerAllows], or the owner listed the repository.
String? handoffOff(String op, String repo, Object? config) {
  final String? key = kHandoffOwnerAllows[op];
  if (key == null) return null;
  final Object? listed = config is Map ? config[key] : null;
  return listed is List &&
          listed.any(
            (Object? r) => r is String && r.toLowerCase() == repo.toLowerCase(),
          )
      ? null
      : 'the owner has not allowed it: "$key" in cloud.local.json does not '
            'list $repo';
}

/// Whether the code of pull request [pr] of [repo] may run here, by GitHub's
/// answers ([gh]): why not in `no`, else the commit that is true of in `head`.
/// Only that one: what is pushed later was not judged.
Future<({String? no, String head})> handoffJudge(
  String repo,
  String pr,
  Future<String> Function(List<String> args) gh,
) async {
  final bool fushi = repo == kCloudUnitsRepo;
  final String base = fushi ? 'develop' : 'main';
  final String names = fushi ? kMergeAllowlistWorkflow : kHandoffGatePolicy;
  final Map<String, dynamic> pull =
      jsonDecode(await gh(<String>['api', 'repos/$repo/pulls/$pr']))
          as Map<String, dynamic>;
  final String? no = cloudUnitsRefusal(
    pull,
    repo: repo,
    base: base,
    // Never as the pull request has it: it could name its own author.
    allowlist: (fushi ? parseMergeAllowlist : handoffGateAuthors)(
      await gh(<String>[
        'api',
        '-H',
        'Accept: application/vnd.github.raw',
        'repos/$repo/contents/$names?ref=$base',
      ]),
    ),
  );
  final Object? head = pull['head'];
  final Object? sha = head is Map ? head['sha'] : null;
  return sha is String && kHandoffCommit.hasMatch(sha)
      ? (no: no, head: sha)
      : (no: no ?? 'its head commit cannot be read', head: '');
}

final RegExp kHandoffCommit = RegExp(r'^[0-9a-f]{40}$');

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
/// the others are, [config] the cloud config beside [workers], [state] where
/// it may keep something.
Future<HandoffOutcome> _act(
  HandoffAsk ask,
  String own,
  Map<String, String> repos,
  Object? config,
  String workers,
  Directory state,
) async {
  if (handoffOff(ask.op, ask.args.firstOrNull ?? '', config)
      case final String off) {
    return (state: 'refused', note: off);
  }
  if (kHandoffDesk.containsKey(ask.op)) return _deskStep(ask, own);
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
      final ({String? no, String head}) judged = await handoffJudge(
        repo,
        pr,
        _gh,
      );
      if (judged.no case final String no) return (state: 'refused', note: no);
      if (repo != kCloudUnitsRepo) {
        return _run(
          'node',
          <String>['tools/local_gate.mjs', '--pr=$pr'],
          await handoffMainCheckout(
            root,
            '${state.path}/${kHandoffRepos[repo]}',
          ),
          within: null,
        );
      }
      return _run(
        Platform.resolvedExecutable,
        <String>['tool/local_gate.dart', '--pr=$pr'],
        '$root/fushi',
        within: null,
      );
    case 'itest':
      final ({String? no, String head}) judged = await handoffJudge(
        repo,
        ask.args[1],
        _gh,
      );
      if (judged.no case final String no) return (state: 'refused', note: no);
      final Object? develop = jsonDecode(
        await _gh(<String>['api', 'repos/$repo/commits/develop']),
      );
      final Object? tip = develop is Map ? develop['sha'] : null;
      if (tip is! String || !kHandoffCommit.hasMatch(tip)) {
        return (state: 'failed', note: 'develop cannot be read');
      }
      return cloudItest(
        id: ask.id,
        pr: ask.args[1],
        sha: judged.head,
        develop: tip,
        files: ask.args.sublist(2),
        root: root,
        state: state,
        workers: File(workers).absolute.path,
        run: handoffProcess,
        step: kHandoffCommandMost,
      );
    case 'release':
      return releaseNow(
        repo: repo,
        root: root,
        channel: ask.args[1],
        needs: ask.args.sublist(2),
      );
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

/// A step of [kHandoffDesk], with all it prints.
Future<HandoffOutcome> _deskStep(HandoffAsk ask, String own) async {
  if (ask.op == 'feedback-queue') {
    // What is merged is judged by it.
    // No gc of the owner's repository in here: it would be cut off half way.
    final HandoffOutcome got = await _run('git', <String>[
      '-c',
      'gc.auto=0',
      '-c',
      'maintenance.auto=false',
      'fetch',
      '--quiet',
      'origin',
      'develop',
    ], own);
    if (got.state != 'done') return got;
  }
  final Directory tmp = Directory.systemTemp.createTempSync('fushi-ask-');
  try {
    int n = 0;
    return await _run(
      'node',
      handoffDeskCommand(
        ask.op,
        ask.args,
        (String text) =>
            (File('${tmp.path}/${n++}.txt')..writeAsStringSync(text)).path,
      ),
      '$own/services/leaderboard',
      whole: true,
    );
  } finally {
    tmp.deleteSync(recursive: true);
  }
}

/// Runs one command to its end, [within] a time when there is one. One that is
/// not back by then is ended, and what it did is not known.
Future<ProcessResult> handoffProcess(
  String executable,
  List<String> args, {
  String? cwd,
  Map<String, String>? env,
  Duration? within,
}) => within == null
    ? Process.run(
        executable,
        args,
        workingDirectory: cwd,
        environment: env,
        // What a build prints is not all UTF-8 (Windows), and no reason to
        // lose the rest.
        stdoutEncoding: const Utf8Codec(allowMalformed: true),
        stderrEncoding: const Utf8Codec(allowMalformed: true),
      )
    : inStepProcesses((StepProcesses steps) async {
        final Process p = await steps.start(
          executable,
          args,
          workingDirectory: cwd,
          environment: env,
        );
        unawaited(p.stdin.close().catchError((Object _) {}));
        final ({ProcessResult result, bool stalled, bool overran}) done =
            await collectDistProcess(
              p,
              ceiling: within,
              kill: () => steps.end(p),
              afterExit: () => steps.end(p),
            );
        if (done.overran) {
          throw TimeoutException(
            '$executable ${args.first} was ended; it may have done it all '
            'the same: look before asking again',
            within,
          );
        }
        return done.result;
      });

Future<HandoffOutcome> _run(
  String executable,
  List<String> args,
  String cwd, {
  bool whole = false,
  Duration? within = kHandoffCommandMost,
}) async {
  final ProcessResult r = await handoffProcess(
    executable,
    args,
    cwd: cwd,
    within: within,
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
      ...whole ? lines : lines.skip(max(0, lines.length - 15)),
    ].join('\n'),
  );
}

Never _usage(String why) {
  stderr.writeln(
    '$why\n'
    'usage: fushi-handoff [--repo=owner/name] gate <PR> | '
    'itest <PR> <integration_test/..._test.dart...> | '
    'delete-branch <claude/...> | '
    'release <beta|formal> [<PR or commit it must have>...] | '
    'release resume-debug | '
    'feedback <bug|suggestion|other> <title> <file> | status | result <id> | '
    'serve\n'
    'or one of these, a text given as a file:\n'
    '${<String>[for (final MapEntry<String, ({List<HandoffArg> args, List<String> run})> e in kHandoffDesk.entries) '  ${e.key} ${e.value.args.map((HandoffArg a) => '<${a == HandoffArg.text ? 'file' : a.name}>').join(' ')}'].join('\n')}',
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
  final relay = sessionMailbox(workers);
  if (config == null && (relay == null || args.first == 'serve')) {
    stderr.writeln('no cloud.local.json beside the workers config: no mailbox');
    exit(78);
  }
  final Directory dir = Directory('${heavyStateDir().path}/handoff')
    ..createSync(recursive: true);
  final bool serving = args.first == 'serve';
  final String? remote = serving
      ? config!.sessionBox
      : relay?.box ?? config?.box;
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
      if (config!.desk != null) _usage('serve is for the owner\'s machine');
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
        queue: SessionQueue(
          box,
          () => SchedClient.connect(
            purpose: schedPurpose(
              'cloud writing session',
              Platform.environment,
            ),
          ),
          (String l) => stdout.writeln('${DateTime.now()} $l'),
          records: Directory('${dir.path}/jobs'),
        ),
        records: Directory('${dir.path}/asks'),
        act: (HandoffAsk a) => _act(
          a,
          Directory(app).parent.path,
          _repos(config.configPath(workers!)),
          jsonDecode(File(config.configPath(workers)).readAsStringSync()),
          workers,
          dir,
        ),
        log: (String l) => stdout.writeln('${DateTime.now()} $l'),
        poll: const Duration(seconds: 10),
        linger: const Duration(minutes: 10),
      ).serve();
      final int gone = await box.sweepDesks(DateTime.now());
      if (gone > 0) stdout.writeln('$gone branches of past sessions deleted');
      lock.closeSync();
      return;
    }
    final String? desk = relay?.desk ?? config?.desk;
    if (desk == null) _usage('only a cloud session hands over work');
    final HandoffClient client = HandoffClient(box: box, desk: desk);
    if (args.first == 'status') {
      final List<(HandoffAsk, HandoffOutcome?)> all = await client.status();
      if (all.isEmpty) stdout.writeln('nothing was asked for');
      for (final (HandoffAsk a, HandoffOutcome? o) in all) {
        final bool step = kHandoffDesk.containsKey(a.op);
        stdout.writeln(
          '${a.id} ${a.op} ${a.args.take(step ? 1 : 2).join(' ').split('\n').first}: '
          '${o == null ? 'waiting for the owner\'s machine' : handoffLine(a.op, o)}',
        );
      }
      return;
    }
    if (args.first == 'result') {
      if (args.length != 2) _usage('result of what?');
      final HandoffOutcome? o = await client.outcome(args[1]);
      stdout.writeln(o == null ? 'nothing yet' : '${o.state}\n${o.note}');
      return;
    }
    final List<String> rest = args.skip(1).toList();
    if (const <String>{
      'gate',
      'itest',
      'delete-branch',
      'release',
    }.contains(args.first)) {
      repo ??= handoffRepoOf(
        '${Process.runSync('git', <String>['remote', 'get-url', 'origin'], stdoutEncoding: utf8, stderrEncoding: utf8).stdout}',
      );
      if (repo == null) _usage('not in a repository of those: say --repo=');
      rest.insert(0, repo);
    }
    if (args.first == 'feedback' && rest.length == 3) {
      rest[2] = File(rest[2]).readAsStringSync();
    }
    final List<HandoffArg>? takes = kHandoffDesk[args.first]?.args;
    if (takes != null && takes.length == rest.length) {
      for (final (int i, HandoffArg a) in takes.indexed) {
        if (a == HandoffArg.text) rest[i] = File(rest[i]).readAsStringSync();
      }
    }
    final String id = await client.ask(args.first, rest);
    if (takes != null) {
      if (await client.answer(id) case final HandoffOutcome o) {
        stdout.writeln(o.note);
        if (o.state != 'done') code = 1;
        return;
      }
      stdout.writeln(
        'the owner\'s machine has not answered: is it on? It is still asked '
        'for; later: fushi-handoff result $id',
      );
      code = 1;
      return;
    }
    stdout.writeln(
      '$id: left for the owner\'s machine, which looks every two minutes '
      'while it is on. How it stands: fushi-handoff status; all it printed: '
      'fushi-handoff result $id',
    );
  } on FormatException catch (e) {
    _usage(e.message);
  } on Object catch (e) {
    stderr.writeln('$e');
    code = 1;
  } finally {
    await box.tidied;
    await box.close();
  }
  exit(code);
}
