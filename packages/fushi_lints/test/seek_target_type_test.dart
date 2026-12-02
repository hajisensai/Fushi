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
/// 编译期挡住（本文件第一组用**真实的** `seek_target.dart` 解析、断言它们编不过）；
/// 类型挡不住的只剩 `Object.==`（`fushi_seek_landing_guess` 的
/// `trackerTargetArithmetic`）与取数出口 `issuedPosition` 的读
/// （`fushi_seek_target_unwrap`）。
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

  test('SeekTargetMs 的合法用法编得过：构造、文本、受控出口', () async {
    final _TypeTest t = _TypeTest();
    t.setUp();
    try {
      const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';

String f(int pos) {
  const SeekTargetMs t = SeekTargetMs(5000, fileIndex: 1);
  final ({int fileIndex, int positionMs}) at = t.issuedPosition;
  return '\$t \${at.positionMs + pos}';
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

  // 最佳已知位置出口的回退值不由调用方给（实时位置在构造 `SeekTracker` 时绑定）：
  // 塞哨兵换回在途目标的写法编不过。用**真实的** `seek_tracker.dart` 断言；给出口加回
  // 回退参数，这组就红。
  const Map<String, String> sentinels = <String, String>{
    'bestKnownPosition with a null fallback':
        'final int? x = s.bestKnownPosition<int?>(null); '
        'return x != null && pos >= x - 300;',
    'bestKnownPosition with a fallback':
        'return pos >= s.bestKnownPosition(-1) - 300;',
    'peek with a sentinel': 'return pos >= s.peek(-1) - 300;',
  };
  for (final MapEntry<String, String> m in sentinels.entries) {
    test('SeekTracker 的最佳已知位置出口塞哨兵编不过：${m.key}', () async {
      final _TrackerTest t = _TrackerTest();
      t.setUp();
      try {
        final String src =
            '''
import 'seek_tracker.dart';

bool f(SeekTracker<int> s, int pos) {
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

  // 唯一还收位置实参的 `reconcile`（位置流的入口）：实参的某个值来源是常量（直写、经
  // const / 局部变量、条件的一支）、只被写成过常量的字段，或把它撕下来，都记成一次在途
  // 目标取数；位置流里的值（参数、由位置流改写的字段，其声明初值不算）与绑定来源的两个
  // 出口不报。
  defineRuleTests<_TrackerTest>(
    _TrackerTest.new,
    <String, RuleCase<_TrackerTest>>{
      'reconcileSentinel_reported_streamValue_clean': (_TrackerTest t) async {
        const String src = '''
import 'seek_tracker.dart';

class Probe {
  final SeekTracker<int> s = SeekTracker<int>(livePositionMs: () => 0);
  int _pos = 0;
  bool a(int pos) => pos >= s.reconcile(-1) - 300;
  bool b(int pos) {
    const int sentinel = 0;
    final int probe = sentinel;
    return pos >= s.reconcile(probe) - 300;
  }
  int _never = 0;
  int c(bool x, int pos) => s.reconcile(x ? -1 : pos);
  int Function(int) d() => s.reconcile;
  int e() => s.reconcile(_never);
  void onPosition(int pos) {
    _pos = pos;
    _never = -1;
  }
  int clean(int pos) =>
      s.reconcile(pos) + s.reconcile(_pos) + s.peek() + s.bestKnownPosition();
}
''';
        final String path = t.writePackageFile(_videoFile, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 's.reconcile(-1)'),
          t.lintAt(src, 's.reconcile(probe)'),
          t.lintAt(src, 's.reconcile(x ? -1 : pos)'),
          t.lintAt(src, 'reconcile;', length: 9),
          t.lintAt(src, 's.reconcile(_never)'),
        ]);
      },
    },
  );

  defineRuleTests<_SeekEqualityTest>(
    _SeekEqualityTest.new,
    <String, RuleCase<_SeekEqualityTest>>{
      // `==` 来自 Object、类型挡不住：目标与任何东西比相等都报（恒为身份比较）。
      'targetEquality_reported': (_SeekEqualityTest t) async {
        const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';

bool f(SeekTargetMs t, SeekTargetMs? u, int pos) =>
    pos == t || u != t || t == u;
''';
        final String path = t.writePackageFile(_videoFile, src);
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, 'pos == t'),
          t.lintAt(src, 'u != t'),
          t.lintAt(src, 't == u'),
        ]);
      },
    },
  );

  test('取数登记跟着类型走：作用域是全部挂载包、kind 只有一个', () {
    expect(SeekTargetUnwrap.ledger.coversEveryMount, isTrue);
    expect(SeekTargetUnwrap.ledger.kinds, <String>{
      SeekTargetUnwrap.issuedPositionRead,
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
    // 只打印不算。
    'issuedPositionReads_reported_constructAndPrint_clean':
        (_UnwrapTest t) async {
          const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';

int f(SeekTargetMs t, SeekTargetMs? u, Object o) {
  final int a = t.issuedPosition.positionMs;
  final int? b = u?.issuedPosition.fileIndex;
  if (o case SeekTargetMs(:final issuedPosition)) return issuedPosition.positionMs;
  if (o case SeekTargetMs(issuedPosition: (positionMs: final int ms, fileIndex: _))) {
    return ms;
  }
  print(SeekTargetMs(a + (b ?? 0)));
  return a;
}
''';
          final String path = t.writePackageFile(_audioFile, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'issuedPosition.positionMs;', length: 14),
            t.lintAt(src, 'issuedPosition.fileIndex', length: 14),
            t.lintAt(src, ':final issuedPosition'),
            t.lintAt(
              src,
              'issuedPosition: (positionMs: final int ms, fileIndex: _)',
            ),
          ]);
        },
    // 账上登记的文件按额度放行。
    'allowance_exact_clean': (_UnwrapTest t) async {
      const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';

int f(SeekTargetMs t) => t.issuedPosition.positionMs;
''';
      final String path = t.writePackageFile(_coordinatorFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[]);
    },
    // 多读一处，这个文件的读全部报出（额度不自动涨）。
    'allowance_overflow_reported': (_UnwrapTest t) async {
      const String src = '''
import 'package:fushi_core/src/utils/seek_target.dart';

int f(SeekTargetMs t) => t.issuedPosition.positionMs;
int g(SeekTargetMs t) => t.issuedPosition.fileIndex;
''';
      final String path = t.writePackageFile(_coordinatorFile, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'issuedPosition.positionMs', length: 14),
        t.lintAt(src, 'issuedPosition.fileIndex', length: 14),
      ]);
    },
  });
}

/// seek 规则作用域里、账本没有豁免的文件（app 包）。
const String _videoFile = 'lib/src/media/video/seek_target_probe.dart';

/// fushi_audio 里、seek 规则作用域外的文件。
const String _audioFile = 'lib/src/audiobook/seek_target_probe.dart';

/// 取数登记账上有 1 处额度的文件（fushi_audio）。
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
