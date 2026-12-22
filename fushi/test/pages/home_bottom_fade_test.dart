import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/home_bottom_fade.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('首页底部渐隐：从底栏上沿开始淡，到底栏中线全透明', () {
    final LinearGradient g = homeBottomFadeGradient(height: 800, inset: 100);
    expect(g.stops, <double>[0, (800 - 100) / 800, (800 - 50) / 800]);
    expect(g.colors.last.a, 0);
    expect(g.colors.first.a, 1);
  });
}
