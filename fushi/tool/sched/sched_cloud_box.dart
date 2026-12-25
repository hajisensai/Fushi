// The mailbox between this machine's scheduler and a Claude cloud machine
// (docs/agent/cloud-units.md): a git repository both can reach. A cloud
// machine takes no incoming connection and reaches out only through a proxy,
// so ssh -- what every other remote node is driven over -- cannot get there;
// a push from each side and a poll on the other can.
//
// Three branches per machine <k>, each written by one side only and always
// replaced whole, so nobody merges anything and a lost or repeated push does
// no harm. The commits have no parent, but for the snapshot's
// ([CloudBox.publishSnapshot]):
//
//   claude/cloud-<k>-in     the scheduler's: `state.json` = what it wants to
//                           run right now ([CloudIn]), `<call>/cmd` and
//                           `<call>/stdin` of each call. A call that is no
//                           longer listed is over or was given up: the
//                           machine ends it.
//   claude/cloud-<k>-code   the scheduler's: the tree of the snapshot the
//                           machine is to fetch.
//   claude/cloud-<k>-out    the machine's: `state.json` = who it is and how
//                           its calls ended ([CloudOut]), `<call>/000001.o`
//                           ... the output so far (`.o` stdout, `.e`
//                           stderr), cut at line ends.
//
// `claude/` because a routine may push only to branches of that prefix
// unless its owner allows more.
//
// What goes through it is what goes to any other remote node: the snapshot,
// uncommitted work included, never the baked secrets
// (test_flow/dist_snapshot.dart). So the repository should be private.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../test_flow/step_processes.dart' show StepProcesses;
import 'sched_proc.dart' show collectDistProcess;

/// The mailbox's format. Both ends come from develop, the machine's from
/// when it was started: a machine that says another number is left alone
/// until it has gone.
const int kCloudBoxProtocol = 1;

/// A machine pushes its state at least this often: GitHub asks for no more
/// than a handful of pushes a minute to one repository, and the scheduler
/// takes a step that is silent for kDistPrepareStall (150 s) for dead.
const Duration kCloudBeat = Duration(seconds: 45);

/// No sign of a machine for this long: it is gone (paused, reclaimed).
const Duration kCloudGone = Duration(seconds: 210);

/// The same of a machine that runs nothing, and how often it looks for work:
/// GitHub recommends at most 15 reads a second and 6 pushes a minute on one
/// repository, and the machines share it. (Past the second already with six
/// of them, 31 in a minute on 2026-12-24, without a refusal.)
const Duration kCloudIdleBeat = Duration(seconds: 80);
const Duration kCloudIdleTick = Duration(seconds: 5);

/// How long a machine stays for work that is on its way to it ([CloudIn.stay])
/// each time it is told: longer than a snapshot usually takes to get there,
/// and said again while there is still such work.
const Duration kCloudStay = Duration(minutes: 5);

/// Machines one mailbox may have. With more, their reads alone (one each two
/// seconds while they work) come near GitHub's 15 a second.
const int kCloudMachinesMost = 16;

enum CloudLeg { inbox, code, outbox }

String cloudBranch(int machine, CloudLeg leg) =>
    'claude/cloud-$machine-${switch (leg) {
      CloudLeg.inbox => 'in',
      CloudLeg.code => 'code',
      CloudLeg.outbox => 'out',
    }}';

/// The compiled native libraries a machine leaves for the others, as
/// `<crate>/<key>/...`. The key (tool/native_crates.py) covers the sources, the
/// features and the Rust toolchain; what else goes into one is the machine's
/// ([toolchain], cloud_worker.dart): a machine writes only the branch of its
/// own, and takes from any other only what it can load.
String cloudNativeBranch(String toolchain) => 'claude/cloud-native-$toolchain';

/// A set's name, `<crate>/<key>`, as worker_cache.sh takes them (check_name,
/// check_key): what a mailbox says beside these is nobody's library.
final RegExp kCloudNativeSet = RegExp(
  r'^[A-Za-z0-9_][A-Za-z0-9_-]*/[0-9a-f]{40,64}(\+[A-Za-z0-9_,]+)?$',
);

/// The copy of [branch] ([cloudNativeBranch]) in the mailbox of a provider that
/// stands in for [from]: [from]'s machines wrote it, the scheduler copies it
/// (sched_remote_cloud.dart SchedCloudNativeMirror), and nobody else writes it.
String cloudNativeMirror(String from, String branch) =>
    branch.replaceFirst('cloud-native-', 'cloud-native-from-$from-');

/// [cloudNativeBranch], and with [mirrored] a [cloudNativeMirror] too.
bool cloudIsNative(String branch, {required bool mirrored}) =>
    (mirrored ? _native : _nativeOwn).hasMatch(branch);
final RegExp _nativeOwn = RegExp(r'^claude/cloud-native-[0-9a-f]{16}$');
final RegExp _native = RegExp(
  r'^claude/cloud-native-(from-[a-z]+-)?[0-9a-f]{16}$',
);

const String kCloudStateFile = 'state.json';

/// A name for a call, a wake or a machine: safe in a path and a shell word.
final RegExp kCloudId = RegExp(r'^[0-9a-f]{16}$');

/// What the scheduler wants of one machine.
class CloudIn {
  const CloudIn({
    this.wake,
    this.calls = const <String>[],
    this.stay = Duration.zero,
    this.left = false,
  });

  /// Set when a machine is wanted: a fresh id for each wake. The machine
  /// that answers it ([CloudOut.wake]) is machine <k>.
  final String? wake;
  final List<String> calls;

  /// Work for the machine waits here or is being sent: it does not leave for
  /// lack of calls within this of reading it. A length, not a time: the two
  /// clocks need not agree.
  final Duration stay;

  /// Written by the machine itself as it leaves ([CloudBox.leave]).
  final bool left;

  String encode() => jsonEncode(<String, Object?>{
    'protocol': kCloudBoxProtocol,
    'wake': wake,
    'calls': calls,
    if (stay > Duration.zero) 'stayMs': stay.inMilliseconds,
    if (left) 'left': true,
  });

  static CloudIn? decode(String? text) {
    final Map<String, Object?>? m = _state(text);
    if (m == null || m['protocol'] != kCloudBoxProtocol) return null;
    final Object? wake = m['wake'];
    final Object? calls = m['calls'];
    return CloudIn(
      wake: wake is String && kCloudId.hasMatch(wake) ? wake : null,
      calls: <String>[
        if (calls is List<Object?>)
          for (final Object? c in calls)
            if (c is String && kCloudId.hasMatch(c)) c,
      ],
      stay: switch (m['stayMs']) {
        final int ms when ms > 0 => Duration(milliseconds: ms),
        _ => Duration.zero,
      },
      left: m['left'] == true,
    );
  }
}

/// What a machine says of itself.
class CloudOut {
  const CloudOut({
    required this.boot,
    required this.beat,
    required this.atMs,
    this.wake,
    this.closed = false,
    this.hello = const <String, String>{},
    this.exits = const <String, int?>{},
    this.leavesIn,
    this.protocol = kCloudBoxProtocol,
  });

  final int protocol;

  /// The machine's disk, by a random id kept on it: another one has none of
  /// this one's checkouts.
  final String boot;

  /// Counts up with every push.
  final int beat;

  /// The machine's clock at the push, for a reader that sees it for the
  /// first time.
  final int atMs;

  /// The wake it answers.
  final String? wake;

  /// It has ended by itself (nothing to do for a while).
  final bool closed;

  /// With nothing new it ends by itself this long after the push; null while
  /// it works, and from a machine that does not say.
  final Duration? leavesIn;

  /// What an ssh worker's probe answers (sched_remote_ssh.dart
  /// schedProbeOf).
  final Map<String, String> hello;

  /// Every call it knows of; the exit code once it is over.
  final Map<String, int?> exits;

  String encode() => jsonEncode(<String, Object?>{
    'protocol': protocol,
    'boot': boot,
    'beat': beat,
    'atMs': atMs,
    'wake': wake,
    'closed': closed,
    'leavesInMs': ?leavesIn?.inMilliseconds,
    'hello': hello,
    'exits': exits,
  });

  static CloudOut? decode(String? text) {
    final Map<String, Object?>? m = _state(text);
    if (m == null) return null;
    final Object? boot = m['boot'];
    final Object? beat = m['beat'];
    final Object? at = m['atMs'];
    final Object? protocol = m['protocol'];
    if (boot is! String ||
        !kCloudId.hasMatch(boot) ||
        beat is! int ||
        at is! int ||
        protocol is! int) {
      return null;
    }
    final Object? wake = m['wake'];
    final Object? hello = m['hello'];
    final Object? exits = m['exits'];
    return CloudOut(
      protocol: protocol,
      boot: boot,
      beat: beat,
      atMs: at,
      wake: wake is String ? wake : null,
      closed: m['closed'] == true,
      leavesIn: switch (m['leavesInMs']) {
        final int ms => Duration(milliseconds: ms),
        _ => null,
      },
      hello: <String, String>{
        if (hello is Map)
          for (final MapEntry<Object?, Object?> e in hello.entries)
            '${e.key}': '${e.value}',
      },
      exits: <String, int?>{
        if (exits is Map)
          for (final MapEntry<Object?, Object?> e in exits.entries)
            '${e.key}': e.value is int ? e.value! as int : null,
      },
    );
  }
}

Map<String, Object?>? _state(String? text) {
  if (text == null) return null;
  try {
    final Object? m = jsonDecode(text);
    return m is Map ? m.cast<String, Object?>() : null;
  } on FormatException {
    return null;
  }
}

class CloudBoxError implements Exception {
  CloudBoxError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// One end of the mailbox: a local repository for the objects ([repo]) and
/// where the mailbox is ([remote]: a URL, or a remote's name in [repo]).
class CloudBox {
  CloudBox({
    required this.repo,
    required this.remote,
    required this.scratch,
    this.ceiling = const Duration(seconds: 90),
  });

  final String repo;
  final String remote;

  /// A directory for index files; [_seq] and [repo]'s name keep them apart.
  final Directory scratch;

  /// The most one git command may take ([publishTree]'s push has its own).
  final Duration ceiling;

  final StepProcesses _steps = StepProcesses();
  int _seq = 0;

  /// Never asks anybody anything: this runs with nobody there. The commits
  /// are the mailbox's own, the same for the same tree.
  static const Map<String, String> _env = <String, String>{
    'GIT_TERMINAL_PROMPT': '0',
    'GCM_INTERACTIVE': 'never',
    'GIT_AUTHOR_NAME': 'fushi-cloud',
    'GIT_AUTHOR_EMAIL': 'fushi-cloud@localhost',
    'GIT_AUTHOR_DATE': '2026-01-01T00:00:00Z',
    'GIT_COMMITTER_NAME': 'fushi-cloud',
    'GIT_COMMITTER_EMAIL': 'fushi-cloud@localhost',
    'GIT_COMMITTER_DATE': '2026-01-01T00:00:00Z',
  };

  Future<String> git(
    List<String> args, {
    String? input,
    String? index,
    String? at,
    Duration? within,
    bool offline = false,
    Future<void>? stop,
    void Function()? heard,
  }) async {
    if (at == null) await _ensure();
    final Process p = await _steps.start(
      'git',
      args,
      workingDirectory: at ?? repo,
      environment: <String, String>{
        ..._env,
        'GIT_INDEX_FILE': ?index,
        // A partial clone must not download what is only being looked for.
        if (offline) 'GIT_NO_LAZY_FETCH': '1',
      },
    );
    try {
      if (input != null) p.stdin.add(utf8.encode(input));
      await p.stdin.close();
    } on Object {
      // Broken pipe: the exit code says what happened.
    }
    bool stopped = false;
    bool over = false;
    unawaited(
      stop?.then((_) async {
        if (over) return;
        stopped = true;
        await _steps.end(p);
      }),
    );
    final Duration limit = within ?? ceiling;
    final ({ProcessResult result, bool stalled, bool overran}) done =
        await collectDistProcess(
          p,
          ceiling: limit,
          kill: () => _steps.end(p),
          afterExit: () => _steps.end(p),
          heard: heard,
        );
    over = true;
    if (stopped) throw CloudBoxError('git ${args.first} was stopped');
    final String err = '${done.result.stderr}'.trim();
    if (done.overran) {
      throw CloudBoxError(
        'git ${args.first} took more than ${limit.inSeconds}s',
      );
    }
    if (done.result.exitCode != 0) {
      // Its very last line is often only "the remote end hung up" or advice:
      // what happened is in the ones it marks.
      final List<String> lines = <String>[
        for (final String l in const LineSplitter().convert(err))
          // Not how far a push got (--progress).
          if (l.trim().isNotEmpty && !RegExp(r'\d+% \(').hasMatch(l)) l.trim(),
      ];
      final List<String> marked = <String>[
        for (final String l in lines)
          if (RegExp(r'^(error|fatal|remote|!)').hasMatch(l)) l,
      ];
      final List<String> why = marked.isEmpty ? lines : marked;
      throw CloudBoxError(
        'git ${args.first} failed (${done.result.exitCode}): '
        '${why.skip(why.length > 4 ? why.length - 4 : 0).join(' | ')}',
      );
    }
    return '${done.result.stdout}';
  }

  /// [repo] is made at the first use, not when a scheduler lists its nodes.
  Future<void> _ensure() => _made ??= () async {
    if (Directory(repo).existsSync()) return;
    await Directory(repo).create(recursive: true);
    await git(<String>['init', '--quiet', '--bare', '.'], at: repo);
  }();
  Future<void>? _made;

  /// Every mailbox branch and its tip.
  Future<Map<String, String>> tips() async {
    final String out = await git(<String>[
      'ls-remote',
      remote,
      'refs/heads/claude/cloud-*',
    ]);
    return <String, String>{
      for (final String line in out.split('\n'))
        if (line.split('\t') case [final String sha, final String ref])
          ref.trim().replaceFirst('refs/heads/', ''): sha,
    };
  }

  /// The files of [branch] as pushed now: path -> blob.
  Future<Map<String, String>> fetch(String branch) async {
    // Every push has its own commit without a parent: there is no history to
    // leave out.
    await git(<String>[
      'fetch',
      '--quiet',
      '--no-tags',
      remote,
      '+refs/heads/$branch:refs/cloud/$branch',
    ]);
    final String out = await git(<String>[
      'ls-tree',
      '-r',
      '-z',
      'refs/cloud/$branch',
    ]);
    return <String, String>{
      for (final String e in out.split('\x00'))
        if (e.indexOf('\t') case final int tab when tab > 0)
          e.substring(tab + 1): e.substring(0, tab).split(' ').last,
    };
  }

  /// Makes [as] here the same commit as [branch] at [from], which shares this
  /// end's [repo]: only what this mailbox lacks is sent.
  Future<void> copyFrom(
    CloudBox from,
    String branch, {
    required String as,
    required Duration within,
  }) async {
    final String ref = 'refs/cloud/$as';
    await from.git(<String>[
      'fetch',
      '--quiet',
      '--no-tags',
      from.remote,
      '+refs/heads/$branch:$ref',
    ], within: within);
    await git(<String>[
      'push',
      '--no-verify',
      '--quiet',
      '--force',
      remote,
      '$ref:refs/heads/$as',
    ], within: within);
  }

  Future<String> read(String blob) => git(<String>['cat-file', 'blob', blob]);

  /// Stores [text]; what [publish] takes.
  Future<String> store(String text) async =>
      (await git(<String>['hash-object', '-w', '--stdin'], input: text)).trim();

  /// Makes [branch] hold exactly [files] (path -> blob). [expect]: only if
  /// the branch's tip still is that (empty: only if there is no such
  /// branch).
  Future<void> publish(
    String branch,
    Map<String, String> files, {
    String? expect,
  }) async => publishTree(branch, await _treeOf(files), expect: expect);

  /// The tree of [files] (path -> blob).
  Future<String> _treeOf(Map<String, String> files) async {
    final File index = File(
      '${scratch.path}/${repo.split(RegExp(r'[/\\]')).last}-$pid-${_seq++}.index',
    );
    try {
      await git(
        <String>['update-index', '--add', '--index-info'],
        index: index.path,
        input: <String>[
          for (final MapEntry<String, String> e in files.entries)
            '100644 ${e.value}\t${e.key}\n',
        ].join(),
      );
      return (await git(<String>['write-tree'], index: index.path)).trim();
    } finally {
      if (index.existsSync()) index.deleteSync();
    }
  }

  /// Makes [branch] a commit of [tree], the whole of a checkout, an object of
  /// the repository at [at].
  ///
  /// git leaves out of a push only what the parents of the pushed commits
  /// have: without one, every snapshot sent the whole tree again (197 MB,
  /// 2026-12-24; 4 MB with one), from eight machines at a time, and the
  /// connection broke. So it goes on top of a full snapshot the mailbox
  /// has ([_snapshotBase]).
  ///
  /// [heard]: git said how far it got. [stop]: nobody wants it any more; it
  /// ends, and none of it is running when this returns, so what is sent to
  /// [branch] next is not overtaken by it.
  Future<void> publishSnapshot(
    String branch,
    String tree, {
    required String at,
    required Duration within,
    Future<void>? stop,
    void Function()? heard,
  }) async => publishTree(
    branch,
    tree,
    parent: await _snapshotBase(branch, at: at),
    at: at,
    within: within,
    stop: stop,
    heard: heard,
  );

  /// The first commit of a snapshot branch, [branch]'s own if possible, that
  /// the repository at [at] has whole; null: none, the next push carries
  /// everything. Always the first, never the tip: a branch stays two commits
  /// long, and a new machine downloads no history. Nothing here refers to
  /// it, so git drops it in time, and the next push starts from a new one.
  Future<String?> _snapshotBase(String branch, {required String at}) async {
    final Map<String, String> all = await tips();
    final List<String> candidates = <String>[
      ?all[branch],
      for (final MapEntry<String, String> e in all.entries)
        if (e.key != branch && _snapshotBranch.hasMatch(e.key)) e.value,
    ];
    for (final String tip in candidates) {
      try {
        final String base = (await git(
          <String>['rev-list', '--max-parents=0', tip, '--'],
          at: at,
          offline: true,
        )).trim();
        // Every tree of it is here.
        await git(
          <String>['ls-tree', '-r', '--name-only', base],
          at: at,
          offline: true,
        );
        return base;
      } on CloudBoxError {
        // Pushed from another repository, or dropped here since.
      }
    }
    return null;
  }

  static final RegExp _snapshotBranch = RegExp(r'^claude/cloud-\d+-code$');

  /// Makes [branch] a commit of [tree], an object of the repository at [at]
  /// ([repo]), on top of [parent] (none).
  Future<void> publishTree(
    String branch,
    String tree, {
    String? parent,
    String? expect,
    String? at,
    Duration? within,
    Future<void>? stop,
    void Function()? heard,
  }) async {
    final String commit = (await git(
      <String>[
        'commit-tree',
        tree,
        if (parent != null) ...<String>['-p', parent],
      ],
      at: at,
      input: '$branch\n',
    )).trim();
    await git(
      <String>[
        'push',
        '--no-verify',
        heard == null ? '--quiet' : '--progress',
        expect == null
            ? '--force'
            : '--force-with-lease=refs/heads/$branch:$expect',
        remote,
        '$commit:refs/heads/$branch',
      ],
      at: at,
      within: within,
      stop: stop,
      heard: heard,
    );
  }

  /// A machine's last word: [said] on its outbox, and only if nobody has
  /// written to its inbox since [inTip]. False: somebody has -- there is work
  /// (or word of it), and nothing was pushed. One push of both branches,
  /// which the mailbox takes or refuses whole: work given at the very moment
  /// the machine leaves either keeps it or finds it gone, and is never left
  /// with a machine that no longer reads (BUG-6491).
  Future<bool> leave(
    int machine, {
    required String? inTip,
    required CloudIn read,
    required Map<String, String> said,
  }) async {
    final String inbox = cloudBranch(machine, CloudLeg.inbox);
    final String outbox = cloudBranch(machine, CloudLeg.outbox);
    Future<String> commit(String branch, Map<String, String> files) async =>
        (await git(<String>[
          'commit-tree',
          await _treeOf(files),
        ], input: '$branch\n')).trim();
    final String last = await commit(outbox, said);
    final String mark = await commit(inbox, <String, String>{
      kCloudStateFile: await store(
        CloudIn(wake: read.wake, left: true).encode(),
      ),
    });
    try {
      await git(<String>[
        'push',
        '--no-verify',
        '--quiet',
        '--atomic',
        '--force-with-lease=refs/heads/$inbox:${inTip ?? ''}',
        remote,
        '$mark:refs/heads/$inbox',
        '+$last:refs/heads/$outbox',
      ]);
      return true;
    } on CloudBoxError {
      // Refused, or the mailbox was not reached: the inbox says which.
      if ((await tips())[inbox] == inTip) rethrow;
      return false;
    }
  }

  Future<void> close() => _steps.close();
}
