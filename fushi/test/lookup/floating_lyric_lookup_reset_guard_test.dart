import 'package:analyzer/dart/ast/ast.dart';

import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-578 / TODO-1268 — 桌面悬浮字幕点词的程序化入口 [GlobalLookupController.lookupText]
/// 必须在进入 `_lookupExternal` 之前 **await 一次 `hide(notify:false)` 前置复位**，与全局
/// 热键 `_onHotKey` 的 TODO-1079(D) 前导复位对齐。
///
/// 真机根因：热键路径靠异步选区抓取的长让路让覆盖窗 hide→show 过渡与 host content-ready
/// 门在渲染前沉降；悬浮字幕点词零让路 + 快速连点，踩踏共享 reveal 状态，`overlaySize` 从不
/// 发出、覆盖窗只走 READY-SAFETY 空白兜底（点词“没有出现查词窗口”）。补上 await 前置 hide
/// 后，两条触发前导一致。覆盖窗真弹出依赖 native WebView2，headless 测不了，故本卷用源码
/// 扫描钉住这条时序契约防回归。
void main() {
  final DartSource controller = DartSource.library(
    'lib/src/lookup/global_lookup_controller.dart',
  );
  final FunctionBody body = controller.body('_lookupTextRouted');
  final Expression route = callsNamed(
    controller.body('lookupText'),
    'runWithRoute',
  ).single;
  test('lookupText 在 _lookupExternal 前 await 一次 hide(notify:false) 复位', () {
    expect(
      callsNamed(route, '_lookupTextRouted'),
      hasLength(1),
      reason: 'lookupText 必须在确定的路由上下文里跑实现',
    );
    expect(route.toSource(), startsWith('GlobalLookupChannel.runWithRoute('));
    final int hideAt = singleStatement(
      body,
      'await GlobalLookupChannel.hide(notify: false);',
    ).offset;
    final int externalAt = callsNamed(body, '_lookupExternal').single.offset;
    expect(
      externalAt,
      greaterThan(hideAt),
      reason: '前置 hide 复位必须在 _lookupExternal 之前',
    );
  });

  test('前置复位用 notify:false（不被当成用户关窗 TODO-1233）', () {
    for (final Expression call in callsNamed(body, 'hide')) {
      expect(
        namedArgumentOf(call, 'notify')?.toSource(),
        'false',
        reason: 'lookupText 内的 hide 复位必须 notify:false',
      );
    }
  });
}
