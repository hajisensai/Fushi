import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show buildSpreadPageHtml;
import 'package:fushi/src/reader/reader_bridge_capability.dart';
import 'package:fushi/src/reader/reader_js_event.dart';
import 'package:analyzer/dart/ast/ast.dart';

import '../../helpers/source_guard.dart';
import '../../pages/reader_fushi_page_source_corpus.dart';
import '../../helpers/dart_decl_ast.dart';

/// BUG-3798：有声书跨章守卫 `_chapterTransition` 只能由「这次导航的结局」释放——
/// 落地回执（`_onRestoreComplete` → `notifySectionRestoreCompleted`）或明确的
/// 中止 / 取消信号（位置机的 `RestoreFailed` → `_unwindNavigation` → `abortChapterTransition`、
/// `cancelChapterTransition`）。本文件钉住此前三条**结局不发信号**的路径：
///
/// 1. `_navigateToChapter` 被拒（页面卸载 / 书或 WebView 未就绪 / 越界 / 被动导航
///    的目标经图片合并重定向后落在目录页）时**静默 return**：没有 `_beginNavigation`
///    → 没有回执、没有中止收尾、连 content-ready 兜底计时都没武装。持守卫的
///    `_handleCueCrossChapter` 却照常 await 完就走，守卫永久卡 true。
/// 2. WebView 主框架 `onReceivedError`：手写四行只解开导航态，不解守卫，要白等 8s
///    兜底计时器；且不核对出错的是不是当前导航那份文档——被新导航顶掉的旧加载报
///    abort 会把正在飞的导航错杀。
/// 3. `_reloadWithCurrentSettings` 装载失败：已递增代际（上一代回执此后判旧丢弃），
///    又不走统一中止收尾，守卫同样只能等 8s 兜底。
///
/// 不采用「reader 当前章 == cue 所属章就放守卫」的自愈判据（第三方 PR #2544）：
/// `_beginNavigation` 在导航一开始就同步写 `_currentChapter = chapter`，这个等式在
/// 回执到来前就成立，会把在飞导航的守卫提前放掉。
void main() {
  final DartSource reader = DartSource.files(readerFushiPageFiles());

  group('① 被拒的导航必须让持守卫的调用方知道', () {
    final FunctionBody nav = reader.body('_navigateToChapter');
    final Expression begin = callsNamed(nav, '_beginNavigation').single;

    test('_beginNavigation 之前的每个 return 都报「未开始」', () {
      final List<String> returns = <String>[
        for (final ReturnStatement s in nodesOf<ReturnStatement>(nav))
          if (s.offset < begin.offset) s.toSource(),
      ];
      expect(returns, isNotEmpty, reason: '拒绝分支必须存在（越界 / 未就绪 / 目录页）');
      expect(
        returns.every((String r) => r == 'return false;'),
        isTrue,
        reason: '被拒时没有回执也没有中止收尾，必须以 false 告知调用方：$returns',
      );
      expect(
        nodesOf<IfStatement>(nav).any(
          (IfStatement s) =>
              s.end <= begin.offset &&
              sameCode(
                s.expression.toSource(),
                '!manual && _session.book!.isChapterNav(index)',
              ),
        ),
        isTrue,
        reason: '被动导航落目录页的拒绝在重定向之后判定——正是调用方事先挡不住的那条',
      );
    });

    test('开始之后报「已开始」（结局由导航自己通知控制器）', () {
      final String rest = statementsAfter(
        begin.thisOrAncestorOfType<Statement>()!,
      ).map(reader.code).join('\n');
      expect(containsCodeLine(rest, 'return true;'), isTrue);
      expect(
        callsNamed(nav, '_beginNavigation'),
        hasLength(1),
        reason: '排版引擎与 WebView 必须共用拒绝和重定向判定',
      );
      expect(
        containsCodeLine(rest, 'final int generation = _navigateGeneration;'),
        isTrue,
      );
      expect(
        containsCodeLine(
          rest,
          '_acceptRestoreComplete(reportedGeneration: generation);',
        ),
        isTrue,
        reason: '异步完成只回报发起时的导航代次',
      );
      expect(
        containsCodeLine(
          rest,
          '_abandonNavigation(RestoreAbandonCause.documentLoadFailed);',
        ),
        isTrue,
        reason: '装载抛错仍经统一中止收尾（BUG-2529）',
      );
    });

    test('_handleCueCrossChapter 在导航被拒时当场释放守卫', () {
      final IfStatement branch =
          nodesOf<IfStatement>(
            reader.body('_handleCueCrossChapter'),
          ).singleWhere(
            (IfStatement s) => sameCode(
              s.expression.toSource(),
              '!await _navigateToChapter(newSection, charOffset: studyOffset)',
            ),
          );
      expect(
        callsNamed(branch.thenStatement, 'cancelChapterTransition').isNotEmpty,
        isTrue,
        reason: '守卫是这次请求竖的，请求被拒 = 已取消，不放就永久卡 true',
      );
    });

    test('_navigateToChapterAndWait 不去等别人的 restore completer', () {
      final String body = reader.bodyCode('_navigateToChapterAndWait');
      final int started = body.indexOf('if (!started) return false;');
      final int wait = body.indexOf('await settled');
      expect(started, isNonNegative);
      expect(wait, greaterThan(started), reason: '被拒必须在等待 completer 之前返回');
      expect(
        body,
        isNot(contains('_restoreCompleter')),
        reason: '只等导航开始时交出的那一代；事后去取，恢复先落定就取到空、换代就取到别人的',
      );
    });
  });

  group('② / ③ 导航失败一律走统一中止收尾', () {
    test('onReceivedError：只认当前导航文档，失败走统一失败收尾', () {
      final String handler = reader.code(
        namedArgumentIn(reader.body('_buildWebView'), 'onReceivedError'),
      );
      final int correlate = handler.indexOf(
        '_isCurrentChapterDocumentUrl(request.url.toString())',
      );
      final int fail = handler.indexOf(
        '_abandonNavigation(RestoreAbandonCause.documentLoadFailed);',
      );
      expect(correlate, isNonNegative, reason: '被顶掉的旧加载报错不是当前导航的结局');
      expect(fail, greaterThan(correlate));
      expect(
        handler.contains('_restoreInFlight = false;'),
        isFalse,
        reason: '手写收尾会绕过跨章守卫解除，必须收敛到位置机的失败收尾',
      );
    });

    test('_reloadWithCurrentSettings 装载失败走统一失败收尾', () {
      final FunctionBody body = reader.body('_reloadWithCurrentSettings');
      final Statement load = singleStatement(
        body,
        'await _loadChapterDirectly(_currentChapter);',
      );
      final TryStatement guarded = load.thisOrAncestorOfType<TryStatement>()!;
      final String afterLoad = guarded.catchClauses.map(reader.code).join('\n');
      expect(reader.code(body), isNot(contains('_restoreInFlight = false;')));
      expect(
        containsCodeLine(
          afterLoad,
          '_abandonNavigation(RestoreAbandonCause.documentLoadFailed);',
        ),
        isTrue,
      );
    });
  });
  group('④ spread 就绪回报带代际，旧文档晚到的就绪不算当前导航完成', () {
    test('spread 文档把装载时的导航代际随 spreadReady 回报（位置参数 + 信封）', () {
      final String html = buildSpreadPageHtml(
        documentId: 9,
        navigationGeneration: 42,
        leftUrl: 'l.png',
        rightUrl: 'r.png',
        swipeDistThreshold: 44,
        swipeFastDistThreshold: 22,
        swipeFastVelocity: 300,
      );
      expect(html, contains("window.fushiBridge.emit('spreadReady', 42)"));
      // 信封：这份文档的 id 与装载时的代次。
      expect(html, contains('var doc = 9, gen = 42'));
      // 宿主通道只在发送口里出现一次；页面脚本自己不碰 callHandler。
      final String bridge = readerBodyEventBridgeScript(doc: 9, gen: 42);
      expect(html, contains(bridge));
      expect(html.replaceFirst(bridge, '').contains('callHandler'), isFalse);
    });

    test('代次取自信封：缺失 / 非整数的信封不属于任何文档', () {
      ReaderJsEnvelope? envelope(List<dynamic> raw) =>
          ReaderJsEnvelope.split(raw)?.envelope;
      expect(
        envelope(<dynamic>[
          42,
          <String, dynamic>{'doc': 3, 'gen': 7},
        ])?.gen,
        7,
      );
      expect(
        envelope(<dynamic>[
          <String, dynamic>{'doc': 3.0, 'gen': 7.0},
        ])?.doc,
        3,
      );
      expect(envelope(<dynamic>[]), isNull);
      expect(envelope(<dynamic>[42]), isNull);
      expect(
        envelope(<dynamic>[
          <String, dynamic>{'doc': 3, 'gen': '7'},
        ]),
        isNull,
      );
      expect(
        envelope(<dynamic>[
          <String, dynamic>{'doc': 3, 'gen': 7.5},
        ]),
        isNull,
      );
      expect(
        envelope(<dynamic>[
          <String, dynamic>{'doc': 3, 'gen': 7, 'extra': 1},
        ]),
        isNull,
      );
      // 旧文档代际晚到的回执由位置机忽略：fushi_engine
      // test/epub/reading_position_machine_test.dart「旧代的回执被忽略」。
    });

    test('spreadReady 落地点把信封里的代际交给位置机，落地通知有声书控制器', () {
      final String source = reader.code(
        reader.units
            .expand((u) => nodesOf<SwitchMember>(u))
            .firstWhere(
              (m) => normalizeCode(
                reader.code(m),
              ).startsWith('caseReaderSpreadReady():'),
            ),
      );
      expect(
        compactCode(source),
        contains(
          compactCode(
            'case ReaderSpreadReady(): '
            '_acceptSpreadReady(reportedGeneration: event.generation);',
          ),
        ),
      );
      final FunctionBody ready = reader.body('_acceptSpreadReady');
      final String handler = reader.code(ready);
      final String receipt = reader.code(
        callsNamed(ready, 'RestoreCompleted').single,
      );
      expect(
        compactCode(receipt),
        contains(compactCode('reportedGeneration: reportedGeneration,')),
        reason: '代际判据在位置机里，回执必须带信封里的代际',
      );
      expect(
        compactCode(receipt),
        contains(compactCode('surface: RestoreSurface.spread,')),
      );
      expect(
        handler.contains('_restoreInFlight = false;'),
        isFalse,
        reason: '恢复态只由位置机改',
      );
      final String succeeded = reader.bodyCode('_onRestoreSucceeded');
      expect(
        compactCode(succeeded),
        contains(compactCode('case RestoreSurface.spread: _onSpreadReady();')),
      );
      expect(
        containsIdentifierCall(
          reader.bodyCode('_onSpreadReady'),
          'notifySectionRestoreCompleted',
        ),
        isTrue,
        reason: 'spread 就绪是这次导航的落地回执，必须解除跨章守卫',
      );
    });

    test('_loadSpreadPage 把当前代际交给 spread 文档', () {
      final String body = reader.bodyCode('_loadSpreadPage');
      expect(
        compactCode(body),
        contains(compactCode('navigationGeneration: _navigateGeneration,')),
      );
    });
  });
}
