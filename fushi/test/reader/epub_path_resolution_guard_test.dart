// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/epub/**
// tests-for-changes: packages/fushi_engine/lib/media/manga/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/field_declaration_scan.dart';
import '../helpers/path_discrimination_scan.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// 架构守卫（G5 `OpenedEpubBook`，审查项 epub-model-logic-in-page）：书内 href → 解压根
/// 下真实路径的越界解析只有一份实现，`EpubExtractRoot.resolve`
/// （packages/fushi_engine/lib/epub/epub_extract_root.dart）；别的「路径在不在某个根下」
/// 「不可信相对路径会不会越出去」只有一份实现，`PathContainment` / `hasParentSegment` /
/// `isRootedPath` / `PathContainment.untrustedTarget` / `slashPathUnder`
/// （packages/fushi_engine/lib/storage/path_containment.dart）。
///
/// 收编前这条规则手写了 6 处（阅读器资源服务、章节预取、预热配额、图片查看器、合集卷、
/// 解析器），每处各自记「校验用 canonicalize、真实路径用 normalize」（BUG-1218），漏一处
/// 就是大小写敏感平台整本 404 或 `../` 越界读文件；LRU 缓存键也因为两边算法不同而永不
/// 命中（BUG-270）。现在解析结果是 extension type `EpubResolvedPath`，缓存 / 反查表 / 资源
/// 服务只收它。
///
/// 判据是**结构性**的（PR #4786 集成方拍板）：受守卫的文件里，路径包含 / 前缀判别的
/// **原语本身**（[pathDiscriminations]：`startsWith` / `indexOf` / `lastIndexOf` /
/// `matchAsPrefix`、`isWithin` / `relative`、变长前缀截取、`..` 段字面量、动态正则，调用与
/// tear-off 都算）一律不许出现，**不看值从哪来**；包含判定只能调上面那份单一实现。确实
/// 要用这些原语做别的事（本地 HTTP 路由、列表下标、文本检索、键前缀、对已知在根下的文件
/// 取相对键…）的，按「文件 + 声明 + 逐处的原语形状 + 理由」进 [registry]，逐处对账：
/// 已登记的声明里多写一处同种原语同样判红（[reconcileRegistry]）。此前几轮按「哪些值
/// 是根」沿数据流认前缀比较，每轮都有新绕法（取反、`.path`、形参、闭包、tear-off…），
/// 那一套已整体删掉，不留双轨。
///
/// 受守卫范围也不只靠手列目录：除了书 / 漫画阅读与解析模块，`fushi/lib` 与
/// `packages/*/lib` 下凡是摸到书的解压树的文件（[touchesBookTree]：代码里出现
/// `extractDir` / `OEBPS` / `EpubBook` / `MangaStorage`）都进范围——书内 href 解析写到
/// 别的目录里同样扫得到。
void main() {
  /// 书 / 漫画阅读与解析模块（相对 fushi/），整片受守卫。
  const List<String> moduleRoots = <String>[
    '../packages/fushi_engine/lib/epub',
    'lib/src/epub',
    'lib/src/reader',
    'lib/src/pages/implementations/reader_fushi',
    'lib/src/pages/implementations/reader_fushi_page.dart',
    'lib/src/pages/implementations/illustrations_viewer_page.dart',
    // 漫画页图解析（BUG-1221 同一条规则）：`MangaStorage.pageFileCandidate` 也只经
    // `EpubExtractRoot.resolve`，阅读器拦截器的 403 判别与 Mihon 本地页源都复用它。
    '../packages/fushi_engine/lib/media/manga',
    'lib/src/media/manga/reader',
    'lib/src/media/manga/reader/manga_page_provider.dart',
  ];

  List<File> dartFiles(String root) {
    final FileSystemEntityType type = FileSystemEntity.typeSync(root);
    expect(type, isNot(FileSystemEntityType.notFound), reason: '$root 不存在');
    if (type == FileSystemEntityType.file) return <File>[File(root)];
    return Directory(root)
        .listSync(recursive: true)
        .whereType<File>()
        .where((File f) => f.path.endsWith('.dart'))
        .toList();
  }

  String key(String path) => p.posix.joinAll(p.split(p.normalize(path)));

  /// [source] 里路径判别原语的「声明 → 原语集合」。
  Map<String, Set<String>> opsByDeclaration(String source) {
    final Map<String, Set<String>> out = <String, Set<String>>{};
    for (final PathDiscrimination hit in pathDiscriminations(source)) {
      (out[hit.declaration] ??= <String>{}).add(hit.op);
    }
    return out;
  }

  Set<String> ops(String source) => <String>{
    for (final PathDiscrimination hit in pathDiscriminations(source)) hit.op,
  };

  test('路径判别原语不论值从哪来一律命中（变异自测：前几轮复审列出的全部写法）', () {
    // 每条变异：期望命中的原语集合。值来自 canonicalize / 形参 / 字段 / getter / 闭包 /
    // 别的文件的常量都一样——判据不追值。
    const Map<String, Set<String>> mutants = <String, Set<String>>{
      // isWithin：内联 / 分步 / 裸调 / tear-off。
      '''
String? resolveA(String dir, String href) {
  final String root = p.canonicalize(dir);
  final String cand = p.canonicalize(p.join(dir, href));
  if (!p.isWithin(root, cand)) return null;
  return p.normalize(p.join(dir, href));
}
''': <String>{
        'isWithin',
      },
      'bool f(String a, String b) => isWithin(a, b);': <String>{'isWithin'},
      'bool f(List<String> rs, String c) => rs.any((String r) => p.isWithin(r, c));':
          <String>{'isWithin'},
      'Iterable<String> f(String r, List<String> cs) => cs.where(p.equals) ;':
          <String>{},
      'bool Function(String, String) f() => p.isWithin;': <String>{'isWithin'},
      'bool Function(String, String) f() => isWithin;': <String>{'isWithin'},
      // 相对化后查 `..`（startsWith / split 后 contains / 首段比较 / 带分隔符）。
      '''
String? resolveC(String dir, String cand) {
  if (p.relative(cand, from: dir).startsWith('..')) return null;
  return cand;
}
''': <String>{
        'relative',
        'startsWith',
        '..',
      },
      '''
bool out(String a, String b) => p.split(p.relative(b, from: a)).contains('..');
''': <String>{
        'relative',
        'contains',
        '..',
      },
      '''
bool out(String a, String b) {
  final String r = ctx.relative(b, from: a);
  return r.split('/').first == '..';
}
''': <String>{
        'relative',
        '..',
      },
      r'''
bool out(String a, String b) =>
    p.relative(b, from: a).startsWith('..${p.separator}');
''': <String>{
        'relative',
        'startsWith',
        '..',
      },
      // 前缀比较：根 + 分隔符（插值 / 拼接 / 相邻 / Platform.pathSeparator / 别的文件常量）。
      r'''
bool a(String root, String c) => c.startsWith('$root${p.separator}');
bool b(String bookPath, String c) => c.startsWith('$bookPath/');
bool d(String root, String c) => c.startsWith(root + '/');
bool e(String bookPath, String c) =>
    c.startsWith('$bookPath${Platform.pathSeparator}');
bool f(String bookPath, String c) => c.startsWith(bookPath + kSep);
bool g(String bookPath, String c) => c.startsWith('$bookPath' '/');
''': <String>{
        'startsWith',
      },
      // 不带分隔符 / 分步 / 前缀变量 / 改写 / 字段 / getter / 级联 / 记录解构。
      '''
bool a(String x, String y) {
  final String ra = p.canonicalize(x);
  final String rb = p.canonicalize(y);
  return rb.startsWith(ra);
}
bool b(String x, String c) {
  var r = x;
  r += '/';
  return c.startsWith(r);
}
bool d(String x, String c) {
  final (ra, _) = (p.canonicalize(x), 0);
  return c.startsWith(ra);
}
void e(String x, String c) {
  c..startsWith(p.canonicalize(x));
}
class A {
  A(this.d);
  final String d;
  String get _canon => p.canonicalize(d);
  bool inside(String c) => c.startsWith(_canon) || c.startsWith(this._canon);
}
''': <String>{
        'startsWith',
      },
      // dart:io 的根：absolute getter、resolveSymbolicLinks(Sync)、systemTemp、
      // path_provider、dirname(根)、`.path`。
      '''
bool a(String x, String c) => c.startsWith(Directory(x).absolute.path);
bool b(String x, String c) =>
    c.startsWith(Directory(x).resolveSymbolicLinksSync());
Future<bool> d(String x, String c) async =>
    c.startsWith(await File(x).resolveSymbolicLinks());
bool e(String x, String c) => c.startsWith(p.dirname(p.canonicalize(x)));
bool f(String c) => c.startsWith(Directory.systemTemp.path);
Future<bool> g(String c) async =>
    c.startsWith((await getApplicationSupportDirectory()).path);
bool h(Directory d, String c) => c.startsWith(d.path);
bool i(Host host, String c) => c.startsWith(host.documents.path);
''': <String>{
        'startsWith',
      },
      // 本文件函数 / 方法返回值、对象成员、恒等包装、闭包。
      '''
String canon(String d) => p.canonicalize(d);
String id(String s) => s;
bool a(String x, String c) => c.startsWith(canon(x));
bool b(A a, String c) => c.startsWith(a.canon);
bool d(String x, String c) => c.startsWith(id(p.canonicalize(x)));
bool e(String x, String c) {
  final String Function() canon = () => p.canonicalize(x);
  return c.startsWith(canon());
}
''': <String>{
        'startsWith',
      },
      // tear-off：`cs.any(root.startsWith)`。
      'bool a(String x, List<String> cs) => cs.any(p.canonicalize(x).startsWith);':
          <String>{'startsWith'},
      'bool a(String x, String c) => (c.startsWith)(x);': <String>{
        'startsWith',
      },
      // StringBuffer 拼前缀（级联与分步）。
      '''
bool a(String bookPath, String c) =>
    c.startsWith((StringBuffer()..write(bookPath)..write('/')).toString());
''': <String>{
        'startsWith',
      },
      // indexOf / lastIndexOf：`== 0`、`!= 0`、`0 != …`、`lastIndexOf(…, 0)`、先存变量。
      r'''
bool a(String root, String c) => c.indexOf(root) == 0;
bool b(String root, String c) {
  if (c.indexOf(root) != 0) return false;
  return 0 != c.indexOf('$root/');
}
bool d(String x, String c) => c.lastIndexOf(p.canonicalize(x), 0) == 0;
bool e(String root, String c) {
  final int at = c.indexOf(root);
  return at == 0;
}
''': <String>{
        'indexOf',
        'lastIndexOf',
      },
      // substring 比前缀（直接比 / 先存变量）。
      '''
bool a(String r, String c) => c.substring(0, r.length) == r;
bool b(String r, String c) {
  final int n = r.length;
  final String head = c.substring(0, n);
  return head == r;
}
''': <String>{
        'substring',
      },
      // 硬编码绝对路径前缀：接收者是不是根都算。
      r'''
bool a(String x) => p.canonicalize(x).startsWith('/data/books/');
bool b(String c) => c.startsWith('/data/books/');
bool d(String c) => c.startsWith(r'C:\books');
bool e(String c) => c.indexOf('/data/') == 0;
''': <String>{
        'startsWith',
        'indexOf',
      },
      // 非路径的「值 + `/`」前缀（MIME / URL scheme）：同样是原语，要用就登记。
      r'''
bool a(String m, String type) => m.startsWith(type + '/');
bool b(String u, String scheme) => u.startsWith('$scheme/');
''': <String>{
        'startsWith',
      },
      // 正则：动态模式、锚在绝对路径上的字面量、matchAsPrefix。
      r'''
bool a(String root, String c) => RegExp('^${RegExp.escape(root)}').hasMatch(c);
bool b(String c) => RegExp(r'^/data/').hasMatch(c);
bool d(String c) => new RegExp(r'^C:\\books').hasMatch(c);
bool e(Pattern root, String c) => root.matchAsPrefix(c) != null;
''': <String>{
        'RegExp',
        'matchAsPrefix',
      },
      // `..` 段：拒 `..` 的 key 归一、split 后 any、单段名查 `..`。
      r'''
String? fold(String s) => s == '..' || s.startsWith('../') ? null : s;
bool b(String s) => s.split('/').any((String x) => x == '..');
bool d(String s, String sep) => s.contains('..$sep');
''': <String>{
        '..',
        'startsWith',
        'contains',
      },
      // 相邻拼接 / 插值串末尾的 `..` 段。
      r'''
const String a = '.' '.';
String b(String sep) => '${sep}..';
String d(String sep) => 'x' '$sep..';
''': <String>{
        '..',
      },
      // contains / split / replaceFirst：首实参按语法就是字符串（插值 / 拼接 / 相邻）。
      r'''
bool a(String root, String c) => c.contains('$root/');
bool b(String root, String c) => c.split('$root/').first.isEmpty;
bool d(String root, String c) => c.contains(root + '/');
bool e(String root, String c) => c.contains('$root' '/');
''': <String>{
        'contains',
        'split',
      },
      // replaceFirst / replaceAll 只有字符串有，实参是标识符也算。
      r'''
bool a(String root, String c) => c.replaceFirst(root, '') != c;
bool b(String root, String c) => c.replaceAll(root, '') != c;
''': <String>{
        'replaceFirst',
        'replaceAll',
      },
      // 正则：转义斜杠、分组前缀、命名分组、`RegExp.new` 构造写法。
      r'''
bool a(String c) => RegExp(r'^\/data\/').hasMatch(c);
bool b(String c) => RegExp(r'^(?:/data/)').hasMatch(c);
bool d(String c) => RegExp(r'^((?<r>/data/))').hasMatch(c);
bool e(String root, String c) => RegExp.new('^$root').hasMatch(c);
bool f(String c) => RegExp.new(r'^/data/').hasMatch(c);
''': <String>{
        'RegExp',
      },
    };
    for (final MapEntry<String, Set<String>> m in mutants.entries) {
      expect(ops(m.key), m.value, reason: m.key);
    }
    // 每个写法都单独记一处（一行多处不合并）。
    expect(
      pathDiscriminations(r'''
bool a(String bookPath, String c) =>
    c.startsWith('$bookPath/') || c.indexOf(bookPath) == 0;
'''),
      hasLength(2),
    );
  });

  test('惰性实参、单一实现的调用与注释不算（对照）', () {
    const String inert = r'''
// 不要手写 p.isWithin(root, cand) 或 c.startsWith('$root/')，走 PathContainment。
/// 见 [String.startsWith]、[p.isWithin]、[p.relative]。
import '../x.dart';
bool a(String href) => href.startsWith('data:') || href.startsWith('image/');
bool b(String s) => s.startsWith('/') || s.startsWith(r'\');
bool d(Uint8List bytes) => bytes.startsWith(<int>[0xFF, 0xD8]);
String e(String name) => name.substring(0, name.length - 4);
int f(String path) => path.lastIndexOf('/') + path.indexOf('.');
List<String> g(String s) => s.split(RegExp(r'[\\/]+'));
bool h(String root, String c) =>
    PathContainment.local(root).contains(c) && !hasParentSegment(c);
String? i(String dir, String name) => slashPathUnder(dir, name);
String j(String s) => s.substring(0, 3);
bool k(String s) => s == '.';
String? l(String root, String rel) =>
    PathContainment.local(root).untrustedTarget(rel);
bool n(Set<String> set, String x, List<String> ids, int k) =>
    set.contains(x) || ids.contains('font_1') || set.contains(k.toString());
bool o(String c, String path) =>
    c.contains('/') || c.contains('.') || p.split(path).isEmpty;
List<String> q(String c) => c.split('/') + c.split(r'\');
bool t(String c) => RegExp(r'^(?:data)').hasMatch(c) || c == '...';
String u(String c) => c.replaceAll(r'\', '/').replaceFirst('a.b', '');
void m(String a, String b) {
  final String relative = a;
  print(relative);
  print(<String, String>{'relative': b});
}
''';
    expect(pathDiscriminations(inert), isEmpty);
    // 正则锚点判据单独对照：不锚 / 锚在相对段上的不算。
    for (final String pattern in <String>[
      r'^data/',
      r'^(?:data)/',
      r'[/\\]+',
      r'^\.\./',
      r'/epub/',
    ]) {
      expect(isAnchoredAbsolutePattern(pattern), isFalse, reason: pattern);
    }
    for (final String pattern in <String>[
      r'^/data/',
      r'^\/data\/',
      r'^(?:/data/)',
      r'^((?<r>/data/))',
      r'^\\server',
      r'^C:',
      r'^[A-Za-z]:',
    ]) {
      expect(isAnchoredAbsolutePattern(pattern), isTrue, reason: pattern);
    }
  });

  test('命中记到最内层具名成员上（登记表的键）', () {
    final Map<String, Set<String>> byDecl = opsByDeclaration(r'''
String? fold(String s) => s == '..' ? null : s;
final RegExp topPattern = RegExp(kDynamic);
class A {
  A(String r) : _ok = r.startsWith(kRoot);
  A.named(String r) : _ok = r.indexOf(kRoot) == 0;
  final bool _ok;
  bool get g => _x.startsWith(kRoot);
  bool m(String c) {
    bool local(String x) => p.isWithin(kRoot, x);
    return <String>[c].any((String x) => local(x));
  }
}
mixin M {
  bool m(String c) => p.relative(c, from: kRoot).isEmpty;
}
extension E on String {
  bool under(String r) => startsWith(r);
}
enum K {
  a;
  bool m(String c) => c.lastIndexOf(kRoot) == 0;
}
''');
    expect(byDecl, <String, Set<String>>{
      'fold': <String>{'..'},
      'topPattern': <String>{'RegExp'},
      'A.new': <String>{'startsWith'},
      'A.named': <String>{'indexOf'},
      'A.g': <String>{'startsWith'},
      'A.m': <String>{'isWithin'},
      'M.m': <String>{'relative'},
      'E.under': <String>{'startsWith'},
      'K.m': <String>{'lastIndexOf'},
    });
  });

  test('派生范围认得摸到书解压树的文件（变异自测）', () {
    expect(
      touchesBookTree('File? f(String extractDir, String n) => null;'),
      isTrue,
    );
    expect(touchesBookTree("final String d = p.join(root, 'OEBPS');"), isTrue);
    expect(touchesBookTree('void g(EpubBook book) {}'), isTrue);
    expect(touchesBookTree('void h(String root) {}'), isFalse);
    // 只在注释里提到不算。
    expect(touchesBookTree('// extractDir\nvoid h(String root) {}'), isFalse);
  });

  test('包含判定的单一实现在 path_containment.dart', () {
    final String helper = File(
      '../packages/fushi_engine/lib/storage/path_containment.dart',
    ).readAsStringSync();
    for (final String declaration in <String>[
      'final class PathContainment',
      'bool hasParentSegment(String relative)',
      'bool isRootedPath(String path)',
      'String? untrustedTarget(String relative)',
      'String? slashPathUnder(String dir, String path)',
    ]) {
      expect(helper, contains(declaration));
    }
    final String extractRoot = File(
      '../packages/fushi_engine/lib/epub/epub_extract_root.dart',
    ).readAsStringSync();
    expect(extractRoot, contains('PathContainment.local(directory)'));
  });

  test('书 / 漫画模块与摸到书解压树的文件只经单一实现判包含，别的原语用途逐条登记', () {
    final Map<String, String> guarded = <String, String>{
      for (final String root in moduleRoots)
        for (final File f in dartFiles(root)) key(f.path): f.readAsStringSync(),
    };
    // 按 touchesBookTree 派生范围：app 本体 + 每个包的 lib（共享语料，生成文件不收）。
    for (final SourceFile f in productDartSources()) {
      final String rel = key(f.path);
      if (guarded.containsKey(rel)) continue;
      final String source = f.text;
      if (touchesBookTree(source)) guarded[rel] = source;
    }
    // 派生范围确实把模块外摸到解压树的文件带进来了（网文插图落盘、备份恢复…）。
    expect(
      guarded.keys,
      containsAll(<String>[
        'lib/src/media/novel/online_book/lnreader_missing_images.dart',
        'lib/src/sync/backup_service/restore.part.dart',
      ]),
    );
    final Map<String, Map<String, _Use>> table = <String, Map<String, _Use>>{
      for (final MapEntry<String, Map<String, _Use>> e in registry.entries)
        key(e.key): e.value,
    };
    final (:List<String> offenders, :List<String> dead) = reconcileRegistry(
      guarded,
      table,
    );
    expect(
      offenders,
      isEmpty,
      reason:
          '路径包含判定一律调 PathContainment（含 untrustedTarget）/ hasParentSegment / '
          'isRootedPath / slashPathUnder（书内 href 经 EpubExtractRoot.resolve），不在'
          '调用点手写 startsWith / indexOf / contains / split / replaceFirst / isWithin / '
          'relative / `..` 段 / 动态正则；确实用这些原语做别的事的，按「文件 + 声明 + '
          '逐处形状 + 理由」进 registry：\n${offenders.join('\n')}',
    );
    expect(dead, isEmpty, reason: '登记表里有没用到的条目（删掉）');
    for (final Map<String, _Use> f in table.values) {
      for (final _Use use in f.values) {
        expect(use.reason, isNotEmpty);
        expect(use.shapes, isNotEmpty);
      }
    }
  });

  test('登记按处对账：已登记声明里多一处同种原语也判红（变异自测）', () {
    // 复审实测的绕法：在以 startsWith 登记、理由写 _httpRoute 的声明里再手写一处
    // 包含判定。按「声明 + 原语种类」登记时这处会被已有条目吞掉。
    const String file =
        'lib/src/pages/implementations/reader_fushi/webview.part.dart';
    final String source = File(file).readAsStringSync();
    final Map<String, Map<String, _Use>> table = <String, Map<String, _Use>>{
      for (final MapEntry<String, Map<String, _Use>> e in registry.entries)
        key(e.key): e.value,
    };
    expect(
      reconcileRegistry(<String, String>{file: source}, table).offenders,
      isEmpty,
      reason: '对照：原文件对账干净',
    );
    final String mutant = insertIntoMember(
      source,
      '_readerResourcePayload',
      'if (!file.startsWith(root)) return null;',
    );
    final List<String> offenders = reconcileRegistry(<String, String>{
      file: mutant,
    }, table).offenders;
    expect(offenders, hasLength(1));
    expect(offenders.single, contains('_ReaderWebView._readerResourcePayload'));
    expect(offenders.single, contains('startsWith(root)'));
    // 同形状重复一处也算多出来（登记写几处就只放行几处）。
    final String twice = insertIntoMember(
      source,
      '_readerResourcePayload',
      "if (url.path.startsWith('/fonts/')) return null;",
    );
    expect(
      reconcileRegistry(<String, String>{file: twice}, table).offenders,
      hasLength(1),
    );
    // 少一处：登记成了死条目。
    final ({List<String> offenders, List<String> dead}) synthetic =
        reconcileRegistry(
          <String, String>{'x.dart': 'bool a(String u) => u.isEmpty;'},
          <String, Map<String, _Use>>{
            'x.dart': <String, _Use>{
              'a': _Use(<String>["startsWith('/epub/')"], _httpRoute),
            },
          },
        );
    expect(synthetic.offenders, isEmpty);
    expect(synthetic.dead, <String>["x.dart :: a :: startsWith('/epub/')"]);
  });

  test('缓存键与反查表只收 EpubResolvedPath', () {
    final String cache = File(
      'lib/src/pages/implementations/reader_fushi/controllers/'
      'reader_chapter_content_cache.dart',
    ).readAsStringSync();
    // 按语法树取字段的声明类型（field_declaration_scan）：dart format 折行、
    // 注释、别处同名的类型串都不影响判据。
    expect(declaredFieldTypes(cache, '_css'), <String>[
      'LinkedHashMap<EpubResolvedPath, Uint8List>',
    ]);
    expect(declaredFieldTypes(cache, '_html'), <String>[
      'LinkedHashMap<EpubResolvedPath, SanitizedChapterHtml>',
    ]);
    final String index = File(
      'lib/src/reader/reader_chapter_path_index.dart',
    ).readAsStringSync();
    expect(index, contains('int indexOf(EpubResolvedPath path)'));
  });
}

/// 一条登记：这个声明里**逐处**允许出现的路径判别原语（[PathDiscrimination.shape]，
/// 出现几处写几条，同形状重复出现就重复写）与理由。扫出来的每一处都要消掉一条登记，
/// 多出来的一处（哪怕和已登记的是同一种原语）判红，消不掉的登记算死条目也判红。
final class _Use {
  const _Use(this.shapes, this.reason);

  final List<String> shapes;
  final String reason;
}

/// 按 [registry]（键已归一的「文件 → 声明 → 登记」）逐处对账 [sources]（文件 → 源码）：
/// 返回没登记的命中（offenders）与没被用掉的登记（dead）。
({List<String> offenders, List<String> dead}) reconcileRegistry(
  Map<String, String> sources,
  Map<String, Map<String, _Use>> registry,
) {
  final Map<String, List<String>> remaining = <String, List<String>>{
    for (final MapEntry<String, Map<String, _Use>> f in registry.entries)
      for (final MapEntry<String, _Use> d in f.value.entries)
        '${f.key} :: ${d.key}': List<String>.of(d.value.shapes),
  };
  final List<String> offenders = <String>[];
  for (final MapEntry<String, String> e in sources.entries) {
    for (final PathDiscrimination hit in pathDiscriminations(e.value)) {
      final List<String>? left = remaining['${e.key} :: ${hit.declaration}'];
      if (left == null || !left.remove(hit.shape)) {
        offenders.add('${e.key} :: $hit');
      }
    }
  }
  return (
    offenders: offenders,
    dead: <String>[
      for (final MapEntry<String, List<String>> r in remaining.entries)
        for (final String shape in r.value) '${r.key} :: $shape',
    ],
  );
}

const String _httpRoute =
    '阅读器 / 漫画本地 HTTP 服务的路由判别（URL 路径段 `/epub/` `/img/` `/fonts/`），不是盘上路径';
const String _listIndex = '列表 / 序列按元素取下标，不是字符串';
const String _textSearch = '正文 / 字幕 / XHTML 文本里找子串位置，不是路径';
const String _keyPrefix =
    '键 / 标识符的命名空间前缀（偏好键、书键、系列键、设置项 id、错误码、词典 bank 文件名），不是路径';
const String _relativeKey = '对已知在根下的文件（自己列出来的目录树、已解析的路径）取相对键，不判归属';
const String _textRegex = '由运行期文本拼的正则（XHTML 片段、注音词表、文件名模式），不是路径';
const String _hrefSlash = 'href / 归档条目名去前导或尾随 `/` 的规范化，不判归属';
const String _hrefSplit = '书内引用按 `#` / `?` 切出路径与锚点，不判归属';
const String _truncate = '按下标截断文本 / 文件名（扩展名、句子、长度上限、父目录），不是前缀比较';
const String _scheme = '路径的 URI scheme 判别（`anime-source://`、`sftp://`），不是目录归属';
const String _textRewrite = '文本 / 标识符的替换改写（去分隔符、折空白、去标签、换占位符），不是路径';
const String _setMember = '集合成员查找（`Set` / `List` 的 `contains`，实参恰好是插值串），不是子串判定';
const String _rangeText = '调试 / 显示文本里的数值区间写法（`min..max`），两侧是数值插值，不是路径段';

/// 受守卫文件里用路径判别原语做**非包含**用途的声明：文件（相对 fushi/）→ 声明 →
/// 逐处的原语形状与理由（[_Use]）。包含判定不进这张表，一律调 path_containment.dart。
/// 形状照抄守卫报红时给出的 `` `shape` ``。
const Map<String, Map<String, _Use>> registry = <String, Map<String, _Use>>{
  'lib/src/reader/font_language_scope.dart': <String, _Use>{
    'FontLanguageScope._tagAdmits': _Use(<String>[
      r"startsWith('$normalizedTag-')",
    ], 'BCP 47 语言标签按子标签边界匹配，不涉及文件路径'),
  },
  '../packages/fushi_engine/lib/epub/epub_book.dart': <String, _Use>{
    // BUG-6206：剥 `/epub/` 并解码的唯一实现，资源拦截器 / 图片查看器 / 防剧透 key /
    // 内链都经它。
    'epubPathOfResourceUrlPath': _Use(<String>[
      r'startsWith(kReaderEpubPathPrefix)',
    ], _httpRoute),
    'normalizeHref': _Use(<String>[
      r"replaceFirst(RegExp('^/'))",
      r"RegExp('^/')",
    ], _hrefSlash),
    // BUG-7055：切开书内引用的 `路径#锚点?查询`，只取分隔符左边，不判归属。
    'splitEpubReference': _Use(<String>[r'substring(0, hash)'], _hrefSplit),
    '_storedHrefPathCandidates': _Use(<String>[r'substring(0, i)'], _hrefSplit),
    'tocHrefFragment': _Use(<String>[r'substring(0, hash)'], _hrefSplit),
    'normalizeSelfClosingRawTextTags': _Use(<String>[
      r"contains('/>')",
    ], _textSearch),
  },
  '../packages/fushi_engine/lib/media/audiobook/subtitle_body_anchor_remap.dart':
      <String, _Use>{
        'GeneratedBodyLayout.fromChapterHtmls': _Use(<String>[
          r'indexOf(needle)',
        ], _textSearch),
      },
  '../packages/fushi_engine/lib/media/audiobook/text_split_anchor_remap.dart':
      <String, _Use>{
        'TextSplitRemapper.cueHref': _Use(<String>[
          r'indexOf(href)',
        ], '在旧分章的章名列表里按整串相等找下标，不判路径归属'),
      },
  '../packages/fushi_engine/lib/epub/epub_parser.dart': <String, _Use>{
    'EpubParser._relHref': _Use(<String>[r'relative(absPath)'], _relativeKey),
    'EpubParser._resolveTocHref': _Use(<String>[
      r"replaceFirst(RegExp('^/'))",
      r"RegExp('^/')",
      r'relative(absPath)',
    ], _relativeKey),
  },
  '../packages/fushi_engine/lib/epub/isbn.dart': <String, _Use>{
    'normalizeIsbn13': _Use(<String>[
      r'replaceAll(_separators)',
      r'replaceFirst(_isbnPrefix)',
    ], _textRewrite),
  },
  '../packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart':
      <String, _Use>{
        'SourceLibraryScanner._remoteParentDir': _Use(<String>[
          r'substring(0, slash)',
        ], _truncate),
        '_BookSourceIdentity.relOf': _Use(<String>[
          r'relative(p.url.normalize(path))',
        ], _relativeKey),
        '_MangaSourceIdentity.relOf': _Use(<String>[
          r'relative(p.url.normalize(path))',
        ], _relativeKey),
        'SourceLibraryScanner._settleDismissals': _Use(<String>[
          r'relative(p.url.normalize(path))',
        ], _relativeKey),
        '_localSignature': _Use(<String>[r'relative(file.path)'], _relativeKey),
        'planScanFromFileList': _Use(<String>[
          r"contains('.$ext')",
          r"contains('.$ext')",
        ], _setMember),
      },
  '../packages/fushi_engine/lib/media/manga/manga_archive_importer.dart':
      <String, _Use>{
        'MangaArchiveImporter._matchArchivePages': _Use(<String>[
          r"replaceAll(RegExp(r'^/|/$'))",
          r"RegExp(r'^/|/$')",
        ], _hrefSlash),
        'MangaArchiveImporter.looksLikeImageArchive': _Use(<String>[
          r'name.startsWith',
        ], _keyPrefix),
      },
  '../packages/fushi_engine/lib/media/manga/manga_ruby.dart': <String, _Use>{
    'MangaRubyReadings.apply': _Use(<String>[
      r"RegExp((_byBase.keys.toList()..sort((String a, String b) => b.length.compareTo(a.length))).map(RegExp.escape).join('|'))",
    ], _textRegex),
  },
  '../packages/fushi_engine/lib/media/manga/manga_storage.dart': <String, _Use>{
    'MangaStorage.uniqueDestRel': _Use(<String>[
      r'substring(0, dot)',
    ], _truncate),
  },
  '../packages/fushi_engine/lib/media/manga/mokuro_sidecar.dart':
      <String, _Use>{
        '_pageKey': _Use(<String>[
          r"RegExp(r'(?:page[-_] )?(\d+)(\.[a-z0-9]+)$'.replaceAll(' ', ''))",
        ], _textRegex),
      },
  '../packages/fushi_engine/lib/media/source_library/book_library_prune.dart':
      <String, _Use>{
        'bookSourceRelPath': _Use(<String>[
          r'relative(p.normalize(entryPath))',
        ], _relativeKey),
      },
  'lib/src/epub/book_css_repository.dart': <String, _Use>{
    'BookCssRepository._entriesFromCssPaths': _Use(<String>[
      r'relative(path)',
    ], _relativeKey),
  },
  'lib/src/media/audiobook/audiobook_bridge.dart': <String, _Use>{
    '_searchIsolate': _Use(<String>[
      r'indexOf(needle)',
      r'replaceAll(collapseWs)',
      r'replaceAll(collapseWs)',
      r'indexOf(matchWord.toLowerCase())',
    ], _textSearch),
  },
  'lib/src/media/audiobook/book_import_dialog.dart': <String, _Use>{
    '_BookImportDialogState._pickSubtitle': _Use(<String>[
      r'substring(0, dot)',
    ], _truncate),
  },
  'lib/src/media/audiobook/package/audiobook_package_import.dart':
      <String, _Use>{
        '_matchLocal': _Use(<String>[
          r'row.title.trim().startsWith',
        ], '书名按前缀粗筛（重名导入时带后缀），不是路径'),
        'recoverAudiobookPackageImports': _Use(<String>[
          r'startsWith(prefix)',
        ], '包区域里自己列出来的目录名是不是暂存前缀，不判归属'),
      },
  'lib/src/media/audiobook/reader_quick_settings_sheet.dart': <String, _Use>{
    '_ReaderQuickSettingsSheetState._ensureNavTabController': _Use(<String>[
      r'indexOf(_ReaderNavTab.favorites)',
      r'indexOf(_ReaderNavTab.search)',
    ], _listIndex),
    '_ReaderQuickSettingsSheetState._ensureSideSheetTabController': _Use(
      <String>[r'indexOf(landing.tab)'],
      _listIndex,
    ),
    '_ReaderQuickSettingsSheetState._recolorFavorite': _Use(<String>[
      r'indexOf(fav)',
    ], _listIndex),
  },
  'lib/src/media/audiobook/tts/studio/tts_series_run.dart': <String, _Use>{
    'ttsSeriesRunStopsOn': _Use(<String>[
      r'startsWith(kTtsSeriesRunAbortPrefix)',
    ], _keyPrefix),
  },
  'lib/src/media/manga/audio/manga_audio_package_export.dart': <String, _Use>{
    'planMangaAudioPackageExport': _Use(<String>[
      r'indexOf(a.bookKey)',
      r'indexOf(b.bookKey)',
    ], _listIndex),
  },
  'lib/src/media/manga/audio/manga_audiobook_source.dart': <String, _Use>{
    'MangaAudiobookSourceService.seriesVolumes': _Use(<String>[
      r'startsWith(collectionPrefix)',
    ], _keyPrefix),
  },
  'lib/src/media/manga/download/manga_download_service.dart': <String, _Use>{
    'mokuroMoeSeriesNameOf': _Use(<String>[
      r'startsWith(kMokuroMoeBookKeyPrefix)',
    ], _keyPrefix),
  },
  'lib/src/media/manga/reader/manga_companion_hook.dart': <String, _Use>{
    '_cap': _Use(<String>[r'substring(0, max)'], _truncate),
  },
  'lib/src/media/manga/reader/manga_control_layout_editor.dart': <String, _Use>{
    'MangaControlLayoutEditor._showMoveMenu': _Use(<String>[
      r'indexOf(item)',
    ], _listIndex),
  },
  'lib/src/media/manga/reader/manga_navigation_panel.dart': <String, _Use>{
    '_MangaNavigationPanelState.didChangeDependencies': _Use(<String>[
      r'indexOf(widget.initialTab)',
    ], _listIndex),
  },
  'lib/src/media/manga/reader/manga_reader_bookmarks.dart': <String, _Use>{
    'resolveMangaBookmarkJump': _Use(<String>[r'indexOf(key)'], _listIndex),
  },
  'lib/src/media/manga/reader/manga_reader_stream_ocr.dart': <String, _Use>{
    'LocalMangaStreamPageRecognizer.recognize': _Use(<String>[
      r'relative(pageFile.path)',
    ], _relativeKey),
  },
  'lib/src/media/manga/reader/manga_resource_url.dart': <String, _Use>{
    'resolveImageUrlToFile': _Use(<String>[r"startsWith('/img/')"], _httpRoute),
  },
  'lib/src/media/manga/reader/page/manga_page_actions_controller.dart':
      <String, _Use>{
        'MangaPageActionsController._setPageAsCover': _Use(<String>[
          r'relative(source.path)',
        ], _relativeKey),
      },
  'lib/src/media/manga/reader/page/manga_page_resource_server.dart':
      <String, _Use>{
        'MangaPageResourceServer._interceptPage': _Use(<String>[
          r"startsWith('/img/')",
        ], _httpRoute),
      },
  'lib/src/media/novel/online_book/lnreader_missing_images.dart': <String, _Use>{
    '_markerPattern': _Use(<String>[
      r'''RegExp('<span $kLnReaderMissingImageAttribute="([^"]*)" ' 'data-fushi-lnreader-missing-url="([^"]*)" ' 'data-fushi-lnreader-missing-alt="([^"]*)" ' 'data-fushi-lnreader-missing-tries="(\\d+)"' '(?: data-fushi-lnreader-missing-referer="([^"]*)")?' '(?: data-fushi-lnreader-missing-plugin="([^"]*)")? hidden="hidden"></span>')''',
    ], _textRegex),
    'replaceLnReaderImageWithMissingMarker': _Use(<String>[
      r'''RegExp('<img\\b[^>]*\\ssrc="$escaped"[^>]*/?>')''',
    ], _textRegex),
  },
  'lib/src/media/novel/online_book/online_novel_chapter_loader.dart':
      <String, _Use>{
        'onlineNovelChapterIndexForFile': _Use(<String>[
          r'relative(p.normalize(filePath))',
        ], _relativeKey),
      },
  'lib/src/media/novel/web/web_novel_library.dart': <String, _Use>{
    'WebNovelChapterLoader._commitChapter': _Use(<String>[
      r'relative(file.path)',
    ], _relativeKey),
    'WebNovelLibrary.materialize': _Use(<String>[
      r'''replaceAll('src="$placeholder"')''',
    ], _textRewrite),
  },
  'lib/src/media/panorama/panorama_library.dart': <String, _Use>{
    'panoramaPlainText': _Use(<String>[
      r'replaceAll(_htmlTag)',
      r'replaceAll(_sound)',
    ], _textRewrite),
  },
  'lib/src/pages/implementations/reader_fushi/controller_lookup.part.dart':
      <String, _Use>{
        'readerControllerCompanionLookup': _Use(<String>[
          r'substring(0, (sentenceOffset + term.length).clamp(0, sentence.length))',
        ], _truncate),
      },
  'lib/src/pages/implementations/reader_fushi/lyrics.part.dart': <String, _Use>{
    '_ReaderLyrics._setLyricsSentenceContextToDraft': _Use(<String>[
      r'indexOf(anchor)',
    ], _listIndex),
  },
  'lib/src/pages/implementations/reader_fushi/controllers/reader_chapter_content_cache.dart':
      <String, _Use>{
        'ReaderChapterContentCache.chapterIndexOf': _Use(<String>[
          r'indexOf(path)',
        ], _listIndex),
      },
  'lib/src/pages/implementations/reader_fushi/webview.part.dart':
      <String, _Use>{
        '_ReaderWebView._readerResourcePayload': _Use(<String>[
          r"startsWith('/fonts/')",
          r'startsWith(ReaderEngineScript.urlPrefix)',
        ], _httpRoute),
      },
  'lib/src/media/detail/book_detail_data.dart': <String, _Use>{
    // 书名里的【版本标注】换成空格。
    'splitBookDetailTitle': _Use(<String>[
      r'replaceAll(brackets)',
    ], _textRewrite),
  },
  'lib/src/pages/implementations/reader_fushi_history_page.dart':
      <String, _Use>{
        // 书架多选键的命名空间：远端书 / 远端字幕书占位。
        '_isRemoteSelectionKey': _Use(<String>[
          r'startsWith(_kRemoteBookSelectionPrefix)',
          r'startsWith(_kRemoteSrtSelectionPrefix)',
        ], _keyPrefix),
      },
  'lib/src/pages/implementations/reader_history/books.part.dart':
      <String, _Use>{
        '_ReaderHistoryBooks._newCollectionDraftForSelection': _Use(<String>[
          r"contains('srt_${book.uid}')",
          r"contains('srt_${book.uid}')",
        ], _setMember),
      },
  'lib/src/reader/font_catalog.dart': <String, _Use>{
    'FontCatalogState.fromLegacy': _Use(<String>[
      r"contains('font_$nextId')",
    ], _setMember),
    'FontCatalogState.withTargetFonts': _Use(<String>[
      r"contains('font_$nextId')",
    ], _setMember),
  },
  'lib/src/reader/font_download_service.dart': <String, _Use>{
    'FontDownloadService._extractFontsFromArchive': _Use(<String>[
      r'relative(a.path)',
      r'relative(b.path)',
    ], _relativeKey),
  },
  'lib/src/reader/font_variation_axes.dart': <String, _Use>{
    'FontVariationAxis.toString': _Use(<String>[
      r"""'FontVariationAxis($tag $min..$defaultValue..$max' '${name == null ? '' : ' "$name"'}${hidden ? ' hidden' : ''})'""",
    ], _rangeText),
  },
  'lib/src/reader/lyrics_cue_search.dart': <String, _Use>{
    '_matchRange': _Use(<String>[r'indexOf(needle)'], _textSearch),
  },
  'lib/src/reader/reader_control_layout_editor.dart': <String, _Use>{
    'ReaderControlLayoutEditor._showMoveMenu': _Use(<String>[
      r'indexOf(item)',
    ], _listIndex),
  },
  'lib/src/reader/reader_engine_bundle.dart': <String, _Use>{
    'ReaderEngineAssets._withoutCommentLines': _Use(<String>[
      r'replaceAll(_commentOrBlankLine)',
      r'replaceAll(_indent)',
    ], _textRewrite),
    'ReaderEngineBundle.scriptForUrlPath': _Use(<String>[
      r'startsWith(ReaderEngineScript.urlPrefix)',
    ], _httpRoute),
  },
  'lib/src/reader/reader_gallery_page.dart': <String, _Use>{
    '_ReaderGalleryPageState._ensureCardVisible': _Use(<String>[
      r'indexOf(ref)',
    ], _listIndex),
    '_ReaderGalleryPageState._openViewer': _Use(<String>[
      r'indexOf(ref)',
    ], _listIndex),
    '_ReaderGalleryPageState._probeAspects': _Use(<String>[
      r'indexOf(viewing)',
    ], _listIndex),
  },
  'lib/src/reader/reader_pagination_scripts.dart': <String, _Use>{
    'ReaderPaginationScripts.resolveCueNormSpansForTesting': _Use(<String>[
      r'indexOf(needle)',
    ], _textSearch),
  },
  'lib/src/reader/reader_panel_chrome_kit.dart': <String, _Use>{
    'readerHighlightSpans': _Use(<String>[r'substring(0, s)'], _truncate),
  },
  'lib/src/reader/reader_settings.dart': <String, _Use>{
    '_ReaderPrefsView.detach': _Use(<String>[
      r'startsWith(_prefix)',
    ], _keyPrefix),
  },
  'lib/src/reader/reader_settings_ia.dart': <String, _Use>{
    'ReaderSettingsItemFamily.claims': _Use(<String>[
      r'startsWith(prefix)',
    ], _keyPrefix),
  },
  'lib/src/sync/backup_service.dart': <String, _Use>{
    'BackupService._addFileRelativeToRoot': _Use(<String>[
      r'relative(filePath)',
    ], _relativeKey),
    'BackupService._collectDownloadMangaFiles': _Use(<String>[
      r'relative(entity.path)',
    ], _relativeKey),
    'BackupService._collectReferencedFontFiles': _Use(<String>[
      r'relative(abs)',
    ], _relativeKey),
    'BackupService._collectSrsMediaFiles': _Use(<String>[
      r'relative(abs)',
    ], _relativeKey),
    'BackupService._collectTreeFiles': _Use(<String>[
      r'relative(entity.path)',
    ], _relativeKey),
  },
  'lib/src/sync/backup_service/restore.part.dart': <String, _Use>{
    'BackupRestoreService._overwriteSnapshotVideoReachable': _Use(<String>[
      r"startsWith('$kAnimeSourceVideoPathScheme://')",
      r"startsWith('$kSourceLibrarySftpScheme://')",
    ], _scheme),
  },
  'lib/src/sync/book_content_recovery.dart': <String, _Use>{
    'BookContentRecovery._addMissingFile': _Use(<String>[
      r'relative(file.path)',
    ], _relativeKey),
    'BookContentRecovery._isEntryPoint': _Use(<String>[
      r'relative(file.path)',
    ], _relativeKey),
  },
  'lib/src/sync/sync_orchestrator.dart': <String, _Use>{
    '_parseLocalAudioIdentityMarker': _Use(<String>[
      r'substring(0, cut)',
    ], _truncate),
  },
};

/// [source] 是否摸到书的解压树：注释外出现书解压树的标识（解压根列 `extractDir`、
/// EPUB 包目录 `OEBPS`、解析结果 `EpubBook`、漫画书目录 `MangaStorage`）。
bool touchesBookTree(String source) =>
    _bookTreeIdentifier.hasMatch(maskComments(source));

final RegExp _bookTreeIdentifier = RegExp(
  r'\b(?:extractDir|OEBPS|EpubBook|MangaStorage)\b',
);
