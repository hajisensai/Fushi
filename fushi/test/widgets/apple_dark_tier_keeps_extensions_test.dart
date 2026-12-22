// BUG-5208：FushiAppleDarkTier.darkTierOf 重走 buildFushiThemeData 时没合并源主题的
// 扩展——Apple 深色档子树（阅读器 / 播放器 / 视频 chrome、歌词页）里源主题上工厂以外
// 的扩展整个丢掉。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial;
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart'
    show FushiAppleDarkTier;
import 'package:material_ui/material_ui.dart';

/// 工厂以外挂上去的扩展替身。
@immutable
class _ExtraExtension extends ThemeExtension<_ExtraExtension> {
  const _ExtraExtension(this.tag);

  final String tag;

  @override
  _ExtraExtension copyWith({String? tag}) => _ExtraExtension(tag ?? this.tag);

  @override
  _ExtraExtension lerp(covariant ThemeExtension<_ExtraExtension>? other, _) =>
      this;
}

void main() {
  ThemeData lightTheme({required bool apple}) {
    final ThemeData built = buildFushiThemeData(
      scheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1E3A8A)),
      textTheme: Typography.material2021().black,
      glass: apple ? FushiGlassMaterial.minimal : FushiGlassMaterial.off,
      glassDesign: apple,
    );
    return built.copyWith(
      platform: TargetPlatform.windows,
      extensions: [...built.extensions.values, const _ExtraExtension('x')],
    );
  }

  for (final bool apple in <bool>[false, true]) {
    final String label = apple ? 'Apple' : 'MD3';

    testWidgets('$label：深色档子树读得到源主题上的其它扩展', (WidgetTester tester) async {
      late ThemeData inner;
      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme(apple: apple),
          home: FushiAppleDarkTier(
            child: Builder(
              builder: (BuildContext context) {
                inner = Theme.of(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      // Apple 下确实换成了深色档（不是原样透传），断言才有意义。
      expect(
        inner.colorScheme.brightness,
        apple ? Brightness.dark : Brightness.light,
      );
      expect(inner.extension<_ExtraExtension>()?.tag, 'x');
      expect(inner.platform, TargetPlatform.windows);
    });

    test('$label：深色档的卡片 / 对话框形状与源主题同一族（连续曲率）', () {
      final ThemeData source = lightTheme(apple: apple);
      final ThemeData dark = FushiAppleDarkTier.darkTierOf(source);
      expect(source.cardTheme.shape, isA<RoundedSuperellipseBorder>());
      expect(dark.cardTheme.shape, isA<RoundedSuperellipseBorder>());
      expect(
        dark.dialogTheme.shape.runtimeType,
        source.dialogTheme.shape.runtimeType,
      );
    });
  }
}
