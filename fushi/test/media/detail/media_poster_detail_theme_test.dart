import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('详情页的页面底色与正文铺的 surface 同色（滚动后的顶栏取页面底色）', () {
    const FushiCoverBlockColors colors = FushiCoverBlockColors(
      container: Color(0xFFDDD7F0),
      onContainer: Color(0xFF231A4C),
      accent: Color(0xFF231A4C),
      watermarkOpacity: 0.1,
    );
    for (final Brightness brightness in Brightness.values) {
      for (final bool apple in <bool>[false, true]) {
        final ThemeData theme = mediaPosterDetailTheme(
          buildFushiThemeData(
            scheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF386A58),
              brightness: brightness,
            ),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.off,
            glassDesign: apple,
          ),
          colors,
        );
        expect(
          theme.scaffoldBackgroundColor,
          theme.colorScheme.surface,
          reason: '$brightness apple=$apple',
        );
        expect(theme.canvasColor, theme.colorScheme.surface);
      }
    }
  });
}
