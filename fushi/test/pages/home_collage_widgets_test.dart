import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/home_collage_widgets.dart';
import 'package:material_ui/material_ui.dart';

/// BUG-4902（H3）：MD3 手机内容底部渐隐。同文件原有的拼贴网格测试（BUG-4903）随那套
/// 组件删除；首页现在的「继续」不出格由 `home_dashboard_page_test.dart` 守。
void main() {
  group('首页底部渐隐', () {
    test('底部渐隐：从底栏上沿开始淡，到底栏中线全透明', () {
      final LinearGradient g = homeBottomFadeGradient(height: 800, inset: 100);
      expect(g.stops, <double>[0, (800 - 100) / 800, (800 - 50) / 800]);
      expect(g.colors.last.a, 0);
      expect(g.colors.first.a, 1);
    });
  });
}
