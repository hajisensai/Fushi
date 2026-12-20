import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi/src/media/video/online/anime_episode_downloader.dart';
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/sync/remote_video_client.dart'
    show RemoteDownloadCancelled;
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/net/hls_relay_normalizer.dart'
    show kTransportStreamPacketLength;
import 'package:path/path.dart' as p;
import 'package:fushi_compute/fushi_compute.dart';

import '../../../sync/temp_dir_cleanup.dart';

/// 浏览阶段 2b：在线视频源一集的整片下载（直链 / HLS 分片 + AES-128 + 图片伪装
/// 前缀 + 断点续传 + 取消）。HLS 与直链都打本机回环 HttpServer，ffmpeg 转封装注入假件。
void main() {
  group('parseHlsMediaPlaylist', () {
    final Uri base = Uri.parse('https://cdn.example/show/ep1/index.m3u8?t=1');

    test('segments resolve against the playlist url and count from '
        'MEDIA-SEQUENCE', () {
      final HlsMediaPlaylist playlist = parseHlsMediaPlaylist(
        '#EXTM3U\n'
        '#EXT-X-VERSION:3\n'
        '#EXT-X-TARGETDURATION:10\n'
        '#EXT-X-MEDIA-SEQUENCE: 5\n'
        '#EXTINF:10.0,\n'
        'seg5.ts\n'
        '\n'
        '#EXTINF:10.0,\n'
        '/abs/seg6.ts?sig=x\n'
        '#EXTINF:10.0,\n'
        'https://other.example/seg7.ts\n'
        '#EXT-X-ENDLIST\n',
        base,
      );
      expect(playlist.segments.map((HlsSegment s) => s.uri.toString()), [
        'https://cdn.example/show/ep1/seg5.ts',
        'https://cdn.example/abs/seg6.ts?sig=x',
        'https://other.example/seg7.ts',
      ]);
      expect(playlist.segments.map((HlsSegment s) => s.sequence), [5, 6, 7]);
      expect(playlist.segments.every((HlsSegment s) => s.key == null), isTrue);
      expect(playlist.isFragmentedMp4, isFalse);
    });

    test('no MEDIA-SEQUENCE starts at 0; CRLF line endings are fine', () {
      final HlsMediaPlaylist playlist = parseHlsMediaPlaylist(
        '#EXTM3U\r\n#EXTINF:4,\r\na.ts\r\n#EXTINF:4,\r\nb.ts\r\n',
        base,
      );
      expect(playlist.segments.map((HlsSegment s) => s.sequence), [0, 1]);
      expect(playlist.segments.last.uri.path, '/show/ep1/b.ts');
    });

    test('AES-128 keys with and without IV; METHOD=NONE clears the key', () {
      final HlsMediaPlaylist playlist = parseHlsMediaPlaylist(
        '#EXTM3U\n'
        '#EXT-X-MEDIA-SEQUENCE:10\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="key1.bin",IV=0x000102030405060708090A0B0C0D0E0F\n'
        '#EXTINF:4,\n'
        'a.ts\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="https://keys.example/k2?a=1,b=2"\n'
        '#EXTINF:4,\n'
        'b.ts\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="k3",IV=0xABC\n'
        '#EXTINF:4,\n'
        'c.ts\n'
        '#EXT-X-KEY:METHOD=NONE\n'
        '#EXTINF:4,\n'
        'd.ts\n',
        base,
      );
      final List<HlsSegment> s = playlist.segments;
      expect(s[0].key!.uri.toString(), 'https://cdn.example/show/ep1/key1.bin');
      expect(s[0].key!.iv, List<int>.generate(16, (int i) => i));
      // 带引号的 URI 里的逗号不能把属性切断。
      expect(s[1].key!.uri.toString(), 'https://keys.example/k2?a=1,b=2');
      expect(s[1].key!.iv, isNull);
      // 短 IV 左侧补零到 16 字节。
      expect(s[2].key!.iv, <int>[...List<int>.filled(14, 0), 0x0A, 0xBC]);
      expect(s[3].key, isNull);
      expect(s.map((HlsSegment x) => x.sequence), [10, 11, 12, 13]);
    });

    test('EXT-X-MAP init section applies to following segments', () {
      final HlsMediaPlaylist playlist = parseHlsMediaPlaylist(
        '#EXTM3U\n'
        '#EXTINF:4,\n'
        'pre.m4s\n'
        '#EXT-X-MAP:URI="init.mp4"\n'
        '#EXTINF:4,\n'
        'a.m4s\n'
        '#EXTINF:4,\n'
        'b.m4s\n',
        base,
      );
      expect(playlist.segments.first.initSection, isNull);
      expect(
        playlist.segments[1].initSection.toString(),
        'https://cdn.example/show/ep1/init.mp4',
      );
      expect(
        playlist.segments[2].initSection,
        playlist.segments[1].initSection,
      );
      expect(playlist.isFragmentedMp4, isTrue);
    });

    test('byte ranges and SAMPLE-AES are reported as unsupported', () {
      Matcher unsupported(String reason) => throwsA(
        isA<AnimeEpisodeDownloadUnsupported>().having(
          (AnimeEpisodeDownloadUnsupported e) => e.reason,
          'reason',
          contains(reason),
        ),
      );
      expect(
        () => parseHlsMediaPlaylist(
          '#EXTM3U\n#EXTINF:4,\n#EXT-X-BYTERANGE:1000@0\nall.ts\n',
          base,
        ),
        unsupported('byte-range'),
      );
      expect(
        () => parseHlsMediaPlaylist(
          '#EXTM3U\n#EXT-X-MAP:URI="all.mp4",BYTERANGE="800@0"\n'
          '#EXTINF:4,\na.m4s\n',
          base,
        ),
        unsupported('byte-range'),
      );
      expect(
        () => parseHlsMediaPlaylist(
          '#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://x"\n'
          '#EXTINF:4,\na.ts\n',
          base,
        ),
        unsupported('SAMPLE-AES'),
      );
    });
  });

  group('hlsSequenceIv', () {
    test('big-endian media sequence in a 16-byte IV', () {
      expect(hlsSequenceIv(0), Uint8List(16));
      expect(hlsSequenceIv(1), <int>[...List<int>.filled(15, 0), 1]);
      expect(hlsSequenceIv(0x0102), <int>[
        ...List<int>.filled(14, 0),
        0x01,
        0x02,
      ]);
      expect(hlsSequenceIv(0x0A0B0C0D), <int>[
        ...List<int>.filled(12, 0),
        0x0A,
        0x0B,
        0x0C,
        0x0D,
      ]);
      expect(hlsSequenceIv(7).length, 16);
    });
  });

  group('decryptHlsSegment', () {
    test('round-trips AES-128-CBC with PKCS7 padding', () {
      final Uint8List key = Uint8List.fromList(
        List<int>.generate(16, (int i) => i * 7),
      );
      final Uint8List iv = hlsSequenceIv(42);
      for (final int length in <int>[1, 15, 16, 17, 188 * 3]) {
        final Uint8List plain = Uint8List.fromList(
          List<int>.generate(length, (int i) => (i * 31) & 0xff),
        );
        final Uint8List cipher = _encrypt(plain, key, iv);
        expect(cipher.length % 16, 0);
        expect(cipher.length, greaterThan(length));
        expect(decryptHlsSegment(cipher, key, iv), plain, reason: '$length');
      }
    });

    test('a wrong key does not silently yield the plaintext', () {
      final Uint8List key = Uint8List(16);
      final Uint8List wrong = Uint8List(16)..[0] = 1;
      final Uint8List plain = _tsPackets(2);
      final Uint8List cipher = _encrypt(plain, key, hlsSequenceIv(0));
      Uint8List? out;
      try {
        out = decryptHlsSegment(cipher, wrong, hlsSequenceIv(0));
      } on Object {
        out = null; // 填充校验失败抛出也可接受。
      }
      expect(out, isNot(plain));
    });
  });

  group('unwrapHlsSegmentPayload', () {
    test('strips a PNG disguise in front of MPEG-TS', () {
      final Uint8List ts = _tsPackets(6);
      expect(unwrapHlsSegmentPayload(_pngDisguised(ts)), ts);
    });

    test('plain TS and a real image are returned unchanged', () {
      final Uint8List ts = _tsPackets(4);
      expect(identical(unwrapHlsSegmentPayload(ts), ts), isTrue);
      final Uint8List image = _pngDisguised(Uint8List(0));
      expect(unwrapHlsSegmentPayload(image), image);
    });
  });

  group('AnimeEpisodeDownloader', () {
    late Directory tmp;
    late _FixtureServer server;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('fushi-anime-dl-');
      server = await _FixtureServer.start();
    });

    tearDown(() async {
      await server.close();
      await cleanupTempDir(tmp);
    });

    HttpClient plainClient() => HttpClient()..findProxy = (_) => 'DIRECT';

    AnimeEpisodeDownloader downloader(
      FfmpegBackend ffmpeg, {
      Duration stallTimeout = kAnimeEpisodeStallTimeout,
    }) => AnimeEpisodeDownloader(
      httpClientFactory: plainClient,
      ffmpeg: () => ffmpeg,
      stallTimeout: stallTimeout,
    );

    group('DASH 分离流：画面 + 外挂音轨合成（EXlaIL2eKQ）', () {
      void serve(String path, List<int> bytes) {
        server.routes[path] = (HttpRequest request) async {
          request.response.contentLength = bytes.length;
          request.response.add(bytes);
          await request.response.close();
        };
      }

      test('e_LVlqyUd-: 音轨阶段继续报累计字节（画面 + 音轨），不停在画面的 100%', () async {
        serve('/v.m4s', List<int>.filled(4000, 1));
        serve('/a.m4a', List<int>.filled(3000, 2));
        final File dest = File(p.join(tmp.path, 'out', 'ep.mkv'));
        final List<(int, int?)> reports = <(int, int?)>[];
        await downloader(
          _FakeFfmpeg.succeeding(<int>[7, 7, 7]),
        ).downloadWithExternalAudio(
          url: server.url('/v.m4s'),
          audioUrls: <String>[server.url('/a.m4a')],
          headers: const <String, String>{},
          dest: dest,
          onBytes: (int received, int? total) => reports.add((received, total)),
        );
        expect(reports, contains((4000, 4000)));
        expect(reports.last, (7000, null));
      });

      test('两路都下完后 ffmpeg -c copy 合成，画面自带音轨在前、外挂音轨随后', () async {
        serve('/v.m4s', List<int>.filled(4000, 1));
        serve('/a.m4a', List<int>.filled(3000, 2));
        final File dest = File(p.join(tmp.path, 'out', 'ep.mkv'));
        final _FakeFfmpeg ffmpeg = _FakeFfmpeg.succeeding(<int>[7, 7, 7]);
        final List<double> progress = <double>[];
        await downloader(ffmpeg).downloadWithExternalAudio(
          url: server.url('/v.m4s'),
          audioUrls: <String>[server.url('/a.m4a')],
          headers: <String, String>{'Referer': 'https://site.example/'},
          dest: dest,
          onProgress: progress.add,
        );
        expect(await dest.readAsBytes(), <int>[7, 7, 7]);
        final List<String> args = ffmpeg.calls.single;
        expect(args.where((String a) => a == '-i').length, 2);
        expect(
          args,
          containsAllInOrder(<String>[
            '-map',
            '0:v',
            '-map',
            '0:a?',
            '-map',
            '1:a',
            '-c',
            'copy',
          ]),
        );
        expect(server.requests.map((_Req r) => r.referer).toSet(), <String?>{
          'https://site.example/',
        });
        // 分量文件合成后清掉。
        expect(await File('${dest.path}.video').exists(), isFalse);
        expect(await File('${dest.path}.audio0').exists(), isFalse);
        expect(progress.last, 1.0);
      });

      test('合成失败如实抛错，不留一个无声视频当下载成功', () async {
        serve('/v.m4s', List<int>.filled(4000, 1));
        serve('/a.m4a', List<int>.filled(3000, 2));
        final File dest = File(p.join(tmp.path, 'out', 'ep.mkv'));
        await expectLater(
          downloader(_FakeFfmpeg.failing()).downloadWithExternalAudio(
            url: server.url('/v.m4s'),
            audioUrls: <String>[server.url('/a.m4a')],
            headers: const <String, String>{},
            dest: dest,
          ),
          throwsStateError,
        );
        expect(await dest.exists(), isFalse);
      });

      /// 带 ETag、支持 `Range: bytes=0-0` 探身份的直链分量。
      void serveVersioned(
        String path,
        List<int> bytes,
        String? Function() etag,
      ) {
        server.routes[path] = (HttpRequest request) async {
          final String? tag = etag();
          if (tag != null) {
            request.response.headers.set(HttpHeaders.etagHeader, tag);
          }
          final String? range = request.headers.value(HttpHeaders.rangeHeader);
          if (range == 'bytes=0-0') {
            request.response.statusCode = HttpStatus.partialContent;
            request.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 0-0/${bytes.length}',
            );
            request.response.contentLength = 1;
            request.response.add(bytes.sublist(0, 1));
          } else {
            request.response.contentLength = bytes.length;
            request.response.add(bytes);
          }
          await request.response.close();
        };
      }

      void serveForbidden(String path) {
        server.routes[path] = (HttpRequest request) async {
          request.response.statusCode = HttpStatus.forbidden;
          await request.response.close();
        };
      }

      int fullGets(String path) => server.requests
          .where((_Req r) => r.path == path && r.range == null)
          .length;

      test('画面自带原声时，替代配音 403 只跳过这一条，整集照常带原声下完', () async {
        serve('/v.m4s', List<int>.filled(4000, 1));
        serveForbidden('/dub.m4a');
        final File dest = File(p.join(tmp.path, 'out', 'ep.mkv'));
        final _FakeFfmpeg ffmpeg = _FakeFfmpeg.succeeding(<int>[
          9,
        ], videoHasAudio: true);
        await downloader(ffmpeg).downloadWithExternalAudio(
          url: server.url('/v.m4s'),
          audioUrls: <String>[server.url('/dub.m4a')],
          headers: const <String, String>{},
          dest: dest,
        );
        expect(await dest.readAsBytes(), <int>[9]);
        final List<String> args = ffmpeg.calls.single;
        // 只剩画面一路输入：自带原声经 `0:a?` 保留，失败的配音不进合成。
        expect(args.where((String a) => a == '-i').length, 1);
        expect(args, isNot(contains('1:a')));
        expect(ffmpeg.probes, hasLength(1));
        expect(ffmpeg.probes.single.last, '${dest.path}.video');
        // 成功后分量与断点文件全部清掉。
        final List<String> left = <String>[
          for (final FileSystemEntity e in dest.parent.listSync())
            p.basename(e.path),
        ];
        expect(left, <String>['ep.mkv']);
      });

      test('多条外挂音轨里一条失败：跳过它，其余照常合成', () async {
        serve('/v.m4s', List<int>.filled(4000, 1));
        serve('/a0.m4a', List<int>.filled(3000, 2));
        serveForbidden('/a1.m4a');
        final File dest = File(p.join(tmp.path, 'out', 'ep.mkv'));
        final _FakeFfmpeg ffmpeg = _FakeFfmpeg.succeeding(<int>[
          9,
        ], videoHasAudio: false);
        await downloader(ffmpeg).downloadWithExternalAudio(
          url: server.url('/v.m4s'),
          audioUrls: <String>[server.url('/a0.m4a'), server.url('/a1.m4a')],
          headers: const <String, String>{},
          dest: dest,
        );
        final List<String> args = ffmpeg.calls.single;
        expect(args.where((String a) => a == '-i').length, 2);
        expect(args, contains('${dest.path}.audio0'));
        expect(args, isNot(contains('${dest.path}.audio1')));
      });

      test('纯视频流（无自带音轨）外挂音频全部失败：如实报错，不出无声成品', () async {
        serve('/v.m4s', List<int>.filled(4000, 1));
        serveForbidden('/a.m4a');
        final File dest = File(p.join(tmp.path, 'out', 'ep.mkv'));
        final _FakeFfmpeg ffmpeg = _FakeFfmpeg.succeeding(<int>[
          9,
        ], videoHasAudio: false);
        await expectLater(
          downloader(ffmpeg).downloadWithExternalAudio(
            url: server.url('/v.m4s'),
            audioUrls: <String>[server.url('/a.m4a')],
            headers: const <String, String>{},
            dest: dest,
          ),
          throwsA(isA<HttpException>()),
        );
        expect(await dest.exists(), isFalse);
        expect(ffmpeg.calls, isEmpty);
      });

      test('探不出画面有没有音轨（缺 ffprobe）且外挂音频全部失败：同样如实报错', () async {
        serve('/v.m4s', List<int>.filled(4000, 1));
        serveForbidden('/a.m4a');
        final File dest = File(p.join(tmp.path, 'out', 'ep.mkv'));
        final _FakeFfmpeg ffmpeg = _FakeFfmpeg.succeeding(<int>[9]);
        await expectLater(
          downloader(ffmpeg).downloadWithExternalAudio(
            url: server.url('/v.m4s'),
            audioUrls: <String>[server.url('/a.m4a')],
            headers: const <String, String>{},
            dest: dest,
          ),
          throwsA(isA<HttpException>()),
        );
        expect(await dest.exists(), isFalse);
      });

      test('画面下完、下音频时暂停：继续时复用已校验的完整画面分量，不整段重下', () async {
        final List<int> videoBytes = List<int>.filled(4000, 1);
        serveVersioned('/v.m4s', videoBytes, () => '"v1"');
        final Completer<void> audioGate = Completer<void>();
        final Completer<void> audioStarted = Completer<void>();
        addTearDown(() {
          if (!audioGate.isCompleted) audioGate.complete();
        });
        server.routes['/a.m4a'] = (HttpRequest request) async {
          if (!audioStarted.isCompleted) audioStarted.complete();
          await audioGate.future;
          request.response.contentLength = 3;
          request.response.add(<int>[2, 2, 2]);
          await request.response.close();
        };
        final File dest = File(p.join(tmp.path, 'out', 'ep.mkv'));
        final _FakeFfmpeg ffmpeg = _FakeFfmpeg.succeeding(<int>[
          9,
        ], videoHasAudio: false);
        final Completer<void> pause = Completer<void>();
        final Future<void> first = downloader(ffmpeg).downloadWithExternalAudio(
          url: server.url('/v.m4s'),
          audioUrls: <String>[server.url('/a.m4a')],
          headers: const <String, String>{},
          dest: dest,
          cancelSignal: pause.future,
        );
        await audioStarted.future;
        pause.complete();
        await expectLater(first, throwsA(isA<RemoteDownloadCancelled>()));
        expect(await File('${dest.path}.video').readAsBytes(), videoBytes);
        expect(await File('${dest.path}.video.done').exists(), isTrue);
        expect(fullGets('/v.m4s'), 1);

        // 继续：同一份画面（ETag / 总长不变）只发一次 `bytes=0-0` 探身份。
        audioGate.complete();
        await downloader(ffmpeg).downloadWithExternalAudio(
          url: server.url('/v.m4s'),
          audioUrls: <String>[server.url('/a.m4a')],
          headers: const <String, String>{},
          dest: dest,
        );
        expect(fullGets('/v.m4s'), 1);
        expect(
          server.requests.where(
            (_Req r) => r.path == '/v.m4s' && r.range == 'bytes=0-0',
          ),
          hasLength(1),
        );
        expect(await dest.readAsBytes(), <int>[9]);
      });

      test('继续时画面流已换（ETag 变了）：完整分量作废，整段重下', () async {
        String etag = '"v1"';
        serveVersioned('/v.m4s', List<int>.filled(4000, 1), () => etag);
        serveForbidden('/a.m4a');
        final File dest = File(p.join(tmp.path, 'out', 'ep.mkv'));
        final _FakeFfmpeg ffmpeg = _FakeFfmpeg.succeeding(<int>[
          9,
        ], videoHasAudio: false);
        await expectLater(
          downloader(ffmpeg).downloadWithExternalAudio(
            url: server.url('/v.m4s'),
            audioUrls: <String>[server.url('/a.m4a')],
            headers: const <String, String>{},
            dest: dest,
          ),
          throwsA(isA<HttpException>()),
        );
        expect(fullGets('/v.m4s'), 1);

        etag = '"v2"';
        serve('/a.m4a', <int>[2, 2, 2]);
        await downloader(ffmpeg).downloadWithExternalAudio(
          url: server.url('/v.m4s'),
          audioUrls: <String>[server.url('/a.m4a')],
          headers: const <String, String>{},
          dest: dest,
        );
        expect(fullGets('/v.m4s'), 2);
        expect(await dest.readAsBytes(), <int>[9]);
      });

      // BUG-5117 / HBK-AUDIT-033：总长相同不是版本身份。
      test('继续时画面流被等长替换、服务器不给 ETag：只有总长相同不复用，整段重下', () async {
        serveVersioned('/v.m4s', List<int>.filled(4000, 1), () => null);
        serveForbidden('/a.m4a');
        final File dest = File(p.join(tmp.path, 'out', 'ep.mkv'));
        final _FakeFfmpeg ffmpeg = _FakeFfmpeg.succeeding(<int>[
          9,
        ], videoHasAudio: false);
        await expectLater(
          downloader(ffmpeg).downloadWithExternalAudio(
            url: server.url('/v.m4s'),
            audioUrls: <String>[server.url('/a.m4a')],
            headers: const <String, String>{},
            dest: dest,
          ),
          throwsA(isA<HttpException>()),
        );
        expect(fullGets('/v.m4s'), 1);

        final List<int> replaced = List<int>.filled(4000, 7);
        serveVersioned('/v.m4s', replaced, () => null);
        serve('/a.m4a', <int>[2, 2, 2]);
        await downloader(ffmpeg).downloadWithExternalAudio(
          url: server.url('/v.m4s'),
          audioUrls: <String>[server.url('/a.m4a')],
          headers: const <String, String>{},
          dest: dest,
        );
        expect(fullGets('/v.m4s'), 2);
        expect(await dest.readAsBytes(), <int>[9]);
      });

      test('下载中心放弃一个合成失败的分离流任务：分量与中间件一个不留', () async {
        serve('/v.m4s', List<int>.filled(4000, 1));
        serve('/a0.m4a', List<int>.filled(3000, 2));
        final Completer<void> hold = Completer<void>();
        addTearDown(() {
          if (!hold.isCompleted) hold.complete();
        });
        // 第二条音轨下到一半就卡住 → 超时失败，留下 `.audio1.part`。
        server.routes['/a1.m4a'] = (HttpRequest request) async {
          request.response.headers.set(HttpHeaders.etagHeader, '"a1"');
          request.response.contentLength = 3000;
          request.response.add(List<int>.filled(1000, 3));
          await request.response.flush();
          await hold.future;
          await request.response.close();
        };
        final Directory dir = Directory(p.join(tmp.path, 'dl'));
        final File dest = File(p.join(dir.path, 'ep1.mkv'));
        // 同目录下别的集的文件不能被误删（前缀相同）。
        await dir.create(recursive: true);
        final File sibling = File(p.join(dir.path, 'ep1.mkv2.part'));
        await sibling.writeAsBytes(<int>[1]);
        final AnimeEpisodeDownloader dl = downloader(
          _FakeFfmpeg.failing(videoHasAudio: false),
          stallTimeout: const Duration(milliseconds: 300),
        );
        final InterconnectDownloadManager manager =
            InterconnectDownloadManager();
        addTearDown(manager.dispose);
        await expectLater(
          manager.startVideoDownload(
            id: 'anime-source:x:1:/ep/dash',
            title: 'Episode 1',
            dest: dest,
            run:
                (
                  File target, {
                  void Function(double progress)? onProgress,
                  void Function(int received, int? total)? onBytes,
                  Future<void>? cancelSignal,
                }) => dl.downloadWithExternalAudio(
                  url: server.url('/v.m4s'),
                  audioUrls: <String>[
                    server.url('/a0.m4a'),
                    server.url('/a1.m4a'),
                  ],
                  headers: const <String, String>{},
                  dest: target,
                  cancelSignal: cancelSignal,
                ),
          ),
          throwsStateError,
        );
        final Set<String> before = <String>{
          for (final FileSystemEntity e in dir.listSync()) p.basename(e.path),
        };
        expect(
          before,
          containsAll(<String>[
            'ep1.mkv.video',
            'ep1.mkv.audio0',
            'ep1.mkv.audio1.part',
          ]),
        );
        expect(await manager.discard('anime-source:x:1:/ep/dash'), isTrue);
        expect(
          <String>[
            for (final FileSystemEntity e in dir.listSync()) p.basename(e.path),
          ],
          <String>['ep1.mkv2.part'],
        );
      });
    });

    test('direct file download writes the body and forwards headers', () async {
      final Uint8List body = Uint8List.fromList(
        List<int>.generate(200000, (int i) => (i * 13) & 0xff),
      );
      server.routes['/video.mp4'] = (HttpRequest request) async {
        request.response.headers.contentType = ContentType('video', 'mp4');
        request.response.contentLength = body.length;
        request.response.add(body);
        await request.response.close();
      };
      final File dest = File(p.join(tmp.path, 'out', 'ep1.mp4'));
      final List<double> progress = <double>[];
      final _FakeFfmpeg ffmpeg = _FakeFfmpeg.failing();
      await downloader(ffmpeg).download(
        url: server.url('/video.mp4'),
        headers: <String, String>{'Referer': 'https://site.example/'},
        dest: dest,
        onProgress: progress.add,
      );
      expect(await dest.readAsBytes(), body);
      expect(await File('${dest.path}.part').exists(), isFalse);
      expect(server.requests.single.path, '/video.mp4');
      expect(server.requests.single.referer, 'https://site.example/');
      expect(progress, isNotEmpty);
      expect(progress.last, closeTo(1.0, 1e-9));
      expect(ffmpeg.calls, isEmpty);
    });

    const String mediaText =
        '#EXTM3U\n'
        '#EXT-X-TARGETDURATION:4\n'
        '#EXT-X-MEDIA-SEQUENCE:7\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
        '#EXTINF:4,\n'
        'seg1.ts\n'
        '#EXT-X-KEY:METHOD=NONE\n'
        '#EXTINF:4,\n'
        'seg2.png\n'
        '#EXT-X-ENDLIST\n';

    /// [installHls] 那条流的指纹（与下载器按同一个函数算）。
    String installedFingerprint({String mediaPath = '/hls/media.m3u8'}) {
      final Uri uri = Uri.parse(server.url(mediaPath));
      return hlsStreamFingerprint(uri, parseHlsMediaPlaylist(mediaText, uri));
    }

    /// master → media → 两个分片：第一片 AES-128（IV = 媒体序号），第二片 PNG 伪装。
    Uint8List installHls({String mediaPath = '/hls/media.m3u8'}) {
      final Uint8List key = Uint8List.fromList(
        List<int>.generate(16, (int i) => 0xA0 + i),
      );
      final Uint8List ts1 = _tsPackets(4, seed: 3);
      final Uint8List ts2 = _tsPackets(5, seed: 5);
      server.routes['/hls/master.m3u8'] = _text(
        '#EXTM3U\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=400000\n'
        'low.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=2400000\n'
        'media.m3u8\n',
      );
      server.routes[mediaPath] = _text(mediaText);
      final String dir = p.url.dirname(mediaPath);
      server.routes['$dir/key.bin'] = _bytes(key);
      server.routes['$dir/seg1.ts'] = _bytes(
        _encrypt(ts1, key, hlsSequenceIv(7)),
      );
      server.routes['$dir/seg2.png'] = _bytes(_pngDisguised(ts2));
      return Uint8List.fromList(<int>[...ts1, ...ts2]);
    }

    test('HLS master picks the highest variant; failed remux keeps the '
        'decrypted, unwrapped TS at dest', () async {
      final Uint8List expected = installHls();
      final File dest = File(p.join(tmp.path, 'ep1.mp4'));
      final List<double> progress = <double>[];
      final _FakeFfmpeg ffmpeg = _FakeFfmpeg.failing();
      await downloader(ffmpeg).download(
        url: server.url('/hls/master.m3u8'),
        headers: <String, String>{'Referer': 'https://site.example/'},
        dest: dest,
        onProgress: progress.add,
      );
      expect(await dest.readAsBytes(), expected);
      expect(await File('${dest.path}.hls.part').exists(), isFalse);
      expect(await File('${dest.path}.hls.progress').exists(), isFalse);
      expect(await File('${dest.path}.remux.mp4').exists(), isFalse);
      final List<String> paths = <String>[
        for (final _Req r in server.requests) r.path,
      ];
      expect(paths.take(2), <String>['/hls/master.m3u8', '/hls/media.m3u8']);
      // 分片同时在途（video-33），到达服务器的先后不定；钥匙只取一次。
      expect(
        paths.skip(2),
        unorderedEquals(<String>[
          '/hls/seg1.ts',
          '/hls/key.bin',
          '/hls/seg2.png',
        ]),
      );
      expect(
        server.requests.every((_Req r) => r.referer == 'https://site.example/'),
        isTrue,
      );
      // 起跑先报一次本轮的起点（e_LVlqyUd-：盖掉直链尝试留下的 100%）。
      expect(progress, <double>[0.0, 0.5, 1.0]);
      // TS → mp4：-c copy + ADTS 转换；只映射音视频（TS 里的 ID3 / SCTE-35 数据流
      // mp4 装不下，-map 0 会让整次转封装失败）。
      final List<String> args = ffmpeg.calls.single;
      expect(args, containsAllInOrder(<String>['-c', 'copy']));
      expect(
        args,
        containsAllInOrder(<String>['-map', '0:v?', '-map', '0:a?']),
      );
      expect(args, isNot(contains('0')));
      expect(args, contains('aac_adtstoasc'));
      expect(args[args.indexOf('-i') + 1], '${dest.path}.hls.part');
      expect(args.last, '${dest.path}.remux.mp4');
      // 转封装失败不当下载失败，但要进错误日志（用户拿到的是 TS 不是 mp4）。
      expect(
        ErrorLogService.instance.entries.map((ErrorLogEntry e) => e.source),
        contains('AnimeEpisodeDownloader.remux'),
      );
    });

    test('successful remux replaces dest with the remuxed file', () async {
      installHls();
      final File dest = File(p.join(tmp.path, 'ep1.mp4'));
      await downloader(_FakeFfmpeg.succeeding(utf8.encode('REMUXED'))).download(
        url: server.url('/hls/master.m3u8'),
        headers: const <String, String>{},
        dest: dest,
      );
      expect(await dest.readAsString(), 'REMUXED');
      expect(await File('${dest.path}.hls.part').exists(), isFalse);
      expect(await File('${dest.path}.hls.progress').exists(), isFalse);
      expect(await File('${dest.path}.remux.mp4').exists(), isFalse);
    });

    test('a playlist behind an extension-less url is sniffed and '
        'downloaded as HLS', () async {
      final Uint8List expected = installHls(mediaPath: '/hls/stream');
      final File dest = File(p.join(tmp.path, 'ep1.mp4'));
      await downloader(_FakeFfmpeg.failing()).download(
        url: server.url('/hls/stream'),
        headers: const <String, String>{},
        dest: dest,
      );
      expect(await dest.readAsBytes(), expected);
      final List<String> paths = <String>[
        for (final _Req r in server.requests) r.path,
      ];
      expect(paths.take(2), <String>[
        '/hls/stream', // 直链尝试：拿到的是播放列表文本
        '/hls/stream', // 改走分片下载
      ]);
      // 分片同时在途（video-33），到达服务器的先后不定。
      expect(
        paths.skip(2),
        unorderedEquals(<String>[
          '/hls/seg1.ts',
          '/hls/key.bin',
          '/hls/seg2.png',
        ]),
      );
    });

    test('e_LVlqyUd-: a sniffed playlist switches the byte report to the '
        'segment stream instead of freezing at the playlist size', () async {
      final Uint8List expected = installHls(mediaPath: '/hls/stream');
      // 现场：hoster 给播放列表带了 Content-Length，直链尝试据此报出「已收 / 总」。
      server.routes['/hls/stream'] = _bytes(
        Uint8List.fromList(utf8.encode(mediaText)),
      );
      final File dest = File(p.join(tmp.path, 'ep1.mp4'));
      final List<(int, int?)> reports = <(int, int?)>[];
      final InterconnectDownloadManager manager = InterconnectDownloadManager();
      addTearDown(manager.dispose);
      await manager.startVideoDownload(
        id: 'ep1',
        title: 'Episode 1',
        dest: dest,
        run:
            (
              File target, {
              void Function(double progress)? onProgress,
              void Function(int received, int? total)? onBytes,
              Future<void>? cancelSignal,
            }) => downloader(_FakeFfmpeg.failing()).download(
              url: server.url('/hls/stream'),
              headers: const <String, String>{},
              dest: target,
              onProgress: onProgress,
              onBytes: (int received, int? total) {
                reports.add((received, total));
                onBytes?.call(received, total);
              },
              cancelSignal: cancelSignal,
            ),
      );
      expect(await dest.readAsBytes(), expected);
      // 直链尝试先报了播放列表文本的「已收 / 总」……
      expect(reports.first.$2, mediaText.length);
      // ……改走分片后按已写分片字节报，总量未知。
      expect(reports.last, (expected.length, null));
      final InterconnectDownloadTask task = manager.taskFor('ep1')!;
      expect(task.status, InterconnectDownloadStatus.completed);
      expect(task.receivedBytes, expected.length);
      expect(task.totalBytes, isNull);
    });

    test(
      'resumes from .hls.progress: only the missing segment is fetched',
      () async {
        final Uint8List expected = installHls();
        final File dest = File(p.join(tmp.path, 'ep1.mp4'));
        final Uint8List first = Uint8List.sublistView(expected, 0, 188 * 4);
        // 上次写完第一片后又写了半片垃圾就被杀：part 比记录长，要截回。
        await File(
          '${dest.path}.hls.part',
        ).writeAsBytes(<int>[...first, ...List<int>.filled(100, 0xEE)]);
        await File('${dest.path}.hls.progress').writeAsString(
          HlsDownloadProgress(
            stream: installedFingerprint(),
            segments: 1,
            bytes: first.length,
          ).encode(),
        );
        final List<double> progress = <double>[];
        await downloader(_FakeFfmpeg.failing()).download(
          url: server.url('/hls/master.m3u8'),
          headers: const <String, String>{},
          dest: dest,
          onProgress: progress.add,
        );
        expect(await dest.readAsBytes(), expected);
        expect(server.requests.map((_Req r) => r.path), <String>[
          '/hls/master.m3u8',
          '/hls/media.m3u8',
          '/hls/seg2.png',
        ]);
        // 起跑报续传起点（已有 1/2 片），再报补完。
        expect(progress, <double>[0.5, 1.0]);
      },
    );

    test(
      'a progress record without its part file restarts from zero',
      () async {
        final Uint8List expected = installHls();
        final File dest = File(p.join(tmp.path, 'ep1.mp4'));
        await File('${dest.path}.hls.progress').writeAsString('1,752');
        await downloader(_FakeFfmpeg.failing()).download(
          url: server.url('/hls/master.m3u8'),
          headers: const <String, String>{},
          dest: dest,
        );
        expect(await dest.readAsBytes(), expected);
        expect(
          server.requests.map((_Req r) => r.path),
          contains('/hls/seg1.ts'),
        );
      },
    );

    test('cancel mid-way throws RemoteDownloadCancelled and keeps the '
        'resume record', () async {
      installHls();
      final Completer<void> release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      server.routes['/hls/seg2.png'] = (HttpRequest request) async {
        await release.future;
        await request.response.close();
      };
      final File dest = File(p.join(tmp.path, 'ep1.mp4'));
      final Completer<void> cancel = Completer<void>();
      // 第一片写完（断点已落）、第二片还挂着时取消。
      final Future<void> run = downloader(_FakeFfmpeg.failing()).download(
        url: server.url('/hls/master.m3u8'),
        headers: const <String, String>{},
        dest: dest,
        onProgress: (double progress) {
          if (progress >= 0.5 && !cancel.isCompleted) cancel.complete();
        },
        cancelSignal: cancel.future,
      );
      await expectLater(run, throwsA(isA<RemoteDownloadCancelled>()));
      expect(await dest.exists(), isFalse);
      final HlsDownloadProgress record = HlsDownloadProgress.tryParse(
        await File('${dest.path}.hls.progress').readAsString(),
      )!;
      expect(record.stream, installedFingerprint());
      expect(record.segments, 1);
      expect(record.bytes, 188 * 4);
      expect(await File('${dest.path}.hls.part').length(), 188 * 4);
    });

    /// 下到第二片时暂停：留下「第一片已写完」的 part 与断点记录。
    Future<File> cancelAtSecondSegment() async {
      final Completer<void> release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final _Handler seg2 = server.routes['/hls/seg2.png']!;
      server.routes['/hls/seg2.png'] = (HttpRequest request) async {
        await release.future;
        await request.response.close();
      };
      final File dest = File(p.join(tmp.path, 'ep1.mp4'));
      final Completer<void> cancel = Completer<void>();
      final Future<void> run = downloader(_FakeFfmpeg.failing()).download(
        url: server.url('/hls/master.m3u8'),
        headers: const <String, String>{},
        dest: dest,
        onProgress: (double progress) {
          if (progress >= 0.5 && !cancel.isCompleted) cancel.complete();
        },
        cancelSignal: cancel.future,
      );
      await expectLater(run, throwsA(isA<RemoteDownloadCancelled>()));
      server.routes['/hls/seg2.png'] = seg2;
      server.requests.clear();
      return dest;
    }

    test('resuming the same stream after a pause fetches only the missing '
        'segment', () async {
      final Uint8List expected = installHls();
      final File dest = await cancelAtSecondSegment();
      await downloader(_FakeFfmpeg.failing()).download(
        url: server.url('/hls/master.m3u8'),
        headers: const <String, String>{},
        dest: dest,
      );
      expect(await dest.readAsBytes(), expected);
      expect(server.requests.map((_Req r) => r.path), <String>[
        '/hls/master.m3u8',
        '/hls/media.m3u8',
        '/hls/seg2.png',
      ]);
    });

    test('the extension handing out another stream after a pause restarts '
        'from zero instead of splicing two streams', () async {
      installHls();
      final File dest = await cancelAtSecondSegment();
      // 这次取流拿到的是另一条线路：master 指向另一个媒体播放列表、另一组分片。
      final Uint8List other1 = _tsPackets(3, seed: 11);
      final Uint8List other2 = _tsPackets(2, seed: 13);
      server.routes['/hls/master.m3u8'] = _text(
        '#EXTM3U\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=2400000\n'
        'alt/media.m3u8\n',
      );
      server.routes['/hls/alt/media.m3u8'] = _text(
        '#EXTM3U\n#EXTINF:4,\na.ts\n#EXTINF:4,\nb.ts\n#EXT-X-ENDLIST\n',
      );
      server.routes['/hls/alt/a.ts'] = _bytes(other1);
      server.routes['/hls/alt/b.ts'] = _bytes(other2);
      await downloader(_FakeFfmpeg.failing()).download(
        url: server.url('/hls/master.m3u8'),
        headers: const <String, String>{},
        dest: dest,
      );
      // 从 0 下：旧流的第一片一个字节都不留。
      expect(await dest.readAsBytes(), <int>[...other1, ...other2]);
      final List<String> paths = <String>[
        for (final _Req r in server.requests) r.path,
      ];
      expect(paths.take(2), <String>[
        '/hls/master.m3u8',
        '/hls/alt/media.m3u8',
      ]);
      expect(
        paths.skip(2),
        unorderedEquals(<String>['/hls/alt/a.ts', '/hls/alt/b.ts']),
      );
      expect(await File('${dest.path}.hls.progress').exists(), isFalse);
    });

    test('a progress record of another stream, or a legacy one without a '
        'fingerprint, restarts from zero', () async {
      final Uint8List expected = installHls();
      final File dest = File(p.join(tmp.path, 'ep1.mp4'));
      final Uint8List first = Uint8List.sublistView(expected, 0, 188 * 4);
      for (final String record in <String>[
        HlsDownloadProgress(
          stream: installedFingerprint(mediaPath: '/hls/other.m3u8'),
          segments: 1,
          bytes: first.length,
        ).encode(),
        '1,${first.length}',
      ]) {
        // part 里是「别的流」的字节：续上去就是坏片。
        await File(
          '${dest.path}.hls.part',
        ).writeAsBytes(List<int>.filled(first.length, 0x47));
        await File('${dest.path}.hls.progress').writeAsString(record);
        if (await dest.exists()) await dest.delete();
        server.requests.clear();
        await downloader(_FakeFfmpeg.failing()).download(
          url: server.url('/hls/master.m3u8'),
          headers: const <String, String>{},
          dest: dest,
        );
        expect(await dest.readAsBytes(), expected, reason: record);
        expect(
          server.requests.map((_Req r) => r.path),
          contains('/hls/seg1.ts'),
          reason: record,
        );
      }
    });

    test('a stalled segment fails with TimeoutException and keeps the '
        'resume record', () async {
      installHls();
      final Completer<void> release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      server.routes['/hls/seg2.png'] = (HttpRequest request) async {
        await release.future;
        await request.response.close();
      };
      final File dest = File(p.join(tmp.path, 'ep1.mp4'));
      await expectLater(
        downloader(
          _FakeFfmpeg.failing(),
          stallTimeout: const Duration(milliseconds: 300),
        ).download(
          url: server.url('/hls/master.m3u8'),
          headers: const <String, String>{},
          dest: dest,
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(
        HlsDownloadProgress.tryParse(
          await File('${dest.path}.hls.progress').readAsString(),
        )!.segments,
        1,
      );
    });

    group('direct resume', () {
      final Uint8List body = Uint8List.fromList(
        List<int>.generate(300000, (int i) => (i * 7) & 0xff),
      );
      const int half = 150000;

      /// 第一趟：服务器发完前一半就不动了，客户端收到一半时暂停。
      Future<File> pauseHalfway({String? etag = '"v1"'}) async {
        final Completer<void> release = Completer<void>();
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        server.routes['/video.mp4'] = (HttpRequest request) async {
          if (etag != null) {
            request.response.headers.set(HttpHeaders.etagHeader, etag);
          }
          request.response.contentLength = body.length;
          request.response.add(Uint8List.sublistView(body, 0, half));
          await request.response.flush();
          await release.future;
          await request.response.close();
        };
        final File dest = File(p.join(tmp.path, 'ep1.mp4'));
        final Completer<void> cancel = Completer<void>();
        await expectLater(
          downloader(_FakeFfmpeg.failing()).download(
            url: server.url('/video.mp4'),
            headers: const <String, String>{},
            dest: dest,
            onBytes: (int received, int? total) {
              if (received >= half && !cancel.isCompleted) cancel.complete();
            },
            cancelSignal: cancel.future,
          ),
          throwsA(isA<RemoteDownloadCancelled>()),
        );
        expect(await File('${dest.path}.part').length(), half);
        server.requests.clear();
        return dest;
      }

      test('the same ETag continues from the part with If-Range', () async {
        final File dest = await pauseHalfway();
        expect(
          await File('${dest.path}$kAnimeDirectValidatorSuffix').exists(),
          isTrue,
        );
        server.routes['/video.mp4'] = _rangeFile(body, etag: '"v1"');
        await downloader(_FakeFfmpeg.failing()).download(
          url: server.url('/video.mp4'),
          headers: const <String, String>{},
          dest: dest,
        );
        expect(await dest.readAsBytes(), body);
        final _Req request = server.requests.single;
        expect(request.range, 'bytes=$half-');
        expect(request.ifRange, '"v1"');
        expect(await File('${dest.path}.part').exists(), isFalse);
        expect(
          await File('${dest.path}$kAnimeDirectValidatorSuffix').exists(),
          isFalse,
        );
      });

      test('a changed ETag makes the server answer 200 and the download '
          'restarts from zero', () async {
        final File dest = await pauseHalfway();
        final Uint8List changed = Uint8List.fromList(
          List<int>.generate(260000, (int i) => (i * 3 + 1) & 0xff),
        );
        server.routes['/video.mp4'] = _rangeFile(changed, etag: '"v2"');
        await downloader(_FakeFfmpeg.failing()).download(
          url: server.url('/video.mp4'),
          headers: const <String, String>{},
          dest: dest,
        );
        expect(await dest.readAsBytes(), changed);
        expect(server.requests.single.ifRange, '"v1"');
      });

      test('a server ignoring If-Range whose file length changed is caught '
          'by the validator and restarted from zero', () async {
        final File dest = await pauseHalfway();
        final Uint8List changed = Uint8List.fromList(
          List<int>.generate(280000, (int i) => (i * 5 + 2) & 0xff),
        );
        // 不发 ETag、无视 If-Range，照回 206：只剩总长能看出换了文件。
        server.routes['/video.mp4'] = _rangeFile(changed, honorIfRange: false);
        await downloader(_FakeFfmpeg.failing()).download(
          url: server.url('/video.mp4'),
          headers: const <String, String>{},
          dest: dest,
        );
        expect(await dest.readAsBytes(), changed);
        // 第一次带 Range 拿到 206 被作废，第二次不带 Range 从 0 下。
        expect(server.requests.map((_Req r) => r.range), <String?>[
          'bytes=$half-',
          null,
        ]);
      });

      // BUG-5117 / HBK-AUDIT-033：等长替换、没有强验证器时不得续传拼片。
      test('without ETag / Last-Modified an equal-length replacement is not '
          'resumed and is downloaded from zero', () async {
        final File dest = await pauseHalfway(etag: null);
        final Uint8List replaced = Uint8List.fromList(
          List<int>.generate(body.length, (int i) => (i * 5 + 2) & 0xff),
        );
        server.routes['/video.mp4'] = _rangeFile(replaced, honorIfRange: false);
        await downloader(_FakeFfmpeg.failing()).download(
          url: server.url('/video.mp4'),
          headers: const <String, String>{},
          dest: dest,
        );
        expect(server.requests.map((_Req r) => r.range), <String?>[null]);
        expect(await dest.readAsBytes(), replaced);
      });

      test('a 206 that drops the If-Range ETag and only keeps the same total '
          'is abandoned and restarted from zero', () async {
        final File dest = await pauseHalfway();
        final Uint8List replaced = Uint8List.fromList(
          List<int>.generate(body.length, (int i) => (i * 5 + 2) & 0xff),
        );
        // 等长替换、无视 If-Range、206 不带 ETag：只剩相同总长，不构成证据。
        server.routes['/video.mp4'] = _rangeFile(replaced, honorIfRange: false);
        await downloader(_FakeFfmpeg.failing()).download(
          url: server.url('/video.mp4'),
          headers: const <String, String>{},
          dest: dest,
        );
        expect(server.requests.map((_Req r) => r.range), <String?>[
          'bytes=$half-',
          null,
        ]);
        expect(server.requests.first.ifRange, '"v1"');
        expect(await dest.readAsBytes(), replaced);
      });

      test('a part without a validator sidecar is not resumed', () async {
        final File dest = File(p.join(tmp.path, 'ep1.mp4'));
        await File(
          '${dest.path}.part',
        ).writeAsBytes(List<int>.filled(half, 0xEE));
        server.routes['/video.mp4'] = _rangeFile(body, etag: '"v1"');
        await downloader(_FakeFfmpeg.failing()).download(
          url: server.url('/video.mp4'),
          headers: const <String, String>{},
          dest: dest,
        );
        expect(await dest.readAsBytes(), body);
        expect(server.requests.single.range, isNull);
      });

      test('a stalled body fails with TimeoutException and keeps the part '
          'and its validator for a resume', () async {
        final Completer<void> release = Completer<void>();
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        server.routes['/video.mp4'] = (HttpRequest request) async {
          request.response.headers.set(HttpHeaders.etagHeader, '"v1"');
          request.response.contentLength = body.length;
          request.response.add(Uint8List.sublistView(body, 0, half));
          await request.response.flush();
          await release.future;
          await request.response.close();
        };
        final File dest = File(p.join(tmp.path, 'ep1.mp4'));
        await expectLater(
          downloader(
            _FakeFfmpeg.failing(),
            stallTimeout: const Duration(milliseconds: 300),
          ).download(
            url: server.url('/video.mp4'),
            headers: const <String, String>{},
            dest: dest,
          ),
          throwsA(isA<TimeoutException>()),
        );
        expect(await File('${dest.path}.part').length(), half);
        final DirectStreamValidator validator = DirectStreamValidator.tryParse(
          await File('${dest.path}$kAnimeDirectValidatorSuffix').readAsString(),
        )!;
        expect(validator.etag, '"v1"');
        expect(validator.totalBytes, body.length);
      });
    });

    test('discarding a failed episode download in the download center '
        'removes every leftover next to its destination', () async {
      final File dest = File(p.join(tmp.path, 'ep1.mp4'));
      final List<File> leftovers = animeEpisodeDownloadLeftovers(
        dest,
        audioComponents: 2,
      );
      expect(
        leftovers.map((File f) => p.basename(f.path)),
        containsAll(<String>[
          'ep1.mp4.part',
          'ep1.mp4$kAnimeDirectValidatorSuffix',
          'ep1.mp4.hls.part',
          'ep1.mp4.hls.progress',
          'ep1.mp4.remux.mp4',
          'ep1.mp4.mux.mkv',
          'ep1.mp4.video',
          'ep1.mp4.video.done',
          'ep1.mp4.video.part',
          'ep1.mp4.video.hls.progress',
          'ep1.mp4.audio0',
          'ep1.mp4.audio1$kAnimeDirectValidatorSuffix',
          'ep1.mp4.audio1.remux.mp4',
        ]),
      );
      for (final File f in leftovers) {
        expect(
          isAnimeEpisodeDownloadLeftoverName('ep1.mp4', p.basename(f.path)),
          isTrue,
          reason: f.path,
        );
      }
      expect(isAnimeEpisodeDownloadLeftoverName('ep1.mp4', 'ep1.mp4'), isFalse);
      expect(
        isAnimeEpisodeDownloadLeftoverName('ep1.mp4', 'ep1.mp40.part'),
        isFalse,
      );
      final InterconnectDownloadManager manager = InterconnectDownloadManager();
      addTearDown(manager.dispose);
      await expectLater(
        manager.startVideoDownload(
          id: 'anime-source:x:1:/ep/1',
          title: 'Episode 1',
          dest: dest,
          run:
              (
                File target, {
                void Function(double progress)? onProgress,
                void Function(int received, int? total)? onBytes,
                Future<void>? cancelSignal,
              }) async {
                for (final File f in leftovers) {
                  await f.writeAsBytes(<int>[1]);
                }
                throw const HttpException('HTTP 403');
              },
        ),
        throwsA(isA<HttpException>()),
      );
      expect(await manager.discard('anime-source:x:1:/ep/1'), isTrue);
      for (final File f in leftovers) {
        expect(await f.exists(), isFalse, reason: f.path);
      }
    });

    test('video-33: segments are fetched kAnimeHlsSegmentsInFlight at a time '
        'and still written in playlist order', () async {
      const int count = 6;
      final List<Uint8List> parts = <Uint8List>[
        for (int i = 0; i < count; i++) _tsPackets(2 + i, seed: 3 + 2 * i),
      ];
      server.routes['/hls/media.m3u8'] = _text(
        '#EXTM3U\n#EXT-X-TARGETDURATION:4\n'
        '${<String>[for (int i = 0; i < count; i++) '#EXTINF:4,\ns$i.ts\n'].join()}'
        '#EXT-X-ENDLIST\n',
      );
      int inFlight = 0;
      int peak = 0;
      int servedOthers = 0;
      final Completer<void> windowFull = Completer<void>();
      final Completer<void> othersServed = Completer<void>();
      for (int i = 0; i < count; i++) {
        server.routes['/hls/s$i.ts'] = (HttpRequest request) async {
          inFlight++;
          if (inFlight > peak) peak = inFlight;
          if (inFlight >= kAnimeHlsSegmentsInFlight &&
              !windowFull.isCompleted) {
            windowFull.complete();
          }
          // 串行实现下窗口永远凑不满：等满上限后照常回，测试靠 peak 判红。
          await windowFull.future.timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          );
          // 队头那片最后才回：后面的片先到也不能先写盘。
          if (i == 0) {
            await othersServed.future.timeout(
              const Duration(seconds: 2),
              onTimeout: () {},
            );
          }
          inFlight--;
          request.response.add(parts[i]);
          await request.response.close();
          if (i != 0 &&
              ++servedOthers >= kAnimeHlsSegmentsInFlight - 1 &&
              !othersServed.isCompleted) {
            othersServed.complete();
          }
        };
      }
      final File dest = File(p.join(tmp.path, 'ep1.mp4'));
      final List<double> progress = <double>[];
      await downloader(_FakeFfmpeg.failing()).download(
        url: server.url('/hls/media.m3u8'),
        headers: const <String, String>{},
        dest: dest,
        onProgress: progress.add,
      );
      expect(peak, kAnimeHlsSegmentsInFlight);
      expect(await dest.readAsBytes(), <int>[
        for (final Uint8List part in parts) ...part,
      ]);
      // 起跑先报一次本轮起点 0（e_LVlqyUd-），再按落盘顺序逐片报。
      expect(progress, <double>[for (int i = 0; i <= count; i++) i / count]);
    });

    // 拍板台 design-nmv-fyi-tail ⑥：3 片在途撞上源站限流时，以前整集失败；现在降到 1 片、
    // 照 Retry-After 等过再重试同一片，整集照常下完、按序写盘。
    test('a rate-limited segment (429) drops to one in flight, honours '
        'Retry-After and retries the same segment', () async {
      const int count = 6;
      final List<Uint8List> parts = <Uint8List>[
        for (int i = 0; i < count; i++) _tsPackets(2 + i, seed: 3 + 2 * i),
      ];
      server.routes['/hls/media.m3u8'] = _text(
        '#EXTM3U\n#EXT-X-TARGETDURATION:4\n'
        '${<String>[for (int i = 0; i < count; i++) '#EXTINF:4,\ns$i.ts\n'].join()}'
        '#EXT-X-ENDLIST\n',
      );
      int limited = 0;
      int inFlight = 0;
      int peakAfterLimit = 0;
      final List<int> served = <int>[];
      for (int i = 0; i < count; i++) {
        server.routes['/hls/s$i.ts'] = (HttpRequest request) async {
          if (i == 1 && limited < 2) {
            limited++;
            request.response
              ..statusCode = HttpStatus.tooManyRequests
              ..headers.set(HttpHeaders.retryAfterHeader, '0');
            await request.response.close();
            return;
          }
          inFlight++;
          if (limited >= 2 && i >= 2 && inFlight > peakAfterLimit) {
            peakAfterLimit = inFlight;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
          inFlight--;
          served.add(i);
          request.response.add(parts[i]);
          await request.response.close();
        };
      }
      final File dest = File(p.join(tmp.path, 'ep1.mp4'));
      await downloader(_FakeFfmpeg.failing()).download(
        url: server.url('/hls/media.m3u8'),
        headers: const <String, String>{},
        dest: dest,
      );
      expect(limited, 2);
      expect(await dest.readAsBytes(), <int>[
        for (final Uint8List part in parts) ...part,
      ]);
      expect(
        served.where((int i) => i == 1),
        hasLength(1),
        reason: 'the limited segment is fetched again until it succeeds',
      );
      expect(
        peakAfterLimit,
        lessThanOrEqualTo(kAnimeHlsSegmentsInFlight - 1),
        reason: 'after a 429 the window shrinks instead of firing 3 again',
      );
    });

    test('a segment that stays rate-limited fails as AnimeHlsRateLimited '
        'after the retry budget and keeps the progress record', () async {
      installHls();
      int hits = 0;
      server.routes['/hls/seg2.png'] = (HttpRequest request) async {
        hits++;
        request.response
          ..statusCode = HttpStatus.tooManyRequests
          ..headers.set(HttpHeaders.retryAfterHeader, '0');
        await request.response.close();
      };
      final File dest = File(p.join(tmp.path, 'ep1.mp4'));
      await expectLater(
        downloader(_FakeFfmpeg.failing()).download(
          url: server.url('/hls/master.m3u8'),
          headers: const <String, String>{},
          dest: dest,
        ),
        throwsA(isA<AnimeHlsRateLimited>()),
      );
      expect(hits, kAnimeHlsRateLimitRetries + 1);
      expect(await dest.exists(), isFalse);
      expect(await File('${dest.path}.hls.progress').exists(), isTrue);
    });

    test('parseRetryAfter reads seconds and HTTP dates', () {
      final DateTime now = DateTime.utc(2026, 11, 21, 12);
      expect(parseRetryAfter('7', now: now), const Duration(seconds: 7));
      expect(
        parseRetryAfter('Sat, 21 Nov 2026 12:00:30 GMT', now: now),
        const Duration(seconds: 30),
      );
      expect(
        parseRetryAfter('Sat, 21 Nov 2026 11:00:00 GMT', now: now),
        Duration.zero,
      );
      expect(parseRetryAfter(null), isNull);
      expect(parseRetryAfter('soon'), isNull);
    });

    test('HTTP errors on a segment surface as failures, not cancels', () async {
      installHls();
      server.routes['/hls/seg2.png'] = (HttpRequest request) async {
        request.response.statusCode = 403;
        await request.response.close();
      };
      final File dest = File(p.join(tmp.path, 'ep1.mp4'));
      await expectLater(
        downloader(_FakeFfmpeg.failing()).download(
          url: server.url('/hls/master.m3u8'),
          headers: const <String, String>{},
          dest: dest,
        ),
        throwsA(isA<HttpException>()),
      );
      expect(await dest.exists(), isFalse);
    });
  });
}

/// AES-CBC + PKCS7 加密（测试造密文）。
Uint8List _encrypt(Uint8List plain, Uint8List key, Uint8List iv) {
  final int pad = 16 - plain.length % 16;
  final Uint8List padded = Uint8List(plain.length + pad)
    ..setAll(0, plain)
    ..fillRange(plain.length, plain.length + pad, pad);
  return FushiComputeCrypto.instance.aesCbcEncryptNoPadding(padded, key, iv);
}

/// MPEG-TS 包：每包 0x47 起头，包内不出现假同步字节。
Uint8List _tsPackets(int count, {int seed = 1}) {
  final Uint8List out = Uint8List(kTransportStreamPacketLength * count);
  for (int packet = 0; packet < count; packet++) {
    final int base = packet * kTransportStreamPacketLength;
    out[base] = 0x47;
    for (int i = 1; i < kTransportStreamPacketLength; i++) {
      out[base + i] = (i * seed + packet) & 0xff;
      if (out[base + i] == 0x47) out[base + i] = 0x48;
    }
  }
  return out;
}

/// 真流形状（BUG-2609）：1×1 PNG 垫零到 252 字节，之后才是媒体。
Uint8List _pngDisguised(Uint8List media) {
  final List<int> png = <int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, //
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00,
    0x00, 0x1F, 0x15, 0xC4, 0x89, //
    0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
  ];
  final Uint8List prefix = Uint8List(252)..setRange(0, png.length, png);
  return Uint8List.fromList(<int>[...prefix, ...media]);
}

typedef _Handler = Future<void> Function(HttpRequest request);

_Handler _text(String body) => (HttpRequest request) async {
  request.response.headers.contentType = ContentType(
    'application',
    'vnd.apple.mpegurl',
  );
  request.response.write(body);
  await request.response.close();
};

_Handler _bytes(Uint8List body) => (HttpRequest request) async {
  request.response.contentLength = body.length;
  request.response.add(body);
  await request.response.close();
};

/// 支持 `Range: bytes=N-` 的静态文件。[honorIfRange] 为真时按 RFC 9110 处理
/// `If-Range`（验证器不符就回 200 全量）；为假时模拟无视 `If-Range` 的服务器。
_Handler _rangeFile(Uint8List body, {String? etag, bool honorIfRange = true}) =>
    (HttpRequest request) async {
      final HttpResponse response = request.response;
      if (etag != null) response.headers.set(HttpHeaders.etagHeader, etag);
      final String? range = request.headers.value(HttpHeaders.rangeHeader);
      final String? ifRange = request.headers.value(HttpHeaders.ifRangeHeader);
      final RegExpMatch? match = range == null
          ? null
          : RegExp(r'^bytes=(\d+)-$').firstMatch(range);
      final bool partial =
          match != null &&
          (!honorIfRange || ifRange == null || ifRange == etag);
      if (partial) {
        final int start = int.parse(match.group(1)!);
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${body.length - 1}/${body.length}',
        );
        response.contentLength = body.length - start;
        response.add(Uint8List.sublistView(body, start));
      } else {
        response.contentLength = body.length;
        response.add(body);
      }
      await response.close();
    };

class _Req {
  const _Req(this.path, this.referer, {this.range, this.ifRange});

  final String path;
  final String? referer;
  final String? range;
  final String? ifRange;
}

class _FixtureServer {
  _FixtureServer._(this._server) {
    _server.listen((HttpRequest request) async {
      requests.add(
        _Req(
          request.uri.path,
          request.headers.value(HttpHeaders.refererHeader),
          range: request.headers.value(HttpHeaders.rangeHeader),
          ifRange: request.headers.value(HttpHeaders.ifRangeHeader),
        ),
      );
      final _Handler? handler = routes[request.uri.path];
      if (handler == null) {
        request.response.statusCode = 404;
        await request.response.close();
        return;
      }
      try {
        await handler(request);
      } on Object {
        // 客户端被强制关闭时写响应会失败：测试只看客户端侧。
      }
    });
  }

  static Future<_FixtureServer> start() async =>
      _FixtureServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;
  final Map<String, _Handler> routes = <String, _Handler>{};
  final List<_Req> requests = <_Req>[];

  String url(String path) => 'http://127.0.0.1:${_server.port}$path';

  Future<void> close() => _server.close(force: true);
}

class _FakeFfmpeg implements FfmpegBackend {
  /// 查询类命令（BUG-2938 新增原语）：本假件不区分，交给 [run]。
  @override
  Future<FfmpegRunResult> runQuery(List<String> args, Duration timeout) =>
      run(args, timeout);

  _FakeFfmpeg.failing({this.videoHasAudio}) : _output = null;
  _FakeFfmpeg.succeeding(List<int> output, {this.videoHasAudio})
    : _output = output;

  final List<int>? _output;

  /// ffprobe 列画面分量音频流的结果；null = 没有 ffprobe（探测抛错）。
  final bool? videoHasAudio;
  final List<List<String>> probes = <List<String>>[];
  final List<List<String>> calls = <List<String>>[];

  @override
  Future<FfmpegRunResult> run(List<String> args, Duration timeout) async {
    calls.add(args);
    final List<int>? output = _output;
    if (output == null) {
      return const FfmpegRunResult(returnCode: 1, output: 'no muxer');
    }
    await File(args.last).writeAsBytes(output);
    return const FfmpegRunResult(returnCode: 0, output: '');
  }

  @override
  Future<FfmpegRunResult> runProbe(List<String> args, Duration timeout) async {
    probes.add(args);
    final bool? hasAudio = videoHasAudio;
    if (hasAudio == null) {
      throw const ProcessException('ffprobe', <String>[], 'not installed');
    }
    return FfmpegRunResult(returnCode: 0, output: hasAudio ? '1' : '');
  }
}
