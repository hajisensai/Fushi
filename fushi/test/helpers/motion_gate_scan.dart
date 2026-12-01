/// 动画时长门控扫描（`motion_type_token_guard_test.dart` 的结构约束）。
///
/// 纯 Dart（只依赖 [maskCommentsAndStrings] 掩过的源码），不 import flutter_test，
/// 方便守卫与临时脚本共用同一份判据。
///
/// 判定方向是**白名单**：动画时长实参的值只有能证明「随墨水屏 / 减弱动态效果
/// 归零」才算门控——
///
/// - 含 `fushiMotionDuration(`、`context.fushiMotion` / `.fushiMotion.`、
///   `FushiMotionScheme.of(`（这些都经 `fushiMotionEnabled` 一处判据）；
/// - 等于 `Duration.zero`；
/// - `fushiMotionEnabled(context) ? … : Duration.zero`（同一判据的手写形式）；
/// - 标识符能在同文件里解析到上面这些：局部变量 / 字段的每一处赋值都已门控、
///   `FushiMotionScheme` 类型的变量 / 参数、`=>` 体已门控的同文件 Duration 函数。
///
/// 其余一律算未门控：`widget.x`、只由构造参数赋值的字段（构造默认值写在
/// `this.x = …` 里也一样）、原始 token（`FushiMotion.*` / `Durations.*`）、
/// `Duration(` 字面量、别的文件里的常量、无法解析的来源。三元 / `??` 的每个分支
/// 分别判定。
library;

import 'source_mask.dart';

/// 一处没能证明已门控的动画时长实参。
class UngatedMotionArg {
  UngatedMotionArg(this.offset, this.call, this.arg, this.why);

  /// 实参名在掩码源码里的偏移。
  final int offset;

  /// 外层调用名（如 `AnimatedOpacity`、`position.animateTo`）。
  final String call;

  /// 实参名（`duration` / `insetAnimationDuration` …）。
  final String arg;

  /// 为什么算未门控。
  final String why;
}

/// 吃时长实参的动画原语：隐式动画、补间、控制器、滚动动画、对话框嵌入动画、
/// liquid_glass 弹簧。`AnimationStyle(…)` 是样式对象的**定义**（token 层），
/// 门控在它被路由 / 弹层消费处（见 BUG 登记），不在这里扫。
final RegExp motionPrimitiveCall = RegExp(
  r'^(?:\w*Animated\w*|AnimationController|TweenAnimationBuilder|'
  r'animateTo|ensureVisible|animateToPage|nextPage|'
  r'previousPage|Dialog|Dialog\.fullscreen|GlassSpring\.\w+)$',
);

/// 实参名本身就表明是动画时长（任何调用都算）：`transitionDuration`、
/// `insetAnimationDuration`、`animationDuration`、`controlsTransitionDuration` …
final RegExp _animationNamedArg = RegExp(r'[Aa]nimation|[Tt]ransition');

final RegExp _durationArg = RegExp(r'[(,]\s*(\w*[Dd]uration)\s*:(?!:)');
final RegExp _numericLiteral = RegExp(r'^[\d.]+$');

/// 未经门控的原始时长来源：动效 token（`fushi_motion_tokens.dart` 里的
/// `FushiMotion.*`、`FushiSprings.*`、`fushiMd3StateDuration`）与 M3 [Durations] 档位。
final RegExp rawMotionToken = RegExp(
  r'\b(?:FushiMotion\.(?:micro|short|medium|long|longReverse|staggerStep|'
  r'strokeSweepPerEm|ambientDrift|ambientSpin|ambientBreath|ambientBreathBusy|'
  r'ambientFrameInterval)|Durations\.\w+|FushiSprings\.\w+|'
  r'fushiMd3StateDuration)\b',
);
final RegExp _rawDurationLiteral = RegExp(r'\bDuration\(');
final RegExp _gateMarker = RegExp(
  r'fushiMotionDuration\(|\.fushiMotion\b|FushiMotionScheme\.of\(',
);
final RegExp _handGate = RegExp(
  r'^fushiMotionEnabled\(\w+\)\s*\?[^?:]*:\s*Duration\.zero$',
);
final RegExp _bareIdentifier = RegExp(r'(?<![\w$.])([A-Za-z_]\w*)\b');
const Set<String> _neutralIdentifiers = <String>{
  'context',
  'this',
  'const',
  'null',
  'true',
  'false',
  'Duration',
  'GATED',
};

/// [code]（已掩码）里没能证明已门控的动画时长实参。标识符在 [library]（同一个库
/// 的主文件与全部 part 拼起来的掩码源码，part 之间共享作用域）里解析，缺省即 [code]。
List<UngatedMotionArg> ungatedMotionArgs(String code, {String? library}) {
  final List<UngatedMotionArg> out = <UngatedMotionArg>[];
  for (final RegExpMatch m in _durationArg.allMatches(code)) {
    final String arg = m.group(1)!;
    final String call = enclosingCallName(code, m.start + 1);
    if (call.endsWith('SnackBar')) continue;
    if (!_animationNamedArg.hasMatch(arg) &&
        !motionPrimitiveCall.hasMatch(call) &&
        !motionPrimitiveCall.hasMatch(call.split('.').last)) {
      continue;
    }
    final String value = argValue(code, m.end).trim();
    // 场景参数里同名的秒数（double），不是 Duration。
    if (_numericLiteral.hasMatch(value)) continue;
    final String? why = ungatedReason(
      value,
      library ?? code,
      file: code,
      at: m.start,
      allowNull: arg.startsWith('reverse'),
    );
    if (why != null) {
      out.add(
        UngatedMotionArg(m.start + m.group(0)!.indexOf(arg), call, arg, why),
      );
    }
  }
  // 控制器构造后改时长（`_c.duration = …` / `..reverseDuration = …`）与构造实参
  // 同一类：改写成未门控的值，减弱动态效果下照样播放。
  for (final RegExpMatch m in _durationAssign.allMatches(code)) {
    final String value = _cascadeHead(argValue(code, m.end)).trim();
    final String? why = ungatedReason(
      value,
      library ?? code,
      file: code,
      at: m.start,
      allowNull: m.group(1)!.startsWith('reverse'),
    );
    if (why != null) {
      out.add(
        UngatedMotionArg(
          m.start + m.group(0)!.indexOf(m.group(1)!),
          '.${m.group(1)} =',
          m.group(1)!,
          why,
        ),
      );
    }
  }
  out.sort((UngatedMotionArg a, UngatedMotionArg b) => a.offset - b.offset);
  return out;
}

/// 级联里的赋值值到同层下一个 `..` 为止（`_c..duration = d..forward()`）。
String _cascadeHead(String value) {
  int depth = 0;
  for (int i = 0; i + 1 < value.length; i++) {
    final String c = value[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      depth--;
    } else if (depth == 0 && c == '.' && value[i + 1] == '.') {
      return value.substring(0, i);
    }
  }
  return value;
}

/// `x.duration = …` / `..reverseDuration = …`（`this.duration = …` 是构造参数默认值，
/// 不是改写控制器）。
final RegExp _durationAssign = RegExp(
  r'(?:(?<!\bthis)\.|\.\.)\s*(duration|reverseDuration)\s*=(?![=>])',
);

/// [value] 为什么不算门控；已门控返回 null。
///
/// 标识符先在 [file] 里 [at] 之前找最近的局部声明（`final Duration d = …`，局部
/// 变量遮蔽同名字段）；找不到再在 [library] 里看它的**每一处**赋值。
/// [allowNull]：反向时长（`reverseDuration` 等）为 null 即沿用已门控的正向时长。
String? ungatedReason(
  String value,
  String library, {
  String? file,
  int at = -1,
  bool allowNull = false,
}) => _Resolver(library, file, allowNull: allowNull).value(value.trim(), at);

class _Resolver {
  _Resolver(this.library, this.file, {required this.allowNull});

  final String library;
  final String? file;
  final bool allowNull;
  final Set<String> visiting = <String>{};

  String? value(String v, int at) {
    if (_handGate.hasMatch(v)) return null;
    for (final String branch in _branches(v)) {
      final String? why = leaf(branch, at);
      if (why != null) return why;
    }
    return null;
  }

  String? leaf(String leaf, int at) {
    final String b = leaf.replaceFirst(RegExp(r'^const\s+'), '').trim();
    if (b == 'Duration.zero') return null;
    if (allowNull && b == 'null') return null;
    bool evidence = _gateMarker.hasMatch(b);
    final String rest = _blankGateCalls(b);
    final RegExpMatch? token = rawMotionToken.firstMatch(rest);
    if (token != null) return token.group(0);
    if (_rawDurationLiteral.hasMatch(rest)) return 'Duration 字面量';
    if (RegExp(r'\bwidget\s*\??\.').hasMatch(rest)) {
      return 'widget.x 转手（门控要放在消费处）';
    }
    // 调用的实参不是时长来源（`fushiTiltEaseDuration(context, p)` 的 p 是坐标），
    // 来源看被调函数本身。
    final String heads = _blankCallArgs(rest);
    for (final RegExpMatch m in _bareIdentifier.allMatches(heads)) {
      final String name = m.group(1)!;
      if (_neutralIdentifiers.contains(name)) continue;
      final String after = heads.substring(m.end);
      // `ctx.fushiMotion.<token>`：ctx 是 BuildContext，门控在 fushiMotion 里。
      if (RegExp(r'^\s*\.\s*fushiMotion\b').hasMatch(after)) continue;
      final String? why = _identifier(name, after, at);
      if (why == _neutral) continue;
      if (why != null) return why;
      evidence = true;
    }
    return evidence ? null : '无法证明已门控';
  }

  /// null = 已门控；[_neutral] = 不是时长来源（不计证据）；其余 = 未门控原因。
  String? _identifier(String name, String after, int at) {
    final String n = RegExp.escape(name);
    if (RegExp(r'^\s*(?:<[^()]*>)?\s*\(').hasMatch(after)) {
      final RegExpMatch? fn = RegExp(
        r'\bDuration\??\s+' + n + r'\s*\([^)]*\)\s*=>',
      ).firstMatch(library);
      if (fn == null) return _neutral;
      return _follow('$name()', <String>[argValue(library, fn.end)], -1);
    }
    if (RegExp(r'\bFushiMotionScheme\??\s+' + n + r'\b').hasMatch(library)) {
      return null;
    }
    final String? local = file;
    if (local != null && at >= 0) {
      RegExpMatch? decl;
      for (final RegExpMatch d in RegExp(
        r'\b(?:final|var|late)\s+(?:Duration\??\s+)?' +
            n +
            r'\s*=(?![=>])|\bDuration\??\s+' +
            n +
            r'\s*=(?![=>])',
      ).allMatches(local)) {
        if (d.start >= at) break;
        decl = d;
      }
      if (decl != null) {
        return _follow(name, <String>[argValue(local, decl.end)], decl.start);
      }
    }
    final List<String> assigns = <String>[
      for (final RegExpMatch a in RegExp(
        r'(?<![\w$.])' + n + r'\s*=(?![=>])|\bget\s+' + n + r'\s*=>',
      ).allMatches(library))
        argValue(library, a.end),
    ];
    if (assigns.isNotEmpty) return _follow(name, assigns, -1);
    if (RegExp(r'\bDuration\??\s+' + n + r'\b').hasMatch(library)) {
      return '$name：字段 / 参数，来源未门控（门控要放在消费处）';
    }
    return _neutral;
  }

  String? _follow(String name, List<String> sources, int at) {
    if (!visiting.add(name)) return '$name 循环引用';
    try {
      for (final String s in sources) {
        final String? why = value(s.trim(), at);
        if (why != null) return '$name ← $why';
      }
      return null;
    } finally {
      visiting.remove(name);
    }
  }
}

const String _neutral = '\u0000neutral';

/// 把每个调用的实参表清空：`f(a, b)` → `f()`。
String _blankCallArgs(String s) {
  final StringBuffer out = StringBuffer();
  int i = 0;
  for (final RegExpMatch m in RegExp(
    r'\w\s*(?:<[^()]*>)?\s*\(',
  ).allMatches(s)) {
    if (m.start < i) continue;
    out.write(s.substring(i, m.end));
    int depth = 1;
    int j = m.end;
    for (; j < s.length && depth > 0; j++) {
      if (s[j] == '(') {
        depth++;
      } else if (s[j] == ')') {
        depth--;
      }
    }
    out.write(')');
    i = j;
  }
  out.write(s.substring(i));
  return out.toString();
}

/// 把 `fushiMotionDuration(…)` 整段换成占位，里面的原始 token 是被门控的实参。
String _blankGateCalls(String s) {
  final StringBuffer out = StringBuffer();
  int i = 0;
  while (true) {
    final int at = s.indexOf('fushiMotionDuration(', i);
    if (at < 0) break;
    out.write(s.substring(i, at));
    int depth = 0;
    int j = at + 'fushiMotionDuration'.length;
    for (; j < s.length; j++) {
      if (s[j] == '(') {
        depth++;
      } else if (s[j] == ')' && --depth == 0) {
        break;
      }
    }
    out.write('GATED');
    i = j + 1;
    if (i > s.length) i = s.length;
  }
  out.write(s.substring(i));
  return out.toString();
}

/// 顶层三元 / `??` 的各个分支（条件本身不算时长来源）。
List<String> _branches(String v) {
  int depth = 0;
  int question = -1;
  int nested = 0;
  for (int i = 0; i < v.length; i++) {
    final String c = v[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      depth--;
    } else if (depth == 0 && c == '?') {
      final String next = i + 1 < v.length ? v[i + 1] : '';
      if (next == '?') {
        if (question < 0) {
          return <String>[
            ..._branches(v.substring(0, i)),
            ..._branches(v.substring(i + 2)),
          ];
        }
        i++;
        continue;
      }
      if (next == '.') continue;
      if (question < 0) {
        question = i;
      } else {
        nested++;
      }
    } else if (depth == 0 && c == ':' && question >= 0) {
      if (nested > 0) {
        nested--;
        continue;
      }
      return <String>[
        ..._branches(v.substring(question + 1, i)),
        ..._branches(v.substring(i + 1)),
      ];
    }
  }
  return <String>[v.trim()];
}

/// 从 [from] 起到同层 `,` / `;` / 闭括号为止的实参表达式。
String argValue(String code, int from) {
  int depth = 0;
  for (int i = from; i < code.length; i++) {
    final String c = code[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      if (depth == 0) return code.substring(from, i);
      depth--;
    } else if ((c == ',' || c == ';') && depth == 0) {
      return code.substring(from, i);
    }
  }
  return code.substring(from);
}

final RegExp _trailingIdentifier = RegExp(r'([\w.]+)\s*(?:<[^()]*>)?\s*$');

/// [offset] 所在实参列表的调用名（向前找到未闭合的 `(`，取它前面的标识符）。
String enclosingCallName(String code, int offset) {
  int depth = 0;
  for (int i = offset - 1; i >= 0; i--) {
    final String c = code[i];
    if (c == ')' || c == ']' || c == '}') {
      depth++;
    } else if (c == '(' || c == '[' || c == '{') {
      if (depth > 0) {
        depth--;
        continue;
      }
      if (c != '(') return '';
      final int from = i > 200 ? i - 200 : 0;
      return _trailingIdentifier
              .firstMatch(code.substring(from, i))
              ?.group(1) ??
          '';
    }
  }
  return '';
}

final RegExp _partOfDirective = RegExp(r"^part of '([^']+)';", multiLine: true);

/// [path]（`/` 分隔）所属库的主文件：part 文件取 `part of` 指向的文件，其余是自己。
String libraryOf(String path, String raw) {
  final RegExpMatch? partOf = _partOfDirective.firstMatch(raw);
  if (partOf == null) return path;
  return Uri.parse(
    '${path.substring(0, path.lastIndexOf('/'))}/',
  ).resolve(partOf.group(1)!).toString();
}
