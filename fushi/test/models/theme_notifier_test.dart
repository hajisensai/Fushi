import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show ShellLayoutInstallDefault;
import 'package:fushi/src/utils/system_transparency.dart';
import '../helpers/theme_fixture.dart';

FushiDatabase _testDb() {
  return FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
}

final class _DesignSystemMigrationRaceDatabase extends FushiDatabase {
  _DesignSystemMigrationRaceDatabase()
    : super.forTesting(DatabaseConnection(NativeDatabase.memory()));

  final Completer<void> migrationReloadReadCaptured = Completer<void>();
  final Completer<void> releaseMigrationReloadRead = Completer<void>();

  bool holdNextDesignSystemRead = false;

  @override
  Future<String?> getPref(String key) async {
    final String? value = await super.getPref(key);
    if (key == 'design_system' && holdNextDesignSystemRead) {
      holdNextDesignSystemRead = false;
      migrationReloadReadCaptured.complete();
      await releaseMigrationReloadRead.future;
    }
    return value;
  }
}

void main() {
  late FushiDatabase db;
  late ThemeNotifier notifier;

  TextTheme textThemeBuilder() => const TextTheme();

  setUp(() async {
    db = _testDb();
    await db.prefsCore.load();
    notifier = ThemeNotifier(db, textThemeBuilder);
    await Future<void>.delayed(Duration.zero);
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    notifier.dispose();
    await db.close();
  });

  group('ThemeNotifier presets (2026-10 M3E classic seeds)', () {
    test('10 Material 3 classic seed presets, none carries a brightness', () {
      expect(ThemeNotifier.themePresets.keys, <String>[
        'm3-baseline',
        'm3-indigo',
        'm3-blue',
        'm3-teal',
        'm3-green',
        'm3-yellow',
        'm3-orange',
        'm3-red',
        'm3-pink',
        'm3-neutral',
      ]);
      expect(
        ThemeNotifier.themePresets['m3-baseline']!.seed,
        const Color(0xFF6750A4),
        reason: 'M3 基线紫',
      );
    });

    test('every preset (and system-theme) has a localized label', () {
      for (final String key in <String>[
        'system-theme',
        ...ThemeNotifier.themePresets.keys,
      ]) {
        final String label = ThemeNotifier.themeLabel(key);
        expect(label, isNotEmpty);
        expect(label, isNot(key), reason: '$key 漏配 themeLabel');
      }
    });

    test('themeLabel returns raw key for unknown keys', () {
      expect(ThemeNotifier.themeLabel('unknown-key'), 'unknown-key');
    });

    // 2026-10-05 用户「配色统一成 m3e」：彩色预设走 M3E 默认 vibrant（饱和容器
    // 色块、同色相）；不用 expressive——它会旋转 primary 色相。中性灰走 neutral。
    test('presets use the M3E default variant (neutral stays neutral)', () {
      expect(kFushiDefaultSchemeVariant, DynamicSchemeVariant.vibrant);
      for (final MapEntry<String, ThemePreset> entry
          in ThemeNotifier.themePresets.entries) {
        expect(
          entry.value.variant,
          entry.key == ThemeNotifier.neutralPresetKey
              ? DynamicSchemeVariant.neutral
              : kFushiDefaultSchemeVariant,
          reason: '${entry.key} 没走 M3E 默认变体',
        );
      }
    });

    test('presets are visibly apart: primary hues pairwise distinct', () {
      final List<Color> primaries = <Color>[
        for (final ThemePreset p in ThemeNotifier.themePresets.values)
          ThemeNotifier.buildPresetColorScheme(p, Brightness.light).primary,
      ];
      expect(primaries.toSet().length, primaries.length);
    });

    test('reader paper keys stay in sync with the legacy preset ids', () {
      // 阅读器纸色（TtuReaderSettings.availableThemes）仍按存量旧预设 id 生效，
      // 本次精简不动；它们必须全部能被映射到保留预设。
      expect(
        TtuReaderSettings.availableThemes.toSet(),
        ThemeNotifier.legacyThemePresets.keys.toSet(),
      );
    });

    test('legacy preset ids map to the nearest kept preset by seed hue', () {
      expect(
        ThemeNotifier.legacyPresetReplacement('gray-theme'),
        ThemeNotifier.neutralPresetKey,
      );
      expect(ThemeNotifier.legacyPresetReplacement('black-theme'), 'm3-indigo');
      expect(
        ThemeNotifier.legacyPresetReplacement('eyecare-theme'),
        'm3-green',
      );
      for (final String key in ThemeNotifier.legacyThemePresets.keys) {
        expect(
          ThemeNotifier.themePresets.containsKey(
            ThemeNotifier.legacyPresetReplacement(key),
          ),
          isTrue,
          reason: '$key 没映射到保留预设',
        );
      }
      expect(ThemeNotifier.legacyPresetReplacement('m3-blue'), isNull);
    });

    test(
      'switch uses M3 default role colors (track primary, thumb onPrimary)',
      () {
        final SwitchThemeData sw = notifier.theme.switchTheme;
        // 不覆写滑块 / 轨道色，交回 M3 默认；覆写回 primaryContainer 轨道就是 M2 配法。
        expect(sw.thumbColor, isNull);
        expect(sw.trackColor, isNull);
      },
    );

    test(
      'switch check icon is tinted primary, readable on the onPrimary thumb',
      () {
        final ThemeData theme = notifier.theme;
        final Icon? icon = theme.switchTheme.thumbIcon!.resolve(<WidgetState>{
          WidgetState.selected,
        });
        // 不着色就回落 M3 的 onPrimaryContainer：自定义主题钉主色时它与
        // onPrimary（滑块）可能同黑同白，勾消失。
        expect(icon?.color, theme.colorScheme.primary);

        double contrast(Color a, Color b) {
          final double la = a.computeLuminance();
          final double lb = b.computeLuminance();
          return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
        }

        // 两个撞色场景：深色模式钉深主色、亮色模式钉亮主色。
        for (final (Brightness b, Color pinned) in <(Brightness, Color)>[
          (Brightness.dark, const Color(0xFF1565C0)),
          (Brightness.light, const Color(0xFFFFEB3B)),
        ]) {
          final ColorScheme cs = buildFushiColorScheme(
            seedColor: pinned,
            brightness: b,
            primary: pinned,
          );
          expect(
            contrast(cs.primary, cs.onPrimary),
            greaterThanOrEqualTo(3),
            reason: '${b.name} $pinned：勾（primary）压在滑块（onPrimary）上看不清',
          );
        }
      },
    );
  });

  group('ThemeNotifier: presets never decide brightness (2026-10-06)', () {
    // 用户：「切换主题的时候如果我是深色就要继续保持深色」。此前 setAppThemeKey
    // 选 system-theme 写 brightness_mode=system、选预设写该预设自带的 light/dark。
    test('switching any theme keeps the current brightness_mode', () async {
      await notifier.setBrightnessMode('dark');
      for (final String key in <String>[
        'system-theme',
        ...ThemeNotifier.themePresets.keys,
        'custom-theme',
      ]) {
        await notifier.setAppThemeKey(key);
        expect(notifier.brightnessMode, 'dark', reason: '切到 $key 改写了明暗');
        expect(notifier.isDarkMode, isTrue);
      }
      await notifier.setBrightnessMode('light');
      await notifier.setAppThemeKey('m3-indigo');
      expect(notifier.brightnessMode, 'light');
    });

    test(
      'a stored legacy id reads as its replacement without rewriting prefs',
      () async {
        await db.setPref('app_theme_key', PrefCodec.encode('ecru-theme'));
        await db.setPref('brightness_mode', PrefCodec.encode('dark'));
        await notifier.refreshFromDb();
        expect(notifier.storedAppThemeKey, 'ecru-theme');
        expect(
          notifier.appThemeKey,
          ThemeNotifier.legacyPresetReplacement('ecru-theme'),
        );
        expect(notifier.brightnessMode, 'dark', reason: '旧浅色预设不得强制浅色');
        expect(
          PrefCodec.decode((await db.getPref('app_theme_key'))!, ''),
          'ecru-theme',
          reason: '读取映射不改写偏好',
        );
      },
    );

    test(
      'pure black: legacy black-theme users keep it; toggle is independent',
      () async {
        await db.setPref('app_theme_key', PrefCodec.encode('black-theme'));
        await db.setPref('brightness_mode', PrefCodec.encode('dark'));
        await notifier.refreshFromDb();
        expect(notifier.pureBlackDark, isTrue);
        expect(
          notifier.buildColorScheme(Brightness.dark).surface,
          const Color(0xFF000000),
        );

        await notifier.setAppThemeKey('m3-teal');
        await notifier.setPureBlackDark(true);
        expect(
          notifier.buildColorScheme(Brightness.dark).surface,
          const Color(0xFF000000),
        );
        expect(
          notifier
              .buildColorScheme(Brightness.light)
              .surface
              .computeLuminance(),
          greaterThan(0.9),
          reason: '纯黑只在深色下起作用',
        );
        await notifier.setPureBlackDark(false);
        expect(
          notifier.buildColorScheme(Brightness.dark).surface,
          isNot(const Color(0xFF000000)),
        );
      },
    );
  });

  group('ThemeNotifier defaults', () {
    test('default appThemeKey is system-theme', () {
      expect(notifier.appThemeKey, 'system-theme');
    });

    test('default brightnessMode is system', () {
      expect(notifier.brightnessMode, 'system');
    });

    test('default themeMode is system', () {
      expect(notifier.themeMode, ThemeMode.system);
    });

    test('default appUiScale is 100 percent before a viewport is resolved', () {
      // TODO-374: 无任何持久值（首启）时，种子尚未发生，appUiScale 退回当前自动值
      // （视口未解析前 autoAppUiScale 默认 1.0）。
      expect(notifier.appUiScale, 1.0);
    });

    test('theme returns valid ThemeData', () {
      expect(notifier.theme, isA<ThemeData>());
      expect(notifier.theme.useMaterial3, true);
    });

    test('darkTheme returns valid ThemeData', () {
      expect(notifier.darkTheme, isA<ThemeData>());
      expect(notifier.darkTheme.colorScheme.brightness, Brightness.dark);
    });

    // BUG-1997：深色曾把 scrollbar thickness 留成 `null`，退回 Material 默认 8px。
    // 桌面端 MaterialScrollBehavior 给每个垂直 Scrollable 自动包 Scrollbar，加上全局
    // thumbVisibility=true，那条 8+2px 的覆盖式滚动条常驻在每个列表右侧，压住并
    // **吞掉**最右一列操作按钮的点击（字幕面板的星标）。两个亮度必须同粗细。
    test('GUARD: scrollbar thickness is pinned and identical in both '
        'brightnesses (BUG-1997)', () {
      final double? light = notifier.theme.scrollbarTheme.thickness?.resolve(
        <WidgetState>{},
      );
      final double? dark = notifier.darkTheme.scrollbarTheme.thickness?.resolve(
        <WidgetState>{},
      );

      expect(light, isNotNull, reason: 'null 会退回 Material 默认 8px 的覆盖式滚动条');
      expect(dark, isNotNull, reason: 'null 会退回 Material 默认 8px 的覆盖式滚动条');
      expect(dark, light, reason: '深浅两套主题的滚动条粗细必须一致，否则布局 gutter 只在一种主题下够用');
      expect(light, kFushiScrollbarThickness);
    });

    test('default customThemeSeed is teal', () {
      expect(notifier.customThemeSeed, const Color(0xFF1F4959));
    });

    test('custom color prefs default to null', () {
      expect(notifier.customThemeFontColor, isNull);
      expect(notifier.customThemeBackgroundColor, isNull);
      expect(notifier.customThemeSelectionColor, isNull);
      expect(notifier.customThemePrimaryColor, isNull);
      expect(notifier.customThemeSecondaryColor, isNull);
      expect(notifier.customThemeTertiaryColor, isNull);
      expect(notifier.customThemeContainerColor, isNull);
      expect(notifier.customThemeSentenceAudioHighlightColor, isNull);
      expect(notifier.customThemeLinkColor, isNull);
    });
  });

  group('ThemeNotifier setters', () {
    test('setAppThemeKey persists and changes theme', () async {
      int notifyCount = 0;
      notifier.addListener(() => notifyCount++);
      await notifier.setAppThemeKey('m3-blue');
      expect(notifier.appThemeKey, 'm3-blue');
      // 预设不带明暗：切换不改写 brightness_mode。
      expect(notifier.brightnessMode, 'system');
      expect(notifyCount, greaterThan(0));
    });

    test('TODO-977/BUG-464: audioHighlightColor 是全局偏好，往返持久化且与主题解耦', () async {
      // 默认 null（回退随主题取色）。
      expect(notifier.audioHighlightColor, isNull);

      const Color picked = Color(0xCCFF00AA);
      await notifier.setAudioHighlightColor(picked);
      expect(notifier.audioHighlightColor, picked);

      // 重新从 DB 加载也保留——证明它是持久全局偏好，不依赖任何主题条目。
      final ThemeNotifier reloaded = ThemeNotifier(db, textThemeBuilder);
      addTearDown(reloaded.dispose);
      await reloaded.refreshFromDb();
      expect(reloaded.audioHighlightColor, picked);

      // 置 null 清除（关闭开关 → 回退）。
      await notifier.setAudioHighlightColor(null);
      expect(notifier.audioHighlightColor, isNull);
    });

    test('setBrightnessMode persists and notifies', () async {
      int notifyCount = 0;
      notifier.addListener(() => notifyCount++);
      await notifier.setBrightnessMode('dark');
      expect(notifier.brightnessMode, 'dark');
      expect(notifier.themeMode, ThemeMode.dark);
      expect(notifier.isDarkMode, true);
      expect(notifyCount, 1);
    });

    test('setAppUiScale persists a concrete value, clamps to 30-300 percent, '
        'and notifies', () async {
      int notifyCount = 0;
      notifier.addListener(() => notifyCount++);

      await notifier.setAppUiScale(3.5);
      expect(notifier.appUiScale, 3.0);
      expect(notifyCount, 1);

      final ThemeNotifier reloaded = ThemeNotifier(db, textThemeBuilder);
      addTearDown(reloaded.dispose);
      await reloaded.refreshFromDb();
      expect(reloaded.appUiScale, 3.0);

      await notifier.setAppUiScale(0.2);
      expect(notifier.appUiScale, 0.3);
    });

    test(
      'TODO-374: first launch seeds a suitable concrete scale and persists it',
      () async {
        // 首启：无任何持久值。第一次按真实视口解析时把合适值落盘成具体百分比。
        final double seeded = notifier.resolveAppUiScaleForViewport(
          viewport: const Size(1920, 1080),
          platform: TargetPlatform.windows,
        );
        expect(seeded, greaterThan(1.0), reason: '大屏的合适值应放大');
        // 同帧 appUiScale 立刻返回种子值（内存已写）。
        expect(notifier.appUiScale, seeded);

        // 落盘后重载也是同一具体值，不再随视口变化（已是用户可调的具体数值）。
        await Future<void>.delayed(Duration.zero);
        final ThemeNotifier reloaded = ThemeNotifier(db, textThemeBuilder);
        addTearDown(reloaded.dispose);
        await reloaded.refreshFromDb();
        expect(reloaded.customAppUiScale, seeded);

        final double afterResize = reloaded.resolveAppUiScaleForViewport(
          viewport: const Size(800, 600),
          platform: TargetPlatform.windows,
        );
        expect(afterResize, seeded, reason: '种子后界面大小是固定具体值，不随窗口大小自动改变');
      },
    );

    test(
      'TODO-374: an explicit user value is never overwritten by reseed',
      () async {
        await notifier.setAppUiScale(1.7);
        expect(notifier.appUiScale, 1.7);

        final double resolved = notifier.resolveAppUiScaleForViewport(
          viewport: const Size(800, 600),
          platform: TargetPlatform.windows,
        );
        expect(resolved, 1.7, reason: '已有具体值的用户不被重新种子覆盖');
        expect(notifier.autoAppUiScale, lessThan(1.0));
        expect(notifier.customAppUiScale, 1.7);
      },
    );

    test('反馈 j4a5o-RX_W：持久值 300% 在手机视口下按上限生效，换到大屏原值照常生效', () async {
      await notifier.setAppUiScale(3.0);

      final double phone = notifier.resolveAppUiScaleForViewport(
        viewport: const Size(360, 800),
        platform: TargetPlatform.android,
      );
      expect(phone, 1.5, reason: '手机上封顶，设置入口始终够得着');
      expect(notifier.appUiScale, 1.5, reason: '所有消费方读同一个生效值');
      expect(notifier.appUiScaleCap, 1.5);
      expect(notifier.customAppUiScale, 3.0, reason: '持久值不被改写');

      final double desktop = notifier.resolveAppUiScaleForViewport(
        viewport: const Size(1920, 1080),
        platform: TargetPlatform.windows,
      );
      expect(desktop, 3.0);
    });

    test('setCustomThemeSeed persists color', () async {
      await notifier.setCustomThemeSeed(const Color(0xFFFF0000));
      expect(notifier.customThemeSeed, const Color(0xFFFF0000));
    });

    test('custom color prefs round-trip through DB', () async {
      await notifier.setCustomThemeFontColor(const Color(0xFFAABBCC));
      expect(notifier.customThemeFontColor, const Color(0xFFAABBCC));

      await notifier.setCustomThemeFontColor(null);
      expect(notifier.customThemeFontColor, isNull);
    });

    test('applyCustomTheme sets all fields at once', () async {
      // TODO-928: applyCustomTheme 不再带 brightnessMode 参数，也不写 brightness_mode。
      // 切到自定义保留当前全局明暗：先把全局设深色，应用自定义后仍是深色。
      await notifier.setBrightnessMode('dark');
      await notifier.applyCustomTheme(
        seed: const Color(0xFFFF5500),
        fontColor: const Color(0xFFFFFFFF),
        primaryColor: const Color(0xFF0000FF),
      );
      expect(notifier.appThemeKey, 'custom-theme');
      expect(notifier.brightnessMode, 'dark');
      expect(notifier.customThemeSeed, const Color(0xFFFF5500));
      expect(notifier.customThemeFontColor, const Color(0xFFFFFFFF));
      expect(notifier.customThemePrimaryColor, const Color(0xFF0000FF));
    });

    group('TODO-928 · 自定义主题跟随当前全局明暗', () {
      test('切到自定义不改 brightness_mode：当前深色态保持深色', () async {
        await notifier.setBrightnessMode('dark');
        await notifier.applyCustomTheme(seed: const Color(0xFFFF5500));
        expect(notifier.appThemeKey, 'custom-theme');
        expect(notifier.brightnessMode, 'dark');
        expect(notifier.themeMode, ThemeMode.dark);
        expect(notifier.isDarkMode, isTrue);
      });

      test('当前浅色态切自定义保持浅色', () async {
        await notifier.setBrightnessMode('light');
        await notifier.applyCustomTheme(seed: const Color(0xFFFF5500));
        expect(notifier.appThemeKey, 'custom-theme');
        expect(notifier.brightnessMode, 'light');
        expect(notifier.themeMode, ThemeMode.light);
        expect(notifier.isDarkMode, isFalse);
      });

      test('applyCustomTheme 不再写 custom_theme_dark（停止产生第二真值）', () async {
        await notifier.setBrightnessMode('light');
        await notifier.applyCustomTheme(seed: const Color(0xFFFF5500));
        // 未显式写过 custom_theme_dark，getter 仍是默认 false（只读兜底未被污染）。
        expect(notifier.customThemeDark, isFalse);
      });

      test('向后兼容：老深色自定义用户（brightness_mode=dark 已存）不回归明暗', () async {
        // 模拟老用户：历史 applyCustomTheme 双写过 brightness_mode 与 custom_theme_dark。
        await db.setPref('brightness_mode', PrefCodec.encode('dark'));
        await db.setPref('custom_theme_dark', PrefCodec.encode(true));
        await db.setPref('app_theme_key', PrefCodec.encode('custom-theme'));
        await notifier.refreshFromDb();
        expect(notifier.appThemeKey, 'custom-theme');
        expect(notifier.brightnessMode, 'dark');
        expect(notifier.isDarkMode, isTrue);
      });

      test('只读兜底：仅有 custom_theme_dark、无 brightness_mode 时仍判深色', () async {
        // 理论历史路径只写过 custom_theme_dark：brightnessMode 的 custom 回退（:260）
        // 继续读 customThemeDark 作纯兜底，老用户零回归。
        await db.setPref('custom_theme_dark', PrefCodec.encode(true));
        await db.setPref('app_theme_key', PrefCodec.encode('custom-theme'));
        await notifier.refreshFromDb();
        expect(notifier.brightnessMode, 'dark');
        expect(notifier.isDarkMode, isTrue);
      });
    });

    test('material design system keeps the real platform', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await notifier.designSystemPreference.setDesignSystem('material');

      expect(notifier.theme.platform, TargetPlatform.windows);
      expect(notifier.darkTheme.platform, TargetPlatform.windows);
    });

    group('glass design system', () {
      tearDown(() => SystemTransparency.reduceTransparency.value = false);

      test('glass is a visible design system rendered by Material', () async {
        await notifier.designSystemPreference.setDesignSystem('glass');
        expect(notifier.designSystemPreference.designSystem, 'glass');
        expect(isGlassDesignTheme(notifier.theme), isTrue);
      });

      test(
        'glass material is off unless the glass design system is chosen',
        () async {
          await notifier.designSystemPreference.setGlassMaterial(
            FushiGlassMaterial.premium,
          );
          await notifier.designSystemPreference.setDesignSystem('material');
          expect(
            notifier.designSystemPreference.glassMaterialTier,
            FushiGlassMaterial.premium,
          );
          expect(
            notifier.designSystemPreference.glassMaterial,
            FushiGlassMaterial.off,
          );
          expect(
            notifier.theme.extension<FushiGlassTheme>()?.material,
            FushiGlassMaterial.off,
          );

          await notifier.designSystemPreference.setDesignSystem('glass');
          expect(
            notifier.designSystemPreference.glassMaterial,
            FushiGlassMaterial.premium,
          );
          expect(
            notifier.theme.extension<FushiGlassTheme>()?.material,
            FushiGlassMaterial.premium,
          );
        },
      );

      // 2026-11：玻璃画质四档（off / minimal / standard / premium）存在
      // `glass_quality`，缺省精简；旧键 `glass_material`（frosted / liquid）冻结不读。
      test(
        'glass tier defaults to minimal and ignores the frozen legacy key',
        () async {
          await db.setPref('glass_material', PrefCodec.encode('liquid'));
          await notifier.refreshFromDb();
          await notifier.designSystemPreference.setDesignSystem('glass');
          expect(
            notifier.designSystemPreference.glassMaterialTier,
            FushiGlassMaterial.minimal,
          );
          expect(
            notifier.designSystemPreference.glassMaterial,
            FushiGlassMaterial.minimal,
          );

          for (final FushiGlassMaterial tier in FushiGlassMaterial.values) {
            await notifier.designSystemPreference.setGlassMaterial(tier);
            expect(notifier.designSystemPreference.glassMaterialTier, tier);
            expect(notifier.designSystemPreference.glassMaterial, tier);
            expect(notifier.theme.extension<FushiGlassTheme>()?.material, tier);
          }
          expect(notifier.designSystemPreference.designSystem, 'glass');
        },
      );

      test('system reduce-transparency turns glass off and rebuilds', () async {
        await notifier.designSystemPreference.setDesignSystem('glass');
        await notifier.designSystemPreference.setGlassMaterial(
          FushiGlassMaterial.standard,
        );
        int notified = 0;
        notifier.addListener(() => notified++);

        SystemTransparency.reduceTransparency.value = true;
        expect(notified, 1);
        expect(
          notifier.designSystemPreference.glassMaterial,
          FushiGlassMaterial.off,
        );

        SystemTransparency.reduceTransparency.value = false;
        expect(notified, 2);
        expect(
          notifier.designSystemPreference.glassMaterial,
          FushiGlassMaterial.standard,
        );
      });
    });
  });

  group('ThemeNotifier.buildColorScheme', () {
    test('builds light scheme', () {
      final cs = notifier.buildColorScheme(Brightness.light);
      expect(cs.brightness, Brightness.light);
    });

    test('builds dark scheme', () {
      final cs = notifier.buildColorScheme(Brightness.dark);
      expect(cs.brightness, Brightness.dark);
    });

    test('custom theme uses custom primary color', () async {
      await notifier.applyCustomTheme(
        seed: const Color(0xFFFF0000),
        primaryColor: const Color(0xFF00FF00),
      );
      final cs = notifier.buildColorScheme(Brightness.light);
      expect(cs.primary, const Color(0xFF00FF00));
    });
  });

  group('ThemeNotifier.refreshFromDb', () {
    test('picks up externally written prefs', () async {
      await db.setPref('brightness_mode', PrefCodec.encode('dark'));
      await notifier.refreshFromDb();
      expect(notifier.brightnessMode, 'dark');
    });
  });

  group('buildFushiColorScheme', () {
    test('returns base scheme when no overrides', () {
      final cs = buildFushiColorScheme(
        seedColor: const Color(0xFF1F4959),
        brightness: Brightness.light,
      );
      expect(cs.brightness, Brightness.light);
    });

    test('applies primary override', () {
      final cs = buildFushiColorScheme(
        seedColor: const Color(0xFF1F4959),
        brightness: Brightness.light,
        primary: const Color(0xFF00FF00),
      );
      expect(cs.primary, const Color(0xFF00FF00));
    });

    test('applies secondary with derived container', () {
      final cs = buildFushiColorScheme(
        seedColor: const Color(0xFF1F4959),
        brightness: Brightness.light,
        secondary: const Color(0xFFFF0000),
      );
      expect(cs.secondary, const Color(0xFFFF0000));
      expect(cs.secondaryContainer, isNot(equals(cs.secondary)));
    });
  });

  group(
    'DesignSystemPreference.designSystem normalizes the design_system pref',
    () {
      for (final String value in <String>['cupertino', 'macos', 'fluent']) {
        test(
          'hidden design_system=$value snapshot is immediately auto',
          () async {
            await db.setPref('design_system', PrefCodec.encode(value));
            notifier.loadFromPrefsSnapshot(<String, String>{
              'design_system': PrefCodec.encode(value),
            });

            expect(notifier.designSystemPreference.designSystem, 'auto');
            expect(isGlassDesignTheme(notifier.theme), isFalse);
            final Map<String, String> prefs = await db.getAllPrefs();
            expect(PrefCodec.decode(prefs['design_system']!, ''), 'auto');
          },
        );

        test('hidden design_system=$value refresh persists auto', () async {
          await db.setPref('design_system', PrefCodec.encode(value));
          int notifyCount = 0;
          notifier.addListener(() => notifyCount++);
          await notifier.refreshFromDb();

          expect(notifier.designSystemPreference.designSystem, 'auto');
          final Map<String, String> prefs = await db.getAllPrefs();
          expect(PrefCodec.decode(prefs['design_system']!, ''), 'auto');
          expect(notifyCount, 1, reason: 'refreshFromDb 只在尾部统一通知一次');
        });
      }

      test('design_system=material → MD3 theme', () {
        notifier.loadFromPrefsSnapshot(<String, String>{
          'design_system': PrefCodec.encode('material'),
        });

        expect(notifier.designSystemPreference.designSystem, 'material');
        expect(isGlassDesignTheme(notifier.theme), isFalse);
      });

      test('absent design_system → defaults to auto', () {
        notifier.loadFromPrefsSnapshot(<String, String>{});

        expect(notifier.designSystemPreference.designSystem, 'auto');
        expect(isGlassDesignTheme(notifier.theme), isFalse);
      });

      test('explicit design_system=auto → MD3 theme', () {
        notifier.loadFromPrefsSnapshot(<String, String>{
          'design_system': PrefCodec.encode('auto'),
        });

        expect(notifier.designSystemPreference.designSystem, 'auto');
        expect(isGlassDesignTheme(notifier.theme), isFalse);
      });

      test(
        'setDesignSystem rejects hidden values by normalizing to auto',
        () async {
          await notifier.designSystemPreference.setDesignSystem('macos');

          expect(notifier.designSystemPreference.designSystem, 'auto');
          final Map<String, String> prefs = await db.getAllPrefs();
          expect(PrefCodec.decode(prefs['design_system']!, ''), 'auto');
        },
      );

      test(
        'stale hidden snapshot does not overwrite a newer material write and '
        'reloads notifier memory',
        () async {
          final String hiddenRaw = PrefCodec.encode('macos');
          final String materialRaw = PrefCodec.encode('material');
          await db.setPref('design_system', hiddenRaw);
          final Map<String, String> staleSnapshot = _withSettledLayoutInstall(
            await db.getAllPrefs(),
          );

          // 模拟另一进程在本进程拿到旧 snapshot 后已选择 material。
          await db.setPref('design_system', materialRaw);
          final String versionBeforeMigration = (await db.getPref(
            FushiDatabase.prefsVersionKey,
          ))!;
          int notifyCount = 0;
          notifier.addListener(() => notifyCount++);

          notifier.loadFromPrefsSnapshot(staleSnapshot);
          await pumpEventQueue(times: 10);

          expect(await db.getPref('design_system'), materialRaw);
          expect(notifier.designSystemPreference.designSystem, 'material');
          expect(
            await db.getPref(FushiDatabase.prefsVersionKey),
            versionBeforeMigration,
            reason: 'CAS 失败不能 bump prefs_version',
          );
          expect(notifyCount, 1, reason: '异步重读 material 后必须驱动已挂载界面重建');
        },
      );

      test(
        'migration reload cannot overwrite a design system setter that commits '
        'while its database read is suspended',
        () async {
          final _DesignSystemMigrationRaceDatabase raceDb =
              _DesignSystemMigrationRaceDatabase();
          final ThemeNotifier raceNotifier = ThemeNotifier(
            raceDb,
            textThemeBuilder,
          );

          try {
            // 缓存里是隐藏值、库里已经被别人改成 auto：迁移的比较后写落空，转去按行重读。
            // 那次重读读到 auto 之后停住（结果晚到）。
            await raceDb.setPref('design_system', PrefCodec.encode('auto'));
            raceDb.holdNextDesignSystemRead = true;
            raceNotifier.loadFromPrefsSnapshot(<String, String>{
              'design_system': PrefCodec.encode('macos'),
            });
            await raceDb.migrationReloadReadCaptured.future;

            // 读在路上时用户改了设计系统，并且已经提交。
            await raceNotifier.designSystemPreference.setDesignSystem(
              'material',
            );
            expect(
              raceNotifier.designSystemPreference.designSystem,
              'material',
            );

            raceDb.releaseMigrationReloadRead.complete();
            await pumpEventQueue(times: 10);

            expect(
              await raceDb.getPref('design_system'),
              PrefCodec.encode('material'),
            );
            expect(
              raceNotifier.designSystemPreference.designSystem,
              'material',
              reason: '旧 migration reload 不能覆盖已开始的用户设置',
            );
          } finally {
            if (!raceDb.releaseMigrationReloadRead.isCompleted) {
              raceDb.releaseMigrationReloadRead.complete();
            }
            await pumpEventQueue(times: 10);
            raceNotifier.dispose();
            await raceDb.close();
          }
        },
      );

      test(
        'two database connections keep a newer material write after the stale '
        'snapshot barrier is released',
        () async {
          final bool previousWarningSetting =
              driftRuntimeOptions.dontWarnAboutMultipleDatabases;
          driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
          final Directory tempDirectory = await Directory.systemTemp.createTemp(
            'fushi-design-cas-',
          );
          final File databaseFile = File(
            '${tempDirectory.path}${Platform.pathSeparator}preferences.sqlite',
          );
          final FushiDatabase processADb = FushiDatabase.forTesting(
            DatabaseConnection(NativeDatabase(databaseFile)),
          );
          await processADb.prefsCore.load();
          final FushiDatabase processBDb = FushiDatabase.forTesting(
            DatabaseConnection(NativeDatabase(databaseFile)),
          );
          await processBDb.prefsCore.load();
          final ThemeNotifier processANotifier = ThemeNotifier(
            processADb,
            textThemeBuilder,
          );
          final Completer<void> releaseStaleSnapshot = Completer<void>();

          try {
            await processADb.setPref(
              'design_system',
              PrefCodec.encode('cupertino'),
            );
            final Map<String, String> staleSnapshot = _withSettledLayoutInstall(
              await processADb.getAllPrefs(),
            );
            final Future<void> delayedMigration = () async {
              await releaseStaleSnapshot.future;
              processANotifier.loadFromPrefsSnapshot(staleSnapshot);
              await pumpEventQueue(times: 10);
            }();

            await processBDb.setPref(
              'design_system',
              PrefCodec.encode('material'),
            );
            final String versionBeforeMigration = (await processBDb.getPref(
              FushiDatabase.prefsVersionKey,
            ))!;
            releaseStaleSnapshot.complete();
            await delayedMigration;

            expect(
              await processBDb.getPref('design_system'),
              PrefCodec.encode('material'),
            );
            expect(
              processANotifier.designSystemPreference.designSystem,
              'material',
            );
            expect(
              await processBDb.getPref(FushiDatabase.prefsVersionKey),
              versionBeforeMigration,
            );
          } finally {
            if (!releaseStaleSnapshot.isCompleted) {
              releaseStaleSnapshot.complete();
            }
            processANotifier.dispose();
            await processBDb.close();
            await processADb.close();
            await tempDirectory.delete(recursive: true);
            driftRuntimeOptions.dontWarnAboutMultipleDatabases =
                previousWarningSetting;
          }
        },
      );

      test(
        'replaying the same stale hidden snapshot migrates and bumps once',
        () async {
          final String hiddenRaw = PrefCodec.encode('cupertino');
          await db.setPref('design_system', hiddenRaw);
          final Map<String, String> staleSnapshot = _withSettledLayoutInstall(
            await db.getAllPrefs(),
          );

          notifier.loadFromPrefsSnapshot(staleSnapshot);
          await pumpEventQueue(times: 10);
          final String versionAfterFirstMigration = (await db.getPref(
            FushiDatabase.prefsVersionKey,
          ))!;
          expect(
            PrefCodec.decode<int>(versionAfterFirstMigration, 0),
            2,
            reason: '旧值写入一次、CAS 迁移一次',
          );

          notifier.loadFromPrefsSnapshot(staleSnapshot);
          await pumpEventQueue(times: 10);

          expect(
            PrefCodec.decode((await db.getPref('design_system'))!, ''),
            'auto',
          );
          expect(
            await db.getPref(FushiDatabase.prefsVersionKey),
            versionAfterFirstMigration,
            reason: '重复旧 snapshot 的 CAS 失败不能再次 bump',
          );
        },
      );

      test(
        'snapshot migration write failure never escapes as an uncaught Future',
        () async {
          await db.getAllPrefs();
          await db.close();
          final List<Object> uncaughtErrors = <Object>[];
          final List<String?> migrationLogs = <String?>[];
          final DebugPrintCallback previousDebugPrint = debugPrint;
          debugPrint = (String? message, {int? wrapWidth}) {
            migrationLogs.add(message);
          };

          try {
            await runZonedGuarded<Future<void>>(
              () async {
                notifier.loadFromPrefsSnapshot(<String, String>{
                  'design_system': PrefCodec.encode('macos'),
                });
                await pumpEventQueue(times: 10);
              },
              (Object error, StackTrace stackTrace) {
                uncaughtErrors.add(error);
              },
            );
          } finally {
            debugPrint = previousDebugPrint;
          }

          expect(notifier.designSystemPreference.designSystem, 'auto');
          expect(uncaughtErrors, isEmpty);
          // 写没成：乐观值随写入失败自己退掉，没有「失败后再重读一遍」这一步，日志只有一条。
          expect(
            migrationLogs.join('\n'),
            contains('design_system migration write failed'),
          );
        },
      );
    },
  );

  group('ThemeNotifier.appUiScale reflects app_ui_scale pref', () {
    test('app_ui_scale=1.5 → appUiScale is the in-range normalized value', () {
      notifier.loadFromPrefsSnapshot(<String, String>{
        'app_ui_scale': PrefCodec.encode(1.5),
      });

      expect(notifier.appUiScale, 1.5);
      expect(notifier.appUiScale, FushiAppUiScale.normalize(1.5));
    });

    test('out-of-range app_ui_scale=5.0 → clamped to maxScale (3.0)', () {
      notifier.loadFromPrefsSnapshot(<String, String>{
        'app_ui_scale': PrefCodec.encode(5.0),
      });

      expect(FushiAppUiScale.maxScale, 3.0);
      expect(notifier.appUiScale, FushiAppUiScale.maxScale);
      expect(notifier.appUiScale, 3.0);
    });

    test('below-range app_ui_scale=0.1 → clamped to minScale (0.3)', () {
      notifier.loadFromPrefsSnapshot(<String, String>{
        'app_ui_scale': PrefCodec.encode(0.1),
      });

      expect(FushiAppUiScale.minScale, 0.3);
      expect(notifier.appUiScale, FushiAppUiScale.minScale);
      expect(notifier.appUiScale, 0.3);
    });

    test(
      'absent app_ui_scale → defaults to defaultScale (1.0) before seeding',
      () {
        notifier.loadFromPrefsSnapshot(<String, String>{});

        expect(FushiAppUiScale.defaultScale, 1.0);
        // 种子前（无视口解析）退回当前自动值，默认 1.0。
        expect(notifier.appUiScale, FushiAppUiScale.defaultScale);
        expect(notifier.appUiScale, 1.0);
      },
    );

    test(
      'legacy app_ui_scale without mode is a concrete value (no reseed)',
      () {
        // 旧 custom 用户（只存过 app_ui_scale，无模式键）：视为已种子，值保留不变。
        notifier.loadFromPrefsSnapshot(<String, String>{
          'app_ui_scale': PrefCodec.encode(1.5),
        });

        expect(notifier.customAppUiScale, 1.5);
        expect(notifier.appUiScale, 1.5);

        final double resolved = notifier.resolveAppUiScaleForViewport(
          viewport: const Size(800, 600),
          platform: TargetPlatform.windows,
        );
        expect(
          resolved,
          1.5,
          reason: 'legacy custom scale must stay effective',
        );
        expect(notifier.autoAppUiScale, lessThan(1.0));
      },
    );

    test('app_ui_scale stored as int → still normalized as double', () {
      notifier.loadFromPrefsSnapshot(<String, String>{
        'app_ui_scale': PrefCodec.encode(2),
      });

      expect(notifier.appUiScale, 2.0);
    });

    test(
      'TODO-374: legacy auto mode is reseeded from viewport on first resolve',
      () async {
        // 旧 auto 用户：模式键为 auto，存的 app_ui_scale 是被忽略的陈旧值。
        // 种子前视为未种子，appUiScale 退回自动值，不用那个陈旧值。
        notifier.loadFromPrefsSnapshot(<String, String>{
          'app_ui_scale_mode': PrefCodec.encode(
            ThemeNotifier.appUiScaleModeAuto,
          ),
          'app_ui_scale': PrefCodec.encode(2),
        });
        expect(
          notifier.appUiScale,
          FushiAppUiScale.defaultScale,
          reason: '种子前旧 auto 用户不使用陈旧的 app_ui_scale 值',
        );

        // 首次按真实视口解析：算出合适值并落盘成具体数值，覆盖陈旧值。
        final double seeded = notifier.resolveAppUiScaleForViewport(
          viewport: const Size(1920, 1080),
          platform: TargetPlatform.windows,
        );
        expect(seeded, greaterThan(1.0));
        expect(notifier.appUiScale, seeded);
        expect(
          notifier.appUiScale,
          isNot(2.0),
          reason: '旧 auto 用户被重新种子成当时屏幕的合适值，等价其原本看到的 auto 效果',
        );

        // 让 fire-and-forget 的种子落盘完成，避免其在 tearDown 关库后才命中（测试侧时序）。
        await Future<void>.delayed(Duration.zero);
      },
    );
  });

  group('TODO-930 multi custom theme model + idempotent migration', () {
    Future<void> seedLegacyFlat({
      int seed = 0xFFFF5500,
      int? primary,
      int? font,
    }) async {
      await db.setPref('custom_theme_seed', PrefCodec.encode(seed));
      if (primary != null) {
        await db.setPref(
          'custom_theme_primary_color',
          PrefCodec.encode(primary),
        );
      }
      if (font != null) {
        await db.setPref('custom_theme_font_color', PrefCodec.encode(font));
      }
      await db.setPref('app_theme_key', PrefCodec.encode('custom-theme'));
      await notifier.refreshFromDb();
    }

    ThemeNotifier freshNotifier({String Function()? idGen}) {
      final ThemeNotifier n = ThemeNotifier(
        db,
        textThemeBuilder,
        customThemeIdGenerator: idGen,
      );
      addTearDown(n.dispose);
      return n;
    }

    test('CustomThemeEntry JSON round-trips with null-color omission', () {
      const CustomThemeEntry e = CustomThemeEntry(
        id: 'ct-1',
        name: 'My theme',
        seed: 0xFFFF0000,
        primaryColor: 0xFF00FF00,
      );
      final Map<String, dynamic> j = e.toJson();
      expect(j.containsKey('fontColor'), isFalse);
      final CustomThemeEntry back = CustomThemeEntry.fromJson(j);
      expect(back.id, 'ct-1');
      expect(back.name, 'My theme');
      expect(back.seed, 0xFFFF0000);
      expect(back.primaryColor, 0xFF00FF00);
      expect(back.fontColor, isNull);
    });

    test('new user has empty custom theme list and no selection', () async {
      final ThemeNotifier n = freshNotifier();
      await n.refreshFromDb();
      expect(n.customThemes, isEmpty);
      expect(n.selectedCustomThemeId, isNull);
    });

    test('legacy flat migrates to a single selected list entry', () async {
      await seedLegacyFlat(seed: 0xFFFF5500, primary: 0xFF0000FF);
      final ThemeNotifier n = freshNotifier(idGen: () => 'ct-fixed');
      await n.refreshFromDb();

      final List<CustomThemeEntry> list = n.customThemes;
      expect(list, hasLength(1));
      expect(list.first.id, 'ct-fixed');
      expect(list.first.seed, 0xFFFF5500);
      expect(list.first.primaryColor, 0xFF0000FF);
      expect(list.first.fontColor, isNull);
      expect(list.first.name, isEmpty);
      expect(n.selectedCustomThemeId, 'ct-fixed');

      expect(n.appThemeKey, 'custom-theme');
      expect(n.activeCustomThemeEntry, isNotNull);
      expect(n.activeCustomThemeEntry!.id, 'ct-fixed');
      // 让迁移的 fire-and-forget 落盘完成，避免其在 tearDown 关库后命中。
      await Future<void>.delayed(Duration.zero);
    });

    test('migration is idempotent', () async {
      await seedLegacyFlat(seed: 0xFFFF5500);
      int idCalls = 0;
      final ThemeNotifier n = freshNotifier(
        idGen: () {
          idCalls++;
          return 'ct-$idCalls';
        },
      );
      await n.refreshFromDb();
      final List<CustomThemeEntry> first = n.customThemes;
      final List<CustomThemeEntry> second = n.customThemes;
      expect(first, hasLength(1));
      expect(second, hasLength(1));
      expect(first.first.id, second.first.id);

      final ThemeNotifier reloaded = freshNotifier(
        idGen: () => 'ct-should-not-be-used',
      );
      await reloaded.refreshFromDb();
      expect(reloaded.customThemes, hasLength(1));
      expect(reloaded.customThemes.first.id, first.first.id);
      // 让迁移的 fire-and-forget 落盘完成，避免其在 tearDown 关库后命中。
      await Future<void>.delayed(Duration.zero);
    });

    test(
      'upsert adds + selects new, replaces by id keeping selection',
      () async {
        final ThemeNotifier n = freshNotifier();
        await n.refreshFromDb();
        const CustomThemeEntry a = CustomThemeEntry(
          id: 'a',
          name: 'A',
          seed: 0xFF111111,
        );
        const CustomThemeEntry b = CustomThemeEntry(
          id: 'b',
          name: 'B',
          seed: 0xFF222222,
        );
        await n.upsertCustomTheme(a);
        await n.upsertCustomTheme(b);
        expect(n.customThemes.map((e) => e.id), <String>['a', 'b']);
        expect(n.selectedCustomThemeId, 'b');

        const CustomThemeEntry b2 = CustomThemeEntry(
          id: 'b',
          name: 'B2',
          seed: 0xFF333333,
        );
        await n.upsertCustomTheme(b2);
        expect(n.customThemes, hasLength(2));
        expect(n.customThemeById('b')!.name, 'B2');
        expect(n.customThemeById('b')!.seed, 0xFF333333);
        expect(n.selectedCustomThemeId, 'b');
      },
    );

    test('select + delete round-trip with selection fallback', () async {
      final ThemeNotifier n = freshNotifier();
      await n.refreshFromDb();
      await n.upsertCustomTheme(
        const CustomThemeEntry(id: 'a', name: 'A', seed: 0xFF111111),
      );
      await n.upsertCustomTheme(
        const CustomThemeEntry(id: 'b', name: 'B', seed: 0xFF222222),
      );
      await n.selectCustomTheme('a');
      expect(n.selectedCustomThemeId, 'a');

      await n.deleteCustomTheme('a');
      expect(n.customThemes.map((e) => e.id), <String>['b']);
      expect(n.selectedCustomThemeId, 'b');

      await n.deleteCustomTheme('b');
      expect(n.customThemes, isEmpty);
      expect(n.selectedCustomThemeId, isNull);
    });

    test(
      'app_theme_key custom-theme colon id resolves to that entry',
      () async {
        final ThemeNotifier n = freshNotifier();
        await n.refreshFromDb();
        await n.upsertCustomTheme(
          const CustomThemeEntry(id: 'a', name: 'A', seed: 0xFF111111),
        );
        await n.upsertCustomTheme(
          const CustomThemeEntry(id: 'b', name: 'B', seed: 0xFF222222),
        );
        await db.setPref('app_theme_key', PrefCodec.encode('custom-theme:a'));
        await n.refreshFromDb();
        expect(n.appThemeKey, 'custom-theme:a');
        expect(n.activeCustomThemeEntry!.id, 'a');
      },
    );

    test(
      'app_theme_key custom-theme colon missing falls back to selected',
      () async {
        final ThemeNotifier n = freshNotifier();
        await n.refreshFromDb();
        await n.upsertCustomTheme(
          const CustomThemeEntry(id: 'a', name: 'A', seed: 0xFF111111),
        );
        await n.upsertCustomTheme(
          const CustomThemeEntry(id: 'b', name: 'B', seed: 0xFF222222),
        );
        await n.selectCustomTheme('a');
        await db.setPref('app_theme_key', PrefCodec.encode('custom-theme:zzz'));
        await n.refreshFromDb();
        expect(n.appThemeKey, 'custom-theme:zzz');
        expect(n.activeCustomThemeEntry!.id, 'a');
      },
    );

    test(
      'backward-compat: legacy custom user keeps identical colors',
      () async {
        await seedLegacyFlat(seed: 0xFFFF0000, primary: 0xFF00FF00);

        final ColorScheme legacyScheme = notifier.buildColorScheme(
          Brightness.light,
        );
        expect(legacyScheme.primary, const Color(0xFF00FF00));

        final ThemeNotifier n = freshNotifier(idGen: () => 'ct-fixed');
        await n.refreshFromDb();
        final ColorScheme migratedScheme = n.buildColorScheme(Brightness.light);
        expect(migratedScheme.primary, const Color(0xFF00FF00));
        expect(migratedScheme.primary, legacyScheme.primary);
        // 让迁移的 fire-and-forget 落盘完成，避免其在 tearDown 关库后命中。
        await Future<void>.delayed(Duration.zero);
      },
    );

    test(
      'migrateLegacyCustomTheme pure: configured legacy gives one entry',
      () {
        final LegacyCustomThemeMigration r = migrateLegacyCustomTheme(
          existing: const <String>[],
          legacySeed: 0xFFABCDEF,
          legacyFontColor: 0,
          legacyBgColor: 0,
          legacySelectionColor: 0,
          legacyPrimaryColor: 0xFF112233,
          legacySecondaryColor: 0,
          legacyTertiaryColor: 0,
          legacyContainerColor: 0,
          legacySentenceAudioHighlightColor: 0,
          legacyLinkColor: 0,
          idGenerator: () => 'ct-x',
        );
        expect(r.shouldWrite, isTrue);
        expect(r.entries, hasLength(1));
        expect(r.entries.first.id, 'ct-x');
        expect(r.entries.first.seed, 0xFFABCDEF);
        expect(r.entries.first.primaryColor, 0xFF112233);
        expect(r.entries.first.fontColor, isNull);
        expect(r.selectedId, 'ct-x');
      },
    );

    test('migrateLegacyCustomTheme pure: default-only legacy is no-write', () {
      final LegacyCustomThemeMigration r = migrateLegacyCustomTheme(
        existing: const <String>[],
        legacySeed: 0xFF1F4959,
        legacyFontColor: 0,
        legacyBgColor: 0,
        legacySelectionColor: 0,
        legacyPrimaryColor: 0,
        legacySecondaryColor: 0,
        legacyTertiaryColor: 0,
        legacyContainerColor: 0,
        legacySentenceAudioHighlightColor: 0,
        legacyLinkColor: 0,
        idGenerator: () => 'ct-x',
      );
      expect(r.shouldWrite, isFalse);
      expect(r.entries, isEmpty);
      expect(r.selectedId, isNull);
    });

    test(
      'migrateLegacyCustomTheme pure: existing list is idempotent no-write',
      () {
        const CustomThemeEntry e = CustomThemeEntry(
          id: 'keep',
          name: 'Keep',
          seed: 0xFF010203,
        );
        final LegacyCustomThemeMigration r = migrateLegacyCustomTheme(
          existing: <String>[jsonEncode(e.toJson())],
          legacySeed: 0xFFFF0000,
          legacyFontColor: 0,
          legacyBgColor: 0,
          legacySelectionColor: 0,
          legacyPrimaryColor: 0,
          legacySecondaryColor: 0,
          legacyTertiaryColor: 0,
          legacyContainerColor: 0,
          legacySentenceAudioHighlightColor: 0,
          legacyLinkColor: 0,
          idGenerator: () => 'ct-should-not-be-used',
        );
        expect(r.shouldWrite, isFalse);
        expect(r.entries, hasLength(1));
        expect(r.entries.first.id, 'keep');
        expect(r.selectedId, 'keep');
      },
    );
  });
}

/// 快照里带上已判定的库页布局出厂值（#3515）：否则载入时那次一次性判定落盘也会
/// bump `prefs_version`，与本组要钉的 design_system CAS 计数混在一起。
Map<String, String> _withSettledLayoutInstall(Map<String, String> prefs) =>
    <String, String>{
      ...prefs,
      ShellLayoutInstallDefault.prefKey: PrefCodec.encode(
        ShellLayoutInstallDefault.fresh.prefValue,
      ),
    };
