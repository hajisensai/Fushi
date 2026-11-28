import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/source_guard.dart';

/// 守卫：登记表（`native/crates.json`）里 `required: always` 的原生库，Dart 侧不得把「加载失败」
/// 变成一种可运行的状态（拍板台 design-arch-b1-native-no-fallback）。
///
/// 背景：登记表把 fushi_p2p / fushi_fsrs 定成硬依赖之后，`FushiP2p.tryLoad` / `FushiFsrs.tryLoad`
/// 仍然「加载失败返回 null、isAvailable=false」，调用方再按可用性分支出一整套降级界面——构建期硬依赖、
/// 运行期可降级的双轨。删掉之后靠这里挡住同类写法再长出来。
///
/// 不是手抄清单：哪些库算数只读登记表，绑定文件靠「在该库的 Dart 包里调 `DynamicLibrary`」或
/// 「调 `DynamicLibrary` 且写着该库的产物名」认出来，三条规则都按结构判：
///
/// 1. **没有可空的加载入口**：绑定类（绑定文件里类体提到 `DynamicLibrary` 的类：库句柄、符号表）不得
///    作为可空返回类型出现在该库 Dart 包的任何函数 / getter 上（`static FushiP2p? tryLoad(`、
///    `FushiFsrs? get instance`）。入口非空之后，下游的 `?.` / `== null` 由分析器直接判死代码。
/// 2. **绑定文件里不吞加载异常**：`try` 体里碰了 `DynamicLibrary` 或绑定类的构造，对应的 `on` / `catch`
///    处理块不得 `return null` / `return false` / 赋 null。逐个候选路径「记下原因、试下一个、最后抛」
///    不受影响。
/// 3. **下游不吞加载异常**：加载异常类型（绑定文件里声明、并且在「开库 / 绑符号」的那个成员里抛出的
///    类型；同文件里的业务异常不算）在 app 与各包的任何 `on <类型>` 处理块里都必须接着抛
///    （`throw` / `rethrow`），或原样转交给别的 isolate / Future（`.send(` / `completeError(` /
///    重新构造同类型）。直接包住加载入口（`X.instance` / `X.load(` / `X.require(`）的 `on Object` /
///    裸 `catch` 同样算。
///
/// 登记表里某平台没列的库（那个平台确实没有它）不在此列：判据是登记表，不是这里。
void main() {
  // 测试 cwd 是 `fushi/`。
  final String repo = p.normalize(p.absolute('..'));
  final List<_AlwaysCrate> crates = _alwaysCrates(repo);
  final Map<String, String> sources = _dartSources(repo);
  final _Scan scan = _Scan.of(crates, sources);

  test('规模哨兵：登记表、绑定文件、异常类型都认出来了', () {
    expect(
      crates.map((_AlwaysCrate c) => c.name),
      containsAll(<String>[
        'fushi_compute',
        'fushi_fsrs',
        'fushi_p2p',
        'fushi_web_core',
      ]),
    );
    expect(sources.length, greaterThan(2000));
    for (final _AlwaysCrate c in crates) {
      if (c.dartPackage == null) continue;
      expect(
        scan.loaderFiles[c.name],
        isNotEmpty,
        reason: '${c.name}: ${c.dartPackage}/lib 里没找到调 DynamicLibrary 的绑定文件',
      );
    }
    expect(
      scan.errorTypes,
      containsAll(<String>[
        'FushiComputeUnavailableError',
        'FushiFsrsUnavailableError',
        'FushiP2pUnavailableError',
        'FushiWebCoreLibraryMissing',
      ]),
    );
    expect(scan.handlersSeen, greaterThan(20));
  });

  test('① 绑定类不作为可空返回类型：没有 tryLoad / 可空 instance 这类加载入口', () {
    final List<String> fresh = <String>[
      for (final _Finding f in scan.nullableEntries)
        if (!_knownLoaderSwallows.containsKey(f.file)) '$f',
    ];
    expect(fresh, isEmpty, reason: fresh.join('\n'));
  });

  test('② 绑定文件里的加载异常不变成 null / false', () {
    final List<String> fresh = <String>[
      for (final _Finding f in scan.loaderSwallows)
        if (!_knownLoaderSwallows.containsKey(f.file)) '$f',
    ];
    expect(fresh, isEmpty, reason: fresh.join('\n'));
  });

  test('③ 下游接到加载异常必须接着抛或原样转交', () {
    expect(
      scan.downstreamSwallows.map((_Finding f) => '$f'),
      isEmpty,
      reason: scan.downstreamSwallows.join('\n'),
    );
  });

  test('已登记的遗留只减不增：登记的每一条都还在，修掉就得从表里删', () {
    final Set<String> still = <String>{
      for (final _Finding f in scan.loaderSwallows) f.file,
    };
    for (final String file in _knownLoaderSwallows.keys) {
      expect(
        still,
        contains(file),
        reason: '$file 已经不吞加载异常了，从 _knownLoaderSwallows 里删掉',
      );
    }
  });

  group('规则自检（喂被删掉的旧写法，必须判红）', () {
    const _AlwaysCrate crate = _AlwaysCrate(
      'fushi_demo',
      'packages/fushi_demo',
      <String>{'fushi_demo.dll'},
    );
    _Scan run(Map<String, String> files) =>
        _Scan.of(<_AlwaysCrate>[crate], files);

    test('tryLoad 返回可空句柄', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': '''
class FushiDemo {
  static FushiDemo? get instance => _default ??= tryLoad();
  static FushiDemo? _default;
  static FushiDemo? tryLoad({String? libraryPath}) {
    try {
      return FushiDemo._(DynamicLibrary.open('fushi_demo.dll'));
    } on ArgumentError {
      return null;
    }
  }
}
''',
      });
      expect(s.nullableEntries, hasLength(2));
      expect(s.loaderSwallows, hasLength(1));
    });

    test('下游把加载异常接成「不可用」/ 包住加载入口的裸 catch', () {
      final _Scan s = run(<String, String>{
        'packages/fushi_demo/lib/src/demo_library.dart': '''
final class FushiDemoUnavailableError extends Error {}
class FushiDemo {
  static FushiDemo get instance => load();
  static FushiDemo load() {
    final List<String> attempts = <String>[];
    try {
      return FushiDemo._(DynamicLibrary.open('fushi_demo.dll'));
    } on ArgumentError catch (e) {
      attempts.add('\$e');
    }
    throw FushiDemoUnavailableError();
  }
}
''',
        'fushi/lib/src/demo_user.dart': '''
bool get isSupported {
  try {
    FushiDemo.instance;
    return true;
  } on FushiDemoUnavailableError {
    return false;
  }
}
Object? engine() {
  try {
    return FushiDemo.load();
  } catch (e) {
    return null;
  }
}
void forward(SendPort port) {
  try {
    FushiDemo.instance;
  } on FushiDemoUnavailableError catch (e) {
    port.send(<String>['unavailable', '\$e']);
  }
}
''',
      });
      expect(s.nullableEntries, isEmpty);
      expect(s.loaderSwallows, isEmpty);
      expect(s.downstreamSwallows.map((_Finding f) => f.what), <String>[
        'on FushiDemoUnavailableError',
        'catch',
      ]);
    });

    test('没有 Dart 包的库：按产物名认绑定文件', () {
      final _Scan s = _Scan.of(
        <_AlwaysCrate>[
          const _AlwaysCrate('fushi_raw', null, <String>{'libraw.dll'}),
        ],
        <String, String>{
          'fushi/lib/src/raw_module.dart': '''
Object? load() {
  try {
    return DynamicLibrary.open('libraw.dll');
  } on Object {
    return null;
  }
}
''',
        },
      );
      expect(s.loaderSwallows.single.file, 'fushi/lib/src/raw_module.dart');
    });
  });
}

/// 还没收掉的同类遗留（文件 → 为什么还在）。只减不增；新增一律按上面三条判红。
///
/// - `bluray_aacs_module.dart`：fushi_aacs 在登记表里是 windows / macos `always`，这个加载点同时服务
///   Android（`libfushi_aacs.so`，登记表没列 Android）。把它改成「登记表列了的平台抛、没列的平台不加载」
///   需要先把 Android 那份登记进表（或确认它不该随包），已上拍板台，不在本守卫里按平台手抄判据。
const Map<String, String> _knownLoaderSwallows = <String, String>{
  'fushi/lib/src/media/video/bluray_aacs_module.dart':
      'fushi_aacs：Android 那份不在登记表，待拍板后按登记表口径收掉',
};

final class _AlwaysCrate {
  const _AlwaysCrate(this.name, this.dartPackage, this.artifacts);

  final String name;
  final String? dartPackage;

  /// `required: always` 的平台上的产物文件名。
  final Set<String> artifacts;
}

List<_AlwaysCrate> _alwaysCrates(String repo) {
  final Map<String, Object?> registry =
      jsonDecode(File(p.join(repo, 'native', 'crates.json')).readAsStringSync())
          as Map<String, Object?>;
  final List<_AlwaysCrate> out = <_AlwaysCrate>[];
  for (final Object? raw in registry['crates']! as List<Object?>) {
    final Map<String, Object?> crate = raw! as Map<String, Object?>;
    final Set<String> artifacts = <String>{};
    bool always = false;
    for (final Object? e
        in ((crate['platforms'] as Map<String, Object?>?) ??
                <String, Object?>{})
            .values) {
      final Map<String, Object?> platform = e! as Map<String, Object?>;
      if (platform['required'] != 'always') continue;
      always = true;
      final Object? artifact = platform['artifact'];
      // 目录形态的产物（`galgame helper dist`）不是一个能 dlopen 的文件名。
      if (artifact is String && !artifact.contains(' ')) {
        artifacts.add(artifact);
      }
    }
    if (!always) continue;
    out.add(
      _AlwaysCrate(
        crate['name']! as String,
        crate['dart_package'] as String?,
        artifacts,
      ),
    );
  }
  return out;
}

/// app 与各包的产品代码（仓库相对路径 → 源码）。生成文件不看。
Map<String, String> _dartSources(String repo) {
  final List<Directory> roots = <Directory>[
    Directory(p.join(repo, 'fushi', 'lib')),
    for (final Directory pkg in Directory(
      p.join(repo, 'packages'),
    ).listSync().whereType<Directory>())
      for (final String sub in const <String>['lib', 'bin'])
        Directory(p.join(pkg.path, sub)),
  ];
  final Map<String, String> out = <String, String>{};
  for (final Directory root in roots) {
    if (!root.existsSync()) continue;
    for (final File f in root.listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || f.path.endsWith('.g.dart')) continue;
      out[p.relative(f.path, from: repo).replaceAll(r'\', '/')] = f
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
    }
  }
  return out;
}

final class _Finding {
  _Finding(this.file, this.line, this.what);

  final String file;
  final int line;
  final String what;

  @override
  String toString() => '$file:$line  $what';
}

final class _Handler {
  _Handler(this.clause, this.type, this.body, this.offset);

  /// `on X` / `catch`。
  final String clause;

  /// `on` 后面的类型；裸 `catch` 为 null。
  final String? type;
  final String body;
  final int offset;
}

final RegExp _dynamicLibrary = RegExp(
  r'\bDynamicLibrary\s*\.\s*(open|process)\s*\(',
);
final RegExp _classDecl = RegExp(r'\bclass\s+([A-Z]\w*)');
final RegExp _containerDecl = RegExp(r'\b(?:class|mixin|extension|enum)\b');
final RegExp _dynamicLibraryToken = RegExp(r'\bDynamicLibrary\b');

/// 「开库 / 绑符号」的成员：调 `DynamicLibrary.open/process`，或向库要符号。
final RegExp _loadsOrBinds = RegExp(
  r'\bDynamicLibrary\s*\.\s*(?:open|process)\s*\('
  r'|\.\s*lookup(?:Function)?\s*<'
  r'|\bprovidesSymbol\s*\(',
);
final RegExp _throwsType = RegExp(r'\bthrow\s+([A-Z]\w*)\s*[.(]');
final RegExp _swallowsInLoader = RegExp(
  r'\breturn\s+null\b|\breturn\s+false\b|=\s*null\s*;',
);
final RegExp _rethrows = RegExp(r'\b(?:throw|rethrow)\b');
final RegExp _forwards = RegExp(r'\.send\s*\(|\bcompleteError\s*\(');

final class _Scan {
  _Scan._();

  /// 库名 → 它的绑定文件。
  final Map<String, Set<String>> loaderFiles = <String, Set<String>>{};
  final Set<String> errorTypes = <String>{};
  final List<_Finding> nullableEntries = <_Finding>[];
  final List<_Finding> loaderSwallows = <_Finding>[];
  final List<_Finding> downstreamSwallows = <_Finding>[];
  int handlersSeen = 0;

  static _Scan of(List<_AlwaysCrate> crates, Map<String, String> sources) {
    final _Scan scan = _Scan._();
    // 结构扫描用的掩码（注释与串内容都抹掉）；认产物名用只抹注释的那份。
    final Map<String, String> code = <String, String>{
      for (final MapEntry<String, String> e in sources.entries)
        e.key: maskCommentsAndStrings(e.value),
    };
    final Set<String> loaderClasses = <String>{};
    final Set<String> allLoaders = <String>{};
    for (final _AlwaysCrate crate in crates) {
      final Set<String> files = <String>{};
      for (final MapEntry<String, String> e in code.entries) {
        if (!_dynamicLibrary.hasMatch(e.value)) continue;
        final bool inPackage =
            crate.dartPackage != null &&
            e.key.startsWith('${crate.dartPackage}/lib/');
        final String withStrings = maskComments(sources[e.key]!);
        if (inPackage || crate.artifacts.any(withStrings.contains)) {
          files.add(e.key);
        }
      }
      scan.loaderFiles[crate.name] = files;
      allLoaders.addAll(files);
      // 绑定类 = 类体提到 DynamicLibrary 的类；加载异常 = 绑定文件里声明、且在开库 / 绑符号的成员里
      // 抛出的类型。同一个文件里的业务类 / 业务异常（`SrsCoreException` 之类）两边都不算。
      final Set<String> classes = <String>{};
      final Set<String> declared = <String>{};
      final Set<String> thrownWhileLoading = <String>{};
      for (final String f in files) {
        final String src = code[f]!;
        for (final RegExpMatch m in _classDecl.allMatches(src)) {
          declared.add(m[1]!);
        }
        for (final (String header, String body) in _braceBlocks(src)) {
          final List<String> members;
          if (_containerDecl.hasMatch(header)) {
            final String? name = _classDecl.firstMatch(header)?.group(1);
            if (name != null && _dynamicLibraryToken.hasMatch(body)) {
              classes.add(name);
            }
            members = <String>[
              for (final (String _, String member) in _braceBlocks(body))
                member,
            ];
          } else {
            members = <String>[body];
          }
          for (final String member in members) {
            if (!_loadsOrBinds.hasMatch(member)) continue;
            for (final RegExpMatch m in _throwsType.allMatches(member)) {
              thrownWhileLoading.add(m[1]!);
            }
          }
        }
      }
      loaderClasses.addAll(classes);
      scan.errorTypes.addAll(thrownWhileLoading.intersection(declared));
      // ① 可空返回类型：本库 Dart 包内（没有包的库就看绑定文件自己）。
      if (classes.isEmpty) continue;
      final RegExp nullableReturn = RegExp(
        '\\b(${classes.map(RegExp.escape).join('|')})\\?\\s+(?:get\\s+)?'
        r'[A-Za-z_]\w*\s*(?:\(|=>|\{)',
      );
      for (final MapEntry<String, String> e in code.entries) {
        final bool inScope = crate.dartPackage != null
            ? e.key.startsWith('${crate.dartPackage}/lib/')
            : files.contains(e.key);
        if (!inScope) continue;
        for (final RegExpMatch m in nullableReturn.allMatches(e.value)) {
          scan.nullableEntries.add(
            _Finding(
              e.key,
              _lineOf(e.value, m.start),
              e.value.substring(m.start, m.end).replaceAll(RegExp(r'\s+'), ' '),
            ),
          );
        }
      }
    }
    final RegExp constructsLoader = loaderClasses.isEmpty
        ? RegExp(r'(?!)')
        : RegExp(
            '\\b(?:${loaderClasses.map(RegExp.escape).join('|')})'
            r'(?:\s*\.\s*_?\w*)?\s*\(',
          );
    final RegExp loaderEntry = loaderClasses.isEmpty
        ? RegExp(r'(?!)')
        : RegExp(
            '\\b(?:${loaderClasses.map(RegExp.escape).join('|')})'
            r'\s*\.\s*(?:instance\b|load\s*\(|require\s*\()',
          );
    for (final MapEntry<String, String> e in code.entries) {
      for (final (String tryBody, List<_Handler> handlers) in _tryBlocks(
        e.value,
      )) {
        scan.handlersSeen += handlers.length;
        final bool loads =
            _dynamicLibrary.hasMatch(tryBody) ||
            constructsLoader.hasMatch(tryBody);
        for (final _Handler h in handlers) {
          final int line = _lineOf(e.value, h.offset);
          // ② 绑定文件里：加载 / 绑符号的 try 不把失败变成 null / false。
          if (allLoaders.contains(e.key) &&
              loads &&
              _swallowsInLoader.hasMatch(h.body)) {
            scan.loaderSwallows.add(_Finding(e.key, line, h.clause));
            continue;
          }
          // ③ 下游：点名接加载异常，或用兜底子句直接包住加载入口。
          final bool named = h.type != null && scan.errorTypes.contains(h.type);
          final bool catchAllAroundEntry =
              (h.type == null || h.type == 'Object' || h.type == 'Error') &&
              loaderEntry.hasMatch(tryBody);
          if (!named && !catchAllAroundEntry) continue;
          final bool passesOn =
              _rethrows.hasMatch(h.body) ||
              _forwards.hasMatch(h.body) ||
              (named && RegExp('\\b${h.type}\\s*\\(').hasMatch(h.body));
          if (!passesOn) {
            scan.downstreamSwallows.add(_Finding(e.key, line, h.clause));
          }
        }
      }
    }
    return scan;
  }
}

int _lineOf(String source, int offset) =>
    '\n'.allMatches(source.substring(0, offset)).length + 1;

/// [open] 处是 `{`，返回与它配对的 `}` 的下标（[code] 已掩掉注释与串）。
int _matchBrace(String code, int open) {
  int depth = 0;
  for (int i = open; i < code.length; i++) {
    final String c = code[i];
    if (c == '{') depth++;
    if (c == '}' && --depth == 0) return i;
  }
  throw StateError('花括号不配对（下标 $open）');
}

/// [code] 最外层的每个花括号块：(块前到上一个块 / 分号为止的声明头, 块体)。
Iterable<(String, String)> _braceBlocks(String code) sync* {
  int headerStart = 0;
  int i = 0;
  while (i < code.length) {
    final String c = code[i];
    if (c == ';') {
      headerStart = i + 1;
    } else if (c == '{') {
      final int close = _matchBrace(code, i);
      yield (code.substring(headerStart, i), code.substring(i + 1, close));
      i = close;
      headerStart = close + 1;
    }
    i++;
  }
}

final RegExp _tryStart = RegExp(r'\btry\s*\{');
final RegExp _onClause = RegExp(
  r'\s*on\s+([A-Za-z_][\w.]*)(?:<[^{]*?>)?\??\s*(?:catch\s*\([^)]*\)\s*)?\{',
);
final RegExp _catchClause = RegExp(r'\s*catch\s*\([^)]*\)\s*\{');
final RegExp _finallyClause = RegExp(r'\s*finally\s*\{');

/// 源码里的每个 `try`：try 体 + 它的各个处理块。
Iterable<(String, List<_Handler>)> _tryBlocks(String code) sync* {
  for (final RegExpMatch t in _tryStart.allMatches(code)) {
    final int open = t.end - 1;
    final int close = _matchBrace(code, open);
    final String body = code.substring(open + 1, close);
    final List<_Handler> handlers = <_Handler>[];
    int at = close + 1;
    while (true) {
      final Match? on = _onClause.matchAsPrefix(code, at);
      final Match? bare = on == null
          ? _catchClause.matchAsPrefix(code, at)
          : null;
      final Match? clause = on ?? bare;
      if (clause == null) break;
      final int hOpen = clause.end - 1;
      final int hClose = _matchBrace(code, hOpen);
      final String? type = on?.group(1)?.split('.').last;
      handlers.add(
        _Handler(
          type == null ? 'catch' : 'on $type',
          type,
          code.substring(hOpen + 1, hClose),
          clause.start +
              (clause.group(0)!.length - clause.group(0)!.trimLeft().length),
        ),
      );
      at = hClose + 1;
    }
    final Match? fin = _finallyClause.matchAsPrefix(code, at);
    if (handlers.isEmpty && fin == null) continue;
    yield (body, handlers);
  }
}
