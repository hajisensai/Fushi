import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/net/app_native_proxy.dart';
import 'package:fushi/src/utils/net/native_proxy_stream_resume.dart';
import 'package:fushi_engine/utils/net/app_proxy.dart';

/// `AppNativeProxy` 传输层透明断点续传、302 回源续签与头后异常立即断连测试。
void main() {
  group('native_proxy_stream_resume 纯逻辑', () {
    test('ParsedContentRange 解析合法区间并拒绝不合法/未知总长', () {
      final ParsedContentRange? ok = ParsedContentRange.tryParse(
        'bytes 100-199/500',
      );
      expect(ok, isNotNull);
      expect(ok!.start, 100);
      expect(ok.end, 199);
      expect(ok.total, 500);
      expect(ok.length, 100);

      expect(ParsedContentRange.tryParse('bytes 0-0/1'), isNotNull);
      expect(ParsedContentRange.tryParse('bytes */500'), isNull);
      expect(ParsedContentRange.tryParse('bytes 0-99/*'), isNull);
      expect(ParsedContentRange.tryParse('bytes 200-100/500'), isNull);
      expect(ParsedContentRange.tryParse('bytes 0-500/500'), isNull);
      expect(ParsedContentRange.tryParse(null), isNull);
    });

    test('ResumableStreamSpec 覆盖 200/206 并严格校验续传响应', () {
      final ResumableStreamSpec? spec = ResumableStreamSpec.fromResponse(
        method: 'GET',
        requestRangeHeader: 'bytes=0-',
        statusCode: HttpStatus.partialContent,
        contentLength: 1000,
        contentRangeHeader: 'bytes 0-999/1000',
        acceptRangesHeader: 'bytes',
        etag: '"v1"',
        lastModified: null,
      );
      expect(spec, isNotNull);
      expect(spec!.nextRangeHeader(250), 'bytes=250-');
      // 合法 206 续传。
      expect(
        spec.validateResumedResponse(
          statusCode: HttpStatus.partialContent,
          contentRangeHeader: 'bytes 250-999/1000',
          etag: '"v1"',
          lastModified: null,
          expectedStart: 250,
          sameTargetEndpoint: true,
        ),
        750,
      );
      // CDN 仅返回较小子区间也合法（外层继续续下一段）。
      expect(
        spec.validateResumedResponse(
          statusCode: HttpStatus.partialContent,
          contentRangeHeader: 'bytes 250-499/1000',
          etag: '"v1"',
          lastModified: null,
          expectedStart: 250,
          sameTargetEndpoint: true,
        ),
        250,
      );
      // 服务端忽略 Range 回 200：必须拒绝，绝不从 0 拼坏流。
      expect(
        spec.validateResumedResponse(
          statusCode: HttpStatus.ok,
          contentRangeHeader: null,
          etag: '"v1"',
          lastModified: null,
          expectedStart: 250,
          sameTargetEndpoint: true,
        ),
        isNull,
      );
      // 起点错位 / 总长变化 / 同端点 ETag 变化：全部拒绝。
      expect(
        spec.validateResumedResponse(
          statusCode: HttpStatus.partialContent,
          contentRangeHeader: 'bytes 249-999/1000',
          etag: '"v1"',
          lastModified: null,
          expectedStart: 250,
          sameTargetEndpoint: true,
        ),
        isNull,
      );
      expect(
        spec.validateResumedResponse(
          statusCode: HttpStatus.partialContent,
          contentRangeHeader: 'bytes 250-999/1001',
          etag: '"v1"',
          lastModified: null,
          expectedStart: 250,
          sameTargetEndpoint: true,
        ),
        isNull,
      );
      expect(
        spec.validateResumedResponse(
          statusCode: HttpStatus.partialContent,
          contentRangeHeader: 'bytes 250-999/1000',
          etag: '"v2"',
          lastModified: null,
          expectedStart: 250,
          sameTargetEndpoint: true,
        ),
        isNull,
      );
      // 经 302 切到另一台 CDN 边缘节点：只要起点与总长精确一致即允许（不同节点 ETag 可能不同）。
      expect(
        spec.validateResumedResponse(
          statusCode: HttpStatus.partialContent,
          contentRangeHeader: 'bytes 250-999/1000',
          etag: '"edge2"',
          lastModified: null,
          expectedStart: 250,
          sameTargetEndpoint: false,
        ),
        750,
      );

      // 显式 Accept-Ranges: none 的 200 不标为可续传；POST 不续传。
      expect(
        ResumableStreamSpec.fromResponse(
          method: 'GET',
          requestRangeHeader: null,
          statusCode: HttpStatus.ok,
          contentLength: 1000,
          contentRangeHeader: null,
          acceptRangesHeader: 'none',
          etag: null,
          lastModified: null,
        ),
        isNull,
      );
      expect(
        ResumableStreamSpec.fromResponse(
          method: 'POST',
          requestRangeHeader: null,
          statusCode: HttpStatus.ok,
          contentLength: 1000,
          contentRangeHeader: null,
          acceptRangesHeader: 'bytes',
          etag: null,
          lastModified: null,
        ),
        isNull,
      );
    });

    test('RedirectOriginTable 折叠多跳重定向并按归一化端口索引', () {
      final RedirectOriginTable table = RedirectOriginTable(maxEntries: 2);
      final Uri a = Uri.parse('https://emby.example/Videos/1/stream?api_key=k');
      final Uri b = Uri.parse('https://edge1.example:443/hop');
      final Uri c = Uri.parse('https://cdn.example/file.mkv?sign=1');
      table.record(
        fromUri: a,
        toUri: b,
        fromHeaders: const <String, List<String>>{
          'user-agent': <String>['libmpv'],
        },
      );
      table.record(
        fromUri: b,
        toUri: c,
        fromHeaders: const <String, List<String>>{
          'user-agent': <String>['other'],
        },
      );

      // 显式 :443 与隐含 443 命中同一条，且多跳折叠回链头 A。
      final RedirectOriginEntry? entry = table.lookup(
        Uri.parse('https://cdn.example:443/file.mkv?sign=1'),
      );
      expect(entry, isNotNull);
      expect(entry!.originUri, a);
      expect(entry.originHeaders['user-agent'], <String>['libmpv']);
    });
  });

  group('AppNativeProxy 实测传输层透明续传与 302 续签', () {
    late String Function() oldMode;
    late String Function() oldProxy;
    late void Function(String) oldSink;
    late List<String> logs;

    setUp(() {
      oldMode = appUserProxyModeReader;
      oldProxy = appUserProxyReader;
      oldSink = appNativeProxyLogSink;
      appUserProxyModeReader = () => kProxyModeDirect;
      logs = <String>[];
      appNativeProxyLogSink = logs.add;
    });

    tearDown(() {
      appUserProxyModeReader = oldMode;
      appUserProxyReader = oldProxy;
      appNativeProxyLogSink = oldSink;
    });

    String authOf(AppNativeProxy relay) =>
        'Basic ${base64.encode(utf8.encode(relay.endpoint.userInfo))}';

    Future<({int status, Uint8List body})> relayGet(
      AppNativeProxy relay,
      Uri target, {
      String? range,
      Map<String, String> headers = const <String, String>{},
      bool followRedirects = false,
    }) async {
      final HttpClient client = HttpClient()
        ..autoUncompress = false
        ..findProxy = (Uri _) =>
            'PROXY ${relay.endpoint.host}:${relay.endpoint.port}';
      try {
        final HttpClientRequest req = await client.getUrl(target);
        req.followRedirects = followRedirects;
        req.headers.set(HttpHeaders.proxyAuthorizationHeader, authOf(relay));
        if (range != null) req.headers.set(HttpHeaders.rangeHeader, range);
        for (final MapEntry<String, String> e in headers.entries) {
          req.headers.set(e.key, e.value);
        }
        final HttpClientResponse res = await req.close();
        final BytesBuilder buf = BytesBuilder(copy: false);
        await for (final List<int> chunk in res) {
          buf.add(chunk);
        }
        return (status: res.statusCode, body: buf.takeBytes());
      } finally {
        client.close(force: true);
      }
    }

    ({int start, int end}) parseReqRange(String? range, int total) {
      if (range == null) return (start: 0, end: total - 1);
      expect(range, startsWith('bytes='));
      final List<String> bounds = range.substring('bytes='.length).split('-');
      expect(bounds, hasLength(2), reason: range);
      return (
        start: int.parse(bounds.first),
        end: bounds.last.isEmpty ? total - 1 : int.parse(bounds.last),
      );
    }

    test('上游多次中途强断连接：中继内无缝 Range 续传，客户端单次响应收齐完整字节', () async {
      // 320 KiB 确定性数据，故意在第 1、2、3 次各发 80 KiB（>= 64 KiB 进度重置阈值）后强断。
      final Uint8List payload = Uint8List.fromList(
        List<int>.generate(320 * 1024, (int i) => (i * 31 + 7) & 0xFF),
      );
      final List<String?> seenRanges = <String?>[];
      final HttpServer origin = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => origin.close(force: true));
      int dropRemaining = 3;
      origin.listen((HttpRequest req) async {
        final String? range = req.headers.value(HttpHeaders.rangeHeader);
        seenRanges.add(range);
        final ({int start, int end}) r = parseReqRange(range, payload.length);
        final HttpResponse res = req.response;
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        res.headers.set(HttpHeaders.etagHeader, '"uhd-movie"');
        res.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${r.start}-${r.end}/${payload.length}',
        );
        res.contentLength = r.end - r.start + 1;
        if (dropRemaining > 0 && r.end - r.start + 1 > 80 * 1024) {
          dropRemaining--;
          res.add(Uint8List.sublistView(payload, r.start, r.start + 80 * 1024));
          await res.flush();
          res.addError(const HttpException('simulated mid-stream drop'));
          try {
            await res.close();
          } catch (_) {}
          return;
        }
        res.add(Uint8List.sublistView(payload, r.start, r.end + 1));
        await res.close();
      });

      final AppNativeProxy relay = await AppNativeProxy.start(
        resumeBackoffs: const <Duration>[
          Duration.zero,
          Duration(milliseconds: 10),
          Duration(milliseconds: 20),
        ],
      );
      addTearDown(relay.close);

      final result = await relayGet(
        relay,
        Uri.parse('http://127.0.0.1:${origin.port}/movie.mkv'),
        range: 'bytes=0-',
      );
      expect(result.status, HttpStatus.partialContent);
      expect(result.body, payload);
      expect(seenRanges, <String?>[
        'bytes=0-',
        'bytes=${80 * 1024}-',
        'bytes=${160 * 1024}-',
        'bytes=${240 * 1024}-',
      ]);
    });

    test('上游中途静默挂死（半开连接停滞）：读停滞超时触发透明续传，不等 mpv 30s 超时', () async {
      final Uint8List payload = Uint8List.fromList(
        List<int>.generate(128 * 1024, (int i) => (i * 13 + 3) & 0xFF),
      );
      final List<Completer<void>> stalls = <Completer<void>>[];
      final HttpServer origin = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() async {
        for (final Completer<void> c in stalls) {
          if (!c.isCompleted) c.complete();
        }
        await origin.close(force: true);
      });
      int requests = 0;
      origin.listen((HttpRequest req) async {
        requests++;
        final String? range = req.headers.value(HttpHeaders.rangeHeader);
        final ({int start, int end}) r = parseReqRange(range, payload.length);
        final HttpResponse res = req.response;
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${r.start}-${r.end}/${payload.length}',
        );
        res.contentLength = r.end - r.start + 1;
        if (requests == 1) {
          res.add(Uint8List.sublistView(payload, 0, 32 * 1024));
          await res.flush();
          // 模拟半开死连接：既不发字节也不关 socket。
          final Completer<void> hang = Completer<void>();
          stalls.add(hang);
          await hang.future;
          try {
            await res.close();
          } catch (_) {}
          return;
        }
        res.add(Uint8List.sublistView(payload, r.start, r.end + 1));
        await res.close();
      });

      final AppNativeProxy relay = await AppNativeProxy.start(
        resumableReadTimeout: const Duration(milliseconds: 200),
        resumeBackoffs: const <Duration>[
          Duration.zero,
          Duration(milliseconds: 10),
        ],
      );
      addTearDown(relay.close);

      final result = await relayGet(
        relay,
        Uri.parse('http://127.0.0.1:${origin.port}/stalled.mkv'),
        range: 'bytes=0-',
      ).timeout(const Duration(seconds: 5));
      expect(result.status, HttpStatus.partialContent);
      expect(result.body, payload);
      expect(requests, 2);
    });

    test(
      'Emby 302 签名直链中途断流 + 过期 403，且后续 seek 仍打旧直链：中继自动回源重取新 302 并保护跨源凭据',
      () async {
        final Uint8List payload = Uint8List.fromList(
          List<int>.generate(256 * 1024, (int i) => (i * 17 + 11) & 0xFF),
        );
        // 两台独立端口模拟跨源：Emby 源站 -> CDN 节点（验证 Authorization 不泄漏给 CDN）。
        final HttpServer cdn = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => cdn.close(force: true));
        final HttpServer emby = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => emby.close(force: true));

        int embyRedirectIssue = 0;
        final List<String?> embyAuthHeaders = <String?>[];
        final List<String?> cdnAuthHeaders = <String?>[];
        final List<String> cdnPaths = <String>[];

        emby.listen((HttpRequest req) async {
          embyAuthHeaders.add(
            req.headers.value(HttpHeaders.authorizationHeader),
          );
          embyRedirectIssue++;
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(
            HttpHeaders.locationHeader,
            'http://127.0.0.1:${cdn.port}/vod/movie.mkv?sign=tok$embyRedirectIssue',
          );
          await req.response.close();
        });

        int tok1Hits = 0;
        cdn.listen((HttpRequest req) async {
          cdnAuthHeaders.add(
            req.headers.value(HttpHeaders.authorizationHeader),
          );
          cdnPaths.add('${req.uri.path}?${req.uri.query}');
          final String? range = req.headers.value(HttpHeaders.rangeHeader);
          final ({int start, int end}) r = parseReqRange(range, payload.length);
          if (req.uri.queryParameters['sign'] == 'tok1') {
            tok1Hits++;
            if (tok1Hits == 1) {
              // 第一次播到 96 KiB 后 CDN 切断连接，且 tok1 从此过期！
              req.response.statusCode = HttpStatus.partialContent;
              req.response.headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes ${r.start}-${r.end}/${payload.length}',
              );
              req.response.contentLength = r.end - r.start + 1;
              req.response.add(Uint8List.sublistView(payload, 0, 96 * 1024));
              await req.response.flush();
              req.response.addError(
                const HttpException('simulated CDN drop before expiry'),
              );
              try {
                await req.response.close();
              } catch (_) {}
              return;
            }
            req.response.statusCode = HttpStatus.forbidden;
            await req.response.close();
            return;
          }
          // tok2 正常提供完整 Range。
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes ${r.start}-${r.end}/${payload.length}',
          );
          req.response.contentLength = r.end - r.start + 1;
          req.response.add(Uint8List.sublistView(payload, r.start, r.end + 1));
          await req.response.close();
        });

        final AppNativeProxy relay = await AppNativeProxy.start(
          resumeBackoffs: const <Duration>[
            Duration.zero,
            Duration(milliseconds: 10),
          ],
        );
        addTearDown(relay.close);

        // 1) 首请求 Emby 拿 302（就像 libmpv 打开 Emby streamUrl）。
        final HttpClient client = HttpClient()
          ..autoUncompress = false
          ..findProxy = (Uri _) =>
              'PROXY ${relay.endpoint.host}:${relay.endpoint.port}';
        addTearDown(() => client.close(force: true));
        final HttpClientRequest firstReq = await client.getUrl(
          Uri.parse('http://127.0.0.1:${emby.port}/Videos/42/stream'),
        );
        firstReq.followRedirects = false;
        firstReq.headers.set(
          HttpHeaders.proxyAuthorizationHeader,
          authOf(relay),
        );
        firstReq.headers.set(HttpHeaders.authorizationHeader, 'Bearer secret');
        final HttpClientResponse firstRes = await firstReq.close();
        expect(firstRes.statusCode, HttpStatus.found);
        final String loc1 = firstRes.headers.value(HttpHeaders.locationHeader)!;
        await firstRes.drain<void>();
        expect(loc1, contains('sign=tok1'));

        // 2) 跟进 302 到 tok1：播到 96 KiB 断连且 tok1 过期 403，中继自动回源拿 tok2 续齐。
        final streamRes = await relayGet(
          relay,
          Uri.parse(loc1),
          range: 'bytes=0-',
        );
        expect(streamRes.status, HttpStatus.partialContent);
        expect(streamRes.body, payload);
        expect(embyRedirectIssue, 2);
        // 源站两次都拿到 Authorization；跨源 CDN 绝不收到源站 Authorization！
        expect(embyAuthHeaders, <String?>['Bearer secret', 'Bearer secret']);
        expect(cdnAuthHeaders, everyElement(isNull));

        // 3) 模拟播放 30 分钟后用户 seek：libmpv 仍拿着旧 loc1(tok1) 发新 Range，
        //    中继直接用刷新后的 tok2 无感返回正确字节。
        final seekRes = await relayGet(
          relay,
          Uri.parse(loc1),
          range: 'bytes=${200 * 1024}-${payload.length - 1}',
        );
        expect(seekRes.status, HttpStatus.partialContent);
        expect(seekRes.body, Uint8List.sublistView(payload, 200 * 1024));
        expect(cdnPaths.last, '/vod/movie.mkv?sign=tok2');
      },
    );

    test('续传请求连得上却一直不回响应头：限时作废并断开那条连接，再试一次续上', () async {
      final Uint8List payload = Uint8List.fromList(
        List<int>.generate(128 * 1024, (int i) => (i * 17 + 5) & 0xFF),
      );
      final ServerSocket origin = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final List<Socket> sockets = <Socket>[];
      addTearDown(() async {
        for (final Socket s in sockets) {
          s.destroy();
        }
        await origin.close();
      });
      // 沉默的那条连接是否被中继主动断开（不释放就会一直挂到上游自己关）。
      final Completer<void> silentClosed = Completer<void>();
      final List<String> ranges = <String>[];
      origin.listen((Socket socket) {
        sockets.add(socket);
        final int conn = sockets.length;
        final List<int> buf = <int>[];
        void onGone() {
          if (conn == 2 && !silentClosed.isCompleted) silentClosed.complete();
        }

        unawaited(socket.done.then<void>((_) {}, onError: (Object _) {}));
        socket.listen(
          (List<int> data) {
            buf.addAll(data);
            final String text = latin1.decode(buf);
            if (!text.contains('\r\n\r\n')) return;
            buf.clear();
            final String range = text
                .split('\r\n')
                .singleWhere((String l) => l.toLowerCase().startsWith('range:'))
                .substring('range:'.length)
                .trim();
            ranges.add(range);
            // 第 2 条连接（第一次续传）：收下请求，一个字节也不回。
            if (conn == 2) return;
            final ({int start, int end}) r = parseReqRange(
              range,
              payload.length,
            );
            socket.write(
              'HTTP/1.1 206 Partial Content\r\n'
              'Content-Range: bytes ${r.start}-${r.end}/${payload.length}\r\n'
              'Content-Length: ${r.end - r.start + 1}\r\n\r\n',
            );
            if (conn == 1) {
              // 发一段就断：触发续传。
              socket.add(Uint8List.sublistView(payload, 0, 80 * 1024));
              unawaited(
                socket.flush().then<void>(
                  (_) => socket.close(),
                  onError: (Object _) {},
                ),
              );
              return;
            }
            socket.add(Uint8List.sublistView(payload, r.start, r.end + 1));
          },
          onDone: onGone,
          onError: (Object _) => onGone(),
        );
      });

      final AppNativeProxy relay = await AppNativeProxy.start(
        resumableReadTimeout: const Duration(milliseconds: 300),
        resumeBackoffs: const <Duration>[
          Duration.zero,
          Duration(milliseconds: 10),
        ],
      );
      addTearDown(relay.close);

      final ({int status, Uint8List body}) result = await relayGet(
        relay,
        Uri.parse('http://127.0.0.1:${origin.port}/silent.mkv'),
        range: 'bytes=0-',
      ).timeout(const Duration(seconds: 10));
      expect(result.status, HttpStatus.partialContent);
      expect(result.body, payload);
      expect(ranges, <String>[
        'bytes=0-',
        'bytes=${80 * 1024}-',
        'bytes=${80 * 1024}-',
      ]);
      await silentClosed.future.timeout(const Duration(seconds: 5));
    });

    test('不可续传或服务端不兼容 Range 时：头后异常立即强断下游 socket，绝不挂死到超时', () async {
      // 模拟不可续传（定长 Accept-Ranges: none 与 chunked 实时流）中途断连：
      // 旧版代码在这里尝试写 502 抛 StateError 导致下游 socket 永不关闭、libmpv 傻等 30s 超时。
      final HttpServer origin = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => origin.close(force: true));
      origin.listen((HttpRequest req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'none');
        if (req.uri.path == '/fixed-non-resumable.bin') {
          req.response.contentLength = 100 * 1024;
        }
        req.response.add(Uint8List(16 * 1024));
        await req.response.flush();
        req.response.addError(const HttpException('simulated upstream drop'));
        try {
          await req.response.close();
        } catch (_) {}
      });

      final AppNativeProxy relay = await AppNativeProxy.start();
      addTearDown(relay.close);

      for (final String path in <String>[
        '/fixed-non-resumable.bin',
        '/chunked-live.bin',
      ]) {
        // 必须在 3 秒内观测到异常/断连，而不是挂死或收到伪完整 EOF。
        await expectLater(
          relayGet(
            relay,
            Uri.parse('http://127.0.0.1:${origin.port}$path'),
          ).timeout(const Duration(seconds: 3)),
          throwsA(isA<HttpException>()),
          reason: path,
        );
      }
    });

    test('复用连接池里已被对端关闭的 keep-alive socket：头前自动换新连接重试成功', () async {
      final ServerSocket rawOrigin = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(rawOrigin.close);
      int connections = 0;
      rawOrigin.listen((Socket socket) {
        connections++;
        final int connId = connections;
        int requestsOnSocket = 0;
        final List<int> buf = <int>[];
        socket.listen((List<int> data) {
          buf.addAll(data);
          final String text = latin1.decode(buf);
          if (!text.contains('\r\n\r\n')) return;
          buf.clear();
          requestsOnSocket++;
          if (connId == 1 && requestsOnSocket == 2) {
            // 第二次复用同一 keep-alive 连接时立刻强断，模拟对端空闲超时回收。
            socket.destroy();
            return;
          }
          const String body = 'ok-body';
          socket.write(
            'HTTP/1.1 200 OK\r\n'
            'Content-Length: ${body.length}\r\n'
            'Connection: keep-alive\r\n\r\n'
            '$body',
          );
        });
      });

      final AppNativeProxy relay = await AppNativeProxy.start();
      addTearDown(relay.close);
      final Uri url = Uri.parse('http://127.0.0.1:${rawOrigin.port}/ping');

      final first = await relayGet(relay, url);
      expect(first.status, HttpStatus.ok);
      expect(utf8.decode(first.body), 'ok-body');

      final second = await relayGet(relay, url);
      expect(second.status, HttpStatus.ok);
      expect(utf8.decode(second.body), 'ok-body');
      expect(connections, 2);
    });
  });
}
