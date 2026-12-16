import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart';
import 'package:fushi/src/pages/implementations/font_preview/font_file_metadata.dart';
import 'package:fushi/src/pages/implementations/font_preview/font_library_widgets.dart';
import 'package:fushi/src/pages/implementations/font_preview/font_specimen.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/reader/font_catalog.dart';
import 'package:fushi/src/reader/font_variation_axes.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/utils/components/batch_action_bar.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import '../helpers/shortcut_scope.dart';

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  Widget buildApp(Widget home) {
    return TranslationProvider(
      child: withShortcutScope(MaterialApp(home: home)),
    );
  }

  testWidgets('font url import dialog fits a compact desktop window', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 480);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildApp(const CustomFontUrlImportDialog()));

    expect(tester.takeException(), isNull);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('font download progress dialog fits a compact desktop window', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 480);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      buildApp(
        CustomFontDownloadProgressDialog(
          title: 'Very long recommended font family name for compact windows',
          progressNotifier: ValueNotifier<double?>(0.42),
          onCancel: () {},
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.byType(FushiLinearProgressIndicator), findsOneWidget);
  });

  FontLibraryEntryView entryView({
    String name = 'Klee One',
    bool isFile = true,
    Set<FontTarget> targets = const <FontTarget>{
      FontTarget.body,
      FontTarget.dictionary,
    },
  }) => FontLibraryEntryView(
    identity: '$name\u0000${isFile ? '/fonts/$name.ttf' : ''}',
    name: name,
    isFile: isFile,
    path: isFile ? '/fonts/$name.ttf' : null,
    family: null,
    state: FontSpecimenState.ready,
    targets: targets,
  );

  testWidgets('font detail panel exposes independent target toggles', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1600);
    addTearDown(tester.view.reset);
    final List<FontTarget> toggledTargets = <FontTarget>[];

    await tester.pumpWidget(
      buildApp(
        Scaffold(
          body: FontLibraryDetailPanel(
            entry: entryView(),
            script: FontSampleScript.japanese,
            customSample: '',
            onToggleTarget: toggledTargets.add,
            onDelete: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Klee One'), findsWidgets);
    final Finder appUi = find.byKey(
      const ValueKey<String>('font-detail-target-appUi'),
    );
    final Finder body = find.byKey(
      const ValueKey<String>('font-detail-target-body'),
    );
    expect(tester.widget<FushiToggleButton>(appUi).selected, isFalse);
    expect(tester.widget<FushiToggleButton>(body).selected, isTrue);

    await tester.tap(appUi);
    await tester.pump();

    expect(toggledTargets, <FontTarget>[FontTarget.appUi]);
  });

  testWidgets('font specimen card fits a narrow list row without overflow', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 420);
    addTearDown(tester.view.reset);
    final List<Offset> menus = <Offset>[];

    await tester.pumpWidget(
      buildApp(
        Scaffold(
          body: FontSpecimenCard(
            entry: entryView(
              name: 'Aozora Mincho Super Family',
              isFile: false,
              targets: const <FontTarget>{
                FontTarget.appUi,
                FontTarget.body,
                FontTarget.dictionary,
              },
            ),
            sampleText: '吾輩は猫である。名前はまだ無い。',
            layout: FontLibraryLayout.list,
            onOpen: () {},
            onContextMenu: menus.add,
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Aozora Mincho Super Family'), findsOneWidget);
    // 「更多」钮是触屏与键盘打开上下文菜单的入口。
    await tester.tap(find.byType(FushiIconButton));
    await tester.pump();
    expect(menus, hasLength(1));
  });

  test('font catalog rows include fonts with no target membership', () {
    const FontCatalogState state = FontCatalogState(
      fonts: <FontCatalogEntry>[
        FontCatalogEntry(id: 'font_1', name: 'Orphan Visible', path: null),
      ],
      targets: <String, List<FontTargetFont>>{},
    );

    final List<CustomFontCatalogRow> rows = customFontCatalogRowsFromState(
      state,
    );

    expect(rows.single.name, 'Orphan Visible');
    expect(rows.single.targets, isEmpty);

    rows.single.targetEnabled[FontTarget.dictionary] = true;
    final FontCatalogState saved = customFontCatalogStateFromRows(rows);

    expect(saved.fonts.single.id, 'font_1');
    expect(
      saved.fontListForTarget(ReaderSettings.fontKeyDictionary).single['name'],
      'Orphan Visible',
    );
  });

  test('new fonts inherit the target that opened the font catalog', () {
    expect(customFontInitialTargets(FontTarget.dictionary), <FontTarget, bool>{
      FontTarget.dictionary: true,
    });
    expect(customFontInitialTargets(FontTarget.gameLookup), <FontTarget, bool>{
      FontTarget.gameLookup: true,
    });
    expect(
      customFontInitialTargets(FontTarget.floatingLyric),
      <FontTarget, bool>{FontTarget.floatingLyric: true},
    );
  });

  test(
    'clearing the last target keeps the catalog row visible after refresh',
    () {
      const FontCatalogState state = FontCatalogState(
        fonts: <FontCatalogEntry>[
          FontCatalogEntry(id: 'font_1', name: 'Untargeted', path: null),
        ],
        targets: <String, List<FontTargetFont>>{
          ReaderSettings.fontKeyBody: <FontTargetFont>[
            FontTargetFont(fontId: 'font_1', enabled: true),
          ],
        },
      );

      final List<CustomFontCatalogRow> rows = customFontCatalogRowsFromState(
        state,
      );
      rows.single.targetEnabled.remove(FontTarget.body);

      final FontCatalogState saved = customFontCatalogStateFromRows(rows);
      final List<CustomFontCatalogRow> refreshed =
          customFontCatalogRowsFromState(saved);

      expect(saved.fonts.single.name, 'Untargeted');
      expect(saved.targets[ReaderSettings.fontKeyBody], isEmpty);
      expect(refreshed.single.name, 'Untargeted');
      expect(refreshed.single.targets, isEmpty);
    },
  );

  test('deleting a row prunes catalog and legacy target lists', () {
    final List<CustomFontCatalogRow> rows = <CustomFontCatalogRow>[
      CustomFontCatalogRow(
        id: 'font_1',
        name: 'Keep',
        path: null,
        targetEnabled: <FontTarget, bool>{FontTarget.body: true},
      ),
    ];

    final FontCatalogState saved = customFontCatalogStateFromRows(rows);
    final Map<String, List<Map<String, dynamic>>> legacy =
        customFontLegacyListsFromRows(rows);

    expect(saved.fonts.map((FontCatalogEntry font) => font.name), <String>[
      'Keep',
    ]);
    expect(
      saved.fontListForTarget(ReaderSettings.fontKeyBody).single['name'],
      'Keep',
    );
    expect(legacy[ReaderSettings.fontKeyBody]!.single['name'], 'Keep');
    expect(legacy[ReaderSettings.fontKeyAppUi], isEmpty);
    expect(legacy[ReaderSettings.fontKeyDictionary], isEmpty);

    final FontCatalogState deleted = customFontCatalogStateFromRows(
      <CustomFontCatalogRow>[],
    );
    final Map<String, List<Map<String, dynamic>>> deletedLegacy =
        customFontLegacyListsFromRows(<CustomFontCatalogRow>[]);

    expect(deleted.fonts, isEmpty);
    expect(deleted.targets[ReaderSettings.fontKeyBody], isEmpty);
    expect(deletedLegacy[ReaderSettings.fontKeyBody], isEmpty);
    expect(deletedLegacy[ReaderSettings.fontKeyAppUi], isEmpty);
    expect(deletedLegacy[ReaderSettings.fontKeyDictionary], isEmpty);
  });

  test(
    'font file deletion is skipped while another row still references it',
    () {
      final List<CustomFontCatalogRow> rows = <CustomFontCatalogRow>[
        CustomFontCatalogRow(
          id: 'font_1',
          name: 'Shared A',
          path: r'C:\fonts\shared.ttf',
          targetEnabled: <FontTarget, bool>{FontTarget.body: true},
        ),
        CustomFontCatalogRow(
          id: 'font_2',
          name: 'Shared B',
          path: r'C:\fonts\shared.ttf',
          targetEnabled: <FontTarget, bool>{FontTarget.dictionary: true},
        ),
      ];

      expect(
        customFontFileStillReferenced(rows, r'C:\fonts\shared.ttf'),
        isTrue,
      );
      expect(
        customFontFileStillReferenced(rows, r'C:\fonts\other.ttf'),
        isFalse,
      );
    },
  );

  group('推荐字体页多选', () {
    Future<List<RecommendedFont>?> openPage(
      WidgetTester tester, {
      Set<String> alreadyAdded = const <String>{},
    }) async {
      List<RecommendedFont>? result;
      await tester.pumpWidget(
        buildApp(
          Builder(
            builder: (BuildContext context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const ValueKey<String>('open'),
                  onPressed: () async {
                    result = await Navigator.push<List<RecommendedFont>>(
                      context,
                      MaterialPageRoute<List<RecommendedFont>>(
                        builder: (_) =>
                            RecommendedFontsPage(alreadyAdded: alreadyAdded),
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey<String>('open')));
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('进页就是勾选列表，没选东西时不显示批量栏', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 1400);
      addTearDown(tester.view.reset);

      await openPage(tester);
      expect(find.byType(Checkbox), findsWidgets);
      expect(find.byType(BatchActionBar), findsNothing, reason: '一条都没勾时底栏是多余的');
    });

    testWidgets('勾选多条后一次返回全部选中项（不再选一个就把整页弹掉）', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 1400);
      addTearDown(tester.view.reset);

      List<RecommendedFont>? picked;
      await tester.pumpWidget(
        buildApp(
          Builder(
            builder: (BuildContext context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const ValueKey<String>('open'),
                  onPressed: () async {
                    picked = await Navigator.push<List<RecommendedFont>>(
                      context,
                      MaterialPageRoute<List<RecommendedFont>>(
                        builder: (_) => const RecommendedFontsPage(
                          alreadyAdded: <String>{},
                        ),
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey<String>('open')));
      await tester.pumpAndSettle();

      final List<RecommendedFont> catalog = recommendedFontsCatalog;
      for (final RecommendedFont font in <RecommendedFont>[
        catalog[0],
        catalog[1],
      ]) {
        await tester.tap(
          find.byKey(ValueKey<String>('recommended-font-${font.name}')),
        );
        await tester.pumpAndSettle();
      }
      expect(find.byType(BatchActionBar), findsOneWidget);
      expect(find.text(t.batch_selected_count(n: 2)), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('recommended-fonts-download')),
      );
      await tester.pumpAndSettle();

      expect(picked, isNotNull);
      expect(picked!.map((RecommendedFont f) => f.name).toList(), <String>[
        catalog[0].name,
        catalog[1].name,
      ]);
    });

    testWidgets('已添加的字体不可勾选，也不被「全选」卷进来', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 1400);
      addTearDown(tester.view.reset);

      final List<RecommendedFont> catalog = recommendedFontsCatalog;
      final String addedName = catalog.first.name;
      List<RecommendedFont>? picked;
      await tester.pumpWidget(
        buildApp(
          Builder(
            builder: (BuildContext context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const ValueKey<String>('open'),
                  onPressed: () async {
                    picked = await Navigator.push<List<RecommendedFont>>(
                      context,
                      MaterialPageRoute<List<RecommendedFont>>(
                        builder: (_) => RecommendedFontsPage(
                          alreadyAdded: <String>{addedName},
                        ),
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey<String>('open')));
      await tester.pumpAndSettle();

      // 先勾一条别的把批量栏叫出来，再点全选。
      await tester.tap(
        find.byKey(ValueKey<String>('recommended-font-${catalog[1].name}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.batch_select_all));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('recommended-fonts-download')),
      );
      await tester.pumpAndSettle();

      expect(picked, isNotNull);
      expect(
        picked!.any((RecommendedFont f) => f.name == addedName),
        isFalse,
        reason: '已装的再下一遍只是白跑一趟下载 + 导入',
      );
      expect(picked!.length, catalog.length - 1);
    });
  });

  group('可变轴（详情面板）', () {
    const FontFileMetadata variable = FontFileMetadata(
      format: 'TTF',
      sizeBytes: 1024,
      variableWeightRange: (100, 900),
      axes: <FontVariationAxis>[
        FontVariationAxis(tag: 'wght', min: 100, defaultValue: 400, max: 900),
        FontVariationAxis(tag: 'opsz', min: 8, defaultValue: 14, max: 144),
        FontVariationAxis(tag: 'wdth', min: 50, defaultValue: 100, max: 150),
        FontVariationAxis(
          tag: 'XTRA',
          min: 323,
          defaultValue: 468,
          max: 603,
          hidden: true,
        ),
        FontVariationAxis(
          tag: 'BNCE',
          min: 0,
          defaultValue: 0,
          max: 1,
          name: 'Bounce',
        ),
      ],
    );

    FontLibraryEntryView variableEntry({FontFileMetadata? metadata}) =>
        FontLibraryEntryView(
          identity: 'Roboto Serif\u0000/fonts/RobotoSerif.ttf',
          name: 'Roboto Serif',
          isFile: true,
          path: '/fonts/RobotoSerif.ttf',
          family: null,
          state: FontSpecimenState.ready,
          targets: const <FontTarget>{FontTarget.body},
          metadata: metadata,
        );

    Future<List<Map<String, double>>> pumpPanel(
      WidgetTester tester, {
      FontFileMetadata? metadata,
      Map<String, double> axisValues = const <String, double>{},
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 2400);
      addTearDown(tester.view.reset);
      final List<Map<String, double>> emitted = <Map<String, double>>[];
      await tester.pumpWidget(
        buildApp(
          Scaffold(
            body: FontLibraryDetailPanel(
              entry: variableEntry(metadata: metadata),
              script: FontSampleScript.japanese,
              customSample: '',
              axisValues: axisValues,
              onAxisValuesChanged: emitted.add,
              onToggleTarget: (_) {},
              onDelete: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return emitted;
    }

    Finder axisRow(String tag) =>
        find.byKey(ValueKey<String>('font-detail-axis-$tag'));

    testWidgets('只列出字体真有的可调轴：不含字重轴与隐藏轴', (WidgetTester tester) async {
      await pumpPanel(tester, metadata: variable);

      expect(find.text(t.font_library_axes_title), findsOneWidget);
      expect(axisRow('opsz'), findsOneWidget);
      expect(axisRow('wdth'), findsOneWidget);
      expect(axisRow('BNCE'), findsOneWidget);
      expect(axisRow('wght'), findsNothing);
      expect(axisRow('XTRA'), findsNothing);
      // 注册轴用本地化名，自定义轴用字体 name 表里的名字。
      expect(find.textContaining(t.font_library_axis_opsz), findsOneWidget);
      expect(find.textContaining('Bounce'), findsOneWidget);
    });

    testWidgets('静态字体 / 读不出元数据：没有可变轴一节', (WidgetTester tester) async {
      await pumpPanel(tester);
      expect(find.text(t.font_library_axes_title), findsNothing);

      await pumpPanel(
        tester,
        metadata: const FontFileMetadata(format: 'TTF', sizeBytes: 1),
      );
      expect(find.text(t.font_library_axes_title), findsNothing);
    });

    testWidgets('opsz 默认自动：滑块只读；关掉自动后落成手动值，再打开即清除', (
      WidgetTester tester,
    ) async {
      final List<Map<String, double>> emitted = await pumpPanel(
        tester,
        metadata: variable,
      );
      final Finder auto = find.byKey(
        const ValueKey<String>('font-detail-axis-opsz-auto'),
      );
      final Finder slider = find.byKey(
        const ValueKey<String>('font-detail-axis-slider-opsz'),
      );
      expect(tester.widget<FushiSwitch>(auto).value, isTrue);
      expect(tester.widget<FushiSlider>(slider).onChanged, isNull);

      await tester.tap(auto);
      await tester.pumpAndSettle();
      // 自动档下显示的是样张字号（28）对应的位置，关掉自动就从那里起手动。
      expect(emitted.last, <String, double>{'opsz': 28});
      expect(tester.widget<FushiSwitch>(auto).value, isFalse);
      expect(tester.widget<FushiSlider>(slider).onChanged, isNotNull);

      await tester.tap(auto);
      await tester.pumpAndSettle();
      expect(emitted.last, isEmpty);
    });

    testWidgets('拖动只改草稿，松手才整份回传；重置把这根轴交还字体默认', (WidgetTester tester) async {
      final List<Map<String, double>> emitted = await pumpPanel(
        tester,
        metadata: variable,
        axisValues: const <String, double>{'opsz': 20},
      );
      final FushiSlider slider = tester.widget<FushiSlider>(
        find.byKey(const ValueKey<String>('font-detail-axis-slider-wdth')),
      );
      expect(slider.value, 100);
      slider.onChanged!(87.4);
      await tester.pump();
      expect(emitted, isEmpty);
      slider.onChangeEnd!(87.4);
      await tester.pump();
      expect(emitted.single, <String, double>{'opsz': 20, 'wdth': 87});

      final Finder reset = find.byKey(
        const ValueKey<String>('font-detail-axis-reset-wdth'),
      );
      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(emitted.last, <String, double>{'opsz': 20});
    });
  });

  test('目录行 ↔ 目录状态互转带着手动轴值走（改用途开关不冲掉轴设置）', () {
    const FontCatalogState state = FontCatalogState(
      fonts: <FontCatalogEntry>[
        FontCatalogEntry(
          id: 'font_1',
          name: 'Roboto Serif',
          path: '/fonts/RobotoSerif.ttf',
          axes: <String, double>{'opsz': 18, 'GRAD': 50},
        ),
        FontCatalogEntry(id: 'font_2', name: 'Klee One', path: null),
      ],
      targets: <String, List<FontTargetFont>>{
        ReaderSettings.fontKeyBody: <FontTargetFont>[
          FontTargetFont(fontId: 'font_1', enabled: true),
        ],
      },
    );
    final List<CustomFontCatalogRow> rows = customFontCatalogRowsFromState(
      state,
    );
    expect(rows.first.axes, <String, double>{'opsz': 18, 'GRAD': 50});
    rows.first.targetEnabled[FontTarget.dictionary] = true;
    final FontCatalogState saved = customFontCatalogStateFromRows(rows);
    expect(saved.fonts.first.axes, <String, double>{'opsz': 18, 'GRAD': 50});
    expect(saved.fonts.last.axes, isEmpty);
  });
}
