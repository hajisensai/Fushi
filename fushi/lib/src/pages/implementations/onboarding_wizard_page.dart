import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show ByteData, rootBundle;
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/src/pages/implementations/browser_extension_page.dart';
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_dialog_page.dart';
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi/src/pages/implementations/shortcut_settings_page.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/anki/anki_config_controls.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/anki/ankiconnect_addon_installer.dart';
import 'package:fushi/src/media/audiobook/book_import_dialog.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/module_registry.dart'
    show hasAnyNavigationModule;
import 'package:fushi/src/onboarding/onboarding_sample_text.dart';
import 'package:fushi/src/onboarding/onboarding_steps.dart';
import 'package:fushi/src/onboarding/onboarding_system_permissions.dart';
import 'package:fushi/src/onboarding/online_services_onboarding_view.dart';
import 'package:fushi/src/onboarding/recommended_pack_tutorial_state.dart';
import 'package:fushi/src/onboarding/recommended_pack.dart';
import 'package:fushi/src/onboarding/recommended_pack_import.dart'
    show importRecommendedPackFile;
import 'package:fushi/src/onboarding/recommended_pack_download_controller.dart';
import 'package:fushi/src/settings/settings_actions.dart'
    show buildLanguageSelector, buildBrightnessSelector;
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_detail_page.dart';
import 'package:fushi/src/settings/shell_style_preview.dart'
    show ShellLayoutChoiceCards, shellPreviewCoversOf;
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show ShellContentLayout, shellRedesignActive;
import 'package:fushi/src/settings/settings_schema_card_creation.dart';
import 'package:fushi/src/settings/settings_schema_services.dart';
import 'package:fushi/src/settings/settings_schema_lookup.dart'
    show showAudioSourcesManagerDialog;
import 'package:fushi/src/shortcuts/input_binding.dart'
    show InputBinding, ShortcutBindingSet;
import 'package:fushi/src/shortcuts/shortcut_action.dart' show ShortcutAction;
import 'package:fushi/src/shortcuts/visual/key_cap_widget.dart';
import 'package:fushi/src/srs/srs_providers.dart' show srsStoreProvider;
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart'
    show buildSyncBackupDestination, buildInterconnectDestination;
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_color_roles.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/web_browser/web_module_capabilities.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    hide FushiSpringCurve;
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/official_links.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi_anki/fushi_anki.dart'
    show AnkiDeck, AnkiNoteType, AnkiSettings;
import 'package:fushi_audio/fushi_audio.dart'
    show AudiobookRepository, SrtBookRepository;
import 'package:fushi_dictionary/fushi_dictionary.dart' show Dictionary;
import 'package:fushi_engine/srs/srs_canonical_ids.dart'
    show srsCanonicalIdIn, srsCanonicalIdMap, srsStoreCanonicalIds;
import 'package:fushi_engine/srs/srs_db_store.dart' show SrsDbStore;
import 'package:url_launcher/url_launcher.dart';

/// Anki 生态外链（Anki 步骤「先把 Anki 装起来」的出口；AnkiConnect 插件不走
/// 外链——内置包一键解压进 `addons21/`，见 [installAnkiConnectAddon]）。
const String kAnkiDesktopDownloadUrl = 'https://apps.ankiweb.net/';
const String kAnkiDroidDownloadUrl =
    'https://play.google.com/store/apps/details?id=com.ichi2.anki';

/// 「在 Anki 里开启 FSRS」教程的三步。
///
/// Anki 自 23.10 起内置 FSRS，但排程默认仍是三十多年前的 SM-2：开关必须用户自己
/// 在 Anki 的牌组选项里打开一次，应用侧代劳不了——AnkiConnect 没有 FSRS 开关
/// API，绕过它直接改 collection config 会在 Anki 版本之间碎掉。所以引导把步骤整段
/// 写在这里，而不是甩一条外链让用户自己找。
///
/// 第一步的入口桌面与移动端不同（牌组齿轮菜单 vs 长按牌组），其余两步各端一致。
List<OnboardingTutorialItem> ankiFsrsTutorialSteps({required bool mobile}) =>
    <OnboardingTutorialItem>[
      OnboardingTutorialItem(
        icon: FushiIcons.settingsGear,
        title: t.onboarding_anki_fsrs_step_options_title,
        description: mobile
            ? t.onboarding_anki_fsrs_step_options_mobile_desc
            : t.onboarding_anki_fsrs_step_options_desktop_desc,
      ),
      OnboardingTutorialItem(
        icon: FushiIcons.check,
        title: t.onboarding_anki_fsrs_step_toggle_title,
        description: t.onboarding_anki_fsrs_step_toggle_desc,
      ),
      OnboardingTutorialItem(
        icon: FushiIcons.statistics,
        title: t.onboarding_anki_fsrs_step_optimize_title,
        description: t.onboarding_anki_fsrs_step_optimize_desc,
      ),
    ];

/// 「Fushi 内置复习」介绍步骤的要点（复习模块开着时才进向导序列）。
List<OnboardingTutorialItem> srsOnboardingTutorialItems() =>
    <OnboardingTutorialItem>[
      OnboardingTutorialItem(
        icon: FushiIcons.statistics,
        title: t.onboarding_srs_rwkv_title,
        description: t.onboarding_srs_rwkv_desc,
      ),
      OnboardingTutorialItem(
        icon: FushiIcons.collection,
        title: t.onboarding_srs_builtin_title,
        description: t.onboarding_srs_builtin_desc,
      ),
      OnboardingTutorialItem(
        icon: FushiIcons.ankiCard,
        title: t.onboarding_srs_mining_title,
        description: t.onboarding_srs_mining_desc,
      ),
      OnboardingTutorialItem(
        icon: FushiIcons.sync,
        title: t.onboarding_srs_sync_title,
        description: t.onboarding_srs_sync_desc,
      ),
    ];

/// 完成页「下一步」（复习方式选了 Fushi 复习时）：在哪复习、已有 Anki 牌组怎么导入。
List<OnboardingTutorialItem> fushiReviewFinishNextSteps() =>
    <OnboardingTutorialItem>[
      OnboardingTutorialItem(
        icon: FushiIcons.repeat,
        title: t.onboarding_finish_review_title,
        description: t.onboarding_finish_review_desc,
      ),
      OnboardingTutorialItem(
        icon: FushiIcons.importFile,
        title: t.onboarding_finish_import_title,
        description: t.onboarding_finish_import_desc,
      ),
    ];

/// 步骤内容区最大宽度：桌面宽窗口下正文行长过长会难读，卡片也会被拉成长条。
const double _kOnboardingContentMaxWidth = 720;

/// 「跳过新手引导」确认键的强制等待（用户 2026-10-21：跳过前二次确认并强制三秒）。
const Duration kOnboardingSkipConfirmDelay = Duration(seconds: 3);

/// 功能选择页在多宽以上排两列。
const double _kOnboardingTwoColumnMinWidth = 560;

/// 新手引导向导：首次启动（`onboarding_completed == false`）由 [HomePage] 首帧
/// 弹出，之后可从「设置 → 系统」重新打开。
///
/// 步骤序列由纯函数 [onboardingStepSequence] 生成：欢迎（界面语言/主题）→ 功能
/// 选择（库页模块显隐 + 要配置的能力）→ 资源准备（推荐包 / 自备资源可独立多选）→
/// 按勾选出现的配置步骤（含字体）→ 功能操作教程（点击查词 + 平台支持时的全局
/// 查词 + Anki 真正就绪后的第一张卡片）→ 完成。
/// 配置步骤只做说明 + 跳转到**既有**配置入口（推荐包走备份导入共享编排
/// [importRecommendedPackFile]；Anki/备份/互联推各自设置详情页），不复制配置
/// UI——配置能力的单一真相源仍在各自页面。向导的持久化副作用只有两个：离开功能
/// 选择步骤时写 `module_*_enabled` 显隐偏好；完成/跳过时把 `onboarding_completed`
/// 置回 true。
///
/// 页面骨架：页头下方一条分段进度条（[OnboardingProgressBar]）；每步以左对齐的
/// [OnboardingStepHero]（图标 + 标题 + 一句话）开头；动作走 [OnboardingActionList]
/// ——必做/推荐的动作直接摊开，可选动作收进「其他方式」折叠组，避免一屏五个入口。
class OnboardingWizardPage extends BasePage {
  const OnboardingWizardPage({
    this.tutorialOnly = false,
    this.systemPermissions,
    super.key,
  });

  final bool tutorialOnly;

  /// 「系统权限」一步的查询 / 申请端口。null = 按平台取（Android 用
  /// [AppOnboardingSystemPermissions]，其它平台没有这一步）；测试注入假实现时
  /// 任何平台都出这一步。
  final OnboardingSystemPermissions? systemPermissions;

  @override
  BasePageState<OnboardingWizardPage> createState() =>
      _OnboardingWizardPageState();
}

class _OnboardingWizardPageState extends BasePageState<OnboardingWizardPage>
    with SettingsContextHost<OnboardingWizardPage> {
  /// 已勾选的功能。模块项在 initState 从当前偏好播种（重开向导时反映现状）；
  /// 能力项默认勾推荐包 + 制卡与复习 + 字体（查词→制卡是本应用的最大公约数，
  /// 字体是几乎所有人都会碰的一步；备份/互联按需自选）。
  final Set<OnboardingFeature> _selected = Set<OnboardingFeature>.of(
    kOnboardingDefaultCapabilities,
  );

  int _stepIndex = 0;

  /// 欢迎步「用 Fushi 做什么」的当前选择（初值见 initState）。只改写 [_selected] 里
  /// 学外语那几项，作为功能方格的预设；模块开关仍在离开功能选择步骤时统一写入。
  OnboardingUsagePurpose _usagePurpose =
      OnboardingUsagePurpose.languageLearning;

  /// 「复习方式」的当前选择（初值见 initState：用户此刻的真实状态，全新安装 = Fushi
  /// 复习）。点选即写偏好（[applyOnboardingReviewMethod]），跳过向导也不丢。
  OnboardingReviewMethod _reviewMethod = kOnboardingDefaultReviewMethod;

  /// 「改用 Anki…」折叠的展开态。当前已是 Anki（老用户从设置重开向导）时初始展开，
  /// 否则用户看不到自己现在选中的是哪一项。
  bool _ankiOptionExpanded = false;

  /// 最近一次换步的方向：决定共享轴转场往哪边滑（[OnboardingStepSwitcher]）。
  bool _navigatingForward = true;

  /// 当前步骤正文下方是否还有没滚到的内容（反馈 VtbEJzUEYL：功能步「接下来
  /// 配置」一节在视口外，用户看不到就直接按了下一步）。为真时底栏主按钮变成
  /// 「往下看」，按一下先把正文往下翻一屏，滚到底才恢复「下一步」。
  bool _stepHasMoreBelow = false;

  /// 当前步骤正文的滚动体（随滚动通知更新，换步清空）。
  ScrollableState? _stepScrollable;
  final OnboardingTutorialProgress _tutorialProgress =
      OnboardingTutorialProgress();
  bool _completing = false;

  // ── 推荐包下载 ────────────────────────────────────────────────────
  /// 下载任务的所有权在 [AppModel] 上的 controller 里，本页只是它的一个视图：
  /// 走下一步、关掉向导都不再取消下载（BUG-2097）。来源同样不给用户选——清单里
  /// 挂着 GitHub Release 分片、官网 CF 同名分片和 Drive 整包镜像，下载器按实测
  /// 吞吐自己派活（见 `SourceSpeedLedger`）。
  RecommendedPackDownloadController get _packController =>
      appModelNoUpdate.recommendedPackDownloadController;

  /// BUG-2107：本地包「选择文件」的重入守卫。设置页那条导入本来就有
  /// （`_BackupImportWidget._isImporting`），引导这条漏了 —— 连点两次会撞
  /// file_picker 的 `already_active`，而异常在 `unawaited(...)` 里静默漂走。
  ///
  /// 选文件**不归 controller 管**：controller 持有的是那条跨页存活的下载任务
  /// （BUG-2097），而选文件是本页当场发起、当场结束的一次交互。
  bool _packPicking = false;

  /// 选文件路径的可见失败原因（**已组好的整句用户文案**）。
  ///
  /// 与下载失败分开存：controller 的 `error` 存的是裸消息、显示时才套
  /// `onboarding_pack_download_failed` 模板；选文件失败是另一条路径、另一套文案
  /// （BUG-2107），套那个模板会把「没拿到路径」说成「下载失败」。
  String? _packPickError;

  // 扩展安装引导要「浏览器」模块在本平台存在（[ModuleId.availableOn]）且本平台有
  // 扩展安装引导（[browserExtensionInstallAvailableOn]：桌面与安卓有，iOS 没有）。
  bool get _browserExtensionAvailable =>
      _moduleAvailable(ModuleId.web) &&
      browserExtensionInstallAvailableOn(defaultTargetPlatform);

  /// 当前真正有应用外查词入口的平台。桌面以 [GlobalLookupController.isSupported]
  /// 为准（Windows / macOS / 装了 `fushi_lookup_card` 的 Linux X11，系统级热键）；
  /// Android 用系统文本选择菜单 / 分享入口。其它平台（如 Wayland 会话的 Linux）
  /// 不能因为都叫 desktop/mobile 就展示错误教程。
  bool get _globalLookupAvailable =>
      Platform.isAndroid || GlobalLookupController.isSupported;

  /// 「连接成功」与「能创建第一张卡」不是一回事：还必须从本次拉回的真实列表中
  /// 选中了仍存在的牌组和笔记类型。旧持久化 id 即使非 null，也可能已在 Anki 中
  /// 被删除，不能据此放行教程。
  bool get _ankiReadyForFirstCard {
    final AnkiUiState anki = ref.read(ankiViewModelProvider);
    return onboardingAnkiSelectionReady(
      connectionVerified: _ankiConnectionVerified,
      selectedDeckId: anki.settings.selectedDeckId,
      selectedNoteTypeId: anki.settings.selectedNoteTypeId,
      availableDeckIds: anki.availableDecks.map((AnkiDeck deck) => deck.id),
      availableNoteTypeIds: anki.availableNoteTypes.map(
        (AnkiNoteType noteType) => noteType.id,
      ),
    );
  }

  List<OnboardingStepId> get _steps => widget.tutorialOnly
      ? onboardingTutorialStepSequence(
          globalLookupAvailable: _globalLookupAvailable,
        )
      : onboardingStepSequence(
          selected: _selected,
          browserExtensionAvailable: _browserExtensionAvailable,
          globalLookupAvailable: _globalLookupAvailable,
          ankiReady: _ankiReadyForFirstCard,
          reviewMethod: _reviewMethod,
          // 只在没有「复习方式」一步（制卡没勾）时用得上：模块开着就出介绍步骤。
          // 只看媒体时复习模块会在离开功能步时被关掉，介绍步骤也不该出。
          srsEnabled:
              onboardingSrsModuleOverride(
                purpose: _usagePurpose,
                selected: _selected,
              ) ??
              appModelNoUpdate.moduleVisibility.isEnabled(ModuleId.srs),
          systemPermissionsAvailable: _systemPermissions != null,
        );

  // ── 系统权限（仅 Android） ─────────────────────────────────────────
  late final OnboardingSystemPermissions? _systemPermissions =
      widget.systemPermissions ??
      (Platform.isAndroid
          ? AppOnboardingSystemPermissions(
              updateFeed: ref.read(appUpdatesProvider).feed,
              permissionService: appModelNoUpdate.platformServices.permission,
            )
          : null);

  /// 各权限的最近一次查询结果；没查过的不在表里（行显示为未开启、可点）。
  final Map<OnboardingSystemPermission, bool> _permissionGranted =
      <OnboardingSystemPermission, bool>{};

  /// 悬浮窗 / 所有文件访问是跳系统设置页授权的：申请调用早于用户做完决定返回，
  /// 只能等回到应用时再查一遍。
  AppLifecycleListener? _permissionResumeListener;

  Future<void> _refreshPermissions() async {
    final OnboardingSystemPermissions? ops = _systemPermissions;
    if (ops == null) return;
    for (final OnboardingSystemPermission p
        in OnboardingSystemPermission.values) {
      final bool granted = await ops.isGranted(p);
      if (!mounted) return;
      setState(() => _permissionGranted[p] = granted);
    }
  }

  /// 正在申请（系统弹窗 / 设置页还没返回）的权限：这些行置灰不可点。
  /// permission_handler 同一时刻只允许一个在途申请，连点会抛 PlatformException。
  final Set<OnboardingSystemPermission> _permissionRequesting =
      <OnboardingSystemPermission>{};

  Future<void> _requestPermission(OnboardingSystemPermission permission) async {
    final OnboardingSystemPermissions? ops = _systemPermissions;
    if (ops == null) return;
    if (!_permissionRequesting.add(permission)) return;
    if (mounted) setState(() {});
    try {
      await ops.request(permission);
    } catch (e, stack) {
      // 申请失败（平台拒绝 / 已有在途申请等）不打断向导，留痕后按真实状态刷新。
      ErrorLogService.instance.log('onboarding.requestPermission', e, stack);
    } finally {
      _permissionRequesting.remove(permission);
      if (mounted) setState(() {});
    }
    try {
      await _refreshPermissions();
    } catch (e, stack) {
      ErrorLogService.instance.log('onboarding.refreshPermissions', e, stack);
    }
  }

  /// 本平台上这个模块**是否存在**（与用户意愿无关）。平台判据只认
  /// [ModuleId.availableOn] 这一处，向导不再自己写 `Platform.isWindows`。
  bool _moduleAvailable(ModuleId module) => module.availableOn(
    isWindows: Platform.isWindows,
    isDesktop: DesktopLookupService.isDesktop,
    isIOS: Platform.isIOS,
    isAndroid: Platform.isAndroid,
  );

  @override
  void initState() {
    super.initState();
    if (widget.tutorialOnly) return;
    if (_systemPermissions != null) {
      _permissionResumeListener = AppLifecycleListener(
        onResume: () => unawaited(_refreshPermissions()),
      );
      unawaited(_refreshPermissions());
    }
    // 模块方格的初值 = 用户此刻的意愿（pref 真值，缺省全开）。遍历
    // [ModuleId.values] 而不是逐个 if：此前这里只覆盖 5 个模块，下载/查词等根本
    // 没被读也没被写，用户在引导里「只留阅读」压根做不到。
    for (final ModuleId module in ModuleId.values) {
      if (!_moduleAvailable(module)) continue;
      final OnboardingFeature? feature = onboardingFeatureOfModule(module);
      if (feature == null) continue;
      if (appModelNoUpdate.prefsRepo.moduleEnabled(module)) {
        _selected.add(feature);
      }
    }
    _usagePurpose = onboardingUsagePurposeOf(
      lookupModuleEnabled: appModelNoUpdate.prefsRepo.moduleEnabled(
        ModuleId.lookup,
      ),
      cardCreationModuleEnabled: appModelNoUpdate.prefsRepo.moduleEnabled(
        ModuleId.cardCreation,
      ),
    );
    // 重开向导时上次选的是只看媒体：默认勾上的推荐包 / 制卡与复习也一并取消。
    if (_usagePurpose == OnboardingUsagePurpose.mediaOnly) {
      _replaceSelection(
        onboardingSelectionForPurpose(_usagePurpose, _selected),
      );
    }
    // 包目录进场收尾（删已导入的残包、搬旧命名的半截文件、按磁盘对齐阶段）。
    // 下载正在跑时 controller 整体跳过——那些都是在动同一批文件。
    unawaited(_packController.prepareDiskState());
  }

  @override
  void dispose() {
    _permissionResumeListener?.dispose();
    super.dispose();
  }

  // dispose 里**没有**取消下载：BUG-2097 的根因就是这里曾经有一句
  // `_packCancelToken?.cancel()`，于是走完向导 = 9.5 GB 的下载被静默掐断。
  // 进度/取消/导入现在都由 [RecommendedPackDownloadController] 持有。

  /// 上一次 [_applyModuleSelection] 的在途写入。向导是 fullscreenDialog、完全盖住
  /// HomePage，所以模块开关在向导期间怎么改都不会被看见；**唯独关掉向导的那一刻**
  /// 必须等写入落地——否则 pop 先发生、写入后到，用户会先看到旧的整排底栏 tab
  /// 闪一下再被收掉（「关光只留阅读」这条路径最短：功能页取消勾选 → 下一步就是
  /// 完成）。
  Future<void>? _moduleSelectionWrite;

  Future<void> _complete({bool finished = false}) async {
    if (_completing) return;
    _completing = true;
    try {
      // 先等模块勾选落盘再 pop，理由见 [_moduleSelectionWrite]。
      await _moduleSelectionWrite;
      if (_tutorialProgress.shouldMarkCompleted(
        steps: _steps,
        finished: finished,
      )) {
        await RecommendedPackTutorialState(
          appModelNoUpdate.appDirectory,
        ).markCompleted();
      }
      if (!widget.tutorialOnly) {
        await appModelNoUpdate.prefsRepo.setOnboardingCompleted(value: true);
        // 只有走完才收首页的引导卡；跳过照旧留着它当回来的入口。
        if (finished) {
          await appModelNoUpdate.prefsRepo.setOnboardingFinished(value: true);
        }
      }
    } finally {
      _completing = false;
    }
    if (!mounted) return;
    // 直接 pop：本页的 PopScope 拦的是「没确认就离开」，这里已经确认过了。
    final NavigatorState navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.pop();
  }

  /// 跳过之前的二次确认（用户反馈：手滑点了「暂时跳过」就再也找不到引导）。
  /// 确认键强制倒计时 [kOnboardingSkipConfirmDelay]，倒计时内只能取消。
  bool _confirmingSkip = false;

  ///
  /// 只看查词教程（[OnboardingWizardPage.tutorialOnly]，导入推荐包后打开）时
  /// 不弹：那不是「新手引导」，跳过它也丢不了任何配置入口，原本就是直接退出。
  Future<void> _confirmSkip() async {
    if (_confirmingSkip || _completing) return;
    if (widget.tutorialOnly) {
      await _complete();
      return;
    }
    _confirmingSkip = true;
    try {
      final bool skip = await showFushiConfirmDialog(
        context: context,
        title: t.onboarding_skip_confirm_title,
        message: t.onboarding_skip_confirm_desc,
        confirmLabel: t.onboarding_skip_confirm_action,
        icon: FushiIcons.flag,
        confirmDelay: kOnboardingSkipConfirmDelay,
      );
      if (skip && mounted) await _complete();
    } finally {
      _confirmingSkip = false;
    }
  }

  /// 离开功能选择步骤时，把模块勾选写进 `module_*_enabled` 偏好（只写有变化的）。
  ///
  /// 平台上不提供勾选的模块**不写**，保留用户意愿：它的方格根本没渲染，
  /// `_selected` 里恒为未勾选，照写会被误当成「用户把它关了」。
  Future<void> _applyModuleSelection() async {
    for (final ModuleId module in ModuleId.values) {
      if (!_moduleAvailable(module)) continue;
      final OnboardingFeature? feature = onboardingFeatureOfModule(module);
      // 向导不提供勾选的模块（首页）不写，保留用户在设置里的选择。
      if (feature == null) continue;
      final bool wanted = _selected.contains(feature);
      if (appModel.prefsRepo.moduleEnabled(module) == wanted) continue;
      await appModel.setModuleEnabled(module, wanted);
    }
    // 复习模块没有方格：只看媒体（且没手动勾回制卡）时在这里关掉；其余情况交给
    // 「复习方式」一步。
    final bool? srsWanted = onboardingSrsModuleOverride(
      purpose: _usagePurpose,
      selected: _selected,
    );
    if (srsWanted != null &&
        appModel.prefsRepo.moduleEnabled(ModuleId.srs) != srsWanted) {
      await appModel.setModuleEnabled(ModuleId.srs, srsWanted);
    }
    // 「至少保留一个导航模块」：用户之前在设置里关了首页、这里又把库页全取消，
    // 打开 app 就只剩设置。此时把首页开回来兜底（见 [isLastNavigationModule]）。
    if (!hasAnyNavigationModule(appModel.moduleVisibility)) {
      await appModel.setModuleEnabled(ModuleId.home, true);
    }
  }

  void _goNext() => unawaited(_goNextAsync());

  /// BUG-2380：离开 Anki 那一步之前先判一次「这套配置真能制出卡吗」，判不过就地
  /// 劝建并选用 Lapis。放在推进**之前**而不是之后——用户按下一步的那一刻还看得见
  /// Anki 这一页的上下文，翻页之后再弹就成了没头没尾的打断。
  ///
  /// 弹窗不拦路：用户选「保持当前设置」照样进下一步（引导本来就可跳过，这里不该
  /// 变成硬门）。但建成了的话 `_steps` 会因为 Anki 变 ready 而多出一步，所以 await
  /// 之后必须重新取一次序列，不能沿用进函数时那份。
  Future<void> _goNextAsync() async {
    if (_revealMoreOfStep()) return;
    if (_steps[_stepIndex] == OnboardingStepId.anki) {
      await promptCreateLapisIfCannotMine(
        context: context,
        viewModel: ref.read(ankiViewModelProvider.notifier),
      );
      if (!mounted) return;
      // 引导里那颗开关此刻才写进设置：用户看着它（默认开）按了下一步，才算
      // 显式选择；整步跳过的不写（`AnkiSettings.autoRepositionEnabled` 默认关，
      // 不能是升级送的）。
      await ref
          .read(ankiViewModelProvider.notifier)
          .setAutoRepositionEnabled(_autoReposition);
      if (!mounted) return;
    }
    if (_steps[_stepIndex] == OnboardingStepId.reviewMethod) {
      // 照着默认（Fushi 复习）直接按下一步也是显式选择：初值进页时不写，这里补写。
      await _applyReviewMethod(_reviewMethod);
      if (!mounted) return;
    }
    final List<OnboardingStepId> steps = _steps;
    if (steps[_stepIndex] == OnboardingStepId.features) {
      // 不阻塞翻页（写 11 个 pref 要走 DB），但把 future 留给 [_complete] 等。
      _moduleSelectionWrite = _applyModuleSelection();
      unawaited(_moduleSelectionWrite);
    }
    if (_stepIndex >= steps.length - 1) {
      unawaited(_complete(finished: true));
      return;
    }
    _tutorialProgress.completeStep(steps[_stepIndex]);
    setState(() {
      _navigatingForward = true;
      _stepIndex += 1;
      _resetStepScroll();
    });
  }

  void _goBack() {
    if (_stepIndex == 0) return;
    setState(() {
      _navigatingForward = false;
      _stepIndex -= 1;
      _resetStepScroll();
    });
  }

  void _resetStepScroll() {
    _stepHasMoreBelow = false;
    _stepScrollable = null;
  }

  /// 正文下方还有没看到的内容时，把它往下翻约一屏并返回 true（这一下不换步）。
  bool _revealMoreOfStep() {
    final ScrollableState? scrollable = _stepScrollable;
    if (!_stepHasMoreBelow || scrollable == null || !scrollable.mounted) {
      return false;
    }
    final ScrollPosition position = scrollable.position;
    if (!position.hasContentDimensions || !position.hasViewportDimension) {
      return false;
    }
    final double target = math.min(
      position.maxScrollExtent,
      position.pixels + position.viewportDimension * 0.8,
    );
    if (target <= position.pixels) return false;
    // 与步骤切换同一条 spatial 弹簧；墨水屏 / 减弱动态效果下时长归零，直接跳。
    final FushiSpringSpec spatial = context.fushiMotion.spatialDefault;
    if (spatial.duration == Duration.zero) {
      position.jumpTo(target);
    } else {
      unawaited(
        position.animateTo(
          target,
          duration: spatial.duration,
          curve: spatial.curve,
        ),
      );
    }
    return true;
  }

  /// 收当前步骤正文（深度 0 的竖向滚动体）的滚动 / 尺寸通知，维护
  /// [_stepHasMoreBelow]。[owner] 是发出通知的那一步：换步转场期间旧步骤还在树
  /// 里，它的通知不能改写新步骤的状态。
  bool _onStepScrollNotification(
    OnboardingStepId owner,
    Notification notification,
  ) {
    final ScrollMetrics metrics;
    final BuildContext? source;
    final int depth;
    if (notification is ScrollNotification) {
      metrics = notification.metrics;
      source = notification.context;
      depth = notification.depth;
    } else if (notification is ScrollMetricsNotification) {
      metrics = notification.metrics;
      source = notification.context;
      depth = notification.depth;
    } else {
      return false;
    }
    if (depth != 0 || metrics.axis != Axis.vertical) return false;
    if (owner != _steps[_stepIndex]) return false;
    _stepScrollable = source?.findAncestorStateOfType<ScrollableState>();
    final bool more =
        metrics.hasContentDimensions &&
        metrics.extentAfter > kOnboardingMoreBelowSlop;
    if (more != _stepHasMoreBelow && mounted) {
      setState(() => _stepHasMoreBelow = more);
    }
    return false;
  }

  /// 「复习方式」点选：立即写偏好（模块开关 + 挖词目标），步骤序列随之重算（选 Fushi
  /// 复习时 Anki 配置 / 第一张 Anki 卡两步出列，复习介绍入列）。本步之后的步骤此刻
  /// 尚未进入，不会越界。
  void _selectReviewMethod(OnboardingReviewMethod method) {
    if (_reviewMethod == method) return;
    setState(() => _reviewMethod = method);
    unawaited(_applyReviewMethod(method));
  }

  Future<void> _applyReviewMethod(OnboardingReviewMethod method) =>
      applyOnboardingReviewMethod(
        method,
        setModuleEnabled: appModelNoUpdate.setModuleEnabled,
        setMiningTarget: appModelNoUpdate.prefsRepo.setSrsMiningTarget,
        // 换笔记类型要先打开复习库（首次会建表、播种内置项），不让「下一步」等它。
        adoptFushiCard: () async => unawaited(_adoptFushiCard()),
      );

  /// 选了 Fushi 复习：制卡笔记类型落到内置 Fushi 卡片（所有者 2026-10-20「用户默认
  /// 制卡到 fushi card」）。只把旧默认 Lapis 换回「没选过」（空 id = Fushi 卡片，见
  /// `resolveSrsMiningDestination`）；用户自建的笔记类型不替他改。打开 store 这一步
  /// 同时播种内置默认牌组与笔记类型（`SrsDbStore.ensureBuiltins`）。
  Future<void> _adoptFushiCard() async {
    try {
      final SrsDbStore? store = await ref.read(srsStoreProvider.future);
      if (store == null) return;
      // 偏好里可能还是成员 ID（开库归一在后台跑），按规范 ID 比（G9-6）。
      final String stored = appModelNoUpdate.srsMiningDestination.noteTypeId;
      final Map<String, String> canonical = await srsCanonicalIdMap(<String>[
        stored,
      ], srsStoreCanonicalIds(store));
      if (srsCanonicalIdIn(canonical, stored) == store.lapisNoteTypeId) {
        await appModelNoUpdate.prefsRepo.setSrsMiningNoteTypeId('');
      }
    } on Exception catch (e, stack) {
      // 复习库打不开时制卡照样回落默认（见 resolveSrsMiningDestination），只留痕。
      ErrorLogService.instance.log('onboarding.adoptFushiCard', e, stack);
    }
  }

  /// `_selected` 是 final 集合（多处持有引用），整体替换走原地清空再填。
  void _replaceSelection(Set<OnboardingFeature> next) {
    _selected
      ..clear()
      ..addAll(next);
  }

  /// 欢迎步的用途点选：按用途改写功能方格的预设（[onboardingSelectionForPurpose]）。
  /// 不写偏好——模块开关仍在离开功能选择步骤时统一落盘。
  void _selectUsagePurpose(OnboardingUsagePurpose purpose) {
    if (_usagePurpose == purpose) return;
    setState(() {
      _usagePurpose = purpose;
      _replaceSelection(onboardingSelectionForPurpose(purpose, _selected));
    });
  }

  void _toggleFeature(OnboardingFeature feature) {
    setState(() {
      if (!_selected.remove(feature)) _selected.add(feature);
      // 勾选变化会改变步骤序列；功能选择步骤位于序列首段（index ≤ 1），后续
      // 步骤此刻尚未进入，不会越界。
    });
  }

  /// 向导内的页面跳转。**这里刻意不做模块可见性判断**：向导里通向被关模块的深链
  /// （制卡 / 同步备份 / 互联 / 浏览器扩展 / 应用外查词）门控挂在
  /// [onboardingStepSequence] —— 模块没勾选，承载这些按钮的整个步骤根本不进序列，
  /// 属于「入口不渲染」而不是「点了静默失败」。别再往这里补一层判断：那会变成一个
  /// 永不为真的死分支，反而掩盖真正的门在哪儿。
  Future<void> _pushPage(WidgetBuilder builder) async {
    await Navigator.of(
      context,
    ).push(adaptivePageRoute<void>(context: context, builder: builder));
  }

  Future<void> _showBookAndAudiobookImport() async {
    await showAppDialog<bool>(
      context: context,
      builder: (_) => BookImportDialog(
        prefs: appModel.prefsRepo,
        repo: SrtBookRepository(appModel.database),
        audiobookRepo: AudiobookRepository(appModel.database),
        db: appModel.database,
      ),
    );
  }

  /// 打开独立查词页；[query] 非空时把它当作用户输入立即查一次（练习句子整句进
  /// 源文本条，用户在真实查词面板里点词）。
  void _openStandaloneLookup({String? query}) {
    unawaited(
      _pushPage(
        (_) => Scaffold(
          body: SafeArea(
            child: HomeDictionaryPage(
              showBackButton: true,
              initialQuery: query,
            ),
          ),
        ),
      ),
    );
  }

  /// 查词教程用的练习句子：按已安装词典的词头语言挑，没有就按推荐包（日语）/
  /// 英语兜底。见 [onboardingSampleSentence]。
  String get _sampleSentence => onboardingSampleSentence(
    dictionarySourceLanguages: appModel.dictRepo.dictionaries.map(
      (Dictionary dictionary) => dictionary.effectiveSourceLanguage,
    ),
    recommendedPackSelected: _selected.contains(
      OnboardingFeature.recommendedPack,
    ),
  );

  /// 练习句子卡 + 点它就进查词页，两处查词教程共用。
  Widget _sampleSentencePreface() {
    final String sentence = _sampleSentence;
    return OnboardingSampleSentenceCard(
      sentence: sentence,
      onTap: () => _openStandaloneLookup(query: sentence),
    );
  }

  // ── 推荐包 ────────────────────────────────────────────────────────

  /// Download completion uses the controller's common notification. Importing an
  /// existing archive is an explicit action and must not replay a download toast.
  Future<void> _downloadPackAndImport() async {
    if (_packPickError != null) setState(() => _packPickError = null);
    if (_packController.hasPendingImport) {
      await _importPackFile(
        _packController.packFile.path,
        deleteAfterImport: true,
      );
      return;
    }
    await _packController.start();
  }

  /// 选一个已经下载好的包文件（备份 zip）并导入。
  ///
  /// BUG-2107：原先是全 app 仅剩的几处裸 `FilePicker.platform.pickFiles()` 之一，而它
  /// 承载的恰是**体积最大**的文件（推荐包 [kRecommendedPackSizeLabel] = 9.5 GB）。安卓上
  /// file_picker 会先把整份文件同步复制进 app cache 再返回缓存路径 → 需要约 2 倍包体积的
  /// 内部存储、几分钟没有任何 UI 反馈；失败时 `path == null` 与「用户取消」同形被静默
  /// 丢弃，`PlatformException` 又被调用点的 `unawaited(...)` 吞掉 —— 用户看到的就是
  /// 「点了『导入文件』没有任何提醒」。改走 [pickRealFilePathDetailed]（安卓解析真实路径、
  /// 零复制；BUG-1667 后其余大文件入口都已统一到它），并把三种结果分开：
  ///   * 返回 null = 用户取消 → 静默（取消不是失败）；
  ///   * [PickedFileWithoutPathException] = 平台交回条目却没给路径 → **可见失败**（BUG-446）；
  ///   * 其它异常 → 可见失败 + 诊断日志。
  Future<void> _pickPackFileAndImport() async {
    if (_packPicking || _packController.isDownloading) return;
    setState(() {
      _packPicking = true;
      _packPickError = null;
    });
    try {
      final PickedFilePath? picked = await pickRealFilePathDetailed(
        context: context,
        appModel: appModel,
        allowedExtensions: <String>{'zip'},
      );
      // 用户取消：静默返回（不是失败，不写 _packPickError）。
      if (picked == null) return;
      if (!mounted) return;
      // 用户自备的文件不归下载器管，导入后不删。
      await _importPackFile(picked.path, deleteAfterImport: false);
    } on PickedFileWithoutPathException catch (e) {
      ErrorLogService.instance.log(
        'OnboardingWizard.pickPackFile',
        'unexpected file selection: count=${e.count}, pathNull=true',
      );
      _packPickError = t.onboarding_pack_pick_no_path;
    } catch (e) {
      ErrorLogService.instance.log(
        'OnboardingWizard.pickPackFile',
        'pack file pick failed: $e',
      );
      _packPickError = t.onboarding_pack_pick_failed(message: e.toString());
    } finally {
      if (mounted) setState(() => _packPicking = false);
    }
  }

  /// Only successful imports enable the follow-up, including user-picked packs.
  /// Downloaded archives additionally enter the controller's cleanup lifecycle.
  Future<void> _importPackFile(
    String path, {
    required bool deleteAfterImport,
  }) async {
    // Restore replaces the root and disposes this State before success fires.
    final AppModel model = appModelNoUpdate;
    final RecommendedPackDownloadController controller = _packController;
    final RecommendedPackTutorialState tutorialState =
        RecommendedPackTutorialState(model.appDirectory);
    // 推荐包经 [importRecommendedPackFile] 导入：确认框照弹，但预选合并（不是覆盖）。
    await importRecommendedPackFile(
      model,
      filePath: path,
      onImportSucceeded: () async {
        await tutorialState.markImportSucceeded();
        if (deleteAfterImport) await controller.markImportSucceeded();
      },
    );
  }

  // ── Anki ──────────────────────────────────────────────────────────

  /// 是否点过「测试连接」。成功/失败反馈只在测试后显示，进入步骤不抢答。
  bool _ankiTestAttempted = false;

  /// 本次向导是否真实拉取过 Anki 的牌组和笔记类型。只在 fetch 成功且两份列表
  /// 都非空时置 true；之后用户在本页选好二者，才由 [_ankiReadyForFirstCard] 放行
  /// 「第一张卡」教程。重开向导不会拿旧缓存冒充本次连接成功。
  bool _ankiConnectionVerified = false;

  /// 「制卡后自动按词频重排」的向导内选择（只在 Anki 步），初值
  /// [kOnboardingAutoRepositionDefault]；
  /// 离开 Anki 步时写进 `AnkiSettings.autoRepositionEnabled`（见 [_goNextAsync]）。
  bool _autoReposition = kOnboardingAutoRepositionDefault;

  /// 移动端「本机改用 AnkiConnect」次级说明的展开态（默认收起）。
  bool _mobileAnkiConnectExpanded = false;

  /// 「一键安装插件」的结果提示（装好/没找到 Anki/失败），显示在状态卡下方。
  String? _ankiAddonNotice;

  /// 把内置 AnkiConnect 插件包解压进 Anki 的 addons21（仅桌面按钮可达）。
  Future<void> _installAnkiConnectAddonFromAsset() async {
    try {
      final ByteData data = await rootBundle.load(kAnkiConnectAddonAsset);
      final AnkiConnectAddonInstallResult result =
          await installAnkiConnectAddon(
            addonZipBytes: data.buffer.asUint8List(
              data.offsetInBytes,
              data.lengthInBytes,
            ),
          );
      if (!mounted) return;
      setState(() {
        _ankiAddonNotice = switch (result.status) {
          AnkiConnectAddonInstallStatus.installed =>
            t.onboarding_anki_addon_installed,
          AnkiConnectAddonInstallStatus.ankiDataDirNotFound =>
            t.onboarding_anki_addon_no_anki,
        };
      });
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _ankiAddonNotice = t.onboarding_anki_addon_failed(message: '$e'),
      );
    }
  }

  Future<void> _testAnkiConnection() async {
    setState(() {
      _ankiTestAttempted = true;
      _ankiConnectionVerified = false;
    });
    // 与制卡设置的「刷新牌组与笔记类型」同一条路径：拉到牌组即连接成功，
    // 失败信息也复用设置页同一套本地化。
    await ref.read(ankiViewModelProvider.notifier).fetchConfiguration();
    if (!mounted) return;
    final AnkiUiState anki = ref.read(ankiViewModelProvider);
    setState(() {
      _ankiConnectionVerified =
          !anki.isFetching &&
          anki.errorMessage == null &&
          anki.availableDecks.isNotEmpty &&
          anki.availableNoteTypes.isNotEmpty;
    });
    if (!_ankiConnectionVerified || !context.mounted) return;
    // BUG-2380：连上了就当场判一次「这套配置真能制出卡吗」。判不过就地给出唯一
    // 出路（创建并选用 Lapis），而不是让用户一路走到第一次制卡才发现字段全空。
    await promptCreateLapisIfCannotMine(
      context: context,
      viewModel: ref.read(ankiViewModelProvider.notifier),
    );
  }

  /// 当前 Anki 后端的展示名（与 platform_services 的编译期选择一致：桌面
  /// AnkiConnect；安卓 AnkiDroid / iOS AnkiMobile，移动端可显式改用 AnkiConnect）。
  String _ankiBackendLabel(AnkiSettings settings) {
    final bool mobile = Platform.isAndroid || Platform.isIOS;
    if (!mobile || settings.ankiConnectUsableOnMobile) {
      // 括号是排版（中日用全角、其余语言半角），归 i18n 管，不在代码里写死。
      return t.onboarding_anki_backend_ankiconnect(
        address: '${settings.ankiConnectHost}:${settings.ankiConnectPort}',
      );
    }
    return Platform.isAndroid ? 'AnkiDroid' : 'AnkiMobile';
  }

  /// 状态卡里的一行「标签 … 值」。
  Widget _ankiConfigRow(String label, String value) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: tokens.spacing.gap / 4),
      child: Row(
        children: <Widget>[
          Text(
            label,
            style: textTheme.bodyMedium!.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          SizedBox(width: tokens.spacing.gap),
          Expanded(
            child: Text(
              value,
              style: textTheme.bodyMedium,
              textAlign: TextAlign.end,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  /// Anki 步骤的动作表。
  ///
  /// 每条都必须回答「点了会发生什么、要不要点」。必要性跟着连接状态走：没连上时
  /// 「测试连接」和「装 Anki」是必做，连上之后它降级成「刷新牌组」这种可选动作。
  List<OnboardingAction> _ankiActions({
    required AnkiUiState anki,
    required bool connected,
    required bool mobile,
  }) {
    final bool noDecks = anki.settings.availableDecks.isEmpty;
    return <OnboardingAction>[
      OnboardingAction(
        icon: noDecks ? FushiIcons.link : FushiIcons.sync,
        // BUG-1902：拉到牌组之后这颗按钮的实际作用就是「刷新牌组与笔记类型」
        // （调的一直是 fetchConfiguration）。继续叫「测试连接」会让用户在 Anki
        // 里新建了牌组后找不到刷新入口。
        label: noDecks ? t.onboarding_anki_test_action : t.anki_fetch,
        description: noDecks
            ? t.onboarding_anki_action_test_desc
            : t.onboarding_anki_action_refresh_desc,
        necessity: noDecks
            ? OnboardingActionNecessity.mustDo
            : OnboardingActionNecessity.optional,
        trailing: anki.isFetching
            ? const SizedBox(
                width: 16,
                height: 16,
                child: FushiCircularProgressIndicator(strokeWidth: 2),
              )
            : null,
        onPressed: anki.isFetching
            ? null
            : () => unawaited(_testAnkiConnection()),
      ),
      // 还没连上：给「先把 Anki 装起来」的出口（连上即收起；iOS 的 AnkiMobile 是
      // 付费 App，说明文字带过，不放商店外链）。
      if (!connected && Platform.isAndroid)
        OnboardingAction(
          icon: FushiIcons.openInNew,
          label: t.onboarding_anki_get_ankidroid_action,
          description: t.onboarding_anki_action_get_ankidroid_desc,
          necessity: OnboardingActionNecessity.mustDo,
          onPressed: () => launchUrl(
            Uri.parse(kAnkiDroidDownloadUrl),
            mode: LaunchMode.externalApplication,
          ),
        ),
      if (!connected && !mobile) ...<OnboardingAction>[
        OnboardingAction(
          icon: FushiIcons.openInNew,
          label: t.onboarding_anki_get_anki_action,
          description: t.onboarding_anki_action_get_anki_desc,
          necessity: OnboardingActionNecessity.mustDo,
          onPressed: () => launchUrl(
            Uri.parse(kAnkiDesktopDownloadUrl),
            mode: LaunchMode.externalApplication,
          ),
        ),
        // 内置插件包直接解压进 Anki 的 addons21，免去「获取插件填码」；手动路径
        // （填码 2055492159）保留在上方说明文字里作后备。
        OnboardingAction(
          icon: FushiIcons.browserExtension,
          label: t.onboarding_anki_install_addon_action,
          description: t.onboarding_anki_action_install_addon_desc,
          necessity: OnboardingActionNecessity.mustDo,
          onPressed: () => unawaited(_installAnkiConnectAddonFromAsset()),
        ),
      ],
      OnboardingAction(
        icon: FushiIcons.settings,
        label: t.onboarding_step_anki_action,
        description: t.onboarding_step_anki_action_desc,
        necessity: OnboardingActionNecessity.optional,
        onPressed: () => _pushPage(
          (_) =>
              SettingsDetailPage(destination: buildCardCreationDestination()),
        ),
      ),
    ];
  }

  /// 状态卡底部那一行：没测过 / 拉取中 / 连上了 / 出错。
  Widget _ankiStatusLine(AnkiUiState anki, {required bool connected}) {
    final ColorScheme colors = theme.colorScheme;
    if (anki.isFetching) {
      return Row(
        children: <Widget>[
          const SizedBox(
            width: 16,
            height: 16,
            child: FushiCircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(width: FushiDesignTokens.of(context).spacing.gap),
          Text(t.anki_fetch, style: textTheme.bodySmall),
        ],
      );
    }
    if (!_ankiTestAttempted) {
      return Text(
        t.onboarding_anki_status_pending,
        style: textTheme.bodySmall!.copyWith(color: colors.onSurfaceVariant),
      );
    }
    if (connected) {
      return Row(
        children: <Widget>[
          FushiIcon(FushiIcons.success, size: 16, color: colors.primary),
          SizedBox(width: FushiDesignTokens.of(context).spacing.gap / 2),
          Expanded(
            child: Text(
              t.onboarding_anki_test_success(count: anki.availableDecks.length),
              style: textTheme.bodySmall!.copyWith(color: colors.primary),
            ),
          ),
        ],
      );
    }
    return Text(
      anki.errorMessage ?? '',
      style: textTheme.bodySmall!.copyWith(color: colors.error),
    );
  }

  Widget _buildAnkiStep() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final AnkiUiState anki = ref.watch(ankiViewModelProvider);
    final bool mobile = Platform.isAndroid || Platform.isIOS;
    final List<OnboardingTutorialItem> fsrsSteps = ankiFsrsTutorialSteps(
      mobile: mobile,
    );
    final bool connected =
        _ankiTestAttempted &&
        !anki.isFetching &&
        anki.errorMessage == null &&
        anki.availableDecks.isNotEmpty;
    final String platformHint = Platform.isAndroid
        ? t.onboarding_anki_setup_android_hint
        : Platform.isIOS
        ? t.onboarding_anki_setup_ios_hint
        : t.onboarding_anki_setup_desktop_hint;
    return _OnboardingStepList(
      children: <Widget>[
        OnboardingStepHero(
          icon: FushiIcons.ankiCard,
          title: t.onboarding_step_anki_title,
          body: t.onboarding_anki_intro_body,
        ),
        SizedBox(height: tokens.spacing.gap),
        Text(platformHint, style: textTheme.bodyMedium),
        SizedBox(height: tokens.spacing.card),
        // 当前配置一张卡（与制卡设置同一份 AnkiSettings 真值）。
        // BUG-1902：连上 Anki 之后就地给出「创建 Lapis 卡组 / 选牌组 / 选笔记类型」，
        // 用的是与制卡设置页**同一份**共享组件（anki/anki_config_controls.dart），
        // 不是复制一份。「一键创建 Lapis 卡组」一次性把 deck + note type + 字段映射
        // 三者对齐，消除 BUG-1900 那类「换了笔记类型但映射没跟着换」的状态。
        FushiCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _ankiConfigRow(
                t.onboarding_anki_backend_label,
                _ankiBackendLabel(anki.settings),
              ),
              if (anki.settings.availableDecks.isEmpty) ...<Widget>[
                // 还没拉到牌组：只读摘要，先引导用户点下面的「测试连接」。
                _ankiConfigRow(
                  t.anki_deck,
                  anki.settings.selectedDeckName ?? '—',
                ),
                _ankiConfigRow(
                  t.anki_note_type,
                  anki.settings.selectedNoteTypeName ?? '—',
                ),
              ] else ...<Widget>[
                AnkiCreateLapisRow(
                  viewModel: ref.read(ankiViewModelProvider.notifier),
                  isFetching: anki.isFetching,
                ),
                AnkiDeckPickerRow(
                  settings: anki.settings,
                  viewModel: ref.read(ankiViewModelProvider.notifier),
                ),
                AnkiNoteTypePickerRow(
                  settings: anki.settings,
                  viewModel: ref.read(ankiViewModelProvider.notifier),
                ),
              ],
              SizedBox(height: tokens.spacing.gap),
              _ankiStatusLine(anki, connected: connected),
            ],
          ),
        ),
        SizedBox(height: tokens.spacing.gap),
        // 制卡后自动按词频重排新卡（引导里默认开）。只有 AnkiConnect 有卡片级
        // 读写，AnkiDroid / AnkiMobile 上调度器每轮判不支持直接跳过——所以开关
        // 不置灰（换成连电脑的 AnkiConnect 后就生效），只在说明里讲清要电脑。
        FushiCard(
          child: AdaptiveSettingsSwitchRow(
            icon: FushiIcons.sync,
            showIcon: true,
            title: t.anki_reposition_auto_title,
            subtitle: t.onboarding_anki_auto_reposition_hint,
            subtitleMaxLines: 4,
            value: _autoReposition,
            onChanged: (bool v) => setState(() => _autoReposition = v),
          ),
        ),
        if (_ankiAddonNotice != null) ...<Widget>[
          SizedBox(height: tokens.spacing.gap),
          Text(_ankiAddonNotice!, style: textTheme.bodySmall),
        ],
        SizedBox(height: tokens.spacing.card),
        OnboardingActionList(
          actions: _ankiActions(
            anki: anki,
            connected: connected,
            mobile: mobile,
          ),
        ),
        // 「去 Anki 里把 FSRS 打开」的整段教程（见 [ankiFsrsTutorialSteps]）。
        // 常显、不折叠：Anki 默认排程还是 SM-2，收起来等于没说。
        SizedBox(height: tokens.spacing.card),
        OnboardingSectionLabel(
          title: t.onboarding_anki_fsrs_title,
          hint: t.onboarding_anki_fsrs_body,
        ),
        // 开了 Fushi 内置复习的用户：内置复习已经默认 RWKV，这段 Anki 教程只在
        // 还要用 Anki 复习时才需要（教程本身保留，不移出本步）。
        if (appModelNoUpdate.moduleVisibility.isEnabled(
          ModuleId.srs,
        )) ...<Widget>[
          SizedBox(height: tokens.spacing.gap),
          Text(
            t.onboarding_anki_fsrs_srs_note,
            key: const ValueKey<String>('onboarding-anki-fsrs-srs-note'),
            style: textTheme.bodyMedium,
          ),
        ],
        SizedBox(height: tokens.spacing.gap),
        for (int index = 0; index < fsrsSteps.length; index++)
          OnboardingTutorialStep(
            number: index + 1,
            item: fsrsSteps[index],
            isLast: index == fsrsSteps.length - 1,
          ),
        // 移动端次级入口：本机改用 AnkiConnect 连电脑（默认收起，配置真值仍在
        // 制卡设置，不在向导里复制表单）。
        if (mobile) ...<Widget>[
          SizedBox(height: tokens.spacing.gap),
          OnboardingDisclosureRow(
            icon: FushiIcons.hub,
            title: t.onboarding_anki_mobile_ankiconnect_title,
            expanded: _mobileAnkiConnectExpanded,
            onToggle: () => setState(
              () => _mobileAnkiConnectExpanded = !_mobileAnkiConnectExpanded,
            ),
          ),
          if (_mobileAnkiConnectExpanded)
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacing.card,
                vertical: tokens.spacing.gap,
              ),
              child: Text(
                t.onboarding_anki_mobile_ankiconnect_hint,
                style: textTheme.bodySmall,
              ),
            ),
        ],
      ],
    );
  }

  // ── build ─────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final List<OnboardingStepId> steps = _steps;
    final OnboardingStepId step = steps[_stepIndex];
    final bool isLast = _stepIndex == steps.length - 1;

    // 单行页头：只有标题，页头下方挂 M3E 分段进度条。
    //
    // 页头**不放返回箭头**（反馈 YupByu8gxD）：向导的离开入口是底栏左侧的「暂时
    // 跳过」，步骤间回退是底栏的「返回」。左上角再挂一个返回箭头，用户会当成「回到
    // 上一步」，点了却是整个向导被关掉——与「暂时跳过」重复又语义相反。MD3 的分步
    // 流程与 Apple 的引导页都只保留一组前进 / 后退 / 跳过控件；系统返回手势 / 键
    // 照旧可离开。关闭自动推导，避免本页在可返回 route 中被脚手架补回返回按钮。
    // 脚手架的 PrimaryScrollController / PageScrollRegistry（手柄 LB/RB 翻页）照旧保留。
    // 系统返回手势 / 返回键与「暂时跳过」同义（都是没走完就离开），走同一个确认。
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (!didPop) unawaited(_confirmSkip());
      },
      child: FushiPageScaffold(
        automaticallyImplyLeading: false,
        headerCompact: true,
        title: t.onboarding_title,
        headerBottom: OnboardingProgressBar(
          current: _stepIndex,
          total: steps.length,
        ),
        body: OnboardingWizardBody(
          stepKey: step,
          forward: _navigatingForward,
          step: NotificationListener<Notification>(
            onNotification: (Notification n) =>
                _onStepScrollNotification(step, n),
            child: _buildStep(step),
          ),
          navigationBar: OnboardingNavigationBar(
            onSkip: isLast ? null : () => unawaited(_confirmSkip()),
            onBack: _stepIndex > 0 ? _goBack : null,
            onNext: _goNext,
            isLast: isLast,
            moreBelow: _stepHasMoreBelow,
          ),
        ),
      ),
    );
  }

  /// 「系统权限」：每项一行，未开启的可点去开，已开启的置灰并挂勾。三项都标
  /// 「推荐」而不是「可选」：可选项会被 [OnboardingActionList] 收进「其他方式」
  /// 折叠，而这一步的全部意义就是让人看见哪几项还关着。
  Widget _buildPermissionsStep() {
    final Color grantedColor = Theme.of(context).colorScheme.primary;
    OnboardingAction row(
      OnboardingSystemPermission permission, {
      required IconData icon,
      required String label,
      required String description,
      required OnboardingActionNecessity necessity,
    }) {
      final bool granted = _permissionGranted[permission] ?? false;
      final bool requesting = _permissionRequesting.contains(permission);
      return OnboardingAction(
        icon: icon,
        label: label,
        description: granted
            ? '${t.onboarding_permission_granted} · $description'
            : description,
        necessity: necessity,
        onPressed: granted || requesting
            ? null
            : () => unawaited(_requestPermission(permission)),
        trailing: granted
            ? FushiIcon(
                FushiIcons.check,
                key: ValueKey<String>(
                  'onboarding-permission-granted-'
                  '${permission.name}',
                ),
                color: grantedColor,
              )
            : null,
      );
    }

    return OnboardingStepView(
      icon: FushiIcons.shield,
      title: t.onboarding_step_permissions_title,
      body: t.onboarding_step_permissions_body,
      actions: <OnboardingAction>[
        row(
          OnboardingSystemPermission.notifications,
          icon: FushiIcons.notifications,
          label: t.onboarding_permission_notifications_label,
          description: t.onboarding_permission_notifications_desc,
          necessity: OnboardingActionNecessity.recommended,
        ),
        row(
          OnboardingSystemPermission.overlay,
          icon: FushiIcons.floatingBall,
          label: t.onboarding_permission_overlay_label,
          description: t.onboarding_permission_overlay_desc,
          necessity: OnboardingActionNecessity.recommended,
        ),
        row(
          OnboardingSystemPermission.storage,
          icon: FushiIcons.folder,
          label: t.onboarding_permission_storage_label,
          description: t.onboarding_permission_storage_desc,
          necessity: OnboardingActionNecessity.recommended,
        ),
      ],
    );
  }

  Widget _buildStep(OnboardingStepId step) {
    switch (step) {
      case OnboardingStepId.welcome:
        return _buildWelcomeStep();
      case OnboardingStepId.features:
        return _buildFeaturesStep();
      case OnboardingStepId.permissions:
        return _buildPermissionsStep();
      case OnboardingStepId.recommendedPack:
        return _buildPackStep();
      case OnboardingStepId.manualResources:
        return _buildManualResourcesStep();
      case OnboardingStepId.reviewMethod:
        return _OnboardingStepList(
          children: <Widget>[
            OnboardingStepHero(
              icon: FushiIcons.repeat,
              title: t.onboarding_review_method_title,
              body: t.onboarding_review_method_body,
            ),
            SizedBox(height: FushiDesignTokens.of(context).spacing.card),
            OnboardingReviewMethodChooser(
              method: _reviewMethod,
              ankiExpanded: _ankiOptionExpanded,
              onSelect: _selectReviewMethod,
              onToggleAnki: () =>
                  setState(() => _ankiOptionExpanded = !_ankiOptionExpanded),
            ),
            // Fushi 复习路径没有「制卡后自动重排」：复习出卡直接按卡上的词频名次排。
          ],
        );
      case OnboardingStepId.anki:
        return _buildAnkiStep();
      case OnboardingStepId.onlineServices:
        // 总览本身是不滚动的 Column：放进步骤列表里滚动，标题换成向导统一的
        // hero（总览自带的标题在这里关掉）。
        return _OnboardingStepList(
          children: <Widget>[
            OnboardingStepHero(
              icon: FushiIcons.cloud,
              title: t.onboarding_online_services_title,
              body: t.onboarding_online_services_body,
            ),
            SizedBox(height: FushiDesignTokens.of(context).spacing.card),
            OnlineServicesOnboardingView(
              showHeader: false,
              items: onlineServiceOnboardingItems(),
              onOpenLink: (Uri url) =>
                  launchUrl(url, mode: LaunchMode.externalApplication),
              onConfigure: () => _pushPage(
                (_) =>
                    SettingsDetailPage(destination: buildServicesDestination()),
              ),
            ),
          ],
        );
      case OnboardingStepId.backup:
        return OnboardingStepView(
          icon: FushiIcons.cloudSync,
          title: t.onboarding_step_backup_title,
          body: t.onboarding_step_backup_body,
          actions: <OnboardingAction>[
            OnboardingAction(
              icon: FushiIcons.restoreBackup,
              label: t.onboarding_step_backup_action,
              description: t.onboarding_step_backup_action_desc,
              necessity: OnboardingActionNecessity.recommended,
              onPressed: () => _pushPage(
                (_) => SettingsDetailPage(
                  destination: buildSyncBackupDestination(),
                ),
              ),
            ),
          ],
        );
      case OnboardingStepId.interconnect:
        return OnboardingStepView(
          icon: FushiIcons.devices,
          title: t.onboarding_step_interconnect_title,
          body: t.onboarding_step_interconnect_body,
          actions: <OnboardingAction>[
            OnboardingAction(
              icon: FushiIcons.hub,
              label: t.onboarding_step_interconnect_action,
              description: t.onboarding_step_interconnect_action_desc,
              necessity: OnboardingActionNecessity.recommended,
              onPressed: () => _pushPage(
                (_) => SettingsDetailPage(
                  destination: buildInterconnectDestination(),
                ),
              ),
            ),
          ],
        );
      case OnboardingStepId.browserExtension:
        return OnboardingStepView(
          icon: FushiIcons.browserExtension,
          title: t.onboarding_step_extension_title,
          body: t.onboarding_step_extension_body,
          actions: <OnboardingAction>[
            OnboardingAction(
              icon: FushiIcons.openInNew,
              label: t.onboarding_step_extension_action,
              description: t.onboarding_step_extension_action_desc,
              necessity: OnboardingActionNecessity.recommended,
              onPressed: () => _pushPage((_) => const BrowserExtensionPage()),
            ),
            // 装完之后总得有个地方真试一下。页面由本机 server 提供（http，扩展才注入得了；
            // Chrome 默认不给扩展 file:// 权限），server 没开就不给点。
            OnboardingAction(
              icon: FushiIcons.globe,
              label: t.browser_extension_test_page_action,
              description: appModel.prefsRepo.fushiApiServerEnabled
                  ? t.browser_extension_test_page_action_desc
                  : t.browser_extension_test_page_server_off,
              necessity: OnboardingActionNecessity.recommended,
              onPressed: appModel.prefsRepo.fushiApiServerEnabled
                  ? () => launchUrl(
                      Uri.parse(
                        appModel
                            .browserExtensionHost
                            .browserExtensionTestPageUrl,
                      ),
                      mode: LaunchMode.externalApplication,
                    )
                  : null,
            ),
          ],
        );
      case OnboardingStepId.fonts:
        return OnboardingStepView(
          icon: FushiIcons.font,
          title: t.onboarding_step_fonts_title,
          body: t.onboarding_step_fonts_body,
          actions: <OnboardingAction>[
            OnboardingAction(
              icon: FushiIcons.font,
              label: t.custom_fonts_catalog_title,
              description: t.onboarding_step_fonts_action_desc,
              necessity: OnboardingActionNecessity.recommended,
              onPressed: () => _pushPage((_) => const CustomFontsPage()),
            ),
          ],
        );
      case OnboardingStepId.clickLookup:
        return OnboardingOperationTutorialView(
          icon: FushiIcons.touch,
          title: t.onboarding_step_click_lookup_title,
          body: t.onboarding_click_lookup_intro,
          preface: _sampleSentencePreface(),
          items: <OnboardingTutorialItem>[
            OnboardingTutorialItem(
              icon: FushiIcons.mouse,
              title: t.onboarding_click_lookup_tap_title,
              description: t.onboarding_click_lookup_tap_desc,
            ),
            OnboardingTutorialItem(
              icon: FushiIcons.lookup,
              title: t.onboarding_click_lookup_nested_title,
              description: t.onboarding_click_lookup_nested_body,
            ),
            OnboardingTutorialItem(
              icon: FushiIcons.ankiCard,
              title: t.onboarding_click_lookup_mine_title,
              description: t.onboarding_click_lookup_mine_body,
            ),
            // 用户 10-09：「统一词典样式」改为默认关，在查词教程里点明有这个开关。
            OnboardingTutorialItem(
              icon: FushiIcons.appearance,
              title: t.lookup_dictionary_unified_style,
              description: t.onboarding_click_lookup_unified_style_desc,
            ),
          ],
          actions: <OnboardingAction>[
            OnboardingAction(
              icon: FushiIcons.manageSearch,
              label: t.onboarding_lookup_practice_action,
              description: t.onboarding_lookup_practice_desc,
              necessity: OnboardingActionNecessity.mustDo,
              onPressed: () => _openStandaloneLookup(query: _sampleSentence),
            ),
          ],
        );
      case OnboardingStepId.globalLookup:
        return _buildGlobalLookupTutorial();
      case OnboardingStepId.firstAnkiCard:
        return _buildFirstAnkiCardTutorial();
      case OnboardingStepId.srs:
        return OnboardingOperationTutorialView(
          icon: FushiIcons.repeat,
          title: t.onboarding_srs_title,
          body: t.onboarding_srs_body,
          // 不放「打开牌组」：默认牌组已备好、制的卡直接进复习，这一步只做说明；
          // 中途跳去牌组列表只会把用户带离引导（所有者 11-20 反馈）。
          items: srsOnboardingTutorialItems(),
        );
      case OnboardingStepId.finish:
        return _buildFinishStep();
    }
  }

  Widget _buildManualResourcesStep() {
    return OnboardingStepView(
      icon: FushiIcons.widgets,
      title: t.onboarding_step_manual_resources_title,
      body: t.onboarding_step_manual_resources_body,
      actions: <OnboardingAction>[
        OnboardingAction(
          icon: FushiIcons.books,
          label: t.onboarding_manual_dictionary_action,
          description: t.onboarding_manual_dictionary_action_desc,
          necessity: OnboardingActionNecessity.mustDo,
          onPressed: () => _pushPage((_) => const DictionaryDialogPage()),
        ),
        OnboardingAction(
          icon: FushiIcons.audiobook,
          label: t.onboarding_manual_audiobook_action,
          description: t.onboarding_manual_audiobook_action_desc,
          necessity: OnboardingActionNecessity.optional,
          onPressed: () => unawaited(_showBookAndAudiobookImport()),
        ),
        OnboardingAction(
          icon: FushiIcons.voice,
          label: t.onboarding_manual_pronunciation_action,
          description: t.onboarding_manual_pronunciation_action_desc,
          necessity: OnboardingActionNecessity.optional,
          onPressed: () => showAudioSourcesManagerDialog(
            context: context,
            appModel: appModel,
          ),
        ),
      ],
    );
  }

  Widget _buildFirstAnkiCardTutorial() {
    return OnboardingOperationTutorialView(
      icon: FushiIcons.ankiCard,
      title: t.onboarding_step_first_anki_card_title,
      body: t.onboarding_first_anki_card_intro,
      preface: _sampleSentencePreface(),
      items: <OnboardingTutorialItem>[
        OnboardingTutorialItem(
          icon: FushiIcons.checklist,
          title: t.onboarding_first_anki_lookup_title,
          description: t.onboarding_first_anki_lookup_desc,
        ),
        OnboardingTutorialItem(
          icon: FushiIcons.addCircle,
          title: t.onboarding_first_anki_plus_title,
          description: t.onboarding_first_anki_plus_body,
        ),
        OnboardingTutorialItem(
          icon: FushiIcons.save,
          title: t.onboarding_first_anki_save_title,
          description: t.onboarding_first_anki_save_body,
        ),
      ],
      actions: <OnboardingAction>[
        OnboardingAction(
          icon: FushiIcons.manageSearch,
          label: t.onboarding_first_anki_action,
          description: t.onboarding_first_anki_action_desc,
          necessity: OnboardingActionNecessity.mustDo,
          onPressed: () => _openStandaloneLookup(query: _sampleSentence),
        ),
      ],
    );
  }

  /// 当前应用外查词热键的键帽（读快捷键 registry 真值，而不是把默认 Ctrl+Alt+D
  /// 写死进文案——用户改过键位后教程还得说对）。没绑定时返回 null。
  Widget? _globalLookupKeycaps() {
    final ShortcutBindingSet set = appModel.shortcutRegistry.bindingsFor(
      ShortcutAction.globalExternalLookup,
    );
    if (set.keyboardBindings.isEmpty) return null;
    return OnboardingHotkeyKeycaps(binding: set.keyboardBindings.first);
  }

  /// 应用外查词不是「移动端 / 桌面端各换一个快捷键」：两边由不同的系统能力
  /// 触发。Windows 注册系统级热键并抓取当前选区；Android 由 PROCESS_TEXT / SEND
  /// intent 把选中文字交给独立查词页。教程必须分别描述真实入口。
  Widget _buildGlobalLookupTutorial() {
    if (Platform.isAndroid) {
      return OnboardingOperationTutorialView(
        icon: FushiIcons.devices,
        title: t.onboarding_step_global_lookup_title,
        body: t.onboarding_global_lookup_android_body,
        items: <OnboardingTutorialItem>[
          OnboardingTutorialItem(
            icon: FushiIcons.textFields,
            title: t.onboarding_global_lookup_android_select_title,
            description: t.onboarding_global_lookup_android_select_desc,
          ),
          OnboardingTutorialItem(
            icon: FushiIcons.openInNew,
            title: t.onboarding_global_lookup_android_open_title,
            description: t.onboarding_global_lookup_android_open_body,
          ),
          OnboardingTutorialItem(
            icon: FushiIcons.touch,
            title: t.onboarding_global_lookup_android_continue_title,
            description: t.onboarding_global_lookup_android_continue_body,
          ),
        ],
      );
    }

    return OnboardingOperationTutorialView(
      icon: FushiIcons.keyboard,
      title: t.onboarding_step_global_lookup_title,
      body: t.onboarding_global_lookup_windows_body,
      items: <OnboardingTutorialItem>[
        OnboardingTutorialItem(
          icon: FushiIcons.textFields,
          title: t.onboarding_global_lookup_windows_select_title,
          description: t.onboarding_global_lookup_windows_select_desc,
        ),
        OnboardingTutorialItem(
          icon: FushiIcons.keyboard,
          title: t.onboarding_global_lookup_windows_shortcut_press,
          description: t.onboarding_global_lookup_windows_shortcut_body,
          extra: _globalLookupKeycaps(),
        ),
        OnboardingTutorialItem(
          icon: FushiIcons.settings,
          title: t.onboarding_global_lookup_windows_customize_title,
          description: t.onboarding_global_lookup_windows_customize_body,
        ),
      ],
      actions: <OnboardingAction>[
        OnboardingAction(
          icon: FushiIcons.keyboard,
          label: t.onboarding_global_lookup_windows_action,
          description: t.onboarding_global_lookup_windows_action_desc,
          necessity: OnboardingActionNecessity.optional,
          onPressed: () => _pushPage((_) => const ShortcutSettingsPage()),
        ),
      ],
    );
  }

  Widget _buildWelcomeStep() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SettingsContext settingsContext = createSettingsContext(ref: ref);
    return _OnboardingStepList(
      children: <Widget>[
        OnboardingStepHero(
          icon: FushiIcons.home,
          title: t.onboarding_welcome_headline,
          body: t.onboarding_welcome_body,
        ),
        SizedBox(height: tokens.spacing.card),
        // 复用外观设置的行选择器（同一真相源），语言/明暗改动立即生效。
        FushiCard(
          padding: EdgeInsets.symmetric(vertical: tokens.spacing.gap / 2),
          child: Column(
            children: <Widget>[
              buildLanguageSelector(settingsContext),
              buildBrightnessSelector(settingsContext),
            ],
          ),
        ),
        // 库页布局（G1）：新安装出厂是拼贴，这里默认高亮拼贴；点选立即写入（跳过
        // 向导也不丢），之后可在 设置 › 外观 › 库页布局 改。墨水屏库页恒为封面
        // 网格，不问。
        if (shellRedesignActive(context)) ...<Widget>[
          SizedBox(height: tokens.spacing.section),
          OnboardingSectionLabel(
            title: t.onboarding_library_layout_title,
            hint: t.onboarding_library_layout_hint,
          ),
          SizedBox(height: tokens.spacing.gap),
          ShellLayoutChoiceCards(
            selected: appModel.themeNotifier.shellContentLayout,
            arrangement: appModel.themeNotifier.shellBlockArrangement,
            covers: shellPreviewCoversOf(ref, appModel),
            onSelected: (ShellContentLayout layout) async {
              await appModel.themeNotifier.setShellContentLayout(layout);
              if (mounted) setState(() {});
            },
          ),
        ],
        // 语言之后再问用途：先让用户换成看得懂的界面语言。
        SizedBox(height: tokens.spacing.section),
        OnboardingSectionLabel(
          title: t.onboarding_purpose_title,
          hint: t.onboarding_purpose_hint,
        ),
        SizedBox(height: tokens.spacing.gap),
        OnboardingUsagePurposeChooser(
          purpose: _usagePurpose,
          onSelect: _selectUsagePurpose,
        ),
      ],
    );
  }

  /// 功能选择页里当前平台真的提供勾选的模块。顺序 = [ModuleId] 的展示顺序
  /// （与设置 → 外观 → 功能模块 同向），平台判据只走 [_moduleAvailable]。
  List<OnboardingFeature> get _visibleModuleFeatures => <OnboardingFeature>[
    for (final ModuleId module in ModuleId.values)
      if (_moduleAvailable(module))
        if (onboardingFeatureOfModule(module) case final OnboardingFeature f) f,
  ];

  List<OnboardingFeature> get _capabilityFeatures => <OnboardingFeature>[
    for (final OnboardingFeature feature in OnboardingFeature.values)
      if (!kOnboardingModuleFeatures.contains(feature)) feature,
  ];

  OnboardingFeatureTile _featureTile(OnboardingFeature feature) =>
      OnboardingFeatureTile(
        icon: _featureIcon(feature),
        title: _featureTitle(feature),
        subtitle: _featureHint(feature),
        selected: _selected.contains(feature),
        onToggle: () => _toggleFeature(feature),
      );

  Widget _buildFeaturesStep() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return _OnboardingStepList(
      children: <Widget>[
        OnboardingStepHero(
          icon: FushiIcons.checklist,
          title: t.onboarding_features_title,
          body: t.onboarding_features_setup_hint,
        ),
        SizedBox(height: tokens.spacing.card),
        OnboardingSectionLabel(
          title: t.onboarding_features_modules_title,
          hint: t.onboarding_features_modules_hint,
        ),
        SizedBox(height: tokens.spacing.gap),
        OnboardingFeatureGrid(
          tiles: <OnboardingFeatureTile>[
            for (final OnboardingFeature feature in _visibleModuleFeatures)
              _featureTile(feature),
          ],
        ),
        SizedBox(height: tokens.spacing.section),
        OnboardingSectionLabel(title: t.onboarding_features_setup_title),
        SizedBox(height: tokens.spacing.gap),
        OnboardingFeatureGrid(
          tiles: <OnboardingFeatureTile>[
            for (final OnboardingFeature feature in _capabilityFeatures)
              _featureTile(feature),
          ],
        ),
      ],
    );
  }

  /// 推荐包步骤的动作表。只有第一条是主线，其余四条都是「不想下整包」或「学别的
  /// 语言」时的替代路径——它们由 [OnboardingActionList] 收进「其他方式」。
  List<OnboardingAction> _packActions(bool hasDownloaded) {
    // 盘上躺着半截包时这条主动作是「继续下载」而不是「下载 (9.5 GB)」（BUG-2165）：
    // 旧文案把续传说成从头下，用户会以为前面下的那 3 GB 白费了。
    final bool isPaused = _packController.isPaused;
    final String partialLabel = recommendedPackProgressLabel(
      progress: _packController.progress.value,
      receivedBytes: _packController.receivedBytes.value,
    );
    return <OnboardingAction>[
      OnboardingAction(
        icon: isPaused ? FushiIcons.play : FushiIcons.download,
        label: hasDownloaded
            ? t.onboarding_step_pack_import_existing_action
            : isPaused
            ? '${t.onboarding_pack_download_resume} ($partialLabel)'
            : '${t.onboarding_step_pack_download_action}'
                  ' ($kRecommendedPackSizeLabel)',
        description: hasDownloaded
            ? t.onboarding_pack_action_import_existing_merge_desc
            : isPaused
            ? t.onboarding_pack_paused_desc
            : t.onboarding_pack_action_download_desc,
        necessity: OnboardingActionNecessity.recommended,
        onPressed: () => unawaited(_downloadPackAndImport()),
      ),
      OnboardingAction(
        icon: FushiIcons.folderOpen,
        label: t.onboarding_step_pack_pick_action,
        description: t.onboarding_pack_action_pick_desc,
        necessity: OnboardingActionNecessity.optional,
        onPressed: () => unawaited(_pickPackFileAndImport()),
      ),
      // 浏览器下载不直接甩一条 9.5 GB 的裸直链：官网下载页上有分片直链
      // （IDM / aria2 能用）、整包镜像和「导入方式选合并」的说明。
      OnboardingAction(
        icon: FushiIcons.openInNew,
        label: t.onboarding_pack_action_website,
        description: t.onboarding_pack_action_website_desc,
        necessity: OnboardingActionNecessity.optional,
        onPressed: () => unawaited(openOfficialDownloadPage()),
      ),
      // 学其他语言 / 不想用推荐包：既有词典管理页（推荐词典目录 + 文件导入）
      // 与音频来源对话框仍是完整入口。
      OnboardingAction(
        icon: FushiIcons.books,
        label: t.onboarding_step_dictionary_action,
        description: t.onboarding_pack_action_dictionary_desc,
        necessity: OnboardingActionNecessity.optional,
        onPressed: () => _pushPage((_) => const DictionaryDialogPage()),
      ),
      OnboardingAction(
        icon: FushiIcons.voice,
        label: t.manage_audio_sources,
        description: t.onboarding_pack_action_audio_desc,
        necessity: OnboardingActionNecessity.optional,
        onPressed: () =>
            showAudioSourcesManagerDialog(context: context, appModel: appModel),
      ),
    ];
  }

  Widget _buildPackStep() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 整步都跟着 controller 走：下载不再属于本页，走开一步再回来（甚至关掉向导
    // 再从设置重开）看到的都是同一个任务的真实状态（BUG-2097）。
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        _packController.stage,
        _packController.progress,
        _packController.receivedBytes,
        _packController.error,
      ]),
      builder: (BuildContext context, _) {
        final String? downloadError = _packController.error.value;
        // 两条失败路径、两套文案：下载失败由 controller 存裸消息，此处才套模板；
        // 选文件失败（BUG-2107）在写入处就已组好整句，直接显示。
        final String? shownError =
            _packPickError ??
            (downloadError == null
                ? null
                : t.onboarding_pack_download_failed(message: downloadError));
        return _OnboardingStepList(
          children: <Widget>[
            OnboardingStepHero(
              icon: FushiIcons.books,
              title: t.onboarding_step_pack_title,
              body: t.onboarding_pack_intro,
            ),
            SizedBox(height: tokens.spacing.card),
            if (shownError != null) ...<Widget>[
              FushiInlineNotice(
                message: shownError,
                severity: FushiNoticeSeverity.error,
              ),
              SizedBox(height: tokens.spacing.gap),
            ],
            if (_packController.isDownloading)
              FushiCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    FushiLinearProgressIndicator(
                      value: _packController.progress.value > 0
                          ? _packController.progress.value
                          : null,
                    ),
                    SizedBox(height: tokens.spacing.gap),
                    Text(
                      '${t.onboarding_pack_downloading} · '
                      '${recommendedPackProgressLabel(progress: _packController.progress.value, receivedBytes: _packController.receivedBytes.value)}',
                      style: textTheme.bodySmall,
                    ),
                    SizedBox(height: tokens.spacing.gap),
                    // 用户最想知道的一件事：现在能不能走开。能。
                    Text(
                      t.onboarding_pack_download_background_hint,
                      style: textTheme.bodySmall!.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    SizedBox(height: tokens.spacing.gap),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: FushiOutlinedButton(
                        onPressed: _packController.requestCancel,
                        child: Text(t.dialog_cancel),
                      ),
                    ),
                  ],
                ),
              )
            else
              OnboardingActionList(
                actions: _packActions(_packController.hasPendingImport),
              ),
          ],
        );
      },
    );
  }

  Widget _buildFinishStep() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<String> modules = <String>[
      for (final OnboardingFeature feature in _visibleModuleFeatures)
        if (_selected.contains(feature)) _featureTitle(feature),
    ];
    final List<String> setup = <String>[
      for (final OnboardingFeature feature in _capabilityFeatures)
        if (_selected.contains(feature)) _featureTitle(feature),
    ];
    return _OnboardingStepList(
      children: <Widget>[
        OnboardingStepHero(
          icon: FushiIcons.success,
          title: t.onboarding_finish_title,
          body: t.onboarding_finish_body,
        ),
        if (!widget.tutorialOnly) SizedBox(height: tokens.spacing.card),
        if (!widget.tutorialOnly)
          FushiCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                OnboardingSummaryRow(
                  label: t.onboarding_finish_summary_modules,
                  items: modules,
                ),
                SizedBox(height: tokens.spacing.card),
                OnboardingSummaryRow(
                  label: t.onboarding_finish_summary_setup,
                  items: setup,
                ),
              ],
            ),
          ),
        // 选了 Fushi 复习：告诉用户在哪复习、已有 Anki 牌组怎么搬过来。Anki 路径的
        // 下一步（制卡后在 Anki 里复习）已在 Anki 配置 / 第一张卡两步讲过，不重复。
        if (!widget.tutorialOnly &&
            _steps.contains(OnboardingStepId.reviewMethod) &&
            _reviewMethod == OnboardingReviewMethod.fushi) ...<Widget>[
          SizedBox(height: tokens.spacing.section),
          OnboardingSectionLabel(title: t.onboarding_finish_next_title),
          SizedBox(height: tokens.spacing.gap),
          for (int i = 0; i < fushiReviewFinishNextSteps().length; i++)
            OnboardingTutorialStep(
              number: i + 1,
              item: fushiReviewFinishNextSteps()[i],
              isLast: i == fushiReviewFinishNextSteps().length - 1,
            ),
        ],
      ],
    );
  }

  IconData _featureIcon(OnboardingFeature feature) {
    switch (feature) {
      case OnboardingFeature.books:
        return FushiIcons.books;
      case OnboardingFeature.web:
        return FushiIcons.globe;
      case OnboardingFeature.manga:
        return FushiIcons.manga;
      case OnboardingFeature.video:
        return FushiIcons.video;
      case OnboardingFeature.music:
        return homeNavItemFor(HomeTab.music).icon;
      case OnboardingFeature.games:
        return FushiIcons.games;
      // 有 tab 的两个模块图标取底栏真值，与底栏/侧栏同一份。
      case OnboardingFeature.browse:
        return homeNavItemFor(HomeTab.browse).icon;
      case OnboardingFeature.lookup:
        return homeNavItemFor(HomeTab.dictionaries).icon;
      case OnboardingFeature.listening:
        return FushiIcons.audiobook;
      case OnboardingFeature.cardCreation:
        return FushiIcons.ankiCard;
      case OnboardingFeature.services:
        return FushiIcons.cloud;
      case OnboardingFeature.sync:
        return FushiIcons.sync;
      case OnboardingFeature.recommendedPack:
        return FushiIcons.books;
      case OnboardingFeature.manualResources:
        return FushiIcons.widgets;
      case OnboardingFeature.anki:
        return FushiIcons.ankiCard;
      case OnboardingFeature.onlineServices:
        return FushiIcons.cloud;
      case OnboardingFeature.fonts:
        return FushiIcons.font;
      case OnboardingFeature.backup:
        return FushiIcons.cloudSync;
      case OnboardingFeature.interconnect:
        return FushiIcons.devices;
    }
  }

  String _featureTitle(OnboardingFeature feature) {
    switch (feature) {
      case OnboardingFeature.books:
        return t.onboarding_feature_books;
      case OnboardingFeature.web:
        return t.nav_web;
      case OnboardingFeature.manga:
        return t.onboarding_feature_manga;
      case OnboardingFeature.video:
        return t.onboarding_feature_video;
      // 标题取底栏标签（同一真值）。
      case OnboardingFeature.music:
        return homeNavItemFor(HomeTab.music).label;
      case OnboardingFeature.games:
        return t.onboarding_feature_games;
      // 新增的六个模块**零新增 i18n**：有 tab 的取底栏标签（同一真值），没 tab 的
      // 取它在设置页一级分类的标题 / 摘要。
      case OnboardingFeature.browse:
        return homeNavItemFor(HomeTab.browse).label;
      case OnboardingFeature.lookup:
        return homeNavItemFor(HomeTab.dictionaries).label;
      case OnboardingFeature.listening:
        return t.settings_destination_listening;
      case OnboardingFeature.cardCreation:
        return t.settings_destination_card_creation;
      case OnboardingFeature.services:
        return t.settings_destination_services;
      case OnboardingFeature.sync:
        return t.settings_destination_sync_backup;
      case OnboardingFeature.recommendedPack:
        return t.onboarding_feature_pack;
      case OnboardingFeature.manualResources:
        return t.onboarding_feature_manual_resources;
      case OnboardingFeature.anki:
        return t.onboarding_feature_review;
      case OnboardingFeature.onlineServices:
        return t.onboarding_online_services_title;
      case OnboardingFeature.fonts:
        return t.onboarding_feature_fonts;
      case OnboardingFeature.backup:
        return t.onboarding_feature_backup;
      case OnboardingFeature.interconnect:
        return t.onboarding_feature_interconnect;
    }
  }

  String _featureHint(OnboardingFeature feature) {
    switch (feature) {
      case OnboardingFeature.books:
        return t.onboarding_feature_books_hint;
      case OnboardingFeature.web:
        // 浏览器模块五端都有，但视频站点 / 网页阅读 / 浏览器扩展各有平台判据：只介绍
        // 本平台真有的能力。
        return webModuleOnboardingHint(WebModuleCapabilities.current());
      case OnboardingFeature.manga:
        return t.onboarding_feature_manga_hint;
      case OnboardingFeature.video:
        return t.onboarding_feature_video_hint;
      case OnboardingFeature.music:
        return t.onboarding_feature_music_hint;
      case OnboardingFeature.games:
        // 非 Windows 的 games 模块是串流接收端，旧提示「仅 Windows 的文本 hook」
        // 不适用。
        return GamesModuleForm.on(isWindows: Platform.isWindows) ==
                GamesModuleForm.streamClient
            ? t.game_stream_module_hint
            : t.onboarding_feature_games_hint;
      // 浏览不是一个设置分类（来源 / 扩展 / 发现 / 下载），用自己的一句话说明；
      // 其余复用各自设置分类的 summary，不新增 key。
      case OnboardingFeature.browse:
        return t.onboarding_feature_browse_hint;
      case OnboardingFeature.lookup:
        return t.dictionary_settings;
      case OnboardingFeature.listening:
        return t.floating_lyric_hint;
      case OnboardingFeature.cardCreation:
        return t.anki_settings_label;
      case OnboardingFeature.services:
        return t.settings_destination_services_summary;
      case OnboardingFeature.sync:
        return t.sync_summary;
      case OnboardingFeature.recommendedPack:
        return t.onboarding_feature_pack_hint;
      case OnboardingFeature.manualResources:
        return t.onboarding_feature_manual_resources_hint;
      case OnboardingFeature.anki:
        return t.onboarding_feature_review_hint;
      case OnboardingFeature.onlineServices:
        return t.onboarding_online_services_hint;
      case OnboardingFeature.fonts:
        return t.onboarding_feature_fonts_hint;
      case OnboardingFeature.backup:
        return t.onboarding_feature_backup_hint;
      case OnboardingFeature.interconnect:
        return t.onboarding_feature_interconnect_hint;
    }
  }
}

// ── 共享 widget（公开，便于脱离 AppModel 做 widget 测试）────────────────

/// 一步的正文列表：页边距统一，内容逐块错峰进场（spacer 不占错峰位）。
///
/// 必须在 [FushiEntranceScope] 下使用（向导在每步的 keyed 子树根上挂了一个），
/// 否则窗口常开、滚动带出的块也会淡入。
class _OnboardingStepList extends StatelessWidget {
  const _OnboardingStepList({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    int slot = 0;
    return ListView(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page,
        // 正文滚到浮动页头（含进度条）底下：顶部让出「状态栏 + 页头」。底部
        // inset 已由向导在按钮行上方摘掉（BUG-2440），这里只补顶部。
        tokens.spacing.card + MediaQuery.paddingOf(context).top,
        tokens.spacing.page,
        tokens.spacing.card,
      ),
      children: <Widget>[
        for (final Widget child in children)
          if (child is SizedBox && child.child == null)
            child
          else
            FushiStaggeredEntrance(index: slot++, child: child),
      ],
    );
  }
}

/// 步骤之间的 M3E 共享 X 轴转场。
///
/// 前进：新步骤自右侧 30px 滑入、旧步骤向左让出；后退方向相反。位移走 spatial
/// 弹簧（落点带极轻回弹），透明度走 effects 弹簧（临界阻尼、不过冲）：旧页在前
/// 35% 淡出，新页在后 65% 淡入，两页不会叠成重影。墨水屏 / 减弱动态效果下
/// [FushiMotionScheme] 时长归零，切换瞬间完成。
class OnboardingStepSwitcher extends StatelessWidget {
  const OnboardingStepSwitcher({
    required this.stepKey,
    required this.forward,
    required this.child,
    super.key,
  });

  /// 当前步骤的身份；变化即触发一次转场。
  final Object stepKey;

  /// 本次换步是否前进（决定滑动方向）。
  final bool forward;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final FushiSpringSpec spatial = context.fushiMotion.spatialDefault;
    final ValueKey<Object> currentKey = ValueKey<Object>(stepKey);
    return AnimatedSwitcher(
      duration: spatial.duration,
      layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
        fit: StackFit.expand,
        children: <Widget>[...previous, if (current != null) current],
      ),
      transitionBuilder: (Widget child, Animation<double> animation) {
        final bool incoming = child.key == currentKey;
        final double direction = forward ? 1 : -1;
        return _OnboardingSharedAxisX(
          animation: animation,
          incoming: incoming,
          offsetSign: incoming ? direction : -direction,
          spatialCurve: spatial.curve,
          child: child,
        );
      },
      child: KeyedSubtree(key: currentKey, child: child),
    );
  }
}

class _OnboardingSharedAxisX extends StatelessWidget {
  const _OnboardingSharedAxisX({
    required this.animation,
    required this.incoming,
    required this.offsetSign,
    required this.spatialCurve,
    required this.child,
  });

  final Animation<double> animation;
  final bool incoming;
  final double offsetSign;
  final Curve spatialCurve;
  final Widget child;

  /// M3 共享轴的位移距离。
  static const double _distance = 30;

  static const Interval _fadeIn = Interval(
    0.35,
    1,
    curve: FushiSpringCurve.effects,
  );

  /// 退场时 animation 由 1 走向 0：取值落到 0.65 以下即完全透明，也就是退场
  /// 时长的前 35%。
  static const Interval _fadeOut = Interval(
    0.65,
    1,
    curve: FushiSpringCurve.effects,
  );

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !incoming,
      child: AnimatedBuilder(
        animation: animation,
        child: child,
        builder: (BuildContext context, Widget? child) {
          final double t = animation.value;
          final double travel = 1 - spatialCurve.transform(t);
          return Opacity(
            opacity: (incoming ? _fadeIn : _fadeOut).transform(t),
            child: Transform.translate(
              offset: Offset(travel * _distance * offsetSign, 0),
              child: child,
            ),
          );
        },
      ),
    );
  }
}

/// 向导底部的导航行：左侧 text「跳过」，右侧 tonal「上一步」+ filled「下一步」。
///
/// M3E 按钮尺寸随宽度换档：宽屏（≥ 480）用 M（56 高），窄屏用 S（40 高），手机上
/// 三颗按钮 + 中文 / 英文标签都放得下。
/// 正文离底还剩多少逻辑像素以内算「已看到底」（吸收亚像素与回弹误差）。
const double kOnboardingMoreBelowSlop = 8;

class OnboardingNavigationBar extends StatelessWidget {
  const OnboardingNavigationBar({
    required this.onNext,
    required this.isLast,
    this.onSkip,
    this.onBack,
    this.moreBelow = false,
    super.key,
  });

  final VoidCallback onNext;
  final bool isLast;

  /// 当前步骤正文下方还有没看到的内容：主按钮显示「往下看」（向下箭头），
  /// [onNext] 此时先翻正文而不换步（反馈 VtbEJzUEYL）。
  final bool moreBelow;

  /// null = 不显示「跳过」（最后一步）。
  final VoidCallback? onSkip;

  /// null = 不显示「上一步」（第一步）。
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.spacing.page,
          tokens.spacing.gap,
          tokens.spacing.page,
          tokens.spacing.card,
        ),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final FushiButtonSize size = constraints.maxWidth >= 480
                ? FushiButtonSize.m
                : FushiButtonSize.s;
            return Row(
              children: <Widget>[
                if (onSkip != null)
                  FushiTextButton(
                    key: const ValueKey<String>('onboarding_skip'),
                    size: size,
                    onPressed: onSkip,
                    child: Text(t.onboarding_action_skip),
                  ),
                const Spacer(),
                if (onBack != null) ...<Widget>[
                  FushiFilledButton.tonal(
                    key: const ValueKey<String>('onboarding_previous'),
                    size: size,
                    onPressed: onBack,
                    child: Text(t.back),
                  ),
                  SizedBox(width: tokens.spacing.gap),
                ],
                FushiFilledButton.icon(
                  key: const ValueKey<String>('onboarding_next'),
                  size: size,
                  onPressed: onNext,
                  iconAlignment: IconAlignment.end,
                  icon: FushiIcon(
                    moreBelow
                        ? FushiIcons.arrowDown
                        : isLast
                        ? FushiIcons.check
                        : FushiIcons.forward,
                  ),
                  label: Text(
                    moreBelow
                        ? t.onboarding_action_scroll_more
                        : isLast
                        ? t.onboarding_action_start
                        : t.onboarding_action_next,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 页头下方的分段进度指示：已走过的段用主色，当前段加粗（M3E 弹簧长高），未到的
/// 段用次级容器色轨道；右侧是等宽数字「当前 / 总数」。每段等宽，段数 = 步骤数
/// ——勾选变化让步骤增减时条也跟着重排。
class OnboardingProgressBar extends StatelessWidget {
  const OnboardingProgressBar({
    required this.current,
    required this.total,
    super.key,
  });

  /// 当前步骤下标（0-based）。
  final int current;
  final int total;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final FushiSpringSpec spring = context.fushiMotion.spatialDefault;
    final _StepTrackStyle style = fushiStyleBySkin<_StepTrackStyle>(
      context,
      // M3E：secondaryContainer 轨（墨水屏 outlineVariant），当前段加粗到 8。
      material: () => _StepTrackStyle(
        track: isEinkTheme(context)
            ? colors.outlineVariant
            : colors.secondaryContainer,
        currentHeight: 8,
      ),
      // Apple：systemFill 细轨，各段等高。
      apple: () =>
          _StepTrackStyle(track: appleColorsOf(context).fill, currentHeight: 4),
    );
    final Color done = FushiRoleColors.of(context).accent;
    final Color track = style.track;
    return Semantics(
      label: '${current + 1} / $total',
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.spacing.page,
          0,
          tokens.spacing.page,
          tokens.spacing.gap,
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: SizedBox(
                height: 8,
                child: Row(
                  children: <Widget>[
                    for (int i = 0; i < total; i++)
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: tokens.spacing.gap / 4,
                          ),
                          child: Center(
                            child: AnimatedContainer(
                              duration: spring.duration,
                              curve: spring.curve,
                              // Apple 不做长高：iOS 分段指示是一条等粗细线。
                              height: i == current ? style.currentHeight : 4,
                              decoration: BoxDecoration(
                                color: i <= current ? done : track,
                                borderRadius: tokens.radii.chipRadius,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            SizedBox(width: tokens.spacing.gap),
            ExcludeSemantics(
              child: Text(
                '${current + 1} / $total',
                style: context.fushiType.labelLargeEmphasized.tabular.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 向导页的正文骨架（[FushiPageScaffold.body]）：步骤内容居中限宽、走共享 X 轴
/// 切换，下面一条按钮行。单独成 widget 是为了让版面回归测试能装出与真页同构的
/// 树（BUG-3202）。
class OnboardingWizardBody extends StatelessWidget {
  const OnboardingWizardBody({
    required this.stepKey,
    required this.forward,
    required this.step,
    required this.navigationBar,
    super.key,
  });

  /// 当前步骤的身份；变化即触发一次转场。
  final Object stepKey;

  /// 本次换步是否前进（决定滑动方向）。
  final bool forward;
  final Widget step;
  final Widget navigationBar;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        // BUG-2440：脚手架的 body 不再扣底部安全区，那一段归下面这条按钮行的
        // SafeArea 认领。步骤正文在按钮行**上方**、够不着屏幕底边，所以先把
        // 底部 inset 从它的 MediaQuery 里摘掉——不摘的话，自己补安全区的步骤
        // （如 [OnlineServicesOnboardingView]）会和按钮行各补一次，在按钮上方
        // 顶出一条 34pt 空白。
        Expanded(
          // BUG-3202：removePadding 读的是**正文自己**的 MediaQuery（本 widget
          // 挂在脚手架 body 里）。脚手架把正文铺到浮动页头底下，并在正文的
          // MediaQuery 顶部 padding 里报「标题行 + 页头（含进度条）」的让位
          // 高度；以前这段写在页面 State.build 里、用的是脚手架**外层**的
          // context（只有桌面标题行那 32px），等于把那份 padding 整个换回
          // 外层的，步骤 hero 就画到进度条上。
          child: MediaQuery.removePadding(
            context: context,
            removeBottom: true,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: _kOnboardingContentMaxWidth,
                ),
                // 步骤切换走 M3E 共享 X 轴：前进新页自右滑入、旧页向左让出，
                // 后退反向；位移是 spatial 弹簧、淡入淡出是 effects。每步一个
                // 进场窗口，hero 与卡片在新页里再错峰进场一次。
                child: OnboardingStepSwitcher(
                  stepKey: stepKey,
                  forward: forward,
                  child: FushiEntranceScope(child: step),
                ),
              ),
            ),
          ),
        ),
        navigationBar,
      ],
    );
  }
}

/// 每一步开头的 hero：插画式图标色块 + 大标题 + 一句说明，左对齐。
///
/// M3E：一朵 primaryContainer 九瓣花形大色块托着图标，旁边点缀 tertiary 四瓣
/// cookie 与 secondary 圆点，进场时花形弹簧放大 + 回正、点缀随后弹出；标题用
/// headline Emphasized。Apple：中性圆底单色图标（强调色只留给交互元素），同一套
/// 大标题排版（Apple 设计系统下字阶自动映射 HIG）。
class OnboardingStepHero extends StatelessWidget {
  const OnboardingStepHero({
    required this.icon,
    required this.title,
    required this.body,
    super.key,
  });

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        FushiSkinSwitch(
          apple: (_) =>
              FushiNeutralIconBadge(icon: icon, size: 64, iconSize: 32),
          material: (_) => OnboardingHeroIllustration(icon: icon),
        ),
        SizedBox(height: tokens.spacing.card),
        Text(title, style: type.headlineMediumEmphasized),
        SizedBox(height: tokens.spacing.gap),
        Text(
          body,
          style: type.bodyLarge.copyWith(color: colors.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// 教程里的热键键帽：一个键一枚、按内容收宽、横向排开（窄屏自动换行）。键名
/// 走快捷键显示的统一入口 [InputBinding.displayParts]，macOS 上是 ⌃ ⌥ D 而不是
/// Ctrl / Alt / D（BUG-3203）。
class OnboardingHotkeyKeycaps extends StatelessWidget {
  const OnboardingHotkeyKeycaps({required this.binding, super.key});

  final InputBinding binding;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<String> parts = binding.displayParts;
    return Wrap(
      spacing: tokens.spacing.gap / 2,
      runSpacing: tokens.spacing.gap / 2,
      children: <Widget>[
        for (int i = 0; i < parts.length; i++)
          KeyCapWidget(
            key: ValueKey<String>('onboarding_hotkey_keycap_$i'),
            logicalKey: binding.key,
            label: parts[i],
            bound: true,
            isModifier: i < parts.length - 1,
            height: 36,
          ),
      ],
    );
  }
}

/// [OnboardingStepHero] 的 M3E 插画式图标色块：主块复用对话框 hero
/// （[FushiDialogHeroIcon]：九瓣饼干形 primaryContainer 底、弹簧放大轻转进场、
/// 墨水屏描边、减弱动态效果静止），旁边点缀一枚 tertiary 四瓣 cookie 与一颗
/// secondary 圆点，在主块落定前后弹出。每步是新的 keyed 子树，换步即重播。
class OnboardingHeroIllustration extends StatelessWidget {
  const OnboardingHeroIllustration({required this.icon, super.key});

  final IconData icon;

  static const double _blob = 104;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final FushiSpringSpec spring = context.fushiMotion.spatialSlow;
    final BorderSide side = eink
        ? BorderSide(color: colors.outline)
        : BorderSide.none;
    Widget accent({
      required double size,
      required ShapeBorder border,
      required Color color,
    }) => TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: spring.duration,
      curve: Interval(0.3, 1, curve: spring.curve),
      builder: (BuildContext context, double v, Widget? child) =>
          Transform.scale(scale: v, child: child),
      child: SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: eink ? colors.surface : color,
            shape: border,
          ),
        ),
      ),
    );
    return ExcludeSemantics(
      child: SizedBox(
        width: _blob + 40,
        height: _blob + 12,
        child: Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            Positioned(
              left: 0,
              top: 12,
              child: FushiDialogHeroIcon(
                icon: icon,
                tone: FushiHeroTone.primary,
                size: _blob,
              ),
            ),
            Positioned(
              right: 0,
              top: 0,
              child: accent(
                size: 40,
                border: MaterialShapeBorder(
                  shape: MaterialShapes.cookie4Sided,
                  side: side,
                ),
                color: colors.tertiaryContainer,
              ),
            ),
            Positioned(
              right: 18,
              bottom: 0,
              child: accent(
                size: 18,
                border: CircleBorder(side: side),
                color: colors.secondaryContainer,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 分组小标题 + 可选的一句提示。
class OnboardingSectionLabel extends StatelessWidget {
  const OnboardingSectionLabel({required this.title, this.hint, super.key});

  final String title;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        FushiSectionTitle.group(title, padding: EdgeInsets.zero),
        if (hint != null) ...<Widget>[
          SizedBox(height: tokens.spacing.gap / 4),
          Text(
            hint!,
            style: theme.textTheme.bodySmall!.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

/// 功能选择步骤里的勾选卡片（M3E 选项卡片）。
///
/// 两态**几何完全一致**：不画描边、文字字重不随选中变化；选中 = secondaryContainer
/// 色块 + 行首图标底从圆弹簧变成 cookie + 右侧勾选标记弹出，卡片圆角随选中形变。
/// 否则同一列卡片会因选中而逐个长高错位。
class OnboardingFeatureTile extends StatelessWidget {
  const OnboardingFeatureTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onToggle,
    super.key,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final FushiSpringSpec spring = context.fushiMotion.spatialFast;
    return Semantics(
      checked: selected,
      child: FushiCard(
        selected: selected,
        morph: true,
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacing.card,
          vertical: tokens.spacing.card * 0.75,
        ),
        onTap: onToggle,
        child: Row(
          children: <Widget>[
            AnimatedSwitcher(
              duration: spring.duration,
              switchInCurve: spring.curve,
              transitionBuilder: (Widget child, Animation<double> animation) =>
                  ScaleTransition(scale: animation, child: child),
              child: FushiListLeadingIcon(
                key: ValueKey<bool>(selected),
                selected ? FushiIcons.filled(icon) : icon,
                shape: selected
                    ? FushiLeadingShape.cookie
                    : FushiLeadingShape.circle,
                tone: selected ? FushiCardTone.primary : FushiCardTone.neutral,
              ),
            ),
            SizedBox(width: tokens.spacing.card),
            Expanded(
              child: Column(
                // 有界父级里默认 max 会把卡片撑满整个可用高度。
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(title, style: tokens.type.listTitle),
                  SizedBox(height: tokens.spacing.gap / 4),
                  Text(
                    subtitle,
                    style: tokens.type.listSubtitle.copyWith(
                      // 选中时副标题跟着卡片前景（onSecondaryContainer）走。
                      color: selected ? null : colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(width: tokens.spacing.gap),
            SizedBox.square(
              dimension: 24,
              child: AnimatedSwitcher(
                duration: spring.duration,
                switchInCurve: spring.curve,
                transitionBuilder:
                    (Widget child, Animation<double> animation) =>
                        ScaleTransition(scale: animation, child: child),
                child: selected
                    ? FushiIcon(
                        FushiIcons.filled(FushiIcons.success),
                        key: const ValueKey<String>(
                          'onboarding_feature_checked',
                        ),
                        color: FushiRoleColors.of(context).accent,
                      )
                    : DecoratedBox(
                        key: const ValueKey<String>(
                          'onboarding_feature_unchecked',
                        ),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: colors.outline, width: 2),
                        ),
                        child: const SizedBox.square(dimension: 20),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「复习方式」一步的选择区：Fushi 复习是主路径、直接呈现；Anki 收在「改用 Anki…」
/// 折叠里，展开才看得到它的说明与选项（所有者 2026-10-16：「anki 放到折叠里面，或者
/// 次级显示，没有推荐一说」——所以两项都不挂「推荐」徽标、不写比较用语）。
///
/// 两个选项是互斥单选，复用功能选择页的 [OnboardingFeatureTile]（几何不随选中变化、
/// 选中走色块 + 勾选标记弹出），折叠沿用 [OnboardingActionList]「其他方式」的弹簧尺寸
/// 过渡与 [OnboardingDisclosureRow]。纯展示：状态与写入在向导页里。
class OnboardingReviewMethodChooser extends StatelessWidget {
  const OnboardingReviewMethodChooser({
    required this.method,
    required this.ankiExpanded,
    required this.onSelect,
    required this.onToggleAnki,
    super.key,
  });

  final OnboardingReviewMethod method;
  final bool ankiExpanded;
  final ValueChanged<OnboardingReviewMethod> onSelect;
  final VoidCallback onToggleAnki;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiSpringSpec spring = context.fushiMotion.spatialDefault;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        OnboardingFeatureTile(
          key: const ValueKey<String>('onboarding_review_fushi'),
          icon: FushiIcons.repeat,
          title: t.onboarding_review_fushi_title,
          subtitle: t.onboarding_review_fushi_desc,
          selected: method == OnboardingReviewMethod.fushi,
          onToggle: () => onSelect(OnboardingReviewMethod.fushi),
        ),
        SizedBox(height: tokens.spacing.gap),
        OnboardingDisclosureRow(
          key: const ValueKey<String>('onboarding_review_anki_toggle'),
          icon: FushiIcons.ankiCard,
          title: t.onboarding_review_anki_toggle,
          expanded: ankiExpanded,
          onToggle: onToggleAnki,
        ),
        ClipRect(
          child: FushiAnimatedSize(
            duration: spring.duration,
            curve: spring.curve,
            alignment: AlignmentDirectional.topStart,
            child: ankiExpanded
                ? Padding(
                    padding: EdgeInsets.only(top: tokens.spacing.gap),
                    child: OnboardingFeatureTile(
                      key: const ValueKey<String>('onboarding_review_anki'),
                      icon: FushiIcons.ankiCard,
                      title: t.onboarding_review_anki_title,
                      subtitle: t.onboarding_review_anki_desc,
                      selected: method == OnboardingReviewMethod.anki,
                      onToggle: () => onSelect(OnboardingReviewMethod.anki),
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ),
      ],
    );
  }
}

/// 欢迎步的「用 Fushi 做什么」二选一：学外语 / 只看书、看番、听书。互斥单选，复用
/// 功能选择页的 [OnboardingFeatureTile]（几何不随选中变化、选中走色块 + 勾选标记弹出），
/// 与 [OnboardingReviewMethodChooser] 同款。纯展示：状态与预设在向导页里。
class OnboardingUsagePurposeChooser extends StatelessWidget {
  const OnboardingUsagePurposeChooser({
    required this.purpose,
    required this.onSelect,
    super.key,
  });

  final OnboardingUsagePurpose purpose;
  final ValueChanged<OnboardingUsagePurpose> onSelect;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        OnboardingFeatureTile(
          key: const ValueKey<String>('onboarding_purpose_learning'),
          icon: FushiIcons.language,
          title: t.onboarding_purpose_learning_title,
          subtitle: t.onboarding_purpose_learning_desc,
          selected: purpose == OnboardingUsagePurpose.languageLearning,
          onToggle: () => onSelect(OnboardingUsagePurpose.languageLearning),
        ),
        SizedBox(height: tokens.spacing.gap),
        OnboardingFeatureTile(
          key: const ValueKey<String>('onboarding_purpose_media'),
          icon: FushiIcons.books,
          title: t.onboarding_purpose_media_title,
          subtitle: t.onboarding_purpose_media_desc,
          selected: purpose == OnboardingUsagePurpose.mediaOnly,
          onToggle: () => onSelect(OnboardingUsagePurpose.mediaOnly),
        ),
      ],
    );
  }
}

/// 功能卡片的响应式排布：宽屏两列（同一行用 [IntrinsicHeight] 拉齐高度），窄屏
/// 一列。
class OnboardingFeatureGrid extends StatelessWidget {
  const OnboardingFeatureGrid({required this.tiles, super.key});

  final List<OnboardingFeatureTile> tiles;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final int columns =
            constraints.maxWidth >= _kOnboardingTwoColumnMinWidth ? 2 : 1;
        final List<Widget> rows = <Widget>[];
        for (int start = 0; start < tiles.length; start += columns) {
          final List<Widget> cells = <Widget>[];
          for (int column = 0; column < columns; column++) {
            if (column > 0) cells.add(SizedBox(width: tokens.spacing.gap));
            final int index = start + column;
            cells.add(
              Expanded(
                child: index < tiles.length
                    ? tiles[index]
                    : const SizedBox.shrink(),
              ),
            );
          }
          rows.add(
            Padding(
              padding: EdgeInsets.only(bottom: tokens.spacing.gap),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: cells,
                ),
              ),
            ),
          );
        }
        return Column(children: rows);
      },
    );
  }
}

/// 引导动作的「我要不要点」。
///
/// 用户盯着一屏按钮时的第一个问题不是「这是什么」，而是「我该不该点」。所以必要性
/// 和说明文字一样是 [OnboardingAction] 的**必填**字段，而不是某些按钮碰巧带上的
/// 装饰——结构上填不了「没说明的按钮」，才不会再长出一排看不懂的图标。
enum OnboardingActionNecessity {
  /// 不点这一步就走不通（例：还没连上 Anki 时的「测试连接」「安装 Anki」）。
  mustDo,

  /// 多数人应该点（例：推荐包的「下载并导入」）。
  recommended,

  /// 按需，跳过没有副作用（例：「打开词典管理」）。
  optional,
}

/// 引导里的一个可执行动作：图标 + 标题 + **一句「点了会发生什么」** + 必要性。
@immutable
class OnboardingAction {
  const OnboardingAction({
    required this.icon,
    required this.label,
    required this.description,
    required this.necessity,
    required this.onPressed,
    this.trailing,
  });

  final IconData icon;
  final String label;

  /// 点下去会发生什么。**不能省**：省掉它就退回「一排不知道干什么的按钮」。
  final String description;

  final OnboardingActionNecessity necessity;

  /// null 表示当前不可点（例：正在拉取牌组时的刷新）。
  final VoidCallback? onPressed;

  /// 行尾附加件（进度圈等）。
  final Widget? trailing;
}

/// 必要性徽标的两份取值：词 + 底色。**词**才是承载信息的那个——单色屏和色觉障碍
/// 下也读得出「必做」还是「可选」，颜色只是加强。
class _NecessityStyle {
  const _NecessityStyle(this.label, this.color);

  final String label;

  /// null = 中性底（[FushiTagChip] 的默认 overlay 面），给「可选」用。
  final Color? color;
}

_NecessityStyle _necessityStyle(
  OnboardingActionNecessity necessity,
  ColorScheme colors,
) {
  switch (necessity) {
    case OnboardingActionNecessity.mustDo:
      return _NecessityStyle(
        t.onboarding_action_badge_required,
        colors.errorContainer,
      );
    case OnboardingActionNecessity.recommended:
      return _NecessityStyle(
        t.onboarding_action_badge_recommended,
        colors.primaryContainer,
      );
    case OnboardingActionNecessity.optional:
      return _NecessityStyle(t.onboarding_action_badge_optional, null);
  }
}

/// 「必做 / 推荐 / 可选」徽标。走共享的 [FushiTagChip]（圆角、字号、前景对比度都
/// 由它统一算），不自己搭 Container + BoxDecoration。
class OnboardingNecessityBadge extends StatelessWidget {
  const OnboardingNecessityBadge({required this.necessity, super.key});

  final OnboardingActionNecessity necessity;

  @override
  Widget build(BuildContext context) {
    final _NecessityStyle style = _necessityStyle(
      necessity,
      Theme.of(context).colorScheme,
    );
    return FushiTagChip(label: style.label, color: style.color);
  }
}

/// 渲染一条 [OnboardingAction]：分段卡片里的一行，整行可点；行首按必要性着色的
/// M3E 图标底，标题右边挂必要性徽标，下面是说明。
///
/// [index] / [count] 是它在所在分组里的位置（决定首尾大圆角与 2px 行缝）；默认
/// 单行成组（四角全圆）。
class OnboardingActionTile extends StatelessWidget {
  const OnboardingActionTile({
    required this.action,
    this.index = 0,
    this.count = 1,
    super.key,
  });

  final OnboardingAction action;
  final int index;
  final int count;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool enabled = action.onPressed != null;
    final Widget? trailing =
        action.trailing ??
        (enabled
            ? FushiIcon(FushiIcons.chevronRight, color: colors.onSurfaceVariant)
            : null);
    final FushiCardTone tone = switch (action.necessity) {
      OnboardingActionNecessity.mustDo => FushiCardTone.primary,
      OnboardingActionNecessity.recommended => FushiCardTone.secondary,
      OnboardingActionNecessity.optional => FushiCardTone.neutral,
    };
    return FushiGroupedListItem(
      index: index,
      count: count,
      onTap: action.onPressed,
      child: Opacity(
        opacity: enabled ? 1 : FushiStateLayer.disabledContent,
        child: Padding(
          padding: EdgeInsets.all(tokens.spacing.card),
          child: Row(
            children: <Widget>[
              FushiListLeadingIcon(action.icon, tone: tone),
              SizedBox(width: tokens.spacing.card),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            action.label,
                            style: tokens.type.listTitle,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        SizedBox(width: tokens.spacing.gap / 2),
                        OnboardingNecessityBadge(necessity: action.necessity),
                      ],
                    ),
                    SizedBox(height: tokens.spacing.gap / 4),
                    // 说明是完整的一两句话，不截断。
                    Text(
                      action.description,
                      style: theme.textTheme.bodyMedium!.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (trailing != null) ...<Widget>[
                SizedBox(width: tokens.spacing.gap),
                trailing,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 可展开的一行（「其他方式」「高级：…」）：展开箭头随状态弹簧翻转。
class OnboardingDisclosureRow extends StatelessWidget {
  const OnboardingDisclosureRow({
    required this.icon,
    required this.title,
    required this.expanded,
    required this.onToggle,
    super.key,
  });

  final IconData icon;
  final String title;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final FushiSpringSpec spring = context.fushiMotion.spatialFast;
    return Semantics(
      expanded: expanded,
      child: FushiListItem(
        leading: FushiIcon(icon),
        title: Text(title),
        trailing: AnimatedRotation(
          turns: expanded ? 0.5 : 0,
          duration: spring.duration,
          curve: spring.curve,
          child: const FushiIcon(FushiIcons.expandMore),
        ),
        onTap: onToggle,
      ),
    );
  }
}

/// 一步的动作列表：必做 / 推荐的动作摊开成一组分段卡片；有主线时，可选动作收进
/// 「其他方式」折叠组（默认收起，展开 / 收起走弹簧尺寸过渡）。没有主线动作（这一步
/// 全是可选）时就全部摊开——折叠一个只有可选项的列表等于把整页藏起来。
class OnboardingActionList extends StatefulWidget {
  const OnboardingActionList({required this.actions, super.key});

  final List<OnboardingAction> actions;

  @override
  State<OnboardingActionList> createState() => _OnboardingActionListState();
}

class _OnboardingActionListState extends State<OnboardingActionList> {
  bool _moreExpanded = false;

  List<Widget> _group(List<OnboardingAction> actions) => <Widget>[
    for (int i = 0; i < actions.length; i++)
      OnboardingActionTile(action: actions[i], index: i, count: actions.length),
  ];

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiSpringSpec spring = context.fushiMotion.spatialDefault;
    final List<OnboardingAction> primary = <OnboardingAction>[
      for (final OnboardingAction action in widget.actions)
        if (action.necessity != OnboardingActionNecessity.optional) action,
    ];
    final List<OnboardingAction> secondary = <OnboardingAction>[
      for (final OnboardingAction action in widget.actions)
        if (action.necessity == OnboardingActionNecessity.optional) action,
    ];
    final bool collapsible = primary.isNotEmpty && secondary.isNotEmpty;
    if (!collapsible) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _group(<OnboardingAction>[...primary, ...secondary]),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ..._group(primary),
        SizedBox(height: tokens.spacing.gap),
        OnboardingDisclosureRow(
          icon: FushiIcons.moreHoriz,
          title: t.onboarding_actions_more,
          expanded: _moreExpanded,
          onToggle: () => setState(() => _moreExpanded = !_moreExpanded),
        ),
        ClipRect(
          child: AnimatedSize(
            duration: spring.duration,
            curve: spring.curve,
            alignment: AlignmentDirectional.topStart,
            child: _moreExpanded
                ? Padding(
                    padding: EdgeInsets.only(top: tokens.spacing.gap),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: _group(secondary),
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ),
      ],
    );
  }
}

/// 单个配置步骤的内容骨架（hero + 动作列表）。
class OnboardingStepView extends StatelessWidget {
  const OnboardingStepView({
    required this.icon,
    required this.title,
    required this.body,
    this.actions = const <OnboardingAction>[],
    super.key,
  });

  final IconData icon;
  final String title;
  final String body;

  /// 本步的可执行动作。类型是 [OnboardingAction] 而不是裸 [Widget]：说明和必要性
  /// 因此是**结构上必填**的，而不是某些按钮碰巧带上的东西。
  final List<OnboardingAction> actions;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return _OnboardingStepList(
      children: <Widget>[
        OnboardingStepHero(icon: icon, title: title, body: body),
        if (actions.isNotEmpty) ...<Widget>[
          SizedBox(height: tokens.spacing.card),
          OnboardingActionList(actions: actions),
        ],
      ],
    );
  }
}

/// 功能操作教程的一条动作：用图标帮助扫读，标题说「做什么」，说明说「怎么做」。
/// [extra] 是说明下方的附加内容（例：热键键帽）。
@immutable
class OnboardingTutorialItem {
  const OnboardingTutorialItem({
    required this.icon,
    required this.title,
    required this.description,
    this.extra,
  });

  final IconData icon;
  final String title;
  final String description;
  final Widget? extra;
}

/// 功能操作教程页面。与配置步骤的 [OnboardingStepView] 分开：配置页强调按钮的
/// 必要性，操作页强调有顺序的「先做什么、再做什么」——竖向 stepper（编号圆点 +
/// 连线），不能用一排可选按钮冒充教程。
class OnboardingOperationTutorialView extends StatelessWidget {
  const OnboardingOperationTutorialView({
    required this.icon,
    required this.title,
    required this.body,
    required this.items,
    this.preface,
    this.actions = const <OnboardingAction>[],
    super.key,
  });

  final IconData icon;
  final String title;
  final String body;

  /// hero 与步骤之间的引子（例：练习句子卡）。
  final Widget? preface;
  final List<OnboardingTutorialItem> items;
  final List<OnboardingAction> actions;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return _OnboardingStepList(
      children: <Widget>[
        OnboardingStepHero(icon: icon, title: title, body: body),
        SizedBox(height: tokens.spacing.card),
        if (preface != null) ...<Widget>[
          preface!,
          SizedBox(height: tokens.spacing.card),
        ],
        for (int index = 0; index < items.length; index++)
          OnboardingTutorialStep(
            number: index + 1,
            item: items[index],
            isLast: index == items.length - 1,
          ),
        if (actions.isNotEmpty) ...<Widget>[
          SizedBox(height: tokens.spacing.gap),
          OnboardingActionList(actions: actions),
        ],
      ],
    );
  }
}

/// 竖向 stepper 的一格：左列编号圆点 + 向下的连线，右列图标标题 + 说明 + 附加。
class OnboardingTutorialStep extends StatelessWidget {
  const OnboardingTutorialStep({
    required this.number,
    required this.item,
    required this.isLast,
    super.key,
  });

  final int number;
  final OnboardingTutorialItem item;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            width: 32,
            child: Column(
              children: <Widget>[
                // 步骤圆：中性底 + 数字（教程列表没有「当前步」，全部中性）。
                FushiStepNumberBadge(number: number),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 2,
                      margin: EdgeInsets.symmetric(
                        vertical: tokens.spacing.gap / 2,
                      ),
                      color: colors.outlineVariant,
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(width: tokens.spacing.gap),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(
                bottom: isLast ? 0 : tokens.spacing.card,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      FushiIcon(
                        item.icon,
                        size: 18,
                        color: colors.onSurfaceVariant,
                      ),
                      SizedBox(width: tokens.spacing.gap / 2),
                      Expanded(
                        child: Text(item.title, style: tokens.type.listTitle),
                      ),
                    ],
                  ),
                  SizedBox(height: tokens.spacing.gap / 4),
                  Text(
                    item.description,
                    style: theme.textTheme.bodyMedium!.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  if (item.extra != null) ...<Widget>[
                    SizedBox(height: tokens.spacing.gap),
                    item.extra!,
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 完成页里的一行「标签 + 一组 chip」；空集合显示「无」。
class OnboardingSummaryRow extends StatelessWidget {
  const OnboardingSummaryRow({
    required this.label,
    required this.items,
    super.key,
  });

  final String label;
  final List<String> items;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: tokens.type.sectionLabel),
        SizedBox(height: tokens.spacing.gap / 2),
        if (items.isEmpty)
          Text(
            t.onboarding_finish_summary_none,
            style: theme.textTheme.bodyMedium!.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          )
        else
          Wrap(
            spacing: tokens.spacing.gap / 2,
            runSpacing: tokens.spacing.gap / 2,
            children: <Widget>[
              for (final String item in items) FushiTagChip(label: item),
            ],
          ),
      ],
    );
  }
}

/// 查词教程的练习句子卡：标签 + 大字号句子 + 一句「点开去查」提示，整卡可点。
///
/// 句子本身不在向导里做逐字点词——那要把查词弹窗栈整套搬进向导；点卡片把整句喂进
/// 真实查词页（源文本条 + 嵌套弹窗 + 加号制卡），用户在那里练的就是产品里的真路径。
class OnboardingSampleSentenceCard extends StatelessWidget {
  const OnboardingSampleSentenceCard({
    required this.sentence,
    required this.onTap,
    super.key,
  });

  final String sentence;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ThemeData theme = Theme.of(context);
    // 示例句是卡片里的高亮信息块。M3E：tertiaryContainer 饱和色块（与主色的
    // 填充按钮区分开）；Apple：中性 tertiaryFill 填充，强调色只上在手势图标上。
    final ColorScheme colors = theme.colorScheme;
    final _SampleBlockStyle style = fushiStyleBySkin<_SampleBlockStyle>(
      context,
      material: () => _SampleBlockStyle(
        tone: FushiCardTone.tertiary,
        foreground: colors.onTertiaryContainer,
        secondary: colors.onTertiaryContainer.withValues(alpha: 0.78),
        glyph: colors.onTertiaryContainer,
      ),
      apple: () => _SampleBlockStyle(
        fill: fushiNeutralBlockColor(context),
        tone: FushiCardTone.neutral,
        foreground: fushiNeutralBlockForeground(context),
        secondary: fushiNeutralSecondaryForeground(context),
        glyph: fushiAccentForeground(context),
      ),
    );
    final Color foreground = style.foreground;
    final Color secondary = style.secondary;
    return FushiCard(
      color: style.fill,
      tone: style.tone,
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              FushiIcon(FushiIcons.touch, size: 18, color: style.glyph),
              SizedBox(width: tokens.spacing.gap / 2),
              Text(
                t.onboarding_sample_sentence_label,
                style: tokens.type.sectionLabel.copyWith(color: secondary),
              ),
            ],
          ),
          SizedBox(height: tokens.spacing.gap),
          Text(
            sentence,
            style: context.fushiType.headlineSmall.copyWith(color: foreground),
          ),
          SizedBox(height: tokens.spacing.gap),
          Text(
            t.onboarding_sample_sentence_hint,
            style: theme.textTheme.bodySmall!.copyWith(color: secondary),
          ),
        ],
      ),
    );
  }
}

/// 引导页步骤条的两套外观：轨道色与当前段高度。
@immutable
final class _StepTrackStyle implements FushiSkinStyle {
  const _StepTrackStyle({required this.track, required this.currentHeight});

  /// 未到段的轨道色。
  final Color track;

  /// 当前段的高度（其余段 4）。
  final double currentHeight;
}

/// 示例句高亮块的两套外观：M3E 是 tertiaryContainer 饱和色块（与主色的填充按钮
/// 区分开）；Apple 是中性 tertiaryFill 填充，强调色只上在手势图标上。
@immutable
final class _SampleBlockStyle implements FushiSkinStyle {
  const _SampleBlockStyle({
    this.fill,
    required this.tone,
    required this.foreground,
    required this.secondary,
    required this.glyph,
  });

  /// 显式底色；null = 按 [tone] 取卡片色调底。
  final Color? fill;
  final FushiCardTone tone;
  final Color foreground;
  final Color secondary;

  /// 手势图标色。
  final Color glyph;
}
