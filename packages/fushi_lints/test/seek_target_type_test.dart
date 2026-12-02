import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';
import 'package:analyzer_testing/analysis_rule/analysis_rule.dart'
    show PackageBuilder;
import 'package:fushi_lints/src/ledger/seek_landing_guess.dart';
import 'package:fushi_lints/src/ledger/seek_target_unwrap.dart';
import 'package:fushi_lints/src/rules/seek_landing_guess.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'rule_test_base.dart';

/// 在途 seek 目标的类型边界（架构重构 H4）。
///
/// fushi_core 的 `SeekTargetMs` 不是 `int`：「位置 vs 目标 ± 容差」这类写法由类型在
/// 编译期挡住（本文件前两组用**真实的** `seek_target.dart` / `seek_tracker.dart` 解析、
/// 断言它们编不过；最佳已知位置与实时位置同理，拍板台 review-pr4733-bestknown (a)）；
/// 类型挡不住的只剩 `Object.==`（`fushi_seek_landing_guess` 的
/// `trackerTargetArithmetic`）与唯一的取 int 出口 `BestKnownPositionMs.sinkMs` 的读
/// （`fushi_seek_target_unwrap`，纯语法计数）。
void main() {
  // 每一行都是「把目标当 int 用」：分别放进独立的函数体，断言每一行都有编译期错误。
  // 换回 `int` / 给 `SeekTargetMs` 加上算术、比较、`Comparable` 或隐式取值，这组就红。
  const Map<String, String> misuses = <String, String>{
    'subtract a tolerance': 'return pos >= t - 300;',
    'relational with int': 'return pos < t;',
    'int on the right': 'return pos >= t;',
    'num compareTo': 'return pos.compareTo(t) < 0;',
    'target compareTo': 'return t.compareTo(pos) < 0;',
    'relational between targets': 'return t > SeekTargetMs(pos);',
    'wrap in Duration': 'return Duration(milliseconds: t).compareTo(d) < 0;',
    'num conversion': 'return t.toDouble() > 0;',
    'unit conversion': 'return t ~/ 1000 == pos ~/ 1000;',
    'implicit int': 'final int x = t; return x > pos;',
    'private field from another library': 'return t._positionMs > pos;',
    'int field by name': 'return t.positionMs > pos;',
    'abs distance': 'return (pos - t).abs() < 300;',
  };
  for (final MapEntry<String, String> m in misuses.entries) {
    test('SeekTargetMs 当 int 用编不过：${m.key}', () async {
      final _TypeTest t = _TypeTest();
      t.setUp();
      try {
        final String src =
            '''
import 'package:fushi_core/src/utils/seek_target.dart';

bool f(SeekTargetMs t, int pos, Duration d) {
  ${m.value}
}
''';
        final String path = t.writePackageFile(_videoFile, src);
        final ResolvedUnitResult result = await t.resolveFile(path);
        final int line = src.indexOf(m.value);
        final List<Diagnostic> errors = <Diagnostic>[
          for (final Diagnostic d in result.diagnostics)
            if (d.severity == Severity.error &&
                d.offset >= line &&
                d.offset < line + m.value.length)
              d,
        ];
        expect(
          errors,
          isNotEmpty,
          reason: '`${m.value}` 应当编不过，实际诊断：${result.diagnostics}',
        );
      } finally {
        await t.tearDown();
      }
    });
  }

  test('SeekTargetMs 的合法用法编得过：构造、文本、报成最佳已知位置', () async {
    final _TypeTest t = _TypeTest();
    t.setUp();
    try {
      const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';

String f(int pos) {
  const SeekTargetMs t = SeekTargetMs(5000, fileIndex: 1);
  final BestKnownPositionMs at = BestKnownPositionMs.target(t);
  return '\$t \${at.fileIndex + pos}';
}
''';
      final String path = t.writePackageFile(_videoFile, src);
      final ResolvedUnitResult result = await t.resolveFile(path);
      expect(<Diagnostic>[
        for (final Diagnostic d in result.diagnostics)
          if (d.severity == Severity.error) d,
      ], isEmpty);
    } finally {
      await t.tearDown();
    }
  });

  // 拍板台 review-pr4733-bestknown (a)：最佳已知位置（在途时就是目标）、实时位置、
  // 在途目标是三个类型，「位置 vs 目标 ± 容差」编不过。用**真实的** `seek_tracker.dart`
  // 与 `seek_target.dart` 断言；复审漏网的探针（视频控制器 :1179-1182、有声书控制器
  // :1335-1338 那几种写法：getter 展开、Duration 形态、跨库的 effectivePosition、绑哨兵
  // 的 tracker）都在这里。给任何一个类型加回算术 / 比较 / 隐式取值，这组就红。
  const Map<String, String> livePairs = <String, String>{
    // 视频 :1179 / :1182：最佳已知位置 − 余量 vs 实时位置（含 getter 展开后的读）。
    'bestKnownPosition minus tolerance':
        'return live >= s.bestKnownPosition()! - 300;',
    // 视频 :1181：最佳已知位置与实时位置的距离。
    'peek distance': 'return (s.peek()! - live).abs() < 300;',
    // 有声书 :1338：Duration 形态。
    'Duration form':
        'return Duration(milliseconds: s.peek()!).compareTo(liveD) < 0;',
    // 有声书 :1335 / :1336：跨库的 effectivePosition（fushi_audio）。
    'effectivePosition minus tolerance': 'return live >= eff - 300;',
    'effectivePosition as Duration':
        'return Duration(milliseconds: eff).compareTo(liveD) < 0;',
    'reconcile vs live': 'return s.reconcile(LivePositionMs(live)) > live;',
    'compareTo': 'return s.peek()!.compareTo(live) < 0;',
    'typed live vs best known':
        'return LivePositionMs(live) >= s.bestKnownPosition()!;',
    'typed live minus best known':
        'return (LivePositionMs(live) - s.peek()!).abs() < 300;',
    'implicit int': 'final int x = s.peek()!; return x > live;',
    'num conversion': 'return s.peek()!.toDouble() > live;',
    'live position read back as int':
        'return LivePositionMs(live).positionMs > 0;',
    'private field from another library': 'return eff._positionMs > live;',
    // 构造时绑哨兵：报出来的仍是最佳已知位置类型。
    'sentinel-bound tracker':
        'final SeekTracker z = SeekTracker(livePositionMs: () => null); '
        'return live >= z.bestKnownPosition()! - 300;',
    'constant fed to reconcile':
        'return live >= s.reconcile(const LivePositionMs(-1)) - 300;',
  };
  for (final MapEntry<String, String> m in livePairs.entries) {
    test('最佳已知位置与实时位置写不出比较：${m.key}', () async {
      final _TrackerTest t = _TrackerTest();
      t.setUp();
      try {
        final String src =
            '''
import 'seek_tracker.dart';

bool f(SeekTracker s, int live, Duration liveD, BestKnownPositionMs eff) {
  ${m.value}
}
''';
        final String path = t.writePackageFile(_videoFile, src);
        final ResolvedUnitResult result = await t.resolveFile(path);
        final int line = src.indexOf(m.value);
        final List<Diagnostic> errors = <Diagnostic>[
          for (final Diagnostic d in result.diagnostics)
            if (d.severity == Severity.error &&
                d.offset >= line &&
                d.offset < line + m.value.length)
              d,
        ];
        expect(
          errors,
          isNotEmpty,
          reason: '`${m.value}` 应当编不过，实际诊断：${result.diagnostics}',
        );
      } finally {
        await t.tearDown();
      }
    });
  }

  test('三种位置的合法用法编得过：适配边界构造、调和、文件下标、诊断文本', () async {
    final _TrackerTest t = _TrackerTest();
    t.setUp();
    try {
      const String src = '''
import 'seek_tracker.dart';

String f(SeekTracker s, int raw) {
  final LivePositionMs live = LivePositionMs(raw, fileIndex: 1);
  final BestKnownPositionMs best = s.reconcile(live);
  final BestKnownPositionMs? peeked = s.peek();
  return '\$best \${best.fileIndex} \$peeked \${s.inFlight} '
      '\${live == LivePositionMs(raw)}';
}
''';
      final String path = t.writePackageFile(_videoFile, src);
      final ResolvedUnitResult result = await t.resolveFile(path);
      expect(<Diagnostic>[
        for (final Diagnostic d in result.diagnostics)
          if (d.severity == Severity.error) d,
      ], isEmpty);
    } finally {
      await t.tearDown();
    }
  });

  // 取裸 int 只经两个出口 getter：纯语法计数，按解析出的元素认。上面编不过的那些写法
  // 改走出口（`.sinkMs`）就各记一处；只留在类型里（调和、构造、文件下标、打印）不记。
  defineRuleTests<_TrackerTest>(
    _TrackerTest.new,
    <String, RuleCase<_TrackerTest>>{
      'bestKnownSink_reported_typedUses_clean': (_TrackerTest t) async {
        const String src = '''
import 'seek_tracker.dart';

class Probe {
  Probe(this._read);
  final int Function() _read;
  late final SeekTracker _seeks = SeekTracker(
    livePositionMs: () => LivePositionMs(_read()),
  );
  BestKnownPositionMs? get resume => _seeks.bestKnownPosition();

  bool a() => _read() >= _seeks.bestKnownPosition()!.sinkMs - 300;
  bool b() => (_seeks.peek()!.sinkMs - _read()).abs() < 300;
  bool c(Duration live) =>
      live.compareTo(Duration(milliseconds: resume?.sinkMs ?? 0)) >= 0;
  int? d(Object o) {
    if (o case BestKnownPositionMs(:final sinkMs)) return sinkMs;
    return null;
  }
  String clean(int raw) =>
      '\${_seeks.reconcile(LivePositionMs(raw))} \${resume?.fileIndex}';
}
''';
        final String path = t.writePackageFile(_videoFile, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'sinkMs - 300', length: 6),
          t.lintAt(src, 'sinkMs - _read()', length: 6),
          t.lintAt(src, 'sinkMs ?? 0', length: 6),
          t.lintAt(src, ':final sinkMs'),
        ]);
      },
    },
  );

  defineRuleTests<_SeekEqualityTest>(
    _SeekEqualityTest.new,
    <String, RuleCase<_SeekEqualityTest>>{
      // `==` 来自 Object、类型挡不住：目标 / 最佳已知位置与任何东西比相等都报（恒为
      // 身份比较）。实时位置之间的值相等不报（tracker 判位置流是否跟上落点用），判空
      // 不报。
      'targetEquality_reported': (_SeekEqualityTest t) async {
        const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';

bool f(
  SeekTargetMs t,
  SeekTargetMs? u,
  int pos,
  BestKnownPositionMs b,
  LivePositionMs l,
) =>
    pos == t ||
    u != t ||
    t == u ||
    b == l ||
    l != b ||
    l == l ||
    u == null ||
    (null) != u;
''';
        final String path = t.writePackageFile(_videoFile, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'pos == t'),
          t.lintAt(src, 'u != t'),
          t.lintAt(src, 't == u'),
          t.lintAt(src, 'b == l'),
          t.lintAt(src, 'l != b'),
        ]);
      },
    },
  );

  test('取数登记跟着类型走：作用域是全部挂载包、只有一个出口', () {
    expect(SeekTargetUnwrap.ledger.coversEveryMount, isTrue);
    expect(SeekTargetUnwrap.ledger.kinds, <String>{
      SeekTargetUnwrap.bestKnownSink,
    });
    expect(
      SeekLandingGuess.ledger.allowances.where(
        (a) => a.kind == SeekLandingGuess.trackerTargetArithmetic,
      ),
      isEmpty,
    );
  });

  defineRuleTests<_UnwrapTest>(_UnwrapTest.new, <String, RuleCase<_UnwrapTest>>{
    // 属性读、空安全读、pattern 解构（简写与具名）都算；解构出的局部变量再读、只构造、
    // 只读文件下标、只打印不算。在途目标与实时位置没有取数口（编不过，见上）。
    'sinkReads_reported_constructAndPrint_clean': (_UnwrapTest t) async {
      const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';

int f(BestKnownPositionMs p, BestKnownPositionMs? q, Object o) {
  final int a = p.sinkMs;
  final int? b = q?.sinkMs;
  if (o case BestKnownPositionMs(:final sinkMs)) return sinkMs;
  if (o case BestKnownPositionMs(sinkMs: final int ms)) return ms;
  print(BestKnownPositionMs.target(SeekTargetMs(a + (b ?? 0) + p.fileIndex)));
  return a;
}
''';
      final String path = t.writePackageFile(_audioFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'sinkMs;', length: 6),
        t.lintAt(src, 'sinkMs;', occurrence: 1, length: 6),
        t.lintAt(src, ':final sinkMs'),
        t.lintAt(src, 'sinkMs: final int ms'),
      ]);
    },
    // 账上登记的文件按额度放行。
    'allowance_exact_clean': (_UnwrapTest t) async {
      const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';

int f(BestKnownPositionMs a, BestKnownPositionMs b, BestKnownPositionMs c) =>
    a.sinkMs + b.sinkMs + c.sinkMs;
''';
      final String path = t.writePackageFile(_coordinatorFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[]);
    },
    // 多读一处，这个文件的读全部报出（额度不自动涨）。
    'allowance_overflow_reported': (_UnwrapTest t) async {
      const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';

int f(BestKnownPositionMs a, BestKnownPositionMs b, BestKnownPositionMs c) =>
    a.sinkMs + b.sinkMs + c.sinkMs;
int g(BestKnownPositionMs d) => d.sinkMs;
''';
      final String path = t.writePackageFile(_coordinatorFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'sinkMs + b', length: 6),
        t.lintAt(src, 'sinkMs + c', length: 6),
        t.lintAt(src, 'sinkMs;', length: 6),
        t.lintAt(src, 'sinkMs;', occurrence: 1, length: 6),
      ]);
    },
  });
}

/// seek 规则作用域里、账本没有豁免的文件（app 包）。
const String _videoFile = 'lib/src/media/video/seek_target_probe.dart';

/// fushi_audio 里、seek 规则作用域外的文件。
const String _audioFile = 'lib/src/audiobook/seek_target_probe.dart';

/// 取数登记账上有 3 处 `bestKnownSink` 额度的文件（fushi_audio，有声书协调器）。
const String _coordinatorFile = 'lib/src/audiobook/playback_coordinator.dart';

/// 真实的 `packages/fushi_core/lib/src/utils/seek_target.dart`（测试的工作目录是
/// `packages/fushi_lints`）：类型边界按仓库里的那份断言，不另抄一份。
final String _realSeekTarget = File(
  p.join('..', 'fushi_core', 'lib', 'src', 'utils', 'seek_target.dart'),
).readAsStringSync();

void _addCore(PackageBuilder core) =>
    core.addFile('lib/src/utils/seek_target.dart', _realSeekTarget);

/// 真实的 `fushi/lib/src/media/video/seek_tracker.dart`：最佳已知位置出口的签名按仓库
/// 里的那份断言。
final String _realSeekTracker = File(
  p.join(
    '..',
    '..',
    'fushi',
    'lib',
    'src',
    'media',
    'video',
    'seek_tracker.dart',
  ),
).readAsStringSync();

class _TrackerTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = SeekTargetUnwrapRule();
    final PackageBuilder core = newPackage('fushi_core');
    super.setUp();
    _addCore(core);
    // 真实 tracker 经 fushi_core 的入口 import / export `SeekTargetMs`。
    core.addFile(
      'lib/fushi_core.dart',
      "export 'src/utils/seek_target.dart';\n",
    );
    writePackageFile('lib/src/media/video/seek_tracker.dart', _realSeekTracker);
  }
}

class _TypeTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = SeekLandingGuessRule();
    final PackageBuilder core = newPackage('fushi_core');
    super.setUp();
    _addCore(core);
  }
}

class _SeekEqualityTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = SeekLandingGuessRule();
    final PackageBuilder core = newPackage('fushi_core');
    super.setUp();
    _addCore(core);
  }
}

class _UnwrapTest extends FushiRuleTest {
  @override
  String get packageDir => 'packages/fushi_audio';

  @override
  void setUp() {
    rule = SeekTargetUnwrapRule();
    final PackageBuilder core = newPackage('fushi_core');
    super.setUp();
    _addCore(core);
  }
}
