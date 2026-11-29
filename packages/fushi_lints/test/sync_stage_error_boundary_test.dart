import 'package:fushi_lints/src/rules/sync_stage_error_boundary.dart';

import 'rule_test_base.dart';

/// 编排器库的公共骨架：编排器类、报告、统一边界函数、一个返回 Never 的抛错辅助。
const String _prelude = '''
class Report {
  void noteError(String label, Object e) {}
  void _noteDimensionError(String label, Object e) {}
}

class SyncOrchestrator {
  final Report report = Report();
}

void _noteDimensionError(Report report, String label, Object error) {}

Never _fail(Object e) => throw e;

Future<void> work() async {}

class Abort {
  Abort([Object? message]);
}
''';

/// 不在任何账本条目里的库路径（主文件路径有大量登记，过期诊断会混进来）。
const String _lib = 'lib/src/sync/stage_lib.dart';

void main() {
  defineRuleTests<SyncStageErrorBoundaryTest>(SyncStageErrorBoundaryTest.new, <
    String,
    RuleCase<SyncStageErrorBoundaryTest>
  >{
    'methodLevelCatch_reportNoteError_reported':
        (SyncStageErrorBoundaryTest t) async {
          const String src =
              '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThing() async {
    try {
      await work();
    } catch (e) {
      report.noteError('thing', e);
    }
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              "catch (e) {\n      report.noteError('thing', e);\n    }",
            ),
          ]);
        },
    // 结构判：方法级 catch 走了统一边界也一样要登记（整段失败变成正常返回）。
    'methodLevelCatch_viaBoundary_stillReported':
        (SyncStageErrorBoundaryTest t) async {
          const String src =
              '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThing() async {
    try {
      await work();
    } on Exception catch (e) {
      _noteDimensionError(report, 'thing', e);
    }
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              'on Exception catch (e) {\n      _noteDimensionError(report, \'thing\', e);\n    }',
            ),
          ]);
        },
    'perItemCatch_viaBoundary_clean': (SyncStageErrorBoundaryTest t) async {
      final String path = t.writePackageFile(_lib, '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThings(List<String> items) async {
    for (final String item in items) {
      try {
        await work();
      } catch (e) {
        _noteDimensionError(report, item, e);
      }
    }
  }
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'perItemCatch_debugPrint_reported': (SyncStageErrorBoundaryTest t) async {
      const String src =
          '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThings(List<String> items) async {
    for (final String item in items) {
      try {
        await work();
      } catch (e) {
        print(e);
      }
    }
  }
}
''';
      final String path = t.writePackageFile(_lib, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'catch (e) {\n        print(e);\n      }'),
      ]);
    },
    // 「先按条件重抛、再 return」不算重抛：最后一句不是抛。
    'conditionalRethrowThenReturn_reported':
        (SyncStageErrorBoundaryTest t) async {
          const String src =
              '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThings(List<String> items) async {
    for (final String item in items) {
      try {
        await work();
      } catch (e) {
        if (e is Abort) rethrow;
        continue;
      }
    }
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              'catch (e) {\n        if (e is Abort) rethrow;\n        continue;\n      }',
            ),
          ]);
        },
    'endsInRethrowOrNever_clean': (SyncStageErrorBoundaryTest t) async {
      final String path = t.writePackageFile(_lib, '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> a() async {
    try {
      await work();
    } on Abort catch (e) {
      report.noteError('a', e);
      rethrow;
    }
  }

  Future<void> b() async {
    try {
      await work();
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> c() async {
    try {
      await work();
    } catch (e) {
      throw Abort('wrapped: \$e');
    }
  }
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // 闭包里的 catch 是逐条目的；在闭包里走了边界算数，没走就红。
    'closureCatch_isPerItem': (SyncStageErrorBoundaryTest t) async {
      const String src =
          '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThings(List<String> items) async {
    await Future.wait(items.map((String item) async {
      try {
        await work();
      } catch (e) {
        _noteDimensionError(report, item, e);
      }
    }));
    await Future.wait(items.map((String item) async {
      try {
        await work();
      } catch (e) {
        report.noteError(item, e);
      }
    }));
  }
}
''';
      final String path = t.writePackageFile(_lib, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(
          src,
          'catch (e) {\n        report.noteError(item, e);\n      }',
        ),
      ]);
    },
    // 同名的实例方法不是统一边界：按解析出的元素认，不按名字。
    'sameNamedMethod_isNotTheBoundary': (SyncStageErrorBoundaryTest t) async {
      const String src =
          '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThings(List<String> items) async {
    for (final String item in items) {
      try {
        await work();
      } catch (e) {
        report._noteDimensionError(item, e);
      }
    }
  }
}
''';
      final String path = t.writePackageFile(_lib, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(
          src,
          'catch (e) {\n        report._noteDimensionError(item, e);\n      }',
        ),
      ]);
    },
    'topLevelFunctionInLibrary_reported': (SyncStageErrorBoundaryTest t) async {
      const String src =
          '''
$_prelude
Future<bool> importThing() async {
  try {
    await work();
    return true;
  } catch (_) {
    return false;
  }
}
''';
      final String path = t.writePackageFile(_lib, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'catch (_) {\n    return false;\n  }'),
      ]);
    },
    // 没有编排器类的同步文件没有阶段体，不管。
    'libraryWithoutOrchestrator_clean': (SyncStageErrorBoundaryTest t) async {
      final String path = t.writePackageFile('lib/src/sync/other.dart', '''
Future<void> work() async {}

Future<bool> f() async {
  try {
    await work();
    return true;
  } catch (_) {
    return false;
  }
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'outsideSyncDir_notInScope': (SyncStageErrorBoundaryTest t) async {
      final String path = t.writePackageFile('lib/src/media/m.dart', '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThing() async {
    try {
      await work();
    } catch (e) {
      report.noteError('thing', e);
    }
  }
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // 账本按「文件 × 方法 × 个数」：peer_gaps.part.dart 登记了 _notePeerGapLive 一处。
    'allowance_exactCount_clean': (SyncStageErrorBoundaryTest t) async {
      final String part = t.writePeerGapsPart('''
extension PeerGaps on SyncOrchestrator {
  Future<void> _notePeerGapLive() async {
    try {
      await work();
    } catch (e) {
      _noteDimensionError(report, 'caps', e);
    }
  }
}
''');
      await t.assertNoDiagnosticsInFile(part);
    },
    'allowance_isPerMethod': (SyncStageErrorBoundaryTest t) async {
      const String body = '''
extension PeerGaps on SyncOrchestrator {
  Future<void> _notePeerGapLive() async {
    try {
      await work();
    } catch (e) {
      _noteDimensionError(report, 'caps', e);
    }
  }

  Future<void> _other() async {
    try {
      await work();
    } catch (e) {
      report.noteError('other', e);
    }
  }
}
''';
      final String part = t.writePeerGapsPart(body);
      final String src = '$_partOf$body';
      await t.assertDiagnosticsInFile(part, <ExpectedDiagnostic>[
        t.lintAt(
          src,
          "catch (e) {\n      report.noteError('other', e);\n    }",
        ),
      ]);
    },
    'allowance_exceeded_allReported': (SyncStageErrorBoundaryTest t) async {
      const String body = '''
extension PeerGaps on SyncOrchestrator {
  Future<void> _notePeerGapLive() async {
    try {
      await work();
    } catch (e) {
      _noteDimensionError(report, 'a', e);
    }
    try {
      await work();
    } catch (e) {
      _noteDimensionError(report, 'b', e);
    }
  }
}
''';
      final String part = t.writePeerGapsPart(body);
      final String src = '$_partOf$body';
      await t.assertDiagnosticsInFile(part, <ExpectedDiagnostic>[
        t.lintAt(
          src,
          "catch (e) {\n      _noteDimensionError(report, 'a', e);\n    }",
        ),
        t.lintAt(
          src,
          "catch (e) {\n      _noteDimensionError(report, 'b', e);\n    }",
        ),
      ]);
    },
    'allowance_unused_isStale': (SyncStageErrorBoundaryTest t) async {
      final String part = t.writePeerGapsPart('''
extension PeerGaps on SyncOrchestrator {
  Future<void> _notePeerGapLive() async {
    await work();
  }
}
''');
      await t.assertDiagnosticsInFile(part, <ExpectedDiagnostic>[
        t.staleAllowance(),
      ]);
    },
  });
}

const String _partOf = "part of '../stage_lib.dart';\n\n";

class SyncStageErrorBoundaryTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = SyncStageErrorBoundaryRule();
    super.setUp();
  }

  /// 在编排器库里放一个 part，路径就是账本里登记过的 `peer_gaps.part.dart`。
  String writePeerGapsPart(String body) {
    writePackageFile(
      _lib,
      "part 'sync_orchestrator/peer_gaps.part.dart';\n\n$_prelude",
    );
    return writePackageFile(
      'lib/src/sync/sync_orchestrator/peer_gaps.part.dart',
      '$_partOf$body',
    );
  }
}
