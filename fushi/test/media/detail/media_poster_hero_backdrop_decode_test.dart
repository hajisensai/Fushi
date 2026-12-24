import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/detail/media_poster_detail.dart';
import 'package:fushi/src/utils/cover_image.dart';
import 'package:material_ui/material_ui.dart';

/// BUG-6418：详情页整宽横幅按实际画出来的物理宽度解码，不沿用封面卡的 720 上限。
void main() {
  final ImageProvider capped = resizedFileImage(File('no-such-banner.png'));

  Future<void> pump(
    WidgetTester tester, {
    required double width,
    double dpr = 1.5,
    ImageProvider? image,
  }) async {
    tester.view.devicePixelRatio = dpr;
    tester.view.physicalSize = Size(width * dpr, 800 * dpr);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MediaPosterDetailHero(
              title: 'Title',
              backdrop: image ?? capped,
            ),
          ),
        ),
      ),
    );
    // 换图源时背景带交叉淡化：等旧的那张退场。
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
  }

  /// 背景带里最外层那张（清晰的那份；它解出来之前里面叠着调用方那份）。
  ImageProvider shown(WidgetTester tester) => tester
      .widget<Image>(
        find
            .descendant(
              of: find.byKey(
                const ValueKey<String>('collection-hero-backdrop'),
              ),
              matching: find.byType(Image),
            )
            .first,
      )
      .image;

  int? decodeWidth(WidgetTester tester) => (shown(tester) as ResizeImage).width;

  testWidgets('宽屏按显示宽 × 设备像素比取档', (WidgetTester tester) async {
    await pump(tester, width: 1100);
    expect(decodeWidth(tester), 1920);
  });

  testWidgets('窗口缩放：同一档内与变窄都不换图源，跨档才换', (WidgetTester tester) async {
    await pump(tester, width: 1100);
    final ImageProvider first = shown(tester);
    for (final double width in <double>[1110, 1200, 1279, 900, 600]) {
      await pump(tester, width: width);
      expect(shown(tester), first, reason: '$width');
    }
    await pump(tester, width: 1400);
    expect(decodeWidth(tester), 2560);
  });

  testWidgets('超宽屏封顶，不按 5K 整帧解码', (WidgetTester tester) async {
    await pump(tester, width: 2560, dpr: 2);
    expect(decodeWidth(tester), 2560);
  });

  testWidgets('没有解码上限、或上限已够大的图源原样用，不多解一份', (WidgetTester tester) async {
    final ImageProvider uncapped = FileImage(File('no-such-banner.png'));
    await pump(tester, width: 1100, image: uncapped);
    expect(shown(tester), same(uncapped));
    final ImageProvider large = resizedFileImage(
      File('no-such-banner.png'),
      width: 2560,
    );
    await pump(tester, width: 1100, image: large);
    expect(shown(tester), same(large));
  });

  testWidgets('同路径换图后，横幅档位的旧解码也被清掉', (WidgetTester tester) async {
    const String path = 'replaced-banner.png';
    final ImageProvider sharp = decodedAtLeast(
      resizedFileImage(File(path)),
      width: 1920,
    );
    final Object key = await sharp.obtainKey(ImageConfiguration.empty);
    final ImageCache cache = PaintingBinding.instance.imageCache;
    cache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(Completer<ImageInfo>().future),
    );
    expect(cache.containsKey(key), isTrue);
    await tester.runAsync(() => evictLocalCoverCache(path));
    expect(cache.containsKey(key), isFalse);
  });
}
