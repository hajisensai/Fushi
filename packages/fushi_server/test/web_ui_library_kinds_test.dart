import 'dart:convert';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_server/src/admin/web_ui.dart';
import 'package:fushi_server/src/admin/web_ui_en.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:test/test.dart';

/// WebUI「扫描根」页的种类选择、列表图标 / 名称与格式提示只有一份来源：服务端出页时按
/// 种类登记注入的 `LIB_KINDS`（[webUiLibraryKinds]）。服务端某个种类翻成已接后，yaml 校验、
/// admin API 与 WebUI 一起放行，不会出现「API 收、页面选不到」。
void main() {
  List<Map<String, Object?>> injectedKinds(String html) {
    final Match? m = RegExp(
      r'const LIB_KINDS = (\[.*?\]);\n',
      dotAll: true,
    ).firstMatch(html);
    expect(m, isNotNull, reason: '页面里找不到注入的 LIB_KINDS');
    return (jsonDecode(m!.group(1)!) as List<Object?>)
        .cast<Map<String, Object?>>();
  }

  for (final String language in <String>[
    ServerConfig.languageChinese,
    ServerConfig.languageEnglish,
  ]) {
    test('$language：注入的种类 = 服务端已接的种类（kServerLibraryRootKinds）', () {
      final String html = renderAdminWebUi(language);
      expect(html, isNot(contains('__FUSHI_LIB_KINDS__')));
      expect(<String>[
        for (final Map<String, Object?> k in injectedKinds(html))
          k['kind']! as String,
      ], kServerLibraryRootKinds);
    });
  }

  test('页面里没有手写的种类单选 / 种类表', () {
    // 单选只能由 LIB_KINDS 渲染（`value="${esc(k.kind)}"`），不得写死任何种类串。
    final String kinds = <String>[
      for (final SourceLibraryKind k in SourceLibraryKind.values) k.dbValue,
    ].join('|');
    expect(
      RegExp('name="lib-kind" value="($kinds)"').hasMatch(adminWebUiHtml),
      isFalse,
    );
    expect(adminWebUiHtml, contains(r'name="lib-kind" value="${esc(k.kind)}"'));
    expect(
      RegExp(r'KIND_(HINT|LABEL|ICON) = \{').hasMatch(adminWebUiHtml),
      isFalse,
    );
  });

  test('每个可选种类都有图标、名称与格式提示，中文都有英文', () {
    for (final WebUiLibraryKind kind in webUiLibraryKinds()) {
      expect(kind.icon, isNotEmpty, reason: kind.kind.dbValue);
      expect(
        kind.formats.isNotEmpty || kind.note != null,
        isTrue,
        reason: '${kind.kind.dbValue} 没有格式提示',
      );
      for (final String zh in kind.texts) {
        expect(kWebUiEnglish.containsKey(zh), isTrue, reason: zh);
      }
    }
  });

  test('种类显示表按种类穷举：每个种类都给得出显示信息', () {
    for (final SourceLibraryKind kind in SourceLibraryKind.values) {
      expect(webUiLibraryKindOf(kind).kind, kind);
    }
  });
}
