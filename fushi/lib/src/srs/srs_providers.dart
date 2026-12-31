/// Fushi 内置复习（SRS）的 Riverpod 装配。
///
/// - [srsModuleEnabledProvider]：复习模块（[ModuleId.srs]，默认关）此刻是否可见。
///   **模块关着时一切 SRS 状态都不建**：[srsStoreProvider] 直接给 null，不碰数据库。
/// - [srsEngineProvider]：FSRS 原生内核（fushi_fsrs 是硬依赖：加载不了直接抛
///   `NativeLibraryUnavailableError`，没有「排程内核不可用」这种运行状态）。测试里覆写成假引擎。
/// - [srsStorageProvider]：进程级 SRS 存储（`srs.db`，[AppModel.srsStorage]）；模块关着时为 null，
///   不打开文件。非主进程在主进程完成首次搬迁之前也为 null（见 `SrsStorageHost`）。
/// - [srsStoreProvider]：复习页此刻看的那份复习库（[SrsLibraries.viewedUid]：默认 = 激活配置按组合
///   `srs.library` 解析出的库，共享库或独立库；复习页可切）的 [SrsDbStore]。
/// - [srsLibraryStore]：激活配置制卡落的那份库（[SrsLibraries.activeUid]）的副本——复习页切到别的库时
///   制卡、制卡落点选项仍落激活配置的库。
/// - [srsStoreChangeFeedProvider]：库自己发的变更流（[SrsDbStore.changes]）在 app 里的入口；
///   按种类的重读信号（[srsContentRevisionProvider] / [srsStructureRevisionProvider] / [srsStatsRevisionProvider] /
///   [srsDeckCountsRevisionProvider]……）与 [srsLocalWriteProvider]（互联推送信号）都只读、由它派生。
///   **写入方不通知任何人**：写命令落库，库发事件，订阅方重读。消费方仍按数据自己判断要不要真重算：整库扫一遍的
///   角标（同步冲突 / 待裁决 / 旧 Lapis 迁移提醒）按 [SrsDbStore.contentFingerprint] 复用上次结果
///   （[_srsMemoByContent]），评分只落日志，不重扫它们。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show ResultSetImplementation, TableUpdateQuery;
import 'package:fushi_engine/media/video/video_series_index.dart';
import 'package:fushi_engine/srs/srs_unavailable.dart';
import 'package:flutter/foundation.dart'
    show
        ChangeNotifier,
        TargetPlatform,
        ValueListenable,
        ValueNotifier,
        defaultTargetPlatform,
        mapEquals,
        visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:meta/meta.dart' show useResult;
import 'package:fushi_engine/srs/srs_library_rebuild.dart'
    show SrsRebuildState, srsRebuildState;
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi_engine/srs/srs_collection_binding.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_legacy_lapis_migration.dart';
import 'package:fushi_engine/srs/srs_profile_departure.dart';
import 'package:fushi_engine/srs/srs_purge.dart';
import 'package:fushi_engine/srs/srs_rwkv_attach.dart';
import 'package:fushi_engine/srs/srs_rwkv_models.dart';
import 'package:fushi_engine/srs/srs_rwkv_service.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/srs_style_store.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi/src/pages/implementations/font_preview/system_font_catalog.dart';
import 'package:fushi/src/srs/srs_mining_choices.dart';
import 'package:fushi/src/srs/srs_mining_target_blocked.dart'
    show readSrsMiningTargetOrNotify;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/content_font_chain.dart'
    show SystemFontCoverage;
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/shortcuts/input_binding.dart' show ShortcutBindingSet;
import 'package:fushi/src/shortcuts/shortcut_action.dart' show ShortcutAction;
import 'package:fushi/src/shortcuts/shortcut_registry.dart'
    show FushiShortcutRegistry;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:fushi/src/models/preference_keys.dart'
    show kSrsLapisMigrationReminderPrefKey;
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/srs/srs_card_appearance.dart';
import 'package:fushi/src/srs/srs_card_tts_audio.dart';
import 'package:fushi/src/srs/srs_library.dart';
import 'package:fushi/src/srs/srs_persisted_ids.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi/src/srs/srs_profile_stores.dart';
import 'package:fushi/src/srs/srs_review_gestures.dart';
import 'package:fushi/src/srs/srs_review_layout.dart';
import 'package:fushi/src/srs/srs_review_tts.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/prefs/pref_providers.dart' show prefRawProvider;
import 'package:fushi/src/mining/local_mining_inputs.dart';
import 'package:fushi/src/sync/mine_to_server_gate.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/srs/srs_run_logged.dart';
import 'package:fushi_engine/srs/srs_op_ledger.dart';

export 'package:fushi_engine/srs/srs_unavailable.dart';
export 'package:fushi/src/srs/srs_mining_choices.dart';
export 'package:fushi/src/srs/srs_run_logged.dart'
    show
        SrsActionFailureSink,
        debugSrsActionFailureSink,
        srsActionFailureMessage,
        srsRunLogged;

/// 复习模块此刻是否可见（用户意愿 + 平台判据的唯一合成，见 [ModuleVisibility]）。
final Provider<bool> srsModuleEnabledProvider = Provider<bool>(
  (Ref ref) => ref.watch(
    appProvider.select(
      (AppModel app) => app.moduleVisibility.isEnabled(ModuleId.srs),
    ),
  ),
);

/// 读一项偏好并随 [AppModel] 的变更通知重算：偏好仓库经 [preferencesRepositoryProvider] 取
/// （不经 `AppModel` 直取域服务，见 app_model_domain_access_ratchet_test），偏好改动由
/// AppModel 转发的通知驱动 `select` 重读。
T _watchPref<T>(Ref ref, T Function(PreferencesRepository prefs) read) {
  final PreferencesRepository prefs = ref.watch(preferencesRepositoryProvider);
  return ref.watch(appProvider.select((AppModel _) => read(prefs)));
}

/// 本机制卡此刻落到哪里（唯一解析函数 [resolveMiningDestination]；与
/// [AppModel.miningDestination] 同一组输入，这里模块开关读 [srsModuleEnabledProvider]——Riverpod
/// 图里模块可见性的唯一来源）。
///
/// 制卡装饰链（`ankiRepositoryProvider`）、制卡设置页的 Anki 专属项显隐、首页 / 小组件 /
/// 伴屏的复习数、弹窗词状态标记都只读这一个 provider 与它上面的 getter
/// （[MiningDestination.landsInLocalReview] / [MiningDestination.reviewsInFushi]）。
final Provider<MiningDestination>
miningDestinationProvider = Provider<MiningDestination>((Ref ref) {
  final PreferencesRepository prefs = ref.watch(preferencesRepositoryProvider);
  // 转发判据、互联 client 角色与「制卡去向选过没有」读的键各自按键监听（[localMiningInputs]）。
  for (final String key in localMiningInputPrefKeys) {
    ref.watch(prefRawProvider(key));
  }
  return resolveMiningDestination(
    localMiningInputs(
      srsModuleEnabled: ref.watch(srsModuleEnabledProvider),
      target: _watchPref(ref, (PreferencesRepository p) => p.srsMiningTarget),
      modules: ref.watch(
        appProvider.select((AppModel app) => app.moduleVisibility),
      ),
      prefs: prefs,
    ),
  );
});

/// 制卡此刻是否真的转发给已配对主机（[mineToServerForwards]：开关开着、且本机是互联 client——
/// 互联模块可见、互联开着、有已配对的 host，#4911）。互联开关与配对列表经 `SyncRepository`
/// 直接写库，不走 AppModel 的变更通知，所以判据读的键各自按键监听，任一生效值变了就重算。
final Provider<bool> mineToServerForwardsProvider = Provider<bool>((Ref ref) {
  final PreferencesRepository prefs = ref.watch(preferencesRepositoryProvider);
  final ModuleVisibility modules = ref.watch(
    appProvider.select((AppModel app) => app.moduleVisibility),
  );
  ref.watch(prefRawProvider(PreferencesRepository.mineToServerKey));
  for (final String key in SyncRepository.interconnectRolePrefKeys) {
    ref.watch(prefRawProvider(key));
  }
  return mineToServerForwards(modules, prefs);
});

/// 本机落卡、不转发给已配对设备时落到哪里：挖词目标与 [miningDestinationProvider] 同一份（叠
/// 本机作品会话），只是「制卡到已配对设备」不参与（[MiningInputs.forwardToPairedHost] = false）。
/// 手机遥控本机视频页制卡（`remoteControlAnkiRepositoryProvider`）读它——遥控的就是这台，
/// 卡必须落在这台，再按这台的挖词目标进 Anki 或复习。
final Provider<MiningDestination> localMiningDestinationProvider =
    Provider<MiningDestination>(
      (Ref ref) => resolveMiningDestination(
        MiningInputs.landingHere(
          srsModuleEnabled: ref.watch(srsModuleEnabledProvider),
          target: _watchPref(
            ref,
            (PreferencesRepository p) => p.srsMiningTarget,
          ),
        ),
      ),
    );

/// 替别的设备制卡（互联转发 / 读写出处笔记 / 游戏串流接收端）此刻落到哪里：挖词目标读激活
/// 配置的值、不叠本机作品会话，也不再转发（与 [AppModel.hostMiningDestination] 同一组输入）。
final Provider<MiningDestination> hostMiningDestinationProvider =
    Provider<MiningDestination>(
      (Ref ref) => resolveMiningDestination(
        MiningInputs.landingHere(
          srsModuleEnabled: ref.watch(srsModuleEnabledProvider),
          target: ref.watch(
            appProvider.select((AppModel app) => app.hostSrsMiningTarget),
          ),
        ),
      ),
    );

/// 复习卡面外观（按 profile 的偏好；改动即时生效，卡面经 `__fushiSrsSetTheme` 原地换）。
final Provider<SrsCardAppearance> srsCardAppearanceProvider =
    Provider<SrsCardAppearance>(
      (Ref ref) => ref.watch(
        appProvider.select((AppModel app) => app.prefsRepo.srsCardAppearance),
      ),
    );

/// 卡面字体链：统一字体库里「复习卡片」用途（`FontTarget.srsCard`）的有序字体列表
/// （`[{name, path, enabled}]`）。按内容比较，字体库没改动时不触发卡面更新。
final Provider<List<Map<String, dynamic>>> srsCardFontsProvider =
    Provider<List<Map<String, dynamic>>>((Ref ref) {
      final String json = ref.watch(
        appProvider.select((AppModel app) => jsonEncode(app.srsCardFonts)),
      );
      return <Map<String, dynamic>>[
        for (final Object? e in jsonDecode(json) as List<Object?>)
          if (e is Map) e.cast<String, dynamic>(),
      ];
    });

/// 字体库「复习卡片」链里已注册进引擎的 family 名（原生渲染 Fushi 卡片用）。
final Provider<List<String>> srsCardFontFamiliesProvider =
    Provider<List<String>>((Ref ref) {
      final String joined = ref.watch(
        appProvider.select(
          (AppModel app) => jsonEncode(app.srsCardFontFamilies),
        ),
      );
      return (jsonDecode(joined) as List<Object?>).whereType<String>().toList();
    });

/// 本机 Windows 已装字体的日文覆盖表（其它平台 / 问不到为 null）。
///
/// 原生卡面据此判断日文字形是否落到系统 `Yu Gothic` Regular
/// （`contentUsesThinYuGothic`）。仅查原生字体通道（不扫盘）。
final FutureProvider<SystemFontCoverage?> windowsFontCoverageProvider =
    FutureProvider<SystemFontCoverage?>(
      (Ref ref) => SystemFontCatalog.ensureCoverage(),
    );

/// 复习页评分栏是否只留「重来 / 良好」（按 profile 的偏好，对齐 AnkiDroid
/// hideHardAndEasy；键盘 2/4 仍有效）。
final Provider<bool> srsReviewHideHardEasyProvider = Provider<bool>(
  (Ref ref) => ref.watch(
    appProvider.select((AppModel app) => app.prefsRepo.srsReviewHideHardEasy),
  ),
);

/// 复习页卡面手势映射（按 profile 偏好，默认 = 点空白切换顶栏、其余不绑）。
final Provider<SrsReviewGestureMap> srsReviewGesturesProvider =
    Provider<SrsReviewGestureMap>(
      (Ref ref) => ref.watch(
        appProvider.select((AppModel app) => app.prefsRepo.srsReviewGestures),
      ),
    );

/// 用户要不要藏评分按钮（按 profile 的偏好，默认不藏）。真藏不藏还要看
/// [srsReviewRatingBarHideableProvider]。
final Provider<bool> srsReviewHideRatingBarProvider = Provider<bool>(
  (Ref ref) =>
      _watchPref(ref, (PreferencesRepository p) => p.srsReviewHideRatingBar),
);

/// 藏掉评分按钮后还评不评得了：答案面的手势至少能评「重来」和「良好」；桌面上滑动 / 长按
/// 用鼠标做不出来，那两档还要有鼠标能做的手势、或键盘 / 鼠标快捷键。
///
/// 按钮显不显示由它现算、不回写偏好：手势或快捷键被清掉，按钮当场回来；绑回去又藏起来。
final Provider<bool> srsReviewRatingBarHideableProvider = Provider<bool>((
  Ref ref,
) {
  final SrsReviewGestureMap gestures = ref.watch(srsReviewGesturesProvider);
  final bool hideHardEasy = ref.watch(srsReviewHideHardEasyProvider);
  if (!gestures.canRateByGesture(hideHardEasy: hideHardEasy)) return false;
  switch (defaultTargetPlatform) {
    case TargetPlatform.android || TargetPlatform.iOS || TargetPlatform.fuchsia:
      return true;
    case TargetPlatform.windows || TargetPlatform.macOS || TargetPlatform.linux:
      break;
  }
  if (gestures.canRateByGesture(hideHardEasy: hideHardEasy, mouseOnly: true)) {
    return true;
  }
  final FushiShortcutRegistry shortcuts = ref.watch(
    appProvider.select((AppModel app) => app.shortcutRegistry),
  );
  shortcuts.addListener(ref.invalidateSelf);
  ref.onDispose(() => shortcuts.removeListener(ref.invalidateSelf));
  bool bound(ShortcutAction action) {
    final ShortcutBindingSet set = shortcuts.bindingsFor(action);
    return set.keyboardBindings.isNotEmpty || set.mouseBindings.isNotEmpty;
  }

  return bound(ShortcutAction.srsReviewAgain) &&
      (bound(ShortcutAction.srsReviewGood) ||
          // 主键在答案面就是评「良好」。
          bound(ShortcutAction.srsReviewPrimary));
});

/// 复习页底部操作行一端的重播音频键（按 profile 偏好，默认不放）。
final Provider<SrsReviewReplayButton> srsReviewReplayButtonProvider =
    Provider<SrsReviewReplayButton>(
      (Ref ref) => ref.watch(
        appProvider.select(
          (AppModel app) => app.prefsRepo.srsReviewReplayButton,
        ),
      ),
    );

/// 复习卡面图片大小（按 profile 偏好，默认原样）。
final Provider<SrsReviewImageSize> srsReviewImageSizeProvider =
    Provider<SrsReviewImageSize>(
      (Ref ref) => ref.watch(
        appProvider.select((AppModel app) => app.prefsRepo.srsReviewImageSize),
      ),
    );

/// 评分按钮是否显示下次间隔（按 profile 偏好，默认显示）。
final Provider<bool> srsReviewShowIntervalsProvider = Provider<bool>(
  (Ref ref) => ref.watch(
    appProvider.select((AppModel app) => app.prefsRepo.srsReviewShowIntervals),
  ),
);

/// 复习页顶栏是否悬浮（按 profile 偏好，默认悬浮：不占布局、默认收起，点卡面空白 / 右键
/// 唤出，与小说、漫画阅读器一致）。
final Provider<bool> srsReviewChromeFloatingProvider = Provider<bool>(
  (Ref ref) => ref.watch(
    appProvider.select((AppModel app) => app.prefsRepo.srsReviewChromeFloating),
  ),
);

/// 复习页页头是否显示剩余卡数（按 profile 偏好，默认显示；对齐 Anki「显示剩余卡片数量」）。
final Provider<bool> srsReviewShowCountsProvider = Provider<bool>(
  (Ref ref) => ref.watch(
    appProvider.select((AppModel app) => app.prefsRepo.srsReviewShowCounts),
  ),
);

/// 复习时直接编辑（按 profile 偏好，默认关；反馈 cbzyXZlK-t / yrXhexdOaR）：开着时答案面底栏多一排
/// 编辑键（加粗 / 高亮 / 清除格式 / 字段 AI 改写），作用于卡面上选中的文字所在的字段。
final Provider<bool> srsReviewInlineEditProvider = Provider<bool>(
  (Ref ref) => ref.watch(
    appProvider.select((AppModel app) => app.prefsRepo.srsReviewInlineEdit),
  ),
);

/// 复习朗读（按 profile 偏好，srs_review_tts.dart）：`{{tts}}`、选中朗读、没有音频的字段出朗读键。
final Provider<SrsReviewTts> srsReviewTtsProvider = Provider<SrsReviewTts>(
  (Ref ref) => SrsReviewTts.decode(
    ref.watch(
      preferencesRepositoryProvider.select(
        (PreferencesRepository prefs) => prefs.srsReviewTts,
      ),
    ),
  ),
);

/// 复习卡面朗读键的合成与落盘缓存（srs_card_tts_audio.dart），全应用一份（进行中的合成按它去重）。
final Provider<SrsCardTtsAudio> srsCardTtsAudioProvider =
    Provider<SrsCardTtsAudio>((Ref ref) {
      final AppModel app = ref.read(appProvider);
      return SrsCardTtsAudio.of(
        prefs: ref.read(preferencesRepositoryProvider),
        dictionaryLanguages: () => app.installedDictionarySourceLanguages,
      );
    });

/// 复习卡面音频音量（0–1，按 profile 偏好，默认 1）：卡面点播与自动连播都按它播。
final Provider<double> srsReviewVolumeProvider = Provider<double>(
  (Ref ref) => ref.watch(
    appProvider.select((AppModel app) => app.prefsRepo.srsReviewVolume),
  ),
);

/// 复习页卡面缩放倍率（Ctrl / ⌘ + 滚轮、Ctrl + 加减号 / 0），按 profile 偏好。
final Provider<double> srsReviewZoomProvider = Provider<double>(
  (Ref ref) => ref.watch(
    appProvider.select((AppModel app) => app.prefsRepo.srsReviewZoom),
  ),
);

/// 卡面可供给的导入字体目录（app 字体库目录；测试覆写）。null = 不供给导入字体。
final Provider<String?> srsCardFontRootProvider = Provider<String?>((Ref ref) {
  try {
    // 与字体库页 customFontsDirectory 同一个目录（`<appDirectory>/custom_fonts`）。
    return AppStorageArea.customFonts.pathUnder(
      ref.read(appProvider).appDirectory.path,
    );
  } catch (_) {
    return null;
  }
});

/// 订阅 [srsStructureRevisionProvider] 与制卡去向偏好；store 不可用时为 null。
final FutureProvider<SrsMiningChoices?>
srsMiningChoicesProvider = FutureProvider<SrsMiningChoices?>((Ref ref) async {
  ref.watch(srsStructureRevisionProvider);
  final SrsMiningDestination destination = ref.watch(
    appProvider.select((AppModel app) => app.srsMiningDestination),
  );
  // 落点选项列的是制卡要落的那份库（激活配置解析出的），不是复习页此刻切到的那份。
  final String libraryUid = await ref.watch(
    srsLibrariesProvider.selectAsync((SrsLibraries l) => l.activeUid),
  );
  ref.watch(srsStoreProvider);
  final SrsDbStore? store = await srsLibraryStore(ref, libraryUid: libraryUid);
  if (store == null) return null;
  final SrsDeckTree tree = await store.deckTree();
  final List<(String, String)> decks = <(String, String)>[
    for (final SrsDeckView d in tree.decks) (d.id, tree.fullName(d.id)),
  ]..sort(((String, String) a, (String, String) b) => a.$2.compareTo(b.$2));
  final List<SrsNoteTypeView> noteTypes = await store.noteTypes();
  final SrsResolvedMiningDestination resolved =
      await resolveSrsMiningDestination(store, destination);
  final SrsMiningDestination canonical = resolved.destination ?? destination;
  final Map<String, List<SrsSchemeField>> schemeFields =
      <String, List<SrsSchemeField>>{
        for (final SrsNoteTypeView type in noteTypes)
          if (type.deletedAt == null)
            type.id: srsMiningSchemeFieldsFor(store, type, canonical),
      };
  // 内置 Lapis 不一定有类型记录（落点解析里 null = Lapis），字段照样要列得出来。
  schemeFields.putIfAbsent(
    store.lapisNoteTypeId,
    () => srsMiningSchemeFieldsFor(store, null, canonical),
  );
  return SrsMiningChoices(
    decks: decks,
    noteTypes: noteTypes,
    resolved: resolved,
    lapisNoteTypeId: store.lapisNoteTypeId,
    schemeFieldsByType: schemeFields,
  );
});

/// 开窗前（制卡按钮编辑器、高级制卡）确认制卡落点读得出来：卡落进 Fushi 复习且库在换代途中时出提示、返回 false，
/// 调用方就不开窗（BUG-6357，见 [readSrsMiningTargetOrNotify]）。卡落进 Anki 时不读复习库，直接返回 true。
Future<bool> ensureSrsMiningTargetReadable(WidgetRef ref) async {
  if (!ref.read(miningDestinationProvider).landsInLocalReview) return true;
  return readSrsMiningTargetOrNotify(
    () => ref.read(srsMiningChoicesProvider.future),
  );
}

/// FSRS 排程内核。原生库加载不了抛 `NativeLibraryUnavailableError`（带库名与试过的路径）。
final Provider<FsrsEngine> srsEngineProvider = Provider<FsrsEngine>(
  (Ref ref) => FfiFsrsEngine.create(),
);

/// 进程级 SRS 存储；模块关着时为 null（不打开 srs.db）。存储本身归 [AppModel.srsStorage]
/// 管（关主库时一起关），这里不在 dispose 时关它：同一进程里重建 provider 复用同一份连接。
final FutureProvider<SrsStorage?> srsStorageProvider =
    FutureProvider<SrsStorage?>((Ref ref) async {
      if (!ref.watch(srsModuleEnabledProvider)) return null;
      return ref.read(appProvider).srsStorage.acquire();
    });

/// 复习出处的系列名来源：本机视频库（反馈 MCJLSBR5Wg，BUG-6332）。
final Provider<VideoSeriesIndexSource> srsVideoSeriesIndexProvider =
    Provider<VideoSeriesIndexSource>((Ref ref) {
      final AppModel app = ref.read(appProvider);
      final VideoSeriesIndexSource source = VideoSeriesIndexSource(
        () => app.database,
      );
      ref.onDispose(source.dispose);
      return source;
    });

/// 各配置的复习副本登记处（见 srs_profile_stores.dart）：App 激活配置的副本经它打开，浏览器扩展
/// 按所选（非激活）配置制卡时经它在同一个 srs.db 句柄上取那个配置的副本。进程级常驻。
final Provider<SrsProfileStores> srsProfileStoresProvider =
    Provider<SrsProfileStores>((Ref ref) {
      final AppModel app = ref.read(appProvider);
      return SrsProfileStores(
        SrsProfileStoresDeps(
          storage: () => ref.read(srsStorageProvider.future),
          deviceId: () => SyncRepository(app.database).getOrCreateDeviceId(),
          supportRoot: () => ref.read(srsSupportRootProvider)(),
          engine: () => ref.read(srsEngineProvider),
          series: () => ref.read(srsVideoSeriesIndexProvider),
        ),
      );
    });

/// 复习库解析结果。`profiles` / `profile_settings` 有写入（建 / 删组合、拆 `srs.library`、迁移定
/// 下共享库）时现算一遍，**结果不变就不通知**——下游用 `selectAsync` 只在 uid 真变了时重建。
final AsyncNotifierProvider<SrsLibrariesNotifier, SrsLibraries>
srsLibrariesProvider =
    AsyncNotifierProvider<SrsLibrariesNotifier, SrsLibraries>(
      SrsLibrariesNotifier.new,
    );

class SrsLibrariesNotifier extends AsyncNotifier<SrsLibraries> {
  /// 每次发起现算（build 或某次写入后的 [_refresh]）领一个序号，只有**最后发起**的那次结果算数。
  ///
  /// 现算是几条异步查询，结果可能乱序回来：切激活配置时先快照旧配置（写 `profile_settings`，触发一次按
  /// **旧**激活 id 的 [_refresh]），再改激活 id 让 provider 重建；那次旧的现算若晚于重建回来，会把
  /// 「旧配置的库」写回 state，`srsStoreProvider` 就打开错库，直到下一次写入才纠正。切库选择同理。
  int _ticket = 0;

  /// 正在算的 build 个数：期间的写入只领序号、不自己写 state，由 build 发现序号变了再算一遍。
  int _buildsInFlight = 0;

  @override
  Future<SrsLibraries> build() async {
    // 配置装载完再读激活 id（装载期间是初值 -1，见 `ProfileViewModel.loaded`）。
    await ref.watch(profileViewModelProvider.notifier).loaded;
    final int activeId = ref.watch(
      profileViewModelProvider.select((ProfileUiState s) => s.activeProfileId),
    );
    final String? choice = ref.watch(srsLibraryChoiceProvider);
    final FushiDatabase db = ref.read(appProvider).database;
    bool disposed = false;
    final StreamSubscription<void> changes = db
        .tableUpdates(
          TableUpdateQuery.onAllTables(
            <ResultSetImplementation<dynamic, dynamic>>[
              db.profiles,
              db.profileSettings,
            ],
          ),
        )
        .listen((_) => unawaited(_refresh(db, activeId, choice)));
    ref.onDispose(() {
      disposed = true;
      unawaited(changes.cancel());
    });
    _buildsInFlight++;
    try {
      while (true) {
        final int ticket = ++_ticket;
        final SrsLibraries value = await compute(db, activeId, choice);
        // 算的期间有写入（或已被新的 build 取代）：已作废的 build 直接交差（Riverpod 不用它的结果），
        // 否则按最新的表再算一遍，保证交出去的不早于最后一次写入。
        if (disposed || ticket == _ticket) return value;
      }
    } finally {
      _buildsInFlight--;
    }
  }

  Future<void> _refresh(FushiDatabase db, int activeId, String? choice) async {
    final int ticket = ++_ticket;
    if (_buildsInFlight > 0) return;
    final SrsLibraries next;
    try {
      next = await compute(db, activeId, choice);
    } on Object {
      // 读表失败（库正在关）：保持现状，下一次写入再算。
      return;
    }
    // 之后又发起过现算（再一次写入，或换了激活配置 / 切库重建）：这次的结果已过时。
    if (ticket != _ticket) return;
    if (state.valueOrNull == next) return;
    state = AsyncData<SrsLibraries>(next);
  }

  /// 按此刻的表算一遍（测试可覆写来控制返回时机）。
  @visibleForTesting
  Future<SrsLibraries> compute(
    FushiDatabase db,
    int activeProfileId,
    String? choice,
  ) => computeSrsLibraries(db, activeProfileId, choice);
}

/// 复习页此刻看的那份复习库（[SrsLibraries.viewedUid]）的 SRS 副本；模块关着时为 null。
///
/// 经 [srsProfileStoresProvider] 打开：浏览器扩展之前为这个配置开过的副本先作废，同一个 uid 不会
/// 同时有两份活副本（见 [SrsProfileStores.activate]）。
final FutureProvider<SrsDbStore?>
srsStoreProvider = FutureProvider<SrsDbStore?>((Ref ref) async {
  final SrsProfileStores stores = ref.read(srsProfileStoresProvider);
  final SrsStorage? storage = await ref.watch(srsStorageProvider.future);
  if (storage == null) {
    await stores.releaseAll();
    return null;
  }
  // 配置装载完再读激活 id：装载期间它是初值 -1，读了就会在装载完成（-1 → 真实 id）时整个重建一遍。
  await ref.watch(profileViewModelProvider.notifier).loaded;
  // 切配置照旧重建一次（同一份库就地复用副本，见 [SrsProfileStores.activate]）：新配置的制卡落点 id
  // 要随重建再归一一遍（[srsNormalizeStoreIds]）。
  ref.watch(
    profileViewModelProvider.select((ProfileUiState s) => s.activeProfileId),
  );
  final FsrsEngine engine = ref.watch(srsEngineProvider);
  final AppModel app = ref.read(appProvider);
  // 打开哪份复习库由组合的 `srs.library` 解析（design-srs-shared-library 方案 a，srs_library.dart）：
  // 默认共享库；切到拆出独立库的组合、或复习页切了库时换成那一份。只在 uid 真变了时重建。
  final String profileUid = await ref.watch(
    srsLibrariesProvider.selectAsync((SrsLibraries l) => l.viewedUid),
  );
  if (profileUid.isEmpty) return null;
  final String deviceId = await SyncRepository(
    app.database,
  ).getOrCreateDeviceId();
  final Directory support = await ref.watch(srsSupportRootProvider)();
  int rolloverHour() => app.prefsRepo.statDayResetHour;
  bool reused = false;
  final SrsDbStore store = await stores.activate(
    profileUid,
    // 同一个配置再激活（与 uid 无关的依赖重建）：同一条连接、同一台设备就沿用这份副本，换上新参数。
    reuse: (SrsDbStore current) {
      if (!identical(current.core, storage.core) ||
          current.deviceId != deviceId) {
        return false;
      }
      current.rebind(engine: engine, fallbackRolloverHour: rolloverHour);
      reused = true;
      return true;
    },
    () => SrsDbStore.open(
      core: storage.core,
      profileUid: profileUid,
      deviceId: deviceId,
      engine: engine,
      // 复习的「今天」与统计页共用日界（stats_day_reset_hour）；profile 设置里
      // 有同步来的翻日时刻时以它为准（见 SrsDbStore.dayContext）。
      fallbackRolloverHour: rolloverHour,
      // 释义样式去重：共享样式文件与卡片媒体同目录（随媒体同步 / 备份走）。
      styles: SrsStyleStore(SrsStyleStore.directoryFor(support, profileUid)),
      series: ref.read(srsVideoSeriesIndexProvider),
    ),
  );
  // 后台维护在 store 换掉（切 profile / 关模块）或副本开始作废时停下，下次从断点续。（协议 3 的存量样式去重
  // `compactStoredStyles` 改的是协议 3 的存储表示，新代没有，已删。）
  // 辅助进程（查词弹窗）重新激活同一份副本时重取身份：绑定变化只随引起它的命令回到主进程，这里看不到回包
  // （交接说明「G9-4」「G7-5b」）。打开时 [SrsDbStore.open] 已经取过。
  if (reused && storage.core.mode == SrsOpenMode.secondary) {
    await store.refreshIdentity();
  }
  // app 有 RWKV 运行时，但 RWKV 服务由 [srsRwkvServiceProvider] 在库交出去之后才挂上（它依赖本 provider）：
  // 交库之前先声明，挂上之前（启动、换模型档位、换库重建服务的间隙）的计数 / 出卡把 RWKV 牌组当「准备中」，
  // 不按存下的 FSRS-7 到期日数（BUG-5482：重启后列表停在按到期日数出的 959）。
  store.hostsRwkv = true;
  // 绑定变了 = 库换了（设计 §5.1）：整份重建依赖这份库的东西（RWKV 服务随 [srsRwkvServiceProvider] 关旧挂新，
  // 列表 / 统计重读）。副本对象沿用（同一条连接、同一个 profile），它自己的缓存在 [SrsDbStore.onBindingChanged] 里已作废。
  final StreamSubscription<void> bindingChanges = store.bindingChanges.listen(
    (_) => ref.invalidateSelf(),
  );
  ref.onDispose(bindingChanges.cancel);
  bool disposed = false;
  ref.onDispose(() => disposed = true);
  bool shouldStop() => disposed || store.isWindingDown;
  // 偏好里存的牌组 / 笔记类型 / 字段映射 ID 与内置实体 ID 换成规范 ID（G9-6，srs_persisted_ids.dart）：补盐 / 并入后
  // 旧盐算出的成员 ID 在牌组树里查不到。归一不到的原样保留。偏好里的落点属于激活配置制卡落的那份库：复习页
  // 切到别的库时不拿那份库的规范 ID 去改写它（组合阶段 4）。
  srsRunLogged('srsNormalizeStoreIds', () async {
    final SrsLibraries libraries = await ref.read(srsLibrariesProvider.future);
    if (libraries.activeUid != profileUid) return;
    await srsNormalizeStoreIds(
      store: store,
      prefs: app.prefsRepo,
      shouldStop: shouldStop,
    );
  });
  // 媒体保留期回收：只被「删除已满 90 天」的笔记引用的本机媒体（srs_purge.dart）。历史本身永久保留。
  srsRunLogged('srsPurgeExpiredTombstones', () async {
    await srsPurgeExpiredTombstones(
      store,
      mediaRoot: SrsMediaStore.directoryFor(support, profileUid),
      shouldStop: shouldStop,
    );
  });
  return store;
});

/// 当前复习库的重建状态：做到一半的、保留着的旧库。库没就绪 = null。任务结束 / 换回 / 删除之后由
/// `SrsRebuildController`（srs_rebuild_app.dart）的 `onLibrariesChanged` 作废重读。
final AutoDisposeFutureProvider<SrsRebuildState?> srsRebuildStateProvider =
    FutureProvider.autoDispose<SrsRebuildState?>((
      AutoDisposeFutureProviderRef<SrsRebuildState?> ref,
    ) async {
      final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
      return store == null ? null : srsRebuildState(store);
    });

/// 本机用哪个 RWKV 小模型（`<support>/srs_rwkv/model_size`，与无头服务端同一个设置文件）。改它走
/// [srsSetRwkvModelSize]：写文件后 invalidate 本 provider，权重库与 RWKV 服务跟着重建（下载新权重、恢复该档
/// 的快照或全量重放）。
final FutureProvider<SrsRwkvModelSize> srsRwkvModelSizeProvider =
    FutureProvider<SrsRwkvModelSize>((Ref ref) async {
      final Directory support = await ref.watch(srsSupportRootProvider)();
      return readSrsRwkvModelSize(support);
    });

/// 换 RWKV 模型档位：写设置文件，再让 [srsRwkvModelSizeProvider] 重读（RWKV 服务随之换成新档位的）。
/// 在首个 await 前抓住根 [ProviderContainer]，避免页面中途关闭后再调 [WidgetRef.invalidate] 抛 [StateError]（BUG-6315）。
Future<void> srsSetRwkvModelSize(WidgetRef ref, SrsRwkvModelSize size) async {
  final ProviderContainer container = ProviderScope.containerOf(
    ref.context,
    listen: false,
  );
  final Directory support = await container.read(srsSupportRootProvider)();
  await writeSrsRwkvModelSize(support, size);
  container.invalidate(srsRwkvModelSizeProvider);
}

/// RWKV 权重目录（`<support>/srs_rwkv/models`）：按需下载，走全应用代理；用哪份权重看
/// [srsRwkvModelSizeProvider]。
final FutureProvider<SrsRwkvModels> srsRwkvModelsProvider =
    FutureProvider<SrsRwkvModels>((Ref ref) async {
      final Directory support = await ref.watch(srsSupportRootProvider)();
      final SrsRwkvModelSize size = await ref.watch(
        srsRwkvModelSizeProvider.future,
      );
      return SrsRwkvModels(
        dir: srsRwkvModelsDir(support),
        size: size,
        createClient: createAppHttpClient,
      );
    });

/// RWKV 排程服务：挂到 store 上（[SrsDbStore.rwkv]）。对象本身很轻；后台 isolate 与全量回放
/// 只在有 RWKV 牌组、且权重已下载时启动（[SrsRwkvService.start]，或第一次给 RWKV 牌组排程时）。
/// 由 `srsAppRuntimeProvider` 保活（模块开着时常驻）。换 profile / 关模块时关掉（存快照）。
final FutureProvider<SrsRwkvService?> srsRwkvServiceProvider =
    FutureProvider<SrsRwkvService?>((Ref ref) async {
      final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
      if (store == null) return null;
      final SrsRwkvModels models = await ref.watch(
        srsRwkvModelsProvider.future,
      );
      final Directory support = await ref.watch(srsSupportRootProvider)();
      // 装配与无头服务端共用一份（srs_rwkv_attach.dart）；这里只注入目录、权重库与日志。
      final SrsRwkvService service = srsAttachRwkv(
        store,
        support: support,
        models: models,
        log: (String message) => ErrorLogService.instance.log(
          'SrsRwkvService',
          message,
          StackTrace.current,
        ),
      );
      ref.onDispose(() {
        if (identical(store.rwkv, service)) store.rwkv = null;
        unawaited(service.close());
      });
      // 换库（绑定变了）时按 [srsAttachRwkv] 的契约关旧服务、挂新服务：旧服务的内存态（已回放到的指纹、落库键）
      // 属于换之前的库，不跨库沿用（交接说明 §8.6「进程内换库时 RWKV 内存态」）。迁移之后的重开换的是整个
      // store，本 provider 随 [srsStoreProvider] 重建，同一条路径。
      final StreamSubscription<void> bindingChanges = store.bindingChanges
          .listen((_) => ref.invalidateSelf());
      ref.onDispose(bindingChanges.cancel);
      await srsRwkvStartIfUsed(
        store,
        service,
        onError: (Object e, StackTrace stack) =>
            ErrorLogService.instance.log('SrsRwkvService.start', e, stack),
      );
      return service;
    });

/// 复习会话（复习页 / 笔记编辑 / 牌组设置 / 浏览……）读写的复习库：窄接口 [SrsCollection]。
///
/// 根容器里就是本机激活副本（[srsStoreProvider]）；远程复习的作用域把它换成转发到主机的 `SrsRemoteStore`
/// （见 [srsCollectionScopeOverrides]）。复习会话可达的页面只读这个 provider——它们用到的成员都在接口里，
/// 所以「远程复习时功能在不在」由编译器保证。库管理页面（导入、同步、备份、笔记类型结构编辑、统计）读
/// [srsStoreProvider]，拿到的是完整的本机库。
final FutureProvider<SrsCollection?> srsCollectionProvider =
    FutureProvider<SrsCollection?>(
      (Ref ref) => ref.watch(srsStoreProvider.future),
    );

/// 把一份复习库装进子作用域的覆盖：复习会话读的 [srsCollectionProvider] 与本机库 [srsStoreProvider] **必须
/// 一起换**——只换一个，作用域里的页面会一半读作用域的库、一半落回根容器（本机激活配置）的库。所以两个 provider
/// 的覆盖只经这一个函数建（守卫 `srs_collection_scope_guard_test.dart`）。
///
/// - 本机别的配置的副本（浏览器扩展所选的非激活配置）：`srsCollectionScopeOverrides(store, local: store)`；
/// - 远程库：`local` 不给——作用域里没有本机库，读 [srsStoreProvider] 的页面得到 null（与模块关着同一条路），
///   不会悄悄读写本机激活配置的库。
List<Override> srsCollectionScopeOverrides(
  SrsCollection collection, {
  SrsDbStore? local,
}) => <Override>[
  srsCollectionProvider.overrideWith((Ref ref) async => collection),
  srsStoreProvider.overrideWith((Ref ref) async => local),
];

/// 「等 RWKV」的页面看的状态来源（进度 / 错误 / 就绪事件 / 重试）：本机复习是 [srsRwkvServiceProvider]；远程复习的
/// 作用域把它换成主机状态的影子（`SrsRemoteStore.hostRwkv`）——RWKV 在主机上跑，本机的服务不碰主机的库。
final FutureProvider<SrsRwkvStatusSource?> srsRwkvStatusProvider =
    FutureProvider<SrsRwkvStatusSource?>(
      (Ref ref) => ref.watch(srsRwkvServiceProvider.future),
    );

/// SRS 媒体根所在的支持目录（测试覆写成临时目录）。
final Provider<Future<Directory> Function()> srsSupportRootProvider =
    Provider<Future<Directory> Function()>(
      (Ref ref) => AppPaths.supportRootDirectory,
    );

/// 别的设备留下、用户还没确认的离开通知（[srsProfileDeparturesProvider] 每轮同步后更新）：复习运行时
/// （`srs_app_runtime.dart`）据此在复习页提醒一次。
final ValueNotifier<List<SrsProfileDeparture>> srsLeaveNotices =
    ValueNotifier<List<SrsProfileDeparture>>(const <SrsProfileDeparture>[]);

/// 删 Profile 之后给同步对端的离开通知（`srs_profile_departure.dart`）：删除流程往里记
/// （`srs_profile_cleanup.dart`），同步调度器每轮成功后收发。记账文件在支持目录
/// （[AppStorageArea.srsDepartureLedger]），与复习模块开没开无关——模块关着时删 Profile 照样要记。
final Provider<SrsProfileDepartures> srsProfileDeparturesProvider =
    Provider<SrsProfileDepartures>(
      (Ref ref) => SrsProfileDepartures(
        ledger: SrsDepartureLedger(
          file: () async => File(
            AppStorageArea.srsDepartureLedger.pathUnder(
              (await ref.read(srsSupportRootProvider)()).path,
            ),
          ),
        ),
        onNotices: (List<SrsProfileDeparture> notices) =>
            srsLeaveNotices.value = notices,
      ),
    );

/// 复习库 [libraryUid] 的副本：就是复习页正看的那份（[srsStoreProvider]）时直接用它，否则经
/// [srsProfileStoresProvider] 取（必要时打开）那份库的扩展副本。复习模块关着 / [libraryUid] 为空时 null；
/// 库在换代途中原样抛出代际异常（与 [srsStoreProvider] 同一契约）。
Future<SrsDbStore?> srsLibraryStore(
  Ref ref, {
  required String libraryUid,
}) async {
  if (libraryUid.isEmpty) return null;
  final SrsDbStore? viewed = await ref.read(srsStoreProvider.future);
  if (viewed == null) return null;
  if (viewed.profileUid == libraryUid) return viewed;
  final PreferencesRepository prefs = ref.read(preferencesRepositoryProvider);
  return ref
      .read(srsProfileStoresProvider)
      .storeFor(libraryUid, fallbackRolloverHour: () => prefs.statDayResetHour);
}

/// 当前 profile 的 SRS 媒体目录（`<support>/srs_media/<profileUid>/`）；模块关着时为 null。
final FutureProvider<SrsMediaStore?> srsMediaStoreProvider =
    FutureProvider<SrsMediaStore?>((Ref ref) async {
      final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
      if (store == null) return null;
      final Directory support = await ref.watch(srsSupportRootProvider)();
      return SrsMediaStore(
        SrsMediaStore.directoryFor(support, store.profileUid),
      );
    });

/// 正在显示的复习页数量（复习页 initState +1 / dispose −1）。自动优化据此判断「在复习」，
/// 进入复习页时取消在跑的优化（见 srs_optimization_scheduler.dart）。
final ValueNotifier<int> srsActiveReviewSessions = ValueNotifier<int>(0);

/// 复习页登记「正在复习」用的计数：根容器里就是本机 runtime 监听的 [srsActiveReviewSessions]（批量推送、
/// 自动优化让路，见 srs_app_runtime.dart）。远程复习的作用域（`SrsRemoteCollectionScope`）覆盖成自己的
/// 计数——在主机的库上复习不该让本机库的推送改成批量、也不该取消本机的参数优化。
final Provider<ValueNotifier<int>> srsActiveReviewSessionsProvider =
    Provider<ValueNotifier<int>>((Ref ref) => srsActiveReviewSessions);

/// 界面数据依赖的种类（[SrsStoreChange] 的同名标志，内核按类别记）：订阅方只订自己真正读的那几类。
enum SrsDataKind {
  /// 笔记 / 卡 / 笔记类型 / 牌组的定义与修改，信任、绑定、还原这类整体变化。
  content,

  /// 牌组树与界面状态（[content] 变时它也变，另加收起 / 排序位）。
  structure,

  /// 会改变统计与到期计数的落库（复习日志、排程；[content] 变时它也变）。
  stats,

  /// RWKV 分数表要整表重查。
  rwkv,

  /// 任何落库，含不碰上面几类的（每次查词落下的查词日志、本机状态）。
  landed,
}

/// [srsStoreChangeFeedProvider] 的状态：按种类各一个只增的计数，订阅方经下面的几个 provider 只看自己依赖的。
class SrsChangeTicks {
  const SrsChangeTicks({
    this.kinds = const <SrsDataKind, int>{},
    this.live = 0,
    this.localWrite = 0,
  });

  final Map<SrsDataKind, int> kinds;

  /// 复习数据变了，含复习页自己压着的写入（[srsLiveRevisionProvider]）。
  final int live;

  /// 本机写了要推给别的设备的数据（[srsLocalWriteProvider]）。
  final int localWrite;

  /// [of] 里任一类变了就变的计数。
  int sumOf(Set<SrsDataKind> of) =>
      of.fold<int>(0, (int n, SrsDataKind k) => n + (kinds[k] ?? 0));

  @override
  bool operator ==(Object other) =>
      other is SrsChangeTicks &&
      other.live == live &&
      other.localWrite == localWrite &&
      mapEquals(other.kinds, kinds);

  @override
  int get hashCode => Object.hash(
    live,
    localWrite,
    Object.hashAll(<int?>[
      for (final SrsDataKind k in SrsDataKind.values) kinds[k],
    ]),
  );
}

/// 激活副本的变更流（[SrsDbStore.changes]）在 app 里的唯一入口。
///
/// 以前界面靠写入方各自记得递增一个无类型的修订号（`bumpSrsRevision`，约 60 处），又叠了两层补丁分来源
/// （`SrsRevisionOrigin` 记同步拉入的那一跳、`srsLocalWriteProvider` 只给互联推送）。现在这里订阅库的事件：
/// - 每条事件 → 它标了的那几类（[SrsDataKind]）各 +1，依赖那几类的列表 / 计数重读；只落了查词日志的事件不叫醒任何
///   列表（以前不分种类：每查一次词，牌组列表、首页统计、角标全部重读一遍）。来源是本机写入
///   （[SrsStoreChange.needsPush]）的 → [SrsChangeTicks.localWrite] +1（互联 / 云盘去抖后推一轮）。同步拉入的事件来源是 pulled，不会又触发推送
///   （反馈 I1Bg6uMZ32）——来源由库按发过的命令定，不靠调用方选对递增函数。
/// - [quietly]：复习页自己的写入（评分 / 撤销 / 搁置……）不叫醒被它盖住的列表（每评一张卡整库重算计数、整页重建，
///   正撞在下一张卡上屏的那几帧），欠下的那一次重读在 [settle]（复习页退出）时补发。其中改了卡片内容的那几笔
///   （复习时编辑字段）包在 [loudly] 里：列表上的预览 / 浏览页此刻就该是新的，不压。
/// - 要看碰过的卡的订阅方直接订阅库（[SrsDbStore.changes]）。
class SrsStoreChangeFeed extends Notifier<SrsChangeTicks> {
  SrsCollection? _store;
  StreamSubscription<SrsStoreChange>? _sub;
  int _quiet = 0;
  int _loud = 0;
  int _noPush = 0;
  final Set<SrsDataKind> _owed = <SrsDataKind>{};

  /// 上一次叫醒计数类（[SrsDataKind.stats]）时库的「此刻」：到期数、今日已学按 SRS 日算，过了翻日就不再是今天的。
  int? _countsAt;
  bool _disposed = false;

  @override
  SrsChangeTicks build() {
    ref.listen<AsyncValue<SrsCollection?>>(srsCollectionProvider, (
      AsyncValue<SrsCollection?>? previous,
      AsyncValue<SrsCollection?> next,
    ) {
      if (next.hasValue) _attach(next.value);
    }, fireImmediately: true);
    ref.onDispose(() {
      _disposed = true;
      unawaited(_sub?.cancel());
    });
    return const SrsChangeTicks();
  }

  void _attach(SrsCollection? store) {
    if (identical(store, _store)) return;
    final bool replaced = _store != null;
    unawaited(_sub?.cancel());
    _store = store;
    _sub = store?.changes.listen(_onChange);
    _countsAt = store?.now().$1;
    // 换了一份库（切配置 / 关模块再开）：订阅方手里的都是旧库的数据。第一次挂上不算（还没人读过）。
    if (replaced) _bump(SrsDataKind.values.toSet());
  }

  /// [kinds] 各跳一次。
  void _bump(
    Set<SrsDataKind> kinds, {
    bool live = true,
    bool localWrite = false,
  }) {
    if (kinds.contains(SrsDataKind.stats)) _countsAt = _store?.now().$1;
    state = SrsChangeTicks(
      kinds: <SrsDataKind, int>{
        ...state.kinds,
        for (final SrsDataKind k in kinds) k: (state.kinds[k] ?? 0) + 1,
      },
      live: live ? state.live + 1 : state.live,
      localWrite: localWrite ? state.localWrite + 1 : state.localWrite,
    );
  }

  /// 一条事件碰了哪几类。
  static Set<SrsDataKind> _kindsOf(SrsStoreChange change) => <SrsDataKind>{
    SrsDataKind.landed,
    if (change.content || change.binding) SrsDataKind.content,
    if (change.structure || change.binding) SrsDataKind.structure,
    if (change.stats || change.binding) SrsDataKind.stats,
    if (change.rwkv || change.binding) SrsDataKind.rwkv,
  };

  void _onChange(SrsStoreChange change) {
    if (_disposed) return;
    final bool local = change.needsPush;
    // 「自己这个会话的写入」：本机写入，或远程复习会话里发给主机的写入（远程库的事件来源都是 remote）。
    final bool own = local || change.origin == SrsChangeOrigin.remote;
    final bool hold = own && _quiet > 0 && _loud == 0;
    final Set<SrsDataKind> kinds = _kindsOf(change);
    final bool data = kinds.length > 1;
    if (hold) {
      // 只是界面状态的写入（`quietly(push: false)`）不欠重读：那一行已经按本地覆盖画好了。
      if (_noPush == 0) _owed.addAll(kinds);
    } else {
      // 这几类的列表这一条就重读了：之前欠的也就一并还了。
      _owed.removeAll(kinds);
    }
    _bump(
      hold ? const <SrsDataKind>{} : kinds,
      live: data && !(hold && _noPush > 0),
      localWrite: local && _noPush == 0,
    );
    if (!hold && !kinds.contains(SrsDataKind.stats)) {
      unawaited(_wakeCountsOnNewDay());
    }
  }

  /// 计数类上次被叫醒之后翻过了 SRS 日就补叫一次：这条事件（查词、收起牌组）没改复习数据，但到期数、今日已学已经是
  /// 昨天的（app 开着过夜，第二天先查词、还没复习）。
  Future<void> _wakeCountsOnNewDay() async {
    final SrsCollection? store = _store;
    if (store == null) return;
    try {
      final SrsDayContext day = await store.dayContext();
      final int? since = _countsAt;
      if (_disposed || since == null || !identical(store, _store)) return;
      if (day.dayIndexOf(since) == day.dayIndexOf(store.now().$1)) return;
      _bump(const <SrsDataKind>{SrsDataKind.stats});
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsStoreChangeFeed.newDay', e, stack);
    }
  }

  /// 跑 [body]；期间落下的本机写入只记互联推送，不让列表重读（欠一次，[settle] 时补）。见类注释。
  ///
  /// [push] 为 false：连互联推送也不单为它触发，也不欠重读——只用于纯界面状态的写入（牌组收起 / 展开：那一行
  /// 已按本地覆盖画好，状态随下一次别的写入 / 定时同步带走）。
  Future<T> quietly<T>(Future<T> Function() body, {bool push = true}) async {
    _quiet++;
    if (!push) _noPush++;
    try {
      return await body();
    } finally {
      // 库在独占区收尾发事件、先于写入方法返回；事件经广播流晚一个微任务送到，这里让它先到。
      await null;
      _quiet--;
      if (!push) _noPush--;
    }
  }

  /// [quietly] 里的一段写入 [body] 不压：它改了列表上看得见的内容（复习时编辑字段），列表此刻就该重读。
  ///
  /// 「压不压」按写入发生在哪一段里定，不按事件送到的先后——库的事件比写入方法的返回晚一个微任务送到，
  /// 写完再回头补发（`settle()`）会补在事件之前、被随后到的事件又压回去。
  Future<T> loudly<T>(Future<T> Function() body) async {
    _loud++;
    try {
      return await body();
    } finally {
      // 同 [quietly]：让这段写入的事件先送到。
      await null;
      _loud--;
    }
  }

  /// 把 [quietly] 欠下的那一次重读补发（没欠就什么也不做）。
  ///
  /// [resurfaced]：被盖住的列表回到屏上了（复习页退出）——没欠也发一次计数类的：到期数随时间走，一轮复习下来库没变
  /// 它也可能变了。
  void settle({bool resurfaced = false}) {
    if (_disposed || (_owed.isEmpty && !resurfaced)) return;
    final Set<SrsDataKind> kinds = <SrsDataKind>{
      ..._owed,
      if (resurfaced) ...<SrsDataKind>{SrsDataKind.stats, SrsDataKind.landed},
    };
    _owed.clear();
    _bump(kinds);
  }

  /// 库之外的东西让本机库变了、而激活副本此后没发过命令（Android 辅助进程经原生转交之外的路径、别的副本对象
  /// 写了同一个 profile）：让库自己去认（[SrsDbStore.checkForChanges]），认出来的变化照常经事件流回来。
  ///
  /// [writtenLocally]：调用方知道那是本机写的（本机后台 isolate 里的导入 / 搬迁），认出来的变化要推给别的设备。
  void checkStore({bool writtenLocally = false}) => _store?.checkForChanges(
    unattributed: writtenLocally
        ? SrsChangeOrigin.local
        : SrsChangeOrigin.external,
  );

  /// 同步一轮说它带来了变化。库里的变化库自己已经报了（来源 pulled）；这里兜的是库外的那部分——下载到的媒体
  /// 文件：卡片上的图 / 音频此刻才有，列表与卡面要重读，而库没有变。
  void syncRoundChanged() {
    if (_disposed) return;
    _bump(SrsDataKind.values.toSet());
  }

  /// 测试：当成库发了一条事件（假库不发事件时用）。
  @visibleForTesting
  void debugEmit([
    SrsStoreChange change = const SrsStoreChange.everything(
      SrsChangeOrigin.local,
    ),
  ]) => _onChange(change);
}

/// 见 [SrsStoreChangeFeed]。
final NotifierProvider<SrsStoreChangeFeed, SrsChangeTicks>
srsStoreChangeFeedProvider =
    NotifierProvider<SrsStoreChangeFeed, SrsChangeTicks>(
      SrsStoreChangeFeed.new,
    );

/// [srsStoreChangeFeedProvider] 里 [kinds] 任一类的重读信号（单调递增，只读）。没有递增它的入口——写入方写库即可。
Provider<int> _srsKindProvider(Set<SrsDataKind> kinds) =>
    Provider<int>(_srsKindTick(kinds));

int Function(Ref ref) _srsKindTick(Set<SrsDataKind> kinds) =>
    (Ref ref) => ref.watch(
      srsStoreChangeFeedProvider.select((SrsChangeTicks t) => t.sumOf(kinds)),
    );

const Set<SrsDataKind> _kContentKinds = <SrsDataKind>{SrsDataKind.content};
const Set<SrsDataKind> _kStructureKinds = <SrsDataKind>{SrsDataKind.structure};
const Set<SrsDataKind> _kStatsKinds = <SrsDataKind>{
  SrsDataKind.stats,
  SrsDataKind.rwkv,
};
const Set<SrsDataKind> _kDeckCountsKinds = <SrsDataKind>{
  SrsDataKind.structure,
  SrsDataKind.stats,
  SrsDataKind.rwkv,
};
const Set<SrsDataKind> _kLandedKinds = <SrsDataKind>{SrsDataKind.landed};

/// 只读内容的（冲突 / 待裁决 / 迁移角标、绑定状态、捐赠排除名单）：评分、收起牌组、查词都不叫醒它们。
final Provider<int> srsContentRevisionProvider = _srsKindProvider(
  _kContentKinds,
);

/// 只读牌组树与笔记类型的（制卡落点选项）。
final Provider<int> srsStructureRevisionProvider = _srsKindProvider(
  _kStructureKinds,
);

/// 只读复习统计的（首页统计、今日已复习、每卡用时、统计页）。RWKV 分数变了可提取度也跟着变。
final Provider<int> srsStatsRevisionProvider = _srsKindProvider(_kStatsKinds);

/// 牌组列表的行与到期计数、显示中的卡（复习页）：除了只落查词日志这类写入，什么变了都要看。
final Provider<int> srsDeckCountsRevisionProvider = _srsKindProvider(
  _kDeckCountsKinds,
);

/// 任何落库（含每次查词的日志）都跳。列表 / 计数不订它，订上面按类别的几个（`srs_store_change_feed_test` 守卫，
/// 例外要写明理由）：查词、本机簿记不改变它们读的任何东西。
final Provider<int> srsRevisionProvider = _srsKindProvider(_kLandedKinds);

/// 复习数据变了，**含**复习页自己压着的写入（评分）：伴屏的摘要在复习途中也要跟着走。
final Provider<int> srsLiveRevisionProvider = Provider<int>(_srsLiveTick);

int _srsLiveTick(Ref ref) =>
    ref.watch(srsStoreChangeFeedProvider.select((SrsChangeTicks t) => t.live));

/// 自带 ProviderScope 的远程复习会话：变更流与由它派生的每个信号都换成作用域自己的一份（只覆写流的话，派生的几个
/// 还读根容器里本机库的那份）。新加派生信号时加进这里（守卫同上）。
List<Override> srsChangeFeedScopeOverrides() => <Override>[
  srsStoreChangeFeedProvider.overrideWith(SrsStoreChangeFeed.new),
  srsContentRevisionProvider.overrideWith(_srsKindTick(_kContentKinds)),
  srsStructureRevisionProvider.overrideWith(_srsKindTick(_kStructureKinds)),
  srsStatsRevisionProvider.overrideWith(_srsKindTick(_kStatsKinds)),
  srsDeckCountsRevisionProvider.overrideWith(_srsKindTick(_kDeckCountsKinds)),
  srsRevisionProvider.overrideWith(_srsKindTick(_kLandedKinds)),
  srsLiveRevisionProvider.overrideWith(_srsLiveTick),
  srsLocalWriteProvider.overrideWith(_srsLocalWriteTick),
];

int _srsLocalWriteTick(Ref ref) => ref.watch(
  srsStoreChangeFeedProvider.select((SrsChangeTicks t) => t.localWrite),
);

/// 本机写了要推给别的设备的数据（单调递增，只读）：互联快速通道（`srs_app_runtime.dart`）订阅它。查词日志也要推。同步拉入的变更不跳；复习页自己的写入照跳（[SrsStoreChangeFeed.quietly] 只压列表重读）。
final Provider<int> srsLocalWriteProvider = Provider<int>(_srsLocalWriteTick);

/// 删牌组的执行与进度（BUG-3543 的分块删除）：app 级，不随牌组列表页销毁。
///
/// 以前进度 notifier 与「删完重读」都挂在牌组列表页的 State 上；复习 tab 不常驻，删除途中
/// 切走 tab 页面就被销毁——debug 下往已销毁的 notifier 写进度抛断言、从分块循环里冒出来
/// 把删除停在一半；release 下 `if (mounted)` 把重读跳过，列表缓存里一直留着已删的牌组。
/// 现在删除由本控制器跑完：进度 notifier 归控制器所有，页面只订阅；删完（或失败）一律让
/// 列表重读，与页面在不在无关。
class SrsDeckDeleteController extends ChangeNotifier {
  SrsDeckDeleteController({required void Function() onDataChanged})
    : _onDataChanged = onDataChanged;

  final void Function() _onDataChanged;

  /// 正在删（或已删完、列表还没重读掉它）的牌组 → 进度（0–1；null = 还不知道总数）。
  final Map<String, ValueNotifier<double?>> _deleting =
      <String, ValueNotifier<double?>>{};

  /// 已经删完、等列表重读的牌组。
  final Set<String> _deleted = <String>{};
  bool _disposed = false;

  /// 正在删的牌组及其进度（子牌组随父牌组一起显示删除中，由页面按层级查）。
  Map<String, ValueListenable<double?>> get deleting =>
      Map<String, ValueListenable<double?>>.unmodifiable(_deleting);

  /// 这个牌组是否在删（删完、等重读的也算：行保持删除中，直到列表里没有它）。
  bool isDeleting(String deckId) => _deleting.containsKey(deckId);

  /// 删一个牌组（连同子牌组，见 `SrsDbStore.deleteDeck`；[deleteCards] 为真时连卡片一起删）。
  /// 同一个牌组已经在删时直接返回。
  /// 失败原样抛出（调用方记日志）；成功或失败都让列表重读（失败也可能已提交了前几块）。
  ///
  /// [purge]（只在 [deleteCards] 时有意义；null = 不清除）：删完立刻彻底清除这些笔记（v2 `Purge` 操作，各设备一起
  /// 清内容）与不再被引用的媒体（[mediaRoot]），不可恢复（见 srs_purge.dart）；它的值 = 安全重建之后保留着的旧库里清不清。
  /// 返回还有几份旧库没清（调用方提示用户）。
  @useResult
  Future<int> delete(
    SrsDbStore store,
    String deckId, {
    bool deleteCards = false,
    SrsPurgeKept? purge,
    Directory? mediaRoot,
  }) async {
    if (_disposed || _deleting.containsKey(deckId)) return 0;
    final ValueNotifier<double?> progress = ValueNotifier<double?>(null);
    _deleting[deckId] = progress;
    _notify();
    try {
      final List<String> deletedNotes = await store.deleteDeck(
        deckId,
        deleteCards: deleteCards,
        onProgress: (int done, int total) {
          if (!_disposed && total > 0) progress.value = done / total;
        },
      );
      int kept = 0;
      if (purge != null && deletedNotes.isNotEmpty) {
        kept = (await srsPurgeNotesNow(
          store,
          deletedNotes,
          mediaRoot: mediaRoot,
          kept: purge,
        )).keptLibraries;
      }
      _deleted.add(deckId);
      return kept;
    } catch (_) {
      if (identical(_deleting[deckId], progress)) {
        _deleting.remove(deckId);
        progress.dispose();
      }
      _notify();
      rethrow;
    } finally {
      if (!_disposed) _onDataChanged();
    }
  }

  /// 重读回来的列表里已经没有的、删完的牌组：撤掉删除中状态。不发通知——由正在用这份新
  /// 列表建界面的页面调用，它这一帧本来就按新列表画（列表里没有这些行）。
  void pruneDeleted(Iterable<String> presentDeckIds) {
    if (_deleted.isEmpty) return;
    final Set<String> present = presentDeckIds.toSet();
    for (final String id in _deleted.toList()) {
      if (present.contains(id)) continue;
      _deleted.remove(id);
      // 旧行若还挂着监听，卸载时对已销毁的 notifier 调 removeListener 是允许的。
      _deleting.remove(id)?.dispose();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final ValueNotifier<double?> n in _deleting.values) {
      n.dispose();
    }
    _deleting.clear();
    super.dispose();
  }
}

/// 进程内唯一的删牌组控制器（根容器里常驻，不随页面销毁）。
final Provider<SrsDeckDeleteController> srsDeckDeleteControllerProvider =
    Provider<SrsDeckDeleteController>((Ref ref) {
      final SrsDeckDeleteController c = SrsDeckDeleteController(
        // 删除的每一块都经库落下、库自己发事件；这里兜的是「删失败 / 什么也没删」时让列表把乐观隐藏的行放回来。
        onDataChanged: () => ref.invalidate(srsDeckListProvider),
      );
      ref.onDispose(c.dispose);
      return c;
    });

/// 牌组列表数据（牌组行）。同步冲突数另见 [srsConflictCountProvider]。
class SrsDeckListData {
  const SrsDeckListData({
    required this.store,
    required this.decks,
    this.revision = 0,
  });

  final SrsDbStore store;
  final List<SrsDeckSummary> decks;

  /// 开始读这份数据时 store 的修订号（[SrsDbStore.revision]）：≥ 某次写入完成时的修订号 = 这份
  /// 数据一定反映了那次写入（牌组列表据此撤掉收起 / 展开的本地覆盖）。
  final int revision;

  int get totalCards => _sumRoots((SrsDeckSummary d) => d.totalCards);

  /// 今日新卡 / 学习中 / 到期：顶层牌组行上的计数之和（顶层行已含全部子牌组，
  /// 与牌组列表显示的数字同一口径；首页复习条读这三个）。
  int get todayNew => _sumRoots((SrsDeckSummary d) => d.newCount);
  int get todayLearn => _sumRoots((SrsDeckSummary d) => d.learnCount);
  int get todayReview => _sumRoots((SrsDeckSummary d) => d.reviewCount);

  /// 今天还有没有可复习的卡（三种计数任一非零）。
  bool get hasWorkToday => todayNew + todayLearn + todayReview > 0;

  /// 有顶层牌组的到期数因 RWKV 还没准备好而不全（[SrsDeckSummary.rwkvPending]）：[todayReview] 的 0 不代表
  /// 「今天复习完了」，首页显示「准备中」。
  bool get rwkvPending =>
      decks.any((SrsDeckSummary d) => d.depth == 0 && d.rwkvPending);

  /// 「开始复习」落到的牌组：按牌组列表顺序第一个还有待复习卡（或到期数在等 RWKV）的顶层牌组；没有时为
  /// null。等 RWKV 的牌组进复习页会看到准备进度，就绪后自动出卡。
  SrsDeckSummary? get firstRootWithWork {
    for (final SrsDeckSummary d in decks) {
      if (d.depth == 0 &&
          (d.newCount + d.learnCount + d.reviewCount > 0 || d.rwkvPending)) {
        return d;
      }
    }
    return null;
  }

  int _sumRoots(int Function(SrsDeckSummary d) pick) => decks.fold<int>(
    0,
    (int sum, SrsDeckSummary d) => d.depth == 0 ? sum + pick(d) : sum,
  );
}

/// 牌组列表实际显示哪些牌组：照 Anki 的惯例把**空的默认牌组**藏起来。
///
/// 默认牌组不能删（制卡 / 导入 / 删牌组时卡片都以它为兜底落点，见
/// `SrsDbStore.deleteDeck`），但它常年空着摆在列表顶上又删不掉。Anki 的做法
/// （rslib `decks/tree.rs` 的 `hide_default_deck`）：默认牌组里没有卡、也没有
/// 子牌组时不显示；唯一的顶层牌组就是它时照常显示（不然列表是空的，也没处加卡）。
/// 只影响牌组列表页；选牌组的对话框、移卡、制卡目标照常能选到它。
List<SrsDeckSummary> srsVisibleDecks(
  List<SrsDeckSummary> decks, {
  required String defaultDeckId,
}) {
  final SrsDeckSummary? def = decks
      .where((SrsDeckSummary d) => d.deck.id == defaultDeckId)
      .firstOrNull;
  if (def == null || def.totalCards > 0) return decks;
  final String childPrefix = '${def.fullName}::';
  final bool hasChildren = decks.any(
    (SrsDeckSummary d) => d.fullName.startsWith(childPrefix),
  );
  if (hasChildren) return decks;
  final bool onlyTopLevel =
      def.depth == 0 &&
      !decks.any((SrsDeckSummary d) => d.depth == 0 && d != def);
  if (onlyTopLevel) return decks;
  return <SrsDeckSummary>[
    for (final SrsDeckSummary d in decks)
      if (d != def) d,
  ];
}

/// 牌组列表（订阅 [srsDeckCountsRevisionProvider]，写操作后自动重读）。模块关着时为 null。
///
/// 只读牌组行：同步冲突数是另一个 provider（[srsConflictCountProvider]）。以前两者合在一个
/// Future 里，新建 / 改名牌组后列表要等冲突扫描（读回并解析全部修改记录）跑完才换成新数据，
/// 新牌组迟迟不出现（BUG-3548）。
final FutureProvider<SrsDeckListData?>
srsDeckListProvider = FutureProvider<SrsDeckListData?>((Ref ref) async {
  ref.watch(srsDeckCountsRevisionProvider);
  SrsOpLedger.mark('deck_list');
  final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
  if (store == null) return null;
  final int revision = store.revision;
  // 计数之前本库的 RWKV 服务是否已就绪：之后拿到的服务已就绪、而这次计数时还没有，说明就绪落在计数途中，要重读。
  final bool readyBefore = store.rwkv?.ready ?? false;
  final List<SrsDeckSummary> decks = srsVisibleDecks(
    await store.deckSummaries(),
    defaultDeckId: store.defaultDeckId,
  );
  // RWKV 牌组的到期数在等 RWKV（[SrsDeckSummary.rwkvPending]）：RWKV 就绪不是 store 的写入，不推进
  // [srsDeckCountsRevisionProvider]，这里自己等它就绪再重读，列表 / 首页的「准备中」才会换成真实计数。
  // 不在这里 await 服务：启动时库先交出、服务后挂（[SrsDbStore.hostsRwkv]），等它会让列表一直转圈；先交出
  // 「准备中」，服务到了再订阅（远程复习时是主机的状态，[srsRwkvStatusProvider]）。
  if (decks.any((SrsDeckSummary d) => d.rwkvPending)) {
    bool disposed = false;
    StreamSubscription<SrsRwkvStatus>? sub;
    ref.onDispose(() {
      disposed = true;
      unawaited(sub?.cancel());
    });
    unawaited(
      ref.read(srsRwkvStatusProvider.future).then<void>(
        (SrsRwkvStatusSource? rwkv) {
          if (disposed || rwkv == null) return;
          sub = rwkv.statusChanges
              .where((SrsRwkvStatus s) => s.phase == SrsRwkvPhase.ready)
              .listen((_) => ref.invalidateSelf());
          // 计数途中就已就绪（事件在订阅之前发过了）：重读一次。
          if (rwkv.ready && !readyBefore) ref.invalidateSelf();
        },
        onError: (Object e, StackTrace stack) =>
            ErrorLogService.instance.log('srsDeckListProvider.rwkv', e, stack),
      ),
    );
  }
  return SrsDeckListData(store: store, decks: decks, revision: revision);
});

/// 是否显示旧 Lapis 迁移提醒（读写偏好 [kSrsLapisMigrationReminderPrefKey]）。
final StateProvider<bool> srsLapisMigrationReminderProvider =
    StateProvider<bool>((Ref ref) {
      final AppModel app = ref.read(appProvider);
      return app.prefsRepo.getPref(
            kSrsLapisMigrationReminderPrefKey,
            defaultValue: true,
          ) !=
          false;
    });

/// 关掉旧 Lapis 迁移提醒（「不再提醒」）：立即生效并落偏好。
Future<void> dismissSrsLapisMigrationReminder(WidgetRef ref) async {
  ref.read(srsLapisMigrationReminderProvider.notifier).state = false;
  final AppModel app = ref.read(appProvider);
  await app.prefsRepo.setPref(kSrsLapisMigrationReminderPrefKey, false);
}

/// 回应「每日上限单位改缺省」的提醒（拍板台 pr3460：给旧的提醒，不取消就改成作答次数）：给每个存量牌组
/// （[SrsDbStore.limitUnitLegacyDecks]）明写 [unit]（「保持按卡片数」= cards，「按作答次数」= reviews）。一次批量写入
/// （一个事务），写过的牌组不再提醒；修改记录照常同步，别的设备上同一批牌组也不再提醒。
Future<void> settleSrsLegacyLimitUnit(
  SrsCollection store,
  SrsLimitUnit unit,
) async {
  final List<String> decks = (await store.limitUnitLegacyDecks()).toList()
    ..sort();
  if (decks.isEmpty) return;
  await store.editFieldsBatch(<SrsFieldChange>[
    for (final String d in decks)
      SrsFieldChange(
        SrsEntityKind.deck,
        d,
        SrsFieldKeys.deckLimitUnit,
        unit.wire,
      ),
  ]);
}

/// 一个整库计数在某个 store 内容指纹下的结果（[_srsMemoByContent]）。
class _SrsContentMemo {
  const _SrsContentMemo(this.fingerprint, this.value);

  final String fingerprint;
  final Future<int> value;
}

final Expando<_SrsContentMemo> _lapisPendingMemo = Expando<_SrsContentMemo>(
  'srsLegacyLapisPending',
);
final Expando<_SrsContentMemo> _conflictCountMemo = Expando<_SrsContentMemo>(
  'srsConflictCount',
);
final Expando<_SrsContentMemo> _limitUnitLegacyMemo = Expando<_SrsContentMemo>(
  'srsLimitUnitLegacy',
);

/// 按 [SrsDbStore.contentFingerprint] 复用 [compute] 的结果：指纹没变（这期间只落了复习日志 /
/// 界面状态类修改记录）时直接给上次的 Future，不再扫库。以前每评一张卡重读信号
/// 递增，被复习页盖住的牌组列表就把同步冲突（对全部修改记录分组）、旧 Lapis 迁移提醒各重扫一遍。
///
/// 指纹在开始算**之前**取：算的途中有写入落库，存下的是旧指纹，下次照样重算。失败不缓存（原样
/// 抛给 provider，下次重试）。
///
/// 本机评分只落日志、不变内容指纹；别的设备的复习日志并进来（同步收段 / 导入）时内核把刷新键整份作废，内容指纹跟着变
/// （`gen4/cmd/sync.rs` `Tally::all()`）——取决于旧复习日志的计数（[srsLimitUnitLegacyCountProvider]）也会重算。
Future<int> _srsMemoByContent(
  Expando<_SrsContentMemo> memo,
  SrsDbStore store,
  Future<int> Function() compute,
) {
  final String fingerprint = store.contentFingerprint;
  final _SrsContentMemo? hit = memo[store];
  if (hit != null && hit.fingerprint == fingerprint) return hit.value;
  final Future<int> value = compute();
  final _SrsContentMemo entry = _SrsContentMemo(fingerprint, value);
  memo[store] = entry;
  value.then<void>(
    (_) {},
    onError: (Object _) {
      if (identical(memo[store], entry)) memo[store] = null;
    },
  );
  return value;
}

/// 还能迁到 Fushi 卡片的旧 Lapis 笔记 + 可补迁遗漏字段的笔记，合计（牌组列表的迁移提醒）。
/// 提醒关着时不算（不为看不见的提示扫库）。内容没变时复用上次结果（[_srsMemoByContent]）。
/// 当前 profile 的集合绑定状态（内核持有，见 srs_collection_binding.dart；这里只是每次修订号变化时现读一次）。
/// 复习页据此提示「还没加入同步位置上已有的复习数据」（`provisional`）。
final FutureProvider<SrsCollectionBinding?> srsCollectionBindingProvider =
    FutureProvider<SrsCollectionBinding?>((Ref ref) async {
      ref.watch(srsContentRevisionProvider);
      final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
      return store?.collectionBinding();
    });

final FutureProvider<int> srsLegacyLapisPendingProvider = FutureProvider<int>((
  Ref ref,
) async {
  ref.watch(srsContentRevisionProvider);
  if (!ref.watch(srsLapisMigrationReminderProvider)) return 0;
  final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
  if (store == null) return 0;
  return _srsMemoByContent(_lapisPendingMemo, store, () async {
    final ({int migratable, int backfill}) pending = await store
        .legacyLapisPendingCounts();
    return pending.migratable + pending.backfill;
  });
});

/// 本机升级到懂每日上限单位的版本之前就在用、还没写过单位的牌组数（[SrsDbStore.limitUnitLegacyDecks]，牌组页的一次性
/// 提醒）。复用上次结果（[_srsMemoByContent]）：它只取决于牌组设置与本机升级之前的复习，本机评分只落升级之后的日志，
/// 不会变；升级之前的复习只可能随别的设备的事件并进来，那时内容指纹跟着变。
final FutureProvider<int> srsLimitUnitLegacyCountProvider = FutureProvider<int>(
  (Ref ref) async {
    ref.watch(srsContentRevisionProvider);
    final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
    if (store == null) return 0;
    return _srsMemoByContent(
      _limitUnitLegacyMemo,
      store,
      () async => (await store.limitUnitLegacyDecks()).length,
    );
  },
);

/// 待处理的同步冲突（标志 / 设置类）+ 扣着的删除 + 待确认设备 + 待裁决笔记 + 可能重复的笔记组，合计（牌组列表顶栏的
/// 冲突角标）。口径与冲突页（srs_conflicts_page.dart `_load`）列出的分区一一对应：以前漏数重复笔记组，只有它时角标为 0、
/// 进页面却有内容（反馈 4cqrL4u9UI）。
/// 订阅 [srsContentRevisionProvider]；与牌组列表各自重读，互不等待。模块关着时为 0。内容没变时复用
/// 上次结果（[_srsMemoByContent]）：评分只落日志，冲突数不可能因此变。
final FutureProvider<int> srsConflictCountProvider = FutureProvider<int>((
  Ref ref,
) async {
  ref.watch(srsContentRevisionProvider);
  SrsOpLedger.mark('conflict_count');
  final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
  if (store == null) return 0;
  return _srsMemoByContent(
    _conflictCountMemo,
    store,
    () async => (await store.attentionCounts()).total,
  );
});

/// 等 store 就绪（页面动作里用）。
///
/// null 只表示「这里没有复习库」：模块关着，或存储此刻不可用（非主进程在主进程完成首次搬迁之前，见
/// [srsStorageProvider]）。**打开失败原样抛出**——以前在这里吞掉记日志、返回 null，复习页于是报「排程内核
/// 不可用」、操作目录报「复习库还没就绪」，真正的错误（库损坏、升级空间不够……）只在日志里。调用方各自
/// 把它交给错误态 / 失败结果。
Future<SrsDbStore?> readSrsStore(WidgetRef ref) =>
    ref.read(srsStoreProvider.future);

/// 等复习会话的库就绪（复习会话可达的页面用；远程复习的作用域里是主机的库）。null / 抛错的含义同 [readSrsStore]。
Future<SrsCollection?> readSrsCollection(WidgetRef ref) =>
    ref.read(srsCollectionProvider.future);

/// [readSrsStore]，没有复习库就抛 [SrsUnavailableException.noStore]（页面动作 / 载入里用，交给错误边界）。
Future<SrsDbStore> requireSrsStore(WidgetRef ref) async =>
    await readSrsStore(ref) ?? (throw const SrsUnavailableException.noStore());

/// [readSrsCollection]，没有复习库就抛 [SrsUnavailableException.noStore]。
Future<SrsCollection> requireSrsCollection(WidgetRef ref) async =>
    await readSrsCollection(ref) ??
    (throw const SrsUnavailableException.noStore());

/// 错误态「重试」前调：上次打开失败时 [srsStoreProvider]（及它等的 [srsStorageProvider]）缓存着那个错误，
/// 不作废的话之后的 [readSrsStore] 只会原样拿回同一个失败。只作废失败了的那一层；已经打开好的库不动
/// （作废会让全 app 重开一遍库）。
void retrySrsStoreOpen(WidgetRef ref) {
  if (ref.exists(srsStorageProvider) && ref.read(srsStorageProvider).hasError) {
    ref.invalidate(srsStorageProvider);
  }
  if (ref.read(srsStoreProvider).hasError) ref.invalidate(srsStoreProvider);
  if (ref.read(srsCollectionProvider).hasError) {
    ref.invalidate(srsCollectionProvider);
  }
}
