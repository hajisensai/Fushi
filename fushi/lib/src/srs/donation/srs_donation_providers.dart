/// 复习历史捐赠的 provider：首页横幅判据、服务端捐赠状态、偏好刷新信号、HTTP 客户端。
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/srs/apkg/srs_donation_export.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/srs/donation/srs_donation_client.dart';
import 'package:fushi/src/srs/donation/srs_donation_content_recipient.dart';
import 'package:fushi/src/srs/donation/srs_donation_eligibility.dart';
import 'package:fushi/src/srs/donation/srs_donation_exclusions.dart';
import 'package:fushi/src/srs/donation/srs_donation_flow.dart';
import 'package:fushi/src/srs/srs_home_stats.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 捐赠偏好写完后递增：横幅判据重算。
final StateProvider<int> srsDonationPrefsRevisionProvider = StateProvider<int>(
  (Ref ref) => 0,
);

/// 捐赠接口客户端（测试里覆盖成 MockClient 版）。
final Provider<SrsDonationClient> srsDonationClientProvider =
    Provider<SrsDonationClient>((Ref ref) => SrsDonationClient());

/// 一份算好的捐赠预览，记着它是哪个 profile、哪一版库内容（[SrsDbStore.contentFingerprint]）算出来的。
typedef SrsDonationPreviewSnapshot = ({
  String profileUid,
  String fingerprint,
  SrsDonationPreview preview,
});

/// 上一次算好的捐赠预览：库内容没变时再进捐赠页直接用，不再后台重读全库（大库上是秒级）。
final StateProvider<SrsDonationPreviewSnapshot?>
srsDonationPreviewCacheProvider = StateProvider<SrsDonationPreviewSnapshot?>(
  (Ref ref) => null,
);

/// 待补传附加文件的根（测试覆盖成临时目录）。
final Provider<Future<Directory> Function()> srsDonationPendingRootProvider =
    Provider<Future<Directory> Function()>((Ref ref) => srsDonationPendingRoot);

/// 排除名单的待办变了（多一条 / 做完一条）：[srsDonationPurgePendingProvider] 重读。
final StateProvider<int> _srsDonationPurgeRevision = StateProvider<int>(
  (Ref ref) => 0,
);

/// 排除名单的唯一写入口与「名单一变就删服务端旧内容」的待办（[SrsDonationExclusions]）。
final Provider<SrsDonationExclusions> srsDonationExclusionsProvider =
    Provider<SrsDonationExclusions>(
      (Ref ref) => SrsDonationExclusions(
        client: () => ref.read(srsDonationClientProvider),
        pendingRoot: () => ref.read(srsDonationPendingRootProvider),
        onPendingChanged: () =>
            ref.read(_srsDonationPurgeRevision.notifier).state++,
        onPurged: (String donorId, SrsDonationStatus status) async {
          // 状态没人看过就不为它多发一次 GET。
          if (!ref.exists(srsDonationStatusProvider)) return;
          await ref
              .read(srsDonationStatusProvider.notifier)
              .contentPurged(donorId, status);
        },
      ),
    );

/// 当前复习库的捐赠名单改过、服务端的旧内容还没删掉（离线 / 服务端出错）。
final AutoDisposeFutureProvider<bool> srsDonationPurgePendingProvider =
    FutureProvider.autoDispose<bool>((Ref ref) async {
      ref.watch(_srsDonationPurgeRevision);
      final ({String donorId, String donorKey})? id = await ref.watch(
        srsDonationIdentityProvider.future,
      );
      return id != null &&
          await ref.read(srsDonationExclusionsProvider).isPending(id.donorId);
    });

/// 捐赠导出与上传执行器（测试覆盖，不依赖真实后台导出 isolate）。
typedef SrsDonationRunner =
    Future<SrsDonationStatus> Function({
      required SrsDbStore store,
      required SrsDonationClient client,
      required String appVersion,
      required void Function(SrsDonationPhase phase) onPhase,
      SrsDonationContentPlan? content,
      SrsDonationProgress? onProgress,
      Future<Directory> Function()? tempRoot,
      Future<Directory> Function()? pendingRoot,
    });

/// 默认走 [runSrsDonation]；测试可注入挂起的 Completer 验证页面中途销毁后的收尾（BUG-5599 / BUG-6315）。
final Provider<SrsDonationRunner> srsDonationRunnerProvider =
    Provider<SrsDonationRunner>((Ref ref) => runSrsDonation);

/// [SrsDonationStatusNotifier.turnContentOff] 的结果。
typedef SrsDonationTurnOffResult = ({
  bool showDeletedToast,
  Object? deleteError,
  StackTrace? deleteStack,
});

/// [SrsDonationStatusNotifier.withdraw] 的结果。
typedef SrsDonationWithdrawResult = ({
  Object? withdrawError,
  StackTrace? withdrawStack,
});

/// 当前时刻（测试覆盖）。
final Provider<DateTime Function()> srsDonationClockProvider =
    Provider<DateTime Function()>((Ref ref) => DateTime.now);

/// 当前 profile 的捐赠偏好快照。
final Provider<SrsDonationPrefsState> srsDonationPrefsProvider =
    Provider<SrsDonationPrefsState>((Ref ref) {
      ref.watch(srsDonationPrefsRevisionProvider);
      // 切 profile 时偏好整份换掉：跟随激活配置重读。
      ref.watch(
        profileViewModelProvider.select(
          (ProfileUiState s) => s.activeProfileId,
        ),
      );
      return SrsDonationPrefs(ref.read(preferencesRepositoryProvider)).read();
    });

/// 当前 profile 在服务端的捐赠状态（GET；null = 复习库不可用）。
///
/// 这是「捐没捐过 / 捐了多少」的唯一来源：捐赠身份按 profileUid 算，换设备同一份，所以在任何设备上
/// 捐过、撤回过，别的设备一问就知道。跟随复习库（切 profile 时重取）；捐赠页上传 / 撤回成功后用
/// 写入服务端回的状态（[SrsDonationStatusNotifier] 的写流程），失败时「重试」= `ref.invalidate`。
/// 取到状态后顺手补传上次没传上的附加文件 / 内容文件（[retrySrsDonationPendingUploads]，失败不影响状态；
/// 内容文件只在用户仍选着「包含词与查词数据」时补传）。
/// 当前 profile 的捐赠身份（donorId / donorKey，由复习库的 profileUid 派生）；没有复习库为 null。
/// 状态查询与捐赠页的服务端操作（撤回、删内容文件）都从这里取，不各算一份。
final FutureProvider<({String donorId, String donorKey})?>
srsDonationIdentityProvider =
    FutureProvider<({String donorId, String donorKey})?>((Ref ref) async {
      final SrsDbStore? store = await ref.watch(srsStoreProvider.future);
      return store == null ? null : srsDonationIdentity(store.profileUid);
    });

final AsyncNotifierProvider<SrsDonationStatusNotifier, SrsDonationStatus?>
srsDonationStatusProvider =
    AsyncNotifierProvider<SrsDonationStatusNotifier, SrsDonationStatus?>(
      SrsDonationStatusNotifier.new,
    );

class SrsDonationStatusNotifier extends AsyncNotifier<SrsDonationStatus?> {
  @override
  Future<SrsDonationStatus?> build() async {
    final ({String donorId, String donorKey})? id = await ref.watch(
      srsDonationIdentityProvider.future,
    );
    if (id == null) return null;
    final SrsDonationClient client = ref.read(srsDonationClientProvider);
    // 名单改过而旧内容还没删的先补删，状态才是删完之后的。
    final SrsDonationExclusions exclusions = ref.read(
      srsDonationExclusionsProvider,
    );
    await exclusions.flush();
    final SrsDonationStatus remote = await client.status(
      donorId: id.donorId,
      donorKey: id.donorKey,
    );
    // 还有没删成的：这时补传只会被下一次补删一起删掉，留着等删完再传。
    if (await exclusions.isPending(id.donorId)) {
      await _settleReformatPrompt(remote);
      return remote;
    }
    final SrsDonationStatus status = await retrySrsDonationPendingUploads(
      client: client,
      donorId: id.donorId,
      donorKey: id.donorKey,
      status: remote,
      currentExclusions: () async {
        final SrsDbStore? store = await ref.read(srsStoreProvider.future);
        if (store == null ||
            srsDonationIdentity(store.profileUid).donorId != id.donorId) {
          throw const FormatException('Donation profile changed');
        }
        return srsDonationExclusionsDigest(
          store,
          ref.read(srsDonationPrefsProvider).contentExcludedDecks,
        );
      },
      // 待补传的内容文件是用户当时同意后导出的；之后关掉了的不再传。服务端这时已确认捐过，
      // 所以「还没选过」不算同意（已捐赠者要明确选包含）。
      contentAllowed: srsDonationIncludesContent(
        available: ref.read(srsDonationContentRecipientProvider) != null,
        choice: SrsDonationPrefs(
          ref.read(preferencesRepositoryProvider),
        ).read().contentChoice,
        donatedBefore: true,
      ),
      pendingRoot: ref.read(srsDonationPendingRootProvider),
    );
    await _settleReformatPrompt(status);
    return status;
  }

  /// 服务端上已不是旧格式（没捐过 / 已是新格式）：「旧格式提示」不会再有用处，记下已处理，以后选了
  /// 「不再提示」的人不必再为它问服务端（[srsDonationReformatGateOpen]）。
  Future<void> _settleReformatPrompt(
    SrsDonationStatus status, [
    PreferencesRepository? prefsRepo,
  ]) async {
    if (status.donation?.legacyFormat ?? false) return;
    final SrsDonationPrefs prefs = SrsDonationPrefs(
      prefsRepo ?? ref.read(preferencesRepositoryProvider),
    );
    if (prefs.read().reformatPrompted) return;
    await prefs.markReformatPrompted();
  }

  Future<void> _applyStatus(
    SrsDonationStatus status,
    PreferencesRepository prefsRepo,
  ) async {
    state = AsyncData<SrsDonationStatus?>(status);
    await _settleReformatPrompt(status, prefsRepo);
  }

  /// 名单变了，服务端的旧内容已删（[SrsDonationExclusions]）：[donorId] 还是当前那份捐赠才更新状态。
  Future<void> contentPurged(String donorId, SrsDonationStatus status) async {
    // 正在取的那次状态自己会读到删除后的结果。
    if (!state.hasValue || state.isLoading) return;
    if (await _isCurrentDonor(donorId)) state = AsyncData(status);
  }

  /// [donorId] 还是不是当前 profile 的捐赠身份。写流程能活过捐赠页，网络等待期间用户可以切 profile；
  /// 偏好按 profile 整份换、本 notifier 也跟着重取，这时再写就会把上一个 profile 的结果（含「包含词与
  /// 查词数据」的同意）记到新 profile 头上，所以落地前先核对。
  Future<bool> _isCurrentDonor(String donorId) async {
    final ({String donorId, String donorKey})? now;
    try {
      now = await ref.read(srsDonationIdentityProvider.future);
    } on Exception catch (e, stack) {
      // 新 profile 的复习库打不开：肯定不是发起时那一份。
      ErrorLogService.instance.log('SrsDonationStatus.identity', e, stack);
      return false;
    }
    return now?.donorId == donorId;
  }

  /// 关掉「词与查词数据」：服务端确认没捐过（或无捐赠身份）时只记偏好；否则先删服务端上的内容文件
  /// （幂等），删成了再更新状态并记成「不包含」。整段写流程挂在非 autoDispose 的 notifier 上并在
  /// 首个 await 前取完依赖，页面中途关闭也能落完状态与偏好（BUG-6315）。
  Future<SrsDonationTurnOffResult> turnContentOff({
    void Function()? onDeleting,
  }) async {
    final SrsDonationStatus? status = state.valueOrNull;
    final SrsDonationClient client = ref.read(srsDonationClientProvider);
    final Future<Directory> Function() pendingRoot = ref.read(
      srsDonationPendingRootProvider,
    );
    final PreferencesRepository prefsRepo = ref.read(
      preferencesRepositoryProvider,
    );
    final StateController<int> prefsRevision = ref.read(
      srsDonationPrefsRevisionProvider.notifier,
    );
    final ({String donorId, String donorKey})? id = await ref.read(
      srsDonationIdentityProvider.future,
    );
    if (id == null || (status != null && !status.donated)) {
      await _writeSrsDonationPrefs(
        prefsRepo,
        prefsRevision,
        (SrsDonationPrefs p) =>
            p.setContentChoice(SrsDonationContentChoice.exclude),
      );
      return (showDeletedToast: false, deleteError: null, deleteStack: null);
    }
    onDeleting?.call();
    // 只有网络这一步的失败归「删除失败」：状态与偏好写入放在 try 外。
    final SrsDonationStatus after;
    try {
      after = await deleteSrsDonationContent(
        client: client,
        donorId: id.donorId,
        donorKey: id.donorKey,
        pendingRoot: pendingRoot,
      );
    } catch (e, stack) {
      return (showDeletedToast: false, deleteError: e, deleteStack: stack);
    }
    if (await _isCurrentDonor(id.donorId)) {
      await _applyStatus(after, prefsRepo);
      await _writeSrsDonationPrefs(
        prefsRepo,
        prefsRevision,
        (SrsDonationPrefs p) =>
            p.setContentChoice(SrsDonationContentChoice.exclude),
      );
    }
    return (
      showDeletedToast: status?.hasContent ?? true,
      deleteError: null,
      deleteStack: null,
    );
  }

  /// 导出并上传捐赠数据；成功后更新服务端状态并清掉「以后再说」。
  /// [forceIncludeContent] 用于已捐赠者选择卡的「包含并更新捐赠」：先记成包含再整份重传。
  /// 整段写流程挂在非 autoDispose 的 notifier 上并在首个 await 前取完依赖，页面中途关闭也能
  /// 完成状态更新与偏好写入（BUG-5599 / BUG-6315）。
  Future<SrsDonationStatus> donate({
    required SrsDbStore store,
    required String appVersion,
    required void Function(SrsDonationPhase phase) onPhase,
    SrsDonationProgress? onProgress,
    bool forceIncludeContent = false,
  }) async {
    final SrsDonationClient client = ref.read(srsDonationClientProvider);
    final Future<Directory> Function() pendingRoot = ref.read(
      srsDonationPendingRootProvider,
    );
    final SrsDonationRunner runner = ref.read(srsDonationRunnerProvider);
    final PreferencesRepository prefsRepo = ref.read(
      preferencesRepositoryProvider,
    );
    final StateController<int> prefsRevision = ref.read(
      srsDonationPrefsRevisionProvider.notifier,
    );
    final SrsDonationExclusions exclusions = ref.read(
      srsDonationExclusionsProvider,
    );
    final String? recipient = ref.read(srsDonationContentRecipientProvider);
    SrsDonationPrefsState prefs = ref.read(srsDonationPrefsProvider);
    final bool donatedBefore = state.valueOrNull?.donated ?? true;

    if (forceIncludeContent) {
      await _writeSrsDonationPrefs(
        prefsRepo,
        prefsRevision,
        (SrsDonationPrefs p) =>
            p.setContentChoice(SrsDonationContentChoice.include),
      );
      prefs = SrsDonationPrefs(prefsRepo).read();
    }

    final bool include = srsDonationIncludesContent(
      available: recipient != null,
      choice: prefs.contentChoice,
      donatedBefore: donatedBefore,
    );
    SrsDonationContentPlan? content;
    if (include && recipient != null) {
      if (prefs.contentChoice == SrsDonationContentChoice.undecided) {
        await _writeSrsDonationPrefs(
          prefsRepo,
          prefsRevision,
          (SrsDonationPrefs p) =>
              p.setContentChoice(SrsDonationContentChoice.include),
        );
      }
      content = (
        recipient: recipient,
        excludedDeckIds: prefs.contentExcludedDecks,
        currentExcludedDeckIds: () =>
            SrsDonationPrefs(prefsRepo).read().contentExcludedDecks,
      );
    }

    final SrsDonationStatus status = await exclusions.supersede(
      store.profileUid,
      () => runner(
        store: store,
        client: client,
        pendingRoot: pendingRoot,
        appVersion: appVersion,
        content: content,
        onPhase: onPhase,
        onProgress: onProgress,
      ),
    );
    if (await _isCurrentDonor(srsDonationIdentity(store.profileUid).donorId)) {
      await _applyStatus(status, prefsRepo);
      await _writeSrsDonationPrefs(
        prefsRepo,
        prefsRevision,
        (SrsDonationPrefs p) => p.clearSnooze(),
      );
    }
    return status;
  }

  /// 撤回服务端上的捐赠、清理待补传文件并把服务端状态置为未捐赠。
  /// 整段写流程挂在非 autoDispose 的 notifier 上并在首个 await 前取完依赖，页面中途关闭也能
  /// 完成清理与状态更新（BUG-6315）。
  Future<SrsDonationWithdrawResult> withdraw({
    required String donorId,
    required String donorKey,
  }) async {
    final SrsDonationClient client = ref.read(srsDonationClientProvider);
    final Future<Directory> Function() pendingRoot = ref.read(
      srsDonationPendingRootProvider,
    );
    final PreferencesRepository prefsRepo = ref.read(
      preferencesRepositoryProvider,
    );
    // 只有网络这一步的失败归「撤回失败」：待补传清理与状态更新放在 try 外。
    try {
      await client.withdraw(donorId: donorId, donorKey: donorKey);
    } catch (e, stack) {
      return (withdrawError: e, withdrawStack: stack);
    }
    await discardSrsDonationPendingUploads(donorId, pendingRoot: pendingRoot);
    if (await _isCurrentDonor(donorId)) {
      await _applyStatus(const SrsDonationStatus.none(), prefsRepo);
    }
    return (withdrawError: null, withdrawStack: null);
  }
}

/// 复习首页该不该出捐赠横幅、出哪一种（null = 不出）。
///
/// 复习数与最早复习日取首页统计（[srsHomeStatsProvider]，全部历史逐日复习数），首页本来就在
/// 装这份数，不为横幅另读一遍库；统计还没到时不出横幅。本机前置门（平台、「不再提示」/「以后再说」、
/// 1000 次 / 14 天）、「旧格式提示」的门（[srsDonationReformatGateOpen]）或「新增词与查词数据」提示的门
/// （[srsDonationContentGateOpen]）开了才去问服务端
/// [srsDonationStatusProvider]；服务端状态没到或失败也不出横幅（不知道捐没捐过就不打扰）。
///
/// autoDispose：没人看时必须整个撤掉——留着的派生 provider 在 Riverpod 里仍算上游的听众，
/// 每次写库都会让 [srsHomeStatsProvider] 继续重算统计。
final AutoDisposeProvider<SrsDonationPromptKind?> srsDonationPromptProvider =
    Provider.autoDispose<SrsDonationPromptKind?>((Ref ref) {
      if (!srsDonationAvailable) return null;
      final SrsHomeStats? stats = ref.watch(srsHomeStatsProvider).valueOrNull;
      if (stats == null) return null;
      final SrsDonationPrefsState prefs = ref.watch(srsDonationPrefsProvider);
      final DateTime now = ref.read(srsDonationClockProvider)();
      final bool contentAvailable =
          ref.watch(srsDonationContentRecipientProvider) != null;
      final int? days = srsDonationDaysSinceFirst(stats);
      final bool gate = srsDonationPromptGateOpen(
        available: true,
        totalReviews: stats.totalReviews,
        daysSinceFirstReview: days,
        prefs: prefs,
        now: now,
      );
      final bool reformatGate = srsDonationReformatGateOpen(
        available: true,
        totalReviews: stats.totalReviews,
        daysSinceFirstReview: days,
        prefs: prefs,
      );
      final bool contentGate = srsDonationContentGateOpen(
        available: true,
        contentAvailable: contentAvailable,
        totalReviews: stats.totalReviews,
        daysSinceFirstReview: days,
        prefs: prefs,
      );
      if (!gate && !reformatGate && !contentGate) return null;
      final SrsDonationStatus? remote = ref
          .watch(srsDonationStatusProvider)
          .valueOrNull;
      if (remote == null) return null;
      return srsDonationPromptOf(
        available: true,
        contentAvailable: contentAvailable,
        totalReviews: stats.totalReviews,
        daysSinceFirstReview: days,
        prefs: prefs,
        donation: remote.donation,
        now: now,
      );
    });

/// 最早一次复习距今的天数（按统计日序号算）；没有复习时为 null。
int? srsDonationDaysSinceFirst(SrsHomeStats stats) {
  int? first;
  for (final MapEntry<int, int> e in stats.countsByDay.entries) {
    if (e.value <= 0) continue;
    if (first == null || e.key < first) first = e.key;
  }
  return first == null ? null : stats.today - first;
}

Future<void> _writeSrsDonationPrefs(
  PreferencesRepository repo,
  StateController<int> revision,
  Future<void> Function(SrsDonationPrefs prefs) write,
) async {
  await write(SrsDonationPrefs(repo));
  revision.state++;
}

/// 写捐赠偏好并让判据重算。在首个 await 前取完所需依赖，避免调用方页面中途销毁后
/// 再读 [WidgetRef] 抛 [StateError]（BUG-6315）。
Future<void> updateSrsDonationPrefs(
  WidgetRef ref,
  Future<void> Function(SrsDonationPrefs prefs) write,
) => _writeSrsDonationPrefs(
  ref.read(preferencesRepositoryProvider),
  ref.read(srsDonationPrefsRevisionProvider.notifier),
  write,
);
