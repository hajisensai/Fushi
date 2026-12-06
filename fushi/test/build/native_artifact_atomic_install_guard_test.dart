// tests-for-changes: native/*
// tests-for-changes: native/*/*
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 主机原生库的构建脚本把产物落进 native/<crate>/prebuilt/<host>/ 时，那里的库可能正被别的进程加载
/// （本 checkout 的测试、兄弟 worktree 拷库）。落位一律「同目录唯一临时名 + 一次原子改名」：
/// Windows 走 tool/native_atomic.ps1 的 Install-NativeArtifact，sh 先 `cp` 到 `*.tmp` 再 `mv -f`。原地
/// Copy-Item / cp 覆盖会让读者读到半个文件；`rm -rf` 一个可能正被加载的目录同理。fushi_fsrs 的普通 /
/// 审计两份各用各的 target 目录（共用时 feature 集来回切，每次都重做 fat LTO，实测 200 秒）。
void main() {
  final String repo = p.normalize(p.absolute('..'));
  final Directory nativeDir = Directory(p.join(repo, 'native'));

  List<File> scripts(String name) =>
      nativeDir
          .listSync()
          .whereType<Directory>()
          .map((Directory d) => File(p.join(d.path, name)))
          .where((File f) => f.existsSync())
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));

  String code(File f) => f
      .readAsStringSync()
      .replaceAll('\r\n', '\n')
      .split('\n')
      .where((String l) => !l.trimLeft().startsWith('#'))
      .join('\n');

  String rel(File f) => p.relative(f.path, from: repo).replaceAll(r'\', '/');

  test('Windows 构建脚本经 Install-NativeArtifact 落位，不 Copy-Item 覆盖', () {
    final List<File> ps1 = scripts('build_windows_dll.ps1');
    expect(ps1.length, greaterThan(5));
    final List<String> bad = <String>[];
    for (final File f in ps1) {
      final String c = code(f);
      if (!c.contains(r'tool\native_atomic.ps1') ||
          !c.contains('Install-NativeArtifact ') ||
          RegExp(r'\bCopy-Item\b').hasMatch(c)) {
        bad.add(rel(f));
      }
    }
    expect(bad, isEmpty);
  });

  test('sh 构建脚本先 cp 到临时名再 mv -f，不 rm -rf 产物目录', () {
    final List<File> sh = <File>[
      ...scripts('build_linux_so.sh'),
      ...scripts('build_macos_dylib.sh'),
    ];
    expect(sh.length, greaterThan(10));
    final RegExp cpLine = RegExp(r'^\s*cp\s');
    final List<String> bad = <String>[];
    for (final File f in sh) {
      final String c = code(f);
      for (final String line in c.split('\n')) {
        if (cpLine.hasMatch(line) &&
            !RegExp(r'''tmp\}?"?\s*$''').hasMatch(line.trim())) {
          bad.add('${rel(f)}: 直接 cp 到最终产物：$line');
        }
        if (RegExp(r'^\s*rm\s+-\w*r').hasMatch(line)) {
          bad.add('${rel(f)}: rm -r：$line');
        }
      }
      if (!RegExp(r'^\s*mv -f "\$\w*tmp" ', multiLine: true).hasMatch(c)) {
        bad.add('${rel(f)}: 没有 mv -f 落位');
      }
    }
    expect(bad, isEmpty);
  });

  test('tool/native_libs.ps1 与构建脚本共用一份原子落位实现', () {
    final String lib = code(File(p.join(repo, 'tool/native_libs.ps1')));
    expect(lib, contains("'native_atomic.ps1'"));
    expect(lib, isNot(contains('function Move-NativeFileIntoPlace')));
    expect(lib, isNot(contains('function New-NativeTempPath')));
    final String atomic = File(
      p.join(repo, 'tool/native_atomic.ps1'),
    ).readAsStringSync();
    for (final String fn in <String>[
      'New-NativeTempPath',
      'Move-NativeFileIntoPlace',
      'Install-NativeArtifact',
    ]) {
      expect(atomic, contains('function $fn'));
    }
  });

  test('fushi_fsrs 普通 / 审计两份各用各的 target 目录', () {
    final String dir = p.join(repo, 'native', 'fushi_fsrs');
    expect(
      code(File(p.join(dir, 'build_windows_dll.ps1'))),
      contains(r'"target\id_audit"'),
    );
    expect(
      code(File(p.join(dir, 'build_linux_so.sh'))),
      contains('--target-dir target/id_audit'),
    );
    expect(
      code(File(p.join(dir, 'build_macos_dylib.sh'))),
      contains('present target/id_audit'),
    );
  });
}
