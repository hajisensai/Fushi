import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import 'control_dependence_scan.dart';

/// [controlDependencesOf] 的判定式自检：每种让调用变成「有条件 / 延后」的控制流
/// 都要记成依赖，透明结构不记。
void main() {
  /// `f` 的函数体里第一处 `target(…)` 的控制依赖种类（由内向外）。
  List<ControlDependenceKind> kindsOf(String body) {
    final CompilationUnit unit = parseDartUnit('Future<void> f() async $body');
    final FunctionBody fn = functionBodyNamed(unit, 'f')!;
    final MethodInvocation call = invocationsNamed(fn, 'target').first;
    return <ControlDependenceKind>[
      for (final ControlDependence d in controlDependencesOf(call, within: fn))
        d.kind,
    ];
  }

  group('无条件：透明结构不记依赖', () {
    test('函数体顶层的一条语句', () {
      expect(kindsOf('{ a(); target(); b(); }'), isEmpty);
    });

    test('赋值右侧、await、实参、普通块、try 体', () {
      expect(kindsOf('{ x = await g(target()); }'), isEmpty);
      expect(kindsOf('{ { target(); } }'), isEmpty);
      expect(kindsOf('{ try { target(); } catch (e) { a(); } }'), isEmpty);
    });

    test('之前的兄弟语句里在闭包 / 内层循环 / switch 里消化掉的跳转不算早退', () {
      expect(
        kindsOf('''{
          run(() { return; });
          for (final x in xs) { if (x) break; continue; }
          switch (y) { case 1: break; }
          target();
        }'''),
        isEmpty,
      );
    });

    test('if 的条件本身照常求值', () {
      expect(kindsOf('{ if (target()) a(); }'), isEmpty);
    });
  });

  group('有条件 / 延后：每种都记', () {
    test('if 的 then / else，嵌套门各记一层（由内向外）', () {
      expect(kindsOf('{ if (c) { target(); } }'), <ControlDependenceKind>[
        ControlDependenceKind.ifThen,
      ]);
      expect(kindsOf('{ if (c) target(); }'), <ControlDependenceKind>[
        ControlDependenceKind.ifThen,
      ]);
      expect(
        kindsOf('{ if (c) { a(); } else { target(); } }'),
        <ControlDependenceKind>[ControlDependenceKind.ifElse],
      );
      expect(
        kindsOf('{ if (a) { if (b) target(); } }'),
        <ControlDependenceKind>[
          ControlDependenceKind.ifThen,
          ControlDependenceKind.ifThen,
        ],
      );
    });

    test('catch / finally / 循环体 / switch case / 闭包 / assert', () {
      expect(
        kindsOf('{ try { a(); } catch (e) { target(); } }'),
        <ControlDependenceKind>[ControlDependenceKind.catchClause],
      );
      expect(
        kindsOf('{ try { a(); } finally { target(); } }'),
        <ControlDependenceKind>[ControlDependenceKind.finallyBlock],
      );
      expect(
        kindsOf('{ while (c) { target(); break; } }'),
        <ControlDependenceKind>[ControlDependenceKind.loop],
      );
      expect(
        kindsOf('{ for (final x in xs) target(); }'),
        <ControlDependenceKind>[ControlDependenceKind.loop],
      );
      expect(
        kindsOf('{ do { target(); } while (c); }'),
        <ControlDependenceKind>[ControlDependenceKind.loop],
      );
      expect(
        kindsOf('{ switch (i) { case 0: { target(); } } }'),
        contains(ControlDependenceKind.switchCase),
      );
      expect(
        kindsOf('{ Future.microtask(() { target(); }); }'),
        <ControlDependenceKind>[ControlDependenceKind.closure],
      );
      expect(kindsOf('{ assert(target()); }'), <ControlDependenceKind>[
        ControlDependenceKind.assertion,
      ]);
    });

    test('表达式级条件：三元、&& / || / ??、??=、?.', () {
      expect(kindsOf('{ c ? target() : null; }'), <ControlDependenceKind>[
        ControlDependenceKind.conditional,
      ]);
      expect(kindsOf('{ c && target(); }'), <ControlDependenceKind>[
        ControlDependenceKind.shortCircuit,
      ]);
      expect(kindsOf('{ x ??= target(); }'), <ControlDependenceKind>[
        ControlDependenceKind.shortCircuit,
      ]);
      expect(kindsOf('{ x?.m(target()); }'), <ControlDependenceKind>[
        ControlDependenceKind.nullAware,
      ]);
    });

    test('空安全短路沿整条选择子链传下去（实参 / 下标 / 右值都是条件执行）', () {
      for (final String body in <String>[
        '{ _x?.y.z(target()); }',
        '{ _x?.y.z.w(target()); }',
        '{ _x?.y().z(target()); }',
        '{ _x?.y!.z(target()); }',
        '{ _x?[0].z(target()); }',
        '{ _x?.y[target()]; }',
        '{ _x?.f(target()); }',
        '{ _x?.y.f!(target()); }',
        '{ _x?.y = target(); }',
        '{ _x?.y.z = target(); }',
        '{ _x?[0] = target(); }',
        '{ _x?.y.z += target(); }',
      ]) {
        expect(kindsOf(body), <ControlDependenceKind>[
          ControlDependenceKind.nullAware,
        ], reason: body);
      }
    });

    test('括号截断短路：(x?.y).z(…) 的实参照常求值；接收者本身照常求值', () {
      expect(kindsOf('{ (_x?.y).z(target()); }'), isEmpty);
      expect(kindsOf('{ target()?.y.z(a()); }'), isEmpty);
      expect(kindsOf('{ _x.y.z = target(); }'), isEmpty);
    });

    test('级联截断选择子链：_x?.y..z(…) 的实参照常求值，?.. 才是条件执行', () {
      // 级联段的链上一环取 chainReceiverOf（级联段为 null），不取 receiverOf：后者给的是
      // 级联目标 `_x?.y`，会把它的 `?.` 误当成沿链短路到 `..z(…)`。
      expect(kindsOf('{ _x?.y..z(target()); }'), isEmpty);
      expect(kindsOf('{ _x?.y..w..z(target()); }'), isEmpty);
      // `?..` 只记一层（由级联记，级联段自己的 isNullAware 报的是同一个 `?..`）。
      for (final String body in <String>[
        '{ _x?..z(target()); }',
        '{ _x?..y = target(); }',
        '{ _x?..y[target()]; }',
      ]) {
        expect(kindsOf(body), <ControlDependenceKind>[
          ControlDependenceKind.nullAware,
        ], reason: body);
      }
    });

    test('late 初始化式惰性求值，算条件执行；非 late 的照常', () {
      expect(
        kindsOf('{ late final int v = target(); use(v); }'),
        <ControlDependenceKind>[ControlDependenceKind.lateInitializer],
      );
      expect(kindsOf('{ late int v = g(target()); }'), <ControlDependenceKind>[
        ControlDependenceKind.lateInitializer,
      ]);
      expect(kindsOf('{ final int v = target(); }'), isEmpty);
    });

    test('调用之前能跳出的兄弟语句记早退（含外层块里的）', () {
      expect(
        kindsOf('{ if (c == null) return; target(); }'),
        <ControlDependenceKind>[ControlDependenceKind.earlyExit],
      );
      expect(
        kindsOf('{ if (c) throw StateError(""); target(); }'),
        <ControlDependenceKind>[ControlDependenceKind.earlyExit],
      );
      expect(
        kindsOf('{ try { a(); } catch (e) { return; } { target(); } }'),
        <ControlDependenceKind>[ControlDependenceKind.earlyExit],
      );
      expect(
        kindsOf('{ if (c) return; if (d) { target(); } }'),
        <ControlDependenceKind>[
          ControlDependenceKind.ifThen,
          ControlDependenceKind.earlyExit,
        ],
      );
    });
  });

  test('suspensionsBefore：只数本函数的 await，闭包里的不算', () {
    final CompilationUnit unit = parseDartUnit('''
Future<void> f() async {
  run(() async { await a(); });
  target();
  await b();
}
Future<void> g() async {
  await a();
  target();
}
''');
    for (final (String name, int count) in <(String, int)>[
      ('f', 0),
      ('g', 1),
    ]) {
      final FunctionBody body = functionBodyNamed(unit, name)!;
      final MethodInvocation call = invocationsNamed(body, 'target').single;
      expect(suspensionsBefore(call, within: body), hasLength(count));
    }
  });
}
