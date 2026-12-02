import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// Windows 上建 junction 的地方只许是下面登记的这几处（BUG-5805）。
///
/// 起因：Windows 的 RedirectionGuard（PROCESS_MITIGATION_REDIRECTION_TRUST_POLICY，
/// Microsoft Learn）让开了它的进程拒走「非管理员账户建的 junction」，报 errno 448
/// ERROR_UNTRUSTED_MOUNT_POINT；开不开是每个**使用方进程**自己的事（子进程继承），
/// 与 junction 是谁、在哪个会话建的无关。dist worker wight-win 的 OpenSSH 会话里
/// 每次准备都因 `.dart_tool/fushi_patched/` 下的 junction 失败（BUG-5745）。所以
/// 一个 junction 只有在「走它的只有建它的进程及其子进程、走前先在本进程确认」或
/// 「上游设计非链接不可、且已有能力探测」时才可以存在；其余一律用真实目录。
///
/// 这里扫仓库里会在用户 / worker 机器上跑的代码（工具、脚本、CI、app 与各包的
/// lib、原生工程，不含测试与第三方源码），凡是会建目录链接的写法（`mklink`、
/// dart:io `Link(...).create*`——Windows 上没有 symlink 特权时就是 junction——、
/// PowerShell `New-Item -ItemType Junction|SymbolicLink`、Node `fs.symlink*`）都必须
/// 登记在 [_allowed] 并写明为什么不会被别的进程走到；登记了却已不再建链接的也算红，
/// 免得登记表只增不减。
const Map<String, String> _allowed = <String, String>{
  'fushi/tool/patched_pub.dart':
      'placeEntry 只在 copyEntries 为假时建链接，而它默认是 Platform.isWindows：'
      'Windows 上补丁包一律是条目的真实副本（patched_pub_test 的 RedirectionGuard 用例）',
  'fushi/tool/test_flow/heavy_analyze_path.dart':
      '本机 analyze 的别名 junction 只由 heavy 自己起的 analyze 进程走（继承 heavy 的'
      '缓解策略）；建完先在本进程走一遍，走不通就删掉、从真实路径跑',
  'fushi/tool/dist_test/plugin_junctions.dart':
      'Flutter 的 Windows 插件构建只经 ephemeral/.plugin_symlinks 下的链接找插件'
      '（上游设计，非链接不可）；worker_build.sh 先探测本会话能否走 junction，'
      '不能就报缺这项能力、不接 Windows 构建',
  'fushi/tool/dist_test/worker_build.sh': '上面那条能力探测本身：建一个 junction 再用 cmd 走一遍',
};

final RegExp _linkCreation = RegExp(
  r'mklink'
  r'|ItemType\s+(Junction|SymbolicLink)'
  r'|symlinkSync|fs\.symlink'
  r'|Link\([^;]*?\)\s*\.\.?\s*create(Sync)?\(',
  caseSensitive: false,
  dotAll: true,
);

const List<String> _roots = <String>[
  'fushi/tool',
  'fushi/lib',
  'fushi/windows',
  'tool',
  'ci',
  '.github',
  'packages',
  'native',
];

final RegExp _scanned = RegExp(
  r'(\.(dart|sh|ps1|psm1|py|mjs|cjs|js|yml|yaml|cmd|bat|cmake)|CMakeLists\.txt)$',
);

bool _skipped(String rel) =>
    rel.contains('/test/') ||
    rel.contains('integration_test/') ||
    rel.contains('third_party/') ||
    rel.contains('fushidicts_external/');

void main() {
  /// 测试 cwd 恒为 `fushi/`。
  final String root = Directory.current.parent.path;

  test('建目录链接（Windows 上即 junction）的地方只有登记过的几处', () {
    final ProcessResult r = Process.runSync('git', <String>[
      '-C',
      root,
      'ls-files',
      '--',
      ..._roots,
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final List<String> files = '${r.stdout}'
        .split('\n')
        .map((String l) => l.trim())
        .where((String l) => l.isNotEmpty && _scanned.hasMatch(l))
        .where((String l) => !_skipped(l))
        .toList();
    expect(files.length, greaterThan(1000), reason: '扫描范围不对：${files.length}');
    final Set<String> found = <String>{
      for (final String rel in files)
        if (File('$root/$rel').existsSync() &&
            _linkCreation.hasMatch(
              utf8.decode(
                File('$root/$rel').readAsBytesSync(),
                allowMalformed: true,
              ),
            ))
          rel,
    };
    expect(
      found.difference(_allowed.keys.toSet()),
      isEmpty,
      reason:
          '新的建链接处：Windows 上它是 junction，开了 RedirectionGuard 的进程'
          '会拒走（errno 448，BUG-5805）。改成真实目录；确实非链接不可时登记进 '
          '_allowed 并写明谁会走它、走不通时怎么办',
    );
    expect(
      _allowed.keys.toSet().difference(found),
      isEmpty,
      reason: '登记了却已不再建链接：从 _allowed 删掉',
    );
  });

  test('判据自检：各种建法都认得出，只读链接的写法不算', () {
    for (final String s in <String>[
      'cmd /c mklink /J a b',
      "Process.runSync('cmd', ['/c', 'mklink', '/J', a, b])",
      'New-Item -ItemType Junction -Path a -Target b',
      'New-Item -ItemType SymbolicLink -Path a -Target b',
      "fs.symlinkSync(a, b, 'junction')",
      'Link(path).createSync(target)',
      "Link(p.join(a, 'b'))\n  ..createSync(target)",
      'await Link(x).create(y)',
    ]) {
      expect(_linkCreation.hasMatch(s), isTrue, reason: s);
    }
    for (final String s in <String>[
      'Link(path).deleteSync()',
      'Link(path).targetSync()',
      "Link('/proc/1/exe').resolveSymbolicLinksSync()",
      'FileSystemEntity.isLinkSync(path)',
    ]) {
      expect(_linkCreation.hasMatch(s), isFalse, reason: s);
    }
  });
}
