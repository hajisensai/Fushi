// 长列表拖动连选（反馈 _y-FQRD3DW）的手势层：起手方式、普通滚动保持原状、靠边自动滚动、起手行被回收后仍连选。
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/controls/drag_select_region.dart';

const double _rowHeight = 60;

class _Log {
  final List<String> events = <String>[];
  final List<int> taps = <int>[];
  int? start;
  int? last;
  int ends = 0;
}

Future<ScrollController> _pump(
  WidgetTester tester,
  _Log log, {
  bool enabled = true,
}) async {
  final ScrollController scroll = ScrollController();
  addTearDown(scroll.dispose);
  await tester.pumpWidget(_app(log, scroll, enabled: enabled));
  return scroll;
}

Widget _app(_Log log, ScrollController scroll, {required bool enabled}) =>
    MaterialApp(
      home: DragSelectRegion(
        enabled: enabled,
        onStart: (int i) {
          log.start = i;
          log.last = i;
          log.events.add('start $i');
        },
        onUpdate: (int i) {
          log.last = i;
          log.events.add('to $i');
        },
        onEnd: () {
          log.ends++;
          log.events.add('end');
        },
        child: ListView.builder(
          controller: scroll,
          itemCount: 200,
          itemBuilder: (BuildContext context, int i) => DragSelectRow(
            index: i,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => log.taps.add(i),
              child: SizedBox(
                height: _rowHeight,
                child: Row(
                  children: <Widget>[
                    DragSelectHandle(
                      child: ColoredBox(
                        color: const Color(0xFF888888),
                        child: SizedBox(
                          key: ValueKey<String>('handle-$i'),
                          width: 48,
                          height: _rowHeight,
                        ),
                      ),
                    ),
                    Expanded(child: Text('row $i')),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

Offset _at(double x, int row) => Offset(x, _rowHeight * row + _rowHeight / 2);

void main() {
  testWidgets('从把手竖着拖：连选，不滚动；回拖报回去', (WidgetTester tester) async {
    final _Log log = _Log();
    final ScrollController scroll = await _pump(tester, log);
    final TestGesture g = await tester.startGesture(_at(24, 1));
    await g.moveTo(_at(24, 4));
    await g.moveTo(_at(24, 2));
    await g.up();
    await tester.pump();
    expect(log.events, <String>['start 1', 'to 4', 'to 2', 'end']);
    expect(scroll.offset, 0);
    expect(log.taps, isEmpty);
  });

  testWidgets('行上按下就竖着滑：照常滚动，不连选', (WidgetTester tester) async {
    final _Log log = _Log();
    final ScrollController scroll = await _pump(tester, log);
    await tester.dragFrom(_at(300, 6), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(100));
    expect(log.events, isEmpty);
  });

  testWidgets('行上长按后接着滑：连选，不滚动', (WidgetTester tester) async {
    final _Log log = _Log();
    final ScrollController scroll = await _pump(tester, log);
    final TestGesture g = await tester.startGesture(_at(300, 5));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 20));
    expect(log.events, <String>['start 5']);
    await g.moveTo(_at(300, 3));
    await g.up();
    await tester.pump();
    expect(log.events, <String>['start 5', 'to 3', 'end']);
    expect(scroll.offset, 0);
    expect(log.taps, isEmpty);
  });

  testWidgets('鼠标按住直接拖：连选；手抖几像素仍是点击', (WidgetTester tester) async {
    final _Log log = _Log();
    await _pump(tester, log);
    final TestGesture g = await tester.startGesture(
      _at(300, 1),
      kind: PointerDeviceKind.mouse,
    );
    await g.moveBy(const Offset(0, 5));
    await g.up();
    await tester.pump();
    expect(log.events, isEmpty);
    expect(log.taps, <int>[1]);
    final TestGesture h = await tester.startGesture(
      _at(300, 2),
      kind: PointerDeviceKind.mouse,
    );
    await h.moveTo(_at(300, 6));
    await h.up();
    await tester.pump();
    expect(log.events, <String>['start 2', 'to 6', 'end']);
    expect(log.taps, <int>[1]);
  });

  testWidgets('停在底边：一直自动滚、行号跟着走（起手行早已回收）；松手就停', (WidgetTester tester) async {
    final _Log log = _Log();
    final ScrollController scroll = await _pump(tester, log);
    final double bottom =
        tester.getSize(find.byType(DragSelectRegion)).height - 6;
    final TestGesture g = await tester.startGesture(_at(24, 2));
    await g.moveTo(Offset(24, bottom));
    for (int i = 0; i < 300; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(scroll.offset, greaterThan(_rowHeight * 10));
    expect(find.text('row 2'), findsNothing);
    expect(log.start, 2);
    expect(log.last, ((scroll.offset + bottom) / _rowHeight).floor());
    await g.up();
    await tester.pumpAndSettle();
    final double stopped = scroll.offset;
    await tester.pump(const Duration(seconds: 1));
    expect(scroll.offset, stopped);
    expect(log.ends, 1);
  });

  testWidgets('没进多选：把手、长按、鼠标都不连选；中途退出多选只收尾一次', (WidgetTester tester) async {
    final _Log log = _Log();
    final ScrollController scroll = await _pump(tester, log, enabled: false);
    await tester.dragFrom(_at(24, 6), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(100));
    scroll.jumpTo(0);
    await tester.pump();
    await tester.longPressAt(_at(300, 2));
    expect(log.events, isEmpty);

    await tester.pumpWidget(_app(log, scroll, enabled: true));
    final TestGesture g = await tester.startGesture(_at(24, 1));
    await g.moveTo(_at(24, 3));
    await tester.pumpWidget(_app(log, scroll, enabled: false));
    await g.moveTo(_at(24, 6));
    await g.up();
    await tester.pump();
    expect(log.events, <String>['start 1', 'to 3', 'end']);
  });
}
