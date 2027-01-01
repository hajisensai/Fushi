import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/music/music_now_playing_bar.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_solid_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:material_ui/material_ui.dart';

/// BUG-7046：音量滑杆的轨道顶到弹层右边缘，左右边距不一样。
void main() {
  testWidgets('滑杆与弹层右边的距离 = 图标与左边的距离', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: false,
        ),
        builder: (BuildContext _, Widget? child) =>
            FushiGlassScope(child: child!),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: MusicVolumePanel.width,
              child: MusicVolumePanel(
                volume: 48,
                onChanged: (_) {},
                onChangeEnd: () {},
              ),
            ),
          ),
        ),
      ),
    );
    final Rect panel = tester.getRect(find.byType(MusicVolumePanel));
    final Rect icon = tester.getRect(find.byType(FushiIcon).first);
    final Rect slider = tester.getRect(find.byType(FushiSolidSlider));
    expect(icon.left - panel.left, MusicVolumePanel.inset);
    expect(panel.right - slider.right, MusicVolumePanel.inset);
    expect(slider.left, greaterThan(icon.right));
  });
}
