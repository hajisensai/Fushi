// tests-for-changes: fushi/lib/**
// BUG-2957 守卫：premium 档的 [GlassContainer] 必须自带 LiquidGlassLayer。
//
// `liquid_glass_widgets` 的 premium 档在引擎支持着色器 ImageFilter（Impeller，
// 任何平台）时走 `LiquidGlass.grouped`，要从祖先 `LiquidGlassLayer` 取几何渲染
// 链接；`useOwnLayer` 缺省为 false、Fushi 又不在任何地方挂共享层，于是导航底栏
// 胶囊 / 搜索圆钮在 Android（Impeller）上构建期抛错——调试版红块、发布版一块灰色
// 矩形。Skia 后端上 premium 会降成轻量着色器，Windows（3.44 默认 Skia）看不出来，
// 所以这条边界必须靠源码扫描咬住：凡是 quality 可能是 premium 的 GlassContainer
// （`prominent:` / `GlassQuality.premium` / 由它们赋值的局部变量）都要显式写
// `useOwnLayer:`。
//
// 另一半判据：液态 → 磨砂的降级只看引擎能力（`ImageFilter.isShaderFilterSupported`），
// 不许按平台名写死——Android 可能跑 Skia（关 Impeller），桌面在 Flutter 3.47 起
// 默认 Impeller，平台名不等于渲染后端。

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        AssignmentExpression,
        CompilationUnit,
        Expression,
        SimpleIdentifier,
        VariableDeclaration;
import 'package:test/test.dart';

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/source_corpus.dart';

/// 返回 `GlassContainer(` 调用的实参文本（括号配平）。
List<({int line, String args})> _glassContainerCalls(String source) {
  final List<({int line, String args})> calls = <({int line, String args})>[];
  final RegExp open = RegExp(r'\bGlassContainer\(');
  for (final RegExpMatch m in open.allMatches(source)) {
    int depth = 1;
    int i = m.end;
    while (depth > 0 && i < source.length) {
      final String c = source[i];
      if (c == '(') depth++;
      if (c == ')') depth--;
      i++;
    }
    final int line = '\n'.allMatches(source.substring(0, m.start)).length + 1;
    calls.add((line: line, args: source.substring(m.end, i - 1)));
  }
  return calls;
}

/// `quality:` 实参的完整表达式（括号配平，止于顶层逗号）；没有该实参时 null。
/// 旧写法 `[^,\n]+` 会把 `fushiGlassQuality(context, prominent: true)` 截成
/// `fushiGlassQuality(context`，内联 premium 全部漏判，守卫空转。
String? _qualityExpr(String args) {
  final RegExpMatch? m = RegExp(r'\bquality:\s*').firstMatch(args);
  if (m == null) return null;
  int depth = 0;
  int i = m.end;
  while (i < args.length) {
    final String c = args[i];
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') {
      if (depth == 0) break;
      depth--;
    }
    if (c == ',' && depth == 0) break;
    i++;
  }
  return args.substring(m.end, i).trim();
}

bool _mayBePremium(String qualityExpr, String source) {
  if (qualityExpr.contains('prominent') ||
      qualityExpr.contains('GlassQuality.premium')) {
    return true;
  }
  final RegExpMatch? ident = RegExp(
    r'^([A-Za-z_]\w*)$',
  ).firstMatch(qualityExpr.trim());
  if (ident == null) return false;
  // 同文件里由 prominent / premium 初始化或赋值的变量：按语法树取右值（注释掉的
  // 诱饵不算，右值里的分号也不会把它截断）。
  return _valuesAssignedTo(ident.group(1)!, source).any(
    (String value) =>
        value.contains('prominent: true') ||
        value.contains('GlassQuality.premium'),
  );
}

final Map<String, CompilationUnit> _units = <String, CompilationUnit>{};

/// [source] 里给名为 [name] 的变量的全部初值 / `=` 赋值右值（源码文本）。
Iterable<String> _valuesAssignedTo(String name, String source) sync* {
  final CompilationUnit unit = _units[source] ??= DartSource(source).unit;
  for (final VariableDeclaration v in nodesOf<VariableDeclaration>(unit)) {
    final Expression? init = v.initializer;
    if (v.name.lexeme == name && init != null) yield init.toSource();
  }
  for (final AssignmentExpression a in nodesOf<AssignmentExpression>(unit)) {
    final Expression lhs = a.leftHandSide;
    if (a.operator.lexeme == '=' &&
        lhs is SimpleIdentifier &&
        lhs.name == name) {
      yield a.rightHandSide.toSource();
    }
  }
}

void main() {
  test('premium-capable GlassContainers declare useOwnLayer', () {
    final List<String> offenders = <String>[];
    for (final SourceFile entity in dartSourcesUnder('lib')) {
      final String source = entity.text;
      for (final ({int line, String args}) call in _glassContainerCalls(
        source,
      )) {
        final String? quality = _qualityExpr(call.args);
        if (quality == null) continue;
        if (!_mayBePremium(quality, source)) continue;
        if (!call.args.contains('useOwnLayer:')) {
          offenders.add('${entity.path}:${call.line}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'premium 档 GlassContainer 缺 useOwnLayer（Impeller 上构建期抛错，'
          'BUG-2957）',
    );
  });

  test('scanner sees the known premium surfaces', () {
    // 反向自检：扫描器真能认出 premium 调用点（防止正则失效后守卫空转）。
    final String nav = File(
      'lib/src/utils/adaptive/adaptive_navigation.dart',
    ).readAsStringSync();
    // 导航里已知的 premium 面是「放不下的入口」胶囊（内联 `prominent: true`）；
    // 底栏已换成库的 GlassTabBar，自己管渲染层。lib 里现在没有「由 prominent
    // 赋值的局部变量」写法，用样本钉住那条解析分支。
    List<String> premiumIn(String source) => <String>[
      for (final ({int line, String args}) call in _glassContainerCalls(source))
        if (_qualityExpr(call.args) case final String q
            when _mayBePremium(q, source))
          q,
    ];
    expect(
      premiumIn(nav).where((String q) => q.contains('prominent: true')),
      isNotEmpty,
      reason: '内联 prominent 写法',
    );
    const String sample = '''
Widget build(BuildContext context) {
  final GlassQuality quality = fushiGlassQuality(context, prominent: true);
  final GlassQuality plain = fushiGlassQuality(context);
  return Row(children: <Widget>[
    GlassContainer(quality: quality, child: a),
    GlassContainer(quality: plain, child: b),
  ]);
}
''';
    expect(premiumIn(sample), <String>['quality'], reason: '局部变量写法');
  });

  test('liquid downgrade is judged by engine capability, not platform', () {
    final String source = File(
      'lib/src/utils/adaptive/adaptive_platform.dart',
    ).readAsStringSync();
    final int start = source.indexOf(
      'bool Function() debugShaderFilterSupported',
    );
    final int end = source.indexOf('/// 当前上下文是否走「玻璃」', start);
    expect(start, isNonNegative);
    final String body = source.substring(
      start,
      end > start ? end : source.length,
    );
    expect(body, contains('ImageFilter.isShaderFilterSupported'));
    for (final String banned in <String>[
      'TargetPlatform',
      'Platform.is',
      'defaultTargetPlatform',
    ]) {
      expect(body, isNot(contains(banned)), reason: banned);
    }
  });
}
