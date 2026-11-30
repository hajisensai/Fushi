/// 远程复习（docs/specs/2026-11-01-srs-remote-review-design.md）：在已配对设备（互联主机）的复习库上直接刷卡。
///
/// 入口在复习首页的「已配对设备」分区（`srs_deck_home_paired.dart`，用户 2026-11-07 拍板方案 A）：每台主机一组，
/// 展开就是它的牌组树，与本机牌组同一个行组件。卡组不下载。复习页、笔记编辑、牌组设置、浏览、自定义学习都是
/// 本机复习用的同一套页面，只是跑在 [SrsRemoteCollectionScope] 这个子作用域里：`srsCollectionProvider` 换成转发到
/// 主机的 [SrsRemoteStore]，媒体换成按名字从主机补拉的缓存（[SrsRemoteMediaStore]）。所以功能与在本机复习一致。
library;

export 'package:fushi/src/pages/implementations/srs/srs_load_error.dart'
    show srsRemoteReviewErrorText;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart'
    show SrsRemoteServedProfile;
import 'package:fushi_srs/fushi_srs.dart' show FsrsEngine;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/srs/srs_app_runtime.dart';
import 'package:fushi/src/srs/srs_card_autoplay.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_remote_store_client.dart';
import 'package:fushi/src/sync/interconnect_host_client.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/video_remote_targets.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 复习首页「已配对设备」的落盘缓存（String，JSON：`{v, hosts: [{id, at, probed, decks}]}`，`decks` 是
/// [SrsRemoteWire.deckCache]）。写在 `srs_deck_home_paired.dart`。**设备本地**：描述的是这台设备配对的主机与
/// 上次看到的数字，不随备份 / 同步 / Profile 走（已登记进 `kKnownPreferenceKeys` 与
/// `SyncRepository.deviceLocalPrefKeys`）。不含凭据（只有 hostId）。
const String kSrsHomePairedCachePrefKey = 'srs_home_paired_cache';

/// 连上一台主机后的远程复习会话：转发到主机的库 + 按名字补拉的媒体缓存。
class SrsRemoteSession {
  const SrsRemoteSession({
    required this.client,
    required this.store,
    required this.media,
  });

  final SrsRemoteHostClient client;
  final SrsRemoteStore store;
  final SrsRemoteMediaStore media;
}

/// 找主机、连主机。单独成一个 provider，测试换成打到内存主机的实现。
class SrsRemoteHostConnector {
  const SrsRemoteHostConnector(this.app, this.engine);

  final AppModel app;

  /// 本机的排程内核（[SrsRemoteStore.engine]：评分在主机上算，本机这份只给在本机算的展示用）。
  final FsrsEngine engine;

  /// 互联配置在 app 库里；库还没开（启动早期 / 测试替身）时没有可用主机。
  SyncRepository? get repository =>
      app.isDatabaseOpen ? SyncRepository(app.database) : null;

  /// 本机互联配置此刻允许连的已配对主机（只读本地库，不走网络：总开关、服务端模式、启用且有凭据的条目）。
  /// 缓存了主机列表的调用方每次复用前用它对账。
  Future<List<InterconnectHostTarget>> configured() async {
    final SyncRepository? repo = repository;
    if (repo == null) return const <InterconnectHostTarget>[];
    return configuredInterconnectHostTargets(repo);
  }

  /// 探一台主机远程复习的代（默认走网络探 `/api/capabilities`，[probeSrsRemoteGeneration]）。测试替身换掉它，
  /// 「代 → 能不能接上 → 留哪些」的映射仍走真实的 [probeSrsRemoteHosts]。
  SrsRemoteGenerationProbe get generationProbe => probeSrsRemoteGeneration;

  /// [candidates] 里声明了远程复习能力的主机（走网络探 `/api/capabilities`）：hostId → 能不能接上
  /// （[probeSrsRemoteHosts]）。没应答、没有远程复习的不在结果里；代对不上的在，界面标明该升级哪边。
  Future<Map<String, SrsRemoteHostCompat>> probeHosts(
    List<InterconnectHostTarget> candidates,
  ) async {
    final SyncRepository? repo = repository;
    if (repo == null || candidates.isEmpty) {
      return const <String, SrsRemoteHostCompat>{};
    }
    return probeSrsRemoteHosts(repo, candidates, probe: generationProbe);
  }

  /// 复习首页「已配对设备」的落盘缓存（[kSrsHomePairedCachePrefKey]）；库还没开时 null（之后再读）。
  String? readHomeCache() {
    if (!app.isDatabaseOpen) return null;
    final Object? raw = app.prefsRepo.getPref(
      kSrsHomePairedCachePrefKey,
      defaultValue: '',
    );
    return raw is String ? raw : '';
  }

  /// 写回 [readHomeCache] 读的那份；空串 = 没有缓存。库没开时不写。
  Future<void> writeHomeCache(String value) async {
    if (!app.isDatabaseOpen) return;
    await app.prefsRepo.setPref(kSrsHomePairedCachePrefKey, value);
  }

  /// 首页缓存的时间戳与探测有效期用的时钟（测试换成可拨的）。
  DateTime now() => DateTime.now();

  /// 本机当前配置的 profile uid：主机提供几份 profile 时直接打开同一份（见 [SrsRemoteStore.connect]）。
  Future<String?> _localProfileUid() async {
    if (!app.isDatabaseOpen) return null;
    try {
      return await app.database.profileUidOf(
        await app.database.resolveActiveProfileId(),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('SrsRemoteReview.localProfile', e, stack);
      return null;
    }
  }

  /// 连上 [target]：握手拿到主机的 profile，失败抛 [InterconnectHostError]。主机提供几份 profile 又没有
  /// 本机这份时交给 [chooseProfile] 让用户选，用户取消抛 [SrsRemoteProfileChoiceCancelled]。
  Future<SrsRemoteSession> open(
    InterconnectHostTarget target, {
    SrsRemoteProfileChooser? chooseProfile,
  }) async {
    final SyncRepository? repository = this.repository;
    if (repository == null) {
      throw StateError('app database is closed');
    }
    final SrsRemoteHostClient client = SrsRemoteHostClient(
      repository: repository,
      peer: target.peer,
    );
    final SrsRemoteMediaStore media = SrsRemoteMediaStore(
      SrsRemoteMediaStore.directoryFor(
        await AppPaths.tempRootDirectory(),
        target.hostId,
      ),
      client,
    );
    final SrsRemoteStore store = await SrsRemoteStore.connect(
      client,
      engine: engine,
      preferProfile: await _localProfileUid(),
      chooseProfile: chooseProfile,
      prefetchMedia: media.prefetch,
    );
    return SrsRemoteSession(client: client, store: store, media: media);
  }
}

/// 主机提供几份 profile 时让用户选一份；返回 null = 用户取消。
typedef SrsRemoteProfileChooser =
    Future<String?> Function(List<SrsRemoteServedProfile> profiles);

/// 「选择复习库」对话框（[SrsRemoteProfileChooser] 的界面实现）。
Future<String?> showSrsRemoteProfileChoice(
  BuildContext context,
  List<SrsRemoteServedProfile> profiles,
) {
  return showFushiChoiceDialog<String>(
    context: context,
    title: t.srs_remote_review_choose_profile,
    message: t.srs_remote_review_choose_profile_hint,
    icon: FushiIcons.profiles,
    options: <FushiChoiceOption<String>>[
      for (final SrsRemoteServedProfile p in profiles)
        FushiChoiceOption<String>(
          value: p.uid,
          label: p.name.isEmpty ? t.srs_remote_review_profile_unnamed : p.name,
          subtitle: t.srs_remote_review_profile_notes(n: p.notes),
        ),
    ],
  );
}

final Provider<SrsRemoteHostConnector> srsRemoteHostConnectorProvider =
    Provider<SrsRemoteHostConnector>(
      (Ref ref) => SrsRemoteHostConnector(
        ref.watch(appProvider),
        ref.watch(srsEngineProvider),
      ),
    );

/// 把主机上的复习库装进子作用域：作用域里的复习页 / 笔记编辑 / 牌组设置 / 浏览读写的都是主机的库。
///
/// Riverpod 的子作用域只替换被覆盖的 provider：读了 `srsCollectionProvider` 的派生 provider 若不在这里重建，
/// 读到的仍是根容器（本机）的库，所以凡是可达页面用到的派生 provider 都在这里一并覆盖：
/// - 媒体库与音频出口（卡面 / 原生 Fushi 卡片 / `[sound:]` 播放都经它们读媒体）；
/// - RWKV 服务与 app 运行时置空：RWKV 与参数优化在主机上跑，本机的那份不碰主机的库；「等 RWKV」的状态换成
///   主机的（进度 / 错误 / 就绪后重排 / 重试都经主机）；
/// - 修订号是作用域自己的：远程写入只叫醒作用域里的页面，不触发本机复习库的互联推送。
class SrsRemoteCollectionScope extends StatelessWidget {
  const SrsRemoteCollectionScope({
    super.key,
    required this.store,
    required this.media,
    required this.child,
  });

  final SrsRemoteStore store;
  final SrsRemoteMediaStore media;
  final Widget child;

  @override
  Widget build(BuildContext context) => ProviderScope(
    overrides: <Override>[
      // 会话的库换成主机的；作用域里没有本机库（读 srsStoreProvider 得 null）。
      ...srsCollectionScopeOverrides(store),
      srsMediaStoreProvider.overrideWith((Ref ref) => media),
      srsCardAudioOutputProvider.overrideWith(srsDefaultCardAudioOutput),
      srsRwkvServiceProvider.overrideWith((Ref ref) => null),
      srsRwkvStatusProvider.overrideWith((Ref ref) => store.hostRwkv),
      srsAppRuntimeProvider.overrideWith((Ref ref) => null),
      // 变更流也是作用域自己的：订阅远程库（写操作成功后它自己合成事件），不与本机库的流相混。
      srsStoreChangeFeedProvider.overrideWith(SrsStoreChangeFeed.new),
      srsRevisionProvider.overrideWith(srsDataTickOf),
      srsLocalWriteProvider.overrideWith(srsLocalWriteTickOf),
      // 「正在复习」的计数也是作用域自己的：本机 runtime 只按本机的复习页批量推送、给参数优化让路。
      srsActiveReviewSessionsProvider.overrideWith(
        (Ref ref) => ValueNotifier<int>(0),
      ),
    ],
    child: child,
  );
}
