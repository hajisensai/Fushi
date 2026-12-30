// tests-for-changes: fushi/lib/**
// tests-for-changes: third_party/media_kit_video/lib/**

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

/// 隐式动画（`AnimatedOpacity` / `TweenAnimationBuilder` …）时长为 0 时，`onEnd` 在
/// 构建途中同步触发，那时对上层 `setState` 会断言（墨水屏 / 减弱动态效果，BUG-6884）。
/// 所以每个 `onEnd` 都要说明零时长时由谁收尾；新增的先处理零时长再登记到这里。
const Map<String, String> _handled = <String, String>{
  'lib/src/pages/implementations/reader_fushi_page.dart|AnimatedOpacity|2':
      '就绪那次重建里 finishChapterTransitionWithoutFade 已收尾，onEnd 提前返回',
  'lib/src/reader/reader_floating_ball.dart|AnimatedPositioned|1':
      '不做过渡时 _snapping 恒为 false，onEnd 不动作',
  'lib/src/utils/components/fushi_desktop_title_bar.dart|AnimatedOpacity|1':
      '只发原生调用，不 setState',
  'lib/src/utils/components/glass/fushi_glass_lists.dart|AnimatedOpacity|1':
      '收起那次 setState 里已置 _closed，onEnd 提前返回',
};

void main() {
  test('扫描器只认隐式动画自己的 onEnd', () {
    expect(
      _onEndOwners(
        parseString(
          content: '''
void f() {
  AnimatedOpacity(opacity: 0, onEnd: f, child: x);
  AnimatedOpacity(opacity: 0, child: Gesture(onEnd: f));
  TweenAnimationBuilder<double>(tween: t, onEnd: () { g(a, b); }, builder: b);
  const AnimatedAlign(alignment: a, onEnd: f);
  AnimatedPositioned.fromRect(rect: r, onEnd: f, child: x);
  const AnimatedPositioned.fromRect(rect: r, onEnd: f, child: x);
  m.AnimatedScale(scale: 1, onEnd: f);
  FushiAnimatedSize(onEnd: f);
  // AnimatedOpacity(onEnd: f)
  g('AnimatedOpacity(onEnd: f)');
}
''',
        ).unit,
      ),
      <String>[
        'AnimatedOpacity',
        'TweenAnimationBuilder',
        'AnimatedAlign',
        'AnimatedPositioned',
        'AnimatedPositioned',
        'AnimatedScale',
      ],
    );
  });

  test('每个隐式动画 onEnd 都登记了零时长由谁收尾', () {
    final Map<String, int> found = <String, int>{};
    int scanned = 0;
    for (final SourceFile entry in dartSourcesUnder('lib')) {
      scanned++;
      // 先按文本粗筛，不为没有 onEnd 的文件建语法树。
      if (!entry.text.contains('onEnd')) continue;
      for (final String owner in _onEndOwners(entry.unit)) {
        final String key = '${entry.path}|$owner';
        found[key] = (found[key] ?? 0) + 1;
      }
    }
    expectScanScale(
      scanned,
      what: 'implicit animation lib sources',
      atLeast: 1200,
      measured: 1547,
    );
    expect(<String>{
      for (final MapEntry<String, int> e in found.entries)
        '${e.key}|${e.value}',
    }, _handled.keys.toSet());
  });
}

/// [unit] 里自己带 `onEnd:` 实参的隐式动画控件名，源码顺序。
List<String> _onEndOwners(CompilationUnit unit) => <String>[
  for (final Expression call in nodesOf<Expression>(unit))
    if (_implicitAnimationName(call) case final String name
        when namedArgumentOf(call, 'onEnd') != null)
      name,
];

/// [call] 构造的隐式动画控件名；不是则返回 null。未解析语法树里命名构造
/// `AnimatedPositioned.fromRect(...)` 的类名落在接收者（带 `const` 时落在 import 前缀）上。
String? _implicitAnimationName(Expression call) {
  final List<String?> names = switch (call) {
    MethodInvocation(:final SimpleIdentifier methodName) => <String?>[
      methodName.name,
      switch (chainReceiverOf(call)) {
        SimpleIdentifier(:final String name) => name,
        PrefixedIdentifier(:final SimpleIdentifier identifier) =>
          identifier.name,
        _ => null,
      },
    ],
    InstanceCreationExpression(:final ConstructorName constructorName) =>
      <String?>[
        constructorName.type.name.lexeme,
        constructorName.type.importPrefix?.name.lexeme,
      ],
    _ => const <String?>[],
  };
  for (final String? name in names) {
    if (name == null) continue;
    if (name.startsWith('Animated') || name == 'TweenAnimationBuilder') {
      return name;
    }
  }
  return null;
}
