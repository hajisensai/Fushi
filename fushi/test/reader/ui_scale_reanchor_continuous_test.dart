import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

/// TODO-693：改 appUiScale（整体界面缩放）时，**连续/滚动模式**阅读位置被弹回章节开头。
///
/// 根因：连续模式阅读位置是裸 `window.scrollY`，没有分页模式的
/// `registerSnapScroll`/`lockRootViewport` 保护。FushiAppUiScale 用新 scale 重建两层
/// FittedBox/SizedBox → reader 子树（含 WebView 平台视图）box.size 过渡帧抖动 → 击穿
/// SetSizeDedup → native put_Bounds → WebView2 reflow 把 document scrollY 瞬时归 0；归零
/// 后连续模式无机制拉回，被章内 scroll 回传通道（onReaderScroll）当作真实滚动落库
/// progress≈0 → 弹回章首。
///
/// 修复（方案 D，镜像 setChromeInsets 的 `_reanchorPending` 串行契约，Dart 两阶段编排）：
/// reader 在 `ref.listen` 监听 `appUiScale` 变化 →（仅连续模式 + 门控通过）阶段 1 同步
/// 采样首个可见字符偏移并置 `_reanchorPending`（挡住 reflow 归零 scroll 污染落库）→
/// postFrame settle 后阶段 2 把锚滚回视口首边并清旗。
///
/// 门控真值表（缩放 / 恢复完成 / 样式三种重锚）在阅读位置机
/// `ReadingPositionState.mayReanchor`，行为测在 fushi_engine
/// `test/epub/reading_position_machine_test.dart`「重锚门控」组；JS 两阶段重锚原语 +
/// Dart 接线由本文件源码扫描守卫锁定，防回归。
///
/// TODO-697 item①：两阶段编排（门控→begin→intResult→postFrame→commit）的**运行时序列**
/// 由 `ui_scale_reanchor_continuous_runtime_test.dart` 真执行 [runUiScaleReanchorOrchestration]
/// 锁定（源码扫描对「调用仍在、顺序仍对」假绿）；本文件保留 JS/Dart 源码扫描守卫。
void main() {
  group('JS 守卫：连续模式两阶段重锚原语 + _reanchorPending 串行契约', () {
    late String js;
    late String continuousShell;

    setUpAll(() {
      js = maskCommentsAndScriptLines(
        File(
          'lib/src/reader/reader_pagination_scripts.dart',
        ).readAsStringSync().replaceAll('\r\n', '\n'),
      );
      continuousShell = _continuousShellJs(js);
    });

    /// 切出 `beginUiScaleReanchor: function() { ... }` 函数体，避免误命中别处。
    String beginBody() => methodBody(
      continuousShell,
      'beginUiScaleReanchor: function()',
      lexicon: SourceLexicon.js,
    );

    String commitBody() => methodBody(
      continuousShell,
      'commitUiScaleReanchor: function()',
      lexicon: SourceLexicon.js,
    );

    test('阶段1 beginUiScaleReanchor 先置 _reanchorPending 再暂存锚', () {
      final String body = beginBody();
      // 已有重锚在飞则让既有序列接管，不重复采样。
      expect(
        containsCodeLine(body, 'this._reanchorPending === true) return -1'),
        isTrue,
        reason:
            'begin 必须在已有重锚在飞时返回 -1（让 setChromeInsets/updatePageSize '
            '等既有序列接管，不重复采样/不抢旗）',
      );
      // 关键时序：采样首个可见字符 → 置旗 → 暂存锚。置旗必须发生（挡住 reflow 归零 scroll）。
      expect(
        containsCodeLine(body, 'getFirstVisibleCharOffset()'),
        isTrue,
        reason: 'begin 必须用 getFirstVisibleCharOffset 采样精确锚',
      );
      // BUG-493：置旗改走清旗单点 setter（_setReanchorPending，语义不变）。
      expect(
        containsCodeLine(body, 'this._setReanchorPending(true)'),
        isTrue,
        reason:
            'begin 必须置 _reanchorPending=true，否则 reflow 归零 scroll 会经 '
            'onReaderScroll 落库 progress≈0 弹回章首（TODO-693 根因）',
      );
      expect(
        containsCodeLine(body, 'this._uiScaleReanchorOffset = charOffset'),
        isTrue,
        reason: 'begin 必须暂存锚供 commit 阶段提交',
      );
      // 时序：置旗在暂存之前/同段，且无可用锚时早返回不置旗。
      final int idxOffsetInvalid = body.indexOf('charOffset < 0) return -1');
      final int idxSetPending = body.indexOf('this._setReanchorPending(true)');
      expect(
        idxOffsetInvalid,
        greaterThanOrEqualTo(0),
        reason: '无可用锚（caretRangeFromPoint 失败）必须早返回 -1，不置旗',
      );
      expect(
        idxOffsetInvalid,
        lessThan(idxSetPending),
        reason: '锚有效性检查必须在置旗之前，避免锚无效却把旗卡住',
      );
    });

    test('阶段2 commitUiScaleReanchor 滚回锚并在 finally 清旗', () {
      final String body = commitBody();
      // 仅当 begin 成功暂存了有效锚才提交，否则 no-op（绝不误清别处的 _reanchorPending）。
      expect(
        containsCodeLine(body, 'off === undefined || off < 0) return false'),
        isTrue,
        reason: 'commit 必须在无有效暂存锚时整体 no-op，绝不误清别处重锚旗',
      );
      // TODO-1229：commit 透传 begin 暂存的滚动位（<=0 章首区保位 hint，不弹回前导）。
      // BUG-2652：句尾锚只由恢复重锚（beginRestoreReanchor）带入，缩放入口为 undefined。
      expect(
        containsCodeLine(
          body,
          'this.scrollToCharOffset(off, this._uiScaleReanchorEnd, '
          'this._uiScaleReanchorScroll)',
        ),
        isTrue,
        reason: 'commit 必须把锚滚回视口首边并透传采到的滚动位（settle 后的真实位置）',
      );
      expect(
        containsCodeLine(body, 'this._uiScaleReanchorEnd = undefined'),
        isTrue,
        reason: 'commit 必须清暂存句尾锚，避免下次缩放误用恢复时的句尾',
      );
      // finally 清旗 + 清暂存，保证异常路径也不卡死 _reanchorPending（HBK-REG-004 同形）。
      expect(
        containsCodeLine(body, 'finally'),
        isTrue,
        reason: 'commit 必须在 finally 清旗，异常路径也不能卡死 _reanchorPending',
      );
      // BUG-493：清旗改走单点 setter（true→false 转换经 onReanchorSettled 通知 Dart 补刷进度）。
      expect(
        containsCodeLine(body, 'this._setReanchorPending(false)'),
        isTrue,
        reason: 'commit 必须清 _reanchorPending，否则后续滚动回传被永久挡住',
      );
      expect(
        containsCodeLine(body, 'this._uiScaleReanchorOffset = undefined'),
        isTrue,
        reason: 'commit 必须清暂存锚，避免下次缩放误用旧锚',
      );
      expect(
        containsCodeLine(body, 'this._uiScaleReanchorScroll = undefined'),
        isTrue,
        reason: 'commit 必须清暂存滚动位，避免下次缩放误用旧 hint',
      );
    });

    test('两阶段重锚只存在于连续模式 shell（分页 shell 无此原语）', () {
      // 分页模式有 snap/lock 保护，无需此重锚；原语应只出现在连续 shell。
      // 简化校验：beginUiScaleReanchor 在文件里只定义一次（连续 shell）。
      expect(
        'beginUiScaleReanchor: function()'.allMatches(js).length,
        1,
        reason: '两阶段重锚原语只应定义在连续模式 shell（分页模式无需）',
      );
    });

    test('invocation builder 用 typeof 守卫使分页模式整体 no-op', () {
      expect(
        containsCodeLine(
          js,
          "typeof window.fushiReader.beginUiScaleReanchor === 'function'",
        ),
        isTrue,
        reason:
            'beginUiScaleReanchorInvocation 必须 typeof 守卫——分页 shell 缺此函数，'
            '误调时整体 no-op 返回 -1',
      );
      expect(
        containsCodeLine(
          js,
          "typeof window.fushiReader.commitUiScaleReanchor === 'function'",
        ),
        isTrue,
        reason: 'commitUiScaleReanchorInvocation 必须 typeof 守卫',
      );
    });
  });

  group('Dart 守卫：ref.listen(appUiScale) 接线 + 两阶段先置旗后提交', () {
    late String src;

    setUpAll(() {
      src = maskCommentsAndScriptLines(readReaderPageSource());
    });

    test('build 用 ref.listen 监听 appUiScale 变化并调连续重锚', () {
      // 用 select 只监听 appUiScale 标量，避免 AppModel 任意字段变更都触发。
      expect(
        containsCodeLine(
          src,
          'appProvider.select((AppModel m) => m.appUiScale)',
        ),
        isTrue,
        reason: '必须用 ref.listen + select 只监听 appUiScale 标量变化（TODO-693）',
      );
      expect(
        containsCodeLine(src, '_reanchorContinuousForUiScale()'),
        isTrue,
        reason: 'appUiScale 变化必须触发 _reanchorContinuousForUiScale 重锚',
      );
    });

    test('_reanchorContinuousForUiScale 委托给 top-level 编排核心并绑入实例字段', () {
      // TODO-697：两阶段编排（门控→begin→intResult→postFrame→commit）已抽到 top-level
      // runUiScaleReanchorOrchestration（运行时序列由 *_runtime_test.dart 真执行锁定）。
      // 这里只静态守卫「方法把本 State 实例字段正确绑进编排回调」这层接线。
      // TODO-2527: `idx + 2000` 定长窗口换成花括号配对——方法体再长也不会漂出窗口，
      // 再短也不会把下一个方法的属性读进来。
      final String body = methodBody(
        src,
        'Future<void> _reanchorContinuousForUiScale()',
      );
      expect(
        containsCodeLine(body, 'runUiScaleReanchorOrchestration('),
        isTrue,
        reason:
            '方法必须委托给 top-level runUiScaleReanchorOrchestration（编排核心，'
            '运行时序列由 runtime 测试锁定）',
      );
      // 门控只由位置机判（缩放重锚：恢复在飞时不重锚）。
      expect(
        compactCode(body),
        contains(
          compactCode(
            'gateAllowed: _position.state.mayReanchor( ReanchorKind.uiScale,',
          ),
        ),
        reason: '缩放重锚必须把位置机的 uiScale 门控结果绑进 gateAllowed',
      );
      expect(
        containsCodeLine(body, 'controllerAvailable: _controller != null'),
        isTrue,
        reason: '必须把控制器存活绑进门控',
      );
      expect(
        containsCodeLine(
          body,
          'continuousMode: _settings?.isContinuousMode == true',
        ),
        isTrue,
        reason: '必须把连续模式绑进门控（分页模式抑制的来源）',
      );
      // begin / commit 回调必须绑各自的 invocation；postFrame 必须经 addPostFrameCallback。
      final int idxBegin = body.indexOf(
        'ReaderPaginationScripts.beginUiScaleReanchorInvocation()',
      );
      final int idxCommit = body.indexOf(
        'ReaderPaginationScripts.commitUiScaleReanchorInvocation()',
      );
      expect(
        idxBegin,
        greaterThan(0),
        reason: 'evalBegin 回调必须绑 beginUiScaleReanchorInvocation（同步采锚+置旗）',
      );
      expect(
        idxCommit,
        greaterThan(0),
        reason:
            'evalCommit 回调必须绑 commitUiScaleReanchorInvocation（settle 后滚回清旗）',
      );
      expect(
        containsCodeLine(body, 'addPostFrameCallback'),
        isTrue,
        reason:
            'schedulePostFrame 必须经 WidgetsBinding.addPostFrameCallback 等过渡帧 '
            'settle（box.size 是 FittedBox 逐帧过渡，沿用 _syncPageSize 的 settle 时机）',
      );
    });

    test(
      'top-level 编排 runUiScaleReanchorOrchestration 保留两阶段先后 + begin<0 早返回',
      () {
        // 编排核心的源码切片守卫：运行时序列已由 runtime 测试锁定，这里再静态确认
        // 「门控 → begin → intResult → charOffset<0 早返回 → postFrame → commit」骨架在源码里。
        final String body = methodBody(
          src,
          'Future<void> runUiScaleReanchorOrchestration(',
        );
        expect(
          containsCodeLine(body, 'if (!gateAllowed)'),
          isTrue,
          reason:
              '编排核心必须先过调用方注入的门控结果 gateAllowed（TODO-718：不再硬编码'
              '单一门控函数，缩放/恢复两路径各传自己的门控真值表）',
        );
        final int idxBegin = body.indexOf('await evalBegin()');
        final int idxIntResult = body.indexOf(
          'ReaderPaginationScripts.intResult(begin)',
        );
        final int idxEarlyReturn = body.indexOf('if (charOffset < 0) return');
        final int idxPostFrame = body.indexOf('schedulePostFrame(');
        final int idxCommit = body.indexOf('await evalCommit()');
        expect(
          idxBegin,
          greaterThan(0),
          reason: '必须 await evalBegin（阶段1 同步采锚置旗）',
        );
        expect(
          idxIntResult,
          greaterThan(idxBegin),
          reason: '必须在 begin 之后用 intResult 解析 JS 结果（含字符串 "-1"）',
        );
        expect(
          idxEarlyReturn,
          greaterThan(idxIntResult),
          reason: 'begin<0（无锚/已有重锚在飞）必须早返回，跳过 postFrame/commit，不误清旗',
        );
        expect(
          idxPostFrame,
          greaterThan(idxEarlyReturn),
          reason: 'postFrame 调度必须发生在 begin<0 早返回之后',
        );
        expect(
          idxCommit,
          greaterThan(idxPostFrame),
          reason: 'commit 必须在 schedulePostFrame 回调内（settle 之后）',
        );
      },
    );
  });

  group('TODO-718 Dart 守卫：_onRestoreComplete 归零前采锚 + 恢复重锚接线', () {
    late String src;

    setUpAll(() {
      src = maskCommentsAndScriptLines(readReaderPageSource());
    });

    test('_onRestoreComplete 在首发 _refreshProgress() 之前采锚', () {
      // 要求①③：采锚必须在 reflow 归零前。归零发生在恢复完成后的 settle 帧，
      // _refreshProgress() 会把（被归零冲掉的）progress 落库——故采锚+置旗必须在它之前，
      // 置旗后 webview 守卫挡住归零 scroll 不回传，_refreshProgress 读到恢复后正确位置。
      // 「恢复态已离开」由位置机保证：RestoreSucceeded 只在恢复落定后发出（机测）。
      final String body = methodBody(
        src,
        'void _onRestoreComplete({required bool revealed})',
      );
      final int idxReanchor = body.indexOf(
        '_reanchorContinuousAfterRestore();',
      );
      final int idxRefresh = body.indexOf('_refreshProgress();');
      final int idxStartPoll = body.indexOf('_startProgressPoll();');
      expect(idxReanchor, isNonNegative);
      expect(
        idxRefresh,
        greaterThan(idxReanchor),
        reason: '采锚之后才轮到 _refreshProgress()（置旗已挡住归零，读到正确位置）',
      );
      expect(idxStartPoll, greaterThan(idxReanchor));
    });

    test('_reanchorContinuousAfterRestore 委托编排核心并绑恢复完成门控', () {
      final String body = methodBody(
        src,
        'Future<void> _reanchorContinuousAfterRestore()',
      );
      expect(
        containsCodeLine(body, 'runUiScaleReanchorOrchestration('),
        isTrue,
        reason: '恢复重锚必须复用 top-level 编排核心（同 693 两阶段序列）',
      );
      // 要求②：恢复完成路径用位置机的 restore 门控（不看恢复在飞——本路径恰在恢复
      // 刚落定那一刻），绝不复用 uiScale 门控。
      expect(
        compactCode(body),
        contains(
          compactCode(
            'gateAllowed: _position.state.mayReanchor( ReanchorKind.restore,',
          ),
        ),
        reason: '恢复重锚必须绑位置机的 restore 门控（要求②）',
      );
      expect(
        body.contains('ReanchorKind.uiScale'),
        isFalse,
        reason: '恢复重锚不得复用含恢复在飞早返回的 uiScale 门控',
      );
      // BUG-2652：begin 取恢复自己的精确字符锚（beginRestoreReanchorInvocation），不再现场
      // 采样——iOS 原地换章后视口头几帧瞬时读 0，采到的是章首。commit 仍与缩放重锚共用。
      final int idxBegin = body.indexOf(
        'ReaderPaginationScripts.beginRestoreReanchorInvocation()',
      );
      final int idxCommit = body.indexOf(
        'ReaderPaginationScripts.commitUiScaleReanchorInvocation()',
      );
      expect(
        idxBegin,
        greaterThan(0),
        reason: 'evalBegin 必须绑 beginRestoreReanchorInvocation（取恢复锚+置旗）',
      );
      expect(
        body.contains(
          'ReaderPaginationScripts.beginUiScaleReanchorInvocation()',
        ),
        isFalse,
        reason: '恢复重锚不得再现场采样视口（BUG-2652）',
      );
      expect(
        idxCommit,
        greaterThan(0),
        reason: 'evalCommit 必须绑 commitUiScaleReanchorInvocation（settle 后滚回清旗）',
      );
      expect(
        containsCodeLine(body, 'addPostFrameCallback'),
        isTrue,
        reason: 'schedulePostFrame 必须经 addPostFrameCallback 等 settle 时机',
      );
      expect(
        containsCodeLine(
          body,
          'continuousMode: _settings?.isContinuousMode == true',
        ),
        isTrue,
        reason: '必须把连续模式绑进门控（分页抑制来源）',
      );
    });
  });
}

/// 从**掩码后**的 `reader_pagination_scripts.dart` 里切出连续模式 shell 的 JS 语料。
///
/// [methodBody] 的 [SourceLexicon.js] 只能扫纯 JS：直接对 Dart 文件用 JS 词法，
/// `'''` 会被读成「空串 + 新串」，三引号里的花括号被当成串内容抹掉、配对跑偏。
/// 先按 Dart 侧稳定标记切出 JS blob，再在里面用 JS 词法配对函数体。
String _continuousShellJs(String maskedSource) {
  const String start = 'window.__fushiShells.continuous = function(C) {';
  const String end = '</script>';
  final int startIndex = maskedSource.indexOf(start);
  expect(startIndex, isNonNegative, reason: '找不到连续模式 shell 起点：$start');
  final int endIndex = maskedSource.indexOf(end, startIndex + start.length);
  expect(endIndex, greaterThan(startIndex), reason: '找不到连续模式 shell 终点：$end');
  return maskedSource.substring(startIndex, endIndex);
}
