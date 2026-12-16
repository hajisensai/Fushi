import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import '../helpers/dart_decl_ast.dart' show DartSource;
import '../helpers/source_guard.dart';

/// BUG-1658：模块设置分区已移除，查词、下载和扩展页仍须保持页头对齐。
void main() {
  test('BUG-1658: 查词页页头必须在 DesktopContentLayout(dictionary) 之外', () {
    final String src = DartSource.file(
      'lib/src/pages/implementations/home_dictionary_page.dart',
    ).bodyCode('_buildPageFor', owner: '_HomeDictionaryPageState');
    final int header = src.indexOf('_buildPageHeader(');
    final int layout = src.indexOf('DesktopContentLayout(');
    expect(header, greaterThanOrEqualTo(0), reason: '查词页应有大标题页头');
    expect(
      layout,
      greaterThanOrEqualTo(0),
      reason: '查词正文仍应保留 dictionary 档的文字流留白',
    );
    // 代码顺序 = widget 树顺序：页头调用必须先于（即位于）DesktopContentLayout
    // 之外，否则 dictionary 档的 16/24px 侧向留白会把页头挤得比库页窄（BUG-1658）。
    expect(
      header,
      lessThan(layout),
      reason: '查词页页头被包进 DesktopContentLayout，会与书架/视频/游戏页头错位',
    );
  });

  test('BUG-1658: 下载页 / 浏览器扩展页不得回退旧 AppBar 小标题页头', () {
    for (final String path in <String>[
      'lib/src/pages/implementations/browse_page.dart',
      'lib/src/pages/implementations/browser_extension_page.dart',
    ]) {
      final String code = maskComments(File(path).readAsStringSync());
      expect(
        code.contains('appBar:'),
        isFalse,
        reason:
            '$path 页头已统一为 FushiPageHeader 大标题（BUG-1658），'
            '不得回退 Scaffold.appBar 小标题工具栏',
      );
      // 下载页是 customTitle（分段条作页头主位），扩展页是标准大标题——两种构造
      // 都算统一页头。
      expect(
        path.endsWith('/browse_page.dart')
            ? containsIdentifierCall(
                methodBody(code, 'Widget _buildHeader('),
                'FushiFloatingChromeBar',
              )
            : containsIdentifierCall(code, 'FushiPageHeader'),
        isTrue,
        reason: '$path 必须用 FushiPageHeader 渲染页头（BUG-1658）',
      );
    }
  });
}
