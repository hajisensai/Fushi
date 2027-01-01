import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/net/app_native_proxy.dart';
import 'package:fushi_engine/utils/net/app_proxy.dart';
import 'package:media_kit/media_kit.dart';

import '../../helpers/bundled_libmpv.dart';

/// 像登录环境那样把变量放进本进程的 native 环境（Windows：环境块 + 两份 CRT 副本）。
void _export(String name, String value) => using((Arena arena) {
  if (!Platform.isWindows) {
    DynamicLibrary.process().lookupFunction<
      Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Int32),
      int Function(Pointer<Utf8>, Pointer<Utf8>, int)
    >('setenv')(
      name.toNativeUtf8(allocator: arena),
      value.toNativeUtf8(allocator: arena),
      1,
    );
    return;
  }
  for (final String crt in const <String>['ucrtbase.dll', 'msvcrt.dll']) {
    DynamicLibrary.open(crt).lookupFunction<
      Int32 Function(Pointer<Utf16>),
      int Function(Pointer<Utf16>)
    >('_wputenv')('$name=$value'.toNativeUtf16(allocator: arena));
  }
});

/// 新 isolate 第一次读 Platform.environment，看到的是进程环境此刻的样子。
Future<({String? noProxy, String ruling})> _freshIsolate() => Isolate.run(() {
  appUserProxyModeReader = () => kProxyModeAuto;
  return (
    noProxy: inheritedNoProxy(Platform.environment),
    ruling: resolveAppProxyDirective(Uri.parse('http://bypass.example/a')),
  );
});

/// BUG-7037：用户环境里有 NO_PROXY 时，进程内 libmpv 绕开应用内中继直连。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('代理裁决从存放处读回被移走的绕过规则，用户现设的优先', () {
    expect(
      appProxyEnvironment(<String, String>{
        kInheritedNoProxyVariable: 'a.example',
      })['no_proxy'],
      'a.example',
    );
    final Map<String, String> both = appProxyEnvironment(<String, String>{
      kInheritedNoProxyVariable: 'a.example',
      'NO_PROXY': 'b.example',
    });
    expect(both['NO_PROXY'], 'b.example');
    expect(both.containsKey('no_proxy'), isFalse);
  });

  test('交出中继之前 NO_PROXY 已从进程环境移走，用户的绕过规则仍生效', () async {
    _export('NO_PROXY', '127.0.0.1,bypass.example');
    _export('HTTP_PROXY', 'http://127.0.0.1:9');
    expect((await _freshIsolate()).noProxy, isNotNull);
    // 测试绑定已经读过本 isolate 的环境快照，所以产品函数放到新 isolate 里跑：它第一次
    // 读到的就是上面设好的环境，和 app 启动时就有一样。改的是整个进程的环境。
    await Isolate.run(ensureInProcessNativeProxyEndpoint);
    final ({String? noProxy, String ruling}) after = await _freshIsolate();
    expect(after.noProxy, isNull, reason: 'native 库还看得到 NO_PROXY');
    expect(after.ruling, 'DIRECT', reason: '用户的绕过规则丢了');
  });

  test(
    'NO_PROXY 命中目标时 libmpv 仍走中继',
    () async {
      _export('NO_PROXY', '127.0.0.1');
      await Isolate.run(ensureInProcessNativeProxyEndpoint);

      // 中继的替身：记下谁来过。直连的话请求落在 origin。
      final List<String> seen = <String>[];
      Future<HttpServer> listen(String tag) async {
        final HttpServer server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => server.close(force: true));
        server.listen((HttpRequest request) async {
          seen.add(tag);
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
        });
        return server;
      }

      final HttpServer relay = await listen('relay');
      final HttpServer origin = await listen('origin');

      ensureBundledLibmpv();
      final Player player = Player();
      addTearDown(player.dispose);
      final NativePlayer native = player.platform! as NativePlayer;
      await native.setProperty('vo', 'null');
      await native.setProperty('ao', 'null');
      await native.setProperty('http-proxy', 'http://127.0.0.1:${relay.port}');
      final Future<String> failed = player.stream.error.first;
      await player.open(Media('http://127.0.0.1:${origin.port}/a.wav'));
      await failed.timeout(const Duration(seconds: 25));
      expect(seen, isNotEmpty);
      expect(seen, everyElement('relay'));
    },
    skip: Platform.isWindows ? null : '随包 libmpv 只有 Windows 版能在测试进程里直接加载',
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
