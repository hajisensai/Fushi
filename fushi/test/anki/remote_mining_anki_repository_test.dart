import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';

import 'package:fushi/src/anki/pending_mining/pending_mining_anki_repository.dart'
    show isUndeliveredMineFailure;
import 'package:fushi/src/anki/remote_mining_anki_repository.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_engine/sync/forwarded_mine_payload.dart';
import 'package:fushi/src/sync/fushi_remote_mining_client.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/anki/mining_chain.dart' show MiningChainLicense;
import '../../tool/i18n_source.dart';

/// 假发送器：捕获转发出去的 payload，返回预设响应，或抛鉴权错。
class _FakeSender implements RemoteMineSender {
  _FakeSender(this._response, {this.throwAuth = false, this.refuse = false});

  final Map<String, dynamic>? _response;
  final bool throwAuth;

  /// 主机连上了、制卡端点回 404 / 405（[RemoteMineRefused]）。
  final bool refuse;
  ForwardedMinePayload? captured;
  final List<List<String>> dupCalls = <List<String>>[];
  RemoteDuplicateCheck dupResult = RemoteDuplicateCheck.notDuplicate;

  @override
  Future<Map<String, dynamic>?> mineForward(
    ForwardedMinePayload payload,
  ) async {
    captured = payload;
    if (throwAuth) throw SyncAuthError('nope');
    if (refuse) throw const RemoteMineRefused();
    return _response;
  }

  @override
  Future<RemoteDuplicateCheck> isDuplicate({
    required String expression,
    required String reading,
  }) async {
    dupCalls.add(<String>[expression, reading]);
    return dupResult;
  }

  // 互联 Lapis 客制化：note type 读写捕获。
  AnkiNoteTypeDefinition? noteTypeDef;
  bool noteTypeWriteOk = true;
  final List<String> noteTypeReads = <String>[];
  final List<(String, String)> stylingWrites = <(String, String)>[];
  final List<(String, List<AnkiCardTemplate>)> templateWrites =
      <(String, List<AnkiCardTemplate>)>[];

  @override
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(
    String modelName,
  ) async {
    noteTypeReads.add(modelName);
    return noteTypeDef;
  }

  @override
  Future<bool> updateNoteTypeStyling(String modelName, String css) async {
    stylingWrites.add((modelName, css));
    return noteTypeWriteOk;
  }

  @override
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  ) async {
    templateWrites.add((modelName, templates));
    return noteTypeWriteOk;
  }

  // 互联媒体存储优化：主机端去重捕获。
  bool mediaMaintenanceAvailable = true;
  AnkiMediaDedupReport? dedupReport;
  final List<bool> dedupRuns = <bool>[];

  @override
  Future<bool> probeMediaMaintenance() async => mediaMaintenanceAvailable;

  @override
  Future<AnkiMediaDedupReport?> runMediaDedup({required bool dryRun}) async {
    dedupRuns.add(dryRun);
    return dedupReport;
  }
}

/// 假本地仓库：远端模式下 mineEntry/isDuplicate 绝不该落到它身上（落了就抛，验证不误操作本机）。
class _FakeLocal extends BaseAnkiRepository {
  bool fetchCalled = false;
  final List<String> createdDecks = <String>[];

  @override
  Future<AnkiFetchResult> fetchConfiguration() async {
    fetchCalled = true;
    return AnkiFetchResult.success(
      decks: const <AnkiDeck>[],
      noteTypes: const <AnkiNoteType>[],
    );
  }

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async => throw StateError('local mineEntry must NOT run in remote mode');

  @override
  Future<bool> isDuplicate(String expression, String reading) async =>
      throw StateError('local isDuplicate must NOT run in remote mode');

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async => true;

  @override
  Future<bool> createDeck(String name) async {
    createdDecks.add(name);
    return true;
  }

  // Lapis 模板读写跟随制卡落点走互联：远端模式下绝不该落到本地仓库。
  @override
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(
    String modelName,
  ) async => throw StateError('local readNoteTypeDefinition must NOT run');

  @override
  Future<bool> updateNoteTypeStyling(String modelName, String css) async =>
      throw StateError('local updateNoteTypeStyling must NOT run');

  @override
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  ) async => throw StateError('local updateNoteTypeTemplates must NOT run');
}

/// BUG-1549：带可配置本地设置的假本地仓库（配置类委派合法，制卡类仍禁止落地）。
class _FakeLocalWithSettings extends _FakeLocal {
  _FakeLocalWithSettings(this.settings);

  final AnkiSettings settings;

  @override
  Future<AnkiSettings> loadSettings() async => settings;
}

void main() {
  group('RemoteMiningAnkiRepository', () {
    test(
      'synchronized video reads and transfers its muxed media once',
      () async {
        final sender = _FakeSender(<String, dynamic>{'result': 'success'});
        final paths = <String>[];
        final repo = RemoteMiningAnkiRepository(
          license: MiningChainLicense.forTesting,
          local: _FakeLocal(),
          client: sender,
          dictMediaLoader:
              (List<({String dictionary, String path})> requests) async =>
                  <Uint8List?>[
                    for (final ({String dictionary, String path}) _ in requests)
                      null,
                  ],
          fileByteLoader: (String path) async {
            paths.add(path);
            return Uint8List.fromList(<int>[1, 2, 3]);
          },
        );
        final outcome = await repo.mineEntry(
          rawPayloadJson: '{"expression":"猫"}',
          context: const AnkiMiningContext(
            sentence: '猫です。',
            coverPath: '/tmp/sentence.mp4',
            sentenceAudioPath: '/tmp/sentence.mp4',
            synchronizedVideo: true,
            source: AnkiMiningSource.video,
          ),
        );
        expect(outcome.result, MineResult.success);
        expect(paths, <String>['/tmp/sentence.mp4']);
        final wire = sender.captured!.toJson();
        expect(wire['synchronizedVideo'], isTrue);
        expect(wire.containsKey('sentenceAudioBase64'), isFalse);
        final received = ForwardedMinePayload.fromJson(wire);
        expect(received.synchronizedVideo, isTrue);
        expect(received.coverExt, 'mp4');
        expect(received.coverBytes, <int>[1, 2, 3]);
        expect(received.sentenceAudioBytes, isNull);
      },
    );

    test('mineEntry 采集四类媒体并转发；映射 success', () async {
      final _FakeSender sender = _FakeSender(<String, dynamic>{
        'result': 'success',
      });
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: sender,
        dictMediaLoader:
            (List<({String dictionary, String path})> requests) async =>
                <Uint8List?>[
                  for (final ({String dictionary, String path}) _ in requests)
                    Uint8List.fromList(<int>[9, 9]),
                ],
        fileByteLoader: (String path) async => path.contains('cover')
            ? Uint8List.fromList(<int>[1])
            : Uint8List.fromList(<int>[2]),
      );

      final String raw = jsonEncode(<String, dynamic>{
        'expression': '猫',
        'audio': r'C:\tmp\word.mp3', // 本地文件 → 搬字节
        'dictionaryMedia': jsonEncode(<dynamic>[
          <String, String>{
            'dictionary': 'D',
            'path': 'g/1.svg',
            'filename': 'fushi_dict_0.svg',
          },
        ]),
      });

      final MineOutcome outcome = await repo.mineEntry(
        rawPayloadJson: raw,
        context: const AnkiMiningContext(
          sentence: '猫がいる',
          coverPath: '/x/cover.jpg',
          sentenceAudioPath: '/x/audio.aac',
          source: AnkiMiningSource.book,
          bookTitleTag: 'B',
        ),
      );

      expect(outcome.result, MineResult.success);
      final ForwardedMinePayload cap = sender.captured!;
      expect(cap.rawPayloadJson, raw); // 逐字转发（服务端渲染）
      expect(cap.sentence, '猫がいる');
      expect(cap.source, 'book');
      expect(cap.bookTitleTag, 'B');
      expect(cap.coverBytes, <int>[1]);
      expect(cap.coverExt, 'jpg');
      expect(cap.sentenceAudioBytes, <int>[2]);
      expect(cap.sentenceAudioExt, 'aac');
      expect(cap.wordAudioBytes, <int>[2]);
      expect(cap.wordAudioExt, 'mp3');
      expect(cap.dictionaryMedia.single.dictionary, 'D');
      expect(cap.dictionaryMedia.single.path, 'g/1.svg');
      expect(cap.dictionaryMedia.single.bytes, <int>[9, 9]);
    });

    // 制卡位置文本（写进 MiscInfo，反馈 MhQHXQI-sB）：小说阅读器格式化好放进
    // AnkiMiningContext，远端制卡时必须原样搬进转发 payload——否则卡落在主机上
    // 就丢了位置，同一本书两台设备制的卡对不上。
    // 撤掉 remote_mining_anki_repository.dart 里
    // `charPositionText: context.charPositionText` 这一行 → 第一条断言红。
    test('制卡位置从 context 搬进转发 payload', () async {
      final _FakeSender sender = _FakeSender(<String, dynamic>{
        'result': 'success',
      });
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: sender,
        fileByteLoader: (String p) async => null,
        dictMediaLoader:
            (
              List<({String dictionary, String path})> requests,
            ) async => <Uint8List?>[
              for (final ({String dictionary, String path}) _ in requests) null,
            ],
      );

      await repo.mineEntry(
        rawPayloadJson: jsonEncode(<String, dynamic>{'expression': '猫'}),
        context: const AnkiMiningContext(
          sentence: '猫がいる',
          source: AnkiMiningSource.book,
          charPositionText: '制卡位置：第 12345 字',
        ),
      );
      expect(sender.captured!.charPositionText, '制卡位置：第 12345 字');

      // 开关关闭 / 非小说来源 / 锚点取不到 → context 侧就是 null，转发也保持 null
      // （主机端不写 MiscInfo 位置，绝不补一个「第 0 字」）。
      await repo.mineEntry(
        rawPayloadJson: jsonEncode(<String, dynamic>{'expression': '犬'}),
        context: const AnkiMiningContext(sentence: '犬がいる'),
      );
      expect(sender.captured!.charPositionText, isNull);
    });

    test('http 单词音频在本机下载后随载荷发出（地址可能只有本机够得着，BUG-6809）', () async {
      final HttpServer source = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => source.close(force: true));
      source.listen((HttpRequest r) {
        r.response
          ..headers.contentType = ContentType('audio', 'ogg')
          ..add(<int>[1, 2, 3])
          ..close();
      });
      final _FakeSender sender = _FakeSender(<String, dynamic>{
        'result': 'success',
      });
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: sender,
      );
      await repo.mineEntry(
        rawPayloadJson: jsonEncode(<String, dynamic>{
          'expression': '猫',
          'audio': 'http://127.0.0.1:${source.port}/cat',
        }),
        context: const AnkiMiningContext(sentence: ''),
      );
      expect(sender.captured!.wordAudioBytes, <int>[1, 2, 3]);
      expect(sender.captured!.wordAudioExt, 'ogg');
    });

    test('http 单词音频本机下不到：URL 留在载荷里交给主机', () async {
      final _FakeSender sender = _FakeSender(<String, dynamic>{
        'result': 'success',
      });
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: sender,
        dictMediaLoader:
            (
              List<({String dictionary, String path})> requests,
            ) async => <Uint8List?>[
              for (final ({String dictionary, String path}) _ in requests) null,
            ],
        fileByteLoader: (String p) async => null,
        remoteAudioDownloader: (String url) async => null,
      );
      await repo.mineEntry(
        rawPayloadJson: jsonEncode(<String, dynamic>{
          'expression': '猫',
          'audio': 'https://x/a.mp3',
        }),
        context: const AnkiMiningContext(sentence: ''),
      );
      expect(sender.captured!.wordAudioBytes, isNull);
    });

    test('映射 duplicate/notConfigured/error/不可达', () async {
      Future<MineResult> run(Map<String, dynamic>? resp) async {
        final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
          license: MiningChainLicense.forTesting,
          local: _FakeLocal(),
          client: _FakeSender(resp),
          fileByteLoader: (String p) async => null,
          dictMediaLoader:
              (List<({String dictionary, String path})> requests) async =>
                  <Uint8List?>[
                    for (final ({String dictionary, String path}) _ in requests)
                      null,
                  ],
        );
        final MineOutcome o = await repo.mineEntry(
          rawPayloadJson: '{}',
          context: const AnkiMiningContext(sentence: ''),
        );
        return o.result;
      }

      expect(
        await run(<String, dynamic>{'result': 'duplicate'}),
        MineResult.duplicate,
      );
      expect(
        await run(<String, dynamic>{'result': 'notConfigured'}),
        MineResult.notConfigured,
      );
      expect(
        await run(<String, dynamic>{'result': 'error', 'message': 'boom'}),
        MineResult.error,
      );
      expect(await run(null), MineResult.error); // 无可达主机
    });

    test('主机侧 Anki 落卡失败（反馈 E52FUMdbR6）：分类成「已配对设备制卡失败」，主机原因与分类码不丢', () async {
      const String hostReason =
          'Could not connect to Anki: connection refused.';
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: _FakeSender(<String, dynamic>{
          'result': 'error',
          'message': hostReason,
          'detail': 'SocketException: Connection refused',
          'errorCode': AnkiErrorCode.connectionRefused,
        }),
        fileByteLoader: (String p) async => null,
        dictMediaLoader:
            (
              List<({String dictionary, String path})> requests,
            ) async => <Uint8List?>[
              for (final ({String dictionary, String path}) _ in requests) null,
            ],
      );

      final MineOutcome outcome = await repo.mineEntry(
        rawPayloadJson: '{}',
        context: const AnkiMiningContext(sentence: ''),
      );

      expect(outcome.result, MineResult.error);
      expect(outcome.errorCode, AnkiErrorCode.pairedDeviceMineFailed);
      expect(outcome.errorDetail, hostReason);
      expect(
        outcome.error.toString(),
        contains(AnkiErrorCode.connectionRefused),
      );
      expect(outcome.error.toString(), contains('Connection refused'));
    });

    test('主机上复习库在换代途中（BUG-5085）：分类成「那台设备上的复习要先升级」，不说成 Anki', () async {
      const String hostReason = 'Fushi review data needs a one-time upgrade.';
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: _FakeSender(<String, dynamic>{
          'result': 'error',
          'message': hostReason,
          'errorCode': AnkiErrorCode.srsNeedsMigration,
        }),
        fileByteLoader: (String p) async => null,
        dictMediaLoader:
            (
              List<({String dictionary, String path})> requests,
            ) async => <Uint8List?>[
              for (final ({String dictionary, String path}) _ in requests) null,
            ],
      );

      final MineOutcome outcome = await repo.mineEntry(
        rawPayloadJson: '{}',
        context: const AnkiMiningContext(sentence: ''),
      );

      expect(outcome.result, MineResult.error);
      expect(outcome.errorCode, AnkiErrorCode.pairedDeviceReviewBlocked);
      expect(outcome.errorDetail, hostReason);
      expect(
        outcome.error.toString(),
        contains(AnkiErrorCode.srsNeedsMigration),
      );
      expect(
        mineFailureMessage(outcome),
        t.anki_error_paired_device_review_blocked(reason: hostReason),
      );
    });

    test('不可达提示说明失败结果和恢复路径，不暴露内部术语', () async {
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: _FakeSender(null),
        fileByteLoader: (String p) async => null,
        dictMediaLoader:
            (
              List<({String dictionary, String path})> requests,
            ) async => <Uint8List?>[
              for (final ({String dictionary, String path}) _ in requests) null,
            ],
      );

      final MineOutcome outcome = await repo.mineEntry(
        rawPayloadJson: '{}',
        context: const AnkiMiningContext(sentence: ''),
      );

      expect(outcome.errorCode, AnkiErrorCode.pairedDeviceUnreachable);
      expect(
        outcome.errorDetail,
        RemoteMiningAnkiRepository.pairedDeviceUnreachableMessage,
      );
      expect(outcome.errorDetail, contains('Fushi is running'));
      expect(
        outcome.errorDetail,
        contains('Mine to Fushi Interconnect server'),
      );
      expect(outcome.errorDetail, isNot(contains('server-side mining')));
    });

    test('主机不收卡（RemoteMineRefused）：分类成「已配对设备不收卡」，可进待发队列，文案不说连不上', () async {
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: _FakeSender(null, refuse: true),
        fileByteLoader: (String p) async => null,
        dictMediaLoader:
            (
              List<({String dictionary, String path})> requests,
            ) async => <Uint8List?>[
              for (final ({String dictionary, String path}) _ in requests) null,
            ],
      );

      final MineOutcome outcome = await repo.mineEntry(
        rawPayloadJson: '{}',
        context: const AnkiMiningContext(sentence: ''),
      );

      expect(outcome.result, MineResult.error);
      expect(outcome.errorCode, AnkiErrorCode.pairedDeviceMiningUnavailable);
      expect(
        outcome.errorDetail,
        RemoteMiningAnkiRepository.pairedDeviceMiningUnavailableMessage,
      );
      expect(outcome.errorDetail, isNot(contains('could not be reached')));
      expect(isUndeliveredMineFailure(outcome), isTrue);
    });

    test('「主机不收卡」文案只说看得到的原话（404 / 405），不咬定是没配 Anki / 复习库不可用', () {
      // 客户端只看得到状态码：主机上没有能写的落点、主机版本没有这个端点都回 404 / 405，分不清。用户实际看到的是
      // i18n 那句（error_log_service 按错误码取），英文与中文两份连同代码里的常量一起钉住。
      final Map<String, Object?> en = (jsonDecode(appI18nText('en')) as Map)
          .cast<String, Object?>();
      final Map<String, Object?> zh = (jsonDecode(appI18nText('zh-CN')) as Map)
          .cast<String, Object?>();
      const String key = 'anki_error_paired_device_mining_unavailable';
      for (final String text in <String>[
        RemoteMiningAnkiRepository.pairedDeviceMiningUnavailableMessage,
        en[key]! as String,
        zh[key]! as String,
      ]) {
        expect(text, contains('404 / 405'), reason: text);
        expect(text, isNot(contains('no Anki set up')), reason: text);
        expect(text, isNot(contains('review collection is unavailable')));
        expect(text, isNot(contains('没有配好 Anki')), reason: text);
        expect(text, isNot(contains('复习库也不可用')), reason: text);
      }
      expect(
        en[key],
        RemoteMiningAnkiRepository.pairedDeviceMiningUnavailableMessage,
      );
    });

    test('BUG-1549 主机回传 deckName → 成功 outcome 带主机牌组名', () async {
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: _FakeSender(<String, dynamic>{
          'result': 'success',
          'deckName': 'HostDeck',
        }),
        fileByteLoader: (String p) async => null,
        dictMediaLoader:
            (
              List<({String dictionary, String path})> requests,
            ) async => <Uint8List?>[
              for (final ({String dictionary, String path}) _ in requests) null,
            ],
      );
      final MineOutcome o = await repo.mineEntry(
        rawPayloadJson: jsonEncode(<String, dynamic>{'expression': '猫'}),
        context: const AnkiMiningContext(sentence: ''),
      );
      expect(o.result, MineResult.success);
      expect(o.deckName, 'HostDeck');
    });

    test('BUG-4287: a reset save location rides on the success outcome, '
        'and on the local deck-name fallback', () async {
      Future<MineOutcome> mine(Map<String, dynamic> response) =>
          RemoteMiningAnkiRepository(
            license: MiningChainLicense.forTesting,
            local: _FakeLocalWithSettings(
              AnkiSettings(
                selectedDeckId: 1,
                availableDecks: const <AnkiDeck>[
                  AnkiDeck(id: 1, name: 'LocalDeck'),
                ],
              ),
            ),
            client: _FakeSender(response),
            fileByteLoader: (String p) async => null,
            dictMediaLoader:
                (
                  List<({String dictionary, String path})> requests,
                ) async => <Uint8List?>[
                  for (final ({String dictionary, String path}) _ in requests)
                    null,
                ],
            targetResetNotice: () => 'Save to was reset.',
          ).mineEntry(
            rawPayloadJson: jsonEncode(<String, dynamic>{'expression': '猫'}),
            context: const AnkiMiningContext(sentence: ''),
          );

      final MineOutcome reset = await mine(<String, dynamic>{
        'result': 'success',
        'deckName': 'HostDeck',
        'targetUnavailable': true,
      });
      expect(reset.notice, 'Save to was reset.');
      final MineOutcome oldHost = await mine(<String, dynamic>{
        'result': 'success',
        'targetUnavailable': true,
      });
      expect(oldHost.deckName, 'LocalDeck');
      expect(oldHost.notice, 'Save to was reset.');
      final MineOutcome plain = await mine(<String, dynamic>{
        'result': 'success',
        'deckName': 'HostDeck',
      });
      expect(plain.notice, isNull);
    });

    test('BUG-1549 旧主机不回传 deckName → 降级本地设置牌组名', () async {
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocalWithSettings(
          AnkiSettings(
            // 旧存档形状：只有 id，没有 selectedDeckName——降级链仍须按 id 解析出名字。
            selectedDeckId: 1,
            availableDecks: const <AnkiDeck>[
              AnkiDeck(id: 1, name: 'LocalDeck'),
            ],
          ),
        ),
        client: _FakeSender(<String, dynamic>{'result': 'success'}),
        fileByteLoader: (String p) async => null,
        dictMediaLoader:
            (
              List<({String dictionary, String path})> requests,
            ) async => <Uint8List?>[
              for (final ({String dictionary, String path}) _ in requests) null,
            ],
      );
      final MineOutcome o = await repo.mineEntry(
        rawPayloadJson: jsonEncode(<String, dynamic>{'expression': '猫'}),
        context: const AnkiMiningContext(sentence: ''),
      );
      expect(o.result, MineResult.success);
      expect(o.deckName, 'LocalDeck');
    });

    test('鉴权失败 → error outcome', () async {
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: _FakeSender(null, throwAuth: true),
        fileByteLoader: (String p) async => null,
        dictMediaLoader:
            (
              List<({String dictionary, String path})> requests,
            ) async => <Uint8List?>[
              for (final ({String dictionary, String path}) _ in requests) null,
            ],
      );
      final MineOutcome o = await repo.mineEntry(
        rawPayloadJson: '{}',
        context: const AnkiMiningContext(sentence: ''),
      );
      expect(o.result, MineResult.error);
    });

    test('isDuplicate 走远端发送器', () async {
      final _FakeSender sender = _FakeSender(null)
        ..dupResult = RemoteDuplicateCheck.duplicate;
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: sender,
      );
      expect(await repo.isDuplicate('猫', 'ねこ'), isTrue);
      expect(sender.dupCalls.single, <String>['猫', 'ねこ']);
    });

    // BUG-1185：token 被主机拒绝 = 查重根本没跑成。旧实现把它压成「不重复」静默
    // 交给用户；现在必须报出来（bool 契约仍回 false，但用户看得见失败提示）。
    test('BUG-1185 查重遇 token 被拒 → 上报用户，不静默', () async {
      final _FakeSender sender = _FakeSender(null)
        ..dupResult = RemoteDuplicateCheck.authRejected;
      final List<String> reported = <String>[];
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: sender,
        onAuthRejected: reported.add,
      );

      expect(await repo.isDuplicate('猫', 'ねこ'), isFalse);
      expect(reported.single, RemoteMiningAnkiRepository.tokenRejectedMessage);

      // 查重是每次查词都跑的高频路径：同一实例只提示一次，不刷屏。
      await repo.isDuplicate('犬', 'いぬ');
      expect(reported.length, 1);
    });

    // 可重试失败（client 已降级成 notDuplicate）不该被误报成鉴权失败。
    test('BUG-1185 可重试失败仍 fail-soft，不误报 token 被拒', () async {
      final _FakeSender sender = _FakeSender(null)
        ..dupResult = RemoteDuplicateCheck.notDuplicate;
      final List<String> reported = <String>[];
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: sender,
        onAuthRejected: reported.add,
      );
      expect(await repo.isDuplicate('猫', 'ねこ'), isFalse);
      expect(reported, isEmpty);
    });

    test('配置类方法委派本地（设置页仍能配置本地 Anki）', () async {
      final _FakeLocal local = _FakeLocal();
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: local,
        client: _FakeSender(null),
      );
      await repo.fetchConfiguration();
      expect(local.fetchCalled, isTrue);
      await repo.createDeck('Deck::Sub');
      expect(local.createdDecks.single, 'Deck::Sub');
    });

    test('覆盖/查看类方法保留基类降级（不误操作本机 Anki）', () async {
      final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        local: _FakeLocal(),
        client: _FakeSender(null),
      );
      expect(await repo.findOverwriteTargetNote('a', 'b'), isNull);
      expect(await repo.findMatchingNotes('a', 'b'), isEmpty);
      const AnkiNoteHandle note = AnkiNoteHandle(collection: 'test', noteId: 1);
      expect(await repo.noteFields(note), isNull);
      expect(await repo.openNoteInAnki(note), isFalse);
      final MineOutcome up = await repo.updateMinedNote(
        note: AnkiNoteHandle(collection: 'test', noteId: 1),
        rawPayloadJson: '{}',
        context: const AnkiMiningContext(sentence: ''),
      );
      expect(up.result, MineResult.error);
    });

    // Lapis 模板读写跟随制卡落点：卡落在主机上，样式客制化就必须改主机的模板。
    // 这也是手机端（AnkiDroid 无模板 API）唯一的可视化配置通道。
    group('Lapis note type 读写经互联作用于主机端', () {
      test('supportsNoteTypeEditing 恒 true（本地 AnkiDroid false 也不遮蔽）', () {
        final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
          license: MiningChainLicense.forTesting,
          local: _FakeLocal(),
          client: _FakeSender(null),
        );
        // _FakeLocal 继承基类默认 false；远端模式下不再看本地能力。
        expect(repo.supportsNoteTypeEditing, isTrue);
      });

      test('readNoteTypeDefinition 转发远端、不触本地', () async {
        final _FakeSender sender = _FakeSender(null)
          ..noteTypeDef = const AnkiNoteTypeDefinition(
            name: 'Lapis',
            fields: <String>['Expression'],
            templates: <AnkiCardTemplate>[],
            css: '.card {}',
          );
        final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
          license: MiningChainLicense.forTesting,
          local: _FakeLocal(),
          client: sender,
        );
        final AnkiNoteTypeDefinition? def = await repo.readNoteTypeDefinition(
          'Lapis',
        );
        expect(def?.name, 'Lapis');
        expect(sender.noteTypeReads.single, 'Lapis');
      });

      test('updateNoteTypeStyling / updateNoteTypeTemplates 转发远端', () async {
        final _FakeSender sender = _FakeSender(null);
        final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
          license: MiningChainLicense.forTesting,
          local: _FakeLocal(),
          client: sender,
        );
        expect(await repo.updateNoteTypeStyling('Lapis', '.card {}'), isTrue);
        expect(sender.stylingWrites.single, ('Lapis', '.card {}'));
        expect(
          await repo.updateNoteTypeTemplates('Lapis', const <AnkiCardTemplate>[
            AnkiCardTemplate(name: 'Card', front: 'F', back: 'B'),
          ]),
          isTrue,
        );
        expect(sender.templateWrites.single.$1, 'Lapis');
        expect(sender.templateWrites.single.$2.single.back, 'B');
      });

      test('主机版本过旧/不支持 → 写返回 false（不谎报成功）', () async {
        final _FakeSender sender = _FakeSender(null)..noteTypeWriteOk = false;
        final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
          license: MiningChainLicense.forTesting,
          local: _FakeLocal(),
          client: sender,
        );
        expect(await repo.updateNoteTypeStyling('Lapis', ''), isFalse);
      });
    });

    // BUG-1682：媒体去重曾委派本地仓库（`_local.supportsMediaMaintenance`）。
    // 卡落在主机上、重复媒体也堆在主机的 collection.media 里，客户端本机连那个
    // 目录都没有；委派本地的后果是 Android（本地 AnkiDroid 恒 false）上整区隐藏，
    // 而同一屏上的 note type 编辑却已经走远端——两个维护动作指向两台机器。
    group('媒体存储优化经互联作用于主机端', () {
      test('supportsMediaMaintenance 恒 true（本地 AnkiDroid false 也不遮蔽）', () {
        final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
          license: MiningChainLicense.forTesting,
          local: _FakeLocal(),
          client: _FakeSender(null),
        );
        expect(_FakeLocal().supportsMediaMaintenance, isFalse);
        expect(repo.supportsMediaMaintenance, isTrue);
      });

      test('probeMediaMaintenance 问的是主机，不是本地', () async {
        final _FakeSender sender = _FakeSender(null)
          ..mediaMaintenanceAvailable = true;
        final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
          license: MiningChainLicense.forTesting,
          local: _FakeLocal(),
          client: sender,
        );
        expect(await repo.probeMediaMaintenance(), isTrue);

        sender.mediaMaintenanceAvailable = false;
        expect(await repo.probeMediaMaintenance(), isFalse);
      });

      test('runMediaDedup 转发远端并带上 dryRun', () async {
        final _FakeSender sender = _FakeSender(null)
          ..dedupReport = const AnkiMediaDedupReport(
            dryRun: true,
            groupCount: 2,
            deletions: <MediaDedupDeletion>[
              MediaDedupDeletion(
                filename: 'a.jpg',
                canonical: 'b.jpg',
                bytes: 10,
              ),
            ],
            notesRewritten: 0,
            modelsRewritten: 0,
            skipped: 0,
          );
        final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
          license: MiningChainLicense.forTesting,
          local: _FakeLocal(),
          client: sender,
        );

        final AnkiMediaDedupReport? plan = await repo.runMediaDedup(
          dryRun: true,
        );
        expect(plan?.groupCount, 2);
        expect(plan?.duplicatesRemoved, 1);
        await repo.runMediaDedup(dryRun: false);
        expect(sender.dedupRuns, <bool>[true, false]);
      });

      test('进度与取消跨不过 HTTP 往返：明说不支持，UI 据此不画取消按钮', () {
        final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
          license: MiningChainLicense.forTesting,
          local: _FakeLocal(),
          client: _FakeSender(null),
        );
        expect(repo.supportsMediaMaintenanceProgress, isFalse);
        // 本地后端在同一进程里跑，两者都真会被调用。
        expect(_FakeLocal().supportsMediaMaintenanceProgress, isTrue);
      });

      test('主机不支持 → 返回 null（不谎报「没有重复」）', () async {
        final _FakeSender sender = _FakeSender(null)..dedupReport = null;
        final RemoteMiningAnkiRepository repo = RemoteMiningAnkiRepository(
          license: MiningChainLicense.forTesting,
          local: _FakeLocal(),
          client: sender,
        );
        expect(await repo.runMediaDedup(dryRun: true), isNull);
      });
    });
  });
}
