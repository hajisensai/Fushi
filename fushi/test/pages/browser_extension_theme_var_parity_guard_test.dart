import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

bool _isCssVarChar(int u) =>
    (u >= 0x61 && u <= 0x7A) || (u >= 0x30 && u <= 0x39) || u == 0x2D;

bool _isCssVarName(String name) {
  if (name.length <= 2 || !name.startsWith('--')) return false;
  for (int i = 2; i < name.length; i++) {
    if (!_isCssVarChar(name.codeUnitAt(i))) return false;
  }
  return true;
}

void _collectSetPropertyVars(String text, Set<String> out) {
  const String prefix = "setProperty('";
  const String marker = "setProperty('--";
  int from = 0;
  while (true) {
    final int hit = text.indexOf(marker, from);
    if (hit < 0) return;
    final int start = hit + prefix.length;
    int end = start + 2;
    while (end < text.length && _isCssVarChar(text.codeUnitAt(end))) {
      end++;
    }
    if (end > start + 2 && end < text.length && text[end] == "'") {
      out.add(text.substring(start, end));
    }
    from = end;
  }
}

/// BUG-736 防回归守卫：浏览器扩展查词弹窗的主题变量必须与 app 内弹窗注入的**同一套** CSS
/// 变量对齐。
///
/// 根因：扩展弹窗不吃 Flutter 直接注入，而是靠查词响应 `theme` 字段
/// （[BrowserExtensionHost.browserExtensionThemeColors]）下发，content.js 只把该 map 里**有的** key
/// `setProperty` 到 `#entries-container`。app 内两个注入器（popup_settings_injection /
/// dictionary_popup_webview）设了 `--fushi-primary-highlight` / `--md-on-primary` /
/// `--fushi-radius-card` / `--fushi-card-bg-rgb`，但服务器 map 漏发 → 扩展退化成灰高亮 /
/// 白字 / 直角 / 纯白底，肉眼「和 app 不一样」。
///
/// 本守卫钉死：popup_settings_injection.dart 每一个 `setProperty('--x', …)` 的变量，都必须
/// 作为 key 出现在 `browserExtensionThemeColors()` 返回的 map 里（服务器 ⊇ in-app）。将来谁
/// 给 in-app 加了主题变量却忘了同步扩展，本测试转红。
void main() {
  /// popup_settings_injection.dart 里所有字符串字面量中 `setProperty('--x', …)` 的变量名。
  Set<String> inAppInjectedVars() {
    const String path =
        'lib/src/pages/implementations/popup_settings_injection.dart';
    expect(File(path).existsSync(), isTrue, reason: 'missing $path');
    final DartSource src = DartSource.file(path);
    final Set<String> vars = <String>{};
    for (final SimpleStringLiteral literal in nodesOf<SimpleStringLiteral>(
      src.unit,
    )) {
      _collectSetPropertyVars(literal.value, vars);
    }
    for (final InterpolationString chunk in nodesOf<InterpolationString>(
      src.unit,
    )) {
      _collectSetPropertyVars(chunk.value, vars);
    }
    return vars;
  }

  /// `browserExtensionThemeColors()` 返回 map 里的所有 `'--x':` key。
  Set<String> serverThemeVars() {
    // 按语法树取（BUG-5876）：公开入口转给共用的构建函数 _themeColorsFrom，map 在后者里。
    final DartSource host = DartSource.library(
      'lib/src/models/browser_extension_host.dart',
    );
    expect(
      callsNamed(
        host.body('browserExtensionThemeColors', owner: 'BrowserExtensionHost'),
        '_themeColorsFrom',
      ),
      isNotEmpty,
    );
    final FunctionBody body = host.body(
      '_themeColorsFrom',
      owner: 'BrowserExtensionHost',
    );
    final Set<String> vars = <String>{};
    for (final MapLiteralEntry entry in nodesOf<MapLiteralEntry>(body)) {
      final Expression key = entry.key;
      final String? value = switch (key) {
        SimpleStringLiteral() => key.value,
        AdjacentStrings() => key.stringValue,
        _ => null,
      };
      if (value != null && _isCssVarName(value)) {
        vars.add(value);
      }
    }
    return vars;
  }

  test(
    'server theme map ships every var the in-app popup injects (BUG-736)',
    () {
      final Set<String> inApp = inAppInjectedVars();
      final Set<String> server = serverThemeVars();
      expect(inApp, isNotEmpty, reason: 'sanity: in-app injector parse failed');
      final List<String> missing =
          inApp.where((String v) => !server.contains(v)).toList()..sort();
      expect(
        missing,
        isEmpty,
        reason:
            'browserExtensionThemeColors() 漏发了 in-app 弹窗注入的主题变量 '
            '$missing —— 扩展弹窗会在这些变量上退化成 CSS 兜底值，和 app 不一致（BUG-736）。'
            '在 app_model.dart 的 map 里补上同源的值。',
      );
    },
  );

  test('the four BUG-736 vars are explicitly present (regression pin)', () {
    final Set<String> server = serverThemeVars();
    for (final String v in const <String>[
      '--fushi-primary-highlight',
      '--md-on-primary',
      '--fushi-radius-card',
      '--fushi-card-bg-rgb',
    ]) {
      expect(
        server.contains(v),
        isTrue,
        reason: 'BUG-736 修复不得回退：server theme map 必须含 $v',
      );
    }
  });
}
