import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 扩展在静态初始化里从 Injekt 取 NetworkHelper / Json / ProtoBuf。桌面 sidecar
/// （AppModule.kt）与 Android 宿主（MihonInjektModule.kt）各自注册一份，
/// 漏一边就是那一边的扩展 ExceptionInInitializerError 闪退（BUG-2445 修了桌面，
/// Android 漏了）。这里要求两边注册的类型集合一致；文本看不出类型键对不对
/// （`addSingletonFactory { ProtoBuf }` 会注册在 ProtoBuf.Default 下），那一层由
/// android/app/src/test/.../mihon/MihonInjektModuleTest.kt 真解析。
const Set<String> _desktopOnly = <String>{
  // Android 宿主没有 vendored 的 JavaScriptEngine（只带 animesource），不适用。
  'JavaScriptEngine',
};

Set<String> _registered(String source) {
  final Set<String> types = <String>{};
  for (final Match m in RegExp(
    r'addSingletonFactory\s*(?:<\s*(\w+)\s*>)?\s*\{\s*(\w+)',
  ).allMatches(source)) {
    types.add(m.group(1) ?? m.group(2)!);
  }
  return types;
}

void main() {
  test('Android Mihon Injekt registrations match the desktop sidecar', () {
    final String desktop = File(
      '../third_party/m_extension_server/overlay/server/src/main/kotlin/eu/kanade/tachiyomi/AppModule.kt',
    ).readAsStringSync();
    final String android = File(
      'android/app/src/main/kotlin/app/fushi/reader/mihon/MihonInjektModule.kt',
    ).readAsStringSync();
    final Set<String> d = _registered(desktop)..removeAll(_desktopOnly);
    final Set<String> a = _registered(android);
    expect(d, containsAll(<String>['NetworkHelper', 'Json', 'ProtoBuf']));
    expect(a, d, reason: 'desktop=$d android=$a');
  });
}
