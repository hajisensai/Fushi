import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import 'video_fushi_page_source_corpus.dart';

/// BUG-1329 的静态守卫：下载 / 导入字幕后，字幕轨列表必须**当场**多出那一条，而不是
/// 作废整份枚举缓存、等一个在面板已经开着时永远不会再来的「进入字幕分类」事件。
///
/// media_kit 跑不了 headless、ffmpeg 枚举也不能在单测里真跑，所以这里锁调用点契约：
///  - 两个落盘点（Jimaku 下载 / 外挂导入）都调 `_registerImportedSubtitleSource`；
///  - 旧的 `_invalidateSubtitleMenuSourcesCache`（清缓存 key 等下次重探）彻底消失；
///  - `_subtitleMenuLoading` 的每一个置真点都有配对的收敛路径，不存在「抛错就永远转圈」。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  test('BUG-1329: Jimaku 下载完把新档就地并入字幕轨列表', () {
    final FunctionBody body = page.body('_applyDownloadedLibrarySubtitle');
    final VariableDeclarationStatement applied =
        nodesOf<VariableDeclarationStatement>(body).singleWhere(
          (VariableDeclarationStatement statement) => statement
              .variables
              .variables
              .any((VariableDeclaration v) => v.name.lexeme == 'applied'),
        );
    expect(applied.variables.isFinal, isTrue);
    expect(applied.variables.type?.toSource(), 'bool');
    // 文件已经落盘，解析失败也应显示。登记必须在同一层，途中不能再加条件。
    final Statement register = statementsMatching(
      body,
      '_registerImportedSubtitleSource(downloaded);',
    ).single;
    expect(applied.parent, same((body as BlockFunctionBody).block));
    final List<Statement> rest = statementsAfter(applied);
    expect(rest, contains(same(register)));
    expect(
      rest
          .takeWhile((Statement s) => s != register)
          .expand((Statement s) => nodesOf<IfStatement>(s)),
      isEmpty,
    );
  });

  test('BUG-1329: 导入外挂字幕后把新档就地并入字幕轨列表', () {
    expect(
      countExpressions(
        page.body('_importExternalSubtitleInner'),
        '_registerImportedSubtitleSource(dest)',
      ),
      1,
    );
  });

  test('BUG-1329: 并入不重探容器、不重置枚举缓存 key', () {
    final FunctionBody body = page.body('_registerImportedSubtitleSource');
    expect(
      callsNamed(body, 'sameExternalSubtitlePathForMenu'),
      isNotEmpty,
      reason: '已在列表里的同一路径不能再插一条重复行',
    );
    expect(hasAssignment(body, '_subtitleMenuSourcesPath', 'null'), isFalse);
    expect(identifiersIn(body), isNot(contains('_subtitleMenuLoading')));
  });

  test('BUG-1329: 旧的「清缓存等下次重探」路径已彻底移除', () {
    // 此约束有意覆盖注释。
    expect(
      readVideoFushiSource(),
      isNot(contains('_invalidateSubtitleMenuSourcesCache')),
    );
  });

  test('BUG-1329: YouTube 字幕轨 cue 解析抛错也要收掉加载条', () {
    final FunctionBody body = page.body('_resolveYoutubeTrackCues');
    final TryStatement guarded = nodesOf<TryStatement>(body).singleWhere(
      (TryStatement t) =>
          callsNamed(t.body, 'resolveYoutubeCaptionCues').isNotEmpty,
    );
    expect(
      hasAssignment(guarded.finallyBlock!, '_subtitleMenuLoading', 'false'),
      isTrue,
      reason: 'cue 解析抛错也必须在 finally 收敛加载态',
    );
  });

  test('BUG-1329: 字幕轨枚举单出口收敛加载态', () {
    final FunctionBody body = page.body('_ensureSubtitleMenuSourcesLoaded');
    final List<AssignmentExpression> writes = nodesOf<AssignmentExpression>(
      body,
    );
    final AssignmentExpression start = writes.singleWhere(
      (AssignmentExpression a) =>
          sameCode(a.toSource(), '_subtitleMenuLoading = true'),
    );
    // BUG-5887：复位与写入枚举结果合成一次 notifier 更新，忽略开头清空旧状态的分支。
    final List<RecordLiteralField> resets = <RecordLiteralField>[
      for (final AssignmentExpression a in writes)
        if (a.offset > start.end &&
            a.leftHandSide.toSource() == '_subtitleMenu.value')
          ...nodesOf<RecordLiteralField>(a.rightHandSide).where(
            (RecordLiteralField field) =>
                sameCode(field.toSource(), 'loading: false'),
          ),
    ];
    expect(resets, hasLength(1), reason: '置真之后必须有且仅有一次复位');
  });
}
