// tests-for-changes: .github/workflows/main.yml
// tests-for-changes: tool/cloud_units/*
// tests-for-changes: tool/cloud_worker/*
// tests-for-changes: .github/actions/host-test-libs/action.yml
//
// Full-suite shards on cloud machines (tool/cloud_units.dart): which
// units each machine runs, whose code it runs, and that it runs what the
// hosted shard runs.

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/cloud_units.dart';
import '../../tool/test_flow/ci_workflows.dart';

void main() {
  CloudUnitsOptions parse(String args) =>
      CloudUnitsOptions.parse(args.split(' '));

  test('the lanes of one start cover the suite exactly once', () {
    for (int machines = 1; machines <= 12; machines++) {
      final List<int> all = <int>[
        for (int k = 0; k < machines; k++)
          ...parse('--pr=1 --lane=$k/$machines').unitsOf(9),
      ]..sort();
      expect(all, <int>[0, 1, 2, 3, 4, 5, 6, 7, 8], reason: '$machines');
    }
  });

  test('named units, each once, and only ones there are', () {
    expect(parse('--ref=develop --units=5,3,5').unitsOf(9), <int>[5, 3]);
    expect(
      () => parse('--ref=develop --units=9').unitsOf(9),
      throwsFormatException,
    );
  });

  test('the command line takes only what it knows', () {
    final CloudUnitsOptions o = parse('--ref=integ/batch4-1223 --lane=1/3');
    expect(
      (o.pr, o.ref, o.lane),
      (null, 'integ/batch4-1223', (index: 1, total: 3)),
    );
    for (final String bad in <String>[
      '',
      '--pr=1',
      '--lane=0/1',
      '--pr=0 --lane=0/1',
      '--pr=1;id --lane=0/1',
      '--pr=1 --pr=2 --lane=0/1',
      '--pr=1 --ref=develop --lane=0/1',
      '--pr=1 --lane=3/3',
      '--pr=1 --lane=0/1 --units=3',
      '--pr=1 --units=3,',
      r'--ref=$(id) --lane=0/1',
      '--ref=--upload-pack=x --lane=0/1',
      '--pr=1 --lane=0/1 --push',
    ]) {
      expect(() => parse(bad), throwsFormatException, reason: bad);
    }
  });

  group('whose code runs', () {
    Map<String, dynamic> pull({
      String head = 'hajisensai/fushi',
      String base = 'develop',
      String state = 'open',
      String author = 'hajisensai',
      List<String> labels = const <String>[],
    }) => <String, dynamic>{
      'state': state,
      'user': <String, dynamic>{'login': author},
      'labels': <dynamic>[
        for (final String l in labels) <String, dynamic>{'name': l},
      ],
      'head': <String, dynamic>{
        'repo': <String, dynamic>{'full_name': head},
      },
      'base': <String, dynamic>{'ref': base},
    };
    String? refusal(Map<String, dynamic> p) => cloudUnitsRefusal(
      p,
      repo: 'hajisensai/Fushi',
      allowlist: <String>['hajisensai', 'W1ght'],
    );

    test('an allowed author\'s branch in this repository', () {
      expect(refusal(pull()), isNull);
      expect(
        refusal(pull(author: 'x', labels: <String>['merge-approved'])),
        isNull,
      );
      expect(refusal(pull(author: 'x')), isNotNull);
      expect(refusal(pull(state: 'closed')), isNotNull);
      expect(refusal(pull(base: 'main')), isNotNull);
    });

    test('never a fork, whatever else is true of it', () {
      for (final String author in <String>['hajisensai', 'W1ght', 'x']) {
        expect(
          refusal(
            pull(
              head: 'x/fushi',
              author: author,
              labels: <String>['merge-approved'],
            ),
          ),
          contains('head branch'),
        );
      }
      // A deleted fork has no head repository.
      final Map<String, dynamic> gone = pull();
      (gone['head'] as Map<String, dynamic>)['repo'] = null;
      expect(refusal(gone), contains('head branch'));
    });
  });

  group('cloud environment paths', () {
    test('the setup cache uses the current user on non-root images', () {
      final ProcessResult result = Process.runSync(_bash(), <String>[
        '-ec',
        r'''
unset FUSHI_CLOUD_BASE FUSHI_CLOUD_FLUTTER FUSHI_CLOUD_PACKAGES
export XDG_CACHE_HOME="$HOME/test cache"
. ../tool/cloud_units/env.sh
if (( EUID == 0 )); then
  base=/opt/fushi-cloud
else
  base="$XDG_CACHE_HOME/fushi-cloud"
fi
test "$FUSHI_CLOUD_BASE" = "$base"
test "$FUSHI_CLOUD_FLUTTER" = "$base/flutter"
test "$FUSHI_CLOUD_PACKAGES" = "$base/seed/.dart_tool/package_config.json"
''',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    });

    test('worker starts from a cached SDK without touching system paths', () {
      final Directory tmp = Directory.systemTemp.createTempSync('cloud cache ');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final ProcessResult result = Process.runSync(_bash(), <String>[
        '-ec',
        r'''
unset FUSHI_CLOUD_FLUTTER FUSHI_CLOUD_PACKAGES CHROME_PATH
export FUSHI_CLOUD_BASE="$(cd "$1" && pwd)"
cd "$FUSHI_CLOUD_BASE"
mkdir -p bin flutter/bin seed/.dart_tool
touch seed/.dart_tool/package_config.json
for tool in gcc-14 g++-14 cmake ninja google-chrome; do
  printf '#!/bin/sh\nexit 0\n' > "bin/$tool"
done
cat > flutter/bin/dart <<'DART'
#!/usr/bin/env bash
set -eu
test "$1" = "--packages=$FUSHI_CLOUD_BASE/seed/.dart_tool/package_config.json"
test "${2##*/}" = cloud_worker.dart
test "$CHROME_PATH" = "$FUSHI_CLOUD_BASE/bin/google-chrome"
test "$(command -v dart)" = "$FUSHI_CLOUD_BASE/flutter/bin/dart"
echo cloud-worker-started
DART
chmod +x bin/* flutter/bin/dart
cd - >/dev/null
bash ../tool/cloud_worker/start.sh work
''',
        '-',
        tmp.path.replaceAll(r'\', '/'),
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect('${result.stdout}'.trim(), 'cloud-worker-started');
    });
  });

  // BUG-6424: only the full-suite way installed it, so every job the
  // scheduler sent to a cloud machine failed at the dictionary engine.
  group('the C++ toolchain', () {
    const String script = '../tool/cloud_units/toolchain.sh';

    test('every way to build on a cloud machine installs it, by the one '
        'script', () {
      for (final String user in <String>[
        '../tool/cloud_units/setup.sh',
        '../tool/cloud_units/prepare.sh',
        '../tool/cloud_worker/start.sh',
      ]) {
        final String text = File(user).readAsStringSync();
        expect(
          text,
          matches(RegExp(r'^ *bash "\$\S+/toolchain\.sh"', multiLine: true)),
          reason: user,
        );
        expect(text, isNot(contains('g++-14')), reason: user);
      }
    });

    test('it is the hosted one', () {
      Set<String> packages(String path) =>
          RegExp(r'apt-get install (.*gcc-14.*)')
              .firstMatch(File(path).readAsStringSync())!
              .group(1)!
              .split(' ')
              .where((String w) => !w.startsWith('-') && !w.contains('/'))
              .where((String w) => w != '>')
              .toSet();
      expect(
        packages(script),
        packages('../.github/actions/host-test-libs/action.yml'),
      );
    });

    test('it installs where a tool is missing, and only there', () {
      final Directory tmp = Directory.systemTemp.createTempSync('toolchain');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final File log = File('${tmp.path}/apt.log');
      void tool(String name, String body) {
        final File f = File('${tmp.path}/$name')
          ..writeAsStringSync('#!/bin/sh\n$body\n');
        if (!Platform.isWindows) {
          Process.runSync('chmod', <String>['+x', f.path]);
        }
      }

      List<String> run() {
        if (log.existsSync()) log.deleteSync();
        final ProcessResult r = Process.runSync(
          _bash(),
          <String>[
            '-c',
            r'unset FUSHI_CLOUD_BASE; PATH=$(cd "$1" && pwd); export PATH; . "$2"',
            '-',
            tmp.path.replaceAll(r'\', '/'),
            File(script).absolute.path.replaceAll(r'\', '/'),
          ],
          environment: <String, String>{
            'APT_LOG': log.path.replaceAll(r'\', '/'),
          },
        );
        expect(r.exitCode, 0, reason: '${r.stderr}');
        return log.existsSync() ? log.readAsLinesSync() : <String>[];
      }

      tool('apt-get', r'echo "$1" >> "$APT_LOG"');
      for (final String t in <String>['gcc-14', 'cmake', 'ninja']) {
        tool(t, ':');
      }
      expect(run(), <String>['update', 'install'], reason: 'no g++-14');
      tool('g++-14', ':');
      expect(run(), isEmpty);
    });
  });

  test('a cloud machine runs the very command of the hosted shard', () {
    final CiJob job = parseCiWorkflow(
      'main.yml',
      File('../.github/workflows/main.yml').readAsStringSync(),
    ).jobs.singleWhere((CiJob j) => j.id == 'unit-tests');
    final String line = job.sequence
        .singleWhere((CiStep s) => s.id == 'tests')
        .script
        .singleWhere((String l) => l.contains('flutter_test_failures.dart'))
        .trim();
    final String here = cloudUnitCommand(index: 1, total: 9)
        .join(' ')
        .replaceFirst(
          '--file-shard=1/9',
          r'--file-shard=${{ matrix.shard }}/${{ strategy.job-total }}',
        )
        .replaceFirst(
          '--max-suites-per-run=$kCloudSuitesPerRun',
          '--max-suites-per-run=400',
        );
    // The hosted run balances by the newest measured table, a cloud machine
    // by the checked-in one, and a cloud machine takes smaller batches: which
    // files a unit holds differs, how they run does not.
    expect(
      line,
      'dart $here '
      r'--suite-timings="$RUNNER_TEMP/suite-timings/suite_timings.json"',
    );
  });
}

/// Git Bash on Windows (never the WSL `bash.exe` System32 may put first),
/// `bash` elsewhere.
String _bash() {
  if (!Platform.isWindows) return 'bash';
  final String exec =
      '${Process.runSync('git', <String>['--exec-path']).stdout}'.trim();
  // <Git>/mingw64/libexec/git-core -> <Git>/bin/bash.exe
  final String root = File(exec).parent.parent.parent.path;
  return '$root/bin/bash.exe';
}
