import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show parseReaderStableProgressDetails;

import '../helpers/source_guard.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

/// BUG-213：章内原生滚动进度不更新（用户：「章内滚动进度不会动，只有到下一章了
/// 进度才会更新一次」）。
///
/// 根因：章内进度 UI 字段只在 `_refreshProgress()` 里写，而原生滚动（连续模式 window
/// 滚动 / 分页模式触摸·trackpad·键盘箭头落 body 的原生滚动）此前没有任何刷新通道，要
/// 等 10s 轮询或翻章才更新一次。修复给两模式共享的 setup 脚本挂一条统一 scroll → Dart
/// 通道（`onReaderScroll`）；BUG-380 后改为 rAF 节流（边滑边回传）+ 尾沿补一发，
/// Dart 侧把回传交给阅读位置机（`ScrollReported`），由它判门控 / 在飞合并 / 50ms
/// 节流，判「现在采」时走 `_runScrollSample()` 调 `_refreshProgress()`，进度边滑边
/// 实时更新而不是只在滑停后跳一下。
///
/// 门控 / 合并 / 节流的真值表是位置机的行为测（fushi_engine
/// `test/epub/reading_position_machine_test.dart`「滚动采样」组）；JS 通道与 Dart
/// 接线由本文件的源码扫描守卫锁定，防回归。
void main() {
  group('parseReaderStableProgressDetails（stable 进度结果解析）', () {
    test('解析稳定进度和精确 charOffset', () {
      final snapshot = parseReaderStableProgressDetails('"250,1000,345"');

      expect(snapshot, isNotNull);
      expect(snapshot!.progress, 0.25);
      expect(snapshot.charOffset, 345);
    });

    test('稳定章首 0 是合法用户位置，不被一刀切禁掉', () {
      final snapshot = parseReaderStableProgressDetails('0,1000,0');

      expect(snapshot, isNotNull);
      expect(snapshot!.progress, 0.0);
      expect(snapshot.charOffset, 0);
    });

    test('BUG-1241 末页钳位结果解析为精确完成态', () {
      final snapshot = parseReaderStableProgressDetails('"1000,1000,900"');

      expect(snapshot, isNotNull);
      expect(snapshot!.progress, 1.0);
      expect(snapshot.charOffset, 900, reason: '完成态钳到 100% 时仍保留真实末页字符锚供恢复');
    });

    test('未 settle / 空结果不生成可保存快照', () {
      expect(parseReaderStableProgressDetails(null), isNull);
      expect(parseReaderStableProgressDetails(''), isNull);
      expect(parseReaderStableProgressDetails('0,0,0'), isNull);
      expect(parseReaderStableProgressDetails('not-progress'), isNull);
    });

    test('四段协议 current,total,start,end：第四段 = 可见区间终点（ReadUnitLedger）', () {
      final snapshot = parseReaderStableProgressDetails('"250,1000,345,812"');

      expect(snapshot, isNotNull);
      expect(snapshot!.progress, 0.25);
      expect(snapshot.charOffset, 345);
      expect(snapshot.charOffsetEnd, 812);
    });

    test('三段输入向后兼容：终点缺省 -1（调用方不 arrive）', () {
      expect(
        parseReaderStableProgressDetails('250,1000,345')!.charOffsetEnd,
        -1,
      );
      expect(parseReaderStableProgressDetails('250,1000')!.charOffset, -1);
      expect(parseReaderStableProgressDetails('250,1000')!.charOffsetEnd, -1);
    });

    test('第四段非法 / JS 显式 -1 → -1，不影响前三段', () {
      final snapshot = parseReaderStableProgressDetails('250,1000,345,x');
      expect(snapshot!.charOffset, 345);
      expect(snapshot.charOffsetEnd, -1);
      expect(
        parseReaderStableProgressDetails('1000,1000,900,-1')!.charOffsetEnd,
        -1,
      );
    });
  });

  // TODO-2527：本组四个窗口原来全是**定长字符窗口**（`idx + 700` / `+2700` / `+1400`
  // / `+3200`），注释里已经写着「窗口放宽到 2700 / 1400」——那正是定长窗口塌掉时的
  // 典型补丁史：函数体一长，被守的那一项就漂出窗口，守卫凭空变假。而且窗口从**原始**
  // 语料切，`requestAnimationFrame` / `_refreshProgress()` / `throttleMs` 这些串本来
  // 就写在生产注释里（reader 合并语料 37% 是注释），把实现删光只留注释照样绿。
  // 现在：语料先掩码，窗口由花括号配对给出（Dart 侧 methodBody，JS 侧 JS 词法）。
  group('源码守卫：章内滚动进度回传通道存在（防回归）', () {
    late String src;
    late String engineJs;

    setUpAll(() {
      src = maskCommentsAndScriptLines(readReaderPageSource());
      engineJs = _engineJs(src);
    });

    test('setup 脚本注册 window+document scroll 监听并回传 onReaderScroll', () {
      // 通道必须挂在两模式共享的 setup 脚本里（_buildReaderSetupScript），且对 window
      // 与 document 都监听（覆盖连续模式 window 滚动 + 分页模式 body 内部滚动）。
      // TODO-718：第二参传 isUserDriven（最近真实用户输入驱动），故匹配前缀不含闭括号。
      expect(
        containsCodeLine(src, "callHandler('onReaderScroll'"),
        isTrue,
        reason: 'scroll reporter 必须经 callHandler 把进度回传 Dart',
      );
      expect(
        containsCodeLine(
          src,
          "window.addEventListener('scroll', _onReaderScrollEvent",
        ),
        isTrue,
        reason: '必须监听 window scroll（连续模式 window 原生滚动）',
      );
      expect(
        containsCodeLine(
          src,
          "document.addEventListener('scroll', _onReaderScrollEvent",
        ),
        isTrue,
        reason: '必须监听 document scroll capture（分页模式 body 内部滚动）',
      );
    });

    test('BUG-380：回传通道是 rAF 节流（边滑边回传）+ 尾沿补一发，且抑制重锚瞬态', () {
      expect(containsCodeLine(src, 'requestAnimationFrame'), isTrue);
      // rAF 节流：滑动中每个动画帧最多回传一次（合并同帧多次 scroll 事件），进度边滑
      // 边实时跟随。锁住「rAF 在飞时不再排新 rAF」这个节流不变量——若回退成纯尾沿
      // 去抖（每次都 clearTimeout 推后定时器、滑动期间不回传），下面的断言会转红。
      final String handler = methodBody(
        engineJs,
        'function _onReaderScrollEvent()',
        lexicon: SourceLexicon.js,
      );
      expect(
        containsCodeLine(handler, 'if (!_progressScrollRaf) {'),
        isTrue,
        reason: 'rAF 节流：在飞期不再排新 rAF，滑动中按帧回传（不是纯尾沿去抖）',
      );
      expect(
        containsCodeLine(handler, '_reportReaderScroll();'),
        isTrue,
        reason: 'rAF 回调里必须直接回传，让进度边滑边更新',
      );
      // 尾沿补一发：滑停后短延时再回传一次最终位置（rAF 节流不保证捕捉到静止帧）。
      expect(
        containsCodeLine(handler, '_progressScrollTimer'),
        isTrue,
        reason: '尾沿补发必须有 timer 变量',
      );
      expect(
        containsCodeLine(handler, '}, 120);'),
        isTrue,
        reason: '尾沿补发延时（120ms）回传最终静止位置',
      );
      expect(
        containsCodeLine(handler, 'clearTimeout(_progressScrollTimer)'),
        isTrue,
        reason: '新滚动须重置尾沿补发 timer',
      );
      // 防回归：滑动期间不得只靠尾沿（旧 bug 是 rAF 内再套 setTimeout 200ms 纯去抖）。
      expect(
        containsCodeLine(handler, '}, 200);'),
        isFalse,
        reason: 'BUG-380：不得回退成「rAF 内套 200ms 纯尾沿去抖」(滑动中不回传)',
      );
      expect(
        containsCodeLine(src, 'r._reanchorPending === true) return'),
        isTrue,
        reason: '程序化重锚期（_reanchorPending）必须跳过回传，避免恢复/重排瞬态误触发',
      );
    });

    test('Dart 注册 onReaderScroll handler 并把回传交给位置机', () {
      expect(
        containsCodeLine(src, "handlerName: 'onReaderScroll'"),
        isTrue,
        reason: '必须注册 onReaderScroll JS handler',
      );
      expect(containsCodeLine(src, '_handleReaderScroll('), isTrue);
      final String body = methodBody(src, 'void _handleReaderScroll()');
      expect(
        containsCodeLine(body, 'ScrollReported('),
        isTrue,
        reason: '要不要采、什么时候采只由位置机判（ScrollReported）',
      );
      expect(
        containsIdentifierCall(body, '_refreshProgress'),
        isFalse,
        reason: '回传不得绕过位置机直接采样',
      );
    });

    test('BUG-380/卡死：采样由位置机效果驱动（在飞合并 + 50ms 节流尾沿）', () {
      final String dispatch = methodBody(
        src,
        'List<ReadingPositionEffect> _dispatchPosition(',
      );
      expect(
        containsCodeLine(dispatch, 'case ScrollSampleNow():'),
        isTrue,
        reason: '位置机判「现在采」才采',
      );
      expect(containsCodeLine(dispatch, '_runScrollSample();'), isTrue);
      // 节流尾沿：位置机给出补采时刻，页面只起计时器、到点交回位置机。
      expect(
        containsCodeLine(dispatch, '_scrollSampleThrottleTimer = Timer('),
        isTrue,
        reason: '节流尾沿 timer 必须存在（保证停止后最终位置被刷到）',
      );
      expect(containsCodeLine(dispatch, 'ScrollThrottleElapsed('), isTrue);
      final String run = methodBody(src, 'void _runScrollSample()');
      expect(
        containsCodeLine(run, '_refreshProgress().whenComplete('),
        isTrue,
        reason: '采样完成后告诉位置机（ScrollSampleFinished），由它决定补采',
      );
      expect(containsCodeLine(run, 'ScrollSampleFinished('), isTrue);
    });

    test('刷新进度必须走 stableProgressInvocation，避免恢复/重锚瞬态 0 落库', () {
      // _refreshProgress 经共用取样口 `_takeStableProgressSnapshot` 采样；走不走
      // stable gate 看的是取样口里发给 WebView 的那段脚本。
      expect(
        containsCodeLine(
          methodBody(src, 'Future<void> _refreshProgress() async'),
          'await _takeStableProgressSnapshot(',
        ),
        isTrue,
        reason: '_refreshProgress 必须经共用取样口采样',
      );
      final String body = methodBody(
        src,
        '_takeStableProgressSnapshot(String errorSource) async',
      );
      expect(
        containsCodeLine(
          body,
          'ReaderPaginationScripts.stableProgressInvocation()',
        ),
        isTrue,
        reason:
            '恢复完成和滚动回传复用 _refreshProgress；这里必须走 stable '
            'gate，_reanchorPending 时返回 null，不能直接读瞬态 progress=0',
      );
      expect(
        containsCodeLine(body, "source: 'window.fushiProgressDetails()'"),
        isFalse,
        reason: '裸 fushiProgressDetails 会绕过 _reanchorPending/settled gate',
      );
    });
  });
}

/// 从**掩码后**的合并语料里切出注入 WebView 的引擎脚本（三引号 JS 语料）。
///
/// 需要单独切一刀是因为 [methodBody] 的 [SourceLexicon.js] 只能扫纯 JS：直接对整份
/// Dart 语料用 JS 词法，会把 `'''` 读成「空串 + 新串」，三引号里的花括号被当成串内容
/// 抹掉，配对当场跑偏。先按 Dart 侧的稳定标记把 JS blob 切出来，再在里面用 JS 词法
/// 配对函数体。两个标记都是代码本体，掩码后仍在。
String _engineJs(String maskedSource) {
  const String start = 'window.__fushiEngine = {';
  const String end = r'$longPressDragJs';
  final int startIndex = maskedSource.indexOf(start);
  expect(startIndex, isNonNegative, reason: '找不到注入引擎脚本起点：$start');
  final int endIndex = maskedSource.indexOf(end, startIndex + start.length);
  expect(endIndex, greaterThan(startIndex), reason: '找不到注入引擎脚本终点：$end');
  return maskedSource.substring(startIndex, endIndex);
}
