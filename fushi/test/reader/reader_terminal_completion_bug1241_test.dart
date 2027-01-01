import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../helpers/reader_engine_sources.dart';
import '../helpers/source_mask.dart';

void main() {
  test('all reader engines expose a physical terminal predicate', () {
    final String paged = readerEngineModeJs(ReaderViewMode.paginated);
    final String continuous = readerEngineModeJs(ReaderViewMode.continuous);
    final String vn = readerEngineModeJs(ReaderViewMode.vn);

    expect(
      paged,
      contains('this.getPagePosition(context) >= metrics.maxScroll - 1'),
      reason: '分页末页必须读 terminal clamp，不能用首字符分数猜 99.9%',
    );
    expect(
      continuous,
      contains('root.scrollTop >= maxY - 1'),
      reason: '连续横排必须读物理滚动终点',
    );
    expect(
      continuous,
      contains('Math.abs(window.scrollX || root.scrollLeft || 0) >= maxX - 1'),
      reason: '连续竖排必须兼容 vertical-rl 的负 scrollX',
    );
    expect(
      vn,
      contains('this.currentScreenIndex >= this.screens.length - 1'),
      reason: 'VN 完成态必须以末屏索引为准',
    );
  });

  test('host clamps only a physical terminal snapshot to total', () {
    final String webview = readReaderSources(engine: const <String>['install']);
    // isAtEnd 是宿主契约（core 的 R.INTERFACE，boot 前核对），直接调。
    expect(webview, contains('var atEnd = r.isAtEnd();'));
    expect(
      webview,
      contains('var read = atEnd ? total : Math.round(p * total);'),
      reason: '只有真实末端变 100%，中间页仍保留原字符级进度',
    );
    // BUG-3429 的「持几何锚时报锚」：末端也报锚的字符偏移（下次恢复回到读的那个字），
    // 但进度与终点只在非末端改写，末端的 total 钳位不得被锚覆盖。
    expect(
      compactCode(webview),
      contains(
        compactCode('''
    if (held >= 0 && held !== off) {
      off = held;
      if (!atEnd) {
        read = r.exploredCharsThroughCharOffset(held);
        end = -1;
      }
    }
'''),
      ),
      reason: '持锚改写进度只许发生在非末端，真实末页仍报 100%',
    );
    expect(
      webview,
      contains("return mediaAtEnd ? '1,1,-1' : '';"),
      reason: '纯图片末章也必须在真实末页生成完成快照，不能永远停在 fallback UI',
    );
  });
}
