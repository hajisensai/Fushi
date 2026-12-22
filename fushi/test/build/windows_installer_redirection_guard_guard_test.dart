import 'dart:io';

import 'package:test/test.dart';

/// BUG-6366 回归守卫：安装器不得把 RedirectionGuard 漏给它拉起的 fushi.exe。
///
/// Inno Setup 6.7 起 `[Setup] RedirectionGuard` 默认 `yes`：Setup 给自己开这项缓解，
/// 子进程继承；不提权的安装（`PrivilegesRequired=lowest`）连 `[Run]` 的 postinstall
/// 也继承（7.1.1 / 6.7.4 只修了提权的情形）。被安装器拉起的 app 及其所有子进程于是
/// 走不了用户目录里的 junction（本机 Irodori-TTS 的 uv `.venv` 起不来）。不提权的安装
/// 器开它没有保护价值，必须显式关掉。Inno 脚本没有可跑的单测框架，沿用本目录的源码守卫。
void main() {
  late Map<String, String> setup;

  setUpAll(() {
    final File issFile = File('windows/installer/fushi.iss');
    expect(issFile.existsSync(), isTrue, reason: '安装脚本路径变了要同步改守卫');
    setup = _setupDirectives(issFile.readAsLinesSync());
    expect(setup, isNotEmpty, reason: '锚不到 [Setup] 段');
  });

  test('按行解析：只收 [Setup] 段的指令，跳过注释、别的段与值里的方括号', () {
    expect(
      _setupDirectives(<String>[
        '; RedirectionGuard=yes',
        '[setup]',
        'AppName=[Fushi]=x',
        '; [Files]',
        ' RedirectionGuard = No ',
        '[Files]',
        'PrivilegesRequired=admin',
        '[Setup]',
        'PrivilegesRequired=lowest',
      ]),
      <String, String>{
        'appname': '[fushi]=x',
        'redirectionguard': 'no',
        'privilegesrequired': 'lowest',
      },
    );
  });

  test('不提权的安装器显式关掉 RedirectionGuard（否则漏给 postinstall 拉起的 app）', () {
    expect(setup['privilegesrequired'], 'lowest');
    expect(
      setup['redirectionguard'],
      'no',
      reason:
          'Inno 默认 yes，且不提权时 [Run] postinstall 拉起的 fushi.exe 会继承，'
          'app 与它起的服务就走不了用户目录里的 junction（BUG-6366）',
    );
  });
}

/// Inno 脚本 `[Setup]` 段的指令：小写的名字 → 小写的值。逐行走，段头行切换当前段；
/// Inno 允许同名段出现多次，合在一起。
Map<String, String> _setupDirectives(List<String> lines) {
  final RegExp header = RegExp(r'^\[(\w+)\]$');
  final Map<String, String> out = <String, String>{};
  String section = '';
  for (final String raw in lines) {
    final String line = raw.trim();
    if (line.isEmpty || line.startsWith(';')) continue;
    final RegExpMatch? head = header.firstMatch(line);
    if (head != null) {
      section = head.group(1)!.toLowerCase();
      continue;
    }
    if (section != 'setup') continue;
    final List<String> parts = line.split('=');
    if (parts.length < 2) continue;
    out[parts.first.trim().toLowerCase()] = parts
        .skip(1)
        .join('=')
        .trim()
        .toLowerCase();
  }
  return out;
}
