import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_design_tokens.dart';

CupertinoThemeData fushiCupertinoTheme(
  ColorScheme scheme, {
  String? fontFamily,
  List<String>? fontFamilyFallback,
  Locale? locale,
  TextBaseline? textBaseline,
}) {
  final Brightness brightness = scheme.brightness;
  // Cupertino (iOS) chrome text follows the Apple design system's type scale
  // ([FushiAppleTypeScale], Apple HIG text styles mapped onto the 15 Material
  // roles): body = Body 17, nav title = Headline 17 semibold, large title =
  // Large Title 34 bold. Tracking follows the scale (SF tracking on Apple
  // platforms for Latin, 0 elsewhere / for CJK). Passing locale, baseline, and
  // fallback chain preserves CJK / tall-script line-height floors (1.4) and
  // script glyph fallbacks inside Cupertino widgets.
  final TextStyle base = TextStyle(
    color: scheme.onSurface,
    fontFamily: fontFamily,
    fontFamilyFallback: fontFamilyFallback,
    locale: locale,
    textBaseline: textBaseline,
  );
  final TextTheme apple = FushiAppleTypeScale.buildTextTheme(base);
  return CupertinoThemeData(
    brightness: brightness,
    primaryColor: scheme.primary,
    primaryContrastingColor: scheme.onPrimary,
    barBackgroundColor: scheme.surface.withValues(alpha: 0.94),
    scaffoldBackgroundColor: scheme.surface,
    textTheme: CupertinoTextThemeData(
      primaryColor: scheme.primary,
      textStyle: apple.bodyLarge,
      navTitleTextStyle: apple.titleLarge,
      navLargeTitleTextStyle: apple.displaySmall,
    ),
  );
}
