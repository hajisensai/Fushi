import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// TODO-1000：视频制卡委托给 ImmersionMiningEngine 后的标题、记账和失败反馈。
void main() {
  final DartSource source = DartSource.file(
    'lib/src/pages/implementations/video_fushi/lookup_mining.part.dart',
  );
  const String owner = '_VideoLookupMining';
  final FunctionBody land = source.body('_landVideoMine', owner: owner);

  test('delegate passes playlist documentTitle (TODO-761 guard)', () {
    final FunctionBody mine = source.body('_mineVideoCard', owner: owner);
    final Statement snapshot = singleStatement(
      mine,
      'final String? documentTitle = _videoMiningDocumentTitle();',
    );
    final Expression request = callsNamed(
      mine,
      'ImmersionMiningRequest',
    ).single;
    expect(
      snapshot.end,
      lessThan(request.offset),
      reason:
          'queued mining must snapshot the playlist-aware title at tap time',
    );
    expect(
      namedArgumentOf(request, 'source')?.toSource(),
      'AnkiMiningSource.video',
    );
    expect(
      namedArgumentOf(request, 'documentTitle')?.toSource(),
      'documentTitle',
    );
  });

  test('accounting stays on describeMineOutcome().record, not hand-rolled', () {
    expect(countExpressions(land, 'described.record'), isPositive);
    expect(
      countExpressions(source.units.single, 'success && updateNote == null'),
      0,
    );
  });

  test('aborted branch still surfaces an OSD (no silent failure)', () {
    final Statement branch = nodesOf<IfStatement>(land)
        .singleWhere(
          (IfStatement s) => s.expression.toSource() == 'res.aborted',
        )
        .thenStatement;
    final Statement abort = singleStatement(
      branch,
      'return const MinePopupResult.told();',
    );
    // 带 retry 的结果卡和普通提示都必须在中止返回之前发出。
    for (final String name in const <String>['_showOsd', '_showMineOsd']) {
      expect(
        callsNamed(
          branch,
          name,
        ).any((Expression call) => call.end < abort.offset),
        isTrue,
        reason: name,
      );
    }
  });
}
