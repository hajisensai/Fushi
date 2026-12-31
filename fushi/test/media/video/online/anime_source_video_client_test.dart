import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/media/manga/mihon/mihon_bridge_runtime.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/video/anime_source_book_spec.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/online/online_source_exception.dart';
import 'package:fushi/src/media/online/host/mihon_media_kind.dart';
import 'package:fushi/src/media/video/anime_source_models.dart';
import 'package:fushi/src/media/video/anime_episode_downloader.dart';
import 'package:fushi/src/media/video/online/anime_source_video_client.dart';
import 'package:fushi/src/sync/remote_cover_fetcher.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi/src/media/video/anime_source_launch_errors.dart';

/// 视频源扩展 → 播放页契约：一集一条 `RemoteVideoInfo`、稳定 id、按集取流 +
/// 防盗链头经 [RemoteVideoStreamHeaders] 暴露、字幕同站才带头。
void main() {
  late Directory root;
  late FushiDatabase database;
  late _VideoRuntime runtime;
  late MihonManager manager;
  const MihonAnime anime = MihonAnime(
    url: '/anime/1',
    title: 'Fixture Show',
    coverUrl: 'https://site.example/cover.jpg',
  );
  const List<MihonEpisode> episodes = <MihonEpisode>[
    MihonEpisode(url: '/ep/2', name: 'Episode 2', uploadedAt: 2, number: 2),
    MihonEpisode(url: '/ep/1', name: 'Episode 1', uploadedAt: 1, number: 1),
  ];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fushi-anime-client-');
    database = FushiDatabase.forTesting(NativeDatabase.memory());
    runtime = _VideoRuntime();
    manager = MihonManager(
      database: database,
      rootDirectory: root,
      runtime: runtime,
      kind: MihonMediaKind.anime,
      ownsRuntime: false,
    );
  });

  tearDown(() async {
    manager.dispose();
    await database.close();
    if (await root.exists()) await root.delete(recursive: true);
  });

  AnimeSourceVideoClient client({
    http.Client? httpClient,
    String? preferredSubtitleLanguage,
  }) => AnimeSourceVideoClient(
    manager: manager,
    context: _context,
    anime: anime,
    episodes: sortEpisodesForPlayback(episodes),
    httpClient: httpClient ?? MockClient((_) async => http.Response('', 404)),
    subtitleLanguageResolver: () => preferredSubtitleLanguage,
  );

  test('episodes become playlist members with stable url-based ids', () {
    final AnimeSourceVideoClient c = client();
    final List<RemoteVideoInfo> videos = c.remoteVideos;
    expect(videos.map((RemoteVideoInfo v) => v.title), <String>[
      'Episode 1',
      'Episode 2',
    ]);
    expect(
      videos.first.id,
      'anime-source:eu.kanade.tachiyomi.animeextension.all.fixture:42:/ep/1',
    );
    expect(videos.first.collection?.collectionType, 'playlist');
    expect(videos.first.collection?.collectionName, 'Fixture Show');
    expect(videos.map((RemoteVideoInfo v) => v.collection!.sortIndex), <int>[
      0,
      1,
    ]);
    expect(videos.first.coverUrl, anime.coverUrl);
    expect(c, isA<RemoteVideoClient>());
    expect(c, isA<RemoteCoverFetcher>());
    expect(c.coverCacheNamespace, c.remoteLibrarySourceId);
    expect(
      c.remoteLibrarySourceId,
      'anime-source:eu.kanade.tachiyomi.animeextension.all.fixture:42',
    );
  });

  test(
    'reopen spec of an episode names its work and episode (v180 favorite)',
    () {
      final AnimeSourceVideoClient c = client();
      final String id = c.remoteVideos.last.id;
      final AnimeSourceBookSpec? spec = AnimeSourceBookSpec.tryParse(
        c.reopenSpecFor(id),
      );
      expect(c, isA<RemoteVideoReopenSpec>());
      expect(spec, isNotNull);
      expect(
        spec!.extensionPackage,
        'eu.kanade.tachiyomi.animeextension.all.fixture',
      );
      expect(spec.sourceId, '42');
      expect(spec.anime.url, anime.url);
      expect(spec.anime.title, anime.title);
      expect(spec.episode.url, '/ep/2');
      expect(c.reopenSpecFor('anime-source:other:1:/ep/9'), isNull);
    },
  );

  test(
    'stream resolution picks the preferred candidate and exposes its headers',
    () async {
      runtime.videos = <Object?>[
        <Object?, Object?>{
          'url': 'https://cdn.example/720.m3u8',
          'quality': '720p',
          'headers': <Object?, Object?>{'Referer': 'https://site.example/'},
        },
        <Object?, Object?>{
          'url': 'https://cdn.example/1080.m3u8',
          'videoUrl': 'https://cdn.example/1080.m3u8',
          'videoTitle': '1080p',
          'resolution': 1080,
          'preferred': true,
          'headers': <Object?, Object?>{'Referer': 'https://site.example/1080'},
          'subtitleTracks': <Object?>[
            <Object?, Object?>{
              'url': 'https://cdn.example/ja.vtt',
              'lang': '日本語',
            },
          ],
        },
      ];
      final AnimeSourceVideoClient c = client();
      expect(c.httpHeaderFields, isEmpty);
      final String id = c.remoteVideos.first.id;
      final RemoteVideoStreamUrls urls = await c.remoteVideoStreamUrls(id);
      expect(runtime.lastEpisodeUrl, '/ep/1');
      expect(urls.streamUrl, 'https://cdn.example/1080.m3u8');
      expect(urls.subtitleUrl, 'https://cdn.example/ja.vtt');
      expect(urls.subtitleFileName, 'episode_1.日本語.vtt');
      // HLS 不是原容器：内嵌字幕回落路不可用。
      expect(urls.streamIsOriginalContainer, isFalse);
      expect(c.httpHeaderFields, <String, String>{
        'Referer': 'https://site.example/1080',
      });
      // 再次起播同一集要重新问扩展：hoster 给的是一次性 / 短 TTL 地址，重放旧的
      // 等于「重试多少次都失败」（BUG-2617）。
      runtime.videoListCalls = 0;
      await c.remoteVideoStreamUrls(id);
      expect(runtime.videoListCalls, 1);
    },
  );

  test('a pinned candidate wins over the default policy', () async {
    runtime.videos = <Object?>[
      <Object?, Object?>{
        'url': 'https://cdn.example/1080.mp4',
        'quality': '1080p',
      },
      <Object?, Object?>{
        'url': 'https://cdn.example/480.mp4',
        'quality': '480p',
      },
    ];
    final AnimeSourceVideoClient c = client();
    final MihonEpisode first = c.episodes.first;
    final List<MihonVideo> candidates = await c.resolveVideos(first);
    c.pinVideo(first, candidates.last);
    final RemoteVideoStreamUrls urls = await c.remoteVideoStreamUrls(
      c.episodeVideoId(first),
    );
    expect(urls.streamUrl, 'https://cdn.example/480.mp4');
    expect(urls.streamIsOriginalContainer, isTrue);
  });

  test('stream variants list the current episode and switching pins a line '
      'whose headers follow', () async {
    runtime.videos = <Object?>[
      <Object?, Object?>{
        'url': 'https://a.example/1080.m3u8',
        'quality': 'A · 1080p',
        'headers': <Object?, Object?>{'Referer': 'https://a.example/'},
      },
      <Object?, Object?>{
        'url': 'https://b.example/720.mp4',
        'quality': '',
        'headers': <Object?, Object?>{'Referer': 'https://b.example/'},
      },
    ];
    final AnimeSourceVideoClient c = client();
    // 尚未取流：没有「当前集」，菜单为空、下标 -1、设下标是 no-op。
    expect(c.streamVariants, isEmpty);
    expect(c.streamVariantIndex, -1);
    c.streamVariantIndex = 1;
    final String id = c.remoteVideos.first.id;
    final RemoteVideoStreamUrls first = await c.remoteVideoStreamUrls(id);
    expect(first.streamUrl, 'https://a.example/1080.m3u8');
    // 没给画质名的候选退到主机名，仍能分辨是哪家 hoster。
    expect(
      c.streamVariants.map((RemoteVideoStreamVariant v) => v.label).toList(),
      <String>['A · 1080p', 'b.example'],
    );
    expect(c.streamVariantIndex, 0);
    c.streamVariantIndex = 1;
    // 设下标只是钉住：要等播放页重新取流才切换（当前流的头也随之换）。
    expect(c.httpHeaderFields, <String, String>{
      'Referer': 'https://a.example/',
    });
    final RemoteVideoStreamUrls switched = await c.remoteVideoStreamUrls(id);
    expect(switched.streamUrl, 'https://b.example/720.mp4');
    expect(c.streamVariantIndex, 1);
    expect(c.httpHeaderFields, <String, String>{
      'Referer': 'https://b.example/',
    });
    // 换到另一集：菜单跟着变成那一集的候选，钉住的选择只对原来那集有效。
    runtime.videos = <Object?>[
      <Object?, Object?>{'url': 'https://c.example/ep2.mp4', 'quality': 'C'},
    ];
    final RemoteVideoStreamUrls second = await c.remoteVideoStreamUrls(
      c.remoteVideos.last.id,
    );
    expect(second.streamUrl, 'https://c.example/ep2.mp4');
    expect(
      c.streamVariants.map((RemoteVideoStreamVariant v) => v.label).toList(),
      <String>['C'],
    );
    expect(c.streamVariantIndex, 0);
    // 越界下标不改变钉住的选择。回到第一集会重新问扩展（一次性地址不重放），
    // 钉住的那条按菜单标签在新一批候选里重新认出来——哪怕它这次排在别的位置。
    c.streamVariantIndex = 5;
    runtime.videos = <Object?>[
      <Object?, Object?>{
        'url': 'https://b.example/720.mp4',
        'quality': '',
        'headers': <Object?, Object?>{'Referer': 'https://b.example/'},
      },
      <Object?, Object?>{
        'url': 'https://a.example/1080.m3u8',
        'quality': 'A · 1080p',
        'headers': <Object?, Object?>{'Referer': 'https://a.example/'},
      },
    ];
    final RemoteVideoStreamUrls back = await c.remoteVideoStreamUrls(id);
    expect(back.streamUrl, 'https://b.example/720.mp4');
  });

  test(
    'switching lines reuses the menu, everything else re-resolves (BUG-2617)',
    () async {
      runtime.videos = <Object?>[
        <Object?, Object?>{'url': 'https://a.example/1.m3u8', 'quality': 'A'},
        <Object?, Object?>{'url': 'https://b.example/1.m3u8', 'quality': 'B'},
      ];
      final AnimeSourceVideoClient c = client();
      final String id = c.remoteVideos.first.id;
      await c.remoteVideoStreamUrls(id);

      // 换线路：用户刚看过这批候选，不该再等一轮扩展取流。
      runtime.videoListCalls = 0;
      c.streamVariantIndex = 1;
      final RemoteVideoStreamUrls switched = await c.remoteVideoStreamUrls(id);
      expect(runtime.videoListCalls, 0);
      expect(switched.streamUrl, 'https://b.example/1.m3u8');

      // 复用只放行一次：紧接着的重试（同一集、没再换线路）必须重新解析。
      runtime.videos = <Object?>[
        <Object?, Object?>{'url': 'https://a.example/2.m3u8', 'quality': 'A'},
        <Object?, Object?>{'url': 'https://b.example/2.m3u8', 'quality': 'B'},
      ];
      final RemoteVideoStreamUrls retried = await c.remoteVideoStreamUrls(id);
      expect(runtime.videoListCalls, 1);
      // 新地址，且仍是用户钉住的那条线路。
      expect(retried.streamUrl, 'https://b.example/2.m3u8');
    },
  );

  test('钉住的线路没了：退到不高于它的最近一档，它回来了仍认它（BUG-6968）', () async {
    Map<Object?, Object?> line(String quality) => <Object?, Object?>{
      'url': 'https://cdn.example/${Uri.encodeComponent(quality)}.mp4',
      'quality': quality,
    };
    runtime.videos = <Object?>[line('A · 1080p'), line('B · 480p')];
    final AnimeSourceVideoClient c = client();
    final String id = c.remoteVideos.first.id;
    await c.remoteVideoStreamUrls(id);
    c.streamVariantIndex = 1;
    await c.remoteVideoStreamUrls(id);

    String playing() => c.streamVariants[c.streamVariantIndex].label;
    runtime.videos = <Object?>[
      line('A · 1080p'),
      line('A · 360p'),
      line('A · 480p'),
    ];
    await c.remoteVideoStreamUrls(id);
    expect(playing(), 'A · 480p');

    // 只剩更高的：退回默认策略。
    runtime.videos = <Object?>[line('A · 1080p')];
    await c.remoteVideoStreamUrls(id);
    expect(playing(), 'A · 1080p');

    runtime.videos = <Object?>[line('A · 480p'), line('B · 480p')];
    await c.remoteVideoStreamUrls(id);
    expect(playing(), 'B · 480p');
  });

  test('episodes sharing a url still get distinct ids', () async {
    // 有的扩展把集身份放在集号上、url 全部相同（甚至为空）。
    const List<MihonEpisode> sameUrl = <MihonEpisode>[
      MihonEpisode(url: '/watch', name: 'Episode 1', uploadedAt: 1, number: 1),
      MihonEpisode(url: '/watch', name: 'Episode 2', uploadedAt: 2, number: 2),
      MihonEpisode(url: '/watch', name: 'Episode 2b', uploadedAt: 3, number: 2),
      MihonEpisode(url: '/other', name: 'Special', uploadedAt: 4, number: 3),
    ];
    final AnimeSourceVideoClient c = AnimeSourceVideoClient(
      manager: manager,
      context: _context,
      anime: anime,
      episodes: sameUrl,
      httpClient: MockClient((_) async => http.Response('', 404)),
    );
    final List<String> ids = c.remoteVideos
        .map((RemoteVideoInfo v) => v.id)
        .toList();
    expect(ids.toSet().length, 4);
    // 撞车的按集号去重，集号也撞的再追下标；没撞的（/other）保持原样。
    expect(ids[0], endsWith(':/watch#1'));
    expect(ids[1], endsWith(':/watch#2/1'));
    expect(ids[2], endsWith(':/watch#2/2'));
    expect(ids[3], endsWith(':/other'));
    // 每个 id 都解析回自己那一集（不是第一个同 url 的集）。
    for (int i = 0; i < sameUrl.length; i++) {
      expect(c.episodeForVideoId(ids[i]), same(sameUrl[i]));
      expect(c.episodeVideoId(sameUrl[i]), ids[i]);
    }
    runtime.videos = <Object?>[
      <Object?, Object?>{'url': 'https://cdn.example/x.mp4', 'quality': 'x'},
    ];
    await c.remoteVideoStreamUrls(ids[2]);
    expect(runtime.lastEpisodeUrl, '/watch');
  });

  test('empty candidate list is a typed NO_VIDEOS failure', () async {
    runtime.videos = <Object?>[];
    final AnimeSourceVideoClient c = client();
    await expectLater(
      () => c.remoteVideoStreamUrls(c.remoteVideos.first.id),
      throwsA(
        isA<MihonRuntimeException>().having(
          (MihonRuntimeException e) => e.code,
          'code',
          'NO_VIDEOS',
        ),
      ),
    );
    await expectLater(
      () => c.remoteVideoStreamUrls('anime-source:other:1:/x'),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('subtitle download: same site gets every stream header, a third-party '
      'subtitle host gets them minus credentials (kslC0cG1TS)', () async {
    final List<http.Request> requests = <http.Request>[];
    final MockClient httpClient = MockClient((http.Request request) async {
      requests.add(request);
      return http.Response('WEBVTT', 200);
    });
    const Map<Object?, Object?> streamHeaders = <Object?, Object?>{
      'Referer': 'https://site.example/',
      'User-Agent': 'ExtUA/1.0',
      'Cookie': 'session=1',
      'Authorization': 'Bearer t',
    };
    runtime.videos = <Object?>[
      <Object?, Object?>{
        'url': 'https://cdn.example/ep.m3u8',
        'quality': '1080p',
        'headers': streamHeaders,
        'subtitleTracks': <Object?>[
          <Object?, Object?>{'url': 'https://cdn.example/ja.vtt', 'lang': 'ja'},
        ],
      },
    ];
    final AnimeSourceVideoClient sameSite = client(httpClient: httpClient);
    final String id = sameSite.remoteVideos.first.id;
    await sameSite.remoteVideoStreamUrls(id);
    final File dest = File('${root.path}/ja.vtt');
    await sameSite.getRemoteVideoSubtitle(id, dest);
    expect(await dest.readAsString(), 'WEBVTT');
    expect(requests.single.headers['Referer'], 'https://site.example/');
    expect(requests.single.headers['Cookie'], 'session=1');

    requests.clear();
    runtime.videos = <Object?>[
      <Object?, Object?>{
        'url': 'https://cdn.example/ep.m3u8',
        'quality': '1080p',
        'headers': streamHeaders,
        'subtitleTracks': <Object?>[
          <Object?, Object?>{'url': 'https://subs.other/ja.vtt', 'lang': 'ja'},
        ],
      },
    ];
    final AnimeSourceVideoClient crossSite = client(httpClient: httpClient);
    await crossSite.remoteVideoStreamUrls(crossSite.remoteVideos.first.id);
    await crossSite.getRemoteVideoSubtitle(
      crossSite.remoteVideos.first.id,
      File('${root.path}/other.vtt'),
    );
    // 第三方字幕站按 Referer / UA 防盗链（mysubsplay 不带就 403）：照带；
    // 凭据类头不出站。
    final Map<String, String> sent = requests.single.headers;
    expect(sent['Referer'], 'https://site.example/');
    expect(sent['User-Agent'], 'ExtUA/1.0');
    final Iterable<String> names = sent.keys.map((String k) => k.toLowerCase());
    expect(names, isNot(contains('cookie')));
    expect(names, isNot(contains('authorization')));
  });

  group('网站字幕轨（Video.subtitleTracks）全部可选', () {
    List<Object?> multiTrackVideos() => <Object?>[
      <Object?, Object?>{
        'url': 'https://cdn.example/ep.m3u8',
        'quality': '1080p',
        'subtitleTracks': <Object?>[
          <Object?, Object?>{
            'url': 'https://cdn.example/en.vtt',
            'lang': 'English',
          },
          <Object?, Object?>{
            'url': 'https://cdn.example/es.vtt',
            'lang': 'Spanish - Latin America',
          },
          <Object?, Object?>{'url': '', 'lang': 'Broken'},
          <Object?, Object?>{
            'url': 'https://cdn.example/ja.ass',
            'lang': 'Japanese',
          },
        ],
      },
    ];

    test('每条有链接的轨都报给播放页的字幕轨菜单，并标成外挂文件', () async {
      runtime.videos = multiTrackVideos();
      final AnimeSourceVideoClient c = client();
      final RemoteVideoStreamUrls urls = await c.remoteVideoStreamUrls(
        c.remoteVideos.first.id,
      );
      final List<RemoteVideoEmbeddedSubtitleTrack> tracks =
          urls.embeddedSubtitleTracks;
      // 空链接那条在解析层就丢了；下标与 MihonVideo.subtitleTracks 一致（回传时按它取）。
      expect(
        tracks.map((RemoteVideoEmbeddedSubtitleTrack t) => t.streamIndex),
        <int>[0, 1, 2],
      );
      expect(
        tracks.map((RemoteVideoEmbeddedSubtitleTrack t) => t.language),
        <String>['English', 'Spanish - Latin America', 'Japanese'],
      );
      expect(
        tracks.map((RemoteVideoEmbeddedSubtitleTrack t) => t.codec),
        <String>['vtt', 'vtt', 'ass'],
      );
      expect(
        tracks.every((RemoteVideoEmbeddedSubtitleTrack t) => t.isExternalFile),
        isTrue,
      );
      expect(
        tracks.every((RemoteVideoEmbeddedSubtitleTrack t) => t.isText),
        isTrue,
      );
      // 不表态时默认轨保持扩展的顺序（旧行为）。
      expect(urls.subtitleUrl, 'https://cdn.example/en.vtt');
    });

    test('默认轨按首选语言挑，下载的就是报出去的那一条', () async {
      final List<Uri> fetched = <Uri>[];
      runtime.videos = multiTrackVideos();
      final AnimeSourceVideoClient c = client(
        preferredSubtitleLanguage: 'ja',
        httpClient: MockClient((http.Request request) async {
          fetched.add(request.url);
          return http.Response('WEBVTT', 200);
        }),
      );
      final String id = c.remoteVideos.first.id;
      final RemoteVideoStreamUrls urls = await c.remoteVideoStreamUrls(id);
      expect(urls.subtitleUrl, 'https://cdn.example/ja.ass');
      expect(urls.subtitleFileName, 'episode_1.Japanese.ass');
      await c.getRemoteVideoSubtitle(id, File('${root.path}/default.ass'));
      expect(fetched.single.toString(), 'https://cdn.example/ja.ass');
    });

    test('扩展把字幕落在本机（file:// 链接）→ 直接拷文件，不走 HTTP（#o3voUUPYKz）', () async {
      final File local = File('${root.path}/cache/subs751647215311001519.srt');
      await local.parent.create(recursive: true);
      await local.writeAsString('1\n00:00:01,000 --> 00:00:02,000\nこんにちは\n');
      final List<Uri> fetched = <Uri>[];
      runtime.videos = <Object?>[
        <Object?, Object?>{
          'url': 'https://cdn.example/ep.m3u8',
          'quality': '1080p',
          'subtitleTracks': <Object?>[
            <Object?, Object?>{'url': local.uri.toString(), 'lang': 'Japanese'},
          ],
        },
      ];
      final AnimeSourceVideoClient c = client(
        httpClient: MockClient((http.Request request) async {
          fetched.add(request.url);
          return http.Response('', 404);
        }),
      );
      final String id = c.remoteVideos.first.id;
      await c.remoteVideoStreamUrls(id);
      final File dest = File('${root.path}/out/episode_1.Japanese.srt');
      double? progress;
      await c.getRemoteVideoSubtitle(
        id,
        dest,
        embeddedStreamIndex: 0,
        onProgress: (double p) => progress = p,
      );
      expect(fetched, isEmpty);
      expect(await dest.readAsString(), await local.readAsString());
      expect(progress, 1.0);
    });

    test('菜单选中某条轨 → 按下标下载那一条；下标失效如实报错', () async {
      final List<Uri> fetched = <Uri>[];
      runtime.videos = multiTrackVideos();
      final AnimeSourceVideoClient c = client(
        httpClient: MockClient((http.Request request) async {
          fetched.add(request.url);
          return http.Response('WEBVTT', 200);
        }),
      );
      final String id = c.remoteVideos.first.id;
      await c.remoteVideoStreamUrls(id);
      await c.getRemoteVideoSubtitle(
        id,
        File('${root.path}/es.vtt'),
        embeddedStreamIndex: 1,
      );
      expect(fetched.single.toString(), 'https://cdn.example/es.vtt');
      for (final int stale in <int>[3, 9, -1]) {
        await expectLater(
          c.getRemoteVideoSubtitle(
            id,
            File('${root.path}/gone.vtt'),
            embeddedStreamIndex: stale,
          ),
          throwsRangeError,
        );
      }
    });
  });

  test('扩展的语言标签 → 语言码：名称 / 母语写法 / 码都认，轨名不硬猜', () {
    expect(animeSubtitleLanguageCode('English'), 'en');
    expect(animeSubtitleLanguageCode('English [CC]'), 'en');
    expect(animeSubtitleLanguageCode('Japanese'), 'ja');
    expect(animeSubtitleLanguageCode('日本語'), 'ja');
    expect(animeSubtitleLanguageCode('jpn'), 'ja');
    expect(animeSubtitleLanguageCode('pt-BR'), 'pt');
    expect(animeSubtitleLanguageCode('Portuguese (Brazil)'), 'pt');
    expect(animeSubtitleLanguageCode('Español - Latinoamérica'), 'es');
    expect(animeSubtitleLanguageCode('Signs & Songs'), isNull);
    expect(animeSubtitleLanguageCode(''), isNull);
  });

  test(
    'covers go through the extension client, positions are local-only',
    () async {
      final AnimeSourceVideoClient c = client();
      expect(await c.fetchRemoteCover('https://site.example/cover.jpg'), <int>[
        1,
        2,
      ]);
      expect(runtime.fetchedImageUrls, <String>[
        'https://site.example/cover.jpg',
      ]);
      expect(await c.remoteVideoPosition(c.remoteVideos.first.id), (
        positionMs: 0,
        updatedAtMs: 0,
      ));
      // 整片下载现在可用（浏览阶段 2b）：源这一集没有可播流时如实报 NO_VIDEOS。
      await expectLater(
        () => c.downloadRemoteVideo(
          c.remoteVideos.first.id,
          File('${root.path}/x'),
        ),
        throwsA(
          isA<MihonRuntimeException>().having(
            (MihonRuntimeException e) => e.code,
            'code',
            'NO_VIDEOS',
          ),
        ),
      );
    },
  );

  group('downloadRemoteVideo', () {
    AnimeSourceVideoClient downloadingClient(_RecordingDownloader d) =>
        AnimeSourceVideoClient(
          manager: manager,
          context: _context,
          anime: anime,
          episodes: sortEpisodesForPlayback(episodes),
          httpClient: MockClient((_) async => http.Response('', 404)),
          subtitleLanguageResolver: () => null,
          downloader: d,
        );

    test('re-resolves the stream every run and hands url + headers to the '
        'downloader', () async {
      runtime.videos = <Object?>[
        <Object?, Object?>{
          'url': 'https://cdn.example/ep1.m3u8',
          'quality': '1080p',
          'headers': <Object?, Object?>{'Referer': 'https://site.example/'},
          'subtitleTracks': <Object?>[
            <Object?, Object?>{
              'url': 'https://cdn.example/ja.vtt',
              'lang': '日本語',
            },
          ],
        },
      ];
      final _RecordingDownloader d = _RecordingDownloader();
      final AnimeSourceVideoClient c = downloadingClient(d);
      final String id = c.remoteVideos.first.id;
      final File dest = File('${root.path}/ep1.mp4');
      final Completer<void> cancel = Completer<void>();
      await c.downloadRemoteVideo(id, dest, cancelSignal: cancel.future);
      await c.downloadRemoteVideo(id, dest);
      // 签名链接短 TTL：每次（重）跑都重新问扩展（BUG-2617）。
      expect(runtime.videoListCalls, 2);
      expect(runtime.lastEpisodeUrl, '/ep/1');
      expect(d.calls.length, 2);
      expect(d.calls.first.url, 'https://cdn.example/ep1.m3u8');
      expect(d.calls.first.headers, <String, String>{
        'Referer': 'https://site.example/',
      });
      expect(d.calls.first.dest.path, dest.path);
      expect(d.calls.first.cancelSignal, same(cancel.future));
      // 下载选中的流记为当前流：默认字幕文件名跟着这一集。
      expect(await c.defaultSubtitleFileName(id), 'episode_1.日本語.vtt');
      expect(await c.defaultSubtitleFileName(c.remoteVideos[1].id), isNull);
    });

    test('两集交错下载：先下完的那集收尾仍拿得到自己的默认字幕（不被后开跑的那集覆盖）', () async {
      Object? episodeVideos(String n) => <Object?>[
        <Object?, Object?>{
          'url': 'https://cdn.example/ep$n.mp4',
          'quality': '1080p',
          'subtitleTracks': <Object?>[
            <Object?, Object?>{
              'url': 'https://cdn.example/ep$n.ja.vtt',
              'lang': '日本語',
            },
          ],
        },
      ];
      runtime.videosByEpisode['/ep/1'] = episodeVideos('1');
      runtime.videosByEpisode['/ep/2'] = episodeVideos('2');
      final List<Uri> fetched = <Uri>[];
      final AnimeSourceVideoClient c = AnimeSourceVideoClient(
        manager: manager,
        context: _context,
        anime: anime,
        episodes: sortEpisodesForPlayback(episodes),
        httpClient: MockClient((http.Request request) async {
          fetched.add(request.url);
          return http.Response('WEBVTT', 200);
        }),
        subtitleLanguageResolver: () => null,
        downloader: _RecordingDownloader(),
      );
      final String first = c.remoteVideos[0].id;
      final String second = c.remoteVideos[1].id;
      // 下载中心：第一集在跑时用户「继续」了第二集——第二集取流晚于第一集，第一集
      // 先下完、才轮到它的收尾（下默认字幕）。
      await c.downloadRemoteVideo(first, File('${root.path}/ep1.mp4'));
      await c.downloadRemoteVideo(second, File('${root.path}/ep2.mp4'));

      expect(await c.defaultSubtitleFileName(first), 'episode_1.日本語.vtt');
      await c.getRemoteVideoSubtitle(first, File('${root.path}/ep1.vtt'));
      expect(fetched.single, Uri.parse('https://cdn.example/ep1.ja.vtt'));
      expect(File('${root.path}/ep1.vtt').readAsStringSync(), 'WEBVTT');
      // 不带 id 的入口（播放用的请求头）仍跟「最近一次」那条。
      expect(c.streamVariants.single.label, '1080p');
      expect(await c.defaultSubtitleFileName(second), 'episode_2.日本語.vtt');
    });

    test('字幕站接了连接却不回数据：默认字幕下载到点抛 TimeoutException（BUG-5037）', () async {
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final List<HttpRequest> held = <HttpRequest>[];
      server.listen(held.add);
      addTearDown(() => server.close(force: true));
      runtime.videos = <Object?>[
        <Object?, Object?>{
          'url': 'https://cdn.example/ep1.mp4',
          'quality': '1080p',
          'subtitleTracks': <Object?>[
            <Object?, Object?>{
              'url': 'http://127.0.0.1:${server.port}/ja.vtt',
              'lang': '日本語',
            },
          ],
        },
      ];
      final AnimeSourceVideoClient c = AnimeSourceVideoClient(
        manager: manager,
        context: _context,
        anime: anime,
        episodes: sortEpisodesForPlayback(episodes),
        subtitleLanguageResolver: () => null,
        subtitleFetchTimeout: const Duration(milliseconds: 300),
      );
      addTearDown(c.dispose);
      final String id = c.remoteVideos.first.id;
      await c.remoteVideoStreamUrls(id);
      final File dest = File('${root.path}/stall.vtt');
      await expectLater(
        c.getRemoteVideoSubtitle(id, dest).timeout(const Duration(seconds: 10)),
        throwsA(
          isA<TimeoutException>().having(
            (TimeoutException e) => e.duration,
            'duration',
            const Duration(milliseconds: 300),
          ),
        ),
      );
      expect(dest.existsSync(), isFalse);
    });

    test('a pinned line is downloaded instead of the default', () async {
      runtime.videos = <Object?>[
        <Object?, Object?>{
          'url': 'https://cdn.example/1080.mp4',
          'quality': '1080p',
        },
        <Object?, Object?>{
          'url': 'https://cdn.example/480.mp4',
          'quality': '480p',
        },
      ];
      final _RecordingDownloader d = _RecordingDownloader();
      final AnimeSourceVideoClient c = downloadingClient(d);
      final String id = c.remoteVideos.first.id;
      await c.remoteVideoStreamUrls(id);
      c.streamVariantIndex = 1;
      await c.downloadRemoteVideo(id, File('${root.path}/ep1.mp4'));
      expect(d.calls.single.url, 'https://cdn.example/480.mp4');
    });

    test('an unknown id is rejected before asking the extension', () async {
      final _RecordingDownloader d = _RecordingDownloader();
      final AnimeSourceVideoClient c = downloadingClient(d);
      await expectLater(
        () =>
            c.downloadRemoteVideo('anime-source:nope', File('${root.path}/x')),
        throwsArgumentError,
      );
      expect(runtime.videoListCalls, 0);
      expect(d.calls, isEmpty);
    });
  });

  /// 反馈 xAeextyOV1：Torrentio 一类扩展给的候选是 `magnet:` 链接。此前它被原样当
  /// `streamUrl` 交给播放页，`mediaUriForVideoPath` 把非 http(s) 当本地路径包成
  /// file URI（`Temp\magnet:?xt=…`），libmpv 报 Invalid argument、45 秒后判超时。
  group('种子（磁链）候选走下载管线，不当 URL 用（BUG-4386）', () {
    const String magnet =
        'magnet:?xt=urn:btih:72723c6e45267b82cdd8241825425c4f7310cf32'
        '&dn=72723c6e45267b82cdd8241825425c4f7310cf32'
        '&tr=udp://tracker.opentrackr.org:1337/announce&index=0';

    test('only magnet candidates → typed torrent exception with magnet + '
        'work/episode title', () async {
      runtime.videos = <Object?>[
        <Object?, Object?>{'url': magnet, 'quality': 'Torrentio 1080p'},
      ];
      final AnimeSourceVideoClient c = client();
      final String id = c.remoteVideos.first.id;
      await expectLater(
        () => c.remoteVideoStreamUrls(id),
        throwsA(
          isA<AnimeSourceTorrentVideoException>()
              .having(
                (AnimeSourceTorrentVideoException e) => e.magnetUri,
                'magnetUri',
                magnet,
              )
              .having(
                (AnimeSourceTorrentVideoException e) => e.title,
                'title',
                'Fixture Show - Episode 1',
              ),
        ),
      );
    });

    test('mixed candidates: default picks the streamable one even when the '
        'magnet comes first or is preferred', () async {
      runtime.videos = <Object?>[
        <Object?, Object?>{
          'url': magnet,
          'quality': 'Torrentio 1080p',
          'preferred': true,
        },
        <Object?, Object?>{
          'url': 'https://cdn.example/720.mp4',
          'quality': '720p',
        },
      ];
      final AnimeSourceVideoClient c = client();
      final RemoteVideoStreamUrls urls = await c.remoteVideoStreamUrls(
        c.remoteVideos.first.id,
      );
      expect(urls.streamUrl, 'https://cdn.example/720.mp4');
      expect(c.streamVariantIndex, 1);
    });

    test('a pinned magnet line is honoured as a torrent, not played', () async {
      runtime.videos = <Object?>[
        <Object?, Object?>{
          'url': 'https://cdn.example/720.mp4',
          'quality': '720p',
        },
        <Object?, Object?>{'url': magnet, 'quality': 'Torrentio 1080p'},
      ];
      final AnimeSourceVideoClient c = client();
      final String id = c.remoteVideos.first.id;
      await c.remoteVideoStreamUrls(id);
      c.streamVariantIndex = 1;
      await expectLater(
        () => c.remoteVideoStreamUrls(id),
        throwsA(isA<AnimeSourceTorrentVideoException>()),
      );
    });

    test('whole-episode download never hands a magnet to the HTTP '
        'downloader', () async {
      runtime.videos = <Object?>[
        <Object?, Object?>{'url': magnet, 'quality': 'Torrentio'},
      ];
      final _RecordingDownloader d = _RecordingDownloader();
      final AnimeSourceVideoClient c = AnimeSourceVideoClient(
        manager: manager,
        context: _context,
        anime: anime,
        episodes: sortEpisodesForPlayback(episodes),
        httpClient: MockClient((_) async => http.Response('', 404)),
        subtitleLanguageResolver: () => null,
        downloader: d,
      );
      await expectLater(
        () => c.downloadRemoteVideo(
          c.remoteVideos.first.id,
          File('${root.path}/ep1.mp4'),
        ),
        throwsA(isA<AnimeSourceTorrentVideoException>()),
      );
      expect(d.calls, isEmpty);
    });

    test('torrent task title: work + episode, without duplicates', () {
      const MihonEpisode ep = MihonEpisode(
        url: '/e',
        name: 'Episode 3',
        uploadedAt: 0,
        number: 3,
      );
      expect(
        AnimeSourceVideoClient.torrentTaskTitle(anime, ep),
        'Fixture Show - Episode 3',
      );
      expect(
        AnimeSourceVideoClient.torrentTaskTitle(
          anime,
          const MihonEpisode(url: '/e', name: '', uploadedAt: 0, number: 1),
        ),
        'Fixture Show',
      );
      expect(
        AnimeSourceVideoClient.torrentTaskTitle(
          const MihonAnime(url: '/a', title: '', coverUrl: ''),
          ep,
        ),
        'Episode 3',
      );
    });

    test('isTorrentAnimeVideo looks at the playable url', () {
      expect(
        isTorrentAnimeVideo(const MihonVideo(url: magnet, quality: 'x')),
        isTrue,
      );
      expect(
        isTorrentAnimeVideo(
          const MihonVideo(
            url: 'https://site.example/embed',
            quality: 'x',
            videoUrl: 'https://cdn.example/a.mp4',
          ),
        ),
        isFalse,
      );
    });
  });

  group('Video.audioTracks / mpvArgs 有消费方（EXlaIL2eKQ）', () {
    List<Object?> dashVideos() => <Object?>[
      <Object?, Object?>{
        'url': 'https://cdn.example/video-only.m4s',
        'quality': '1080p',
        'headers': <Object?, Object?>{'Referer': 'https://site.example/'},
        'audioTracks': <Object?>[
          <Object?, Object?>{
            'url': 'https://cdn.example/audio.m4a',
            'lang': '日本語',
          },
          <Object?, Object?>{'url': '', 'lang': 'Broken'},
        ],
        'mpvArgs': <Object?>[
          <Object?, Object?>{
            'key': 'http-header-fields',
            'value': 'Origin: https://site.example,Accept: a/b, c/d',
          },
          <Object?, Object?>{'key': 'user-agent', 'value': 'FixtureUA/1'},
          <Object?, Object?>{
            'key': 'audio-files',
            'value': 'https://cdn.example/dub.m4a',
          },
          <Object?, Object?>{'key': 'script', 'value': '/evil.lua'},
        ],
      },
    ];

    test('audioTracks 与 mpvArgs 的 audio-files 作为可选外挂音轨交给播放页，'
        '不占用「必须选中」的 audioStreamUrl', () async {
      runtime.videos = dashVideos();
      final AnimeSourceVideoClient c = client();
      final RemoteVideoStreamUrls urls = await c.remoteVideoStreamUrls(
        c.remoteVideos.first.id,
      );
      expect(urls.audioStreamUrl, isNull);
      expect(
        urls.externalAudioTracks.map(
          (RemoteVideoExternalAudioTrack t) => t.url,
        ),
        <String>[
          'https://cdn.example/audio.m4a',
          'https://cdn.example/dub.m4a',
        ],
      );
      expect(urls.externalAudioTracks.first.label, '日本語');
    });

    test('mpvArgs 白名单里的请求头并入取流头，Video.headers 优先；白名单外忽略', () async {
      runtime.videos = dashVideos();
      final AnimeSourceVideoClient c = client();
      await c.remoteVideoStreamUrls(c.remoteVideos.first.id);
      expect(c.httpHeaderFields, <String, String>{
        'Origin': 'https://site.example',
        'Accept': 'a/b, c/d',
        'User-Agent': 'FixtureUA/1',
        'Referer': 'https://site.example/',
      });
    });

    test('下载分离流时画面与外挂音轨一起交给下载器合成，不再下成无声视频', () async {
      runtime.videos = dashVideos();
      final _AudioRecordingDownloader d = _AudioRecordingDownloader();
      final AnimeSourceVideoClient c = AnimeSourceVideoClient(
        manager: manager,
        context: _context,
        anime: anime,
        episodes: sortEpisodesForPlayback(episodes),
        httpClient: MockClient((_) async => http.Response('', 404)),
        subtitleLanguageResolver: () => null,
        downloader: d,
      );
      await c.downloadRemoteVideo(
        c.remoteVideos.first.id,
        File('${root.path}/ep.mkv'),
      );
      expect(d.plainCalls, 0);
      expect(d.muxCalls.single.url, 'https://cdn.example/video-only.m4s');
      expect(d.muxCalls.single.audioUrls, <String>[
        'https://cdn.example/audio.m4a',
        'https://cdn.example/dub.m4a',
      ]);
      expect(d.muxCalls.single.headers['User-Agent'], 'FixtureUA/1');
    });
  });

  group('字幕生成拉整集音频前现取地址（RemoteVideoSubtitleAudioRefresh）', () {
    List<Object?> round(int sig) => <Object?>[
      <Object?, Object?>{
        'url': 'https://cdn.example/video-only.m4s?sig=$sig',
        'quality': '1080p',
        'headers': <Object?, Object?>{'Referer': 'https://site.example/$sig'},
        'audioTracks': <Object?>[
          <Object?, Object?>{
            'url': 'https://cdn.example/ja.m4a?sig=$sig',
            'lang': '日本語',
          },
          <Object?, Object?>{
            'url': 'https://cdn.example/dub.m4a?sig=$sig',
            'lang': 'English',
          },
        ],
      },
    ];

    test('重新向扩展取流，挑同一位置的外挂音轨；不改播放用的当前流与请求头', () async {
      runtime.videos = round(1);
      final AnimeSourceVideoClient c = client();
      final String id = c.remoteVideos.first.id;
      await c.remoteVideoStreamUrls(id);
      final int callsAfterPlay = runtime.videoListCalls;
      expect(c, isA<RemoteVideoSubtitleAudioRefresh>());

      runtime.videos = round(2);
      final RemoteVideoSubtitleAudio dub = await c.freshSubtitleAudio(
        id,
        currentAudioUrl: 'https://cdn.example/dub.m4a?sig=1',
      );
      expect(runtime.videoListCalls, callsAfterPlay + 1, reason: '签名链接短 TTL');
      expect(dub.url, 'https://cdn.example/dub.m4a?sig=2');
      expect(dub.audioOnly, isTrue);
      expect(dub.headers['Referer'], 'https://site.example/2');
      // 播放会话不动：播放页下发给 libmpv 的头仍是起播那一轮的。
      expect(c.httpHeaderFields['Referer'], 'https://site.example/1');
      expect(c.streamVariantIndex, 0);
    });

    test('播放器放的是流自带音轨：读视频流本身（新地址）', () async {
      runtime.videos = round(1);
      final AnimeSourceVideoClient c = client();
      final String id = c.remoteVideos.first.id;
      await c.remoteVideoStreamUrls(id);
      runtime.videos = round(3);
      final RemoteVideoSubtitleAudio own = await c.freshSubtitleAudio(id);
      expect(own.url, 'https://cdn.example/video-only.m4s?sig=3');
      expect(own.audioOnly, isFalse);
      expect(own.headers['Referer'], 'https://site.example/3');
    });

    test('认不出上一轮那条外挂音轨：取第一条外挂音轨（声音本来就从外挂音轨出）', () async {
      runtime.videos = round(1);
      final AnimeSourceVideoClient c = client();
      final String id = c.remoteVideos.first.id;
      await c.remoteVideoStreamUrls(id);
      runtime.videos = round(4);
      final RemoteVideoSubtitleAudio audio = await c.freshSubtitleAudio(
        id,
        currentAudioUrl: 'https://elsewhere.example/a.m4a',
      );
      expect(audio.url, 'https://cdn.example/ja.m4a?sig=4');
      expect(audio.audioOnly, isTrue);
    });
  });

  test('episodeIds from library rows override the derived ids', () {
    final AnimeSourceVideoClient c = AnimeSourceVideoClient(
      manager: manager,
      context: _context,
      anime: anime,
      episodes: sortEpisodesForPlayback(episodes),
      httpClient: MockClient((_) async => http.Response('', 404)),
      episodeIds: const <String>['row-1', 'row-2'],
    );
    expect(c.remoteVideos.map((RemoteVideoInfo v) => v.id), <String>[
      'row-1',
      'row-2',
    ]);
    expect(c.episodeForVideoId('row-2')?.url, '/ep/2');
    // 长度对不上时不采用（回落派生 id），不会张冠李戴。
    final AnimeSourceVideoClient mismatched = AnimeSourceVideoClient(
      manager: manager,
      context: _context,
      anime: anime,
      episodes: sortEpisodesForPlayback(episodes),
      httpClient: MockClient((_) async => http.Response('', 404)),
      episodeIds: const <String>['only-one'],
    );
    expect(mismatched.remoteVideos.first.id, endsWith(':42:/ep/1'));
  });

  test(
    'audioTracks are dub alternatives, never exposed as audioStreamUrl',
    () async {
      // Aniyomi 的 audioTracks 是替代配音轨；audioStreamUrl 契约是 audio-only 分离流，
      // 塞进去播放页会 audio-add 并选中它——默认切到配音、制卡也从它裁。
      runtime.videos = <Object?>[
        <Object?, Object?>{
          'url': 'https://cdn.example/1080.mp4',
          'quality': '1080p',
          'audioTracks': <Object?>[
            <Object?, Object?>{
              'url': 'https://cdn.example/dub.aac',
              'lang': 'en',
            },
          ],
        },
      ];
      final AnimeSourceVideoClient c = client();
      final RemoteVideoStreamUrls urls = await c.remoteVideoStreamUrls(
        c.remoteVideos.first.id,
      );
      expect(urls.streamUrl, 'https://cdn.example/1080.mp4');
      expect(urls.audioStreamUrl, isNull);
    },
  );

  test('playback order is by episode number then upload time', () {
    final List<MihonEpisode> sorted =
        sortEpisodesForPlayback(const <MihonEpisode>[
          MihonEpisode(url: '/c', name: 'c', uploadedAt: 3, number: 2),
          MihonEpisode(url: '/b', name: 'b', uploadedAt: 1, number: 2),
          MihonEpisode(url: '/a', name: 'a', uploadedAt: 9, number: 1),
        ]);
    expect(sorted.map((MihonEpisode e) => e.url), <String>['/a', '/b', '/c']);
    // 扩展已按用户偏好排过序：第一条就是它认为最合适的，不再按行数硬推最高。
    expect(
      chooseBestAnimeVideo(const <MihonVideo>[
        MihonVideo(url: 'x', quality: '720p'),
        MihonVideo(url: 'y', quality: '480p'),
        MihonVideo(url: 'z', quality: 'Doodstream 1080p'),
      ]).url,
      'x',
    );
    // lib 16 的 `preferred` 优先于顺序（与 Aniyomi `selectBestVideo` 同口径）。
    expect(
      chooseBestAnimeVideo(const <MihonVideo>[
        MihonVideo(url: 'x', quality: 'Server A'),
        MihonVideo(url: 'y', quality: 'Server B', preferred: true),
      ]).url,
      'y',
    );
  });

  /// BUG-2626：字幕检索要按集号筛版本，而 `RemoteVideoInfo` 能给的两个数字都不是集号
  /// ——`title` 是分集标题（`Episode 1`）、`collection.sortIndex` 是播放序。集号只有
  /// 扩展自己知道（`episode_number`），所以 client 实现 [RemoteVideoEpisodeNumber]。
  test('remoteVideoEpisodeNumber 报扩展给的集号，不是播放序', () {
    final AnimeSourceVideoClient c = client();
    expect(c, isA<RemoteVideoEpisodeNumber>());
    final List<RemoteVideoInfo> videos = c.remoteVideos;
    expect(c.remoteVideoEpisodeNumber(videos[0].id), 1);
    expect(c.remoteVideoEpisodeNumber(videos[1].id), 2);
    // 认不出的 id 一律 null（调用方据此回落，不许拿 0 或序号冒充集号）。
    expect(c.remoteVideoEpisodeNumber('anime-source:nope'), isNull);
  });

  test('集号缺失/小数 → null（宁可留空，不填到隔壁那一集）', () {
    final AnimeSourceVideoClient c = AnimeSourceVideoClient(
      manager: manager,
      context: _context,
      anime: anime,
      episodes: const <MihonEpisode>[
        // 扩展没给 episode_number（`MihonEpisode.number` 解析时回落 0）。
        MihonEpisode(url: '/ep/x', name: 'Special', uploadedAt: 1, number: 0),
        // 总集篇/特别篇的小数号：字幕站的 episode 字段放不下，四舍五入会指错集。
        MihonEpisode(url: '/ep/y', name: 'Recap', uploadedAt: 2, number: 1.5),
      ],
      httpClient: MockClient((_) async => http.Response('', 404)),
    );
    for (final RemoteVideoInfo v in c.remoteVideos) {
      expect(c.remoteVideoEpisodeNumber(v.id), isNull);
    }
  });
}

const MihonSourceContext _context = MihonSourceContext(
  extension: MihonExtensionRef(
    packageName: 'eu.kanade.tachiyomi.animeextension.all.fixture',
    apkPath: '/tmp/fixture.apk',
  ),
  source: MihonSource(
    extensionPackage: 'eu.kanade.tachiyomi.animeextension.all.fixture',
    id: '42',
    name: 'Fixture',
    language: 'all',
    baseUrl: 'https://site.example',
  ),
  preferences: <MihonPreference>[],
);

class _VideoRuntime extends MihonBridgeRuntime {
  Object? videos = <Object?>[];

  /// 按集 url 给不同的候选（没登记的集回落 [videos]）。
  final Map<String, Object?> videosByEpisode = <String, Object?>{};
  String? lastEpisodeUrl;
  int videoListCalls = 0;
  final List<String> fetchedImageUrls = <String>[];

  @override
  Future<Object?> invokeBridge(
    MihonExtensionRef extension,
    String method,
    Map<String, Object?> arguments, {
    MihonSource? source,
  }) async {
    if (method == 'getVideoList') {
      videoListCalls++;
      lastEpisodeUrl =
          (arguments['episodeData']! as Map<String, Object?>)['url']
              ?.toString();
      return videosByEpisode.containsKey(lastEpisodeUrl)
          ? videosByEpisode[lastEpisodeUrl]
          : videos;
    }
    throw UnimplementedError(method);
  }

  @override
  Future<Uint8List> fetchSourceImage(
    MihonExtensionRef extension,
    MihonSource source,
    String url, {
    List<MihonPreference> preferences = const <MihonPreference>[],
  }) async {
    fetchedImageUrls.add(url);
    return Uint8List.fromList(<int>[1, 2]);
  }

  @override
  Future<Uint8List> fetchImage(
    MihonExtensionRef extension,
    MihonSource source,
    MihonPage page, {
    List<MihonPreference> preferences = const <MihonPreference>[],
  }) => throw UnimplementedError();

  @override
  Future<MihonCapabilities> getCapabilities() => throw UnimplementedError();

  @override
  Future<MihonExtensionInspection> inspectExtension(String apkPath) =>
      throw UnimplementedError();

  @override
  Future<String> installPrivateExtension(String apkPath) =>
      throw UnimplementedError();

  @override
  Future<void> uninstallPrivateExtension(String packageName) =>
      throw UnimplementedError();

  @override
  Future<void> clearSourceData(
    MihonExtensionRef extension,
    MihonSource source,
  ) => throw UnimplementedError();

  @override
  Future<void> invalidateExtension(String packageName) =>
      throw UnimplementedError();

  @override
  Future<void> invalidateExtensions(Iterable<String> packageNames) =>
      throw UnimplementedError();

  @override
  Future<void> dispose() async {}
}

class _DownloadCall {
  const _DownloadCall(this.url, this.headers, this.dest, this.cancelSignal);

  final String url;
  final Map<String, String> headers;
  final File dest;
  final Future<void>? cancelSignal;
}

class _RecordingDownloader extends AnimeEpisodeDownloader {
  final List<_DownloadCall> calls = <_DownloadCall>[];

  @override
  Future<void> download({
    required String url,
    required Map<String, String> headers,
    required File dest,
    void Function(double progress)? onProgress,
    void Function(int received, int? total)? onBytes,
    Future<void>? cancelSignal,
  }) async {
    calls.add(_DownloadCall(url, headers, dest, cancelSignal));
    onProgress?.call(1.0);
  }
}

class _AudioRecordingDownloader extends AnimeEpisodeDownloader {
  int plainCalls = 0;
  final List<
    ({String url, List<String> audioUrls, Map<String, String> headers})
  >
  muxCalls =
      <({String url, List<String> audioUrls, Map<String, String> headers})>[];

  @override
  Future<void> download({
    required String url,
    required Map<String, String> headers,
    required File dest,
    void Function(double progress)? onProgress,
    void Function(int received, int? total)? onBytes,
    Future<void>? cancelSignal,
  }) async {
    plainCalls++;
  }

  @override
  Future<void> downloadWithExternalAudio({
    required String url,
    required List<String> audioUrls,
    required Map<String, String> headers,
    required File dest,
    void Function(double progress)? onProgress,
    void Function(int received, int? total)? onBytes,
    Future<void>? cancelSignal,
  }) async {
    muxCalls.add((url: url, audioUrls: audioUrls, headers: headers));
  }
}
