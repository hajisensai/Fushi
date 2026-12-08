// The machine's record of what remote nodes measured
// (tool/sched/sched_peaks.dart): one file every scheduler daemon of the
// machine reads and appends to (review of #4794: a private daemon started
// knowing nothing the shared one had learned).
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_peaks.dart';
import '../../tool/test_flow/flutter_sdk_executables.dart';

const Duration _window = Duration(days: 14);

SchedPeak _peak(
  String node,
  int mb, {
  int? overCapMb,
  int? units,
  int? endedUs,
}) => (
  node: node,
  memKey: 'analyze:fushi',
  peakMb: mb,
  overCapMb: overCapMb,
  units: units,
  endedUs: endedUs ?? DateTime.now().microsecondsSinceEpoch,
);

void main() {
  late Directory heavy;

  setUp(() {
    heavy = Directory.systemTemp.createTempSync('sched_peaks_test');
  });
  tearDown(() {
    try {
      heavy.deleteSync(recursive: true);
    } on FileSystemException {
      // A lock still closing on Windows; the OS temp cleaner gets it.
    }
  });

  test('two stores of one heavy directory (two daemons) see what the other '
      'appended; nothing changed reads as null', () {
    final SchedPeakStore a = SchedPeakStore(heavy);
    final SchedPeakStore b = SchedPeakStore(heavy);
    expect(b.readIfChanged(window: _window), isNull, reason: 'no file yet');
    a.append(_peak('r1', 3000));
    a.append(_peak('r1', 13000, overCapMb: 12288));
    final List<SchedPeak>? seen = b.readIfChanged(window: _window);
    expect(seen?.map((SchedPeak p) => p.peakMb), <int>[3000, 13000]);
    expect(seen?.last.overCapMb, 12288);
    expect(b.readIfChanged(window: _window), isNull, reason: 'unchanged');
    b.append(_peak('r2', 4000));
    expect(
      a.readIfChanged(window: _window)?.map((SchedPeak p) => p.node),
      <String>['r1', 'r1', 'r2'],
    );
  });

  test('outside the window, unreadable, or no measurement (0 or less): not '
      'a sample', () {
    final SchedPeakStore s = SchedPeakStore(heavy);
    final int old = DateTime.now()
        .subtract(const Duration(days: 20))
        .microsecondsSinceEpoch;
    s.append(_peak('r1', 3000, endedUs: old));
    s.append(_peak('r1', 0));
    File(
      '${heavy.path}/$kSchedPeaksFile',
    ).writeAsStringSync('{not json\n', mode: FileMode.append);
    s.append(_peak('r1', 5000));
    expect(
      SchedPeakStore(
        heavy,
      ).readIfChanged(window: _window)?.map((SchedPeak p) => p.peakMb),
      <int>[5000],
    );
  });

  test('a machine without the file starts it from the daemons\' journals, '
      'every measured batch -- this machine\'s too (BUG-5976) -- once', () {
    final int now = DateTime.now().microsecondsSinceEpoch;
    final File shared = File('${heavy.path}/sched/tasks.jsonl')
      ..createSync(recursive: true);
    final File private = File('${heavy.path}/sched-dev/abc/tasks.jsonl')
      ..createSync(recursive: true);
    String line(String node, int? peak, int ended, {int? overCapMb}) =>
        jsonEncode(<String, Object?>{
          'job': 'j',
          'label': 'l',
          'kind': 'analyze',
          'memKey': 'analyze:fushi',
          'node': node,
          'slot': 0,
          'units': 1,
          'queuedUs': ended - 2000,
          'startedUs': ended - 1000,
          'endedUs': ended,
          if (peak != null) 'peakMb': peak,
          if (overCapMb != null) 'overCapMb': overCapMb,
        });
    shared.writeAsStringSync(
      '${line('r1', 3000, now - 30)}\n'
      '${line('local', 9000, now - 20)}\n'
      '${line('r1', null, now - 10)}\n',
    );
    private.writeAsStringSync(
      '${line('r2', 13000, now - 25, overCapMb: 12288)}\n',
    );
    final SchedPeakStore s = SchedPeakStore(heavy);
    s.seed(<File>[shared, private], window: _window);
    final List<SchedPeak>? all = s.readIfChanged(window: _window);
    expect(all?.map((SchedPeak p) => '${p.node} ${p.peakMb}'), <String>[
      'r1 3000',
      'r2 13000',
      'local 9000',
    ]);
    expect(all?.last.overCapMb, 12288);
    // Each batch's size comes along (BUG-5917: a test batch books by the
    // batches of its size).
    expect(all?.map((SchedPeak p) => p.units), <int?>[1, 1, 1]);
    // Once: an existing file (even emptied) is the record.
    File('${heavy.path}/$kSchedPeaksFile').writeAsStringSync('');
    s.seed(<File>[shared, private], window: _window);
    expect(File('${heavy.path}/$kSchedPeaksFile').readAsStringSync(), isEmpty);
  });

  test('a batch\'s size is recorded with its peak; a line without one '
      '(or 0) reads as unknown', () {
    final SchedPeakStore s = SchedPeakStore(heavy);
    s.append(_peak('r1', 3000, units: 2));
    s.append(_peak('r1', 4000));
    File('${heavy.path}/$kSchedPeaksFile').writeAsStringSync(
      '${jsonEncode(<String, Object?>{'node': 'r1', 'memKey': 'test', 'peakMb': 5000, 'units': 0, 'endedUs': DateTime.now().microsecondsSinceEpoch})}\n',
      mode: FileMode.append,
    );
    expect(
      SchedPeakStore(
        heavy,
      ).readIfChanged(window: _window)?.map((SchedPeak p) => p.units),
      <int?>[2, null, null],
    );
    expect(
      kSchedPeaksFile,
      'node_peaks_v3.jsonl',
      reason:
          'neither the file without sizes nor the one without this '
          'machine\'s batches (BUG-5976) is read: this one starts from the '
          'journals',
    );
  });

  test('past its size the oldest half goes', () {
    final SchedPeakStore s = SchedPeakStore(heavy);
    final File f = File('${heavy.path}/$kSchedPeaksFile');
    final String one =
        '${jsonEncode(<String, Object?>{'node': 'r1', 'memKey': 'test', 'peakMb': 1000, 'endedUs': DateTime.now().microsecondsSinceEpoch})}\n';
    f.writeAsStringSync(one * (kSchedPeaksMaxBytes ~/ one.length + 1));
    s.append(_peak('r1', 7777));
    expect(f.lengthSync(), lessThanOrEqualTo(kSchedPeaksMaxBytes ~/ 2 + 1024));
    expect(f.readAsLinesSync().last, contains('7777'));
  });

  test('a last line still being written is not read yet; once its newline '
      'is there the next read has it', () {
    final SchedPeakStore writer = SchedPeakStore(heavy);
    final SchedPeakStore reader = SchedPeakStore(heavy);
    final File f = File('${heavy.path}/$kSchedPeaksFile');
    writer.append(_peak('r1', 3000));
    final String line = jsonEncode(<String, Object?>{
      'node': 'r2',
      'memKey': 'analyze:fushi',
      'peakMb': 4000,
      'endedUs': DateTime.now().microsecondsSinceEpoch,
    });
    List<int>? peaks() => reader
        .readIfChanged(window: _window)
        ?.map((SchedPeak p) => p.peakMb)
        .toList();

    // Half of it: no JSON yet.
    f.writeAsStringSync(
      line.substring(0, line.length ~/ 2),
      mode: FileMode.append,
    );
    expect(peaks(), <int>[3000]);
    // All of it but the newline: still being written.
    f.writeAsStringSync(
      line.substring(line.length ~/ 2),
      mode: FileMode.append,
    );
    expect(peaks(), <int>[3000]);
    // The newline alone (one byte more) is a change: the line is read now.
    f.writeAsStringSync('\n', mode: FileMode.append);
    expect(peaks(), <int>[3000, 4000]);
    expect(peaks(), isNull, reason: 'unchanged since');
  });

  test('several processes (daemons) appending at once: every line whole, '
      'none lost', () async {
    // Separate processes, not isolates: the store's lock is a file lock, and
    // on POSIX those belong to the process (isolates of one would all hold
    // it at once).
    final String root = Directory.current.parent.absolute.path.replaceAll(
      r'\',
      '/',
    );
    final File script = File('${heavy.path}/writer.dart')
      ..writeAsStringSync(
        "import 'dart:io';\n"
        "import '${File('tool/sched/sched_peaks.dart').absolute.uri}';\n"
        'void main(List<String> a) {\n'
        '  final SchedPeakStore s = SchedPeakStore(Directory(a[0]));\n'
        '  final int n = int.parse(a[2]);\n'
        // Lines longer than an atomic pipe / page write.
        "  final String key = 'k' * 1500;\n"
        '  for (int i = 1; i <= n; i++) {\n'
        '    s.append((node: a[1], memKey: key, peakMb: i, overCapMb: null,\n'
        '        units: null, endedUs: DateTime.now().microsecondsSinceEpoch));\n'
        '  }\n'
        '}\n',
      );
    const int writers = 4;
    const int each = 150;
    final List<Process> ps = <Process>[
      for (int w = 0; w < writers; w++)
        await Process.start(FlutterSdkExecutables.current().dart(), <String>[
          '--packages=$root/.dart_tool/package_config.json',
          script.path,
          heavy.path,
          'w$w',
          '$each',
        ]),
    ];
    final List<String> errors = <String>[];
    final List<int> codes = await Future.wait(<Future<int>>[
      for (final Process p in ps) ...<Future<int>>[p.exitCode],
      for (final Process p in ps)
        p.stderr.transform(utf8.decoder).join().then((String e) {
          if (e.trim().isNotEmpty) errors.add(e);
          return 0;
        }),
      for (final Process p in ps) p.stdout.drain<void>().then((_) => 0),
    ]);
    expect(codes.take(writers), everyElement(0), reason: errors.join('\n'));

    final String text = File(
      '${heavy.path}/$kSchedPeaksFile',
    ).readAsStringSync();
    expect(text, endsWith('\n'));
    final List<String> lines = const LineSplitter().convert(text);
    expect(lines, hasLength(writers * each));
    final Map<String, List<int>> byWriter = <String, List<int>>{};
    for (final String l in lines) {
      final Map<String, Object?> j = jsonDecode(l) as Map<String, Object?>;
      expect(j['memKey'], 'k' * 1500, reason: 'a line got mixed up: $l');
      byWriter
          .putIfAbsent(j['node']! as String, () => <int>[])
          .add(j['peakMb']! as int);
    }
    for (int w = 0; w < writers; w++) {
      expect(byWriter['w$w'], <int>[for (int i = 1; i <= each; i++) i]);
    }
    expect(
      SchedPeakStore(heavy).readIfChanged(window: _window),
      hasLength(writers * each),
    );
  }, timeout: const Timeout(Duration(minutes: 3)));

  List<String> tmpFiles() => <String>[
    for (final FileSystemEntity e in heavy.listSync())
      if (e.path.endsWith('.tmp')) e.path,
  ];

  test('seed whose rename fails leaves no temporary file behind', () {
    // Something that is not a file where the file goes: the rename over it
    // fails on every platform.
    Directory('${heavy.path}/$kSchedPeaksFile/x').createSync(recursive: true);
    final File journal = File('${heavy.path}/sched/tasks.jsonl')
      ..createSync(recursive: true)
      ..writeAsStringSync('');
    SchedPeakStore(heavy).seed(<File>[journal], window: _window);
    expect(
      FileSystemEntity.typeSync('${heavy.path}/$kSchedPeaksFile'),
      FileSystemEntityType.directory,
      reason: 'the rename was meant to fail',
    );
    expect(tmpFiles(), isEmpty);
  });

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
  }, testOn: 'windows');
}
