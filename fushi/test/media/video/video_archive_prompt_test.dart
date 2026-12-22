/// 归档 / 取消归档确认框的「同步到其他设备」勾选（拍板台 design-video-archive-sync-ask1，选 a，
/// `video_archive_prompt.dart`）：默认不勾；没有同步通道、标记没同步过时不问。
/// 重新导入后问「同时取消其他设备上的归档标记？」（拍板台 design-video-archive-reimport，选 a）。
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/video/video_archive_prompt.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/privacy/media_lock.dart';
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

  group('重新导入后的询问', () {
    Future<void> reimport() =>
        db.clearVideoBooksArchived(<String>[_uid], reimported: true);

    Future<GlobalKey<NavigatorState>> pumpHost(
      WidgetTester tester, {
      bool visible = true,
    }) async {
      final GlobalKey<NavigatorState> nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            navigatorKey: nav,
            home: TickerMode(
              enabled: visible,
              child: VideoArchiveRecallPrompt(
                database: db,
                child: const Text('library'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return nav;
    }

    testWidgets('页面开着时导入：问；「一起取消」把取消归档同步出去，不再问', (WidgetTester tester) async {
      await configureChannel();
      await addArchived(share: true);
      await pumpHost(tester);
      expect(find.text(t.video_archive_recall_title), findsNothing);

      await reimport();
      await tester.pumpAndSettle();
      expect(find.text(t.video_archive_recall_title), findsOneWidget);
      expect(
        find.text(t.video_archive_recall_message(title: 'a')),
        findsOneWidget,
      );
      await tester.tap(find.text(t.video_archive_recall_confirm));
      await tester.pumpAndSettle();
      final VideoArchiveMark mark = (await db.videoArchiveMarks())[_uid]!;
      expect(mark.isShared, isTrue);
      expect(mark.isSharedArchived, isFalse);
      expect(find.text(t.video_archive_recall_title), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('「保留标记」：同步标记不动，页面重开也不再问', (WidgetTester tester) async {
      await configureChannel();
      await addArchived(share: true);
      await reimport();
      await pumpHost(tester);
      await tester.tap(find.text(t.video_archive_recall_keep));
      await tester.pumpAndSettle();
      expect((await db.videoArchiveMarks())[_uid]!.isSharedArchived, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpHost(tester);
      expect(find.text(t.video_archive_recall_title), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('页面不在眼前 / 上面还开着导入对话框：等回到眼前再问', (WidgetTester tester) async {
      await configureChannel();
      await addArchived(share: true);
      await pumpHost(tester, visible: false);
      await reimport();
      await tester.pumpAndSettle();
      expect(find.text(t.video_archive_recall_title), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());

      await addArchived(share: true);
      final GlobalKey<NavigatorState> nav = await pumpHost(tester);
      unawaited(
        showDialog<void>(
          context: nav.currentContext!,
          builder: (_) => const AlertDialog(title: Text('import')),
        ),
      );
      await tester.pumpAndSettle();
      await reimport();
      await tester.pumpAndSettle();
      expect(find.text(t.video_archive_recall_title), findsNothing);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text(t.video_archive_recall_title), findsOneWidget);
      await tester.tap(find.text(t.video_archive_recall_keep));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('上锁未解锁：不问、不露片名，留着待问；解锁后再问', (WidgetTester tester) async {
      await configureChannel();
      await addArchived(share: true);
      await db.setMediaLocked(TagHostKind.video, _uid, true);
      await reimport();
      final MediaVisibility locked = MediaVisibility.fromSnapshot(
        await MediaLockSnapshot.load(db),
      );
      final ValueNotifier<MediaVisibility> visibility =
          ValueNotifier<MediaVisibility>(MediaVisibility.pending);
      addTearDown(visibility.dispose);
      await tester.pumpWidget(
        ValueListenableBuilder<MediaVisibility>(
          valueListenable: visibility,
          builder: (_, MediaVisibility value, Widget? child) =>
              mediaVisibilityScopeForTest(visibility: value, child: child!),
          child: TranslationProvider(
            child: MaterialApp(
              home: VideoArchiveRecallPrompt(
                database: db,
                child: const Text('library'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(t.video_archive_recall_title), findsNothing);
      visibility.value = locked;
      await tester.pumpAndSettle();
      expect(find.text(t.video_archive_recall_title), findsNothing);
      expect(await db.videoArchiveRecallPending(), hasLength(1));

      visibility.value = MediaVisibility.all;
      await tester.pumpAndSettle();
      expect(
        find.text(t.video_archive_recall_message(title: 'a')),
        findsOneWidget,
      );
      await tester.tap(find.text(t.video_archive_recall_keep));
      await tester.pumpAndSettle();
      expect(await db.videoArchiveRecallPending(), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('没有同步通道：不问，留着待问', (WidgetTester tester) async {
      await addArchived(share: true);
      await reimport();
      await pumpHost(tester);
      expect(find.text(t.video_archive_recall_title), findsNothing);
      expect(await db.videoArchiveRecallPending(), hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
