import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_cover_block_layout.dart';
import 'package:material_ui/material_ui.dart';

// 发现页媒体行 / 今日放送的单行横滑条（[FushiCoverBlockStrip]）：不往下堆行，整段
// 只占一行高；窄屏卡宽收窄露出下一张；视口外扩投影余量而内容起点不变。
void main() {
  const ValueKey<String> stripKey = ValueKey<String>('strip');

  Future<void> pump(
    WidgetTester tester, {
    required double width,
    int count = 8,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(vertical: 60),
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: FushiCoverBlockStrip(
                  key: stripKey,
                  itemCount: count,
                  tileWidth: FushiCoverBlockStrip.rowTileWidth(width),
                  tileHeight: kFushiCoverBlockHeight,
                  itemBuilder: (BuildContext context, int i) => ColoredBox(
                    key: ValueKey<String>('block-$i'),
                    color: Colors.teal,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Rect block(WidgetTester tester, int i) =>
      tester.getRect(find.byKey(ValueKey<String>('block-$i')));

  testWidgets('宽屏：全部条目一行横滑，整段只占一行高', (WidgetTester tester) async {
    await pump(tester, width: 780);
    expect(tester.getSize(find.byKey(stripKey)).height, kFushiCoverBlockHeight);
    final Rect first = block(tester, 0);
    final Rect second = block(tester, 1);
    expect(first.width, kFushiCoverBlockStripTileWidth);
    expect(first.height, kFushiCoverBlockHeight);
    // 同一行：第二块在第一块右边、顶边对齐、间距一档。
    expect(second.top, first.top);
    expect(second.left, first.right + kFushiCoverBlockSpacing);
    expect(
      tester.widget<ListView>(find.byType(ListView)).scrollDirection,
      Axis.horizontal,
    );
  });

  testWidgets('窄屏：仍是一行横滑，卡宽随窗宽收窄、露出下一张', (WidgetTester tester) async {
    await pump(tester, width: 360);
    expect(FushiCoverBlockStrip.isCompact(360), isTrue);
    expect(tester.getSize(find.byKey(stripKey)).height, kFushiCoverBlockHeight);
    final Rect first = block(tester, 0);
    expect(first.width, FushiCoverBlockStrip.rowTileWidth(360));
    expect(first.width, lessThan(kFushiCoverBlockStripTileWidth));
    expect(block(tester, 1).left, lessThan(360));
  });

  testWidgets('没有条目时不占高', (WidgetTester tester) async {
    await pump(tester, width: 780, count: 0);
    expect(find.byType(ListView), findsNothing);
    expect(tester.getSize(find.byKey(stripKey)).height, 0);
  });

  testWidgets('滚动视口留足投影余量，内容起点不变', (WidgetTester tester) async {
    await pump(tester, width: 780, count: 3);
    final Rect row = tester.getRect(find.byKey(stripKey));
    final Rect viewport = tester.getRect(
      find.descendant(
        of: find.byKey(stripKey),
        matching: find.byType(Scrollable),
      ),
    );
    expect(row.top - viewport.top, kFushiCoverBlockRegularBleed.top);
    expect(viewport.bottom - row.bottom, kFushiCoverBlockRegularBleed.bottom);
    final Rect first = block(tester, 0);
    expect(first.top, row.top, reason: '内容起点不变');
    expect(first.left, row.left);
  });
}
