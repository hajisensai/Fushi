/// 删除确认框「同时删除本地文件」勾选框：两个弹窗（通用 showDeleteScopeConfirm /
/// 书架 ReaderHistoryDeleteDialog）只在给了 localFilesSubtitle 时渲染、默认不勾、
/// 勾了才把 DeleteDecision.deleteLocalFiles 置真；勾选后披露把「原始音频」挪进删除
/// 区，而「会保留」那条同时收窄成「书籍与字幕原件」。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:drift/native.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_history_page.dart';
import 'package:fushi/src/sync/deletion_disclosure.dart';
import 'package:fushi/src/sync/deletion_prompt.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi/src/sync/deletion_prompt_preferences.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart'
    show FushiCheckbox;

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  Widget app(Widget home) =>
      TranslationProvider(child: MaterialApp(home: home));

  // MD3 重设计后（居中图标头部 + 48dp 勾选行 / 按钮）弹窗内容高于默认 800×600
  // 视口的 0.74 上限，外框整体滚动会把「删除」挤到屏外；这些用例测的是勾选语义，
  // 不是紧凑布局（那由 test/pages/reader_history_delete_dialog_test.dart 守）。
  void useTallView(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 1400);
    addTearDown(tester.view.reset);
  }

  group('showDeleteOrArchiveConfirm（只删文件，保留记录）', () {
    const DeleteArchiveOption archive = DeleteArchiveOption(
      deleteLabel: 'Delete entry',
      archiveLabel: 'Files only',
      description: 'archive-desc',
      confirmLabel: 'Delete files',
    );

    Future<void> open(
      WidgetTester tester,
      void Function(DeleteConfirmChoice? c) got, {
      DeleteArchiveOption? option = archive,
    }) async {
      useTallView(tester);
      await tester.pumpWidget(
        app(
          Builder(
            builder: (BuildContext ctx) => TextButton(
              onPressed: () async => got(
                await showDeleteOrArchiveConfirm(
                  ctx,
                  title: t.video_delete_title,
                  message: 'msg',
                  archive: option,
                  localFilesSubtitle: t.delete_local_files_video_desc,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('默认在「删除条目」档：勾选项在，确认回 DeleteEntriesChoice', (
      WidgetTester tester,
    ) async {
      DeleteConfirmChoice? got;
      await open(tester, (DeleteConfirmChoice? c) => got = c);
      expect(find.text(t.delete_local_files), findsOneWidget);
      expect(find.text('archive-desc'), findsNothing);
      await tester.tap(find.text(t.dialog_delete));
      await tester.pumpAndSettle();
      expect(got, isA<DeleteEntriesChoice>());
      expect(
        (got! as DeleteEntriesChoice).decision,
        const DeleteDecision(scope: DeleteScope.keepLocalOnly),
      );
    });

    testWidgets('切到「只删文件」：勾选项换成说明，确认键换字，回 ArchiveFilesChoice', (
      WidgetTester tester,
    ) async {
      DeleteConfirmChoice? got;
      await open(tester, (DeleteConfirmChoice? c) => got = c);
      await tester.tap(find.text('Files only'));
      await tester.pumpAndSettle();
      expect(find.text('archive-desc'), findsOneWidget);
      expect(find.text(t.delete_local_files), findsNothing);
      expect(find.text(t.dialog_delete), findsNothing);
      await tester.tap(find.text('Delete files'));
      await tester.pumpAndSettle();
      expect(got, isA<ArchiveFilesChoice>());
    });

    testWidgets('归档说明还没算出来：框照样弹、删除条目可用，归档那一档等算完才能确认', (
      WidgetTester tester,
    ) async {
      final Completer<String> description = Completer<String>();
      DeleteConfirmChoice? got;
      await open(
        tester,
        (DeleteConfirmChoice? c) => got = c,
        option: DeleteArchiveOption(
          deleteLabel: 'Delete entry',
          archiveLabel: 'Files only',
          description: description.future,
          confirmLabel: 'Delete files',
        ),
      );
      expect(find.text(t.dialog_delete), findsOneWidget);
      await tester.tap(find.text('Files only'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.byKey(const ValueKey<String>('delete-confirm-archive-loading')),
        findsOneWidget,
      );
      await tester.tap(find.text('Delete files'));
      await tester.pump(const Duration(seconds: 1));
      expect(got, isNull);
      expect(find.text('Delete files'), findsOneWidget, reason: '框还开着');

      description.complete('archive-desc');
      await tester.pumpAndSettle();
      expect(find.text('archive-desc'), findsOneWidget);
      await tester.tap(find.text('Delete files'));
      await tester.pumpAndSettle();
      expect(got, isA<ArchiveFilesChoice>());
    });

    testWidgets('归档标记同步勾选：默认不勾（只在本机），勾了才带 syncMark；只在归档档出现', (
      WidgetTester tester,
    ) async {
      const DeleteArchiveOption withSync = DeleteArchiveOption(
        deleteLabel: 'Delete entry',
        archiveLabel: 'Files only',
        description: 'archive-desc',
        confirmLabel: 'Delete files',
        syncLabel: 'sync-mark',
        syncDescription: 'sync-desc',
      );
      for (final bool tick in <bool>[false, true]) {
        DeleteConfirmChoice? got;
        await open(
          tester,
          (DeleteConfirmChoice? c) => got = c,
          option: withSync,
        );
        expect(find.text('sync-mark'), findsNothing);
        await tester.tap(find.text('Files only'));
        await tester.pumpAndSettle();
        expect(find.text('sync-desc'), findsOneWidget);
        if (tick) {
          await tester.tap(find.text('sync-mark'));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text('Delete files'));
        await tester.pumpAndSettle();
        expect((got! as ArchiveFilesChoice).syncMark, tick);
      }
    });

    testWidgets('本机没有同步通道：不摆归档标记同步勾选', (WidgetTester tester) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      useTallView(tester);
      ArchiveFilesChoice? got;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (BuildContext ctx) => TextButton(
              onPressed: () async => got =
                  await showDeleteOrArchiveConfirm(
                        ctx,
                        title: 'title',
                        message: 'msg',
                        db: db,
                        archive: const DeleteArchiveOption(
                          deleteLabel: 'Delete entry',
                          archiveLabel: 'Files only',
                          description: 'archive-desc',
                          confirmLabel: 'Delete files',
                          syncLabel: 'sync-mark',
                        ),
                      )
                      as ArchiveFilesChoice?,
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Files only'));
      await tester.pumpAndSettle();
      expect(find.text('sync-mark'), findsNothing);
      await tester.tap(find.text('Delete files'));
      await tester.pumpAndSettle();
      expect(got!.syncMark, isFalse);
    });

    testWidgets('archive 为 null：没有分段，与 showDeleteScopeConfirm 同一个框', (
      WidgetTester tester,
    ) async {
      DeleteConfirmChoice? got;
      await open(tester, (DeleteConfirmChoice? c) => got = c, option: null);
      expect(find.text('Files only'), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('delete-confirm-mode')),
        findsNothing,
      );
      await tester.tap(find.text(t.dialog_delete));
      await tester.pumpAndSettle();
      expect(got, isA<DeleteEntriesChoice>());
    });
  });

  group('showDeleteScopeConfirm', () {
    testWidgets('没给 localFilesSubtitle → 不渲染勾选框，决定恒不删文件', (
      WidgetTester tester,
    ) async {
      DeleteDecision? got;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (BuildContext ctx) => TextButton(
              onPressed: () async {
                got = await showDeleteScopeConfirm(
                  ctx,
                  title: t.video_delete_title,
                  message: 'msg',
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text(t.delete_local_files), findsNothing);
      await tester.tap(find.text(t.dialog_delete));
      await tester.pumpAndSettle();
      expect(got, const DeleteDecision(scope: DeleteScope.keepLocalOnly));
    });

    // BUG-3028：M3E 分组勾选卡把正文撑高后，外框整体滚动会把底部「删除」推出
    // 0.74 高度的面板（800x600 下落在面板外、点上去打在遮罩上直接关框）。动作区
    // 必须钉在面板内，只让正文滚。
    testWidgets('BUG-3028 800x600 勾选项全开时「删除」仍钉在面板内、不滚就点得到', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 600);
      addTearDown(tester.view.reset);
      DeleteDecision? got;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (BuildContext ctx) => TextButton(
              onPressed: () async {
                got = await showDeleteScopeConfirm(
                  ctx,
                  title: t.video_delete_title,
                  message: 'msg',
                  localFilesSubtitle: t.delete_local_files_video_desc,
                  statisticsSubtitle: t.delete_statistics_video_desc,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final Finder delete = find.text(t.dialog_delete);
      expect(
        delete.hitTestable(),
        findsOneWidget,
        reason: '「删除」不能落在面板外或被正文滚动挤出可视区',
      );
      final Rect panel = tester.getRect(
        find.ancestor(of: delete, matching: find.byType(Material)).last,
      );
      expect(panel.contains(tester.getCenter(delete)), isTrue);
      await tester.tap(delete);
      await tester.pumpAndSettle();
      expect(got, isNotNull, reason: '点中的是「删除」而不是遮罩');
      expect(got!.deleteLocalFiles, isFalse);
    });

    testWidgets('给了副标题 → 默认不勾；勾了才 deleteLocalFiles=true', (
      WidgetTester tester,
    ) async {
      useTallView(tester);
      DeleteDecision? got;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (BuildContext ctx) => TextButton(
              onPressed: () async {
                got = await showDeleteScopeConfirm(
                  ctx,
                  title: t.video_delete_title,
                  message: 'msg',
                  localFilesSubtitle: t.delete_local_files_video_desc,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text(t.delete_local_files), findsOneWidget);
      expect(
        find.text(t.delete_local_files_video_desc),
        findsOneWidget,
        reason: '视频入口用带「下载任务一并清除」的说明',
      );

      // 不勾直接删 → false。
      await tester.tap(find.text(t.dialog_delete));
      await tester.pumpAndSettle();
      expect(got!.deleteLocalFiles, isFalse);

      // 勾了再删 → true。
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.delete_local_files));
      await tester.pump();
      await tester.tap(find.text(t.dialog_delete));
      await tester.pumpAndSettle();
      expect(got!.deleteLocalFiles, isTrue);
      expect(
        got!.scope,
        DeleteScope.keepLocalOnly,
        reason: '两个勾选框正交：删文件不代表同步删除',
      );
    });

    testWidgets('没给 statisticsSubtitle → 不渲染统计勾选框，决定恒不删统计', (
      WidgetTester tester,
    ) async {
      useTallView(tester);
      DeleteDecision? got;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (BuildContext ctx) => TextButton(
              onPressed: () async {
                got = await showDeleteScopeConfirm(
                  ctx,
                  title: t.video_delete_title,
                  message: 'msg',
                  localFilesSubtitle: t.delete_local_files_video_desc,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text(t.delete_statistics), findsNothing);
      await tester.tap(find.text(t.dialog_delete));
      await tester.pumpAndSettle();
      expect(got!.deleteStatistics, isFalse);
    });

    testWidgets('给了 statisticsSubtitle → 默认不勾；勾了才 deleteStatistics=true', (
      WidgetTester tester,
    ) async {
      useTallView(tester);
      DeleteDecision? got;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (BuildContext ctx) => TextButton(
              onPressed: () async {
                got = await showDeleteScopeConfirm(
                  ctx,
                  title: t.video_delete_title,
                  message: 'msg',
                  statisticsSubtitle: t.delete_statistics_video_desc,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text(t.delete_statistics), findsOneWidget);
      expect(find.text(t.delete_statistics_video_desc), findsOneWidget);

      // 不勾直接删 → false（默认站在「保留统计」那一侧）。
      await tester.tap(find.text(t.dialog_delete));
      await tester.pumpAndSettle();
      expect(got!.deleteStatistics, isFalse);

      // 勾了再删 → true，且与另外两维正交。
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.delete_statistics));
      await tester.pump();
      await tester.tap(find.text(t.dialog_delete));
      await tester.pumpAndSettle();
      expect(got!.deleteStatistics, isTrue);
      expect(got!.deleteLocalFiles, isFalse);
      expect(got!.scope, DeleteScope.keepLocalOnly);
    });

    testWidgets('沿用上次勾选：本地文件重开仍勾，统计勾过一次后重开仍是未勾', (WidgetTester tester) async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      // 三个勾选行 + 正文在 800x600 默认测试窗口里会把确认按钮挤出可视区。
      tester.view.physicalSize = const Size(1200, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      DeleteDecision? got;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (BuildContext ctx) => TextButton(
              onPressed: () async {
                got = await showDeleteScopeConfirm(
                  ctx,
                  title: t.video_delete_title,
                  message: 'msg',
                  db: db,
                  localFilesSubtitle: t.delete_local_files_video_desc,
                  statisticsSubtitle: t.delete_statistics_video_desc,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );

      // 第一次：两个都勾上（没有「记住」开关，确认即记住）。
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.delete_local_files));
      await tester.pump();
      await tester.tap(find.text(t.delete_statistics));
      await tester.pump();
      await tester.tap(find.text(t.dialog_delete));
      await tester.pumpAndSettle();
      expect(got!.deleteLocalFiles, isTrue);
      expect(got!.deleteStatistics, isTrue);

      // 第二次重开：本地文件按记忆恢复成勾选，统计仍从未勾开始。
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.dialog_delete));
      await tester.pumpAndSettle();
      expect(got!.deleteLocalFiles, isTrue, reason: '本地文件那一项是被记住的');
      expect(
        got!.deleteStatistics,
        isFalse,
        reason: '统计删除按身份立碑、其他设备也跟着删，不该因为上次勾过就默认勾上',
      );
    });
  });

  group('ReaderHistoryDeleteDialog', () {
    testWidgets('上次的两项作为默认值，确认后回写本次状态', (WidgetTester tester) async {
      useTallView(tester);
      DeleteDecision? got;
      DeletePromptRememberedChoices? persisted;
      await tester.pumpWidget(
        app(
          ReaderHistoryDeleteDialog(
            title: t.epub_delete_title,
            message: 'msg',
            localFilesSubtitle: t.delete_local_files_audio_desc,
            rememberedChoices: const DeletePromptRememberedChoices(
              syncEverywhere: true,
              deleteLocalFiles: true,
            ),
            onPersistChoices: (DeletePromptRememberedChoices choices) async {
              persisted = choices;
            },
            onConfirm: (DeleteDecision d) => got = d,
          ),
        ),
      );

      expect(
        find.byType(FushiCheckbox),
        findsNWidgets(2),
        reason: '只剩同步删除、本地文件两个勾选框，不再有「记住这些选择」',
      );
      expect(
        find.byWidgetPredicate(
          (Widget w) => w is FushiCheckbox && w.value == true,
        ),
        findsNWidgets(2),
        reason: '同步删除、本地文件都应从上次状态恢复为勾选',
      );
      // 取消一项再确认：写回的是本次状态，而不是加载来的旧值。
      await tester.tap(find.text(t.delete_local_files));
      await tester.pump();
      await tester.tap(find.text(t.dialog_delete));
      await tester.pumpAndSettle();
      // 勾了「从所有设备删除」→ 先过二次确认（反馈 _I3CLNpGmv）。
      await tester.tap(
        find.byKey(const ValueKey<String>('delete_sync_everywhere_confirm_ok')),
      );
      await tester.pumpAndSettle();

      expect(got!.scope, DeleteScope.syncEverywhere);
      expect(got!.deleteLocalFiles, isFalse);
      expect(persisted!.syncEverywhere, isTrue);
      expect(persisted!.deleteLocalFiles, isFalse);
    });

    testWidgets('没有上次状态时两项默认未勾，确认后照样记住', (WidgetTester tester) async {
      useTallView(tester);
      DeletePromptRememberedChoices? persisted;
      await tester.pumpWidget(
        app(
          ReaderHistoryDeleteDialog(
            title: t.epub_delete_title,
            message: 'msg',
            localFilesSubtitle: t.delete_local_files_audio_desc,
            onPersistChoices: (DeletePromptRememberedChoices choices) async {
              persisted = choices;
            },
            onConfirm: (_) {},
          ),
        ),
      );

      expect(
        find.byWidgetPredicate(
          (Widget w) => w is FushiCheckbox && w.value == true,
        ),
        findsNothing,
      );
      await tester.tap(find.text(t.delete_scope_sync_everywhere));
      await tester.pump();
      await tester.tap(find.text(t.dialog_delete));
      await tester.pumpAndSettle();
      // 勾了「从所有设备删除」→ 先过二次确认（反馈 _I3CLNpGmv）。
      await tester.tap(
        find.byKey(const ValueKey<String>('delete_sync_everywhere_confirm_ok')),
      );
      await tester.pumpAndSettle();

      expect(persisted!.syncEverywhere, isTrue);
      expect(persisted!.deleteLocalFiles, isFalse);
    });

    testWidgets('勾选后披露只承诺删音频，书与字幕原件仍在「会保留」里', (WidgetTester tester) async {
      // 披露 + 两个勾选行比默认 800×600 视口高，按钮会被挤到屏幕外；这条测的是
      // 披露语义，不是紧凑布局（那由 reader_history_delete_dialog_test 守）。
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 1400);
      addTearDown(tester.view.reset);
      DeleteDecision? got;
      await tester.pumpWidget(
        app(
          ReaderHistoryDeleteDialog(
            title: t.epub_delete_title,
            message: 'msg',
            localFilesSubtitle: t.delete_local_files_audio_desc,
            disclosure: buildDeletionDisclosure(
              target: DeletionDisclosureTarget.shelfBook,
            ),
            onConfirm: (DeleteDecision d) => got = d,
          ),
        ),
      );

      DeletionDisclosure shown() => tester
          .widget<DeletionDisclosureView>(find.byType(DeletionDisclosureView))
          .disclosure;
      expect(shown().willKeep, contains(t.delete_disclosure_source_kept));
      expect(
        shown().willDelete,
        isNot(contains(t.delete_disclosure_source_kept)),
      );

      await tester.tap(find.text(t.delete_local_files));
      await tester.pump();
      expect(
        shown().willDelete,
        contains(t.delete_disclosure_audio_source_files),
        reason: '勾选后加进「会被删除」的必须是只讲音频的那条',
      );
      expect(
        shown().willDelete,
        isNot(contains(t.delete_disclosure_source_kept)),
        reason: 'EPUB/PDF/字幕原件路径根本没入库，绝不能在破坏性确认框里承诺删它们',
      );
      expect(
        shown().willKeep,
        contains(t.delete_disclosure_book_source_kept),
        reason: '「会保留」那条要收窄成「书籍与字幕原件」，而不是整条消失',
      );
      expect(
        shown().willKeep,
        isNot(contains(t.delete_disclosure_source_kept)),
      );

      await tester.tap(find.text(t.dialog_delete));
      await tester.pump();
      expect(got!.deleteLocalFiles, isTrue);
    });

    testWidgets('没给 localFilesSubtitle → 无勾选框', (WidgetTester tester) async {
      await tester.pumpWidget(
        app(
          ReaderHistoryDeleteDialog(
            title: t.epub_delete_title,
            message: 'msg',
            onConfirm: (_) {},
          ),
        ),
      );
      expect(find.text(t.delete_local_files), findsNothing);
    });
  });

  group('DeletionDisclosure.withLocalFilesDeleted', () {
    test('有声书目标：原件条目从保留挪到删除（同一句措辞，本来就只讲音频）', () {
      final DeletionDisclosure audiobook = buildDeletionDisclosure(
        target: DeletionDisclosureTarget.attachedAudiobook,
      );
      final DeletionDisclosure moved = audiobook.withLocalFilesDeleted();
      expect(
        moved.willDelete,
        contains(t.delete_disclosure_audio_source_files),
      );
      expect(moved.willKeep, <String>[t.delete_disclosure_audiobook_book_kept]);
    });

    test('结果保留 localFiles 字段（早先版本在这里静默丢掉它）', () {
      final DeletionDisclosure moved = buildDeletionDisclosure(
        target: DeletionDisclosureTarget.shelfBook,
      ).withLocalFilesDeleted();
      expect(moved.localFiles, isNotNull);
    });

    test('幂等：反复应用不会把删除条目叠加两次', () {
      final DeletionDisclosure once = buildDeletionDisclosure(
        target: DeletionDisclosureTarget.shelfBook,
      ).withLocalFilesDeleted();
      final DeletionDisclosure twice = once.withLocalFilesDeleted();
      expect(twice.willDelete, once.willDelete);
      expect(twice.willKeep, once.willKeep);
    });

    test('没有可删原件的披露原样返回', () {
      const DeletionDisclosure plain = DeletionDisclosure(
        willDelete: <String>['a'],
        willKeep: <String>['b'],
      );
      expect(identical(plain.withLocalFilesDeleted(), plain), isTrue);
    });
  });

  group('DeletePromptPreferenceStore', () {
    test('组合值原子往返，后写整体覆盖前写', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final DeletePromptPreferenceStore store = DeletePromptPreferenceStore(db);

      expect(await store.load(), isNull);
      await store.write(
        const DeletePromptRememberedChoices(
          syncEverywhere: true,
          deleteLocalFiles: false,
        ),
      );
      final DeletePromptRememberedChoices? loaded = await store.load();
      expect(loaded!.syncEverywhere, isTrue);
      expect(loaded.deleteLocalFiles, isFalse);

      await store.write(
        const DeletePromptRememberedChoices(
          syncEverywhere: false,
          deleteLocalFiles: true,
        ),
      );
      final DeletePromptRememberedChoices? overwritten = await store.load();
      expect(overwritten!.syncEverywhere, isFalse);
      expect(overwritten.deleteLocalFiles, isTrue);
    });

    test('损坏或未知版本偏好不会把破坏性选项误判为 true', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final DeletePromptPreferenceStore store = DeletePromptPreferenceStore(db);

      await db.setPref(DeletePromptPreferenceStore.prefKey, '{bad json');
      expect(await store.load(), isNull);
      await db.setPref(
        DeletePromptPreferenceStore.prefKey,
        '{"version":2,"syncEverywhere":true,"deleteLocalFiles":true}',
      );
      expect(await store.load(), isNull);
    });
  });
}
