import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

// TODO-400: a user could not find the "ひびき" deck in the Anki settings. Root
// cause was UX, not a missing API: ひびき is an Anki *deck*, not a note type, so
// it belongs in the deck dropdown — which only ever renders the snapshot the
// last "fetch" returned. The deck list never filters, so the real reasons the
// deck was invisible were (1) the user had not re-fetched after creating the
// deck in Anki and (2) the fetch button was labelled "Fetch from AnkiDroid",
// which a desktop AnkiConnect user does not recognise as the refresh entry.
//
// We lock the two fixes:
//   1. The fetch label + not-configured copy are platform-neutral (no AnkiDroid)
//      and a refresh-hint key exists, in every locale.
//   2. _buildDeckDropdown renders ALL of settings.availableDecks with no filter,
//      so whatever the fetch returned is selectable.
void main() {
  group('TODO-400 platform-neutral fetch copy', () {
    // The desktop/iOS backend is AnkiConnect, not AnkiDroid; the fetch row is
    // the only refresh entry point, so its label must not name a single
    // platform's app (which made AnkiConnect users miss it).
    for (final AppLocale locale in AppLocale.values) {
      test('${locale.languageTag}: fetch + not-configured copy is not '
          'AnkiDroid-only', () {
        final t = locale.translations;
        expect(
          t.anki_fetch.toLowerCase().contains('ankidroid'),
          isFalse,
          reason:
              '${locale.languageTag} anki_fetch still names AnkiDroid: '
              '"${t.anki_fetch}"',
        );
        expect(
          t.anki_not_configured.toLowerCase().contains('ankidroid'),
          isFalse,
          reason:
              '${locale.languageTag} anki_not_configured still names '
              'AnkiDroid: "${t.anki_not_configured}"',
        );
        // The refresh hint that tells users to tap after creating/renaming in
        // Anki must be present and non-empty in every locale.
        expect(t.anki_refresh_hint.trim(), isNotEmpty);
      });
    }

    test('English copy reads as a generic refresh action', () {
      final t = AppLocale.en.translations;
      expect(t.anki_fetch, 'Refresh decks & note types');
      expect(t.anki_not_configured.toLowerCase().contains('refresh'), isTrue);
    });

    test('Chinese copy reads as a generic refresh action', () {
      final t = AppLocale.zhCn.translations;
      expect(t.anki_fetch, '刷新牌组与笔记类型');
      expect(t.anki_refresh_hint.contains('刷新'), isTrue);
    });
  });

  group('TODO-400 deck dropdown renders every fetched deck', () {
    late DartSource controls;
    late FunctionBody build;

    setUpAll(() {
      // BUG-1902：牌组/笔记类型选择行搬进共享组件 `anki/anki_config_controls.dart`，
      // 好让新手引导用**同一份**实现（此前它们是设置页 State 的私有方法，跨文件不可见，
      // 引导页只能显示三行只读文本）。守卫跟着实现走——本不变量（列出全部 fetch 回来的
      // 牌组、不过滤）说的是那段渲染代码，它现在住在共享组件里。
      controls = DartSource.file('lib/src/anki/anki_config_controls.dart');
      build = controls.body('build', owner: 'AnkiDeckPickerRow');
      final DartSource page = DartSource.file(
        'lib/src/pages/implementations/anki_settings_page.dart',
      );
      expect(
        callsNamed(page.body('_buildDeckDropdown'), 'AnkiDeckPickerRow'),
        isNotEmpty,
        reason: '制卡设置页必须挂载共享的牌组选择行',
      );
    });

    test('options come straight from settings.availableDecks', () {
      expect(
        variableInitializerIn(build, 'decks').toSource(),
        'settings.availableDecks',
      );
      final Expression options = namedArgumentIn(build, 'options');
      expect(
        nodesOf<MethodInvocation>(options).any(
          (MethodInvocation call) =>
              call.methodName.name == 'map' &&
              receiverOf(call)?.toSource() == 'decks',
        ),
        isTrue,
        reason: '选项必须映射完整的已获取牌组列表',
      );
    });

    test('no filtering hides any fetched deck', () {
      final AstNode picker = controls.typeDeclaration('AnkiDeckPickerRow');
      for (final MethodInvocation call in nodesOf<MethodInvocation>(picker)) {
        if (call.methodName.name == 'where') {
          expect(
            receiverOf(call)?.toSource(),
            isNot('decks'),
            reason: '牌组选择器不能过滤已获取的牌组',
          );
        }
      }
    });
  });
}
