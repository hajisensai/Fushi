import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 反馈 uaBRMzK_WM：画质菜单要有「原画」，选了就永不转码、自适应不接管。
///
/// 播放页在 headless test 里跑不起 media_kit（见
/// video_remote_default_subtitle_failure_guard_test），接线用源码守卫钉住；选档与
/// 取流语义本身由 `test/sync/interconnect_auto_quality_link_test.dart`（真 host +
/// 真 client）覆盖。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  test('原画能力由本集菜单传给画质侧栏', () {
    final MethodDeclaration snapshot =
        page.declaration('_qualityMenuSnapshot') as MethodDeclaration;
    expect(snapshot.returnType?.toSource(), 'VideoQualityMenu');
    expect(snapshot.parameters?.toSource(), '(VideoEpisodeState episode)');
    final Expression menu = callsNamed(
      snapshot,
      'buildVideoQualityMenu',
    ).single;
    final Expression server = callsNamed(
      menu,
      'VideoQualityServerInput',
    ).single;
    expect(
      namedArgumentOf(server, 'offersOriginal')?.toSource(),
      'server.offersOriginalQuality',
    );
    expect(
      countExpressions(
        page.body('_buildQualitySidePanelBody'),
        '_qualityMenuSnapshot(_episode)',
      ),
      1,
    );
  });

  test('显式选原画保留哨兵并停用自适应', () {
    final FunctionBody body = page.body('_switchMediaServerQuality');
    final Expression target = variableInitializerIn(body, 'target');
    expect(
      sameCode(
        target.toSource(),
        'index == kRemoteVideoQualityOriginal && server.offersOriginalQuality '
        '? kRemoteVideoQualityOriginal : (index < 0 ? kRemoteVideoQualityAuto : index)',
      ),
      isTrue,
    );
    expect(
      countExpressions(body, '_writeQualityPresetIndex(server, target)'),
      1,
    );
    final IfStatement manual = nodesOf<IfStatement>(body).singleWhere(
      (IfStatement branch) => sameCode(
        branch.expression.toSource(),
        'target != kRemoteVideoQualityAuto',
      ),
    );
    expect(
      hasStatement(manual.thenStatement, '_stopAdaptiveQuality();'),
      isTrue,
    );
  });

  test('启动和采样都只在自动模式下接管', () {
    for (final String method in <String>[
      '_restartAdaptiveQuality',
      '_tickAdaptiveQuality',
    ]) {
      final FunctionBody body = page.body(method);
      final IfStatement manual = nodesOf<IfStatement>(body).singleWhere(
        (IfStatement branch) => sameCode(
          branch.expression.toSource(),
          'client.qualityPresetIndex != kRemoteVideoQualityAuto',
        ),
      );
      expect(
        hasStatement(manual.thenStatement, 'return;'),
        isTrue,
        reason: method,
      );
      expect(countExpressions(body, 'client.qualityPresetIndex >= 0'), 0);
    }
  });

  test('自适应升到原画时 OSD 报原画', () {
    expect(
      countExpressions(
        page.body('_applyAdaptiveQuality'),
        '_mediaServerQualityLabel(client, decision.targetIndex < 0 ? kRemoteVideoQualityOriginal : decision.targetIndex)',
      ),
      1,
    );
  });

  test('自适应换档经可回滚事务写入（BUG-4460）', () {
    final FunctionBody apply = page.body('_applyAdaptiveQuality');
    final Expression transaction = callsNamed(
      apply,
      'runAdaptiveQualitySwitch',
    ).single;
    expect(
      namedArgumentOf(transaction, 'targetIndex')?.toSource(),
      'decision.targetIndex',
    );
    expect(
      hasAssignment(
        apply,
        'client.adaptiveQualityIndex',
        'decision.targetIndex',
      ),
      isFalse,
    );
  });
}
