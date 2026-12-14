// 播放类来源的上报器：只在播放 / 暂停、跳转、换总长、换作品时重报，正常推进不刷新。
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/presence/presence_activity.dart';
import 'package:fushi/src/presence/presence_hub.dart';
import 'package:fushi/src/presence/presence_source_playback.dart';

class _Player extends ChangeNotifier {
  bool playing = false;
  Duration position = Duration.zero;
  Duration duration = const Duration(minutes: 24);

  void tick() => notifyListeners();
}

void main() {
  late DateTime now;
  late PresenceHub hub;
  late _Player player;
  late PresencePlaybackReporter reporter;

  PresenceActivity video(String uid) => PresenceActivity(
    kind: PresenceKind.video,
    subject: PresenceVideoSubject(uid),
    title: 'Show',
    progress: const PresenceEpisodeProgress(episode: 3),
    studyMediaKind: 'video',
    studyMediaKey: uid,
  );

  void report(String uid) => reporter.report(
    video(uid),
    source: player,
    isPlaying: () => player.playing,
    position: () => player.position,
    duration: () => player.duration,
  );

  setUp(() {
    now = DateTime(2026, 11, 28, 12);
    hub = PresenceHub(now: () => now);
    player = _Player();
    reporter = PresencePlaybackReporter(hub: hub, now: () => now);
  });

  tearDown(() {
    reporter.dispose();
    player.dispose();
    hub.dispose();
  });

  test('开播即报；正常推进不重报；跳转与暂停重报锚点', () {
    player.playing = true;
    report('v1');
    final PresenceActivity first = hub.current!;
    expect(first.subject, const PresenceVideoSubject('v1'));
    expect(first.playing, isTrue);
    expect(first.playbackPosition, Duration.zero);
    expect(first.playbackDuration, const Duration(minutes: 24));

    int notified = 0;
    hub.addListener(() => notified++);

    // 正常播放 10 秒：位置跟着墙钟走，不产生新动态。
    now = now.add(const Duration(seconds: 10));
    player.position = const Duration(seconds: 10);
    player.tick();
    expect(notified, 0);
    expect(identical(hub.current, first), isTrue);

    // 跳到 5 分钟：重报锚点。
    player.position = const Duration(minutes: 5);
    player.tick();
    expect(hub.current!.playbackPosition, const Duration(minutes: 5));
    expect(notified, 1);

    // 暂停：动态仍在槽位里但 playing=false，hub 不再选它。
    now = now.add(const Duration(seconds: 3));
    player.position = const Duration(minutes: 5, seconds: 3);
    player.playing = false;
    player.tick();
    expect(reporter.reported!.playing, isFalse);
    expect(
      reporter.reported!.playbackPosition,
      const Duration(minutes: 5, seconds: 3),
    );
    expect(hub.current, isNull);

    // 暂停中的位置抖动不重报；暂停中拖动重报。
    player.position = const Duration(minutes: 5, seconds: 4);
    player.tick();
    expect(
      reporter.reported!.playbackPosition,
      const Duration(minutes: 5, seconds: 3),
    );
    player.position = const Duration(minutes: 9);
    player.tick();
    expect(reporter.reported!.playbackPosition, const Duration(minutes: 9));
  });

  test('换作品重置锚点、补封面按当前位置重取锚；clear / dispose 清空并关槽', () {
    player.playing = true;
    report('v1');
    now = now.add(const Duration(seconds: 30));
    player.position = const Duration(seconds: 30);
    player.tick();
    expect(hub.current!.playbackPosition, Duration.zero);

    final Uri cover = Uri.parse('https://image.tmdb.org/t/p/w500/x.jpg');
    reporter.updateBase(
      (PresenceActivity base) => presenceWithCover(base, cover),
    );
    expect(hub.current!.remoteCoverUrl, cover);
    expect(
      hub.current!.playbackPosition,
      const Duration(seconds: 30),
      reason: '作品事实变了就按此刻位置重新取锚',
    );

    player.position = Duration.zero;
    report('v2');
    expect(hub.current!.subject, const PresenceVideoSubject('v2'));
    expect(hub.current!.remoteCoverUrl, isNull);

    reporter.clear();
    expect(hub.current, isNull);
    expect(hub.debugSlotCount, 1);
    // clear 之后不再盯播放器。
    player.position = const Duration(minutes: 10);
    player.tick();
    expect(reporter.reported, isNull);

    reporter.dispose();
    expect(hub.debugSlotCount, 0);
  });

  test('不给 source 时由调用方反复 report 驱动采样，内容不变不重报', () {
    int notified = 0;
    hub.addListener(() => notified++);
    player.playing = true;
    PresenceActivity base = video('v1');
    void drive() => reporter.report(
      base,
      isPlaying: () => player.playing,
      position: () => player.position,
      duration: () => player.duration,
    );
    drive();
    expect(notified, 1);
    now = now.add(const Duration(seconds: 5));
    player.position = const Duration(seconds: 5);
    drive();
    expect(notified, 1);
    base = video('v1');
    player.playing = false;
    drive();
    expect(reporter.reported!.playing, isFalse);
  });

  test('presenceRemoteCoverUrl 只收 http(s)', () {
    expect(presenceRemoteCoverUrl('C:/covers/a.jpg'), isNull);
    expect(presenceRemoteCoverUrl('file:///a.jpg'), isNull);
    expect(
      presenceRemoteCoverUrl('https://coverartarchive.org/release/x/front'),
      isNotNull,
    );
  });

  test('拷贝助手不丢字段：播放事实 / 封面 / 作品页各换各的，其余原样保留', () {
    final Uri cover = Uri.parse('https://img.example/c.jpg');
    final Uri page = Uri.parse('https://vndb.org/v17');
    final PresenceActivity base = PresenceActivity(
      kind: PresenceKind.game,
      subject: const PresenceGameSubject('g1', adult: false),
      title: 'T',
      remoteCoverUrl: cover,
      remotePageUrl: page,
      startedAt: DateTime.utc(2026, 12, 14),
      playbackPosition: const Duration(seconds: 5),
      studyMediaKind: 'game',
      studyMediaKey: 'g1',
    );
    final PresenceActivity played = presenceWithPlayback(
      base,
      playing: false,
      position: null,
      duration: null,
    );
    expect(played.playbackPosition, isNull, reason: '可以清成 null');
    expect(played.playing, isFalse);
    expect(played.remotePageUrl, page);
    expect(played.remoteCoverUrl, cover);
    expect(played.startedAt, base.startedAt);
    expect(played.studyMediaKey, 'g1');

    final PresenceActivity recovered = presenceWithCover(base, null);
    expect(recovered.remoteCoverUrl, isNull);
    expect(recovered.remotePageUrl, page, reason: '补封面不动作品页');
    expect(recovered.playbackPosition, base.playbackPosition);

    final PresenceActivity linked = base.withScrapedLinks(
      cover: null,
      page: null,
    );
    expect(linked.remotePageUrl, isNull);
    expect(linked == base, isFalse, reason: '作品页参与相等判定');
    expect(base.copyWith() == base, isTrue);
  });

  test('presenceRemoteUrl 与封面同一判据：只收带主机的 http(s)', () {
    expect(presenceRemoteUrl('https://anidb.net/anime/1'), isNotNull);
    expect(presenceRemoteUrl('file:///C:/a.html'), isNull);
    expect(presenceRemoteUrl('C:/a.html'), isNull);
    expect(presenceRemoteUrl(''), isNull);
    expect(presenceRemoteUrl(null), isNull);
  });
}
