import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/pages/implementations/stat_manual_entry_dialog.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/stats/study_sessions.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/pump_real_until.dart';

/// 反馈 9NDvo0LHas：补记弹窗端到端（真内存库）。M3E 与 Apple 两套设计系统各走一遍
/// 「填表 → 保存 → 撤销」，重叠提示与同作品拒绝各一条。
Finder _k(String key) => find.byKey(ValueKey<String>(key));

void main() {
  late FushiDatabase db;
  late int reloads;
  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    reloads = 0;
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'k1',
        title: 'Library Book',
        epubPath: '/x/k1.epub',
        extractDir: rootRegistry.toStored('/x/k1'),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 0,
      ),
    );
  });
  tearDown(() => db.close());

  /// 等 [done] 成立（库读写走真异步），再把弹窗 / 提示条的动画放完。
  Future<void> until(
    WidgetTester tester,
    String what,
    bool Function() done,
  ) async {
    // pumpStep：弹窗关闭动画走 fake 时钟，不推进就永远不离屏。
    await pumpRealUntil(
      tester,
      done,
      what: what,
      pumpStep: const Duration(milliseconds: 50),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  bool shows(Finder f) => f.evaluate().isNotEmpty;
  bool closed() => !shows(_k('stat-manual-entry-save'));

  /// 点开弹窗，等库内候选列出来（标题框为空时列最前几条）。
  Future<void> openDialog(WidgetTester tester) async {
    await tester.tap(find.text('open'));
    await until(tester, '库内候选', () => shows(_k('stat-manual-entry-work-k1')));
  }

  Future<void> open(WidgetTester tester, {bool apple = false}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          theme: ThemeData(
            extensions: <ThemeExtension<dynamic>>[
              FushiGlassTheme(FushiGlassMaterial.off, glassDesign: apple),
            ],
          ),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => TextButton(
                onPressed: () => unawaited(
                  addManualStudyEntry(
                    context,
                    db: db,
                    visibility: MediaVisibility.all,
                    mediaKind: kActivityMediaBook,
                    onChanged: () async => reloads++,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await openDialog(tester);
    await tester.enterText(_k('stat-manual-entry-date'), '2026-01-02');
    await tester.enterText(_k('stat-manual-entry-start'), '9:15');
  }

  Future<void> submit(
    WidgetTester tester,
    String what,
    bool Function() done,
  ) async {
    await tester.tap(_k('stat-manual-entry-save'));
    await until(tester, what, done);
  }

  Future<List<StudySession>> sessions(WidgetTester tester) async =>
      (await tester.runAsync(
        () async => (await loadStatFacts(db, activityLimit: 0)).sessions,
      ))!;

  for (final bool apple in <bool>[false, true]) {
    testWidgets('${apple ? 'Apple' : 'M3E'}：选库内书 → 保存 → 撤销', (
      WidgetTester tester,
    ) async {
      await open(tester, apple: apple);
      await tester.ensureVisible(_k('stat-manual-entry-work-k1'));
      await tester.tap(_k('stat-manual-entry-work-k1'));
      await tester.pumpAndSettle();
      expect(find.text(t.stat_manual_entry_in_library), findsOneWidget);
      await tester.enterText(_k('stat-manual-entry-minutes'), '20');
      await tester.enterText(_k('stat-manual-entry-chars'), '900');
      await submit(tester, '写完就关并重聚合', () => closed() && reloads == 1);

      final StudySession s = (await sessions(tester)).single;
      expect((s.mediaKey, s.format), ('k1', 'epub'));
      expect((s.durationMs, s.chars), (20 * 60000, 900));
      expect(s.startAt, DateTime(2026, 1, 2, 9, 15).millisecondsSinceEpoch);
      expect(s.isManual, isTrue);

      await tester.tap(find.text(t.undo));
      await until(tester, '撤销后重聚合', () => reloads == 2);
      expect(await sessions(tester), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle(const Duration(seconds: 7));
    });
  }

  testWidgets('手打与库内同名的标题就是那本书；同作品同时段被拒', (WidgetTester tester) async {
    await open(tester);
    await tester.enterText(_k('stat-manual-entry-title'), 'Library Book');
    await submit(tester, '写完关闭', closed);
    expect((await sessions(tester)).single.mediaKey, 'k1');

    await openDialog(tester);
    await tester.enterText(_k('stat-manual-entry-title'), 'Library Book');
    await tester.enterText(_k('stat-manual-entry-date'), '2026-01-02');
    await tester.enterText(_k('stat-manual-entry-start'), '09:30');
    await submit(
      tester,
      '同作品重叠提示',
      () => shows(_k('stat-manual-entry-duplicate')),
    );
    expect(find.text(t.stat_manual_entry_add_anyway), findsNothing);
    expect(await sessions(tester), hasLength(1));
    await tester.pumpAndSettle(const Duration(seconds: 7));
  });

  testWidgets('别的作品占着时段：提示后才能「仍要补记」，改动表单后要重新检查', (WidgetTester tester) async {
    await open(tester);
    await tester.enterText(_k('stat-manual-entry-title'), 'Paper A');
    await submit(tester, '写完关闭', closed);
    await openDialog(tester);
    await tester.enterText(_k('stat-manual-entry-title'), 'Paper B');
    await tester.enterText(_k('stat-manual-entry-date'), '2026-01-02');
    await tester.enterText(_k('stat-manual-entry-start'), '09:30');
    await submit(tester, '重叠提示', () => shows(_k('stat-manual-entry-overlap')));
    expect(find.textContaining('Paper A'), findsOneWidget);
    expect(await sessions(tester), hasLength(1), reason: '提示时什么都没写');

    await tester.enterText(_k('stat-manual-entry-start'), '09:31');
    await tester.pumpAndSettle();
    expect(_k('stat-manual-entry-overlap'), findsNothing);
    expect(find.text(t.stat_manual_entry_add_anyway), findsNothing);
    await submit(
      tester,
      '再次提示重叠',
      () => shows(find.text(t.stat_manual_entry_add_anyway)),
    );
    await submit(tester, '写完关闭', closed);
    expect(await sessions(tester), hasLength(2));
    await tester.pumpAndSettle(const Duration(seconds: 7));
  });

  testWidgets('空标题 / 结束在未来：不写，并说明原因', (WidgetTester tester) async {
    await open(tester);
    await submit(
      tester,
      '缺标题提示',
      () => shows(find.text(t.stat_manual_entry_title_missing)),
    );
    await tester.enterText(_k('stat-manual-entry-title'), 'Paper');
    await tester.enterText(_k('stat-manual-entry-date'), '2999-01-01');
    await tester.pumpAndSettle();
    expect(find.text(t.stat_manual_entry_future), findsOneWidget);
    await tester.tap(_k('stat-manual-entry-save'));
    await tester.pumpAndSettle();
    expect(await sessions(tester), isEmpty);
  });
}
