import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// Guards the BUG-959 fix: the local video/book shelf first paint must stay fast.
///
/// Collection grouping ran an N+1: `_loadLibraryMaps` / `_loadShelfMaps` called
/// `getCollectionItems(c.id)` once PER collection just to compute the in-group
/// sortIndex, gating the collection-row render on a serial chain. The fix reads the
/// membership with one query + in-memory grouping.
///
/// The other half of BUG-959 — local covers must be decoded with a size cap — is held
/// for the whole of `lib/` by `local_cover_decode_guard_test.dart`.
///
/// Source-level guard is the strongest landing layer: these live on private methods
/// of ~7300-line page states that cannot be stood up in a widget test without a
/// controller + DB + real files. The DB equivalence of `getAllCollectionItems` is
/// covered behaviorally in `test/database/media_collections_dao_test.dart`.
void main() {
  // God 拆分（2026-08）后合集 DAO 居 library part。
  final DartSource dbSrc = DartSource.file(
    '../packages/fushi_core/lib/src/database/database_library.part.dart',
  );
  final DartSource videoPage = DartSource.library(
    'lib/src/pages/implementations/home_video_page.dart',
  );
  final DartSource historyPage = DartSource.library(
    'lib/src/pages/implementations/reader_fushi_history_page.dart',
  );

  /// 预取链上所有**存在的**方法体并集（按语法树跨 `part` 定位）。
  ///
  /// 本组守卫的主体是「库页排序/分组映射的预取路径」，不是某一个方法名。
  /// 视频页后来把 `_loadLibraryMaps` 拆成「代次薄壳 + `_loadLibraryMapsInner`
  /// 真身」，N+1 收敛随之搬进 Inner——只盯外层名字会把一次纯重构报成回归。
  /// 取并集后，拆分/合并都不会假红；而整条链被改名则 [bodies] 为空、响亮地红出来。
  List<FunctionBody> chainBodies(DartSource source, List<String> names) {
    final List<FunctionBody> bodies = <FunctionBody>[
      for (final String name in names)
        for (final AstNode decl in source.functionsNamed(name))
          switch (decl) {
            MethodDeclaration() => decl.body,
            FunctionDeclaration() => decl.functionExpression.body,
            _ => fail('意外的声明类型：${decl.runtimeType}'),
          },
    ];
    expect(bodies, isNotEmpty, reason: '预取链上的方法全部消失（改名？）：$names');
    return bodies;
  }

  group('BUG-959 · 合集 N+1 收敛为单查询', () {
    test('database.dart 提供 getAllCollectionItems 批量查询', () {
      final AstNode decl = dbSrc.declaration('getAllCollectionItems');
      final (
        TypeAnnotation? returnType,
        FormalParameterList? params,
      ) = switch (decl) {
        MethodDeclaration() => (decl.returnType, decl.parameters),
        FunctionDeclaration() => (
          decl.returnType,
          decl.functionExpression.parameters,
        ),
        _ => fail('意外的声明类型：${decl.runtimeType}'),
      };
      expect(returnType?.toSource(), 'Future<List<MediaCollectionItemRow>>');
      expect(params?.parameters, isEmpty);
    });

    test('_loadLibraryMaps 预取链一次取齐归属，不再逐合集 getCollectionItems', () {
      final List<FunctionBody> bodies = chainBodies(videoPage, const <String>[
        '_loadLibraryMaps',
        '_loadLibraryMapsInner',
      ]);
      expect(
        bodies.any(
          (FunctionBody b) =>
              callsNamed(b, 'loadVideoLibraryMembership').isNotEmpty,
        ),
        isTrue,
        reason: '视频页合集分组必须一次取齐归属，否则合集行渲染被 N+1 gate（BUG-959）。',
      );
      expect(
        bodies.any(
          (FunctionBody b) => callsNamed(b, 'getAllCollectionItems').isNotEmpty,
        ),
        isFalse,
        reason: '不把整张成员表搬进 UI isolate（BUG-5595：媒体服务器镜像让它达数万行）。',
      );
      expect(
        bodies.any(
          (FunctionBody b) => callsNamed(b, 'getCollectionItems').isNotEmpty,
        ),
        isFalse,
        reason: '不得再逐合集查询（N+1）。',
      );
    });

    test('_loadShelfMaps 一次查书架种类的成员，不再逐合集 getCollectionItems', () {
      final List<FunctionBody> bodies = chainBodies(historyPage, const <String>[
        '_loadShelfMaps',
        '_loadShelfMapsInner',
      ]);
      expect(
        bodies.any(
          (FunctionBody b) => callsNamed(b, 'getCollectionItemsOfKinds').any(
            (Expression call) =>
                call is MethodInvocation &&
                call.argumentList.arguments.length == 1 &&
                sameCode(
                  call.argumentList.arguments.single.argumentExpression
                      .toSource(),
                  'shelfKinds',
                ),
          ),
        ),
        isTrue,
        reason:
            '书架页合集分组必须一次查全部书 / 字幕书成员（BUG-959），且不读别的'
            '种类：媒体服务器镜像的视频成员可达数万行（BUG-5595）。',
      );
      expect(
        bodies.any(
          (FunctionBody b) => callsNamed(b, 'getCollectionItems').isNotEmpty,
        ),
        isFalse,
        reason: '不得再逐合集查询（N+1）。',
      );
    });
  });
}
