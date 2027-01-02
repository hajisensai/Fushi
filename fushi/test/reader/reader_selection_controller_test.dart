import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_selection_controller.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';

ReaderSelectionController _controller({
  List<Offset>? forwarded,
  bool Function()? isMounted,
}) => ReaderSelectionController(
  forwardScroll: (Offset d) async => forwarded?.add(d),
  isMounted: isMounted ?? () => true,
);

ReaderSelectionData _data({
  int? normalizedOffset = 10,
  int? normalizedLength = 2,
  int? sentenceNormalizedOffset = 8,
  int? sentenceNormalizedLength = 6,
  int? matchableOffset = 20,
  int? matchableLength = 3,
  int? sentenceMatchableOffset = 18,
  int? sentenceMatchableLength = 7,
}) => ReaderSelectionData(
  text: '本',
  sentence: 'この本を読む',
  normalizedOffset: normalizedOffset,
  normalizedLength: normalizedLength,
  sentenceOffset: 2,
  sentenceNormalizedOffset: sentenceNormalizedOffset,
  sentenceNormalizedLength: sentenceNormalizedLength,
  matchableOffset: matchableOffset,
  matchableLength: matchableLength,
  sentenceMatchableOffset: sentenceMatchableOffset,
  sentenceMatchableLength: sentenceMatchableLength,
);

final ReaderSelectionImages _oneImage = <({int normOffset, Uint8List bytes})>[
  (normOffset: 5, bytes: Uint8List.fromList(<int>[1, 2, 3])),
];

void main() {
  group('查词选区快照', () {
    test('adoptSelectionData 一次写齐整组字段', () {
      final ReaderSelectionController c = _controller();
      c.adoptSelectionData(_data(), sectionIndex: 4);
      expect(c.selectionRange, (offset: 10, length: 2, text: '本'));
      expect(c.sentenceRange, (offset: 8, length: 6));
      expect(c.matchableSelectionRange, (offset: 20, length: 3, text: '本'));
      expect(c.matchableSentenceRange, (offset: 18, length: 7));
      expect(c.sentenceOffset, 2);
      expect(c.sectionIndex, 4);
      // 学习单位口径：句级优先；音频口径：句级优先。
      expect(c.studySpan, (offset: 8, length: 6));
      expect(c.matchableSpan, (offset: 18, length: 7));
    });

    test('没有句级 span 时两套口径都退到选区', () {
      final ReaderSelectionController c = _controller();
      c.adoptSelectionData(
        _data(sentenceNormalizedOffset: null, sentenceMatchableOffset: null),
        sectionIndex: 0,
      );
      expect(c.studySpan, (offset: 10, length: 2));
      expect(c.matchableSpan, (offset: 20, length: 3));
    });

    test('clear 清空整组', () {
      final ReaderSelectionController c = _controller();
      c.adoptSelectionData(_data(), sectionIndex: 4);
      c.clear();
      expect(c.selectionRange, isNull);
      expect(c.sentenceRange, isNull);
      expect(c.matchableSelectionRange, isNull);
      expect(c.matchableSentenceRange, isNull);
      expect(c.sentenceOffset, isNull);
      expect(c.sectionIndex, isNull);
      expect(c.studySpan, isNull);
      expect(c.matchableSpan, isNull);
    });

    test('歌词点词：先清学习单位范围与章号，fragment 解出后补齐', () {
      final ReaderSelectionController c = _controller();
      c.adoptSelectionData(_data(), sectionIndex: 4);
      c.adoptLyricsTap(_data(matchableOffset: 30, sentenceMatchableOffset: 28));
      expect(c.selectionRange, isNull);
      expect(c.sentenceRange, isNull);
      expect(c.sectionIndex, isNull);
      expect(c.matchableSelectionRange, (offset: 30, length: 3, text: '本'));
      expect(c.sentenceOffset, 2);

      c.adoptLyricsFragment(
        audioSpan: (offset: 100, length: 9),
        text: '本',
        studySpan: (offset: 40, length: 8),
        sectionIndex: 7,
      );
      expect(c.matchableSelectionRange, (offset: 100, length: 9, text: '本'));
      expect(c.matchableSentenceRange, (offset: 100, length: 9));
      expect(c.selectionRange, (offset: 40, length: 8, text: '本'));
      expect(c.sentenceRange, (offset: 40, length: 8));
      expect(c.sectionIndex, 7);

      c.adoptLyricsFragment(
        audioSpan: (offset: 100, length: 9),
        text: '本',
        studySpan: null,
        sectionIndex: 7,
      );
      expect(c.selectionRange, isNull);
      expect(c.sentenceRange, isNull);
    });

    test('插图令牌：发起后选区被重写 / 清空，迟到的抽图结果丢弃', () {
      final ReaderSelectionController c = _controller();
      c.adoptSelectionData(_data(), sectionIndex: 0);
      final Object owner = c.imagesOwner;
      expect(c.adoptImages(owner, _oneImage), isTrue);
      expect(c.images, hasLength(1));

      // 每个重写 / 清空快照的写方法都换令牌并清图。
      for (final void Function() rewrite in <void Function()>[
        () => c.adoptSelectionData(_data(), sectionIndex: 1),
        () => c.adoptLyricsTap(_data()),
        c.clear,
      ]) {
        final Object before = c.imagesOwner;
        expect(c.adoptImages(before, _oneImage), isTrue);
        rewrite();
        expect(c.images, isEmpty);
        expect(identical(c.imagesOwner, before), isFalse);
        expect(c.adoptImages(before, _oneImage), isFalse);
        expect(c.images, isEmpty);
      }
    });
  });

  test('右键菜单单飞门', () {
    final ReaderSelectionController c = _controller();
    expect(c.beginTextContextMenu(), isTrue);
    expect(c.beginTextContextMenu(), isFalse);
    c.endTextContextMenu();
    expect(c.beginTextContextMenu(), isTrue);
  });

  group('宿主侧悬停查词', () {
    test('Shift 反查取最后位置并推进节流锚；离开正文后清空', () {
      final ReaderSelectionController c = _controller();
      expect(c.takeShiftLookupPoint(), isNull);
      c.noteHover(const Offset(50, 50));
      expect(c.lastHoverLocal, const Offset(50, 50));
      expect(c.takeShiftLookupPoint(), const Offset(50, 50));
      // 同一位置重复按 / 连按不再查。
      expect(c.takeShiftLookupPoint(), isNull);
      // 锚点已推进：同一处（8px 以内）不再查。
      expect(
        c.shouldHostHoverLookup(
          const Offset(52, 51),
          shiftPressed: true,
          hoverAutoLookup: false,
        ),
        isFalse,
      );
      c.clearHover();
      expect(c.lastHoverLocal, isNull);
      expect(c.takeShiftLookupPoint(), isNull);
      // 节流锚已复位：再进来即触发。
      expect(
        c.shouldHostHoverLookup(
          const Offset(52, 51),
          shiftPressed: true,
          hoverAutoLookup: false,
        ),
        isTrue,
      );
    });

    test('滚动 / 翻页 / 关弹窗只复位去重锚：同一点可重查，位置不丢', () {
      final ReaderSelectionController c = _controller();
      c.noteHover(const Offset(50, 50));
      expect(c.takeShiftLookupPoint(), const Offset(50, 50));
      expect(c.takeShiftLookupPoint(), isNull);
      c.resetHoverAnchor();
      expect(c.takeShiftLookupPoint(), const Offset(50, 50));
    });

    test('门关时不查', () {
      final ReaderSelectionController c = _controller();
      expect(
        c.shouldHostHoverLookup(
          const Offset(10, 10),
          shiftPressed: false,
          hoverAutoLookup: false,
        ),
        isFalse,
      );
    });
  });

  group('滚动关弹窗的指针跟随', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    test('认领后同一根手指的移动继续转发，抬起后停止', () async {
      final List<Offset> forwarded = <Offset>[];
      final ReaderSelectionController c = _controller(forwarded: forwarded);
      c.followScrollDismissPointer(7, const Offset(0, 5));
      await Future<void>.delayed(Duration.zero);
      expect(forwarded, <Offset>[const Offset(0, 5)]);

      GestureBinding.instance.pointerRouter.route(
        const PointerMoveEvent(pointer: 7, delta: Offset(0, 3)),
      );
      await Future<void>.delayed(Duration.zero);
      expect(forwarded.last, const Offset(0, 3));

      GestureBinding.instance.pointerRouter.route(
        const PointerUpEvent(pointer: 7),
      );
      final int count = forwarded.length;
      GestureBinding.instance.pointerRouter.route(
        const PointerMoveEvent(pointer: 7, delta: Offset(0, 9)),
      );
      await Future<void>.delayed(Duration.zero);
      expect(forwarded.length, count);
    });

    test('页面已卸载时不再转发；dispose 摘掉路由', () async {
      final List<Offset> forwarded = <Offset>[];
      bool mounted = true;
      final ReaderSelectionController c = _controller(
        forwarded: forwarded,
        isMounted: () => mounted,
      );
      c.followScrollDismissPointer(8, const Offset(1, 1));
      await Future<void>.delayed(Duration.zero);
      expect(forwarded, hasLength(1));
      c.dispose();
      mounted = false;
      GestureBinding.instance.pointerRouter.route(
        const PointerMoveEvent(pointer: 8, delta: Offset(0, 4)),
      );
      await Future<void>.delayed(Duration.zero);
      expect(forwarded, hasLength(1));
    });
  });

  group('选区操作条', () {
    testWidgets('插入、原地刷新、取出时撤掉', (WidgetTester tester) async {
      final ReaderSelectionController c = _controller();
      late BuildContext context;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Overlay(
            initialEntries: <OverlayEntry>[
              OverlayEntry(
                builder: (BuildContext ctx) {
                  context = ctx;
                  return const SizedBox.expand();
                },
              ),
            ],
          ),
        ),
      );
      int builds = 0;
      Widget bar(BuildContext _) {
        builds++;
        return Text(c.actionBarSelection?.data.text ?? '');
      }

      c.showActionBar(
        ReaderMenuSelection.body(_data(), 3),
        overlay: () => Overlay.maybeOf(context),
        builder: bar,
      );
      await tester.pump();
      expect(find.text('本'), findsOneWidget);
      expect(builds, 1);

      int overlayLookups = 0;
      final ReaderSelectionData lyrics = _data(
        normalizedOffset: null,
        normalizedLength: null,
      );
      c.showActionBar(
        ReaderMenuSelection.lyrics(lyrics, (
          sectionIndex: 5,
          span: (offset: 14, length: 1),
        )),
        overlay: () {
          overlayLookups++;
          return Overlay.maybeOf(context);
        },
        builder: bar,
      );
      await tester.pump();
      expect(overlayLookups, 0, reason: '已有操作条时原地刷新，不再插入');
      expect(builds, 2);

      c.adoptSelectionData(_data(), sectionIndex: 99);
      final ReaderMenuSelection? taken = c.takeActionBar();
      expect(taken?.data, same(lyrics));
      expect(taken?.sectionIndex, 5);
      expect((taken?.offset, taken?.length), (14, 1));
      expect(c.actionBarSelection, isNull);
      await tester.pump();
      expect(find.text('本'), findsNothing);
      expect(c.takeActionBar(), isNull);
    });
  });
}
