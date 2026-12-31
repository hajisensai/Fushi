/// 复习模块主页（底栏 / 侧栏「复习」tab，见 `HomeTab.srs`）：今日计划 + 牌组树 + 热力图 / 未来 7 天，
/// 宽屏右栏是选中牌组的详情（布局见 srs_deck_home.dart）。
///
/// 牌组树每行：顶层牌组的形状徽章 / 子牌组的层级细竖线 + 名字 + 今日进度细条 + 新卡 / 学习 / 到期
/// 三色计数 + 播放按钮（直接复习）；新卡被自动缩减时多一行小字。鼠标按下即可拖动排序；触摸 / 手写笔
/// 不拖（挪牌组走菜单「移动到… / 上移 / 下移」），右键 / 菜单键 / 长按出牌组菜单：自定义学习 / 浏览此牌组的卡片（带
/// `deck:"全名"` 打开浏览页）/ 新建子牌组 / 改名 / 移动 / 牌组设置 / 删除（默认
/// 牌组不可删；空着又没有子牌组时不显示，见 [srsVisibleDecks]）。
/// 顶栏动作默认平铺、放不下才按优先级收进「⋯」（MD3 = [FushiFloatingTopBar] 的
/// 自适应溢出；Apple = 导航栏动作，由 [FushiPageHeader] 自己收）。
library;

import 'dart:async';
import 'dart:convert' show jsonDecode, jsonEncode;
import 'dart:io' show Directory;
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart'
    show RenderSliver, RenderSliverCrossAxisGroup, SliverGeometry;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat, NumberFormat;
import 'package:fushi_engine/srs/apkg/srs_import_report.dart';
import 'package:fushi_engine/srs/srs_browse.dart' show srsDeckQuery;
import 'package:fushi_engine/srs/srs_collection_binding.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_store.dart' show SrsMediaStore;
import 'package:fushi_engine/srs/srs_stats.dart'
    show SrsRwkvHorizon, SrsRwkvNow;
import 'package:fushi_engine/srs/srs_legacy_lapis_migration.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart'
    show
        SrsRemoteServedProfile,
        SrsRemoteStoreError,
        SrsRemoteWire,
        SrsRemoteWireError;
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi/src/sync/auto_backup/auto_backup_settings.dart'
    show autoBackupSupportsCustomFolder;
import 'package:fushi/src/utils/components/fushi_swipe_action_row.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/prefs/pref_providers.dart'
    show activeStatCalendarProvider;
import 'package:fushi/src/models/home_tab.dart'
    show HomeTab, homeShellTabNotifier;
import 'package:fushi/src/pages/implementations/srs/apple/apple_srs_charts.dart';
import 'package:fushi/src/utils/components/apple/apple_bar_chart.dart';
import 'package:fushi/src/pages/implementations/srs/srs_anki_migration_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_history_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_browse_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_conflicts_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deck_settings_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_legacy_lapis_migration_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_load_error.dart';
import 'package:fushi/src/pages/implementations/srs/srs_library_switcher.dart';
import 'package:fushi/src/pages/implementations/srs/srs_media_check_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_note_editor_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_note_types_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_remote_review_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_sync_settings.dart';
import 'package:fushi/src/models/store_compliance.dart'
    show srsDonationAvailable;
import 'package:fushi/src/srs/donation/srs_donation_banner.dart';
import 'package:fushi/src/srs/donation/srs_donation_eligibility.dart'
    show SrsDonationPromptKind;
import 'package:fushi/src/srs/donation/srs_donation_page.dart';
import 'package:fushi/src/srs/donation/srs_donation_providers.dart';
import 'package:fushi/src/pages/implementations/srs/srs_deleted_notes_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart';
import 'package:fushi/src/pages/implementations/srs_stat_charts.dart';
import 'package:fushi/src/pages/implementations/stat_charts.dart'
    show statCountAxisScale;
import 'package:fushi/src/shortcuts/gamepad_service.dart'
    show GamepadButtonIntent;
import 'package:fushi/src/shortcuts/input_binding.dart' show GamepadButton;
import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show ContextMenuTrigger, activeContextMenuAnchor, contextMenuInvoker;
import 'package:fushi/src/srs/srs_app_runtime.dart';
import 'package:fushi/src/srs/srs_import_entry.dart';
import 'package:fushi/src/srs/srs_library.dart';
import 'package:fushi/src/srs/srs_import_task.dart';
import 'package:fushi/src/pages/implementations/srs/srs_import_tasks_bar.dart';
import 'package:fushi/src/srs/srs_home_stats.dart';
import 'package:fushi/src/utils/components/section_visibility.dart';
import 'package:fushi/src/srs/srs_media_check.dart' show takeSrsMediaCheck;
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_kept_libraries.dart';
import 'package:fushi/src/srs/srs_retained_copy.dart';
import 'package:fushi/src/srs/srs_remote_store_client.dart'
    show
        SrsRemoteBadResponse,
        SrsRemoteDeckSnapshot,
        SrsRemoteHostCompat,
        SrsRemoteProfileChoiceCancelled;
import 'package:fushi/src/sync/interconnect_host_client.dart'
    show InterconnectHostError;
import 'package:fushi/src/sync/video_remote_targets.dart'
    show InterconnectHostTarget;
import 'package:fushi/src/srs/srs_starter_packs_dialog.dart';
import 'package:fushi/src/srs/srs_word_audio_backfill_dialog.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_header_more_button.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_tree.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/srs/srs_change_note_type.dart';
import 'package:fushi/src/srs/srs_custom_study_flow.dart';
import 'package:fushi/src/srs/srs_navigation.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassSurfaceStyle, GlassTip, GlassTipAction;
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_input_memo.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_poster_block.dart'
    show FushiMastheadCtaButton;
import 'package:fushi/src/utils/components/fushi_static_masthead.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiRouteBackButton, fushiRouteImpliesBack;
import 'package:fushi/src/pages/implementations/home_dashboard_widgets.dart'
    show HomePosterRows;
import 'package:fushi/src/pages/implementations/home_widget_frame.dart'
    show HomeAppleWidgetCard, kHomeWidgetCardRadius;
import 'package:fushi/src/utils/components/fushi_continue_blocks.dart'
    show FushiBlockSectionTitle;

import 'package:fushi/src/utils/components/fushi_skin.dart';
part 'srs_deck_home.dart';
part 'srs_deck_home_cards.dart';
part 'srs_deck_home_paired.dart';
part 'srs_deck_home_rwkv.dart';
part 'srs_deck_table.dart';
part 'apple/apple_srs_home.part.dart';
part 'apple/apple_srs_cards.part.dart';
part 'apple/apple_srs_deck_tree.part.dart';
part 'apple/apple_srs_tips.part.dart';

/// 行内菜单动作。
enum _DeckAction {
  /// 看牌组详情（宽屏 = 选中、手机 = 进详情页）：只在牌组行菜单里出，由
  /// [_showDeckMenu] 直接交给行的 `onOpen`，不经 `onAction`。
  details,
  customStudy,
  browse,
  addChild,
  rename,
  move,
  moveUp,
  moveDown,
  settings,
  fillWordAudio,
  export,
  delete,
}

enum _ImportSource { anki, file, starter, minedHistory }

/// [purge]：连卡片一起删并彻底清除（v2 `Purge` 操作，各设备一起清内容、不可恢复；见 srs_purge.dart）。
enum _DeckDeleteMode { moveCards, deleteCards, purge }

/// [deckId] 的同级（含自己），按列表顺序（列表是先序、同级已按 [SrsDeckView.compareSiblings] 排好）。
List<SrsDeckSummary> _siblingsOf(
  List<SrsDeckSummary> decks,
  SrsDeckSummary deck,
) => <SrsDeckSummary>[
  for (final SrsDeckSummary d in decks)
    if (d.parentId == deck.parentId) d,
];

/// [rootId] 及其全部子孙牌组的 id（「移动到…」排除目标、拖放判据共用）。
@visibleForTesting
Set<String> srsDeckSubtreeIds(List<SrsDeckSummary> decks, String rootId) {
  final Map<String?, List<String>> children = <String?, List<String>>{};
  for (final SrsDeckSummary d in decks) {
    (children[d.parentId] ??= <String>[]).add(d.deck.id);
  }
  final Set<String> out = <String>{rootId};
  final List<String> stack = <String>[rootId];
  while (stack.isNotEmpty) {
    for (final String c in children[stack.removeLast()] ?? const <String>[]) {
      if (out.add(c)) stack.add(c);
    }
  }
  return out;
}

/// 测试用：「本次启动已问过首次同步」复位（静态标记跨用例共享）。
@visibleForTesting
void debugResetSrsFirstSyncAsked() =>
    _SrsDeckListPageState._askedFirstSync = false;

/// 复习首页要的全部数据。M3E / Apple 两套布局都只读这一份，由
/// [_SrsDeckListPageState._watchInputs] 在页面 build 顶部一次订齐；布局回调里不再订阅。
typedef _SrsHomeInputs = ({
  AsyncValue<SrsDeckListData?> data,
  int conflicts,
  SrsLibraries? libraries,
  SrsHomeStats? stats,
  SrsDonationPromptKind? donation,
  String? scrubError,
  int lapisPending,
  bool joinProvisional,
  int legacyLimitUnitDecks,
});

class SrsDeckListPage extends ConsumerStatefulWidget {
  const SrsDeckListPage({super.key});

  @override
  ConsumerState<SrsDeckListPage> createState() => _SrsDeckListPageState();
}

class _SrsDeckListPageState extends ConsumerState<SrsDeckListPage>
    with StateResourceScope<SrsDeckListPage> {
  /// 首次 v2 同步的确认每次启动最多主动问一次（「稍后」之后点「立即同步」还会再问）。
  static bool _askedFirstSync = false;

  /// 首页「已配对设备」分区的主机、会话与牌组摘要缓存（见 srs_deck_home_paired.dart）。app 级持有，
  /// 页面关掉再开不重新探测 / 握手。
  late final _SrsPairedHosts _paired = ref.read(_srsPairedHostsProvider);

  /// 分区有没有主机：变了才重建页面（分区自己听 [_paired] 的细节变化）。
  bool _hasPaired = false;

  void _onPairedChanged() {
    final bool has = _paired.hosts.isNotEmpty;
    if (has != _hasPaired && mounted) setState(() => _hasPaired = has);
  }

  /// 连主机时「选哪份复习库」的对话框挂在当前显示的首页上（[_SrsPairedHosts.chooseProfile]）。
  Future<String?> _chooseRemoteProfile(
    List<SrsRemoteServedProfile> profiles,
  ) async => mounted ? showSrsRemoteProfileChoice(context, profiles) : null;

  /// 切回复习 tab：刷新已配对主机。本页保活（`HomePage` 的 `_keepAliveTabs`）
  /// 之后 initState 只跑一次，原先靠「每次切入重新挂载」做的这次刷新改在这里做。
  void _onShellTabActivated() {
    if (!mounted || homeShellTabNotifier.value != HomeTab.srs) return;
    srsRunLogged('SrsPairedHosts.refresh', _paired.refresh);
  }

  @override
  void initState() {
    super.initState();
    _hasPaired = _paired.hosts.isNotEmpty;
    _paired.chooseProfile = _chooseRemoteProfile;
    // 退场只摘监听与选库对话框：缓存与会话归 [_srsPairedHostsProvider]，后台刷新跑完
    // 照样落进缓存（BUG-5604：挂载失败与 dispose 共用）。
    onTeardown(() {
      if (_paired.chooseProfile == _chooseRemoteProfile) {
        _paired.chooseProfile = null;
      }
    });
    listenTo(_paired, _onPairedChanged);
    listenTo(homeShellTabNotifier, _onShellTabActivated);
    srsRunLogged('SrsPairedHosts.refresh', _paired.refresh);
    schedulePostFrame((_) {
      if (_askedFirstSync || !mounted) return;
      _askedFirstSync = true;
      srsRunLogged(
        'SrsDeckList.firstSync',
        () => _confirmFirstSync(sync: true),
      );
    });
  }

  /// 问一次首次同步；刚确认就顺手跑一轮。
  ///
  /// 确认之后的那一轮同步归 app 级的 [SrsAppRuntime]，不归这个页面：运行时在第一个 await 之前、页面还挂着时
  /// 就解析好。确认框挂在根导航上，用户点「开始」时首页这一页可能已经卸载（切了 tab / 换了页），以前在 await
  /// 之后才 `ref.read`，页面已卸载就抛「No ProviderScope」，用户刚确认的首次同步不跑（反馈 nxR7tmcOjw）。
  /// 页面卸载得比确认框弹出还早（框根本没弹）时撤回「本次启动已问过」，下次进复习页再问。
  Future<bool> _confirmFirstSync({required bool sync}) async {
    final AppModel app = ref.read(appProvider);
    if (app.prefsRepo.srsSync2MergeConfirmed) return true;
    final SrsAppRuntime? runtime = sync
        ? ref.read(srsAppRuntimeProvider)
        : null;
    final SrsDbStore? store = await readSrsStore(ref);
    if (!mounted) {
      if (sync) _askedFirstSync = false;
      return false;
    }
    final bool ok = await ensureSrsFirstSyncConfirmed(context, app, store);
    if (ok) {
      if (runtime != null) await runtime.syncNow();
    } else if (sync &&
        !app.prefsRepo.srsSync2MergeConfirmed &&
        !context.mounted) {
      _askedFirstSync = false;
    }
    return ok;
  }

  /// Anki 一键迁移完成后：迁进来的笔记里有旧 Lapis（或此前迁移漏掉的字段）时，
  /// 顺手问一句要不要迁到 Fushi 卡片。[context] 是迁移页的。
  Future<void> _offerLegacyLapisMigration(
    BuildContext context,
    SrsImportReport report,
  ) async {
    final SrsDbStore? store = await readSrsStore(ref);
    if (store == null || !context.mounted) return;
    final ({int migratable, int backfill}) pending = await store
        .legacyLapisPendingCounts();
    final int n = pending.migratable + pending.backfill;
    if (n == 0 || !context.mounted) return;
    final bool go = await showFushiConfirmDialog(
      context: context,
      title: t.srs_lapis_migration_title,
      message: t.srs_lapis_migration_entry_summary(n: n),
      confirmLabel: t.srs_lapis_migration_migrate,
    );
    if (go && context.mounted) await openSrsLegacyLapisMigrationPage(context);
  }

  Future<T?> _push<T>(Widget Function(BuildContext context) builder) async {
    final T? result = await srsPushPage<T>(context, builder);
    // 子页里写过数据（复习 / 编辑 / 设置）：回来时重读计数。
    return result;
  }

  Future<void> _addNote({String? deckId}) =>
      _push<void>((_) => SrsNoteEditorPage(initialDeckId: deckId));

  /// [query] 非 null：带着初始查询打开（牌组菜单「浏览此牌组的卡片」= `deck:"全名"`）。
  Future<void> _openBrowse({String? query}) => _push<void>(
    (_) => SrsBrowsePage(
      initialQuery: query,
      onChangeNoteType: showSrsChangeNoteTypeFlow,
      onMigrateToFushiCard: srsMigrateNotesToFushiCard,
    ),
  );

  Future<void> _openMediaCheck() async {
    final SrsDbStore store = await requireSrsStore(ref);
    final SrsMediaStore? media = await ref.read(srsMediaStoreProvider.future);
    if (!mounted || media == null) return;
    final AppModel app = ref.read(appProvider);
    await _push<void>(
      (_) => SrsMediaCheckPage(
        media: media,
        take: () => takeSrsMediaCheck(
          store: store,
          mediaRoot: media.root,
          databaseDirectory: app.databaseDirectory.path,
          backupFolder: app.autoBackup.settings.effectiveFolder(
            supportsCustomFolder: autoBackupSupportsCustomFolder,
          ),
        ),
      ),
    );
  }

  Future<void> _openTrash() => _push<void>((_) => const SrsDeletedNotesPage());

  Future<void> _openNoteTypes() => _push<void>((_) => const SrsNoteTypesPage());

  Future<void> _openConflicts() => _push<void>((_) => const SrsConflictsPage());

  Future<void> _openReview(SrsDeckSummary deck) => _push<void>(
    (_) => SrsReviewPage(deckId: deck.deck.id, deckName: deck.fullName),
  );

  /// 「自定义学习」（Anki Custom Study）：提升今日上限后照常复习，或开一个临时会话（[SrsCustomStudy]）。
  Future<void> _customStudy(SrsDeckSummary deck) => srsRunCustomStudy(
    context,
    ref,
    deck,
    openReview: (SrsCustomStudy? custom) => custom == null
        ? _openReview(deck)
        : _push<void>(
            (_) => SrsReviewPage(
              deckId: deck.deck.id,
              deckName: deck.fullName,
              custom: custom,
            ),
          ),
  );

  Future<void> _createDeck({String? parentId}) async {
    final String? name = await showFushiTextInputDialog(
      context: context,
      title: parentId == null ? t.srs_deck_new : t.srs_deck_new_child,
      labelText: t.srs_deck_name,
      icon: FushiIcons.libraryAdd,
      validator: _validateDeckName,
    );
    if (name == null || !mounted) return;
    final SrsDbStore? store = await readSrsStore(ref);
    if (store == null) return;
    await store.createDeck(name, parentId: parentId);
  }

  /// 回应「每日上限单位改缺省」的提醒：给存量牌组明写 [unit]，再发修订号让列表与提醒重读（[settleSrsLegacyLimitUnit]）。
  Future<void> _settleLegacyLimitUnit(
    SrsDbStore store,
    SrsLimitUnit unit,
  ) async {
    await settleSrsLegacyLimitUnit(store, unit);
  }

  /// 「::」是层级分隔符（导入 / AnkiConnect 按它拆路径），名字里不能出现。
  String? _validateDeckName(String value) =>
      value.contains('::') ? t.srs_deck_name_invalid : null;

  Future<void> _rename(SrsDeckSummary deck) async {
    final String? name = await showFushiTextInputDialog(
      context: context,
      title: t.srs_deck_rename,
      labelText: t.srs_deck_name,
      initialValue: deck.deck.name,
      icon: FushiIcons.rename,
      validator: _validateDeckName,
    );
    if (name == null || name == deck.deck.name || !mounted) return;
    final SrsDbStore? store = await readSrsStore(ref);
    if (store == null) return;
    await store.editField(
      SrsEntityKind.deck,
      deck.deck.id,
      SrsFieldKeys.name,
      name,
    );
  }

  /// 删牌组时卡片的去向二选一（Anki 的删除牌组是连卡片一起删；以前这里只能移走卡片）。
  Future<void> _delete(SrsDeckSummary deck) async {
    final SrsDbStore? before = await readSrsStore(ref);
    if (before == null || !mounted) return;
    // 迁移后的旧版本保留副本（D32）：彻底清除管不到它，里面仍有升级前的原文——选项说明与随后的选择写明，并给立即删除。
    // 状态在后台读（provider 不抛：读不了按没有处理）。容器先取出来，删完重读它时本页可能已经卸载。
    final ProviderContainer container = ProviderScope.containerOf(
      context,
      listen: false,
    );
    final SrsRetainedCopyBackend retainedBackend = ref.read(
      srsRetainedCopyBackendProvider,
    );
    final SrsRetainedCopyInfo? retainedInfo = await ref.read(
      srsRetainedCopyProvider.future,
    );
    if (!mounted) return;
    final SrsRetainedCopyState? retained = retainedInfo?.state;
    final _DeckDeleteMode? mode = await showFushiChoiceDialog<_DeckDeleteMode>(
      context: context,
      title: t.srs_deck_delete,
      message: t.srs_deck_delete_prompt(name: deck.fullName),
      icon: FushiIcons.delete,
      options: <FushiChoiceOption<_DeckDeleteMode>>[
        FushiChoiceOption<_DeckDeleteMode>(
          value: _DeckDeleteMode.moveCards,
          label: t.srs_deck_delete_move_cards,
          subtitle: t.srs_deck_delete_move_cards_hint,
          icon: FushiIcons.moveFile,
        ),
        FushiChoiceOption<_DeckDeleteMode>(
          value: _DeckDeleteMode.deleteCards,
          label: t.srs_deck_delete_with_cards,
          subtitle: t.srs_deck_delete_with_cards_hint,
          icon: FushiIcons.deleteSweep,
        ),
        // 同步 v2：彻底清除是一条 Purge 操作，各设备收到后一起清（设计 §10.2），任何时候都能选。
        FushiChoiceOption<_DeckDeleteMode>(
          value: _DeckDeleteMode.purge,
          label: t.srs_deck_delete_purge,
          subtitle: srsPurgeOptionHint(retained),
          icon: FushiIcons.delete,
        ),
      ],
    );
    if (mode == null || !mounted) return;
    final SrsPurgeRetainedChoice? retainedChoice = mode == _DeckDeleteMode.purge
        ? await askSrsPurgeRetainedCopy(context, retained)
        : SrsPurgeRetainedChoice.keep;
    if (retainedChoice == null || !mounted) return;
    SrsPurgeKept? purgeKept;
    if (mode == _DeckDeleteMode.purge) {
      purgeKept = await askSrsPurgeKept(context, before);
      if (purgeKept == null || !mounted) return;
    }
    // 从根容器取（上面的 [container]）：删除途中本页可能被销毁（复习 tab 不常驻），之后不能再碰 ref（BUG-6315）。
    final SrsDeckDeleteController deleter = container.read(
      srsDeckDeleteControllerProvider,
    );
    final SrsDbStore? store = await container.read(srsStoreProvider.future);
    if (store == null) return;
    final Directory? mediaRoot = purgeKept != null
        ? (await container.read(srsMediaStoreProvider.future))?.root
        : null;
    // 删除按块进行（BUG-3543）：行里显示进度、不可点，界面其余部分照常可用。删除由 app 级
    // 控制器跑完并让列表重读，与本页在不在无关。
    final int keptLibraries = await deleter.delete(
      store,
      deck.deck.id,
      deleteCards: mode != _DeckDeleteMode.moveCards,
      purge: purgeKept,
      mediaRoot: mediaRoot,
    );
    noteSrsPurgeKept(keptLibraries);
    if (await settleSrsPurgeRetainedCopy(
      retainedChoice,
      retainedBackend,
      retainedInfo?.dir,
    )) {
      container.invalidate(srsRetainedCopyProvider);
    }
  }

  /// 收起 / 展开子牌组：写进牌组本身（Anki deck collapsed），随同步到其它设备。
  ///
  /// 经 [SrsStoreChangeFeed.quietly]（`push: false`）写：收起 / 展开只是界面状态，列表这一行已经按本地覆盖画好了（见
  /// [_DeckListState._pending]），为它把全部牌组的计数重数一遍、或单为它推一轮同步都不值（下一次别的写入 / 定时
  /// 同步会带上它）。返回写完时 store 的修订号，列表据此判断之后重读回来的数据是否已包含这次写入；store 不可用时
  /// 返回 null。
  Future<int?> _setCollapsed(SrsDeckSummary deck, bool collapsed) async {
    final SrsDbStore? store = await readSrsStore(ref);
    if (store == null) return null;
    await ref
        .read(srsStoreChangeFeedProvider.notifier)
        .quietly(
          () => store.setDeckCollapsed(deck.deck.id, collapsed),
          push: false,
        );
    return store.revision;
  }

  void _onDeckAction(SrsDeckSummary deck, _DeckAction action) {
    switch (action) {
      case _DeckAction.details:
        // 行菜单「牌组详情」在 [_showDeckMenu] 里直接交给行的 onOpen，到不了这里。
        break;
      case _DeckAction.customStudy:
        srsRunLogged('SrsDeckList.customStudy', () => _customStudy(deck));
      case _DeckAction.browse:
        srsRunLogged(
          'SrsDeckList.browseDeck',
          () => _openBrowse(query: srsDeckQuery(deck.fullName)),
        );
      case _DeckAction.addChild:
        srsRunLogged(
          'SrsDeckList.addChild',
          () => _createDeck(parentId: deck.deck.id),
        );
      case _DeckAction.rename:
        srsRunLogged('SrsDeckList.rename', () => _rename(deck));
      case _DeckAction.move:
        srsRunLogged('SrsDeckList.move', () => _pickMoveTarget(deck));
      case _DeckAction.moveUp:
        srsRunLogged('SrsDeckList.moveUp', () => _shift(deck, -1));
      case _DeckAction.moveDown:
        srsRunLogged('SrsDeckList.moveDown', () => _shift(deck, 1));
      case _DeckAction.settings:
        srsRunLogged(
          'SrsDeckList.settings',
          () => _push<void>((_) => SrsDeckSettingsPage(deckId: deck.deck.id)),
        );
      case _DeckAction.fillWordAudio:
        srsRunLogged(
          'SrsDeckList.fillWordAudio',
          () => openSrsWordAudioBackfill(context, ref, deckId: deck.deck.id),
        );
      case _DeckAction.export:
        srsRunLogged(
          'SrsDeckList.exportDeck',
          () => openSrsExport(context, ref, deckId: deck.deck.id),
        );
      case _DeckAction.delete:
        srsRunLogged('SrsDeckList.delete', () => _delete(deck));
    }
  }

  /// 「导入」：三种来源一个入口（以前「导入」「从 Anki 迁移」「从制卡历史导入」分散在
  /// 顶栏与 ⋯ 里，看不出区别）。
  Future<void> _openImport() async {
    final _ImportSource? source = await showFushiChoiceDialog<_ImportSource>(
      context: context,
      title: t.srs_import,
      icon: FushiIcons.importFile,
      options: <FushiChoiceOption<_ImportSource>>[
        FushiChoiceOption<_ImportSource>(
          value: _ImportSource.anki,
          label: t.srs_anki_migrate,
          subtitle: t.srs_anki_migrate_hint,
          icon: FushiIcons.moveFile,
        ),
        FushiChoiceOption<_ImportSource>(
          value: _ImportSource.file,
          label: t.srs_import_file,
          subtitle: t.srs_import_file_hint,
          icon: FushiIcons.importFile,
        ),
        FushiChoiceOption<_ImportSource>(
          value: _ImportSource.starter,
          label: t.srs_starter_title,
          subtitle: t.srs_starter_hint,
          icon: FushiIcons.cloudDownload,
        ),
        FushiChoiceOption<_ImportSource>(
          value: _ImportSource.minedHistory,
          label: t.srs_history_import,
          subtitle: t.srs_history_import_hint,
          icon: FushiIcons.history,
        ),
      ],
    );
    if (source == null || !mounted) return;
    switch (source) {
      case _ImportSource.anki:
        await _push<void>(
          (_) => SrsAnkiMigrationPage(onMigrated: _offerLegacyLapisMigration),
        );
      case _ImportSource.file:
        await openSrsImport(context, ref);
      case _ImportSource.starter:
        await openSrsStarterPacks(context, ref);
      case _ImportSource.minedHistory:
        await openSrsMinedHistoryImport(context, ref);
    }
  }

  Future<void> _syncNow() async {
    // 「立即同步」顺手重新找一遍已配对设备、刷新它们的牌组计数。
    srsRunLogged('SrsPairedHosts.probe', _paired.probe);
    if (!await _confirmFirstSync(sync: false) || !mounted) return;
    await openSrsSyncNow(
      ref.read(srsAppRuntimeProvider)?.syncNow,
      onNoChannel: () async {
        if (!mounted) return;
        await showSrsSyncSetupDialog(
          context,
          ref.read(appProvider).moduleVisibility,
        );
      },
    );
  }

  /// 牌组拖放 / 「移动到… / 上移 / 下移」落地：拒绝时说明原因，成功后列表重读。
  Future<void> _placeDeck(
    SrsDeckSummary deck,
    String? parentId, {
    String? beforeId,
  }) async {
    final SrsDbStore? store = await readSrsStore(ref);
    if (store == null) return;
    final SrsDeckMoveResult result = await store.placeDeck(
      deck.deck.id,
      parentId: parentId,
      beforeId: beforeId,
    );
    switch (result) {
      case SrsDeckMoveResult.moved:
      case SrsDeckMoveResult.unchanged || SrsDeckMoveResult.missing:
        break;
      case SrsDeckMoveResult.intoOwnSubtree:
        FushiToast.show(
          msg: t.srs_deck_move_into_own_subdeck,
          severity: ToastSeverity.warning,
        );
      case SrsDeckMoveResult.nameTaken:
        FushiToast.show(
          msg: t.srs_deck_move_name_taken,
          severity: ToastSeverity.warning,
        );
    }
  }

  /// 行菜单「移动到…」：键盘 / 手柄 / 触摸（长按是菜单、触摸不拖）也能挪牌组。
  /// 目标里不列它自己和它的子孙。
  Future<void> _pickMoveTarget(SrsDeckSummary deck) async {
    final SrsDeckListData? data = ref.read(srsDeckListProvider).valueOrNull;
    if (data == null) return;
    final Set<String> subtree = srsDeckSubtreeIds(data.decks, deck.deck.id);
    const String topLevel = '';
    final String? picked = await showFushiChoiceDialog<String>(
      context: context,
      title: t.srs_deck_move,
      icon: FushiIcons.moveFile,
      selected: deck.parentId ?? topLevel,
      options: <FushiChoiceOption<String>>[
        FushiChoiceOption<String>(
          value: topLevel,
          label: t.srs_deck_move_top_level,
        ),
        for (final SrsDeckSummary d in data.decks)
          if (!subtree.contains(d.deck.id))
            FushiChoiceOption<String>(value: d.deck.id, label: d.fullName),
      ],
    );
    if (picked == null || !mounted) return;
    await _placeDeck(deck, picked == topLevel ? null : picked);
  }

  /// 「上移 / 下移」：在同级里挪一位（[delta] = -1 / +1）。
  Future<void> _shift(SrsDeckSummary deck, int delta) async {
    final SrsDeckListData? data = ref.read(srsDeckListProvider).valueOrNull;
    if (data == null) return;
    final List<SrsDeckSummary> level = _siblingsOf(data.decks, deck);
    final int i = level.indexWhere(
      (SrsDeckSummary d) => d.deck.id == deck.deck.id,
    );
    final int to = i + delta;
    if (i < 0 || to < 0 || to >= level.length) return;
    // 上移 = 排到前一个前面；下移 = 排到后一个的后面（即再后一个前面，没有就排最后）。
    final String? beforeId = delta < 0
        ? level[to].deck.id
        : (to + 1 < level.length ? level[to + 1].deck.id : null);
    await _placeDeck(deck, deck.parentId, beforeId: beforeId);
  }

  /// 低优先级动作（MD3 顶栏的 [FushiFloatingTopBar.overflow]：宽度够平铺、不够收进「⋯」；
  /// Apple 导航栏由 [FushiPageHeader] 自己收）。
  List<FushiToolbarItem> _secondaryItems() => <FushiToolbarItem>[
    FushiToolbarItem(
      key: const ValueKey<String>('srs_sync_now'),
      icon: FushiIcons.sync,
      label: t.srs_sync_now,
      onPressed: () => srsRunLogged('SrsDeckList.syncNow', _syncNow),
    ),
    FushiToolbarItem(
      key: const ValueKey<String>('srs_export_apkg'),
      icon: FushiIcons.upload,
      label: t.srs_export_action,
      onPressed: () =>
          srsRunLogged('SrsDeckList.export', () => openSrsExport(context, ref)),
    ),
    FushiToolbarItem(
      key: const ValueKey<String>('srs_note_types'),
      icon: FushiIcons.ankiCard,
      label: t.srs_note_types_title,
      onPressed: () => srsRunLogged('SrsDeckList.noteTypes', _openNoteTypes),
    ),
    FushiToolbarItem(
      key: const ValueKey<String>('srs_trash'),
      icon: FushiIcons.delete,
      label: t.srs_trash_title,
      onPressed: () => srsRunLogged('SrsDeckList.trash', _openTrash),
    ),
    // 媒体的只读盘点（未引用 / 缺失 / 占用空间）。
    FushiToolbarItem(
      key: const ValueKey<String>('srs_media_check'),
      icon: FushiIcons.imageSearch,
      label: t.srs_media_check_title,
      onPressed: () => srsRunLogged('SrsDeckList.mediaCheck', _openMediaCheck),
    ),
    // 复习历史捐赠：状态、更新捐赠、撤回（横幅关掉后也从这里进）。
    if (srsDonationAvailable)
      FushiToolbarItem(
        key: const ValueKey<String>('srs_donation'),
        icon: FushiIcons.favorite,
        label: t.srs_donation_title,
        onPressed: () => srsRunLogged(
          'SrsDeckList.donation',
          () => openSrsDonationPage(context),
        ),
      ),
    FushiToolbarItem(
      key: const ValueKey<String>('srs_timeline'),
      icon: FushiIcons.history,
      label: t.srs_timeline_title,
      onPressed: () => srsRunLogged(
        'SrsDeckList.history',
        () => _push<void>((_) => const SrsHistoryPage()),
      ),
    ),
  ];

  /// 首页捐赠横幅；不该出时为 null（不占横幅列表的位置与间距）。
  Widget? _donationBanner(_SrsHomeInputs inputs) {
    final SrsDonationPromptKind? kind = inputs.donation;
    return kind == null
        ? null
        : FushiInputMemo(
            key: const ValueKey<String>('srs-donation-memo'),
            inputs: <Object?>[kind, inputs.stats?.totalReviews ?? 0],
            builder: (BuildContext context) => SrsDonationBanner(
              kind: kind,
              totalReviews: inputs.stats?.totalReviews ?? 0,
            ),
          );
  }

  /// 横幅列表 [banners]（两套设计系统各自建好的）只在它们画到的数据或主题变了时换；每次写库都重算的计数没变就
  /// 不重画。
  List<Widget> _memoBanners(
    BuildContext context,
    _SrsHomeInputs inputs,
    SrsDeckListData list,
    List<Widget> banners,
  ) => <Widget>[
    for (final Widget banner in banners)
      FushiInputMemo(
        key: ValueKey<Key?>(banner.key),
        inputs: <Object?>[
          Theme.of(context),
          list.store,
          list.totalCards == 0,
          inputs.lapisPending,
          inputs.joinProvisional,
          inputs.legacyLimitUnitDecks,
        ],
        builder: (BuildContext _) => banner,
      ),
  ];

  /// 手机：当前打开的牌组详情页（逐层进入，面包屑 / 返回键回上一层）；null = 首页根层。
  String? _focusId;

  /// 宽屏：右栏详情显示的牌组；null = 默认（第一个还有活的顶层牌组）。
  String? _selectedId;

  void _setFocus(String? id) {
    if (_focusId == id) return;
    setState(() => _focusId = id);
  }

  void _select(String id) {
    if (_selectedId == id) return;
    setState(() => _selectedId = id);
  }

  SrsDeckSummary? _deckById(SrsDeckListData? data, String? id) {
    if (data == null || id == null) return null;
    for (final SrsDeckSummary d in data.decks) {
      if (d.deck.id == id) return d;
    }
    return null;
  }

  /// 返回键 / 顶栏返回：详情页回上一层；在根层时交给路由。
  void _back() {
    final SrsDeckSummary? focus = _deckById(_shownList, _focusId);
    if (focus != null) _setFocus(focus.parentId);
  }

  /// 牌组列表刷新后，丢掉已不存在牌组的 id（被删 / 被合并），
  /// 让焦点与选中态和数据同步，而不是留着悬空 id 靠 [_deckById] 兜底。
  ///
  /// 在 build 里按当次数据判断，不靠「列表变了」的通知：页面藏着时不订阅，期间的变化没有通知。
  void _dropStaleIds(SrsDeckListData? data) {
    if (data == null) return;
    if (_focusId != null && _deckById(data, _focusId) == null) _focusId = null;
    if (_selectedId != null && _deckById(data, _selectedId) == null) {
      _selectedId = null;
    }
  }

  /// 每个来源只在自己的**结果**变了时才叫醒页面：复习库每写一次，下面各项都重读一遍，不挑结果
  /// 的话每项「开始重读 / 读完」各重建一次整页（记一条笔记十几次），多数项的结果根本没变。
  _SrsHomeInputs _watchInputs() => (
    data: ref.watch(
      srsDeckListProvider.select(
        // 重读期间照旧显示上一份，「正在重读」不算变化。
        (AsyncValue<SrsDeckListData?> v) => v.hasValue && !v.hasError
            ? AsyncData<SrsDeckListData?>(v.valueOrNull)
            : v,
      ),
    ),
    conflicts: ref.watch(
      srsConflictCountProvider.select(
        (AsyncValue<int> v) => v.valueOrNull ?? 0,
      ),
    ),
    libraries: ref.watch(
      srsLibrariesProvider.select(
        (AsyncValue<SrsLibraries?> v) => v.valueOrNull,
      ),
    ),
    stats: ref.watch(
      srsHomeStatsProvider.select(
        (AsyncValue<SrsHomeStats?> v) => v.valueOrNull,
      ),
    ),
    donation: ref.watch(srsDonationPromptProvider),
    scrubError: ref.watch(srsScrubStateProvider.select(srsScrubErrorOf)),
    lapisPending: ref.watch(
      srsLegacyLapisPendingProvider.select(
        (AsyncValue<int> v) => v.valueOrNull ?? 0,
      ),
    ),
    joinProvisional: ref.watch(
      srsCollectionBindingProvider.select(
        (AsyncValue<SrsCollectionBinding?> v) =>
            v.valueOrNull?.state == SrsCollectionBindingState.provisional,
      ),
    ),
    legacyLimitUnitDecks: ref.watch(
      srsLimitUnitLegacyCountProvider.select(
        (AsyncValue<int> v) => v.valueOrNull ?? 0,
      ),
    ),
  );

  /// 最近一次在屏上时构建的首页，与它用的数据。
  Widget? _onScreenHome;
  _SrsHomeInputs? _onScreenInputs;

  /// 画面上的那份牌组列表。各块按输入沿用上次的子树（[FushiInputMemo]），动作要数据时从这里取，不捕获建块时那份。
  SrsDeckListData? get _shownList => _onScreenInputs?.data.valueOrNull;

  /// 页头大字（两套设计系统同一格）：画到的东西没变就是同一个实例。
  final FushiWidgetMemo<FushiStaticMasthead> _masthead =
      FushiWidgetMemo<FushiStaticMasthead>();

  /// 页头「开始复习」：第一个还有活的顶层牌组。
  void _startReview() {
    final SrsDeckSummary? go = _shownList?.firstRootWithWork;
    if (go != null) {
      srsRunLogged('SrsDeckList.review', () => _openReview(go));
    }
  }

  /// 页面自己的状态（选中 / 焦点 / 已配对主机）变过，[_onScreenHome] 要重建。
  bool _homeDirty = true;

  /// 本页在不在屏上（[TickerMode]）。
  bool _onScreen = true;

  @override
  void setState(VoidCallback fn) {
    _homeDirty = true;
    super.setState(fn);
  }

  @override
  void reassemble() {
    _masthead.clear();
    _homeDirty = true;
    super.reassemble();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool onScreen = TickerMode.valuesOf(context).enabled;
    // 不是显隐变了，就是别的依赖（主题等）变了。
    if (onScreen == _onScreen) _homeDirty = true;
    _onScreen = onScreen;
  }

  /// 看不见时（保活 tab 藏着、上面盖着复习页等整页路由；都会关掉 [TickerMode]）原样留着上次的
  /// 画面、不订阅任何数据：Riverpod 在 build 后退订没再 watch 的来源，之后每次写库都不再替它重读
  /// 十几条查询、重建整页。回到屏上时 [TickerMode] 变化触发 build，重新订阅，期间变过的来源重读一次。
  /// 数据与状态都没变过就还是原来那份画面，切走切回不重建。弹窗、菜单不关下层的 [TickerMode]，
  /// 照常刷新。
  @override
  Widget build(BuildContext context) {
    final Widget? last = _onScreenHome;
    if (last != null && !_onScreen) return last;
    final _SrsHomeInputs inputs = _watchInputs();
    if (last != null && !_homeDirty && inputs == _onScreenInputs) return last;
    _homeDirty = false;
    _onScreenInputs = inputs;
    return _onScreenHome = _buildHome(context, inputs);
  }

  Widget _buildHome(BuildContext context, _SrsHomeInputs inputs) {
    _dropStaleIds(inputs.data.valueOrNull);
    // 设计系统先分派（2026-11-24 用户拍板 Cupertino 方案 A）：Apple 走 srs/apple/ 的独立
    // 布局，业务动作仍是本 State 这一份（[_AppleSrsHome] 直接调）。
    return FushiSkinSwitch(
      apple: (BuildContext context) => _buildAppleHome(context, inputs),
      material: (BuildContext context) => _buildMaterialHome(context, inputs),
    );
  }

  Widget _buildMaterialHome(BuildContext context, _SrsHomeInputs inputs) {
    final AsyncValue<SrsDeckListData?> data = inputs.data;
    final int conflicts = inputs.conflicts;
    final SrsDeckListData? list = data.valueOrNull;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 宽屏双栏时详情在右栏，没有「进入牌组」这一层。
        final bool wide = constraints.maxWidth >= _kSrsHomeWideMin;
        final SrsDeckSummary? focus = wide ? null : _deckById(list, _focusId);
        final bool nested = focus != null;
        final String title = focus?.deck.name ?? t.nav_srs;
        // 重设计外壳（墨水屏除外，两套设计系统都换）：页头换成页头大字。
        final bool masthead = shellRedesignActive(context);
        // 宽屏的复习库切换排在页名旁；手机一行放不下，在正文最上面（见 [_buildBody]）。
        final SrsLibraries? libraries = wide ? inputs.libraries : null;
        // 保活 tab 藏着时不拦系统返回、也不在背后退层（[SectionPopScope]）。
        return SectionPopScope(
          intercepting: nested,
          onIntercept: _back,
          child: FushiPageScaffold(
            title: title,
            header: masthead
                ? _masthead.of(
                    <Object?>[
                      Theme.of(context),
                      fushiRouteImpliesBack(context),
                      title,
                      nested,
                      conflicts,
                      libraries,
                    ],
                    () => _buildMasthead(
                      context,
                      conflicts,
                      title: title,
                      nested: nested,
                      libraries: libraries,
                    ),
                  )
                : _buildTopBar(
                    context,
                    conflicts,
                    title: title,
                    nested: nested,
                  ),
            body: Builder(
              builder: (BuildContext context) => AnimatedSwitcher(
                duration: fushiMotionDuration(context, FushiMotion.short),
                switchInCurve: FushiMotion.enter,
                switchOutCurve: FushiMotion.exit,
                child: KeyedSubtree(
                  key: ValueKey<String>(
                    data.isLoading && !data.hasValue
                        ? 'loading'
                        : data.hasError
                        ? 'error'
                        : 'list',
                  ),
                  // 后台导入任务增减（任务条在列表最前，见 [_srsDeckBanners]）与删牌组
                  // 开始 / 结束时重建。
                  child: ListenableBuilder(
                    listenable: Listenable.merge(<Listenable>[
                      ref.read(srsImportControllerProvider),
                      ref.read(srsDeckDeleteControllerProvider),
                    ]),
                    builder: (BuildContext context, Widget? _) =>
                        _buildBody(context, inputs, wide: wide, focus: focus),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 高频动作（顶栏平铺，放不下按优先级收进「⋯」）。
  List<FushiToolbarItem> _primaryItems(int conflicts) => <FushiToolbarItem>[
    FushiToolbarItem(
      key: const ValueKey<String>('srs_add_note'),
      icon: FushiIcons.add,
      label: t.srs_note_add,
      onPressed: () => srsRunLogged('SrsDeckList.addNote', _addNote),
    ),
    FushiToolbarItem(
      key: const ValueKey<String>('srs_browse'),
      icon: FushiIcons.search,
      label: t.srs_browse_title,
      onPressed: () => srsRunLogged('SrsDeckList.browse', _openBrowse),
    ),
    FushiToolbarItem(
      key: const ValueKey<String>('srs_new_deck'),
      icon: FushiIcons.libraryAdd,
      label: t.srs_deck_new,
      onPressed: () => srsRunLogged('SrsDeckList.newDeck', _createDeck),
    ),
    FushiToolbarItem(
      key: const ValueKey<String>('srs_import'),
      icon: FushiIcons.importFile,
      label: t.srs_import,
      onPressed: () => srsRunLogged('SrsDeckList.import', _openImport),
    ),
    FushiToolbarItem(
      key: const ValueKey<String>('srs_conflicts'),
      icon: conflicts > 0 ? FushiIcons.syncProblem : FushiIcons.cloudSync,
      label: conflicts > 0
          ? t.srs_conflicts_title_count(n: conflicts)
          : t.srs_conflicts_title,
      // 有冲突时以选中态底色充当角标，一眼可见。
      selected: conflicts > 0,
      onPressed: () => srsRunLogged('SrsDeckList.conflicts', _openConflicts),
    ),
  ];

  Widget _buildTopBar(
    BuildContext context,
    int conflicts, {
    required String title,
    required bool nested,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page,
        tokens.spacing.gap,
        tokens.spacing.page,
        tokens.spacing.gap,
      ),
      child: FushiFloatingTopBar(
        title: title,
        leading: <FushiToolbarItem>[
          if (nested)
            fushiBackToolbarItem(
              context,
              key: const ValueKey<String>('srs_home_back'),
              onPressed: _back,
            )
          else
            ...fushiRouteBackLeading(context),
        ],
        actions: <List<FushiToolbarItem>>[_primaryItems(conflicts)],
        overflow: _secondaryItems(),
      ),
    );
  }

  /// 重设计外壳的页头大字：页名（进了牌组详情就是牌组名），宽屏旁边是复习库切换；右侧动作组 = 原顶栏的全部动作
  /// （高频在前，放不下按列表倒序收进「⋯」）。「开始复习」在今天剩余那张卡里、挨着张数（用户 2026-12-25）。
  /// 进了牌组详情（手机）/ 被单独推出来时前导是返回键。
  FushiStaticMasthead _buildMasthead(
    BuildContext context,
    int conflicts, {
    required String title,
    required bool nested,
    required SrsLibraries? libraries,
  }) {
    return FushiStaticMasthead(
      key: const ValueKey<String>('srs_home_masthead'),
      title: title,
      leading: nested
          ? FushiRouteBackButton(
              key: const ValueKey<String>('srs_home_back'),
              onPressed: _back,
            )
          : fushiRouteImpliesBack(context)
          ? const FushiRouteBackButton()
          : null,
      actions: _buildAppleActions(conflicts),
      tabs: libraries != null && libraries.switchable
          ? _librarySwitcher(libraries, inline: true)
          : null,
    );
  }

  Widget _librarySwitcher(SrsLibraries libraries, {bool inline = false}) =>
      SrsLibrarySwitcher(
        key: const ValueKey<String>('srs-library-switcher'),
        libraries: libraries,
        inline: inline,
        onChoiceChanged: (String? choice) =>
            ref.read(srsLibraryChoiceProvider.notifier).state = choice,
      );

  List<Widget> _buildAppleActions(int conflicts) => <Widget>[
    for (final FushiToolbarItem item in <FushiToolbarItem>[
      ..._primaryItems(conflicts),
      ..._secondaryItems(),
    ])
      FushiIconButton(
        key: item.key,
        icon: item.icon,
        tooltip: item.label,
        badge:
            item.key == const ValueKey<String>('srs_conflicts') &&
            conflicts > 0,
        onTap: item.onPressed,
      ),
  ];

  Widget _buildBody(
    BuildContext context,
    _SrsHomeInputs inputs, {
    required bool wide,
    required SrsDeckSummary? focus,
  }) {
    final AsyncValue<SrsDeckListData?> data = inputs.data;
    if (data.hasError && !data.hasValue) {
      return SrsLoadErrorView(
        error: data.error,
        retryKey: const ValueKey<String>('srs-load-retry'),
        onRetry: () => ref.invalidate(srsStoreProvider),
      );
    }
    final SrsDeckListData? list = data.valueOrNull;
    if (list == null && data.hasValue) {
      // 读完了但没有库（复习模块关着 / 库不可用）：明说，不当成「还在读」一直转圈。
      return SafeArea(
        bottom: false,
        child: Center(
          child: FushiPlaceholderMessage(
            key: const ValueKey<String>('srs-deck-list-unavailable'),
            icon: FushiIcons.error,
            tone: FushiPlaceholderTone.error,
            message: t.srs_sync_store_unavailable,
            action: FushiFilledButton.tonalIcon(
              key: const ValueKey<String>('srs-load-retry'),
              onPressed: () => ref.invalidate(srsStoreProvider),
              icon: const FushiIcon(FushiIcons.refresh),
              label: Text(t.retry),
            ),
          ),
        ),
      );
    }
    if (list == null) {
      return const SafeArea(bottom: false, child: FushiLoadingView());
    }
    final SrsDeckDeleteController deleter = ref.read(
      srsDeckDeleteControllerProvider,
    );
    // 删完、重读的列表里已经没有它之后才撤掉删除中状态（否则旧数据里的行会先「复原」一下
    // 再消失）。
    deleter.pruneDeleted(<String>[
      for (final SrsDeckSummary d in list.decks) d.deck.id,
    ]);
    final SrsLibraries? libraries = inputs.libraries;
    return _SrsHomeView(
      data: list,
      paired: _hasPaired ? _paired : null,
      wide: wide,
      focus: focus,
      selectedId: _selectedId ?? _focusId,
      stats: inputs.stats,
      deleting: deleter.deleting,
      banners: <Widget>[
        // 有独立复习库时顶部多一个库切换（组合阶段 4，设计 §4.1）；只有共享库时不出现、不占位。
        // 重设计外壳的宽屏放在页名旁（[_buildMasthead]）。
        if (libraries != null &&
            libraries.switchable &&
            !(wide && shellRedesignActive(context)))
          _librarySwitcher(libraries),
        // 彻底清除的字节层收尾出错（内核 `scrub_state`）：清除的原文还在磁盘上。下方间距由提示自己带（列表在它
        // 后面不插间距，见 [_DeckList]）：没出错时零高度、不占一条空白，出现 / 消失连同间距
        // 一起展开 / 收起。
        SrsScrubErrorNotice(
          error: inputs.scrubError,
          gapBelow: FushiDesignTokens.of(context).spacing.gap * 1.5,
        ),
        // 复习历史捐赠（资格够、没被「以后再说 / 不再提示」压住时）。
        ?_donationBanner(inputs),
        ..._memoBanners(
          context,
          inputs,
          list,
          _srsDeckBanners(
            context,
            data: list,
            showImportTasks: ref
                .read(srsImportControllerProvider)
                .tasks
                .isNotEmpty,
            lapisPending: inputs.lapisPending,
            joinProvisional: inputs.joinProvisional,
            onMigrateLapis: () => srsRunLogged(
              'SrsDeckList.lapisMigration',
              () => openSrsLegacyLapisMigrationPage(context),
            ),
            onDismissLapisReminder: () => srsRunLogged(
              'SrsDeckList.lapisReminderDismiss',
              () => dismissSrsLapisMigrationReminder(ref),
            ),
            onStarterPacks: () => srsRunLogged(
              'SrsDeckList.starterPacks',
              () => openSrsStarterPacks(context, ref),
            ),
            onAddFirst: () => srsRunLogged('SrsDeckList.addFirst', _addNote),
            legacyLimitUnitDecks: inputs.legacyLimitUnitDecks,
            onKeepLegacyLimitCards: () => srsRunLogged(
              'SrsDeckList.limitUnitKeepCards',
              () => _settleLegacyLimitUnit(list.store, SrsLimitUnit.cards),
            ),
            onAcceptLimitAnswers: () => srsRunLogged(
              'SrsDeckList.limitUnitAcceptAnswers',
              () => _settleLegacyLimitUnit(list.store, SrsLimitUnit.reviews),
            ),
          ),
        ),
      ],
      onFocus: _setFocus,
      onSelect: _select,
      onReview: (SrsDeckSummary d) =>
          srsRunLogged('SrsDeckList.review', () => _openReview(d)),
      onAction: _onDeckAction,
      onSetCollapsed: _setCollapsed,
      onPlace: (SrsDeckSummary deck, String? parentId, String? beforeId) =>
          srsRunLogged(
            'SrsDeckList.drop',
            () => _placeDeck(deck, parentId, beforeId: beforeId),
          ),
    );
  }
}

/// 任一祖先（在 [rootId] 以下）收起 → [d] 隐藏（Anki：收起时隐藏全部后代）。本机树与已配对设备的树共用。
bool _srsDeckHiddenByCollapse(
  SrsDeckSummary d,
  Map<String, SrsDeckSummary> byId, {
  required String? rootId,
  required bool Function(SrsDeckSummary deck) collapsed,
}) {
  String? p = d.parentId;
  int guard = 0;
  while (p != null && p != rootId && guard++ < 64) {
    final SrsDeckSummary? parent = byId[p];
    if (parent == null) return false;
    if (collapsed(parent)) return true;
    p = parent.parentId;
  }
  return false;
}

/// 顶层牌组的序号（徽章形状按它轮换）。
Map<String, int> _srsDeckRootIndex(List<SrsDeckSummary> decks) {
  final Map<String, int> rootIndex = <String, int>{};
  for (final SrsDeckSummary d in decks) {
    if (d.parentId == null) rootIndex[d.deck.id] = rootIndex.length;
  }
  return rootIndex;
}

/// 首页的牌组树：缩进、折叠、拖放改父级 / 排序、行菜单、删除进度。
///
/// [rootId] 非 null 时只画这个牌组的子孙（手机详情页的子牌组清单），层级从它的直接子牌组算起。
/// 树前后的 [header] / [footer]（今日计划、横幅、热力图…）与牌组行同在一个列表里滚动。
class _DeckList extends StatefulWidget {
  const _DeckList({
    super.key,
    required this.data,
    required this.deleting,
    required this.stats,
    required this.header,
    required this.footer,
    required this.padding,
    required this.onOpen,
    required this.onReview,
    required this.onAction,
    required this.onSetCollapsed,
    required this.onPlace,
    this.rootId,
    this.selectedId,
    this.arrange,
  });

  final SrsDeckListData data;

  /// 只画这个牌组的子孙；null = 整棵树。
  final String? rootId;

  /// 宽屏右栏正在显示的牌组：这一行高亮。
  final String? selectedId;

  /// 牌组表版式里把整张牌组表（一个 sliver；没有牌组时为 null）和别的卡排在一起（首页宽屏的两栏），返回排好的
  /// sliver；null = 牌组表单独占一段。
  final List<Widget> Function(BuildContext context, Widget? tree)? arrange;

  /// 首页统计（行内今日进度条）；还没读完时为 null。
  final SrsHomeStats? stats;

  /// 正在删的牌组（及其进度）；子牌组随父牌组一起显示删除中。
  final Map<String, ValueListenable<double?>> deleting;

  /// 树前 / 树后与牌组行一起滚动的块。
  final List<Widget> header;
  final List<Widget> footer;

  /// 列表内边距（左右边距同时给「移到顶层」落点用）。
  final EdgeInsets padding;

  /// 看详情：宽屏 = 选中，手机 = 进详情页。没活的行点行、行菜单「牌组详情」、点计数区走它。
  final void Function(SrsDeckSummary deck) onOpen;

  /// 直接复习：行尾播放按钮；有活的行点行 / Enter 也走它（拍板台 Zb_fKx6zWU 方案 a）。
  final void Function(SrsDeckSummary deck) onReview;
  final void Function(SrsDeckSummary deck, _DeckAction action) onAction;

  /// 拖放落地（见 [_DeckPlace]）。
  final _DeckPlace onPlace;

  /// 收起 / 展开一个牌组（写进牌组本身，随同步）。返回写完时 store 的修订号（null = 没写）。
  final Future<int?> Function(SrsDeckSummary deck, bool collapsed)
  onSetCollapsed;

  @override
  State<_DeckList> createState() => _DeckListState();
}

class _DeckListState extends State<_DeckList> {
  /// 本机点过、列表数据还没反映出来的折叠状态：先按它画，不等写库往返。收起 / 展开不触发列表
  /// 重读（见 `_SrsDeckListPageState._setCollapsed`），覆盖一直留到某次重读的数据确定包含了这次写入。
  final Map<String, bool> _pending = <String, bool>{};

  /// 每个牌组的折叠写入序号（连点时只认最后一次）。
  final Map<String, int> _toggleSeq = <String, int>{};

  /// 最后一次折叠写入完成时 store 的修订号：重读数据的修订号 ≥ 它就一定包含这次写入。
  final Map<String, int> _committedAt = <String, int>{};

  /// 正在拖的牌组（拖着子牌组时列表顶上出现「移到顶层」落点）。
  SrsDeckSummary? _dragging;

  // 牌组行按输入沿用上次的子树，回调与同级表经这里取当前的，不捕获建行时那份。
  List<SrsDeckSummary> _allDecks() => widget.data.decks;
  void _open(SrsDeckSummary deck) => widget.onOpen(deck);
  void _review(SrsDeckSummary deck) => widget.onReview(deck);
  void _action(SrsDeckSummary deck, _DeckAction action) =>
      widget.onAction(deck, action);
  void _place(SrsDeckSummary deck, String? parentId, String? beforeId) =>
      widget.onPlace(deck, parentId, beforeId);

  void _setDragging(SrsDeckSummary? deck) {
    if (!mounted || identical(_dragging, deck)) return;
    setState(() => _dragging = deck);
  }

  @override
  void didUpdateWidget(_DeckList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.data, widget.data)) return;
    if (!identical(oldWidget.data.store, widget.data.store)) {
      // 换了 profile / 重开了库：旧覆盖对新库无意义。
      _pending.clear();
      _committedAt.clear();
      return;
    }
    // 重读回来的数据已经反映了这次修改：撤掉本地覆盖。值相同可直接撤；值不同但数据是在写入
    // 完成之后读的（别的设备同步来了新值），也撤——以数据为准。
    for (final SrsDeckSummary d in widget.data.decks) {
      final String id = d.deck.id;
      final bool? pending = _pending[id];
      if (pending == null) continue;
      final int? at = _committedAt[id];
      if (pending == d.deck.collapsed ||
          (at != null && widget.data.revision >= at)) {
        _pending.remove(id);
        _committedAt.remove(id);
      }
    }
  }

  bool _collapsed(SrsDeckSummary d) => _pending[d.deck.id] ?? d.deck.collapsed;

  void _setCollapsed(SrsDeckSummary d, bool collapsed) {
    if (_collapsed(d) == collapsed) return;
    final String id = d.deck.id;
    final int seq = (_toggleSeq[id] ?? 0) + 1;
    _toggleSeq[id] = seq;
    _committedAt.remove(id);
    setState(() => _pending[id] = collapsed);
    srsRunLogged('SrsDeckList.collapse', () async {
      final int? at;
      try {
        at = await widget.onSetCollapsed(d, collapsed);
      } catch (_) {
        // 没写进去：撤掉覆盖，回到数据里的状态（失败由 srsRunLogged 留痕）。
        if (mounted && _toggleSeq[id] == seq) {
          setState(() => _pending.remove(id));
        }
        rethrow;
      }
      if (!mounted || _toggleSeq[id] != seq) return;
      if (at == null) {
        setState(() => _pending.remove(id));
      } else {
        _committedAt[id] = at;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final List<SrsDeckSummary> all = widget.data.decks;
    final Map<String, SrsDeckSummary> byId = <String, SrsDeckSummary>{
      for (final SrsDeckSummary d in all) d.deck.id: d,
    };
    final String? rootId = widget.rootId;
    final SrsDeckSummary? root = rootId == null ? null : byId[rootId];
    // 列表是先序：子孙紧跟在根后面连成一段。
    final List<SrsDeckSummary> decks = root == null
        ? all
        : () {
            final Set<String> subtree = srsDeckSubtreeIds(all, root.deck.id);
            return <SrsDeckSummary>[
              for (final SrsDeckSummary d in all)
                if (d.deck.id != root.deck.id && subtree.contains(d.deck.id)) d,
            ];
          }();
    final int baseDepth = root == null ? 0 : root.depth + 1;
    final Set<String> parents = <String>{
      for (final SrsDeckSummary d in decks)
        if (d.parentId != null) d.parentId!,
    };
    final List<bool> visible = <bool>[
      for (final SrsDeckSummary d in decks)
        !_srsDeckHiddenByCollapse(
          d,
          byId,
          rootId: rootId,
          collapsed: _collapsed,
        ),
    ];
    final int visibleCount = visible.where((bool v) => v).length;
    // 删除中的牌组连同它的子牌组一起显示删除中（子牌组随父牌组一并删除）。
    ValueListenable<double?>? deletingOf(SrsDeckSummary d) {
      String? id = d.deck.id;
      int guard = 0;
      while (id != null && guard++ < 64) {
        final ValueListenable<double?>? p = widget.deleting[id];
        if (p != null) return p;
        id = byId[id]?.parentId;
      }
      return null;
    }

    // 每个牌组（含子牌组）今天复习了几次：卡片直接所在牌组的次数，自叶向根累加（先序倒着走）。
    final SrsHomeStats? stats = widget.stats;
    final Map<String, int> doneToday = <String, int>{};
    if (stats != null) {
      for (final SrsDeckSummary d in all.reversed) {
        final int own =
            (stats.doneTodayByDeck[d.deck.id] ?? 0) +
            (doneToday[d.deck.id] ?? 0);
        doneToday[d.deck.id] = own;
        final String? p = d.parentId;
        if (p != null) doneToday[p] = (doneToday[p] ?? 0) + own;
      }
    }
    final Map<String, int> rootIndex = _srsDeckRootIndex(all);

    // 每个牌组的前 / 后一个同级（列表是先序，同级已排好）：拖到行下缘、上移 / 下移用。
    final Map<String, String> next = <String, String>{};
    final Set<String> hasPrev = <String>{};
    final Map<String?, String> lastOfLevel = <String?, String>{};
    for (final SrsDeckSummary d in all) {
      final String? prev = lastOfLevel[d.parentId];
      if (prev != null) {
        next[prev] = d.deck.id;
        hasPrev.add(d.deck.id);
      }
      lastOfLevel[d.parentId] = d.deck.id;
    }
    // 牌组表：整棵树是一张卡（见 srs_deck_table.dart）；墨水屏仍是一组分段卡。
    final _DeckTreeSkin skin = _DeckTreeSkin.of(context);
    final bool table = skin.arrangement(context) == _DeckTreeArrangement.table;
    Widget rowAt(int i, {required int index}) {
      final SrsDeckSummary d = decks[i];
      final String id = d.deck.id;
      final int? rootAt = rootIndex[id];
      final bool shown = visible[i];
      final int depth = d.depth - baseDepth;
      final RoundedPolygon? badge = rootAt == null
          ? null
          : _srsDeckBadgeShape(rootAt);
      final int? done = stats == null ? null : doneToday[id] ?? 0;
      final bool selected = id == widget.selectedId;
      final ValueListenable<double?>? deleting = deletingOf(d);
      final bool isDefault = id == widget.data.store.defaultDeckId;
      final bool hasTree = parents.isNotEmpty;
      final bool hasChildren = parents.contains(id);
      final bool collapsed = _collapsed(d);
      final bool canMoveUp = hasPrev.contains(id);
      final String? nextSibling = next[id];
      return FushiInputMemo(
        key: ValueKey<String>('srs-row-$id'),
        inputs: <Object?>[
          d,
          index,
          visibleCount,
          shown,
          depth,
          badge,
          done,
          selected,
          deleting,
          isDefault,
          hasTree,
          hasChildren,
          collapsed,
          canMoveUp,
          nextSibling,
          table,
        ],
        builder: (BuildContext context) => FushiTreeReveal(
          key: ValueKey<String>('srs-deck-$id'),
          visible: shown,
          child: _DeckDragShell(
            key: ValueKey<String>('srs-drag-$id'),
            deck: d,
            decks: _allDecks,
            enabled: deleting == null,
            onDragStarted: () => _setDragging(d),
            onDragEnded: () => _setDragging(null),
            onPlace: _place,
            nextSiblingId: nextSibling,
            child: _DeckRow(
              deck: d,
              depth: depth,
              badge: badge,
              doneToday: done,
              selected: selected,
              deleting: deleting,
              index: index,
              count: visibleCount,
              isDefault: isDefault,
              hasTree: hasTree,
              hasChildren: hasChildren,
              collapsed: collapsed,
              onSetCollapsed: (bool c) => _setCollapsed(d, c),
              onOpen: _open,
              onReview: _review,
              onAction: _action,
              canMoveUp: canMoveUp,
              canMoveDown: nextSibling != null,
              table: table,
            ),
          ),
        ),
      );
    }

    final EdgeInsets padding = widget.padding;
    final double blockGap = skin.blockGap(context);
    // 自己带下方间距的横幅（[SrsScrubErrorNotice]：没出错时零高度，间距随它一起收起）后面不再留间距。
    double gapAfter(Widget block) =>
        block is SrsScrubErrorNotice ? 0 : blockGap;
    final Widget list = table
        ? _tableView(
            context,
            padding: padding,
            blockGap: blockGap,
            gapAfter: gapAfter,
            tree: decks.isEmpty
                ? null
                : _SrsDeckTableSliver(
                    key: const ValueKey<String>('srs-home-decks'),
                    title: root == null
                        ? t.srs_home_decks_header
                        : t.srs_home_subdecks_header,
                    rowIds: <String>[
                      for (final SrsDeckSummary d in decks) d.deck.id,
                    ],
                    rowBuilder: (int i) => rowAt(i, index: i),
                    // 排在别的卡中间时它是第二张（今天剩余之后）。
                    entranceIndex: widget.arrange == null
                        ? widget.header.length
                        : 1,
                  ),
          )
        : _segmentsView(
            padding: padding,
            gapAfter: gapAfter,
            rows: () {
              int shown = 0;
              return <Widget>[
                // 分段卡的圆角按「可见行」里的位置算；隐藏行收成 0 高，位置无所谓。
                for (int i = 0; i < decks.length; i++)
                  rowAt(i, index: visible[i] ? shown++ : shown),
              ];
            }(),
          );
    return Stack(
      children: <Widget>[
        FushiEntranceScope(child: list),
        // 「移到顶层」落点浮在列表顶上（列表滚到哪都够得着），只在拖着子牌组时出现。
        Positioned(
          top: padding.top,
          left: padding.left,
          right: padding.right,
          child: AnimatedSwitcher(
            duration: fushiMotionDuration(context, FushiMotion.short),
            switchInCurve: FushiMotion.enter,
            switchOutCurve: FushiMotion.exit,
            child: _dragging?.parentId == null
                ? const SizedBox.shrink()
                : skin.topLevelDropZone(widget.onPlace),
          ),
        ),
      ],
    );
  }

  /// 牌组表版式：横幅 → 牌组表（或 [_DeckList.arrange] 排好的几张卡）→ 树后的块，一条滚动。牌组表的行与树后的块
  /// 都只建视口附近的。
  Widget _tableView(
    BuildContext context, {
    required EdgeInsets padding,
    required double blockGap,
    required double Function(Widget block) gapAfter,
    required Widget? tree,
  }) {
    final List<Widget> header = widget.header;
    final List<Widget> footer = widget.footer;
    final List<Widget> body =
        widget.arrange?.call(context, tree) ?? <Widget>[?tree];
    return CustomScrollView(
      slivers: <Widget>[
        SliverPadding(
          padding: padding,
          sliver: SliverMainAxisGroup(
            slivers: <Widget>[
              SliverList.builder(
                itemCount: header.length,
                itemBuilder: (BuildContext context, int i) {
                  final bool last =
                      i == header.length - 1 && body.isEmpty && footer.isEmpty;
                  return Padding(
                    padding: EdgeInsets.only(
                      bottom: last ? 0 : gapAfter(header[i]),
                    ),
                    child: FushiStaggeredEntrance(index: i, child: header[i]),
                  );
                },
              ),
              ...body,
              SliverList.builder(
                itemCount: footer.length,
                itemBuilder: (BuildContext context, int i) => Padding(
                  padding: EdgeInsets.only(
                    top: i == 0 && body.isEmpty ? 0 : blockGap,
                  ),
                  child: FushiStaggeredEntrance(
                    index: header.length + 1 + i,
                    child: footer[i],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 分段卡（墨水屏）/ 分组行（Apple）版式：每行各占列表一项，行间由 FushiGroupedListItem 自己画缝。
  Widget _segmentsView({
    required EdgeInsets padding,
    required double Function(Widget block) gapAfter,
    required List<Widget> rows,
  }) {
    final int first = widget.header.length;
    final List<Widget> items = <Widget>[
      ...widget.header,
      ...rows,
      ...widget.footer,
    ];
    return ListView.separated(
      padding: padding,
      itemCount: items.length,
      // 同一组里的行不留缝，其余块之间留卡片间距。
      separatorBuilder: (BuildContext context, int index) => SizedBox(
        height: index >= first && index < first + rows.length - 1
            ? 0
            : gapAfter(items[index]),
      ),
      itemBuilder: (BuildContext context, int index) =>
          FushiStaggeredEntrance(index: index, child: items[index]),
    );
  }
}

/// 牌组行（方案 D）：行首层级细竖线 + 展开 / 收起箭头 + 顶层牌组的 M3E 形状徽章（首字）；
/// 名字下一条进度条（今天的完成度）；行尾三个计数 + tonal 播放按钮（直接复习）。
///
/// 两种外壳：[table] = 牌组表里的一行（名字在最前、箭头跟在名字后面、计数按列，见 srs_deck_table.dart）；
/// 否则是分段卡行（墨水屏）。
/// 本机牌组树与「已配对设备」分区用的都是这一个行组件、同一套外壳判据。
///
/// 点行（键盘 Enter 同）：今天有活 = 直接复习（[onReview]，与行尾播放钮同一入口），没活 =
/// [onOpen]（宽屏选中、手机进详情页）——用户想开始复习时总点到行本身（拍板台 Zb_fKx6zWU
/// 方案 a）。看详情：右键 / 菜单键 / Shift+F10 / 长按弹出的牌组菜单第一项「牌组详情」，
/// 或点行尾计数区（有活的行点行是复习，计数区是一下点到详情的入口）。
class _DeckRow extends StatelessWidget {
  const _DeckRow({
    required this.deck,
    required this.depth,
    required this.badge,
    required this.doneToday,
    required this.selected,
    required this.deleting,
    required this.index,
    required this.count,
    required this.isDefault,
    required this.hasTree,
    required this.hasChildren,
    required this.collapsed,
    required this.onSetCollapsed,
    required this.onOpen,
    required this.onReview,
    required this.onAction,
    required this.canMoveUp,
    required this.canMoveDown,
    this.remote = false,
    this.table = false,
  });

  final SrsDeckSummary deck;

  /// 牌组表里的一行；false = 分段卡行。
  final bool table;

  /// 已配对设备上的牌组（首页「已配对设备」分区）：菜单只有远程可做的几项（见 [_deckMenuItems]）。
  final bool remote;

  /// 在这棵树里的层级（手机详情页的子牌组清单从 0 算起）。
  final int depth;

  /// 顶层牌组的徽章形状；子牌组为 null（不画徽章，层级靠缩进）。
  final RoundedPolygon? badge;

  /// 这个牌组（含子牌组）今天复习了几次；统计还没读完时为 null。
  final int? doneToday;

  /// 宽屏右栏正显示它：高亮。
  final bool selected;

  /// 同级里前 / 后还有牌组（菜单「上移 / 下移」）。
  final bool canMoveUp;
  final bool canMoveDown;

  /// 非 null = 正在删除（本牌组或祖先）：行变淡、不可点 / 不进焦点，副标题换成进度条。
  final ValueListenable<double?>? deleting;
  final int index;
  final int count;
  final bool isDefault;

  /// 列表里有任何父子层级：所有行都留出箭头位，同层的徽章对齐。
  final bool hasTree;
  final bool hasChildren;
  final bool collapsed;
  final ValueChanged<bool> onSetCollapsed;
  final void Function(SrsDeckSummary deck) onOpen;
  final void Function(SrsDeckSummary deck) onReview;
  final void Function(SrsDeckSummary deck, _DeckAction action) onAction;

  /// ← 收起、→ 展开：只在有子牌组且状态会变时返回目标值；否则 null，照常交给方向焦点移动。
  bool? _collapseTargetFor({required bool left}) {
    if (!hasChildren) return null;
    if (left && !collapsed) return true;
    if (!left && collapsed) return false;
    return null;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    // 菜单键 / Shift+F10：键盘也能打开牌组菜单。
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.contextMenu ||
            (event.logicalKey == LogicalKeyboardKey.f10 &&
                HardwareKeyboard.instance.isShiftPressed))) {
      final BuildContext? rowContext = node.context;
      if (rowContext != null) unawaited(_showMenuFor(rowContext));
      return KeyEventResult.handled;
    }
    final bool left = event.logicalKey == LogicalKeyboardKey.arrowLeft;
    final bool right = event.logicalKey == LogicalKeyboardKey.arrowRight;
    if (!left && !right) return KeyEventResult.ignored;
    final bool? target = _collapseTargetFor(left: left);
    if (target == null) return KeyEventResult.ignored;
    onSetCollapsed(target);
    return KeyEventResult.handled;
  }

  /// 行宽低于此值按窄屏（手机竖屏）排，对齐 AnkiDroid 牌组列表的密度：
  /// - 行高收到 48（单行名），缩进封顶；
  /// - 三计数收成紧凑的一小块（窄数字列、小间距）；
  /// - 长按弹出牌组菜单（AnkiDroid 同款；触摸挪牌组走菜单「移动到… / 上移 / 下移」）；
  /// - 牌组名可折两行，永远优先拿宽度。
  static const double compactBelow = 480;

  /// 行首：层级细竖线（[SrsDeckIndentGuides]）+ 展开 / 收起箭头 + 顶层徽章。有子牌组时整块都是
  /// 展开 / 收起的命中区（用户 2026-10-16：只有箭头那 48 方框能折叠，旁边的留白一点
  /// 就开始复习，太容易误触）；没有子牌组的行首照旧跟随整行。
  Widget? _leading({required _LeadingProbe probe, required bool compact}) {
    final RoundedPolygon? shape = badge;
    if (depth == 0 && !hasTree && shape == null) return null;
    final bool done = !_srsDeckHasWork(deck);
    final Widget row = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (depth > 0)
          SrsDeckIndentGuides(
            key: ValueKey<String>('srs-deck-indent-${deck.deck.id}'),
            depth: depth,
            active: deck.reviewCount + deck.learnCount > 0,
          ),
        if (hasTree)
          _CollapseToggle(
            deckId: deck.deck.id,
            visible: hasChildren,
            collapsed: collapsed,
            compact: compact,
            onPressed: () => onSetCollapsed(!collapsed),
          ),
        if (shape != null)
          _SrsDeckBadge(
            shape: shape,
            size: compact ? 32 : 36,
            label: _srsDeckInitial(deck),
            done: done,
          ),
      ],
    );
    if (!hasChildren) return row;
    return Builder(
      key: ValueKey<String>('srs-deck-leading-toggle-${deck.deck.id}'),
      builder: (BuildContext leadingContext) {
        probe.leading = leadingContext;
        return row;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool busy = deleting != null;
    return ExcludeFocus(
      excluding: busy,
      child: IgnorePointer(
        ignoring: busy,
        child: AnimatedOpacity(
          opacity: busy ? 0.6 : 1,
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) =>
                _buildRow(
                  context,
                  compact: constraints.maxWidth < compactBelow,
                  columns: constraints.maxWidth >= _kDeckTableColumnsMin,
                ),
          ),
        ),
      ),
    );
  }

  /// 名字下的细进度条：今天的完成度（[srsTodayProgress]：已复习次数 ÷（已复习 + 剩余张数），
  /// 与今日计划条同口径）。今天这里没事做（还没复习也没剩余）时不画；统计没到时按 0 次画。
  Widget? _progress() {
    final int remaining = _srsDeckToday(deck);
    if (remaining == 0 && !deck.rwkvPending) return null;
    final double value =
        srsTodayProgress(done: doneToday ?? 0, remaining: remaining) ?? 0;
    return _SrsDeckProgress(
      key: ValueKey<String>('srs-deck-progress-${deck.deck.id}'),
      value: value,
    );
  }

  /// 副标题：新卡缩减提示 / 「今天已完成」（归零是因为上限用完 / 都高于目标时照实写，[SrsReviewCell.emptyTitle]）；删除中换成「正在删除…」+ 进度条（总数未知时不定进度）。
  /// 展开 / 收起带尺寸与淡入淡出。
  Widget? _subtitle(BuildContext context, String? note) {
    final ValueListenable<double?>? progress = deleting;
    final Widget? body = progress == null
        ? (note == null ? null : Text(note))
        : Column(
            key: ValueKey<String>('srs-deck-deleting-${deck.deck.id}'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            spacing: FushiDesignTokens.of(context).spacing.gap / 2,
            children: <Widget>[
              Text(t.srs_deck_deleting),
              ValueListenableBuilder<double?>(
                valueListenable: progress,
                builder: (BuildContext context, double? value, Widget? _) =>
                    FushiLinearProgressIndicator(
                      value: value,
                      semanticsLabel: t.srs_deck_deleting,
                    ),
              ),
            ],
          );
    if (body == null && note == null && progress == null) return null;
    return FushiAnimatedSize(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      child: AnimatedSwitcher(
        duration: fushiMotionDuration(context, FushiMotion.short),
        switchInCurve: FushiMotion.enter,
        switchOutCurve: FushiMotion.exit,
        child: body ?? const SizedBox.shrink(),
      ),
    );
  }

  /// 牌组表里的一行：名字（按层级缩进）+ 紧跟着的展开箭头，行尾是计数、「牌组详情」与播放钮。
  Widget _tableTile(
    BuildContext context, {
    required bool compact,
    required bool columns,
    required Widget name,
    required String? note,
    required _LeadingProbe probe,
    required VoidCallback onTap,
    required VoidCallback onMenu,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Color ink = Theme.of(context).colorScheme.onSurface;
    final Widget? subtitle = _subtitle(context, note);
    final Widget label = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 2,
      children: <Widget>[
        DefaultTextStyle.merge(
          style: tokens.type.listTitle.copyWith(
            color: ink,
            fontWeight: depth == 0 ? FontWeight.w600 : FontWeight.w500,
          ),
          // 窄屏放宽到两行：列表高度自由，长牌组名换行而不是只剩省略号。
          maxLines: compact ? 2 : 1,
          overflow: TextOverflow.ellipsis,
          child: name,
        ),
        if (subtitle != null)
          DefaultTextStyle.merge(
            style: context.fushiType.bodySmall.copyWith(
              color: FushiRoleColors.of(context).secondaryLabel,
            ),
            child: subtitle,
          ),
      ],
    );
    return _DeckTableTile(
      selected: selected,
      onTap: onTap,
      onMenu: onMenu,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: EdgeInsetsDirectional.only(
            start:
                _kDeckTableTilePadding +
                depth *
                    (compact ? _kDeckTableIndentCompact : _kDeckTableIndent),
            end: compact ? 4 : _kDeckTableTilePadding,
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Row(
                  children: <Widget>[
                    Flexible(child: label),
                    if (hasChildren)
                      Builder(
                        key: ValueKey<String>(
                          'srs-deck-leading-toggle-${deck.deck.id}',
                        ),
                        builder: (BuildContext toggleContext) {
                          probe.leading = toggleContext;
                          return _CollapseToggle(
                            deckId: deck.deck.id,
                            visible: true,
                            collapsed: collapsed,
                            compact: false,
                            onPressed: () => onSetCollapsed(!collapsed),
                          );
                        },
                      ),
                  ],
                ),
              ),
              _countsTarget(
                SrsDeckCountCells(
                  newCount: deck.newCount,
                  learnCount: deck.learnCount,
                  review: SrsReviewCell.ofDeck(deck),
                  columns: columns,
                ),
              ),
              if (columns)
                SizedBox(
                  width: _kDeckTableCountWidth,
                  child: Text(
                    _srsGrouped(deck.totalCards),
                    textAlign: TextAlign.end,
                    maxLines: 1,
                    style: _srsHomeCaption(context),
                  ),
                ),
              const SizedBox(width: 8),
              // 窄屏不出详情钮，宽度让给名字：点计数区就是详情。
              if (columns)
                SizedBox.square(
                  dimension: _kDeckTableButtonWidth,
                  child: remote
                      ? null
                      : Center(
                          child: FushiIconButton(
                            key: ValueKey<String>(
                              'srs-deck-details-${deck.deck.id}',
                            ),
                            icon: FushiIcons.statistics,
                            tooltip: t.srs_deck_details,
                            size: 20,
                            onTap: () => onOpen(deck),
                          ),
                        ),
                ),
              _DeckTablePlay(deck: deck, onReview: onReview),
            ],
          ),
        ),
      ),
    );
  }

  /// 长按 / 右键 / 菜单键在行的位置弹出牌组菜单。
  Future<void> _showMenuFor(BuildContext rowContext) => _showDeckMenu(
    rowContext,
    deck: deck,
    isDefault: isDefault,
    canMoveUp: canMoveUp,
    canMoveDown: canMoveDown,
    remote: remote,
    onAction: onAction,
    // 远程牌组没有详情页（点行 / 详情都是复习）。
    onDetails: remote ? null : () => onOpen(deck),
  );

  /// 行尾计数区：本机牌组点它看详情（[onOpen]），远程牌组原样不可点。
  ///
  /// [minHeight]：点按区的最小高度，缺省 Material 最小点按尺寸；Apple 紧凑行（窄屏
  /// ≤ 56）传行的内容高，点按区撑满行高而不把行撑高。
  Widget _countsTarget(
    Widget counts, {
    double minHeight = kMinInteractiveDimension,
  }) {
    if (remote) return counts;
    return _DeckCountsDetailsTarget(
      key: ValueKey<String>('srs-counts-details-${deck.deck.id}'),
      onTap: () => onOpen(deck),
      minHeight: minHeight,
      child: counts,
    );
  }

  Widget _buildRow(
    BuildContext context, {
    required bool compact,
    required bool columns,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool done =
        !_srsDeckHasWork(deck) && doneToday != null && doneToday! > 0;
    final String? note =
        srsNewBudgetNote(deck.newBudget) ??
        (done
            ? SrsReviewCell.ofDeck(deck).emptyTitle(t.srs_home_deck_done)
            : null);
    final _LeadingProbe probe = _LeadingProbe(afterName: table);
    // 有子牌组时，从行的最左缘到行首块（缩进 + 箭头 + 徽章）的右缘、整行高度都是
    // 展开 / 收起（用户 2026-10-17：箭头左边的行内留白一点就开始复习，仍太容易误触）。
    // 牌组表里箭头在名字后面，折叠区是箭头框连同两侧留白（[_LeadingProbe.afterName]）。
    // 按下点落在这片区域就折叠，否则有活就复习、没活看详情；键盘 Enter 没有按下点，同点行。
    void onRowTap() {
      if (hasChildren && probe.downInLeading()) {
        onSetCollapsed(!collapsed);
      } else if (_srsDeckHasWork(deck)) {
        onReview(deck);
      } else {
        onOpen(deck);
      }
    }

    final Widget name = compact
        // 窄屏不包完整路径的提示气泡：名字本身可折两行完整显示，层级由缩进表达。
        ? Text(deck.deck.name)
        // 宽屏的完整路径气泡只给鼠标悬停：触摸 / 手写笔的默认长按触发会先于行的长按赢下
        // 手势竞技场，把牌组菜单吃掉，所以触摸触发设为 manual（不影响鼠标悬停）。
        : FushiTooltip(
            message: deck.fullName,
            triggerMode: TooltipTriggerMode.manual,
            child: Text(deck.deck.name),
          );
    final Widget? bar = _progress();
    final bool work = _srsDeckHasWork(deck);

    return Actions(
      // 桌面手柄轮询路径先向焦点处派发 GamepadButtonIntent：D-pad ←/→ 同键盘。
      actions: <Type, Action<Intent>>{
        GamepadButtonIntent: _DeckCollapseGamepadAction(this),
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: Builder(
          builder: (BuildContext rowContext) => Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (PointerDownEvent e) => probe.down = e.position,
            child: FushiSkinSwitch(
              apple: (BuildContext _) => _appleTile(
                context,
                compact: compact,
                bar: bar,
                note: note,
                work: work,
                probe: probe,
                onTap: onRowTap,
                onMenu: () => unawaited(_showMenuFor(rowContext)),
              ),
              material: (BuildContext _) => table
                  ? _tableTile(
                      context,
                      compact: compact,
                      columns: columns,
                      name: name,
                      note: note,
                      probe: probe,
                      onTap: onRowTap,
                      onMenu: () => unawaited(_showMenuFor(rowContext)),
                    )
                  : FushiPressScale(
                      child: FushiGroupedListItem(
                        index: index,
                        count: count,
                        selected: selected,
                        onTap: onRowTap,
                        onLongPress: () => unawaited(_showMenuFor(rowContext)),
                        onSecondaryTap: () =>
                            unawaited(_showMenuFor(rowContext)),
                        child: FushiListItem(
                          // 窄屏紧凑；手机横屏（又宽又矮）也紧凑，一屏多放一两行。
                          density: compact
                              ? FushiListDensity.compact
                              : srsListDensityOf(context),
                          // 窄屏：上下不再额外留白，行高由 48 见方的折叠箭头 / 单行名撑起。
                          padding: compact
                              ? EdgeInsets.symmetric(
                                  horizontal: tokens.spacing.rowHorizontal - 4,
                                  vertical: tokens.spacing.gap / 4,
                                )
                              : null,
                          minHeight: compact ? kMinInteractiveDimension : null,
                          leading: _leading(probe: probe, compact: compact),
                          // 窄屏放宽到两行：列表高度自由，长牌组名换行而不是只剩省略号。
                          titleMaxLines: compact ? 2 : 1,
                          title: bar == null
                              ? name
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  spacing: tokens.spacing.gap / 2,
                                  children: <Widget>[
                                    name,
                                    FractionallySizedBox(
                                      widthFactor: 0.8,
                                      child: bar,
                                    ),
                                  ],
                                ),
                          subtitle: _subtitle(context, note),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            spacing: compact
                                ? tokens.spacing.gap / 4
                                : tokens.spacing.gap / 2,
                            children: <Widget>[
                              _countsTarget(
                                SrsCountTriple(
                                  dense: compact,
                                  tight: compact,
                                  newCount: deck.newCount,
                                  learnCount: deck.learnCount,
                                  reviewCount: deck.reviewCount,
                                  reviewPending: deck.rwkvPending,
                                  reviewMinutesLeft: deck.reviewMinutesLeft,
                                  reviewEstimated: SrsReviewCell.ofDeck(
                                    deck,
                                  ).estimated,
                                  reviewEligible: deck.reviewEligible,
                                ),
                              ),
                              // 没活时留位不画：各行的三色计数列照样对齐。
                              Visibility(
                                visible: work,
                                maintainSize: true,
                                maintainAnimation: true,
                                maintainState: true,
                                child: _SrsDeckPlayButton(
                                  key: ValueKey<String>(
                                    'srs-deck-review-${deck.deck.id}',
                                  ),
                                  onTap: () => onReview(deck),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 牌组行尾的计数区：点它看牌组详情（[_DeckRow.onOpen]）。有活的行点行是复习，这里是
/// 触摸上一下点到详情的入口；命中区至少 48 高，悬停给点按指针与
/// 「牌组详情」提示，读屏报成按钮。
class _DeckCountsDetailsTarget extends StatelessWidget {
  const _DeckCountsDetailsTarget({
    super.key,
    required this.onTap,
    required this.child,
    this.minHeight = kMinInteractiveDimension,
  });

  final VoidCallback onTap;
  final Widget child;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    return FushiTooltip(
      message: t.srs_deck_details,
      child: Semantics(
        button: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: minHeight),
              child: Align(widthFactor: 1, heightFactor: 1, child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// 只认 [devices] 的 [Draggable]：鼠标按下即可拖（桌面列表不靠拖动滚动）；触摸不参与拖动，
/// 长按留给牌组菜单，触摸滑动照常滚列表。
class _DeviceDraggable<T extends Object> extends Draggable<T> {
  const _DeviceDraggable({
    required this.devices,
    required super.child,
    required super.feedback,
    super.data,
    super.childWhenDragging,
    super.onDragStarted,
    super.onDragEnd,
    super.onDraggableCanceled,
    super.dragAnchorStrategy,
  });

  final Set<PointerDeviceKind> devices;

  @override
  MultiDragGestureRecognizer createRecognizer(
    GestureMultiDragStartCallback onStart,
  ) =>
      ImmediateMultiDragGestureRecognizer(supportedDevices: devices)
        ..onStart = onStart;
}

/// 拖放落地：把 dragged 放到 parentId 下（null = 顶层）、排在 beforeId 前（null = 末尾）。
typedef _DeckPlace =
    void Function(SrsDeckSummary dragged, String? parentId, String? beforeId);

/// 指针在行里的落点区：上 / 下缘 = 排到本行前 / 后（同级），中间 = 挪成本行的子牌组。
enum _DropZone { before, into, after }

/// 牌组行的拖放外壳（Anki 拖放 + 同级手动排序）：拖起本行；别的牌组拖到本行上——
/// 上缘四分之一 = 排到本行前面，下缘四分之一 = 排到本行后面（都与本行同级），中间 =
/// 挪成本行的子牌组。拖到自己 / 自己的子孙上不接（不高亮）。
///
/// 鼠标：按下拖动即开始。触摸 / 手写笔不拖：长按（含 iPad 宽屏）一律是牌组菜单，挪牌组走菜单
/// 「移动到… / 上移 / 下移」。
class _DeckDragShell extends StatefulWidget {
  const _DeckDragShell({
    super.key,
    required this.deck,
    required this.decks,
    required this.nextSiblingId,
    required this.enabled,
    required this.onDragStarted,
    required this.onDragEnded,
    required this.onPlace,
    required this.child,
  });

  final SrsDeckSummary deck;

  /// 当前全部牌组（落点判据用）。
  final List<SrsDeckSummary> Function() decks;

  /// 同级里排在本行后面的那个（「排到本行后面」= 排到它前面；null = 本行是同级最后）。
  final String? nextSiblingId;
  final bool enabled;
  final VoidCallback onDragStarted;
  final VoidCallback onDragEnded;
  final _DeckPlace onPlace;
  final Widget child;

  @override
  State<_DeckDragShell> createState() => _DeckDragShellState();
}

class _DeckDragShellState extends State<_DeckDragShell> {
  _DropZone? _zone;

  /// 被拖的牌组不能落到它自己或它的子孙上（任何区都不行）。
  bool _accepts(SrsDeckSummary dragged) =>
      widget.enabled &&
      !srsDeckSubtreeIds(
        widget.decks(),
        dragged.deck.id,
      ).contains(widget.deck.deck.id);

  _DropZone _zoneAt(Offset global) {
    final RenderObject? box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || box.size.height <= 0) {
      return _DropZone.into;
    }
    final double y = box.globalToLocal(global).dy / box.size.height;
    if (y < 0.25) return _DropZone.before;
    if (y > 0.75) return _DropZone.after;
    return _DropZone.into;
  }

  void _setZone(_DropZone? zone) {
    if (_zone == zone || !mounted) return;
    setState(() => _zone = zone);
  }

  void _place(SrsDeckSummary dragged, _DropZone zone) {
    final SrsDeckSummary row = widget.deck;
    switch (zone) {
      case _DropZone.into:
        widget.onPlace(dragged, row.deck.id, null);
      case _DropZone.before:
        widget.onPlace(dragged, row.parentId, row.deck.id);
      case _DropZone.after:
        // 排到下一个同级前面；下一个就是被拖的自己时，相当于原地不动。
        final String? next = widget.nextSiblingId == dragged.deck.id
            ? null
            : widget.nextSiblingId;
        widget.onPlace(dragged, row.parentId, next);
    }
  }

  Widget _feedback(BuildContext context, double width) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.secondaryContainer,
      elevation: 6,
      borderRadius: BorderRadius.circular(tokens.radii.group),
      child: SizedBox(
        width: width,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacing.rowHorizontal,
            vertical: tokens.spacing.gap,
          ),
          child: Row(
            spacing: tokens.spacing.gap,
            children: <Widget>[
              FushiIcon(FushiIcons.folder, color: scheme.onSecondaryContainer),
              Expanded(
                child: Text(
                  widget.deck.fullName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: scheme.onSecondaryContainer),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 落点指示：前 / 后 = 行上 / 下缘一条主色线（插入位置），中间 = 整行描边（成为子牌组）。
  Decoration _indicator(ColorScheme scheme, FushiDesignTokens tokens) {
    final BorderSide line = BorderSide(color: scheme.primary, width: 3);
    return switch (_zone) {
      null => const BoxDecoration(),
      _DropZone.before => BoxDecoration(border: Border(top: line)),
      _DropZone.after => BoxDecoration(border: Border(bottom: line)),
      _DropZone.into => BoxDecoration(
        border: Border.all(color: scheme.primary, width: 2),
        borderRadius: BorderRadius.circular(tokens.radii.group),
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 拖影挂在指针左上方一点（锚点是指针本身，见 [_pointerOf]）。
        final Widget feedback = FractionalTranslation(
          translation: const Offset(-0.1, -0.5),
          child: _feedback(
            context,
            constraints.maxWidth.isFinite
                ? constraints.maxWidth.clamp(0, 360).toDouble()
                : 360,
          ),
        );
        final Widget dimmed = Opacity(opacity: 0.4, child: widget.child);
        Widget row = widget.child;
        if (widget.enabled) {
          row = _DeviceDraggable<SrsDeckSummary>(
            devices: const <PointerDeviceKind>{PointerDeviceKind.mouse},
            data: widget.deck,
            feedback: feedback,
            dragAnchorStrategy: pointerDragAnchorStrategy,
            childWhenDragging: dimmed,
            onDragStarted: widget.onDragStarted,
            onDragEnd: (_) => widget.onDragEnded(),
            child: row,
          );
        }
        return DragTarget<SrsDeckSummary>(
          onWillAcceptWithDetails: (DragTargetDetails<SrsDeckSummary> d) =>
              _accepts(d.data),
          onMove: (DragTargetDetails<SrsDeckSummary> d) {
            if (_accepts(d.data)) _setZone(_zoneAt(_pointerOf(d)));
          },
          onLeave: (_) => _setZone(null),
          onAcceptWithDetails: (DragTargetDetails<SrsDeckSummary> d) {
            final _DropZone zone = _zone ?? _zoneAt(_pointerOf(d));
            _setZone(null);
            _place(d.data, zone);
          },
          builder:
              (
                BuildContext context,
                List<SrsDeckSummary?> candidates,
                List<dynamic> _,
              ) => AnimatedContainer(
                duration: fushiMotionDuration(context, FushiMotion.short),
                curve: FushiMotion.standard,
                foregroundDecoration: candidates.isEmpty
                    ? const BoxDecoration()
                    : _indicator(scheme, tokens),
                child: row,
              ),
        );
      },
    );
  }

  /// 拖起时用 [pointerDragAnchorStrategy]：[DragTargetDetails.offset] 就是指针位置
  /// （拖影的视觉偏移另由 [FractionalTranslation] 做，不影响这里）。
  Offset _pointerOf(DragTargetDetails<SrsDeckSummary> d) => d.offset;
}

/// 拖着子牌组时列表顶上出现的落点：放下 = 挪到顶层（末尾）。
class _TopLevelDropZone extends StatelessWidget {
  const _TopLevelDropZone({super.key, required this.onPlace});

  final _DeckPlace onPlace;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return DragTarget<SrsDeckSummary>(
      onWillAcceptWithDetails: (DragTargetDetails<SrsDeckSummary> d) =>
          d.data.parentId != null,
      onAcceptWithDetails: (DragTargetDetails<SrsDeckSummary> d) =>
          onPlace(d.data, null, null),
      builder:
          (
            BuildContext context,
            List<SrsDeckSummary?> candidates,
            List<dynamic> _,
          ) {
            final bool hovering = candidates.isNotEmpty;
            return AnimatedContainer(
              duration: fushiMotionDuration(context, FushiMotion.short),
              curve: FushiMotion.standard,
              padding: EdgeInsets.all(tokens.spacing.gap * 1.5),
              decoration: BoxDecoration(
                color: hovering
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHigh,
                border: Border.all(
                  color: hovering ? scheme.primary : scheme.outlineVariant,
                  width: hovering ? 2 : 1,
                ),
                borderRadius: BorderRadius.circular(tokens.radii.group),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: tokens.spacing.gap,
                children: <Widget>[
                  const FushiIcon(FushiIcons.moveFile),
                  Flexible(child: Text(t.srs_deck_move_drop_top_level)),
                ],
              ),
            );
          },
    );
  }
}

/// 牌组行一次构建内共享的命中探针：记下按下点（全局坐标）与行首块的 context，点按
/// 时判断按下点是否在折叠区里：行首块的行是「行左缘 → 行首块右缘」；[afterName]（牌组表，箭头跟在名字后面）是箭头框
/// 左右各外扩 [_slop]，整行高度。
class _LeadingProbe {
  _LeadingProbe({this.afterName = false});

  static const double _slop = 8;

  final bool afterName;
  Offset? down;
  BuildContext? leading;

  bool downInLeading() {
    final Offset? p = down;
    final RenderObject? box = leading?.findRenderObject();
    if (p == null || box is! RenderBox || !box.attached || !box.hasSize) {
      return false;
    }
    if (afterName) {
      final double x = box.globalToLocal(p).dx;
      return x >= -_slop && x <= box.size.width + _slop;
    }
    final double right = box.localToGlobal(Offset(box.size.width, 0)).dx;
    return p.dx <= right;
  }
}

/// D-pad ←/→ 收起 / 展开；状态不会变时 disabled，[Actions.maybeInvoke] 继续往上找，
/// 最终落回通用方向焦点移动。
class _DeckCollapseGamepadAction extends Action<GamepadButtonIntent> {
  _DeckCollapseGamepadAction(this._row);

  final _DeckRow _row;

  bool? _target(GamepadButtonIntent intent) => switch (intent.button) {
    GamepadButton.dpadLeft => _row._collapseTargetFor(left: true),
    GamepadButton.dpadRight => _row._collapseTargetFor(left: false),
    _ => null,
  };

  @override
  bool isEnabled(GamepadButtonIntent intent) => _target(intent) != null;

  @override
  Object? invoke(GamepadButtonIntent intent) {
    _row.onSetCollapsed(_target(intent)!);
    return true;
  }
}

/// 行首的展开 / 收起箭头：命中区 48 见方，展开时转 90°（指向下）。没有子牌组的行只占位，保持对齐。
class _CollapseToggle extends StatelessWidget {
  const _CollapseToggle({
    required this.deckId,
    required this.visible,
    required this.collapsed,
    required this.compact,
    required this.onPressed,
  });

  static const double _extent = 48;

  /// 窄屏的箭头格宽：有子牌组时整块行首（缩进 + 箭头 + 徽章）本来就是展开 / 收起的命中区
  /// （[_DeckRow._leading]），箭头格不必再独占 48 宽，省下的宽度让给牌组名。高度仍是 48。
  static const double _compactWidth = 32;

  final String deckId;
  final bool visible;
  final bool collapsed;
  final bool compact;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final double width = compact ? _compactWidth : _extent;
    if (!visible) return SizedBox(width: width, height: _extent);
    final String label = collapsed ? t.srs_deck_expand : t.srs_deck_collapse;
    return Semantics(
      expanded: !collapsed,
      child: GestureDetector(
        // 箭头之外、48 方框之内的点按也算（Apple 图标钮自身命中区只有 36 / 44）。
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: SizedBox(
          width: width,
          height: _extent,
          child: Center(
            child: FushiTreeChevron(
              expanded: !collapsed,
              child: FushiIconButton(
                key: ValueKey<String>('srs-deck-toggle-$deckId'),
                icon: FushiIcons.chevronRight,
                tooltip: label,
                isWideTapArea: true,
                onTap: onPressed,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 子牌组的层级指示：每深一层一条细竖线（取代原来的「图标 + 每层一整格缩进」）。
///
/// 每层只占 [step] 宽，四级子牌组也只让出约 30 逻辑像素，名字照样看得见；最深那条
/// 在牌组有学习 / 到期卡时用主色（接替原来图标的着色信号）。
@visibleForTesting
class SrsDeckIndentGuides extends StatelessWidget {
  const SrsDeckIndentGuides({
    super.key,
    required this.depth,
    required this.active,
  });

  /// 每层的水平步长。
  static const double step = 10;

  /// 竖线粗细。
  static const double stroke = 2;

  /// 竖线高度（单行列表行内容区 40 里留上下余量）。
  static const double height = 28;

  final int depth;
  final bool active;

  /// 总宽：前 depth-1 层各占一步，最后一层只占线宽（后面 FushiListItem 自带行首间距）。
  static double widthFor(int depth) =>
      depth <= 0 ? 0 : (depth - 1) * step + stroke;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: widthFor(depth),
      height: height,
      child: Stack(
        children: <Widget>[
          for (int level = 0; level < depth; level++)
            PositionedDirectional(
              start: level * step,
              top: 0,
              bottom: 0,
              width: stroke,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: level == depth - 1 && active
                      ? scheme.primary
                      : scheme.outlineVariant,
                  borderRadius: const BorderRadius.all(
                    Radius.circular(stroke / 2),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 牌组树在两套设计系统下的取舍（页面级皮肤契约，[fushiStyleBySkin]）：M3E 树
/// 是一张牌组表（墨水屏为分段卡），块间距是卡片间距；Apple（srs/apple/ 的
/// Cupertino 外壳）行是 inset grouped 分组行，块间距取 Apple 分组间距。树的状态、
/// 拖放、折叠两套是同一份。
enum _DeckTreeSkin implements FushiSkinStyle {
  material,
  apple;

  static _DeckTreeSkin of(BuildContext context) =>
      fushiStyleBySkin<_DeckTreeSkin>(
        context,
        material: () => _DeckTreeSkin.material,
        apple: () => _DeckTreeSkin.apple,
      );

  /// 树的排法：M3E 重设计外壳下是牌组表（见 srs_deck_table.dart），墨水屏 /
  /// 旧外壳是一组分段卡；Apple 恒为分组行。
  _DeckTreeArrangement arrangement(BuildContext context) => switch (this) {
    _DeckTreeSkin.material when shellRedesignActive(context) =>
      _DeckTreeArrangement.table,
    _DeckTreeSkin.material ||
    _DeckTreeSkin.apple => _DeckTreeArrangement.segments,
  };

  /// 列表里两块之间的间距。
  double blockGap(BuildContext context) => switch (this) {
    _DeckTreeSkin.material =>
      shellRedesignActive(context)
          ? _kSrsHomeCardGap
          : FushiDesignTokens.of(context).spacing.gap * 1.5,
    _DeckTreeSkin.apple => _appleSrsBlockGap(context),
  };

  /// 拖着子牌组时浮在列表顶上的「移到顶层」落点。
  Widget topLevelDropZone(_DeckPlace onPlace) => switch (this) {
    _DeckTreeSkin.material => _TopLevelDropZone(
      key: const ValueKey<String>('srs-drop-top-level'),
      onPlace: onPlace,
    ),
    _DeckTreeSkin.apple => _AppleTopLevelDropZone(
      key: const ValueKey<String>('srs-drop-top-level'),
      onPlace: onPlace,
    ),
  };
}

/// 牌组树的排法（[_DeckTreeSkin.arrangement]）。
enum _DeckTreeArrangement {
  /// 整棵树是一张卡里的表。
  table,

  /// 一组分段卡 / 分组行。
  segments,
}
