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
/// 「会出声的方法」这个集合是闭合的——控制器实现文件里不计数的内部出声，只能经
/// 带 `@startsPlayback` 的非私有方法暴露出去，带标记的方法覆写的声明也带标记。
///
/// 「会出声的方法」不是名单：播放控制器在声明上标 `@startsPlayback`
/// （`fushi/lib/src/media/playback/starts_playback.dart`），规则按解析出的方法认
/// 这个标记（方法本身或它覆写的声明带标记都算）；第三方播放器（media_kit 的
/// `Player.play` / `playOrPause`）在 [externalTargets] 里按类型登记。调用、tear-off、
/// `?.`、别名导入都算；同名但别的类的 `play`（试听器）不算。kind 是
/// `声明类.方法名`。
///
/// 闭合性（[PlaybackPlaySites.unmarkedStarter]，不吃豁免）：
/// - 某个位置的出声调用不计数（控制器实现文件里的内部互调）时，包住它的非私有方法
///   ——直接调，或经本库的私有方法 / 函数一层层调到——必须带标记，否则外面调这个
///   包装方法（`replaceStreamSources(play: true)` 之类）就是没人数的出声入口；
/// - 带标记的方法覆写的声明（接口 / 父类）也必须带标记，否则经那个类型调用就漏数；
/// - 标记只能挂在方法上：非私有的 getter / setter / 构造函数 / 顶层函数出声一律报
///   （改成带标记的方法）。
///
/// **边界**：出声经闭包字段 / 回调注入（`onReady: () => _player.play()` 交给别的
/// 对象稍后调）规则看不到调用链；这类由各控制器的行为测试守。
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

  /// 第三方播放器里会出声的方法：(库 URI 前缀, 类名, 方法名)。
  static const List<(String, String, String)> externalTargets =
      <(String, String, String)>[
        ('package:media_kit/', 'Player', 'play'),
        ('package:media_kit/', 'Player', 'playOrPause'),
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
    final Set<Element> privateStarters = _privateStarters(<CompilationUnit>[
      for (final RuleContextUnit u in context.allUnits) u.unit,
    ], uncounted);
    unit.accept(_Closure(privateStarters, uncounted, collector.sites));
    return collector.sites;
  }

  /// [body] 里（不进嵌套闭包以外的声明）有出声调用：解析到会出声的方法且在这里
  /// 不计数，或调到 [privateStarters] 里的私有方法 / 函数。
  static bool startsSound(
    AstNode body,
    Set<Element> privateStarters,
    bool Function(String kind) uncounted,
  ) {
    final _StartsSound probe = _StartsSound(privateStarters, uncounted);
    body.accept(probe);
    return probe.found;
  }

  /// 库里经不计数的出声调用（直接或经别的私有方法）让媒体出声的私有方法 / 函数
  /// （不动点）。
  static Set<Element> _privateStarters(
    List<CompilationUnit> units,
    bool Function(String kind) uncounted,
  ) {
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
        if (startsSound(e.value, starters, uncounted)) {
          starters.add(e.key);
          changed = true;
        }
      }
    }
    return starters;
  }

  static bool _isMarker(ElementAnnotation annotation) {
    final Element? element = annotation.element;
    return element is PropertyAccessorElement &&
        element.variable.name == 'startsPlayback' &&
        (element.library.uri.path.endsWith(_markerLibrary));
  }

  static bool _marked(Element element) =>
      element.metadata.annotations.any(_isMarker);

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
    for (final (String lib, String cls, String m) in externalTargets) {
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
  _StartsSound(this.privateStarters, this.uncounted);

  final Set<Element> privateStarters;
  final bool Function(String kind) uncounted;
  bool found = false;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (found || node.inDeclarationContext()) return;
    final Element? element = node.element;
    final String? kind = PlaybackPlaySitesRule.kindOf(element);
    if (kind != null && uncounted(kind)) {
      found = true;
      return;
    }
    if (element != null && privateStarters.contains(element.baseElement)) {
      found = true;
    }
  }
}

/// 闭合性检查（见 [PlaybackPlaySitesRule] 文档）。
class _Closure extends RecursiveAstVisitor<void> {
  _Closure(this.privateStarters, this.uncounted, this.sites);

  final Set<Element> privateStarters;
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
    } else if (!name.startsWith('_') && _startsSound(node.body)) {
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
    // 声明处（方法定义本身）不算调用点。
    if (node.inDeclarationContext()) return;
    final String? kind = PlaybackPlaySitesRule.kindOf(node.element);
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
