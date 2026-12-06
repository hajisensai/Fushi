import 'dart:async';
import 'dart:io';

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsFieldDef, SrsNoteTypeView;
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi_engine/mining/sentence_audio_format.dart';
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi/src/anki/anki_backup_word_reader.dart';
import 'package:fushi/src/anki/anki_deck_reposition_dialogs.dart';
import 'package:fushi/src/anki/ankiconnect_probe_message.dart';
import 'package:fushi/src/anki/ankimobile_mined_ledger.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart'
    show pickFilesByExtensions;
import 'package:file_picker/file_picker.dart' show FilePickerResult;
import 'package:fushi/src/anki/anki_media_dedup_dialogs.dart';
import 'package:fushi/src/anki/anki_settings_actions.dart';
import 'package:fushi/src/anki/lapis_backup_retention.dart';
import 'package:fushi/src/anki/mining_media_quality_labels.dart';
import 'package:fushi/src/anki/lapis_style_editor_page.dart';
import 'package:fushi/src/anki/anki_config_controls.dart';
import 'package:fushi/src/anki/anki_view_model.dart';
import 'package:fushi/src/anki/anki_video_template_entry.dart';
import 'package:fushi/src/anki/lapis_template_service.dart';
import 'package:fushi/src/anki/pending_mining/pending_mines_page.dart';
import 'package:fushi/src/anki/sync_client/anki_sync_client_section.dart';
import 'package:fushi/src/media/audiobook/mining_audio_clip.dart'
    show kMiningPadMaxMs;
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show
        MiningAnimatedFormat,
        MiningClipFormat,
        MiningStillFormat,
        VideoMiningImageMode;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/module_registry.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/mining/gal_mining_settings.dart';
import 'package:fushi/src/mining/gal_mining_settings_text.dart';
import 'package:fushi/src/mining/video_online_mining_mode.dart';
import 'package:fushi/src/mining/untimed_sentence_audio.dart';
import 'package:fushi/src/mining/sentence_audio_source_text.dart';
import 'package:fushi_engine/mining/sentence_audio_source.dart'
    show SentenceAudioSourcePick;
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/profile/profile_selector.dart';
import 'package:fushi/src/settings/settings_search.dart';
import 'package:fushi_engine/srs/srs_builtin.dart'
    show kSrsBuiltinFushiCardKey, srsBuiltinNoteTypeSpec;
import 'package:fushi/src/pages/implementations/srs/srs_card_appearance_page.dart'
    show openSrsCardAppearancePage;
import 'package:fushi/src/pages/implementations/srs/srs_note_type_editor_page.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi_failures/fushi_failures.dart'
    show NativeLibraryUnavailableError;

enum AnkiSettingsPanel { connection, lapis, maintenance, fields, media }

/// 设置 › 制卡「Anki」分组里的一行。分组本身是 schema 的折叠分组
/// （settings_schema_card_creation.dart 的 `_ankiSection`），各行经
/// `SettingsCustomItem.rows` 逐行渲染（每行一个 [AnkiSettingsBody]，与同组的子页
/// 入口行同一分段规则）；哪些行出现由 schema 侧的 `ankiSectionRowsFor` 决定。
enum AnkiSectionRow {
  profile,
  fetch,
  createLapis,
  notice,
  deck,
  noteType,
  reposition,
  autoReposition,
  duplicateScope,
  backupImport,
  batchMining,
  queueUndelivered,
  pendingLanding,
  pendingMines,

  // 两种目标都生效的分组（「卡片内容」「制卡提示」「默认标签」）：排在「Anki」分组
  // 之后，由 schema 各自成组。
  allowDuplicates,
  overwriteScope,
  compactGlossaries,
  noticeSuccess,
  noticeDuplicate,
  globalTags,
  tags,
  tagIncludeFushi,
  tagIncludeCategory,
  tagBookName,
  tagNestTitleUnderCategory,
  tagCharPosition,
}

/// 设置 › 制卡的正文：只有挖词目标切换条与「Fushi 复习」分组（目标为复习时）。
/// 当前目标的 Anki 配置、以及两种目标都生效的「卡片内容」「制卡提示」「默认标签」
/// 都是 schema 分组（settings_schema_card_creation.dart），Anki 分组紧跟在正文之后
/// （2026-10-31 重排：此前通用分组在正文里、排在 Anki 配置前面）。
///
/// [panel] 非空 = 子页正文；[row] 非空 = schema 分组里的一行（见 [AnkiSectionRow]）。
/// 正文自身不滚动，由设置宿主或子页提供滚动容器。
class AnkiSettingsBody extends ConsumerStatefulWidget {
  const AnkiSettingsBody({super.key, this.panel, this.row})
    : assert(panel == null || row == null);

  final AnkiSettingsPanel? panel;
  final AnkiSectionRow? row;

  @override
  ConsumerState<AnkiSettingsBody> createState() => _AnkiSettingsBodyState();
}

class _AnkiSettingsBodyState extends ConsumerState<AnkiSettingsBody>
    with StateResourceScope<AnkiSettingsBody> {
  AppModel get appModel => ref.watch(appProvider);
  ThemeData get theme => Theme.of(context);
  TextTheme get textTheme => theme.textTheme;

  /// 「创建 Lapis 卡组」在途标记（UI 层，独立于 vm 的 isFetching）。vm 的
  /// createLapisSetup 内部复用 isFetching，若两行 spinner 都读它，点 Lapis 时
  /// 「刷新」行也会转圈——各行只对自己的动作显示 busy。
  bool _creatingLapis = false;

  /// Lapis 样式区（备份/恢复/应用）在途标记：这几个动作都写同一个 note
  /// type，互斥防重入。
  bool _lapisBusy = false;

  /// 「代装 AnkiConnect」进行中。与 [_lapisBusy] 分开：两者操作对象不同
  /// （一个是 Anki 的插件目录，一个是 note type），互不阻塞。
  bool _addonInstallBusy = false;

  /// 「换一个空闲端口」进行中。端口扫描是一串 bind 尝试，最坏情况会连试 200 次，
  /// 必须防重入，否则两次点击会各挑一个端口、后完成的那次覆盖前一次。
  bool _portRepairBusy = false;
  bool _ankiLaunchBusy = false;

  /// 媒体去重在途标记（扫描/执行互斥防重入）。
  bool _dedupBusy = false;

  /// 移动端后端切换包含持久化与 provider 换代，必须串行，避免快速往返点击
  /// 以 Future 完成顺序覆盖最后一次手势。
  bool _ankiBackendBusy = false;

  /// 「导入 Anki 备份用于查重」在途（选文件 + 解包 + 读库，大备份要几秒）。
  bool _ankiBackupImportBusy = false;

  /// 导入快照当前条数；null = 还没从账本读出来。
  int? _ankiBackupImportedCount;

  /// 「当前笔记类型能否播放同步视频片段」的探测结果，按 [_clipSupportProbeFor]
  /// （设置对象身份）缓存：换笔记类型 / 改映射 / 适配回来都会产生新设置对象而重探，
  /// 普通重建不重复打 Anki。
  Future<bool?>? _clipSupportProbe;
  AnkiSettings? _clipSupportProbeFor;

  /// 本平台的原生 Anki 后端是否受限、因而提供「改用 AnkiConnect」这个开关。
  /// 与 [PlatformServices.offersMobileAnkiConnectChoice] 同义：iOS 的 AnkiMobile
  /// 只有加卡的 URL scheme，Android 的 AnkiDroid 走 Content Provider（能改模板，
  /// 但读不到 collection.media，做不了媒体去重）；桌面本来就走 AnkiConnect，
  /// 没有这条支路。
  static final bool _isMobileAnkiPlatform =
      Platform.isAndroid || Platform.isIOS;

  /// 是否提供「代装 AnkiConnect」入口。
  ///
  /// 只有 Windows：代装依赖从**正在运行的 Anki 进程**读出它自己的 exe 路径，
  /// 而这套进程枚举目前只有 Win32 实现（见 `AnkiDesktopForeground`）。
  ///
  /// 这里刻意**不**把「Anki 此刻在不在跑」也作为显示条件：藏起来用户根本发现
  /// 不了这个功能，更不会知道前提是先开 Anki。入口常显、点下去再探测并如实
  /// 告知「请先启动 Anki」，比静默消失有用。顺带也避免了每帧去枚举顶层窗口。
  static final bool _supportsAddonInstall = Platform.isWindows;

  /// 是否提供「换一个空闲端口」入口。
  ///
  /// 桌面三端都行：改端口要同时写本机 Anki 的 `addons21/<id>/meta.json`，而
  /// [locateAnkiDataDir] 在 Windows/macOS/Linux 都有实现（不像代装那样依赖 Win32
  /// 进程枚举）。手机连的是局域网另一台机上的 Anki，插件配置不在本机，改不了。
  static final bool _supportsPortRepair =
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  /// 是否提供「启动 Anki」三行（issue #1949）：桌面三端。「从运行中的 Anki 检测」
  /// 依赖 Win32 进程枚举，只在 Windows 出现。
  static final bool _supportsAnkiDesktopLaunch =
      AnkiDesktopLauncher.isSupported;
  static final bool _supportsAnkiExecutableDetect = Platform.isWindows;

  @override
  void initState() {
    super.initState();
    if (widget.row == AnkiSectionRow.backupImport && Platform.isIOS) {
      unawaited(_loadAnkiBackupImportedCount());
    }
    // 重排入口的门控要的是「连着的那一端此刻能不能重排」：新版 AnkiConnect 禁止
    // 直接写 due，没有原生 scheduling.repositionNewCards 就不能重排。探测一次网络
    // 往返，只在真要画这两行时发起。
    if (widget.row == null ||
        widget.row == AnkiSectionRow.reposition ||
        widget.row == AnkiSectionRow.autoReposition) {
      schedulePostFrame((_) {
        if (!mounted) return;
        ref.read(ankiViewModelProvider.notifier).probeDeckReposition();
      });
    }
    if (widget.row != null) return;
    if (widget.panel != null && widget.panel != AnkiSettingsPanel.maintenance) {
      return;
    }
    // 媒体去重区的门控要的是「此刻真能不能用」，不是后端类型（手机连局域网
    // 桌面 Anki 时后端类型说支持、媒体目录本机却不存在）。探测要一次网络往返，
    // 只在真正需要这个结论的设置页发起，不塞进 vm 构造。
    schedulePostFrame((_) {
      if (!mounted) return;
      ref.read(ankiViewModelProvider.notifier).probeMediaMaintenance();
    });
  }

  @override
  Widget build(BuildContext context) {
    final uiState = ref.watch(ankiViewModelProvider);
    final vm = ref.read(ankiViewModelProvider.notifier);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    if (widget.panel != null) {
      return switch (widget.panel!) {
        AnkiSettingsPanel.connection => _buildConnectionPanel(uiState, vm),
        AnkiSettingsPanel.lapis =>
          vm.supportsNoteTypeEditing
              ? _buildLapisPanel(uiState, vm)
              : const SizedBox.shrink(),
        AnkiSettingsPanel.maintenance =>
          (uiState.mediaMaintenanceAvailable ?? vm.supportsMediaMaintenance)
              ? _buildMaintenancePanel(uiState, vm)
              : const SizedBox.shrink(),
        AnkiSettingsPanel.fields =>
          uiState.isConfigured
              ? _buildFieldsPanel(uiState, vm)
              : const SizedBox.shrink(),
        AnkiSettingsPanel.media => _buildMediaPanel(uiState, vm),
      };
    }

    if (widget.row != null) {
      return _buildAnkiSectionRow(widget.row!, uiState, vm, tokens);
    }

    // 复习模块开着且目标 = Fushi 复习时，「Fushi 复习」分组展开牌组 / 笔记类型 /
    // 字段映射；否则它只剩一行目标（或「开启 Fushi 复习」入口）。Anki 专属项全在
    // schema 的「Anki」折叠分组里，不在正文。
    final bool srsEnabled = ref.watch(srsModuleEnabledProvider);
    // 分段行选中哪一档读挖词目标的有效值（[MiningDestination.reviewsInFushi]）；「Fushi 复习」
    // 分组只在卡真落进本机复习时展开（[MiningDestination.landsInLocalReview]；开着「制卡到
    // 已配对设备」时落点由主机决定，本机牌组 / 笔记类型不生效）。
    final AnkiSettingsReviewLayout layout = ankiSettingsReviewLayoutFor(
      ref.watch(miningDestinationProvider),
    );
    final bool toReview = layout.targetRowSelectsReview;

    // 首屏各分组错峰进场（M3E spring；墨水屏 / 减弱动态效果下瞬间到位）。
    int entrance = 0;
    // 带稳定 key：目标切换时分组内容增减，进场外壳不串到别的分组上。
    Widget enter(String id, Widget child) => FushiStaggeredEntrance(
      key: ValueKey<String>(id),
      index: entrance++,
      child: child,
    );
    return FushiEntranceScope(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 挖词目标：与「下载」的引擎选择同一形态——一个分组、一条分段行，说明随
          // 当前目标变化、在卡片内；选中哪个，下面才展开哪个的设置。
          enter(
            'card_section_target',
            AdaptiveSettingsSection(
              title: t.settings_card_creation_section_destination,
              children: <Widget>[
                SettingsSearchTarget(
                  id: 'card_creation.anki.srs_mining_target',
                  child: _buildMiningTargetRow(
                    srsEnabled: srsEnabled,
                    toReview: toReview,
                  ),
                ),
              ],
            ),
          ),
          if (layout.showsReviewSection)
            enter(
              'card_section_srs',
              AdaptiveSettingsSection(
                title: t.srs_mining_target_srs,
                children: <Widget>[
                  ..._buildSrsMiningRows(),
                  // 后台制卡（反馈 Rl00Di264R）：制卡入队立即返回，卡片在后台依次写进
                  // 复习。装饰链每次制卡现读这个偏好，改完即生效。
                  SettingsSearchTarget(
                    id: 'card_creation.srs.background_mining',
                    child: AdaptiveSettingsSwitchRow(
                      icon: FushiIcons.checklist,
                      showIcon: true,
                      title: t.srs_mining_background_title,
                      subtitle: t.srs_mining_background_hint,
                      value: appModel.prefsRepo.srsMiningBackground,
                      onChanged: (bool v) async {
                        await appModel.prefsRepo.setSrsMiningBackground(
                          value: v,
                        );
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
                  // 切到 Fushi 复习之前排队等发往 Anki 的卡：有才显示。由本分组按
                  // 张数决定入不入列，末行才拿得到组尾圆角（#ZWr6B6u_RM）。
                  if (pendingMineCountOf(ref) > 0)
                    const SettingsSearchTarget(
                      id: 'card_creation.anki.pending_mines',
                      child: PendingMinesEntryRow(),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 挖词目标分段条（Fushi 复习 / Anki）。复习模块关着时选「Fushi 复习」先确认一次：
  /// 开模块 + 改目标（[_enableFushiReview]）；取消则仍是 Anki。
  Widget _buildMiningTargetRow({
    required bool srsEnabled,
    required bool toReview,
  }) {
    return AdaptiveSettingsSegmentedRow<SrsMiningTarget>(
      key: const ValueKey<String>('card-target-switch'),
      title: t.card_target_destination_title,
      subtitle: toReview ? t.card_target_srs_hint : t.card_target_anki_hint,
      segments: <ButtonSegment<SrsMiningTarget>>[
        ButtonSegment<SrsMiningTarget>(
          value: SrsMiningTarget.srs,
          icon: const Icon(FushiIcons.repeat),
          label: Text(t.srs_mining_target_srs),
        ),
        ButtonSegment<SrsMiningTarget>(
          value: SrsMiningTarget.anki,
          icon: const Icon(FushiIcons.ankiCard),
          label: Text(t.srs_mining_target_anki),
        ),
      ],
      selected: toReview ? SrsMiningTarget.srs : SrsMiningTarget.anki,
      onChanged: (SrsMiningTarget target) {
        if (target == SrsMiningTarget.srs && !srsEnabled) {
          unawaited(_enableFushiReview());
          return;
        }
        unawaited(
          ref.read(preferencesRepositoryProvider).setSrsMiningTarget(target),
        );
      },
    );
  }

  Future<void> _enableFushiReview() async {
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.card_target_srs_enable,
      message: t.card_target_srs_enable_confirm,
      icon: FushiIcons.repeat,
      confirmLabel: t.dialog_ok,
      cancelLabel: t.cancel,
    );
    if (!ok || !mounted) return;
    final AppModel app = ref.read(appProvider);
    await app.setModuleEnabled(ModuleId.srs, true);
    await app.prefsRepo.setSrsMiningTarget(SrsMiningTarget.srs);
  }

  /// 「Anki」分组的一行（见 [AnkiSectionRow]）。
  Widget _buildAnkiSectionRow(
    AnkiSectionRow row,
    AnkiUiState uiState,
    AnkiViewModel vm,
    FushiDesignTokens tokens,
  ) {
    final AnkiSettings settings = uiState.settings;
    return switch (row) {
      // showIcon 与同组的刷新 / Lapis 行一致，左栏图标对齐。
      AnkiSectionRow.profile => SettingsSearchTarget(
        id: 'card_creation.anki.profile',
        child: AdaptiveSettingsRow(
          title: t.profile_label,
          icon: FushiIcons.person,
          showIcon: true,
          trailing: const ProfileSelector(),
        ),
      ),
      AnkiSectionRow.fetch => SettingsSearchTarget(
        id: 'card_creation.anki.fetch',
        child: _buildFetchTile(uiState, vm),
      ),
      AnkiSectionRow.createLapis => SettingsSearchTarget(
        id: 'card_creation.anki.create_lapis',
        child: _buildCreateLapisTile(uiState, vm),
      ),
      // 连接状态提示走共享的内联提示块。「点刷新加载牌组」只在还没加载到任何牌组
      // 时出现（已加载、只是没选时不再误报）。
      AnkiSectionRow.notice => Padding(
        padding: EdgeInsets.all(tokens.spacing.gap * 1.5),
        child: FushiInlineNotice(
          key: const ValueKey<String>('anki-connection-notice'),
          message: uiState.errorMessage ?? t.anki_not_configured,
          severity: uiState.errorMessage != null
              ? FushiNoticeSeverity.error
              : FushiNoticeSeverity.info,
        ),
      ),
      AnkiSectionRow.deck => SettingsSearchTarget(
        id: 'card_creation.anki.deck',
        child: _buildDeckDropdown(settings, vm),
      ),
      AnkiSectionRow.noteType => SettingsSearchTarget(
        id: 'card_creation.anki.note_type',
        child: _buildNoteTypeDropdown(settings, vm),
      ),
      AnkiSectionRow.reposition => SettingsSearchTarget(
        id: 'card_creation.anki.reposition',
        child: _buildDeckRepositionRow(vm),
      ),
      AnkiSectionRow.autoReposition => SettingsSearchTarget(
        id: 'card_creation.anki.reposition_auto',
        child: _buildAutoRepositionRow(settings, vm),
      ),
      // 查重范围（本牌组 / 整个 collection）只对 Anki 成立：复习查重恒按整个
      // profile 的复习库。
      AnkiSectionRow.duplicateScope => SettingsSearchTarget(
        id: 'card_creation.anki.duplicate_scope',
        child: _buildDuplicateScopePicker(settings, vm),
      ),
      // iOS + AnkiMobile：查重只能问本机账本，导入一份 Anki 备份把整个 collection
      // 的第一字段补进来（对齐 Hoshi Reader iOS 的「Import Anki Backup」）。
      AnkiSectionRow.backupImport => SettingsSearchTarget(
        id: 'card_creation.anki.backup_import',
        child: _buildAnkiBackupImportRow(),
      ),
      AnkiSectionRow.batchMining => SettingsSearchTarget(
        id: 'card_creation.anki.batch_mining',
        child: AdaptiveSettingsSwitchRow(
          icon: FushiIcons.checklist,
          showIcon: true,
          title: t.anki_batch_mining_title,
          subtitle: t.anki_batch_mining_hint,
          value: settings.batchMiningEnabled,
          onChanged: (bool v) => vm.setBatchMiningEnabled(v),
        ),
      ),
      AnkiSectionRow.queueUndelivered => SettingsSearchTarget(
        id: 'card_creation.anki.queue_undelivered_mines',
        child: AdaptiveSettingsSwitchRow(
          icon: FushiIcons.cloudUpload,
          showIcon: true,
          title: t.anki_queue_undelivered_mines_title,
          subtitle: t.anki_queue_undelivered_mines_hint,
          value: settings.queueUndeliveredMinesEnabled,
          onChanged: (bool v) => vm.setQueueUndeliveredMinesEnabled(v),
        ),
      ),
      AnkiSectionRow.pendingLanding => const SettingsSearchTarget(
        id: 'card_creation.anki.pending_mine_landing',
        child: PendingMineLandingSwitchRow(),
      ),
      // 待发制卡队列：不受「Anki 已配置」门控——恰恰是连不上 Anki 的时候卡会攒在
      // 这里。切到 Fushi 复习前攒下的待发卡片仍要发往 Anki：队列非空时照旧露出。
      // 批量制卡与「连不上时暂存」都关着（默认）时，新卡不会进队列：空队列不露出
      // （入不入列由 schema 的 [ankiDeliveryRowsFor] 决定）。
      AnkiSectionRow.pendingMines => const SettingsSearchTarget(
        id: 'card_creation.anki.pending_mines',
        child: PendingMinesEntryRow(),
      ),
      // 「卡片内容」：两种目标都生效（SRS 制卡复用 AnkiNoteComposer：查重放行、✓ 覆写
      // 范围、紧凑释义都读同一份设置）。只对 Anki 成立的「查重范围」在「Anki」分组。
      AnkiSectionRow.allowDuplicates => SettingsSearchTarget(
        id: 'card_creation.anki.allow_duplicates',
        child: _buildAllowDuplicatesRow(settings, vm),
      ),
      // TODO-614：「覆写已制卡片」范围——再点 ✓ 时改旧卡还是建新卡；复习覆写同样按它
      // （全部 = 按查重找到的笔记都能覆写）。
      AnkiSectionRow.overwriteScope => SettingsSearchTarget(
        id: 'card_creation.anki.overwrite_scope',
        child: _buildOverwriteScopePicker(settings, vm),
      ),
      AnkiSectionRow.compactGlossaries => SettingsSearchTarget(
        id: 'card_creation.anki.compact_glossaries',
        child: _buildCompactGlossariesRow(settings, vm),
      ),
      // 「制卡提示」：制卡结果 toast 的开关组，两种目标都生效（toast 出口只有
      // FushiToast.showMine 一处）。失败与「成功但缺音频」不受开关影响。
      AnkiSectionRow.noticeSuccess => SettingsSearchTarget(
        id: 'card_creation.notice.success',
        child: AdaptiveSettingsSwitchRow(
          title: t.card_creation_notice_success,
          subtitle: t.card_creation_notice_success_hint,
          value: appModel.prefsRepo.mineNoticeSuccess,
          onChanged: (bool value) async {
            await appModel.prefsRepo.setMineNoticeSuccess(value);
            if (mounted) setState(() {});
          },
        ),
      ),
      AnkiSectionRow.noticeDuplicate => SettingsSearchTarget(
        id: 'card_creation.notice.duplicate',
        child: AdaptiveSettingsSwitchRow(
          title: t.card_creation_notice_duplicate,
          subtitle: t.card_creation_notice_duplicate_hint,
          value: appModel.prefsRepo.mineNoticeDuplicate,
          onChanged: (bool value) async {
            await appModel.prefsRepo.setMineNoticeDuplicate(value);
            if (mounted) setState(() {});
          },
        ),
      ),
      // 「默认标签」（TODO-135）：与目标无关——SRS 制卡同样经 buildNoteTags 打这些标签。
      AnkiSectionRow.globalTags => SettingsSearchTarget(
        id: 'card_creation.anki.global_tags',
        child: _buildGlobalTagsInput(settings, vm),
      ),
      AnkiSectionRow.tags => SettingsSearchTarget(
        id: 'card_creation.anki.tags',
        child: _buildTagsInput(settings, vm),
      ),
      AnkiSectionRow.tagIncludeFushi => SettingsSearchTarget(
        id: 'card_creation.anki.tag_include_hibiki',
        child: AdaptiveSettingsSwitchRow(
          title: t.anki_tag_include_fushi,
          subtitle: t.anki_tag_include_fushi_hint,
          value: settings.tagIncludeHibiki,
          onChanged: vm.updateTagIncludeHibiki,
        ),
      ),
      AnkiSectionRow.tagIncludeCategory => SettingsSearchTarget(
        id: 'card_creation.anki.tag_include_category',
        child: AdaptiveSettingsSwitchRow(
          title: t.anki_tag_include_category,
          subtitle: t.anki_tag_include_category_hint,
          value: settings.tagIncludeCategory,
          onChanged: vm.updateTagIncludeCategory,
        ),
      ),
      AnkiSectionRow.tagNestTitleUnderCategory => SettingsSearchTarget(
        id: 'card_creation.anki.tag_nest_title_under_category',
        child: AdaptiveSettingsSwitchRow(
          title: t.anki_tag_nest_title_under_category,
          subtitle: t.anki_tag_nest_title_under_category_hint,
          value: settings.tagNestTitleUnderCategory,
          onChanged: vm.updateTagNestTitleUnderCategory,
        ),
      ),
      AnkiSectionRow.tagBookName => SettingsSearchTarget(
        id: 'card_creation.anki.tag_book_name',
        child: AdaptiveSettingsSwitchRow(
          title: t.auto_add_book_name_to_tags,
          icon: FushiIcons.tag,
          value: appModel.prefsRepo.autoAddBookNameToTags,
          onChanged: (bool value) {
            appModel.prefsRepo.toggleAutoAddBookNameToTags();
            setState(() {});
          },
        ),
      ),
      // 制卡位置写进 MiscInfo（反馈 MhQHXQI-sB，原 `chars_12345` 标签）：只有小说阅读器
      // 会注入；行在「卡片内容」分组，id 沿用旧名作 reveal 锚点。
      AnkiSectionRow.tagCharPosition => SettingsSearchTarget(
        id: 'card_creation.anki.tag_char_position',
        child: AdaptiveSettingsSwitchRow(
          title: t.anki_char_position_misc_info,
          subtitle: t.anki_char_position_misc_info_hint,
          icon: FushiIcons.pin,
          value: appModel.prefsRepo.autoAddCharPositionToTags,
          onChanged: (bool value) {
            appModel.prefsRepo.toggleAutoAddCharPositionToTags();
            setState(() {});
          },
        ),
      ),
    };
  }

  Widget _buildAllowDuplicatesRow(AnkiSettings settings, AnkiViewModel vm) =>
      AdaptiveSettingsSwitchRow(
        title: t.anki_allow_duplicates,
        subtitle: t.anki_allow_duplicates_hint,
        value: settings.allowDupes,
        onChanged: vm.updateAllowDupes,
      );

  Widget _buildCompactGlossariesRow(AnkiSettings settings, AnkiViewModel vm) =>
      AdaptiveSettingsSwitchRow(
        title: t.anki_compact_glossaries,
        subtitle: t.anki_compact_glossaries_hint,
        value: settings.compactGlossaries,
        onChanged: vm.updateCompactGlossaries,
      );

  /// 挖词目标 = Fushi 复习时的落地位置：牌组、笔记类型，以及非 Lapis 类型的字段映射
  /// （制卡内容槽 → 该类型字段，与 Anki 字段映射同一套占位符）。偏好里选的牌组 /
  /// 类型被删时制卡回落默认牌组 / Lapis，这里如实提示。
  List<Widget> _buildSrsMiningRows() {
    final AsyncValue<SrsMiningChoices?> async = ref.watch(
      srsMiningChoicesProvider,
    );
    final SrsMiningChoices? choices = async.valueOrNull;
    if (choices == null) return const <Widget>[];
    final SrsResolvedMiningDestination resolved = choices.resolved;
    final SrsNoteTypeView? noteType = resolved.noteType;
    final String selectedTypeId = noteType?.id ?? choices.lapisNoteTypeId;
    // 选中值不在列表里时不交给 picker（Material 下拉会断言失败），同 Anki 侧。
    final String? validDeckId =
        choices.decks.any(((String, String) d) => d.$1 == resolved.deckId)
        ? resolved.deckId
        : null;
    final String? validTypeId =
        choices.noteTypes.any((SrsNoteTypeView v) => v.id == selectedTypeId)
        ? selectedTypeId
        : null;
    // 内置类型（Lapis、Fushi 卡片）恒用各自的默认映射，不给逐字段改。
    final bool builtinMapping =
        noteType == null || srsBuiltinNoteTypeSpec(noteType.builtinKey) != null;
    // 按换成规范 ID 的落点查（G9-6，解析落点时已归一）：偏好里可能还是成员 ID 键（作品级覆盖层、开库归一之前），
    // 拿规范的 type.id 去查原样的偏好会显示按字段名猜的映射。
    final Map<String, String>? stored = builtinMapping
        ? null
        : (resolved.destination ?? appModel.srsMiningDestination)
              .fieldMappingsByType[noteType.id];
    final Map<String, String> mappings = builtinMapping
        ? const <String, String>{}
        : srsEffectiveFieldMappings(noteType, stored);
    // 自建类型：字段按名字预填（srsEffectiveFieldMappings），仍有必填字段（第一个
    // 字段 + 卡片正面引用的字段）没映射上时，在字段列表前显眼提示。
    final Set<String> required = builtinMapping
        ? const <String>{}
        : srsRequiredFieldIds(noteType);
    final List<String> unmappedRequired = builtinMapping
        ? const <String>[]
        : <String>[
            for (final SrsFieldDef f in noteType.fields)
              if (required.contains(f.id) &&
                  (mappings[f.id] ?? '').trim().isEmpty)
                f.name,
          ];
    // 卡面入口：Fushi 卡片走可视化外观页；其它类型（含 Lapis）是 Anki 式模板编辑。
    final bool fushiCard = noteType?.builtinKey == kSrsBuiltinFushiCardKey;
    final String editTypeId = noteType?.id ?? choices.lapisNoteTypeId;
    return <Widget>[
      SettingsSearchTarget(
        id: 'card_creation.srs.deck',
        child: AdaptiveSettingsPickerRow<String?>(
          key: const ValueKey<String>('srs-mining-deck'),
          title: t.anki_deck,
          subtitle: resolved.deckFellBack ? t.srs_mining_deck_fallback : null,
          controlBelow: true,
          selected: validDeckId,
          options: <AdaptiveSettingsPickerOption<String?>>[
            for (final (String id, String name) in choices.decks)
              AdaptiveSettingsPickerOption<String?>(value: id, label: name),
          ],
          onChanged: (String? id) {
            if (id != null) {
              unawaited(appModel.prefsRepo.setSrsMiningDeckId(id));
            }
          },
        ),
      ),
      SettingsSearchTarget(
        id: 'card_creation.srs.note_type',
        child: AdaptiveSettingsPickerRow<String?>(
          key: const ValueKey<String>('srs-mining-note-type'),
          title: t.anki_note_type,
          subtitle: resolved.noteTypeFellBack
              ? t.srs_mining_note_type_fallback
              : builtinMapping
              ? t.srs_mining_builtin_mapping_hint
              : null,
          controlBelow: true,
          selected: validTypeId,
          options: <AdaptiveSettingsPickerOption<String?>>[
            for (final SrsNoteTypeView v in choices.noteTypes)
              AdaptiveSettingsPickerOption<String?>(value: v.id, label: v.name),
          ],
          onChanged: (String? id) {
            if (id != null) {
              unawaited(appModel.prefsRepo.setSrsMiningNoteTypeId(id));
            }
          },
        ),
      ),
      if (unmappedRequired.isNotEmpty)
        Padding(
          key: const ValueKey<String>('srs-mining-required-unmapped'),
          padding: EdgeInsets.symmetric(
            horizontal: FushiDesignTokens.of(context).spacing.rowHorizontal,
            vertical: FushiDesignTokens.of(context).spacing.gap,
          ),
          child: FushiInlineNotice(
            severity: FushiNoticeSeverity.warning,
            message: t.srs_mining_required_unmapped(
              fields: unmappedRequired.join('、'),
            ),
          ),
        ),
      if (!builtinMapping)
        for (final SrsFieldDef field in noteType.fields)
          AdaptiveSettingsNavigationRow(
            key: ValueKey<String>('srs-mining-field-${field.id}'),
            title: required.contains(field.id)
                ? '${field.name} · ${t.srs_mining_field_required}'
                : field.name,
            subtitle: (mappings[field.id] ?? '').isEmpty
                ? t.anki_field_not_mapped
                : mappings[field.id]!,
            icon: FushiIcons.edit,
            onTap: () => unawaited(
              _pickSrsFieldMapping(
                noteType.id,
                field,
                mappings[field.id] ?? '',
              ),
            ),
          ),
      SettingsSearchTarget(
        id: 'card_creation.srs.card_look',
        child: AdaptiveSettingsNavigationRow(
          key: const ValueKey<String>('srs-mining-card-look'),
          title: fushiCard
              ? t.srs_card_appearance_title
              : t.srs_note_types_templates,
          subtitle: noteType?.name ?? LapisNoteType.modelName,
          icon: fushiCard ? FushiIcons.appearance : FushiIcons.edit,
          showIcon: true,
          onTap: () => unawaited(
            fushiCard
                ? openSrsCardAppearancePage(context)
                : Navigator.of(context).push<void>(
                    adaptivePageRoute<void>(
                      context: context,
                      builder: (_) =>
                          SrsNoteTypeEditorPage(noteTypeId: editTypeId),
                    ),
                  ),
          ),
        ),
      ),
      // 新卡按词频重排：复习层同样支持（读写卡片的新卡位置），弹窗里选的是复习牌组。
      ..._buildSrsRepositionRows(choices),
    ];
  }

  /// 「Fushi 复习」分组里的手动重排。行本身与 Anki 目标时同一套（同一个 reveal target id，
  /// 两种目标下只出现一处）。
  List<Widget> _buildSrsRepositionRows(SrsMiningChoices choices) {
    final AnkiViewModel vm = ref.read(ankiViewModelProvider.notifier);
    // 下拉项的 id 只是键（重排按牌组全名取卡），用下标即可。
    final List<AnkiDeck> decks = <AnkiDeck>[
      for (int i = 0; i < choices.decks.length; i++)
        AnkiDeck(id: i, name: choices.decks[i].$2),
    ];
    final int initial = choices.decks.indexWhere(
      ((String, String) d) => d.$1 == choices.resolved.deckId,
    );
    return <Widget>[
      // 没有「制卡后自动重排」：复习出卡直接按卡上的词频名次排（牌组设置「新卡顺序」），
      // 手动重排只为「按位置」的牌组与没有名次的卡写位置。
      SettingsSearchTarget(
        id: 'card_creation.anki.reposition',
        child: _buildDeckRepositionRow(
          vm,
          decks: decks,
          initialDeckId: initial < 0 ? null : initial,
        ),
      ),
    ];
  }

  Future<void> _pickSrsFieldMapping(
    String noteTypeId,
    SrsFieldDef field,
    String currentValue,
  ) async {
    final String? result = await _pickHandlebar(field.name, currentValue);
    if (result == null) return;
    await appModel.setSrsMiningFieldMapping(noteTypeId, field.id, result);
  }

  Widget _buildConnectionPanel(AnkiUiState uiState, AnkiViewModel vm) {
    final AnkiSettings settings = uiState.settings;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 常用的 AnkiConnect 配置在最上面；不装 Anki、由 Fushi 直接同步到 AnkiWeb /
        // 自建服务器的高级功能（默认折叠、启用前警告）排在后面。本机没带
        // fushi-anki-sync 时这一节不渲染。
        _buildAnkiConnectSection(uiState, vm, settings),
        const AnkiSyncClientSection(),
      ],
    );
  }

  Widget _buildAnkiConnectSection(
    AnkiUiState uiState,
    AnkiViewModel vm,
    AnkiSettings settings,
  ) {
    return AdaptiveSettingsSection(
      title: 'AnkiConnect',
      children: [
        // 移动端两个原生后端都受限（AnkiDroid 的 Content Provider 与
        // AnkiMobile 的 URL scheme 都改不了已存在的 note type），所以两端
        // 同样提供「改用 AnkiConnect」这条路——指向局域网里跑着 Anki 桌面版
        // 的机器。桌面本来就走 AnkiConnect，没有这个开关。
        if (_isMobileAnkiPlatform)
          SettingsSearchTarget(
            id: 'card_creation.anki.connect_mobile',
            child: AdaptiveSettingsSwitchRow(
              title: t.anki_connect_use_on_mobile,
              subtitle: t.anki_connect_use_on_mobile_hint,
              value: settings.useAnkiConnectOnMobile,
              onChanged: _ankiBackendBusy || uiState.isFetching
                  ? null
                  : (bool value) =>
                        _updateMobileAnkiBackend(vm, settings, value),
            ),
          ),
        SettingsSearchTarget(
          id: 'card_creation.anki.connect_host',
          child: _AnkiConnectionField(
            label: t.anki_connect_host,
            value: settings.ankiConnectHost,
            hint: 'localhost',
            // 移动端连局域网 Anki 桌面版要手输 192.168.x.x，中文输入法会把
            // 点转成句号（BUG-1807）；旁边的 port 框一直有声明，这里漏了。
            keyboardType: TextInputType.url,
            onChanged: vm.updateAnkiConnectHost,
          ),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.connect_port',
          child: _AnkiConnectionField(
            label: t.anki_connect_port,
            value: settings.ankiConnectPort.toString(),
            hint: '8765',
            keyboardType: TextInputType.number,
            onChanged: vm.updateAnkiConnectPort,
          ),
        ),
        // 8765 被别的程序占着是这条链路最常见的失败，而它的症状只是一句超时：
        // 占用者接受了 TCP 连接却不按 AnkiConnect 应答。手工解法要同时改两处
        // （这里 + Anki 插件配置的 webBindPort），少改一处就仍然连不上——这一行
        // 把「挑一个空闲端口 + 两处一起写」收成一次点击。
        if (_supportsPortRepair)
          SettingsSearchTarget(
            id: 'card_creation.anki.connect_port_auto_fix',
            child: AdaptiveSettingsRow(
              icon: FushiIcons.swap,
              showIcon: true,
              title: t.anki_connect_port_auto_fix,
              subtitle: t.anki_connect_port_auto_fix_hint,
              trailing: _portRepairBusy
                  ? const SizedBox.square(
                      dimension: 24,
                      child: FushiCircularProgressIndicator(strokeWidth: 3),
                    )
                  : null,
              onTap: _portRepairBusy
                  ? null
                  : () => _switchToFreeAnkiConnectPort(vm, settings),
            ),
          ),
        SettingsSearchTarget(
          id: 'card_creation.anki.connect_api_key',
          child: _AnkiConnectionField(
            label: t.anki_connect_api_key,
            value: settings.ankiConnectApiKey,
            hint: t.anki_connect_api_key_hint,
            obscureText: true,
            onChanged: vm.updateAnkiConnectApiKey,
          ),
        ),
        // 没有 AnkiConnect，上面这三个字段填得再对也连不上——而装它原本要
        // 手动走 工具 → 插件 → 获取插件 → 输编号 → 重启。这一行把那套流程
        // 收成一次点击：下载 + 交给 Anki，剩下的确认与重启由 Anki 自己主持。
        if (_supportsAddonInstall)
          SettingsSearchTarget(
            id: 'card_creation.anki.connect_addon_install',
            child: AdaptiveSettingsRow(
              icon: FushiIcons.browserExtension,
              showIcon: true,
              title: t.anki_connect_addon_install,
              subtitle: t.anki_connect_addon_install_hint,
              trailing: _addonInstallBusy
                  ? const SizedBox.square(
                      dimension: 24,
                      child: FushiCircularProgressIndicator(strokeWidth: 3),
                    )
                  : null,
              onTap: _addonInstallBusy ? null : _installAnkiConnectAddon,
            ),
          ),
        if (_supportsAnkiDesktopLaunch)
          ..._buildAnkiDesktopLaunchRows(vm, settings),
      ],
    );
  }

  Widget _buildLapisPanel(AnkiUiState uiState, AnkiViewModel vm) {
    final AnkiSettings settings = uiState.settings;
    return AdaptiveSettingsSection(
      title: t.anki_lapis_section,
      children: [
        SettingsSearchTarget(
          id: 'card_creation.anki.lapis_font_scale',
          child: AdaptiveSettingsPickerRow<int>(
            title: t.anki_lapis_font_scale,
            subtitle: t.anki_lapis_font_scale_hint,
            icon: FushiIcons.fontSize,
            showIcon: true,
            selected: settings.lapisFontScalePercent,
            // 档位表来自 fushi_anki 的单一真相源：从备份恢复时
            // splitLapisUserSectionBody 会优先反解出这些档位，选择器与
            // 反解各写一份迟早漂成「显示了一个档位表里没有的值」。
            options: <AdaptiveSettingsPickerOption<int>>[
              for (final int p in kLapisFontScalePresets)
                AdaptiveSettingsPickerOption<int>(value: p, label: '$p%'),
            ],
            onChanged: (int v) => vm.setLapisFontScalePercent(v),
          ),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.lapis_visual_editor',
          child: AdaptiveSettingsRow(
            icon: FushiIcons.appearance,
            showIcon: true,
            title: t.anki_lapis_visual_editor,
            subtitle: t.anki_lapis_visual_editor_hint,
            onTap: () => _openLapisStyleEditor(settings, vm),
          ),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.lapis_apply',
          child: AdaptiveSettingsRow(
            icon: FushiIcons.edit,
            showIcon: true,
            title: t.anki_lapis_apply,
            trailing: _lapisBusy
                ? const SizedBox.square(
                    dimension: 24,
                    child: FushiCircularProgressIndicator(strokeWidth: 3),
                  )
                : null,
            onTap: _lapisBusy ? null : () => _applyLapisStyling(vm),
          ),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.lapis_backup',
          child: AdaptiveSettingsRow(
            icon: FushiIcons.save,
            showIcon: true,
            title: t.anki_lapis_backup,
            onTap: _lapisBusy ? null : () => _backupLapisTemplate(vm),
          ),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.lapis_restore',
          child: AdaptiveSettingsRow(
            icon: FushiIcons.restoreBackup,
            showIcon: true,
            title: t.anki_lapis_restore,
            onTap: _lapisBusy ? null : () => _restoreLapisBackup(vm),
          ),
        ),
        // 兜底出口：卡片长歪了、又没有可用备份时，这是唯一能回到已知
        // 良好状态的路。与「从备份恢复」的分工——那个回到某个历史时刻
        // （前提是那时落过备份），这个回到出厂，不依赖任何历史。
        SettingsSearchTarget(
          id: 'card_creation.anki.lapis_restore_factory',
          child: AdaptiveSettingsRow(
            icon: FushiIcons.restart,
            showIcon: true,
            title: t.anki_lapis_restore_factory,
            subtitle: t.anki_lapis_restore_factory_hint,
            onTap: _lapisBusy ? null : () => _restoreLapisFactory(vm),
          ),
        ),
      ],
    );
  }

  Widget _buildMaintenancePanel(AnkiUiState uiState, AnkiViewModel vm) {
    final AnkiSettings settings = uiState.settings;
    return AdaptiveSettingsSection(
      title: t.anki_dedup_section,
      children: [
        SettingsSearchTarget(
          id: 'card_creation.anki.dedup_auto',
          child: AdaptiveSettingsSwitchRow(
            icon: FushiIcons.sync,
            showIcon: true,
            title: t.anki_dedup_auto,
            subtitle: t.anki_dedup_auto_hint,
            value: settings.mediaDedupAutoEnabled,
            onChanged: (bool v) => vm.setMediaDedupAutoEnabled(v),
          ),
        ),
        // 从属开关：自动处理关着的时候它无意义，置灰而不是隐藏——隐藏
        // 会让用户以为「打开自动 = 直接删」。
        SettingsSearchTarget(
          id: 'card_creation.anki.dedup_auto_delete',
          child: AdaptiveSettingsSwitchRow(
            icon: FushiIcons.deleteSweep,
            showIcon: true,
            title: t.anki_dedup_auto_delete,
            subtitle: t.anki_dedup_auto_delete_hint,
            value: settings.mediaDedupAutoDelete,
            onChanged: settings.mediaDedupAutoEnabled
                ? (bool v) => vm.setMediaDedupAutoDelete(v)
                : null,
          ),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.dedup_scan',
          child: AdaptiveSettingsRow(
            icon: FushiIcons.search,
            showIcon: true,
            title: t.anki_dedup_scan,
            trailing: _dedupBusy
                ? const SizedBox.square(
                    dimension: 24,
                    child: FushiCircularProgressIndicator(strokeWidth: 3),
                  )
                : null,
            onTap: _dedupBusy ? null : () => _scanMediaDedup(vm),
          ),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.dedup_run',
          child: AdaptiveSettingsRow(
            icon: FushiIcons.deleteSweep,
            showIcon: true,
            title: t.anki_dedup_run,
            subtitle: t.anki_dedup_run_hint,
            onTap: _dedupBusy ? null : () => _runMediaDedup(vm),
          ),
        ),
      ],
    );
  }

  Widget _buildFieldsPanel(AnkiUiState uiState, AnkiViewModel vm) {
    final AnkiSettings settings = uiState.settings;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AdaptiveSettingsSection(
          children: <Widget>[
            SettingsSearchTarget(
              id: 'card_creation.anki.video_template',
              child: FutureBuilder<bool?>(
                future: _clipSupportProbeOf(settings, vm),
                builder: (BuildContext context, AsyncSnapshot<bool?> probe) =>
                    _buildVideoTemplateRow(
                      settings,
                      vm,
                      notAdapted: probe.data == false,
                    ),
              ),
            ),
            _buildVideoMiningImageModePicker(),
            if (appModel.prefsRepo.videoMiningImageMode.isVideoClip)
              _buildVideoMiningClipFormatPicker(),
          ],
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.field_mappings',
          child: AdaptiveSettingsSection(
            title: t.anki_field_mappings,
            children: _buildFieldMappings(settings, vm),
          ),
        ),
      ],
    );
  }

  /// 视频制卡选了「同步片段」而当前笔记类型确定渲染不了时（[notAdapted]），这一行
  /// 直接说明制卡会改用 GIF + 音频并引导去适配；无法判定时不打扰，保持原说明。
  Widget _buildVideoTemplateRow(
    AnkiSettings settings,
    AnkiViewModel vm, {
    required bool notAdapted,
  }) {
    final bool editable = vm.videoTemplateService.supportsEditing;
    return AdaptiveSettingsRow(
      title: t.anki_video_template_title,
      subtitle: !editable
          ? t.anki_video_template_unsupported
          : notAdapted
          ? t.anki_video_template_needed_hint
          : t.anki_video_template_media_hint,
      icon: notAdapted ? FushiIcons.warning : FushiIcons.video,
      showIcon: true,
      trailing: editable ? const FushiIcon(FushiIcons.chevronRight) : null,
      onTap: editable ? () => _openVideoTemplate(settings, vm) : null,
    );
  }

  /// 只有选了同步片段、且后端能读写模板时才探测；其它情况恒「无提示」。
  Future<bool?>? _clipSupportProbeOf(AnkiSettings settings, AnkiViewModel vm) {
    if (!appModel.prefsRepo.videoMiningImageMode.isVideoClip ||
        !vm.videoTemplateService.supportsEditing) {
      return null;
    }
    if (_clipSupportProbe == null ||
        !identical(_clipSupportProbeFor, settings)) {
      _clipSupportProbeFor = settings;
      _clipSupportProbe = vm.rendersSynchronizedClip();
    }
    return _clipSupportProbe;
  }

  void _resetClipSupportProbe() {
    _clipSupportProbe = null;
    _clipSupportProbeFor = null;
  }

  Future<void> _openVideoTemplate(
    AnkiSettings settings,
    AnkiViewModel vm,
  ) async {
    await openAnkiVideoTemplate(context, vm: vm, settings: settings);
    if (!mounted) return;
    // 适配可能没改设置对象（只改了模板），身份缓存挡不住旧结论，显式重探。
    setState(_resetClipSupportProbe);
    await vm.refreshSettingsFromStore();
  }

  Widget _buildMediaPanel(AnkiUiState uiState, AnkiViewModel vm) {
    return AdaptiveSettingsSection(
      children: [
        SettingsSearchTarget(
          id: 'card_creation.anki.mining_image_quality',
          child: _buildMiningImageQualityRow(),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.mining_audio_quality',
          child: _buildMiningAudioQualityRow(),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.mining_audio_format',
          child: _buildMiningAudioFormatRow(),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.mining_audio_head_pad',
          child: _buildMiningAudioPadRow(
            title: t.mining_audio_head_pad,
            subtitle: t.mining_audio_head_pad_hint,
            icon: FushiIcons.skipPrevious,
            value: appModel.prefsRepo.miningAudioHeadPadMs,
            onChanged: appModel.prefsRepo.setMiningAudioHeadPadMs,
          ),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.mining_audio_tail_pad',
          child: _buildMiningAudioPadRow(
            title: t.mining_audio_tail_pad,
            subtitle: t.mining_audio_tail_pad_hint,
            icon: FushiIcons.skipNext,
            value: appModel.prefsRepo.miningAudioTailPadMs,
            onChanged: appModel.prefsRepo.setMiningAudioTailPadMs,
          ),
        ),
        // 拍板台 lmJyeqpCaO：无字幕轨视频画面 OCR 制卡时的句子音频，紧挨首尾余量。
        SettingsSearchTarget(
          id: 'card_creation.anki.mining_untimed_audio',
          child: _buildUntimedSentenceAudioModeRow(),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.mining_untimed_audio_window',
          child: _buildUntimedSentenceAudioWindowRow(),
        ),
        // 有声书倍速制卡：句子音频跟随播放倍速（变速不变调）。只有小说有声书链读它，
        // 但与其余句子音频设置同区——用户找「卡片音频长什么样」只会来这里找。
        SettingsSearchTarget(
          id: 'card_creation.anki.mining_audio_follow_playback_speed',
          child: AdaptiveSettingsSwitchRow(
            title: t.mining_audio_follow_playback_speed,
            subtitle: t.mining_audio_follow_playback_speed_hint,
            icon: FushiIcons.speed,
            value: appModel.prefsRepo.miningAudioFollowPlaybackSpeed,
            onChanged: (bool value) {
              appModel.prefsRepo.toggleMiningAudioFollowPlaybackSpeed();
              setState(() {});
            },
          ),
        ),
        // 反馈 d7mXlstcv9：句子音频跟随播放音量（歌曲 ReplayGain + 音量、有声书音量）。
        SettingsSearchTarget(
          id: 'card_creation.anki.mining_audio_follow_playback_volume',
          child: AdaptiveSettingsSwitchRow(
            title: t.mining_audio_follow_playback_volume,
            subtitle: t.mining_audio_follow_playback_volume_hint,
            icon: FushiIcons.volumeUp,
            value: appModel.prefsRepo.miningAudioFollowPlaybackVolume,
            onChanged: (bool value) {
              appModel.prefsRepo.toggleMiningAudioFollowPlaybackVolume();
              setState(() {});
            },
          ),
        ),
        // 反馈 pNF2ZL7Kfc：视频卡句子音频从哪里取（当前播放音轨 / 中置声道 / 指定音轨）。
        SettingsSearchTarget(
          id: 'card_creation.anki.video_mining_audio_source',
          child: _buildVideoMiningAudioSourcePicker(),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.video_mining_image_mode',
          child: _buildVideoMiningImageModePicker(),
        ),
        // 非 videoClip 模式下这一行不参与制卡，理由同下面两行照常渲染。
        SettingsSearchTarget(
          id: 'card_creation.anki.video_mining_clip_format',
          child: _buildVideoMiningClipFormatPicker(),
        ),
        // videoClip 模式下这两行不参与制卡，但仍渲染：设置行按 item-id 被覆盖守卫
        // 枚举，按模式从树上抽掉会让焦点驱动的守卫在切换那一刻账目对不上。
        SettingsSearchTarget(
          id: 'card_creation.anki.video_mining_animated_format',
          child: _buildVideoMiningAnimatedFormatPicker(),
        ),
        // 反馈 ZxyIMK-C5V：动图在 Anki 里默认无限循环；打开后与视频片段一样只播一遍。
        // 视频 cue 动图与 galgame 窗口动图共用，所以不分平台、不随格式隐藏。
        SettingsSearchTarget(
          id: 'card_creation.anki.mining_animated_play_once',
          child: AdaptiveSettingsSwitchRow(
            title: t.mining_animated_play_once,
            subtitle: t.mining_animated_play_once_hint,
            value: appModel.prefsRepo.miningAnimatedPlayOnce,
            onChanged: (bool value) async {
              await appModel.prefsRepo.setMiningAnimatedPlayOnce(value);
              if (mounted) setState(() {});
            },
          ),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.video_mining_still_format',
          child: _buildVideoMiningStillFormatPicker(),
        ),
        SettingsSearchTarget(
          id: 'card_creation.anki.video_online_mining_mode',
          child: _buildVideoOnlineMiningModePicker(),
        ),
        if (Platform.isWindows) ...[
          SettingsSearchTarget(
            id: 'card_creation.anki.gal_mining_image_mode',
            child: _buildGalMiningImageModePicker(),
          ),
          SettingsSearchTarget(
            id: 'card_creation.anki.gal_mining_clip_format',
            child: _buildGalMiningClipFormatPicker(),
          ),
          SettingsSearchTarget(
            id: 'card_creation.anki.gal_mining_animated_format',
            child: _buildGalMiningAnimatedFormatPicker(),
          ),
          SettingsSearchTarget(
            id: 'card_creation.anki.gal_mining_still_format',
            child: _buildGalMiningStillFormatPicker(),
          ),
          // 反馈 II3jOBIhT5：无配音游戏截到的只有 BGM，可限长 / 定长 / 不截。
          // 秒数行常显（理由同上面按模式不抽行的守卫约定），说明里写清只对两档生效。
          SettingsSearchTarget(
            id: 'card_creation.anki.gal_mining_audio_mode',
            child: _buildGalMiningAudioModePicker(),
          ),
          SettingsSearchTarget(
            id: 'card_creation.anki.gal_mining_audio_seconds',
            child: _buildGalMiningAudioSecondsSlider(),
          ),
        ],
      ],
    );
  }

  /// TODO-1650 图片/GIF 清晰度滑块（4 档 0..3，透传 [AppModel.miningImageQuality]）。
  /// 只管截图分辨率/质量 + GIF 帧率/宽度；满档=最高（截图原图直通，GIF 封顶）。滑块值即档位下标，
  /// `divisions/step=1` 让它按档吸附，`readout`/`label` 显示当前档名。
  ///
  /// 副标题首行给出当前档的具体参数（截图长边 / GIF 宽度与帧率），用户不用猜
  /// 「省流」「高清」到底多清楚（反馈 28v5dFPrr0）。
  Widget _buildMiningImageQualityRow() {
    final List<String> labels = miningImageQualityTierNames();
    final int tier = appModel.prefsRepo.miningImageQuality.clamp(
      0,
      labels.length - 1,
    );
    return AdaptiveSettingsSliderRow(
      title: t.mining_image_quality,
      subtitle:
          '${miningImageQualityTierDetail(tier)}\n${t.mining_image_quality_hint}',
      icon: FushiIcons.image,
      value: tier.toDouble(),
      min: 0,
      max: (labels.length - 1).toDouble(),
      divisions: labels.length - 1,
      step: 1,
      label: labels[tier],
      readout: labels[tier],
      onChanged: (double value) {
        appModel.prefsRepo.setMiningImageQuality(value.round());
        setState(() {});
      },
    );
  }

  /// TODO-1650 音频质量滑块（3 档 0..2，透传 [AppModel.miningAudioQuality]）。只管句子/cue
  /// 音频声道 + 比特率；满档=最高（立体声 192k）。
  Widget _buildMiningAudioQualityRow() {
    final List<String> labels = miningAudioQualityTierNames();
    final int tier = appModel.prefsRepo.miningAudioQuality.clamp(
      0,
      labels.length - 1,
    );
    return AdaptiveSettingsSliderRow(
      title: t.mining_audio_quality,
      subtitle:
          '${miningAudioQualityTierDetail(tier)}\n${t.mining_audio_quality_hint}',
      icon: FushiIcons.audio,
      value: tier.toDouble(),
      min: 0,
      max: (labels.length - 1).toDouble(),
      divisions: labels.length - 1,
      step: 1,
      label: labels[tier],
      readout: labels[tier],
      onChanged: (double value) {
        appModel.prefsRepo.setMiningAudioQuality(value.round());
        setState(() {});
      },
    );
  }

  /// 句子音频格式分段条（拍板 KVaud-OVEf：AAC 默认 / MP3）。本进程 ffmpeg 探明没有 LAME
  /// 时整行置灰、显示生效的 AAC 并说明原因；还没探明时先探（结果到了刷新这一行）。
  Widget _buildMiningAudioFormatRow() {
    final SentenceAudioEncoderSupport support =
        SentenceAudioEncoderSupport.instance;
    if (support.available == null) {
      unawaited(
        support.ensureProbed().then((_) {
          if (mounted) setState(() {});
        }),
      );
    }
    final bool selectable = miningAudioFormatSelectable();
    final PreferencesRepository prefs = appModel.prefsRepo;
    return AdaptiveSettingsSegmentedRow<SentenceAudioFormat>(
      title: t.mining_audio_format,
      subtitle: miningAudioFormatSubtitle(),
      icon: FushiIcons.audio,
      segments: <ButtonSegment<SentenceAudioFormat>>[
        for (final SentenceAudioFormat format in SentenceAudioFormat.values)
          ButtonSegment<SentenceAudioFormat>(
            value: format,
            enabled: selectable,
            label: Text(miningAudioFormatLabel(format)),
          ),
      ],
      selected: selectable
          ? prefs.miningAudioFormatChoice
          : prefs.miningAudioFormat,
      onChanged: (SentenceAudioFormat format) {
        prefs.setMiningAudioFormat(format);
        setState(() {});
      },
    );
  }

  /// 制卡句子音频头/尾 padding 滑块（对齐 asbplayer 的 audio padding）。0..[kMiningPadMaxMs]
  /// 毫秒、步进 50；透传 [AppModel.miningAudioHeadPadMs] / [miningAudioTailPadMs]，视频字幕与
  /// 有声书两条制卡链共用。实际裁剪时还会夹在相邻 cue 边界内（[padSentenceRange]），所以填
  /// 大了也不会把邻句混进来——hint 文案即由此而来。
  Widget _buildMiningAudioPadRow({
    required String title,
    required String subtitle,
    required IconData icon,
    required int value,
    required void Function(int ms) onChanged,
  }) {
    const int step = 50;
    final int clamped = value.clamp(0, kMiningPadMaxMs);
    final String readout = t.mining_audio_pad_readout(ms: clamped);
    return AdaptiveSettingsSliderRow(
      title: title,
      subtitle: subtitle,
      icon: icon,
      value: clamped.toDouble(),
      min: 0,
      max: kMiningPadMaxMs.toDouble(),
      divisions: kMiningPadMaxMs ~/ step,
      step: step.toDouble(),
      label: readout,
      readout: readout,
      onChanged: (double v) {
        onChanged((v / step).round() * step);
        setState(() {});
      },
    );
  }

  /// 无字幕时间时的句子音频（拍板台 lmJyeqpCaO）：不截取（默认）/ 固定窗口 / 人声检测。
  /// 透传 [PreferencesRepository.miningUntimedAudioMode]，只有无字幕轨视频的画面 OCR 制卡读它。
  Widget _buildUntimedSentenceAudioModeRow() {
    return AdaptiveSettingsSegmentedRow<UntimedSentenceAudioMode>(
      title: t.mining_untimed_audio,
      subtitle: t.mining_untimed_audio_hint,
      icon: FushiIcons.subtitlesOff,
      selected: appModel.prefsRepo.miningUntimedAudioMode,
      segments: <ButtonSegment<UntimedSentenceAudioMode>>[
        ButtonSegment<UntimedSentenceAudioMode>(
          value: UntimedSentenceAudioMode.off,
          label: Text(t.mining_untimed_audio_off),
        ),
        ButtonSegment<UntimedSentenceAudioMode>(
          value: UntimedSentenceAudioMode.fixedWindow,
          label: Text(t.mining_untimed_audio_fixed),
        ),
        ButtonSegment<UntimedSentenceAudioMode>(
          value: UntimedSentenceAudioMode.voiceDetection,
          label: Text(t.mining_untimed_audio_voice),
        ),
      ],
      onChanged: (UntimedSentenceAudioMode mode) async {
        await appModel.prefsRepo.setMiningUntimedAudioMode(mode);
        if (mounted) setState(() {});
      },
    );
  }

  /// 上一项的滑条：固定窗口时是「窗口长度」，人声检测时是「最长」上限（2–15 秒）；
  /// 不截取时收起（带尺寸动效，不跳）。
  Widget _buildUntimedSentenceAudioWindowRow() {
    final UntimedSentenceAudioMode mode =
        appModel.prefsRepo.miningUntimedAudioMode;
    final Widget child;
    if (mode == UntimedSentenceAudioMode.off) {
      child = const SizedBox(width: double.infinity);
    } else {
      final int ms = appModel.prefsRepo.miningUntimedAudioWindowMs;
      final String readout = t.mining_untimed_audio_seconds(
        seconds: ms ~/ 1000,
      );
      final bool voice = mode == UntimedSentenceAudioMode.voiceDetection;
      child = AdaptiveSettingsSliderRow(
        title: voice
            ? t.mining_untimed_audio_max
            : t.mining_untimed_audio_window,
        subtitle: voice
            ? t.mining_untimed_audio_voice_hint
            : t.mining_untimed_audio_window_hint,
        icon: FushiIcons.timer,
        value: ms.toDouble(),
        min: kUntimedSentenceAudioWindowMinMs.toDouble(),
        max: kUntimedSentenceAudioWindowMaxMs.toDouble(),
        divisions:
            (kUntimedSentenceAudioWindowMaxMs -
                kUntimedSentenceAudioWindowMinMs) ~/
            kUntimedSentenceAudioWindowStepMs,
        step: kUntimedSentenceAudioWindowStepMs.toDouble(),
        label: readout,
        readout: readout,
        onChanged: (double v) {
          unawaited(
            appModel.prefsRepo.setMiningUntimedAudioWindowMs(v.round()),
          );
          setState(() {});
        },
      );
    }
    return FushiAnimatedSize(
      duration: context.fushiMotion.spatialDefault.duration,
      curve: context.fushiMotion.spatialDefault.curve,
      alignment: Alignment.topCenter,
      child: child,
    );
  }

  /// 视频制卡封面模式：videoClip（默认）将同一时间段的画面与例句声音封装为一个片段
  /// （格式见 [_buildVideoMiningClipFormatPicker]）；gif=字幕区间动图；currentFrame=
  /// 制卡那一刻的当前解码帧（点词已自动暂停）；subtitleStart=当前字幕 cue 起始时间点的帧。
  /// 全局设置，透传 [AppModel.videoMiningImageMode]，所有视频制卡生效。
  Widget _buildVideoMiningImageModePicker() {
    return AdaptiveSettingsPickerRow<VideoMiningImageMode>(
      title: t.video_mining_image_mode,
      subtitle: appModel.prefsRepo.videoMiningImageMode.isVideoClip
          ? t.video_mining_image_mode_video_clip_inline_hint
          : null,
      icon: FushiIcons.image,
      controlBelow: true,
      selected: appModel.prefsRepo.videoMiningImageMode,
      options: [
        AdaptiveSettingsPickerOption<VideoMiningImageMode>(
          value: VideoMiningImageMode.gif,
          label: t.video_mining_image_mode_gif,
        ),
        AdaptiveSettingsPickerOption<VideoMiningImageMode>(
          value: VideoMiningImageMode.videoClip,
          label: t.video_mining_image_mode_video_clip,
        ),
        AdaptiveSettingsPickerOption<VideoMiningImageMode>(
          value: VideoMiningImageMode.currentFrame,
          label: t.video_mining_image_mode_current_frame,
        ),
        AdaptiveSettingsPickerOption<VideoMiningImageMode>(
          value: VideoMiningImageMode.subtitleStart,
          label: t.video_mining_image_mode_subtitle_start,
        ),
      ],
      onChanged: (VideoMiningImageMode mode) {
        appModel.prefsRepo.setVideoMiningImageMode(mode);
        setState(_resetClipSupportProbe);
      },
    );
  }

  /// 视频制卡句子音频来源（反馈 pNF2ZL7Kfc）：当前播放音轨（默认 = 改动前）/ 多声道的
  /// 中置声道（人声）/ 指定第 N 条音轨。某个视频没有所选来源时制卡回退当前播放音轨并
  /// OSD 提示。高级制卡对话框可只对这一张卡临时改，不动这里。透传
  /// [AppModel.videoMiningAudioSource]。
  Widget _buildVideoMiningAudioSourcePicker() {
    return AdaptiveSettingsPickerRow<SentenceAudioSourcePick>(
      title: t.video_mining_audio_source,
      subtitle: t.video_mining_audio_source_hint,
      icon: FushiIcons.audio,
      controlBelow: true,
      selected: appModel.prefsRepo.videoMiningAudioSource,
      options: <AdaptiveSettingsPickerOption<SentenceAudioSourcePick>>[
        for (final SentenceAudioSourcePick pick
            in sentenceAudioSourceSettingChoices())
          AdaptiveSettingsPickerOption<SentenceAudioSourcePick>(
            value: pick,
            label: sentenceAudioSourceLabel(pick),
          ),
      ],
      onChanged: (SentenceAudioSourcePick value) async {
        await appModel.prefsRepo.setVideoMiningAudioSource(value);
        if (mounted) setState(() {});
      },
    );
  }

  /// 在线视频（媒体服务器 / 在线源扩展等网络流）点制卡后卡往哪去：后台写入（默认）/
  /// 看完再制卡。弹窗不陪等（反馈 OeS0m8tLHc 删了「等待完成」档）。副标题随选中项说明
  /// 取舍，透传 [AppModel.videoOnlineMiningMode]。本地视频恒后台写入，不受影响。
  Widget _buildVideoOnlineMiningModePicker() {
    final VideoOnlineMiningMode mode = appModel.prefsRepo.videoOnlineMiningMode;
    return AdaptiveSettingsPickerRow<VideoOnlineMiningMode>(
      title: t.video_online_mining_mode,
      subtitle: switch (mode) {
        VideoOnlineMiningMode.background =>
          t.video_online_mining_mode_background_hint,
        VideoOnlineMiningMode.deferred =>
          t.video_online_mining_mode_deferred_hint,
      },
      icon: FushiIcons.cloudDownload,
      controlBelow: true,
      selected: mode,
      options: [
        AdaptiveSettingsPickerOption<VideoOnlineMiningMode>(
          value: VideoOnlineMiningMode.background,
          label: t.video_online_mining_mode_background,
        ),
        AdaptiveSettingsPickerOption<VideoOnlineMiningMode>(
          value: VideoOnlineMiningMode.deferred,
          label: t.video_online_mining_mode_deferred,
        ),
      ],
      onChanged: (VideoOnlineMiningMode value) async {
        await appModel.prefsRepo.setVideoOnlineMiningMode(value);
        if (mounted) setState(() {});
      },
    );
  }

  /// galgame 场景卡封面模式，与视频那项**分开存**（`gal_mining_image_mode`）：视频
  /// 动图能拍出口型和动作，galgame 一句台词内画面基本静止，动图多半只是把同一帧存
  /// 二十遍。共用一个开关会逼用户为一边将就另一边。
  ///
  /// galgame 没有「字幕区间」，所以给 gif / 静态截图 / 视频片段三档——不渲染
  /// subtitleStart，免得暗示能选一个对这个场景无意义的模式。这里的视频片段（mp4）
  /// 来自 hook 会话的窗口录制 + 台词时间戳；普通视频页直接截取源视频。
  Widget _buildGalMiningImageModePicker() {
    final VideoMiningImageMode current = appModel.prefsRepo.galMiningImageMode;
    return AdaptiveSettingsPickerRow<VideoMiningImageMode>(
      title: t.gal_mining_image_mode,
      icon: FushiIcons.image,
      controlBelow: true,
      // 历史值可能是 subtitleStart（与视频项共用枚举）：按 isStill 归到静态截图，
      // 不让 picker 落在一个没渲染的选项上。
      selected: current.isVideoClip
          ? VideoMiningImageMode.videoClip
          : current.isStill
          ? VideoMiningImageMode.currentFrame
          : VideoMiningImageMode.gif,
      options: [
        AdaptiveSettingsPickerOption<VideoMiningImageMode>(
          value: VideoMiningImageMode.gif,
          label: t.video_mining_image_mode_gif,
        ),
        AdaptiveSettingsPickerOption<VideoMiningImageMode>(
          value: VideoMiningImageMode.currentFrame,
          label: t.gal_mining_image_mode_screenshot,
        ),
        AdaptiveSettingsPickerOption<VideoMiningImageMode>(
          value: VideoMiningImageMode.videoClip,
          label: t.gal_mining_image_mode_video_clip,
        ),
      ],
      onChanged: (VideoMiningImageMode mode) {
        appModel.prefsRepo.setGalMiningImageMode(mode);
        setState(() {});
      },
    );
  }

  /// 动图**编码格式**，与上面两个「封面模式」正交：模式决定用不用动图，格式决定动图
  /// 怎么编码。视频 / gal 各存一份（同 image mode 的分法）。
  ///
  /// 三档共用一套 option 文案（[t.mining_animated_format_avif] 等）——格式本身的含义与
  /// 场景无关，没必要为两个页面各写一份会漂开的文案。
  Widget _buildAnimatedFormatPicker({
    required String title,
    String? subtitle,
    required MiningAnimatedFormat selected,
    required void Function(MiningAnimatedFormat) onChanged,
  }) {
    return AdaptiveSettingsPickerRow<MiningAnimatedFormat>(
      title: title,
      subtitle: subtitle,
      icon: FushiIcons.playCircle,
      controlBelow: true,
      selected: selected,
      options: [
        AdaptiveSettingsPickerOption<MiningAnimatedFormat>(
          value: MiningAnimatedFormat.avif,
          label: t.mining_animated_format_avif,
        ),
        AdaptiveSettingsPickerOption<MiningAnimatedFormat>(
          value: MiningAnimatedFormat.webp,
          label: t.mining_animated_format_webp,
        ),
        AdaptiveSettingsPickerOption<MiningAnimatedFormat>(
          value: MiningAnimatedFormat.gif,
          label: t.mining_animated_format_gif,
        ),
      ],
      onChanged: (MiningAnimatedFormat format) {
        onChanged(format);
        setState(() {});
      },
    );
  }

  Widget _buildVideoMiningAnimatedFormatPicker() => _buildAnimatedFormatPicker(
    title: t.video_mining_animated_format,
    selected: appModel.prefsRepo.videoMiningAnimatedFormat,
    onChanged: appModel.prefsRepo.setVideoMiningAnimatedFormat,
  );

  Widget _buildGalMiningAnimatedFormatPicker() => _buildAnimatedFormatPicker(
    title: t.gal_mining_animated_format,
    selected: appModel.prefsRepo.galMiningAnimatedFormat,
    onChanged: appModel.prefsRepo.setGalMiningAnimatedFormat,
  );

  /// 静图（截图）**编码格式**，与上面两轴正交：封面模式选「用不用动图 / 静帧取
  /// 哪一帧」，动图格式选「动图怎么编码」，本项只管「那一帧怎么编码」。
  ///
  /// 常显（不按 imageMode 隐藏）：动图抽取失败会降级成静帧，所以即使选着动图，
  /// 本项也仍然决定那张降级图的格式；时隐时现反而让用户以为它不生效。
  ///
  /// 视频 / gal 各存一份（同 image mode、animated format 的分法）：gal 的静图来自
  /// 窗口抓图（本身就是 PNG），与视频帧的取舍不同，共用一个开关会逼用户将就。
  /// 三档共用一套 option 文案 —— 格式含义与场景无关。
  Widget _buildStillFormatPicker({
    required String title,
    String? subtitle,
    required MiningStillFormat selected,
    required void Function(MiningStillFormat) onChanged,
  }) {
    return AdaptiveSettingsPickerRow<MiningStillFormat>(
      title: title,
      subtitle: subtitle,
      icon: FushiIcons.image,
      controlBelow: true,
      selected: selected,
      options: [
        AdaptiveSettingsPickerOption<MiningStillFormat>(
          value: MiningStillFormat.jpg,
          label: t.mining_still_format_jpg,
        ),
        AdaptiveSettingsPickerOption<MiningStillFormat>(
          value: MiningStillFormat.png,
          label: t.mining_still_format_png,
        ),
      ],
      onChanged: (MiningStillFormat format) {
        onChanged(format);
        setState(() {});
      },
    );
  }

  Widget _buildVideoMiningStillFormatPicker() => _buildStillFormatPicker(
    title: t.video_mining_still_format,
    subtitle: t.video_mining_still_format_hint,
    selected: appModel.prefsRepo.videoMiningStillFormat,
    onChanged: appModel.prefsRepo.setVideoMiningStillFormat,
  );

  Widget _buildGalMiningStillFormatPicker() => _buildStillFormatPicker(
    title: t.gal_mining_still_format,
    selected: appModel.prefsRepo.galMiningStillFormat,
    onChanged: appModel.prefsRepo.setGalMiningStillFormat,
  );

  /// 音画同步片段**容器 + 编码**（与动图 / 静图两轴正交，只在封面模式为 videoClip 时
  /// 生效）。视频 / gal 各存一份（同上两轴的分法），共用一套 option 文案。
  ///
  /// 默认值不在这里：偏好层按「老用户是不是显式选过 MP4 片段」推导（见
  /// `PreferencesRepository.videoMiningClipFormat`）。
  Widget _buildClipFormatPicker({
    required String title,
    required MiningClipFormat selected,
    required void Function(MiningClipFormat) onChanged,
  }) {
    return AdaptiveSettingsPickerRow<MiningClipFormat>(
      title: title,
      subtitle: t.mining_clip_format_hint,
      icon: FushiIcons.video,
      controlBelow: true,
      selected: selected,
      options: [
        for (final MiningClipFormat format in MiningClipFormat.values)
          AdaptiveSettingsPickerOption<MiningClipFormat>(
            value: format,
            label: miningClipFormatLabel(format),
          ),
      ],
      onChanged: (MiningClipFormat format) {
        onChanged(format);
        setState(() {});
      },
    );
  }

  Widget _buildVideoMiningClipFormatPicker() => _buildClipFormatPicker(
    title: t.video_mining_clip_format,
    selected: appModel.prefsRepo.videoMiningClipFormat,
    onChanged: appModel.prefsRepo.setVideoMiningClipFormat,
  );

  Widget _buildGalMiningClipFormatPicker() => _buildClipFormatPicker(
    title: t.gal_mining_clip_format,
    selected: appModel.prefsRepo.galMiningClipFormat,
    onChanged: appModel.prefsRepo.setGalMiningClipFormat,
  );

  /// galgame 制卡句子音频长度策略（全局默认；单游戏在游戏详情页「本游戏制卡设置」
  /// 覆盖）。选项文案与详情页共用 [galMiningAudioModeLabel]。
  Widget _buildGalMiningAudioModePicker() {
    return AdaptiveSettingsPickerRow<GalMiningAudioMode>(
      title: t.gal_mining_audio_mode,
      subtitle: t.gal_mining_audio_mode_hint,
      icon: FushiIcons.audio,
      controlBelow: true,
      selected: appModel.prefsRepo.galMiningAudioMode,
      options: <AdaptiveSettingsPickerOption<GalMiningAudioMode>>[
        for (final GalMiningAudioMode mode in GalMiningAudioMode.values)
          AdaptiveSettingsPickerOption<GalMiningAudioMode>(
            value: mode,
            label: galMiningAudioModeLabel(mode),
          ),
      ],
      onChanged: (GalMiningAudioMode mode) async {
        await appModel.prefsRepo.setGalMiningAudioMode(mode);
        if (mounted) setState(() {});
      },
    );
  }

  Widget _buildGalMiningAudioSecondsSlider() {
    final int seconds = appModel.prefsRepo.galMiningAudioSeconds;
    final String readout = t.gal_mining_audio_seconds_readout(seconds: seconds);
    return AdaptiveSettingsSliderRow(
      title: t.gal_mining_audio_seconds,
      subtitle: t.gal_mining_audio_seconds_hint,
      icon: FushiIcons.timer,
      value: seconds.toDouble(),
      min: kGalMiningAudioSecondsMin.toDouble(),
      max: kGalMiningAudioSecondsMax.toDouble(),
      divisions: kGalMiningAudioSecondsMax - kGalMiningAudioSecondsMin,
      step: 1,
      label: readout,
      readout: readout,
      onChanged: (double value) async {
        await appModel.prefsRepo.setGalMiningAudioSeconds(value.round());
        if (mounted) setState(() {});
      },
    );
  }

  Widget _buildAnkiBackupImportRow() {
    return AdaptiveSettingsRow(
      icon: FushiIcons.importFile,
      showIcon: true,
      title: t.anki_backup_import,
      subtitle: t.anki_backup_import_hint(count: _ankiBackupImportedCount ?? 0),
      trailing: _ankiBackupImportBusy
          ? const SizedBox.square(
              dimension: 24,
              child: FushiCircularProgressIndicator(strokeWidth: 3),
            )
          : null,
      onTap: _ankiBackupImportBusy ? null : _importAnkiBackup,
    );
  }

  Future<void> _loadAnkiBackupImportedCount() async {
    final int count = await AnkiMobileMinedLedger.instance.importedCount();
    if (!mounted) return;
    setState(() => _ankiBackupImportedCount = count);
  }

  /// 选一份 `.colpkg` / `.apkg` → 读出全部笔记第一字段 → 整份替换账本的导入快照。
  Future<void> _importAnkiBackup() async {
    setState(() => _ankiBackupImportBusy = true);
    try {
      final FilePickerResult? picked = await pickFilesByExtensions(
        context: context,
        allowedExtensions: const <String>{'colpkg', 'apkg'},
      );
      final String? path = picked?.files.single.path;
      if (path == null) return;
      final Directory temp = await AppPaths.sessionTempDirectory();
      final Set<String> words = await readAnkiBackupFirstFields(
        backupPath: path,
        workDir:
            '${temp.path}/anki_backup_import_'
            '${DateTime.now().microsecondsSinceEpoch}',
      );
      final int count = await AnkiMobileMinedLedger.instance.replaceImported(
        words,
      );
      if (!mounted) return;
      setState(() => _ankiBackupImportedCount = count);
      FushiToast.show(msg: t.anki_backup_import_done(count: count));
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, stack) {
      ErrorLogService.instance.log('AnkiSettings.importAnkiBackup', e, stack);
      if (mounted) FushiToast.show(msg: t.anki_backup_import_failed);
    } finally {
      if (mounted) setState(() => _ankiBackupImportBusy = false);
    }
  }

  Widget _buildFetchTile(AnkiUiState uiState, AnkiViewModel vm) {
    // Lapis 创建在途时 vm 的 isFetching 也为 true（vm 内部复用同一 flag）；
    // 本行的「正在刷新」文案与 spinner 只对真正的刷新动作显示。
    final bool fetching = uiState.isFetching && !_creatingLapis;
    return AdaptiveSettingsRow(
      icon: FushiIcons.sync,
      showIcon: true,
      title: fetching ? t.anki_fetching : t.anki_fetch,
      // Platform-neutral refresh hint (TODO-400): this row pulls the *current*
      // deck + note-type snapshot from Anki (AnkiConnect on desktop / iOS,
      // AnkiDroid on Android). The dropdowns only ever render what the last
      // fetch returned, so a deck created/renamed in Anki afterwards stays
      // invisible until the user taps here. The subtitle says exactly that,
      // replacing the old AnkiDroid-only "Fetch from AnkiDroid" label that made
      // desktop AnkiConnect users miss this as the refresh entry point.
      subtitle: fetching ? null : t.anki_refresh_hint,
      // Action row, not navigation: a leading icon + state-layer ripple signals
      // tappability (MD3 list-item convention, same as SettingsActionItem); the
      // tap triggers a fetch (spinner while running) rather than opening a
      // subpage, so there is no trailing chevron.
      trailing: fetching
          ? const SizedBox.square(
              dimension: 24,
              child: FushiCircularProgressIndicator(strokeWidth: 3),
            )
          : null,
      // 任一在途动作（刷新或 Lapis 创建）期间都不可重入。
      onTap: uiState.isFetching || _creatingLapis
          ? null
          : () => unawaited(_refreshAndCheckMining(vm)),
    );
  }

  /// BUG-2380：刷新（= 连接 Anki）之后当场判一次「这套配置真能制出卡吗」，判不过
  /// 就地劝建并选用 Lapis —— 与新手引导「测试连接」是同一个判据、同一个弹窗
  /// （[promptCreateLapisIfCannotMine]），两处不许各写一套。
  Future<void> _refreshAndCheckMining(AnkiViewModel vm) async {
    await vm.fetchConfiguration();
    if (!mounted) return;
    await promptCreateLapisIfCannotMine(context: context, viewModel: vm);
  }

  /// 移动端「改用 AnkiConnect」开关。
  ///
  /// 打开前先用**当前填的** host / port / API key 向插件发一条探测（BUG-5899）：
  /// 要不要 key、key 对不对，只有插件配置说了算。此前这里只查「key 非空」——插件
  /// 默认不设 `apiKey`，于是用户被逼着随手填一串没人校验的数字；插件设了 key 时
  /// 填错也照样放行，要到第一次制卡才报错。探测不过就不打开，并说清是哪种原因。
  /// 关闭不需要探测：退回原生后端不依赖网络。
  Future<void> _updateMobileAnkiBackend(
    AnkiViewModel vm,
    AnkiSettings settings,
    bool useAnkiConnect,
  ) async {
    if (_ankiBackendBusy) return;
    final PlatformServices platformServices = ref.read(
      platformServicesProvider,
    );
    final ProviderContainer container = ProviderScope.containerOf(
      context,
      listen: false,
    );
    setState(() => _ankiBackendBusy = true);
    try {
      if (useAnkiConnect) {
        final String? rejection = mobileAnkiConnectProbeMessage(
          await AnkiConnectService(
            host: settings.ankiConnectHost,
            port: settings.ankiConnectPort,
            apiKey: settings.ankiConnectApiKey,
            useHttps: settings.ankiConnectUseHttps,
          ).probe(),
        );
        if (rejection != null) {
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(FushiSnackBar(content: Text(rejection)));
          }
          return;
        }
      }
      // 后端切换的**唯一**落地路径：持久化 → 更新运行时选择 → 重建仓库 provider。
      // 三步必须一起走完，任何一处单独发生都会制造「存储与运行时不一致」。
      await vm.updateUseAnkiConnectOnMobile(useAnkiConnect);
      platformServices.setUseAnkiConnectOnMobile(useAnkiConnect);
      // Every mining entry point creates its repository through PlatformServices.
      // Rebuild the settings repository immediately as well. Switching clears
      // deck/model data so the target backend cannot consume the previous
      // backend's synthetic ids; Refresh must repopulate it before mining.
      container.invalidate(ankiRepositoryProvider);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(
            content: Text(
              t.anki_connect_backend_switch_failed(error: '$error'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _ankiBackendBusy = false);
    }
  }

  // BUG-1902：「一键创建 Lapis 卡组」同样搬进共享组件（含它自带的在途 spinner 约定：
  // 只跟本行自己的动作，不借 vm 的 isFetching，否则点「刷新」时本行也凭空转圈）。
  Widget _buildCreateLapisTile(AnkiUiState uiState, AnkiViewModel vm) =>
      AnkiCreateLapisRow(
        viewModel: vm,
        isFetching: uiState.isFetching,
        // 本页的「刷新牌组」行要靠这个标志把「获取中…」压住（见 _buildFetchTile）。
        onBusyChanged: (bool busy) {
          if (mounted) setState(() => _creatingLapis = busy);
        },
      );

  // ── Lapis 样式客制化 ─────────────────────────────────────────────────

  Future<void> _openLapisStyleEditor(
    AnkiSettings settings,
    AnkiViewModel vm,
  ) async {
    // 字段映射编辑只在真的选了本地卡型时给出：映射写回本地设置、供本地制卡
    // 渲染用，编辑器据此自我门控（卡型里没有的字段一律不显示）。
    final List<String> localNoteTypeFields =
        settings.selectedNoteType?.fields ?? const <String>[];
    // 预览基线取用户 Anki 里现有的 Lapis CSS（剥掉 Fushi 托管区段），编辑器里
    // 看到的才是他自己那张卡。读不到就退回内置副本——只影响预览观感，不影响写入。
    // 「制卡到已配对设备」开启时这条读取走互联，返回的是**主机端**的 Lapis。
    String? baseCss;
    List<String> noteTypeFields = localNoteTypeFields;
    try {
      final AnkiNoteTypeDefinition? def = await vm.lapisTemplateService
          .readNoteTypeDefinitionForPreview(LapisNoteType.modelName);
      if (def != null) {
        baseCss = stripLapisUserSection(def.css);
        // 手机端 + 互联：本地没配 Anki 卡型时，自定义区域的字段候选取样式将
        // 落地的那个卡型（主机端 Lapis）——否则区域区永远停在「先选卡型」。
        if (noteTypeFields.isEmpty) noteTypeFields = def.fields;
      }
    } catch (e) {
      debugPrint('Lapis 预览基线读取失败，退回内置副本: $e');
    }
    if (!mounted) return;
    final LapisVisualEditorResult? result = await Navigator.of(context)
        .push<LapisVisualEditorResult>(
          adaptivePageRoute<LapisVisualEditorResult>(
            context: context,
            builder: (BuildContext context) => LapisStyleEditorPage(
              initialCustomCss: settings.lapisCustomCss,
              fontScalePercent: settings.lapisFontScalePercent,
              noteTypeFields: noteTypeFields,
              initialFieldMappings: settings.fieldMappings,
              initialBlocks: settings.lapisCustomBlocks,
              baseCss: baseCss,
              // 映射编辑仍按**本地**卡型门控：远端字段候选只服务区域摆放，映射
              // 本身是本地制卡配置，本地没选卡型就没有可写的映射目标。
              pickHandlebar: localNoteTypeFields.isEmpty
                  ? null
                  : (String field, String currentValue) =>
                        _pickHandlebar(field, currentValue),
              // 「让 AI 帮忙」的提供商按功能指派解析；编辑器本身零 Riverpod 依赖，
              // 所以在这里读偏好再传进去。
              aiEnabled: isAiModuleEnabled(
                ref.read(appProvider).moduleVisibility,
              ),
              savedPromptStoreOf: () => ref.read(preferencesRepositoryProvider),
              resolveAiProvider: () {
                final PreferencesRepository prefs = ref.read(
                  preferencesRepositoryProvider,
                );
                return prefs.aiFeatureAssignments.resolve(
                  AiFeature.lapisStyle,
                  prefs.aiProviders,
                );
              },
            ),
          ),
        );
    if (result == null) return;
    await applyLapisVisualEditorResult(vm, result);
  }

  Future<void> _applyLapisStyling(
    AnkiViewModel vm, {
    bool force = false,
  }) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    setState(() => _lapisBusy = true);
    final LapisApplyResult result;
    try {
      result = await vm.lapisTemplateService.applyCustomization(force: force);
    } catch (e) {
      messenger.showSnackBar(
        FushiSnackBar(content: Text(t.anki_lapis_apply_failed(error: '$e'))),
      );
      return;
    } finally {
      if (mounted) setState(() => _lapisBusy = false);
    }
    if (!mounted) return;
    switch (result) {
      case LapisApplyResult.applied:
        await vm.refreshSettingsFromStore();
        messenger.showSnackBar(
          FushiSnackBar(content: Text(t.anki_lapis_apply_done)),
        );
      case LapisApplyResult.upToDate:
        await vm.refreshSettingsFromStore();
        messenger.showSnackBar(
          FushiSnackBar(content: Text(t.anki_lapis_up_to_date)),
        );
      case LapisApplyResult.needsConfirm:
        final bool ok = await showFushiConfirmDialog(
          context: context,
          title: t.anki_lapis_foreign_edit_title,
          message: t.anki_lapis_foreign_edit_body,
          icon: FushiIcons.warning,
        );
        if (ok && mounted) await _applyLapisStyling(vm, force: true);
      case LapisApplyResult.notFound:
        messenger.showSnackBar(
          FushiSnackBar(content: Text(t.anki_lapis_not_found)),
        );
      case LapisApplyResult.unsupported:
        // 整区已按 supportsNoteTypeEditing 隐藏，此分支只是防御。
        break;
    }
  }

  /// 恢复出厂 Lapis。破坏性动作，必须二次确认；确认后备份门在服务层强制走。
  Future<void> _restoreLapisFactory(AnkiViewModel vm) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.anki_lapis_restore_factory,
      message: t.anki_lapis_restore_factory_confirm,
      icon: FushiIcons.restart,
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() => _lapisBusy = true);
    try {
      final LapisRestoreFactoryResult result = await vm.lapisTemplateService
          .restoreFactoryDefaults();
      // 恢复会清空 Fushi 侧客制化（字号/CSS/自定义区域），UI 必须跟着刷新，
      // 否则设置页还显示恢复前的字号、编辑器打开还是旧区域。
      await vm.refreshSettingsFromStore();
      final String message = switch (result) {
        LapisRestoreFactoryResult.restored => t.anki_lapis_restore_factory_done,
        LapisRestoreFactoryResult.notFound => t.anki_lapis_not_found,
        // 整区已按 supportsNoteTypeEditing 隐藏，此分支只是防御。
        LapisRestoreFactoryResult.unsupported => t.anki_lapis_not_found,
      };
      messenger.showSnackBar(FushiSnackBar(content: Text(message)));
    } catch (e) {
      messenger.showSnackBar(
        FushiSnackBar(
          content: Text(t.anki_lapis_restore_factory_failed(error: '$e')),
        ),
      );
    } finally {
      if (mounted) setState(() => _lapisBusy = false);
    }
  }

  /// 下载 AnkiConnect 并交给正在运行的 Anki 安装。
  ///
  /// 措辞上刻意不说「已安装」：装不装由用户在 Anki 自己弹的确认框里决定，之后
  /// 还要重启 Anki 才生效，Fushi 两件事都无从得知。能证明插件真的到位的只有
  /// 之后 AnkiConnect 能应答，那属于连接探活，不是这里该声称的。
  /// 挑一个本机空闲端口，同时写进 Anki 的 AnkiConnect 插件配置和本 app 设置。
  ///
  /// 两处都写才算改完：AnkiConnect 的监听端口只由插件配置 `webBindPort` 决定
  /// （上游没给它留环境变量口子），app 这边只是去连它。改完必须重启 Anki——插件
  /// 只在加载时读一次配置，这一点由 SnackBar 如实告诉用户，不假装立刻生效。
  ///
  /// 找不到插件配置（Anki 没装 / 一次都没跑过 / 用了自定义基目录）时**仍然**改本
  /// app 的端口，并把「请去 Anki 里把 webBindPort 也改成这个」写进提示：把用户留在
  /// 一个「两边都是旧端口」的状态，等于这次点击什么也没发生。
  Future<void> _switchToFreeAnkiConnectPort(
    AnkiViewModel vm,
    AnkiSettings settings,
  ) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    setState(() => _portRepairBusy = true);
    try {
      final AnkiPortRepairOutcome outcome = await repairAnkiConnectPort(
        vm,
        settings,
      );
      messenger.showSnackBar(
        FushiSnackBar(content: Text(ankiPortRepairMessage(outcome))),
      );
    } finally {
      if (mounted) setState(() => _portRepairBusy = false);
    }
  }

  List<Widget> _buildAnkiDesktopLaunchRows(
    AnkiViewModel vm,
    AnkiSettings settings,
  ) {
    final String executable = settings.ankiDesktopExecutable;
    return <Widget>[
      SettingsSearchTarget(
        id: 'card_creation.anki.desktop_auto_launch',
        child: AdaptiveSettingsSwitchRow(
          title: t.anki_desktop_auto_launch,
          subtitle: t.anki_desktop_auto_launch_hint,
          value: settings.autoLaunchAnkiDesktop,
          onChanged: (bool value) =>
              _setAutoLaunchAnkiDesktop(vm, settings, value),
        ),
      ),
      SettingsSearchTarget(
        id: 'card_creation.anki.desktop_executable',
        child: AdaptiveSettingsRow(
          icon: FushiIcons.folderOpen,
          showIcon: true,
          title: t.anki_desktop_executable,
          subtitle: executable.isNotEmpty
              ? executable
              : (Platform.isWindows
                    ? t.anki_desktop_executable_unset_required
                    : t.anki_desktop_executable_unset_default),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (_supportsAnkiExecutableDetect)
                FushiIconButtonControl(
                  icon: const FushiIcon(FushiIcons.manageSearch),
                  tooltip: t.anki_desktop_executable_detect,
                  onPressed: () => _detectAnkiExecutable(vm),
                ),
              if (executable.isNotEmpty)
                FushiIconButtonControl(
                  icon: const FushiIcon(FushiIcons.close),
                  tooltip: t.clear,
                  onPressed: () => vm.setAnkiDesktopExecutable(''),
                ),
            ],
          ),
          onTap: () => _pickAnkiExecutable(vm),
        ),
      ),
      SettingsSearchTarget(
        id: 'card_creation.anki.desktop_launch',
        child: AdaptiveSettingsRow(
          icon: FushiIcons.openInNew,
          showIcon: true,
          title: t.anki_desktop_launch,
          trailing: _ankiLaunchBusy
              ? const SizedBox.square(
                  dimension: 24,
                  child: FushiCircularProgressIndicator(strokeWidth: 3),
                )
              : null,
          onTap: _ankiLaunchBusy
              ? null
              : () => _launchAnkiDesktop(vm, settings),
        ),
      ),
    ];
  }

  /// 打开开关时若本平台必须有路径而还没有，先试着从运行中的 Anki 认出来；
  /// 认不出就提示去选——开关照样打开，路径补上后下次启动即生效。
  Future<void> _setAutoLaunchAnkiDesktop(
    AnkiViewModel vm,
    AnkiSettings settings,
    bool value,
  ) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final bool needsExecutable = await applyAutoLaunchAnkiDesktop(
      vm,
      settings,
      value,
    );
    if (!needsExecutable) return;
    messenger.showSnackBar(
      FushiSnackBar(content: Text(t.anki_desktop_launch_not_configured)),
    );
  }

  Future<void> _detectAnkiExecutable(AnkiViewModel vm) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    if (await detectAndStoreAnkiExecutable(vm) == null) {
      messenger.showSnackBar(
        FushiSnackBar(content: Text(t.anki_desktop_executable_detect_failed)),
      );
    }
  }

  Future<void> _pickAnkiExecutable(AnkiViewModel vm) async {
    final FilePickerResult? picked = await pickFilesByExtensions(
      context: context,
      allowedExtensions: Platform.isWindows
          ? const <String>{'exe'}
          : (Platform.isMacOS ? const <String>{'app'} : null),
      dialogTitle: t.anki_desktop_executable,
    );
    final String? path = picked?.files.single.path;
    if (path == null) return;
    await vm.setAnkiDesktopExecutable(path);
  }

  Future<void> _launchAnkiDesktop(
    AnkiViewModel vm,
    AnkiSettings settings,
  ) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    setState(() => _ankiLaunchBusy = true);
    try {
      final AnkiDesktopLaunchResult result = await launchAnkiDesktopAndLearn(
        vm,
        settings,
      );
      messenger.showSnackBar(
        FushiSnackBar(content: Text(ankiLaunchMessage(result))),
      );
    } finally {
      if (mounted) setState(() => _ankiLaunchBusy = false);
    }
  }

  Future<void> _installAnkiConnectAddon() async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    setState(() => _addonInstallBusy = true);
    try {
      final AnkiAddonInstallResult result =
          await AnkiConnectInstaller.install();
      messenger.showSnackBar(
        FushiSnackBar(content: Text(ankiAddonInstallMessage(result))),
      );
    } finally {
      if (mounted) setState(() => _addonInstallBusy = false);
    }
  }

  Future<void> _backupLapisTemplate(AnkiViewModel vm) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    setState(() => _lapisBusy = true);
    try {
      final LapisBackupOutcome? outcome = await vm.lapisTemplateService
          .backupNow();
      messenger.showSnackBar(
        FushiSnackBar(content: Text(lapisBackupMessage(outcome))),
      );
    } catch (e) {
      messenger.showSnackBar(
        FushiSnackBar(content: Text(t.anki_lapis_backup_failed(error: '$e'))),
      );
    } finally {
      if (mounted) setState(() => _lapisBusy = false);
    }
  }

  Future<void> _restoreLapisBackup(AnkiViewModel vm) async {
    // 在第一个 await 之前就占住 _lapisBusy：列备份是异步的，这段窗口里
    // `_lapisBusy ? null : ...` 的门还是开的，第二次点击能进来并开出第二条
    // 恢复流程，两条流程写同一个 note type。占位必须先于任何 await。
    setState(() => _lapisBusy = true);
    try {
      await _runRestoreLapisBackup(vm);
    } finally {
      if (mounted) setState(() => _lapisBusy = false);
    }
  }

  Future<void> _runRestoreLapisBackup(AnkiViewModel vm) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    final List<File> backups = await vm.lapisTemplateService.listBackups();
    if (!mounted) return;
    if (backups.isEmpty) {
      messenger.showSnackBar(
        FushiSnackBar(content: Text(t.anki_lapis_restore_empty)),
      );
      return;
    }
    final File? chosen = await showAppDialog<File>(
      context: context,
      builder: (BuildContext context) => FushiSimpleDialog(
        title: Text(t.anki_lapis_restore),
        children: [
          for (final File f in backups.take(30))
            FushiSimpleDialogOption(
              onPressed: () => Navigator.pop(context, f),
              child: Text(_lapisBackupLabel(f)),
            ),
        ],
      ),
    );
    if (chosen == null || !mounted) return;
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.anki_lapis_restore,
      message: t.anki_lapis_restore_confirm,
      icon: FushiIcons.restoreBackup,
      destructive: true,
    );
    if (!ok || !mounted) return;
    // 两步都可能失败，两步的失败都必须让用户看见：把「第一个失败」收进
    // failure，最后统一出一条 snackbar。刷新**不能**放 finally——finally 里的
    // await 抛出就成了没人接的异步异常（页面继续显示恢复前的值，用户只看到
    // 什么都没发生），正是本 PR 要修的「谎报」同一类问题。
    Object? failure;
    try {
      await vm.lapisTemplateService.restoreBackup(chosen);
    } catch (e) {
      failure = e;
    }
    // 成功失败都要刷：restoreBackup 在卡模板失败前已经把 styling 与 settings
    // 写穿了，只刷成功路径会让页面继续显示恢复前的字号/自定义 CSS。
    try {
      await vm.refreshSettingsFromStore();
    } catch (e) {
      failure ??= e; // 恢复本身的错更接近根因，优先呈现它。
    }
    messenger.showSnackBar(
      FushiSnackBar(
        content: Text(
          failure == null
              ? t.anki_lapis_restore_done
              : t.anki_lapis_restore_failed(error: '$failure'),
        ),
      ),
    );
  }

  /// 「扫描重复（不改动）」：只跑干跑并把清单摊给用户看，不提供删除按钮。
  Future<void> _scanMediaDedup(AnkiViewModel vm) async {
    final AnkiMediaDedupReport? plan = await _runDedupPass(vm, dryRun: true);
    if (plan == null || !mounted) return;
    await showAnkiMediaDedupPlanDialog(context, plan, offerDelete: false);
  }

  /// 「立即去重」：**永远先干跑**，把「删哪些文件、各占多少空间、保留的是哪
  /// 一份」逐条列给用户；用户在弹窗里点确认之后才跑真删。用户没确认之前一个
  /// 文件都不会动。
  Future<void> _runMediaDedup(AnkiViewModel vm) async {
    final AnkiMediaDedupReport? plan = await _runDedupPass(vm, dryRun: true);
    if (plan == null || !mounted) return;
    final bool confirmed = await showAnkiMediaDedupPlanDialog(
      context,
      plan,
      offerDelete: true,
    );
    if (!confirmed || !mounted) return;
    final AnkiMediaDedupReport? result = await _runDedupPass(vm, dryRun: false);
    if (result == null || !mounted) return;
    await showAnkiMediaDedupReportDialog(context, result);
  }

  /// 跑一遍去重（干跑或真跑），带模态进度对话框与取消（BUG-1263）。
  /// 后端不支持 / 出错 / 干跑被取消时给出提示并返回 null；真跑被取消时正常
  /// 返回报告（结果弹窗里说明只统计已完成部分）。
  Future<AnkiMediaDedupReport?> _runDedupPass(
    AnkiViewModel vm, {
    required bool dryRun,
  }) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    setState(() => _dedupBusy = true);
    AnkiMediaDedupReport? report;
    try {
      report = await runAnkiMediaDedupWithProgress(
        context,
        vm.mediaDedupRunner,
        dryRun: dryRun,
      );
    } catch (e) {
      messenger.showSnackBar(
        FushiSnackBar(content: Text(t.anki_dedup_failed(error: '$e'))),
      );
      return null;
    } finally {
      if (mounted) setState(() => _dedupBusy = false);
    }
    if (report == null) {
      messenger.showSnackBar(
        FushiSnackBar(content: Text(t.anki_dedup_unavailable)),
      );
      return null;
    }
    if (report.cancelled && dryRun) {
      // 干跑被取消：清单不完整，摊出来只会误导用户。
      messenger.showSnackBar(
        FushiSnackBar(content: Text(t.anki_dedup_cancelled)),
      );
      return null;
    }
    return report;
  }

  /// 备份文件名 `lapis-<ISO时间戳(冒号→'-')>.json` → 本地可读时间标签；
  /// 解析失败原样显示文件名主体（仍可区分）。时刻解析走
  /// [parseLapisBackupTimestamp]——保留策略用的是同一份判据，两处各写一个
  /// 正则就会出现「界面认得出、清理认不出（于是永不删）」这种静默错位。
  String _lapisBackupLabel(File f) {
    final String name = f.uri.pathSegments.last;
    final DateTime? dt = parseLapisBackupTimestamp(name)?.toLocal();
    if (dt != null) return dt.toString().split('.').first;
    return name.replaceFirst('lapis-', '').replaceFirst('.json', '');
  }

  // BUG-1902：牌组 / 笔记类型选择行搬到 `anki/anki_config_controls.dart`，与新手引导
  // 共用同一份实现——此前它们是本 State 的私有方法，跨文件不可见，引导页只能显示
  // 三行只读文本。这里保留同名薄封装，本页其余调用点不动。
  Widget _buildDeckDropdown(AnkiSettings settings, AnkiViewModel vm) =>
      AnkiDeckPickerRow(settings: settings, viewModel: vm);

  Widget _buildNoteTypeDropdown(AnkiSettings settings, AnkiViewModel vm) =>
      AnkiNoteTypePickerRow(settings: settings, viewModel: vm);

  /// 「按词频重排新卡」入口。只有 AnkiConnect 有卡片级读写；其它后端把行
  /// 置灰并说明原因，而不是隐藏——隐藏会让用户以为功能不存在。连着的
  /// AnkiConnect 没有原生重排接口时同样置灰，并说明要换哪种版本。
  Widget _buildDeckRepositionRow(
    AnkiViewModel vm, {
    List<AnkiDeck>? decks,
    int? initialDeckId,
  }) {
    // watch：探测结论（AnkiUiState.deckRepositionAvailable）回来后重画这一行。
    ref.watch(ankiViewModelProvider);
    final bool supported = vm.canRepositionDeck;
    return AdaptiveSettingsRow(
      icon: FushiIcons.sort,
      showIcon: true,
      title: t.anki_reposition_title,
      subtitle: supported
          ? t.anki_reposition_hint
          : _repositionUnavailableReason(vm),
      subtitleMaxLines: 3,
      onTap: supported
          ? () => _openDeckReposition(
              vm,
              decks: decks,
              initialDeckId: initialDeckId,
            )
          : null,
    );
  }

  /// 「制卡后自动重排」开关。与上面那行同样的支持判据：不支持的后端置灰而
  /// 不隐藏，否则用户会以为这功能不存在。
  Widget _buildAutoRepositionRow(AnkiSettings settings, AnkiViewModel vm) {
    ref.watch(ankiViewModelProvider);
    final bool supported = vm.canAutoReposition;
    return AdaptiveSettingsSwitchRow(
      icon: FushiIcons.sync,
      showIcon: true,
      title: t.anki_reposition_auto_title,
      subtitle: supported
          ? t.anki_reposition_auto_hint
          : _repositionUnavailableReason(vm),
      value: supported && settings.autoRepositionEnabled,
      onChanged: supported ? (bool v) => vm.setAutoRepositionEnabled(v) : null,
    );
  }

  /// 重排入口置灰时的原因：后端类型不支持，还是连着的 AnkiConnect 版本缺原生接口。
  String _repositionUnavailableReason(AnkiViewModel vm) =>
      vm.deckRepositionBlockedByBackend
      ? t.anki_reposition_ankiconnect_unsupported
      : t.anki_reposition_unsupported;

  Future<void> _openDeckReposition(
    AnkiViewModel vm, {
    List<AnkiDeck>? decks,
    int? initialDeckId,
  }) {
    // 隐藏的词频词典根本不进引擎（AppModel.bucketDictPaths），列表只给已装载的。
    final List<String> loaded = loadedFrequencyDictionaryNames(appModel);
    return showAnkiDeckRepositionDialog(
      context,
      viewModel: vm,
      loadedFrequencyDictionaries: loaded,
      decks: decks,
      initialDeckId: initialDeckId,
    );
  }

  List<Widget> _buildFieldMappings(AnkiSettings settings, AnkiViewModel vm) {
    final noteType = settings.selectedNoteType;
    if (noteType == null) return const <Widget>[];

    return noteType.fields.map((field) {
      final value = settings.fieldMappings[field] ?? '';
      return AdaptiveSettingsNavigationRow(
        title: field,
        subtitle: value.isEmpty ? t.anki_field_not_mapped : value,
        icon: FushiIcons.edit,
        onTap: () => _showHandlebarPicker(field, value, vm),
      );
    }).toList();
  }

  Future<void> _showHandlebarPicker(
    String field,
    String currentValue,
    AnkiViewModel vm,
  ) async {
    final String? result = await _pickHandlebar(field, currentValue);
    if (result != null) vm.updateFieldMapping(field, result);
  }

  /// 只负责「让用户选一个占位符」，不落盘。设置页选完立即写回；可视化编辑器
  /// 里的选择要跟样式一起走保存/取消，所以落盘时机必须由调用方决定。
  Future<String?> _pickHandlebar(String field, String currentValue) async {
    final dictionaryNames = appModel.dictRepo.termDictionaries
        .map((d) => d.name)
        .toList();
    // 隐藏没被用到的旧别名；当前字段正用着的旧别名仍会出现（并标「已弃用」）。
    final options = AnkiHandlebarOptions.optionsForField(
      dictionaryNames: dictionaryNames,
      frequencyDictionaryNames: appModel.dictRepo.freqDictionaries
          .map((d) => d.name)
          .toList(),
      currentValue: currentValue,
    );

    return showAppDialog<String>(
      context: context,
      builder: (ctx) => AnkiHandlebarPickerDialog(
        title: t.anki_select_handlebar(field: field),
        initialValue: currentValue,
        options: options,
        labelFor: ankiHandlebarLabel,
      ),
    );
  }

  Widget _buildTagsInput(AnkiSettings settings, AnkiViewModel vm) {
    return AdaptiveSettingsRow(
      title: t.anki_tags,
      subtitle: t.anki_tags_profile_hint,
      controlBelow: true,
      trailing: AdaptiveSettingsTextField(
        initialValue: settings.tags,
        labelText: t.anki_tags,
        hintText: t.anki_tags_hint,
        onChanged: (v) => vm.updateTags(v),
      ),
    );
  }

  /// 反馈 ORHr4_WDOy：所有 Profile 共用的标签，与上面按 Profile 的那一行叠加
  /// （[AnkiSettings.noteTags]）。
  Widget _buildGlobalTagsInput(AnkiSettings settings, AnkiViewModel vm) {
    return AdaptiveSettingsRow(
      title: t.anki_tags_global,
      subtitle: t.anki_tags_global_hint,
      controlBelow: true,
      trailing: AdaptiveSettingsTextField(
        initialValue: settings.globalTags,
        labelText: t.anki_tags_global,
        hintText: t.anki_tags_hint,
        onChanged: (v) => vm.updateGlobalTags(v),
      ),
    );
  }

  /// 查重范围单选。Anki 的 `deck:X` 包含 X 的子卡组，但**不包含**父卡组与
  /// 兄弟子卡组，所以把制卡目标选成 `Lapis::Vocab` 时，同一个词早先制在
  /// `Lapis::Sentences` 里就查不到、被当成新词（Yomitan 对应 duplicate scope）。
  /// deckRoot = 根卡组及其全部子卡组；collection = 不限卡组。仅 AnkiConnect
  /// 生效（AnkiDroid 经 ContentProvider 按笔记类型全库查，本就等价 collection）。
  Widget _buildDuplicateScopePicker(AnkiSettings settings, AnkiViewModel vm) {
    return AdaptiveSettingsPickerRow<AnkiDuplicateScope>(
      title: t.anki_duplicate_scope,
      subtitle: t.anki_duplicate_scope_hint,
      controlBelow: true,
      selected: settings.duplicateScope,
      options: [
        AdaptiveSettingsPickerOption<AnkiDuplicateScope>(
          value: AnkiDuplicateScope.deck,
          label: t.anki_duplicate_scope_deck,
        ),
        AdaptiveSettingsPickerOption<AnkiDuplicateScope>(
          value: AnkiDuplicateScope.deckRoot,
          label: t.anki_duplicate_scope_deck_root,
        ),
        AdaptiveSettingsPickerOption<AnkiDuplicateScope>(
          value: AnkiDuplicateScope.collection,
          label: t.anki_duplicate_scope_collection,
        ),
      ],
      onChanged: (scope) => vm.updateDuplicateScope(scope),
    );
  }

  /// TODO-614：「覆写已制卡片」范围单选。latest=仅本会话最近一张（默认=现状）；
  /// all=按与查重同一条件（第一字段=expression）覆写任意已存在卡，使更早制的卡也
  /// 能在弹窗里点绿 ✓↩ 覆写。AnkiDroid 拿不到 note id → 选 all 仍降级为不可覆写
  /// 更早卡（与现状一致），不破坏现有行为。
  Widget _buildOverwriteScopePicker(AnkiSettings settings, AnkiViewModel vm) {
    return AdaptiveSettingsPickerRow<AnkiOverwriteScope>(
      title: t.anki_overwrite_scope,
      subtitle: t.anki_overwrite_scope_hint,
      controlBelow: true,
      selected: settings.overwriteScope,
      options: [
        AdaptiveSettingsPickerOption<AnkiOverwriteScope>(
          value: AnkiOverwriteScope.latest,
          label: t.anki_overwrite_scope_latest,
        ),
        AdaptiveSettingsPickerOption<AnkiOverwriteScope>(
          value: AnkiOverwriteScope.all,
          label: t.anki_overwrite_scope_all,
        ),
      ],
      onChanged: (scope) => vm.updateOverwriteScope(scope),
    );
  }
}

/// A single AnkiConnect connection setting (host / port / API key).
///
/// Persists on EVERY change via [onChanged] — not only on Enter — so tapping
/// "Fetch" right after typing uses the value the user just entered. It holds
/// its own [TextEditingController] (rather than a keyed `initialValue` field)
/// so it also reflects externally-loaded values (async settings load, profile
/// switch) without resetting the caret while the user is typing.
class _AnkiConnectionField extends StatefulWidget {
  const _AnkiConnectionField({
    required this.label,
    required this.value,
    required this.hint,
    required this.onChanged,
    this.keyboardType = TextInputType.text,
    this.obscureText = false,
  });

  final String label;
  final String value;
  final String hint;
  final ValueChanged<String> onChanged;
  final TextInputType keyboardType;
  final bool obscureText;

  @override
  State<_AnkiConnectionField> createState() => _AnkiConnectionFieldState();
}

class _AnkiConnectionFieldState extends State<_AnkiConnectionField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.value,
  );
  final FocusNode _focusNode = FocusNode();

  @override
  void didUpdateWidget(_AnkiConnectionField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Reflect external value changes (async load, profile switch) ONLY while the
    // field is not being edited, so a lagging async save can never clobber the
    // user's in-progress typing.
    if (!_focusNode.hasFocus && widget.value != _controller.text) {
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AdaptiveSettingsRow(
      title: widget.label,
      controlBelow: true,
      trailing: AdaptiveSettingsTextField(
        controller: _controller,
        focusNode: _focusNode,
        keyboardType: widget.keyboardType,
        obscureText: widget.obscureText,
        hintText: widget.hint,
        onChanged: widget.onChanged,
      ),
    );
  }
}

/// 把 Anki 占位符字面量（如 `{book-cover}`）映射成本地化友好标签（如「Book Cover」）。
///
/// **纯展示**：只用于 picker 列表显示，绝不改变写进 `fieldMappings` 的字面量真值
/// （渲染器认的是字面量）。未识别 / 动态占位符回退原字面量，绝不返回空白：
/// - `{single-glossary-<dict>}` → 直接显示词典名 `<dict>`（零新 i18n key）。
/// - 其它未知占位符 → 原样返回 `option`（向后兼容）。
/// - [AnkiHandlebarOptions.deprecatedAliases] 里的旧别名额外套一层「已弃用」标注，
///   提示改用等价新键；标注只是展示，渲染器照旧认这些别名，行为完全不变。
String ankiHandlebarLabel(String option) {
  const String singleGlossaryPrefix = '{single-glossary-';
  if (option.startsWith(singleGlossaryPrefix) && option.endsWith('}')) {
    return option.substring(singleGlossaryPrefix.length, option.length - 1);
  }
  final String base = _ankiHandlebarBaseLabel(option);
  return AnkiHandlebarOptions.deprecatedAliases.contains(option)
      ? t.handlebar_deprecated_label(label: base)
      : base;
}

/// [ankiHandlebarLabel] 的裸标签部分（不含「已弃用」标注）。
///
/// 按登记表 [AnkiHandlebar] 穷举分派：新加一个占位符没配标签会在编译期报错，选择器里
/// 不会出现裸字面量。登记表外（带参数的模式等）原样返回。
String _ankiHandlebarBaseLabel(String option) {
  final AnkiHandlebar? handlebar = AnkiHandlebar.fromWire(option);
  if (handlebar == null) return option;
  return switch (handlebar) {
    AnkiHandlebar.cardVideo => t.anki_video_template_title,
    AnkiHandlebar.expression => t.handlebar_expression,
    AnkiHandlebar.reading => t.handlebar_reading,
    AnkiHandlebar.furiganaPlain => t.handlebar_furigana_plain,
    AnkiHandlebar.audio => t.handlebar_audio,
    AnkiHandlebar.glossary => t.handlebar_glossary,
    AnkiHandlebar.glossaryFirst => t.handlebar_glossary_first,
    AnkiHandlebar.glossaryFirst2 => t.handlebar_glossary_first_n(count: 2),
    AnkiHandlebar.glossaryFirst3 => t.handlebar_glossary_first_n(count: 3),
    AnkiHandlebar.selectedGlossary => t.handlebar_selected_glossary,
    AnkiHandlebar.popupSelectionText => t.handlebar_popup_selection_text,
    AnkiHandlebar.popupSelectionHtml => t.handlebar_popup_selection_html,
    AnkiHandlebar.sentence => t.handlebar_sentence,
    AnkiHandlebar.cueSentence => t.handlebar_cue_sentence,
    AnkiHandlebar.primarySubtitle => t.handlebar_primary_subtitle,
    AnkiHandlebar.secondarySubtitle => t.handlebar_secondary_subtitle,
    AnkiHandlebar.frequencies => t.handlebar_frequencies,
    AnkiHandlebar.frequencyHarmonicRank => t.handlebar_frequency_harmonic_rank,
    AnkiHandlebar.pitchAccentPositions => t.handlebar_pitch_accent_positions,
    AnkiHandlebar.pitchAccentPositionsInline =>
      t.handlebar_pitch_accent_positions_inline,
    AnkiHandlebar.pitchAccentCategories => t.handlebar_pitch_accent_categories,
    AnkiHandlebar.phoneticTranscriptions => t.handlebar_phonetic_transcriptions,
    AnkiHandlebar.documentTitle => t.handlebar_document_title,
    AnkiHandlebar.clipTimestamp => t.handlebar_clip_timestamp,
    AnkiHandlebar.sourceLink => t.handlebar_source_link,
    AnkiHandlebar.cardImage => t.handlebar_card_image,
    AnkiHandlebar.bookCover => t.handlebar_book_cover,
    AnkiHandlebar.videoClip => t.handlebar_video_clip,
    AnkiHandlebar.sentenceAudio => t.handlebar_sentence_audio,
  };
}

/// 默认标签回调：恒等返回原字面量（const 构造器默认值需顶层函数）。
String _identityLabel(String option) => option;

@visibleForTesting
class AnkiHandlebarPickerDialog extends StatefulWidget {
  const AnkiHandlebarPickerDialog({
    required this.title,
    required this.initialValue,
    required this.options,
    this.labelFor = _identityLabel,
    super.key,
  });

  final String title;
  final String initialValue;
  final List<String> options;

  /// 占位符字面量 → 显示标签的纯展示映射（默认恒等：显示原字面量，向后兼容）。
  /// 选中 / 比较 / 写入仍全程用字面量，只有列表显示走此回调。
  final String Function(String option) labelFor;

  @override
  State<AnkiHandlebarPickerDialog> createState() =>
      _AnkiHandlebarPickerDialogState();
}

class _AnkiHandlebarPickerDialogState extends State<AnkiHandlebarPickerDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    // 弹窗整体高度只由外层 [FushiDialogFrame.maxHeightFactor]（0.96）封顶：
    // sheet 不再叠加更紧的内层上限，由 [FushiModalSheetFrame] 的 [Flexible] body
    // 在 DialogFrame 给的空间里自然填满并滚动（header / 搜索框 / footer 固定，选项
    // ListView 吃掉剩余高度）。早先这里用 `(height * 0.24).clamp(56, 320)` 的内层
    // ConstrainedBox 把整个 body（搜索框 + 十几~三十个选项的 ListView）死压在屏高
    // 24% / 封顶 320px——与外层 0.96 彻底矛盾，结果无论屏多大选项区永远只有一点点高
    // （800 高的设备上仅 ~192px），用户嫌「小得可怜」。现在去掉那个封顶后，选项区在
    // 高窗口能占大半屏；小窗口（如 320×240）下 body 是 Flexible 会收缩，header+搜索框
    // +footer 在 DialogFrame 的 0.96×height 上限内，不溢出。
    //
    // 注意：不要在 sheet 上设比 0.96 更小的 maxHeightFactor——那会在小窗口把 sheet
    // 夹得连 header+footer 都装不下而溢出（实测 240 高 + 0.82 factor → 196.8px 不够，
    // RenderFlex overflowed 20px）。
    return FushiDialogFrame(
      maxWidth: 560,
      maxHeightFactor: 0.96,
      insetPadding: EdgeInsets.symmetric(
        horizontal: tokens.spacing.card,
        vertical: tokens.spacing.gap,
      ),
      scrollable: false,
      child: FushiModalSheetFrame(
        title: widget.title,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          0,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AdaptiveSettingsTextField(
              controller: _controller,
              hintText: t.anki_field_not_mapped,
            ),
            SizedBox(height: tokens.spacing.gap),
            Flexible(
              // 选中勾对照**当前输入框值**而非打开时的旧快照（initialValue）：
              // 用户在输入框里改过映射后，勾要实时跟着走，不再指向已过时的旧值。
              // ValueListenableBuilder 只重建选项列表，键入不重建整个弹窗。
              child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _controller,
                builder: (BuildContext context, TextEditingValue value, _) {
                  return ListView.builder(
                    shrinkWrap: true,
                    itemCount: widget.options.length,
                    itemBuilder: (_, i) {
                      final opt = widget.options[i];
                      if (opt == '-') {
                        return const FushiDividerControl(height: 1);
                      }
                      final bool isSelected = value.text == opt;
                      // 当前映射行：M3E secondaryContainer 选中底 + 实心勾。
                      return FushiListItem(
                        title: Text(widget.labelFor(opt)),
                        selected: isSelected,
                        selectedShape: FushiListItemSelectedShape.pill,
                        trailing: isSelected
                            ? FushiIcon(FushiIcons.filled(FushiIcons.success))
                            : null,
                        onTap: () => Navigator.pop(context, opt),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: [
            // 统一走 slang t.*（MaterialLocalizations 跟系统 locale，与应用内
            // 语言切换脱节）。首按钮语义是「清空该字段映射」而非删除实体，
            // 用 dialog_clear。
            FushiDialogAction(
              onPressed: () => Navigator.pop(context, ''),
              label: t.dialog_clear,
            ),
            FushiDialogAction(
              onPressed: () => Navigator.pop(context),
              label: t.dialog_cancel,
            ),
            FushiDialogAction(
              kind: FushiDialogActionKind.primary,
              onPressed: () => Navigator.pop(context, _controller.text),
              label: t.dialog_ok,
            ),
          ],
        ),
      ),
    );
  }
}

/// 制卡设置正文里「挖词目标」分段行与「Fushi 复习」分组的形态（由制卡目标投影）。
typedef AnkiSettingsReviewLayout = ({
  /// 分段行选中「Fushi 复习」：读挖词目标的有效值（[MiningDestination.reviewsInFushi]），
  /// 转发给已配对设备时同样反映本机挖词目标。
  bool targetRowSelectsReview,

  /// 展开「Fushi 复习」分组（牌组 / 笔记类型 / 字段映射）：只在卡真落进本机复习时
  /// （[MiningDestination.landsInLocalReview]）——转发给已配对设备时落点由主机决定，本机
  /// 牌组 / 笔记类型不生效。
  bool showsReviewSection,
});

AnkiSettingsReviewLayout ankiSettingsReviewLayoutFor(
  MiningDestination destination,
) => (
  targetRowSelectsReview: destination.reviewsInFushi,
  showsReviewSection: destination.landsInLocalReview,
);
