// BUG-6968：锁定的画质档在一条新流的档位表里对应哪一档。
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
  int pick(HlsVariant locked, List<HlsVariant> table) => VideoQualityLock.ofHls(
    locked,
  ).indexIn(VideoQualityLock.tableOfHls(table));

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

  group('本集里续不上的档（VideoQualityHealth）', () {
    final List<HlsVariant> ladder = <HlsVariant>[
      _v(1080, 5000000),
      _v(720, 2800000),
      _v(720, 1500000),
      _v(480, 1400000),
    ];
    final List<VideoQualityLock> table = VideoQualityLock.tableOfHls(ladder);
    VideoQualityRung rung(int index) => VideoQualityRung(table, index);
    int next(VideoQualityHealth health, int locked) =>
        table[locked].indexIn(table, skip: health.brokenIn(table));

    test('断一次不算坏；没播过那里又断才跳过，落到同高度的下一条再到更低一档', () {
      final VideoQualityHealth health = VideoQualityHealth()
        ..load(rung(1)).noteInterrupted(600000);
      expect(next(health, 1), 1);
      health.load(rung(1)).noteInterrupted(602000);
      expect(next(health, 1), 2);
      health
        ..load(rung(2)).noteInterrupted(600000)
        ..load(rung(2)).noteInterrupted(600000);
      expect(next(health, 1), 3);
      health.load(rung(3)).noteStuck();
      expect(next(health, 1), -1);
      health.allow(rung(1));
      expect(next(health, 1), 1);
    });

    test('越过上次断的地方、或断在别处，都不算同一处反复断', () {
      final VideoQualityHealth passed = VideoQualityHealth()
        ..load(rung(0)).noteInterrupted(600000)
        ..load(rung(0)).notePlaying(620000)
        ..load(rung(0)).noteInterrupted(601000);
      expect(passed.brokenIn(table), isEmpty);
      final VideoQualityHealth elsewhere = VideoQualityHealth()
        ..load(rung(0)).noteInterrupted(600000)
        ..load(rung(0)).noteInterrupted(100000);
      expect(elsewhere.brokenIn(table), isEmpty);
    });

    test('从没打开过的档一次就跳过；打开过的连着两次打不开才跳过，之后真打开就恢复', () {
      final VideoQualityHealth never = VideoQualityHealth()
        ..load(rung(0)).noteNeverOpened();
      expect(next(never, 0), 1);
      never.load(rung(0)).notePlaying(1000);
      expect(next(never, 0), 0);

      final VideoQualityHealth opened = VideoQualityHealth()
        ..load(rung(0)).notePlaying(1000)
        ..load(rung(0)).noteNeverOpened();
      expect(next(opened, 0), 0);
      opened.load(rung(0)).noteNeverOpened();
      expect(next(opened, 0), 1);
    });

    test('换流后仍认得同一档：码率小差算同一档，差很多 / 编码不同不算', () {
      final VideoQualityHealth health = VideoQualityHealth()
        ..load(rung(1)).noteStuck();
      Set<int> broken(List<HlsVariant> variants) =>
          health.brokenIn(VideoQualityLock.tableOfHls(variants));
      expect(broken(<HlsVariant>[_v(480, 1), _v(720, 2900000)]), <int>{1});
      expect(broken(<HlsVariant>[_v(720, 1500000)]), isEmpty);
      expect(broken(<HlsVariant>[_v(720, 2800000, codecs: 'hvc1')]), isEmpty);
    });

    test('描述完全相同的备用地址各记各的', () {
      final List<VideoQualityLock> twins = VideoQualityLock.tableOfHls(
        <HlsVariant>[_v(720, 2800000), _v(720, 2800000), _v(480, 1400000)],
      );
      int pickTwin(VideoQualityHealth health) =>
          twins.first.indexIn(twins, skip: health.brokenIn(twins));
      final VideoQualityHealth health = VideoQualityHealth()
        ..load(VideoQualityRung(twins, 0)).noteStuck();
      expect(pickTwin(health), 1);
      health.load(VideoQualityRung(twins, 1)).noteStuck();
      expect(pickTwin(health), 2);
    });
  });
}
