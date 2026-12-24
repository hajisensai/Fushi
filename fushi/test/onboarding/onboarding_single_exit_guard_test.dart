import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 反馈 YupByu8gxD 回归守卫：新手引导页头不再挂返回箭头。
///
/// 页头左上角的返回箭头会被用户当成「回到上一步」，点了却是整个向导被关掉，
/// 与底栏左侧的「暂时跳过」重复、又和底栏的「返回」（上一步）语义冲突。向导只保留
/// 底栏一组控件：跳过 / 返回（上一步）/ 下一步。
void main() {
  const String wizardPath =
      'lib/src/pages/implementations/onboarding_wizard_page.dart';

  test('向导页头没有返回箭头，离开入口只有底栏的「暂时跳过」', () {
    final DartSource wizardAst = DartSource.library(wizardPath);
    final FunctionBody buildBody = wizardAst.body(
      'build',
      owner: '_OnboardingWizardPageState',
    );
    final List<Expression> scaffolds = callsNamed(
      buildBody,
      'FushiPageScaffold',
    );
    expect(scaffolds, hasLength(1));
    final Map<String, Expression> args = namedArgumentsOf(scaffolds.single);
    expect(args.containsKey('leading'), isFalse);
    final Expression? autoLeading = args['automaticallyImplyLeading'];
    expect(
      autoLeading != null && sameCode(autoLeading.toSource(), 'false'),
      isTrue,
    );
    for (final MapEntry<String, Expression> entry in args.entries) {
      if (entry.key == 'body') continue;
      expect(
        wizardAst.code(entry.value),
        isNot(contains('FushiIcons.back')),
        reason: '页头参数 ${entry.key} 不得挂返回箭头',
      );
    }
    final String code = wizardAst.code(buildBody);
    // 底栏仍提供跳过与上一步。
    expect(code, contains('onSkip: isLast ? null :'));
    expect(code, contains('onBack: _stepIndex > 0 ? _goBack : null'));
  });
}
