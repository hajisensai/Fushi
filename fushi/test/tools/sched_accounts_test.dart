@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/sched/sched_accounts.dart';
import '../../tool/sched/sched_stats.dart' show SchedTaskOutcome;

const int _min = 60000000;

SchedAccountEntry _task(
  String tree,
  String job,
  SchedTaskOutcome outcome, {
  int at = 0,
  int mins = 10,
  int? prepared,
  int? tested,
  String? set,
  String? why,
}) => SchedAccountEntry(
  tree: tree,
  branch: 'claude/$tree',
  job: job,
  outcome: outcome,
  queuedUs: at * _min,
  startedUs: (at + 2) * _min,
  endedUs: (at + 2 + mins) * _min,
  prepareMs: prepared == null ? null : prepared * 60000,
  testedMs: tested == null ? null : tested * 60000,
  set: set,
  why: why,
);

void main() {
  test('a minute is work, getting ready, or for nothing', () {
    final SchedAccount a = schedAccounts(<SchedAccountEntry>[
      _task('a', 'j1', SchedTaskOutcome.ok, tested: 7, prepared: 2),
      _task('a', 'j1', SchedTaskOutcome.infra, mins: 4),
      _task('a', 'j1', SchedTaskOutcome.cancelled, mins: 3),
      _task('a', 'j2', SchedTaskOutcome.ok, prepared: 1),
      _task(
        'a',
        'j2',
        SchedTaskOutcome.infra,
        mins: 5,
        why: kSchedReadyForNext,
      ),
    ]).single;
    expect(a.ranMs, (7 + 9) * 60000);
    expect(a.startMs, (3 + 1 + 5) * 60000);
    expect(a.wastedMs, <String, int>{
      'no verdict': 4 * 60000,
      'stopped': 3 * 60000,
    });
    expect(a.waitedMs, 4 * 60000, reason: 'once a job, not once a batch');
    expect(a.total, 32 * 60000);
  });

  test('the same tests red again and again are for nothing from the third run '
      'on (2027-01-01: 720 machine minutes of red)', () {
    SchedAccount of(int runs, {String Function(int i)? set}) =>
        schedAccounts(<SchedAccountEntry>[
          for (int i = 0; i < runs; i++)
            for (int batch = 0; batch < 2; batch++)
              _task(
                'a',
                'j$i',
                SchedTaskOutcome.red,
                at: i * 20,
                set: set?.call(i) ?? 'same',
              ),
        ]).single;
    expect(of(2).wasted, 0);
    expect(of(5).wastedMs, <String, int>{kSchedWasteAgain: 60 * 60000});
    expect(of(5, set: (int i) => 'other $i').wasted, 0);
    expect(schedWasteNote(of(2)), isNull);
    expect(schedWasteNote(of(5)), contains('only the ones that failed'));
  });

  test('who wastes stands first and is marked; the rest is short', () {
    final List<String> lines = schedAccountLines(
      schedAccounts(<SchedAccountEntry>[
        for (int i = 0; i < 9; i++)
          _task('good$i', 'j', SchedTaskOutcome.ok, mins: 100),
        _task('bad', 'j', SchedTaskOutcome.infra, mins: 31),
      ]),
    );
    expect(lines[1], startsWith('  WASTEFUL bad (claude/bad): 31 machine min'));
    expect(lines.last, '  ... 3 more');
    expect(schedAccountLines(const <SchedAccount>[]), isEmpty);
    // Much of little, and little of much, are nobody's trouble.
    for (final (int lost, int ok) in <(int, int)>[(20, 0), (40, 100)]) {
      expect(
        schedAccounts(<SchedAccountEntry>[
          _task('x', 'j', SchedTaskOutcome.infra, mins: lost),
          _task('x', 'j', SchedTaskOutcome.ok, mins: ok),
        ]).single.wasteful,
        isFalse,
      );
    }
  });

  test('two checkouts of one name are two, and told apart', () {
    final Directory tmp = Directory.systemTemp.createTempSync('accounts_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final String root = tmp.path.replaceAll(r'\', '/');
    for (final String at in <String>['one', 'two']) {
      Directory('$root/$at/wt/fushi').createSync(recursive: true);
      File('$root/$at/wt/.git').writeAsStringSync('gitdir: x');
    }
    expect(schedAccountTree('$root/one/wt/fushi'), '$root/one/wt');
    expect(schedAccountTree('$root/one/wt/'), '$root/one/wt');
    expect(schedAccountTree('/nowhere/at/all'), '/nowhere/at/all');
    final List<SchedAccount> accounts = schedAccounts(<SchedAccountEntry>[
      _task('$root/one/wt', 'j1', SchedTaskOutcome.infra, mins: 40),
      _task('$root/two/wt', 'j1', SchedTaskOutcome.ok),
      _task('$root/two/other', 'j1', SchedTaskOutcome.ok),
    ]);
    expect(accounts, hasLength(3));
    final String lines = schedAccountLines(accounts).join('\n');
    expect(lines, contains('WASTEFUL $root/one/wt ('));
    expect(lines, contains('  $root/two/wt ('));
    expect(lines, contains('  other ('));
  });

  test('a set of files is one whatever its order', () {
    expect(schedWorkSet(<String>['b', 'a']), schedWorkSet(<String>['a', 'b']));
    expect(
      schedWorkSet(<String>['ab']),
      isNot(schedWorkSet(<String>['a', 'b'])),
    );
  });

  test('the journal: new lines count, older ones and torn ones do not', () {
    final Directory tmp = Directory.systemTemp.createTempSync('accounts_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final int now = DateTime.now().microsecondsSinceEpoch;
    Map<String, Object?> line(int ago) => <String, Object?>{
      'tree': 'a',
      'job': 's1/j1',
      'queuedUs': now - ago - 3 * _min,
      'startedUs': now - ago - 2 * _min,
      'endedUs': now - ago,
      'outcome': 'ok',
    };
    final File f = File('${tmp.path}/tasks.jsonl')
      ..writeAsStringSync(
        '${jsonEncode(line(0))}\n${jsonEncode(line(25 * 60 * _min))}\n'
        '${jsonEncode(line(0)..remove('tree'))}\n{"tree": "a\n',
      );
    expect(
      readSchedAccounts(<File>[
        f,
        File('${tmp.path}/none'),
      ], since: DateTime.now().subtract(kSchedAccountWindow)),
      hasLength(1),
    );
  });
}
