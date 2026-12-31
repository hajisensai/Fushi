import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../../tool/i18n_source.dart';
import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// BUG-2966 守卫：首页（dashboard + 展示件 + 更新横幅）用到的每个 i18n key，
/// 在每种非英文语言里都必须有真译文，不能是英文原值占位。
///
/// 根因：`i18n_sync --add` 给 zh 以外的语言先填英文值，后续没人补译——日文 UI
/// 首页就挂着「Daily Goal / Set Goal / Nothing to continue yet」三块英文。
/// Slang 只校验 key 齐全，不校验值是否翻译，所以只能在这里按「用到的 key ×
/// 语言」逐格查。
///
/// 允许与英文同值的只有真正跨语言同形的词（品牌名、纯数字占位）。新增首页文案
/// 时，若某语言确实与英文同形，把 (语言, key) 加进 [_allowSameAsEnglish] 并注明。
const Map<String, Set<String>> _allowSameAsEnglish = <String, Set<String>>{
  // 德语 / 荷兰语直接借用的英文词，译文本就同形。
  'de': <String>{
    'updates_center_title',
    'leaderboard_title',
    'home_remote_source',
  },
  'nl': <String>{'updates_center_title'},
  'pt-BR': <String>{'leaderboard_title'},
  // 法语「$n sessions」「Collections」与英文同形（收藏夹入口 2026-10-14 移到首页）。
  'fr': <String>{'home_session_count', 'collections'},
  // 意大利语界面通用借词「Home」（大字页头 2026-11 改用 nav_home 作首页标题）。
  'it': <String>{'nav_home'},
};

/// 所有语言都与英文同形的 key（专名 / 缩写），不逐语言列。
const Set<String> _allowSameAsEnglishEverywhere = <String>{
  // 模块专名 SRS，所有语言统一用缩写（PR #2386）。
  'nav_srs',
};

const List<String> _sources = <String>[
  'lib/src/pages/implementations/home_dashboard_page.dart',
  'lib/src/pages/implementations/home_dashboard_widgets.dart',
  // 2026-11-23 头像右边的默认配置胶囊（拍板台 design-avatar-combo-placement）。
  'lib/src/pages/implementations/home_profile_chip.dart',
  'lib/src/pages/implementations/home_srs_panel.dart',
  // 2026-11-15 首页小组件网格：格子内容、编辑态、添加面板。
  'lib/src/pages/implementations/home_dashboard_widget_cells.part.dart',
  'lib/src/pages/implementations/home_widget_add_sheet.dart',
  'lib/src/pages/implementations/home_widget_frame.dart',
  'lib/src/pages/implementations/home_widget_grid.dart',
  'lib/src/pages/implementations/home_widget_size_picker.dart',
  'lib/src/pages/implementations/home_notice_banner.dart',
  'lib/src/pages/implementations/home_pending_cards_notice.dart',
  'lib/src/pages/implementations/updates_dashboard_banner.dart',
];

void main() {
  test('BUG-2966：首页可见文案在全部语言都有译文（不是英文占位）', () {
    final Set<String> keys = <String>{};
    for (final String path in _sources) {
      final CompilationUnit unit = DartSource.file(path).unit;
      for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(unit)) {
        final AstNode? parent = id.parent;
        final bool translation = switch (parent) {
          PrefixedIdentifier() =>
            parent.prefix.name == 't' && parent.identifier == id,
          MethodInvocation() =>
            receiverOf(parent)?.toSource() == 't' && parent.methodName == id,
          PropertyAccess() =>
            receiverOf(parent)?.toSource() == 't' && parent.propertyName == id,
          _ => false,
        };
        if (translation) keys.add(id.name);
      }
    }
    expect(keys, contains('stat_goal_set'), reason: '扫描面失效');

    final Map<String, dynamic> en = appI18nTable('en');
    final List<String> locales = appI18nLocales()..remove('en');
    expect(locales.length, greaterThanOrEqualTo(16));

    final List<String> untranslated = <String>[];
    for (final String locale in locales) {
      final Map<String, dynamic> values = appI18nTable(locale);
      for (final String key in keys) {
        final Object? enValue = en[key];
        // 非叶子（嵌套 / 复数表）与英文里本就没有字母的值不在本守卫面。
        if (enValue is! String || !RegExp('[A-Za-z]{3}').hasMatch(enValue)) {
          continue;
        }
        if (_allowSameAsEnglishEverywhere.contains(key)) continue;
        if (_allowSameAsEnglish[locale]?.contains(key) ?? false) continue;
        if (values[key] == enValue) untranslated.add('$locale:$key');
      }
    }
    expect(
      untranslated,
      isEmpty,
      reason: '这些首页文案仍是英文占位：${untranslated.join(', ')}',
    );
  });
}
