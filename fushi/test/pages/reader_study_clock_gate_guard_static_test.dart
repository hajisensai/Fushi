import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';
import 'reader_fushi_page_source_corpus.dart';

/// 2026-09 阅读统计审计（BUG-2207 / 2170 / 2171 / 2172 / 2173 / 2174 / 2175 /
/// 2179 / 2184）的源码形态守卫。（BUG-2206 的令牌桶清零门随标量水位一起拆除——
/// 字数统计改走 `ReadUnitLedger`，接线守卫见
/// `test/reader/reader_read_ledger_wiring_guard_static_test.dart`。）判据本身是纯函数（见
/// `test/reader/reader_study_clock_policy_test.dart`、`study_clock_test.dart`），这里
/// 钉的是**页面接线**：判据必须被用在正确的位置、旧的裸 start/stop / 无门轮询 /
/// 无条件清零形态不得回归。
void main() {
  final String corpus = maskComments(readReaderPageSource());
  final String studyClock = maskComments(
    File(
      '../packages/fushi_audio/lib/src/audiobook/study_clock.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n'),
  );
  final String pdf = maskComments(
    File(
      'lib/src/pages/implementations/reader_pdf_page.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n'),
  );

  group('BUG-2209：所有 start / stop 决策只经统一判据 studyClockMayRun', () {
    test('ensure 按 mayRun 起表，不再只看手动暂停旗', () {
      final String body = _functionSource(
        corpus,
        '  StudyClock ensure() {',
        '\n  }\n',
      );
      expect(body, contains('if (mayRun) clock.start();'));
      expect(
        body,
        isNot(contains('manualPause')),
        reason: '旧形态只看手动暂停旗 → 后台听书跟随每次翻章都把已停表的时钟重新起表',
      );
    });

    test('阅读生命周期只经 controller 置旗，再由统一判据决定起停', () {
      final String body = methodBody(
        corpus,
        'void didChangeAppLifecycleState(',
      );
      expect(body, isNot(contains('setLifecycleStopped')));
      expect(body, isNot(contains('.start()')));
      expect(body, isNot(contains('.stop()')));
      expect(
        compactCode(methodBody(corpus, 'void initState(')),
        contains(
          'watchReadingClockLifecycle(setStopped:_studyClock.setLifecycleStopped,',
        ),
      );
      final String flag = _functionSource(
        corpus,
        '  void setLifecycleStopped(bool stopped) {',
        '\n  }\n',
      );
      expect(flag, contains('_lifecycleStopped = stopped;'));
      expect(flag, contains('sync();'), reason: '两个分支都经 sync 对齐运行态');
      expect(flag, isNot(contains('.start()')));
      expect(flag, isNot(contains('.stop()')));
    });

    test('手动暂停开关只翻旗再 sync，不直接 start/stop', () {
      final String body = _functionSource(
        corpus,
        '  void toggleManualPause() {',
        '\n  }\n',
      );
      expect(body, contains('sync();'));
      expect(body, isNot(contains('.start()')));
      expect(body, isNot(contains('.stop()')));
    });

    test('sync：可跑 start、不可跑 stop', () {
      final String body = _functionSource(corpus, '  void sync() {', '\n  }\n');
      expect(body, contains('mayRun'));
      expect(body, contains('clock.start();'));
      expect(body, contains('unawaited(clock.stop());'));
    });
  });

  group('BUG-2558：后台听书期间照常计时', () {
    final String session = maskComments(
      File(
        'lib/src/media/audiobook/audiobook_session.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n'),
    );

    test('mayRun 现读控制器播放态，不读镜像字段', () {
      final String body = _functionSource(
        corpus,
        '  bool get mayRun =>',
        ';\n',
      );
      expect(
        body,
        contains('audiobookPlaying: _audiobookPlaying()'),
        reason: '判据读镜像字段就会在媒体中心暂停后多计到下一次事件',
      );
      expect(body, isNot(contains('_audiobookPlayingMirror')));
      expect(
        corpus,
        contains(
          'audiobookPlaying: () => _audiobook.controller?.isPlaying ?? false,',
        ),
        reason: '页面喂进来的必须是控制器的现读播放态',
      );
    });

    test('_onCueChanged 在播放态翻转时 sync 运行态（暂停后不会再有 cue）', () {
      final String body = _functionSource(
        corpus,
        '  void _onCueChanged() {',
        '\n  }\n',
      );
      expect(
        body,
        contains('_studyClock.noteAudiobookPlaying(controller.isPlaying);'),
        reason: '不 sync 的话后台暂停后时钟一直空转到下一次前台事件',
      );
    });

    test('noteAudiobookPlaying 只在翻转时 sync', () {
      final String body = _functionSource(
        corpus,
        '  void noteAudiobookPlaying(bool playing) {',
        '\n  }\n',
      );
      expect(body, contains('if (playing == _audiobookPlayingMirror) return;'));
      expect(body, contains('sync();'));
      expect(body, isNot(contains('.start()')));
      expect(body, isNot(contains('.stop()')));
    });

    test('会话侧后台时钟与 reader 那只互斥（判据含 hasReaderAttached）', () {
      final String body = _functionSource(
        session,
        '  bool get _studyClockMayRun =>',
        ';\n',
      );
      expect(
        body,
        contains('!hasReaderAttached'),
        reason: '两只时钟同时跑 = 同一段时间记两遍',
      );
      expect(
        body,
        contains('_controller?.isPlaying ?? false'),
        reason: '「会话还活着」不是「在学习」——判据要的是真在出声',
      );
    });

    test('判据三个输入的每一次翻转都接到了 sync', () {
      for (final String marker in <String>[
        // 播放态：控制器 notify（含 just_audio playingStream）
        '  void _onControllerChanged() {',
        // reader 在场：两个方向都要
        '  void attachReader(ReaderAudiobookView reader) {',
        '  void detachReader(ReaderAudiobookView reader) {',
      ]) {
        final String body = _functionSource(session, marker, '\n  }\n');
        expect(
          body,
          contains('_syncStudyClockRunState();'),
          reason: '漏一个翻转点就是漏计 / 多计一整段：$marker',
        );
      }
    });

    test('停会话在清空 _book 之前结算时钟，dispose 走零 IO 的 detach', () {
      final String stop = _functionSource(
        session,
        '  Future<void> _stopInternal() async {',
        '\n  }\n',
      );
      final int retireIdx = stop.indexOf('_retireStudyClock();');
      expect(retireIdx, isNonNegative);
      expect(
        retireIdx,
        lessThan(stop.indexOf('_book = null;')),
        reason: '_book 清空后判据恒 false，但那时已经没人持有这只时钟了',
      );

      final String dispose = _functionSource(
        session,
        '  void dispose() {',
        '\n  }\n',
      );
      expect(
        dispose,
        contains('_studyClock?.detach();'),
        reason:
            'dispose 是同步的：在这里 stop() 就是无人 await 的事务，'
            '会与随后的 db.close() 互等（与阅读器 / PDF 的 dispose 同律）',
      );
      expect(dispose, isNot(contains('_studyClock?.stop()')));
    });

    test('后台听书时钟的统计身份与阅读器同源（不用 SRT 的 uid）', () {
      final String body = _functionSource(
        session,
        '  StudyClock? _ensureStudyClock() {',
        '\n  }\n',
      );
      expect(body, contains('mediaKey: book.studyMediaKey,'));
      expect(
        body,
        isNot(contains('mediaKey: book.bookKey')),
        reason:
            'SRT 书源的 bookKey 是 srt_books.uid，'
            '记岔了同一本书在统计中心会裂成两条',
      );
      expect(body, contains('mediaKind: kActivityMediaBook,'));
    });

    test('launcher 两条分支都显式填统计身份 = 调用方传进来的 key', () {
      final String launcher = maskComments(
        File(
          'lib/src/media/audiobook/audiobook_session_launcher.dart',
        ).readAsStringSync().replaceAll('\r\n', '\n'),
      );
      // v183（有声书单一身份）起 resolve 按身份绑定分两支、各自再往下传：统计身份只能
      // 在入口取一次（= 调用方传进来的 bookKey），往下一律原样转手。两条会话描述
      // （SessionBookInfo）各填一处，填的都是转手来的那个值。
      final String resolve = methodBody(
        launcher,
        'Future<AudiobookLaunchResult> resolve(String bookKey)',
      );
      expect(
        'statsMediaKey: bookKey'.allMatches(resolve),
        hasLength(2),
        reason: '独立字幕书与正文绑定两条分支在入口各取一次调用方的 key',
      );
      final List<String> infos = launcher
          .split('SessionBookInfo(')
          .skip(1)
          .map((String s) => s.substring(0, s.indexOf('audioFiles:')))
          .toList();
      expect(
        infos,
        hasLength(2),
        reason: 'EPUB 与 SRT 两条分支各一处；漏一条就是那条路的统计记到别的身份上',
      );
      for (final String info in infos) {
        expect(info, contains('statsMediaKey: statsMediaKey,'));
      }
      // 除入口那两处外，任何一处给 statsMediaKey 赋的都只能是转手来的值：拿
      // stateKey / uid 之类别的身份去填就是统计裂成两条。
      // 按语法树取每处命名实参 `statsMediaKey:` 的值（注释掉的实参不是 AST 节点，不算）。
      final List<String> assigned = <String>[
        for (final Expression value in namedArgumentNodes(
          DartSource.file(
            'lib/src/media/audiobook/audiobook_session_launcher.dart',
          ).unit,
          'statsMediaKey',
        ))
          if (value.toSource() != 'statsMediaKey') value.toSource(),
      ];
      expect(assigned, <String>[
        'bookKey',
        'bookKey',
      ], reason: '只有入口两处可以用调用方的 bookKey，其余必须原样转手');
    });
  });

  group('BUG-2208：面板 / 弹层 / 全页路由压住正文期间停表', () {
    test('whilePaused 计数进出并 sync（finally 保证减计数）', () {
      final String body = _functionSource(
        corpus,
        '  Future<T?> whilePaused<T>(Future<T?> Function() body) async {',
        '\n  }\n',
      );
      expect(body, contains('_modalDepth++;'));
      expect(body, contains('finally'));
      expect(body, contains('_modalDepth--;'));
      expect(
        RegExp(r'\bsync\(\);').allMatches(body),
        hasLength(2),
        reason: '进入停表、退出按判据续表',
      );
    });

    const List<String> entries = <String>[
      '  Future<void> _openStatisticsCenter() async {',
      '  Future<void> _openAlignmentImportDialog(',
      '  Future<void> _openAudioImportDialog() async {',
      '  Future<void> _openSrtBookReimport() async {',
      '  Future<void> _openImageViewer(String imgUrl, {File? resolvedFile}) async {',
      '  Future<void> _openGallery() async {',
      '  Future<void> _transcribeFromAudiobookPanel() async {',
      '  void _showLyricsModeHintIfNeeded() {',
      // 歌词页面板：页面弹、压着期间停表（2026-10-25 用户：歌词模式计时要与阅读器
      // 一致）。倍速面板此前由按钮自己 push，页面看不见，一直不停表。
      '  Future<void> _showLyricsTypographyPanel(LyricsMenuAnchor anchor) async {',
      '  Future<void> _showLyricsSpeedPanel(',
      '  Future<void> _showLyricsControlLayoutEditor() async {',
    ];
    for (final String entry in entries) {
      test('入口经 _studyClock.whilePaused：${entry.trim()}', () {
        final String body = _functionSource(corpus, entry, '\n  }\n');
        expect(
          body,
          contains('_studyClock.whilePaused('),
          reason:
              '外观 / 导航 / 搜索 / 统计中心 / 导入 / 看图 / 画廊都不是阅读，'
              '压住期间必须停表',
        );
      });
    }

    test('任何路由盖住阅读器都停表（悬浮球 / 通知 / 快捷键推上来的、以后新加的入口）', () {
      // BUG-3994：判据是根导航观察器 studyCoverTracker——阅读器路由之上压着任何未豁免
      // 的模态路由（整页 / 对话框 / 侧板 / 菜单）即停表，新入口不必各自接线。旧实现
      // 只认 PageRoute（RouteAware），对话框 / 侧板从页面外弹上来就照计。
      final String main = maskComments(
        File('lib/app_main.dart').readAsStringSync().replaceAll('\r\n', '\n'),
      );
      final String observers = _functionSource(
        main,
        'navigatorObservers: <NavigatorObserver>[',
        '],',
      );
      expect(observers, contains('studyCoverTracker'));
      expect(corpus, isNot(contains('RouteAware')));
      expect(
        corpus,
        contains('_studyClock.attachRoute(ModalRoute.of(context))'),
      );
      expect(corpus, contains('_coverWatch.dispose()'));
      final String mayRun = _functionSource(
        corpus,
        '  bool get mayRun =>',
        ';\n',
      );
      expect(
        compactCode(mayRun),
        contains('modalDepth:_modalDepth+(_coverWatch.covered?1:0)'),
      );
    });

    test('书内统计侧栏（_openReadingStatistics）有意不停表——侧栏不遮正文', () {
      // 2026-09-13 chrome 重做：统计从 640px 居中对话框改成右侧侧栏，正文照常可读，
      // 侧栏里就是一块实时走的秒表 + 暂停键（_toggleStudyClockManualPause）。停表
      // 会让那块秒表永远不动。「打开完整记录」那条全页路由仍在上面的停表清单里。
      final String body = _functionSource(
        corpus,
        '  void _openReadingStatistics() {',
        '\n  }\n',
      );
      expect(body, contains('_openReaderPanel(_kReaderPanelStatistics)'));
      final String content = methodBody(
        corpus,
        'Widget _buildReaderPanelContent(',
      );
      expect(
        compactCode(content),
        contains('case_kReaderPanelStatistics:return_buildStatisticsSheet();'),
      );
      final String statistics = methodBody(
        corpus,
        'Widget _buildStatisticsSheet(',
      );
      expect(statistics, contains('return ReaderStatisticsSheet('));
      expect(
        statistics,
        contains('onTogglePause: _studyClock.toggleManualPause,'),
      );
      expect(statistics, isNot(contains('_studyClock.whilePaused(')));
      // 面板会话的停表在 ReaderPanelController（G6）：按种类判、去重、执行；页面
      // 注入「统计不停表」与「执行 = 阅读时钟的一层停表」。
      final String hold = compactCode(
        methodBody(corpus, 'void _syncClockHold('),
      );
      expect(hold, contains('kind!=null&&_kindHoldsClock(kind)'));
      expect(hold, contains('if(want==_holdsClock)return;'));
      expect(hold, contains('_holdModal(want);'));
      expect(
        compactCode(corpus),
        contains('kindHoldsClock:(Stringkind)=>kind!=_kReaderPanelStatistics,'),
      );
      expect(compactCode(corpus), contains('holdModal:_studyClock.holdModal,'));
      final String attach = compactCode(methodBody(corpus, 'void attach('));
      expect(attach, contains('_syncClockHold(kind.value);'));
      expect(attach, contains('kind.addListener(_onKindChanged);'));
      expect(
        compactCode(methodBody(corpus, 'void _onKindChanged(')),
        contains('_syncClockHold(kind.value);'),
      );
      final String end = compactCode(methodBody(corpus, 'void endSession('));
      expect(end, contains('kind.removeListener(_onKindChanged);'));
      expect(end, contains('_syncClockHold(null);'));
      final String holdModal = compactCode(
        methodBody(corpus, 'void holdModal('),
      );
      expect(holdModal, contains('_modalDepth+=hold?1:-1;'));
      expect(holdModal, contains('sync()'));
      final String panel = methodBody(corpus, 'Future<void> _openReaderPanel(');
      expect(panel, contains('_panel.attach(notifier)'));
      expect(panel, contains('notifier.addListener(onKindChanged)'));
      expect(panel, contains('notifier.removeListener(onKindChanged)'));
      expect(
        panel.substring(panel.indexOf('finally')),
        contains('_panel.endSession(notifier)'),
      );
      // 侧板路由本身也是盖住阅读器的模态路由：切到统计页时必须豁免，否则统一判据
      // 照样把表停住（BUG-3994）。豁免随路由构造带上（开关在事件里切），推路由当帧
      // 生效，不在 build 里补登记。
      final String compactPanel = compactCode(panel);
      expect(
        compactPanel,
        contains('ValueNotifier<bool>(kind==_kReaderPanelStatistics,)'),
      );
      expect(
        compactPanel,
        contains(
          'statisticsShown.value=notifier.value==_kReaderPanelStatistics;',
        ),
      );
      expect(
        compactPanel,
        contains('studyClockTransparentWhen:statisticsShown,'),
      );
      expect(body, isNot(contains('_studyClock.whilePaused(')));
    });

    test('查词浮窗 / Anki 制卡（mining.part）不停表——那是阅读的一部分', () {
      final String mining = maskComments(
        File(
          'lib/src/pages/implementations/reader_fushi/mining.part.dart',
        ).readAsStringSync().replaceAll('\r\n', '\n'),
      );
      expect(mining, isNot(contains('whilePaused(')));
    });
  });

  group('BUG-2207：恢复在飞期间 10s 轮询不采样', () {
    test('_refreshProgress 首条门含 _restoreInFlight', () {
      final String body = _functionSource(
        corpus,
        '  Future<void> _refreshProgress() async {',
        '\n  }\n',
      );
      // 2026-11-10 歌词模式是独立模式：正文在歌词模式期间不采样，同一条门挡。
      const String gate =
          'if (_controller == null || _restoreInFlight || _lyrics.mode) return;';
      final int gateIdx = body.indexOf(gate);
      expect(gateIdx, isNonNegative, reason: '重载在飞时瞬态 atEnd 会把本章剩余计入');
      // 采样收在共用取样口 `_takeStableProgressSnapshot`（evaluateJavascript 在它里面）。
      final int sampleIdx = body.indexOf('await _takeStableProgressSnapshot(');
      expect(sampleIdx, isNonNegative, reason: '_refreshProgress 必须经共用取样口采样');
      expect(gateIdx, lessThan(sampleIdx), reason: '门必须在采样之前');
    });
  });

  group('BUG-2212：听书播放态每次 cue 推进喂空闲门', () {
    test('_onCueChanged 在歌词模式分支之前按 isPlaying touch', () {
      final String body = _functionSource(
        corpus,
        '  void _onCueChanged() {',
        '\n  }\n',
      );
      const String touch = 'if (controller.isPlaying) _studyClock.touch();';
      final int touchIdx = body.indexOf(touch);
      expect(touchIdx, isNonNegative, reason: '歌词模式没有滚动回传，听一小时只计 10 分钟');
      expect(touchIdx, lessThan(body.indexOf('if (_lyrics.mode) {')));
    });
  });

  group('BUG-2213：空闲门分钟数不在建时钟时快照', () {
    test('ensure 每次刷新 idleTimeout，构造期不传', () {
      final String body = _functionSource(
        corpus,
        '  StudyClock ensure() {',
        '\n  }\n',
      );
      expect(body, contains('clock.idleTimeout = _idleTimeout();'));
      final String create = _functionSource(
        corpus,
        'createClock: () => StudyClock(',
        'startMode:',
      );
      expect(create, isNot(contains('idleTimeout')));
      expect(
        corpus,
        contains('idleTimeout: () => appModel.prefsRepo.readingIdleTimeout,'),
      );
      expect(
        corpus,
        isNot(contains('idleTimeout: appModel.prefsRepo.readingIdleTimeout')),
      );
    });

    test('外观面板关闭时也刷一次', () {
      final String body = _functionSource(
        corpus,
        '  Future<void> _openReaderPanel(',
        '\n  }\n',
      );
      expect(body, contains('_studyClock.refreshIdleTimeout();'));
      expect(
        methodBody(corpus, 'void refreshIdleTimeout('),
        contains('_clock?.idleTimeout = _idleTimeout()'),
      );
    });
  });

  group('BUG-2210 / BUG-2211 / BUG-2217：StudyClock 内容账与起表形态', () {
    test('addChars / addPages 停表即丢、记账前先结算待定窗口', () {
      for (final String start in <String>[
        '  void addChars(int chars) {',
        '  void addPages(int pages) {',
      ]) {
        final String body = _functionSource(studyClock, start, '\n  }\n');
        expect(body, contains('!isRunning) return;'), reason: start);
        expect(body, contains('_settleBeforeContentAccount();'), reason: start);
      }
    });

    test('start 无条件重锚空闲基准', () {
      final String body = _functionSource(
        studyClock,
        '  void start() {',
        '\n  }\n',
      );
      expect(body, contains('_lastTouch = now;'));
      expect(body, isNot(contains('_lastTouch ??= now;')));
    });
  });

  group('BUG-2222：PDF 翻页记页数（2026-09-06 起走 ReadUnitLedger 翻走即计）', () {
    test('_onPageChanged 把页号单元交给账本，onCredit 按首次覆盖长度 addPages', () {
      final String body = _functionSource(
        pdf,
        '  void _onPageChanged(int? pageNumber) {',
        '\n  }\n',
      );
      expect(body, contains('_studyClock?.touch();'));
      expect(body, contains('_readLedger.arrive(pageIndex, pageIndex + 1);'));
      expect(pdf, contains('addPages(readUnitsLength('));
      expect(
        pdf,
        contains('retractPages(readUnitsLength('),
        reason: '回翻撤回（onRetract）必须对称接到 retractPages',
      );
      // 标量水位形态已废：跳 N 页只计跳走前那页，不再计 N 页。
      expect(pdf, isNot(contains('pdfPagesNewlyReached')));
      expect(pdf, isNot(contains('_sessionMaxPageIndex')));
    });

    test('关书三条路只停表 / 落盘，不结算站着的页（BUG-2264）', () {
      final String dispose = _functionSource(
        pdf,
        '  void dispose() {',
        '\n  }\n',
      );
      expect(
        dispose,
        contains('_studyClock?.detach();'),
        reason:
            'dispose 是同步的：停表必须走 detach（零 IO，攒下的写交给 '
            'ExitFlushRegistry.defer）；在 dispose 里直接落库 = 无人 await 的事务，'
            '与随后的 db.close() 互等',
      );
      expect(
        dispose.contains('_readLedger'),
        isFalse,
        reason: 'BUG-2264：关书不是翻走，dispose 不许把 leave 交给 detach 结算落地页',
      );
      for (final String forbidden in <String>[
        'unawaited(_flushPosition());',
        '_studyClock?.dispose();',
      ]) {
        expect(
          dispose.contains(forbidden),
          isFalse,
          reason: 'dispose 不得发起无人 await 的 DB 写：$forbidden',
        );
      }
      expect(
        dispose,
        contains('ExitFlushRegistry.instance.defer(_flushPosition);'),
      );
      // 进程退出登记 _flushForExit（只落盘）：桌面点 X 不触发 dispose。
      expect(
        pdf,
        contains('ExitFlushRegistry.instance.register(_flushForExit);'),
      );
      final String forExit = _functionSource(
        pdf,
        '  Future<void> _flushForExit() async {',
        '\n  }\n',
      );
      expect(forExit, contains('await _flushPosition();'));
      expect(
        forExit.contains('_readLedger'),
        isFalse,
        reason: '退出 / 退后台不是翻走（BUG-2264）；旧 settle 已删',
      );
      final String pop = _functionSource(
        pdf,
        '  Future<void> onSourcePagePop() async {',
        '\n  }\n',
      );
      expect(pop, contains('await _flushPosition();'));
      expect(
        pop.contains('_readLedger'),
        isFalse,
        reason: '关书那页此刻不结算（开关一次涨一次的根因就是这里的 leave）',
      );
      expect(
        '_readLedger.leave('.allMatches(pdf),
        isEmpty,
        reason: 'PDF 没有跳转入口：翻页 / 跳页都经 arrive 切单元，全文件零 leave',
      );
    });
  });
}

/// 从 [start] 标记切到其后的第一个 [end] 标记（与
/// `reader_stats_pure_duration_guard_static_test.dart` 同范式）。
String _functionSource(String source, String start, String end) {
  final int startIndex = source.indexOf(start);
  expect(startIndex, isNonNegative, reason: 'Missing start marker: $start');
  final int endIndex = source.indexOf(end, startIndex + start.length);
  expect(endIndex, isNonNegative, reason: 'Missing end marker: $end');
  return source.substring(startIndex, endIndex);
}
