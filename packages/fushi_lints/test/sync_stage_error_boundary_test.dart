import 'package:fushi_lints/src/rules/sync_stage_error_boundary.dart';

import 'rule_test_base.dart';

/// 编排器库的公共骨架：编排器类、报告、统一边界函数、一个返回 Never 的抛错辅助。
const String _prelude = '''
import 'dart:async';

// dart:async 在每条用例里都用得上（否则 unused_import 混进期望）。
Completer<void>? keepAsync;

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

/// 锁闭包（形同 runExclusive / runExclusiveWithSyncStateApply）：不是迭代入口。
Future<T> runExclusive<T>(Future<T> Function() body) => body();

void _swallow(Object e) {}

external Stream<int> ticks();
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
    // 交给迭代入口的逐元素回调里的 catch 是逐条目的；走了边界算数，没走就红。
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
    // 复审变异实测的漏网写法 1：锁闭包只是把方法体换个地方写，里面整段 catch 再调
    // 边界也是方法级 catch（判据不按 catch 所在的语法层级）。
    'lockClosureCatch_viaBoundary_isMethodLevel':
        (SyncStageErrorBoundaryTest t) async {
          const String src =
              '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThing() async {
    await runExclusive(() async {
      try {
        await work();
      } catch (e) {
        _noteDimensionError(report, 'thing', e);
      }
    });
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              "catch (e) {\n        _noteDimensionError(report, 'thing', e);\n      }",
            ),
          ]);
        },
    // 局部函数同样不改变层级。
    'localFunctionCatch_isMethodLevel': (SyncStageErrorBoundaryTest t) async {
      const String src =
          '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThing() async {
    Future<void> step() async {
      try {
        await work();
      } catch (e) {
        _noteDimensionError(report, 'thing', e);
      }
    }

    await step();
  }
}
''';
      final String path = t.writePackageFile(_lib, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(
          src,
          "catch (e) {\n        _noteDimensionError(report, 'thing', e);\n      }",
        ),
      ]);
    },
    // 循环里的锁闭包：catch 仍在逐条目里，走了边界就不拦。
    'lockClosureInsideLoop_viaBoundary_clean':
        (SyncStageErrorBoundaryTest t) async {
          final String path = t.writePackageFile(_lib, '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThings(List<String> items) async {
    for (final String item in items) {
      await runExclusive(() async {
        try {
          await work();
        } catch (e) {
          _noteDimensionError(report, item, e);
        }
      });
    }
  }
}
''');
          await t.assertNoDiagnosticsInFile(path);
        },
    // 复审变异实测的漏网写法 2：Future.catchError 整段吞错，不是 catch 子句也一样是
    // catch 位点。
    'futureCatchError_methodLevel_reported':
        (SyncStageErrorBoundaryTest t) async {
          const String src =
              '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThing() async {
    await work().catchError((Object e) {
      report.noteError('thing', e);
    });
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              "(Object e) {\n      report.noteError('thing', e);\n    }",
            ),
          ]);
        },
    // onError 扩展 / then(onError:) / 拆下来的函数，方法级一律报（走了边界也一样）。
    'futureOnErrorThenOnErrorTearOff_methodLevel_reported':
        (SyncStageErrorBoundaryTest t) async {
          const String src =
              '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> a() async {
    await work().onError((Object e, StackTrace s) => _noteDimensionError(report, 'a', e));
  }

  Future<void> b() async {
    await work().then((_) {}, onError: (Object e) => report.noteError('b', e));
  }

  Future<void> c() async {
    await work().catchError(_swallow);
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              "(Object e, StackTrace s) => _noteDimensionError(report, 'a', e)",
            ),
            t.lintAt(src, "(Object e) => report.noteError('b', e)"),
            t.lintAt(src, '_swallow', occurrence: 1),
          ]);
        },
    'streamErrorCallbacks_methodLevel_reported':
        (SyncStageErrorBoundaryTest t) async {
          const String src =
              '''
$_prelude
extension Stages on SyncOrchestrator {
  void watch() {
    ticks().handleError((Object e) => report.noteError('h', e));
    ticks().listen((int _) {}, onError: (Object e) => report.noteError('l', e));
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, "(Object e) => report.noteError('h', e)"),
            t.lintAt(src, "(Object e) => report.noteError('l', e)"),
          ]);
        },
    // 逐条目里的错误回调：走边界或以抛结尾不拦，否则按 swallowed 报。
    'perItemCatchError_judgedLikeCatch': (SyncStageErrorBoundaryTest t) async {
      const String src =
          '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThings(List<String> items) async {
    for (final String item in items) {
      await work().catchError((Object e) => _noteDimensionError(report, item, e));
      await work().catchError((Object e) => throw Abort(e));
      await work().catchError((Object e) => report.noteError(item, e));
    }
  }
}
''';
      final String path = t.writePackageFile(_lib, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, '(Object e) => report.noteError(item, e)'),
      ]);
    },
    // ── 控制流判重抛（wave1e 复审变异 1）：任一路径正常离开即不是重抛 ──
    // 方法级「按条件 return、最后 rethrow」：return 那条路径吞了失败。
    'methodLevel_conditionalReturnThenRethrow_reported':
        (SyncStageErrorBoundaryTest t) async {
          const String src =
              '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThing() async {
    try {
      await work();
    } catch (e) {
      if (e is Abort) {
        report.noteError('thing', e);
        return;
      }
      rethrow;
    }
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              "catch (e) {\n      if (e is Abort) {\n        report.noteError('thing', e);\n        return;\n      }\n      rethrow;\n    }",
            ),
          ]);
        },
    // 逐条目里「按条件 continue、最后 rethrow」，continue 那条路径没经边界。
    'perItem_conditionalContinueThenRethrow_reported':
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
        if (e is Abort) {
          report.noteError(item, e);
          continue;
        }
        rethrow;
      }
    }
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              "catch (e) {\n        if (e is Abort) {\n          report.noteError(item, e);\n          continue;\n        }\n        rethrow;\n      }",
            ),
          ]);
        },
    // catchError 块体回调：有 return 的路径就是把失败换成正常值。
    'catchErrorBlock_conditionalReturn_reported':
        (SyncStageErrorBoundaryTest t) async {
          const String src =
              '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThing() async {
    await work().catchError((Object e) {
      if (e is Abort) return null;
      throw e;
    });
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              '(Object e) {\n      if (e is Abort) return null;\n      throw e;\n    }',
            ),
          ]);
        },
    // 自拟变体：逐条目里一条路径经边界，另一条路径 break 出循环没经边界——按路径判，
    // 不是「体里哪儿调过边界就算」。
    'perItem_boundaryOnOnePathOnly_reported':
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
        if (e is Abort) {
          _noteDimensionError(report, item, e);
          continue;
        }
        if (item.isEmpty) break;
        rethrow;
      }
    }
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              'catch (e) {\n        if (e is Abort) {\n          _noteDimensionError(report, item, e);\n          continue;\n        }\n        if (item.isEmpty) break;\n        rethrow;\n      }',
            ),
          ]);
        },
    // 自拟变体：带标签的 break 跳出 catch 体到外层循环，同样是正常离开。
    'perItem_labeledBreakOutOfCatch_reported':
        (SyncStageErrorBoundaryTest t) async {
          const String src =
              '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> syncThings(List<String> items) async {
    outer:
    for (final String item in items) {
      for (final String other in items) {
        try {
          await work();
        } catch (e) {
          if (other.isEmpty) break outer;
          _noteDimensionError(report, item, e);
        }
      }
    }
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              'catch (e) {\n          if (other.isEmpty) break outer;\n          _noteDimensionError(report, item, e);\n        }',
            ),
          ]);
        },
    // 自拟变体（反向）：所有路径都抛就不离开，与写成哪种语句无关——switch 各分支都抛、
    // 体内循环自己的 break、finally 里抛、if / else 两边都抛。
    'allPathsThrow_viaSwitchLoopFinallyIfElse_clean':
        (SyncStageErrorBoundaryTest t) async {
          final String path = t.writePackageFile(_lib, '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> a(List<String> items) async {
    try {
      await work();
    } catch (e) {
      for (final String item in items) {
        if (item.isEmpty) break;
      }
      switch (e) {
        case Abort():
          rethrow;
        default:
          throw Abort(e);
      }
    }
  }

  Future<void> b() async {
    try {
      await work();
    } catch (e) {
      try {
        report.noteError('b', e);
      } finally {
        _fail(e);
      }
    }
  }

  Future<void> c() async {
    try {
      await work();
    } catch (e) {
      if (e is Abort) {
        report.noteError('c', e);
        rethrow;
      } else {
        throw Abort(e);
      }
    }
  }
}
''');
          await t.assertNoDiagnosticsInFile(path);
        },
    // wave1f 复审变异：表达式内部的条件分支同样按求值路径判——条件表达式只有一支经
    // 边界；自拟同类：switch 表达式一支吞掉、`??` 右侧（左侧非空就不求值）、表达式体
    // 回调里的条件表达式。（边界返回 void，`&&` / `||` 的右侧放不进它。）
    'perItem_expressionBranchSwallows_reported':
        (SyncStageErrorBoundaryTest t) async {
          const String src =
              '''
$_prelude
Object? _seen(Object e) => null;

extension Stages on SyncOrchestrator {
  Future<void> a(List<String> items) async {
    for (final String item in items) {
      try {
        await work();
      } catch (e) {
        e is FormatException ? _swallow(e) : _noteDimensionError(report, item, e);
      }
    }
  }

  Future<void> b(List<String> items) async {
    for (final String item in items) {
      try {
        await work();
      } catch (e) {
        (switch (e) {
          FormatException() => _swallow(e),
          _ => _noteDimensionError(report, item, e),
        });
      }
    }
  }

  Future<void> c(List<String> items) async {
    for (final String item in items) {
      try {
        await work();
      } catch (e) {
        _seen(e) ?? _noteDimensionError(report, item, e);
      }
    }
  }

  Future<void> d(List<String> items) async {
    for (final String item in items) {
      await work().then<void>(
        (_) {},
        onError: (Object e) =>
            e is Abort ? _swallow(e) : _noteDimensionError(report, item, e),
      );
    }
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              'catch (e) {\n        e is FormatException ? _swallow(e) : _noteDimensionError(report, item, e);\n      }',
            ),
            t.lintAt(
              src,
              'catch (e) {\n        (switch (e) {\n          FormatException() => _swallow(e),\n          _ => _noteDimensionError(report, item, e),\n        });\n      }',
            ),
            t.lintAt(
              src,
              'catch (e) {\n        _seen(e) ?? _noteDimensionError(report, item, e);\n      }',
            ),
            t.lintAt(
              src,
              '(Object e) =>\n            e is Abort ? _swallow(e) : _noteDimensionError(report, item, e)',
            ),
          ]);
        },
    // 反向：每条求值路径都经边界或终止就不拦——条件表达式一支抛、一支经边界；边界在
    // 条件里（两支之前必经）；switch 表达式各支都经边界或抛。
    'perItem_expressionAllPathsNoted_clean':
        (SyncStageErrorBoundaryTest t) async {
          final String path = t.writePackageFile(_lib, '''
$_prelude
bool _after(void _) => true;

extension Stages on SyncOrchestrator {
  Future<void> a(List<String> items) async {
    for (final String item in items) {
      try {
        await work();
      } catch (e) {
        e is Abort ? throw Abort(e) : _noteDimensionError(report, item, e);
      }
    }
  }

  Future<void> b(List<String> items) async {
    for (final String item in items) {
      try {
        await work();
      } catch (e) {
        _after(_noteDimensionError(report, item, e)) ? _swallow(e) : _swallow(e);
      }
    }
  }

  Future<void> c(List<String> items) async {
    for (final String item in items) {
      try {
        await work();
      } catch (e) {
        (switch (e) {
          Abort() => _fail(e),
          _ => _noteDimensionError(report, item, e),
        });
      }
    }
  }
}
''');
          await t.assertNoDiagnosticsInFile(path);
        },
    // ── 错误回调按形参元素认（wave1e 复审变异 2）──
    // StreamSubscription.onError（形参 handleError: Function?）、Future.ignore（直接吞）、
    // timeout 的 onTimeout（把超时换成正常值）。
    'subscriptionOnErrorIgnoreOnTimeout_methodLevel_reported':
        (SyncStageErrorBoundaryTest t) async {
          const String src =
              '''
$_prelude
extension Stages on SyncOrchestrator {
  void watch() {
    ticks().listen((int _) {}).onError((Object e) {
      report.noteError('thing', e);
    });
  }

  void fireAndForget() {
    work().ignore();
  }

  /// 不像 [FutureExtensions.ignore]：注释里的引用不是代码，不判。
  Future<void> bounded() async {
    await work().timeout(Duration.zero, onTimeout: () {});
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              "(Object e) {\n      report.noteError('thing', e);\n    }",
            ),
            t.lintAt(src, 'ignore'),
            t.lintAt(src, '() {}'),
          ]);
        },
    // 自拟变体：runZonedGuarded / runZoned(onError:)（真实 SDK 签名）方法级吞错；
    // 回调 `=> throw` 的不离开。
    'zoneErrorHandlers_judgedByParameter':
        (SyncStageErrorBoundaryTest t) async {
          const String src =
              '''
$_prelude
extension Stages on SyncOrchestrator {
  void a() {
    runZonedGuarded(() {}, (Object e, StackTrace s) => report.noteError('a', e));
  }

  void b() {
    runZoned(() {}, onError: (Object e) {});
  }

  void c() {
    runZonedGuarded(() {}, (Object e, StackTrace s) => throw Abort(e));
  }
}
''';
          final String path = t.writePackageFile(_lib, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(
              src,
              "(Object e, StackTrace s) => report.noteError('a', e)",
            ),
            // 第 0 处是骨架里的 _swallow。
            t.lintAt(src, '(Object e) {}', occurrence: 1),
          ]);
        },
    // 自拟变体（反向）：dart:async 里不接失败的回调（onData、then 的 onValue、
    // whenComplete、catchError 的 test:）不是位点。
    'nonFailureCallbacks_notSites': (SyncStageErrorBoundaryTest t) async {
      const String src =
          '''
$_prelude
extension Stages on SyncOrchestrator {
  Future<void> a() async {
    ticks().listen((int _) {
      report.noteError('d', Abort());
    });
    await work().then((_) {});
    await work().whenComplete(() {});
    await work().catchError((Object e) => throw e, test: (Object e) => e is Abort);
  }
}
''';
      final String path = t.writePackageFile(_lib, src);
      await t.assertNoDiagnosticsInFile(path);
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
    patchSdkForAsyncAndJson();
  }

  /// 在编排器库里放一个 part，路径就是账本里登记过的 `peer_gaps.part.dart`。
  String writePeerGapsPart(String body) {
    writePackageFile(
      _lib,
      _prelude.replaceFirst(
        "import 'dart:async';\n",
        "import 'dart:async';\n\npart 'sync_orchestrator/peer_gaps.part.dart';\n",
      ),
    );
    return writePackageFile(
      'lib/src/sync/sync_orchestrator/peer_gaps.part.dart',
      '$_partOf$body',
    );
  }
}
