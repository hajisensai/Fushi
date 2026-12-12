/// 反馈 _I3CLNpGmv：勾了「从所有设备删除」点删除，必须再弹一次确认；取消回到原框，
/// 确认才真正返回 syncEverywhere；没勾则不多弹。两个删除框（书架专用与通用）各测一遍。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart';
import 'package:fushi/src/sync/deletion_prompt.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  Widget app(Widget home) =>
      TranslationProvider(child: MaterialApp(home: home));

  final Finder confirmDialog = find.byKey(
    const ValueKey<String>('delete_sync_everywhere_confirm'),
  );

  Future<void> run(
    WidgetTester tester,
    Widget Function(void Function(DeleteDecision) onDone) build,
  ) async {
    DeleteDecision? got;
    bool called = false;
    await tester.pumpWidget(
      app(
        build((DeleteDecision d) {
          got = d;
          called = true;
        }),
      ),
    );
    await tester.pumpAndSettle();

    // 没勾：直接确认，不多弹。
    await tester.tap(find.text(t.dialog_delete));
    await tester.pumpAndSettle();
    expect(confirmDialog, findsNothing);
    expect(called, isTrue);
    expect(got?.scope, DeleteScope.keepLocalOnly);
  }

  testWidgets('书架删除框：不勾不二次确认', (WidgetTester tester) async {
    await run(
      tester,
      (void Function(DeleteDecision) done) => ReaderHistoryDeleteDialog(
        title: t.epub_delete_title,
        message: 'msg',
        onConfirm: done,
      ),
    );
  });

  testWidgets('书架删除框：勾选后取消 → 不提交；再确认 → syncEverywhere', (
    WidgetTester tester,
  ) async {
    DeleteDecision? got;
    await tester.pumpWidget(
      app(
        ReaderHistoryDeleteDialog(
          title: t.epub_delete_title,
          message: 'msg',
          onConfirm: (DeleteDecision d) => got = d,
        ),
      ),
    );
    await tester.tap(find.text(t.delete_scope_sync_everywhere));
    await tester.pump();
    await tester.tap(find.text(t.dialog_delete));
    await tester.pumpAndSettle();
    expect(confirmDialog, findsOneWidget);
    expect(got, isNull);

    await tester.tap(find.text(t.dialog_cancel).last);
    await tester.pumpAndSettle();
    expect(confirmDialog, findsNothing);
    expect(got, isNull, reason: '取消二次确认后不得提交删除');

    await tester.tap(find.text(t.dialog_delete));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('delete_sync_everywhere_confirm_ok')),
    );
    await tester.pumpAndSettle();
    expect(got?.scope, DeleteScope.syncEverywhere);
  });

  testWidgets('通用 showDeleteScopeConfirm：勾选后取消 → 仍在框内；再确认 → syncEverywhere', (
    WidgetTester tester,
  ) async {
    DeleteDecision? got;
    await tester.pumpWidget(
      app(
        Builder(
          builder: (BuildContext ctx) => TextButton(
            onPressed: () async => got = await showDeleteScopeConfirm(
              ctx,
              title: 'Remove book',
              message: 'msg',
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.delete_scope_sync_everywhere));
    await tester.pump();
    await tester.tap(find.text(t.dialog_delete));
    await tester.pumpAndSettle();
    expect(confirmDialog, findsOneWidget);

    await tester.tap(find.text(t.dialog_cancel).last);
    await tester.pumpAndSettle();
    expect(confirmDialog, findsNothing);
    expect(find.text(t.delete_scope_sync_everywhere), findsOneWidget);
    expect(got, isNull);

    await tester.tap(find.text(t.dialog_delete));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('delete_sync_everywhere_confirm_ok')),
    );
    await tester.pumpAndSettle();
    expect(got?.scope, DeleteScope.syncEverywhere);
  });
}
