// BUG-6377：YouTube 签出的流放不放开整条，由请求带的 visitor 身份决定。受限身份签的流只放
// 开头约 60 秒（尾字节 403），换身份才有用；用同一身份重试结果不变。这里离线复刻
// 「身份 → 流是否受限」这层关系，驱动真实兜底链。
import 'dart:async';
import 'dart:convert';

import 'package:fushi_engine/media/video/youtube_source_resolver.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart' as yt;

const String _videoId = 'maDmHC_NIKY';

String _swJsData(String visitor) =>
    ")]}'${jsonEncode(<Object?>[
      <Object?>[
        null,
        null,
        <Object?>[
          <Object?>[
            <Object?>[for (int i = 0; i < 13; i++) null, visitor],
          ],
        ],
      ],
    ])}";

String _playerOk(String visitor) => jsonEncode(<String, Object?>{
  'playabilityStatus': <String, Object?>{'status': 'OK'},
  'videoDetails': <String, Object?>{'videoId': _videoId},
  'streamingData': <String, Object?>{
    'adaptiveFormats': <Object?>[
      <String, Object?>{
        'itag': 251,
        'url':
            'https://rr1---sn-test.googlevideo.com/videoplayback'
            '?itag=251&c=VISIONOS&rqh=1&clen=3433755&visitor=$visitor',
        'mimeType': 'audio/webm; codecs="opus"',
        'bitrate': 140000,
        'averageBitrate': 130000,
        'contentLength': '3433755',
        'audioQuality': 'AUDIO_QUALITY_MEDIUM',
        'audioSampleRate': '48000',
        'audioChannels': 2,
      },
    ],
  },
});

final String _playerBot = jsonEncode(<String, Object?>{
  'playabilityStatus': <String, Object?>{
    'status': 'LOGIN_REQUIRED',
    'reason': "Sign in to confirm you're not a bot",
  },
});

/// 假 YouTube：按 [mint] 依次发身份；[limited] 里的身份签的流尾字节 403，[flagged] 里的
/// 被判 bot，[stalled] 里的 player 请求挂住不回。
class _FakeYoutube {
  _FakeYoutube(this.mint);

  final List<String> mint;
  final Set<String> limited = <String>{};
  final Set<String> flagged = <String>{};
  final Set<String> stalled = <String>{};

  int minted = 0;

  /// visionOS player 请求依次用的身份。
  final List<String> playerIdentities = <String>[];

  Future<http.Response> _handle(http.Request req) async {
    final Uri u = req.url;
    if (u.path == '/sw.js_data') {
      return http.Response(_swJsData(mint[minted++]), 200, request: req);
    }
    if (u.path == '/youtubei/v1/player') {
      final String id = req.headers['X-Goog-Visitor-Id']!;
      playerIdentities.add(id);
      if (stalled.contains(id)) return Completer<http.Response>().future;
      return http.Response(
        flagged.contains(id) ? _playerBot : _playerOk(id),
        200,
        request: req,
      );
    }
    if (limited.contains(u.queryParameters['visitor'])) {
      return http.Response('', 403, request: req);
    }
    return http.Response(
      'x',
      206,
      request: req,
      headers: <String, String>{
        'content-range': 'bytes 3433754-3433754/3433755',
      },
    );
  }

  Future<yt.StreamManifest> resolve(
    YoutubeVisitorIdentities identities, {
    Duration perClientTimeout = const Duration(seconds: 5),
  }) => getYoutubeManifestWithClientFallback(
    yt.YoutubeHttpClient(MockClient(_handle)),
    _videoId,
    <yt.YoutubeApiClient>[kYoutubeVisionOsClient],
    perClientTimeout: perClientTimeout,
    identities: identities,
  );
}

String _identityOf(yt.StreamManifest m) =>
    m.audioOnly.single.url.queryParameters['visitor']!;

void main() {
  test('a limited identity is replaced at once, not retried', () async {
    final _FakeYoutube fake = _FakeYoutube(<String>['bad', 'good'])
      ..limited.add('bad');
    final YoutubeVisitorIdentities ids = YoutubeVisitorIdentities();

    expect(_identityOf(await fake.resolve(ids)), 'good');
    // youtube_explode 对普通 403 会用同一身份重试 5 次；这里每个身份只许问一次。
    expect(fake.playerIdentities, <String>['bad', 'good']);
    expect(ids.verified, 'good');
  });

  test('a verified identity is reused by later resolves', () async {
    final _FakeYoutube fake = _FakeYoutube(<String>['good', 'unused']);
    final YoutubeVisitorIdentities ids = YoutubeVisitorIdentities();

    await fake.resolve(ids);
    await fake.resolve(ids);
    expect(fake.minted, 1);
    expect(fake.playerIdentities, <String>['good', 'good']);
  });

  test('all identities limited: stops at the cap and says why', () async {
    final List<String> all = <String>[
      for (int i = 0; i < kYoutubeMaxVisitorIdentities + 3; i++) 'bad$i',
    ];
    final _FakeYoutube fake = _FakeYoutube(all)..limited.addAll(all);
    final YoutubeVisitorIdentities ids = YoutubeVisitorIdentities();

    await expectLater(
      fake.resolve(ids),
      throwsA(
        isA<YoutubeManifestException>()
            .having(
              (YoutubeManifestException e) => e.failures.single.error,
              'error',
              isA<YoutubeStreamRangeRefusedException>(),
            )
            .having(
              (YoutubeManifestException e) => e.isPermanentlyUnavailable,
              'isPermanentlyUnavailable',
              isFalse,
            ),
      ),
    );
    expect(fake.playerIdentities, all.take(kYoutubeMaxVisitorIdentities));
    expect(ids.verified, isNull);
  });

  test('a reused identity that got flagged is replaced', () async {
    final _FakeYoutube fake = _FakeYoutube(<String>['fresh'])
      ..flagged.add('old');
    final YoutubeVisitorIdentities ids = YoutubeVisitorIdentities()
      ..confirm('old');

    expect(_identityOf(await fake.resolve(ids)), 'fresh');
    expect(ids.verified, 'fresh');
  });

  test('a fresh identity that is refused outright is not re-minted', () async {
    final _FakeYoutube fake = _FakeYoutube(<String>['a', 'b'])
      ..flagged.add('a');

    await expectLater(
      fake.resolve(YoutubeVisitorIdentities()),
      throwsA(isA<YoutubeManifestException>()),
    );
    expect(fake.minted, 1);
  });

  test('a reused identity that stalls is dropped after the timeout', () async {
    final _FakeYoutube fake = _FakeYoutube(<String>['fresh'])
      ..stalled.add('old');
    final YoutubeVisitorIdentities ids = YoutubeVisitorIdentities()
      ..confirm('old');

    await expectLater(
      fake.resolve(ids, perClientTimeout: const Duration(milliseconds: 200)),
      throwsA(isA<YoutubeManifestException>()),
    );
    expect(ids.verified, isNull);
    expect(_identityOf(await fake.resolve(ids)), 'fresh');
  });

  test('discard leaves an identity confirmed by another resolve alone', () {
    final YoutubeVisitorIdentities ids = YoutubeVisitorIdentities()
      ..confirm('new')
      ..discard('old');
    expect(ids.verified, 'new');
  });

  test('全部 client 被判 bot：异常认得出来，日志写明 YouTube 给的原因（BUG-7028）', () async {
    final yt.YoutubeHttpClient bot = yt.YoutubeHttpClient(
      MockClient(
        (http.Request r) async => http.Response(
          r.url.path.endsWith('sw.js_data') ? _swJsData('v') : _playerBot,
          200,
          request: r,
        ),
      ),
    );
    addTearDown(bot.close);
    await expectLater(
      getYoutubeManifestWithClientFallback(
        bot,
        _videoId,
        kYoutubeManifestClientFallback,
      ),
      throwsA(
        isA<YoutubeManifestException>()
            .having((e) => e.isBotCheck, 'isBotCheck', isTrue)
            .having((e) => e.isPermanentlyUnavailable, 'permanent', isFalse)
            .having((e) => '$e', 'toString', contains('not a bot')),
      ),
    );
  });
}
