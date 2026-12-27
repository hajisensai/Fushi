// 下载流水线运行时（流水线 / 订阅 / 保活 / 刮削协调 / 补字幕 / 来源注册表 / 后端）与库的
// 「一代」的关系（架构重构 F6；BUG-1505 的主角）：
//
// * 握连接的那几样只在登记槽位的工厂里构造——异步准备途中这一代开始关闭时，什么都不会
//   建出来，准备好的来源 client 当场关掉；
// * 建出来的那一套登记在它那一代上，关库时先于连接收尾；
// * 重试开库后的下一代拿到的是按新连接重建的一套；
// * 同一代里的启动 / 重建串行，不会各建一套。
//
// 构造本体跑的是生产代码（`_buildVideoDownloadPipelineRuntime`），只有「准备外部来源
// client」这一步换成可卡住的替身。
import 'dart:async';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:drift/drift.dart' show QueryExecutor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/downloads/video_download_pipeline_runtime.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/startup/database_session.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/torrent/embedded_torrent_host.dart'
    show EmbeddedTorrentHostCapabilities;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';

import '../helpers/test_platform_services.dart';

final class _CountingDatabase extends FushiDatabase {
  _CountingDatabase(QueryExecutor executor) : super.forTesting(executor);

  int closeCalls = 0;

  /// 非 null：下一次「列媒体来源」（下载中心启动里算 resume 保留集合的第一步）卡在它上面。
  _Gate? sourcesGate;

  /// 「列媒体来源」被问了几次。
  int sourcesAsks = 0;

  @override
  Future<List<MediaSourceRow>> getAllMediaSources() {
    sourcesAsks++;
    final _Gate? gate = sourcesGate;
    sourcesGate = null;
    return gate == null
        ? super.getAllMediaSources()
        : gate.hold(super.getAllMediaSources);
  }

  final Completer<void> _backgroundWorkQuiesced = Completer<void>();

  /// 关库途中「本库名下的后台工作已退出」的那一刻完成。
  Future<void> get backgroundWorkQuiesced => _backgroundWorkQuiesced.future;

  @override
  Future<void> close() {
    closeCalls++;
    return super.close();
  }

  @override
  Future<void> quiesceBackgroundWork() =>
      super.quiesceBackgroundWork().whenComplete(() {
        if (!_backgroundWorkQuiesced.isCompleted) {
          _backgroundWorkQuiesced.complete();
        }
      });
}

/// 测试可控的闸：被测流程走到这一步时 [reached] 完成并停在这里，[open] 之后才往下走，
/// 这一步自己落地（含抛错）之后 [passed] 完成。
///
/// 用例要「等流程卡在某一点」「等卡住的那一步落地」时一律等这两个信号，不靠排空事件
/// 队列去猜：闸前面的步骤里有真实文件 IO（解析数据根、探测下载目录），它们什么时候完成
/// 与事件队列转了几轮没有关系——慢一点的机器上「转完了、流程还没走到闸」就是伪红。
class _Gate {
  final Completer<void> _reached = Completer<void>();
  final Completer<void> _opened = Completer<void>();
  final Completer<void> _passed = Completer<void>();

  /// 流程已经走到闸上（正卡在这里）。
  Future<void> get reached => _reached.future;

  /// 被卡住的那一步已经落地。
  Future<void> get passed => _passed.future;

  void open() => _opened.complete();

  /// 被测替身在要卡住的那一步调：先报到、等放行，再跑 [step]。
  Future<T> hold<T>(Future<T> Function() step) async {
    _reached.complete();
    try {
      await _opened.future;
      return await step();
    } finally {
      _passed.complete();
    }
  }
}

/// 只为数「被关了几次」的字幕来源。
class _ProbeSubtitleProvider implements VideoSubtitleProvider {
  int closes = 0;

  final Completer<void> _closed = Completer<void>();

  /// 第一次被关的那一刻完成。
  Future<void> get closed => _closed.future;

  @override
  String get id => 'probe';

  @override
  int get priority => 0;

  @override
  bool get allowsFreeProbeDownload => false;

  @override
  void close() {
    closes++;
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PipelineAppModel extends AppModel {
  _PipelineAppModel(this.dataDirectory) : super(testPlatformServices());

  /// 数据库目录 / 书库根（生产由 initialise 定）。
  final Directory dataDirectory;

  final List<_CountingDatabase> reopened = <_CountingDatabase>[];

  /// 每次「准备来源」交出的那一批，按调用顺序。
  final List<_ProbeSubtitleProvider> prepared = <_ProbeSubtitleProvider>[];

  /// 每次「准备来源」拿到的偏好仓库。
  final List<PreferencesRepository> preparedWith = <PreferencesRepository>[];

  /// 非 null：下一次准备卡在它上面。
  _Gate? prepareGate;

  /// 非 null：下一次准备（放行后）抛它。
  Object? prepareError;

  /// 下一代打开时「浏览」（下载中心）模块开不开。
  bool browseEnabledOnOpen = true;

  /// 非 null：内置引擎会话的 resume 落盘口（生产是工作 isolate 里的宿主）。
  EmbeddedResumeSnapshotSaver? resumeSaver;

  @override
  DownloadCenterHost createDownloadCenter() => _GenerationDownloadCenter(this);

  /// 生产由 initialise 定语言表；这里只需要一个确定的界面语言。
  @override
  Locale get appLocale => const Locale('en', 'US');

  @override
  Future<void> initialise() async {
    final _CountingDatabase db = _CountingDatabase(NativeDatabase.memory());
    reopened.add(db);
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    await prefs.setModuleEnabled(ModuleId.browse, browseEnabledOnOpen);
    wireLocalAudioForTesting(
      prefsRepo: prefs,
      databaseDirectory: dataDirectory,
    );
    wireDatabaseForTesting(db);
  }

  Future<VideoDownloadProviderSet> fakePrepareVideoDownloadProviders(
    PreferencesRepository prefs,
  ) async {
    preparedWith.add(prefs);
    final _Gate? gate = prepareGate;
    prepareGate = null;
    return gate == null ? _prepareNow() : gate.hold(_prepareNow);
  }

  Future<VideoDownloadProviderSet> _prepareNow() async {
    final Object? error = prepareError;
    if (error != null) {
      prepareError = null;
      // ignore: only_throw_errors
      throw error;
    }
    final _ProbeSubtitleProvider probe = _ProbeSubtitleProvider();
    prepared.add(probe);
    return VideoDownloadProviderSet(
      resources: VideoResourceRegistry(const []),
      subtitles: VideoSubtitleRegistry(<VideoSubtitleProvider>[probe]),
    );
  }
}

/// 替身模型的下载中心：resume 落盘口、DLL 探测与「准备来源」交给模型上的替身字段。
class _GenerationDownloadCenter extends DownloadCenterHost {
  _GenerationDownloadCenter(this._owner) : super(_owner);

  final _PipelineAppModel _owner;

  @override
  EmbeddedResumeSnapshotSaver? get embeddedResumeSnapshotSaver =>
      _owner.resumeSaver;

  /// 测试机上没有内置引擎的原生库。
  @override
  EmbeddedTorrentHostCapabilities? probeEmbeddedTorrentCapabilities() => null;

  @override
  Future<VideoDownloadProviderSet> prepareVideoDownloadProviders(
    PreferencesRepository prefs,
  ) => _owner.fakePrepareVideoDownloadProviders(prefs);
}

const String _runtimeLabel = 'videoDownloadPipelineRuntime';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_pipeline_runtime_gen_');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<_PipelineAppModel> opened() async {
    final _PipelineAppModel model = _PipelineAppModel(tmp)
      ..wireAppDirectoryForTesting(tmp);
    await model.initialise();
    return model;
  }

  List<String> ownedBySession(AppModel model) =>
      model.databaseSessionForTesting!.debugOwnedLabels.withSession;

  /// 下载中心的数据目录落在本用例的临时目录下（生产读 SharedPreferences 的 data_root）。
  Future<Directory> downloadsDirectory() async {
    AppPaths.debugDataRootReader = () async => tmp.path;
    addTearDown(() => AppPaths.debugDataRootReader = null);
    return AppPaths.areaDirectory(AppStorageArea.animeDownloads);
  }

  group('下载中心启动（startDownloadCenter，生产代码全程）', () {
    test('重试开库后下一代重新登记流水线运行时，旧的随上一代停', () async {
      await downloadsDirectory();
      final _PipelineAppModel model = await opened();
      // 直接调（不经吞错的入口）：启动里任何一步抛错都让用例红在原地。
      await model.downloadCenter.full.startDownloadCenter();
      final Object oldPipeline =
          model.downloadCenter.full.videoDownloadPipelineService!;
      expect(
        ownedBySession(model),
        containsAll(<String>['videoDownloadPipelineLaunch', _runtimeLabel]),
      );

      await model.retryInitialise();

      expect(model.reopened.first.closeCalls, 1);
      expect(ownedBySession(model), isNot(contains(_runtimeLabel)));
      expect(model.downloadCenter.full.videoDownloadPipelineService, isNull);

      await model.downloadCenter.full.ensureDownloadCenterRunning();

      expect(ownedBySession(model), contains(_runtimeLabel));
      expect(model.downloadCenter.full.videoDownloadPipelineService, isNotNull);
      expect(
        identical(
          model.downloadCenter.full.videoDownloadPipelineService,
          oldPipeline,
        ),
        isFalse,
      );
      expect(
        identical(model.preparedWith.last, model.prefsRepo),
        isTrue,
        reason: '下一代的运行时按下一代的偏好仓库建',
      );

      await model.closeDatabase();
      expect(model.reopened.last.closeCalls, 1);
    });

    test('上一代卡在算保留集合的启动，在下一代打开之后才醒：不写下一代的保留集合、'
        '不起任何服务', () async {
      await downloadsDirectory();
      final _PipelineAppModel model = await opened();
      final _CountingDatabase first = model.reopened.single;
      final _Gate gate = _Gate();
      first.sourcesGate = gate;
      final int asksBefore = first.sourcesAsks;

      final Future<void> stale = model.downloadCenter.full
          .ensureDownloadCenterRunning();
      await gate.reached;
      expect(
        first.sourcesAsks,
        asksBefore + 1,
        reason: '启动正卡在算 resume 保留集合（流水线拉起之前）',
      );

      // 下一代不自己起下载中心：之后出现的保留集合 / 服务只可能来自上一代的启动。
      model.browseEnabledOnOpen = false;
      await model.retryInitialise();
      await stale;
      final _CountingDatabase next = model.reopened.last;
      expect(identical(next, first), isFalse);

      // 卡住的那一步在下一代开着的时候落地。它后面没有任何续体可跑（启动早在上一代开始
      // 关闭时就停在了那个 await 上，`stale` 已落地）：落地的那一刻就是最终状态。
      gate.open();
      await gate.passed;

      expect(
        model.downloadCenter.full.torrentRetentionForTesting.keep,
        isNull,
        reason: '上一代读到一半的保留集合不能盖到下一代上（盖了 = 下一次剪枝按旧集合删 resume）',
      );
      expect(model.downloadCenter.full.videoDownloadPipelineService, isNull);
      expect(ownedBySession(model), isNot(contains(_runtimeLabel)));

      // 对照：下一代自己的启动照常算保留集合、拉起流水线运行时。
      await model.downloadCenter.full.startDownloadCenter();
      expect(
        model.downloadCenter.full.torrentRetentionForTesting.keep,
        isNotNull,
      );
      expect(ownedBySession(model), contains(_runtimeLabel));

      await model.closeDatabase();
    });
  });

  group('这一代的资源在关库排空期间发出的回调', () {
    const String hash = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

    /// 流水线刚投给内置引擎的任务。
    VideoDownloadJobRow embeddedJob() => const VideoDownloadJobRow(
      jobId: 'job-checkpoint',
      resourceProvider: 'nyaa:default',
      selectedResourceId: 'resource',
      magnetUri: null,
      resourceTitle: null,
      torrentHash: hash,
      metadataProvider: null,
      externalId: null,
      mediaKind: 'tv',
      discoveryCategory: null,
      title: 'title',
      year: null,
      season: null,
      coverUrl: null,
      backendKind: 'embedded',
      backendTaskId: hash,
      backendProfileId: 'default',
      fingerprint: 'embedded-test',
      category: 'fushi-video',
      targetSourceId: null,
      collectionId: null,
      organizationPolicy: 'library',
      subtitlePolicy: 'bestEffort',
      observedSavePath: null,
      targetRelativeRoot: null,
      lifecycle: VideoDownloadJobLifecycle.active,
      stage: VideoDownloadJobStage.enqueue,
      stageProgress: 0,
      priority: 0,
      attemptCount: 0,
      maxAttempts: 3,
      nextAttemptAt: null,
      claimedBy: null,
      claimExpiresAt: null,
      lastError: null,
      createdAt: 1,
      updatedAt: 2,
      completedAt: null,
    );

    test('在飞的投递后 checkpoint 完整跑完：保留集合按这一代的库刷新、resume 存完，'
        '之后连接才关', () async {
      await downloadsDirectory();
      final _PipelineAppModel model = await opened();
      final _CountingDatabase db = model.reopened.single;
      // 登记在下载中心的全部服务之前，所以收在它们之后：它被收掉 = 下载中心登记在这一代
      // 上的服务（番剧下载 / 订阅 / 流水线运行时）已经全部停完。
      final Completer<void> downloadCenterReleased = Completer<void>();
      model.databaseSessionForTesting!.own<void>(
        () {},
        (void _) => downloadCenterReleased.complete(),
        label: 'test.beforeDownloadCenter',
      );
      await model.downloadCenter.full.startDownloadCenter();
      expect(
        model.downloadCenter.full.torrentRetentionForTesting.keep,
        isNot(contains(hash)),
        reason: '启动时算的保留集合里还没有这个任务',
      );
      final DatabaseSession session = model.databaseSessionForTesting!;
      final VideoDownloadJobRow job = embeddedJob();
      await db.upsertVideoDownloadJob(job.toCompanion(false));

      // 落盘卡在内置引擎那一侧：记下它被调用时连接关没关、拿到的保留集合。
      final Completer<void> saveReached = Completer<void>();
      final Completer<void> saving = Completer<void>();
      final List<({Set<String>? keepIds, bool force, int connectionCloses})>
      saves = <({Set<String>? keepIds, bool force, int connectionCloses})>[];
      model.resumeSaver = ({bool force = false}) async {
        // 落盘按宿主持有的保留集合剪枝：记下落盘那一刻登记派生出的那份。
        final Set<String>? keepIds =
            model.downloadCenter.full.torrentRetentionForTesting.keep;
        saveReached.complete();
        await saving.future;
        saves.add((
          keepIds: keepIds,
          force: force,
          connectionCloses: db.closeCalls,
        ));
        return keepIds?.length;
      };

      // 流水线把任务投给后端之后、落 stage=download 之前的那一步——同一拍里关库（备份
      // 导入 / 数据根迁移：不给排空上限）。
      bool checkpointLanded = false;
      final Future<void> checkpoint = model
          .downloadCenter
          .full
          .videoDownloadPipelineService!
          .hooks
          .embeddedCheckpoint
          .valueOrNull!(job)
          .whenComplete(() => checkpointLanded = true);
      final Future<void> closing = model.closeDatabase();
      expect(session.isOpen, isFalse, reason: '关库一被调用，这一代就已经在关');

      // checkpoint 没有被这一代的关闭掐断：它在关闭开始之后照样读了库、走到了 resume 落盘。
      // （被掐断的 checkpoint 会不经落盘就先落地：一并等，红在下面这条断言上而不是超时。）
      await Future.any<void>(<Future<void>>[saveReached.future, checkpoint]);
      expect(
        saveReached.isCompleted,
        isTrue,
        reason: '在飞的 checkpoint 被这一代的关闭掐断了：没走到 resume 落盘',
      );
      // 关库走到它能走到的最远处：下载中心的服务停完、库名下的后台工作退出。再往后只剩
      // 「等在飞的回调落地」——漏了这一步的实现从这里起不经任何 IO 就会一路关到连接，
      // 所以这里排空一次事件队列足以把它照出来。
      await downloadCenterReleased.future;
      await db.backgroundWorkQuiesced;
      await pumpEventQueue();

      expect(checkpointLanded, isFalse, reason: 'checkpoint 还等在 resume 落盘上');
      expect(db.closeCalls, 0, reason: '在飞的 checkpoint 没落地，连接不能关');

      saving.complete();
      await checkpoint;
      await closing;

      expect(saves, hasLength(1));
      expect(saves.single.force, isTrue);
      expect(saves.single.keepIds, contains(hash), reason: '保留集合读自这一代的库');
      expect(saves.single.connectionCloses, 0, reason: '落盘先于关连接');
      expect(
        model.downloadCenter.full.torrentRetentionForTesting.keep,
        contains(hash),
        reason: '紧接着的数据根迁移 / 退出落盘按这份集合剪枝：必须是刷新过的',
      );
      expect(db.closeCalls, 1);
    });

    test('没有内置引擎会话时 checkpoint 什么都不做（不为存 resume 读库）', () async {
      final _PipelineAppModel model = await opened();
      await model.downloadCenter.full.launchVideoDownloadPipelineForTesting();

      await model
          .downloadCenter
          .full
          .videoDownloadPipelineService!
          .hooks
          .embeddedCheckpoint
          .valueOrNull!(embeddedJob());

      expect(model.downloadCenter.full.torrentRetentionForTesting.keep, isNull);
      await model.closeDatabase();
    });
  });

  test('建出来的那一套登记在它那一代上：关库时先停它、再关连接，槽位清空', () async {
    final _PipelineAppModel model = await opened();
    final _CountingDatabase db = model.reopened.single;

    await model.downloadCenter.full.launchVideoDownloadPipelineForTesting();

    final VideoDownloadPipelineService pipeline =
        model.downloadCenter.full.videoDownloadPipelineService!;
    expect(ownedBySession(model), contains(_runtimeLabel));
    expect(
      model.downloadCenter.full.videoDownloadSubscriptionService,
      isNotNull,
    );
    expect(model.downloadCenter.videoSubtitleBackfillService, isNotNull);
    expect(
      model.downloadCenter.videoSubtitleRegistry!.providers,
      model.prepared,
    );
    expect(model.downloadCenter.full.videoResourceRegistry, isNotNull);

    await model.closeDatabase();

    expect(db.closeCalls, 1);
    expect(model.downloadCenter.full.videoDownloadPipelineService, isNull);
    expect(model.downloadCenter.full.videoDownloadSubscriptionService, isNull);
    expect(model.downloadCenter.videoSubtitleBackfillService, isNull);
    expect(model.downloadCenter.videoSubtitleRegistry, isNull);
    expect(model.downloadCenter.full.videoResourceRegistry, isNull);
    expect(model.prepared.single.closes, 1, reason: '来源 client 随运行时关');
    expect(ownedBySession(model), isEmpty);
    // 已停的流水线不再接任务（它没有被留在一个关掉的连接上空转）。
    await expectLater(pipeline.dispose(), completes);
  });

  test('启动卡在准备来源时这一代开始关闭：握连接的对象一个都不建，准备好的 client 当场关', () async {
    final _PipelineAppModel model = await opened();
    final _CountingDatabase db = model.reopened.single;
    final _Gate gate = _Gate();
    model.prepareGate = gate;

    final Future<void> launching = model.downloadCenter.full
        .launchVideoDownloadPipelineForTesting();
    Object? launchError;
    final Future<void> landed = launching.then<void>(
      (_) {},
      onError: (Object e) {
        launchError = e;
      },
    );
    await gate.reached;
    expect(model.preparedWith, hasLength(1), reason: '启动正卡在准备来源上');

    final Future<void> closing = model.closeDatabase();
    await landed;
    await closing;
    expect(db.closeCalls, 1);
    expect(launchError, isA<Exception>(), reason: '启动停在那个 await 上');

    // 准备在关库之后才落地：不能再在已关的这一代上建任何东西。没人要的那批 client 落地后
    // 当场关——等到它真的被关（漏关时用例超时而红，不会悄悄过）。
    gate.open();
    await gate.passed;
    await model.prepared.single.closed;

    expect(model.downloadCenter.full.videoDownloadPipelineService, isNull);
    expect(model.downloadCenter.full.videoDownloadSubscriptionService, isNull);
    expect(ownedBySession(model), isEmpty);
    expect(model.prepared.single.closes, 1, reason: '没人要的那批 client 落地后当场关');
  });

  test('重建卡在准备来源时这一代开始关闭：旧的一套照常收掉，不在正在关的连接上再建一套', () async {
    final _PipelineAppModel model = await opened();
    final _CountingDatabase db = model.reopened.single;
    await model.downloadCenter.full.launchVideoDownloadPipelineForTesting();
    final _Gate gate = _Gate();
    model.prepareGate = gate;

    final Future<void> reloading = model.downloadCenter
        .reloadVideoDownloadPipelineRuntime();
    await gate.reached;
    expect(model.preparedWith, hasLength(2), reason: '重建正卡在准备来源上');
    expect(model.prepared.first.closes, 1, reason: '旧的一套已收掉');

    final Future<void> closing = model.closeDatabase();
    await reloading;
    await closing;
    gate.open();
    await gate.passed;
    await model.prepared.last.closed;

    expect(db.closeCalls, 1);
    expect(model.downloadCenter.full.videoDownloadPipelineService, isNull);
    expect(ownedBySession(model), isEmpty);
    expect(model.prepared, hasLength(2));
    expect(model.prepared.last.closes, 1);
  });

  test('重试开库后的下一代拿到的是按新连接、新偏好仓库重建的一套（BUG-1505 / 上一轮缺陷 5）', () async {
    final _PipelineAppModel model = await opened();
    final _CountingDatabase first = model.reopened.single;
    await model.downloadCenter.full.launchVideoDownloadPipelineForTesting();
    final VideoDownloadPipelineService oldPipeline =
        model.downloadCenter.full.videoDownloadPipelineService!;
    final PreferencesRepository oldPrefs = model.prefsRepo;

    await model.retryInitialise();

    expect(first.closeCalls, 1);
    expect(model.reopened, hasLength(2));
    expect(
      model.downloadCenter.full.videoDownloadPipelineService,
      isNull,
      reason: '旧一代的一套已随它收掉；下一代没说要之前不会凭空出现',
    );
    // 下一代没登记意图：设置变更不会把运行时带起来（意图不跨代）。
    await model.downloadCenter.reloadVideoDownloadPipelineRuntime();
    expect(model.downloadCenter.full.videoDownloadPipelineService, isNull);

    await model.downloadCenter.full.launchVideoDownloadPipelineForTesting();

    final VideoDownloadPipelineService next =
        model.downloadCenter.full.videoDownloadPipelineService!;
    expect(identical(next, oldPipeline), isFalse);
    expect(identical(model.preparedWith.last, model.prefsRepo), isTrue);
    expect(identical(model.preparedWith.last, oldPrefs), isFalse);
    expect(ownedBySession(model), contains(_runtimeLabel));
    expect(model.prepared.first.closes, 1);
    expect(model.prepared.last.closes, 0);

    await model.closeDatabase();
    expect(model.reopened.last.closeCalls, 1);
    expect(model.prepared.last.closes, 1);
  });

  test('旧一代卡住的启动在下一代开着的时候落地：不碰下一代，下一代自己的那一套不受影响', () async {
    final _PipelineAppModel model = await opened();
    final _Gate gate = _Gate();
    model.prepareGate = gate;
    final Future<void> stale = model.downloadCenter.full
        .launchVideoDownloadPipelineForTesting()
        .then<void>((_) {}, onError: (Object _) {});
    await gate.reached;

    await model.retryInitialise();
    await stale;
    await model.downloadCenter.full.launchVideoDownloadPipelineForTesting();
    final VideoDownloadPipelineService current =
        model.downloadCenter.full.videoDownloadPipelineService!;

    gate.open();
    await gate.passed;
    await model.prepared.last.closed;

    expect(
      identical(
        model.downloadCenter.full.videoDownloadPipelineService,
        current,
      ),
      isTrue,
    );
    expect(model.prepared, hasLength(2));
    // 落地顺序：下一代的那批先建好（没卡），旧一代那批后落地、当场关。
    expect(model.prepared.first.closes, 0);
    expect(model.prepared.last.closes, 1);
    expect(
      ownedBySession(model).where((String l) => l == _runtimeLabel),
      hasLength(1),
    );

    await model.closeDatabase();
  });

  test('并发的两次重建先后各跑一次，任何时刻只有一套运行时', () async {
    final _PipelineAppModel model = await opened();
    await model.downloadCenter.full.launchVideoDownloadPipelineForTesting();
    final _Gate gate = _Gate();
    model.prepareGate = gate;

    final Future<void> a = model.downloadCenter
        .reloadVideoDownloadPipelineRuntime();
    final Future<void> b = model.downloadCenter
        .reloadVideoDownloadPipelineRuntime();
    await gate.reached;
    expect(model.preparedWith, hasLength(2), reason: '第二次重建排在第一次后面，还没开始');

    gate.open();
    await Future.wait(<Future<void>>[a, b]);

    expect(model.prepared, hasLength(3));
    expect(
      <int>[for (final _ProbeSubtitleProvider p in model.prepared) p.closes],
      <int>[1, 1, 0],
    );
    expect(
      model.downloadCenter.videoSubtitleRegistry!.providers.single,
      model.prepared.last,
    );
    expect(
      ownedBySession(model).where((String l) => l == _runtimeLabel),
      hasLength(1),
    );

    await model.closeDatabase();
    expect(model.prepared.last.closes, 1);
  });

  test('启动失败后意图还在：下一次设置变更把运行时救活（BUG-1738）', () async {
    final _PipelineAppModel model = await opened();
    model.prepareError = StateError('provider setup failed');

    await expectLater(
      model.downloadCenter.full.launchVideoDownloadPipelineForTesting(),
      throwsStateError,
    );
    expect(model.downloadCenter.full.videoDownloadPipelineService, isNull);

    await model.downloadCenter.reloadVideoDownloadPipelineRuntime();

    expect(model.downloadCenter.full.videoDownloadPipelineService, isNotNull);
    await model.closeDatabase();
  });

  test('销毁模型（不关连接）同样收掉这一代的运行时', () async {
    final _PipelineAppModel model = await opened();
    final _CountingDatabase db = model.reopened.single;
    await model.downloadCenter.full.launchVideoDownloadPipelineForTesting();

    model.dispose();
    await model.prepared.single.closed;

    expect(model.prepared.single.closes, 1);
    expect(db.closeCalls, 0);
    await db.close();
  });
}
