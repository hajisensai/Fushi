import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/net/app_native_proxy.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:media_kit/media_kit.dart';

import '../../helpers/bundled_libmpv.dart';
import '../../helpers/native_environment.dart';

/// BUG-7037：用户环境里有 NO_PROXY 时，进程内 libmpv 绕开应用内中继直连。移走它的那
/// 一步在 `inherited_proxy_bypass_test.dart`。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'NO_PROXY 命中目标时 libmpv 仍走中继',
    () async {
      exportNative('NO_PROXY', '127.0.0.1');
      await runIsolateWithRoots(ensureInProcessNativeProxyEndpoint);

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
