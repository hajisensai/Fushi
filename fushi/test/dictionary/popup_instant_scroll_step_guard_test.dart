// 查词弹窗「瞬时滚动」步长可调（lookup.popup_instant_scroll_{wheel,touch}_step）。
//
// BUG-2284 / BUG-2415 把滚轮 / 触摸的瞬跳步长写死成视口 × 0.5 / × 0.25。墨水屏尺寸与
// 刷新特性差异大，本轮改成两个用户旋钮（滚轮一格跳多少 / 手指滑满多少跳一步），并让
// 开关与旋钮一起经 ReaderPlacement 出现在阅读器快捷设置的查词段。
//
// 两层：
//   ① 行为级——Node 真执行 popup.js 的 wheel 监听器与 popupEinkTouchStep（见同名 .js），
//      断言 scrollBy 实际距离随步长变化、非法值回退、越界夹紧、冷却不变。无 node 时 skip。
//   ② 源码级——「偏好 → 注入 / theme 下发 → 三份 popup.js 读取」每一环的接线，以及设置
//      项的 ReaderPlacement / visible 门（单测层没有真 WebView，接线只能钉存在性）。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show Expression;
import 'package:test/test.dart';

import '../helpers/source_guard.dart';
import '../helpers/dart_decl_ast.dart';

void main() {
  const List<String> popupCopies = <String>[
    'assets/popup/popup.js', // in-app 渲染器（真源）
    'assets/browser_extension/vendor/popup.js', // 扩展 bundle 镜像
    '../tools/browser-extension/vendor/popup.js', // 扩展 tools 镜像
  ];

  test('popup instant-scroll step (executes popup.js via node)', () async {
    final String? nodeExe = _resolveNode();
    if (nodeExe == null) {
      markTestSkipped('node not found on PATH; skipping JS behavior execution');
      return;
    }
    final File jsTest = File(
      'test/dictionary/popup_instant_scroll_step_test.js',
    );
    expect(
      jsTest.existsSync(),
      isTrue,
      reason: 'behavior harness ${jsTest.path} must exist',
    );
    final ProcessResult result = await Process.run(nodeExe, <String>[
      jsTest.path,
    ], workingDirectory: Directory.current.path);
    expect(
      result.exitCode,
      0,
      reason:
          'popup instant-scroll step JS behavior test failed.\n'
          'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
    );
    expect(result.stdout.toString(), contains('all assertions passed'));
  });

  group('popup instant-scroll step wiring guard', () {
    for (final String path in popupCopies) {
      test('[$path] 滚轮 / 触摸两条瞬时分支都读用户步长并回退常量', () {
        final String src = File(path).readAsStringSync();
        expect(src, contains('function popupEinkStepFraction('));

        // 滚轮：瞬时分支内用 popupEinkStepFraction 解析步长，常量只作回退。
        final int instantAt = src.indexOf(
          'if (window.__fushiPopupInstantScroll)',
        );
        final int factorAt = src.indexOf('const factor = (coarseMouseNotch');
        expect(instantAt, greaterThanOrEqualTo(0));
        expect(factorAt, greaterThan(instantAt));
        final String wheelBranch = methodBody(
          src,
          'if (window.__fushiPopupInstantScroll)',
          lexicon: SourceLexicon.js,
        );
        expect(instantAt + wheelBranch.length, lessThanOrEqualTo(factorAt));
        expect(
          wheelBranch,
          contains(
            'popupEinkStepFraction(\n'
            '            window.__fushiPopupInstantScrollWheelStep, '
            'POPUP_EINK_WHEEL_VIEWPORT_FRACTION)',
          ),
          reason: '滚轮步长必须来自用户全局、缺省回退原常量',
        );
        expect(
          wheelBranch,
          contains('extent * wheelFraction * wheelSpeed'),
          reason: '用户步长仍乘滚轮速度倍率（同一个「滚轮速度」旋钮缩放两种模式）',
        );
        expect(
          wheelBranch,
          contains('Math.min(extent, extent * wheelFraction * wheelSpeed)'),
          reason: '仍封顶一屏——永不一步跳过整屏内容',
        );

        // 触摸：popupEinkTouchStep 同法。
        final String touchFn = methodBody(
          src,
          'function popupEinkTouchStep(',
          lexicon: SourceLexicon.js,
        );
        expect(
          touchFn,
          contains(
            'popupEinkStepFraction(\n'
            '        window.__fushiPopupInstantScrollTouchStep, '
            'POPUP_EINK_TOUCH_VIEWPORT_FRACTION)',
          ),
        );
        expect(touchFn, contains('Math.min(extent, extent * touchFraction)'));
        expect(
          touchFn.contains('wheelSpeed'),
          isFalse,
          reason: '触摸是量化的 1:1 跟手，不吃滚轮速度',
        );
      });
    }

    test('in-app 注入面下发两个步长并进静态段 memo 命中判据', () {
      final String dart = File(
        'lib/src/pages/implementations/popup_settings_injection.dart',
      ).readAsStringSync();
      expect(
        dart,
        contains(
          r'window.__fushiPopupInstantScrollWheelStep = '
          r'${prefs.popupInstantScrollWheelStep};',
        ),
      );
      expect(
        dart,
        contains(
          r'window.__fushiPopupInstantScrollTouchStep = '
          r'${prefs.popupInstantScrollTouchStep};',
        ),
      );
      // BUG-717 ③：静态段有 memo，改设置必须让缓存失效，否则拖完滑杆弹窗不跟。
      final DartSource injection = DartSource(dart);
      final String key = injection.code(
        variableInitializerIn(
          injection.body('buildPopupStaticSettingsJs'),
          'contentKey',
        ),
      );
      expect(key, contains('prefs.popupInstantScrollWheelStep,'));
      expect(key, contains('prefs.popupInstantScrollTouchStep,'));
      expect(dart, contains('listEquals(cached.contentKey, contentKey)'));
    });

    test('扩展 theme 通道下发滚轮步长，content.js / side-panel.js 设同名全局', () {
      // theme 表本体随 F7 第二轮拆进 BrowserExtensionHost（#4915）；输入两路随 F7 第三轮
      // （#4924）拆进 PopupDictionaryEntry，按语法树取两条方法体。
      final DartSource entry = DartSource.file(
        'lib/src/lookup/popup_dictionary_entry.dart',
      );
      final String active = entry.bodyCode(
        'activePopupAppearance',
        owner: 'PopupDictionaryEntry',
      );
      final String forView = entry.bodyCode(
        'popupAppearanceForView',
        owner: 'PopupDictionaryEntry',
      );
      final String extensionHost = File(
        'lib/src/models/browser_extension_host.dart',
      ).readAsStringSync();
      // 只钉「键 → 值表达式」这对映射，不钉折行位置：#2472 的合并解冲突重排了
      // 源文件，该行被折成 `…WheelStep` / `.toStringAsFixed(3)` 两行，下发
      // 内容未变，原逐字字面量却红了。
      expect(
        extensionHost,
        matches(
          RegExp(
            r"'--fushi-instant-scroll-wheel-step':\s*"
            r'inputs\.instantScrollWheelStep\s*\.toStringAsFixed\(3\),',
          ),
        ),
        reason: '扩展弹窗只有 theme 这一条下发通道（与 --fushi-instant-scroll 同法）',
      );
      // 反馈 biLEesNqWb：theme 表由 App 当前设置与扩展所选配置的只读视图共用，输入
      // 两路都必须接到同一项偏好上。
      expect(
        active,
        contains('instantScrollWheelStep: _prefs.popupInstantScrollWheelStep,'),
      );
      expect(
        forView,
        contains('instantScrollWheelStep: p.popupInstantScrollWheelStep,'),
      );
      for (final String path in <String>[
        '../tools/browser-extension/content.js',
        'assets/browser_extension/content.js',
        '../tools/browser-extension/side-panel.js',
        'assets/browser_extension/side-panel.js',
      ]) {
        final String src = File(path).readAsStringSync();
        expect(
          src,
          contains("theme['--fushi-instant-scroll-wheel-step']"),
          reason: '$path 必须读 theme 下发的滚轮步长',
        );
        expect(
          src,
          contains('window.__fushiPopupInstantScrollWheelStep ='),
          reason: '$path 必须设 popup.js 读的同名全局',
        );
      }
    });

    test('偏好层：两个 key 登记、clamp 到 [0.1, 1]、默认与原常量一致', () {
      final String keys = File(
        'lib/src/models/preference_keys.dart',
      ).readAsStringSync();
      expect(keys, contains("'popup_instant_scroll_wheel_step',"));
      expect(keys, contains("'popup_instant_scroll_touch_step',"));
      final String repo = File(
        'lib/src/models/preferences_repository.dart',
      ).readAsStringSync();
      expect(repo, contains('kPopupInstantScrollWheelStepDefault = 0.5;'));
      expect(repo, contains('kPopupInstantScrollTouchStepDefault = 0.25;'));
      expect(repo, contains('kPopupInstantScrollStepMin = 0.1;'));
      expect(repo, contains('kPopupInstantScrollStepMax = 1.0;'));
    });

    test('设置项：开关 + 两滑杆都进阅读器快捷设置查词段，滑杆仅开关开启时可见', () {
      final String src = File(
        'lib/src/settings/settings_schema_lookup.dart',
      ).readAsStringSync();
      final DartSource schema = DartSource(src);
      Expression setting(String type, String id) =>
          callsNamed(schema.unit, type).singleWhere(
            (Expression call) =>
                namedArgumentOf(call, 'id')?.toSource() == "'lookup.$id'",
          );
      final Expression toggle = setting(
        'SettingsSwitchItem',
        'popup_instant_scroll',
      );
      final Expression wheel = setting(
        'SettingsSliderItem',
        'popup_instant_scroll_wheel_step',
      );
      final Expression touch = setting(
        'SettingsSliderItem',
        'popup_instant_scroll_touch_step',
      );
      final Expression close = setting(
        'SettingsSection',
        'section.popup_close',
      );
      expect(wheel.offset, greaterThan(toggle.offset));
      expect(touch.offset, greaterThan(wheel.offset));
      expect(close.offset, greaterThan(touch.offset));
      final String switchBody = schema.code(toggle);
      final String wheelBody = schema.code(wheel);
      final String touchBody = schema.code(touch);
      for (final String body in <String>[switchBody, wheelBody, touchBody]) {
        expect(
          body,
          contains('reader: const ReaderPlacement(group: ReaderGroup.lookup,'),
          reason: '用户在书里查词时才发现步长不合手，不该退出阅读器去翻全局设置',
        );
      }
      for (final String body in <String>[wheelBody, touchBody]) {
        expect(
          body,
          contains(
            'visible: (SettingsContext settingsContext) =>\n'
            '                settingsContext.appModel.prefsRepo.popupInstantScroll,',
          ),
          reason: '开关关着时步长无意义，不展示',
        );
        expect(
          body,
          contains('min: PreferencesRepository.kPopupInstantScrollStepMin'),
        );
        expect(
          body,
          contains('max: PreferencesRepository.kPopupInstantScrollStepMax'),
        );
      }
      // 容忍 dart format 把实参折到下一行（`(\n  value,\n)`）。
      expect(
        wheelBody,
        matches(RegExp(r'setPopupInstantScrollWheelStep\(\s*value\s*,?\s*\)')),
      );
      expect(
        touchBody,
        matches(RegExp(r'setPopupInstantScrollTouchStep\(\s*value\s*,?\s*\)')),
      );
    });
  });
}

/// Resolve a usable `node` executable, returning null when none is on PATH.
String? _resolveNode() {
  final List<String> candidates = Platform.isWindows
      ? <String>['node.exe', 'node']
      : <String>['node'];
  for (final String name in candidates) {
    try {
      final ProcessResult probe = Process.runSync(name, <String>['--version']);
      if (probe.exitCode == 0) return name;
    } on ProcessException {
      // try next candidate
    }
  }
  return null;
}
