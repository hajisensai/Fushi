// 首页首帧的启动清理挂点（#3722 c08 / c15 遗留）。
//
//  - gap-scanner-10：以前的进程在扫描中途被杀留下的临时来源行 / 临时目录，以前要等
//    下一次任意来源扫描才清；现在首帧清一次，且排在启动自动扫描之前。
//  - BUG-4813：旧版本留下的制卡队列 done 行，以前挂在两个读入口里当副作用；现在挪回
//    首页启动处，读方法不再删行（行为由 web_mine_queue_store_test 钉着）。
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart' show DartSource;

void main() {
  final DartSource homeAst = DartSource.library(
    'lib/src/pages/implementations/home_page.dart',
  );

  test('initState 的首帧回调走启动清理再自动扫描', () {
    final String init = homeAst.bodyCode('initState', owner: '_HomePageState');
    expect(init, contains('unawaited(_startupCleanupThenAutoScan())'));
    expect(
      init,
      isNot(contains('_sourceAutoScan.trigger(SourceAutoScanTrigger.startup)')),
      reason: '启动自动扫描只能在清扫之后由 _startupCleanupThenAutoScan 发起',
    );
  });

  test('清扫在自动扫描之前 await，旧 done 行也在这里清', () {
    final String cleanup = homeAst.bodyCode(
      '_startupCleanupThenAutoScan',
      owner: '_HomePageState',
    );
    final int sweep = cleanup.indexOf('await sweepSourceScanLeftoversOnce(');
    final int scan = cleanup.indexOf(
      'await _sourceAutoScan.trigger(SourceAutoScanTrigger.startup)',
    );
    expect(sweep, isNonNegative);
    expect(scan, greaterThan(sweep));
    expect(cleanup, contains('.sweepLegacyDone()'));
  });

  test('读入口不再带 done 行清扫副作用', () {
    final DartSource storeAst = DartSource.library(
      'lib/src/mining/web_mine_queue_store.dart',
    );
    final DartSource queueAst = DartSource.library(
      'lib/src/mining/video_mine_queue.dart',
    );
    expect(
      storeAst.bodyCode('pendingBookUids', owner: 'WebMineQueueStore'),
      isNot(contains('sweepLegacyDone')),
    );
    final String queueCode = queueAst.units.map(queueAst.code).join('\n');
    expect(queueCode, isNot(contains('sweepLegacyDone();')));
  });
}
