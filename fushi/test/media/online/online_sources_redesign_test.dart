import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/manga_global_search_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_store_client.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extensions_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_install_dialog.dart';
import 'package:fushi/src/media/manga/mihon/mihon_installed_sources_section.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/manga/mihon/mihon_preferences_dialog.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/media/manga/mihon/mihon_source_browse_page.dart';
import 'package:fushi/src/media/online/host/online_extensions_section.dart';
import 'package:fushi/src/media/online/host/online_source_attention.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/media/online/host/online_sources_section.dart';
import 'package:fushi/src/media/online/online_source_exception.dart';
import 'package:fushi/src/pages/implementations/browse/browse_online_rail.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../../pages/browse/browse_shell_harness.dart';

/// 「在线源」重设计（2026-12-25，板 s1–s5 / s7 / e5 / q1–q4）：三种外观 × 宽窄都画得出、
/// 不溢出，加上各页的关键交互。
const String _store = 'https://repo.example/index.json';

void main() {
  late Directory root;
  late FushiDatabase database;
  late _Runtime runtime;
  late MihonManager manager;

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    root = await Directory.systemTemp.createTemp('fushi-sources-redesign-');
    database = FushiDatabase.forTesting(NativeDatabase.memory());
    runtime = _Runtime();
    manager = MihonManager(
      database: database,
      rootDirectory: root,
      runtime: runtime,
    );
  });

  tearDown(() async {
    manager.dispose();
    await database.close();
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<void> fill(WidgetTester tester) async {
    await tester.runAsync(() async {
      await database.upsertMangaExtensionStore(
        MangaExtensionStoresCompanion.insert(
          indexUrl: _store,
          name: 'Main repository',
          format: MihonStoreFormat.currentJson.name,
          lastSyncAt: Value<int?>(DateTime.now().millisecondsSinceEpoch),
        ),
      );
      int order = 0;
      for (final (String package, bool pinned, bool enabled)
          in const <(String, bool, bool)>[
            ('alpha', true, true),
            ('beta', true, true),
            ('gamma', false, true),
            ('delta', false, false),
          ]) {
        await database.upsertMangaExtension(
          MangaExtensionsCompanion.insert(
            packageName: package,
            name: package,
            versionCode: 1,
            versionName: '1.0.0',
            libVersion: '1.4',
            language: 'ja',
            apkPath: '$package.apk',
            apkSha256: package,
            signerSha256: 'aa',
            installedAt: 0,
          ),
        );
        await database
            .replaceMangaOnlineSources(package, <MangaOnlineSourcesCompanion>[
              MangaOnlineSourcesCompanion.insert(
                extensionPackage: package,
                sourceId: '1',
                name: 'Source $package',
                language: 'ja',
                enabled: Value<bool>(enabled),
                pinned: Value<bool>(pinned),
                sortOrder: Value<int>(order++),
              ),
            ]);
      }
      await manager.ensureLocalReady();
      await manager.reload();
    });
    manager.available = <MihonAvailableExtension>[
      _extension('alpha', version: 2),
      _extension('beta'),
      for (int i = 0; i < 4; i++) _extension('new$i'),
    ];
  }

  Widget page(OnlineSourcesSection section, {VoidCallback? onBrowse}) =>
      ProviderScope(
        child: BrowseOnlineRail(
          host: manager,
          selected: section,
          onSelect: (_) {},
          focusIdPrefix: 'test',
          child: CustomScrollView(
            slivers: <Widget>[
              if (section == OnlineSourcesSection.sources)
                MihonInstalledSourcesSection(
                  manager: manager,
                  onOpenSource: (_) {},
                  onSearchAll: () {},
                  emptyLabel: 'nothing installed',
                  onBrowseExtensions: onBrowse ?? () {},
                )
              else
                MihonExtensionsPage(
                  manager: manager,
                  embedded: true,
                  sections: <MihonExtensionsSection>[
                    section == OnlineSourcesSection.stores
                        ? MihonExtensionsSection.stores
                        : MihonExtensionsSection.catalog,
                  ],
                ),
            ],
          ),
        ),
      );

  Finder key(String value) => find.byKey(ValueKey<String>(value));

  for (final BrowseSkin skin in BrowseSkin.values) {
    for (final Size size in const <Size>[kBrowseWide, kBrowseNarrow]) {
      final String label = '${skin.name} ${size.width.toInt()}';
      testWidgets('$label：已装来源 / 扩展目录 / 仓库 有内容与空都画得出', (
        WidgetTester tester,
      ) async {
        await tester.runAsync(manager.ensureLocalReady);
        for (final OnlineSourcesSection section
            in OnlineSourcesSection.values) {
          await pumpBrowseShell(tester, page(section), skin: skin, size: size);
          expect(tester.takeException(), isNull, reason: 'empty $section');
          expect(
            find.text(
              section == OnlineSourcesSection.sources
                  ? t.online_sources_empty_title
                  : t.online_stores_empty_title,
            ),
            findsOneWidget,
          );
          await tester.pumpWidget(const SizedBox());
        }
        await fill(tester);
        for (final OnlineSourcesSection section
            in OnlineSourcesSection.values) {
          await pumpBrowseShell(tester, page(section), skin: skin, size: size);
          expect(tester.takeException(), isNull, reason: '$section');
          expect(switch (section) {
            OnlineSourcesSection.sources => find.text('Source alpha'),
            OnlineSourcesSection.extensions => find.text('new0'),
            OnlineSourcesSection.stores => find.text('Main repository'),
          }, findsOneWidget);
          await tester.pumpWidget(const SizedBox());
        }
      });

      testWidgets('$label：打开一个来源、搜全部来源、两个弹窗画得出', (WidgetTester tester) async {
        await fill(tester);
        await pumpBrowseShell(
          tester,
          MihonSourceBrowsePage(
            manager: manager,
            target: MihonInstalledTarget(manager.sources.first),
          ),
          skin: skin,
          size: size,
        );
        await tester.pumpAndSettle();
        expect(find.text('Hit 0'), findsOneWidget);
        expect(
          key('mihon_browse_filter_panel'),
          size == kBrowseWide ? findsOneWidget : findsNothing,
        );

        await pumpBrowseShell(
          tester,
          MangaGlobalSearchPage(
            mihonManager: manager,
            mihonSources: manager.sources,
            initialQuery: 'q',
          ),
          skin: skin,
          size: size,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Hit 0'), findsWidgets);

        late BuildContext context;
        await pumpBrowseShell(
          tester,
          Builder(
            builder: (BuildContext value) {
              context = value;
              return const SizedBox.expand();
            },
          ),
          skin: skin,
          size: size,
        );
        final Future<MihonInstallDecision?> decision = showMihonInstallDialog(
          context,
          proposal: _proposal(trusted: false),
          canPreview: true,
          storeName: 'Main repository',
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text(t.mihon_install_first_signer), findsOneWidget);
        expect(find.text('feedfacecafebeef'), findsOneWidget);
        await tester.tap(key('mihon_install_confirm'));
        await tester.pumpAndSettle();
        expect(await decision, MihonInstallDecision.install);

        final Future<void> settings = showMihonSourcePreferences(
          context,
          manager: manager,
          source: manager.sources.first,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Quality'), findsOneWidget);
        await tester.tap(key('mihon_preferences_close'));
        await tester.pumpAndSettle();
        await settings;
      });
    }
  }

  testWidgets('置顶组能拖动排序并写库', (WidgetTester tester) async {
    await fill(tester);
    await pumpBrowseShell(
      tester,
      page(OnlineSourcesSection.sources),
      skin: BrowseSkin.fushi,
      size: kBrowseWide,
    );
    expect(find.textContaining(t.online_sources_pinned_header), findsOneWidget);
    expect(find.textContaining(t.online_sources_rest_header), findsOneWidget);
    final Offset from = tester.getCenter(find.text('Source alpha'));
    final Offset to = tester.getCenter(find.text('Source beta'));
    final TestGesture gesture = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    for (int i = 1; i <= 8; i++) {
      await gesture.moveTo(from + Offset(0, (to.dy - from.dy + 24) * i / 8));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      manager.sources.take(2).map((MangaOnlineSourceRow row) => row.name),
      <String>['Source beta', 'Source alpha'],
    );
  });

  testWidgets('要验证的来源：按钮在行上，验证完就收起', (WidgetTester tester) async {
    await fill(tester);
    manager.attention.raise(
      'gamma#1',
      OnlineSourceAttention(
        OnlineSourceAttentionKind.verify,
        error: MihonCloudflareChallengeException(
          Uri.parse('https://gamma.example/check'),
        ),
      ),
    );
    await pumpBrowseShell(
      tester,
      page(OnlineSourcesSection.sources),
      skin: BrowseSkin.fushi,
      size: kBrowseWide,
    );
    expect(find.text(t.online_source_needs_verify), findsOneWidget);
    await tester.tap(find.text(t.online_source_verify));
    await tester.pumpAndSettle();
    expect(runtime.solved, <Uri>[Uri.parse('https://gamma.example/check')]);
    expect(find.text(t.online_source_verify), findsNothing);
  });

  testWidgets('左栏：来源个数与开着的个数、可更新数、仓库数', (WidgetTester tester) async {
    await fill(tester);
    await pumpBrowseShell(
      tester,
      page(OnlineSourcesSection.sources),
      skin: BrowseSkin.fushi,
      size: kBrowseWide,
    );
    expect(
      find.text(t.online_sources_tally(total: 4, enabled: 3)),
      findsOneWidget,
    );
    expect(find.text(t.browse_rail_updates(n: 1)), findsOneWidget);
    expect(find.text(t.online_stores_tally(n: 1)), findsOneWidget);
  });

  testWidgets('空状态的按钮去扩展目录', (WidgetTester tester) async {
    int browsed = 0;
    await tester.runAsync(manager.ensureLocalReady);
    await pumpBrowseShell(
      tester,
      page(OnlineSourcesSection.sources, onBrowse: () => browsed++),
      skin: BrowseSkin.fushi,
      size: kBrowseNarrow,
    );
    await tester.tap(key('mihon_sources_browse_extensions'));
    expect(browsed, 1);
  });

  group('扩展目录', () {
    test('可更新的排最前，自成一组且不再出现在仓库组里', () {
      final List<ExtensionCatalogListRow<MihonAvailableExtension>> rows =
          buildExtensionCatalogRows<MihonAvailableExtension>(
            stores: const <ExtensionStoreEntry>[
              ExtensionStoreEntry(indexUrl: _store, name: 'Main'),
            ],
            entries: <ExtensionCatalogEntry<MihonAvailableExtension>>[
              mihonCatalogEntry(_extension('b')),
              mihonCatalogEntry(_extension('a')),
              mihonCatalogEntry(_extension('c')),
            ],
            expanded: (_, _) => true,
            updates: const <String>{'c'},
            sort: ExtensionCatalogSort.name,
          );
      expect(rows.first, isA<ExtensionCatalogUpdatesRow<Object?>>());
      expect(
        rows.whereType<ExtensionCatalogEntryRow<MihonAvailableExtension>>().map(
          (ExtensionCatalogEntryRow<MihonAvailableExtension> row) =>
              row.entry.name,
        ),
        <String>['c', 'a', 'b'],
      );
    });

    testWidgets('全部更新、按仓库批量安装都先确认', (WidgetTester tester) async {
      await fill(tester);
      await pumpBrowseShell(
        tester,
        page(OnlineSourcesSection.extensions),
        skin: BrowseSkin.fushi,
        size: kBrowseWide,
      );
      await tester.tap(key('mihon_extension_update_all'));
      await tester.pumpAndSettle();
      expect(
        find.text(t.mihon_extension_update_all_confirm(count: 1)),
        findsOneWidget,
      );
      await tester.tap(find.text(t.dialog_cancel));
      await tester.pumpAndSettle();
      await tester.tap(key('mihon_extension_bulk_install_$_store'));
      await tester.pumpAndSettle();
      expect(
        find.text(t.mihon_extension_bulk_install_confirm(count: 4)),
        findsOneWidget,
        reason: '只装还没装的',
      );
      await tester.tap(find.text(t.dialog_cancel));
      await tester.pumpAndSettle();
    });
  });

  testWidgets('仓库：地址不合法时就地提示，不发请求', (WidgetTester tester) async {
    await fill(tester);
    await pumpBrowseShell(
      tester,
      page(OnlineSourcesSection.stores),
      skin: BrowseSkin.fushi,
      size: kBrowseWide,
    );
    await tester.enterText(key('mihon_store_url_field'), 'nonsense');
    await tester.tap(key('mihon_store_add'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(manager.stores, hasLength(1));
  });

  testWidgets('安装确认：已信任换说明、能先预览、取消什么都不做', (WidgetTester tester) async {
    late BuildContext context;
    await pumpBrowseShell(
      tester,
      Builder(
        builder: (BuildContext value) {
          context = value;
          return const SizedBox.expand();
        },
      ),
      skin: BrowseSkin.fushi,
      size: kBrowseWide,
    );
    Future<MihonInstallDecision?> open({required bool canPreview}) {
      final Future<MihonInstallDecision?> result = showMihonInstallDialog(
        context,
        proposal: _proposal(trusted: true),
        canPreview: canPreview,
      );
      return result;
    }

    final Future<MihonInstallDecision?> preview = open(canPreview: true);
    await tester.pumpAndSettle();
    expect(find.text(t.mihon_extension_warning), findsOneWidget);
    expect(find.text(t.mihon_install_first_signer), findsNothing);
    await tester.tap(key('mihon_install_preview'));
    await tester.pumpAndSettle();
    expect(await preview, MihonInstallDecision.preview);

    final Future<MihonInstallDecision?> cancelled = open(canPreview: false);
    await tester.pumpAndSettle();
    expect(key('mihon_install_preview'), findsNothing);
    await tester.tap(find.text(t.dialog_cancel));
    await tester.pumpAndSettle();
    expect(await cancelled, isNull);
  });

  testWidgets('搜全部来源：没搜成的写原因和能做的事，做完自动再搜那一个', (WidgetTester tester) async {
    await fill(tester);
    runtime.failures = <String, Exception>{
      'beta': MihonCloudflareChallengeException(
        Uri.parse('https://beta.example/check'),
      ),
      'gamma': const MihonRuntimeException('SOURCE_HTTP_500', 'down'),
    };
    await pumpBrowseShell(
      tester,
      MangaGlobalSearchPage(
        mihonManager: manager,
        mihonSources: manager.sources.take(3).toList(),
        initialQuery: 'q',
      ),
      skin: BrowseSkin.fushi,
      size: kBrowseWide,
    );
    await tester.pumpAndSettle();
    expect(find.text(t.online_search_hit_count(n: 2)), findsOneWidget);
    expect(find.text(t.online_search_failed), findsNWidgets(2));
    expect(find.text(t.online_search_needs_verify), findsOneWidget);
    expect(find.text(t.retry), findsOneWidget);
    expect(runtime.searches, <String>['alpha', 'beta', 'gamma']);

    runtime.failures = const <String, Exception>{};
    await tester.tap(find.text(t.online_source_verify));
    await tester.pumpAndSettle();
    expect(runtime.solved, hasLength(1));
    expect(runtime.searches.skip(3), <String>['beta']);
    await tester.tap(find.text(t.retry));
    await tester.pumpAndSettle();
    expect(runtime.searches.skip(4), <String>['gamma']);
    expect(find.text(t.online_search_hit_count(n: 2)), findsNWidgets(3));
  });
}

MihonInstallProposal _proposal({required bool trusted}) => MihonInstallProposal(
  tempPath: '',
  apkSha256: 'x',
  inspection: const MihonExtensionInspection(
    packageName: 'new0',
    name: 'New extension',
    apkVersionCode: 1,
    versionName: '1.0.0',
    libVersion: '1.4',
    signerSha256: 'feedfacecafebeef',
    sourceClasses: <String>['A'],
  ),
  expected: _extension('new0'),
  current: null,
  signerTrusted: trusted,
);

MihonAvailableExtension _extension(String package, {int version = 1}) =>
    MihonAvailableExtension(
      storeUrl: _store,
      name: package,
      packageName: package,
      apkUrl: 'https://repo.example/$package.apk',
      iconUrl: '',
      libVersion: '1.4',
      extensionVersionCode: version,
      versionName: '1.0.$version',
      language: 'ja',
      contentWarning: 0,
      sources: <MihonAvailableSource>[
        MihonAvailableSource(
          id: package,
          name: 'Source $package',
          language: 'ja',
          baseUrl: 'https://$package.example',
        ),
      ],
    );

class _Runtime extends Fake implements MihonRuntime, ChallengeMihonRuntime {
  final List<Uri> solved = <Uri>[];
  final List<String> searches = <String>[];
  Map<String, Exception> failures = const <String, Exception>{};

  static const MihonMangaPage _hits = MihonMangaPage(
    items: <MihonManga>[
      MihonManga(url: '/0', title: 'Hit 0'),
      MihonManga(url: '/1', title: 'Hit 1'),
    ],
    hasNextPage: false,
  );

  @override
  Future<List<MihonFilter>> getFilters(
    MihonExtensionRef extension,
    MihonSource source, {
    List<MihonPreference> preferences = const <MihonPreference>[],
  }) async => const <MihonFilter>[
    MihonFilter(
      name: 'Completed',
      kind: MihonFilterKind.checkBox,
      state: false,
    ),
  ];

  @override
  Future<MihonMangaPage> getPopular(
    MihonExtensionRef extension,
    MihonSource source, {
    required int page,
    List<MihonPreference> preferences = const <MihonPreference>[],
  }) async => _hits;

  @override
  Future<MihonMangaPage> search(
    MihonExtensionRef extension,
    MihonSource source, {
    required int page,
    required String query,
    List<MihonFilter> filters = const <MihonFilter>[],
    List<MihonPreference> preferences = const <MihonPreference>[],
  }) async {
    searches.add(extension.packageName);
    if (failures[extension.packageName] case final Exception failure) {
      throw failure;
    }
    return extension.packageName == 'alpha' || searches.length > 3
        ? _hits
        : const MihonMangaPage(items: <MihonManga>[], hasNextPage: false);
  }

  @override
  Future<List<MihonPreference>> getPreferences(
    MihonExtensionRef extension,
    MihonSource source, {
    List<MihonPreference> persisted = const <MihonPreference>[],
  }) async => const <MihonPreference>[
    MihonPreference(
      key: 'quality',
      kind: MihonPreferenceKind.list,
      title: 'Quality',
      value: 0,
      entries: <String>['High', 'Low'],
      entryValues: <String>['high', 'low'],
    ),
  ];

  @override
  Future<void> solveCloudflare(Uri uri, {String? userAgent}) async =>
      solved.add(uri);

  @override
  Future<void> dispose() async {}
}
