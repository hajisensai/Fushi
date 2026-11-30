import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/dist_plan.dart' show DistPlatform;
import '../../tool/sched/sched_launch.dart';
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/sched/sched_work.dart';

/// The message table of every (protocol, generation) ever released. A
/// change to [kSchedMessageFields] must come with a new kSchedGeneration
/// (and kSchedProtocol when an older peer could no longer parse it) and a
/// new entry here; editing an existing entry is the mistake this catches.
const Map<String, String> _released = <String, String>{
  '1/1':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/2':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/3':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/4':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
};

/// Types sorted, each with its fields sorted: `type:f1,f2;type2:...`.
String _canonical(Map<String, List<String>> table) {
  final List<String> types = table.keys.toList()..sort();
  return <String>[
    for (final String t in types)
      '$t:${(List<String>.of(table[t]!)..sort()).join(',')}',
  ].join(';');
}

void main() {
  test('a behaviour change comes with a new generation', () {
    final Map<String, Object?> recorded =
        jsonDecode(File('tool/$kSchedGenerationFile').readAsStringSync())
            as Map<String, Object?>;
    final String now = schedBehaviourHash('tool');
    expect(
      (recorded['generation'], recorded['behaviourHash']),
      (kSchedGeneration, now),
      reason:
          'the code of the scheduler daemon changed (sched_launch.dart '
          'schedSourceFiles: tool/sched.dart, tool/sched/ and what they '
          'import). Which daemon serves is decided by kSchedGeneration '
          'alone, so: behaviour changed -> bump kSchedGeneration '
          '(sched_protocol.dart) and write {"generation": <new>, '
          '"behaviourHash": "$now"} to tool/$kSchedGenerationFile; a pure '
          'refactor -> write only the new behaviourHash there '
          '(docs/agent/heavy-lease.md 代数与退休)',
    );
  });

  test('message fields change only with a new generation', () {
    const String key = '$kSchedProtocol/$kSchedGeneration';
    final String? pinned = _released[key];
    final String now = _canonical(kSchedMessageFields);
    expect(
      pinned,
      isNotNull,
      reason:
          'protocol/generation $key has no recorded message table: add\n'
          "  '$key': '$now',\nto _released",
    );
    expect(
      now,
      pinned,
      reason:
          'the message fields changed but kSchedProtocol / kSchedGeneration '
          'did not: bump kSchedGeneration (and kSchedProtocol if an older '
          'peer could no longer parse it) and record the new table',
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
  });
}
