import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/theme_fixture.dart';

// 颜色可以自己选；选「跟随系统取色」时 Apple 设计系统直接用系统强调色原值（用户
// 2026-12-22「颜色还是可自定义吧，但是跟随系统色要真正跟随」）。

void main() {
  ThemeNotifier notifier(Map<String, String> prefs) {
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    final ThemeNotifier theme = ThemeNotifier(db, () => const TextTheme())
      ..loadFromPrefsSnapshot(prefs);
    addTearDown(() async {
      theme.dispose();
      await db.close();
    });
    return theme;
  }

  Map<String, String> prefs(String design, String key) => <String, String>{
    'design_system': PrefCodec.encode(design),
    'app_theme_key': PrefCodec.encode(key),
  };

  test('Apple 设计下选了颜色就用选的颜色', () {
    final ThemeNotifier red = notifier(prefs('glass', 'm3-red'));
    expect(red.appThemeKey, 'm3-red');
    expect(red.exactSystemAccent, isNull);
    final double hue = HSLColor.fromColor(red.theme.colorScheme.primary).hue;
    expect(hue < 30 || hue > 330, isTrue, reason: 'hue=$hue');
  });

  test('跟随系统但系统不给强调色（iOS）时是系统蓝，不是黑白', () {
    final ThemeNotifier theme = notifier(prefs('glass', 'system-theme'));
    expect(theme.theme.colorScheme.primary, kAppleSystemBlue);
    expect(theme.systemThemeSwatchColor, kAppleSystemBlue);
  });

  test('系统强调色原样使用，灰色也不变蓝', () {
    for (final Color accent in const <Color>[
      Color(0xFF0078D4),
      Color(0xFFE81123),
      Color(0xFF6B6B6B),
    ]) {
      final ColorScheme scheme = appleColorScheme(
        ColorScheme.fromSeed(seedColor: Colors.teal),
        accent: accent,
      );
      expect(scheme.primary, accent);
    }
  });

  test('看不清的系统色只调明度到 3:1', () {
    double contrast(Color a, Color b) {
      final double x = a.computeLuminance() + 0.05;
      final double y = b.computeLuminance() + 0.05;
      return x > y ? x / y : y / x;
    }

    const Color yellow = Color(0xFFFFB900);
    final Color light = appleReadableAccent(yellow, Brightness.light);
    expect(contrast(light, Colors.white), inInclusiveRange(3, 3.3));
    expect(appleReadableAccent(yellow, Brightness.dark), yellow);

    final Color dark = appleReadableAccent(Colors.black, Brightness.dark);
    expect(contrast(dark, const Color(0xFF1C1C1E)), inInclusiveRange(3, 3.3));
  });

  test('系统色是纯黑 / 纯白时仍移到看得清的明度', () {
    double contrast(Color a, Color b) {
      final double x = a.computeLuminance() + 0.05;
      final double y = b.computeLuminance() + 0.05;
      return x > y ? x / y : y / x;
    }

    final Color onDark = appleReadableAccent(Colors.black, Brightness.dark);
    expect(contrast(onDark, const Color(0xFF1C1C1E)), greaterThanOrEqualTo(3));
    final Color onLight = appleReadableAccent(Colors.white, Brightness.light);
    expect(contrast(onLight, Colors.white), greaterThanOrEqualTo(3));
  });
}
