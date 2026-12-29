// HBK-AUDIT-143: the file-level @TestOn('windows') gate meant this whole file
// was silently skipped on the project's primary platform (Android) and on CI.
// The dialog-frame layout test is platform-independent, so it now runs
// everywhere; only the Windows file-filter test stays gated via `testOn`.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:file_picker/src/file_picker.dart';
import 'package:file_picker/src/windows/file_picker_windows.dart';
import 'package:fushi/src/media/audiobook/book_import_dialog.dart';
import 'package:analyzer/dart/ast/ast.dart';
import '../../helpers/dart_decl_ast.dart';

void main() {
  Widget buildApp(Widget child) {
    return MaterialApp(
      home: Scaffold(body: Center(child: child)),
    );
  }

  testWidgets('book import dialog frame fits compact form content', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 480);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildApp(
        BookImportDialogFrame(
          title: 'Import Book',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: const [
              TextField(decoration: InputDecoration(labelText: 'EPUB')),
              TextField(decoration: InputDecoration(labelText: 'Subtitle')),
              TextField(decoration: InputDecoration(labelText: 'Audio')),
              TextField(decoration: InputDecoration(labelText: 'Cover')),
              TextField(decoration: InputDecoration(labelText: 'Title')),
              TextField(decoration: InputDecoration(labelText: 'Author')),
            ],
          ),
          actions: const [
            TextButton(onPressed: null, child: Text('Cancel')),
            FilledButton(onPressed: null, child: Text('Import')),
          ],
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Import'), findsWidgets);
  });

  test(
    'windows audio file filter includes an all files option',
    () {
      final String filter = FilePickerWindows().fileTypeToFileFilter(
        FileType.audio,
        null,
      );

      expect(
        filter,
        'Audios (*.aac,*.ac3,*.eac3,*.flac,*.m4a,*.m4b,*.mp3,*.mp4,*.ogg,*.opus,*.wav,*.wma)\x00'
        '*.aac;*.ac3;*.eac3;*.flac;*.m4a;*.m4b;*.mp3;*.mp4;*.ogg;*.opus;*.wav;*.wma\x00'
        'All Files (*.*)\x00'
        '*.*\x00\x00',
      );
    },
    // HBK-AUDIT-143: this assertion exercises the Windows-only file picker.
    testOn: 'windows',
  );

  // BUG-439: a bad EPUB (FormatException) generated/imported inside
  // _importSubtitleBook must abort the whole import, NOT be swallowed while a
  // bookKey-less SrtBook shell row is still saved (orphan card that can't open
  // + later fakes a successful delete). Source guard: the EPUB import catch must
  // rethrow so the top-level handler reports the failure.
  test(
    'subtitle-book bad-EPUB import rethrows instead of saving a shell row',
    () {
      // 字幕书导入的实现已抽到引擎（发现页自动入库与对话框共用一份）：对话框
      // 必须委托给它，守卫随实现一起看引擎那份。
      expect(
        DartSource.file(
          'lib/src/media/audiobook/book_import_dialog.dart',
        ).bodyCode('_importSubtitleBook'),
        contains('importStandaloneSubtitleBook('),
        reason:
            'the dialog must delegate to the shared engine primitive, '
            'not grow a second copy that the guard below does not see',
      );

      final DartSource engine = DartSource.file(
        '../packages/fushi_engine/lib/media/audiobook/standalone_subtitle_book.dart',
      );
      final FunctionBody importBody = engine.body(
        'importStandaloneSubtitleBook',
      );
      final Statement log = singleStatement(
        importBody,
        "engineLog.log('importStandaloneSubtitleBook.epubImport', e, stack);",
      );
      final CatchClause handler = log.thisOrAncestorOfType<CatchClause>()!;
      expect(
        handler.end,
        lessThan(
          singleStatement(
            importBody,
            'report(0.7, StandaloneSubtitleBookStep.persisting);',
          ).offset,
        ),
      );
      expect(
        statementsAfter(log).any(
          (Statement s) =>
              s is ExpressionStatement && s.expression is RethrowExpression,
        ),
        isTrue,
        reason:
            'a bad EPUB must abort the import (rethrow), not fall through to '
            'save an orphan SrtBook shell row with an empty bookKey (BUG-439).',
      );
    },
  );
}
