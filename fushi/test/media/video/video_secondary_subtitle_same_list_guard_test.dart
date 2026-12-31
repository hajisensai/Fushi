import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_decl_ast.dart';

/// BUG-900 守卫：副字幕（视频双字幕副层）必须与主字幕轨行**共用同一份可用字幕列表**
/// [_subtitleMenuSources]（内嵌轨 + 同目录外挂文件），而不是只取内嵌轨。
///
/// 回归历史：`_buildSecondarySubtitleRows` 曾把 `_subtitleMenuSources` 过滤成
/// `.where((s) => s.isEmbedded)`，外挂 sidecar 字幕文件（用户下载的 .srt/.ass，最常见
/// 的「添加字幕」方式）被整批排除 → 用户报「副字幕没办法添加」。选择链路
/// `_selectSecondarySubtitleSource` → `loadCuesForSource` → `toPersistedValue` 本就
/// 支持外挂，只有列表构建与恢复把外挂挡在门外。
///
/// 私有 State 方法（`_build*` / `_restore*`）无法直接 widget 测试（需整页真
/// [VideoPlayerController]），故按 CLAUDE.md「源码扫描守卫」层锁死两条不变量：
///  1. 副字幕行遍历完整 `_subtitleMenuSources`，不得再引入 `isEmbedded` 过滤。
///  2. 副字幕恢复对称支持外挂绝对路径（`SubtitleSource.external` + 文件存在判据），
///     否则重开视频副字幕丢失。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  test('副字幕行遍历完整可用列表（不得过滤成 isEmbedded）', () {
    final FunctionBody body = page.body('_buildLibrarySecondarySubtitleRows');
    final ForEachPartsWithDeclaration loop =
        nodesOf<ForEachPartsWithDeclaration>(body).singleWhere(
          (ForEachPartsWithDeclaration part) =>
              part.loopVariable.toSource() == 'final SubtitleSource source',
        );
    expect(loop.iterable.toSource(), '_menuSubtitleSources');
    expect(
      callsNamed(
        body,
        'where',
      ).where((Expression call) => identifiersIn(call).contains('isEmbedded')),
      isEmpty,
    );
  });

  final FunctionBody restore = page.body('_restoreLibrarySecondarySubtitle');
  test('副字幕恢复对称支持外挂绝对路径（SubtitleSource.external + 文件存在）', () {
    expect(callsNamed(restore, 'external'), isNotEmpty);
    expect(
      page.bodyCode('_restoreLibrarySecondarySubtitle'),
      contains('SubtitleSource.external('),
    );
    expect(
      countExpressions(restore, 'await File(ref.path).exists()'),
      1,
      reason: '外挂源可能在网络盘上，必须异步校验文件存在（BUG-3756）',
    );
    expect(callsNamed(restore, 'existsSync'), isEmpty);
    expect(countExpressions(restore, 'ref is SubtitleTrackEmbedded'), 1);
  });

  test('副字幕内嵌轨恢复从真实枚举取源（带 codec），不凭持久化串自拼', () {
    expect(callsNamed(restore, 'embedded'), isEmpty);
    final Expression match = callsNamed(restore, '_firstMatching').single;
    expect(
      callsNamed(match, 'listAllSubtitleSources'),
      isNotEmpty,
      reason: '自拼的内嵌源缺 codec，重开时解析不到副字幕',
    );
  });
}
