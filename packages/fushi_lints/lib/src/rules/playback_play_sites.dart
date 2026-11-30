import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/playback_play_sites.dart';
import '../ratchet.dart';

/// 「让媒体出声」的调用点是登记清单（架构重构 H6）。
///
/// 原先每个会暂停播放的功能各记一个「是不是我停的」布尔量、事后自己调 play 续播；
/// 新来源漏改一处就是「自己播起来」或「永远停住」（BUG-072、2544、4131、4198、
/// 4907/4908）。现在续播只在 `PlaybackHoldSet.release` 里判一次；再写一处「事后替
/// 用户播起来」——不管记账的变量叫什么、调的是 `play` 还是 `togglePlayPause` /
/// `playFromCue`——都会多一个调用点，于是红。
///
/// **不变式**：每个解析到「会出声的方法」的调用 / tear-off 都是一个登记过的调用点；
/// 「会出声的方法」这个集合是闭合的——从各后端真正出声的 API 出发，经控制器实现文件
/// 里不计数的内部互调、经接口分派能到达的每一个入口都带 `@startsPlayback`。
///
/// 集合的底按解析出的元素认，不按方法名：
/// - 本仓的方法：声明或它覆写的声明带 `@startsPlayback`
///   （`fushi/lib/src/media/playback/starts_playback.dart`）。播放控制器与后端端口
///   （`MusicOutputBackend.play`、`MangaAudioPlayerPort.play`、
///   `PlaybackHoldTarget.resume` ……）都在声明上标；
/// - 第三方播放器（外部库的声明加不了注解）：[externalTargets] 按「库 × 类 × 方法」
///   登记各后端真正出声的 API——media_kit `Player.play` / `playOrPause` / `open`
///   （`open` 显式 `play: false` 时不出声）、just_audio `AudioPlayer.play`。
/// 调用、tear-off、`?.`、别名导入都算；同名但别的类的 `play` 不算。kind 是
/// `声明类.方法名`。
///
/// 闭合性（[PlaybackPlaySites.unmarkedStarter]，不吃豁免），三条一起把底集推到每个
/// 能被外面调到的出声入口：
/// - **内部互调**：某个位置的出声调用不计数（控制器 / 后端实现文件里的内部互调）时，
///   包住它的非私有方法——直接调，或经本库的私有方法 / 函数一层层调到——必须带标记，
///   否则外面调这个包装方法就是没人数的出声入口；非私有的 getter / setter / 构造函数 /
///   顶层函数出声一律报（标记只能挂在方法上）；
/// - **接口分派**：一个方法调用时就会出声（方法体自己——不含交给别人稍后调的闭包——
///   里有出声调用，计不计数都算，直接或经私有 helper），而它实现了本包里的某个抽象
///   声明（后端端口 / 按住目标 / 遥控端口之类的接口成员），那个声明必须带标记——否则
///   经接口类型调用（`backend.play()`、`target.resume()`）就绕过了计数。有方法体的
///   父类方法不算端口（框架钩子的本仓基类 `initState` 之类），覆写里出声是子类自己的
///   调用点；
/// - **覆写一致**：带标记的方法覆写的声明（同一个包里的）也必须带标记。
///
/// 「接口分派」那条里「调用时就会出声」不看闭包，也不看方法 / 函数的 tear-off（把
/// 会出声的私有方法挂成回调同样是交给别人稍后调）；「内部互调」那条两者都看（定时器
/// 回调、挂上的监听在这个方法被调后出声，仍算它暴露的出声入口）。
///
/// **出声开关**：带 `@playbackGate` 的 bool 命名形参（`openPair(play: …)`、私有
/// `_open(play: …)`）表示「只有它为真时这次调用才出声」；第三方方法的开关来自
/// [externalTargets]（media_kit `open` 的 `play`）。开关实参是 `false`（或没传、默认
/// 值是 false），或是原样传下去的播放意图（带 `@playIntentState` 的 bool 字段 /
/// getter，含经 final 局部变量、`||` 两边都是、`&&` 一边是）时，这次调用不出声：不计
/// 数，也不让外层方法变成出声方法。`true`、取反、比较、调用等一律照常计数——保持现状
/// 只认「把当前播放意图原样传下去」。
///
/// **边界**：出声经闭包字段 / 回调注入（`onReady: () => _player.play()` 交给别的
/// 对象稍后调）、经 WebView 里的 JS（`video.play()`、MusicKit）规则看不到调用链；
/// 前者由各控制器的行为测试守，后者在 Dart 侧的入口上手标（网页播放页的 `_play`）。
/// 换 / 加第三方播放后端时要在 [externalTargets] 补上它出声的 API——这是唯一一张
/// 名单，因为外部库的声明加不了注解。
class PlaybackPlaySitesRule extends RatchetedRule {
  PlaybackPlaySitesRule()
    : super(PlaybackPlaySites.ledger, description: '让媒体出声的调用点是登记清单');

  static const String ruleName = PlaybackPlaySites.ruleName;

  static const String _markerLibrary =
      '/src/media/playback/starts_playback.dart';

  static const LintCode code = LintCode(
    ruleName,
    'Unregistered call to {0}: {1}',
    correctionMessage:
        'A feature that pauses playback temporarily must add a '
        'PlaybackHoldReason and acquire / release it '
        '(fushi/lib/src/media/playback/playback_hold_set.dart) instead of '
        'calling play itself. A genuine user / remote play goes into '
        'packages/fushi_lints/lib/src/ledger/playback_play_sites.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  static const LintCode stale = LintCode(
    '${ruleName}_stale_allowance',
    'fushi_lints allows {1} call(s) to {0} in this file but found {2}.',
    correctionMessage:
        'Lower or delete the Allowance in '
        'packages/fushi_lints/lib/src/ledger/playback_play_sites.dart.',
    severity: DiagnosticSeverity.WARNING,
  );

  /// 第三方播放器里会出声的方法：(库 URI 前缀, 类名, 方法名, 静音开关)。静音开关
  /// 非空时，调用显式传了 `开关: false`（字面量）就不出声、不算调用点
  /// （`Player.open(media, play: false)`）。
  static const List<(String, String, String, String?)> externalTargets =
      <(String, String, String, String?)>[
        ('package:media_kit/', 'Player', 'play', null),
        ('package:media_kit/', 'Player', 'playOrPause', null),
        ('package:media_kit/', 'Player', 'open', 'play'),
        ('package:just_audio/', 'AudioPlayer', 'play', null),
      ];

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final String? path = repoRelativePath(context);
    bool uncounted(String kind) =>
        path != null && ledger.isUncounted(path, kind);
    final _Collector collector = _Collector(uncounted);
    unit.accept(collector);
    final List<CompilationUnit> units = <CompilationUnit>[
      for (final RuleContextUnit u in context.allUnits) u.unit,
    ];
    final Set<Element> privateStarters = _privateStarters(units, uncounted);
    final Set<Element> anyPrivateStarters = _privateStarters(
      units,
      always,
      intoClosures: false,
    );
    unit.accept(
      _Closure(privateStarters, anyPrivateStarters, uncounted, collector.sites),
    );
    return collector.sites;
  }

  /// 「计不计数都算」的谓词（接口分派那条闭合性用）。
  static bool always(String kind) => true;

  /// [body] 里有出声调用：解析到会出声的方法且 [uncounted]，或调到
  /// [privateStarters] 里的私有方法 / 函数。[intoClosures] 为 false 时不看嵌套闭包
  /// 与方法 / 函数的 tear-off（都是交给别人稍后调的回调，调用这个方法本身不执行它；
  /// getter 读一次就是调一次，照算）。
  static bool startsSound(
    AstNode body,
    Set<Element> privateStarters,
    bool Function(String kind) uncounted, {
    bool intoClosures = true,
  }) {
    final _StartsSound probe = _StartsSound(
      privateStarters,
      uncounted,
      intoClosures: intoClosures,
    );
    body.accept(probe);
    return probe.found;
  }

  /// 库里经不计数的出声调用（直接或经别的私有方法）让媒体出声的私有方法 / 函数
  /// （不动点）。
  static Set<Element> _privateStarters(
    List<CompilationUnit> units,
    bool Function(String kind) uncounted, {
    bool intoClosures = true,
  }) {
    final Map<Element, FunctionBody> bodies = <Element, FunctionBody>{};
    for (final CompilationUnit unit in units) {
      unit.accept(_PrivateBodies(bodies));
    }
    final Set<Element> starters = <Element>{};
    bool changed = true;
    while (changed) {
      changed = false;
      for (final MapEntry<Element, FunctionBody> e in bodies.entries) {
        if (starters.contains(e.key)) continue;
        if (startsSound(
          e.value,
          starters,
          uncounted,
          intoClosures: intoClosures,
        )) {
          starters.add(e.key);
          changed = true;
        }
      }
    }
    return starters;
  }

  static bool _isAnnotation(ElementAnnotation annotation, String name) {
    final Element? element = annotation.element;
    return element is PropertyAccessorElement &&
        element.variable.name == name &&
        (element.library.uri.path.endsWith(_markerLibrary));
  }

  static bool _isMarker(ElementAnnotation annotation) =>
      _isAnnotation(annotation, 'startsPlayback');

  static bool _marked(Element element) =>
      element.metadata.annotations.any(_isMarker);

  static bool _annotated(Element element, String name) => element
      .metadata
      .annotations
      .any((ElementAnnotation a) => _isAnnotation(a, name));

  /// [callee] 的出声开关形参（带 `@playbackGate`）：自己的、或它覆写的声明上同名
  /// 形参带标记的都算。第三方方法的开关来自 [externalTargets]。
  static Set<String> _gateNames(ExecutableElement callee) {
    final ExecutableElement base = callee.baseElement;
    final Set<String> names = <String>{
      for (final FormalParameterElement f in base.formalParameters)
        if (_annotated(f, 'playbackGate') && f.name != null) f.name!,
    };
    final Element? owner = base.enclosingElement;
    final String? name = base.name;
    if (base is MethodElement && owner is InterfaceElement && name != null) {
      for (final InterfaceType t in owner.allSupertypes) {
        final MethodElement? overridden = t.element.getMethod(name);
        if (overridden == null) continue;
        for (final FormalParameterElement f in overridden.formalParameters) {
          if (_annotated(f, 'playbackGate') && f.name != null) {
            names.add(f.name!);
          }
        }
      }
      final String libraryUri = base.library.uri.toString();
      for (final (String lib, String cls, String m, String? flag)
          in externalTargets) {
        if (flag != null &&
            name == m &&
            owner.name == cls &&
            libraryUri.startsWith(lib)) {
          names.add(flag);
        }
      }
    }
    return names;
  }

  /// 这次调用的出声开关关着：[callee] 有开关形参，且实参（没传就是形参默认值）
  /// [_silent]。开关形参只认命名形参。
  static bool gatedOff(ExecutableElement callee, ArgumentList arguments) {
    final Set<String> gates = _gateNames(callee);
    if (gates.isEmpty) return false;
    for (final String gate in gates) {
      Expression? value;
      for (final Argument a in arguments.arguments) {
        if (a is NamedArgument && a.name.lexeme == gate) {
          value = a.argumentExpression;
        }
      }
      if (value != null) {
        if (_silent(value)) return true;
        continue;
      }
      final FormalParameterElement? formal = callee.baseElement.formalParameters
          .where((FormalParameterElement f) => f.name == gate)
          .firstOrNull;
      if (formal != null &&
          !formal.isRequired &&
          formal.computeConstantValue()?.toBoolValue() == false) {
        return true;
      }
    }
    return false;
  }

  /// 开关实参不会让停着的媒体出声：字面量 false；播放器当前的播放意图（带
  /// `@playIntentState` 的 bool 字段 / getter——原样传下去只是保持现状）；它们经
  /// `||`（两边都静）/ `&&`（一边静即可）的组合；final 局部变量按初始化表达式算。
  /// 别的组合（`!`、比较、调用……）一律不静。
  static bool _silent(Expression e) {
    final Expression x = e.unParenthesized;
    if (x is BooleanLiteral) return !x.value;
    if (x is BinaryExpression) {
      final String op = x.operator.lexeme;
      if (op == '||') return _silent(x.leftOperand) && _silent(x.rightOperand);
      if (op == '&&') return _silent(x.leftOperand) || _silent(x.rightOperand);
      return false;
    }
    final Element? element = switch (x) {
      SimpleIdentifier() => x.element,
      PrefixedIdentifier() => x.identifier.element,
      PropertyAccess() => x.propertyName.element,
      _ => null,
    };
    if (element is PropertyAccessorElement) {
      return _annotated(element, 'playIntentState') ||
          _annotated(element.variable, 'playIntentState');
    }
    if (element is LocalVariableElement &&
        element.isFinal &&
        x is SimpleIdentifier) {
      final FunctionBody? body = x.thisOrAncestorOfType<FunctionBody>();
      final _LocalInit finder = _LocalInit(element);
      body?.accept(finder);
      final Expression? init = finder.initializer;
      return init != null && _silent(init);
    }
    return false;
  }

  static bool _samePackage(Uri a, Uri b) =>
      a.isScheme('package') &&
      b.isScheme('package') &&
      a.pathSegments.first == b.pathSegments.first;

  /// [method] 自己或它覆写的某个声明带标记。
  static bool markedOrOverridesMarked(MethodElement method) {
    if (_marked(method)) return true;
    final Element? owner = method.enclosingElement;
    final String? name = method.name;
    if (owner is! InterfaceElement || name == null) return false;
    return owner.allSupertypes.any((InterfaceType t) {
      final MethodElement? overridden = t.element.getMethod(name);
      return overridden != null && _marked(overridden);
    });
  }

  /// 带标记的 [method] 覆写的、本身没带标记的声明（只看与它同一个包里的——别的包
  /// 的接口在这里标不了）。
  static List<MethodElement> unmarkedOverridden(MethodElement method) {
    final Element? owner = method.enclosingElement;
    final String? name = method.name;
    if (owner is! InterfaceElement || name == null) return <MethodElement>[];
    return <MethodElement>[
      for (final InterfaceType t in owner.allSupertypes)
        if (t.element.getMethod(name) case final MethodElement m
            when !_marked(m) && _samePackage(m.library.uri, method.library.uri))
          m,
    ];
  }

  /// [element] 是会出声的方法时返回它的 kind（`声明类.方法名`），否则 null。
  static String? kindOf(Element? element) {
    if (element is! MethodElement) return null;
    final MethodElement method = element.baseElement;
    final Element? owner = method.enclosingElement;
    final String? name = method.name;
    if (name == null) return null;
    if (owner is! InterfaceElement) {
      // 扩展上的方法：只认自己带标记。
      if (_marked(method) && owner != null) return '${owner.name}.$name';
      return null;
    }
    if (_marked(method)) return '${owner.name}.$name';
    // 覆写：被覆写的声明带标记就算，kind 记到带标记的那个声明上。
    for (final InterfaceType t in owner.allSupertypes) {
      final MethodElement? overridden = t.element.getMethod(name);
      if (overridden != null && _marked(overridden)) {
        return '${t.element.name}.$name';
      }
    }
    final String libraryUri = method.library.uri.toString();
    for (final (String lib, String cls, String m, String? _)
        in externalTargets) {
      if (name == m && owner.name == cls && libraryUri.startsWith(lib)) {
        return '$cls.$m';
      }
    }
    return null;
  }

  /// [node] 这个引用是出声调用点时返回它的 kind：解析到会出声的方法（[kindOf]），且
  /// 不是显式关掉出声的第三方调用（[externalTargets] 的静音开关传了字面量 false）。
  static String? siteKind(SimpleIdentifier node) {
    if (node.inDeclarationContext()) return null;
    final Element? element = node.element;
    final String? kind = kindOf(element);
    if (kind == null || element is! MethodElement) return kind;
    final AstNode? parent = node.parent;
    if (parent is! MethodInvocation || !identical(parent.methodName, node)) {
      return kind;
    }
    if (gatedOff(element, parent.argumentList)) return null;
    return kind;
  }
}

/// 找 final 局部变量 [variable] 的初始化表达式。
class _LocalInit extends RecursiveAstVisitor<void> {
  _LocalInit(this.variable);

  final LocalVariableElement variable;
  Expression? initializer;

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    if (identical(node.declaredFragment?.element, variable)) {
      initializer = node.initializer;
    }
    super.visitVariableDeclaration(node);
  }
}

/// 库里每个私有方法 / 顶层私有函数的函数体。
class _PrivateBodies extends RecursiveAstVisitor<void> {
  _PrivateBodies(this.bodies);

  final Map<Element, FunctionBody> bodies;

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    if (element != null && node.name.lexeme.startsWith('_')) {
      bodies[element.baseElement] = node.body;
    }
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    if (element != null &&
        node.parent is! FunctionDeclarationStatement &&
        node.name.lexeme.startsWith('_')) {
      bodies[element.baseElement] = node.functionExpression.body;
    }
    super.visitFunctionDeclaration(node);
  }
}

class _StartsSound extends RecursiveAstVisitor<void> {
  _StartsSound(
    this.privateStarters,
    this.uncounted, {
    required this.intoClosures,
  });

  final Set<Element> privateStarters;
  final bool Function(String kind) uncounted;
  final bool intoClosures;
  bool found = false;

  @override
  void visitFunctionExpression(FunctionExpression node) {
    if (intoClosures) super.visitFunctionExpression(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (found || node.inDeclarationContext()) return;
    final Element? element = node.element;
    if (!intoClosures && _isTearOff(node, element)) return;
    final String? kind = PlaybackPlaySitesRule.siteKind(node);
    if (kind != null && uncounted(kind)) {
      found = true;
      return;
    }
    if (element != null && privateStarters.contains(element.baseElement)) {
      // 私有 helper 的出声开关关着（`_open(play: false)`）：这次调用不出声。
      final AstNode? parent = node.parent;
      if (element is ExecutableElement &&
          parent is MethodInvocation &&
          identical(parent.methodName, node) &&
          PlaybackPlaySitesRule.gatedOff(element, parent.argumentList)) {
        return;
      }
      found = true;
    }
  }
}

/// [node] 引用了方法 / 函数却没有调用它（tear-off：把它当回调交出去）。
bool _isTearOff(SimpleIdentifier node, Element? element) {
  if (element is! MethodElement &&
      element is! TopLevelFunctionElement &&
      element is! LocalFunctionElement) {
    return false;
  }
  final AstNode? parent = node.parent;
  return !(parent is MethodInvocation && identical(parent.methodName, node));
}

/// 闭合性检查（见 [PlaybackPlaySitesRule] 文档）。
class _Closure extends RecursiveAstVisitor<void> {
  _Closure(
    this.privateStarters,
    this.anyPrivateStarters,
    this.uncounted,
    this.sites,
  );

  /// 经不计数的出声调用出声的私有方法 / 函数。
  final Set<Element> privateStarters;

  /// 经任何出声调用（计不计数都算）出声的私有方法 / 函数。
  final Set<Element> anyPrivateStarters;
  final bool Function(String kind) uncounted;
  final List<RuleSite> sites;

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final Element? element = node.declaredFragment?.element;
    final String name = node.name.lexeme;
    if (element is MethodElement &&
        PlaybackPlaySitesRule.markedOrOverridesMarked(element)) {
      for (final MethodElement m in PlaybackPlaySitesRule.unmarkedOverridden(
        element,
      )) {
        _report(
          node,
          '$name starts playback but overrides '
          '${m.enclosingElement?.name}.${m.name}, which is not marked '
          '@startsPlayback; calls through that type go uncounted.',
        );
      }
    } else {
      if (!name.startsWith('_') && _startsSound(node.body)) {
        _report(
          node,
          element is MethodElement
              ? '$name starts playback through an uncounted internal call but '
                    'is not marked @startsPlayback, so callers of it go '
                    'uncounted.'
              : '$name is a getter / setter that starts playback; accessors '
                    'cannot carry @startsPlayback, so make it a marked method.',
        );
      }
      if (element is MethodElement &&
          PlaybackPlaySitesRule.startsSound(
            node.body,
            anyPrivateStarters,
            PlaybackPlaySitesRule.always,
            intoClosures: false,
          )) {
        for (final MethodElement m in PlaybackPlaySitesRule.unmarkedOverridden(
          element,
        )) {
          // 只认抽象声明（端口 / 接口成员）：它的含义由实现给出，经它分派就是经实现
          // 出声。有方法体的父类方法（`State.initState` 这类框架钩子的本仓基类）含义
          // 由父类自己定，子类在覆写里出声是子类自己的调用点。
          if (!m.isAbstract) continue;
          _report(
            node,
            '$name starts playback and implements '
            '${m.enclosingElement?.name}.${m.name}, which is not marked '
            '@startsPlayback; calls through that type start playback '
            'uncounted. Mark the declaration.',
          );
        }
      }
    }
    super.visitMethodDeclaration(node);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    final String? name = node.name?.lexeme;
    if ((name == null || !name.startsWith('_')) && _startsSound(node)) {
      _report(
        node,
        'A constructor starts playback; constructors cannot carry '
        '@startsPlayback, so move it into a marked method.',
      );
    }
    super.visitConstructorDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final String name = node.name.lexeme;
    if (node.parent is CompilationUnit &&
        !name.startsWith('_') &&
        _startsSound(node.functionExpression.body)) {
      _report(
        node,
        '$name is a top-level function that starts playback; only methods '
        'carry @startsPlayback, so make it a marked method.',
      );
    }
    super.visitFunctionDeclaration(node);
  }

  bool _startsSound(AstNode body) =>
      PlaybackPlaySitesRule.startsSound(body, privateStarters, uncounted);

  void _report(AstNode node, String detail) => sites.add(
    RuleSite(node, PlaybackPlaySites.unmarkedStarter, detail, allowable: false),
  );
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.uncounted);

  final bool Function(String kind) uncounted;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    // 声明处（方法定义本身）不算调用点（[PlaybackPlaySitesRule.siteKind] 排除）。
    final String? kind = PlaybackPlaySitesRule.siteKind(node);
    if (kind == null || uncounted(kind)) return;
    sites.add(
      RuleSite(
        node,
        kind,
        'only the PlaybackHoldSet adapter and explicit user / remote play may '
        'start playback here.',
      ),
    );
  }
}
