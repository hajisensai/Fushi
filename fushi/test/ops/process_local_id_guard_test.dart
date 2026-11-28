import 'dart:io';

import 'package:test/test.dart';

import 'process_local_id_guard_registry.dart';

/// 进程内对象对外发的 id 只有一个来源。
///
/// 任务、搜索结果、候选、待确认项、回执这些只活在进程内存里的对象，id 会被进程
/// 之外的人记下来（存档的 AI 对话、CLI 用户、MCP 客户端）。各处自己数出来的 id
/// （`'r${++_next}'`、`_next = _next + 1`、`'r${_byId.length + 1}'`……）在 app
/// 重启后会把旧 id 发给另一个对象——这类 bug 已经在任务登记表、结果暂存、待确认项、
/// 词典任务上各出过一轮。
///
/// 三层，互相补位（哪一层都不替代另一层）：
///
/// 1. **类型收口**（[_definitionProblems]）：`ProcessLocalId` 是 final class、构造
///    器库私有，全仓唯一的构造点在 `ProcessLocalTable` 的登记口里（没有单独的发号
///    函数）；表只有这一个写入口。守的是定义文件：没有第二个构造点（含私有构造器的
///    tear-off、静态工厂），`_byId` 的每一处引用都是认得的读 / 删 / 唯一的那次写
///    （`putIfAbsent` / `addAll` / `update` / 起别名都算开第二个口）。
/// 2. **发号动作**（按写法认，[_counterHits] / [_flowHits] / [_lengthIdHits]）：
///    - 操作层：私有计数器的自增 / 自加（`++_x`、`_x++`、`_x += 1`、`_x = _x + 1`），
///      以及任何自增的值被拿去用；
///    - 整个扫描面：私有计数器的值流进身份（拼进字符串、赋给名叫 `id` / `…Id` 的
///      变量 / 参数 / 回包键），和「字母前缀 + 集合长度」形状的字符串
///      （`'r${_results.length}'`）。
/// 3. **承载形态**（问来源，[_shapeHits]）：操作层的每个 id 字段（不管什么类型，自己
///    包一层 `extension type` 也算）、每张按字符串 / 整数键存东西的表（类成员、顶层、
///    组路由的函数与方法里被闭包捕获的局部变量、含 `Map<String, Object?>` 的空表）；
///    扫描面其余文件里每张按字符串 / 整数键存对象的成员表。
///
/// 命中的要么换成 `ProcessLocalId` / `ProcessLocalTable`，要么在
/// `process_local_id_guard_registry.dart` 里逐个登记「它不是进程内发的对外 id」的
/// 来源；登记是棘轮，不再命中的条目会红。
///
/// **扫描面按可达性定**，不看文件里有没有提到这些类型：操作层（app
/// `lib/src/ops`、服务端 `lib/src/admin`）的文件，加上它们 import 的文件，再沿
/// `export` / `part` 展开——也就是操作层路由 / 回包能叫出名字的全部声明所在的文件。
/// 登记表搬出操作层、改回字符串 id、不再提到这些类型，都还在面内。选它而不是全仓
/// 扫：全仓有三千多张按字符串键的成员表（界面状态、绘制缓存……），绝大多数从操作
/// 层根本够不着，逐张登记来源只会把登记表变成没人看的噪音；可达性之外的文件发不出
/// 经操作层出进程的 id。面外（如实写明）：操作层没有 import、只经另一个对象的返回值
/// 间接拿到的登记表——它的 id 要进回包，路由代码里得出现它的类型或字段，届时文件
/// 就进了面；纯靠类型推断一路传出来的写法这里看不到。
///
/// 词法判不了的部分：操作层里 id 只放在局部变量、对象存进 `List` 且字段不叫
/// `id` / `…Id`、号又不是靠自增 / 自加 / 集合长度算出来的写法。
const List<String> _opsRoots = <String>[
  'lib/src/ops/',
  '../packages/fushi_server/lib/src/admin/',
];

const String _definingFile =
    '../packages/fushi_cli/lib/src/process_local_id.dart';

const int _maxCodeLine = 200;

final RegExp _lineComment = RegExp(r'(^|\s)//.*$');
final RegExp _directive = RegExp(
  r"^(import|export|part)\s+'([^']+)'",
  multiLine: true,
);

// ── 源码与扫描面 ─────────────────────────────────────────────────────────

/// 全部被扫的源码：路径（相对 `fushi/`）→ 内容。
Map<String, String> _loadSources() {
  final Map<String, String> sources = <String, String>{};
  void addTree(String root) {
    final Directory dir = Directory(root);
    if (!dir.existsSync()) return;
    for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      if (entity.path.endsWith('.g.dart')) continue;
      sources[entity.path.replaceAll(r'\', '/')] = entity.readAsStringSync();
    }
  }

  expect(
    Directory('lib/src/ops').existsSync(),
    isTrue,
    reason: '守卫要在 fushi/ 下跑',
  );
  addTree('lib');
  for (final FileSystemEntity package in Directory('../packages').listSync()) {
    if (package is Directory) {
      addTree('${package.path.replaceAll(r'\', '/')}/lib');
    }
  }
  return sources;
}

String _normalize(String path) {
  final List<String> out = <String>[];
  for (final String part in path.split('/')) {
    if (part == '.' || part.isEmpty) continue;
    if (part == '..' && out.isNotEmpty && out.last != '..') {
      out.removeLast();
    } else {
      out.add(part);
    }
  }
  return out.join('/');
}

String? _resolve(String from, String uri) {
  if (uri.startsWith('dart:')) return null;
  if (uri.startsWith('package:')) {
    final int slash = uri.indexOf('/');
    if (slash < 0) return null;
    final String package = uri.substring('package:'.length, slash);
    final String rest = uri.substring(slash + 1);
    return package == 'fushi' ? 'lib/$rest' : '../packages/$package/lib/$rest';
  }
  final int dir = from.lastIndexOf('/');
  return _normalize('${from.substring(0, dir + 1)}$uri');
}

bool _isOpsLayer(String path) => _opsRoots.any(path.startsWith);

/// 扫描面：操作层文件 + 它们 import 的文件，再沿 export / part 展开。
Set<String> _surface(Map<String, String> sources) {
  Iterable<String> targets(String path, {required bool imports}) sync* {
    for (final RegExpMatch m in _directive.allMatches(sources[path]!)) {
      if (!imports && m[1] == 'import') continue;
      final String? target = _resolve(path, m[2]!);
      if (target != null && sources.containsKey(target)) yield target;
    }
  }

  final Set<String> surface = <String>{};
  final List<String> pending = <String>[];
  for (final String path in sources.keys.where(_isOpsLayer)) {
    surface.add(path);
    for (final String target in targets(path, imports: true)) {
      if (surface.add(target)) pending.add(target);
    }
  }
  while (pending.isNotEmpty) {
    final String path = pending.removeLast();
    for (final String target in targets(path, imports: false)) {
      if (surface.add(target)) pending.add(target);
    }
  }
  return surface;
}

// ── 命中 ─────────────────────────────────────────────────────────────────

enum _Kind { idField, table, counter, lengthId }

class _Hit {
  const _Hit(this.file, this.line, this.name, this.kind, this.rule, this.text);

  final String file;
  final int line;
  final String name;
  final _Kind kind;
  final String rule;
  final String text;

  String get key => '$file#$name';

  @override
  String toString() => '$file:$line [$rule] $name  ← $text';
}

Map<String, String> _registry(_Kind kind) => switch (kind) {
  _Kind.idField => processLocalIdGuardIdSources,
  _Kind.table => processLocalIdGuardTableKeys,
  _Kind.counter => processLocalIdGuardCounters,
  _Kind.lengthId => processLocalIdGuardLengthIds,
};

List<String> _codeLines(String source) => <String>[
  for (final String raw in source.split('\n'))
    raw.replaceFirst('\r', '').replaceFirst(_lineComment, ''),
];

// ── 2. 发号动作 ──────────────────────────────────────────────────────────

final RegExp _increment = RegExp(
  r'\+\+\s*((?:\w+\.)*\w+)|((?:\w+\.)*\w+)\s*\+\+|((?:\w+\.)*\w+)\s*\+=\s*1\b',
);

/// `_x = _x + 1` / `_x = 1 + _x`（私有标识符的自加）。
final RegExp _selfAdd = RegExp(
  r'(?<![\w.])((?:\w+\.)*_\w+)\s*=\s*(?:\1\s*\+\s|[\w.]+\s*\+\s*\1\b)',
);

/// 自增是不是「单独一条语句」（值没被用）：前面是语句边界 / 三目分支，后面是
/// 语句结束、for 头的右括号或三目的冒号。
bool _isStatement(String code, RegExpMatch match) {
  final String before = code.substring(0, match.start).trimRight();
  final String after = code.substring(match.end).trimLeft();
  final bool ternary = code.contains('?');
  final bool startsStatement =
      before.isEmpty ||
      before.endsWith(';') ||
      before.endsWith('{') ||
      before.endsWith('}') ||
      before.endsWith(')') ||
      before.endsWith('else') ||
      (ternary && (before.endsWith('?') || before.endsWith(':')));
  final bool endsStatement =
      after.startsWith(';') ||
      // 折行的 for 头：更新子句独占一行。
      (before.isEmpty && after.isEmpty) ||
      (after.startsWith(')') && before.contains('for (')) ||
      (ternary && after.startsWith(':'));
  return startsStatement && endsStatement;
}

/// 操作层：私有计数器的自增 / 自加（不管值用没用），和任何自增的值被拿去用。
List<_Hit> _counterHits(String file, String source) {
  final List<_Hit> hits = <_Hit>[];
  final List<String> lines = _codeLines(source);
  for (int i = 0; i < lines.length; i++) {
    final String code = lines[i];
    if (code.length > _maxCodeLine) continue;
    if (code.contains('++') || code.contains('+=')) {
      for (final RegExpMatch match in _increment.allMatches(code)) {
        final String name = (match[1] ?? match[2] ?? match[3])!.split('.').last;
        final String? rule = name.startsWith('_')
            ? 'private counter'
            : match[3] == null && !_isStatement(code, match)
            ? 'increment used as a value'
            : null;
        if (rule != null) {
          hits.add(_Hit(file, i + 1, name, _Kind.counter, rule, code.trim()));
        }
      }
    }
    for (final RegExpMatch match in _selfAdd.allMatches(code)) {
      hits.add(
        _Hit(
          file,
          i + 1,
          match[1]!.split('.').last,
          _Kind.counter,
          'private counter (self-add)',
          code.trim(),
        ),
      );
    }
  }
  return hits;
}

/// 扫描面：私有计数器（本文件里被自增 / 自加过的私有标识符）的值流进身份——拼进
/// 字符串，或赋给名叫 `id` / `…Id` 的变量 / 具名参数 / 回包键。
List<_Hit> _flowHits(String file, String source) {
  final List<String> lines = _codeLines(source);
  final Set<String> counters = <String>{};
  for (final String code in lines) {
    if (code.length > _maxCodeLine || code.contains('for (')) continue;
    for (final RegExpMatch match in _increment.allMatches(code)) {
      final String name = (match[1] ?? match[2] ?? match[3])!.split('.').last;
      if (name.startsWith('_')) counters.add(name);
    }
    for (final RegExpMatch match in _selfAdd.allMatches(code)) {
      counters.add(match[1]!.split('.').last);
    }
  }
  if (counters.isEmpty) return const <_Hit>[];
  final String any = counters.map(RegExp.escape).join('|');
  final RegExp interpolated = RegExp(
    '\\\$(?:$any)\\b|\\\$\\{[^}]*\\b(?:$any)\\b[^}]*\\}',
  );
  final RegExp intoId = RegExp(
    "(?:\\b(?:id|\\w+Id)\\b|'(?:id|\\w+Id|\\w+_id)')\\s*[:=](?!=).*\\b(?:$any)\\b",
  );
  final List<_Hit> hits = <_Hit>[];
  for (int i = 0; i < lines.length; i++) {
    final String code = lines[i];
    if (code.length > _maxCodeLine) continue;
    final bool text = interpolated.hasMatch(code);
    if (!text && !intoId.hasMatch(code)) continue;
    for (final String name in counters) {
      if (!RegExp('\\b${RegExp.escape(name)}\\b').hasMatch(code)) continue;
      hits.add(
        _Hit(
          file,
          i + 1,
          name,
          _Kind.counter,
          text ? 'counter interpolated into a string' : 'counter used as an id',
          code.trim(),
        ),
      );
    }
  }
  return hits;
}

/// 扫描面：「字母前缀 + 集合长度」形状的字符串——按表长 / 下标发号。
final RegExp _lengthId = RegExp(
  r"'[A-Za-z][\w-]*\$\{[^}']*\.length\b[^}']*\}'",
);

List<_Hit> _lengthIdHits(String file, String source) {
  final List<_Hit> hits = <_Hit>[];
  final List<String> lines = _codeLines(source);
  for (int i = 0; i < lines.length; i++) {
    final String code = lines[i];
    if (code.length > _maxCodeLine) continue;
    for (final RegExpMatch match in _lengthId.allMatches(code)) {
      hits.add(
        _Hit(
          file,
          i + 1,
          match[0]!,
          _Kind.lengthId,
          'id-shaped string built from a collection length',
          code.trim(),
        ),
      );
    }
  }
  return hits;
}

// ── 3. 承载形态 ──────────────────────────────────────────────────────────

final RegExp _classStart = RegExp(
  r'^(?:abstract |final |sealed |base |interface |mixin )*'
  r'(?:class|mixin|extension type|extension|enum)\s+(?:const\s+)?(\w+)',
);

/// 组路由 / 操作的函数或方法（返回类型里有 CtlRoute / FushiOp / OpDescription）：
/// 它的第一层局部变量被路由闭包捕获，等同于字段。
final RegExp _builderStart = RegExp(
  r'^(?:static )?(?:Future<)?(?:List<|Iterable<)?'
  r'(?:CtlRoute|FushiOp|OpDescription)>*\s+(\w+)\(',
);
final RegExp _idField = RegExp(
  r'^(?:static |late |final |external )*'
  r'(?:([A-Za-z_][\w<>?,. ]*?)\s+(?:get\s+)?|(?<=final )|var\s+)'
  r'(_?(?:id|\w+Id))\s*(?:=>|=(?!=)|;|\{)',
);
const String _keyType = r'(?:String|int|num|Object\??|dynamic|\w+Id)';
final RegExp _table = RegExp(
  '^(?:static |late |final )*'
  '(?:(?:Map|LinkedHashMap|HashMap|SplayTreeMap)<$_keyType, ([^=;{]+)>'
  '|Expando<([^=;{]+)>)\\??\\s+(\\w+)\\s*(?:=|;)',
);

/// 同一种表，但变量没写类型（`final _byId = <String, Item>{};`）。
final RegExp _untypedTable = RegExp(
  '^(?:static |late )*(?:final|var)\\s+(\\w+)\\s*=\\s*'
  '(?:<$_keyType, ([^=;{]+)>\\{'
  '|(?:Map|LinkedHashMap|HashMap|SplayTreeMap)<$_keyType, ([^=;{]+)>\\('
  '|Expando<([^=;{]+)>\\()',
);

/// 值不是对象的表（计数、标志、文本、按键串行 / 去重的在途操作）：扫描面里操作层
/// 之外的文件不问这些——它们存的不是会被发 id 的任务 / 结果对象。
final RegExp _plainValue = RegExp(
  r'^(?:(?:List|Set|Iterable|Map)<)*'
  r'(?:String|int|num|double|bool|Object|dynamic|DateTime|Duration|Uri|'
  r'Uint8List|void|Null|Future<.*|Completer<.*|Timer|StreamSubscription<.*)\??'
  r'(?:, (?:String|int|num|double|bool|Object|dynamic)\??)?>*\??$',
);

/// 就地建一张空表：`= <K, V>{};` / `= {};` / `= HashMap<K, V>();`。
final RegExp _freshMap = RegExp(
  r'=\s*(?:(?:<[^;]*>)?\{\}|(?:Linked|Splay)?(?:Hash|Tree)?Map(?:<[^;]*>)?\(\));',
);

enum _Scope { other, type, builder }

/// 扫一个文件的 id 字段与表。靠 `dart format` 的缩进认层级（顶层 0 列、成员 2 列、
/// 方法里第一层局部 4 列）。[opsLayer] = 操作层文件：问全部 id 字段、全部表（含组
/// 路由的函数 / 方法里的局部表）；否则只问成员 / 顶层的、值是对象的表。
List<_Hit> _shapeHits(String file, String source, {required bool opsLayer}) {
  final List<_Hit> hits = <_Hit>[];
  final List<String> lines = _codeLines(source);
  _Scope scope = _Scope.other;
  String owner = '';
  String? method;
  for (int i = 0; i < lines.length; i++) {
    final String code = lines[i];
    final String text = code.trim();
    if (text.isEmpty) continue;
    final int indent = code.length - code.trimLeft().length;
    final bool closing =
        text.startsWith('}') || text.startsWith(')') || text.startsWith('@');
    String scopedOwner = owner;
    if (indent == 0) {
      method = null;
      if (_classStart.firstMatch(text) case final RegExpMatch type) {
        scope = _Scope.type;
        owner = type[1]!;
      } else if (_builderStart.firstMatch(text) case final RegExpMatch fn) {
        scope = _Scope.builder;
        owner = fn[1]!;
      } else if (!closing) {
        scope = _Scope.other;
      }
      scopedOwner = owner;
    } else if (indent == 2) {
      if (scope == _Scope.other) continue;
      if (scope == _Scope.type) {
        if (_builderStart.firstMatch(text) case final RegExpMatch fn) {
          method = fn[1]!;
          continue;
        }
        if (!closing) method = null;
      }
    } else if (indent == 4 && scope == _Scope.type && method != null) {
      // 类里组路由的方法的第一层局部变量。
      if (!opsLayer) continue;
      scopedOwner = '$owner.$method';
    } else {
      continue;
    }
    if (text.startsWith('const ') || text.startsWith('static const ')) continue;
    String named(String name) => indent == 0 ? name : '$scopedOwner.$name';
    final bool member = indent == 0 || (indent == 2 && scope == _Scope.type);
    if (opsLayer && member && !_classStart.hasMatch(text)) {
      final RegExpMatch? id = _idField.firstMatch(text);
      if (id != null && !(id[1] ?? '').contains('ProcessLocalId')) {
        hits.add(
          _Hit(file, i + 1, named(id[2]!), _Kind.idField, 'id field', text),
        );
      }
    }
    if (!opsLayer && !member) continue;
    final RegExpMatch? typed = _table.firstMatch(text);
    final RegExpMatch? untyped = typed == null
        ? _untypedTable.firstMatch(text)
        : null;
    if (typed == null && untyped == null) continue;
    final String valueType =
        (typed?[1] ?? typed?[2] ?? untyped?[2] ?? untyped?[3] ?? untyped?[4])!;
    final String name = typed?[3] ?? untyped![1]!;
    // Expando 没有键：只有「给对象配一个字符串 / 整数」的那种才是在发 id。
    if (text.contains('Expando<') &&
        !RegExp(
          r'^(?:String|int|num|Object|dynamic)\??$',
        ).hasMatch(valueType)) {
      continue;
    }
    // 不可变的静态目录：初始化式是 const（可能折到下一行）。
    final String next = i + 1 < lines.length ? lines[i + 1].trim() : '';
    if (text.contains('= const ') ||
        (text.endsWith('=') && next.startsWith('const '))) {
      continue;
    }
    if (valueType == 'Object?' || valueType == 'dynamic') {
      // JSON 载荷不是按 id 存对象的表；操作层里初始化成空表的那种是（往里攒东西）。
      final bool emptyInit = RegExp(r'=\s*(?:<[^>]+>)?\{\};').hasMatch(text);
      if (!opsLayer || !emptyInit) continue;
    } else if (!opsLayer) {
      if (_plainValue.hasMatch(valueType)) continue;
      // 公开、由构造器传进来的 Map 字段是数据类的载荷 / 快照；私有的、或者就地建成
      // 空表往里攒的才是「这个类自己管的表」。
      final bool created =
          _freshMap.hasMatch(text) ||
          (text.endsWith('=') && _freshMap.hasMatch('= $next'));
      if (!name.startsWith('_') && !created) continue;
    }
    hits.add(_Hit(file, i + 1, named(name), _Kind.table, 'keyed table', text));
  }
  return hits;
}

// ── 汇总 ─────────────────────────────────────────────────────────────────

final Map<String, (String, List<_Hit>)> _hitCache =
    <String, (String, List<_Hit>)>{};

List<_Hit> _hitsOf(String file, String source) {
  final (String, List<_Hit>)? cached = _hitCache[file];
  if (cached != null && identical(cached.$1, source)) return cached.$2;
  final bool ops = _isOpsLayer(file);
  final List<_Hit> hits = <_Hit>[
    if (ops) ..._counterHits(file, source),
    if (file != _definingFile) ..._flowHits(file, source),
    ..._lengthIdHits(file, source),
    if (file != _definingFile) ..._shapeHits(file, source, opsLayer: ops),
  ];
  _hitCache[file] = (source, hits);
  return hits;
}

/// 扫描面里没登记来源的命中，加上已经过期的登记。空 = 守卫成立。
List<String> _problems(Map<String, String> sources) {
  final Set<String> surface = _surface(sources);
  final List<String> problems = <String>[];
  final Map<_Kind, Set<String>> seen = <_Kind, Set<String>>{
    for (final _Kind kind in _Kind.values) kind: <String>{},
  };
  for (final String file in surface.toList()..sort()) {
    for (final _Hit hit in _hitsOf(file, sources[file]!)) {
      seen[hit.kind]!.add(hit.key);
      if (!_registry(hit.kind).containsKey(hit.key)) problems.add('$hit');
    }
  }
  for (final _Kind kind in _Kind.values) {
    for (final String key in _registry(kind).keys) {
      if (!seen[kind]!.contains(key)) {
        problems.add('STALE ${kind.name} registration: $key');
      }
    }
  }
  return problems;
}

// ── 1. 类型收口 ──────────────────────────────────────────────────────────

String _stripComments(String source) => _codeLines(source).join('\n');

/// 发号表达式（空白归一后）：种类前缀 + 本进程纪元 + 全进程共用的序号。
const String _mint =
    r"ProcessLocalId._( '${kind ?? this.kind}-$processLocalEpoch-' "
    r"'${(++_sequence).toRadixString(36)}', )";

/// 定义文件里除唯一构造点 / 唯一写入口之外的问题（空 = 类型收口成立）。
List<String> _definitionProblems(String source) {
  final String code = _stripComments(source);
  final String flat = code.replaceAll(RegExp(r'\s+'), ' ');
  final List<String> problems = <String>[];
  if (!code.contains('final class ProcessLocalId {')) {
    problems.add('ProcessLocalId 必须是 final class（不能被继承 / 实现 / 混入）');
  }
  if (!code.contains('final class ProcessLocalTable<T extends Object> {')) {
    problems.add('ProcessLocalTable 必须是 final class');
  }
  // 私有构造器只被提到两次：声明，和表的登记口里那一次调用。tear-off
  // （`ProcessLocalId._` 不带括号）、中间带空白的调用都算提到。
  final int private = RegExp(
    r'\bProcessLocalId\s*\.\s*_\b',
  ).allMatches(code).length;
  if (private != 2) {
    problems.add(
      '私有构造器 ProcessLocalId._ 应恰好被提到 2 次（声明 + ProcessLocalTable._store '
      '里的发号），现在 $private 次',
    );
  }
  if (!flat.contains(_mint)) {
    problems.add('发号表达式变了：id 必须是 <种类>-<本进程纪元>-<全进程共用的序号>');
  }
  final Iterable<RegExpMatch> others = RegExp(
    r'\bProcessLocalId(?:\s*\.\s*(?!_\b)\w+)?\s*\(',
  ).allMatches(code);
  if (others.isNotEmpty) {
    problems.add(
      'ProcessLocalId 出现了别的构造器 / 工厂：'
      '${others.map((RegExpMatch m) => m[0]).join(' ')}',
    );
  }
  // 能交出一个 ProcessLocalId 的声明只有：登记口 put / idOf，和 _store 里的局部 id。
  final Set<String> producers = <String>{
    for (final RegExpMatch m in RegExp(
      r'\bProcessLocalId\??\s+(?:get\s+)?(\w+)\s*(?:\(|=>|=(?!=)|\{)',
    ).allMatches(code))
      m[1]!,
  };
  final Set<String> extra = producers.difference(<String>{'put', 'idOf', 'id'});
  if (extra.isNotEmpty) {
    problems.add('定义文件里多了能交出 ProcessLocalId 的声明：${extra.join(' ')}');
  }
  if (RegExp(r'\b_sequence\b').allMatches(code).length != 2) {
    problems.add('_sequence 只许声明一次、在发号表达式里自增一次');
  }
  if (RegExp(r'^\s*part\s', multiLine: true).hasMatch(code)) {
    problems.add('定义文件不许有 part（库私有构造器会被 part 文件拿到）');
  }
  // 表的写入口只有 _store（put / add 调它，idOf 经 put）。_byId 的每一处引用都得
  // 是认得的形态：声明、读、删，和 _store 里唯一的那次写。
  int writes = 0;
  for (final RegExpMatch m in RegExp(r'\b_byId\b').allMatches(code)) {
    final String before = code.substring(0, m.start);
    final String after = code.substring(m.end);
    if (before.endsWith('final Map<String, _Slot<T>> ') &&
        after.startsWith(' = <String, _Slot<T>>{};')) {
      continue;
    }
    if (RegExp(
      r'^\.(?:values\b|length\b|remove\(|removeWhere\()',
    ).hasMatch(after)) {
      continue;
    }
    final RegExpMatch? index = RegExp(r'^\[[^\]]*\]\s*').firstMatch(after);
    if (index != null) {
      final String rest = after.substring(index.end);
      final bool assigns = RegExp(
        r'^(?:=(?!=)|\?\?=|[-+*/|&^]=)',
      ).hasMatch(rest);
      if (!assigns) continue;
      if (after.startsWith('[id.value] = slot;')) {
        writes++;
        continue;
      }
    }
    final int end = after.indexOf('\n');
    problems.add(
      'ProcessLocalTable 的 _byId 多了一种用法（写入口只许有 _store 那一处）：'
      '_byId${after.substring(0, end < 0 ? after.length : end)}',
    );
  }
  if (writes != 1) {
    problems.add('ProcessLocalTable 的 _byId 写入应只有 _store 一处，现在 $writes 处');
  }
  if (RegExp(r'\b_store\(').allMatches(code).length != 3) {
    problems.add('_store 只许被 put / add 调（声明 + 2 次调用）');
  }
  return problems;
}

void main() {
  late final Map<String, String> sources = _loadSources();

  /// 在真实源码上叠一层改动后的问题列表。
  List<String> problemsWith(Map<String, String> overrides) =>
      _problems(<String, String>{...sources, ...overrides});

  String real(String path) {
    final String? source = sources[path];
    expect(source, isNotNull, reason: '$path 不在了：变异用例的锚点文件要跟上');
    return source!;
  }

  String mutate(String source, String from, String to) {
    expect(source, contains(from), reason: '变异锚点没了：$from');
    return source.replaceFirst(from, to);
  }

  group('类型收口：ProcessLocalId 只有一个构造点，表只有一个写入口', () {
    test('定义文件现状成立', () {
      expect(_definitionProblems(real(_definingFile)), isEmpty);
    });

    test('判据自检：多开一个构造口 / 写入口就红', () {
      final String source = real(_definingFile);
      List<String> mutated(String from, String to) =>
          _definitionProblems(mutate(source, from, to));

      // 公开构造器 / 从字符串解析的工厂 / 第二个私有调用点。
      expect(
        mutated(
          '  ProcessLocalId._(this.value);',
          '  ProcessLocalId._(this.value);\n'
              '  ProcessLocalId.parse(String wire) : value = wire;',
        ),
        isNotEmpty,
      );
      expect(
        mutated(
          '  ProcessLocalId._(this.value);',
          '  ProcessLocalId(this.value);',
        ),
        isNotEmpty,
      );
      expect(
        mutated(
          'int _sequence = 0;',
          'int _sequence = 0;\n'
              'ProcessLocalId processLocalIdOf(String wire) => ProcessLocalId._(wire);',
        ),
        isNotEmpty,
      );
      // 复审 D1：私有构造器的 tear-off（不带括号）。
      expect(
        mutated(
          'int _sequence = 0;',
          'int _sequence = 0;\n'
              'const ProcessLocalId Function(String) processLocalIdOf = ProcessLocalId._;',
        ),
        isNotEmpty,
      );
      // 复审 D4 / D5：静态工厂；调用时名字与括号之间带空白。
      expect(
        mutated(
          '  final String value;',
          '  final String value;\n'
              '  static ProcessLocalId of(String wire) => _made(wire);',
        ),
        isNotEmpty,
      );
      expect(
        mutated(
          'int _sequence = 0;',
          'int _sequence = 0;\n'
              'ProcessLocalId processLocalIdOf(String wire) => ProcessLocalId._ (wire);',
        ),
        isNotEmpty,
      );
      // 复审 D3：发号表达式丢了纪元。
      expect(
        mutated(
          r"'${kind ?? this.kind}-$processLocalEpoch-'",
          r"'${kind ?? this.kind}-'",
        ),
        isNotEmpty,
      );
      // 去掉 final：别的库就能 implements 出一个假的。
      expect(
        mutated('final class ProcessLocalId {', 'class ProcessLocalId {'),
        isNotEmpty,
      );
      // 把库拆成 part：part 文件拿得到私有构造器。
      expect(mutated('library;', "library;\npart 'x.dart';"), isNotEmpty);

      // 表多一个写入口。复审 D2：putIfAbsent；同类：[]=、addAll、update、级联、
      // 起别名、整张表交出去。
      const String anchor = '  /// 删掉 [id] 这一条；返回它原来在不在。';
      for (final String port in <String>[
        '  void set(String wire, _Slot<T> v) => _byId.putIfAbsent(wire, () => v);',
        '  void operator []=(String wire, _Slot<T> v) => _byId[wire] = v;',
        '  void set(String wire, _Slot<T> v) => _byId[wire] ??= v;',
        '  void merge(Map<String, _Slot<T>> m) => _byId.addAll(m);',
        '  void set(String wire, _Slot<T> v) => _byId.update(wire, (_) => v);',
        '  void set(String wire, _Slot<T> v) => _byId..[wire] = v;',
        '  Map<String, _Slot<T>> get raw => _byId;',
        '  void merge(Map<String, _Slot<T>> m) => m.forEach(_byId.putIfAbsent);',
        '  void again(ProcessLocalId id, T v) => _store((_) => v, null);',
      ]) {
        expect(mutated(anchor, '$port\n$anchor'), isNotEmpty, reason: port);
      }
    });
  });

  group('判据自检', () {
    List<String> shapes(String code, {bool ops = true}) => <String>[
      for (final _Hit hit in _shapeHits('x.dart', code, opsLayer: ops))
        '${hit.kind.name}:${hit.name}',
    ];
    List<String> counters(String code) => <String>[
      for (final _Hit hit in _counterHits('x.dart', code)) hit.name,
    ];
    List<String> flows(String code) => <String>[
      for (final _Hit hit in _flowHits('x.dart', code)) hit.name,
    ];

    test('发号动作（操作层）：私有计数器的自增 / 自加，自增的值被拿去用', () {
      expect(counters(r"final String id = 'r${++_next}';"), isNotEmpty);
      expect(counters(r"final String id = 'r${next++}';"), isNotEmpty);
      expect(counters('final int id = _nextId++;'), isNotEmpty);
      expect(counters('_next++;'), isNotEmpty, reason: '拆成两句再拼也算');
      expect(counters('_next += 1;'), isNotEmpty);
      expect(counters('final int n = ++next;'), isNotEmpty);
      expect(counters('register(id: counter++);'), isNotEmpty);
      expect(counters('return _stash(seq++, undo);'), isNotEmpty);
      expect(counters('this._seq++;'), isNotEmpty);
      // 上上轮复审指出的等价写法：自加、先取值再回写。
      expect(counters('_next = _next + 1;'), <String>['_next']);
      expect(counters('_next = 1 + _next;'), <String>['_next']);
      expect(counters('_seq._n = _seq._n + 1;'), <String>['_n']);
      expect(counters('final int n = _next; _next = n + 1;'), isEmpty);
      expect(
        flows(r"final int n = _next; _next += 1; final String id = 'r$n';"),
        isEmpty,
        reason: '经局部变量转一道的，由承载形态那一层问（表 / id 字段）',
      );

      expect(counters('done++;'), isEmpty);
      expect(counters('if (line.owned) ownedPairs++;'), isEmpty);
      expect(counters('for (int i = 0; i < n; i++) {'), isEmpty);
      expect(counters('hit ? reverted++ : superseded++;'), isEmpty);
      expect(counters('total += row.bytes;'), isEmpty);
      expect(counters('task.done++; // _next++'), isEmpty);
      expect(counters('_total = _total + row.bytes;'), isNotEmpty);
      expect(
        counters(
          r"'${<String>[for (int i = 0; i < n; i++) '${i + 1}'].join()}'",
        ),
        isEmpty,
      );
    });

    test('发号动作（扫描面）：私有计数器流进身份，按集合长度拼 id', () {
      expect(flows(r"String mint() => 'st${++_n}';"), <String>['_n']);
      expect(
        flows(
          'void bump() => _n++;\n'
          r"String mint() => 'st$_n';",
        ),
        <String>['_n'],
      );
      expect(
        flows('void bump() {\n  _n = _n + 1;\n}\nJob make() => Job(id: _n);'),
        <String>['_n'],
      );
      expect(
        flows(
          "void bump() => _seq += 1;\nMap<String, Object?> wire() => {'jobId': _seq};",
        ),
        <String>['_seq'],
      );
      // 代次 / 重试次数这类只在进程内比较的计数：没拼进字符串、没当 id 用，不命中。
      expect(
        flows(
          'final int gen = ++_generation;\nif (gen != _generation) return;',
        ),
        isEmpty,
      );
      expect(
        flows('for (int _i = 0; _i < n; _i++) {\n  out.add("\$_i");\n}'),
        isEmpty,
      );

      List<String> lengthIds(String code) => <String>[
        for (final _Hit hit in _lengthIdHits('x.dart', code)) hit.name,
      ];
      expect(lengthIds(r"return 'r${_results.length}';"), hasLength(1));
      expect(
        lengthIds(r"final String id = 'dict${_runs.length + 1}';"),
        hasLength(1),
      );
      expect(lengthIds(r"log('${rows.length} rows');"), isEmpty);
      expect(lengthIds(r"final String s = '共 ${rows.length} 条';"), isEmpty);
    });

    test('承载形态（操作层）：id 字段与表，不管号怎么算出来', () {
      // 复审列出的六种「按记号认自增」认不出的等价写法：每一种的 id 最后都要落进
      // 一张表或一条记录，这一层问的是那张表 / 那个字段。
      const String stash = '''
class ResultStash {
  int _next = 0;
  final Map<String, Item> _byId = <String, Item>{};

  String put(Item value) {
    BODY
    _byId[id] = value;
    return id;
  }
}
''';
      const List<String> bodies = <String>[
        r"_next = _next + 1; final String id = 'r$_next';",
        r"final int n = _next; _next = n + 1; final String id = 'r$n';",
        r"final String id = 'r${_byId.length + 1}';",
        r"final String id = 'r${value.pinned ? _next++ : _next--}';",
        "final int n =\n        _next++;\n    final String id = 'r\$n';",
      ];
      for (final String body in bodies) {
        expect(
          shapes(stash.replaceFirst('BODY', body)),
          contains('table:ResultStash._byId'),
          reason: body,
        );
      }
      expect(
        shapes(
          'class DictJob {\n  DictJob(this.id);\n\n  final String id;\n}\n',
        ),
        contains('idField:DictJob.id'),
      );
      expect(
        shapes('class A {\n  final int id;\n}\n'),
        contains('idField:A.id'),
      );
      expect(
        shapes('class A {\n  String? taskId;\n}\n'),
        contains('idField:A.taskId'),
      );
      expect(
        shapes("class A {\n  String get jobId => 'j\$_n';\n}\n"),
        contains('idField:A.jobId'),
      );
      expect(shapes('int _nextId = 1;\n'), contains('idField:_nextId'));
      expect(
        shapes('class A {\n  final id = _mint();\n}\n'),
        contains('idField:A.id'),
      );
      expect(
        shapes('class A {\n  var jobId = 0;\n}\n'),
        contains('idField:A.jobId'),
      );
      expect(
        shapes('class A {\n  final Object? taskId;\n}\n'),
        contains('idField:A.taskId'),
      );
      // 复审 M5：自己包一层类型当 id。
      expect(
        shapes(
          'extension type ZzzId(String value) {}\n\n'
          'class ZzzJob {\n  ZzzJob(this.id);\n  final ZzzId id;\n}\n\n'
          'class ZzzJobs {\n'
          '  final Map<ZzzId, ZzzJob> _byId = <ZzzId, ZzzJob>{};\n}\n',
        ),
        containsAll(<String>['idField:ZzzJob.id', 'table:ZzzJobs._byId']),
      );
      expect(
        shapes('final Map<Object, Job> _jobs = <Object, Job>{};\n'),
        contains('table:_jobs'),
      );
      expect(
        shapes('final Map<int, Job> _jobs = <int, Job>{};\n'),
        contains('table:_jobs'),
      );
      expect(
        shapes("final Expando<String> _ids = Expando<String>('x');\n"),
        contains('table:_ids'),
      );
      expect(
        shapes(
          'class A {\n'
          '  final Map<String, CtlMediaCandidateStatus> _status =\n'
          '      <String, CtlMediaCandidateStatus>{};\n'
          '}\n',
        ),
        contains('table:A._status'),
      );
      expect(
        shapes('class A {\n  final _byId = <String, Item>{};\n}\n'),
        contains('table:A._byId'),
      );
      expect(
        shapes('var _jobs = HashMap<int, Job>();\n'),
        contains('table:_jobs'),
      );
      // 组路由的函数里被闭包捕获的表；复审 M6：返回的不是 List；M6b：类的方法里。
      expect(
        shapes(
          'List<CtlRoute> buildFooCtlRoutes(OpContext context) {\n'
          '  final Map<String, Session> sessions = <String, Session>{};\n'
          '  return <CtlRoute>[];\n'
          '}\n',
        ),
        contains('table:buildFooCtlRoutes.sessions'),
      );
      expect(
        shapes(
          'CtlRoute buildZzzRoute(OpContext context) {\n'
          '  int next = 0;\n'
          '  final Map<String, Item> stash = <String, Item>{};\n'
          "  return CtlRoute.get('/x', (CtlCall call) async => null);\n"
          '}\n',
        ),
        contains('table:buildZzzRoute.stash'),
      );
      expect(
        shapes(
          'class ZzzCtl {\n'
          '  List<CtlRoute> routes() {\n'
          '    int next = 0;\n'
          '    final Map<String, Item> stash = <String, Item>{};\n'
          '    return <CtlRoute>[];\n'
          '  }\n'
          '}\n',
        ),
        contains('table:ZzzCtl.routes.stash'),
      );
      // 复审 M6c / M6d：撤销回执式的表（值是 JSON 载荷 / 载荷的表）。
      expect(
        shapes('final Map<String, Object?> _ledger = <String, Object?>{};\n'),
        contains('table:_ledger'),
      );
      expect(
        shapes(
          'final Map<String, Map<String, Object?>> _ledger =\n'
          '    <String, Map<String, Object?>>{};\n',
        ),
        contains('table:_ledger'),
      );
    });

    test('承载形态：走类型的、不是进程内对象的不命中', () {
      expect(shapes('class A {\n  final ProcessLocalId id;\n}\n'), isEmpty);
      expect(
        shapes('class A {\n  final ProcessLocalId? taskId;\n}\n'),
        isEmpty,
      );
      expect(
        shapes(
          "final ProcessLocalTable<Item> _items = ProcessLocalTable<Item>('r');\n",
        ),
        isEmpty,
      );
      expect(
        shapes(
          'final Expando<ProcessLocalId> _ids = Expando<ProcessLocalId>();\n',
        ),
        isEmpty,
      );
      // 函数里的局部变量（一次调用内的汇总）、参数、JSON 载荷、const 目录。
      expect(
        shapes(
          'Map<String, Object?> wire(Row row) {\n'
          '  final String id = row.key;\n'
          '  final Map<String, int> counts = <String, int>{};\n'
          '  return <String, Object?>{};\n'
          '}\n',
        ),
        isEmpty,
      );
      expect(
        shapes('class A {\n  Map<String, Object?>? result;\n}\n'),
        isEmpty,
      );
      expect(
        shapes('class A {\n  final Map<String, Object?> payload;\n}\n'),
        isEmpty,
      );
      expect(
        shapes(
          'const Map<String, HomeTab> kNames = <String, HomeTab>{};\n'
          'final Map<String, HomeTab> _names = const <String, HomeTab>{};\n',
        ),
        isEmpty,
      );
      expect(
        shapes('class A {\n  final String kind;\n  int done = 0;\n}\n'),
        isEmpty,
      );
      // 操作层之外：只问成员 / 顶层的、值是对象的表。
      expect(
        shapes(
          'class A {\n'
          '  final String id;\n'
          '  final Map<String, int> _counts = <String, int>{};\n'
          '  final Map<String, Future<void>> _chains = <String, Future<void>>{};\n'
          '  final Map<String, FooTask> _byId = <String, FooTask>{};\n'
          '}\n',
          ops: false,
        ),
        <String>['table:A._byId'],
      );
    });
  });

  group('扫描面按可达性定', () {
    test('操作层 import 得到的文件都在面内；沿 export / part 展开', () {
      final Set<String> surface = _surface(sources);
      expect(
        sources.keys.where(_isOpsLayer).length,
        greaterThan(50),
        reason: '没扫到操作层源码',
      );
      // 操作层目录之外的进程内登记表（由操作层路由读）。
      expect(
        surface,
        containsAll(<String>[
          'lib/src/settings/settings_cli_tasks.dart',
          'lib/src/media/manga/audio/manga_audio_package_tasks.dart',
          'lib/src/media/video/video_playback_remote.dart',
          '../packages/fushi_engine/lib/media/discovery/discovery_download_queue.dart',
          // 经 `package:fushi_cli/fushi_cli.dart` 的 export 展开。
          _definingFile,
        ]),
      );
      expect(surface.length, lessThan(sources.length), reason: '面不是全仓');
    });

    test('新文件被操作层 import 就进面；没人 import 的不在面内（如实）', () {
      const String route = 'lib/src/ops/ctl_zzz_routes.dart';
      const String registry = 'lib/src/media/foo/foo_tasks.dart';
      final Map<String, String> orphan = <String, String>{
        ...sources,
        registry: 'class FooTasks {}\n',
      };
      expect(_surface(orphan), isNot(contains(registry)));
      final Map<String, String> wired = <String, String>{
        ...orphan,
        route: "import 'package:fushi/src/media/foo/foo_tasks.dart';\n",
      };
      expect(_surface(wired), contains(registry));
      // 经桶文件 export 出来的也算。
      final Map<String, String> barrel = <String, String>{
        ...orphan,
        'lib/src/media/foo/foo.dart': "export 'foo_tasks.dart';\n",
        route: "import '../media/foo/foo.dart';\n",
      };
      expect(_surface(barrel), contains(registry));
    });
  });

  group('全扫描面', () {
    test('没有来历不明的发号动作 / id 字段 / 表（登记不许过期）', () {
      final List<String> problems = _problems(sources);
      expect(
        problems,
        isEmpty,
        reason:
            '只活在进程内存里、id 会出进程的对象：登记进 ProcessLocalTable'
            '（packages/fushi_cli/lib/src/process_local_id.dart），记录的 id 字段用 '
            'ProcessLocalId。确实不是进程内发的对外 id 的，在 '
            'test/ops/process_local_id_guard_registry.dart 里登记来源：\n'
            '${problems.join('\n')}',
      );
    });

    // 复审做过的变异：每一种都必须让守卫变红。
    const String dictPath = 'lib/src/ops/ctl_dictionary_routes.dart';
    const String newOps = 'lib/src/ops/ctl_zzz_routes.dart';
    const String dictClass = 'class _CtlDictionaryUpdateJobs {\n';
    const String dictId = "'id': id.value,";

    void expectRed(String name, Map<String, String> overrides, String needle) {
      expect(
        problemsWith(overrides),
        anyElement(contains(needle)),
        reason: '$name 应该红',
      );
    }

    test('变异 M1 / M2 / M2b：词典任务 id 改回自己数的', () {
      final String dict = real(dictPath);
      expectRed('M1 计数器换个不带 Id 的名字', <String, String>{
        dictPath: mutate(
          mutate(dict, dictClass, '$dictClass  int _next = 1;\n'),
          dictId,
          "'id': _next++,",
        ),
      }, '$dictPath:');
      expectRed('M2 原样改回 _nextId', <String, String>{
        dictPath: mutate(
          mutate(dict, dictClass, '$dictClass  int _nextId = 1;\n'),
          dictId,
          "'id': _nextId++,",
        ),
      }, '_nextId');
      expectRed('M2b 没有计数器字段，按表长发号', <String, String>{
        dictPath: mutate(dict, dictId, r"'id': 'dict${_runs.length + 1}',"),
      }, 'collection length');
    });

    test('变异 M3：操作层目录之外新写一张按字符串键的登记表 + 计数器', () {
      const String registry = 'lib/src/media/foo/foo_tasks.dart';
      final Map<String, String> files = <String, String>{
        registry: r'''
class FooTask {
  FooTask(this.id);
  final String id;
}

class FooTasks {
  int _next = 0;
  final Map<String, FooTask> _byId = <String, FooTask>{};
  FooTask start() => _byId['f${++_next}'] = FooTask('f$_next');
}
''',
        newOps: "import 'package:fushi/src/media/foo/foo_tasks.dart';\n",
      };
      final List<String> problems = problemsWith(files);
      expect(problems, anyElement(contains('FooTasks._byId')));
      expect(problems, anyElement(contains('counter interpolated')));
    });

    test('变异 M10：操作层目录之外的现有登记表整个退回 String id + 自写计数器', () {
      const String path = 'lib/src/settings/settings_cli_tasks.dart';
      expect(_surface(sources), contains(path));
      // 不再提到 ProcessLocalId / ProcessLocalTable 的版本：照样在面内。
      for (final String mint in <String>[
        r"'st${++_n}'",
        r"'st${_tasks.length + 1}'",
      ]) {
        expectRed('M10 $mint', <String, String>{
          path:
              '''
class SettingsCliTask {
  SettingsCliTask(this.id);
  final String id;
}

class SettingsCliTaskRegistry {
  int _n = 0;
  final List<SettingsCliTask> _tasks = <SettingsCliTask>[];

  SettingsCliTask? byId(String id) {
    for (final SettingsCliTask task in _tasks) {
      if (task.id == id) return task;
    }
    return null;
  }

  SettingsCliTask start() {
    final SettingsCliTask task = SettingsCliTask($mint);
    _tasks.add(task);
    return task;
  }
}
''',
        }, '$path:');
      }
      // 拆成两句（先自加、再拼）的也红。
      expectRed('M10 拆成两句', <String, String>{
        path: r'''
class SettingsCliTaskRegistry {
  int _n = 0;
  String mint() {
    _n = _n + 1;
    return 'st$_n';
  }
}
''',
      }, '$path:');
    });

    test('变异 M4：操作层 List 登记 + 字段不叫 id + 自加发号', () {
      expectRed('M4', <String, String>{
        newOps: r'''
class ZzzJob {
  ZzzJob(this.token);
  final String token;
}

class ZzzJobs {
  int _next = 0;
  final List<ZzzJob> _jobs = <ZzzJob>[];
  ZzzJob start() {
    _next = _next + 1;
    final ZzzJob job = ZzzJob('z$_next');
    _jobs.add(job);
    return job;
  }
}
''',
      }, '$newOps:');
    });

    test('变异 M5：操作层自己包一层 id 类型', () {
      expectRed('M5', <String, String>{
        newOps: '''
extension type ZzzId(String value) {}

class ZzzJob {
  ZzzJob(this.id);
  final ZzzId id;
}

class ZzzJobs {
  int _next = 0;
  final Map<ZzzId, ZzzJob> _byId = <ZzzId, ZzzJob>{};
}
''',
      }, 'ZzzJob.id');
    });

    test('变异 M6 / M6b：闭包捕获的表在非 List 构建函数 / 类方法里', () {
      expectRed('M6', <String, String>{
        newOps: r'''
CtlRoute buildZzzRoute(OpContext context) {
  int next = 0;
  final Map<String, Item> stash = <String, Item>{};
  return CtlRoute.get('/x', (CtlCall call) async {
    stash['z${++next}'] = Item();
    return null;
  });
}
''',
      }, 'buildZzzRoute.stash');
      expectRed('M6 自增被当值用', <String, String>{
        newOps: r'''
Object? handle(Map<String, Item> stash, Counter c) {
  stash['z${++c.next}'] = Item();
  return null;
}
''',
      }, 'increment used as a value');
      expectRed('M6b', <String, String>{
        newOps: '''
class ZzzCtl {
  List<CtlRoute> routes() {
    int next = 0;
    final Map<String, Item> stash = <String, Item>{};
    return <CtlRoute>[];
  }
}
''',
      }, 'ZzzCtl.routes.stash');
    });

    test('变异 M6c / M6d / M6e：载荷值的表、载荷的表、按下标发号的 List', () {
      expectRed('M6c', <String, String>{
        newOps: r'''
int _n = 0;
final Map<String, Object?> _ledger = <String, Object?>{};
String stash(Object? undo) {
  _n = _n + 1;
  _ledger['vo$_n'] = undo;
  return 'vo$_n';
}
''',
      }, '_ledger');
      expectRed('M6d', <String, String>{
        newOps: '''
final Map<String, Map<String, Object?>> _ledger = <String, Map<String, Object?>>{};
''',
      }, '_ledger');
      expectRed('M6e', <String, String>{
        newOps: r'''
final List<Item> _results = <Item>[];
String put(Item item) {
  _results.add(item);
  return 'r${_results.length}';
}
''',
      }, 'collection length');
    });
  });
}
