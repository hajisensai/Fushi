// A writing session is a client of the owner's scheduler. Git is only the
// transport. Never forward a daemon socket, a command, a path on the owner,
// a priority, or a CI identity. The owner constructs the entire placement.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'sched_client.dart';
import 'sched_cloud_box.dart';
import 'sched_model.dart';
import 'sched_protocol.dart' show schedUnitFromJson, schedUnitToJson;
import 'sched_remote_cloud.dart' show schedCloudId;
import 'sched_work.dart';

typedef SessionMailbox = ({String desk, String box});

SessionMailbox? sessionMailbox(String? workers) {
  if (workers == null) return null;
  final File file = File('$workers.session');
  if (!file.existsSync()) return null;
  final Object? data = jsonDecode(file.readAsStringSync());
  if (data case {
    'desk': final String desk,
    'box': final String box,
  } when kCloudDesk.hasMatch(desk) && box.isNotEmpty && !box.startsWith('-')) {
    return (desk: desk, box: box);
  }
  throw const FormatException('invalid scheduler session mailbox');
}

final Set<String> _cloud = <String>{
  for (final SchedCloudProvider p in SchedCloudProvider.values)
    for (int i = 1; i <= kCloudMachinesMost; i++) p.nodeName(i),
};

SchedJobHandle submitSessionJob(SchedClient client, SchedJobRequest r) {
  if (client.off != null ||
      !schedJobMayGoElsewhere(r) ||
      r.snapshot!.guest ||
      r.priority != SchedPriority.normal ||
      Platform.environment.containsKey(kSchedNoCloudEnv)) {
    return client.submit(r);
  }
  final SessionMailbox? mailbox = sessionMailbox(
    Platform.environment['FUSHI_DIST_CONFIG'],
  );
  if (mailbox == null) return client.submit(r);
  final Set<String> nodes = _cloud.intersection(r.nodes ?? _cloud);
  if (nodes.isEmpty) return client.submit(r);
  return SessionJob(
    mailbox,
    r,
    nodes,
    local: r.localAllowed && (r.nodes?.contains(kSchedLocalNode) ?? true)
        ? client
        : null,
  );
}

typedef _Json = Map<String, Object?>;
const Duration _admit = Duration(minutes: 5);
const Duration _limit = Duration(hours: 2);

/// One independent branch per submission. The source subtree and description
/// land together. No history, checkout, CI secrets or private Git refs.
class SessionJob implements SchedJobHandle {
  SessionJob(
    this.mailbox,
    this.request,
    this.nodes, {
    this.local,
    this.poll = const Duration(seconds: 5),
  }) {
    more(request.units);
  }
  final SessionMailbox mailbox;
  final SchedJobRequest request;
  final Set<String> nodes;
  final Duration poll;
  final SchedClient? local;
  SchedJobHandle? _here;
  @override
  final String id = schedCloudId();
  final StreamController<SchedJobEvent> _events =
      StreamController<SchedJobEvent>();
  @override
  Stream<SchedJobEvent> get events => _events.stream;
  final Completer<void> _stop = Completer<void>();
  final Map<int, Set<String>> _avoid = {};
  final List<SchedUnit> _pending = [];
  bool _busy = false;
  @override
  void more(List<SchedUnit> units, {Map<int, String> avoid = const {}}) {
    avoid.forEach((int i, String n) => (_avoid[i] ??= <String>{}).add(n));
    _pending.addAll(units);
    if (!_busy && _pending.isNotEmpty && !_stop.isCompleted) {
      _busy = true;
      unawaited(_run());
    }
  }

  Future<void> _run() async {
    final Directory tmp = Directory.systemTemp.createTempSync('fushi-submit-');
    final CloudBox box = CloudBox(
      repo: '${tmp.path}/box.git',
      remote: mailbox.box,
      scratch: tmp,
    );
    try {
      while (!_stop.isCompleted && _pending.isNotEmpty) {
        final List<SchedUnit> units = _pending.toList();
        _pending.clear();
        final Set<String> allowed = nodes.difference({
          for (final SchedUnit u in units) ...?_avoid[u.id],
        });
        if (allowed.isEmpty) {
          _events.add(
            SchedUnplaceable(
              units: [for (final u in units) u.id],
              why: 'no other shared node',
            ),
          );
          continue;
        }
        await _round(box, units, allowed);
      }
      if (!_stop.isCompleted) _events.add(const SchedJobDone());
    } on Object catch (e) {
      if (!_stop.isCompleted) {
        _events.add(SchedJobEnded(SchedFailed('shared scheduler: $e')));
      }
    } finally {
      _busy = false;
      await box.close();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    }
  }

  Future<void> _round(
    CloudBox box,
    List<SchedUnit> units,
    Set<String> allowed,
  ) async {
    final SchedSnapshot source = request.snapshot!;
    final String token = schedCloudId();
    final String prefix = 'claude/cloud-${mailbox.desk}-job-$token';
    final String result = '$prefix-result';
    final String payload = jsonEncode(<String, Object?>{
      'version': 1,
      'work': request.work.toJson(),
      'tree': source.tree,
      'units': units.map(schedUnitToJson).toList(),
      'nodes': allowed.toList(),
      'flutter': request.flutterVersion,
      'cap': request.localCapMb,
      'wait': request.waitMax?.inMilliseconds,
      'max': request.maxRun?.inMilliseconds,
    });
    final String blob = (await box.git(
      ['hash-object', '-w', '--stdin'],
      at: source.repoRoot,
      input: payload,
    )).trim();
    final String tree = (await box.git(
      ['mktree'],
      at: source.repoRoot,
      input:
          '100644 blob $blob\tjob.json\n040000 tree ${source.tree}\tsource\n',
    )).trim();
    final int now = DateTime.now().millisecondsSinceEpoch;
    final String branch = '$prefix-$now';
    _events.add(SchedNote('Sending $token to the shared scheduler'));
    await box.publishTree(
      branch,
      tree,
      at: source.repoRoot,
      expect: '',
      within: _admit,
      stop: _stop.future,
    );
    bool finished = false;
    try {
      final Stopwatch elapsed = Stopwatch()..start();
      String? seen;
      while (!_stop.isCompleted) {
        final String? tip = (await box.tips())[result];
        if (tip != null && tip != seen) {
          final Map<String, String> files = await box.fetch(result);
          seen = tip;
          if (files['result.json'] case final String oid) {
            final _Json answer = jsonDecode(await box.read(oid)) as _Json;
            if (answer['tree'] != tree) {
              throw const FormatException('unexpected job result');
            }
            finished = true;
            if (answer['error'] case final String why) throw SchedFailed(why);
            final returned = <int>{};
            for (final Object? event in answer['events']! as List<Object?>) {
              if (_stop.isCompleted) return;
              final e = _decode(event! as _Json);
              if (e is SchedUnplaceable && local != null) {
                _events.add(
                  SchedNote('Shared scheduler returned work: ${e.why}'),
                );
                returned.addAll(e.units);
                continue;
              }
              _events.add(e);
              await Future<void>.value();
            }
            await _returned(
              units.where((u) => returned.contains(u.id)).toList(),
            );
            return;
          }
          _events.add(const SchedNote('Shared scheduler accepted the job'));
        }
        if (elapsed.elapsed > (seen == null ? _admit : _limit + _admit)) {
          throw const SchedFailed('owner did not respond in time');
        }
        await Future.any<void>([_stop.future, Future<void>.delayed(poll)]);
      }
    } finally {
      if (!finished) await box.publish('$prefix-stop', const {});
    }
  }

  @override
  void cancel() {
    if (!_stop.isCompleted) {
      _stop.complete();
      _here?.cancel();
      unawaited(_events.close());
    }
  }

  @override
  void localDone(
    String task, {
    int? exitCode,
    Duration? ran,
    int? peakMb,
    String? infra,
  }) => _here?.localDone(
    task,
    exitCode: exitCode,
    ran: ran,
    peakMb: peakMb,
    infra: infra,
  );

  // Only units explicitly returned without a placement can fall back. A
  // lost answer is ambiguous and must never cause duplicate execution.
  Future<void> _returned(List<SchedUnit> units) async {
    if (units.isEmpty || _stop.isCompleted) return;
    final r = request;
    final SchedJobHandle here = _here = local!.submit(
      SchedJobRequest(
        kind: r.kind,
        label: r.label,
        cwd: r.cwd,
        worktreeRoot: r.worktreeRoot,
        units: units,
        work: r.work,
        localBookMb: r.localBookMb,
        localBookMeasured: r.localBookMeasured,
        localCapMb: r.localCapMb,
        light: r.light,
        worktreeExclusive: r.worktreeExclusive,
        waitMax: r.waitMax,
        maxRun: r.maxRun,
        nodes: const {kSchedLocalNode},
      ),
    );
    try {
      await for (final e in here.events) {
        if (_stop.isCompleted || e is SchedJobDone) return;
        if (e is SchedJobEnded) throw e.reason;
        _events.add(e);
      }
      if (!_stop.isCompleted) {
        throw const SchedFailed('session scheduler disconnected');
      }
    } finally {
      here.cancel();
      _here = null;
    }
  }
}

SchedJobEvent _decode(_Json j) {
  List<int> units() => (j['units']! as List<Object?>).cast<int>();
  String task() => j['task']! as String;
  String node() => j['node']! as String;
  String why() => j['why']! as String;
  return switch (j['t']) {
    'start' => SchedRemoteStarted(
      task: task(),
      node: node(),
      slot: j['slot']! as int,
      units: units(),
    ),
    'line' => SchedRemoteLine(task(), j['line']! as String),
    'done' => SchedRemoteDone(
      task: task(),
      node: node(),
      exitCode: j['code']! as int,
      ran: Duration(milliseconds: j['ms']! as int),
    ),
    'lost' => SchedRemoteLost(task: task(), node: node(), why: why()),
    'no' => SchedUnplaceable(
      units: units(),
      why: why(),
      noNode: j['none'] == true,
      stalled: j['stalled'] == true,
    ),
    _ => throw const FormatException('unknown shared job event'),
  };
}

/// Owner side. One poll serves all desks; each accepted job gets its own
/// scheduler connection, so a long run never serializes other submissions.
class SessionQueue {
  SessionQueue(this.box, this.connect, this.log);
  final CloudBox box;
  final Future<SchedClient> Function() connect;
  final void Function(String) log;
  final Map<String, Completer<void>> _active = {};
  bool get busy => _active.isNotEmpty;
  static final RegExp _request = RegExp(
    r'^(claude/cloud-d\d{8}x[0-9a-f]{8}-job-[0-9a-f]{16})-(\d{13})$',
  );

  void poll(Map<String, String> refs) {
    for (final MapEntry<String, Completer<void>> e in _active.entries) {
      if (refs.containsKey('${e.key}-stop') && !e.value.isCompleted) {
        e.value.complete();
      }
    }
    final int now = DateTime.now().millisecondsSinceEpoch;
    // Bound simultaneous fetches of full source trees on the owner. The
    // scheduler alone assigns machines and decides how many batches run.
    for (final MapEntry<String, String> ref in refs.entries) {
      if (_active.length >=
          kCloudMachinesMost * SchedCloudProvider.values.length) {
        break;
      }
      final RegExpMatch? m = _request.firstMatch(ref.key);
      if (m == null) continue;
      final String prefix = m[1]!;
      final int age = now - int.parse(m[2]!);
      if (age < -30000 ||
          age > _admit.inMilliseconds ||
          _active.containsKey(prefix) ||
          refs.containsKey('$prefix-result') ||
          refs.containsKey('$prefix-stop')) {
        continue;
      }
      final Completer<void> stop = _active[prefix] = Completer<void>();
      unawaited(
        _serve(prefix, ref, stop.future)
            .catchError((Object e) {
              log('shared scheduler $prefix: $e');
            })
            .whenComplete(() {
              _active.remove(prefix);
            }),
      );
    }
  }

  Future<void> _serve(
    String prefix,
    MapEntry<String, String> ref,
    Future<void> stop,
  ) async {
    final String result = '$prefix-result';
    // A compare-and-swap claim precedes submission. Crashes cannot replay a
    // job; a new owner never resumes an ambiguous submission.
    await box.publish(result, {
      'accepted': await box.store(ref.value),
    }, expect: '');
    final Directory tmp = box.scratch.createTempSync('job-');
    final CloudBox stage = CloudBox(
      repo: '${tmp.path}/input.git',
      remote: box.remote,
      scratch: tmp,
    );
    String? tree;
    final _Json answer = {};
    SchedClient? client;
    try {
      await stage.git(
        [
          'fetch',
          '--no-tags',
          '--depth=1',
          '--quiet',
          box.remote,
          'refs/heads/${ref.key}',
        ],
        stop: stop,
        within: _admit,
      );
      Future<String> rev(String name) async =>
          (await stage.git(['rev-parse', '--verify', name])).trim();
      if (await rev('FETCH_HEAD') != ref.value) {
        throw const FormatException('request moved');
      }
      tree = await rev('FETCH_HEAD^{tree}');
      final String source = await rev('FETCH_HEAD:source');
      final String blob = await rev('FETCH_HEAD:job.json');
      if (int.parse((await stage.git(['cat-file', '-s', blob])).trim()) >
          4194304) {
        throw const FormatException('job too large');
      }
      final _Json j = jsonDecode(await stage.read(blob)) as _Json;
      if (j['version'] != 1 || j['tree'] != source) {
        throw const FormatException('wrong source or protocol');
      }
      final String commit = (await stage.git([
        'commit-tree',
        source,
      ], input: 'Fushi session\n')).trim();
      final SchedJobRequest job = sessionRequest(
        j,
        SchedSnapshot(
          repoRoot: stage.repo,
          commit: commit,
          base: commit,
          tree: source,
        ),
      );
      client = await connect();
      log('shared scheduler $prefix admitted');
      if (job.kind == SchedJobKind.native &&
          (await client.placeable(
            SchedPlaceableRequest(
              kind: job.kind,
              works: [job.work],
              capMb: job.localCapMb,
              flutterVersion: job.flutterVersion,
              nodes: job.nodes,
            ),
          )).single.isEmpty) {
        answer['events'] = [
          {
            't': 'no',
            'units': [for (final u in job.units) u.id],
            'why': 'no free native cloud slot',
          },
        ];
      } else {
        answer['events'] = await _collect(client.submit(job), stop);
      }
    } on Object catch (e) {
      answer['error'] = '$e';
    } finally {
      try {
        await client?.close();
        await stage.close();
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      } on Object catch (e) {
        log('shared scheduler cleanup $prefix: $e');
      }
    }
    answer['tree'] = tree;
    await box.publish(result, {
      'result.json': await box.store(jsonEncode(answer)),
    });
  }
}

SchedJobRequest sessionRequest(_Json j, SchedSnapshot source) {
  final SchedWork work = SchedWork.fromJson(j['work']! as _Json);
  final SchedJobKind kind = switch (work) {
    SchedTestWork() => work.itest ? SchedJobKind.itest : SchedJobKind.test,
    SchedAnalyzeWork() => SchedJobKind.analyze,
    SchedBuildWork() => SchedJobKind.build,
    SchedNativeWork() => SchedJobKind.native,
    SchedGuestWork() => throw const FormatException(
      'guest snapshot not authorized',
    ),
  };
  final List<SchedUnit> units = [
    for (final Object? u in j['units']! as List<Object?>)
      schedUnitFromJson(u! as _Json),
  ];
  final Set<String> nodes = (j['nodes']! as List<Object?>)
      .cast<String>()
      .toSet();
  if (nodes.isEmpty ||
      !_cloud.containsAll(nodes) ||
      units.isEmpty ||
      units.length > 20000 ||
      units.map((u) => u.id).toSet().length != units.length ||
      units.any((u) => u.id < 0 || u.weightMs < 0 || u.weightMs > 86400000)) {
    throw const FormatException('invalid cloud placement');
  }
  Duration bounded(String field) => Duration(
    milliseconds: ((j[field] as int?) ?? _limit.inMilliseconds).clamp(
      1,
      _limit.inMilliseconds,
    ),
  );
  return SchedJobRequest(
    kind: kind,
    label: 'session ${kind.name}',
    cwd: source.repoRoot,
    worktreeRoot: null,
    units: units,
    work: work,
    localBookMb: 0,
    localCapMb: (j['cap']! as int).clamp(1, 65536),
    localAllowed: false,
    snapshot: source,
    flutterVersion: j['flutter'] as String?,
    prepareKey: 'tree:${source.tree}',
    nodes: nodes,
    worktreeExclusive: false,
    waitMax: bounded('wait'),
    maxRun: bounded('max'),
  );
}

Future<List<_Json>> _collect(SchedJobHandle job, Future<void> stop) async {
  final List<_Json> events = [];
  final Completer<void> done = Completer<void>();
  int size = 0;
  final sub = job.events.listen(
    (SchedJobEvent e) {
      if (done.isCompleted) return;
      switch (e) {
        case SchedQueued() || SchedNote():
          return;
        case SchedRemoteStarted():
          events.add({
            't': 'start',
            'task': e.task,
            'node': e.node,
            'slot': e.slot,
            'units': e.units,
          });
        case SchedRemoteLine():
          events.add({'t': 'line', 'task': e.task, 'line': e.line});
          size += e.line.length;
        case SchedRemoteDone():
          events.add({
            't': 'done',
            'task': e.task,
            'node': e.node,
            'code': e.exitCode,
            'ms': e.ran.inMilliseconds,
          });
        case SchedRemoteLost():
          events.add({
            't': 'lost',
            'task': e.task,
            'node': e.node,
            'why': e.why,
          });
        case SchedUnplaceable():
          events.add({
            't': 'no',
            'units': e.units,
            'why': e.why,
            'none': e.noNode,
            'stalled': e.stalled,
          });
        case SchedJobDone():
          done.complete();
          return;
        case SchedJobEnded():
          done.completeError(e.reason);
          return;
        case SchedRunLocal() || SchedCancelLocal():
          done.completeError(const SchedFailed('refused local execution'));
          return;
      }
      if (size > 16000000 || events.length > 200000) {
        done.completeError(const SchedFailed('session output limit exceeded'));
      }
    },
    onError: (Object e) {
      if (!done.isCompleted) done.completeError(e);
    },
    onDone: () {
      if (!done.isCompleted) {
        done.completeError(const SchedFailed('scheduler disconnected'));
      }
    },
  );
  try {
    await Future.any<void>([
      done.future,
      stop.then<void>((_) => throw const SchedFailed('cancelled')),
    ]).timeout(_limit);
    return events;
  } finally {
    job.cancel();
    await sub.cancel();
  }
}
