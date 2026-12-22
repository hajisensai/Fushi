// tests-for-changes: fushi/lib/src/pages/implementations/video_fushi/**

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  test('_applyLoad binds completed callback before controller.load', () {
    final String fn = page.bodyCode('_applyLoad');
    final int bindAt = fn.indexOf(
      'controller.setOnCompleted(_handlePlaybackCompleted);',
    );
    final int loadAt = fn.indexOf('await controller.load(');

    expect(
      bindAt,
      greaterThan(-1),
      reason: 'page must bind EOF handling before opening media',
    );
    expect(loadAt, greaterThan(-1));
    expect(
      bindAt,
      lessThan(loadAt),
      reason: 'completed can fire during/just after load, so bind first',
    );
  });

  test('completed handler gates on the auto-play-next toggle + playlist '
      'and reentry guards (TODO-639)', () {
    expect(
      page.declarationCode('_autoAdvanceInFlight'),
      contains('bool _autoAdvanceInFlight = false'),
    );
    // 媒体服务器线路故障转移落地后，EOF 回调分三层：_handlePlaybackCompleted
    // 取 EOF 那一刻的位置 → _handlePlaybackEnded 先问能否换线路续播（流中途断了）
    // → 换不了 / 真播完才进 _finishPlaybackCompleted 做连播门控。前两层只许转发，
    // 门控整段钉在 _finishPlaybackCompleted（连同它调用的 _autoAdvanceTargetEpisode）。
    expect(
      callsNamed(page.body('_handlePlaybackCompleted'), '_handlePlaybackEnded'),
      hasLength(1),
    );
    final FunctionBody ended = page.body('_handlePlaybackEnded');
    // 转发给门控时带上 EOF 那一刻捕获的那一程与位置，不现读「当前一程」。
    expect(
      hasStatement(ended, '_finishPlaybackCompleted(session, positionMs);'),
      isTrue,
    );
    expect(
      callsNamed(ended, '_startAutoAdvanceCountdown'),
      isEmpty,
      reason: '连播只能经 _finishPlaybackCompleted 的门控进倒计时',
    );
    final String fn = page.bodyCode('_finishPlaybackCompleted');
    final String target = page.bodyCode('_autoAdvanceTargetEpisode');

    expect(fn, contains('if (!mounted) return'));
    // 拍板台 QHbRRctQdW：目标集由连播顺序决定——顺序模式走纯函数
    // sequentialNextEpisode（末集/单集/越界 → null），随机模式走跨页面的轮次记录。
    expect(
      fn,
      contains('final int? nextEpisode = _autoAdvanceTargetEpisode();'),
    );
    expect(
      normalizeCode(target),
      contains(
        'appModel.prefsRepo.videoPlaylistOrder==VideoPlaylistOrder.sequential',
      ),
    );
    expect(
      target,
      contains('sequentialNextEpisode(count: episodes.length, current: cur)'),
    );
    expect(target, contains('VideoShuffleRounds.instance.next('));
    // TODO-639: the advance decision is the pure predicate gating on the
    // user's auto-play-next preference, next-episode existence, and reentry.
    expect(fn, contains('shouldAutoPlayNextOnCompletion('));
    expect(
      fn,
      contains('autoPlayNextEnabled: appModel.prefsRepo.videoAutoPlayNext'),
      reason: 'EOF advance must honour the auto-play-next toggle',
    );
    expect(fn, contains('hasNextEpisode: nextEpisode != null'));
    expect(fn, contains('alreadyAdvancing: _autoAdvanceInFlight'));
    // EOF no longer advances immediately; it starts a cancelable countdown.
    expect(fn, contains('_startAutoAdvanceCountdown('));

    // The real advance keeps the reentry guard + autoAdvance intent.
    final String runFn = page.bodyCode('_runAutoAdvance');
    expect(runFn, contains('if (_autoAdvanceInFlight) return'));
    expect(runFn, contains('if (!mounted) return'));
    expect(
      runFn,
      contains('intent: EpisodeStartIntent.autoAdvance'),
      reason:
          'non-last EOF must carry autoAdvance intent instead of reusing saved near-end positions',
    );
  });

  test(
    'the cancel-next countdown overlay + cancel button are wired (TODO-639)',
    () {
      // Countdown state + lifecycle.
      expect(
        page.declarationCode('_autoAdvanceCountdownNotifier'),
        contains('ValueNotifier<int?> _autoAdvanceCountdownNotifier'),
      );
      expect(
        page.bodyCode('_startAutoAdvanceCountdown'),
        contains('Timer.periodic('),
      );
      expect(
        page.bodyCode('_cancelAutoAdvanceCountdown'),
        contains('_autoAdvanceCountdownTimer?.cancel();'),
        reason: 'countdown timer must be cancelable / disposed',
      );
      expect(
        hasStatement(
          page.body('_switchEpisode'),
          '_cancelAutoAdvanceCountdown();',
        ),
        isTrue,
        reason:
            'switching episodes mid-countdown must clear the pending advance',
      );
      expect(
        callsNamed(
          page.body('_buildVideoControlsInner'),
          '_buildAutoAdvanceOverlay',
        ),
        isNotEmpty,
        reason: 'overlay must be mounted in the controls stack',
      );
      final String overlayFn = page.bodyCode('_buildAutoAdvanceOverlay');
      expect(overlayFn, contains('t.video_auto_play_next_countdown('));
      expect(overlayFn, contains('onPressed: _cancelAutoAdvanceCountdown'));
      expect(overlayFn, contains('t.video_auto_play_next_cancel'));
      expect(
        overlayFn,
        isNot(contains('IgnorePointer')),
        reason: 'the cancel button must be tappable (no IgnorePointer)',
      );
    },
  );

  test(
    'episode switches require explicit start intents at every call site',
    () {
      final String fn = page.declarationCode('_switchEpisode');
      expect(fn, contains('required EpisodeStartIntent intent'));
      // 原地换集（远端单条目多集 / 网页档）带着同一个起播意图交给 driver。
      expect(fn, contains('switchEpisodeInPage(index, intent: intent)'));

      final Set<String> intents = <String>{};
      for (final CompilationUnit unit in page.units) {
        for (final Expression call in callsNamed(unit, '_switchEpisode')) {
          final Expression? intent = namedArgumentOf(call, 'intent');
          // 按方向二选一的调用点：两支都得是写明的意图。
          final List<Expression?> choices = intent is ConditionalExpression
              ? <Expression?>[intent.thenExpression, intent.elseExpression]
              : <Expression?>[intent];
          for (final Expression? choice in choices) {
            expect(
              choice?.toSource(),
              startsWith('EpisodeStartIntent.'),
              reason:
                  'episode switching must not fall back to an implicit resume',
            );
            intents.add(choice!.toSource());
          }
        }
      }
      expect(
        intents,
        containsAll(<String>[
          'EpisodeStartIntent.manualPrevious',
          'EpisodeStartIntent.manualNext',
          'EpisodeStartIntent.listSelect',
          'EpisodeStartIntent.autoAdvance',
        ]),
      );
    },
  );

  test('弹窗在目标解析或暂停时入栈，都不能被视频页替换', () {
    final FunctionBody body = page.body('_switchEpisode');
    final AwaitExpression target = nodesOf<AwaitExpression>(body).singleWhere(
      (AwaitExpression e) =>
          sameCode(e.toSource(), 'await _episodeTargetBookUid(index)'),
    );
    final Statement pause = singleStatement(
      body,
      'await _controller?.pause();',
    );
    final List<Statement> guards = statementsMatching(
      body,
      'if (!canNavigate()) return;',
    );
    final Expression replace = callsNamed(body, 'pushReplacement').single;
    expect(replace.toSource(), startsWith('navigator.pushReplacement'));
    expect(guards, hasLength(2));
    expect(guards.first.offset, greaterThan(target.end));
    expect(pause.offset, greaterThan(guards.first.end));
    expect(guards.last.offset, greaterThan(pause.end));
    expect(replace.offset, greaterThan(guards.last.end));
    // pushReplacement 自身可以 await，但检查通过到发起导航之间不能再让出执行权。
    expect(
      nodesOf<AwaitExpression>(body).where(
        (AwaitExpression e) =>
            e.offset >= guards.last.end && e.end <= replace.offset,
      ),
      isEmpty,
    );
  });

  test('initial open uses explicit start policy before autoplay', () {
    // 统一合集 Phase 3：每集（含播放列表某一集）都照单视频路径 _loadSingle 加载，显式
    // 起播策略（initialOpen / explicitCue）落在 _loadSingle。
    final String loadSingleFn = page.bodyCode('_loadSingle');
    final String loadFn = page.bodyCode('_applyLoad');

    expect(
      page.declarationCode('VideoFushiPage'),
      contains('this.initialEpisodeIntent = EpisodeStartIntent.initialOpen'),
    );
    expect(
      page.bodyCode('neutralized', owner: 'VideoFushiPage'),
      contains('initialEpisodeIntent: initialEpisodeIntent,'),
    );
    expect(
      page.bodyCode('_switchEpisode'),
      contains('initialEpisodeIntent: intent,'),
    );
    expect(loadSingleFn, contains('widget.initialEpisodeIntent'));
    expect(
      loadSingleFn,
      contains('EpisodeStartIntent.explicitCue'),
      reason: 'favorite/cue opens are not saved-position resumes',
    );
    expect(loadFn, contains('startIntent: startIntent'));
  });

  test('_applyLoad prewarms current video and then next playlist episode', () {
    final FunctionBody load = page.body('_applyLoad');
    // BUG-4838：只钉当前视频的预热调用与顺序，允许附带取消信号等参数。
    final Expression current = callsNamed(load, 'unawaited').singleWhere(
      (Expression call) => normalizeCode(
        call.toSource(),
      ).startsWith('unawaited(prewarmEmbeddedSubtitleCache(videoPath,'),
    );
    final Statement next = singleStatement(
      load,
      '_prewarmNextEpisodeSubtitleCache();',
    );
    expect(
      next.offset,
      greaterThan(current.end),
      reason: 'next episode should be warmed after the current file warmup',
    );
    expect(
      next.end,
      lessThan(
        singleStatement(load, '_ensureWatchTracker(controller, title);').offset,
      ),
    );
    expect(
      page.declarationCode('_lastPrewarmedEpisodePath'),
      contains('String? _lastPrewarmedEpisodePath'),
    );
  });
}
