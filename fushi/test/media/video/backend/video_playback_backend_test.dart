import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/backend/video_playback_backend.dart';
import 'package:fushi/src/media/video/disc/remote_disc_menu_source.dart';
import 'package:fushi/src/media/video/netflix_metadata.dart'
    show WebVideoCoverFetcher;
import 'package:fushi/src/media/video/remote_client_teardown.dart';
import 'package:fushi/src/media/video/session/video_episode_session.dart';
import 'package:fushi/src/media/video/web_video_session.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/remote_cover_fetcher.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoInfo;

/// 不持有连接的来源（媒体服务器 / 在线源的替身）。
class _PlainClient implements RemoteVideoClient {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

/// 持有连接的流客户端：记关闭次数。
class _OwnedClient implements RemoteVideoClient, RemoteVideoClientConnections {
  int closed = 0;

  @override
  void close() => closed++;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

/// 互联 host 的替身：只用于类型判定。
class _HostClient implements InterconnectSyncBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

/// 在线视频源的替身：有来源身份与重开规格，带封面能力。
class _ReopenClient
    implements RemoteVideoClient, RemoteVideoReopenSpec, RemoteCoverFetcher {
  @override
  String get remoteLibrarySourceId => 'src';

  @override
  String? reopenSpecFor(String videoId) => 'spec:$videoId';

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

class _FakeWebSession implements WebVideoSession {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

class _FakeDisc implements RemoteDiscMenuSource {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

const RemoteVideoInfo _a = RemoteVideoInfo(id: 'a', title: 'A');
const RemoteVideoInfo _b = RemoteVideoInfo(id: 'b', title: 'B');
const RemoteVideoInfo _c = RemoteVideoInfo(id: 'c', title: 'C');

const EpisodeProgressKey _bookKey = EpisodeProgressKey('book', 3);

RemoteVideoPlaybackBackend _remote({
  RemoteVideoClient? client,
  bool ownsClient = false,
  bool handedOver = true,
  List<RemoteVideoInfo>? members,
  RemoteVideoInfo launchInfo = _b,
}) => RemoteVideoPlaybackBackend(
  launchInfo: launchInfo,
  client: client ?? _PlainClient(),
  ownsClient: ownsClient,
  handedOver: handedOver,
  members: members,
);

/// 架构重构 H7：播放页按后端不同的决策写在 [VideoPlaybackBackend] 里一次。这些测试
/// 直接实例化各后端，钉住原先散在页面里的判断（远端断点键、合集成员跟随、host 定位、
/// 自建客户端的收尾），取代对页面源码的字符串扫描。
void main() {
  group('各后端的能力回答', () {
    test('本机库书：书键、落库、不渲染在站点页面', () {
      const VideoPlaybackBackend local = LocalVideoPlaybackBackend();
      expect(local.remote, isNull);
      expect(local.remoteDisc, isNull);
      expect(local.subtitleAppliesInMemory, isFalse);
      expect(
        local.progressKeyOf(
          const EpisodeIdentity(
            listIndex: 1,
            progressKey: EpisodeProgressKey('other', 1),
          ),
          bookKey: _bookKey,
        ),
        _bookKey,
      );
    });

    test('网页档：站点会话在后端上，进度按书', () {
      final WebVideoSession session = _FakeWebSession();
      final WebVideoPlaybackBackend web = WebVideoPlaybackBackend(session);
      expect(web.session, same(session));
      expect(web.remote, isNull);
      expect(web.subtitleAppliesInMemory, isFalse);
      expect(
        web.progressKeyOf(EpisodeIdentity.unopened, bookKey: _bookKey),
        _bookKey,
      );
    });

    test('流式原盘：没有本机库行，字幕只在内存里应用', () {
      final RemoteDiscMenuSource disc = _FakeDisc();
      final VideoPlaybackBackend backend = RemoteDiscVideoPlaybackBackend(disc);
      expect(backend.remoteDisc, same(disc));
      expect(backend.subtitleAppliesInMemory, isTrue);
      expect(backend.remote, isNull);
    });

    test('远端：断点键取这一程的身份，字幕只在内存里应用', () {
      final RemoteVideoPlaybackBackend remote = _remote();
      expect(remote.remote, same(remote));
      expect(remote.subtitleAppliesInMemory, isTrue);
      const EpisodeIdentity identity = EpisodeIdentity(
        listIndex: 2,
        progressKey: EpisodeProgressKey('member', 0),
        hostEpisodeIndex: HostEpisodeIndex.single,
      );
      expect(
        remote.progressKeyOf(identity, bookKey: _bookKey),
        const EpisodeProgressKey('member', 0),
      );
    });
  });

  group('远端：合集连播成员', () {
    test('成员 >1 才成合集；当前条目跟随当前成员', () {
      expect(_remote(members: const <RemoteVideoInfo>[_b]).isCollection, false);
      final RemoteVideoPlaybackBackend remote = _remote(
        members: const <RemoteVideoInfo>[_a, _b, _c],
      );
      expect(remote.isCollection, isTrue);
      expect(remote.info, same(_b), reason: '起播前是打开的那一条');
      remote.activateMember(2);
      expect(remote.info, same(_c));
      expect(remote.launchInfo, same(_b), reason: '打开的那一条不随换集变');
      remote.activateMember(99);
      expect(remote.info, same(_c), reason: '越界钳到最后一个成员');
      remote.resetActiveMember();
      expect(remote.info, same(_b), reason: '重试前回到打开的那一条');
    });

    test('非合集换集不动当前条目', () {
      final RemoteVideoPlaybackBackend remote = _remote();
      remote.activateMember(1);
      expect(remote.info, same(_b));
    });

    test('某一程的条目：合集是那个成员，其余是本页条目', () {
      final RemoteVideoPlaybackBackend collection = _remote(
        members: const <RemoteVideoInfo>[_a, _b, _c],
      );
      expect(
        collection.infoFor(
          collection.episodeIdentity(
            0,
            bookUid: 'b',
            streamBookEpisodes: false,
          ),
        ),
        same(_a),
      );
      final RemoteVideoPlaybackBackend single = _remote();
      expect(
        single.infoFor(
          single.episodeIdentity(4, bookUid: 'b', streamBookEpisodes: false),
        ),
        same(_b),
      );
    });
  });

  group('远端：跨来源合集，每个成员按自己的来源取流（拍板台 pr4581-remote-sources）', () {
    test('成员的来源：表里有的用表里的，其余是打开时的来源；当前来源跟随当前成员', () {
      final _PlainClient launch = _PlainClient();
      final _HostClient other = _HostClient();
      final RemoteVideoPlaybackBackend remote = RemoteVideoPlaybackBackend(
        launchInfo: _b,
        client: launch,
        ownsClient: false,
        handedOver: true,
        members: const <RemoteVideoInfo>[_a, _b, _c],
        memberClients: <String, RemoteVideoClient>{'c': other},
      );
      expect(remote.clientOf(_a), same(launch));
      expect(remote.clientOf(_c), same(other));
      expect(
        remote.clientFor(
          remote.episodeIdentity(2, bookUid: 'b', streamBookEpisodes: false),
        ),
        same(other),
      );
      expect(remote.client, same(launch), reason: '起播成员归打开时的来源');
      remote.activateMember(2);
      expect(remote.client, same(other), reason: '换到别的来源的成员，能力查询跟着换');
      expect(
        remote.capability<InterconnectSyncBackend>(),
        same(other),
        reason: '当前成员的来源是互联 host，互联能力可取',
      );
    });

    test('只关本页自建的打开时来源，成员来源归调用方', () async {
      final _OwnedClient launch = _OwnedClient();
      final _OwnedClient member = _OwnedClient();
      final RemoteVideoPlaybackBackend remote = RemoteVideoPlaybackBackend(
        launchInfo: _b,
        client: launch,
        ownsClient: true,
        handedOver: true,
        members: const <RemoteVideoInfo>[_a, _b],
        memberClients: <String, RemoteVideoClient>{'a': member},
      );
      remote.activateMember(0);
      remote.release(RemoteClientTeardown());
      await Future<void>.delayed(Duration.zero);
      expect(launch.closed, 1);
      expect(member.closed, 0);
    });
  });

  group('远端：一程的身份（三种「第几集」只在这里换算）', () {
    test('合集连播：键是成员 id，host 集序号恒 single', () {
      final EpisodeIdentity identity = _remote(
        members: const <RemoteVideoInfo>[_a, _b, _c],
      ).episodeIdentity(5, bookUid: 'b', streamBookEpisodes: false);
      expect(identity.listIndex, 2, reason: '越界钳到最后一个成员');
      expect(identity.progressKey, const EpisodeProgressKey('c', 0));
      expect(identity.hostEpisodeIndex, HostEpisodeIndex.single);
    });

    test('host 播放列表 / 单视频：键是书 + 集下标，host 集序号 = 列表位置', () {
      final EpisodeIdentity identity = _remote().episodeIdentity(
        3,
        bookUid: 'book',
        streamBookEpisodes: false,
      );
      expect(identity.listIndex, 3);
      expect(identity.progressKey, const EpisodeProgressKey('book', 3));
      expect(identity.hostEpisodeIndex, const HostEpisodeIndex(3));
    });

    test('每集一本流媒体书的列表：键恒为本书单独打开时那一个', () {
      final EpisodeIdentity identity = _remote(
        members: const <RemoteVideoInfo>[_a, _b, _c],
      ).episodeIdentity(2, bookUid: 'book', streamBookEpisodes: true);
      expect(identity.listIndex, 2);
      expect(identity.progressKey, const EpisodeProgressKey('book', 0));
      expect(identity.hostEpisodeIndex, HostEpisodeIndex.single);
    });
  });

  group('远端：调用方交进来的句柄', () {
    test('交进来的条目 / 客户端可取，本页解析出来的为 null', () {
      final _PlainClient client = _PlainClient();
      final RemoteVideoPlaybackBackend handed = _remote(client: client);
      expect(handed.handedOverInfo, same(_b));
      expect(handed.handedOverClient, same(client));
      final RemoteVideoPlaybackBackend resolved = _remote(handedOver: false);
      expect(resolved.handedOverInfo, isNull);
      expect(resolved.handedOverClient, isNull);
    });
  });

  group('收尾：只关本页自建的客户端，且等在途收尾用完', () {
    test('自建客户端：在途收尾结束后才关（BUG-5012）', () async {
      final _OwnedClient client = _OwnedClient();
      final RemoteClientTeardown teardown = RemoteClientTeardown();
      final Completer<void> stopReport = Completer<void>();
      final Future<void> tracked = teardown.track(() => stopReport.future);
      _remote(client: client, ownsClient: true).release(teardown);
      await Future<void>.delayed(Duration.zero);
      expect(client.closed, 0, reason: '停止上报还要用这只客户端');
      stopReport.complete();
      await tracked;
      await Future<void>.delayed(Duration.zero);
      expect(client.closed, 1);
    });

    test('归调用方的客户端不碰', () async {
      final _OwnedClient client = _OwnedClient();
      _remote(client: client).release(RemoteClientTeardown());
      await Future<void>.delayed(Duration.zero);
      expect(client.closed, 0);
    });

    test('其余后端没有要收尾的资源', () {
      const LocalVideoPlaybackBackend().release(RemoteClientTeardown());
      WebVideoPlaybackBackend(
        _FakeWebSession(),
      ).release(RemoteClientTeardown());
      RemoteDiscVideoPlaybackBackend(
        _FakeDisc(),
      ).release(RemoteClientTeardown());
    });
  });

  group('来源能力：页面按能力取，不问后端类型', () {
    test('远端：客户端实现了哪种能力就给哪种，没实现的为 null', () {
      final _HostClient host = _HostClient();
      final RemoteVideoPlaybackBackend remote = _remote(client: host);
      expect(remote.capability<InterconnectSyncBackend>(), same(host));
      expect(remote.capability<RemoteVideoClient>(), same(host));
      expect(remote.capability<RemoteVideoReopenSpec>(), isNull);
      expect(_remote().capability<InterconnectSyncBackend>(), isNull);
    });

    test('网页档的封面能力是站点取图器，其余能力没有', () {
      final VideoPlaybackBackend web = WebVideoPlaybackBackend(
        _FakeWebSession(),
      );
      expect(web.capability<RemoteCoverFetcher>(), isA<WebVideoCoverFetcher>());
      expect(web.capability<RemoteVideoClient>(), isNull);
      expect(web.capability<RemoteVideoStreamHeaders>(), isNull);
    });

    test('本机库书与流式原盘没有来源能力', () {
      for (final VideoPlaybackBackend backend in <VideoPlaybackBackend>[
        const LocalVideoPlaybackBackend(),
        RemoteDiscVideoPlaybackBackend(_FakeDisc()),
      ]) {
        expect(backend.capability<RemoteCoverFetcher>(), isNull);
        expect(backend.capability<RemoteVideoClient>(), isNull);
      }
    });
  });

  group('收藏来源身份与入库流判定（BUG-5402 / BUG-3490）', () {
    test('调用方交进来的客户端：记来源身份与重开规格，不是入库流', () {
      final RemoteVideoPlaybackBackend remote = _remote(
        client: _ReopenClient(),
      );
      expect(remote.favoriteOriginSourceId, 'src');
      expect(remote.favoriteOriginLocatorFor('ep1'), 'spec:ep1');
      expect(remote.streamsLibraryEntry, isFalse);
    });

    test('本页按库行解析出的客户端：不记来源身份，是入库流', () {
      final RemoteVideoPlaybackBackend remote = _remote(
        client: _ReopenClient(),
        handedOver: false,
      );
      expect(remote.favoriteOriginSourceId, isNull);
      expect(remote.favoriteOriginLocatorFor('ep1'), isNull);
      expect(remote.streamsLibraryEntry, isTrue);
    });

    test('没有重开能力的来源不给重开规格', () {
      final RemoteVideoPlaybackBackend remote = _remote(
        client: _ReopenClientWithoutSpec(),
      );
      expect(remote.favoriteOriginSourceId, 'plain');
      expect(remote.favoriteOriginLocatorFor('ep1'), isNull);
    });

    test('其余后端都没有收藏来源身份，也不是入库流', () {
      for (final VideoPlaybackBackend backend in <VideoPlaybackBackend>[
        const LocalVideoPlaybackBackend(),
        WebVideoPlaybackBackend(_FakeWebSession()),
        RemoteDiscVideoPlaybackBackend(_FakeDisc()),
      ]) {
        expect(backend.favoriteOriginSourceId, isNull);
        expect(backend.favoriteOriginLocatorFor('ep1'), isNull);
        expect(backend.streamsLibraryEntry, isFalse);
      }
    });
  });
}

/// 有来源身份、但没有重开规格能力的来源（媒体服务器 / 互联对端的替身）。
class _ReopenClientWithoutSpec implements RemoteVideoClient {
  @override
  String get remoteLibrarySourceId => 'plain';

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}
