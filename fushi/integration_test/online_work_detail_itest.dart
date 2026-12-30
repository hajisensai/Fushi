// 在线作品详情（小说 / 漫画 / 视频）在真 app 里的版式验收：三种外观 × 宽窄两档，
// 从真 app 的导航栈推进来（有返回键、窗口标题行、真主题），逐屏抓 Flutter 图层，并
// 断言途中没有布局溢出、漏订阅等框架错误。来源是内存里的假运行时，不联网。

import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/detail/book_detail_layout.dart';
import 'package:fushi/src/media/manga/library/manga_series_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_bridge_runtime.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/media/manga/mihon/mihon_source_browse_page.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_novel_detail_page.dart';
import 'package:fushi/src/media/novel/online/lnreader_state_store.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_book_descriptor.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_installed.dart';
import 'package:fushi/src/media/online/host/mihon_media_kind.dart';
import 'package:fushi/src/media/online/online_source_exception.dart';
import 'package:fushi/src/media/video/online/anime_source_detail_page.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/media/novel/fake_lnreader_runtime.dart';
import '../test/media/novel/lnreader_test_store.dart';
import 'helpers/focus_driver.dart';
import 'helpers/library_fixture.dart' show readyAppModel;
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

typedef _Look = ({String name, String design, bool eink});

const List<_Look> _looks = <_Look>[
  (name: 'fushi', design: 'material', eink: false),
  (name: 'apple', design: 'glass', eink: false),
  (name: 'eink', design: 'material', eink: true),
];

const Map<String, Size> _sizes = <String, Size>{
  '1440': Size(1440, 900),
  '390': Size(390, 844),
};

const String _title = '在线作品版式验收';

Future<void> _settle(WidgetTester tester, [int frames = 12]) async {
  for (int i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Future<MihonManager> _manager(FushiDatabase db, MihonMediaKind kind) async {
  final String package = 'moe.fushi.itest.${kind.name}';
  await db.upsertMangaExtension(
    MangaExtensionsCompanion.insert(
      packageName: package,
      name: 'Itest ${kind.name}',
      versionCode: 9,
      versionName: '14.9',
      libVersion: '14',
      language: 'ja',
      apkPath: 'extensions/${kind.name}.apk',
      apkSha256: 'aa',
      signerSha256: 'bb',
      installedAt: 1,
      mediaKind: Value<String>(kind.name),
    ),
  );
  await db.replaceMangaOnlineSources(package, <MangaOnlineSourcesCompanion>[
    MangaOnlineSourcesCompanion.insert(
      extensionPackage: package,
      sourceId: '42',
      name: 'Itest ${kind.name}',
      language: 'ja',
      mediaKind: Value<String>(kind.name),
    ),
  ]);
  final MihonManager manager = MihonManager(
    database: db,
    rootDirectory: await Directory.systemTemp.createTemp('fushi-itest-'),
    runtime: _FixtureRuntime(),
    kind: kind,
    ownsRuntime: false,
  );
  await manager.initialise();
  return manager;
}

Future<LnReaderManager> _novelManager(FushiDatabase db) async {
  await seedLnReaderState(
    db,
    plugins: <LnReaderInstalledPlugin>[
      testInstalledLnReaderPlugin('itest', name: 'Itest novel'),
    ],
  );
  final LnReaderManager manager = LnReaderManager(
    rootDirectory: await Directory.systemTemp.createTemp('fushi-itest-ln-'),
    runtime: FakeLnReaderRuntime(
      novelResult: LnReaderNovel(
        name: _title,
        path: '/a',
        author: '作者',
        summary: '简介。' * 40,
        genres: '奇幻, 日常',
        status: 'Ongoing',
        chapters: <LnReaderChapter>[
          for (int i = 1; i <= 677; i++)
            LnReaderChapter(name: '第 $i 話', path: '/a/$i'),
        ],
        totalPages: 1,
      ),
    ),
    httpClientFactory: HttpClient.new,
    store: LnReaderStateStore(db),
    ensureImported: lnReaderAlreadyImported,
  );
  await manager.initialise();
  await manager.pluginFile('itest').create(recursive: true);
  return manager;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('在线小说 / 漫画 / 视频详情页在真 app 里排得下', (WidgetTester tester) async {
    final List<FlutterErrorDetails> errors = <FlutterErrorDetails>[];
    final FlutterExceptionHandler? oldHandler = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      errors.add(details);
      debugPrint('[detail-itest] ${details.exceptionAsString()}');
    };
    AppModel? model;
    try {
      await launchFushiTestApp();
      expect(await waitForHome(tester), isTrue);
      model = await readyAppModel(tester);
      await enableFocusNavigation(tester);
      final FocusDriver focus = FocusDriver(tester);
      final FushiDatabase db = model.database;
      final MihonManager manga = await _manager(db, MihonMediaKind.manga);
      final MihonManager anime = await _manager(db, MihonMediaKind.anime);
      final LnReaderManager novel = await _novelManager(db);
      final NavigatorState navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      final Map<String, (Widget Function(), Type, bool)> pages =
          <String, (Widget Function(), Type, bool)>{
            'novel': (
              () => LnReaderNovelDetailPage(
                manager: novel,
                plugin: novel.installed.single,
                item: const LnReaderNovelItem(name: _title, path: '/a'),
                imageHeaders: const <String, String>{},
              ),
              LnReaderNovelDetailPage,
              false,
            ),
            for (final (String name, MihonManager manager, Type type)
                in <(String, MihonManager, Type)>[
                  ('manga', manga, MangaSeriesPage),
                  ('video', anime, AnimeSourceDetailPage),
                ])
              name: (
                () => MihonSourceBrowsePage(
                  manager: manager,
                  target: MihonInstalledTarget(manager.sources.single),
                ),
                type,
                true,
              ),
          };

      int shots = 0;
      for (final MapEntry<String, Size> size in _sizes.entries) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size.value;
        for (final _Look look in _looks) {
          await model.themeNotifier.designSystemPreference.setDesignSystem(
            look.design,
          );
          await model.themeNotifier.setEinkMode(look.eink);
          await _settle(tester);
          for (final MapEntry<String, (Widget Function(), Type, bool)> page
              in pages.entries) {
            final (Widget Function() build, Type type, bool viaBrowse) =
                page.value;
            navigator.push<void>(
              MaterialPageRoute<void>(builder: (_) => build()),
            );
            await _settle(tester);
            final String name = '${page.key}-${look.name}-${size.key}';
            if (viaBrowse) {
              // 漫画 / 视频走真实入口：来源页里聚焦作品卡、回车打开。
              expect(
                await focus.focusWidget(find.text(_title).first),
                isTrue,
                reason: name,
              );
              await focus.activate();
              await _settle(tester);
            }
            expect(find.byType(type), findsOneWidget, reason: name);
            expect(find.byType(BookDetailLayout), findsOneWidget, reason: name);
            final ObserveShot shot = await captureFlutterFrame(tester, name);
            expect(shot.saved && shot.nonBlank, isTrue, reason: name);
            shots++;
            navigator.popUntil((Route<dynamic> route) => route.isFirst);
            await _settle(tester);
          }
        }
      }
      debugPrint('[detail-itest] shots=$shots errors=${errors.length}');
      assertStrictErrors(errors);
    } finally {
      tester.view.reset();
      FlutterError.onError = oldHandler;
    }
  });
}

class _FixtureRuntime extends MihonBridgeRuntime {
  static const Map<Object?, Object?> _work = <Object?, Object?>{
    'url': '/work/1',
    'title': _title,
    'author': '作者',
    'description': '简介。简介。简介。简介。简介。简介。简介。简介。',
    'genre': '奇幻, 日常',
    'status': 2,
  };

  static List<Object?> _items(String number, String unit) => <Object?>[
    for (int i = 97; i >= 1; i--)
      <Object?, Object?>{
        'url': '/item/$i',
        'name': '第 $i $unit',
        number: i,
        'date_upload': DateTime(2020).millisecondsSinceEpoch + i * 86400000,
      },
  ];

  @override
  Future<Object?> invokeBridge(
    MihonExtensionRef extension,
    String method,
    Map<String, Object?> arguments, {
    MihonSource? source,
  }) async => switch (method) {
    'getPopularManga' ||
    'getLatestManga' ||
    'getSearchManga' => <Object?, Object?>{
      'mangas': <Object?>[_work],
      'hasNextPage': false,
    },
    'getPopularAnime' ||
    'getLatestAnime' ||
    'getSearchAnime' => <Object?, Object?>{
      'animes': <Object?>[_work],
      'hasNextPage': false,
    },
    'getDetailsManga' || 'getDetailsAnime' => _work,
    'getChapterList' => _items('chapter_number', '話'),
    'getEpisodeList' => _items('episode_number', '集'),
    'getMangaUrl' || 'getAnimeUrl' => 'https://example.com/work/1',
    _ => <Object?>[],
  };

  @override
  Future<Uint8List> fetchSourceImage(
    MihonExtensionRef extension,
    MihonSource source,
    String url, {
    List<MihonPreference> preferences = const <MihonPreference>[],
  }) async => throw const MihonRuntimeException('NO_COVER', 'fixture');

  @override
  Future<Uint8List> fetchImage(
    MihonExtensionRef extension,
    MihonSource source,
    MihonPage page, {
    List<MihonPreference> preferences = const <MihonPreference>[],
  }) => throw UnimplementedError();

  @override
  Future<MihonCapabilities> getCapabilities() => throw UnimplementedError();

  @override
  Future<MihonExtensionInspection> inspectExtension(String apkPath) =>
      throw UnimplementedError();

  @override
  Future<String> installPrivateExtension(String apkPath) =>
      throw UnimplementedError();

  @override
  Future<void> uninstallPrivateExtension(String packageName) =>
      throw UnimplementedError();

  @override
  Future<void> clearSourceData(
    MihonExtensionRef extension,
    MihonSource source,
  ) => throw UnimplementedError();

  @override
  Future<void> invalidateExtension(String packageName) async {}

  @override
  Future<void> invalidateExtensions(Iterable<String> packageNames) async {}

  @override
  Future<void> dispose() async {}
}
