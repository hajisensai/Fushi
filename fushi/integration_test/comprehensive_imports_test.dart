import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/home_page.dart' show HomeTab;
import 'package:fushi/src/reader/reader_settings.dart' show ReaderFontCss;

import 'support/test_app_launcher.dart';
import 'helpers/focus_driver.dart';
import 'helpers/library_fixture.dart';
import 'test_helpers.dart';

void main() {
  final IntegrationTestWidgetsFlutterBinding binding =
      IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('comprehensive import flow seeds dictionary font and book', (
    WidgetTester tester,
  ) async {
    final List<FlutterErrorDetails> errors = <FlutterErrorDetails>[];
    final FlutterExceptionHandler? oldHandler = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      errors.add(details);
      debugPrint('[comprehensive-imports] ${details.exceptionAsString()}');
    };
    List<Map<String, dynamic>>? originalCustomFonts;

    try {
      await launchFushiTestApp();
      expect(await waitForHome(tester), isTrue);
      await tester.pump(const Duration(seconds: 2));

      // BUG-1106：Tab 遍历前必须先开实验焦点导航开关——关闭（默认）时裸 Tab 被全局
      // 中和成 DoNothingIntent，而集成测试跑在全新隔离根上、偏好恒为默认值。
      await enableFocusNavigation(tester);
      final FocusDriver driver = FocusDriver(tester);

      final bool dictSeeded = await seedDictionary(tester);
      expect(dictSeeded, isTrue, reason: 'dictionary fixture must import');

      final String bookKey = await seedReaderBook(tester);
      expect(bookKey, isNotEmpty);
      expect(findBookEntries(), findsWidgets);

      final ProviderContainer container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp).first),
      );
      final AppModel appModel = container.read(appProvider);
      originalCustomFonts = ReaderFushiSource.instance.customFonts.where((
        Map<String, dynamic> font,
      ) {
        return font['name'] != 'Comprehensive Test Font';
      }).toList();
      final Directory fontDir = Directory(
        '${appModel.appDirectory.path}/custom_fonts',
      )..createSync(recursive: true);
      final File fontFile = File('${fontDir.path}/comprehensive-test-font.ttf');
      await fontFile.writeAsBytes(await _loadSystemFontBytes(), flush: true);

      await ReaderFushiSource.instance.setCustomFonts(<Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'Comprehensive Test Font',
          'path': fontFile.path,
          'enabled': true,
        },
      ]);
      final ReaderFontCss css = ReaderFushiSource.instance.buildCustomFontCss();
      expect(css.fontFamily, contains('Comprehensive Test Font'));
      expect(css.fontFaces, contains('@font-face'));

      final List<Finder> navTargets = findPrimaryNavigationTargets();
      expect(navTargets.length, greaterThanOrEqualTo(2));
      final bool focusedDict = await driver.focusWidget(
        findNavTargetForTab(HomeTab.dictionaries),
      );
      expect(
        focusedDict,
        isTrue,
        reason: 'Dictionary tab must be reachable by focus',
      );
      await driver.activate();
      await tester.pump(const Duration(seconds: 2));
      await tester.enterText(findSearchField(), 'testword');
      await tester.pump(const Duration(seconds: 5));
      expect(findDictionaryResultEvidence(), findsWidgets);

      await takeScreenshot(binding, 'comprehensive_imports_result');
      assertStrictErrors(errors);
    } finally {
      if (originalCustomFonts != null) {
        await ReaderFushiSource.instance.setCustomFonts(originalCustomFonts);
      }
      FlutterError.onError = oldHandler;
    }
  });
}

Future<List<int>> _loadSystemFontBytes() async {
  final List<File> candidates = <File>[
    File(r'C:\Windows\Fonts\arial.ttf'),
    File(r'C:\Windows\Fonts\segoeui.ttf'),
    File('/System/Library/Fonts/Supplemental/Arial.ttf'),
    File('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'),
  ];
  for (final File file in candidates) {
    if (await file.exists()) return file.readAsBytes();
  }
  final data = await rootBundle.load('assets/fonts/MaterialSymbolsRounded.ttf');
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}
