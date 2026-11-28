// BUG-5618：只有内嵌封面的专辑（没有 folder.jpg 的本地曲库最常见）滚进专辑墙时，
// 取色源和封面都先等字节（FutureBuilder，每块先按无图建一遍、字节到了再整块重建），
// 取色拿 `MemoryImage(原图字节)` 原尺寸解码整张内嵌大图，且字节缓存（64 张）一淘汰
// 就换了 key——滚回来重读文件、重解码、重取色。现在两者都用按音频路径判等、按显示
// 尺寸解码的 [MusicEmbeddedCoverImage]，同步给出。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/music/music_cover.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('内嵌封面取色源：按音频路径判等、缩到取色尺寸，重复取是同一个 key', () {
    final ImageProvider? a = musicCoverImageProvider(
      null,
      size: 128,
      embeddedFromPath: '/m/a.flac',
    );
    final ImageProvider? b = musicCoverImageProvider(
      null,
      size: 128,
      embeddedFromPath: '/m/a.flac',
    );
    expect(a, isA<ResizeImage>());
    final ResizeImage resized = a! as ResizeImage;
    expect(resized.imageProvider, const MusicEmbeddedCoverImage('/m/a.flac'));
    expect(resized.width, 256, reason: '按取色尺寸解码，不解原图');
    expect(a, b, reason: '同一首恒是同一个取色 / 图片缓存 key');
  });

  test('封面文件不在了：取色源与 MusicCover 一样退回内嵌封面', () {
    final ImageProvider? p = musicCoverImageProvider(
      '/definitely/missing/cover.jpg',
      size: 128,
      embeddedFromPath: '/m/a.flac',
    );
    expect(
      (p! as ResizeImage).imageProvider,
      const MusicEmbeddedCoverImage('/m/a.flac'),
    );
  });

  testWidgets('MusicCoverTintSource：内嵌封面的取色源首帧就给出，只建一次', (
    WidgetTester tester,
  ) async {
    final List<ImageProvider?> seen = <ImageProvider?>[];
    await tester.pumpWidget(
      MusicCoverTintSource(
        coverPath: null,
        embeddedFromPath: '/m/a.flac',
        builder: (BuildContext context, ImageProvider? tint) {
          seen.add(tint);
          return const SizedBox();
        },
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(seen, hasLength(1), reason: '不再先按无图建、字节到了再整块重建');
    expect(
      (seen.single! as ResizeImage).imageProvider,
      const MusicEmbeddedCoverImage('/m/a.flac'),
    );
  });

  testWidgets('MusicCover：内嵌封面按显示尺寸解码、按音频路径作图片缓存 key', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MusicCover(embeddedFromPath: '/m/a.flac', size: 40),
      ),
    );
    final Image image = tester.widget<Image>(find.byType(Image));
    final ResizeImage provider = image.image as ResizeImage;
    expect(provider.imageProvider, const MusicEmbeddedCoverImage('/m/a.flac'));
    expect(provider.width, 80);
  });
}
