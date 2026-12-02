// 守卫：列仓库目录的测试必须声明扫描面（`// tests-for-changes: <glob>`），选测才选得中它。
//
// 选测（`tool/pre_push_check.dart`；PR CI 的 affected-tests 跑同一份实现）按测试源码里的
// 路径字面量挑测试，目录字面量下文件多于预算（60 个）时不触发。扫大树的守卫原先靠
// `docs/agent/fast-workflow.md` 里一张手写的「目录枚举型守卫」表整批兜底，表漏登记就选不中：
// 2026-12-02 `test/build/regex_declaration_body_guard_test.dart`（扫 `test/` 全树、不在表里）
// 在「只新增一个测试文件」的改动上没被选中（`pre_push_check --list --files
// fushi/test/build/baked_secret_files_untracked_guard_test.dart` 实测 62 条里没有它）。
//
// 现在扫描面只登记在一处：扫描写在哪个文件，就在那个文件里写
// `// tests-for-changes: <glob>`（测试自己，或它经相对 import 用到的 helper——语料 helper
// 一行声明覆盖上百个调用方）。选测器（`tool/tests_for_changes.dart` 的 `buildReferenceIndex`）
// 取测试自己与它相对 import 闭包里的全部声明，声明的 glob 对任何改动都触发；那张表已删。
//
// 本守卫按语法树找出每个测试（连同它 import 的 helper）里**静态追得到根**的列目录调用
// （判据见 `test/helpers/scan_scope_scan.dart`），要求每个根都被选测器眼里该测试的声明
// 覆盖（某条 glob 命中根下至少一个现存文件），或在写出根的文件里用
// `// tests-for-changes-ignore: <根>` 明说这个目录只是 fixture。追不到根的扫描（运行时算出
// 来的路径）判据看不见，那类守卫自己写声明（`ast_receiver_guard_test.dart`、
// `powershell_51_compat_guard_test.dart`）。
//
// tests-for-changes: fushi/test/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/tests_for_changes.dart';
import '../helpers/scan_scope_scan.dart';

/// 一处没声明的扫描：哪个测试、在哪列的、列的根、声明该写在哪个文件。
typedef _Uncovered = ({String test, DirectoryScan scan});

/// [test] 的扫描里，没被**写出根的那个文件**（[DirectoryScan.origin]）自己的声明
/// [globsOf] 覆盖、也没被它的 [ignored] 豁免的。[filesUnder] 给出根下的现存文件（仓库根相对）。
///
/// 只认 origin 自己的声明：origin 在测试的相对 import 闭包里，选测器必然带上它（选得中）；
/// 而「合并后必跑」清单（`tests_for_changes.dart --scope-guards`）按测试文件自己的声明
/// 派生，靠别的 helper 碰巧声明了同一棵树而漏写的测试会从清单里掉出去。
List<_Uncovered> _uncovered(
  String test,
  List<DirectoryScan> scans, {
  required List<String> Function(String origin) globsOf,
  required Set<String> Function(String origin) ignored,
  required List<String> Function(String root) filesUnder,
}) {
  return <_Uncovered>[
    for (final DirectoryScan s in scans)
      if (!ignored(s.origin).contains(s.root) &&
          !globsOf(s.origin)
              .map(globToRegExp)
              .any(
                (RegExp re) =>
                    re.hasMatch('${s.root}/__scope_probe__.dart') ||
                    filesUnder(s.root).any(re.hasMatch),
              ))
        (test: test, scan: s),
  ];
}

void main() {
  final RepoFs fs = RepoFs(locateRepoRoot(Directory.current));
  final String root = fs.root.path.replaceAll(r'\', '/');

  group('判据自校验（合成语料，与磁盘互不依赖）', () {
    const Set<String> dirs = <String>{
      'fushi',
      'fushi/lib',
      'fushi/lib/src',
      'fushi/test',
      'packages',
      'packages/x',
      'packages/x/lib',
      'native',
      'native/x',
    };
    bool isDir(String p) => dirs.contains(p);

    List<String> rootsOf(Map<String, String> files, String test) => <String>{
      for (final DirectoryScan s in repoDirectoryScans(
        test,
        read: (String p) => files[p],
        isDir: isDir,
      ))
        '${s.root}@${s.origin}',
    }.toList()..sort();

    test('直接、变量、for-in 集合、拼接、join、仓库根前缀（至少两段）都追得到', () {
      const String t = 'fushi/test/a_test.dart';
      final Map<String, String> files = <String, String>{
        t: r'''
import 'dart:io';
import 'package:path/path.dart' as p;
const String _lib = 'lib/src';
void main(String repoRoot) {
  Directory('lib').listSync(recursive: true);
  final Directory d = Directory(_lib);
  d.listSync();
  for (final String r in <String>['../packages/x/lib', 'test']) {
    Directory(r).list();
  }
  Directory(p.join(repoRoot, 'native', 'x')).listSync();
  Directory(p.join(repoRoot, 'native')).listSync();
  Directory('$repoRoot/fushi/lib').listSync();
  <Directory>[Directory('../native/x')].expand((Directory d) => d.listSync());
}
''',
      };
      expect(rootsOf(files, t), <String>[
        'fushi/lib/src@$t',
        'fushi/lib@$t',
        'fushi/test@$t',
        'native/x@$t',
        'packages/x/lib@$t',
      ]);
    });

    test('helper 写死的根记到 helper；形参由调用方传字面量的记到调用方', () {
      const String t = 'fushi/test/b_test.dart';
      const String h = 'fushi/test/helpers/scan.dart';
      final Map<String, String> files = <String, String>{
        t: '''
import 'helpers/scan.dart';
void main() { dartFilesUnder('lib/src'); libFiles(); }
''',
        h: '''
import 'dart:io';
List<FileSystemEntity> dartFilesUnder(String root) =>
    Directory(root).listSync(recursive: true);
List<FileSystemEntity> libFiles() => Directory('lib').listSync();
''',
      };
      expect(rootsOf(files, t), <String>['fushi/lib/src@$t', 'fushi/lib@$h']);
    });

    test('临时目录、当前目录、越出仓库、容器目录都不算', () {
      const String t = 'fushi/test/c_test.dart';
      final Map<String, String> files = <String, String>{
        t: r'''
import 'dart:io';
void main() {
  final Directory tmp = Directory.systemTemp.createTempSync('x');
  tmp.listSync();
  Directory('${tmp.path}/lib').listSync();
  Directory.current.listSync();
  Directory('../..').listSync();
  Directory('../packages').listSync();
  Directory('.').listSync();
  Directory('lib/nope').listSync();
}
''',
      };
      expect(rootsOf(files, t), isEmpty);
    });

    test('覆盖规则：写出根的文件自己的声明命中根下文件才算，ignore 豁免', () {
      final List<DirectoryScan> scans = <DirectoryScan>[
        (file: 't', line: 1, root: 'fushi/lib', origin: 't'),
        (file: 't', line: 2, root: 'native', origin: 'h'),
      ];
      List<String> filesUnder(String r) => <String>['$r/a.cc'];
      Set<String> none(String _) => <String>{};
      expect(
        _uncovered(
          't',
          scans,
          globsOf: (String o) => <String>['fushi/lib/**', 'native/**'],
          ignored: none,
          filesUnder: filesUnder,
        ),
        isEmpty,
      );
      expect(
        _uncovered(
          't',
          scans,
          globsOf: (String o) => <String>['fushi/test/**'],
          ignored: none,
          filesUnder: filesUnder,
        ).map((_Uncovered u) => u.scan.root),
        <String>['fushi/lib', 'native'],
      );
      expect(
        _uncovered(
          't',
          scans,
          globsOf: (String o) => <String>['fushi/lib/**'],
          ignored: (String o) => o == 'h' ? <String>{'native'} : <String>{},
          filesUnder: filesUnder,
        ),
        isEmpty,
      );
      // 声明写在别的文件里不算：native 的根写在 h，只有 t 声明了它。
      expect(
        _uncovered(
          't',
          scans,
          globsOf: (String o) =>
              o == 't' ? <String>['fushi/lib/**', 'native/**'] : <String>[],
          ignored: none,
          filesUnder: filesUnder,
        ).map((_Uncovered u) => u.scan.root),
        <String>['native'],
      );
    });
  });

  test('列仓库目录的测试都声明了扫描面（选测器按声明选中它们）', () {
    final RepoSourceReader read = diskReader(root);
    final RepoDirProbe probe = diskDirProbe(root);
    bool isDir(String p) =>
        probe(p) && !p.split('/').any(kNonSourceDirs.contains);
    final Map<String, String?> sources = <String, String?>{};
    String? cachedRead(String p) => sources.putIfAbsent(p, () => read(p));
    final Map<String, CompilationUnit?> parsed = <String, CompilationUnit?>{};
    final Map<String, List<String>> files = <String, List<String>>{};
    List<String> filesUnder(String r) => files.putIfAbsent(
      r,
      () => <String>[
        for (final FileSystemEntity e in Directory(
          '$root/$r',
        ).listSync(recursive: true, followLinks: false))
          if (e is File)
            e.path.replaceAll(r'\', '/').substring(root.length + 1),
      ],
    );
    Set<String> ignored(String origin) =>
        extractDeclaredIgnoredPaths(cachedRead(origin) ?? '');

    int scanned = 0;
    int scanning = 0;
    final List<String> problems = <String>[];
    for (final String test in listAppTestFiles(fs)) {
      final List<DirectoryScan> scans = repoDirectoryScans(
        test,
        read: cachedRead,
        isDir: isDir,
        parsed: parsed,
      );
      scanned++;
      if (scans.isEmpty) continue;
      scanning++;
      for (final _Uncovered u in _uncovered(
        test,
        scans,
        globsOf: (String origin) =>
            extractDeclaredTriggerGlobs(cachedRead(origin) ?? ''),
        ignored: ignored,
        filesUnder: filesUnder,
      )) {
        problems.add(
          '${u.test}: ${u.scan.file}:${u.scan.line} 列了 ${u.scan.root}，'
          '没有声明覆盖它——在 ${u.scan.origin} 加 '
          '`// tests-for-changes: ${u.scan.root}/**`',
        );
      }
    }
    expect(scanned, greaterThan(3000), reason: '测试文件枚举塌了');
    expect(
      scanning,
      greaterThan(300),
      reason: '追得到根的列目录测试实测 600 上下，塌到这么少是判据坏了，下面的检查会假绿',
    );
    expect(
      problems.toSet().toList()..sort(),
      isEmpty,
      reason:
          '这些测试列了仓库目录却没声明扫描面：改动落在那棵树里时选测选不中它们，'
          '红会直接进 develop（2026-12-02 regex_declaration_body_guard_test 就是这样）。'
          '声明写在写出根的那个文件里（helper 里写一行，所有用它的测试都带上）。',
    );
  });
}
