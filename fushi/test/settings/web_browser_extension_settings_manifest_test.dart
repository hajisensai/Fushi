import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/settings/settings_schema_web_browser_extension.dart';

import '../../tool/gen_browser_extension_settings.dart';

/// 架构重构 M3（审计 browser-ext-settings-handcopied）：浏览器扩展设置项的键名 / 缺省 / 取值表
/// 只在 `tools/browser-extension/settings-manifest.js` 写一次，app 侧 const 表由
/// `tool/gen_browser_extension_settings.dart` 生成。这里逐项比对生成表与描述表，
/// 改了描述表没重新生成就红。
void main() {
  final Map<String, Object?> manifest = parseBrowserExtensionSettingsManifest(
    File(kBrowserExtensionSettingsManifestJs).readAsStringSync(),
  );
  Map<String, Object?> m(Object? v) => v! as Map<String, Object?>;
  List<String> strings(Object? v) =>
      (v! as List<Object?>).cast<String>().toList();
  int argb(Object? v) =>
      int.parse('FF${(v! as String).substring(1)}', radix: 16);

  test('生成表与 settings-manifest.js 一致（不一致就重跑生成器）', () {
    expect(kWebBrowserExtensionToggleDefaults, <String, bool>{
      for (final MapEntry<String, Object?> e in m(manifest['toggles']).entries)
        e.key: m(e.value)['default']! as bool,
    });
    expect(kWebBrowserExtensionSelectDefaults, <String, String>{
      for (final MapEntry<String, Object?> e in m(manifest['selects']).entries)
        e.key: m(e.value)['default']! as String,
    });
    expect(kWebBrowserExtensionSelectOptions, <String, List<String>>{
      for (final MapEntry<String, Object?> e in m(manifest['selects']).entries)
        if (m(e.value)['options'] != null)
          e.key: strings(m(e.value)['options']),
    });
    expect(kWebBrowserExtensionSelectLegacyTrue, <String, String>{
      for (final MapEntry<String, Object?> e in m(manifest['selects']).entries)
        if (m(e.value)['legacyTrue'] != null)
          e.key: m(e.value)['legacyTrue']! as String,
    });
    final Map<String, Object?> style = m(manifest['subtitleStyle']);
    expect(kWebBrowserSubtitleStyleKey, style['key']);
    expect(kWebBrowserSubtitleStyleDefaults, style['defaults']);
    expect(kWebBrowserSubtitleStyleLimits, <String, (int, int)>{
      for (final MapEntry<String, Object?> e in m(style['limits']).entries)
        e.key: (
          (e.value! as List<Object?>)[0]! as int,
          (e.value! as List<Object?>)[1]! as int,
        ),
    });
    expect(kWebBrowserSubtitleBoxFloor, style['boxFloor']);
    expect(
      kWebBrowserSubtitleFontSuggestions,
      strings(style['fontSuggestions']),
    );
    expect(kWebBrowserSubtitleDefaultFontFamily, style['defaultFontFamily']);
    expect(
      kWebBrowserSubtitleDefaultTextColor,
      argb(style['defaultTextColor']),
    );
    expect(
      kWebBrowserSubtitleDefaultBackgroundColor,
      argb(style['defaultBackgroundColor']),
    );
    expect(
      kWebBrowserSubtitleDefaultOutlineColor,
      argb(style['defaultOutlineColor']),
    );
    final Map<String, Object?> shortcuts = m(manifest['videoShortcuts']);
    expect(kWebBrowserVideoShortcutKeysSetting, shortcuts['keysSetting']);
    expect(kWebBrowserVideoShortcutDefaultCombos, shortcuts['defaultCombos']);
    expect(
      kWebBrowserVideoShortcutsDefaultOff,
      strings(shortcuts['defaultOff']).toSet(),
    );
    final Map<String, Object?> seek = m(shortcuts['seekSeconds']);
    expect(kWebBrowserSeekSecondsSetting, seek['setting']);
    expect(kWebBrowserSeekSecondsOptions, strings(seek['options']));
    expect(kWebBrowserSeekSecondsDefault, seek['default']);
    final Map<String, Object?> hold = m(shortcuts['holdRate']);
    expect(kWebBrowserHoldSpeedRateSetting, hold['setting']);
    expect(kWebBrowserHoldSpeedRateOptions, strings(hold['options']));
    expect(kWebBrowserHoldSpeedRateDefault, hold['default']);
  });

  test('描述表自洽：下拉缺省在取值表内，快捷键开关缺省 = 非 defaultOff', () {
    for (final MapEntry<String, List<String>> e
        in kWebBrowserExtensionSelectOptions.entries) {
      expect(e.value, contains(kWebBrowserExtensionSelectDefaults[e.key]));
    }
    for (final MapEntry<String, String> e
        in kWebBrowserExtensionSelectLegacyTrue.entries) {
      expect(kWebBrowserExtensionSelectOptions[e.key], contains(e.value));
    }
    expect(
      kWebBrowserSeekSecondsOptions,
      contains(kWebBrowserSeekSecondsDefault),
    );
    expect(
      kWebBrowserHoldSpeedRateOptions,
      contains(kWebBrowserHoldSpeedRateDefault),
    );
    expect(
      kWebBrowserExtensionSelectDefaults[kWebBrowserSeekSecondsSetting],
      kWebBrowserSeekSecondsDefault,
    );
    expect(
      kWebBrowserExtensionSelectDefaults[kWebBrowserHoldSpeedRateSetting],
      kWebBrowserHoldSpeedRateDefault,
    );
    // 设置页排列表与默认组合表同一组动作；每个动作的开关缺省 = 不在 defaultOff 里。
    expect(<String>{
      for (final (String action, String _, String _)
          in kWebBrowserVideoShortcuts)
        action,
    }, kWebBrowserVideoShortcutDefaultCombos.keys.toSet());
    for (final (String action, String key, String _)
        in kWebBrowserVideoShortcuts) {
      expect(
        kWebBrowserExtensionToggleDefaults[key],
        !kWebBrowserVideoShortcutsDefaultOff.contains(action),
        reason: key,
      );
    }
  });

  test('扩展源码不再手抄描述表里的常量', () {
    const String root = '../tools/browser-extension';
    final Map<String, RegExp> forbidden = <String, RegExp>{
      'options.js': RegExp(
        r'const settingDefaults = Object\.freeze\(\{\s*\w+:',
      ),
      'subtitle-style.js': RegExp(r"var KEY = 'subtitleStyle'|fontScale: 100,"),
      'video-shortcuts.js': RegExp(
        r"'prev-cue': 'ArrowLeft'|SEEK_SECONDS_OPTIONS = \[",
      ),
    };
    for (final MapEntry<String, RegExp> e in forbidden.entries) {
      final String src = File('$root/${e.key}').readAsStringSync();
      expect(e.value.hasMatch(src), isFalse, reason: e.key);
      expect(src, contains('FUSHI_SETTINGS_MANIFEST'), reason: e.key);
    }
  });
}
