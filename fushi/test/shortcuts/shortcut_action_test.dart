import 'package:test/test.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';

void main() {
  group('ShortcutAction', () {
    test('every action has a scope', () {
      for (final action in ShortcutAction.values) {
        expect(action.scope, isA<ShortcutScope>());
      }
    });

    test('every action has a non-empty serialization key', () {
      for (final action in ShortcutAction.values) {
        expect(action.key, isNotEmpty);
      }
    });

    test('serialization keys are unique', () {
      final keys = ShortcutAction.values.map((a) => a.key).toList();
      expect(keys.toSet().length, keys.length);
    });

    test('fromKey round-trips for all actions', () {
      for (final action in ShortcutAction.values) {
        expect(ShortcutAction.fromKey(action.key), action);
      }
    });

    test('fromKey returns null for unknown key', () {
      expect(ShortcutAction.fromKey('nonexistent_action'), isNull);
    });

    test('actionsForScope filters correctly', () {
      final readerActions = ShortcutAction.actionsForScope(
        ShortcutScope.reader,
      );
      expect(readerActions, isNotEmpty);
      for (final action in readerActions) {
        expect(action.scope, ShortcutScope.reader);
      }
    });
  });

  group('ShortcutSurface 分派计划', () {
    test('阅读器界面按 reader → audiobook → universal 解析', () {
      expect(ShortcutSurface.reader.resolvedScopes.take(3), <ShortcutScope>[
        ShortcutScope.reader,
        ShortcutScope.audiobook,
        ShortcutScope.universal,
      ]);
    });

    test('首页界面按 home → universal → global 解析', () {
      expect(ShortcutSurface.home.resolvedScopes, <ShortcutScope>[
        ShortcutScope.home,
        ShortcutScope.universal,
        ShortcutScope.global,
      ]);
    });

    test('阅读器与首页互不解析对方的页面 scope', () {
      expect(
        ShortcutSurface.reader.resolvedScopes,
        isNot(contains(ShortcutScope.home)),
      );
      expect(
        ShortcutSurface.home.resolvedScopes,
        isNot(contains(ShortcutScope.reader)),
      );
    });

    test('每个 scope 都有主界面', () {
      for (final ShortcutScope scope in ShortcutScope.values) {
        expect(
          ShortcutSurface.primaryFor(
            scope,
          ).layers.any((ScopeLayer l) => l.scope == scope),
          isTrue,
        );
      }
    });
  });
}
