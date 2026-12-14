// 守卫（BUG-5808）：已跟踪的 PowerShell 文件只要含非 ASCII 字节，就必须以 UTF-8 BOM 开头。
//
// 机制：Windows PowerShell 5.1 读无 BOM 的脚本时按系统 ANSI 代码页解码（中文系统是 GBK），
// 不按 UTF-8。文件里的中文注释 / 字符串于是被读成乱码：字符串静默变样，多字节序列吞掉
// 引号或换行时整份脚本直接 parser error（2026-12 实测
// fushi/tool/site_previews/record_site_previews.ps1 在 PS 5.1 下 3 处 UnexpectedToken）。
// CI 多用 pwsh 7（默认 UTF-8），所以一直不暴露；而本机规定的命令大量是
// `powershell -ExecutionPolicy Bypass -File ...`（PS 5.1），例如 tool/setup_worktree.ps1。
// 带 UTF-8 BOM 时 5.1 与 7 都按 UTF-8 读，是两边唯一一致的编码。纯 ASCII 文件在任何代码页下
// 都一样，不强制。
//
// 扫描面从 `git ls-files` 派生，不手列文件：新加一个含中文却无 BOM 的 .ps1 就红。
// 仓库根 .editorconfig 为这些扩展名设了 `charset = utf-8-bom`，免得编辑器保存时把 BOM 去掉；
// 这里一并钉住它和 .gitattributes（不得给 *.ps1 设 working-tree-encoding 这类会改写编码的属性）。
//
// 纯 dart:io，不依赖 Flutter 运行时；cwd 是 fushi/，仓库根是 '..'。
//
// 扫描面是运行时由 git ls-files 算出来的，源码里没有那些脚本的路径字面量，
// `tool/tests_for_changes.dart` 看不出改 .ps1 的 PR 该加跑本守卫——这里显式声明触发面。
// tests-for-changes: :(icase)**/*.ps1 :(icase)**/*.psm1 :(icase)**/*.psd1

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

const List<int> _utf8Bom = <int>[0xEF, 0xBB, 0xBF];

const List<String> _powerShellExtensions = <String>['.ps1', '.psm1', '.psd1'];

bool _isPowerShellFile(String path) {
  final String lower = path.toLowerCase();
  return _powerShellExtensions.any((String ext) => lower.endsWith(ext));
}

bool _startsWithUtf8Bom(Uint8List bytes) =>
    bytes.length >= 3 &&
    bytes[0] == _utf8Bom[0] &&
    bytes[1] == _utf8Bom[1] &&
    bytes[2] == _utf8Bom[2];

/// 违规返回原因，合规返回 null：含非 ASCII 字节（BOM 本身除外）却不以 UTF-8 BOM 开头。
String? _bomViolation(Uint8List bytes) {
  if (_startsWithUtf8Bom(bytes)) return null;
  final int firstNonAscii = bytes.indexWhere((int b) => b > 0x7F);
  if (firstNonAscii < 0) return null;
  final int line =
      bytes.sublist(0, firstNonAscii).where((int b) => b == 0x0A).length + 1;
  return '第 $line 行起有非 ASCII 字节（偏移 $firstNonAscii），但文件不以 UTF-8 BOM（EF BB BF）开头';
}

List<String> _trackedPowerShellFiles() {
  final ProcessResult r = Process.runSync(
    'git',
    // 按扩展名的 pathspec 交给 git 过滤（`:(icase)` 与 [_isPowerShellFile] 一样不分大小写）：
    // 扫描面守卫据此认出扫的是全仓 PowerShell 脚本，与上面声明的触发面一致。
    <String>[
      'ls-files',
      '-z',
      '--',
      ':(icase)*.ps1',
      ':(icase)*.psm1',
      ':(icase)*.psd1',
    ],
    workingDirectory: '..',
    stdoutEncoding: utf8,
  );
  expect(r.exitCode, 0, reason: 'git ls-files 失败：${r.stderr}');
  return (r.stdout as String)
      .split('\u0000')
      .where((String p) => p.isNotEmpty && _isPowerShellFile(p))
      .toList();
}

void main() {
  test('判据自校验：无 BOM 的非 ASCII 红，带 BOM 或纯 ASCII 放过', () {
    final Uint8List chineseComment = Uint8List.fromList(<int>[
      ...'Write-Host "ok"\r\n# '.codeUnits,
      ...utf8.encode('注释'),
      0x0D,
      0x0A,
    ]);
    expect(_bomViolation(chineseComment), contains('第 2 行'));
    expect(
      _bomViolation(Uint8List.fromList(<int>[..._utf8Bom, ...chineseComment])),
      isNull,
    );
    expect(
      _bomViolation(Uint8List.fromList('Write-Host "ok"\r\n'.codeUnits)),
      isNull,
    );
    expect(_bomViolation(Uint8List(0)), isNull);
    // UTF-16 BOM 也不放行：仓库统一 UTF-8 BOM，diff / grep 才能照常工作。
    expect(
      _bomViolation(Uint8List.fromList(<int>[0xFF, 0xFE, 0x23, 0x00])),
      isNotNull,
    );
  });

  test('已跟踪的 PowerShell 文件含非 ASCII 时都以 UTF-8 BOM 开头', () {
    final List<String> files = _trackedPowerShellFiles();
    // 规模哨兵：枚举塌了（git 不可用、cwd 变了）时「零命中」与「全干净」退出码一样。
    expect(files.length, greaterThan(50), reason: '扫描面过小：$files');
    expect(
      files,
      containsAll(<String>[
        'tool/setup_worktree.ps1',
        'tool/check_release_policy.ps1',
      ]),
    );

    int nonAscii = 0;
    final List<String> offenders = <String>[];
    for (final String path in files) {
      final File file = File('../$path');
      if (!file.existsSync()) continue; // 已删未提交
      final Uint8List bytes = file.readAsBytesSync();
      if (bytes.any((int b) => b > 0x7F)) nonAscii++;
      final String? why = _bomViolation(bytes);
      if (why != null) offenders.add('$path：$why');
    }
    // 含中文的脚本占多数；数目塌到个位说明读到的不是真文件。
    expect(nonAscii, greaterThan(20), reason: '含非 ASCII 的脚本数异常');
    expect(
      offenders,
      isEmpty,
      reason:
          'Windows PowerShell 5.1 按系统 ANSI 代码页（GBK）读无 BOM 的脚本，'
          '中文会读成乱码甚至 parser error。用按字节写的工具补 BOM，'
          '例如 python -c "import sys;p=sys.argv[1];b=open(p,\'rb\').read();'
          'open(p,\'wb\').write(b\'\\xef\\xbb\\xbf\'+b)" <文件>；'
          '不要用 PS 5.1 的 Get-Content/Set-Content 改（会按 GBK 读、把中文毁掉）：\n'
          '${offenders.join('\n')}',
    );
  });

  test('编辑器与 git 配置不会把 BOM 去掉', () {
    final String editorconfig = File(
      '../.editorconfig',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final RegExp section = RegExp(
      r'^\[\*\.\{ps1,psm1,psd1\}\]\n(?:(?!\[)[^\n]*\n)*?charset\s*=\s*utf-8-bom\s*$',
      multiLine: true,
    );
    expect(
      section.hasMatch(editorconfig),
      isTrue,
      reason: '仓库根 .editorconfig 须为 [*.{ps1,psm1,psd1}] 设 charset = utf-8-bom',
    );

    final ProcessResult attr = Process.runSync('git', <String>[
      'check-attr',
      'working-tree-encoding',
      '--',
      'tool/setup_worktree.ps1',
      'tool/check_release_policy.ps1',
    ], workingDirectory: '..');
    expect(attr.exitCode, 0, reason: '${attr.stderr}');
    for (final String line in (attr.stdout as String).trim().split('\n')) {
      expect(
        line.trim(),
        endsWith('working-tree-encoding: unspecified'),
        reason: '.ps1 不得设 working-tree-encoding：git 会在检出时改写编码、去掉 BOM',
      );
    }
  });
}
