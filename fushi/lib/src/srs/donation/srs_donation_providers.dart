/// 复习历史捐赠的 provider：首页横幅判据、服务端捐赠状态、偏好刷新信号、HTTP 客户端。
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/srs/apkg/srs_donation_export.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';

import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/srs/donation/srs_donation_client.dart';
import 'package:fushi/src/srs/donation/srs_donation_content_recipient.dart';
import 'package:fushi/src/srs/donation/srs_donation_eligibility.dart';
import 'package:fushi/src/srs/donation/srs_donation_flow.dart';
import 'package:fushi/src/srs/srs_home_stats.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/models/app_model.dart';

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
/// [SrsDonationStatusNotifier.set] 写入服务端回的状态，失败时「重试」= `ref.invalidate`。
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
    final SrsDonationStatus remote = await client.status(
      donorId: id.donorId,
      donorKey: id.donorKey,
    );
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
  Future<void> _settleReformatPrompt(SrsDonationStatus status) async {
    if (status.donation?.legacyFormat ?? false) return;
    final SrsDonationPrefs prefs = SrsDonationPrefs(
      ref.read(preferencesRepositoryProvider),
    );
    if (prefs.read().reformatPrompted) return;
    await prefs.markReformatPrompted();
  }

  /// 上传 / 撤回成功后服务端回的状态。
  Future<void> set(SrsDonationStatus status) async {
    state = AsyncData<SrsDonationStatus?>(status);
    await _settleReformatPrompt(status);
  }
}

/// 复习首页该不该出捐赠横幅、出哪一种（null = 不出）。
///
/// 复习数与最早复习日取首页统计（[srsHomeStatsProvider]，全部历史逐日复习数），首页本来就在
/// 装这份数，不为横幅另读一遍库；统计还没到时不出横幅。本机前置门（平台、「不再提示」/「以后再说」、
/// 1000 次 / 14 天）、「旧格式提示」的门（[srsDonationReformatGateOpen]）或「新增词与查词数据」提示的门
/// （[srsDonationContentGateOpen]）开了才去问服务端
/// [srsDonationStatusProvider]；服务端状态没到或失败也不出横幅（不知道捐没捐过就不打扰）。
final Provider<SrsDonationPromptKind?> srsDonationPromptProvider =
    Provider<SrsDonationPromptKind?>((Ref ref) {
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

/// 写捐赠偏好并让判据重算。
Future<void> updateSrsDonationPrefs(
  WidgetRef ref,
  Future<void> Function(SrsDonationPrefs prefs) write,
) async {
  await write(SrsDonationPrefs(ref.read(preferencesRepositoryProvider)));
  ref.read(srsDonationPrefsRevisionProvider.notifier).state++;
}
