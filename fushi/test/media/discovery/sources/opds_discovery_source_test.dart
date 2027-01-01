/// `OpdsDiscoverySource` 的行为契约：域过滤、认证边界、链接驱动分页、
/// 响应体嗅探、失败收敛。
library;

import 'dart:async';
import 'dart:convert';

import 'package:test/test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi/src/media/discovery/opds_server_config.dart';
import 'package:fushi/src/media/discovery/user_servers/opds_discovery_source.dart';
import 'package:fushi_engine/media/external_provider.dart';

OpdsServerConfig _config({
  String username = 'reader',
  String password = 'pw',
  String url = 'https://books.example.com/api/v1/opds',
  String name = 'My Books',
}) => OpdsServerConfig(
  id: 'srv1',
  name: name,
  catalogUrl: Uri.parse(url),
  username: username,
  password: password,
);

OpdsDiscoverySource _source(MockClient client, {OpdsServerConfig? config}) =>
    OpdsDiscoverySource(config: config ?? _config(), client: client);

http.Response _xml(
  String body, {
  String contentType = 'application/atom+xml',
}) => http.Response.bytes(
  utf8.encode(body),
  200,
  headers: <String, String>{'content-type': contentType},
);

/// 一页 acquisition feed：一本 epub + 一卷 cbz + 一个子目录。
const String _mixedFeed = '''
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry>
    <title>Series</title>
    <link href="/api/v1/opds/series"
          type="application/atom+xml;profile=opds-catalog;kind=navigation"/>
  </entry>
  <entry>
    <title>A Novel</title><id>urn:n:1</id>
    <link rel="http://opds-spec.org/acquisition" href="/dl/1"
          type="application/epub+zip" length="1024"/>
  </entry>
  <entry>
    <title>A Comic</title><id>urn:c:1</id>
    <link rel="http://opds-spec.org/acquisition" href="/dl/2"
          type="application/vnd.comicbook+zip"/>
  </entry>
</feed>
''';

void main() {
  test('browse:出版物按域过滤，目录恒保留', () async {
    final OpdsDiscoverySource source = _source(
      MockClient((http.Request request) async => _xml(_mixedFeed)),
    );
    final ProviderBatchResult<DiscoveryResultPage> novels = await source.browse(
      const DiscoveryRequest(kind: DiscoveryMediaKind.novel),
    );
    final List<DiscoveryEntry> novelEntries = novels.items.single.entries;
    expect(novelEntries.whereType<DiscoveryFolder>().single.title, 'Series');
    final DiscoveryResourceItem novel = novelEntries
        .whereType<DiscoveryResourceItem>()
        .single;
    expect(novel.title, 'A Novel');
    expect(novel.kind, DiscoveryMediaKind.novel);
    expect(novel.mangaOption, DiscoveryMangaOption.offered);

    final ProviderBatchResult<DiscoveryResultPage> manga = await source.browse(
      const DiscoveryRequest(kind: DiscoveryMediaKind.manga),
    );
    final List<DiscoveryResourceItem> mangaItems = manga.items.single.entries
        .whereType<DiscoveryResourceItem>()
        .toList();
    expect(mangaItems.single.title, 'A Comic', reason: '漫画域不该列出只有 epub 的条目');
    expect(mangaItems.single.mangaOption, DiscoveryMangaOption.unavailable);
    // 目录在两个域下都在：里面装什么要点进去才知道。
    expect(
      manga.items.single.entries.whereType<DiscoveryFolder>(),
      hasLength(1),
    );
    source.close();
  });

  test('payload 带扩展名文件名——直链无后缀时这是导入能否成功的唯一依据', () async {
    final OpdsDiscoverySource source = _source(
      MockClient((http.Request request) async => _xml(_mixedFeed)),
    );
    final ProviderBatchResult<DiscoveryResultPage> result = await source.browse(
      const DiscoveryRequest(kind: DiscoveryMediaKind.novel),
    );
    final DiscoveryResourceItem item = result.items.single.entries
        .whereType<DiscoveryResourceItem>()
        .single;
    final DiscoveryHttpPayload payload = item.payload! as DiscoveryHttpPayload;
    // 直链是 /dl/1（无扩展名）；下载队列不读 Content-Disposition，
    // 不给 fileName 就会落成无后缀文件并被分类器判 unknownFileType。
    expect(payload.url, 'https://books.example.com/dl/1');
    expect(payload.fileName, 'A Novel.epub');
    expect(payload.sizeBytes, 1024);
    source.close();
  });

  test('认证头只发给配置服务器自己的 origin', () async {
    final Map<String, String?> seen = <String, String?>{};
    final OpdsDiscoverySource source = _source(
      MockClient((http.Request request) async {
        seen[request.url.host] = request.headers['Authorization'];
        return _xml('''
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry>
    <title>Offsite</title><id>urn:o:1</id>
    <link rel="http://opds-spec.org/acquisition"
          href="https://cdn.other-host.net/dl/9"
          type="application/epub+zip"/>
  </entry>
</feed>
''');
      }),
    );
    final ProviderBatchResult<DiscoveryResultPage> result = await source.browse(
      const DiscoveryRequest(kind: DiscoveryMediaKind.novel),
    );
    expect(seen['books.example.com'], startsWith('Basic '));

    final DiscoveryHttpPayload payload =
        result.items.single.entries
                .whereType<DiscoveryResourceItem>()
                .single
                .payload!
            as DiscoveryHttpPayload;
    // 下载链接指向第三方主机：绝不能把用户的 OPDS 密码附上去。
    expect(payload.url, 'https://cdn.other-host.net/dl/9');
    expect(
      payload.headers.containsKey('Authorization'),
      isFalse,
      reason: '凭据绑定 origin，不跟着链接走',
    );
    source.close();
  });

  test('匿名目录不发认证头', () async {
    String? seen = 'unset';
    final OpdsDiscoverySource source = _source(
      MockClient((http.Request request) async {
        seen = request.headers['Authorization'];
        return _xml('<feed xmlns="http://www.w3.org/2005/Atom"/>');
      }),
      config: _config(username: '', password: ''),
    );
    await source.browse(const DiscoveryRequest(kind: DiscoveryMediaKind.novel));
    expect(seen, isNull);
    source.close();
  });

  test('分页走 rel=next 的服务端地址，而不是自拼 ?page=N', () async {
    final List<String> requested = <String>[];
    final OpdsDiscoverySource source = _source(
      MockClient((http.Request request) async {
        requested.add(request.url.toString());
        if (request.url.query.contains('cursor=abc')) {
          return _xml('''
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry><title>P2</title><id>urn:p:2</id>
    <link rel="http://opds-spec.org/acquisition" href="/dl/2"
          type="application/epub+zip"/></entry>
</feed>
''');
        }
        return _xml('''
<feed xmlns="http://www.w3.org/2005/Atom">
  <link rel="next" href="/api/v1/opds/books?cursor=abc"/>
  <entry><title>P1</title><id>urn:p:1</id>
    <link rel="http://opds-spec.org/acquisition" href="/dl/1"
          type="application/epub+zip"/></entry>
</feed>
''');
      }),
    );

    const String path = 'https://books.example.com/api/v1/opds/books';
    final ProviderBatchResult<DiscoveryResultPage> first = await source.browse(
      const DiscoveryRequest(kind: DiscoveryMediaKind.novel, path: path),
    );
    expect(first.items.single.hasMore, isTrue);

    final ProviderBatchResult<DiscoveryResultPage> second = await source.browse(
      const DiscoveryRequest(
        kind: DiscoveryMediaKind.novel,
        path: path,
        page: 2,
      ),
    );
    expect(
      (second.items.single.entries.single as DiscoveryResourceItem).title,
      'P2',
    );
    expect(second.items.single.hasMore, isFalse);
    expect(
      requested.last,
      'https://books.example.com/api/v1/opds/books?cursor=abc',
    );
    // 第二页只多发了一次请求：第一页的 next 已被记住，没有从头回走。
    expect(requested, hasLength(2));
    source.close();
  });

  test('根目录翻页：已打通根地址后第 2/3 页不再为拿 URL 重取根 feed', () async {
    final List<String> requested = <String>[];
    final OpdsDiscoverySource source = _source(
      MockClient((http.Request request) async {
        requested.add(request.url.toString());
        final int page = int.parse(
          request.url.queryParameters['cursor'] ?? '1',
        );
        final String next = page < 3
            ? '<link rel="next" href="/api/v1/opds?cursor=${page + 1}"/>'
            : '';
        return _xml('''
<feed xmlns="http://www.w3.org/2005/Atom">
  $next
  <entry><title>P$page</title><id>urn:p:$page</id>
    <link rel="http://opds-spec.org/acquisition" href="/dl/$page"
          type="application/epub+zip"/></entry>
</feed>
''');
      }),
    );

    for (int page = 1; page <= 3; page++) {
      final ProviderBatchResult<DiscoveryResultPage> result = await source
          .browse(DiscoveryRequest(kind: DiscoveryMediaKind.novel, page: page));
      expect(
        (result.items.single.entries.single as DiscoveryResourceItem).title,
        'P$page',
      );
    }
    // 每页恰好一次请求：根 feed 只在第 1 页取过一次。
    expect(requested, <String>[
      'https://books.example.com/api/v1/opds',
      'https://books.example.com/api/v1/opds?cursor=2',
      'https://books.example.com/api/v1/opds?cursor=3',
    ]);
    source.close();
  });

  test('search:经 OpenSearch 描述文档拿模板，再用模板发搜索', () async {
    final List<String> requested = <String>[];
    final OpdsDiscoverySource source = _source(
      MockClient((http.Request request) async {
        requested.add(request.url.toString());
        if (request.url.path.endsWith('/opensearch.xml')) {
          return _xml('''
<OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
  <Url type="application/atom+xml;profile=opds-catalog"
       template="/api/v1/opds/search?q={searchTerms}"/>
</OpenSearchDescription>
''');
        }
        if (request.url.path.endsWith('/search')) {
          return _xml('''
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry><title>Hit</title><id>urn:h:1</id>
    <link rel="http://opds-spec.org/acquisition" href="/dl/h"
          type="application/epub+zip"/></entry>
</feed>
''');
        }
        return _xml('''
<feed xmlns="http://www.w3.org/2005/Atom">
  <link rel="search" href="/opensearch.xml"
        type="application/opensearchdescription+xml"/>
</feed>
''');
      }),
    );

    final ProviderBatchResult<DiscoveryResultPage> result = await source.search(
      const DiscoveryRequest(kind: DiscoveryMediaKind.novel, query: '雪国'),
    );
    expect(
      (result.items.single.entries.single as DiscoveryResourceItem).title,
      'Hit',
    );
    expect(requested.last, contains('q=%E9%9B%AA%E5%9B%BD'));

    // 模板已缓存：第二次搜索不再重探根 feed 与描述文档。
    requested.clear();
    await source.search(
      const DiscoveryRequest(kind: DiscoveryMediaKind.novel, query: 'x'),
    );
    expect(requested, hasLength(1));
    source.close();
  });

  test('服务器不提供搜索时收敛成 unsupported，而不是拼个假 URL 打过去', () async {
    final OpdsDiscoverySource source = _source(
      MockClient(
        (http.Request request) async =>
            _xml('<feed xmlns="http://www.w3.org/2005/Atom"/>'),
      ),
    );
    await expectLater(
      source.search(
        const DiscoveryRequest(kind: DiscoveryMediaKind.novel, query: 'q'),
      ),
      throwsA(
        isA<ExternalProviderFailure>().having(
          (ExternalProviderFailure f) => f.kind,
          'kind',
          ExternalProviderFailureKind.unsupported,
        ),
      ),
    );
    source.close();
  });

  test('嗅探优先于 Content-Type：JSON 体被标成 text/xml 也能解析', () async {
    // 自建服务端把 OPDS feed 标错 MIME 是实测存在的情形。
    final OpdsDiscoverySource source = _source(
      MockClient(
        (http.Request request) async => _xml(
          '{"publications":[{"metadata":{"title":"JsonBook"},'
          '"links":[{"rel":"http://opds-spec.org/acquisition",'
          '"href":"/dl/j","type":"application/epub+zip"}]}]}',
          contentType: 'text/xml',
        ),
      ),
    );
    final ProviderBatchResult<DiscoveryResultPage> result = await source.browse(
      const DiscoveryRequest(kind: DiscoveryMediaKind.novel),
    );
    expect(
      (result.items.single.entries.single as DiscoveryResourceItem).title,
      'JsonBook',
    );
    source.close();
  });

  test('401/403 收敛成 unauthorized/forbidden，消息里不带地址或凭据', () async {
    for (final (int status, ExternalProviderFailureKind kind)
        in <(int, ExternalProviderFailureKind)>[
          (401, ExternalProviderFailureKind.unauthorized),
          (403, ExternalProviderFailureKind.forbidden),
        ]) {
      final OpdsDiscoverySource source = _source(
        MockClient((http.Request request) async => http.Response('no', status)),
      );
      await expectLater(
        source.browse(const DiscoveryRequest(kind: DiscoveryMediaKind.novel)),
        throwsA(
          isA<ExternalProviderFailure>()
              .having((ExternalProviderFailure f) => f.kind, 'kind', kind)
              .having(
                (ExternalProviderFailure f) => f.message,
                'message',
                isNot(anyOf(contains('books.example.com'), contains('pw'))),
              ),
        ),
      );
      source.close();
    }
  });

  test('畸形响应体收敛成 invalidResponse，不把 feed 片段带进消息', () async {
    final OpdsDiscoverySource source = _source(
      MockClient((http.Request request) async => _xml('<feed><broken')),
    );
    await expectLater(
      source.browse(const DiscoveryRequest(kind: DiscoveryMediaKind.novel)),
      throwsA(
        isA<ExternalProviderFailure>().having(
          (ExternalProviderFailure f) => f.kind,
          'kind',
          ExternalProviderFailureKind.invalidResponse,
        ),
      ),
    );
    source.close();
  });

  // ── 网络输入的三条边界（B3）─────────────────────────────────────────
  //
  // `createAppHttpIoClient()` 只给了**连接**超时：连上之后响应体读取是无限期、
  // 无字节上限的。一台 slow-loris 服务端能让发现页那一栏永久转圈，而
  // `_urlForPage` 的回走会把单次挂死放大成 50 次串行。三条边界（块间静默、
  // 请求总时限、响应体字节数）各由一条测试钉住——只钉其中一条的话，另外两条
  // 被删掉照样全绿。

  test('连上后一个字节都不发：按块间静默上限收手，不是永久挂起', () async {
    final StreamController<List<int>> silent = StreamController<List<int>>();
    addTearDown(silent.close);
    final OpdsDiscoverySource source = OpdsDiscoverySource(
      config: _config(),
      client: MockClient.streaming(
        (http.BaseRequest request, http.ByteStream body) async =>
            http.StreamedResponse(
              silent.stream,
              200,
              headers: <String, String>{'content-type': 'application/atom+xml'},
            ),
      ),
      idleTimeout: const Duration(milliseconds: 50),
    );
    await expectLater(
      source.browse(const DiscoveryRequest(kind: DiscoveryMediaKind.novel)),
      throwsA(
        isA<ExternalProviderFailure>().having(
          (ExternalProviderFailure f) => f.kind,
          'kind',
          ExternalProviderFailureKind.unavailable,
        ),
      ),
    );
    source.close();
  });

  test('一直挤牙膏的服务端：按请求总时限收手（块间静默永远不触发）', () async {
    final OpdsDiscoverySource source = OpdsDiscoverySource(
      config: _config(),
      client: MockClient.streaming(
        (http.BaseRequest request, http.ByteStream body) async =>
            http.StreamedResponse(
              Stream<List<int>>.periodic(
                const Duration(milliseconds: 5),
                (int _) => const <int>[0x20],
              ),
              200,
              headers: <String, String>{'content-type': 'application/atom+xml'},
            ),
      ),
      requestTimeout: const Duration(milliseconds: 120),
      idleTimeout: const Duration(seconds: 30),
    );
    await expectLater(
      source.browse(const DiscoveryRequest(kind: DiscoveryMediaKind.novel)),
      throwsA(
        isA<ExternalProviderFailure>().having(
          (ExternalProviderFailure f) => f.kind,
          'kind',
          ExternalProviderFailureKind.unavailable,
        ),
      ),
    );
    source.close();
  });

  test('响应体超字节上限：截断成 invalidResponse，不整份读进内存', () async {
    const int cap = 4096;
    // 刻意用一份**合法**的 feed：去掉字节上限它就正常解析成功了，所以这条
    // 断言只可能被上限本身满足。用畸形/空体的话，「响应体读不懂」那条既有
    // 收敛会给出同一个 invalidResponse，把上限删掉照样绿（实测存活过一次）。
    final List<int> feed = utf8.encode(
      '<feed xmlns="http://www.w3.org/2005/Atom">'
      '<!--${'x' * (cap * 2)}-->'
      '</feed>',
    );
    expect(feed.length, greaterThan(cap));
    OpdsDiscoverySource sourceWith({required int maxFeedBytes}) =>
        OpdsDiscoverySource(
          config: _config(),
          client: MockClient.streaming(
            (http.BaseRequest request, http.ByteStream body) async =>
                http.StreamedResponse(
                  Stream<List<int>>.fromIterable(<List<int>>[
                    for (int i = 0; i < feed.length; i += 512)
                      feed.sublist(
                        i,
                        i + 512 > feed.length ? feed.length : i + 512,
                      ),
                  ]),
                  200,
                  headers: <String, String>{
                    'content-type': 'application/atom+xml',
                  },
                ),
          ),
          maxFeedBytes: maxFeedBytes,
        );

    final OpdsDiscoverySource capped = sourceWith(maxFeedBytes: cap);
    await expectLater(
      capped.browse(const DiscoveryRequest(kind: DiscoveryMediaKind.novel)),
      throwsA(
        isA<ExternalProviderFailure>()
            .having(
              (ExternalProviderFailure f) => f.kind,
              'kind',
              ExternalProviderFailureKind.invalidResponse,
            )
            .having(
              (ExternalProviderFailure f) => f.message,
              'message',
              contains('exceeds'),
            ),
      ),
    );
    capped.close();

    // 对照：同一份响应体在上限之内就正常解析——证明上面那条红是上限造成的，
    // 不是这份 feed 本身有问题。
    final OpdsDiscoverySource roomy = sourceWith(maxFeedBytes: feed.length * 2);
    final ProviderBatchResult<DiscoveryResultPage> ok = await roomy.browse(
      const DiscoveryRequest(kind: DiscoveryMediaKind.novel),
    );
    expect(ok.items.single.entries, isEmpty);
    roomy.close();
  });

  test('三条边界的默认值即同名常量（生产路径不传参，别让默认悄悄退化）', () {
    final OpdsDiscoverySource source = _source(
      MockClient((http.Request request) async => _xml('<feed/>')),
    );
    expect(source.requestTimeout, kOpdsRequestTimeout);
    expect(source.idleTimeout, kOpdsIdleTimeout);
    expect(source.maxFeedBytes, kOpdsMaxFeedBytes);
    expect(kOpdsRequestTimeout, greaterThan(Duration.zero));
    expect(kOpdsIdleTimeout, greaterThan(Duration.zero));
    expect(kOpdsMaxFeedBytes, greaterThan(0));
    source.close();
  });

  test('显示名留空时回退主机名，而不是渲染成一行空标题', () {
    // 显示名是选填的（i18n 明写「留空则使用主机名」）。这个 getter 的消费方
    // 是设置里的源开关列表与发现页来源下拉——裸取 config.name 会让只填了 URL
    // 的服务器在那两处变成空行，而漫画卡片那边用的是 displayName，同一台
    // 服务器在不同页面还显示不一致。
    final OpdsDiscoverySource source = _source(
      MockClient((http.Request request) async => _xml('<feed/>')),
      config: _config(name: ''),
    );
    expect(source.displayName, 'books.example.com');
    source.close();
  });

  test('用户自配标记为真——它不该进「发现来源」的内置源开关区', () {
    final OpdsDiscoverySource source = _source(
      MockClient((http.Request request) async => _xml('<feed/>')),
    );
    expect(source.isUserConfigured, isTrue);
    source.close();
  });

  test('回走超过上限时抛 notFound，不把手上那页冒充成目标页', () async {
    // break 后返回当前 URL 会让用户拿到第 51 页的内容、标签却写着目标页码。
    int requests = 0;
    final OpdsDiscoverySource source = _source(
      MockClient((http.Request request) async {
        requests++;
        return _xml('''
<feed xmlns="http://www.w3.org/2005/Atom">
  <link rel="next" href="/api/v1/opds/books?cursor=$requests"/>
</feed>
''');
      }),
    );
    await expectLater(
      source.browse(
        const DiscoveryRequest(
          kind: DiscoveryMediaKind.novel,
          path: 'https://books.example.com/api/v1/opds/books',
          page: 500,
        ),
      ),
      throwsA(
        isA<ExternalProviderFailure>().having(
          (ExternalProviderFailure f) => f.kind,
          'kind',
          ExternalProviderFailureKind.notFound,
        ),
      ),
    );
    source.close();
  });

  test('源 id 由配置 id 派生且稳定（停用开关按它持久化）', () {
    expect(opdsSourceIdFor('srv1'), 'opds-srv1');
    final OpdsDiscoverySource source = _source(
      MockClient((http.Request request) async => _xml('<feed/>')),
    );
    expect(source.id, 'opds-srv1');
    expect(source.displayName, 'My Books');
    expect(source.capabilities.kinds, <DiscoveryMediaKind>{
      DiscoveryMediaKind.novel,
      DiscoveryMediaKind.manga,
    });
    source.close();
  });

  group('isSameOpdsOrigin', () {
    test('默认端口归一后同源', () {
      expect(
        isSameOpdsOrigin(
          Uri.parse('https://h/a'),
          Uri.parse('https://h:443/b'),
        ),
        isTrue,
      );
    });
    test('scheme/host/端口任一不同即异源', () {
      expect(
        isSameOpdsOrigin(Uri.parse('https://h/a'), Uri.parse('http://h/a')),
        isFalse,
      );
      expect(
        isSameOpdsOrigin(Uri.parse('https://h/a'), Uri.parse('https://i/a')),
        isFalse,
      );
      expect(
        isSameOpdsOrigin(
          Uri.parse('https://h/a'),
          Uri.parse('https://h:8443/a'),
        ),
        isFalse,
      );
    });
  });
}
