import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/youtube_subscriptions.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/host_platform.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';
import 'package:fushi_core/fushi_core.dart';

const String _a =
    'https://www.youtube.com/feeds/videos.xml?playlist_id=PLalpha';
const String _b = 'https://www.youtube.com/feeds/videos.xml?playlist_id=PLbeta';
const String _old = 'AAAAAAAAAAA';
const String _new = 'BBBBBBBBBBB';

YoutubeSubscriptionFeed _feed(String url, List<String> ids) =>
    YoutubeSubscriptionFeed(
      url: url,
      title: url == _a ? 'Alpha' : 'Beta',
      videos: <YoutubeSubscriptionVideo>[
        for (final String id in ids)
          YoutubeSubscriptionVideo(
            id: id,
            title: id,
            author: 'Author',
            published: DateTime.utc(2026, 1, id == _old ? 1 : 2),
          ),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FushiDatabase db;
  late PreferencesRepository prefs;
  late Future<YoutubeSubscriptionFeed> Function(String) fetch;
  late List<YoutubeSubscriptions> owners;

  YoutubeSubscriptions model() {
    final YoutubeSubscriptions instance = YoutubeSubscriptions(
      prefs,
      load: (String url) => fetch(url),
    );
    owners.add(instance);
    return instance;
  }

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    owners = <YoutubeSubscriptions>[];
    fetch = (String url) async => _feed(url, <String>[_old]);
  });

  tearDown(() async {
    debugHostPlatformOverride = null;
    for (final YoutubeSubscriptions owner in owners) {
      owner.dispose();
    }
    prefs.dispose();
    await db.close();
  });

  test('合流按视频去重和倒序；已看跨列表、重开保留，最后一份移除时回收', () async {
    final YoutubeSubscriptions first = model();
    await first.subscribe(_a);
    await first.subscribe(_a);
    fetch = (String url) async => _feed(url, <String>[_old, _new]);
    await first.subscribe(_b);
    expect(first.feeds, hasLength(2));
    expect(first.videos().map((YoutubeSubscriptionVideo v) => v.id), <String>[
      _new,
      _old,
    ]);
    expect(first.videos(url: _a).single.id, _old);
    await first.markWatched(_old);
    await prefs.loadFromDb();
    final YoutubeSubscriptions restored = model();
    expect(restored.isWatched(_old), isTrue);
    await restored.unsubscribe(_a);
    expect(first.feeds.single.url, _b);
    expect(first.isWatched(_old), isTrue);
    await first.setWatched(_old, false);
    expect(restored.isWatched(_old), isFalse);
    await first.markWatched(_old);
    await first.unsubscribe(_b);
    expect(restored.feeds, isEmpty);
    expect(restored.isWatched(_old), isFalse);
  });

  test('刷新一条失败不清缓存、不挡其他订阅，成功后撤销错误', () async {
    final YoutubeSubscriptions owner = model();
    await owner.subscribe(_a);
    await owner.subscribe(_b);
    fetch = (String url) async {
      if (url == _a) throw const FormatException('offline');
      return _feed(url, <String>[_new]);
    };
    await owner.refresh();
    expect(owner.failedUrls, <String>{_a});
    expect(owner.videos(url: _a).single.id, _old);
    expect(owner.videos(url: _b).single.id, _new);
    fetch = (String url) async => _feed(url, <String>[_new]);
    await owner.refresh();
    expect(owner.failedUrls, isEmpty);
    expect(owner.videos().single.id, _new);
  });

  test('刷新共享同一请求，旧回复不覆盖退订后重新加入的频道与观看标记', () async {
    final YoutubeSubscriptions owner = model();
    await owner.subscribe(_a);
    final Completer<YoutubeSubscriptionFeed> oldReply =
        Completer<YoutubeSubscriptionFeed>();
    fetch = (String _) => oldReply.future;
    final Future<void> pending = owner.refresh();
    expect(owner.refresh(), same(pending));
    expect(owner.refreshing, isTrue);
    await owner.unsubscribe(_a);
    fetch = (String url) async => _feed(url, <String>[_new]);
    await owner.subscribe(_a);
    await owner.markWatched(_new);
    oldReply.complete(_feed(_a, <String>[_old]));
    await pending;
    expect(owner.refreshing, isFalse);
    expect(owner.videos().single.id, _new);
    expect(owner.isWatched(_new), isTrue);
  });

  test('退订后迟到的重复添加和合并刷新不能恢复频道', () async {
    final YoutubeSubscriptions owner = model();
    await owner.subscribe(_a);
    await owner.subscribe(_b);
    final Completer<YoutubeSubscriptionFeed> stale =
        Completer<YoutubeSubscriptionFeed>();
    int calls = 0;
    fetch = (String url) async {
      if (url == _b) return _feed(_b, <String>[_new]);
      calls++;
      return stale.future;
    };
    final Future<void> refresh = owner.refresh();
    expect(owner.refresh(), same(refresh));
    final Future<void> rejected = expectLater(
      owner.subscribe('@same'),
      throwsStateError,
    );
    await owner.unsubscribe(_a);
    stale.complete(_feed(_a, <String>[_old]));
    await Future.wait(<Future<void>>[refresh, rejected]);
    expect(calls, 2, reason: '两个刷新共用一次拉取，另一次是显式添加');
    expect(owner.feeds.single.url, _b);
    expect(owner.videos().single.id, _new);
    expect(model().feeds.single.url, _b);
  });

  test('释放后迟到的刷新不写回；iOS 不展示缓存且不发请求', () async {
    final YoutubeSubscriptions owner = model();
    await owner.subscribe(_a);
    final String before = prefs.get(kYoutubeSubscriptionsPref);
    final Completer<YoutubeSubscriptionFeed> reply =
        Completer<YoutubeSubscriptionFeed>();
    fetch = (String _) => reply.future;
    final Future<void> pending = owner.refresh();
    owners.remove(owner);
    owner.dispose();
    reply.complete(_feed(_a, <String>[_new]));
    await pending;
    expect(prefs.get(kYoutubeSubscriptionsPref), before);
    debugHostPlatformOverride = HostPlatform.ios;
    fetch = (String _) async => fail('iOS 不应请求订阅');
    final YoutubeSubscriptions blocked = model();
    expect(blocked.feeds, isEmpty);
    await blocked.refresh();
    await expectLater(blocked.subscribe(_b), throwsStateError);
  });

  test('损坏的订阅缓存不会在开页时崩溃或被覆盖，显式重置后可以订阅', () async {
    await prefs.set(kYoutubeSubscriptionsPref, '{');
    final YoutubeSubscriptions owner = model();
    expect(owner.cacheInvalid, isTrue);
    await expectLater(owner.subscribe(_a), throwsStateError);
    expect(prefs.get(kYoutubeSubscriptionsPref), '{');
    await prefs.set(kYoutubeSubscriptionsPref, '{"feeds":[42]}');
    expect(owner.cacheInvalid, isTrue);
    await owner.resetInvalidCache();
    expect(owner.cacheInvalid, isFalse);
    await owner.subscribe(_b);
    expect(owner.feeds.single.url, _b);
  });

  test('BUG-6310：未订阅频道并发添加两次，第一次完成后退订，第二次迟到不得复活频道', () async {
    final YoutubeSubscriptions owner = model();
    final Completer<YoutubeSubscriptionFeed> first =
        Completer<YoutubeSubscriptionFeed>();
    final Completer<YoutubeSubscriptionFeed> second =
        Completer<YoutubeSubscriptionFeed>();
    int calls = 0;
    fetch = (String _) => ++calls == 1 ? first.future : second.future;

    final Future<YoutubeSubscriptionFeed> sub1 = owner.subscribe('@alpha');
    final Future<YoutubeSubscriptionFeed> sub2 = owner.subscribe('@alpha');

    first.complete(_feed(_a, <String>[_old]));
    await sub1;
    expect(owner.feeds.single.url, _a);

    await owner.unsubscribe(_a);
    expect(owner.feeds, isEmpty);

    second.complete(_feed(_a, <String>[_new]));
    await expectLater(sub2, throwsStateError);
    expect(owner.feeds, isEmpty);
    expect(model().feeds, isEmpty);
  });
}
