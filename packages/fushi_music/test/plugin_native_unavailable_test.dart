import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:fushi_music/fushi_music.dart';
import 'package:fushi_music/music_plugin_host.dart';
import 'package:test/test.dart';

import 'plugin_host_test.dart'
    show
        buildPlugin,
        fakeJs,
        fakePublicResolve,
        manifest,
        noRedirectProbe,
        testVaultKey;

/// fushi_music 是硬依赖：插件实例推进 JS（step）或执行宿主调用时原生库加载失败，
/// [NativeLibraryUnavailableError] 原样交给在等结果的调用（与之后的调用），实例停掉——不换成
/// 「插件出错」的 [MusicPluginException]，不挂到超时，也不漏进 zone。
///
/// 守卫 `fushi/test/build/native_always_no_fallback_guard_test.dart` 认的是「交给错误通道」
/// （`_die` → `completeError`）；这里钉住调用方真的拿到了那个异常。

/// step 一律以注入的异常结束的执行面。
final class _FailingStepper implements MusicPluginStepper {
  _FailingStepper(this.error);

  final Object error;
  bool closed = false;

  @override
  Future<({Map<String, Object?> out, Uint8List blob})> step(
    int handle,
    List<Map<String, Object?>> ops,
    TransferableTypedData blob,
  ) => Future<({Map<String, Object?> out, Uint8List blob})>.error(error);

  @override
  void close() => closed = true;
}

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('fmp-unavailable-'));
  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Future<String> install() async {
    final Uint8List zip = buildPlugin(manifest(), <String, String>{
      'main.js': fakeJs,
    });
    final MusicPluginPackageInfo info = MusicPluginPackageInfo.fromJson(
      await MusicPluginNativeAsync.inspect(zip),
    );
    final Map<String, Object?> r = await MusicPluginNativeAsync.install(
      zip,
      root.path,
      info.digest,
    );
    expect(r['error'], isNull);
    return '${root.path}/${info.manifest.id}';
  }

  Future<MusicPluginInstance> open(
    String dir, {
    Future<MusicPluginStepper> Function()? spawnStepper,
    MusicPluginHttpPerformer? httpPerformer,
  }) => MusicPluginInstance.open(
    dir: dir,
    storageFile: File('${root.path}/.storage/fake.json'),
    httpClientFactory: HttpClient.new,
    log: (_, _, _) {},
    vaultRoot: root.path,
    vaultKey: testVaultKey,
    resolver: fakePublicResolve,
    mediaProbe: noRedirectProbe,
    httpPerformer: httpPerformer,
    spawnStepper: spawnStepper,
  );

  test('step 时原生库加载失败：在等的调用与之后的调用都以那个异常结束，实例停掉', () async {
    final String dir = await install();
    final NativeLibraryUnavailableError injected =
        NativeLibraryUnavailableError(
          kFushiMusicSpec.name,
          'injected: fushi_music missing',
        );
    final _FailingStepper stepper = _FailingStepper(injected);
    final List<Object> leaked = <Object>[];
    await runZonedGuarded(() async {
      final MusicPluginInstance instance = await open(
        dir,
        spawnStepper: () async => stepper,
      );
      await expectLater(
        instance.invoke('search', <String, Object?>{
          'query': 'a',
          'page': 1,
        }, timeout: const Duration(minutes: 5)),
        throwsA(same(injected)),
      );
      expect(instance.isAlive, isFalse);
      expect(stepper.closed, isTrue);
      await expectLater(
        instance.invoke('search', <String, Object?>{'query': 'b', 'page': 1}),
        throwsA(same(injected)),
      );
    }, (Object error, StackTrace stack) => leaked.add(error));
    expect(leaked, isEmpty);
  });

  test('宿主调用时原生库加载失败：不当成「这次宿主调用失败」交回插件，调用方拿到那个异常', () async {
    final String dir = await install();
    final NativeLibraryUnavailableError injected =
        NativeLibraryUnavailableError(
          kFushiMusicSpec.name,
          'injected: fushi_music missing during host call',
        );
    final List<Object> leaked = <Object>[];
    await runZonedGuarded(() async {
      final MusicPluginInstance instance = await open(
        dir,
        // 插件的 search 先发 http 宿主调用：执行它时加载失败。
        httpPerformer: (Map<String, Object?> args) async => throw injected,
      );
      await expectLater(
        instance.invoke('search', <String, Object?>{
          'query': 'a',
          'page': 1,
        }, timeout: const Duration(minutes: 5)),
        throwsA(same(injected)),
      );
      expect(instance.isAlive, isFalse);
      await instance.close();
    }, (Object error, StackTrace stack) => leaked.add(error));
    expect(leaked, isEmpty);
  });
}
