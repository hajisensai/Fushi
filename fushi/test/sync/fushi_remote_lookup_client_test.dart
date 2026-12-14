import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/dictionary/word_audio_request.dart';
import 'package:fushi/src/sync/fushi_remote_lookup_client.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

FushiDatabase _testDb() {
  return FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
}

Future<SyncRepository> _repo({
  required FushiDatabase db,
  required List<FushiClientUrl> urls,
  String token = 'tok',
}) async {
  final SyncRepository repo = SyncRepository(db);
  await repo.setFushiClientUrls(<FushiClientUrl>[
    for (final FushiClientUrl u in urls)
      interconnectTokenFor(u) == null ? u.withToken(token) : u,
  ]);
  return repo;
}

Future<Directory> _isolatedAudioCache() async {
  final Directory cache = await Directory.systemTemp.createTemp(
    'fushi-remote-audio-test-',
  );
  addTearDown(() async {
    if (await cache.exists()) await cache.delete(recursive: true);
  });
  return cache;
}

void main() {
  test('default pinned audio cache is under the app-private support root', () {
    final String source = File(
      'lib/src/sync/fushi_remote_lookup_client.dart',
    ).readAsStringSync();
    expect(source, contains('AppPaths.supportRootDirectory()'));
    expect(source, isNot(contains('Directory.systemTemp.path')));
  });

  test('dictionary lookup fails over enabled candidate urls', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);
    final SyncRepository repo = await _repo(
      db: db,
      urls: const <FushiClientUrl>[
        FushiClientUrl(url: 'http://lan:8765'),
        FushiClientUrl(url: 'http://wan:8765'),
      ],
    );
    final List<String> requestedHosts = <String>[];
    final FushiRemoteLookupClient client = FushiRemoteLookupClient(
      repo: repo,
      httpClient: MockClient((http.Request request) async {
        requestedHosts.add(request.url.host);
        if (request.url.host == 'lan') {
          return http.Response('down', 503);
        }
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<String, dynamic>{
              'type': 'dictionaryResult',
              'result': <String, dynamic>{
                'searchTerm': '猫',
                'bestLength': 0,
                'scrollPosition': 0,
                'entries': <String>[
                  DictionaryEntry(
                    word: '猫',
                    reading: 'ねこ',
                    meaning: 'cat',
                  ).toJson(),
                ],
              },
              'popupJson': '{"html":"ok"}',
            }),
          ),
          200,
          headers: const <String, String>{
            'content-type': 'application/json; charset=utf-8',
          },
        );
      }),
    );

    final DictionarySearchResult? result = await client.searchDictionary(
      term: '猫',
      wildcards: false,
      maximumTerms: 10,
    );

    expect(requestedHosts, <String>['lan', 'wan']);
    expect(result, isNotNull);
    expect(result!.entries.single.meaning, 'cat');
    // 弹窗 JSON 是本端从词条反建的文档的投影，不取 host 随附的那份。
    expect(result.document.toPopupJson(), contains('"content":"cat"'));
  });

  // BUG-1550：401 只否掉**这一台**（每台对端有自己的 per-peer 凭据）。全部候选都拒了
  // 才抛 SyncAuthError——「凭据被拒」这个语义本身对调用方不变。
  test('401 on every candidate still surfaces SyncAuthError', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);
    final SyncRepository repo = await _repo(
      db: db,
      urls: const <FushiClientUrl>[
        FushiClientUrl(url: 'http://lan:8765'),
        FushiClientUrl(url: 'http://wan:8765'),
      ],
    );
    final List<String> requestedHosts = <String>[];
    final FushiRemoteLookupClient client = FushiRemoteLookupClient(
      repo: repo,
      httpClient: MockClient((http.Request request) async {
        requestedHosts.add(request.url.host);
        return http.Response('unauthorized', 401);
      }),
    );

    await expectLater(
      client.searchDictionary(term: '猫', wildcards: false, maximumTerms: 10),
      throwsA(isA<SyncAuthError>()),
    );
    expect(requestedHosts, <String>[
      'lan',
      'wan',
    ], reason: '一台拒绝不代表其余都拒绝，必须问完再判定');
  });

  test(
    'remote audio lookup returns url and treats 404 as unsupported',
    () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = await _repo(
        db: db,
        // 两台 host（各自签发的凭据）：老版本那台没有音频端点，换下一台。
        urls: const <FushiClientUrl>[
          FushiClientUrl(url: 'http://old:8765', token: 'tok-old'),
          FushiClientUrl(url: 'http://new:8765', token: 'tok-new'),
        ],
      );
      final List<String> requestedHosts = <String>[];
      final FushiRemoteLookupClient client = FushiRemoteLookupClient(
        repo: repo,
        httpClient: MockClient((http.Request request) async {
          requestedHosts.add(request.url.host);
          if (request.url.host == 'old') return http.Response('missing', 404);
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(<String, dynamic>{
                'type': 'audioResult',
                'url': 'http://new:8765/api/lookup/audio/file?id=abc',
                'contentType': 'audio/mpeg',
              }),
            ),
            200,
            headers: const <String, String>{
              'content-type': 'application/json; charset=utf-8',
            },
          );
        }),
      );

      final String? url = await client.lookupAudioUrl(
        WordAudioRequest(expression: '猫', reading: 'ねこ'),
      );

      expect(requestedHosts, <String>['old', 'new']);
      expect(url, 'http://new:8765/api/lookup/audio/file?id=abc');
    },
  );

  test('pinned https audio fetch keeps the peer trust chain and returns a '
      'local file', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);
    final SyncRepository repo = await _repo(
      db: db,
      urls: const <FushiClientUrl>[
        FushiClientUrl(
          url: 'https://pinned:38765',
          fingerprintSha256: 'aa:bb:cc',
        ),
      ],
    );
    const List<int> audioBytes = <int>[0x49, 0x44, 0x33, 1, 2, 3, 4];
    final List<String> requests = <String>[];
    final List<String> fingerprints = <String>[];
    final Directory cache = await _isolatedAudioCache();
    final FushiRemoteLookupClient client = FushiRemoteLookupClient(
      repo: repo,
      pinnedAudioCacheDirectoryProvider: () async => cache,
      httpClient: MockClient((http.Request request) async {
        fail('a pinned https peer must never use the unpinned shared client');
      }),
      pinnedClientFactory: (String expectedFingerprint) {
        fingerprints.add(expectedFingerprint);
        return MockClient((http.Request request) async {
          requests.add('${request.method} ${request.url.path}');
          if (request.method == 'POST') {
            return http.Response.bytes(
              utf8.encode(
                jsonEncode(<String, dynamic>{
                  'type': 'audioResult',
                  'url': 'https://pinned:38765/api/lookup/audio/file?id=opaque',
                  'contentType': 'audio/mpeg',
                }),
              ),
              200,
              headers: const <String, String>{
                'content-type': 'application/json; charset=utf-8',
              },
            );
          }
          return http.Response.bytes(
            audioBytes,
            200,
            headers: const <String, String>{'content-type': 'audio/mpeg'},
          );
        });
      },
    );

    final String? ref = await client.lookupAudioUrl(
      WordAudioRequest(expression: '猫', reading: 'ねこ'),
    );

    expect(ref, isNotNull);
    expect(
      ref!.startsWith('http'),
      isFalse,
      reason:
          'self-signed peer URLs cannot be handed to iOS WebView/player; '
          'the pinned client must materialize the bytes first',
    );
    if (!ref.startsWith('http')) {
      expect(await File(ref).readAsBytes(), audioBytes);
    }
    expect(requests, <String>[
      'POST /api/lookup/audio',
      'GET /api/lookup/audio/file',
    ]);
    expect(fingerprints, <String>[
      'aa:bb:cc',
      'aa:bb:cc',
    ], reason: 'both hops must validate the exact paired-peer fingerprint');
  });

  test(
    'pinned audio second-hop TLS failure preserves unreachable cooldown',
    () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = await _repo(
        db: db,
        urls: const <FushiClientUrl>[
          FushiClientUrl(
            url: 'https://pinned:38765',
            fingerprintSha256: 'aa:bb:cc',
          ),
        ],
      );
      final FushiRemoteLookupClient client = FushiRemoteLookupClient(
        repo: repo,
        pinnedClientFactory: (_) => MockClient((http.Request request) async {
          if (request.method == 'POST') {
            return http.Response(
              jsonEncode(<String, dynamic>{
                'type': 'audioResult',
                'url': 'https://pinned:38765/api/lookup/audio/file?id=opaque',
              }),
              200,
            );
          }
          throw const HandshakeException('certificate pin mismatch');
        }),
      );

      await expectLater(
        client.lookupAudioUrl(WordAudioRequest(expression: '猫', reading: 'ねこ')),
        throwsA(isA<RemoteLookupUnreachableError>()),
      );
    },
  );

  test('pinned audio second-hop 404 is reachable-no-audio', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);
    final SyncRepository repo = await _repo(
      db: db,
      urls: const <FushiClientUrl>[
        FushiClientUrl(
          url: 'https://pinned:38765',
          fingerprintSha256: 'aa:bb:cc',
        ),
      ],
    );
    final FushiRemoteLookupClient client = FushiRemoteLookupClient(
      repo: repo,
      pinnedClientFactory: (_) => MockClient((http.Request request) async {
        if (request.method == 'POST') {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'type': 'audioResult',
              'url': 'https://pinned:38765/api/lookup/audio/file?id=expired',
            }),
            200,
          );
        }
        return http.Response('expired', 404);
      }),
    );

    expect(
      await client.lookupAudioUrl(
        WordAudioRequest(expression: '猫', reading: 'ねこ'),
      ),
      isNull,
    );
  });

  test(
    'materialized pinned audio cache evicts expired and over-budget files',
    () async {
      final Directory cache = await _isolatedAudioCache();
      final String marker =
          'qa_${DateTime.now().microsecondsSinceEpoch}_${pid}_';
      final File expired = File('${cache.path}/${marker}expired.bin');
      final File freshA = File('${cache.path}/${marker}fresh_a.bin');
      final File freshB = File('${cache.path}/${marker}fresh_b.bin');
      for (final File file in <File>[expired, freshA, freshB]) {
        await file.create();
      }
      await expired.writeAsBytes(<int>[1]);
      final DateTime tenDaysAgo = DateTime.now().subtract(
        const Duration(days: 10),
      );
      await expired.setLastModified(tenDaysAgo);
      await expired.setLastAccessed(tenDaysAgo);
      await freshA.open(mode: FileMode.write).then((raf) async {
        await raf.truncate(40 * 1024 * 1024);
        await raf.close();
      });
      await freshB.open(mode: FileMode.write).then((raf) async {
        await raf.truncate(40 * 1024 * 1024);
        await raf.close();
      });

      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = await _repo(
        db: db,
        urls: const <FushiClientUrl>[
          FushiClientUrl(
            url: 'https://pinned:38765',
            fingerprintSha256: 'aa:bb:cc',
          ),
        ],
      );
      final List<int> uniqueAudio = utf8.encode('$marker-audio');
      final FushiRemoteLookupClient client = FushiRemoteLookupClient(
        repo: repo,
        pinnedAudioCacheDirectoryProvider: () async => cache,
        pinnedClientFactory: (_) => MockClient((http.Request request) async {
          if (request.method == 'POST') {
            return http.Response.bytes(
              utf8.encode(
                jsonEncode(<String, dynamic>{
                  'type': 'audioResult',
                  'url':
                      'https://pinned:38765/api/lookup/audio/file?id=$marker',
                  'contentType': 'audio/mpeg',
                }),
              ),
              200,
            );
          }
          return http.Response.bytes(
            uniqueAudio,
            200,
            headers: const <String, String>{'content-type': 'audio/mpeg'},
          );
        }),
      );

      final String? materialized = await client.lookupAudioUrl(
        WordAudioRequest(expression: marker, reading: ''),
      );
      expect(materialized, isNotNull);
      expect(File(materialized!).parent.path, cache.path);

      expect(
        await expired.exists(),
        isFalse,
        reason: 'remote lookup audio must not survive past its cache TTL',
      );
      final List<FileSystemEntity> survivors = await cache.list().toList();
      int totalBytes = 0;
      for (final File entity in survivors.whereType<File>()) {
        totalBytes += await entity.length();
      }
      expect(
        totalBytes,
        lessThanOrEqualTo(64 * 1024 * 1024),
        reason: 'remote lookup audio cache must have a hard byte budget',
      );
    },
  );

  // 「RPC 往返延迟」和「整包字节传输」不是一个量纲。第二跳资产下载最大 16 MiB，
  // 却曾与 /api/lookup/audio 的 POST 共用同一个 3s 预算，且超时被译成
  // InterconnectAssetUnreachableError → RemoteLookupUnreachableError → 上层把整个
  // fushi-remote 源关进 45s 失败冷却。结果是「活着但网慢的 peer」被判成「设备
  // 死了」。传输阶段必须有独立预算，且超时 = 可达但慢 = 无音频，不制造假冷却。
  test('a slow asset transfer is "no audio" (null), never a false unreachable '
      'cooldown', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);
    final SyncRepository repo = await _repo(
      db: db,
      urls: const <FushiClientUrl>[
        FushiClientUrl(
          url: 'https://pinned:38765',
          fingerprintSha256: 'aa:bb:cc',
        ),
      ],
    );

    // 响应头立刻到（连接阶段健康），body 永远不来（链路慢）。
    final StreamController<List<int>> stalled = StreamController<List<int>>();
    addTearDown(() async {
      if (!stalled.isClosed) await stalled.close();
    });

    final List<String> methods = <String>[];
    final FushiRemoteLookupClient client = FushiRemoteLookupClient(
      repo: repo,
      timeout: const Duration(seconds: 3),
      audioTransferTimeout: const Duration(milliseconds: 120),
      pinnedClientFactory: (_) => MockClient.streaming((
        http.BaseRequest request,
        http.ByteStream _,
      ) async {
        methods.add(request.method);
        if (request.method == 'POST') {
          final List<int> payload = utf8.encode(
            jsonEncode(<String, dynamic>{
              'type': 'audioResult',
              'url': 'https://pinned:38765/api/lookup/audio/file?id=slow',
              'contentType': 'audio/mpeg',
            }),
          );
          return http.StreamedResponse(
            Stream<List<int>>.value(payload),
            200,
            contentLength: payload.length,
            headers: const <String, String>{
              'content-type': 'application/json; charset=utf-8',
            },
          );
        }
        return http.StreamedResponse(
          stalled.stream,
          200,
          headers: const <String, String>{'content-type': 'audio/mpeg'},
        );
      }),
    );

    final String? url = await client.lookupAudioUrl(
      WordAudioRequest(expression: '猫', reading: 'ねこ'),
    );

    expect(url, isNull, reason: '传输慢 = 这次没拿到音频，不是设备死了');
    expect(methods, <String>[
      'POST',
      'GET',
    ], reason: '资产 GET 必须真被发出过（否则测的不是传输阶段）');
  });

  // 上面的传输超时不算不可达，但**连接阶段**超时仍必须算不可达，否则真死掉的
  // peer 会被无限重试。两条一起才把「快/慢/死」三态钉住。
  test(
    'a connect-phase timeout on the asset hop is still unreachable',
    () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = await _repo(
        db: db,
        urls: const <FushiClientUrl>[
          FushiClientUrl(
            url: 'https://pinned:38765',
            fingerprintSha256: 'aa:bb:cc',
          ),
        ],
      );

      final FushiRemoteLookupClient client = FushiRemoteLookupClient(
        repo: repo,
        timeout: const Duration(milliseconds: 120),
        audioTransferTimeout: const Duration(seconds: 30),
        pinnedClientFactory: (_) => MockClient((http.Request request) async {
          if (request.method == 'POST') {
            return http.Response.bytes(
              utf8.encode(
                jsonEncode(<String, dynamic>{
                  'type': 'audioResult',
                  'url': 'https://pinned:38765/api/lookup/audio/file?id=dead',
                  'contentType': 'audio/mpeg',
                }),
              ),
              200,
              headers: const <String, String>{
                'content-type': 'application/json; charset=utf-8',
              },
            );
          }
          // 响应头都不来：连接阶段死。
          await Future<void>.delayed(const Duration(seconds: 5));
          return http.Response.bytes(<int>[1, 2, 3], 200);
        }),
      );

      await expectLater(
        client.lookupAudioUrl(WordAudioRequest(expression: '猫', reading: 'ねこ')),
        throwsA(isA<RemoteLookupUnreachableError>()),
      );
    },
  );

  // origin + path 白名单只校验初始 URI；http.Request 默认 followRedirects=true
  // （且 Dart 默认允许 https→http 降级），一个 302 就能把这个带凭据语义的 GET
  // 引到任意主机。资产端点本来也不该发 3xx，跟随只会绕过校验。
  test('the asset hop never follows redirects', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);
    final SyncRepository repo = await _repo(
      db: db,
      urls: const <FushiClientUrl>[
        FushiClientUrl(
          url: 'https://pinned:38765',
          fingerprintSha256: 'aa:bb:cc',
        ),
      ],
    );

    final List<bool> assetFollowRedirects = <bool>[];
    final FushiRemoteLookupClient client = FushiRemoteLookupClient(
      repo: repo,
      pinnedClientFactory: (_) => MockClient((http.Request request) async {
        if (request.method == 'POST') {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(<String, dynamic>{
                'type': 'audioResult',
                'url': 'https://pinned:38765/api/lookup/audio/file?id=redirect',
                'contentType': 'audio/mpeg',
              }),
            ),
            200,
            headers: const <String, String>{
              'content-type': 'application/json; charset=utf-8',
            },
          );
        }
        assetFollowRedirects.add(request.followRedirects);
        return http.Response(
          '',
          302,
          headers: const <String, String>{
            'location': 'https://attacker.test/steal',
          },
        );
      }),
    );

    final String? url = await client.lookupAudioUrl(
      WordAudioRequest(expression: '猫', reading: 'ねこ'),
    );

    expect(assetFollowRedirects, <bool>[false], reason: '资产 GET 必须显式关闭重定向跟随');
    expect(url, isNull, reason: '3xx 是非 2xx，按「没音频」处理，不得当成可用资产');
  });

  test(
    'pinned audio rejects a token URL outside the winning peer origin',
    () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = await _repo(
        db: db,
        urls: const <FushiClientUrl>[
          FushiClientUrl(
            url: 'https://pinned:38765',
            fingerprintSha256: 'aa:bb:cc',
          ),
        ],
      );
      final List<String> requests = <String>[];
      final List<String> fingerprints = <String>[];
      final FushiRemoteLookupClient client = FushiRemoteLookupClient(
        repo: repo,
        pinnedClientFactory: (String expectedFingerprint) {
          fingerprints.add(expectedFingerprint);
          return MockClient((http.Request request) async {
            requests.add('${request.method} ${request.url.host}');
            return http.Response.bytes(
              utf8.encode(
                jsonEncode(<String, dynamic>{
                  'type': 'audioResult',
                  'url':
                      'https://attacker.test/api/lookup/audio/file?id=opaque',
                  'contentType': 'audio/mpeg',
                }),
              ),
              200,
              headers: const <String, String>{
                'content-type': 'application/json; charset=utf-8',
              },
            );
          });
        },
      );

      expect(
        await client.lookupAudioUrl(
          WordAudioRequest(expression: '猫', reading: 'ねこ'),
        ),
        isNull,
        reason: 'the opaque asset URL must stay on the authenticated peer',
      );
      expect(requests, <String>[
        'POST pinned',
      ], reason: 'a different-origin GET must never be issued');
      expect(fingerprints, <String>['aa:bb:cc']);
    },
  );

  test(
    'pinned audio rejects non-HTTPS asset URLs from the winning peer',
    () async {
      for (final String assetUrl in <String>[
        'http://pinned:38765/api/lookup/audio/file?id=downgrade',
        'file:///tmp/stolen.m4a',
        'data:audio/mp4;base64,AAAA',
      ]) {
        final FushiDatabase db = _testDb();
        addTearDown(db.close);
        final SyncRepository repo = await _repo(
          db: db,
          urls: const <FushiClientUrl>[
            FushiClientUrl(
              url: 'https://pinned:38765',
              fingerprintSha256: 'aa:bb:cc',
            ),
          ],
        );
        final List<String> requests = <String>[];
        final FushiRemoteLookupClient client = FushiRemoteLookupClient(
          repo: repo,
          pinnedClientFactory: (_) => MockClient((http.Request request) async {
            requests.add(request.method);
            return http.Response.bytes(
              utf8.encode(
                jsonEncode(<String, dynamic>{
                  'type': 'audioResult',
                  'url': assetUrl,
                  'contentType': 'audio/mp4',
                }),
              ),
              200,
              headers: const <String, String>{
                'content-type': 'application/json; charset=utf-8',
              },
            );
          }),
        );

        expect(
          await client.lookupAudioUrl(
            WordAudioRequest(expression: '猫', reading: 'ねこ'),
          ),
          isNull,
          reason:
              'a fingerprint-pinned peer must not downgrade or switch the '
              'player to an untrusted URI scheme: $assetUrl',
        );
        expect(requests, <String>[
          'POST',
        ], reason: 'the rejected asset URI must never be fetched');
      }
    },
  );

  // TODO-961 gap①：https 带指纹的候选必须走钉扎 client，即使外部注入了共享
  // keep-alive client（生产 AppModel 就是注入的）——注入 client 只服务明文 http。
  test(
    'https candidate with fingerprint always uses the pinned client',
    () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = await _repo(
        db: db,
        urls: const <FushiClientUrl>[
          FushiClientUrl(
            url: 'https://pinned:38765',
            fingerprintSha256: 'aa:bb:cc',
          ),
          FushiClientUrl(url: 'http://plain:38765'),
        ],
      );

      http.Response okDictionary(http.Request request) => http.Response.bytes(
        utf8.encode(
          jsonEncode(<String, dynamic>{
            'type': 'dictionaryResult',
            'result': <String, dynamic>{
              'searchTerm': '猫',
              'bestLength': 0,
              'scrollPosition': 0,
              'entries': <String>[
                DictionaryEntry(
                  word: '猫',
                  reading: 'ねこ',
                  meaning: 'cat',
                ).toJson(),
              ],
            },
          }),
        ),
        200,
        headers: const <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );

      final List<String> injectedClientHosts = <String>[];
      final List<String> pinnedFingerprints = <String>[];
      final List<String> pinnedClientHosts = <String>[];

      final FushiRemoteLookupClient client = FushiRemoteLookupClient(
        repo: repo,
        // 生产同款：注入共享明文 keep-alive client（TODO-744）。
        httpClient: MockClient((http.Request request) async {
          injectedClientHosts.add(request.url.host);
          return http.Response('should not serve pinned candidates', 503);
        }),
        pinnedClientFactory: (String expectedFingerprint) {
          pinnedFingerprints.add(expectedFingerprint);
          return MockClient((http.Request request) async {
            pinnedClientHosts.add(request.url.host);
            return okDictionary(request);
          });
        },
      );

      final DictionarySearchResult? result = await client.searchDictionary(
        term: '猫',
        wildcards: false,
        maximumTerms: 10,
      );

      // 钉扎 client 服务了 https 候选并带上正确指纹；注入 client 没碰它。
      expect(result, isNotNull);
      expect(pinnedFingerprints, <String>['aa:bb:cc']);
      expect(pinnedClientHosts, <String>['pinned']);
      expect(injectedClientHosts, isEmpty);
    },
  );

  test('plain http candidates still use the injected shared client', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);
    final SyncRepository repo = await _repo(
      db: db,
      // 两台 host（各自签发的凭据）。同一份凭据就是同一台 host，钉了证书的 host 的明文
      // 地址一律本地拒绝（钉扎闸），那是另一条契约。
      urls: const <FushiClientUrl>[
        FushiClientUrl(
          url: 'https://pinned:38765',
          fingerprintSha256: 'aa:bb:cc',
          token: 'tok-pinned',
        ),
        FushiClientUrl(url: 'http://plain:38765', token: 'tok-plain'),
      ],
    );

    final List<String> injectedClientHosts = <String>[];
    bool pinnedFactoryCalledForPlain = false;

    final FushiRemoteLookupClient client = FushiRemoteLookupClient(
      repo: repo,
      httpClient: MockClient((http.Request request) async {
        injectedClientHosts.add(request.url.host);
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<String, dynamic>{
              'type': 'audioResult',
              'url': 'http://plain:38765/api/lookup/audio/file?id=abc',
            }),
          ),
          200,
          headers: const <String, String>{
            'content-type': 'application/json; charset=utf-8',
          },
        );
      }),
      pinnedClientFactory: (String expectedFingerprint) {
        return MockClient((http.Request request) async {
          if (request.url.host != 'pinned') {
            pinnedFactoryCalledForPlain = true;
          }
          // 钉扎候选失败 → failover 到明文候选。
          return http.Response('tls host down', 503);
        });
      },
    );

    final String? url = await client.lookupAudioUrl(
      WordAudioRequest(expression: '猫', reading: 'ねこ'),
    );

    expect(url, 'http://plain:38765/api/lookup/audio/file?id=abc');
    // 明文候选由注入的共享 client 服务（keep-alive 行为零变化）。
    expect(injectedClientHosts, <String>['plain']);
    expect(pinnedFactoryCalledForPlain, isFalse);
  });

  // ── 可达性信号：区分「配对设备死了」与「设备在但这个词没音频」 ──────────
  group('audio lookup reachability signal', () {
    test(
      'all candidates failing at the transport layer throws '
      'RemoteLookupUnreachableError (connection refused + timeout)',
      () async {
        final FushiDatabase db = _testDb();
        addTearDown(db.close);
        final SyncRepository repo = await _repo(
          db: db,
          urls: const <FushiClientUrl>[
            FushiClientUrl(url: 'http://refused:8765'),
            FushiClientUrl(url: 'http://slow:8765'),
          ],
        );
        final List<String> requestedHosts = <String>[];
        final FushiRemoteLookupClient client = FushiRemoteLookupClient(
          repo: repo,
          timeout: const Duration(milliseconds: 50),
          httpClient: MockClient((http.Request request) async {
            requestedHosts.add(request.url.host);
            if (request.url.host == 'refused') {
              throw const SocketException('Connection refused');
            }
            // 超过 client timeout 才回：以 TimeoutException 形态计传输失败。
            await Future<void>.delayed(const Duration(milliseconds: 300));
            return http.Response('late', 200);
          }),
        );

        await expectLater(
          client.lookupAudioUrl(
            WordAudioRequest(expression: '猫', reading: 'ねこ'),
          ),
          throwsA(isA<RemoteLookupUnreachableError>()),
        );
        // 两个候选都真被尝试过，一个响应都没拿到。
        expect(requestedHosts, <String>['refused', 'slow']);
      },
    );

    test('a reachable candidate answering 404 means "no audio" (null), even '
        'when other candidates are transport-dead', () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = await _repo(
        db: db,
        urls: const <FushiClientUrl>[
          FushiClientUrl(url: 'http://dead:8765'),
          FushiClientUrl(url: 'http://alive:8765'),
        ],
      );
      final FushiRemoteLookupClient client = FushiRemoteLookupClient(
        repo: repo,
        httpClient: MockClient((http.Request request) async {
          if (request.url.host == 'dead') {
            throw const SocketException('Connection refused');
          }
          return http.Response('missing', 404);
        }),
      );

      final String? url = await client.lookupAudioUrl(
        WordAudioRequest(expression: '猫', reading: 'ねこ'),
      );

      // 拿到过 HTTP 响应 = 设备可达，绝不能抛 unreachable。
      expect(url, isNull);
    });

    test(
      '200 with an empty audio url is reachable-no-audio (null, no throw)',
      () async {
        final FushiDatabase db = _testDb();
        addTearDown(db.close);
        final SyncRepository repo = await _repo(
          db: db,
          urls: const <FushiClientUrl>[
            FushiClientUrl(url: 'http://alive:8765'),
          ],
        );
        final FushiRemoteLookupClient client = FushiRemoteLookupClient(
          repo: repo,
          httpClient: MockClient((http.Request request) async {
            return http.Response.bytes(
              utf8.encode(
                jsonEncode(<String, dynamic>{'type': 'audioResult', 'url': ''}),
              ),
              200,
              headers: const <String, String>{
                'content-type': 'application/json; charset=utf-8',
              },
            );
          }),
        );

        final String? url = await client.lookupAudioUrl(
          WordAudioRequest(expression: '猫', reading: 'ねこ'),
        );

        expect(url, isNull);
      },
    );

    test(
      'no paired candidates configured returns null instead of throwing',
      () async {
        final FushiDatabase db = _testDb();
        addTearDown(db.close);
        final SyncRepository repo = await _repo(
          db: db,
          urls: const <FushiClientUrl>[],
        );
        final FushiRemoteLookupClient client = FushiRemoteLookupClient(
          repo: repo,
          httpClient: MockClient((http.Request request) async {
            fail('no request should be issued without candidates');
          }),
        );

        final String? url = await client.lookupAudioUrl(
          WordAudioRequest(expression: '猫', reading: 'ねこ'),
        );

        // 未配对不是「设备不可达」：按无结果处理，不得触发上层冷却。
        expect(url, isNull);
      },
    );

    // BUG-1302 契约变更：词典路径此前是全仓唯一「拿到 allUnreachable 却不消费」
    // 的调用点（旧断言：全不可达 → 返回 null）。因为远端查词排在本地缓存之前，
    // 那等于配对设备离线时每次查词都白付一遍「3s × 候选数」，重复查同一个词也
    // 不例外——用户报的「某些机器上查词 4-5 秒」。现在与音频路径对称抛出，
    // 供 AppModel 计入失败冷却。
    test('dictionary lookup throws RemoteLookupUnreachableError when all '
        'candidates are transport-dead (BUG-1302)', () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = await _repo(
        db: db,
        urls: const <FushiClientUrl>[FushiClientUrl(url: 'http://dead:8765')],
      );
      final FushiRemoteLookupClient client = FushiRemoteLookupClient(
        repo: repo,
        httpClient: MockClient((http.Request request) async {
          throw const SocketException('Connection refused');
        }),
      );

      await expectLater(
        client.searchDictionary(term: '猫', wildcards: false, maximumTerms: 10),
        throwsA(isA<RemoteLookupUnreachableError>()),
      );
    });

    test('dictionary lookup on a reachable host with no match still returns '
        'null (no false cooldown)', () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = await _repo(
        db: db,
        urls: const <FushiClientUrl>[
          FushiClientUrl(url: 'http://dead:8765'),
          FushiClientUrl(url: 'http://alive:8765'),
        ],
      );
      final FushiRemoteLookupClient client = FushiRemoteLookupClient(
        repo: repo,
        httpClient: MockClient((http.Request request) async {
          if (request.url.host == 'dead') {
            throw const SocketException('Connection refused');
          }
          return http.Response('missing', 404);
        }),
      );

      final DictionarySearchResult? result = await client.searchDictionary(
        term: '猫',
        wildcards: false,
        maximumTerms: 10,
      );

      // 只要有一个候选给出过 HTTP 响应就是「设备活着」，绝不能抛 unreachable
      // ——否则设备在线但没这个词也会把远端查词打进冷却。
      expect(result, isNull);
    });

    test('dictionary lookup without paired candidates returns null instead of '
        'throwing', () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = await _repo(
        db: db,
        urls: const <FushiClientUrl>[],
      );
      final FushiRemoteLookupClient client = FushiRemoteLookupClient(
        repo: repo,
        httpClient: MockClient((http.Request request) async {
          fail('no request should be issued without candidates');
        }),
      );

      final DictionarySearchResult? result = await client.searchDictionary(
        term: '猫',
        wildcards: false,
        maximumTerms: 10,
      );

      // 未配对 ≠ 设备不可达：不得触发冷却（否则刚配好对的第一次查词被冷却窗吃掉）。
      expect(result, isNull);
    });
  });
}
