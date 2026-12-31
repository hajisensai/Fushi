// 互联 host 的盘面图（拍板台 gY3P4b3h5q）：文件名认得出的当场给，要按内容判的放后台、判完再问就有。
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_engine/media/image_kernels.dart';
import 'package:fushi_engine/media/music/host/music_host_disc_art.dart';
import 'package:fushi_engine/media/music/music_disc_art_scan.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 一张平放在白底上的光盘（或满版插画）。
Uint8List _png(int size, {required bool disc}) {
  final img.Image image = img.Image(width: size, height: size);
  final double c = (size - 1) / 2;
  for (final img.Pixel px in image) {
    final double r =
        math.sqrt((px.x - c) * (px.x - c) + (px.y - c) * (px.y - c)) /
        (size / 2);
    final bool ink = !disc || (r < 0.98 && r > 0.13);
    ink
        ? px.setRgb(px.x * 255 ~/ size, 40, px.y * 255 ~/ size)
        : px.setRgb(250, 250, 250);
  }
  return img.encodePng(image);
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('host_disc_art_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Map<String, ({String title, List<String> trackPaths})> albums(
    List<String> dirs,
  ) => <String, ({String title, List<String> trackPaths})>{
    for (final String d in dirs)
      d: (title: d, trackPaths: <String>[p.join(tmp.path, d, '01.flac')]),
  };

  test('编号扫图后台判：先说没完，判完再问就有；同一张图不重判', () async {
    File(p.join(tmp.path, 'named', 'disc.png'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[0]);
    for (final String n in <String>['01', '02']) {
      File(p.join(tmp.path, 'numbered', 'Scans', '$n.png'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(_png(400, disc: n == '02'));
    }
    int sampled = 0;
    final MusicHostDiscArt art = MusicHostDiscArt(
      sampler: (String path) {
        sampled++;
        return sampleMusicDiscFaceNative(path);
      },
    );
    final Map<String, ({String title, List<String> trackPaths})> library =
        albums(<String>['named', 'numbered', 'none']);
    ({Map<String, MusicHostDiscImage> found, bool pending}) r = await art.find(
      library,
    );
    expect(r.found.keys, <String>['named']);
    expect(r.pending, isTrue);
    await art.judging;
    r = await art.find(library);
    expect(r.pending, isFalse);
    expect(p.basename(r.found['numbered']!.path), '02.png');
    expect(sampled, 2);
  });

  test('大图缩到够画的大小，换了图标记就变', () async {
    final File file = File(p.join(tmp.path, 'a', 'cd.jpg'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(
        encodeImageAsJpeg(_png(2000, disc: true), quality: 90)!,
      );
    final MusicHostDiscArt art = MusicHostDiscArt();
    final MusicHostDiscImage image = (await art.find(
      albums(<String>['a']),
    )).found['a']!;
    final String before = image.stamp;
    final Uint8List bytes = (await readMusicHostDiscImage(image))!;
    expect(probeImageNative(bytes)!.width, kMusicHostDiscArtLongEdge);
    file.writeAsBytesSync(<int>[1, 2, 3]);
    expect(
      (await art.find(albums(<String>['a']))).found['a']!.stamp,
      isNot(before),
    );
    file.deleteSync();
    expect(await readMusicHostDiscImage(image), isNull);
  });
}
