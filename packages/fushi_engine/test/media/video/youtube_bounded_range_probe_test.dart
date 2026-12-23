// BUG-6231：googlevideo 对带 `rqh=1` 的直链只接受有界 Range，无 Range 的 HEAD 稳定 403。
// youtube_explode 取流后用这种 HEAD 探测首条流，于是能用的流被判 403、5 个 client 全挂。
// YoutubeProbingHttpClient 把这种 HEAD 换成取尾字节的有界 GET，再还原成 HEAD 语义。
import 'dart:async';

import 'package:fushi_engine/media/video/youtube_source_resolver.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String _rqhUrl =
    'https://rr1---sn-abc.googlevideo.com/videoplayback?itag=137&rqh=1&clen=1000&c=VISIONOS';

/// 只回 206 / 403 的假 googlevideo：记下收到的每个请求。
({YoutubeProbingHttpClient client, List<http.BaseRequest> seen}) _fake({
  required int status,
  bool withContentRange = true,
}) {
  final List<http.BaseRequest> seen = <http.BaseRequest>[];
  final MockClient mock = MockClient((http.Request request) async {
    seen.add(request);
    if (request.method == 'HEAD' && request.url.queryParameters['rqh'] == '1') {
      return http.Response('', 403, request: request);
    }
    return http.Response(
      status == 206 ? 'x' : '',
      status,
      request: request,
      headers: <String, String>{
        if (status == 206 && withContentRange)
          'content-range': 'bytes 999-999/1000',
      },
    );
  });
  return (client: YoutubeProbingHttpClient(mock), seen: seen);
}

void main() {
  test(
    'rqh=1 HEAD becomes a tail-byte ranged GET and reads back as a 200 HEAD',
    () async {
      final f = _fake(status: 206);
      final http.Response r = await f.client.head(Uri.parse(_rqhUrl));
      expect(f.seen.single.method, 'GET');
      expect(f.seen.single.headers['Range'], 'bytes=999-999');
      expect(r.statusCode, 200);
      expect(r.headers['content-length'], '1000');
      expect(r.headers.containsKey('content-range'), isFalse);
      expect(r.bodyBytes, isEmpty);
    },
  );

  test(
    'a stream that only serves its opening window still fails the probe',
    () async {
      final f = _fake(status: 403);
      await expectLater(
        f.client.head(Uri.parse(_rqhUrl)),
        throwsA(isA<YoutubeStreamRangeRefusedException>()),
      );
      expect(f.seen.single.method, 'GET');
    },
  );

  test(
    'a server that ignores Range (200 + whole stream) is not downloaded by the probe',
    () async {
      bool cancelled = false;
      int chunksPulled = 0;
      final StreamController<List<int>> body = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      // 永不结束的「整条视频」：探测若去读完 body 就会挂死在这里。
      body.onListen = () {
        chunksPulled++;
        body.add(List<int>.filled(1024, 0));
      };
      final MockClient mock = MockClient.streaming((
        http.BaseRequest request,
        http.ByteStream _,
      ) async {
        return http.StreamedResponse(
          body.stream,
          200,
          request: request,
          headers: <String, String>{'content-length': '1000'},
        );
      });
      final http.Response r = await YoutubeProbingHttpClient(
        mock,
      ).head(Uri.parse(_rqhUrl)).timeout(const Duration(seconds: 5));
      expect(r.statusCode, 200);
      expect(r.bodyBytes, isEmpty);
      expect(cancelled, isTrue);
      expect(chunksPulled, lessThanOrEqualTo(1));
    },
  );

  test('HEAD without rqh=1, or to another host, is sent unchanged', () async {
    final f = _fake(status: 200);
    await f.client.head(
      Uri.parse(
        'https://rr1---sn-abc.googlevideo.com/videoplayback?itag=137&clen=1000',
      ),
    );
    await f.client.head(
      Uri.parse('https://i.ytimg.com/vi/x/maxresdefault.jpg?rqh=1'),
    );
    expect(f.seen.map((http.BaseRequest r) => r.method), <String>[
      'HEAD',
      'HEAD',
    ]);
    expect(
      f.seen.every((http.BaseRequest r) => r.headers['Range'] == null),
      isTrue,
    );
  });

  test('probe range falls back to the first byte when clen is unknown', () {
    expect(youtubeProbeRange(Uri.parse(_rqhUrl)), 'bytes=999-999');
    expect(
      youtubeProbeRange(
        Uri.parse('https://x.googlevideo.com/videoplayback?rqh=1'),
      ),
      'bytes=0-0',
    );
    expect(youtubeContentRangeTotal('bytes 0-0/12345'), 12345);
    expect(youtubeContentRangeTotal('bytes 0-0/*'), isNull);
    expect(youtubeContentRangeTotal(null), isNull);
  });
}
