import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_launch.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/test_flow/heavy_job.dart' show heavyStateDir;

/// Only the released scheduler runs as the machine's shared daemon
/// (sched_launch.dart schedScope). 2026-12-02: any branch with a higher
/// generation took the shared daemon over, so the machine kept switching to
/// unreviewed code and two pull requests raced for generation numbers.
void main() {
  const Map<String, String> home = <String, String>{
    'LOCALAPPDATA': r'C:\L',
    'HOME': '/home/u',
  };
  // Where this platform has it (heavy_job.dart): the rule is the same on all.
  final String heavy = heavyStateDir(home).path;

  SchedScope scope({
    Map<String, String> env = home,
    String? toolDir = r'D:\wt\fushi\tool',
    SchedReleased? released,
    SchedReleased? deployed,
    String mine = 'h-mine',
  }) => schedScope(
    environment: env,
    toolDir: toolDir,
    released: (String _) => <SchedReleasedSource>[
      if (released != null) (record: released, toolDir: toolDir),
      if (deployed != null) (record: deployed, toolDir: '/deployed'),
    ],
    behaviourHash: (String _) => mine,
  );

  test('the released scheduler (generation and behaviour as origin/develop '
      'records) uses the shared daemon', () {
    final SchedScope s = scope(
      released: (generation: kSchedGeneration, behaviourHash: 'h-mine'),
    );
    expect((s.shared, s.leads), (true, true));
    expect(s.stateDir.path, '$heavy/sched');
    expect(s.heavyDir.path, heavy);
  });

  test('any other build gets a private daemon of its checkout, beside the '
      'shared one: its own state, the machine\'s capacity files', () {
    for (final SchedReleased? rel in <SchedReleased?>[
      (generation: kSchedGeneration, behaviourHash: 'h-develop'),
      (generation: kSchedGeneration - 1, behaviourHash: 'h-mine'),
      (generation: kSchedGeneration + 1, behaviourHash: 'h-other'),
      null,
    ]) {
      final SchedScope s = scope(released: rel);
      expect(s.shared, isFalse, reason: '$rel');
      expect(s.stateDir.path, startsWith('$heavy/sched-dev/'));
      expect(s.heavyDir.path, heavy, reason: 'one budget for the machine');
      expect(s.why, contains('private scheduler'));
    }
    final String a = scope().stateDir.path;
    expect(
      scope(toolDir: r'd:/WT/fushi/tool').stateDir.path,
      a,
      reason: 'one checkout spelled two ways is one private daemon',
    );
    expect(
      scope(toolDir: r'D:\wt2\fushi\tool').stateDir.path,
      isNot(a),
      reason: 'each checkout its own',
    );
  });

  test(
    'to ask for the shared scheduler makes no unreleased one the machine\'s: '
    'not a newer one, not another one of the same generation, not one that '
    'nothing vouches for (BUG-6968)',
    () {
      const Map<String, String> asks = <String, String>{
        ...home,
        kSchedScopeEnv: 'shared',
      };
      for (final SchedReleased? rel in <SchedReleased?>[
        (generation: kSchedGeneration - 1, behaviourHash: 'h-develop'),
        (generation: kSchedGeneration, behaviourHash: 'h-develop'),
        null,
      ]) {
        final SchedScope s = scope(env: asks, released: rel);
        expect((s.shared, s.leads), (false, false), reason: '$rel');
        expect(s.stateDir.path, startsWith('$heavy/sched-dev/'));
        expect(s.why, contains('$kSchedScopeEnv=shared lets only that one'));
      }
      // The released one, and one behind it: as a client of it only.
      expect(
        scope(
          env: asks,
          released: (generation: kSchedGeneration, behaviourHash: 'h-mine'),
        ).leads,
        isTrue,
      );
      final SchedScope behind = scope(
        env: asks,
        released: (
          generation: kSchedGeneration + 1,
          behaviourHash: 'h-develop',
        ),
      );
      expect((behind.shared, behind.leads), (true, false));
    },
  );

  test('what is released is what the checkout or the deployed copy shows, '
      'whichever is newer (BUG-6968)', () {
    const SchedReleased mine = (
      generation: kSchedGeneration,
      behaviourHash: 'h-mine',
    );
    const SchedReleased newer = (
      generation: kSchedGeneration + 1,
      behaviourHash: 'h-new',
    );
    SchedScope s = scope(deployed: mine);
    expect((s.shared, s.leads), (true, true), reason: 'no ref of its own');
    // Released once, by a ref that was not fetched since: it does not put the
    // machine back, and is served as the older client it is.
    s = scope(released: mine, deployed: newer);
    expect((s.shared, s.leads), (true, false));
    expect(s.why, contains('followed by generation ${newer.generation}'));
    s = scope(released: newer, deployed: mine);
    expect((s.shared, s.leads), (true, false));
    s = scope(
      released: const (
        generation: kSchedGeneration - 1,
        behaviourHash: 'h-mine',
      ),
      deployed: const (
        generation: kSchedGeneration - 1,
        behaviourHash: 'h-mine',
      ),
    );
    expect(s.shared, isFalse, reason: 'newer than everything released');
  });

  test('endpoint.json says whether its daemon is released; nothing means no '
      '(BUG-6968)', () {
    final Directory tmp = Directory.systemTemp.createTempSync('sched_ep');
    addTearDown(() => tmp.deleteSync(recursive: true));
    for (final bool released in <bool>[true, false]) {
      SchedEndpoint(
        port: 1,
        pid: 2,
        proto: kSchedProtocol,
        generation: kSchedGeneration,
        token: 't',
        hash: 'h',
        released: released,
      ).write(tmp);
      expect(SchedEndpoint.read(tmp)!.released, released);
      expect(
        File('${tmp.path}/endpoint.json').readAsStringSync(),
        released ? contains('"released":true') : isNot(contains('released')),
      );
    }
  });

  test('overrides: FUSHI_SCHED_SCOPE, and a FUSHI_HEAVY_DIR of its own (a '
      'test\'s isolated state) stays as it was', () {
    const SchedReleased released = (
      generation: kSchedGeneration,
      behaviourHash: 'h-mine',
    );
    expect(
      scope(
        env: <String, String>{...home, kSchedScopeEnv: 'private'},
        released: released,
      ).shared,
      isFalse,
    );
    final SchedScope isolated = scope(
      env: <String, String>{...home, 'FUSHI_HEAVY_DIR': '/tmp/t1'},
    );
    expect((isolated.shared, isolated.leads), (true, true));
    expect(isolated.stateDir.path, '/tmp/t1/sched');
    // The machine's own by its name is no state of its own.
    for (final String same in <String>[heavy, '$heavy/', '$heavy/x/..']) {
      expect(
        scope(env: <String, String>{...home, 'FUSHI_HEAVY_DIR': same}).shared,
        isFalse,
        reason: same,
      );
    }
    final SchedScope nothing = scope(toolDir: null);
    expect((nothing.shared, nothing.leads), (true, false));
  });

  test('a private daemon is told the machine\'s capacity directory, a '
      'short idle exit, and that it gives other machines no work', () {
    final List<String> args = schedServeArgs(
      stateDir: Directory('/s/sched-dev/k'),
      hash: 'h',
      resources: Directory('/r'),
      environment: const <String, String>{},
      heavyDir: Directory('/s'),
      idleExit: kSchedPrivateIdleExit,
      private: true,
    );
    expect(args, isNot(contains('--released')));
    expect(args, contains(startsWith('--heavy=')));
    expect(args, contains('--idle-exit-s=${kSchedPrivateIdleExit.inSeconds}'));
    expect(args, contains('--private'));
    expect(
      schedServeArgs(
        stateDir: Directory('/s/sched'),
        hash: 'h',
        resources: Directory('/r'),
        environment: const <String, String>{},
      ),
      isNot(contains('--private')),
    );
  });

  test('a package config copied out of the checkout names its packages by '
      'absolute path (the released scheduler is exported and started from '
      'there)', () {
    final Directory tmp = Directory.systemTemp.createTempSync('sched_pkg');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final File config = File('${tmp.path}/.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'configVersion': 2,
          'packages': <Object?>[
            <String, Object?>{
              'name': 'local',
              'rootUri': '../packages/local',
              'packageUri': 'lib/',
            },
            <String, Object?>{
              'name': 'hosted',
              'rootUri': 'file:///C:/pub/hosted-1.0.0',
              'packageUri': 'lib/',
            },
          ],
        }),
      );
    Directory('${tmp.path}/fushi/tool').createSync(recursive: true);
    expect(
      schedPackageConfigOf('${tmp.path}/fushi/tool').absolute.path,
      config.absolute.path,
    );
    final Map<String, Object?> out =
        jsonDecode(schedAbsolutePackageConfig(config)) as Map<String, Object?>;
    final List<Object?> packages = out['packages']! as List<Object?>;
    expect(
      (packages.first! as Map<String, Object?>)['rootUri'],
      config.absolute.parent.uri.resolve('../packages/local').toString(),
    );
    expect(
      (packages.last! as Map<String, Object?>)['rootUri'],
      'file:///C:/pub/hosted-1.0.0',
    );
  });

  test('sched_generation.json as origin/develop has it', () {
    expect(
      schedParseGenerationRecord(
        '{\n  "generation": 23,\n  "behaviourHash": "abc"\n}\n',
      ),
      (generation: 23, behaviourHash: 'abc'),
    );
    expect(schedParseGenerationRecord('not json'), isNull);
    expect(schedParseGenerationRecord('{"generation": "x"}'), isNull);
  });
}
