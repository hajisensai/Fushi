// IPTV 频道阵列：直播 / 点播分界、分组与顺序、无归组频道、上锁过滤、最近观看、切台步进。
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/iptv/iptv_channel_lineup.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:test/test.dart';

void main() {
  late FushiDatabase db;

  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> channel(String uid, String url) => db.upsertVideoBook(
    VideoBooksCompanion.insert(
      bookUid: uid,
      title: uid.split('-').last,
      videoPath: rootRegistry.toStored(url),
    ),
  );

  Future<int> group(String name, List<String> uids) async {
    final int id = await db.createMediaCollection(
      name,
      collectionType: 'playlist',
    );
    for (final String uid in uids) {
      await db.addToCollection(id, MediaKind.video, uid);
    }
    return id;
  }

  List<List<String>> uidsOf(IptvChannelLineup lineup) => <List<String>>[
    for (final IptvChannelLineupGroup g in lineup.groups)
      <String>[for (final VideoBookRow r in g.channels) r.bookUid],
  ];

  test('直播判定：看导入来源与地址，不看时长；点播文件不是直播', () {
    bool live(String uid, String? url) =>
        isLiveIptvChannel(bookUid: uid, url: url);
    const String uid = 'video/iptv/src-ch';
    expect(live(uid, 'http://tv.example/live/index.m3u8?token=a.mp4'), isTrue);
    expect(live(uid, 'http://tv.example/live/u/p/12'), isTrue);
    expect(live(uid, 'http://tv.example/12.ts'), isTrue);
    expect(live(uid, 'http://tv.example/12.flv'), isTrue);
    expect(live(uid, 'rtsp://tv.example/b'), isTrue);
    expect(live(uid, 'http://tv.example/movie/u/p/9.MP4?x=1'), isFalse);
    expect(live(uid, 'http://tv.example/series/u/p/9.mkv'), isFalse);
    expect(live(uid, 'D:/tv/9.ts'), isFalse);
    expect(live(uid, null), isFalse);
    expect(live('video/stream/x', 'http://tv.example/a.m3u8'), isFalse);
  });

  test('按合集分组、组内按成员序；点播与普通视频不进；没有归组的收在末尾', () async {
    await channel('video/iptv/s-a', 'http://tv/a.m3u8');
    await channel('video/iptv/s-b', 'http://tv/b.m3u8');
    await channel('video/iptv/s-c', 'http://tv/c.m3u8');
    await channel('video/iptv/s-loose', 'http://tv/loose.m3u8');
    await channel('video/iptv/s-film', 'http://tv/film.mp4');
    await channel('video/stream/x', 'http://tv/x.m3u8');
    final int news = await group('News', <String>[
      'video/iptv/s-b',
      'video/iptv/s-a',
      'video/iptv/s-film',
    ]);
    final int sports = await group('Sports', <String>[
      'video/iptv/s-c',
      'video/iptv/s-a',
    ]);
    await group('Films', <String>['video/iptv/s-film', 'video/stream/x']);

    final IptvChannelLineup lineup = await loadIptvChannelLineup(db);

    expect(uidsOf(lineup), <List<String>>[
      <String>['video/iptv/s-b', 'video/iptv/s-a'],
      <String>['video/iptv/s-c', 'video/iptv/s-a'],
      <String>['video/iptv/s-loose'],
    ]);
    expect(
      <int?>[
        for (final IptvChannelLineupGroup g in lineup.groups) g.collectionId,
      ],
      <int?>[news, sports, null],
    );
    expect(lineup.channels, hasLength(4));
    // 同一频道在两组里：从哪组打开就在哪组。
    expect(lineup.positionOf('video/iptv/s-a'), (group: 0, channel: 1));
    expect(lineup.positionOf('video/iptv/s-a', collectionId: sports), (
      group: 1,
      channel: 1,
    ));
    expect(lineup.positionOf('video/iptv/s-film'), isNull);
  });

  test('上锁合集里的频道整个不出现，不会漏进「没有归组」', () async {
    await channel('video/iptv/s-a', 'http://tv/a.m3u8');
    await channel('video/iptv/s-b', 'http://tv/b.m3u8');
    final int locked = await group('Locked', <String>['video/iptv/s-a']);
    await group('Open', <String>['video/iptv/s-b']);

    expect(
      uidsOf(
        await loadIptvChannelLineup(
          db,
          hidesCollection: (int id) => id == locked,
        ),
      ),
      <List<String>>[
        <String>['video/iptv/s-b'],
      ],
    );
    expect(
      (await loadIptvChannelLineup(db, hidesVideo: (_) => true)).isEmpty,
      isTrue,
    );
  });

  test('最近观看：按播放时刻倒序，没看过的不列，有上限', () async {
    for (final String id in <String>['a', 'b', 'c']) {
      await channel('video/iptv/s-$id', 'http://tv/$id.m3u8');
    }
    int now = 100;
    final VideoProgressStore store = VideoProgressStore(db, clock: () => now);
    await store.recordLivePlay(const VideoProgressKey('video/iptv/s-c'));
    now = 200;
    await store.recordLivePlay(const VideoProgressKey('video/iptv/s-a'));

    final IptvChannelLineup lineup = await loadIptvChannelLineup(db);
    List<String> recent({int limit = 12}) => <String>[
      for (final VideoBookRow r in lineup.recent(limit: limit)) r.bookUid,
    ];
    expect(recent(), <String>['video/iptv/s-a', 'video/iptv/s-c']);
    expect(recent(limit: 1), <String>['video/iptv/s-a']);
  });

  test('切台首尾相接；只有一个台时没有上一台 / 下一台', () {
    int? step(int length, int current, int delta) =>
        steppedIptvChannelIndex(length: length, current: current, delta: delta);
    expect(step(3, 1, 1), 2);
    expect(step(3, 2, 1), 0);
    expect(step(3, 0, -1), 2);
    expect(step(1, 0, 1), isNull);
    expect(step(3, -1, 1), isNull);
  });
}
