import 'dart:io';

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

  group('按「类型 + 成员名」定位（BUG-5876）', () {
    final DartSource members = DartSource('''
class Host {
  Host(this.x);
  Host.named() : x = 0;
  // final int x = 9;
  final int x;
  static const int limit = 3;
  int get value => x;
  set value(int v) {}
  /// Docs mention twice().
  @override
  String toString() => 'Host';
}
extension HostX on Host {
  int twice() => x * 2;
}
final int topLevel = 1;
''');

    test('字段 / 构造器 / getter 与 setter / 扩展成员 / 顶层量都按名字取到', () {
      expect(
        members.declarationCode('x', owner: 'Host'),
        contains('final int x;'),
      );
      expect(
        members.declarationCode('limit', kind: DeclKind.field),
        'static const int limit = 3;',
      );
      expect(members.declarationCode('Host.named'), contains(': x = 0'));
      expect(members.declarationCode('Host'), 'Host(this.x);');
      expect(() => members.declaration('value'), throwsA(isA<TestFailure>()));
      expect(
        members.declarationCode('value', kind: DeclKind.getter),
        contains('=> x'),
      );
      expect(members.bodyCode('twice', owner: 'HostX'), contains('x * 2'));
      expect(members.declarationCode('topLevel'), 'final int topLevel = 1;');
      expect(members.typeCode('HostX'), startsWith('extension HostX on Host'));
      expect(
        members.declarationCode('toString', owner: 'Host'),
        "String toString() => 'Host';",
        reason: '不带文档注释与注解',
      );
    });

    test('库跟 part：成员挪进 part 文件也找得到；part 文件缺失就红', () {
      final Directory dir = Directory.systemTemp.createTempSync('dart_decl_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final String root = dir.path.replaceAll(r'\', '/');
      File('$root/shell.dart').writeAsStringSync(
        "part 'sub/a.part.dart';\nclass Shell { void stay() {} }\n",
      );
      Directory('$root/sub').createSync();
      File('$root/sub/a.part.dart').writeAsStringSync(
        "part of '../shell.dart';\n"
        'extension ShellMoved on Shell { void moved() { stay(); } }\n',
      );
      final DartSource lib = DartSource.library('$root/shell.dart');
      expect(lib.units, hasLength(2));
      expect(lib.bodyCode('moved', owner: 'ShellMoved'), contains('stay();'));
      expect(lib.pathOf(lib.body('moved')), '$root/sub/a.part.dart');
      File('$root/sub/a.part.dart').deleteSync();
      expect(
        () => DartSource.library('$root/shell.dart'),
        throwsA(isA<TestFailure>()),
      );
    });

    test('找不到时报出 lib/ 里的新落点（成员拆进别的 host 后守卫照着改入口）', () {
      final DartSource appModel = DartSource('class AppModel {}');
      expect(
        () => appModel.body('refreshAfterSyncRun', owner: 'AppModel'),
        throwsA(
          isA<TestFailure>().having(
            (TestFailure f) => f.message,
            'message',
            allOf(
              contains(
                'lib/src/sync/sync_host_assembly.dart 的 SyncHostAssembly',
              ),
              contains('DartSource.library'),
            ),
          ),
        ),
      );
    });
  });
}
