// What heavy.dart and dist_test.dart work out of the whole repository before
// they queue, done in a process that ends: the import graph of thousands of files and the file
// list of the tree are 130 MB, a Dart heap gives none of it back, and the
// client then waits with it for as long as the queue is (BUG-7006).
//
// Only the compiled client does it aside (light_client.dart): from source
// another process would compile all of heavy.dart again, and that one weighs
// 300 MB whatever it does.
import 'dart:convert';
import 'dart:io';

import '../sched/sched_dist_job.dart'
    show planSchedTest, SchedPlanError, SchedTestJobSpec, SchedTestPlan;
import 'dist_plan.dart' show DistPlatform, DistUnit;
import 'heavy_test_closure.dart' show testClosureFiles;
import 'self_program.dart' show kLightClient, selfCommand;
import 'step_processes.dart' show inStepProcesses, StepProcesses;
import 'suite_inputs.dart' show SuiteInputs, renewStaleBundle;
import 'suite_results.dart' show SuiteMemory, SuiteRecall, SuiteResultStore;

/// The first argument of such a process.
const String kHeavyAside = '--aside';

/// [testClosureFiles] of the current directory.
int? closureFilesAside(List<String> targets, {required File edgeCache}) {
  if (!kLightClient) {
    return testClosureFiles(
      Directory.current.path,
      targets,
      edgeCache: edgeCache,
    );
  }
  final List<String> self = selfCommand();
  final ProcessResult r = Process.runSync(self.first, <String>[
    ...self.skip(1),
    kHeavyAside,
    'closure',
    edgeCache.path,
    ...targets,
  ], stdoutEncoding: utf8);
  if (r.exitCode != 0) {
    throw ProcessException('heavy', const <String>['closure'], '${r.stderr}');
  }
  return int.tryParse('${r.stdout}'.trim());
}

/// What [store] has of [units] on [tree], the working tree of [root], as a
/// memory for the run that follows; null: [root] cannot be asked. Should that
/// run be here, it does not start on a bundle of another tree
/// ([renewStaleBundle]).
Future<SuiteMemory?> recallAside({
  required String root,
  required String tree,
  required File edgeCache,
  required Directory store,
  required String package,
  required List<String> flutterArgs,
  required List<DistUnit> units,
  required void Function(String line) log,
}) async {
  final Map<String, String> env = Platform.environment;
  if (!kLightClient) {
    final SuiteInputs? inputs = await SuiteInputs.openCheckout(
      root,
      tree,
      edgeCache: edgeCache,
    );
    if (inputs == null) return null;
    renewStaleBundle(inputs, package);
    return SuiteMemory(
      inputs: inputs,
      store: SuiteResultStore(store),
      package: package,
      flutterArgs: flutterArgs,
      environment: env,
      log: log,
    )..lookUp(units);
  }
  final Object? told = await _aside('recall', <String, Object?>{
    'root': root,
    'tree': tree,
    'edges': edgeCache.path,
    'store': store.path,
    'package': package,
    'flutterArgs': flutterArgs,
    'units': <Object?>[for (final DistUnit u in units) _unitJson(u)],
  });
  if (told == null) return null;
  return SuiteMemory.recalled(
    SuiteRecall.fromJson(told as Map<String, Object?>),
    units: units,
    tree: tree,
    store: SuiteResultStore(store),
    package: package,
    flutterArgs: flutterArgs,
    environment: env,
    log: log,
  );
}

/// [planSchedTest]: it reads the suites and what they start, and the measured
/// time of every suite there is. Throws [SchedPlanError].
Future<SchedTestPlan> planTestAside(SchedTestJobSpec spec) async {
  if (!kLightClient) return planSchedTest(spec);
  final Map<String, Object?> told =
      (await _aside('plan', <String, Object?>{
            'root': spec.repoRoot,
            'package': spec.package,
            'paths': spec.paths,
            'flutterArgs': spec.flutterArgs,
            'coverage': spec.coverage,
            'itest': spec.itest,
          })
          as Map<String, Object?>?)!;
  if (told['error'] case final String why) throw SchedPlanError(why);
  return SchedTestPlan(
    units: _units(told['units']),
    weights: (told['weights']! as Map<String, Object?>).cast<String, int>(),
    excluded: _strings(told['excluded']),
    spawning: _strings(told['spawning']).toSet(),
  );
}

List<String> _strings(Object? l) =>
    (l! as List<Object?>).cast<String>().toList();

Map<String, Object?> _unitJson(DistUnit u) => <String, Object?>{
  'path': u.path,
  'weightMs': u.weightMs,
  'platform': u.platform?.name,
  'linuxToo': u.linuxToo,
  'capabilities': u.capabilities.toList(),
  'memHeavy': u.memHeavy,
  'guessed': u.guessed,
};

List<DistUnit> _units(Object? l) => <DistUnit>[
  for (final Map<String, Object?> u
      in (l! as List<Object?>).cast<Map<String, Object?>>())
    DistUnit(
      path: u['path']! as String,
      weightMs: u['weightMs']! as int,
      platform: switch (u['platform']) {
        final String name => DistPlatform.values.byName(name),
        _ => null,
      },
      linuxToo: u['linuxToo']! as bool,
      capabilities: _strings(u['capabilities']).toSet(),
      memHeavy: u['memHeavy']! as bool,
      guessed: u['guessed']! as bool,
    ),
];

/// Has another process of this program answer [asked]; both are JSON, on its
/// stdin and its stdout.
Future<Object?> _aside(String what, Map<String, Object?> asked) async {
  final List<String> self = selfCommand();
  final (int code, String out, String err) = await inStepProcesses((
    StepProcesses steps,
  ) async {
    final Process p = await steps.start(self.first, <String>[
      ...self.skip(1),
      kHeavyAside,
      what,
    ]);
    final Future<String> out = p.stdout.transform(utf8.decoder).join();
    final Future<String> err = p.stderr.transform(utf8.decoder).join();
    p.stdin.write(jsonEncode(asked));
    await p.stdin.close();
    return (await p.exitCode, await out, await err);
  });
  if (code != 0) throw ProcessException('heavy', <String>[what], err, code);
  return jsonDecode(out);
}

Future<Map<String, Object?>> _asked() async =>
    jsonDecode(await stdin.transform(utf8.decoder).join())
        as Map<String, Object?>;

/// This process is one of the above: [args] after [kHeavyAside].
Future<void> runHeavyAside(List<String> args) async {
  switch (args) {
    case ['closure', final String edges, ...final List<String> targets]:
      stdout.writeln(
        testClosureFiles(
          Directory.current.path,
          targets,
          edgeCache: File(edges),
        ),
      );
    case ['plan']:
      final Map<String, Object?> j = await _asked();
      try {
        final SchedTestPlan plan = planSchedTest(
          SchedTestJobSpec(
            repoRoot: j['root']! as String,
            package: j['package']! as String,
            paths: _strings(j['paths']),
            flutterArgs: _strings(j['flutterArgs']),
            coverage: j['coverage']! as bool,
            itest: j['itest']! as bool,
            // No part of a plan.
            localBookMb: 0,
            localCapMb: 0,
            label: '',
          ),
        );
        stdout.writeln(
          jsonEncode(<String, Object?>{
            'units': <Object?>[
              for (final DistUnit u in plan.units) _unitJson(u),
            ],
            'weights': plan.weights,
            'excluded': plan.excluded,
            'spawning': plan.spawning.toList(),
          }),
        );
      } on SchedPlanError catch (e) {
        stdout.writeln(jsonEncode(<String, Object?>{'error': e.message}));
      }
    case ['recall']:
      final Map<String, Object?> j = await _asked();
      final SuiteInputs? inputs = await SuiteInputs.openCheckout(
        j['root']! as String,
        j['tree']! as String,
        edgeCache: File(j['edges']! as String),
      );
      if (inputs == null) {
        stdout.writeln('null');
        break;
      }
      renewStaleBundle(inputs, j['package']! as String);
      final SuiteMemory memory = SuiteMemory(
        inputs: inputs,
        store: SuiteResultStore(Directory(j['store']! as String)),
        package: j['package']! as String,
        flutterArgs: _strings(j['flutterArgs']),
        environment: Platform.environment,
      );
      stdout.writeln(jsonEncode(memory.recall(_units(j['units'])).toJson()));
    default:
      throw ArgumentError.value(args, 'args');
  }
  await stdout.flush();
}
