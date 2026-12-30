import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// 页头必须是 Column.children 的直接成员，且紧挨着正文 Expanded。
/// 只检查同一个列表中的兄弟，页头内部或别的 Column 中的 Expanded 不算。
bool _followedByContent(FunctionBody library, Expression header) {
  final AstNode? children = header.parent;
  if (children is! ListLiteral) return false;
  if (!callsNamed(library, 'Column').any(
    (Expression column) => namedArgumentOf(column, 'children') == children,
  )) {
    return false;
  }
  final int next = children.elements.indexOf(header) + 1;
  if (next == 0 || next >= children.elements.length) return false;
  final CollectionElement sibling = children.elements[next];
  return sibling is Expression &&
      callsNamed(sibling, 'Expanded').contains(sibling);
}

List<String> _libraryHeaderGuardProblems(FunctionBody library) {
  final Expression header = callsNamed(library, 'FushiPageHeader').singleWhere(
    (Expression call) => switch (call) {
      MethodInvocation() =>
        receiverOf(call)?.toSource() == 'FushiPageHeader' &&
            call.methodName.name == 'customTitle',
      InstanceCreationExpression() =>
        constructedNameOf(call).constructor == 'customTitle',
      _ => false,
    },
  );
  final List<String> problems = <String>[];
  // 分区页签在游戏外壳的浮动工具栏里，页头主位必须零高度，避免留下空白带。
  if (namedArgumentOf(header, 'title')?.toSource() !=
      'const SizedBox.shrink()') {
    problems.add('missing segmented title');
  }
  if (!_followedByContent(library, header)) {
    problems.add('missing adjacent content');
  }
  if (namedArgumentNodes(header, 'actions').isNotEmpty) {
    problems.add('header actions must stay empty');
  }
  // 统计归首页，捕获入口归工作台页签；即便绕开 actions 也不能在页头回潮。
  final Set<String> taps = namedArgumentNodes(
    header,
    'onTap',
  ).expand(identifiersIn).toSet();
  if (taps.contains('_openStatistics')) {
    problems.add('statistics action must not appear');
  }
  if (taps.contains('_showMonitor')) {
    problems.add('duplicate capture action');
  }
  return problems;
}

/// 用合法的 Dart 声明独立构造变异，走与生产守卫完全相同的查询。
List<String> _checkExample({
  String title = 'const SizedBox.shrink()',
  String arguments = '',
  String content = 'Expanded(child: body)',
  String layout = 'Column',
}) {
  final DartSource example = DartSource('''
Widget _buildLibrary(BuildContext context) {
  return $layout(
    children: <Widget>[
      FushiPageHeader.customTitle(
        title: $title,
        $arguments
      ),
      $content,
    ],
  );
}
''');
  return _libraryHeaderGuardProblems(example.body('_buildLibrary'));
}

void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/home_game_page.dart',
  );
  final FunctionBody library = page.body(
    '_buildLibrary',
    owner: '_HomeGamePageState',
  );
  final Set<String> names = <String>{
    for (final CompilationUnit unit in page.units) ...<String>{
      ...identifiersIn(unit),
      for (final ClassDeclaration type in nodesOf<ClassDeclaration>(unit))
        type.namePart.typeName.lexeme,
    },
  };

  group('游戏库页顶部收敛为紧凑会话状态带', () {
    test('两张总览大卡已删除', () {
      expect(
        names,
        isNot(contains('_CaptureOverviewCard')),
        reason: '捕获总览大卡应已被状态带替代',
      );
      expect(
        names,
        isNot(contains('_DiagnosticsOverviewCard')),
        reason: '诊断细节归诊断页',
      );
    });

    test('存在状态带且整条 onTap 进入捕获工作台', () {
      final Expression strip = callsNamed(
        variableInitializerIn(library, 'statusStrip'),
        '_CaptureStatusStrip',
      ).single;
      expect(
        namedArgumentOf(strip, 'onOpen')?.toSource(),
        '_showMonitor',
        reason: '状态带点击必须走 _showMonitor（捕获工作台）',
      );
      final Expression card = callsNamed(
        page.body('build', owner: '_CaptureStatusStrip'),
        'FushiCard',
      ).single;
      expect(
        namedArgumentOf(card, 'key')?.toSource(),
        'HomeGamePage.captureStatusKey',
        reason: '状态带须挂稳定 Key 供测试与焦点驱动定位',
      );
      expect(namedArgumentOf(card, 'onTap')?.toSource(), 'onOpen');
    });

    test('库页顶部不再放与页签冗余的捕获图标钮', () {
      expect(
        _libraryHeaderGuardProblems(library),
        isEmpty,
        reason: '页头不得挂统计动作（已收敛到首页），也不得让捕获入口回潮',
      );
    });

    test('页头与正文必须是同一 Column 的相邻子项，不能拿嵌套的 Expanded 顶替', () {
      expect(_checkExample(), isEmpty);
      for (final String content in <String>[
        'SizedBox(), Expanded(child: body)',
        'Column(children: [Expanded(child: body)])',
        'Text("Expanded(child: body)")',
      ]) {
        expect(_checkExample(content: content), <String>[
          'missing adjacent content',
        ]);
      }
      expect(_checkExample(layout: 'Row'), <String>[
        'missing adjacent content',
      ]);
    });

    test('动作守卫能识别标题替换、统计与捕获入口回潮', () {
      expect(_checkExample(title: 'Text(label)'), <String>[
        'missing segmented title',
      ]);
      expect(_checkExample(arguments: 'actions: <Widget>[],'), <String>[
        'header actions must stay empty',
      ]);
      expect(
        _checkExample(
          arguments:
              'actions: <Widget>[FushiIconButton(onTap: _openStatistics)],',
        ),
        <String>[
          'header actions must stay empty',
          'statistics action must not appear',
        ],
      );
      expect(
        _checkExample(
          arguments: 'actions: <Widget>[FushiIconButton(onTap: _showMonitor)],',
        ),
        <String>['header actions must stay empty', 'duplicate capture action'],
      );
    });

    test('注释与字符串里的右括号不能截断页头，后续入口仍可检出', () {
      expect(
        _checkExample(
          arguments: '''
        // 旧入口已撤（见上 :) 不再挂）
        tooltip: 'a) b',
        actions: <Widget>[FushiIconButton(onTap: _showMonitor)],
      ''',
        ),
        <String>['header actions must stay empty', 'duplicate capture action'],
      );
    });

    test('注释或字符串里提到入口不算回潮，也不能冒充标题和正文', () {
      expect(
        _checkExample(
          title: 'Text(label)',
          arguments: '''
        // title: const SizedBox.shrink()
        // actions: <Widget>[FushiIconButton(onTap: _showMonitor)],
        tooltip: 'actions: onTap: _openStatistics',
      ''',
        ),
        <String>['missing segmented title'],
      );
      expect(
        _checkExample(content: '/* Expanded(child: body), */ SizedBox()'),
        <String>['missing adjacent content'],
      );
    });

    test('诊断细节（序号缺口 / 端点连通）不再出现在库页', () {
      expect(
        names,
        isNot(contains('endpointStatuses')),
        reason: '端点连通数属诊断页，库页状态带不应展示',
      );
      expect(
        names,
        isNot(contains('textGapCount')),
        reason: '序号缺口属诊断页，库页状态带不应展示',
      );
    });
  });
}
