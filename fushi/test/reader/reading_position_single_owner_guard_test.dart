import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

/// 阅读位置只有一个所有者：`ReadingPositionMachine`（fushi_engine
/// `lib/epub/reading_position_machine.dart`）。
///
/// 以前位置散在页面的十几个可写字段里（开书起点、恢复锚、实时进度、上次落库值、
/// 导航代际、恢复在飞旗、内容就绪旗、settle 时间戳、滚动采样在飞 / 节流……），由
/// 恢复、导航、重锚、跟读、滚动、退出 flush 各自去写，漏一处就是一类 bug（恢复锚
/// 停在章首被重建写回、旧代回执清掉新代的恢复旗、某条重锚漏开 settle 窗……）。
///
/// 现在页面只持有一台位置机，位置相关的状态只有只读视图；任何改变位置、恢复态、内容
/// 就绪的动作都是经 `_dispatchPosition` 发事件、执行它返回的效果。本守卫钉住：
/// 1. 旧的镜像字段 / 旁路 helper 不得回来；
/// 2. 位置机只经 `_dispatchPosition` 驱动，页面里只有一台、不可替换；
/// 3. 位置视图是只读 getter（编译器保证没有别处能写）；
/// 4. `reader_positions` 只有一个写口 `_persistPosition(ReadingAnchor)`，它的参数只来自
///    位置机（防抖的 `PersistScheduled` 与退出 flush 的 `flushAnchor`）。
void main() {
  final String corpus = readReaderPageSource();
  final String code = maskComments(corpus);

  test('旧的位置镜像字段与旁路 helper 不得回来', () {
    for (final String stale in <String>[
      // 开书起点 / 恢复锚 / 实时进度 / 上次落库的镜像。
      '_initialProgress',
      '_initialCharOffset',
      '_initialCharOffsetEnd',
      '_initialFragment',
      '_lastProgressSection',
      '_lastProgressValue',
      '_lastProgressCharOffset',
      '_lastSavedSection',
      '_lastSavedProgress',
      // 恢复态 / 代际 / 就绪的可写旗。
      '_isNavigatingToChapter',
      '_restoreExpectedGeneration',
      '_contentReadyTimer',
      '_contentReadyDeadline',
      // settle 窗与滚动采样的散落状态。
      '_reanchorClearedAt',
      '_scrollProgressInFlight',
      '_scrollProgressPending',
      '_scrollProgressThrottleTimer',
      '_lastScrollProgressAt',
      // 旁路写入 / 收尾 helper。
      '_advanceNavigationGeneration',
      '_adoptLiveProgressAsRestoreAnchor',
      '_debouncedSavePosition',
      '_startContentReadyTimeout',
      '_clearContentReadyTimeout',
      '_abortStalledRestore',
      '_failNavigation',
      '_refreshProgressFromScroll',
      // 搬进位置机的判据函数。
      'readerScrollProgressRefreshAllowed',
      'readerUiScaleReanchorAllowed',
      'readerRestoreReanchorAllowed',
      'readerStyleReanchorAllowed',
      'readerScrollWithinReanchorSettle',
      'kReaderReanchorSettleMs',
      'contentReadyTimeoutDeadline',
      'isCurrentReaderRestoreCompletion',
    ]) {
      expect(containsIdentifier(code, stale), isFalse, reason: stale);
    }
  });

  test('页面只有一台位置机，只经 _dispatchPosition 驱动', () {
    expect(
      'ReadingPositionMachine('.allMatches(code),
      hasLength(1),
      reason: '一个页面一台位置机',
    );
    expect(
      containsCodeLine(
        code,
        'final ReadingPositionMachine _position = ReadingPositionMachine();',
      ),
      isTrue,
      reason: '位置机字段 final：不得整台换掉绕开状态转移',
    );
    expect(
      '_position.dispatch('.allMatches(code),
      hasLength(1),
      reason: '只有 _dispatchPosition 能发事件（它负责执行全部效果）',
    );
    final String dispatch = methodBody(
      code,
      'List<ReadingPositionEffect> _dispatchPosition(',
    );
    expect(containsCodeLine(dispatch, '_position.dispatch(event);'), isTrue);
  });

  test('位置视图是位置机状态的只读 getter', () {
    for (final String view in <String>[
      'int get _currentChapter => _position.state.section;',
      'int get _navigateGeneration => _position.state.generation;',
      'bool get _restoreInFlight => _position.state.restoreInFlight;',
      'bool get _readerContentReady => _position.state.contentReady;',
      'bool get _hasEverLoaded => _position.state.everReady;',
    ]) {
      expect(containsCodeLine(code, view), isTrue, reason: view);
    }
    for (final String name in <String>[
      '_currentChapter',
      '_navigateGeneration',
      '_restoreInFlight',
      '_readerContentReady',
      '_hasEverLoaded',
    ]) {
      expect(
        RegExp(
          '${RegExp.escape(name)}\\s*(\\+\\+|--|[-+*/]?=(?![=>]))',
        ).hasMatch(code),
        isFalse,
        reason: '$name 不得被赋值',
      );
      expect(
        RegExp('(\\+\\+|--)${RegExp.escape(name)}').hasMatch(code),
        isFalse,
        reason: '$name 不得被自增 / 自减',
      );
    }
  });

  test('reader_positions 只有一个写口，参数只来自位置机', () {
    expect(
      'ReaderPositionRepository('.allMatches(code),
      hasLength(2),
      reason: '开书读一次（findByBookUid）+ _persistPosition 写一次',
    );
    final String persist = methodBody(
      code,
      'Future<void> _persistPosition(ReadingAnchor anchor) async',
    );
    expect(containsCodeLine(persist, 'await repo.save('), isTrue);
    expect(
      containsCodeLine(
        persist,
        '_dispatchPosition(PersistIssued(anchor: anchor));',
      ),
      isTrue,
      reason: '落库后告诉位置机，去重判据（上次落库值）只在位置机里',
    );
    expect(
      RegExp(r'\.save\(\s*bookUid:').allMatches(code),
      hasLength(1),
      reason: '阅读器里不得再出现第二处位置写库',
    );
    final List<String> callers = RegExp(r'_persistPosition\(([^)]*)\)')
        .allMatches(code)
        .map((Match m) => m.group(1)!.trim())
        .where((String arg) => arg != 'ReadingAnchor anchor')
        .toList();
    expect(callers, <String>['anchor', 'anchor']);
    expect(
      containsCodeLine(
        methodBody(code, 'void _schedulePositionPersist(ReadingAnchor anchor)'),
        '_persistPosition(anchor);',
      ),
      isTrue,
    );
    expect(
      compactCode(methodBody(code, 'Future<void> _flushPosition() async')),
      contains(
        compactCode(
          'final ReadingAnchor? anchor = _position.state.flushAnchor; '
          'if (anchor == null) return; await _persistPosition(anchor);',
        ),
      ),
    );
    expect(
      compactCode(
        methodBody(code, 'List<ReadingPositionEffect> _dispatchPosition('),
      ),
      contains(
        compactCode(
          'case PersistScheduled(:final ReadingAnchor anchor): '
          '_schedulePositionPersist(anchor);',
        ),
      ),
    );
    expect(
      '_schedulePositionPersist('.allMatches(code),
      hasLength(2),
      reason: '定义 + PersistScheduled 一处',
    );
  });
}
