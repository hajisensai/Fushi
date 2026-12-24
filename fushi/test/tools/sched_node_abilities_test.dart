// tests-for-changes: fushi/tool/dist_test/worker_slot.sh
// What a worker's session may do beyond the programs it has (BUG-6497): the
// probes asked for real -- in this session and in one that enforces
// RedirectionGuard, as wight-win's does -- and what a red batch's errors say
// of the node (tool/sched/sched_exes.dart).
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_exes.dart';
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/test_flow/dist_plan.dart';
import '../../tool/test_flow/git_bash.dart';
import '../helpers/redirection_guard.dart';

String _error(String text) => jsonEncode(<String, Object?>{
  'testID': 1,
  'error': text,
  'stackTrace': 'st',
  'isFailure': false,
  'type': 'error',
  'time': 5,
});

/// wight-win, 2026-12-25, as its JSON log has them.
const String _refused =
    "FileSystemException: Exists failed, path = 'D:\\t\\alias\\documents' "
    '(OS Error: 无法遍历该路径，因为它包含不受信任的装入点。, errno = 448)';
const String _noKey = "FileSystemException: CryptProtectData failed, path = ''";
const String _noPython =
    'Expected: <0>\n  Actual: <127>\nexit=127\nstdout=\n'
    'stderr=C:\\w\\tool\\publish_update_manifest.sh: line 171: python3: '
    'command not found\n';

Set<String> _lacks(
  List<String> lines, {
  DistPlatform on = DistPlatform.windows,
}) {
  final SchedNodeFaultScan s = SchedNodeFaultScan(on);
  lines.forEach(s.add);
  return s.lacks;
}

void main() {
  group('the errors of a red batch', () {
    test('every one the system refusing what the tests need: the node', () {
      expect(_lacks(<String>[_error(_refused)]), <String>{'dir-links'});
      expect(
        _lacks(<String>['{"type":"start"}', _error(_refused), _error(_noKey)]),
        <String>{'dir-links', 'dpapi'},
      );
      expect(_lacks(<String>[_error(_noPython)]), <String>{
        'python',
        'python3',
      });
      final SchedNodeFaultScan s = SchedNodeFaultScan(DistPlatform.windows)
        ..add(_error(_noPython));
      expect(s.said, contains('line 171: python3: command not found'));
    });

    test('one of a test\'s own beside them, or none at all: no evidence', () {
      expect(
        _lacks(<String>[
          _error(_refused),
          _error('Expected: true\n  Actual: <false>'),
        ]),
        isEmpty,
      );
      expect(_lacks(<String>['not json "error"', '{"type":"done"}']), isEmpty);
      expect(
        _lacks(<String>[
          jsonEncode(<String, String>{'type': 'print', 'message': _error('x')}),
        ]),
        isEmpty,
      );
    });

    test('what a platform cannot lack is a red of the code there', () {
      expect(
        _lacks(<String>[_error(_refused)], on: DistPlatform.macos),
        isEmpty,
      );
    });
  });

  test('an older daemon is not asked for what it cannot probe', () {
    final List<SchedUnit> units = <SchedUnit>[
      const SchedUnit(
        id: 1,
        path: 'a',
        weightMs: 7,
        platforms: <DistPlatform>{DistPlatform.windows},
        capabilities: <String>{'dir-links', 'python3', 'python'},
        memHeavy: true,
      ),
      const SchedUnit(id: 2, path: 'b', weightMs: 1),
    ];
    expect(
      schedUnitsKnownTo(units, 68).map(schedUnitToJson),
      <Map<String, Object?>>[
        <String, Object?>{
          ...schedUnitToJson(units[0]),
          'capabilities': <String>['python'],
        },
        schedUnitToJson(units[1]),
      ],
    );
    expect(schedUnitsKnownTo(units, kSchedGeneration), units);
  });

  group('the probes themselves', () {
    final String bash = resolveBash();
    final List<String> specs = <String>[
      for (final String s in schedExeProbeSpecs())
        if (!s.endsWith('=:chrome')) s,
    ];
    const String slot = 'tool/dist_test/worker_slot.sh';
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('node_abilities_'));
    tearDown(() => home.deleteSync(recursive: true));
    // A home of its own: `exes` starts the cache sweep there.
    Map<String, String> env() => <String, String>{
      'HOME': home.path.replaceAll(r'\', '/'),
    };
    Set<String> found(ProcessResult r) {
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      return schedExesOf(
        const LineSplitter()
            .convert('${r.stdout}')
            .firstWhere((String l) => l.startsWith('exes='))
            .substring('exes='.length)
            .trim(),
      )!;
    }

    test('worker_slot.sh and this machine\'s own probe agree', () async {
      final Set<String> worker = found(
        Process.runSync(bash, <String>[
          slot,
          'exes',
          ...specs,
        ], environment: env()),
      );
      expect(
        worker,
        (await schedProbeLocalExecutables()).difference(<String>{'chrome'}),
      );
    });

    test(
      'a session that enforces RedirectionGuard has no directory links',
      () async {
        final String dart = Platform.resolvedExecutable.endsWith('dart.exe')
            ? Platform.resolvedExecutable
            : '${Platform.environment['FLUTTER_ROOT']}'
                  '/bin/cache/dart-sdk/bin/dart.exe';
        final ProcessResult r = await redirectionGuarded(dart, <String>[
          'run',
          bash,
          slot,
          'exes',
          ...specs,
        ], environment: env());
        if (r.exitCode == kRedirectionGuardUnavailable) {
          markTestSkipped('this Windows has no RedirectionGuard');
          return;
        }
        final Set<String> guarded = found(r);
        // An elevated token makes trusted junctions: nothing to refuse.
        Directory('${home.path}/to').createSync();
        File('${home.path}/to/f').writeAsStringSync('x');
        final Link via = Link('${home.path}/via')
          ..createSync('${home.path}\\to');
        final ProcessResult read = await redirectionGuarded(dart, <String>[
          'read',
          '${via.path}/f',
        ]);
        via.deleteSync();
        if (read.exitCode == 0) {
          markTestSkipped('junctions made by this (admin) token are trusted');
          return;
        }
        expect(read.exitCode, kRedirectionGuardRefused);
        expect(guarded, isNot(contains('dir-links')));
      },
      skip: Platform.isWindows ? false : 'RedirectionGuard is Windows-only',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
