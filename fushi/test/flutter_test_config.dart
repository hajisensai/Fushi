import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fushi/src/engine_bindings.dart';
import 'package:fushi/src/models/app_model.dart'
    show debugLibraryEnrichmentWorkerEnabled, debugManagedFileKeeperEnabled;
import 'package:fushi/src/models/app_state_read_audit.dart';
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/restricted/full/install_restricted_features.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi_platform/fushi_channels.dart'
    show debugNoNativeChannelHost;
import 'package:fushi/src/utils/components/fushi_continue_card_row.dart'
    show coverColorSchemeCache;
import 'package:fushi/src/utils/misc/backdrop_subject.dart'
    show backdropSubjectCache;
import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:fushi/src/sync/interconnect_host_channel.dart'
    show resetInterconnectCapabilitiesCache;
import 'package:fushi_core/fushi_core.dart'
    show DatabaseBackgroundWork, StorageRootTable, rootRegistry;
import 'package:fushi/src/media/links/work_graph_store.dart'
    show debugWorkGraphInline;
import 'package:fushi/src/media/video/video_continue_watching.dart'
    show debugVideoMembershipInline;
import 'package:fushi_engine/media/video/media_path_probe.dart'
    show debugOverrideMediaPathExists;
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/srs/srs_op_ledger.dart' show SrsOpLedger;
import 'package:fushi_engine/stats/stat_facts.dart' show debugStatFactsInline;

import 'helpers/fake_audiobook_duration_probe.dart';
import 'helpers/fake_inappwebview_platform.dart';
import 'helpers/fake_sentence_audio_encoder_probe.dart';
import 'helpers/fake_video_specs_probe.dart';

/// Suite-wide setup for all tests under `test/`.
///
/// 1. Registers a no-op [InAppWebViewPlatform] (BUG-093) so any widget tree that
///    mounts an `InAppWebView` can build under the unit-test harness, which has
///    no real platform view. The persistent warm dictionary popup slot now mounts
///    its WebView as soon as any `BaseSourcePageState` page builds, so every
///    widget test that pumps a reader / video / audiobook surface needs this. The
///    fake is inert (renders an empty box, fires no callbacks) and only takes
///    effect when an `InAppWebView` actually builds, so tests that don't use one
///    are unaffected.
/// 2. Installs an in-memory `SharedPreferences` store suite-wide (BUG-1400). See
///    [installInMemorySharedPreferences].
/// 3. Installs a tolerance-based golden comparator (BUG-1585). See
///    [installToleranceGoldenComparator].
/// 4. Makes every `VideoSpecsService` built without an explicit `probe:` (the
///    one `AppModel.videoSpecsService` creates) use a process-free fake probe,
///    so widget tests that render real video files never spawn ffprobe and race
///    FakeAsync's 20s timeout timer. See [installFakeVideoSpecsProbe].
/// 5. Pins the disk image cache's metadata repository to the host-independent
///    JSON one. See [installHostIndependentImageCacheRepository].
/// 6. Makes the audiobook duration probe return 0 instead of building a real
///    just_audio player. See [installFakeAudiobookDurationProbe].
/// 7. Keeps galgame capture sessions off the host's real process table. See
///    [installNoGalgameProcessProbe].
/// 8. Runs `loadStatFacts` on the calling isolate (FakeAsync can't drive the
///    production background isolate). See [installInlineStatFacts].
/// 9. Keeps the post-intake enrichment worker (video cover backfill) off: its
///    real file I/O never completes under FakeAsync and `db.close()` waits for
///    it. See [installNoLibraryEnrichmentWorker].
/// 10. Lets `FushiDatabase.close()` stop waiting for background work whose
///    continuations are parked in a finished test's FakeAsync zone. See
///    [installReleaseOfParkedDatabaseWork].
/// 11. Clears the interconnect capability cache before every test. See
///    [installPerTestInterconnectCapabilitiesCache].
/// 12. Inside widget tests (FakeAsync) only, answers the media path probe's
///    "does this file exist" on the calling isolate, so its timeout timer never
///    outlives the test; plain `test()` cases keep the production async stat.
///    See [installInlineMediaPathProbe].
/// 13. Reports no native runner to the platform-channel manifest, so every
///    manifest-derived `isSupported` answers the same on Windows and Linux hosts.
///    See [installNoNativeChannelHost].
/// 14. Makes the shared sentence-audio encoder probe fail at once instead of
///    spawning `ffmpeg -encoders` (same FakeAsync 20s-timer race as item 4).
///    See [installNoSentenceAudioEncoderProbe].
/// 15. Clears the process-wide SRS operation ledger before every test, so a
///    kernel round trip parked in a finished test's FakeAsync zone is not
///    counted as in flight forever. See [installPerTestSrsOpLedger].
/// 16. Turns on the undeclared-read audit: a page or component whose `build` reads
///    app state it did not subscribe to fails the test. See [AppStateReadAudit].
/// 17. Uses the local audio handler instead of `AudioService.init`, whose default
///    image cache opens sqflite in the background on macOS hosts. See
///    [AudioController.debugLocalHandlerOnly].
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // 引擎（fushi_engine）的日志 / 数据根 / ffmpeg 平台后端装配点：与 main() 同一份，
  // 让测试里的引擎代码拿到与从前逐字节一致的行为（AppPaths 路径、ErrorLogService）。
  installEngineHostBindings();
  SettingMap.debugOverride = SettingMap.empty;
  installRestrictedFeatures();
  installFakeInAppWebViewPlatform();
  installInMemorySharedPreferences();
  installToleranceGoldenComparator();
  installFakeVideoSpecsProbe();
  installNoSentenceAudioEncoderProbe();
  installHostIndependentImageCacheRepository();
  installFakeAudiobookDurationProbe();
  AudioController.debugLocalHandlerOnly = true;
  installNoGalgameProcessProbe();
  installInlineStatFacts();
  installNoLibraryEnrichmentWorker();
  installNoManagedFileKeeper();
  installNoCoverSeedLoadTimeout();
  installReleaseOfParkedDatabaseWork();
  installInlineMediaPathProbe();
  installNoNativeChannelHost();
  installPerTestInterconnectCapabilitiesCache();
  installPerTestSrsOpLedger();
  installEmptyStorageRoots();
  installReaderEngineAssetsFromDisk();
  AppStateReadAudit.install();
  await testMain();
}

/// 受管根（[rootRegistry]）：生产宿主在开库前登记根表，测试进程里先登记一张空根表——
/// 不开库就建行 / 读路径列的纯函数用例（`MusicTrackRow(path: rootRegistry.toStored(…))`）
/// 与开库的用例走同一套装配（测试开库 `FushiDatabase.forTesting*` 也只在没登记时补空表）。
/// 空根表下本机路径存成外部路径（`fushi-ext:`）、读回原样；要验判根的用例自己再登记。
void installEmptyStorageRoots() {
  if (!rootRegistry.isRegistered) {
    rootRegistry.registerRoots(StorageRootTable.none);
  }
}

/// `flutter test` 的进程里没有原生 runner：平台通道清单派生的 `isSupported`
/// （`FushiChannelMethod` / `FushiContractChannel`）在整个 `test/` 套件里默认答「不支持」。
///
/// 否则同一条用例在 Windows 开发机上会把窗口 / 输入法守卫等调用真发出去（撞没人接的
/// 通道），在 Linux CI 上却不发——两个宿主两种行为。测原生分流的用例用
/// `debugFushiChannelPlatformOverride` 钉平台，优先于此默认。
void installNoNativeChannelHost() {
  debugNoNativeChannelHost = true;
}

/// 阅读器 JS 引擎源码（`assets/reader_engine`）：生产在 `main()` 里经 asset bundle
/// [ReaderEngineAssets.preload]；套件里从包根的同一批文件同步装入（`flutter test` 的工作
/// 目录就是包根），之后各宿主的同步读取与生产一致。
void installReaderEngineAssetsFromDisk() {
  final Directory dir = Directory(ReaderEngineAssets.directory);
  ReaderEngineAssets.install(
    File(ReaderEngineAssets.manifestPath).readAsStringSync(),
    <String, String>{
      for (final FileSystemEntity f in dir.listSync())
        if (f is File && f.path.endsWith('.js'))
          f.uri.pathSegments.last.replaceFirst(RegExp(r'\.js$'), ''): f
              .readAsStringSync(),
    },
  );
}

/// 互联能力表缓存（[resetInterconnectCapabilitiesCache]）是进程级的：同一个测试文件里
/// 前一条用例的假 host 应答不能被后一条用例当缓存命中。每条用例开始前清空。
void installPerTestInterconnectCapabilitiesCache() =>
    setUp(resetInterconnectCapabilitiesCache);

/// SRS 重活账本（[SrsOpLedger]）是进程级静态表，页面测试按 [SrsOpLedger.inflightCount] 判断内核往返
/// 是否都落地（`test/srs/srs_test_support.dart` 的 `srsSettle` 等）。上一条用例收尾时还在路上的内核命令，
/// 回包的后续停在那条用例已经丢弃的 FakeAsync zone 里，`end` 永远不会跑：不清的话每条用例往账本里漏一笔，
/// 之后同文件每次等待都看到「有在途操作」、空转到轮数上限（srs_browse_page_test 因此 10 s → 303 s）。
/// 每条用例开始前清空。
void installPerTestSrsOpLedger() => setUp(SrsOpLedger.reset);

/// 统计事实面（`loadStatFacts`）在整个 app 测试套件里**在调用方 isolate 里**读库与派生
/// （BUG-4960 起生产路径是一次性后台 isolate）。
///
/// 组件测试跑在 FakeAsync 里，真实的跨 isolate 消息推不动：首页 / 统计中心 / 各统计页 /
/// 伴屏等几十个界面测试会卡到超时。派生本身照样走 Rust（`ffc_stats_*`），只是执行
/// 位置不同；「真后台 isolate + 与迁移前逐条对拍」由
/// `packages/fushi_engine/test/stats/stat_facts_parity_test.dart` 钉住。
void installInlineStatFacts() {
  debugStatFactsInline = true;
  // 作品图（WorkGraphStore）同理：生产在后台 isolate 建图，组件测试里在调用方建。
  debugWorkGraphInline = true;
  debugVideoMembershipInline = true;
}

/// 媒体路径探测（`probeMediaPath` / `awaitMediaPathExists`，BUG-5605）的底层判存在：
/// **只在组件测试的 FakeAsync 里**在调用方 isolate 上同步作答（结果仍以 Future 交回），
/// 其余用例一律是生产默认的异步 `File(path).exists()`。
///
/// 为什么组件测试要就地作答：生产默认的答复经 dart:io 的 IO 线程回到真实事件循环，
/// 组件测试跑在 FakeAsync 里，这个真实 I/O 的完成不受 `pump` 驱动——用例体结束时它
/// 多半还没回来，探测给它配的 `kMediaPathProbeTimeout` 超时定时器（进程级状态，不随
/// 页面销毁）就挂到 widget 树销毁之后，报 `A Timer is still pending`。凡是挂载期间会
/// 探测媒体路径的界面（导入书对话框读音频元数据、视频页起播前的路径重定位……）都会
/// 中招，所以收在这里一次钉住，不逐个用例补 `pump(2 秒)`。同步 `existsSync` 的答案与
/// 异步 `exists` 相同，只是在微任务里就交回，超时定时器随即取消。
///
/// 为什么不能对全部用例生效（BUG-5621）：普通 `test()` 跑在真实事件循环上，没有上面
/// 的问题；对它们也换成 `existsSync`，就是把「探测永不同步碰文件系统」这条生产契约在
/// 整个套件里换掉——验证互联 host 对网络盘零同步文件调用的用例（BUG-3756）会被套件
/// 默认自己塞进去的 `existsSync` 打红。判据是 [_inFakeAsyncWidgetTest]，逐次调用现判，
/// 同一个文件里混用 `test()` 与 `testWidgets()` 也各得其所。
///
/// 探测自身的超时 / 卡卷 / 并发语义由 `test/media/video/media_path_probe_test.dart`
/// 注入可阻塞的假实现来测，优先于此默认。本默认的两半由
/// `test/media/video/media_path_probe_suite_default_test.dart` 钉住。
void installInlineMediaPathProbe() {
  debugOverrideMediaPathExists(
    (String path) => _inFakeAsyncWidgetTest()
        ? Future<bool>.value(File(path).existsSync())
        : File(path).exists(),
  );
}

/// 当前是否在一条 `testWidgets` 用例体内（[TestWidgetsFlutterBinding.inTest]，即
/// FakeAsync 生效期间）。没建过测试 binding 的用例（纯 `test()` 文件）恒 false，且不
/// 因为这次询问而去建 binding。
bool _inFakeAsyncWidgetTest() =>
    BindingBase.debugBindingType() != null &&
    TestWidgetsFlutterBinding.instance.inTest;

/// 封面取色（进程级 [coverColorSchemeCache]）在整个 `test/` 套件里**不设加载超时**。
///
/// 组件测试跑在 FakeAsync 里，真实封面 / 远端封面加载不完；默认 10 秒超时的定时器
/// 属于进程级缓存、不随页面销毁，会挂到 widget 树销毁之后报 `A Timer is still
/// pending`。以前每条挂封面的测试都得在末尾补 `pump(11 秒)`，新挂封面的测试一漏
/// 就红（reader_remote_interconnect_test 两条）。不设超时后，加载不完的请求只是
/// 一直挂着，卡面保持中性色；测取色本身的用例注入自己的 `CoverColorSchemeCache`。
///
/// 色块背景图的主体定位（进程级 [backdropSubjectCache]）同理：挂背景图的色块一
/// 渲染就去分析，不设超时，算不完的背景图按原样靠结束侧铺。
void installNoCoverSeedLoadTimeout() {
  coverColorSchemeCache.loadTimeout = null;
  backdropSubjectCache.loadTimeout = null;
}

/// 主库开库后的入库后增强 worker（[debugLibraryEnrichmentWorkerEnabled]，视频缺封面抽帧
/// 回填等）在整个 `test/` 套件里默认**不起**。
///
/// worker 的每一步登记成库上的后台工作，关库（`FushiDatabase.close()`）要等它退出
/// （BUG-5387）；它逐条做真实文件 I/O 与 ffmpeg，这些回调落在组件测试的 FakeAsync 里，
/// 用例体结束后没人再推，tearDown 的 `db.close()` 就永远等下去。worker 本身的行为由
/// `packages/fushi_engine/test/media/library_enrichment/` 直接建 worker 测。
void installNoLibraryEnrichmentWorker() {
  debugLibraryEnrichmentWorkerEnabled = false;
}

/// 主库开库后的受管文件账本跟随者 / 回收器（[debugManagedFileKeeperEnabled]）在整个
/// `test/` 套件里默认**不起**：它的表订阅、防抖与对账定时器和真实文件删除落在组件测试的
/// FakeAsync 里推不动。行为由 `packages/fushi_engine/test/foundation/
/// managed_file_keeper_test.dart` 直接建实例测。
void installNoManagedFileKeeper() {
  debugManagedFileKeeperEnabled = false;
}

/// 关库（`FushiDatabase.close()`）不再等「续体停在已结束用例的 FakeAsync Zone 里」的
/// 后台工作（[DatabaseBackgroundWork.debugReleaseWorkInStalledZones]）。
///
/// 组件测试用例体里触发的登记后台工作（sidecar 封面、下载入库、媒体服务器 / 在线源
/// 入库……，BUG-5449 起全部经 `runBackgroundWork` 登记），真实 I/O 完成后的续体排进
/// 用例的 FakeAsync 队列，用例体结束后没人再推；tearDown 的 `db.close()` 等它就永远
/// 挂死。这里一次覆盖所有登记写手：关库时对仍在跑的工作做一次确定性的 Zone 推进探针，
/// 不推进的放掉（库已封口，它即便被推也写不进库）；能推进的照样等到退出。
void installReleaseOfParkedDatabaseWork() {
  DatabaseBackgroundWork.debugReleaseWorkInStalledZones = true;
}

/// galgame 捕获会话的游戏进程退出监视（BUG-4002）在整个 `test/` 套件里默认**不起**：
/// 没注入 `gameProcessProbe` 的 [GalHookSessionController] 不再去读宿主真实进程表。
///
/// 用例里的引擎都是假的，PID 是 4242 之类的常数；Windows 开发机上真实 probe 会拿它去
/// `OpenProcess`——不存在就判退出、碰巧是别人的进程就判活。Linux CI 上
/// `Platform.isWindows == false` 本来就不监视，钉成「没有 probe」= 两个宿主同一个行为。
/// 测退出监视的用例显式注入假 probe，优先于此默认。
void installNoGalgameProcessProbe() {
  GalHookSessionController.debugDefaultGameProcessProbe = () => null;
}

/// 磁盘缓存图片（[AppImageCacheManager]）的元数据仓库在整个 `test/` 套件里钉成
/// `JsonCacheInfoRepository`。
///
/// flutter_cache_manager 按**宿主** `Platform` 选仓库：Android / iOS / macOS 用 sqflite
/// 平台插件，其余用 JSON 文件。`flutter test` 的 `Platform` 就是开发机本身，于是同一
/// 份测试在 Windows / Linux 上走 JSON、在 macOS 开发机上去开 sqflite——而测试进程里
/// 没有 sqflite 插件，`CacheManager` 构造时异步 open 仓库即抛「databaseFactory not
/// initialized」，以未捕获异步错误落到恰好在跑的那条用例或 `tearDownAll` 上
/// （lnreader_cover_image_test / app_image_file_service_retry_test /
/// app_http_image_proxy_test 在 Mac 上稳定红、在 Windows / Linux 上绿）。
///
/// 触发面是「任何构造 `AppCachedHttpImage` / 用到该单例的测试」，开放集合，所以在套件
/// 级装一次。钉成 JSON = Windows / Linux 上本来的行为，逐字节不变；macOS 宿主从此
/// 与它们一致。生产默认不受影响（只有测试设置 `debugRepositoryOverride`）。
void installHostIndependentImageCacheRepository() {
  AppImageCacheManager.debugRepositoryOverride = (String databaseName) =>
      JsonCacheInfoRepository(databaseName: databaseName);
}

/// BUG-1585：给 golden 比较装一个**跨平台光栅容差**，让基准图在非生成平台上也能校验。
///
/// 为什么需要：基准图是在 Windows 主开发机生成的，而字体光栅化/抗锯齿是平台相关的，
/// 同一份 widget 树在 macOS 上渲染出的 PNG 与 Windows 版必然逐像素不同。默认的
/// [LocalFileComparator] 要求**逐字节相等**，于是 macOS / Linux 开发机上这批 golden
/// **必然全红**，且红的是宿主平台不是被测 UI。`dart_test.yaml` 早就写明 golden 该
/// 「gate 到参考平台」，但只实现了 CI 那半截（`--exclude-tags golden`），开发机这半截
/// 一直空着——结果是非 Windows 开发机跑全量套件必然见到 33 条恒红，久了就会训练出
/// 「golden 红了不用管」的习惯，那才是真正危险的地方（真回归也会被一起无视）。
///
/// 阈值怎么定的：把全部 33 条在 macOS 上实测一遍，差异分布是 0.00% ~ 0.10%，最大
/// 0.10%。取 [kGoldenMaxDiffRatio] = 0.5%，对实测最大值有 5 倍余量。而真实 UI 回归
/// （改 padding / 换颜色 / 调字号 / 换圆角）的像素差异是**量级更大**的事：单是把 200px
/// 宽控件的内边距动 4px 就远超 0.5%。所以这个容差吸收光栅噪声，不吸收布局回归。
///
/// 刻意保留失败输出：超过阈值时仍走 [generateFailureOutput]，失败图照常落到
/// `test/goldens/failures/`，诊断体验与原来一致。
///
/// 守卫：`test/goldens/golden_tolerance_comparator_test.dart`。
void installToleranceGoldenComparator() {
  final GoldenFileComparator current = goldenFileComparator;
  if (current is LocalFileComparator) {
    goldenFileComparator = ToleranceGoldenComparator(current.basedir);
  }
}

/// 跨平台光栅容差上限（差异像素占比）。实测 macOS vs Windows 基准最大 0.0010。
const double kGoldenMaxDiffRatio = 0.005;

/// [LocalFileComparator] 的容差版：差异比例 ≤ [kGoldenMaxDiffRatio] 视为通过。
class ToleranceGoldenComparator extends LocalFileComparator {
  // LocalFileComparator 从 testFile 的所在目录反推 basedir，所以这里把目录
  // Uri（结尾带 `/`）resolve 出一个同目录的哨兵文件名交回去。
  ToleranceGoldenComparator(Uri basedir) : super(basedir.resolve('test.dart'));

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final ComparisonResult result = await GoldenFileComparator.compareLists(
      imageBytes,
      await getGoldenBytes(golden),
    );
    if (result.passed || result.diffPercent <= kGoldenMaxDiffRatio) {
      result.dispose();
      return true;
    }
    final String error = await generateFailureOutput(result, golden, basedir);
    result.dispose();
    throw FlutterError(error);
  }
}

/// BUG-1400：把 `SharedPreferences` 的**平台实现**在整个 `test/` 套件里换成进程内存储。
///
/// 为什么这必须是套件级默认，而不是「受影响的测试各自补 `setUp`」：
///
/// `AppPaths` 的路径解析（`lib/src/storage/app_paths.dart` 的 `_configuredDataRootPath` /
/// `_prefsOrNull`）每次都要 await `SharedPreferences.getInstance()`，而 `AppPaths` 是运行时
/// 静态便捷层——封面抽取、字幕落点、缩略图、着色器列举等**页面级 fire-and-forget 链**全从它
/// 派生，因此任何 pump 起真实页面的 widget 测试都可能在 `pump()` 的 **fake async 相位**里
/// 发起它。没装 mock 时这次调用穿到**真实平台通道**，应答只能由真实事件循环投递，fake async
/// 相位收不到 ⇒ 该 future 永久挂起；而 `SharedPreferences` 把首次调用的 `Completer` 存在
/// **进程级静态字段**里，于是这**一次**调用就把本 isolate 后续所有 `AppPaths` 解析（包括
/// `runAsync` 里的）全部 join 到同一条死 future 上。症状是挂死 / `pumpAndSettle` 超时 /
/// 「A Timer is still pending」/ 资产回收断言计数偏少，且**跨用例传染**。
///
/// 触发面 = 「所有会 pump 真实页面的 widget 测试」，是一个**开放集合**：新页面测试天然继承
/// 这条陷阱，而它**默认沉默**（fire-and-forget 链挂住通常不报错，只在某个用例恰好 await 到
/// 派生路径时才炸），所以逐文件补 `setUp` 只能追认已经踩过的坑，永远慢一个文件。把默认值改
/// 成「进程内 prefs」直接让这个特殊情况不存在。
///
/// 行为等价性：[SharedPreferences.setMockInitialValues] 走的是
/// `SharedPreferencesStorePlatform.instance = InMemorySharedPreferencesStore`，**不经任何
/// 平台通道**，并顺手把静态 `_completer` 复位。对 `AppPaths` 而言，空存储读出的
/// `getString(...) == null` 与原先「通道不可用 → catch → null」逐字节同结论（默认根 / 扁平
/// 布局判定都不变）。仓库里也没有任何测试依赖「prefs 通道不可用」这一事实。
///
/// 只在这里装**一次**（刻意不是每个用例的 `setUp`）：这样它严格早于任何 `setUpAll` /
/// `setUp` / 用例体，绝不会覆盖测试自己播下的种子值。需要按用例隔离 prefs 的文件继续在自己
/// 的 `setUp` 里调 [SharedPreferences.setMockInitialValues]（那会晚于本次安装，正常生效）。
///
/// 守卫：`test/storage/app_paths_fakeasync_prefs_channel_test.dart`（行为断言 + 对本文件的
/// 正向源码规则）。
void installInMemorySharedPreferences() {
  SharedPreferences.setMockInitialValues(<String, Object>{});
}
