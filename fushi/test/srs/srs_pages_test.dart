// 复习模块页面：牌组列表 / 复习页 / 笔记编辑页，MD3 与 Apple 两套设计系统各 pump 一次。
//
// 内存库 + 确定性假排程内核（真实数值由 packages/fushi_srs 的 FFI 测试覆盖）；
// widget 测试里没有 WebView，卡面经 srsCardFaceBuilderProvider 换成纯文本实现。
// 数据库读写一律放 tester.runAsync（fake zone 里 await 真异步会挂死）。
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart' show NativeDatabase;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/rendering.dart' show RenderParagraph, RenderSliver;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassContainer, GlassMenuLabel, GlassTip;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/onboarding_wizard_page.dart';
import 'package:fushi/src/pages/implementations/srs/apple/apple_srs_charts.dart';
import 'package:fushi/src/utils/components/apple/apple_bar_chart.dart';
import 'package:fushi/src/pages/implementations/srs/srs_browse_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_lookup.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deck_list_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deck_settings_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_note_editor_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_layout_sheet.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart'
    show SrsAdaptiveSections;
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show GamepadButtonIntent;
import 'package:fushi/src/shortcuts/input_binding.dart'
    show GamepadBinding, GamepadButton, InputBinding, ShortcutBindingSet;
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/srs/srs_card_autoplay.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show
        FushiFloatingChromeController,
        FushiFloatingChromeOverlay,
        FushiFloatingChromeScope;
import 'package:fushi/src/utils/components/fushi_floating_page_chrome.dart'
    show FushiScrollAwayChrome;
import 'package:fushi/src/utils/components/fushi_static_masthead.dart'
    show FushiStaticMasthead;
import 'package:fushi/src/srs/srs_home_stats.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_review_layout.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleRow;
import 'package:fushi/src/utils/components/fushi_icon_button.dart'
    show FushiIconButton;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show kFushiHeaderOverflowMenuKey;
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart'
    show appleColorsOf;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiTooltip;
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show DictionaryEntry, DictionarySearchResult;
import 'package:fushi_engine/srs/srs_browse.dart' show srsDeckQuery;
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/srs_rwkv_scheduling.dart';
import 'package:fushi_engine/srs/srs_stats.dart' show SrsRwkvNow;
import 'package:fushi_srs/fushi_srs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:material_ui/material_ui.dart';

import 'srs_test_support.dart'
    show
        SrsTestAppModel,
        SrsTestAppModelPrefs,
        openSrsTestStorage,
        srsSettle,
        srsTestDonationOverrides,
        srsTestRatingGuideSeenOverrides;
import 'support/srs_write_settle.dart';
import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/shortcut_scope.dart';
import '../helpers/noop_search_history.dart';

/// 确定性假引擎（同 packages/fushi_engine/test/srs/srs_db_store_test.dart）。
class _FakeEngine implements FsrsEngine {
  const _FakeEngine();

  @override
  String get fsrsRev => 'fake';
  @override
  bool isKnownFsrsRev(String rev) => rev == fsrsRev;
  @override
  List<double> defaultParams(SrsAlgorithm a) =>
      List<double>.filled(a.paramCount, 1);
  @override
  String? validateParams(SrsAlgorithm a, List<double> p) => null;
  @override
  double retrievability({
    required SrsAlgorithm algorithm,
    required List<double> params,
    required SrsMemory memory,
    required double elapsedDays,
  }) => 0.9;
  @override
  List<double> computeParameters({
    required SrsAlgorithm algorithm,
    required SrsFsrsTrainingSet items,
    SrsOptimizerControl? control,
  }) => defaultParams(algorithm);
  @override
  SrsEvaluation evaluateTimeSeries({
    required SrsAlgorithm algorithm,
    required SrsFsrsTrainingSet items,
  }) => const SrsEvaluation(logLoss: 0.3, rmseBins: 0.1);
  @override
  SrsEvaluation evaluate({
    required SrsAlgorithm algorithm,
    required List<double> params,
    required SrsFsrsTrainingSet items,
  }) => const SrsEvaluation(logLoss: 0.3, rmseBins: 0.1);
}

/// 复习页「只留重来 / 良好」偏好放内存里（不碰数据库），其余同真 AppModel。
class _HideHardEasyApp extends SrsTestAppModel {
  _HideHardEasyApp();

  bool hidden = false;

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _HideHardEasyAppPrefs
            ? prefsRepo
            : _HideHardEasyAppPrefs(prefsRepo, this),
      );

  /// 覆写版服务改了状态：像生产里的变更转发那样通知本模型的监听者。
  void fakeChanged() => notifyListeners();
}

/// [_HideHardEasyApp] 在 [SrsTestAppModelPrefs] 之上再覆写的成员。
class _HideHardEasyAppPrefs extends SrsTestAppModelPrefs {
  _HideHardEasyAppPrefs(super.base, this._app);

  final _HideHardEasyApp _app;

  @override
  bool get srsReviewHideHardEasy => _app.hidden;

  @override
  Future<void> setSrsReviewHideHardEasy(bool value) async {
    _app.hidden = value;
    _app.fakeChanged();
  }
}

/// 复习布局两项偏好钉在内存里（测试里偏好层没初始化）。
class _LayoutApp extends SrsTestAppModel {
  _LayoutApp();

  SrsReviewReplayButton replay = SrsReviewReplayButton.end;
  bool intervals = true;
  bool counts = true;
  double volume = 1.0;

  SrsReviewImageSize imageSize = SrsReviewImageSize.original;

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _LayoutAppPrefs
            ? prefsRepo
            : _LayoutAppPrefs(prefsRepo, this),
      );

  /// 覆写版服务改了状态：像生产里的变更转发那样通知本模型的监听者。
  void fakeChanged() => notifyListeners();
}

/// [_LayoutApp] 在 [SrsTestAppModelPrefs] 之上再覆写的成员。
class _LayoutAppPrefs extends SrsTestAppModelPrefs {
  _LayoutAppPrefs(super.base, this._app);

  final _LayoutApp _app;

  @override
  double get srsReviewVolume => _app.volume;

  @override
  Future<void> setSrsReviewVolume(double value) async {
    _app.volume = value;
    _app.fakeChanged();
  }

  @override
  bool get srsReviewShowCounts => _app.counts;

  @override
  Future<void> setSrsReviewShowCounts(bool value) async {
    _app.counts = value;
    _app.fakeChanged();
  }

  @override
  bool get srsReviewShowIntervals => _app.intervals;

  @override
  Future<void> setSrsReviewShowIntervals(bool value) async {
    _app.intervals = value;
    _app.fakeChanged();
  }

  @override
  SrsReviewReplayButton get srsReviewReplayButton => _app.replay;

  @override
  Future<void> setSrsReviewReplayButton(SrsReviewReplayButton value) async {
    _app.replay = value;
    _app.fakeChanged();
  }

  @override
  SrsReviewImageSize get srsReviewImageSize => _app.imageSize;

  @override
  Future<void> setSrsReviewImageSize(SrsReviewImageSize value) async {
    _app.imageSize = value;
    _app.fakeChanged();
  }
}

/// 卡面查词：弹窗几何 / 历史读偏好的那几项钉成常量（测试里偏好层没初始化）。
class _LookupApp extends SrsTestAppModel {
  _LookupApp() {
    themeNotifier = _LookupAppTheme();
  }

  @override
  int get maximumTerms => 10;
  @override
  List<String> get enabledAudioSources => const <String>[];
  @override
  List<AudioSourceConfig> get audioSourceConfigs => const <AudioSourceConfig>[];
  @override
  void addToDictionaryHistory({required DictionarySearchResult result}) {}
  @override
  MediaHistoryRepository get mediaHistoryRepo =>
      NoopSearchHistoryRepository(() => super.mediaHistoryRepo);

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _LookupAppPrefs ? prefsRepo : _LookupAppPrefs(prefsRepo),
      );
}

/// [_LookupApp] 在 [SrsTestAppModelPrefs] 之上再覆写的成员。
class _LookupAppPrefs extends SrsTestAppModelPrefs {
  _LookupAppPrefs(super.base);

  @override
  double get popupMaxWidth => 360;

  @override
  double get popupMaxHeight => 360;

  @override
  double get dictionaryFontSize => 16;

  @override
  bool get popupBottomDocked => false;

  @override
  bool get lowMemoryMode => false;
}

const String _kProfile = '01928c3e-0000-7000-8000-0000000000aa';

/// 把默认牌组切成 FSRS-7：评分按钮上的「进复习队列的天数」只有非 RWKV 牌组才显示（RWKV 牌组的复习卡按此刻
/// 的回忆率回来，天数不是它真正回来的时间；RWKV 没就绪时也不退回 FSRS-7 的到期日，BUG-3900）。
Future<void> _useFsrs7(WidgetTester tester, SrsDbStore store) async {
  await tester.runAsync(
    () => store.editFields(
      SrsEntityKind.deck,
      store.defaultDeckId,
      <String, Object?>{
        SrsFieldKeys.deckAlgorithm: <String, Object?>{
          'alg': SrsAlgorithm.fsrs7.wire,
          'auto': false,
        },
      },
    ),
  );
}

Future<SrsDbStore> _openStore(WidgetTester tester) async {
  final SrsStorage srs = (await tester.runAsync(openSrsTestStorage))!;
  return (await tester.runAsync(
    () => SrsDbStore.open(
      core: srs.core,
      profileUid: _kProfile,
      deviceId: 'test-device',
      engine: const _FakeEngine(),
    ),
  ))!;
}

Future<String> _addLapis(
  WidgetTester tester,
  SrsDbStore store,
  String expression,
) async => (await tester.runAsync(
  () => store.createNote(
    noteTypeId: store.lapisNoteTypeId,
    fieldsById: <String, String>{
      srsLapisFieldId(_kProfile, 'Expression'): expression,
      srsLapisFieldId(_kProfile, 'MainDefinition'): 'to eat',
    },
  ),
))!;

/// 子牌组收起要等收起弹簧落定（FushiTreeReveal：ζ 钉 1，Apple 的 spatialDefault 刚度
/// 157.91 落到 0.1% 约 0.73 s），默认 12 轮 × 60 ms 不够，收起断言多等一段。
const int _kTreeSettleRounds = 20;

/// 让真异步（drift）与帧都推进：DB 读在 runAsync 里跑一小段真实时间。
Future<void> _settle(WidgetTester tester, {int rounds = 12}) async {
  await srsSettle(tester, minRounds: rounds);
}

/// 弹出按钮变形成菜单、菜单收回按钮：形变走完之前菜单项不在最终位置，收回之前遮罩
/// 还挡着页面。菜单选中项靠 ticker 推进，按帧走完假时钟即可。
Future<void> _pumpMenuMorph(WidgetTester tester) async {
  for (int i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// 复习首页的牌组树是懒构建的 ListView，树下的统计卡（热力图、未来 7 天 / RWKV 此刻）
/// 各占一项：Apple 窄屏它们是分开的几张卡，在首屏缓存区以外时还没构建，先滚到 [target]
/// （[delta] 取负数往回滚）。
Future<void> _scrollHomeTo(
  WidgetTester tester,
  Finder target, {
  double delta = 200,
}) async {
  await tester.scrollUntilVisible(
    target,
    delta,
    scrollable: find
        .ancestor(
          of: find.byKey(
            const ValueKey<String>('srs-home-today'),
            skipOffstage: false,
          ),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await _settle(tester);
}

Future<void> _pumpPage(
  WidgetTester tester, {
  required SrsDbStore store,
  required bool apple,
  required Widget page,
  AppModel? app,
  Size size = const Size(1100, 900),
  List<Override> overrides = const <Override>[],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final AppModel appModel = app ?? SrsTestAppModel();
  await ensureMemoryPrefs(appModel, tester: tester);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        appProvider.overrideWith((Ref ref) => appModel),
        ...srsTestDonationOverrides,
        srsStoreProvider.overrideWith((Ref ref) async => store),
        // 复习页先等 RWKV 服务装配到 store 上：测试不起真服务（会去下载权重），要用 RWKV 的用例自己给
        // `store.rwkv` 装替身。
        srsRwkvServiceProvider.overrideWith((Ref ref) async => null),
        srsCardFaceBuilderProvider.overrideWithValue(
          (BuildContext context, SrsCardFace face) =>
              SrsPlainCardFace(face: face),
        ),
        // 这里的用例按固定页头断言顶栏按钮；悬浮顶栏（默认）见
        // srs_review_floating_chrome_test.dart。
        srsReviewChromeFloatingProvider.overrideWithValue(false),
        ...srsTestRatingGuideSeenOverrides,
        ...overrides,
      ],
      child: TranslationProvider(
        child: withShortcutScope(
          MaterialApp(
            theme: buildFushiThemeData(
              scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
              textTheme: Typography.material2021().black,
              glass: FushiGlassMaterial.off,
              glassDesign: apple,
            ),
            builder: (BuildContext context, Widget? child) =>
                FushiGlassScope(child: child!),
            home: page,
          ),
          // 生产根部挂的就是 AppModel 的注册表：用例改的键在页面上生效。
          registry: appModel.shortcutRegistry,
        ),
      ),
    ),
  );
  await _settle(tester);
}

/// 牌组表（M3E 首页）整张卡的矩形：它是一个 sliver，没有盒子尺寸，高度取整段滚动长度。
Rect _deckTableRect(WidgetTester tester) {
  final RenderSliver table = tester.renderObject<RenderSliver>(
    find.byKey(const ValueKey<String>('srs-home-decks')),
  );
  return MatrixUtils.transformPoint(table.getTransformTo(null), Offset.zero) &
      Size(table.constraints.crossAxisExtent, table.geometry!.scrollExtent);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

/// 复习各页每条用例都开一本真库、真渲染整页，合在一个文件里要三分多钟，按页面分成几个测试文件跑。
enum SrsPagesPart {
  /// 复习首页与牌组列表（两套外观各一遍）。
  home,

  /// 今天卡、牌组表的几种状态与自定义按键。
  deck,

  /// 复习页的卡面、音频与牌组设置页。
  review,
}

/// 复习首页与牌组列表（两套外观各一遍）。
void main() => srsPagesTests(SrsPagesPart.home);

void srsPagesTests(SrsPagesPart part) {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  if (part == SrsPagesPart.deck) {
    _appleHomeTests();
  }

  if (part == SrsPagesPart.home) {
    for (final bool apple in <bool>[false, true]) {
      final String ds = apple ? 'Apple' : 'MD3';

      testWidgets(
        '[$ds] 牌组设置页：有没保存的改动时按返回问「保存 / 放弃 / 取消」，没改动直接退（拍板 -G0yIwvUrD）',
        (WidgetTester tester) async {
          final SrsDbStore store = await _openStore(tester);
          final String deckId = store.defaultDeckId;
          Future<String> savedName() async =>
              (await tester.runAsync(store.deckTree))![deckId]!.name;
          final String original = await savedName();
          await _pumpPage(
            tester,
            store: store,
            apple: apple,
            page: const SizedBox.shrink(),
          );
          final Finder page = find.byType(SrsDeckSettingsPage);
          final Finder dialog = find.byKey(
            const ValueKey<String>('srs-settings-unsaved-dialog'),
          );
          Future<void> open() async {
            unawaited(
              tester
                  .state<NavigatorState>(find.byType(Navigator).first)
                  .push(
                    MaterialPageRoute<void>(
                      builder: (_) => SrsDeckSettingsPage(deckId: deckId),
                    ),
                  ),
            );
            await _settle(tester);
            expect(page, findsOneWidget);
          }

          // 系统返回键（Android 返回 / 手势）：走 PopScope。
          Future<void> back() async {
            await tester.binding.handlePopRoute();
            await _settle(tester);
          }

          Future<void> rename(String value) async {
            final Finder field = find.byKey(
              const ValueKey<String>('srs-settings-name'),
            );
            await tester.ensureVisible(field);
            await tester.enterText(
              find.descendant(of: field, matching: find.byType(EditableText)),
              value,
            );
            await tester.pump();
          }

          // Apple 的 alert 是库的 GlassDialog，动作只收文字、挂不了 key：按标签找。
          Finder action(String key) => apple
              ? find.descendant(
                  of: dialog,
                  matching: find.text(switch (key) {
                    'srs-settings-unsaved-cancel' => t.cancel,
                    'srs-settings-unsaved-discard' =>
                      t.srs_deck_settings_unsaved_discard,
                    'srs-settings-unsaved-save' => t.srs_settings_save,
                    _ => throw ArgumentError.value(key),
                  }),
                )
              : find.byKey(ValueKey<String>(key));
          Future<void> choose(String key) async {
            await tester.tap(action(key));
            await _settle(tester);
          }

          // 没改动：直接退，不问。
          await open();
          await back();
          expect(dialog, findsNothing);
          expect(page, findsNothing);

          // 改了又改回：和载入时一样，也不问。名称框原先不触发重建，漏了它 canPop 就是旧值。
          await open();
          await rename('Renamed');
          await rename(original);
          await back();
          expect(dialog, findsNothing);
          expect(page, findsNothing);

          // 取消：留在页面，改动还在。
          await open();
          await rename('Renamed');
          await back();
          expect(dialog, findsOneWidget);
          await choose('srs-settings-unsaved-cancel');
          expect(dialog, findsNothing);
          expect(page, findsOneWidget);
          expect(find.text('Renamed'), findsWidgets);

          // 放弃：退出，不落库。
          await back();
          expect(dialog, findsOneWidget);
          await choose('srs-settings-unsaved-discard');
          expect(page, findsNothing);
          expect(await savedName(), original);

          // 保存：落库后退出（不再被自己的 maybePop 拦一次）。
          await open();
          await rename('Renamed');
          await back();
          expect(dialog, findsOneWidget);
          await srsUntilWritten(
            tester,
            () => tester.tap(action('srs-settings-unsaved-save')),
          );
          expect(dialog, findsNothing);
          expect(page, findsNothing);
          expect(await savedName(), 'Renamed');

          // 工具栏保存：存完直接退，不弹对话框。
          await open();
          await rename('Renamed again');
          await srsUntilWritten(
            tester,
            () => tester.tap(
              find.byKey(const ValueKey<String>('srs_settings_save')).first,
            ),
          );
          expect(dialog, findsNothing);
          expect(page, findsNothing);
          expect(await savedName(), 'Renamed again');
          await _unmount(tester);
        },
      );

      testWidgets('[$ds] 首页页头大字与库页同一套：随滚动收缩、正文从页头底下穿过', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await _addLapis(tester, store, '食べる');
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          size: const Size(420, 800),
          page: const SrsDeckListPage(),
        );
        final Finder masthead = find.byType(FushiStaticMasthead);
        expect(masthead, findsOneWidget);
        // 与首页 / 库页同一套页头大字工具区，不再是「收起外壳 + 正文」竖排（大字
        // 钉死不收、正文在页头下沿硬切）。
        expect(
          find.ancestor(
            of: masthead,
            matching: find.byType(FushiFloatingChromeOverlay),
          ),
          findsOneWidget,
        );
        expect(
          find.ancestor(
            of: masthead,
            matching: find.byType(FushiScrollAwayChrome),
          ),
          findsNothing,
        );
        // 正文铺到页头底下：主滚动区的顶边不低于页头顶边。
        final Finder body = find
            .descendant(
              of: find.byType(SrsDeckListPage),
              matching: find.byWidgetPredicate(
                (Widget w) =>
                    w is Scrollable &&
                    axisDirectionToAxis(w.axisDirection) == Axis.vertical,
              ),
            )
            .first;
        expect(
          tester.getTopLeft(body).dy,
          lessThanOrEqualTo(tester.getTopLeft(masthead).dy),
        );
        final FushiFloatingChromeController chrome =
            FushiFloatingChromeScope.maybeOf(tester.element(masthead))!;
        expect(chrome.mastheadScrollOffset.value, 0);
        await tester.drag(body, const Offset(0, -200));
        await _settle(tester);
        expect(
          chrome.mastheadScrollOffset.value,
          greaterThan(0),
          reason: '滚动驱动页头大字收缩',
        );
        await _unmount(tester);
      });

      testWidgets('[$ds] 牌组列表：空库给出「添加第一张卡」，加卡后显示新卡计数', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          page: const SrsDeckListPage(),
        );
        expect(
          isGlassDesign(tester.element(find.byType(SrsDeckListPage))),
          apple,
        );
        expect(find.byKey(const ValueKey<String>('srs-empty')), findsOneWidget);
        // 宽屏：左栏牌组树 + 右栏选中牌组详情，名字两边各有一份，按行取。
        expect(
          find.descendant(
            of: find.byKey(ValueKey<String>('srs-deck-${store.defaultDeckId}')),
            matching: find.text('Default'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            ValueKey<String>('srs-home-detail-${store.defaultDeckId}'),
          ),
          findsOneWidget,
          reason: '宽屏右栏默认显示第一个顶层牌组',
        );
        expect(
          find.byKey(const ValueKey<String>('srs-home-start')),
          findsNothing,
          reason: '没有卡：没有今日计划，也不给「开始复习」',
        );

        await _unmount(tester);
        await _addLapis(tester, store, '食べる');
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          page: const SrsDeckListPage(),
        );
        expect(find.byKey(const ValueKey<String>('srs-empty')), findsNothing);
        final Finder row = find.byKey(
          ValueKey<String>('srs-deck-${store.defaultDeckId}'),
        );
        expect(row, findsOneWidget);
        expect(
          // Fushi 的行尾另有一列「总数」（同样是 1），限定在三个计数里找。
          find.descendant(
            of: apple
                ? row
                : find.descendant(
                    of: row,
                    matching: find.byType(SrsDeckCountCells),
                  ),
            matching: find.text('1'),
          ),
          findsOneWidget,
          reason: '一张新卡：新卡计数为 1',
        );
        expect(
          find.descendant(
            of: row,
            matching: find.byKey(
              ValueKey<String>('srs-deck-review-${store.defaultDeckId}'),
            ),
          ),
          findsOneWidget,
          reason: '有活的行尾有播放按钮',
        );
        expect(
          find.byKey(const ValueKey<String>('srs-home-today-title')),
          findsNothing,
          reason: '有卡要复习时不显示「今天还剩 N 张」大标题',
        );
        // 「开始复习」只有一处：Apple 在页头主按钮，M3E 在今天剩余那张卡里、挨着张数（用户 2026-12-25）。
        expect(
          find.byKey(
            ValueKey<String>(apple ? 'srs-masthead-start' : 'srs-home-start'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            ValueKey<String>(apple ? 'srs-home-start' : 'srs-masthead-start'),
          ),
          findsNothing,
        );
        // 顶栏动作：添加笔记 / 浏览 / 冲突 / 新建牌组 / 导入。
        expect(
          find.byKey(const ValueKey<String>('srs_add_note')),
          findsWidgets,
        );
        await _unmount(tester);
      });

      testWidgets('[$ds] 牌组列表手机竖屏（412 宽，三级嵌套）：每级名字完整可见、行紧凑、长按出菜单', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await tester.runAsync(() async {
          await store.ensureDeckPath('Lapis');
          for (final String leaf in <String>['Vocabulary', 'N3', 'Kanji']) {
            await store.ensureDeckPath('Spark::JP-Mining-Note::$leaf');
          }
        });
        await _addLapis(tester, store, '食べる');
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          page: const SrsDeckListPage(),
          // 测的是 412 的手机宽度；高度放到首页头部（今日计划 + 开始复习）之下 7 行都在首屏、
          // 都已构建（懒列表只建可见行）。
          size: const Size(412, 1400),
        );
        expect(tester.takeException(), isNull, reason: '窄屏行不溢出');
        // Apple 折成两行的名字（行高按两行算，不进下面「单行行高」的检查）。
        final Set<String> wrapped = <String>{};
        for (final String name in <String>[
          'Default',
          'Lapis',
          'Spark',
          'JP-Mining-Note',
          'Vocabulary',
          'N3',
          'Kanji',
        ]) {
          final Finder title = find.text(name);
          expect(title, findsOneWidget, reason: '$name 在列表里');
          // 名字完整排下（不是只剩省略号）：此前真机上二级只剩「JP-…」、三级完全不显示。
          final RenderParagraph p = tester.renderObject<RenderParagraph>(title);
          if (apple) {
            // Apple（方案 A）行首是 30 的牌组图标 + 36 的展开三角命中区、行尾多一列 44 的 ▶，
            // 412 宽下名字列逐级约 140 / 118 / 96（测试字体每字 1em，真机 SF 约 0.55em）。
            // 守「每级名字都有地方排」：最深一级也至少排得下 5 个字；一行排得下的不截断，
            // 排不下的折成两行（窄屏行 maxLines 2），而不是在一行里只剩省略号。
            final double fs = p.text.style!.fontSize!;
            expect(
              p.constraints.maxWidth,
              greaterThanOrEqualTo(5 * fs),
              reason: '$name 那一级的名字列至少排得下 5 个字',
            );
            if (name.length * fs <= p.constraints.maxWidth) {
              expect(p.didExceedMaxLines, isFalse, reason: '$name 没被省略号截断');
            } else {
              expect(
                p.size.height,
                greaterThanOrEqualTo(2 * fs),
                reason: '$name 一行排不下时折成两行',
              );
              wrapped.add(name);
            }
          } else {
            expect(p.didExceedMaxLines, isFalse, reason: '$name 没被省略号截断');
          }
          expect(p.size.width, greaterThan(0), reason: '$name 有宽度');
        }
        // 紧凑：单行名的行高不超过 56（改前每行 ~76，一屏只放得下约 8 行）。
        final Finder rows = find.byWidgetPredicate(
          (Widget w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('srs-deck-') &&
              !(w.key! as ValueKey<String>).value.contains('toggle') &&
              !(w.key! as ValueKey<String>).value.contains('indent') &&
              !(w.key! as ValueKey<String>).value.contains('progress') &&
              !(w.key! as ValueKey<String>).value.contains('review'),
        );
        expect(rows, findsNWidgets(7));
        for (final Element e in rows.evaluate()) {
          final Finder row = find.byWidget(e.widget);
          if (wrapped.any(
            (String n) => find
                .descendant(of: row, matching: find.text(n))
                .evaluate()
                .isNotEmpty,
          )) {
            continue;
          }
          expect(
            tester.getSize(row).height,
            lessThanOrEqualTo(56),
            reason: '窄屏单行牌组行高',
          );
        }
        // 窄屏不画行尾「⋯」，长按行弹出同一份牌组菜单（页头大字自己的「⋯」不算行尾）。
        expect(
          find.descendant(of: rows, matching: find.byTooltip(t.srs_deck_menu)),
          findsNothing,
        );
        await tester.longPress(find.text('Vocabulary'));
        await _settle(tester);
        expect(find.text(t.srs_deck_rename), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settle(tester);
        await _unmount(tester);
      });

      testWidgets('[$ds] 牌组拖放：拖到行中间 = 挪成子牌组、拖到行上缘 = 排到它前面；拖着子牌组出现「移到顶层」落点', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await tester.runAsync(() async {
          await store.createDeck('Alpha');
          await store.createDeck('Beta');
        });
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          page: const SrsDeckListPage(),
          // 单栏（窄于双栏阈值 840、行宽于 480）：宽屏右栏详情会再画一份选中牌组的名字。
          size: const Size(600, 900),
        );
        Future<List<String>> names() async => (await tester.runAsync(
          store.deckSummaries,
        ))!.map((SrsDeckSummary d) => d.fullName).toList();
        final Finder zone = find.byKey(
          const ValueKey<String>('srs-drop-top-level'),
        );

        // 拖着顶层牌组：没有「移到顶层」落点。
        TestGesture g = await tester.startGesture(
          tester.getCenter(find.text('Beta')),
          kind: PointerDeviceKind.mouse,
        );
        await g.moveBy(const Offset(0, 24));
        await tester.pump();
        expect(zone, findsNothing);
        await g.moveTo(tester.getCenter(find.text('Alpha')));
        await tester.pump();
        // 放下 = 挪牌组（写库）；写完牌组列表按新修订号重读，后面的拖放要按新树找行。
        await srsUntilWritten(
          tester,
          () => g.up(),
          reloads: <ProviderListenable<AsyncValue<Object?>>>[
            srsDeckListProvider,
          ],
        );
        expect(await names(), contains('Alpha::Beta'));

        // 拖着子牌组：顶上出现落点，放下 = 回到顶层。
        g = await tester.startGesture(
          tester.getCenter(find.text('Beta')),
          kind: PointerDeviceKind.mouse,
        );
        await g.moveBy(const Offset(0, 24));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(zone, findsOneWidget);
        await g.moveTo(tester.getCenter(zone));
        await tester.pump();
        // 放下 = 挪牌组（写库）；写完牌组列表按新修订号重读，后面的拖放要按新树找行。
        await srsUntilWritten(
          tester,
          () => g.up(),
          reloads: <ProviderListenable<AsyncValue<Object?>>>[
            srsDeckListProvider,
          ],
        );
        final List<String> after = await names();
        expect(after, contains('Beta'));
        expect(after, isNot(contains('Alpha::Beta')));
        expect(zone, findsNothing);
        expect(after.indexOf('Alpha'), lessThan(after.indexOf('Beta')));

        // 拖到 Alpha 行的上缘 = 同级排到 Alpha 前面（不是挪成子牌组）。
        final String alphaId = (await tester.runAsync(
          store.deckSummaries,
        ))!.firstWhere((SrsDeckSummary d) => d.fullName == 'Alpha').deck.id;
        final Rect alphaRow = tester.getRect(
          find.byKey(ValueKey<String>('srs-drag-$alphaId')),
        );
        g = await tester.startGesture(
          tester.getCenter(find.text('Beta')),
          kind: PointerDeviceKind.mouse,
        );
        await g.moveBy(const Offset(0, -24));
        await tester.pump();
        await g.moveTo(Offset(alphaRow.center.dx, alphaRow.top + 3));
        await tester.pump();
        // 放下 = 挪牌组（写库）；写完牌组列表按新修订号重读，后面的拖放要按新树找行。
        await srsUntilWritten(
          tester,
          () => g.up(),
          reloads: <ProviderListenable<AsyncValue<Object?>>>[
            srsDeckListProvider,
          ],
        );
        final List<String> reordered = await names();
        expect(reordered, isNot(contains('Alpha::Beta')));
        expect(reordered.indexOf('Beta'), lessThan(reordered.indexOf('Alpha')));
        await _unmount(tester);
      });

      testWidgets('[$ds] 宽屏（iPad）触屏长按牌组行 = 弹牌组菜单，不再起拖动排序；菜单里有「移动到…」', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await tester.runAsync(() async {
          await store.createDeck('Alpha');
          await store.createDeck('Beta');
        });
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          page: const SrsDeckListPage(),
          // 单栏且行宽 >= 480：非紧凑行，原先触屏长按在这里是拖动排序。
          size: const Size(600, 900),
        );
        final TestGesture g = await tester.startGesture(
          tester.getCenter(find.text('Beta')),
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(const Duration(milliseconds: 700));
        await g.up();
        await _settle(tester);
        expect(find.text(t.srs_deck_rename), findsOneWidget);
        expect(find.text(t.srs_deck_move), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settle(tester);
        await _unmount(tester);
      });

      testWidgets('[$ds] 牌组列表「导入」：一个入口列出 Anki 迁移 / 文件 / 制卡历史三种来源', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          page: const SrsDeckListPage(),
        );
        // 旧的分散入口不再出现在顶栏 / ⋯ 里。
        expect(
          find.byKey(const ValueKey<String>('srs_anki_migrate')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('srs_history_import')),
          findsNothing,
        );
        // Apple：「导入」在页头分节「⋯」的「牌组」节里（方案 A），先开菜单。
        if (apple) {
          await tester.tap(find.byKey(const ValueKey<String>('srs_home_more')));
          await _settle(tester);
        }
        await tester.tap(
          find.byKey(const ValueKey<String>('srs_import')).first,
        );
        await _settle(tester);
        expect(find.text(t.srs_anki_migrate), findsOneWidget);
        expect(find.text(t.srs_import_file), findsOneWidget);
        expect(find.text(t.srs_history_import), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settle(tester);
        await _unmount(tester);
      });

      testWidgets('[$ds] 牌组列表宽屏：行尾是三列计数 + 播放（不放「⋯」，右键出菜单），子牌组行首不放图标', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await tester.runAsync(
          () => store.ensureDeckPath('Spark::JP-Mining-Note::Vocabulary'),
        );
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          page: const SrsDeckListPage(),
          // 宽屏牌组树排在首行三块（今日 / 牌组 / 热力图）之下：高度放到整棵树都在首屏
          // （懒列表只建可见行）。
          size: const Size(1100, 1600),
        );
        expect(tester.takeException(), isNull);
        expect(
          find.byWidgetPredicate(
            (Widget w) =>
                w.runtimeType.toString().startsWith('FushiPopupMenuButton'),
          ),
          findsNothing,
          reason: '方案 D：行尾只有三色计数与播放按钮，菜单走右键 / 菜单键 / 右栏「选项」',
        );
        expect(
          find.byType(apple ? SrsAppleCountTriple : SrsDeckCountCells),
          findsNWidgets(3),
          reason: '三行各一组计数（空着又没有子牌组的 Default 不显示，见 srsVisibleDecks）',
        );
        expect(find.byType(FushiListLeadingIcon), findsNothing);
        await tester.tap(find.text('Vocabulary'), buttons: kSecondaryButton);
        await _settle(tester);
        expect(
          find.text(t.srs_deck_rename),
          findsOneWidget,
          reason: '右键行出牌组菜单',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settle(tester);
        // 反馈 Ne6WHI9TYE：右键菜单要在指针处弹出，不是行的右端。
        final Offset click = tester.getCenter(find.text('Vocabulary'));
        await tester.tapAt(click, buttons: kSecondaryButton);
        await _settle(tester);
        // 第一项（自定义学习）贴着按下点；不拿「重命名」，它排在第四项。
        final Offset menuItem = tester.getTopLeft(
          find.text(t.srs_custom_study_title),
        );
        expect(
          (menuItem.dx - click.dx).abs(),
          lessThan(80),
          reason: '菜单左缘贴着右键按下点（$click），实际菜单项在 $menuItem',
        );
        expect(
          (menuItem.dy - click.dy).abs(),
          lessThan(80),
          reason: '菜单顶边贴着右键按下点（$click），实际菜单项在 $menuItem',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settle(tester);
        await _unmount(tester);
      });

      testWidgets('[$ds] 牌组菜单「导出此牌组」：导出选项对话框标题写明只导出这个牌组（全名）', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await tester.runAsync(
          () => store.ensureDeckPath('Spark::JP::Vocabulary'),
        );
        // 导出流程读写「上次的导出选项」偏好：给 app 接一份内存库上的偏好仓库。
        final FushiDatabase prefsDb = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        addTearDown(prefsDb.close);
        final PreferencesRepository prefs = PreferencesRepository(prefsDb);
        await tester.runAsync(prefs.loadFromDb);
        final SrsTestAppModel app = SrsTestAppModel()
          ..wirePreferencesForTesting(prefs);
        final int errorsBefore = ErrorLogService.instance.entries.length;
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          app: app,
          page: const SrsDeckListPage(),
          size: const Size(1100, 1600),
          overrides: <Override>[
            srsMediaStoreProvider.overrideWith(
              (Ref ref) async => SrsMediaStore(Directory.systemTemp),
            ),
          ],
        );
        await tester.tap(find.text('Vocabulary'), buttons: kSecondaryButton);
        await _settle(tester);
        expect(find.text(t.srs_deck_export), findsOneWidget);
        await tester.tap(find.text(t.srs_deck_export));
        final Finder title = find.text(
          t.srs_export_deck_title(deck: 'Spark::JP::Vocabulary'),
        );
        // 弹框前要读牌组树、算子树里有没有 FSRS-7（真 DB 读），等它出来。
        await srsPumpUntil(tester, () {
          final List<ErrorLogEntry> errors = ErrorLogService.instance.entries
              .skip(errorsBefore)
              .where((ErrorLogEntry e) => e.source == 'SrsDeckList.exportDeck')
              .toList();
          if (errors.isNotEmpty) fail('导出流程抛错：${errors.first.error}');
          return title.evaluate().isNotEmpty;
        }, what: '「导出此牌组」的选项对话框');
        await _settle(tester);
        expect(title, findsOneWidget);
        expect(find.text(t.srs_export_options_title), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settle(tester);
        await _unmount(tester);
      });

      testWidgets(
        '[$ds] 复习首页：纯 RWKV 的库不画空的「未来 7 天」，改画「RWKV 此刻」（三段计数、停下后新增、回忆率分布）',
        (WidgetTester tester) async {
          final SrsDbStore store = await _openStore(tester);
          await _addLapis(tester, store, '食べる');
          final List<int> bins = List<int>.filled(20, 0)
            ..[17] = 2
            ..[18] = 3
            ..[19] = 5;
          final SrsHomeStats stats = SrsHomeStats(
            doneToday: 0,
            averageMsPerCard: 0,
            streak: 0,
            today: 20000,
            forecast: const <int>[0, 0, 0, 0, 0, 0, 0],
            rwkvNow: SrsRwkvNow(
              total: 10,
              due: 2,
              near: 3,
              dailyAverage: 1,
              ahead: const <int>[1, 4, 6],
              recallBins: bins,
            ),
            hasDueDateCards: false,
            desiredRetention: 0.9,
          );
          await _pumpPage(
            tester,
            store: store,
            apple: apple,
            page: const SrsDeckListPage(),
            size: const Size(412, 915),
            overrides: <Override>[
              srsHomeStatsProvider.overrideWith((Ref ref) async => stats),
            ],
          );
          await _settle(tester);
          expect(tester.takeException(), isNull);
          // 先滚到树下最后一张统计卡：不然「未来 7 天」没出现可能只是还没构建。
          await _scrollHomeTo(
            tester,
            find.byKey(const ValueKey<String>('srs-home-rwkv-now')),
          );
          expect(
            find.byKey(
              const ValueKey<String>('srs-home-forecast'),
              skipOffstage: false,
            ),
            findsNothing,
            reason: 'RWKV 卡没有到期日，未来 7 天恒为空，不画',
          );
          expect(
            find.byKey(
              const ValueKey<String>('srs-home-rwkv-now'),
              skipOffstage: false,
            ),
            findsOneWidget,
          );
          String label(String key) => tester
              .widget<Semantics>(
                find.byKey(ValueKey<String>(key), skipOffstage: false),
              )
              .properties
              .label!;
          // BUG-5170（应用内反馈 TcVEYa3z46）：第一项是「低于目标」，不叫「到期」——它和头部「N 到期」（今天的出卡
          // 队列，含每天最少复习数补足、扣同日间隔暂缓）不是一个口径；两数不同时面板写明今天排队多少张。
          expect(
            label('srs-home-rwkv-below'),
            '${t.srs_stats_rwkv_now_below_target} 2',
          );
          expect(
            find.byKey(
              const ValueKey<String>('srs-home-rwkv-due'),
              skipOffstage: false,
            ),
            findsNothing,
          );
          final SrsDeckListData deckList = ProviderScope.containerOf(
            tester.element(
              find.byKey(
                const ValueKey<String>('srs-home-rwkv-now'),
                skipOffstage: false,
              ),
            ),
          ).read(srsDeckListProvider).requireValue!;
          expect(deckList.rwkvPending, isFalse);
          final int queued = deckList.todayReview;
          expect(queued, isNot(2));
          if (apple) {
            // Apple（方案 A 拍板点 4）：队列说明收在 ⓘ 后面，点开才出现。
            expect(
              find.text(
                t.srs_home_rwkv_queue_note(n: queued),
                skipOffstage: false,
              ),
              findsNothing,
            );
            final Finder info = find.byKey(
              const ValueKey<String>('srs-home-rwkv-queue-info'),
              skipOffstage: false,
            );
            await tester.ensureVisible(info);
            await _settle(tester);
            await tester.tap(info);
            await _settle(tester);
          }
          expect(
            find.text(
              t.srs_home_rwkv_queue_note(n: queued),
              skipOffstage: false,
            ),
            findsOneWidget,
            reason: '头部到期 $queued 与低于目标 2 不同，面板要写明今天排队的张数',
          );
          expect(label('srs-home-rwkv-near'), '${t.srs_stats_rwkv_now_near} 3');
          expect(label('srs-home-rwkv-safe'), '${t.srs_home_rwkv_safe} 5');
          expect(
            find.text(
              t.srs_home_rwkv_ahead(h1: 1, h3: 4, day: 6),
              skipOffstage: false,
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(
              const ValueKey<String>('srs-home-rwkv-recall-chart'),
              skipOffstage: false,
            ),
            findsOneWidget,
          );
          await _unmount(tester);
        },
      );

      testWidgets(
        '[$ds] 复习首页（手机）：没活的行点行进牌组详情、有活的行点行直接复习、返回键逐层回退、播放 / 「开始复习」/ 详情「复习这个牌组」直接复习、长按出菜单（「牌组详情」进详情页）',
        (WidgetTester tester) async {
          final SrsDbStore store = await _openStore(tester);
          final (String spark, String jp, String vocab) = (await tester
              .runAsync(() async {
                final String vocab = await store.ensureDeckPath(
                  'Spark::JP::Vocabulary',
                );
                await store.ensureDeckPath('Spark::JP::Kanji');
                final SrsDeckTree tree = await store.deckTree();
                final String jp = tree.parentOf(vocab)!;
                return (tree.parentOf(jp)!, jp, vocab);
              }))!;
          await _addLapis(tester, store, '食べる');
          final String def = store.defaultDeckId;
          await _pumpPage(
            tester,
            store: store,
            apple: apple,
            page: const SrsDeckListPage(),
            size: const Size(412, 915),
          );
          expect(tester.takeException(), isNull);
          Finder row(String id) => find.byKey(ValueKey<String>('srs-deck-$id'));
          Finder detail(String id) =>
              find.byKey(ValueKey<String>('srs-home-detail-$id'));
          Future<void> tapRow(String id, String name) async {
            await tester.tap(
              find.descendant(of: row(id), matching: find.text(name)),
            );
            await _settle(tester);
          }

          Future<void> expectReviewOf(String deckId) async {
            final Finder review = find.byType(SrsReviewPage);
            expect(review, findsOneWidget);
            expect(tester.widget<SrsReviewPage>(review).deckId, deckId);
            Navigator.of(tester.element(review)).pop();
            await _settle(tester);
            expect(review, findsNothing);
          }

          // 树下两张统计卡在窄屏一律上下排（用户 2026-11-06：412 宽并排时热力图只剩
          // 三个月、到期图挤掉一半星期）。
          await _settle(tester);
          // Apple 是热力图在上、未来 7 天在下；M3E 是前后一周在上、学习记录在下（用户 2026-12-25）。
          const ValueKey<String> heatKey = ValueKey<String>('srs-home-heatmap');
          final ValueKey<String> upperKey = apple
              ? heatKey
              : const ValueKey<String>('srs-home-week');
          final ValueKey<String> lowerKey = apple
              ? const ValueKey<String>('srs-home-forecast')
              : heatKey;
          await _scrollHomeTo(tester, find.byKey(lowerKey));
          final Rect upper = tester.getRect(
            find.byKey(upperKey, skipOffstage: false),
          );
          final Rect lower = tester.getRect(
            find.byKey(lowerKey, skipOffstage: false),
          );
          expect(lower.top, greaterThanOrEqualTo(upper.bottom));
          expect(lower.width, moreOrLessEquals(upper.width));
          await _scrollHomeTo(
            tester,
            find.byKey(const ValueKey<String>('srs-home-today')),
            delta: -200,
          );
          // 根层：今日计划 + 整棵牌组树（没有单独的整理模式），没有详情。
          expect(
            find.byKey(const ValueKey<String>('srs-home-today')),
            findsOneWidget,
          );
          for (final String id in <String>[def, spark, jp, vocab]) {
            expect(row(id), findsOneWidget);
          }
          expect(detail(spark), findsNothing);
          expect(
            find.byKey(const ValueKey<String>('srs_organize')),
            findsNothing,
          );

          // 没活的行点行：进该牌组的详情页（面包屑 + 详情 + 子牌组清单），不开复习。
          await tapRow(spark, 'Spark');
          expect(
            find.byType(SrsReviewPage),
            findsNothing,
            reason: '没活的行点行不开复习',
          );
          expect(detail(spark), findsOneWidget);
          // Apple 用页头返回键逐层回退，不画面包屑（方案 A）。
          expect(
            find.byKey(const ValueKey<String>('srs-home-breadcrumb')),
            apple ? findsNothing : findsOneWidget,
          );
          expect(row(jp), findsOneWidget, reason: '详情页下面是它的子牌组');
          expect(row(spark), findsNothing);
          expect(row(def), findsNothing);
          await tapRow(jp, 'JP');
          expect(detail(jp), findsOneWidget);
          expect(row(vocab), findsOneWidget);
          await tapRow(vocab, 'Vocabulary');
          expect(detail(vocab), findsOneWidget);
          expect(
            find.byKey(const ValueKey<String>('srs-home-subdecks-header')),
            findsNothing,
            reason: '叶子牌组没有子牌组清单',
          );

          // 系统返回键：逐层回上一层，到根层才交给路由。
          await tester.binding.handlePopRoute();
          await _settle(tester);
          expect(detail(jp), findsOneWidget);
          await tester.binding.handlePopRoute();
          await _settle(tester);
          expect(detail(spark), findsOneWidget);
          await tester.binding.handlePopRoute();
          await _settle(tester);
          expect(detail(spark), findsNothing);
          expect(row(spark), findsOneWidget);
          expect(find.byType(SrsDeckListPage), findsOneWidget);

          // 行尾播放：直接复习这个牌组。
          await tester.tap(
            find.byKey(ValueKey<String>('srs-deck-review-$def')),
          );
          await _settle(tester);
          await expectReviewOf(def);
          expect(
            find
                .byKey(ValueKey<String>('srs-deck-review-$spark'))
                .hitTestable(),
            findsNothing,
            reason: '没活的行播放按钮只留位、不可点',
          );

          // 有活的行点行（拍板台 Zb_fKx6zWU 方案 a）：与播放钮同一入口，直接复习，不进详情页。
          await tapRow(def, 'Default');
          expect(detail(def), findsNothing, reason: '有活的行点行不进详情页');
          await expectReviewOf(def);
          expect(detail(def), findsNothing);

          // 长按行（窄屏）：弹出牌组菜单，第一项「牌组详情」。
          await tester.longPress(
            find.descendant(of: row(spark), matching: find.text('Spark')),
          );
          await _settle(tester);
          expect(find.text(t.srs_deck_rename), findsOneWidget);
          expect(find.text(t.srs_deck_details), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await _settle(tester);

          // 「开始复习」：从第一个还有活的顶层牌组开始（这里是有一张新卡的默认牌组）。
          // 窄屏两套外观的主按钮都在今日卡底部。
          await tester.tap(
            find.byKey(const ValueKey<String>('srs-home-start')),
          );
          await _settle(tester);
          await expectReviewOf(def);

          // 有活的行看详情：长按 → 菜单「牌组详情」进详情页（不开复习）；详情页「复习这个牌组」。
          await tester.longPress(
            find.descendant(of: row(def), matching: find.text('Default')),
          );
          await _settle(tester);
          await tester.tap(find.text(t.srs_deck_details));
          await _settle(tester);
          expect(find.byType(SrsReviewPage), findsNothing);
          expect(detail(def), findsOneWidget);
          await tester.binding.handlePopRoute();
          await _settle(tester);
          expect(detail(def), findsNothing);

          // 点有活的行的计数区：同样进详情页。
          await tester.tap(
            find.byKey(ValueKey<String>('srs-counts-details-$def')),
          );
          await _settle(tester);
          expect(find.byType(SrsReviewPage), findsNothing, reason: '点计数区看详情');
          expect(detail(def), findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey<String>('srs-home-detail-review')),
          );
          await _settle(tester);
          await expectReviewOf(def);
          expect(tester.takeException(), isNull);
          await _unmount(tester);
        },
      );

      testWidgets(
        '[$ds] 复习首页（宽屏）：双栏，没活的行点行 = 选中（右栏换详情、不开复习），有活的行点行 / 播放 = 复习，右键菜单「牌组详情」/ 点计数区 = 选中，详情「浏览卡片」带牌组查询',
        (WidgetTester tester) async {
          final SrsDbStore store = await _openStore(tester);
          final String jp = (await tester.runAsync(
            () => store.ensureDeckPath('Spark::JP'),
          ))!;
          final String spark = (await tester.runAsync(
            () async => (await store.deckTree()).parentOf(jp)!,
          ))!;
          await _addLapis(tester, store, '食べる');
          final String def = store.defaultDeckId;
          await _pumpPage(
            tester,
            store: store,
            apple: apple,
            page: const SrsDeckListPage(),
            // 宽屏牌组树排在首行三块之下：高度放到树在首屏。
            size: const Size(1100, 1600),
          );
          // 首页统计（热力图 / 预测）要读整库复习日志，多给几轮真异步。
          await _settle(tester, rounds: 40);
          expect(tester.takeException(), isNull);
          Finder row(String id) => find.byKey(ValueKey<String>('srs-deck-$id'));
          Finder detail(String id) =>
              find.byKey(ValueKey<String>('srs-home-detail-$id'));
          expect(
            find.byKey(const ValueKey<String>('srs_organize')),
            findsNothing,
          );
          expect(detail(def), findsOneWidget, reason: '默认选中第一个有活的顶层牌组');
          expect(
            find.byKey(const ValueKey<String>('srs-home-heatmap')),
            findsOneWidget,
          );
          if (apple) {
            // Apple（方案 A）：三张摘要卡（今日 · 选中牌组 · 连续天数）同一行、等高；
            // 未来 7 天只在牌组卡里出现一次；连续天数卡底部是累计统计。
            expect(
              find.descendant(
                of: detail(def),
                matching: find.text(t.srs_home_forecast_title),
              ),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey<String>('srs-home-forecast')),
              findsNothing,
            );
            final Rect today = tester.getRect(
              find.byKey(const ValueKey<String>('srs-home-today')),
            );
            final Rect deckCard = tester.getRect(detail(def));
            expect(today.top, moreOrLessEquals(deckCard.top), reason: '同一行');
            expect(today.height, moreOrLessEquals(deckCard.height));
            expect(
              find.byKey(const ValueKey<String>('srs-home-today-recent')),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey<String>('srs-home-heatmap-totals')),
              findsOneWidget,
            );
          } else {
            // M3E（用户 2026-12-25 方案 A）：左栏今天剩余 → 牌组表 → 选中牌组，右栏前后一周 → 学习记录；
            // 「未来 7 天」并进前后一周，不再单独一张卡。
            expect(
              find.byKey(const ValueKey<String>('srs-home-forecast')),
              findsNothing,
            );
            Rect rectOf(String key) =>
                tester.getRect(find.byKey(ValueKey<String>(key)));
            final Rect today = rectOf('srs-home-today');
            final Rect decks = _deckTableRect(tester);
            final Rect deckCard = tester.getRect(detail(def));
            final Rect week = rectOf('srs-home-week');
            final Rect record = rectOf('srs-home-heatmap');
            expect(decks.top, greaterThanOrEqualTo(today.bottom));
            expect(
              deckCard.top,
              greaterThanOrEqualTo(decks.bottom),
              reason: '选中牌组的详情单独一张卡，不夹在牌组行之间',
            );
            if (week.left > today.left) {
              expect(week.left, greaterThanOrEqualTo(today.right));
              expect(week.top, moreOrLessEquals(today.top));
            } else {
              expect(week.top, greaterThanOrEqualTo(deckCard.bottom));
            }
            expect(record.top, greaterThanOrEqualTo(week.bottom));
            expect(
              find.byKey(const ValueKey<String>('srs-home-heatmap-totals')),
              findsOneWidget,
            );
          }

          await tester.tap(
            find.descendant(of: row(spark), matching: find.text('Spark')),
          );
          await _settle(tester);
          expect(
            find.byType(SrsReviewPage),
            findsNothing,
            reason: '宽屏没活的行点行 = 选中',
          );
          expect(detail(spark), findsOneWidget);
          expect(detail(def), findsNothing);
          expect(row(spark), findsOneWidget, reason: '树不随选中切换');
          expect(row(jp), findsOneWidget);

          await tester.tap(
            find.byKey(ValueKey<String>('srs-deck-review-$def')),
          );
          await _settle(tester);
          final Finder review = find.byType(SrsReviewPage);
          expect(tester.widget<SrsReviewPage>(review).deckId, def);
          Navigator.of(tester.element(review)).pop();
          await _settle(tester);

          await tester.tap(
            find.byKey(const ValueKey<String>('srs-home-detail-browse')),
          );
          await _settle(tester);
          final Finder browse = find.byType(SrsBrowsePage);
          expect(browse, findsOneWidget);
          expect(
            tester.widget<SrsBrowsePage>(browse).initialQuery,
            srsDeckQuery('Spark'),
          );
          Navigator.of(tester.element(browse)).pop();
          await _settle(tester);

          // 有活的行点行（拍板台 Zb_fKx6zWU 方案 a）：直接复习，选中不变。
          await tester.tap(
            find.descendant(of: row(def), matching: find.text('Default')),
          );
          await _settle(tester);
          expect(tester.widget<SrsReviewPage>(review).deckId, def);
          Navigator.of(tester.element(review)).pop();
          await _settle(tester);
          expect(detail(spark), findsOneWidget, reason: '有活的行点行不改选中');

          // 右键有活的行：菜单第一项「牌组详情」= 选中它。
          await tester.tap(
            find.descendant(of: row(def), matching: find.text('Default')),
            buttons: kSecondaryButton,
            kind: PointerDeviceKind.mouse,
          );
          await _settle(tester);
          await tester.tap(find.text(t.srs_deck_details));
          await _settle(tester);
          expect(find.byType(SrsReviewPage), findsNothing);
          expect(detail(def), findsOneWidget);
          expect(detail(spark), findsNothing);

          // 点计数区：同样选中（触摸上一下点到详情的入口）。
          await tester.tap(
            find.descendant(of: row(spark), matching: find.text('Spark')),
          );
          await _settle(tester);
          expect(detail(spark), findsOneWidget);
          await tester.tap(
            find.byKey(ValueKey<String>('srs-counts-details-$def')),
          );
          await _settle(tester);
          expect(find.byType(SrsReviewPage), findsNothing);
          expect(detail(def), findsOneWidget);
          expect(tester.takeException(), isNull);
          await _unmount(tester);
        },
      );

      testWidgets('[$ds] 复习首页：选中 / 进入的牌组被删后丢掉悬空 id，宽屏回落到仍存在的进入牌组', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        final String jp = (await tester.runAsync(
          () => store.ensureDeckPath('Spark::JP'),
        ))!;
        final String kanji = (await tester.runAsync(
          () => store.ensureDeckPath('Kanji'),
        ))!;
        await _addLapis(tester, store, '食べる');
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          page: const SrsDeckListPage(),
          size: const Size(412, 915),
        );
        Finder row(String id) => find.byKey(ValueKey<String>('srs-deck-$id'));
        Finder detail(String id) =>
            find.byKey(ValueKey<String>('srs-home-detail-$id'));

        // 手机：进入 Spark（_focusId = Spark）。
        final String spark = (await tester.runAsync(
          () async => (await store.deckTree()).parentOf(jp)!,
        ))!;
        await tester.tap(
          find.descendant(of: row(spark), matching: find.text('Spark')),
        );
        await _settle(tester);
        expect(detail(spark), findsOneWidget);

        // 转成宽屏：没有「进入」层，右栏沿用进入的牌组；再点 Kanji 行选中它（宽屏
        // 牌组树排在首行三块之下，高度放到树在首屏）。
        tester.view.physicalSize = const Size(1100, 1600);
        await _settle(tester, rounds: 40);
        expect(detail(spark), findsOneWidget, reason: '宽屏右栏沿用手机进入的牌组');
        await tester.tap(
          find.descendant(of: row(kanji), matching: find.text('Kanji')),
        );
        await _settle(tester);
        expect(detail(kanji), findsOneWidget);

        // 选中的 Kanji 被删（别处 / 同步删掉）：选中 id 必须清掉，右栏回到仍存在的 Spark，
        // 而不是让悬空的选中 id 盖过进入的牌组、掉到默认牌组。
        await tester.runAsync(() => store.deleteDeck(kanji));
        ProviderScope.containerOf(
          tester.element(find.byType(SrsDeckListPage)),
        ).read(srsStoreChangeFeedProvider.notifier).debugEmit();
        await _settle(tester, rounds: 40);
        expect(row(kanji), findsNothing);
        expect(detail(spark), findsOneWidget, reason: '悬空选中 id 已丢弃');
        expect(tester.takeException(), isNull);
        await _unmount(tester);
      });

      testWidgets('[$ds] 牌组列表：父牌组箭头收起 / 展开子牌组，键盘 ←/→ 同样生效并写库', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        final String child = (await tester.runAsync(
          () => store.ensureDeckPath('Parent::Child'),
        ))!;
        final String parent = (await tester.runAsync(
          () async => (await store.deckTree()).parentOf(child)!,
        ))!;
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          page: const SrsDeckListPage(),
        );
        final Finder childRow = find.byKey(ValueKey<String>('srs-deck-$child'));
        final Finder toggle = find.byKey(
          ValueKey<String>('srs-deck-toggle-$parent'),
        );
        double childHeight() => tester.getSize(childRow).height;
        expect(toggle, findsOneWidget, reason: '有子牌组的行才有箭头');
        expect(
          find.byKey(ValueKey<String>('srs-deck-toggle-$child')),
          findsNothing,
        );
        // 首次（无状态）默认展开。
        expect(childHeight(), greaterThan(0));
        expect(
          tester.getSize(toggle).width,
          greaterThanOrEqualTo(apple ? 36 : 48),
        );

        final ProviderContainer container = ProviderScope.containerOf(
          tester.element(find.byType(SrsDeckListPage)),
        );
        final int revisionBefore = container.read(srsRevisionProvider);
        await srsUntilStoreWritten(
          tester,
          store,
          () => tester.tap(toggle),
          settleRounds: _kTreeSettleRounds,
        );
        expect(childHeight(), 0, reason: '收起后后代消失');
        expect(
          await tester.runAsync(
            () async => (await store.deckTree())[parent]!.collapsed,
          ),
          isTrue,
          reason: '折叠写进牌组本身',
        );
        expect(
          container.read(srsRevisionProvider),
          revisionBefore,
          reason: '收起 / 展开只是界面状态，不触发牌组计数 / 角标重读',
        );

        // 之后别处（同步来的对端改动）把它改成展开、列表重读：以重读的数据为准，本地覆盖
        // 不能把它一直钉在「收起」。
        await tester.runAsync(() => store.setDeckCollapsed(parent, false));
        container.read(srsStoreChangeFeedProvider.notifier).debugEmit();
        await _settle(tester);
        expect(childHeight(), greaterThan(0), reason: '重读的数据晚于本地写入：撤掉覆盖');
        await tester.runAsync(() => store.setDeckCollapsed(parent, true));
        container.read(srsStoreChangeFeedProvider.notifier).debugEmit();
        await _settle(tester, rounds: _kTreeSettleRounds);
        expect(childHeight(), 0);

        await srsUntilStoreWritten(tester, store, () => tester.tap(toggle));
        expect(childHeight(), greaterThan(0), reason: '再展开后代出现');

        // 键盘：焦点在父牌组行内（这里取行首箭头按钮；真 app 里整行卡片的焦点目标同在行内）
        // ← 收起、→ 展开。测试没挂 FushiFocusRoot，Apple 卡片不挂焦点目标，所以不用标题找焦点。
        // Apple 的焦点目标是整行（FushiAppleRow，Enter = 点行），三角在行内：取行里的焦点节点。
        final Element toggleElement = apple
            ? tester.element(
                find
                    .ancestor(of: toggle, matching: find.byType(FushiAppleRow))
                    .first,
              )
            : tester.element(toggle);
        final FocusNode rowFocus = FocusManager.instance.rootScope.descendants
            .firstWhere((FocusNode n) {
              bool inside = false;
              n.context?.visitAncestorElements((Element e) {
                if (identical(e, toggleElement)) {
                  inside = true;
                  return false;
                }
                return true;
              });
              return inside && n.canRequestFocus;
            });
        rowFocus.requestFocus();
        await tester.pump();
        expect(rowFocus.hasPrimaryFocus, isTrue);
        await srsUntilStoreWritten(
          tester,
          store,
          () => tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft),
          settleRounds: _kTreeSettleRounds,
        );
        expect(childHeight(), 0);
        expect(
          await tester.runAsync(
            () async => (await store.deckTree())[parent]!.collapsed,
          ),
          isTrue,
        );
        await srsUntilStoreWritten(
          tester,
          store,
          () => tester.sendKeyEvent(LogicalKeyboardKey.arrowRight),
        );
        expect(childHeight(), greaterThan(0));
        expect(
          await tester.runAsync(
            () async => (await store.deckTree())[parent]!.collapsed,
          ),
          isFalse,
        );

        // Apple：整个行首（缩进 + 箭头 + 牌组图标）都是展开 / 收起的命中区；M3E：箭头跟在名字后面，箭头框
        // 48 见方连同两侧留白都算折叠，不会打开复习（用户 2026-10-16：太容易误触开始复习）。
        final Finder leading = find.byKey(
          ValueKey<String>('srs-deck-leading-toggle-$parent'),
        );
        expect(leading, findsOneWidget);
        final Rect leadingRect = tester.getRect(leading);
        if (!apple) {
          expect(leadingRect.width, greaterThanOrEqualTo(48));
          expect(leadingRect.height, greaterThanOrEqualTo(48));
        }
        await tester.tapAt(
          Offset(leadingRect.right - 4, leadingRect.center.dy),
        );
        await _settle(tester, rounds: _kTreeSettleRounds);
        expect(childHeight(), 0, reason: '点行首图标收起后代');
        expect(find.byType(SrsReviewPage), findsNothing, reason: '没有进入复习');
        // 左缘同样算折叠区（M3E 再往外 6px 的留白也算）。
        await tester.tapAt(
          Offset(leadingRect.left + (apple ? 1 : -6), leadingRect.center.dy),
        );
        await _settle(tester);
        expect(childHeight(), greaterThan(0), reason: '点行首左缘重新展开');
        expect(find.byType(SrsReviewPage), findsNothing, reason: '没有进入复习');
        await _unmount(tester);
      });

      testWidgets('[$ds] 复习页 ⋯：卡面样式入口按笔记类型分流（Fushi 卡片 → 外观页；其它 → 模板编辑器）', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await _addLapis(tester, store, '食べる');
        await tester.runAsync(
          () => store.createNote(
            noteTypeId: store.fushiCardNoteTypeId,
            fieldsById: <String, String>{
              srsFushiCardFieldId(_kProfile, 'Expression'): '飲む',
            },
          ),
        );
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'Default'),
        );
        final String lapisLabel = t.srs_card_edit_template(name: 'Lapis');
        // 菜单项在 MD3 可能平铺、可能收进顶栏 ⋯；Apple 是页头图标按钮（文字进 tooltip），
        // iOS 档最多平铺 3 颗（kFushiAppleIosHeaderMaxActions），其余收进页头 ⋯。
        Future<bool> hasItem(String label, {String? itemKey}) async {
          final String key =
              itemKey ??
              (label == t.srs_card_appearance_title
                  ? 'srs_review_appearance'
                  : 'srs_review_edit_template');
          if (find.text(label).evaluate().isNotEmpty ||
              find.byKey(ValueKey<String>(key)).evaluate().isNotEmpty) {
            return true;
          }
          final Finder more = find.byKey(
            apple
                ? kFushiHeaderOverflowMenuKey
                : const ValueKey<String>('fushi_floating_toolbar_overflow'),
          );
          if (more.evaluate().isEmpty) return false;
          await tester.tap(more.first);
          await _settle(tester);
          final bool found = find.text(label).evaluate().isNotEmpty;
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await _settle(tester);
          return found;
        }

        final bool firstIsLapis = find
            .textContaining('食べる')
            .evaluate()
            .isNotEmpty;
        final String expected = firstIsLapis
            ? lapisLabel
            : t.srs_card_appearance_title;
        final String unexpected = firstIsLapis
            ? t.srs_card_appearance_title
            : lapisLabel;
        expect(await hasItem(expected), isTrue);
        expect(await hasItem(unexpected), isFalse);
        // 顶栏只剩一个卡面样式入口：「卡面跟随设计系统」「只留重来 / 良好」两个显示开关
        // 收进了「复习选项」面板，不再各占一颗（以前与模板入口同用调色板图标、并排两颗）。
        expect(
          await hasItem(
            t.srs_card_appearance_design_skin,
            itemKey: 'srs_review_design_skin',
          ),
          isFalse,
        );
        expect(
          await hasItem(
            t.srs_review_hide_hard_easy,
            itemKey: 'srs_review_hide_hard_easy',
          ),
          isFalse,
        );
        // 模板编辑器入口用代码图标，不与卡面外观的调色板图标撞成一样。
        final Finder tpl = find.byKey(
          const ValueKey<String>('srs_review_edit_template'),
        );
        if (tpl.evaluate().isNotEmpty) {
          expect(
            find.descendant(
              of: tpl.first,
              matching: find.byIcon(FushiIcons.appearance),
            ),
            findsNothing,
          );
        }
        await _unmount(tester);
      });

      testWidgets('[$ds] 复习页：显示答案 → 评分预览 → 评分', (WidgetTester tester) async {
        final SrsDbStore store = await _openStore(tester);
        await _useFsrs7(tester, store);
        await _addLapis(tester, store, '食べる');
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'Default'),
        );
        expect(
          find.byKey(const ValueKey<String>('srs-face-question')),
          findsOneWidget,
        );
        expect(find.textContaining('食べる'), findsWidgets);
        // 按钮自带文字：悬停不弹重复的「文字 + 快捷键」提示（用户 11-20）。
        expect(
          find.ancestor(
            of: find.byKey(const ValueKey<String>('srs-show-answer')),
            matching: find.byType(FushiTooltip),
          ),
          findsNothing,
        );

        await tester.tap(find.byKey(const ValueKey<String>('srs-show-answer')));
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('srs-face-answer')),
          findsOneWidget,
        );
        for (int r = 1; r <= 4; r++) {
          expect(find.byKey(ValueKey<String>('srs-rate-$r')), findsOneWidget);
          expect(
            find.descendant(
              of: find.byKey(ValueKey<String>('srs-rate-$r')),
              matching: find.byType(FushiTooltip),
            ),
            findsNothing,
          );
        }
        // 「简单」直接毕业到复习队列：至少有一个按天计的间隔预览（带 fuzz，不钉具体值）。
        expect(
          find.byWidgetPredicate(
            (Widget w) =>
                w is Text &&
                RegExp(r'^\d+(\.\d+)?(d|mo|y)$').hasMatch(w.data ?? ''),
          ),
          findsWidgets,
        );

        await srsUntilStoreWritten(
          tester,
          store,
          () => tester.tap(find.byKey(const ValueKey<String>('srs-rate-4'))),
          until: () => find
              .byKey(const ValueKey<String>('srs-review-finished'))
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.byKey(const ValueKey<String>('srs-review-finished')),
          findsOneWidget,
        );
        final SrsCardCacheRow? card = await tester.runAsync<SrsCardCacheRow>(
          () async {
            final List<SrsDeckSummary> s = await store.deckSummaries();
            expect(s.single.reviewCount, 0);
            final String noteId = (await store.listNotes()).single.id;
            return (await store.cardsOfNote(noteId)).single;
          },
        );
        expect(card!.queue, SrsQueue.review.wire);
        await _unmount(tester);
      });

      testWidgets('[$ds] 复习页 ⋯「隐藏困难和简单」：评分栏只剩重来 / 良好，按 2 仍评困难', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        final List<String> noteIds = <String>[
          await _addLapis(tester, store, '食べる'),
          await _addLapis(tester, store, '飲む'),
        ];
        final _HideHardEasyApp app = _HideHardEasyApp();
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          app: app,
          page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'Default'),
        );
        Finder rate(int r) => find.byKey(ValueKey<String>('srs-rate-$r'));

        await tester.tap(find.byKey(const ValueKey<String>('srs-show-answer')));
        await _settle(tester);
        for (int r = 1; r <= 4; r++) {
          expect(rate(r), findsOneWidget, reason: '默认四个按钮：$r');
        }

        // 开关在「复习选项」面板里；面板入口在 MD3 可能平铺、可能收进顶栏 ⋯；Apple 是页头
        // 图标按钮，iOS 档超过 3 颗的收进页头 ⋯。
        Future<void> toggle() async {
          final Finder flat = find.byKey(
            const ValueKey<String>('srs_review_layout'),
          );
          if (flat.evaluate().isNotEmpty) {
            await tester.tap(flat.first);
          } else {
            await tester.tap(
              find
                  .byKey(
                    apple
                        ? kFushiHeaderOverflowMenuKey
                        : const ValueKey<String>(
                            'fushi_floating_toolbar_overflow',
                          ),
                  )
                  .first,
            );
            await _settle(tester);
            await tester.tap(find.text(t.srs_review_layout_title).last);
          }
          await _settle(tester);
          // 设置行整行可点（两套设计系统的开关控件不同，点行最稳）；抽屉可滚，先滚到这一行。
          final Finder hideRow = find.byKey(
            const ValueKey<String>('srs-review-layout-hide-hard-easy'),
          );
          await tester.ensureVisible(hideRow);
          await _settle(tester);
          await tester.tap(hideRow);
          await _settle(tester);
          Navigator.of(tester.element(find.byType(SrsReviewLayoutSheet))).pop();
          await _settle(tester);
        }

        await toggle();
        expect(app.hidden, isTrue);
        expect(rate(1), findsOneWidget);
        expect(rate(2), findsNothing);
        expect(rate(3), findsOneWidget);
        expect(rate(4), findsNothing);
        // 两颗均分整行（对齐 AnkiDroid：不留空位）。
        final double w1 = tester.getSize(rate(1)).width;
        final double w3 = tester.getSize(rate(3)).width;
        expect(w1, moreOrLessEquals(w3, epsilon: 0.5));
        expect(
          w1 + w3,
          greaterThan(tester.getSize(find.byType(SrsReviewPage)).width * 0.6),
        );

        // 再点一次关掉：四个按钮回来；再打开。
        await toggle();
        expect(app.hidden, isFalse);
        for (int r = 1; r <= 4; r++) {
          expect(rate(r), findsOneWidget, reason: '关掉后四个按钮：$r');
        }
        await toggle();
        expect(app.hidden, isTrue);

        await srsUntilStoreWritten(
          tester,
          store,
          () => tester.tap(rate(3)),
          until: () => find
              .byKey(const ValueKey<String>('srs-face-question'))
              .evaluate()
              .isNotEmpty,
        );
        // 第二张卡：按钮隐藏了，键盘 2 照样评「困难」。
        await tester.tap(find.byKey(const ValueKey<String>('srs-show-answer')));
        await _settle(tester);
        expect(rate(2), findsNothing);
        await srsUntilStoreWritten(
          tester,
          store,
          () => tester.sendKeyEvent(LogicalKeyboardKey.digit2),
        );

        final List<int?> ratings = (await tester.runAsync(() async {
          final List<int?> out = <int?>[];
          for (final String noteId in noteIds) {
            for (final SrsCardCacheRow c in await store.cardsOfNote(noteId)) {
              final SrsCardHistory h = await store.history(c.id);
              out.addAll(h.all.map((SrsReviewLog l) => l.rating));
            }
          }
          return out;
        }))!;
        expect(ratings..sort((int? a, int? b) => a!.compareTo(b!)), <int>[
          2,
          3,
        ]);

        await _unmount(tester);
      });

      testWidgets('[$ds] 笔记编辑页：Lapis 常用字段在前，其余折进「更多字段」，添加写库', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await _pumpPage(
          tester,
          store: store,
          apple: apple,
          page: const SrsNoteEditorPage(),
        );
        for (final String name in <String>[
          'Expression',
          'ExpressionReading',
          'MainDefinition',
          'Sentence',
        ]) {
          expect(
            find.byKey(ValueKey<String>('srs-field-$name')),
            findsOneWidget,
            reason: name,
          );
        }
        expect(
          find.byKey(const ValueKey<String>('srs-note-more-fields')),
          findsOneWidget,
        );
        await tester.enterText(
          find.descendant(
            of: find.byKey(const ValueKey<String>('srs-field-Expression')),
            matching: find.byType(EditableText),
          ),
          '飲む',
        );
        await tester.pump();
        await srsUntilWritten(
          tester,
          () => tester.tap(
            find.byKey(const ValueKey<String>('srs_note_save')).first,
          ),
        );
        final List<SrsNoteCacheRow> notes = (await tester.runAsync(
          store.listNotes,
        ))!;
        expect(notes, hasLength(1));
        expect(notes.single.sortField, '飲む');
        await _unmount(tester);
      });
    }
  }

  if (part == SrsPagesPart.deck) {
    testWidgets('键盘：空格显示答案、数字评分、Ctrl+Z 撤销回到同一张卡', (WidgetTester tester) async {
      final SrsDbStore store = await _openStore(tester);
      await _addLapis(tester, store, '食べる');
      await _pumpPage(
        tester,
        store: store,
        apple: false,
        page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'Default'),
      );
      expect(
        find.byKey(const ValueKey<String>('srs-face-question')),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await _settle(tester);
      expect(
        find.byKey(const ValueKey<String>('srs-face-answer')),
        findsOneWidget,
      );

      await srsUntilStoreWritten(
        tester,
        store,
        () => tester.sendKeyEvent(LogicalKeyboardKey.digit4),
        until: () => find
            .byKey(const ValueKey<String>('srs-review-finished'))
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.byKey(const ValueKey<String>('srs-review-finished')),
        findsOneWidget,
      );

      await srsUntilStoreWritten(
        tester,
        store,
        () async {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        },
        until: () => find
            .byKey(const ValueKey<String>('srs-face-question'))
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.byKey(const ValueKey<String>('srs-face-question')),
        findsOneWidget,
        reason: '撤销评分后回到被撤的那张卡（问题面）',
      );
      final String queue = (await tester.runAsync(() async {
        final String noteId = (await store.listNotes()).single.id;
        return (await store.cardsOfNote(noteId)).single.queue;
      }))!;
      expect(queue, SrsQueue.newCard.wire);
      await _unmount(tester);
    });

    group('自定义按键（反馈 itlb0djDq6，ShortcutScope.srsReview）', () {
      Future<SrsDbStore> pumpReview(WidgetTester tester, AppModel app) async {
        final SrsDbStore store = await _openStore(tester);
        await _addLapis(tester, store, '食べる');
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          app: app,
          page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'Default'),
        );
        expect(
          find.byKey(const ValueKey<String>('srs-face-question')),
          findsOneWidget,
        );
        return store;
      }

      testWidgets('把「良好」改绑到 G：答案面按 G 评分，原来的 3 不再评分', (
        WidgetTester tester,
      ) async {
        final SrsTestAppModel app = SrsTestAppModel();
        // 先接偏好（生产先装载偏好、注册表随之从偏好装好），再改键：接偏好会按偏好重装注册表。
        await ensureMemoryPrefs(app, tester: tester);
        app.shortcutRegistry.updateBinding(
          ShortcutAction.srsReviewGood,
          const ShortcutBindingSet(
            keyboardBindings: <InputBinding>[
              InputBinding(key: LogicalKeyboardKey.keyG),
            ],
          ),
        );
        await pumpReview(tester, app);

        // 问题面按评分键不评分（评分键只在答案面生效）。
        await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('srs-face-question')),
          findsOneWidget,
        );

        // 默认主键（空格）不受影响：翻面。
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('srs-face-answer')),
          findsOneWidget,
        );

        // 3 已不再绑定「良好」：不评分。
        await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('srs-face-answer')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('srs-review-finished')),
          findsOneWidget,
          reason: 'G 现在就是「良好」，评完唯一一张卡',
        );
        await _unmount(tester);
      });

      testWidgets('卡面键盘桥回传改过的键与小键盘 token 也按注册表执行', (WidgetTester tester) async {
        final SrsTestAppModel app = SrsTestAppModel();
        await ensureMemoryPrefs(app, tester: tester);
        app.shortcutRegistry.updateBinding(
          ShortcutAction.srsReviewPrimary,
          const ShortcutBindingSet(
            keyboardBindings: <InputBinding>[
              InputBinding(key: LogicalKeyboardKey.keyF),
            ],
          ),
        );
        await pumpReview(tester, app);
        SrsCardFace face() =>
            tester.widget<SrsPlainCardFace>(find.byType(SrsPlainCardFace)).face;
        expect(face().bridgeKeys, contains('KeyF'));
        expect(face().bridgeKeys, isNot(contains('Space')));

        face().onBridgeKey('KeyF');
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('srs-face-answer')),
          findsOneWidget,
        );
        face().onBridgeKey('Numpad4');
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('srs-review-finished')),
          findsOneWidget,
        );
        await _unmount(tester);
      });

      testWidgets('手柄：默认 A 翻面；改绑到 Y 后 A 交回兜底、Y 翻面', (
        WidgetTester tester,
      ) async {
        final SrsTestAppModel app = SrsTestAppModel();
        await pumpReview(tester, app);
        bool press(GamepadButton button) =>
            Actions.maybeInvoke<GamepadButtonIntent>(
              FocusManager.instance.primaryFocus!.context!,
              GamepadButtonIntent(button),
            ) ==
            true;

        app.shortcutRegistry.updateBinding(
          ShortcutAction.srsReviewPrimary,
          const ShortcutBindingSet(
            gamepadBindings: <GamepadBinding>[GamepadBinding(GamepadButton.y)],
          ),
        );
        expect(press(GamepadButton.a), isFalse, reason: 'A 已不绑本页动作');
        expect(press(GamepadButton.y), isTrue);
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('srs-face-answer')),
          findsOneWidget,
        );
        await _unmount(tester);
      });

      testWidgets('默认表下手柄 A 翻面（与改造前 Android 的 gameButtonA 同义）', (
        WidgetTester tester,
      ) async {
        await pumpReview(tester, SrsTestAppModel());
        final bool handled =
            Actions.maybeInvoke<GamepadButtonIntent>(
              FocusManager.instance.primaryFocus!.context!,
              const GamepadButtonIntent(GamepadButton.a),
            ) ==
            true;
        expect(handled, isTrue);
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('srs-face-answer')),
          findsOneWidget,
        );
        await _unmount(tester);
      });
    });

    // 今天剩余那张卡（Fushi 外观）没有剩余张数时的几种状态。牌组计数与统计直接给定，库是真的（进复习页要用）。
    group('复习首页今天卡：没有剩余张数时', () {
      SrsDeckSummary counted(
        SrsDeckSummary d, {
        int reviewCount = 0,
        bool rwkvPending = false,
        bool rwkvScheduled = false,
      }) => SrsDeckSummary(
        deck: d.deck,
        fullName: d.fullName,
        depth: d.depth,
        parentId: d.parentId,
        newCount: 0,
        learnCount: 0,
        reviewCount: reviewCount,
        newBudget: d.newBudget,
        totalCards: d.totalCards,
        rwkvPending: rwkvPending,
        rwkvScheduled: rwkvScheduled,
      );
      Future<(SrsDbStore, SrsDeckSummary)> library(WidgetTester tester) async {
        final SrsDbStore store = await _openStore(tester);
        await _addLapis(tester, store, '食べる');
        final List<SrsDeckSummary> decks = (await tester.runAsync(
          store.deckSummaries,
        ))!;
        return (
          store,
          decks.singleWhere(
            (SrsDeckSummary d) => d.deck.id == store.defaultDeckId,
          ),
        );
      }

      SrsHomeStats statsWith(
        List<int> forecast, {
        SrsRwkvNow? rwkvNow,
        bool hasDueDateCards = true,
      }) => SrsHomeStats(
        doneToday: 8,
        averageMsPerCard: 5000,
        streak: 1,
        today: 20000,
        countsByDay: const <int, int>{20000: 8},
        forecast: forecast,
        rwkvNow: rwkvNow,
        hasDueDateCards: hasDueDateCards,
      );
      final Finder today = find.byKey(const ValueKey<String>('srs-home-today'));
      Finder inToday(Finder what) => find.descendant(of: today, matching: what);
      final Finder start = inToday(
        find.byKey(const ValueKey<String>('srs-home-start')),
      );

      testWidgets('全部完成：只有明天的到期变了，今天卡的「明天 N」跟着变，且没有「开始复习」', (
        WidgetTester tester,
      ) async {
        final (SrsDbStore store, SrsDeckSummary root) = await library(tester);
        final StateProvider<SrsHomeStats> stats = StateProvider<SrsHomeStats>(
          (Ref ref) => statsWith(const <int>[0, 20, 0, 0, 0, 0, 0]),
        );
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: const SrsDeckListPage(),
          overrides: <Override>[
            srsDeckListProvider.overrideWith(
              (Ref ref) async => SrsDeckListData(
                store: store,
                decks: <SrsDeckSummary>[counted(root)],
              ),
            ),
            srsHomeStatsProvider.overrideWith(
              (Ref ref) async => ref.watch(stats),
            ),
          ],
        );
        expect(inToday(find.text(t.srs_home_all_done)), findsOneWidget);
        expect(start, findsNothing);
        Finder tomorrow(int n) =>
            inToday(find.textContaining(t.srs_home_forecast_tomorrow(n: n)));
        expect(tomorrow(20), findsOneWidget);

        ProviderScope.containerOf(
          tester.element(today),
        ).read(stats.notifier).state = statsWith(const <int>[
          0,
          50,
          0,
          0,
          0,
          0,
          0,
        ]);
        await _settle(tester);
        expect(tomorrow(50), findsOneWidget);
        expect(tomorrow(20), findsNothing);
        expect(tester.takeException(), isNull);
        await _unmount(tester);
      });

      testWidgets('纯 RWKV 的库全部完成：没有到期日预测，不写「明天 0」', (
        WidgetTester tester,
      ) async {
        final (SrsDbStore store, SrsDeckSummary root) = await library(tester);
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: const SrsDeckListPage(),
          overrides: <Override>[
            srsDeckListProvider.overrideWith(
              (Ref ref) async => SrsDeckListData(
                store: store,
                decks: <SrsDeckSummary>[counted(root, rwkvScheduled: true)],
              ),
            ),
            srsHomeStatsProvider.overrideWith(
              (Ref ref) async => statsWith(
                const <int>[0, 0, 0, 0, 0, 0, 0],
                hasDueDateCards: false,
                rwkvNow: SrsRwkvNow(
                  total: 10,
                  due: 0,
                  near: 3,
                  dailyAverage: 1,
                  ahead: const <int>[1, 4, 6],
                  recallBins: List<int>.filled(20, 0)..[19] = 10,
                ),
              ),
            ),
          ],
        );
        expect(
          inToday(find.text(t.srs_review_above_target_title)),
          findsOneWidget,
        );
        expect(
          inToday(find.textContaining(t.srs_home_done_count(n: 8))),
          findsOneWidget,
        );
        expect(
          inToday(find.textContaining(t.srs_home_forecast_tomorrow(n: 0))),
          findsNothing,
          reason: 'RWKV 排队的卡没有到期日，预测里的 0 不代表明天没有卡',
        );
        expect(tester.takeException(), isNull);
        await _unmount(tester);
      });

      for (final double width in <double>[1280, 412]) {
        testWidgets('等 RWKV 准备（${width.round()} 宽）：「准备中」旁边仍有「开始复习」，点了进复习页', (
          WidgetTester tester,
        ) async {
          final (SrsDbStore store, SrsDeckSummary root) = await library(tester);
          await _pumpPage(
            tester,
            store: store,
            apple: false,
            page: const SrsDeckListPage(),
            size: Size(width, 915),
            overrides: <Override>[
              srsDeckListProvider.overrideWith(
                (Ref ref) async => SrsDeckListData(
                  store: store,
                  decks: <SrsDeckSummary>[
                    counted(root, rwkvPending: true, rwkvScheduled: true),
                  ],
                ),
              ),
            ],
          );
          expect(inToday(find.text(t.srs_home_meta_pending)), findsOneWidget);
          expect(start, findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.tap(start);
          await _settle(tester);
          expect(
            tester.widget<SrsReviewPage>(find.byType(SrsReviewPage)).deckId,
            store.defaultDeckId,
          );
          await _unmount(tester);
        });

        testWidgets('有剩余张数（${width.round()} 宽，系统字号 1.5 倍）：大数字、单位与按钮不溢出', (
          WidgetTester tester,
        ) async {
          tester.platformDispatcher.textScaleFactorTestValue = 1.5;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final (SrsDbStore store, SrsDeckSummary root) = await library(tester);
          await _pumpPage(
            tester,
            store: store,
            apple: false,
            page: const SrsDeckListPage(),
            size: Size(width, 915),
            overrides: <Override>[
              srsDeckListProvider.overrideWith(
                (Ref ref) async => SrsDeckListData(
                  store: store,
                  decks: <SrsDeckSummary>[
                    counted(root, reviewCount: 12345, rwkvScheduled: true),
                  ],
                ),
              ),
            ],
          );
          expect(tester.takeException(), isNull);
          final Rect card = tester.getRect(today);
          final Rect count = tester.getRect(
            find.byKey(const ValueKey<String>('srs-home-today-count')),
          );
          final Rect unit = tester.getRect(
            inToday(find.text(t.widget_settings_unit_cards)),
          );
          final Rect button = tester.getRect(start);
          for (final Rect r in <Rect>[count, unit, button]) {
            expect(r.left, greaterThanOrEqualTo(card.left));
            expect(r.right, lessThanOrEqualTo(card.right));
          }
          expect(unit.left, greaterThanOrEqualTo(count.right));
          expect(count.overlaps(button), isFalse);
          expect(
            unit.bottom,
            lessThanOrEqualTo(count.bottom),
            reason: '单位与大数字对齐基线，不沉到数字下面',
          );
          await _unmount(tester);
        });
      }

      testWidgets('只多了一个子牌组（各顶层计数没变）：「从哪个牌组开始」跟着出现', (
        WidgetTester tester,
      ) async {
        final (SrsDbStore store, SrsDeckSummary root) = await library(tester);
        final SrsDeckSummary only = counted(root, reviewCount: 3);
        final StateProvider<List<SrsDeckSummary>> decks =
            StateProvider<List<SrsDeckSummary>>(
              (Ref ref) => <SrsDeckSummary>[only],
            );
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: const SrsDeckListPage(),
          overrides: <Override>[
            srsDeckListProvider.overrideWith(
              (Ref ref) async =>
                  SrsDeckListData(store: store, decks: ref.watch(decks)),
            ),
          ],
        );
        final Finder from = inToday(
          find.textContaining(t.srs_home_start_from(name: root.deck.name)),
        );
        expect(from, findsNothing);
        expect(
          tester
              .getRect(
                find.byKey(const ValueKey<String>('srs-home-today-count')),
              )
              .height,
          moreOrLessEquals(84, epsilon: 1),
          reason: '宽屏张数放大到 80 号字的行高（80 × 1.05）',
        );
        final String child = (await tester.runAsync(
          () => store.createDeck('Child', parentId: store.defaultDeckId),
        ))!;
        final SrsDeckSummary added = (await tester.runAsync(
          store.deckSummaries,
        ))!.singleWhere((SrsDeckSummary d) => d.deck.id == child);
        ProviderScope.containerOf(
          tester.element(today),
        ).read(decks.notifier).state = <SrsDeckSummary>[
          only,
          counted(added),
        ];
        await _settle(tester);
        expect(from, findsOneWidget);
        await _unmount(tester);
      });
    });

    testWidgets('牌组列表：空的默认牌组在有别的顶层牌组时隐藏（Anki hide_default_deck）', (
      WidgetTester tester,
    ) async {
      final SrsDbStore store = await _openStore(tester);
      final String jp = (await tester.runAsync(() => store.createDeck('JP')))!;
      Future<List<String>> visibleIds() async => (await tester.runAsync(
        () async => srsVisibleDecks(
          await store.deckSummaries(),
          defaultDeckId: store.defaultDeckId,
        ).map((SrsDeckSummary d) => d.deck.id).toList(),
      ))!;

      expect(await visibleIds(), <String>[jp], reason: '空、无子牌组、另有顶层牌组');
      await _pumpPage(
        tester,
        store: store,
        apple: false,
        page: const SrsDeckListPage(),
      );
      expect(
        find.byKey(ValueKey<String>('srs-deck-${store.defaultDeckId}')),
        findsNothing,
      );
      expect(find.byKey(ValueKey<String>('srs-deck-$jp')), findsOneWidget);
      await _unmount(tester);

      // 默认牌组里有卡：照常显示。
      await _addLapis(tester, store, '食べる');
      expect(
        await visibleIds(),
        containsAll(<String>[store.defaultDeckId, jp]),
      );
      final String noteId = (await tester.runAsync(
        () async => (await store.listNotes()).single.id,
      ))!;
      await tester.runAsync(() => store.deleteNote(noteId));
      expect(await visibleIds(), <String>[jp]);

      // 默认牌组有子牌组：照常显示。
      await tester.runAsync(
        () => store.createDeck('Child', parentId: store.defaultDeckId),
      );
      expect(await visibleIds(), contains(store.defaultDeckId));
    });

    testWidgets('牌组列表：手机宽度下多级子牌组的名字仍有宽度，行首不放图标', (WidgetTester tester) async {
      final SrsDbStore store = await _openStore(tester);
      const List<String> names = <String>[
        'Spark',
        'JP-Mining-Long-Deck-Name',
        'Vocabulary',
        'Chapter Twelve',
        'Kanji Drill',
      ];
      final List<String> ids = (await tester.runAsync(() async {
        final List<String> out = <String>[];
        String? parent;
        for (final String name in names) {
          parent = await store.createDeck(name, parentId: parent);
          out.add(parent);
        }
        return out;
      }))!;
      await _pumpPage(
        tester,
        store: store,
        apple: false,
        page: const SrsDeckListPage(),
        size: const Size(360, 780),
      );
      expect(find.byType(FushiListLeadingIcon), findsNothing);
      for (int depth = 0; depth < ids.length; depth++) {
        final Finder row = find.byKey(
          ValueKey<String>('srs-deck-${ids[depth]}'),
        );
        expect(row, findsOneWidget);
        final Finder name = find.descendant(
          of: row,
          matching: find.text(names[depth]),
        );
        expect(
          tester.getSize(name.first).width,
          greaterThan(60),
          reason: '第 $depth 层的名字至少留出几个字的宽度（原来三级以下宽度为 0）',
        );
      }
      // 计数在各层右对齐（行尾宽度不随层级变）。
      final Set<double> rights = <double>{
        for (final String id in ids)
          tester
              .getTopRight(
                find.descendant(
                  of: find.byKey(ValueKey<String>('srs-deck-$id')),
                  matching: find.byType(SrsDeckCountCells),
                ),
              )
              .dx,
      };
      expect(rights, hasLength(1));
      // 顶层牌组名与「牌组」标题左对齐，子牌组每层只缩进一级（用户 2026-12-25）。
      double left(Finder f) => tester.getTopLeft(f).dx;
      Finder nameOf(int i) => find.descendant(
        of: find.byKey(ValueKey<String>('srs-deck-${ids[i]}')),
        matching: find.text(names[i]),
      );
      expect(
        left(nameOf(0)),
        moreOrLessEquals(left(find.text(t.srs_home_decks_header))),
      );
      expect(left(nameOf(1)) - left(nameOf(0)), moreOrLessEquals(16));
      await _unmount(tester);
    });

    for (final bool apple in <bool>[false, true]) {
      final String ds = apple ? 'Apple' : 'MD3';
      // 牌组表只属于 M3E：Apple 牌组行是 inset grouped 分组（见「复习首页 Apple（方案 A）」组的牌组行用例；键盘
      // ← 收起子牌组见「[Apple] 牌组列表：父牌组箭头收起 / 展开子牌组…」用例）。
      if (!apple) {
        testWidgets('[$ds] 牌组列表：整棵树一张牌组表，箭头跟在名字后面，'
            '键盘收起后子行收成 0 高、表随之变矮', (WidgetTester tester) async {
          final SrsDbStore store = await _openStore(tester);
          final String child = (await tester.runAsync(
            () => store.ensureDeckPath('Parent::Child'),
          ))!;
          final String parent = (await tester.runAsync(
            () async => (await store.deckTree()).parentOf(child)!,
          ))!;
          final String solo = (await tester.runAsync(
            () => store.createDeck('Solo'),
          ))!;
          await _pumpPage(
            tester,
            store: store,
            apple: apple,
            page: const SrsDeckListPage(),
            size: const Size(1100, 1600),
          );
          final Finder table = find.byKey(
            const ValueKey<String>('srs-home-decks'),
          );
          Finder row(String id) => find.byKey(ValueKey<String>('srs-deck-$id'));

          expect(table, findsOneWidget);
          for (final String id in <String>[parent, child, solo]) {
            expect(
              find.descendant(of: table, matching: row(id)),
              findsOneWidget,
            );
          }
          expect(
            tester
                .getTopLeft(
                  find.byKey(
                    ValueKey<String>('srs-deck-leading-toggle-$parent'),
                  ),
                )
                .dx,
            greaterThanOrEqualTo(
              tester
                  .getTopRight(
                    find.descendant(
                      of: row(parent),
                      matching: find.text('Parent'),
                    ),
                  )
                  .dx,
            ),
          );
          expect(
            find.descendant(
              of: row(child),
              matching: find.byType(SrsDeckCountCells),
            ),
            findsOneWidget,
          );

          // 键盘：焦点落在父牌组行内，← 收起。子行收成 0 高，表变矮。
          final double expandedTable = _deckTableRect(tester).height;
          expect(tester.getSize(row(child)).height, greaterThan(0));
          final Element toggleElement = tester.element(
            find.byKey(ValueKey<String>('srs-deck-toggle-$parent')),
          );
          final FocusNode rowFocus = FocusManager.instance.rootScope.descendants
              .firstWhere((FocusNode n) {
                bool inside = false;
                n.context?.visitAncestorElements((Element e) {
                  if (identical(e, toggleElement)) {
                    inside = true;
                    return false;
                  }
                  return true;
                });
                return inside && n.canRequestFocus;
              });
          rowFocus.requestFocus();
          await tester.pump();
          await srsUntilStoreWritten(
            tester,
            store,
            () => tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft),
            settleRounds: _kTreeSettleRounds,
          );
          expect(tester.getSize(row(child)).height, 0, reason: '收起后子行消失');
          expect(
            _deckTableRect(tester).height,
            lessThan(expandedTable),
            reason: '卡底在 reveal 外面，随子行一起收矮',
          );
          await srsUntilStoreWritten(
            tester,
            store,
            () => tester.sendKeyEvent(LogicalKeyboardKey.arrowRight),
            settleRounds: _kTreeSettleRounds,
          );
          expect(tester.getSize(row(child)).height, greaterThan(0));
          expect(_deckTableRect(tester).height, closeTo(expandedTable, 0.5));
          expect(tester.takeException(), isNull);
          await _unmount(tester);
        });

        for (final (String layout, Size size, TextDirection direction)
            in <(String, Size, TextDirection)>[
              ('两栏', const Size(1600, 900), TextDirection.ltr),
              ('两栏 RTL', const Size(1600, 900), TextDirection.rtl),
              ('一栏', const Size(1000, 900), TextDirection.ltr),
              ('手机', const Size(412, 900), TextDirection.ltr),
            ]) {
          testWidgets('[$ds] 牌组表（$layout）：很多牌组时只建视口附近的行，能滚到底再滚回来', (
            WidgetTester tester,
          ) async {
            final SrsDbStore store = await _openStore(tester);
            const int count = 120;
            final List<String> ids = (await tester.runAsync(() async {
              final List<String> made = <String>[];
              for (int i = 0; i < count; i++) {
                made.add(
                  await store.createDeck(
                    'Deck ${i.toString().padLeft(3, '0')}',
                  ),
                );
              }
              return made;
            }))!;
            await _addLapis(tester, store, '食べる');
            await _pumpPage(
              tester,
              store: store,
              apple: apple,
              page: Directionality(
                textDirection: direction,
                child: const SrsDeckListPage(),
              ),
              size: size,
            );
            // 两栏的右栏等首页统计读完才有。
            await _settle(tester, rounds: 40);
            Finder row(String id) => find.byKey(
              ValueKey<String>('srs-deck-$id'),
              skipOffstage: false,
            );
            int built() => find
                .byType(SrsDeckCountCells, skipOffstage: false)
                .evaluate()
                .length;

            expect(row(ids.first), findsOneWidget);
            expect(row(ids.last), findsNothing);
            expect(built(), inInclusiveRange(1, count ~/ 2));
            if (size.width >= 1600) {
              final double today = tester
                  .getCenter(
                    find.byKey(const ValueKey<String>('srs-home-today')),
                  )
                  .dx;
              final double week = tester
                  .getCenter(
                    find.byKey(const ValueKey<String>('srs-home-week')),
                  )
                  .dx;
              expect(
                week,
                direction == TextDirection.ltr
                    ? greaterThan(today)
                    : lessThan(today),
                reason: '学习记录一栏在行尾那侧',
              );
            }

            final ScrollPosition position = Scrollable.of(
              tester.element(row(ids.first)),
            ).position;
            await tester.scrollUntilVisible(
              find.byKey(ValueKey<String>('srs-deck-${ids.last}')),
              400,
              scrollable: find.byElementPredicate(
                (Element e) => identical(e, position.context.storageContext),
              ),
              maxScrolls: 100,
            );
            expect(row(ids.first), findsNothing);
            expect(built(), inInclusiveRange(1, count ~/ 2));

            // 滚到底之后换宽度：屏幕外各行的位置全变了，滚回去靠列表报的滚动修正对齐，途中牌组表不许空掉。
            tester.view.physicalSize = Size(size.width - 60, size.height);
            await _settle(tester);
            while (position.pixels > 0) {
              position.jumpTo(math.max(0, position.pixels - 300));
              await tester.pump();
              expect(built(), inInclusiveRange(1, count ~/ 2));
            }
            await _settle(tester);
            expect(row(ids.first), findsOneWidget);
            expect(
              _deckTableRect(tester).top,
              lessThan(tester.getRect(row(ids.first)).top),
              reason: '标题在第一行上面',
            );
            expect(tester.takeException(), isNull);
            await _unmount(tester);
          });
        }
      }
    }
  }

  if (part == SrsPagesPart.review) {
    group('复习页卡面音频', () {
      Future<String> addWithAudio(
        WidgetTester tester,
        SrsDbStore store, {
        String? deckId,
      }) async => (await tester.runAsync(
        () => store.createNote(
          noteTypeId: store.lapisNoteTypeId,
          deckId: deckId,
          fieldsById: <String, String>{
            srsLapisFieldId(_kProfile, 'Expression'): '食べる',
            srsLapisFieldId(_kProfile, 'MainDefinition'): 'to eat',
            srsLapisFieldId(_kProfile, 'ExpressionAudio'): '[sound:word.mp3]',
            srsLapisFieldId(_kProfile, 'SentenceAudio'): '[sound:sent.mp3]',
          },
        ),
      ))!;

      testWidgets('按牌组：没设过 = 自动播（同 Anki）；关掉的牌组及继承它的子牌组不播；重播都能用', (
        WidgetTester tester,
      ) async {
        for (final String mode in <String>['default', 'off', 'inherited-off']) {
          final SrsDbStore store = await _openStore(tester);
          String deckId = store.defaultDeckId;
          if (mode == 'off') {
            await tester.runAsync(
              () => store.editFields(
                SrsEntityKind.deck,
                deckId,
                <String, Object?>{SrsFieldKeys.deckAutoplay: false},
              ),
            );
          } else if (mode == 'inherited-off') {
            deckId = (await tester.runAsync(() async {
              final String parent = await store.createDeck('Parent');
              await store.editFields(
                SrsEntityKind.deck,
                parent,
                <String, Object?>{SrsFieldKeys.deckAutoplay: false},
              );
              return store.createDeck('Kid', parentId: parent);
            }))!;
          }
          await addWithAudio(tester, store, deckId: deckId);
          final _RecordingAudio audio = _RecordingAudio();
          await _pumpPage(
            tester,
            store: store,
            apple: false,
            page: SrsReviewPage(deckId: deckId, deckName: 'D'),
            overrides: <Override>[
              srsCardAudioOutputProvider.overrideWithValue(audio),
            ],
          );
          expect(audio.played, isEmpty, reason: 'Lapis 问题面没有音频');
          await tester.tap(
            find.byKey(const ValueKey<String>('srs-show-answer')),
          );
          await _settle(tester);
          expect(
            audio.played,
            mode == 'default' ? <String>['word.mp3', 'sent.mp3'] : isEmpty,
            reason: mode,
          );
          // 「重播音频」：答案面上不管开关都能手动播。
          audio.played.clear();
          await tester.tap(
            find.byKey(const ValueKey<String>('srs_review_replay_audio')).first,
          );
          await _settle(tester);
          expect(audio.played, <String>['word.mp3', 'sent.mp3'], reason: mode);
          await _unmount(tester);
        }
      });

      testWidgets('HrB0STYm3E：整面卡只播页面上报看得见的发音（CSS 隐藏的不播、不出重播键）', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await addWithAudio(tester, store);
        final _RecordingAudio audio = _RecordingAudio();
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'D'),
          overrides: <Override>[
            srsCardAudioOutputProvider.overrideWithValue(audio),
            // 页面替身：例句音频的容器被卡片 CSS 隐藏，只报单词那颗。
            srsCardFaceBuilderProvider.overrideWithValue(
              (BuildContext context, SrsCardFace face) => _VisibleSubsetFace(
                face: face,
                hidden: const <String>{'sent.mp3'},
              ),
            ),
          ],
        );
        expect(audio.played, isEmpty);
        await tester.tap(find.byKey(const ValueKey<String>('srs-show-answer')));
        await _settle(tester);
        expect(audio.played, <String>['word.mp3'], reason: '隐藏的例句音频不自动播');
        audio.played.clear();
        await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
        await _settle(tester);
        expect(audio.played, <String>['word.mp3'], reason: 'R 重播同一份清单');
        await _unmount(tester);
      });

      testWidgets('整面卡问题面上报没赶上翻面：答案面不把 {{FrontSide}} 带来的正面音频再播一遍', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await tester.runAsync(() async {
          final String nt = await store.createStockNoteType(
            SrsStockNoteType.basic,
            'Basic',
          );
          final SrsNoteTypeView v = (await store.noteType(nt))!;
          final String front = v.fields
              .firstWhere((SrsFieldDef f) => f.name == 'Front')
              .id;
          final String back = v.fields
              .firstWhere((SrsFieldDef f) => f.name == 'Back')
              .id;
          await store.createNote(
            noteTypeId: nt,
            fieldsById: <String, String>{
              // 带卡片脚本 → 原生 HTML 卡面画不了，回退整面 WebView（本测试测的就是它）。
              front: 'Q[sound:front.mp3]<script>void 0;</script>',
              back: 'A[sound:back.mp3]',
            },
          );
        });
        final _RecordingAudio audio = _RecordingAudio();
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'D'),
          overrides: <Override>[
            srsCardAudioOutputProvider.overrideWithValue(audio),
            // 慢卡：问题面卡片脚本没跑完就翻面，问题面那次上报永远不到。
            srsCardFaceBuilderProvider.overrideWithValue(
              (BuildContext context, SrsCardFace face) =>
                  _VisibleSubsetFace(face: face, dropQuestionReport: true),
            ),
          ],
        );
        expect(audio.played, isEmpty, reason: '问题面还没上报，自动播放挂起');
        await tester.tap(find.byKey(const ValueKey<String>('srs-show-answer')));
        await _settle(tester);
        expect(audio.played, <String>['back.mp3'], reason: '答案面只自动播答案新出现的那段');
        await _unmount(tester);
      });

      testWidgets('复习布局：底部重播键放拇指那端、R 键重播、间隔副标签可关，⋯ 面板改了即生效', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await _useFsrs7(tester, store);
        await addWithAudio(tester, store);
        final _RecordingAudio audio = _RecordingAudio();
        final _LayoutApp app = _LayoutApp();
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          app: app,
          size: const Size(390, 844),
          page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'D'),
          overrides: <Override>[
            srsCardAudioOutputProvider.overrideWithValue(audio),
            // 整面卡的可点 / 自动播只认页面上报「看得见」的发音（HrB0STYm3E）；Lapis 正面没有
            // 音频，键位在问题面就按答案面预排，翻面前后同一位置、同样多。
            srsCardFaceBuilderProvider.overrideWithValue(
              (BuildContext context, SrsCardFace face) =>
                  _VisibleSubsetFace(face: face),
            ),
          ],
        );
        final Finder replay = find.byKey(
          const ValueKey<String>('srs-bottom-replay-0'),
        );
        final Finder replaySentence = find.byKey(
          const ValueKey<String>('srs-bottom-replay-1'),
        );
        // 每段音频一个键（单词 + 例句两颗），翻面前后同一位置：「显示答案」行右端就有。
        expect(replay, findsOneWidget);
        expect(replaySentence, findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('srs-bottom-replay-2')),
          findsNothing,
        );
        expect(
          tester.getCenter(replay).dx,
          greaterThan(
            tester
                .getCenter(
                  find.byKey(const ValueKey<String>('srs-show-answer')),
                )
                .dx,
          ),
        );
        // 窄屏放不下对称空位：「显示答案」不被两颗重播键挤到最小宽度以下。
        expect(
          tester
              .getSize(find.byKey(const ValueKey<String>('srs-show-answer')))
              .width,
          greaterThanOrEqualTo(219.5),
        );
        // 正面还没有的那段先不可点（键位已按答案面排好）。
        final Offset wordAt = tester.getCenter(replay);
        final Offset sentenceAt = tester.getCenter(replaySentence);
        audio.played.clear();
        await tester.tap(replay, warnIfMissed: false);
        await tester.tap(replaySentence, warnIfMissed: false);
        await _settle(tester);
        expect(audio.played, isEmpty, reason: '问题面上答案面的音频不可点');
        await tester.tap(find.byKey(const ValueKey<String>('srs-show-answer')));
        await _settle(tester);
        // 翻面后可点、播的就是那一段。
        audio.played.clear();
        await tester.tap(replaySentence);
        await _settle(tester);
        expect(audio.played, <String>['sent.mp3']);
        expect(
          tester.getCenter(replay).dx,
          moreOrLessEquals(wordAt.dx, epsilon: 0.5),
          reason: '翻面前后同一水平位置',
        );
        expect(
          tester.getCenter(replaySentence).dx,
          moreOrLessEquals(sentenceAt.dx, epsilon: 0.5),
        );
        // #17：重播键单独一行、在评分按钮上方（不再与评分按钮并排同高），靠选定的右端。
        expect(
          tester.getRect(replaySentence).bottom,
          lessThanOrEqualTo(
            tester
                .getRect(find.byKey(const ValueKey<String>('srs-rate-4')))
                .top,
          ),
        );
        expect(
          tester.getRect(replaySentence).right,
          moreOrLessEquals(
            tester
                .getRect(find.byKey(const ValueKey<String>('srs-rate-4')))
                .right,
            epsilon: 0.5,
          ),
        );
        // 评分按钮：间隔 + 评价词两行；整颗不高过 64（M3E 中号按钮）。关掉间隔后只剩评价词。
        int rateTexts() => find
            .descendant(
              of: find.byKey(const ValueKey<String>('srs-rate-3')),
              matching: find.byType(Text),
            )
            .evaluate()
            .length;
        expect(rateTexts(), 2, reason: '间隔 + 评价词');
        expect(
          tester
              .getSize(find.byKey(const ValueKey<String>('srs-rate-3')))
              .height,
          lessThanOrEqualTo(64),
        );

        // 各键只播自己那一段（只想听例句就只点例句那颗）。
        audio.played.clear();
        await tester.tap(replay);
        await _settle(tester);
        expect(audio.played, <String>['word.mp3']);
        audio.played.clear();
        await tester.tap(replaySentence);
        await _settle(tester);
        expect(audio.played, <String>['sent.mp3']);

        audio.played.clear();
        await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
        await _settle(tester);
        expect(audio.played, <String>['word.mp3', 'sent.mp3'], reason: 'R 重播');

        // ⋯「复习布局」：间隔关掉、重播键挪到左边，复习页立即跟着变。
        Future<void> openLayout() async {
          final Finder flat = find.byKey(
            const ValueKey<String>('srs_review_layout'),
          );
          if (flat.evaluate().isNotEmpty) {
            await tester.tap(flat.first);
          } else {
            await tester.tap(
              find
                  .byKey(
                    const ValueKey<String>('fushi_floating_toolbar_overflow'),
                  )
                  .first,
            );
            await _settle(tester);
            await tester.tap(find.text(t.srs_review_layout_title).last);
          }
          await _settle(tester);
        }

        // 页头剩余卡数（对齐 Anki「显示剩余卡片数量」）：默认显示。
        Finder countsText() => find.byWidgetPredicate(
          (Widget w) =>
              w is Text && (w.data ?? '').startsWith('${t.srs_count_new} '),
        );
        expect(countsText(), findsWidgets, reason: '默认显示剩余卡数');

        await openLayout();
        // 弹层从屏幕下方滑上来，停稳了再点。
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        await tester.ensureVisible(
          find.byKey(const ValueKey<String>('srs-review-layout-intervals')),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>('srs-review-layout-intervals'),
            ),
            matching: find.byType(FushiSwitch),
          ),
        );
        await _settle(tester);
        expect(app.intervals, isFalse);
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey<String>('srs-review-layout-counts')),
            matching: find.byType(FushiSwitch),
          ),
        );
        await _settle(tester);
        expect(app.counts, isFalse);
        // 音量滑杆：往左拖到底 = 静音，写穿偏好。
        final Finder volume = find.descendant(
          of: find.byKey(const ValueKey<String>('srs-review-layout-volume')),
          matching: find.byType(FushiSlider),
        );
        expect(volume, findsOneWidget);
        await tester.ensureVisible(volume);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.drag(volume, const Offset(-2000, 0));
        await _settle(tester);
        expect(app.volume, 0.0);
        // 行宽放不下分段时设置行降级成菜单（设计系统行为）：先点开再选。
        final Finder left = find.text(t.srs_review_layout_replay_start);
        if (left.evaluate().isEmpty) {
          await tester.tap(
            find.byKey(const ValueKey<String>('srs-review-layout-replay')),
          );
          await _settle(tester);
        }
        await tester.ensureVisible(left.last);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(left.last);
        await _settle(tester);
        expect(app.replay, SrsReviewReplayButton.start);
        await tester.tapAt(const Offset(195, 40));
        await _settle(tester);
        expect(rateTexts(), 1, reason: '间隔关掉后只剩评价词');
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('srs-rate-3')),
            matching: find.textContaining(RegExp(r'\d')),
          ),
          findsNothing,
          reason: '间隔关掉后评分按钮上不再有任何时间文字',
        );
        expect(countsText(), findsNothing, reason: '剩余卡数关掉后页头不显示');
        expect(
          tester.getCenter(replay).dx,
          lessThan(
            tester
                .getCenter(find.byKey(const ValueKey<String>('srs-rate-1')))
                .dx,
          ),
        );
        await _unmount(tester);
      });

      testWidgets('复习布局：一行放不下逐段重播键时退回一颗整面重播键，不把底栏挤窄', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        // 六段音频：340 宽的一行放不下六颗逐段键。
        await tester.runAsync(
          () => store.createNote(
            noteTypeId: store.lapisNoteTypeId,
            fieldsById: <String, String>{
              srsLapisFieldId(_kProfile, 'Expression'): '食べる',
              srsLapisFieldId(_kProfile, 'MainDefinition'): 'to eat',
              srsLapisFieldId(_kProfile, 'ExpressionAudio'):
                  '[sound:w1.mp3][sound:w2.mp3][sound:w3.mp3]',
              srsLapisFieldId(_kProfile, 'SentenceAudio'):
                  '[sound:s1.mp3][sound:s2.mp3][sound:s3.mp3]',
            },
          ),
        );
        final _RecordingAudio audio = _RecordingAudio();
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          app: _LayoutApp(),
          size: const Size(340, 700),
          page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'D'),
          overrides: <Override>[
            srsCardAudioOutputProvider.overrideWithValue(audio),
            // 整面卡的可点 / 自动播只认页面上报「看得见」的发音（HrB0STYm3E）；Lapis 正面没有
            // 音频，键位在问题面就按答案面预排，翻面前后同一位置、同样多。
            srsCardFaceBuilderProvider.overrideWithValue(
              (BuildContext context, SrsCardFace face) =>
                  _VisibleSubsetFace(face: face),
            ),
          ],
        );
        final Finder replay = find.byKey(
          const ValueKey<String>('srs-bottom-replay-0'),
        );
        expect(replay, findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('srs-bottom-replay-1')),
          findsNothing,
          reason: '六段音频在 340 宽的一行里放不下逐段键',
        );
        await tester.tap(find.byKey(const ValueKey<String>('srs-show-answer')));
        await _settle(tester);
        // 四颗评分键都保有 ≥ 48dp 命中区。
        for (int r = 1; r <= 4; r++) {
          final Finder rate = find.byKey(ValueKey<String>('srs-rate-$r'));
          if (rate.evaluate().isEmpty) continue;
          expect(tester.getSize(rate).width, greaterThanOrEqualTo(48));
        }
        // 单颗键是整面重播（同 R）。
        audio.played.clear();
        await tester.tap(replay);
        await _settle(tester);
        expect(audio.played, <String>[
          'w1.mp3',
          'w2.mp3',
          'w3.mp3',
          's1.mp3',
          's2.mp3',
          's3.mp3',
        ]);
        await _unmount(tester);
      });

      testWidgets('复习布局（Apple）：底部重播键单独一行在底栏按钮上方、靠选定那端、点了重播', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await addWithAudio(tester, store);
        final _RecordingAudio audio = _RecordingAudio();
        final _LayoutApp app = _LayoutApp()
          ..replay = SrsReviewReplayButton.start;
        await _pumpPage(
          tester,
          store: store,
          apple: true,
          app: app,
          size: const Size(1024, 768),
          page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'D'),
          overrides: <Override>[
            srsCardAudioOutputProvider.overrideWithValue(audio),
            // 整面卡的可点 / 自动播只认页面上报「看得见」的发音（HrB0STYm3E）；Lapis 正面没有
            // 音频，键位在问题面就按答案面预排，翻面前后同一位置、同样多。
            srsCardFaceBuilderProvider.overrideWithValue(
              (BuildContext context, SrsCardFace face) =>
                  _VisibleSubsetFace(face: face),
            ),
          ],
        );
        final Finder replay = find.byKey(
          const ValueKey<String>('srs-bottom-replay-0'),
        );
        expect(replay, findsOneWidget);
        final Finder showAnswer = find.byKey(
          const ValueKey<String>('srs-show-answer'),
        );
        expect(
          tester.getCenter(replay).dx,
          lessThan(tester.getCenter(showAnswer).dx),
        );
        // 放得下对称空位时，重播键放哪端都不把「显示答案」推离屏幕中线。
        expect(
          tester.getCenter(showAnswer).dx,
          moreOrLessEquals(512, epsilon: 0.5),
        );
        expect(tester.getSize(replay).height, greaterThanOrEqualTo(48));
        // #17：重播键单独一行，在「显示答案」上方，与它不同行。
        expect(
          tester.getRect(replay).bottom,
          lessThanOrEqualTo(tester.getRect(showAnswer).top),
        );
        await tester.tap(showAnswer);
        await _settle(tester);
        final Rect rate = tester.getRect(
          find.byKey(const ValueKey<String>('srs-rate-1')),
        );
        // 在评分按钮上方、与第一颗评分按钮左对齐（选的是左端）。
        expect(tester.getRect(replay).bottom, lessThanOrEqualTo(rate.top));
        expect(
          tester.getRect(replay).left,
          moreOrLessEquals(rate.left, epsilon: 0.5),
        );
        audio.played.clear();
        await tester.tap(replay);
        await _settle(tester);
        expect(audio.played, <String>['word.mp3']);
        await _unmount(tester);
      });

      testWidgets('评分换卡时打断还在播的序列', (WidgetTester tester) async {
        final SrsDbStore store = await _openStore(tester);
        await addWithAudio(tester, store);
        final _RecordingAudio audio = _RecordingAudio(holdOpen: true);
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'D'),
          overrides: <Override>[
            srsCardAudioOutputProvider.overrideWithValue(audio),
          ],
        );
        await tester.tap(find.byKey(const ValueKey<String>('srs-show-answer')));
        await _settle(tester);
        expect(audio.played, <String>['word.mp3'], reason: '第一段还没播完');
        await tester.tap(find.byKey(const ValueKey<String>('srs-rate-3')));
        await _settle(tester);
        expect(audio.stops, greaterThanOrEqualTo(1));
        expect(audio.played, <String>['word.mp3'], reason: '被打断后不再播第二段');
        await _unmount(tester);
      });

      testWidgets('牌组设置页：音频开关与没有音频时朗读写进牌组；继承参数的子牌组只显示「继承自」', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        final String kid = (await tester.runAsync(
          () => store.createDeck('Kid', parentId: store.defaultDeckId),
        ))!;
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: store.defaultDeckId),
        );
        final Finder autoplay = find.byKey(
          const ValueKey<String>('srs-settings-autoplay-audio'),
          skipOffstage: false,
        );
        final Finder replay = find.byKey(
          const ValueKey<String>('srs-settings-replay-question-audio'),
          skipOffstage: false,
        );
        // 左栏是懒构建的 ListView：音频分组在首屏缓存区以外时还没构建，先把它滚出来
        // （分段行在窄栏里换到标题下方后，前面的分组变高）。
        await tester.scrollUntilVisible(
          autoplay,
          120,
          scrollable: find
              .descendant(
                of: find.byKey(SrsAdaptiveSections.primaryPaneKey),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        // 左栏是懒构建的 ListView：音频分组在缓存区以外时还没构建，先把它滚出来
        // （分段行在窄栏里换到标题下方后，前面的分组变高）。
        await tester.scrollUntilVisible(
          autoplay,
          120,
          scrollable: find
              .descendant(
                of: find.byKey(SrsAdaptiveSections.primaryPaneKey),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(autoplay, findsOneWidget);
        expect(replay, findsOneWidget);
        // 开关不在首屏时先滚进来；页头大字浮在列表上，居中免得滚到顶被页头盖住。
        // 改的滚动位置要下一帧才排版到位，不 pump 就点空。
        await Scrollable.ensureVisible(
          tester.element(autoplay),
          alignment: 0.5,
        );
        await tester.pump();
        await tester.tap(autoplay);
        await tester.pump();
        await Scrollable.ensureVisible(tester.element(replay), alignment: 0.5);
        await tester.pump();
        await tester.tap(replay);
        await tester.pump();
        // 没有音频时朗读（拍板台 YmWT1x57XV）：缺省一个都不选，选上例句。
        final Finder sentence = find.descendant(
          of: find.byKey(
            const ValueKey<String>('srs-settings-tts-fill'),
            skipOffstage: false,
          ),
          matching: find.text(t.srs_review_tts_field_sentence),
          skipOffstage: false,
        );
        await Scrollable.ensureVisible(
          tester.element(sentence),
          alignment: 0.5,
        );
        await tester.pump();
        await tester.tap(sentence);
        await tester.pump();
        await srsUntilWritten(
          tester,
          () => tester.tap(
            find.byKey(const ValueKey<String>('srs_settings_save')).first,
          ),
        );
        final SrsDeckTree tree = (await tester.runAsync(store.deckTree))!;
        expect(tree[store.defaultDeckId]!.autoplayAudio, isFalse);
        expect(tree[store.defaultDeckId]!.replayQuestionAudio, isFalse);
        expect(tree.paramsOwner(kid).autoplayAudio, isFalse, reason: '子牌组随继承');
        expect(tree[store.defaultDeckId]!.ttsFillFields, <String>{
          'SentenceAudio',
        });
        expect(tree.paramsOwner(kid).ttsFillFields, <String>{
          'SentenceAudio',
        }, reason: '子牌组随继承');
        await _unmount(tester);

        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: kid),
        );
        expect(autoplay, findsNothing);
        await _unmount(tester);
      });

      testWidgets('牌组设置页：新卡顺序缺省按词频，改成按位置写进牌组；继承参数的子牌组不显示选择', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        final String kid = (await tester.runAsync(
          () => store.createDeck('Kid', parentId: store.defaultDeckId),
        ))!;
        expect(
          (await tester.runAsync(
            store.deckTree,
          ))![store.defaultDeckId]!.newCardOrder,
          SrsNewCardOrder.frequency,
          reason: '缺省 = 按词频',
        );
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: store.defaultDeckId),
        );
        final Finder order = find.byKey(
          const ValueKey<String>('srs-settings-new-order'),
        );
        await tester.scrollUntilVisible(
          order,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        // 顶栏浮在列表上：居中，免得滚到顶被顶栏盖住。
        await Scrollable.ensureVisible(tester.element(order), alignment: 0.5);
        await tester.pumpAndSettle();
        final Finder position = find.descendant(
          of: order,
          matching: find.text(t.srs_settings_new_order_position),
        );
        if (position.evaluate().isEmpty) {
          // 行宽放不下分段时设置行降级成弹出按钮（设计系统行为）：点当前值开菜单再选。
          await tester.tap(
            find.descendant(
              of: order,
              matching: find.byType(GlassSettingsPopUpButton),
            ),
          );
          await _pumpMenuMorph(tester);
        }
        // 段太宽时分段条横向滚动，这一段可能在条外：先滚进来（纵向仍居中，见上）。
        await Scrollable.ensureVisible(
          tester.element(find.text(t.srs_settings_new_order_position).last),
          alignment: 0.5,
        );
        await _pumpMenuMorph(tester);
        await tester.tap(find.text(t.srs_settings_new_order_position).last);
        await _pumpMenuMorph(tester);
        expect(
          tester
              .widget<AdaptiveSettingsSegmentedRow<SrsNewCardOrder>>(order)
              .selected,
          SrsNewCardOrder.position,
        );
        await srsUntilWritten(
          tester,
          () => tester.tap(
            find.byKey(const ValueKey<String>('srs_settings_save')).first,
          ),
        );
        final SrsDeckTree tree = (await tester.runAsync(store.deckTree))!;
        expect(
          tree[store.defaultDeckId]!.newCardOrder,
          SrsNewCardOrder.position,
        );
        expect(
          tree.paramsOwner(kid).newCardOrder,
          SrsNewCardOrder.position,
          reason: '子牌组随继承',
        );
        await _unmount(tester);

        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: kid),
        );
        expect(order, findsNothing);
        await _unmount(tester);
      });

      testWidgets('牌组设置页：新卡顺序改成「词频 + 等待」写进牌组，说明写清比例，重开读回', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        final Finder order = find.byKey(
          const ValueKey<String>('srs-settings-new-order'),
        );
        AdaptiveSettingsSegmentedRow<SrsNewCardOrder> row() =>
            tester.widget<AdaptiveSettingsSegmentedRow<SrsNewCardOrder>>(order);
        Future<void> openPage() async {
          await _pumpPage(
            tester,
            store: store,
            apple: false,
            page: SrsDeckSettingsPage(deckId: store.defaultDeckId),
          );
          await tester.scrollUntilVisible(
            order,
            200,
            scrollable: find.byType(Scrollable).first,
          );
        }

        await openPage();
        expect(row().selected, SrsNewCardOrder.frequency, reason: '默认不变');
        expect(<SrsNewCardOrder>[
          for (final ButtonSegment<SrsNewCardOrder> s in row().segments)
            s.value,
        ], unorderedEquals(SrsNewCardOrder.values));
        // 选项控件随宽度变（分段 / 菜单），直接走行的回调，钉的是保存时写进寄存器的值。
        row().onChanged(SrsNewCardOrder.frequencyWaiting);
        await tester.pump();
        expect(row().subtitle, t.srs_settings_new_order_frequency_waiting_hint);
        expect(row().subtitle, contains('4'));
        await srsUntilWritten(
          tester,
          () => tester.tap(
            find.byKey(const ValueKey<String>('srs_settings_save')).first,
          ),
        );
        final SrsDeckTree tree = (await tester.runAsync(store.deckTree))!;
        expect(
          tree[store.defaultDeckId]!.edits[SrsFieldKeys.deckNewOrder]!.value,
          'frequencyWaiting',
        );
        await _unmount(tester);
        await openPage();
        expect(row().selected, SrsNewCardOrder.frequencyWaiting);
        await _unmount(tester);
      });

      testWidgets('牌组设置页：出卡顺序（新卡与复习 / 复习顺序）写进牌组，子牌组随继承；RWKV 下复习顺序只读', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        final String kid = (await tester.runAsync(() async {
          await store.editFields(
            SrsEntityKind.deck,
            store.defaultDeckId,
            <String, Object?>{
              SrsFieldKeys.deckAlgorithm: <String, Object?>{
                'alg': SrsAlgorithm.fsrs6.wire,
                'auto': true,
              },
            },
          );
          return store.createDeck('Kid', parentId: store.defaultDeckId);
        }))!;
        final SrsDeckTree before = (await tester.runAsync(store.deckTree))!;
        expect(
          before[store.defaultDeckId]!.newCardMix,
          SrsNewCardMix.afterReviews,
        );
        expect(
          before[store.defaultDeckId]!.reviewCardOrder,
          SrsReviewCardOrder.retrievability,
        );
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: store.defaultDeckId),
        );
        final Finder mix = find.byKey(
          const ValueKey<String>('srs-settings-new-mix'),
        );
        final Finder reviewOrder = find.byKey(
          const ValueKey<String>('srs-settings-review-order'),
        );
        await tester.scrollUntilVisible(
          mix,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(tester.element(mix), alignment: 0.5);
        await tester.pumpAndSettle();
        final Finder mixed = find.descendant(
          of: mix,
          matching: find.text(t.srs_settings_new_mix_mixed),
        );
        if (mixed.evaluate().isEmpty) {
          // 行宽放不下分段时设置行降级成菜单（设计系统行为）：先点开再选。
          await tester.tap(
            find.descendant(
              of: mix,
              matching: find.text(t.srs_settings_new_mix),
            ),
          );
          await _settle(tester);
        }
        await tester.tap(find.text(t.srs_settings_new_mix_mixed).last);
        await _settle(tester);
        expect(reviewOrder, findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('srs-settings-review-order-rwkv')),
          findsNothing,
        );
        // 选项控件随平台 / 宽度变（下拉 / 菜单 / 整页），这里直接走行的回调，钉的是保存时写进寄存器的值。
        tester
            .widget<AdaptiveSettingsPickerRow<SrsReviewCardOrder>>(reviewOrder)
            .onChanged(SrsReviewCardOrder.difficulty);
        await tester.pump();
        await srsUntilWritten(
          tester,
          () => tester.tap(
            find.byKey(const ValueKey<String>('srs_settings_save')).first,
          ),
        );
        final SrsDeckTree tree = (await tester.runAsync(store.deckTree))!;
        expect(tree[store.defaultDeckId]!.newCardMix, SrsNewCardMix.mixed);
        expect(
          tree[store.defaultDeckId]!.reviewCardOrder,
          SrsReviewCardOrder.difficulty,
        );
        expect(
          tree.paramsOwner(kid).reviewCardOrder,
          SrsReviewCardOrder.difficulty,
          reason: '子牌组随继承',
        );
        expect(tree.paramsOwner(kid).newCardMix, SrsNewCardMix.mixed);
        await _unmount(tester);

        // 继承参数的子牌组：不显示这两项，只显示「跟随…」。
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: kid),
        );
        expect(mix, findsNothing);
        expect(reviewOrder, findsNothing);
        await _unmount(tester);

        // 参数归属牌组按 RWKV 排程：复习顺序行只读（固定按可提取度），存着的值不改。
        await tester.runAsync(
          () => store.editFields(
            SrsEntityKind.deck,
            store.defaultDeckId,
            <String, Object?>{
              SrsFieldKeys.deckAlgorithm: <String, Object?>{
                'alg': SrsAlgorithm.rwkv.wire,
                'auto': true,
              },
            },
          ),
        );
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: store.defaultDeckId),
        );
        final Finder locked = find.byKey(
          const ValueKey<String>('srs-settings-review-order-rwkv'),
        );
        await tester.scrollUntilVisible(
          locked,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(locked, findsOneWidget);
        expect(reviewOrder, findsNothing);
        expect(
          find.descendant(
            of: locked,
            matching: find.text(t.srs_settings_review_order_rwkv_hint),
          ),
          findsOneWidget,
        );
        await _unmount(tester);
        expect(
          (await tester.runAsync(
            store.deckTree,
          ))![store.defaultDeckId]!.reviewCardOrder,
          SrsReviewCardOrder.difficulty,
          reason: '寄存器照存',
        );
      });

      testWidgets('牌组设置页：「让子牌组都继承这里」把整棵子树里单独设置的后代改成继承', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        final (String kid, String grandKid, String plain) = (await tester
            .runAsync(() async {
              final String kid = await store.createDeck(
                'Kid',
                parentId: store.defaultDeckId,
              );
              final String grandKid = await store.createDeck(
                'GrandKid',
                parentId: kid,
              );
              final String plain = await store.createDeck(
                'Plain',
                parentId: store.defaultDeckId,
              );
              for (final String id in <String>[kid, grandKid]) {
                await store.editField(
                  SrsEntityKind.deck,
                  id,
                  SrsFieldKeys.deckParamsMode,
                  'own',
                );
              }
              return (kid, grandKid, plain);
            }))!;
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: store.defaultDeckId),
        );
        final Finder button = find.byKey(
          const ValueKey<String>('srs-settings-children-inherit'),
        );
        expect(button, findsOneWidget);
        expect(
          find.text(t.srs_settings_children_inherit(n: 2)),
          findsOneWidget,
        );
        await tester.ensureVisible(button);
        await tester.tap(button);
        await _settle(tester);
        final String label = t.srs_settings_children_inherit(n: 2);
        await srsUntilWritten(tester, () => tester.tap(find.text(label).last));
        final SrsDeckTree tree = (await tester.runAsync(store.deckTree))!;
        for (final String id in <String>[kid, grandKid, plain]) {
          expect(tree[id]!.ownParams, isFalse);
          expect(tree.paramsOwner(id).id, store.defaultDeckId);
        }
        expect(button, findsNothing, reason: '没有单独设置的后代了，按钮收起');
        await _unmount(tester);
      });

      // 拍板 design-subdeck-steps-inherit（用户报：Anki 导入的子牌组带着重学步长 10 分钟，父牌组改成 RWKV 后
      // 按 Again 仍进重学）：步长随参数继承，继承上级的子牌组用上级的步长，设置页显示的也是这个生效值。
      testWidgets('牌组设置页：继承上级的子牌组用上级的步长（自己写过的不生效），只读显示上级的生效值', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        final String kid = (await tester.runAsync(() async {
          final String kid = await store.createDeck(
            'Kid',
            parentId: store.defaultDeckId,
          );
          await store.editFields(SrsEntityKind.deck, kid, <String, Object?>{
            SrsFieldKeys.deckSteps: <String, Object?>{
              'learn': <double>[1, 10],
              'relearn': <double>[10],
            },
          });
          return kid;
        }))!;
        SrsDeckTree tree = (await tester.runAsync(store.deckTree))!;
        expect(tree[kid]!.ownParams, isFalse);
        expect(tree[store.defaultDeckId]!.localAlgorithm, SrsAlgorithm.rwkv);
        expect(tree[kid]!.relearnStepsSet, isTrue);
        SrsSchedulingConfig c = tree.schedulingConfig(kid);
        expect(c.learnStepsMinutes, isEmpty, reason: '上级 RWKV、没写过步长：不用步长');
        expect(c.relearnStepsMinutes, isEmpty);

        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: kid),
        );
        Finder byKey(String key) =>
            find.byKey(ValueKey<String>(key), skipOffstage: false);
        expect(byKey('srs-settings-steps-inherited'), findsOneWidget);
        expect(byKey('srs-settings-learn-steps'), findsNothing);
        expect(byKey('srs-settings-relearn-steps'), findsNothing);
        expect(
          find.descendant(
            of: byKey('srs-settings-relearn-steps-inherited'),
            matching: find.text(t.srs_settings_steps_none, skipOffstage: false),
          ),
          findsOneWidget,
          reason: '显示的是生效值（上级的「不用步长」），不是子牌组库里的 10',
        );
        expect(
          byKey('srs-settings-rwkv-steps-set'),
          findsNothing,
          reason: '步长不归这个牌组管：不提示清空',
        );
        await _unmount(tester);

        // 上级改成 FSRS、写上步长：继承的子牌组跟着变。
        await tester.runAsync(
          () => store.editFields(
            SrsEntityKind.deck,
            store.defaultDeckId,
            <String, Object?>{
              SrsFieldKeys.deckAlgorithm: <String, Object?>{
                'alg': SrsAlgorithm.fsrs7.wire,
                'auto': false,
              },
              SrsFieldKeys.deckSteps: <String, Object?>{
                'learn': <double>[3],
                'relearn': <double>[5],
              },
            },
          ),
        );
        tree = (await tester.runAsync(store.deckTree))!;
        c = tree.schedulingConfig(kid);
        expect(c.learnStepsMinutes, <double>[3]);
        expect(c.relearnStepsMinutes, <double>[5]);

        // 改成「单独设置」后才用自己写过的步长。
        await tester.runAsync(
          () => store.editField(
            SrsEntityKind.deck,
            kid,
            SrsFieldKeys.deckParamsMode,
            'own',
          ),
        );
        tree = (await tester.runAsync(store.deckTree))!;
        c = tree.schedulingConfig(kid);
        expect(c.learnStepsMinutes, <double>[1, 10]);
        expect(c.relearnStepsMinutes, <double>[10]);
      });

      testWidgets('牌组设置页：没保存的编辑在「让子牌组都继承这里」重读之后还在，按返回照样问', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        final String deckId = store.defaultDeckId;
        final String kid = (await tester.runAsync(() async {
          final String kid = await store.createDeck('Kid', parentId: deckId);
          await store.editField(
            SrsEntityKind.deck,
            kid,
            SrsFieldKeys.deckParamsMode,
            'own',
          );
          return kid;
        }))!;
        final String original = (await tester.runAsync(
          store.deckTree,
        ))![deckId]!.name;
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: const SizedBox.shrink(),
        );
        unawaited(
          tester
              .state<NavigatorState>(find.byType(Navigator).first)
              .push(
                MaterialPageRoute<void>(
                  builder: (_) => SrsDeckSettingsPage(deckId: deckId),
                ),
              ),
        );
        await _settle(tester);
        final Finder page = find.byType(SrsDeckSettingsPage);
        expect(page, findsOneWidget);

        final Finder nameField = find.descendant(
          of: find.byKey(const ValueKey<String>('srs-settings-name')),
          matching: find.byType(EditableText),
        );
        await tester.ensureVisible(nameField);
        await tester.enterText(nameField, 'Renamed');
        await tester.pump();

        final Finder button = find.byKey(
          const ValueKey<String>('srs-settings-children-inherit'),
        );
        await tester.ensureVisible(button);
        await tester.tap(button);
        await _settle(tester);
        final String label = t.srs_settings_children_inherit(n: 1);
        await srsUntilWritten(tester, () => tester.tap(find.text(label).last));
        final SrsDeckTree tree = (await tester.runAsync(store.deckTree))!;
        expect(tree[kid]!.ownParams, isFalse);
        expect(button, findsNothing, reason: '重读了：没有单独设置的后代，按钮收起');
        expect(
          tester.widget<EditableText>(nameField).controller.text,
          'Renamed',
          reason: '重读不盖掉没保存的编辑',
        );
        expect(tree[deckId]!.name, original, reason: '没保存，不落库');

        await tester.binding.handlePopRoute();
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('srs-settings-unsaved-dialog')),
          findsOneWidget,
          reason: '编辑还没保存，按返回仍要问',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('srs-settings-unsaved-discard')),
        );
        await _settle(tester);
        expect(page, findsNothing);
        await _unmount(tester);
      });

      testWidgets('牌组设置页：RWKV 排队设置（每天最少复习数 / 同日重复间隔）写进牌组，子牌组随继承', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        final String kid = (await tester.runAsync(
          () => store.createDeck('Kid', parentId: store.defaultDeckId),
        ))!;
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: store.defaultDeckId),
        );
        Future<void> enter(String key, String value) async {
          final Finder field = find.byKey(ValueKey<String>(key));
          await tester.ensureVisible(field);
          await tester.enterText(
            find.descendant(of: field, matching: find.byType(EditableText)),
            value,
          );
          await tester.pump();
        }

        // 默认算法是 RWKV：排队设置显示上游默认值。
        expect(
          find.byKey(const ValueKey<String>('srs-settings-rwkv-queue')),
          findsOneWidget,
        );
        await enter('srs-settings-rwkv-min-reviews', '7');
        await enter('srs-settings-rwkv-repeat-reviews', '2');
        await enter('srs-settings-rwkv-repeat-seconds', '15');
        await srsUntilWritten(
          tester,
          () => tester.tap(
            find.byKey(const ValueKey<String>('srs_settings_save')).first,
          ),
        );
        final SrsDeckTree tree = (await tester.runAsync(store.deckTree))!;
        const SrsRwkvQueueSettings want = SrsRwkvQueueSettings(
          minReviewsPerDay: 7,
          repeatMinReviews: 2,
          repeatMinSeconds: 15,
        );
        expect(tree[store.defaultDeckId]!.rwkvQueue, want);
        expect(tree.paramsOwner(kid).rwkvQueue, want, reason: '子牌组随继承');
        await _unmount(tester);
      });

      testWidgets(
        '牌组设置页：每日上限卡片里三个值联动提示——复习上限 < 10× 新卡、最少复习超过上限，各带一键改成参考值；开了忽略上限就不提示',
        (WidgetTester tester) async {
          final SrsDbStore store = await _openStore(tester);
          await _pumpPage(
            tester,
            store: store,
            apple: false,
            page: SrsDeckSettingsPage(deckId: store.defaultDeckId),
          );
          // 只读断言不看是否在视口里（skipOffstage: false）：点了某个按钮滚动后，同一张卡片可能滚出首屏。
          Finder byKey(String key) =>
              find.byKey(ValueKey<String>(key), skipOffstage: false);
          EditableText field(String key) => tester.widget<EditableText>(
            find.descendant(
              of: byKey(key),
              matching: find.byType(EditableText, skipOffstage: false),
            ),
          );
          // 页头大字浮在列表上：居中，免得滚到顶被页头盖住。
          Future<void> reveal(Finder finder) async {
            await Scrollable.ensureVisible(
              tester.element(finder),
              alignment: 0.5,
            );
            await tester.pump();
          }

          Future<void> enter(String key, String value) async {
            await reveal(byKey(key));
            await tester.enterText(
              find.descendant(
                of: byKey(key),
                matching: find.byType(EditableText),
              ),
              value,
            );
            await _settle(tester);
          }

          Future<void> tapKey(String key) async {
            await reveal(byKey(key));
            await tester.tap(find.byKey(ValueKey<String>(key)));
            await _settle(tester);
          }

          // 默认 20 / 200：不提示；最少复习数与忽略上限在每日上限卡片里（默认牌组是 RWKV）。
          expect(byKey('srs-settings-review-limit-low'), findsNothing);
          for (final String key in <String>[
            'srs-settings-rwkv-min-reviews',
            'srs-settings-rwkv-ignore-limit',
          ]) {
            expect(
              find.descendant(
                of: byKey('srs-settings-limits'),
                matching: byKey(key),
              ),
              findsOneWidget,
              reason: key,
            );
          }

          await enter('srs-settings-new', '30');
          expect(byKey('srs-settings-review-limit-low'), findsOneWidget);
          expect(
            find.text(t.srs_settings_set_to(n: 300), skipOffstage: false),
            findsOneWidget,
          );
          await tapKey('srs-settings-review-limit-fix');
          expect(field('srs-settings-review').controller.text, '300');
          expect(byKey('srs-settings-review-limit-low'), findsNothing);

          await enter('srs-settings-rwkv-min-reviews', '400');
          expect(byKey('srs-settings-min-over-limit'), findsOneWidget);
          await tapKey('srs-settings-min-reviews-fix');
          expect(field('srs-settings-rwkv-min-reviews').controller.text, '60');
          expect(byKey('srs-settings-min-over-limit'), findsNothing);

          // 开「忽略每日复习上限」：上限不截断，输入框置灰，上限相关的提示都不出。
          await enter('srs-settings-review', '10');
          expect(byKey('srs-settings-review-limit-low'), findsOneWidget);
          await reveal(byKey('srs-settings-rwkv-ignore-limit'));
          await tester.tap(
            find.descendant(
              of: find.byKey(
                const ValueKey<String>('srs-settings-rwkv-ignore-limit'),
              ),
              matching: find.byType(FushiSwitch),
            ),
          );
          await _settle(tester);
          expect(byKey('srs-settings-review-limit-low'), findsNothing);
          expect(byKey('srs-settings-min-over-limit'), findsNothing);
          expect(field('srs-settings-review').readOnly, isTrue);
          await _unmount(tester);
        },
      );

      testWidgets('牌组设置页：切换主单位不改变下限，多上限并存、按同单位比较并可独立清空', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: store.defaultDeckId),
        );
        Finder byKey(String key) =>
            find.byKey(ValueKey<String>(key), skipOffstage: false);
        Finder inside(String key, String text) => find.descendant(
          of: byKey(key),
          matching: find.text(text, skipOffstage: false),
        );
        Future<void> reveal(Finder finder) async {
          await Scrollable.ensureVisible(
            tester.element(finder),
            alignment: 0.5,
          );
          await tester.pump();
        }

        Future<void> enter(String key, String value) async {
          await reveal(byKey(key));
          await tester.enterText(
            find.descendant(
              of: byKey(key),
              matching: find.byType(EditableText),
            ),
            value,
          );
          await _settle(tester);
        }

        expect(
          inside('srs-settings-review', t.srs_settings_limit_suffix_reviews),
          findsOneWidget,
        );
        // 选项控件随平台 / 宽度变（分段 / 菜单），说明文字在菜单形态下与当前值拼在一起：这里直接看行的参数、
        // 走行的回调。
        AdaptiveSettingsSegmentedRow<SrsLimitUnit> unitRow() =>
            tester.widget<AdaptiveSettingsSegmentedRow<SrsLimitUnit>>(
              byKey('srs-settings-limit-unit'),
            );
        expect(unitRow().selected, SrsLimitUnit.reviews);
        expect(unitRow().subtitle, t.srs_settings_limit_unit_reviews_hint);
        // 次数下：新卡 30、复习 10 → 提示「至少 300」。
        await enter('srs-settings-new', '30');
        await enter('srs-settings-review', '10');
        expect(byKey('srs-settings-review-limit-low'), findsOneWidget);

        unitRow().onChanged(SrsLimitUnit.minutes);
        await _settle(tester);
        expect(unitRow().selected, SrsLimitUnit.minutes);
        expect(unitRow().subtitle, t.srs_settings_limit_unit_minutes_hint);
        expect(byKey('srs-settings-review-limit-low'), findsNothing);
        expect(
          inside('srs-settings-review', t.srs_settings_limit_suffix_minutes),
          findsOneWidget,
        );
        expect(
          inside(
            'srs-settings-rwkv-min-reviews',
            t.srs_settings_limit_suffix_reviews,
          ),
          findsOneWidget,
        );
        // 下限 40 次与上限 10 分钟不能比较。
        expect(byKey('srs-settings-min-over-limit'), findsNothing);
        AdaptiveSettingsSegmentedRow<SrsLimitUnit> minimumRow() =>
            tester.widget<AdaptiveSettingsSegmentedRow<SrsLimitUnit>>(
              byKey('srs-settings-minimum-unit'),
            );
        expect(minimumRow().selected, SrsLimitUnit.reviews);
        await enter('srs-settings-extra-reviews', '20');
        expect(byKey('srs-settings-min-over-limit'), findsOneWidget);
        await enter('srs-settings-extra-reviews', '');
        expect(byKey('srs-settings-min-over-limit'), findsNothing);
        minimumRow().onChanged(SrsLimitUnit.minutes);
        await _settle(tester);
        expect(
          inside(
            'srs-settings-rwkv-min-reviews',
            t.srs_settings_limit_suffix_minutes,
          ),
          findsOneWidget,
        );
        expect(
          inside(
            'srs-settings-rwkv-min-reviews',
            t.srs_settings_rwkv_min_minutes,
          ),
          findsOneWidget,
        );
        // 默认牌组最少复习 40 > 上限 10：换成时长的说法。
        expect(
          inside(
            'srs-settings-min-over-limit',
            t.srs_settings_rwkv_min_over_limit_minutes(min: 40, limit: 10),
          ),
          findsOneWidget,
        );

        await enter('srs-settings-extra-reviews', '200');
        await enter('srs-settings-extra-cards', '0');
        // 已有数值时切换主要单位不会吞掉其他上限。
        unitRow().onChanged(SrsLimitUnit.reviews);
        await _settle(tester);
        expect(minimumRow().selected, SrsLimitUnit.minutes);
        unitRow().onChanged(SrsLimitUnit.minutes);
        minimumRow().onChanged(SrsLimitUnit.cards);
        await _settle(tester);
        expect(
          inside(
            'srs-settings-min-over-limit',
            t.srs_settings_rwkv_min_over_limit(min: 40, limit: 0),
          ),
          findsOneWidget,
        );

        await srsUntilWritten(
          tester,
          () => tester.tap(
            find.byKey(const ValueKey<String>('srs_settings_save')).first,
          ),
        );
        final SrsDeckView saved = (await tester.runAsync(
          store.deckTree,
        ))![store.defaultDeckId]!;
        expect(saved.minimumReviewUnit, SrsLimitUnit.cards);
        expect(saved.additionalReviewLimits, <SrsLimitUnit, int>{
          SrsLimitUnit.reviews: 200,
          SrsLimitUnit.cards: 0,
        });
        expect(saved.limitUnit, SrsLimitUnit.minutes);
        expect(saved.reviewsPerDay, 10);
        expect(saved.rwkvQueue.minReviewsPerDay, 40);
        await _unmount(tester);
      });

      testWidgets('牌组设置页：从 FSRS 切到 RWKV 时，每天最少复习数还是 0 就预填复习上限的 1/5', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await tester.runAsync(
          () => store.editFields(SrsEntityKind.deck, store.defaultDeckId, <
            String,
            Object?
          >{
            // 内置默认牌组没写过 rwkvQueue 时按推荐值读出（最少复习 40，registers.rs `deck_view`），不走预填；
            // 这里写成本 PR 之前的牌组那样最少复习数为 0 的值。
            SrsFieldKeys.deckRwkvQueue: const SrsRwkvQueueSettings().toValue(),
            SrsFieldKeys.deckAlgorithm: <String, Object?>{
              'alg': SrsAlgorithm.fsrs7.wire,
              'auto': false,
            },
            SrsFieldKeys.deckLimits: <String, Object?>{
              'new': 10,
              'review': 150,
            },
          }),
        );
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: store.defaultDeckId),
        );
        final Finder minField = find.byKey(
          const ValueKey<String>('srs-settings-rwkv-min-reviews'),
          skipOffstage: false,
        );
        expect(minField, findsNothing, reason: 'FSRS 牌组不显示 RWKV 的最少复习数');
        final Finder rwkv = find.text(
          t.srs_settings_algorithm_rwkv_recommended,
        );
        await tester.ensureVisible(rwkv);
        await tester.pump();
        await tester.tap(rwkv);
        await _settle(tester);
        expect(minField, findsOneWidget);
        expect(
          tester
              .widget<EditableText>(
                find.descendant(
                  of: minField,
                  matching: find.byType(EditableText, skipOffstage: false),
                ),
              )
              .controller
              .text,
          '30',
        );
        await srsUntilWritten(
          tester,
          () => tester.tap(
            find.byKey(const ValueKey<String>('srs_settings_save')).first,
          ),
        );
        final SrsDeckTree tree = (await tester.runAsync(store.deckTree))!;
        expect(tree[store.defaultDeckId]!.rwkvQueue.minReviewsPerDay, 30);
        await _unmount(tester);
      });

      testWidgets('牌组设置页：RWKV 牌组的步长收在「高级」；还带着步长（如 Anki 预设带来的）时基础区提示并可一键清空', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        await tester.runAsync(
          () => store.editFields(
            SrsEntityKind.deck,
            store.defaultDeckId,
            <String, Object?>{
              SrsFieldKeys.deckSteps: <String, Object?>{
                'learn': <double>[1, 10],
                'relearn': <double>[10],
              },
            },
          ),
        );
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: store.defaultDeckId),
        );
        Finder byKey(String key) =>
            find.byKey(ValueKey<String>(key), skipOffstage: false);
        // 步长在高级区的 RWKV 步长分组里，不在基础区单独一张卡片。
        expect(
          find.descendant(
            of: byKey('srs-settings-rwkv-steps'),
            matching: byKey('srs-settings-learn-steps'),
          ),
          findsOneWidget,
        );
        // 多上限让基础栏变长，步长提示可能还在 ListView 的懒构建范围外。
        // 沿基础栏实际滚到清空按钮，再检查提示和点击后的持久化结果。
        await tester.scrollUntilVisible(
          byKey('srs-settings-steps-clear'),
          200,
          scrollable: find
              .ancestor(
                of: byKey('srs-settings-limit-unit'),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await _settle(tester);
        expect(byKey('srs-settings-rwkv-steps-set'), findsOneWidget);
        // 页头大字浮在列表上：居中，免得滚到顶被页头盖住。
        await Scrollable.ensureVisible(
          tester.element(byKey('srs-settings-steps-clear')),
          alignment: 0.5,
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('srs-settings-steps-clear')),
        );
        await _settle(tester);
        expect(byKey('srs-settings-rwkv-steps-set'), findsNothing);
        await srsUntilWritten(
          tester,
          () => tester.tap(
            find.byKey(const ValueKey<String>('srs_settings_save')).first,
          ),
        );
        final SrsDeckView deck = (await tester.runAsync(
          store.deckTree,
        ))![store.defaultDeckId]!;
        expect(deck.learnSteps, isEmpty);
        expect(deck.relearnSteps, isEmpty);
        await _unmount(tester);
      });

      testWidgets('牌组设置页：同一次编辑里切换算法，步长显示与「是否改动」按新算法重算，保存后的生效值与显示一致', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        final String id = store.defaultDeckId;
        // 默认牌组是 RWKV、没写过步长：生效的是「不用步长」。
        SrsDeckTree tree = (await tester.runAsync(store.deckTree))!;
        expect(tree[id]!.localAlgorithm, SrsAlgorithm.rwkv);
        expect(tree[id]!.learnStepsSet, isFalse);
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: id),
        );
        String stepsText(String key) => tester
            .widget<EditableText>(
              find.descendant(
                of: find.byKey(ValueKey<String>(key)),
                matching: find.byType(EditableText),
              ),
            )
            .controller
            .text;
        Future<void> reveal(String key) async {
          final Finder f = find.byKey(ValueKey<String>(key));
          await tester.scrollUntilVisible(
            f,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await Scrollable.ensureVisible(tester.element(f), alignment: 0.5);
          await tester.pumpAndSettle();
        }

        Future<void> pickAlgorithm(String label) async {
          await reveal('srs-settings-algorithm');
          await tester.tap(
            find.descendant(
              of: find.byKey(const ValueKey<String>('srs-settings-algorithm')),
              matching: find.text(label),
            ),
          );
          await _settle(tester);
        }

        // 保存后重开设置页（测试里设置页是根页面，保存的 maybePop 不会退出）。
        Future<void> save() async {
          await srsUntilWritten(
            tester,
            () => tester.tap(
              find.byKey(const ValueKey<String>('srs_settings_save')).first,
            ),
          );
          await _unmount(tester);
          await _pumpPage(
            tester,
            store: store,
            apple: false,
            page: SrsDeckSettingsPage(deckId: id),
          );
        }

        await reveal('srs-settings-learn-steps');
        expect(stepsText('srs-settings-learn-steps'), '');
        expect(stepsText('srs-settings-relearn-steps'), '');
        // 切到 FSRS-7：没改过的步长输入换成 FSRS 下的生效值（默认 1 10 / 10）。
        await pickAlgorithm('FSRS-7');
        // FSRS 牌组的步长在基础区（RWKV 的收在高级区）：换了位置，重新滚到它。
        await reveal('srs-settings-learn-steps');
        expect(stepsText('srs-settings-learn-steps'), '1 10');
        expect(stepsText('srs-settings-relearn-steps'), '10');
        await save();
        tree = (await tester.runAsync(store.deckTree))!;
        expect(tree[id]!.localAlgorithm, SrsAlgorithm.fsrs7);
        expect(
          tree[id]!.learnStepsSet,
          isFalse,
          reason: '显示的就是 FSRS 下的生效值：不写步长',
        );
        SrsSchedulingConfig c = tree.schedulingConfig(id);
        expect(c.learnStepsMinutes, <double>[1, 10]);
        expect(c.relearnStepsMinutes, <double>[10]);

        // 反过来：FSRS → RWKV，显示跟着变成「不用步长」，保存后生效值也是空。
        await pickAlgorithm(t.srs_settings_algorithm_rwkv_recommended);
        await reveal('srs-settings-learn-steps');
        expect(stepsText('srs-settings-learn-steps'), '');
        expect(stepsText('srs-settings-relearn-steps'), '');
        await save();
        tree = (await tester.runAsync(store.deckTree))!;
        c = tree.schedulingConfig(id);
        expect(tree[id]!.localAlgorithm, SrsAlgorithm.rwkv);
        expect(c.learnStepsMinutes, isEmpty);
        expect(c.relearnStepsMinutes, isEmpty);

        // 用户先改了步长再切算法：输入保留，保存时按切换后的算法与生效值比，写进牌组。
        await reveal('srs-settings-learn-steps');
        await tester.enterText(
          find.descendant(
            of: find.byKey(const ValueKey<String>('srs-settings-learn-steps')),
            matching: find.byType(EditableText),
          ),
          '5',
        );
        await tester.pump();
        await pickAlgorithm('FSRS-7');
        await reveal('srs-settings-learn-steps');
        expect(stepsText('srs-settings-learn-steps'), '5');
        expect(
          stepsText('srs-settings-relearn-steps'),
          '10',
          reason: '重学步长没改过：换成 FSRS 下的生效值',
        );
        await save();
        tree = (await tester.runAsync(store.deckTree))!;
        c = tree.schedulingConfig(id);
        expect(c.learnStepsMinutes, <double>[5]);
        expect(c.relearnStepsMinutes, <double>[10]);
        await _unmount(tester);
      });

      testWidgets('牌组设置页：新卡计划（按复习量调整的预算与多出比例 / 关掉调整）写进牌组', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        // 按复习量调整只对 FSRS 牌组生效（RWKV 牌组见下一条）。
        await _useFsrs7(tester, store);
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: store.defaultDeckId),
        );
        // 设置页是懒构建的列表：新卡计划在基础设置末尾，先滚到它。
        Future<Finder> reveal(String key) async {
          final Finder field = find.byKey(ValueKey<String>(key));
          await tester.scrollUntilVisible(
            field,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          // 顶栏浮在列表上：居中，免得滚到顶被顶栏盖住。
          await Scrollable.ensureVisible(tester.element(field), alignment: 0.5);
          await tester.pumpAndSettle();
          return field;
        }

        Future<void> enter(String key, String value) async {
          final Finder field = await reveal(key);
          await tester.enterText(
            find.descendant(of: field, matching: find.byType(EditableText)),
            value,
          );
          await tester.pump();
        }

        Future<void> save() async {
          await srsUntilWritten(
            tester,
            () => tester.tap(
              find.byKey(const ValueKey<String>('srs_settings_save')).first,
            ),
          );
        }

        await enter('srs-settings-new-load-budget', '120');
        await enter('srs-settings-new-load-boost', '30');
        await save();
        SrsDeckTree tree = (await tester.runAsync(store.deckTree))!;
        expect(
          tree[store.defaultDeckId]!.newCardPlan,
          const SrsNewCardPlan(budgetPercent: 120, boostPercent: 30),
        );

        // 关掉按复习量调整：预算 / 多出两项收起，保存后只改开关。
        final Finder auto = await reveal('srs-settings-new-load-auto');
        await tester.tap(auto);
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('srs-settings-new-load-budget')),
          findsNothing,
        );
        await save();
        tree = (await tester.runAsync(store.deckTree))!;
        expect(
          tree[store.defaultDeckId]!.newCardPlan,
          const SrsNewCardPlan(
            autoLoad: false,
            budgetPercent: 120,
            boostPercent: 30,
          ),
        );
        await _unmount(tester);
      });

      testWidgets('牌组设置页：RWKV 牌组的新卡计划开关禁用、预算 / 多出收起、显示说明；保存不改 newPlan', (
        WidgetTester tester,
      ) async {
        final SrsDbStore store = await _openStore(tester);
        const SrsNewCardPlan plan = SrsNewCardPlan(
          budgetPercent: 120,
          boostPercent: 30,
        );
        // 默认牌组没写过算法 = 缺省 RWKV；新卡计划写成开着调整、带自定义预算与多出。
        await tester.runAsync(
          () => store.editFields(
            SrsEntityKind.deck,
            store.defaultDeckId,
            <String, Object?>{SrsFieldKeys.deckNewPlan: plan.toValue()},
          ),
        );
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsDeckSettingsPage(deckId: store.defaultDeckId),
        );
        // 每日新卡上限在新卡计划之上：往回找时向上滚（delta < 0）。
        Future<Finder> reveal(String key, {double delta = 200}) async {
          final Finder field = find.byKey(ValueKey<String>(key));
          await tester.scrollUntilVisible(
            field,
            delta,
            scrollable: find.byType(Scrollable).first,
          );
          await Scrollable.ensureVisible(tester.element(field), alignment: 0.5);
          await tester.pumpAndSettle();
          return field;
        }

        final Finder auto = await reveal('srs-settings-new-load-auto');
        final AdaptiveSettingsSwitchRow row = tester
            .widget<AdaptiveSettingsSwitchRow>(auto);
        expect(row.onChanged, isNull, reason: 'RWKV 下开关禁用');
        expect(row.value, isFalse, reason: '显示实际生效值：不调整');
        expect(
          find.byKey(const ValueKey<String>('srs-settings-new-load-budget')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('srs-settings-new-load-boost')),
          findsNothing,
        );
        expect(find.text(t.srs_settings_new_load_rwkv_note), findsOneWidget);

        // 改别的字段（每日新卡上限）保存：新卡计划寄存器保持原值，不被改写成「关」。
        final Finder limit = await reveal('srs-settings-new', delta: -200);
        await tester.enterText(
          find.descendant(of: limit, matching: find.byType(EditableText)),
          '7',
        );
        await tester.pump();
        await srsUntilWritten(
          tester,
          () => tester.tap(
            find.byKey(const ValueKey<String>('srs_settings_save')).first,
          ),
        );
        final SrsDeckTree tree = (await tester.runAsync(store.deckTree))!;
        expect(tree[store.defaultDeckId]!.newPerDay, 7);
        expect(tree[store.defaultDeckId]!.newCardPlan, plan);
        await _unmount(tester);
      });
    });

    testWidgets('复习选项「卡面图片大小」：改了即换卡面注入的 CSS；卡面点图回传地址后全屏查看', (
      WidgetTester tester,
    ) async {
      final SrsDbStore store = await _openStore(tester);
      await _addLapis(tester, store, '食べる');
      final _LayoutApp app = _LayoutApp();
      await _pumpPage(
        tester,
        store: store,
        apple: false,
        app: app,
        page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'D'),
        overrides: <Override>[
          srsMediaStoreProvider.overrideWith(
            (Ref ref) async => SrsMediaStore(Directory.systemTemp),
          ),
        ],
      );
      SrsCardFace face() =>
          tester.widget<SrsPlainCardFace>(find.byType(SrsPlainCardFace)).face;
      expect(face().hostCss, isEmpty, reason: '默认原样：不注入图片样式');
      expect(face().onImageTap, isNotNull);

      final Finder flat = find.byKey(
        const ValueKey<String>('srs_review_layout'),
      );
      if (flat.evaluate().isNotEmpty) {
        await tester.tap(flat.first);
      } else {
        await tester.tap(
          find
              .byKey(const ValueKey<String>('fushi_floating_toolbar_overflow'))
              .first,
        );
        await _settle(tester);
        await tester.tap(find.text(t.srs_review_layout_title).last);
      }
      await _settle(tester);
      await tester.ensureVisible(
        find.byKey(const ValueKey<String>('srs-review-layout-image-size')),
      );
      await _settle(tester);
      await tester.tap(
        find.descendant(
          of: find.byKey(
            const ValueKey<String>('srs-review-layout-image-size'),
          ),
          matching: find.text(t.srs_review_layout_image_large),
        ),
      );
      await _settle(tester);
      expect(app.imageSize, SrsReviewImageSize.large);
      expect(face().hostCss, srsReviewImageSizeCss(SrsReviewImageSize.large));
      expect(face().hostCss, contains('.card img{width:100%!important'));
      Navigator.of(tester.element(find.byType(SrsReviewLayoutSheet))).pop();
      await _settle(tester);

      // 页内点图脚本经 onSrsImageTap 回传的是改写后的媒体地址：换回媒体名、全屏查看。
      expect(find.byType(InteractiveViewer), findsNothing);
      face().onImageTap!('https://srs.local/media/pic%201.png');
      await _settle(tester);
      expect(find.byType(InteractiveViewer), findsOneWidget);
      final Image shown = tester.widget<Image>(
        find.descendant(
          of: find.byType(InteractiveViewer),
          matching: find.byType(Image),
        ),
      );
      expect(
        (shown.image as FileImage).file.path,
        endsWith('${Platform.pathSeparator}pic 1.png'),
      );
      await tester.tap(find.byType(InteractiveViewer));
      await _settle(tester);
      expect(find.byType(InteractiveViewer), findsNothing);

      // 不是卡面媒体的地址（远程图）不弹。
      face().onImageTap!('https://example.com/a.png');
      await _settle(tester);
      expect(find.byType(InteractiveViewer), findsNothing);
      await _unmount(tester);
    });

    testWidgets('新手引导的复习介绍：四个要点都能渲染', (WidgetTester tester) async {
      final List<OnboardingTutorialItem> items = srsOnboardingTutorialItems();
      expect(items, hasLength(4));
      await tester.pumpWidget(
        TranslationProvider(
          child: withShortcutScope(
            MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: Column(
                    children: <Widget>[
                      for (int i = 0; i < items.length; i++)
                        OnboardingTutorialStep(
                          number: i + 1,
                          item: items[i],
                          isLast: i == items.length - 1,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      for (final OnboardingTutorialItem item in items) {
        expect(find.text(item.title), findsOneWidget);
      }
    });

    testWidgets('RWKV 牌组评分按钮不显示进复习队列的天数（RWKV 没就绪也不显示）；学习步照常显示', (
      WidgetTester tester,
    ) async {
      for (final bool ready in <bool>[true, false]) {
        final SrsDbStore store = await _openStore(tester);
        store.rwkv = _FakeRwkv(ready: ready);
        // 这里要验学习步的显示：RWKV 牌组缺省不用步长，写上步长。
        await tester.runAsync(
          () => store.editFields(
            SrsEntityKind.deck,
            store.defaultDeckId,
            <String, Object?>{
              SrsFieldKeys.deckSteps: <String, Object?>{
                'learn': <double>[1, 10],
                'relearn': <double>[10],
              },
            },
          ),
        );
        await _addLapis(tester, store, '食べる');
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'D'),
        );
        await tester.tap(find.byKey(const ValueKey<String>('srs-show-answer')));
        await _settle(tester);
        int texts(int rating) => find
            .descendant(
              of: find.byKey(ValueKey<String>('srs-rate-$rating')),
              matching: find.byType(Text),
            )
            .evaluate()
            .length;
        // 新卡：「重来」进学习步（分钟），「简单」直接毕业进复习队列（天数）。
        expect(texts(1), 2, reason: '学习步按步长计时，ready=$ready');
        // RWKV 没就绪也一样（PR #2711）：RWKV 牌组的复习卡等 RWKV 就绪后按 R 出，不退回按存下的到期日排，
        // 所以 FSRS-7 的天数同样不是它回来的时间。
        expect(texts(4), 1, reason: 'RWKV 排队：天数不是它真正回来的时间，ready=$ready');
        await _unmount(tester);
      }
    });

    group('卡面查词', () {
      setUpAll(installFakeInAppWebViewPlatform);

      testWidgets('复习页：点卡面的字 → 查词弹窗；开着时空格 / 数字键不翻面不评分；'
          'Esc 关掉后焦点回到复习页', (WidgetTester tester) async {
        final SrsDbStore store = await _openStore(tester);
        await _addLapis(tester, store, '食べる');
        await _pumpPage(
          tester,
          store: store,
          apple: false,
          app: _LookupApp(),
          page: SrsReviewPage(deckId: store.defaultDeckId, deckName: 'Default'),
          overrides: <Override>[
            ...popupMiningTargetTestOverrides(),
            srsCardLookupSearchProvider.overrideWithValue(
              (String term, int max) async => DictionarySearchResult(
                searchTerm: term,
                entries: <DictionaryEntry>[
                  DictionaryEntry(word: term, reading: 'たべる', meaning: 'eat'),
                ],
              ),
            ),
          ],
        );
        final Finder question = find.byKey(
          const ValueKey<String>('srs-face-question'),
        );
        expect(question, findsOneWidget);
        final SrsCardLookupController lookup = tester
            .element(question)
            .getInheritedWidgetOfExactType<SrsCardLookupScope>()!
            .controller!;

        // 点「食」→ 查「食べる」（按真实字形盒找到「食」）。
        await tester.pump(const Duration(seconds: 2));
        final RenderParagraph para = tester.renderObject<RenderParagraph>(
          find.descendant(of: question, matching: find.byType(RichText)),
        );
        final int at = para.text
            .toPlainText(includeSemanticsLabels: false)
            .indexOf('食べる');
        expect(at, greaterThanOrEqualTo(0));
        await tester.tapAt(
          para.localToGlobal(
            para
                .getBoxesForSelection(
                  TextSelection(baseOffset: at, extentOffset: at + 1),
                )
                .first
                .toRect()
                .center,
          ),
        );
        await _settle(tester);
        await tester.pump(const Duration(seconds: 2));
        expect(lookup.debugQueries, <String>['食べる']);
        expect(lookup.isOpen, isTrue);

        // 弹窗开着：空格不显示答案，数字键不评分。
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
        await _settle(tester);
        expect(question, findsOneWidget, reason: '弹窗开着时不翻面');
        expect(lookup.isOpen, isTrue);

        // 弹窗里继续查 → 第二层。
        await lookup.pushNested('食', const Rect.fromLTWH(40, 200, 20, 20));
        await _settle(tester);
        await tester.pump(const Duration(seconds: 2));
        expect(lookup.debugVisibleDepth, 2);

        // Esc 逐层关；全关后焦点回复习页，空格照常显示答案。
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(lookup.debugVisibleDepth, 1);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settle(tester);
        expect(lookup.isOpen, isFalse);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await _settle(tester);
        expect(
          find.byKey(const ValueKey<String>('srs-face-answer')),
          findsOneWidget,
        );
        await tester.pump(const Duration(seconds: 2));
        await _unmount(tester);
      });
    });
  }
}

/// RWKV 排程的替身：只决定「现在能不能按 R 排队」。
class _FakeRwkv implements SrsRwkvScheduling {
  _FakeRwkv({required this.ready});

  @override
  final bool ready;

  @override
  Future<List<double>?> instantRetrievability(
    List<SrsRwkvCandidate> cards, {
    required int atMs,
  }) async => ready ? List<double>.filled(cards.length, 0) : null;

  @override
  Future<List<double>?> currentRetrievability(
    List<SrsRwkvCandidate> cards, {
    required int nowMs,
  }) async => ready ? List<double>.filled(cards.length, 0) : null;

  @override
  Future<List<List<double>>?> currentRetrievabilityAt(
    List<SrsRwkvCandidate> cards, {
    required List<int> atMs,
  }) async {
    final List<List<double>> out = <List<double>>[];
    for (final int at in atMs) {
      final List<double>? r = await currentRetrievability(cards, nowMs: at);
      if (r == null) return null;
      out.add(r);
    }
    return out;
  }

  @override
  Future<void> onAnswered(String cardId, SrsReviewLog log) async {}
  @override
  Future<void> onCardsPurged(List<String> cardIds) async {}
}

/// 记下播了哪些音频的假播放出口。[holdOpen] = 每段都「播不完」，直到 stop。
/// 整面 WebView 卡面的替身：像页面一样在这一面上屏后上报看得见的发音（[hidden] 当作被 CSS
/// 隐藏，不报）。
class _VisibleSubsetFace extends StatefulWidget {
  const _VisibleSubsetFace({
    required this.face,
    this.hidden = const <String>{},
    this.dropQuestionReport = false,
  });

  final SrsCardFace face;
  final Set<String> hidden;

  /// 问题面的上报永远不到（慢卡：外部脚本还没加载完用户就翻面，页面那次上报被换卡作废）。
  final bool dropQuestionReport;

  @override
  State<_VisibleSubsetFace> createState() => _VisibleSubsetFaceState();
}

class _VisibleSubsetFaceState extends State<_VisibleSubsetFace> {
  @override
  void initState() {
    super.initState();
    _report();
  }

  @override
  void didUpdateWidget(_VisibleSubsetFace old) {
    super.didUpdateWidget(old);
    if (old.face.cardId != widget.face.cardId ||
        old.face.showingAnswer != widget.face.showingAnswer) {
      _report();
    }
  }

  void _report() {
    final SrsCardFace face = widget.face;
    if (widget.dropQuestionReport && !face.showingAnswer) return;
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (!mounted) return;
      face.onVisibleSounds?.call(face.cardId, face.showingAnswer, <String>[
        for (final String n in srsCardSoundNames(face.bodyHtml))
          if (!widget.hidden.contains(n)) n,
      ]);
    });
  }

  @override
  Widget build(BuildContext context) => Text(
    widget.face.showingAnswer ? 'answer' : 'question',
    key: ValueKey<String>(
      widget.face.showingAnswer ? 'srs-face-answer' : 'srs-face-question',
    ),
  );
}

class _RecordingAudio implements SrsCardAudioOutput {
  _RecordingAudio({this.holdOpen = false});

  final bool holdOpen;
  final List<String> played = <String>[];
  final List<Completer<bool>> _open = <Completer<bool>>[];
  int stops = 0;

  /// 路径即文件名：[played] 记的仍是卡面上的音频名。
  @override
  Future<String?> resolve(String name) => Future<String?>.value(name);

  @override
  Future<bool> playToEnd(String name) {
    played.add(name);
    if (!holdOpen) return Future<bool>.value(true);
    final Completer<bool> c = Completer<bool>();
    _open.add(c);
    return c.future;
  }

  @override
  Future<void> stop() async {
    stops++;
    for (final Completer<bool> c in _open) {
      if (!c.isCompleted) c.complete(false);
    }
  }
}

/// 复习首页 Apple 布局（2026-11-24 用户拍板 Cupertino 方案 A）：按设计系统分派、页头平铺 +
/// 分节「⋯」、冲突提升、TipKit 提示、单环 / 柱图 / 热力图、分组牌组行（无彩色底、▶、
/// Apple 右键菜单 11 项）、焦点 + Enter。
void _appleHomeTests() {
  group('复习首页 Apple（方案 A）', () {
    Finder row(String id) => find.byKey(ValueKey<String>('srs-deck-$id'));
    Finder detail(String id) =>
        find.byKey(ValueKey<String>('srs-home-detail-$id'));

    testWidgets('按设计系统分派：Apple 走 apple 布局（圆体三色计数 / 单环 / 柱图），M3E 不变', (
      WidgetTester tester,
    ) async {
      final SrsDbStore store = await _openStore(tester);
      await _addLapis(tester, store, '食べる');
      await _pumpPage(
        tester,
        store: store,
        apple: true,
        page: const SrsDeckListPage(),
        size: const Size(1100, 1600),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(SrsAppleCountTriple), findsWidgets);
      expect(find.byType(SrsDeckCountCells), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('srs-home-today')),
          matching: find.byType(AppleSrsRing),
        ),
        findsOneWidget,
        reason: '今日卡是单环（拍板点 9）',
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('srs-home-today-recent')),
          matching: find.byType(AppleBarChart),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('srs-home-deck-card')),
        findsNothing,
        reason: 'Apple 不借 M3E 的卡',
      );
      await _unmount(tester);

      await _pumpPage(
        tester,
        store: store,
        apple: false,
        page: const SrsDeckListPage(),
        size: const Size(1100, 1600),
      );
      expect(find.byType(SrsAppleCountTriple), findsNothing);
      expect(find.byType(SrsDeckCountCells), findsWidgets);
      expect(find.byType(AppleSrsRing), findsNothing);
      await _unmount(tester);
    });

    testWidgets('页头：平铺 ＋ / 🔍 / ⋯，⋯ 分「牌组 / 同步 / 数据」三节且项齐全；有冲突时冲突带红点提到栏上', (
      WidgetTester tester,
    ) async {
      final SrsDbStore store = await _openStore(tester);
      await _pumpPage(
        tester,
        store: store,
        apple: true,
        page: const SrsDeckListPage(),
        overrides: <Override>[
          srsConflictCountProvider.overrideWith((Ref ref) async => 0),
        ],
      );
      for (final String key in <String>[
        'srs_add_note',
        'srs_browse',
        'srs_home_more',
      ]) {
        expect(find.byKey(ValueKey<String>(key)), findsWidgets, reason: key);
      }
      expect(
        find.byKey(const ValueKey<String>('srs_conflicts')),
        findsNothing,
        reason: '没有冲突时冲突入口只在 ⋯「同步」节里',
      );
      expect(
        find.byKey(const ValueKey<String>('srs_new_deck')),
        findsNothing,
        reason: '分节菜单不平铺',
      );
      await tester.tap(find.byKey(const ValueKey<String>('srs_home_more')));
      await _settle(tester);
      for (final String key in <String>[
        'srs_new_deck',
        'srs_import',
        'srs_sync_now',
        'srs_conflicts_menu',
        'srs_timeline',
        'srs_export_apkg',
        'srs_note_types',
        'srs_media_check',
      ]) {
        expect(find.byKey(ValueKey<String>(key)), findsOneWidget, reason: key);
      }
      // 节标题是库的 GlassMenuLabel，西文一律大写。
      for (final String section in <String>[
        t.srs_home_menu_sync,
        t.srs_home_menu_data,
      ]) {
        expect(
          find.descendant(
            of: find.byType(GlassMenuLabel),
            matching: find.text(section.toUpperCase()),
          ),
          findsOneWidget,
          reason: section,
        );
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      await _unmount(tester);

      await _pumpPage(
        tester,
        store: store,
        apple: true,
        page: const SrsDeckListPage(),
        overrides: <Override>[
          srsConflictCountProvider.overrideWith((Ref ref) async => 2),
        ],
      );
      final Finder conflicts = find.byKey(
        const ValueKey<String>('srs_conflicts'),
      );
      expect(conflicts, findsWidgets, reason: '有冲突时提到栏上');
      expect(tester.widget<FushiIconButton>(conflicts.first).badge, isTrue);
      await _unmount(tester);
    });

    testWidgets('「每日上限」提示是 TipKit 式：没有关闭钮，只有两个选项', (WidgetTester tester) async {
      final SrsDbStore store = await _openStore(tester);
      await _pumpPage(
        tester,
        store: store,
        apple: true,
        page: const SrsDeckListPage(),
        overrides: <Override>[
          srsLimitUnitLegacyCountProvider.overrideWith((Ref ref) async => 1),
        ],
      );
      final Finder notice = find.byKey(
        const ValueKey<String>('srs-limit-unit-notice'),
      );
      expect(notice, findsOneWidget);
      expect(
        find.descendant(of: notice, matching: find.byIcon(FushiIcons.close)),
        findsNothing,
        reason: '必须选一个选项才算处理完',
      );
      // 库的 TipKit 内联提示（GlassTip.inline）：两个胶囊动作，没有关闭钮。
      expect(
        find.descendant(of: notice, matching: find.byType(GlassTip)),
        findsOneWidget,
      );
      for (final String label in <String>[
        t.srs_limit_unit_notice_keep_cards,
        t.srs_limit_unit_notice_accept,
      ]) {
        expect(
          find.descendant(of: notice, matching: find.text(label)),
          findsOneWidget,
        );
      }
      await _unmount(tester);
    });

    testWidgets('牌组行：背景中性、行尾 ▶、右键出 Apple 菜单（11 项同序，删除在最后）；焦点 + Enter 选中', (
      WidgetTester tester,
    ) async {
      final SrsDbStore store = await _openStore(tester);
      final (String a, String b) = (await tester.runAsync(() async {
        final String a = await store.createDeck('Alpha');
        final String b = await store.createDeck('Beta');
        await store.createDeck('Gamma');
        return (a, b);
      }))!;
      await _addLapis(tester, store, '食べる');
      final String def = store.defaultDeckId;
      await _pumpPage(
        tester,
        store: store,
        apple: true,
        page: const SrsDeckListPage(),
        size: const Size(1100, 1600),
      );
      expect(tester.takeException(), isNull);
      final Color neutral = appleColorsOf(
        tester.element(find.byType(SrsDeckListPage)),
      ).secondaryGroupedBackground;
      expect(
        find.descendant(
          of: row(b),
          matching: find.byWidgetPredicate(
            (Widget w) => w is GlassContainer && w.color == neutral,
          ),
        ),
        findsOneWidget,
        reason: '行底是分组面中性色，牌组色只在小图标上',
      );
      expect(
        find.descendant(
          of: row(def),
          matching: find.byKey(ValueKey<String>('srs-deck-review-$def')),
        ),
        findsOneWidget,
      );

      await tester.tap(
        find.descendant(of: row(b), matching: find.text('Beta')),
        buttons: kSecondaryButton,
      );
      await _settle(tester);
      final List<String> labels = <String>[
        t.srs_custom_study_title,
        t.srs_deck_browse_cards,
        t.srs_deck_new_child,
        t.srs_deck_rename,
        t.srs_deck_move,
        t.srs_deck_move_up,
        t.srs_deck_move_down,
        t.srs_deck_settings,
        t.srs_word_audio_backfill_title,
        t.srs_deck_export,
        t.srs_deck_delete,
      ];
      double? lastTop;
      for (final String label in labels) {
        final Finder item = find.text(label).last;
        expect(item, findsOneWidget, reason: label);
        final double top = tester.getTopLeft(item).dy;
        if (lastTop != null) {
          expect(top, greaterThan(lastTop), reason: '$label 排在上一项之后');
        }
        lastTop = top;
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);

      // 焦点驱动：行的焦点目标（FushiAppleRow）+ Enter = 点行（宽屏 = 选中）。
      final Element rowEl = tester.element(
        find
            .ancestor(
              of: find.descendant(of: row(a), matching: find.text('Alpha')),
              matching: find.byType(FushiAppleRow),
            )
            .first,
      );
      final FocusNode node = FocusManager.instance.rootScope.descendants
          .lastWhere((FocusNode n) {
            bool inside = false;
            n.context?.visitAncestorElements((Element e) {
              if (identical(e, rowEl)) {
                inside = true;
                return false;
              }
              return true;
            });
            return inside && n.canRequestFocus;
          });
      node.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(detail(a), findsOneWidget, reason: 'Enter 选中 Alpha');
      expect(find.byType(SrsReviewPage), findsNothing);
      await _unmount(tester);
    });

    testWidgets('热力图：点一格写出「日期 · N 次」', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(400, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const int today = 20000;
      await tester.pumpWidget(
        withShortcutScope(
          MaterialApp(
            theme: buildFushiThemeData(
              scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
              textTheme: Typography.material2021().black,
              glass: FushiGlassMaterial.off,
              glassDesign: true,
            ),
            home: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 200,
                child: AppleSrsHeatmap(
                  countsByDay: const <int, int>{today: 5},
                  today: today,
                  weeks: 4,
                  dateOf: srsDayToDate,
                  dayLabel: (int day) => 'D$day',
                  monthLabel: (int day) => 'M',
                  countLabel: (int n) => '$n reviews',
                  lessLabel: 'Less',
                  moreLabel: 'More',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final Finder callout = find.byKey(
        const ValueKey<String>('apple-srs-heatmap-callout'),
      );
      expect(callout, findsNothing);
      // 宽 200、4 周：格 14、间距 4；月份行 16 高。今天在最后一列、按星期几排行。
      final int todayRow = srsDayToDate(today).weekday % 7;
      final Offset origin = tester.getTopLeft(find.byType(AppleSrsHeatmap));
      await tester.tapAt(origin + Offset(3 * 18 + 7, 16 + todayRow * 18 + 7));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(callout).data, 'D$today · 5 reviews');
    });

    test('牌组图标色按 id 稳定映射到 8 色板', () {
      final int i = appleSrsDeckColorIndex('deck-abc', 8);
      expect(appleSrsDeckColorIndex('deck-abc', 8), i);
      expect(i, inInclusiveRange(0, 7));
    });
  });
}

/// [_LookupApp] 覆写的 [ThemeNotifier] 成员。
class _LookupAppTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}
