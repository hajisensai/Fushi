/// 归档 / 取消归档确认框的「同步到其他设备」勾选（拍板台 design-video-archive-sync-ask1，选 a，
/// `video_archive_prompt.dart`）：默认不勾；没有同步通道、标记没同步过时不问。
library;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/video_archive_prompt.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

const String _uid = 'video/a';

void main() {
  late FushiDatabase db;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  Future<void> configureChannel() async {
    final SyncRepository repo = SyncRepository(db);
    await repo.setBackendType(SyncBackendType.webDav);
    await repo.setWebDavUrl('https://dav.example.com/x');
  }

  Future<void> addArchived({required bool share}) async {
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value(_uid),
        title: const Value('a'),
        videoPath: Value(StoredPath.external('https://x/a.mkv')),
        importedAt: const Value(1),
      ),
    );
    await db.markVideoBooksArchived(<String>[_uid], 5, share: share);
  }

  /// 点按钮跑 [ask]，返回取结果的闭包（没完成时是 'pending'）。
  Future<Object? Function()> open(
    WidgetTester tester,
    Future<bool?> Function(BuildContext context) ask,
  ) async {
    Object? got = 'pending';
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async => got = await ask(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return () => got;
  }

  testWidgets('归档确认：默认不勾 → false；勾了 → true；取消 → null', (
    WidgetTester tester,
  ) async {
    await configureChannel();
    Future<bool?> ask(BuildContext context) =>
        showVideoArchiveConfirm(context, database: db, message: 'msg');

    Object? Function() got = await open(tester, ask);
    expect(find.text(t.video_archive_sync_option_desc), findsOneWidget);
    await tester.tap(find.text(t.video_archive_confirm_action));
    await tester.pumpAndSettle();
    expect(got(), isFalse);

    got = await open(tester, ask);
    await tester.tap(find.text(t.video_archive_sync_option));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.video_archive_confirm_action));
    await tester.pumpAndSettle();
    expect(got(), isTrue);

    got = await open(tester, ask);
    await tester.tap(find.text(t.dialog_cancel));
    await tester.pumpAndSettle();
    expect(got(), isNull);
  });

  testWidgets('归档确认：没有同步通道不摆勾选', (WidgetTester tester) async {
    final Object? Function() got = await open(
      tester,
      (BuildContext context) =>
          showVideoArchiveConfirm(context, database: db, message: 'msg'),
    );
    expect(find.text('msg'), findsOneWidget);
    expect(find.text(t.video_archive_sync_option), findsNothing);
    await tester.tap(find.text(t.video_archive_confirm_action));
    await tester.pumpAndSettle();
    expect(got(), isFalse);
  });

  testWidgets('取消归档：标记没同步过不弹框，直接只清本机', (WidgetTester tester) async {
    await configureChannel();
    await addArchived(share: false);
    final Object? Function() got = await open(
      tester,
      (BuildContext context) => resolveVideoUnarchiveSync(
        context,
        database: db,
        bookUids: const <String>[_uid],
      ),
    );
    expect(got(), isFalse);
    expect(find.text(t.video_unarchive_sync_option), findsNothing);
  });

  testWidgets('取消归档：标记同步过才问，勾了连其他设备一起取消', (WidgetTester tester) async {
    await configureChannel();
    await addArchived(share: true);
    final Object? Function() got = await open(
      tester,
      (BuildContext context) => resolveVideoUnarchiveSync(
        context,
        database: db,
        bookUids: const <String>[_uid],
      ),
    );
    await tester.tap(find.text(t.video_unarchive_sync_option));
    await tester.pumpAndSettle();
    // 标题与确认键同字：点按钮那个（最后一个）。
    await tester.tap(find.text(t.video_unarchive_action).last);
    await tester.pumpAndSettle();
    expect(got(), isTrue);
  });
}
