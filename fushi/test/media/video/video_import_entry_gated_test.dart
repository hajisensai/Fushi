import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_decl_ast.dart';

/// 源码守卫（Phase 3）：「新导入视频」入口必须门控在编译期常量
/// `kVideoImportEnabled` 后，且默认 `false`——防回归把入口直接挂出来。
///
/// 这是 UI 可见性约束，纯 widget 测试也能验，但用源码扫描钉死「入口被该常量
/// 门控」这一结构关系，避免有人改 build 时漏掉门控。书架仍展示已导入视频、点开
/// 仍可播放查词，不受此门控影响。
void main() {
  test('kVideoImportEnabled 常量存在且默认 false（入口隐藏）', () {
    final DartSource flags = DartSource.file(
      'lib/src/media/video/video_feature_flags.dart',
    );
    expect(
      sameCode(
        flags.declarationCode('kVideoImportEnabled'),
        'const bool kVideoImportEnabled = false;',
      ),
      isTrue,
    );
  });

  test('书架页头的视频导入入口被 if (kVideoImportEnabled) 门控', () {
    final DartSource shelf = DartSource.library(
      'lib/src/pages/implementations/reader_fushi_history_page.dart',
    );
    final FunctionBody header = shelf.body('_buildPageHeader');
    final Expression entry = callsNamed(header, '_headerAction').singleWhere(
      (Expression action) =>
          namedArgumentOf(action, 'onTap')?.toSource() == '_openVideoImport',
    );
    final IfElement gate = entry.parent! as IfElement;
    expect(gate.expression.toSource(), 'kVideoImportEnabled');
    expect(gate.thenElement, same(entry), reason: '门控必须直接作用于视频导入按钮');
  });
}
