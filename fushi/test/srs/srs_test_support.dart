// 复习模块 app 侧测试的共用件：确定性假排程内核 + 可拨的可信时钟 + 内存库 store。
//
// 假内核与 test/srs/srs_pages_test.dart、packages/fushi_engine/test/srs/srs_db_store_test.dart
// 同一套数值（真实数值由 packages/fushi_srs 的 FFI 测试覆盖）。
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart' show Override, Ref;
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/srs/srs_rating_guide.dart'
    show srsRatingGuideVisibleProvider;
import 'package:fushi/src/srs/donation/srs_donation_client.dart';
import 'package:fushi/src/srs/donation/srs_donation_eligibility.dart';
import 'package:fushi/src/srs/donation/srs_donation_providers.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_op_ledger.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/srs_style_store.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart';
import 'package:flutter_test/flutter_test.dart'
    show WidgetTester, addTearDown, fail;
import 'package:fushi_srs/fushi_srs.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';

/// widget 测试里推进到 SRS 内核往返全部落地：每轮让出事件循环（显式给 [real] 时逐轮等足该时长），
/// 再 pump 一帧（[frame]）让 fake zone 里的后续跑起来。至少 [minRounds] 轮；之后连续 3 轮既没有在途的内核操作
/// （[SrsOpLedger.inflightCount]，读命令与写命令都记账）、也没有排着的帧（数据到了之后的切换动画还在走）就停，
/// 最多 [maxRounds] 轮。
///
/// 读命令在查询工作 isolate 上跑（store/reads.rs），每次往返都要一段真实时间；页面一次加载串着好几次读，
/// 固定轮数在慢机器上不够（G5 删掉 srs.db 的同步 Drift 读之后）。
///
/// 界面上有常驻动画（运行中的不定进度条等）时帧永远排着，「没有排着的帧」等不到：这类调用传
/// [untilFramesIdle] = false，只等内核往返落地（之后照样至少推进 [minRounds] 轮，让切换动画走完）。
Future<void> srsSettle(
  WidgetTester tester, {
  int minRounds = 12,
  int maxRounds = 400,
  Duration? real,
  Duration frame = const Duration(milliseconds: 60),
  bool untilFramesIdle = true,
}) async {
  final interval = real ?? const Duration(milliseconds: 5);
  // 前面的帧只推进动画，不参与末尾连续三轮的静默判定。首轮、在途操作和
  // 显式指定的真实等待仍等足间隔。两段共享同一个总轮数上限。
  final lead = minRounds <= 3 ? 0 : minRounds - 3;
  final warmup = lead < maxRounds ? lead : maxRounds;
  for (int i = 0; i < warmup; i++) {
    final idle = i > 0 && real == null && SrsOpLedger.inflightCount == 0;
    await tester.runAsync(
      () => Future<void>.delayed(idle ? Duration.zero : interval),
    );
    await tester.pump(frame);
  }

  int quiet = 0;
  for (int i = warmup; i < maxRounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(interval));
    await tester.pump(frame);
    quiet =
        SrsOpLedger.inflightCount == 0 &&
            !(untilFramesIdle && tester.binding.hasScheduledFrame)
        ? quiet + 1
        : 0;
    if (quiet >= 3) return;
  }
  // 轮数用完还没静下来不能静默放过——那样每次等待都空转满 [maxRounds] 轮，用例照绿、只是慢几十倍。
  // 还有在途的内核操作：要么内核真没回包，要么账本里留着别处漏记的令牌（例如上一条用例停在已丢弃
  // FakeAsync zone 里的往返，flutter_test_config 的 installPerTestSrsOpLedger 每条用例前清）。
  // 只是帧一直排着：界面上有常驻动画，这次调用该传 untilFramesIdle: false。
  fail(
    SrsOpLedger.inflightCount > 0
        ? '$maxRounds 轮内 SRS 内核往返没有全部落地（在途 '
              '${SrsOpLedger.inflightCount}）：${SrsOpLedger.takeSummary()}'
        : '$maxRounds 轮内帧一直排着（界面有常驻动画）：这次等待传 '
              'untilFramesIdle: false，只等内核往返落地',
  );
}

/// 页面测试用的 AppModel：「首次 v2 同步」视为已确认。
///
/// 偏好 getter 装载前读会抛，挂页面的 helper 先 `ensureMemoryPrefs` 接一份内存库偏好。
/// 牌组列表首帧会问一次首次同步（`ensureSrsFirstSyncConfirmed`）：新偏好里它是 false，
/// 有笔记就弹确认框挡住后续点按——与被测功能无关，在这里钉成已确认。
/// 专门测这个确认框的用例用真 AppModel。
///
/// 快捷键注册表装出厂默认（真 app 在 `initialise` 里装）：复习页的键盘 / 手柄按
/// `ShortcutScope.srsReview` 解析，未装载的注册表对每个动作都是空绑定。
class SrsTestAppModel extends AppModel {
  SrsTestAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    shortcutRegistry.loadDefaults(TargetPlatform.windows);
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is SrsTestAppModelPrefs
            ? prefsRepo
            : SrsTestAppModelPrefs(prefsRepo),
      );
}

/// [SrsTestAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。子类替身要再覆写
/// 偏好时继承它（覆写版不叠套：`sharing` 只共用底下那份偏好，不转调外层对象）。
class SrsTestAppModelPrefs extends PreferencesRepository {
  SrsTestAppModelPrefs(super.base) : super.sharing();

  @override
  bool get srsSync2MergeConfirmed => true;
}

/// 挂复习首页（牌组列表）的 ProviderScope 都要带上：首页横幅判据
/// [srsDonationPromptProvider] 读当前 profile 的捐赠偏好（[srsDonationPrefsProvider] → 偏好层 +
/// Profile 视图 → 数据库），而 [SrsTestAppModel] 刻意不接偏好层与数据库，不带就在首帧抛
/// `LateInitializationError: _database`。偏好给「从没设过」的初值，服务端状态给「没捐过」
/// （[srsDonationStatusProvider] 不走网络），横幅出不出仍按真实统计（复习数 / 天数）判；
/// 专测横幅的用例见 test/srs/donation/。
/// 复习页「评分按钮怎么选」首次说明已看过：偏好接的是空内存库时，首次说明按真实判据会挂在评分栏
/// 上方（挤占底栏 / 盖住卡面下沿）。按像素位置断言底栏、卡面手势与卡面控件的用例测的是看过说明之后
/// 的常态，带上这条；说明本身的行为见 srs_rating_guide_test.dart。
final List<Override> srsTestRatingGuideSeenOverrides = <Override>[
  srsRatingGuideVisibleProvider.overrideWith((Ref ref) => false),
];

final List<Override> srsTestDonationOverrides = <Override>[
  srsDonationPrefsProvider.overrideWithValue(const SrsDonationPrefsState()),
  srsDonationStatusProvider.overrideWith(_SrsTestNoDonation.new),
];

class _SrsTestNoDonation extends SrsDonationStatusNotifier {
  @override
  Future<SrsDonationStatus?> build() async => const SrsDonationStatus.none();
}

const String kSrsTestProfile = '01928c3e-0000-7000-8000-0000000000cd';

/// 确定性假引擎。
class SrsTestEngine implements FsrsEngine {
  const SrsTestEngine();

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

/// 可以拨快的时钟（墙钟与单调钟同步前进）。
class SrsTestClock {
  SrsTestClock([int? startMs])
    : nowMs = startMs ?? DateTime.utc(2026, 10, 1, 12).millisecondsSinceEpoch;

  int nowMs;

  void advance(Duration d) => nowMs += d.inMilliseconds;

  SrsTrustedClock trusted() =>
      SrsTrustedClock(wallClockMs: () => nowMs, bootClockMs: () => nowMs);
}

/// 临时目录里的一份 srs.db（Rust 独占连接，Drift 执行器跑在当前 isolate）。注册
/// [addTearDown]：关存储、删目录（Windows 句柄滞后时删除失败吞掉，临时目录留给系统清理）。
Future<SrsStorage> openSrsTestStorage() async {
  final Directory dir = Directory.systemTemp.createTempSync('fushi_srs_test_');
  final SrsStorage storage = await SrsStorage.open(directory: dir.path);
  addTearDown(() async {
    await storage.close();
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // 句柄尚未释放；临时目录留给系统清理。
    }
  });
  return storage;
}

/// 内存主库 + 临时 srs.db 上的一个 store（主库由调用方关；srs.db 随 [addTearDown] 关）。
/// [storage] 给了就用它（同一份 srs.db 上开多个 profile 的 store）。
Future<(FushiDatabase, SrsDbStore)> openSrsTestStore({
  String profileUid = kSrsTestProfile,
  String deviceId = 'dev',
  FsrsEngine engine = const SrsTestEngine(),
  SrsTestClock? clock,
  SrsStyleStore? styles,
  SrsStorage? storage,
}) async {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  final SrsStorage srs = storage ?? await openSrsTestStorage();
  final SrsDbStore store = await SrsDbStore.open(
    core: srs.core,
    profileUid: profileUid,
    deviceId: deviceId,
    engine: engine,
    trustedClock: clock?.trusted(),
    styles: styles,
  );
  return (db, store);
}

/// 在 [store] 的集合里加一台「另一台设备」：[build] 在这台新设备上离线建东西（建之前它没见过 [store] 的任何
/// 内容），然后两边同步并互相确认信任，[build] 建的笔记就作为与 [store] 上已有笔记**并发创建**的笔记出现在 [store] 上。返回
/// [build] 的结果。新设备的主库随 [addTearDown] 关。
///
/// 重复笔记的合并建议（`duplicateNoteGroups`）只认并发创建的同键笔记（BUG-6135）：同一台设备上先后建的两条
/// 同词笔记不算，要造一组建议就得这样从两台设备各建一条。
Future<T> srsOnPeerDevice<T>(
  SrsDbStore store,
  Future<T> Function(SrsDbStore peer) build,
) async {
  final (FushiDatabase db, SrsDbStore peer) = await openSrsTestStore(
    profileUid: store.profileUid,
    deviceId: 'peer',
  );
  addTearDown(db.close);
  final T out = await build(peer);
  final SrsMemoryLocationStore location = SrsMemoryLocationStore();
  Future<void> syncBoth() async {
    for (int r = 0; r < 2; r++) {
      for (final SrsDbStore s in <SrsDbStore>[store, peer]) {
        await srsSync2Round(
          host: s,
          location: location,
          locationId: 'test',
          nowMs: () => s.now().$1,
        );
      }
    }
  }

  await syncBoth();
  // 两边互相确认（真实场景里用户自己的两台设备早已互信）：不留「待确认的设备」这类与重复无关的冲突项。
  await store.sync2Trust(peer.sync2Device!, trust: true);
  await peer.sync2Trust(store.sync2Device!, trust: true);
  await syncBoth();
  return out;
}
