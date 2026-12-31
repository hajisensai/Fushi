import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:fushi_anki/src/anki_models.dart'
    show AnkiDuplicateScope, AnkiErrorCode;
import 'package:fushi_anki/src/ankiconnect/ankiconnect_service.dart';
import 'package:fushi_anki/src/mined_note_meta.dart';

// HBK-AUDIT-051: the AnkiConnect network IPC layer was untested — only model
// JSON round-trips were covered. These tests exercise the real request shaping
// (endpoint, JSON body, action/version=6 protocol envelope), response parsing,
// and error mapping. The service issues requests through package:http's
// top-level functions, so we intercept them with `runWithClient` + a
// `MockClient` (no real socket is opened) and record each request for assertion.

void main() {
  /// Runs [body] against an [AnkiConnectService] whose HTTP calls are served by
  /// a MockClient returning [status] + a JSON envelope `{result, error}` (or
  /// [rawBody] verbatim). Every issued request is appended to [sink].
  Future<T> withMock<T>(
    Future<T> Function(AnkiConnectService service) body, {
    required List<http.Request> sink,
    int status = 200,
    Object? result,
    Object? error,
    String? rawBody,
  }) {
    final String responseBody =
        rawBody ??
        jsonEncode(<String, Object?>{'result': result, 'error': error});
    final client = MockClient((http.Request request) async {
      sink.add(request);
      return http.Response(
        responseBody,
        status,
        headers: <String, String>{'content-type': 'application/json'},
      );
    });
    return body(
      AnkiConnectService(host: '127.0.0.1', port: 8765, client: client),
    );
  }

  Map<String, dynamic> bodyOf(http.Request request) =>
      jsonDecode(request.body) as Map<String, dynamic>;

  group('local media path capability', () {
    test('recognizes localhost and IPv4/IPv6 loopback', () {
      expect(ankiConnectHostIsLoopback('localhost'), isTrue);
      expect(ankiConnectHostIsLoopback('127.0.0.1'), isTrue);
      expect(ankiConnectHostIsLoopback('::1'), isTrue);
      expect(ankiConnectHostIsLoopback('[::1]'), isTrue);
    });

    test('does not expose local paths to a remote AnkiConnect host', () {
      expect(ankiConnectHostIsLoopback('192.0.2.10'), isFalse);
      expect(ankiConnectHostIsLoopback('anki.example.com'), isFalse);
    });
  });

  group('request envelope', () {
    test('posts to the configured host/port over http', () async {
      final issued = <http.Request>[];
      await withMock(
        (s) => s.getDeckNames(),
        sink: issued,
        result: const <String>[],
      );

      expect(issued.single.method, 'POST');
      final Uri url = issued.single.url;
      expect(url.scheme, 'http');
      expect(url.host, '127.0.0.1');
      expect(url.port, 8765);
    });

    test('preserves an explicitly configured HTTPS endpoint', () async {
      final issued = <http.Request>[];
      final client = MockClient((http.Request request) async {
        issued.add(request);
        return http.Response(
          jsonEncode(<String, Object?>{
            'result': const <String>[],
            'error': null,
          }),
          200,
        );
      });
      final service = AnkiConnectService(
        host: 'anki.example.com',
        port: 443,
        useHttps: true,
        client: client,
      );

      await service.getDeckNames();

      expect(issued.single.url.scheme, 'https');
      expect(issued.single.url.host, 'anki.example.com');
      expect(issued.single.url.port, 443);
    });

    test(
      'requests use a short connection to avoid stale pooled sockets',
      () async {
        final issued = <http.Request>[];
        await withMock(
          (s) => s.getDeckNames(),
          sink: issued,
          result: const <String>[],
        );

        expect(issued.single.headers['Connection'], 'close');
      },
    );

    test('every call carries action + version 6', () async {
      final issued = <http.Request>[];
      await withMock(
        (s) => s.getModelNames(),
        sink: issued,
        result: const <String>[],
      );

      final body = bodyOf(issued.single);
      expect(body['action'], 'modelNames');
      expect(body['version'], 6);
    });

    test('omits params when none are supplied', () async {
      final issued = <http.Request>[];
      await withMock(
        (s) => s.getDeckNames(),
        sink: issued,
        result: const <String>[],
      );
      expect(bodyOf(issued.single).containsKey('params'), isFalse);
    });

    test('includes params when supplied', () async {
      final issued = <http.Request>[];
      await withMock(
        (s) => s.getModelFields('Basic'),
        sink: issued,
        result: const <String>[],
      );
      final body = bodyOf(issued.single);
      expect(body['action'], 'modelFieldNames');
      expect(body['params'], <String, dynamic>{'modelName': 'Basic'});
    });
  });

  group('result parsing', () {
    test('getDeckNames returns the result list as strings', () async {
      final issued = <http.Request>[];
      final decks = await withMock(
        (s) => s.getDeckNames(),
        sink: issued,
        result: <String>['Default', '日本語'],
      );
      expect(decks, <String>['Default', '日本語']);
    });

    test('getModelFields returns the field list', () async {
      final issued = <http.Request>[];
      final fields = await withMock(
        (s) => s.getModelFields('Basic'),
        sink: issued,
        result: <String>['Front', 'Back', 'Reading'],
      );
      expect(fields, <String>['Front', 'Back', 'Reading']);
    });

    test('a list-typed action throws when the result is not a list', () async {
      final issued = <http.Request>[];
      expect(
        () => withMock(
          (s) => s.getDeckNames(),
          sink: issued,
          result: 'not a list',
        ),
        throwsA(isA<AnkiConnectException>()),
      );
    });
  });

  group('error mapping', () {
    test('non-200 HTTP status throws AnkiConnectException', () async {
      final issued = <http.Request>[];
      expect(
        () => withMock(
          (s) => s.getDeckNames(),
          sink: issued,
          status: 500,
          result: null,
        ),
        throwsA(
          isA<AnkiConnectException>().having(
            (e) => e.message,
            'message',
            contains('500'),
          ),
        ),
      );
    });

    test(
      'a non-null error field throws AnkiConnectException with its text',
      () async {
        final issued = <http.Request>[];
        expect(
          () => withMock(
            (s) => s.getModelNames(),
            sink: issued,
            error: 'collection is not available',
          ),
          throwsA(
            isA<AnkiConnectException>().having(
              (e) => e.message,
              'message',
              'collection is not available',
            ),
          ),
        );
      },
    );

    test('a non-JSON body throws AnkiConnectException', () async {
      final issued = <http.Request>[];
      expect(
        () => withMock(
          (s) => s.getDeckNames(),
          sink: issued,
          rawBody: 'not json at all',
        ),
        throwsA(isA<AnkiConnectException>()),
      );
    });

    test('checkConnection returns null when version succeeds', () async {
      final issued = <http.Request>[];
      expect(
        await withMock((s) => s.checkConnection(), sink: issued, result: 6),
        isNull,
      );
    });

    test('checkConnection surfaces the AnkiConnect error message', () async {
      // checkConnection wraps any non-socket/timeout/client failure (including
      // an AnkiConnect `error` field) as a "Cannot connect" message rather than
      // returning the raw text, but the underlying message is still included.
      final issued = <http.Request>[];
      final String? message = await withMock(
        (s) => s.checkConnection(),
        sink: issued,
        error: 'unauthorized',
      );
      expect(message, isNotNull);
      expect(message, contains('unauthorized'));
    });

    // BUG-5899：「要不要 key、key 对不对」由插件判，probe 把插件的回答原样分类。
    test('probe is Ok when the add-on accepts the request', () async {
      final issued = <http.Request>[];
      expect(
        await withMock((s) => s.probe(), sink: issued, result: 6),
        isA<AnkiConnectProbeOk>(),
      );
      expect(bodyOf(issued.single)['action'], 'version');
    });

    test('probe maps the add-on api key error to ApiKeyRejected', () async {
      final issued = <http.Request>[];
      expect(
        await withMock(
          (s) => s.probe(),
          sink: issued,
          error: kAnkiConnectApiKeyError,
        ),
        isA<AnkiConnectProbeApiKeyRejected>(),
      );
    });

    test('probe keeps other add-on errors as Failed with the text', () async {
      final issued = <http.Request>[];
      final AnkiConnectProbeResult result = await withMock(
        (s) => s.probe(),
        sink: issued,
        error: 'unauthorized',
      );
      expect(result, isA<AnkiConnectProbeFailed>());
      expect((result as AnkiConnectProbeFailed).message, 'unauthorized');
    });

    test('probe reports a transport failure as Failed', () async {
      final client = MockClient((http.Request request) async {
        throw http.ClientException('connection refused');
      });
      final AnkiConnectProbeResult result = await AnkiConnectService(
        host: '192.0.2.1',
        client: client,
      ).probe();
      expect(result, isA<AnkiConnectProbeFailed>());
      expect((result as AnkiConnectProbeFailed).message, isNotEmpty);
    });

    test('isAvailable is false when the server errors', () async {
      final issued = <http.Request>[];
      expect(
        await withMock((s) => s.isAvailable(), sink: issued, status: 500),
        isFalse,
      );
    });

    test('isAvailable is true when version succeeds', () async {
      final issued = <http.Request>[];
      expect(
        await withMock((s) => s.isAvailable(), sink: issued, result: 6),
        isTrue,
      );
    });
  });

  // findNotesByField 仍是「按字段名反查 note id」的实现（覆写目标 / 在 Anki 中打开
  // 用它拿 id）。BUG-1915 之后它**不再**用于查重——查重见 duplicatesForAdd。
  group('findNotesByField query shaping', () {
    test('builds a deck/field scoped findNotes query', () async {
      final issued = <http.Request>[];
      await withMock(
        (s) => s.findNotesByField(
          deckName: 'Mining',
          fieldName: 'Expression',
          fieldValue: '勉強',
        ),
        sink: issued,
        result: const <int>[],
      );
      final body = bodyOf(issued.single);
      expect(body['action'], 'findNotes');
      expect((body['params'] as Map)['query'], 'deck:"Mining" "Expression:勉強"');
    });

    test('escapes double quotes in the field value', () async {
      final issued = <http.Request>[];
      await withMock(
        (s) => s.findNotesByField(
          deckName: 'Mining',
          fieldName: 'Expression',
          fieldValue: 'a"b',
        ),
        sink: issued,
        result: const <int>[],
      );
      expect(
        (bodyOf(issued.single)['params'] as Map)['query'],
        r'deck:"Mining" "Expression:a\"b"',
      );
    });
  });

  group('duplicatesForAdd — 与 addNote 同源的查重（BUG-1915）', () {
    test('问的是 canAddNotesWithErrorDetail，不是 findNotes', () async {
      final issued = <http.Request>[];
      await withMock(
        (s) => s.duplicatesForAdd(<AnkiDuplicateProbe>[
          (
            deckName: 'Mining',
            modelName: 'Lapis',
            firstFieldName: 'Expression',
            firstFieldValue: 'たっぷり',
            scope: AnkiDuplicateScope.deck,
          ),
        ]),
        sink: issued,
        result: const <Map<String, Object?>>[
          <String, Object?>{'canAdd': true, 'error': null},
        ],
      );
      final body = bodyOf(issued.single);
      expect(body['action'], 'canAddNotesWithErrorDetail');
      final note =
          ((body['params'] as Map)['notes'] as List).single
              as Map<String, Object?>;
      expect(note['deckName'], 'Mining');
      expect(note['modelName'], 'Lapis');
      // 只发第一字段：Anki 的判重只看它，其余字段不影响判定。
      expect(note['fields'], <String, String>{'Expression': 'たっぷり'});
    });

    test('Anki 明说重复 → true', () async {
      final issued = <http.Request>[];
      final dup = await withMock(
        (s) => s.duplicatesForAdd(<AnkiDuplicateProbe>[
          (
            deckName: 'D',
            modelName: 'M',
            firstFieldName: 'F',
            firstFieldValue: 'v',
            scope: AnkiDuplicateScope.deck,
          ),
        ]),
        sink: issued,
        result: const <Map<String, Object?>>[
          <String, Object?>{
            'canAdd': false,
            'error': 'cannot create note because it is a duplicate',
          },
        ],
      );
      expect(dup, <bool?>[true]);
    });

    test('canAdd:true → false', () async {
      final issued = <http.Request>[];
      final dup = await withMock(
        (s) => s.duplicatesForAdd(<AnkiDuplicateProbe>[
          (
            deckName: 'D',
            modelName: 'M',
            firstFieldName: 'F',
            firstFieldValue: 'v',
            scope: AnkiDuplicateScope.deck,
          ),
        ]),
        sink: issued,
        result: const <Map<String, Object?>>[
          <String, Object?>{'canAdd': true, 'error': null},
        ],
      );
      expect(dup, <bool?>[false]);
    });

    test('canAdd:false 但原因不是重复（卡组过期等）→ false，不能画成已制卡', () async {
      final issued = <http.Request>[];
      final dup = await withMock(
        (s) => s.duplicatesForAdd(<AnkiDuplicateProbe>[
          (
            deckName: 'Gone',
            modelName: 'M',
            firstFieldName: 'F',
            firstFieldValue: 'v',
            scope: AnkiDuplicateScope.deck,
          ),
        ]),
        sink: issued,
        result: const <Map<String, Object?>>[
          <String, Object?>{
            'canAdd': false,
            'error': 'deck was not found: Gone',
          },
        ],
      );
      expect(dup, <bool?>[false]);
    });
  });

  group('addNote payload', () {
    test('wraps the note with deck/model/fields/tags and dup option', () async {
      final issued = <http.Request>[];
      final id = await withMock(
        (s) => s.addNote(
          deckName: 'Mining',
          modelName: 'Lapis',
          fields: <String, String>{'Expression': '勉強', 'Reading': 'べんきょう'},
          tags: <String>['fushi', 'mined'],
          allowDuplicate: true,
        ),
        sink: issued,
        result: 1234567890,
      );

      expect(id, 1234567890);
      final body = bodyOf(issued.single);
      expect(body['action'], 'addNote');
      final note = (body['params'] as Map)['note'] as Map;
      expect(note['deckName'], 'Mining');
      expect(note['modelName'], 'Lapis');
      expect(note['fields'], <String, dynamic>{
        'Expression': '勉強',
        'Reading': 'べんきょう',
      });
      expect(note['tags'], <String>['fushi', 'mined']);
      expect(note['options'], <String, dynamic>{
        'allowDuplicate': true,
        'duplicateScope': 'deck',
        'duplicateScopeOptions': <String, dynamic>{
          'deckName': 'Mining',
          'checkChildren': true,
          'checkAllModels': true,
        },
      });
    });

    test('defaults allowDuplicate to false', () async {
      final issued = <http.Request>[];
      await withMock(
        (s) => s.addNote(
          deckName: 'D',
          modelName: 'M',
          fields: const <String, String>{'F': 'v'},
        ),
        sink: issued,
        result: 1,
      );
      final note = (bodyOf(issued.single)['params'] as Map)['note'] as Map;
      expect(note['options'], <String, dynamic>{
        'allowDuplicate': false,
        'duplicateScope': 'deck',
        'duplicateScopeOptions': <String, dynamic>{
          'deckName': 'D',
          'checkChildren': true,
          'checkAllModels': true,
        },
      });
    });

    test('throws when addNote returns a null id with no error', () async {
      final issued = <http.Request>[];
      expect(
        () => withMock(
          (s) => s.addNote(
            deckName: 'D',
            modelName: 'M',
            fields: const <String, String>{'F': 'v'},
          ),
          sink: issued,
          result: null,
        ),
        throwsA(isA<AnkiConnectException>()),
      );
    });

    test('propagates an AnkiConnect error from addNote', () async {
      final issued = <http.Request>[];
      expect(
        () => withMock(
          (s) => s.addNote(
            deckName: 'D',
            modelName: 'M',
            fields: const <String, String>{'F': 'v'},
          ),
          sink: issued,
          error: 'cannot create note because it is a duplicate',
        ),
        throwsA(isA<AnkiConnectDuplicateException>()),
      );
    });
  });

  group('storeMediaFile payload', () {
    test('sends filename + base64 data', () async {
      final issued = <http.Request>[];
      await withMock(
        (s) => s.storeMediaFile(filename: 'fushi_audio_abc.mp3', data: 'QUJD'),
        sink: issued,
        result: 'fushi_audio_abc.mp3',
      );
      final body = bodyOf(issued.single);
      expect(body['action'], 'storeMediaFile');
      final params = body['params'] as Map;
      expect(params['filename'], 'fushi_audio_abc.mp3');
      expect(params['data'], 'QUJD');
    });

    test(
      'mediaFileExists uses an exact-name getMediaFilesNames query',
      () async {
        final issued = <http.Request>[];
        final bool exists = await withMock(
          (s) => s.mediaFileExists('fushi_cover_abc.gif'),
          sink: issued,
          result: <String>['fushi_cover_abc.gif', 'fushi_cover_abc.gif.bak'],
        );
        final body = bodyOf(issued.single);
        expect(body['action'], 'getMediaFilesNames');
        expect((body['params'] as Map)['pattern'], 'fushi_cover_abc.gif');
        expect(exists, isTrue);
      },
    );

    test(
      'mediaFileExists does not accept a neighbouring glob result',
      () async {
        final bool exists = await withMock(
          (s) => s.mediaFileExists('fushi_cover_abc.gif'),
          sink: <http.Request>[],
          result: <String>['fushi_cover_abc.gif.bak'],
        );
        expect(exists, isFalse);
      },
    );
  });

  group('api key', () {
    // AnkiConnect with `apiKey` configured rejects keyless requests with
    // "valid api key must be provided"; the service must thread the key into
    // every request body, and omit it entirely when none is configured.
    Future<Map<String, dynamic>> bodyWithApiKey(String apiKey) async {
      final issued = <http.Request>[];
      final client = MockClient((http.Request request) async {
        issued.add(request);
        return http.Response(
          jsonEncode(<String, Object?>{
            'result': const <String>[],
            'error': null,
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      await AnkiConnectService(
        host: '127.0.0.1',
        port: 8765,
        apiKey: apiKey,
        client: client,
      ).getDeckNames();
      return jsonDecode(issued.single.body) as Map<String, dynamic>;
    }

    test('includes the key field when an api key is configured', () async {
      final body = await bodyWithApiKey('s3cr3t');
      expect(body['key'], 's3cr3t');
    });

    test('omits the key field when no api key is configured', () async {
      final body = await bodyWithApiKey('');
      expect(body.containsKey('key'), isFalse);
    });
  });

  group('stale keep-alive connection', () {
    // BUG-065: AnkiConnect's minimal HTTP server closes idle keep-alive
    // connections. The persistent http.Client can hand a request a dead pooled
    // connection; the first use fails with a connection-drop error (Windows
    // errno=10053 "Write failed", POSIX "Connection reset"/"Broken pipe"), so
    // the user sees an instant failure instead of the 10s timeout. The symptom
    // was an instant "Cannot connect to AnkiConnect: ClientException with
    // SocketException: Write failed" on the *second* request of a fetch (the
    // first `version` probe succeeded). We retry idempotent actions once on a
    // fresh connection. BUG-091: addNote/createModel retry only on a
    // *pre-delivery write failure* ("Write failed"/"Broken pipe" — the request
    // never left the client, so no dup), but NOT on a response-phase reset
    // (which could have happened after Anki processed the request).

    /// A MockClient whose handler throws [exception] for the first [failTimes]
    /// attempts, then serves [okResult], counting every attempt.
    ({http.Client client, List<int> attempts}) flakyClient({
      required int failTimes,
      required Object exception,
      Object? okResult = const <String>['Default'],
    }) {
      final attempts = <int>[];
      final client = MockClient((http.Request request) async {
        attempts.add(1);
        if (attempts.length <= failTimes) {
          throw exception;
        }
        return http.Response(
          jsonEncode(<String, Object?>{'result': okResult, 'error': null}),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      return (client: client, attempts: attempts);
    }

    Future<T> run<T>(
      http.Client client,
      Future<T> Function(AnkiConnectService) body,
    ) {
      return body(
        AnkiConnectService(host: '127.0.0.1', port: 8765, client: client),
      );
    }

    test(
      'default transport tags a failed connection before HTTP delivery',
      () async {
        final ServerSocket reservation = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final int closedPort = reservation.port;
        await reservation.close();
        final AnkiConnectService service = AnkiConnectService(
          host: InternetAddress.loopbackIPv4.address,
          port: closedPort,
          timeout: const Duration(seconds: 1),
          connectionTimeout: const Duration(milliseconds: 200),
        );

        await expectLater(
          service.addNote(
            deckName: 'D',
            modelName: 'M',
            fields: const <String, String>{'F': 'v'},
          ),
          throwsA(
            isA<AnkiConnectPreDeliveryException>().having(
              (AnkiConnectPreDeliveryException e) => e.cause,
              'cause',
              isA<SocketException>(),
            ),
          ),
        );
      },
    );

    test('retries on errno-coded connection drop (osError path)', () async {
      // Mirrors package:http's _ClientSocketException: implements both
      // ClientException and SocketException, so the service reads osError. The
      // message is deliberately opaque to prove the errno (not the text) drives
      // the decision.
      final f = flakyClient(
        failTimes: 1,
        exception: _FakeClientSocketException(
          'opaque message',
          osError: const OSError('Connection aborted', 10053),
        ),
      );
      final decks = await run(f.client, (s) => s.getDeckNames());
      expect(f.attempts.length, 2, reason: 'initial attempt + one retry');
      expect(decks, <String>['Default']);
    });

    test('retries on message-only connection drop (text fallback)', () async {
      // A plain ClientException with no osError must still be recognised by its
      // message ("Write failed" — Windows errno=10053).
      final f = flakyClient(
        failTimes: 1,
        exception: http.ClientException(
          'ClientException with SocketException: Write failed '
          '(OS Error: ..., errno = 10053), address = localhost, port = 4392',
        ),
      );
      final decks = await run(f.client, (s) => s.getDeckNames());
      expect(f.attempts.length, 2);
      expect(decks, <String>['Default']);
    });

    test('retries a "Connection reset" drop for idempotent reads', () async {
      final f = flakyClient(
        failTimes: 1,
        exception: http.ClientException('Connection reset by peer'),
      );
      final decks = await run(f.client, (s) => s.getDeckNames());
      expect(f.attempts.length, 2);
      expect(decks, <String>['Default']);
    });

    test('gives up after exactly one retry (does not loop)', () async {
      final f = flakyClient(
        failTimes: 99,
        exception: http.ClientException('Write failed (errno = 10053)'),
      );
      await expectLater(
        run(f.client, (s) => s.getDeckNames()),
        throwsA(isA<http.ClientException>()),
      );
      expect(
        f.attempts.length,
        2,
        reason: 'initial + one retry, then surfaces',
      );
    });

    test('does NOT retry a non-connection-drop client error', () async {
      // "Connection closed before full header" / unrelated failures are not
      // connection drops; a retry would not help, so surface immediately.
      final f = flakyClient(
        failTimes: 99,
        exception: http.ClientException(
          'Connection closed before full header was received',
        ),
      );
      await expectLater(
        run(f.client, (s) => s.getDeckNames()),
        throwsA(isA<http.ClientException>()),
      );
      expect(f.attempts.length, 1);
    });

    test('retries addNote on a transport-tagged pre-delivery failure', () async {
      // A phase-aware transport may tag a failure before it starts the request
      // stream. The tag, not "Write failed" text or errno, makes one retry safe.
      final f = flakyClient(
        failTimes: 1,
        exception: AnkiConnectPreDeliveryException(
          'write failed before the request started',
          Uri.parse('http://127.0.0.1:8765'),
          const SocketException('Write failed'),
        ),
        okResult: 555,
      );
      final int? id = await run(
        f.client,
        (s) => s.addNote(
          deckName: 'D',
          modelName: 'M',
          fields: const <String, String>{'F': 'v'},
        ),
      );
      expect(f.attempts.length, 2, reason: 'initial write fails + one retry');
      expect(id, 555);
    });

    test(
      'pre-delivery connection timeout retries safely, then surfaces',
      () async {
        final f = flakyClient(
          failTimes: 99,
          exception: AnkiConnectPreDeliveryException(
            'connection establishment timed out',
            Uri.parse('http://127.0.0.1:8765'),
            TimeoutException('connect deadline exceeded'),
          ),
        );
        await expectLater(
          run(
            f.client,
            (s) => s.addNote(
              deckName: 'D',
              modelName: 'M',
              fields: const <String, String>{'F': 'v'},
            ),
          ),
          throwsA(
            isA<AnkiConnectPreDeliveryException>().having(
              (AnkiConnectPreDeliveryException e) => e.cause,
              'cause',
              isA<TimeoutException>(),
            ),
          ),
        );
        expect(
          f.attempts.length,
          2,
          reason: 'connect timeout is pre-delivery, so one retry is safe',
        );
      },
    );

    test(
      'delivery-ambiguous addNote timeout is commit-unknown, no retry',
      () async {
        final f = flakyClient(
          failTimes: 99,
          exception: TimeoutException('response deadline exceeded'),
        );
        await expectLater(
          run(
            f.client,
            (s) => s.addNote(
              deckName: 'D',
              modelName: 'M',
              fields: const <String, String>{'F': 'v'},
            ),
          ),
          throwsA(
            isA<AnkiConnectCommitUnknownException>()
                .having((e) => e.action, 'action', 'addNote')
                .having((e) => e.cause, 'cause', isA<TimeoutException>()),
          ),
        );
        expect(
          f.attempts.length,
          1,
          reason: 'an overall response timeout may follow a committed addNote',
        );
      },
    );

    test(
      'delivered-body socket timeout is commit-unknown despite connect text',
      () async {
        final _DrainThenSocketTimeoutClient client =
            _DrainThenSocketTimeoutClient();
        await expectLater(
          run(
            client,
            (s) => s.addNote(
              deckName: 'D',
              modelName: 'M',
              fields: const <String, String>{'F': 'v'},
            ),
          ),
          throwsA(
            isA<AnkiConnectCommitUnknownException>()
                .having((e) => e.action, 'action', 'addNote')
                .having(
                  (e) => e.cause,
                  'cause',
                  isA<_FakeClientSocketException>(),
                ),
          ),
        );
        expect(
          client.attempts,
          1,
          reason: 'public socket type/text/errno cannot prove pre-delivery',
        );
      },
    );

    test(
      'delivered-body plain ClientException text is commit-unknown',
      () async {
        final _DrainThenPlainClientTimeoutClient client =
            _DrainThenPlainClientTimeoutClient();
        await expectLater(
          run(
            client,
            (s) => s.addNote(
              deckName: 'D',
              modelName: 'M',
              fields: const <String, String>{'F': 'v'},
            ),
          ),
          throwsA(
            isA<AnkiConnectCommitUnknownException>()
                .having((e) => e.action, 'action', 'addNote')
                .having((e) => e.cause, 'cause', isA<http.ClientException>()),
          ),
        );
        expect(
          client.attempts,
          1,
          reason: 'ClientException text cannot prove a connect-phase failure',
        );
      },
    );

    test('delivered-body bare SocketException is commit-unknown', () async {
      final _DrainThenBareSocketTimeoutClient client =
          _DrainThenBareSocketTimeoutClient();
      await expectLater(
        run(
          client,
          (s) => s.addNote(
            deckName: 'D',
            modelName: 'M',
            fields: const <String, String>{'F': 'v'},
          ),
        ),
        throwsA(
          isA<AnkiConnectCommitUnknownException>()
              .having((e) => e.action, 'action', 'addNote')
              .having((e) => e.cause, 'cause', isA<SocketException>()),
        ),
      );
      expect(
        client.attempts,
        1,
        reason: 'a bare socket type/text/errno cannot prove pre-delivery',
      );
    });

    final List<(String, Object)> taggedRetryResponseFailures =
        <(String, Object)>[
          (
            'bare SocketException',
            const SocketException(
              'Connection timed out',
              osError: OSError('Connection timed out', 10060),
            ),
          ),
          (
            'bare TimeoutException',
            TimeoutException('response deadline exceeded'),
          ),
          (
            'plain ClientException with connect text',
            http.ClientException('Connection timed out'),
          ),
          (
            'ClientException+SocketException with connect text and errno',
            _FakeClientSocketException(
              'Connection timed out',
              osError: const OSError('Connection timed out', 10060),
            ),
          ),
        ];
    for (final (String label, Object failure) in taggedRetryResponseFailures) {
      test('tagged first failure then $label is commit-unknown', () async {
        final _TaggedThenAmbiguousFailureClient client =
            _TaggedThenAmbiguousFailureClient(failure);
        await expectLater(
          run(
            client,
            (s) => s.addNote(
              deckName: 'D',
              modelName: 'M',
              fields: const <String, String>{'F': 'v'},
            ),
          ),
          throwsA(
            isA<AnkiConnectCommitUnknownException>()
                .having((e) => e.action, 'action', 'addNote')
                .having((e) => e.cause, 'cause', same(failure)),
          ),
        );
        expect(
          client.attempts,
          2,
          reason: 'only the tagged first failure is safe to retry',
        );
      });
    }

    test(
      'classifies response-phase addNote reset as unknown commit without retry',
      () async {
        // A "Connection reset" without a write signature could mean the write
        // succeeded and Anki already created the note before the read dropped —
        // re-sending could duplicate. Must not retry; callers need to reconcile
        // against Anki instead of treating this as an ordinary failure.
        final f = flakyClient(
          failTimes: 99,
          exception: http.ClientException('Connection reset by peer'),
        );
        await expectLater(
          run(
            f.client,
            (s) => s.addNote(
              deckName: 'D',
              modelName: 'M',
              fields: const <String, String>{'F': 'v'},
            ),
          ),
          throwsA(
            isA<AnkiConnectCommitUnknownException>().having(
              (e) => e.action,
              'action',
              'addNote',
            ),
          ),
        );
        expect(
          f.attempts.length,
          1,
          reason: 'response-phase drop on addNote is never blindly retried',
        );
      },
    );

    test(
      'retries the idempotent storeMediaFile on a connection drop',
      () async {
        // storeMediaFile overwrites by filename — re-sending is harmless, so it
        // is retried like the read actions.
        final f = flakyClient(
          failTimes: 1,
          exception: http.ClientException('Broken pipe'),
          okResult: 'fushi_audio_abc.mp3',
        );
        await run(
          f.client,
          (s) =>
              s.storeMediaFile(filename: 'fushi_audio_abc.mp3', data: 'QUJD'),
        );
        expect(f.attempts.length, 2);
      },
    );
  });

  group('BUG-6962: default transport HTTPS / TLS', () {
    late HttpServer tlsServer;
    late String leafCertPem;
    late List<int> rootCertBytes;

    setUpAll(() async {
      final String chainPem = _readNetTrustFixture('server_chain.pem');
      leafCertPem =
          '${chainPem.split('-----END CERTIFICATE-----').first}'
          '-----END CERTIFICATE-----\n';
      final List<int> keyBytes = utf8.encode(
        _readNetTrustFixture('leaf_key.pem'),
      );
      rootCertBytes = utf8.encode(_readNetTrustFixture('root.pem'));
      final SecurityContext serverContext = SecurityContext()
        ..useCertificateChainBytes(utf8.encode(chainPem))
        ..usePrivateKeyBytes(keyBytes);
      tlsServer = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        serverContext,
      );
      tlsServer.listen((HttpRequest req) async {
        final String raw = await utf8.decoder.bind(req).join();
        final Map<String, dynamic> decoded =
            jsonDecode(raw) as Map<String, dynamic>;
        final Object? result = switch (decoded['action']) {
          'version' => 6,
          'deckNames' => <String>['Default', '日本語'],
          'addNote' => 4242,
          _ => null,
        };
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode(<String, Object?>{'result': result, 'error': null}),
          );
        await req.response.close();
      });
    });

    tearDownAll(() async {
      await tlsServer.close(force: true);
    });

    test(
      'direct HTTPS upgrades to SecureSocket and completes JSON-RPC calls',
      () async {
        String? verifiedHost;
        int? verifiedPort;
        final AnkiConnectService service = AnkiConnectService(
          host: 'localhost',
          port: tlsServer.port,
          useHttps: true,
          securityContext: SecurityContext(withTrustedRoots: false),
          badCertificateCallback:
              (X509Certificate cert, String host, int port) {
                verifiedHost = host;
                verifiedPort = port;
                return cert.pem.trim() == leafCertPem.trim();
              },
        );

        expect(await service.checkConnection(), isNull);
        expect(await service.getDeckNames(), <String>['Default', '日本語']);
        expect(
          await service.addNote(
            deckName: 'Default',
            modelName: 'Basic',
            fields: const <String, String>{'Front': '勉強'},
          ),
          4242,
        );
        expect(verifiedHost, 'localhost');
        expect(verifiedPort, tlsServer.port);
      },
    );

    test(
      'direct HTTPS verifies against trusted root in SecurityContext without badCertificateCallback',
      () async {
        final SecurityContext clientContext = SecurityContext(
          withTrustedRoots: false,
        )..setTrustedCertificatesBytes(rootCertBytes);
        final AnkiConnectService service = AnkiConnectService(
          host: 'localhost',
          port: tlsServer.port,
          useHttps: true,
          securityContext: clientContext,
        );

        expect(await service.checkConnection(), isNull);
        expect(await service.getDeckNames(), <String>['Default', '日本語']);
      },
      // BUG-6408：macOS 上 SecurityContext 追加的信任根不生效，同 app_tls_trust_test。
      skip: Platform.isMacOS ? 'BUG-6408：macOS 上追加的信任根不生效' : null,
    );

    test(
      'HTTPS through HTTP CONNECT proxy keeps proxy socket plain for HttpClient tunnel upgrade',
      () async {
        final ServerSocket proxy = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        String? connectLine;
        proxy.listen((Socket client) async {
          final StreamIterator<List<int>> it = StreamIterator<List<int>>(
            client,
          );
          if (!await it.moveNext()) return;
          final String header = utf8.decode(it.current, allowMalformed: true);
          connectLine = header.split('\r\n').first;
          if (!header.startsWith('CONNECT ')) {
            client.destroy();
            return;
          }
          final List<String> hostPort = header.split(' ')[1].split(':');
          final Socket upstream = await Socket.connect(
            hostPort[0],
            int.parse(hostPort[1]),
          );
          client.write('HTTP/1.1 200 Connection Established\r\n\r\n');
          await client.flush();
          upstream.listen(
            client.add,
            onDone: client.destroy,
            onError: (_) => client.destroy(),
          );
          unawaited(
            Future<void>(() async {
              try {
                while (await it.moveNext()) {
                  upstream.add(it.current);
                }
              } catch (_) {}
              upstream.destroy();
            }),
          );
        });
        addTearDown(() => proxy.close());

        final List<String> decks =
            await HttpOverrides.runZoned<Future<List<String>>>(
              () {
                final AnkiConnectService service = AnkiConnectService(
                  host: 'localhost',
                  port: tlsServer.port,
                  useHttps: true,
                  securityContext: SecurityContext(withTrustedRoots: false),
                  badCertificateCallback:
                      (X509Certificate cert, String host, int port) =>
                          host == 'localhost' &&
                          port == tlsServer.port &&
                          cert.pem.trim() == leafCertPem.trim(),
                );
                return service.getDeckNames();
              },
              findProxyFromEnvironment: (_, _) =>
                  'PROXY 127.0.0.1:${proxy.port}',
            );

        expect(connectLine, 'CONNECT localhost:${tlsServer.port} HTTP/1.1');
        expect(decks, <String>['Default', '日本語']);
      },
    );

    test(
      'untrusted HTTPS certificate fails pre-delivery as tlsError without retrying or commit-unknown',
      () async {
        final ServerSocket counter = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        int connections = 0;
        counter.listen((Socket client) async {
          connections += 1;
          final Socket upstream = await Socket.connect(
            InternetAddress.loopbackIPv4,
            tlsServer.port,
          );
          client.listen(
            upstream.add,
            onDone: upstream.destroy,
            onError: (_) => upstream.destroy(),
          );
          upstream.listen(
            client.add,
            onDone: client.destroy,
            onError: (_) => client.destroy(),
          );
        });
        addTearDown(() => counter.close());

        final AnkiConnectService service = AnkiConnectService(
          host: 'localhost',
          port: counter.port,
          useHttps: true,
          securityContext: SecurityContext(withTrustedRoots: false),
        );

        await expectLater(
          service.getDeckNames(),
          throwsA(
            isA<AnkiConnectPreDeliveryException>()
                .having(
                  (AnkiConnectPreDeliveryException e) => e.cause,
                  'cause',
                  isA<TlsException>(),
                )
                .having(
                  classifyAnkiConnectError,
                  'errorCode',
                  AnkiErrorCode.tlsError,
                ),
          ),
        );
        expect(
          connections,
          1,
          reason: 'deterministic TLS certificate error must not retry',
        );

        connections = 0;
        await expectLater(
          service.addNote(
            deckName: 'Default',
            modelName: 'Basic',
            fields: const <String, String>{'Front': '勉強'},
          ),
          throwsA(
            isA<AnkiConnectPreDeliveryException>().having(
              (AnkiConnectPreDeliveryException e) => e.cause,
              'cause',
              isA<TlsException>(),
            ),
          ),
        );
        expect(
          connections,
          1,
          reason: 'addNote TLS failure is pre-delivery and must not retry',
        );

        final String? hint = await service.checkConnection();
        expect(hint, isNotNull);
        expect(hint, contains('TLS/HTTPS'));
        expect(hint, isNot(contains('Anki Desktop running')));
      },
    );

    test(
      'TLS handshake tarpit stays bounded by connectionTimeout as pre-delivery (not commit-unknown)',
      () async {
        final ServerSocket tarpit = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final List<Socket> accepted = <Socket>[];
        tarpit.listen(accepted.add);
        addTearDown(() async {
          for (final Socket s in accepted) {
            s.destroy();
          }
          await tarpit.close();
        });

        final Stopwatch sw = Stopwatch()..start();
        final AnkiConnectService service = AnkiConnectService(
          host: 'localhost',
          port: tarpit.port,
          useHttps: true,
          timeout: const Duration(seconds: 5),
          connectionTimeout: const Duration(milliseconds: 250),
        );

        await expectLater(
          service.addNote(
            deckName: 'Default',
            modelName: 'Basic',
            fields: const <String, String>{'Front': '勉強'},
          ),
          throwsA(
            isA<AnkiConnectPreDeliveryException>().having(
              (AnkiConnectPreDeliveryException e) => e.cause,
              'cause',
              isA<TimeoutException>(),
            ),
          ),
        );
        sw.stop();
        // Initial attempt + 1 pre-delivery retry = ~500ms, well under the 5s
        // response timeout (SecureSocket.connect's timeout would have hung).
        expect(sw.elapsedMilliseconds, lessThan(2500));
      },
    );
  });

  test('noteMeta：标签来自 notesInfo，牌组来自 getDecks', () async {
    final List<String> actions = <String>[];
    AnkiConnectService service({required bool exists}) => AnkiConnectService(
      host: '127.0.0.1',
      port: 8765,
      client: MockClient((http.Request request) async {
        final Map<String, dynamic> body = bodyOf(request);
        actions.add(body['action'] as String);
        final Object? result = switch (body['action']) {
          'notesInfo' => <Object?>[
            exists
                ? <String, Object?>{
                    'noteId': 7,
                    'modelName': 'Lapis',
                    'tags': <String>['fushi', '小说'],
                    'cards': <int>[70, 71],
                    'fields': <String, Object?>{},
                  }
                : <String, Object?>{},
          ],
          'getDecks' => <String, Object?>{
            '日语::词': <int>[70],
            '日语::句': <int>[71],
          },
          _ => null,
        };
        return http.Response(
          jsonEncode(<String, Object?>{'result': result, 'error': null}),
          200,
          headers: <String, String>{
            'content-type': 'application/json; charset=utf-8',
          },
        );
      }),
    );
    final MinedNoteMeta? meta = await service(exists: true).noteMeta(7);
    expect(meta!.noteTypeName, 'Lapis');
    expect(meta.tags, <String>['fushi', '小说']);
    expect(meta.deckNames, <String>['日语::句', '日语::词']);
    expect(actions, <String>['notesInfo', 'getDecks']);
    expect(await service(exists: false).noteMeta(7), isNull);
  });
}

String _readNetTrustFixture(String name) {
  for (final String path in <String>[
    '../fushi_net_trust/test/fixtures/$name',
    'packages/fushi_net_trust/test/fixtures/$name',
  ]) {
    final File file = File(path);
    if (file.existsSync()) return file.readAsStringSync();
  }
  throw StateError('Missing fushi_net_trust test fixture: $name');
}

/// Stand-in for package:http's private `_ClientSocketException`, which
/// implements both [http.ClientException] and [SocketException] (so callers can
/// read [osError]). Used to exercise the errno-based retry decision.
class _FakeClientSocketException
    implements http.ClientException, SocketException {
  _FakeClientSocketException(this.message, {this.osError});

  @override
  final String message;
  @override
  final OSError? osError;
  @override
  final Uri? uri = null;
  @override
  final InternetAddress? address = null;
  @override
  final int? port = null;

  @override
  String toString() =>
      'ClientException with SocketException: $message'
      '${osError != null ? ' ($osError)' : ''}';
}

class _DrainThenSocketTimeoutClient extends http.BaseClient {
  int attempts = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    attempts += 1;
    await request.finalize().drain<void>();
    throw _FakeClientSocketException(
      'Connection timed out',
      osError: const OSError('Connection timed out', 10060),
    );
  }
}

class _DrainThenPlainClientTimeoutClient extends http.BaseClient {
  int attempts = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    attempts += 1;
    await request.finalize().drain<void>();
    throw http.ClientException('Connection timed out', request.url);
  }
}

class _DrainThenBareSocketTimeoutClient extends http.BaseClient {
  int attempts = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    attempts += 1;
    await request.finalize().drain<void>();
    throw const SocketException(
      'Connection timed out',
      osError: OSError('Connection timed out', 10060),
    );
  }
}

class _TaggedThenAmbiguousFailureClient extends http.BaseClient {
  _TaggedThenAmbiguousFailureClient(this.secondFailure);

  final Object secondFailure;
  int attempts = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    attempts += 1;
    if (attempts == 1) {
      throw AnkiConnectPreDeliveryException(
        'connection failed before request delivery',
        request.url,
        TimeoutException('connect deadline exceeded'),
      );
    }
    await request.finalize().drain<void>();
    throw secondFailure;
  }
}
