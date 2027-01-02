// tests-for-changes: fushi/tool/**

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../../tool/test_flow/dist_plan.dart'
    show DistHostExecutable, DistPlatform, DistToolchain, kDistHostExecutables;
import '../../tool/test_flow/heavy_budget.dart' show HeavyKind;
import '../../tool/test_flow/heavy_commands.dart'
    show HeavyGuestRepo, kHeavyGuestRepos;
import '../../tool/test_flow/heavy_scope_rule.dart' show kSchedScopeGeneration;
import '../../tool/test_flow/sched_since_this.dart';
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/sched/sched_work.dart';

/// The delegate wire of every kSchedDelegateProtocol ever released: the
/// delegate messages' fields, the delegate hello's, and the shapes of what
/// they carry ([_delegateSurface]). A client of any generation hands the
/// shared daemon its jobs over this, so a change of it -- a field, a
/// nested key -- must come with a new kSchedDelegateProtocol and a new
/// entry here; editing an existing entry is the mistake this catches.
const Map<int, String> _releasedDelegate = <int, String>{
  1:
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'unplaceable:id,noNode,stalled,units,why;'
      '~hello:delegate,distConfig,generation,pid,proto,purpose,token;'
      '~refuse:delegate,generation,proto,why;'
      '~welcome:delegate,generation,hash,pid,proto,session;'
      '~snapshot:base,commit,repoRoot,tree;'
      '~unit:capabilities,id,path,platforms,weightMs;'
      '~work.analyze:dir,options,paths,tool,type;'
      '~work.build:args,tool,toolchain,type;'
      '~work.test:concurrency,coverage,flutterArgs,itest,memScope,package,'
      'type',
  2:
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'priority,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'unplaceable:id,noNode,stalled,units,why;'
      '~hello:delegate,distConfig,generation,pid,proto,purpose,token;'
      '~refuse:delegate,generation,proto,why;'
      '~welcome:delegate,generation,hash,pid,proto,session;'
      '~snapshot:base,commit,repoRoot,tree;'
      '~unit:capabilities,id,path,platforms,weightMs;'
      '~work.analyze:dir,options,paths,tool,type;'
      '~work.build:args,tool,toolchain,type;'
      '~work.test:concurrency,coverage,flutterArgs,itest,memScope,package,'
      'type',
};

/// The delegate wire as it is now: [kSchedDelegateMessages] with their
/// fields, the hello / refuse / welcome that open a delegate session, and
/// the keys of everything a job carries (each optional key present).
String _delegateSurface() {
  String keys(Map<String, Object?> j) => (j.keys.toList()..sort()).join(',');
  final String r = Directory.systemTemp.absolute.path;
  return <String>[
    _canonical(<String, List<String>>{
      for (final String t in kSchedDelegateMessages)
        t: <String>[
          for (final String f in kSchedMessageFields[t]!)
            if (!(kSchedDelegateOptional[t]?.contains(f) ?? false)) f,
        ],
    }),
    for (final String t in <String>['hello', 'refuse', 'welcome'])
      '~$t:${(List<String>.of(kSchedMessageFields[t]!)..sort()).join(',')}',
    '~snapshot:${keys(SchedSnapshot(repoRoot: r, commit: 'c', base: 'b', tree: 't').toJson())}',
    '~unit:${keys(schedUnitToJson(const SchedUnit(id: 1, path: 'a', weightMs: 1, platforms: <DistPlatform>{DistPlatform.linux}, capabilities: <String>{'golden'})))}',
    '~work.analyze:${keys(const SchedAnalyzeWork(options: <String>[], paths: <String>['lib']).toJson())}',
    '~work.build:${keys(const SchedBuildWork(tool: 'flutter', args: <String>[], toolchain: DistToolchain.android).toJson())}',
    '~work.test:${keys(const SchedTestWork(package: 'fushi', memScope: 'm').toJson())}',
  ].join(';');
}

/// Types sorted, each with its fields sorted: `type:f1,f2;type2:...`.
String _canonical(Map<String, List<String>> table) {
  final List<String> types = table.keys.toList()..sort();
  return <String>[
    for (final String t in types)
      '$t:${(List<String>.of(table[t]!)..sort()).join(',')}',
  ].join(';');
}

void main() {
  test('nobody writes the number of the next scheduler: what it is the first '
      'to know says kSchedSinceThis, which develop puts the number in for '
      '(BUG-7093: two pull requests at a time took the same one)', () {
    final Map<String, int> since = <String, int>{
      for (final DistHostExecutable e in kDistHostExecutables)
        'capability ${e.capability}': e.since,
      for (final HeavyGuestRepo r in kHeavyGuestRepos) 'guest ${r.id}': r.since,
      for (final SchedCloudProvider p in SchedCloudProvider.values)
        'cloud ${p.name}': p.since,
      'kSchedScopeGeneration': kSchedScopeGeneration,
      'kSchedLocalCopiesGeneration': kSchedLocalCopiesGeneration,
      'kSchedTimedOutDone': kSchedTimedOutDone,
      'kSchedPartialHandOver': kSchedPartialHandOver,
      'kSchedGiveBackGeneration': kSchedGiveBackGeneration,
    };
    final Map<String, int> ahead = <String, int>{
      for (final MapEntry<String, int> e in since.entries)
        if (e.value > kSchedGeneration && e.value != kSchedSinceThis)
          e.key: e.value,
    };
    expect(ahead, isEmpty, reason: 'write kSchedSinceThis for these');
  });

  test('the delegate wire changes only with a new delegate protocol', () {
    final String? pinned = _releasedDelegate[kSchedDelegateProtocol];
    final String now = _delegateSurface();
    expect(
      pinned,
      isNotNull,
      reason:
          'delegate protocol $kSchedDelegateProtocol has no recorded '
          'surface: add\n  $kSchedDelegateProtocol: \'$now\',\nto '
          '_releasedDelegate',
    );
    expect(
      now,
      pinned,
      reason:
          'what a delegating client sends or receives changed but '
          'kSchedDelegateProtocol did not: a shared daemon of another '
          'generation would misread it. Bump kSchedDelegateProtocol '
          '(sched_protocol.dart) and record the new surface',
    );
    for (final String t in kSchedDelegateMessages) {
      expect(kSchedMessageFields, contains(t));
    }
    // Each is only said to a daemon whose generation knows it.
    expect(kSchedDelegateLater, <String>{'giveBack'});
    // What a daemon of the same number may not know. Each is one more thing
    // that has to be right when it is dropped (the test below).
    expect(kSchedDelegateOptional, <String, Set<String>>{
      'submit': <String>{'urgent', 'locksWorktree', 'sinceMs', 'soFar'},
      'failed': <String>{'left', 'seq', 'soFar'},
      'localDone': <String>{'cpuMs'},
      'cancel': <String>{'begun'},
      'remoteDone': <String>{'infra'},
    });
    expect(
      kSchedDelegateMessages.intersection(<String>{'lease', 'release'}),
      isEmpty,
      reason: 'leases stay with the checkout\'s own daemon',
    );
  });

  test('schedMessage refuses fields and types outside the table', () {
    expect(
      () => schedMessage('lease', <String, Object?>{'bogus': 1}),
      throwsArgumentError,
    );
    expect(
      () => schedMessage('nope', <String, Object?>{}),
      throwsArgumentError,
    );
    expect(
      schedMessage('cancel', <String, Object?>{'id': 'j1'}),
      <String, Object?>{'t': 'cancel', 'id': 'j1'},
    );
  });

  test('a submit round-trips every field', () {
    // Paths the daemon takes are absolute (schedWirePath).
    final String r = Directory.systemTemp.absolute.path;
    final SchedSubmitWire w = SchedSubmitWire(
      id: 'j7',
      kind: SchedJobKind.test,
      label: 'flutter test a_test.dart',
      cwd: '$r/fushi',
      worktreeRoot: r,
      units: <SchedUnit>[
        SchedUnit(
          id: 3,
          path: 'test/a_test.dart',
          weightMs: 1200,
          platforms: <DistPlatform>{DistPlatform.macos},
          capabilities: <String>{'golden'},
        ),
      ],
      work: SchedTestWork(
        package: 'fushi',
        flutterArgs: <String>['--name', 'x'],
        concurrency: 2,
        coverage: true,
      ),
      localBookMb: 4096,
      localCapMb: 12288,
      localAllowed: false,
      snapshot: SchedSnapshot(
        repoRoot: r,
        commit: 'c1',
        base: 'b1',
        tree: 't1',
      ),
      flutterVersion: '3.50.0',
      prepareKey: 'pk',
      nodes: <String>{'self-mac', 'local'},
      light: true,
      worktreeExclusive: true,
      runKey: 'rk',
      waitMax: Duration(minutes: 10),
      maxRun: Duration(minutes: 30),
      priority: SchedPriority.gate,
      urgent: 'why',
      locksWorktree: true,
      since: DateTime.fromMillisecondsSinceEpoch(1798720000000),
      soFar: SchedSoFar(
        begun: DateTime.fromMillisecondsSinceEpoch(1798720060000),
        avoid: const <int, Map<String, String>>{
          3: <String, String>{'self-mac': 'red there'},
        },
      ),
    );
    final Map<String, Object?> j = w.toJson();
    expect(
      j.keys.where((String k) => k != 't').toSet(),
      kSchedMessageFields['submit']!.toSet(),
    );
    final SchedSubmitWire back = SchedSubmitWire.fromJson(j);
    expect(back.toJson(), j);
    expect(back.units.single.platforms, <DistPlatform>{DistPlatform.macos});
    expect(back.units.single.capabilities, <String>{'golden'});
    expect((back.work as SchedTestWork).coverage, isTrue);
    expect(back.snapshot!.tree, 't1');
    expect(back.maxRun, const Duration(minutes: 30));
    expect(back.soFar!.begun, w.soFar!.begun);
    expect(back.soFar!.avoid, w.soFar!.avoid);
  });

  test('a guessed weight says so on the wire, a measured one says nothing', () {
    SchedUnit back(bool guessed) => schedUnitFromJson(
      schedUnitToJson(
        SchedUnit(id: 1, path: 'a', weightMs: 1, guessed: guessed),
      ),
    );
    expect(back(true).guessed, isTrue);
    expect(back(false).guessed, isFalse);
    expect(
      schedUnitToJson(const SchedUnit(id: 1, path: 'a', weightMs: 1)).keys,
      <String>['id', 'path', 'weightMs'],
    );
    expect(
      schedUnitsKnownTo(<SchedUnit>[
        const SchedUnit(
          id: 1,
          path: 'a',
          weightMs: 1,
          capabilities: <String>{'dir-links'},
          guessed: true,
        ),
      ], 0).single.guessed,
      isTrue,
    );
  });

  test('a unit that starts processes says so, and only then', () {
    const SchedUnit u = SchedUnit(id: 1, path: 'a', weightMs: 1, spawns: true);
    expect(schedUnitFromJson(schedUnitToJson(u)).spawns, isTrue);
    expect(
      schedUnitsKnownTo(<SchedUnit>[
        const SchedUnit(
          id: 1,
          path: 'a',
          weightMs: 1,
          capabilities: <String>{'dir-links'},
          spawns: true,
        ),
      ], 0).single.spawns,
      isTrue,
    );
  });

  test('a submit without priority (an older client) is normal, and so is one '
      'whose class has no name here; a reason for being urgent is a field an '
      'older daemon drops', () {
    final String r = Directory.systemTemp.absolute.path.replaceAll(r'\', '/');
    final Map<String, Object?> j = SchedSubmitWire(
      id: 'j1',
      kind: SchedJobKind.test,
      label: 'job',
      cwd: r,
      worktreeRoot: r,
      units: const <SchedUnit>[
        SchedUnit(id: 0, path: 'test/a_test.dart', weightMs: 1),
      ],
      work: const SchedTestWork(package: 'fushi'),
      localBookMb: 1,
      localCapMb: 1,
      localAllowed: true,
      snapshot: null,
      flutterVersion: null,
      prepareKey: null,
      nodes: null,
      light: false,
      worktreeExclusive: false,
      runKey: null,
      waitMax: null,
      maxRun: null,
    ).toJson();
    expect(j.containsKey('priority'), isFalse, reason: 'normal is unsaid');
    expect(SchedSubmitWire.fromJson(j).priority, SchedPriority.normal);
    expect(
      SchedSubmitWire.fromJson(<String, Object?>{
        ...j,
        'priority': 'gate',
      }).priority,
      SchedPriority.gate,
    );
    for (final String name in <String>['urgent', 'of a newer client']) {
      expect(
        SchedSubmitWire.fromJson(<String, Object?>{
          ...j,
          'priority': name,
        }).priority,
        SchedPriority.normal,
        reason: name,
      );
    }
    expect(
      () => SchedSubmitWire.fromJson(<String, Object?>{...j, 'priority': 1}),
      throwsFormatException,
    );
    // An older daemon fails a request whose `priority` it does not know:
    // being urgent is never said there, and without its field the request is
    // an ordinary one.
    final Map<String, Object?> urgent = <String, Object?>{
      ...j,
      'urgent': 'every run hangs',
    };
    final SchedSubmitWire back = SchedSubmitWire.fromJson(urgent);
    expect(back.urgent, 'every run hangs');
    expect(back.toJson(), urgent);
    expect(back.toJson().containsKey('priority'), isFalse);
    expect(SchedSubmitWire.fromJson(j).urgent, isNull);
    expect(
      SchedSubmitWire.fromJson(<String, Object?>{...j, 'urgent': ' '}).urgent,
      isNull,
    );
    expect(
      <SchedPriority>[
        for (final SchedPriority asked in SchedPriority.named)
          SchedPriority.of(asked, 'why'),
      ],
      <SchedPriority>[SchedPriority.urgent, SchedPriority.gate],
    );
  });

  test('a lease says why it is urgent, or nothing', () {
    final String r = Directory.systemTemp.absolute.path.replaceAll(r'\', '/');
    Map<String, Object?> lease(String? urgent) => schedLeaseMessage(
      id: 'l1',
      kind: HeavyKind.other,
      label: 'x',
      cwd: r,
      worktreeRoot: null,
      bookMb: 1,
      bookMeasured: false,
      capMb: 1,
      light: false,
      worktreeExclusive: false,
      runKey: null,
      waitMax: null,
      via: null,
      urgent: urgent,
    );
    expect(lease(null).containsKey('urgent'), isFalse);
    expect(SchedLeaseWire.fromJson(lease(null)).urgent, isNull);
    expect(SchedLeaseWire.fromJson(lease('why')).urgent, 'why');
  });

  test('a lease and a job of one checkout, spelled differently, are one '
      'worktree to the daemon; SchedWorktree is made nowhere else', () {
    final String r = Directory.systemTemp.absolute.path;
    final String back = r.replaceAll('/', Platform.pathSeparator);
    final String slash = '${r.replaceAll(r'\', '/')}/';
    final SchedLeaseWire lease = SchedLeaseWire.fromJson(<String, Object?>{
      'id': 'l1',
      'kind': 'test',
      'label': 'flutter test',
      'cwd': back,
      'worktreeRoot': back,
      'bookMb': 1,
      'capMb': 1,
      'worktreeExclusive': true,
    });
    final SchedSubmitWire job = SchedSubmitWire.fromJson(
      SchedSubmitWire(
        id: 'j1',
        kind: SchedJobKind.test,
        label: 'job',
        cwd: slash,
        worktreeRoot: slash,
        units: const <SchedUnit>[
          SchedUnit(id: 0, path: 'test/a_test.dart', weightMs: 1),
        ],
        work: const SchedTestWork(package: 'fushi'),
        localBookMb: 1,
        localCapMb: 1,
        localAllowed: true,
        snapshot: null,
        flutterVersion: null,
        prepareKey: null,
        nodes: null,
        light: false,
        worktreeExclusive: true,
        runKey: null,
        waitMax: null,
        maxRun: null,
      ).toJson(),
    );
    expect(lease.worktree, isNotNull);
    expect(lease.worktree, job.worktree);
    // As another scheduler reads it from a grant's record.
    expect(SchedWorktree.fromKey(lease.worktree!.key), lease.worktree);
    // The daemon compares checkouts only as SchedWorktree, and only the
    // wire decoder (and the history replay) makes one from a path.
    final List<String> makers = <String>[
      for (final File f
          in Directory('tool')
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart')))
        if (f.readAsStringSync().contains('SchedWorktree.of('))
          f.path.replaceAll(r'\', '/'),
    ]..sort();
    expect(makers, <String>[
      'tool/sched/sched_model.dart',
      'tool/sched/sched_protocol.dart',
      'tool/test_flow/heavy_replay.dart',
    ]);
  });

  test(
    'a failed write ends the connection instead of being an uncaught '
    'error (macOS errno 54: the peer reset while a reply was in flight)',
    () async {
      final List<Object> uncaught = <Object>[];
      late SchedWire wire;
      // Socket and wire in one error zone, as in the daemon (an error does
      // not cross error zones: it would be "uncaught" for that alone).
      await runZonedGuarded(() async {
        final _BrokenSocket socket = _BrokenSocket();
        wire = SchedWire(socket);
        wire.send(
          schedMessage('note', <String, Object?>{'id': 'x', 'text': 't'}),
        );
        socket.failWrites(
          const SocketException(
            'Connection reset by peer',
            osError: OSError('reset', 54),
          ),
        );
        await wire.closed;
      }, (Object e, StackTrace _) => uncaught.add(e));
      expect(uncaught, isEmpty);
      expect(wire.isClosed, isTrue);
      expect(await wire.closed, isA<SocketException>());
    },
  );
}

/// A socket whose sink fails the way a reset connection's does: [done]
/// completes with the error; reads never come.
class _BrokenSocket extends Stream<Uint8List> implements Socket {
  final StreamController<Uint8List> _in = StreamController<Uint8List>();
  final Completer<void> _done = Completer<void>();

  void failWrites(Object error) => _done.completeError(error);

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _in.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  Future<void> get done => _done.future;

  @override
  bool setOption(SocketOption option, bool enabled) => true;

  @override
  void write(Object? object) {}

  @override
  void destroy() {
    unawaited(_in.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
