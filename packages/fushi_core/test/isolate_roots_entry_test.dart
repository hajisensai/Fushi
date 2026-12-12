import 'dart:async';
import 'dart:isolate';

import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

/// BUG-5814：起 isolate 的四个入口都把起跑那一刻的根登记带进子 isolate。
///
/// 子 isolate 里解析两种根：宿主受管根（`documents`）与库里定义的根（来源 7）。没登记时
/// 子 isolate 同样没登记（`resolve` 抛 StateError，用 [_probe] 的 `unregistered` 表达）。
/// 裸 `Isolate.run` / `spawn` / `compute` 在这几个包里由 lint `fushi_isolate_with_roots`
/// 拦住（packages/fushi_lints），这里只钉入口的行为。
void main() {
  tearDown(rootRegistry.reset);

  void registerHostAndSource() {
    rootRegistry
      ..registerRoots(
        StorageRootTable(<StorageRootId, String>{
          StorageRootId.documents: '/d',
        }),
      )
      ..registerDatabaseRoots(
        const DatabaseDefinedRoots(sources: <int, String>{7: '/mnt/anime'}),
      );
  }

  const String expected = '/d/a.txt|/mnt/anime/ep1.mkv';

  test('runIsolateWithRoots：子 isolate 里两种根都解析得出', () async {
    registerHostAndSource();
    expect(await runIsolateWithRoots(_probe), expected);
  });

  test('computeWithRoots：同上，消息原样交给回调', () async {
    registerHostAndSource();
    expect(await computeWithRoots(_probeWithSuffix, '!'), '$expected!');
  });

  test('spawnOwnedIsolate：入口跑之前已登记', () async {
    registerHostAndSource();
    expect(await _viaSpawn(spawnOwnedIsolate<SendPort>), expected);
  });

  test('spawnJobScopedIsolate：入口跑之前已登记（入口可以是 async）', () async {
    registerHostAndSource();
    expect(await _viaSpawn(spawnJobScopedIsolate<SendPort>), expected);
  });

  test('起跑时没登记：子 isolate 同样没登记，不悄悄拿到别的根', () async {
    expect(await runIsolateWithRoots(_probe), 'unregistered');
    expect(await _viaSpawn(spawnJobScopedIsolate<SendPort>), 'unregistered');
  });

  test('带的是起跑那一刻的快照：之后父 isolate 改根不影响已经起好的子 isolate 的结果', () async {
    registerHostAndSource();
    final Future<String> child = runIsolateWithRoots(_probe);
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{StorageRootId.documents: '/e'}),
    );
    expect(await child, expected);
  });
}

typedef _Spawner =
    Future<Isolate> Function(
      FutureOr<void> Function(SendPort message) entryPoint,
      SendPort message, {
      bool paused,
      bool errorsAreFatal,
      SendPort? onExit,
      SendPort? onError,
      String? debugName,
    });

Future<String> _viaSpawn(_Spawner spawn) async {
  final ReceivePort port = ReceivePort();
  try {
    await spawn(_spawnEntry, port.sendPort);
    return await port.first as String;
  } finally {
    port.close();
  }
}

Future<void> _spawnEntry(SendPort reply) async {
  await Future<void>.delayed(Duration.zero);
  Isolate.exit(reply, _probe());
}

String _probe() {
  if (!rootRegistry.isRegistered) return 'unregistered';
  return '${rootRegistry.resolve(StoredPath.inRoot(StorageRootId.documents, 'a.txt'))}'
      '|${rootRegistry.resolve(StoredPath.inSource(7, 'ep1.mkv'))}';
}

String _probeWithSuffix(String suffix) => '${_probe()}$suffix';
