import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/misc/backdrop_subject.dart';
import 'package:material_ui/material_ui.dart';

// 色块背景图按主体位置铺（2026-12-12 用户：首页「继续」的 Horimiya 横幅）：
// 1915 × 645 的 MangaBaka 横幅、人物在正中，原来一律靠右铺，人物正好压在起始侧
// 渐隐与标题下面，右半边只剩纯色底。认出主体后图往右挪，主体重心落在色块宽的
// [kFushiCoverBlockBackdropSubjectAnchor]，右缘仍盖满、主体不出块；认不出主体
// 时与原摆法逐像素相同。
void main() {
  // 截图里首页拼贴首块的尺寸与 Horimiya 横幅的实测主体位置
  // （主体内核 ffc_image_backdrop_subject 对原图的结果）。
  const double w = 823;
  const double h = 298;
  const double horimiyaAspect = 1915 / 645;
  const BackdropSubject horimiya = BackdropSubject(
    center: 0.469,
    start: 0.356,
    end: 0.575,
  );

  group('fushiCoverBlockBackdropPlacement', () {
    test('没有主体：与原摆法相同（靠右；渐隐从露出的起始缘走露出段的 45%）', () {
      // 比色块宽：左段在块外。
      final ({Rect rect, double fadeStart, double fadeEnd}) wide =
          fushiCoverBlockBackdropPlacement(w, h, horimiyaAspect);
      const double sw = h * horimiyaAspect;
      expect(wide.rect, Rect.fromLTWH(w - sw, 0, sw, h));
      const double oldStart = (sw - w) / sw;
      expect(wide.fadeStart, moreOrLessEquals(oldStart));
      expect(wide.fadeEnd, moreOrLessEquals(oldStart + (1 - oldStart) * 0.45));
      // 比色块窄（16:9）：整张露出，渐隐 0 → 45%。
      final ({Rect rect, double fadeStart, double fadeEnd}) narrow =
          fushiCoverBlockBackdropPlacement(w, h, 16 / 9);
      expect(narrow.rect.right, moreOrLessEquals(w));
      expect(narrow.fadeStart, 0);
      expect(narrow.fadeEnd, moreOrLessEquals(0.45));
    });

    test('Horimiya：人物挪到结束侧空处，右缘仍盖满、人物不出块', () {
      final ({Rect rect, double fadeStart, double fadeEnd}) p =
          fushiCoverBlockBackdropPlacement(
            w,
            h,
            horimiyaAspect,
            subject: horimiya,
          );
      final Rect r = p.rect;
      double atImage(double f) => r.left + f * r.width;
      expect(
        atImage(horimiya.center),
        moreOrLessEquals(w * kFushiCoverBlockBackdropSubjectAnchor),
      );
      expect(r.right, greaterThanOrEqualTo(w));
      expect(atImage(horimiya.end), lessThanOrEqualTo(w));
      // 人物左缘让开封面与标题起头（原摆法人物左缘在块宽约 28% 处）。
      expect(atImage(horimiya.start), greaterThan(w * 0.5));
      // 人物整段在渐隐全显点之后：不再半透明。
      expect(atImage(horimiya.start), greaterThanOrEqualTo(atImage(p.fadeEnd)));
    });

    test('主体本来就在结束侧：不挪', () {
      const BackdropSubject right = BackdropSubject(
        center: 0.8,
        start: 0.7,
        end: 0.9,
      );
      expect(
        fushiCoverBlockBackdropPlacement(w, h, 16 / 9, subject: right).rect,
        fushiCoverBlockBackdropPlacement(w, h, 16 / 9).rect,
      );
    });

    test('挪到锚点会裁掉主体右缘时，只挪到主体右缘贴块边', () {
      const BackdropSubject wide = BackdropSubject(
        center: 0.45,
        start: 0.2,
        end: 0.75,
      );
      final Rect r = fushiCoverBlockBackdropPlacement(
        w,
        h,
        horimiyaAspect,
        subject: wide,
      ).rect;
      expect(r.left + wide.end * r.width, moreOrLessEquals(w));
      expect(r.right, greaterThanOrEqualTo(w));
    });
  });

  group('FushiCoverBlock 接主体位置', () {
    const ValueKey<String> backdropKey = ValueKey<String>('backdrop');

    Future<MemoryImage> banner(WidgetTester tester) async {
      final Uint8List? bytes = await tester.runAsync<Uint8List?>(() async {
        final ui.PictureRecorder recorder = ui.PictureRecorder();
        Canvas(recorder)
          ..drawRect(
            const Rect.fromLTWH(0, 0, 960, 320),
            Paint()..color = const Color(0xFFFF2D78),
          )
          ..drawRect(
            const Rect.fromLTWH(380, 30, 140, 290),
            Paint()..color = const Color(0xFF2B3A4A),
          );
        final ui.Image image = await recorder.endRecording().toImage(960, 320);
        final ByteData? data = await image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        image.dispose();
        return data?.buffer.asUint8List();
      });
      return MemoryImage(bytes!);
    }

    Future<Rect> pumpBlock(
      WidgetTester tester,
      MemoryImage image,
      TextDirection direction, {
      bool resolveFirst = true,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 600);
      addTearDown(tester.view.reset);
      if (resolveFirst) {
        await tester.runAsync(() async {
          await backdropSubjectCache.resolve(image);
        });
      }
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: direction,
            child: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: w,
                  height: h,
                  child: FushiCoverBlock(
                    title: 'Horimiya',
                    art: FushiCoverBlockArt.portrait,
                    backdrop: Image(
                      key: backdropKey,
                      image: image,
                      fit: BoxFit.cover,
                    ),
                    backdropAspectRatio: 3,
                    covers: const <Widget>[ColoredBox(color: Colors.teal)],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return tester.getRect(find.byKey(backdropKey));
    }

    testWidgets('LTR：横幅往结束侧挪，主体落在锚点', (WidgetTester tester) async {
      final MemoryImage image = await banner(tester);
      addTearDown(backdropSubjectCache.clear);
      final Rect r = await pumpBlock(tester, image, TextDirection.ltr);
      final BackdropSubject s = backdropSubjectCache.peek(image)!;
      expect(r.width, moreOrLessEquals(h * 3));
      expect(r.right, greaterThan(w));
      expect(
        r.left + s.center * r.width,
        moreOrLessEquals(w * kFushiCoverBlockBackdropSubjectAnchor),
      );
    });

    testWidgets('RTL：镜像到起始侧（左）那三成，左缘仍盖满', (WidgetTester tester) async {
      final MemoryImage image = await banner(tester);
      addTearDown(backdropSubjectCache.clear);
      final Rect r = await pumpBlock(tester, image, TextDirection.rtl);
      final BackdropSubject s = backdropSubjectCache.peek(image)!;
      expect(r.left, lessThan(0));
      expect(
        r.left + s.center * r.width,
        moreOrLessEquals(w * (1 - kFushiCoverBlockBackdropSubjectAnchor)),
      );
    });

    double backdropOpacity(WidgetTester tester) => tester
        .widget<AnimatedOpacity>(
          find
              .ancestor(
                of: find.byKey(backdropKey),
                matching: find.byType(AnimatedOpacity),
              )
              .first,
        )
        .opacity;

    testWidgets('主体位置算出前背景图透明，算出后淡入到最终位置（不先画原摆法再跳）', (
      WidgetTester tester,
    ) async {
      final MemoryImage image = await banner(tester);
      addTearDown(backdropSubjectCache.clear);
      // 分析在真实异步里起跑（图片解码不走 FakeAsync），色块挂上时它还在飞：
      // 色块接的是同一个请求。
      late final Future<BackdropSubject?> inFlight;
      await tester.runAsync(() async {
        inFlight = backdropSubjectCache.resolve(image);
      });
      await pumpBlock(tester, image, TextDirection.ltr, resolveFirst: false);
      expect(backdropSubjectCache.isResolved(image), isFalse);
      expect(backdropOpacity(tester), 0);

      await tester.runAsync(() => inFlight);
      await tester.pumpAndSettle();
      expect(backdropOpacity(tester), 1);
      final Rect r = tester.getRect(find.byKey(backdropKey));
      final BackdropSubject s = backdropSubjectCache.peek(image)!;
      expect(
        r.left + s.center * r.width,
        moreOrLessEquals(w * kFushiCoverBlockBackdropSubjectAnchor),
      );
    });

    testWidgets('缓存里已有结果：第一帧就显示，不淡入', (WidgetTester tester) async {
      final MemoryImage image = await banner(tester);
      addTearDown(backdropSubjectCache.clear);
      await pumpBlock(tester, image, TextDirection.ltr);
      expect(backdropOpacity(tester), 1);
    });
  });
}
