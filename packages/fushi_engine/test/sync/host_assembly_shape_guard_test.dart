import 'dart:io';

import 'package:test/test.dart';

/// 架构重构 A3 / A4：「可以不给」的依赖只有 `HostSlot` 一种写法。
///
/// 标了 `@hostAssembly` 的类（装配对象、模块表、各自持有依赖的模块类、互联运行时）按形状守：
///
/// - 每个构造器的每个参数都是 `required`、类型不可空、没有缺省值；
/// - 没有工厂构造器（`.partial` 这类「只给用得到的」入口只许出现在测试目录）；
/// - 没有可空的 `final` 字段、没有 setter、没有公开的可写字段。
///
/// 以前的守卫只认「`final HostSlot<…>` 字段都进了槽位表」，按老办法加一个可空可选钩子
/// （`this.sneakyHook` / `final Foo? sneakyModule`）一条都不红。现在按标记找类，不逐个点名；下面那张
/// 「必须标」的清单防的是有人把标记摘掉。
String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

Iterable<File> _dartFiles(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'));

/// 去掉整行注释（文档注释里会出现示例代码与花括号）。
String _withoutCommentLines(String source) => source
    .split('\n')
    .map((String l) => l.trimLeft().startsWith('//') ? '' : l)
    .join('\n');

/// 从 [open]（一个左括号 / 左花括号的下标）起取到与之配对的那个右括号为止，返回括号里的文本。
String _balanced(String source, int open) {
  const Map<String, String> pairs = <String, String>{'(': ')', '{': '}'};
  final String opener = source[open];
  final String closer = pairs[opener]!;
  int depth = 0;
  for (int i = open; i < source.length; i++) {
    if (source[i] == opener) depth++;
    if (source[i] == closer) {
      depth--;
      if (depth == 0) return source.substring(open + 1, i);
    }
  }
  fail('括号没配上（下标 $open）');
}

/// 把参数表按顶层逗号切开（泛型 / 函数类型 / 花括号里的逗号不算）。
List<String> _topLevelParameters(String list) {
  final String body = list.trim();
  final String inner = body.startsWith('{')
      ? body.substring(1, body.lastIndexOf('}'))
      : body;
  final List<String> out = <String>[];
  final StringBuffer current = StringBuffer();
  int depth = 0;
  for (int i = 0; i < inner.length; i++) {
    final String c = inner[i];
    if (c == '(' || c == '<' || c == '{') depth++;
    if (c == ')' || c == '>' || c == '}') depth--;
    if (c == ',' && depth == 0) {
      out.add(current.toString().trim());
      current.clear();
      continue;
    }
    current.write(c);
  }
  if (current.toString().trim().isNotEmpty) out.add(current.toString().trim());
  return out;
}

final class _AssemblyClass {
  _AssemblyClass(this.file, this.name, this.body);
  final String file;
  final String name;
  final String body;
}

List<_AssemblyClass> _assemblyClasses(Iterable<String> dirs) {
  final RegExp marked = RegExp(
    r'^@hostAssembly\n(?:abstract |final |base |sealed |interface )*class (\w+)[^{]*\{',
    multiLine: true,
  );
  final List<_AssemblyClass> out = <_AssemblyClass>[];
  for (final String dir in dirs) {
    for (final File f in _dartFiles(dir)) {
      final String source = _withoutCommentLines(_read(f.path));
      for (final RegExpMatch m in marked.allMatches(source)) {
        out.add(
          _AssemblyClass(
            f.path.replaceAll('\\', '/'),
            m.group(1)!,
            _balanced(source, m.end - 1),
          ),
        );
      }
    }
  }
  return out;
}

/// 一个装配类违反形状的地方（空 = 合规）。
List<String> _violations(_AssemblyClass c) {
  final List<String> out = <String>[];
  final String where = '${c.file} ${c.name}';
  final RegExp constructor = RegExp(
    '^  (?:const )?(factory )?${c.name}(\\.\\w+)?\\(',
    multiLine: true,
  );
  int constructors = 0;
  for (final RegExpMatch m in constructor.allMatches(c.body)) {
    constructors++;
    final String label = '$where${m.group(2) ?? ''}';
    if (m.group(1) != null) {
      out.add('$label：装配类不许有工厂构造器');
      continue;
    }
    for (final String parameter in _topLevelParameters(
      _balanced(c.body, m.end - 1),
    )) {
      if (!parameter.startsWith('required ')) {
        out.add('$label：参数必须 required：$parameter');
      }
      // 参数自己的类型可空 = 类型以 `?` 收尾、后面跟参数名（返回值 / 泛型实参里的 `?` 不算）。
      if (RegExp(r'\?\s+\w+$').hasMatch(parameter)) {
        out.add('$label：参数类型不许可空（可以不给的依赖用 HostSlot<T>）：$parameter');
      }
      if (parameter.contains('=')) {
        out.add('$label：参数不许有缺省值：$parameter');
      }
    }
  }
  if (constructors == 0) out.add('$where：没找到构造器');
  // 字段：类体第一层（缩进两格）的声明。
  for (final String line in c.body.split('\n')) {
    if (!line.startsWith('  ') || line.startsWith('   ')) continue;
    if (RegExp(r'^  (?:late )?final [^;=]*\?\s+\w+\s*[;=]').hasMatch(line)) {
      out.add('$where：不许有可空的 final 字段：${line.trim()}');
    }
    if (RegExp(r'^  set \w+|^  \w[\w<>,? ]* set \w+').hasMatch(line)) {
      out.add('$where：不许有 setter：${line.trim()}');
    }
    // 公开的可写字段：`Type name;` / `Type name = …;`，名字不以下划线开头、没有 final / static / const。
    if (RegExp(
          r'^  (?!final |late final |static |const |factory |return |@)'
          r'[A-Z][\w<>,?. ()]*\s+([a-z]\w*)\s*(;|= )',
        ).hasMatch(line) &&
        !line.contains('(') &&
        !line.contains(' get ')) {
      out.add('$where：不许有公开的可写字段：${line.trim()}');
    }
  }
  return out;
}

void main() {
  const List<String> dirs = <String>[
    'lib',
    '../fushi_server/lib',
    '../../fushi/lib',
  ];

  test('标了 @hostAssembly 的类：参数全 required、不可空、无缺省值，没有工厂 / 可空字段 / 写口', () {
    final List<_AssemblyClass> classes = _assemblyClasses(dirs);
    final Set<String> names = <String>{
      for (final _AssemblyClass c in classes) c.name,
    };
    // 必须标的那几个：摘掉标记即红。
    expect(
      names,
      containsAll(<String>[
        'FushiHostAssembly',
        'LibraryHostModules',
        'EngineHostBindings',
        'AppHostServices',
        'InterconnectHostRuntime',
        'LibraryHostContext',
        'LocalLibraryHostService',
        'LocalDictionaryLibraryHost',
        'LocalBookLibraryHost',
        'LocalPdfBookImportHost',
        'LocalMangaLibraryHost',
        'LocalAudioSourceLibraryHost',
        'LocalAudiobookLibraryHost',
        'LocalVideoLibraryHost',
        'LocalVideoMetadataHost',
        'LocalLibrarySyncStateHost',
        'LocalProfileTransferHost',
        'LocalLivePositionWriteHost',
        'OnlineLibraryHostEndpoint',
      ]),
    );
    final List<String> violations = <String>[
      for (final _AssemblyClass c in classes) ..._violations(c),
    ];
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test('守卫自己认得出老写法（可空可选钩子 / 可空模块 / 工厂 / 写口）', () {
    _AssemblyClass fake(String body) =>
        _AssemblyClass('fake.dart', 'Fake', body);
    expect(
      _violations(
        fake('''
  const Fake({required this.a, this.sneakyHook});
  final HostSlot<int> a;
  final Future<void> Function()? sneakyHook;
'''),
      ),
      hasLength(2),
      reason: '可选参数 + 可空字段',
    );
    expect(
      _violations(
        fake('''
  const Fake({required this.a, required this.sneakyModule});
  final HostSlot<int> a;
  final TagSyncHost? sneakyModule;
'''),
      ),
      hasLength(1),
      reason: '可空字段',
    );
    expect(
      _violations(
        fake('''
  const Fake({required this.a, required Foo? b, required int c = 1});
  factory Fake.partial({int? a}) => Fake(a: a);
  final HostSlot<int> a;
  set a(HostSlot<int> v) {}
  Foo hook;
'''),
      ),
      hasLength(5),
      reason: '可空参数、缺省值、工厂、setter、公开可写字段',
    );
    expect(
      _violations(
        fake('''
  const Fake({required this.a, required String Function() b}) : _b = b;
  const Fake.worker({required this.a}) : _b = _none;
  final HostSlot<int> a;
  final String? Function() _b;
  late final Foo module;
  Foo? _private;
  bool get ready => _private != null;
'''),
      ),
      isEmpty,
    );
  });

  test('lib 里没有「只给用得到的」测试入口：.partial / .probe 只在测试目录', () {
    final List<String> offenders = <String>[];
    final RegExp entry = RegExp(
      r'\b(LocalLibraryHostService|FushiHostAssembly|FushiSyncServer|'
      r'AppHostServices)\.partial\b|\bLibraryHostModules\.probe\b',
    );
    for (final String dir in dirs) {
      for (final File f in _dartFiles(dir)) {
        if (entry.hasMatch(_withoutCommentLines(_read(f.path)))) {
          offenders.add(f.path.replaceAll('\\', '/'));
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '生产装配只有逐个明说的主构造器；测试用 '
          'packages/fushi_engine/test/support/host_test_assembly.dart 的夹具',
    );
  });

  test('FushiSyncServer 上没有钩子写口：装配构造后不可改', () {
    final String server = _withoutCommentLines(
      _read('lib/sync/fushi_sync_server.dart'),
    );
    expect(
      RegExp(
        r'^  final FushiHostAssembly host;',
        multiLine: true,
      ).hasMatch(server),
      isTrue,
      reason: 'server 的装配必须是 final 字段',
    );
    final RegExp hookSetter = RegExp(
      r'^  set \w+\((?:Host\w+|Interconnect\w+Host|VideoSubtitleBackfillRunner|'
      r'GraphicSubtitleTrackExporter|String|bool)\??\s',
      multiLine: true,
    );
    expect(
      <String>[
        for (final RegExpMatch m in hookSetter.allMatches(server)) m.group(0)!,
      ],
      isEmpty,
      reason: '要换钩子就在装配里给读可变状态的闭包，或者重建 server',
    );
    expect(
      RegExp(r'[^_]p2pPeerResolver;').hasMatch(server),
      isFalse,
      reason: 'P2P 对端解析器随 startP2pListener 给、随 stopP2pListener 清，不是可写字段',
    );
  });
}
