// tests-for-changes: fushi/lib/src/pages/implementations/video_fushi/**

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 源码守卫：远端 host **默认字幕下载失败不得把整集判成播放失败**。
///
/// `_loadRemoteStream` 的后端默认字幕 apply 分支（原 `else if (urls.subtitleUrl != null)`）此前没有局部
/// try/catch，`getRemoteVideoSubtitle` 任何非 2xx（飞牛返回 HTML 登录页、Emby 图形轨
/// 抽取 500、旧 host 无该端点）都冒到方法外层 catch → `_failed = true`，而视频流本身
/// 明明能放。同方法里 `embedded:<n>` 重放分支早就是「抽取失败静默落回、不阻断起播」，
/// 默认字幕分支须对齐：失败只 debugPrint，externalSub / cues 保持空，`_applyLoad`
/// 照常起播。
///
/// media_kit 在 headless test 跑不起真播放器（`_applyLoad` 会 new 真
/// `VideoPlayerController`），本页远端播放测试一律是源码层守卫（与
/// video_episode_list_push_aside_guard_test 同范式），故这里断言结构而非驱动 widget。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  final FunctionBody load = page.body(
    '_loadRemoteStream',
    owner: '_VideoFushiPageState',
  );
  final IfStatement branch = nodesOf<IfStatement>(load).singleWhere(
    (node) => sameCode(
      node.expression.toSource(),
      'backendDefaultPlan == RemoteBackendDefaultSubtitlePlan.apply',
    ),
  );
  final TryStatement local = nodesOf<TryStatement>(branch.thenStatement).single;

  test('默认字幕下载包在局部 try/catch 里，失败只 debugPrint', () {
    // 整个分支只下载这一次，而且就在 try 里：try 之外多一次，异常又会冒到外层 catch。
    expect(
      callsNamed(branch.thenStatement, 'downloadDefaultSubtitle').single,
      same(callsNamed(local.body, 'downloadDefaultSubtitle').single),
    );
    final CatchClause handler = local.catchClauses.single;
    expect(handler.exceptionType?.toSource(), anyOf(isNull, 'Exception'));
    expect(handler.exceptionParameter, isNotNull);
    expect(callsNamed(handler.body, 'debugPrint'), isNotEmpty);
    expect(nodesOf<ReturnStatement>(handler.body), isEmpty);
    expect(nodesOf<RethrowExpression>(handler.body), isEmpty);
    expect(nodesOf<ThrowExpression>(handler.body), isEmpty);
  });

  test('字幕失败不置 _failed，只有解析成功才记录本集字幕路径', () {
    expect(
      nodesOf<AssignmentExpression>(
        branch,
      ).where((node) => identifiersIn(node.leftHandSide).contains('_failed')),
      isEmpty,
      reason: '含 this._failed 等写法',
    );
    final AssignmentExpression parse = nodesOf<AssignmentExpression>(local.body)
        .singleWhere(
          (node) =>
              node.leftHandSide.toSource() == 'cues' &&
              node.operator.lexeme == '=' &&
              node.rightHandSide is AwaitExpression &&
              callsNamed(
                node.rightHandSide,
                '_loadExternalSubtitleCues',
              ).isNotEmpty,
        );
    expect(
      parse.offset,
      greaterThan(callsNamed(local.body, 'downloadDefaultSubtitle').single.end),
    );
    for (final String path in ['externalSub', 'seq.state.remoteSubtitlePath']) {
      final Statement write = singleStatement(
        local.body,
        '$path = subtitle.path;',
      );
      expect(write.offset, greaterThan(parse.end));
      expect(
        nodesOf<AssignmentExpression>(
          branch,
        ).where((node) => node.leftHandSide.toSource() == path),
        hasLength(1),
      );
    }
  });

  test('分支之后仍走换集守卫 → _applyLoad 起播（字幕失败视频照放）', () {
    // 走到整个 if / else if 链的头，注释和排版不影响判定。
    IfStatement chain = branch;
    while (chain.parent is IfStatement) {
      chain = chain.parent! as IfStatement;
    }
    // 整条链在「同一集断流恢复沿用当前字幕」的 else 里，且是那一支的最后一句（不夹别的
    // 语句）；起播守卫在它外面，两支共用。
    expect(statementsAfter(chain), isEmpty);
    final IfStatement reuse = chain.parent!.parent! as IfStatement;
    expect(reuse.elseStatement, same(chain.parent));
    expect(reuse.expression.toSource(), 'reuseCurrentSubtitles');
    final List<Statement> after = statementsAfter(reuse);
    expect(
      sameCode(
        after.first.toSource(),
        'if (!seq.isCurrent || !mounted) return;',
      ),
      isTrue,
    );
    final Expression apply = callsNamed(load, '_applyLoad').single;
    expect(apply.offset, greaterThan(after.first.end));
    // 守卫和起播之间只应按锁定的画质档选地址（BUG-6968，要等探测，之后重过一遍守卫）、
    // 更新集号和分离音轨的回退地址、清掉上一集的字幕选择态。
    expect(
      sameCode(
        after[1].toSource(),
        'final StreamQualityBinding quality = await _bindLockedQuality(seq, urls, client);',
      ),
      isTrue,
    );
    expect(
      sameCode(after[2].toSource(), 'if (!seq.isCurrent || !mounted) return;'),
      isTrue,
    );
    expect(
      sameCode(
        after[3].toSource(),
        'if (!_streamBookEpisodes) _currentEpisode = index;',
      ),
      isTrue,
    );
    expect(
      sameCode(
        after[4].toSource(),
        'seq.state.separatedAudioFallbackUrl = separatedAudioFallbackStreamUrl(urls);',
      ),
      isTrue,
    );
    // 这次载入要恢复字幕、用户又没抢先占槽：选择态从恢复的结果写起。
    expect(
      sameCode(
        after[5].toSource(),
        'if (restoring != null && !restoring.primary.yieldsToUser) {'
        ' seq.state.playerBoundPrimarySource = null;'
        ' _currentSubtitleSource = null; }',
      ),
      isTrue,
    );
    expect(callsNamed(after[6], '_applyLoad').single, same(apply));
    final TryStatement outer = branch.thisOrAncestorOfType<TryStatement>()!;
    final Block handler = outer.catchClauses.single.body;
    expect(handler.offset, greaterThan(apply.end));
    final Expression log = callsNamed(handler, 'debugPrint').single;
    expect(
      log.toSource(),
      contains(
        r"'[VideoFushiPage] remote episode $index load failed: $e\n$stack'",
      ),
    );
    final Statement failed = singleStatement(handler, '_failed = true;');
    expect(failed.offset, greaterThan(log.end));
    expect(
      callsNamed(handler.statements.first, 'debugPrint').single,
      same(log),
    );
    expect(callsNamed(handler.statements[1], 'log'), isNotEmpty);
    final IfStatement current = handler.statements[2] as IfStatement;
    expect(
      sameCode(current.expression.toSource(), 'mounted && seq.isCurrent'),
      isTrue,
    );
    expect(
      singleStatement(current.thenStatement, '_failed = true;'),
      same(failed),
    );
  });
}
