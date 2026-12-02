import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/ast_receiver.dart';
import '../helpers/source_guard.dart';

/// 架构守卫（G5 `OpenedEpubBook`，审查项 epub-model-logic-in-page）：书内 href → 解压根
/// 下真实路径的越界解析只有一份实现，`EpubExtractRoot.resolve`
/// （packages/fushi_engine/lib/epub/epub_extract_root.dart）。
///
/// 收编前这条规则手写了 6 处（阅读器资源服务、章节预取、预热配额、图片查看器、合集卷、
/// 解析器），每处各自记「校验用 canonicalize、真实路径用 normalize」（BUG-1218），漏一处
/// 就是大小写敏感平台整本 404 或 `../` 越界读文件；LRU 缓存键也因为两边算法不同而永不
/// 命中（BUG-270）。现在解析结果是 extension type `EpubResolvedPath`，缓存 / 反查表 / 资源
/// 服务只收它。
///
/// 判据按**能力**、不按写法形态：受守卫的文件里除白名单外，一律不许自己写路径包含判据
/// （[writesContainmentCheck]：`isWithin(`、`relative(…)` 后查 `..` 段、拿路径做字符串前缀
/// 比较）。只认「同一条语句里 isWithin 套 canonicalize」挡不住最常见的分步写法。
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
    'lib/src/media/manga/mihon/manga_page_provider.dart',
  ];

  /// 按 [touchesBookTree] 派生范围时扫的源码树（相对 fushi/）：app 本体 + 每个包的 lib。
  List<String> derivedScanRoots() => <String>[
    'lib',
    for (final Directory pkg in Directory(
      '../packages',
    ).listSync().whereType<Directory>())
      if (Directory(p.join(pkg.path, 'lib')).existsSync())
        p.join(pkg.path, 'lib'),
  ];

  /// 允许自己写包含判据的文件与理由：书内 href 的越界解析只有解析器本体一处；其余判的
  /// 根都不是书的解压根（书库根、持久化目录、数据根、备份 / 同步包的目标目录…），与书内
  /// href 无关，各自的根语义不能借道 `EpubExtractRoot`。某个文件不再需要豁免就从表里删掉
  /// （死条目报红）。
  const Map<String, String> allowed = <String, String>{
    '../packages/fushi_engine/lib/epub/epub_extract_root.dart':
        '唯一的书内 href 越界解析器本体',
    '../packages/fushi_engine/lib/epub/book_content_restore.dart':
        '`bookDirWithinLibrary` 判书目录是否在书库根下（书库根判据的唯一实现）',
    'lib/src/reader/reader_settings.dart':
        '`safeFontPath` 判字体文件是否在允许的字体目录下，不是书内 href 解析',
    '../packages/fushi_engine/lib/media/manga/manga_folder_plan.dart':
        '文件夹导入把扫描到的页图按扫描根相对化分组，判的是扫描根归属',
    '../packages/fushi_engine/lib/media/audiobook/audiobook_alignment_service.dart':
        '删旧字幕副本前判它在有声书持久化目录下（引用导入的用户原件不删）',
    '../packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart':
        '有声书持久化目录归属、视频文件是否在来源根下',
    '../packages/fushi_engine/lib/sync/sync_asset_package_service.dart':
        '同步资产包解包：对端 manifest 给的目录名 / 相对路径落在目标目录下（zip-slip）',
    'lib/src/media/manga/audio/manga_audio_package_export.dart':
        '漫画有声包导出：成品清单引用的音频落在清单目录下',
    'lib/src/settings/storage_owners.dart': '本地 TTS 引擎安装目录是否在可删的存储根下',
    'lib/src/storage/data_root_migrator.dart': '数据根迁移：新旧根 / 可执行文件的嵌套判断',
    'lib/src/storage/sandbox_relocation.dart': '沙盒迁移：两个数据根互相嵌套的判断',
    'lib/src/sync/backup_service/path_rebase.part.dart':
        '备份恢复：备份里的相对路径重定位后落在视频根下',
    'lib/src/sync/backup_service/restore.part.dart': '备份恢复：备份里的相对路径落在目标根下',
    'lib/src/sync/backup_service.dart':
        '备份导出：`_isUnderRoot` 判待打包文件 / 书目录是否在书库根、资源根下（决定走整树打包还是单独补录）',
  };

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

  test('判定函数认得 isWithin（内联 / 分步 / 裸调）、相对化查 .. 段、路径前缀比较三类包含判据（变异自测）', () {
    // 分步：根和被测路径先各自 canonicalize 进局部变量（manga_fushi_page 的写法）。
    const String stepwise = '''
String? resolveA(String dir, String href) {
  final String root = p.canonicalize(dir);
  final String cand = p.canonicalize(p.join(dir, href));
  if (!p.isWithin(root, cand)) return null;
  return p.normalize(p.join(dir, href));
}
''';
    // 内联：根存字段、被测路径现场 canonicalize。
    const String inline = '''
String? resolveB(String dir, String href) {
  if (!p.isWithin(_canonRoot, p.canonicalize(p.join(dir, href)))) return null;
  return null;
}
''';
    // 不带 path 前缀的裸调。
    const String bare = 'bool f(String a, String b) => isWithin(a, b);';
    // 走解析器的正当写法；只在注释里提到的不算。
    const String viaResolver = '''
// 不要手写 p.isWithin(root, cand)，走 EpubExtractRoot。
File? f(EpubExtractRoot root, String href) => root.resolve(href)?.file;
''';
    // 不经 isWithin：相对化后看前导 `..`（内联与分步两种）。
    const String relativePrefix = '''
String? resolveC(String dir, String cand) {
  if (p.relative(cand, from: dir).startsWith('..')) return null;
  return cand;
}
''';
    const String relativeSegments = '''
String? resolveD(String dir, String cand) {
  final String rel = ctx.relative(cand, from: dir);
  if (ctx.split(rel).first == '..') return null;
  return cand;
}
''';
    // 相对化后不比较、而是查有没有 `..` 段（split 后 contains / 首段比较）。
    const String relativeSplitContains = '''
bool out(String a, String b) => p.split(p.relative(b, from: a)).contains('..');
''';
    const String relativeSlashSegments = '''
bool out(String a, String b) {
  final String r = p.relative(b, from: a);
  return r.split('/').first == '..';
}
''';
    const String relativeSeparatorPrefix = r'''
bool out(String a, String b) =>
    p.relative(b, from: a).startsWith('..${p.separator}');
''';
    // 不经 isWithin：按「根 + 分隔符」做字符串前缀比较。
    const String separatorPrefix = r'''
bool inside(String root, String c) => c.startsWith('$root${p.separator}');
''';
    // 字面量 `/` 当分隔符，根是现场 canonicalize 的结果。
    const String literalSlashPrefix = r'''
bool inside(String a, String b) =>
    p.canonicalize(b).startsWith('${p.canonicalize(a)}/');
''';
    // 不带分隔符的前缀比较（会把同前缀的兄弟目录误判成在根内的经典写法）。
    const String bareCanonicalPrefix = '''
bool inside(String a, String b) =>
    p.canonicalize(b).startsWith(p.canonicalize(a));
''';
    // 根存在以 Dir / Root / Base / Norm 结尾的变量里，再做前缀比较。
    const String rootVariablePrefix = r'''
bool a(String rootDir, String c) => c.startsWith('$rootDir/');
bool b(String extractRoot, String c) => c.startsWith(extractRoot);
''';
    // 只拒 `..` 段、不拿解析结果对根比的 key 归一（如 foldEpubImageKey）不算包含判据。
    const String keyFold = '''
String? fold(String s) => s == '..' || s.startsWith('../') ? null : s;
''';
    // 拿常量目录名剥前缀（MangaStorage.pageRelativePath）、拿任意前缀变量比，都不是
    // 对某个根做包含判断。
    const String constantPrefixStrip = r'''
bool g(String n) => n.toLowerCase().startsWith('$kImagesDirName/');
bool h(String n, String prefix) => n.startsWith(prefix);
bool i(String href) => href.startsWith('data:');
''';
    expect(writesContainmentCheck(stepwise), isTrue);
    expect(writesContainmentCheck(inline), isTrue);
    expect(writesContainmentCheck(bare), isTrue);
    expect(writesContainmentCheck(relativePrefix), isTrue);
    expect(writesContainmentCheck(relativeSegments), isTrue);
    expect(writesContainmentCheck(relativeSplitContains), isTrue);
    expect(writesContainmentCheck(relativeSlashSegments), isTrue);
    expect(writesContainmentCheck(relativeSeparatorPrefix), isTrue);
    expect(writesContainmentCheck(separatorPrefix), isTrue);
    expect(writesContainmentCheck(literalSlashPrefix), isTrue);
    expect(writesContainmentCheck(bareCanonicalPrefix), isTrue);
    expect(writesContainmentCheck(rootVariablePrefix), isTrue);
    // 以下按数据流认（PR #4764 复审 nit：前缀判据曾按变量名 / 同一条语句的文本猜）。
    // `+` 拼接分隔符。
    const String concatSlash = '''
bool a(String root, String c) => c.startsWith(root + '/');
''';
    const String concatSlashExtract = r'''
bool a(String extractDir, String c) => c.startsWith(extractDir + '\\');
''';
    // 分步：canonicalize 结果先进不叫 Dir / Root 的局部变量。
    const String stepwiseLocals = '''
bool a(String x, String y) {
  final String ra = p.canonicalize(x);
  final String rb = p.canonicalize(y);
  return rb.startsWith(ra);
}
''';
    const String stepwiseLocalsSlash = r'''
bool a(String x, String c) {
  final String ra = p.canonicalize(x);
  return c.startsWith('$ra/');
}
''';
    // 前缀先存进变量。
    const String prefixVariable = r'''
bool a(String x, String c) {
  final String prefix = '${p.canonicalize(x)}/';
  return c.startsWith(prefix);
}
''';
    // 根变量不叫 Dir / Root / Base：后接分隔符就是在判目录归属。
    const String unconventionalRootSlash = r'''
bool a(String bookPath, String c) => c.startsWith('$bookPath/');
bool b(String bookPath, String c) => c.indexOf(bookPath + '/') == 0;
''';
    // 改写进来的值、字段初值、级联接收者都追得到。
    const String reassigned = '''
bool a(String x, String c) {
  var r = x;
  r = p.normalize(r);
  return c.startsWith(r);
}
''';
    const String fieldFlow = '''
class A {
  A(String d) : _canon = p.canonicalize(d);
  final String _canon;
  bool inside(String c) => c.startsWith(_canon);
}
''';
    const String cascadeReceiver = '''
void a(String x, String c) {
  c..startsWith(p.canonicalize(x));
}
''';
    // 不是对某个根比：形参前缀、常量前缀变量、常量 + 分隔符。
    const String nonRootPrefixes = r'''
bool a(String n, String prefix) => n.startsWith(prefix);
bool b(String n) {
  const String head = 'images';
  final String tag = 'data:';
  return n.startsWith('$head/') || n.startsWith(tag);
}
bool c(String n) => n.startsWith('${Storage.kCovers}/');
''';
    // 归一后的路径查自己的形状（去前导 `/`、拒 `..` 段，foldEpubImageKey）：前缀是常量。
    const String normalizedShape = '''
String? fold(String path) {
  String s = p.posix.normalize(path);
  while (s.startsWith('/')) {
    s = s.substring(1);
  }
  const String up = '../';
  return s.startsWith(up) ? null : s;
}
''';
    // 接收者是根、前缀是任意变量：反过来判「根在不在它下面」，同样是包含判据。
    const String rootReceiverVariablePrefix = '''
bool a(String x, String other) => p.canonicalize(x).startsWith(other);
''';
    // PR #4786 复审：分隔符一律同一组判据（`separator` / `pathSeparator`，插值与拼接都认）。
    const String platformSeparatorInterpolated = r'''
bool a(String bookPath, String c) =>
    c.startsWith('$bookPath${Platform.pathSeparator}');
''';
    const String platformSeparatorConcat = '''
bool a(String bookPath, String c) =>
    c.startsWith(bookPath + Platform.pathSeparator);
''';
    const String contextSeparatorConcat = '''
bool a(String bookPath, String c) => c.startsWith(bookPath + ctx.separator);
''';
    const String constSeparatorVariable = r'''
bool a(String bookPath, String c) {
  const String sep = '/';
  return c.startsWith('$bookPath$sep');
}
''';
    const String adjacentSeparator = r'''
bool a(String bookPath, String c) => c.startsWith('$bookPath' '/');
''';
    // dart:io 的 `.absolute` getter 与 `p.absolute(...)` 同一条判据。
    const String absoluteGetter = '''
bool a(String x, String c) => c.startsWith(Directory(x).absolute.path);
bool b(Directory d, String c) => c.startsWith(d.absolute.path);
''';
    // getter 返回值、`+=` 复合赋值、记录解构都沿值流追到。
    const String getterFlow = '''
class A {
  A(this.d);
  final String d;
  String get _canon => p.canonicalize(d);
  bool inside(String c) => c.startsWith(_canon);
}
''';
    const String compoundAppend = '''
bool a(String x, String c) {
  var r = x;
  r += '/';
  return c.startsWith(r);
}
''';
    const String recordDestructure = '''
bool a(String x, String c) {
  final (ra, _) = (p.canonicalize(x), 0);
  return c.startsWith(ra);
}
''';
    // 首字母大写前缀下的静态 getter 不是常量。
    const String staticGetterPrefix = '''
bool a(String c) => c.startsWith(AppPaths.booksPath + '/');
''';
    // 接收者是根、前缀是硬编码的绝对路径：不是查形状，是对根比。
    const String hardcodedAbsoluteRoot = '''
bool a(String x) => p.canonicalize(x).startsWith('/data/books/');
bool b(String x) => p.normalize(x).startsWith(r'C:\\books');
''';
    for (final String mutant in <String>[
      platformSeparatorInterpolated,
      platformSeparatorConcat,
      contextSeparatorConcat,
      constSeparatorVariable,
      adjacentSeparator,
      absoluteGetter,
      getterFlow,
      compoundAppend,
      recordDestructure,
      staticGetterPrefix,
      hardcodedAbsoluteRoot,
    ]) {
      expect(writesContainmentCheck(mutant), isTrue, reason: mutant);
    }
    expect(pathPrefixComparisons(absoluteGetter), hasLength(2));
    expect(pathPrefixComparisons(hardcodedAbsoluteRoot), hasLength(2));
    // PR #4786 二轮复审：会产出根的调用按类收全——dart:io 在盘上 realpath 的
    // resolveSymbolicLinks(Sync)（接收者是 `Directory(x)` / 形参也算）、根的 dirname、
    // 临时目录与平台目录。
    const String producedRoots = '''
bool a(String x, String c) =>
    c.startsWith(Directory(x).resolveSymbolicLinksSync());
Future<bool> b(String x, String c) async =>
    c.startsWith(await File(x).resolveSymbolicLinks());
bool d(Directory dd, String c) => c.startsWith(dd.resolveSymbolicLinksSync());
bool e(String x, String c) => c.startsWith(p.dirname(p.canonicalize(x)));
bool f(String c) => c.startsWith(Directory.systemTemp.path);
Future<bool> g(String c) async =>
    c.startsWith((await getApplicationSupportDirectory()).path);
''';
    expect(pathPrefixComparisons(producedRoots), hasLength(6));
    // 本文件声明的函数 / 方法的返回值、经对象访问的字段 / getter。
    const String functionFlow = '''
String canon(String d) => p.canonicalize(d);
bool a(String x, String c) => c.startsWith(canon(x));
''';
    const String methodFlow = '''
class A {
  String canon(String d) {
    return p.canonicalize(d);
  }
  bool inside(String x, String c) => c.startsWith(this.canon(x));
}
''';
    const String memberGetterFlow = '''
class A {
  A(this.d);
  final String d;
  String get canon => p.canonicalize(d);
}
bool a(A a, String c) => c.startsWith(a.canon);
''';
    const String thisFieldFlow = '''
class A {
  A(String d) : _canon = p.canonicalize(d);
  final String _canon;
  bool inside(String c) => c.startsWith(this._canon);
}
''';
    // 分隔符是别的文件里的常量；前缀用 StringBuffer 拼（级联与分步）。
    const String foreignSeparator = '''
bool a(String bookPath, String c) => c.startsWith(bookPath + kSep);
bool b(String bookPath, String c) => c.startsWith('\$bookPath\${Paths.kPathSeparator}');
''';
    const String bufferPrefix = '''
bool a(String bookPath, String c) =>
    c.startsWith((StringBuffer()..write(bookPath)..write('/')).toString());
bool b(String bookPath, String c) {
  final StringBuffer buf = StringBuffer(bookPath);
  buf.write('/');
  return c.startsWith(buf.toString());
}
''';
    for (final String mutant in <String>[
      functionFlow,
      methodFlow,
      memberGetterFlow,
      thisFieldFlow,
      foreignSeparator,
      bufferPrefix,
    ]) {
      expect(writesContainmentCheck(mutant), isTrue, reason: mutant);
    }
    expect(pathPrefixComparisons(foreignSeparator), hasLength(2));
    expect(pathPrefixComparisons(bufferPrefix), hasLength(2));
    // 对照：返回常量的函数、常量拼成的 StringBuffer、不像分隔符的常量不算。
    const String nonRootFlow = '''
String head() => 'images';
bool a(String n) => n.startsWith(head());
bool b(String n) {
  final StringBuffer buf = StringBuffer('images');
  buf.write('/');
  return n.startsWith(buf.toString());
}
bool c(String n, String tag) => n.startsWith(tag + kStep);
''';
    expect(writesContainmentCheck(nonRootFlow), isFalse);
    // 对照：记录解构里不是根的那一位、常量 + 分隔符、只有分隔符的形状前缀不算。
    const String nonRootStructured = r'''
bool a(String x, String n) {
  final (_, tag) = (p.canonicalize(x), 'images');
  return n.startsWith('$tag/');
}
bool b(String x) => p.normalize(x).startsWith('/');
bool c(String n) => n.startsWith('${AppPaths.kCovers}/');
''';
    expect(writesContainmentCheck(nonRootStructured), isFalse);
    for (final String mutant in <String>[
      concatSlash,
      concatSlashExtract,
      stepwiseLocals,
      stepwiseLocalsSlash,
      prefixVariable,
      unconventionalRootSlash,
      reassigned,
      fieldFlow,
      cascadeReceiver,
      rootReceiverVariablePrefix,
    ]) {
      expect(writesContainmentCheck(mutant), isTrue, reason: mutant);
    }
    expect(pathPrefixComparisons(unconventionalRootSlash), hasLength(2));
    expect(writesContainmentCheck(nonRootPrefixes), isFalse);
    expect(writesContainmentCheck(normalizedShape), isFalse);
    expect(writesContainmentCheck(viaResolver), isFalse);
    expect(writesContainmentCheck(keyFold), isFalse);
    expect(writesContainmentCheck(constantPrefixStrip), isFalse);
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

  test('书 / 漫画模块与摸到书解压树的文件除白名单外不自己写包含判据', () {
    final Map<String, String> guarded = <String, String>{
      for (final String root in moduleRoots)
        for (final File f in dartFiles(root)) key(f.path): f.readAsStringSync(),
    };
    for (final String root in derivedScanRoots()) {
      for (final File f in dartFiles(root)) {
        final String rel = key(f.path);
        if (guarded.containsKey(rel)) continue;
        final String source = f.readAsStringSync();
        if (touchesBookTree(source)) guarded[rel] = source;
      }
    }
    // 派生范围确实把模块外摸到解压树的文件带进来了（网文插图落盘、备份恢复…）。
    expect(
      guarded.keys,
      containsAll(<String>[
        'lib/src/media/novel/online/lnreader_missing_images.dart',
        'lib/src/sync/backup_service/restore.part.dart',
      ]),
    );
    final Set<String> allowedKeys = allowed.keys.map(key).toSet();
    final List<String> offenders = <String>[];
    final Set<String> allowedHits = <String>{};
    for (final MapEntry<String, String> e in guarded.entries) {
      if (!writesContainmentCheck(e.value)) continue;
      if (allowedKeys.contains(e.key)) {
        allowedHits.add(e.key);
      } else {
        offenders.add(e.key);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '书内路径一律经 EpubExtractRoot.resolve 解析成 EpubResolvedPath，'
          '不要在调用点手写越界判据（判的不是书内 href 就进白名单写明根语义）：'
          '$offenders',
    );
    // 白名单不留死条目：某个文件不再需要豁免就从表里删掉。
    expect(allowedHits, allowedKeys);
  });

  test('缓存键与反查表只收 EpubResolvedPath', () {
    final String page = File(
      'lib/src/pages/implementations/reader_fushi_page.dart',
    ).readAsStringSync();
    expect(
      page,
      contains('Map<EpubResolvedPath, Uint8List> _sanitizedCssCache'),
    );
    expect(
      page,
      // 值是随 HTML 一起建的坐标映射表（SanitizedChapterHtml），声明较长会被
      // dart format 折行，按空白不敏感匹配。
      matches(
        RegExp(
          r'LinkedHashMap<EpubResolvedPath, SanitizedChapterHtml>\s+'
          r'_sanitizedHtmlCache\b',
        ),
      ),
    );
    final String index = File(
      'lib/src/reader/reader_chapter_path_index.dart',
    ).readAsStringSync();
    expect(index, contains('int indexOf(EpubResolvedPath path)'));
  });
}

/// [source]（Dart 源码）是否自己写了路径包含判据。按能力判，不看实参是不是
/// canonicalize、是不是同一条语句，注释里的不算：
/// - 出现 `isWithin(`；
/// - 同一文件里既有 `relative(` 又出现以 `..` 起头的字符串字面量（`'..'`、`'../`、
///   `'..${p.separator}`）——相对化后不论用 startsWith、`==`、split 后 contains 还是
///   取首段比，查的都是「有没有 `..` 段」，就是不经 isWithin 的同一个判据；
/// - 拿路径做字符串前缀比较（[pathPrefixComparisons]，按语法树与数据流认）。
///
/// 只拒 `..` 段而不相对化的 key 归一（`foldEpubImageKey` 那类）不在此列：它判的是一个
/// 相对 key 自身是否越界，不是把盘上路径对某个根比；拿常量目录名剥前缀
/// （`startsWith('$kImagesDirName/')`）也不在此列。
bool writesContainmentCheck(String source) {
  final String code = maskComments(source);
  if (_isWithinCall.hasMatch(code)) return true;
  if (_relativeCall.hasMatch(code) && _dotDotLiteral.hasMatch(code)) {
    return true;
  }
  return pathPrefixComparisons(source).isNotEmpty;
}

/// [source] 是否摸到书的解压树：注释外出现书解压树的标识（解压根列 `extractDir`、
/// EPUB 包目录 `OEBPS`、解析结果 `EpubBook`、漫画书目录 `MangaStorage`）。
bool touchesBookTree(String source) =>
    _bookTreeIdentifier.hasMatch(maskComments(source));

final RegExp _isWithinCall = RegExp(r'\bisWithin\(');
final RegExp _relativeCall = RegExp(r'\brelative\(');
final RegExp _dotDotLiteral = RegExp(r'''(['"])\.\.(?:\1|[/\\$])''');

final RegExp _bookTreeIdentifier = RegExp(
  r'\b(?:extractDir|OEBPS|EpubBook|MangaStorage)\b',
);

/// [source] 里拿路径做字符串前缀比较的调用（`a.startsWith(b)`、`a.indexOf(b) == 0`）。
///
/// 按 `package:analyzer` 未解析语法树认，接收者经 [receiverOf] 取（级联段不漏）；
/// 比较两侧的**值**沿数据流往回追（局部变量 / 形参：初值、解构对应位置与所在函数体里
/// 的全部改写，`+=` 连原值一起算；字段 / 顶层变量：初值、getter 的返回值、全文件的
/// 改写与构造初始化列表，经对象访问的 `a.name` / `this.name` 同样按本文件同名声明追；
/// 本文件声明的函数 / 方法：调用处取它的返回值；StringBuffer：按追加顺序拼出的内容），
/// 不看变量叫什么、是不是同一条语句。任一条成立就算：
/// - 任一侧的值来自「根」（[_pathCalls]：canonicalize / normalize / absolute、
///   dart:io 在盘上做 realpath 的 `resolveSymbolicLinks(Sync)`、`createTemp(Sync)`、
///   path_provider 的 `get…Directory()`；dart:io 的 `.absolute` getter、
///   `Directory.current` / `Directory.systemTemp`），或名字是根的变量（`…Dir` /
///   `…Root` / `…Base` / `…Norm` / `dir` / `root` / `base`）——经变量、拼接、插值、
///   `.path` / `.parent`、`Directory(根)`、`join(根, …)`、`dirname(根)`、大小写 / 替换等
///   变换传下去的值同样算（`final ra = p.canonicalize(a)` 后 `rb.startsWith(ra)`、
///   `final prefix = '${p.canonicalize(a)}/'` 后 `c.startsWith(prefix)`）；接收者是根时，
///   前缀只有是常量、且不是硬编码绝对路径（`'/data/books/'`）才豁免。接收者不是根时，
///   硬编码绝对前缀不单独判：受守卫文件里 `uri.path.startsWith('/epub/')`、
///   `path.startsWith('/img/')` 这类本地 HTTP 路由判别与 `startsWith('/data/books/')`
///   在语法上同形（PR #4786 复审 nit，选择不判，避免把路由判别全部打进白名单）；
/// - 前缀一侧的值里出现分隔符表达式（`separator` / `pathSeparator`：`p.separator`、
///   `context.separator`、`Platform.pathSeparator`）；
/// - 前缀一侧的值里有「非常量的值 + 分隔符」（`'$bookPath/'`、`root + '/'`、
///   `'$bookPath${Platform.pathSeparator}'`、`bookPath + p.separator`）：在任意值后接
///   分隔符再比前缀，就是在判「是否在这个目录下」，与那个变量叫什么无关。常量（`k` 开头、
///   全大写、本文件声明为 `const`、取值全是常量的变量）+ 分隔符是剥常量目录名前缀，
///   不算；`类型.成员` 只在成员名本身是常量时才算常量（`AppPaths.booksPath` 不算）。
///   这里的分隔符还认别的文件里按名字是分隔符的常量（`bookPath + kSep`）。
///   已知误报面（宁严勿松，PR #4786 复审记录）：非路径的「值 + `/`」前缀判别也会命中，
///   如 MIME 判别 `m.startsWith(type + '/')`、URL `u.startsWith('$scheme/')`；在受守卫
///   文件里写这类判别要进白名单写明语义（目前真实代码树零命中）。
List<AstNode> pathPrefixComparisons(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _PrefixScan scan = _PrefixScan(_ValueFlow(unit));
  unit.accept(scan);
  return scan.hits;
}

/// 会产出「根」（规范化 / 解析过的盘上路径）的调用名：path 包的 canonicalize /
/// normalize / absolute，dart:io 在盘上做 realpath 的 `resolveSymbolicLinks(Sync)`
/// （`Directory(x).resolveSymbolicLinksSync()` 与 `p.canonicalize(x)` 同一条判据），
/// 建临时目录的 `createTemp(Sync)`，path_provider 取平台目录的 `get…Directory()`。
const Set<String> _pathCalls = <String>{
  'canonicalize',
  'normalize',
  'absolute',
  'resolveSymbolicLinks',
  'resolveSymbolicLinksSync',
  'createTemp',
  'createTempSync',
  'getApplicationDocumentsDirectory',
  'getApplicationSupportDirectory',
  'getApplicationCacheDirectory',
  'getTemporaryDirectory',
  'getLibraryDirectory',
  'getDownloadsDirectory',
  'getExternalStorageDirectory',
};

/// 会产出「根」的静态属性：`Directory.current`、`Directory.systemTemp`。
const Map<String, Set<String>> _rootStatics = <String, Set<String>>{
  'Directory': <String>{'current', 'systemTemp'},
};

/// 值仍是那个路径（或它下面）的字符串 / 路径变换。
const Set<String> _pathPreserving = <String>{
  'toLowerCase',
  'toUpperCase',
  'replaceAll',
  'replaceFirst',
  'trim',
  'toFilePath',
  'toString',
};

/// 值仍是首个实参那个路径（或它的上级 / 下级）的调用：`join(根, …)`、`dirname(根)`、
/// `fromUri(根)`，以及未解析树里同样是 MethodInvocation 的 `Directory(根)` /
/// `File(根)` / `StringBuffer(根)`。
const Set<String> _firstArgumentPreserving = <String>{
  'join',
  'joinAll',
  'dirname',
  'fromUri',
  'Directory',
  'File',
  'StringBuffer',
};

/// 往 StringBuffer 里追加内容的调用。
const Set<String> _bufferWrites = <String>{'write', 'writeln', 'writeAll'};

/// 取「路径」的属性：`dir.path`、`dir.parent`、`dir.absolute`。
const Set<String> _pathProperties = <String>{'path', 'parent', 'absolute'};

/// 装着某个根目录的变量名。
final RegExp _rootName = RegExp(r'^(?:dir|root|base)$|(?:Dir|Root|Base|Norm)$');

/// 常量名：`kFoo`、`FOO_BAR`。
final RegExp _constantName = RegExp(r'^(?:k[A-Z]\w*|[A-Z][A-Z0-9_]*)$');

final class _PrefixScan extends RecursiveAstVisitor<void> {
  _PrefixScan(this.flow);

  final _ValueFlow flow;
  final List<AstNode> hits = <AstNode>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name == 'startsWith') _check(node);
    super.visitMethodInvocation(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    // `a.indexOf(b) == 0` / `0 == a.indexOf(b)`。
    if (node.operator.lexeme == '==') {
      for (final (Expression call, Expression zero)
          in <(Expression, Expression)>[
            (node.leftOperand, node.rightOperand),
            (node.rightOperand, node.leftOperand),
          ]) {
        if (call is MethodInvocation &&
            call.methodName.name == 'indexOf' &&
            zero is IntegerLiteral &&
            zero.value == 0) {
          _check(call);
        }
      }
    }
    super.visitBinaryExpression(node);
  }

  void _check(MethodInvocation call) {
    final Expression? receiver = receiverOf(call);
    final List<Argument> args = call.argumentList.arguments;
    if (receiver == null || args.isEmpty) return;
    final Expression prefix = args.first.argumentExpression;
    // 接收者是根、前缀却是常量（`p.normalize(k).startsWith('../')`）：查的是这个
    // 路径自己的形状（key 归一拒 `..` 段、去前导 `/`），不是对某个根比——除非那个
    // 常量本身是硬编码的绝对根（`startsWith('/data/books/')`）。
    if ((flow.any(receiver, _isRootish) &&
            (!flow.isConstantValue(prefix) ||
                flow.isAbsoluteRootConstant(prefix))) ||
        flow.any(prefix, _isRootish) ||
        flow.any(prefix, _isSeparator) ||
        flow.any(prefix, flow.isValuePlusSeparator)) {
      hits.add(call);
    }
  }
}

/// [e] 本身产出「根」：[_pathCalls] 的调用、dart:io 的 `.absolute` getter
/// （`Directory(x).absolute`，与 `p.absolute(x)` 同一条判据）、[_rootStatics]，或名字是
/// 根的变量。
bool _isRootish(Expression e) => switch (e) {
  MethodInvocation(:final SimpleIdentifier methodName) => _pathCalls.contains(
    methodName.name,
  ),
  SimpleIdentifier(:final String name) => _rootName.hasMatch(name),
  PrefixedIdentifier(
    :final SimpleIdentifier prefix,
    :final SimpleIdentifier identifier,
  ) =>
    identifier.name == 'absolute' ||
        _rootName.hasMatch(identifier.name) ||
        (_rootStatics[prefix.name]?.contains(identifier.name) ?? false),
  PropertyAccess(:final SimpleIdentifier propertyName) =>
    propertyName.name == 'absolute' || _rootName.hasMatch(propertyName.name),
  _ => false,
};

/// 路径分隔符的名字：path 包 / `Context` 的 `separator`（`p.separator`、
/// `context.separator`），dart:io 的 `Platform.pathSeparator`。
const Set<String> _separatorNames = <String>{'separator', 'pathSeparator'};

/// [e] 本身是分隔符表达式（[_separatorNames]）。
bool _isSeparator(Expression e) => switch (e) {
  SimpleIdentifier(:final String name) => _separatorNames.contains(name),
  PrefixedIdentifier(:final SimpleIdentifier identifier) =>
    _separatorNames.contains(identifier.name),
  PropertyAccess(:final SimpleIdentifier propertyName) =>
    _separatorNames.contains(propertyName.name),
  _ => false,
};

/// 按名字认的分隔符常量（`kSep`、`sep`、`kPathSeparator`、`PATH_SEP`）：定义在别的文件
/// 里、本文件算不出值时，只在「值 + 它」的位置上当分隔符认
/// （[_ValueFlow.isValuePlusSeparator]）。
final RegExp _separatorLikeName = RegExp(
  r'(?:^|[a-z0-9_])(?:sep|Sep|SEP)(?:arator|ARATOR)?$',
);

bool _isSeparatorLike(Expression e) => switch (e) {
  SimpleIdentifier(:final String name) => _separatorLikeName.hasMatch(name),
  PrefixedIdentifier(:final SimpleIdentifier identifier) =>
    _separatorLikeName.hasMatch(identifier.name),
  PropertyAccess(:final SimpleIdentifier propertyName) =>
    _separatorLikeName.hasMatch(propertyName.name),
  _ => false,
};

bool _startsWithSlash(String s) => s.startsWith('/') || s.startsWith(r'\');

/// 硬编码的绝对路径（`/data/books/`、`C:\books`）：以分隔符起头且后面跟着目录名，
/// 或带盘符。只有 `/`、`../` 这类形状前缀不算。
final RegExp _absoluteRootText = RegExp(r'^(?:[/\\]+[^/\\.]|[A-Za-z]:[/\\])');

/// 一份编译单元里的值流：表达式的值可能来自哪些表达式（沿变量往回追全部来源）。
final class _ValueFlow {
  _ValueFlow(CompilationUnit unit) {
    unit.accept(_DeclarationIndex(this));
  }

  /// 字段 / 顶层变量名 → 初值与全文件里对它的改写（`x = …` / `this.x = …` /
  /// 初始化列表）。
  final Map<String, List<Expression>> unitValues = <String, List<Expression>>{};

  /// 本文件声明为 `const` 的名字。
  final Set<String> constNames = <String>{};

  /// 本文件声明的函数 / 方法（getter 除外，getter 进 [unitValues]）名 → 返回的表达式。
  /// 调用它（`canon(x)`、`a.canon()`）的值就是这些返回值。
  final Map<String, List<Expression>> unitFunctions =
      <String, List<Expression>>{};

  /// 字段 / getter `name` 经对象访问（`a.name`、`this.name`）时的取值：本文件里同名
  /// 声明的全部来源（未解析树里分不清是哪个类的，同名一并算）。
  List<Expression> memberValues(String name) =>
      unitValues[name] ?? const <Expression>[];

  /// [e] 的值（沿变量往回追的全部来源，含 [e] 自己）里有没有满足 [test] 的。
  bool any(Expression e, bool Function(Expression) test) =>
      _any(e, test, <AstNode>{});

  bool _any(Expression e, bool Function(Expression) test, Set<AstNode> seen) {
    if (!seen.add(e)) return false;
    if (test(e)) return true;
    bool sub(Expression? x) => x != null && _any(x, test, seen);
    switch (e) {
      case ParenthesizedExpression(:final Expression expression):
        return sub(expression);
      case PostfixExpression(:final Expression operand):
        return sub(operand);
      case AsExpression(:final Expression expression):
        return sub(expression);
      case AwaitExpression(:final Expression expression):
        return sub(expression);
      case ConditionalExpression():
        return sub(e.thenExpression) || sub(e.elseExpression);
      case BinaryExpression():
        final String op = e.operator.lexeme;
        return (op == '+' || op == '??') &&
            (sub(e.leftOperand) || sub(e.rightOperand));
      case StringInterpolation(:final NodeList<InterpolationElement> elements):
        return elements.any(
          (InterpolationElement x) =>
              x is InterpolationExpression && sub(x.expression),
        );
      case AdjacentStrings(:final NodeList<StringLiteral> strings):
        return strings.any(sub);
      // 复合赋值（`r += '/'`）作为变量的一个取值：新值由原值与右侧共同构成。
      case AssignmentExpression():
        return sub(e.leftHandSide) || sub(e.rightHandSide);
      case MethodInvocation(:final SimpleIdentifier methodName):
        final String name = methodName.name;
        final List<Argument> args = e.argumentList.arguments;
        if (_pathPreserving.contains(name) && sub(receiverOf(e))) return true;
        // `join(根, …)` / `dirname(根)` / `StringBuffer(根)` / `buf.write(根)`：首个实参。
        if ((_firstArgumentPreserving.contains(name) ||
                _bufferWrites.contains(name)) &&
            args.isNotEmpty &&
            sub(args.first.argumentExpression)) {
          return true;
        }
        // 本文件声明的函数 / 方法：值是它返回的表达式。
        return (unitFunctions[name] ?? const <Expression>[]).any(sub);
      case InstanceCreationExpression():
        final List<Argument> args = e.argumentList.arguments;
        return args.isNotEmpty && sub(args.first.argumentExpression);
      // `StringBuffer()..write(根)..write('/')`：目标与各段追加的内容。
      case CascadeExpression(
        :final Expression target,
        :final NodeList<Expression> cascadeSections,
      ):
        return sub(target) || cascadeSections.any(sub);
      // `x.path` / `x.parent` 追接收者；`a.name` / `this.name` 另按本文件同名字段 /
      // getter 追。
      case PropertyAccess(:final SimpleIdentifier propertyName):
        return (_pathProperties.contains(propertyName.name) &&
                sub(receiverOf(e))) ||
            memberValues(propertyName.name).any(sub);
      case PrefixedIdentifier(:final SimpleIdentifier identifier):
        return (_pathProperties.contains(identifier.name) && sub(e.prefix)) ||
            memberValues(identifier.name).any(sub);
      case SimpleIdentifier():
        return valuesOf(e).any(sub);
      default:
        return false;
    }
  }

  /// [id] 这个名字在这里可能的取值：由内往外第一层声明了它的函数体里的局部变量 /
  /// 形参（初值 + 那层函数体里的全部改写），都没有就是字段 / 顶层变量。
  List<Expression> valuesOf(SimpleIdentifier id) {
    final String name = id.name;
    for (AstNode? n = id.parent; n != null; n = n.parent) {
      if (n is! FunctionBody) continue;
      final _LocalScan locals = _LocalScan(name);
      n.visitChildren(locals);
      if (locals.declared || _hasParameter(n, name)) return locals.values;
    }
    return unitValues[name] ?? const <Expression>[];
  }

  static bool _hasParameter(FunctionBody body, String name) {
    final FormalParameterList? params = switch (body.parent) {
      FunctionExpression(:final FormalParameterList? parameters) => parameters,
      MethodDeclaration(:final FormalParameterList? parameters) => parameters,
      ConstructorDeclaration(:final FormalParameterList parameters) =>
        parameters,
      _ => null,
    };
    return params != null &&
        params.parameters.any((FormalParameter f) => f.name?.lexeme == name);
  }

  /// [e] 按拼接顺序摊平的片段：字面量文本（[String]，空串略去）或不再可拆的表达式。
  /// 插值、相邻字符串、`+` 拼接、`+=` 复合赋值（原值 + 右侧）都摊开。
  List<Object> _pieces(Expression e) => switch (e) {
    ParenthesizedExpression(:final Expression expression) => _pieces(
      expression,
    ),
    SimpleStringLiteral(:final String value) => <Object>[
      if (value.isNotEmpty) value,
    ],
    AdjacentStrings(:final NodeList<StringLiteral> strings) => <Object>[
      for (final StringLiteral s in strings) ..._pieces(s),
    ],
    StringInterpolation(:final NodeList<InterpolationElement> elements) =>
      <Object>[
        for (final InterpolationElement x in elements)
          ...switch (x) {
            InterpolationString(:final String value) => <Object>[
              if (value.isNotEmpty) value,
            ],
            InterpolationExpression(:final Expression expression) => _pieces(
              expression,
            ),
          },
      ],
    BinaryExpression() when e.operator.lexeme == '+' => <Object>[
      ..._pieces(e.leftOperand),
      ..._pieces(e.rightOperand),
    ],
    AssignmentExpression() when e.operator.lexeme == '+=' => <Object>[
      ..._pieces(e.leftHandSide),
      ..._pieces(e.rightHandSide),
    ],
    // `buf.toString()`：StringBuffer 按追加顺序摊开。
    MethodInvocation(:final SimpleIdentifier methodName)
        when methodName.name == 'toString' =>
      _bufferPieces(receiverOf(e)) ?? <Object>[e],
    _ => <Object>[e],
  };

  /// 正在摊开的 StringBuffer（防 `b.write(b.toString())` 这种自引用无限展开）。
  final Set<AstNode> _expandingBuffers = <AstNode>{};

  /// [buffer] 是 StringBuffer 时它按追加顺序摊平的片段：级联
  /// （`StringBuffer()..write(a)..write('/')`），或取值全是 StringBuffer 构造 / 对它的
  /// `write` 调用的变量（按源码顺序）；不是 StringBuffer 是 null。
  List<Object>? _bufferPieces(Expression? buffer) {
    if (buffer == null) return null;
    final Expression b = buffer.unParenthesized;
    if (!_expandingBuffers.add(b)) return null;
    try {
      if (b is SimpleIdentifier) {
        final List<List<Object>?> parts = <List<Object>?>[
          for (final Expression v in valuesOf(b)) _writePieces(v),
        ];
        if (parts.isEmpty || parts.any((List<Object>? x) => x == null)) {
          return null;
        }
        return <Object>[for (final List<Object>? x in parts) ...x!];
      }
      return _writePieces(b);
    } finally {
      _expandingBuffers.remove(b);
    }
  }

  /// StringBuffer 的一个取值贡献的片段：构造（首个实参）、级联（目标 + 各段 write）、
  /// `write` 调用（实参）；不是这几种是 null。
  List<Object>? _writePieces(Expression v) {
    final Expression x = v.unParenthesized;
    switch (x) {
      case CascadeExpression(
        :final Expression target,
        :final NodeList<Expression> cascadeSections,
      ):
        final List<Object>? head = _writePieces(target);
        if (head == null) return null;
        return <Object>[
          ...head,
          for (final Expression s in cascadeSections)
            if (s is MethodInvocation &&
                _bufferWrites.contains(s.methodName.name) &&
                s.argumentList.arguments.isNotEmpty)
              ..._pieces(s.argumentList.arguments.first.argumentExpression),
        ];
      case MethodInvocation(:final SimpleIdentifier methodName)
          when _bufferWrites.contains(methodName.name) ||
              methodName.name == 'StringBuffer':
        final List<Argument> args = x.argumentList.arguments;
        return args.isEmpty
            ? <Object>[]
            : _pieces(args.first.argumentExpression);
      case InstanceCreationExpression()
          when x.constructorName.type.name.lexeme == 'StringBuffer':
        final List<Argument> args = x.argumentList.arguments;
        return args.isEmpty
            ? <Object>[]
            : _pieces(args.first.argumentExpression);
      default:
        return null;
    }
  }

  /// [e] 是「非常量的值 + 分隔符」：摊平后（[_pieces]）某个非常量的值后面紧跟着以
  /// 分隔符起头的片段——字面量 `/` / `\`、分隔符表达式（`p.separator`、
  /// `Platform.pathSeparator`），或取值以它们起头的变量（`const sep = '/'`）。插值
  /// （`'$bookPath${Platform.pathSeparator}'`）与拼接（`bookPath + p.separator`、
  /// `r += '/'`）同一条判据。
  bool isValuePlusSeparator(Expression e) {
    final List<Object> pieces = _pieces(e);
    for (int i = 0; i + 1 < pieces.length; i++) {
      final Object a = pieces[i];
      if (a is Expression &&
          !isConstantValue(a) &&
          _leadsWithSeparator(pieces[i + 1], <AstNode>{})) {
        return true;
      }
    }
    return false;
  }

  bool _leadsWithSeparator(Object piece, Set<AstNode> seen) {
    if (piece is String) return _startsWithSlash(piece);
    final Expression e = piece as Expression;
    if (!seen.add(e)) return false;
    if (_isSeparator(e) || _isSeparatorLike(e)) return true;
    final List<Object> pieces = _pieces(e);
    if (pieces.length != 1 || !identical(pieces.single, e)) {
      return pieces.isNotEmpty && _leadsWithSeparator(pieces.first, seen);
    }
    return e is SimpleIdentifier &&
        valuesOf(e).any((Expression v) => _leadsWithSeparator(v, seen));
  }

  /// [e] 是值为硬编码绝对路径的常量（[_absoluteRootText]）。
  bool isAbsoluteRootConstant(Expression e) {
    final String? text = _constantText(e, <AstNode>{});
    return text != null && _absoluteRootText.hasMatch(text);
  }

  /// [e] 能在本文件里算出来的字符串值（字面量、插值 / 拼接全是可算片段、只有一个
  /// 取值的变量）；算不出来是 null。
  String? _constantText(Expression e, Set<AstNode> seen) {
    if (!seen.add(e)) return null;
    final List<Object> pieces = _pieces(e);
    if (pieces.length == 1 && identical(pieces.single, e)) {
      if (e is! SimpleIdentifier) return null;
      final List<Expression> values = valuesOf(e);
      return values.length == 1 ? _constantText(values.single, seen) : null;
    }
    final StringBuffer buf = StringBuffer();
    for (final Object piece in pieces) {
      final String? text = piece is String
          ? piece
          : _constantText(piece as Expression, seen);
      if (text == null) return null;
      buf.write(text);
    }
    return buf.toString();
  }

  /// [e] 的值恒是常量：字面量（插值里也全是常量）、常量名，或全部来源都是常量的变量。
  bool isConstantValue(Expression e) => _constantValue(e, <AstNode>{});

  bool _constantValue(Expression e, Set<AstNode> seen) {
    if (!seen.add(e)) return true;
    switch (e) {
      case ParenthesizedExpression(:final Expression expression):
        return _constantValue(expression, seen);
      case StringInterpolation(:final NodeList<InterpolationElement> elements):
        return elements.every(
          (InterpolationElement x) =>
              x is! InterpolationExpression ||
              _constantValue(x.expression, seen),
        );
      case Literal():
        return true;
      case AssignmentExpression():
        return _constantValue(e.leftHandSide, seen) &&
            _constantValue(e.rightHandSide, seen);
      case SimpleIdentifier():
        if (_isConstant(e)) return true;
        final List<Expression> values = valuesOf(e);
        return values.isNotEmpty &&
            values.every((Expression v) => _constantValue(v, seen));
      default:
        return _isConstant(e);
    }
  }

  /// 名字层面的常量：字面量、`k` 开头 / 全大写的名字、本文件声明为 `const` 的名字。
  /// `类型.成员` / `前缀.成员` 只看成员名——`AppPaths.booksPath` 这种首字母大写前缀下
  /// 的静态 getter 不是常量，本文件看不到它的 const 声明就不认。
  bool _isConstant(Expression e) => switch (e) {
    Literal() => true,
    SimpleIdentifier(:final String name) =>
      _constantName.hasMatch(name) || constNames.contains(name),
    PrefixedIdentifier(:final SimpleIdentifier identifier) => _isConstant(
      identifier,
    ),
    ParenthesizedExpression(:final Expression expression) => _isConstant(
      expression,
    ),
    _ => false,
  };
}

/// 赋值（`=`）记右侧；复合赋值（`+=`、`??=` …）记整个赋值表达式，新值由原值与右侧
/// 共同构成（[_ValueFlow] 对它两侧都追）。
Expression _assignedValue(AssignmentExpression node) =>
    node.operator.lexeme == '=' ? node.rightHandSide : node;

/// 一层函数体里 [name] 的局部声明与改写。
final class _LocalScan extends RecursiveAstVisitor<void> {
  _LocalScan(this.name);

  final String name;
  bool declared = false;
  final List<Expression> values = <Expression>[];

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    if (node.name.lexeme == name) {
      declared = true;
      final Expression? init = node.initializer;
      if (init != null) values.add(init);
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    if (node.name.lexeme == name) declared = true;
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    if (node.name.lexeme == name) declared = true;
    super.visitDeclaredVariablePattern(node);
  }

  @override
  void visitPatternVariableDeclaration(PatternVariableDeclaration node) {
    _bind(node.pattern, node.expression);
    super.visitPatternVariableDeclaration(node);
  }

  @override
  void visitPatternAssignment(PatternAssignment node) {
    _bind(node.pattern, node.expression);
    super.visitPatternAssignment(node);
  }

  /// 解构（`final (ra, _) = (p.canonicalize(x), 0)`、`(a, b) = …`）：按结构把右侧
  /// 对应位置的表达式记为 [name] 的取值；右侧不是同形的记录 / 列表字面量时，整个右侧
  /// 都算它的来源。
  void _bind(DartPattern pattern, Expression value) {
    switch (pattern) {
      case DeclaredVariablePattern() when pattern.name.lexeme == name:
        values.add(value);
      case AssignedVariablePattern() when pattern.name.lexeme == name:
        values.add(value);
      case ParenthesizedPattern(pattern: final DartPattern inner):
        _bind(inner, value);
      case CastPattern(pattern: final DartPattern inner):
        _bind(inner, value);
      case NullCheckPattern(pattern: final DartPattern inner):
        _bind(inner, value);
      case NullAssertPattern(pattern: final DartPattern inner):
        _bind(inner, value);
      case RecordPattern(:final NodeList<PatternField> fields):
        final Expression v = value.unParenthesized;
        final List<Expression> positional = <Expression>[
          if (v is RecordLiteral)
            for (final RecordLiteralField f in v.fields)
              if (f is! RecordLiteralNamedField) f.fieldExpression,
        ];
        int index = 0;
        for (final PatternField f in fields) {
          Expression? matched;
          if (v is RecordLiteral) {
            if (f.name == null) {
              matched = index < positional.length ? positional[index] : null;
              index++;
            } else {
              for (final RecordLiteralField x in v.fields) {
                if (x is RecordLiteralNamedField &&
                    x.name.lexeme == f.effectiveName) {
                  matched = x.fieldExpression;
                }
              }
            }
          }
          _bind(f.pattern, matched ?? value);
        }
      case ListPattern(:final NodeList<ListPatternElement> elements):
        final Expression v = value.unParenthesized;
        final bool sameShape =
            v is ListLiteral &&
            v.elements.length == elements.length &&
            v.elements.every((CollectionElement x) => x is Expression) &&
            elements.every((ListPatternElement x) => x is DartPattern);
        for (int i = 0; i < elements.length; i++) {
          final ListPatternElement el = elements[i];
          if (el is! DartPattern) continue;
          _bind(
            el,
            sameShape ? (v as ListLiteral).elements[i] as Expression : value,
          );
        }
      case ObjectPattern(:final NodeList<PatternField> fields):
        for (final PatternField f in fields) {
          _bind(f.pattern, value);
        }
      default:
        break;
    }
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Expression lhs = node.leftHandSide;
    if (lhs is SimpleIdentifier && lhs.name == name) {
      values.add(_assignedValue(node));
    }
    super.visitAssignmentExpression(node);
  }

  // `buf.write(x)` / `buf..write(x)`：追加的内容也是 buf 的一个取值。
  @override
  void visitMethodInvocation(MethodInvocation node) {
    final Expression? r = receiverOf(node);
    if (_bufferWrites.contains(node.methodName.name) &&
        r is SimpleIdentifier &&
        r.name == name) {
      values.add(node);
    }
    super.visitMethodInvocation(node);
  }
}

/// 函数体返回的表达式（`=> e`、`return e;`；不进嵌套的函数字面量）。
List<Expression> _returnedExpressions(FunctionBody body) {
  if (body is ExpressionFunctionBody) return <Expression>[body.expression];
  final _ReturnScan scan = _ReturnScan();
  body.visitChildren(scan);
  return scan.values;
}

final class _ReturnScan extends RecursiveAstVisitor<void> {
  final List<Expression> values = <Expression>[];

  @override
  void visitReturnStatement(ReturnStatement node) {
    final Expression? e = node.expression;
    if (e != null) values.add(e);
    super.visitReturnStatement(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}
}

/// 收字段 / 顶层变量的初值、getter 的返回值与全文件对它们的改写、本文件的 `const`
/// 名字。
final class _DeclarationIndex extends RecursiveAstVisitor<void> {
  _DeclarationIndex(this.flow);

  final _ValueFlow flow;

  void _add(String name, Expression value) =>
      flow.unitValues.putIfAbsent(name, () => <Expression>[]).add(value);

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final AstNode? list = node.parent;
    if (list is VariableDeclarationList && list.isConst) {
      flow.constNames.add(node.name.lexeme);
    }
    final AstNode? owner = list?.parent;
    final Expression? init = node.initializer;
    if (init != null &&
        (owner is FieldDeclaration || owner is TopLevelVariableDeclaration)) {
      _add(node.name.lexeme, init);
    }
    super.visitVariableDeclaration(node);
  }

  /// 本文件声明的函数 / 方法的返回值：getter（`String get _canon => …`）读起来就是字段，
  /// 记进 [_ValueFlow.unitValues]；普通函数 / 方法（`String canon(String d) => …`）
  /// 记进 [_ValueFlow.unitFunctions]，调用处取它的返回值。setter 不产出值。
  void _addReturns(String name, FunctionBody body, {required bool getter}) {
    final Map<String, List<Expression>> target = getter
        ? flow.unitValues
        : flow.unitFunctions;
    target
        .putIfAbsent(name, () => <Expression>[])
        .addAll(_returnedExpressions(body));
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (!node.isSetter) {
      _addReturns(node.name.lexeme, node.body, getter: node.isGetter);
    }
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (!node.isSetter) {
      _addReturns(
        node.name.lexeme,
        node.functionExpression.body,
        getter: node.isGetter,
      );
    }
    super.visitFunctionDeclaration(node);
  }

  // `buf.write(x)` / `this.buf.write(x)`：字段 StringBuffer 的追加内容也是它的取值。
  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_bufferWrites.contains(node.methodName.name)) {
      final Expression? r = receiverOf(node);
      final String? name = switch (r) {
        SimpleIdentifier(:final String name) => name,
        PropertyAccess(:final SimpleIdentifier propertyName)
            when receiverOf(r) is ThisExpression =>
          propertyName.name,
        _ => null,
      };
      if (name != null) _add(name, node);
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final Expression lhs = node.leftHandSide;
    final String? name = switch (lhs) {
      SimpleIdentifier(:final String name) => name,
      PropertyAccess(:final SimpleIdentifier propertyName)
          when receiverOf(lhs) is ThisExpression =>
        propertyName.name,
      _ => null,
    };
    if (name != null) _add(name, _assignedValue(node));
    super.visitAssignmentExpression(node);
  }

  @override
  void visitConstructorFieldInitializer(ConstructorFieldInitializer node) {
    _add(node.fieldName.name, node.expression);
    super.visitConstructorFieldInitializer(node);
  }
}
