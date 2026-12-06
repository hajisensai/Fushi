import 'dart:io';

import 'declaration_name.dart';
import 'source_mask.dart';

/// 「从数据根手拼目录」派生点的源码扫描（`storage_area_derivation_guard_test.dart` 与
/// fushi_server 的同名守卫共用**同一条**判据，见 [rootDerivationsIn]）。
///
/// 受管目录只该从登记表（fushi_engine `storage_area.dart`）取：`AppPaths.areaDirectory`
/// / `EnginePaths.areaDirectory` / `StorageAreaPath.pathUnder`。本文件找的是绕开它的写法。

/// documents 根的三种手拼派生（被删掉的 `documents_whitelist_guard_test` 扫的那三种）。
/// 现在一处都不该有：`documentsSubdirectory(String)` 已不存在，`appDirectory.path` 后面
/// 只该跟登记区域的 `pathUnder`。
final List<RegExp> kDocumentsLiteralDerivations = <RegExp>[
  RegExp(r'documentsSubdirectory\('),
  RegExp(r'''appDirectory\.path,\s*['"]'''),
  RegExp(r'appDirectory\.path\}/[A-Za-z0-9_.\-]'),
];

// ── 「从数据根拼出下一级路径」的判据 ─────────────────────────────────────────
//
// app 与 fushi_server 的守卫共用这**一条**，没有第二套口径。它是词法判据，认的是
// 「**根的路径** + 分隔 + **任意段**」：段写成什么都算（字面量、命名常量、局部变量、
// 形参、函数调用、插值），因为受管目录只该从区域接口取，根后面根本不该再手拼一段。
//
// 根的路径（[_Scan.isRootPath]）：
//  1. `<根目录>.path`（中间夹 `.absolute` 也算），根目录是下面任一种：
//     - 取根调用（[_rootAccessorName]）与 `Directory.systemTemp`；同一个文件里函数体
//       就是根的无参函数 / getter 也算。
//     - 绑定自上面这种的变量，不论叫什么
//       （`final Directory dir = await getTemporaryDirectory();` 之后的 `dir`）。
//     - 名字像根的变量 / 字段 / 形参（[_rootName]：`support*`、`doc*`、`databaseDir*`、
//       `dbDir*`、`appDir*`、`appDoc*`、`dataDir*`、`temp*`、`tmp*`、`cache*`，以及带
//       前缀的 `oldSupportRoot`、`platformDocumentsDir` 这类）。**这些名字留给根用**：
//       区域内部的目录叫它自己的名字（`runtimeDirectory`、`indexDir`…），不叫 `cacheDir`。
//  2. 绑定自「根的路径」的 String 变量，不论叫什么
//     （`final String base = (await AppPaths.supportRootDirectory()).path;` 之后的 `base`），
//     以及名字像根的 String 变量 / 字段 / 形参（`dbDirectory`、`widget.supportPath`）。
//  3. 同一个文件里函数体就是「根的路径」的无参函数 / getter 调用
//     （`String _dataDir() => support.path;` 之后的 `_dataDir()`）。
//
// 变量按**词法作用域**解析（[_Scan._resolve]）：使用点往外找最近一层声明了这个名字的
// 作用域（块、函数形参表、箭头函数、类体、文件），只看落在同一个声明上的绑定——别的
// 函数里同名的局部变量绑成什么都与这里无关。这个文件里找不到声明的名字（继承来的字段、
// 主库文件里声明而在 part 文件里用的字段）按它所在的类体算：同一个类体里的同名绑定才是
// 它的。`this.dir` 是所在类的成员。
//
// 带别的限定前缀的（`widget.dir`、`other.dir`）是**某个对象**的成员，词法上分不清是
// 哪个类的：文件里别的类给同名成员绑了什么，只能当「是根」的证据，不能当「不是根」的
// 证据——否则一个不相干的类里的 `Directory? supportDir = await areaDirectory(…)` 就能
// 把这里的 `widget.supportDir` 洗白。反过来，`x.dir = …` 这种赋给某个对象成员的绑定，
// 对别处不带前缀的同名成员也只算「是根」的证据。
//
// 证据的强弱（[_Scan._variableIsRoot]）：
//  - 任一处绑定的右侧可能取到的值（[_Scan._alternatives]：`??`、三目、switch 表达式的
//    各个分支，级联 `..f()` 的接收者，包着的括号 / `await`）里有一个是根 → 是根。
//    「是根」的证据不会被别的绑定、别的分支压过：既可能是根又可能不是，按根算。
//  - 否则，每一处绑定的每一个可能值都有「不是根」的证据（见下）→ 不是根。
//  - 否则（没有绑定：形参、没初始化的字段；或有绑定 / 分支看不透：别的函数的返回值）
//    → 看名字像不像根。
//
// 「不是根」的证据：右侧是一次性目录工厂（`createTemp(…)`、`createScratchTempSync(…)`
// 这类 `create…Temp…(`）、本进程的会话目录（`scratchSessionDirectory()` /
// `AppPaths.sessionTempDirectory()`：里面全是在途文件，进程一死整个回收）或区域接口（`areaDirectory(` / `pathUnder(` / `.area(`）——它是
// 一次性目录或某个区域的目录，后面拼的是区域内部子路径；或者右侧是就地拼出来的路径
// （`join(` / `Directory(` / 字符串）——它是根下面的某个目录，拼它的那一处自己会按
// 「根 + 段」被查。
//
// 根的路径外面包一层不换目录的调用（`p.normalize(根的路径)`、`p.canonicalize(…)`、单参的
// `p.absolute(…)`）、类型转换（`根 as Directory`）、级联（`根..createSync()`）都还是那个根。
//
// 分隔（五种拼法）：`p.join(根, 段…)` / `p.joinAll([根, 段…])` / `p.absolute(根, 段…)`
// （path 包的别名从文件自己的 import 取，`p.posix.join` 这类带风格的也算）；字符串插值
// `'${根}/段'`、`'$根${Platform.pathSeparator}段'`（含 `\\`、`p.separator`、名字里带
// sep 的局部变量；根与分隔之间断成相邻字面量的也算）；字符串相加 `根 + '/段'`、
// `根 + Platform.pathSeparator + 段`；`根目录.uri.resolve(段)`。
//
// 认不出的写法：根以形参传进来、且形参名字不像根（`void f(String directory)`），或者
// 根经别的文件的函数 / 字段转一手。那要靠取根函数的返回类型封堵，不是词法判据能做到的；
// 这类已知落点在登记表里逐个登记，不靠守卫发现。

const String _rootToken =
    r'(?:[sS]upport|[dD]oc(?:s|uments)?|[dD]atabaseDir|[dD]bDir|[aA]ppDir|[aA]ppDoc|'
    r'[dD]ataDir|[tT]emp|[tT]mp|[cC]ache)';
const String _rootName =
    '_?(?:$_rootToken'
    r'\w*|[a-z]+(?:[A-Z][a-z]+)*?'
    '(?=[A-Z])$_rootToken'
    r'(?:Root|Dir|Directory|Folder)\w*|'
    r'(?:platform|old|legacy)(?:Support|Docs|Documents|Temp|Tmp|Cache))';

/// 取根函数的名字：path_provider 的四个取目录函数，或者「限定词* + 根 + Root[Directory]」
/// （`supportRootDirectory`、`_resolveTempRoot`、`platformSupportRootDirectory`、
/// `androidExternalDocumentsRoot`…）。带别的词的（`onlineMangaPageCacheRoot`、
/// `browserExtensionSupportRoot`）是某个子系统自己的目录，不是根。
final RegExp _rootAccessorName = RegExp(
  r'^(?:get(?:ApplicationSupport|ApplicationDocuments|Temporary|'
  r'ApplicationCache)Directory|_?(?:resolve|default|platform|app|ios|android|'
  r'internal|external|location|unassigned|system)*'
  r'(?:support|documents|temp|cache|data|scratch)root(?:directory)?)$',
  caseSensitive: false,
);
final RegExp _nonRootEvidence = RegExp(
  r'(?:\bcreate\w*Temp\w*\(|areaDirectory\(|pathUnder\(|\.area\(|'
  r'appScratch(?:Directory|Path)\(|scratchSessionDirectory\(|'
  r'sessionTempDirectory\()',
);
const String _separatorExpression =
    r'(?:Platform\.pathSeparator|(?:p|path)\.separator|\w*[sS]ep(?:arator)?)';

final RegExp _rootNameOnly = RegExp('^$_rootName\$');
final RegExp _callTail = RegExp(r'(?:^|\.)(\w+)\(\)$');
final RegExp _memberChain = RegExp(r'^([\w.!?]*?)(\w+)[!?]?$');
final RegExp _directoryOf = RegExp(r'^Directory\((.+)\)$', dotAll: true);
final RegExp _alternativeSeparator = RegExp(r'\?\?|\s\?\s|\s:\s');
final RegExp _cascade = RegExp(r'\?\.\.(?!\.)|(?<!\.)\.\.(?!\.)');
final RegExp _switchHead = RegExp(r'switch\s*\(');
final RegExp _comma = RegExp(',');
final RegExp _arrow = RegExp('=>');
final RegExp _constructedPath = RegExp(
  r'''\b(?:join|joinAll|absolute|Directory|File)\(|['"]''',
);
final RegExp _cast = RegExp(r'\s+as\s+');
final RegExp _samePathWrapper = RegExp(
  r'^(?:\w+\.)+(?:normalize|canonicalize|absolute)\(',
);
final RegExp _soleInterpolation = RegExp(
  r'''^r?['"]\$(?:\{([^{}]+)\}|(\w+))['"]$''',
);
final RegExp _lastWord = RegExp(r'([A-Za-z_$][\w$]*)\s*$');
final RegExp _receiverChar = RegExp(r'[\w$.!?\s]');
const Set<String> _notACallee = <String>{
  'catch',
  'for',
  'if',
  'while',
  'switch',
  'on',
};
final RegExp _bareCall = RegExp(r'^(\w+)\(\)$');

/// 类型体的声明头：`class X`、`mixin X`、`enum X`、`extension type X`、`extension X`。
final RegExp _typeHeader = RegExp(
  r'\b(?:class|mixin|enum|extension\s+type|extension)\s+([A-Za-z_$][\w$]*)',
);
final RegExp _pathImportAlias = RegExp(
  r'''import\s+['"]package:path/path\.dart['"]\s+as\s+(\w+)''',
);
final RegExp _interpolatedRoot = RegExp(
  r'\$(?:\{([^{}]+)\}|(\w+))'
  r'''(?:['"]\s*r?['"])?'''
  r'(?:/|\\\\|\$\{?'
  '$_separatorExpression'
  r'\}?)',
);
final RegExp _interpolatedSegment = RegExp(
  r'(?:[A-Za-z0-9_.\-]|\$\w+|\$\{[^{}]*\})*',
);

// 字符串相加与 `.uri.resolve(` 都先找右边的锚点（`+ 分隔` / `.uri.resolve(`），再从锚点
// 往回取左操作数：锚点很少，直接拿「左操作数 + 锚点」的整条正则扫全文，每个标识符都要
// 回溯一遍（全仓 180 MB 源码上两条正则合计 48 秒）。
final RegExp _concatenationAnchor = RegExp(
  r'\+\s*'
  '(?:($_separatorExpression)'
  r'''\s*\+\s*|(?=['"][/\\]))''',
);
final RegExp _concatenatedOperand = RegExp(
  r'((?:\(\s*await\s+)?[\w.!?]+(?:\(\))?\)?\.path|\b\w+(?:\(\))?)\s*$',
);
final RegExp _concatenatedLiteral = RegExp(r'''['"][/\\]+([^'"/\\]*)''');
final RegExp _uriResolveAnchor = RegExp(r'\.uri\.resolve(?:Uri)?\(');
final RegExp _uriResolvedOperand = RegExp(
  r'((?:\(\s*await\s+)?[\w.!?]+(?:\(\))?\)?)$',
);

/// 往回取左操作数时看的最长距离（一个取根表达式远短于它）。
const int _operandWindow = 240;
final RegExp _whitespace = RegExp(r'\s');
final RegExp _word = RegExp(r'[A-Za-z_$][\w$]*');
final RegExp _identifierChar = RegExp(r'[A-Za-z0-9_$]');

/// 不会是类型名的关键字：`return dir;`、`await dir;` 里的 `dir` 不是在声明变量。
const String _notATypeName =
    r'(?!(?:return|await|in|is|as|case|else|yield|throw|new|when|do)\b)';

/// 一处派生点：段文本、它所在的行号（从 1 起）、所在的声明（[derivationSiteKey]
/// 的两半之一）与段的形态。
typedef RootDerivationSite = ({
  int line,
  String segment,
  String declaration,
  DerivationSegmentShape shape,
});

/// 段的形态：登记清单按它（连同所在声明与固定的落点名，见 [derivationSiteKey]）认
/// 派生点，不按段的原文。
///
/// 只分「名字在代码里是不是定死的」这一层：固定名是一个新的磁盘落点（要登记成区域），
/// 拼名 / 表达式是运行时才定的名字。段里的变量改名、插值换写法、`p.join` 换成字符串
/// 插值都不改变形态，清单不会因此过期；把运行时名字改成定死的名字会（那是新落点）。
enum DerivationSegmentShape {
  /// 纯字面量，不带插值：`'immersion_clip'`。
  fixedName('固定名'),

  /// 带插值 / 拼接的字面量：`'local_audio_$stamp.db'`。
  composedName('拼名'),

  /// 标识符、成员、调用等表达式：`name`、`ocrPageCacheFileName(x)`。
  expression('表达式');

  const DerivationSegmentShape(this.label);

  final String label;
}

/// 登记清单认派生点用的键：`<所在声明>（<段形态>[ <落点名>]）`，如
/// `AppPaths._resolve（固定名 marker.json）`、`Store.open（拼名 cache_…）`、
/// `Store.open（表达式）`。
///
/// 所在声明是派生点外层的**成员**（类名.成员名；顶层函数 / 变量只有名字），不细到
/// 成员里的局部函数 / 闭包：成员内部怎么拆写法都不让条目过期。同一个声明里再多一处
/// 同形态的派生点照样算新增（按处数比）。
///
/// 固定名的字面值就是落点的身份，不是写法：键里带上它（[_landingName]：去掉引号、
/// 相邻字面量接起来、只取根下第一级），`p.join(x, 'a')` 与 `'${x}/a'` 键相同，把
/// `'marker.json'` 换成 `'other.json'`（凭空多出一个没登记的落点）键就变。拼名带上
/// 第一个插值前的固定前缀（[_composedPrefix]）；表达式只记形态（变量 / 调用改名、
/// join 换插值都不过期）。
String derivationSiteKey(RootDerivationSite site) {
  final String detail = switch (site.shape) {
    DerivationSegmentShape.fixedName => ' ${_landingName(site.segment)}',
    DerivationSegmentShape.composedName => switch (_composedPrefix(
      site.segment,
    )) {
      '' => '',
      final String prefix => ' $prefix…',
    },
    DerivationSegmentShape.expression => '',
  };
  return '${site.declaration}（${site.shape.label}$detail）';
}

/// 字面量的引号：开头的 `'` / `r'`、结尾的 `'`、相邻两截之间的 `' '` / `' r'`。
final RegExp _quotePiece = RegExp(r'''['"]\s*r?['"]|^r?['"]|['"]$''');
final RegExp _pathSeparators = RegExp(r'[/\\]+');
final RegExp _leadingQuote = RegExp(r'''^r?['"]''');
final RegExp _composedStop = RegExp(r'''[$'"]''');

/// 固定名段的规范落点名：去掉引号（相邻几截字面量接起来），只取根下第一级。
String _landingName(String segment) {
  final String joined = segment.replaceAll(_quotePiece, '');
  return joined
      .split(_pathSeparators)
      .firstWhere((String part) => part.isNotEmpty, orElse: () => joined);
}

/// 拼名段里第一个插值 / 拼接之前的固定前缀（去掉开头的引号，分隔符统一成 `/`）。
String _composedPrefix(String segment) {
  final String body = segment.replaceFirst(_leadingQuote, '');
  final int end = body.indexOf(_composedStop);
  return (end < 0 ? body : body.substring(0, end)).replaceAll(r'\', '/');
}

/// 每个文件（或每张清单）里各键出现的次数：文件 → 键（[derivationSiteKey]）→ 处数。
typedef DerivationCounts = Map<String, Map<String, int>>;

/// [code] 里的全部「根 + 分隔 + 段」派生点（判据见上），返回每处的段（原样的表达式
/// 文本；纯字面量去掉引号）。同一段文本出现几处见 [rootDerivationSitesIn]。
Set<String> rootDerivationsIn(String code) => <String>{
  for (final RootDerivationSite site in rootDerivationSitesIn(code))
    site.segment,
};

/// 同 [rootDerivationsIn]，一处一条、带行号（守卫按处数比对、报红时指到具体那一行）。
List<RootDerivationSite> rootDerivationSitesIn(String code) =>
    _Scan(code).derivations();

/// 一个词法作用域：`{…}` 块（函数体连同它的形参表）、箭头函数、类体，或整个文件。
class _Scope {
  _Scope(
    this.start,
    this.end, {
    required this.memberLevel,
    this.paramsStart = -1,
    this.paramsEnd = -1,
    this.typedParamsOnly = false,
  });

  /// `[start, end)`。函数 / `for` / `catch` 从形参表的 `(` 起算，其余从 `{` 起算。
  final int start;
  final int end;

  /// 类体或文件顶层：声明在这里的是成员（字段 / 顶层变量），不是局部变量。
  final bool memberLevel;

  /// 形参表的内容区间（不含括号）；没有形参表为 -1。
  final int paramsStart;
  final int paramsEnd;

  /// `for (…)` 的头：只认带类型 / `final` / `var` 的声明（`for (x in xs)` 不声明变量）。
  final bool typedParamsOnly;

  _Scope? parent;
  final List<_Scope> children = <_Scope>[];
}

/// 变量的一处绑定（`名字 = 右侧`、getter 的函数体）。
class _Binding {
  const _Binding(this.rhs, this.at, this.owner, {this.argument = false});

  final String rhs;

  /// 右侧在源码里的位置（右侧里的名字从这里解析作用域）。
  final int at;

  /// 被赋值的那个变量归哪个作用域管（[_Scan._ownerScope]）；null = 写成 `x.名字 = …`，
  /// 赋给某个对象的成员，词法上分不清是哪个类的。
  final _Scope? owner;

  /// 形参从同一个文件的调用点 / `.then` 的接收者拿到的实参。它只能提供「是根」的证据：
  /// 别的文件里的调用点看不到，所以实参不是根时照样看形参的名字。
  final bool argument;
}

class _Scan {
  _Scan(this.code);

  final String code;

  /// 注释与字符串内容都换成等长空白的 [code]：花括号 / 圆括号配对、声明与赋值的定位
  /// 都在它上面做（字符串里的 `{`、`=` 不参与）。
  late final String _structure = maskCommentsAndStrings(code);

  final Map<String, bool> _directories = <String, bool>{};
  final Map<String, bool> _paths = <String, bool>{};
  final Map<String, bool> _pathCalls = <String, bool>{};
  final Map<String, bool> _directoryCalls = <String, bool>{};
  final Map<String, Set<_Scope>> _declarations = <String, Set<_Scope>>{};
  final Map<String, List<_Scope>> _parameterScopes = <String, List<_Scope>>{};
  final Map<String, List<_Binding>> _bindings = <String, List<_Binding>>{};

  late final _Scope _file = _buildScopes();

  /// 形参表里出现过某个名字的作用域（先按名字筛一遍，再对候选跑声明的正则）。
  late final Map<String, List<_Scope>> _scopesMentioningInParams = () {
    final Map<String, List<_Scope>> out = <String, List<_Scope>>{};
    void visit(_Scope scope) {
      if (scope.paramsStart >= 0) {
        for (final String word in <String>{
          for (final RegExpMatch m in _word.allMatches(
            _structure.substring(scope.paramsStart, scope.paramsEnd),
          ))
            m.group(0)!,
        }) {
          (out[word] ??= <_Scope>[]).add(scope);
        }
      }
      scope.children.forEach(visit);
    }

    visit(_file);
    return out;
  }();

  late final RegExp _joinCall = () {
    final Set<String> aliases = <String>{
      'p',
      'path',
      for (final RegExpMatch m in _pathImportAlias.allMatches(code))
        m.group(1)!,
    };
    return RegExp(
      '(?<![\\w.])(?:(?:${aliases.map(RegExp.escape).join('|')})\\.'
      r'(?:(?:posix|windows|url|context)\.)?)?'
      r'(?:join(All)?|absolute)\(\s*(?:<String>\s*)?',
    );
  }();

  List<RootDerivationSite> derivations() {
    final List<RootDerivationSite> out = <RootDerivationSite>[];
    void add(int offset, String segment, DerivationSegmentShape shape) =>
        out.add((
          line: '\n'.allMatches(code.substring(0, offset)).length + 1,
          segment: segment,
          declaration: _declarationAt(offset),
          shape: shape,
        ));
    for (final RegExpMatch m in _joinCall.allMatches(code)) {
      int start = m.end;
      if (m.group(1) != null && start < code.length && code[start] == '[') {
        start++;
      }
      final List<String> arguments = _argumentsFrom(start);
      if (arguments.length < 2 || !isRootPath(arguments.first, m.start)) {
        continue;
      }
      add(m.start, _segmentText(arguments[1]), _shapeOf(arguments[1]));
    }
    for (final RegExpMatch m in _interpolatedRoot.allMatches(code)) {
      if (!isRootPath(m.group(1) ?? m.group(2)!, m.start)) continue;
      // `'${root.path}/'` 自己不是派生点（前缀比较用）；后面有段才是。
      final String? segment = _literalSegment(m.end);
      if (segment != null) add(m.start, segment, _literalShape(segment));
    }
    for (final RegExpMatch m in _concatenationAnchor.allMatches(code)) {
      final ({int start, String text})? operand = _operandBefore(
        m.start,
        _concatenatedOperand,
      );
      if (operand == null || !isRootPath(operand.text, operand.start)) continue;
      if (m.group(1) == null) {
        final String literal = _concatenatedLiteral
            .matchAsPrefix(code, m.end)!
            .group(1)!;
        add(operand.start, literal, _literalShape(literal));
      } else {
        final String raw = _argumentsFrom(m.end).first;
        add(operand.start, _segmentText(raw), _shapeOf(raw));
      }
    }
    for (final RegExpMatch m in _uriResolveAnchor.allMatches(code)) {
      final ({int start, String text})? operand = _operandBefore(
        m.start,
        _uriResolvedOperand,
      );
      if (operand == null || !isRootDirectory(operand.text, operand.start)) {
        continue;
      }
      final List<String> arguments = _argumentsFrom(m.end);
      if (arguments.isNotEmpty) {
        add(
          operand.start,
          _segmentText(arguments.first),
          _shapeOf(arguments.first),
        );
      }
    }
    out.sort(
      (RootDerivationSite a, RootDerivationSite b) => a.line.compareTo(b.line),
    );
    return out;
  }

  /// 字面量里取出来的段（[_literalSegment] / 相加的字面量）的形态：带插值或后面接了
  /// `+ 表达式` 是拼名，否则是固定名。
  static DerivationSegmentShape _literalShape(String segment) =>
      segment.contains(r'$') || segment.contains("' + ")
      ? DerivationSegmentShape.composedName
      : DerivationSegmentShape.fixedName;

  /// 实参原文 [raw] 的形态：字面量（可能断成相邻几截）看有没有插值，其余是表达式。
  static DerivationSegmentShape _shapeOf(String raw) {
    final String e = raw.trim();
    final bool literal =
        e.startsWith("'") ||
        e.startsWith('"') ||
        e.startsWith("r'") ||
        e.startsWith('r"');
    if (!literal) return DerivationSegmentShape.expression;
    return e.contains(r'$')
        ? DerivationSegmentShape.composedName
        : DerivationSegmentShape.fixedName;
  }

  /// [offset] 所在的**成员**声明：`类名.成员名`，顶层的只有名字（见 [derivationSiteKey]）。
  ///
  /// 成员 = 作用域链上最外层的非成员级作用域（函数 / getter 的体、字段初始化里的
  /// 字面量块……），名字取它前面那段声明头里的声明名；派生点直接落在成员级（箭头
  /// getter、字段初始化）时声明头取到派生点为止。外层的类 / mixin / 扩展体给出前缀。
  String _declarationAt(int offset) {
    _Scope? member;
    final List<_Scope> owners = <_Scope>[];
    for (
      _Scope? scope = _scopeAt(offset);
      scope != null;
      scope = scope.parent
    ) {
      if (!scope.memberLevel) {
        if (owners.isEmpty) member = scope;
      } else if (scope.parent != null) {
        owners.add(scope);
      }
    }
    // 成员从形参表的 `(` 或体的 `{` 起算：把这个字符接在声明头后面，名字后面才有收口。
    final String header = member == null
        ? _headerBefore(offset)
        : _headerBefore(member.start) + _structure[member.start];
    final String name = declaredNameIn(header) ?? '(匿名)';
    final List<String> parts = <String>[
      for (final _Scope owner in owners.reversed) _typeName(owner),
      name,
    ];
    return parts.join('.');
  }

  /// [end] 之前、上一个 `;` / `{` / `}` 之后的那段声明头（掩码后的结构文本）。
  String _headerBefore(int end) {
    int start = end - 1;
    while (start >= 0 &&
        _structure[start] != ';' &&
        _structure[start] != '{' &&
        _structure[start] != '}') {
      start--;
    }
    return _structure.substring(start + 1, end);
  }

  /// 类 / mixin / enum / 扩展体 [owner] 的类型名；无名扩展记作 `extension`。
  String _typeName(_Scope owner) {
    final RegExpMatch? m = _typeHeader.firstMatch(_headerBefore(owner.start));
    final String? name = m?.group(1);
    return name == null || name == 'on' ? 'extension' : name;
  }

  /// 紧贴在 [end] 之前、形状是 [shape]（以 `$` 收尾的正则，第 1 组是操作数）的左操作数。
  ({int start, String text})? _operandBefore(int end, RegExp shape) {
    final int from = end < _operandWindow ? 0 : end - _operandWindow;
    final RegExpMatch? m = shape.firstMatch(code.substring(from, end));
    if (m == null) return null;
    return (start: from + m.start, text: m.group(1)!);
  }

  /// 字符串字面量里从 [from] 起的那一段路径（到下一个分隔符或字面量结束为止）。字面量
  /// 断成相邻的几截（`'…/' 'name_' '$stamp'`）就接着往后读，所以固定的名字前缀留在
  /// 段文本里；后面是 `+ 表达式` 就带上那个表达式。没有段返回 null。
  String? _literalSegment(int from) {
    final StringBuffer segment = StringBuffer();
    int i = from;
    while (true) {
      final Match part = _interpolatedSegment.matchAsPrefix(code, i)!;
      segment.write(part.group(0));
      i = part.end;
      if (i >= code.length || (code[i] != "'" && code[i] != '"')) break;
      int next = i + 1;
      while (next < code.length && _whitespace.hasMatch(code[next])) {
        next++;
      }
      if (next >= code.length) break;
      if (code[next] == '+') {
        final List<String> rest = _argumentsFrom(next + 1);
        if (rest.isEmpty) break;
        final String expression = _segmentText(rest.first);
        return segment.isEmpty ? expression : "'$segment' + $expression";
      }
      if (code[next] == 'r' && next + 1 < code.length) next++;
      if (code[next] != "'" && code[next] != '"') break;
      i = next + 1;
    }
    return segment.isEmpty ? null : segment.toString();
  }

  /// 顺着绑定往回追的最多跳数（变量 → 它的右侧 → 右侧里的变量 …）。
  static const int _maxHops = 4;

  /// 追到 [_maxHops] 还没追到头而放弃的次数。放弃时得到的「不是根」只是没看完，
  /// 不是结论：这种结果不进缓存（[_memoized]），否则从别的入口、跳数够用时本来判得出
  /// 是根的变量，会因为先被一条更长的链路过一次而一直被当成不是根。
  int _gaveUpCount = 0;

  bool _gaveUp() {
    _gaveUpCount++;
    return false;
  }

  /// [cache] 里 [key] 的结论；没有就 [compute] 并记住——除非这次计算途中放弃过、且
  /// 结果是「不是根」（见 [_gaveUpCount]）。
  bool _memoized(Map<String, bool> cache, String key, bool Function() compute) {
    final bool? cached = cache[key];
    if (cached != null) return cached;
    final int gaveUpBefore = _gaveUpCount;
    final bool result = compute();
    if (result || _gaveUpCount == gaveUpBefore) cache[key] = result;
    return result;
  }

  /// [at] 处的 [raw] 是不是某个根的路径字符串。
  bool isRootPath(String raw, int at, [int depth = 0]) {
    if (depth > _maxHops) return _gaveUp();
    final List<String> alternatives = _alternatives(raw);
    if (alternatives.length > 1) {
      return alternatives.any((String a) => isRootPath(a, at, depth));
    }
    final String e = alternatives.single;
    if (e.endsWith('.path')) {
      return isRootDirectory(
        e.substring(0, e.length - '.path'.length),
        at,
        depth,
      );
    }
    // `p.normalize(根的路径)` / `p.canonicalize(…)` / 单参的 `p.absolute(…)` 还是那个根。
    final Match? wrapper = _samePathWrapper.matchAsPrefix(e);
    if (wrapper != null && _closes(e, wrapper.end - 1) == e.length - 1) {
      final List<String> arguments = <String>[
        for (final String a in _splitTopLevel(
          e.substring(wrapper.end, e.length - 1),
          _comma,
        ))
          if (a.trim().isNotEmpty) a,
      ];
      return arguments.length == 1 && isRootPath(arguments.single, at, depth);
    }
    final RegExpMatch? call = _bareCall.firstMatch(e);
    if (call != null) {
      return _memoized(
        _pathCalls,
        call.group(1)!,
        () => _classifyCall(
          call.group(1)!,
          (String body, int bodyAt) => isRootPath(body, bodyAt, depth + 1),
          orElse: false,
        ),
      );
    }
    final RegExpMatch? chain = _memberChain.firstMatch(e);
    if (chain == null) return false;
    return _variableIsRoot(
      chain.group(2)!,
      at,
      prefix: chain.group(1)!,
      cache: _paths,
      isRoot: (String rhs, int rhsAt) => isRootPath(rhs, rhsAt, depth + 1),
    );
  }

  /// [at] 处的 [raw] 是不是某个根目录（`Directory`）。
  bool isRootDirectory(String raw, int at, [int depth = 0]) {
    if (depth > _maxHops) return _gaveUp();
    final List<String> alternatives = _alternatives(raw);
    if (alternatives.length > 1) {
      return alternatives.any((String a) => isRootDirectory(a, at, depth));
    }
    String e = alternatives.single;
    while (e.endsWith('.absolute')) {
      e = _unwrap(e.substring(0, e.length - '.absolute'.length));
    }
    if (e == 'Directory.systemTemp') return true;
    final RegExpMatch? call = _callTail.firstMatch(e);
    if (call != null) {
      final String name = call.group(1)!;
      return _memoized(
        _directoryCalls,
        name,
        () => _classifyCall(
          name,
          (String body, int bodyAt) => isRootDirectory(body, bodyAt, depth + 1),
          orElse: _rootAccessorName.hasMatch(name),
        ),
      );
    }
    final RegExpMatch? wrapped = _directoryOf.firstMatch(e);
    if (wrapped != null) return isRootPath(wrapped.group(1)!, at, depth + 1);
    final RegExpMatch? chain = _memberChain.firstMatch(e);
    if (chain == null) return false;
    return _variableIsRoot(
      chain.group(2)!,
      at,
      prefix: chain.group(1)!,
      cache: _directories,
      isRoot: (String rhs, int rhsAt) => isRootDirectory(rhs, rhsAt, depth + 1),
    );
  }

  /// [at] 处用到的变量 [name] 是不是根（[isRoot] 判它的绑定右侧）。[prefix] 是它前面
  /// 的限定前缀（`''`、`'this.'`、`'widget.'`…）。作用域与证据强弱的规则见文件头。
  bool _variableIsRoot(
    String name,
    int at, {
    required String prefix,
    required Map<String, bool> cache,
    required bool Function(String rhs, int at) isRoot,
  }) {
    // 某个对象的成员：词法上分不清是哪个类的。
    final bool foreign = prefix.isNotEmpty && prefix != 'this.';
    final _Scope? owner = foreign
        ? null
        : _ownerScope(name, at, member: prefix == 'this.');
    final String key = foreign
        ? '.$name'
        : '$name@${owner!.start}:${owner.end}';
    return _memoized(cache, key, () {
      bool sawBinding = false;
      bool opaque = false;
      for (final _Binding b in _bindingsOf(name)) {
        final bool same = !foreign && identical(b.owner, owner);
        // 不是（或分不清是不是）同一个变量：可能是同一个成员的才看，且只取「是根」的
        // 证据。
        final bool maybeSameMember = foreign
            ? (b.owner == null || b.owner!.memberLevel)
            : (b.owner == null && owner!.memberLevel);
        if (!same && !maybeSameMember) continue;
        final List<String> alternatives = _alternatives(b.rhs);
        if (alternatives.any(
          (String alternative) => isRoot(alternative, b.at),
        )) {
          return true;
        }
        if (!same) continue;
        sawBinding = true;
        if (b.argument ||
            alternatives.any(
              (String alternative) =>
                  !_nonRootEvidence.hasMatch(alternative) &&
                  !_constructedPath.hasMatch(alternative),
            )) {
          opaque = true;
        }
      }
      return (!sawBinding || opaque) && _rootNameOnly.hasMatch(name);
    });
  }

  /// 无参函数 / getter [name] 的返回值是不是根。函数体写在同一个文件里
  /// （`=> x;` 或 `{ return x; }`）就按函数体判，任一个同名函数体是根就算；看不到函数体
  /// 时用 [orElse]。
  bool _classifyCall(
    String name,
    bool Function(String body, int at) isRoot, {
    required bool orElse,
  }) {
    final List<RegExpMatch> bodies = RegExp(
      '\\b${RegExp.escape(name)}\\b(?:\\(\\))?\\s*(?:async\\s*)?'
      r'(?:=>\s*|\{\s*return\s+)([^;]+);',
    ).allMatches(code).toList();
    if (bodies.isEmpty) return orElse;
    return bodies.any(
      (RegExpMatch m) => _alternatives(
        m.group(1)!,
      ).any((String alternative) => isRoot(alternative, m.start)),
    );
  }

  // ── 作用域 ────────────────────────────────────────────────────────────────

  /// [at] 处的名字 [name] 指的那个变量声明在哪个作用域：从使用点往外，第一层声明了它
  /// 的作用域。null = 这个文件里没有它的声明。
  _Scope? _resolve(String name, int at) {
    final Set<_Scope> declaring = _declaringScopes(name);
    if (declaring.isEmpty) return null;
    for (_Scope? s = _scopeAt(at); s != null; s = s.parent) {
      if (declaring.contains(s)) return s;
    }
    return null;
  }

  /// [at] 处的名字 [name] 归哪个作用域管：声明它的那个作用域（[_resolve]）；这个文件里
  /// 找不到声明（继承来的字段、主库文件里声明而在 part 文件里用的字段）就算在它所在的
  /// 类体 / 文件顶层上。[member]（写成 `this.名字`）：所在类的成员，不看局部变量。
  _Scope _ownerScope(String name, int at, {bool member = false}) {
    if (!member) {
      final _Scope? declared = _resolve(name, at);
      if (declared != null) return declared;
    }
    for (_Scope? s = _scopeAt(at); s != null; s = s.parent) {
      if (s.memberLevel) return s;
    }
    return _file;
  }

  _Scope _scopeAt(int offset) {
    _Scope scope = _file;
    while (true) {
      // 子作用域按起点排好、互不重叠：二分找最后一个起点不晚于 offset 的。
      final List<_Scope> children = scope.children;
      int low = 0;
      int high = children.length;
      while (low < high) {
        final int mid = (low + high) >> 1;
        if (children[mid].start <= offset) {
          low = mid + 1;
        } else {
          high = mid;
        }
      }
      if (low == 0 || offset >= children[low - 1].end) return scope;
      scope = children[low - 1];
    }
  }

  /// 声明了 [name] 的全部作用域：语句级声明（`final Directory dir = …`、`Directory dir;`）、
  /// getter、形参（带类型的、`this.` / `super.` 的、闭包里不带类型的）。
  Set<_Scope> _declaringScopes(String name) => _declarations[name] ??= () {
    final String n = RegExp.escape(name);
    final Set<_Scope> out = <_Scope>{};
    final RegExp statement = RegExp(
      '(?:(?<![\\w\$])$_notATypeName[A-Za-z_\$][\\w\$]*\\??|<[^;{}()]*>\\??)'
      '\\s+$n\\b(?=\\s*(?:=(?![=>])|;))|\\bget\\s+$n\\b',
    );
    for (final RegExpMatch m in statement.allMatches(_structure)) {
      out.add(_scopeAt(m.end - 1));
    }
    final RegExp typedParam = RegExp(
      '(?:(?:(?<![\\w\$])$_notATypeName[A-Za-z_\$][\\w\$]*\\??|>\\??)\\s+'
      '|\\b(?:this|super)\\.)$n\\b(?=\\s*(?:[,)=}\\]]|\$|in\\b))',
    );
    final RegExp untypedParam = RegExp(
      '(?:^|[(,{\\[])\\s*$n\\b(?=\\s*(?:[,)}\\]]|\$))',
    );
    for (final _Scope scope
        in _scopesMentioningInParams[name] ?? const <_Scope>[]) {
      final String params = _structure.substring(
        scope.paramsStart,
        scope.paramsEnd,
      );
      if (typedParam.hasMatch(params) ||
          (!scope.typedParamsOnly && untypedParam.hasMatch(params))) {
        out.add(scope);
        if (!scope.typedParamsOnly) {
          (_parameterScopes[name] ??= <_Scope>[]).add(scope);
        }
      }
    }
    return out;
  }();

  /// [name] 的全部绑定：`名字 = 右侧`（含 `??=`）与 getter 的函数体。
  List<_Binding> _bindingsOf(String name) => _bindings[name] ??= () {
    final String n = RegExp.escape(name);
    final List<_Binding> out = <_Binding>[];
    for (final RegExpMatch m in RegExp(
      '(?<![\\w\$])$n\\s*(?:\\?\\?)?=(?![=>])',
    ).allMatches(_structure)) {
      final List<String> rhs = _argumentsFrom(m.end);
      if (rhs.isEmpty) continue;
      final bool dotted = m.start > 0 && _structure[m.start - 1] == '.';
      final bool viaThis = dotted && _wordEndingAt(m.start - 2) == 'this';
      out.add(
        _Binding(
          rhs.first,
          m.end,
          dotted && !viaThis
              ? null
              : _ownerScope(name, m.start, member: viaThis),
        ),
      );
    }
    for (final RegExpMatch m in RegExp(
      '\\bget\\s+$n\\s*(?:async\\s*)?(?:=>\\s*|\\{\\s*return\\s+)([^;]+);',
    ).allMatches(code)) {
      if (_structure[m.start] != 'g') continue;
      out.add(_Binding(m.group(1)!, m.start, _ownerScope(name, m.start)));
    }
    _declaringScopes(name);
    for (final _Scope scope in _parameterScopes[name] ?? const <_Scope>[]) {
      out.addAll(_argumentBindings(name, scope));
    }
    return out;
  }();

  /// 形参 [name]（声明在 [scope] 的形参表里）在这个文件里能看到的实参：同名函数 / 构造
  /// 函数的调用点上对应位置（或同名命名实参）的表达式，以及 `接收者.then((x) => …)` 的
  /// 接收者。`this.x` / `super.x` 形参的实参算在它初始化的那个字段上。
  List<_Binding> _argumentBindings(String name, _Scope scope) {
    final String s = _structure;
    final String params = s.substring(scope.paramsStart, scope.paramsEnd);
    final ({int index, bool named, bool initializing})? slot = _parameterSlot(
      params,
      name,
    );
    if (slot == null) return const <_Binding>[];
    // `this.x` / `super.x` 形参初始化的是所在类的字段。
    final _Scope target = slot.initializing
        ? _ownerScope(name, scope.start, member: true)
        : scope;
    final List<_Binding> out = <_Binding>[];
    final bool parenthesized = scope.paramsStart == scope.start + 1;
    final int before = _skipSpaceBack(scope.start - 1);
    final String callee = parenthesized ? _wordEndingAt(before) : '';
    if (callee.isNotEmpty) {
      if (_notACallee.contains(callee)) return out;
      for (final RegExpMatch m in RegExp(
        '(?<![\\w\$])${RegExp.escape(callee)}\\(',
      ).allMatches(s)) {
        if (m.end - 1 == scope.start) continue;
        final List<String> arguments = _argumentsFrom(m.end);
        final String label = '$name:';
        String? rhs;
        if (slot.named) {
          for (final String argument in arguments) {
            final String a = argument.trimLeft();
            if (a.startsWith(label)) rhs = a.substring(label.length);
          }
        } else if (slot.index < arguments.length) {
          rhs = arguments[slot.index];
        }
        if (rhs == null || rhs.trim().isEmpty) continue;
        out.add(_Binding(rhs, m.end, target, argument: true));
      }
      return out;
    }
    // 闭包：`接收者.then((Directory dir) => …)` / `接收者.then((dir) { … })`。
    if (slot.index != 0 || before < 0 || s[before] != '(') return out;
    int methodEnd = _skipSpaceBack(before - 1);
    if (methodEnd >= 0 && s[methodEnd] == '>') {
      int depth = 0;
      for (; methodEnd >= 0; methodEnd--) {
        if (s[methodEnd] == '>') depth++;
        if (s[methodEnd] == '<' && --depth == 0) break;
      }
      methodEnd = _skipSpaceBack(methodEnd - 1);
    }
    if (_wordEndingAt(methodEnd) != 'then') return out;
    final int dot = _skipSpaceBack(methodEnd - 'then'.length);
    if (dot < 0 || s[dot] != '.') return out;
    int from = dot - 1;
    while (from >= 0) {
      if (s[from] == ')') {
        from = _openParen(from) - 1;
      } else if (_receiverChar.hasMatch(s[from])) {
        from--;
      } else {
        break;
      }
    }
    String receiver = code.substring(from + 1, dot).trim();
    if (receiver.startsWith('return ')) {
      receiver = receiver.substring('return '.length);
    }
    if (receiver.isNotEmpty) {
      out.add(_Binding(receiver, from + 1, target, argument: true));
    }
    return out;
  }

  /// [name] 在形参表 [params]（已掩码）里是第几个位置形参、或是不是命名形参。
  static ({int index, bool named, bool initializing})? _parameterSlot(
    String params,
    String name,
  ) {
    int depth = 0;
    int index = 0;
    bool named = false;
    int segmentStart = 0;
    ({int index, bool named, bool initializing})? check(int end) {
      final String segment = params
          .substring(segmentStart, end)
          .split('=')
          .first;
      final RegExpMatch? last = _lastWord.firstMatch(segment);
      if (last == null || last.group(1) != name) return null;
      return (
        index: index,
        named: named,
        initializing: RegExp(
          r'\b(?:this|super)\.\s*$',
        ).hasMatch(segment.substring(0, last.start)),
      );
    }

    for (int i = 0; i < params.length; i++) {
      final String c = params[i];
      final bool groupOpener =
          depth == 0 && params.substring(segmentStart, i).trim().isEmpty;
      if (c == '{' && groupOpener) {
        named = true;
        segmentStart = i + 1;
      } else if (c == '[' && groupOpener) {
        segmentStart = i + 1;
      } else if (c == '(' || c == '[' || c == '{' || c == '<') {
        depth++;
      } else if (c == ')' || c == ']' || c == '}' || c == '>') {
        if (depth == 0) {
          final ({int index, bool named, bool initializing})? hit = check(i);
          if (hit != null) return hit;
          segmentStart = i + 1;
        } else {
          depth--;
        }
      } else if (c == ',' && depth == 0) {
        final ({int index, bool named, bool initializing})? hit = check(i);
        if (hit != null) return hit;
        index++;
        segmentStart = i + 1;
      }
    }
    return check(params.length);
  }

  _Scope _buildScopes() {
    final String s = _structure;
    final List<_Scope> all = <_Scope>[];
    final List<int> open = <int>[];
    for (int i = 0; i < s.length; i++) {
      final String c = s[i];
      if (c == '{') {
        open.add(i);
      } else if (c == '}' && open.isNotEmpty) {
        all.add(_braceScope(open.removeLast(), i + 1));
      } else if (c == '=' && i + 1 < s.length && s[i + 1] == '>') {
        final _Scope? arrow = _arrowScope(i);
        if (arrow != null) all.add(arrow);
      }
    }
    all.sort((_Scope a, _Scope b) {
      final int byStart = a.start.compareTo(b.start);
      return byStart != 0 ? byStart : b.end.compareTo(a.end);
    });
    final _Scope file = _Scope(0, s.length + 1, memberLevel: true);
    final List<_Scope> stack = <_Scope>[file];
    for (final _Scope scope in all) {
      while (stack.length > 1 && scope.start >= stack.last.end) {
        stack.removeLast();
      }
      scope.parent = stack.last;
      stack.last.children.add(scope);
      stack.add(scope);
    }
    return file;
  }

  /// `{` 在 [open]、`}` 之后是 [end] 的那个块。
  _Scope _braceScope(int open, int end) {
    final String s = _structure;
    final int before = _skipModifiers(_skipSpaceBack(open - 1));
    if (before >= 0 && s[before] == ')') {
      final int paren = _openParen(before);
      if (paren >= 0) {
        final String keyword = _wordEndingAt(_skipSpaceBack(paren - 1));
        // 条件 / switch 的括号里不声明变量：块从 `{` 起，括号里用到的名字属于外层。
        if (keyword == 'if' || keyword == 'while' || keyword == 'switch') {
          return _Scope(open, end, memberLevel: false);
        }
        return _Scope(
          paren,
          end,
          memberLevel: false,
          paramsStart: paren + 1,
          paramsEnd: before,
          typedParamsOnly: keyword == 'for',
        );
      }
    }
    int headerStart = open - 1;
    while (headerStart >= 0 &&
        s[headerStart] != ';' &&
        s[headerStart] != '{' &&
        s[headerStart] != '}') {
      headerStart--;
    }
    return _Scope(
      open,
      end,
      memberLevel: RegExp(
        r'\b(?:class|mixin|extension|enum)\b',
      ).hasMatch(s.substring(headerStart + 1, open)),
    );
  }

  /// `=>` 在 [arrow] 的箭头函数：形参表到表达式结束。不是函数（getter）返回 null。
  _Scope? _arrowScope(int arrow) {
    final String s = _structure;
    final int before = _skipModifiers(_skipSpaceBack(arrow - 1));
    if (before < 0) return null;
    int start;
    int paramsStart;
    int paramsEnd;
    if (s[before] == ')') {
      start = _openParen(before);
      if (start < 0) return null;
      paramsStart = start + 1;
      paramsEnd = before;
    } else {
      // 不带括号的单个形参：`dir => …`（前面是 `(`、`,`、`=`、`:` 这类，不是 `get`）。
      final String word = _wordEndingAt(before);
      if (word.isEmpty) return null;
      start = before - word.length + 1;
      final int lead = _skipSpaceBack(start - 1);
      if (lead >= 0 && !'(,=:[{?'.contains(s[lead])) return null;
      paramsStart = start;
      paramsEnd = before + 1;
    }
    int depth = 0;
    int end = arrow + 2;
    for (; end < s.length; end++) {
      final String c = s[end];
      if (c == '(' || c == '[' || c == '{') {
        depth++;
      } else if (c == ')' || c == ']' || c == '}') {
        if (depth == 0) break;
        depth--;
      } else if (depth == 0 && (c == ';' || c == ',')) {
        break;
      }
    }
    return _Scope(
      start,
      end,
      memberLevel: false,
      paramsStart: paramsStart,
      paramsEnd: paramsEnd,
    );
  }

  int _skipSpaceBack(int i) {
    while (i >= 0 && _whitespace.hasMatch(_structure[i])) {
      i--;
    }
    return i;
  }

  /// 跳过函数体前的 `async` / `async*` / `sync*`。
  int _skipModifiers(int i) {
    final int wordEnd = i >= 0 && _structure[i] == '*' ? i - 1 : i;
    final String word = _wordEndingAt(wordEnd);
    if (word == 'async' || word == 'sync') {
      return _skipSpaceBack(wordEnd - word.length);
    }
    return i;
  }

  String _wordEndingAt(int i) {
    int start = i;
    while (start >= 0 && _identifierChar.hasMatch(_structure[start])) {
      start--;
    }
    return i < 0 ? '' : _structure.substring(start + 1, i + 1);
  }

  /// [close] 处那个右括号对应的左括号下标（找不到返回 -1）。
  int _openParen(int close) {
    int depth = 0;
    for (int i = close; i >= 0; i--) {
      if (_structure[i] == ')') depth++;
      if (_structure[i] == '(' && --depth == 0) return i;
    }
    return -1;
  }

  /// [raw] 可能取到的各个值：`??`、三目、switch 表达式的每个分支各算一个（嵌套的接着
  /// 拆），每个都去掉了包着的括号 / `await` / 级联（[_unwrap]）。拆不开就是它自己。
  static List<String> _alternatives(String raw, [int depth = 0]) {
    final String e = _unwrap(raw);
    if (depth > 6) return <String>[e];
    List<String> parts = _switchArms(e) ?? const <String>[];
    if (parts.isEmpty) {
      parts = _splitTopLevel(e, _alternativeSeparator);
      if (parts.length == 1) return <String>[e];
    }
    return <String>[
      for (final String part in parts) ..._alternatives(part, depth + 1),
    ];
  }

  /// switch 表达式 `switch (x) { 模式 => 值, … }` 各个分支的值；[e] 不是 switch 表达式
  /// 返回 null。
  static List<String>? _switchArms(String e) {
    final Match? head = _switchHead.matchAsPrefix(e);
    if (head == null) return null;
    final int subjectEnd = _closes(e, head.end - 1);
    if (subjectEnd < 0) return null;
    final String body = e.substring(subjectEnd + 1).trim();
    if (!body.startsWith('{') || !body.endsWith('}')) return null;
    return <String>[
      for (final String arm in _splitTopLevel(
        body.substring(1, body.length - 1),
        _comma,
      ))
        if (_splitTopLevel(arm, _arrow) case final List<String> sides
            when sides.length > 1)
          sides.sublist(1).join('=>'),
    ];
  }

  /// [text] 按**顶层**（不在括号 / 方括号 / 花括号 / 字符串里）出现的 [separator] 切开。
  static List<String> _splitTopLevel(String text, RegExp separator) {
    final List<String> out = <String>[];
    int depth = 0;
    String quote = '';
    int start = 0;
    for (int i = 0; i < text.length; i++) {
      final String c = text[i];
      if (quote.isNotEmpty) {
        if (c == r'\') {
          i++;
        } else if (c == quote) {
          quote = '';
        }
        continue;
      }
      if (c == "'" || c == '"') {
        quote = c;
      } else if (c == '(' || c == '[' || c == '{') {
        depth++;
      } else if (c == ')' || c == ']' || c == '}') {
        depth--;
      }
      if (depth != 0 || quote.isNotEmpty) continue;
      final Match? m = separator.matchAsPrefix(text, i);
      if (m == null || m.end == m.start) continue;
      out.add(text.substring(start, m.start));
      start = m.end;
      i = m.end - 1;
    }
    out.add(text.substring(start));
    return out;
  }

  /// 去掉 `await`、包着的一层括号、尾部的 `!`、级联调用（`根..createSync()` 的值还是
  /// 那个根）、类型转换（`根 as Directory`）。
  static String _unwrap(String raw) {
    String e = raw.trim();
    while (true) {
      final String before = e;
      e = _splitTopLevel(e, _cascade).first.trim();
      e = _splitTopLevel(e, _cast).first.trim();
      if (e.startsWith('await ')) e = e.substring('await '.length).trim();
      if (e.endsWith('!')) e = e.substring(0, e.length - 1).trim();
      if (e.startsWith('(') && _closes(e, 0) == e.length - 1) {
        e = e.substring(1, e.length - 1).trim();
      }
      // 整个字面量只是一个插值（`'${root.path}'`）：就是那个表达式。
      final RegExpMatch? sole = _soleInterpolation.firstMatch(e);
      if (sole != null) e = (sole.group(1) ?? sole.group(2)!).trim();
      if (e == before) return e;
    }
  }

  /// [text] 里 [open] 处那个左括号对应的右括号下标（找不到返回 -1）。
  static int _closes(String text, int open) {
    int depth = 0;
    for (int i = open; i < text.length; i++) {
      if (text[i] == '(') depth++;
      if (text[i] == ')' && --depth == 0) return i;
    }
    return -1;
  }

  /// 从 [start] 起按顶层逗号切出的实参文本，到所在的括号 / 方括号收口、或语句结束为止。
  List<String> _argumentsFrom(int start) {
    final List<String> out = <String>[];
    final StringBuffer current = StringBuffer();
    int depth = 0;
    String quote = '';
    int i = start;
    for (; i < code.length; i++) {
      final String c = code[i];
      if (quote.isNotEmpty) {
        current.write(c);
        if (c == r'\' && i + 1 < code.length) {
          current.write(code[++i]);
        } else if (c == quote) {
          quote = '';
        }
        continue;
      }
      if (c == "'" || c == '"') {
        quote = c;
      } else if (c == '(' || c == '[' || c == '{') {
        depth++;
      } else if (c == ')' || c == ']' || c == '}') {
        if (depth == 0) break;
        depth--;
      } else if (depth == 0 && (c == ',' || c == ';')) {
        out.add(current.toString());
        current.clear();
        if (c == ';') return out;
        continue;
      }
      current.write(c);
    }
    if (current.toString().trim().isNotEmpty) out.add(current.toString());
    return out;
  }

  static String _segmentText(String raw) {
    final String e = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    final RegExpMatch? literal = RegExp(
      r'''^['"]([^'"$]*)['"]$''',
    ).firstMatch(e);
    return literal?.group(1) ?? e;
  }
}

/// 路径构造的上下文：字面量前 120 个字符里出现过它，才算「在拼路径」。
final RegExp _pathContext = RegExp(
  r'(?:\b(?:p|path)\.join(?:All)?\(|Directory\(|File\()',
);

/// [root] 下全部手写 `.dart`（不含生成文件），路径用 `/`。
List<File> dartSourcesUnder(String root) {
  final Directory dir = Directory(root);
  if (!dir.existsSync()) return const <File>[];
  return dir
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .where(
        (File f) => f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'),
      )
      .toList();
}

/// 注释换成等长空白后的源码（文档里举的目录名不算派生点）。
String codeOf(File file) => maskComments(file.readAsStringSync());

String posixPath(File file) => file.path.replaceAll(r'\', '/');

void _count(DerivationCounts counts, String file, String key) {
  final Map<String, int> ofFile = counts[file] ??= <String, int>{};
  ofFile[key] = (ofFile[key] ?? 0) + 1;
}

/// 每个文件里的「根 + 路径段」派生点（[rootDerivationSitesIn]），按
/// [derivationSiteKey]（所在声明 + 段形态）计处数。
DerivationCounts rootDerivations(Iterable<File> sources) {
  final DerivationCounts out = <String, Map<String, int>>{};
  for (final File f in sources) {
    for (final RootDerivationSite site in rootDerivationSitesIn(codeOf(f))) {
      _count(out, posixPath(f), derivationSiteKey(site));
    }
  }
  return out;
}

/// [hits]（文件 → 键 → 多出来的处数）里每个键的全部出现位置 `文件:行号  键  段`。同一
/// 个键在清单里已有几处时，多出来的是其中哪一处分不出来，全部列出。
String describeRootDerivations(Iterable<File> sources, DerivationCounts hits) =>
    <String>[
      for (final File f in sources)
        if (hits[posixPath(f)] case final Map<String, int> ofFile)
          for (final RootDerivationSite site in rootDerivationSitesIn(
            codeOf(f),
          ))
            if (ofFile[derivationSiteKey(site)] case final int extra)
              '${posixPath(f)}:${site.line}  ${derivationSiteKey(site)}  '
                  '${site.segment}（这个键比清单多 $extra 处）',
    ].join('\n');

/// 直接调平台接口取 Application Support 目录的文件（应当只有 `AppPaths` 自己）。
List<String> directPlatformSupportCalls(Iterable<File> sources) => <String>[
  for (final File f in sources)
    if (codeOf(f).contains('getApplicationSupportDirectory(')) posixPath(f),
];

/// 每个文件里在路径构造上下文中手写出来的登记区域名（[areaNames] 来自登记表），按名字
/// 计处数。[registryFiles]（登记表自己的定义文件）不算。
DerivationCounts registeredNameLiterals(
  Iterable<File> sources, {
  required Set<String> areaNames,
  required Set<String> registryFiles,
}) {
  final RegExp quoted = RegExp(
    '[\'"](${areaNames.map(RegExp.escape).join('|')})[\'"]',
  );
  final DerivationCounts out = <String, Map<String, int>>{};
  for (final File f in sources) {
    final String path = posixPath(f);
    if (registryFiles.any(path.endsWith)) continue;
    final String code = codeOf(f);
    for (final RegExpMatch m in quoted.allMatches(code)) {
      final int from = m.start < 120 ? 0 : m.start - 120;
      if (!_pathContext.hasMatch(code.substring(from, m.start))) continue;
      _count(out, path, m.group(1)!);
    }
  }
  return out;
}

/// 清单的两个方向，按（文件，键，处数）比：[actual] 比清单多出来的处数 = 新增
/// （要拦——同一个声明里再写一处同形态的派生点也算）；清单比 [actual] 多出来的处数
/// = 迁走了却没收紧清单（也要红，否则腾出来的额度会被新的派生点悄悄用掉）。
({DerivationCounts added, DerivationCounts stale}) ratchetDiff({
  required DerivationCounts actual,
  required DerivationCounts baseline,
}) {
  DerivationCounts minus(DerivationCounts a, DerivationCounts b) {
    final DerivationCounts out = <String, Map<String, int>>{};
    for (final MapEntry<String, Map<String, int>> file in a.entries) {
      for (final MapEntry<String, int> e in file.value.entries) {
        final int extra = e.value - (b[file.key]?[e.key] ?? 0);
        if (extra > 0) (out[file.key] ??= <String, int>{})[e.key] = extra;
      }
    }
    return out;
  }

  return (added: minus(actual, baseline), stale: minus(baseline, actual));
}

/// 几张按原因分开的清单合成一张（同一个文件的同一个键，处数相加）。
DerivationCounts mergeDerivationCounts(Iterable<DerivationCounts> lists) {
  final DerivationCounts out = <String, Map<String, int>>{};
  for (final DerivationCounts list in lists) {
    for (final MapEntry<String, Map<String, int>> file in list.entries) {
      for (final MapEntry<String, int> e in file.value.entries) {
        final Map<String, int> ofFile = out[file.key] ??= <String, int>{};
        ofFile[e.key] = (ofFile[e.key] ?? 0) + e.value;
      }
    }
  }
  return out;
}
