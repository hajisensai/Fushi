/// 本机模型资产（ASR 包、MOSS、漫画 OCR、GPU 运行时……）安装的**唯一调度层**。
///
/// 为什么有它（架构重构 I4，审计 model-provisioning-duplicated）：以前「单飞 +
/// 进度归并 + 最近一次失败原因 + 取消」写了好几份——`SharedModelDownloads`（单飞）、
/// 叠在它上面的 `AsrModelDownloads`（槽位 / 进度 / lastError / GPU 附带下载）、
/// `MangaOcrModelDownloads`（同一套槽位又写一遍、没复用单飞）、GPU 运行时自己的
/// `_installing` 集合，再加上转录弹层 / 自动转录 / 视频字幕端口各自手写的
/// 「plan → 下载 → 再 plan 复核」与 `completedBytes / lastFileTotal` 累加。同一类
/// bug 因此修一处漏一处：BUG-3693（两个写者写坏 `.part`）、BUG-4128（就绪判定随
/// 显存预算翻转）、BUG-5292（歌曲档按推荐变体重下整套识别权重）。
///
/// 分工：
/// - **本类**只管调度：按 [ModelAsset.id] 单飞、硬依赖先装（[ModelAsset.requires]）、
///   装完复核、随行资产（[ModelAsset.companions]，失败不算本资产失败）、进度归并、
///   最近一次失败原因、取消。它不知道任何一种模型的文件清单。
/// - **就绪判据与安装**由各 provider 实现 [ModelAsset]：ASR 包住上游的 pack / store，
///   OCR、GPU 运行时、MOSS 各一个 adapter。
///
/// 纯 Dart（fushi_engine 禁 Flutter）：变更通知走 [EngineChangeNotifier]，app 层
/// 要 `Listenable` 时用 `EngineListenable` 包一层。
library;

import 'dart:async';

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_notifier.dart';
import 'package:fushi_engine/model_assets/model_write_revision.dart';
import 'package:fushi_engine/utils/net/download_failure.dart';
import 'package:meta/meta.dart';

/// 一份资产此刻在盘上的状态（[ModelAsset.readiness] 的结果）。
@immutable
class ModelAssetReadiness {
  const ModelAssetReadiness({
    required this.ready,
    this.totalBytes,
    this.obtainedBytes = 0,
  });

  /// 能直接用（成员齐全且通过该种类自己的校验）。
  final bool ready;

  /// [ModelAsset.install] 这一次会报告的字节总量（provider 自定口径，与它的进度
  /// 事件同口径）；null = 事先不知道（进度只显示已收）。
  final int? totalBytes;

  /// 已在盘上的字节（展示用）。
  final int obtainedBytes;

  int get remainingBytes {
    final int? total = totalBytes;
    if (total == null) return 0;
    final int left = total - obtainedBytes;
    return left < 0 ? 0 : left;
  }
}

/// [ModelAsset.install] 流里的一条：某个成员（文件 / 归档条目）此刻已收的字节。
///
/// 同一个 [item] 会连发多条递增值——归并按「每个成员取最新值再求和」，不累加。
@immutable
class ModelAssetItemProgress {
  const ModelAssetItemProgress({
    required this.item,
    required this.receivedBytes,
  });

  final String item;
  final int receivedBytes;
}

/// 一份可安装的本机资产。实现方只回答两件事：现在就绪没有（[readiness]），以及
/// 怎么把缺的装上（[install]）。单飞、依赖顺序、复核、进度、取消都归
/// [ModelAssetManager]。
abstract class ModelAsset {
  const ModelAsset();

  /// 单飞键：一份磁盘目录一个。同一时刻同键只有一个安装在写。
  String get id;

  /// 硬依赖：先于本资产装好；任一失败 / 被取消，本资产随之失败 / 取消。
  List<ModelAsset> get requires => const <ModelAsset>[];

  /// 随行资产：**本资产这一次真的装了东西**之后接着装（例：Windows 上模型下完
  /// 顺带装这台显卡对应的 GPU 运行时）。随行资产失败不算本资产失败，原因记在
  /// [ModelAssetManager.lastCompanionErrorOf]。
  Future<List<ModelAsset>> companions() async => const <ModelAsset>[];

  /// 就绪判据（各种类自己的：文件字节数 / sha / marker / 上游清单……）。
  Future<ModelAssetReadiness> readiness();

  /// 把缺的成员装上；流结束 = 装完（之后由管理器复核 [readiness]），以错误结束 =
  /// 失败。取消订阅 = 取消：实现方在 `finally` 里收尾（关连接、留 `.part` 续传），
  /// 管理器等这一步真正返回后才放出单飞键。
  ///
  /// 只由管理器调用（单飞 / 进度 / 取消都在管理器里）：标 `@visibleForOverriding`，
  /// 库外拿 [ModelAsset] 直调就是 analyzer warning；各 provider 的覆写也要标（analyzer
  /// 只看被调用的那个元素自己的注解），app 侧守卫
  /// `model_asset_provisioning_guard_test.dart` 核对。
  @visibleForOverriding
  Stream<ModelAssetItemProgress> install();
}

/// 一次安装（含它等的依赖与随行资产）的归并进度快照。
@immutable
class ModelAssetProgress {
  const ModelAssetProgress({
    required this.receivedBytes,
    required this.totalBytes,
    required this.currentItem,
    required this.cancelling,
  });

  /// 已收字节：各成员最新值之和。
  final int receivedBytes;

  /// 预期总字节；null = 未知。
  final int? totalBytes;

  /// 最近一条进度的成员名；还没收到进度时为 null。
  final String? currentItem;

  /// 已请求取消、正在等安装方收尾（收尾前文件仍归安装方，删除入口应保持禁用）。
  final bool cancelling;

  /// 0..1；总量未知时为 null。
  double? get fraction {
    final int? total = totalBytes;
    if (total == null || total <= 0) return null;
    return (receivedBytes / total).clamp(0.0, 1.0);
  }
}

/// 安装被 [ModelAssetManager.cancel] 取消（自己或它等的硬依赖被取消）。
class ModelAssetCancelled implements Exception {
  const ModelAssetCancelled(this.assetId);

  final String assetId;

  @override
  String toString() => 'ModelAssetCancelled: $assetId';
}

/// 安装流正常结束，复核 [ModelAsset.readiness] 仍未就绪。
class ModelAssetIncomplete implements Exception {
  const ModelAssetIncomplete(this.assetId);

  final String assetId;

  @override
  String toString() =>
      'Model asset $assetId is still incomplete after download';
}

/// 一次安装的结局（[ModelAssetManager.start] 的回调参数）。
@immutable
class ModelAssetOutcome {
  const ModelAssetOutcome({this.error, this.companionError});

  /// 本资产安装失败的原因；null = 成功。取消不回调。
  final Object? error;

  /// 随行资产失败的原因（本资产照样算成功）。
  final Object? companionError;
}

/// 见文件头。
class ModelAssetManager extends EngineChangeNotifier {
  final Map<String, ModelWriteRevision> _versions =
      <String, ModelWriteRevision>{};
  ModelWriteRevision versionOf(String id) =>
      _versions.putIfAbsent(id, ModelWriteRevision.new);

  final Map<String, _Flight> _flights = <String, _Flight>{};
  final Map<String, String> _lastErrors = <String, String>{};
  final Map<String, String> _lastCompanionErrors = <String, String>{};
  bool _disposed = false;

  /// [id] 是否正在安装（含取消收尾中）。
  bool isInstalling(String id) => _flights.containsKey(id);

  /// 此刻在装的全部资产 id（含取消收尾中）。
  List<String> get installingIds => List<String>.unmodifiable(_flights.keys);

  /// [id] 进行中安装的归并进度；没在装时为 null。
  ModelAssetProgress? progressOf(String id) => _flights[id]?.snapshot();

  /// [id] 最近一次安装失败的原因；没失败过 / 重新开始安装后为 null。取消不记。
  String? lastErrorOf(String id) => _lastErrors[id];

  /// [id] 最近一次随行资产失败的原因；重新开始安装后为 null。
  String? lastCompanionErrorOf(String id) => _lastCompanionErrors[id];

  /// 确保 [asset] 就绪：没在装时起一次安装（依赖先装、装完复核），已在装时挂上去。
  ///
  /// 返回的流先补一条当前快照，之后每条进度一条快照；**[asset] 自己的**就绪判据
  /// 通过即正常结束（本来就绪的立刻结束），失败以原错误结束，被取消以
  /// [ModelAssetCancelled] 结束。**监听方取消订阅（关弹层）不停安装**——只有
  /// [cancel] 才停。
  ///
  /// 同键已在装、但在装的是另一个资产对象（同一份目录的另一个变体 / 另一份加速
  /// 偏好）时：先挂上去等它写完（同目录不能有第二个写者），它成功后再按 [asset]
  /// 自己的 [ModelAsset.readiness] 复核，不就绪就以 [asset] 另起一飞——「装完复核」
  /// 对每个调用方都成立，不只对发起方。
  ///
  /// 同键那一飞正在取消收尾（点了取消马上又点下载）：不挂到这份注定以取消结束的
  /// 安装上，等它收尾放出单飞键后以 [asset] 重新起飞。
  ///
  /// [onCompanionError]：随行资产失败时回调（本次调用方关心时传，例：转录弹层
  /// 弹提示）。挂到已在跑的安装上也会收到。
  Stream<ModelAssetProgress> ensure(
    ModelAsset asset, {
    void Function(Object error)? onCompanionError,
  }) {
    final _Flight? running = _flights[asset.id];
    if (running != null && running.cancelling) {
      return _ensureWhen(() => running._done.future, asset, onCompanionError);
    }
    if (running != null && !identical(running.asset, asset)) {
      return _ensureAfter(running, asset, onCompanionError);
    }
    if (running == null && versionOf(asset.id).busy) {
      // 撤销正占用这份目录：排在它之后起飞，命令不丢。
      return _ensureWhen(versionOf(asset.id).whenFree, asset, onCompanionError);
    }
    final _Flight flight = running ?? _launch(asset);
    if (onCompanionError != null) {
      flight.companionErrorHandlers.add(onCompanionError);
    }
    return flight.watchProgress();
  }

  /// [ensure] 遇上暂时起不了飞的情形：同键那一飞正在取消收尾（等它结束、键已放出），
  /// 或撤销正占用这份目录（等撤销连同收尾结束）。[ready] 完成后再 [ensure] 一次。
  Stream<ModelAssetProgress> _ensureWhen(
    Future<void> Function() ready,
    ModelAsset asset,
    void Function(Object error)? onCompanionError,
  ) {
    late final StreamController<ModelAssetProgress> out;
    StreamSubscription<ModelAssetProgress>? inner;
    bool cancelled = false;
    out = StreamController<ModelAssetProgress>(
      onListen: () {
        unawaited(
          ready().then((_) {
            if (cancelled || out.isClosed) return;
            inner = ensure(asset, onCompanionError: onCompanionError).listen(
              out.add,
              onError: out.addError,
              onDone: () => unawaited(out.close()),
            );
          }),
        );
      },
      onCancel: () {
        cancelled = true;
        return inner?.cancel();
      },
    );
    return out.stream;
  }

  /// [ensure] 挂到别的资产对象的飞行上：转发它的进度，它成功结束后按 [asset] 自己
  /// 的就绪判据复核，不就绪再 [ensure] 一次（那时键已放出，以 [asset] 起飞）。
  Stream<ModelAssetProgress> _ensureAfter(
    _Flight running,
    ModelAsset asset,
    void Function(Object error)? onCompanionError,
  ) {
    if (onCompanionError != null) {
      running.companionErrorHandlers.add(onCompanionError);
    }
    late final StreamController<ModelAssetProgress> out;
    StreamSubscription<ModelAssetProgress>? inner;
    // 监听方在复核 readiness 的那次 await 里取消订阅：不再以 [asset] 另起一飞。
    bool cancelled = false;
    void forward(
      Stream<ModelAssetProgress> source, {
      required Future<void> Function() onDone,
    }) {
      inner = source.listen(
        out.add,
        onError: (Object e, StackTrace stack) {
          out.addError(e, stack);
          unawaited(out.close());
        },
        onDone: () => unawaited(onDone()),
        cancelOnError: true,
      );
    }

    out = StreamController<ModelAssetProgress>(
      onListen: () => forward(
        running.watchProgress(),
        onDone: () async {
          try {
            if ((await asset.readiness()).ready) {
              await out.close();
              return;
            }
          } on Object catch (e, stack) {
            out.addError(e, stack);
            await out.close();
            return;
          }
          if (cancelled || out.isClosed) return;
          forward(
            ensure(asset, onCompanionError: onCompanionError),
            onDone: () => out.close(),
          );
        },
      ),
      onCancel: () {
        cancelled = true;
        return inner?.cancel();
      },
    );
    return out.stream;
  }

  /// 接回 [id] 进行中的安装；没在装时为 null（页面初始化时用，不发起安装）。
  Stream<ModelAssetProgress>? attach(String id) =>
      _flights[id]?.watchProgress();

  /// 在后台起一次安装，订阅归管理器（不归页面）；结束时回调 [onFinished]（取消
  /// 不回调）。已在装时返回 false，不另起、也不改挂回调。撤销正占用这份目录时
  /// 接下命令、排在撤销（含收尾）之后起飞，返回 true。
  bool start(
    ModelAsset asset, {
    void Function(ModelAssetOutcome outcome)? onFinished,
  }) {
    if (_disposed || _flights.containsKey(asset.id)) return false;
    final ModelWriteRevision version = versionOf(asset.id);
    if (version.busy) {
      unawaited(
        version.whenFree().then((_) {
          start(asset, onFinished: onFinished);
        }),
      );
      return true;
    }
    _launch(asset).onFinished = onFinished;
    return true;
  }

  /// 停掉 [id] 的安装，等安装方确认收尾（已落盘的 `.part` 留着，下次续传）后才
  /// 放出单飞键。它自己发起的随行资产一并停；它挂上去等的硬依赖（别人也可能在等）
  /// 不停。挂着的监听方收到 [ModelAssetCancelled]。
  ///
  /// 撤销正占用时排在它之后执行（不吞掉用户的取消）。
  Future<void> cancel(String id) async {
    if (!_flights.containsKey(id)) return;
    await versionOf(id).advanceThen(() async {
      await _flights[id]?.cancel();
    });
  }

  /// 起飞。调用方已确认这份资产没被撤销占用（[ModelWriteRevision.busy]）。
  _Flight _launch(ModelAsset asset) {
    versionOf(asset.id).advanceNow();
    final _Flight flight = _Flight(this, asset);
    _flights[asset.id] = flight;
    _lastErrors.remove(asset.id);
    _lastCompanionErrors.remove(asset.id);
    unawaited(flight.run());
    _notify();
    return flight;
  }

  /// 等 [asset] 就绪，供另一份安装把它当依赖 / 随行资产用：已在装就挂上去，没在装
  /// 且未就绪就以它自己的单飞键另起一份（别人也能挂上来）。`flight` 为 null = 本来
  /// 就绪；`launched` = 这份是这次调用起的（不是挂到别人起的那份上）。
  Future<({_Flight? flight, bool launched})> _flightFor(
    ModelAsset asset,
  ) async {
    final _Flight? running = _flights[asset.id];
    if (running != null) return (flight: running, launched: false);
    if ((await asset.readiness()).ready) return (flight: null, launched: false);
    await versionOf(asset.id).whenFree();
    final _Flight? raced = _flights[asset.id];
    if (raced != null) return (flight: raced, launched: false);
    return (flight: _launch(asset), launched: true);
  }

  void _ended(_Flight flight) {
    if (!identical(_flights[flight.asset.id], flight)) return;
    _flights.remove(flight.asset.id);
    final Object? error = flight.error;
    if (error != null && error is! ModelAssetCancelled) {
      _lastErrors[flight.asset.id] = describeDownloadFailure(error);
      // 失败只弹一次性提示的话，事后「下到一半停了」日志里什么都没有。
      engineLog.log(
        'ModelAssetManager[${flight.asset.id}]',
        // BUG-5995：日志也带失败的主机 / 文件。
        describeDownloadFailure(error),
        flight._stack,
      );
    }
    final Object? companionError = flight.companionError;
    if (companionError != null) {
      _lastCompanionErrors[flight.asset.id] = '$companionError';
    }
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final _Flight flight in List<_Flight>.of(_flights.values)) {
      unawaited(flight.cancel());
    }
    _flights.clear();
    super.dispose();
  }
}

/// 一份安装的监听方（内部：依赖方挂到被依赖方上；外部：[_Flight.watchProgress]）。
class _Listener {
  _Listener({required this.onItem, required this.onEnd});

  final void Function(String item, int receivedBytes) onItem;
  final void Function(Object? error, StackTrace? stack) onEnd;
}

class _Flight {
  _Flight(this.manager, this.asset);

  final ModelAssetManager manager;
  final ModelAsset asset;

  /// 每个成员最新的已收字节（含挂上去的依赖 / 随行资产转来的）。
  final Map<String, int> _items = <String, int>{};
  String? _currentItem;

  /// 本资产自己声明的总量；null = 未知。
  int? _ownTotal = 0;

  /// 挂上去的依赖 / 随行安装：总量按它们的实时值算。
  final List<_Flight> _joined = <_Flight>[];

  /// 本安装自己发起的随行安装（取消本安装时一并停）。
  final List<_Flight> _launchedCompanions = <_Flight>[];

  final List<_Listener> _listeners = <_Listener>[];
  final List<void Function(Object error)> companionErrorHandlers =
      <void Function(Object error)>[];
  void Function(ModelAssetOutcome outcome)? onFinished;

  bool cancelling = false;
  bool _ended = false;
  Object? error;
  StackTrace? _stack;
  Object? companionError;

  /// 正在跑的那一步（安装流 / 挂在依赖上）：取消时由 [cancel] 收尾后以
  /// [ModelAssetCancelled] 完成。
  Completer<void>? _step;
  Future<void> Function()? _stopStep;

  int? get total {
    int? sum = _ownTotal;
    for (final _Flight joined in _joined) {
      final int? t = joined.total;
      if (sum == null || t == null) return null;
      sum += t;
    }
    return sum;
  }

  ModelAssetProgress snapshot() => ModelAssetProgress(
    receivedBytes: _items.values.fold<int>(0, (int a, int b) => a + b),
    totalBytes: total,
    currentItem: _currentItem,
    cancelling: cancelling,
  );

  Future<void> run() async {
    try {
      for (final ModelAsset dependency in asset.requires) {
        await _awaitReady(dependency);
      }
      _throwIfCancelled();
      final ModelAssetReadiness before = await asset.readiness();
      if (!before.ready) {
        _throwIfCancelled();
        // 随行资产在装本资产之前就定下来、把它们还缺的字节算进总量：进度条从一开始
        // 就是「模型 + GPU 运行时」的全量，不在模型下完时往回跳。
        final List<ModelAsset> companions = await _plannedCompanions();
        _addOwnTotal(before.totalBytes);
        await _pump(asset.install);
        _throwIfCancelled();
        if (!(await asset.readiness()).ready) {
          throw ModelAssetIncomplete(asset.id);
        }
        await _installCompanions(companions);
      }
      _end(null, null);
    } on Object catch (e, stack) {
      _end(e, stack);
    }
  }

  /// 本资产要装时随行的、还没就绪的那些（总量已计入 [_ownTotal]）。查询失败按
  /// 随行失败记，不拦本资产。
  Future<List<ModelAsset>> _plannedCompanions() async {
    final List<ModelAsset> planned = <ModelAsset>[];
    try {
      for (final ModelAsset companion in await asset.companions()) {
        final ModelAssetReadiness r = await companion.readiness();
        if (r.ready && !manager.isInstalling(companion.id)) continue;
        planned.add(companion);
        _addOwnTotal(r.totalBytes);
      }
    } on Object catch (e) {
      _companionFailed(e);
    }
    return planned;
  }

  Future<void> _installCompanions(List<ModelAsset> companions) async {
    for (final ModelAsset companion in companions) {
      _throwIfCancelled();
      try {
        await _awaitReady(companion, companion: true);
      } on ModelAssetCancelled {
        // 本安装被取消时随行那份也被停：按本安装取消处理；别人取消了随行那份则
        // 只当随行失败，模型本身已装好。
        _throwIfCancelled();
        _companionFailed(ModelAssetCancelled(companion.id));
      } on Object catch (e) {
        _companionFailed(e);
      }
    }
  }

  /// 等 [other] 就绪（硬依赖 / 随行资产）：已在装就挂上去，没在装且未就绪就以
  /// 它自己的单飞键另起。挂上去的那一飞装的若是同键的另一个资产对象，它结束后
  /// 按 [other] 自己的判据复核，不就绪再来一轮（与 [ModelAssetManager.ensure]
  /// 同一条「每个调用方都复核」）。[companion] = 随行：本安装发起的那份记进
  /// [_launchedCompanions]（取消本安装时一并停），进度不计进总量（已在
  /// [_plannedCompanions] 里按它的缺口算过）。
  Future<void> _awaitReady(ModelAsset other, {bool companion = false}) async {
    while (true) {
      _throwIfCancelled();
      final (:_Flight? flight, :bool launched) = await manager._flightFor(
        other,
      );
      if (flight == null) return;
      if (companion && launched) {
        _launchedCompanions.add(flight);
        // 取消闸门：_flightFor 的 await 期间本安装已被取消时，cancel() 已经遍历
        // 过 [_launchedCompanions]，这份新起的随行要在这里同步停掉。
        if (cancelling) {
          await flight.cancel();
          _throwIfCancelled();
        }
      }
      await _join(flight, countTotal: !companion);
      if (identical(flight.asset, other)) return;
      if ((await other.readiness()).ready) return;
    }
  }

  void _companionFailed(Object e) {
    companionError = e;
    for (final void Function(Object error) handler
        in List<void Function(Object error)>.of(companionErrorHandlers)) {
      handler(e);
    }
  }

  void _throwIfCancelled() {
    if (cancelling) throw ModelAssetCancelled(asset.id);
  }

  void _addOwnTotal(int? bytes) {
    final int? own = _ownTotal;
    _ownTotal = (own == null || bytes == null) ? null : own + bytes;
    manager._notify();
  }

  void _record(String item, int receivedBytes) {
    _items[item] = receivedBytes;
    _currentItem = item;
    for (final _Listener l in List<_Listener>.of(_listeners)) {
      l.onItem(item, receivedBytes);
    }
    manager._notify();
  }

  /// 跑安装流。[install] 在取消闸门之后才调：已取消就不起安装。
  Future<void> _pump(Stream<ModelAssetItemProgress> Function() install) {
    if (cancelling) return Future<void>.error(ModelAssetCancelled(asset.id));
    final Completer<void> step = Completer<void>();
    final StreamSubscription<ModelAssetItemProgress> sub = install().listen(
      (ModelAssetItemProgress e) => _record(e.item, e.receivedBytes),
      onError: (Object e, StackTrace stack) {
        if (!step.isCompleted) step.completeError(e, stack);
      },
      onDone: () {
        if (!step.isCompleted) step.complete();
      },
      cancelOnError: true,
    );
    return _runStep(step, () => sub.cancel());
  }

  Future<void> _join(_Flight other, {bool countTotal = true}) {
    if (cancelling) return Future<void>.error(ModelAssetCancelled(asset.id));
    if (countTotal) _joined.add(other);
    final Completer<void> step = Completer<void>();
    final _Listener listener = _Listener(
      onItem: _record,
      onEnd: (Object? e, StackTrace? stack) {
        if (step.isCompleted) return;
        if (e == null) {
          step.complete();
        } else if (e is ModelAssetCancelled) {
          // 等的那份被取消：本安装到此为止（不接着去写它的文件）。
          step.completeError(ModelAssetCancelled(asset.id));
        } else {
          step.completeError(e, stack);
        }
      },
    );
    other._addListener(listener);
    return _runStep(step, () async => other._listeners.remove(listener));
  }

  /// 登记正在跑的那一步。取消是本飞的状态（[cancelling]），不靠 [cancel] 当下
  /// 抓到的那一步：[_pump] / [_join] 起步前同步查过 [cancelling]（与这里之间没有
  /// await），所以 [cancel] 发生在两步之间的 await（就绪判据、随行规划）里时，
  /// 下一步根本不会起；发生在某一步之中时由 [cancel] 停掉这一步。
  Future<void> _runStep(Completer<void> step, Future<void> Function() stop) {
    _step = step;
    _stopStep = stop;
    return step.future.whenComplete(() {
      if (identical(_step, step)) {
        _step = null;
        _stopStep = null;
      }
    });
  }

  Future<void> cancel() async {
    if (_ended || cancelling) return;
    cancelling = true;
    manager._notify();
    for (final _Flight companion in List<_Flight>.of(_launchedCompanions)) {
      await companion.cancel();
    }
    final Completer<void>? step = _step;
    final Future<void> Function()? stop = _stopStep;
    // 先等安装方真正收尾（关连接 / 文件句柄），再让 run() 结束放出单飞键：否则
    // 新一轮安装会和还没退干净的旧写者同时写同一个 `.part`（BUG-3693）。
    if (stop != null) {
      try {
        await stop();
      } on Object catch (e, stack) {
        // 安装方收尾时抛错（违反 [ModelAsset.install] 的取消契约）也不能把这一飞
        // 卡死在「取消中」：记下来，照常以取消结束、放出单飞键。
        engineLog.log('ModelAssetManager[${asset.id}].cancel', e, stack);
      }
    }
    if (step != null && !step.isCompleted) {
      step.completeError(ModelAssetCancelled(asset.id));
    }
    await _done.future;
  }

  final Completer<void> _done = Completer<void>();

  void _end(Object? e, StackTrace? stack) {
    if (_ended) return;
    _ended = true;
    error = e;
    _stack = stack;
    manager._ended(this);
    for (final _Listener l in List<_Listener>.of(_listeners)) {
      l.onEnd(e, stack);
    }
    _listeners.clear();
    final void Function(ModelAssetOutcome outcome)? finished = onFinished;
    if (finished != null && e is! ModelAssetCancelled) {
      finished(ModelAssetOutcome(error: e, companionError: companionError));
    }
    _done.complete();
  }

  void _addListener(_Listener l) {
    _items.forEach(l.onItem);
    if (_ended) {
      l.onEnd(error, _stack);
    } else {
      _listeners.add(l);
    }
  }

  /// 一个外部监听方视角的流：先补当前快照，再逐条快照；在它订阅前就已结束的补发
  /// 结局。监听方取消只摘掉自己。
  Stream<ModelAssetProgress> watchProgress() {
    late final StreamController<ModelAssetProgress> c;
    late final _Listener listener;
    listener = _Listener(
      onItem: (String item, int receivedBytes) {
        if (!c.isClosed) c.add(snapshot());
      },
      onEnd: (Object? e, StackTrace? stack) {
        if (c.isClosed) return;
        if (e != null) c.addError(e, stack);
        unawaited(c.close());
      },
    );
    c = StreamController<ModelAssetProgress>(
      onListen: () {
        c.add(snapshot());
        if (_ended) {
          listener.onEnd(error, _stack);
        } else {
          _listeners.add(listener);
        }
      },
      onCancel: () => _listeners.remove(listener),
    );
    return c.stream;
  }
}
