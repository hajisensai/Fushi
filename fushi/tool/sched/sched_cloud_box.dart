// The mailbox between this machine's scheduler and a Claude cloud machine
// (docs/agent/cloud-units.md): a git repository both can reach. A cloud
// machine takes no incoming connection and reaches out only through a proxy,
// so ssh -- what every other remote node is driven over -- cannot get there;
// a push from each side and a poll on the other can.
//
// Three branches per machine <k>, each written by one side only and always
// replaced whole by a commit without a parent, so nobody merges anything and
// a lost or repeated push does no harm:
//
//   claude/cloud-<k>-in     the scheduler's: `state.json` = what it wants to
//                           run right now ([CloudIn]), `<call>/cmd` and
//                           `<call>/stdin` of each call. A call that is no
//                           longer listed is over or was given up: the
//                           machine ends it.
//   claude/cloud-<k>-code   the scheduler's: the tree of the snapshot the
//                           machine is to fetch, a child of
//                           `claude/cloud-base` (the one exception to "without
//                           a parent", see [CloudBox.publishSnapshot]).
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

/// The compiled native libraries a machine leaves for the next one.
const String kCloudNativeBranch = 'claude/cloud-native';

/// The commit every snapshot is a child of ([CloudBox.publishSnapshot]).
const String kCloudBaseBranch = 'claude/cloud-base';

/// More files than this that differ from the base: the base moves on, so
/// that what each push carries stays small (327 files were 0.6 MB on
/// 2026-12-24).
const int kCloudBaseDrift = 1000;

const String kCloudStateFile = 'state.json';

/// A name for a call, a wake or a machine: safe in a path and a shell word.
final RegExp kCloudId = RegExp(r'^[0-9a-f]{16}$');

/// What the scheduler wants of one machine.
class CloudIn {
  const CloudIn({this.wake, this.calls = const <String>[]});

  /// Set when a machine is wanted: a fresh id for each wake. The machine
  /// that answers it ([CloudOut.wake]) is machine <k>.
  final String? wake;
  final List<String> calls;

  String encode() => jsonEncode(<String, Object?>{
    'protocol': kCloudBoxProtocol,
    'wake': wake,
    'calls': calls,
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
    this.baseDrift = kCloudBaseDrift,
  });

  final String repo;
  final String remote;

  /// A directory for index files; [_seq] and [repo]'s name keep them apart.
  final Directory scratch;

  /// The most one git command may take ([publishTree]'s push has its own).
  final Duration ceiling;

  /// [kCloudBaseDrift].
  final int baseDrift;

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
    Map<String, String> environment = const <String, String>{},
  }) async {
    if (at == null) await _ensure();
    final Process p = await _steps.start(
      'git',
      args,
      workingDirectory: at ?? repo,
      environment: <String, String>{
        ..._env,
        ...environment,
        'GIT_INDEX_FILE': ?index,
      },
    );
    try {
      if (input != null) p.stdin.add(utf8.encode(input));
      await p.stdin.close();
    } on Object {
      // Broken pipe: the exit code says what happened.
    }
    final Duration limit = within ?? ceiling;
    final ({ProcessResult result, bool stalled, bool overran}) done =
        await collectDistProcess(
          p,
          ceiling: limit,
          kill: () => _steps.end(p),
          afterExit: () => _steps.end(p),
        );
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
          if (l.trim().isNotEmpty) l.trim(),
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
  }) async {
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
      final String tree = (await git(<String>[
        'write-tree',
      ], index: index.path)).trim();
      await publishTree(branch, tree, expect: expect);
    } finally {
      if (index.existsSync()) index.deleteSync();
    }
  }

  /// Makes [branch] a commit of [tree], an object of the repository at [at],
  /// such that only what differs from [kCloudBaseBranch] travels.
  ///
  /// git leaves out what the other side has only along parents: a parentless
  /// commit is sent whole, 188 MB each time and to each machine, and a push
  /// of that size was cut off again and again (BUG-6440). A child of a commit
  /// the mailbox has is sent as the difference, and so is what the machine
  /// fetches. Not a child of the snapshot before it: that would keep every
  /// snapshot there ever was. Only the bases stay, and those are few.
  Future<void> publishSnapshot(
    String branch,
    String tree, {
    required String at,
    Duration? within,
  }) async {
    final String base = await _alone(() => _baseFor(tree, at, within));
    await publishTree(branch, tree, parent: base, at: at, within: within);
  }

  /// One at a time per mailbox: the machines' first snapshots come together,
  /// and the base is to be sent once.
  Future<T> _alone<T>(Future<T> Function() work) {
    final Future<T> mine = (_baseTails[remote] ?? Future<void>.value()).then(
      (_) => work(),
    );
    _baseTails[remote] = mine.then<void>((_) {}, onError: (Object _) {});
    return mine;
  }

  static final Map<String, Future<void>> _baseTails = <String, Future<void>>{};

  /// The base's tip, an object of the repository at [at], no further than
  /// [baseDrift] files from [tree].
  Future<String> _baseFor(String tree, String at, Duration? within) async {
    // Kept there: nothing else holds the commit against a gc.
    const String kept = 'refs/fushi-cloud/base';
    final String listed = await git(<String>[
      'ls-remote',
      remote,
      'refs/heads/$kCloudBaseBranch',
    ], at: at);
    final String tip = listed.split('\t').first.trim();
    if (tip.isNotEmpty) {
      if (!await _has(tip, at)) {
        await git(
          <String>[
            'fetch',
            '--quiet',
            '--no-tags',
            '--no-write-fetch-head',
            remote,
            '+refs/heads/$kCloudBaseBranch:$kept',
          ],
          at: at,
          within: within,
        );
      }
      final String differing = await git(<String>[
        'diff-tree',
        '-r',
        '--name-only',
        tip,
        tree,
      ], at: at);
      if ('\n'.allMatches(differing).length <= baseDrift) return tip;
    }
    final String next = await publishTree(
      kCloudBaseBranch,
      tree,
      parent: tip.isEmpty ? null : tip,
      expect: tip,
      at: at,
      within: within,
    );
    await git(<String>['update-ref', kept, next], at: at);
    return next;
  }

  /// Whether [commit] is in the repository at [at] -- without a partial
  /// clone asking its own remote for it, which has never heard of it.
  Future<bool> _has(String commit, String at) async {
    try {
      await git(
        <String>['cat-file', '-e', '$commit^{tree}'],
        at: at,
        environment: const <String, String>{'GIT_NO_LAZY_FETCH': '1'},
      );
      return true;
    } on CloudBoxError {
      return false;
    }
  }

  /// Makes [branch] a commit of [tree], an object of the repository at [at]
  /// ([repo]), without a parent unless [parent] is given. Returns the commit.
  Future<String> publishTree(
    String branch,
    String tree, {
    String? parent,
    String? expect,
    String? at,
    Duration? within,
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
        '--quiet',
        expect == null
            ? '--force'
            : '--force-with-lease=refs/heads/$branch:$expect',
        remote,
        '$commit:refs/heads/$branch',
      ],
      at: at,
      within: within,
    );
    return commit;
  }

  Future<void> close() => _steps.close();
}
