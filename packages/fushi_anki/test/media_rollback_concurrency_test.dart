import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart' show NativeLibraryUnavailableError;
import 'package:http/http.dart' as http;

import 'support/per_item_multi.dart';

AnkiSettings _settings({String? audioMapping}) => AnkiSettings(
  selectedDeckId: 1,
  selectedNoteTypeId: 2,
  availableDecks: const <AnkiDeck>[AnkiDeck(id: 1, name: 'Mining')],
  availableNoteTypes: <AnkiNoteType>[
    AnkiNoteType(
      id: 2,
      name: 'Fushi',
      fields: <String>[
        'Expression',
        if (audioMapping != null) 'Audio',
        if (audioMapping == null) 'Picture',
      ],
    ),
  ],
  fieldMappings: <String, String>{
    'Expression': '{expression}',
    if (audioMapping != null) 'Audio': audioMapping,
    if (audioMapping == null) 'Picture': '{card-image}',
  },
  allowDupes: true,
);

class _Repository extends AnkiConnectRepository {
  _Repository(this.settings, AnkiConnectService service)
    : super(service: service);

  final AnkiSettings settings;

  @override
  Future<AnkiSettings> loadSettings() async => settings;
}

class _AddNotePhaseClient extends http.BaseClient {
  _AddNotePhaseClient({
    this.responsePhaseSocketTimeout = false,
    this.responsePhaseBareSocketTimeout = false,
    this.taggedSecondFailure,
  });

  final bool responsePhaseSocketTimeout;
  final bool responsePhaseBareSocketTimeout;
  final Object? taggedSecondFailure;
  final Set<String> media = <String>{};
  final List<String> stored = <String>[];
  final List<String> deleted = <String>[];
  int addRequests = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    bool requestDelivered = false;
    final String rawBody;
    if (request is http.Request) {
      rawBody = request.body;
    } else {
      rawBody = await utf8.decoder.bind(request.finalize()).join();
      requestDelivered = true;
    }
    final Map<String, dynamic> body = Map<String, dynamic>.from(
      jsonDecode(rawBody) as Map,
    );
    final String action = body['action'].toString();

    if (action == 'addNote') {
      addRequests += 1;
      if (responsePhaseSocketTimeout) {
        if (!requestDelivered) {
          await request.finalize().drain<void>();
        }
        throw _ResponsePhaseSocketTimeoutException();
      }
      if (responsePhaseBareSocketTimeout ||
          (taggedSecondFailure != null && addRequests == 2)) {
        if (!requestDelivered) {
          await request.finalize().drain<void>();
        }
        if (taggedSecondFailure != null) {
          throw taggedSecondFailure!;
        }
        throw const SocketException(
          'Connection timed out',
          osError: OSError('Connection timed out', 10060),
        );
      }
      throw AnkiConnectPreDeliveryException(
        'connection failed before request delivery',
        request.url,
        TimeoutException('connect deadline exceeded'),
      );
    }
    final Map<String, Object?> reply = answerAnkiRequest(body, (
      String action,
      Map<String, dynamic> params,
    ) {
      switch (action) {
        case 'getMediaFilesNames':
          return media.toList();
        case 'storeMediaFile':
          final String filename = params['filename'].toString();
          stored.add(filename);
          media.add(filename);
          return filename;
        case 'deleteMediaFile':
          final String filename = params['filename'].toString();
          deleted.add(filename);
          media.remove(filename);
          return filename;
      }
      return null;
    });

    if (!requestDelivered) {
      await request.finalize().drain<void>();
    }
    final List<int> responseBytes = utf8.encode(jsonEncode(reply));
    return http.StreamedResponse(
      Stream<List<int>>.value(responseBytes),
      200,
      headers: <String, String>{'content-type': 'application/json'},
    );
  }
}

class _ResponsePhaseSocketTimeoutException
    implements http.ClientException, SocketException {
  @override
  final String message = 'Connection timed out';
  @override
  final OSError osError = const OSError('Connection timed out', 10060);
  @override
  final Uri? uri = null;
  @override
  final InternetAddress? address = null;
  @override
  final int? port = null;
}

class _ConcurrentSameHashService extends AnkiConnectService with PerItemMulti {
  /// 拍板台 pr5240a：制卡 / 按句柄操作前问当前 profile；不覆写就打真 localhost:8765。
  @override
  Future<String> activeProfile() async => 'User 1';
  final Completer<void> _bothChecked = Completer<void>();
  final Set<String> media = <String>{};
  final List<String> deleted = <String>[];
  int checks = 0;
  int stores = 0;
  int notes = 0;

  @override
  Future<bool> mediaFileExists(String filename) async {
    checks += 1;
    if (checks == 2) _bothChecked.complete();
    await _bothChecked.future;
    return false;
  }

  @override
  Future<void> storeMediaFile({
    required String filename,
    String? data,
    String? path,
  }) async {
    stores += 1;
    media.add(filename);
    if (stores == 2) {
      throw TimeoutException('second transaction lost its write response');
    }
  }

  @override
  Future<void> deleteMediaFile(String filename) async {
    deleted.add(filename);
    media.remove(filename);
  }

  @override
  Future<int?> addNote({
    required String deckName,
    required String modelName,
    required Map<String, String> fields,
    List<String>? tags,
    Map<String, String>? mediaFiles,
    bool allowDuplicate = false,
    AnkiDuplicateScope duplicateScope = AnkiDuplicateScope.deck,
  }) async {
    notes += 1;
    return notes;
  }
}

class _RemoteAudioCleanupRetryService extends AnkiConnectService
    with PerItemMulti {
  /// 拍板台 pr5240a：制卡 / 按句柄操作前问当前 profile；不覆写就打真 localhost:8765。
  @override
  Future<String> activeProfile() async => 'User 1';
  final Set<String> media = <String>{};
  int deleteAttempts = 0;
  int notes = 0;

  @override
  Future<bool> mediaFileExists(String filename) async => false;

  @override
  Future<void> storeMediaFile({
    required String filename,
    String? data,
    String? path,
  }) async {
    media.add(filename);
    throw TimeoutException('store committed but its response was lost');
  }

  @override
  Future<void> deleteMediaFile(String filename) async {
    deleteAttempts += 1;
    if (deleteAttempts == 1) {
      throw TimeoutException('first cleanup attempt was lost');
    }
    media.remove(filename);
  }

  @override
  Future<int?> addNote({
    required String deckName,
    required String modelName,
    required Map<String, String> fields,
    List<String>? tags,
    Map<String, String>? mediaFiles,
    bool allowDuplicate = false,
    AnkiDuplicateScope duplicateScope = AnkiDuplicateScope.deck,
  }) async {
    notes += 1;
    return notes;
  }
}

/// 两个文件都写进了 Anki，然后本机的原生库加载不了。
class _NativeLibraryMissingService extends _TerminalAddNoteService {
  _NativeLibraryMissingService() : super(result: _AddNoteResult.knownFailure);

  @override
  Future<void> storeMediaFile({
    required String filename,
    String? data,
    String? path,
  }) async {
    await super.storeMediaFile(filename: filename, data: data, path: path);
    throw NativeLibraryUnavailableError('fushi_compute', 'not found');
  }
}

enum _AddNoteResult { duplicate, knownFailure, commitUnknown }

class _TerminalAddNoteService extends AnkiConnectService with PerItemMulti {
  /// 拍板台 pr5240a：制卡 / 按句柄操作前问当前 profile；不覆写就打真 localhost:8765。
  @override
  Future<String> activeProfile() async => 'User 1';
  _TerminalAddNoteService({required this.result, this.preexisting = false});

  final _AddNoteResult result;
  final bool preexisting;
  final Set<String> media = <String>{};
  final List<String> stored = <String>[];
  final List<String> deleted = <String>[];
  int addAttempts = 0;

  @override
  Future<bool> mediaFileExists(String filename) async => preexisting;

  @override
  Future<void> storeMediaFile({
    required String filename,
    String? data,
    String? path,
  }) async {
    stored.add(filename);
    media.add(filename);
  }

  @override
  Future<void> deleteMediaFile(String filename) async {
    deleted.add(filename);
    media.remove(filename);
  }

  @override
  Future<int?> addNote({
    required String deckName,
    required String modelName,
    required Map<String, String> fields,
    List<String>? tags,
    Map<String, String>? mediaFiles,
    bool allowDuplicate = false,
    AnkiDuplicateScope duplicateScope = AnkiDuplicateScope.deck,
  }) async {
    addAttempts += 1;
    switch (result) {
      case _AddNoteResult.duplicate:
        throw AnkiConnectDuplicateException('explicit duplicate');
      case _AddNoteResult.knownFailure:
        throw AnkiConnectException('known addNote rejection');
      case _AddNoteResult.commitUnknown:
        throw AnkiConnectCommitUnknownException(
          'addNote',
          http.ClientException('response reset after request delivery'),
        );
    }
  }
}

class _PeerCommitDuplicateService extends AnkiConnectService with PerItemMulti {
  /// 拍板台 pr5240a：制卡 / 按句柄操作前问当前 profile；不覆写就打真 localhost:8765。
  @override
  Future<String> activeProfile() async => 'User 1';
  final Completer<void> _bothChecked = Completer<void>();
  final Set<String> media = <String>{};
  final List<String> deleted = <String>[];
  int checks = 0;
  int addAttempts = 0;

  @override
  Future<bool> mediaFileExists(String filename) async {
    checks += 1;
    if (checks == 2) _bothChecked.complete();
    await _bothChecked.future;
    return false;
  }

  @override
  Future<void> storeMediaFile({
    required String filename,
    String? data,
    String? path,
  }) async {
    media.add(filename);
  }

  @override
  Future<void> deleteMediaFile(String filename) async {
    deleted.add(filename);
    media.remove(filename);
  }

  @override
  Future<int?> addNote({
    required String deckName,
    required String modelName,
    required Map<String, String> fields,
    List<String>? tags,
    Map<String, String>? mediaFiles,
    bool allowDuplicate = false,
    AnkiDuplicateScope duplicateScope = AnkiDuplicateScope.deck,
  }) async {
    addAttempts += 1;
    if (addAttempts == 1) return 101;
    await Future<void>.delayed(Duration.zero);
    throw AnkiConnectDuplicateException('peer duplicate');
  }
}

void main() {
  late Directory tempDirectory;
  late File cover;
  late File audio;

  setUp(() {
    tempDirectory = Directory.systemTemp.createTempSync(
      'anki-media-rollback-race',
    );
    cover = File('${tempDirectory.path}/same.gif')
      ..writeAsBytesSync(<int>[
        0x47,
        0x49,
        0x46,
        0x38,
        0x39,
        0x61,
        0x01,
        0x00,
        0x01,
        0x00,
      ]);
    audio = File('${tempDirectory.path}/word.aac')
      ..writeAsBytesSync(<int>[0x41, 0x44, 0x54, 0x53]);
  });

  tearDown(() {
    if (tempDirectory.existsSync()) {
      tempDirectory.deleteSync(recursive: true);
    }
  });

  test(
    'failed concurrent note cannot delete shared hash committed by peer',
    () async {
      final _ConcurrentSameHashService service = _ConcurrentSameHashService();
      final _Repository first = _Repository(_settings(), service);
      final _Repository second = _Repository(_settings(), service);

      final List<MineOutcome> outcomes =
          await Future.wait(<Future<MineOutcome>>[
            first.mineEntry(
              rawPayloadJson: '{"expression":"first"}',
              context: AnkiMiningContext(sentence: '', coverPath: cover.path),
            ),
            second.mineEntry(
              rawPayloadJson: '{"expression":"second"}',
              context: AnkiMiningContext(sentence: '', coverPath: cover.path),
            ),
          ]);

      expect(
        outcomes.where(
          (MineOutcome outcome) => outcome.result == MineResult.success,
        ),
        hasLength(1),
      );
      expect(service.notes, 1);
      expect(
        service.media,
        isNotEmpty,
        reason: 'the successful peer note still references this hash media',
      );
      expect(
        service.deleted,
        isEmpty,
        reason: 'a committed peer lease permanently protects the shared file',
      );
    },
  );

  test(
    'remote-audio warning retries cleanup retained after lost response',
    () async {
      final _RemoteAudioCleanupRetryService service =
          _RemoteAudioCleanupRetryService();
      final _Repository repository = _Repository(
        _settings(audioMapping: '{audio}'),
        service,
      );

      final MineOutcome outcome = await repository.mineEntry(
        rawPayloadJson:
            '{"expression":"audio","audio":"${audio.uri.toString()}"}',
        context: const AnkiMiningContext(sentence: ''),
      );

      expect(outcome.result, MineResult.success);
      expect(service.notes, 1);
      expect(service.deleteAttempts, 2);
      expect(
        service.media,
        isEmpty,
        reason:
            'the non-fatal route must clean its unreferenced committed write',
      );
    },
  );

  test(
    'explicit duplicate rolls back newly uploaded cover and audio',
    () async {
      final _TerminalAddNoteService service = _TerminalAddNoteService(
        result: _AddNoteResult.duplicate,
      );
      final _Repository repository = _Repository(_settings(), service);

      final MineOutcome outcome = await repository.mineEntry(
        rawPayloadJson: '{"expression":"duplicate"}',
        context: AnkiMiningContext(
          sentence: '',
          coverPath: cover.path,
          sentenceAudioPath: audio.path,
        ),
      );

      expect(outcome.result, MineResult.duplicate);
      expect(service.addAttempts, 1);
      expect(service.stored, hasLength(2));
      expect(service.deleted, unorderedEquals(service.stored));
      expect(service.media, isEmpty);
    },
  );

  // 单词音频的失败本来只降级成提示；加载失败不是某个文件的事，必须传出去，
  // 同一批里的每个文件都撤掉，也不留没人接的异步错误（留了这条用例就红）。
  test('原生库加载失败不当成某个文件上传失败：制卡抛出，已写的都撤掉', () async {
    final _NativeLibraryMissingService service = _NativeLibraryMissingService();
    final _Repository repository = _Repository(
      _settings(audioMapping: '{audio}'),
      service,
    );

    await expectLater(
      repository.mineEntry(
        rawPayloadJson: '{"expression":"audio","audio":"${audio.uri}"}',
        context: AnkiMiningContext(sentence: '', coverPath: cover.path),
      ),
      throwsA(isA<NativeLibraryUnavailableError>()),
    );

    expect(service.addAttempts, 0);
    expect(service.stored, hasLength(2));
    expect(service.deleted, unorderedEquals(service.stored));
    expect(service.media, isEmpty);
  });

  test('known addNote rejection rolls back newly uploaded media', () async {
    final _TerminalAddNoteService service = _TerminalAddNoteService(
      result: _AddNoteResult.knownFailure,
    );
    final _Repository repository = _Repository(_settings(), service);

    final MineOutcome outcome = await repository.mineEntry(
      rawPayloadJson: '{"expression":"rejected"}',
      context: AnkiMiningContext(sentence: '', coverPath: cover.path),
    );

    expect(outcome.result, MineResult.error);
    expect(service.addAttempts, 1);
    expect(service.stored, hasLength(1));
    expect(service.deleted, service.stored);
    expect(service.media, isEmpty);
  });

  test('explicit duplicate preserves preexisting cover and audio', () async {
    final _TerminalAddNoteService service = _TerminalAddNoteService(
      result: _AddNoteResult.duplicate,
      preexisting: true,
    );
    final _Repository repository = _Repository(_settings(), service);

    final MineOutcome outcome = await repository.mineEntry(
      rawPayloadJson: '{"expression":"preexisting"}',
      context: AnkiMiningContext(
        sentence: '',
        coverPath: cover.path,
        sentenceAudioPath: audio.path,
      ),
    );

    expect(outcome.result, MineResult.duplicate);
    expect(service.addAttempts, 1);
    expect(service.stored, hasLength(2));
    expect(service.deleted, isEmpty);
    expect(service.media, unorderedEquals(service.stored));
  });

  test(
    'explicit duplicate cannot delete media committed by peer note',
    () async {
      final _PeerCommitDuplicateService service = _PeerCommitDuplicateService();
      final _Repository first = _Repository(_settings(), service);
      final _Repository second = _Repository(_settings(), service);

      final List<MineOutcome> outcomes =
          await Future.wait(<Future<MineOutcome>>[
            first.mineEntry(
              rawPayloadJson: '{"expression":"peer-success"}',
              context: AnkiMiningContext(sentence: '', coverPath: cover.path),
            ),
            second.mineEntry(
              rawPayloadJson: '{"expression":"peer-duplicate"}',
              context: AnkiMiningContext(sentence: '', coverPath: cover.path),
            ),
          ]);

      expect(
        outcomes.map((MineOutcome outcome) => outcome.result),
        containsAll(<MineResult>[MineResult.success, MineResult.duplicate]),
      );
      expect(service.addAttempts, 2);
      expect(service.deleted, isEmpty);
      expect(service.media, isNotEmpty);
    },
  );

  test('commit-unknown keeps new media and never retries addNote', () async {
    final _TerminalAddNoteService service = _TerminalAddNoteService(
      result: _AddNoteResult.commitUnknown,
    );
    final _Repository repository = _Repository(_settings(), service);

    final MineOutcome outcome = await repository.mineEntry(
      rawPayloadJson: '{"expression":"unknown"}',
      context: AnkiMiningContext(
        sentence: '',
        coverPath: cover.path,
        sentenceAudioPath: audio.path,
      ),
    );

    expect(outcome.result, MineResult.error);
    expect(outcome.errorDetail, contains('may have created'));
    expect(service.addAttempts, 1);
    expect(service.stored, hasLength(2));
    expect(service.deleted, isEmpty);
    expect(service.media, unorderedEquals(service.stored));
  });

  test(
    'server consumes addNote then times out: no retry and media stays leased',
    () async {
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final Set<String> media = <String>{};
      final List<String> deleted = <String>[];
      final List<HttpResponse> heldAddNoteResponses = <HttpResponse>[];
      int addRequests = 0;

      server.listen((HttpRequest request) async {
        final String rawBody = await utf8.decoder.bind(request).join();
        final Map<String, dynamic> body = Map<String, dynamic>.from(
          jsonDecode(rawBody) as Map,
        );
        final String action = body['action'].toString();

        if (action == 'addNote') {
          // The server consumed and parsed the complete request. Holding the
          // response open models Anki creating the note before its response hangs.
          addRequests += 1;
          heldAddNoteResponses.add(request.response);
          return;
        }

        final Map<String, Object?> reply = answerAnkiRequest(body, (
          String action,
          Map<String, dynamic> params,
        ) {
          switch (action) {
            case 'getMediaFilesNames':
              return <String>[];
            case 'storeMediaFile':
              final String filename = params['filename'].toString();
              media.add(filename);
              return filename;
            case 'deleteMediaFile':
              final String filename = params['filename'].toString();
              deleted.add(filename);
              media.remove(filename);
              return filename;
          }
          return null;
        });
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(reply));
        await request.response.close();
      });

      addTearDown(() async {
        for (final HttpResponse response in heldAddNoteResponses) {
          await response.close();
        }
        await server.close(force: true);
      });

      final AnkiConnectService service = AnkiConnectService(
        host: InternetAddress.loopbackIPv4.address,
        port: server.port,
        timeout: const Duration(milliseconds: 150),
        connectionTimeout: const Duration(seconds: 1),
      );
      final MineOutcome outcome = await _Repository(_settings(), service)
          .mineEntry(
            rawPayloadJson: '{"expression":"server-timeout"}',
            context: AnkiMiningContext(
              sentence: '',
              coverPath: cover.path,
              sentenceAudioPath: audio.path,
            ),
          );

      expect(outcome.result, MineResult.error);
      expect(outcome.errorDetail, contains('may have created'));
      expect(addRequests, 1);
      expect(deleted, isEmpty);
      expect(media, hasLength(2));
    },
  );

  test(
    'tagged pre-delivery addNote failure retries then rolls back media',
    () async {
      final _AddNotePhaseClient client = _AddNotePhaseClient();
      final AnkiConnectService service = AnkiConnectService(
        host: '127.0.0.1',
        port: 8765,
        client: client,
        timeout: const Duration(seconds: 1),
      );

      final MineOutcome outcome = await _Repository(_settings(), service)
          .mineEntry(
            rawPayloadJson: '{"expression":"connect-timeout"}',
            context: AnkiMiningContext(
              sentence: '',
              coverPath: cover.path,
              sentenceAudioPath: audio.path,
            ),
          );

      expect(outcome.result, MineResult.error);
      expect(client.addRequests, 2);
      expect(client.stored, hasLength(2));
      expect(client.deleted, unorderedEquals(client.stored));
      expect(client.media, isEmpty);
    },
  );

  test(
    'delivered-body socket timeout is commit-unknown and preserves media',
    () async {
      final _AddNotePhaseClient client = _AddNotePhaseClient(
        responsePhaseSocketTimeout: true,
      );
      final AnkiConnectService service = AnkiConnectService(
        host: '127.0.0.1',
        port: 8765,
        client: client,
        timeout: const Duration(seconds: 1),
      );

      final MineOutcome outcome = await _Repository(_settings(), service)
          .mineEntry(
            rawPayloadJson: '{"expression":"socket-timeout"}',
            context: AnkiMiningContext(
              sentence: '',
              coverPath: cover.path,
              sentenceAudioPath: audio.path,
            ),
          );

      expect(outcome.result, MineResult.error);
      expect(outcome.errorDetail, contains('may have created'));
      expect(client.addRequests, 1);
      expect(client.stored, hasLength(2));
      expect(client.deleted, isEmpty);
      expect(client.media, unorderedEquals(client.stored));
    },
  );

  test(
    'delivered-body bare SocketException is commit-unknown and preserves media',
    () async {
      final _AddNotePhaseClient client = _AddNotePhaseClient(
        responsePhaseBareSocketTimeout: true,
      );
      final AnkiConnectService service = AnkiConnectService(
        host: '127.0.0.1',
        port: 8765,
        client: client,
        timeout: const Duration(seconds: 1),
      );

      final MineOutcome outcome = await _Repository(_settings(), service)
          .mineEntry(
            rawPayloadJson: '{"expression":"bare-socket-timeout"}',
            context: AnkiMiningContext(
              sentence: '',
              coverPath: cover.path,
              sentenceAudioPath: audio.path,
            ),
          );

      expect(outcome.result, MineResult.error);
      expect(outcome.errorDetail, contains('may have created'));
      expect(client.addRequests, 1);
      expect(client.stored, hasLength(2));
      expect(client.deleted, isEmpty);
      expect(client.media, unorderedEquals(client.stored));
    },
  );

  final List<(String, Object)> taggedRetryResponseFailures = <(String, Object)>[
    (
      'bare SocketException',
      const SocketException(
        'Connection timed out',
        osError: OSError('Connection timed out', 10060),
      ),
    ),
    ('bare TimeoutException', TimeoutException('response deadline exceeded')),
    (
      'plain ClientException with connect text',
      http.ClientException('Connection timed out'),
    ),
    (
      'ClientException+SocketException with connect text and errno',
      _ResponsePhaseSocketTimeoutException(),
    ),
  ];
  for (final (String label, Object failure) in taggedRetryResponseFailures) {
    test(
      'tagged retry then $label is commit-unknown and preserves media',
      () async {
        final _AddNotePhaseClient client = _AddNotePhaseClient(
          taggedSecondFailure: failure,
        );
        final AnkiConnectService service = AnkiConnectService(
          host: '127.0.0.1',
          port: 8765,
          client: client,
          timeout: const Duration(seconds: 1),
        );

        final MineOutcome outcome = await _Repository(_settings(), service)
            .mineEntry(
              rawPayloadJson: '{"expression":"tagged-second-response-failure"}',
              context: AnkiMiningContext(
                sentence: '',
                coverPath: cover.path,
                sentenceAudioPath: audio.path,
              ),
            );

        expect(outcome.result, MineResult.error);
        expect(outcome.errorDetail, contains('may have created'));
        expect(client.addRequests, 2);
        expect(client.stored, hasLength(2));
        expect(client.deleted, isEmpty);
        expect(client.media, unorderedEquals(client.stored));
      },
    );
  }
}
