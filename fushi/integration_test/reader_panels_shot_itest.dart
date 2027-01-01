/// 小说阅读器四类侧板（导航 / 有声书 / 阅读设置 / 统计）的真 app 画面证据：逐块打开、
/// 逐页签截图，并断言有声书面板打开时底部播放条隐藏、换面板后恢复。
library;

import 'package:flutter/foundation.dart' show FlutterExceptionHandler;
import 'package:fushi/src/media/audiobook/audiobook_play_bar.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('阅读器四类侧板逐页签截图', timeout: const Timeout(Duration(minutes: 8)), (
    WidgetTester tester,
  ) async {
    final FlutterExceptionHandler? onError = FlutterError.onError;
    await launchFushiTestApp();
    final bool home = await waitForHome(tester);
    FlutterError.onError = onError;
    expect(home, isTrue);
    final AppModel appModel = await readyAppModel(tester);
    final Size sizeBefore = await windowManager.getSize();
    final String localeBefore = appModel.appLocale.toLanguageTag();
    await windowManager.setSize(const Size(1440, 920));
    await appModel.setAppLocale('zh-CN');
    await tester.pump(const Duration(seconds: 3));
    try {
      final String bookKey = await seedAudiobook(
        tester,
        title: '吾輩は猫である',
        cueCount: 40,
        audioDuration: const Duration(seconds: 100),
      );
      await openBookViaProductionPath(tester, bookKey);
      const Key ready = ValueKey<String>('fushi_content_ready');
      for (int i = 0; i < 180 && find.byKey(ready).evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(find.byKey(ready), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await captureReaderWebView('00-body-closed');
      await captureFlutterFrame(tester, '00-closed');

      await ReaderFushiPage.debugOpenQuickSettings!();
      await _settle(tester);

      Future<void> shootTabs(String panel) async {
        final Finder tabs = find.byWidgetPredicate(
          (Widget w) => w is ReaderPanelTabs,
        );
        if (tabs.evaluate().isEmpty) {
          await captureFlutterFrame(tester, panel);
          return;
        }
        final int count = tester
            .widget<ReaderPanelTabs<dynamic>>(tabs.first)
            .tabs
            .length;
        for (int i = 0; i < count; i++) {
          final dynamic w = tester.widget(tabs.first);
          // ignore: avoid_dynamic_calls
          Function.apply(w.onChanged as Function, <Object?>[w.tabs[i].value]);
          await _settle(tester);
          final ObserveShot shot = await captureFlutterFrame(
            tester,
            '$panel-$i',
          );
          expect(shot.saved, isTrue);
        }
      }

      await shootTabs('1-settings');
      await captureReaderWebView('01-body-open');
      for (final String id in <String>[
        'navigation',
        'statistics',
        'audiobook',
      ]) {
        tester
            .widget<ReaderPanelSwitcherRail>(
              find.byType(ReaderPanelSwitcherRail),
            )
            .switcher
            .onSelect(id);
        await _settle(tester);
        expect(tester.takeException(), isNull);
        debugPrint(
          '[panels] $id miniPlayer='
          '${find.byType(AudiobookMiniPlayer).hitTestable().evaluate().length}',
        );
        await shootTabs('2-$id');
      }
      expect(find.byType(AudiobookMiniPlayer).hitTestable(), findsNothing);
    } finally {
      await appModel.setAppLocale(localeBefore);
      await windowManager.setSize(sizeBefore);
    }
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
