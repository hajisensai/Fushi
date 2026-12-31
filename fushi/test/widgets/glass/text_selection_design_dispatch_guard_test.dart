// tests-for-changes: fushi/lib/**
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/ast_receiver.dart';
import '../../helpers/dart_decl_ast.dart';
import '../../helpers/design_predicate_scan.dart';

// 拍板台 design-arch-b1-platform-look 选 a：文本选区的长按 / 右键菜单、选区手柄、
// 放大镜的外观只按设计系统（`isGlassDesign`）分，不按宿主平台分。
//
// SDK 的 TextField / TextFormField / CupertinoTextField / SelectableText /
// SelectionArea 不传 `selectionControls` / `contextMenuBuilder` /
// `magnifierConfiguration` 时，各自按 `Theme.of(context).platform` 选外观（iOS /
// macOS 上是 Cupertino）——不写任何平台判据，平台外观就漏进来了，平台分派棘轮
// （`sdk_platform_dispatch_ratchet_test`）看不到这种「缺参数」。这条守卫让同类写不
// 出来：
//
// 1. `lib/src/utils/components/` 之外不直接构造这些 SDK 控件——页面用
//    `FushiSelectableText` / `FushiSelectionArea` / `FushiTextField` 系列。
// 2. 组件层里直接构造它们的地方三个参数都要给，手柄与放大镜的值要经过
//    `fushiTextSelectionHandleControls` / `fushiTextMagnifierConfiguration`。
//
// 唯一的实现文件 `fushi_text_selection.dart` 本身不数（包装层就在那里）。

const String _implFile = 'lib/src/utils/components/fushi_text_selection.dart';
const String _componentsDir = 'lib/src/utils/components/';

/// 会按宿主平台选选区外观的 SDK 文本控件。
const Set<String> _sdkTextWidgets = <String>{
  'TextField',
  'TextFormField',
  'CupertinoTextField',
  'SelectableText',
  'SelectionArea',
};

/// [e] 若是构造 [_sdkTextWidgets] 之一（含命名构造器 `SelectableText.rich(…)`），返回
/// （控件名, 参数表）；否则 null。未解析的语法树里不带 `new` / `const` 的构造是
/// [MethodInvocation]，带的是 [InstanceCreationExpression]；`m.TextField(…)` 这类经前缀
/// 引用的不算（与包装层同名的别处类型）。
(String, ArgumentList)? _sdkTextWidgetCall(Expression e) {
  switch (e) {
    case InstanceCreationExpression():
      final String type = constructedNameOf(e).type;
      // 真正的 import 前缀不算；`const SelectableText.rich(…)` 的类名在未解析树里也落在
      // importPrefix 上，那是命名构造，要算。
      final String? prefix = e.constructorName.type.importPrefix?.name.lexeme;
      if ((prefix == null || prefix == type) &&
          _sdkTextWidgets.contains(type)) {
        return (type, e.argumentList);
      }
    case MethodInvocation():
      final String name = e.methodName.name;
      if (isBareCall(e) && _sdkTextWidgets.contains(name)) {
        return (name, e.argumentList);
      }
      if (receiverOf(e) case SimpleIdentifier(
        :final String name,
      ) when _sdkTextWidgets.contains(name)) {
        return (name, e.argumentList);
      }
    default:
  }
  return null;
}

/// 违规清单（`路径:行 说明`）。[source] 是原文：按语法树认构造调用与命名实参，注释与
/// 字符串里的同名文本天然不算（regex_declaration_body_guard_test：不拿正则从源码抠值）。
List<String> textSelectionOffenders(String path, String source) {
  if (path == _implFile) return const <String>[];
  final bool component = path.startsWith(_componentsDir);
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final List<String> offenders = <String>[];
  for (final Expression e in nodesOf<Expression>(unit)) {
    final (String, ArgumentList)? call = _sdkTextWidgetCall(e);
    if (call == null) continue;
    final (String widget, ArgumentList argumentList) = call;
    final int line = unit.lineInfo.getLocation(e.offset).lineNumber;
    final String where = '$path:$line $widget';
    if (!component) {
      offenders.add(
        '$where — 页面不直接用 SDK 文本控件（菜单 / 手柄 / 放大镜会按平台选外观），'
        '改用 FushiSelectableText / FushiSelectionArea / FushiTextField',
      );
      continue;
    }
    final Map<String, String> args = <String, String>{
      for (final Argument a in argumentList.arguments)
        if (a is NamedArgument) a.name.lexeme: a.argumentExpression.toSource(),
    };
    final String? controls = args['selectionControls'];
    final String? magnifier = args['magnifierConfiguration'];
    if (controls == null ||
        !controls.contains('fushiTextSelectionHandleControls')) {
      offenders.add(
        '$where — selectionControls 要经 fushiTextSelectionHandleControls',
      );
    }
    if (!args.containsKey('contextMenuBuilder')) {
      offenders.add('$where — 缺 contextMenuBuilder（默认是按平台的菜单）');
    }
    if (magnifier == null ||
        !magnifier.contains('fushiTextMagnifierConfiguration')) {
      offenders.add(
        '$where — magnifierConfiguration 要经 fushiTextMagnifierConfiguration',
      );
    }
  }
  return offenders;
}

void main() {
  test('文本选区外观只按设计系统分：SDK 文本控件只在组件层构造且三个参数都给', () {
    final MaskedSources sources = MaskedSources(readLibSources());
    final List<String> offenders = <String>[
      for (final String path in sources.raw.keys)
        ...textSelectionOffenders(path, sources.raw[path]!),
    ];
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('实现文件里不再读宿主平台选外观', () {
    final MaskedSources sources = MaskedSources(readLibSources());
    final String code = sources.code(_implFile);
    expect(code, isNot(contains('Platform.is')));
    expect(code, isNot(contains('defaultTargetPlatform')));
    expect(code, isNot(contains('AdaptiveTextSelectionToolbar(')));
    expect(code, isNot(contains('adaptiveMagnifierConfiguration')));
  });

  group('守卫自检', () {
    test('页面里的裸 SelectableText / SelectionArea / TextField 红', () {
      for (final String call in <String>[
        "SelectableText('a')",
        "SelectableText.rich(const TextSpan(text: 'a'))",
        'SelectionArea(child: child)',
        'TextField(controller: c)',
        'CupertinoTextField.borderless(controller: c)',
      ]) {
        expect(
          textSelectionOffenders(
            'lib/src/pages/x.dart',
            'Widget b() => $call;',
          ),
          hasLength(1),
          reason: call,
        );
      }
    });

    test('包装类、注释与字符串里的同名文本不算', () {
      const String source = '''
Widget b() {
  // SelectableText('a')
  const String s = 'TextField(';
  return FushiSelectableText('a', style: s);
}
Widget c() => FushiSelectionArea(child: FushiTextField());
''';
      expect(textSelectionOffenders('lib/src/pages/x.dart', source), isEmpty);
    });

    test('组件层缺参数或值不经设计系统判据就红，齐了就绿', () {
      const String missing = 'Widget b() => TextField(controller: c);';
      expect(
        textSelectionOffenders('${_componentsDir}x.dart', missing),
        hasLength(3),
      );
      const String platformValue = '''
Widget b() => TextField(
  selectionControls: cupertinoTextSelectionHandleControls,
  contextMenuBuilder: builder,
  magnifierConfiguration: TextMagnifier.adaptiveMagnifierConfiguration,
);
''';
      expect(
        textSelectionOffenders('${_componentsDir}x.dart', platformValue),
        hasLength(2),
      );
      const String ok = '''
Widget b(BuildContext context) => SelectionArea(
  selectionControls: x ?? fushiTextSelectionHandleControls(context),
  contextMenuBuilder: fushiSelectableRegionContextMenuBuilder,
  magnifierConfiguration: fushiTextMagnifierConfiguration(context),
  child: Text(f(a, b)),
);
''';
      expect(textSelectionOffenders('${_componentsDir}x.dart', ok), isEmpty);
    });
  });
}
