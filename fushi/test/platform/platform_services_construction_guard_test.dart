// 扫的是 fushi/test 下全部 Dart 文件，任何测试文件被改都要跑它（tool/tests_for_changes.dart 认这行）。
// tests-for-changes: fushi/test/**/*.dart
// tests-for-changes: fushi/test/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 单元 / 组件测试只经测试夹具 `fakePlatformServices`（`test/helpers/fake_platform_services.dart`）
/// 拿 `PlatformServices`，不直接调它的构造函数。
///
/// 根因（#4680 复审 nit）：`PlatformServices` 的构造函数对没传的平台缝给**生产默认值**——
/// `appleMusicBridgeFactory` 落到真实的 `createAppleMusicBridge`（macOS 14+ 上一建好就订阅
/// `apple_music/events` 原生通道）、`hasSystemMediaSession` 落到真实平台判据。测试里直接构造它，
/// 等于在测试宿主上碰真平台通道，换到 macOS dist 节点就是 `MissingPluginException`。夹具对这些缝
/// 默认给不碰通道的假实现，测试要的注入（Anki 仓库工厂、同步会话、平台判据）都经夹具的参数透传。
///
/// `integration_test/` 不在此列：集成测试跑在真设备上，本来就要真平台服务。
///
/// [construct] 认的是「直接拿到 `PlatformServices` 实例」的全部写法：主构造函数调用（含 `new` /
/// `const` / 前缀导入 `p.PlatformServices(`）；`PlatformServices.<名字>`——本类没有静态成员，类名后
/// 跟点只能是具名构造 / 工厂（`PlatformServices.forCurrentPlatform()` 按生产默认值建真平台）或它们的
/// tear-off（含 `.new`）；子类的 super 构造；typedef 别名（别名之后的构造就看不见类名了，所以别名
/// 本身就算）。`fakePlatformServices(` / `testPlatformServices(` 前面是标识符字符，不命中；
/// `implements PlatformServices` 的假实现不经构造函数、不碰生产默认值，不命中。
final RegExp construct = RegExp(
  r'(?<![A-Za-z0-9_$])PlatformServices(\s*\(|\.\w+)'
  r'|extends\s+(\w+\.)?PlatformServices\b'
  r'|typedef\s+\w+(\s*<[^>]*>)?\s*=\s*(\w+\.)?PlatformServices\s*;',
);

void main() {
  test('test/ 下只有夹具直接构造 PlatformServices', () {
    const Set<String> exempt = <String>{
      'test/helpers/fake_platform_services.dart',
      // 本文件：下面的匹配式自测里写着各种构造写法。
      'test/platform/platform_services_construction_guard_test.dart',
    };
    final List<String> offenders = <String>[];
    int scanned = 0;
    for (final FileSystemEntity entity in Directory(
      'test',
    ).listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final String path = entity.path.replaceAll(r'\', '/');
      if (exempt.contains(path)) continue;
      scanned++;
      final List<String> lines = entity.readAsLinesSync();
      for (int i = 0; i < lines.length; i++) {
        final String code = lines[i].split('//').first;
        if (construct.hasMatch(code)) offenders.add('$path:${i + 1}');
      }
    }
    expect(scanned, greaterThan(1000), reason: '要从 fushi/ 目录下跑');
    expect(
      offenders,
      isEmpty,
      reason:
          '改走 fakePlatformServices(...)：直接构造 PlatformServices 会让没传的平台缝'
          '（Apple Music 桥、系统媒体会话）落到生产默认值、在测试宿主上碰真平台通道',
    );
  });

  test('PlatformServices 没有静态成员（类名后跟点只能是构造 / 工厂）', () {
    final String source = File(
      'lib/src/platform/platform_services.dart',
    ).readAsStringSync();
    expect(
      RegExp(r'^\s*static\s', multiLine: true).hasMatch(source),
      isFalse,
      reason:
          '加了静态成员，上面的匹配式会把 `PlatformServices.<静态成员>` 也当构造；'
          '把静态成员挪成顶层，或在匹配式里只认构造 / 工厂的名字',
    );
  });

  test('守卫的匹配式认得各种构造写法', () {
    for (final String hit in <String>[
      'final s = PlatformServices(',
      'AppModel(PlatformServices (',
      'p.PlatformServices(',
      'final f = PlatformServices.new;',
      'class _S extends PlatformServices {',
      'class _S extends p.PlatformServices {',
      'AppModel(PlatformServices.forCurrentPlatform())',
      'p.PlatformServices.forCurrentPlatform()',
      'final f = PlatformServices.forCurrentPlatform;',
      'typedef Ps = PlatformServices;',
      'typedef Ps = p.PlatformServices;',
    ]) {
      expect(construct.hasMatch(hit), isTrue, reason: hit);
    }
    for (final String miss in <String>[
      'fakePlatformServices(',
      'testPlatformServices(isWindows: true)',
      'PlatformServices _services(AnkiSyncSession s) =>',
      'final PlatformServices services;',
      'class _F implements PlatformServices {',
      'typedef Factory = PlatformServices Function();',
    ]) {
      expect(construct.hasMatch(miss), isFalse, reason: miss);
    }
  });
}
