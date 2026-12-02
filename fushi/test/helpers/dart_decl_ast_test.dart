import 'package:analyzer/dart/ast/ast.dart'
    show Expression, FunctionBody, Statement;
import 'package:flutter_test/flutter_test.dart';

import 'dart_decl_ast.dart';

/// `dart_decl_ast.dart` 自身的契约：注释诱饵、注释掉的语句、同名歧义都骗不过它。
void main() {
  const String src = '''
// bool get gate => a || b;
/* bool get gate => a || b; */
bool get gate => a;

class A {
  bool _flag = false;
  void turn() {
    // _flag = true;
    /* _flag = true; */
    log('_flag = true;');
  }

  void dispose() {
    _flag = true;
    if (_flag) _note();
  }
}

class B {
  void dispose() {}
}

final List<String> schemes = <String>['image', 'dictmedia'];

void wire() {
  build(id: 'x.one', visible: (_) => gate);
  build(id: 'x.two', visible: never);
  ready();
  if (pending) {
    pending = false;
    _note();
  }
}
''';
  final DartSource dart = DartSource(src);

  test('前置注释诱饵不是声明：getter 取到的是真实现', () {
    expect(dart.functionsNamed('gate'), hasLength(1));
    expect(normalizeCode(dart.arrowExpression('gate').toSource()), 'a');
  });

  test('注释掉的赋值 / 串里的同文本都不算赋值', () {
    final FunctionBody turn = dart.body('turn');
    expect(hasAssignment(turn, '_flag', 'true'), isFalse);
    expect(hasStatement(turn, '_flag = true;'), isFalse);
    expect(dart.code(turn), isNot(contains('// _flag')));
    expect(dart.code(turn), contains("'_flag = true;'"), reason: '字符串原样');
  });

  test('同名声明要给 owner 消歧，给了就取对的那个', () {
    expect(() => dart.body('dispose'), throwsA(isA<TestFailure>()));
    final FunctionBody a = dart.body('dispose', owner: 'A');
    expect(hasAssignment(a, '_flag', 'true'), isTrue);
    expect(hasStatement(a, 'if (_flag) _note();'), isTrue);
    expect(hasStatement(dart.body('dispose', owner: 'B'), '_note();'), isFalse);
  });

  test('找不到声明 fail，不返回空', () {
    expect(() => dart.body('nope'), throwsA(isA<TestFailure>()));
  });

  test('初值、命名实参、语句次序', () {
    expect(
      normalizeCode(dart.initializer('schemes').toSource()),
      "<String>['image','dictmedia']",
    );
    final Map<String, Expression> two = dart.namedArgumentsOfCallWith(
      dart.unit,
      'id',
      "'x.two'",
    );
    expect(two['visible']!.toSource(), 'never');
    final Statement ready = singleStatement(dart.body('wire'), 'ready();');
    final List<Statement> after = statementsAfter(ready);
    expect(after, hasLength(1));
    expect(hasAssignment(after.single, 'pending', 'false'), isTrue);
    expect(countExpressions(dart.unit, '_note()'), 2);
  });

  test('级联段不是调用级联目标：`b..add(1)` 不算调用 b、`B..named(3)` 不算具名构造', () {
    final DartSource cascade = DartSource('''
void f() {
  b..add(1);
  b(2);
  x.b(4);
  B.named(3);
  B..named(5);
}
''');
    List<String> calls(String name) => <String>[
      for (final Expression e in callsNamed(cascade.unit, name)) e.toSource(),
    ];
    expect(calls('b'), <String>['b(2)', 'x.b(4)']);
    expect(calls('B'), <String>['B.named(3)']);
  });
}
