import 'dart:math';
import 'dart:typed_data';

import 'package:fushi/src/leaderboard/leaderboard_service.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

void main() {
  group('encodeLeaderboardAvatarBytes (Rust fushi_compute)', () {
    test('横图居中裁成正方形并缩至 kLeaderboardAvatarSize', () {
      // 左红、中绿、右蓝：800×400 居中裁 400×400 应该只保留中间绿色。
      final img.Image src = img.Image(width: 800, height: 400);
      img.fillRect(
        src,
        x1: 0,
        y1: 0,
        x2: 199,
        y2: 399,
        color: img.ColorRgb8(240, 20, 20),
      );
      img.fillRect(
        src,
        x1: 200,
        y1: 0,
        x2: 599,
        y2: 399,
        color: img.ColorRgb8(20, 220, 40),
      );
      img.fillRect(
        src,
        x1: 600,
        y1: 0,
        x2: 799,
        y2: 399,
        color: img.ColorRgb8(20, 40, 240),
      );

      final Uint8List out = encodeLeaderboardAvatarBytes(
        Uint8List.fromList(img.encodePng(src)),
      );
      final img.Image decoded = img.decodeJpg(out)!;
      expect(
        (decoded.width, decoded.height),
        (kLeaderboardAvatarSize, kLeaderboardAvatarSize),
      );
      expect(out.length, lessThanOrEqualTo(kLeaderboardAvatarMaxBytes));
      final img.Pixel center = decoded.getPixel(
        kLeaderboardAvatarSize ~/ 2,
        kLeaderboardAvatarSize ~/ 2,
      );
      expect(center.g, greaterThan(180));
      expect(center.r, lessThan(80));
      expect(center.b, lessThan(80));
    });

    test('小图放大到 kLeaderboardAvatarSize 且支持带 alpha 的 RGBA PNG', () {
      final img.Image rgba = img.Image(width: 96, height: 64, numChannels: 4);
      img.fill(rgba, color: img.ColorRgba8(40, 120, 230, 128));

      final Uint8List out = encodeLeaderboardAvatarBytes(
        Uint8List.fromList(img.encodePng(rgba)),
      );
      final img.Image decoded = img.decodeJpg(out)!;
      expect(
        (decoded.width, decoded.height),
        (kLeaderboardAvatarSize, kLeaderboardAvatarSize),
      );
      expect(out.length, lessThanOrEqualTo(kLeaderboardAvatarMaxBytes));
      final img.Pixel p = decoded.getPixel(
        kLeaderboardAvatarSize ~/ 2,
        kLeaderboardAvatarSize ~/ 2,
      );
      expect(p.b, greaterThan(180));
    });

    test('EXIF 旋转照片先转正再居中裁切，输出不残留方向标记', () {
      final img.Image src = img.Image(width: 600, height: 300);
      img.fill(src, color: img.ColorRgb8(255, 255, 255));
      // 左上角涂红；orientation=6 顺时针转 90° 后为 300×600，居中裁 300×300 不含原最左端。
      img.fillRect(
        src,
        x1: 0,
        y1: 0,
        x2: 149,
        y2: 299,
        color: img.ColorRgb8(255, 0, 0),
      );
      // 中间涂蓝（转正后在正中央）。
      img.fillRect(
        src,
        x1: 200,
        y1: 0,
        x2: 399,
        y2: 299,
        color: img.ColorRgb8(0, 80, 255),
      );
      src.exif.imageIfd.orientation = 6;

      final Uint8List out = encodeLeaderboardAvatarBytes(
        Uint8List.fromList(img.encodeJpg(src, quality: 95)),
      );
      final img.Image decoded = img.decodeJpg(out)!;
      expect(
        (decoded.width, decoded.height),
        (kLeaderboardAvatarSize, kLeaderboardAvatarSize),
      );
      expect(
        !decoded.exif.imageIfd.hasOrientation ||
            decoded.exif.imageIfd.orientation == 1,
        isTrue,
      );
      final img.Pixel center = decoded.getPixel(
        kLeaderboardAvatarSize ~/ 2,
        kLeaderboardAvatarSize ~/ 2,
      );
      expect(center.b, greaterThan(200));
      expect(center.r, lessThan(60));
    });

    test('高噪点图也能压到 kLeaderboardAvatarMaxBytes 以内', () {
      final Random rnd = Random(42);
      final img.Image noise = img.Image(width: 600, height: 600);
      for (final img.Pixel p in noise) {
        p
          ..r = rnd.nextInt(256)
          ..g = rnd.nextInt(256)
          ..b = rnd.nextInt(256);
      }
      final Uint8List out = encodeLeaderboardAvatarBytes(
        Uint8List.fromList(img.encodePng(noise)),
      );
      expect(out.length, lessThanOrEqualTo(kLeaderboardAvatarMaxBytes));
      expect(img.decodeJpg(out), isNotNull);
    });

    test('空字节或坏字节抛 FormatException', () {
      expect(
        () => encodeLeaderboardAvatarBytes(Uint8List(0)),
        throwsFormatException,
      );
      expect(
        () => encodeLeaderboardAvatarBytes(Uint8List.fromList(<int>[1, 2, 3])),
        throwsFormatException,
      );
    });
  });
}
