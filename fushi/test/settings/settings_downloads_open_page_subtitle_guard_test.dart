import 'package:analyzer/dart/ast/ast.dart' show Expression;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';

import '../helpers/dart_decl_ast.dart' show DartSource;

/// 「下载」设置分类里那条直达下载页的导航项，副标题此前写的是
/// `download_settings`（「下载设置」）——与本分类的 summary 同一个词，用户看到的
/// 就是「下载设置里面还有一个下载设置」。它打开的是下载**页**（任务 / 资源 /
/// 订阅），副标题必须说这个。用源码断言（零 harness 依赖）。
void main() {
  test(
    'downloads.open_page subtitle names the page, not "download settings"',
    () {
      final DartSource ast = DartSource.library(
        'lib/src/settings/settings_schema_downloads.dart',
      );
      final Map<String, Expression> args = ast.namedArgumentsOfCallWith(
        ast.unit,
        'id',
        "'downloads.open_page'",
      );
      final Expression? subtitle = args['subtitle'];
      expect(subtitle, isNotNull, reason: 'downloads.open_page 必须声明 subtitle');
      final String subtitleCode = ast.code(subtitle!);
      expect(subtitleCode, contains('t.settings_downloads_open_page_hint'));
      expect(subtitleCode, isNot(contains('t.download_settings')));
    },
  );

  // 上面那条只钉 key 名：把新 key 的**值**改成「下载设置」，它照样绿。真正的
  // 不变式是两段文案不同——副标题说的是它打开的那个页面，不是本分类的 summary。
  testWidgets('the subtitle text itself differs from the category summary', (
    WidgetTester tester,
  ) async {
    for (final AppLocale locale in <AppLocale>[AppLocale.en, AppLocale.zhCn]) {
      LocaleSettings.setLocale(locale);
      expect(
        t.settings_downloads_open_page_hint,
        isNot(t.download_settings),
        reason: '$locale：副标题说的是它打开的那个页面，不是本分类的 summary',
      );
    }
  });
}
