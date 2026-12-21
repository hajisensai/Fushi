import 'dart:io';

import 'package:test/test.dart';

/// BUG-6286 回归守卫：安装器不得把 RedirectionGuard 漏给它拉起的 fushi.exe。
///
/// Inno Setup 6.7 起 `[Setup] RedirectionGuard` 默认 `yes`：Setup 给自己开这项缓解，
/// 子进程继承；不提权的安装（`PrivilegesRequired=lowest`）连 `[Run]` 的 postinstall
/// 也继承（7.1.1 / 6.7.4 只修了提权的情形）。被安装器拉起的 app 及其所有子进程于是
/// 走不了用户目录里的 junction（本机 Irodori-TTS 的 uv `.venv` 起不来）。不提权的安装
/// 器开它没有保护价值，必须显式关掉。Inno 脚本没有可跑的单测框架，沿用本目录的源码守卫。
void main() {
  late String setup;

  setUpAll(() {
    final File issFile = File('windows/installer/fushi.iss');
    expect(issFile.existsSync(), isTrue, reason: '安装脚本路径变了要同步改守卫');
    final String iss = issFile.readAsStringSync();
    final int from = iss.indexOf('[Setup]');
    expect(from, greaterThanOrEqualTo(0), reason: '锚不到 [Setup] 段');
    final int to = iss.indexOf(RegExp(r'^\[', multiLine: true), from + 1);
    setup = iss.substring(from, to < 0 ? iss.length : to);
  });

  /// [setup] 里不在注释行上的 `<name>=<value>` 指令值（大小写不敏感）；没有返回 null。
  String? directive(String name) {
    for (final String raw in setup.split('\n')) {
      final String line = raw.trim();
      if (line.startsWith(';')) continue;
      final int eq = line.indexOf('=');
      if (eq < 0) continue;
      if (line.substring(0, eq).trim().toLowerCase() == name.toLowerCase()) {
        return line.substring(eq + 1).trim().toLowerCase();
      }
    }
    return null;
  }

  test('不提权的安装器显式关掉 RedirectionGuard（否则漏给 postinstall 拉起的 app）', () {
    expect(directive('PrivilegesRequired'), 'lowest');
    expect(
      directive('RedirectionGuard'),
      'no',
      reason:
          'Inno 默认 yes，且不提权时 [Run] postinstall 拉起的 fushi.exe 会继承，'
          'app 与它起的服务就走不了用户目录里的 junction（BUG-6286）',
    );
  });
}
