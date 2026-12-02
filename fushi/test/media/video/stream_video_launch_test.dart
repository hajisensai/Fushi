import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/stream_video_launch.dart';
import 'package:fushi/src/media/video/url_stream_video.dart';
import 'package:fushi_engine/media/video/youtube_source_resolver.dart';
import 'package:fushi/src/media/video/youtube_stream_cache.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_core/fushi_core.dart';

VideoBookRow _row({required String videoPath, String? streamSpecJson}) =>
    VideoBookRow(
      bookUid: 'video/stream/abc',
      title: 'stream',
      videoPath: rootRegistry.toStored(videoPath),
      lastPositionMs: 0,
      currentEpisode: 0,
      delayMs: 0,
      streamSpecJson: streamSpecJson,
    );

void main() {
  group('isStreamVideoBook (TODO-1157)', () {
    test('http/https videoPath -> stream book', () {
      expect(isStreamVideoBook(_row(videoPath: 'https://x/y.m3u8')), isTrue);
      expect(isStreamVideoBook(_row(videoPath: 'http://1.2.3.4/s')), isTrue);
    });

    test('local file path -> not a stream book', () {
      expect(isStreamVideoBook(_row(videoPath: '/home/u/a.mkv')), isFalse);
      expect(isStreamVideoBook(_row(videoPath: r'D:\a\b.mp4')), isFalse);
    });
  });

  group('buildStreamVideoLaunch (direct stream, no network)', () {
    test(
      'direct stream: client carries url + spec headers + subtitle',
      () async {
        const StreamVideoSpec spec = StreamVideoSpec(
          subtitleUrl: 'https://cdn.example.com/s.srt',
          subtitleFileName: 's.srt',
          referer: 'https://example.com/',
          userAgent: 'FushiAgent/1.0',
        );
        final launch = await buildStreamVideoLaunch(
          _row(
            videoPath: 'https://cdn.example.com/live.m3u8',
            streamSpecJson: spec.toStorageJson(),
          ),
        );
        expect(launch.client.streamUrl, 'https://cdn.example.com/live.m3u8');
        expect(launch.client.subtitleUrl, 'https://cdn.example.com/s.srt');
        expect(launch.client.subtitleFileName, 's.srt');
        expect(launch.client.httpHeaderFields, <String, String>{
          'Referer': 'https://example.com/',
          'User-Agent': 'FushiAgent/1.0',
        });
        expect(launch.info.id, 'video/stream/abc');
        launch.client.close();
      },
    );

    test(
      'direct stream with null spec: bare url, no headers/subtitle',
      () async {
        final launch = await buildStreamVideoLaunch(
          _row(videoPath: 'https://cdn.example.com/live.m3u8'),
        );
        expect(launch.client.streamUrl, 'https://cdn.example.com/live.m3u8');
        expect(launch.client.subtitleUrl, isNull);
        expect(launch.client.httpHeaderFields, isEmpty);
        launch.client.close();
      },
    );

    // 来源库 WebDAV 视频：打开时按 sourceId 现解析的认证头与 spec 防盗链头合并
    // 进同一个 map（同时用于视频流与字幕下载），认证头不落行级 spec（凭据红线）。
    test('sourceHttpHeaders merge into direct-stream client headers', () async {
      const StreamVideoSpec spec = StreamVideoSpec(
        subtitleUrl: 'https://dav.example.com/lib/ep1.srt',
        subtitleFileName: 'ep1.srt',
        referer: 'https://example.com/',
      );
      final launch = await buildStreamVideoLaunch(
        _row(
          videoPath: 'https://dav.example.com/lib/ep1.mkv',
          streamSpecJson: spec.toStorageJson(),
        ),
        sourceHttpHeaders: const <String, String>{
          'Authorization': 'Basic dTpwdw==',
        },
      );
      expect(launch.client.httpHeaderFields, <String, String>{
        'Referer': 'https://example.com/',
        'Authorization': 'Basic dTpwdw==',
      });
      launch.client.close();
    });
  });

  group('buildStreamVideoLaunch YouTube resolve cache (TODO-1314)', () {
    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('yt_launch_cache_');
    });
    tearDown(() async {
      if (tmp.existsSync()) await tmp.delete(recursive: true);
    });

    // expire 参数远在未来（now + ~10h），保证 resolve 结果可缓存。
    final DateTime now = DateTime.fromMillisecondsSinceEpoch(1000 * 1000);
    final int futureExpire = now.millisecondsSinceEpoch ~/ 1000 + 36000;

    YoutubeResolvedSource fakeResolved(String tag) => YoutubeResolvedSource(
      streamUrl: 'https://g/v?itag=137&expire=$futureExpire&t=$tag',
      audioStreamUrl: 'https://g/a?itag=251&expire=$futureExpire',
      miningVideoUrl: 'https://g/m?itag=18&expire=$futureExpire',
      miningVideoHasAudio: true,
      title: '',
      httpHeaders: const <String, String>{'User-Agent': 'Mozilla/5.0'},
      cues: const <AudioCue>[],
    );

    VideoBookRow ytRow() => VideoBookRow(
      bookUid: 'video/stream/yt:dQw4w9WgXcQ',
      title: 'yt',
      videoPath: rootRegistry.toStored(
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
      ),
      lastPositionMs: 0,
      currentEpisode: 0,
      delayMs: 0,
      streamSpecJson: null,
    );

    test(
      'cache miss resolves once and stores; second open is a cache hit',
      () async {
        int resolveCalls = 0;
        final YoutubeStreamCache cache = YoutubeStreamCache(
          file: File('${tmp.path}/c.json'),
          now: () => now,
        );
        final launch1 = await buildStreamVideoLaunch(
          ytRow(),
          streamCache: cache,
          youtubeResolver: (String url) async {
            resolveCalls++;
            return fakeResolved('r$resolveCalls');
          },
          livenessCheck: (String u, Map<String, String> h) async => true,
          now: () => now,
        );
        expect(resolveCalls, 1);
        expect(launch1.client.streamUrl, contains('t=r1'));
        launch1.client.close();

        // 第二次开书：命中缓存、liveness 存活 → 不再 resolve，复用缓存 URL。
        final launch2 = await buildStreamVideoLaunch(
          ytRow(),
          streamCache: cache,
          youtubeResolver: (String url) async {
            resolveCalls++;
            return fakeResolved('r$resolveCalls');
          },
          livenessCheck: (String u, Map<String, String> h) async => true,
          now: () => now,
        );
        expect(resolveCalls, 1); // 未再解析
        expect(launch2.client.streamUrl, contains('t=r1')); // 仍是缓存的那条
        launch2.client.close();
      },
    );

    test('画质档随缓存落盘：换进程（新缓存实例）命中时画质菜单不再现取', () async {
      final YoutubeVariantSet set = YoutubeVariantSet(
        variants: <YoutubeVideoVariant>[
          YoutubeVideoVariant(
            height: 1080,
            label: '1080p',
            videoUrl: 'https://g/v?itag=137&expire=$futureExpire',
            codec: 'avc1',
          ),
          YoutubeVideoVariant(
            height: 720,
            label: '720p',
            videoUrl: 'https://g/v?itag=136&expire=$futureExpire',
            codec: 'avc1',
          ),
        ],
        audioStreamUrl: 'https://g/a?itag=251&expire=$futureExpire',
        defaultIndex: 0,
      );
      final File file = File('${tmp.path}/variants.json');
      final launch1 = await buildStreamVideoLaunch(
        ytRow(),
        streamCache: YoutubeStreamCache(file: file, now: () => now),
        youtubeResolver: (String url) async => YoutubeResolvedSource(
          streamUrl: 'https://g/v?itag=137&expire=$futureExpire',
          audioStreamUrl: 'https://g/a?itag=251&expire=$futureExpire',
          miningVideoUrl: 'https://g/m?itag=18&expire=$futureExpire',
          miningVideoHasAudio: true,
          title: '',
          httpHeaders: const <String, String>{},
          cues: const <AudioCue>[],
          variants: set,
        ),
        livenessCheck: (String u, Map<String, String> h) async => true,
        now: () => now,
      );
      launch1.client.close();

      final launch2 = await buildStreamVideoLaunch(
        ytRow(),
        streamCache: YoutubeStreamCache(file: file, now: () => now),
        youtubeResolver: (String url) async =>
            fail('cache hit must not resolve'),
        livenessCheck: (String u, Map<String, String> h) async => true,
        now: () => now,
      );
      final YoutubeVariantSet reused = await launch2.client
          .youtubeQualityVariants();
      expect(
        reused.variants.map((YoutubeVideoVariant v) => v.label).toList(),
        <String>['1080p', '720p'],
      );
      expect(reused.variants.last.videoUrl, contains('itag=136'));
      expect(reused.audioStreamUrl, set.audioStreamUrl);
      expect(reused.defaultIndex, 0);
      launch2.client.close();
    });

    test('档位直链比播放流先过期：缓存过期时间取档位里最早的 expire', () async {
      final int soonExpire = now.millisecondsSinceEpoch ~/ 1000 + 3600;
      final File file = File('${tmp.path}/early.json');
      final YoutubeStreamCache cache = YoutubeStreamCache(
        file: file,
        now: () => now,
      );
      final launch = await buildStreamVideoLaunch(
        ytRow(),
        streamCache: cache,
        youtubeResolver: (String url) async => YoutubeResolvedSource(
          streamUrl: 'https://g/v?itag=137&expire=$futureExpire',
          audioStreamUrl: 'https://g/a?itag=251&expire=$futureExpire',
          miningVideoUrl: null,
          miningVideoHasAudio: false,
          title: '',
          httpHeaders: const <String, String>{},
          cues: const <AudioCue>[],
          variants: YoutubeVariantSet(
            variants: <YoutubeVideoVariant>[
              YoutubeVideoVariant(
                height: 480,
                label: '480p',
                videoUrl: 'https://g/v?itag=135&expire=$soonExpire',
                codec: 'avc1',
              ),
            ],
            audioStreamUrl: null,
            defaultIndex: 0,
          ),
        ),
        livenessCheck: (String u, Map<String, String> h) async => true,
        now: () => now,
      );
      launch.client.close();
      final YoutubeStreamCacheEntry? entry = await cache.get('dQw4w9WgXcQ');
      expect(entry, isNotNull);
      expect(
        entry!.expiresAtMs,
        soonExpire * 1000 - const Duration(minutes: 30).inMilliseconds,
      );
    });

    test(
      'cache hit but liveness dead -> invalidate + re-resolve fresh',
      () async {
        int resolveCalls = 0;
        final YoutubeStreamCache cache = YoutubeStreamCache(
          file: File('${tmp.path}/c.json'),
          now: () => now,
        );
        // 先种一条缓存。
        await buildStreamVideoLaunch(
          ytRow(),
          streamCache: cache,
          youtubeResolver: (String url) async {
            resolveCalls++;
            return fakeResolved('r$resolveCalls');
          },
          livenessCheck: (String u, Map<String, String> h) async => true,
          now: () => now,
        );
        expect(resolveCalls, 1);

        // 再开：命中缓存但 liveness 判失效 → invalidate + 重解析拿新 URL。
        final launch = await buildStreamVideoLaunch(
          ytRow(),
          streamCache: cache,
          youtubeResolver: (String url) async {
            resolveCalls++;
            return fakeResolved('r$resolveCalls');
          },
          livenessCheck: (String u, Map<String, String> h) async => false,
          now: () => now,
        );
        expect(resolveCalls, 2); // 失效触发重解析
        expect(launch.client.streamUrl, contains('t=r2')); // 新 URL
        launch.client.close();

        // 失效后缓存被新结果覆盖（再开且 liveness 存活 → 不再解析）。
        final launch2 = await buildStreamVideoLaunch(
          ytRow(),
          streamCache: cache,
          youtubeResolver: (String url) async {
            resolveCalls++;
            return fakeResolved('r$resolveCalls');
          },
          livenessCheck: (String u, Map<String, String> h) async => true,
          now: () => now,
        );
        expect(resolveCalls, 2);
        launch2.client.close();
      },
    );

    test('画质目标变更 -> 旧缓存视为 miss 重解析；同目标再开命中', () async {
      int resolveCalls = 0;
      final YoutubeStreamCache cache = YoutubeStreamCache(
        file: File('${tmp.path}/c.json'),
        now: () => now,
      );
      Future<void> open(int? targetHeight) async {
        final launch = await buildStreamVideoLaunch(
          ytRow(),
          streamCache: cache,
          youtubeResolver: (String url) async {
            resolveCalls++;
            return fakeResolved('r$resolveCalls');
          },
          livenessCheck: (String u, Map<String, String> h) async => true,
          now: () => now,
          youtubeTargetHeight: targetHeight,
        );
        launch.client.close();
      }

      // 自动（null）解析并缓存。
      await open(null);
      expect(resolveCalls, 1);
      // 用户把画质目标改成 1440：缓存的 URL 是旧档位 → miss 重解析。
      await open(1440);
      expect(resolveCalls, 2);
      // 同目标再开：命中新缓存，不再解析。
      await open(1440);
      expect(resolveCalls, 2);
      // 改回自动：又是一次 miss（缓存条目记的是 1440）。
      await open(null);
      expect(resolveCalls, 3);
    });

    test('no parseable expire -> not cached (each open re-resolves)', () async {
      int resolveCalls = 0;
      final YoutubeStreamCache cache = YoutubeStreamCache(
        file: File('${tmp.path}/c.json'),
        now: () => now,
      );
      YoutubeResolvedSource noExpire(String tag) => YoutubeResolvedSource(
        streamUrl: 'https://g/v?itag=137&t=$tag',
        audioStreamUrl: null,
        miningVideoUrl: null,
        miningVideoHasAudio: true,
        title: '',
        httpHeaders: const <String, String>{},
        cues: const <AudioCue>[],
      );
      for (int i = 0; i < 2; i++) {
        final launch = await buildStreamVideoLaunch(
          ytRow(),
          streamCache: cache,
          youtubeResolver: (String url) async {
            resolveCalls++;
            return noExpire('r$resolveCalls');
          },
          livenessCheck: (String u, Map<String, String> h) async => true,
          now: () => now,
        );
        launch.client.close();
      }
      // 无 expire 不缓存 → 两次都重解析。
      expect(resolveCalls, 2);
    });

    test('起播解析出的画质档挂在客户端上，点开画质菜单直接用（gap-remote-10）', () async {
      const YoutubeVariantSet variants = YoutubeVariantSet(
        variants: <YoutubeVideoVariant>[
          YoutubeVideoVariant(
            height: 1080,
            label: '1080p',
            videoUrl: 'https://g/v1080',
            codec: 'avc1',
          ),
          YoutubeVideoVariant(
            height: 720,
            label: '720p',
            videoUrl: 'https://g/v720',
            codec: 'avc1',
          ),
        ],
        audioStreamUrl: 'https://g/a',
        defaultIndex: 0,
      );
      final YoutubeResolvedSource base = fakeResolved('v');
      final launch = await buildStreamVideoLaunch(
        ytRow(),
        streamCache: YoutubeStreamCache(
          file: File('${tmp.path}/c.json'),
          now: () => now,
        ),
        youtubeTargetHeight: 1080,
        youtubeResolver: (String url) async => YoutubeResolvedSource(
          streamUrl: base.streamUrl,
          audioStreamUrl: base.audioStreamUrl,
          miningVideoUrl: base.miningVideoUrl,
          miningVideoHasAudio: base.miningVideoHasAudio,
          title: base.title,
          httpHeaders: base.httpHeaders,
          cues: base.cues,
          variants: variants,
        ),
        livenessCheck: (String u, Map<String, String> h) async => true,
        now: () => now,
      );
      addTearDown(launch.client.close);
      // 同一个画质目标：拿到的就是起播那份（没有再走联网的 getManifest）。
      expect(
        await launch.client.youtubeQualityVariants(playbackTargetHeight: 1080),
        same(variants),
      );
    });
  });
}
