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
/// 「会出声的方法」不是名单：播放控制器在声明上标 `@startsPlayback`
/// （`fushi/lib/src/media/playback/starts_playback.dart`），规则按解析出的方法认
/// 这个标记（方法本身或它覆写的声明带标记都算）；第三方播放器（media_kit 的
/// `Player.play` / `playOrPause`）在 [externalTargets] 里按类型登记。调用、tear-off、
/// `?.`、别名导入都算；同名但别的类的 `play`（试听器）不算。kind 是
/// `声明类.方法名`。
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
    final _Collector collector = _Collector(
      (String kind) => path != null && ledger.isUncounted(path, kind),
    );
    unit.accept(collector);
    return collector.sites;
  }

  static bool _isMarker(ElementAnnotation annotation) {
    final Element? element = annotation.element;
    return element is PropertyAccessorElement &&
        element.variable.name == 'startsPlayback' &&
        (element.library.uri.path.endsWith(_markerLibrary));
  }

  static bool _marked(Element element) =>
      element.metadata.annotations.any(_isMarker);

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
