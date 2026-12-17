import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/dictionary/dictionary_file_health.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/dictionary_maintenance_service.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/dictionary_dialog_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_import_surface.dart';
import 'package:fushi/src/pages/implementations/dictionary_manager_panels.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';

/// 词典管理页（2026-10 M3 Expressive 重做）的真页面行为测试：不拉 Drift / 引擎，
/// 只把 AppModel 的词典读写面换成内存实现，验证两种布局、批量操作与三条排序
/// 路径（详情按钮 / 键盘 Alt+↑↓ / 拖拽由 FushiReorderableColumn 自己的测试覆盖）。
class _FakeAppModel extends AppModel {
  _FakeAppModel(this.store) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  final List<Dictionary> store;
  final List<String> deleted = <String>[];
  int orderWrites = 0;

  List<Dictionary> _sorted() =>
      List<Dictionary>.of(store)
        ..sort((Dictionary a, Dictionary b) => a.order.compareTo(b.order));

  List<Dictionary> _ofType(DictionaryType type) =>
      _sorted().where((Dictionary d) => d.type == type).toList();

  @override
  Map<String, DictionaryFormat> get dictionaryFormats =>
      <String, DictionaryFormat>{'yomichan': YomichanFormat.instance};

  @override
  Future<void> toggleDictionaryHidden(Dictionary dictionary) async {
    const String code = 'ja';
    dictionary.hiddenLanguages = dictionary.hiddenLanguages.contains(code)
        ? (List<String>.of(dictionary.hiddenLanguages)..remove(code))
        : <String>[...dictionary.hiddenLanguages, code];
  }

  @override
  Future<void> setDictionaryKanjiCardCollapseState(
    Dictionary dictionary,
    DictionaryCollapseState state,
  ) async {
    if (!dictionary.hasEmbeddedKanji) {
      return dictRepo.setDictionaryCollapseState(dictionary, 'ja', state);
    }
    final Map<String, String> metadata = Map<String, String>.of(
      dictionary.metadata,
    )..remove(kDictKanjiCollapseKey);
    if (state != DictionaryCollapseState.inherit) {
      metadata[kDictKanjiCollapseKey] = state.name;
    }
    final int index = store.indexWhere(
      (Dictionary d) => d.name == dictionary.name,
    );
    store[index] = dictionary.copyWith(metadata: metadata);
  }

  @override
  Future<void> updateDictionaryOrder(
    List<Dictionary> newDictionaries, {
    String? moved,
  }) async {
    orderWrites++;
    for (final Dictionary updated in newDictionaries) {
      store.firstWhere((Dictionary d) => d.name == updated.name).order =
          updated.order;
    }
  }

  @override
  DictionaryMaintenanceService get dictionaryMaintenance => _maintenance;
  late final DictionaryMaintenanceService _maintenance =
      _FakeAppModelMaintenance(this);

  @override
  late final DictionaryRepository dictRepo = _FakeAppModelDict(this);

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _FakeAppModelPrefs
            ? prefsRepo
            : _FakeAppModelPrefs(prefsRepo),
      );
}

/// 词典维护替身：删除落到 [_FakeAppModel.store]，并记进 [_FakeAppModel.deleted]。
class _FakeAppModelMaintenance extends DictionaryMaintenanceService {
  _FakeAppModelMaintenance(this._app) : super(_app, _app.dictionaryLookup);

  final _FakeAppModel _app;

  @override
  Future<void> deleteDictionary(Dictionary dictionary) async {
    _app.deleted.add(dictionary.name);
    _app.store.removeWhere((Dictionary d) => d.name == dictionary.name);
  }
}

/// [_FakeAppModel] 覆写的 [DictionaryRepository] 成员。
class _FakeAppModelDict extends Fake implements DictionaryRepository {
  _FakeAppModelDict(this._app);

  @override
  final ValueNotifier<Object?> installRecoveryFailure = ValueNotifier<Object?>(
    null,
  );

  final _FakeAppModel _app;

  @override
  Future<void> setDictionaryHidden(
    Dictionary dictionary,
    String languageCode,
    bool hidden,
  ) async {
    dictionary.hiddenLanguages = <String>[
      for (final String code in dictionary.hiddenLanguages)
        if (code != 'ja') code,
      if (hidden) 'ja',
    ];
  }

  @override
  Future<void> setDictionaryCollapseState(
    Dictionary dictionary,
    String languageCode,
    DictionaryCollapseState state,
  ) async {
    dictionary.expandedLanguages = state == DictionaryCollapseState.expanded
        ? <String>['ja']
        : <String>[];
    dictionary.collapsedLanguages = state == DictionaryCollapseState.collapsed
        ? <String>['ja']
        : <String>[];
  }

  @override
  Future<void> cycleDictionaryCollapseState(
    Dictionary dictionary,
    String languageCode,
  ) async {
    const String code = 'ja';
    switch (dictionary.collapseStateFor(JapaneseLanguage.instance)) {
      case DictionaryCollapseState.inherit:
        dictionary.expandedLanguages = <String>[code];
        dictionary.collapsedLanguages = <String>[];
      case DictionaryCollapseState.expanded:
        dictionary.expandedLanguages = <String>[];
        dictionary.collapsedLanguages = <String>[code];
      case DictionaryCollapseState.collapsed:
        dictionary.expandedLanguages = <String>[];
        dictionary.collapsedLanguages = <String>[];
    }
  }

  @override
  List<Dictionary> get dictionaries => _app._sorted();

  @override
  List<Dictionary> get termDictionaries => _app._ofType(DictionaryType.term);

  @override
  List<Dictionary> get kanjiDictionaries => _app._ofType(DictionaryType.kanji);

  @override
  List<Dictionary> get kanjiSectionDictionaries =>
      kanjiSectionDictionariesOf(_app._sorted());

  @override
  List<Dictionary> get freqDictionaries =>
      _app._ofType(DictionaryType.frequency);

  @override
  List<Dictionary> get pitchDictionaries => _app._ofType(DictionaryType.pitch);

  // 没配服务器：服务器托管词典为空（真 AppModel 的 dictRepo 在这里没初始化）。
  @override
  List<RemoteDictionary> get remoteDictionaries => const <RemoteDictionary>[];

  // 没配服务器：没有同名目录行可镜像（真 AppModel 走 dictRepo，这里未初始化）。
  @override
  Future<void> setCatalogRowsHiddenNamed(String name, bool hidden) async {}

  /// 与 `DictionaryRepository.setDictionaryLanguageOverride` 同一语义：只改语言，
  /// 不动任何序号（语言只是标签，拍板台 zBzX4B7037）。
  @override
  Future<void> setDictionaryLanguageOverride(
    Dictionary dictionary,
    String? language,
  ) async {
    _app.store
            .firstWhere((Dictionary d) => d.name == dictionary.name)
            .languageOverride =
        language;
  }
}

/// [_FakeAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _FakeAppModelPrefs extends PreferencesRepository {
  _FakeAppModelPrefs(super.base) : super.sharing();

  @override
  DictionaryUpdateInterval get dictionaryUpdateInterval =>
      DictionaryUpdateInterval.weekly;

  @override
  bool get autoUpdateDictionaries => false;

  @override
  DateTime? get lastDictionaryUpdateAt => null;
}

List<Dictionary> _sampleDictionaries() => <Dictionary>[
  Dictionary(
    name: 'JMdict',
    formatKey: 'yomichan',
    order: 0,
    metadata: const <String, String>{'revision': 'jmdict4'},
  ),
  Dictionary(
    name: '三省堂国語辞典 第七版',
    formatKey: 'yomichan',
    order: 1,
    metadata: const <String, String>{'revision': 'v7'},
  ),
  Dictionary(
    name: '大辞林',
    formatKey: 'yomichan',
    order: 2,
    hiddenLanguages: const <String>['ja'],
  ),
  Dictionary(
    name: 'JPDB Frequency',
    formatKey: 'yomichan',
    order: 3,
    type: DictionaryType.frequency,
  ),
];

List<String> _termOrder(_FakeAppModel model) =>
    model.dictRepo.termDictionaries.map((Dictionary d) => d.name).toList();

Future<_FakeAppModel> _pumpPage(
  WidgetTester tester, {
  required Size size,
  List<Dictionary>? dictionaries,
  TargetPlatform platform = TargetPlatform.windows,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final _FakeAppModel model = _FakeAppModel(
    dictionaries ?? _sampleDictionaries(),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appProvider.overrideWith((ref) => model)],
      child: TranslationProvider(
        child: MaterialApp(
          theme: buildFushiFallbackTheme(
            Brightness.light,
          ).copyWith(platform: platform),
          home: const DictionaryDialogPage(),
        ),
      ),
    ),
  );
  await tester.pump();
  await _settle(tester);
  return model;
}

/// 推过转场：AnimatedSwitcher / sheet 的旧子树要在动画结束后的下一帧才摘掉。
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pump();
}

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  testWidgets('wide window: list plus detail side pane', (
    WidgetTester tester,
  ) async {
    final _FakeAppModel model = await _pumpPage(
      tester,
      size: const Size(1280, 800),
    );

    expect(tester.takeException(), isNull);
    expect(dictionaryManagerUsesSplitLayout(1280), isTrue);
    // 未选中：右侧是概览（四类计数 + 自动更新）。
    expect(find.byKey(const ValueKey<String>('dict-overview')), findsOneWidget);
    expect(find.text('JMdict'), findsOneWidget);
    // 行尾不再堆改名 / 更新 / 语言 / 删除图标：这些只在详情里。
    expect(
      find.byKey(const ValueKey<String>('dict_rename_JMdict')),
      findsNothing,
    );

    await tester.tap(find.text('三省堂国語辞典 第七版'));
    await _settle(tester);
    expect(
      find.byKey(const ValueKey<String>('dict-detail-三省堂国語辞典 第七版')),
      findsOneWidget,
    );
    expect(find.byType(DictionaryManagerOverview), findsNothing);

    // 详情里的「移到最前」：最终下标语义，写一次顺序。
    await tester.tap(
      find.byKey(const ValueKey<String>('dict-detail-move-top')),
    );
    await _settle(tester);
    expect(model.orderWrites, 1);
    expect(_termOrder(model), <String>['三省堂国語辞典 第七版', 'JMdict', '大辞林']);

    // 详情里的开关：关掉 = 查词时隐藏。
    await tester.tap(
      find.byKey(const ValueKey<String>('dict-detail-enabled-三省堂国語辞典 第七版')),
    );
    await _settle(tester);
    expect(model.dictRepo.dictionaries.first.isTermHidden, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'BUG-3573 + 6uasoIUvSR: the kanji section collapse control of a mixed '
    'dictionary edits its kanji cards, never the term part',
    (WidgetTester tester) async {
      final _FakeAppModel model = await _pumpPage(
        tester,
        size: const Size(1280, 800),
        dictionaries: <Dictionary>[
          Dictionary(
            name: 'Mixed',
            formatKey: 'yomichan',
            order: 0,
            metadata: const <String, String>{kDictHasKanjiKey: 'true'},
          ),
          Dictionary(
            name: 'KANJIDIC',
            formatKey: 'yomichan',
            order: 1,
            type: DictionaryType.kanji,
          ),
        ],
      );
      const ValueKey<String> collapseKey = ValueKey<String>(
        'dict-detail-collapse-Mixed',
      );
      const ValueKey<String> rowCollapseKey = ValueKey<String>(
        'dict-row-collapse-Mixed',
      );
      Dictionary mixed() =>
          model.store.firstWhere((Dictionary d) => d.name == 'Mixed');

      // 「术语」分区：混合词典的术语部分照常有折叠控件（行内钮 + 详情分段）。
      expect(find.byKey(rowCollapseKey), findsOneWidget);
      await tester.tap(find.text('Mixed'));
      await _settle(tester);
      expect(find.byKey(collapseKey), findsOneWidget);

      // 「汉字」分区：同一本的汉字部分也有折叠控件（汉字卡默认折叠成一行，逐本三态），
      // 改的是汉字部分自己的状态。切分区时详情侧板仍停在这本。
      await tester.tap(find.textContaining(t.dictionary_section_kanji));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('dict-detail-Mixed')),
        findsOneWidget,
      );
      expect(find.byKey(collapseKey), findsOneWidget);
      expect(find.byKey(rowCollapseKey), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('dict-row-collapse-KANJIDIC')),
        findsOneWidget,
        reason: '纯 kanji 词典同样可设汉字卡的默认展示',
      );

      await tester.tap(find.byKey(rowCollapseKey));
      await _settle(tester);
      expect(
        mixed().kanjiCardCollapseStateFor(JapaneseLanguage.instance),
        DictionaryCollapseState.expanded,
      );
      expect(
        mixed().collapseStateFor(JapaneseLanguage.instance),
        DictionaryCollapseState.inherit,
        reason: '汉字分区的控件不能改到术语部分',
      );
      expect(tester.takeException(), isNull);
    },
  );

  group('BUG-5489: registered dictionaries whose files are gone', () {
    tearDown(() {
      DictionaryFileHealthMonitor.instance.value = DictionaryFileHealth.healthy;
    });

    testWidgets(
      'missing files: banner, row tag, and re-import / delete in the detail',
      (WidgetTester tester) async {
        DictionaryFileHealthMonitor.instance.value = const DictionaryFileHealth(
          issues: <String, DictionaryFileIssue>{
            'JMdict': DictionaryFileIssue.missing,
          },
          lookupTermTotal: 3,
          lookupTermMissing: 1,
        );
        await _pumpPage(tester, size: const Size(1280, 800));
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('dict-file-health-banner')),
          findsOneWidget,
        );
        expect(
          find.text(t.dictionary_files_list_banner_missing(n: 1)),
          findsOneWidget,
        );
        expect(find.byType(DictionaryFileIssueTag), findsOneWidget);

        await tester.tap(find.text('JMdict'));
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('dict-detail-file-issue-JMdict')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('dict-file-issue-reimport')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('dict-file-issue-delete')),
          findsOneWidget,
        );
        // 行标签 + 详情标题下的标签。
        expect(find.byType(DictionaryFileIssueTag), findsNWidgets(2));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('files back: banner and tags disappear without a reload', (
      WidgetTester tester,
    ) async {
      DictionaryFileHealthMonitor.instance.value = const DictionaryFileHealth(
        issues: <String, DictionaryFileIssue>{
          'JMdict': DictionaryFileIssue.missing,
        },
      );
      await _pumpPage(tester, size: const Size(1280, 800));
      expect(find.byType(DictionaryFileIssueTag), findsOneWidget);
      DictionaryFileHealthMonitor.instance.value = DictionaryFileHealth.healthy;
      await _settle(tester);
      expect(find.byType(DictionaryFileIssueTag), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('dict-file-health-banner')),
        findsNothing,
      );
    });

    testWidgets(
      'unreadable (storage unavailable): explained, no delete offered in the '
      'notice — Apple design too',
      (WidgetTester tester) async {
        DictionaryFileHealthMonitor.instance.value = const DictionaryFileHealth(
          issues: <String, DictionaryFileIssue>{
            'JMdict': DictionaryFileIssue.unreadable,
          },
        );
        await _pumpPage(
          tester,
          size: const Size(400, 860),
          platform: TargetPlatform.iOS,
        );
        expect(tester.takeException(), isNull);
        expect(
          find.text(t.dictionary_files_list_banner_unreadable(n: 1)),
          findsOneWidget,
        );
        await tester.tap(find.text('JMdict'));
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('dict-detail-file-issue-JMdict')),
          findsOneWidget,
        );
        expect(find.text(t.dictionary_files_unreadable_detail), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('dict-file-issue-delete')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('dict-file-issue-reimport')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  testWidgets('narrow window: card list opens a bottom sheet', (
    WidgetTester tester,
  ) async {
    final _FakeAppModel model = await _pumpPage(
      tester,
      size: const Size(400, 860),
      platform: TargetPlatform.android,
    );

    expect(tester.takeException(), isNull);
    expect(find.byType(DictionaryManagerOverview), findsNothing);
    // 窄屏也用分段筛选（不再是要点开的下拉框），每段带本数。
    expect(find.text('Term 3'), findsOneWidget);
    expect(find.text('Frequency 1'), findsOneWidget);
    // 主操作一步可达。
    expect(find.text('Import dictionary'), findsWidgets);

    await tester.tap(find.text('JMdict'));
    await _settle(tester);
    expect(find.byType(DictionaryManagerDetail), findsOneWidget);

    // sheet 里下移：页面重排后 sheet 内容跟着刷新（位置文案变成第 2 位）。
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('dict-detail-move-down')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('dict-detail-move-down')),
    );
    await _settle(tester);
    expect(_termOrder(model).indexOf('JMdict'), 1);
    expect(find.text('Position 2 / 3'), findsOneWidget);

    // 切到词频：行与计数跟着走。
    Navigator.of(tester.element(find.byType(DictionaryManagerDetail))).pop();
    await _settle(tester);
    await tester.ensureVisible(find.text('Frequency 1'));
    await tester.tap(find.text('Frequency 1'));
    await _settle(tester);
    expect(find.text('JPDB Frequency'), findsOneWidget);
    expect(find.text('JMdict'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('batch selection enables, disables and deletes', (
    WidgetTester tester,
  ) async {
    final _FakeAppModel model = await _pumpPage(
      tester,
      size: const Size(1280, 800),
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('dict-selection-toggle')),
    );
    await _settle(tester);
    expect(
      find.byKey(const ValueKey<String>('dict-batch-bar')),
      findsOneWidget,
    );

    // 多选态点行 = 勾选，不开详情。
    await tester.tap(find.text('JMdict'));
    await tester.tap(find.text('三省堂国語辞典 第七版'));
    await _settle(tester);
    expect(find.text('2 selected'), findsOneWidget);
    expect(find.byType(DictionaryManagerDetail), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('dict-batch-disable')));
    await _settle(tester);
    final Map<String, bool> hidden = <String, bool>{
      for (final Dictionary d in model.dictRepo.termDictionaries)
        d.name: d.isTermHidden,
    };
    expect(hidden, <String, bool>{
      'JMdict': true,
      '三省堂国語辞典 第七版': true,
      '大辞林': true,
    });

    // 全选 + 启用：原本就停用的「大辞林」也一起启用。
    await tester.tap(find.text('All'));
    await _settle(tester);
    expect(find.text('3 selected'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('dict-batch-enable')));
    await _settle(tester);
    expect(
      model.dictRepo.termDictionaries.where((Dictionary d) => d.isTermHidden),
      isEmpty,
    );

    // 反选清空后再勾一本删除：一次确认，逐本走 deleteDictionary。
    await tester.tap(find.text('Invert'));
    await _settle(tester);
    await tester.tap(find.text('大辞林'));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey<String>('dict-batch-delete')));
    await _settle(tester);
    expect(find.text('Delete 1 dictionaries?'), findsOneWidget);
    await tester.tap(find.text('Delete').last);
    await _settle(tester);
    await _settle(tester);
    expect(model.deleted, <String>['大辞林']);
    // 删完退出多选。
    expect(find.byKey(const ValueKey<String>('dict-batch-bar')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Alt+Down moves the focused row and focus follows it', (
    WidgetTester tester,
  ) async {
    final _FakeAppModel model = await _pumpPage(
      tester,
      size: const Size(1280, 800),
    );

    Focus.of(tester.element(find.text('JMdict'))).requestFocus();
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pump();

    // 连按两次：焦点跟着 JMdict 走，所以第二次仍挪的是它。
    expect(_termOrder(model), <String>['三省堂国語辞典 第七版', '大辞林', 'JMdict']);
    expect(model.orderWrites, 2);
    final FocusNode? focused = FocusManager.instance.primaryFocus;
    expect(focused, isNotNull);
    expect(
      find.descendant(
        of: find.byElementPredicate(
          (Element e) => identical(e, focused!.context),
        ),
        matching: find.text('JMdict'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('no dictionaries: empty state puts import and download upfront', (
    WidgetTester tester,
  ) async {
    await _pumpPage(
      tester,
      size: const Size(400, 860),
      dictionaries: <Dictionary>[],
      platform: TargetPlatform.android,
    );
    // IM23：与库页导入面同一套引导首块 + 方式块（导入词典 / 导入文件夹词典 /
    // 下载推荐词典）。文件夹词典的门是 `!Platform.isIOS`（宿主测试机不是 iOS）。
    expect(find.byType(DictionaryImportEmptySurface), findsOneWidget);
    expect(find.text(t.dictionaries_menu_empty), findsOneWidget);
    for (final String id in <String>[
      'dict-import-files',
      'dict-import-folder',
      'dict-download',
    ]) {
      expect(
        find.byKey(ValueKey<String>('import-method-$id')),
        findsOneWidget,
        reason: id,
      );
    }
    expect(tester.takeException(), isNull);
  });
  // ── 移到第几位 ─────────────────────────────────────────────────────────

  List<Dictionary> sixTerms() => <Dictionary>[
    for (int i = 0; i < 6; i++)
      Dictionary(name: 'Dict ${i + 1}', formatKey: 'yomichan', order: i),
  ];

  Future<void> openMoveTo(WidgetTester tester, String name) async {
    await tester.tap(find.text(name));
    await _settle(tester);
    final Finder row = find.byKey(
      const ValueKey<String>('dict-detail-move-to'),
    );
    await tester.ensureVisible(row);
    await tester.tap(row);
    await _settle(tester);
    expect(find.byType(DictionaryPositionDialog), findsOneWidget);
  }

  Finder positionField() => find.descendant(
    of: find.byKey(const ValueKey<String>('dict-position-field')),
    matching: find.byType(EditableText),
  );

  test(
    'parseDictionaryPosition clamps out of range and rejects non-numbers',
    () {
      expect(parseDictionaryPosition('5', 6), 5);
      expect(parseDictionaryPosition(' 0 ', 6), 1);
      expect(parseDictionaryPosition('-3', 6), 1);
      expect(parseDictionaryPosition('99', 6), 6);
      expect(parseDictionaryPosition('', 6), isNull);
      expect(parseDictionaryPosition('abc', 6), isNull);
    },
  );

  testWidgets('move the first dictionary to position 5; focus follows it', (
    WidgetTester tester,
  ) async {
    final _FakeAppModel model = await _pumpPage(
      tester,
      size: const Size(1280, 800),
      dictionaries: sixTerms(),
    );
    await openMoveTo(tester, 'Dict 1');

    await tester.enterText(positionField(), '5');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);

    expect(find.byType(DictionaryPositionDialog), findsNothing);
    expect(model.orderWrites, 1);
    expect(_termOrder(model), <String>[
      'Dict 2',
      'Dict 3',
      'Dict 4',
      'Dict 5',
      'Dict 1',
      'Dict 6',
    ]);
    // 详情跟着刷新，焦点落在移动后的那一行。
    expect(find.text('Position 5 / 6'), findsOneWidget);
    final FocusNode? focused = FocusManager.instance.primaryFocus;
    expect(
      find.descendant(
        of: find.byElementPredicate(
          (Element e) => identical(e, focused!.context),
        ),
        matching: find.text('Dict 1'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('arrow keys step the position inside the field', (
    WidgetTester tester,
  ) async {
    final _FakeAppModel model = await _pumpPage(
      tester,
      size: const Size(1280, 800),
      dictionaries: sixTerms(),
    );
    await openMoveTo(tester, 'Dict 1');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(tester.widget<EditableText>(positionField()).controller.text, '3');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(_termOrder(model).indexOf('Dict 1'), 2);
  });

  testWidgets('out-of-range input is clamped; non-numbers are rejected', (
    WidgetTester tester,
  ) async {
    final _FakeAppModel model = await _pumpPage(
      tester,
      size: const Size(1280, 800),
      dictionaries: sixTerms(),
    );
    await openMoveTo(tester, 'Dict 2');

    // 非数字：确认置灰、回车不提交。
    await tester.enterText(positionField(), 'abc');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(find.byType(DictionaryPositionDialog), findsOneWidget);
    expect(model.orderWrites, 0);

    // 越界：提示夹到最后一位，提交即移到末尾。
    await tester.enterText(positionField(), '99');
    await _settle(tester);
    expect(find.text('Out of range — will move to position 6'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(_termOrder(model).last, 'Dict 2');
    expect(model.orderWrites, 1);
  });

  testWidgets('cancel leaves the order unchanged', (WidgetTester tester) async {
    final _FakeAppModel model = await _pumpPage(
      tester,
      size: const Size(1280, 800),
      dictionaries: sixTerms(),
    );
    await openMoveTo(tester, 'Dict 1');
    await tester.enterText(positionField(), '4');
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(find.byType(DictionaryPositionDialog), findsNothing);
    expect(model.orderWrites, 0);
    expect(_termOrder(model).first, 'Dict 1');
  });

  testWidgets('batch bar offers move-to only with exactly one selected', (
    WidgetTester tester,
  ) async {
    final _FakeAppModel model = await _pumpPage(
      tester,
      size: const Size(1280, 800),
      dictionaries: sixTerms(),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('dict-selection-toggle')),
    );
    await _settle(tester);
    FushiIconButton moveButton() => tester.widget<FushiIconButton>(
      find.byKey(const ValueKey<String>('dict-batch-move-to')),
    );
    expect(moveButton().enabled, isFalse);

    // PR #3515 后行高 / 页头变高，1280×800 下第六行落在左列视口之外（被批量栏
    // 上沿裁掉，tap 命中不到）：先把它滚进视口再点。
    await tester.ensureVisible(find.text('Dict 6'));
    await _settle(tester);
    await tester.tap(find.text('Dict 6'));
    await _settle(tester);
    expect(moveButton().enabled, isTrue);
    await tester.tap(find.text('Dict 1'));
    await _settle(tester);
    expect(moveButton().enabled, isFalse);
    await tester.tap(find.text('Dict 1'));
    await _settle(tester);

    await tester.tap(find.byKey(const ValueKey<String>('dict-batch-move-to')));
    await _settle(tester);
    await tester.enterText(positionField(), '1');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(_termOrder(model).first, 'Dict 6');
  });

  group('language tags and filter (zBzX4B7037)', () {
    List<Dictionary> mixedLanguages() => <Dictionary>[
      Dictionary(
        name: 'JMdict',
        formatKey: 'yomichan',
        order: 0,
        metadata: const <String, String>{'sourceLanguage': 'ja'},
      ),
      Dictionary(
        name: 'OALDPE',
        formatKey: 'yomichan',
        order: 1,
        metadata: const <String, String>{'sourceLanguage': 'en'},
      ),
      Dictionary(
        name: '大辞林',
        formatKey: 'yomichan',
        order: 2,
        metadata: const <String, String>{'sourceLanguage': 'ja'},
      ),
      Dictionary(name: 'local-pack', formatKey: 'yomichan', order: 3),
    ];

    double rowTop(WidgetTester tester, String name) => tester
        .getTopLeft(find.byKey(ValueKey<String>('dict-row-switch-$name')))
        .dy;

    Finder rowLanguageTag(String name, String label) => find.descendant(
      of: find.byKey(ValueKey<String>('dict-row-language-$name')),
      matching: find.text(label),
    );

    testWidgets('mixed languages: one list in lookup order, a language tag on '
        'labelled rows and a language filter bar', (WidgetTester tester) async {
      await _pumpPage(
        tester,
        size: const Size(1280, 800),
        dictionaries: mixedLanguages(),
      );
      expect(tester.takeException(), isNull);
      // 不再按语言分组：从上到下就是全局查词顺序。
      expect(rowTop(tester, 'JMdict'), lessThan(rowTop(tester, 'OALDPE')));
      expect(rowTop(tester, 'OALDPE'), lessThan(rowTop(tester, '大辞林')));
      expect(rowTop(tester, '大辞林'), lessThan(rowTop(tester, 'local-pack')));
      expect(rowLanguageTag('JMdict', '日本語 (ja)'), findsOneWidget);
      expect(rowLanguageTag('OALDPE', 'English (en)'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('dict-row-language-local-pack')),
        findsNothing,
      );
      for (final String id in <String>['all', 'ja', 'en', 'unset']) {
        expect(
          find.byKey(ValueKey<String>('dict-language-filter-$id')),
          findsOneWidget,
          reason: 'filter chip $id',
        );
      }
    });

    testWidgets('a single language shows no tags and no filter bar', (
      WidgetTester tester,
    ) async {
      // 全部未标注语言。
      await _pumpPage(tester, size: const Size(1280, 800));
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey<String>('dict-language-filter-bar')),
        findsNothing,
      );
      // 全部日语。
      await _pumpPage(
        tester,
        size: const Size(1280, 800),
        dictionaries: <Dictionary>[
          for (final Dictionary d in mixedLanguages())
            if (d.name != 'OALDPE' && d.name != 'local-pack') d,
        ],
      );
      expect(
        find.byKey(const ValueKey<String>('dict-language-filter-bar')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('dict-row-language-JMdict')),
        findsNothing,
      );
      expect(find.text('JMdict'), findsOneWidget);
      expect(find.text('大辞林'), findsOneWidget);
    });

    testWidgets('Alt+Down moves across languages: a labelled dictionary goes '
        'below unlabelled ones (feedback)', (WidgetTester tester) async {
      final _FakeAppModel model = await _pumpPage(
        tester,
        size: const Size(1280, 800),
        dictionaries: mixedLanguages(),
      );
      Focus.of(tester.element(find.text('JMdict'))).requestFocus();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      for (int i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(model.orderWrites, 3);
      expect(_termOrder(model), <String>[
        'OALDPE',
        '大辞林',
        'local-pack',
        'JMdict',
      ]);
    });

    testWidgets('the language filter narrows the list; moving inside it hops '
        'over hidden rows in the full order', (WidgetTester tester) async {
      final _FakeAppModel model = await _pumpPage(
        tester,
        size: const Size(1280, 800),
        dictionaries: mixedLanguages(),
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('dict-language-filter-ja')),
      );
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('dict-row-switch-JMdict')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('dict-row-switch-大辞林')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('dict-row-switch-OALDPE')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('dict-row-switch-local-pack')),
        findsNothing,
      );

      Focus.of(tester.element(find.text('JMdict').first)).requestFocus();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      expect(model.orderWrites, 1);
      // 筛选后挪一格 = 越过屏幕上相邻的 大辞林；被筛掉的 OALDPE 不受影响。
      expect(_termOrder(model), <String>[
        'OALDPE',
        '大辞林',
        'JMdict',
        'local-pack',
      ]);

      await tester.tap(
        find.byKey(const ValueKey<String>('dict-language-filter-unset')),
      );
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('dict-row-switch-local-pack')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('dict-row-switch-JMdict')),
        findsNothing,
      );
    });

    testWidgets('changing a dictionary language keeps its position and '
        'updates its tag', (WidgetTester tester) async {
      final _FakeAppModel model = await _pumpPage(
        tester,
        size: const Size(1280, 800),
        dictionaries: mixedLanguages(),
      );
      await tester.tap(find.text('JMdict'));
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('dict-detail-language-JMdict')),
      );
      await _settle(tester);
      await tester.tap(find.text('English (en)').last);
      await _settle(tester);

      expect(_termOrder(model), <String>[
        'JMdict',
        'OALDPE',
        '大辞林',
        'local-pack',
      ]);
      expect(rowLanguageTag('JMdict', 'English (en)'), findsOneWidget);
      expect(rowTop(tester, 'JMdict'), lessThan(rowTop(tester, 'OALDPE')));
    });
  });
}
