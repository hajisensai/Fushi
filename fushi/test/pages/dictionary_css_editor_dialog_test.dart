import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi/src/dictionary/dict_style_rules.dart';
import 'package:fushi/src/pages/implementations/dict_style_visual_editor.dart';
import 'package:fushi/src/pages/implementations/dictionary_settings_dialog_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/fake_anki_repository.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/glass_unwrap.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/real_until.dart';

final Provider<ProfileDraftCoordinator> _testProfileDraftCoordinatorProvider =
    Provider<ProfileDraftCoordinator>((ref) => ProfileDraftCoordinator());

class _FakeCssAppModel extends AppModel {
  _FakeCssAppModel()
    : _dictionaries = [
        Dictionary(name: 'JMdict', formatKey: 'yomichan', order: 0),
        Dictionary(
          name: 'Very long dictionary name that must not overflow dialogs',
          formatKey: 'yomichan',
          order: 1,
        ),
      ],
      super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  final List<Dictionary> _dictionaries;
  final Map<String, String> savedCustomCss = <String, String>{};
  final Map<int, String> _savedGlobalCssByProfile = <int, String>{
    1: '.glossary-content { font-size: 18px; }',
  };
  int activeProfileId = 1;

  String get savedGlobalCss => _savedGlobalCssByProfile[activeProfileId] ?? '';

  set savedGlobalCss(String value) {
    _savedGlobalCssByProfile[activeProfileId] = value;
  }

  void switchToProfile(int profileId, {required String globalCss}) {
    activeProfileId = profileId;
    _savedGlobalCssByProfile.putIfAbsent(profileId, () => globalCss);
  }

  String globalCssForProfile(int profileId) =>
      _savedGlobalCssByProfile[profileId] ?? '';

  List<DictStyleRule> savedStyleRules = <DictStyleRule>[];

  @override
  List<DictStyleRule> get dictStyleRules => savedStyleRules;

  @override
  Future<void> saveDictStyleRules(List<DictStyleRule> rules) async {
    savedStyleRules = rules;
    // 与真 AppModel.saveDictStyleRules 同样通知监听者（编辑器靠它跟随刷新）。
    notifyListeners();
  }

  /// 没接库的用例（不开库会话）也读到覆写的词典成员：退到建在永不打开的底库上的覆写版。
  @override
  DictionaryRepository get dictRepo =>
      databaseSessionForTesting == null ? _unwiredDict : super.dictRepo;

  late final _FakeCssAppModelDict _unwiredDict = _FakeCssAppModelDict(
    unwiredTestDatabase(),
    this,
  );

  @override
  void wireDatabaseForTesting(
    FushiDatabase db, {
    DictionaryRepository? dictionaryRepository,
  }) => super.wireDatabaseForTesting(
    db,
    dictionaryRepository:
        dictionaryRepository ??
        _FakeCssAppModelDict(
          db,
          this,
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
  );

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _FakeCssAppModelPrefs
            ? prefsRepo
            : _FakeCssAppModelPrefs(prefsRepo, this),
      );
}

/// [_FakeCssAppModel] 覆写的 [DictionaryRepository] 成员（接库时注入这一代的库会话，其余照真仓库）。
class _FakeCssAppModelDict extends DictionaryRepository {
  _FakeCssAppModelDict(
    super.db,
    this._app, {
    super.onHistoryLoaded,
    super.isLowMemory,
  });

  final _FakeCssAppModel _app;

  @override
  List<Dictionary> get dictionaries => _app._dictionaries;
}

/// [_FakeCssAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _FakeCssAppModelPrefs extends PreferencesRepository {
  _FakeCssAppModelPrefs(super.base, this._app) : super.sharing();

  final _FakeCssAppModel _app;

  @override
  String get globalDictCSS => _app.savedGlobalCss;

  @override
  Map<String, String> get customDictCSS => _app.savedCustomCss;

  @override
  String getCustomCSSForDict(String dictName) =>
      _app.savedCustomCss[dictName] ?? '';

  @override
  Future<void> setCustomCSSForDict(String dictName, String css) async {
    _app.savedCustomCss[dictName] = css;
  }

  @override
  Future<void> setGlobalDictCSS(String css) async {
    _app.savedGlobalCss = css;
  }
}

class _GatedProfileRepository extends ProfileRepository {
  _GatedProfileRepository(FushiDatabase db) : super(db, FakeAnkiRepository());

  int? pausedApplyProfileId;
  int? activeIdInsideApply;
  final Completer<void> pausedApplyStarted = Completer<void>();
  final Completer<void> continuePausedApply = Completer<void>();
  final Completer<void> deleteStarted = Completer<void>();
  final Completer<void> importStarted = Completer<void>();

  @override
  Future<void> applyProfile(int profileId) async {
    if (profileId == pausedApplyProfileId && !pausedApplyStarted.isCompleted) {
      activeIdInsideApply = await getActiveProfileId();
      pausedApplyStarted.complete();
      await continuePausedApply.future;
    }
    await super.applyProfile(profileId);
  }

  @override
  Future<void> deleteProfile(int id) async {
    if (!deleteStarted.isCompleted) {
      deleteStarted.complete();
    }
    await super.deleteProfile(id);
  }

  @override
  Future<int> importProfileFromJson(
    String json, {
    ProfileImportMode mode = ProfileImportMode.createNew,
    int? targetProfileId,
  }) async {
    if (!importStarted.isCompleted) {
      importStarted.complete();
    }
    return super.importProfileFromJson(
      json,
      mode: mode,
      targetProfileId: targetProfileId,
    );
  }
}

Future<({int profileA, int profileB})> _seedTwoProfiles(
  FushiDatabase db,
  _GatedProfileRepository repo,
) async {
  await repo.ensureDefaultProfile();
  final int profileA = await repo.getActiveProfileId();
  await db.setPref('global_dict_css', '.profile-a-stored { color: orange; }');
  await repo.snapshotCurrentSettings(profileA);

  final int profileB = await repo.createProfile('Profile B');
  await db.setPref('global_dict_css', '.profile-b-stored { color: blue; }');
  await repo.snapshotCurrentSettings(profileB);

  await repo.setActiveProfileId(profileA);
  await repo.applyProfile(profileA);
  return (profileA: profileA, profileB: profileB);
}

Future<Widget> _buildApp(
  WidgetTester tester, {
  required AppModel appModel,
  required Widget home,
  bool overrideProfileDraftCoordinator = true,
}) async {
  // 弹窗读模块可见性等偏好：生产只在初始化完成后可达，那时偏好已装载。
  await ensureMemoryPrefs(appModel, tester: tester);
  return ProviderScope(
    overrides: [
      appProvider.overrideWith((ref) => appModel),
      platformServicesProvider.overrideWithValue(testPlatformServices()),
      if (overrideProfileDraftCoordinator)
        profileDraftCoordinatorProvider.overrideWith(
          (ref) => ref.watch(_testProfileDraftCoordinatorProvider),
        ),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF386A58)),
        ),
        home: home,
      ),
    ),
  );
}

class _CssDialogLauncher extends StatelessWidget {
  const _CssDialogLauncher({this.resolveAiProvider, this.aiClientFactory});

  /// 「让 AI 帮忙」的注入缝；不传 = 与生产路径同形（对话框自己从 AppModel 解析）。
  final DictStyleAiProviderResolver? resolveAiProvider;
  final DictStyleAiClientFactory? aiClientFactory;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () {
            showAppDialog<void>(
              context: context,
              builder: (_) => DictCssEditorDialog(
                previewBuilder: _stubPreview,
                resolveAiProvider: resolveAiProvider,
                aiClientFactory: aiClientFactory,
              ),
            );
          },
          child: const Text('打开 CSS'),
        ),
      ),
    );
  }
}

/// 可视化页的预览是真 InAppWebView，widget 测试跑不了平台视图；用桩替掉。
/// 桩把收到的 CSS 原样贴出来，顺带成为「预览确实吃到了当前草稿」的断言点。
Widget _stubPreview(
  BuildContext context,
  String css,
  DictStylePart highlightPart,
  ValueChanged<DictStylePart> onPickPart,
) {
  return Center(child: Text('PREVIEW_CSS:$css', maxLines: 100));
}

/// 对话框默认落在「可视化」页；要摸手写 CSS 文本框得先切过去。
Future<void> _switchToCodeTab(WidgetTester tester) async {
  await tester.tap(find.text(t.dict_style_tab_code));
  await tester.pumpAndSettle();
}

Finder _cssEditorField() {
  return find.byWidgetPredicate(
    (widget) => widget is TextField && widget.expands,
  );
}

void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.zhCn);
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test(
    'Profile change finishes before an intermediate draft can Save',
    () async {
      final ProfileDraftCoordinator coordinator = ProfileDraftCoordinator();
      final Completer<void> changeStarted = Completer<void>();
      final Completer<void> finishChange = Completer<void>();
      bool wroteDraft = false;

      final Future<void> change = coordinator.runProfileChange(() async {
        changeStarted.complete();
        await finishChange.future;
      });
      await changeStarted.future;
      final Object intermediateScope = coordinator.draftScope;

      final Future<bool> save = coordinator.saveDraftIfCurrent(
        intermediateScope,
        () async {
          wroteDraft = true;
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(wroteDraft, isFalse);

      finishChange.complete();
      await change;
      expect(await save, isFalse);
      expect(wroteDraft, isFalse);
    },
  );

  test('Profile change waits for an in-flight draft Save', () async {
    final ProfileDraftCoordinator coordinator = ProfileDraftCoordinator();
    final Object initialScope = coordinator.draftScope;
    final Completer<void> saveStarted = Completer<void>();
    final Completer<void> finishSave = Completer<void>();
    bool profileChangeStarted = false;

    final Future<bool> save = coordinator.saveDraftIfCurrent(
      initialScope,
      () async {
        saveStarted.complete();
        await finishSave.future;
      },
    );
    await saveStarted.future;

    final Future<void> change = coordinator.runProfileChange(() async {
      profileChangeStarted = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(profileChangeStarted, isFalse);

    finishSave.complete();
    expect(await save, isTrue);
    await change;
    expect(profileChangeStarted, isTrue);
    expect(identical(coordinator.draftScope, initialScope), isFalse);
  });

  test('every active Profile mutation path rotates the draft scope', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    final ProfileRepository repo = ProfileRepository(db, FakeAnkiRepository());
    final ProfileDraftCoordinator coordinator = ProfileDraftCoordinator();
    final ProfileViewModel viewModel = ProfileViewModel(
      repo,
      () async {},
      coordinator,
    );
    addTearDown(() async {
      viewModel.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await db.close();
    });

    final ProfileUiState loadedState = await viewModel.stream.firstWhere(
      (ProfileUiState state) => state.activeProfileId > 0,
    );
    final int profileA = loadedState.activeProfileId;
    expect(profileA, greaterThan(0));

    Future<void> expectRotation(Future<void> Function() operation) async {
      final Object before = coordinator.draftScope;
      await operation();
      expect(identical(coordinator.draftScope, before), isFalse);
    }

    await expectRotation(() => viewModel.createProfile('Profile B'));
    final int profileB = await repo.getActiveProfileId();
    expect(profileB, isNot(profileA));

    await expectRotation(() => viewModel.switchProfile(profileA));
    final String exported = await viewModel.exportProfile(profileA);
    await expectRotation(() async {
      await viewModel.importProfile(
        exported,
        mode: ProfileImportMode.overwrite,
        targetProfileId: profileA,
      );
    });

    await expectRotation(() => viewModel.switchProfile(profileB));
    await expectRotation(() => viewModel.deleteProfile(profileB));
    expect(await repo.getActiveProfileId(), profileA);
  });

  test(
    'switch then delete target serializes before rejecting an intermediate stale Save',
    () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      final _GatedProfileRepository repo = _GatedProfileRepository(db);
      final ({int profileA, int profileB}) profiles = await _seedTwoProfiles(
        db,
        repo,
      );
      final ProfileDraftCoordinator coordinator = ProfileDraftCoordinator();
      final ProfileViewModel viewModel = ProfileViewModel(
        repo,
        () async {},
        coordinator,
      );
      addTearDown(() async {
        viewModel.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await db.close();
      });
      ProfileUiState latestState = await viewModel.stream.firstWhere(
        (ProfileUiState state) =>
            state.activeProfileId == profiles.profileA && !state.isLoading,
      );
      final StreamSubscription<ProfileUiState> stateSubscription = viewModel
          .stream
          .listen((ProfileUiState state) {
            latestState = state;
          });
      addTearDown(stateSubscription.cancel);

      repo.pausedApplyProfileId = profiles.profileB;
      final Future<void> switchProfile = viewModel.switchProfile(
        profiles.profileB,
      );
      await repo.pausedApplyStarted.future;
      // 应用期间身份只在切换事务内可读，不能从同一连接排另一次查询等待自身。
      expect(repo.activeIdInsideApply, profiles.profileB);
      expect(latestState.activeProfileId, profiles.profileA);

      final Object intermediateScope = coordinator.draftScope;
      final Future<void> deleteTarget = viewModel.deleteProfile(
        profiles.profileB,
      );
      bool staleSaveRan = false;
      final Future<bool> staleSave = coordinator.saveDraftIfCurrent(
        intermediateScope,
        () async {
          staleSaveRan = true;
          await db.setPref(
            'global_dict_css',
            '.stale-profile-b-draft { color: red; }',
          );
        },
      );
      await Future<void>.delayed(Duration.zero);
      final bool deleteEnteredWhileSwitchHeldLock =
          repo.deleteStarted.isCompleted;

      repo.continuePausedApply.complete();
      await switchProfile;
      await deleteTarget;
      final bool staleSaveAccepted = await staleSave;

      expect(
        deleteEnteredWhileSwitchHeldLock,
        isFalse,
        reason:
            'delete must enter the coordinator before reading whether its target is active',
      );
      expect(staleSaveAccepted, isFalse);
      expect(staleSaveRan, isFalse);
      expect(await repo.getActiveProfileId(), profiles.profileA);
      expect(latestState.activeProfileId, profiles.profileA);
      expect(await repo.getProfileById(profiles.profileB), isNull);
      expect(
        await db.getPref('global_dict_css'),
        '.profile-a-stored { color: orange; }',
      );
    },
  );

  test(
    'Save lock serializes switch then target overwrite import without crossing scope',
    () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      final _GatedProfileRepository repo = _GatedProfileRepository(db);
      final ({int profileA, int profileB}) profiles = await _seedTwoProfiles(
        db,
        repo,
      );

      final int importSource = await repo.createProfile('Import source');
      await db.setPref(
        'global_dict_css',
        '.imported-profile-b { color: purple; }',
      );
      await repo.snapshotCurrentSettings(importSource);
      final String importJson = await repo.exportProfileToJson(importSource);
      await repo.setActiveProfileId(profiles.profileA);
      await repo.applyProfile(profiles.profileA);

      final ProfileDraftCoordinator coordinator = ProfileDraftCoordinator();
      final ProfileViewModel viewModel = ProfileViewModel(
        repo,
        () async {},
        coordinator,
      );
      addTearDown(() async {
        viewModel.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await db.close();
      });
      ProfileUiState latestState = await viewModel.stream.firstWhere(
        (ProfileUiState state) =>
            state.activeProfileId == profiles.profileA && !state.isLoading,
      );
      final StreamSubscription<ProfileUiState> stateSubscription = viewModel
          .stream
          .listen((ProfileUiState state) {
            latestState = state;
          });
      addTearDown(stateSubscription.cancel);

      final Object profileAScope = coordinator.draftScope;
      final Completer<void> saveStarted = Completer<void>();
      final Completer<void> finishSave = Completer<void>();
      final Future<bool> save = coordinator.saveDraftIfCurrent(
        profileAScope,
        () async {
          saveStarted.complete();
          await finishSave.future;
          await db.setPref(
            'global_dict_css',
            '.profile-a-saved { color: green; }',
          );
        },
      );
      await saveStarted.future;

      final Future<void> switchProfile = viewModel.switchProfile(
        profiles.profileB,
      );
      final Future<int> overwriteTarget = viewModel.importProfile(
        importJson,
        mode: ProfileImportMode.overwrite,
        targetProfileId: profiles.profileB,
      );
      await Future<void>.delayed(Duration.zero);
      final bool importEnteredWhileSaveHeldLock =
          repo.importStarted.isCompleted;

      finishSave.complete();
      expect(await save, isTrue);
      await switchProfile;
      expect(await overwriteTarget, profiles.profileB);

      expect(
        importEnteredWhileSaveHeldLock,
        isFalse,
        reason:
            'import must enter the coordinator before reading whether its overwrite target is active',
      );
      expect(await repo.getActiveProfileId(), profiles.profileB);
      expect(latestState.activeProfileId, profiles.profileB);
      expect(
        await db.getPref('global_dict_css'),
        '.imported-profile-b { color: purple; }',
      );
      final List<ProfileSettingRow> profileASettings = await db
          .getProfileSettings(profiles.profileA);
      expect(
        profileASettings
            .singleWhere(
              (ProfileSettingRow row) =>
                  row.category == 'pref' && row.key == 'global_dict_css',
            )
            .value,
        '.profile-a-saved { color: green; }',
      );
      expect(identical(coordinator.draftScope, profileAScope), isFalse);
    },
  );

  // TODO-422：词典管理页本身不实现任何自定义 CSS 编辑——行尾旧三点菜单（含
  // 「自定义 CSS」项）已被独立删除按钮取代。自定义 CSS 编辑由设置 → 词典设置的
  // 全局入口 DictCssEditorDialog（可下拉选本词典）承担，故词典管理页里不再调起
  // DictCssEditorDialog，也不内联自己的 CSS 对话框。
  test(
    'dictionary manager delegates custom CSS editing to settings dialog',
    () {
      final source = File(
        'lib/src/pages/implementations/dictionary_dialog_page.dart',
      ).readAsStringSync();

      // 词典管理页不内联自己的 CSS 对话框。
      expect(source, isNot(contains('_showCustomCSSDialog')));
      expect(source, isNot(contains('custom_css_title')));
      // 行尾三点菜单移除后，词典管理页不再从行内调起 CSS 编辑器。
      expect(source, isNot(contains('DictCssEditorDialog(')));

      // 自定义 CSS 编辑仍可达：由设置 schema 的全局入口委托给 DictCssEditorDialog。
      final settingsSource = File(
        'lib/src/settings/settings_schema_lookup.dart',
      ).readAsStringSync();
      expect(settingsSource, contains('DictCssEditorDialog('));
    },
  );

  // 尺寸对齐 `LapisStyleEditorPage`（用户诉求：「和 lapis 的一样大」）。Lapis 是整页 +
  // 内容区 maxWidth 1180、宽于 820 时左预览右控件（控件定宽 340）。这里断言的是
  // **几何**而不是「某个 widget 在不在」：宽屏下两块必须真的并排、对话框真的撑到
  // 1180 宽和 0.88 屏高，否则改回小尺寸也能骗过测试。
  testWidgets('宽屏下词典样式编辑器取 Lapis 的尺寸与左右分栏', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1600, 1000);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: _FakeCssAppModel(),
        home: const DictCssEditorDialog(previewBuilder: _stubPreview),
      ),
    );
    await tester.pumpAndSettle();

    // 量 FushiModalSheetFrame 而不是 Dialog：Dialog 的 RenderBox 是整个 overlay 区，
    // 恒等于屏幕大小，拿它量宽度会恒真（旧的 compact 用例就只断言了它没出屏）。
    final Rect dialogRect = tester.getRect(find.byType(FushiModalSheetFrame));
    expect(dialogRect.width, closeTo(1180, 1));
    // 高度撑满到 FushiDialogFrame 允许的 0.88 屏高（旧实现写死 0.55 屏高且 clamp 480）。
    expect(dialogRect.height, closeTo(1000 * 0.88, 1));

    final Rect previewRect = tester.getRect(
      find.textContaining('PREVIEW_CSS:'),
    );
    final Rect controlsRect = tester.getRect(
      find.byType(DictStyleVisualEditor),
    );
    expect(
      controlsRect.left,
      greaterThan(previewRect.right),
      reason: '宽屏应是左预览右控件，不是上下堆叠',
    );
    expect(controlsRect.width, closeTo(340, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏下词典样式编辑器仍是上下堆叠', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(700, 900);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: _FakeCssAppModel(),
        home: const DictCssEditorDialog(previewBuilder: _stubPreview),
      ),
    );
    await tester.pumpAndSettle();

    final Rect previewRect = tester.getRect(
      find.textContaining('PREVIEW_CSS:'),
    );
    final Rect controlsRect = tester.getRect(
      find.byType(DictStyleVisualEditor),
    );
    expect(
      controlsRect.top,
      greaterThanOrEqualTo(previewRect.bottom),
      reason: '窄屏应回到上下堆叠',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('dictionary CSS editor fits a compact mobile dialog', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(393, 852);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: _FakeCssAppModel(),
        home: const DictCssEditorDialog(previewBuilder: _stubPreview),
      ),
    );

    await _switchToCodeTab(tester);

    expect(tester.takeException(), isNull);

    final Rect dialogRect = tester.getRect(find.byType(Dialog));
    expect(dialogRect.left, greaterThanOrEqualTo(0));
    expect(dialogRect.right, lessThanOrEqualTo(393));

    final Finder cssEditorField = find.byWidgetPredicate(
      (widget) => widget is TextField && widget.expands,
    );
    final Rect menuRect = tester.getRect(find.byType(DropdownMenu<int>));
    final Rect textFieldRect = tester.getRect(cssEditorField);
    expect(menuRect.left, greaterThanOrEqualTo(dialogRect.left));
    expect(menuRect.right, lessThanOrEqualTo(dialogRect.right));
    expect(textFieldRect.left, greaterThanOrEqualTo(dialogRect.left));
    expect(textFieldRect.right, lessThanOrEqualTo(dialogRect.right));
  });

  testWidgets('dictionary CSS editor can start on a specific dictionary', (
    WidgetTester tester,
  ) async {
    final _FakeCssAppModel appModel = _FakeCssAppModel();
    appModel.savedCustomCss['JMdict'] = '.entry { color: red; }';

    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: appModel,
        home: const DictCssEditorDialog(
          initialDictionaryName: 'JMdict',
          previewBuilder: _stubPreview,
        ),
      ),
    );

    await _switchToCodeTab(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('JMdict'), findsOneWidget);
    expect(find.textContaining('color: red'), findsOneWidget);
  });

  testWidgets('barrier dismissal keeps CSS draft and cancel discards it', (
    WidgetTester tester,
  ) async {
    final _FakeCssAppModel appModel = _FakeCssAppModel();
    final String savedCss = appModel.savedGlobalCss;

    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: appModel,
        home: const _CssDialogLauncher(),
      ),
    );

    await tester.tap(find.text('打开 CSS'));
    await tester.pumpAndSettle();
    await _switchToCodeTab(tester);
    await tester.enterText(_cssEditorField(), '.draft { color: orange; }');
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    expect(appModel.savedGlobalCss, savedCss);
    expect(find.byType(DictCssEditorDialog), findsNothing);

    await tester.tap(find.text('打开 CSS'));
    await tester.pumpAndSettle();
    await _switchToCodeTab(tester);
    expect(find.textContaining('.draft { color: orange; }'), findsOneWidget);

    await tester.tap(find.text(t.dialog_cancel));
    await tester.pumpAndSettle();
    expect(appModel.savedGlobalCss, savedCss);

    await tester.tap(find.text('打开 CSS'));
    await tester.pumpAndSettle();
    await _switchToCodeTab(tester);
    expect(find.textContaining(savedCss), findsOneWidget);
    expect(find.textContaining('.draft { color: orange; }'), findsNothing);
  });

  testWidgets('scope changes stay in draft until Save persists every edit', (
    WidgetTester tester,
  ) async {
    final _FakeCssAppModel appModel = _FakeCssAppModel();
    final String savedGlobalCss = appModel.savedGlobalCss;

    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: appModel,
        home: const _CssDialogLauncher(),
      ),
    );

    await tester.tap(find.text('打开 CSS'));
    await tester.pumpAndSettle();
    await _switchToCodeTab(tester);
    await tester.enterText(_cssEditorField(), '.global-draft { color: blue; }');

    await tester.tap(find.byType(DropdownMenu<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('JMdict').last);
    await tester.pumpAndSettle();

    expect(appModel.savedGlobalCss, savedGlobalCss);
    await tester.enterText(_cssEditorField(), '.entry { color: red; }');
    expect(appModel.savedCustomCss, isEmpty);

    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();

    expect(appModel.savedGlobalCss, '.global-draft { color: blue; }');
    expect(appModel.savedCustomCss['JMdict'], '.entry { color: red; }');
  });

  testWidgets('first-open Save survives lazy Profile initialization', (
    WidgetTester tester,
  ) async {
    final _FakeCssAppModel appModel = _FakeCssAppModel();
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    appModel.wireDatabaseForTesting(db);

    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: appModel,
        home: const _CssDialogLauncher(),
        overrideProfileDraftCoordinator: false,
      ),
    );

    await tester.tap(find.text('打开 CSS'));
    await tester.pumpAndSettle();
    await _switchToCodeTab(tester);
    await tester.enterText(
      _cssEditorField(),
      '.first-open-draft { color: purple; }',
    );

    final ProviderContainer container = ProviderScope.containerOf(
      tester.element(find.byType(DictCssEditorDialog)),
    );
    final ProfileDraftCoordinator draftCoordinator = container.read(
      profileDraftCoordinatorProvider,
    );
    final Object initialDraftScope = draftCoordinator.draftScope;
    container.read(profileViewModelProvider);
    await tester.runAsync(() async {
      await untilReal(
        () => !(container.read(profileViewModelProvider).activeProfileId < 0),
        what: '!(container.read(profileViewModelProvider).activeProfileId < 0)',
      );
    });
    await tester.pump();
    expect(
      container.read(profileViewModelProvider).activeProfileId,
      greaterThan(0),
      reason: 'The regression must exercise the completed lazy Profile load.',
    );
    expect(
      identical(draftCoordinator.draftScope, initialDraftScope),
      isTrue,
      reason: 'Initial Profile loading must not invalidate the open draft.',
    );

    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();

    expect(appModel.savedGlobalCss, '.first-open-draft { color: purple; }');
    expect(find.byType(DictCssEditorDialog), findsNothing);

    await tester.runAsync(
      () => container
          .read(profileViewModelProvider.notifier)
          .createProfile('Scope rotation regression'),
    );
    expect(
      identical(draftCoordinator.draftScope, initialDraftScope),
      isFalse,
      reason: 'A real Profile identity change must rotate the draft scope.',
    );
  });

  testWidgets(
    'same AppModel does not reuse a CSS draft after the active Profile changes',
    (WidgetTester tester) async {
      final _FakeCssAppModel appModel = _FakeCssAppModel();
      final String profileAStoredCss = appModel.savedGlobalCss;

      await tester.pumpWidget(
        await _buildApp(
          tester,
          appModel: appModel,
          home: const _CssDialogLauncher(),
        ),
      );

      await tester.tap(find.text('打开 CSS'));
      await tester.pumpAndSettle();
      await _switchToCodeTab(tester);
      await tester.enterText(
        _cssEditorField(),
        '.profile-a-draft { color: orange; }',
      );
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();

      appModel.switchToProfile(
        2,
        globalCss: '.profile-b-stored { color: blue; }',
      );
      ProviderScope.containerOf(
        tester.element(find.byType(_CssDialogLauncher)),
      ).read(_testProfileDraftCoordinatorProvider).invalidateDrafts();
      await tester.pump();

      await tester.tap(find.text('打开 CSS'));
      await tester.pumpAndSettle();
      await _switchToCodeTab(tester);

      expect(find.textContaining('.profile-b-stored'), findsOneWidget);
      expect(find.textContaining('.profile-a-draft'), findsNothing);

      await tester.enterText(
        _cssEditorField(),
        '.profile-b-saved { color: green; }',
      );
      await tester.tap(find.text(t.dialog_save));
      await tester.pumpAndSettle();

      expect(appModel.globalCssForProfile(1), profileAStoredCss);
      expect(
        appModel.globalCssForProfile(2),
        '.profile-b-saved { color: green; }',
      );
    },
  );

  testWidgets('Save cannot write an open draft after the Profile changes', (
    WidgetTester tester,
  ) async {
    final _FakeCssAppModel appModel = _FakeCssAppModel();
    final String profileAStoredCss = appModel.savedGlobalCss;
    const String profileBStoredCss = '.profile-b-stored { color: blue; }';

    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: appModel,
        home: const _CssDialogLauncher(),
      ),
    );

    await tester.tap(find.text('打开 CSS'));
    await tester.pumpAndSettle();
    await _switchToCodeTab(tester);
    await tester.enterText(
      _cssEditorField(),
      '.profile-a-draft { color: orange; }',
    );

    appModel.switchToProfile(2, globalCss: profileBStoredCss);
    ProviderScope.containerOf(
      tester.element(find.byType(DictCssEditorDialog)),
    ).read(_testProfileDraftCoordinatorProvider).invalidateDrafts();
    await tester.pump();

    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();

    expect(appModel.globalCssForProfile(1), profileAStoredCss);
    expect(appModel.globalCssForProfile(2), profileBStoredCss);
    expect(find.byType(DictCssEditorDialog), findsNothing);
  });

  testWidgets('可视化页默认打开，改属性即时反映到预览并在保存时落盘', (WidgetTester tester) async {
    final _FakeCssAppModel appModel = _FakeCssAppModel();

    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: appModel,
        home: const DictCssEditorDialog(previewBuilder: _stubPreview),
      ),
    );
    await tester.pumpAndSettle();

    // 默认停在可视化页：预览桩在场，手写文本框不在。
    expect(find.textContaining('PREVIEW_CSS:'), findsOneWidget);
    expect(_cssEditorField(), findsNothing);

    // 默认选中「释义正文」，把它打开粗体。
    await tester.ensureVisible(find.text(t.dict_style_prop_on).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dict_style_prop_on).first);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('.glossary-content'),
      findsOneWidget,
      reason: '预览必须立刻吃到新编译的 CSS',
    );
    expect(find.textContaining('font-weight: bold !important'), findsOneWidget);
    expect(appModel.savedStyleRules, isEmpty, reason: '未按保存前不许落盘');

    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();

    expect(appModel.savedStyleRules, hasLength(1));
    expect(appModel.savedStyleRules.single.part, DictStylePart.glossaryContent);
    expect(appModel.savedStyleRules.single.props.bold, isTrue);
  });

  testWidgets('对话框开着时别处（CLI）写入的规则：未改动的跟随刷新，保存按条合并不覆盖', (
    WidgetTester tester,
  ) async {
    final _FakeCssAppModel appModel = _FakeCssAppModel();
    appModel.savedStyleRules = <DictStyleRule>[
      const DictStyleRule(
        part: DictStylePart.expression,
        props: DictStyleProps(bold: true),
      ),
    ];

    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: appModel,
        home: const DictCssEditorDialog(previewBuilder: _stubPreview),
      ),
    );
    await tester.pumpAndSettle();

    // 本地：给默认选中的「释义正文」开粗体（只进草稿）。
    await tester.ensureVisible(find.text(t.dict_style_prop_on).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dict_style_prop_on).first);
    await tester.pumpAndSettle();

    // 别处：改了词头（本地没碰过）并新增音调规则。
    await appModel.saveDictStyleRules(<DictStyleRule>[
      const DictStyleRule(
        part: DictStylePart.expression,
        props: DictStyleProps(italic: true),
      ),
      const DictStyleRule(
        part: DictStylePart.pitch,
        props: DictStyleProps(underline: true),
      ),
    ]);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('.pitch-section'),
      findsOneWidget,
      reason: '未改动的草稿要跟随磁盘刷新，预览立刻吃到别处的新规则',
    );

    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();

    final Map<DictStylePart, DictStyleProps> saved =
        <DictStylePart, DictStyleProps>{
          for (final DictStyleRule rule in appModel.savedStyleRules)
            rule.part: rule.props,
        };
    expect(
      saved.keys,
      unorderedEquals(<DictStylePart>[
        DictStylePart.expression,
        DictStylePart.pitch,
        DictStylePart.glossaryContent,
      ]),
    );
    expect(
      saved[DictStylePart.expression]!.italic,
      isTrue,
      reason: '本地没碰过的词头不能被陈旧草稿（bold）覆盖回去',
    );
    expect(saved[DictStylePart.expression]!.bold, isNull);
    expect(saved[DictStylePart.pitch]!.underline, isTrue);
    expect(saved[DictStylePart.glossaryContent]!.bold, isTrue);
  });

  test('overlayDirtyDictStyleRules：本地改 / 增 / 删按条生效，没碰过的取磁盘', () {
    const DictStyleRule a = DictStyleRule(
      part: DictStylePart.expression,
      props: DictStyleProps(bold: true),
    );
    const DictStyleRule b = DictStyleRule(
      part: DictStylePart.pitch,
      props: DictStyleProps(italic: true),
    );
    const DictStyleRule c = DictStyleRule(
      part: DictStylePart.glossaryContent,
      dictionaryName: 'D',
      props: DictStyleProps(underline: true),
    );
    final Map<String, String> baseline = dictStyleRulesSnapshot(<DictStyleRule>[
      a,
      b,
    ]);
    // 本地：删 b、加 c；磁盘：a 被别处改成 italic，b 被别处改成 bold。
    const DictStyleRule aRemote = DictStyleRule(
      part: DictStylePart.expression,
      props: DictStyleProps(italic: true),
    );
    const DictStyleRule bRemote = DictStyleRule(
      part: DictStylePart.pitch,
      props: DictStyleProps(bold: true),
    );
    final List<DictStyleRule> out = overlayDirtyDictStyleRules(
      draft: <DictStyleRule>[a, c],
      baseline: baseline,
      persisted: <DictStyleRule>[aRemote, bRemote],
    );
    expect(out.map(dictStyleRuleKey), <String>[
      'expression@',
      'glossaryContent@D',
    ], reason: '本地删掉的 b 按本地删；没碰过的 a 取磁盘版');
    expect(out.first.props.italic, isTrue);
  });

  testWidgets('只改手写 CSS 保存时不会清空已存的可视化规则', (WidgetTester tester) async {
    // 回归：saveDraft 里若用 `_draft.styleRules ?? []` 兜底，这一路就会把用户
    // 攒下的规则整份抹掉。
    final _FakeCssAppModel appModel = _FakeCssAppModel();
    appModel.savedStyleRules = <DictStyleRule>[
      const DictStyleRule(
        part: DictStylePart.expression,
        props: DictStyleProps(bold: true),
      ),
    ];

    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: appModel,
        home: const DictCssEditorDialog(previewBuilder: _stubPreview),
      ),
    );
    await tester.pumpAndSettle();
    await _switchToCodeTab(tester);

    await tester.enterText(_cssEditorField(), '.entry { color: teal; }');
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();

    expect(appModel.savedGlobalCss, '.entry { color: teal; }');
    expect(appModel.savedStyleRules, hasLength(1));
    expect(appModel.savedStyleRules.single.part, DictStylePart.expression);
  });

  testWidgets('选中非释义部位时提示作用域只能是全局', (WidgetTester tester) async {
    final _FakeCssAppModel appModel = _FakeCssAppModel();

    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: appModel,
        home: const DictCssEditorDialog(
          initialDictionaryName: 'JMdict',
          previewBuilder: _stubPreview,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认部位是释义正文，可 per-dictionary，不该有提示。
    expect(find.text(t.dict_style_global_only), findsNothing);

    await tester.tap(find.text(t.dict_style_part_expression));
    await tester.pumpAndSettle();

    expect(
      find.text(t.dict_style_global_only),
      findsOneWidget,
      reason: '词头不在 [data-dictionary] 子树里，限定单本词典无从谈起',
    );

    // 且此时写入的规则作用域必须是全局，不能带着下拉里选的词典名。
    await tester.ensureVisible(find.text(t.dict_style_prop_on).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dict_style_prop_on).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();

    expect(appModel.savedStyleRules.single.dictionaryName, isNull);
  });

  // ── 「让 AI 帮忙」区 ────────────────────────────────────────────────────
  // AI 路径只打假 http.Client，不打真网；没配提供商时必须**一个请求都不发**；
  // 拿到结果只进草稿——规则并进可视化表、CSS 追加进手写框——不落盘。

  AiProviderConfig usableProvider() => AiProviderConfig(
    id: 'p1',
    presetId: 'openai',
    name: 'Fake',
    baseUrl: Uri.parse('https://example.invalid/v1'),
    apiKey: 'k',
    model: 'm',
  );

  http.Response openAiReply(String content) => http.Response(
    jsonEncode(<String, Object?>{
      'choices': <Object?>[
        <String, Object?>{
          'message': <String, Object?>{'content': content},
        },
      ],
    }),
    200,
    headers: <String, String>{'content-type': 'application/json'},
  );

  testWidgets('没配 AI 提供商时点生成提示去设置，且一个请求都不发', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1600, 1000);
    addTearDown(tester.view.reset);
    final _FakeCssAppModel appModel = _FakeCssAppModel();
    int requests = 0;

    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: appModel,
        home: DictCssEditorDialog(
          previewBuilder: _stubPreview,
          resolveAiProvider: () => null,
          aiClientFactory: () => AiChatClient(
            feature: AiFeature.dictStyle,
            client: MockClient((http.Request request) async {
              requests += 1;
              return openAiReply('{}');
            }),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey<String>('dict-style-ai-request')),
      '词头加粗',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('dict-style-ai-generate')),
    );
    await tester.pumpAndSettle();

    expect(requests, 0);
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey<String>('dict-style-ai-message')),
          )
          .data,
      t.ai_assist_no_provider,
    );
    expect(appModel.savedStyleRules, isEmpty);
  });

  testWidgets('假 client 返回 JSON → 规则并进草稿、CSS 追加进手写框，且未保存', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1600, 1000);
    addTearDown(tester.view.reset);
    final _FakeCssAppModel appModel = _FakeCssAppModel();
    final String savedGlobalCss = appModel.savedGlobalCss;
    appModel.savedStyleRules = <DictStyleRule>[
      const DictStyleRule(
        part: DictStylePart.pitch,
        props: DictStyleProps(italic: true),
      ),
    ];

    // 走生产同形的路径：对话框从一个 Scaffold 页面弹出（SnackBar 要有 Scaffold
    // 可挂）。
    await tester.pumpWidget(
      await _buildApp(
        tester,
        appModel: appModel,
        home: _CssDialogLauncher(
          resolveAiProvider: usableProvider,
          aiClientFactory: () => AiChatClient(
            feature: AiFeature.dictStyle,
            client: MockClient(
              (http.Request request) async => openAiReply(
                '{"explanation":"词头加粗改蓝",'
                '"rules":[{"part":"expression","dictionaryName":null,'
                '"props":{"bold":true,"textColor":"#0000ff"}}],'
                '"css":".glossary-content { line-height: 1.6; }\\n'
                'body { background: black; }"}',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开 CSS'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey<String>('dict-style-ai-request')),
      '词头加粗改蓝',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('dict-style-ai-generate')),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey<String>('dict-style-ai-message')),
          )
          .data,
      t.dict_style_ai_applied,
    );
    expect(find.text('词头加粗改蓝'), findsWidgets);
    // 可视化预览立刻吃到并进草稿的规则（预览桩把 CSS 原样贴出来）。
    expect(find.textContaining('.expression'), findsOneWidget);
    expect(find.textContaining('font-weight: bold !important'), findsOneWidget);
    expect(
      find.textContaining('.pitch-section'),
      findsOneWidget,
      reason: '已有的其它部位规则必须保留',
    );

    // 手写框：原有 CSS 之后空一行追加，body{} 被白名单丢掉。
    await _switchToCodeTab(tester);
    final TextField field = tester.widget<TextField>(
      glassUnwrap<TextField>(_cssEditorField()),
    );
    expect(field.controller!.text, startsWith(savedGlobalCss));
    expect(field.controller!.text, contains('\n\n.glossary-content {'));
    expect(field.controller!.text, contains('line-height: 1.6;'));
    expect(field.controller!.text, isNot(contains('body')));

    // 关键纪律：AI 生成不是第二条落盘路径。
    expect(appModel.savedGlobalCss, savedGlobalCss);
    expect(appModel.savedStyleRules, hasLength(1));
    expect(appModel.savedStyleRules.single.part, DictStylePart.pitch);

    await tester.tap(find.text(t.dialog_save));
    await tester.pumpAndSettle();

    expect(appModel.savedStyleRules, hasLength(2));
    final DictStyleRule expression = appModel.savedStyleRules.firstWhere(
      (DictStyleRule r) => r.part == DictStylePart.expression,
    );
    expect(expression.props.bold, isTrue);
    expect(expression.props.textColor, 0xFF0000FF);
    expect(appModel.savedGlobalCss, contains('.glossary-content {'));
  });
}
