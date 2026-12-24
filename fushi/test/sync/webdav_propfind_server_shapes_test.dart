// BUG-6450：PROPFIND 回包按 XML 解析，不靠正则认标签。rclone / Apache 两份是本机跑真
// 服务端（rclone v1.75.0 `serve webdav`、Apache/2.4.67 mod_dav_fs）抓下来的原文，请求体就是
// `WebDavOps.propfindBody`，只删掉了无关条目；Nextcloud 那份按 sabre/dav 的输出形状手写。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/source_library/source_file_system.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/webdav_ops.dart';
import 'package:fushi_core/fushi_core.dart';

/// 目录标签自带 `xmlns:D`，不存在的属性是一对空标签放在 404 的 propstat 里。
const String _rclone =
    '<?xml version="1.0" encoding="UTF-8"?><D:multistatus xmlns:D="DAV:">'
    '<D:response><D:href>/</D:href><D:propstat><D:prop><D:resourcetype><D:collection xmlns:D="DAV:"/></D:resourcetype><D:displayname></D:displayname><D:getlastmodified>Thu, 24 Dec 2026 10:22:31 GMT</D:getlastmodified></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat><D:propstat><D:prop><D:getetag></D:getetag><D:getcontentlength></D:getcontentlength></D:prop><D:status>HTTP/1.1 404 Not Found</D:status></D:propstat></D:response>'
    '<D:response><D:href>/Show%20A%20&amp;%20B/</D:href><D:propstat><D:prop><D:resourcetype><D:collection xmlns:D="DAV:"/></D:resourcetype><D:displayname>Show A &amp; B</D:displayname><D:getlastmodified>Thu, 24 Dec 2026 10:22:31 GMT</D:getlastmodified></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat><D:propstat><D:prop><D:getetag></D:getetag><D:getcontentlength></D:getcontentlength></D:prop><D:status>HTTP/1.1 404 Not Found</D:status></D:propstat></D:response>'
    '<D:response><D:href>/top.txt</D:href><D:propstat><D:prop><D:resourcetype></D:resourcetype><D:displayname>top.txt</D:displayname><D:getetag>"18f4297916504c6d2"</D:getetag><D:getlastmodified>Thu, 24 Dec 2026 10:22:31 GMT</D:getlastmodified><D:getcontentlength>2</D:getcontentlength></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>'
    '</D:multistatus>';

/// 属性换成 `lp1:` 前缀，没有 displayname，名字只能从 href 末段取。
const String _apache = '''
<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:" xmlns:ns0="DAV:">
<D:response xmlns:lp1="DAV:" xmlns:lp2="http://apache.org/dav/props/" xmlns:g0="DAV:">
<D:href>/Show%20A%20&amp;%20B/</D:href>
<D:propstat>
<D:prop>
<lp1:resourcetype><D:collection/></lp1:resourcetype>
<lp1:getetag>"60-6635e96a90980"</lp1:getetag>
<lp1:getlastmodified>Thu, 24 Dec 2026 10:22:46 GMT</lp1:getlastmodified>
</D:prop>
<D:status>HTTP/1.1 200 OK</D:status>
</D:propstat>
<D:propstat>
<D:prop>
<g0:displayname/>
<g0:getcontentlength/>
</D:prop>
<D:status>HTTP/1.1 404 Not Found</D:status>
</D:propstat>
</D:response>
<D:response xmlns:lp1="DAV:" xmlns:lp2="http://apache.org/dav/props/" xmlns:g0="DAV:">
<D:href>/top.txt</D:href>
<D:propstat>
<D:prop>
<lp1:resourcetype/>
<lp1:getetag>"2-6635e96a90980"</lp1:getetag>
<lp1:getlastmodified>Thu, 24 Dec 2026 10:22:46 GMT</lp1:getlastmodified>
<lp1:getcontentlength>2</lp1:getcontentlength>
</D:prop>
<D:status>HTTP/1.1 200 OK</D:status>
</D:propstat>
<D:propstat>
<D:prop>
<g0:displayname/>
</D:prop>
<D:status>HTTP/1.1 404 Not Found</D:status>
</D:propstat>
</D:response>
</D:multistatus>
''';

/// etag 的引号写成 `&quot;`。
const String _nextcloud =
    '<?xml version="1.0"?>\n'
    '<d:multistatus xmlns:d="DAV:" xmlns:s="http://sabredav.org/ns" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">'
    '<d:response><d:href>/remote.php/dav/files/me/Show%20A%20%26%20B/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype><d:displayname>Show A &amp; B</d:displayname><d:getetag>&quot;65f0c1d2e3a4b&quot;</d:getetag><d:getlastmodified>Thu, 24 Dec 2026 10:22:31 GMT</d:getlastmodified></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat><d:propstat><d:prop><d:getcontentlength/></d:prop><d:status>HTTP/1.1 404 Not Found</d:status></d:propstat></d:response>'
    '<d:response><d:href>/remote.php/dav/files/me/top.txt</d:href><d:propstat><d:prop><d:resourcetype/><d:displayname>top.txt</d:displayname><d:getetag>&quot;0c6ddf1a2b3c4&quot;</d:getetag><d:getlastmodified>Thu, 24 Dec 2026 10:22:31 GMT</d:getlastmodified><d:getcontentlength>2</d:getcontentlength></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>'
    '</d:multistatus>';

void main() {
  Map<String, DavEntry> parse(String xml) => <String, DavEntry>{
    for (final DavEntry e in WebDavOps.parsePropfindResponse(
      xml,
      'http://h:8080/',
    ))
      e.displayName: e,
  };

  void expectFolderAndFile(
    Map<String, DavEntry> entries, {
    required String prefix,
    required String? folderEtag,
    required String fileEtag,
  }) {
    final DavEntry folder = entries['Show A & B']!;
    expect(folder.isCollection, isTrue);
    expect(folder.href, 'http://h:8080${prefix}Show A & B/');
    expect(folder.etag, folderEtag);
    expect(folder.contentLength, isNull);
    expect(folder.modifiedAt, isNotNull);

    final DavEntry file = entries['top.txt']!;
    expect(file.isCollection, isFalse);
    expect(file.href, 'http://h:8080${prefix}top.txt');
    expect(file.etag, fileEtag);
    expect(file.contentLength, 2);
    expect(file.modifiedAt, isNotNull);
  }

  test('rclone：带 xmlns 属性的 collection 是目录', () {
    final Map<String, DavEntry> entries = parse(_rclone);
    expect(entries[''], isNotNull, reason: '根目录自身');
    expect(entries['']!.isCollection, isTrue);
    expectFolderAndFile(
      entries,
      prefix: '/',
      folderEtag: null,
      fileEtag: '"18f4297916504c6d2"',
    );
  });

  test('Apache mod_dav：href 里的 &amp; 解码，名字取自 href', () {
    expectFolderAndFile(
      parse(_apache),
      prefix: '/',
      folderEtag: '"60-6635e96a90980"',
      fileEtag: '"2-6635e96a90980"',
    );
  });

  test('Nextcloud：displayname 与 etag 里的实体解码', () {
    expectFolderAndFile(
      parse(_nextcloud),
      prefix: '/remote.php/dav/files/me/',
      folderEtag: '"65f0c1d2e3a4b"',
      fileEtag: '"0c6ddf1a2b3c4"',
    );
  });

  test('任意标签都可以带属性、用默认命名空间、数字实体与 CDATA', () {
    final DavEntry e = WebDavOps.parsePropfindResponse(
      '<multistatus xmlns="DAV:"><response xmlns:x="x"><href x:a="1">/a&#38;b/</href>'
          '<propstat><prop><displayname x:a="1"><![CDATA[a&b]]></displayname>'
          '<getetag x:a="1">"1"</getetag>'
          '<resourcetype x:a="1"><collection x:a="1"></collection></resourcetype>'
          '</prop></propstat></response></multistatus>',
      'http://h/',
    ).single;
    expect(e.href, 'http://h/a&b/');
    expect(e.displayName, 'a&b');
    expect(e.etag, '"1"');
    expect(e.isCollection, isTrue);
  });

  test('截断的回包报错，不当成只有前几条的目录', () {
    expect(
      () => parse(_rclone.substring(0, _rclone.length - 40)),
      throwsA(isA<SyncBackendError>()),
    );
  });

  test('真 HTTP：来源扫描递归进 rclone 的子目录并请求到真实路径', () async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    server.listen((HttpRequest req) async {
      await req.drain<void>();
      final String? body = switch (Uri.decodeComponent(req.uri.path)) {
        '/' => _rclone,
        '/Show A & B/' =>
          '<?xml version="1.0" encoding="UTF-8"?><D:multistatus xmlns:D="DAV:">'
              '<D:response><D:href>/Show%20A%20&amp;%20B/</D:href><D:propstat><D:prop><D:resourcetype><D:collection xmlns:D="DAV:"/></D:resourcetype></D:prop></D:propstat></D:response>'
              '<D:response><D:href>/Show%20A%20&amp;%20B/ep%201.mkv</D:href><D:propstat><D:prop><D:resourcetype></D:resourcetype><D:displayname>ep 1.mkv</D:displayname></D:prop></D:propstat></D:response>'
              '</D:multistatus>',
        _ => null,
      };
      req.response.statusCode = body == null ? 404 : 207;
      if (body != null) req.response.add(utf8.encode(body));
      await req.response.close();
    });

    final String base = 'http://127.0.0.1:${server.port}';
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final NetworkSourceFileSystem fs = NetworkSourceFileSystem(
      NetworkSourceConfig(
        transport: 'webdav',
        host: '127.0.0.1',
        port: server.port,
        username: '',
      ),
      db: db,
    );
    addTearDown(fs.close);
    final List<SourceFileEntry> files = await fs.listFiles(
      '$base/',
      recursive: true,
    );
    expect(files.map((SourceFileEntry e) => e.path).toSet(), <String>{
      '$base/top.txt',
      '$base/Show A & B/ep 1.mkv',
    });
  });
}
