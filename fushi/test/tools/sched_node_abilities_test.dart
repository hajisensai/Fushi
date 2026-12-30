// tests-for-changes: fushi/tool/dist_test/worker_slot.sh
// What a worker's session may do beyond the programs it has (BUG-6497): the
// probes asked for real -- in this session and in one that enforces
// RedirectionGuard, as wight-win's does -- and what a red batch's errors say
// of the node (tool/sched/sched_exes.dart).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_client.dart';
import '../../tool/sched/sched_exes.dart';
import '../../tool/sched/sched_launch.dart';
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/sched/sched_work.dart';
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
const String _noVaultKey =
    'TrackingPluginException(plugin_error, moe.test.tracking.fake): '
    'Bad state: 系统拒绝保护凭据密钥';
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
        _lacks(<String>[
          _error(
            'Expected: <0>\n  Actual: <1>\nProduction Java must compile: \n'
            'The operation couldn’t be completed. Unable to locate a Java '
            'Runtime.\n',
          ),
        ], on: DistPlatform.macos),
        <String>{'jdk'},
      );
      expect(
        _lacks(<String>['{"type":"start"}', _error(_refused), _error(_noKey)]),
        <String>{'dir-links', 'dpapi'},
      );
      expect(
        _lacks(<String>[
          _error('cannot point a at b (无法遍历该路径，因为它包含不受信任的装入点。)'),
        ]),
        <String>{'dir-links'},
      );
      expect(_lacks(<String>[_error(_noVaultKey)]), <String>{'dpapi'});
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

  // A branch's private client hands its jobs to the released, older daemon
  // over the delegate wire: that one would place such a unit nowhere.
  test('jobs and later units go to an older daemon without them', () async {
    final Directory heavy = Directory.systemTemp.createTempSync('old_sched_');
    addTearDown(() => heavy.deleteSync(recursive: true));
    final ServerSocket server = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(server.close);
    File('${heavy.path}/sched/endpoint.json')
      ..parent.createSync()
      ..writeAsStringSync(
        jsonEncode(
          SchedEndpoint(
            port: server.port,
            pid: pid,
            proto: kSchedProtocol,
            generation: 68,
            token: 't',
            hash: 'h',
          ).toJson(),
        ),
      );
    final StreamController<Map<String, Object?>> got =
        StreamController<Map<String, Object?>>();
    server.listen((Socket s) {
      final SchedWire w = SchedWire(s);
      w.messages.listen((Map<String, Object?> m) {
        if (m['t'] == 'hello') {
          w.send(<String, Object?>{
            't': 'welcome',
            'session': 's',
            'pid': pid,
            'generation': 68,
            'delegate': kSchedDelegateProtocol,
          });
        } else if (m['units'] != null) {
          got.add(m);
        }
      });
    });
    final SchedClient c = (await SchedDelegateLink(
      heavyDir: heavy,
      toolDir: null,
      environment: const <String, String>{},
      distConfig: null,
    ).link()).client!;
    addTearDown(c.close);
    const SchedUnit unit = SchedUnit(
      id: 0,
      path: 'test/a_test.dart',
      weightMs: 1,
      capabilities: <String>{'dir-links', 'node'},
    );
    final SchedJobHandle job = c.submit(
      SchedJobRequest(
        kind: SchedJobKind.test,
        label: 'j',
        cwd: heavy.path,
        worktreeRoot: null,
        units: const <SchedUnit>[unit],
        work: const SchedTestWork(package: 'fushi'),
        localBookMb: 1,
        localCapMb: 1,
        localAllowed: false,
        worktreeExclusive: false,
        snapshot: SchedSnapshot(
          repoRoot: heavy.path,
          commit: 'c',
          base: 'b',
          tree: 't',
        ),
      ),
    );
    job.more(const <SchedUnit>[unit]);
    final List<Map<String, Object?>> sent = await got.stream.take(2).toList();
    for (final Map<String, Object?> m in sent) {
      expect(
        ((m['units']! as List<Object?>).single! as Map)['capabilities'],
        <String>['node'],
        reason: '${m['t']}',
      );
    }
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

    test('only cloud workers advertise verified portable toolchains', () {
      final List<String> extra = schedExeProbeSpecs(
        cloud: true,
      ).where((String s) => s.startsWith('guest-')).toList();
      expect(
        extra.map((String s) => s.split('=').first).toSet(),
        kDistGuestToolTags,
      );
      expect(schedExeProbeSpecs().toSet().intersection(extra.toSet()), isEmpty);
      final String tags = kDistGuestToolTags.join(',');
      expect(schedExesOf(tags), kDistGuestToolTags);
      expect(schedExesOf(tags, shim: true), isEmpty);
      expect(schedConfiguredCaps(kDistGuestToolTags), isEmpty);

      final Directory bin = Directory('${home.path}/bin')..createSync();
      File(
        'tool/dist_test/worker_proc.sh',
      ).copySync('${bin.path}/worker_proc.sh');
      const String tool = r'''
#!/usr/bin/env bash
tool=${0##*/}
case "$tool" in
  py|python|python3) [ "$BROKEN" != parser ] && [ "$1" = -c ] ;;
  dotnet)
    case "$1" in
      --list-sdks)
        case "$BROKEN" in
          sdk) exit 0 ;;
          runtime) echo 'Microsoft.NETCore.App 9.0.0 [/srv/runtime]' ;;
          *) echo '9.0.101 [/srv/dotnet/sdk]' ;;
        esac ;;
      --version) [ "$BROKEN" != dotnet ] ;;
      *) exit 1 ;;
    esac ;;
  go)
    [ "$GOTOOLCHAIN" = local ] || exit 1
    [ "$*" = version ] || { [ "$BROKEN" != compile ] && [ "$*" = 'tool compile -V' ]; } ;;
  java) [ "$BROKEN" != java ] && [ "$*" = -version ] ;;
  javac) [ "$BROKEN" != compiler ] && [ "$*" = -version ] ;;
  gradle) [ "$BROKEN" != gradle ] && [ "$*" = '--offline --no-daemon --version' ] ;;
  cmake|ctest|make) [ "$BROKEN" != "$tool" ] && [ "$*" = --version ] ;;
  cc|c++)
    [ "$BROKEN" != "$tool" ] && [ "$3" = -o ] || exit 1
    cat >/dev/null
    if [ "$BROKEN" != no-output ]; then echo linked > "$4"; fi ;;
  *) exit 1 ;;
esac
''';
      for (final String name
          in 'py python python3 dotnet go java javac gradle cmake ctest make cc c++'
              .split(' ')) {
        File('${bin.path}/$name').writeAsStringSync(tool);
      }
      Set<String> probe(String broken, [String? only]) => found(
        Process.runSync(
          bash,
          <String>[
            '-c',
            r'''
set -eu
bin=$(cd "$1" && pwd)
shift
chmod +x "$bin"/*
export PATH="$bin:$PATH" DIST_SCRIPTS="$bin" TMPDIR="$bin" HOME="$bin"
exec bash "$@"
''',
            'x',
            bin.path.replaceAll(r'\', '/'),
            slot,
            'exes',
            for (final String spec in extra)
              if (only == null || spec.startsWith('${distGuestToolTag(only)}='))
                spec,
          ],
          environment: <String, String>{...env(), 'BROKEN': broken},
        ),
      );
      expect(probe(''), kDistGuestToolTags);
      expect(probe('parser'), isEmpty);
      for (final (String broken, String missing) in <(String, String)>[
        ('sdk', 'dotnet-sdk'),
        ('runtime', 'dotnet-sdk'),
        ('dotnet', 'dotnet-sdk'),
        ('compile', 'go'),
        ('java', 'jdk'),
        ('compiler', 'jdk'),
        ('gradle', 'gradle'),
        ('cmake', 'cmake'),
        ('ctest', 'ctest'),
        ('make', 'c-cpp'),
        ('cc', 'c-cpp'),
        ('c++', 'c-cpp'),
        ('no-output', 'c-cpp'),
      ]) {
        expect(probe(broken, missing), isEmpty, reason: broken);
      }
    }, timeout: const Timeout(Duration(minutes: 2)));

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
      'a javac that does not run is no JDK, one that runs is (BUG-6871)',
      () async {
        final Directory bin = Directory('${home.path}/bin')..createSync();
        for (final int code in <int>[1, 0]) {
          File(
            '${bin.path}/javac',
          ).writeAsStringSync('#!/bin/sh\nexit $code\n');
          if (Platform.isWindows) {
            File(
              '${bin.path}/javac.bat',
            ).writeAsStringSync('@exit /b $code\r\n');
          } else {
            Process.runSync('chmod', <String>['+x', '${bin.path}/javac']);
          }
          final Set<String> has = code == 0 ? <String>{'jdk'} : <String>{};
          final Set<String> worker = found(
            Process.runSync(bash, <String>[
              '-c',
              r'PATH="$(cd "$1" && pwd):$PATH" exec bash "$2" exes jdk=javac',
              'x',
              bin.path.replaceAll(r'\', '/'),
              slot,
            ], environment: env()),
          );
          expect(worker, has, reason: 'worker_slot.sh, exit $code');
          expect(
            (await schedProbeLocalExecutables(
              environment: <String, String>{
                'PATH': bin.path,
                'PATHEXT': '.BAT',
              },
            )).intersection(<String>{'jdk'}),
            has,
            reason: 'this machine, exit $code',
          );
        }
      },
    );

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
