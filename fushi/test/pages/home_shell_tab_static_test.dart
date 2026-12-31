import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// 首页外壳的源码守卫：共享选中真值是 [HomeTab] 而不是 int 下标，外部入口
/// （ctl 路由）写 `homeShellTabNotifier` 后走同一条 `_selectTab` 路径；MD3 桌面
/// rail 不带 Apple 式侧栏分隔线。HomePage 无法单独 pump（需要整套 AppModel），
/// 照其它 home_page `*_static_test` 的惯例断言结构契约。
void main() {
  const String owner = '_HomePageState';
  final DartSource home = DartSource.file(
    'lib/src/pages/implementations/home_page.dart',
  );
  // 共享选中真值的声明已移到 models/home_tab.dart（路由层页面背景读它，不反向
  // import 整个首页实现，反馈 DYI1IOZxSM）。
  final DartSource homeTab = DartSource.file('lib/src/models/home_tab.dart');

  test('tab selection is unified through homeShellTabNotifier (HomeTab)', () {
    expect(
      homeTab.declarationCode('homeShellTabNotifier'),
      contains('ValueNotifier<HomeTab> homeShellTabNotifier'),
      reason:
          'the shared shell selection is a HomeTab notifier, not an int '
          'index (Approach C: enum identity survives conditional tabs).',
    );
    expect(
      countExpressions(
        home.body('initState', owner: owner),
        'listenTo(homeShellTabNotifier, _onShellTabRequested)',
      ),
      greaterThan(0),
      reason:
          'HomePage listens so external writers route selection through '
          'the same _selectTab path (preserving _previousTab / focus reset).',
    );
    expect(
      hasAssignment(
        home.body('_selectTab', owner: owner),
        'homeShellTabNotifier.value',
        'tab',
      ),
      isTrue,
      reason:
          '_selectTab writes back so the shared notifier reflects the '
          'current tab whatever entry point switched it.',
    );
  });

  test('MD3 desktop rail has no Apple-style sidebar separator', () {
    // 原守卫覆盖的三个布局方法分别检查，方法调序不应改变范围。
    for (final String method in <String>[
      '_buildDesktopLayout',
      '_homeContentPane',
      '_appleSidebarShell',
    ]) {
      expect(
        home.body(method, owner: owner).toSource(),
        isNot(contains('VerticalDivider')),
        reason: '$method 不应插入侧栏分隔线',
      );
    }
  });
}
