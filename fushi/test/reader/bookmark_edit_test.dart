import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/reader_quick_settings_sheet.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_bookmarks.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/reader/bookmark_edit_dialog.dart';
import 'package:fushi/src/reader/reader_bookmark_logic.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';

/// 反馈 8li6TW_S6h：阅读器书签可编辑标题与备注，不改定位锚点，与正文批注分开。
ThemeData _appleTheme() => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
  textTheme: Typography.material2021().black,
  glass: FushiGlassMaterial.minimal,
  glassDesign: true,
).copyWith(platform: TargetPlatform.windows);

Finder get _title => find.byKey(const ValueKey<String>('bookmark_edit_title'));
Finder get _note => find.byKey(const ValueKey<String>('bookmark_edit_note'));

Bookmark _bookmark({
  int id = 1,
  String label = '第二章',
  String? customTitle,
  String? note,
}) => Bookmark(
  id: id,
  sectionIndex: 1,
  normCharOffset: 1000,
  label: label,
  createdAt: DateTime(2026, 12, 22, 9, id),
  charOffset: 512,
  customTitle: customTitle,
  note: note,
);

Bookmark _applied(Bookmark b, BookmarkTextEdit edit) => _bookmark(
  id: b.id!,
  label: b.label,
  customTitle: edit.customTitle,
  note: edit.note,
);

AppModel _testAppModel() {
  final FushiDatabase db = FushiDatabase.forTesting(
    DatabaseConnection(NativeDatabase.memory()),
  );
  final ThemeNotifier themeNotifier = ThemeNotifier(db, () => const TextTheme())
    ..loadFromPrefsSnapshot(<String, String>{
      'design_system': PrefCodec.encode('material'),
    });
  addTearDown(() async {
    themeNotifier.dispose();
    await db.close();
  });
  return AppModel(testPlatformServices())..themeNotifier = themeNotifier;
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  for (final bool apple in <bool>[false, true]) {
    final String design = apple ? 'apple' : 'md3';

    Future<List<BookmarkTextEdit?>> openDialog(
      WidgetTester tester,
      Bookmark bookmark,
    ) async {
      final List<BookmarkTextEdit?> results = <BookmarkTextEdit?>[];
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            theme: apple ? _appleTheme() : null,
            home: Scaffold(
              body: Builder(
                builder: (BuildContext context) {
                  expect(isGlassDesign(context), apple);
                  return GestureDetector(
                    onTap: () async => results.add(
                      await showBookmarkEditDialog(
                        context: context,
                        bookmark: bookmark,
                        autoTitle: 'Chapter 2',
                      ),
                    ),
                    child: const Text('open'),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text(t.reader_bookmark_note_field), findsWidgets);
      return results;
    }

    testWidgets('$design 编辑框：没改标题不冻结自动标题，备注原样交回', (WidgetTester tester) async {
      final List<BookmarkTextEdit?> results = await openDialog(
        tester,
        _bookmark(),
      );
      expect(find.text('Chapter 2'), findsWidgets, reason: '标题框先填自动标题');
      await tester.enterText(_note, ' line 1\nline 2 ');
      await tester.tap(find.text(t.dialog_save));
      await tester.pumpAndSettle();
      expect(results, <BookmarkTextEdit?>[
        (customTitle: null, note: 'line 1\nline 2'),
      ]);
    });

    testWidgets('$design 编辑框：改标题、清备注；取消不交回内容', (WidgetTester tester) async {
      final List<BookmarkTextEdit?> results = await openDialog(
        tester,
        _bookmark(customTitle: 'Old', note: 'n'),
      );
      await tester.enterText(_title, 'New');
      await tester.enterText(_note, '');
      await tester.tap(find.text(t.dialog_save));
      await tester.pumpAndSettle();
      expect(results.single, (customTitle: 'New', note: null));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.dialog_cancel));
      await tester.pumpAndSettle();
      expect(results.last, isNull);
    });

    testWidgets('$design 漫画书签面板：编辑后标题 / 备注上屏，自动标题移到副标题', (
      WidgetTester tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Bookmark current = _bookmark(label: 'Page 2');
      int selected = 0;
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            theme: apple ? _appleTheme() : null,
            home: Scaffold(
              body: Builder(
                builder: (BuildContext context) => MangaBookmarkPane(
                  actions: MangaBookmarkPaneActions(
                    load: () async => <Bookmark>[current],
                    onScreen: (_) => null,
                    toggleCurrent: (_) async {},
                    onDelete: (_) async {},
                    onEdit: (Bookmark b) async {
                      final BookmarkTextEdit? edit =
                          await showBookmarkEditDialog(
                            context: context,
                            bookmark: b,
                            autoTitle: mangaBookmarkTitle(b),
                          );
                      if (edit != null) current = _applied(b, edit);
                    },
                    titleOf: mangaBookmarkTitle,
                    thumbnailOf: (_) => null,
                  ),
                  onSelect: (_) => selected++,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Apple 分支的按钮不画 Material Tooltip，按共用按钮组件的 tooltip 参数找。
      await tester.tap(
        find.byWidgetPredicate(
          (Widget w) =>
              w is FushiIconButtonControl &&
              w.tooltip == t.reader_bookmark_edit,
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(_title, 'Best panel');
      await tester.enterText(_note, 'look at the hands');
      await tester.tap(find.text(t.dialog_save));
      await tester.pumpAndSettle();
      expect(find.text('Best panel'), findsOneWidget);
      expect(
        find.textContaining(RegExp(r'^Page 2 · .*\nlook at the hands$')),
        findsOneWidget,
      );
      expect(selected, 0, reason: '编辑不触发跳转');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('小说书签列表：可编辑、批注行没有编辑键、带备注的删除先确认', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final List<(int, BookmarkTextEdit)> edits = <(int, BookmarkTextEdit)>[];
    final List<int> deleted = <int>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => _testAppModel()),
        ],
        child: TranslationProvider(
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (BuildContext context, WidgetRef ref, _) =>
                    ReaderQuickSettingsSheet(
                      controller: null,
                      toc: const [],
                      readerProgress: const (1, 2),
                      onJumpSection: (_, __) async {},
                      onExitReader: () {},
                      ref: ref,
                      isFushiReader: true,
                      presentation:
                          ReaderQuickSettingsPresentation.sideSheetNavigation,
                      openBookmarks: true,
                      bookmarks: <Bookmark>[
                        _bookmark(),
                        _bookmark(
                          id: 2,
                          label: readerAnnotationLabel('my note', 'excerpt'),
                        ),
                      ],
                      onAddBookmark: () async => null,
                      onDeleteBookmark: (Bookmark b) async =>
                          deleted.add(b.id!),
                      onEditBookmark:
                          (Bookmark b, BookmarkTextEdit edit) async {
                            edits.add((b.id!, edit));
                            return _applied(b, edit);
                          },
                      bookmarkChapterLabel: (_) => 'Chapter 2',
                    ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('my note'), findsOneWidget);
    expect(
      find.byTooltip(t.reader_bookmark_edit),
      findsOneWidget,
      reason: '两行里只有普通书签可编辑，正文批注没有这个键',
    );

    await tester.tap(find.byTooltip(t.reader_bookmark_edit));
    await tester.pumpAndSettle();
    await tester.enterText(_title, 'Best scene');
    await tester.enterText(_note, 'foreshadowing');
    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();
    expect(edits, <(int, BookmarkTextEdit)>[
      (1, (customTitle: 'Best scene', note: 'foreshadowing')),
    ]);
    expect(find.text('Best scene'), findsOneWidget);
    expect(find.text('foreshadowing'), findsOneWidget);
    expect(find.textContaining('Chapter 2 · '), findsOneWidget);

    // 新的在上：第 0 行是批注（id 2），第 1 行是改过的书签（id 1）。
    final Finder deleteEdited = find.byTooltip(t.reader_bookmark_delete).at(1);
    await tester.tap(deleteEdited);
    await tester.pumpAndSettle();
    expect(find.text(t.reader_bookmark_note_delete_message), findsOneWidget);
    // 点面板外面 = 取消。
    await tester.tapAt(const Offset(1, 1));
    await tester.pumpAndSettle();
    expect(deleted, isEmpty);
    await tester.tap(deleteEdited);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dialog_delete));
    await tester.pumpAndSettle();
    expect(deleted, <int>[1]);
    expect(find.text('Best scene'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
