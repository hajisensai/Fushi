// 守卫：列仓库目录的测试必须声明扫描面（`// tests-for-changes: <glob>`），选测才选得中它。
//
// 选测（`tool/pre_push_check.dart`；PR CI 的 affected-tests 跑同一份实现）按测试源码里的
// 路径字面量挑测试，目录字面量下文件多于预算（60 个）时不触发。扫大树的守卫原先靠
// `docs/agent/fast-workflow.md` 里一张手写的「目录枚举型守卫」表整批兜底，表漏登记就选不中：
// 2026-12-02 `test/build/regex_declaration_body_guard_test.dart`（扫 `test/` 全树、不在表里）
// 在「只新增一个测试文件」的改动上没被选中。
//
// 现在扫描面只登记在一处：扫描写在哪个文件，就在那个文件里写 `// tests-for-changes: <glob>`
// （测试自己，或它经相对 import 用到的 helper）。选测器（`tool/tests_for_changes.dart` 的
// `buildReferenceIndex`）取测试自己与它相对 import 闭包里的全部声明，声明的 glob 对任何改动
// 都触发；「合并后必跑」清单（`--scope-guards`）从同一批声明派生。
//
// 判据（`test/helpers/scan_scope_scan.dart` 追根、`test/helpers/scan_scope_check.dart` 判定）
// 是 fail-closed 的：
// - 每处 `listSync` / `list` / `Glob` / `git ls-files` 都按数据流追根；追到仓库目录的，写出根的
//   那个文件的声明必须**覆盖整个根**（根下出现的每种扩展名、任意深度的探针都命中；glob /
//   pathspec 按模式本身造探针）；
// - 只追到临时目录来源（`Directory.systemTemp`、`createTemp*`）的不算扫描；
// - 追不到的一律进 [kUnscopedListings]（逐文件处数与理由，多了少了都红）；
// - 宽泛声明（`**`、`fushi/**`、`packages/**` 这类）进 [kBroadScopeGlobs] 写明理由；
// - 递归列整棵源码树（`fushi/lib`、`fushi/lib/src`、`packages/<包>/lib`）的只许是共享语料
//   `test/helpers/source_corpus.dart`（进程内只读一次、默认不读生成文件）；别处自己列的进
//   [kWholeTreeListings] 写明为什么不能用（逐文件处数，多了少了都红）。
//
// 判定要全仓库的文件清单（根下出现了哪些扩展名），所以本守卫随任何改动都跑。
// tests-for-changes: **

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/tests_for_changes.dart';
import '../helpers/scan_scale.dart';
import '../helpers/scan_scope_check.dart';
import '../helpers/scan_scope_scan.dart';
import 'scan_scope_ledger.dart';

/// 合成仓库的目录。
const Set<String> _dirs = <String>{
  '',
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

/// 合成仓库里各根下的文件（覆盖判定看扩展名）。
List<String> _synthFiles(String root) {
  const List<String> all = <String>[
    'fushi/pubspec.yaml',
    'fushi/lib/a.dart',
    'fushi/lib/src/b.dart',
    'fushi/lib/i18n/en.json',
    'fushi/test/a_test.dart',
    'packages/x/lib/x.dart',
    'native/x/src/lib.rs',
    'README.md',
  ];
  final RegExp re = globToRegExp(root.isEmpty ? '**' : '$root/**');
  return <String>[
    for (final String f in all)
      if (re.hasMatch(f)) f,
  ];
}

const String _t = 'fushi/test/a_test.dart';
const String _h = 'fushi/test/helpers/h.dart';

/// [files] 里测试 [_t] 的各处扫描，记成 `根@origin`（追不到的记 `?`）。
List<String> _roots(Map<String, String> files) => <String>{
  for (final DirectoryScan s in repoDirectoryScans(
    _t,
    read: (String p) => files[p],
    isDir: _dirs.contains,
  ))
    s.root == null ? '?' : '${s.pattern ?? s.root}@${s.origin}',
}.toList()..sort();

/// 合成仓库上跑判定（账本为空）。宽泛声明的登记另有用例，这里只看覆盖与追根。
List<String> _problems(Map<String, String> files) => checkScanScopes(
  tests: <String>[_t],
  read: (String p) => files[p],
  isDir: _dirs.contains,
  filesUnder: _synthFiles,
  unscoped: const <String, UnscopedListing>{},
  broad: const <String, BroadScope>{},
).problems.where((String p) => !p.contains('宽泛')).toList();

/// 一条合成语料：源码、期望追到的根、补上的声明（加到写出根的文件顶上之后判定转绿）。
typedef _Case = ({
  Map<String, String> files,
  List<String> roots,
  List<String> declare,
});

final Map<String, _Case> _cases = <String, _Case>{
  '直接字面量': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ Directory('lib').listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/**'],
  ),
  '带形参的函数返回路径': (
    files: <String, String>{
      _t: "import 'dart:io'; String r(String s) => s; void main(){ Directory(r('lib')).listSync(); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
  '块体 return': (
    files: <String, String>{
      _t: "import 'dart:io'; String r() { return 'lib'; } void main(){ Directory(r()).listSync(); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
  '类静态常量': (
    files: <String, String>{
      _t: "import 'dart:io'; class R { static const String lib = 'lib'; } void main(){ Directory(R.lib).listSync(); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
  'import as 前缀的常量': (
    files: <String, String>{
      _t: "import 'dart:io'; import 'helpers/h.dart' as h; void main(){ Directory(h.libRoot).listSync(); }",
      _h: "const String libRoot = 'lib';",
    },
    roots: <String>['fushi/lib@$_h'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
  'path 包换了前缀别名': (
    files: <String, String>{
      _t: "import 'dart:io'; import 'package:path/path.dart' as pp; void main(){ Directory(pp.join('..','native','x')).listSync(recursive: true); }",
    },
    roots: <String>['native/x@$_t'],
    declare: <String>['native/x/**'],
  ),
  'Directory.current.path 拼单段尾巴': (
    files: <String, String>{
      _t: "import 'dart:io'; import 'package:path/path.dart' as p; void main(){ Directory(p.join(Directory.current.path, 'lib')).listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/**'],
  ),
  '插值 Directory.current': (
    files: <String, String>{
      _t: r"import 'dart:io'; void main(){ Directory('${Directory.current.path}/lib').listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/**'],
  ),
  '.absolute / .parent': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ Directory('lib/src').absolute.parent.listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/**'],
  ),
  "Directory('.') 是整个 fushi/": (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ Directory('.').listSync(recursive: true); }",
    },
    roots: <String>['fushi@$_t'],
    declare: <String>['fushi/**'],
  ),
  'Directory.fromUri': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ Directory.fromUri(Uri.directory('lib')).listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/**'],
  ),
  '类字段初值': (
    files: <String, String>{
      _t: "import 'dart:io'; class S { final Directory d = Directory('lib'); void go(){ d.listSync(); } } void main(){ S().go(); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
  'this. 构造形参': (
    files: <String, String>{
      _t: "import 'dart:io'; class S { S(this.root); final String root; void go(){ Directory(root).listSync(); } } void main(){ S('lib').go(); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
  '对象字段（构造实参）': (
    files: <String, String>{
      _t: "import 'dart:io'; class R { const R(this.path); final String path; } const List<R> rs = <R>[R('lib')]; void main(){ for (final R r in rs) { Directory(r.path).listSync(recursive: true); } }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/**'],
  ),
  'helper 两层转传形参': (
    files: <String, String>{
      _t: "import 'helpers/h.dart'; void main(){ a('lib'); }",
      _h: "import 'dart:io'; void a(String r) => b(r); void b(String q) { Directory(q).listSync(); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
  'part 文件': (
    files: <String, String>{
      _t: "import 'dart:io'; part 'a_part.dart'; void main(){ go(); }",
      'fushi/test/a_part.dart':
          "part of 'a_test.dart'; void go(){ Directory('lib').listSync(); }",
    },
    roots: <String>['fushi/lib@fushi/test/a_part.dart'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
  'await for + list()': (
    files: <String, String>{
      _t: "import 'dart:io'; Future<void> main() async { await for (final e in Directory('../packages/x/lib').list(recursive: true)) {} }",
    },
    roots: <String>['packages/x/lib@$_t'],
    declare: <String>['packages/x/lib/**'],
  ),
  '级联': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ final d = Directory('lib')..createSync(); d.listSync(); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
  'late 变量后赋值': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ late Directory d; d = Directory('lib'); d.listSync(); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
  '同名局部变量按作用域取': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ { final d = Directory('lib'); d.listSync(); } { final d = 'x'; print(d); } }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
  'roots.map(Directory.new).expand': (
    files: <String, String>{
      _t: "import 'dart:io'; const roots = <String>['lib','../native/x']; void main(){ roots.map(Directory.new).expand((d) => d.listSync(recursive: true)); }",
    },
    roots: <String>['fushi/lib@$_t', 'native/x@$_t'],
    declare: <String>['fushi/lib/**', 'native/x/**'],
  ),
  'map 字面量的 values': (
    files: <String, String>{
      _t: "import 'dart:io'; const m = {'a':'lib'}; void main(){ for (final r in m.values) { Directory(r).listSync(); } }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
  '命名实参': (
    files: <String, String>{
      _t: "import 'helpers/h.dart'; void main(){ scan(root: 'lib'); }",
      _h: "import 'dart:io'; void scan({required String root}) { Directory(root).listSync(); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
  '列目录得到的子目录再列': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ for (final d in Directory('../packages').listSync().whereType<Directory>()) { Directory('\${d.path}/lib').listSync(recursive: true); } }",
    },
    roots: <String>['packages/*/lib@$_t', 'packages@$_t'],
    declare: <String>['packages/*/lib/**', 'packages/*/*'],
  ),
  'tear-off 交给 expand': (
    files: <String, String>{
      _t: "import 'dart:io'; List<FileSystemEntity> scan(String r) => Directory(r).listSync(recursive: true); void main(){ <String>['lib'].expand(scan); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/**'],
  ),
  'Glob 模式': (
    files: <String, String>{
      _t: "import 'package:glob/glob.dart'; void main(){ Glob('lib/**.dart').listSync(); }",
    },
    roots: <String>['fushi/lib/**.dart@$_t'],
    declare: <String>['fushi/lib/**'],
  ),
  'git ls-files 带 pathspec': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ Process.runSync('git', <String>['ls-files', '--', 'lib/*.dart']); }",
    },
    roots: <String>['fushi/lib/*.dart@$_t'],
    declare: <String>['fushi/lib/**/*.dart'],
  ),
  'git ls-files 不区分大小写的 pathspec': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ Process.runSync('git', <String>['ls-files', '--', ':(icase)lib/*.dart']); }",
    },
    roots: <String>[':(icase)fushi/lib/*.dart@$_t'],
    declare: <String>[':(icase)fushi/lib/**/*.dart'],
  ),
  'git -C 目录 ls-files（pathspec 相对 -C 的目录）': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ Process.runSync('git', <String>['-C', '..', 'ls-files', '--', 'native/x']); }",
    },
    roots: <String>['native/x@$_t'],
    declare: <String>['native/x/**'],
  ),
  'git ls-files 的 pathspec 从集合展开': (
    files: <String, String>{
      _t: "import 'dart:io'; const List<String> roots = <String>['lib', '../native/x']; void main(){ Process.runSync('git', <String>['ls-files', '--', ...roots]); }",
    },
    roots: <String>['fushi/lib@$_t', 'native/x@$_t'],
    declare: <String>['fushi/lib/**', 'native/x/**'],
  ),
  'git ls-files 不带 pathspec（工作目录是仓库根）': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ Process.runSync('git', <String>['ls-files'], workingDirectory: '..'); }",
    },
    roots: <String>['**@$_t'],
    declare: <String>['**'],
  ),
  '集合 add 进的元素': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ final out = <Directory>[Directory('lib')]; out.add(Directory('../native/x')); for (final d in out) d.listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t', 'native/x@$_t'],
    declare: <String>['fushi/lib/**', 'native/x/**'],
  ),
  '只靠 add 填的空集合': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ final out = <Directory>[]; out.add(Directory('../native/x')); for (final d in out) d.listSync(recursive: true); }",
    },
    roots: <String>['native/x@$_t'],
    declare: <String>['native/x/**'],
  ),
  'addAll 整批加入': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ final out = <String>['lib']; out.addAll(<String>['../native/x']); for (final d in out) Directory(d).listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t', 'native/x@$_t'],
    declare: <String>['fushi/lib/**', 'native/x/**'],
  ),
  'insert 插入': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ final out = <String>['lib']; out.insert(0, '../native/x'); for (final d in out) Directory(d).listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t', 'native/x@$_t'],
    declare: <String>['fushi/lib/**', 'native/x/**'],
  ),
  '下标写入': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ final out = <String>['lib']; out[0] = '../native/x'; Directory(out[0]).listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t', 'native/x@$_t'],
    declare: <String>['fushi/lib/**', 'native/x/**'],
  ),
  '级联 ..add 进初值': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ final out = <String>['lib']..add('../native/x'); for (final d in out) Directory(d).listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t', 'native/x@$_t'],
    declare: <String>['fushi/lib/**', 'native/x/**'],
  ),
  '级联写已有变量': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ final out = <String>['lib']; out..add('../native/x'); for (final d in out) Directory(d).listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t', 'native/x@$_t'],
    declare: <String>['fushi/lib/**', 'native/x/**'],
  ),
  '顶层集合在函数里 add': (
    files: <String, String>{
      _t: "import 'dart:io'; final List<String> out = <String>['lib']; void init(){ out.add('../native/x'); } void main(){ init(); for (final d in out) Directory(d).listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t', 'native/x@$_t'],
    declare: <String>['fushi/lib/**', 'native/x/**'],
  ),
  '局部变量先后赋值': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ var r = 'lib'; r = '../native/x'; Directory(r).listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t', 'native/x@$_t'],
    declare: <String>['fushi/lib/**', 'native/x/**'],
  ),
  '顶层变量在函数里重新赋值': (
    files: <String, String>{
      _t: "import 'dart:io'; String root = 'lib'; void main(){ root = '../native/x'; Directory(root).listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t', 'native/x@$_t'],
    declare: <String>['fushi/lib/**', 'native/x/**'],
  ),
  '静态字段在别处赋值': (
    files: <String, String>{
      _t: "import 'dart:io'; class R { static String root = 'lib'; } void main(){ R.root = '../native/x'; Directory(R.root).listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t', 'native/x@$_t'],
    declare: <String>['fushi/lib/**', 'native/x/**'],
  ),
  '集合交给 expect（只读）': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ final out = <String>['lib']; expect(out, isNotEmpty); for (final d in out) Directory(d).listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/**'],
  ),
  '集合交给程序里只读的函数': (
    files: <String, String>{
      _t: "import 'dart:io'; int count(List<String> xs) => xs.length; void main(){ final out = <String>['lib']; count(out); for (final d in out) Directory(d).listSync(recursive: true); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/**'],
  ),
  '互相调用的递归遍历按递归算': (
    files: <String, String>{
      _t: "import 'dart:io'; void a(Directory d){ for (final e in d.listSync()) { if (e is Directory) b(e); } } void b(Directory d) => a(d); void main(){ a(Directory('lib')); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/**'],
  ),
  '类字段初值加上类里、类外经实例 add 的元素': (
    files: <String, String>{
      _t: "import 'dart:io'; class R { final List<String> roots = ['lib']; void more(){ roots.add('../native/x'); } void scan(){ for (final d in roots) Directory(d).listSync(); } } void main(){ final r = R()..more(); r.roots.add('lib/src'); r.scan(); }",
    },
    roots: <String>['fushi/lib/src@$_t', 'fushi/lib@$_t', 'native/x@$_t'],
    declare: <String>['fushi/lib/**', 'native/x/*', 'native/x/*/*'],
  ),
  '与函数同名的局部变量当实参不是递归': (
    files: <String, String>{
      _t: "import 'dart:io'; void main(){ final String main = 'lib'; print(main); Directory(main).listSync(); }",
    },
    roots: <String>['fushi/lib@$_t'],
    declare: <String>['fushi/lib/*', 'fushi/lib/*/*'],
  ),
};

/// 追不到的写法：每种都必须记成「追不到」，账本为空时判定红。
final Map<String, Map<String, String>>
_untraceable = <String, Map<String, String>>{
  '运行时算出的路径': <String, String>{
    _t: "import 'dart:io'; void main(){ Directory(Platform.environment['X']!).listSync(); }",
  },
  '形参没有调用点': <String, String>{
    _t: "import 'dart:io'; void scan(String r) { Directory(r).listSync(); }",
  },
  '未知对象的属性': <String, String>{
    _t: "import 'dart:io'; void main(dynamic s){ s.dir.listSync(); }",
  },
  'git helper 包装（工作目录追不到）': <String, String>{
    _t: "List<String> git(List<String> a) => <String>[]; void main(){ git(<String>['ls-files', '--', 'lib']); }",
  },
  '字符串复合赋值': <String, String>{
    _t: "import 'dart:io'; void main(){ var r = '../native'; r += '/x'; Directory(r).listSync(recursive: true); }",
  },
  '集合被算不出的写改过': <String, String>{
    _t: "import 'dart:io'; void main(){ final out = <String>['lib']; out.fillRange(0, 1, '../native/x'); for (final d in out) Directory(d).listSync(); }",
  },
  '别的类实例的 toString': <String, String>{
    _t: "import 'dart:io'; class S { S(this.p); final String p; } void main(){ Directory(S('lib').toString()).listSync(); }",
  },
  '集合交给不知道写不写的函数': <String, String>{
    _t: "import 'dart:io'; void main(){ final out = <String>['lib']; fill(out); for (final d in out) Directory(d).listSync(); }",
  },
  '集合交给程序里会写它的函数': <String, String>{
    _t: "import 'dart:io'; void fill(List<String> xs) { xs.add('../native/x'); } void main(){ final out = <String>['lib']; fill(out); for (final d in out) Directory(d).listSync(); }",
  },
  '集合有了别名': <String, String>{
    _t: "import 'dart:io'; void main(){ final out = <String>['lib']; final alias = out; alias.add('../native/x'); for (final d in out) Directory(d).listSync(); }",
  },
  '加元素的方法被当 tear-off 交出去': <String, String>{
    _t: "import 'dart:io'; void main(){ final out = <String>['lib']; ['../native/x'].forEach(out.add); for (final d in out) Directory(d).listSync(); }",
  },
  '加元素的方法 tear-off 存进变量': <String, String>{
    _t: "import 'dart:io'; void main(){ final out = <String>['lib']; final f = out.add; f('../native/x'); for (final d in out) Directory(d).listSync(); }",
  },
  '类字段的加元素方法被经实例取走': <String, String>{
    _t: "import 'dart:io'; class R { final List<String> roots = ['lib']; void scan(){ for (final d in roots) Directory(d).listSync(); } } void main(){ final r = R(); ['../native/x'].forEach(r.roots.add); r.scan(); }",
  },
  '集合放进别的集合': <String, String>{
    _t: "import 'dart:io'; void main(){ final out = <String>['lib']; final all = <List<String>>[out]; all.first.add('../native/x'); for (final d in out) Directory(d).listSync(); }",
  },
  '已知前缀后接追不到的段': <String, String>{
    _t: "import 'dart:io'; void main(String x){ Directory('lib/\$x').listSync(); }",
  },
};

/// 真仓库上的两条各要把全部源码解析一遍，合在一个文件里要三分多钟。
enum ScanScopePart {
  /// 判据自检，与测试里列仓库目录的。
  suites,

  /// 经 package: 引进来的产品代码里列仓库目录的。
  packages,
}

/// 判据自检，与测试里列仓库目录的。
void main() => scanScopeDeclarationTests(ScanScopePart.suites);

void scanScopeDeclarationTests(ScanScopePart part) {
  if (part == ScanScopePart.suites) {
    group('判据自校验（合成语料，与磁盘互不依赖）', () {
      test('共享 helper 的语法位置按单元复用，路径仍按各入口的实参求值', () {
        const String other = 'fushi/test/b_test.dart';
        final Map<String, String> files = <String, String>{
          _t: "import 'helpers/h.dart'; void main(){ scan('lib'); }",
          other: "import 'helpers/h.dart'; void main(){ scan('../native/x'); }",
          _h: "import 'dart:io'; void scan(String root){ Directory(root).listSync(); }",
        };
        final Map<String, CompilationUnit?> parsed =
            <String, CompilationUnit?>{};
        List<String?> roots(String entry) => <String?>[
          for (final DirectoryScan scan in repoDirectoryScans(
            entry,
            read: (String p) => files[p],
            isDir: _dirs.contains,
            parsed: parsed,
          ))
            scan.root,
        ];
        expect(roots(_t), <String>['fushi/lib']);
        expect(roots(other), <String>['native/x']);
        expect(roots(_t), <String>['fushi/lib']);
        files[_h] = 'void scan(String root) {}';
        parsed.remove(_h);
        expect(roots(_t), isEmpty);
      });

      // 2026-12-05：非递归列 `native`（子目录 native/x 下没有直接文件），本守卫要求
      // `native/*/*`，tests_for_changes 守卫却因它匹配不到现存文件判成死声明，两边互相矛盾。
      // 现在死声明也按本守卫的探针判（scan_scope_check.dart 的 deadDeclarations）。
      test('本守卫要求写的声明，死声明判定不判它死（子目录下没有直接文件）', () {
        const String src =
            "import 'dart:io'; void main(){ Directory('../native').listSync(); }";
        const String want = 'native/*/*';
        final List<String> problems = _problems(<String, String>{_t: src});
        expect(problems, hasLength(1));
        expect(problems.single, contains('`// tests-for-changes: $want`'));
        final List<String> all = _synthFiles('');
        expect(
          all.any(globToRegExp(want).hasMatch),
          isFalse,
          reason: '语料要的就是「眼下一个文件都匹配不到」的情形',
        );

        final Map<String, String> declared = <String, String>{
          _t: '// tests-for-changes: $want\n$src',
        };
        expect(_problems(declared), isEmpty);
        expect(
          deadDeclarations(
            _t,
            globs: <String>[want],
            scans: () => repoDirectoryScans(
              _t,
              read: (String p) => declared[p],
              isDir: _dirs.contains,
            ),
            repoFiles: all,
            filesUnder: _synthFiles,
          ),
          isEmpty,
        );
        // 与本文件自己的列目录无关的死 glob 照旧判死。
        expect(
          deadDeclarations(
            _t,
            globs: <String>['nowhere/*'],
            scans: () => repoDirectoryScans(
              _t,
              read: (String p) => declared[p],
              isDir: _dirs.contains,
            ),
            repoFiles: all,
            filesUnder: _synthFiles,
          ),
          <String>['nowhere/*'],
        );
      });

      for (final MapEntry<String, _Case> c in _cases.entries) {
        test('追得到：${c.key}', () {
          expect(_roots(c.value.files), c.value.roots);
          // 没声明：红。
          expect(_problems(c.value.files), isNotEmpty, reason: '没声明必须红');
          // 在写出根的文件里补上声明：绿。
          final Set<String> origins = <String>{
            for (final String r in c.value.roots) r.split('@').last,
          };
          final Map<String, String> declared = <String, String>{
            ...c.value.files,
            for (final String o in origins)
              o:
                  '${c.value.declare.map((String g) => '// tests-for-changes: $g\n').join()}'
                  '${c.value.files[o]!}',
          };
          expect(_problems(declared), isEmpty);
        });
      }

      for (final MapEntry<String, Map<String, String>> c
          in _untraceable.entries) {
        test('追不到：${c.key}', () {
          expect(_roots(c.value), <String>['?']);
          final List<String> problems = _problems(c.value);
          expect(problems, hasLength(1));
          expect(problems.single, contains('追不到根'));
          // 登记进账本（处数对得上、写了理由）就绿。
          expect(
            checkScanScopes(
              tests: <String>[_t],
              read: (String p) => c.value[p],
              isDir: _dirs.contains,
              filesUnder: _synthFiles,
              unscoped: const <String, UnscopedListing>{
                _t: (sites: 1, reason: '合成语料'),
              },
              broad: const <String, BroadScope>{},
            ).problems,
            isEmpty,
          );
        });
      }

      test('临时目录来源不算扫描', () {
        expect(
          _roots(<String, String>{
            _t: r"import 'dart:io'; void main() { final Directory tmp = Directory.systemTemp.createTempSync('x'); tmp.listSync(); Directory('${tmp.path}/lib').listSync(); Directory.systemTemp.listSync(); }",
          }),
          isEmpty,
        );
      });

      test('不区分大小写列的，区分大小写的声明盖不住（大写扩展名的文件选不中）', () {
        final Map<String, String> files =
            _cases['git ls-files 不区分大小写的 pathspec']!.files;
        expect(
          _problems(<String, String>{
            _t: '// tests-for-changes: fushi/lib/**/*.dart\n${files[_t]!}',
          }),
          isNotEmpty,
        );
      });

      test('互相调用的递归遍历：只声明前两层红', () {
        final Map<String, String> files = _cases['互相调用的递归遍历按递归算']!.files;
        expect(
          _problems(<String, String>{
            _t:
                '// tests-for-changes: fushi/lib/*\n'
                '// tests-for-changes: fushi/lib/*/*\n${files[_t]!}',
          }),
          isNotEmpty,
        );
      });

      group('package: 引进来的产品代码：按形参摘要算测试实参的根', () {
        const String lib = 'packages/x/lib/x.dart';
        List<String> rootsWith(
          String libSource,
          String testSource, {
          Map<String, String> more = const <String, String>{},
        }) {
          final Map<String, String> files = <String, String>{
            lib: libSource,
            ...more,
            _t: testSource,
          };
          final ListingSummaries sums = listingSummaries(
            <String>[lib, ...more.keys],
            read: (String p) => files[p],
            isDir: _dirs.contains,
          );
          return <String>{
            for (final DirectoryScan s in repoDirectoryScans(
              _t,
              read: (String p) => files[p],
              isDir: _dirs.contains,
              summaries: sums,
            ))
              s.root == null
                  ? '?'
                  : '${s.pattern ?? s.root}${s.recursive ? '(r)' : ''}@${s.origin}',
          }.toList()..sort();
        }

        List<String> problemsWith(
          String libSource,
          String testSource, {
          Map<String, UnscopedListing> unscoped =
              const <String, UnscopedListing>{},
        }) {
          final Map<String, String> files = <String, String>{
            lib: libSource,
            _t: testSource,
          };
          return checkScanScopes(
            tests: <String>[_t],
            read: (String p) => files[p],
            isDir: _dirs.contains,
            filesUnder: _synthFiles,
            unscoped: unscoped,
            broad: const <String, BroadScope>{},
            summaries: listingSummaries(
              <String>[lib],
              read: (String p) => files[p],
              isDir: _dirs.contains,
            ),
          ).problems;
        }

        const String scanTree =
            "import 'dart:io'; void scanTree(String d) { Directory(d).listSync(recursive: true); }";
        const String callsLib =
            "import 'package:x/x.dart'; void main(){ scanTree('lib'); }";

        test('函数形参：测试传仓库路径就是列那个目录', () {
          expect(rootsWith(scanTree, callsLib), <String>['fushi/lib(r)@$_t']);
          expect(problemsWith(scanTree, callsLib), isNotEmpty);
          expect(
            problemsWith(
              scanTree,
              '// tests-for-changes: fushi/lib/**\n$callsLib',
            ),
            isEmpty,
          );
        });

        test('命名形参、构造的 this.x 字段、拼接后缀都代进模板', () {
          expect(
            rootsWith(
              "import 'dart:io'; void scanTree({required String dir}) { Directory(dir).listSync(); }",
              "import 'package:x/x.dart'; void main(){ scanTree(dir: 'lib'); }",
            ),
            <String>['fushi/lib@$_t'],
          );
          expect(
            rootsWith(
              r"import 'dart:io'; class Scanner { Scanner(this.root); final String root; void run() { Directory('$root/src').listSync(); } }",
              "import 'package:x/x.dart'; void main(){ Scanner('lib').run(); }",
            ),
            <String>['fushi/lib/src@$_t'],
          );
        });

        test('产品代码里转交形参（跨文件、拼后缀）沿调用往上推出摘要', () {
          const String b = 'packages/x/lib/b.dart';
          const String scanB =
              "import 'dart:io'; void b(String d) { Directory(d).listSync(recursive: true); }";
          expect(
            rootsWith(
              "import 'b.dart'; void a(String r) => b(r);",
              "import 'package:x/x.dart'; void main(){ a('lib'); }",
              more: <String, String>{b: scanB},
            ),
            <String>['fushi/lib(r)@$_t'],
          );
          // 两层转交、中间拼后缀。
          expect(
            rootsWith(
              r"import 'b.dart'; void a(String r) => mid(r); void mid(String m) => b('$m/src');",
              "import 'package:x/x.dart'; void main(){ a('lib'); }",
              more: <String, String>{b: scanB},
            ),
            <String>['fushi/lib/src(r)@$_t'],
          );
          // 转交时经过算不出的运算：测试传仓库路径记追不到。
          expect(
            rootsWith(
              "import 'b.dart'; void a(String r) => b(r.toUpperCase());",
              "import 'package:x/x.dart'; void main(){ a('lib'); }",
              more: <String, String>{b: scanB},
            ),
            <String>['?'],
          );
          // 转交的不是形参（写死的临时目录）：与测试实参无关。
          expect(
            rootsWith(
              "import 'dart:io'; import 'b.dart'; void a(String r) => b(Directory.systemTemp.path);",
              "import 'package:x/x.dart'; void main(){ a('lib'); }",
              more: <String, String>{b: scanB},
            ),
            isEmpty,
          );
        });

        test('export 指令按语法树认：注释掉的 export 不带出摘要', () {
          const String y = 'packages/x/lib/src/y.dart';
          const String scanY =
              "import 'dart:io'; void scanTree(String d) { Directory(d).listSync(recursive: true); }";
          expect(
            rootsWith(
              "export 'src/y.dart';",
              callsLib,
              more: <String, String>{y: scanY},
            ),
            <String>['fushi/lib(r)@$_t'],
          );
          expect(
            rootsWith(
              "// export 'src/y.dart';",
              callsLib,
              more: <String, String>{y: scanY},
            ),
            isEmpty,
          );
        });

        test('产品代码里的互相递归按递归算', () {
          expect(
            rootsWith(
              "import 'dart:io'; void a(Directory d){ for (final e in d.listSync()) { if (e is Directory) b(e); } } void b(Directory d) => a(d);",
              "import 'dart:io'; import 'package:x/x.dart'; void main(){ a(Directory('lib')); }",
            ),
            <String>['fushi/lib(r)@$_t'],
          );
        });

        test('临时目录、空串、没 import 的同名函数、私有函数都不算', () {
          expect(
            rootsWith(
              scanTree,
              "import 'dart:io'; import 'package:x/x.dart'; void main(){ scanTree(Directory.systemTemp.path); scanTree(''); }",
            ),
            isEmpty,
          );
          expect(
            rootsWith(scanTree, "void main(){ scanTree('lib'); }"),
            isEmpty,
          );
          expect(
            rootsWith(
              "import 'dart:io'; void _scan(String d) { Directory(d).listSync(); } void scanAll() => _scan('/abs');",
              "import 'package:x/x.dart'; void main(){ _scan('lib'); }",
            ),
            isEmpty,
          );
        });

        test('摘要算不出路径：测试传仓库路径就记追不到，登记后绿', () {
          const String lost =
              "import 'dart:io'; void scanTree(String d) { Directory(d.toUpperCase()).listSync(); }";
          expect(rootsWith(lost, callsLib), <String>['?']);
          expect(problemsWith(lost, callsLib).single, contains('追不到根'));
          expect(
            problemsWith(
              lost,
              callsLib,
              unscoped: const <String, UnscopedListing>{
                _t: (sites: 1, reason: '合成语料'),
              },
            ),
            isEmpty,
          );
          // 传的是临时目录：不算。
          expect(
            rootsWith(
              lost,
              "import 'dart:io'; import 'package:x/x.dart'; void main(){ scanTree(Directory.systemTemp.path); }",
            ),
            isEmpty,
          );
        });
      });

      test('不是列目录的 list(…) 不算', () {
        expect(
          _roots(<String, String>{
            _t: 'class M { List<int> list({int? section}) => <int>[]; } void main() { M().list(section: 1); M().list(); }',
          }),
          isEmpty,
        );
        // 直接 await 的 list() 返回 Future，接收者不是目录（Directory.list 返回 Stream）。
        expect(
          _roots(<String, String>{
            _t: 'Future<void> main(dynamic h) async { await h.subscriptions.list(); }',
          }),
          isEmpty,
        );
        expect(
          _roots(<String, String>{
            _t: "import 'dart:io'; Future<void> main() async { await Directory('lib').list().toList(); }",
          }),
          <String>['fushi/lib@$_t'],
        );
      });

      test('覆盖要盖住整个根：只声明子树、只声明一种扩展名都红', () {
        const String src =
            "import 'dart:io'; void main(){ Directory('lib').listSync(recursive: true); }";
        Map<String, String> withDecl(String glob) => <String, String>{
          _t: '// tests-for-changes: $glob\n$src',
        };
        // 根下有 .dart 与 .json，子树 fushi/lib/src 之外还有文件。
        expect(_problems(withDecl('fushi/lib/src/**')), isNotEmpty);
        expect(_problems(withDecl('fushi/lib/**/*.dart')), isNotEmpty);
        expect(
          _problems(withDecl('fushi/lib/*')),
          isNotEmpty,
          reason: '递归扫描要盖住深层',
        );
        expect(_problems(withDecl('fushi/lib/**')), isEmpty);
        expect(_problems(withDecl('fushi/**')), isEmpty);
      });

      test('声明写在别的文件里不算：根写在 helper，声明要在 helper', () {
        const String helper =
            "import 'dart:io'; void libFiles() => Directory('lib').listSync();";
        expect(
          _problems(<String, String>{
            _t: "// tests-for-changes: fushi/lib/**\nimport 'helpers/h.dart'; void main(){ libFiles(); }",
            _h: helper,
          }),
          isNotEmpty,
        );
        expect(
          _problems(<String, String>{
            _t: "import 'helpers/h.dart'; void main(){ libFiles(); }",
            _h:
                '// tests-for-changes: fushi/lib/*\n'
                '// tests-for-changes: fushi/lib/*/*\n$helper',
          }),
          isEmpty,
        );
      });

      test('ignore 豁免只认写出根的文件', () {
        expect(
          _problems(<String, String>{
            _t: "// tests-for-changes-ignore: fushi/lib\nimport 'dart:io'; void main(){ Directory('lib').listSync(); }",
          }),
          isEmpty,
        );
      });

      test('宽泛声明要进账本，账本条目过期也红', () {
        final Map<String, String> files = <String, String>{
          _t: "// tests-for-changes: packages/**\nimport 'dart:io'; void main(){ Directory('../packages').listSync(recursive: true); }",
        };
        expect(
          checkScanScopes(
            tests: <String>[_t],
            read: (String p) => files[p],
            isDir: _dirs.contains,
            filesUnder: _synthFiles,
            unscoped: const <String, UnscopedListing>{},
            broad: const <String, BroadScope>{},
          ).problems.single,
          contains('宽泛'),
        );
        ScanScopeReport run(Map<String, BroadScope> broad) => checkScanScopes(
          tests: <String>[_t],
          read: (String p) => files[p],
          isDir: _dirs.contains,
          filesUnder: _synthFiles,
          unscoped: const <String, UnscopedListing>{},
          broad: broad,
        );
        expect(
          run(<String, BroadScope>{
            _t: (globs: <String>{'packages/**'}, reason: '合成语料'),
          }).problems,
          isEmpty,
        );
        expect(
          run(<String, BroadScope>{
            _t: (globs: <String>{'packages/**', '**'}, reason: '合成语料'),
          }).problems.single,
          contains('已经不在声明里'),
        );
        expect(isBroadScopeGlob('packages/*/lib/**'), isFalse);
        expect(isBroadScopeGlob('fushi/*/**'), isTrue);
        expect(isBroadScopeGlob('**/*.ps1'), isTrue);
        expect(isBroadScopeGlob('*'), isTrue);
        expect(isBroadScopeGlob('*/*'), isTrue);
        expect(isBroadScopeGlob('fushi/*'), isFalse);
        expect(isBroadScopeGlob('packages/*/*'), isFalse);
      });

      test('未追到的账本：处数变了、条目过期都红', () {
        final Map<String, String> files = _untraceable['运行时算出的路径']!;
        List<String> run(Map<String, UnscopedListing> unscoped) =>
            checkScanScopes(
              tests: <String>[_t],
              read: (String p) => files[p],
              isDir: _dirs.contains,
              filesUnder: _synthFiles,
              unscoped: unscoped,
              broad: const <String, BroadScope>{},
            ).problems;
        expect(
          run(<String, UnscopedListing>{_t: (sites: 2, reason: 'x')}).single,
          contains('现在是 1 处'),
        );
        expect(
          run(<String, UnscopedListing>{
            _t: (sites: 1, reason: 'x'),
            'fushi/test/gone_test.dart': (sites: 1, reason: 'x'),
          }).single,
          contains('删掉这条'),
        );
      });

      group('按声明作用域追根（不顺着 import 闭包跨作用域串根）', () {
        const String other = 'fushi/test/helpers/other.dart';

        test('同名局部函数不跨函数、不跨文件串实参（listSync / list / Glob / ls-files）', () {
          // 同文件里两个各自独立的局部 walk，互不串实参。
          final List<DirectoryScan> sameFile = repoDirectoryScans(
            _t,
            read: (String p) => <String, String>{
              _t: '''
import 'dart:io';
void a(String runtime) {
  void walk(Directory d) {
    for (final FileSystemEntity e in d.listSync()) {
      if (e is Directory) walk(e);
    }
  }
  walk(Directory(runtime));
}
void b() {
  void walk(Directory d) {
    for (final FileSystemEntity e in d.listSync()) {
      if (e is Directory) walk(e);
    }
  }
  walk(Directory('.'));
}
''',
            }[p],
            isDir: _dirs.contains,
          );
          final List<DirectoryScan> inA = sameFile
              .where((DirectoryScan s) => s.line < 10)
              .toList();
          final List<DirectoryScan> inB = sameFile
              .where((DirectoryScan s) => s.line >= 10)
              .toList();
          expect(inA.map((DirectoryScan s) => s.root).toList(), <String?>[
            null,
          ]);
          expect(inB.map((DirectoryScan s) => s.root).toList(), <String?>[
            'fushi',
          ]);

          // 跨文件：h 里的局部 walk / glob / ls-files 不吃 other 里同名局部函数的实参。
          final Map<String, String> cross = <String, String>{
            _t: '''
import 'dart:io';
import 'helpers/h.dart';
import 'helpers/other.dart';
void main() { scanRuntime(Platform.environment['X']!); scanApp(); }
''',
            _h: '''
import 'dart:io';
import 'package:glob/glob.dart';
void scanRuntime(String runtime) {
  void walk(Directory d) {
    d.listSync();
    d.list();
  }
  void globRun(String pat) {
    Glob(pat).listSync();
  }
  void gitRun(String wd) {
    Process.runSync('git', <String>['ls-files'], workingDirectory: wd);
  }
  walk(Directory(runtime));
  globRun(runtime);
  gitRun(runtime);
}
''',
            other: '''
import 'dart:io';
void scanApp() {
  void walk(Directory d) {}
  void globRun(String pat) {}
  void gitRun(String wd) {}
  walk(Directory('.'));
  globRun('lib/**.dart');
  gitRun('.');
}
''',
          };
          final List<DirectoryScan> crossScans = repoDirectoryScans(
            _t,
            read: (String p) => cross[p],
            isDir: _dirs.contains,
          );
          final List<DirectoryScan> hCrossScans = crossScans
              .where((DirectoryScan s) => s.file == _h)
              .toList();
          expect(hCrossScans, hasLength(4));
          expect(
            hCrossScans.map((DirectoryScan s) => s.root).toSet(),
            <String?>{null},
          );
        });

        test('库私有函数 / 变量 / 类不跨文件可见，part 文件同库仍可见', () {
          // 两个独立库各自声明私有 _listDirs / _root / _Box：互不串根。
          final Map<String, String> files = <String, String>{
            _t: '''
import 'dart:io';
import 'helpers/h.dart';
List<FileSystemEntity> _listDirs(String p) => <FileSystemEntity>[];
const String _root = '.';
class _Box { _Box(this.dir); final String dir; }
void main() {
  _listDirs('.');
  _Box('.');
  useRuntime(Platform.environment['X']!);
  print(_root);
}
''',
            _h: '''
import 'dart:io';
List<FileSystemEntity> _listDirs(String p) => Directory(p).listSync();
String get _root => Platform.environment['X']!;
class _Box {
  _Box(this.dir);
  final String dir;
  void go() => Directory(dir).listSync();
}
void useRuntime(String x) {
  _listDirs(x);
  Directory(_root).listSync();
  _Box(x).go();
}
''',
          };
          final List<DirectoryScan> scans = repoDirectoryScans(
            _t,
            read: (String p) => files[p],
            isDir: _dirs.contains,
          );
          final List<DirectoryScan> hScans = scans
              .where((DirectoryScan s) => s.file == _h)
              .toList();
          expect(hScans, hasLength(3));
          expect(hScans.map((DirectoryScan s) => s.root).toSet(), <String?>{
            null,
          });

          // part / part of 属于同一个库：私有 helper 照常按调用点实参追根。
          const String partFile = 'fushi/test/a_part.dart';
          expect(
            _roots(<String, String>{
              _t: "import 'dart:io'; part 'a_part.dart'; void main(){ _go('lib'); }",
              partFile:
                  "part of 'a_test.dart'; void _go(String r){ Directory(r).listSync(); }",
            }),
            <String>['fushi/lib@$_t'],
          );
        });

        test('show / hide / as 前缀与未导入的兄弟文件不串公开函数与顶层变量', () {
          // _t 只 import helpers/h.dart show keep；helpers/other.dart 未导入 h，
          // 两者调用 bare scan('.') 或写入同名顶层变量，都不该串进 h.dart。
          final Map<String, String> files = <String, String>{
            _t: '''
import 'helpers/h.dart' show keep;
import 'helpers/other.dart';
void main() { keep(); runOther(); }
''',
            _h: '''
import 'dart:io';
void keep() {}
void scan(String p) { Directory(p).listSync(); }
String root = Platform.environment['X']!;
void scanRoot() { Directory(root).listSync(); }
''',
            other: '''
import 'helpers/h.dart' as hp;
String root = '.';
void scan(String p) {}
void runOther() {
  scan('.');
  root = 'lib';
  hp.keep();
}
''',
          };
          final List<DirectoryScan> scans = repoDirectoryScans(
            _t,
            read: (String p) => files[p],
            isDir: _dirs.contains,
          );
          final List<DirectoryScan> hScans = scans
              .where((DirectoryScan s) => s.file == _h)
              .toList();
          expect(hScans, hasLength(2));
          expect(hScans.map((DirectoryScan s) => s.root).toSet(), <String?>{
            null,
          });

          // 带 as 前缀的调用（函数、构造、静态常量）照常追到 h.dart。
          expect(
            _roots(<String, String>{
              _t: "import 'helpers/h.dart' as hp; void main(){ hp.scan('lib'); hp.Box('../native/x').go(); }",
              _h: '''
import 'dart:io';
void scan(String p){ Directory(p).listSync(); }
class Box {
  Box(this.dir);
  final String dir;
  void go() => Directory(dir).listSync();
}
''',
            }),
            <String>['fushi/lib@$_t', 'native/x@$_t'],
          );

          // import ... hide scan：不把 _t 里的同名调用算成调 h.scan。
          final List<DirectoryScan> hidden = repoDirectoryScans(
            _t,
            read: (String p) => <String, String>{
              _t: "import 'helpers/h.dart' hide scan; void scan(String p) {} void main(){ scan('.'); }",
              _h: "import 'dart:io'; void scan(String p){ Directory(p).listSync(); }",
            }[p],
            isDir: _dirs.contains,
          );
          expect(
            hidden
                .where((DirectoryScan s) => s.file == _h)
                .map((DirectoryScan s) => s.root)
                .toSet(),
            <String?>{null},
          );
        });

        test('对象方法调用不串进顶层函数，类外裸调用不串进实例方法', () {
          final Map<String, String> files = <String, String>{
            _t: '''
import 'helpers/h.dart';
class Other { void scan(String p) {} }
void go(String p) {}
void main() {
  Other().scan('.');
  go('.');
}
''',
            _h: '''
import 'dart:io';
void scan(String p) { Directory(p).listSync(); }
class Worker {
  void go(String p) { Directory(p).listSync(); }
}
''',
          };
          final List<DirectoryScan> scans = repoDirectoryScans(
            _t,
            read: (String p) => files[p],
            isDir: _dirs.contains,
          );
          final List<DirectoryScan> hScans = scans
              .where((DirectoryScan s) => s.file == _h)
              .toList();
          expect(hScans, hasLength(2));
          expect(hScans.map((DirectoryScan s) => s.root).toSet(), <String?>{
            null,
          });
        });

        test('内层遮蔽的局部变量写不污染外层变量，同名局部变量遮蔽 import 前缀', () {
          expect(
            _roots(<String, String>{
              _t: '''
import 'dart:io';
void main() {
  var r = 'lib';
  {
    var r = '.';
    r = '../native/x';
    print(r);
  }
  Directory(r).listSync();
}
''',
            }),
            <String>['fushi/lib@$_t'],
          );

          expect(
            _roots(<String, String>{
              _t: '''
import 'dart:io';
import 'helpers/h.dart' as h;
void main() {
  final Directory h = Directory('lib');
  Directory(h.path).listSync();
}
''',
              _h: "const String path = '.';",
            }),
            <String>['fushi/lib@$_t'],
          );
        });

        test('接收者方法调用不把别处同名函数拼成假递归环', () {
          final Map<String, String> files = <String, String>{
            _t: '''
import 'helpers/h.dart' as h;
void log(String msg) { h.gcStore(); }
void main() { log('x'); }
''',
            _h: '''
import 'dart:io';
class Env {
  Env(this.log);
  final void Function(String) log;
}
void gcStore() {
  final Env env = Env((String _) {});
  Directory('lib').listSync();
  env.log('done');
}
''',
          };
          final List<DirectoryScan> scans = repoDirectoryScans(
            _t,
            read: (String p) => files[p],
            isDir: _dirs.contains,
          );
          expect(scans, hasLength(1));
          expect(scans.single.root, 'fushi/lib');
          expect(scans.single.recursive, isFalse);
        });

        group('经实例接收者绕回来的遍历按递归算', () {
          bool recursive(String source) {
            final List<DirectoryScan> scans = repoDirectoryScans(
              _t,
              read: (String p) => p == _t ? "import 'dart:io';\n$source" : null,
              isDir: _dirs.contains,
            );
            expect(scans, hasLength(1));
            expect(scans.single.root, 'fushi/lib');
            return scans.single.recursive;
          }

          String walker(String body, {String extra = ''}) =>
              '''
class Walker {
  void walk() {
    for (final FileSystemEntity e in Directory('lib').listSync()) {
      $body
    }
  }
}
$extra
void main() { Walker().walk(); }
''';

          const Map<String, (String, String)>
          cyclic = <String, (String, String)>{
            '接收者由函数返回、没有类型标注': (
              'final next = pick(e); next.walk();',
              'Walker pick(FileSystemEntity e) => Walker();',
            ),
            '接收者是 dynamic': ('dynamic next = e; next.walk();', ''),
            '未知接收者先到别的实例方法再绕回来': (
              'final h = pick(e); h.back();',
              'class Hop { void back() { final w = make(); w.walk(); } }\n'
                  'Hop pick(FileSystemEntity e) => Hop(); Walker make() => Walker();',
            ),
            '接收者类型是类型参数': (
              'hop<Walker>(Walker());',
              'void hop<T extends Walker>(T w) { w.walk(); }',
            ),
            '接收者类型是 typedef': (
              'hop(Walker());',
              'typedef W = Walker; void hop(W w) { w.walk(); }',
            ),
            '接收者标注成父类型': (
              'hop(Sub());',
              'abstract class Base { void go(); }\n'
                  'class Sub extends Base { @override void go() { Walker().walk(); } }\n'
                  'void hop(Base b) { b.go(); }',
            ),
            '模板方法调子类覆写': (
              'Sub().run();',
              'abstract class Base { void run() { step(); } void step(); }\n'
                  'class Sub extends Base { @override void step() { Walker().walk(); } }',
            ),
            '实例方法当 tear-off 交出去': (
              'final next = pick(e); <int>[1].forEach(next.each);',
              'class Hop { void each(int i) { Walker().walk(); } }\n'
                  'Hop pick(FileSystemEntity e) => Hop();',
            ),
            'extension 里经 this 调被扩展类型': (
              '<int>[1].forEach(each);',
              'extension on Walker { void each(int i) { this.walk(); } }',
            ),
            'this.方法 当 tear-off 交出去': (
              '<int>[1].forEach(this.each);',
              'extension on Walker { void each(int i) { walk(); } }',
            ),
          };
          for (final MapEntry<String, (String, String)> c in cyclic.entries) {
            test(c.key, () {
              expect(recursive(walker(c.value.$1, extra: c.value.$2)), isTrue);
            });
          }

          test('接收者类型已知且不兼容时不算绕回来', () {
            expect(
              recursive(
                walker(
                  'final Other o = make(); o.walk();',
                  extra:
                      'class Other { void walk() {} } Other make() => Other();',
                ),
              ),
              isFalse,
            );
          });
        });

        test('同一个根经两条路追到：声明记在写出它的文件，不随调用点先后变', () {
          // 一处写全了 'lib'，另一处是 '<运行时路径>/fushi/lib'：后者没有出处。
          const List<String> calls = <String>[
            "scan('lib');",
            r"scan('${Platform.environment['X']}/fushi/lib');",
          ];
          for (final List<String> order in <List<String>>[
            calls,
            calls.reversed.toList(),
          ]) {
            final Map<String, String> files = <String, String>{
              _t:
                  "import 'dart:io'; import 'helpers/h.dart';\n"
                  'void main() { ${order.join(' ')} }',
              _h:
                  "import 'dart:io';\n"
                  'void scan(String p) { Directory(p).listSync(); }',
            };
            final List<DirectoryScan> scans = repoDirectoryScans(
              _t,
              read: (String p) => files[p],
              isDir: _dirs.contains,
            );
            expect(scans.single.root, 'fushi/lib');
            expect(scans.single.origin, _t);
          }
        });

        group('模式声明的同名局部变量遮蔽外层声明', () {
          List<String?> rootsOf(String body) => <String?>[
            for (final DirectoryScan s in repoDirectoryScans(
              _t,
              read: (String p) => p == _t
                  ? "import 'dart:io';\nconst String root = 'lib';\n"
                        '(String, int) f() => (Platform.environment["X"]!, 1);\n'
                        'void main() { $body }'
                  : null,
              isDir: _dirs.contains,
            ))
              s.root,
          ];

          const Map<String, String> shadowed = <String, String>{
            '解构声明': 'final (root, x) = f(); Directory(root).listSync();',
            'if-case':
                'if (f() case (final root, _)) Directory(root).listSync();',
            'if-case 的 when':
                'if (f() case (final root, _) '
                'when Directory(root).listSync().isEmpty) {}',
            'if-case 集合元素':
                'print([if (f() case (final root, _)) '
                'Directory(root).listSync()]);',
            'switch 语句分支':
                'switch (f()) { case (final root, _): '
                'Directory(root).listSync(); }',
            'switch 表达式分支':
                'print(switch (f()) { (final root, _) => '
                'Directory(root).listSync() });',
            'for-in 解构':
                'for (final (root, x) in [f()]) '
                '{ Directory(root).listSync(); }',
            '集合 for-in 解构':
                'print([for (final (root, x) in [f()]) '
                'Directory(root).listSync()]);',
            'C 式 for 解构':
                'for (var (root, i) = f(); i < 2; i++) '
                '{ Directory(root).listSync(); }',
            '对象模式':
                'if (Platform.environment case Map(length: final root)) '
                "Directory('\$root').listSync();",
            '解构赋值改写已有变量':
                "String root = 'lib'; int x; (root, x) = f(); "
                'Directory(root).listSync();',
            'for-in 改写已有变量':
                "String root = 'lib'; "
                'for (root in <String>[f().\$1]) { Directory(root).listSync(); }',
          };
          for (final MapEntry<String, String> c in shadowed.entries) {
            test('${c.key}：记追不到', () {
              expect(rootsOf(c.value), <String?>[null]);
            });
          }

          test('模式变量作用域之外仍取外层声明', () {
            expect(
              rootsOf(
                'if (f() case (final root, _)) { print(root); } '
                'else { Directory(root).listSync(); } '
                'Directory(root).listSync();',
              ),
              <String?>['fushi/lib', 'fushi/lib'],
            );
          });
        });
      });
    });
  }

  // 下面两条全仓检查共用一份：读过的源码、语法树、经 `package:` 引到的产品代码只算一次。
  final _RepoScan repo = _RepoScan(RepoFs(locateRepoRoot(Directory.current)));

  if (part == ScanScopePart.suites) {
    group('按声明作用域追根（真仓回归）', () {
      test(
        'patched_pub.dart 与其它文件里的局部 walk / 私有 _listDirs / _listFiles 共处闭包时不误报 fushi/*',
        () {
          const String syntheticTest =
              'fushi/test/tools/_scope_repro_test.dart';
          const String sibling = 'fushi/test/tools/_scope_repro_sibling.dart';
          final Map<String, String> overlay = <String, String>{
            syntheticTest: '''
import '../../tool/patched_pub.dart' show deleteTree;
import '_scope_repro_sibling.dart';
void main() {
  deleteTree;
  siblingRun();
}
''',
            sibling: '''
import 'dart:io';
List<Directory> _listDirs(String p) => <Directory>[];
List<File> _listFiles(String p) => <File>[];
class _Other { List<String> relativeFiles(Directory d) => <String>[]; }
void siblingRun() {
  void walk(Directory dir, String prefix) {}
  walk(Directory('.'), '');
  walk(Directory.current, '');
  _listDirs('.');
  _listFiles('.');
  _Other().relativeFiles(Directory('.'));
}
''',
          };
          String? read(String p) => overlay[p] ?? repo.read(p);
          final List<DirectoryScan> scans = repoDirectoryScans(
            syntheticTest,
            read: read,
            isDir: repo.isDir,
          );
          final List<DirectoryScan> patchedScans = scans
              .where(
                (DirectoryScan s) => s.file == 'fushi/tool/patched_pub.dart',
              )
              .toList();
          expect(patchedScans, isNotEmpty);
          final List<DirectoryScan> misattributed = patchedScans
              .where(
                (DirectoryScan s) =>
                    s.root == 'fushi' ||
                    (s.root?.startsWith('fushi/') ?? false),
              )
              .toList();
          expect(
            misattributed,
            isEmpty,
            reason:
                'patched_pub.dart 不该把其它文件里的局部 walk / 私有 _listDirs / _listFiles / '
                '对象方法实参串成 fushi/*：$misattributed',
          );
          final ScanScopeReport report = checkScanScopes(
            tests: <String>[syntheticTest],
            read: read,
            isDir: repo.isDir,
            filesUnder: gitFilesUnder(repo.root),
            unscoped: <String, UnscopedListing>{
              'fushi/tool/patched_pub.dart':
                  kUnscopedListings['fushi/tool/patched_pub.dart']!,
            },
            broad: const <String, BroadScope>{},
          );
          expect(report.problems, isEmpty);
        },
      );

      test('patched_pub.dart 与 tool/bug.dart 共处闭包时追出的根与各自单独引入时相同', () {
        const String bug = "import '../../../tool/bug.dart' as bug;";
        const String patched =
            "import '../../tool/patched_pub.dart' show deleteTree;";
        const String useBug = 'bug.walkFallback;';
        const String usePatched = 'deleteTree;';
        Set<DirectoryScan> scansOf(String imports, String body) {
          const String path = 'fushi/test/tools/_bug_patched_repro_test.dart';
          return repoDirectoryScans(
            path,
            read: (String p) =>
                p == path ? '$imports\nvoid main() { $body }\n' : repo.read(p),
            isDir: repo.isDir,
          ).toSet();
        }

        final Set<DirectoryScan> bugAlone = scansOf(bug, useBug);
        final Set<DirectoryScan> patchedAlone = scansOf(patched, usePatched);
        expect(
          bugAlone.where((DirectoryScan s) => s.file == 'tool/bug.dart'),
          isNotEmpty,
        );
        expect(
          patchedAlone.where(
            (DirectoryScan s) => s.file == 'fushi/tool/patched_pub.dart',
          ),
          isNotEmpty,
        );
        expect(
          scansOf('$bug\n$patched', '$useBug $usePatched'),
          bugAlone.union(patchedAlone),
        );
      });

      test('disk_room_test.dart 中 patched_pub.dart gcStore 的非递归列目录不误判成递归', () {
        final List<DirectoryScan> scans = repoDirectoryScans(
          'fushi/test/tools/disk_room_test.dart',
          read: repo.read,
          isDir: repo.isDir,
        );
        // 按源码内容定位那一行，不写死行号：前面增删代码不影响本条。
        final List<String> source = repo
            .read('fushi/tool/patched_pub.dart')!
            .split('\n');
        final int gcLine =
            source.indexWhere((String l) => l.contains('links.listSync(')) + 1;
        expect(gcLine, isPositive);
        expect(
          source.where((String l) => l.contains('links.listSync(')),
          hasLength(1),
          reason: 'gcStore 里列链接目录的只有这一处，多了就分不清查的是哪处',
        );
        final List<DirectoryScan> gcLinks = scans
            .where(
              (DirectoryScan s) =>
                  s.file == 'fushi/tool/patched_pub.dart' &&
                  !s.filesOnly &&
                  s.root == null &&
                  s.line == gcLine,
            )
            .toList();
        expect(gcLinks, hasLength(1));
        expect(
          gcLinks.single.recursive,
          isFalse,
          reason: 'patched_pub.dart gcStore 里的 links.listSync 不是递归遍历',
        );
      });

      test('tests_for_changes_guard_test.dart 里两个局部 walk 不互相串根', () {
        final List<DirectoryScan> scans = repoDirectoryScans(
          'fushi/test/tools/tests_for_changes_guard_test.dart',
          read: repo.read,
          isDir: repo.isDir,
        );
        final List<DirectoryScan> own = scans
            .where(
              (DirectoryScan s) =>
                  s.file ==
                  'fushi/test/tools/tests_for_changes_guard_test.dart',
            )
            .toList();
        final int firstWalkLine = own
            .map((DirectoryScan s) => s.line)
            .reduce((int a, int b) => a < b ? a : b);
        final Set<String?> firstWalkRoots = <String?>{
          for (final DirectoryScan s in own)
            if (s.line == firstWalkLine) s.root,
        };
        expect(
          firstWalkRoots,
          <String?>{'fushi/test'},
          reason:
              'naiveTestFiles 里的 walk 只列 Directory(\'test\')，不该串进下方 walk(fs.root)',
        );
      });
    });

    test('列仓库目录的测试都声明了扫描面（选测器按声明选中它们）', () {
      // 测试经 `package:` 引到的产品代码：列目录函数的形参摘要（测试传仓库路径进去也算扫描）。
      final ListingSummaries summaries = listingSummaries(
        repo.libs,
        read: repo.read,
        isDir: repo.isDir,
        parsed: repo.parsed,
      );
      expect(
        summaries.length,
        greaterThan(100),
        reason: '产品代码里形参决定根的列目录实测三百多处，塌了是摘要坏了',
      );
      final ScanScopeReport report = checkScanScopes(
        tests: repo.tests,
        read: repo.read,
        isDir: repo.isDir,
        filesUnder: gitFilesUnder(repo.root),
        unscoped: kUnscopedListings,
        broad: kBroadScopeGlobs,
        summaries: summaries,
        parsed: repo.parsed,
        sharedCorpus: 'fushi/test/helpers/source_corpus.dart',
        treeListings: kWholeTreeListings,
      );
      expect(report.scanned, greaterThan(3000), reason: '测试文件枚举塌了');
      expectScanScale(
        report.corpusUsers,
        what: '经共享语料扫整棵源码树的测试',
        atLeast: 240,
        measured: 305,
      );
      expect(
        report.scanning,
        greaterThan(500),
        reason: '列目录的测试实测 700 上下，塌到这么少是判据坏了，下面的检查会假绿',
      );
      expect(
        report.problems,
        isEmpty,
        reason:
            '列了仓库目录却没被声明覆盖整个根的，改动落在那棵树里时选测选不中它们，红会直接进 '
            'develop（2026-12-02 regex_declaration_body_guard_test 就是这样）。声明写在写出根的'
            '那个文件里（helper 里写一行，所有用它的测试都带上）。',
      );
    });
  }

  if (part == ScanScopePart.packages) {
    test('package: 引进来的本仓库产品代码里没有追得到仓库目录的列目录', () {
      // 判据只沿相对 import 收程序：测试经 `package:fushi/…`、`package:<包>/…` 引进来的代码里
      // 要是列了仓库目录（`Directory('lib')` 这种），上面那条看不见。这里把测试可传递引到的
      // 产品代码逐个求一遍：追得到仓库根的一处都不许有（产品代码列的是运行时目录，追不到根的
      // 不算）。真出现了，就把那段扫描挪进 test/ 下的 helper（相对 import，判据看得见）。
      final Set<String> libs = repo.libs;
      expect(libs.length, greaterThan(3000), reason: '引到的产品代码枚举塌了');
      final List<String> traced = <String>[
        for (final String lib in libs.toList()..sort())
          for (final DirectoryScan s in repoDirectoryScans(
            lib,
            read: repo.read,
            isDir: repo.isDir,
            parsed: repo.parsed,
          ))
            if (s.root != null) '${s.file}:${s.line} 列了 ${s.pattern ?? s.root}',
      ];
      expect(traced, isEmpty);
    });
  }
}

/// 全仓检查共用的一份仓库视图：源码读一次、语法树解析一次、经 `package:` 引到的产品代码
/// 只枚举一次（都按需在第一次用到时才算）。
final class _RepoScan {
  _RepoScan(this.fs) : root = fs.root.path.replaceAll(r'\', '/');

  final RepoFs fs;
  final String root;
  final Map<String, String?> _sources = <String, String?>{};
  final Map<String, CompilationUnit?> parsed = <String, CompilationUnit?>{};
  late final RepoDirProbe _probe = diskDirProbe(root);
  late final RepoSourceReader _disk = diskReader(root);

  String? read(String path) => _sources.putIfAbsent(path, () => _disk(path));

  bool isDir(String path) =>
      _probe(path) && !path.split('/').any(kNonSourceDirs.contains);

  late final List<String> tests = listAppTestFiles(fs);
  late final Set<String> libs = packageReachableLibs(
    tests,
    read,
    parsed: parsed,
  );
}
