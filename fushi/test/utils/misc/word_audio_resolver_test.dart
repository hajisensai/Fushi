import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/audio_source_config.dart';
import 'package:fushi/src/sync/fushi_remote_lookup_client.dart'
    show RemoteLookupUnreachableError;
import 'package:fushi/src/utils/misc/word_audio_resolver.dart';

void main() {
  group('WordAudioResolver', () {
    tearDown(() {
      // 冷却表与时钟是静态状态：每个用例后复位，避免用例间串味（TODO-1057）。
      WordAudioSourceResolver.debugResetRemoteFailureCooldown();
      WordAudioSourceResolver.debugSetNowProvider(null);
    });
    test(
      'returns null for a missing local-only source instead of TTS fallback',
      () async {
        final resolver = WordAudioResolver(
          queryLocalAudio: (_, __) async => null,
          extractLocalAudio: (_, __, {dbIndex = 0}) async => null,
          fetchAudioSourceList: (_) async => const <String>[],
        );

        final result = await resolver.resolve(
          expression: '食べる',
          reading: 'たべる',
          sources: const <String>[WordAudioSourceResolver.localAudioUrl],
        );

        expect(result, isNull);
      },
    );

    test('uses local audio source before later remote sources', () async {
      final List<String> requestedSources = <String>[];
      bool remoteQueried = false;
      final resolver = WordAudioResolver(
        queryLocalAudio: (_, __) async => const <String, dynamic>{
          'file': 'audio/right.mp3',
          'source': 'forvo',
        },
        extractLocalAudio: (_, __, {dbIndex = 0}) async =>
            '/tmp/local_audio.mp3',
        queryRemoteAudio: (_, __) async {
          remoteQueried = true;
          return 'https://hibiki.test/remote.mp3';
        },
        fetchAudioSourceList: (url) async {
          requestedSources.add(url);
          return const <String>['https://example.test/fallback.mp3'];
        },
      );

      final result = await resolver.resolve(
        expression: '食べる',
        reading: 'たべる',
        sources: const <String>[
          WordAudioSourceResolver.localAudioUrl,
          'https://example.test/audio/list?term={term}&reading={reading}',
        ],
      );

      expect(result, '/tmp/local_audio.mp3');
      expect(remoteQueried, isFalse);
      expect(requestedSources, isEmpty);
    });

    test(
      'uses remote Fushi audio after local miss and before network sources',
      () async {
        final List<String> requestedSources = <String>[];
        final resolver = WordAudioResolver(
          queryLocalAudio: (_, __) async => null,
          extractLocalAudio: (_, __, {dbIndex = 0}) async => null,
          queryRemoteAudio: (_, __) async =>
              'https://hibiki.test/audio/file?id=1',
          fetchAudioSourceList: (url) async {
            requestedSources.add(url);
            return const <String>['https://example.test/fallback.mp3'];
          },
        );

        final result = await resolver.resolve(
          expression: '食べる',
          reading: 'たべる',
          sources: const <String>[
            WordAudioSourceResolver.localAudioUrl,
            'https://example.test/audio/list?term={term}&reading={reading}',
          ],
        );

        expect(result, 'https://hibiki.test/audio/file?id=1');
        expect(requestedSources, isEmpty);
      },
    );

    test('expands and reads the first remote audio source list result', () async {
      String? requestedUrl;
      final resolver = WordAudioResolver(
        queryLocalAudio: (_, __) async => null,
        extractLocalAudio: (_, __, {dbIndex = 0}) async => null,
        fetchAudioSourceList: (url) async {
          requestedUrl = url;
          return const <String>['https://cdn.test/audio.mp3'];
        },
      );

      final result = await resolver.resolve(
        expression: '食べる',
        reading: 'たべる',
        sources: const <String>[
          'https://example.test/audio/list?term={term}&reading={reading}',
        ],
      );

      expect(
        requestedUrl,
        'https://example.test/audio/list?term=%E9%A3%9F%E3%81%B9%E3%82%8B&reading=%E3%81%9F%E3%81%B9%E3%82%8B',
      );
      expect(result, 'https://cdn.test/audio.mp3');
    });

    group('expandTemplate（英语词典：空读音 / IPA 读音 / 短语）', () {
      const String template =
          'https://audio.test/get?term={term}&reading={reading}';

      test('空读音代词头（与 Yomitan 导入时补读音同一语义）', () {
        expect(
          WordAudioSourceResolver.expandTemplate(
            template: template,
            expression: 'run',
            reading: '',
          ),
          'https://audio.test/get?term=run&reading=run',
        );
        // 路径型模板以前拼成 `…/.mp3`。
        expect(
          WordAudioSourceResolver.expandTemplate(
            template: 'https://audio.test/{reading}.mp3',
            expression: 'する',
            reading: '',
          ),
          'https://audio.test/%E3%81%99%E3%82%8B.mp3',
        );
      });

      test('IPA 读音整体编码，不拼坏 URL', () {
        final String url = WordAudioSourceResolver.expandTemplate(
          template: template,
          expression: 'run',
          reading: '/ˈrʌn/',
        );
        expect(
          url,
          'https://audio.test/get?term=run&reading=%2F%CB%88r%CA%8Cn%2F',
        );
        expect(Uri.parse(url).queryParameters['reading'], '/ˈrʌn/');
      });

      test('多词短语的空格与撇号编码', () {
        final Uri uri = Uri.parse(
          WordAudioSourceResolver.expandTemplate(
            template: template,
            expression: "look forward to one's",
            reading: '',
          ),
        );
        expect(uri.queryParameters['term'], "look forward to one's");
        expect(uri.queryParameters['reading'], "look forward to one's");
      });

      test('有读音时照旧代读音', () {
        expect(
          WordAudioSourceResolver.expandTemplate(
            template: template,
            expression: 'a',
            reading: 'b',
          ),
          'https://audio.test/get?term=a&reading=b',
        );
      });
    });

    test('resolves typed sources in user order', () async {
      final List<String> calls = <String>[];
      final resolver = WordAudioResolver(
        queryLocalAudio: (_, __) async => null,
        queryLocalAudioByDbIndex: (expression, reading, dbIndex) async {
          calls.add('local:$dbIndex');
          if (dbIndex == 1) {
            return <String, dynamic>{
              'file': 'audio/right.mp3',
              'source': 'nhk16',
              'dbIndex': dbIndex,
            };
          }
          return null;
        },
        extractLocalAudio: (_, __, {dbIndex = 0}) async {
          calls.add('extract:$dbIndex');
          return '/tmp/local_$dbIndex.mp3';
        },
        queryRemoteAudio: (_, __) async {
          calls.add('fushi');
          return null;
        },
        fetchAudioSourceList: (url) async {
          calls.add(url);
          return const <String>['https://cdn.test/fallback.mp3'];
        },
      );

      final String? result = await resolver.resolveConfigured(
        expression: '食べる',
        reading: 'たべる',
        sources: <AudioSourceConfig>[
          AudioSourceConfig.fushiRemote(enabled: true),
          AudioSourceConfig.localAudio(
            label: 'first',
            path: '/db/first.db',
            enabled: true,
          ),
          AudioSourceConfig.localAudio(
            label: 'second',
            path: '/db/second.db',
            enabled: true,
          ),
          AudioSourceConfig.remoteAudio(
            url: 'https://remote.test/?term={term}',
          ),
        ],
      );

      expect(result, '/tmp/local_1.mp3');
      expect(calls, <String>['fushi', 'local:0', 'local:1', 'extract:1']);
    });

    test('a failing remote source is skipped and does not block later sources '
        '(TODO-1057)', () async {
      final List<String> requested = <String>[];
      final resolver = WordAudioResolver(
        queryLocalAudio: (_, __) async => null,
        extractLocalAudio: (_, __, {dbIndex = 0}) async => null,
        fetchAudioSourceList: (url) async {
          requested.add(url);
          if (url.contains('dead.test')) {
            // 模拟死源：连接超时（同 localhost:41440 死源的失败面）。
            throw DioError.connectionTimeout(
              timeout: const Duration(seconds: 8),
              requestOptions: RequestOptions(path: url),
            );
          }
          return const <String>['https://cdn.test/good.mp3'];
        },
      );

      final String? result = await resolver.resolveConfigured(
        expression: 'テスト',
        reading: 'てすと',
        sources: <AudioSourceConfig>[
          AudioSourceConfig.remoteAudio(
            url: 'https://dead.test/audio?term={term}',
          ),
          AudioSourceConfig.remoteAudio(
            url: 'https://good.test/audio?term={term}',
          ),
        ],
      );

      // 死源失败不阻塞后续可用源：仍拿到第二个源的结果。
      expect(result, 'https://cdn.test/good.mp3');
      // 两个源都被尝试了一次（第一次遇到死源才知道要冷却）。
      expect(requested.length, 2);
      expect(requested[0], contains('dead.test'));
      expect(requested[1], contains('good.test'));
    });

    test(
      'a socket failure also skips to the next source (TODO-1057)',
      () async {
        bool nextTried = false;
        final resolver = WordAudioResolver(
          queryLocalAudio: (_, __) async => null,
          extractLocalAudio: (_, __, {dbIndex = 0}) async => null,
          fetchAudioSourceList: (url) async {
            if (url.contains('dead.test')) {
              throw DioError(
                requestOptions: RequestOptions(path: url),
                error: const SocketException('Connection refused'),
              );
            }
            nextTried = true;
            return const <String>['https://cdn.test/ok.mp3'];
          },
        );

        final String? result = await resolver.resolveConfigured(
          expression: 'テスト',
          reading: 'てすと',
          sources: <AudioSourceConfig>[
            AudioSourceConfig.remoteAudio(
              url: 'https://dead.test/a?term={term}',
            ),
            AudioSourceConfig.remoteAudio(
              url: 'https://alive.test/b?term={term}',
            ),
          ],
        );

        expect(nextTried, isTrue);
        expect(result, 'https://cdn.test/ok.mp3');
      },
    );

    test('a failed host is short-circuited within the cooldown window on the '
        'next resolve, then retried after it expires (TODO-1057)', () async {
      // 用可控时钟隔离，无需真实 sleep。
      DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
      WordAudioSourceResolver.debugSetNowProvider(() => now);

      int deadCalls = 0;
      final resolver = WordAudioResolver(
        queryLocalAudio: (_, __) async => null,
        extractLocalAudio: (_, __, {dbIndex = 0}) async => null,
        fetchAudioSourceList: (url) async {
          if (url.contains('dead.test')) {
            deadCalls++;
            throw DioError.connectionTimeout(
              timeout: const Duration(seconds: 8),
              requestOptions: RequestOptions(path: url),
            );
          }
          return const <String>[];
        },
      );

      final List<AudioSourceConfig> sources = <AudioSourceConfig>[
        AudioSourceConfig.remoteAudio(url: 'https://dead.test/a?term={term}'),
      ];

      // 第 1 次：真正打到死源，失败并记录冷却。
      await resolver.resolveConfigured(
        expression: 'a',
        reading: 'a',
        sources: sources,
      );
      expect(deadCalls, 1);

      // 冷却窗内（+10s < 45s）：同一 host 第 2 次 resolve 短路，fetcher 不被调用。
      now = now.add(const Duration(seconds: 10));
      await resolver.resolveConfigured(
        expression: 'a',
        reading: 'a',
        sources: sources,
      );
      expect(deadCalls, 1, reason: '冷却窗内不应再调用 fetcher');

      // 冷却窗过后（+50s > 45s）：放行，再次尝试 fetcher。
      now = now.add(const Duration(seconds: 50));
      await resolver.resolveConfigured(
        expression: 'a',
        reading: 'a',
        sources: sources,
      );
      expect(deadCalls, 2, reason: '冷却过期后应再次尝试');
    });

    test(
      'a subsequent success clears the cooldown for that host (TODO-1057)',
      () async {
        DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
        WordAudioSourceResolver.debugSetNowProvider(() => now);

        bool shouldFail = true;
        int calls = 0;
        final resolver = WordAudioResolver(
          queryLocalAudio: (_, __) async => null,
          extractLocalAudio: (_, __, {dbIndex = 0}) async => null,
          fetchAudioSourceList: (url) async {
            calls++;
            if (shouldFail) {
              throw DioError.connectionTimeout(
                timeout: const Duration(seconds: 8),
                requestOptions: RequestOptions(path: url),
              );
            }
            return const <String>['https://cdn.test/win.mp3'];
          },
        );

        final List<AudioSourceConfig> sources = <AudioSourceConfig>[
          AudioSourceConfig.remoteAudio(
            url: 'https://flaky.test/a?term={term}',
          ),
        ];

        // 失败 -> 记冷却。
        await resolver.resolveConfigured(
          expression: 'a',
          reading: 'a',
          sources: sources,
        );
        expect(calls, 1);

        // 冷却过期后恢复，且这次成功。
        now = now.add(const Duration(seconds: 50));
        shouldFail = false;
        final String? ok = await resolver.resolveConfigured(
          expression: 'a',
          reading: 'a',
          sources: sources,
        );
        expect(calls, 2);
        expect(ok, 'https://cdn.test/win.mp3');

        // 成功已清冷却：立刻再查（时钟不推进）仍应打到 fetcher，不被短路。
        final String? again = await resolver.resolveConfigured(
          expression: 'a',
          reading: 'a',
          sources: sources,
        );
        expect(calls, 3, reason: '成功后冷却应被清除，不再短路');
        expect(again, 'https://cdn.test/win.mp3');
      },
    );

    test(
      'cooldown key normalizes by host across differing paths (TODO-1057)',
      () {
        expect(
          WordAudioSourceResolver.remoteFailureCooldownKey(
            'https://host.test/a?term=x',
          ),
          WordAudioSourceResolver.remoteFailureCooldownKey(
            'https://host.test/b?reading=y',
          ),
        );
      },
    );

    // TODO-1265 — 回归守卫：可达远端源对某词返回 404（HTTP 表达「没有这个词的发音」）
    // 绝不能被当成死源而 host 级冷却，否则该源有音频的其它词也一起没声音（用户报
    // 「电脑 app 外查词没有单词音频了」的根因）。badResponse 必须归一为空结果。
    group('badResponse (reachable, no audio) is NOT a source failure', () {
      late HttpClientAdapter originalAdapter;
      setUp(() {
        originalAdapter = WordAudioResolver.debugHttpClientAdapter;
      });
      tearDown(() {
        WordAudioResolver.debugHttpClientAdapter = originalAdapter;
      });

      test('defaultFetchAudioSourceList returns empty (not throw) on a 404 '
          '(TODO-1265)', () async {
        WordAudioResolver.debugHttpClientAdapter = _FixedStatusAdapter(404);
        // 可达服务器回 404 = 这个源没有这个词的发音，与 200 空列表等价：返回空、不抛。
        final List<String> urls =
            await WordAudioResolver.defaultFetchAudioSourceList(
              'https://reachable.test/audio?term=x',
            );
        expect(urls, isEmpty);
      });

      test('a 404 from a reachable remote source does NOT cool its host '
          '(the source stays usable for words it has) (TODO-1265)', () async {
        WordAudioResolver.debugHttpClientAdapter = _FixedStatusAdapter(404);
        final resolver = WordAudioResolver(
          queryLocalAudio: (_, __) async => null,
          extractLocalAudio: (_, __, {dbIndex = 0}) async => null,
        );
        const String template = 'https://reachable.test/audio?term={term}';

        // 查一个该源没有的词：返回 null（无音频），但绝不冷却该 host。
        final String? miss = await resolver.resolveConfigured(
          expression: 'なし',
          reading: 'なし',
          sources: <AudioSourceConfig>[
            AudioSourceConfig.remoteAudio(url: template),
          ],
        );
        expect(miss, isNull);
        // 关键断言：host 未进冷却窗——否则该源有音频的下一个词会被短路成静音。
        expect(
          WordAudioSourceResolver.isRemoteSourceInCooldown(
            'https://reachable.test/audio?term=x',
          ),
          isFalse,
          reason: '可达源回 404 不得触发 host 冷却（回归：会让整段时间该源全哑）',
        );
      });
    });

    // fushiRemote（互联配对）源接入与 remoteAudio 同一套失败冷却：配对设备
    // 全部候选传输层不可达（RemoteLookupUnreachableError）才计冷却；「可达但
    // 无音频」（null）绝不冷却。
    group('fushiRemote transport-failure cooldown', () {
      List<AudioSourceConfig> fushiOnly() => <AudioSourceConfig>[
        AudioSourceConfig.fushiRemote(enabled: true),
      ];

      test('an unreachable paired peer enters the cooldown window, is '
          'short-circuited within it, then retried after expiry', () async {
        DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
        WordAudioSourceResolver.debugSetNowProvider(() => now);

        int remoteCalls = 0;
        final resolver = WordAudioResolver(
          queryLocalAudio: (_, __) async => null,
          extractLocalAudio: (_, __, {dbIndex = 0}) async => null,
          queryRemoteAudio: (_, __) async {
            remoteCalls++;
            throw RemoteLookupUnreachableError('all candidates down');
          },
        );

        // 第 1 次：真正打到死配对，失败并记录冷却。
        await resolver.resolveConfigured(
          expression: 'a',
          reading: 'a',
          sources: fushiOnly(),
        );
        expect(remoteCalls, 1);
        expect(
          WordAudioSourceResolver.isRemoteSourceInCooldown(
            WordAudioSourceResolver.fushiRemoteCooldownKey,
          ),
          isTrue,
        );

        // 冷却窗内（+10s < 45s）：短路，queryRemoteAudio 不被调用。
        now = now.add(const Duration(seconds: 10));
        await resolver.resolveConfigured(
          expression: 'a',
          reading: 'a',
          sources: fushiOnly(),
        );
        expect(remoteCalls, 1, reason: '冷却窗内不应再调用 queryRemoteAudio');

        // 冷却窗过后（+50s > 45s）：放行重试。
        now = now.add(const Duration(seconds: 50));
        await resolver.resolveConfigured(
          expression: 'a',
          reading: 'a',
          sources: fushiOnly(),
        );
        expect(remoteCalls, 2, reason: '冷却过期后应再次尝试');
      });

      test(
        'an unreachable peer does not block later sources in the same pass',
        () async {
          bool nextTried = false;
          final resolver = WordAudioResolver(
            queryLocalAudio: (_, __) async => null,
            extractLocalAudio: (_, __, {dbIndex = 0}) async => null,
            queryRemoteAudio: (_, __) async =>
                throw RemoteLookupUnreachableError('all candidates down'),
            fetchAudioSourceList: (url) async {
              nextTried = true;
              return const <String>['https://cdn.test/fallback.mp3'];
            },
          );

          final String? result = await resolver.resolveConfigured(
            expression: 'a',
            reading: 'a',
            sources: <AudioSourceConfig>[
              AudioSourceConfig.fushiRemote(enabled: true),
              AudioSourceConfig.remoteAudio(
                url: 'https://alive.test/audio?term={term}',
              ),
            ],
          );

          expect(nextTried, isTrue);
          expect(result, 'https://cdn.test/fallback.mp3');
        },
      );

      test('a reachable peer with no audio for this word (null) does NOT '
          'enter cooldown', () async {
        int remoteCalls = 0;
        final resolver = WordAudioResolver(
          queryLocalAudio: (_, __) async => null,
          extractLocalAudio: (_, __, {dbIndex = 0}) async => null,
          queryRemoteAudio: (_, __) async {
            remoteCalls++;
            return null; // 设备在，只是这个词没音频。
          },
        );

        await resolver.resolveConfigured(
          expression: 'なし',
          reading: 'なし',
          sources: fushiOnly(),
        );
        expect(
          WordAudioSourceResolver.isRemoteSourceInCooldown(
            WordAudioSourceResolver.fushiRemoteCooldownKey,
          ),
          isFalse,
          reason: '可达但无音频不得冷却，否则设备有音频的下一个词也被短路成静音',
        );

        // 立刻再查仍应真打到配对设备，不被短路。
        await resolver.resolveConfigured(
          expression: 'なし',
          reading: 'なし',
          sources: fushiOnly(),
        );
        expect(remoteCalls, 2);
      });

      test('a subsequent success clears the cooldown', () async {
        DateTime now = DateTime(2026, 1, 1, 12, 0, 0);
        WordAudioSourceResolver.debugSetNowProvider(() => now);

        bool shouldFail = true;
        int remoteCalls = 0;
        final resolver = WordAudioResolver(
          queryLocalAudio: (_, __) async => null,
          extractLocalAudio: (_, __, {dbIndex = 0}) async => null,
          queryRemoteAudio: (_, __) async {
            remoteCalls++;
            if (shouldFail) {
              throw RemoteLookupUnreachableError('all candidates down');
            }
            return 'https://peer.test/audio?id=1';
          },
        );

        // 失败 -> 记冷却。
        await resolver.resolveConfigured(
          expression: 'a',
          reading: 'a',
          sources: fushiOnly(),
        );
        expect(remoteCalls, 1);

        // 冷却过期后恢复，且这次成功。
        now = now.add(const Duration(seconds: 50));
        shouldFail = false;
        final String? ok = await resolver.resolveConfigured(
          expression: 'a',
          reading: 'a',
          sources: fushiOnly(),
        );
        expect(remoteCalls, 2);
        expect(ok, 'https://peer.test/audio?id=1');

        // 成功已清冷却：立刻再查（时钟不推进）仍应真打到配对设备。
        final String? again = await resolver.resolveConfigured(
          expression: 'a',
          reading: 'a',
          sources: fushiOnly(),
        );
        expect(remoteCalls, 3, reason: '成功后冷却应被清除，不再短路');
        expect(again, 'https://peer.test/audio?id=1');
      });

      test('legacy resolve() swallows unreachability (skip semantics, no '
          'cooldown bookkeeping)', () async {
        final resolver = WordAudioResolver(
          queryLocalAudio: (_, __) async => null,
          extractLocalAudio: (_, __, {dbIndex = 0}) async => null,
          queryRemoteAudio: (_, __) async =>
              throw RemoteLookupUnreachableError('all candidates down'),
        );

        final String? result = await resolver.resolve(
          expression: 'a',
          reading: 'a',
          sources: const <String>[WordAudioSourceResolver.fushiRemoteAudioUrl],
        );

        expect(result, isNull);
        expect(
          WordAudioSourceResolver.isRemoteSourceInCooldown(
            WordAudioSourceResolver.fushiRemoteCooldownKey,
          ),
          isFalse,
          reason: '冷却只由 resolveConfigured 管理，传统 resolve 不记冷却',
        );
      });
    });
  });
}

/// 固定 HTTP 状态码的 Dio 适配器：用于把 [WordAudioResolver] 底层 [Dio] 的响应钉死成
/// 某个状态码（如 404），验证 badResponse 归一为空结果而非死源失败（TODO-1265）。
class _FixedStatusAdapter implements HttpClientAdapter {
  _FixedStatusAdapter(this.statusCode);

  final int statusCode;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      '',
      statusCode,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['text/plain'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
