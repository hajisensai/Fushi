import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/onboarding/onboarding_steps.dart';
import 'package:fushi_anki/fushi_anki.dart';

import '../helpers/dart_decl_ast.dart';

/// 新手引导 Anki 步里的「制卡后自动按词频重排」开关。
///
/// 这项功能此前只藏在制卡设置里且默认关，手机端用户几乎不会发现；引导里把它
/// 摆出来并默认开，同时讲清楚只有电脑版 Anki + AnkiConnect 能用。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('引导里默认开，而设置本身仍默认关（不是升级送的）', () {
    expect(kOnboardingAutoRepositionDefault, isTrue);
    expect(const AnkiSettings().autoRepositionEnabled, isFalse);
    expect(
      AnkiSettings.fromJson(const <String, dynamic>{}).autoRepositionEnabled,
      isFalse,
    );
  });

  test('说明文字讲清楚要电脑版 AnkiConnect', () {
    LocaleSettings.setLocale(AppLocale.en);
    expect(t.onboarding_anki_auto_reposition_hint, contains('AnkiConnect'));
    LocaleSettings.setLocale(AppLocale.zhCn);
    final String zh = t.onboarding_anki_auto_reposition_hint;
    expect(zh, contains('AnkiConnect'));
    expect(zh, contains('电脑'));
    LocaleSettings.setLocale(AppLocale.en);
  });

  // `_buildAnkiStep` / `_goNextAsync` 是 ConsumerState 的私有方法，pump 整个向导要
  // 起 AnkiViewModel + Riverpod 容器；这里钉住两处接线：开关真的渲染在 Anki 步里，
  // 并且离开 Anki 步时真的写进设置——只渲染不写回，用户看到「开」实际却是关。
  test('开关挂在 Anki 步里，离开 Anki 步时写回设置（产品代码判据）', () {
    final DartSource wizardAst = DartSource.library(
      'lib/src/pages/implementations/onboarding_wizard_page.dart',
    );
    final String build = wizardAst.bodyCode('_buildAnkiStep');
    for (final String needle in <String>[
      't.anki_reposition_auto_title',
      't.onboarding_anki_auto_reposition_hint',
      'value: _autoReposition',
    ]) {
      expect(
        build.contains(needle),
        isTrue,
        reason: '_buildAnkiStep 里没有 `$needle`：引导里看不到自动重排开关',
      );
    }
    expect(
      wizardAst.declarationCode('_autoReposition'),
      contains('bool _autoReposition = kOnboardingAutoRepositionDefault;'),
      reason: '向导内初值必须取 kOnboardingAutoRepositionDefault',
    );

    final FunctionBody nextBody = wizardAst.body('_goNextAsync');
    final List<IfStatement> ankiBranches = <IfStatement>[
      for (final IfStatement stmt in nodesOf<IfStatement>(nextBody))
        if (sameCode(
          stmt.expression.toSource(),
          '_steps[_stepIndex] == OnboardingStepId.anki',
        ))
          stmt,
    ];
    expect(ankiBranches, hasLength(1));
    expect(
      wizardAst.code(ankiBranches.single),
      contains('.setAutoRepositionEnabled(_autoReposition)'),
      reason: '离开 Anki 步时没把开关写进 AnkiSettings.autoRepositionEnabled',
    );
  });

  // Fushi 复习出卡直接按卡上的词频名次排（牌组「新卡顺序」），不需要制卡后改写位置：
  // 复习方式一步不摆这颗开关，离开时也不写它（否则用户以为复习还要靠它排序）。
  test('Fushi 复习路径：复习方式一步没有自动重排开关、也不写回（产品代码判据）', () {
    final DartSource wizardAst = DartSource.library(
      'lib/src/pages/implementations/onboarding_wizard_page.dart',
    );
    final FunctionBody stepBody = wizardAst.body('_buildStep');
    final List<SwitchMember> reviewCases = <SwitchMember>[
      for (final SwitchMember m in nodesOf<SwitchMember>(stepBody))
        if (switch (m) {
          SwitchCase(:final Expression expression) => sameCode(
            expression.toSource(),
            'OnboardingStepId.reviewMethod',
          ),
          SwitchPatternCase(:final GuardedPattern guardedPattern) => sameCode(
            guardedPattern.toSource(),
            'OnboardingStepId.reviewMethod',
          ),
          _ => false,
        })
          m,
    ];
    expect(reviewCases, hasLength(1));
    expect(
      wizardAst.code(reviewCases.single).contains('_autoReposition'),
      isFalse,
    );

    final FunctionBody nextBody = wizardAst.body('_goNextAsync');
    final List<IfStatement> reviewBranches = <IfStatement>[
      for (final IfStatement stmt in nodesOf<IfStatement>(nextBody))
        if (sameCode(
          stmt.expression.toSource(),
          '_steps[_stepIndex] == OnboardingStepId.reviewMethod',
        ))
          stmt,
    ];
    expect(reviewBranches, hasLength(1));
    final String branch = wizardAst.code(reviewBranches.single);
    expect(
      branch.contains('_applyReviewMethod(_reviewMethod)'),
      isTrue,
      reason: '照着默认按下一步时没把复习方式写进偏好',
    );
    expect(branch.contains('setAutoRepositionEnabled'), isFalse);
  });
}
