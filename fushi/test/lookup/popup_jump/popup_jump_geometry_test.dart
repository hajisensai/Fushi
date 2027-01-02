import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_geometry.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_state.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';

/// 跳转条摆哪：首选侧 → 另一侧 → 卡片上 / 下沿外 → 没地方；任何一种都不盖住被查的词。
void main() {
  const Rect desktop = Rect.fromLTWH(0, 0, 1200, 800);
  const Rect phone = Rect.fromLTWH(0, 0, 400, 800);
  const PopupJumpExtent bar = PopupJumpExtent(
    thickness: 44,
    length: 240,
    minLength: 240,
  );
  const PopupJumpExtent tabs = PopupJumpExtent(
    thickness: 84,
    length: 900,
    minLength: 160,
  );

  PopupJumpPlacement? place({
    required Rect card,
    Rect safe = desktop,
    Rect? selection,
    bool left = false,
    double position = 0.5,
    PopupJumpExtent extent = bar,
  }) => resolvePopupJumpPlacement(
    card: card,
    safe: safe,
    selection: selection,
    left: left,
    position: position,
    vertical: extent,
    horizontal: extent,
  );

  const Rect middle = Rect.fromLTWH(400, 200, 360, 400);

  test('默认右侧外 8px，上下位置按比例', () {
    final PopupJumpPlacement at = place(card: middle)!;
    expect(at.side, PopupJumpSide.right);
    expect(at.rect, const Rect.fromLTWH(768, 280, 44, 240));
    expect(at.travel, 160);
    expect(place(card: middle, position: 0)!.rect.top, 200);
    expect(place(card: middle, position: 1)!.rect.bottom, 600);
  });

  test('选左就左；首选侧放不下换另一侧', () {
    expect(place(card: middle, left: true)!.rect.right, 392);
    const Rect atRight = Rect.fromLTWH(830, 200, 360, 400);
    expect(place(card: atRight)!.side, PopupJumpSide.left);
    const Rect atLeft = Rect.fromLTWH(10, 200, 360, 400);
    expect(place(card: atLeft, left: true)!.side, PopupJumpSide.right);
  });

  test('条比卡片长：在底对齐与顶对齐之间走，不出屏', () {
    const Rect short = Rect.fromLTWH(400, 20, 360, 120);
    final PopupJumpPlacement at = place(card: short, position: 0)!;
    expect(at.rect.height, 240);
    expect(at.rect.top, greaterThanOrEqualTo(0));
    expect(place(card: short, position: 1)!.rect.top, 20);
  });

  test('手机整宽卡：横排放到背着选词的那一边', () {
    const Rect card = Rect.fromLTWH(8, 300, 384, 300);
    final PopupJumpPlacement wordAbove = place(
      card: card,
      safe: phone,
      selection: const Rect.fromLTWH(150, 270, 40, 22),
    )!;
    expect(wordAbove.side, PopupJumpSide.below);
    expect(wordAbove.rect.top, 608);
    expect(wordAbove.rect.right, 392);
    final PopupJumpPlacement wordBelow = place(
      card: card,
      safe: phone,
      left: true,
      selection: const Rect.fromLTWH(150, 608, 40, 22),
    )!;
    expect(wordBelow.side, PopupJumpSide.above);
    expect(wordBelow.rect.bottom, 292);
    expect(wordBelow.rect.left, 8);
  });

  test('贴底 dock：下面没地方就放上沿外，让开选词', () {
    const Rect dock = Rect.fromLTWH(0, 500, 400, 300);
    const Rect word = Rect.fromLTWH(300, 455, 40, 22);
    final PopupJumpPlacement at = place(
      card: dock,
      safe: phone,
      selection: word,
    )!;
    expect(at.side, PopupJumpSide.above);
    expect(at.rect.overlaps(word), isFalse);
    expect(at.rect.right, lessThanOrEqualTo(296));
  });

  test('竖排碰到选词沿卡片边让开；让不开就换一面', () {
    const Rect word = Rect.fromLTWH(770, 380, 60, 24);
    final PopupJumpPlacement at = place(card: middle, selection: word)!;
    expect(at.side, PopupJumpSide.right);
    expect(at.rect.overlaps(word), isFalse);
    const Rect column = Rect.fromLTWH(770, 150, 40, 500);
    expect(place(card: middle, selection: column)!.side, PopupJumpSide.left);
  });

  test('四面都没空间返回 null', () {
    expect(
      place(card: const Rect.fromLTWH(4, 10, 392, 780), safe: phone),
      isNull,
    );
    // 上面有地方，但整行被选词占住。
    expect(
      place(
        card: const Rect.fromLTWH(0, 60, 400, 740),
        safe: phone,
        selection: const Rect.fromLTWH(100, 10, 200, 40),
      ),
      isNull,
    );
  });

  test('书签列不长过卡片，能缩短来让开选词', () {
    expect(place(card: middle, extent: tabs)!.rect.height, 400);
    const Rect word = Rect.fromLTWH(770, 380, 60, 24);
    final PopupJumpPlacement at = place(
      card: middle,
      extent: tabs,
      selection: word,
    )!;
    expect(at.rect.overlaps(word), isFalse);
    expect(at.rect.height, greaterThanOrEqualTo(160));
  });

  test('随便哪种卡片 / 选词：要么不画，要么在屏内、不碰卡片、不碰选词', () {
    for (double x = 0; x <= 840; x += 70) {
      for (double y = 0; y <= 560; y += 80) {
        for (final double wordX in <double>[0, 200, 420, 700, 1000]) {
          for (final PopupJumpExtent extent in <PopupJumpExtent>[bar, tabs]) {
            final Rect card = Rect.fromLTWH(x, y, 360, 240);
            final Rect word = Rect.fromLTWH(wordX, 300, 60, 24);
            final PopupJumpPlacement? at = place(
              card: card,
              selection: word,
              extent: extent,
            );
            if (at == null) continue;
            expect(at.rect.overlaps(word), isFalse, reason: '$card $word $at');
            expect(at.rect.overlaps(card), isFalse, reason: '$card $word $at');
            expect(
              desktop.expandToInclude(at.rect),
              desktop,
              reason: '$card $word $at',
            );
          }
        }
      }
    }
  });

  test('四面都放不下：卡片在背着选词的那一头让出一条，跳转条仍在外面；太矮就不让', () {
    Rect yielded(Rect card, {Rect? selection}) => yieldPopupJumpCard(
      card: card,
      safe: phone,
      selection: selection,
      thickness: bar.thickness,
      fits: (Rect c) =>
          place(card: c, safe: phone, selection: selection) != null,
    );
    const Rect roomy = Rect.fromLTWH(8, 300, 384, 300);
    expect(yielded(roomy), roomy, reason: '放得下就不动');
    const Rect full = Rect.fromLTWH(4, 40, 392, 756);
    const Rect word = Rect.fromLTWH(150, 8, 40, 22);
    final Rect below = yielded(full, selection: word);
    expect(below.top, full.top);
    expect(below.bottom, 800 - 2 - 44 - 8);
    expect(
      place(card: below, safe: phone, selection: word)!.side,
      PopupJumpSide.below,
    );
    final Rect above = yielded(
      const Rect.fromLTWH(4, 4, 392, 740),
      selection: const Rect.fromLTWH(150, 760, 40, 22),
    );
    expect(above.top, 2 + 44 + 8);
    expect(above.bottom, 744);
    const Rect low = Rect.fromLTWH(4, 2, 392, 190);
    expect(
      yieldPopupJumpCard(
        card: low,
        safe: const Rect.fromLTWH(0, 0, 400, 196),
        selection: null,
        thickness: 44,
        fits: (Rect c) => c != low,
      ),
      low,
    );
  });

  test('大小：鼠标按比例缩放，触屏调小时点按区仍是 48', () {
    PopupJumpMetrics at(double size, {required bool touch}) =>
        PopupJumpMetrics.of(
          PopupJumpConfig(
            display: PopupNavDisplay.bar,
            touch: touch,
            size: size,
          ),
        );
    expect(at(0.7, touch: false).barArrow, closeTo(25.2, 0.01));
    expect(at(2, touch: false).barThickness, 88);
    expect(at(0.7, touch: true).barArrow, 48);
    expect(at(0.7, touch: true).scale, 0.7);
    expect(at(1.5, touch: true).barArrow, 72);
  });

  test('触屏每一格至少 48；只有一个词条时不留词条段', () {
    const PopupJumpMetrics touch = PopupJumpMetrics(touch: true);
    for (final double size in <double>[
      touch.barThickness,
      touch.barArrow,
      touch.barLabel,
      touch.tabsRowHeight,
      touch.tabExtent,
      touch.tabsArrow,
      touch.tabsLabel,
      touch.tabsMore,
    ]) {
      expect(size, greaterThanOrEqualTo(48));
    }
    const PopupJumpConfig config = PopupJumpConfig(
      display: PopupNavDisplay.bar,
      touch: false,
    );
    expect(
      popupJumpSegments(
        config,
        const PopupJumpState(dictTotal: 3, entryTotal: 1),
      ),
      <PopupJumpSegment>[PopupJumpSegment.dictionaries],
    );
  });
}
