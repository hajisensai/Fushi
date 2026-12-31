// tests-for-changes: fushi/tool/**
// 测试运行卡在套件加载阶段：分钟级判停滞、报出套件名、只重试一次
// （tool/test_flow/suite_load_stall.dart）。
//
// 背景（2026-11-29）：packages/fushi_engine 的一次运行卡在某个套件的加载阶段，
// 30 分钟后才被 heavy 的「无 CPU」上限结束；该套件单独跑是绿的。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:analyzer/dart/ast/ast.dart';
import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

import '../../tool/test_flow/flutter_test_failure_filter.dart';
import '../../tool/test_flow/pre_push_selection.dart' show descendantPids;
import '../../tool/test_flow/suite_load_stall.dart';
import '../helpers/host_commands.dart';
import '../helpers/real_until.dart';
import '../helpers/source_mask.dart';

String _suite(int id, String path) => jsonEncode(<String, Object?>{
  'type': 'suite',
  'suite': <String, Object?>{'id': id, 'platform': 'vm', 'path': path},
});

String _start(int id, int suite, String name) => jsonEncode(<String, Object?>{
  'type': 'testStart',
  'test': <String, Object?>{
    'id': id,
    'name': name,
    'suiteID': suite,
    'groupIDs': <int>[],
  },
});

String _done(int id, {bool hidden = false, String result = 'success'}) =>
    jsonEncode(<String, Object?>{
      'type': 'testDone',
      'testID': id,
      'result': result,
      'hidden': hidden,
      'skipped': false,
    });

String _group(int id, int suite, int tests) => jsonEncode(<String, Object?>{
  'type': 'group',
  'group': <String, Object?>{
    'id': id,
    'suiteID': suite,
    'parentID': null,
    'name': '',
    'testCount': tests,
  },
});

String _error(int test) => jsonEncode(<String, Object?>{
  'type': 'error',
  'testID': test,
  'error': 'boom',
  'stackTrace': '',
  'isFailure': true,
});

/// 套件 0 跑完（2 个用例），套件 1 还在加载。
List<String> _oneFinishedOneLoading({bool firstFails = false}) => <String>[
  _suite(0, 'test/a_test.dart'),
  _start(1, 0, 'loading test/a_test.dart'),
  _suite(1, 'test/b_test.dart'),
  _start(2, 1, 'loading test/b_test.dart'),
  _done(1, hidden: true),
  _group(3, 0, 2),
  _start(4, 0, 'a one'),
  if (firstFails) _error(4),
  _done(4, result: firstFails ? 'failure' : 'success'),
  _start(5, 0, 'a two'),
  _done(5),
];

/// Whether [pid] is a killed process nobody has collected yet (a zombie): in a
/// container without an init, a cloud machine, an orphan stays in the process
/// table as one. Only Linux has this file.
bool _isZombie(int pid) {
  final File stat = File('/proc/$pid/stat');
  try {
    return stat.readAsStringSync().contains(') Z ');
  } on FileSystemException {
    return false;
  }
}

/// Starting a process killer by name: taskkill, or kill.
final RegExp _startsKiller = RegExp(
  r"""Process\.(?:start|run|runSync)\(\s*['"](?:taskkill(?:\.exe)?|kill)['"]""",
);

void main() {
  DateTime clock = DateTime(2026, 11, 29, 12);
  SuiteLoadWatch watch() => SuiteLoadWatch(now: () => clock);

  setUp(() => clock = DateTime(2026, 11, 29, 12));

  test('上限是分钟级，且高于冷编译的无事件时间', () {
    expect(
      kSuiteLoadStallLimit,
      lessThanOrEqualTo(const Duration(minutes: 10)),
    );
    expect(kSuiteLoadStallLimit, greaterThan(const Duration(minutes: 4)));
  });

  test('有套件在加载、且超过上限没有任何事件：报出这些套件', () {
    final SuiteLoadWatch w = watch();
    _oneFinishedOneLoading().forEach(w.addLine);
    expect(w.loading, <String>['test/b_test.dart']);
    expect(w.stalled(), isEmpty);
    clock = clock.add(kSuiteLoadStallLimit - const Duration(seconds: 1));
    expect(w.stalled(), isEmpty);
    clock = clock.add(const Duration(seconds: 1));
    expect(w.stalled(), <String>['test/b_test.dart']);
  });

  test('一个事件都还没有、或两份套件之间：没有东西在跑也算停滞；报了 done 就不算', () {
    final SuiteLoadWatch w = watch();
    clock = clock.add(kSuiteLoadStallLimit - const Duration(seconds: 1));
    expect(w.stalled(), isEmpty);
    clock = clock.add(const Duration(seconds: 1));
    expect(w.stalled().single, contains('the runner itself'));
    w
      ..addLine(_suite(0, 'test/a_test.dart'))
      ..addLine(_start(1, 0, 'loading test/a_test.dart'))
      ..addLine(_done(1, hidden: true));
    expect(w.stalled(), isEmpty);
    clock = clock.add(kSuiteLoadStallLimit);
    expect(w.stalled().single, contains('the runner itself'));
    w.addLine('{"type":"done","success":true}');
    clock = clock.add(kSuiteLoadStallLimit);
    expect(w.stalled(), isEmpty);
  });

  test('别的套件还在出事件：不算停滞（共用一个编译器，排队加载是常态）', () {
    final SuiteLoadWatch w = watch();
    _oneFinishedOneLoading().forEach(w.addLine);
    clock = clock.add(kSuiteLoadStallLimit - const Duration(seconds: 1));
    w.addLine(_start(9, 0, 'late'));
    clock = clock.add(const Duration(minutes: 1));
    expect(w.stalled(), isEmpty);
  });

  test('没有套件在加载：再久没事件也不归这里管（长用例有自己的超时）', () {
    final SuiteLoadWatch w = watch();
    w
      ..addLine(_suite(0, 'test/a_test.dart'))
      ..addLine(_start(1, 0, 'loading test/a_test.dart'))
      ..addLine(_done(1, hidden: true))
      ..addLine(_group(2, 0, 1))
      ..addLine(_start(3, 0, 'slow'));
    clock = clock.add(const Duration(hours: 1));
    expect(w.loading, isEmpty);
    expect(w.stalled(), isEmpty);
  });

  test('跑完的套件：根 group 的用例数都收到了 testDone', () {
    final SuiteLoadWatch w = watch();
    final List<String> lines = _oneFinishedOneLoading();
    lines.take(lines.length - 1).forEach(w.addLine);
    expect(w.finished, isEmpty, reason: '还差一个用例');
    w.addLine(lines.last);
    expect(w.finished, <String>{'test/a_test.dart'});
  });

  group('重试范围', () {
    test('点名了文件：只重跑没跑完的', () {
      expect(
        rerunAfterLoadStall(
          <String>['test/a_test.dart', 'test/b_test.dart', 'test/c_test.dart'],
          <String>{r'D:\repo\fushi\test\a_test.dart'},
        ),
        <String>['test/b_test.dart', 'test/c_test.dart'],
      );
    });

    test('没点名文件、或点的是目录：整条命令重跑', () {
      expect(rerunAfterLoadStall(<String>[], <String>{}), isNull);
      expect(rerunAfterLoadStall(<String>['test/goldens'], <String>{}), isNull);
    });
  });

  group('重试后的结论', () {
    FlutterTestRunSummary retry({bool? success = true}) =>
        FlutterTestRunSummary(
          errors: const <FlutterTestErrorEvent>[],
          success: success,
          testsCompleted: 3,
        );

    test('被掐断那次里跑完的套件照算：用例数相加', () {
      final SuiteLoadWatch w = watch();
      final List<String> lines = _oneFinishedOneLoading();
      lines.forEach(w.addLine);
      final FlutterTestRunSummary merged = mergeAfterLoadStall(
        w.finishedLines(lines),
        retry(),
      );
      expect(merged.testsCompleted, 5);
      expect(merged.success, isTrue);
      expect(merged.failureReason(), isNull);
    });

    test('被掐断那次里跑完的套件有红：重试全绿也是红', () {
      final SuiteLoadWatch w = watch();
      final List<String> lines = _oneFinishedOneLoading(firstFails: true);
      lines.forEach(w.addLine);
      final FlutterTestRunSummary merged = mergeAfterLoadStall(
        w.finishedLines(lines),
        retry(),
      );
      expect(merged.success, isFalse);
      expect(merged.errors.single.suitePath, 'test/a_test.dart');
    });

    test('没跑完的套件的事件不带进结论（它会整个重跑）', () {
      final SuiteLoadWatch w = watch();
      final List<String> lines = <String>[
        ..._oneFinishedOneLoading(),
        _error(2),
      ];
      lines.forEach(w.addLine);
      expect(
        mergeAfterLoadStall(w.finishedLines(lines), retry()).errors,
        isEmpty,
      );
    });

    test('重试没有 done：整体没有结论（红）', () {
      expect(
        mergeAfterLoadStall(const <String>[], retry(success: null)).success,
        isNull,
      );
    });
  });

  test('--experimental-faster-testing 先把全部套件编成一个 kernel：不按逐个加载判', () {
    expect(loadsSuitesOneByOne(<String>['test', '--reporter', 'json']), isTrue);
    expect(
      loadsSuitesOneByOne(<String>['test', '--experimental-faster-testing']),
      isFalse,
    );
  });

  test('守着 file reporter 的尾巴：分块到达、半行不丢', () async {
    final Directory dir = Directory.systemTemp.createTempSync('fushi_load_');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final File report = File('${dir.path}/r.jsonl');
    List<String>? cut;
    final SuiteLoadGuard guard = SuiteLoadGuard(
      watch: watch(),
      every: const Duration(milliseconds: 20),
      onStall: (List<String> suites) => cut = suites,
      cpuTime: () => Duration.zero,
    );
    final JsonReportTail tail = JsonReportTail(report, guard);
    tail.pump(); // 文件还没出现
    final String text = '${_oneFinishedOneLoading().join('\n')}\n';
    report.writeAsStringSync(text.substring(0, 150));
    tail.pump();
    report.writeAsStringSync(text.substring(150), mode: FileMode.append);
    tail.pump();
    expect(guard.watch.loading, <String>['test/b_test.dart']);
    expect(guard.watch.finished, <String>{'test/a_test.dart'});
    clock = clock.add(kSuiteLoadStallLimit);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(cut, <String>['test/b_test.dart']);
    expect(guard.stalledSuites, <String>['test/b_test.dart']);
    tail.close();
    expect(report.existsSync(), isFalse);
  });

  // 2026-11-29 实测：内存耗尽的机器上冷编译 13 分钟没有一个事件，只看事件会把
  // 一次慢加载当成卡死掐掉。卡死的那次整棵树不用 CPU，慢加载一直在用。
  group('停滞 = 没有事件、并且进程树不用 CPU', () {
    late Duration cpu;
    late List<List<String>> cuts;
    SuiteLoadGuard guard({
      Duration? Function()? cpuTime,
      bool recover = false,
      CompilerWatch? compiler,
      bool started = true,
    }) {
      final SuiteLoadGuard g = SuiteLoadGuard(
        watch: watch(),
        compiler: compiler,
        recoverFailedLoads: recover,
        // 不靠定时器：每一眼由测试自己看。
        every: const Duration(days: 1),
        onStall: cuts.add,
        cpuTime: cpuTime,
      );
      addTearDown(g.stop);
      if (started) _oneFinishedOneLoading().forEach(g.watch.addLine);
      return g;
    }

    setUp(() {
      cpu = Duration.zero;
      cuts = <List<String>>[];
    });

    String loaderError(int id) => jsonEncode(<String, Object?>{
      'type': 'error',
      'testID': id,
      'isFailure': false,
      'error': 'broken channel',
    });

    for (final bool started in <bool>[true, false]) {
      test('编译进程没了而 flutter 还在等它（${started ? '加载套件时' : '第一条事件之前'}）：连看两眼就判，'
          '不等 $kSuiteLoadStallLimit；报出内核杀了几个进程', () {
        bool there = false;
        int kills = 7;
        final SuiteLoadGuard g = guard(
          cpuTime: () => cpu,
          started: started,
          compiler: CompilerWatch(there: () => there, kills: () => kills),
        );
        void look() {
          clock = clock.add(const Duration(seconds: 10));
          g.check();
        }

        // 还没起来，不是没了。
        look();
        look();
        there = true;
        look();
        there = false;
        kills = 8;
        look();
        expect(cuts, isEmpty);
        look();
        expect(cuts, <List<String>>[
          <String>[if (started) 'test/b_test.dart'],
        ]);
        final String line = loadStallMessage(
          cuts.single,
          g.stalledAfter,
          lostCompiler: g.lostCompiler,
        );
        expect(line, startsWith('$kCompilerKilled: '));
        expect(line, contains('the kernel ended 1 process(es) for memory'));
      });
    }

    test('编译进程换了一个、正在干活、有用例在跑、整轮已结束：都不判', () {
      bool there = true;
      final SuiteLoadGuard g = guard(
        cpuTime: () => cpu,
        compiler: CompilerWatch(there: () => there),
      );
      void look({Duration work = Duration.zero}) {
        clock = clock.add(const Duration(seconds: 10));
        cpu += work;
        g.check();
      }

      look();
      there = false;
      look();
      there = true;
      look();
      there = false;
      look();
      look(work: kSuiteLoadWorkCpu);
      look();
      g.watch.addLine(_start(8, 0, 'runs'));
      look();
      look();
      g.watch.addLine(_done(8, hidden: false));
      g.watch.addLine(jsonEncode(<String, Object?>{'type': 'done'}));
      look();
      look();
      expect(cuts, isEmpty);
    });

    test('加载已报错，其他用例都完成后才从完整的空闲窗口回收', () {
      final SuiteLoadGuard g = guard(cpuTime: () => cpu, recover: true);
      g.watch.addLine(loaderError(2));
      g.watch.addLine(_start(7, 0, '(tearDownAll)'));
      clock = clock.add(kSuiteLoadWorkWindow);
      g.check();
      expect(cuts, isEmpty);
      clock = clock.add(const Duration(seconds: 1));
      g.watch.addLine(_done(7, hidden: true));
      clock = clock.add(kSuiteLoadWorkWindow - const Duration(seconds: 1));
      g.check();
      expect(cuts, isEmpty);
      clock = clock.add(kSuiteLoadWorkWindow);
      g.check();
      g.check();
      expect(g.stalledAfter, kSuiteLoadWorkWindow);
      expect(cuts, <List<String>>[
        <String>['test/b_test.dart'],
      ]);
    });

    test('正常加载、另有加载、断言失败、收到 done 或未启用恢复时不提前结束', () {
      for (final String? line in <String?>[
        null,
        _start(8, 3, 'loading test/c.dart'),
        _error(2),
        '{"type":"done","success":false}',
        _done(2, hidden: true),
      ]) {
        final SuiteLoadGuard g = guard(cpuTime: () => cpu, recover: true);
        if (line != null && line != _error(2)) g.watch.addLine(loaderError(2));
        if (line != null) g.watch.addLine(line);
        clock = clock.add(kSuiteLoadWorkWindow);
        g.check();
        expect(cuts, isEmpty, reason: line);
      }
      final SuiteLoadGuard ordinary = guard(cpuTime: () => cpu);
      ordinary.watch.addLine(loaderError(2));
      clock = clock.add(kSuiteLoadWorkWindow);
      ordinary.check();
      expect(cuts, isEmpty);
    });

    test('报错后 CPU 活跃或读数中断不算完整空闲窗口', () {
      Duration? sample = Duration.zero;
      final SuiteLoadGuard g = guard(cpuTime: () => sample, recover: true);
      g.watch.addLine(loaderError(2));
      clock = clock.add(kSuiteLoadWorkWindow);
      sample = kSuiteLoadWorkCpu;
      g.check();
      sample = null;
      clock = clock.add(kSuiteLoadWorkWindow);
      g.check();
      sample = kSuiteLoadWorkCpu;
      g.check();
      expect(cuts, isEmpty);
      clock = clock.add(kSuiteLoadWorkWindow);
      g.check();
      expect(cuts, hasLength(1));
    });

    test('一直在用 CPU：再久没事件也不掐', () {
      final SuiteLoadGuard g = guard(cpuTime: () => cpu);
      for (int i = 0; i < 120; i++) {
        clock = clock.add(const Duration(seconds: 10));
        cpu += const Duration(seconds: 2);
        g.check();
      }
      expect(cuts, isEmpty, reason: '20 分钟的慢加载被当成卡死');
    });

    test('CPU 停了：从停的那一刻起满上限才掐，只报一次', () {
      final SuiteLoadGuard g = guard(cpuTime: () => cpu);
      for (int i = 0; i < 60; i++) {
        clock = clock.add(const Duration(seconds: 10));
        cpu += const Duration(seconds: 2);
        g.check();
      }
      clock = clock.add(kSuiteLoadStallLimit - const Duration(seconds: 1));
      g.check();
      expect(cuts, isEmpty);
      clock = clock.add(const Duration(seconds: 1));
      g.check();
      g.check();
      expect(cuts, <List<String>>[
        <String>['test/b_test.dart'],
      ]);
    });

    test('空转的 VM 定时器那点 CPU 不算在干活：攒不出一次「有进展」', () {
      final SuiteLoadGuard g = guard(cpuTime: () => cpu);
      for (
        Duration quiet = Duration.zero;
        quiet < kSuiteLoadStallLimit;
        quiet += const Duration(seconds: 10)
      ) {
        clock = clock.add(const Duration(seconds: 10));
        // 每分钟 0.6 秒：一个窗口里不到门槛，跨窗口累计早就超过了。
        cpu += const Duration(milliseconds: 100);
        g.check();
      }
      expect(cuts, hasLength(1));
      expect(
        kSuiteLoadWorkCpu.inMilliseconds * kSuiteLoadStallLimit.inMinutes,
        lessThan(
          const Duration(milliseconds: 100).inMilliseconds *
              6 *
              kSuiteLoadStallLimit.inMinutes *
              10,
        ),
      );
    });

    test('a CPU gap or counter rollback needs a fresh full idle interval', () {
      Duration? reading = const Duration(seconds: 30);
      final SuiteLoadGuard g = guard(cpuTime: () => reading);
      reading = null;
      clock = clock.add(kSuiteLoadStallLimit);
      g.check();
      reading = const Duration(seconds: 35);
      g.check();
      expect(cuts, isEmpty);
      clock = clock.add(kSuiteLoadStallLimit);
      reading = Duration.zero;
      g.check();
      expect(cuts, isEmpty);
      clock = clock.add(kSuiteLoadStallLimit);
      g.check();
      expect(cuts, hasLength(1));
    });

    test('quiet reports name active suites without echoing test output', () {
      final SuiteLoadGuard g = guard(cpuTime: () => cpu);
      const Duration threshold = Duration(minutes: 1);
      expect(g.watch.quietProgress(threshold), isNull);
      expect(g.watch.reportedFailure, isFalse);
      clock = clock.add(threshold);
      g.watch.noteWork();
      expect(g.watch.quietProgress(threshold), contains('test/b_test.dart'));
      g.watch.addLine(loaderError(2));
      expect(g.watch.reportedFailure, isTrue);
      expect(g.watch.quietProgress(threshold), isNull);
      clock = clock.add(threshold);
      expect(
        g.watch.quietProgress(threshold),
        isNot(contains('broken channel')),
      );
    });

    // 2026-12-31：一条用例等一个没人给的回答，flutter 自己的 10 分钟上限到了才
    // 失败，会话机器唯一的槽被它占着，后面排了 11 个作业。
    test('加载完之后用例卡住：没有事件也不用 CPU 满上限就报出它，只报一次；'
        '在用 CPU 的不算', () {
      String event(Map<String, Object?> e) => jsonEncode(e);
      final List<List<String>> hung = <List<String>>[];
      final SuiteLoadGuard g = SuiteLoadGuard(
        watch: watch(),
        every: const Duration(days: 1),
        onStall: cuts.add,
        onHung: hung.add,
        cpuTime: () => cpu,
      );
      addTearDown(g.stop);
      void begin(int id, String name) => g.watch.addLine(
        event(<String, Object?>{
          'type': 'testStart',
          'test': <String, Object?>{'id': id, 'suiteID': 0, 'name': name},
        }),
      );
      g.watch.addLine(
        event(<String, Object?>{
          'type': 'suite',
          'suite': <String, Object?>{'id': 0, 'path': 'test/a_test.dart'},
        }),
      );
      begin(1, 'waits for an answer');
      clock = clock.add(kTestHungLimit - const Duration(seconds: 10));
      cpu += const Duration(seconds: 30);
      g.check();
      clock = clock.add(kTestHungLimit - const Duration(seconds: 1));
      g.check();
      expect(hung, isEmpty);
      clock = clock.add(const Duration(seconds: 1));
      g.check();
      clock = clock.add(kTestHungLimit);
      g.check();
      expect(hung, <List<String>>[
        <String>['test/a_test.dart: waits for an answer'],
      ]);
      expect(cuts, isEmpty, reason: '这不是加载停滞，不整个掐掉重跑');
      expect(
        testHungMessage(hung.single, kTestHungLimit, 1),
        contains('4 min'),
      );
      g.watch.addLine(
        event(<String, Object?>{
          'type': 'testDone',
          'testID': 1,
          'result': 'error',
        }),
      );
      expect(g.watch.reportedFailure, isTrue);
      g.check();
      clock = clock.add(kTestHungLimit);
      g.check();
      expect(hung, hasLength(1), reason: '没有用例在跑');
      begin(2, 'too');
      clock = clock.add(kTestHungLimit);
      g.check();
      expect(hung, hasLength(2));
    });

    test('读不到 CPU（没有 job：别的宿主、CI）：不判', () {
      final SuiteLoadGuard none = guard();
      expect(none.watching, isFalse);
      clock = clock.add(const Duration(hours: 1));
      none.check();
      expect(cuts, isEmpty);
      // 这一眼读不出来：这一眼不下结论。
      Duration? reading = Duration.zero;
      final SuiteLoadGuard g = guard(cpuTime: () => reading);
      expect(g.watching, isTrue);
      reading = null;
      clock = clock.add(const Duration(hours: 1));
      g.check();
      expect(cuts, isEmpty);
    });
  });

  test('读事件文件出错不是这次运行的错：下一次轮询再读', () {
    final Directory dir = Directory.systemTemp.createTempSync('fushi_load_');
    addTearDown(() => dir.deleteSync(recursive: true));
    // 路径上是个目录：existsSync 为 false；换成打不开的文件名同理不抛。
    final SuiteLoadGuard guard = SuiteLoadGuard(
      watch: watch(),
      onStall: (_) {},
      cpuTime: null,
    );
    JsonReportTail(File(dir.path), guard).pump();
    JsonReportTail(File('${dir.path}/no/such/dir/r.jsonl'), guard).pump();
    final FunctionBody pump = DartSource.file(
      'tool/test_flow/suite_load_stall.dart',
    ).body('pump', owner: 'JsonReportTail');
    final List<MethodInvocation> accesses = nodesOf<MethodInvocation>(pump)
        .where(
          (MethodInvocation call) => receiverOf(call)?.toSource() == 'file',
        )
        .toList();
    expect(accesses, isNotEmpty);
    for (final MethodInvocation call in accesses) {
      final TryStatement? enclosing = call.thisOrAncestorOfType<TryStatement>();
      expect(enclosing, isNotNull, reason: 'pump 中的文件访问必须位于 try 块内');
      final TryStatement statement = enclosing!;
      expect(statement.catchClauses, isNotEmpty);
      expect(
        nodesOf<MethodInvocation>(statement.body),
        contains(call),
        reason: 'pump 里碰文件的调用必须都在 try 里',
      );
    }
  });

  test('真进程树里认得出 frontend_server，它没了也看得见', () async {
    final Directory dir = Directory.systemTemp.createTempSync('compiler');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File fake = File('${dir.path}/frontend_server_aot.sh')
      ..writeAsStringSync('sleep 60 & wait');
    final Process root = await Process.start('bash', <String>[
      '-c',
      'bash ${fake.path} & echo \$!; sleep 60',
    ]);
    final int child = int.parse(
      await root.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first,
    );
    addTearDown(() {
      Process.killPid(child, ProcessSignal.sigkill);
      root.kill(ProcessSignal.sigkill);
    });
    final CompilerWatch w = compilerWatchOf(root.pid)!;
    expect(w.lost(idle: true), isFalse);
    Process.killPid(child, ProcessSignal.sigkill);
    while (File('/proc/$child/cmdline').existsSync() &&
        File('/proc/$child/cmdline').readAsStringSync().isNotEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(w.lost(idle: true), isFalse);
    expect(w.lost(idle: true), isTrue);
  }, testOn: 'linux');

  test('每个本机测试入口都接了加载停滞的监视，并把自己的 job 的 CPU 读数交给它', () {
    for (final String entry in <String>[
      'tool/heavy.dart',
      'tool/pre_push_check.dart',
      'tool/flutter_test_failures.dart',
      // The scheduler's batches on this machine (heavy.dart --wait-max-min=10 / dist_test jobs).
      'tool/sched/sched_local_runner.dart',
    ]) {
      final DartSource source = DartSource.file(entry);
      final List<Expression> guards = callsNamed(source.unit, 'SuiteLoadGuard');
      expect(guards, isNotEmpty, reason: entry);
      expect(
        callsNamed(source.unit, 'loadStallMessage'),
        isNotEmpty,
        reason: entry,
      );
      for (final Expression guard in guards) {
        expect(
          namedArgumentOf(guard, 'compiler')?.toSource(),
          startsWith('compilerWatchOf('),
          reason: '$entry 看不见编译进程被杀',
        );
        final Expression cpu = namedArgumentOf(guard, 'cpuTime')!;
        expect(
          cpu.toSource(),
          matches(RegExp(r'^\w+\??\.cpuTime\b')),
          reason: '$entry 没把 job 的 CPU 读数交给监视：它就只能看事件，慢加载会被当成卡死',
        );
      }
    }
  });

  test('报出来的话带套件名与上限', () {
    expect(
      loadStallMessage(<String>['test/b_test.dart'], kSuiteLoadStallLimit),
      allOf(
        contains('test/b_test.dart'),
        contains('${kSuiteLoadStallLimit.inMinutes} min'),
        contains('retrying once'),
      ),
    );
    expect(
      loadStallMessage(
        <String>['test/b_test.dart'],
        kSuiteLoadStallLimit,
        again: true,
      ),
      contains('not retried a second time'),
    );
  });

  // 2026-11-29：杀进程树曾有四份实现（heavy、dist 的本机 worker、dist 的准备步骤、
  // 这里），POSIX 上三份只杀根进程。2026-12-02 起步骤进程改由
  // test_flow/step_processes.dart 收：Windows 建进程即入 kill-on-close Job，
  // POSIX 每步一个进程组、结束时对整组 SIGTERM → 宽限 → SIGKILL（kill(-pgid)）。
  // 所以 fushi/tool 下杀进程只有这两处机制，别处不得自己杀。
  group('fushi/tool 下杀进程只走 killProcessTree 与 StepProcesses 两处机制', () {
    // 每处登记都写明它是哪一种机制；新增一处等于新增一种杀法，要先说清为什么
    // 不能收进这两处。
    const Map<String, String> sanctioned = <String, String>{
      'test_flow/suite_load_stall.dart':
          'killProcessTree：按当下的进程树杀（sched_exes 收掉卡死的套件）',
      'test_flow/step_processes.dart':
          'StepProcesses：步骤自己的进程组 / Job，结束时整组 SIGKILL',
    };
    test('别处不再自己调 taskkill / 发 SIGKILL', () {
      for (final String path in sanctioned.keys) {
        // 登记项不留空壳：文件没了或不再杀进程，就从表里删掉。
        final File f = File('tool/$path');
        expect(f.existsSync(), isTrue, reason: '登记的 $path 不存在');
        final String code = maskComments(f.readAsStringSync());
        expect(
          _startsKiller.hasMatch(code) ||
              code.contains('ProcessSignal.sigkill'),
          isTrue,
          reason: '登记的 $path 已不再杀进程，删掉这条登记',
        );
      }
      final List<String> own = <String>[];
      for (final File f
          in Directory('tool')
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart'))) {
        final String path = f.path.replaceAll(r'\', '/');
        if (sanctioned.keys.any(path.endsWith)) continue;
        // Comments masked; what counts is starting a killer, not naming
        // one (dist_plan.dart kDistBaselinePrograms lists taskkill as a
        // program tests may start: a registry, not a kill).
        final String code = maskComments(f.readAsStringSync());
        if (_startsKiller.hasMatch(code) ||
            code.contains('ProcessSignal.sigkill')) {
          own.add(path);
        }
      }
      expect(
        own,
        isEmpty,
        reason:
            '这些文件自己杀进程：改用 killProcessTree 或经 StepProcesses 起步骤进程（$sanctioned）',
      );
    });

    test('只收底下的 flutter_tester，别的进程不动', () async {
      final Directory dir = Directory.systemTemp.createTempSync('fushi_hung_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final String tester = '${dir.path}/flutter_tester';
      // bash，不是 sleep：Ubuntu 25.10 起（CI 是 26.04）/bin/sleep 是合一的 coreutils 程序，按
      // argv[0] 认功能，改了名就立刻退出。
      File('/bin/bash').copySync(tester);
      Process.runSync('chmod', <String>['+x', tester]);
      const String waits = 'read -t 60';
      final Process other = await Process.start(tester, <String>['-c', waits]);
      final Process p = await Process.start('sh', <String>[
        '-c',
        '"$tester" -c "$waits"; echo "ended \$?"',
      ]);
      addTearDown(() {
        other.kill(ProcessSignal.sigkill);
        p.kill(ProcessSignal.sigkill);
      });
      while (descendantPids(p.pid, processTable()).isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(endTestersUnder(p.pid), 1);
      expect(
        await p.stdout.transform(utf8.decoder).join(),
        contains('ended 143'),
      );
      expect(endTestersUnder(p.pid), 0);
      expect(
        processTable().any(((int, int) e) => e.$1 == other.pid),
        isTrue,
        reason: '别的运行的',
      );
    }, skip: Platform.isLinux ? false : '要一个能改名的 bash');

    test('真的 flutter test：收掉卡住那份的 flutter_tester，它按名字记失败，'
        '后面的照跑', () async {
      final String? flutter = Platform.environment['FLUTTER_ROOT'];
      if (flutter == null) {
        markTestSkipped('要由 flutter test 起');
        return;
      }
      final Directory dir = Directory.systemTemp.createTempSync('fushi_hung_');
      addTearDown(() => dir.deleteSync(recursive: true));
      const String head =
          "import 'dart:async';\n"
          "import 'package:flutter_test/flutter_test.dart';\n";
      final File hangs = File('${dir.path}/a_test.dart')
        ..writeAsStringSync(
          "${head}void main() => test('hangs', "
          '() => Completer<void>().future, timeout: Timeout.none);\n',
        );
      final File next = File('${dir.path}/b_test.dart')
        ..writeAsStringSync("${head}void main() => test('next', () {});\n");
      final Process p = await Process.start(
        '$flutter/bin/flutter${Platform.isWindows ? '.bat' : ''}',
        <String>[
          'test',
          '--no-pub',
          '--concurrency=1',
          '--reporter=json',
          hangs.path,
          next.path,
        ],
        runInShell: Platform.isWindows,
      );
      addTearDown(() => killProcessTree(p.pid));
      unawaited(p.stderr.drain<void>());
      final SuiteLoadWatch seen = SuiteLoadWatch(hungLimit: Duration.zero);
      final List<String> results = <String>[];
      final Map<Object?, Object?> names = <Object?, Object?>{};
      int ended = 0;
      await for (final String line
          in p.stdout.transform(utf8.decoder).transform(const LineSplitter())) {
        if (!line.startsWith('{')) continue;
        seen.addLine(line);
        final Map<String, Object?> e = jsonDecode(line) as Map<String, Object?>;
        if (e['type'] == 'testStart') {
          final Map<String, Object?> t = e['test']! as Map<String, Object?>;
          names[t['id']] = t['name'];
          if (t['name'] == 'hangs') {
            expect(seen.hung().single, endsWith('a_test.dart: hangs'));
            ended = endTestersUnder(p.pid);
          }
        }
        if (e['type'] == 'testDone' && e['hidden'] != true) {
          results.add('${names[e['testID']]} ${e['result']}');
        }
      }
      expect(ended, 1);
      expect(results, <String>['hangs error', 'next success']);
      expect(await p.exitCode, isNot(0));
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('真的把整棵树收掉：外壳连同它起的子进程', () async {
      // 外壳起一个睡 60 秒的子进程；杀外壳的 pid，子进程也得没。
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
      // SIGKILL 是异步的：外壳先被收掉时，子进程可能还在内核里退出（或在读进程表与
      // 读 /proc 之间刚消失）。等「一个都不剩」这个状态；时限远小于子进程自己睡的
      // 60 秒，没被杀的子进程照样判红。
      await untilReal(
        () => <int>{
          for (final (int pid, int _) in processTable())
            if (!_isZombie(pid)) pid,
        }.intersection(before.toSet()).isEmpty,
        what: '外壳的子进程 $before 没有被一起收掉',
        timeout: const Duration(seconds: 20),
        interval: const Duration(milliseconds: 100),
      );
    });
  });
}
