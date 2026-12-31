import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show SwitchStatement;
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

/// TODO-387: the popup-surface caret state machine (transfer to top popup,
/// resume after a touch->hardware-nav flip) moved into the shared
/// [DictionaryCaretController]. This guard now splits its assertions: the
/// transition *algorithm* is asserted against the controller, while the reader
/// is asserted to delegate to it and to keep its popup-only jump dispatch.
void main() {
  final String reader = readReaderPageSource();
  final String controller = File(
    'lib/src/shortcuts/dictionary_caret_controller.dart',
  ).readAsStringSync();

  test('hardware-nav resume revalidates the top popup caret surface', () {
    // The algorithm lives in the controller now.
    expect(controller, contains('void resumePopupCaretForHardwareNav()'));
    expect(controller, contains('if (!identical(state, popupState))'));
    expect(controller, contains('unawaited(transferToTopPopup(state))'));
    expect(controller, contains('surface = CaretSurface.none'));
    // The reader keeps the wrapper and delegates to the controller.
    expect(reader, contains('void _resumePopupCaretForHardwareNav()'));
    expect(reader, contains('_caret.resumePopupCaretForHardwareNav()'));
  });

  test('TODO-070: jump-to-dictionary is wired into the popup caret dispatch', () {
    final String source = reader;

    // The popup-only jump helper exists and is dispatched from _runCaretAction
    // for both jump actions.
    expect(
      source,
      contains('Future<void> _caretJumpDict(bool forward) async {'),
    );
    expect(source, contains('case CaretAction.jumpDictNext:'));
    expect(source, contains('case CaretAction.jumpDictPrev:'));
    expect(source, contains('await _caretJumpDict(true);'));
    expect(source, contains('await _caretJumpDict(false);'));
    // Android/native controller KeyEvents are converted by source guard and
    // enter the same gamepad branch as the polled path; LT/RT then route through
    // the gamepad caret map there.
    expect(source, contains('GamepadButton.fromKeyEvent(event)'));
    expect(source, contains('_handleGamepadButton(nativeGamepadButton)'));
    expect(source, contains('ReaderCaretRouter.decideGamepad(button)'));
    // Jump is popup-only — it must not fall through to the reader/lyrics caret.
    expect(
      source,
      contains('if (_caretSurface != CaretSurface.popup) return;'),
    );
  });

  test(
    'TODO-070: jump-to-dictionary fires once per press (not on auto-repeat)',
    () {
      final DartSource caret = DartSource.file(
        'lib/src/pages/implementations/reader_fushi/caret.part.dart',
      );
      final members = nodesOf<SwitchStatement>(
        caret.body('_isRepeatableCaretMove'),
      ).single.members;
      final int start = members.indexWhere(
        (m) => m.toSource().startsWith('case CaretAction.activate:'),
      );
      expect(start, isNonNegative);
      final int end = members.indexWhere((m) => m.statements.isNotEmpty, start);
      expect(end, greaterThan(start));
      expect(members[end].statements.single.toSource(), 'return false;');
      final String falseBlock = members
          .getRange(start, end + 1)
          .map(caret.code)
          .join();
      expect(falseBlock, contains('case CaretAction.jumpDictNext:'));
      expect(falseBlock, contains('case CaretAction.jumpDictPrev:'));
    },
  );
}
