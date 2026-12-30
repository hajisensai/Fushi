import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/lookup_popup_settings_port.dart';

void main() {
  test('没有上限：只乘界面缩放，来回换算不走样', () {
    const LookupPopupSurfaceGeometry g = LookupPopupSurfaceGeometry(
      uiScale: 1.25,
    );
    expect(g.cardOf(const Size(400, 320)), const Size(500, 400));
    expect(
      g.settingFor(const Size(400, 320), width: 600),
      const Size(480, 320),
      reason: '没拖的高原样留着',
    );
  });

  test('游戏里的卡等比缩进上限，宽高比不变', () {
    const LookupPopupSurfaceGeometry g = LookupPopupSurfaceGeometry(
      maxCard: Size(600, 400),
    );
    expect(g.cardOf(const Size(500, 300)), const Size(500, 300));
    expect(g.cardOf(const Size(1000, 1000)), const Size(400, 400));
  });

  test('卡被高度压小了：只拖宽时图上仍然跟手', () {
    const LookupPopupSurfaceGeometry g = LookupPopupSurfaceGeometry(
      uiScale: 1.25,
      maxCard: Size(600, 400),
    );
    const Size setting = Size(800, 800);
    expect(g.cardOf(setting), const Size(400, 400));
    final Size next = g.settingFor(setting, width: 440);
    expect(next.height, 800);
    expect(g.cardOf(next).width, closeTo(440, 0.01));
  });
}
