import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/onboarding/font_starter_pack.dart';
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart';
import 'package:fushi/src/pages/implementations/onboarding_wizard_page.dart';
import 'package:fushi/src/reader/custom_font_library.dart';
import 'package:fushi/src/reader/font_catalog.dart';
import 'package:fushi/src/reader/font_download_service.dart';
import 'package:fushi/src/reader/font_language_scope.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_sfnt.dart';

/// 不出网：命中 [broken] 的地址回 404，其余回一份合法的测试字体。
class _FontServer implements HttpClientAdapter {
  final List<String> requests = <String>[];
  String? broken;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final String url = options.uri.toString();
    requests.add(url);
    final String? broken = this.broken;
    if (broken != null && url.contains(broken)) {
      return ResponseBody.fromString('missing', 404);
    }
    return ResponseBody.fromBytes(buildTestSfnt(), 200);
  }

  @override
  void close({bool force = false}) {}
}

/// 页面测试用：什么都没装，记下被要求安装的字体。
class _EmptyStore implements FontStarterPackStore {
  final List<String> requested = <String>[];

  @override
  Future<Set<String>> installedFontNames() async => const <String>{};

  @override
  Future<FontInstallOutcome> installForLanguages(
    String name, {
    required Set<FontTarget> targets,
    required FontLanguageScope languages,
    CancelToken? cancelToken,
    void Function(double? progress)? onProgress,
  }) async {
    requested.add(name);
    return FontInstallOutcome.unreachable;
  }
}

void main() {
  late FushiDatabase db;
  late Directory tempDir;
  late _FontServer server;
  late CustomFontLibrary library;
  late FontStarterPackInstaller installer;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    await PreferencesRepository(db).loadFromDb();
    tempDir = Directory.systemTemp.createTempSync('fushi_font_pack_');
    server = _FontServer();
    ReaderFushiSource.readerSettings = null;
    library = CustomFontLibrary(
      database: db,
      fontsDir: tempDir,
      service: FontDownloadService(
        fontsDir: tempDir,
        dioFactory: () => Dio()..httpClientAdapter = server,
      ),
      persist:
          (
            ReaderSettings settings,
            FontCatalogState state,
            Map<String, List<Map<String, dynamic>>> legacy,
          ) => settings.saveFontLibraryState(state, legacy),
    );
    installer = FontStarterPackInstaller(library);
  });

  tearDown(() async {
    installer.dispose();
    ReaderFushiSource.readerSettings = null;
    await db.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<Map<String, CustomFontCatalogRow>> rows() async =>
      <String, CustomFontCatalogRow>{
        for (final CustomFontCatalogRow row in await library.list())
          row.name: row,
      };

  test('每款字体都在推荐字体表里，语言互不重叠', () {
    final Set<String> seen = <String>{};
    for (final FontStarterPack pack in FontStarterPack.values) {
      for (final String font in pack.fonts.keys) {
        expect(findRecommendedFont(font), isNotNull, reason: font);
      }
      for (final String tag in pack.languages) {
        expect(seen.add(tag), isTrue, reason: '$tag 出现在两套里');
        expect(
          FontStarterPack.values.where(
            (FontStarterPack p) => p.scope.admits(tag),
          ),
          <FontStarterPack>[pack],
          reason: tag,
        );
      }
    }
  });

  test('装好后只给本语言用，正文与弹窗各归各', () async {
    await installer.install(<FontStarterPack>{
      FontStarterPack.japanese,
      FontStarterPack.simplifiedChinese,
    });
    expect(installer.failed, isEmpty);
    expect(installer.running, isFalse);
    expect(installer.installed, <FontStarterPack>{
      FontStarterPack.japanese,
      FontStarterPack.simplifiedChinese,
    });

    final Map<String, CustomFontCatalogRow> byName = await rows();
    final CustomFontCatalogRow klee = byName['Klee One']!;
    expect(klee.languages, FontLanguageScope.of(const <String>['ja']));
    expect(klee.targetEnabled[FontTarget.body], isTrue);
    expect(klee.targetEnabled[FontTarget.dictionary], isNot(true));
    final CustomFontCatalogRow sans = byName['Noto Sans SC']!;
    expect(sans.languages.admits('zh-CN'), isTrue);
    expect(sans.languages.admits('ja'), isFalse);
    expect(sans.targetEnabled[FontTarget.dictionary], isTrue);
    expect(sans.targetEnabled[FontTarget.srsCard], isTrue);
    expect(sans.targetEnabled[FontTarget.appUi], isNot(true));
  });

  test('一款下载失败：其余照装，失败的留名，可重试补齐', () async {
    server.broken = 'KleeOne';
    await installer.install(<FontStarterPack>{FontStarterPack.japanese});
    expect(installer.failed, <String>['Klee One']);
    expect(installer.installed, isEmpty);
    expect((await rows()).keys, <String>['Noto Sans JP']);

    server
      ..broken = null
      ..requests.clear();
    await installer.install(<FontStarterPack>{FontStarterPack.japanese});
    expect(installer.failed, isEmpty);
    expect(installer.installed, <FontStarterPack>{FontStarterPack.japanese});
    expect(
      server.requests.where((String u) => u.contains('NotoSansJP')),
      isEmpty,
      reason: '已经装好的不重新下载',
    );
  });

  test('用户已经把某款用于所有语言：不改他的设置', () async {
    await library.downloadRecommended(
      'Klee One',
      targets: <FontTarget>{FontTarget.dictionary},
    );
    await installer.install(<FontStarterPack>{FontStarterPack.japanese});
    final CustomFontCatalogRow klee = (await rows())['Klee One']!;
    expect(klee.languages.isAll, isTrue);
    expect(klee.targetEnabled[FontTarget.body], isNot(true));
  });

  testWidgets('预勾界面语言与默认内容语言，点下载前不联网', (WidgetTester tester) async {
    LocaleSettings.setLocale(AppLocale.zhCn);
    final _EmptyStore store = _EmptyStore();
    final FontStarterPackInstaller installer = FontStarterPackInstaller(store);
    addTearDown(installer.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 1600);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: OnboardingFontPackPicker(
              installer: installer,
              preferredLanguages: const <String>['zh-CN', 'ja'],
              onOpenLibrary: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    bool selected(FontStarterPack pack) => tester
        .widget<OnboardingFeatureTile>(
          find.byKey(ValueKey<String>('onboarding_font_pack_${pack.name}')),
        )
        .selected;
    for (final FontStarterPack pack in FontStarterPack.values) {
      expect(
        selected(pack),
        pack == FontStarterPack.japanese ||
            pack == FontStarterPack.simplifiedChinese,
        reason: pack.name,
      );
    }
    expect(
      find.text(t.onboarding_fonts_download_action(size: 59)),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('onboarding_font_pack_japanese')),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(t.onboarding_fonts_download_action(size: 42)),
      findsOneWidget,
    );
    expect(store.requested, isEmpty);

    await tester.tap(find.text(t.onboarding_fonts_download_action(size: 42)));
    await tester.pumpAndSettle();
    expect(store.requested, <String>['LXGW WenKai', 'Noto Sans SC']);
    expect(
      find.textContaining(t.custom_fonts_download_unreachable_hint),
      findsOneWidget,
      reason: '连不上要说清楚，不能悄悄停掉',
    );
  });
}
