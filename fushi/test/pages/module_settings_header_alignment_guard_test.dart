import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import '../helpers/dart_decl_ast.dart' show DartSource;
import '../helpers/source_guard.dart';

/// BUG-1658 守卫：模块壳（视频/书架/漫画/游戏）的「设置」分区与兄弟分区共享同一个
/// 分段导航页头，页头必须逐像素对齐——其余分区都是 readerShelf 全出血、页头只有
/// FushiPageHeader 自身的 spacing.page 内边距。ModuleSettingsView 一旦再把整页
/// （页头在内）包进带侧向留白 / 居中限宽的 DesktopContentLayout（当年是它的
/// settings 档，该档位已删），切到「设置」时顶栏选择条就会整体偏移、宽度包络
/// 也变（用户实报「设置和其他页面的左右边距不同、每个子页的顶栏选择组件宽度
/// 不同」）。
///
/// 正文的横向缩进由 renderer 的 detailHorizontalInsets 自持。
void main() {
  test('BUG-1658: ModuleSettingsView 不得用 DesktopContentLayout 包住共享页头', () {
    final String src = File(
      'lib/src/pages/implementations/module_settings_view.dart',
    ).readAsStringSync();
    // 剥掉行注释再扫：注释里允许提及这些名字（解释为什么不能用），只有真实代码
    // 引用才算违规。
    final String code = maskComments(src);
    expect(
      code.contains('DesktopContentLayout'),
      isFalse,
      reason:
          '设置分区的页头必须与兄弟分区（readerShelf 全出血）同构对齐，'
          '不得再叠 DesktopContentLayout 的侧向留白/限宽（BUG-1658）',
    );
    expect(
      code.contains('DesktopContentKind'),
      isFalse,
      reason: 'ModuleSettingsView 不应引用任何 DesktopContentKind 档位（BUG-1658）',
    );
    expect(
      code.contains('FushiPageHeader.customTitle'),
      isTrue,
      reason:
          '分段导航页头必须仍经 FushiPageHeader.customTitle 渲染，'
          '与兄弟分区同一页头组件',
    );
  });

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
