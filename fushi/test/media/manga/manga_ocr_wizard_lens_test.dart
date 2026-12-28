import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_dialog.dart';
import 'package:fushi/src/media/manga/manga_ocr_wizard_engines.dart';
import 'package:fushi/src/media/manga/ocr/google_lens_ocr_service.dart';
import 'package:fushi/src/media/manga/ocr/system_ocr_manga_service.dart';
import 'package:fushi/src/ocr/system_ocr_channel.dart'
    show SystemOcrModelStatus;
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/ocr/ocr_types.dart' show OcrRgbaImage;
import 'package:fushi_engine/ocr/manga_ocr_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import '../../helpers/glass_unwrap.dart';
import '../../helpers/pump_real_until.dart';

class _UnavailableLocalService implements MangaOcrService {
  @override
  bool get isSupportedPlatform => false;

  @override
  Future<MangaOcrModelStatus> modelStatus() async => const MangaOcrModelStatus(
    detectorReady: false,
    recognizerReady: false,
    diskBytes: 0,
    totalBytes: 1,
  );

  @override
  Stream<MangaOcrDownloadEvent> downloadModels() =>
      const Stream<MangaOcrDownloadEvent>.empty();

  @override
  Future<int> deleteModels() async => 0;

  @override
  Stream<MangaOcrVolumeEvent> ocrFolder({
    required String imageDirPath,
    String? volumeTitle,
    int startPage = 0,
  }) => const Stream<MangaOcrVolumeEvent>.empty();
}

class _FakeLensRunner implements GoogleLensMangaOcrRunner {
  @override
  Future<MokuroImage> recognizePagePixels(
    OcrRgbaImage image, {
    required String relativeUrl,
    required String language,
  }) => throw UnimplementedError();

  int requests = 0;
  String? lastLanguage;

  @override
  Future<MokuroImage> recognizePageBytes(
    Uint8List bytes, {
    required String relativeUrl,
    required String language,
  }) async {
    requests += 1;
    lastLanguage = language;
    return MokuroImage(
      url: relativeUrl,
      size: const MokuroSize(1, 1),
      blocks: const <MokuroBlock>[],
    );
  }
}

class _FakeSystemOcrRunner implements SystemOcrMangaRunner {
  int requests = 0;
  String? lastLanguage;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<SystemOcrModelStatus> modelStatus({required String language}) async =>
      SystemOcrModelStatus.ready;

  @override
  Future<MokuroImage> recognizePageBytes(
    Uint8List bytes, {
    required String relativeUrl,
    required String language,
  }) async {
    requests += 1;
    lastLanguage = language;
    return MokuroImage(
      url: relativeUrl,
      size: const MokuroSize(10, 10),
      blocks: const <MokuroBlock>[],
    );
  }

  @override
  Future<MokuroImage> recognizePagePixels(
    OcrRgbaImage image, {
    required String relativeUrl,
    required String language,
  }) => throw UnimplementedError();
}

void main() {
  late Directory imageDir;
  late FushiDatabase db;

  setUp(() {
    imageDir = Directory.systemTemp.createTempSync('lens_wizard_');
    File(p.join(imageDir.path, 'page.png')).writeAsBytesSync(<int>[1]);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    if (imageDir.existsSync()) imageDir.deleteSync(recursive: true);
  });

  testWidgets(
    'declining first-use Lens disclosure performs zero Lens requests',
    (WidgetTester tester) async {
      final _FakeLensRunner lens = _FakeLensRunner();
      await tester.pumpWidget(
        ProviderScope(
          child: TranslationProvider(
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (BuildContext context) => ElevatedButton(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => MangaOcrWizardDialog(
                        engines: MangaOcrWizardEngines(
                          service: _UnavailableLocalService(),
                          lensRunner: lens,
                          initialEnginePreference: 'google_lens',
                        ),
                        db: db,
                        lensDisclosureGate: (_) async => false,
                        initialImageDir: imageDir.path,
                        initialFolderStatus: checkOcrFolder(imageDir.path),
                        importOverride:
                            ({
                              required String path,
                              required bool external,
                              String? title,
                            }) async => 'unused',
                      ),
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(FilledButton, t.manga_ocr_wizard_run),
      );
      await tester.pumpAndSettle();

      expect(lens.requests, 0);
      expect(
        tester
            .widget<FilledButton>(
              glassUnwrap<FilledButton>(
                find.widgetWithText(FilledButton, t.manga_ocr_wizard_run),
              ),
            )
            .onPressed,
        isNotNull,
      );
    },
  );

  testWidgets(
    'system OCR engine shows recognition language picker and runs with Hindi',
    (WidgetTester tester) async {
      final _FakeSystemOcrRunner system = _FakeSystemOcrRunner();
      String? persistedLanguage;
      String? poppedResult;
      await tester.pumpWidget(
        ProviderScope(
          child: TranslationProvider(
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (BuildContext context) => ElevatedButton(
                    onPressed: () async {
                      poppedResult = await showDialog<String>(
                        context: context,
                        builder: (_) => MangaOcrWizardDialog(
                          engines: MangaOcrWizardEngines(
                            service: _UnavailableLocalService(),
                            systemOcrRunner: system,
                            initialEnginePreference: 'system_ocr',
                            initialLensLanguage: 'ja',
                            lensLanguageSetter: (String value) {
                              persistedLanguage = value;
                            },
                          ),
                          db: db,
                          initialImageDir: imageDir.path,
                          initialFolderStatus: checkOcrFolder(imageDir.path),
                          importOverride:
                              ({
                                required String path,
                                required bool external,
                                String? title,
                              }) async => 'book-hi',
                        ),
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // Recognition language dropdown must be visible for System OCR too.
      final Finder languageDropdown = find.byType(
        FushiDropdownButtonFormField<String>,
      );
      expect(languageDropdown, findsOneWidget);
      expect(find.text(t.manga_ocr_lens_language_label), findsOneWidget);
      await tester.ensureVisible(languageDropdown);
      await tester.pumpAndSettle();
      await tester.tap(languageDropdown);
      await tester.pumpAndSettle();
      final Finder hiItem = find.text('हिन्दी');
      await tester.scrollUntilVisible(
        hiItem,
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(hiItem.last);
      await tester.pumpAndSettle();
      expect(persistedLanguage, 'hi');

      await tester.tap(
        find.widgetWithText(FilledButton, t.manga_ocr_wizard_run),
      );
      await tester.pump();
      await pumpRealUntil(
        tester,
        () => poppedResult != null,
        what: 'wizard completes Hindi system OCR and pops',
      );
      await tester.pumpAndSettle();

      expect(poppedResult, 'book-hi');
      expect(system.requests, 1);
      expect(system.lastLanguage, 'hi');
    },
  );

  testWidgets(
    'wizard allows resetting recognition language to Auto and refreshes after OCR settings',
    (WidgetTester tester) async {
      final _FakeSystemOcrRunner system = _FakeSystemOcrRunner();
      String explicitPref = 'en';
      String effectiveBookLang = 'hi-IN';
      String? poppedResult;

      MangaOcrWizardEngines buildEngines() => MangaOcrWizardEngines(
        service: _UnavailableLocalService(),
        systemOcrRunner: system,
        initialEnginePreference: 'system_ocr',
        initialLensLanguage: explicitPref.isNotEmpty
            ? explicitPref
            : effectiveBookLang,
        initialExplicitLensLanguage: explicitPref,
        autoLensLanguage: effectiveBookLang,
        lensLanguageSetter: (String value) {
          explicitPref = value;
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          child: TranslationProvider(
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (BuildContext context) => ElevatedButton(
                    onPressed: () async {
                      poppedResult = await showDialog<String>(
                        context: context,
                        builder: (_) => MangaOcrWizardDialog(
                          engines: buildEngines(),
                          db: db,
                          initialImageDir: imageDir.path,
                          initialFolderStatus: checkOcrFolder(imageDir.path),
                          resolveEngines: (_) => buildEngines(),
                          openOcrSettingsOverride: (_) async {
                            // Simulate user switching OCR language to Hindi in Settings.
                            explicitPref = 'hi';
                          },
                          importOverride:
                              ({
                                required String path,
                                required bool external,
                                String? title,
                              }) async => 'book-auto',
                        ),
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // Initially reflects explicit 'en' ('English').
      expect(find.text('English'), findsOneWidget);

      // Opening OCR settings and changing pref to 'hi' refreshes the wizard dropdown.
      await tester.tap(
        find.byKey(const ValueKey<String>('manga_ocr_wizard_settings')),
      );
      await tester.pumpAndSettle();
      expect(find.text('हिन्दी'), findsOneWidget);

      // User can reset back to Auto (clears explicit pref, runs using book's 'hi-IN').
      final Finder languageDropdown = find.byType(
        FushiDropdownButtonFormField<String>,
      );
      await tester.ensureVisible(languageDropdown);
      await tester.pumpAndSettle();
      await tester.tap(languageDropdown);
      await tester.pumpAndSettle();
      final Finder autoItem = find.text(t.manga_ocr_lens_language_auto);
      await tester.scrollUntilVisible(
        autoItem,
        -200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(autoItem.last);
      await tester.pumpAndSettle();
      expect(explicitPref, '');

      await tester.tap(
        find.widgetWithText(FilledButton, t.manga_ocr_wizard_run),
      );
      await tester.pump();
      await pumpRealUntil(
        tester,
        () => poppedResult != null,
        what: 'wizard completes Auto Hindi system OCR and pops',
      );
      await tester.pumpAndSettle();

      expect(poppedResult, 'book-auto');
      expect(system.requests, 1);
      // Effective language follows book/default language (hi-IN) when Auto is selected.
      expect(system.lastLanguage, 'hi-IN');
    },
  );
}
