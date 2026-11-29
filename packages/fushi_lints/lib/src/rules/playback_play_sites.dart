import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import '../ledger/playback_play_sites.dart';
import '../ratchet.dart';

/// 持有 `PlaybackHoldSet` 的页面 / 宿主文件里，「让媒体出声」的调用点是登记清单
/// （架构重构 H6）。
///
/// 原先每个会暂停播放的功能各记一个「是不是我停的」布尔量、事后自己调 play 续播；
/// 新来源漏改一处就是「自己播起来」或「永远停住」（BUG-072、2544、4131、4198、
/// 4907/4908）。现在续播只在 `PlaybackHoldSet.release` 里判一次；再写一处「事后替
/// 用户播起来」——不管记账的变量叫什么——都会多一个调用点，于是红。
///
/// 按引用解析出的**方法**判定（声明它的类 + 所在库），调用、tear-off、`?.`、别名
/// 导入都算；同名但别的类的 `play`（`Player.play`、试听器）不算。
class PlaybackPlaySitesRule extends RatchetedRule {
  PlaybackPlaySitesRule()
    : super(PlaybackPlaySites.ledger, description: '让媒体出声的调用点是登记清单');

  static const String ruleName = PlaybackPlaySites.ruleName;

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

  /// (声明所在库的路径后缀, 类名, 方法名) → kind。
  static const List<(String, String, String, String)> targets =
      <(String, String, String, String)>[
        (
          '/src/media/audiobook/audiobook_controller.dart',
          'AudiobookPlayerController',
          'play',
          PlaybackPlaySites.audiobookPlay,
        ),
        (
          '/src/media/music/music_player_engine.dart',
          'MusicPlayerEngine',
          'play',
          PlaybackPlaySites.musicPlay,
        ),
        (
          '/src/media/video/video_player_controller.dart',
          'VideoPlayerController',
          'play',
          PlaybackPlaySites.videoPlay,
        ),
        (
          '/src/media/video/video_player_controller.dart',
          'VideoPlayerController',
          'resumePlayback',
          PlaybackPlaySites.videoResume,
        ),
        (
          '/src/pages/implementations/web_video_fushi_page.dart',
          '_WebVideoFushiPageState',
          '_play',
          PlaybackPlaySites.webPagePlay,
        ),
      ];

  @override
  LintCode get violationCode => code;

  @override
  LintCode get staleCode => stale;

  @override
  List<RuleSite> collect(CompilationUnit unit, RuleContext context) {
    final _Collector collector = _Collector();
    unit.accept(collector);
    return collector.sites;
  }

  /// [element] 是登记的出声方法之一时返回它的 kind（泛型替换后的成员经
  /// `baseElement` 归一到声明）。
  static String? kindOf(Element? element) {
    if (element is! MethodElement) return null;
    final MethodElement method = element.baseElement;
    final Element? owner = method.enclosingElement;
    if (owner is! InterfaceElement) return null;
    final String libraryPath = method.library.uri.path;
    for (final (String lib, String cls, String name, String kind) in targets) {
      if (method.name == name &&
          owner.name == cls &&
          libraryPath.endsWith(lib)) {
        return kind;
      }
    }
    return null;
  }
}

class _Collector extends RecursiveAstVisitor<void> {
  final List<RuleSite> sites = <RuleSite>[];

  @override
  void visitComment(Comment node) {}

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    // 声明处（方法定义本身）不算调用点。
    if (node.inDeclarationContext()) return;
    final String? kind = PlaybackPlaySitesRule.kindOf(node.element);
    if (kind == null) return;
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
