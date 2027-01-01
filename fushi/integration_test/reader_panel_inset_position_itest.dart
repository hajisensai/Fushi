import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart'
    show ReaderFushiSource;
import 'package:fushi/src/models/app_model.dart' show AppModel;
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show ReaderFushiPage;
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_audio/fushi_audio_core.dart'
    show EpubBuilder, EpubManifestItem, EpubPackage, EpubTocEntry;
import 'package:fushi_engine/epub/epub_importer.dart' show EpubImporter;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/library_fixture.dart'
    show openBookViaProductionPath, readyAppModel, showBooksTab;
import 'support/itest_startup_guard.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// 侧板打开时正文让位（真 WebView）：三种 view mode × 横竖排，各在章中开关阅读设置面板
/// 4 次。判据：
/// - 开着时 WebView 的右缘不越过切换条左缘，页面内 `innerWidth` 跟着变窄；
/// - 开着时原来的页首字仍在页内，引擎上报的位置就是它；
/// - 关掉后页首字与页尾字逐次与打开前完全相同，`innerWidth` 复原。
///
/// 窗口需宽于约 760 逻辑像素（再窄侧板是底部 sheet 或不让位）。
///
/// Run (Windows 离屏，`fushi/` 下):
///   dart tool/heavy.dart -- powershell -ExecutionPolicy Bypass -File \
///     tool/run_windows_itest.ps1 integration_test/reader_panel_inset_position_itest.dart
bool _shown(String key) =>
    find.byKey(ValueKey<String>(key)).evaluate().isNotEmpty;

Future<void> _pumpFor(WidgetTester tester, int quarterSeconds) async {
  for (int i = 0; i < quarterSeconds; i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() ready,
  String label,
) async {
  for (int i = 0; i < 120; i++) {
    await tester.pump(const Duration(milliseconds: 250));
    if (ready()) return;
  }
  fail('$label did not become ready');
}

const String _para =
    '吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。何でも薄暗いじめじめした所でニャーニャー泣いていた事だけは記憶している。';

Uint8List _buildEpub(String id) {
  final StringBuffer body = StringBuffer();
  for (int i = 1; i <= 160; i++) {
    body.writeln('<p>$i $_para</p>');
  }
  return EpubBuilder.assemblePackage(
    EpubPackage(
      identifier: id,
      title: id,
      languageTag: 'ja',
      manifest: <EpubManifestItem>[
        EpubManifestItem.xhtml(
          id: 'c1',
          href: 'ch1.xhtml',
          xhtml:
              '<?xml version="1.0" encoding="utf-8"?>\n'
              '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>一</title>'
              '</head><body>\n<h1>第一章</h1>\n$body</body></html>',
        ),
      ],
      spine: const <String>['c1'],
      toc: const <EpubTocEntry>[EpubTocEntry(title: '一', href: 'ch1.xhtml')],
    ),
  );
}

typedef _Place = ({int first, int last, int reported, double innerWidth});

Future<_Place> _place() async {
  final Object? raw = await ReaderFushiPage.debugEvaluateJavascript!('''
(function() {
  var r = window.fushiReader, d = window.fushiProgressDetails().split(',');
  return JSON.stringify({ first: r.getFirstVisibleCharOffset(), last: r.getLastVisibleCharOffset(),
    reported: Number(d[2]), innerWidth: window.innerWidth });
})()''');
  final Map<String, dynamic> json =
      jsonDecode(raw.toString()) as Map<String, dynamic>;
  return (
    first: (json['first'] as num).toInt(),
    last: (json['last'] as num).toInt(),
    reported: (json['reported'] as num).toInt(),
    innerWidth: (json['innerWidth'] as num).toDouble(),
  );
}

Future<void> _run(
  WidgetTester tester,
  AppModel appModel,
  ReaderViewMode mode,
  String writingMode,
) async {
  final String name = '${mode.storedName}/$writingMode';
  final String bookKey = await EpubImporter.import(
    db: appModel.database,
    bytes: _buildEpub('panel-inset-${mode.storedName}-$writingMode'),
    fileName: 'panel_inset_${mode.storedName}_$writingMode.epub',
  );
  await _pumpFor(tester, 6);
  await ReaderFushiSource.instance.setReaderWritingMode(writingMode);
  await ReaderFushiSource.instance.setReaderViewMode(mode);
  await openBookViaProductionPath(tester, bookKey);
  await _pumpFor(tester, 8);
  await _waitFor(tester, () => _shown('fushi_webview'), 'reader WebView');
  await _waitFor(tester, () => _shown('fushi_content_ready'), 'content');
  await _pumpFor(tester, 8);
  for (int i = 0; i < 5; i++) {
    await ReaderFushiPage.debugEvaluateJavascript!(
      "window.fushiReader.paginate('forward')",
    );
    await _pumpFor(tester, 3);
  }
  final _Place before = await _place();
  expect(before.first, greaterThan(0), reason: '$name: must be mid-chapter');

  for (int cycle = 0; cycle < 4; cycle++) {
    await ReaderFushiPage.debugOpenQuickSettings!();
    await _waitFor(
      tester,
      () => _shown('fushi_reader_panel_switcher'),
      '$name side panel (is the window wide enough?)',
    );
    await _pumpFor(tester, 8);
    await _waitFor(tester, () => _shown('fushi_content_ready'), 'narrow text');
    await _pumpFor(tester, 4);
    final _Place open = await _place();
    debugPrint('[panel-inset] $name #$cycle before=$before open=$open');
    expect(open.innerWidth, lessThan(before.innerWidth), reason: name);
    expect(
      tester.getRect(find.byKey(const ValueKey<String>('fushi_webview'))).right,
      lessThanOrEqualTo(
        tester
                .getRect(
                  find.byKey(
                    const ValueKey<String>('fushi_reader_panel_switcher'),
                  ),
                )
                .left +
            1,
      ),
      reason: '$name: the panel switcher covers the text',
    );
    expect(open.reported, before.first, reason: '$name: reported position');
    expect(open.first, lessThanOrEqualTo(before.first), reason: name);
    expect(open.last, greaterThan(before.first), reason: name);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _pumpFor(tester, 8);
    await _waitFor(tester, () => _shown('fushi_content_ready'), 'wide text');
    await _pumpFor(tester, 4);
    final _Place closed = await _place();
    debugPrint('[panel-inset] $name #$cycle closed=$closed');
    expect(closed.innerWidth, before.innerWidth, reason: name);
    expect(
      (closed.first, closed.last, closed.reported),
      (before.first, before.last, before.reported),
      reason: '$name cycle $cycle: closing the panel moved the text',
    );
  }

  tester.state<NavigatorState>(find.byType(Navigator).first).pop();
  await _pumpFor(tester, 12);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('opening and closing a reader side panel keeps the place', (
    WidgetTester tester,
  ) async {
    await runFushiItest(
      label: 'panel-inset',
      body: () async {
        await launchFushiTestApp();
        expect(await waitForHome(tester), isTrue);
        await tester.pump(const Duration(seconds: 2));
        final AppModel appModel = await readyAppModel(tester);
        for (final ReaderViewMode mode in ReaderViewMode.values) {
          for (final String writingMode in <String>[
            'vertical-rl',
            'horizontal-tb',
          ]) {
            await showBooksTab(tester);
            await _run(tester, appModel, mode, writingMode);
          }
        }
      },
    );
  });
}
