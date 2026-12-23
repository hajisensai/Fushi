// tests-for-changes: fushi/lib/**

/// 棘轮：不再新写「整体订阅 AppModel」。
///
/// `AppModel` 是一个 [ChangeNotifier]，转发偏好、主题、同步宿主、下载中心等几十处通知；
/// `ref.watch(appProvider)` 的依赖方每次都整体失效。两层约束：
///
/// 1. **provider 一律为零**：只要数据库的订 `fushiDatabaseProvider`（数据怎么刷新见
///    `lib/src/media/db_backed_provider.dart`），只要某个值的 `select`，只要模型本身调方法的
///    `ref.watch(appProvider.notifier)`。
/// 2. **页面 / 组件只减不增**：存量按文件记在 `provider_app_model_scope_baseline.tsv`（每行写明
///    为什么还整体订），多了红、少了也红（提示把基线同步调低）。`BasePageState` 的子类声明
///    `AppModelScope.everything` 与直接 `ref.watch(appProvider)` 同等计数。
@TestOn('vm')
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:test/test.dart';

import '../helpers/source_corpus.dart';

const String _kBaselinePath =
    'test/startup/provider_app_model_scope_baseline.tsv';

/// 库句柄的唯一出处。
const String _kDatabaseProviderHome = 'lib/src/models/app_model.dart';

class _Usage {
  int inProviders = 0;
  int inWidgets = 0;
  int databaseSelects = 0;
}

class _Visitor extends RecursiveAstVisitor<void> {
  _Visitor(this.usage);

  final _Usage usage;

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    super.visitPrefixedIdentifier(node);
    if (node.toSource() == 'AppModelScope.everything') usage.inWidgets++;
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    super.visitMethodInvocation(node);
    if (node.methodName.name != 'watch') return;
    final NodeList<Argument> args = node.argumentList.arguments;
    if (args.length != 1) return;
    final String arg = args.single.toSource();
    if (arg == 'appProvider') {
      // provider = 顶层 / 静态变量的初始化式；其余（build、方法）算组件。
      if (_insideProviderDeclaration(node)) {
        usage.inProviders++;
      } else {
        usage.inWidgets++;
      }
    } else if (RegExp(
      r'^appProvider\.select\(.*\b(\w+)\) => \1\.database\)$',
    ).hasMatch(arg)) {
      usage.databaseSelects++;
    }
  }

  bool _insideProviderDeclaration(AstNode node) {
    // 顶层变量，或返回 / 接收 Ref 的顶层函数与 Notifier（不带 WidgetRef）。
    for (AstNode? n = node.parent; n != null; n = n.parent) {
      if (n is TopLevelVariableDeclaration || n is FieldDeclaration) {
        return true;
      }
      final FormalParameterList? parameters = switch (n) {
        final FunctionExpression f => f.parameters,
        final MethodDeclaration m => m.parameters,
        _ => null,
      };
      if (parameters != null &&
          RegExp(
            r'(^|[(, ])Ref(<[^>]*>)? \w+',
          ).hasMatch(parameters.toSource())) {
        return true;
      }
    }
    return false;
  }
}

_Usage _scan(String source) {
  final _Usage usage = _Usage();
  parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit.accept(_Visitor(usage));
  return usage;
}

Map<String, int> _baseline() {
  final Map<String, int> out = <String, int>{};
  for (final String line in File(_kBaselinePath).readAsLinesSync()) {
    if (line.isEmpty || line.startsWith('#')) continue;
    final List<String> parts = line.split('\t');
    out[parts[0]] = int.parse(parts[1]);
  }
  return out;
}

void main() {
  final Map<String, _Usage> actual = <String, _Usage>{
    for (final SourceFile f in dartSourcesUnder('lib'))
      if (f.text.contains('appProvider') ||
          f.text.contains('AppModelScope.everything'))
        f.path: _scan(f.text),
  };

  test('provider 不整体订阅 AppModel', () {
    expect(
      <String>[
        for (final MapEntry<String, _Usage> e in actual.entries)
          if (e.value.inProviders > 0) '${e.key}: ${e.value.inProviders}',
      ],
      isEmpty,
      reason:
          '每次改偏好 / 换主题都会让这个 provider 重算。只要数据库：'
          'ref.watch(fushiDatabaseProvider) + loadFromDatabase（按表失效）；只要某个值：'
          'appProvider.select；只要调方法：ref.watch(appProvider.notifier)。',
    );
  });

  test('库句柄只有 fushiDatabaseProvider 一个出处', () {
    expect(
      <String, int>{
        for (final MapEntry<String, _Usage> e in actual.entries)
          if (e.value.databaseSelects > 0) e.key: e.value.databaseSelects,
      },
      <String, int>{_kDatabaseProviderHome: 1},
      reason: '改用 ref.watch(fushiDatabaseProvider)。',
    );
  });

  test('页面 / 组件整体订阅 AppModel 的次数只减不增（按文件）', () {
    final Map<String, int> baseline = _baseline();
    int now(String path) => actual[path]?.inWidgets ?? 0;
    expect(
      <String>[
        for (final String path in actual.keys)
          if (now(path) > (baseline[path] ?? 0))
            '$path: ${baseline[path] ?? 0} -> ${now(path)}',
      ],
      isEmpty,
      reason:
          '新写了 ref.watch(appProvider)：整页会跟着每一次 AppModel 通知重建。'
          '用 appProvider.select 或对应的域 Provider（见 app_model.dart 顶部）；'
          'BasePage 的子类用 AppModelScope.select 写明画了什么。',
    );
    expect(
      <String>[
        for (final MapEntry<String, int> e in baseline.entries)
          if (now(e.key) < e.value) '${e.key}: ${e.value} -> ${now(e.key)}',
      ],
      isEmpty,
      reason: '减少了：把 $_kBaselinePath 里这些文件的数字同步调低（到 0 就删掉那一行）。',
    );
  });

  test('判据自检（变异）', () {
    int providers(String s) => _scan(s).inProviders;
    expect(
      providers('final p = Provider((ref) => ref.watch(appProvider).x);'),
      1,
    );
    expect(
      providers(
        'final p = Provider((ref) { final a = ref.watch(\n appProvider,\n); });',
      ),
      1,
    );
    expect(providers('X f(Ref ref) => ref.watch(appProvider).x;'), 1);
    expect(
      providers('class N { X build(Ref<X> ref) => ref.watch(appProvider).x; }'),
      1,
    );
    expect(
      providers(
        'final p = Provider((ref) => ref.watch(appProvider.notifier));',
      ),
      0,
    );
    expect(providers('final p = 1; // ref.watch(appProvider)'), 0);
    expect(
      _scan(
        'class W { Widget build(C c, WidgetRef ref) { ref.watch(appProvider); } }',
      ).inWidgets,
      1,
    );
    expect(
      _scan(
        'final p = Provider((ref) => ref.watch('
        'appProvider.select((AppModel m) => m.database)));',
      ).databaseSelects,
      1,
    );
    expect(
      _scan(
        'class S { AppModelScope get appModelScope => AppModelScope.everything; }',
      ).inWidgets,
      1,
    );
    expect(
      _scan(
        'class S { AppModelScope get appModelScope => AppModelScope.handleOnly; }',
      ).inWidgets,
      0,
    );
  });
}
