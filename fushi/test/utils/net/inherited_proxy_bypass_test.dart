import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/net/app_native_proxy.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/utils/net/app_proxy.dart';

import '../../helpers/native_environment.dart';

/// 新 isolate 第一次读 Platform.environment，看到的是进程环境此刻的样子。
Future<({String? noProxy, String ruling})> _freshIsolate() =>
    runIsolateWithRoots(() {
      appUserProxyModeReader = () => kProxyModeAuto;
      return (
        noProxy: inheritedNoProxy(Platform.environment),
        ruling: resolveAppProxyDirective(Uri.parse('http://bypass.example/a')),
      );
    });

/// BUG-7037：继承来的 NO_PROXY 在交出中继之前从进程环境移走，规则本身不丢。真 libmpv
/// 那一半在 `native_player_no_proxy_test.dart`（只有 Windows 跑得了）。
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
    // Linux / macOS 区分大小写，跑测试的机器自己可能设过小写的那个，它优先。
    for (final String name in <String>['NO_PROXY', 'no_proxy']) {
      exportNative(name, '127.0.0.1,bypass.example');
    }
    for (final String name in <String>['HTTP_PROXY', 'http_proxy']) {
      exportNative(name, 'http://127.0.0.1:9');
    }
    expect((await _freshIsolate()).noProxy, isNotNull);
    // 测试绑定已经读过本 isolate 的环境快照，所以产品函数放到新 isolate 里跑：它第一次
    // 读到的就是上面设好的环境，和 app 启动时就有一样。改的是整个进程的环境。
    await runIsolateWithRoots(ensureInProcessNativeProxyEndpoint);
    final ({String? noProxy, String ruling}) after = await _freshIsolate();
    expect(after.noProxy, isNull, reason: 'native 库还看得到 NO_PROXY');
    expect(after.ruling, 'DIRECT', reason: '用户的绕过规则丢了');
  });
}
