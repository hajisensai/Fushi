import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart'
    show debugRealDirectoryPathOverride;
import 'package:fushi/src/media/sources/reader_fushi_source.dart'
    show ReaderFushiSource;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/external_reader_import_page.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show ReaderFushiPage;
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/sync/external_reader_import/external_reader_backup.dart';
import 'package:fushi/src/sync/external_reader_import/external_reader_backup_scan.dart';
import 'package:fushi/src/sync/external_reader_import/hoshi_position_mapping.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:fushi_engine/sync/ttu_models.dart' show TtuStatistics;
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

import 'helpers/focus_driver.dart';
import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// 「第三方导入」ッツ（ttu）Ebook Reader 导出真 app 端到端：真库、真 EpubImporter、
/// 真页面、真阅读器。
///
/// 输入是 ッツ「Export」出来的 `ttu-reader-export-*.zip`（含用户的书，不入库）。期望值
/// 直接从导出里读（扫描器本身由单测对合成导出覆盖）。导出里至少要有一本书签落在
/// 中间章（不是第 0 章、也不是末章）的书，阅读器验收用它：
///   .\tool\run_windows_itest.ps1 integration_test/ttu_import_e2e_itest.dart `
///     -DartDefine @('FUSHI_TTU_SAMPLE=C:/.../ttu-reader-export.zip')
///
/// 流程：zip 导入（文件按钮）→ 逐本核对书 / 位置 / 读完 / 统计 → 把同一份导出解压成
/// 文件夹再导入（文件夹按钮）→ 数字不变 → 那本书在 paginated / continuous / vn 三种
/// 视图下各打开一次，正文落在导入的那一章。
///
/// 系统文件 / 目录选择器是原生窗口、不在焦点树里，只有它们经
/// [ExternalReaderImportPage.debugPickBackupPath] / [debugRealDirectoryPathOverride]
/// 替换；其余全部焦点驱动（Tab → Enter），不做坐标点击。
const Key _kContentReadyKey = ValueKey<String>('fushi_content_ready');

const List<ReaderViewMode> _kViewModes = <ReaderViewMode>[
  ReaderViewMode.paginated,
  ReaderViewMode.continuous,
  ReaderViewMode.vn,
];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('ッツ 导出：zip / 文件夹导入书 / 进度 / 读完 / 统计 → 三种视图按导入位置打开', (
    WidgetTester tester,
  ) async {
    const String samplePath = String.fromEnvironment('FUSHI_TTU_SAMPLE');
    expect(samplePath, isNotEmpty, reason: '需要 --dart-define FUSHI_TTU_SAMPLE');
    expect(File(samplePath).existsSync(), isTrue, reason: samplePath);

    final ExternalReaderBackup backup = await scanExternalReaderBackup(
      samplePath,
    );
    expect(backup.kind, ExternalReaderBackupKind.ttu);
    final List<ExternalReaderBook> withBook = <ExternalReaderBook>[
      for (final ExternalReaderBook b in backup.books)
        if (b.content != null) b,
    ];
    expect(withBook, isNotEmpty, reason: '导出里应有 bookdata');
    final Directory unpacked = Directory.systemTemp.createTempSync('ttu_e2e_');
    _unzip(samplePath, unpacked);

    await launchFushiTestApp();
    expect(await waitForHome(tester), isTrue, reason: '主页应在 90s 内出现');
    await tester.pump(const Duration(seconds: 2));
    final AppModel appModel = await enableFocusNavigation(tester);
    final FushiDatabase db = appModel.database;
    final FocusDriver driver = FocusDriver(tester);
    expect(
      await db.getEpubBookMetas(),
      isEmpty,
      reason:
          'needs an empty library: pass a new -RunId (the runner keeps app data per run id)',
    );
    final ReaderFushiSource source = ReaderFushiSource.instance;
    final ReaderViewMode baseViewMode = source.readerViewMode;

    ExternalReaderImportPage.debugPickBackupPath = () async => samplePath;
    debugRealDirectoryPathOverride = unpacked.path;
    try {
      appModel.navigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (BuildContext _) =>
              ExternalReaderImportPage(appModel: appModel),
        ),
      );
      await _pumpFor(tester, const Duration(seconds: 2));
      expect(
        (await captureFlutterFrame(tester, 'ttu-01-page')).nonBlank,
        isTrue,
      );

      // ── 第一次导入：zip ─────────────────────────────────────────
      await _activateButton(tester, driver, t.external_import_file_pick);
      expect(
        await _waitFor(tester, find.text(t.external_import_run_start)),
        isTrue,
        reason: '扫描完应出现预览与「开始导入」',
      );
      expect(
        find.textContaining(
          t.external_import_summary_rebuilt(count: withBook.length),
        ),
        findsOneWidget,
        reason: '预览应说明这些书是从 ッツ 数据重建的',
      );
      debugPrint('[ttu-e2e] preview: ${_visibleTexts(tester).join(' | ')}');
      await captureFlutterFrame(tester, 'ttu-02-preview');

      final Stopwatch importClock = Stopwatch()..start();
      await _activateButton(tester, driver, t.external_import_run_start);
      expect(
        await _waitFor(
          tester,
          find.text(t.external_import_result_done),
          timeout: const Duration(minutes: 10),
        ),
        isTrue,
        reason: '导入应在 10 分钟内完成',
      );
      debugPrint(
        '[ttu-e2e] import took ${importClock.elapsed.inSeconds}s; report: '
        '${_visibleTexts(tester).join(' | ')}',
      );
      expect(
        find.text(
          t.external_import_result_finished(
            count: withBook
                .where((ExternalReaderBook b) => b.completedAt != null)
                .length,
          ),
        ),
        findsOneWidget,
        reason: 'the report should say how many books were marked finished',
      );
      await captureFlutterFrame(tester, 'ttu-03-report');

      // ── 逐本核对：进库、读完、统计总量、位置 ────────────────────────
      Future<int> chars(String key) async {
        final List<StudySegmentRow> rows = await db.getStudySegmentsForMedia(
          mediaKind: kActivityMediaBook,
          mediaKey: key,
        );
        return rows.fold<int>(0, (int a, StudySegmentRow r) => a + r.chars);
      }

      final Map<String, int> firstChars = <String, int>{};
      final List<String> problems = <String>[];
      String? readerKey;
      String? readerUid;
      int readerSection = -1;
      String? readerFile;
      for (final ExternalReaderBook book in backup.books) {
        final String key = sanitizeTtuFilename(book.title);
        final int got = await chars(key);
        firstChars[key] = got;
        final int want = book.dailyRecords.fold<int>(
          0,
          (int a, TtuStatistics r) => a + r.charactersRead,
        );
        if (got != want) problems.add('${book.title}: stats $got != $want');
        if (book.content == null) continue;
        final EpubBookRow? row = await db.getEpubBook(key);
        if (row == null) {
          problems.add('${book.title}: not in library');
          continue;
        }
        // completedAt is a drift DateTime column: whole seconds.
        if (book.completedAt != null &&
            (row.completedAt?.millisecondsSinceEpoch ?? 0) ~/ 1000 !=
                book.completedAt! ~/ 1000) {
          problems.add(
            '${book.title}: completedAt ${row.completedAt} != '
            '${DateTime.fromMillisecondsSinceEpoch(book.completedAt!)}',
          );
        }
        final List<FushiChapterRef> chapters = parseFushiChapterRefs(
          row.chaptersJson,
        );
        final ReaderPositionRow? pos = await db.getReaderPosition(row.uid);
        if (book.bookmark == null) continue;
        if (pos == null) {
          problems.add('${book.title}: no position');
          continue;
        }
        debugPrint(
          '[ttu-e2e] chars=$got sec=${pos.sectionIndex}/${chapters.length} '
          'norm=${pos.normCharOffset} explored='
          '${book.bookmark!.characterCount}/${book.bookInfo?.characterCount} '
          'completed=${row.completedAt} | ${book.title}',
        );
        if (readerKey == null &&
            pos.sectionIndex > 0 &&
            pos.sectionIndex < chapters.length - 1) {
          readerKey = key;
          readerUid = row.uid;
          readerSection = pos.sectionIndex;
          readerFile = p.posix.basename(chapters[pos.sectionIndex].href);
        }
      }
      debugPrint(
        '[ttu-e2e] problems=${problems.length} ${problems.join(' ; ')}',
      );
      expect(problems, isEmpty);
      expect((await db.getEpubBookMetas()).length, withBook.length);

      // ── 第二次导入：同一份导出解压成的文件夹，不应改变任何数字 ───────────
      await _activateButton(tester, driver, t.external_import_folder_pick);
      expect(
        await _waitFor(tester, find.text(t.external_import_run_start)),
        isTrue,
        reason: '文件夹扫描完应出现预览',
      );
      await _activateButton(tester, driver, t.external_import_run_start);
      expect(
        await _waitFor(
          tester,
          find.text(t.external_import_result_done),
          timeout: const Duration(minutes: 10),
        ),
        isTrue,
      );
      debugPrint('[ttu-e2e] report#2: ${_visibleTexts(tester).join(' | ')}');
      expect(
        find.textContaining(
          t.external_import_result_books(imported: 0, matched: withBook.length),
        ),
        findsOneWidget,
      );
      for (final MapEntry<String, int> e in firstChars.entries) {
        expect(await chars(e.key), e.value, reason: e.key);
      }
      expect((await db.getEpubBookMetas()).length, withBook.length);
      await captureFlutterFrame(tester, 'ttu-04-reimport-folder');

      appModel.navigatorKey.currentState!.pop();
      await _pumpFor(tester, const Duration(seconds: 1));

      // ── 阅读器在三种视图下都按导入的位置打开 ─────────────────────────
      expect(readerKey, isNotNull, reason: '导出里应有一本读到中间章的书');
      for (final ReaderViewMode mode in _kViewModes) {
        await source.setReaderViewMode(mode);
        await _pumpFor(tester, const Duration(milliseconds: 800));
        await openBookViaProductionPath(tester, readerKey!);
        expect(
          await _until(tester, _contentReady, polls: 240),
          isTrue,
          reason: '${mode.name}: 正文应就绪',
        );
        expect(
          await _until(
            tester,
            () => ReaderFushiPage.debugEvaluateJavascript != null,
            polls: 40,
          ),
          isTrue,
        );
        await _pumpFor(tester, const Duration(seconds: 4));
        await captureReaderWebView('ttu-05-reader-${mode.name}');
        final Map<String, dynamic> shown = await _js(_positionJs);
        debugPrint(
          '[ttu-e2e] ${mode.name}: imported section=$readerSection '
          'file=$readerFile; shown=${jsonEncode(shown)}',
        );
        expect(shown['file'], readerFile, reason: '${mode.name}: 应打开导入的那一章');
        await _closeReader(tester);
        final ReaderPositionRow after = (await db.getReaderPosition(
          readerUid!,
        ))!;
        // 恢复落空（回到第 0 章）时阅读器会把位置回写成开头。
        expect(after.sectionIndex, readerSection, reason: mode.name);
      }
    } finally {
      ExternalReaderImportPage.debugPickBackupPath = null;
      debugRealDirectoryPathOverride = null;
      if (find.byType(ReaderFushiPage).evaluate().isNotEmpty) {
        await _closeReader(tester);
      }
      await source.setReaderViewMode(baseViewMode);
      if (unpacked.existsSync()) unpacked.deleteSync(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 30)));
}

/// 正文第一处可见字符所在的章节文件（与 reader_view_modes_smoke_itest 同口径）。
const String _positionJs = r'''
(function () {
  var r = window.fushiReader;
  return JSON.stringify({
    file: (document.baseURI || '').split('/').pop(),
    firstChar: r ? r.getFirstVisibleCharOffset() : -1,
  });
})()
''';

void _unzip(String zipPath, Directory into) {
  final Archive archive = ZipDecoder().decodeBytes(
    File(zipPath).readAsBytesSync(),
  );
  for (final ArchiveFile f in archive.files) {
    if (!f.isFile) continue;
    final File out = File(p.join(into.path, p.normalize(f.name)));
    out.parent.createSync(recursive: true);
    out.writeAsBytesSync(f.content as List<int>);
  }
}

bool _contentReady() => find.byKey(_kContentReadyKey).evaluate().isNotEmpty;

Future<Map<String, dynamic>> _js(String source) async {
  final Future<dynamic> Function(String source)? run =
      ReaderFushiPage.debugEvaluateJavascript;
  if (run == null) return <String, dynamic>{'error': 'no JS hook'};
  final Object? raw = await run(source);
  if (raw is Map) return Map<String, dynamic>.from(raw);
  final Object? decoded = jsonDecode(raw?.toString() ?? 'null');
  if (decoded is Map) return Map<String, dynamic>.from(decoded);
  if (decoded is String) {
    final Object? inner = jsonDecode(decoded);
    if (inner is Map) return Map<String, dynamic>.from(inner);
  }
  return <String, dynamic>{'raw': '$raw'};
}

Future<void> _closeReader(WidgetTester tester) async {
  Navigator.of(tester.element(find.byType(ReaderFushiPage))).pop();
  await _until(
    tester,
    () => find.byType(ReaderFushiPage).evaluate().isEmpty,
    polls: 80,
  );
  await _pumpFor(tester, const Duration(seconds: 1));
}

Future<bool> _until(
  WidgetTester tester,
  bool Function() ready, {
  int polls = 120,
}) async {
  for (int i = 0; i < polls; i++) {
    if (ready()) return true;
    await tester.pump(const Duration(milliseconds: 250));
  }
  return ready();
}

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  const Duration step = Duration(milliseconds: 250);
  for (Duration d = Duration.zero; d < total; d += step) {
    await tester.pump(step);
  }
}

Future<bool> _waitFor(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 90),
}) async {
  const Duration step = Duration(milliseconds: 500);
  for (Duration d = Duration.zero; d < timeout; d += step) {
    await tester.pump(step);
    if (finder.evaluate().isNotEmpty) return true;
  }
  return false;
}

/// 焦点驱动按下按钮：Tab 遍历到文案为 [label] 的按钮，再 Enter。
Future<void> _activateButton(
  WidgetTester tester,
  FocusDriver driver,
  String label,
) async {
  final Finder button = find.ancestor(
    of: find.text(label),
    matching: find.byWidgetPredicate((Widget w) => w is ButtonStyleButton),
  );
  expect(button, findsOneWidget, reason: '按钮「$label」应在树上');
  expect(
    await driver.focusWidget(button.first),
    isTrue,
    reason: '按钮「$label」应可经 Tab 聚焦',
  );
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pump(const Duration(milliseconds: 300));
}

List<String> _visibleTexts(WidgetTester tester) => <String>[
  for (final Element e in find.byType(Text).evaluate())
    if ((e.widget as Text).data case final String data
        when data.trim().isNotEmpty)
      data,
];
