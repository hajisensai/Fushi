import 'dart:convert';

import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/media/greader/greader_api.dart';
import 'package:fushi_engine/media/greader/greader_models.dart';
import 'package:fushi_engine/media/greader/greader_service.dart';
import 'package:test/test.dart';

import 'fake_greader_server.dart';

class _Prefs implements PrefStore {
  final Map<String, Object?> values = <String, Object?>{};

  @override
  Object? getPref(String key, {Object? defaultValue}) =>
      values.containsKey(key) ? values[key] : defaultValue;

  @override
  Future<void> setPref(String key, Object? value) async => values[key] = value;
}

/// FreshRSS 的 id 是 16 位微秒时间戳：正好是裸写会被 Miniflux 当成十六进制的那种。
const int _base = 1700000000000000;

String _id(int n) => greaderItemId('${_base + n}')!;

Matcher _fails(GReaderFailure failure) => throwsA(
  isA<GReaderException>().having(
    (GReaderException e) => e.failure,
    'failure',
    failure,
  ),
);

void main() {
  late FakeGReaderServer server;
  late _Prefs prefs;
  late GReaderService service;

  Future<void> start(FakeGReaderKind kind, {int articles = 3}) async {
    server = await FakeGReaderServer.start(kind);
    addTearDown(server.close);
    server.articles.addAll(<FakeArticle>[
      for (int n = 1; n <= articles; n++)
        FakeArticle(_base + n, n.isOdd ? 1 : 2),
    ]);
    prefs = _Prefs();
    service = GReaderService(prefs: prefs);
    addTearDown(service.dispose);
  }

  Future<void> signIn() => service.signIn(
    server: server.site.toString(),
    username: 'alice',
    password: server.password,
  );

  /// 重启：同一份偏好，新的服务对象。
  void restart() {
    final GReaderService next = GReaderService(prefs: prefs);
    addTearDown(next.dispose);
    service = next;
  }

  test('条目 id 的几种写法归一成同一个，发出去的一律是带前缀的长写法', () {
    expect(greaderItemId('12345'), '0000000000003039');
    expect(
      greaderItemId('tag:google.com,2005:reader/item/3039'),
      '0000000000003039',
    );
    expect(
      greaderItemId('1700000000000001'),
      greaderItemId('tag:google.com,2005:reader/item/00060a24181e4001'),
    );
    expect(greaderItemId('-1'), 'ffffffffffffffff');
    for (final String bad in <String>['', '0', 'zz', 'tag:google.com']) {
      expect(greaderItemId(bad), isNull, reason: bad);
    }
    expect(
      greaderLongItemId('0000000000003039'),
      'tag:google.com,2005:reader/item/0000000000003039',
    );
  });

  test('服务器地址：没写协议按 https，拒绝夹带账号 / 查询串 / 别的协议', () {
    expect(greaderBaseCandidates(' rss.test/ ').map((Uri u) => '$u'), <String>[
      'https://rss.test',
      'https://rss.test/api/greader.php',
    ]);
    expect(
      greaderBaseCandidates(
        'http://nas:8080/rss/api/greader.php',
      ).map((Uri u) => '$u'),
      <String>['http://nas:8080/rss/api/greader.php'],
    );
    for (final String bad in <String>[
      '',
      'ftp://rss.test',
      'https://a:b@rss.test',
      'https://rss.test/?x=1',
    ]) {
      expect(() => greaderBaseCandidates(bad), throwsFormatException);
    }
  });

  for (final FakeGReaderKind kind in FakeGReaderKind.values) {
    group(kind.name, () {
      test('只填站点地址就能登录，列出订阅与文章，标已读 / 收藏送达', () async {
        await start(kind);
        await signIn();
        expect(service.account!.username, 'alice');
        await service.refresh();
        expect(
          service.subscriptions.map((GReaderSubscription s) => s.title),
          <String>['Feed 1', 'Feed 2'],
        );
        expect(service.subscriptions.first.folder, 'News');
        // Miniflux 不提供未读数：说「不知道」，不说 0。
        expect(
          service.unreadCount('feed/1'),
          kind == FakeGReaderKind.freshRss ? 2 : isNull,
        );

        final GReaderListing listing = await service.open('feed/1');
        expect(listing.failure, isNull);
        expect(listing.ids, <String>[_id(3), _id(1)]);
        final GReaderEntry entry = service.entry(_id(3))!;
        expect(entry.title, 'Article ${_base + 3}');
        expect(entry.link.toString(), 'https://news.test/${_base + 3}');
        expect((entry.read, entry.starred), (false, false));

        await service.mark(
          <String>[_id(3)],
          flag: GReaderFlag.read,
          value: true,
        );
        await service.mark(
          <String>[_id(1)],
          flag: GReaderFlag.starred,
          value: true,
        );
        await service.submitPending();
        expect(service.pendingCount, 0);
        expect(server.articles[2].read, isTrue);
        expect(server.articles[0].starred, isTrue);

        final GReaderListing starred = await service.open(
          GReaderStream.starred,
        );
        expect(starred.ids, <String>[_id(1)]);
        final GReaderListing unread = await service.open(GReaderStream.unread);
        expect(unread.ids, <String>[_id(2), _id(1)]);
      });

      test('分页：id 按 continuation 取全，标题 50 篇一批；边标边翻不漏', () async {
        await start(kind, articles: 120);
        server.idsPage = 40;
        await signIn();
        final GReaderListing unread = await service.open(GReaderStream.unread);
        expect(unread.ids, hasLength(kGReaderPageSize));
        // 已显示的都标成已读：未读流整体前移，再翻不能跳过同样多篇。
        await service.mark(
          unread.ids.toList(),
          flag: GReaderFlag.read,
          value: true,
        );
        await service.submitPending();
        while (unread.hasMore) {
          await service.more(unread);
        }
        expect(unread.failure, isNull);
        expect(unread.ids, <String>[for (int n = 120; n >= 1; n--) _id(n)]);

        final GReaderListing feed = await service.open('feed/2');
        expect(
          server.log.where((String l) => l.endsWith('items/ids')).length,
          lessThanOrEqualTo(5),
          reason: '订阅自己的流翻到再取，不一次取全',
        );
        while (feed.hasMore) {
          await service.more(feed);
        }
        expect(feed.ids, hasLength(60));
        expect(feed.ids.toSet(), hasLength(60));
      });

      test('令牌失效：用保存的密码换新令牌重放，改动不丢', () async {
        await start(kind);
        await signIn();
        await service.open('feed/1');
        server.session = 'alice/2';
        await service.mark(
          <String>[_id(1)],
          flag: GReaderFlag.read,
          value: true,
        );
        await service.submitPending();
        expect(service.problem, isNull);
        expect(service.pendingCount, 0);
        expect(server.articles[0].read, isTrue);
        restart();
        server.log.clear();
        await service.refresh();
        expect(server.logins, 0, reason: '新令牌已经存下');
      });

      test('密码也失效：报要重新登录，不自动反复试，改动留着；重新登录后补发', () async {
        await start(kind);
        await signIn();
        await service.open('feed/1');
        server
          ..session = 'alice/2'
          ..password = 'changed'
          ..log.clear();
        await service.mark(
          <String>[_id(1)],
          flag: GReaderFlag.read,
          value: true,
        );
        await service.submitPending();
        expect(service.problem, GReaderFailure.signInRejected);
        await service.submitPending();
        await service.submitPending();
        expect(server.logins, 1);
        expect(service.pendingCount, 1);
        expect(service.entry(_id(1))!.read, isTrue);

        await signIn();
        expect(service.pendingCount, 1, reason: '同一账号重新登录不清队列');
        await service.submitPending();
        expect(service.pendingCount, 0);
        expect(server.articles[0].read, isTrue);
      });
    });
  }

  test('登录：密码不对、地址不对、服务器出错分得开；失败不留下账号', () async {
    await start(FakeGReaderKind.freshRss);
    Future<void> attempt(String address, String password) =>
        service.signIn(server: address, username: 'alice', password: password);
    await expectLater(
      attempt('${server.site}', 'nope'),
      _fails(GReaderFailure.signInRejected),
    );
    await expectLater(
      attempt('${server.site}/elsewhere', server.password),
      _fails(GReaderFailure.notAService),
    );
    expect(service.account, isNull);
    expect(service.problem, isNull);
    expect(prefs.values, isEmpty);
    await server.close();
    await expectLater(
      attempt('${server.site}', server.password),
      _fails(GReaderFailure.unavailable),
    );
  });

  test('离线：改动落盘并立即显示，重启后仍在，恢复后按最后一次的值补发一遍', () async {
    await start(FakeGReaderKind.freshRss);
    await signIn();
    await service.refresh();
    await service.open('feed/1');
    server.failWith = 503;
    await service.mark(<String>[_id(1)], flag: GReaderFlag.read, value: true);
    await service.mark(
      <String>[_id(1)],
      flag: GReaderFlag.starred,
      value: true,
    );
    await service.mark(<String>[_id(3)], flag: GReaderFlag.read, value: true);
    await service.mark(<String>[_id(3)], flag: GReaderFlag.read, value: false);
    await service.submitPending();
    expect(service.problem, GReaderFailure.unavailable);
    expect(service.unreadCount('feed/1'), 1);
    expect(service.unreadCount(GReaderStream.all), 2);

    restart();
    expect(service.pendingCount, 3);
    expect(service.unreadCount('feed/1'), 1);
    final GReaderListing offline = await service.open('feed/1');
    expect(offline.failure, GReaderFailure.unavailable);
    expect(offline.hasMore, isFalse);
    expect(offline.ids, <String>[_id(3), _id(1)]);
    expect(service.entry(_id(1))!.read, isTrue);
    expect(service.entry(_id(3))!.read, isFalse);
    expect(server.edits, isEmpty);

    server.failWith = null;
    await service.submitPending();
    expect(service.problem, isNull);
    expect(service.pendingCount, 0);
    expect(server.edits.toSet(), <String>{
      '+read:${_base + 1}',
      '+starred:${_base + 1}',
      '-read:${_base + 3}',
    });
    expect(service.unreadCount('feed/1'), 1, reason: '送达后不重复扣');
    restart();
    expect(service.pendingCount, 0);
  });

  test('离线连标多篇只排一次补发', () async {
    await start(FakeGReaderKind.freshRss, articles: 20);
    await signIn();
    final GReaderListing listing = await service.open(GReaderStream.all);
    server
      ..failWith = 503
      ..log.clear();
    for (final String id in listing.ids) {
      await service.mark(<String>[id], flag: GReaderFlag.read, value: true);
    }
    await service.submitPending();
    expect(service.pendingCount, 20);
    expect(server.log.length, lessThanOrEqualTo(3));
  });

  test('服务器收到了但应答断了：留在队列，再发一遍，结果一样', () async {
    await start(FakeGReaderKind.freshRss);
    await signIn();
    await service.refresh();
    await service.open('feed/1');
    server.dropEditReply = true;
    await service.mark(<String>[_id(1)], flag: GReaderFlag.read, value: true);
    await service.submitPending();
    expect(service.problem, GReaderFailure.unavailable);
    expect(service.pendingCount, 1);
    server.dropEditReply = false;
    await service.refresh();
    expect(service.pendingCount, 0);
    expect(server.articles[0].read, isTrue);
    expect(service.unreadCount('feed/1'), 1);
  });

  test('发送途中又改了同一篇：前一次送达不清掉后一次', () async {
    await start(FakeGReaderKind.freshRss);
    await signIn();
    await service.open('feed/1');
    server.duringEdit = () async {
      server.duringEdit = null;
      await service.mark(
        <String>[_id(1)],
        flag: GReaderFlag.read,
        value: false,
      );
    };
    await service.mark(<String>[_id(1)], flag: GReaderFlag.read, value: true);
    await service.submitPending();
    await service.submitPending();
    expect(server.edits, <String>['+read:${_base + 1}', '-read:${_base + 1}']);
    expect(service.entry(_id(1))!.read, isFalse);
    expect(service.pendingCount, 0);
  });

  test('冲突：没送达的本机改动赢，其余以服务器为准', () async {
    await start(FakeGReaderKind.freshRss);
    await signIn();
    await service.open('feed/1');
    server.failWith = 500;
    await service.mark(<String>[_id(1)], flag: GReaderFlag.read, value: true);
    await service.submitPending();
    // 同时在别的阅读器上：第 1 篇收藏了、第 3 篇读了。
    server
      ..articles[0].starred = true
      ..articles[2].read = true
      ..failWith = null;
    await service.open('feed/1');
    expect(service.entry(_id(1))!.read, isTrue);
    expect(service.entry(_id(1))!.starred, isTrue);
    expect(service.entry(_id(3))!.read, isTrue);
    expect(server.articles[0].read, isTrue);
  });

  test('服务器拒收（400）：留在队列、如实报，不挡列表之外的事', () async {
    await start(FakeGReaderKind.freshRss);
    await signIn();
    await service.open('feed/1');
    server.failEditWith = 400;
    await service.mark(<String>[_id(1)], flag: GReaderFlag.read, value: true);
    await service.mark(
      <String>[_id(3)],
      flag: GReaderFlag.starred,
      value: true,
    );
    server.log.clear();
    await service.submitPending();
    expect(service.problem, GReaderFailure.refused);
    expect(service.pendingCount, 2);
    expect(
      server.log.where((String l) => l.endsWith('edit-tag')).length,
      greaterThanOrEqualTo(2),
      reason: '一批被拒不挡下一批',
    );
  });

  test('正文太大：对半拆开重要，不因为几篇长文整页失败', () async {
    await start(FakeGReaderKind.freshRss, articles: 12);
    server.contentBytes = 1500 * 1024;
    await signIn();
    final GReaderListing listing = await service.open(GReaderStream.all);
    expect(listing.failure, isNull);
    expect(listing.ids, hasLength(12));
  });

  test('换账号要先退出；退出清空本机的登录、缓存与队列', () async {
    await start(FakeGReaderKind.freshRss);
    await signIn();
    await service.open('feed/1');
    server.failWith = 503;
    await service.mark(<String>[_id(1)], flag: GReaderFlag.read, value: true);
    await service.submitPending();
    final FakeGReaderServer other = await FakeGReaderServer.start(
      FakeGReaderKind.miniflux,
    );
    addTearDown(other.close);
    await expectLater(
      service.signIn(
        server: '${other.site}',
        username: 'alice',
        password: other.password,
      ),
      _fails(GReaderFailure.otherAccount),
    );
    expect(service.account!.server.port, server.site.port);
    expect(service.pendingCount, 1);

    await service.signOut();
    expect(service.account, isNull);
    expect(service.pendingCount, 0);
    expect(service.entry(_id(1)), isNull);
    expect(prefs.values.values.toSet(), <Object?>{''});
    restart();
    expect(service.account, isNull);
  });

  test('密码与令牌只在凭据偏好里，不进缓存 / 队列 / 异常文本', () async {
    await start(FakeGReaderKind.freshRss);
    await signIn();
    await service.refresh();
    await service.open('feed/1');
    server.failWith = 502;
    await service.mark(<String>[_id(1)], flag: GReaderFlag.read, value: true);
    await service.submitPending();
    String error = '';
    try {
      await service.refresh();
    } on GReaderException catch (e) {
      error = '$e';
    }
    expect(error, 'GReaderException(unavailable, 502)');
    for (final String key in <String>[kGReaderCachePref, kGReaderPendingPref]) {
      final String stored = prefs.values[key]! as String;
      expect(stored, isNot(contains(server.session)), reason: key);
      expect(stored, isNot(contains(jsonEncode(server.password))), reason: key);
    }
    expect(prefs.values[kGReaderAccountPref], contains(server.session));
  });
}
