import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 源码守卫（BUG-815）：桌面「数据位置未响应」逃生屏 + 显式用默认位置启动的接线不被回退。
///
/// 根因见 `test/storage/app_paths_data_root_timeout_test.dart`（配置根不可达 → resolve() 抛
/// [DataRootUnavailableException]，不静默开空默认库）。本守卫钉住其 UI/状态接线：
///   - `main.dart` 在**裸 loading 分支之前**渲染 dataRootUnavailable 逃生屏，且同时接
///     「重试」(`retryInitialise`) 和「仍用默认位置启动」(`retryInitialiseWithDefaultRoot`)。
///   - `app_model.dart` 的 `retryInitialiseWithDefaultRoot` 置
///     `AppPaths.forceDefaultRootForSession=true` 后再 retry；catch 到
///     `DataRootUnavailableException` 只置 `_dataRootUnavailable`（不设 `_initError`，
///     否则通用错误屏会盖住逃生屏）。
///
/// 这些是根 widget build() + init 序列的 UI/状态接线，无法在 host 单测真实驱动（要 pump 整个
/// App / 打开真 DB），故用源码扫描守卫，与 `app_model_init_retry_race_guard_test.dart` 同范式。
void main() {
  test('main.dart：dataRootUnavailable 逃生屏在裸 loading 分支之前，且接双按钮 (BUG-815)', () {
    final DartSource mainAst = DartSource.library('lib/app_main.dart');
    final FunctionBody buildBody = mainAst.body('build');
    expect(buildBody, isA<BlockFunctionBody>());
    final List<Statement> stmts =
        (buildBody as BlockFunctionBody).block.statements;

    final List<IfStatement> escapeBranches = <IfStatement>[
      for (final Statement stmt in stmts)
        if (stmt is IfStatement &&
            sameCode(stmt.expression.toSource(), 'dataRootUnavailable != null'))
          stmt,
    ];
    expect(
      escapeBranches,
      hasLength(1),
      reason: 'main.dart 必须检查 dataRootUnavailable != null 显逃生屏',
    );
    final IfStatement escapeBranch = escapeBranches.single;

    // 裸 loading 分支（!appModel.isInitialised）。逃生屏必须在它之前，否则慢启动会先落到
    // loading/空态而看不到逃生屏。
    final List<IfStatement> loadingBranches = <IfStatement>[
      for (final Statement stmt in stmts)
        if (stmt is IfStatement &&
            sameCode(stmt.expression.toSource(), '!appModel.isInitialised'))
          stmt,
    ];
    expect(
      loadingBranches,
      hasLength(1),
      reason: 'main.dart 必须有裸 loading 分支 !appModel.isInitialised',
    );
    expect(
      loadingBranches.single.offset,
      greaterThan(escapeBranch.offset),
      reason: 'dataRootUnavailable 逃生屏必须在裸 loading 分支之前渲染',
    );

    // 逃生屏分支内必须同时接「重试」与「用默认位置启动」两个动作。
    final String region = mainAst.code(escapeBranch);
    expect(
      region.contains('retryInitialise()'),
      isTrue,
      reason: '逃生屏必须有「重试」→ retryInitialise()',
    );
    expect(
      region.contains('retryInitialiseWithDefaultRoot()'),
      isTrue,
      reason: '逃生屏必须有「仍用默认位置启动」→ retryInitialiseWithDefaultRoot()',
    );
  });

  test(
    'app_model.dart：retryInitialiseWithDefaultRoot 置 force 开关；catch 只设 _dataRootUnavailable (BUG-815)',
    () {
      final DartSource appModelAst = DartSource.library(
        'lib/src/models/app_model.dart',
      );

      // 显式用默认根重试：必须置 AppPaths.forceDefaultRootForSession = true。
      final String mBody = appModelAst.bodyCode(
        'retryInitialiseWithDefaultRoot',
      );
      expect(
        mBody.contains('AppPaths.forceDefaultRootForSession = true'),
        isTrue,
        reason:
            'retryInitialiseWithDefaultRoot 必须置 forceDefaultRootForSession=true',
      );

      // 初始化总出口 _recordInitFailure 的分支：DataRootUnavailableException → 只设
      // _dataRootUnavailable。
      final FunctionBody recordBody = appModelAst.body('_recordInitFailure');
      final List<SwitchMember> cases = <SwitchMember>[
        for (final SwitchMember m in nodesOf<SwitchMember>(recordBody))
          if (m is SwitchPatternCase &&
              sameCode(
                m.guardedPattern.toSource(),
                'final DataRootUnavailableException unavailable',
              ))
            m,
      ];
      expect(
        cases,
        hasLength(1),
        reason: '初始化总出口必须把 DataRootUnavailableException 分到逃生屏',
      );
      final String cBody = appModelAst.code(cases.single);
      expect(
        cBody.contains('_dataRootUnavailable = unavailable'),
        isTrue,
        reason: '分支必须置 _dataRootUnavailable',
      );
      expect(
        cBody.contains('_initError = '),
        isFalse,
        reason: '分支不得设 _initError，否则通用错误屏会盖住数据位置逃生屏',
      );
    },
  );
}
