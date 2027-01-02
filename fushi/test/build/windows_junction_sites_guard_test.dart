// 扫描面：`git -C <仓库根> ls-files -- <_roots>` 列下面登记的各棵树（找建目录链接的脚本 / 源码）。
// tests-for-changes: fushi/tool/** fushi/lib/** fushi/windows/** fushi/linux/**
// tests-for-changes: fushi/macos/** fushi/android/** fushi/ios/** tool/** ci/**
// tests-for-changes: .github/** packages/** native/**

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/link_creation_scan.dart';

/// 建目录链接的地方只许是下面登记的这几处（BUG-5805）。
///
/// 起因：Windows 的 RedirectionGuard（PROCESS_MITIGATION_REDIRECTION_TRUST_POLICY，
/// Microsoft Learn）让开了它的进程拒走「非管理员账户建的 junction」，报 errno 448
/// ERROR_UNTRUSTED_MOUNT_POINT；开不开是每个**使用方进程**自己的事（子进程继承），
/// 与 junction 是谁、在哪个会话建的无关。dist worker wight-win 的 OpenSSH 会话里
/// 每次准备都因 `.dart_tool/fushi_patched/` 下的 junction 失败（BUG-5745）。所以
/// Windows 上一个 junction 只有在「走它的只有建它的进程及其子进程、走前先在本进程
/// 确认」或「上游设计非链接不可、且已有能力探测」时才可以存在；其余一律用真实目录。
///
/// 扫仓库里会在用户 / worker 机器上跑的代码（工具、脚本、CI、app 与各包的源码、
/// 原生工程，不含测试与第三方源码），识别规则见 link_creation_scan.dart（Dart 按
/// 静态类型 `Link`，脚本按各语言的建链接写法）。每处都必须登记在 [_windows] 或
/// [_posixOnly] 并写明理由；登记了却已不再建链接的也算红，免得登记表只增不减。
const Map<String, String> _windows = <String, String>{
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
  'fushi/tool/dist_test/worker_slot.sh':
      '节点能力 dir-links 的探测（BUG-6497）：临时目录里建一个 junction 再用 cmd 走一遍，'
      '走不通就不报这项能力、节点不接要它的套件',
  'fushi/tool/sched/sched_exes.dart': '同一项能力在本机的探测：建完用 cmd 走一遍就删',
  'fushi/tool/test_flow/dist_plan.dart': '不建链接：mklink 是识别「测试要 dir-links」的标记字面量',
  'fushi/lib/src/storage/data_root_migrator.dart':
      '数据根跨盘搬移照原样重建用户自己放在书库里的链接（不重建就是报成功却少内容）。'
      '`Link.create` 建的是符号链接、不是 junction；开始复制前先在目标盘上试建，建不了就'
      '拒绝迁移。搬回时重建同一条。同盘改名后，指向书库内部的绝对链接也照此改写；建不了就'
      '保留原链接、在完成页列出',
  'packages/fushi_server/lib/src/backup/server_backup.dart':
      '还原整机备份时，备份没跟进去的链接照原样带进新数据（不重建就是还原后少内容）。'
      '`Link.create` 建的是符号链接、不是 junction；建不了就抛错，整次还原撤回',
  'packages/fushi_core/lib/storage/directory_move.dart':
      '跨盘搬目录时，调用方要求保留链接（`TreeLinks.copy`，只有服务端还原搬移旧数据用）才照原样'
      '重建用户自己放在里面的链接。同上：符号链接，建不了就整次搬移抛错、源目录不动',
  'packages/fushi_server/lib/src/backup/server_restore_swap.dart':
      '还原时跨盘搬移旧数据，照原样重建用户自己放在里面的链接。同上：符号链接，建不了就'
      '整次还原撤回',
  'tool/native_crates_test.py':
      'Python / PowerShell 单元测试夹具：Windows 侧（SEED_RACE_PS1 / ATOMIC_CONTRACT_PS1）'
      '在临时目录建 junction 验 Test-SameNativePath / Copy-NativeFromSibling 的路径别名'
      '排除自身，走它的只有本测试进程及其子进程，建完先在本进程列目录确认能穿过（开'
      'RedirectionGuard 走不通时不穿过、立即删除）并在 finally 清理；POSIX 侧'
      'test_sibling_copy_skips_self_through_symlink 仅在非 Windows（os.name != "nt"）'
      '建目录符号链接',
};

/// 只在 macOS / Linux 上跑的位置：那里没有 RedirectionGuard。
const Map<String, String> _posixOnly = <String, String>{
  'tool/release_relabel_test.py':
      'Python 单元测试夹具：在临时目录造 macOS framework 的 Versions/Current 链接，'
      '验换标签不顺着链接改两遍；只在 Linux 的 CI 步骤里跑',
  'fushi/tool/test_flow/suite_reads.c':
      '不建链接：LD_PRELOAD 记录器接管 `symlink` / `symlinkat`，把测试自己建的路径记下来，'
      '再原样转给 libc；只在 Linux 上编译',
  '.github/scripts/fetch_onnxruntime_nuget.py':
      'Linux 运行器上给 libonnxruntime.so 建 soname 符号链接（`os.symlink`，'
      '只在 Linux 包的分支里）',
  'fushi/tool/pack/test_extend_recommended_pack.py':
      'Python 单元测试夹具：在临时目录造一个指出字典目录的符号链接，验越界拒绝'
      '（Windows 上无 symlink 特权时该用例自行跳过）',
  'native/fushi_compute/src/archive.rs':
      '软件包解包（本机语音引擎发行包）还原包里的符号链接：`std::os::unix::fs::symlink` '
      '只在 `#[cfg(unix)]` 的 make_symlink 里，非 Unix 上 restore_symlinks 恒为假、走不到',
  'fushi/tool/flutter_sdk_store.dart':
      '建 SDK 条目时 _linkTree / _copyTree 原样重建来源树里的符号链接（bin/cache 里'
      'macOS framework 的 Versions/Current 之类）；Windows 上列目录跟随链接、拷真实'
      '内容，`Link.createSync` 那一支带 `!Platform.isWindows`，不建 junction',
};

const List<String> _roots = <String>[
  'fushi/tool',
  'fushi/lib',
  'fushi/windows',
  'fushi/linux',
  'fushi/macos',
  'fushi/android',
  'fushi/ios',
  'tool',
  'ci',
  '.github',
  'packages',
  'native',
];

final RegExp _script = RegExp(
  r'(\.(sh|ps1|psm1|py|mjs|cjs|js|ts|yml|yaml|cmd|bat|cmake|rs|kt|kts|java|'
  r'gradle|c|cc|cpp|h|hpp|m|mm|swift)|CMakeLists\.txt)$',
);

/// 测试不在扫描面里（见上）：Dart 的 `test/`，Rust / Python 的 `tests/` 同一回事。
bool _skipped(String rel) =>
    rel.contains('/test/') ||
    rel.contains('/tests/') ||
    rel.contains('integration_test/') ||
    rel.contains('third_party/') ||
    rel.contains('fushidicts_external/');

void main() {
  /// 测试 cwd 恒为 `fushi/`。
  final String root = Directory.current.parent.path;

  test('建目录链接的地方只有登记过的几处', () async {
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
        .where((String l) => l.isNotEmpty && !_skipped(l))
        .where((String l) => File('$root/$l').existsSync())
        .toList();
    final List<String> dart = files
        .where((String l) => l.endsWith('.dart'))
        .toList();
    final List<String> scripts = files.where(_script.hasMatch).toList();
    expect(dart.length, greaterThan(3000), reason: '扫描范围不对');
    expect(scripts.length, greaterThan(500), reason: '扫描范围不对');

    final Set<String> found = <String>{
      for (final String rel in scripts)
        if (scriptCreatesLink(
          String.fromCharCodes(File('$root/$rel').readAsBytesSync()),
        ))
          rel,
    };
    final Set<String> dartHits = await dartFilesCreatingLinks(
      dart.map((String rel) => '$root/$rel'),
    );
    final String rootNorm = File(root).absolute.path.replaceAll(r'\', '/');
    for (final String abs in dartHits) {
      found.add(abs.replaceAll(r'\', '/').substring(rootNorm.length + 1));
    }
    final Set<String> allowed = <String>{..._windows.keys, ..._posixOnly.keys};
    expect(
      found.difference(allowed),
      isEmpty,
      reason:
          '新的建链接处：Windows 上它是 junction / 符号链接，开了 RedirectionGuard 的'
          '进程会拒走 junction（errno 448，BUG-5805）。改成真实目录；确实非链接不可时'
          '登记进 _windows（写明谁会走它、走不通时怎么办）或只在 macOS / Linux 跑的'
          '登记进 _posixOnly',
    );
    expect(allowed.difference(found), isEmpty, reason: '登记了却已不再建链接：从登记表删掉');
  }, timeout: const Timeout(Duration(minutes: 5)));

  group('判据自检', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('link_scan_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('脚本：各语言的建法都认得出（含复审列出的变体），只读链接的写法不算', () {
      for (final String s in <String>[
        'cmd /c mklink /J a b',
        "Process.runSync('cmd', ['/c', 'mklink', '/J', a, b])",
        "Process.run('cmd', ['/c', 'mk' 'link', '/J', a, b])",
        'cmd = "mk" + "link /J a b"',
        'New-Item -ItemType Junction -Path a -Target b',
        'New-Item -ItemType SymbolicLink -Path a -Target b',
        'New-Item -Type Junction -Path a -Target b',
        "New-Item -ItemType 'Junction' a",
        'New-Item -ItemType:Junction a',
        '[IO.Directory]::CreateSymbolicLink(a, b)',
        'Files.createSymbolicLink(a, b)',
        "fs.symlinkSync(a, b, 'junction')",
        "fs.promises.symlink(a, b, 'junction')",
        'os.symlink(a, b)',
        'Path(a).symlink_to(b)',
        'std::os::windows::fs::symlink_dir(a, b)?;',
        'junction::create(a, b)?;',
        'file(CREATE_LINK a b SYMBOLIC)',
        'cmake -E create_symlink a b',
      ]) {
        expect(scriptCreatesLink(s), isTrue, reason: s);
      }
      for (final String s in <String>[
        'Get-Item a | Select-Object LinkType',
        'os.readlink(a)',
        'fs.readlinkSync(a)',
        'webkit_web_view_execute_editing_command(w, WEBKIT_EDITING_COMMAND_CREATE_LINK);',
        'echo "symlink support"',
      ]) {
        expect(scriptCreatesLink(s), isFalse, reason: s);
      }
    });

    test('Dart：按静态类型 Link 认 create / createSync（变量、字段、级联、fromUri、'
        'tear-off），也认经子进程 mklink；别的类型的 create、只读链接与注释不算', () async {
      final Map<String, String> creates = <String, String>{
        'ctor': 'void f(String p, String t) { Link(p).createSync(t); }',
        'variable':
            'void f(String path, String target) {\n'
            '  final Link link = Link(path);\n'
            '  link.createSync(target);\n'
            '}',
        'inferred':
            'Future<void> f(String p, String t) async {\n'
            '  final l = Link(p);\n'
            '  await l.create(t);\n'
            '}',
        'fromUri': 'void f(Uri u, String t) { Link.fromUri(u).createSync(t); }',
        'cascade': 'void f(String p, String t) { Link(p)..createSync(t); }',
        'field':
            'class C { C(this.l); final Link l; void f(String t) => l.createSync(t); }',
        'promoted':
            'void f(FileSystemEntity e, String t) { if (e is Link) e.createSync(t); }',
        'tearoff':
            'void f(String p, List<String> ts) { ts.forEach(Link(p).createSync); }',
        'process':
            'void f(String p, String t) {\n'
            "  Process.runSync('cmd', <String>['/c', 'mk' 'link', '/J', p, t]);\n"
            '}',
      };
      final Map<String, String> clean = <String, String>{
        'comment': '// Made with `mklink /J` by the tool.\nvoid f() {}',
        'dir': 'void f(String p) { Directory(p).createSync(recursive: true); }',
        'read': 'String f(String p) => Link(p).targetSync();',
        'delete': 'void f(String p) { Link(p).deleteSync(); }',
      };
      final Map<String, String> paths = <String, String>{};
      void write(Map<String, String> m) => m.forEach((String k, String body) {
        paths[k] = (File(
          '${tmp.path}/$k.dart',
        )..writeAsStringSync("import 'dart:io';\n$body\n")).path;
      });
      write(creates);
      write(clean);
      final Set<String> hits = await dartFilesCreatingLinks(paths.values);
      String name(String p) =>
          p.replaceAll(r'\', '/').split('/').last.replaceAll('.dart', '');
      expect(hits.map(name).toSet(), creates.keys.toSet());
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
