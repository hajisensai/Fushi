import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/home_widget_layout.dart';
import 'package:material_ui/material_ui.dart';

/// 首页小组件「每种尺寸一张图」对照表：逐个尺寸截下格子，最后拼成一张 PNG。
///
/// 只在给了 `FUSHI_PREVIEW_DIR`（`--dart-define` 或环境变量）时写文件；没设时 [shot] 是空操作，用例只剩
/// 不溢出的断言。
class HomeWidgetGallery {
  static const String _define = String.fromEnvironment('FUSHI_PREVIEW_DIR');
  static final String? directory = _define.isNotEmpty
      ? _define
      : Platform.environment['FUSHI_PREVIEW_DIR'];
  static const String fontFamily = 'HomeGalleryCjk';

  final List<({String label, ui.Image image, Rect source})> _shots =
      <({String label, ui.Image image, Rect source})>[];

  /// 预览用的真字体（没有时返回 null，照旧用测试字体）。
  static Future<String?> loadFont() async {
    final File file = File('C:/Windows/Fonts/msyh.ttc');
    if (directory == null || !file.existsSync()) return null;
    final ByteData bytes = ByteData.sublistView(await file.readAsBytes());
    await (FontLoader(
      fontFamily,
    )..addFont(Future<ByteData>.value(bytes))).load();
    return fontFamily;
  }

  /// [kind] 在 [grid] 里允许的全部尺寸，先按列后按行。
  static List<HomeWidgetSize> sizesOf(HomeWidgetKind kind, HomeGridKind grid) {
    final HomeWidgetSize lo = kind.minFor(grid);
    final HomeWidgetSize hi = kind.maxFor(grid);
    return <HomeWidgetSize>[
      for (int c = lo.cols; c <= hi.cols; c++)
        for (int r = lo.rows; r <= hi.rows; r++) HomeWidgetSize(c, r),
    ];
  }

  /// [size] 在 [width] 宽的 [grid] 里实际多大。
  static Size extentOf(HomeWidgetSize size, HomeGridKind grid, double width) {
    const double gap = 12;
    final double column = (width - gap * (grid.columns - 1)) / grid.columns;
    final double row = homeWidgetRowExtent(grid, width, gap);
    return Size(
      column * size.cols + gap * (size.cols - 1),
      row * size.rows + gap * (size.rows - 1),
    );
  }

  Future<void> shot(
    WidgetTester tester,
    GlobalKey boundary,
    Finder cell,
    String label,
  ) async {
    if (directory == null) return;
    final RenderRepaintBoundary render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final Rect rect =
        tester.getRect(cell).topLeft - render.localToGlobal(Offset.zero) &
        tester.getSize(cell);
    await tester.runAsync(() async {
      _shots.add((label: label, image: await render.toImage(), source: rect));
    });
  }

  Future<void> write(WidgetTester tester, String name) async {
    if (directory == null || _shots.isEmpty) return;
    const double sheetWidth = 2000;
    const double gap = 16;
    const double caption = 18;
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(recorder)
      ..drawColor(const Color(0xFFFFFFFF), BlendMode.src);
    double x = gap;
    double y = gap;
    double line = 0;
    for (final ({String label, ui.Image image, Rect source}) s in _shots) {
      if (x + s.source.width + gap > sheetWidth && x > gap) {
        x = gap;
        y += line + gap;
        line = 0;
      }
      final TextPainter text = TextPainter(
        text: TextSpan(
          text: s.label,
          style: const TextStyle(
            fontFamily: fontFamily,
            fontSize: 13,
            color: Color(0xFFCC0000),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(canvas, Offset(x, y));
      canvas.drawImageRect(
        s.image,
        s.source,
        Offset(x, y + caption) & s.source.size,
        Paint(),
      );
      x += s.source.width + gap;
      if (s.source.height + caption > line) line = s.source.height + caption;
    }
    final ui.Picture picture = recorder.endRecording();
    await tester.runAsync(() async {
      final ui.Image sheet = await picture.toImage(
        sheetWidth.round(),
        (y + line + gap).ceil(),
      );
      final ByteData? png = await sheet.toByteData(
        format: ui.ImageByteFormat.png,
      );
      await File(
        '$directory/$name.png',
      ).writeAsBytes(png!.buffer.asUint8List());
      sheet.dispose();
    });
    for (final ({String label, ui.Image image, Rect source}) s in _shots) {
      s.image.dispose();
    }
    _shots.clear();
  }
}
