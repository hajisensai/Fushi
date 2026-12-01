import 'dart:io';

import 'package:test/test.dart';
import '../helpers/reader_engine_sources.dart';

/// TODO-736 接线守卫（源码扫描）：锁住 B-1（样式重锚两阶段编排）/ B-3（settle 尾沿去抖）
/// 这两层确实**被接进真实路径**，且 _refreshProgress 的落库门控是「无条件落库」——
/// 旧 B-4（突降伪归零 readerProgressDropIsSpurious + 用户输入打点通道）已删（复核结论 b）。
///
/// settle 窗判据（250ms）与落库去重都在阅读位置机里，行为测在 fushi_engine
/// `test/epub/reading_position_machine_test.dart`；本守卫保证它们接进了真实路径且没
/// 退回错误模型。
void main() {
  final String navigation = File(
    'lib/src/pages/implementations/reader_fushi/navigation.part.dart',
  ).readAsStringSync();
  final String chrome = File(
    'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
  ).readAsStringSync();
  final String page = File(
    'lib/src/pages/implementations/reader_fushi_page.dart',
  ).readAsStringSync();
  final String webview = readReaderSources(
    dart: const <String>[
      'lib/src/pages/implementations/reader_fushi/webview.part.dart',
    ],
    engine: const <String>['install', 'wheel_paged'],
  );

  /// 切 [src] 里名为 [name] 的方法体（从签名到下一处 `\n  }` 顶层闭合）。
  String methodBody(String src, String signature) {
    final int idx = src.indexOf(signature);
    expect(idx, greaterThanOrEqualTo(0), reason: '找不到方法 $signature');
    final int end = src.indexOf('\n  }', idx);
    expect(end, greaterThan(idx), reason: '找不到方法 $signature 的体结尾');
    return src.substring(idx, end);
  }

  group('B-3：settle 尾沿去抖接进 _handleReaderScroll（在落库刷新之前）', () {
    test('_handleReaderScroll 把回传交给位置机，由它判 settle 窗；页面不自己采样', () {
      final String body = methodBody(
        navigation,
        'void _handleReaderScroll() {',
      );
      expect(
        body,
        contains('ScrollReported('),
        reason: '_handleReaderScroll 必须先经位置机判 settle 去抖窗',
      );
      expect(
        body.contains('_refreshProgress('),
        isFalse,
        reason:
            '采样只在位置机判「现在采」（ScrollSampleNow）之后——否则 reflow settle '
            '尾沿的归零 scroll 会先落库（B-3 顺序契约）',
      );
    });
  });

  group('落库门控：_refreshProgress 无条件落库（B-4 已删）', () {
    test('_refreshProgress 把样本交给位置机落库，且不再有 B-4 伪归零门控', () {
      final String body = methodBody(
        navigation,
        'Future<void> _refreshProgress() async {',
      );
      expect(
        body,
        contains('ViewportSampled('),
        reason: '_refreshProgress 必须把样本交给位置机（它排防抖落库）',
      );
      expect(
        body,
        isNot(contains('if (!spuriousDrop)')),
        reason:
            '旧 B-4 伪归零门控已删（复核结论 b：误伤惯性甩动到真章首）；'
            '落库现在无条件（reflow 归零由 _reanchorPending JS 不回传 + B-3 settle 窗双墙覆盖）',
      );
      expect(
        body,
        isNot(contains('readerProgressDropIsSpurious')),
        reason: 'readerProgressDropIsSpurious 已删，不得在 _refreshProgress 复活',
      );
      expect(
        body,
        isNot(contains('_lastUserInputAt')),
        reason: '用户输入打点通道已删，_refreshProgress 不得再读 _lastUserInputAt',
      );
    });

    test('readerProgressDropIsSpurious / _lastUserInputAt 全仓死符号已清', () {
      expect(
        page,
        isNot(contains('bool readerProgressDropIsSpurious(')),
        reason: 'readerProgressDropIsSpurious 纯函数定义已删',
      );
      expect(
        page,
        isNot(contains('_lastUserInputAt')),
        reason: '_lastUserInputAt 字段已删',
      );
      expect(
        webview,
        isNot(contains('onReaderUserInput')),
        reason: 'onReaderUserInput JS handler + 打点通道已删',
      );
      expect(
        webview,
        isNot(contains('_fushiNotifyUserInput')),
        reason: 'JS 侧 _fushiNotifyUserInput 输入打点 helper 已删',
      );
    });
  });

  group('B-1：样式重锚两阶段编排接进 _applyStylesLive', () {
    test('_applyStylesLive 调 _reanchorForStyleChange', () {
      expect(
        page,
        contains('_reanchorForStyleChange'),
        reason: '_applyStylesLive 必须走样式重锚编排',
      );
    });

    test('_reanchorForStyleChange 用样式专入口 + 编排 + 开 settle 窗', () {
      final int idx = chrome.indexOf('Future<void> _reanchorForStyleChange(');
      expect(idx, greaterThanOrEqualTo(0));
      final int end = chrome.indexOf('\n  }\n', idx);
      final String body = chrome.substring(idx, end < 0 ? chrome.length : end);
      expect(
        body,
        contains('runUiScaleReanchorOrchestration'),
        reason: '复用两阶段 begin→commit settle-aware 编排',
      );
      expect(
        body,
        contains('beginStyleReanchorInvocation'),
        reason: '用样式专用 begin 入口（不复用 appUiScale 那对）',
      );
      expect(
        body,
        contains('commitStyleReanchorInvocation'),
        reason: '用样式专用 commit 入口',
      );
      expect(
        body,
        contains('ReanchorKind.style'),
        reason: '门控走位置机的样式重锚门控（两模式都放行）',
      );
      expect(
        body,
        contains(_settleWindowOpened),
        reason: 'commit 完成须开 settle 窗供 B-3 去抖',
      );
    });
  });

  group('TODO-797 回归锁：恢复重锚 / appUiScale 重锚 commit 也武装 B-3（settle 窗）', () {
    // 根因：ea096d866 删 B-4 伪归零守卫时，论证「commit 清旗后的 settle 尾沿由 B-3 250ms 窗
    // 拦掉」只对样式重锚成立——恢复重锚（TODO-718）/ appUiScale 重锚（TODO-693）的 commit 从不
    // 开 settle 窗，故连续模式 reflow 归零 scroll 裸奔经 _handleReaderScroll 落库
    // progress≈0 → 滚动模式历史记录恒回章首（TODO-724 回归再现）。三条 reanchor-commit 路径
    // 必须统一武装 B-3 窗；撤掉任一打点 → 转红。
    String reanchorBody(String signature) {
      final int idx = chrome.indexOf(signature);
      expect(idx, greaterThanOrEqualTo(0), reason: '找不到 $signature');
      final int end = chrome.indexOf('\n  }\n', idx);
      return chrome.substring(idx, end < 0 ? chrome.length : end);
    }

    test('_reanchorContinuousAfterRestore 的 commit 开 settle 窗', () {
      final String body = reanchorBody(
        'Future<void> _reanchorContinuousAfterRestore() {',
      );
      expect(
        body,
        contains('commitUiScaleReanchorInvocation'),
        reason: '恢复重锚走 begin/commit 编排',
      );
      expect(
        body,
        contains(_settleWindowOpened),
        reason:
            'TODO-797：恢复重锚 commit 必须开 settle 窗，'
            '否则 settle 归零 scroll 裸奔落库 → 滚动模式历史恒回章首',
      );
    });

    test('_reanchorContinuousForUiScale 的 commit 开 settle 窗', () {
      final String body = reanchorBody(
        'Future<void> _reanchorContinuousForUiScale() {',
      );
      expect(
        body,
        contains('commitUiScaleReanchorInvocation'),
        reason: 'appUiScale 重锚走 begin/commit 编排',
      );
      expect(
        body,
        contains(_settleWindowOpened),
        reason:
            'TODO-797 sibling：appUiScale 重锚 commit 同样须开 settle 窗，'
            '否则缩放 settle 归零 scroll 裸奔落库 → 回章首',
      );
    });

    test('三条 reanchor-commit 路径全部武装 B-3（统一不可遗漏）', () {
      final int count = _settleWindowOpened.allMatches(chrome).length;
      expect(
        count,
        greaterThanOrEqualTo(3),
        reason: '恢复(718)/appUiScale(693)/样式(736) 三条 reanchor-commit 路径须各打点一次',
      );
    });
  });
}

/// 「程序化滚动发起、开 settle 窗」只有这一种写法：告诉阅读位置机。
const String _settleWindowOpened =
    '_dispatchPosition(ProgrammaticScrollIssued(now: DateTime.now()));';
