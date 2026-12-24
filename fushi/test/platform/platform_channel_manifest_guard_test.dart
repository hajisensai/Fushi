// tests-for-changes: fushi/android/app/src/**
// tests-for-changes: fushi/apple/**
// tests-for-changes: fushi/integration_test/**
// tests-for-changes: fushi/ios/Runner/**
// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/linux/**
// tests-for-changes: fushi/macos/Runner/**
// tests-for-changes: fushi/test_driver/**
// tests-for-changes: fushi/windows/runner/**
// tests-for-changes: packages/*/**
// tests-for-changes: packages/fushi_anki/**
// 平台通道契约的唯一源守卫（架构重构 Q3，审计 platform-channel-no-contract）。
//
// 通道名 / 平台 / Android 引擎矩阵 / 方法表只在 `tool/platform_channels/manifest.dart`
// 声明一次，各语言的常量、Android 引擎绑定（含建通道）、各端方法分发骨架由
// `tool/gen_platform_channels.dart` 生成。本守卫保证：生成物不过期；任何语言里开通道的
// 构造调用都不手写未登记的名字；清单声明的每个平台确实有原生侧；登记了方法的通道各端
// 都经生成的分发骨架收发；Android 每个 Flutter 引擎都经生成的绑定入口装通道。
// 整仓源码解析进语法树，单个 tester 就占数 GB：按重型套件切批（dist_plan.dart
// kDistMemHeavyTag，BUG-5993）。
@Tags(<String>['mem-heavy'])
library;

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        AstNode,
        BlockFunctionBody,
        CompilationUnit,
        EnumConstantDeclaration,
        EnumDeclaration,
        FunctionBody,
        FunctionDeclaration,
        Statement;
import 'package:flutter_test/flutter_test.dart';

import '../../tool/gen_platform_channels.dart';
import '../helpers/dart_decl_ast.dart' show DartSource, nodesOf, sameCode;
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart' show anchorIndex, balancedBlockFrom;
import '../helpers/source_mask.dart';
import '../../tool/platform_channels/manifest.dart';

/// `app.fushi*/…` 前缀的名字字面量（不论出现在哪）：app 通道名只许出现在生成物里。
final RegExp _appChannelLiteral = RegExp(
  r'''['"]((?:app\.fushi[a-z.]*)/[A-Za-z0-9_/.:-]+)['"]''',
);

/// 类名以 `MethodChannel` / `EventChannel` / `BasicMessageChannel` / `ContractChannel`
/// 结尾的类型（含 `FushiMethodChannel`、Swift 的 `FlutterMethodChannel` 等）。
const String _channelTypeName =
    r'(?:_?[A-Z]\w*)?(?:Method|Event|BasicMessage|Contract)Channel';

/// C++ 模板实参（最多两层嵌套）。
const String _cppTemplateArgs =
    r'<(?:[^<>;{}()]|<(?:[^<>;{}()]|<[^<>;{}()]*>)*>)*>';

/// 非 Dart 语言「开一条平台通道」的构造调用：[_channelTypeName] 的构造（Swift 可带
/// `.init`）、C++ 的 `flutter::MethodChannel<…>(` / `{`（含 `make_unique<…MethodChannel<…>>(`）、
/// GLib 的 `fl_*_channel_new(`，以及绕过通道类直接在 messenger 上按名字收发的
/// `fl_binary_messenger_set_message_handler_on_channel(` / `fl_binary_messenger_send_on_channel(`。
/// Dart 另走 [_dartChannelOpenings]（要认子类与构造声明的 `super(…)`）。
final RegExp _channelCtor = RegExp(
  '(?<!\\w)(?:$_channelTypeName'
  r'(?:<[^<>()]*(?:<[^<>()]*>[^<>()]*)*>)?>?\s*(?:\.init\s*)?|'
  r'fl_(?:method|event|basic_message)_channel_new\s*|'
  r'fl_binary_messenger_(?:set_message_handler_on_channel|send_on_channel)\s*)([({])',
);

/// C / C++ 的通道类型：`[ns::]…(Method|Event|BasicMessage)Channel[<…>]`（模板实参可省：
/// C++17 类模板实参推导），以及扫描面里给通道类型起的别名 [aliases]。
String _cppChannelType(Set<String> aliases) =>
    '(?<![\\w:])(?:\\w+::)*(?:\\w*(?:Method|Event|BasicMessage)Channel'
    '${aliases.map((String a) => '|${RegExp.escape(a)}').join()})'
    '(?:\\s*$_cppTemplateArgs)?';

/// C++ 声明式直接初始化：`flutter::MethodChannel<T> ch(messenger, <名字>, …);` /
/// `… ch{messenger, <名字>, …};`（含别名类型 `ZzCh ch(…)`）。类型声明的
/// `class FooMethodChannel final {` 不是。
RegExp _cppChannelDecl(Set<String> aliases) => RegExp(
  '(?<!\\b(?:class|struct|enum|union)\\s+)${_cppChannelType(aliases)}'
  r'\s+(?!(?:final|override|const|noexcept)\b)\w+\s*([({])',
);

/// C++ 类型为通道类型的成员（构造函数初始化列表里给它传名字）。
RegExp _cppChannelMember(Set<String> aliases) => RegExp(
  '(?<!\\b(?:class|struct|enum|union)\\s+)${_cppChannelType(aliases)}'
  r'\s+(\w+)\s*;',
);

/// 非 Dart 语言里经别名开通道：`ZzCh(messenger, <名字>)`（Kotlin / Swift typealias、Kotlin
/// `import … as`、C++ `using` / `typedef`），含 `std::make_unique<ZzCh>(` 与 Swift `.init`。
RegExp _aliasChannelCtor(Set<String> aliases) => RegExp(
  '(?<![\\w.\$:])(?:\\w+::)*(?:${aliases.map(RegExp.escape).join('|')})'
  '(?:\\s*$_cppTemplateArgs)?>?\\s*(?:\\.init\\s*)?([({])',
);

/// 给通道类型起别名的声明：(别名, 目标类型的末段名)。C++ `using X = ns::T<…>;` /
/// `typedef ns::T<…> X;`、Dart `typedef X = p.T;`、Kotlin / Swift `typealias X = p.T`、
/// Kotlin `import p.T as X`。
Iterable<(String, String)> _typeAliasDecls(String src) sync* {
  String last(String qualified) => qualified.split(RegExp(r'::|\.')).last;
  for (final RegExpMatch m in RegExp(
    r'\b(?:using|typedef|typealias)\s+(\w+)(?:<[^<>=;]*>)?\s*=\s*'
    r'(?:typename\s+)?((?:\w+(?:::|\.))*\w+)',
  ).allMatches(src)) {
    yield (m[1]!, last(m[2]!));
  }
  for (final RegExpMatch m in RegExp(
    '\\btypedef\\s+(?:typename\\s+)?((?:\\w+::)*\\w+)\\s*'
    '(?:$_cppTemplateArgs)?\\s*(\\w+)\\s*;',
  ).allMatches(src)) {
    yield (m[2]!, last(m[1]!));
  }
  for (final RegExpMatch m in RegExp(
    r'\bimport\s+((?:\w+\.)+\w+)\s+as\s+(\w+)',
  ).allMatches(src)) {
    yield (m[2]!, last(m[1]!));
  }
}

/// [sources] 里给通道类型起的别名（递归：别名的别名），连同各自最终指向的类型。
/// [isChannel]：除名字以 [_channelTypeName] 结尾的类型外，还算通道类型的（Dart 子类）。
Map<String, String> _channelTypeAliases(
  Iterable<String> sources, {
  bool Function(String type)? isChannel,
}) {
  final RegExp suffix = RegExp('^$_channelTypeName\$');
  final List<(String, String)> decls = <(String, String)>[
    for (final String src in sources) ..._typeAliasDecls(src),
  ];
  final Map<String, String> out = <String, String>{};
  bool grew = true;
  while (grew) {
    grew = false;
    for (final (String alias, String target) in decls) {
      if (out.containsKey(alias) || alias == target) continue;
      if (suffix.hasMatch(target) || (isChannel?.call(target) ?? false)) {
        out[alias] = target;
        grew = true;
      } else if (out[target] case final String root) {
        out[alias] = root;
        grew = true;
      }
    }
  }
  return out;
}

/// 绕过通道类、直接在 BinaryMessenger 上按名字装收发处理器（Dart / Java / Kotlin / C++，名字
/// 是第一个实参）：`setMessageHandler(<名字>, …)` / `setMockMessageHandler` /
/// `SetMessageHandler` / `handlePlatformMessage`。方法名本身够特定，不看接收者叫什么
/// （`bm.setMessageHandler`、`m.setMessageHandler` 一样认）；通道对象上同名的
/// `setMessageHandler(handler)` 只有一个实参，[_channelNameArgs] 按实参个数排除——
/// Kotlin 尾随 lambda（`m.setMessageHandler("x") { msg, reply -> … }`）是括号外的
/// 一个实参，同样计数（[_effectiveArgCount]）。
final RegExp _rawMessengerHandlerCall = RegExp(
  r'(?:\?\.|!!\.|\.|->)\s*'
  r'(?:setMessageHandler|setMockMessageHandler|SetMessageHandler|'
  r'handlePlatformMessage)\s*(\()',
);

/// 泛名的 `send` / `Send` 只在接收者是 messenger / dartExecutor 时算（`SendPort.send`、
/// `subject.send` 不是开通道）：`defaultBinaryMessenger.send(…)`、
/// `getBinaryMessenger().send(…)`、`dartExecutor.send(…)`、`messenger->Send(…)`。
final RegExp _rawMessengerSend = RegExp(
  r'\w*(?:[Mm]essenger|[Dd]artExecutor)(?:\(\))?\s*(?:\?\.|!!\.|\.|->)\s*'
  r'(?:send|Send)\s*(\()',
);

/// dart:ui 引擎层直接按名字收发（名字是第一个实参）：`sendPlatformMessage` /
/// `sendPortPlatformMessage`，以及 [ChannelBuffers] 上的 `push` / `setListener` /
/// `clearListener` / `drain` / `resize` / `allowOverflow`。接收者是 `channelBuffers`
/// 本身，或扫描面里任何类型为 / 取值自 `ChannelBuffers` 的变量与字段（[buffers]，
/// 见 [_channelBuffersNames]）。
RegExp _engineChannelCall(Set<String> buffers) => RegExp(
  r'(?<!\w)(?:sendPlatformMessage|sendPortPlatformMessage|'
  '(?:${<String>['channelBuffers', ...buffers.map(RegExp.escape)].join('|')})'
  r'\s*(?:\?\.|!\.|\.)\s*'
  r'(?:push|setListener|clearListener|drain|resize|allowOverflow))\s*(\()',
);

/// Dart 里持有 [ChannelBuffers] 的变量 / 字段名：声明类型是 `ChannelBuffers`
/// （`ChannelBuffers cb`、`final ChannelBuffers? _cb`），或初值取自某个
/// `.channelBuffers`（`final cb = ServicesBinding.instance.channelBuffers;`）。
/// 做法同 [_ScanContext.cppMembers]：先收名字，再按名字认接收者。
Set<String> _channelBuffersNames(Iterable<String> dartSources) => <String>{
  for (final String src in dartSources) ...<String>[
    for (final RegExpMatch m
        in (mentionsAny(src, const <String>['ChannelBuffers'])
            ? RegExp(
                r'(?<![\w.])(?:ui\.)?ChannelBuffers\??\s+(\w+)\s*[=;,)]',
              ).allMatches(src)
            : const <RegExpMatch>[]))
      m[1]!,
    for (final RegExpMatch m
        in (mentionsAny(src, const <String>['channelBuffers'])
            ? RegExp(
                r'(\w+)\s*=\s*[\w.!?()]*\bchannelBuffers\s*[;,)]',
              ).allMatches(src)
            : const <RegExpMatch>[]))
      m[1]!,
  ],
}..remove('channelBuffers');

/// Swift 直接在 messenger 上按名字收发：`setMessageHandlerOnChannel(<名字>, …)` /
/// `send(onChannel: <名字>, …)`。
final RegExp _swiftRawMessengerCall = RegExp(
  r'\.\s*(?:setMessageHandlerOnChannel|send(?=\s*\(\s*onChannel\s*:))\s*(\()',
);

/// Objective-C：`[FlutterMethodChannel methodChannelWithName:<名字> binaryMessenger:…]`，
/// 以及直接在 messenger 上的 `setMessageHandlerOnChannel:<名字> binaryMessageHandler:…` /
/// `sendOnChannel:<名字> message:…`。
final RegExp _objcChannelCtor = RegExp(
  r'(?:(?:methodChannel|eventChannel|messageChannel)WithName|'
  r'setMessageHandlerOnChannel|sendOnChannel):\s*([^\]]*?)\s+\w+:',
);

/// 清单生成的通道名常量（四种语言）。
final RegExp _generatedNameRef = RegExp(
  r'^(?:ChannelNames\.[A-Z][A-Z0-9_]*|FushiChannelName\.\w+|'
  r'fushi_channels::k\w+|FushiChannels\.\w+)$',
);

/// Flutter 框架自己的系统通道（`SystemChannels.lifecycle` 等）：协议归引擎与框架，
/// 测试按引擎的发法往里投消息时经它取名字，不手写 `'flutter/…'`。
final RegExp _frameworkNameRef = RegExp(r'^SystemChannels\.\w+$');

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
String? _nameArgument(String path, String args, {bool firstArg = false}) {
  final List<String> parts = _splitTopLevel(args, ',', angle: true);
  if (parts.isEmpty) return '';
  if (parts.any((String a) => RegExp(r'^(?:this|super)\.\w+$').hasMatch(a))) {
    return null;
  }
  if (path.endsWith('.swift')) {
    for (final String a in parts) {
      final RegExpMatch? m = RegExp(
        r'^(?:name|onChannel)\s*:\s*([\s\S]+)$',
      ).firstMatch(a);
      if (m != null) return m[1]!.trim();
    }
    return firstArg ? parts.first : '';
  }
  if (firstArg || path.endsWith('.dart')) return parts.first;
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

/// Flutter 框架的系统通道（[_frameworkNameRef]）。
final class _Framework extends _NameVerdict {
  const _Framework();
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
  if (_frameworkNameRef.hasMatch(e)) return const _Framework();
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

/// Dart 里「是一条通道」的类：名字以 [_channelTypeName] 结尾的类型（SDK 的
/// `MethodChannel` / `OptionalMethodChannel` / `EventChannel` / `BasicMessageChannel`、
/// `FushiMethodChannel` 等），以及扫描面里 `extends` 它们的类（递归，名字不限，如
/// `class Foo extends MethodChannel`）。
final class _DartChannelTypes {
  const _DartChannelTypes(this.forwards, this.namedCtors);

  /// 扫描面里声明的通道子类 → 它的构造是否把名字实参转交父类（`super.name` 形参或
  /// `: super(<形参>)`）。转交的，它的构造调用逐个查名字实参；不转交的，名字在类里
  /// 的 `super(…)` 处定死，查那一处。
  final Map<String, bool> forwards;

  /// 通道子类声明的命名构造（`Foo._` 的 `_`）：`Foo.x(` 只有 x 是命名构造时才是开通道，
  /// 否则是静态方法调用（如 `IosUrlEventChannel.getInitialUrl()`）。
  final Map<String, Set<String>> namedCtors;

  /// `type.named(` 是不是构造调用（SDK 通道类没有命名构造）。
  bool isNamedCtor(String type, String named) =>
      namedCtors[type]?.contains(named) ?? false;

  /// 构造调用带不带名字实参（扫描面外的通道类按 SDK 约定：名字是第一个实参）。
  bool callCarriesName(String type) => forwards[type] ?? true;
}

final RegExp _dartClassDecl = RegExp(
  r'\bclass\s+(\w+)(?:<[^{;]*?>)?\s+extends\s+(?:\w+\.)?(\w+)',
);

/// 一个 Dart 构造声明：[paren] 是形参表左括号下标；[superCall] / [superArgs] 是初始化列表里
/// `super(…)` / `super.x(…)` / `this(…)` 的位置与实参原文。
typedef _DartCtorDecl = ({
  String? named,
  int paren,
  String params,
  int? superCall,
  String? superArgs,
});

/// [cls] 类体 [body] 里它自己的构造声明（只认类体的直接成员）。
List<_DartCtorDecl> _dartCtorDecls(String src, String cls, (int, int) body) {
  final RegExp decl = RegExp(
    r'[;{}]\s*(?:@\w+(?:\([^()]*\))?\s*)*(?:(?:const|factory|external)\s+)*'
    '${RegExp.escape(cls)}(?:\\.(\\w+))?\\s*\\(',
  );
  final List<_DartCtorDecl> out = <_DartCtorDecl>[];
  for (final RegExpMatch m in decl.allMatches(
    src.substring(0, body.$2),
    body.$1,
  )) {
    final int paren = m.end - 1;
    if (_enclosingBlock(src, paren).$1 != body.$1) continue;
    final String params = _callArgs(src, paren);
    final int afterParams = paren + params.length + 2;
    final RegExpMatch? init = RegExp(
      r'^\s*:([^{;]*?)(?:\{|;|=>)',
    ).firstMatch(src.substring(afterParams));
    int? superCall;
    String? superArgs;
    if (init != null) {
      final int initStart = afterParams + init[0]!.indexOf(':') + 1;
      final RegExpMatch? sc = RegExp(
        r'\b(?:super|this)(?:\.\w+)?\s*\(',
      ).firstMatch(init[1]!);
      if (sc != null) {
        superCall = initStart + sc.start;
        superArgs = _callArgs(src, initStart + sc.end - 1);
      }
    }
    out.add((
      named: m[1],
      paren: paren,
      params: params,
      superCall: superCall,
      superArgs: superArgs,
    ));
  }
  return out;
}

/// 收齐扫描面里 Dart 的通道子类（[sources]：去掉注释后的 Dart 源码）。
_DartChannelTypes _dartChannelTypes(Iterable<String> sources) {
  final Map<String, (String, String, (int, int))> classes =
      <String, (String, String, (int, int))>{};
  for (final String src in sources) {
    for (final RegExpMatch m in _dartClassDecl.allMatches(src)) {
      classes[m[1]!] = (m[2]!, src, _bodyAfter(src, m.end));
    }
  }
  final RegExp suffix = RegExp('^$_channelTypeName\$');
  final Set<String> channel = <String>{};
  bool grew = true;
  while (grew) {
    grew = false;
    for (final MapEntry<String, (String, String, (int, int))> c
        in classes.entries) {
      if (channel.contains(c.key)) continue;
      final String parent = c.value.$1;
      if (suffix.hasMatch(parent) || channel.contains(parent)) {
        channel.add(c.key);
        grew = true;
      }
    }
  }
  final Map<String, List<_DartCtorDecl>> ctors = <String, List<_DartCtorDecl>>{
    for (final String cls in channel)
      cls: _dartCtorDecls(classes[cls]!.$2, cls, classes[cls]!.$3),
  };
  final Map<String, bool> forwards = <String, bool>{
    for (final String cls in channel)
      cls: ctors[cls]!.any(
        (_DartCtorDecl d) =>
            RegExp(r'\bsuper\.\w+').hasMatch(d.params) ||
            (d.superArgs != null &&
                _forwardedParam(d.params, d.superArgs!) != null),
      ),
  };
  final Map<String, Set<String>> namedCtors = <String, Set<String>>{
    for (final String cls in channel)
      cls: <String>{
        for (final _DartCtorDecl d in ctors[cls]!)
          if (d.named case final String n) n,
      },
  };
  // `typedef Ch = MethodChannel;`：别名的构造调用与它指向的类型同样查。
  for (final MapEntry<String, String> a in _channelTypeAliases(
    sources,
    isChannel: channel.contains,
  ).entries) {
    forwards[a.key] = forwards[a.value] ?? true;
    namedCtors[a.key] = namedCtors[a.value] ?? const <String>{};
  }
  return _DartChannelTypes(forwards, namedCtors);
}

/// `super(<x>)` 的名字实参 x 是不是本构造自己的形参（转交）：是就返回它。
String? _forwardedParam(String params, String superArgs) {
  final List<String> parts = _splitTopLevel(superArgs, ',', angle: true);
  if (parts.isEmpty) return null;
  final String first = parts.first;
  if (!RegExp(r'^\w+$').hasMatch(first)) return null;
  return RegExp(
        '\\b${RegExp.escape(first)}\\s*(?:[,)}\\]=]|\$)',
      ).hasMatch(params)
      ? first
      : null;
}

/// 一个 Dart 文件里开通道处的名字实参：通道类的构造调用（转交名字的子类与 SDK 类），
/// 以及通道子类构造声明里 `super(…)` 定死的名字。
List<(int, String)> _dartChannelOpenings(String src, _DartChannelTypes types) {
  final List<(int, String)> out = <(int, String)>[];
  final Set<int> declParens = <int>{};
  for (final RegExpMatch m
      in (mentionsAny(src, const <String>['class'])
          ? _dartClassDecl.allMatches(src)
          : const <RegExpMatch>[])) {
    final String cls = m[1]!;
    if (!types.forwards.containsKey(cls)) continue;
    for (final _DartCtorDecl d in _dartCtorDecls(
      src,
      cls,
      _bodyAfter(src, m.end),
    )) {
      declParens.add(d.paren);
      if (d.superArgs == null) continue;
      if (_forwardedParam(d.params, d.superArgs!) != null) continue;
      final String? arg = _nameArgument('x.dart', d.superArgs!);
      if (arg != null) out.add((d.superCall!, arg));
    }
  }
  final String names = <String>[
    ...types.forwards.keys.map(RegExp.escape),
    _channelTypeName,
  ].join('|');
  // 每个匹配都是 [_channelTypeName]（以 `Channel` 结尾）或某个通道子类名。
  for (final RegExpMatch m
      in (mentionsAny(src, <String>['Channel', ...types.forwards.keys])
          ? RegExp(
              '(?<![\\w\$])($names)'
              r'(?:<[^<>()]*(?:<[^<>()]*>[^<>()]*)*>)?(?:\.(\w+))?\s*\(',
            ).allMatches(src)
          : const <RegExpMatch>[])) {
    final int paren = m.end - 1;
    if (declParens.contains(paren)) continue;
    // `Type.x(`：只有 x 是该类声明的命名构造才是开通道，否则是静态方法调用
    // （`IosUrlEventChannel.getInitialUrl()`）。
    if (m[2] != null && !types.isNamedCtor(m[1]!, m[2]!)) continue;
    if (!types.callCarriesName(m[1]!)) continue;
    final String? arg = _nameArgument('x.dart', _callArgs(src, paren));
    if (arg != null) out.add((m.start, arg));
  }
  return out;
}

/// 整个扫描面一次收齐、逐文件判定时要用的跨文件事实：Dart 通道子类与别名、其他语言给
/// 通道类型起的别名、C / C++ 通道类型的成员名。
final class _ScanContext {
  const _ScanContext._(
    this.dartTypes,
    this.aliases,
    this.cppMembers,
    this.channelBuffers,
  );

  /// [sources]：路径 → 去掉注释后的源码。
  factory _ScanContext.of(Map<String, String> sources) {
    bool isCpp(String p) => RegExp(r'\.(?:h|cc|cpp)$').hasMatch(p);
    final Set<String> aliases = _channelTypeAliases(<String>[
      for (final MapEntry<String, String> e in sources.entries)
        if (!e.key.endsWith('.dart')) e.value,
    ]).keys.toSet();
    final RegExp member = _cppChannelMember(aliases);
    return _ScanContext._(
      _dartChannelTypes(<String>[
        for (final MapEntry<String, String> e in sources.entries)
          if (e.key.endsWith('.dart')) e.value,
      ]),
      aliases,
      <String>{
        for (final MapEntry<String, String> e in sources.entries)
          if (isCpp(e.key))
            for (final RegExpMatch m
                in (mentionsAny(e.value, <String>['Channel', ...aliases])
                    ? member.allMatches(e.value)
                    : const <RegExpMatch>[]))
              m[1]!,
      },
      _channelBuffersNames(<String>[
        for (final MapEntry<String, String> e in sources.entries)
          if (e.key.endsWith('.dart')) e.value,
      ]),
    );
  }

  final _DartChannelTypes dartTypes;

  /// 非 Dart 语言里通道类型的别名（Kotlin / Swift `typealias`、Kotlin `import … as`、
  /// C++ `using` / `typedef`）。
  final Set<String> aliases;

  /// C / C++ 类型为通道类型的成员名（构造函数初始化列表里给它传名字）。
  final Set<String> cppMembers;

  /// Dart 里持有 `ChannelBuffers` 的变量 / 字段名（[_channelBuffersNames]）。
  final Set<String> channelBuffers;
}

/// 从 [open]（左圆括号下标）起这次调用的实参个数（非空实参）。Kotlin（`.kt`）的尾随
/// lambda——右括号后紧跟的 `{ … }`——也是一个实参。
int _effectiveArgCount(String path, String src, int open) {
  final String args = _callArgs(src, open);
  int n = _splitTopLevel(
    args,
    ',',
    angle: true,
  ).where((String a) => a.isNotEmpty).length;
  if (path.endsWith('.kt')) {
    final int close = open + 1 + args.length;
    if (close < src.length &&
        RegExp(r'^\)\s*\{').hasMatch(src.substring(close))) {
      n++;
    }
  }
  return n;
}

/// 一个源文件里所有「按名字开通道 / 直接按名字收发」处的名字实参：(位置, 实参原文)。
List<(int, String)> _channelNameArgs(
  String path,
  String src,
  _ScanContext ctx,
) {
  final bool dart = path.endsWith('.dart');
  final bool swift = path.endsWith('.swift');
  final bool cpp = RegExp(r'\.(?:h|cc|cpp)$').hasMatch(path);
  final Set<String> cppMembers = ctx.cppMembers;
  final List<(int, String)> out = <(int, String)>[
    if (dart) ..._dartChannelOpenings(src, ctx.dartTypes),
  ];
  void add(int at, int open) {
    final String args = _callArgs(src, open);
    final String? arg = _nameArgument(path, args);
    if (arg != null) out.add((at, arg));
  }

  if (!dart) {
    for (final RegExpMatch m
        in (mentionsAny(src, const <String>['Channel', 'fl_'])
            ? _channelCtor.allMatches(src)
            : const <RegExpMatch>[])) {
      // 花括号初始化只有 C++ 有（Swift 的 `extension FlutterMethodChannel {` 不是开通道）。
      if (m[1] == '{' && !cpp) continue;
      add(m.start, m.end - 1);
    }
    if (ctx.aliases.isNotEmpty) {
      for (final RegExpMatch m
          in (mentionsAny(src, ctx.aliases)
              ? _aliasChannelCtor(ctx.aliases).allMatches(src)
              : const <RegExpMatch>[])) {
        if (m[1] == '{' && !cpp) continue;
        add(m.start, m.end - 1);
      }
    }
  }
  if (cpp) {
    for (final RegExpMatch m
        in (mentionsAny(src, <String>['Channel', ...ctx.aliases])
            ? _cppChannelDecl(ctx.aliases).allMatches(src)
            : const <RegExpMatch>[])) {
      // 空实参是返回通道的函数声明，不是直接初始化。
      if (_callArgs(src, m.end - 1).trim().isEmpty) continue;
      add(m.start, m.end - 1);
    }
    if (cppMembers.isNotEmpty) {
      for (final RegExpMatch m
          in (mentionsAny(src, cppMembers)
              ? RegExp(
                  '[:,]\\s*(?:${cppMembers.map(RegExp.escape).join('|')})\\s*([({])',
                ).allMatches(src)
              : const <RegExpMatch>[])) {
        if (_callArgs(src, m.end - 1).trim().isEmpty) continue;
        add(m.start, m.end - 1);
      }
    }
  }
  // 各条正则先过字面量闸门（[mentionsAny]）：字面量取自各 pattern 每条分支都必含的那段。
  final List<RegExpMatch> rawCalls = <RegExpMatch>[
    if (swift)
      ...(mentionsAny(src, const <String>['setMessageHandlerOnChannel', 'send'])
          ? _swiftRawMessengerCall.allMatches(src)
          : const <RegExpMatch>[]),
    if (!swift)
      ...(mentionsAny(src, const <String>['essenger', 'artExecutor'])
          ? _rawMessengerSend.allMatches(src)
          : const <RegExpMatch>[]),
    if (!swift)
      for (final RegExpMatch m
          in (mentionsAny(src, const <String>[
                'essageHandler',
                'handlePlatformMessage',
              ])
              ? _rawMessengerHandlerCall.allMatches(src)
              : const <RegExpMatch>[]))
        // 通道对象上的 `setMessageHandler(handler)` 只有一个实参：不是按名字收发。
        if (_effectiveArgCount(path, src, m.end - 1) > 1) m,
    if (dart)
      ...(mentionsAny(src, <String>[
            'PlatformMessage',
            'channelBuffers',
            ...ctx.channelBuffers,
          ])
          ? _engineChannelCall(ctx.channelBuffers).allMatches(src)
          : const <RegExpMatch>[]),
  ];
  for (final RegExpMatch m in rawCalls) {
    final String? arg = _nameArgument(
      path,
      _callArgs(src, m.end - 1),
      firstArg: true,
    );
    if (arg == null) continue;
    // messenger 的 API 收字符串：生成常量 / 框架系统通道的 `.name` 就是它的名字。
    out.add((
      m.start,
      arg.replaceFirstMapped(
        RegExp(r'^((?:FushiChannels|SystemChannels)\.\w+)\.name$'),
        (Match g) => g[1]!,
      ),
    ));
  }
  for (final RegExpMatch m
      in (mentionsAny(src, const <String>['WithName', 'OnChannel'])
          ? _objcChannelCtor.allMatches(src)
          : const <RegExpMatch>[])) {
    out.add((m.start, m[1]!));
  }
  return out;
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

/// 生成的 Android 装通道入口调用：`FushiEngineChannels.start<Engine>Engine(<引擎变量>`
/// （装通道 + 执行 Dart 入口）/ 主引擎的 `bindMainEngine(<引擎变量>`。
final RegExp _androidBind = RegExp(
  r'FushiEngineChannels\.(?:bind|start)(\w+)Engine\(\s*(\w+)',
);

/// [start]（块的左花括号下标）这一块是类型体（class / interface / enum / object /
/// 匿名类），不是方法体或方法里的块。
bool _isTypeBody(String src, int start) {
  if (start <= 0 || src[start] != '{') return true;
  final int stmt = src.lastIndexOf(RegExp(r'[;{}]'), start - 1) + 1;
  final String header = src.substring(stmt, start);
  return RegExp(
        r'\b(?:class|interface|enum|object|record)\b',
      ).hasMatch(header) ||
      RegExp(r'\bnew\s+[\w.<>]+\s*\([^;{}]*\)\s*$').hasMatch(header);
}

/// [offset] 所在的方法体：从调用点往外逐层取块，直到外面一层是类型体为止。调用点直接在
/// 类型体里（字段初始化）时为 null。
(int, int)? _methodBody(String src, int offset) {
  (int, int) block = _enclosingBlock(src, offset);
  if (_isTypeBody(src, block.$1)) return null;
  while (true) {
    final (int, int) outer = _enclosingBlock(src, block.$1);
    if (outer == block || _isTypeBody(src, outer.$1)) return block;
    block = outer;
  }
}

/// [name] 在 [offset] 处的作用域，只在调用点所在方法体 [method] 里找：方法里有它的局部
/// 声明（Java `T name` / Kotlin `val|var name`）且声明所在块包住调用点，就取那一块
/// （先声明、在 try 块里赋值也照样算）；否则（字段、别处声明）就是整个方法体——
/// 不退回整个文件。
(int, int) _varScope(String src, String name, int offset, (int, int) method) {
  final String n = RegExp.escape(name);
  (int, int) scope = method;
  for (final RegExpMatch d in RegExp(
    r'(?:\b(?:val|var)\s+|'
    r'\b(?!(?:return|else|new|throw|case|this)\b)[A-Za-z_][\w.<>?]*\s+)'
    '$n'
    r'\b\s*[:=;]',
  ).allMatches(src.substring(0, offset), method.$1)) {
    final (int, int) block = _enclosingBlock(src, d.start);
    if (block.$1 >= scope.$1 && block.$1 <= offset && offset < block.$2) {
      scope = block;
    }
  }
  return scope;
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
    final (int, int)? method = _methodBody(src, m.start);
    if (lhs == null) {
      problems.add('${at(m.start)}: 造出的引擎没落到变量上，无从查它装没装通道');
    } else if (method == null) {
      problems.add('${at(m.start)}: 在字段初始化里造引擎，没有方法体可查装通道');
    } else if (!bindsIn(_varScope(src, lhs[1]!, m.start, method), lhs[1]!)) {
      problems.add('${at(m.start)}: ${lhs[1]} 建了引擎却没在同一方法 / 块里装通道');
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
    final (int, int)? method = _methodBody(src, m.start);
    if (!RegExp(r'^\w+$').hasMatch(engineVar) ||
        method == null ||
        !bindsIn(_varScope(src, engineVar, m.start, method), engineVar)) {
      problems.add(
        '${at(m.start)}: 放进 FlutterEngineCache 的 $engineVar 没在同一方法 / 块里装通道',
      );
    }
  }
  return (sites, problems);
}

/// 手写 Android 代码 / AndroidManifest 里自己选 Dart 入口的地方：执行 / 构造
/// `DartEntrypoint`（含 `DartEntrypoint.createDefault()`）、FlutterActivity / FlutterFragment
/// 覆写入口函数 / 库（`getDartEntrypointFunctionName` / `getDartEntrypointLibraryUri`、
/// builder 的 `dartEntrypoint(` / `dartLibraryUri(`）、FlutterEngineGroup.Options 的
/// `setDartEntrypoint`、manifest 的 `io.flutter.Entrypoint[Uri]` meta-data。入口函数只许由
/// 生成的 `start<Engine>Engine` 按清单同一条目执行，否则通道装的是 A 引擎、跑的却是 B 入口。
List<String> _androidEntrypointOverrides(String path, String src) => <String>[
  for (final RegExpMatch m in RegExp(
    r'\b(?:executeDartEntrypoint\s*\(|DartEntrypoint\s*(?:\.\s*\w+\s*)?\(|'
    r'getDartEntrypoint(?:FunctionName|LibraryUri)\b|'
    r'io\.flutter\.Entrypoint(?:Uri)?\b)|'
    r'\.\s*(?:dartEntrypoint|dartLibraryUri|setDartEntrypoint)\s*\(',
  ).allMatches(src))
    '$path:${_lineOf(src, m.start)}: ${m[0]}',
];

/// 根库 [mainSrc]（去掉注释的 `lib/main.dart`）里每个 (入口函数, 清单 dartLibrary) 的转发：
/// 要有 `@pragma('vm:entry-point') void <fn>() { <前缀>.<fn>(); }`，函数体只有这一句，
/// 且 `<前缀>` 正是 `import 'package:fushi/<dartLibrary 去掉 lib/>' as <前缀>;`。
List<String> _rootForwarderProblems(
  String mainSrc,
  List<(String, String)> entries,
) {
  final List<String> problems = <String>[];
  for (final (String fn, String library) in entries) {
    final String uri = 'package:fushi/${library.substring('lib/'.length)}';
    final RegExpMatch? imp = RegExp(
      '''^import\\s+['"]${RegExp.escape(uri)}['"]\\s+as\\s+(\\w+)\\s*;''',
      multiLine: true,
    ).firstMatch(mainSrc);
    final RegExpMatch? decl = RegExp(
      r'''^@pragma\(['"]vm:entry-point['"]\)\s*void\s+'''
      '${RegExp.escape(fn)}'
      r'\s*\(\s*\)\s*\{',
      multiLine: true,
    ).firstMatch(mainSrc);
    if (imp == null || decl == null) {
      problems.add('lib/main.dart: 缺 $fn 的根库转发（或没按前缀 import $uri）');
      continue;
    }
    final (int start, int end) = _bodyAfter(mainSrc, decl.end - 1);
    final String body = mainSrc
        .substring(start + 1, end - 1)
        .replaceAll(RegExp(r'\s+'), '');
    if (body != '${imp[1]}.$fn();') {
      problems.add('lib/main.dart: $fn 的函数体只许一句 ${imp[1]}.$fn();');
    }
  }
  return problems;
}

/// 通道运行期类型（`FushiChannelPlatform` / `FushiAndroidEngine` / `FushiContractChannel`）。
const String _fushiChannelSource =
    '../packages/fushi_platform/lib/src/channels/fushi_channel.dart';

const List<String> _appScanRoots = <String>[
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

/// `packages/` 下的第一方包：除 [kVendoredThirdPartyPackages] 显式豁免的目录外一律扫
/// （新包默认在扫描面里，不靠谁记得加进来）。包的 `test/` 不扫（与 app 的 `test/` 同理）。
final List<String> _packageRoots = <String>[
  for (final Directory d
      in Directory('../packages').listSync().whereType<Directory>().toList()
        ..sort((Directory a, Directory b) => a.path.compareTo(b.path)))
    if (!kVendoredThirdPartyPackages.containsKey(_baseName(d))) _rel(d),
];

final List<String> _scanRoots = <String>[..._appScanRoots, ..._packageRoots];

String _baseName(FileSystemEntity e) => _rel(e).split('/').last;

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

String _rel(FileSystemEntity f) => f.path.replaceAll(r'\', '/');

List<File> _sources(String root) {
  // 整棵 app `lib` 走共享语料（同一进程里只列一次，[_code] 复用它缓存的去注释文本）。lib 下
  // 只有 `.dart` 在 [_scanExtensions] 里，也没有 ephemeral / build 目录，与下面的枚举等价。
  // 生成文件也收：开通道的生成器产物（如 pigeon 的 `*.g.dart`）同样要追到生成常量。
  if (root == 'lib') {
    return <File>[
      for (final SourceFile f in dartSourcesUnder(
        'lib',
        generated: GeneratedSources.include,
      ))
        f.file,
    ];
  }
  final Directory dir = Directory(root);
  if (!dir.existsSync()) return const <File>[];
  final bool package = root.startsWith('../packages/');
  return dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((File f) => _scanExtensions.any((String e) => f.path.endsWith(e)))
      .where((File f) {
        final String p = _rel(f).substring(root.length);
        // `flutter/ephemeral/` 是工具链生成的插件软链与注册器、`.dart_tool/` / `build/`
        // 是构建产物，都不是本仓源码。
        return !p.contains('/flutter/ephemeral/') &&
            !p.contains('/.dart_tool/') &&
            !p.contains('/build/') &&
            !(package && p.startsWith('/test/'));
      })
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

/// `//` 行注释与 `/* … */` 块注释换成等长空白（Dart / Kotlin / Swift / C++ 同一套注释与
/// 字符串词法，串里的 `//`——如 URL——不受影响；等长，下标仍对得上原文）。
String _stripComments(String src) => maskComments(src);

/// 本进程里各文件去注释后的文本（[_stripComments]），每个文件只读、只掩一次：一条用例扫完全部
/// 根，下一条用例不再重读重掩。共享语料里已有的文件（整棵 `lib`）直接用语料的掩码缓存。
final Map<String, String> _codeCache = <String, String>{};

String _code(File f) {
  final String rel = _rel(f);
  return _codeCache.putIfAbsent(
    rel,
    () => listedSourceFile(rel)?.masked ?? _stripComments(f.readAsStringSync()),
  );
}

/// 从 [open]（左圆括号或左花括号下标）起配对到对应的右括号，返回括号内的参数原文。
String _callArgs(String src, int open) {
  final String l = src[open];
  final String r = l == '{' ? '}' : ')';
  int depth = 0;
  for (int i = open; i < src.length; i++) {
    final String c = src[i];
    if (c == l) depth++;
    if (c == r) {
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
      files.map((File f) => _code(f)).join('\n');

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

  test('清单自检拒掉没有任何平台原生侧的通道（BUG-5670）', () {
    // 只有 Dart 半边的通道每次调用都是 MissingPluginException，调用点只能靠 catch 降级，
    // 用户看到的是「功能静默不生效」。清单不给这种通道留登记位。
    expect(
      validateChannelSpecs(const <ChannelSpec>[
        ChannelSpec(
          'dartOnly',
          'app.fushi.reader/dart_only',
          doc: '',
          platforms: <ChannelPlatform>[],
        ),
      ]),
      <String>['dartOnly: platforms 为空（没有原生侧的通道不登记，连 Dart 半边一起删）'],
    );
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
      final String src = _code(f);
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

  test('packages/ 下的第一方包都在扫描面里（vendored 豁免逐条登记）', () {
    final Set<String> dirs = <String>{
      for (final Directory d in Directory(
        '../packages',
      ).listSync().whereType<Directory>())
        _baseName(d),
    };
    expect(
      kVendoredThirdPartyPackages.keys.toSet().difference(dirs),
      isEmpty,
      reason: 'kVendoredThirdPartyPackages 里有已经不存在的目录，删掉',
    );
    expect(
      kVendoredThirdPartyPackages.keys.where(
        (String d) => d.startsWith('fushi_'),
      ),
      isEmpty,
      reason: '第一方包不许豁免',
    );
    expect(
      _packageRoots.map((String r) => r.split('/').last).toSet(),
      dirs.difference(kVendoredThirdPartyPackages.keys.toSet()),
    );
    // 哨兵：通道契约所在的包与已知用 app 通道的第一方包确实在扫描面里。
    expect(
      _packageRoots,
      containsAll(<String>[
        '../packages/fushi_anki',
        '../packages/fushi_platform',
      ]),
    );
    expect(
      handWritten(<String>['../packages/fushi_anki']).map(_rel),
      contains('../packages/fushi_anki/lib/src/ankidroid/anki_repository.dart'),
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
    final Map<String, String> sources = <String, String>{
      for (final File f in handWritten(_scanRoots)) _rel(f): _code(f),
    };
    final _ScanContext ctx = _ScanContext.of(sources);
    for (final MapEntry<String, String> e in sources.entries) {
      final String path = e.key;
      final String src = e.value;
      final List<(int, String)> names = _channelNameArgs(path, src, ctx);
      for (final (int at, String arg) in names) {
        ctorCalls++;
        final String where = '$path:${_lineOf(src, at)}';
        switch (_resolveName(arg, src, at)) {
          case _Generated() || _Framework() || _Delegated():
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
    // 片段里每个开通道处的判定，按位置排、空格连接。
    String? verdict(String path, String src) {
      final String code = _stripComments(src);
      final List<(int, String)> sites = _channelNameArgs(
        path,
        code,
        _ScanContext.of(<String, String>{path: code}),
      )..sort(((int, String) a, (int, String) b) => a.$1.compareTo(b.$1));
      if (sites.isEmpty) return null;
      return sites
          .map(
            ((int, String) s) => switch (_resolveName(s.$2, code, s.$1)) {
              _Generated() => 'generated',
              _Framework() => 'framework',
              _Delegated() => 'delegated',
              _Literal(:final String value) => 'literal:$value',
              _Dynamic(:final String prefix) => 'dynamic:$prefix',
              _Unresolved() => 'unresolved',
            },
          )
          .join(' ');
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
      // C++ 声明式直接初始化 / 花括号初始化 / 成员初始化列表。
      (
        'a.cc',
        'void r() { flutter::MethodChannel<flutter::EncodableValue> '
            'zz_channel(messenger, "zz.mut/cppdirect", &codec); }',
      ): 'literal:zz.mut/cppdirect',
      (
        'a.cc',
        'void r() { flutter::MethodChannel<flutter::EncodableValue> '
            'ch{messenger, "zz/brace", &codec}; }',
      ): 'literal:zz/brace',
      (
        'a.cc',
        'class H { H(M* m);\n'
            '  flutter::MethodChannel<flutter::EncodableValue> channel_; };\n'
            'H::H(M* m) : other_(1), channel_(m, "zz/member", &codec) {}',
      ): 'literal:zz/member',
      (
        'a.cc',
        'flutter::MethodChannel<flutter::EncodableValue> MakeChannel();',
      ): null,
      // 绕过通道类、直接在 messenger 上按名字收发。
      (
        'a.dart',
        'f() => ServicesBinding.instance.defaultBinaryMessenger'
            ".setMessageHandler('zz.mut/raw', h);",
      ): 'literal:zz.mut/raw',
      (
        'a.dart',
        "const _n = 'zz/rs'; f() => defaultBinaryMessenger.send(_n, null);",
      ): 'literal:zz/rs',
      ('a.dart', 'f(SendPort p) => p.send(1);'): null,
      (
        'a.dart',
        'f(B b) => b.defaultBinaryMessenger'
            '.setMockMessageHandler(FushiChannels.hdrOutput.name, h);',
      ): 'generated',
      (
        'a.dart',
        'class IosUrlEventChannel { const IosUrlEventChannel._(); '
            "static f() => IosUrlEventChannel.getInitialUrl('x'); }",
      ): null,
      (
        'a.kt',
        'engine.dartExecutor.binaryMessenger.setMessageHandler("zz/kt", h)',
      ): 'literal:zz/kt',
      (
        'a.java',
        'engine.getDartExecutor().getBinaryMessenger().send("zz/j2", buf);',
      ): 'literal:zz/j2',
      ('a.cpp', 'messenger->SetMessageHandler("zz/cpp2", h);'):
          'literal:zz/cpp2',
      (
        'a.swift',
        'messenger.setMessageHandlerOnChannel("zz/sw2", binaryMessageHandler: h)',
      ): 'literal:zz/sw2',
      ('a.swift', 'messenger.send(onChannel: "zz/sw3", message: d)'):
          'literal:zz/sw3',
      ('a.swift', 'subject.send(value)'): null,
      ('a.swift', 'extension FlutterMethodChannel { func x() {} }'): null,
      (
        'a.cc',
        'fl_binary_messenger_set_message_handler_on_channel('
            'messenger, "zz/gl", h, d, n);',
      ): 'literal:zz/gl',
      (
        'a.m',
        '[messenger setMessageHandlerOnChannel:@"zz/objc" '
            'binaryMessageHandler:h];',
      ): 'literal:zz/objc',
      // Dart 子类：名字在 `super(…)` 定死的（类名不必以 MethodChannel 结尾），查那一处；
      // 转交名字的（`super.name` / `: super(<形参>)`，可递归），查它的构造调用。
      (
        'a.dart',
        "class Foo extends MethodChannel { Foo._() : super('zz/sub'); "
            'static final Foo i = Foo._(); }',
      ): 'literal:zz/sub',
      (
        'a.dart',
        'class Foo extends MethodChannel { Foo._() : super(_n); '
            "static const String _n = 'zz/subc'; }",
      ): 'literal:zz/subc',
      (
        'a.dart',
        'class Bar extends MethodChannel { Bar(String n) : super(n); }\n'
            "final Bar b = Bar('zz/fw');",
      ): 'literal:zz/fw',
      (
        'a.dart',
        'class Bar extends MethodChannel { const Bar(super.name); }\n'
            'class Baz extends Bar { const Baz(super.name); }\n'
            "final Baz b = Baz('zz/tr');",
      ): 'literal:zz/tr',
      ('a.dart', 'class Foo extends EventChannel { Foo() : super(pick()); }'):
          'unresolved',
      // 直接在 messenger 上装处理器：按方法名认，不看接收者叫什么。
      (
        'a.kt',
        'val m = engine.dartExecutor.binaryMessenger\n'
            'm.setMessageHandler("zz.mut/ktm", null)',
      ): 'literal:zz.mut/ktm',
      (
        'a.dart',
        "f(BinaryMessenger bm) => bm.setMessageHandler('zz.mut/bm', null);",
      ): 'literal:zz.mut/bm',
      (
        'a.cpp',
        'void r() { auto* bm = messenger; '
            'bm->SetMessageHandler("zz.mut/cppbm", nullptr); }',
      ): 'literal:zz.mut/cppbm',
      (
        'a.dart',
        "f(TestDefaultBinaryMessenger t) => t.setMockMessageHandler('zz/mk', h);",
      ): 'literal:zz/mk',
      // 通道对象上的同名方法只收处理器，不是按名字收发。
      (
        'a.dart',
        'f(BasicMessageChannel<Object?> c) => c.setMessageHandler(h);',
      ): null,
      (
        'a.dart',
        'f(BasicMessageChannel<Object?> c) => c.setMessageHandler(h,);',
      ): null,
      ('a.kt', 'channel.setMessageHandler { m, reply -> reply.reply(m) }'):
          null,
      ('a.kt', 'channel.setMessageHandler(h)'): null,
      // Kotlin 尾随 lambda：括号里只剩名字，处理器在括号外，仍是按名字收发。
      (
        'a.kt',
        'm.setMessageHandler("zz.mut/kt-trailing") { message, reply ->\n'
            '  reply.reply(null)\n}',
      ): 'literal:zz.mut/kt-trailing',
      ('a.cpp', 'channel->SetMessageHandler([](auto& m, auto r) { r(m); });'):
          null,
      // dart:ui 引擎层直接按名字收发。
      (
        'a.dart',
        'f() => PlatformDispatcher.instance'
            ".sendPlatformMessage('zz.mut/pd', d, cb);",
      ): 'literal:zz.mut/pd',
      (
        'a.dart',
        'f() => ServicesBinding.instance.channelBuffers'
            ".setListener('zz.mut/cb', l);",
      ): 'literal:zz.mut/cb',
      ('a.dart', "f() => ui.channelBuffers.push('zz/cbp', d, cb);"):
          'literal:zz/cbp',
      // 先把 channelBuffers 存进局部变量 / 字段，再在上面收发。
      (
        'a.dart',
        'f() {\n  final cb = ServicesBinding.instance.channelBuffers;\n'
            "  cb.push('zz.mut/cb-local', d, c);\n}",
      ): 'literal:zz.mut/cb-local',
      (
        'a.dart',
        'class K {\n  final ChannelBuffers? _bufs;\n'
            "  void f() => _bufs?.setListener('zz.mut/cb-field', l);\n}",
      ): 'literal:zz.mut/cb-field',
      // 不是 ChannelBuffers 的同名方法不算。
      ('a.dart', "f(List<int> cb) => cb.push('zz.mut/not-cb', d, c);"): null,
      ('a.dart', "f(B b) => b.channelBuffers.push('flutter/lifecycle', d, c);"):
          'literal:flutter/lifecycle',
      (
        'a.dart',
        'f(B b) => b.channelBuffers.push(SystemChannels.lifecycle.name, d, c);',
      ): 'framework',
      ('a.dart', 'f(B b) => b.channelBuffers.push(Foo.channel.name, d, c);'):
          'unresolved',
      // 经类型别名开通道（C++ using / typedef、Kotlin typealias / import as、Dart typedef），
      // 以及 C++17 省掉模板实参的直接初始化。
      (
        'a.cc',
        'using ZzCh = flutter::MethodChannel<flutter::EncodableValue>;\n'
            'void r() { ZzCh ch(messenger, "zz.mut/alias", &codec); }',
      ): 'literal:zz.mut/alias',
      (
        'a.cc',
        'typedef flutter::EventChannel<flutter::EncodableValue> ZzEv;\n'
            'void r() { auto c = std::make_unique<ZzEv>(messenger, "zz/td", '
            '&codec); }',
      ): 'literal:zz/td',
      (
        'a.cc',
        'using ZzCh = flutter::MethodChannel<>;\nusing ZzCh2 = ZzCh;\n'
            'class H { H(M* m); ZzCh2 channel_; };\n'
            'H::H(M* m) : channel_(m, "zz/am", &codec) {}',
      ): 'literal:zz/am',
      (
        'a.cc',
        'void r() { flutter::MethodChannel ch(messenger, "zz/ctad", &codec); }',
      ): 'literal:zz/ctad',
      ('a.cc', 'class FooMethodChannel final { int x; };'): null,
      (
        'a.kt',
        'typealias ZzKt = MethodChannel\nval c = ZzKt(messenger, "zz/kta")',
      ): 'literal:zz/kta',
      (
        'a.kt',
        'import io.flutter.plugin.common.MethodChannel as Mc\n'
            'val c = Mc(messenger, "zz/kimp")',
      ): 'literal:zz/kimp',
      ('a.dart', "typedef Ch = MethodChannel;\nfinal Ch c = Ch('zz/dtd');"):
          'literal:zz/dtd',
      ('a.dart', 'typedef Cb = void Function();\nf() => g(Cb);'): null,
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
      handWritten(<String>[
        'lib',
        'integration_test',
        ..._packageRoots,
      ]).where((File f) => f.path.endsWith('.dart')),
    );
    // 不设豁免表（BUG-5670）：原生侧还注册着、Dart 调用方已删的通道，连原生侧一起删。
    final List<String> unused = <String>[
      for (final ChannelSpec s in kChannelSpecs)
        if (!RegExp(
          '(FushiChannels|FushiPlatformViews)\\.${s.id}\\b',
        ).hasMatch(dart))
          s.id,
    ];
    expect(unused, isEmpty);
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
    final String constants = File(kDartOutput).readAsStringSync();
    final List<File> dartFiles = handWritten(<String>[
      'lib',
      'integration_test',
      ..._packageRoots,
    ]).where((File f) => f.path.endsWith('.dart')).toList();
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
      if (_code(f).contains('.debugMethodChannel')) {
        problems.add('${_rel(f)}: 生产代码用了 debugMethodChannel');
      }
    }
    // 类型化入口本身不暴露按字符串发方法的口子。
    final String channelSrc = File(_fushiChannelSource).readAsStringSync();
    final String body = balancedBlockFrom(
      channelSrc,
      anchorIndex(channelSrc, 'class FushiContractChannel'),
      what: 'class FushiContractChannel',
    );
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
      final String src = _code(f);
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
      reason: '清单里每种 Android 引擎都要有人调它的装通道入口',
    );
    // Dart 入口只由生成的 start<Engine>Engine 执行（入口函数与装的通道出自清单同一条目），
    // 手写代码与各 AndroidManifest 都不自己选 Dart 入口。
    final List<String> handExecuted = <String>[
      for (final File f in handWritten(<String>['android/app/src/main']))
        ..._androidEntrypointOverrides(_rel(f), _code(f)),
      for (final File f
          in Directory('android/app/src')
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => _rel(f).endsWith('/AndroidManifest.xml')))
        ..._androidEntrypointOverrides(
          _rel(f),
          maskHtmlComments(f.readAsStringSync()),
        ),
    ];
    expect(
      handExecuted,
      isEmpty,
      reason: '改用生成的 FushiEngineChannels.start<Engine>Engine',
    );
  });

  test('Android 手写选 Dart 入口判定拦得住各种绕法（变异自检）', () {
    final Map<(String, String), int> cases = <(String, String), int>{
      ('A.java', 'e.getDartExecutor().executeDartEntrypoint(x);'): 1,
      ('A.java', 'new DartExecutor.DartEntrypoint(p, "popupMain")'): 1,
      ('A.kt', 'val d = DartExecutor.DartEntrypoint.createDefault()'): 1,
      (
        'A.kt',
        'class P : FlutterActivity() {\n'
            '  override fun getDartEntrypointFunctionName() = "popupMain"\n}',
      ): 1,
      (
        'A.java',
        'class P extends FlutterActivity { @Override public String '
            'getDartEntrypointLibraryUri() { return "package:x/y.dart"; } }',
      ): 1,
      ('A.java', 'FlutterFragment.withNewEngine().dartEntrypoint("x").build()'):
          1,
      ('A.kt', 'FlutterEngineGroup.Options(c).setDartEntrypoint(d)'): 1,
      (
        'AndroidManifest.xml',
        '<meta-data android:name="io.flutter.Entrypoint" '
            'android:value="popupMain" />',
      ): 1,
      (
        'AndroidManifest.xml',
        '<meta-data android:name="io.flutter.EntrypointUri" '
            'android:value="package:x/y.dart" />',
      ): 1,
      ('A.java', 'FushiEngineChannels.startPopupEngine(engine, x);'): 0,
    };
    for (final MapEntry<(String, String), int> c in cases.entries) {
      expect(
        _androidEntrypointOverrides(c.key.$1, c.key.$2),
        hasLength(c.value),
        reason: c.key.$2,
      );
    }

    // 根库转发只许一句。
    const String imp = "import 'package:fushi/popup_main.dart' as popup;\n";
    const String pragma = "@pragma('vm:entry-point')\n";
    final Map<String, int> forwarders = <String, int>{
      '$imp${pragma}void popupMain() {\n  popup.popupMain();\n}\n': 0,
      '$imp${pragma}void popupMain() {\n  warmUp();\n  popup.popupMain();\n}\n':
          1,
      '$imp${pragma}void popupMain() {\n  other.popupMain();\n}\n': 1,
      '$imp${pragma}void popupMain() => popup.popupMain();\n': 1,
      '${pragma}void popupMain() {\n  popup.popupMain();\n}\n': 1,
      '$imp\n': 1,
    };
    for (final MapEntry<String, int> c in forwarders.entries) {
      expect(
        _rootForwarderProblems(c.key, <(String, String)>[
          ('popupMain', 'lib/popup_main.dart'),
        ]),
        hasLength(c.value),
        reason: c.key,
      );
    }
  });

  test('Dart 侧按「平台 + Android 引擎」判 isSupported：每个引擎入口都声明自己', () {
    // 按语法树取：枚举常量与入口函数的第一条语句（注释里的同名文本不是 AST 节点）。
    final List<EnumDeclaration> enums = <EnumDeclaration>[
      for (final CompilationUnit u in DartSource.file(
        _fushiChannelSource,
      ).units)
        for (final EnumDeclaration d in nodesOf<EnumDeclaration>(u))
          if (d.namePart.typeName.lexeme == 'FushiAndroidEngine') d,
    ];
    expect(
      enums,
      hasLength(1),
      reason: '$_fushiChannelSource 的 FushiAndroidEngine',
    );
    expect(
      <String>[
        for (final EnumConstantDeclaration c in enums.single.body.constants)
          c.name.lexeme,
      ],
      AndroidEngine.values.map((AndroidEngine e) => e.name).toList(),
      reason: 'FushiAndroidEngine 与清单 AndroidEngine 一一对应',
    );
    // 每种引擎的 Dart 入口（清单 AndroidEngine.dartEntrypoint，生成的 start<Engine>Engine
    // 执行的那个函数）第一句声明自己。
    final List<String> missing = <String>[];
    for (final AndroidEngine e in AndroidEngine.values) {
      final List<FunctionDeclaration> entry = <FunctionDeclaration>[
        for (final AstNode d in DartSource.file(
          e.dartLibrary,
        ).functionsNamed(e.dartEntrypoint))
          if (d is FunctionDeclaration && d.parent is CompilationUnit) d,
      ];
      if (entry.length != 1) {
        missing.add('${e.dartLibrary}: 没有顶层函数 ${e.dartEntrypoint}');
        continue;
      }
      final FunctionBody body = entry.single.functionExpression.body;
      final Statement? first = body is BlockFunctionBody
          ? body.block.statements.firstOrNull
          : null;
      if (first == null ||
          !sameCode(
            first.toSource(),
            'declareFushiAndroidEngine(FushiAndroidEngine.${e.name});',
          )) {
        missing.add(
          '${e.dartLibrary}: 第一句不是 declareFushiAndroidEngine(…${e.name})',
        );
      }
    }
    expect(missing, isEmpty);

    // 生成的 start<Engine>Engine 构造 DartEntrypoint 不带库 URI：引擎在根库 lib/main.dart
    // 里按函数名找入口。所以入口不在 main.dart 的引擎，main.dart 里同名的 vm:entry-point
    // 函数只许有一句「调清单 dartLibrary 里的同名函数」——多写的任何一句都会跑在引擎
    // 还没声明的 isolate 里。
    expect(
      _rootForwarderProblems(
        _stripComments(File('lib/main.dart').readAsStringSync()),
        <(String, String)>[
          for (final AndroidEngine e in AndroidEngine.values)
            if (!e.hostRunsEntrypoint && e.dartLibrary != 'lib/main.dart')
              (e.dartEntrypoint, e.dartLibrary),
        ],
      ),
      isEmpty,
    );
    expect(
      RegExp(
        r'declareFushiAndroidEngine\(',
      ).allMatches(readAll(handWritten(<String>['lib']))).length,
      AndroidEngine.values.length,
      reason: '只有引擎入口声明引擎',
    );

    // lib 里全部顶层根入口（`@pragma('vm:entry-point')` 的顶层函数）：要么是清单里某种
    // 引擎的 Dart 入口（含 main.dart 里同名的转发），要么是插件自建引擎的入口、在
    // kPluginEngineEntrypoints 写明不装 app 通道（不声明引擎，isSupported 一律答不支持）。
    final Set<String> engineEntries = <String>{
      for (final AndroidEngine e in AndroidEngine.values) e.dartEntrypoint,
    };
    final Set<String> pluginSeen = <String>{};
    final List<String> undeclared = <String>[];
    for (final File f in handWritten(<String>['lib'])) {
      final String src = _code(f);
      for (final RegExpMatch m in RegExp(
        r'''^@pragma\(['"]vm:entry-point['"]\)\s*'''
        r'(?:@\w+(?:\([^()]*\))?\s*)*'
        r'(?!(?:abstract|base|final|sealed|interface|mixin|class|enum|extension|typedef|const|var|late)\b)'
        r'(?:[\w<>?, ]+\s+)?(\w+)\s*\(',
        multiLine: true,
      ).allMatches(src)) {
        final String fn = m[1]!;
        if (engineEntries.contains(fn)) continue;
        if (kPluginEngineEntrypoints.containsKey(fn)) {
          pluginSeen.add(fn);
          continue;
        }
        undeclared.add('${_rel(f)}:${_lineOf(src, m.start)}: $fn');
      }
    }
    expect(
      undeclared,
      isEmpty,
      reason:
          '新根入口：是 app 自己起的 Android 引擎就进清单 AndroidEngine（生成 '
          'start<Engine>Engine、入口第一句声明引擎）；是插件起的引擎就登记进 '
          'kPluginEngineEntrypoints',
    );
    expect(
      kPluginEngineEntrypoints.keys.toSet().difference(pluginSeen),
      isEmpty,
      reason: 'kPluginEngineEntrypoints 里有已经不存在的入口，删掉',
    );
  });

  test('Android 造引擎判定拦得住各种绕法（变异自检）', () {
    List<String> problems(String path, String src) =>
        _androidEngineSites(path, _stripComments(src)).$2;

    expect(
      problems(
        'A.java',
        'void a(Context c) { FlutterEngine e = new FlutterEngine(c); '
            'FushiEngineChannels.startPopupEngine(e, x); }',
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
            'FushiEngineChannels.startPopupEngine(e, x); '
            'FlutterEngine f = new FlutterEngine(c); }',
      ),
      hasLength(1),
      reason: '同文件里 bind 过别的引擎不算',
    );
    expect(
      problems(
        'A.kt',
        'fun a(c: Context) { val e = FlutterEngine(c)\n'
            'FushiEngineChannels.startPopupEngine(e, x)\n}\n'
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
    // 字段引擎：作用域是造引擎调用点所在的方法体，不退回整个文件（另一个方法里 bind
    // 了同名字段不算）。
    expect(
      problems(
        'ZzMut2.java',
        'class ZzMut2 {\n  FlutterEngine engine;\n'
            '  void a(Context c) { engine = new FlutterEngine(c); }\n'
            '  void b(Context c) { engine = new FlutterEngine(c); '
            'FushiEngineChannels.startPopupEngine(engine, x); }\n}',
      ),
      hasLength(1),
      reason: '字段引擎按方法体判',
    );
    expect(
      problems(
        'A.kt',
        'object H {\n  private var engine: FlutterEngine? = null\n'
            '  fun a(c: Context) {\n    if (engine == null) {\n'
            '      val e = FlutterEngine(c)\n'
            '      FushiEngineChannels.startPopupEngine(e, x)\n'
            '      engine = e\n    }\n  }\n}',
      ),
      isEmpty,
      reason: 'start<Engine>Engine 也是装通道入口；方法里的内层块照样能查',
    );
    expect(
      problems(
        'A.java',
        'class A { final FlutterEngine engine = new FlutterEngine(c); '
            'void b() { FushiEngineChannels.startPopupEngine(engine, x); } }',
      ),
      hasLength(1),
      reason: '字段初始化里造的引擎没有方法体可查',
    );
  });
}
