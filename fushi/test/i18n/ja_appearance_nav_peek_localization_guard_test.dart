import 'package:analyzer/dart/ast/ast.dart'
    show
        Comment,
        CompilationUnit,
        Expression,
        MethodInvocation,
        PrefixedIdentifier,
        PropertyAccess,
        SimpleIdentifier;
import 'package:test/test.dart';

import '../../tool/i18n_source.dart';
import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// BUG-4751 守卫：设置 › 外观（含页面背景）与导航速览卡（复习页「辞書」卡的
/// Open / Lookup history）用到的每个 i18n key，日文值里必须有假名或汉字。
///
/// 根因：`i18n_sync --add` 只收 en / zh 两份文本，日文先填英文占位，之后没人补译；
/// 改英文原文时日文也不跟着动，于是日文界面里挂着整页英文（反馈 R-GL8y9O_j 截图里
/// 的「Page background / Pure black dark / Jump history / Open / Lookup history」）。
/// 只比「日文 == 英文」会漏掉英文原文改过之后留下的旧英文（`app_ui_scale_hint`），
/// 所以这里直接查日文值里有没有日文字符。
///
/// 确实应与英文同形的 key（品牌名等）加进 [_allowLatinOnly] 并注明。
const Set<String> _allowLatinOnly = <String>{};

const List<String> _sources = <String>[
  'lib/src/settings/settings_schema_appearance.dart',
  'lib/src/settings/settings_schema_page_backdrop.dart',
  'lib/src/utils/adaptive/nav_rail/nav_rail_peek.part.dart',
  'lib/src/pages/implementations/home_nav_peek.dart',
];

bool _isLowerI18nKey(String name) {
  if (name.isEmpty) return false;
  final int first = name.codeUnitAt(0);
  if (first < 0x61 || first > 0x7A) return false;
  for (int i = 1; i < name.length; i++) {
    final int c = name.codeUnitAt(i);
    final bool ok =
        (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) || c == 0x5F;
    if (!ok) return false;
  }
  return true;
}

void _collectI18nKeys(CompilationUnit unit, Set<String> out) {
  for (final PrefixedIdentifier p in nodesOf<PrefixedIdentifier>(unit)) {
    if (p.thisOrAncestorOfType<Comment>() != null) continue;
    if (p.prefix.name == 't' && _isLowerI18nKey(p.identifier.name)) {
      out.add(p.identifier.name);
    }
  }
  for (final PropertyAccess p in nodesOf<PropertyAccess>(unit)) {
    if (p.thisOrAncestorOfType<Comment>() != null) continue;
    final Expression? recv = receiverOf(p);
    if (recv is SimpleIdentifier &&
        recv.name == 't' &&
        _isLowerI18nKey(p.propertyName.name)) {
      out.add(p.propertyName.name);
    }
  }
  for (final MethodInvocation call in nodesOf<MethodInvocation>(unit)) {
    if (call.thisOrAncestorOfType<Comment>() != null) continue;
    final Expression? recv = receiverOf(call);
    if (recv is SimpleIdentifier &&
        recv.name == 't' &&
        _isLowerI18nKey(call.methodName.name)) {
      out.add(call.methodName.name);
    }
  }
}

void main() {
  test('BUG-4751：外观设置与导航速览卡的日文文案不是英文占位', () {
    final Set<String> keys = <String>{};
    for (final String path in _sources) {
      _collectI18nKeys(DartSource.file(path).unit, keys);
    }
    expect(
      keys,
      containsAll(<String>[
        'page_backdrop_title',
        'theme_pure_black',
        'nav_peek_open',
        'lookup_history_title',
      ]),
      reason: '扫描面失效',
    );

    final Map<String, dynamic> en = appI18nTable('en');
    final Map<String, dynamic> ja = appI18nTable('ja');
    final RegExp japanese = RegExp('[぀-ヿ㐀-鿿]');
    final RegExp englishWord = RegExp('[A-Za-z]{3}');

    final List<String> untranslated = <String>[];
    for (final String key in keys.toList()..sort()) {
      final Object? enValue = en[key];
      // 非叶子（嵌套 / 复数表）与英文里本就没有单词的值不在本守卫面。
      if (enValue is! String || !englishWord.hasMatch(enValue)) continue;
      if (_allowLatinOnly.contains(key)) continue;
      final Object? jaValue = ja[key];
      if (jaValue is! String || !japanese.hasMatch(jaValue)) {
        untranslated.add('$key = $jaValue');
      }
    }
    expect(
      untranslated,
      isEmpty,
      reason: '这些日文文案仍是英文：\n${untranslated.join('\n')}',
    );
  });
}
