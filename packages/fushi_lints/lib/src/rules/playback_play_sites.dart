import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import '../flow/value_flow.dart';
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
/// [externalTargets]（media_kit `open` 的 `play`）。开关实参的每个值来源（共用的
/// 局部值流 [LibraryValueFlow]：局部变量 / pattern 绑定 / 私有函数形参 / 条件与
/// switch 表达式……）都是 `false`（或没传、默认值是 false），或是**本库自己的**播放
/// 意图（本对象上带 `@playIntentState` 的 bool 字段 / getter；`||` 两边都是、`&&`
/// 一边是）时，这次调用不出声：不计数，也不让外层方法变成出声方法。`true`、取反、
/// 比较、调用、别的对象的状态等一律照常计数——保持现状只认「把自己当前的播放意图原样
/// 传下去」。
///
/// **播放意图要核实**（[PlaybackPlaySites.intentState]，不吃豁免）：开关豁免建在
/// `@playIntentState` 上，所以规则核实被标的状态确实只在「在播或正要播」时为真，而不是
/// 信注解。不变式：**被标状态的每次写入，要么写入的值本身不会凭空变真，要么写在一次
/// 确定出声之后**——
/// - 值的每个来源是：`false`；本对象的播放意图；所在函数自己的出声开关形参（为真时
///   这次调用本身就是出声调用点）；播放器自己报的状态（接收者链的根是会出声的类型——
///   带 `@startsPlayback` 方法的类或 [externalTargets] 的类——上的属性、它的事件流
///   发出的元素及其 pattern 字段）；它们经 `||`（两边）/ `&&`（一边）的组合；
/// - 或者写入点在确定出声之后：在「开关形参为真」的分支里（`if (play) …`、
///   `play && …`），或同一函数里前面某条语句确定出声（调到会出声的方法，开关实参是
///   字面量 true 或不带开关）。
/// 被标的 getter 的每个返回表达式按同样的「值」判据核实；标在 bool 字段 / getter 以外
/// 的地方、或由构造函数实参初始化（值来自别的库，核实不了）也报。
///
/// **边界**：播放器报的状态只核实「是播放器报的」，不核实读的是它的哪个属性
/// （`backend.events` 里任一事件的 bool 字段都算报告）；开关依赖只认包住写入点的
/// `if` / 条件表达式 / `&&`，`if (!play) return;` 这类提前返回后的写入要写进分支里。
/// 出声经闭包字段 / 回调注入（`onReady: () => _player.play()` 交给别的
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
    final List<CompilationUnit> units = <CompilationUnit>[
      for (final RuleContextUnit u in context.allUnits) u.unit,
    ];
    final _Gates gates = _Gates(
      LibraryValueFlow.of(units),
      unit.declaredFragment?.element,
    );
    final _Collector collector = _Collector(gates, uncounted);
    unit.accept(collector);
    final Set<Element> privateStarters = _privateStarters(
      gates,
      units,
      uncounted,
    );
    final Set<Element> anyPrivateStarters = _privateStarters(
      gates,
      units,
      always,
      intoClosures: false,
    );
    unit.accept(
      _Closure(
        gates,
        privateStarters,
        anyPrivateStarters,
        uncounted,
        collector.sites,
      ),
    );
    unit.accept(_IntentCheck(gates, unit, collector.sites));
    return collector.sites;
  }

  /// 「计不计数都算」的谓词（接口分派那条闭合性用）。
  static bool always(String kind) => true;

  /// [body] 里有出声调用：解析到会出声的方法且 [uncounted]，或调到
  /// [privateStarters] 里的私有方法 / 函数。[intoClosures] 为 false 时不看嵌套闭包
  /// 与方法 / 函数的 tear-off（都是交给别人稍后调的回调，调用这个方法本身不执行它；
  /// getter 读一次就是调一次，照算）。
  static bool startsSound(
    _Gates gates,
    AstNode body,
    Set<Element> privateStarters,
    bool Function(String kind) uncounted, {
    bool intoClosures = true,
  }) {
    final _StartsSound probe = _StartsSound(
      gates,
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
    _Gates gates,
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
          gates,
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

  static bool annotated(Element element, String name) => element
      .metadata
      .annotations
      .any((ElementAnnotation a) => _isAnnotation(a, name));

  /// [callee] 的出声开关形参（带 `@playbackGate`）：自己的、或它覆写的声明上同名
  /// 形参带标记的都算。第三方方法的开关来自 [externalTargets]。
  static Set<String> gateNames(ExecutableElement callee) {
    final ExecutableElement base = callee.baseElement;
    final Set<String> names = <String>{
      for (final FormalParameterElement f in base.formalParameters)
        if (annotated(f, 'playbackGate') && f.name != null) f.name!,
    };
    final Element? owner = base.enclosingElement;
    final String? name = base.name;
    if (base is MethodElement && owner is InterfaceElement && name != null) {
      for (final InterfaceType t in owner.allSupertypes) {
        final MethodElement? overridden = t.element.getMethod(name);
        if (overridden == null) continue;
        for (final FormalParameterElement f in overridden.formalParameters) {
          if (annotated(f, 'playbackGate') && f.name != null) {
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
    this.gates,
    this.privateStarters,
    this.uncounted, {
    required this.intoClosures,
  });

  final _Gates gates;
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
    final String? kind = gates.siteKind(node);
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
          gates.gatedOff(element, parent.argumentList)) {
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
    this.gates,
    this.privateStarters,
    this.anyPrivateStarters,
    this.uncounted,
    this.sites,
  );

  final _Gates gates;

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
            gates,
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

  bool _startsSound(AstNode body) => PlaybackPlaySitesRule.startsSound(
    gates,
    body,
    privateStarters,
    uncounted,
  );

  void _report(AstNode node, String detail) => sites.add(
    RuleSite(node, PlaybackPlaySites.unmarkedStarter, detail, allowable: false),
  );
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.gates, this.uncounted);

  final _Gates gates;
  final bool Function(String kind) uncounted;
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    // 声明处（方法定义本身）不算调用点（[_Gates.siteKind] 排除）。
    final String? kind = gates.siteKind(node);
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

/// 一个库里判「出声开关关着」「播放意图可信」要用的上下文：共用的值流
/// （[LibraryValueFlow]）与被分析的库。
class _Gates {
  _Gates(this.flow, this.library);

  final LibraryValueFlow flow;
  final LibraryElement? library;

  /// [node] 这个引用是出声调用点时返回它的 kind：解析到会出声的方法
  /// （[PlaybackPlaySitesRule.kindOf]），且出声开关没关（[gatedOff]）。
  String? siteKind(SimpleIdentifier node) {
    if (node.inDeclarationContext()) return null;
    final Element? element = node.element;
    final String? kind = PlaybackPlaySitesRule.kindOf(element);
    if (kind == null || element is! MethodElement) return kind;
    final AstNode? parent = node.parent;
    if (parent is! MethodInvocation || !identical(parent.methodName, node)) {
      return kind;
    }
    if (gatedOff(element, parent.argumentList)) return null;
    return kind;
  }

  /// 这次调用的出声开关关着：[callee] 有开关形参，且实参（没传就是形参默认值）
  /// [silent]。开关形参只认命名形参。
  bool gatedOff(ExecutableElement callee, ArgumentList arguments) {
    final Set<String> gates = PlaybackPlaySitesRule.gateNames(callee);
    if (gates.isEmpty) return false;
    for (final String gate in gates) {
      final Expression? value = _named(arguments, gate);
      if (value != null) {
        if (silent(value)) return true;
        continue;
      }
      final FormalParameterElement? formal = _formal(callee, gate);
      if (formal != null &&
          !formal.isRequired &&
          formal.computeConstantValue()?.toBoolValue() == false) {
        return true;
      }
    }
    return false;
  }

  /// 这次调用确定出声：解析到会出声的方法，且每个出声开关的实参是字面量 true（或
  /// 没传、默认值是 true）。
  bool certainStart(SimpleIdentifier node) {
    if (siteKind(node) == null) return false;
    final Element? element = node.element;
    final AstNode? parent = node.parent;
    if (element is! ExecutableElement ||
        parent is! MethodInvocation ||
        !identical(parent.methodName, node)) {
      return false;
    }
    for (final String gate in PlaybackPlaySitesRule.gateNames(element)) {
      final Expression? value = _named(parent.argumentList, gate);
      if (value != null) {
        final Expression v = unwrapValue(value);
        if (v is! BooleanLiteral || !v.value) return false;
        continue;
      }
      final FormalParameterElement? formal = _formal(element, gate);
      if (formal == null ||
          formal.isRequired ||
          formal.computeConstantValue()?.toBoolValue() != true) {
        return false;
      }
    }
    return true;
  }

  static Expression? _named(ArgumentList arguments, String name) {
    Expression? value;
    for (final Argument a in arguments.arguments) {
      if (a is NamedArgument && a.name.lexeme == name) {
        value = a.argumentExpression;
      }
    }
    return value;
  }

  static FormalParameterElement? _formal(
    ExecutableElement callee,
    String name,
  ) => callee.baseElement.formalParameters
      .where((FormalParameterElement f) => f.name == name)
      .firstOrNull;

  /// 开关实参不会让停着的媒体出声：每个值来源都是字面量 false、本库自己的播放意图
  /// （[ownIntentRead]），或它们经 `||`（两边）/ `&&`（一边）的组合。
  bool silent(Expression e) {
    final List<FlowSource> sources = flow.sources(e);
    return sources.isNotEmpty && sources.every(_silentLeaf);
  }

  bool _silentLeaf(FlowSource s) {
    if (s.origin is! ExpressionOrigin) return false;
    final Expression x = s.at;
    if (x is BooleanLiteral) return !x.value;
    return combine(x, silent) ?? ownIntentRead(x);
  }

  /// [x] 是 `a || b`（两边都满足 [test]）或 `a && b`（一边满足）时返回结果，别的
  /// 表达式返回 null。
  static bool? combine(Expression x, bool Function(Expression) test) {
    if (x is! BinaryExpression) return null;
    return switch (x.operator.type) {
      TokenType.BAR_BAR => test(x.leftOperand) && test(x.rightOperand),
      TokenType.AMPERSAND_AMPERSAND =>
        test(x.leftOperand) || test(x.rightOperand),
      _ => null,
    };
  }

  /// [x] 读的是**本库、本对象**（隐式 / `this` / 静态）上带 `@playIntentState` 的
  /// 状态。别的对象 / 别的库的播放意图不是「自己保持现状」。
  bool ownIntentRead(Expression x) {
    if (selfReceiverOrNull(x) != null) return false;
    final Element? element = switch (x) {
      SimpleIdentifier() => x.element,
      PrefixedIdentifier() => x.identifier.element,
      PropertyAccess() => x.propertyName.element,
      _ => null,
    };
    return element is PropertyAccessorElement &&
        isIntent(element) &&
        library != null &&
        element.library.uri == library!.uri;
  }

  /// [accessor] 或它的变量带 `@playIntentState`。
  static bool isIntent(PropertyAccessorElement accessor) =>
      PlaybackPlaySitesRule.annotated(accessor, 'playIntentState') ||
      PlaybackPlaySitesRule.annotated(accessor.variable, 'playIntentState');

  /// [variable] 是被标成播放意图的字段 / 顶层变量。
  static bool isIntentVariable(PropertyInducingElement variable) =>
      PlaybackPlaySitesRule.annotated(variable, 'playIntentState') ||
      (variable.getter != null &&
          PlaybackPlaySitesRule.annotated(variable.getter!, 'playIntentState'));

  /// 值出处 [origin] 是播放器自己报的状态（见 [reportedRead]）。
  bool reportedOrigin(FlowOrigin origin, Set<AstNode> visiting) {
    switch (origin) {
      case StreamElementOrigin(:final Expression stream):
        return reportedRead(stream, visiting);
      case PatternFieldOrigin(
        :final Expression? object,
        :final FlowOrigin? objectOrigin,
      ):
        if (object != null) {
          return playerTyped(object.staticType) || reported(object, visiting);
        }
        return objectOrigin != null && reportedOrigin(objectOrigin, visiting);
      case ExpressionOrigin(:final Expression expression):
        return reportedRead(expression, visiting);
      default:
        return false;
    }
  }

  /// [e] 的每个值来源都是播放器自己报的状态。
  bool reported(Expression e, Set<AstNode> visiting) {
    final List<FlowSource> sources = flow.sources(e);
    return sources.isNotEmpty &&
        sources.every((FlowSource s) => reportedOrigin(s.origin, visiting));
  }

  /// [x] 是属性读，接收者是会出声的类型（[playerTyped]），或本身是播放器报的值
  /// （事件流的元素、播放器上的属性）——`_player.stream.playing`、
  /// `backend.events` 发出的事件上的字段。
  bool reportedRead(Expression x, Set<AstNode> visiting) {
    final Expression read = unwrapValue(x);
    final Expression? receiver = selfReceiverOrNull(read);
    if (receiver == null || !visiting.add(read)) return false;
    return playerTyped(receiver.staticType) || reported(receiver, visiting);
  }

  /// [type] 是会出声的类型：它或它的父类型声明了带 `@startsPlayback` 的方法，或是
  /// [PlaybackPlaySitesRule.externalTargets] 里的第三方播放器类。
  static bool playerTyped(DartType? type) {
    if (type is! InterfaceType) return false;
    final List<InterfaceElement> classes = <InterfaceElement>[
      type.element,
      for (final InterfaceType t in type.element.allSupertypes) t.element,
    ];
    for (final InterfaceElement c in classes) {
      if (c.methods.any(PlaybackPlaySitesRule._marked)) return true;
      final String uri = c.library.uri.toString();
      for (final (String lib, String cls, String _, String? _)
          in PlaybackPlaySitesRule.externalTargets) {
        if (c.name == cls && uri.startsWith(lib)) return true;
      }
    }
    return false;
  }
}

/// 播放意图的核实（见 [PlaybackPlaySitesRule] 文档「播放意图要核实」）。
class _IntentCheck extends RecursiveAstVisitor<void> {
  _IntentCheck(this.gates, this.unit, this.sites) {
    for (final MapEntry<PropertyInducingElement, List<FlowWrite>> e
        in gates.flow.writes.entries) {
      if (!_Gates.isIntentVariable(e.key)) continue;
      for (final FlowWrite w in e.value) {
        if (!identical(w.site.root, unit)) continue;
        if (!_writeSafe(w)) {
          _report(
            w.site,
            '${e.key.name} is marked @playIntentState but is written with a '
            'value that can be true while nothing plays (not false, not this '
            "player's own play intent, not the enclosing call's own "
            '@playbackGate, not a state the player reported) outside a '
            'certain sound start. Gate arguments read from it would '
            'start sound uncounted.',
          );
        }
      }
    }
  }

  final _Gates gates;
  final CompilationUnit unit;
  final List<RuleSite> sites;

  @override
  void visitVariableDeclarationList(VariableDeclarationList node) {
    for (final VariableDeclaration v in node.variables) {
      final Element? element = v.declaredFragment?.element;
      if (element is PropertyInducingElement &&
          _Gates.isIntentVariable(element) &&
          !element.type.isDartCoreBool) {
        _report(v, '@playIntentState only goes on bool state.');
      }
    }
    super.visitVariableDeclarationList(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final ExecutableElement? element = node.declaredFragment?.element;
    if (element != null &&
        PlaybackPlaySitesRule.annotated(element, 'playIntentState')) {
      if (!node.isGetter || !element.returnType.isDartCoreBool) {
        _report(node, '@playIntentState only goes on bool fields / getters.');
      } else {
        final List<Expression> returns =
            gates.flow.returns[element.baseElement] ?? const <Expression>[];
        if (returns.isEmpty ||
            !returns.every(
              (Expression r) => _valueSafe(r, const <Element>{}),
            )) {
          _report(
            node,
            '${node.name.lexeme} is marked @playIntentState but returns a '
            'value that can be true while nothing plays; compose it only '
            "from false, this player's own play intent and states the player "
            'reported (|| both sides, && one side).',
          );
        }
      }
    }
    super.visitMethodDeclaration(node);
  }

  bool _writeSafe(FlowWrite w) {
    final Set<Element> gateParams = _gateParams(w.site);
    if (_underStart(w.site, gateParams)) return true;
    final FlowOrigin value = w.value;
    switch (w.operator) {
      case TokenType.EQ:
      case TokenType.BAR_EQ:
        return switch (value) {
          ExpressionOrigin(:final Expression expression) => _valueSafe(
            expression,
            gateParams,
          ),
          ParameterOrigin() => false,
          _ => gates.reportedOrigin(value, <AstNode>{}),
        };
      case TokenType.AMPERSAND_EQ:
        // `x &= v` 只会让它变假（或不变）。
        return true;
      default:
        return false;
    }
  }

  /// [e] 的每个值来源都不会凭空变真：false、本对象的播放意图、[gateParams] 里的出声
  /// 开关形参、播放器报的状态，及它们经 `||` / `&&` 的组合。
  bool _valueSafe(Expression e, Set<Element> gateParams) {
    final List<FlowSource> sources = gates.flow.sources(
      e,
      keep: gateParams.contains,
    );
    return sources.isNotEmpty &&
        sources.every((FlowSource s) {
          if (s.origin is! ExpressionOrigin) {
            return gates.reportedOrigin(s.origin, <AstNode>{});
          }
          final Expression x = s.at;
          if (x is BooleanLiteral) return !x.value;
          final bool? combined = _Gates.combine(
            x,
            (Expression y) => _valueSafe(y, gateParams),
          );
          if (combined != null) return combined;
          if (x is SimpleIdentifier &&
              gateParams.contains(x.element?.baseElement)) {
            return true;
          }
          return gates.ownIntentRead(x) || gates.reportedRead(x, <AstNode>{});
        });
  }

  /// 写入点所在函数 / 方法（含它覆写的声明）的出声开关形参。
  static Set<Element> _gateParams(AstNode site) {
    for (AstNode? n = site; n != null; n = n.parent) {
      final ExecutableElement? element = switch (n) {
        MethodDeclaration() => n.declaredFragment?.element,
        FunctionDeclaration() => n.declaredFragment?.element,
        ConstructorDeclaration() => n.declaredFragment?.element,
        _ => null,
      };
      if (element == null) continue;
      final Set<String> names = PlaybackPlaySitesRule.gateNames(element);
      return <Element>{
        for (final FormalParameterElement f in element.formalParameters)
          if (names.contains(f.name)) f.baseElement,
      };
    }
    return const <Element>{};
  }

  /// 写入点在一次确定出声之后：包住它的 `if` / 条件表达式 / `&&` 要求出声开关为真，
  /// 或同一函数体里它前面的某条语句确定出声（[_Gates.certainStart]）。不跨闭包。
  bool _underStart(AstNode site, Set<Element> gateParams) {
    AstNode node = site;
    for (AstNode? parent = node.parent; parent != null; parent = node.parent) {
      if (parent is FunctionBody) return false;
      if (parent is IfStatement &&
          identical(parent.thenStatement, node) &&
          _requiresGate(parent.expression, gateParams)) {
        return true;
      }
      if (parent is ConditionalExpression &&
          identical(parent.thenExpression, node) &&
          _requiresGate(parent.condition, gateParams)) {
        return true;
      }
      if (parent is BinaryExpression &&
          parent.operator.type == TokenType.AMPERSAND_AMPERSAND &&
          identical(parent.rightOperand, node) &&
          _requiresGate(parent.leftOperand, gateParams)) {
        return true;
      }
      if (parent is Block && node is Statement) {
        for (final Statement before in parent.statements) {
          if (identical(before, node)) break;
          final _CertainStart probe = _CertainStart(gates);
          before.accept(probe);
          if (probe.found) return true;
        }
      }
      node = parent;
    }
    return false;
  }

  static bool _requiresGate(Expression condition, Set<Element> gateParams) {
    final Expression x = unwrapValue(condition);
    if (x is SimpleIdentifier) {
      return gateParams.contains(x.element?.baseElement);
    }
    if (x is BinaryExpression &&
        x.operator.type == TokenType.AMPERSAND_AMPERSAND) {
      return _requiresGate(x.leftOperand, gateParams) ||
          _requiresGate(x.rightOperand, gateParams);
    }
    return false;
  }

  void _report(AstNode node, String detail) => sites.add(
    RuleSite(node, PlaybackPlaySites.intentState, detail, allowable: false),
  );
}

/// 一段代码里（不进闭包）有确定出声的调用（[_Gates.certainStart]）。
class _CertainStart extends RecursiveAstVisitor<void> {
  _CertainStart(this.gates);

  final _Gates gates;
  bool found = false;

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (!found && gates.certainStart(node)) found = true;
  }
}
