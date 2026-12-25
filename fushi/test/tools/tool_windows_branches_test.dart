// What the tooling does on Windows only, taken out of the suites whose other
// tests hold on every machine: a case-insensitive file system (one checkout,
// two spellings), backslash separators, a rename refused while a reader
// holds the file, a cmd.exe tree, a batch file's arguments. One suite for all of them -- each of these
// on its own used to keep a whole suite on a Windows machine.
@TestOn('windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_peaks.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/sched/sched_work.dart';
import '../../tool/test_flow/heavy_job.dart';
import '../../tool/test_flow/heavy_result_cache.dart';
import '../../tool/test_flow/host_native_libs.dart';
import '../../tool/test_flow/suite_load_stall.dart';
import '../helpers/host_commands.dart';
import '../helpers/real_until.dart';

SchedPeak _peak(String node, int mb) => (
  node: node,
  memKey: 'analyze:fushi',
  peakMb: mb,
  overCapMb: null,
  units: null,
  endedUs: DateTime.now().microsecondsSinceEpoch,
);

void main() {
  late Directory heavy;

  setUp(() {
    heavy = Directory.systemTemp.createTempSync('tool_windows_branches');
  });
  tearDown(() {
    try {
      heavy.deleteSync(recursive: true);
    } on FileSystemException {
      // A lock still closing; the OS temp cleaner gets it.
    }
  });

  test('heavyWorktreeKey: another case and separator is the same checkout', () {
    final String wt = '${heavy.path}/wt';
    expect(
      heavyWorktreeKey(wt.replaceAll('/', r'\').toUpperCase()),
      heavyWorktreeKey(wt),
    );
  });

  test('SchedWorktree: another case is the same checkout', () {
    final String root = Directory.systemTemp.createTempSync('sched-wx-').path;
    addTearDown(() => Directory(root).deleteSync(recursive: true));
    final String back = root.replaceAll('/', r'\');
    final String slash = '${root.replaceAll(r'\', '/')}/';
    expect(SchedWorktree.of(back.toUpperCase()), SchedWorktree.of(slash));
  });

  test('a lease and a job of one checkout, spelled in another case, are one '
      'worktree to the daemon', () {
    final String r = Directory.systemTemp.absolute.path;
    final String back = r.replaceAll('/', r'\');
    final String slash = '${r.replaceAll(r'\', '/')}/';
    final SchedLeaseWire lease = SchedLeaseWire.fromJson(<String, Object?>{
      'id': 'l1',
      'kind': 'test',
      'label': 'flutter test',
      'cwd': back,
      'worktreeRoot': back.toUpperCase(),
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
  });

  test('heavyCwdInCheckout: Windows separators', () {
    expect(heavyCwdInCheckout(r'D:\r\wt\fushi', 'D:/r/wt'), 'fushi');
  });

  List<String> tmpFiles() => <String>[
    for (final FileSystemEntity e in heavy.listSync())
      if (e.path.endsWith('.tmp')) e.path,
  ];

  test('halving whose rename fails (a reader holds the file) leaves no '
      'temporary file behind; the measurement itself is kept', () async {
    final File f = File('${heavy.path}/$kSchedPeaksFile');
    final String one =
        '${jsonEncode(<String, Object?>{'node': 'r1', 'memKey': 'test', 'peakMb': 1000, 'endedUs': DateTime.now().microsecondsSinceEpoch})}\n';
    f.writeAsStringSync(one * (kSchedPeaksMaxBytes ~/ one.length + 1));
    // Opened without delete sharing: the file cannot be replaced meanwhile.
    final Process holder = await Process.start('powershell', <String>[
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      "\$h = [System.IO.File]::Open('${f.path}', 'Open', 'Read', "
          "'ReadWrite'); Write-Output held; Start-Sleep -Seconds 120",
    ]);
    addTearDown(holder.kill);
    await holder.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .firstWhere((String l) => l.trim() == 'held')
        .timeout(const Duration(seconds: 60));
    SchedPeakStore(heavy).append(_peak('r1', 7777));
    expect(
      f.lengthSync(),
      greaterThan(kSchedPeaksMaxBytes),
      reason: 'the rename was meant to fail',
    );
    expect(f.readAsLinesSync().last, contains('7777'));
    expect(tmpFiles(), isEmpty);
    holder.kill();
    await holder.exitCode;
  });

  test(
    'killProcessTreeCounted ends a cmd.exe with the child it started',
    () async {
      final Process shell = await startShellWithChild();
      addTearDown(() => shell.kill(ProcessSignal.sigkill));
      List<int> children() => <int>[
        for (final (int pid, int parent) in processTable())
          if (parent == shell.pid) pid,
      ];
      List<int> before = const <int>[];
      await untilReal(
        () => (before = children()).isNotEmpty,
        what: '外壳的子进程没起来',
        interval: const Duration(milliseconds: 100),
      );
      expect(killProcessTreeCounted(shell.pid), greaterThanOrEqualTo(2));
      await shell.exitCode.timeout(const Duration(seconds: 20));
      final Set<int> alive = <int>{
        for (final (int pid, int _) in processTable()) pid,
      };
      expect(alive.intersection(before.toSet()), isEmpty);
    },
  );

  test('runHostNativeCommand：绝对路径不再多套 cmd，% 和 ^ 原样透传', () async {
    // The SDK's dart.exe: under FLUTTER_ROOT, or above the test host
    // (flutter_tester.exe lives in <sdk>\bin\cache\artifacts\...).
    File? dartExe;
    final List<String> roots = <String>[
      if (Platform.environment['FLUTTER_ROOT'] != null)
        Platform.environment['FLUTTER_ROOT']!,
    ];
    for (
      Directory d = File(Platform.resolvedExecutable).parent;
      d.parent.path != d.path;
      d = d.parent
    ) {
      roots.add(d.path);
    }
    for (final String r in roots) {
      final File f = File('$r\\bin\\cache\\dart-sdk\\bin\\dart.exe');
      if (f.existsSync()) {
        dartExe = f;
        break;
      }
    }
    final File sdkDart = dartExe ?? File(Platform.resolvedExecutable);
    expect(sdkDart.existsSync(), isTrue);
    final Directory tmp = Directory.systemTemp.createTempSync('hnl_bat');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // Still closing on Windows.
      }
    });
    File('${tmp.path}\\dump.dart').writeAsStringSync(
      "import 'dart:convert';\nimport 'dart:io';\n"
      "void main(List<String> a) => File(Platform.environment['DUMP_OUT']!)"
      '.writeAsStringSync(jsonEncode(a));\n',
    );
    // Shaped like flutter.bat: hands %* on to a Dart program.
    File(
      '${tmp.path}\\flutter.bat',
    ).writeAsStringSync('@"${sdkDart.path}" "%~dp0dump.dart" %*\r\n');
    final String out = '${tmp.path}\\out.json';
    Future<List<Object?>> dump(List<String> command) async {
      expect(
        await runHostNativeCommand(command, <String, String>{'DUMP_OUT': out}),
        0,
      );
      return jsonDecode(File(out).readAsStringSync()) as List<Object?>;
    }

    // An absolute .exe gets its arguments verbatim: no cmd.exe at all.
    expect(
      await dump(<String>[
        sdkDart.path,
        '${tmp.path}\\dump.dart',
        '--dart-define=RATE=50%',
        '--dart-define=CARET=a^^b',
        '--dart-define=SPACED=x y^z 9%',
      ]),
      <String>[
        '--dart-define=RATE=50%',
        '--dart-define=CARET=a^^b',
        '--dart-define=SPACED=x y^z 9%',
      ],
    );
    // flutter.bat: Windows runs it through cmd.exe, and its %* is parsed
    // again, so a bare ^^^^ halves twice to ^ (as for anyone starting
    // flutter.bat). One cmd.exe more on our side would leave nothing.
    expect(
      await dump(<String>[
        '${tmp.path}\\flutter.bat',
        '--dart-define=RATE=50%',
        '--dart-define=CARET=a^^^^b',
        '--dart-define=SPACED=x y^z 9%',
      ]),
      <String>[
        '--dart-define=RATE=50%',
        '--dart-define=CARET=a^b',
        '--dart-define=SPACED=x y^z 9%',
      ],
    );
  });
}
