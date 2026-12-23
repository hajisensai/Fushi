import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/cover_image.dart';

// 首页主卡的虚化底曾把已包过 ResizeImage 的封面再包一层：图加载断言失败，卡面
// 只剩纯黑。
void main() {
  final Uint8List png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6'
    'kgAAAABJRU5ErkJggg==',
  );

  testWidgets('an already resized cover still loads', (
    WidgetTester tester,
  ) async {
    Object? error;
    await tester.runAsync(
      () => precacheImage(
        redecodedImage(
          ResizeImage(ResizeImage(MemoryImage(png), width: 720), width: 200),
          width: 48,
        ),
        tester.binding.rootElement!,
        onError: (Object e, StackTrace? _) => error = e,
      ),
    );
    expect(error, isNull);
  });

  test('strips every layer and keeps AVIF on its own decoder', () {
    final ImageProvider base = MemoryImage(png);
    final ImageProvider out = redecodedImage(
      ResizeImage(base, width: 720),
      width: 48,
    );
    expect((out as ResizeImage).imageProvider, same(base));
    expect(out.width, 48);
    final ImageProvider avif = redecodedImage(
      AvifFileImage(File('a.avif'), maxWidth: 720),
      width: 48,
    );
    expect((avif as AvifFileImage).maxWidth, 48);
  });
}
