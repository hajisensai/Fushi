// BUG-6920：锁定的画质档在一条新流的档位表里对应哪一档。
import 'package:fushi/src/media/video/session/video_quality_lock.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart' show HlsVariant;
import 'package:test/test.dart';

HlsVariant _v(int? height, int? bandwidth, {String? codecs, double? fps}) =>
    HlsVariant(
      url: 'u',
      resolution: height == null ? null : '${height * 16 ~/ 9}x$height',
      bandwidth: bandwidth,
      codecs: codecs,
      frameRate: fps,
    );

void main() {
  int pick(HlsVariant locked, List<HlsVariant> table) =>
      VideoQualityLock.ofHls(locked).indexInHls(table);

  test('换序仍认得同一档', () {
    expect(
      pick(_v(720, 2800000), <HlsVariant>[
        _v(360, 800000),
        _v(720, 2800000),
        _v(1080, 5000000),
      ]),
      1,
    );
  });

  test('缺档取不高于它的最高一档；全都更高 / 空表返回 -1', () {
    expect(
      pick(_v(720, 2800000), <HlsVariant>[
        _v(1080, 5000000),
        _v(480, 1400000),
        _v(360, 800000),
      ]),
      1,
    );
    expect(pick(_v(720, 2800000), <HlsVariant>[_v(1080, 5000000)]), -1);
    expect(pick(_v(720, 2800000), const <HlsVariant>[]), -1);
    // 没标高度的（常是纯音频档）不拿来顶替画面档。
    expect(pick(_v(720, 2800000), <HlsVariant>[_v(null, 64000)]), -1);
  });

  test('同一高度有几条：编码族 > 帧率 > 不高于锁定码率的最高', () {
    final HlsVariant locked = _v(
      1080,
      5000000,
      codecs: 'avc1.640028,mp4a.40.2',
      fps: 30,
    );
    const String avc = 'avc1.64002a,mp4a.40.2';
    expect(
      pick(locked, <HlsVariant>[
        _v(1080, 5000000, codecs: 'hvc1.1.6.L120,mp4a.40.2', fps: 30),
        _v(1080, 5000000, codecs: avc, fps: 60),
        _v(1080, 6000000, codecs: avc, fps: 30),
        _v(1080, 3000000, codecs: avc, fps: 30),
        _v(1080, 4900000, codecs: avc, fps: 30),
      ]),
      4,
    );
    // 同高度都比锁定码率高一点：仍是同一档，取最接近的。
    expect(
      pick(_v(720, 2800000), <HlsVariant>[_v(720, 3500000), _v(720, 2900000)]),
      1,
    );
  });

  test('没标高度按码率比；什么都没标只认唯一一条同样没标的', () {
    expect(
      pick(_v(null, 2000000), <HlsVariant>[
        _v(null, 3000000),
        _v(null, 1500000),
        _v(null, 500000),
      ]),
      1,
    );
    expect(pick(_v(null, null), <HlsVariant>[_v(720, 1), _v(null, null)]), 1);
    expect(
      pick(_v(null, null), <HlsVariant>[_v(null, null), _v(null, null)]),
      -1,
    );
  });
}
