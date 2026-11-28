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
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/media/video/download/video_subtitle_registry.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';

import '../helpers/test_platform_services.dart';

class _CountingDatabase extends FushiDatabase {
  _CountingDatabase(QueryExecutor executor) : super.forTesting(executor);

  int closeCalls = 0;

  @override
  Future<void> close() {
    closeCalls++;
    return super.close();
  }
}

/// 只为数「被关了几次」的字幕来源。
class _ProbeSubtitleProvider implements VideoSubtitleProvider {
  int closes = 0;

  @override
  String get id => 'probe';

  @override
  int get priority => 0;

  @override
  bool get allowsFreeProbeDownload => false;

  @override
  void close() => closes++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PipelineAppModel extends AppModel {
  _PipelineAppModel() : super(testPlatformServices());

  final List<_CountingDatabase> reopened = <_CountingDatabase>[];

  /// 每次「准备来源」交出的那一批，按调用顺序。
  final List<_ProbeSubtitleProvider> prepared = <_ProbeSubtitleProvider>[];

  /// 每次「准备来源」拿到的偏好仓库。
  final List<PreferencesRepository> preparedWith = <PreferencesRepository>[];

  /// 非 null：下一次准备卡在它上面。
  Completer<void>? prepareGate;

  /// 非 null：下一次准备（放行后）抛它。
  Object? prepareError;

  /// 生产由 initialise 定语言表；这里只需要一个确定的界面语言。
  @override
  Locale get appLocale => const Locale('en', 'US');

  @override
  Future<void> initialise() async {
    final _CountingDatabase db = _CountingDatabase(NativeDatabase.memory());
    reopened.add(db);
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    wirePreferencesForTesting(prefs);
    wireDatabaseForTesting(db);
  }

  @override
  Future<VideoDownloadProviderSet> prepareVideoDownloadProviders(
    PreferencesRepository prefs,
  ) async {
    preparedWith.add(prefs);
    final Completer<void>? gate = prepareGate;
    prepareGate = null;
    if (gate != null) await gate.future;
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
    final _PipelineAppModel model = _PipelineAppModel()
      ..wireAppDirectoryForTesting(tmp);
    await model.initialise();
    return model;
  }

  List<String> ownedBySession(AppModel model) =>
      model.databaseSessionForTesting!.debugOwnedLabels.withSession;

  test('建出来的那一套登记在它那一代上：关库时先停它、再关连接，槽位清空', () async {
    final _PipelineAppModel model = await opened();
    final _CountingDatabase db = model.reopened.single;

    await model.launchVideoDownloadPipelineForTesting();

    final VideoDownloadPipelineService pipeline =
        model.videoDownloadPipelineService!;
    expect(ownedBySession(model), contains(_runtimeLabel));
    expect(model.videoDownloadSubscriptionService, isNotNull);
    expect(model.videoSubtitleBackfillService, isNotNull);
    expect(model.videoSubtitleRegistry!.providers, model.prepared);
    expect(model.videoResourceRegistry, isNotNull);

    await model.closeDatabase();

    expect(db.closeCalls, 1);
    expect(model.videoDownloadPipelineService, isNull);
    expect(model.videoDownloadSubscriptionService, isNull);
    expect(model.videoSubtitleBackfillService, isNull);
    expect(model.videoSubtitleRegistry, isNull);
    expect(model.videoResourceRegistry, isNull);
    expect(model.prepared.single.closes, 1, reason: '来源 client 随运行时关');
    expect(ownedBySession(model), isEmpty);
    // 已停的流水线不再接任务（它没有被留在一个关掉的连接上空转）。
    await expectLater(pipeline.dispose(), completes);
  });

  test('启动卡在准备来源时这一代开始关闭：握连接的对象一个都不建，准备好的 client 当场关', () async {
    final _PipelineAppModel model = await opened();
    final _CountingDatabase db = model.reopened.single;
    final Completer<void> gate = Completer<void>();
    model.prepareGate = gate;

    final Future<void> launching = model
        .launchVideoDownloadPipelineForTesting();
    Object? launchError;
    final Future<void> landed = launching.then<void>(
      (_) {},
      onError: (Object e) {
        launchError = e;
      },
    );
    await pumpEventQueue();
    expect(model.preparedWith, hasLength(1), reason: '启动正卡在准备来源上');

    final Future<void> closing = model.closeDatabase();
    await landed;
    await closing;
    expect(db.closeCalls, 1);
    expect(launchError, isA<Exception>(), reason: '启动停在那个 await 上');

    // 准备在关库之后才落地：不能再在已关的这一代上建任何东西。
    gate.complete();
    await pumpEventQueue();

    expect(model.videoDownloadPipelineService, isNull);
    expect(model.videoDownloadSubscriptionService, isNull);
    expect(ownedBySession(model), isEmpty);
    expect(model.prepared.single.closes, 1, reason: '没人要的那批 client 落地后当场关');
  });

  test('重建卡在准备来源时这一代开始关闭：旧的一套照常收掉，不在正在关的连接上再建一套', () async {
    final _PipelineAppModel model = await opened();
    final _CountingDatabase db = model.reopened.single;
    await model.launchVideoDownloadPipelineForTesting();
    final Completer<void> gate = Completer<void>();
    model.prepareGate = gate;

    final Future<void> reloading = model.reloadVideoDownloadPipelineRuntime();
    await pumpEventQueue();
    expect(model.preparedWith, hasLength(2), reason: '重建正卡在准备来源上');
    expect(model.prepared.first.closes, 1, reason: '旧的一套已收掉');

    final Future<void> closing = model.closeDatabase();
    await reloading;
    await closing;
    gate.complete();
    await pumpEventQueue();

    expect(db.closeCalls, 1);
    expect(model.videoDownloadPipelineService, isNull);
    expect(ownedBySession(model), isEmpty);
    expect(model.prepared, hasLength(2));
    expect(model.prepared.last.closes, 1);
  });

  test('重试开库后的下一代拿到的是按新连接、新偏好仓库重建的一套（BUG-1505 / 上一轮缺陷 5）', () async {
    final _PipelineAppModel model = await opened();
    final _CountingDatabase first = model.reopened.single;
    await model.launchVideoDownloadPipelineForTesting();
    final VideoDownloadPipelineService oldPipeline =
        model.videoDownloadPipelineService!;
    final PreferencesRepository oldPrefs = model.prefsRepo;

    await model.retryInitialise();

    expect(first.closeCalls, 1);
    expect(model.reopened, hasLength(2));
    expect(
      model.videoDownloadPipelineService,
      isNull,
      reason: '旧一代的一套已随它收掉；下一代没说要之前不会凭空出现',
    );
    // 下一代没登记意图：设置变更不会把运行时带起来（意图不跨代）。
    await model.reloadVideoDownloadPipelineRuntime();
    expect(model.videoDownloadPipelineService, isNull);

    await model.launchVideoDownloadPipelineForTesting();

    final VideoDownloadPipelineService next =
        model.videoDownloadPipelineService!;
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
    final Completer<void> gate = Completer<void>();
    model.prepareGate = gate;
    final Future<void> stale = model
        .launchVideoDownloadPipelineForTesting()
        .then<void>((_) {}, onError: (Object _) {});
    await pumpEventQueue();

    await model.retryInitialise();
    await stale;
    await model.launchVideoDownloadPipelineForTesting();
    final VideoDownloadPipelineService current =
        model.videoDownloadPipelineService!;

    gate.complete();
    await pumpEventQueue();

    expect(identical(model.videoDownloadPipelineService, current), isTrue);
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
    await model.launchVideoDownloadPipelineForTesting();
    final Completer<void> gate = Completer<void>();
    model.prepareGate = gate;

    final Future<void> a = model.reloadVideoDownloadPipelineRuntime();
    final Future<void> b = model.reloadVideoDownloadPipelineRuntime();
    await pumpEventQueue();
    expect(model.preparedWith, hasLength(2), reason: '第二次重建排在第一次后面，还没开始');

    gate.complete();
    await Future.wait(<Future<void>>[a, b]);

    expect(model.prepared, hasLength(3));
    expect(
      <int>[for (final _ProbeSubtitleProvider p in model.prepared) p.closes],
      <int>[1, 1, 0],
    );
    expect(model.videoSubtitleRegistry!.providers.single, model.prepared.last);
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
      model.launchVideoDownloadPipelineForTesting(),
      throwsStateError,
    );
    expect(model.videoDownloadPipelineService, isNull);

    await model.reloadVideoDownloadPipelineRuntime();

    expect(model.videoDownloadPipelineService, isNotNull);
    await model.closeDatabase();
  });

  test('销毁模型（不关连接）同样收掉这一代的运行时', () async {
    final _PipelineAppModel model = await opened();
    final _CountingDatabase db = model.reopened.single;
    await model.launchVideoDownloadPipelineForTesting();

    model.dispose();
    await pumpEventQueue();

    expect(model.prepared.single.closes, 1);
    expect(db.closeCalls, 0);
    await db.close();
  });
}
