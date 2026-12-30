// 守卫：Row 里「Flexible … Spacer … 尾部控件」不许写。
//
// `Flexible`（loose）与 `Spacer` 平分剩余空间，`Flexible` 没用完的那份不会让给
// `Spacer`，而是留在行尾：尾部控件停在半路不贴边，标题也只拿到一半宽就被截断。
// 正确写法：前半段收进 `Expanded(child: Row(...))`，去掉 `Spacer`。
// `Spacer` 在最后一位（有意在右侧留白）不算。
//
// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

/// 未解析的树里 `Foo(...)` 是方法调用，`const Foo(...)` 是构造表达式，两种都认。
String? _widgetName(AstNode node) => switch (node) {
  MethodInvocation(target: null, :final SimpleIdentifier methodName) =>
    methodName.name,
  InstanceCreationExpression(:final ConstructorName constructorName) =>
    constructorName.type.name.lexeme,
  _ => null,
};

/// 摊平 `if` / `...[]`，得到实际的直接子级。
Iterable<AstNode> _flatten(CollectionElement e) sync* {
  switch (e) {
    case IfElement(:final thenElement, :final elseElement):
      yield* _flatten(thenElement);
      if (elseElement != null) yield* _flatten(elseElement);
    case SpreadElement(expression: ListLiteral(:final elements)):
      for (final CollectionElement c in elements) {
        yield* _flatten(c);
      }
    default:
      yield e;
  }
}

class _Scan extends RecursiveAstVisitor<void> {
  final List<int> offsets = <int>[];

  @override
  void visitListLiteral(ListLiteral node) {
    final List<String?> names = <String?>[
      for (final CollectionElement e in node.elements)
        for (final AstNode n in _flatten(e)) _widgetName(n),
    ];
    final int spacer = names.indexOf('Spacer');
    if (spacer >= 0 &&
        spacer < names.length - 1 &&
        names.contains('Flexible')) {
      offsets.add(node.offset);
    }
    super.visitListLiteral(node);
  }
}

List<int> flexibleSpacerRows(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _Scan scan = _Scan();
  unit.accept(scan);
  return <int>[
    for (final int o in scan.offsets) unit.lineInfo.getLocation(o).lineNumber,
  ];
}

void main() {
  test('判据：抓得到坏写法，放过行尾留白与 Expanded', () {
    String row(String children) => 'final w = Row(children: [$children]);';
    expect(
      flexibleSpacerRows(row('Flexible(child: a), const Spacer(), b')),
      hasLength(1),
    );
    expect(
      flexibleSpacerRows(row('if (x) ...[Flexible(child: a)], Spacer(), b')),
      hasLength(1),
    );
    expect(
      flexibleSpacerRows(row('Flexible(child: a), const Spacer()')),
      isEmpty,
    );
    expect(flexibleSpacerRows(row('Expanded(child: a), b')), isEmpty);
  });

  test('lib/ 里没有 Flexible 与 Spacer 混用的行', () {
    final List<String> bad = <String>[];
    for (final File f in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final String source = f.readAsStringSync();
      if (!source.contains('Spacer(') || !source.contains('Flexible(')) {
        continue;
      }
      bad.addAll(<String>[
        for (final int line in flexibleSpacerRows(source))
          '${f.path.replaceAll(r'\', '/')}:$line',
      ]);
    }
    expect(bad, isEmpty, reason: '前半段收进 Expanded(child: Row(...))，去掉 Spacer');
  });
}
