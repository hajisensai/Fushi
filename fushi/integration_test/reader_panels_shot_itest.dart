/// 小说阅读器四类侧板（导航 / 有声书 / 阅读设置 / 统计）的真 app 画面证据：逐块打开、
/// 逐页签截图，并断言底部播放条只在有声书面板打开时不在树上。
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show FlutterExceptionHandler;
import 'package:fushi/src/media/audiobook/audiobook_play_bar.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import 'helpers/generate_test_image.dart';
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
    // 默认点空白收放控制栏、开书时是收着的；这里固定常驻，才看得到播放条让位。
    final bool hideBefore = ReaderFushiSource.instance.tapEmptyToHideChrome;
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
      // 测试书自己没有封面：补一张，才看得到色块里的封面位。
      final EpubBookRow row = (await appModel.database.getEpubBook(bookKey))!;
      File(
        p.join(rootRegistry.tryResolveNullable(row.extractDir)!, 'cover.png'),
      ).writeAsBytesSync(
        const TestImageGenerator().pngBytes(width: 450, height: 640, seed: 7),
      );
      if (ReaderFushiSource.instance.tapEmptyToHideChrome) {
        ReaderFushiSource.instance.toggleTapEmptyToHideChrome();
        await tester.pump(const Duration(milliseconds: 500));
      }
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
        // 侧板路由的遮罩盖着正文，命中测试恒为 0，看播放条在不在树上。
        expect(
          find.byType(AudiobookMiniPlayer),
          id == 'audiobook' ? findsNothing : findsOneWidget,
          reason: id,
        );
        await shootTabs('2-$id');
      }
    } finally {
      if (ReaderFushiSource.instance.tapEmptyToHideChrome != hideBefore) {
        ReaderFushiSource.instance.toggleTapEmptyToHideChrome();
      }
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
