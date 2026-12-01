// 平台通道契约的唯一源守卫（架构重构 Q3，审计 platform-channel-no-contract）。
//
// 通道名 / 平台 / Android 引擎矩阵 / 方法表只在 `tool/platform_channels/manifest.dart`
// 声明一次，各语言的常量、Android 引擎绑定（含建通道）、各端方法分发骨架由
// `tool/gen_platform_channels.dart` 生成。本守卫保证：生成物不过期；任何语言里开通道的
// 构造调用都不手写未登记的名字；清单声明的每个平台确实有原生侧；登记了方法的通道各端
// 都经生成的分发骨架收发；Android 每个 Flutter 引擎都经生成的绑定入口装通道。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/gen_platform_channels.dart';
import '../../tool/platform_channels/manifest.dart';

/// `app.fushi*/…` 前缀的名字字面量（不论出现在哪）：app 通道名只许出现在生成物里。
final RegExp _appChannelLiteral = RegExp(
  r'''['"]((?:app\.fushi[a-z.]*)/[A-Za-z0-9_/.:-]+)['"]''',
);

/// 各语言「开一条平台通道」的构造调用：类名以 `MethodChannel` / `EventChannel` /
/// `BasicMessageChannel` / `ContractChannel` 结尾的一切类型（含子类，如
/// `FushiMethodChannel`、Swift 的 `FlutterMethodChannel`，可带 `.init`）、C++ 的
/// `flutter::MethodChannel<…>(`（含 `make_unique<…MethodChannel<…>>(`）、GLib 的
/// `fl_*_channel_new(`。
final RegExp _channelCtor = RegExp(
  r'(?<!\w)(?:(?:_?[A-Z]\w*)?(?:Method|Event|BasicMessage|Contract)Channel'
  r'(?:<[^<>()]*(?:<[^<>()]*>[^<>()]*)*>)?>?\s*(?:\.init\s*)?|'
  r'fl_(?:method|event|basic_message)_channel_new\s*)\(',
);

/// Objective-C 的 `[FlutterMethodChannel methodChannelWithName:<名字> binaryMessenger:…]`。
final RegExp _objcChannelCtor = RegExp(
  r'(?:methodChannel|eventChannel|messageChannel)WithName:\s*([^\]]*?)\s+\w+:',
);

/// 清单生成的通道名常量（四种语言）。
final RegExp _generatedNameRef = RegExp(
  r'^(?:ChannelNames\.[A-Z][A-Z0-9_]*|FushiChannelName\.\w+|'
  r'fushi_channels::k\w+|FushiChannels\.\w+)$',
);

/// 不含插值的字符串字面量（C++ 可带 `L` 前缀，ObjC 可带 `@`）。
final RegExp _plainLiteral = RegExp(r'''^[L@]?(['"])([^'"\\$\n]*)\1$''');

/// 含插值的字符串字面量：Dart / Kotlin 的 `$x` / `${x}`，Swift 的 `\(x)`。
final RegExp _interpolatedLiteral = RegExp(r'''^(['"])(.*)\1$''');

/// 可追到声明的标识符（可带 `Self.` / `self.` / `this.` / 类型名限定）。
final RegExp _identifierRef = RegExp(
  r'^(?:(?:Self|self|this|_?[A-Z]\w*)\.)?(_?[A-Za-z]\w*)$',
);

/// 按顶层分隔符 [sep] 切表达式（忽略括号与字符串里的分隔符）。尖括号只在切实参时
/// 算括号（C++ 模板实参里的逗号）；`->` / `>=` 不算。
List<String> _splitTopLevel(String text, String sep, {bool angle = false}) {
  final List<String> out = <String>[];
  int depth = 0;
  String? quote;
  int start = 0;
  for (int i = 0; i < text.length; i++) {
    final String c = text[i];
    if (quote != null) {
      if (c == r'\') {
        i++;
      } else if (c == quote) {
        quote = null;
      }
      continue;
    }
    if (c == '"' || c == "'") {
      quote = c;
    } else if ('([{'.contains(c) || (angle && c == '<')) {
      depth++;
    } else if (')]}'.contains(c) ||
        (angle &&
            c == '>' &&
            i > 0 &&
            text[i - 1] != '-' &&
            text[i - 1] != '=')) {
      depth--;
    } else if (c == sep && depth == 0) {
      out.add(text.substring(start, i).trim());
      start = i + 1;
    }
  }
  final String last = text.substring(start).trim();
  if (last.isNotEmpty || out.isNotEmpty) out.add(last);
  return out;
}

/// 一次构造调用的名字实参；`null` = 这是构造函数声明（`this.name` / `super.name`
/// 形参），不是开通道。
String? _nameArgument(String path, String args) {
  final List<String> parts = _splitTopLevel(args, ',', angle: true);
  if (parts.isEmpty) return '';
  if (parts.any((String a) => RegExp(r'^(?:this|super)\.\w+$').hasMatch(a))) {
    return null;
  }
  if (path.endsWith('.dart')) return parts.first;
  if (path.endsWith('.swift')) {
    for (final String a in parts) {
      final RegExpMatch? m = RegExp(r'^name\s*:\s*([\s\S]+)$').firstMatch(a);
      if (m != null) return m[1]!.trim();
    }
    return '';
  }
  // Java / Kotlin / C++ / GLib：(messenger, name, …)。
  return parts.length > 1 ? parts[1] : '';
}

/// 通道名实参的判定结果。
sealed class _NameVerdict {
  const _NameVerdict();
}

/// 清单生成的常量（或经同文件常量转一手）。
final class _Generated extends _NameVerdict {
  const _Generated();
}

/// 解析到一个确定的字符串值。
final class _Literal extends _NameVerdict {
  const _Literal(this.value);
  final String value;
}

/// 「前缀 + 运行期后缀」：[prefix] 是解析出来的字面前缀。
final class _Dynamic extends _NameVerdict {
  const _Dynamic(this.prefix);
  final String prefix;
}

/// 通道包装类转发自己构造时收到的名字（`FushiContractChannel` 的
/// `MethodChannel(name)`）：包装类的构造调用本身也在被检查之列。
final class _Delegated extends _NameVerdict {
  const _Delegated();
}

final class _Unresolved extends _NameVerdict {
  const _Unresolved(this.why);
  final String why;
}

/// 把 [at] 处的名字实参 [expr] 追到底：同文件里、按词法作用域在 [at] 可见的最内层同名
/// 常量 / 字段声明。
_NameVerdict _resolveName(String expr, String src, int at, [int depth = 0]) {
  final String e = expr.trim();
  if (depth > 8) return _Unresolved('$e：常量链太深');
  if (_generatedNameRef.hasMatch(e)) return const _Generated();
  final RegExpMatch? plain = _plainLiteral.firstMatch(e);
  if (plain != null) return _Literal(plain[2]!);
  final List<String> operands = _splitTopLevel(e, '+');
  if (operands.length > 1) {
    return switch (_resolveName(operands.first, src, at, depth + 1)) {
      _Literal(:final String value) => _Dynamic(value),
      _ => _Unresolved('$e：拼接的头一段追不到字面前缀常量'),
    };
  }
  final RegExpMatch? interp = _interpolatedLiteral.firstMatch(e);
  if (interp != null) {
    final String body = interp[2]!;
    final RegExpMatch? first = RegExp(
      r'\$\{?(\w+)\}?|\\\((\w+)\)',
    ).firstMatch(body);
    if (first == null) return _Unresolved('$e：看不懂的字面量');
    final String head = body.substring(0, first.start);
    if (head.isNotEmpty) return _Dynamic(head);
    return switch (_resolveName(first[1] ?? first[2]!, src, at, depth + 1)) {
      _Literal(:final String value) => _Dynamic(value),
      _ => _Unresolved('$e：插值的头一段追不到字面前缀常量'),
    };
  }
  final RegExpMatch? id = _identifierRef.firstMatch(e);
  if (id == null) return _Unresolved('$e：名字实参不是常量 / 字面量 / 标识符');
  final String name = RegExp.escape(id[1]!);
  // 在 [at] 可见的同名声明：声明所在块包住 [at]，取最内层那个（同文件不同类型里的
  // 同名 `static let channelName` 各管各的）。
  RegExpMatch? decl;
  int declScope = -1;
  for (final RegExpMatch d in RegExp(
    r'\b(?:const|final|var|let|val|static|constexpr|char|String|auto)\b'
    '[^\\n=;(){}]*?\\b$name\\b\\s*(?:\\[\\])?\\s*'
    r'(?::\s*[\w.<>?\[\] *]+)?\s*=(?!=)\s*([^;\n]+)',
  ).allMatches(src)) {
    // C++ 的 namespace 块（含匿名 namespace）不限制本翻译单元里的可见性。
    (int, int) scope = _enclosingBlock(src, d.start);
    while (scope.$1 > 0 &&
        RegExp(
          r'\bnamespace(?:\s+[\w:]+)?\s*$',
        ).hasMatch(src.substring(0, scope.$1))) {
      scope = _enclosingBlock(src, scope.$1);
    }
    final (int start, int end) = scope;
    if (start <= at && at < end && start >= declScope) {
      decl = d;
      declScope = start;
    }
  }
  if (decl != null) return _resolveName(decl[1]!, src, decl.start, depth + 1);
  // 包装类：`XxxChannel(this.<name>` / `XxxChannel(super.<name>`，它的调用点也被查。
  final bool delegated = RegExp(
    r'(?<!\w)_?[A-Z]\w*(?:Method|Event|BasicMessage|Contract)Channel'
    '(?:\\.\\w+)?\\(\\s*(?:this|super)\\.$name\\b',
  ).hasMatch(src);
  return delegated ? const _Delegated() : _Unresolved('$e：在这里可见的范围里找不到它的常量声明');
}

/// 从 [offset] 所在的花括号块里取出整块（含首尾花括号）。
(int, int) _enclosingBlock(String src, int offset) {
  int depth = 0;
  int start = 0;
  for (int i = offset - 1; i >= 0; i--) {
    if (src[i] == '}') depth++;
    if (src[i] == '{') {
      if (depth == 0) {
        start = i;
        break;
      }
      depth--;
    }
  }
  depth = 0;
  for (int i = offset; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}') {
      if (depth == 0) return (start, i + 1);
      depth--;
    }
  }
  return (start, src.length);
}

/// 从 [offset] 之后第一个 `{` 起配对到它的 `}`（方法体）。
(int, int) _bodyAfter(String src, int offset) {
  final int open = src.indexOf('{', offset);
  if (open < 0) return (offset, offset);
  int depth = 0;
  for (int i = open; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}') {
      depth--;
      if (depth == 0) return (open, i + 1);
    }
  }
  return (open, src.length);
}

/// 生成的 Android 绑定入口调用：`FushiEngineChannels.bind<Engine>Engine(<引擎变量>`。
final RegExp _androidBind = RegExp(
  r'FushiEngineChannels\.bind(\w+)Engine\(\s*(\w+)',
);

/// [name] 在 [offset] 处可见的作用域：往前找它最近的声明（Java `T name` / Kotlin
/// `val|var name`），取声明所在的块（先声明、在 try 块里赋值也照样算）；找不到声明
/// （字段由别处声明）就是整个文件。
(int, int) _varScope(String src, String name, int offset) {
  final String n = RegExp.escape(name);
  final Iterable<RegExpMatch> decls = RegExp(
    r'(?:\b(?:val|var)\s+|'
    r'\b(?!(?:return|else|new|throw|case|this)\b)[A-Za-z_][\w.<>?]*\s+)'
    '$n'
    r'\b\s*[:=;]',
  ).allMatches(src.substring(0, offset));
  if (decls.isEmpty) return (0, src.length);
  return _enclosingBlock(src, decls.last.start);
}

/// 一个 Android 源文件里「造引擎 / 拿到引擎」的调用点数，以及没给那个引擎装通道的点。
///
/// 调用点：自建引擎（`new FlutterEngine(` / Kotlin `FlutterEngine(` / FlutterEngineGroup
/// 的 `createAndRun*Engine(`）、FlutterActivity 自建的主引擎（`configureFlutterEngine(`
/// 的形参）、放进 FlutterEngineCache 的引擎（`.put(id, <引擎>)`）。每处都要落到一个变量
/// 上，且所在块（configureFlutterEngine 是方法体）里对同一个变量调生成的
/// `FushiEngineChannels.bind<Engine>Engine`——按调用点判，不按文件判。
(int, List<String>) _androidEngineSites(String path, String src) {
  final RegExp construct = RegExp(
    r'(?:\bnew\s+(?:io\.flutter\.embedding\.engine\.)?FlutterEngine\s*\(|'
    r'(?<![\w.])FlutterEngine\s*\(|'
    r'\bcreateAndRun\w*Engine\s*\()',
  );
  final RegExp configure = RegExp(
    r'\bconfigureFlutterEngine\s*\(\s*(?:@\w+\s+)*(?:final\s+)?'
    r'(?:[\w.]*FlutterEngine\s+(\w+)|(\w+)\s*:\s*[\w.]*FlutterEngine)',
  );
  final RegExp cachePut = RegExp(
    r'(?:FlutterEngineCache\.getInstance\(\)|\b(\w+))\s*\.\s*put\s*\(',
  );
  final List<String> problems = <String>[];
  int sites = 0;
  String at(int offset) => '$path:${_lineOf(src, offset)}';
  bool bindsIn((int, int) range, String engineVar) => _androidBind
      .allMatches(src.substring(range.$1, range.$2))
      .any((RegExpMatch b) => b[2] == engineVar);

  for (final RegExpMatch m in construct.allMatches(src)) {
    sites++;
    // 造出来的引擎落到哪个变量：`x = [new ][a.b(…).]` 紧挨着调用。
    final int stmt = src.lastIndexOf(RegExp(r'[;{}\n]'), m.start) + 1;
    final RegExpMatch? lhs = RegExp(
      r'(\w+)\s*(?::\s*[\w.<>?]+)?\s*=\s*(?:new\s+)?'
      r'(?:[\w.]+(?:\([^()]*\))?\.)*$',
    ).firstMatch(src.substring(stmt, m.start));
    if (lhs == null) {
      problems.add('${at(m.start)}: 造出的引擎没落到变量上，无从查它装没装通道');
    } else if (!bindsIn(_varScope(src, lhs[1]!, m.start), lhs[1]!)) {
      problems.add('${at(m.start)}: ${lhs[1]} 建了引擎却没在同一块里 bind');
    }
  }

  for (final RegExpMatch m in configure.allMatches(src)) {
    sites++;
    final String param = m[1] ?? m[2]!;
    if (!bindsIn(_bodyAfter(src, m.end), param)) {
      problems.add('${at(m.start)}: configureFlutterEngine 没给 $param bind');
    }
  }

  final Set<String> cacheVars = <String>{
    for (final RegExpMatch c in RegExp(
      r'(\w+)\s*(?::\s*[\w.]+)?\s*=\s*FlutterEngineCache\.getInstance\(\)',
    ).allMatches(src))
      c[1]!,
  };
  for (final RegExpMatch m in cachePut.allMatches(src)) {
    if (m[1] != null && !cacheVars.contains(m[1])) continue;
    sites++;
    final List<String> args = _splitTopLevel(_callArgs(src, m.end - 1), ',');
    final String engineVar = args.length > 1 ? args[1] : '';
    if (!RegExp(r'^\w+$').hasMatch(engineVar) ||
        !bindsIn(_enclosingBlock(src, m.start), engineVar)) {
      problems.add(
        '${at(m.start)}: 放进 FlutterEngineCache 的 $engineVar 没在同一块里 bind',
      );
    }
  }
  return (sites, problems);
}

const List<String> _scanRoots = <String>[
  'lib',
  'integration_test',
  'test_driver',
  'android/app/src/main',
  'ios/Runner',
  'macos/Runner',
  'apple',
  'windows/runner',
  'linux',
];

const Set<String> _scanExtensions = <String>{
  '.dart',
  '.java',
  '.kt',
  '.swift',
  '.m',
  '.mm',
  '.h',
  '.cc',
  '.cpp',
};

String _rel(File f) => f.path.replaceAll(r'\', '/');

List<File> _sources(String root) {
  final Directory dir = Directory(root);
  if (!dir.existsSync()) return const <File>[];
  return dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((File f) => _scanExtensions.any((String e) => f.path.endsWith(e)))
      // `flutter/ephemeral/` 是工具链生成的插件软链与注册器，不是本仓源码。
      .where((File f) => !_rel(f).contains('/flutter/ephemeral/'))
      .toList();
}

String _upperCamel(String s) => s[0].toUpperCase() + s.substring(1);

String _upperSnake(String camel) => camel
    .replaceAllMapped(
      RegExp(r'([a-z0-9])([A-Z])'),
      (Match m) => '${m[1]}_${m[2]}',
    )
    .toUpperCase();

String _snake(String camel) => _upperSnake(camel).toLowerCase();

/// 去掉 `//` 行注释与 `/* … */` 块注释（字符串里的 `//`——如 URL——不受影响的近似：
/// 只认行首或空白后的 `//`）。
String _stripComments(String src) => src
    .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
    .replaceAllMapped(
      RegExp(r'(^|\s)//[^\n]*', multiLine: true),
      (Match m) => m[1]!,
    );

/// 从 [open]（左括号下标）起配对到右括号，返回括号内的参数原文。
String _callArgs(String src, int open) {
  int depth = 0;
  for (int i = open; i < src.length; i++) {
    final String c = src[i];
    if (c == '(') depth++;
    if (c == ')') {
      depth--;
      if (depth == 0) return src.substring(open + 1, i);
    }
  }
  return src.substring(open + 1);
}

int _lineOf(String src, int offset) =>
    '\n'.allMatches(src.substring(0, offset)).length + 1;

void main() {
  final Set<String> generated = kPlatformChannelOutputs.keys.toSet();
  Iterable<File> handWritten(Iterable<String> roots) =>
      roots.expand(_sources).where((File f) => !generated.contains(_rel(f)));
  String readAll(Iterable<File> files) =>
      files.map((File f) => _stripComments(f.readAsStringSync())).join('\n');

  test('清单自检通过', () {
    expect(validateChannelSpecs(kChannelSpecs), isEmpty);
    final Set<String> names = kChannelSpecs
        .map((ChannelSpec s) => s.name)
        .toSet();
    for (final String n in <String>[
      ...kPluginOwnedChannels.keys,
      ...kThirdPartyChannels.keys,
    ]) {
      expect(names.contains(n), isFalse, reason: '$n 既在清单又在豁免表');
    }
  });

  test('生成物与清单一致（过期就跑 dart tool/gen_platform_channels.dart）', () {
    for (final MapEntry<String, String Function(List<ChannelSpec>)> out
        in kPlatformChannelOutputs.entries) {
      final File file = File(out.key);
      expect(file.existsSync(), isTrue, reason: out.key);
      final String want = out.value(kChannelSpecs);
      final String have = file.readAsStringSync().replaceAll('\r\n', '\n');
      if (out.key.endsWith('.dart')) {
        expect(
          normalizeDartForCompare(have),
          normalizeDartForCompare(want),
          reason: '${out.key} 过期',
        );
      } else {
        expect(have, want, reason: '${out.key} 过期');
      }
    }
  });

  test('生成物以外不手写 app 通道名（新通道先进清单）', () {
    final List<String> offenders = <String>[];
    int scanned = 0;
    for (final File f in handWritten(_scanRoots)) {
      scanned++;
      final String src = _stripComments(f.readAsStringSync());
      for (final RegExpMatch m in _appChannelLiteral.allMatches(src)) {
        final String name = m[1]!;
        if (kPluginOwnedChannels.containsKey(name)) continue;
        offenders.add('${_rel(f)}:${_lineOf(src, m.start)}: $name');
      }
    }
    expect(scanned, greaterThan(500), reason: '扫描规模哨兵：源码确实被枚举到了');
    expect(
      offenders,
      isEmpty,
      reason:
          '改用生成的常量（FushiChannels / ChannelNames / '
          'FushiChannelName / fushi_channels::k…）',
    );
  });

  test('任何语言开通道时的名字实参都追到生成常量或逐条登记（不按前缀放行）', () {
    final Set<String> allowed = <String>{
      ...kPluginOwnedChannels.keys,
      ...kThirdPartyChannels.keys,
    };
    final Set<String> seen = <String>{};
    final Set<String> seenPrefixes = <String>{};
    final List<String> offenders = <String>[];
    int ctorCalls = 0;
    for (final File f in handWritten(_scanRoots)) {
      final String path = _rel(f);
      final String src = _stripComments(f.readAsStringSync());
      final List<(int, String)> names = <(int, String)>[
        for (final RegExpMatch m in _channelCtor.allMatches(src))
          if (_nameArgument(path, _callArgs(src, m.end - 1))
              case final String arg)
            (m.start, arg),
        for (final RegExpMatch m in _objcChannelCtor.allMatches(src))
          (m.start, m[1]!),
      ];
      for (final (int at, String arg) in names) {
        ctorCalls++;
        final String where = '$path:${_lineOf(src, at)}';
        switch (_resolveName(arg, src, at)) {
          case _Generated() || _Delegated():
            break;
          case _Literal(:final String value):
            if (allowed.contains(value)) {
              seen.add(value);
            } else {
              offenders.add('$where: $value 没登记（app 通道进清单、用生成常量）');
            }
          case _Dynamic(:final String prefix):
            if (kThirdPartyChannelPrefixes.containsKey(prefix)) {
              seenPrefixes.add(prefix);
            } else {
              offenders.add(
                '$where: 动态名前缀 $prefix 没在 kThirdPartyChannelPrefixes 登记',
              );
            }
          case _Unresolved(:final String why):
            offenders.add('$where: $why');
        }
      }
    }
    expect(ctorCalls, greaterThan(50), reason: '构造调用确实被扫到了');
    expect(
      offenders,
      isEmpty,
      reason:
          'app 通道进清单、用生成常量；第三方插件通道在 kThirdPartyChannels / '
          'kThirdPartyChannelPrefixes 逐条登记并写明理由',
    );
    expect(
      kThirdPartyChannels.keys.toSet().difference(seen),
      isEmpty,
      reason: 'kThirdPartyChannels 里有已经没人开的条目，删掉',
    );
    expect(
      kThirdPartyChannelPrefixes.keys.toSet().difference(seenPrefixes),
      isEmpty,
      reason: 'kThirdPartyChannelPrefixes 里有已经没人开的条目，删掉',
    );
  });

  test('名字实参判定拦得住各种绕法（变异自检）', () {
    String? verdict(String path, String src) {
      final String code = _stripComments(src);
      for (final RegExpMatch m in _channelCtor.allMatches(code)) {
        final String? arg = _nameArgument(path, _callArgs(code, m.end - 1));
        if (arg == null) continue;
        return switch (_resolveName(arg, code, m.start)) {
          _Generated() => 'generated',
          _Delegated() => 'delegated',
          _Literal(:final String value) => 'literal:$value',
          _Dynamic(:final String prefix) => 'dynamic:$prefix',
          _Unresolved() => 'unresolved',
        };
      }
      return null;
    }

    final Map<(String, String), String?> cases = <(String, String), String?>{
      ('a.dart', "MethodChannel('fushi/x')"): 'literal:fushi/x',
      ('a.dart', "const _n = 'fushi/v'; f() => MethodChannel(_n);"):
          'literal:fushi/v',
      ('a.dart', "FushiMethodChannel('fushi/s', platforms: {})"):
          'literal:fushi/s',
      ('a.dart', "services.MethodChannel('fushi/p')"): 'literal:fushi/p',
      ('a.dart', 'MethodChannel(name)'): 'unresolved',
      ('a.dart', r"const String kP = 'p/'; f() => MethodChannel('$kP$id');"):
          'dynamic:p/',
      ('a.dart', r"MethodChannel('${kQ}x')"): 'unresolved',
      ('a.dart', "MethodChannel(a + 'x')"): 'unresolved',
      ('a.dart', "const String kP = 'p/'; f() => MethodChannel(kP + id);"):
          'dynamic:p/',
      ('a.dart', 'MethodChannel(FushiChannels.anki.name)'): 'unresolved',
      ('a.dart', 'EventChannel(FushiChannels.anki)'): 'generated',
      (
        'a.swift',
        'let c = FlutterMethodChannel.init(name: "fushi/sw", binaryMessenger: m)',
      ): 'literal:fushi/sw',
      (
        'a.swift',
        'static let channelName = FushiChannelName.anki\n'
            'let c = FlutterMethodChannel(name: Self.channelName, binaryMessenger: m)',
      ): 'generated',
      (
        'a.swift',
        'class A { static let channelName = FushiChannelName.anki }\n'
            'class B {\n  static let channelName = "fushi/b"\n'
            '  func r() { FlutterMethodChannel(name: channelName, '
            'binaryMessenger: m) }\n}',
      ): 'literal:fushi/b',
      (
        'a.cc',
        'namespace {\nconstexpr const char* kC = "fushi/ns";\n}\n'
            'void r() { fl_method_channel_new(messenger, kC, codec); }',
      ): 'literal:fushi/ns',
      (
        'a.cc',
        'void a() { constexpr const char* kC = fushi_channels::kAnki; }\n'
            'void r() { fl_method_channel_new(messenger, kC, codec); }',
      ): 'unresolved',
      ('a.java', 'new MethodChannel(messenger, "fushi/j")'): 'literal:fushi/j',
      ('a.kt', 'val c = MethodChannel(messenger, channelFor(id))'):
          'unresolved',
      (
        'a.cc',
        'constexpr const char* kC = fushi_channels::kAnki;\n'
            'fl_method_channel_new(messenger, kC, codec);',
      ): 'generated',
      (
        'a.cpp',
        'std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>('
            'messenger, "fushi/cpp", &codec)',
      ): 'literal:fushi/cpp',
      (
        'a.dart',
        'class XMethodChannel { XMethodChannel(this.name); final String name; '
            'get c => MethodChannel(name); }',
      ): 'delegated',
      (
        'a.dart',
        'class W { const W(this.name); final String name; '
            'get c => MethodChannel(name); }',
      ): 'unresolved',
    };
    for (final MapEntry<(String, String), String?> c in cases.entries) {
      expect(verdict(c.key.$1, c.key.$2), c.value, reason: c.key.$2);
    }
    expect(
      _objcChannelCtor
          .firstMatch(
            '[FlutterMethodChannel methodChannelWithName:@"fushi/o" '
            'binaryMessenger:m]',
          )
          ?.group(1),
      '@"fushi/o"',
    );
  });

  test('清单里每条 Dart 条目都有人用（不留死条目）', () {
    final String dart = readAll(
      handWritten(<String>['lib', 'integration_test']),
    );
    // 已知死通道（BUG-5670）：原生侧仍注册、Dart 调用方已删。修掉后从这里移除。
    const Set<String> knownDead = <String>{'cloudflareProxyBrowser'};
    final List<String> unused = <String>[
      for (final ChannelSpec s in kChannelSpecs)
        if (!knownDead.contains(s.id) &&
            !RegExp(
              '(FushiChannels|FushiPlatformViews)\\.${s.id}\\b',
            ).hasMatch(dart))
          s.id,
    ];
    expect(unused, isEmpty);
    for (final String id in knownDead) {
      expect(
        RegExp('(FushiChannels|FushiPlatformViews)\\.$id\\b').hasMatch(dart),
        isFalse,
        reason: '$id 已有 Dart 调用方，从 knownDead 移除并关 BUG-5670 对应条',
      );
    }
  });

  test('清单声明的每个平台都有原生侧', () {
    final String apple = readAll(
      handWritten(<String>['ios/Runner', 'macos/Runner', 'apple']),
    );
    final String windows = readAll(handWritten(<String>['windows/runner']));
    final String linux = readAll(handWritten(<String>['linux']));
    final List<String> missing = <String>[];
    for (final ChannelSpec s in kChannelSpecs) {
      for (final ChannelPlatform p in s.platforms) {
        final bool ok = switch (p) {
          // Android 通道由生成的 FushiEngineChannels.bind<Engine>Engine 建、handler 由
          // binder 接口方法交回，漏实现 javac / kotlinc 就拦下，这里不再查名字引用。
          ChannelPlatform.android => s.androidEngines.isNotEmpty,
          ChannelPlatform.ios || ChannelPlatform.macos =>
            apple.contains('FushiChannelName.${s.id}') ||
                // 原生侧在打过补丁的第三方插件里（ci/patches），插件包不能引用 app 常量。
                (s.id == 'contentRuleList' &&
                    File(
                      '../ci/patches/hosted/flutter_inappwebview_${p.name}-1.1.2/'
                      '${p.name}/Classes/InAppWebView/FushiContentRuleLists.swift',
                    ).readAsStringSync().contains('"${s.name}"')),
          ChannelPlatform.windows => windows.contains(
            'fushi_channels::k${_upperCamel(s.id)}',
          ),
          ChannelPlatform.linux => linux.contains(
            'fushi_channels::k${_upperCamel(s.id)}',
          ),
        };
        if (!ok) missing.add('${s.id} @ ${p.name}');
      }
    }
    expect(missing, isEmpty);
  });

  test('登记了方法的通道各端都经生成的分发骨架收发', () {
    final Map<ChannelPlatform, String> native = <ChannelPlatform, String>{
      ChannelPlatform.android: readAll(
        handWritten(<String>['android/app/src/main']),
      ),
      ChannelPlatform.ios: readAll(
        handWritten(<String>['ios/Runner', 'apple']),
      ),
      ChannelPlatform.macos: readAll(
        handWritten(<String>['macos/Runner', 'apple']),
      ),
      ChannelPlatform.windows: readAll(handWritten(<String>['windows/runner'])),
      ChannelPlatform.linux: readAll(handWritten(<String>['linux'])),
    };
    final List<String> missing = <String>[];
    for (final ChannelSpec s in kChannelSpecs) {
      if (s.methods.isEmpty) continue;
      final Set<ChannelPlatform> handled = <ChannelPlatform>{
        for (final ChannelMethod m in s.methods)
          if (!m.fromNative) ...methodPlatforms(s, m),
      };
      for (final ChannelPlatform p in handled) {
        // Android 的分发在生成的 bind<Engine>Engine 里装好，handler 是生成接口。
        final String? ref = dispatchReference(s, p);
        if (ref != null && !native[p]!.contains(ref)) {
          missing.add('${s.id} @ ${p.name}: 缺 $ref');
        }
      }
      // 原生主动发给 Dart 的方法：发送点必须用生成的方法常量。
      for (final ChannelMethod m in s.methods.where(
        (ChannelMethod m) => m.fromNative,
      )) {
        for (final ChannelPlatform p in methodPlatforms(s, m)) {
          final String want = switch (p) {
            ChannelPlatform.android =>
              '${_upperCamel(s.id)}Methods.${_upperSnake(m.name)}',
            ChannelPlatform.ios || ChannelPlatform.macos =>
              'FushiChannelMethod.${_upperCamel(s.id)}.${m.name}',
            ChannelPlatform.windows || ChannelPlatform.linux =>
              '${_snake(s.id)}_methods::k${_upperCamel(m.name)}',
          };
          if (!native[p]!.contains(want)) {
            missing.add('${s.id}.${m.name} @ ${p.name}: 缺 $want');
          }
        }
      }
    }
    expect(missing, isEmpty);
  });

  test('登记了方法的通道 Dart 侧只经类型化入口收发', () {
    final String constants = File(
      'lib/src/utils/misc/channel_constants.dart',
    ).readAsStringSync();
    final List<File> dartFiles = handWritten(<String>[
      'lib',
      'integration_test',
    ]).toList();
    final String dart = readAll(dartFiles);
    final List<String> problems = <String>[];
    for (final ChannelSpec s in kChannelSpecs) {
      if (s.methods.isEmpty) continue;
      final String type =
          'FushiContractChannel<Fushi${_upperCamel(s.id)}Method>';
      if (!RegExp(
        '${RegExp.escape(type)}\\s+${s.id}\\s*=',
      ).hasMatch(constants)) {
        problems.add('${s.id}: 生成的入口不是 $type');
      }
      for (final ChannelMethod m in s.methods) {
        if (!dart.contains('Fushi${_upperCamel(s.id)}Methods.${m.name}')) {
          problems.add('${s.id}.${m.name}: Dart 侧没经生成的方法常量收发');
        }
      }
    }
    // 生产代码不许绕开类型化入口拿底层 MethodChannel（那只给测试装 mock handler）。
    for (final File f in dartFiles) {
      if (_stripComments(
        f.readAsStringSync(),
      ).contains('.debugMethodChannel')) {
        problems.add('${_rel(f)}: 生产代码用了 debugMethodChannel');
      }
    }
    // 类型化入口本身不暴露按字符串发方法的口子。
    final String channelSrc = File(
      'lib/src/platform/fushi_channel.dart',
    ).readAsStringSync();
    final int start = channelSrc.indexOf('class FushiContractChannel');
    final int end = channelSrc.indexOf('\n}\n', start);
    final String body = channelSrc.substring(start, end);
    for (final RegExpMatch m in RegExp(
      r'^  (?!static)[\w<>?, ]+ (\w+)[<(]',
      multiLine: true,
    ).allMatches(body)) {
      if (m[1]!.toLowerCase().contains('invokemethod')) {
        problems.add('FushiContractChannel 暴露了 ${m[1]}');
      }
    }
    expect(problems, isEmpty);
  });

  test('方法级契约棘轮：没登记方法的 MethodChannel 只许减不许增', () {
    // 新通道必须带 methods 进清单；存量通道迁到方法级契约后把这个数调小。
    const int kWithoutMethodContract = 64;
    final int without = kChannelSpecs
        .where(
          (ChannelSpec s) => s.kind == ChannelKind.method && s.methods.isEmpty,
        )
        .length;
    expect(without, lessThanOrEqualTo(kWithoutMethodContract));
  });

  test('Android 每个造引擎的调用点都经生成的绑定入口给同一个引擎装 app 通道', () {
    final Set<String> boundEngines = <String>{};
    final List<String> unbound = <String>[];
    int sites = 0;
    for (final File f in handWritten(<String>['android/app/src/main'])) {
      final String src = _stripComments(f.readAsStringSync());
      boundEngines.addAll(
        _androidBind.allMatches(src).map((RegExpMatch m) => m[1]!),
      );
      final (int n, List<String> problems) = _androidEngineSites(_rel(f), src);
      sites += n;
      unbound.addAll(problems);
    }
    expect(sites, greaterThanOrEqualTo(AndroidEngine.values.length));
    expect(unbound, isEmpty, reason: '这些地方建了引擎却没装生成的 app 通道');
    expect(
      boundEngines,
      AndroidEngine.values
          .map((AndroidEngine e) => _upperCamel(e.name))
          .toSet(),
      reason: '清单里每种 Android 引擎都要有人调它的 bind 入口',
    );
  });

  test('Dart 侧按「平台 + Android 引擎」判 isSupported：每个引擎入口都声明自己', () {
    final String channelSrc = File(
      'lib/src/platform/fushi_channel.dart',
    ).readAsStringSync();
    final RegExpMatch? enumDecl = RegExp(
      r'enum FushiAndroidEngine \{([^}]*)\}',
    ).firstMatch(channelSrc);
    expect(enumDecl, isNotNull);
    expect(
      enumDecl![1]!
          .split(',')
          .map((String v) => v.trim())
          .where((String v) => v.isNotEmpty)
          .toList(),
      AndroidEngine.values.map((AndroidEngine e) => e.name).toList(),
      reason: 'FushiAndroidEngine 与清单 AndroidEngine 一一对应',
    );
    // 每种引擎的 Dart 入口（原生侧 executeDartEntrypoint 的那个函数）开头声明自己。
    const Map<AndroidEngine, (String, String)> entries =
        <AndroidEngine, (String, String)>{
          AndroidEngine.main: ('lib/main.dart', 'void main('),
          AndroidEngine.popup: ('lib/popup_main.dart', 'void popupMain('),
          AndroidEngine.secondScreen: (
            'lib/second_screen_main.dart',
            'void secondScreenMain(',
          ),
          AndroidEngine.srsWriteHost: (
            'lib/srs_write_host_main.dart',
            'void srsWriteHostMain(',
          ),
        };
    expect(entries.keys.toSet(), AndroidEngine.values.toSet());
    final List<String> missing = <String>[];
    for (final MapEntry<AndroidEngine, (String, String)> e in entries.entries) {
      final String src = _stripComments(File(e.value.$1).readAsStringSync());
      final int at = src.indexOf(e.value.$2);
      expect(at, greaterThanOrEqualTo(0), reason: e.value.$1);
      final (int start, int end) = _bodyAfter(src, at);
      final String firstStatement = src
          .substring(start + 1, end)
          .trimLeft()
          .split(';')
          .first;
      if (firstStatement !=
          'declareFushiAndroidEngine(FushiAndroidEngine.${e.key.name})') {
        missing.add(
          '${e.value.$1}: 第一句不是 declareFushiAndroidEngine(…${e.key.name})',
        );
      }
    }
    expect(missing, isEmpty);
    expect(
      RegExp(
        r'declareFushiAndroidEngine\(',
      ).allMatches(readAll(handWritten(<String>['lib']))).length,
      // 入口 4 处 + fushi_channel.dart 里的定义。
      entries.length + 1,
      reason: '只有引擎入口声明引擎',
    );
  });

  test('Android 造引擎判定拦得住各种绕法（变异自检）', () {
    List<String> problems(String path, String src) =>
        _androidEngineSites(path, _stripComments(src)).$2;

    expect(
      problems(
        'A.java',
        'void a(Context c) { FlutterEngine e = new FlutterEngine(c); '
            'FushiEngineChannels.bindPopupEngine(e, x); }',
      ),
      isEmpty,
    );
    expect(
      problems(
        'A.java',
        'void a(Context c) { FlutterEngine e = '
            'new FlutterEngineGroup(c).createAndRunDefaultEngine(c); }',
      ),
      hasLength(1),
      reason: 'FlutterEngineGroup 造的引擎也要装通道',
    );
    expect(
      problems(
        'A.java',
        'void a(Context c) { FlutterEngine e = new FlutterEngine(c); '
            'FushiEngineChannels.bindPopupEngine(e, x); '
            'FlutterEngine f = new FlutterEngine(c); }',
      ),
      hasLength(1),
      reason: '同文件里 bind 过别的引擎不算',
    );
    expect(
      problems(
        'A.kt',
        'fun a(c: Context) { val e = FlutterEngine(c)\n'
            'FushiEngineChannels.bindPopupEngine(e, x)\n}\n'
            'fun b(c: Context) { val e = FlutterEngine(c) }',
      ),
      hasLength(1),
      reason: '按调用点所在块判，不按文件',
    );
    expect(
      problems('A.java', 'void a(Context c) { use(new FlutterEngine(c)); }'),
      hasLength(1),
      reason: '没落到变量上的引擎无从查',
    );
    expect(
      problems(
        'A.java',
        'public void configureFlutterEngine(@NonNull FlutterEngine engine) { '
            'super.configureFlutterEngine(engine); }',
      ),
      hasLength(1),
    );
    expect(
      problems(
        'A.kt',
        'fun a() { val cache = FlutterEngineCache.getInstance()\n'
            'cache.put("id", other)\n}',
      ),
      hasLength(1),
      reason: '放进缓存的引擎必须是同一块里 bind 过的',
    );
    expect(
      problems(
        'A.java',
        'void a() { FlutterEngineCache.getInstance().put("id", other); }',
      ),
      hasLength(1),
    );
  });
}
