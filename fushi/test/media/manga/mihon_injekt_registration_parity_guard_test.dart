import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 扩展在静态初始化里从 Injekt 取 Application / NetworkHelper / Json / ProtoBuf，
/// source-api 自己取 Context。桌面 sidecar
/// （AppModule.kt）与 Android 宿主（MihonInjektModule.kt）各自注册一份，
/// 漏一边就是那一边的扩展 ExceptionInInitializerError 闪退（BUG-2445 修了桌面，
/// Android 漏了）。这里要求两边注册的类型集合一致；文本看不出类型键对不对
/// （`addSingletonFactory { ProtoBuf }` 会注册在 ProtoBuf.Default 下），那一层由
/// android/app/src/test/.../mihon/MihonInjektModuleTest.kt 真解析。
const Set<String> _desktopOnly = <String>{
  // Android 宿主没有 vendored 的 JavaScriptEngine（只带 animesource），不适用。
  'JavaScriptEngine',
};

/// 两份模块各自注册的类型键。`addSingleton(x)` 的实参只是个变量名，文本看不出
/// 它落在哪个键下，所以值注册必须写出类型实参（见下面的用例）；认全部注册形式，
/// 免得换个写法就从比对里漏掉。
Set<String> _registered(String source) {
  final Set<String> types = <String>{};
  for (final Match m in _registration.allMatches(source)) {
    types.add(m.group(2) ?? m.group(3)!);
  }
  return types;
}

final RegExp _registration = RegExp(
  r'\b(add(?:Singleton|SingletonFactory|Factory|PerThreadFactory))\s*'
  r'(?:<\s*(\w+)\s*>)?\s*[({]\s*(\w+)',
);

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
    expect(
      d,
      containsAll(<String>[
        'Application',
        'Context',
        'NetworkHelper',
        'Json',
        'ProtoBuf',
      ]),
    );
    expect(a, d, reason: 'desktop=$d android=$a');
    // Injekt 按精确类型键取：值注册不写类型实参时，键由变量的静态类型决定，
    // 看不出漏了哪个（只注册 Application、没有 Context 就是 BUG-6786）。
    for (final String source in <String>[desktop, android]) {
      final Iterable<String> untyped = _registration
          .allMatches(source)
          .where(
            (Match m) => m.group(1) == 'addSingleton' && m.group(2) == null,
          )
          .map((Match m) => m.group(0)!);
      expect(untyped, isEmpty, reason: 'write addSingleton<Type>(value)');
    }
  });
}
