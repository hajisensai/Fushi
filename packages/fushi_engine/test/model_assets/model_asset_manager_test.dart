import 'dart:async';

import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:test/test.dart';

/// 架构重构 I4（审计 model-provisioning-duplicated）：单飞、依赖顺序、复核、随行资产、
/// 进度归并、取消只在 [ModelAssetManager] 写一次，各种类只实现就绪判据与安装。

/// 测试用资产：就绪与否由 [ready] 决定；安装流由测试手动推。
class _Asset extends ModelAsset {
  _Asset(
    this.id, {
    this.total = 100,
    this.requires = const <ModelAsset>[],
    this.companionList = const <ModelAsset>[],
    this.readyAfterInstall = true,
  });

  @override
  final String id;
  final int? total;
  @override
  final List<ModelAsset> requires;
  final List<ModelAsset> companionList;
  final bool readyAfterInstall;

  bool ready = false;
  int installs = 0;
  bool finalized = false;
  StreamController<ModelAssetItemProgress>? source;

  @override
  Future<List<ModelAsset>> companions() async => companionList;

  @override
  Future<ModelAssetReadiness> readiness() async =>
      ModelAssetReadiness(ready: ready, totalBytes: total);

  @override
  Stream<ModelAssetItemProgress> install() {
    installs++;
    late final StreamController<ModelAssetItemProgress> c;
    c = StreamController<ModelAssetItemProgress>(
      onCancel: () async {
        // 模拟下载器收尾要一点时间：管理器必须等它返回才放出单飞键。
        await Future<void>.delayed(const Duration(milliseconds: 5));
        finalized = true;
      },
    );
    source = c;
    return c.stream;
  }

  void emit(String item, int bytes) =>
      source!.add(ModelAssetItemProgress(item: item, receivedBytes: bytes));

  Future<void> finish() async {
    ready = readyAfterInstall;
    await source!.close();
  }
}

void main() {
  test('同一资产已在装时再 ensure 不另起写者，只挂上去；监听方取消不停安装', () async {
    final ModelAssetManager m = ModelAssetManager();
    final _Asset a = _Asset('asr:p');
    final List<int> first = <int>[];
    final StreamSubscription<ModelAssetProgress> sub = m
        .ensure(a)
        .listen((ModelAssetProgress p) => first.add(p.receivedBytes));
    await pumpEventQueue();
    a.emit('enc.onnx', 30);
    await pumpEventQueue();

    final List<int> second = <int>[];
    final Completer<void> secondDone = Completer<void>();
    m
        .ensure(a)
        .listen(
          (ModelAssetProgress p) => second.add(p.receivedBytes),
          onDone: secondDone.complete,
        );
    await sub.cancel(); // 关弹层
    await pumpEventQueue();
    expect(a.installs, 1);
    expect(m.isInstalling('asr:p'), isTrue);
    expect(m.attach('asr:p'), isNotNull);

    a.emit('enc.onnx', 60);
    await a.finish();
    await secondDone.future;
    expect(second.first, 30, reason: '挂上去先补当前快照');
    expect(second.last, 60);
    expect(m.isInstalling('asr:p'), isFalse);
    expect(m.attach('asr:p'), isNull);
  });

  test('逐成员进度按「每个成员取最新值」归并，不累加；总量取就绪判据声明的', () async {
    final ModelAssetManager m = ModelAssetManager();
    final _Asset a = _Asset('ocr:x', total: 300);
    final Completer<void> done = Completer<void>();
    m.ensure(a).listen((_) {}, onDone: done.complete);
    await pumpEventQueue();
    a
      ..emit('a.onnx', 50)
      ..emit('a.onnx', 100)
      ..emit('b.onnx', 40);
    await pumpEventQueue();
    final ModelAssetProgress p = m.progressOf('ocr:x')!;
    expect(p.receivedBytes, 140);
    expect(p.totalBytes, 300);
    expect(p.currentItem, 'b.onnx');
    // 上游下载器对已在盘的文件也会报一次满额：同名再报一次不重复计。
    a.emit('a.onnx', 100);
    await pumpEventQueue();
    expect(m.progressOf('ocr:x')!.receivedBytes, 140);
    await a.finish();
    await done.future;
  });

  test('本来就绪：不安装，立刻正常结束', () async {
    final ModelAssetManager m = ModelAssetManager();
    final _Asset a = _Asset('moss')..ready = true;
    await m.ensure(a).drain<void>();
    expect(a.installs, 0);
    expect(m.isInstalling('moss'), isFalse);
  });

  test('装完复核仍未就绪：以 ModelAssetIncomplete 失败，原因可查', () async {
    final ModelAssetManager m = ModelAssetManager();
    final _Asset a = _Asset('asr:p', readyAfterInstall: false);
    final Future<Object?> watched = _outcome(m.ensure(a));
    await pumpEventQueue();
    await a.finish();
    expect(await watched, isA<ModelAssetIncomplete>());
    expect(m.lastErrorOf('asr:p'), contains('still incomplete'));
  });

  test('失败转给监听方、记下原因并释放键；下一次 ensure 重新起并清掉原因', () async {
    final ModelAssetManager m = ModelAssetManager();
    final _Asset a = _Asset('asr:p');
    final Future<Object?> watched = _outcome(m.ensure(a));
    await pumpEventQueue();
    a.source!.addError(StateError('boom'));
    expect(await watched, isA<StateError>());
    expect(m.isInstalling('asr:p'), isFalse);
    expect(m.lastErrorOf('asr:p'), contains('boom'));

    final Future<void> again = m.ensure(a).drain<void>();
    await pumpEventQueue();
    expect(a.installs, 2);
    expect(m.lastErrorOf('asr:p'), isNull);
    await a.finish();
    await again;
  });

  test('cancel 等安装方收尾后才放出键；监听方收到 ModelAssetCancelled；不记失败、不回调结束', () async {
    final ModelAssetManager m = ModelAssetManager();
    final _Asset a = _Asset('ocr:x');
    final List<ModelAssetOutcome> outcomes = <ModelAssetOutcome>[];
    expect(m.start(a, onFinished: outcomes.add), isTrue);
    expect(m.start(a), isFalse, reason: '已在装时不另起');
    final Future<Object?> watched = _outcome(m.attach('ocr:x')!);
    await pumpEventQueue();
    a.emit('a', 10);

    final Future<void> cancelled = m.cancel('ocr:x');
    expect(m.isInstalling('ocr:x'), isTrue, reason: '收尾前文件仍归安装方');
    expect(m.progressOf('ocr:x')!.cancelling, isTrue);
    await cancelled;
    expect(a.finalized, isTrue);
    expect(m.isInstalling('ocr:x'), isFalse);
    expect(await watched, isA<ModelAssetCancelled>());
    expect(m.lastErrorOf('ocr:x'), isNull);
    expect(outcomes, isEmpty);
  });

  test('start 的结局回调：成功 / 失败各一次', () async {
    final ModelAssetManager m = ModelAssetManager();
    final _Asset ok = _Asset('a');
    final _Asset bad = _Asset('b');
    final List<ModelAssetOutcome> outcomes = <ModelAssetOutcome>[];
    m
      ..start(ok, onFinished: outcomes.add)
      ..start(bad, onFinished: outcomes.add);
    final Future<Object?> okEnd = _outcome(m.attach('a')!);
    final Future<Object?> badEnd = _outcome(m.attach('b')!);
    await pumpEventQueue();
    await ok.finish();
    bad.source!.addError(StateError('x'));
    expect(await okEnd, isNull);
    expect(await badEnd, isA<StateError>());
    expect(outcomes, hasLength(2));
    expect(outcomes.first.error, isNull);
    expect(outcomes.last.error, isA<StateError>());
  });

  group('硬依赖（歌曲档 = 混音包识别文件 + 人声分离模型）', () {
    test('依赖先装；别处已在装的依赖只挂上去，不另起写者（BUG-5292 / kZZmXQBv7E）', () async {
      final ModelAssetManager m = ModelAssetManager();
      final _Asset mixed = _Asset('asr:p', total: 300);
      final _Asset song = _Asset(
        'asr:p+vocals',
        total: 28,
        requires: <ModelAsset>[mixed],
      );
      // 视频页先起了混音那条。
      unawaited(m.ensure(mixed).drain<void>());
      await pumpEventQueue();
      mixed.emit('enc.onnx', 100);
      final Completer<void> songDone = Completer<void>();
      final List<ModelAssetProgress> seen = <ModelAssetProgress>[];
      m.ensure(song).listen(seen.add, onDone: songDone.complete);
      await pumpEventQueue();
      expect(song.installs, 0, reason: '识别文件没下完前不碰分离模型');
      expect(
        m.progressOf('asr:p+vocals')!.receivedBytes,
        100,
        reason: '挂上去时补齐依赖已收的',
      );
      expect(m.progressOf('asr:p+vocals')!.totalBytes, 300);

      mixed.emit('enc.onnx', 300);
      await mixed.finish();
      await pumpEventQueue();
      expect(mixed.installs, 1, reason: '同一批识别文件只有一个写者');
      expect(song.installs, 1);
      expect(m.progressOf('asr:p+vocals')!.totalBytes, 328);
      song.emit('vocals.onnx', 28);
      await song.finish();
      await songDone.future;
      expect(seen.last.receivedBytes, 328);
    });

    test('依赖没在装且未就绪：以它自己的单飞键另起（别处能看到、能挂上）', () async {
      final ModelAssetManager m = ModelAssetManager();
      final _Asset mixed = _Asset('asr:p');
      final _Asset song = _Asset('asr:p+vocals', requires: <ModelAsset>[mixed]);
      unawaited(m.ensure(song).drain<void>().catchError((_) {}));
      await pumpEventQueue();
      expect(m.isInstalling('asr:p'), isTrue);
      expect(m.isInstalling('asr:p+vocals'), isTrue);
      await mixed.finish();
      await pumpEventQueue();
      await song.finish();
      await pumpEventQueue();
      expect(m.isInstalling('asr:p+vocals'), isFalse);
    });

    test('依赖被取消（设置页按包取消）：依赖方随之以取消结束，不接着去装自己', () async {
      final ModelAssetManager m = ModelAssetManager();
      final _Asset mixed = _Asset('asr:p');
      final _Asset song = _Asset('asr:p+vocals', requires: <ModelAsset>[mixed]);
      final Future<Object?> watched = _outcome(m.ensure(song));
      await pumpEventQueue();
      await m.cancel('asr:p');
      expect(await watched, isA<ModelAssetCancelled>());
      expect(song.installs, 0);
      expect(m.isInstalling('asr:p+vocals'), isFalse);
    });

    test('取消依赖方不停别人也在等的依赖', () async {
      final ModelAssetManager m = ModelAssetManager();
      final _Asset mixed = _Asset('asr:p');
      final _Asset song = _Asset('asr:p+vocals', requires: <ModelAsset>[mixed]);
      unawaited(m.ensure(song).drain<void>().catchError((_) {}));
      await pumpEventQueue();
      await m.cancel('asr:p+vocals');
      expect(m.isInstalling('asr:p+vocals'), isFalse);
      expect(m.isInstalling('asr:p'), isTrue);
      await mixed.finish();
    });
  });

  group('随行资产（Windows：模型下完顺带装 GPU 运行时）', () {
    test('本资产真的装了才装随行；进度合进总量；随行失败不算本资产失败、原因可查', () async {
      final ModelAssetManager m = ModelAssetManager();
      final _Asset gpu = _Asset('gpu-runtime:directml', total: 1000);
      final _Asset model = _Asset(
        'asr:p',
        total: 300,
        companionList: <ModelAsset>[gpu],
      );
      final List<Object> companionErrors = <Object>[];
      final List<ModelAssetOutcome> outcomes = <ModelAssetOutcome>[];
      m.start(model, onFinished: outcomes.add);
      final Future<void> watched = m
          .ensure(model, onCompanionError: companionErrors.add)
          .drain<void>();
      await pumpEventQueue();
      model.emit('enc.onnx', 300);
      await model.finish();
      await pumpEventQueue();
      expect(gpu.installs, 1);
      gpu.emit('DirectML.dll', 400);
      await pumpEventQueue();
      expect(m.progressOf('asr:p')!.receivedBytes, 700);
      expect(m.progressOf('asr:p')!.totalBytes, 1300);
      gpu.source!.addError(StateError('gpu boom'));
      await watched; // 本资产照样成功
      expect(companionErrors.single, isA<StateError>());
      expect(m.lastErrorOf('asr:p'), isNull);
      expect(m.lastCompanionErrorOf('asr:p'), contains('gpu boom'));
      expect(m.lastErrorOf('gpu-runtime:directml'), contains('gpu boom'));
      expect(outcomes.single.error, isNull);
      expect(outcomes.single.companionError, isA<StateError>());
    });

    test('本资产本来就绪：不碰随行资产（GPU 环境由弹层另行提示）', () async {
      final ModelAssetManager m = ModelAssetManager();
      final _Asset gpu = _Asset('gpu');
      final _Asset model = _Asset('asr:p', companionList: <ModelAsset>[gpu])
        ..ready = true;
      await m.ensure(model).drain<void>();
      expect(gpu.installs, 0);
    });

    test('本资产安装失败：以失败结束，不再去装随行资产', () async {
      final ModelAssetManager m = ModelAssetManager();
      final _Asset gpu = _Asset('gpu');
      final _Asset model = _Asset('asr:p', companionList: <ModelAsset>[gpu]);
      final Future<Object?> watched = _outcome(m.ensure(model));
      await pumpEventQueue();
      model.source!.addError(StateError('model boom'));
      expect(await watched, isA<StateError>());
      expect(gpu.installs, 0);
    });

    test('随行安装中取消本资产：随行那份一并停（它是本资产发起的）', () async {
      final ModelAssetManager m = ModelAssetManager();
      final _Asset gpu = _Asset('gpu');
      final _Asset model = _Asset('asr:p', companionList: <ModelAsset>[gpu]);
      final Future<Object?> watched = _outcome(m.ensure(model));
      await pumpEventQueue();
      await model.finish();
      await pumpEventQueue();
      expect(m.isInstalling('gpu'), isTrue);
      await m.cancel('asr:p');
      expect(await watched, isA<ModelAssetCancelled>());
      expect(m.isInstalling('gpu'), isFalse);
      expect(gpu.finalized, isTrue);
    });
  });
}

/// 监听到结束为止；以错误结束的返回那个错误（先挂上处理，取消时的错误不会成为
/// 未处理异常）。
Future<Object?> _outcome(Stream<ModelAssetProgress> s) =>
    s.drain<void>().then<Object?>((_) => null, onError: (Object e) => e);
