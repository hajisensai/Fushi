import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_engine/media/video/youtube_source_resolver.dart';
import 'package:fushi/src/mining/youtube_clip_miner.dart';

YoutubeResolvedSource _fakeSource({
  required bool muxed,
  YoutubeVariantSet? variants,
}) => YoutubeResolvedSource(
  variants: variants,
  streamUrl: 'https://v/play',
  audioStreamUrl: muxed ? null : 'https://v/audio',
  miningVideoUrl: 'https://v/mine',
  miningVideoHasAudio: muxed,
  title: 'T',
  httpHeaders: const <String, String>{},
  cues: const <AudioCue>[],
);

void main() {
  test('separate streams -> audioSource is the audio-only url', () async {
    int calls = 0;
    final YoutubeClipMiner miner = YoutubeClipMiner(
      resolve: (String url) async {
        calls++;
        return _fakeSource(muxed: false);
      },
      now: () => DateTime(2026, 1, 1),
    );
    final YoutubeClipRequest r = await miner.buildRequest(
      videoId: 'abc',
      startMs: 1000,
      endMs: 4000,
      fields: <String, String>{'sentence': 's'},
      sentence: 's',
      screenshotMaxLongEdge: 1000,
    );
    expect(r.mediaSource, 'https://v/mine');
    expect(r.audioSource, 'https://v/audio');
    expect(r.clipStartMs, 1000);
    expect(r.clipEndMs, 4000);
    expect(r.documentTitle, 'T');
    expect(calls, 1);
  });

  test(
    'BUG-2507: relay wraps mediaSource only; audioSource stays the raw url',
    () async {
      // The engine decides range materialization by host
      // (audioSourceNeedsRangeMaterialization → *.googlevideo.com). A relayed
      // 127.0.0.1 audio url would make that predicate false and silently bypass
      // the TODO-1314 materialization path.
      final List<String> relayed = <String>[];
      final YoutubeClipMiner miner = YoutubeClipMiner(
        resolve: (String url) async => YoutubeResolvedSource(
          streamUrl: 'https://rr1---sn-a.googlevideo.com/videoplayback?itag=18',
          audioStreamUrl:
              'https://rr1---sn-a.googlevideo.com/videoplayback?itag=140',
          miningVideoUrl:
              'https://rr1---sn-a.googlevideo.com/videoplayback?itag=133',
          miningVideoHasAudio: false,
          title: 'T',
          httpHeaders: const <String, String>{},
          cues: const <AudioCue>[],
        ),
        now: () => DateTime(2026, 1, 1),
        relay: (String url, Map<String, String> headers) async {
          relayed.add(url);
          return 'http://127.0.0.1:1/yt/${relayed.length}';
        },
      );
      final YoutubeClipRequest r = await miner.buildRequest(
        videoId: 'abc',
        startMs: 0,
        endMs: 2000,
        fields: <String, String>{},
        sentence: 's',
        screenshotMaxLongEdge: 1000,
      );
      expect(r.mediaSource, 'http://127.0.0.1:1/yt/1');
      expect(
        r.audioSource,
        'https://rr1---sn-a.googlevideo.com/videoplayback?itag=140',
      );
      expect(relayed, <String>[
        'https://rr1---sn-a.googlevideo.com/videoplayback?itag=133',
      ]);
    },
  );

  test(
    'muxed fallback -> audioSource null (engine takes audio from muxed)',
    () async {
      final YoutubeClipMiner miner = YoutubeClipMiner(
        resolve: (String url) async => _fakeSource(muxed: true),
        now: () => DateTime(2026, 1, 1),
      );
      final YoutubeClipRequest r = await miner.buildRequest(
        videoId: 'abc',
        startMs: 0,
        endMs: 2000,
        fields: <String, String>{},
        sentence: 's',
        screenshotMaxLongEdge: 1000,
      );
      expect(r.mediaSource, 'https://v/mine');
      expect(r.audioSource, isNull);
    },
  );

  test('same videoId within TTL resolves once (cache hit)', () async {
    int calls = 0;
    DateTime clock = DateTime(2026, 1, 1, 0, 0, 0);
    final YoutubeClipMiner miner = YoutubeClipMiner(
      resolve: (String url) async {
        calls++;
        return _fakeSource(muxed: false);
      },
      now: () => clock,
    );
    await miner.buildRequest(
      videoId: 'abc',
      startMs: 0,
      endMs: 1000,
      fields: const <String, String>{},
      sentence: 'a',
      screenshotMaxLongEdge: 1000,
    );
    clock = clock.add(const Duration(seconds: 30));
    await miner.buildRequest(
      videoId: 'abc',
      startMs: 2000,
      endMs: 3000,
      fields: const <String, String>{},
      sentence: 'b',
      screenshotMaxLongEdge: 1000,
    );
    expect(calls, 1);
  });

  test('cache expires after TTL', () async {
    int calls = 0;
    DateTime clock = DateTime(2026, 1, 1, 0, 0, 0);
    final YoutubeClipMiner miner = YoutubeClipMiner(
      resolve: (String url) async {
        calls++;
        return _fakeSource(muxed: false);
      },
      now: () => clock,
    );
    await miner.buildRequest(
      videoId: 'abc',
      startMs: 0,
      endMs: 1000,
      fields: const <String, String>{},
      sentence: 'a',
      screenshotMaxLongEdge: 1000,
    );
    clock = clock.add(const Duration(minutes: 5));
    await miner.buildRequest(
      videoId: 'abc',
      startMs: 0,
      endMs: 1000,
      fields: const <String, String>{},
      sentence: 'a',
      screenshotMaxLongEdge: 1000,
    );
    expect(calls, 2);
  });

  test(
    'failed resolve is not cached (next call retries, not stuck rejected)',
    () async {
      int calls = 0;
      final YoutubeClipMiner miner = YoutubeClipMiner(
        resolve: (String url) async {
          calls++;
          if (calls == 1) throw Exception('transient');
          return _fakeSource(muxed: false);
        },
        now: () => DateTime(2026, 1, 1),
      );
      await expectLater(
        miner.buildRequest(
          videoId: 'abc',
          startMs: 0,
          endMs: 1000,
          fields: const <String, String>{},
          sentence: 'a',
          screenshotMaxLongEdge: 1000,
        ),
        throwsA(isA<Exception>()),
      );
      // 第二次应重新解析并成功（缓存没被 rejected future 卡住）。
      final YoutubeClipRequest r = await miner.buildRequest(
        videoId: 'abc',
        startMs: 0,
        endMs: 1000,
        fields: const <String, String>{},
        sentence: 'a',
        screenshotMaxLongEdge: 1000,
      );
      expect(r.mediaSource, 'https://v/mine');
      expect(calls, 2);
    },
  );

  test(
    'concurrent requests for same videoId share one in-flight resolve',
    () async {
      int calls = 0;
      final Completer<YoutubeResolvedSource> gate =
          Completer<YoutubeResolvedSource>();
      final YoutubeClipMiner miner = YoutubeClipMiner(
        resolve: (String url) {
          calls++;
          return gate.future;
        },
        now: () => DateTime(2026, 1, 1),
      );
      final Future<YoutubeClipRequest> a = miner.buildRequest(
        videoId: 'abc',
        startMs: 0,
        endMs: 1000,
        fields: const <String, String>{},
        sentence: 'a',
        screenshotMaxLongEdge: 1000,
      );
      final Future<YoutubeClipRequest> b = miner.buildRequest(
        videoId: 'abc',
        startMs: 2000,
        endMs: 3000,
        fields: const <String, String>{},
        sentence: 'b',
        screenshotMaxLongEdge: 1000,
      );
      gate.complete(_fakeSource(muxed: false));
      await a;
      await b;
      expect(calls, 1);
    },
  );

  test('cueSentence passes through to the request', () async {
    final YoutubeClipMiner miner = YoutubeClipMiner(
      resolve: (String url) async => _fakeSource(muxed: false),
      now: () => DateTime(2026, 1, 1),
    );
    final YoutubeClipRequest r = await miner.buildRequest(
      videoId: 'abc',
      startMs: 0,
      endMs: 1000,
      fields: const <String, String>{},
      sentence: 's',
      screenshotMaxLongEdge: 1000,
      cueSentence: 'cue',
    );
    expect(r.cueSentence, 'cue');
  });

  // 反馈 V3wN-M6hXm：静帧与动图共用 ≤360p 的制卡低清流，1080p 的视频出来也是糊图。
  test('有清晰的分离流时静帧另取一条，动图 / 音频仍用低清 muxed', () async {
    final List<String> relayed = <String>[];
    final YoutubeClipMiner miner = YoutubeClipMiner(
      resolve: (String url) async => _fakeSource(
        muxed: true,
        variants: const YoutubeVariantSet(
          variants: <YoutubeVideoVariant>[
            YoutubeVideoVariant(
              height: 1080,
              width: 1920,
              label: '1080p',
              videoUrl: 'https://v/1080',
              codec: 'avc1',
            ),
            YoutubeVideoVariant(
              height: 720,
              width: 1280,
              label: '720p',
              videoUrl: 'https://v/720',
              codec: 'avc1',
            ),
          ],
          audioStreamUrl: 'https://v/audio',
          defaultIndex: 0,
        ),
      ),
      relay: (String url, Map<String, String> headers) async {
        relayed.add(url);
        return 'relay:$url';
      },
      now: () => DateTime(2026, 1, 1),
    );
    Future<YoutubeClipRequest> request(int maxLongEdge) => miner.buildRequest(
      videoId: 'abc',
      startMs: 0,
      endMs: 2000,
      fields: <String, String>{},
      sentence: 's',
      screenshotMaxLongEdge: maxLongEdge,
    );
    final YoutubeClipRequest standard = await request(1000);
    expect(standard.mediaSource, 'relay:https://v/mine');
    expect(standard.audioSource, isNull);
    // 真要抽静帧时才登记中继。
    expect(relayed, <String>['https://v/mine']);
    expect(await standard.stillSource!(), 'relay:https://v/720');
    expect(await (await request(0)).stillSource!(), 'relay:https://v/1080');
  });

  test('没有分离流：静帧没有单独的源，照旧从制卡源抽', () async {
    final YoutubeClipMiner miner = YoutubeClipMiner(
      resolve: (String url) async => _fakeSource(muxed: true),
    );
    final YoutubeClipRequest r = await miner.buildRequest(
      videoId: 'abc',
      startMs: 0,
      endMs: 2000,
      fields: <String, String>{},
      sentence: 's',
      screenshotMaxLongEdge: 1000,
    );
    expect(r.stillSource, isNull);
  });
}
