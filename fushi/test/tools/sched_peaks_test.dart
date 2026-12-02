// The machine's record of what remote nodes measured
// (tool/sched/sched_peaks.dart): one file every scheduler daemon of the
// machine reads and appends to (review of #4794: a private daemon started
// knowing nothing the shared one had learned).
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_peaks.dart';

const Duration _window = Duration(days: 14);

SchedPeak _peak(String node, int mb, {int? overCapMb, int? endedUs}) => (
  node: node,
  memKey: 'analyze:fushi',
  peakMb: mb,
  overCapMb: overCapMb,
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
      'remote measured batches only, once', () {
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
    ]);
    expect(all?.last.overCapMb, 12288);
    // Once: an existing file (even emptied) is the record.
    File('${heavy.path}/$kSchedPeaksFile').writeAsStringSync('');
    s.seed(<File>[shared, private], window: _window);
    expect(File('${heavy.path}/$kSchedPeaksFile').readAsStringSync(), isEmpty);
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
}
