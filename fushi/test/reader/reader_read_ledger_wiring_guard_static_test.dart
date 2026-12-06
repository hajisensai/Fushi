import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

/// EPUB 阅读器 `ReadUnitLedger`（翻走即计 + 会话覆盖并集，2026-09-06 裁定）的接线守卫。
/// 账本语义本身由 `test/stats/read_unit_ledger_test.dart` 与
/// `reader_read_ledger_boundaries_test.dart` 锁定，这里钉的是**页面把账本接在了正确的
/// 位置、且只在那些位置**：
///
///  * `_refreshProgress`：每次采样把当前可见区间 `[start, end)`（经 `absoluteCharOffsetOf`
///    换成全书绝对偏移，起 / 止都 >= 0 且 end > start）交给 `arrive`——这是**唯一**的
///    记字入口；
///  * 离开当前单元只有一种动作 `leave`，且在**离开那一刻**：`_beginNavigation`（所有
///    导航的必经点）与同章跳转入口（进度条 `restoreProgress` / 收藏句 `restoreToCharOffset`
///    / 脚注内链 `jumpToFragment` / 书签 `_jumpToBookmark` / 跳回历史
///    `_restoreJumpPoint`）；`_onRestoreComplete` 不碰账本（BUG-2225 / 2189：
///    旧的 `restoreIsInPlace → rebaseOnNextArrive` 把同章跳转恒判原位、跳走前那页不结算）；
///  * 导航失败收尾 `_unwindNavigation`（含恢复看门狗到点）：`discard`；
///  * `_recomputeCharCountsInBackground` 落定：`reset`；
///  * 显式跳句 `_handleExplicitCueJump`：`leave`；
///  * dispose / `onSourcePagePop` / 进程退出 flush **不碰账本**（BUG-2264：关书不是翻走，
///    站着的那页下次翻走时才计；旧实现把关书当 `leave`，落地页一字没读也整页入账）；
///  * 听书 reveal 落定后与 B-3 窗内丢弃 scroll 回传后各补刷一次 `_refreshProgress`
///    （同一个 Timer；BUG-2227：窗内丢掉的可能是用户真实落点，只等 10s 轮询会让关书
///    结算旧页）；
///  * 跳转不播种（旧标量水位在此播种），跨章的离开结算由 `_beginNavigation` 统一做。
void main() {
  final String corpus = readReaderPageSource();
  final String masked = maskComments(corpus);

  test('_syncPositionFromWebViewProgress 不把旧文档快照写进新章恢复锚', () {
    // 取样与「JS 往返后换了章 / 重载 / 换了 WebView 就丢」的闸收在共用取样口
    // `_takeStableProgressSnapshot`（判据由
    // reader_progress_snapshot_generation_guard_test 钉）；这里只钉退出读经它取样、
    // 拿到 null 先 return、之后才解析。
    final String code = maskComments(
      methodBody(
        corpus,
        'Future<void> _syncPositionFromWebViewProgress() async',
      ),
    );
    final int take = code.indexOf('await _takeStableProgressSnapshot(');
    expect(take, isNonNegative);
    expect(containsIdentifierCall(code, 'evaluateJavascript'), isFalse);
    final int nullReturn = code.indexOf('if (sample == null) return;', take);
    expect(nullReturn, greaterThan(take));
    expect(
      code.indexOf('parseReaderStableProgressDetails(sample.result)'),
      greaterThan(nullReturn),
    );
  });

  for (final String method in <String>[
    'Future<void> _reloadWithCurrentSettings() async',
  ]) {
    test('$method 不把旧文档快照写进新章恢复锚', () {
      final String code = maskComments(methodBody(corpus, method));
      final int request = code.indexOf('await controller.evaluateJavascript(');
      expect(request, isNonNegative);
      for (final String capture in <String>[
        'final InAppWebViewController controller = _controller!;',
        'final int generation = _navigateGeneration;',
        'final int chapter = _currentChapter;',
      ]) {
        expect(code.indexOf(capture), inInclusiveRange(0, request - 1));
      }
      final int gate = code.indexOf('if (!mounted ||', request);
      expect(gate, greaterThan(request));
      final int gateEnd = code.indexOf('}', gate);
      final String guard = code.substring(gate, gateEnd);
      for (final String rejection in <String>[
        'generation != _navigateGeneration',
        'chapter != _currentChapter',
        '!identical(controller, _controller)',
        // 2026-10-04 歌词覆盖层：正文文档不再被歌词替换，这道闸不再看歌词态。
        'return;',
      ]) {
        expect(guard, contains(rejection));
      }
      expect(
        code.indexOf('parseReaderStableProgressDetails(result)'),
        greaterThan(gateEnd),
      );
    });
  }

  group('arrive：_refreshProgress 是正文唯一记字入口', () {
    final String body = methodBody(
      corpus,
      'Future<void> _refreshProgress() async',
    );

    // 取样与在途闸收在共用取样口 `_takeStableProgressSnapshot`，与退出读共用。
    final String take = maskComments(
      methodBody(
        corpus,
        '_takeStableProgressSnapshot(String errorSource) async',
      ),
    );

    test('跨章 JS 请求捕获发起时的文档身份（位置机样本令牌）', () {
      final int request = take.indexOf('await controller.evaluateJavascript(');
      expect(request, isNonNegative);
      for (final String capture in <String>[
        'final InAppWebViewController? controller = _controller;',
        'final PositionSampleToken token = _position.state.sampleToken;',
      ]) {
        final int at = take.indexOf(capture);
        expect(at, isNonNegative);
        expect(at, lessThan(request));
      }
    });

    test('旧章晚到结果在解析、图片兜底、记账和保存之前被丢弃', () {
      final int request = take.indexOf('await controller.evaluateJavascript(');
      final int gate = take.indexOf('if (!mounted ||', request);
      expect(gate, greaterThan(request));
      final int gateEnd = take.indexOf('}', gate);
      final String guard = take.substring(gate, gateEnd);
      // 换文档 / 恢复又起 / 内容未就绪 / 引擎换了的判据在位置机
      // （trustsSample，机测）；歌词态在首条门就挡掉了（2026-11-10 独立模式）。
      for (final String rejection in <String>[
        '!_position.state.trustsSample(token)',
        'return null;',
      ]) {
        expect(guard, contains(rejection));
      }
      // _refreshProgress：取样口交回 null（被丢弃）先 return，之后才有任何消费。
      final String code = maskComments(body);
      final int sample = code.indexOf('await _takeStableProgressSnapshot(');
      expect(sample, isNonNegative);
      expect(containsIdentifierCall(code, 'evaluateJavascript'), isFalse);
      final int discard = code.indexOf('if (sample == null) {', sample);
      expect(discard, greaterThan(sample));
      final int gateEnd2 = code.indexOf('}', discard);
      expect(code.substring(discard, gateEnd2), contains('return;'));
      for (final String consumer in <String>[
        'parseReaderStableProgressDetails(sample.result)',
        '_applyImagePageProgressFallback()',
        'ViewportSampled(',
        // BUG-3100：经开始方式门再 arrive（arriveReadUnitThroughStartGate 内部调
        // ledger.arrive，门与顺序由 reader_study_clock_start_mode_wiring_guard 钉）。
        'arriveReadUnitThroughStartGate(',
      ]) {
        expect(code.indexOf(consumer), greaterThan(gateEnd2));
      }
    });

    test('起 / 止都经 absoluteCharOffsetOf 换算，止点取 snapshot.charOffsetEnd', () {
      expect(containsCodeLine(body, 'absoluteCharOffsetOf('), isTrue);
      expect(
        containsCodeLine(body, 'charOffset: snapshot.charOffsetEnd,'),
        isTrue,
        reason: '单元终点必须来自四段协议的第四段（当前可见区间终点）',
      );
      expect(containsCodeLine(body, 'charOffset: charOffset,'), isTrue);
    });

    test('arrive 受「起止都有效且 end > start」门控', () {
      final int gate = body.indexOf(
        'if (unitStart >= 0 && unitEnd > unitStart) {',
      );
      final int arrive = body.indexOf('arriveReadUnitThroughStartGate(');
      expect(gate, isNonNegative, reason: 'JS 拿不到起 / 止点时不 arrive（宁可不计）');
      expect(arrive, greaterThan(gate));
    });

    test('分数口径的 _absoluteCharPosition 只留给进度 UI，不再进统计', () {
      expect(containsCodeLine(body, '_absoluteCharPosition(progress)'), isTrue);
      expect(containsIdentifier(body, 'addChars'), isFalse);
    });

    test('全语料恰两处落定入账：正文的页（_refreshProgress）与歌词的句（_settleLyricsCue）', () {
      // 2026-11-10 歌词模式是独立模式（取代 10-04 的「覆盖层 + 正文在下面按页入账」）：
      // 歌词模式的单元是当前句，换句即 arrive；正文在歌词模式期间不采样
      // （_refreshProgress 首条门挡 _lyrics.mode），两处互斥、不会轮流 arrive。
      // 两处都经 arriveReadUnitThroughStartGate(ledger: _readLedger)（BUG-3100）。
      expect(
        'arriveReadUnitThroughStartGate('.allMatches(masked),
        hasLength(2),
      );
      expect('_readLedger.arrive('.allMatches(masked), isEmpty);
      expect(
        containsIdentifierCall(
          methodBody(corpus, 'void _settleLyricsCue('),
          'arriveReadUnitThroughStartGate',
        ),
        isTrue,
      );
      expect(
        containsCodeLine(
          methodBody(corpus, 'Future<void> _refreshProgress()'),
          'if (_controller == null || _restoreInFlight || _lyrics.mode) return;',
        ),
        isTrue,
        reason: '歌词模式期间正文那页不采样，否则与当前句轮流 arrive、账本来回撤回',
      );
    });
  });

  group('账本构造：结算直接记进 StudyClock 当前段', () {
    test(
      'onCredit → _studyClock.ensure().addChars(readUnitsLength(fresh))',
      () {
        expect(
          containsCodeLine(
            corpus,
            'late final ReadUnitLedger _readLedger = ReadUnitLedger(',
          ),
          isTrue,
        );
        expect(
          containsCodeLine(
            corpus,
            '_studyClock.ensure().addChars(readUnitsLength(fresh)),',
          ),
          isTrue,
          reason: '字数与时长同一段（v92），停表期间由 StudyClock.addChars 丢弃',
        );
        expect(
          containsCodeLine(
            corpus,
            '_studyClock.ensure().retractChars(readUnitsLength(retracted)),',
          ),
          isTrue,
          reason: '回翻撤回对称接到 retractChars（会话级夹 0 由 StudyClock 保证）',
        );
      },
    );
  });

  group('leave：离开当前单元只在离开那一刻（BUG-2225 / BUG-2226）', () {
    test('_beginNavigation 先 leave 再交位置机开导航（所有导航的必经点）', () {
      final String body = methodBody(corpus, 'void _beginNavigation(');
      final int leave = body.indexOf('_readLedger.leave();');
      final int inFlight = body.indexOf('NavigationStarted(');
      expect(leave, isNonNegative, reason: '跳走前那页在离开那一刻结算');
      expect(leave, lessThan(inFlight));
      expect(
        leave,
        lessThan(body.indexOf('_preciseLocateQueue.clear();')),
        reason: '在 loadUrl 之前：装载失败 / 兜底超时 discard 时当前单元已空（BUG-2226）',
      );
    });

    test('_onRestoreComplete 不碰账本（不播种、不 rebase、不结算）', () {
      final String body = methodBody(
        corpus,
        'void _onRestoreComplete({required bool revealed})',
      );
      expect(
        containsIdentifier(body, '_readLedger'),
        isFalse,
        reason:
            'BUG-2225：旧 restoreIsInPlace 拿「恢复锚 vs 上次采样」比对，同章跳转不经 '
            '_beginNavigation、恢复锚就是上次采样 → 恒判原位 → 跳走前那页被 rebase 掉',
      );
    });

    test('同章进度条跳转（restoreProgress）在 JS 之前 leave', () {
      final String body = methodBody(
        corpus,
        'Future<void> _jumpToGlobalCharOffset(',
      );
      final int navigate = body.indexOf('_navigateToChapterAndWait(');
      final int leave = body.indexOf('_readLedger.leave();');
      final int js = body.indexOf('restoreProgress(');
      expect(navigate, isNonNegative);
      expect(
        leave,
        greaterThan(navigate),
        reason: '只在同章分支（跨章由 _beginNavigation）',
      );
      expect(js, greaterThan(leave));
      expect(containsIdentifier(body, '_sessionMaxAbsoluteChars'), isFalse);
    });

    test('同章收藏跳转（restoreToCharOffset）在 JS 之前 leave', () {
      final String body = methodBody(
        corpus,
        'Future<void> _jumpToFavoriteSentence(FavoriteSentence fav) async',
      );
      final int navigate = body.indexOf('_navigateToChapterAndWait(');
      final int leave = body.indexOf('_readLedger.leave();');
      final int js = body.indexOf('.restoreToCharOffset(');
      expect(navigate, isNonNegative);
      expect(leave, greaterThan(navigate));
      expect(js, greaterThan(leave));
    });

    test('同章脚注内链（jumpToFragment）在 JS 之前 leave', () {
      final String body = methodBody(
        corpus,
        'Future<void> _jumpToFragmentInPlace(String fragment) async',
      );
      final int leave = body.indexOf('_readLedger.leave();');
      final int js = body.indexOf('jumpToFragment(');
      expect(leave, isNonNegative);
      expect(js, greaterThan(leave));
    });

    // 书签（PR #2485）与跳回历史（PR #2486）的同章分支与收藏同族：不经
    // _beginNavigation、直接 restoreToCharOffset / restoreProgress，所以同样在 JS
    // 之前结算离开的那页；跨章分支走 _navigateToChapterAndWait（由 _beginNavigation
    // 统一 leave），歌词模式分支只动音频不 leave。
    for (final String method in <String>[
      'Future<void> _jumpToBookmark(Bookmark bookmark) async',
      'Future<void> _restoreJumpPoint(ReaderJumpPoint point) async',
    ]) {
      test('同章跳转 $method 只在同章分支、JS 之前 leave', () {
        final String body = maskComments(methodBody(corpus, method));
        final int navigate = body.indexOf('_navigateToChapterAndWait(');
        final int leave = body.indexOf('_readLedger.leave();');
        final int js = body.indexOf('.restoreToCharOffset(', leave);
        expect(navigate, isNonNegative);
        expect(
          leave,
          greaterThan(navigate),
          reason: '只在同章分支（跨章由 _beginNavigation）',
        );
        expect('_readLedger.leave('.allMatches(body), hasLength(1));
        expect(js, greaterThan(leave));
      });
    }

    test('原位恢复判据与实时锚已删（EPUB 不再用 rebaseOnNextArrive）', () {
      for (final String stale in <String>[
        'restoreIsInPlace',
        '_readLedgerLiveAnchor',
        '_readLedger.rebaseOnNextArrive(',
      ]) {
        expect(containsIdentifier(masked, stale), isFalse, reason: stale);
      }
    });
  });

  group('discard：导航中止 / 内容就绪兜底超时', () {
    test('_unwindNavigation 丢弃当前单元', () {
      final String body = methodBody(corpus, 'void _unwindNavigation()');
      expect(containsCodeLine(body, '_readLedger.discard();'), isTrue);
    });

    test('恢复失败（含看门狗到点）一律经 _unwindNavigation（同一份收尾）', () {
      // 六种失败来由（JS 回报 / 文档装载 / 引擎注入 / 引擎丢失 / 看门狗 / 销毁）都由
      // 位置机收成一个 RestoreFailed 效果，驱动器交给宿主（驱动器行为测），页面一份处理。
      final String failed = methodBody(
        corpus,
        'void _onRestoreFailed(RestoreFailed failure)',
      );
      expect(containsCodeLine(failed, '_unwindNavigation();'), isTrue);
      expect(
        compactCode(masked),
        contains(
          compactCode(
            'void onRestoreFailed(RestoreFailed failure) => '
            '_page._onRestoreFailed(failure);',
          ),
        ),
      );
      expect(
        '_unwindNavigation('.allMatches(masked),
        hasLength(2),
        reason: '定义 + _onRestoreFailed 一处调用',
      );
    });

    test('全语料只有 _unwindNavigation 调 discard', () {
      expect('_readLedger.discard('.allMatches(masked), hasLength(1));
    });
  });

  group('reset：章字数后台补算落定（坐标系整体变更）', () {
    test('_recomputeCharCountsInBackground 落定后 reset', () {
      final String body = methodBody(
        corpus,
        'void _recomputeCharCountsInBackground()',
      );
      final int adopt = body.indexOf('_applyCharCounts(counts);');
      final int reset = body.indexOf('_readLedger.reset();');
      expect(adopt, isNonNegative);
      expect(reset, greaterThan(adopt), reason: '先换口径再清账本');
    });

    test('全语料只有补算落定、「回看转正常阅读」与在线书取章换字数调 reset', () {
      // 第二处：卡片来源回看会话（BUG-2503）是隔离回看、不计统计，用户点「继续阅读」
      // 转成正常阅读那一刻清掉回看期间的并集，从下一次采样重新起单元。
      // 第三处：在线小说书按需取回一章正文、那一章字数从占位页的换成正文的
      // （BUG-4807，`_switchOnlineChapterCharCounts`；何时能走到它见
      // `reader_online_chapter_char_count_test.dart`）。
      expect('_readLedger.reset('.allMatches(masked), hasLength(3));
      expect(
        methodBody(corpus, 'void _switchOnlineChapterCharCounts('),
        contains('_readLedger.reset();'),
      );
      final int review = masked.indexOf(
        'void _onSourceReviewChanged(bool ended) {',
      );
      expect(review, isNonNegative);
      final String body = masked.substring(
        review,
        masked.indexOf('\n  }\n', review),
      );
      expect(body, contains('_readLedger.reset();'));
    });
  });

  group('leave：显式跳句；关书三条路不碰账本（BUG-2264）', () {
    test('无缝衔接软换章在第一个 await 之前 leave（与 _beginNavigation 同一采样点）', () {
      final String body = maskComments(
        methodBody(corpus, 'Future<void> _onSeamlessChapterActivated({'),
      );
      final int leave = body.indexOf('_readLedger.leave();');
      final int switched = body.indexOf(
        '_dispatchPosition(SeamlessSectionEntered(section: to));',
      );
      final int firstAwait = body.indexOf(
        'await controller.evaluateJavascript(',
      );
      expect(leave, isNonNegative);
      expect(switched, greaterThan(leave), reason: '先结算旧章再换章号');
      expect(firstAwait, greaterThan(switched));
      expect('_readLedger.leave('.allMatches(body), hasLength(1));
    });

    test('_handleExplicitCueJump 体内只 leave', () {
      final String body = methodBody(
        corpus,
        'void _handleExplicitCueJump(AudioCue cue)',
      );
      expect(containsCodeLine(body, '_readLedger.leave();'), isTrue);
      expect(
        containsIdentifier(masked, '_absoluteCharPositionForCue'),
        isFalse,
        reason: 'cue 绝对位置只服务旧水位播种，随之删除',
      );
    });

    test('dispose：只 detach 停表（零 DB IO），不结算站着的页', () {
      final String body = methodBody(corpus, 'void dispose()');
      expect(containsCodeLine(body, '_studyClock.dispose();'), isTrue);
      final String clockDispose = methodBody(
        corpus,
        'void dispose() {\n    _coverWatch.dispose();',
      );
      expect(
        containsCodeLine(clockDispose, '_clock?.detach();'),
        isTrue,
        reason:
            'dispose 是同步的：停表必须走 detach（内部零 IO，'
            '攒下的写交给 ExitFlushRegistry.defer），不许自己起事务',
      );
      for (final String forbidden in <String>[
        '_clock?.dispose();',
        'unawaited(_clock?.stop());',
        'flushNow(',
      ]) {
        expect(
          clockDispose.contains(forbidden),
          isFalse,
          reason: '阅读计时 dispose 不得发起无人 await 的 DB 写：$forbidden',
        );
      }
      expect(
        containsIdentifier(body, '_readLedger'),
        isFalse,
        reason: 'BUG-2264：关书不是翻走，dispose 不许把 leave 交给 detach 结算落地页',
      );
      // dispose 里一笔 DB 写都不许发起：无人 await 的事务与随后的 db.close() 互等
      // （widget 测试的 FakeAsync 下必挂，生产退出是同一形状的竞态）。
      for (final String forbidden in <String>[
        '_syncAndFlushPosition();',
        '_studyClock.flush();',
        'unawaited(_flushPosition());',
      ]) {
        expect(
          body.contains(forbidden),
          isFalse,
          reason: 'dispose 不得发起无人 await 的 DB 写：$forbidden',
        );
      }
      expect(
        containsCodeLine(
          body,
          'ExitFlushRegistry.instance.defer(_flushPositionAndTrackingReport);',
        ),
        isTrue,
        reason: '退出那一刻的位置改为登记到退出汇合点，由退出路径统一 await',
      );
      expect(
        containsCodeLine(body, '_revealProgressRefreshTimer?.cancel();'),
        isTrue,
      );
    });

    test('onSourcePagePop：不碰账本，只写穿时钟', () {
      final String body = methodBody(
        corpus,
        'Future<void> onSourcePagePop() async',
      );
      expect(
        containsIdentifier(body, '_readLedger'),
        isFalse,
        reason: 'BUG-2264：关书那页此刻不结算（开关一次涨一次的根因就是这里的 leave）',
      );
      expect(containsCodeLine(body, 'await _studyClock.flush();'), isTrue);
    });

    test('进程退出 flush：不碰账本，只写穿时钟', () {
      final String body = methodBody(
        corpus,
        'Future<void> _flushAllForProcessExit() async',
      );
      expect(
        containsIdentifier(body, '_readLedger'),
        isFalse,
        reason: '退出 / 退后台不是翻走（BUG-2264）；旧 settle 已随之删除',
      );
      expect(containsCodeLine(body, 'await _studyClock.flush();'), isTrue);
    });

    test('阅读计时 flush 体保持只委托 flushNow（不碰账本）', () {
      final String body = methodBody(corpus, 'Future<void> flush() async');
      expect(containsIdentifier(body, '_readLedger'), isFalse);
      expect(containsCodeLine(body, 'await _clock?.flushNow();'), isTrue);
    });

    test('leave 恰十处：跳句 + _beginNavigation + 五个同章跳转入口 + 无缝衔接换章 + '
        '进 / 出歌词；关书三条路（dispose / onSourcePagePop / 进程退出）零账本动作', () {
      // 2026-11-10 歌词模式是独立模式：进歌词离开正文页（结算它）、出歌词离开
      // 当前句——两次都是「离开当前单元且不进入新单元」，与跳走同律。
      // 五个同章跳转入口：进度条 / 收藏 / 脚注，加上书签（#2485）与跳回历史
      // （#2486）——后两处同章分支同样绕过 _beginNavigation，见上面的逐方法断言。
      // 第八处：连续模式章节无缝衔接的软换章（反馈 R7k887yaJI ③）不走
      // _beginNavigation，在离开那章的那一刻（第一个 await 之前）自己 leave。
      expect('_readLedger.leave('.allMatches(masked), hasLength(10));
      expect(
        '_readLedger.leave('.allMatches(
          methodBody(corpus, 'Future<void> _toggleLyricsMode()'),
        ),
        hasLength(1),
      );
      expect(
        '_readLedger.leave('.allMatches(
          methodBody(corpus, 'Future<void> _exitLyricsMode()'),
        ),
        hasLength(1),
      );
      // BUG-2264：关书不是翻走。dispose 只 detach() 停表；`settle` 已从账本删除，
      // 任何形式的「关书结算当前页」回潮都会让开关一次涨一次。
      expect('_studyClock.dispose();'.allMatches(masked), hasLength(1));
      expect('_clock?.detach();'.allMatches(masked), hasLength(1));
      expect(
        masked.contains('_readLedger.settle'),
        isFalse,
        reason: 'ReadUnitLedger.settle 已删；关书 / 退后台 / 退出不结算站着的页',
      );
    });
  });

  group('搜索跳转不对账本做动作（只滚动、不 notifyRestoreComplete，落点首个 arrive 结算旧页）', () {
    test('onSearchJump（_jumpToSearchResult）无账本动作', () {
      final int start = masked.indexOf('Future<void> _jumpToSearchResult(');
      expect(start, isNonNegative);
      final int end = masked.indexOf('switch (action) {', start);
      expect(end, greaterThan(start));
      final String body = masked.substring(start, end);
      expect(containsIdentifier(body, '_readLedger'), isFalse);
      expect(containsIdentifier(body, '_sessionMaxAbsoluteChars'), isFalse);
    });
  });

  group('听书 reveal 落定后补刷进度', () {
    test('_onCueChanged 在 highlight 之后按 reveal 排补刷', () {
      final String body = methodBody(corpus, 'void _onCueChanged()');
      final int stamp = body.indexOf(
        '_dispatchPosition(ProgrammaticScrollIssued(now: DateTime.now()));',
      );
      final int highlight = body.indexOf('AudiobookBridge.highlight(', stamp);
      final int schedule = body.indexOf(
        'if (reveal) _scheduleReanchorSettleProgressRefresh();',
      );
      expect(stamp, isNonNegative);
      expect(highlight, greaterThan(stamp));
      expect(schedule, greaterThan(highlight));
    });

    test('补刷排在 B-3 窗（位置机 settleWindow）关闭之后，单 Timer 复位', () {
      final String body = methodBody(
        corpus,
        'void _scheduleReanchorSettleProgressRefresh()',
      );
      expect(
        containsCodeLine(body, '_revealProgressRefreshTimer?.cancel();'),
        isTrue,
      );
      expect(
        containsCodeLine(body, 'ReadingPositionMachine.settleWindow,'),
        isTrue,
        reason: '与位置机判 settle 窗的同一个常量，不再散落 250 字面量',
      );
      expect(containsCodeLine(body, 'unawaited(_refreshProgress());'), isTrue);
      expect(containsCodeLine(body, 'if (!mounted) return;'), isTrue);
    });

    test('B-3 窗内丢弃 scroll 回传时也排同一个补刷（BUG-2227）', () {
      // 判「窗内丢弃」的是位置机（ScrollSampleDeferredPastSettle，机测）；驱动器把这条
      // 效果交给宿主的 onSampleDeferredPastSettle（驱动器行为测），宿主排同一个补刷。
      expect(
        compactCode(masked),
        contains(
          compactCode(
            'void onSampleDeferredPastSettle() => '
            '_page._scheduleReanchorSettleProgressRefresh();',
          ),
        ),
        reason: '丢弃不变，但窗关后必须补刷一次，落点页不能只靠 10s 轮询',
      );
      expect(
        '_scheduleReanchorSettleProgressRefresh('.allMatches(masked),
        hasLength(6),
        // 2026-10-04：退出歌词覆盖层时把正文 reveal 到当前句，同一个补刷。
        // 2026-11-23（反馈 tUJsiLpL9d）：分页跨页句读到页边翻到后半截、音频退回分界前
        // 重揭句首页，这两次程序化翻页同样先武装 B-3 窗，落定后排同一个补刷。
        reason:
            '定义 + 听书 reveal + B-3 丢弃 + 退出歌词 reveal + 页边翻后半截 + '
            '退回重揭句首，共用一个单 Timer',
      );
    });
  });

  group('四段协议解析', () {
    test('ReaderStableProgressDetails 带 charOffsetEnd，第四段缺省 -1', () {
      expect(containsCodeLine(corpus, '  int charOffsetEnd,'), isTrue);
      expect(
        containsCodeLine(corpus, 'final int charOffsetEnd = parts.length >= 4'),
        isTrue,
      );
    });
  });
}
